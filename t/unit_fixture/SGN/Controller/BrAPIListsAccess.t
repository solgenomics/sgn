# Tests the 'lists' access resource on the BrAPI v2 list calls
# (db patch AddListsAccessResource): signed-in users read lists and change
# their own lists, but cannot change or create lists for someone else.

use strict;
use warnings;

use lib 't/lib';

use Test::More;
use Test::WWW::Mechanize;
use SGN::Test::Fixture;
use DBI;
use JSON;
use CXGN::List;

my $f = SGN::Test::Fixture->new();
my $server = 'http://localhost:3010';

my $dsn = 'dbi:Pg:database='.$f->config->{dbname}.";host=".$f->config->{dbhost}.";port=5432";
my $dbh = DBI->connect($dsn, $f->config->{dbuser}, $f->config->{dbpass}, { AutoCommit => 1, RaiseError => 1, PrintError => 0 });

# later fixture tests depend on the ids the database hands out, so the
# sequences used by the rows created here are put back at the end
my @sequences = qw(
    sgn_people.list_list_id_seq
    sgn_people.list_item_list_item_id_seq
    sgn_people.listprop_listprop_id_seq
);
my %sequence_values = map { $_ => [ $dbh->selectrow_array("SELECT last_value, is_called FROM $_") ] } @sequences;

my ($janedoe_id) = $dbh->selectrow_array("SELECT sp_person_id FROM sgn_people.sp_person WHERE username = 'janedoe'");
my ($johndoe_id) = $dbh->selectrow_array("SELECT sp_person_id FROM sgn_people.sp_person WHERE username = 'johndoe'");
ok($janedoe_id && $johndoe_id, 'fixture has janedoe and johndoe');

my ($resource_id) = $dbh->selectrow_array("SELECT sp_resource_id FROM sgn_people.sp_resource WHERE name = 'lists'");
ok($resource_id, "the 'lists' access resource exists");

my $johns_list_id = CXGN::List::create_list($dbh, 'brapi lists access: johndoe list', 'owned by johndoe', $johndoe_id);
ok($johns_list_id, 'created a list owned by johndoe');
CXGN::List->new({ dbh => $dbh, list_id => $johns_list_id })->type('accessions');

my $mech = Test::WWW::Mechanize->new(autocheck => 0);
$mech->post("$server/brapi/v2/token", [ username => 'janedoe', password => 'secretpw', grant_type => 'password' ]);
my $access_token = eval { decode_json($mech->content())->{access_token} };
ok($access_token, 'janedoe gets a BrAPI token') or BAIL_OUT('No BrAPI token for janedoe');
$mech->default_header('Content-Type' => 'application/json');
$mech->default_header('Authorization' => "Bearer $access_token");

sub request_status {
    my ($method, $path, $body) = @_;
    my $request = HTTP::Request->new($method => "$server$path");
    $request->content(encode_json($body)) if defined $body;
    $mech->request($request);
    return $mech->status();
}

## read

is(request_status('GET', '/brapi/v2/lists'), 200, 'janedoe can list lists');

## janedoe's own list

is(request_status('POST', '/brapi/v2/lists', [ { listName => 'brapi lists access: janedoe list', listType => 'germplasm', data => [ 'test_accession1' ] } ]), 200, 'janedoe can create a list for herself');
my ($janes_list_id) = $dbh->selectrow_array("SELECT list_id FROM sgn_people.list WHERE name = ? AND owner = ?", undef, 'brapi lists access: janedoe list', $janedoe_id);
ok($janes_list_id, 'the new list belongs to janedoe');
is(request_status('GET', "/brapi/v2/lists/$janes_list_id"), 200, 'janedoe can read her list');
is(request_status('PUT', "/brapi/v2/lists/$janes_list_id", { listName => 'brapi lists access: janedoe list, renamed', listType => 'germplasm' }), 200, 'janedoe can update her list');
is(request_status('POST', "/brapi/v2/lists/$janes_list_id/items", [ 'test_accession2' ]), 200, 'janedoe can add items to her list');

## someone else's list

is(request_status('PUT', "/brapi/v2/lists/$johns_list_id", { listName => 'renamed by janedoe', listType => 'germplasm' }), 403, "janedoe cannot update johndoe's list");
is(request_status('POST', "/brapi/v2/lists/$johns_list_id/items", [ 'test_accession2' ]), 403, "janedoe cannot add items to johndoe's list");
is(request_status('POST', "/brapi/v2/lists/$johns_list_id/data", [ 'test_accession2' ]), 403, "janedoe cannot add data to johndoe's list");
my ($johns_list_name, $johns_item_count) = $dbh->selectrow_array("SELECT name, (SELECT count(*) FROM sgn_people.list_item WHERE list_id = list.list_id) FROM sgn_people.list WHERE list_id = ?", undef, $johns_list_id);
is($johns_list_name, 'brapi lists access: johndoe list', "johndoe's list keeps its name");
is($johns_item_count, 0, "johndoe's list gets no items");

is(request_status('POST', '/brapi/v2/lists', [ { listName => 'brapi lists access: created for johndoe', listType => 'germplasm', listOwnerPersonDbId => "$johndoe_id", data => [ 'test_accession1' ] } ]), 403, 'janedoe cannot create a list owned by johndoe');
my ($created_for_john) = $dbh->selectrow_array("SELECT count(*) FROM sgn_people.list WHERE name = ?", undef, 'brapi lists access: created for johndoe');
is($created_for_john, 0, 'no list was created for johndoe');

is(request_status('PUT', '/brapi/v2/lists/999999999', { listName => 'no such list', listType => 'germplasm' }), 403, 'updating a list that does not exist is refused');

## clean up: list_item rows go with their list (ON DELETE CASCADE), listprop rows do not

foreach my $list_id (grep { defined } $janes_list_id, $johns_list_id) {
    $dbh->do("DELETE FROM sgn_people.listprop WHERE list_id = ?", undef, $list_id);
    $dbh->do("DELETE FROM sgn_people.list WHERE list_id = ?", undef, $list_id);
}
$f->clean_up_db();

foreach my $sequence (@sequences) {
    $dbh->do("SELECT setval(?, ?, ?)", undef, $sequence, @{$sequence_values{$sequence}});
}

done_testing();
