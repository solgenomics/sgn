=head1 NAME

t/unit_mech/AJAX/Onto_compose_trait.t - access control and escaping of /ajax/onto/store_composed_term

=head1 DESCRIPTION

/ajax/onto/store_composed_term stored composed cvterms for any request, signed
in or not, and echoed the stored names into its HTML answer. It must now refuse
anyone who is not a signed-in curator before it reads the request, and
html-escape the stored names in the success message.

=cut

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;

use Data::Dumper;
use JSON;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();

my $url = 'http://localhost:3010/ajax/onto/store_composed_term';

# Component cvterms that the fixture does not already combine into a composed
# trait (see t/unit_fixture/CXGN/Onto.t). Each request below uses its own set,
# since a set that is already composed is skipped.
my $plain_name = 'onto compose test trait';
my $plain_components = '76555,77526';
my $evil_name = 'leaf <img src=x onerror=alert(1)> length';
my $evil_components = '70775,77526';

sub term_exists {
    my $name = shift;
    return $schema->resultset('Cv::Cvterm')->search({ name => $name })->count();
}

ok(!term_exists($plain_name), 'the test term is not in the database yet');

# Anonymous: refused, and refused before the request body is read. The body is
# deliberately invalid JSON, so reaching decode_json would answer with a 500.
my $anon = Test::WWW::Mechanize->new(autocheck => 0);
$anon->post($url, [ new_trait_names => 'not valid json', type => 'trait' ]);
is($anon->status, 200, 'an anonymous request is answered');
my $response = decode_json $anon->content;
is($response->{error}, 'You must be logged in to compose terms.', 'an anonymous request is refused');
ok(!exists $response->{success}, 'an anonymous request gets no success message');

$anon->post($url, [ new_trait_names => encode_json({ $plain_name => $plain_components }), type => 'trait' ]);
$response = decode_json $anon->content;
is($response->{error}, 'You must be logged in to compose terms.', 'an anonymous request with a valid body is refused');
ok(!term_exists($plain_name), 'an anonymous request stores nothing');

# Signed in without the curator role (johndoe is a submitter): refused, also
# before the request body is read.
my $john = Test::WWW::Mechanize->new(autocheck => 0);
$john->post_ok('http://localhost:3010/brapi/v1/token', [ "username"=> "johndoe", "password"=> "secretpw", "grant_type"=> "password" ], 'login as johndoe');
$response = decode_json $john->content;
is($response->{'userDisplayName'}, 'John Doe', 'check johndoe login name');

$john->post($url, [ new_trait_names => 'not valid json', type => 'trait' ]);
is($john->status, 200, 'a non-curator request is answered');
$response = decode_json $john->content;
is($response->{error}, 'You have insufficient privileges to compose terms.', 'a non-curator is refused');
ok(!exists $response->{success}, 'a non-curator gets no success message');

$john->post($url, [ new_trait_names => encode_json({ $plain_name => $plain_components }), type => 'trait' ]);
$response = decode_json $john->content;
is($response->{error}, 'You have insufficient privileges to compose terms.', 'a non-curator with a valid body is refused');
ok(!term_exists($plain_name), 'a non-curator stores nothing');

# Curator (janedoe): the composed term is stored.
my $mech = Test::WWW::Mechanize->new;
$mech->post_ok('http://localhost:3010/brapi/v1/token', [ "username"=> "janedoe", "password"=> "secretpw", "grant_type"=> "password" ], 'login with brapi call');
$response = decode_json $mech->content;
is($response->{'userDisplayName'}, 'Jane Doe', 'check login name');

$mech->post_ok($url, [ new_trait_names => encode_json({ $plain_name => $plain_components }), type => 'trait' ], 'curator composes a term');
$response = decode_json $mech->content;
ok(!$response->{error}, 'a curator is not refused') or diag Dumper $response;
like($response->{success}, qr/Saved new trait/, 'the curator gets the saved-trait message');
ok(term_exists($plain_name), 'the composed term is stored');

# The stored names are html-escaped in the success message.
$mech->post_ok($url, [ new_trait_names => encode_json({ $evil_name => $evil_components }), type => 'trait' ], 'curator composes a term with markup in its name');
$response = decode_json $mech->content;
ok(!$response->{error}, 'the term with markup in its name is accepted') or diag Dumper $response;
ok(term_exists($evil_name), 'the term with markup in its name is stored');
unlike($response->{success}, qr/<img src=x onerror/, 'the raw markup is not in the message');
like($response->{success}, qr/&lt;img src=x onerror=alert\(1\)&gt;/, 'the name is html-escaped in the message');

$f->clean_up_db();

done_testing();
