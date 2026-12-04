use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use Test::More;
use Test::WWW::Mechanize;
use JSON;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $fixture_stock = $schema->resultset('Stock::Stock')->find({ uniquename => 'test_accession1' });
my $accession_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'accession', 'stock_type')->cvterm_id();
my $name = 'pedigree_graph_cycle_' . $$;
my $stock = $schema->resultset('Stock::Stock')->create({
    organism_id => $fixture_stock->organism_id(),
    name => $name,
    uniquename => $name,
    type_id => $accession_type,
});
my $stock_id = $stock->stock_id();
my @links;
END {
    $_->delete() for reverse @links;
    $stock->delete() if $stock;
}

for my $role ('female_parent', 'male_parent') {
    my $type = SGN::Model::Cvterm->get_cvterm_row($schema, $role, 'stock_relationship')->cvterm_id();
    push @links, $schema->resultset('Stock::StockRelationship')->create({
        object_id => $stock_id, subject_id => $stock_id, type_id => $type,
    });
}

my $mech = Test::WWW::Mechanize->new(timeout => 10, autocheck => 0);
$mech->get("http://localhost:3010/ajax/pedigrees/get_full?stock_id=$stock_id");
ok($mech->success, 'the cyclic pedigree request answers before the timeout');
my $graph = eval { decode_json($mech->content) };
is(ref($graph), 'ARRAY', 'the response is a graph');
is_deeply(ref($graph) eq 'ARRAY' ? [map { $_->{id} } @$graph] : [], [$stock_id],
    'the cyclic stock appears exactly once');
is($schema->resultset('Stock::StockRelationship')->search({ object_id => $stock_id })->count(), 2,
    'reading the graph preserves both parent links');

$_->delete() for reverse @links;
@links = ();

$mech->post('http://localhost:3010/ajax/pedigrees/get_relationships', [stock_id => $stock_id]);
my $relationships = eval { decode_json($mech->content) };
is_deeply(ref($relationships) eq 'ARRAY' ? [map { $_->{id} } @$relationships] : [], [$stock_id],
    'get_relationships returns a valid stock');

my $missing_id = 1;
$missing_id++ while $schema->resultset('Stock::Stock')->find({ stock_id => $missing_id });
for my $id ('', 'missing', $missing_id) {
    $mech->get("http://localhost:3010/ajax/pedigrees/get_full?stock_id=$id");
    my $result = eval { decode_json($mech->content) };
    ok($mech->success && ref($result) eq 'HASH' && $result->{error}, "get_full reports an invalid or missing stock ($id)");
    $mech->post('http://localhost:3010/ajax/pedigrees/get_relationships', [stock_id => $id]);
    $result = eval { decode_json($mech->content) };
    ok($mech->success && ref($result) eq 'HASH' && $result->{error}, "get_relationships reports an invalid or missing stock ($id)");
}

$stock->delete();
undef $stock;
$f->clean_up_db();
done_testing();
