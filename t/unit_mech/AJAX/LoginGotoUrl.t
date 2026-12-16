use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use HTML::Entities qw(decode_entities);
use JSON;
use URI;

my $f = SGN::Test::Fixture->new();
my $base = 'http://localhost:3010';

# The login page keeps goto_url in an escaped HTML attribute, and only a path on this site.
my @page = (
    [ '/breeders/trials?x=1&y=2', '/breeders/trials?x=1&y=2' ],
    [ q{/a'b"c<d>},               q{/a'b"c<d>} ],
    [ 'https://example.org/',     '/' ],
    [ '//example.org/',           '/' ],
);
for my $case (@page) {
    my ($goto, $expected) = @$case;
    my $mech = Test::WWW::Mechanize->new;
    my $uri = URI->new("$base/user/login");
    $uri->query_form(goto_url => $goto);
    $mech->get_ok($uri, "login page with goto_url $goto");
    my ($attribute) = $mech->content =~ m{data-goto-url="([^"]*)"};
    ok(defined $attribute, "goto_url attribute on the login page for $goto");
    is(decode_entities($attribute // ''), $expected, "goto_url on the login page for $goto");
    unlike($mech->content, qr{\Q$goto\E}, "goto_url $goto is not in the page unescaped") if $goto =~ m{["<]};
}

# The login request returns only a path on this site.
my @login = (
    [ '/breeders/trials',     '/breeders/trials' ],
    [ 'https://example.org/', '/' ],
    [ '//example.org/',       '/' ],
    [ 'javascript:alert(1)',  '/' ],
);
for my $case (@login) {
    my ($goto, $expected) = @$case;
    my $mech = Test::WWW::Mechanize->new;
    $mech->post_ok("$base/ajax/user/login", [ username => 'janedoe', password => 'secretpw', goto_url => $goto ]);
    my $response = decode_json($mech->content);
    is($response->{message}, 'Login successful', "login with goto_url $goto");
    is($response->{goto_url}, $expected, "goto_url after login for $goto");
}

# goto_url "/" goes back to the page the login came from, as a path on this site.
my @referer = (
    [ "$base/breeders/trials?x=1",   '/breeders/trials?x=1' ],
    [ 'https://example.org/somewhere', '/somewhere' ],
);
for my $case (@referer) {
    my ($referer, $expected) = @$case;
    my $mech = Test::WWW::Mechanize->new;
    $mech->add_header(Referer => $referer);
    $mech->post_ok("$base/ajax/user/login", [ username => 'janedoe', password => 'secretpw', goto_url => '/' ]);
    my $response = decode_json($mech->content);
    is($response->{goto_url}, $expected, "goto_url after login from $referer");
}

done_testing();
