use strict;
use warnings;

use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use IPC::Run3 qw(run3);

my ($rscript) = grep { -x $_ } map { File::Spec->catfile($_, 'Rscript') } File::Spec->path;
plan skip_all => 'Rscript is not installed' unless $rscript;
my $directory = tempdir('SpatialMoranPValueXXXXXX', TMPDIR => 1, CLEANUP => 1);
my $script = File::Spec->rel2abs('R/Spatial_Correction.R');
my ($out, $err) = ('', '');

my $fixture = <<'R';
set.seed(20261201)
directory <- commandArgs(trailingOnly = TRUE)[1]
d <- expand.grid(rowNumber = 1:10, colNumber = 1:20)
d$observationUnitName <- paste0('plot_', seq_len(nrow(d)))
d$germplasmName <- paste0("G", sample(rep(1:10, 20)))
d$replicate <- (d$colNumber - 1) %/% 5 + 1
d$blockNumber <- d$replicate
d$plotNumber <- seq_len(nrow(d))
d$Yield <- 10 + sin(d$rowNumber / 3) + cos(d$colNumber / 4) + rnorm(nrow(d))
# Keep every third plot: each accession keeps values, but most measured plots
# have only missing neighbours, so the Moran test after the correction fails.
d$Yield[seq_len(nrow(d)) %% 3 != 0] <- NA
write.table(d, file.path(directory, 'field.txt'), sep = '\t', quote = FALSE, row.names = FALSE)
write.table(data.frame(trait = 'Yield', quality = 'good data', Moran_pvalue = 0,
                       spatial_correction_needed = 'YES'),
            file.path(directory, 'summary.txt'), sep = '\t', row.names = FALSE)
R

run3([$rscript, '--vanilla', '-e', $fixture, $directory], undef, \$out, \$err);
ok($? == 0, 'the 200-plot field is generated') or BAIL_OUT($err);
run3([$rscript, '--vanilla', $script, "$directory/field.txt", "$directory/summary.txt", 0, 0, 0.4, 'x'],
    undef, \$out, \$err);
ok($? == 0, 'the spatial correction completes with 134 of 200 values missing') or BAIL_OUT($err);
open my $moran, '<', "$directory/field.txt.moran" or BAIL_OUT("Cannot read Moran output: $!");
my @lines = <$moran>;
close $moran;
is(scalar @lines, 1, 'one Moran output line is written');
chomp $lines[0] if @lines;
my @fields = split /\t/, ($lines[0] // ''), -1;
is(scalar @fields, 2, 'the Moran line has two fields');
is($fields[0], 'Yield', 'the first field is the trait');
is($fields[1], 'NaN', 'the second field is NaN when Moran fails');

done_testing();
