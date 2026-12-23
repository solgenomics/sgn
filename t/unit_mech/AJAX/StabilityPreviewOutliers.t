
# Issue #6646: on /tools/stability the trait preview follows the "Exclude
# dataset outliers" checkbox (dataset_trait_outliers), like the analysis
# (generate_results): with it ticked, a value marked as outlier
# (phenotypeprop 'phenotype_outlier') is not in the preview file.

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use JSON::XS;
use SGN::Model::Cvterm;
use CXGN::Dataset;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $dbh = $schema->storage->dbh();
my $base = 'http://localhost:3010';

my $mech = Test::WWW::Mechanize->new;
$mech->post_ok("$base/brapi/v1/token", [ username => 'janedoe', password => 'secretpw', grant_type => 'password' ], 'login');

my $trait = 'fresh shoot weight measurement in kg';
my $plot = 'KASESE_TP2013_1619';
my $outlier_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'phenotype_outlier', 'phenotype_property')->cvterm_id();

# the value of the plot for the trait (trial 139, Kasese solgs trial)
my ($phenotype_id, $value) = $dbh->selectrow_array(
    "SELECT phenotype.phenotype_id, phenotype.value
     FROM phenotype
     JOIN cvterm ON cvterm.cvterm_id = phenotype.cvalue_id
     JOIN nd_experiment_phenotype USING(phenotype_id)
     JOIN nd_experiment_stock USING(nd_experiment_id)
     JOIN stock USING(stock_id)
     WHERE stock.uniquename = ? AND cvterm.name = ?", undef, $plot, $trait);
ok($phenotype_id, "value of $plot for $trait ($value)");

my $ds = CXGN::Dataset->new({ schema => $schema, people_schema => $f->people_schema() });
$ds->trials([ 139 ]);
$ds->store();
my $dataset_id = $ds->sp_dataset_id();

my $marked = 0;
END {
    local $?;
    $dbh->do('DELETE FROM phenotypeprop WHERE phenotype_id = ? AND type_id = ?', undef, $phenotype_id, $outlier_type_id) if $marked;
    $dbh->do('DELETE FROM sgn_people.sp_dataset WHERE sp_dataset_id = ?', undef, $dataset_id) if $dataset_id;
    $f->clean_up_db() if $f;
}

$dbh->do('INSERT INTO phenotypeprop (phenotype_id, type_id, value) VALUES (?, ?, ?)', undef, $phenotype_id, $outlier_type_id, $value);
$marked = 1;

# the value of the plot in the preview file, undef when the plot or its value is not there
sub preview_value {
    my $exclude = shift;
    $mech->get_ok("$base/ajax/stability/shared_phenotypes?dataset_id=$dataset_id&dataset_trait_outliers=$exclude", "preview file, dataset_trait_outliers=$exclude");
    my $tempfile = decode_json($mech->content)->{tempfile};
    ok($tempfile, 'preview file name');
    $mech->get_ok("$base/ajax/stability/getdata?file=$tempfile", 'preview data');
    my ($row) = grep { ($_->{observationUnitName} // '') eq $plot } @{ decode_json($mech->content)->{data} };
    return $row ? $row->{$trait} : undef;
}

my $kept = preview_value(0);
is($kept, $value, 'preview keeps the marked value when the box is not ticked');
my $left_out = preview_value(1);
ok(!defined($left_out) || $left_out eq '', 'preview leaves the marked value out when the box is ticked');

done_testing();
