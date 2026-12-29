# Tools for polyploids - select dihaploids: is each putative dihaploid (2x)
# free of inducer DNA, does it carry Sli (self-compatibility) and the other
# wanted alleles.
#
# Rscript dihaploid_select.R --params=<params json> --plan=<plan json> --geno=<2x dosage file>
#                            --out=<prefix> [--clones=<4x dosage file of the clones>]
#
# Writes <out>.dihaploids.csv, <out>.results.json and <out>.manifest.json.
#
# Author: Chris Simoes <ccs263@cornell.edu>

args <- commandArgs(trailingOnly = FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "polyploid_lib.R"))
source(file.path(here, "cross_plan_lib.R"))
suppressPackageStartupMessages(library(jsonlite))

a <- pp_args()
for (k in c("params", "plan", "geno", "out")) if (is.null(a[[k]])) stop("missing --", k)
params <- fromJSON(a$params, simplifyVector = TRUE)
plan <- fromJSON(a$plan, simplifyVector = FALSE)
opt <- params$dhselect
out <- a$out
warnings_list <- character(0)
warn <- function(...) { msg <- paste(...); warnings_list <<- c(warnings_list, msg); pp_warn(msg) }
diag <- new.env()
diag$diagnostics <- list()
results <- list(workflow = "dhselect", version = PP_VERSION, started = format(Sys.time(), "%Y-%m-%d %H:%M:%S"), versions = pp_versions("jsonlite"))
finish <- function(status = "ok", error = NULL, hint = NULL) {
  results$status <- status
  if (!is.null(error)) results$error <- error
  if (!is.null(hint)) results$hint <- hint
  results$diagnostics <- diag$diagnostics
  results$warnings <- warnings_list
  results$finished <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  put <- function(x, f) write(toJSON(x, auto_unbox = TRUE, null = "null", na = "null", digits = NA, pretty = TRUE), f)
  put(results, paste0(out, ".results.json"))
  put(list(workflow = "dhselect", inputs = params$inputs, ploidy = 2, dhselect = opt, versions = results$versions, status = status, error = error,
           started = results$started, finished = results$finished, files = results$files), paste0(out, ".manifest.json"))
  if (status != "ok") { cat("ERROR:", error, "\n", file = stderr()); quit(status = 1) }
}
fail <- function(msg, hint = NULL) finish("failed", msg, hint)
stage <- function(id, label, expr, fatal = TRUE) pp_stage(diag, id, label, expr, fatal = fatal, on_fatal = fail)
num <- function(x) if (is.null(x)) NA_real_ else as.numeric(x)
txt <- function(x) if (is.null(x)) NA_character_ else as.character(x)

geno <- stage("genotypes", "Reading the 2x genotypes", pp_read_geno(a$geno))
bad <- pp_check_dosage(geno$dose, 2)
if (length(bad)) fail(paste("The dosages do not fit ploidy 2:", paste(bad, collapse = "; ")), "Choose a protocol with diploid calls.")
dose <- geno$dose
clones <- NULL
if (!is.null(a$clones)) {
  g4 <- stage("clones", "Reading the 4x genotypes of the clones", pp_read_geno(a$clones))
  bad <- pp_check_dosage(g4$dose, 4)
  if (length(bad)) fail(paste("The dosages of the clones do not fit ploidy 4:", paste(bad, collapse = "; ")), "Choose a protocol with tetraploid dosage calls.")
  clones <- cp_align(geno$info, g4)
  results$shared_markers <- sum(rowSums(!is.na(clones)) > 0)
  if (results$shared_markers < 20) warn(sprintf("Only %d marker(s) are in both protocols with the same name and alleles: inducer DNA cannot be tested.", results$shared_markers))
}

markers_of <- function(x, what) {
  w <- cp_wanted(x)
  gone <- setdiff(w$marker, rownames(dose))
  if (length(gone)) warn(sprintf("%d %s marker(s) are not in the 2x protocol and are ignored: %s", length(gone), what, paste(utils::head(gone, 5), collapse = ", ")))
  w[w$marker %in% rownames(dose), , drop = FALSE]
}
sli <- markers_of(opt$sli, "Sli")
tg <- markers_of(opt$targets, "target")
limit <- as.numeric(opt$max_inducer)

