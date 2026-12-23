use strict;
use warnings;

use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Pedigree::AddPedigrees;

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema();
$schema->storage->auto_savepoint(1);
my $txn = $schema->txn_scope_guard();

my $stocks = $schema->resultset('Stock::Stock');
my $relationships = $schema->resultset('Stock::StockRelationship');
my $accession_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'accession', 'stock_type')->cvterm_id();
my %role_type = map {
    $_ => SGN::Model::Cvterm->get_cvterm_row($schema, $_.'_parent', 'stock_relationship')->cvterm_id()
} qw(female male);
my $organism_id = $stocks->find({ uniquename => 'test_accession1' })->organism_id();
my %stock = map {
    my $name = "second_parent_fixture_$_";
    $_ => $stocks->create({ name => $name, uniquename => $name, type_id => $accession_type, organism_id => $organism_id });
} qw(child other_child old_female old_male new_female new_male);

for my $role (qw(female male)) {
    $relationships->create({ object_id => $stock{child}->stock_id(), type_id => $role_type{$role},
        subject_id => $stock{"old_$role"}->stock_id() });
}

sub upload {
    my ($overwrite, @children) = @_;
    my $upload = CXGN::Pedigree::AddPedigrees->new(schema => $schema);
    $upload->set_pedigrees($upload->generate_pedigrees([map { {
        'progeny name' => $stock{$_}->uniquename(),
        'female parent accession' => $stock{new_female}->uniquename(),
        'male parent accession' => $stock{new_male}->uniquename(),
        'type' => 'biparental',
    } } @children]));
    return $upload->add_pedigrees($overwrite)->{error};
}

sub parents {
    my ($child, $role) = @_;
    return [map { $_->subject->uniquename() } $relationships->search(
        { object_id => $stock{$child}->stock_id(), type_id => $role_type{$role} }, { order_by => 'subject_id' })->all()];
}

is(upload(0, 'other_child', 'child'),
    $stock{child}->uniquename().' already has a female parent and overwriting parents is turned off.',
    'without overwrite, a file with new parents for a stored pedigree is refused');
is_deeply(parents('child', $_), [$stock{"old_$_"}->uniquename()], "the stored $_ parent is the only one") for qw(female male);
is_deeply(parents('other_child', 'female'), [], 'the earlier row of the refused file is not stored');

is(upload(1, 'other_child', 'child'), undef, 'with overwrite, the same file is stored');
is_deeply(parents('child', $_), [$stock{"new_$_"}->uniquename()], "the new $_ parent replaces the stored one") for qw(female male);

# Roll back the fixture stocks and relationships.
undef $txn;
done_testing();
