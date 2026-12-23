# Tools for polyploids - tuber shape and skin traits from images (TubAR)
#
# Rscript tubar.R --engine=tubar --images=<tsv: unit, image_id, path> \
#   --params=<params json> --out=<output prefix>
#
# The photos are those stored in Breedbase for the plots (or plants) of a
# plot list or a dataset; the page writes their paths. (--input=<zip of JPEG
# images> still works from the command line.)
#
# One image per plot (or per sample), taken on a light box as TubAR expects.
# Shape traits come from TubAR::shape.all (length, width, length/width,
# roundness, compactness, area...), skin traits from TubAR::skin.all (redness,
# lightness, skinning; options$colorcard 'none' or the corner of a 24 patch
# colour card for colour correction).
#
# Outputs:
#   <out>.tubar.csv        one row per image: image, observation unit, median traits
#   <out>.tubar_objects.csv one row per tuber (shape traits)
#   <out>.phenotypes.csv   observationunit_name + one column per trait, the layout of
#                          the Breedbase phenotype upload (Simple spreadsheet); rename the
#                          columns to the trait names of your ontology before uploading
#   <out>.results.json     summary, package versions, diagnostics
#
# The observation unit of an image is its file name without extension, or the
# first match of options$unit_pattern (a regular expression) in the name.
#
# Author: Chris Simoes <ccs263@cornell.edu>

args <- commandArgs(trailingOnly = FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "polyploid_lib.R"))
suppressPackageStartupMessages(library(jsonlite))

a <- pp_args()
for (k in c("params", "out")) if (is.null(a[[k]])) stop("missing --", k)
if (is.null(a$input) && is.null(a$images)) stop("missing --images (or --input)")
params <- fromJSON(a$params, simplifyVector = TRUE)
out <- normalizePath(a$out, mustWork = FALSE)
o <- params$options %||% list()
ncpus <- pp_ncpus(params$ncpus)
warnings_list <- character(0)
warn <- function(...) { msg <- paste(...); warnings_list <<- c(warnings_list, msg); pp_warn(msg) }
diag <- new.env()
diag$diagnostics <- list()
results <- list(workflow = "tubar", version = PP_VERSION, started = format(Sys.time(), "%Y-%m-%d %H:%M:%S"),
                versions = pp_versions(c("TubAR", "EBImage")), input = params$input_name)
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
  manifest <- list(workflow = "tubar", input = params$input_name, options = o, versions = results$versions,
                   status = status, error = error, started = results$started, finished = results$finished, files = results$files)
  write(toJSON(manifest, auto_unbox = TRUE, null = "null", na = "null", pretty = TRUE), paste0(out, ".manifest.json"))
  if (status != "ok") {
    cat("ERROR:", error, "\n", file = stderr())
    if (!is.null(hint)) cat("HINT:", hint, "\n", file = stderr())
    quit(status = 1)
  }
}
fail <- function(msg, hint = NULL) finish("failed", msg, hint)
stage <- function(id, label, expr, fatal = TRUE) pp_stage(diag, id, label, expr, fatal = fatal, on_fatal = fail)

if (!requireNamespace("TubAR", quietly = TRUE)) fail("The R package TubAR is not installed on this server.")
# TubAR 1.1.0 runs plan(multiprocess) with n.core > 1, a strategy removed
# from future (1.32+): give that name to multisession, where TubAR looks
# for it (its namespace reaches the global environment)
if (requireNamespace("future", quietly = TRUE) && !exists("multiprocess", envir = asNamespace("future"), inherits = FALSE))
  assign("multiprocess", future::multisession, envir = globalenv())

# TubAR reads every JPEG of the working directory
img_dir <- paste0(out, "_images")
dir.create(img_dir, showWarnings = FALSE)
if (!is.null(a$images)) {
  # photos stored in Breedbase: linked (not copied) as <unit>__<image id>.jpg
  im <- utils::read.delim(a$images, stringsAsFactors = FALSE, quote = "")
  stage("images", sprintf("Collecting %d photo(s) stored in Breedbase", nrow(im)), {
    gone <- !file.exists(im$path)
    if (any(gone)) warn(sum(gone), "photo file(s) are missing on the server and were skipped.")
    im <- im[!gone, , drop = FALSE]
    safe <- gsub("[^A-Za-z0-9._-]", "_", im$unit)
    # i<image id>__<plot>.jpg: TubAR's export matches the tubers of a photo by
    # name prefix, so no name may start another one (unit__1 vs unit__10)
    target <- file.path(img_dir, paste0("i", im$image_id, "__", safe, ".jpg"))
    ok <- file.symlink(normalizePath(im$path), target)
    if (any(!ok)) ok[!ok] <- file.copy(im$path[!ok], target[!ok])
    unit_of <<- stats::setNames(im$unit, basename(target))
  })
} else {
  stage("unzip", "Unpacking the images", utils::unzip(a$input, exdir = img_dir, junkpaths = TRUE))
}
files <- list.files(img_dir, pattern = "\\.(jpe?g)$", ignore.case = TRUE)
other <- setdiff(list.files(img_dir), files)
if (length(other)) warn(length(other), "file(s) that are not JPEG images were ignored.")
if (!length(files)) fail("No JPEG photo to measure.", "TubAR reads .jpg / .jpeg photos taken on a light box.")
# TubAR expects lower-case .jpg
for (f in files) if (!grepl("\\.jpg$", f)) file.rename(file.path(img_dir, f), file.path(img_dir, sub("\\.(jpe?g)$", ".jpg", f, ignore.case = TRUE)))
files <- list.files(img_dir, pattern = "\\.jpg$")
results$n_images <- length(files)
old <- setwd(img_dir)

