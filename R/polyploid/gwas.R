# Tools for polyploids - dosage-aware association mapping with GWASpoly
#
# Rscript gwas.R --geno=<dosage file> --pheno=<plot phenotypes> \
#   --params=<params json> --report=<genotype report json> --out=<output prefix>
#
# Writes <out>.results.json, <out>.gwas.csv (every marker, trait and model),
# <out>.qtl.csv (significant markers), <out>.kinship.csv when the AGHmatrix
# relationship matrix is used, and <out>.manifest.json (inputs, filters,
# assembly, package versions).
#
# Author: Chris Simoes <ccs263@cornell.edu>

args <- commandArgs(trailingOnly = FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "polyploid_lib.R"))
suppressPackageStartupMessages(library(jsonlite))

a <- pp_args()
for (k in c("geno", "pheno", "params", "out")) if (is.null(a[[k]])) stop("missing --", k)
params <- fromJSON(a$params, simplifyVector = TRUE)
report <- if (!is.null(a$report) && file.exists(a$report)) fromJSON(a$report, simplifyVector = FALSE) else list()
out <- a$out
warnings_list <- character(0)
warn <- function(...) { msg <- paste(...); warnings_list <<- c(warnings_list, msg); pp_warn(msg) }
ncpus <- pp_ncpus(params$ncpus)
pp_log("Using", ncpus, "parallel worker(s)")
g <- params$gwas %||% list()

diag <- new.env()
diag$diagnostics <- list()

results <- list(workflow = "gwas", version = PP_VERSION, started = format(Sys.time(), "%Y-%m-%d %H:%M:%S"))
finish <- function(status = "ok", error = NULL, hint = NULL) {
  results$status <- status
  if (!is.null(error)) results$error <- error
  failed <- Filter(function(d) !isTRUE(d$ok), diag$diagnostics)
  if (is.null(hint) && length(failed)) hint <- failed[[length(failed)]]$hint
  if (!is.null(hint)) results$hint <- hint
  results$diagnostics <- diag$diagnostics
  dg <- do.call(rbind, lapply(diag$diagnostics, function(d) data.frame(stage = d$stage, step = d$label, seconds = d$seconds,
                                                                     ok = d$ok, error = d$error %||% "", hint = d$hint %||% "")))
  if (!is.null(dg)) { utils::write.csv(dg, paste0(out, ".diagnostics.csv"), row.names = FALSE); results$files$diagnostics <- basename(paste0(out, ".diagnostics.csv")) }
  results$warnings <- warnings_list
  results$finished <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  write(toJSON(results, auto_unbox = TRUE, null = "null", na = "null", digits = NA), paste0(out, ".results.json"))
  manifest <- list(workflow = "gwas", inputs = params$inputs, filters = params$filters, gwas = g,
                   ploidy = params$ploidy, pheno_summary = params$pheno_summary,
                   reference_genome = report$reference_genome,
                   genotyping_protocol = list(id = report$protocol_id, name = report$protocol_name),
                   versions = results$versions, status = status, started = results$started,
                   finished = results$finished, files = results$files)
  write(toJSON(manifest, auto_unbox = TRUE, null = "null", na = "null", pretty = TRUE), paste0(out, ".manifest.json"))
  if (status != "ok") {
    cat("ERROR:", error, "\n", file = stderr())
    if (!is.null(hint)) cat("HINT:", hint, "\n", file = stderr())
    quit(status = 1)
  }
}
fail <- function(msg, hint = NULL) finish("failed", msg, hint)
stage <- function(id, label, expr, fatal = TRUE) pp_stage(diag, id, label, expr, fatal = fatal, on_fatal = fail)

use_agh <- identical(g$kinship, "agh")
results$versions <- pp_versions(c("GWASpoly", if (use_agh) "AGHmatrix"))
for (p in c("GWASpoly", if (use_agh) "AGHmatrix")) if (!requireNamespace(p, quietly = TRUE)) fail(paste("The R package", p, "is not installed on this server."))

