# Tools for polyploids - shared R functions
#
# Used by linkage_qtl.R, gwas.R, dosage_call.R and validate.R. The functions
# take plain R objects (not files) so the validation script can run exactly
# the code that a Breedbase run uses on the published example data.
#
# Genotype input (written by bin/polyploid_genotypes.pl): a tab separated file
# with the columns marker, chrom, pos, ref, alt, then one column per sample.
# Values are ALT allele dosages 0..ploidy; NA = missing call (never 0).
#
# Author: Chris Simoes <ccs263@cornell.edu>

# Plots drawn outside pp_png() (some package functions plot as a side
# effect) would go to Rplots.pdf in the working directory of the job: send
# them to a null device instead. pp_png() opens its own device on top.
if (!interactive() && grDevices::dev.cur() == 1) grDevices::pdf(NULL)

PP_VERSION <- "1.0"

# The parallel workers (parallel::makeCluster) inherit these: one BLAS thread
# each. OpenBLAS otherwise starts one thread per core in every worker, and the
# QTLpoly search runs many times slower because they fight for the cores.
for (v in c("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS"))
  if (!nzchar(Sys.getenv(v))) do.call(Sys.setenv, stats::setNames(list("1"), v))

pp_log <- function(...) {
  cat("[polyploid]", ..., "\n", file = stderr())
}

pp_warn <- function(...) {
  cat("WARNING:", ..., "\n", file = stderr())
}

# progress of a run for the page: one JSON object per line in
# <out>.progress.jsonl (t = epoch seconds; event = start, end, groups, maps).
# Never stops an analysis.
pp_event <- function(event, ...) {
  f <- getOption("pp.progress")
  if (is.null(f)) return(invisible(NULL))
  tryCatch(suppressWarnings(cat(as.character(jsonlite::toJSON(c(list(t = round(as.numeric(Sys.time()), 1), event = event), list(...)),
                                                              auto_unbox = TRUE, null = "null", na = "null")), "\n", sep = "", file = f, append = TRUE)),
           error = function(e) NULL)
  invisible(NULL)
}

# command line --key=value arguments as a named list; --out also starts the
# progress file of the run
pp_args <- function(args = commandArgs(trailingOnly = TRUE)) {
  out <- list()
  for (a in args) {
    m <- regmatches(a, regexec("^--([^=]+)=(.*)$", a))[[1]]
    if (length(m) == 3) out[[m[2]]] <- m[3]
  }
  if (!is.null(out$out)) {
    f <- paste0(out$out, ".progress.jsonl")
    if (file.exists(f)) unlink(f)
    options(pp.progress = f)
  }
  out
}

# versions of R and of the packages a run used
pp_versions <- function(pkgs) {
  v <- list(R = paste(R.version$major, R.version$minor, sep = "."), polyploid_tools = PP_VERSION)
  for (p in pkgs) {
    v[[p]] <- if (requireNamespace(p, quietly = TRUE)) as.character(utils::packageVersion(p)) else NA
  }
  v
}

# ---------------------------------------------------------------------------
# genotypes
# ---------------------------------------------------------------------------

# reads the dosage file; returns list(info = data.frame(marker, chrom, pos,
# ref, alt), dose = integer matrix markers x samples)
pp_read_geno <- function(file) {
  g <- utils::read.delim(file, check.names = FALSE, stringsAsFactors = FALSE,
                         na.strings = c("NA", "", "."), colClasses = "character")
  need <- c("marker", "chrom", "pos", "ref", "alt")
  if (!all(need %in% names(g))) stop("the genotype file has no ", paste(setdiff(need, names(g)), collapse = ", "), " column")
  info <- g[, need]
  info$pos <- suppressWarnings(as.numeric(info$pos))
  samples <- setdiff(names(g), need)
  dose <- suppressWarnings(matrix(as.integer(as.matrix(g[, samples, drop = FALSE])), nrow = nrow(g),
                                  dimnames = list(info$marker, samples)))
  list(info = info, dose = dose)
}

# checks that dosages fit the ploidy; returns a list of messages (problems)
pp_check_dosage <- function(dose, ploidy) {
  bad <- sum(!is.na(dose) & (dose < 0 | dose > ploidy))
  msgs <- character(0)
  if (bad > 0) msgs <- c(msgs, sprintf("%d call(s) have a dosage outside 0..%d", bad, ploidy))
  msgs
}

# marker and sample call rates, minor allele frequency (dosage scale)
pp_geno_summary <- function(dose, ploidy) {
  list(
    n_markers = nrow(dose),
    n_samples = ncol(dose),
    missing_rate = if (length(dose)) mean(is.na(dose)) else NA,
    marker_missing = rowMeans(is.na(dose)),
    sample_missing = colMeans(is.na(dose)),
    maf = {
      p <- rowMeans(dose, na.rm = TRUE) / ploidy
      pmin(p, 1 - p)
    }
  )
}

# ---------------------------------------------------------------------------
# phenotypes: plot level rows -> one value per accession
# ---------------------------------------------------------------------------

# pheno: data.frame with accession, trial and trait columns.
# method 'mean' = mean of the plots; 'blue' = accession BLUE from
# trait ~ accession + trial (when there is more than one trial), centred on
# the overall mean so values stay on the trait scale.
pp_accession_values <- function(pheno, traits, method = "mean") {
  out <- data.frame(accession = sort(unique(pheno$accession)), stringsAsFactors = FALSE)
  notes <- character(0)
  for (t in traits) {
    y <- suppressWarnings(as.numeric(pheno[[t]]))
    d <- data.frame(accession = pheno$accession, trial = pheno$trial, y = y)
    d <- d[!is.na(d$y), ]
    v <- setNames(rep(NA_real_, nrow(out)), out$accession)
    if (nrow(d) == 0) {
      notes <- c(notes, sprintf("%s: no values", t))
    } else if (method == "blue" && length(unique(d$trial)) > 1) {
      d$accession <- factor(d$accession)
      d$trial <- factor(d$trial)
      fit <- stats::lm(y ~ 0 + accession + trial, data = d,
                       contrasts = list(trial = "contr.sum"))
      cf <- stats::coef(fit)
      cf <- cf[grepl("^accession", names(cf))]
      names(cf) <- sub("^accession", "", names(cf))
      cf <- cf[!is.na(cf)]
      v[names(cf)] <- cf
      notes <- c(notes, sprintf("%s: BLUEs from %d trials", t, length(unique(d$trial))))
    } else {
      m <- tapply(d$y, d$accession, mean)
      v[names(m)] <- m
      if (method == "blue") notes <- c(notes, sprintf("%s: one trial, plot means used", t))
    }
    out[[t]] <- as.numeric(v[out$accession])
  }
  list(values = out, notes = notes)
}

# matches phenotyped accessions and genotyped samples by name
pp_match_samples <- function(pheno_ids, geno_ids) {
  list(
    both = intersect(pheno_ids, geno_ids),
    pheno_only = setdiff(pheno_ids, geno_ids),
    geno_only = setdiff(geno_ids, pheno_ids)
  )
}

# ---------------------------------------------------------------------------
# linkage mapping (MAPpoly)
# ---------------------------------------------------------------------------

# builds a mappoly.data object from a dosage matrix: p1, p2 = parent sample
# names, offspring = progeny sample names. Markers without both parent calls
# cannot be used and are reported.
pp_mappoly_data <- function(geno, p1, p2, offspring, ploidy, tmpdir = tempdir()) {
  dose <- geno$dose
  info <- geno$info
  ok <- !is.na(dose[, p1]) & !is.na(dose[, p2])
  n_no_parent <- sum(!ok)
  df <- data.frame(SNP_name = info$marker[ok], P1 = dose[ok, p1], P2 = dose[ok, p2],
                   sequence = info$chrom[ok], sequence_position = info$pos[ok],
                   dose[ok, offspring, drop = FALSE], check.names = FALSE, stringsAsFactors = FALSE)
  names(df)[1:3] <- c("SNP_name", p1, p2)
  f <- file.path(tmpdir, paste0("mappoly_input_", Sys.getpid(), ".csv"))
  utils::write.csv(df, f, row.names = FALSE, na = "NA")
  dat <- utils::capture.output(res <- mappoly::read_geno_csv(f, ploidy = ploidy, filter.non.conforming = TRUE,
                                                              elim.redundant = TRUE, verbose = FALSE), type = "output")
  unlink(f)
  # read_geno_csv reads the header with check.names = TRUE (A-001 becomes A.001):
  # put the accession names back, or no phenotype matches
  back <- setNames(names(df), make.names(names(df), unique = TRUE))
  res$ind.names <- unname(back[res$ind.names])
  colnames(res$geno.dose) <- unname(back[colnames(res$geno.dose)])
  list(data = res, n_no_parent = n_no_parent, n_input = nrow(dose))
}

