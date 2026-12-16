use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use JSON qw(decode_json);

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema;
my $stocks = $schema->resultset('Stock::Stock');
my $mech = Test::WWW::Mechanize->new;
my $base_url = 'http://localhost:3010';
my $trial_name = "add_cross_failure_$$";
my $trial;

$mech->post_ok("$base_url/brapi/v1/token", [
    username => 'janedoe', password => 'secretpw', grant_type => 'password',
]);
$mech->post_ok("$base_url/ajax/cross/add_crossingtrial", [
    crossingtrial_name => $trial_name,
    crossingtrial_program_id => 134,
    crossingtrial_location => 'test_location',
    year => 2026,
    project_description => 'Add Cross error response regression',
]);
my $trial_response = decode_json($mech->content);
$trial = $schema->resultset('Project::Project')->find({name => $trial_name});
ok($trial_response->{success}, 'created a crossing experiment');
BAIL_OUT('The crossing experiment is required for the test') unless $trial;

my $experiments = $schema->resultset('NaturalDiversity::NdExperimentProject')
    ->search({project_id => $trial->project_id});
my $initial_experiment_count = $experiments->count;

sub post_cross {
    my ($case, $maternal, $count) = @_;
    my $name = "${trial_name}_$case";
    $mech->post_ok("$base_url/ajax/cross/add_cross", [
        crossing_trial_id => $trial->project_id,
        cross_name => $name,
        cross_type => 'biparental',
        cross_combination => '',
        maternal => $maternal,
        paternal => 'test_accession2',
        progeny_number => $count,
        prefix => 'P',
        suffix => '',
    ], "submit $case cross");
    return (decode_json($mech->content), $name);
}

my ($response, $name) = post_cross('fraction', 'test_accession1', '1.5');
like($response->{error} // '', qr/progeny number/, 'fractional count returns an error');
is($stocks->search({uniquename => {-in => [$name, "${name}P001", "${name}P002"]}})->count,
    0, 'an invalid count leaves no cross or progeny');

# A fixture plot passes the controller lookup but is not a valid accession parent.
($response, $name) = post_cross('invalid_parent', 'test_trial21', '');
like($response->{error} // '', qr/cross could not be created/, 'false cross writer return is reported');
is($stocks->search({uniquename => $name})->count, 0, 'a rejected cross leaves no stock');

# The second accession conflicts on organism, stock type, and unique name.
# The writer has already inserted the first accession when this insert fails.
my $mother = $stocks->find({uniquename => 'test_accession1'});
my $duplicate_name = "${trial_name}_duplicateP002";
my $duplicate = $stocks->create({
    organism_id => $mother->organism_id,
    type_id => $mother->type_id,
    name => $duplicate_name,
    uniquename => $duplicate_name,
});
($response, $name) = post_cross('duplicate', 'test_accession1', 2);
like($response->{error} // '', qr/cross could not be saved with its progeny/, 'false progeny writer return is reported');
is($stocks->search({uniquename => {-in => [$name, "${name}P001"]}})->count,
    0, 'a failed progeny insert leaves no new cross or progeny');
is($stocks->search({uniquename => $duplicate_name})->count, 1, 'only the existing conflicting accession remains');
ok($duplicate->in_storage && $stocks->find($duplicate->stock_id), 'the existing accession keeps its stock ID');
is($experiments->count, $initial_experiment_count, 'failed requests leave no cross experiments linked to the trial');

for my $count ('', 0, 1) {
    my $case = length($count) ? "count_$count" : 'blank';
    ($response, $name) = post_cross($case, 'test_accession1', $count);
    ok($response->{success}, "$case saves the cross");
    is($stocks->search({uniquename => $name})->count, 1, "$case stores the cross");
    is($stocks->search({uniquename => "${name}P001"})->count, $count || 0, "$case stores the requested progeny");
}

# The save shares the request's database connection and must leave it usable.
Test::WWW::Mechanize->new->post_ok("$base_url/brapi/v2/token", [
    username => 'janedoe', password => 'secretpw', grant_type => 'password',
], 'a new login works after Add Cross saves');

$fixture->clean_up_db();

done_testing();
