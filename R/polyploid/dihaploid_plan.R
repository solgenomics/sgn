# Tools for polyploids - plan the induction of dihaploids: which 4x clones give
# dihaploids (2x) with the wanted alleles, how many are needed and how many
# flowers to pollinate with the haploid inducer.
#
# Rscript dihaploid_plan.R --params=<params json> --plan=<plan json> --out=<prefix> [--geno=<4x dosage file>]
#
# Writes <out>.clones.csv, <out>.results.json and <out>.manifest.json.
#
# Author: Chris Simoes <ccs263@cornell.edu>

args <- commandArgs(trailingOnly = FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "polyploid_lib.R"))
source(file.path(here, "cross_plan_lib.R"))
suppressPackageStartupMessages(library(jsonlite))

a <- pp_args()
for (k in c("params", "plan", "out")) if (is.null(a[[k]])) stop("missing --", k)
params <- fromJSON(a$params, simplifyVector = TRUE)
plan <- fromJSON(a$plan, simplifyVector = FALSE)
opt <- params$dihaploid
out <- a$out
warnings_list <- character(0)
warn <- function(...) { msg <- paste(...); warnings_list <<- c(warnings_list, msg); pp_warn(msg) }
diag <- new.env()
diag$diagnostics <- list()
results <- list(workflow = "dihaploid", version = PP_VERSION, started = format(Sys.time(), "%Y-%m-%d %H:%M:%S"), versions = pp_versions("jsonlite"))
finish <- function(status = "ok", error = NULL, hint = NULL) {
  results$status <- status
  if (!is.null(error)) results$error <- error
  if (!is.null(hint)) results$hint <- hint
  results$diagnostics <- diag$diagnostics
  results$warnings <- warnings_list
  results$finished <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  put <- function(x, f) write(toJSON(x, auto_unbox = TRUE, null = "null", na = "null", digits = NA, pretty = TRUE), f)
  put(results, paste0(out, ".results.json"))
  put(list(workflow = "dihaploid", inputs = params$inputs, dihaploid = opt, versions = results$versions, status = status, error = error,
           started = results$started, finished = results$finished, files = results$files), paste0(out, ".manifest.json"))
  if (status != "ok") { cat("ERROR:", error, "\n", file = stderr()); quit(status = 1) }
}
fail <- function(msg, hint = NULL) finish("failed", msg, hint)
stage <- function(id, label, expr, fatal = TRUE) pp_stage(diag, id, label, expr, fatal = fatal, on_fatal = fail)

num <- function(x) if (is.null(x)) NA_real_ else as.numeric(x)
cl <- do.call(rbind, lapply(plan$clones, function(p) data.frame(stock_id = num(p$stock_id), name = as.character(p$name), rate = num(p$rate),
                                                               rate_source = if (is.null(p$rate_source)) NA_character_ else p$rate_source, stringsAsFactors = FALSE)))
cl$carry <- 1
# targets: "marker" (ALT allele wanted) or "marker=REF"
want <- as.character(unlist(opt$targets))
tg <- data.frame(marker = sub("=(REF|ALT)$", "", want, ignore.case = TRUE), ref = grepl("=REF$", want, ignore.case = TRUE), stringsAsFactors = FALSE)
detail <- list()
if (!is.null(a$geno)) {
  geno <- stage("genotypes", "Reading the 4x genotypes of the clones", pp_read_geno(a$geno))
  bad <- pp_check_dosage(geno$dose, 4)
  if (length(bad)) fail(paste("The dosages do not fit ploidy 4:", paste(bad, collapse = "; ")), "Choose a protocol with tetraploid dosage calls.")
  dose <- geno$dose
  # share of heterozygous dihaploids at each parental dosage (0 to 4)
  het <- vapply(0:4, function(d) cp_gametes(d, 4)[2], 0)
  h <- apply(dose, 2, function(x) if (any(!is.na(x))) mean(het[x[!is.na(x)] + 1]) else NA_real_)
  cl$heterozygous_4x <- unname(colMeans(dose > 0 & dose < 4, na.rm = TRUE)[cl$name])
  cl$heterozygous_dh <- unname(h[cl$name])
  miss <- setdiff(tg$marker, rownames(dose))
  if (length(miss)) warn(sprintf("%d target marker(s) are not in the protocol and are ignored: %s", length(miss), paste(utils::head(miss, 5), collapse = ", ")))
  tg <- tg[!(tg$marker %in% miss), , drop = FALSE]
  if (nrow(tg)) {
    for (i in seq_len(nrow(cl))) {
      d <- if (cl$name[i] %in% colnames(dose)) dose[tg$marker, cl$name[i]] else rep(NA_integer_, nrow(tg))
      d <- ifelse(tg$ref, 4 - d, d)
      p <- vapply(d, function(x) if (is.na(x)) NA_real_ else 1 - cp_gametes(x, 4)[1], 0)
      cl$carry[i] <- if (anyNA(p)) NA else prod(p)
      detail[[i]] <- data.frame(marker = tg$marker, allele = ifelse(tg$ref, "REF", "ALT"), dosage = d, carry = p, stringsAsFactors = FALSE)
    }
    results$targets <- unname(detail)
    if (nrow(tg) > 1) warn("The chance to carry all target alleles is the product over the markers: right for unlinked markers. Alleles close together on one chromosome are inherited together (or never together).")
  }
} else if (length(want)) warn("No genotypes: the target markers are not used.")
results$n_targets <- if (is.null(a$geno)) 0 else nrow(tg)

# dihaploids to produce for k good ones with 95% confidence
k <- as.integer(opt$n_parents)
usable <- as.numeric(opt$usable)
need <- function(p) {
  if (is.na(p) || p <= 0) return(NA_real_)
  n <- k
  while (stats::pbinom(k - 1, n, p) > 0.05) { n <- n + 1; if (n > 5000) return(NA_real_) }
  n
}
cl$dihaploids <- vapply(cl$carry * usable, need, 0)
cl$flowers <- ifelse(!is.na(cl$rate) & cl$rate > 0, ceiling(cl$dihaploids / cl$rate), NA)
ord <- order(is.na(cl$flowers), cl$flowers, is.na(cl$dihaploids), cl$dihaploids, cl$name)
cl <- cl[ord, ]
if (length(detail)) results$targets <- unname(detail[ord])
utils::write.csv(cl, paste0(out, ".clones.csv"), row.names = FALSE, na = "")
results$files <- list(clones = basename(paste0(out, ".clones.csv")))
results$clones <- cl
results$n_parents <- k
results$usable <- usable
for (x in c("inducers", "s_types", "records", "pollen", "ebn")) results[[x]] <- plan[[x]]
finish()
