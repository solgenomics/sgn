# Tools for polyploids - combines stored linkage maps, and the markers of a
# genotyping protocol, by their chromosome positions (see combine_lib.R).
# The result has the layout of reference_map.R: it is stored in Breedbase as a
# reference map and groups and orders the markers of a new MAPpoly map.
#
# Rscript combine_maps.R --params=<params json> --out=<output prefix>
#
# params$combine: maps (name, file: csv with group, marker, cM, chrom, bp),
# genotypes (csv with marker, chrom, bp; optional), max_markers.
#
# Writes <out>.map.csv, <out>.conflicts.csv, <out>.results.json and two plots.

args <- commandArgs(trailingOnly = FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "polyploid_lib.R"))
source(file.path(here, "combine_lib.R"))
suppressPackageStartupMessages(library(jsonlite))

a <- pp_args()
for (k in c("params", "out")) if (is.null(a[[k]])) stop("missing --", k)
params <- fromJSON(a$params, simplifyVector = TRUE, simplifyDataFrame = FALSE)
ref <- params$reference %||% list(); cb <- params$combine; out <- a$out
warnings_list <- character(0)
warn <- function(...) { msg <- paste0(...); warnings_list <<- c(warnings_list, msg); pp_warn(msg) }
diag <- new.env(); diag$diagnostics <- list()
results <- list(workflow = "refmap", version = PP_VERSION, started = format(Sys.time(), "%Y-%m-%d %H:%M:%S"), reference = ref)
finish <- function(status = "ok", error = NULL, hint = NULL) {
  results$status <- status
  if (!is.null(error)) results$error <- error
  if (!is.null(hint)) results$hint <- hint
  results$diagnostics <- diag$diagnostics; results$warnings <- warnings_list
  results$finished <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  write(toJSON(results, auto_unbox = TRUE, null = "null", na = "null", digits = NA), paste0(out, ".results.json"))
  if (status != "ok") { cat("ERROR:", error, "\n", file = stderr()); quit(status = 1) }
}
fail <- function(msg, hint = NULL) finish("failed", msg, hint)
stage <- function(id, label, expr) pp_stage(diag, id, label, expr, on_fatal = fail)

inp <- stage("read", sprintf("Reading %d map(s)%s", length(cb$maps), if (!is.null(cb$genotypes)) " and the markers of the genotypes" else ""), {
  rd <- function(f) { t <- utils::read.csv(f, colClasses = "character", na.strings = c("", "NA")); for (k in intersect(c("cM", "bp"), names(t))) t[[k]] <- suppressWarnings(as.numeric(t[[k]])); t }
  maps <- lapply(cb$maps, function(m) { t <- rd(m$file); t[!is.na(t$cM), c("group", "marker", "cM", "chrom", "bp")] })
  names(maps) <- make.unique(vapply(cb$maps, `[[`, "", "name"), sep = " ")
  list(maps = maps, geno = if (!is.null(cb$genotypes)) rd(cb$genotypes))
})
g <- inp$geno
if (!is.null(g)) {
  if (mean(!is.na(g$bp) & !is.na(g$chrom)) < 0.5) fail("Most markers of the genotypes have no chromosome and position.", "Load the VCF with its CHROM and POS columns.")
  lim <- as.numeric(cb$max_markers %||% 20000)
  if (nrow(g) > lim) {
    # evenly along the genome, keeping the markers that are on a map
    keep <- tolower(g$marker) %in% tolower(unlist(lapply(inp$maps, `[[`, "marker")))
    rest <- which(!keep); rest <- rest[order(pp_chrom_key(g$chrom[rest]), g$bp[rest])]
    pick <- rest[unique(round(seq(1, length(rest), length.out = max(1, lim - sum(keep)))))]
    warn(sprintf("The genotypes have %d markers: %d, evenly spaced, were used.", nrow(g), sum(keep) + length(pick)))
    g <- g[sort(c(which(keep), pick)), ]
  }
}
res <- stage("combine", "Combining the maps along the chromosomes", pp_combine_maps(inp$maps, g))
results$combine <- list(maps = res$maps, skipped = res$skipped, genotypes = cb$genotypes_name)
if (is.null(res$map)) fail("No linkage group follows the order of a chromosome, so the maps cannot be combined.",
  "The maps need chromosome positions on the same genome assembly as the genotypes, or at least 5 markers in each group with the same names as the genotypes.")
for (i in seq_len(nrow(res$maps))) {
  x <- res$maps[i, ]
  if (x$other_assembly) warn(sprintf("'%s' is on another genome assembly than the genotypes: only its %d markers with the same names were used as anchors.", x$map, x$shared_names))
  if (!x$groups_used) warn(sprintf("'%s' was not used: none of its groups follows a chromosome.", x$map))
}
if (!is.null(res$skipped)) warn(sprintf("%d linkage group(s) were not used (see the table).", nrow(res$skipped)))
if (res$not_placed) warn(sprintf("%d marker(s) are on chromosomes or scaffolds without a map and were left out.", res$not_placed))
low <- res$chromosomes$chrom[res$chromosomes$agree < 0.8]
if (length(low)) warn(sprintf("The marker order of the maps and the genome agree poorly on chromosome(s) %s: check that they use the same assembly.", paste(low, collapse = ", ")))
if (sum(res$maps$groups_used > 0) > 1 && all(res$chromosomes$maps < 2)) warn("The maps have no chromosome in common: nothing was averaged.")

m <- res$map
summ <- pp_map_summary(m)
utils::write.csv(m, paste0(out, ".map.csv"), row.names = FALSE, na = "")
results$files <- list(map = basename(paste0(out, ".map.csv")))
if (!is.null(res$conflicts)) {
  utils::write.csv(res$conflicts, paste0(out, ".conflicts.csv"), row.names = FALSE, na = "")
  results$files$conflicts <- basename(paste0(out, ".conflicts.csv"))
}
results$combine <- c(results$combine, list(chromosomes = res$chromosomes, not_placed = res$not_placed, n_conflicts = NROW(res$conflicts),
  conflicts = if (!is.null(res$conflicts)) utils::head(res$conflicts[order(-ifelse(is.na(res$conflicts$difference_cM), Inf, res$conflicts$difference_cM)), ], 50),
  from_maps = sum(m$placed == "map"), between = sum(m$placed == "between"), beyond = sum(m$placed == "beyond")))
results$map <- list(n_markers = nrow(m), n_groups = nrow(summ), groups = summ, with_physical = sum(!is.na(m$bp)),
                    length_cM = round(sum(summ$length_cM), 1), head = utils::head(m, 8))
nc <- min(6, ceiling(sqrt(nrow(summ))))
results$plots <- Filter(Negate(is.null), list(
  pp_png(out, "curves", "Genetic and physical positions", "Map", pp_plot_curves(res), height = 260 * ceiling(nrow(summ) / nc) + 90),
  pp_png(out, "refmap", "Combined linkage map", "Map", pp_plot_reference_map(m, ref$name %||% "Combined map"))))
results$versions <- pp_versions(character(0))
finish("ok")