# Is each progeny an F1 of P1 x P2? An autopolyploid parent of dosage d
# passes max(0, d - m/2) to min(d, m/2) copies, so the progeny dosage is
# bounded by the sum of both ranges. The share of informative markers
# (bounds narrower than 0..m) outside them is the incompatibility rate; the
# same test against P1 x P1 and P2 x P2 tells a self of a parent apart.
# Individuals above max_rate (with at least min_markers informative
# markers) are flagged.
pp_population_check <- function(dose, p1, p2, offspring, ploidy, max_rate = 0.05, min_markers = 20) {
  half <- ploidy / 2
  a <- dose[, p1]; b <- dose[, p2]
  bounds <- function(x, y) list(lo = pmax(0, x - half) + pmax(0, y - half), hi = pmin(x, half) + pmin(y, half))
  test <- function(bd, kid) {
    inf <- !is.na(bd$lo) & (bd$lo > 0 | bd$hi < ploidy) & !is.na(kid)
    bad <- inf & (kid < bd$lo | kid > bd$hi)
    c(n = sum(inf), bad = sum(bad))
  }
  f1 <- bounds(a, b); s1 <- bounds(a, a); s2 <- bounds(b, b)
  rows <- lapply(offspring, function(k) {
    x <- dose[, k]
    t0 <- test(f1, x); t1 <- test(s1, x); t2 <- test(s2, x)
    data.frame(individual = k, informative = t0[["n"]], incompatible = t0[["bad"]],
               rate = if (t0[["n"]]) t0[["bad"]] / t0[["n"]] else NA,
               rate_self_P1 = if (t1[["n"]]) t1[["bad"]] / t1[["n"]] else NA,
               rate_self_P2 = if (t2[["n"]]) t2[["bad"]] / t2[["n"]] else NA, stringsAsFactors = FALSE)
  })
  tb <- do.call(rbind, rows)
  tb$removed <- !is.na(tb$rate) & tb$informative >= min_markers & tb$rate > max_rate
  tb$likely <- ifelse(!tb$removed, ifelse(tb$informative < min_markers, "too few informative markers to test", "F1 of P1 x P2"),
               ifelse(!is.na(tb$rate_self_P1) & tb$rate_self_P1 <= max_rate, "self of P1",
               ifelse(!is.na(tb$rate_self_P2) & tb$rate_self_P2 <= max_rate, "self of P2",
                      "not an F1 of P1 x P2 (other pollen parent, mislabelled or contaminated sample)")))
  tb
}

# chromosomes where the segregation filter removed 10 or more markers, at least
# 30% of the chromosome and twice the share removed over the genome
pp_distorted_chromosomes <- function(markers, chrom, kept) {
  none <- data.frame(chrom = character(0), markers = integer(0), removed = integer(0))
  if (is.null(chrom)) return(none)
  ok <- !is.na(chrom) & chrom != ""
  if (!any(ok)) return(none)
  gone <- !(markers %in% kept)
  n <- tapply(gone[ok], as.character(chrom[ok]), length)
  k <- tapply(gone[ok], as.character(chrom[ok]), sum)
  d <- data.frame(chrom = names(n), markers = as.integer(n), removed = as.integer(k), stringsAsFactors = FALSE)
  d[d$removed >= 10 & d$removed / d$markers >= 0.3 & d$removed / d$markers >= 2 * mean(gone[ok]), , drop = FALSE]
}

# MAPpoly finds the dataset of a sequence by its name in the global
# environment, so the dataset is kept there as 'pp_mappoly_dat'
pp_make_seq <- function(dat, mrk) {
  assign("pp_mappoly_dat", dat, envir = .GlobalEnv)
  eval(bquote(mappoly::make_seq_mappoly(pp_mappoly_dat, .(mrk))), envir = .GlobalEnv)
}

# linkage groups from the pairwise recombination fractions and LOD scores of the
# markers (matrices named by marker). Groups of fewer than min_size markers are
# stray markers, left out.
# With 'expected' groups: average linkage of the recombination fractions, as
# mappoly::group_mappoly, but stray markers are not counted: a marker that links
# to nothing would otherwise take the place of a chromosome and two real
# chromosomes would be joined.
# Without it: markers linked by a chain of pairs above a LOD cutoff form a group;
# the number of groups that holds over the widest range of cutoffs (3 to 20) is
# taken, at its lowest cutoff. Chromosome arms or chance links do not last.
# chrom (optional, one per marker) only names the groups in chromosome order.
pp_group_markers <- function(rec, lod, expected = NA, chrom = NULL, min_size = 5) {
  mrk <- rownames(rec)
  n <- length(mrk)
  if (n < 2 * min_size) stop(sprintf("only %d markers are left to group", n))
  real <- function(cl) names(which(table(cl) >= min_size))
  expected <- suppressWarnings(as.integer(expected))
  auto <- !length(expected) || is.na(expected) || expected < 1
  if (auto) {
    lod[is.na(lod)] <- 0
    diag(lod) <- 0
    top <- max(lod)
    tree <- stats::hclust(stats::as.dist(top - lod), method = "single")
    cuts <- seq(3, 20, by = 0.5)
    cuts <- cuts[cuts < top]
    cls <- lapply(cuts, function(x) stats::cutree(tree, h = top - x))
    # cutoffs that leave out more than a tenth of the markers say little
    count <- vapply(cls, function(x) if (sum(table(x)[real(x)]) >= 0.9 * n) length(real(x)) else 0L, 1L)
    runs <- rle(count)
    first <- cumsum(c(1, runs$lengths))[seq_along(runs$lengths)]
    span <- ifelse(runs$values > 0, runs$lengths, 0)
    if (!length(cuts) || max(span) == 0) stop("no linkage group has a clear limit in these data")
    cl <- cls[[first[which.max(span)]]]
  } else {
    rec[is.na(rec)] <- 0.5
    diag(rec) <- 0
    tree <- stats::hclust(stats::as.dist(rec), method = "average")
    cl <- NULL
    for (k in expected:min(expected + 50, n)) {
      x <- stats::cutree(tree, k)
      if (length(real(x)) == expected) { cl <- x; break }
    }
    if (is.null(cl)) cl <- stats::cutree(tree, min(expected, n))
  }
  groups <- lapply(real(cl), function(g) mrk[cl == as.integer(g)])
  if (!length(groups)) stop(sprintf("no linkage group has %d or more markers", min_size))
  mixed <- list()
  if (!is.null(chrom)) {
    chrom <- as.character(chrom)
    count <- lapply(groups, function(g) sort(table(chrom[match(g, mrk)], exclude = c(NA, "")), decreasing = TRUE))
    main <- vapply(count, function(x) if (length(x)) names(x)[1] else NA_character_, "")
    o <- order(suppressWarnings(as.numeric(gsub("\\D", "", main))), main, -lengths(groups))
    groups <- groups[o]
    mixed <- lapply(count[o], function(x) names(x)[x >= 0.1 * sum(x)])
  } else groups <- groups[order(-lengths(groups))]
  names(groups) <- paste0("LG", seq_along(groups))
  if (length(mixed)) names(mixed) <- names(groups)
  list(groups = groups, stray = setdiff(mrk, unlist(groups)), auto = auto,
       expected = if (auto) NA else expected, mixed = mixed[lengths(mixed) > 1])
}

# the same map read from its other end
pp_reverse_map <- function(map) {
  n <- map$info$n.mrk
  map$info <- lapply(map$info, function(x) if (is.atomic(x) && length(x) == n && n > 1) rev(x) else x)
  map$maps <- lapply(map$maps, function(m) {
    m$seq.num <- rev(m$seq.num)
    m$seq.rf <- rev(m$seq.rf)
    m$seq.ph <- lapply(m$seq.ph, rev)
    m
  })
  map
}

