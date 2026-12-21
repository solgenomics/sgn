package CXGN::Weather::QC;

=head1 NAME

CXGN::Weather::QC - quality checks of daily weather values

=head1 SYNOPSIS

  my $t = CXGN::Weather::QC->thresholds_from_config(\%config);      # sgn.conf (C or F)
  $t = CXGN::Weather::QC->merge($t, $override_of_the_location);       # curator values, C
  my $qc = CXGN::Weather::QC->check_days(\@days, $t, { lat => -19.4, wx => $wx });

=head1 DESCRIPTION

Two levels of checks on the daily values of a station (the days of
CXGN::Weather::station_daily: tmax, tmin, tmean, rh, rain, wind_mean in
km/h, gust_max in km/h, radiation in MJ/m2, et0):

impossible: physical limits that no setting changes (temperatures beyond the
world records, tmin above tmax, negative rain or more than the world record,
humidity outside 0-100 %, wind beyond the records, radiation above the
radiation at the top of the atmosphere for the latitude and day).

suspect: the nine thresholds of sgn.conf (weather_qc_*), that a curator can
change for one location: tmax above / below, tmin above / below, rain in one
day above, a one-day spike in tmax or tmin, tmax - tmin below a minimum (a
broken sensor), the same value repeated for some days (a stuck sensor) and,
checked on the page with the nearby gauges, 0 mm for some days while the
neighbours measured rain.

Removed values become undef (missing, never 0); each day keeps the list of
what was removed in qc => [ { var, value, level, rule, limit, reason } ]
(rule: world_record, tmin_above_tmax, below, above, top_of_atmosphere,
tmax_high, tmax_low, tmin_high, tmin_low, rain_day, dtr, jump, stuck (limit
= days of the run), derived; limit in C, mm, km/h or MJ/m2; reason: the
same in words, temperatures in C). ET0 is
recomputed (Hargreaves-Samani) or removed when one of its inputs was removed.

All temperatures are kept in degrees C. The configuration may give them in F
(weather_qc_temperature_unit F): limits are converted with (F - 32) / 1.8,
differences (spike, tmax - tmin) with F / 1.8.

=cut

use strict;
use warnings;
use Time::Local qw(timegm);

# the settable thresholds, in the order of the page
our @KEYS = qw(tmax_high tmax_low tmin_high tmin_low rain_day jump dtr stuck_days dry_days);

our %DEFAULTS = (
    tmax_high => 45, tmax_low => -5, tmin_high => 35, tmin_low => -10,
    rain_day => 250, jump => 15, dtr => 1, stuck_days => 5, dry_days => 14,
);

# temp: a temperature; tdiff: a temperature difference; mm; days
our %KIND = (
    tmax_high => 'temp', tmax_low => 'temp', tmin_high => 'temp', tmin_low => 'temp',
    rain_day => 'mm', jump => 'tdiff', dtr => 'tdiff', stuck_days => 'days', dry_days => 'days',
);

our %LABEL = (
    tmax_high => 'Tmax above', tmax_low => 'Tmax below', tmin_high => 'Tmin above', tmin_low => 'Tmin below',
    rain_day => 'Rain in one day above', jump => 'One-day jump in Tmax or Tmin above',
    dtr => 'Tmax - Tmin below', stuck_days => 'Same value repeated for', dry_days => '0 mm while the nearby gauges measured rain, for',
);

# physical limits (impossible values)
our %HARD = (
    temp => [ -90, 57 ],       # world records: -89.2 C (Vostok), 56.7 C (Death Valley)
    rain => [ 0, 1825 ],       # world record of one day: 1825 mm (Foc-Foc, Reunion)
    rh => [ 0, 100 ],
    wind_mean => [ 0, 270 ],   # km/h (75 m/s)
    gust_max => [ 0, 410 ],    # km/h (113 m/s, the strongest gust measured)
);

# values a stuck sensor repeats (rain is 0 for days in a row in any dry season)
our @STUCK_VARS = qw(tmax tmin rh radiation wind_mean);

=head1 THRESHOLDS

=head2 thresholds_from_config(\%config)

The thresholds of the configuration (weather_qc_<key>, temperatures in the
unit of weather_qc_temperature_unit, C by default), in C. Missing or bad
values take the defaults. Returns { values => {...}, unit => 'C'|'F',
errors => [ bad keys ] }.

=cut

