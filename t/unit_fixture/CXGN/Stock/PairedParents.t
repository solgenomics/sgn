use strict;
use warnings;

use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Stock;

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema();
$schema->storage->auto_savepoint(1);
my $txn = $schema->txn_scope_guard();
my $stocks = $schema->resultset('Stock::Stock');
my $links = $schema->resultset('Stock::StockRelationship');
my $organism_id = $stocks->find({ uniquename => 'test_accession1' })->organism_id;

sub term_id {
    return SGN::Model::Cvterm->get_cvterm_row($schema, @_)->cvterm_id;
}

sub stock_row {
    my ($suffix, $type) = @_;
    my $name = "paired_parents_fixture_$suffix";
    return $stocks->create({
        name => $name, uniquename => $name, organism_id => $organism_id,
        type_id => term_id($type || 'accession', 'stock_type'),
    });
}

my ($child, $other_child, $female, $male, $replacement) =
    map { stock_row($_) } qw(child other_child female male replacement);
my $cross = stock_row('cross', 'cross');
my $population = stock_row('population', 'population');
my $female_type = term_id('female_parent', 'stock_relationship');
my $male_type = term_id('male_parent', 'stock_relationship');
my $synonym_type = term_id('stock_synonym', 'stock_property');
for my $row ($female, $replacement) {
    for my $synonym ($male->uniquename, 'paired_parents_shared_synonym') {
        $schema->resultset('Stock::Stockprop')->create({
            stock_id => $row->stock_id, type_id => $synonym_type, value => $synonym,
            rank => $synonym eq $male->uniquename ? 0 : 1,
        });
    }
}
$schema->resultset('Stock::Stockprop')->create({
    stock_id => $female->stock_id, type_id => $synonym_type, value => 'paired_parents_unique_synonym', rank => 2,
});

my $model = CXGN::Stock->new(schema => $schema, stock_id => $child->stock_id);
my $other = CXGN::Stock->new(schema => $schema, stock_id => $other_child->stock_id);
my $child_links = $links->search({ object_id => $child->stock_id });
my $other_links = $links->search({ object_id => $other_child->stock_id });

sub save_pair {
    my ($stock, $female_choice, $male_choice, $type, $reviewed) = @_;
    return $stock->add_parents({ female => $female_choice, male => $male_choice }, $type, $reviewed);
}

is(save_pair($model, { name => $male->uniquename }, { id => $replacement->stock_id }, 'biparental'),
    undef, 'save a pair using the exact uniquename ahead of its synonym matches');
is($child_links->count, 2, 'both links are stored together');
my $female_link = $child_links->find({ type_id => $female_type });
my $male_link = $child_links->find({ type_id => $male_type });
is($female_link->subject_id, $male->stock_id, 'exact uniquename chooses the female');
is($female_link->value, 'biparental', 'the female link stores the cross type');
is($male_link->value, undef, 'the male link stores no cross type');

my @suggestions = CXGN::Stock->parent_candidates($schema, 'female', $male->uniquename, 1)->all;
is($suggestions[0]->stock_id, $male->stock_id, 'autocomplete ranks the exact uniquename first');
ok(grep($_->stock_id == $female->stock_id, @suggestions), 'a competing synonym is selectable');
like(save_pair($other, { name => 'paired_parents_shared_synonym' }, {}, 'open'),
    qr/Select the specific female parent/, 'a shared synonym requires a distinct selection');
is(save_pair($other, { name => 'paired_parents_shared_synonym', id => $replacement->stock_id }, {}, 'open'),
    undef, 'a selected ID resolves a shared synonym');
is($other_links->find({ type_id => $female_type })->subject_id, $replacement->stock_id,
    'the saved relationship uses the selected ID');

like(save_pair($model, { id => $female->stock_id }, { id => $replacement->stock_id }, 'biparental'),
    qr/Confirm replacement/, 'changing a saved parent requires confirmation');
