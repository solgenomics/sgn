# Tools for polyploids - linkage map (MAPpoly) and QTL mapping (QTLpoly or polyqtlR)
# of a biparental full-sib family.
#
# Rscript linkage_qtl.R --geno=<dosage file> --pheno=<plot phenotypes> \
#   --params=<params json> --report=<genotype report json> --out=<output prefix>
#   [--counts=<vcf>]  instead of --geno: read counts; the dosages are called with
#                     updog (F1 model), then MAPpoly phases them
#   [--stored_map=<rds of a stored map>]  QTL on a map saved in Breedbase: the
#                                         genotypes and the mapping are skipped
#   [--reference_map=<csv>]               groups and marker order from a reference
#                                         linkage map (params$map$grouping 'reference')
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
for (k in c("params", "out")) if (is.null(a[[k]])) stop("missing --", k)
if (is.null(a$geno) && is.null(a$counts) && is.null(a$stored_map)) stop("missing --geno (or --counts, --stored_map)")
params <- fromJSON(a$params, simplifyVector = TRUE)
report <- if (!is.null(a$report) && file.exists(a$report)) fromJSON(a$report, simplifyVector = FALSE) else list()
# a run on a stored map has no genotype report: the map's protocol is in the inputs
if (!length(report)) report <- list(reference_genome = params$inputs$reference_genome, protocol_id = params$inputs$protocol_id,
                                    protocol_name = params$inputs$protocol_name)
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
if (engine == "polyqtlR" && !is.na(suppressWarnings(as.integer(params$ploidy))) && as.integer(params$ploidy) > 6)
  fail(sprintf("polyqtlR computes IBD probabilities with a hidden Markov model only for ploidy 2, 4 and 6 (this family: %s).", params$ploidy),
       "Choose QTLpoly: it uses the MAPpoly HMM genotype probabilities, which work at any even ploidy.")
pkgs <- c("mappoly", if (!is.null(a$counts)) c("updog", "vcfR"), if (engine == "polyqtlR") "polyqtlR" else if (engine != "none") "qtlpoly")
results$versions <- pp_versions(pkgs)
for (p in pkgs) if (!requireNamespace(p, quietly = TRUE))
  fail(paste("The R package", p, "is not installed on this server."), "Ask the site administrator to install it (see the Engines card of the page).")
suppressPackageStartupMessages(library(mappoly))

ploidy <- as.integer(params$ploidy)
if (is.na(ploidy) || ploidy < 2 || ploidy %% 2 != 0 || ploidy > 12)
  fail(sprintf("MAPpoly maps even ploidy levels from 2 to 12; this family has ploidy %s.", params$ploidy),
       "Odd ploidy (triploids, pentaploids) is not supported by MAPpoly.")

