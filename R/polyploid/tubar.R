# Tools for polyploids - tuber shape and skin traits from images (TubAR)
#
# Rscript tubar.R --engine=tubar --input=<zip of JPEG images> \
#   --params=<params json> --out=<output prefix>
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
for (k in c("input", "params", "out")) if (is.null(a[[k]])) stop("missing --", k)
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

# TubAR reads every JPEG of the working directory
img_dir <- paste0(out, "_images")
stage("unzip", "Unpacking the images", {
  dir.create(img_dir, showWarnings = FALSE)
  utils::unzip(a$input, exdir = img_dir, junkpaths = TRUE)
})
files <- list.files(img_dir, pattern = "\\.(jpe?g)$", ignore.case = TRUE)
other <- setdiff(list.files(img_dir), files)
if (length(other)) warn(length(other), "file(s) that are not JPEG images were ignored.")
if (!length(files)) fail("The zip file holds no JPEG image.", "TubAR reads .jpg / .jpeg photos taken on a light box.")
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
if (nzchar(o$unit_pattern %||% "")) {
  m <- regmatches(unit, regexpr(o$unit_pattern, unit))
  hit <- regexpr(o$unit_pattern, unit) > 0
  unit[hit] <- m
  if (any(!hit)) warn(sum(!hit), "image name(s) did not match the observation unit pattern; the file name was used.")
}
tab <- data.frame(image = image, observationunit_name = unit, med, check.names = FALSE, row.names = NULL)
utils::write.csv(tab, paste0(out, ".tubar.csv"), row.names = FALSE)
utils::write.csv(tab[, setdiff(names(tab), "image")], paste0(out, ".phenotypes.csv"), row.names = FALSE)
unlink(img_dir, recursive = TRUE)

results$traits <- setdiff(names(tab), c("image", "observationunit_name"))
results$table <- utils::head(tab, 500)
results$files <- list(tubar = basename(paste0(out, ".tubar.csv")), objects = basename(paste0(out, ".tubar_objects.csv")),
                      phenotypes = basename(paste0(out, ".phenotypes.csv")))
finish("ok")
