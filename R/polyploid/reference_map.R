# Tools for polyploids - reference linkage map: download a published map
# (catalogue entry) or read an uploaded one, and normalise it to one table
# (group, marker, cM, chrom, bp) that Breedbase stores as a genetic map and
# that MAPpoly uses to group and order the markers of a new family.
#
# Rscript reference_map.R --params=<params json> --out=<output prefix> [--input=<uploaded file>]
#
# params$reference: source ('mappoly' R dataset | 'url' | 'file'), object,
# url, format (csv, tsv, xlsx, zip), member (file inside a zip, regular
# expression), sheet, skip, columns (header of each column when it is not
# one of the recognised names), filter (column + values: the rows of one
# map in a multi-map file), missing (text used for 'no value'), layout ('group_blocks': every sheet is a homology
# group with blocks 'group <name>', then marker and cM), and the description (name, species, ploidy,
# population, citation, doi, license).
#
# Writes <out>.map.csv, <out>.results.json and a plot.

args <- commandArgs(trailingOnly = FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "polyploid_lib.R"))
suppressPackageStartupMessages(library(jsonlite))

a <- pp_args()
for (k in c("params", "out")) if (is.null(a[[k]])) stop("missing --", k)
params <- fromJSON(a$params, simplifyVector = TRUE)
ref <- params$reference %||% list()
out <- a$out
warnings_list <- character(0)
warn <- function(...) { msg <- paste(...); warnings_list <<- c(warnings_list, msg); pp_warn(msg) }
diag <- new.env()
diag$diagnostics <- list()
results <- list(workflow = "refmap", version = PP_VERSION, started = format(Sys.time(), "%Y-%m-%d %H:%M:%S"),
                reference = ref[setdiff(names(ref), c("columns", "filter"))])
finish <- function(status = "ok", error = NULL, hint = NULL) {
  results$status <- status
  if (!is.null(error)) results$error <- error
  failed <- Filter(function(d) !isTRUE(d$ok), diag$diagnostics)
  if (is.null(hint) && length(failed)) hint <- failed[[length(failed)]]$hint
  if (!is.null(hint)) results$hint <- hint
  results$diagnostics <- diag$diagnostics
  results$warnings <- warnings_list
  results$finished <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  write(toJSON(results, auto_unbox = TRUE, null = "null", na = "null", digits = NA), paste0(out, ".results.json"))
  if (status != "ok") {
    cat("ERROR:", error, "\n", file = stderr())
    if (!is.null(hint)) cat("HINT:", hint, "\n", file = stderr())
    quit(status = 1)
  }
}
fail <- function(msg, hint = NULL) finish("failed", msg, hint)
stage <- function(id, label, expr, fatal = TRUE) pp_stage(diag, id, label, expr, fatal = fatal, on_fatal = fail)

