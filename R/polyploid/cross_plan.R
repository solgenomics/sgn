# Tools for polyploids - plan a mapping cross: which pairs of parents can be
# crossed (from the crossing records, CXGN::Polyploid::CrossPlan), which give
# an informative F1, and how large the family must be.
#
# Rscript cross_plan.R --params=<params json> --plan=<plan json> --out=<prefix>
#   [--geno=<dosage file>] [--pheno=<plot phenotypes>]
#
# Without genotypes the crosses are ordered by the crossing records only.
# Writes <out>.crosses.csv, <out>.parents.csv, <out>.results.json and
# <out>.manifest.json.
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
out <- a$out
ploidy <- as.integer(params$ploidy)
opt <- params$crossplan
warnings_list <- character(0)
warn <- function(...) { msg <- paste(...); warnings_list <<- c(warnings_list, msg); pp_warn(msg) }
diag <- new.env()
diag$diagnostics <- list()
results <- list(workflow = "crossplan", version = PP_VERSION, started = format(Sys.time(), "%Y-%m-%d %H:%M:%S"), ploidy = ploidy, versions = pp_versions("jsonlite"))
finish <- function(status = "ok", error = NULL, hint = NULL) {
  results$status <- status
  if (!is.null(error)) results$error <- error
  if (!is.null(hint)) results$hint <- hint
  results$diagnostics <- diag$diagnostics
  results$warnings <- warnings_list
  results$finished <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  put <- function(x, f) write(toJSON(x, auto_unbox = TRUE, null = "null", na = "null", digits = NA, pretty = TRUE), f)
  put(results, paste0(out, ".results.json"))
  put(list(workflow = "crossplan", inputs = params$inputs, ploidy = ploidy, crossplan = opt, versions = results$versions, status = status,
           error = error, started = results$started, finished = results$finished, files = results$files), paste0(out, ".manifest.json"))
  if (status != "ok") { cat("ERROR:", error, "\n", file = stderr()); quit(status = 1) }
}
fail <- function(msg, hint = NULL) finish("failed", msg, hint)
stage <- function(id, label, expr, fatal = TRUE) pp_stage(diag, id, label, expr, fatal = fatal, on_fatal = fail)

num <- function(x) if (is.null(x)) NA_real_ else as.numeric(x)
txt <- function(x) if (is.null(x)) NA_character_ else as.character(x)
plan <- stage("records", "Reading the crossing records", fromJSON(a$plan, simplifyVector = FALSE))
par <- do.call(rbind, lapply(plan$parents, function(p) data.frame(stock_id = num(p$stock_id), name = txt(p$name), ploidy = num(p$ploidy),
  source = txt(p$source), ebn = num(p$ebn), s_genotype = txt(p$s_genotype), female = txt(p$female), male = txt(p$male), self = txt(p$self), self_pollen = num(p$self_pollen), self_conflict = num(p$self_conflict), group = txt(p$group), stringsAsFactors = FALSE)))
dirs <- do.call(rbind, lapply(plan$directions, function(d) data.frame(female = num(d$female), male = num(d$male), status = txt(d$status), rank = num(d$rank),
  reason = txt(d$reason), crosses = num(d$evidence$n), flowers = num(d$evidence$flowers), seeds = num(d$evidence$seeds), progeny = num(d$evidence$progeny),
  seeds_per_flower = num(d$evidence$seeds_per_flower), pollen = num(d$pollen), relation = txt(d$relation), stringsAsFactors = FALSE)))
dirs$female_name <- par$name[match(dirs$female, par$stock_id)]
dirs$male_name <- par$name[match(dirs$male, par$stock_id)]
pairs <- cp_best_direction(dirs)

