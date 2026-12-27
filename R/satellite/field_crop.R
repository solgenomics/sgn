# Field crop check (Breedbase /breeders/satellite, step 5): which crop a
# delimited field had, by a network trained beforehand
# (R/satellite/pretrained/<id>.json + .weights.bin, written by the training
# project's export_breedbase.py). Sourced by satellite_models.R, whose helpers
# it uses to read images (src_path, rings_vect, utm_crs, say, note).
#
# The network was trained on the median reflectance of whole fields, so it
# classifies fields, not pixels, and the images must be prepared as in the
# training: 20 m pixels, scene classes 4/5/6 only, the field's edge trimmed,
# dates with half of the field clear, then a 10-day series over the season.

fc_load <- function(file) {
    m <- fromJSON(file, simplifyVector = TRUE, simplifyDataFrame = FALSE)
    size <- vapply(m$tensors, function(t) prod(t$dim), 0)
    v <- readBin(file.path(dirname(file), m$weights), "numeric", sum(size) + 1, size = 4, endian = "little")
    if (length(v) != sum(size)) stop("the weights file of the model ", m$id, " does not match its description")
    at <- cumsum(c(0, size))
    m$w <- lapply(seq_along(size), function(i) {
        x <- v[at[i] + seq_len(size[i])]; d <- m$tensors[[i]]$dim
        if (length(d) == 1) x else aperm(array(x, rev(d)))     # stored in C order
    })
    names(m$w) <- vapply(m$tensors, function(t) t$name, "")
    m
}

fc_season <- function(m, year) {
    s <- m$season
    start <- as.Date(sprintf("%d-%02d-01", as.integer(year) + s$start_year_offset, s$start_month))
    c(start, seq(start, by = "month", length.out = s$months + 1)[s$months + 1] - 1)
}

# x: array [fields, dates of the grid, channels] -> matrix [fields, classes] of probabilities
fc_predict <- function(m, x) {
    n <- dim(x)[1]; nt <- dim(x)[2]
    stopifnot(nt == m$seq_shape[1], dim(x)[3] == m$seq_shape[2])
    add <- function(h, b) sweep(h, 2, b, "+")
    bn <- function(h, k) {
        g <- function(p) m$w[[paste0(k, ".", p)]]
        add(sweep(add(h, -g("running_mean")), 2, g("weight") / sqrt(g("running_var") + 1e-5), "*"), g("bias"))
    }
    # rows: field fastest, then date
    h <- sweep(add(matrix(x, n * nt), -m$mean), 2, m$sd, "/")
    for (l in c(0, 4, 8)) {
        w <- m$w[[sprintf("conv.%d.weight", l)]]
        a <- array(h, c(n, nt, ncol(h))); o <- matrix(0, n * nt, dim(w)[1]); half <- dim(w)[3] %/% 2
        for (k in seq_len(dim(w)[3])) {
            t <- seq_len(nt) + k - 1 - half; ok <- t >= 1 & t <= nt
            sh <- array(0, dim(a)); sh[, ok, ] <- a[, t[ok], ]
            o <- o + matrix(sh, n * nt) %*% t(matrix(w[, , k], dim(w)[1]))
        }
        h <- pmax(bn(add(o, m$w[[sprintf("conv.%d.bias", l)]]), sprintf("conv.%d", l + 1)), 0)
    }
    h <- matrix(h, n)    # each channel's dates together, as the flatten of the training
    h <- pmax(bn(add(h %*% t(m$w[["head.1.weight"]]), m$w[["head.1.bias"]]), "head.2"), 0)
    z <- add(h %*% t(m$w[["head.5.weight"]]), m$w[["head.5.bias"]])
    p <- exp(z - apply(z, 1, max))
    p <- p / rowSums(p)
    colnames(p) <- m$classes
    p
}

