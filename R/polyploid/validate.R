# Tools for polyploids - import and format validation (issue #6724)
#
# Rscript validate.R [--out=report.md]
#
# Checks that the information a Breedbase run hands to each engine is complete
# and in the format the engine expects, with the published example data, in
# about a minute. No map, QTL or GWAS model is fitted (those are the engines'
# own, published code); what is checked is everything Breedbase does before:
#
#   genotype file  ALT dosages 0..ploidy as written by bin/polyploid_genotypes.pl,
#                  missing calls kept as NA (never 0), read back unchanged
#   MAPpoly        Atlantic x B1829-5 (B2721, MAPpoly tetra.solcap): the dataset built
#                  from the Breedbase file has the same parental and progeny dosages,
#                  individuals, chromosomes and positions as the published one
#   QTLpoly        accession-level phenotypes from plot rows (accession, trial, trait)
#                  are accepted by qtlpoly::read_data with the B2721 genotype
#                  probabilities, individuals matched by name
#   polyqtlR       the MAPpoly maps convert to polyqtlR's phased map list and the
#                  offspring dosages have the layout estimate_IBD() expects
#   GWASpoly       potato example (new_potato_geno.csv / new_potato_pheno.csv): the
#                  object read from the Breedbase files equals read.GWASpoly() on the
#                  package files (genotypes, map, phenotypes, fixed effect)
#   AGHmatrix      dosage matrix with missing calls gives a VanRaden G of the right size
#
# Exit status 0 when every check passes.
#
# Author: Chris Simoes <ccs263@cornell.edu>

args <- commandArgs(trailingOnly = FALSE)
here <- dirname(normalizePath(sub("^--file=", "", args[grep("^--file=", args)])))
source(file.path(here, "polyploid_lib.R"))
a <- pp_args()
report <- c("# Tools for polyploids - import and format validation", "", paste("Date:", format(Sys.time(), "%Y-%m-%d %H:%M")), "")
ok_all <- TRUE
check <- function(name, ok, detail = "") {
  ok <- isTRUE(ok)
  ok_all <<- ok_all && ok
  report <<- c(report, sprintf("- [%s] %s %s", if (ok) "x" else " ", name, detail))
  cat(if (ok) "PASS" else "FAIL", name, detail, "\n")
}
section <- function(title, pkgs) {
  v <- vapply(pkgs, function(p) if (requireNamespace(p, quietly = TRUE)) paste(p, utils::packageVersion(p)) else paste(p, "MISSING"), "")
  report <<- c(report, "", paste("##", title), "", paste(v, collapse = ", "), "")
  cat("==", title, "\n")
}
tmp <- tempfile("ppval")
dir.create(tmp)

# writes a dosage matrix in the format of bin/polyploid_genotypes.pl and reads it back
roundtrip <- function(info, dose) {
  f <- file.path(tmp, "geno.txt")
  d <- data.frame(info[, c("marker", "chrom", "pos")], ref = "A", alt = "B", dose, check.names = FALSE)
  utils::write.table(d, f, sep = "\t", quote = FALSE, row.names = FALSE, na = "NA")
  pp_read_geno(f)
}

# ---------------------------------------------------------------- MAPpoly
section("Atlantic x B1829-5 (B2721) -> MAPpoly", "mappoly")
suppressPackageStartupMessages(library(mappoly))
ref <- mappoly::tetra.solcap
d <- as.matrix(ref$geno.dose)
d[d > ref$ploidy] <- NA                      # MAPpoly codes missing as ploidy + 1
info <- data.frame(marker = ref$mrk.names, chrom = ref$chrom, pos = ref$genome.pos, stringsAsFactors = FALSE)
geno <- roundtrip(info, cbind(P1 = ref$dosage.p1, P2 = ref$dosage.p2, d))
check("genotype file: missing calls stay NA", sum(is.na(geno$dose[, -(1:2)])) == sum(is.na(d)), sprintf("(%d of %d calls)", sum(is.na(d)), length(d)))
check("genotype file: dosages unchanged and integer", is.integer(geno$dose) && all(geno$dose[, -(1:2)] == d, na.rm = TRUE))
check("genotype file: dosages within 0..4", !length(pp_check_dosage(geno$dose, 4)))
check("genotype file: chromosome and position kept", identical(as.character(geno$info$chrom), as.character(unname(ref$chrom))) &&
        isTRUE(all.equal(geno$info$pos, unname(as.numeric(ref$genome.pos)))))

