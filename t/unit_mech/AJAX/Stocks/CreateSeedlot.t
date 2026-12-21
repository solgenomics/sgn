use strict;
use warnings;

use lib 't/lib';
use JSON::XS qw(decode_json);
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use URI;

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema();
my $mech = Test::WWW::Mechanize->new();
my $base = 'http://localhost:3010';

$mech->post_ok("$base/ajax/user/login", {
    username => 'janedoe',
    password => 'secretpw',
    goto_url => '/breeders/seedlots/',
}, 'log in as curator');

my $name = "create-seedlot-test-$$";
my $program = $schema->resultset('Project::Project')->find({ name => 'test' });
my $create = URI->new("$base/ajax/breeders/seedlot-create");
$create->query_form(
    seedlot_name => $name,
    seedlot_material_type => 'seed',
    seedlot_location => 'test_location',
    seedlot_box_name => 'test box',
    seedlot_accession_uniquename => 'test_accession1',
    seedlot_amount => 15,
    seedlot_weight => 2.5,
    seedlot_timestamp => '2026-01-15 10:00:00',
    seedlot_breeding_program_id => $program->project_id(),
);
$mech->get_ok($create->as_string(), 'create one seedlot through the form endpoint');
my $created = decode_json($mech->content());
is($created->{success}, 1, 'creation succeeded');

my $stock = $schema->resultset('Stock::Stock')->find({ uniquename => $name });
ok($stock, 'the seedlot was stored');
if ($stock) {
    is($created->{seedlot_id}, $stock->stock_id(), 'response identifies the stored seedlot');
    if ($created->{seedlot_id}) {
        $mech->get_ok("$base/ajax/breeders/seedlot/$created->{seedlot_id}", 'read the returned seedlot');
        my $details = decode_json($mech->content());
        is($details->{uniquename}, $name, 'returned identifier resolves to the requested lot');
        is($details->{current_count}, 15, 'initial count is recorded');
        is($details->{current_weight}, 2.5, 'initial weight is recorded');
    }
    $mech->get_ok("$base/ajax/breeders/seedlot/" . $stock->stock_id() . '/delete', 'clean up the test lot');
    is(decode_json($mech->content())->{success}, 1, 'test lot was deleted');
}

done_testing();
