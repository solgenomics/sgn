# Tools for polyploids - functions of cross_plan.R (plan a mapping cross).
# Needs polyploid_lib.R; no other package.
#
# Author: Chris Simoes <ccs263@cornell.edu>

# gametes of a parent with ALT dosage d (random chromosome segregation, no
# double reduction): probability of 0..ploidy/2 ALT copies
cp_gametes <- function(d, ploidy) stats::dhyper(0:(ploidy / 2), d, ploidy - d, ploidy / 2)

# expected progeny dosages (0..ploidy) of a cross
cp_progeny <- function(d1, d2, ploidy) {
  g1 <- cp_gametes(d1, ploidy)
  g2 <- cp_gametes(d2, ploidy)
  p <- numeric(ploidy + 1)
  for (i in seq_along(g1)) for (j in seq_along(g2)) p[i + j - 1] <- p[i + j - 1] + g1[i] * g2[j]
  p
}

# approximate power to detect one QTL that explains a share h2 of the variance
# of the accession means in an F1 of n individuals: F test of the parental
# homologue effects (2x: 3 df, 4x: 6 df) with markers that follow the QTL fully
cp_power <- function(n, h2, ploidy, alpha = 1e-4) {
  df1 <- if (ploidy == 2) 3 else 2 * (ploidy - 1)
  df2 <- n - df1 - 1
  if (df2 < 1) return(0)
  stats::pf(stats::qf(1 - alpha, df1, df2), df1, df2, ncp = n * h2 / (1 - h2), lower.tail = FALSE)
}

# smallest family (steps of 10, up to 2000) with the wanted power
cp_needed <- function(h2, ploidy, power = 0.8, alpha = 1e-4) {
  for (n in seq(20, 2000, 10)) if (cp_power(n, h2, ploidy, alpha) >= power) return(n)
  NA_integer_
}

# genome windows with a marker, one id per marker (NA without a position)
cp_windows <- function(info, size = 5e6) {
  ok <- !is.na(info$chrom) & info$chrom != "" & info$chrom != "0" & !is.na(info$pos)
  ifelse(ok, paste(info$chrom, floor(info$pos / size), sep = ":"), NA)
}

# per parent: marker states. seg = segregates in the gametes (0 < dosage < ploidy)
cp_parent_markers <- function(dose, ploidy) {
  data.frame(name = colnames(dose), called = colSums(!is.na(dose)),
             heterozygous = colMeans(dose > 0 & dose < ploidy, na.rm = TRUE), stringsAsFactors = FALSE)
}

# marker information of one cross. coverage_x = share of the genome windows
# (those with a marker called in both parents) where parent x segregates: QTL alleles
# of a parent can be followed only there. similarity = 1 - mean dosage
# difference / ploidy.
cp_pair_markers <- function(x, y, ploidy, win) {
  ok <- !is.na(x) & !is.na(y)
  s1 <- ok & x > 0 & x < ploidy
  s2 <- ok & y > 0 & y < ploidy
  w <- unique(win[ok & !is.na(win)])
  cov <- function(s) if (length(w)) length(unique(win[s & !is.na(win)])) / length(w) else NA_real_
  simplex1 <- sum(ok & x %in% c(1, ploidy - 1) & y %in% c(0, ploidy))
  simplex2 <- sum(ok & y %in% c(1, ploidy - 1) & x %in% c(0, ploidy))
  list(markers = sum(ok), seg_p1 = sum(s1 & !s2), seg_p2 = sum(s2 & !s1), seg_both = sum(s1 & s2),
       simplex_p1 = simplex1, simplex_p2 = simplex2, coverage_p1 = cov(s1), coverage_p2 = cov(s2),
       similarity = if (any(ok)) 1 - mean(abs(x[ok] - y[ok])) / ploidy else NA_real_)
}

# S-locus markers of two parents: number called in both and with another dosage
cp_s_markers <- function(x, y) {
  ok <- !is.na(x) & !is.na(y)
  c(compared = sum(ok), different = sum(x[ok] != y[ok]))
}

# one row per unordered pair, in its better direction
cp_best_direction <- function(d) {
  key <- paste(pmin(d$female, d$male), pmax(d$female, d$male))
  rate <- ifelse(is.na(d$seeds_per_flower), -1, d$seeds_per_flower)
  d <- d[order(key, d$rank, -rate, d$female), ]
  k <- paste(pmin(d$female, d$male), pmax(d$female, d$male))
  d[!duplicated(k), ]
}