md <- pp_mappoly_data(geno, "P1", "P2", ref$ind.names, 4, tmpdir = tmp)
bb <- md$data
common <- intersect(bb$mrk.names, ref$mrk.names)
check("MAPpoly dataset: same individuals", setequal(bb$ind.names, ref$ind.names), sprintf("(%d)", bb$n.ind))
check("MAPpoly dataset: same parental dosages", all(bb$dosage.p1[common] == ref$dosage.p1[common]) && all(bb$dosage.p2[common] == ref$dosage.p2[common]),
      sprintf("(%d informative markers of %d)", length(common), ref$n.mrk))
g1 <- as.matrix(bb$geno.dose)[common, ]
g2 <- as.matrix(ref$geno.dose)[common, colnames(g1)]
check("MAPpoly dataset: same progeny dosages (missing coded ploidy+1 by MAPpoly)", all(g1 == g2))
check("MAPpoly dataset: same chromosomes and positions",
      all(as.character(bb$chrom[match(common, bb$mrk.names)]) == as.character(ref$chrom[common]), na.rm = TRUE) &&
        all(as.numeric(bb$genome.pos[match(common, bb$mrk.names)]) == as.numeric(ref$genome.pos[common]), na.rm = TRUE))

# ---------------------------------------------------------------- QTLpoly
section("B2721 phenotypes -> QTLpoly / polyqtlR", c("qtlpoly", "polyqtlR"))
suppressPackageStartupMessages(library(qtlpoly))
maps <- qtlpoly::maps4x[1]
ind <- maps[[1]]$info$ind.names %||% get(maps[[1]]$info$data.name)$ind.names
ph4 <- qtlpoly::pheno4x
# the same values as Breedbase plot rows: two plots per accession in two trials
plots <- do.call(rbind, lapply(1:2, function(r) data.frame(accession = rownames(ph4), trial = paste0("trial", r), ph4, check.names = FALSE)))
av <- pp_accession_values(plots, colnames(ph4), "mean")
check("phenotypes: one value per accession from plot rows", nrow(av$values) == nrow(ph4) &&
        isTRUE(all.equal(unname(as.matrix(av$values[match(rownames(ph4), av$values$accession), colnames(ph4)])), unname(as.matrix(ph4)))))
avb <- pp_accession_values(plots, colnames(ph4), "blue")
check("phenotypes: BLUEs on the trait scale", isTRUE(all.equal(avb$values[[2]], av$values[[2]], tolerance = 1e-8)))
gp <- calc_genoprob_error(maps[[1]], step = 1, error = 0.05, verbose = FALSE)
pheno <- data.frame(av$values[match(gp$ind.names %||% dimnames(gp$probs)[[3]], av$values$accession), colnames(ph4)], check.names = FALSE)
rownames(pheno) <- gp$ind.names %||% dimnames(gp$probs)[[3]]
qd <- tryCatch(qtlpoly::read_data(ploidy = 4, geno.prob = list(gp), pheno = pheno, step = 1, verbose = FALSE), error = function(e) e)
check("QTLpoly read_data accepts the genotype probabilities and phenotypes", !inherits(qd, "error"),
      if (inherits(qd, "error")) conditionMessage(qd) else sprintf("(%d individuals, %d traits)", qd$nind, length(qd$pheno.names %||% colnames(pheno))))
