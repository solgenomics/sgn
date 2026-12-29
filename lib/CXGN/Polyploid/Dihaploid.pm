package CXGN::Polyploid::Dihaploid;

=head1 NAME

CXGN::Polyploid::Dihaploid - dihaploids of tetraploid potato from haploid inducers

=head1 SYNOPSIS

  my ($sources, $pedigree) = CXGN::Polyploid::Dihaploid::sources($ped, \%ploidy);
  my $types = CXGN::Polyploid::Dihaploid::s_types([qw(S1 S2 S3 S4)]);
  my $dh = CXGN::Polyploid::Dihaploid->new({ schema => $schema });
  my $records = $dh->induction_records(\@clone_ids, \@inducer_ids);

=head1 DESCRIPTION

A dihaploid (2n = 2x) comes from an unfertilised egg of a 4x female pollinated
with a haploid inducer (Phureja group, e.g. IVP101, PL-4). It carries two of
the four chromosome sets of the clone and nothing of the inducer, so the
inducer recorded as its male parent is not a genetic parent.

Shares assume random chromosome segregation without double reduction.

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=cut

use strict;
use warnings;
use Moose;
use CXGN::Polyploid;
use CXGN::Polyploid::CrossPlan;

has 'schema' => (isa => 'Bio::Chado::Schema', is => 'rw', required => 1);

# names of common inducers, to suggest those present in the database
our $INDUCER_RE = '^(ivp[- _]?(35|48|101)|pl[- _]?4|(cip[- _]?)?596131[.]4)$';

=head1 FUNCTIONS

=head2 sources(\%pedigree, \%ploidy)

Finds the dihaploids of a pedigree (CXGN::Polyploid pedigree_of): 2x with a 4x
female. Returns ({stock_id => {stock_id, name} of the 4x clone}, the pedigree
without the inducers).

=cut

sub sources {
    my ($ped, $ploidy) = @_;
    my (%src, %clean);
    foreach my $id (keys %$ped) {
        my $d = $ped->{$id};
        $clean{$id} = $d;
        next if !$d->{female} || ($ploidy->{$id} || 0) != 2 || ($ploidy->{ $d->{female}->{stock_id} } || 0) != 4;
        $src{$id} = $d->{female};
        $clean{$id} = { female => $d->{female} };
    }
    return (\%src, \%clean);
}

=head2 s_types(\@alleles)

S genotypes of the dihaploids of a clone with these four S alleles:
[{type, share}], most frequent first.

=cut

sub s_types {
    my $s = shift;
    my %n;
    foreach my $i (0 .. 3) {
        foreach my $j ($i + 1 .. 3) { $n{ join('', sort($s->[$i], $s->[$j])) }++; }
    }
    return [ map { { type => $_, share => $n{$_} / 6 } } sort { $n{$b} <=> $n{$a} || $a cmp $b } keys %n ];
}

=head2 same_type_chance(\@alleles)

Chance that two dihaploids of one clone have the same S genotype (1/6 with
four different alleles, more otherwise).

=cut

sub same_type_chance {
    my $p = 0;
    $p += $_->{share}**2 for @{ s_types(shift) };
    return $p;
}

=head2 induction_ebn($clone_ebn, $inducer_ebn)

What the endosperm balance number (EBN) says of a 4x clone x inducer cross.
The endosperm needs two maternal EBN for each paternal one. Two reduced sperm
nuclei of the inducer (or one unreduced) must then balance the polar nuclei:
the EBN of the clone is twice that of the inducer (4 and 2 in S. tuberosum).
Seeds with one reduced sperm nucleus, the triploid hybrids, abort. Returns
(status, text): 'works', 'hybrids' (same EBN: normal hybrid seed is viable
too), 'fails' or 'unknown'.

=cut

sub induction_ebn {
    my ($f, $m) = @_;
    return ('unknown', 'EBN not recorded for ' . (!$f && !$m ? 'both' : !$f ? 'the clone' : 'the inducer') . ': record endosperm_balance_number.') if !$f || !$m;
    return ('works', "EBN $f x $m: seed with a dihaploid can develop; triploid hybrids abort.") if $f == 2 * $m;
    return ('hybrids', "EBN $f x $m: the same EBN, so normal hybrid seed develops and dihaploids are hard to find among it.") if $f == $m;
    return ('fails', "EBN $f x $m: the endosperm is not balanced (the clone needs twice the EBN of the inducer), most seed aborts.");
}

=head2 dihaploid_ebn($recorded, $clone_ebn)

EBN of a dihaploid: its own, or half that of its 4x clone.

=cut

sub dihaploid_ebn {
    my ($own, $clone) = @_;
    return $own if $own;
    return $clone && $clone % 2 == 0 ? $clone / 2 : undef;
}

=head2 candidates(\@accessions, \%pedigree, \%ploidy, \@inducers)

