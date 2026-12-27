use strict;
use warnings;

use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use IPC::Run3 qw(run3);

my ($rscript) = grep { -x $_ } map { File::Spec->catfile($_, 'Rscript') } File::Spec->path;
plan skip_all => 'Rscript is not installed' unless $rscript;
my $directory = tempdir('SpatialReadQuotesXXXXXX', TMPDIR => 1, CLEANUP => 1);
my $file = File::Spec->catfile($directory, 'phenotypes.tsv');
open my $phenotypes, '>', $file or BAIL_OUT("Cannot write $file: $!");
print {$phenotypes} "rowNumber\tcolNumber\treplicate\tyield\tdescription\n";
for my $plot (1..20) {
    my $row = int(($plot - 1) / 5) + 1;
    my $col = ($plot - 1) % 5 + 1;
    my $replicate = $row <= 2 ? 1 : 2;
    my $description = $plot == 11 ? 'Rows 30" apart' : 'Rows 30 cm apart';
    print {$phenotypes} join("\t", $row, $col, $replicate, $plot, $description), "\n";
}
close $phenotypes or BAIL_OUT("Cannot close $file: $!");

my ($out, $err) = ('', '');
my $script = File::Spec->rel2abs('R/spatial_correlation_check.R');
run3([$rscript, '--vanilla', $script, $file, 'yield'], undef, \$out, \$err);
my $status = $?;
ok($status == 0, 'the spatial correlation script completes') or diag("Rscript wait status: $status\n$err");
like($err, qr/Number of data points:\s+20\b/, 'all 20 plots are read when a description contains a double quote');

done_testing();