ploidy <- as.integer(params$ploidy)
if (is.na(ploidy) || ploidy < 2 || ploidy > 12) fail(sprintf("GWASpoly needs a ploidy from 2 to 12 (got %s).", params$ploidy))
models <- intersect(g$models %||% c("additive", "1-dom"),
                    c("additive", "general", "1-dom", "2-dom", "3-dom", "diplo-additive", "diplo-general"))
max_dom <- floor(ploidy / 2)
dom_ok <- !grepl("^([0-9])-dom$", models) | as.integer(sub("-dom$", "", models)) <= max_dom
if (any(!dom_ok)) { warn("Dominance model(s) not defined at ploidy", ploidy, "were left out:", paste(models[!dom_ok], collapse = ", ")); models <- models[dom_ok] }
if (!length(models)) fail("No supported GWAS model was selected.")

# ---------------------------------------------------------------- genotypes
geno <- stage("genotypes", "Reading the genotypes", pp_read_geno(a$geno))
bad <- pp_check_dosage(geno$dose, ploidy)
if (length(bad)) fail(paste("The dosages do not fit ploidy", ploidy, ":", paste(bad, collapse = "; ")))
if (any(is.na(geno$info$chrom) | geno$info$chrom == "" | is.na(geno$info$pos)))
  warn(sum(is.na(geno$info$chrom) | geno$info$chrom == "" | is.na(geno$info$pos)), "marker(s) without chromosome or position were left out.")
keep <- !(is.na(geno$info$chrom) | geno$info$chrom == "" | is.na(geno$info$pos))
if (!any(keep)) fail("None of the markers has a chromosome and a position, and GWAS needs them (Manhattan plot, LOCO, loci).",
                     "This protocol was loaded without marker details (old format). Reload the genotypes from a VCF with CHROM and POS, or use another protocol.")
geno$info <- geno$info[keep, ]
geno$dose <- geno$dose[keep, , drop = FALSE]

f <- params$filters %||% list()
sm <- pp_geno_summary(geno$dose, ploidy)
keep_m <- sm$marker_missing <= as.numeric(f$marker_missing %||% 0.2)
geno$info <- geno$info[keep_m, ]
geno$dose <- geno$dose[keep_m, , drop = FALSE]
keep_s <- colMeans(is.na(geno$dose)) <= as.numeric(f$ind_missing %||% 0.2)
dropped_samples <- colnames(geno$dose)[!keep_s]
geno$dose <- geno$dose[, keep_s, drop = FALSE]
results$filters <- list(markers_input = length(keep), markers_with_position = sum(keep), markers_after_missing = sum(keep_m),
                        samples_input = length(keep_s), samples_after_missing = sum(keep_s),
                        samples_dropped_missing = dropped_samples, maf = as.numeric(f$maf %||% 0.05))

# ---------------------------------------------------------------- phenotypes
traits <- params$traits
ph <- stage("phenotypes", "Reading the phenotypes", utils::read.delim(a$pheno, check.names = FALSE, stringsAsFactors = FALSE))
summary_method <- params$pheno_summary %||% "mean"
fixed <- NULL
fixed_type <- NULL
if (summary_method == "plots") {
  # every plot is a record, the trial is a fixed effect (as in the GWASpoly examples)
  pheno <- data.frame(accession = ph$accession, ph[, traits, drop = FALSE], trial = as.character(ph$trial), check.names = FALSE)
  for (t in traits) pheno[[t]] <- suppressWarnings(as.numeric(pheno[[t]]))
  if (length(unique(pheno$trial)) > 1) { fixed <- "trial"; fixed_type <- "factor" } else pheno$trial <- NULL
} else {
  av <- pp_accession_values(ph, traits, summary_method)
  for (n in av$notes) pp_log(n)
  pheno <- av$values
}
mt <- pp_match_samples(unique(pheno$accession[rowSums(!is.na(pheno[, traits, drop = FALSE])) > 0]), colnames(geno$dose))
results$samples <- list(phenotyped = length(unique(pheno$accession)), genotyped = ncol(geno$dose), used = length(mt$both),
                        phenotyped_without_genotypes = mt$pheno_only, genotyped_without_phenotypes = length(mt$geno_only),
                        unmatched_samples = report$unmatched_samples)
