use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use SGN::Test::WWW::Mechanize skip_cgi => 1;
use Test::More;

my $f = SGN::Test::Fixture->new();
my $mech = SGN::Test::WWW::Mechanize->new;
$mech->requests_redirectable([]);

$mech->get('/stock/cross/generate');
is($mech->status, 404, 'GET legacy cross generator returns 404');
$mech->post('/stock/cross/generate', []);
is($mech->status, 404, 'POST legacy cross generator returns 404');
# Without its own action, /stock/cross/new falls to the generic /stock/<id>/new
# route; on master it already failed because its template was removed.
$mech->get('/stock/cross/new');
isnt($mech->status, 200, 'the legacy cross form does not render');

done_testing();
