use strict;
use warnings;

# Tests that the web actions that change phenotype data clear the cached
# analysis data of the affected trial: phenotype file uploads, single plot and
# single observation edits, BrAPI v1 and v2 observations, derived and generated
# traits, and deleting an uploaded phenotype file.
#
# Before each action, sentinel files are written to the trial's solgs and anova
# cache dirs under the test server's analysis data root. The action must
# remove them, and keep those of a trial it did not change.

use lib 't/lib';
use Test::More;
use Test::WWW::Mechanize;
use LWP::UserAgent;
use HTTP::Request;
use JSON::XS;
use File::Path qw(make_path);
use File::Spec::Functions qw(catdir catfile);
use File::Slurp qw(write_file);
use File::Temp qw(tempdir);
use SGN::Test::Fixture;
use SGN::Model::Cvterm;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $base_url = 'http://localhost:3010';

# The analysis data root of the test server, as in
# SGN::Controller::solGS::Files::get_cluster_shared_dir.
my $host = $f->config->{main_production_site_url};
$host =~ s/(https?)|(:\d+)|\/|://g;
$host =~ s/(www\.)//;
my $protocol = $f->config->{default_genotyping_protocol};
$protocol = 'analysis-data' if !$protocol || $protocol =~ /undefined/;
$protocol =~ s/\s+//g;
my $analysis_data_root = catdir($f->config->{cluster_shared_tempdir}, $host, $protocol);

my $trial_id = $schema->resultset('Project::Project')->find({ name => 'test_trial' })->project_id;
my $other_trial_id = $schema->resultset('Project::Project')->find({ name => 'Kasese solgs trial' })->project_id;

# Traits without values in the fixture and not used by other tests.
my $trait = 'plant height measurement in cm|CO_334:0000018';
my $derived_trait = 'storage root size|CO_334:0000019';
my $trait_id = SGN::Model::Cvterm->get_cvterm_row_from_trait_name($schema, $trait)->cvterm_id;
my $derived_trait_id = SGN::Model::Cvterm->get_cvterm_row_from_trait_name($schema, $derived_trait)->cvterm_id;

sub plot_id {
    my $name = shift;
    return $schema->resultset('Stock::Stock')->find({ uniquename => $name })->stock_id;
}

sub sentinel_files {
    my $trial = shift;
    return map { catfile($analysis_data_root, $_, 'trials', $trial, 'cache', 'phenotype_change_sentinel.txt') }
        qw(solgs anova);
}

sub seed_caches {
    for my $file (map { sentinel_files($_) } $trial_id, $other_trial_id) {
        my ($volume, $dir) = File::Spec->splitpath($file);
        make_path($dir);
        write_file($file, 'cached');
    }
}

sub cache_cleared {
    my ($action) = @_;
    ok(!-e $_, "$action clears the cached data of the trial: $_") for sentinel_files($trial_id);
    ok(-e $_, "$action keeps the cached data of other trials: $_") for sentinel_files($other_trial_id);
}

sub cache_kept {
    my ($action) = @_;
    ok(-e $_, "$action keeps the cached data of the unchanged trial: $_") for sentinel_files($trial_id);
}

sub latest_phenotype_id {
    my ($plot_name, $trait_cvterm_id) = @_;
    my ($phenotype_id) = $f->dbh->selectrow_array(
        "SELECT phenotype.phenotype_id
           FROM phenotype
           JOIN nd_experiment_phenotype USING (phenotype_id)
           JOIN nd_experiment_stock USING (nd_experiment_id)
           JOIN stock USING (stock_id)
          WHERE stock.uniquename = ? AND phenotype.cvalue_id = ?
          ORDER BY phenotype.phenotype_id DESC LIMIT 1",
        undef, $plot_name, $trait_cvterm_id
    );
    return $phenotype_id;
}

my $mech = Test::WWW::Mechanize->new;
$mech->post_ok("$base_url/brapi/v1/token", [ username => 'janedoe', password => 'secretpw', grant_type => 'password' ], 'login');
my $access_token = decode_json($mech->content)->{access_token};
ok($access_token, 'got an access token');

my $response;

# Single plot phenotype
seed_caches();
$mech->post_ok("$base_url/ajax/phenotype/plot_phenotype_upload",
    [ plot_name => 'test_trial21', trait_list_option => $trait, trait_value => '100', trial_id => $trial_id ]);
$response = decode_json $mech->content;
is($response->{success}, 1, 'stored a plot phenotype') or diag explain $response;
cache_cleared('a plot phenotype upload');

# Single observation edit
my $observation_id = latest_phenotype_id('test_trial21', $trait_id);
ok($observation_id, 'found the stored observation');
seed_caches();
$mech->post_ok("$base_url/ajax/phenotype/edit/$observation_id",
    [ new_observation_value => '110', trial_id => $trial_id ]);
$response = decode_json $mech->content;
is($response->{success}, 1, 'edited the observation') or diag explain $response;
cache_cleared('an observation edit');

# Phenotype file upload (field book)
my $upload_dir = tempdir(CLEANUP => 1);
my $upload_file = catfile($upload_dir, 'phenotype_change_cache_fieldbook.csv');
write_file($upload_file, join("\n",
    'plot_name,range,plot,rep,accession,is_a_control,trait,value,timestamp,person,location,number',
    "test_trial22,1,2,1,test_accession2,,$trait,120,2026-12-08 10:00:00-0500,janedoe,42.4472 ; -76.4676,1",
    "test_trial23,1,3,1,test_accession3,,$trait,130,2026-12-08 10:00:01-0500,janedoe,42.4472 ; -76.4676,1",
));