if (length(mt$both) < 30) fail(sprintf("Only %d accessions have both genotypes and phenotypes; GWAS needs at least 30 (a few hundred is better).", length(mt$both)))
if (length(mt$both) < 100) warn(sprintf("Only %d accessions have both genotypes and phenotypes: the power to find associations is low.", length(mt$both)))
pheno <- pheno[pheno$accession %in% mt$both, , drop = FALSE]
geno$dose <- geno$dose[, mt$both, drop = FALSE]

# ---------------------------------------------------------------- kinship
K <- NULL
if (use_agh) {
  K <- stage("kinship", sprintf("Relationship matrix with AGHmatrix (VanRaden, ploidy %d)", ploidy), pp_agh_G(t(geno$dose), ploidy), fatal = FALSE)
  if (is.null(K)) warn("AGHmatrix failed (see diagnostics): the GWASpoly kinship was used.")
  if (!is.null(K)) {
    utils::write.csv(K, paste0(out, ".kinship.csv"))
    results$files$kinship <- basename(paste0(out, ".kinship.csv"))
  }
}

# ---------------------------------------------------------------- GWAS
gp <- stage("gwaspoly", sprintf("GWASpoly: %d accessions, %d markers, models %s", length(mt$both), nrow(geno$dose), paste(models, collapse = ", ")),
            pp_gwaspoly(geno, pheno, traits, ploidy, models = models, fixed = fixed, fixed_type = fixed_type,
                           n_pc = as.integer(g$n_pc %||% 0), maf = as.numeric(f$maf %||% 0.05),
                           loco = isTRUE(g$loco) && is.null(K), threshold = g$threshold %||% "M.eff",
                           level = as.numeric(g$level %||% 0.05), n_perm = as.integer(g$n_perm %||% 1000),
                        K = K, ncpus = ncpus, tmpdir = dirname(out)))

tb <- pp_gwaspoly_table(gp)
utils::write.csv(tb, paste0(out, ".gwas.csv"), row.names = FALSE)
sig <- tb[tb$significant, , drop = FALSE]
sig <- sig[order(sig$trait, -sig$score), , drop = FALSE]
utils::write.csv(sig, paste0(out, ".qtl.csv"), row.names = FALSE)
results$files <- c(results$files, list(gwas = basename(paste0(out, ".gwas.csv")), qtl = basename(paste0(out, ".qtl.csv"))))

# figures drawn by GWASpoly (the page also draws interactive ones from the scores)
plots <- list()
addplot <- function(x) if (!is.null(x)) plots[[length(plots) + 1]] <<- x
addplot(pp_png(out, "traits", "Distribution of the trait values used", "Phenotypes",
               pp_plot_traits(pheno, traits), height = 300 + 300 * ceiling(length(traits) / 3)))
addplot(pp_png(out, "dosages", "Dosage classes of the panel", "Genotypes", pp_plot_dosages(geno$dose, ploidy, "Dosage classes of the panel calls"), height = 600))
for (t in traits) {
  addplot(pp_png(out, paste0("manhattan_", t), sprintf("%s: Manhattan plot, all models (GWASpoly)", t), "GWAS",
                 GWASpoly::manhattan.plot(data = gp, traits = t), height = 700))
  addplot(pp_png(out, paste0("qq_", t), sprintf("%s: QQ plot, all models (GWASpoly)", t), "GWAS",
                 GWASpoly::qq.plot(data = gp, trait = t), width = 900, height = 800))
}
addplot(pp_png(out, "ld", "Linkage disequilibrium decay (GWASpoly)", "Genotypes",
               GWASpoly::LD.plot(gp, max.pair = 10000), width = 1000, height = 700))
