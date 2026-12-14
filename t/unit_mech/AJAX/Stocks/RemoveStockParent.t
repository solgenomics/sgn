use strict;
use warnings;

use lib 't/lib';
use JSON;
use SGN::Model::Cvterm;
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $parent = $schema->resultset('Stock::Stock')->find({ uniquename => 'test_accession1' });
my $accession_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'accession', 'stock_type')->cvterm_id;
my %types = map { $_ => SGN::Model::Cvterm->get_cvterm_row($schema, $_.'_parent', 'stock_relationship')->cvterm_id } qw(female male);
my $child = $schema->resultset('Stock::Stock')->create({
    name => 'remove_stock_parent_test_child', uniquename => 'remove_stock_parent_test_child',
    organism_id => $parent->organism_id, type_id => $accession_type,
});
my $rels = $schema->resultset('Stock::StockRelationship');
for my $role (qw(female male)) {
    $rels->create({ object_id => $child->stock_id, subject_id => $parent->stock_id, type_id => $types{$role} });
}

my $mech = Test::WWW::Mechanize->new;
$mech->post_ok('http://localhost:3010/brapi/v1/token', [username => 'janedoe', password => 'secretpw', grant_type => 'password']);
my $url = 'http://localhost:3010/ajax/stock/parent/remove';
my @ids = (stock_id => $child->stock_id, parent_id => $parent->stock_id);
$mech->get_ok('http://localhost:3010/ajax/stock/parents?stock_id='.$child->stock_id);
my $list = decode_json($mech->content);
is_deeply([sort map { $_->{parent_type} } @{$list->{relationships} || []}], [qw(female male)], 'parent list identifies both roles');
$mech->post_ok($url, [@ids]);
like(decode_json($mech->content)->{error}, qr/more than one role/, 'legacy request refuses an ambiguous parent');
is($rels->search({ object_id => $child->stock_id })->count, 2, 'ambiguous request preserves both links');
$mech->post_ok($url, [@ids, parent_type => 'male']);
is_deeply(decode_json($mech->content), { success => 1 }, 'selected male role is removed');
is($rels->search({ object_id => $child->stock_id, subject_id => $parent->stock_id, type_id => $types{female} })->count, 1, 'female role survives');
is($rels->search({ object_id => $child->stock_id, subject_id => $parent->stock_id, type_id => $types{male} })->count, 0, 'male role is gone');
$mech->post_ok($url, [@ids, parent_type => 'other']);
like(decode_json($mech->content)->{error}, qr/female or male/, 'invalid role is rejected');
$mech->post_ok($url, [@ids]);
is_deeply(decode_json($mech->content), { success => 1 }, 'legacy request removes a unique parent link');
is($rels->search({ object_id => $child->stock_id })->count, 0, 'no links remain');

$rels->search({ object_id => $child->stock_id })->delete;
$child->delete;
$f->clean_up_db;
done_testing();
