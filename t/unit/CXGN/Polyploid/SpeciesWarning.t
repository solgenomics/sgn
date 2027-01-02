use strict;
use warnings;
use Test::More;
use CXGN::Polyploid::ReferenceMaps;

my $M = 'CXGN::Polyploid::ReferenceMaps';
my $w = sub { $M->species_warning(@_) // '' };

# species that do not follow the autopolyploid model of MAPpoly
like($w->('Saccharum officinarum', 8, 'linkage_qtl'), qr/aneuploid.*not reliable/, 'sugarcane: map');
like($w->('Saccharum hybrid', 2, 'linkage_qtl'), qr/aneuploid/, 'sugarcane: at any ploidy');
like($w->('sugarcane', 10, 'gwas'), qr/aneuploid.*approximation/, 'sugarcane: GWAS');
like($w->('Fragaria x ananassa', 8, 'linkage_qtl'), qr/ploidy 8.*ploidy 2/, 'strawberry: map at 8x');
is($w->('Fragaria x ananassa', 2, 'linkage_qtl'), '', 'strawberry with diploid calls');
is($w->('Fragaria x ananassa', 8, 'gwas'), '', 'strawberry: GWAS');
is($w->($_->[0], $_->[1], 'linkage_qtl'), '', $_->[0]) for ['Solanum tuberosum', 4], ['Ipomoea batatas', 6], ['Vaccinium corymbosum', 4];
is($w->(undef, undef, 'linkage_qtl'), '', 'no species recorded');

# every map has a ploidy, or a label in its place
my @maps = @{ $M->catalogue() };
is_deeply([ map { $_->{id} } grep { !$_->{ploidy} && !$_->{ploidy_label} } @maps ], [], 'ploidy or label');
is_deeply([ map { $_->{ploidy_label} } grep { $_->{species}->[0] =~ /^Saccharum/ } @maps ], ['aneuploid'], 'sugarcane is aneuploid');

done_testing();
