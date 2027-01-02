# Combining maps by chromosome position (R/polyploid/combine_lib.R), with
# simulated maps whose true curve is known.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempfile);

my ($F, $file) = tempfile(SUFFIX => '.R', UNLINK => 1);
print $F <<'R';
source("R/polyploid/polyploid_lib.R"); source("R/polyploid/combine_lib.R"); set.seed(7)
say <- function(id, ok) cat(id, isTRUE(ok), "\n")
f <- function(bp) 100 * (bp / 5e7)^2                              # true curve: 0-100 cM on 50 Mb
mk <- function(p, n, chrom, group, rng = c(1e6, 5e7)) { bp <- sort(round(runif(n, rng[1], rng[2]))); data.frame(group = group, marker = paste0(p, chrom, "_x", seq_len(n)), cM = f(bp), chrom = chrom, bp = bp) }
A <- rbind(mk("a", 80, "chr01", "1"), mk("a", 80, "chr02", "2")); A$cM[A$group == "2"] <- 100 - A$cM[A$group == "2"]   # LG 2 upside down
A$cM[10] <- 95                                                    # one marker out of order
B <- rbind(mk("b", 60, "1", "LG_x", c(1e6, 3e7)), mk("b", 60, "2", "LG_y"))
G <- data.frame(marker = paste0("v", 1:200), chrom = rep(c("Chr1", "Chr2"), each = 100), bp = round(runif(200, 1e6, 5e7)))
G <- rbind(G, data.frame(marker = c("A" , "aCHR01_x20", "far", "nochrom"), chrom = c("Chr1", "Chr1", "Chr9", NA), bp = c(A$bp[5], A$bp[20], 1e6, NA)))
r <- pp_combine_maps(list(A = A, B = B), G)
m <- r$map; v <- m[grepl("^v", m$marker) & m$placed == "between", ]
off <- min(c(A$bp[A$group == "1"], B$bp[B$group == "LG_x"], G$bp[G$chrom == "Chr1" & !is.na(G$chrom)]))
one <- v[v$group == "1", ]
say("true_cM", max(abs(one$cM - (f(one$bp) - f(off)))) < 2)
say("flipped_group", cor(v$bp[v$group == "2"], v$cM[v$group == "2"], method = "spearman") > 0.999)
say("order", all(tapply(seq_len(nrow(m)), m$group, function(i) !is.unsorted(m$bp[i]))))
say("groups", identical(sort(unique(m$group)), c("1", "2")))
say("conflict", identical(r$conflicts$marker, "achr01_x10"))
say("once", !anyDuplicated(tolower(m$marker)) && sum(m$bp == A$bp[5] & m$group == "1") == 1 && "A" %in% m$marker)
say("not_placed", r$not_placed == 1)
# positions of the map on another assembly: only the markers with shared names count
A2 <- A; A2$bp <- A2$bp + 3e6; G2 <- data.frame(marker = A$marker[seq(1, 160, 2)], chrom = A$chrom[seq(1, 160, 2)], bp = A$bp[seq(1, 160, 2)])
r2 <- pp_combine_maps(list(A = A2), G2)
say("other_assembly", r2$maps$other_assembly && r2$maps$with_position == 80 && all(is.na(r2$map$bp[!r2$map$marker %in% G2$marker])))
# a map without positions, placed through its names; the rest follows by cM
A3 <- A; A3$bp <- NA; A3$chrom <- NA
r3 <- pp_combine_maps(list(A = A3), G2); x <- merge(r3$map, A[A$group == "1" & A$marker != "achr01_x10", ], by = "marker")
say("by_name", nrow(r3$map) >= 158 && cor(x$cM.x, x$cM.y) > 0.999)
# an unrelated genome order is refused, not averaged
Z <- A; Z$bp <- sample(Z$bp); say("no_agreement", is.null(pp_combine_maps(list(Z = Z), G)$map))
say("lis", identical(pp_longest_increasing(c(1, 5, 2, 3, 3, 9, 4)), c(1L, 3L, 4L, 5L, 7L)))
R
close($F);
my %got = map { /^(\w+) (TRUE|FALSE)/ ? ($1 => $2) : () } split /\n/, my $out = `Rscript $file 2>&1`;
is($got{$_}, 'TRUE', $_) for qw(true_cM flipped_group order groups conflict once not_placed other_assembly by_name no_agreement lis);
diag($out) if grep { ($_ // '') ne 'TRUE' } @got{qw(true_cM flipped_group order groups conflict once not_placed other_assembly by_name no_agreement lis)};
done_testing();