src <- ref$source %||% "file"
if (src == "mappoly") {
  # a map shipped with the MAPpoly R package: a list of mappoly.map objects
  tab <- stage("read", sprintf("Reading %s from the MAPpoly package", ref$object), {
    suppressPackageStartupMessages(library(mappoly))
    maps <- get(ref$object, envir = asNamespace("mappoly"))
    do.call(rbind, lapply(seq_along(maps), function(i) {
      m <- maps[[i]]
      ch <- m$info$chrom
      data.frame(linkage_group = if (!is.null(ch)) as.character(ch[1]) else as.character(i), marker = m$info$mrk.names,
                 position_cM = round(mappoly::extract_map(m), 4), chromosome = if (!is.null(ch)) as.character(ch) else NA,
                 position_bp = if (!is.null(m$info$genome.pos)) as.numeric(m$info$genome.pos) else NA, stringsAsFactors = FALSE)
    }))
  })
} else {
  file <- if (src == "url") {
    stage("download", "Downloading the map", {
      ext <- ref$format %||% tools::file_ext(sub("\\?.*$", "", ref$url))
      dest <- paste0(out, ".download.", ext)
      options(timeout = 600)
      h <- curl::new_handle(followlocation = TRUE, useragent = "Breedbase Tools for polyploids")
      curl::curl_download(ref$url, dest, handle = h, quiet = TRUE)
      if (file.size(dest) > 300 * 1024^2) stop("The download is over 300 MB: not a map table.")
      if (!ext %in% c("xlsx", "xls", "zip", "gz", "rda") &&
          grepl("^\\s*<(!doctype|html)", tolower(paste(readLines(dest, n = 2, warn = FALSE), collapse = " "))))
        stop("The address returned a web page, not the map file: the source may have moved.")
      dest
    })
  } else {
    if (is.null(a$input) || !file.exists(a$input)) fail("The uploaded map file is missing.")
    a$input
  }
  if (identical(tolower(tools::file_ext(file)), "zip")) {
    file <- stage("unzip", "Opening the zip file", {
      ls <- utils::unzip(file, list = TRUE)$Name
      hit <- ls[grepl(ref$member %||% "\\.(csv|tsv|txt|xlsx|xls)$", ls, ignore.case = TRUE)]
      if (!length(hit)) stop("No map table in the zip file (files: ", paste(utils::head(ls, 10), collapse = ", "), ").")
      utils::unzip(file, files = hit[1], exdir = paste0(out, ".unzip"), junkpaths = TRUE)
      file.path(paste0(out, ".unzip"), basename(hit[1]))
    })
  }
  tab <- if (identical(ref$format, "rda")) {
    # an R data file: a list of mappoly.map objects, or of named cM vectors (one per group)
    stage("read", sprintf("Reading %s from the R data file", ref$object), {
      e <- new.env()
      load(file, envir = e)
      obj <- get(ref$object, envir = e)
      if (inherits(obj[[1]], "mappoly.map")) {
        suppressPackageStartupMessages(library(mappoly))
        do.call(rbind, lapply(seq_along(obj), function(i) {
          m <- obj[[i]]
          data.frame(linkage_group = names(obj)[i] %||% as.character(i), marker = m$info$mrk.names,
                     position_cM = round(mappoly::extract_map(m), 4), chromosome = if (!is.null(m$info$chrom)) as.character(m$info$chrom) else NA,
                     position_bp = if (!is.null(m$info$genome.pos)) as.numeric(m$info$genome.pos) else NA, stringsAsFactors = FALSE)
        }))
      } else {
        do.call(rbind, lapply(seq_along(obj), function(i)
          data.frame(linkage_group = names(obj)[i] %||% as.character(i), marker = names(obj[[i]]), position_cM = as.numeric(obj[[i]]), stringsAsFactors = FALSE)))
      }
    })
  } else if (identical(ref$layout, "group_blocks")) {
    stage("read", "Reading the linkage groups of every sheet", {
      do.call(rbind, lapply(readxl::excel_sheets(file), function(s) {
        x <- suppressMessages(as.data.frame(readxl::read_excel(file, sheet = s, col_names = FALSE, col_types = "text")))
        if (ncol(x) < 2) return(NULL)
        head <- !is.na(x[[1]]) & tolower(trimws(x[[1]])) == "group"
        block <- cumsum(head)
        keep <- block > 0 & !head & !is.na(x[[1]])
        if (!any(keep)) return(NULL)
        data.frame(linkage_group = paste0(s, "-", trimws(x[[2]][head])[block[keep]]), marker = x[[1]][keep], position_cM = x[[2]][keep], stringsAsFactors = FALSE)
      }))
    })
  } else if (!is.null(ref$header) && !as.logical(ref$header)) {
    stage("read", "Reading the map table", {
      t <- utils::read.table(file, header = FALSE, sep = if (identical(ref$sep, "tab")) "\t" else "", stringsAsFactors = FALSE, quote = "", comment.char = "")
      names(t)[seq_along(ref$col_names)] <- ref$col_names
      t
    })
  } else {
    stage("read", "Reading the map table", pp_read_map_file(file, sheet = ref$sheet, skip = ref$skip))
  }
}
# text that stands for 'no value' in the file, such as '-'
if (!is.null(ref$missing)) tab[] <- lapply(tab, function(v) { v[trimws(as.character(v)) %in% ref$missing] <- NA; v })
# rows of one map in a file with several (catalogue entries)
if (!is.null(ref$filter) && !is.null(ref$filter$column)) {
  col <- match(pp_norm_header(ref$filter$column), pp_norm_header(names(tab)))
  if (is.na(col)) fail(sprintf("The column '%s' used to pick the map rows is not in the file.", ref$filter$column))
  tab <- tab[as.character(tab[[col]]) %in% as.character(ref$filter$values), , drop = FALSE]
}
nm <- stage("normalize", "Checking and normalising the map",
            pp_normalize_map(tab, columns = ref$columns %||% list(), name_regex = ref$name_regex, marker_prefix = ref$marker_prefix))
m <- nm$map
if (nrow(m) < 10) fail(sprintf("Only %d markers have a position: this is not a linkage map.", nrow(m)))
summ <- pp_map_summary(m)
if (nrow(summ) > 200) fail(sprintf("%d linkage groups: the group column is probably not the linkage group.", nrow(summ)),
                           "Name the linkage-group column 'linkage_group' (see the template).")
if (nm$notes$duplicated_markers > 0) warn(sprintf("%d marker(s) appear twice; their first position was kept (e.g. %s).",
                                                  nm$notes$duplicated_markers, paste(nm$notes$duplicated_examples, collapse = ", ")))
if (nm$notes$rows_without_position > 0) warn(sprintf("%d row(s) without a marker, group or numeric cM were left out.", nm$notes$rows_without_position))
if (any(summ$n_markers < 5)) warn(sprintf("Group(s) with fewer than 5 markers: %s.", paste(summ$group[summ$n_markers < 5], collapse = ", ")))
if (any(summ$max_gap_cM > 30)) warn(sprintf("Gaps over 30 cM in: %s.", paste(summ$group[summ$max_gap_cM > 30], collapse = ", ")))

utils::write.csv(m, paste0(out, ".map.csv"), row.names = FALSE, na = "")
results$files <- list(map = basename(paste0(out, ".map.csv")))
results$map <- list(n_markers = nrow(m), n_groups = nrow(summ), groups = summ,
                    with_physical = sum(!is.na(m$bp)), length_cM = round(sum(summ$length_cM), 1),
                    columns = nm$notes$columns, notes = nm$notes[setdiff(names(nm$notes), "columns")],
                    head = utils::head(m, 8))
pl <- pp_png(out, "refmap", "Reference linkage map", "Map", pp_plot_reference_map(m, ref$name %||% "Reference linkage map"))
results$plots <- if (is.null(pl)) list() else list(pl)
results$versions <- pp_versions(if (src == "mappoly") "mappoly" else character(0))
finish("ok")
