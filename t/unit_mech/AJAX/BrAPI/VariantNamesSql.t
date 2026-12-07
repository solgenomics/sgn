
=head1 NAME

t/unit_mech/AJAX/BrAPI/VariantNamesSql.t - variant names from the request are data, not SQL

=head1 DESCRIPTION

CXGN::Marker::SearchBrAPI::search put the requested variant names into
the SQL text. A quote in a variant name must not break the query: the
BrAPI v2 variant routes answer with an empty result.

=cut

use strict;
use warnings;
use Test::More;
use Catalyst::Test 'SGN';
use JSON::PP qw(decode_json);
use Test::WWW::Mechanize;
use URI;
use URI::Escape qw(uri_escape);

my (undef, $context) = ctx_request('/');
ok($context, 'fixture provides a Catalyst context') or BAIL_OUT('No fixture context');
my ($database) = $context->dbic_schema('Bio::Chado::Schema', undef)->storage->dbh
    ->selectrow_array('SELECT current_database()');
BAIL_OUT('Refusing a non-fixture database')
    unless defined($database) && $database =~ /\Atest_db_[0-9_]+\z/;
my $server = $ENV{SGN_TEST_SERVER} || 'http://localhost:3010';
BAIL_OUT('Refusing HTTP requests outside the disposable fixture')
    unless URI->new($server)->host =~ /\A(?:localhost|127\.0\.0\.1|test_breedbase)\z/;

my $browser = Test::WWW::Mechanize->new(autocheck => 0);
$browser->post("$server/ajax/user/login", { username => 'janedoe', password => 'secretpw' });
my $login = eval { decode_json($browser->content) } || {};
ok($browser->status == 200 && !$login->{error}, 'fixture user signs in') or BAIL_OUT('Fixture login failed');

my $quote = q{x'};
for my $path ('/brapi/v2/variants?variantSetDbId=1p1&variantDbId=' . uri_escape($quote),
              '/brapi/v2/variantsets/1p1/variants?variantDbId=' . uri_escape($quote)) {
    $browser->get("$server$path");
    is($browser->status, 200, "$path answers");
    my $body = eval { decode_json($browser->content) };
    ok($body && ref($body->{result}) eq 'HASH', "$path returns a BrAPI result") or diag substr($browser->content, 0, 300);
    is_deeply($body && $body->{result}{data}, [], "$path finds no variants");
}

done_testing();