# ---------------------------------------------------------------- markers
targets <- as.character(unlist(opt$targets))
if (!is.null(a$geno)) {
  geno <- stage("genotypes", "Reading the genotypes of the candidate parents", pp_read_geno(a$geno))
  bad <- pp_check_dosage(geno$dose, ploidy)
  if (length(bad)) fail(paste("The dosages do not fit ploidy", ploidy, ":", paste(bad, collapse = "; ")), "Check the ploidy and the protocol.")
  dose <- geno$dose
  # a parent with almost no calls says nothing about its crosses
  low <- colnames(dose)[colMeans(!is.na(dose)) < 0.2]
  if (length(low)) warn(sprintf("%d parent(s) have calls at fewer than 20%% of the markers; their marker information is not used: %s", length(low), paste(utils::head(low, 5), collapse = ", ")))
  dose <- dose[, setdiff(colnames(dose), low), drop = FALSE]
  win <- cp_windows(geno$info)
  if (all(is.na(win))) warn("The markers have no chromosome and position: genome coverage cannot be computed.")
  pm <- cp_parent_markers(dose, ploidy)
  par$heterozygous <- pm$heterozygous[match(par$name, pm$name)]
  par$markers <- pm$called[match(par$name, pm$name)]
  info <- stage("markers", sprintf("Comparing %d crosses at %d markers", nrow(pairs), nrow(dose)), {
    do.call(rbind, lapply(seq_len(nrow(pairs)), function(i) {
      f <- pairs$female_name[i]
      m <- pairs$male_name[i]
      if (!all(c(f, m) %in% colnames(dose))) return(data.frame(markers = NA, seg_p1 = NA, seg_p2 = NA, seg_both = NA, simplex_p1 = NA, simplex_p2 = NA,
                                                               coverage_p1 = NA, coverage_p2 = NA, similarity = NA))
      as.data.frame(cp_pair_markers(dose[, f], dose[, m], ploidy, win))
    }))
  })
  pairs <- cbind(pairs, info)
  # S-locus markers (2x): the same dosages at all of them suggest the same S
  # genotype, a difference speaks against it. They guide, they do not decide:
  # only the S alleles themselves do (s_locus_genotype)
  smk <- intersect(as.character(unlist(opt$s_markers)), rownames(dose))
  gone <- setdiff(as.character(unlist(opt$s_markers)), smk)
  if (length(gone)) warn(sprintf("%d S-locus marker(s) are not in the protocol: %s", length(gone), paste(utils::head(gone, 5), collapse = ", ")))
  if (length(smk) && ploidy == 2) {
    s_ <- t(vapply(seq_len(nrow(pairs)), function(i) {
      if (!all(c(pairs$female_name[i], pairs$male_name[i]) %in% colnames(dose))) return(c(compared = 0, different = 0))
      cp_s_markers(dose[smk, pairs$female_name[i]], dose[smk, pairs$male_name[i]])
    }, c(compared = 0, different = 0)))
    pairs$s_compared <- s_[, "compared"]
    pairs$s_different <- s_[, "different"]
    same <- pairs$s_compared >= 3 & pairs$s_different == 0 & is.na(pairs$pollen) & pairs$status %in% c("expected", "unknown", "few")
    pairs$rank[same] <- pairs$rank[same] + 0.5
    pairs$reason[same] <- paste(pairs$reason[same], "The S-locus markers are identical: it may be the same S genotype, try a few pollinations first.")
    odd <- pairs$s_different > 0 & pairs$status == "same_group"
    pairs$reason[odd] <- paste(pairs$reason[odd], "But the S-locus markers differ: the group may be wrong, a test pollination is worth it.")
    results$n_s_markers <- length(smk)
  } else if (length(smk)) warn("S-locus markers are used at 2x only: at 4x S alleles seldom block a cross.")
  found <- intersect(targets, rownames(dose))
  if (length(setdiff(targets, found))) warn(sprintf("%d target marker(s) are not in the protocol: %s", length(setdiff(targets, found)), paste(utils::head(setdiff(targets, found), 5), collapse = ", ")))
  if (length(found)) {
    det <- lapply(seq_len(nrow(pairs)), function(i) {
      f <- pairs$female_name[i]
      m <- pairs$male_name[i]
      if (!all(c(f, m) %in% colnames(dose))) return(NULL)
      d <- cbind(dose[found, f], dose[found, m])
      seg <- !is.na(d[, 1]) & !is.na(d[, 2]) & ((d[, 1] > 0 & d[, 1] < ploidy) | (d[, 2] > 0 & d[, 2] < ploidy))
      data.frame(marker = found, p1 = d[, 1], p2 = d[, 2], segregates = seg,
                 expected = vapply(seq_along(found), function(k) if (!seg[k]) "" else {
                   e <- cp_progeny(d[k, 1], d[k, 2], ploidy)
                   paste(sprintf("%d: %.0f%%", which(e > 1e-9) - 1L, 100 * e[e > 1e-9]), collapse = ", ")
                 }, ""), stringsAsFactors = FALSE)
    })
    pairs$targets <- vapply(det, function(d) if (is.null(d)) NA_real_ else sum(d$segregates), 0)
    pairs$target_text <- vapply(det, function(d) if (is.null(d)) NA_character_ else paste(sprintf("%s %s x %s%s", d$marker, ifelse(is.na(d$p1), "?", d$p1), ifelse(is.na(d$p2), "?", d$p2),
                                                                                           ifelse(d$segregates, paste0(" (", d$expected, ")"), "")), collapse = "; "), "")
    results$n_targets <- length(found)
  }
} else {
  warn("No genotypes: the crosses are ordered by the crossing records only. Whether a family is informative for QTL mapping is not known.")
}