# observations of one field (date + bands) -> matrix [dates of the grid, channels]
fc_series <- function(m, d, start, end) {
    for (k in names(m$preprocessing$indices)) {
        b <- m$preprocessing$indices[[k]]
        d[[k]] <- (d[[b[1]]] - d[[b[2]]]) / (d[[b[1]]] + d[[b[2]]] + 1e-6)
    }
    grid <- as.numeric(seq(0, as.numeric(end - start), by = m$season$step_days))
    ch <- c(m$preprocessing$bands, names(m$preprocessing$indices))
    d <- d[order(d$date), ]
    t <- as.numeric(d$date - start)
    vapply(ch, function(k) if (length(t) == 1) rep(d[[k]], length(grid)) else approx(t, d[[k]], grid, rule = 2)$y, numeric(length(grid)))
}

# a band in the 20 m grid. 10 m bands are read from the file's own half-size copy
fc_read <- function(href, tmpl, scl = FALSE) {
    p <- src_path(href)
    r <- rast(p)
    if (!scl && res(r)[1] < 0.75 * res(tmpl)[1]) {
        r <- tryCatch(suppressWarnings(rast(p, opts = "OVERVIEW_LEVEL=0")), error = function(e) r)
    }
    e <- project(ext(tmpl), crs(tmpl), crs(r))
    e <- intersect(ext(xmin(e) - 60, xmax(e) + 60, ymin(e) - 60, ymax(e) + 60), ext(r))
    if (is.null(e)) return(NULL)
    r <- crop(r, e, snap = "out")
    if (res(r)[1] < 0.75 * res(tmpl)[1]) r <- aggregate(r, round(res(tmpl)[1] / res(r)[1]), fun = "mean", na.rm = TRUE)
    values(if (same.crs(r, tmpl)) resample(r, tmpl, method = "near") else project(r, tmpl, method = "near"), mat = FALSE)
}

# cells of each field: its edge trimmed; a field too small for that keeps every pixel it touches
fc_cells <- function(m, rings, tmpl) {
    idr <- tmpl; values(idr) <- seq_len(ncell(tmpl))
    lapply(rings, function(r) {
        v <- rings_vect(list(r), crs(tmpl))
        b <- buffer(v, -m$preprocessing$inner_buffer_m)
        cl <- if (nrow(b) && isTRUE(expanse(b, transform = FALSE) > 0)) extract(idr, b)[, 2] else NULL
        cl <- cl[!is.na(cl)]
        trimmed <- length(cl) > 0
        if (!trimmed) { cl <- extract(idr, v, touches = TRUE)[, 2]; cl <- cl[!is.na(cl)] }
        list(cells = cl, trimmed = trimmed)
    })
}

