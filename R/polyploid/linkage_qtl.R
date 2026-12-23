# Tools for polyploids - linkage map (MAPpoly) and QTL mapping (QTLpoly or polyqtlR)
# of a biparental full-sib family.
#
# Rscript linkage_qtl.R --geno=<dosage file> --pheno=<plot phenotypes> \
#   --params=<params json> --report=<genotype report json> --out=<output prefix>
#
# Writes <out>.results.json, <out>.map.csv, <out>.qtl.csv, <out>.profile.csv,
# <out>.genoprob.rds (maps + genotype probabilities), <out>.diagnostics.csv
# (one line per stage: time, error, hint) and <out>.manifest.json (inputs,
# filters, assembly, package versions).
#
# Every stage runs through pp_stage(): a failure names the stage, keeps the
# R message and adds a hint, so a breeder sees what to change.
#
# Author: Chris Simoes <ccs263@cornell.edu>

args <- commandArgs(trailingOnly = FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "polyploid_lib.R"))
suppressPackageStartupMessages(library(jsonlite))

a <- pp_args()
for (k in c("geno", "params", "out")) if (is.null(a[[k]])) stop("missing --", k)
params <- fromJSON(a$params, simplifyVector = TRUE)
report <- if (!is.null(a$report) && file.exists(a$report)) fromJSON(a$report, simplifyVector = FALSE) else list()
out <- a$out
warnings_list <- character(0)
warn <- function(...) { msg <- paste(...); warnings_list <<- c(warnings_list, msg); pp_warn(msg) }
ncpus <- pp_ncpus(params$ncpus)
pp_log("Using", ncpus, "parallel worker(s)")
diag <- new.env()
diag$diagnostics <- list()

