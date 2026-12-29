
# Tests of CXGN::Polyploid::CrossPlan: crossability of potato parents from
# crossing records only (no database, no S genotypes)

use strict;
use warnings;
use Test::More;
use lib 'lib';

use_ok('CXGN::Polyploid::CrossPlan');

*counts = \&CXGN::Polyploid::CrossPlan::counts_of;
*outcome = \&CXGN::Polyploid::CrossPlan::outcome;

is_deeply(counts({ 'Number of Flowers' => '12', 'Number of Fruits' => 3, 'Number of Seeds' => '.', 'Pollination Date' => '2026' }),
          { flowers => 12, fruits => 3, seeds => undef }, 'counts read; "." is missing, not 0');
is(counts({ 'Number of Seeds Harvested' => 40, 'Number of Seeds Extracted' => 35, 'Number of Nonviable Seeds' => 90 })->{seeds}, 40, 'largest seed count, nonviable left out');
is(scalar(outcome({ flowers => 20 })), undef, 'no result recorded is not a failure');
is(outcome({ flowers => 20, fruits => 0 }), 'fail', 'no fruit');
is(outcome({ fruits => 2 }), 'success', 'fruit, seeds not recorded');
is(outcome({ fruits => 2, seeds => 0 }), 'fail', 'fruit without seed');
is(outcome({ seeds => 0, progeny => 5 }), 'success', 'progeny are a success');

my %id = (A => 1, B => 2, C => 3, D => 4, E => 5, S => 6, M => 7);
sub cr { my ($f, $m, $fl, $s, %o) = @_; return { female_id => $id{$f}, male_id => $m ? $id{$m} : undef, flowers => $fl, seeds => $s, type => 'biparental', %o }; }
sub cross_plan {
    my ($ploidy, @r) = @_;
    my $p = CXGN::Polyploid::CrossPlan::analyse(\@r, [ map { { stock_id => $id{$_}, name => $_ } } sort keys %id ], { ploidy => $ploidy, min_flowers => 10 });
    my %name = reverse %id;
    return ($p, { map { ("$name{$_->{female}}$name{$_->{male}}" => $_->{status}) } @{ $p->{directions} } }, { map { $_->{name} => $_ } @{ $p->{parents} } });
}

# A, B, C fertile with D; A x B and B x C fail: one group, A x C predicted
my @fertile = map { (cr($_, 'D', 10, 50), cr('D', $_, 10, 50)) } qw(A B C);
my @fails = (cr('A', 'B', 20, 0), cr('C', 'B', 20, 0));
my ($p, $s, $par) = cross_plan(2, @fertile, @fails);
is($s->{AD}, 'works', 'a cross with seed works');
is($s->{AB}, 'incompatible', '2x: fertile parents that fail together');
is($s->{BA}, 'same_group', '2x: the reciprocal is expected to fail');
is($s->{AC}, 'same_group', '2x: untested cross inside the group');
is_deeply([ map { $_->{members} } @{ $p->{groups} } ], [ [qw(A B C)] ], 'one incompatibility group');
is($s->{AE}, 'unknown', 'a parent without records is unknown');
is(sprintf('%.2f', $p->{seeds_per_flower}), '3.00', 'seeds per flower over the records');

($p, $s) = cross_plan(4, @fertile, @fails);
is($s->{AB}, 'failed', '4x: a failure is not put down to S alleles');
is($s->{AC}, 'expected', '4x: no group, untested fertile parents are expected to work');
is(scalar(@{ $p->{groups} }), 0, '4x: no groups');

# contradictions, self-compatible clones, few pollinations
($p, $s) = cross_plan(2, @fertile, @fails, cr('A', 'C', 10, 30));
is_deeply($p->{groups}->[0]->{conflict}, ['A x C'], 'a success inside a group is reported');
is($s->{CA}, 'expected', 'a contradictory group predicts nothing');
($p, $s, $par) = cross_plan(2, @fertile, @fails, cr('B', 'B', 10, 20));
is($par->{B}->{self}, 'compatible', 'self seed: self-compatible');
is($s->{AB}, 'failed', 'a self-compatible clone is not grouped');
is(scalar(@{ $p->{groups} }), 0, 'no group through a self-compatible clone');
(undef, $s, $par) = cross_plan(2, @fertile, cr('A', 'B', 4, 0), cr('C', 'C', 12, 0));
is($s->{AB}, 'few', 'four flowers are too few');
is($par->{C}->{self}, 'incompatible', 'fertile clone without self seed: self-incompatible');
(undef, $s) = cross_plan(2, @fertile, map { cr('A', 'B', undef, 0) } 1 .. 3);
is($s->{AB}, 'incompatible', 'three failed crosses without flower counts are enough');
(undef, $s) = cross_plan(2, @fertile, map { cr('A', 'B', 30, undef) } 1 .. 3);
is($s->{AB}, 'expected', 'crosses without a result change nothing');

