# Tools for polyploids - combining linkage maps, and the markers of a
# genotyping protocol, by their chromosome positions.
#
# The genome is the bridge: in every linkage group the cM positions of the
# markers rise with their base pairs, so each map gives a curve cM = f(bp) for
# a chromosome. The curves of all maps are averaged (as cM per bp, only where a
# map has markers), and every marker with a position on the same assembly gets
# its cM from the average curve. Needs pp_chrom_key() of polyploid_lib.R.

# indices of the longest non-decreasing subsequence of x: the markers of a
# group whose cM order agrees with the genome
pp_longest_increasing <- function(x) {
  n <- length(x)
  if (!n) return(integer(0))
  tail_i <- integer(0); prev <- integer(n)
  for (i in seq_len(n)) {
    k <- if (length(tail_i)) findInterval(x[i], x[tail_i]) else 0L
    prev[i] <- if (k > 0) tail_i[k] else 0L
    tail_i[k + 1L] <- i
  }
  out <- integer(length(tail_i)); i <- tail_i[length(tail_i)]
  for (j in rev(seq_along(out))) { out[j] <- i; i <- prev[i] }
  out
}

# physical positions of the markers of a map: those of the protocol for the
# markers with the same name (they are on the assembly of the genotypes), else
# the map's own, unless the shared markers show that it is another assembly
pp_anchor_positions <- function(m, geno = NULL) {
  m$key <- pp_chrom_key(m$chrom); m$key[is.na(m$chrom)] <- NA
  m$bp[is.na(m$key)] <- NA; m$key[is.na(m$bp)] <- NA
  note <- list(own = sum(!is.na(m$bp)), by_name = 0, same_assembly = NA)
  if (is.null(geno) || !nrow(geno)) return(list(map = m, note = note))
  i <- match(tolower(m$marker), tolower(geno$marker))
  hit <- !is.na(i)
  note$by_name <- sum(hit)
  both <- hit & !is.na(m$bp)
  if (sum(both) >= 10) {
    same <- mean(m$key[both] == geno$key[i[both]] & abs(m$bp[both] - geno$bp[i[both]]) <= 1)
    note$same_assembly <- same >= 0.5
    if (!note$same_assembly) { m$bp[!hit] <- NA; m$key[!hit] <- NA }
  }
  m$bp[hit] <- geno$bp[i[hit]]; m$key[hit] <- geno$key[i[hit]]
  list(map = m, note = note)
}

# the curve of each linkage group of one map: list(curves, conflicts, skipped).
# A group belongs to the chromosome of most of its markers. conflicts: markers
# on another chromosome, or over tol cM away from the curve.
pp_map_curves <- function(m, map_name, min_anchors = 5, tol = 5) {
  curves <- list(); conf <- list(); skipped <- list()
  for (g in unique(m$group)) {
    x <- m[m$group == g & !is.na(m$bp), ]
    if (nrow(x) < min_anchors) {
      skipped[[length(skipped) + 1]] <- data.frame(map = map_name, group = g, markers = sum(m$group == g), anchors = nrow(x), reason = "too few positions")
      next
    }
    chrom <- names(sort(table(x$key), decreasing = TRUE))[1]
    off <- x[x$key != chrom, ]
    x <- x[x$key == chrom, ]
    r <- if (nrow(x) > 2 && stats::sd(x$cM) > 0 && stats::sd(x$bp) > 0) suppressWarnings(stats::cor(x$bp, x$cM, method = "spearman")) else 0
    flip <- r < 0
    top <- max(m$cM[m$group == g])
    y <- if (flip) top - x$cM else x$cM
    o <- order(x$bp, y); x <- x[o, ]; y <- y[o]
    k <- pp_longest_increasing(y)
    share <- length(k) / nrow(x)
    if (length(k) < min_anchors || share < 0.5 || abs(r) < 0.5) {
      skipped[[length(skipped) + 1]] <- data.frame(map = map_name, group = g, markers = sum(m$group == g), anchors = nrow(x),
                                                   reason = sprintf("order does not follow chromosome %s (rank correlation %.2f)", chrom, r))
      next
    }
    kn <- stats::aggregate(y[k], by = list(bp = x$bp[k]), FUN = mean)
    if (nrow(kn) < 2) next
    d <- abs(stats::approx(kn$bp, kn$x, x$bp, rule = 2)$y - y)
    bad <- d > tol
    add <- rbind(if (nrow(off)) data.frame(map = map_name, group = g, marker = off$marker, map_cM = off$cM, chrom = off$key, bp = off$bp, difference_cM = NA, problem = sprintf("on chromosome %s, the group is chromosome %s", off$key, chrom)),
                 if (any(bad)) data.frame(map = map_name, group = g, marker = x$marker[bad], map_cM = x$cM[bad], chrom = chrom, bp = x$bp[bad], difference_cM = round(d[bad], 1), problem = "order differs from the genome"))
    if (!is.null(add)) conf[[length(conf) + 1]] <- add
    curves[[length(curves) + 1]] <- list(map = map_name, group = g, chrom = chrom, bp = kn$bp, cM = kn$x, flip = flip, top = top,
                                         anchors = nrow(x), agree = share, r = abs(r))
  }
  list(curves = curves, conflicts = do.call(rbind, conf), skipped = do.call(rbind, skipped))
}

