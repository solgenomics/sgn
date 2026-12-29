
# catalogue of trait markers: the fields and the allele to select in a protocol

use strict;
use warnings;
use Test::More;
use CXGN::Polyploid::TraitMarkers;

my $clean = \&CXGN::Polyploid::TraitMarkers::clean;
my %ok = (name => ' mk1 ', species => 'Solanum tuberosum', trait => 'PVY resistance');
my ($f, $e) = $clean->({ %ok, favorable_allele => 'a', doi => 'https://doi.org/10.1000/xyz', position => '1,234', chrom => 'chr11', reference_genome => 'DM' });
is_deeply($e, [], 'a marker');
is($f->{name}, 'mk1', 'trimmed');
is($f->{favorable_allele}, 'A', 'nucleotide in capitals');
is($f->{doi}, '10.1000/xyz', 'DOI without its address');
is($f->{position}, 1234, 'position');
is($f->{status}, 'candidate', 'a candidate until something else is said');
is($f->{gene}, undef, 'empty fields are undefined');
my $bad = sub { my (undef, $x) = $clean->({ %ok, @_ }); return join(' ', @$x); };
like($bad->(trait => ' '), qr/Give the trait/, 'the trait is needed');
like($bad->(name => 'a b'), qr/cannot have spaces/, 'a name that the marker fields can hold');
like($bad->(status => 'published'), qr/citation or DOI/, 'published needs its reference');
is($bad->(status => 'published', citation => 'Someone 2020'), '', 'and passes with it');
like($bad->(status => 'x'), qr/Unknown status/, 'known status');
like($bad->(position => 5), qr/reference genome/, 'a position needs its genome');
like($bad->(doi => 'javascript:alert(1)'), qr/not a DOI/, 'a DOI');
like($bad->(ploidy => 'four'), qr/Ploidy/, 'ploidy numbers');

my $w = \&CXGN::Polyploid::TraitMarkers::wanted_of;
is($w->('G', 'A', 'G'), 'ALT', 'ALT');
is($w->('a', 'A', 'G'), 'REF', 'REF');
is($w->('C', 'A', 'G'), undef, 'the other strand is not guessed');
is($w->(undef, 'A', 'G'), undef, 'not recorded');
is($w->('321 bp band', 'A', 'G'), undef, 'a band');

is($w->('A', 'A', 'T'), undef, 'A/T does not tell the strand');
is($w->('C', 'G', 'C'), undef, 'nor C/G');

# sequences
($f, $e) = $clean->({ %ok, favorable_allele => 'a', sequence => 'acgt [g/a] ttn' });
is_deeply($e, [], 'a sequence with its SNP');
is($f->{sequence}, 'ACGT[G/A]TTN', 'in capitals, without spaces');
is($bad->(sequence => 'ACGTAC'), '', 'an amplicon has no brackets');
is($bad->(sequence => 'ACG[-/AT]TAC'), '', 'an indel');
like($bad->(sequence => 'ACG[A/G]T[A/G]'), qr/one SNP/, 'one SNP only');
like($bad->(sequence => 'ACGXT'), qr/letters of DNA/, 'DNA only');
like($bad->(sequence => 'ACG[A/G]T', favorable_allele => 'C'), qr/not in the brackets/, 'the wanted allele is one of the two');
my $o = \&CXGN::Polyploid::TraitMarkers::other_strand;
is($o->('A', 'AC[G/A]T', 'C', 'T'), 'T', 'the other strand');
is($o->('A', 'AC[G/A]T', 'C', 'G'), undef, 'other alleles');
is($o->('A', undef, 'C', 'T'), undef, 'without a sequence it is not known');

done_testing();
