# Entering NA, '.' or a blank value for one plot is ignored, or deletes the stored value if
# remove_empty_value is set; the answer says which one happened.

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use JSON;

my $f = SGN::Test::Fixture->new();
my $dbh = $f->bcs_schema()->storage->dbh();

my $plot = 'test_trial21';
my $trait = 'gari starch percentage|CO_334:0000238';
my ($trait_id) = $dbh->selectrow_array("SELECT cvterm_id FROM cvterm JOIN dbxref USING(dbxref_id) JOIN db USING(db_id) WHERE db.name = 'CO_334' AND accession = '0000238'");
my ($plot_id, $trial_id) = $dbh->selectrow_array("SELECT stock_id, project_id FROM stock JOIN nd_experiment_stock USING(stock_id) JOIN nd_experiment_project USING(nd_experiment_id) WHERE stock.uniquename = ? LIMIT 1", undef, $plot);
my ($other_trial_id) = $dbh->selectrow_array("SELECT project_id FROM project WHERE name = 'Kasese solgs trial'");
ok($trait_id && $plot_id && $trial_id && $other_trial_id, 'fixture trait, plot and trials found');

sub stored_values {
    return $dbh->selectcol_arrayref("SELECT value FROM phenotype JOIN nd_experiment_phenotype USING(phenotype_id) JOIN nd_experiment_stock USING(nd_experiment_id)
        WHERE stock_id = ? AND cvalue_id = ? ORDER BY value", undef, $plot_id, $trait_id);
}
is_deeply(stored_values(), [], 'the plot has no value for the trait yet');

# everything stored by this test is after these ids
my ($last_phenotype_id) = $dbh->selectrow_array("SELECT max(phenotype_id) FROM phenotype");
my ($last_experiment_id) = $dbh->selectrow_array("SELECT max(nd_experiment_id) FROM nd_experiment");

sub login {
    my $mech = Test::WWW::Mechanize->new;
    $mech->post_ok('http://localhost:3010/brapi/v1/token', [ "username" => shift, "password" => "secretpw", "grant_type" => "password" ]);
    return $mech;
}
sub enter {
    my ($mech, $value, $remove, $trial) = @_;
    $mech->post('http://localhost:3010/ajax/phenotype/plot_phenotype_upload', [
        plot_name => $plot, trait_list_option => $trait, trait_value => $value,
        trial_id => $trial || $trial_id, remove_empty_value => $remove ? 1 : 0,
    ]);
    return decode_json($mech->content);
}

my $jane = login('janedoe');
foreach my $empty ('NA', '', '.') {
    my $response = enter($jane, '29');
    ok($response->{success} && !$response->{skipped} && !$response->{removed}, 'a number is stored') or diag explain $response;
    is_deeply(stored_values(), ['29'], 'the number is in the database');

    $response = enter($jane, $empty);
    ok($response->{success} && $response->{skipped} && !$response->{removed}, "'$empty' is reported as ignored") or diag explain $response;
    is_deeply(stored_values(), ['29'], "'$empty' keeps the stored value");

    $response = enter($jane, $empty, 1);
    ok($response->{success} && $response->{removed} && !$response->{skipped}, "'$empty' is reported as removed with the option") or diag explain $response;
    is_deeply(stored_values(), [], "'$empty' removes the stored value with the option");
}
ok(enter($jane, 'NA', 1)->{skipped}, 'nothing to remove is reported as ignored');

# a submitter of the breeding program can only remove values from plots of the given trial
my @granted;
my ($john_id) = $dbh->selectrow_array("SELECT sp_person_id FROM sgn_people.sp_person WHERE username = 'johndoe'");
foreach my $role ('submitter', 'test') {
    my ($has_role) = $dbh->selectrow_array("SELECT 1 FROM sgn_people.sp_person_roles JOIN sgn_people.sp_roles USING(sp_role_id) WHERE sp_person_id = ? AND name = ?", undef, $john_id, $role);
    next if $has_role;
    push @granted, $dbh->selectrow_array("INSERT INTO sgn_people.sp_person_roles (sp_person_id, sp_role_id) SELECT ?, sp_role_id FROM sgn_people.sp_roles WHERE name = ? RETURNING sp_person_role_id", undef, $john_id, $role);
}
my $john = login('johndoe');
enter($jane, '29');
like(enter($john, 'NA', 1, $other_trial_id)->{error}, qr/not found in this trial/, 'a submitter cannot remove a value through another trial');
is_deeply(stored_values(), ['29'], 'the value is kept');
ok(enter($john, 'NA', 1)->{removed}, 'a submitter can remove a value of the trial');

# clean up
$dbh->do("DELETE FROM sgn_people.sp_person_roles WHERE sp_person_role_id = ?", undef, $_) for @granted;
$dbh->do("DELETE FROM phenotype WHERE phenotype_id > ?", undef, $last_phenotype_id);
$dbh->do("DELETE FROM nd_experiment WHERE nd_experiment_id > ?", undef, $last_experiment_id);
$dbh->do("SELECT setval('phenotype_phenotype_id_seq', ?)", undef, $last_phenotype_id);
$dbh->do("SELECT setval('nd_experiment_nd_experiment_id_seq', ?)", undef, $last_experiment_id);

done_testing();
