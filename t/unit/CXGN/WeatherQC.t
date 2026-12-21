use strict;
use warnings;

use Test::More;
use lib 't/lib';
use CXGN::Weather;
use CXGN::Weather::QC;

my $QC = 'CXGN::Weather::QC';

# thresholds of the configuration: defaults, C, F, bad values
my $t = $QC->thresholds_from_config({});
is_deeply($t->{values}, \%CXGN::Weather::QC::DEFAULTS, 'no configuration: the defaults');
is($t->{unit}, 'C', 'unit C by default');

$t = $QC->thresholds_from_config({ weather_qc_temperature_unit => 'F', weather_qc_tmax_high => 113, weather_qc_tmin_low => 14,
    weather_qc_jump => 27, weather_qc_dtr => 1.8, weather_qc_rain_day => 200, weather_qc_stuck_days => [6] });
is($t->{values}{tmax_high}, 45, 'F limit converted with the offset');
is($t->{values}{tmin_low}, -10, 'F limit below 0 C');
is($t->{values}{jump}, 15, 'F difference converted without the offset');
is($t->{values}{dtr}, 1, 'tmax - tmin difference in F');
is($t->{values}{rain_day}, 200, 'rain is not a temperature');
is($t->{values}{stuck_days}, 6, 'value given as a list (repeated key)');
is($QC->from_celsius('tmax_high', 45, 'F'), 113, 'back to F');
is($QC->from_celsius('jump', 15, 'F'), 27, 'difference back to F');

$t = $QC->thresholds_from_config({ weather_qc_tmax_high => 'hot' });
is($t->{values}{tmax_high}, 45, 'bad value: default');
is_deeply($t->{errors}, ['weather_qc_tmax_high'], 'bad key reported');
$t = $QC->thresholds_from_config({ weather_qc_tmax_high => -20 });
is_deeply($t->{values}, \%CXGN::Weather::QC::DEFAULTS, 'inconsistent configuration (tmax above below tmax below): defaults');
ok(scalar(@{$t->{errors}}), 'inconsistent configuration reported');

# validation and merge
my %d = %CXGN::Weather::QC::DEFAULTS;
is_deeply([ $QC->validate(\%d) ], [], 'defaults are valid');
like(join(' ', $QC->validate({ %d, tmin_low => 40 })), qr/Tmin below must be lower/, 'below above above refused');
like(join(' ', $QC->validate({ %d, tmax_high => 70 })), qr/world records/, 'beyond the records refused');
like(join(' ', $QC->validate({ %d, stuck_days => 1.5 })), qr/whole number/, 'days: whole number of 2 or more');
like(join(' ', $QC->validate({ %d, jump => 0 })), qr/above 0/, 'difference above 0');
my $m = $QC->merge({ values => \%d }, { tmax_high => 40, saved_by => 41, bogus => 3, tmin_low => '' });
is($m->{tmax_high}, 40, 'override used');
is($m->{tmin_low}, -10, 'empty override ignored');
ok(!exists $m->{bogus} && !exists $m->{saved_by}, 'only known keys merged');

# checks
my $wx = CXGN::Weather->new();
my @days = map { { date => sprintf('2026-01-%02d', $_), complete => 1, tmax => 30 + ($_ % 3), tmin => 18 + ($_ % 2), rain => 0, rh => 70 + $_, wind_mean => 8 + $_,
    radiation => 20 + ($_ % 4), et0 => 4, et0_method => 'PM' } } 1 .. 20;
my $day = sub { my $n = shift; return $days[$n - 1] };
$day->(2)->{tmax} = 70;          # impossible
$day->(3)->{tmin} = 35; $day->(3)->{tmax} = 33;    # tmin above tmax
$day->(4)->{rain} = -1;          # impossible
$day->(5)->{rain} = 300;         # suspect
$day->(6)->{rh} = 104;           # impossible
$day->(7)->{radiation} = 60;     # above the top of the atmosphere at -19 in January (~43)
$day->(8)->{tmax} = 46;          # suspect, also a spike
$day->(10)->{tmin} = 19.5; $day->(10)->{tmax} = 20;   # tmax - tmin below 1
$day->(12)->{tmin} = -2;         # spike down (18/19 around): jump 20
$day->(14)->{tmean} = 25;
$day->($_)->{radiation} = 17.3 for 14 .. 18;           # stuck 5 days
$day->(20)->{tmax} = 10; $day->(20)->{tmin} = 5;    # last day: one neighbour only, no spike
my $qc = $QC->check_days(\@days, { values => \%d }, { lat => -19.4, wx => $wx });