if (is.null(a$stored_map)) {
  # ---------------------------------------------------------------- genotypes
  counts <- if (!is.null(a$counts)) stage("counts", "Reading the read counts", pp_read_counts(a$counts))
  geno <- if (is.null(counts)) stage("genotypes", "Reading the genotypes", pp_read_geno(a$geno))
  sampled <- if (is.null(counts)) colnames(geno$dose) else colnames(counts$ref)[colSums(counts$size, na.rm = TRUE) > 0]
  p1 <- params$parents$p1
  p2 <- params$parents$p2
  missing_parents <- setdiff(c(p1, p2), sampled)
  if (length(missing_parents))
    fail(paste("The genotyping protocol has no genotypes for the parent(s):", paste(missing_parents, collapse = ", ")),
         "A linkage map needs the dosages of both parents: genotype them in the same protocol, or choose another protocol.")
  bad <- if (is.null(counts)) pp_check_dosage(geno$dose, ploidy)
  if (length(bad)) fail(paste("The dosages do not fit ploidy", ploidy, ":", paste(bad, collapse = "; ")),
                        "Check the ploidy you set: the calls hold more alleles than that.")

  offspring <- intersect(params$progeny, sampled)
  results$samples <- list(progeny_requested = length(params$progeny), progeny_genotyped = length(offspring),
                          progeny_without_genotypes = setdiff(params$progeny, sampled),
                          unmatched_samples = report$unmatched_samples)
  if (length(offspring) < 30) fail(sprintf("Only %d progeny have genotypes; a linkage map needs at least 30.", length(offspring)),
                                   "Genotype more progeny of this family in the protocol (100 or more is better).")
  if (length(offspring) < 100) warn(sprintf("Only %d progeny have genotypes: map distances and QTL positions will be imprecise.", length(offspring)))

  if (!is.null(counts)) {
    min_prob <- as.numeric(params$dosage$min_prob %||% 0.95)
    if (counts$multi > 0) warn(sprintf("%d multi-allelic count(s) were ignored (only biallelic SNPs).", counts$multi))
    geno <- stage("dosage", sprintf("Calling dosages with updog (F1 model): %d markers, %d progeny, %d core(s)", nrow(counts$ref), length(offspring), ncpus),
                  pp_call_f1(counts, p1, p2, offspring, ploidy, min_prob = min_prob, max_missing = as.numeric(params$filters$marker_missing %||% 0.2), ncpus = ncpus))
    if (!nrow(geno$dose)) fail("No marker could be called reliably in this family.", "Check the parents, the ploidy and the read depth of the VCF.")
    results$dosage <- list(engine = "updog", model = "f1", min_prob = min_prob, markers_input = geno$n_input, few_reads = geno$n_low,
                           misclassified = geno$n_mis, markers_called = nrow(geno$dose), call_rate = mean(!is.na(geno$dose)))
    pp_write_calls(paste0(out, ".calls.vcf"), geno$dose, geno$info, ploidy, paste("updog", results$versions[["updog"]]))
    results$files$calls <- basename(paste0(out, ".calls.vcf"))
  }

  # optional: progeny that are not an F1 of P1 x P2 (by their dosages)
  pop_check <- NULL
  if (isTRUE(params$population_check$on)) {
    thr <- as.numeric(params$population_check$max_incompatible %||% 0.05)
    pop_check <- stage("population", sprintf("Checking the progeny against the parental dosages (max %.0f%% incompatible markers)", 100 * thr),
                       pp_population_check(geno$dose, p1, p2, offspring, ploidy, max_rate = thr), fatal = FALSE)
    if (!is.null(pop_check)) {
      flagged <- pop_check$individual[pop_check$removed]
      kept_anyway <- length(flagged) > 0.5 * length(offspring)
      if (kept_anyway) {
        warn(sprintf("%d of %d progeny are incompatible with %s x %s: most of the family does not fit these parents. Check the parents (wrong or swapped samples, another cross); nobody was removed.",
                     length(flagged), length(offspring), p1, p2))
        pop_check$removed <- FALSE
      } else if (length(flagged)) {
        warn(sprintf("%d progeny are not an F1 of %s x %s by their dosages and were removed: %s", length(flagged), p1, p2,
                     paste(utils::head(paste0(flagged, " (", pop_check$likely[pop_check$removed], ")"), 5), collapse = "; ")))
        offspring <- setdiff(offspring, flagged)
      }
      utils::write.csv(pop_check, paste0(out, ".population.csv"), row.names = FALSE)
      results$files$population <- basename(paste0(out, ".population.csv"))
      results$population <- list(max_incompatible = thr, n_checked = nrow(pop_check), n_removed = sum(pop_check$removed),
                                 most_incompatible = kept_anyway, pedigree = params$population_check$pedigree,
                                 individuals = pop_check)
      results$samples$progeny_after_population_check <- length(offspring)
      if (length(offspring) < 30) fail(sprintf("Only %d progeny are left after the population check; a linkage map needs at least 30.", length(offspring)),
                                       "Raise the incompatibility limit, or check the parents and the family.")
    }
  }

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
  # a chromosome that loses many markers to the filter may be really distorted
  # (an S locus in a half-compatible 2x cross, a lethal allele): say it, since
  # no QTL can be found there
  dist <- pp_distorted_chromosomes(dat$mrk.names, dat$chrom, seg$seq$seq.mrk.names)
  if (!is.null(seg$p) && nrow(dist)) {
    results$filters$distorted <- dist
    warn(sprintf("The segregation filter removed many markers of chromosome %s. This can be real distortion (the S locus in a diploid cross, a lethal allele) and not bad markers: QTL there cannot be found. Run again without 'Remove distorted markers' to look at it.",
                 paste(sprintf("%s (%d of %d)", dist$chrom, dist$removed, dist$markers), collapse = ", ")))
  }
  if (length(seg$seq$seq.mrk.names) < 20) fail("Fewer than 20 markers are left after filtering: no map can be built.",
                                               "Allow more missing data per marker, or switch off the segregation filter.")

  # ---------------------------------------------------------------- groups
  mrk <- seg$seq$seq.mrk.names
  chrom <- if (!is.null(dat$chrom)) as.character(dat$chrom[match(mrk, dat$mrk.names)]) else rep(NA, length(mrk))
  use_genome <- !(params$map$grouping %||% "chromosome") %in% c("rf", "reference") && mean(!is.na(chrom) & chrom != "") > 0.5
  if (!use_genome && !(params$map$grouping %||% "chromosome") %in% c("rf", "reference")) warn("Most markers have no chromosome: markers were grouped from recombination fractions.")
  groups <- list()
  if (identical(params$map$grouping, "reference")) {
    # groups and marker order of a reference linkage map stored in Breedbase
    use_genome <- FALSE
    rm_ <- stage("reference", "Placing the markers on the reference linkage map", {
      ref <- utils::read.csv(a$reference_map, stringsAsFactors = FALSE, colClasses = c(group = "character", marker = "character", chrom = "character"))
      ref$chrom[!is.na(ref$chrom) & ref$chrom == ""] <- NA
      ref$bp <- suppressWarnings(as.numeric(ref$bp))
      pos <- if (!is.null(dat$genome.pos)) dat$genome.pos[match(mrk, dat$mrk.names)] else NULL
      pp_reference_match(mrk, chrom, pos, ref)
    })
    hit <- rm_[!is.na(rm_$group), ]
    results$reference_map <- list(map_id = params$map$reference_map_id, name = params$map$reference_map_name,
                                  markers = length(mrk), placed = nrow(hit), by_name = sum(hit$by == "name"),
                                  by_position = sum(hit$by == "position"))
    if (nrow(hit) < 20)
      fail(sprintf("Only %d of the %d markers are on the reference map '%s' (matched by marker name, or by chromosome and position).",
                   nrow(hit), length(mrk), params$map$reference_map_name %||% ""),
           "The genotyping markers must share names (or genome positions on the same assembly) with the reference map; otherwise group by chromosome or by recombination.")
    if (nrow(hit) < length(mrk)) warn(sprintf("%d of %d markers are not on the reference map and were left out.", length(mrk) - nrow(hit), length(mrk)))
    hit <- hit[order(hit$cM), ]
    for (g in unique(hit$group)) groups[[g]] <- hit$marker[hit$group == g]
    params$map$order <- "reference"
  } else if (use_genome) {
    if (any(is.na(chrom) | chrom == "")) warn(sprintf("%d marker(s) without a chromosome were left out.", sum(is.na(chrom) | chrom == "")))
    for (ch in unique(chrom[!is.na(chrom) & chrom != ""])) groups[[ch]] <- mrk[which(chrom == ch)]
    if (length(params$map$chromosomes)) groups <- groups[intersect(names(groups), params$map$chromosomes)]
  } else {
    g <- stage("grouping", "Grouping markers from recombination fractions", {
      s <- pp_make_seq(dat, mrk)
      tpt <- est_pairwise_rf(s, ncpus = ncpus, verbose = FALSE)
      mat <- rf_list_to_matrix(tpt, verbose = FALSE)
      pp_group_markers(mat$rec.mat, mat$lod.mat, params$map$expected_groups %||% NA, chrom[match(rownames(mat$rec.mat), mrk)])
    })
    groups <- g$groups
    pp_log(sprintf("%d linkage groups (%s): %s", length(groups), if (g$auto) "number chosen from the data" else paste(g$expected, "expected"),
                   paste(sprintf("%s %d markers", names(groups), lengths(groups)), collapse = ", ")))
    if (!g$auto && length(groups) != g$expected)
      warn(sprintf("%d linkage groups were expected, but the markers form %d.", g$expected, length(groups)))
    if (length(g$stray))
      warn(sprintf("%d marker(s) are not linked to any group of 5 or more markers and were left out: %s", length(g$stray), paste(utils::head(g$stray, 5), collapse = ", ")))
    for (x in names(g$mixed))
      warn(sprintf("%s has markers of chromosomes %s: these may be joined by mistake. Try a larger number of expected groups, or group by chromosome.", x, paste(g$mixed[[x]], collapse = ", ")))
    params$map$order <- "mds"
  }
  groups <- groups[order(suppressWarnings(as.numeric(gsub("\\D", "", names(groups)))), names(groups))]
  groups <- groups[vapply(groups, length, 1L) >= 5]
  if (!length(groups)) fail("No chromosome or linkage group has 5 or more markers.", "Check the chromosome names of the markers, or group by recombination.")

  # ---------------------------------------------------------------- maps
  pp_event("groups", names = I(names(groups)), markers = I(unname(pmin(lengths(groups), as.integer(params$map$max_markers %||% 150)))))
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
    if (nrow(tb) < 0.5 * min(length(groups[[gname]]), as.integer(params$map$max_markers %||% 150)))
      warn(sprintf("Group %s: only %d of %d markers could be phased. Its map may cover part of the chromosome only.", gname, nrow(tb), length(groups[[gname]])))
    if (nrow(tb) > 1 && max(diff(tb$cM)) > 20) warn(sprintf("Group %s has a gap of %.0f cM: it may be two groups, or markers are missing there.", gname, max(diff(tb$cM))))
  }
  if (!length(maps)) fail("No linkage group could be mapped.")
  map_table <- do.call(rbind, tables)
  utils::write.csv(map_table, paste0(out, ".map.csv"), row.names = FALSE)
  results$map <- list(groups = unname(summ), markers = map_table, order = params$map$order %||% "genome",
                      grouping = if (identical(params$map$grouping, "reference")) "reference map" else if (use_genome) "chromosome" else "recombination")
  results$files$map <- basename(paste0(out, ".map.csv"))

  genoprob <- stage("genoprob", "Computing genotype probabilities",
                    lapply(maps, function(m) calc_genoprob_error(m, step = 1, error = as.numeric(params$map$error %||% 0.05), verbose = FALSE)))
  results$map$individuals <- dat$ind.names
  # everything a later QTL run needs (Save map stores this file in Breedbase)
  saveRDS(list(maps = maps, genoprob = genoprob, ploidy = ploidy, dat = dat, map_table = map_table,
               map_summary = results$map[c("groups", "order", "grouping")], filters = results$filters, samples = results$samples,
               parents = list(p1 = p1, p2 = p2), progeny = dat$ind.names, error = as.numeric(params$map$error %||% 0.05),
               versions = results$versions, created = format(Sys.time(), "%Y-%m-%d %H:%M:%S")),
          paste0(out, ".genoprob.rds"))
  results$files$genoprob <- basename(paste0(out, ".genoprob.rds"))
} else {
  # ---------------------------------------------------------------- stored map
  st <- stage("stored_map", "Reading the stored linkage map", readRDS(a$stored_map))
  if (!identical(as.integer(st$ploidy), ploidy)) fail(sprintf("The stored map has ploidy %s, not %d.", st$ploidy, ploidy))
  maps <- st$maps; genoprob <- st$genoprob; dat <- st$dat; map_table <- st$map_table
  p1 <- st$parents$p1; p2 <- st$parents$p2
  results$map <- c(st$map_summary, list(markers = map_table, stored = params$stored_map, individuals = dat$ind.names))
  results$filters <- st$filters
  results$samples <- st$samples
  pp_log(sprintf("Stored map: %d group(s), %d markers, %d progeny (built %s)", length(maps), nrow(map_table), length(dat$ind.names), st$created %||% "?"))
  utils::write.csv(map_table, paste0(out, ".map.csv"), row.names = FALSE)
  results$files$map <- basename(paste0(out, ".map.csv"))
}

