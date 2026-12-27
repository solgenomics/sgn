use strict;
use warnings;

use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use IPC::Run3 qw(run3);

my ($rscript) = grep { -x $_ } map { File::Spec->catfile($_, 'Rscript') } File::Spec->path;
plan skip_all => 'Rscript is not installed' unless $rscript;
my $directory = tempdir('SpatialOutlierLimitXXXXXX', TMPDIR => 1, CLEANUP => 1);
my $script = File::Spec->rel2abs('R/spatial_correlation_check.R');

sub run_r {
    my ($label, @args) = @_;
    my ($out, $err) = ('', '');
    run3([$rscript, '--vanilla', @args], undef, \$out, \$err);
    my $status = $?;
    return 1 if ok($status == 0, $label);
    diag("Rscript wait status: $status\n$err");
    return;
}

my $fixtures = <<'R';
directory <- commandArgs(trailingOnly = TRUE)[1]
set.seed(6547)
trial <- function(measured, outliers, missing, name) {
    values <- rnorm(measured - outliers)
    while (any(abs(values) > 2.5)) {
        values[abs(values) > 2.5] <- rnorm(sum(abs(values) > 2.5))
    }
    values <- c(values, rep(c(-5, 5), length.out = outliers))
    stopifnot(sum(abs(values - mean(values)) > 3 * sd(values)) == outliers)
    data <- data.frame(rowNumber = seq_len(measured + missing), colNumber = 1,
                       replicate = 1, yield = c(values, rep(NA_real_, missing)))
    write.table(data, file.path(directory, name), sep = "\t", quote = FALSE, row.names = FALSE)
}
trial(2000, 15, 0, "large.tsv")
trial(200, 11, 0, "small.tsv")
trial(1000, 11, 1000, "missing.tsv")
R

BAIL_OUT('Could not generate spatial test fixtures')
    unless run_r('Generate trials with known outlier counts', '-e', $fixtures, $directory);

sub quality {
    my ($name) = @_;
    my $file = File::Spec->catfile($directory, $name);
    return '' unless run_r("$name: the script exits successfully", $script, $file, 'yield');
    open my $result, '<', "$file.spatial_correlation_summary" or do {
        fail("$name: the script writes its summary");
        diag($!);
        return '';
    };
    my $header = <$result> // '';
    my $row = <$result> // '';
    chomp($header, $row);
    my %summary;
    @summary{ map { s/^"|"$//gr } split /\t/, $header } = map { s/^"|"$//gr } split /\t/, $row;
    return $summary{quality} // '';
}

isnt(quality('large.tsv'), 'too many outliers', '2000 measured values: 15 outliers are allowed');
is(quality('small.tsv'), 'too many outliers', '200 measured values: 11 outliers are flagged');
is(quality('missing.tsv'), 'too many outliers', 'missing values do not raise the outlier limit');

done_testing();
