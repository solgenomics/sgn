# The "Upload Grafts" button on Manage Accessions follows show_grafting_interface.
# The test configuration does not turn it on, so the button must never be shown.
# The page is requested several times: the old condition changed between calls.

use strict;
use warnings;

use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use SGN::Test::WWW::Mechanize skip_cgi => 1;

my $f = SGN::Test::Fixture->new();
my $mech = SGN::Test::WWW::Mechanize->new;

ok(!$f->config->{show_grafting_interface}, 'grafting interface is off in the test configuration');

$mech->post_ok('http://localhost:3010/ajax/user/login', [ username => 'janedoe', password => 'secretpw' ]);

for my $request (1 .. 4) {
    $mech->get_ok('http://localhost:3010/breeders/accessions', "Manage Accessions page, request $request");
    $mech->content_contains('upload_rename_accessions_link', "page is complete, request $request");
    $mech->content_lacks('upload_grafts_link', "no Upload Grafts button, request $request");
}

done_testing();
