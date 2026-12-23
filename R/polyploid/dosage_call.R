# Tools for polyploids - allele dosage calling before genotypes are loaded
#
# Rscript dosage_call.R --engine=updog|fitpoly|clustercall --input=<file> \
#   --params=<params json> --out=<output prefix> [--markers=<tsv>]
#
#   --markers  marker, chrom, pos, ref, alt of a Breedbase genotyping protocol
#              (bin/polyploid_genotypes.pl --markers): array intensities carry
#              no positions, they are taken from a protocol with the same markers
#
#   updog       VCF with read counts (FORMAT AD = ref,alt; or RA/AO)  -> multidog()
#   fitpoly     table MarkerName, SampleName, X, Y (array intensities) -> saveMarkerModels()
#   clustercall theta table (csv, markers x samples, first column marker) of a
#               biparental family with its two parents (autotetraploid)  -> CC.bipop()
#
# Every engine ends in the same outputs:
#   <out>.dosage.csv   marker x sample matrix of ALT allele dosages (NA = no call)
#   <out>.calls.vcf    VCF 4.2 with polyploid GT (0/0/1/1) ready for the
#                      Breedbase genotype upload (GT keeps the dosage, issue #3906)
#   <out>.results.json summary, call rates, package versions
#
# Dosages are always counts of the ALT allele: updog counts the reference
# allele, so its genotypes are converted (ploidy - geno). For array data the
# B / Y allele (theta = 1) is taken as ALT.
#
# Author: Chris Simoes <ccs263@cornell.edu>

args <- commandArgs(trailingOnly = FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "polyploid_lib.R"))
suppressPackageStartupMessages(library(jsonlite))

a <- pp_args()
for (k in c("engine", "input", "params", "out")) if (is.null(a[[k]])) stop("missing --", k)
params <- fromJSON(a$params, simplifyVector = TRUE)
out <- a$out
engine <- a$engine
ploidy <- as.integer(params$ploidy %||% 4)
o <- params$options %||% list()
ncpus <- pp_ncpus(params$ncpus)
warnings_list <- character(0)
warn <- function(...) { msg <- paste(...); warnings_list <<- c(warnings_list, msg); pp_warn(msg) }
diag <- new.env()
diag$diagnostics <- list()
pkg <- c(updog = "updog", fitpoly = "fitPoly", clustercall = "ClusterCall")[[engine]]
results <- list(workflow = engine, version = PP_VERSION, started = format(Sys.time(), "%Y-%m-%d %H:%M:%S"),
                versions = pp_versions(c(pkg, if (engine == "updog") "vcfR")), ploidy = ploidy, input = params$input_name)

finish <- function(status = "ok", error = NULL, hint = NULL) {
  results$status <- status
  if (!is.null(error)) results$error <- error
  failed <- Filter(function(d) !isTRUE(d$ok), diag$diagnostics)
  if (is.null(hint) && length(failed)) hint <- failed[[length(failed)]]$hint
  if (!is.null(hint)) results$hint <- hint
  results$diagnostics <- diag$diagnostics
  results$warnings <- warnings_list
  results$finished <- format(Sys.time(), "%Y-%m-%d %H:%M:%S")
  write(toJSON(results, auto_unbox = TRUE, null = "null", na = "null", digits = NA), paste0(out, ".results.json"))
  manifest <- list(workflow = engine, input = params$input_name, ploidy = ploidy, options = o, versions = results$versions,
                   status = status, error = error, started = results$started, finished = results$finished, files = results$files)
  write(toJSON(manifest, auto_unbox = TRUE, null = "null", na = "null", pretty = TRUE), paste0(out, ".manifest.json"))
  if (status != "ok") {
    cat("ERROR:", error, "\n", file = stderr())
    if (!is.null(hint)) cat("HINT:", hint, "\n", file = stderr())
    quit(status = 1)
  }
}
fail <- function(msg, hint = NULL) finish("failed", msg, hint)
stage <- function(id, label, expr, fatal = TRUE) pp_stage(diag, id, label, expr, fatal = fatal, on_fatal = fail)