if (!is.null(K)) addplot(pp_png(out, "kinship", "Relationship matrix (AGHmatrix, VanRaden)", "Genotypes", {
  o <- stats::hclust(stats::as.dist(1 - stats::cor(K)))$order
  graphics::image(K[o, o], col = grDevices::hcl.colors(50, "YlGnBu", rev = TRUE), axes = FALSE, main = "Relationship matrix (ordered by clustering)")
}, width = 900, height = 900))
results$plots <- plots

# compact arrays for the Manhattan and QQ plots
map <- gp@map
results$markers <- list(marker = map$Marker, chrom = as.character(map$Chrom), pos = map$Position)
results$scores <- lapply(setNames(names(gp@scores), names(gp@scores)), function(t) {
  sc <- gp@scores[[t]]
  lapply(setNames(colnames(sc), colnames(sc)), function(m) round(as.numeric(sc[, m]), 4))
})
results$thresholds <- lapply(setNames(rownames(gp@threshold), rownames(gp@threshold)), function(t) as.list(gp@threshold[t, ]))
# heritability, loci (significant markers merged by distance), candidate regions
ph_h2 <- if (summary_method == "plots") pheno else utils::read.delim(a$pheno, check.names = FALSE, stringsAsFactors = FALSE)
if (summary_method == "plots") ph_h2$trial <- ph_h2$trial %||% "t1"
h2 <- stage("heritability", "Broad-sense heritability of the traits", pp_heritability(ph_h2[ph_h2$accession %in% mt$both, , drop = FALSE], traits), fatal = FALSE)
results$heritability <- h2
window <- as.numeric(g$window %||% 250000)
loci <- stage("loci", "Merging significant markers into loci", pp_gwas_loci(sig, geno, if (summary_method == "plots") pheno else pheno, window), fatal = FALSE)
if (!is.null(loci)) {
  utils::write.csv(loci, paste0(out, ".regions.csv"), row.names = FALSE)
  results$regions <- loci
  results$files$regions <- basename(paste0(out, ".regions.csv"))
}
n_loci <- list(); explained <- list(); hh <- list()
for (t in traits) {
  lt <- if (!is.null(loci)) loci[loci$trait == t, , drop = FALSE] else NULL
  n_loci[[t]] <- if (is.null(lt)) 0L else nrow(lt)
  yv <- stats::aggregate(pheno[[t]], list(acc = pheno$accession), mean, na.rm = TRUE)
  explained[[t]] <- if (!is.null(lt) && nrow(lt)) pp_peak_r2(setNames(yv$x, yv$acc), geno$dose, lt$peak_marker)$joint else NA
  hrow <- Filter(function(x) x$trait == t, h2 %||% list())
  hh[[t]] <- if (length(hrow)) hrow[[1]]$H2 else NA
}
results$loci <- pp_loci_summary(traits, n_loci, explained, hh)
results$window <- window
results$significant <- utils::head(sig, 500)
results$n_significant <- nrow(sig)
results$settings <- list(models = models, kinship = if (is.null(K)) (if (isTRUE(g$loco)) "GWASpoly (LOCO)" else "GWASpoly") else "AGHmatrix VanRaden",
                         n_pc = as.integer(g$n_pc %||% 0), threshold = g$threshold %||% "M.eff", level = as.numeric(g$level %||% 0.05),
                         fixed = fixed, pheno_summary = summary_method)
results$phenotypes <- lapply(traits, function(t) list(trait = t, n = sum(!is.na(pheno[[t]])), mean = mean(pheno[[t]], na.rm = TRUE),
                                                      sd = stats::sd(pheno[[t]], na.rm = TRUE)))
finish("ok")