# linkage map of one group: dat = mappoly.data, mrk = marker names of the
# group. With order 'genome' the markers are thinned evenly along the
# chromosome to at most max_markers; 'mds' orders them from the
# recombination fractions (no reference genome needed).
# order 'reference': mrk is already in the order of a reference linkage
# map; MAPpoly keeps it and estimates phases and distances in this family
pp_map_group <- function(dat, mrk, order = c("genome", "mds", "reference"), ncpus = 1, error = 0.05, max_markers = 150,
                         gap_limit = 10) {
  order <- match.arg(order)
  if (length(mrk) > max_markers) {
    pos <- if (!is.null(dat$genome.pos)) as.numeric(dat$genome.pos[match(mrk, dat$mrk.names)]) else NULL
    o <- if (order != "reference" && !is.null(pos) && !all(is.na(pos))) order(pos) else seq_along(mrk)
    mrk <- mrk[o][unique(round(seq(1, length(mrk), length.out = max_markers)))]
  }
  seq <- pp_make_seq(dat, mrk)
  tpt <- mappoly::est_pairwise_rf(seq, ncpus = ncpus, verbose = FALSE)
  if (order == "mds") {
    mat <- mappoly::rf_list_to_matrix(tpt, verbose = FALSE)
    seq <- mappoly::make_seq_mappoly(mappoly::mds_mappoly(mat, verbose = FALSE))
  } else if (order == "genome") {
    seq <- mappoly::make_seq_mappoly(mappoly::get_genomic_order(seq, verbose = FALSE))
  }
  n <- length(seq$seq.mrk.names)
  build <- function(sq, start, twopt, gap, limit)
    mappoly::est_rf_hmm_sequential(input.seq = sq, twopt = tpt, start.set = start, thres.twopt = twopt,
                                   thres.hmm = 20, extend.tail = 50, info.tail = TRUE,
                                   sub.map.size.diff.limit = gap, phase.number.limit = limit,
                                   reestimate.single.ph.configuration = TRUE,
                                   tol = 1e-2, tol.final = 1e-3, verbose = FALSE)
  # the map grows from the first markers: when they are poorly informative
  # their phase stays ambiguous and most later markers are rejected. Then
  # start from 5 markers and drop unlikely pairwise phases sooner; if that is
  # not enough, start from the other end. The fullest map without absurd gaps
  # is kept
  map <- build(seq, 3, 10, gap_limit, 20)
  for (end in c("first", "last")) {
    if (map$info$n.mrk >= 0.8 * n || n < 6) break
    pp_log(sprintf("Only %d of %d markers were phased: starting again from the %s 5 markers", map$info$n.mrk, n, end))
    m <- tryCatch({
      x <- build(if (end == "first") seq else pp_make_seq(dat, rev(seq$seq.mrk.names)), 5, 3, 2 * gap_limit, 40)
      if (end == "first") x else pp_reverse_map(x)
    }, error = function(e) NULL)
    if (!is.null(m) && m$info$n.mrk > map$info$n.mrk && max(diff(mappoly::extract_map(m))) < 50) map <- m
  }
  if (map$info$n.mrk < 5) stop(sprintf("only %d of %d markers could be phased", map$info$n.mrk, n))
  mappoly::est_full_hmm_with_global_error(map, error = error, verbose = FALSE)
}

`%||%` <- function(a, b) if (is.null(a)) b else a

# marker table of a map: group, marker, position (cM), chrom, genome position,
# parental phases (homolog letters carrying the ALT allele)
pp_map_table <- function(map, group, ploidy) {
  m <- map$maps[[1]]
  mk <- map$info$mrk.names
  cm <- mappoly::extract_map(map)
  hom <- function(ph) vapply(ph, function(h) if (length(h) == 1 && h == 0) "-" else paste(letters[h], collapse = ""), "")
  data.frame(group = group, marker = mk, cM = round(cm, 3),
             chrom = map$info$chrom %||% NA, genome_pos = map$info$genome.pos %||% NA,
             dosage_P1 = map$info$seq.dose.p1, dosage_P2 = map$info$seq.dose.p2,
             phase_P1 = hom(m$seq.ph$P), phase_P2 = hom(m$seq.ph$Q),
             stringsAsFactors = FALSE)
}

# ---------------------------------------------------------------------------
# QTL mapping
# ---------------------------------------------------------------------------

# read_data() loses the trait name when there is only one trait, and every
# result of QTLpoly is stored under that name: put it back
pp_name_traits <- function(data, traits) {
  if (is.null(colnames(data$pheno))) colnames(data$pheno) <- traits
  data
}

# QTLpoly random-effect multiple-QTL model (REMIM). genoprob = list of
# calc_genoprob_error() results; pheno = data.frame with rownames = progeny
pp_qtlpoly <- function(genoprob, pheno, ploidy, w_size = 15, sig_fwd = 0.01, sig_bwd = 1e-4,
                       d_sint = 1.5, ncpus = 1) {
  data <- pp_name_traits(qtlpoly::read_data(ploidy = ploidy, geno.prob = genoprob, pheno = pheno, step = 1, verbose = FALSE), names(pheno))
  mod <- qtlpoly::remim(data = data, w.size = w_size, sig.fwd = sig_fwd, sig.bwd = sig_bwd,
                        d.sint = d_sint, n.clusters = ncpus, plot = NULL, verbose = FALSE)
  fit <- tryCatch(qtlpoly::fit_model(data = data, model = mod, probs = "joint", polygenes = "none", verbose = FALSE),
                  error = function(e) { pp_warn("QTLpoly could not fit the final model:", conditionMessage(e)); NULL })
  eff <- if (!is.null(fit)) tryCatch(qtlpoly::qtl_effects(ploidy = ploidy, fitted = fit, verbose = FALSE),
                                     error = function(e) NULL) else NULL
  list(data = data, model = mod, fit = fit, effects = eff)
}

# QTL table and LOD/score profile of a QTLpoly result
pp_qtlpoly_tables <- function(res) {
  qtls <- list()
  prof <- list()
  lgs <- res$data$lgs
  pos <- unlist(lapply(seq_along(lgs), function(i) lgs[[i]]))
  lg <- unlist(lapply(seq_along(lgs), function(i) rep(i, length(lgs[[i]]))))
  for (t in names(res$model$results)) {
    r <- res$model$results[[t]]
    q <- r$qtls
    if (!is.null(q) && nrow(q) > 0 && !all(is.na(q[, 1]))) {
      q <- as.data.frame(q)
      q$trait <- t
      if (!is.null(r$lower)) { q$lower_cM <- as.numeric(r$lower[, "Pos_lower"]); q$upper_cM <- as.numeric(r$upper[, "Pos_upper"]) }
      if (!is.null(res$fit) && !is.null(res$fit$results[[t]]$qtls)) {
        fq <- as.data.frame(res$fit$results[[t]]$qtls)
        if ("h2" %in% names(fq) && nrow(fq) >= nrow(q)) q$h2 <- as.numeric(fq$h2[seq_len(nrow(q))])
      }
      qtls[[t]] <- q
    }
    p <- as.numeric(r[["pval"]])
    if (length(p)) {
      # positions QTLpoly did not test keep a statistic and a p-value of 0
      p[p == 0 & as.numeric(r[["stat"]]) == 0] <- NA
      ok <- !is.na(p)
      prof[[t]] <- data.frame(trait = t, LG = lg[seq_along(p)], cM = pos[seq_along(p)], LOP = -log10(pmax(p, 1e-300)))[ok, , drop = FALSE]
    }
  }
  list(qtls = if (length(qtls)) do.call(rbind, lapply(qtls, function(x) x[, unique(c("trait", names(x)))])) else NULL,
       profile = if (length(prof)) do.call(rbind, prof) else NULL)
}

# the p-value a QTL of QTLpoly has to reach to stay in the model, per trait,
# as -log10(p): the pointwise level, or the same quantile of the smallest
# p-values of the permutations that remim() and optimize_qtl() use
pp_qtlpoly_thresholds <- function(traits, sig, score_null = NULL) {
  p <- sig
  if (!is.null(score_null)) {
    min_p <- vapply(score_null$results, function(r) as.numeric(r$pval[which.max(r$stat)]), 1)
    p <- unname(stats::quantile(sort(min_p), sig))
  }
  data.frame(trait = traits, value = -log10(max(p, 1e-300)), p = p, stringsAsFactors = FALSE)
}

