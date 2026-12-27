# The field crop check of the satellite page (R/satellite/field_crop.R): the network run in R must
# give what the training library (PyTorch) gave, and the seasons offered must be over. No network.

use strict;
use warnings;

use Test::More;
use File::Temp qw(tempdir);
use CXGN::Satellite::Run;

my $dir = CXGN::Satellite::Run::pretrained_dir();
my $models = CXGN::Satellite::Run->pretrained_models;
my ($m) = grep { $_->{id} eq 'tobacco_south_brazil' } @$models;
ok($m, 'the tobacco model is shipped') or BAIL_OUT('no model');
ok((grep { $_ eq 'tobacco' } @{ $m->{classes} }), 'it knows tobacco');
ok(!exists $m->{tensors} && !exists $m->{training}{cells}, 'the page does not get the weights');
my @t = gmtime(time + 31 * 86400);
my $limit = sprintf('%04d-%02d', $t[5] + 1900, $t[4] + 1);
is_deeply([ grep { "$_-04" gt $limit } @{ $m->{years} } ], [], 'no season that is not over');
is_deeply([ CXGN::Satellite::Run::_pretrained_season({ season => { start_year_offset => -1, start_month => 7, months => 10 } }, 2024) ],
    [ '2023-07-01', '2024-04-30' ], 'July to April');

my $tmp = tempdir(CLEANUP => 1);
open my $fh, '>', "$tmp/t.R" or die $!;
print $fh <<'R';
suppressPackageStartupMessages({ library(jsonlite); library(terra) })
a <- commandArgs(TRUE)
source(file.path(a[1], "..", "field_crop.R"))
m <- fc_load(file.path(a[1], "tobacco_south_brazil.json"))
d <- fromJSON(a[2])
cat("DIFF", max(abs(fc_predict(m, d$x) - d$p)), "\n")
one <- fc_predict(m, d$x[3, , , drop = FALSE])
cat("ONE", max(abs(one - d$p[3, ])), "\n")
s <- fc_season(m, 2024)
obs <- data.frame(date = s[1] + c(150, 20, 80))
for (b in m$preprocessing$bands) obs[[b]] <- c(0.3, 0.1, 0.2)
x <- fc_series(m, obs, s[1], s[2])
cat("SERIES", dim(x), x[1, "red"], round(x[6, "red"], 6), x[31, "red"], "\n")
cat("COVER", fc_covered(m, -49.6, -26.9), fc_covered(m, -76.5, 42.4), "\n")
R
close $fh;
my $out = `Rscript $tmp/t.R $dir t/data/satellite/tobacco_south_brazil_parity.json 2>&1`;
my ($diff) = $out =~ /DIFF (\S+)/;
ok(defined $diff && $diff < 1e-5, 'same probabilities as the training library') or diag($out);
my ($one) = $out =~ /ONE (\S+)/;
ok(defined $one && $one < 1e-5, 'a single field too') or diag($out);
like($out, qr/SERIES 31 14 0\.1 0\.15 0\.3/, '10-day series: interpolated, the ends held') or diag($out);
like($out, qr/COVER TRUE FALSE/, 'inside and outside the training area') or diag($out);

done_testing();
