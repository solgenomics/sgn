# Quality limits of the weather data (/ajax/weather/qc_limits and friends): sgn.conf defaults,
# curator override per location (C or F), warnings on upload, values left out of the daily data.
# No request to the weather services.

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use File::Temp qw(tempdir);
use HTTP::Request::Common qw(POST);
use JSON;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $base = 'http://localhost:3010';
my $dir = tempdir(CLEANUP => 1);
my $dbh = $schema->storage->dbh;

my $loc = $schema->resultset('NaturalDiversity::NdGeolocation')->find({ description => 'test_location' });
ok($loc, 'fixture location');
my $loc_id = $loc->nd_geolocation_id;
my ($old_lat, $old_lon, $old_alt) = ($loc->latitude, $loc->longitude, $loc->altitude);
$loc->update({ latitude => -22.70, longitude => -47.62, altitude => 580 });

END {
    local $?;
    eval { $dbh->do('DELETE FROM local_weather_station WHERE nd_geolocation_id = ?', undef, $loc_id) if $loc_id; 1 }
        or diag("could not delete the test stations: $@");
    eval { $dbh->do("DELETE FROM nd_geolocationprop WHERE nd_geolocation_id = ? AND type_id IN (SELECT cvterm_id FROM cvterm WHERE name = 'weather_qc_limits')", undef, $loc_id) if $loc_id; 1 }
        or diag("could not delete the test limits: $@");
    eval { $loc->update({ latitude => $old_lat, longitude => $old_lon, altitude => $old_alt }) if $loc; 1 }
        or diag("could not restore test_location: $@");
    eval { $f->clean_up_db(); 1 } or diag("clean_up_db failed: $@");
}

sub login {
    my $user = shift;
    my $m = Test::WWW::Mechanize->new;
    $m->post_ok("$base/brapi/v1/token", [ username => $user, password => 'secretpw', grant_type => 'password' ]);
    $m->cookie_jar->set_cookie(0, 'sgn_session_id', decode_json($m->content)->{access_token}, '/', 'localhost', 3010, 0, 0, 86400, 0);
    return $m;
}

sub send_file {
    my ($m, $what, $content, @fields) = @_;
    my $file = "$dir/$what.csv";
    open(my $fh, '>', $file) or die $!;
    print $fh $content;
    close($fh);
    my ($url, $field) = $what eq 'stations' ? ('upload_stations', 'stations_file') : ('upload', 'weather_file');
    $m->request(POST "$base/ajax/weather/$url", Content_Type => 'form-data', Content => [ @fields, $field => [ $file, "$what.csv" ] ]);
    return decode_json($m->content);
}

my $anon = Test::WWW::Mechanize->new;
$anon->get("$base/ajax/weather/qc_limits?location_id=$loc_id");
is($anon->status, 401, 'needs login');

my $mech = login('janedoe');    # curator

# defaults of sgn.conf
$mech->get_ok("$base/ajax/weather/qc_limits?location_id=$loc_id");
my $q = decode_json($mech->content);
my %lim = map { $_->{key} => $_ } @{$q->{limits}};
is(scalar @{$q->{limits}}, 9, 'nine limits');
is($lim{tmax_high}{value}, 45, 'tmax above 45 C');
is($lim{dry_days}{value}, 14, 'dry weeks: 14 days');
is($q->{overridden}, 0, 'no override yet');
is($q->{can_edit}, 1, 'curators can edit');

$mech->get_ok("$base/ajax/weather/qc_limits?location_id=$loc_id&unit=F");
%lim = map { $_->{key} => $_ } @{decode_json($mech->content)->{limits}};
is($lim{tmax_high}{value}, 113, 'in F');
is($lim{jump}{value}, 27, 'difference in F');
is($lim{tmax_high}{celsius}, 45, 'and in C');

# override in F
$mech->post_ok("$base/ajax/weather/save_qc_limits", [ location_id => $loc_id, unit => 'F', tmax_high => 104, jump => 18, tmin_low => '', rain_day => 250 ]);
is(decode_json($mech->content)->{success}, 1, 'saved');
$mech->get_ok("$base/ajax/weather/qc_limits?location_id=$loc_id");
$q = decode_json($mech->content);
%lim = map { $_->{key} => $_ } @{$q->{limits}};
is($lim{tmax_high}{value}, 40, 'stored in C (104 F = 40 C)');
is($lim{jump}{value}, 10, 'difference: 18 F = 10 C');
is($lim{tmax_high}{overridden}, 1, 'marked as changed');
is($lim{rain_day}{overridden}, 0, 'same value as sgn.conf: not kept as an override');
is($lim{tmin_low}{value}, -10, 'empty: the default');
is($q->{overridden}, 1, 'location has an override');
ok($q->{saved_by_name}, 'who changed it');