if (!requireNamespace(pkg, quietly = TRUE)) fail(paste("The R package", pkg, "is not installed on this server."))
min_prob <- as.numeric(o$min_prob %||% 0.95)

# ---------------------------------------------------------------- engines
dose <- NULL      # ALT dosages, markers x samples
info <- NULL      # data.frame(marker, chrom, pos, ref, alt)

if (engine == "updog") {
  if (!requireNamespace("vcfR", quietly = TRUE)) fail("The R package vcfR is not installed on this server.")
  vcf <- stage("read", "Reading the VCF", vcfR::read.vcfR(a$input, verbose = FALSE))
  fix <- as.data.frame(vcf@fix, stringsAsFactors = FALSE)
  ids <- ifelse(is.na(fix$ID) | fix$ID == ".", paste0(fix$CHROM, "_", fix$POS), fix$ID)
  counts <- stage("counts", "Reading the read counts (AD, or RA and AO)", {
    fmt <- strsplit(vcf@gt[1, "FORMAT"], ":")[[1]]
    if ("AD" %in% fmt) {
      ad <- vcfR::extract.gt(vcf, element = "AD")
      r <- suppressWarnings(matrix(as.numeric(sub(",.*$", "", ad)), nrow(ad), dimnames = list(ids, colnames(ad))))
      alt <- suppressWarnings(matrix(as.numeric(sub("^[^,]*,", "", ad)), nrow(ad)))
      multi <- grepl(",.*,", ad)
      if (any(multi, na.rm = TRUE)) { r[multi] <- NA; alt[multi] <- NA; warn(sum(multi, na.rm = TRUE), "multi-allelic count(s) were ignored (only biallelic SNPs).") }
    } else if (all(c("RA", "AO") %in% fmt)) {
      r <- suppressWarnings(matrix(as.numeric(vcfR::extract.gt(vcf, element = "RA")), nrow(vcf@gt), dimnames = list(ids, colnames(vcf@gt)[-1])))
      alt <- suppressWarnings(matrix(as.numeric(vcfR::extract.gt(vcf, element = "AO")), nrow(vcf@gt)))
    } else {
      stop("the VCF has no AD (or RA and AO) read counts; updog needs reference and alternative read counts per sample")
    }
    list(ref = r, size = r + alt)
  })
  model <- if (o$model %in% c("norm", "hw", "bb", "f1", "s1", "flex", "uniform")) o$model else "norm"
  p1 <- if (nzchar(o$p1 %||% "")) o$p1 else NULL
  p2 <- if (nzchar(o$p2 %||% "")) o$p2 else NULL
  if (model %in% c("f1", "s1") && is.null(p1)) fail("The F1 and S1 models need the name of the parent sample(s).", "Type the parent sample names as they appear in the VCF.")
  mout <- stage("updog", sprintf("updog multidog: %d markers x %d samples, model %s, %d core(s)", nrow(counts$ref), ncol(counts$ref), model, ncpus),
                updog::multidog(refmat = counts$ref, sizemat = counts$size, ploidy = ploidy, model = model,
                                p1_id = p1, p2_id = p2, nc = ncpus))
  g <- updog::format_multidog(mout, varname = "geno")
  pp <- updog::format_multidog(mout, varname = "maxpostprob")
  g[pp < min_prob] <- NA
  dose <- ploidy - g                      # updog counts the REF allele
  m <- match(rownames(dose), ids)
  info <- data.frame(marker = rownames(dose), chrom = fix$CHROM[m], pos = fix$POS[m], ref = fix$REF[m], alt = fix$ALT[m])
  results$marker_fit <- utils::head(mout$snpdf[, intersect(c("snp", "bias", "seq", "od", "prop_mis"), names(mout$snpdf))], 2000)
} else if (engine == "fitpoly") {
  dat <- stage("read", "Reading the intensities", {
    d <- utils::read.table(a$input, header = TRUE, sep = if (grepl("\\.csv$", a$input)) "," else "\t", stringsAsFactors = FALSE, check.names = FALSE)
    names(d)[tolower(names(d)) == "markername"] <- "MarkerName"
    names(d)[tolower(names(d)) == "samplename"] <- "SampleName"
    if (!all(c("MarkerName", "SampleName") %in% names(d))) stop("the table needs MarkerName and SampleName columns")
    if (!"ratio" %in% names(d)) {
      if (!all(c("X", "Y") %in% names(d))) stop("the table needs X and Y intensities, or a ratio column")
      d$ratio <- d$Y / (d$X + d$Y)
    }
    d[, c("MarkerName", "SampleName", "ratio")]
  })
  prefix <- paste0(out, "_fitpoly")
  stage("fitpoly", sprintf("fitPoly: %d markers, %d samples, %d core(s)", length(unique(dat$MarkerName)), length(unique(dat$SampleName)), ncpus),
        fitPoly::saveMarkerModels(ploidy = ploidy, data = dat, filePrefix = prefix, ncores = ncpus, plot = "none", rdaFiles = FALSE))
  sc <- utils::read.delim(paste0(prefix, "_scores.dat"), stringsAsFactors = FALSE)
  sc$geno[is.na(sc$maxP) | sc$maxP < min_prob] <- NA
  dose <- tapply(sc$geno, list(sc$MarkerName, sc$SampleName), function(x) x[1])
  info <- data.frame(marker = rownames(dose), chrom = NA, pos = NA, ref = NA, alt = NA)
  mm <- utils::read.delim(paste0(prefix, "_models.dat"), stringsAsFactors = FALSE)
  results$marker_fit <- utils::head(mm[, intersect(c("MarkerName", "selected", "model", "nsamp", "P", "message"), names(mm))], 2000)
} else if (engine == "clustercall") {
  if (ploidy != 4) fail("ClusterCall calls autotetraploids only (ploidy 4).")
  suppressPackageStartupMessages(library(ClusterCall))
  if (!nzchar(o$p1 %||% "") || !nzchar(o$p2 %||% "")) fail("ClusterCall needs the names of both parent samples.", "Type them as they appear in the column names of the theta file.")
  pop <- stage("read", "Reading the theta values", ClusterCall::read.pop(theta.file = a$input))
  bp <- stage("clustercall", sprintf("ClusterCall: biparental calls (parents %s x %s), %d core(s)", o$p1, o$p2, ncpus),
              ClusterCall::CC.bipop(pop, parent1 = o$p1, parent2 = o$p2, min.posterior = min(min_prob, 0.99), n.core = ncpus))
  tf <- paste0(out, "_clustercall.csv")
  ClusterCall::write.pop(bp, tf)
  g <- utils::read.csv(tf, check.names = FALSE, row.names = 1)
  dose <- as.matrix(g)                  # number of B alleles (theta = 1)
  info <- data.frame(marker = rownames(dose), chrom = NA, pos = NA, ref = NA, alt = NA)
}