# additive effect of each parental homolog at each QTL, from qtl_effects():
# trait, qtl (its number within the trait), homolog (a, b, ... over both
# parents: the first 'ploidy' letters are P1), parent, effect
pp_allele_effects <- function(eff, ploidy) {
  out <- list()
  for (t in names(eff$results)) {
    e <- eff$results[[t]]$effects
    for (q in seq_along(e)) {
      a <- unlist(e[[q]][[1]])
      i <- match(names(a), letters)
      if (!length(a) || any(is.na(i))) next
      out[[length(out) + 1]] <- data.frame(trait = t, qtl = q, homolog = names(a), parent = ifelse(i <= ploidy, "P1", "P2"),
                                           effect = as.numeric(a), stringsAsFactors = FALSE)
    }
  }
  if (length(out)) do.call(rbind, out) else NULL
}

# polyqtlR interval mapping on the phased MAPpoly maps. IBD probabilities
# come from polyqtlR's hidden Markov model (method "hmm"), which exists for
# ploidy 2, 4 and 6 only; the heuristic method is never used. Higher
# ploidy goes to QTLpoly on the MAPpoly HMM probabilities.
pp_polyqtlr <- function(maps, offspring_dose, pheno, ploidy, perm = 100, alpha = 0.05, cofactors = FALSE, ncpus = 1, error = 0.05) {
  if (!ploidy %in% c(2, 4, 6))
    stop(sprintf("polyqtlR has a hidden Markov model for ploidy 2, 4 and 6 only (this map: %d); use QTLpoly.", ploidy))
  phased <- polyqtlR::convert_mappoly_to_phased.maplist(maps)
  ibd <- polyqtlR::estimate_IBD(genotypes = offspring_dose, phased_maplist = phased, ploidy = ploidy,
                                method = "hmm", error = error, ncores = ncpus)
  out <- list()
  cof <- list()
  for (t in setdiff(names(pheno), "geno")) {
    scan <- function(cdf = NULL) polyqtlR::QTLscan(IBD_list = ibd, Phenotype.df = pheno, genotype.ID = "geno", trait.ID = t,
                                                  cofactor_df = cdf, perm_test = perm > 0, N_perm.max = max(perm, 1), alpha = alpha,
                                                  ncores = ncpus, verbose = FALSE)
    s <- scan()
    # multiple QTL (polyqtlR check_cofactors): the significant peaks are fitted
    # as cofactors in every combination, the genome is scanned again for extra
    # QTL, and the final set of QTL is returned (LG, cM, deltaLOD, ...)
    if (cofactors && perm > 0) {
      m <- tryCatch(polyqtlR::check_cofactors(IBD_list = ibd, Phenotype.df = pheno, genotype.ID = "geno", trait.ID = t,
                                              LOD_data = s, min_res = 20, verbose = FALSE,
                                              N_perm.max = max(perm, 1), alpha = alpha, ncores = ncpus),
                    error = function(e) { pp_log(t, ": no multiple-QTL model (", conditionMessage(e), ")"); NULL })
      if (is.data.frame(m) && nrow(m)) cof[[t]] <- data.frame(trait = t, QTL = rownames(m), m, check.names = FALSE)
    }
    out[[t]] <- s
  }
  list(ibd = ibd, scans = out, pheno = pheno, cofactors = cof)
}

pp_polyqtlr_tables <- function(res) {
  prof <- list()
  qtls <- list()
  for (t in names(res$scans)) {
    s <- res$scans[[t]]
    q <- s$QTL.res
    prof[[t]] <- data.frame(trait = t, LG = q$chromosome, cM = q$position, LOD = q$LOD)
    thr <- s$Perm.res$threshold %||% NA
    for (lg in unique(q$chromosome)) {
      sub <- q[q$chromosome == lg, ]
      i <- which.max(sub$LOD)
      if (length(i) && !is.na(thr) && sub$LOD[i] >= thr) {
        # findSupport returns c(lower, upper) in cM
        sup <- tryCatch(as.numeric(polyqtlR::findSupport(s, linkage_group = lg, LOD_support = 2)), error = function(e) NULL)
        ok <- length(sup) == 2 && all(is.finite(sup))
        qtls[[length(qtls) + 1]] <- data.frame(trait = t, LG = lg, Pos = sub$position[i], LOD = sub$LOD[i],
                                               threshold = unname(thr),
                                               lower_cM = if (ok) min(sup) else NA,
                                               upper_cM = if (ok) max(sup) else NA)
      }
    }
  }
  thr <- lapply(names(res$scans), function(t) data.frame(trait = t, value = as.numeric(res$scans[[t]]$Perm.res$threshold %||% NA)[1]))
  thr <- if (length(thr)) do.call(rbind, thr) else NULL
  list(qtls = if (length(qtls)) do.call(rbind, qtls) else NULL,
       profile = if (length(prof)) do.call(rbind, prof) else NULL,
       thresholds = if (!is.null(thr) && any(!is.na(thr$value))) thr[!is.na(thr$value), ] else NULL)
}

# ---------------------------------------------------------------------------
# GWAS (GWASpoly)
# ---------------------------------------------------------------------------

# geno: pp_read_geno() result (samples already matched); pheno: data.frame
# with the column 'accession', the traits and optional fixed effects.
# Returns the GWASpoly object.
pp_gwaspoly <- function(geno, pheno, traits, ploidy, models = c("additive", "1-dom"), fixed = NULL,
                        fixed_type = NULL, n_pc = 0, maf = 0.05, geno_freq = NULL, loco = FALSE,
                        threshold = "M.eff", level = 0.05, n_perm = 1000, K = NULL, ncpus = 1,
                        tmpdir = tempdir()) {
  data <- pp_gwaspoly_read(geno, pheno, traits, ploidy, fixed = fixed, tmpdir = tmpdir)
  data <- if (is.null(K)) GWASpoly::set.K(data, LOCO = loco, n.core = ncpus) else GWASpoly::set.K(data, K = K, LOCO = FALSE)
  params <- GWASpoly::set.params(fixed = fixed, fixed.type = fixed_type, n.PC = n_pc, MAF = maf,
                                 geno.freq = geno_freq, P3D = TRUE)
  data <- GWASpoly::GWASpoly(data, models = models, traits = traits, params = params, n.core = ncpus, quiet = TRUE)
  GWASpoly::set.threshold(data, method = threshold, level = level, n.permute = n_perm, n.core = ncpus)
}

# the GWASpoly data object of a Breedbase run: dosages (numeric format = ALT
# allele count) and phenotypes written as GWASpoly's csv files and read back
pp_gwaspoly_read <- function(geno, pheno, traits, ploidy, fixed = NULL, tmpdir = tempdir()) {
  gf <- file.path(tmpdir, paste0("gwaspoly_geno_", Sys.getpid(), ".csv"))
  pf <- file.path(tmpdir, paste0("gwaspoly_pheno_", Sys.getpid(), ".csv"))
  gd <- data.frame(Marker = geno$info$marker, Chrom = geno$info$chrom, Position = geno$info$pos,
                   geno$dose, check.names = FALSE)
  utils::write.csv(gd, gf, row.names = FALSE, na = "NA")
  pd <- pheno[, c("accession", traits, fixed), drop = FALSE]
  utils::write.csv(pd, pf, row.names = FALSE, na = "NA")
  data <- utils::capture.output(res <- GWASpoly::read.GWASpoly(ploidy = ploidy, pheno.file = pf, geno.file = gf, format = "numeric",
                                                                n.traits = length(traits), delim = ","))
  unlink(c(gf, pf))
  res
}

# marker level results: one row per marker, trait and model
pp_gwaspoly_table <- function(data) {
  rows <- list()
  map <- data@map
  for (t in names(data@scores)) {
    sc <- data@scores[[t]]
    ef <- data@effects[[t]]
    thr <- data@threshold[t, ]
    for (m in colnames(sc)) {
      rows[[length(rows) + 1]] <- data.frame(trait = t, model = m, marker = map$Marker, chrom = map$Chrom,
                                             pos = map$Position, score = as.numeric(sc[, m]),
                                             effect = as.numeric(ef[, m]), threshold = as.numeric(thr[m]),
                                             stringsAsFactors = FALSE)
    }
  }
  out <- do.call(rbind, rows)
  out$significant <- !is.na(out$score) & !is.na(out$threshold) & out$score >= out$threshold
  out
}

