
# Tests of CXGN::Polyploid::Dihaploid (no database)

use strict;
use warnings;
use Test::More;
use lib 'lib';

use_ok('CXGN::Polyploid::Dihaploid');

my $ped = {
    1 => { female => { stock_id => 10, name => 'X' }, male => { stock_id => 20, name => 'IVP101' } },
    2 => { female => { stock_id => 11, name => 'Y' }, male => { stock_id => 20, name => 'IVP101' } },
    3 => { female => { stock_id => 1, name => 'dh1' }, male => { stock_id => 21, name => 'D' } },
};
my ($src, $clean) = CXGN::Polyploid::Dihaploid::sources($ped, { 1 => 2, 2 => 2, 3 => 2, 10 => 4, 11 => 4, 20 => 2, 21 => 2 });
is_deeply([ map { $src->{$_}->{name} } sort keys %$src ], [ 'X', 'Y' ], '2x with a 4x female are dihaploids');
is(CXGN::Polyploid::CrossPlan::relation($ped, 1, 2), 'half sibs', 'by the plain pedigree they share the inducer');
is(CXGN::Polyploid::CrossPlan::relation($clean, 1, 2), 'none', 'but it is not a genetic parent');
is(CXGN::Polyploid::CrossPlan::relation($clean, 1, 3), 'parent and offspring', 'other pedigrees are kept');
($src) = CXGN::Polyploid::Dihaploid::sources($ped, { 1 => 3, 10 => 4 });
is_deeply($src, {}, 'a 3x progeny is a hybrid');

is(scalar(@{ CXGN::Polyploid::Dihaploid::s_types([qw(S1 S2 S3 S4)]) }), 6, 'four alleles: six S genotypes');
is_deeply([ map { sprintf '%s %.2f', $_->{type}, $_->{share} } @{ CXGN::Polyploid::Dihaploid::s_types([qw(S1 S1 S2 S2)]) } ], [ 'S1S2 0.67', 'S1S1 0.17', 'S2S2 0.17' ], 'S1S1S2S2');
is(sprintf('%.4f', CXGN::Polyploid::Dihaploid::same_type_chance([qw(S1 S2 S3 S4)])), '0.1667', 'same S genotype: 1 in 6');
is(sprintf('%.1f', CXGN::Polyploid::Dihaploid::same_type_chance([qw(S1 S1 S2 S2)])), '0.5', 'more with repeated alleles');

my $ebn = sub { return (CXGN::Polyploid::Dihaploid::induction_ebn(@_))[0] };
is($ebn->(4, 2), 'works', 'EBN 4 x 2: seed with a dihaploid can develop');
is($ebn->(2, 2), 'hybrids', 'EBN 2 x 2: hybrid seed develops too');
is($ebn->(4, 1), 'fails', 'EBN 4 x 1: not balanced');
is($ebn->(4, undef), 'unknown', 'EBN not recorded');
is(CXGN::Polyploid::Dihaploid::dihaploid_ebn(undef, 4), 2, 'half of the clone');
is(CXGN::Polyploid::Dihaploid::dihaploid_ebn(1, 4), 1, 'its own first');
is(CXGN::Polyploid::Dihaploid::dihaploid_ebn(undef, undef), undef, 'or unknown');

my ($cand, $left) = CXGN::Polyploid::Dihaploid::candidates([ [ 1, 'dh1' ], [ 2, 'dh2' ], [ 3, 'x' ], [ 4, 'tri' ], [ 5, 'alone' ] ],
    { %$ped, 4 => { female => { stock_id => 10, name => 'X' } } }, { 1 => 2, 4 => 3, 10 => 4 }, [ { stock_id => 30, name => 'PL-4' } ]);
is_deeply([ map { $_->{name} } @$cand ], [qw(alone dh1 dh2)], 'no ploidy recorded is kept, 3x is not');
is_deeply($left, { ploidy => ['tri'], female => ['x'] }, 'and reported, with the progeny of a 2x female');
is_deeply([ @{ $cand->[0] }{qw(clone inducers)} ], [ undef, ['PL-4'] ], 'the inducer given, where the pedigree has none');
is_deeply([ @{ $cand->[1] }{qw(clone inducers)} ], [ 'X', ['IVP101'] ], 'clone and inducer of the pedigree');

my $t = CXGN::Polyploid::Dihaploid::summarise([
    { flowers => 100, seeds => 40, progeny => 5, dihaploids => 2, hybrids => 3 },
    { flowers => 100, seeds => 0, progeny => 0, dihaploids => 0, hybrids => 0 },    # no seed: counts
    { flowers => 500, seeds => 90, progeny => 0, dihaploids => 0, hybrids => 0 },   # not screened
    { flowers => 500, seeds => undef, progeny => 0, dihaploids => 0, hybrids => 0 },    # no result
]);
is($t->{per_flower}, 0.01, '2 dihaploids from the 200 flowers with a known result');
is($t->{unscreened}, 1, 'seed without ploidy is not a failure');
is(CXGN::Polyploid::Dihaploid::summarise([])->{per_flower}, undef, 'no records, no rate');

done_testing();