Putative dihaploids among accessions ([stock_id, name]): not recorded with
another ploidy, and without a female parent that is recorded as anything but
4x. @inducers ({stock_id, name}) are used where no male parent is recorded.
Returns (\@candidates of {stock_id, name, ploidy, clone, clone_id, inducers,
inducer_ids}, {ploidy => [names left out], female => [names left out]}).

=cut

sub candidates {
    my ($acc, $ped, $ploidy, $inducers) = @_;
    my (@out, %left);
    foreach my $x (sort { $a->[1] cmp $b->[1] } @$acc) {
        my ($id, $name) = @$x;
        my $d = $ped->{$id} || {};
        my $f = $d->{female};
        if (($ploidy->{$id} || 2) != 2) { push @{ $left{ploidy} }, $name; next; }
        if ($f && ($ploidy->{ $f->{stock_id} } || 4) != 4) { push @{ $left{female} }, $name; next; }
        my @ind = $d->{male} ? ($d->{male}) : @{ $inducers || [] };
        push @out, { stock_id => $id + 0, name => $name, ploidy => $ploidy->{$id}, clone => $f ? $f->{name} : undef, clone_id => $f ? $f->{stock_id} + 0 : undef,
                     inducers => [ map { $_->{name} } @ind ], inducer_ids => [ map { $_->{stock_id} + 0 } @ind ] };
    }
    return (\@out, \%left);
}

=head2 summarise(\@records)

Totals of induction crosses: crosses, flowers, fruits, seeds, dihaploids,
hybrids, unscreened (crosses with seed whose progeny have no ploidy recorded)
and per_flower (dihaploids per flower, over the screened crosses with a flower
count; undef without one).

=cut

sub summarise {
    my $records = shift;
    my %t = map { $_ => 0 } qw(crosses flowers fruits seeds dihaploids hybrids unscreened);
    my ($fl, $dh) = (0, 0);
    foreach my $r (@$records) {
        $t{crosses}++;
        $t{$_} += $r->{$_} || 0 for qw(flowers fruits seeds dihaploids hybrids);
        my $o = CXGN::Polyploid::CrossPlan::outcome($r);
        next if !$o;
        if ($o eq 'success' && (!$r->{progeny} || $r->{progeny} > $r->{dihaploids} + $r->{hybrids})) { $t{unscreened}++; next; }
        next if !$r->{flowers};
        $fl += $r->{flowers};
        $dh += $r->{dihaploids};
    }
    $t{per_flower} = $fl ? $dh / $fl : undef;
    return \%t;
}

=head1 METHODS

=head2 known_inducers()

Accessions of the database named like a common inducer (name or synonym).

=cut

sub known_inducers {
    my $self = shift;
    return $self->schema->storage->dbh->selectcol_arrayref(
        "SELECT DISTINCT s.uniquename FROM stock s JOIN cvterm t ON t.cvterm_id = s.type_id AND t.name = 'accession'
           LEFT JOIN stockprop p ON p.stock_id = s.stock_id AND p.type_id IN (SELECT cvterm_id FROM cvterm WHERE name = 'stock_synonym')
          WHERE s.is_obsolete = false AND (s.uniquename ~* ? OR p.value ~* ?) ORDER BY 1 LIMIT 20", undef, $INDUCER_RE, $INDUCER_RE);
}

=head2 induction_records(\@clone_ids, \@inducer_ids)

Crosses of the 4x clones, as female, with these inducers: the records of
CXGN::Polyploid::CrossPlan plus dihaploids (2x progeny) and hybrids (progeny
of any other recorded ploidy).

=cut

sub induction_records {
    my ($self, $clones, $inducers) = @_;
    my %c = map { $_ => 1 } @$clones;
    my %i = map { $_ => 1 } @$inducers;
    my @r = grep { $c{ $_->{female_id} } && $_->{male_id} && $i{ $_->{male_id} } } @{ CXGN::Polyploid::CrossPlan->new({ schema => $self->schema })->records($clones) };
    return [] if !@r;
    my $rows = $self->schema->storage->dbh->selectall_arrayref(
        "SELECT o.object_id, o.subject_id FROM stock_relationship o JOIN cvterm t ON t.cvterm_id = o.type_id AND t.name = 'offspring_of'
           JOIN stock s ON s.stock_id = o.subject_id AND s.is_obsolete = false WHERE o.object_id = ANY(?)", undef, [ map { $_->{cross_id} } @r ]);
    my $ploidy = CXGN::Polyploid->new({ schema => $self->schema })->ploidy_of([ map { $_->[1] } @$rows ]);
    my (%dh, %hy);
    foreach my $x (@$rows) {
        my $p = $ploidy->{ $x->[1] } or next;
        if ($p == 2) { $dh{ $x->[0] }++; } else { $hy{ $x->[0] }++; }
    }
    foreach my $r (@r) {
        $r->{dihaploids} = $dh{ $r->{cross_id} } || 0;
        $r->{hybrids} = $hy{ $r->{cross_id} } || 0;
    }
    return \@r;
}

__PACKAGE__->meta->make_immutable;

1;
