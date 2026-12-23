
# Tests of CXGN::Polyploid: polyploid GT calls -> ALT allele dosage, and the
# source of a trait (field, NIRS, imagery, image analysis)

use strict;
use warnings;
use Test::More;
use lib 'lib';

use_ok('CXGN::Polyploid', qw(gt_to_dosage trait_source));

my @cases = (
    # GT, ploidy, dosage, problem, alleles
    [ '0/0/1/1', 4, 2, undef, 4, 'tetraploid duplex is ALT dosage 2' ],
    [ '0/0/0/0', 4, 0, undef, 4, 'nulliplex is dosage 0' ],
    [ '1/1/1/1', 4, 4, undef, 4, 'quadruplex is dosage 4' ],
    [ '0|1|1|1', 4, 3, undef, 4, 'phased calls are read too' ],
    [ '0/0/0/1/1/1', 6, 3, undef, 6, 'hexaploid triplex' ],
    [ '0/1', 2, 1, undef, 2, 'diploid heterozygote' ],
    [ './././.', 4, undef, undef, 4, 'missing call stays missing, not 0' ],
    [ '.', 4, undef, undef, 1, 'single dot is missing' ],
    [ '0/./1/1', 4, undef, 'partly_missing', 4, 'partly missing call is missing' ],
    [ '0/0/1/2', 4, undef, 'multi_allelic_calls', 4, 'multi-allelic call is refused' ],
    [ '0/1', 4, undef, 'other_ploidy', 2, 'diploid-style call of a tetraploid is refused' ],
    [ '0/0/1/1', 6, undef, 'other_ploidy', 4, 'tetraploid call at ploidy 6 is refused' ],
);
foreach my $c (@cases) {
    my ($gt, $ploidy, $dose, $problem, $n, $name) = @$c;
    my ($d, $p, $na) = gt_to_dosage($gt, $ploidy);
    is($d, $dose, "$name (dosage)");
    is($p, $problem, "$name (problem)");
    is($na, $n, "$name (alleles)");
}
my ($d, $p, $n) = gt_to_dosage(undef, 4);
ok(!defined($d) && !defined($p) && $n == 0, 'no GT at all');
($d, $p, $n) = gt_to_dosage('NA', 4);
ok(!defined($d) && !defined($p), 'NA GT');

is(trait_source('dry matter content predicted from NIRS|CO_334:0000001'), 'nirs', 'NIRS trait');
is(trait_source('fresh root yield|CO_334:0000013', 'cassava_trait'), 'field', 'field trait');
is(trait_source('NDVI vegetative index|TIME:0000001'), 'imagery', 'drone vegetative index');
is(trait_source('canopy cover from orthophoto'), 'imagery', 'canopy cover');
is(trait_source('lesion count from image'), 'image_analysis', 'image analysis trait');
is(trait_source('tuber length', 'potato_trait'), 'field', 'plain tuber trait');
is(trait_source('protein', 'nirs_predictions'), 'nirs', 'NIRS by cv name');

done_testing();
