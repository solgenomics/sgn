use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use JSON;
use SGN::Model::Cvterm;

# The Add Cross dialog suggests parents from /ajax/stock/cross_parent_autocomplete.
# It must suggest only the stock types that Add Cross can save as a parent.

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $mech = Test::WWW::Mechanize->new;

my $organism_id = $schema->resultset('Stock::Stock')->find({ uniquename => 'test_accession1' })->organism_id();

my @stocks;
foreach my $type ('accession', 'population', 'vector_construct', 'cross', 'plot') {
    my $type_id = SGN::Model::Cvterm->get_cvterm_row($schema, $type, 'stock_type')->cvterm_id();
    push @stocks, $schema->resultset('Stock::Stock')->create({
        organism_id => $organism_id,
        name => "cross_parent_suggestion_$type",
        uniquename => "cross_parent_suggestion_$type",
        type_id => $type_id,
    });
}

my $suggestions = sub {
    my $cross_type = shift;
    $mech->get_ok("http://localhost:3010/ajax/stock/cross_parent_autocomplete?term=cross_parent_suggestion&cross_type=$cross_type", "suggestions for $cross_type");
    return decode_json($mech->content);
};

foreach my $cross_type ('biparental', 'open', 'bulk') {
    is_deeply($suggestions->($cross_type), [
        'cross_parent_suggestion_accession',
        'cross_parent_suggestion_population',
        'cross_parent_suggestion_vector_construct',
    ], "$cross_type suggests accessions, populations and vector constructs, no crosses or plots");
}

is_deeply($suggestions->('backcross'), [
    'cross_parent_suggestion_accession',
    'cross_parent_suggestion_cross',
], 'backcross suggests accessions and crosses');

$_->delete() foreach @stocks;
$f->clean_up_db();

done_testing();
