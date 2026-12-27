use strict;
use warnings;

use Test::More;
use Test::MockModule;
use Test::MockObject;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use lib 'lib';
use SGN::Controller::AJAX::SpatialModel;

my $directory = tempdir(CLEANUP => 1);
make_path("$directory/spatial_model_files");
my $phenotype = "$directory/spatial_model_files/spatial_model_download_test_phenotype.txt.clean";

sub write_file {
    my ($path, $content) = @_;
    open my $fh, '>', $path or die "Cannot write $path: $!";
    print {$fh} $content;
    close $fh or die "Cannot close $path: $!";
}

write_file($phenotype, "phenotype\n");
my %params = (
    dataTableData => [], headers => [], phenotype_file => $phenotype,
    pheno_filepath => $phenotype, include_rc_random => 1,
    genotype_as_random => 0, nseg_degree => 1,
);
my $request = Test::MockObject->new;
$request->mock(param => sub { return $params{$_[1]} });
my $context = Test::MockObject->new;
my $stash = {};
$context->mock(req => sub { return $request });
$context->mock(stash => sub { return $stash });
$context->mock(config => sub { return { cluster_shared_tempdir => $directory, basepath => '.' } });
my $job = Test::MockObject->new;
$job->mock(alive => sub { return 0 });
my $runner = Test::MockModule->new('CXGN::Tools::Run');
$runner->mock(new => sub { return $job });
my $empty_result = 0;
$job->mock(run_cluster => sub {
    for my $suffix (qw(spatially_corrected moran model_string)) {
        ok(!-e "$phenotype.$suffix", "previous $suffix removed before job starts");
    }
    write_file("$phenotype.spatially_corrected", '') if $empty_result;
    return;
});

for my $case (qw(missing empty)) {
    $empty_result = $case eq 'empty';
    write_file("$phenotype.$_", "stale value\n") for qw(spatially_corrected moran model_string);
    $stash = {};
    my $ok = eval { SGN::Controller::AJAX::SpatialModel::correct_spatial(undef, $context); 1 };
    ok($ok, "$case result does not make the controller die") or diag($@);
    like($stash->{rest}->{error} // '', qr/^Spatial correction failed:/, "$case result returns an error");
    ok(!exists $stash->{rest}->{result}, "$case result does not return stale values");
}

done_testing();