# dosage-aware relationship matrix (AGHmatrix, VanRaden for polyploids);
# dose = samples x markers
pp_agh_G <- function(dose, ploidy) {
  d <- dose
  d[is.na(d)] <- -9
  AGHmatrix::Gmatrix(SNPmatrix = d, method = "VanRaden", ploidy = ploidy, missingValue = -9, maf = 0.0)
}

# ---------------------------------------------------------------------------
# diagnostics: what failed, in words a breeder can act on
# ---------------------------------------------------------------------------

# known error messages of MAPpoly / QTLpoly / polyqtlR / GWASpoly -> hint
PP_HINTS <- list(
  list(re = "left to group|no linkage group (has|with)|expected.groups", hint = "The markers could not be split into linkage groups from their recombination fractions. Set the number of expected groups (the chromosome number of the parents' haploid set), allow more missing data per marker, or group by chromosome."),
  list(re = "cannot allocate|memory|vector memory", hint = "The server ran out of memory. Reduce 'markers per chromosome', map fewer chromosomes, or ask the administrator for a node with more memory."),
  list(re = "singular|not positive definite|chol|non-finite", hint = "The model could not be solved (singular matrix). Usually too few individuals with phenotypes, a trait with almost no variation, or many identical genotypes. Check the trait values and the number of progeny with both genotypes and phenotypes."),
  list(re = "duplicated markers|duplicated", hint = "Some markers appear twice. Remove duplicated marker names from the genotyping protocol."),
  list(re = "pheno|phenotyp", hint = "The phenotypes could not be matched to the mapped individuals. Accession names in the phenotype dataset must be the same as in the genotyping protocol."),
  list(re = "geno.prob|genoprob|step", hint = "The genotype probabilities do not fit the QTL model. Re-run the linkage map; if it persists, use polyqtlR as the QTL engine."),
  list(re = "No QTL|no qtl", hint = "No QTL passed the significance threshold. This is a result, not an error: try a less strict forward significance (e.g. 0.05) or check the heritability of the trait."),
  list(re = "there is no package|not installed|could not find function", hint = "An R package is missing or has the wrong version on this server. Tell the site administrator (see the package versions in this report)."),
  list(re = "parallel|cluster|socket|connection", hint = "The parallel workers failed. Re-run the analysis; if it fails again, ask the administrator to lower polyploid_ncpus in sgn_local.conf."),
  list(re = "linkage phase|phase", hint = "MAPpoly could not find the linkage phases. Use stricter marker filters (less missing data) or order markers by recombination (MDS) instead of the genome."),
  list(re = "time limit|timed out|walltime", hint = "The job ran longer than the cluster allows. Map fewer markers per chromosome or one chromosome at a time.")
)

pp_hint <- function(msg) {
  for (h in PP_HINTS) if (grepl(h$re, msg, ignore.case = TRUE)) return(h$hint)
  "Unexpected error. Download the log and send it to the site administrator together with the run id."
}

# runs expr as one named stage of the analysis. On error the stage is
# recorded with the message and a hint; fatal stages end the run (via
# on_fatal), others return NULL and the run goes on.
pp_stage <- function(env, stage, label, expr, fatal = TRUE, on_fatal = NULL) {
  t0 <- Sys.time()
  pp_log(label)
  pp_event("start", stage = stage, label = label)
  res <- tryCatch(list(ok = TRUE, value = force(expr)),
                  error = function(e) list(ok = FALSE, msg = conditionMessage(e), call = paste(deparse(conditionCall(e)), collapse = " ")))
  d <- list(stage = stage, label = label, seconds = round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1),
            ok = res$ok)
  if (!res$ok) {
    d$error <- res$msg
    d$where <- res$call
    d$hint <- pp_hint(res$msg)
    d$fatal <- fatal
    cat("ERROR in stage '", stage, "': ", res$msg, "\n", "HINT: ", d$hint, "\n", sep = "", file = stderr())
  }
  env$diagnostics <- c(env$diagnostics, list(d))
  pp_event("end", stage = stage, ok = res$ok, seconds = d$seconds)
  if (!res$ok && fatal && !is.null(on_fatal)) on_fatal(sprintf("%s failed: %s", label, res$msg))
  if (res$ok) res$value else NULL
}

# number of parallel workers: the cores available minus 2 (at least 1).
# Under Slurm the cores given to the job count, not the whole node. A
# positive 'requested' (sgn.conf polyploid_ncpus) overrides it.
pp_ncpus <- function(requested = NULL) {
  r <- suppressWarnings(as.integer(requested %||% 0))
  if (!is.na(r) && r > 0) return(r)
  slurm <- suppressWarnings(as.integer(Sys.getenv("SLURM_CPUS_ON_NODE", "")))
  avail <- if (!is.na(slurm) && slurm > 0) slurm else parallel::detectCores(logical = TRUE)
  if (is.na(avail)) avail <- 1
  max(1L, as.integer(avail) - 2L)
}

# ---------------------------------------------------------------------------
# heritability, QTL regions and number of loci
# ---------------------------------------------------------------------------

# broad-sense heritability per trait from plot rows (accession, trial, traits):
# y ~ trial + (1|accession) when there is more than one trial, else
# y ~ (1|accession); H2 = Vg / (Vg + Ve / r), r = harmonic mean of the plots
# per accession. Returns one row per trait (NA when it cannot be estimated).
pp_heritability <- function(plots, traits) {
  out <- list()
  for (t in traits) {
    d <- data.frame(accession = factor(plots$accession), trial = factor(plots$trial), y = suppressWarnings(as.numeric(plots[[t]])))
    d <- d[!is.na(d$y), ]
    r <- table(droplevels(d$accession))
    row <- list(trait = t, n_plots = nrow(d), n_accessions = length(r), reps = if (length(r)) round(1 / mean(1 / r), 2) else NA,
                Vg = NA, Ve = NA, H2 = NA, note = "")
    if (nrow(d) < 10 || all(r == 1)) {
      row$note <- "no replicated accessions: heritability cannot be estimated"
    } else if (!requireNamespace("lme4", quietly = TRUE)) {
      row$note <- "lme4 is not installed"
    } else {
      f <- if (nlevels(droplevels(d$trial)) > 1) y ~ trial + (1 | accession) else y ~ (1 | accession)
      fit <- tryCatch(suppressMessages(lme4::lmer(f, data = d)), error = function(e) e)
      if (inherits(fit, "error")) {
        row$note <- conditionMessage(fit)
      } else {
        vc <- as.data.frame(lme4::VarCorr(fit))
        row$Vg <- vc$vcov[vc$grp == "accession"]
        row$Ve <- vc$vcov[vc$grp == "Residual"]
        row$H2 <- row$Vg / (row$Vg + row$Ve / row$reps)
      }
    }
    out[[t]] <- row
  }
  unname(out)
}

# physical region of each QTL from its support interval on the map:
# qtls needs trait, LG, Pos and optional lower_cM / upper_cM; map_table is
# pp_map_table() output. Without an interval, Pos +/- pad_cM is used.
pp_qtl_regions <- function(qtls, map_table, pad_cM = 5) {
  if (is.null(qtls) || !nrow(qtls)) return(NULL)
  out <- list()
  for (i in seq_len(nrow(qtls))) {
    q <- qtls[i, ]
    m <- map_table[as.character(map_table$group) == as.character(q$LG), ]
    lo <- if (!is.null(q$lower_cM) && !is.na(q$lower_cM)) q$lower_cM else q$Pos - pad_cM
    hi <- if (!is.null(q$upper_cM) && !is.na(q$upper_cM)) q$upper_cM else q$Pos + pad_cM
    inside <- m[m$cM >= lo & m$cM <= hi & !is.na(m$genome_pos), ]
    if (!nrow(inside)) next
    ch <- names(sort(table(as.character(inside$chrom)), decreasing = TRUE))[1]
    inside <- inside[as.character(inside$chrom) == ch, ]
    peak <- m$marker[which.min(abs(m$cM - q$Pos))]
    out[[length(out) + 1]] <- data.frame(region = paste0("Q", i), trait = q$trait, source = "QTL", group = as.character(q$LG),
                                         peak_cM = q$Pos, peak_marker = peak, chrom = ch,
                                         start = min(inside$genome_pos), end = max(inside$genome_pos),
                                         n_markers = nrow(inside), stringsAsFactors = FALSE)
  }
  if (length(out)) do.call(rbind, out) else NULL
}