detail <- function(w, copies, clone) data.frame(marker = w$marker, allele = ifelse(w$ref, "REF", "ALT"), copies = copies,
  clone = if (is.null(clone)) rep(NA, nrow(w)) else unname(ifelse(w$ref, 4L - clone[w$marker], clone[w$marker])), stringsAsFactors = FALSE)
res <- stage("select", sprintf("Testing %d putative dihaploid(s) at %d markers", length(plan$candidates), nrow(dose)), lapply(plan$candidates, function(p) {
  row <- data.frame(stock_id = num(p$stock_id), name = txt(p$name), clone = txt(p$clone), inducer = paste(unlist(p$inducers), collapse = ", "),
                    ploidy = num(p$ploidy), ebn = num(p$ebn), s_genotype = txt(p$s_genotype), called = NA_real_, heterozygous = NA_real_, status = "no_genotype",
                    n_inducer = NA, inducer_dna = NA_real_, n_clone = NA, not_from_clone = NA_real_, chromosomes = "",
                    sli = NA_character_, targets = NA, stringsAsFactors = FALSE)
  if (!row$name %in% colnames(dose)) return(list(row = row))
  x <- dose[, row$name]
  row$called <- mean(!is.na(x))
  row$heterozygous <- if (any(!is.na(x))) mean(x == 1, na.rm = TRUE) else NA
  y <- if (!is.null(clones) && !is.na(row$clone) && row$clone %in% colnames(clones)) clones[, row$clone] else NULL
  if (is.null(y)) row$status <- "untested" else {
    known <- unlist(p$inducers)
    # every inducer of the plant must be genotyped to say what is not from them
    ind <- if (length(known) && all(known %in% colnames(dose))) dose[, known, drop = FALSE] else NULL
    o <- cp_origin(x, y, ind, geno$info$chrom, limit)
    row$status <- o$status
    row$n_inducer <- o$n_inducer; row$inducer_dna <- o$inducer; row$n_clone <- o$n_clone; row$not_from_clone <- o$foreign; row$chromosomes <- o$chromosomes
  }
  s <- detail(sli, cp_copies(x, sli), y)
  t <- detail(tg, cp_copies(x, tg), y)
  if (nrow(s)) row$sli <- cp_carrier(s$copies)
  if (nrow(t)) row$targets <- sum(t$copies > 0, na.rm = TRUE)
  list(row = row, sli = s, targets = t)
}))
d <- do.call(rbind, lapply(res, `[[`, "row"))
place <- c(clean = 1, untested = 2, partial = 3, foreign = 3, hybrid = 4, mismatch = 4, no_genotype = 5)[d$status]
s_place <- if (nrow(sli)) c(yes = 1, part = 2, unknown = 3, no = 4)[ifelse(is.na(d$sli), "unknown", d$sli)] else rep(1, nrow(d))
t_n <- ifelse(is.na(d$targets), 0, d$targets)
ord <- order(place, s_place, -t_n, -ifelse(is.na(d$called), 0, d$called), d$name)
# proposed: nothing against it, and it carries what was asked
asked <- (!length(unlist(opt$sli)) || nrow(sli) > 0) && (!length(unlist(opt$targets)) || nrow(tg) > 0)
if (!asked) warn("None of the wanted markers is in the 2x protocol: no dihaploid is proposed.")
d$proposed <- asked & d$status %in% c("clean", "untested") & s_place == 1 & t_n == nrow(tg)
d <- d[ord, ]
res <- res[ord]
utils::write.csv(d, paste0(out, ".dihaploids.csv"), row.names = FALSE, na = "")
results$files <- list(dihaploids = basename(paste0(out, ".dihaploids.csv")))
results$dihaploids <- d
results$sli_detail <- unname(lapply(res, function(r) if (is.null(r$sli)) list() else r$sli))
results$target_detail <- unname(lapply(res, function(r) if (is.null(r$targets)) list() else r$targets))
results$n_sli <- nrow(sli)
results$n_targets <- nrow(tg)
results$max_inducer <- limit
results$n_markers <- nrow(dose)
finish()