# rings (lon / lat) and scenes -> one data frame of observations per field (date, clear, bands)
fc_observations <- function(m, rings, scenes, cores = 4, label = "fields") {
    pp <- m$preprocessing
    pts <- do.call(rbind, lapply(rings, ring_matrix))
    crs <- utm_crs(mean(range(pts[, 1])), mean(range(pts[, 2])))
    e <- ext(project(vect(pts, crs = "EPSG:4326"), crs))
    k <- pp$res_m
    tmpl <- rast(ext(floor(xmin(e) / k - 1) * k, ceiling(xmax(e) / k + 1) * k, floor(ymin(e) / k - 1) * k, ceiling(ymax(e) / k + 1) * k), res = k, crs = crs)
    cells <- fc_cells(m, rings, tmpl)
    one <- function(sc) tryCatch({
        scl <- fc_read(sc$scl, tmpl, scl = TRUE)
        if (is.null(scl)) return(NULL)
        clear <- scl %in% pp$scl_clear
        use <- which(vapply(cells, function(x) length(x$cells) > 0 && mean(clear[x$cells]) >= pp$min_clear, TRUE))
        if (!length(use)) return(NULL)
        lack <- setdiff(pp$bands, names(sc))
        if (length(lack)) stop("the image has no ", paste(lack, collapse = ", "), " band")
        b <- vapply(pp$bands, function(n) as.numeric(fc_read(sc[[n]], tmpl)), numeric(ncell(tmpl)))
        off <- as.numeric(sc$red_offset %||% 0)
        do.call(rbind, lapply(use, function(i) {
            cl <- cells[[i]]$cells
            ok <- cl[clear[cl] & !is.na(b[cl, "red"]) & b[cl, "red"] > 0]
            if (length(ok) / length(cl) < pp$min_clear) return(NULL)
            v <- pmin(pmax(b[ok, , drop = FALSE] * 0.0001 + off, 0), 1.5)
            med <- apply(v, 2, median, na.rm = TRUE)
            if (anyNA(med)) return(NULL)
            data.frame(field = i, date = as.Date(sc$date), clear = length(ok) / length(cl), t(med))
        }))
    }, error = function(e) structure(list(conditionMessage(e)), class = "fc_error"))
    say("%s: reading %d dates of the season for %d field(s)", label, length(scenes), length(rings))
    out <- list(); errs <- character(0); done <- 0
    for (b in split(seq_along(scenes), ceiling(seq_along(scenes) / (cores * 2)))) {
        for (r in mclapply(scenes[b], one, mc.cores = cores, mc.preschedule = FALSE)) {
            if (inherits(r, c("fc_error", "try-error"))) errs <- c(errs, as.character(r[[1]]))
            else if (!is.null(r)) out[[length(out) + 1]] <- r
        }
        done <- done + length(b)
        say("%s: %d/%d dates of the season read", label, done, length(scenes))
    }
    if (length(errs)) note("%s: %d date(s) of the season could not be read (%s)", label, length(errs), paste(unique(head(errs, 3)), collapse = "; "))
    all <- if (length(out)) do.call(rbind, out) else NULL
    list(fields = lapply(seq_along(rings), function(i) if (is.null(all)) NULL else all[all$field == i, , drop = FALSE]),
         pixels = vapply(cells, function(x) length(x$cells), 0L), trimmed = vapply(cells, function(x) x$trimmed, TRUE), failed = length(errs))
}

# is a point in (or next to) a cell that had training fields?
fc_covered <- function(m, lon, lat) {
    d <- m$training$cell_deg; cl <- m$training$cells
    if (is.list(cl)) cl <- do.call(rbind, cl)
    any(abs(cl[, 1] + d / 2 - lon) <= d & abs(cl[, 2] + d / 2 - lat) <= d)
}

# the fields (list of { id, name, ring }) of one site -> list of results
fc_classify <- function(m, year, fields, scenes, cores = 4, label = "fields") {
    se <- fc_season(m, year)
    scenes <- Filter(function(s) as.Date(s$date) >= se[1] && as.Date(s$date) <= se[2] && as.numeric(s$tile_cloud %||% 0) < m$preprocessing$max_tile_cloud, scenes)
    obs <- fc_observations(m, lapply(fields, function(f) f$ring), scenes, cores, label)
    lapply(seq_along(fields), function(i) {
        f <- fields[[i]]; d <- obs$fields[[i]]; rm <- ring_matrix(f$ring)
        out <- list(id = f$id, name = f$name, ha = area_ha_ring(rm), pixels = obs$pixels[i], trimmed = obs$trimmed[i],
                    dates = if (is.null(d)) 0L else nrow(d), covered = fc_covered(m, mean(range(rm[, 1])), mean(range(rm[, 2]))))
        if (out$dates < m$preprocessing$min_dates) return(c(out, list(status = "insufficient_data")))
        t <- sort(as.numeric(d$date))
        out$longest_gap <- max(diff(c(as.numeric(se[1]), t, as.numeric(se[2]))))
        x <- fc_series(m, d, se[1], se[2])
        p <- fc_predict(m, array(x, c(1, dim(x))))[1, ]
        best <- which.max(p)
        c(out, list(status = "ok", class = names(p)[best], confidence = unname(p[best]), probabilities = as.list(round(p, 4))))
    })
}