# significant GWAS markers merged into loci: hits of a trait closer than
# 'window' bp on a chromosome are one locus; the region is the hits +/- window.
# r2 = variance of the trait explained by the dosage of the peak marker.
pp_gwas_loci <- function(sig, geno, pheno, window = 250000) {
  if (is.null(sig) || !nrow(sig)) return(NULL)
  out <- list()
  for (t in unique(sig$trait)) {
    s <- sig[sig$trait == t, ]
    s <- s[order(s$chrom, s$pos), ]
    for (ch in unique(s$chrom)) {
      x <- s[s$chrom == ch, ]
      grp <- cumsum(c(1, diff(x$pos) > window))
      for (g in unique(grp)) {
        y <- x[grp == g, ]
        pk <- y[which.max(y$score), ]
        r2 <- NA
        if (!is.null(pheno) && pk$marker %in% rownames(geno$dose) && t %in% names(pheno)) {
          v <- stats::aggregate(pheno[[t]], list(acc = pheno$accession), mean, na.rm = TRUE)
          dd <- geno$dose[pk$marker, v$acc]
          ok <- !is.na(dd) & !is.na(v$x)
          if (sum(ok) > 5 && stats::var(dd[ok]) > 0) r2 <- summary(stats::lm(v$x[ok] ~ dd[ok]))$r.squared
        }
        out[[length(out) + 1]] <- data.frame(region = paste0("G", length(out) + 1), trait = t, source = "GWAS", group = as.character(ch),
                                             peak_cM = NA, peak_marker = pk$marker, chrom = as.character(ch),
                                             start = max(0, min(y$pos) - window), end = max(y$pos) + window,
                                             n_markers = length(unique(y$marker)), peak_score = pk$score, peak_model = pk$model,
                                             r2_peak = r2, stringsAsFactors = FALSE)
      }
    }
  }
  if (length(out)) do.call(rbind, lapply(out, function(d) d[, unique(c("region", "trait", "source", "group", "peak_cM", "peak_marker", "chrom", "start", "end", "n_markers", names(d)))])) else NULL
}

# variance of the trait explained by the dosages of the peak markers, alone
# and together (engine independent): y = accession values (named), dose =
# markers x individuals
pp_peak_r2 <- function(y, dose, markers) {
  markers <- intersect(markers, rownames(dose))
  ids <- intersect(names(y)[!is.na(y)], colnames(dose))
  if (!length(markers) || length(ids) < 10) return(list(each = setNames(rep(NA, length(markers)), markers), joint = NA))
  X <- t(dose[markers, ids, drop = FALSE])
  yy <- y[ids]
  each <- vapply(markers, function(m) { ok <- !is.na(X[, m]); if (sum(ok) > 5 && stats::var(X[ok, m]) > 0) summary(stats::lm(yy[ok] ~ X[ok, m]))$r.squared else NA }, 0)
  ok <- stats::complete.cases(X)
  joint <- if (sum(ok) > length(markers) + 5) summary(stats::lm(yy[ok] ~ X[ok, , drop = FALSE]))$r.squared else NA
  list(each = each, joint = joint)
}

# per trait: loci detected (a lower bound of the number of genes), the
# genetic variance they explain and what is left (small-effect, polygenic)
pp_loci_summary <- function(traits, n_loci, explained, h2) {
  lapply(traits, function(t) {
    H2 <- h2[[t]]
    ex <- explained[[t]]
    list(trait = t, loci_detected = n_loci[[t]] %||% 0L, variance_explained = ex,
         H2 = H2, unexplained_genetic = if (!is.null(H2) && !is.na(H2) && !is.null(ex) && !is.na(ex)) max(0, H2 - ex) else NA,
         interpretation = if ((n_loci[[t]] %||% 0) == 0) "No locus passed the threshold: the trait may be controlled by many small-effect genes, or the population is too small to detect them."
                          else if (!is.null(H2) && !is.na(H2) && !is.null(ex) && !is.na(ex) && H2 - ex > 0.2)
                            sprintf("At least %d locus/loci; about %.0f%% of the variance is genetic but not explained by them, which points to more, smaller-effect genes.", n_loci[[t]], 100 * (H2 - ex))
                          else sprintf("At least %d locus/loci; they explain most of the genetic variance (oligogenic).", n_loci[[t]]))
  })
}

# ---------------------------------------------------------------------------
# figures drawn by the packages themselves, saved as PNG for the results page
# ---------------------------------------------------------------------------

# PNG of a plot: 'expr' draws with base graphics or returns a ggplot / grid
# object. Never fatal: a figure that fails is skipped with a warning. Returns
# list(file, title, group) for results$plots, or NULL.
pp_png <- function(out, id, title, group, expr, width = 1400, height = 800, res = 130) {
  id <- gsub("[^A-Za-z0-9_]", "_", id)
  file <- paste0(out, ".plot_", id, ".png")
  grDevices::png(file, width = width, height = height, res = res, type = if (capabilities("cairo")) "cairo" else "Xlib")
  dev <- grDevices::dev.cur()
  ok <- tryCatch({
    v <- withVisible(force(expr))
    if (inherits(v$value, c("gg", "ggplot", "trellis"))) print(v$value)
    else if (inherits(v$value, c("grob", "gtable"))) grid::grid.draw(v$value)
    TRUE
  }, error = function(e) { pp_warn("The figure '", title, "' could not be drawn: ", conditionMessage(e)); FALSE })
  # close this PNG (and any device a package opened meanwhile) before the file is checked
  while (grDevices::dev.cur() >= dev && grDevices::dev.cur() > 1) grDevices::dev.off()
  if (!ok || !file.exists(file) || file.info(file)$size < 1000) { if (file.exists(file)) unlink(file); return(NULL) }
  list(file = basename(file), title = title, group = group)
}

# histograms of the trait values used (one panel per trait)
pp_plot_traits <- function(pheno, traits) {
  n <- length(traits)
  op <- graphics::par(mfrow = c(ceiling(n / min(n, 3)), min(n, 3)), mar = c(4, 4, 2.5, 1))
  on.exit(graphics::par(op))
  for (t in traits) {
    v <- suppressWarnings(as.numeric(pheno[[t]]))
    graphics::hist(v, main = sub("\\|.*$", "", t), xlab = "value", col = "#9cc9a8", border = "white", breaks = 20)
  }
}

# bar chart of the dosage classes (0..ploidy)
pp_plot_dosages <- function(dose, ploidy, main = "Dosage classes") {
  tb <- table(factor(as.vector(dose), levels = 0:ploidy), useNA = "always")
  names(tb)[length(tb)] <- "NA"
  graphics::barplot(tb, col = c(grDevices::hcl.colors(ploidy + 1, "Teal"), "grey80"), main = main,
                    xlab = "ALT allele dosage", ylab = "calls", border = NA)
}

# ---------------------------------------------------------------------------
# Reference linkage maps (downloaded from a catalogue entry, or uploaded)
# ---------------------------------------------------------------------------

# header names recognised for each column of a map table (lower case,
# spaces and dots read as underscores)
PP_MAP_COLUMNS <- list(
  marker = c("marker", "marker_name", "markername", "marker_id", "snp", "snp_id", "snp_name", "locus", "loci", "name", "id", "probe", "probe_id"),
  group  = c("linkage_group", "lg", "group", "linkage", "lg_name", "homology_group", "hg", "chromosome_lg"),
  cM     = c("position_cm", "cm", "pos_cm", "genetic_position", "genetic_distance", "distance", "position", "map_position", "cm_position", "location"),
  chrom  = c("chromosome", "chrom", "chr", "physical_chromosome", "scaffold", "seqid", "sequence"),
  bp     = c("position_bp", "bp", "pos_bp", "physical_position", "genome_position", "genome_pos", "pos", "start", "coordinate")
)