sub upload_fieldbook {
    $mech->post("$base_url/ajax/phenotype/upload_store/fieldbook",
        Content_Type => 'form-data',
        Content => [
            upload_fieldbook_phenotype_file_input => [ $upload_file, 'phenotype_change_cache_fieldbook.csv' ],
            upload_fieldbook_phenotype_data_level => 'plots',
        ]);
    ok($mech->success, 'posted the field book file');
    return decode_json $mech->content;
}

seed_caches();
$response = upload_fieldbook();
ok(!$response->{error} || !@{ $response->{error} }, 'stored the field book file') or diag explain $response;
cache_cleared('a phenotype file upload');

my ($uploaded_file_id) = $f->dbh->selectrow_array(
    "SELECT DISTINCT nd_experiment_md_files.file_id
       FROM phenome.nd_experiment_md_files
       JOIN nd_experiment_phenotype USING (nd_experiment_id)
       JOIN phenotype USING (phenotype_id)
       JOIN nd_experiment_stock USING (nd_experiment_id)
       JOIN stock USING (stock_id)
      WHERE stock.uniquename = 'test_trial22' AND phenotype.cvalue_id = ?
      ORDER BY nd_experiment_md_files.file_id DESC LIMIT 1",
    undef, $trait_id
);
ok($uploaded_file_id, 'found the uploaded file');

seed_caches();
$response = upload_fieldbook();
cache_kept('a phenotype file upload with only previously stored values');

# BrAPI v2: new observation
seed_caches();
my $ua = LWP::UserAgent->new;
$ua->default_header('Authorization' => "Bearer $access_token");
$ua->default_header('Content-Type' => 'application/json');

my $res = $ua->post("$base_url/brapi/v2/observations", Content => encode_json([{
    observationUnitDbId     => plot_id('test_trial24'),
    observationVariableDbId => "$trait_id",
    observationTimeStamp    => '2026-12-08T10:00:00Z',
    collector               => 'janedoe',
    value                   => '140',
}]));
ok($res->is_success, 'BrAPI v2 POST observations') or diag $res->decoded_content;
cache_cleared('a BrAPI v2 new observation');

# BrAPI v2: update an observation
my $v2_observation_id = latest_phenotype_id('test_trial24', $trait_id);
ok($v2_observation_id, 'found the BrAPI v2 observation');
seed_caches();
$res = $ua->put("$base_url/brapi/v2/observations/$v2_observation_id", Content => encode_json({
    observationUnitDbId     => plot_id('test_trial24'),
    observationVariableDbId => "$trait_id",
    observationTimeStamp    => '2026-12-08T10:05:00Z',
    collector               => 'janedoe',
    value                   => '145',
}));
ok($res->is_success, 'BrAPI v2 PUT observation') or diag $res->decoded_content;
cache_cleared('a BrAPI v2 observation update');

# BrAPI v1: new observation
seed_caches();
my $v1_request = HTTP::Request->new(PUT => "$base_url/brapi/v1/observations");
$v1_request->content_type('application/json');
$v1_request->content(encode_json({
    access_token => $access_token,
    observations => [{
        observationDbId         => '',
        observationUnitDbId     => plot_id('test_trial25'),
        observationVariableDbId => $trait_id,
        collector               => 'janedoe',
        observationTimeStamp    => '2026-12-08T10:00:00Z',
        value                   => '150',
    }],
}));
$res = LWP::UserAgent->new->request($v1_request);
ok($res->is_success, 'BrAPI v1 PUT observations') or diag $res->decoded_content;
cache_cleared('a BrAPI v1 new observation');

# Derived trait: storage root size = 2 x plant height
my $formula_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'formula', 'cvterm_property')
    || $schema->resultset('Cv::Cvterm')->create_with({ name => 'formula', cv => 'cvterm_property' });
my $formula = $schema->resultset('Cv::Cvtermprop')->create({
    cvterm_id => $derived_trait_id,
    type_id   => $formula_cvterm->cvterm_id,
    value     => "$trait * 2",
    rank      => 0,
});

seed_caches();
$mech->post_ok("$base_url/ajax/phenotype/create_derived_trait", [ trial_id => $trial_id, trait => $derived_trait ]);
$response = decode_json $mech->content;
is($response->{success}, 1, 'computed the derived trait') or diag explain $response;
cache_cleared('computing a derived trait');
$formula->delete;

# Plot values generated from plant values
seed_caches();
$mech->post_ok("$base_url/ajax/breeders/trial/store_generated_plot_phenotypes", [
    overwrite_values => '',
    store_data       => encode_json([{ test_trial26 => { $trait => [ '160', '' ] } }]),
    store_plots      => encode_json([[ 'test_trial26' ]]),
    store_traits     => encode_json([[ $trait ]]),
]);
$response = decode_json $mech->content;
is($response->{success}, 1, 'stored the generated plot phenotypes') or diag explain $response;
cache_cleared('storing generated plot phenotypes');

# Deleting an uploaded phenotype file
seed_caches();
$mech->get_ok("$base_url/ajax/breeders/phenotyping/delete/$uploaded_file_id");
$response = decode_json $mech->content;
ok(!$response->{error}, 'deleted the uploaded phenotype file') or diag explain $response;
ok(!latest_phenotype_id('test_trial22', $trait_id), 'the uploaded values are deleted');
cache_cleared('deleting an uploaded phenotype file');

unlink map { sentinel_files($_) } $trial_id, $other_trial_id;

$f->clean_up_db();
undef $f;

done_testing();
