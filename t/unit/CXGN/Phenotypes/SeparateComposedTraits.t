use strict;
use warnings;
use Test::More;
use lib 'lib';

use CXGN::Phenotypes::SeparateComposedTraits;

my $class = 'CXGN::Phenotypes::SeparateComposedTraits';

# The example of issue #6331.
my $pce = 'Brix|Plant Cane|Early Season|COMP:0000001';
my $pcm = 'Brix|Plant Cane|Mid Season|COMP:0000002';
my $c1e = 'Brix|Cycle 1|Early Season|COMP:0000003';
my $map = {
    $pce => { base => 'Brix|SC:0001005', components => [ [ 'attribute', 'Plant Cane' ], [ 'time', 'Early Season' ] ] },
    $pcm => { base => 'Brix|SC:0001005', components => [ [ 'attribute', 'Plant Cane' ], [ 'time', 'Mid Season' ] ] },
    $c1e => { base => 'Brix|SC:0001005', components => [ [ 'attribute', 'Cycle 1' ], [ 'time', 'Early Season' ] ] },
};
my @matrix = (
    [ 'studyName', 'observationUnitName', $pce, $pcm, $c1e, 'notes', 'irrigation' ],
    [ 'T1', 'A', 18, 21, 16, 'n1', 'yes' ],
    [ 'T1', 'B', 17, 22, 17, '', 'yes' ],
    [ 'T1', 'C', 16, 23, 18, undef, 'no' ],
);

is_deeply([ $class->trait_column_range($matrix[0]) ], [ 2, 4 ], 'trait columns run from the first trait to the column before notes');

my @out = $class->separate(\@matrix, $map);
is_deeply(\@out, [
    [ 'studyName', 'observationUnitName', 'attribute', 'time', 'Brix|SC:0001005', 'notes', 'irrigation' ],
    [ 'T1', 'A', 'Plant Cane', 'Early Season', 18, 'n1', 'yes' ],
    [ 'T1', 'B', 'Plant Cane', 'Early Season', 17, '', 'yes' ],
    [ 'T1', 'C', 'Plant Cane', 'Early Season', 16, undef, 'no' ],
    [ 'T1', 'A', 'Plant Cane', 'Mid Season', 21, 'n1', 'yes' ],
    [ 'T1', 'B', 'Plant Cane', 'Mid Season', 22, '', 'yes' ],
    [ 'T1', 'C', 'Plant Cane', 'Mid Season', 23, undef, 'no' ],
    [ 'T1', 'A', 'Cycle 1', 'Early Season', 16, 'n1', 'yes' ],
    [ 'T1', 'B', 'Cycle 1', 'Early Season', 17, '', 'yes' ],
    [ 'T1', 'C', 'Cycle 1', 'Early Season', 18, undef, 'no' ],
], 'issue example: one Brix column, attribute and time as columns, one row per plot and combination');

# Two base traits, a plain trait, missing values and a plot with no data.
my $fib = 'Fiber|Plant Cane|Early Season|COMP:0000004';
$map->{$fib} = { base => 'Fiber|SC:0000010', components => [ [ 'attribute', 'Plant Cane' ], [ 'time', 'Early Season' ] ] };
@matrix = (
    [ 'observationUnitName', $pce, $pcm, $fib, 'stalk number|SC:0000020', 'notes' ],
    [ 'A', 18, undef, 30, 5, 'x' ],
    [ 'B', undef, 22, '', undef, 'y' ],
    [ 'C', undef, undef, undef, undef, 'z' ],
);
@out = $class->separate(\@matrix, $map);
is_deeply(\@out, [
    [ 'observationUnitName', 'attribute', 'time', 'Brix|SC:0001005', 'Fiber|SC:0000010', 'stalk number|SC:0000020', 'notes' ],
    [ 'A', 'Plant Cane', 'Early Season', 18, 30, undef, 'x' ],
    [ 'C', '', '', undef, undef, undef, 'z' ],
    [ 'B', 'Plant Cane', 'Mid Season', 22, undef, undef, 'y' ],
    [ 'A', '', '', undef, undef, 5, 'x' ],
], 'traits sharing components share a row; plain traits get empty components; empty rows are dropped but every plot keeps one row');

# Two components of the same type.
my $two = 'Brix|day 10|week 2|COMP:0000005';
@out = $class->separate([ [ 'observationUnitName', $two, 'notes' ], [ 'A', 1, '' ] ],
    { $two => { base => 'Brix|SC:0001005', components => [ [ 'time', 'day 10' ], [ 'time', 'week 2' ] ] } });
is_deeply($out[0], [ 'observationUnitName', 'time', 'time_2', 'Brix|SC:0001005', 'notes' ], 'a second component of the same type gets its own column');

# Nothing to split.
@matrix = ([ 'observationUnitName', 'stalk number|SC:0000020', 'notes' ], [ 'A', 5, '' ]);
is_deeply([ $class->separate(\@matrix, $map) ], \@matrix, 'a matrix without composed traits is returned unchanged');
is_deeply([ $class->separate(\@matrix, {}) ], \@matrix, 'an empty component map changes nothing');

done_testing();