pp_event("maps", names = I(names(maps)), length_cM = I(unname(vapply(names(maps), function(g) max(map_table$cM[as.character(map_table$group) == g]), 1))))

# figures drawn by MAPpoly
plots <- list()
addplot <- function(x) if (!is.null(x)) plots[[length(plots) + 1]] <<- x
addplot(pp_png(out, "map_list", "Linkage maps with the parental phases (MAPpoly)", "Linkage map",
               mappoly::plot_map_list(maps, col = "ggstyle"), height = 900))
if (exists("pop_check") && !is.null(pop_check)) {
  addplot(pp_png(out, "population", "Progeny vs the parental dosages: share of incompatible markers", "Mapping population", {
    o <- order(pop_check$rate)
    graphics::plot(pop_check$rate[o] * 100, pch = 19, cex = 0.7, col = ifelse(pop_check$removed[o], "#c0392b", "#2c7fb8"),
                   xlab = "Progeny (sorted)", ylab = "Incompatible markers (%)", main = sprintf("%s x %s", p1, p2))
    graphics::abline(h = 100 * results$population$max_incompatible, lty = 2, col = "grey40")
    graphics::legend("topleft", c("F1 of P1 x P2", "removed"), pch = 19, col = c("#2c7fb8", "#c0392b"), bty = "n")
  }, height = 700))
}
addplot(pp_png(out, "dataset", "Marker dosages of the parents and segregation (MAPpoly dataset)", "Linkage map", plot(dat), height = 900))
for (gname in names(maps)) {
  addplot(pp_png(out, paste0("map_", gname), sprintf("Group %s: homologs of both parents (MAPpoly)", gname), "Linkage map",
                 plot(maps[[gname]], mrk.names = FALSE, cex = 0.7), height = 700))
}
addplot(pp_png(out, "dosages", "Dosage classes of the progeny", "Linkage map", {
  d <- as.matrix(dat$geno.dose); d[d > ploidy] <- NA; pp_plot_dosages(d, ploidy, "Dosage classes of the progeny calls")
}, height = 600))
results$plots <- plots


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
  addplot(pp_png(out, "traits", "Distribution of the trait values used for QTL mapping", "Phenotypes",
                 pp_plot_traits(pheno, traits), height = 300 + 300 * ceiling(length(traits) / 3)))
  results$plots <- plots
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
        # the HMM reads the parental dosages as columns P1 and P2
        off <- cbind(P1 = dat$dosage.p1[rownames(off)], P2 = dat$dosage.p2[rownames(off)], off)
        pp_polyqtlr(maps, off, data.frame(geno = ind, pheno, check.names = FALSE), ploidy,
                    perm = as.integer(params$qtl$perm %||% 100), alpha = as.numeric(params$qtl$alpha %||% 0.05),
                    cofactors = isTRUE(params$qtl$cofactors), ncpus = ncpus, error = as.numeric(params$map$error %||% 0.05))
      }, fatal = FALSE)
      if (!is.null(r)) {
        qtl <- stage("qtl_tables", "Summarising the QTL scans", pp_polyqtlr_tables(r), fatal = FALSE)
        if (length(r$cofactors)) {
          results$qtl_cofactors <- do.call(rbind, unname(r$cofactors))
          utils::write.csv(results$qtl_cofactors, paste0(out, ".qtl_model.csv"), row.names = FALSE)
          results$files$qtl_model <- basename(paste0(out, ".qtl_model.csv"))
        }
        for (t in names(r$scans)) {
          addplot(pp_png(out, paste0("polyqtlr_", t), sprintf("%s: LOD profile and permutation threshold (polyqtlR)", t), "QTL",
                         polyqtlR::plotQTL(LOD_data = r$scans[[t]], mainTitle = t)))
          if (!is.null(qtl$qtls)) for (k in which(qtl$qtls$trait == t)) {
            q <- qtl$qtls[k, ]
            addplot(pp_png(out, paste0("polyqtlr_eff_", t, "_", k), sprintf("%s: homolog effects at %s %.0f cM (polyqtlR)", t, q$LG, q$Pos), "QTL effects",
                           polyqtlR::visualiseQTLeffects(IBD_list = r$ibd, Phenotype.df = r$pheno, genotype.ID = "geno", trait.ID = t,
                                                         linkage_group = q$LG, LOD_data = r$scans[[t]]), height = 700))
          }
        }
      }
    } else {
      suppressPackageStartupMessages(library(qtlpoly))
      qp <- params$qtl
      poly_search <- isTRUE(qp$polygenes_search)
      n_rounds <- if (as.numeric(qp$n_rounds %||% 0) > 0) as.numeric(qp$n_rounds) else Inf
      qd <- stage("qtlpoly_data", "QTLpoly: preparing genotype probabilities and phenotypes",
                  pp_name_traits(qtlpoly::read_data(ploidy = ploidy, geno.prob = genoprob, pheno = pheno, step = 1, verbose = FALSE), names(pheno)), fatal = FALSE)
      # thresholds: pointwise p-values, or genome-wide score thresholds from permutations
      score_null <- NULL
      if (!is.null(qd) && identical(qp$threshold, "permutation")) {
        score_null <- stage("qtlpoly_perm", sprintf("QTLpoly: %d permutations of the score statistic (genome-wide thresholds)", as.integer(qp$n_sim %||% 1000)),
                            qtlpoly::permutations(data = qd, n.sim = as.integer(qp$n_sim %||% 1000), n.clusters = ncpus, verbose = TRUE), fatal = FALSE)
        if (is.null(score_null)) warn("The permutations failed: pointwise p-value thresholds were used instead.")
      }
      sig_fwd <- as.numeric(qp$sig_fwd %||% 0.01)
      sig_bwd <- as.numeric(qp$sig_bwd %||% 1e-4)
      results$qtl_settings <- list(strategy = qp$strategy %||% "remim", threshold = if (is.null(score_null)) "pointwise p-value" else "genome-wide (permutations)",
                                   window_cM = as.numeric(qp$w_size %||% 15), sig_fwd = sig_fwd, sig_bwd = sig_bwd,
                                   rounds = if (is.finite(n_rounds)) n_rounds else "until no new QTL",
                                   optimization = isTRUE(qp$optimize) || !identical(qp$strategy, "stepwise"),
                                   polygenes_search = poly_search, polygenes_fit = qp$polygenes %||% "none",
                                   support_interval_LOP_drop = as.numeric(qp$d_sint %||% 1.5), probs = qp$probs %||% "joint")
      mod <- NULL
      if (!is.null(qd) && identical(qp$strategy, "stepwise")) {
        m0 <- stage("qtlpoly_null", "QTLpoly: null model (no QTL)",
                    qtlpoly::null_model(data = qd, n.clusters = ncpus, plot = NULL, verbose = TRUE), fatal = FALSE)
        m1 <- if (!is.null(m0)) stage("qtlpoly_forward", sprintf("QTLpoly: forward search (window %s cM, %s)", qp$w_size %||% 15,
                                                                 if (is.finite(n_rounds)) paste(n_rounds, "round(s)") else "until no new QTL"),
                                      qtlpoly::search_qtl(data = qd, model = m0, w.size = as.numeric(qp$w_size %||% 15), sig.fwd = sig_fwd,
                                                          score.null = score_null, polygenes = poly_search, n.rounds = n_rounds,
                                                          n.clusters = ncpus, plot = NULL, verbose = TRUE), fatal = FALSE)
        m2 <- if (!is.null(m1) && isTRUE(qp$optimize)) stage("qtlpoly_optimize", "QTLpoly: QTL optimization (backward elimination and position update)",
                                                             qtlpoly::optimize_qtl(data = qd, model = m1, sig.bwd = sig_bwd, score.null = score_null,
                                                                                   polygenes = poly_search, n.clusters = ncpus, plot = NULL, verbose = TRUE),
                                                             fatal = FALSE) else m1
        mod <- if (!is.null(m2)) stage("qtlpoly_profile", "QTLpoly: profiling and support intervals",
                                       qtlpoly::profile_qtl(data = qd, model = m2, d.sint = as.numeric(qp$d_sint %||% 1.5), polygenes = poly_search,
                                                            n.clusters = ncpus, plot = NULL, verbose = TRUE), fatal = FALSE)
      } else if (!is.null(qd)) {
        mod <- stage("qtlpoly_remim", "QTLpoly: random-effect multiple-QTL search (REMIM: forward, backward and profiling)",
                     qtlpoly::remim(data = qd, w.size = as.numeric(qp$w_size %||% 15), sig.fwd = sig_fwd, sig.bwd = sig_bwd,
                                    score.null = score_null, d.sint = as.numeric(qp$d_sint %||% 1.5), polygenes = poly_search,
                                    n.rounds = n_rounds, n.clusters = ncpus, plot = NULL, verbose = TRUE), fatal = FALSE)
      }
      fit <- if (!is.null(mod)) stage("qtlpoly_fit", "QTLpoly: fitting the final model (variance components, h2)",
                                      qtlpoly::fit_model(data = qd, model = mod, probs = qp$probs %||% "joint", polygenes = qp$polygenes %||% "none", verbose = FALSE),
                                      fatal = FALSE)
      # traits with at least one QTL in the model: effects and QTL figures need one
      with_qtl <- if (!is.null(mod)) names(Filter(function(r) !is.null(r$qtls) && nrow(r$qtls) > 0 && !all(is.na(r$qtls[, 1])), mod$results)) else character(0)
      if (!length(with_qtl)) fit <- NULL
      eff <- if (!is.null(fit)) stage("qtlpoly_effects", "QTLpoly: allele effects of the parents",
                                      qtlpoly::qtl_effects(ploidy = ploidy, fitted = fit, verbose = FALSE), fatal = FALSE)
      if (!is.null(mod)) {
        qtl <- stage("qtl_tables", "Summarising the QTL", {
          tb <- pp_qtlpoly_tables(list(data = qd, model = mod, fit = fit, effects = eff))
          tb$thresholds <- pp_qtlpoly_thresholds(usable, if (identical(qp$strategy, "stepwise") && !isTRUE(qp$optimize)) sig_fwd else sig_bwd, score_null)
          if (!is.null(eff)) tb$allele_effects <- pp_allele_effects(eff, ploidy)
          tb
        }, fatal = FALSE)
        if (!is.null(qtl) && is.null(qtl$qtls)) warn("QTLpoly found no QTL above the significance threshold for the selected trait(s).")
        # figures drawn by QTLpoly
        if (length(with_qtl)) addplot(pp_png(out, "qtlpoly_profile", "LOP profiles with the QTL and support intervals (QTLpoly)", "QTL",
                       qtlpoly::plot_profile(data = qd, model = mod, sup.int = TRUE), height = 300 + 250 * length(usable)))
        if (!is.null(fit)) addplot(pp_png(out, "qtlpoly_summary", "QTL positions, heritabilities and support intervals (QTLpoly)", "QTL",
                                          qtlpoly::plot_qtl(data = qd, model = mod, fitted = fit), height = 300 + 120 * length(usable)))
        if (!is.null(eff)) for (i in seq_along(eff$results)) {
          t <- names(eff$results)[i] %||% usable[i]
          if (is.null(eff$results[[i]]$effects) || !length(eff$results[[i]]$effects)) next
          # QTLpoly draws a page per QTL and a PNG keeps the last one: with the
          # first q QTL, the page kept is QTL q
          for (q in seq_along(eff$results[[i]]$effects)) {
            upto <- eff
            upto$results[[i]]$effects <- eff$results[[i]]$effects[seq_len(q)]
            addplot(pp_png(out, paste0("qtlpoly_effects_", i, "_", q), sprintf("%s, QTL %d: allele effects of the parental homologs (QTLpoly)", t, q), "QTL effects",
                           plot(upto, pheno.col = i, p1 = p1, p2 = p2), height = 700))
          }
        }
      }
    }
    results$plots <- plots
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
