#!/usr/bin/env perl

=head1 NAME

satellite_image.pl - makes one server-side satellite image of the satellite page (background worker)

=head1 SYNOPSIS

  SATELLITE_PLANET_KEY=... perl -Ilib bin/satellite_image.pl <spec.json> <cache_dir>

=head1 DESCRIPTION

Started by CXGN::Satellite::Image->start for a CBERS-4A image (cut out of
INPE's files) or an ordered PlanetScope / SkySat image. Writes the PNG, or
why not, next to the spec file; the page asks for it until it is there. The
Planet key comes in the environment, never in a file.

=head1 AUTHOR

Chris Simoes

=cut

use strict;
use warnings;
use JSON;
use File::Slurp qw(read_file);
use CXGN::Satellite;
use CXGN::Satellite::Image;

my ($spec_file, $cache_dir) = @ARGV;
die "usage: $0 <spec.json> <cache_dir>\n" if !$spec_file || !-e $spec_file || !$cache_dir;
my $spec = decode_json(read_file($spec_file));
my $sat = CXGN::Satellite->new({ ($ENV{SATELLITE_PLANET_KEY} ? (planet_api_key => $ENV{SATELLITE_PLANET_KEY}) : ()), cbers => 1, timeout => 120 });
my $res = CXGN::Satellite::Image->new({ sat => $sat, cache_dir => $cache_dir })->make($spec);
print STDERR scalar(localtime) . " $spec->{source} $spec->{kind} $spec->{key}: " . ($res->{error} // ($res->{outside} ? 'outside' : 'done')) . "\n";
exit($res->{error} ? 1 : 0);