pp_norm_header <- function(x) gsub("^_+|_+$", "", gsub("[^a-z0-9]+", "_", tolower(trimws(x))))

# which column holds what: explicit names first (columns = list(marker = "SNP", ...)),
# then the recognised header names; a chromosome column doubles as the
# linkage group when there is no group column
pp_map_detect <- function(tab, columns = list()) {
  h <- pp_norm_header(names(tab))
  pick <- function(k) {
    if (!is.null(columns[[k]])) {
      i <- match(pp_norm_header(columns[[k]]), h)
      if (is.na(i)) stop(sprintf("The column '%s' (%s) is not in the file; its columns are: %s.", columns[[k]], k, paste(names(tab), collapse = ", ")))
      return(i)
    }
    i <- match(PP_MAP_COLUMNS[[k]], h)
    i[!is.na(i)][1]
  }
  idx <- lapply(setNames(names(PP_MAP_COLUMNS), names(PP_MAP_COLUMNS)), pick)
  # a header used twice keeps its first meaning (marker > group > cM > chrom > bp)
  used <- integer(0)
  for (k in names(idx)) { if (!is.na(idx[[k]]) && idx[[k]] %in% used) idx[[k]] <- NA; used <- c(used, idx[[k]][!is.na(idx[[k]])]) }
  if (is.na(idx$group) && !is.na(idx$chrom)) { idx$group <- idx$chrom }
  if (is.na(idx$marker) || is.na(idx$group) || is.na(idx$cM))
    stop(sprintf("The map needs the columns marker, linkage_group and position_cM; this file has: %s.", paste(names(tab), collapse = ", ")))
  idx
}

# chromosome / linkage-group key, for matching names written differently:
# 'chr01', 'Chr1', 'ST4.03ch01', 'LG1', 'Ib01', '1' -> '1'; '1A', 'LG1a' -> '1a';
# subgenome groups 'LG1-1', 'Fvb1-1' -> '1-1'; roman 'chromosomeIV' -> '4'
pp_chrom_key <- function(x) {
  x <- tolower(trimws(as.character(x)))
  rom <- grepl("^(chromosome|chrom|chr|lg|group)?[ _.-]*[ivxl]+$", x)
  if (any(rom)) x[rom] <- as.character(as.integer(utils::as.roman(toupper(sub("^(chromosome|chrom|chr|lg|group)?[ _.-]*", "", x[rom])))))
  pat <- "[0-9]+([-.][0-9]+)?[a-z]?$"
  k <- x
  has <- grepl(pat, x)
  k[has] <- gsub("(^|[-.])0+([0-9])", "\\1\\2", regmatches(x, regexpr(pat, x)))
  k
}

# reads a map file (csv, tsv, txt, xlsx/xls; sheet and skip optional)
pp_read_map_file <- function(file, sheet = NULL, skip = 0) {
  ext <- tolower(tools::file_ext(file))
  if (ext %in% c("xlsx", "xls")) {
    tab <- as.data.frame(readxl::read_excel(file, sheet = sheet %||% 1, skip = skip %||% 0, .name_repair = "minimal"), stringsAsFactors = FALSE)
  } else {
    first <- readLines(file, n = (skip %||% 0) + 1, warn = FALSE)
    line <- first[length(first)]
    sep <- if (grepl("\t", line)) "\t" else if (grepl(",", line)) "," else if (grepl(";", line)) ";" else ""
    tab <- utils::read.table(file, header = TRUE, sep = sep, skip = skip %||% 0, quote = "\"'", comment.char = "",
                             stringsAsFactors = FALSE, check.names = FALSE, fill = TRUE, strip.white = TRUE)
  }
  tab[, names(tab) != "", drop = FALSE]
}

# the normalised map: group, marker, cM (+ chrom, bp when known), sorted by
# group (natural order) and cM. Duplicated markers keep their first
# position; markers named like chromosome_position give chrom and bp.
# name_regex: a Perl regular expression whose two groups are the chromosome
# and base pair of a marker name (e.g. '^Tf_(?:Tl_)?S(\\d+)_(\\d+)'); marker_prefix:
# list(pattern, prefix) prefixes the names matching pattern (e.g. SolCAP names
# published without 'solcap_snp_')
pp_normalize_map <- function(tab, columns = list(), group_prefix_strip = TRUE, name_regex = NULL, marker_prefix = NULL) {
  idx <- pp_map_detect(tab, columns)
  num <- function(v) suppressWarnings(as.numeric(gsub(",", ".", as.character(v))))
  m <- data.frame(group = trimws(as.character(tab[[idx$group]])), marker = trimws(as.character(tab[[idx$marker]])),
                  cM = num(tab[[idx$cM]]), stringsAsFactors = FALSE)
  m$chrom <- if (!is.na(idx$chrom)) trimws(as.character(tab[[idx$chrom]])) else NA_character_
  m$chrom[!is.na(m$chrom) & m$chrom == ""] <- NA
  m$bp <- if (!is.na(idx$bp)) num(tab[[idx$bp]]) else NA_real_
  notes <- list(columns = lapply(idx, function(i) if (is.na(i)) NULL else names(tab)[i]), rows_in = nrow(m))
  if (!is.null(marker_prefix) && !is.null(marker_prefix$pattern)) {
    hit <- grepl(marker_prefix$pattern, m$marker, perl = TRUE)
    m$marker[hit] <- paste0(marker_prefix$prefix, m$marker[hit])
    notes$names_prefixed <- sum(hit)
  }
  if (!is.null(name_regex)) {
    hit <- is.na(m$bp) & grepl(name_regex, m$marker, perl = TRUE)
    if (any(hit)) {
      mm <- regmatches(m$marker[hit], regexec(name_regex, m$marker[hit], perl = TRUE))
      m$chrom[hit] <- vapply(mm, `[`, "", 2)
      m$bp[hit] <- as.numeric(vapply(mm, `[`, "", 3))
      notes$positions_from_names <- sum(hit)
    }
  }
  bad <- is.na(m$marker) | m$marker == "" | is.na(m$cM) | is.na(m$group) | m$group == ""
  notes$rows_without_position <- sum(bad)
  m <- m[!bad, ]
  if (!nrow(m)) stop("No row has a marker, a linkage group and a numeric position in cM.")
  # chromosome and position from names like S1_12345, chr01_12345, Chr1:12345
  # only when the part before the position looks like a chromosome (chr01, A01, S2, Fvb1-1, scaffold12)
  pat <- "^(.*?)[_:]([0-9]{3,})$"
  chr_like <- "^(chr|chromosome|ch|scaffold|scf|contig|lg)?[A-Za-z]{0,3}[0-9]+([-.][0-9]+)?[A-Za-z]?$"
  from_name <- is.na(m$bp) & grepl(pat, m$marker) & grepl(chr_like, sub(pat, "\\1", m$marker), ignore.case = TRUE)
  if (any(from_name)) {
    m$chrom[from_name & is.na(m$chrom)] <- sub(pat, "\\1", m$marker[from_name & is.na(m$chrom)])
    m$bp[from_name] <- as.numeric(sub(pat, "\\2", m$marker[from_name]))
    notes$positions_from_names <- (notes$positions_from_names %||% 0) + sum(from_name)
  }
  dup <- duplicated(m$marker)
  notes$duplicated_markers <- sum(dup)
  if (any(dup)) notes$duplicated_examples <- utils::head(unique(m$marker[dup]), 5)
  m <- m[!dup, ]
  key <- pp_chrom_key(m$group)
  num_key <- suppressWarnings(as.numeric(sub("[-.].*$", "", sub("[a-z]$", "", key))))
  sub_key <- suppressWarnings(as.numeric(ifelse(grepl("[-.]", key), sub("^[0-9]+[-.]([0-9]+).*$", "\\1", key), 0)))
  m <- m[order(is.na(num_key), num_key, sub_key, key, m$cM), ]
  # only when no two group names fall on the same key ('LG1-1' and 'LG1-2' stay apart)
  if (group_prefix_strip && all(grepl("^[0-9]+([-.][0-9]+)?[a-z]?$", pp_chrom_key(m$group))) &&
      length(unique(pp_chrom_key(m$group))) == length(unique(m$group))) {
    # '01', 'LG1', 'chr01' -> '1' when every group has a number; the original stays in notes
    notes$group_names <- unique(m$group)
    m$group <- toupper(pp_chrom_key(m$group))
  }
  rownames(m) <- NULL
  list(map = m, notes = notes)
}

