use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use Test::More;
use Test::WWW::Mechanize;
use LWP::UserAgent;
use JSON;

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema;
my $stocks = $schema->resultset('Stock::Stock');
my $relationships = $schema->resultset('Stock::StockRelationship');
my $seed = $stocks->find({uniquename => 'test_accession1'});
my $accession_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'accession', 'stock_type')->cvterm_id;
my %parent_type = map {
    $_ => SGN::Model::Cvterm->get_cvterm_row($schema, $_ . '_parent', 'stock_relationship')->cvterm_id
} qw(female male);
my @created;

sub make_stock {
    my ($name) = @_;
    my $stock = $stocks->create({
        name => $name, uniquename => $name, type_id => $accession_type,
        organism_id => $seed->organism_id,
    });
    push @created, $stock;
    return $stock;
}

my $female = make_stock('brapi_parent_female');
my $male = make_stock('brapi_parent_male');
my $new_female = make_stock('brapi_parent_new_female');
my $new_male = make_stock('brapi_parent_new_male');
my $child = make_stock('brapi_parent_child');
my $descendant = make_stock('brapi_parent_descendant');
for my $role (qw(female male)) {
    my $parent = $role eq 'female' ? $female : $male;
    $relationships->create({
        object_id => $child->stock_id, subject_id => $parent->stock_id,
        type_id => $parent_type{$role}, value => $role eq 'female' ? 'biparental' : undef,
    });
}
$relationships->create({
    object_id => $descendant->stock_id, subject_id => $child->stock_id,
    type_id => $parent_type{female}, value => 'biparental',
});

my $mech = Test::WWW::Mechanize->new;
$mech->post_ok('http://localhost:3010/brapi/v2/token', [
    username => 'janedoe', password => 'secretpw', grant_type => 'password'
]);
my $token = decode_json($mech->content)->{access_token};
my $ua = LWP::UserAgent->new;
$ua->default_header('Authorization' => 'Bearer ' . $token);
$ua->default_header('Content-Type' => 'application/json');
my $url = 'http://localhost:3010/brapi/v2/germplasm';
my %payload = (
    germplasmName => $child->uniquename,
    species => $seed->organism->species,
    additionalInfo => {},
);

sub check_error {
    my ($response, $name, $description) = @_;
    isnt($response->code, 500, "$description does not return HTTP 500");
    my $body = eval { decode_json($response->decoded_content) };
    ok($body && ref($body->{metadata}{status}) eq 'ARRAY', "$description returns BrAPI JSON");
    my @errors = $body ? grep { ($_->{messageType} || '') eq 'ERROR' } @{$body->{metadata}{status} || []} : ();
    ok(@errors, "$description returns a BrAPI error");
    like(join(' ', map { $_->{message} } @errors), qr/\Q$name\E/i, "$description identifies the parent");
    unlike(join(' ', map { $_->{message} } @errors), qr/DBD::|SQLSTATE|DBIx::Class/i, "$description hides database details");
}

sub parent_snapshot {
    return [map {
        [$_->type_id, $_->subject_id, $_->value]
    } $relationships->search({
        object_id => $child->stock_id,
        type_id => {-in => [$parent_type{female}, $parent_type{male}]},
    }, {order_by => 'type_id'})->all];
}

my $before = parent_snapshot();
my $response;
$payload{pedigree} = $new_female->uniquename . '/brapi_unknown_male';
$response = $ua->put($url . '/' . $child->stock_id, Content => encode_json(\%payload));
check_error($response, 'brapi_unknown_male', 'PUT with unknown male');
is_deeply(parent_snapshot(), $before, 'unknown male leaves both existing parents unchanged');

$payload{pedigree} = $descendant->uniquename . '/' . $male->uniquename;
$response = $ua->put($url . '/' . $child->stock_id, Content => encode_json(\%payload));
check_error($response, $descendant->uniquename, 'PUT with a cycle');
is_deeply(parent_snapshot(), $before, 'cycle leaves both existing parents unchanged');

$payload{pedigree} = $new_female->uniquename . '/' . $new_male->uniquename;
$response = $ua->put($url . '/' . $child->stock_id, Content => encode_json(\%payload));
ok($response->is_success, 'PUT with valid parents succeeds') or diag($response->status_line . ' ' . $response->decoded_content);
my $female_link = $relationships->find({object_id => $child->stock_id, type_id => $parent_type{female}});
my $male_link = $relationships->find({object_id => $child->stock_id, type_id => $parent_type{male}});
is($female_link && $female_link->subject_id, $new_female->stock_id, 'PUT replaces the female parent');
is($male_link && $male_link->subject_id, $new_male->stock_id, 'PUT replaces the male parent');

# GET returns "NA" for a missing parent; sending it back must not be refused or change the links.
my $after_valid = parent_snapshot();
for my $pedigree ('NA/NA', $new_female->uniquename . '/NA') {
    $payload{pedigree} = $pedigree;
    $response = $ua->put($url . '/' . $child->stock_id, Content => encode_json(\%payload));
    ok($response->is_success, "PUT with pedigree $pedigree succeeds") or diag($response->status_line . ' ' . $response->decoded_content);
    is_deeply(parent_snapshot(), $after_valid, "PUT with pedigree $pedigree keeps the saved parents");
}

my @ids = map { $_->stock_id } @created;
$fixture->phenome_schema->resultset('StockOwner')->search({stock_id => {-in => \@ids}})->delete;
$relationships->search({-or => [object_id => {-in => \@ids}, subject_id => {-in => \@ids}]})->delete;
$_->delete for reverse @created;
$fixture->clean_up_db;
done_testing();