if (requireNamespace("polyqtlR", quietly = TRUE)) {
  ph <- tryCatch(polyqtlR::convert_mappoly_to_phased.maplist(maps), error = function(e) e)
  check("polyqtlR: MAPpoly map converts to a phased map list", !inherits(ph, "error") && length(ph) == 1,
        if (inherits(ph, "error")) conditionMessage(ph) else sprintf("(%d markers)", nrow(ph[[1]])))
  # IBD probabilities from polyqtlR's hidden Markov model (never the heuristic), parents as P1 and P2
  bd <- get(maps[[1]]$info$data.name)
  off <- as.matrix(bd$geno.dose); off[off > 4] <- NA
  off <- cbind(P1 = bd$dosage.p1[rownames(off)], P2 = bd$dosage.p2[rownames(off)], off)
  ibd <- tryCatch(polyqtlR::estimate_IBD(genotypes = off, phased_maplist = ph, ploidy = 4, method = "hmm", error = 0.05), error = function(e) e)
  check("polyqtlR: IBD probabilities from its hidden Markov model", !inherits(ibd, "error") && identical(ibd[[1]]$method, "hmm"),
        if (inherits(ibd, "error")) conditionMessage(ibd) else sprintf("(%d positions, %d progeny)", dim(ibd[[1]]$IBDarray)[1], dim(ibd[[1]]$IBDarray)[3]))
  check("polyqtlR is refused above hexaploid", inherits(tryCatch(pp_polyqtlr(maps, off, data.frame(geno = character()), 8), error = function(e) e), "error"))
}

# ---------------------------------------------------------------- GWASpoly
section("GWASpoly potato example -> GWASpoly", "GWASpoly")
suppressPackageStartupMessages(library(GWASpoly))
ex <- system.file("extdata", package = "GWASpoly")
g <- utils::read.csv(file.path(ex, "new_potato_geno.csv"), check.names = FALSE)
p <- utils::read.csv(file.path(ex, "new_potato_pheno.csv"), check.names = FALSE)
geno <- roundtrip(data.frame(marker = g$marker, chrom = g$chrom, pos = g$bp, stringsAsFactors = FALSE), as.matrix(g[, -(1:3)]))
names(p)[1] <- "accession"
p$trial <- p$env
bbg <- pp_gwaspoly_read(geno, p, "vine.maturity", 4, fixed = "env", tmpdir = tmp)
invisible(utils::capture.output(st <- read.GWASpoly(ploidy = 4, pheno.file = file.path(ex, "new_potato_pheno.csv"),
                                                   geno.file = file.path(ex, "new_potato_geno.csv"), format = "numeric", n.traits = 1, delim = ",")))
check("GWASpoly: same accessions", identical(sort(rownames(bbg@geno)), sort(rownames(st@geno))), sprintf("(%d)", nrow(bbg@geno)))
check("GWASpoly: same markers and map", identical(bbg@map$Marker, st@map$Marker) && identical(as.character(bbg@map$Chrom), as.character(st@map$Chrom)) &&
        all(bbg@map$Position == st@map$Position), sprintf("(%d)", nrow(bbg@map)))
check("GWASpoly: same dosages", all(bbg@geno == st@geno[rownames(bbg@geno), colnames(bbg@geno)], na.rm = TRUE) &&
        identical(is.na(bbg@geno), is.na(st@geno[rownames(bbg@geno), colnames(bbg@geno)])))
check("GWASpoly: same phenotypes and fixed effect", isTRUE(all.equal(bbg@pheno$vine.maturity, st@pheno$vine.maturity)) &&
        identical(as.character(bbg@fixed$env), as.character(st@fixed$env)), sprintf("(%d records)", nrow(bbg@pheno)))

# ---------------------------------------------------------------- AGHmatrix
section("Dosages -> AGHmatrix", "AGHmatrix")
sub <- t(geno$dose[1:500, 1:60])
sub[sample(length(sub), 200)] <- NA
G <- tryCatch(suppressMessages(utils::capture.output(gm <- pp_agh_G(sub, 4))), error = function(e) e)
check("AGHmatrix VanRaden G from dosages with missing calls", !inherits(G, "error") && all(dim(gm) == c(60, 60)) && isSymmetric(unname(gm)),
      if (inherits(G, "error")) conditionMessage(G) else "(60 x 60)")

unlink(tmp, recursive = TRUE)
report <- c(report, "", if (ok_all) "All checks passed." else "Some checks FAILED.")
if (!is.null(a$out)) writeLines(report, a$out)
cat(report, sep = "\n")
quit(status = if (ok_all) 0 else 1)
