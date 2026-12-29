# Tools for polyploids - marker-assisted selection: copies of the wanted
# alleles in each accession, against the copies asked of each marker, and,
# with phenotypes, a test of each marker. An accession is selected when it has
# the copies of every required marker; the preferred ones only rank it.
#
# Rscript mas.R --params=<params json> --plan=<plan json> --geno=<dosage file> --out=<prefix> [--pheno=<plots>]
#
# Writes <out>.accessions.csv, <out>.tests.csv, <out>.results.json and <out>.manifest.json.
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
plan <- fromJSON(a$plan, simplifyVector = TRUE)
opt <- params$mas
ploidy <- as.integer(params$ploidy)
out <- a$out
warnings_list <- character(0)
warn <- function(...) { msg <- paste(...); warnings_list <<- c(warnings_list, msg); pp_warn(msg) }
diag <- new.env()
diag$diagnostics <- list()
results <- list(workflow = "mas", version = PP_VERSION, started = format(Sys.time(), "%Y-%m-%d %H:%M:%S"), versions = pp_versions("jsonlite"))
finish <- function(status = "ok", error = NULL, hint = NULL) {
  results$status <- status
  if (!is.null(error)) results$error <- error
  if (!is.null(hint)) results$hint <- hint
  results$diagnostics <- diag$diagnostics
  results$warnings <- warnings_list
  results$finished <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  put <- function(x, f) write(toJSON(x, auto_unbox = TRUE, null = "null", na = "null", digits = NA, pretty = TRUE), f)
  put(results, paste0(out, ".results.json"))
  put(list(workflow = "mas", inputs = params$inputs, ploidy = ploidy, mas = opt, catalogue = params$catalogue, versions = results$versions, status = status, error = error,
           started = results$started, finished = results$finished, files = results$files), paste0(out, ".manifest.json"))
  if (status != "ok") { cat("ERROR:", error, "\n", file = stderr()); quit(status = 1) }
}
fail <- function(msg, hint = NULL) finish("failed", msg, hint)
stage <- function(id, label, expr, fatal = TRUE) pp_stage(diag, id, label, expr, fatal = fatal, on_fatal = fail)

geno <- stage("genotypes", "Reading the genotypes", pp_read_geno(a$geno))
bad <- pp_check_dosage(geno$dose, ploidy)
if (length(bad)) fail(paste("The dosages do not fit ploidy", ploidy, ":", paste(bad, collapse = "; ")), "Check the ploidy and the protocol.")
w <- as.data.frame(opt$markers, stringsAsFactors = FALSE)
w$ref <- w$wanted == "REF"
w$need <- as.integer(w$copies)
w$required <- w$rule == "required"
gone <- setdiff(w$marker, rownames(geno$dose))
if (any(w$required[w$marker %in% gone])) fail(paste("Required, but without any call in these accessions:", paste(intersect(w$marker[w$required], gone), collapse = ", ")), "Remove these markers, or make them preferred.")
if (length(gone)) warn(sprintf("%d marker(s) have no call in these accessions: %s", length(gone), paste(utils::head(gone, 10), collapse = ", ")))
w <- w[!w$marker %in% gone, , drop = FALSE]
if (!nrow(w)) fail("None of the markers has calls in these accessions.", "Choose another protocol, or other markers.")
i <- match(w$marker, geno$info$marker)
cat_ <- function(k) vapply(w$marker, function(m) { v <- params$catalogue[[m]][[k]]; if (is.null(v) || is.na(v)) NA_character_ else as.character(v) }, "")
results$markers <- data.frame(marker = w$marker, allele = ifelse(w$ref, "REF", "ALT"), need = w$need, required = w$required, nucleotide = ifelse(w$ref, geno$info$ref[i], geno$info$alt[i]),
  chrom = geno$info$chrom[i], pos = geno$info$pos[i], trait_marker_id = suppressWarnings(as.integer(cat_("trait_marker_id"))), gene = cat_("gene"), trait = cat_("trait"), status = cat_("status"), stringsAsFactors = FALSE)

# copies of the wanted allele, accessions x markers
copies <- t(geno$dose[w$marker, , drop = FALSE])
for (j in which(w$ref)) copies[, j] <- ploidy - copies[, j]
cand <- plan$candidates
d <- data.frame(stock_id = cand$stock_id, name = cand$name, stringsAsFactors = FALSE)
k <- copies[match(d$name, rownames(copies)), , drop = FALSE]
req <- w$required
enough <- sweep(k, 2, w$need, ">=")
d$required_ok <- rowSums(enough[, req, drop = FALSE], na.rm = TRUE)
d$preferred_ok <- rowSums(enough[, !req, drop = FALSE], na.rm = TRUE)
d$called <- rowSums(!is.na(k))
d$copies <- rowSums(k, na.rm = TRUE)
# what is short: a marker below its copies, or without a call
d$short <- vapply(seq_len(nrow(d)), function(i) {
  j <- which(req & !(enough[i, ] %in% TRUE))
  paste(sprintf("%s: %s", w$marker[j], ifelse(is.na(k[i, j]), "no call", paste(k[i, j], "of", w$need[j]))), collapse = "; ")
}, "")
d$no_call <- rowSums(is.na(k[, req, drop = FALSE]))
d$selected <- d$required_ok == sum(req)
ord <- order(-d$required_ok, -d$no_call, -d$preferred_ok, -d$copies, d$name)
ord <- ord[order(d$called[ord] == 0)]
d <- d[ord, ]
k <- k[ord, , drop = FALSE]
results$accessions <- d
results$copies <- unname(k)
results$n_required <- sum(req)
flat <- as.data.frame(k)
names(flat) <- paste0(w$marker, "=", ifelse(w$ref, "REF", "ALT"), " (", w$rule, ", ", w$need, "+)")
utils::write.csv(cbind(d, flat), paste0(out, ".accessions.csv"), row.names = FALSE, na = "")
results$files <- list(accessions = basename(paste0(out, ".accessions.csv")))
results$markers$carriers <- colSums(sweep(k, 2, w$need, ">="), na.rm = TRUE)
results$markers$genotyped <- colSums(!is.na(k))

if (!is.null(a$pheno)) {
  tests <- stage("tests", "Testing the markers in the phenotypes", {
    ph <- utils::read.delim(a$pheno, check.names = FALSE, stringsAsFactors = FALSE, na.strings = "NA", quote = "")
    traits <- as.character(unlist(params$traits))
    val <- pp_accession_values(ph, traits, "blue")$values
    pcs <- cp_structure(geno$dose[, colnames(geno$dose) %in% val$accession, drop = FALSE])
    if (is.null(pcs)) warn("Too few markers or accessions to describe the population structure: the tests are not corrected for relatedness, a family can cause a false association.")
    do.call(rbind, lapply(traits, function(t) do.call(rbind, lapply(seq_len(nrow(w)), function(j) {
      y <- setNames(val[[t]], val$accession)
      cbind(data.frame(marker = w$marker[j], trait_marker_id = results$markers$trait_marker_id[j], trait = t, stringsAsFactors = FALSE), cp_marker_test(copies[, j], y, pcs))
    }))))
  })
  results$tests <- tests
  utils::write.csv(tests, paste0(out, ".tests.csv"), row.names = FALSE, na = "")
  results$files$tests <- basename(paste0(out, ".tests.csv"))
}
finish()