card <- if (isTRUE(o$colorcard %in% c("bottomright", "bottomleft", "topright", "topleft"))) o$colorcard else "none"
shape <- stage("shape", sprintf("TubAR: shape traits of %d image(s)", length(files)),
               TubAR::shape.all(n.core = ncpus, colorcard = card))
skin <- stage("skin", "TubAR: skin traits (redness, lightness, skinning)",
              TubAR::skin.all(n.core = ncpus, display = FALSE, write.clean = FALSE, colorcard = card, color.correct = card != "none"),
              fatal = FALSE)
if (is.null(skin)) warn("Skin traits could not be measured (see diagnostics); shape traits are reported.")

per_object <- as.data.frame(shape)
utils::write.csv(per_object, paste0(out, ".tubar_objects.csv"), row.names = FALSE)

# the export functions also read the image names from the working directory
med <- as.data.frame(stage("summary", "Median traits per image", {
  s <- as.data.frame(TubAR::shape.export(shape))
  if (!is.null(skin)) {
    k <- as.data.frame(TubAR::skin.export(skin))
    s$image <- rownames(s); k$image <- rownames(k)
    s <- merge(s, k, by = "image", all.x = TRUE)
    rownames(s) <- s$image
    s$image <- NULL
  }
  s
}))
setwd(old)
image <- rownames(med)
unit <- sub("\\.jpg$", "", basename(image), ignore.case = TRUE)
if (exists("unit_of")) {
  # Breedbase photos: the plot name is known
  hit <- basename(image) %in% names(unit_of) | paste0(basename(image), ".jpg") %in% names(unit_of)
  key <- ifelse(grepl("\\.jpg$", basename(image)), basename(image), paste0(basename(image), ".jpg"))
  unit[hit] <- unit_of[key[hit]]
} else if (nzchar(o$unit_pattern %||% "")) {
  m <- regmatches(unit, regexpr(o$unit_pattern, unit))
  hit <- regexpr(o$unit_pattern, unit) > 0
  unit[hit] <- m
  if (any(!hit)) warn(sum(!hit), "image name(s) did not match the observation unit pattern; the file name was used.")
}
tab <- data.frame(image = image, observationunit_name = unit, med, check.names = FALSE, row.names = NULL)
# tubers per photo (TubAR drops the label as a non-round object, roundness <= 0.7)
obj <- per_object
obj$roundness <- suppressWarnings(as.numeric(obj$roundness))
obj <- obj[!is.na(obj$roundness) & obj$roundness > 0.7, , drop = FALSE]
key <- sub("\\.jpg$", "", basename(image), ignore.case = TRUE)
tab$n_tubers <- as.integer(table(factor(obj$image, levels = key))[key])
# length / width of each tuber (longest / shortest side of the minimal box),
# the median per photo as for the other traits
obj$lw_ratio <- suppressWarnings(as.numeric(obj$bbox.height) / as.numeric(obj$bbox.width))
tab$lw_ratio <- vapply(key, function(k) { v <- obj$lw_ratio[obj$image == k]; if (length(v)) stats::median(v, na.rm = TRUE) else NA_real_ }, 0)
utils::write.csv(tab, paste0(out, ".tubar.csv"), row.names = FALSE)

# one row per observation unit. combine = 'pool': the median of every tuber
# of the plot (shape traits; skin traits, measured per photo by TubAR, are
# averaged weighting each photo by its tubers); 'mean': the mean of the photos
combine <- if (identical(o$combine, "mean")) "mean" else "pool"
num <- setdiff(names(tab)[vapply(tab, is.numeric, TRUE)], "n_tubers")
n_photos <- table(tab$observationunit_name)
units <- sort(unique(tab$observationunit_name))
per_unit <- data.frame(observationunit_name = units, n_photos = as.integer(n_photos[units]), stringsAsFactors = FALSE)
per_unit$n_tubers <- vapply(units, function(u) sum(tab$n_tubers[tab$observationunit_name == u], na.rm = TRUE), 0)
obj$unit <- tab$observationunit_name[match(obj$image, key)]
for (col in num) {
  per_unit[[col]] <- vapply(units, function(u) {
    rows <- tab$observationunit_name == u
    if (combine == "pool" && col %in% names(obj)) {
      v <- suppressWarnings(as.numeric(obj[[col]][obj$unit %in% u]))
      if (any(!is.na(v))) return(stats::median(v, na.rm = TRUE))
    }
    v <- tab[[col]][rows]; w <- tab$n_tubers[rows]
    if (combine == "pool" && sum(w[!is.na(v)], na.rm = TRUE) > 0) return(stats::weighted.mean(v, w, na.rm = TRUE))
    mean(v, na.rm = TRUE)
  }, 0)
}
results$n_units <- nrow(per_unit)
results$combine <- combine
if (any(n_photos > 1)) pp_log(sprintf("%d unit(s) with several photos: %s", sum(n_photos > 1),
                                      if (combine == "pool") "their tubers are pooled" else "their photos are averaged"))
# the phenotype upload: plot + traits only; photo and tuber counts in plots.csv
utils::write.csv(per_unit[, setdiff(names(per_unit), c("n_photos", "n_tubers")), drop = FALSE], paste0(out, ".phenotypes.csv"), row.names = FALSE)
utils::write.csv(per_unit, paste0(out, ".plots.csv"), row.names = FALSE)
unlink(img_dir, recursive = TRUE)

results$traits <- setdiff(names(tab), c("image", "observationunit_name", "n_tubers"))
results$table <- utils::head(per_unit, 500)
results$photos <- utils::head(tab, 500)
results$files <- list(tubar = basename(paste0(out, ".tubar.csv")), objects = basename(paste0(out, ".tubar_objects.csv")),
                      phenotypes = basename(paste0(out, ".phenotypes.csv")), plots = basename(paste0(out, ".plots.csv")))
finish("ok")
