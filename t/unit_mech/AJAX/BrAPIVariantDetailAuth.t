
=head1 NAME

t/unit_mech/AJAX/BrAPIVariantDetailAuth.t - BrAPI variant detail requires a login when the site does

=cut

use strict; use warnings;
use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;

my $f = SGN::Test::Fixture->new();   # fixture has brapi_require_login 1
my $server = 'http://localhost:3010';
my $m = Test::WWW::Mechanize->new(autocheck => 0);

$m->get("$server/brapi/v2/variants/1");
is($m->status, 401, 'an anonymous variant detail request is refused when login is required');

done_testing();