# ---------------------------------------------------------------- outputs
if (!is.null(a$markers)) {
  mk <- stage("positions", "Marker positions from the genotyping protocol",
              utils::read.delim(a$markers, colClasses = "character", na.strings = c("", "NA")))
  m <- match(info$marker, mk$marker)
  results$positions <- list(protocol_markers = nrow(mk), matched = sum(!is.na(m)), not_matched = sum(is.na(m)))
  if (!any(!is.na(m))) {
    warn("None of the markers is in the genotyping protocol chosen for the positions: check that the marker names are the same.")
  } else {
    for (k in c("chrom", "pos", "ref", "alt")) info[[k]] <- ifelse(is.na(m), info[[k]], mk[[k]][m])
    if (any(is.na(m))) warn(sum(is.na(m)), "marker(s) are not in the genotyping protocol chosen for the positions.")
  }
}
storage.mode(dose) <- "integer"
bad <- pp_check_dosage(dose, ploidy)
if (length(bad)) warn(paste(bad, collapse = "; "))
utils::write.csv(data.frame(info, dose, check.names = FALSE), paste0(out, ".dosage.csv"), row.names = FALSE, na = "NA")

# VCF with polyploid GT: dosage d -> (ploidy - d) zeros and d ones
gt <- function(d) ifelse(is.na(d), paste(rep(".", ploidy), collapse = "/"),
                         vapply(d, function(x) if (is.na(x)) "" else paste(c(rep("0", ploidy - x), rep("1", x)), collapse = "/"), ""))
