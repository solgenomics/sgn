
=head1 NAME

t/unit_mech/AJAX/UsernameMarkup.t - user names are text in the navbar button; markup characters are refused

=head1 DESCRIPTION

Registration must refuse a user name with < > " ' or &, and the navbar
button from /ajax/user/login_button_html must show a stored user name as
text, not as HTML.

=cut

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use CXGN::People::Person;
use JSON;

my $f = SGN::Test::Fixture->new();
my $dbh = $f->dbh();
my $server = 'http://localhost:3010';
my $mech = Test::WWW::Mechanize->new(autocheck => 0);

$mech->post("$server/ajax/user/new", { first_name => 'Markup', last_name => 'Tester', username => '<b>boldname</b>', password => 'password12', confirm_password => 'password12', email_address => 'markup_tester@example.org' });
my $r = eval { decode_json($mech->content) } || {};
ok($r->{error}, 'registration refuses a user name with markup') or diag explain $r;
ok(!CXGN::People::Person->get_person_by_username($dbh, '<b>boldname</b>'), 'no account is created');

# an account whose stored name has markup (as older sites may have)
my $username = 'buttonnametester';
$mech->post_ok("$server/ajax/user/new", { first_name => 'Button', last_name => 'Tester', username => $username, password => 'password12', confirm_password => 'password12', email_address => 'button_tester@example.org' });
my $person_id = CXGN::People::Person->get_person_by_username($dbh, $username);
ok($person_id, "created test account $username");
my $stored_name = 'button<b id="probe">tester</b>';
$dbh->do("UPDATE sgn_people.sp_person SET username = ?, disabled = NULL, confirm_code = NULL WHERE sp_person_id = ?", undef, $stored_name, $person_id);

my $user = Test::WWW::Mechanize->new(autocheck => 0);
$user->post("$server/ajax/user/login", { username => $stored_name, password => 'password12' });
$r = eval { decode_json($user->content) } || {};
is($r->{message} || '', 'Login successful', 'the account signs in');
$user->get("$server/ajax/user/login_button_html");
$r = eval { decode_json($user->content) } || {};
my $html = $r->{html} || '';
like($html, qr/navbar_profile/, 'the button is built for the signed-in user');
unlike($html, qr/<b id="probe">/, 'the user name is not inserted as HTML');
like($html, qr/button&lt;b id=&quot;probe&quot;&gt;tester&lt;\/b&gt;/, 'the user name is shown as text');

$dbh->do("DELETE FROM sgn_people.sp_token WHERE sp_person_id = ?", undef, $person_id);
CXGN::People::Person->new($dbh, $person_id)->hard_delete();

done_testing();