# male sterility, one-way failure, ploidy, open pollination
(undef, $s, $par) = cross_plan(2, @fertile, cr('A', 'M', 15, 0), cr('B', 'M', 15, 0));
is($par->{M}->{male}, 'suspect', 'male that never sired seed on two fertile females');
is($s->{CM}, 'fertility', 'untested cross with it is not recommended');
is($s->{AM}, 'failed', 'its failures are not called incompatibility');
(undef, $s) = cross_plan(2, @fertile, cr('A', 'B', 20, 0), cr('B', 'A', 20, 60));
is($s->{AB}, 'failed', 'one-way failure is not the same S genotype');
is($s->{BA}, 'works', 'the reciprocal works');
($p, $s) = cross_plan(2, @fertile, cr('A', 'B', 40, 0, female_ploidy => 2, male_ploidy => 4));
is($s->{AB}, 'expected', 'crosses between ploidy levels are ignored');
is($p->{counts}->{other_ploidy}, 1, 'and counted');
($p, undef, $par) = cross_plan(2, cr('E', 'S', 10, 30, type => 'open'));
is($par->{E}->{female}, 'proven', 'open pollination proves the female');
is($par->{S}->{male}, 'unknown', 'but not a male');

# ploidy level, EBN, S genotypes, pedigree
*pollen = \&CXGN::Polyploid::CrossPlan::pollen_accepted;
*alleles = \&CXGN::Polyploid::CrossPlan::s_alleles;
is(CXGN::Polyploid::CrossPlan::ebn_of(undef, 'Solanum tuberosum', 4), 4, '4x S. tuberosum is 4EBN');
is(CXGN::Polyploid::CrossPlan::ebn_of('1', 'Solanum tuberosum', 2), 1, 'the recorded EBN comes first');
is(CXGN::Polyploid::CrossPlan::ebn_of(undef, 'Solanum demissum', 6), undef, 'other species are unknown, not guessed');
is_deeply(alleles('S1S12', 2), ['S1', 'S12'], 'S1S12');
is_deeply(alleles('s1/s1/s2/s3', 4), [qw(S1 S1 S2 S3)], 's1/s1/s2/s3');
is(alleles('S1', 2), undef, 'one allele of a diploid is not enough');
is(pollen([qw(S1 S2)], [qw(S1 S2)]), 0, '2x same genotype: incompatible');
is(pollen([qw(S1 S2)], [qw(S1 S3)]), 0.5, '2x one shared: half');
is(pollen([qw(S1 S2)], [qw(S3 S4)]), 1, '2x none shared: full');
is(pollen([qw(S1 S2)], [qw(S1 S2)], 1), 1, 'pollen of a self-compatible male is accepted');
is(sprintf('%.3f', pollen([qw(S1 S1 S2 S2)], [qw(S1 S1 S2 S2)])), '0.667', '4x S1S1S2S2 selfed: the 4 of 6 gametes with two alleles');
is(pollen([qw(S1 S2 S3 S4)], [qw(S1 S2 S3 S4)]), 1, '4x four alleles: all pollen');

