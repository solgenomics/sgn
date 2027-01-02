# Linkage groups from recombination fractions (pp_group_markers of
# R/polyploid/polyploid_lib.R), with a simulated matrix: MAPpoly is not needed.
use strict;
use warnings;
use Test::More;
use File::Temp;

plan skip_all => 'Rscript or jsonlite not available' if system(q{Rscript -e 'library(jsonlite)' > /dev/null 2>&1}) != 0;

my $r = File::Temp->new(SUFFIX => '.R');
print $r <<'R';
source("R/polyploid/polyploid_lib.R")
set.seed(1)
# three chromosomes of 12 markers, and a marker that links to nothing. The
# first two are a little closer to each other than to the third
chr <- c(rep(c("2", "1", "10"), each = 12), "10")
cm <- c(rep(seq(0, 80, length.out = 12), 3), 0)
m <- outer(1:37, 1:37, function(i, j) ifelse(chr[i] == chr[j], 0.5 * (1 - exp(-abs(cm[i] - cm[j]) / 50)), 0.47 + 0.02 * (chr[i] == "10" | chr[j] == "10")))
m[37, ] <- m[, 37] <- 0.5
m[3, 5] <- m[5, 3] <- NA
lod <- ifelse(m < 0.4, 40 * (0.5 - m), 1)
lod[37, ] <- lod[, 37] <- 0
# one chance link between two chromosomes
lod[1, 13] <- lod[13, 1] <- 3.6
dimnames(lod) <- dimnames(m) <- rep(list(c(sprintf("m%02d", 1:36), "stray")), 2)
o <- sample(37); m <- m[o, o]; lod <- lod[o, o]; chr <- chr[o]
show <- function(id, g) cat(id, paste(names(g$groups), vapply(g$groups, function(x) paste(range(sort(x)), length(x), collapse = "-"), "")), "stray", g$stray, "mixed", unlist(g$mixed), "\n", sep = "|")
show("auto", pp_group_markers(m, lod, NA, chr))
show("blank", pp_group_markers(m, lod, "", chr))
show("three", pp_group_markers(m, lod, 3, chr))
show("two", pp_group_markers(m, lod, 2, chr))
show("nochrom", pp_group_markers(m, lod))
cat("few", tryCatch(pp_group_markers(m[1:6, 1:6], lod[1:6, 1:6]), error = conditionMessage), "\n")
R
close($r);
my $out = `Rscript $r 2>&1`;
my $good = qr/\|LG1 m13 12-m24 12\|LG2 m01 12-m12 12\|LG3 m25 12-m36 12\|stray\|stray\|mixed\|$/m;
like($out, qr/^auto$good/m, 'the number of groups is found; groups hold marker names, in chromosome order') or diag($out);
like($out, qr/^blank$good/m, 'an empty field is the same as no number');
like($out, qr/^three$good/m, 'a stray marker does not take the place of a group');
like($out, qr/^two\|LG1 .*\|LG2 .*\|mixed\|1\|2\|$/m, 'joined chromosomes are reported') or diag($out);
like($out, qr/^nochrom\|LG1 .*\|LG3 /m, 'works without chromosomes');
like($out, qr/^few only 6 markers are left to group/m, 'too few markers');
done_testing();
