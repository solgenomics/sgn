use strict;
use warnings;

use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Pedigree::AddPedigrees;
use CXGN::Stock;
use Bio::GeneticRelationships::Individual;
use Bio::GeneticRelationships::Pedigree;

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema();
$schema->storage->auto_savepoint(1);
my $txn = $schema->txn_scope_guard();

my $stocks = $schema->resultset('Stock::Stock');
my $relationships = $schema->resultset('Stock::StockRelationship');
my $accession_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'accession', 'stock_type')->cvterm_id();
my $female_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'female_parent', 'stock_relationship')->cvterm_id();
my $male_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'male_parent', 'stock_relationship')->cvterm_id();
my $organism_id = $stocks->find({ uniquename => 'test_accession1' })->organism_id();
my ($a, $b, $c, $d) = map {
    my $name = "pedigree_cycle_fixture_$_";
    $stocks->create({ name => $name, uniquename => $name, type_id => $accession_type, organism_id => $organism_id });
} qw(A B C D);

# A is a parent of B, and B is a parent of C. Traverse both parent types.
$relationships->create({ object_id => $b->stock_id(), subject_id => $a->stock_id(), type_id => $female_type });
$relationships->create({ object_id => $c->stock_id(), subject_id => $b->stock_id(), type_id => $male_type });

sub pedigree {
    my ($child, $parent) = @_;
    return Bio::GeneticRelationships::Pedigree->new(
        name => $child->uniquename(), cross_type => 'open',
        female_parent => Bio::GeneticRelationships::Individual->new(name => $parent->uniquename()),
    );
}

my $cycle_error = $c->uniquename() . ' descends from ' . $a->uniquename() . ' and cannot be its parent';
my $a_parents = $relationships->search({ object_id => $a->stock_id(), type_id => $female_type });
my $d_parents = $relationships->search({ object_id => $d->stock_id(), type_id => $female_type });

subtest 'stock page parent writer' => sub {
    my $savepoint = $schema->txn_scope_guard();
    my $stock = CXGN::Stock->new(schema => $schema, stock_id => $a->stock_id());
    is($stock->add_parent($c->uniquename(), 'female', 'open'), $cycle_error,
        'stock page refuses a parent that is already a descendant');
    is($a_parents->count(), 0, 'stock page stores no closing link');
};

subtest 'pedigree upload with a cycle after a valid row' => sub {
    my $savepoint = $schema->txn_scope_guard();
    my $upload = CXGN::Pedigree::AddPedigrees->new(schema => $schema,
        pedigrees => [pedigree($d, $a), pedigree($a, $c)]);
    is($upload->add_pedigrees()->{error}, $cycle_error,
        'pedigree upload refuses a parent that is already a descendant');
    is($a_parents->count(), 0, 'pedigree upload stores no closing link');
    is($d_parents->count(), 0, 'pedigree upload rolls back the earlier valid row');
};

subtest 'pedigree upload with a self-parent' => sub {
    my $savepoint = $schema->txn_scope_guard();
    my $upload = CXGN::Pedigree::AddPedigrees->new(schema => $schema, pedigrees => [pedigree($a, $a)]);
    my $self_error = $a->uniquename() . ' cannot be its own parent';
    is($upload->add_pedigrees()->{error}, $self_error, 'pedigree upload refuses a self-parent');
    is($a_parents->count(), 0, 'pedigree upload stores no self-link');
};

my $upload = CXGN::Pedigree::AddPedigrees->new(schema => $schema, pedigrees => [pedigree($d, $a)]);
is($upload->add_pedigrees()->{error}, undef, 'pedigree upload accepts a normal pedigree');
is($d_parents->search({ subject_id => $a->stock_id(), value => 'open' })->count(), 1,
    'pedigree upload stores the expected parent and cross type');

# Roll back the fixture stocks and relationships.
undef $txn;
done_testing();
