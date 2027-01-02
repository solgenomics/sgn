# The tables made from a QTLpoly model (R/polyploid/polyploid_lib.R): one trait
# keeps its name, the scan is read from 'pval', and the effects of the homologs
# go to the right parent. The model here is made by hand: QTLpoly is not needed.
use strict;
use warnings;
use Test::More;
use File::Temp;

plan skip_all => 'Rscript or jsonlite not available' if system(q{Rscript -e 'library(jsonlite)' > /dev/null 2>&1}) != 0;

my $r = File::Temp->new(SUFFIX => '.R');
print $r <<'R';
source("R/polyploid/polyploid_lib.R")
d <- pp_name_traits(list(pheno = matrix(1:3, 3, 1, dimnames = list(c("a", "b", "c"), NULL)), lgs = list(c(0, 1, 2), c(0, 1))), "Trait A")
q <- data.frame(LG = 2, Pos = 1, Nmrk = 5, Mrk = "m", Score = 9, Pval = "1.00e-06")
m <- list(list(stat = c(1, 0, 2, 3, 9), pval = c(0.1, 0, 0.01, 0.001, 1e-6), qtls = q,
               lower = data.frame(Pos_lower = 0), upper = data.frame(Pos_upper = 1)))
names(m) <- colnames(d$pheno)
t <- pp_qtlpoly_tables(list(data = d, model = list(results = m)))
cat("name", colnames(d$pheno), "\n")
cat("qtl", t$qtls$trait, t$qtls$LG, t$qtls$lower_cM, t$qtls$upper_cM, "\n")
cat("scan", nrow(t$profile), max(t$profile$LOP), "\n")
e <- pp_allele_effects(list(results = list(A = list(effects = list(list(c(a = 1, d = 2, e = -1, h = -2)))))), 4)
cat("parents", e$parent, "\n")
R
close($r);
my $out = `Rscript $r 2>&1`;
like($out, qr/^name Trait A\s*$/m, 'a single trait keeps its name');
like($out, qr/^qtl Trait A 2 0 1\s*$/m, 'the QTL and its support interval');
like($out, qr/^scan 4 6\s*$/m, 'the scan, without the position that was not tested');
like($out, qr/^parents P1 P1 P2 P2\s*$/m, 'homologs a-d are of P1, e-h of P2') or diag($out);
done_testing();