results <- list(workflow = "linkage_qtl", version = PP_VERSION, started = format(Sys.time(), "%Y-%m-%d %H:%M:%S"))
finish <- function(status = "ok", error = NULL, hint = NULL) {
  results$status <- status
  if (!is.null(error)) results$error <- error
  failed <- Filter(function(d) !isTRUE(d$ok), diag$diagnostics)
  if (is.null(hint) && length(failed)) hint <- failed[[length(failed)]]$hint
  if (!is.null(hint)) results$hint <- hint
  results$diagnostics <- diag$diagnostics
  results$warnings <- warnings_list
  results$finished <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  dg <- do.call(rbind, lapply(diag$diagnostics, function(d) data.frame(stage = d$stage, step = d$label, seconds = d$seconds,
                                                                     ok = d$ok, error = d$error %||% "", hint = d$hint %||% "")))
  if (!is.null(dg)) { utils::write.csv(dg, paste0(out, ".diagnostics.csv"), row.names = FALSE); results$files$diagnostics <- basename(paste0(out, ".diagnostics.csv")) }
  write(toJSON(results, auto_unbox = TRUE, null = "null", na = "null", digits = NA), paste0(out, ".results.json"))
  manifest <- list(workflow = "linkage_qtl", inputs = params$inputs, filters = params$filters, map = params$map,
                   qtl = params$qtl, ploidy = params$ploidy, pheno_summary = params$pheno_summary,
                   reference_genome = report$reference_genome,
                   genotyping_protocol = list(id = report$protocol_id, name = report$protocol_name),
                   versions = results$versions, status = status, error = error, started = results$started,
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

engine <- params$qtl$engine %||% "qtlpoly"
pkgs <- c("mappoly", if (engine == "polyqtlR") "polyqtlR" else if (engine != "none") "qtlpoly")
results$versions <- pp_versions(pkgs)
for (p in pkgs) if (!requireNamespace(p, quietly = TRUE))
  fail(paste("The R package", p, "is not installed on this server."), "Ask the site administrator to install it (see the Engines card of the page).")
suppressPackageStartupMessages(library(mappoly))

ploidy <- as.integer(params$ploidy)
if (is.na(ploidy) || ploidy < 2 || ploidy %% 2 != 0 || ploidy > 12)
  fail(sprintf("MAPpoly maps even ploidy levels from 2 to 12; this family has ploidy %s.", params$ploidy),
       "Odd ploidy (triploids, pentaploids) is not supported by MAPpoly.")

# ---------------------------------------------------------------- genotypes
geno <- stage("genotypes", "Reading the genotypes", pp_read_geno(a$geno))
p1 <- params$parents$p1
p2 <- params$parents$p2
missing_parents <- setdiff(c(p1, p2), colnames(geno$dose))
if (length(missing_parents))
  fail(paste("The genotyping protocol has no genotypes for the parent(s):", paste(missing_parents, collapse = ", ")),
       "A linkage map needs the dosages of both parents: genotype them in the same protocol, or choose another protocol.")
bad <- pp_check_dosage(geno$dose, ploidy)
if (length(bad)) fail(paste("The dosages do not fit ploidy", ploidy, ":", paste(bad, collapse = "; ")),
                      "Check the ploidy you set: the calls hold more alleles than that.")

offspring <- intersect(params$progeny, colnames(geno$dose))
results$samples <- list(progeny_requested = length(params$progeny), progeny_genotyped = length(offspring),
                        progeny_without_genotypes = setdiff(params$progeny, colnames(geno$dose)),
                        unmatched_samples = report$unmatched_samples)
if (length(offspring) < 30) fail(sprintf("Only %d progeny have genotypes; a linkage map needs at least 30.", length(offspring)),
                                 "Genotype more progeny of this family in the protocol (100 or more is better).")
if (length(offspring) < 100) warn(sprintf("Only %d progeny have genotypes: map distances and QTL positions will be imprecise.", length(offspring)))

md <- stage("mappoly_data", sprintf("Building the MAPpoly dataset (%d markers, %d progeny)", nrow(geno$dose), length(offspring)),
            pp_mappoly_data(geno, p1, p2, offspring, ploidy, tmpdir = dirname(out)))
dat <- md$data
if (md$n_no_parent > 0) warn(sprintf("%d marker(s) without a call in one of the parents were left out.", md$n_no_parent))

f <- params$filters %||% list()
n0 <- dat$n.mrk
seg <- stage("filters", "Filtering markers and individuals", {
  dat <- filter_missing(dat, type = "marker", filter.thres = as.numeric(f$marker_missing %||% 0.2), inter = FALSE)
  dat <- filter_missing(dat, type = "individual", filter.thres = as.numeric(f$ind_missing %||% 0.2), inter = FALSE)
  assign("dat", dat, envir = .GlobalEnv)
  seg_p <- if (identical(f$seg_pval, "none")) NULL else 0.05 / dat$n.mrk
  s <- if (is.null(seg_p)) make_seq_mappoly(dat, "all") else make_seq_mappoly(filter_segregation(dat, chisq.pval.thres = seg_p, inter = FALSE))
  list(seq = s, p = seg_p)
})
results$filters <- list(markers_input = md$n_input, markers_with_parents = md$n_input - md$n_no_parent,
                        markers_informative = n0, markers_after_missing = dat$n.mrk,
                        markers_after_segregation = length(seg$seq$seq.mrk.names), individuals = dat$n.ind,
                        segregation_p = seg$p)
if (length(seg$seq$seq.mrk.names) < 20) fail("Fewer than 20 markers are left after filtering: no map can be built.",
                                             "Allow more missing data per marker, or switch off the segregation filter.")

# ---------------------------------------------------------------- groups
mrk <- seg$seq$seq.mrk.names
chrom <- if (!is.null(dat$chrom)) as.character(dat$chrom[match(mrk, dat$mrk.names)]) else rep(NA, length(mrk))
use_genome <- !identical(params$map$grouping, "rf") && mean(!is.na(chrom) & chrom != "") > 0.5
if (!use_genome && !identical(params$map$grouping, "rf")) warn("Most markers have no chromosome: markers were grouped from recombination fractions.")
groups <- list()
if (use_genome) {
  if (any(is.na(chrom) | chrom == "")) warn(sprintf("%d marker(s) without a chromosome were left out.", sum(is.na(chrom) | chrom == "")))
  for (ch in unique(chrom[!is.na(chrom) & chrom != ""])) groups[[ch]] <- mrk[which(chrom == ch)]
  if (length(params$map$chromosomes)) groups <- groups[intersect(names(groups), params$map$chromosomes)]
} else {
  g <- stage("grouping", "Grouping markers from recombination fractions", {
    s <- pp_make_seq(dat, mrk)
    tpt <- est_pairwise_rf(s, ncpus = ncpus, verbose = FALSE)
    mat <- rf_list_to_matrix(tpt, verbose = FALSE)
    eg <- as.integer(params$map$expected_groups %||% NA)
    group_mappoly(mat, expected.groups = if (is.na(eg)) NULL else eg, inter = FALSE, comp.mat = FALSE, verbose = FALSE)
  })
  for (i in seq_len(g$expected.groups)) groups[[paste0("LG", i)]] <- names(which(g$groups.snp == i))
  params$map$order <- "mds"
}
groups <- groups[order(suppressWarnings(as.numeric(gsub("\\D", "", names(groups)))), names(groups))]
groups <- groups[vapply(groups, length, 1L) >= 5]
if (!length(groups)) fail("No chromosome or linkage group has 5 or more markers.", "Check the chromosome names of the markers, or group by recombination.")

# ---------------------------------------------------------------- maps
maps <- list()
tables <- list()
summ <- list()
for (gname in names(groups)) {
  m <- stage(paste0("map_", gname), sprintf("Mapping %s (%d markers)", gname, length(groups[[gname]])),
             pp_map_group(dat, groups[[gname]], order = params$map$order %||% "genome", ncpus = ncpus,
                          error = as.numeric(params$map$error %||% 0.05),
                          max_markers = as.integer(params$map$max_markers %||% 150)),
             fatal = FALSE)
  if (is.null(m)) { warn(sprintf("Group %s could not be mapped (see diagnostics).", gname)); next }
  maps[[gname]] <- m
  tb <- pp_map_table(m, gname, ploidy)
  tables[[gname]] <- tb
  summ[[gname]] <- list(group = gname, n_markers = nrow(tb), length_cM = max(tb$cM),
                        max_gap_cM = if (nrow(tb) > 1) max(diff(tb$cM)) else 0, markers_in = length(groups[[gname]]))
  if (nrow(tb) > 1 && max(diff(tb$cM)) > 20) warn(sprintf("Group %s has a gap of %.0f cM: it may be two groups, or markers are missing there.", gname, max(diff(tb$cM))))
}
if (!length(maps)) fail("No linkage group could be mapped.")
map_table <- do.call(rbind, tables)
utils::write.csv(map_table, paste0(out, ".map.csv"), row.names = FALSE)
results$map <- list(groups = unname(summ), markers = map_table, order = params$map$order %||% "genome",
                    grouping = if (use_genome) "chromosome" else "recombination")
results$files$map <- basename(paste0(out, ".map.csv"))

genoprob <- stage("genoprob", "Computing genotype probabilities",
                  lapply(maps, function(m) calc_genoprob_error(m, step = 1, error = as.numeric(params$map$error %||% 0.05), verbose = FALSE)))
saveRDS(list(maps = maps, genoprob = genoprob, ploidy = ploidy), paste0(out, ".genoprob.rds"))
results$files$genoprob <- basename(paste0(out, ".genoprob.rds"))

# ---------------------------------------------------------------- QTL
traits <- params$traits
if (engine != "none" && length(traits) && !is.null(a$pheno) && file.exists(a$pheno)) {
  ph <- stage("phenotypes", "Reading the phenotypes", utils::read.delim(a$pheno, check.names = FALSE, stringsAsFactors = FALSE))
  av <- pp_accession_values(ph, traits, params$pheno_summary %||% "mean")
  h2 <- stage("heritability", "Broad-sense heritability of the traits in the family",
              pp_heritability(ph[ph$accession %in% dat$ind.names, , drop = FALSE], traits), fatal = FALSE)
  results$heritability <- h2
  for (n in av$notes) pp_log(n)
  vals <- av$values
  ind <- dat$ind.names
  pheno <- data.frame(vals[match(ind, vals$accession), traits, drop = FALSE], check.names = FALSE)
  rownames(pheno) <- ind

  # what QTL mapping will see, trait by trait: shown on the page whatever happens next
  qin <- lapply(traits, function(t) {
    y <- pheno[[t]]
    list(trait = t, n_with_values = sum(!is.na(y)), n_mapped = length(ind),
         mean = if (any(!is.na(y))) mean(y, na.rm = TRUE) else NA, sd = if (sum(!is.na(y)) > 1) stats::sd(y, na.rm = TRUE) else NA,
         n_distinct = length(unique(y[!is.na(y)])))
  })
  results$qtl_input <- qin
  results$samples$phenotyped_without_genotypes <- setdiff(vals$accession[rowSums(!is.na(vals[, traits, drop = FALSE])) > 0], ind)
  usable <- character(0)
  for (q in qin) {
    if (q$n_with_values < 30) warn(sprintf("%s: only %d mapped progeny have values (30 needed); the trait was left out of QTL mapping.", q$trait, q$n_with_values))
    else if (is.na(q$sd) || q$sd == 0 || q$n_distinct < 3) warn(sprintf("%s: the values hardly vary (%d distinct); the trait was left out of QTL mapping.", q$trait, q$n_distinct))
    else usable <- c(usable, q$trait)
  }
  if (!length(usable)) {
    results$qtl <- list(engine = engine, skipped = TRUE, reason = "No trait has enough phenotyped progeny with varying values.")
    warn("QTL mapping was skipped: no trait has enough phenotyped progeny with varying values.")
  } else {
    pheno <- pheno[, usable, drop = FALSE]
    qtl <- NULL
    if (engine == "polyqtlR") {
      r <- stage("qtl_polyqtlR", "QTL interval mapping with polyqtlR", {
        off <- as.matrix(dat$geno.dose)
        off[off > ploidy] <- NA
        pp_polyqtlr(maps, off, data.frame(geno = ind, pheno, check.names = FALSE), ploidy,
                    perm = as.integer(params$qtl$perm %||% 100), ncpus = ncpus)
      }, fatal = FALSE)
      if (!is.null(r)) qtl <- stage("qtl_tables", "Summarising the QTL scans", pp_polyqtlr_tables(r), fatal = FALSE)
    } else {
      suppressPackageStartupMessages(library(qtlpoly))
      qd <- stage("qtlpoly_data", "QTLpoly: preparing genotype probabilities and phenotypes",
                  qtlpoly::read_data(ploidy = ploidy, geno.prob = genoprob, pheno = pheno, step = 1, verbose = FALSE), fatal = FALSE)
      mod <- if (!is.null(qd)) stage("qtlpoly_remim", "QTLpoly: random-effect multiple-QTL search (REMIM)",
                                     qtlpoly::remim(data = qd, w.size = as.numeric(params$qtl$w_size %||% 15),
                                                    sig.fwd = as.numeric(params$qtl$sig_fwd %||% 0.01),
                                                    sig.bwd = as.numeric(params$qtl$sig_bwd %||% 1e-4),
                                                    d.sint = as.numeric(params$qtl$d_sint %||% 1.5),
                                                    n.clusters = ncpus, plot = NULL, verbose = FALSE), fatal = FALSE)
      fit <- if (!is.null(mod)) stage("qtlpoly_fit", "QTLpoly: fitting the final model (variance components, h2)",
                                      qtlpoly::fit_model(data = qd, model = mod, probs = "joint", polygenes = "none", verbose = FALSE),
                                      fatal = FALSE)
      eff <- if (!is.null(fit)) stage("qtlpoly_effects", "QTLpoly: allele effects of the parents",
                                      qtlpoly::qtl_effects(ploidy = ploidy, fitted = fit, verbose = FALSE), fatal = FALSE)
      if (!is.null(mod)) {
        qtl <- stage("qtl_tables", "Summarising the QTL", {
          tb <- pp_qtlpoly_tables(list(data = qd, model = mod, fit = fit, effects = eff))
          if (!is.null(eff)) tb$effects <- lapply(eff$results, function(x) lapply(x$effects, as.data.frame))
          tb
        }, fatal = FALSE)
        if (!is.null(qtl) && is.null(qtl$qtls)) warn("QTLpoly found no QTL above the significance threshold for the selected trait(s).")
      }
    }
    if (is.null(qtl)) {
      failed <- Filter(function(d) !isTRUE(d$ok), diag$diagnostics)
      last <- if (length(failed)) failed[[length(failed)]] else NULL
      results$qtl <- list(engine = engine, failed = TRUE, stage = last$label, error = last$error, hint = last$hint)
      warn(sprintf("QTL mapping failed at '%s'. The linkage map is still available.", last$label %||% "QTL"))
    } else {
      gn <- names(maps)
      relabel <- function(d) { if (!is.null(d) && "LG" %in% names(d) && is.numeric(d$LG)) d$LG <- gn[d$LG]; d }
      qtl$qtls <- relabel(qtl$qtls)
      qtl$profile <- relabel(qtl$profile)
      results$qtl <- c(list(engine = engine, traits = usable), qtl)
      # physical regions (candidate genes), effect of each QTL and number of loci
      reg <- stage("regions", "QTL regions on the reference genome", pp_qtl_regions(qtl$qtls, map_table), fatal = FALSE)
      if (!is.null(reg)) {
        utils::write.csv(reg, paste0(out, ".regions.csv"), row.names = FALSE)
        results$regions <- reg
        results$files$regions <- basename(paste0(out, ".regions.csv"))
      }
      off <- as.matrix(dat$geno.dose)
      off[off > ploidy] <- NA
      n_loci <- list(); explained <- list(); hh <- list()
      for (t in usable) {
        qt <- if (!is.null(qtl$qtls)) qtl$qtls[qtl$qtls$trait == t, , drop = FALSE] else NULL
        n_loci[[t]] <- if (is.null(qt)) 0L else nrow(qt)
        pk <- if (!is.null(reg)) reg$peak_marker[reg$trait == t] else character(0)
        r2 <- pp_peak_r2(setNames(pheno[[t]], rownames(pheno)), off, pk)
        if (!is.null(reg) && length(pk)) results$regions$r2_peak[reg$trait == t] <- unname(r2$each[pk])
        # QTLpoly's own estimate (sum of the QTL heritabilities) when it exists
        explained[[t]] <- if (!is.null(qt) && "h2" %in% names(qt) && any(!is.na(qt$h2))) sum(qt$h2, na.rm = TRUE) else r2$joint
        hrow <- Filter(function(x) x$trait == t, h2 %||% list())
        hh[[t]] <- if (length(hrow)) hrow[[1]]$H2 else NA
      }
      results$loci <- pp_loci_summary(usable, n_loci, explained, hh)
      if (!is.null(qtl$qtls)) { utils::write.csv(qtl$qtls, paste0(out, ".qtl.csv"), row.names = FALSE); results$files$qtl <- basename(paste0(out, ".qtl.csv")) }
      if (!is.null(qtl$profile)) { utils::write.csv(qtl$profile, paste0(out, ".profile.csv"), row.names = FALSE); results$files$profile <- basename(paste0(out, ".profile.csv")) }
    }
  }
}

finish("ok")