$mech->post("$base/ajax/weather/save_qc_limits", [ location_id => $loc_id, tmax_low => 50 ]);
like(decode_json($mech->content)->{error}, qr/Tmax below must be lower than Tmax above/, 'inconsistent limits refused');
$mech->post("$base/ajax/weather/save_qc_limits", [ location_id => $loc_id, stuck_days => 'many' ]);
like(decode_json($mech->content)->{error}, qr/not a number/, 'not a number refused');

my $sub = login('johndoe');
$sub->get_ok("$base/ajax/weather/qc_limits?location_id=$loc_id");
is(decode_json($sub->content)->{can_edit}, 0, 'others cannot edit');
$sub->post("$base/ajax/weather/save_qc_limits", [ location_id => $loc_id, tmax_high => 50 ]);
is($sub->status, 403, 'only curators save');
$sub->post("$base/ajax/weather/clear_qc_limits", [ location_id => $loc_id ]);
is($sub->status, 403, 'only curators clear');

# upload: impossible refused, suspect stored with a warning
send_file($mech, 'stations', "location_name,station_name,station_latitude,station_longitude,station_elevation,description\ntest_location,QC station,-22.7,-47.62,580,test\n");
my $head = "location_name,station_name,date,tmax,tmin,rain_mm,radiation_mj\n";
my $r = send_file($mech, 'data', $head . "test_location,QC station,2026-01-01,58,20,0,20\n", location_id => $loc_id, station_name => 'QC station');
like(join(' ', @{$r->{errors}}), qr/tmax \(C\) = 58 is out of the plausible range \(-90 to 57\)/, 'impossible temperature refused');

# values change every day (the same value 5 days in a row is a stuck sensor)
my %row = map { $_ => [ 30 + $_ % 4, 18 + $_ % 3, $_ % 2 ? 0 : 5, 18 + $_ ] } 1 .. 9;
$row{3} = [ 42, 20, 300, 21 ];    # above 40 C (override) and 300 mm
$row{5}[3] = 49;                  # radiation above the top of the atmosphere (~44 at -22.7 in January)
my $rows = join('', map { "test_location,QC station,2026-01-0$_," . join(',', @{$row{$_}}) . "\n" } 1 .. 9);
$r = send_file($mech, 'data', $head . $rows, location_id => $loc_id, station_name => 'QC station');
is($r->{success}, 1, 'suspect values stored');
like(join(' ', @{$r->{warnings}}), qr/QC station: 3 value\(s\) outside the quality limits of test_location will be stored but left out/, 'upload warns');
like(join(' ', @{$r->{warnings}}), qr/2026-01-03 tmax 42 \(above 40 C\)/, 'with the limit of the location');
my $id = $r->{stations}[0]{id};

# daily data: values left out, listed
$mech->get_ok("$base/ajax/weather/daily?location_id=$loc_id&network=local&station=$id&start=2026-01-01&end=2026-01-09");
my $d = decode_json($mech->content);
my %day = map { $_->{date} => $_ } @{$d->{days}};
is($day{'2026-01-03'}{tmax}, undef, 'suspect tmax left out');
is($day{'2026-01-03'}{rain}, undef, 'suspect rain left out (missing, not 0)');
is($day{'2026-01-03'}{tmin}, 20, 'other values kept');
is($day{'2026-01-05'}{radiation}, undef, 'impossible radiation left out');
is($day{'2026-01-05'}{et0_method}, 'HS', 'ET0 without the radiation');
is($day{'2026-01-02'}{tmax}, 32, 'good day untouched');
is($d->{qc}{impossible}, 1, 'one impossible');
is($d->{qc}{suspect}, 2, 'two suspect');
is($d->{qc}{dry_days}, 14, 'dry-weeks limit for the page');
my ($item) = grep { $_->{var} eq 'tmax' } @{$d->{qc}{items}};
is($item->{rule}, 'tmax_high', 'rule of the item');
is($item->{limit}, 40, 'limit of the location');
is($item->{value}, 42, 'value read');

# back to sgn.conf: 42 C passes
$mech->post_ok("$base/ajax/weather/clear_qc_limits", [ location_id => $loc_id ]);
$mech->get_ok("$base/ajax/weather/daily?location_id=$loc_id&network=local&station=$id&start=2026-01-01&end=2026-01-09");
%day = map { $_->{date} => $_ } @{decode_json($mech->content)->{days}};
is($day{'2026-01-03'}{tmax}, 42, 'site defaults: 42 C is kept');
$mech->get_ok("$base/ajax/weather/qc_limits?location_id=$loc_id");
is(decode_json($mech->content)->{overridden}, 0, 'override removed');

done_testing();