# average curve of one chromosome: the mean cM per bp of the curves that cover
# each interval; where none does, the mean rate of the chromosome
pp_average_curve <- function(curves) {
  bp <- sort(unique(unlist(lapply(curves, `[[`, "bp"))))
  mid <- (utils::head(bp, -1) + bp[-1]) / 2
  rates <- vapply(curves, function(k) {
    r <- rep(NA_real_, length(mid))
    ins <- mid > min(k$bp) & mid < max(k$bp)
    j <- findInterval(mid[ins], k$bp)
    r[ins] <- (diff(k$cM) / diff(k$bp))[j]
    r
  }, numeric(length(mid)))
  rate <- rowMeans(matrix(rates, nrow = length(mid)), na.rm = TRUE)
  cov <- is.finite(rate)
  mean_rate <- sum(rate[cov] * diff(bp)[cov]) / sum(diff(bp)[cov])
  rate[!cov] <- mean_rate
  list(bp = bp, cM = c(0, cumsum(rate * diff(bp))), rate = mean_rate, uncovered_bp = sum(diff(bp)[!cov]))
}

pp_curve_cM <- function(cv, bp) {
  y <- stats::approx(cv$bp, cv$cM, bp, rule = 2)$y
  lo <- bp < cv$bp[1]; hi <- bp > cv$bp[length(cv$bp)]
  y[lo] <- cv$cM[1] - (cv$bp[1] - bp[lo]) * cv$rate
  y[hi] <- cv$cM[length(cv$cM)] + (bp[hi] - cv$bp[length(cv$bp)]) * cv$rate
  y
}

# maps: named list of data.frame(group, marker, cM, chrom, bp); geno:
# data.frame(marker, chrom, bp) of the protocol, or NULL. Returns the combined
# map (group = chromosome) with how each marker was placed: 'map' (on a map),
# 'between' (its cM read from the curve) or 'beyond' (outside the mapped part).
pp_combine_maps <- function(maps, geno = NULL, tol = 5) {
  if (!is.null(geno)) {
    geno$key <- pp_chrom_key(geno$chrom)
    geno <- geno[!is.na(geno$bp) & !is.na(geno$chrom) & geno$chrom != "" & geno$chrom != "0", ]
  }
  an <- lapply(maps, pp_anchor_positions, geno = geno)
  cu <- lapply(names(maps), function(n) pp_map_curves(an[[n]]$map, n, tol = tol))
  curves <- unlist(lapply(cu, `[[`, "curves"), recursive = FALSE)
  info <- do.call(rbind, lapply(seq_along(maps), function(i) data.frame(
    map = names(maps)[i], markers = nrow(maps[[i]]), with_position = sum(!is.na(an[[i]]$map$bp)), shared_names = an[[i]]$note$by_name,
    other_assembly = isFALSE(an[[i]]$note$same_assembly), groups = length(unique(maps[[i]]$group)), groups_used = length(cu[[i]]$curves))))
  skipped <- do.call(rbind, lapply(cu, `[[`, "skipped"))
  if (!length(curves)) return(list(map = NULL, maps = info, skipped = skipped))
  chroms <- unique(vapply(curves, `[[`, "", "chrom"))
  avg <- lapply(stats::setNames(chroms, chroms), function(ch) pp_average_curve(Filter(function(k) k$chrom == ch, curves)))
  rng <- lapply(avg, function(v) range(v$bp))

  # every marker once: the protocol first (its names are the ones of the genotypes)
  all <- rbind(if (!is.null(geno) && nrow(geno)) data.frame(marker = geno$marker, key = geno$key, chrom = geno$chrom, bp = geno$bp, from = "genotypes"),
               do.call(rbind, lapply(names(maps), function(n) { m <- an[[n]]$map; m <- m[!is.na(m$bp), ]; if (nrow(m)) data.frame(marker = m$marker, key = m$key, chrom = m$chrom, bp = m$bp, from = n) })))
  on_map <- unique(unlist(lapply(an, function(x) { m <- x$map[!is.na(x$map$bp), ]; c(tolower(m$marker), paste(m$key, m$bp)) })))
  is_on <- tolower(all$marker) %in% on_map | paste(all$key, all$bp) %in% on_map
  dup <- duplicated(tolower(all$marker)) | (duplicated(paste(all$key, all$bp)) & all$from != "genotypes")
  all$how <- ifelse(is_on, "map", "between")
  all <- all[!dup, ]
  lost <- !all$key %in% chroms
  n_lost <- sum(lost); all <- all[!lost, ]
  all$cM <- NA_real_
  for (ch in chroms) {
    i <- all$key == ch
    all$cM[i] <- pp_curve_cM(avg[[ch]], all$bp[i])
    out <- i & all$how == "between" & (all$bp < rng[[ch]][1] | all$bp > rng[[ch]][2])
    all$how[out] <- "beyond"
  }
  # markers of a map without a position: through their cM in the group
  extra <- do.call(rbind, lapply(curves, function(k) {
    m <- an[[k$map]]$map; m <- m[m$group == k$group & is.na(m$bp), ]
    if (!nrow(m)) return(NULL)
    y <- if (k$flip) k$top - m$cM else m$cM
    kn <- stats::aggregate(k$bp, by = list(cM = k$cM), FUN = mean)
    if (nrow(kn) < 2) return(NULL)
    data.frame(marker = m$marker, key = k$chrom, chrom = NA_character_, bp = NA_real_, from = k$map, how = "map",
               cM = pp_curve_cM(avg[[k$chrom]], stats::approx(kn$cM, kn$x, y, rule = 2)$y))
  }))
  if (!is.null(extra)) { extra <- extra[!duplicated(tolower(extra$marker)) & !tolower(extra$marker) %in% tolower(all$marker), ]; all <- rbind(all, extra) }
  for (ch in chroms) { i <- all$key == ch; s <- min(all$cM[i]); all$cM[i] <- all$cM[i] - s; avg[[ch]]$shift <- s }
  num <- suppressWarnings(as.numeric(sub("[^0-9].*$", "", all$key)))
  all <- all[order(num, all$key, all$cM, all$bp), ]
  rownames(all) <- NULL
  by_chrom <- do.call(rbind, lapply(unique(all$key), function(ch) {
    a <- all[all$key == ch, ]; ks <- Filter(function(k) k$chrom == ch, curves)
    data.frame(chrom = ch, maps = length(unique(vapply(ks, `[[`, "", "map"))), groups = paste(vapply(ks, function(k) paste0(k$map, ": ", k$group), ""), collapse = "; "),
               markers = nrow(a), from_maps = sum(a$how == "map"), between = sum(a$how == "between"), beyond = sum(a$how == "beyond"),
               agree = round(mean(vapply(ks, `[[`, 0, "agree")), 3), length_cM = round(max(a$cM), 1))
  }))
  list(map = data.frame(group = all$key, marker = all$marker, cM = round(all$cM, 4), chrom = all$chrom, bp = all$bp, placed = all$how, from = all$from),
       maps = info, chromosomes = by_chrom, conflicts = do.call(rbind, lapply(cu, `[[`, "conflicts")), skipped = skipped,
       not_placed = n_lost, curves = curves, average = avg)
}

