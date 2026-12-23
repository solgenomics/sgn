use strict;
use warnings;

use Test::More;
use lib 't/lib';
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Phenotypes::SearchFactory;

# With exclude_phenotype_outlier, both phenotype searches must leave out only
# the value marked as an outlier: the plot stays with its other values.

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my $dbh = $schema->storage->dbh();

my $trial_id = $schema->resultset('Project::Project')->find({ name => 'trial2 NaCRRI' })->project_id();

# Returns { phenotype_id => observation unit id } and { observation unit id => 1 }.
sub search {
    my ($search_type, $exclude) = @_;
    my $search = CXGN::Phenotypes::SearchFactory->instantiate($search_type, {
        bcs_schema => $schema,
        data_level => 'plot',
        trial_list => [$trial_id],
        exclude_phenotype_outlier => $exclude,
    });
    my ($rows) = $search->search();
    my (%values, %units);
    foreach my $row (@$rows) {
        if ($search_type eq 'Native') {
            $units{ $row->{obsunit_stock_id} } = 1;
            $values{ $row->{phenotype_id} } = $row->{obsunit_stock_id} if $row->{phenotype_id};
        } else {
            $units{ $row->{observationunit_stock_id} } = 1;
            $values{ $_->{phenotype_id} } = $row->{observationunit_stock_id} foreach @{ $row->{observations} };
        }
    }
    return (\%values, \%units);
}

$schema->txn_begin();

my ($all_values) = search('MaterializedViewTable', 0);

# Mark one value of a plot that has more than one value.
my %count;
$count{$_}++ foreach values %$all_values;
my ($marked) = sort { $a <=> $b } grep { $count{ $all_values->{$_} } > 1 } keys %$all_values;
ok($marked, 'the trial has a plot with more than one value');
my $plot = $all_values->{$marked};
my $outlier_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'phenotype_outlier', 'phenotype_property')->cvterm_id();
$dbh->do("INSERT INTO phenotypeprop (phenotype_id, type_id, value) VALUES (?, ?, '1')", undef, $marked, $outlier_type_id);

foreach my $search_type ('MaterializedViewTable', 'Native') {
    my ($expected) = search($search_type, 0);
    delete $expected->{$marked};
    my ($values, $units) = search($search_type, 1);
    ok(!exists $values->{$marked}, "$search_type: the marked value is left out");
    ok($units->{$plot}, "$search_type: the plot with the marked value stays");
    is_deeply($values, $expected, "$search_type: every other value stays");
}

$schema->txn_rollback();

done_testing();