pp_map_summary <- function(m) {
  do.call(rbind, lapply(split(m, factor(m$group, levels = unique(m$group))), function(g) {
    d <- diff(sort(g$cM))
    data.frame(group = g$group[1], n_markers = nrow(g), start_cM = min(g$cM), length_cM = round(max(g$cM) - min(g$cM), 2),
               max_gap_cM = if (length(d)) round(max(d), 2) else 0,
               with_physical = sum(!is.na(g$bp)), stringsAsFactors = FALSE)
  }))
}

pp_plot_reference_map <- function(m, main = "Reference linkage map") {
  gs <- unique(m$group)
  len <- tapply(m$cM, factor(m$group, levels = gs), max)
  graphics::par(mar = c(4, 4, 3, 1))
  graphics::plot(NA, xlim = c(0.5, length(gs) + 0.5), ylim = rev(c(0, max(len, na.rm = TRUE) * 1.02)), xaxt = "n",
                 xlab = "Linkage group", ylab = "cM", main = main)
  graphics::axis(1, at = seq_along(gs), labels = gs, las = if (length(gs) > 15) 2 else 1, cex.axis = 0.8)
  for (i in seq_along(gs)) {
    y <- m$cM[m$group == gs[i]]
    graphics::rect(i - 0.18, min(y), i + 0.18, max(y), col = "grey92", border = "grey40")
    graphics::segments(i - 0.18, y, i + 0.18, y, col = "#3465a4", lwd = 0.6)
  }
}

# markers of a MAPpoly dataset placed on a reference map: by marker name
# (exact, then case-insensitive), then by chromosome and base pair when both
# sides have physical positions. Returns data.frame(marker, group, cM, by).
pp_reference_match <- function(mrk, chrom, pos, ref) {
  out <- data.frame(marker = mrk, group = NA_character_, cM = NA_real_, by = NA_character_, stringsAsFactors = FALSE)
  i <- match(mrk, ref$marker)
  j <- match(tolower(mrk), tolower(ref$marker))
  i[is.na(i)] <- j[is.na(i)]
  out$group[!is.na(i)] <- ref$group[i[!is.na(i)]]
  out$cM[!is.na(i)] <- ref$cM[i[!is.na(i)]]
  out$by[!is.na(i)] <- "name"
  ok <- !is.na(ref$bp) & !is.na(ref$chrom)
  if (any(ok) && !is.null(pos)) {
    rk <- paste(pp_chrom_key(ref$chrom[ok]), round(ref$bp[ok]))
    dk <- paste(pp_chrom_key(chrom), round(as.numeric(pos)))
    k <- match(dk, rk)
    use <- is.na(out$group) & !is.na(k) & !is.na(pos)
    out$group[use] <- ref$group[ok][k[use]]
    out$cM[use] <- ref$cM[ok][k[use]]
    out$by[use] <- "position"
  }
  out
}

# read counts of a VCF (FORMAT AD = ref,alt; or RA and AO): list(ref, size:
# markers x samples; info: marker, chrom, pos, ref, alt; multi: multi-allelic
# counts, set to missing)
pp_read_counts <- function(file) {
  vcf <- vcfR::read.vcfR(file, verbose = FALSE)
  fix <- as.data.frame(vcf@fix, stringsAsFactors = FALSE)
  ids <- ifelse(is.na(fix$ID) | fix$ID == ".", paste0(fix$CHROM, "_", fix$POS), fix$ID)
  fmt <- strsplit(vcf@gt[1, "FORMAT"], ":")[[1]]
  samples <- colnames(vcf@gt)[-1]
  multi <- 0
  num <- function(x) suppressWarnings(matrix(as.numeric(x), nrow(vcf@gt), dimnames = list(ids, samples)))
  if ("AD" %in% fmt) {
    ad <- vcfR::extract.gt(vcf, element = "AD")
    r <- num(sub(",.*$", "", ad))
    alt <- num(sub("^[^,]*,", "", ad))
    m <- grepl(",.*,", ad)
    multi <- sum(m)
    r[m] <- NA; alt[m] <- NA
  } else if (all(c("RA", "AO") %in% fmt)) {
    r <- num(vcfR::extract.gt(vcf, element = "RA"))
    alt <- num(vcfR::extract.gt(vcf, element = "AO"))
  } else {
    stop("the VCF has no AD (or RA and AO) read counts; updog needs reference and alternative read counts per sample")
  }
  list(ref = r, size = r + alt, multi = multi,
       info = data.frame(marker = ids, chrom = fix$CHROM, pos = fix$POS, ref = fix$REF, alt = fix$ALT, stringsAsFactors = FALSE))
}

# VCF with polyploid GT: dosage d -> (ploidy - d) zeros and d ones
pp_write_calls <- function(file, dose, info, ploidy, source) {
  gt <- vapply(0:ploidy, function(x) paste(c(rep("0", ploidy - x), rep("1", x)), collapse = "/"), "")
  none <- paste(rep(".", ploidy), collapse = "/")
  or <- function(x, d) ifelse(is.na(x), d, x)
  body <- vapply(seq_len(nrow(dose)), function(i) {
    d <- dose[i, ]
    paste(c(or(info$chrom[i], "0"), or(info$pos[i], i), info$marker[i], or(info$ref[i], "A"), or(info$alt[i], "B"), ".", "PASS", ".", "GT:DS",
            paste(ifelse(is.na(d), none, gt[d + 1]), or(d, "."), sep = ":")), collapse = "\t")
  }, "")
  writeLines(c("##fileformat=VCFv4.2", sprintf("##source=Breedbase Tools for polyploids (%s)", source), sprintf("##ploidy=%d", ploidy),
               '##FORMAT=<ID=GT,Number=1,Type=String,Description="Genotype">',
               '##FORMAT=<ID=DS,Number=1,Type=Float,Description="ALT allele dosage">',
               paste(c("#CHROM", "POS", "ID", "REF", "ALT", "QUAL", "FILTER", "INFO", "FORMAT", colnames(dose)), collapse = "\t"), body), file)
}

# dosages of an F1 family from its read counts: updog, F1 model with both
# parents, the caller MAPpoly imports (import_from_updog). As there, the
# parental dosages are those of the fitted model and calls under min_prob are
# missing. Markers with reads in too few individuals are not fitted; those with
# over max_mis of the family misclassified are dropped. Returns
# list(dose: ALT dosages with the parents first, info, n_input, n_low, n_mis)
pp_call_f1 <- function(cn, p1, p2, offspring, ploidy, min_prob = 0.95, max_missing = 0.2, max_mis = 0.2, ncpus = 1) {
  ids <- c(p1, p2, offspring)
  size <- cn$size[, ids, drop = FALSE]
  ok <- rowMeans(!is.na(size) & size > 0) >= 1 - max_missing & !duplicated(cn$info$marker)
  if (!any(ok)) stop("no marker has reads in enough individuals of the family")
  m <- updog::multidog(refmat = cn$ref[ok, ids, drop = FALSE], sizemat = size[ok, , drop = FALSE], ploidy = ploidy, model = "f1",
                       p1_id = p1, p2_id = p2, nc = ncpus)
  g <- updog::format_multidog(m, varname = "geno")
  g[updog::format_multidog(m, varname = "maxpostprob") < min_prob] <- NA
  sn <- m$snpdf[match(rownames(g), m$snpdf$snp), ]
  dose <- ploidy - cbind(sn$p1geno, sn$p2geno, g[, offspring, drop = FALSE])    # updog counts the REF allele
  colnames(dose) <- ids
  storage.mode(dose) <- "integer"
  keep <- !is.na(sn$prop_mis) & sn$prop_mis <= max_mis
  info <- cn$info[match(rownames(dose), cn$info$marker), ]
  info$pos <- suppressWarnings(as.numeric(info$pos))
  # genome order, as in a protocol
  o <- order(info$chrom, info$pos)
  o <- o[keep[o]]
  list(dose = dose[o, , drop = FALSE], info = info[o, ], n_input = nrow(cn$ref), n_low = sum(!ok), n_mis = sum(!keep))
}