# order of the crosses: can it be made, target markers that segregate,
# coverage of the parent with fewer segregating windows (5% steps), then the
# less similar parents, then the parents not related by pedigree
cp_rank <- function(p) {
  z <- function(v, fill) if (is.null(v)) rep(fill, nrow(p)) else ifelse(is.na(v), fill, v)
  cov <- if (is.null(p$coverage_p1)) rep(-1, nrow(p)) else z(pmin(p$coverage_p1, p$coverage_p2), -1)
  related <- p$relation %in% c("same 4x clone", "full sibs", "parent and offspring", "half sibs")
  p[order(p$rank, -z(p$targets, 0), -round(cov * 20), z(p$similarity, 1), related, p$female_name, p$male_name), ]
}

# ---------------------------------------------------------------------------
# dihaploids: is it from the clone only, and which wanted alleles it carries
# ---------------------------------------------------------------------------

# "marker" (ALT allele wanted) or "marker=REF"
cp_wanted <- function(x) {
  x <- unique(as.character(unlist(x)))
  data.frame(marker = sub("=(REF|ALT)$", "", x, ignore.case = TRUE), ref = grepl("=REF$", x, ignore.case = TRUE), stringsAsFactors = FALSE)
}

# dosages of the 4x clones at the markers of the 2x calls (matched by name).
# A marker with REF and ALT exchanged is turned; other alleles are left out
cp_align <- function(info, geno4) {
  i <- match(info$marker, geno4$info$marker)
  d <- geno4$dose[i, , drop = FALSE]
  r4 <- toupper(geno4$info$ref[i]); a4 <- toupper(geno4$info$alt[i])
  r2 <- toupper(info$ref); a2 <- toupper(info$alt)
  known <- !is.na(r4) & !is.na(a4) & !is.na(r2) & !is.na(a2)
  turn <- known & r2 == a4 & a2 == r4
  d[turn, ] <- 4L - d[turn, ]
  d[known & !turn & !(r2 == r4 & a2 == a4), ] <- NA
  rownames(d) <- info$marker
  d
}

# more hits among n markers than a rate explains (one-sided binomial test)
cp_exceeds <- function(k, n, rate, alpha = 0.05) n > 0 & k / pmax(n, 1) > rate & stats::pbinom(k - 1, n, rate, lower.tail = FALSE) < alpha

# one putative dihaploid (x, 0..2) against its clone (0..4) and its inducers
# (matrix 0..2, or NULL). Where the clone has one allele only the dihaploid must
# be homozygous for it; another allele is not from the clone. 'inducer' = share
# of those markers with it where every inducer is homozygous for it; 'other' =
# where no inducer has it (another plant: mixed samples, wrong clone);
# 'foreign' = at all of them, whatever the inducer. A few such calls are
# errors: a share counts when it is significantly above 'limit'. A chromosome is
# named when at least half of its markers are strange (p < 0.001).
cp_origin <- function(x, clone, inducers, chrom, limit = 0.05, min_markers = 20) {
  fixed <- !is.na(x) & !is.na(clone) & clone %in% c(0, 4)
  strange <- ifelse(clone == 0, x > 0, x < 2)
  out <- list(n_clone = sum(fixed), foreign = NA_real_, n_inducer = 0, inducer = NA_real_, n_other = 0, other = NA_real_, chromosomes = "")
  if (any(fixed)) out$foreign <- mean(strange[fixed])
  by_chrom <- function(s) {
    ch <- chrom[s]
    ok <- !is.na(ch) & ch != "" & ch != "0"
    if (!any(ok)) return("")
    n <- tapply(strange[s][ok], ch[ok], length)
    m <- tapply(strange[s][ok], ch[ok], sum)
    paste(names(n)[m / n >= 0.5 & cp_exceeds(m, n, limit, 0.001)], collapse = ", ")
  }
  if (!is.null(inducers) && ncol(inducers)) {
    want <- ifelse(clone == 0, 2, 0)
    all_known <- rowSums(is.na(inducers)) == 0
    dx <- fixed & all_known & rowSums(inducers != want, na.rm = TRUE) == 0
    no <- fixed & all_known & rowSums(inducers != 2 - want, na.rm = TRUE) == 0
    out$n_inducer <- sum(dx)
    out$n_other <- sum(no)
    if (any(dx)) out$inducer <- mean(strange[dx])
    if (any(no)) out$other <- mean(strange[no])
    if (out$n_inducer >= min_markers) {
      out$chromosomes <- by_chrom(dx)
      out$status <- if (out$n_other >= min_markers && cp_exceeds(sum(strange[no]), out$n_other, limit)) "mismatch" else if (out$inducer >= 0.5) "hybrid" else if (cp_exceeds(sum(strange[dx]), out$n_inducer, limit) || out$chromosomes != "") "partial" else "clean"
      return(out)
    }
  }
  if (out$n_clone < min_markers) { out$status <- "untested"; return(out) }
  out$chromosomes <- by_chrom(fixed)
  out$status <- if (cp_exceeds(sum(strange[fixed]), out$n_clone, limit) || out$chromosomes != "") "foreign" else "clean"
  out
}