my %by = map { $_->{date} . ' ' . $_->{var} => $_ } @{$qc->{items}};
my $item = sub { $by{ sprintf('2026-01-%02d', shift) . ' ' . shift } };
is($item->(2, 'tmax')->{level}, 'impossible', 'tmax 70: impossible');
is($day->(2)->{tmax}, undef, 'removed value is missing');
is($item->(3, 'tmin')->{rule}, 'tmin_above_tmax', 'tmin above tmax');
ok($item->(3, 'tmax'), 'both temperatures removed when tmin is above tmax');
is($item->(4, 'rain')->{rule}, 'below', 'negative rain');
is($item->(5, 'rain')->{level}, 'suspect', 'rain 300 mm suspect');
is($item->(5, 'rain')->{limit}, 250, 'with its limit');
is($item->(6, 'rh')->{level}, 'impossible', 'rh above 100');
is($item->(7, 'radiation')->{rule}, 'top_of_atmosphere', 'radiation above the top of the atmosphere');
cmp_ok($item->(7, 'radiation')->{limit}, '>', 40, 'limit: radiation at the top of the atmosphere');
is($item->(8, 'tmax')->{rule}, 'tmax_high', 'tmax above 45');
is($item->(10, 'tmax')->{rule}, 'dtr', 'tmax - tmin below 1');
is($item->(12, 'tmin')->{rule}, 'jump', 'one-day spike');
ok(!$item->(11, 'tmin') && !$item->(13, 'tmin'), 'the days around a spike are kept');
ok(!$item->(20, 'tmax'), 'no spike with one neighbour only (fronts)');
is(scalar(grep { $_->{rule} eq 'stuck' && $_->{var} eq 'radiation' } @{$qc->{items}}), 5, 'stuck sensor: the 5 days');
is($item->(14, 'radiation')->{limit}, 5, 'stuck: days of the run');
is($day->(10)->{tmean}, undef, 'tmean removed with tmax / tmin');
is($day->(2)->{et0}, undef, 'ET0 removed without tmax');
is($day->(14)->{et0_method}, 'HS', 'ET0 recomputed without radiation');
ok(defined $day->(14)->{et0}, 'recomputed ET0');
is($day->(1)->{et0_method}, 'PM', 'untouched day keeps its ET0');
ok(!$day->(1)->{qc}, 'clean day: no qc list');
is($day->(5)->{qc}[0]{value}, 300, 'day keeps what was removed');
is($qc->{impossible}, 6, 'impossible count');
cmp_ok($qc->{suspect}, '>=', 10, 'suspect count');
ok(!grep({ exists $_->{_changed} } @days), 'no internal keys left');

# rain 0 repeated is no stuck sensor
@days = map { { date => sprintf('2026-07-%02d', $_), rain => 0 } } 1 .. 30;
$qc = $QC->check_days(\@days, \%d, {});
is(scalar @{$qc->{items}}, 0, 'a dry month is not a stuck sensor');

# no latitude: no radiation limit
@days = ({ date => '2026-01-01', radiation => 60 });
$qc = $QC->check_days(\@days, \%d, {});
is(scalar @{$qc->{items}}, 0, 'no latitude: radiation not checked against the top of the atmosphere');

my $desc = $QC->describe(\%d, 'F');
is($desc->[0]{key}, 'tmax_high', 'describe: order of the page');
is($desc->[0]{value}, 113, 'describe: in F');
is($desc->[0]{celsius}, 45, 'describe: and C');

done_testing();