pp_plot_curves <- function(res) {
  ch <- res$chromosomes$chrom; nm <- unique(vapply(res$curves, `[[`, "", "map"))
  col <- c("#2a78d6", "#eb6834", "#1baf7a", "#eda100", "#e87ba4", "#008300")[seq_along(nm)]
  nc <- min(6, ceiling(sqrt(length(ch)))); nr <- ceiling(length(ch) / nc)
  graphics::par(mfrow = c(nr, nc), mar = c(3, 3, 2, 0.6), mgp = c(1.8, 0.6, 0), oma = c(if (length(nm) > 1) 2.2 else 0, 0, 0, 0))
  for (k in ch) {
    a <- res$map[res$map$group == k & !is.na(res$map$bp), ]
    ks <- lapply(Filter(function(z) z$chrom == k, res$curves), function(u) {
      u$cM <- u$cM + pp_curve_cM(res$average[[k]], u$bp[1]) - res$average[[k]]$shift - u$cM[1]; u })
    graphics::plot(range(a$bp) / 1e6, range(a$cM, unlist(lapply(ks, `[[`, "cM"))), type = "n", xlab = "Mb", ylab = "cM", main = paste("Chromosome", k), bty = "l", cex.main = 1)
    for (u in ks) graphics::lines(u$bp / 1e6, u$cM, col = col[match(u$map, nm)], lwd = 1.6)
    o <- order(a$bp); graphics::lines(a$bp[o] / 1e6, a$cM[o], lwd = 1.2, lty = 2, col = "grey15")
    graphics::rug(a$bp[a$placed != "map"] / 1e6, col = "grey55", ticksize = 0.04)
  }
  if (length(nm) > 1) {
    graphics::par(fig = c(0, 1, 0, 1), oma = c(0, 0, 0, 0), mar = c(0, 0, 0, 0), new = TRUE)
    graphics::plot.new(); graphics::legend("bottom", c(nm, "combined"), col = c(col, "grey15"), lty = c(rep(1, length(nm)), 2), lwd = 2, horiz = TRUE, bty = "n", cex = 0.9)
  }
}