is($female_link->discard_changes->subject_id, $male->stock_id, 'the original parent remains after refusal');
like(save_pair($model, { id => $female->stock_id }, { id => $replacement->stock_id }, 'biparental',
        { female => $cross->stock_id }),
    qr/saved parents changed/, 'confirmation of a different saved parent is stale');
is(save_pair($model, { name => 'paired_parents_unique_synonym' }, { id => $replacement->stock_id }, 'biparental',
        { female => $male->stock_id }),
    undef, 'a unique synonym resolves and a reviewed parent can be replaced');
is($female_link->discard_changes->subject_id, $female->stock_id, 'the reviewed parent is replaced');

my $ancestor = CXGN::Stock->new(schema => $schema, stock_id => $replacement->stock_id);
like(save_pair($ancestor, { id => $cross->stock_id }, { id => $child->stock_id }, 'biparental'),
    qr/descends from .* and cannot be its parent/, 'the pair is refused when its second link would create a cycle');
is($links->search({ object_id => $replacement->stock_id })->count, 0, 'neither link is stored after cycle refusal');
like(save_pair($ancestor, { id => $female->stock_id }, { id => $cross->stock_id }, 'biparental'),
    qr/eligible male parent/, 'a cross is ineligible as a new male parent');
like(save_pair($ancestor, { id => $population->stock_id }, {}, 'open'),
    qr/eligible female parent/, 'a population is ineligible as a new female parent');
is(save_pair($ancestor, { id => $cross->stock_id }, {}, 'open'),
    undef, 'a cross is eligible as an open-pollinated female parent');

# A transformant stores the plant material as its female parent and the
# vector construct as its male parent, with no cross type.
my ($construct, $other_construct) = map { stock_row($_, 'vector_construct') } qw(construct other_construct);
my $transformant_row = stock_row('transformant');
$links->create({ object_id => $transformant_row->stock_id, subject_id => $female->stock_id, type_id => $female_type });
$links->create({ object_id => $transformant_row->stock_id, subject_id => $construct->stock_id, type_id => $male_type });
my $transformant = CXGN::Stock->new(schema => $schema, stock_id => $transformant_row->stock_id);
ok(grep($_->stock_id == $other_construct->stock_id,
        CXGN::Stock->parent_candidates($schema, 'male', 'paired_parents_fixture_other_construct', 1)->all),
    'autocomplete offers a vector construct as the male parent');
ok(!CXGN::Stock->parent_candidates($schema, 'female', 'paired_parents_fixture_other_construct', 1)->count,
    'autocomplete offers no vector construct as the female parent');
is(save_pair($transformant, { id => $female->stock_id }, { id => $other_construct->stock_id }, '',
        { male => $construct->stock_id }),
    undef, 'the vector construct of a transformant can be replaced');
is($links->search({ object_id => $transformant_row->stock_id, type_id => $male_type })->single->subject_id,
    $other_construct->stock_id, 'the new vector construct is the male parent');
like(save_pair($transformant, { id => $construct->stock_id }, { id => $other_construct->stock_id }, '',
        { female => $female->stock_id }),
    qr/eligible female parent/, 'a vector construct is ineligible as a new female parent');

my $legacy_child = stock_row('legacy_child');
my $legacy = CXGN::Stock->new(schema => $schema, stock_id => $legacy_child->stock_id);
$links->create({
    object_id => $legacy_child->stock_id, subject_id => $population->stock_id, type_id => $female_type,
});
my $legacy_male = $links->create({
    object_id => $legacy_child->stock_id, subject_id => $male->stock_id, type_id => $male_type,
    value => 'biparental',
});
my $legacy_female = $legacy->paired_parent_links->search({ 'me.type_id' => $female_type })->single;
is($legacy_female->subject->uniquename, $population->uniquename, 'a historical population parent is readable');
is(save_pair($legacy, { id => $population->stock_id }, { id => $male->stock_id }, 'biparental'),
    undef, 'a historical population parent can be kept');
is($legacy_female->discard_changes->value, 'biparental', 'saving the pair keeps its old type on the female link');
is($legacy_male->discard_changes->value, undef, 'saving the pair clears the legacy male type');

undef $txn;
done_testing();