# copies (0..2) of the wanted allele at each marker
cp_copies <- function(x, wanted) {
  d <- x[wanted$marker]
  unname(ifelse(wanted$ref, 2L - d, d))
}

# a haplotype followed by several markers: yes (at every called marker), no,
# part (at some: a recombinant, or a marker that is not diagnostic), unknown
cp_carrier <- function(copies) {
  k <- copies[!is.na(copies)]
  if (!length(k)) "unknown" else if (all(k > 0)) "yes" else if (all(k == 0)) "no" else "part"
}

# ---------------------------------------------------------------------------
# marker-assisted selection: does a marker follow the trait here
# ---------------------------------------------------------------------------

# first principal components of up to 3000 markers (accessions x components),
# NULL with fewer than 100 polymorphic markers or 30 accessions
cp_structure <- function(dose, n_pc = 3) {
  x <- dose[rowMeans(is.na(dose)) <= 0.2, , drop = FALSE]
  s <- apply(x, 1, stats::sd, na.rm = TRUE)
  x <- x[!is.na(s) & s > 0, , drop = FALSE]
  if (nrow(x) < 100 || ncol(x) < 30) return(NULL)
  if (nrow(x) > 3000) x <- x[round(seq(1, nrow(x), length.out = 3000)), ]
  m <- rowMeans(x, na.rm = TRUE)
  x <- x - m
  x[is.na(x)] <- 0
  e <- eigen(crossprod(x), symmetric = TRUE)
  p <- e$vectors[, seq_len(n_pc), drop = FALSE]
  dimnames(p) <- list(colnames(dose), paste0("PC", seq_len(n_pc)))
  p
}

# accession values (named) on the copies of the wanted allele (named): effect of
# one copy, its share of the variance, p-value, and p-value with the
# principal components in the model. Needs 20 accessions and 5 with and
# without the allele, or at two dosages when all carry it
cp_marker_test <- function(copies, y, pcs = NULL) {
  id <- intersect(names(copies)[!is.na(copies)], names(y)[!is.na(y)])
  k <- copies[id]
  v <- y[id]
  out <- data.frame(n = length(id), n_carriers = sum(k > 0), mean_carriers = if (any(k > 0)) mean(v[k > 0]) else NA_real_, mean_others = if (any(k == 0)) mean(v[k == 0]) else NA_real_,
                    effect = NA_real_, r2 = NA_real_, p_value = NA_real_, p_adjusted = NA_real_, note = "", stringsAsFactors = FALSE)
  if (length(id) < 20 || sum(table(k) >= 5) < 2) { out$note <- "too few accessions with and without the allele"; return(out) }
  if (stats::sd(v) == 0) { out$note <- "the trait does not vary"; return(out) }
  s <- summary(stats::lm(v ~ k))
  out$effect <- s$coefficients[2, 1]
  out$r2 <- s$r.squared
  out$p_value <- s$coefficients[2, 4]
  if (!is.null(pcs) && all(id %in% rownames(pcs))) {
    cf <- summary(stats::lm(v ~ k + pcs[id, ]))$coefficients
    if ("k" %in% rownames(cf)) out$p_adjusted <- cf["k", 4]
  }
  out
}
