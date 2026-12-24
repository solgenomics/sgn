# Editing one phenotype value on the trial page: a number replaces the value; a blank value,
# NA or '.' is ignored, or removes the observation if remove_empty_value is set. The answer
# says which one happened (issue #6703).

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use JSON;
use SGN::Model::Cvterm;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my $dbh = $schema->storage->dbh();

my $experiment_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'phenotyping_experiment', 'experiment_type')->cvterm_id();
my ($trait_id) = $dbh->selectrow_array("SELECT cvterm_id FROM cvterm JOIN dbxref USING(dbxref_id) JOIN db USING(db_id) WHERE db.name = 'CO_334' AND accession = '0000092'");
my ($plot_id, $trial_id, $location_id) = $dbh->selectrow_array("SELECT stock.stock_id, project_id, nd_geolocation_id
    FROM stock JOIN nd_experiment_stock USING(stock_id) JOIN nd_experiment USING(nd_experiment_id) JOIN nd_experiment_project USING(nd_experiment_id)
    WHERE stock.uniquename = 'test_trial21' LIMIT 1");
my ($other_trial_id) = $dbh->selectrow_array("SELECT project_id FROM project WHERE name = 'Kasese solgs trial'");
ok($trait_id && $plot_id && $trial_id && $other_trial_id, 'fixture trait, plot and trials found');

# temporary observations only: the fixture's own rows are not touched
my @experiment_ids;
my @phenotype_ids;
sub add_observation {
    my $experiment = $schema->resultset('NaturalDiversity::NdExperiment')->create({
        nd_geolocation_id => $location_id,
        type_id => $experiment_type_id,
        nd_experiment_projects => [{project_id => $trial_id}],
        nd_experiment_stocks => [{stock_id => $plot_id, type_id => $experiment_type_id}],
    });
    push @experiment_ids, $experiment->nd_experiment_id();
    my $phenotype = $schema->resultset('Phenotype::Phenotype')->create({
        cvalue_id => $trait_id,
        observable_id => $trait_id,
        value => '42',
        uniquename => "edit single observation test ".scalar(@experiment_ids).", observation: 42, date: , operator: janedoe,",
    });
    push @phenotype_ids, $phenotype->phenotype_id();
    $experiment->create_related('nd_experiment_phenotypes', { phenotype_id => $phenotype->phenotype_id() });
    return $phenotype->phenotype_id();
}

sub stored_value {
    return $dbh->selectrow_array("SELECT value FROM phenotype WHERE phenotype_id = ?", undef, shift);
}

my $mech = Test::WWW::Mechanize->new;
sub edit {
    my ($id, $value, $remove, $trial) = @_;
    $mech->post("http://localhost:3010/ajax/phenotype/edit/$id", [
        new_observation_value => $value,
        new_observation_timestamp => '',
        trial_id => $trial || $trial_id,
        remove_empty_value => $remove ? 1 : 0,
    ]);
    return decode_json($mech->content);
}

my $id = add_observation();
like(edit($id, 'NA', 1)->{error}, qr/logged in/, 'anonymous edits are refused');
is(stored_value($id), '42', 'the value is kept after a refused edit');

$mech->post_ok('http://localhost:3010/brapi/v1/token', [ "username" => "janedoe", "password" => "secretpw", "grant_type" => "password" ]);

my $response = edit($id, '43.5');
ok($response->{success} && !$response->{removed} && !$response->{skipped}, 'a new number is stored') or diag explain $response;
is(stored_value($id), '43.5', 'the new number is in the database');

$response = edit($id, 'NA', 1, $other_trial_id);
like($response->{error}, qr/not found in this trial/, 'an observation of another trial is refused');
is(stored_value($id), '43.5', 'the value is kept');

foreach my $empty ('NA', '', '.', ' NA ') {
    my $empty_id = add_observation();
    $response = edit($empty_id, $empty);
    ok($response->{success} && $response->{skipped} && !$response->{removed}, "'$empty' is reported as ignored without the option") or diag explain $response;
    is(stored_value($empty_id), '42', "'$empty' keeps the value without the option");

    $response = edit($empty_id, $empty, 1);
    ok($response->{success} && $response->{removed} && !$response->{skipped}, "'$empty' is reported as removed") or diag explain $response;
    is(stored_value($empty_id), undef, "'$empty' removes the observation");
}
is(stored_value($id), '43.5', 'the other observation of the plot and trait is kept');
like(edit($phenotype_ids[1], '1')->{error}, qr/not found/, 'a removed observation cannot be edited');

# clean up
$dbh->do("DELETE FROM phenotype WHERE phenotype_id = ANY(?::integer[])", undef, \@phenotype_ids);
$dbh->do("DELETE FROM nd_experiment WHERE nd_experiment_id = ANY(?::integer[])", undef, \@experiment_ids);
$dbh->do("SELECT setval('phenotype_phenotype_id_seq', (SELECT max(phenotype_id) FROM phenotype))");
$dbh->do("SELECT setval('nd_experiment_nd_experiment_id_seq', (SELECT max(nd_experiment_id) FROM nd_experiment))");

done_testing();
