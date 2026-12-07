use strict;
use warnings;

use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Stock::RelatedStocks;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my $accession_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'accession', 'stock_type')->cvterm_id();
my $female_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'female_parent', 'stock_relationship')->cvterm_id();
my $male_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'male_parent', 'stock_relationship')->cvterm_id();

my $stocks = $schema->resultset('Stock::Stock');
my $relationships = $schema->resultset('Stock::StockRelationship');
my $organism_id = $stocks->find({ uniquename => 'test_accession1' })->organism_id();

$schema->txn_begin();
my $ok = eval {
    # Explicit test IDs leave the fixture's stock and relationship sequences alone.
    my $stock_id = 0;
    my %stock;
    for my $key (qw(female male female_only male_only duplicate_female)) {
        my $name = "progeny_cross_type_$key";
        $stock{$key} = $stocks->create({
            stock_id => --$stock_id,
            organism_id => $organism_id,
            name => $name,
            uniquename => $name,
            type_id => $accession_type,
        });
    }

    my $relationship_id = -8;
    for my $link (
        ['female', 'female_only',      $female_type, 0, 'biparental'],
        ['male',   'female_only',      $male_type,   0, undef],
        ['female', 'male_only',        $female_type, 0, ''],
        ['male',   'male_only',        $male_type,   0, 'backcross'],
        ['female', 'duplicate_female', $female_type, 1, 'self'],
        ['female', 'duplicate_female', $female_type, 0, 'sib'],
        ['male',   'duplicate_female', $male_type,   0, 'open'],
    ) {
        my ($parent, $child, $type, $rank, $value) = @$link;
        $relationships->create({
            stock_relationship_id => ++$relationship_id,
            subject_id => $stock{$parent}->stock_id(),
            object_id => $stock{$child}->stock_id(),
            type_id => $type,
            rank => $rank,
            value => $value,
        });
    }

    for my $parent (qw(female male)) {
        my $related = CXGN::Stock::RelatedStocks->new({
            dbic_schema => $schema,
            stock_id => $stock{$parent}->stock_id(),
        });
        my @expected = map {
            my ($key, $value) = @$_;
            ["${parent}_parent", $stock{$key}->stock_id(), $stock{$key}->uniquename(), $value]
        } (['duplicate_female', 'sib'], ['female_only', 'biparental'], ['male_only', 'backcross']);
        is_deeply($related->get_progenies(), \@expected,
            "$parent parent lists each progeny once with its cross type");
    }
    1;
};
my $error = $@;
$schema->txn_rollback();
die $error unless $ok;

done_testing();