# ---------------------------------------------------------------- phenotypes
if (!is.null(a$pheno)) {
  ph <- stage("phenotypes", "Summarising the phenotypes of the parents", {
    d <- utils::read.delim(a$pheno, check.names = FALSE, stringsAsFactors = FALSE)
    lapply(stats::setNames(params$traits, params$traits), function(t) {
      v <- tapply(suppressWarnings(as.numeric(d[[t]])), d$accession, mean, na.rm = TRUE)
      v[is.finite(v)]
    })
  }, fatal = FALSE)
  results$traits <- unname(lapply(names(ph), function(t) {
    v <- ph[[t]]
    list(trait = t, sd = stats::sd(v), values = lapply(par$name, function(n) if (n %in% names(v)) unname(v[n]) else NA))
  }))
  for (t in names(ph)) par[[t]] <- as.numeric(ph[[t]][match(par$name, names(ph[[t]]))])
}

# ---------------------------------------------------------------- family size
n_target <- as.integer(opt$n_progeny)
keep <- as.numeric(opt$germination)
overall <- num(plan$seeds_per_flower)
rate <- ifelse(!is.na(pairs$seeds_per_flower) & pairs$seeds_per_flower > 0, pairs$seeds_per_flower, overall)
pairs$rate_source <- ifelse(!is.na(pairs$seeds_per_flower) & pairs$seeds_per_flower > 0, "this cross", if (is.na(overall)) NA else "all records")
pairs$flowers_needed <- ifelse(pairs$rank <= 4 & !is.na(rate) & rate > 0, ceiling(n_target / keep / rate), NA)
h2 <- c(0.05, 0.1, 0.15, 0.2, 0.3)
sizes <- sort(unique(c(100, 200, 300, 400, n_target)))
results$family <- list(n_progeny = n_target, germination = keep, seeds_needed = ceiling(n_target / keep), seeds_per_flower = overall, alpha = 1e-4, sizes = sizes,
                       power = lapply(h2, function(h) list(h2 = h, needed = cp_needed(h, ploidy), power = vapply(sizes, cp_power, 0, h2 = h, ploidy = ploidy))))

pairs <- cp_rank(pairs)
pairs$order <- seq_len(nrow(pairs))
cols_ <- setdiff(names(pairs), c("female", "male", "rank"))
utils::write.csv(pairs[, c("order", "female_name", "male_name", setdiff(cols_, c("order", "female_name", "male_name")))], paste0(out, ".crosses.csv"), row.names = FALSE, na = "")
utils::write.csv(par, paste0(out, ".parents.csv"), row.names = FALSE, na = "")
results$files <- list(crosses = basename(paste0(out, ".crosses.csv")), parents = basename(paste0(out, ".parents.csv")))
results$parents <- par[, intersect(c("stock_id", "name", "ploidy", "source", "ebn", "s_genotype", "female", "male", "self", "self_pollen", "self_conflict", "group", "heterozygous", "markers"), names(par))]
results$n_pairs <- nrow(pairs)
results$pairs <- utils::head(pairs, 200)
results$directions <- dirs[, c("female", "male", "status", "reason", "flowers", "seeds", "progeny")]
results$groups <- plan$groups
results$counts <- plan$counts
results$min_flowers <- plan$min_flowers
finish()
