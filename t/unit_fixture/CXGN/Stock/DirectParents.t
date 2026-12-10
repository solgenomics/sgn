use strict;
use warnings;

use lib 't/lib';

use Test::More;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Stock;

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema();
my $stocks = $schema->resultset('Stock::Stock');
my $seed = $stocks->find({ uniquename => 'test_accession1' });

sub check_parents {
    my ($stock_name, $mother, $father, $cross_type, $case) = @_;
    my $stock = CXGN::Stock->new(schema => $schema, uniquename => $stock_name);
    is_deeply($stock->get_parents(), {
        mother => $mother,
        mother_id => defined $mother ? $stocks->find({ uniquename => $mother })->stock_id() : undef,
        father => $father,
        father_id => defined $father ? $stocks->find({ uniquename => $father })->stock_id() : undef,
        cross_type => $cross_type,
    }, "$case: parent hash");
    is($stock->get_pedigree_string('Parents'), ($mother // 'NA').'/'.($father // 'NA'),
        "$case: pedigree string");
}

# The child has no recorded cross type. Its mother's own type is biparental.
check_parents('new_test_crossP001', 'test_accession4', 'test_accession5', undef, 'two parents');
check_parents('test_accession5', 'test_accession3', undef, 'open', 'one female parent');
check_parents('test_accession1', undef, undef, undef, 'no parents');

{
    my $rollback = $schema->txn_scope_guard();
    my $child_name = 'direct_parents_fixture_graft';
    my $child = $stocks->create({
        name => $child_name, uniquename => $child_name,
        organism_id => $seed->organism_id(), type_id => $seed->type_id(),
    });
    my $relationships = $schema->resultset('Stock::StockRelationship');
    my $add_link = sub {
        my ($term, $parent, $value) = @_;
        $relationships->create({
            object_id => $child->stock_id(),
            subject_id => $parent->stock_id(),
            type_id => SGN::Model::Cvterm->get_cvterm_row($schema, $term, 'stock_relationship')->cvterm_id(),
            value => $value,
        });
    };

    $add_link->('female_parent', $child, 'self');
    $add_link->('male_parent', $child, undef);
    check_parents($child_name, undef, undef, undef, 'self-links excluded');

    my $rootstock = $stocks->find({ uniquename => 'test_accession5' });
    $add_link->('rootstock_of', $rootstock, 'legacy value');
    check_parents($child_name, undef, 'test_accession5', undef, 'rootstock only');

    $add_link->('scion_of', $seed, 'graft');
    check_parents($child_name, 'test_accession1', 'test_accession5', 'graft', 'scion and rootstock');
}

done_testing();