sub with {
    my ($ploidy, $info, $recs, %opt) = @_;
    my $q = CXGN::Polyploid::CrossPlan::analyse($recs, [ map { { stock_id => $id{$_}, name => $_, %{ $info->{$_} || {} } } } qw(A B C D) ], { ploidy => $ploidy, min_flowers => 10, %opt });
    my %name = reverse %id;
    return ($q, { map { ("$name{$_->{female}}$name{$_->{male}}" => $_) } @{ $q->{directions} } });
}
my %s2 = (A => { s_genotype => 'S1S2' }, B => { s_genotype => 'S1S2' }, C => { s_genotype => 'S1S3' });
($p, $s) = with(2, \%s2, \@fertile);
is($s->{AB}->{status}, 'incompatible', 'S genotypes: untested cross of the same genotype');
is($s->{AC}->{status}, 'expected', 'half-compatible cross can be made');
is($s->{AC}->{pollen}, 0.5, 'with half of the pollen');
like($s->{AC}->{reason}, qr/distorted/, 'and distortion near the S locus');
is($s->{AD}->{pollen}, undef, 'no S genotype, no share');
($p, $s) = with(2, \%s2, [ @fertile, cr('A', 'C', 20, 0) ]);
is($s->{AC}->{status}, 'failed', 'a failure that the S genotypes do not explain is not incompatibility');
($p, $s) = with(2, { A => { ploidy => 2, ebn => 2 }, B => { ploidy => 2, ebn => 1 }, C => { ploidy => 4, ebn => 4 } },
                [ @fertile, cr('A', 'B', 20, 0, female_ebn => 2, male_ebn => 1), cr('C', 'A', 20, 9, female_ploidy => 4, male_ploidy => 2) ]);
is($s->{AB}->{status}, 'ebn', 'different EBN');
is($p->{counts}->{other_ebn}, 1, 'its failure is not used for S alleles');
is($s->{CA}->{status}, 'ploidy', '4x x 2x is no mapping family');
like($s->{CA}->{reason}, qr/EBN 4 x 2.*set seed before/, 'with its EBN and record');
# self-incompatibility: the S rule beside the selfing records
my $self_of = sub { my ($q) = with(@_); return { map { $_->{name} => $_ } @{ $q->{parents} } } };
$par = $self_of->(2, \%s2, [ @fertile, cr('B', 'B', 10, 20) ]);
is($par->{A}->{self_pollen}, 0, '2x: all own pollen is rejected');
is($par->{A}->{self}, 'unknown', 'the rule is not presented as a record');
is($par->{B}->{self_pollen}, 1, '2x self-compatible clone accepts its pollen');
$par = $self_of->(4, { A => { s_genotype => 'S1S2S3S4' }, B => { s_genotype => 'S1S1S1S1' } }, [ @fertile, cr('A', 'A', 20, 0), cr('B', 'B', 20, 9) ]);
is($par->{A}->{self_pollen}, 1, '4x with four alleles: self-compatible by the rule');
is($par->{A}->{self_conflict}, 1, 'no selfed seed contradicts it');
is($par->{B}->{self_conflict}, 1, 'selfed seed of a 4x with one S allele contradicts the rule');

my $ped = { 1 => { female => { stock_id => 8 }, male => { stock_id => 9 } }, 2 => { female => { stock_id => 9 }, male => { stock_id => 8 } }, 3 => { female => { stock_id => 1 }, male => { stock_id => 8 } } };
($p, $s) = with(2, {}, \@fertile, pedigree => $ped);
is($s->{AB}->{relation}, 'full sibs', 'full sibs, also from the reciprocal cross');
is($s->{AC}->{relation}, 'parent and offspring', 'parent and offspring');
is($s->{BC}->{relation}, 'half sibs', 'half sibs');
is($s->{AD}->{relation}, 'unknown', 'no pedigree');

# dihaploids as parents of 2x crosses
my %dh = (A => { source => 'X', source_id => 50 }, B => { source => 'X', source_id => 50, same_s => 0.5 }, C => { source => 'Y', source_id => 51 });
(undef, $s) = with(2, \%dh, [ cr('A', 'D', 10, 30) ], pedigree => { 1 => { female => { stock_id => 50 } }, 2 => { female => { stock_id => 50 } }, 3 => { female => { stock_id => 51 } } });
is($s->{AB}->{relation}, 'same 4x clone', 'two dihaploids of one clone');
like($s->{AB}->{reason}, qr/of X: 50% of such pairs/, 'chance of the same S genotype from the S alleles of the clone');
like($s->{BA}->{reason}, qr/at least 17%/, 'or its minimum');
is($s->{AC}->{relation}, 'none', 'dihaploids of two clones are not related');
ok($s->{DB}->{rank} > $s->{BD}->{rank}, 'an untested dihaploid is better the female');
like($s->{DB}->{reason}, qr/male sterile/, 'because most are male sterile');

done_testing();
