use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use Test::More;
use Test::WWW::Mechanize;
use JSON;

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema();
my $stocks = $schema->resultset('Stock::Stock');
my $female = $stocks->find({ uniquename => 'test_accession1' });
my $male = $stocks->find({ uniquename => 'test_accession2' });
my $accession_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'accession', 'stock_type')->cvterm_id();
my $name = 'add_stock_parents_http_child_' . $$;
my $child = $stocks->create({
    name => $name,
    uniquename => $name,
    organism_id => $female->organism_id(),
    type_id => $accession_type,
});
my $relationships = $schema->resultset('Stock::StockRelationship')->search({ object_id => $child->stock_id() });
my $url = 'http://localhost:3010/ajax/stock/add_stock_parents';
my @params = (
    stock_id => $child->stock_id(),
    female_parent => $female->uniquename(), female_parent_id => $female->stock_id(),
    male_parent => $male->uniquename(), male_parent_id => $male->stock_id(),
    cross_type => 'biparental',
);
my $mech = Test::WWW::Mechanize->new(autocheck => 0);

for my $role (qw(female male)) {
    my $lookup = "http://localhost:3010/ajax/stock/pedigree_parent_autocomplete?parent_type=$role&term=";
    for my $short ('t', '+t+', '++') {
        $mech->get_ok($lookup . $short);
        is_deeply(decode_json($mech->content()), [], "$role lookup ignores '$short'");
    }
    $mech->get_ok($lookup . 'te');
    my $matches = decode_json($mech->content());
    ok(@$matches && @$matches <= 20, "$role lookup returns bounded suggestions for two letters");
}

$mech->post($url, \@params);
my $response = eval { decode_json($mech->content()) } || {};
is($response->{error}, 'Log in as a curator or submitter to save parents.', 'anonymous POST is refused');
is($relationships->count(), 0, 'anonymous request stores no parent');

$mech->post('http://localhost:3010/ajax/user/login', { username => 'freddy', password => 'atgc' });
$response = eval { decode_json($mech->content()) } || {};
is($response->{message}, 'Login successful', 'fixture user signs in');
$mech->post($url, \@params);
$response = eval { decode_json($mech->content()) } || {};
is($response->{error}, 'Log in as a curator or submitter to save parents.', 'ordinary user POST is refused');
is($relationships->count(), 0, 'ordinary user request stores no parent');

my $curator = Test::WWW::Mechanize->new(autocheck => 0);
$curator->post('http://localhost:3010/brapi/v1/token', [ username => 'janedoe', password => 'secretpw', grant_type => 'password' ]);
$response = eval { decode_json($curator->content()) } || {};
is($response->{metadata}{status}[2]{message}, 'Login Successfull', 'fixture curator signs in');
$curator->get($url . '?stock_id=' . $child->stock_id());
$response = eval { decode_json($curator->content()) } || {};
is($response->{error}, 'Use POST to save parents.', 'GET is refused');
is($relationships->count(), 0, 'GET stores no parent');

$curator->post($url, \@params);
$response = eval { decode_json($curator->content()) } || {};
is_deeply($response, { success => 1 }, 'curator saves the pair with POST');
my $female_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'female_parent', 'stock_relationship')->cvterm_id();
my $male_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'male_parent', 'stock_relationship')->cvterm_id();
is($relationships->search({ subject_id => $female->stock_id(), type_id => $female_type, value => 'biparental' })->count(), 1, 'female link stores the cross type');
is($relationships->search({ subject_id => $male->stock_id(), type_id => $male_type, value => undef })->count(), 1, 'male link stores no cross type');
is($relationships->count(), 2, 'the request stores both links');

$relationships->delete();
$child->delete();
$fixture->clean_up_db();
done_testing();
