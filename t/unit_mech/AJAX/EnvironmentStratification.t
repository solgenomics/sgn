=head1 NAME

t/unit_mech/AJAX/EnvironmentStratification.t - Environment Stratification runs on a trait with "/" in its name and shows the year of each environment

=head1 DESCRIPTION

Stores values of the trait "gari content g/kg" on the plots of trials 139 and
141, runs /ajax/environment_stratification/generate_results on a dataset of
both trials, and checks that the trait is found and that every environment
carries the year of its trial (the dataset file has it in studyYear). The
values are deleted at the end.

=cut

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use URI::Escape qw(uri_escape);
use JSON::XS qw(decode_json);
use CXGN::Dataset;
use CXGN::Trial;
use CXGN::BreederSearch;
use CXGN::Phenotypes::StorePhenotypes;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $config = $f->config;
my @trial_ids = (139, 141);
my $temp_file = $config->{cluster_shared_tempdir} . "/test_temp_nd_experiment_id_delete";

my $trait_row = $schema->resultset('Cv::Cvterm')->find(
    { 'me.name' => 'gari content g/kg', 'cv.name' => 'cassava_trait' },
    { join => 'cv' },
);
ok($trait_row, 'the fixture has the trait "gari content g/kg"');
my $trait = 'gari content g/kg|' . $trait_row->dbxref->db->name . ':' . $trait_row->dbxref->accession;

my (@plots, %values, %year_of_trial);
my $n = 0;
foreach my $trial_id (@trial_ids) {
    my $trial = CXGN::Trial->new({ bcs_schema => $schema, trial_id => $trial_id });
    $year_of_trial{ $trial->get_name() } = $trial->get_year();
    foreach my $plot (@{ $trial->get_plots() }) {
        push @plots, $plot->[1];
        $values{ $plot->[1] } = { $trait => [ 300 + ($n++ * 37) % 101, '', 'janedoe', '', '' ] };
    }
}

my $store = CXGN::Phenotypes::StorePhenotypes->new(
    basepath => $config->{basepath},
    dbhost => $config->{dbhost},
    dbname => $config->{dbname},
    dbuser => $config->{dbuser},
    dbpass => $config->{dbpass},
    temp_file_nd_experiment_id => $temp_file,
    bcs_schema => $schema,
    metadata_schema => $f->metadata_schema,
    phenome_schema => $f->phenome_schema,
    user_id => 41,
    stock_list => \@plots,
    trait_list => [$trait],
    values_hash => \%values,
    has_timestamps => 0,
    metadata_hash => { archived_file => 'none', archived_file_type => 'environment stratification test', operator => 'janedoe', date => '2026-12-19_12:00:00' },
    composable_validation_check_name => $config->{composable_validation_check_name},
);
my (undef, $verify_error) = $store->verify();
ok(!$verify_error, 'the trait values verify') or diag($verify_error);
my ($store_error) = $store->store();
ok(!$store_error, 'the trait values are stored') or diag($store_error);

sub refresh_phenotype_views {
    CXGN::BreederSearch->new({ dbh => $schema->storage->dbh() })->refresh_matviews(
        $config->{dbhost}, $config->{dbname}, $config->{dbuser}, $config->{dbpass}, 'phenotypes', 'basic', $config->{basepath}, 0);
}
refresh_phenotype_views();

my $ds = CXGN::Dataset->new({ schema => $schema, people_schema => $f->people_schema });
$ds->trials(\@trial_ids);
$ds->store();

my $mech = Test::WWW::Mechanize->new(timeout => 600);
$mech->post_ok('http://localhost:3010/brapi/v1/token', [ username => 'janedoe', password => 'secretpw', grant_type => 'password' ], 'log in');
$mech->get_ok('http://localhost:3010/ajax/environment_stratification/generate_results?dataset_id=' . $ds->sp_dataset_id() . '&trait_id=' . uri_escape($trait), 'run environment stratification');
my $result = decode_json($mech->content());

ok(!$result->{error}, 'no error') or diag($result->{error});
unlike($result->{message} // '', qr/failed/, 'the analysis does not fail') or diag($result->{message});
is($result->{summary}->[0]->{trait}, 'gari content g/kg', 'the trait with "/" is found');
is($result->{summary}->[0]->{n_environments}, 2, 'both trials are environments');

my @environments = (@{ $result->{group_membership} || [] }, @{ $result->{ungrouped} || [] });
is(scalar(@environments), 2, 'both environments are listed');
foreach my $environment (@environments) {
    is($environment->{year}, $year_of_trial{ $environment->{trial} }, "the environment of trial $environment->{trial} shows its year");
}

foreach my $trial_id (@trial_ids) {
    my $error = CXGN::Trial->new({ bcs_schema => $schema, trial_id => $trial_id })->delete_assayed_trait(
        $config->{basepath}, $config->{dbhost}, $config->{dbname}, $config->{dbuser}, $config->{dbpass}, $temp_file, [], [ $trait_row->cvterm_id ]);
    ok(!$error, "the test values of trial $trial_id are deleted") or diag($error);
}
refresh_phenotype_views();
$ds->delete();

done_testing();
