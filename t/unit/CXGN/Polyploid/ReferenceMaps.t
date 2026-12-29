use strict;
use warnings;
use Test::More;
use File::Slurp qw(read_file);
use CXGN::Polyploid::ReferenceMaps;

my $M = 'CXGN::Polyploid::ReferenceMaps';
my @ids = map { $_->{id} } @{ $M->catalogue() };
my $shown = sub { my $s = shift; return [ grep { $M->shown($s, $_) } @ids ] };

is_deeply($shown->(undef), \@ids, 'no setting: every map');
is_deeply($shown->(' , '), \@ids, 'empty setting: every map');
is_deeply($shown->('cassava_icgmc_2015'), ['cassava_icgmc_2015'], 'by map id');
is_deeply($shown->(' solanum tuberosum , apple_iglmap'), [ grep { /^potato_|^apple_iglmap$/ } @ids ], 'species (any case) and id together');
is_deeply($shown->([ 'apple_iglmap', 'cassava_icgmc_2015' ]), [ grep { /^(?:apple_iglmap|cassava_icgmc_2015)$/ } @ids ], 'the key given twice');
is_deeply($shown->('no_such_map'), [], 'an unknown name shows no published map');
ok($M->shown('cassava_icgmc_2015', undef), 'an uploaded map is always shown');

# the ids listed in sgn.conf are the ones that can be loaded
my ($listed) = read_file('sgn.conf') =~ /^# Map ids: (.*?)^# Example/ms;
is_deeply([ sort(($listed // '') =~ /(\w+)/g) ], [ sort map { $_->{id} } grep { !$_->{superseded_by} } @{ $M->catalogue() } ], 'sgn.conf lists every map id');

done_testing();