vcf_lines <- c("##fileformat=VCFv4.2", sprintf("##source=Breedbase Tools for polyploids (%s %s)", pkg, results$versions[[pkg]]),
               sprintf("##ploidy=%d", ploidy), '##FORMAT=<ID=GT,Number=1,Type=String,Description="Genotype">',
               '##FORMAT=<ID=DS,Number=1,Type=Float,Description="ALT allele dosage">',
               paste(c("#CHROM", "POS", "ID", "REF", "ALT", "QUAL", "FILTER", "INFO", "FORMAT", colnames(dose)), collapse = "\t"))
body <- vapply(seq_len(nrow(dose)), function(i) {
  d <- dose[i, ]
  paste(c(ifelse(is.na(info$chrom[i]), "0", info$chrom[i]), ifelse(is.na(info$pos[i]), i, info$pos[i]), info$marker[i],
          ifelse(is.na(info$ref[i]), "A", info$ref[i]), ifelse(is.na(info$alt[i]), "B", info$alt[i]), ".", "PASS", ".", "GT:DS",
          paste(gt(d), ifelse(is.na(d), ".", d), sep = ":")), collapse = "\t")
}, "")
writeLines(c(vcf_lines, body), paste0(out, ".calls.vcf"))
if (all(is.na(info$chrom))) warn("The input has no chromosome or position: the VCF uses chromosome 0 and the row number; add them before loading the genotypes if you need positions (GWAS, maps by genome order).")

# figures: dosage classes, call rates and the engine's own plots
plots <- list()
addplot <- function(x) if (!is.null(x)) plots[[length(plots) + 1]] <<- x
addplot(pp_png(out, "dosages", "Dosage classes called", "Dosage calling", pp_plot_dosages(dose, ploidy), height = 600))
addplot(pp_png(out, "callrate", "Call rate of markers and samples", "Dosage calling", {
  op <- graphics::par(mfrow = c(1, 2)); on.exit(graphics::par(op))
  graphics::hist(1 - rowMeans(is.na(dose)), breaks = 20, main = "Markers", xlab = "call rate", col = "#9cc9a8", border = "white")
  graphics::hist(1 - colMeans(is.na(dose)), breaks = 20, main = "Samples", xlab = "call rate", col = "#9cc9a8", border = "white")
}, height = 600))
if (engine == "updog") {
  for (i in seq_len(min(6, nrow(mout$snpdf)))) {
    addplot(pp_png(out, paste0("updog_", i), sprintf("%s: read counts and called dosages (updog)", mout$snpdf$snp[i]), "Dosage calling",
                   plot(mout, indices = i)[[1]], width = 900, height = 700))
  }
}
results$plots <- plots

sm <- pp_geno_summary(dose, ploidy)
results$summary <- list(n_markers = nrow(dose), n_samples = ncol(dose), call_rate = 1 - sm$missing_rate,
                        markers_called_90 = sum(sm$marker_missing <= 0.1), samples = colnames(dose)[seq_len(min(ncol(dose), 50))],
                        dosage_counts = as.list(table(factor(dose, levels = 0:ploidy))))
results$files <- list(dosage = basename(paste0(out, ".dosage.csv")), vcf = basename(paste0(out, ".calls.vcf")))
finish("ok")