sub thresholds_from_config {
    my ($class, $config) = @_;
    my $get = sub {
        my $v = $config->{ shift() };
        $v = $v->[0] if ref($v) eq 'ARRAY';
        return (defined $v && $v ne '' && $v ne 'NULL') ? $v : undef;
    };
    my $unit = uc($get->('weather_qc_temperature_unit') // 'C') eq 'F' ? 'F' : 'C';
    my (%t, @errors);
    foreach my $k (@KEYS) {
        my $v = $get->("weather_qc_$k");
        if (defined $v && $v =~ /^\s*-?\d+(\.\d+)?\s*$/) { $t{$k} = $class->to_celsius($k, $v + 0, $unit); }
        else {
            push @errors, "weather_qc_$k" if defined $v;
            $t{$k} = $DEFAULTS{$k};
        }
    }
    my @bad = $class->validate(\%t);
    if (@bad) {    # an inconsistent configuration: the defaults, with a note in the log
        push @errors, @bad;
        %t = %DEFAULTS;
    }
    return { values => \%t, unit => $unit, errors => \@errors };
}

=head2 to_celsius($key, $value, $unit) / from_celsius($key, $value, $unit)

Converts one threshold between C and F (limits with the offset,
differences without). Other keys are returned as they are.

=cut

sub to_celsius {
    my ($class, $k, $v, $unit) = @_;
    return $v if !defined $v || ($unit // 'C') ne 'F';
    return _round(($v - 32) / 1.8, 2) if $KIND{$k} eq 'temp';
    return _round($v / 1.8, 2) if $KIND{$k} eq 'tdiff';
    return $v;
}

sub from_celsius {
    my ($class, $k, $v, $unit) = @_;
    return $v if !defined $v || ($unit // 'C') ne 'F';
    return _round($v * 1.8 + 32, 1) if $KIND{$k} eq 'temp';
    return _round($v * 1.8, 1) if $KIND{$k} eq 'tdiff';
    return $v;
}

=head2 validate(\%thresholds)

Error messages for thresholds (in C) that cannot work: missing or not
numbers, "below" above "above", outside the physical limits, days below 2.

=cut

sub validate {
    my ($class, $t) = @_;
    my @e;
    foreach my $k (@KEYS) {
        my $v = $t->{$k};
        if (!defined $v || $v !~ /^-?\d+(\.\d+)?$/) { push @e, "$LABEL{$k}: a number is needed."; next; }
        if ($KIND{$k} eq 'temp' && ($v < $HARD{temp}[0] || $v > $HARD{temp}[1])) { push @e, "$LABEL{$k}: $v C is beyond the world records."; }
        if ($KIND{$k} eq 'tdiff' && $v <= 0) { push @e, "$LABEL{$k}: it must be above 0."; }
        if ($k eq 'rain_day' && ($v <= 0 || $v > $HARD{rain}[1])) { push @e, "$LABEL{$k}: between 0 and $HARD{rain}[1] mm."; }
        if ($KIND{$k} eq 'days' && ($v < 2 || $v != int($v))) { push @e, "$LABEL{$k}: a whole number of days, 2 or more."; }
    }
    return @e if @e;
    push @e, 'Tmax below must be lower than Tmax above.' if $t->{tmax_low} >= $t->{tmax_high};
    push @e, 'Tmin below must be lower than Tmin above.' if $t->{tmin_low} >= $t->{tmin_high};
    return @e;
}

=head2 merge(\%config_thresholds, \%override)

The thresholds of a location: the values of the configuration replaced by
the override (only the known keys with a number; C).

=cut

sub merge {
    my ($class, $base, $over) = @_;
    my %t = %{ $base->{values} // $base };
    foreach my $k (@KEYS) {
        my $v = $over ? $over->{$k} : undef;
        $t{$k} = $v + 0 if defined $v && $v =~ /^-?\d+(\.\d+)?$/;
    }
    return \%t;
}

=head1 CHECKS

=head2 check_days(\@days, \%thresholds, { lat => ..., wx => CXGN::Weather })

Checks the days (sorted by date) in place. Returns { impossible => n,
suspect => n, items => [ { date, var, value, level, rule, limit, reason } ] }. lat is
needed for the radiation limit and wx (anything with hargreaves_et0) to
recompute ET0; without them the radiation limit is skipped and ET0 is
removed instead of recomputed.

=cut

sub check_days {
    my ($class, $days, $t, $opt) = @_;
    $opt ||= {};
    $t = $t->{values} if $t->{values};
    my (%n, @items);
    my $mark = sub {
        my ($d, $var, $level, $rule, $limit, $reason) = @_;
        return if !defined $d->{$var};
        my $item = { var => $var, value => $d->{$var}, level => $level, rule => $rule, limit => $limit, reason => $reason };
        push @{ $d->{qc} }, $item;
        push @items, { date => $d->{date}, %$item };
        $n{$level}++;
        $d->{$var} = undef;
        $d->{_changed}{$var} = 1;
    };
    my $c = sub { my $v = shift; return sprintf('%g', $v) . ' C' };

    # 1. impossible values
    foreach my $d (@$days) {
        foreach my $var (qw(tmax tmin tmean)) {
            my $v = $d->{$var};
            $mark->($d, $var, 'impossible', 'world_record', undef, 'beyond the world temperature records') if defined $v && ($v < $HARD{temp}[0] || $v > $HARD{temp}[1]);
        }
        if (defined $d->{tmax} && defined $d->{tmin} && $d->{tmin} > $d->{tmax} + 0.05) {
            my $r = 'tmin (' . $c->($d->{tmin}) . ') above tmax (' . $c->($d->{tmax}) . ')';
            $mark->($d, $_, 'impossible', 'tmin_above_tmax', undef, $r) for qw(tmax tmin);
        }
        foreach my $var (qw(rain rh wind_mean gust_max)) {
            my $v = $d->{$var};
            next if !defined $v;
            my ($lo, $hi) = @{ $HARD{$var} };
            $mark->($d, $var, 'impossible', $v < $lo ? 'below' : 'above', $v < $lo ? $lo : $hi, $v < $lo ? "below $lo" : "above $hi (world record)") if $v < $lo || $v > $hi;
        }
        if (defined $d->{radiation}) {
            my $ra = defined $opt->{lat} ? _ra($opt->{lat}, $d->{date}) : undef;
            if ($d->{radiation} < 0) { $mark->($d, 'radiation', 'impossible', 'below', 0, 'negative'); }
            elsif (defined $ra && $d->{radiation} > $ra) {
                $mark->($d, 'radiation', 'impossible', 'top_of_atmosphere', _round($ra, 1), sprintf('above the radiation at the top of the atmosphere (%.1f MJ/m2 for the latitude and day)', $ra));
            }
        }
    }

    # 2. suspect: ranges
    foreach my $d (@$days) {
        my $v;
        $mark->($d, 'tmax', 'suspect', 'tmax_high', $t->{tmax_high}, 'above ' . $c->($t->{tmax_high})) if defined($v = $d->{tmax}) && $v > $t->{tmax_high};
        $mark->($d, 'tmax', 'suspect', 'tmax_low', $t->{tmax_low}, 'below ' . $c->($t->{tmax_low})) if defined($v = $d->{tmax}) && $v < $t->{tmax_low};
        $mark->($d, 'tmin', 'suspect', 'tmin_high', $t->{tmin_high}, 'above ' . $c->($t->{tmin_high})) if defined($v = $d->{tmin}) && $v > $t->{tmin_high};
        $mark->($d, 'tmin', 'suspect', 'tmin_low', $t->{tmin_low}, 'below ' . $c->($t->{tmin_low})) if defined($v = $d->{tmin}) && $v < $t->{tmin_low};
        $mark->($d, 'rain', 'suspect', 'rain_day', $t->{rain_day}, "above $t->{rain_day} mm in one day") if defined($v = $d->{rain}) && $v > $t->{rain_day};
    }

    # 3. suspect: tmax - tmin too small (a broken sensor or a fill value)
    foreach my $d (@$days) {
        next if !defined $d->{tmax} || !defined $d->{tmin} || (defined $d->{complete} && !$d->{complete});
        my $dtr = $d->{tmax} - $d->{tmin};
        if ($dtr < $t->{dtr} - 1e-9) {
            my $r = 'tmax - tmin = ' . $c->(_round($dtr, 1)) . ', below ' . $c->($t->{dtr});
            $mark->($d, $_, 'suspect', 'dtr', $t->{dtr}, $r) for qw(tmax tmin);
        }
    }

    # 4. suspect: a one-day spike (far from the day before and the day after, in the same direction)
    my %by = map { $_->{date} => $_ } @$days;
    foreach my $var (qw(tmax tmin)) {
        my @spikes;
        foreach my $d (@$days) {
            my $v = $d->{$var} // next;
            my @nb = grep { defined } map { $by{$_} ? $by{$_}{$var} : undef } (_shift_date($d->{date}, -1), _shift_date($d->{date}, 1));
            next if @nb < 2;    # a front can change the weather in one day: a spike needs both neighbours
            my @diff = map { $v - $_ } @nb;
            my $all_up = !grep { $_ <= $t->{jump} } @diff;
            my $all_down = !grep { $_ >= -$t->{jump} } @diff;
            push @spikes, $d if $all_up || $all_down;
        }
        # marked after the scan, so one spike does not hide its neighbours' values
        $mark->($_, $var, 'suspect', 'jump', $t->{jump}, 'a jump of more than ' . $c->($t->{jump}) . ' from the day before and after') for @spikes;
    }

    # 5. suspect: the same value on consecutive days (a stuck sensor)
    foreach my $var (@STUCK_VARS) {
        my @run;
        my $flush = sub {
            if (@run >= $t->{stuck_days}) {
                my $r = 'the same value (' . $run[0]{$var} . ') for ' . scalar(@run) . ' days in a row';
                $mark->($_, $var, 'suspect', 'stuck', scalar(@run), $r) for @run;
            }
            @run = ();
        };
        foreach my $d (@$days) {
            my $v = $d->{$var};
            if (!defined $v) { $flush->(); next; }
            if (@run && ($run[-1]{$var} != $v || _shift_date($run[-1]{date}, 1) ne $d->{date})) { $flush->(); }
            push @run, $d;
        }
        $flush->();
    }

    # tmean and ET0 follow the values they come from
    foreach my $d (@$days) {
        my $ch = delete $d->{_changed} or next;
        if (($ch->{tmax} || $ch->{tmin}) && defined $d->{tmean}) {
            push @{ $d->{qc} }, { var => 'tmean', value => $d->{tmean}, level => 'derived', rule => 'derived', reason => 'removed with tmax / tmin' };
            $d->{tmean} = undef;
        }
        next if !defined $d->{et0} || !grep { $ch->{$_} } qw(tmax tmin radiation rh wind_mean);
        if (defined $d->{tmax} && defined $d->{tmin} && $opt->{wx} && defined $opt->{lat}) {
            $d->{et0} = $opt->{wx}->hargreaves_et0($opt->{lat}, _doy($d->{date}), $d->{tmax}, $d->{tmin});
            $d->{et0_method} = 'HS';
        }
        else { $d->{et0} = undef; $d->{et0_method} = undef; }
    }
    return { impossible => $n{impossible} // 0, suspect => $n{suspect} // 0, items => \@items };
}

=head2 describe(\%thresholds, $unit)

The thresholds for the page: [ { key, label, kind, value (in $unit),
celsius } ] in the order of @KEYS.

=cut

sub describe {
    my ($class, $t, $unit) = @_;
    $t = $t->{values} if $t->{values};
    return [ map { { key => $_, label => $LABEL{$_}, kind => $KIND{$_}, celsius => $t->{$_}, value => $class->from_celsius($_, $t->{$_}, $unit) } } @KEYS ];
}

sub _round { my ($v, $d) = @_; return sprintf("%.${d}f", $v) + 0 }

sub _doy {
    my ($y, $m, $d) = split /-/, shift;
    return (gmtime(timegm(0, 0, 12, $d, $m - 1, $y)))[7] + 1;
}

sub _shift_date {
    my ($date, $k) = @_;
    my ($y, $m, $d) = split /-/, $date;
    my @t = gmtime(timegm(0, 0, 12, $d, $m - 1, $y) + $k * 86400);
    return sprintf('%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3]);
}

# radiation at the top of the atmosphere, MJ m-2 day-1 (FAO-56 eq. 21)
sub _ra {
    my ($lat, $date) = @_;
    my $pi = 4 * atan2(1, 1);
    my $doy = _doy($date);
    my $phi = $lat * $pi / 180;
    my $dr = 1 + 0.033 * cos(2 * $pi * $doy / 365);
    my $delta = 0.409 * sin(2 * $pi * $doy / 365 - 1.39);
    my $x = -(sin($phi) / cos($phi)) * (sin($delta) / cos($delta));
    $x = -1 if $x < -1;
    $x = 1 if $x > 1;
    my $ws = atan2(sqrt(1 - $x * $x), $x);
    return (24 * 60 / $pi) * 0.0820 * $dr * ($ws * sin($phi) * sin($delta) + cos($phi) * cos($delta) * sin($ws));
}

1;
