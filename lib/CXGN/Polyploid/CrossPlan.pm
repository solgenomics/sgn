package CXGN::Polyploid::CrossPlan;

=head1 NAME

CXGN::Polyploid::CrossPlan - which potato parents can be crossed, from the crossing records

=head1 SYNOPSIS

  my $cp = CXGN::Polyploid::CrossPlan->new({ schema => $schema });
  my $records = $cp->records(\@stock_ids);
  my $plan = CXGN::Polyploid::CrossPlan::analyse($records,
      [ { stock_id => 1, name => 'A', ploidy => 2 }, ... ], { ploidy => 2, min_flowers => 10 });

=head1 DESCRIPTION

First step of "Plan a mapping cross" (/tools/polyploid). Four things are
checked for every pair: the ploidy level, the endosperm balance number (EBN),
the S genotype and the crosses already made (flowers pollinated, fruits,
seeds, progeny). EBN and S genotypes are optional (stock properties
endosperm_balance_number and s_locus_genotype): what is not recorded is
reported as unknown, never guessed.

Rules (potato, gametophytic self-incompatibility):

=over

=item * a cross with no result recorded is not a failure: it is ignored;

=item * a failure counts only with enough pollinations (min_flowers; a failed
cross without a flower count is worth a third of it), and it is explained only
when both parents are proven fertile in other crosses;

=item * diploids (2x): two fertile parents that fail together probably carry the
same S genotype. Parents linked by such failures form a group, and untested
crosses inside a group are expected to fail. Self-compatible clones (e.g. with
Sli) are never grouped, and a group with a successful cross inside is reported
as contradictory and predicts nothing;

=item * tetraploids (4x): pollen with two different S alleles is not rejected, so
S alleles seldom block a cross. No group is made; a failure points to
fertility;

=item * crosses between ploidy levels or EBN are left out of the evidence: they
fail because of the endosperm, which says nothing about S alleles or
fertility. A pair with different ploidy is no mapping family; a pair with
different EBN is not expected to set seed (except through 2n gametes);

=item * with both S genotypes recorded, the share of pollen that is accepted is
computed: a pollen grain is rejected when its S allele is in the style, unless
the pollen is diploid with two different alleles, or the male is
self-compatible (Sli acts in the pollen). It replaces the group prediction.

=back

Half-compatible crosses (one shared S allele) set seed, so only S genotypes
tell them from fully compatible ones. Their progeny are distorted around the S
locus (chromosome 1).

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=cut

use strict;
use warnings;
use Moose;
use JSON::XS;
use CXGN::Polyploid;

has 'schema' => (isa => 'Bio::Chado::Schema', is => 'rw', required => 1);

# best first; crosses of the last three are not recommended
our %RANK = (works => 1, expected => 2, unknown => 3, few => 4, same_group => 5, fertility => 5, failed => 6, incompatible => 6, ebn => 7, ploidy => 8);

# EBN of species confirmed in the literature (Johnston et al. 1980 and later
# work); every other species needs endosperm_balance_number recorded
our %SPECIES_EBN = ('solanum tuberosum' => { 2 => 2, 4 => 4 }, 'solanum chacoense' => { 2 => 2 }, 'solanum commersonii' => { 2 => 1 });

=head1 FUNCTIONS

=head2 counts_of(\%properties)

Flowers, fruits and seeds of a cross from its properties (sgn.conf
cross_properties, so the names differ between databases); undef when not
recorded or not a number. Of several seed counts the largest is used.

=cut

sub counts_of {
    my $props = shift || {};
    my %c = (flowers => undef, fruits => undef, seeds => undef);
    foreach my $k (keys %$props) {
        my $v = $props->{$k};
        next if !defined $v || ref $v || $v !~ /^\s*\d+(?:\.\d+)?\s*$/;
        next if $k =~ /date|non-?viable|bad|days/i;
        my $what = $k =~ /flowers/i ? 'flowers' : $k =~ /\b(?:fruits|berries)\b/i ? 'fruits' : $k =~ /\bseeds\b/i ? 'seeds' : next;
        $c{$what} = $v + 0 if !defined $c{$what} || $v > $c{$what};
    }
    return \%c;
}

=head2 ebn_of($recorded, $species, $ploidy)

The recorded EBN, or that of the species at this ploidy, or undef.

=cut

sub ebn_of {
    my ($recorded, $species, $ploidy) = @_;
    return $1 + 0 if ($recorded // '') =~ /^\s*(\d+)\s*(?:EBN)?\s*$/i;
    my ($sp) = lc($species // '') =~ /^\s*(\S+ \S+)/;
    return $sp && $ploidy ? ($SPECIES_EBN{$sp} || {})->{$ploidy} : undef;
}

=head2 s_alleles($genotype, $ploidy)

S alleles of a genotype written S1S2, S1/S2 or S1 S1 S2 S3; undef when there
is not one allele per chromosome copy.

=cut

sub s_alleles {
    my ($g, $ploidy) = @_;
    $g //= '';
    $g =~ s/^\s+|\s+$//g;
    my @a = map { uc } $g =~ m{[/,;|\s]} ? (grep { $_ ne '' } split m{[/,;|\s]+}, $g) : ($g =~ /(s[^s]+)/gi);
    return @a == ($ploidy || 0) ? \@a : undef;
}

=head2 pollen_accepted(\@female_alleles, \@male_alleles, $male_self_compatible)

Share of the pollen (0 to 1) that the style accepts, from the S alleles of two
diploids or two tetraploids (random chromosome segregation).

=cut

sub pollen_accepted {
    my ($f, $m, $sc) = @_;
    return 1 if $sc;
    my %style = map { $_ => 1 } @$f;
    return scalar(grep { !$style{$_} } @$m) / @$m if @$m == 2;
    my ($ok, $n) = (0, 0);
    foreach my $i (0 .. $#$m) {
        foreach my $j ($i + 1 .. $#$m) {
            $n++;
            $ok++ if $m->[$i] ne $m->[$j] || !$style{ $m->[$i] };
        }
    }
    return $ok / $n;
}

=head2 relation(\%pedigree, $id1, $id2)

How two accessions are related by their recorded parents (CXGN::Polyploid
pedigree_of): parent and offspring, full sibs, half sibs, none (no parent in
common) or unknown (a pedigree is missing). One generation only.

=cut

sub relation {
    my ($ped, $x, $y) = @_;
    my ($px, $py) = map { my $d = $ped->{$_} || {}; my %h = map { $_->{stock_id} => 1 } grep { $_ } @$d{qw(female male)}; \%h } ($x, $y);
    return 'parent and offspring' if $px->{$y} || $py->{$x};
    my $common = grep { $py->{$_} } keys %$px;
    return 'full sibs' if $common && $common == keys %$px && $common == keys %$py && $ped->{$x}->{male} && $ped->{$y}->{male};
    return 'half sibs' if $common;
    return %$px && %$py ? 'none' : 'unknown';
}

=head2 outcome(\%record)

'success' (seeds or progeny; fruits when the seeds were not recorded),
'fail' (a zero was recorded) or undef (nothing recorded).

=cut

sub outcome {
    my $r = shift;
    return 'success' if ($r->{progeny} || 0) > 0 || ($r->{seeds} || 0) > 0;
    return 'fail' if defined $r->{seeds};
    return if !defined $r->{fruits};
    return $r->{fruits} > 0 ? 'success' : 'fail';
}

sub _add {
    my ($e, $r, $o, $min) = @_;
    $e->{n}++;
    if (!$o) { $e->{n_no_result}++; return; }
    $e->{"n_$o"}++;
    $e->{$_} += $r->{$_} || 0 for qw(flowers fruits seeds progeny);
    $e->{fail_units} += defined $r->{flowers} ? $r->{flowers} : $min / 3 if $o eq 'fail';
    if ($r->{flowers} && defined $r->{seeds}) {
        $e->{rate_flowers} += $r->{flowers};
        $e->{rate_seeds} += $r->{seeds};
    }
    return;
}

sub _evidence {
    my $e = shift || {};
    return {
        (map { $_ => ($e->{$_} || 0) + 0 } qw(n n_success n_fail n_no_result flowers fruits seeds progeny)),
        seeds_per_flower => $e->{rate_flowers} ? $e->{rate_seeds} / $e->{rate_flowers} : undef,
    };
}

=head2 analyse(\@records, \@candidates, \%options)

Candidates: stock_id, name, ploidy (taken as the ploidy of the family when
undef), ebn, s_genotype and, for a dihaploid, source (name of its 4x clone),
source_id and same_s (chance that two dihaploids of the clone have the same S
genotype). Options: ploidy (2 or 4), min_flowers (10), pedigree
(CXGN::Polyploid pedigree_of the candidates, without the haploid inducers: see
CXGN::Polyploid::Dihaploid). Returns

  parents     [{stock_id, name, ploidy, female, male, self, group, evidence...}]
              female / male: proven, suspect or unknown;
              self: compatible, incompatible or unknown, from the selfing
              records; self_pollen: share of its own pollen that is accepted by
              the S rule (2x: 0 unless self-compatible; 4x: from the S
              genotype); self_conflict: records and rule disagree
  directions  [{female, male, status, reason, evidence, pollen, relation}]
              (stock ids; pollen: share accepted by the S genotypes)
  groups      [{id, members, conflict}]
  counts      records used and left out
  seeds_per_flower  over every record used

=cut

sub analyse {
    my ($records, $candidates, $opt) = @_;
    my $ploidy = $opt->{ploidy} || 4;
    my $min = $opt->{min_flowers} || 10;
    my $eps = 1e-6;
    my %n = (used => 0, no_result => 0, other_ploidy => 0, other_ebn => 0, no_male => 0);
    my $ped = $opt->{pedigree} || {};
    my (%pair, %across, %fem, %mal, $rf, $rs);

    foreach my $r (@$records) {
        my $type = lc($r->{type} || '');
        next if $type =~ /haploid/;
        my ($f, $m) = @$r{qw(female_id male_id)};
        next if !$f;
        # the pollen parent is not known in these crosses
        $m = undef if $type =~ /open|polycross/;
        $m = $f if !$m && $type =~ /self/;
        my $o = outcome($r);
        my $why = (grep { $_ && $_ != $ploidy } ($r->{female_ploidy}, $m ? $r->{male_ploidy} : undef)) ? 'other_ploidy'
            : $m && $r->{female_ebn} && $r->{male_ebn} && $r->{female_ebn} != $r->{male_ebn} ? 'other_ebn' : undef;
        if ($why) {
            $n{$why}++;
            _add($across{$f}->{$m} ||= {}, $r, $o, $min) if $m;
            next;
        }
        $n{ $o ? 'used' : 'no_result' }++;
        if (!$m) {
            $n{no_male}++;
            $fem{$f}->{success}++ if ($o || '') eq 'success';
            next;
        }
        _add($pair{$f}->{$m} ||= {}, $r, $o, $min);
        if ($r->{flowers} && defined $r->{seeds}) { $rf += $r->{flowers}; $rs += $r->{seeds}; }
        if (($o || '') eq 'success') { $fem{$f}->{success}++; $mal{$m}->{success}++; }
    }
    my $works = sub { my $e = ($pair{$_[0]} || {})->{$_[1]}; return $e && $e->{n_success} };
    my $clear = sub { my $e = ($pair{$_[0]} || {})->{$_[1]}; return $e && !$e->{n_success} && ($e->{fail_units} || 0) >= $min - $eps };

    # a parent is suspect when it never set (or sired) seed although it was
    # crossed enough with two or more partners that are proven fertile
    foreach my $f (keys %pair) {
        foreach my $m (keys %{ $pair{$f} }) {
            next if $f == $m || !$clear->($f, $m);
            $fem{$f}->{fail}++ if ($mal{$m} || {})->{success};
            $mal{$m}->{fail}++ if ($fem{$f} || {})->{success};
        }
    }
    my $state = sub { my $x = shift || {}; return $x->{success} ? 'proven' : ($x->{fail} || 0) >= 2 ? 'suspect' : 'unknown' };

    my (%par, @parents);
    foreach my $c (@$candidates) {
        my $id = $c->{stock_id};
        my %p = (%$c, level => $c->{ploidy} || $ploidy, s_alleles => s_alleles($c->{s_genotype}, $c->{ploidy} || $ploidy), female => $state->($fem{$id}), male => $state->($mal{$id}), self => 'unknown', group => undef);
        if ($works->($id, $id)) { $p{self} = 'compatible'; }
        elsif ($clear->($id, $id) && $p{female} eq 'proven' && $p{male} eq 'proven') { $p{self} = 'incompatible'; }
        # by the S rule: a diploid rejects all its own pollen (each allele is in
        # its style), a tetraploid accepts the pollen with two different alleles
        $p{self_pollen} = $p{level} == 2 ? ($p{self} eq 'compatible' ? 1 : 0)
            : $p{level} == 4 && $p{s_alleles} ? pollen_accepted($p{s_alleles}, $p{s_alleles}) : undef;
        $p{self_conflict} = ($p{self} eq 'compatible' && defined $p{self_pollen} && !$p{self_pollen}) || ($p{self} eq 'incompatible' && $p{self_pollen}) ? 1 : 0;
        $p{self_evidence} = _evidence(($pair{$id} || {})->{$id});
        $par{$id} = \%p;
        push @parents, \%p;
    }
    my @ids = map { $_->{stock_id} } @parents;

    my $pollen = sub {
        my ($F, $M) = @par{@_};
        return $F->{s_alleles} && $M->{s_alleles} && $F->{level} == $M->{level} ? pollen_accepted($F->{s_alleles}, $M->{s_alleles}, $M->{self} eq 'compatible') : undef;
    };

    # same S genotype (diploids): fertile parents, not self-compatible, that
    # fail together and never worked in either direction
    my $s_fail = sub {
        my ($f, $m) = @_;
        return $ploidy == 2 && $f != $m && $clear->($f, $m) && !$works->($m, $f)
            && $par{$f}->{female} eq 'proven' && $par{$m}->{male} eq 'proven'
            && $par{$f}->{self} ne 'compatible' && $par{$m}->{self} ne 'compatible' && !$pollen->($f, $m);
    };
    my %root = map { $_ => $_ } @ids;
    my $find = sub { my $x = shift; $x = $root{$x} while $root{$x} != $x; return $x };
    foreach my $f (@ids) {
        foreach my $m (@ids) { $root{ $find->($f) } = $find->($m) if $s_fail->($f, $m); }
    }
    my (%members, @groups);
    push @{ $members{ $find->($_) } }, $_ for @ids;
    foreach my $g (sort { $par{ $a->[0] }->{name} cmp $par{ $b->[0] }->{name} } grep { @$_ > 1 } values %members) {
        my @bad;
        foreach my $f (@$g) { push @bad, map { "$par{$f}->{name} x $par{$_}->{name}" } grep { $_ != $f && $works->($f, $_) } @$g; }
        my $id = 'G' . (@groups + 1);
        push @groups, { id => $id, members => [ map { $par{$_}->{name} } @$g ], conflict => \@bad };
        $par{$_}->{group} = $id for @$g;
    }
    my %conflict = map { $_->{id} => scalar @{ $_->{conflict} } } @groups;

    my @dir;
    foreach my $f (@ids) {
        foreach my $m (@ids) {
            next if $f == $m;
            my ($F, $M) = @par{ $f, $m };
            my $e = ($pair{$f} || {})->{$m};
            my $acc = $pollen->($f, $m);
            my $ebn = $F->{ebn} && $M->{ebn} && $F->{ebn} != $M->{ebn};
            my ($s, $why);
            if ($F->{level} != $M->{level} || $F->{level} != $ploidy) {
                $e = ($across{$f} || {})->{$m} if $F->{level} != $M->{level} || !$e;
                ($s, $why) = ('ploidy', $F->{level} == $M->{level} ? "Both are $F->{level}x: plan this family at $F->{level}x."
                    : "$F->{level}x x $M->{level}x: no mapping family (MAPpoly needs two parents of the same ploidy)."
                    . ($ebn ? " EBN $F->{ebn} x $M->{ebn}: most seed aborts, except from 2n gametes." : '')
                    . ($F->{level} == 4 && $M->{level} == 2 ? ' If the male is a haploid inducer, the cross gives dihaploids: see Induce dihaploids.' : ''));
                $why .= ' It set seed before.' if $e && $e->{n_success};
            } elsif ($ebn) {
                $e = ($across{$f} || {})->{$m} || $e;
                ($s, $why) = ('ebn', "Different EBN ($F->{ebn} x $M->{ebn}): the endosperm fails and seed aborts, except from 2n gametes."
                    . ($e && $e->{n_success} ? ' It set seed before: check the ploidy of that progeny.' : ''));
            } elsif ($works->($f, $m)) {
                ($s, $why) = ('works', 'Set seed before.');
            } elsif ($clear->($f, $m)) {
                if ($s_fail->($f, $m)) {
                    ($s, $why) = ('incompatible', 'Failed although both parents are fertile in other crosses: probably the same S genotype.');
                } elsif (defined $acc && !$acc) {
                    ($s, $why) = ('incompatible', 'Failed, and the S genotypes explain it: every pollen grain carries an S allele of the female.');
                } elsif ($works->($m, $f)) {
                    ($s, $why) = ('failed', 'Failed in this direction; the reciprocal set seed. Use the reciprocal.');
                } elsif ($F->{female} eq 'proven' && $M->{male} eq 'proven') {
                    ($s, $why) = ('failed', $ploidy == 2 ? 'Failed although both parents are fertile; one is self-compatible, so S alleles may not be the cause.'
                                                         : 'Failed although both parents are fertile. S alleles seldom block 4x crosses: check flowering and pollination conditions.');
                } else {
                    ($s, $why) = ('failed', 'Failed; the cause is unclear because '
                        . join(' and ', ($F->{female} ne 'proven' ? 'the female never set seed' : ()), ($M->{male} ne 'proven' ? 'the male never sired seed' : ())) . ' in the records.');
                }
            } elsif (defined $acc && !$acc) {
                ($s, $why) = ('incompatible', 'S genotypes: every pollen grain carries an S allele of the female.');
            } elsif ($M->{male} eq 'suspect' || $F->{female} eq 'suspect') {
                ($s, $why) = ('fertility', join(' ', ($M->{male} eq 'suspect' ? 'The male never sired seed on fertile females: possible male sterility.' : ()),
                                                     ($F->{female} eq 'suspect' ? 'The female never set seed with fertile males.' : ())));
            } elsif ($F->{group} && ($M->{group} || '') eq $F->{group} && !$conflict{ $F->{group} } && !defined $acc && !$works->($m, $f)) {
                ($s, $why) = ('same_group', "Untested, but both are in incompatibility group $F->{group}.");
            } elsif ($e && $e->{n_fail}) {
                ($s, $why) = ('few', 'No seed so far, with too few pollinations to conclude.');
            } elsif ($F->{female} eq 'proven' && $M->{male} eq 'proven') {
                ($s, $why) = ('expected', $works->($m, $f) ? 'Not tested in this direction; the reciprocal set seed.' : 'Not tested; both parents are fertile in other crosses.');
            } else {
                ($s, $why) = ('unknown', 'Not enough records: ' . join(' and ', ($F->{female} ne 'proven' ? 'the female' : ()), ($M->{male} ne 'proven' ? 'the male' : ())) . ' not proven fertile.');
            }
            my $rel = relation($ped, $f, $m);
            my $same_clone = $F->{source_id} && $M->{source_id} && $F->{source_id} == $M->{source_id};
            $rel = 'same 4x clone' if $same_clone;
            my $rank = $RANK{$s};
            if ($s !~ /^(?:ploidy|ebn)$/) {
                $why .= ' The S genotypes say it should fail: check them, or the cross record.' if $s eq 'works' && defined $acc && !$acc;
                $why .= ' One S allele is shared: half of the pollen is accepted, and markers near the S locus (chromosome 1) will be distorted.' if $ploidy == 2 && $acc && $acc < 1;
                $why .= ' Full sibs: at least 1 in 4 such pairs has the same S genotype.' if $ploidy == 2 && $rel eq 'full sibs' && !defined $acc && $s =~ /^(?:expected|unknown|few)$/;
            }
            if ($same_clone && !defined $acc && $s =~ /^(?:expected|unknown|few)$/) {
                $why .= sprintf(' Both are dihaploids of %s: %s%.0f%% of such pairs have the same S genotype.', $F->{source}, $M->{same_s} ? '' : 'at least ', 100 * ($M->{same_s} || 1 / 6));
            }
            if ($M->{source_id} && $M->{male} eq 'unknown' && $s =~ /^(?:unknown|few)$/) {
                # the other direction first
                $rank += 0.2;
                $why .= ' The male is a dihaploid, and most are male sterile: check its pollen, or use it as the female.';
            }
            push @dir, { female => $f + 0, male => $m + 0, status => $s, rank => $rank, reason => $why, evidence => _evidence($e), pollen => $acc, relation => $rel };
        }
    }
    return { ploidy => $ploidy + 0, min_flowers => $min + 0, parents => \@parents, directions => \@dir, groups => \@groups, counts => \%n,
             seeds_per_flower => $rf ? $rs / $rf : undef };
}

=head1 METHODS

=head2 crossability(\@stock_ids)

EBN and S genotype of accessions: {stock_id => {species, ploidy, ebn,
s_genotype}}; ploidy is the recorded one, or $default_ploidy when given.

=cut

sub crossability {
    my ($self, $ids, $default_ploidy) = @_;
    my @ids = grep { defined && /^\d+$/ } @{ $ids || [] };
    return {} if !@ids;
    my $rows = $self->schema->storage->dbh->selectall_arrayref(
        "SELECT s.stock_id, o.species, t.name, p.value FROM stock s LEFT JOIN organism o ON o.organism_id = s.organism_id
           LEFT JOIN (stockprop p JOIN cvterm t ON t.cvterm_id = p.type_id AND t.name IN ('endosperm_balance_number', 's_locus_genotype')
                      JOIN cv ON cv.cv_id = t.cv_id AND cv.name = 'stock_property') ON p.stock_id = s.stock_id
          WHERE s.stock_id = ANY(?) ORDER BY p.rank DESC", undef, \@ids);
    my $ploidy = CXGN::Polyploid->new({ schema => $self->schema })->ploidy_of(\@ids);
    my (%out, %rec);
    foreach my $r (@$rows) {
        $out{ $r->[0] } ||= { species => $r->[1], ploidy => $ploidy->{ $r->[0] } || $default_ploidy };
        $rec{ $r->[0] }->{ $r->[2] } = $r->[3] if $r->[2];
    }
    foreach my $id (keys %out) {
        my $x = $out{$id};
        $x->{ebn} = ebn_of($rec{$id}->{endosperm_balance_number}, $x->{species}, $x->{ploidy});
        $x->{s_genotype} = $rec{$id}->{s_locus_genotype};
    }
    return \%out;
}

=head2 records(\@stock_ids)

Every cross with one of these accessions as a parent, with its counts:
[{cross_id, name, type, female_id, male_id, female, male, female_ploidy,
male_ploidy, female_ebn, male_ebn, flowers, fruits, seeds, progeny}].

=cut

sub records {
    my ($self, $ids) = @_;
    my @ids = grep { defined && /^\d+$/ } @{ $ids || [] };
    return [] if !@ids;
    my $rows = $self->schema->storage->dbh->selectall_arrayref(
        "WITH t AS (SELECT c.name, c.cvterm_id FROM cvterm c JOIN cv ON cv.cv_id = c.cv_id
                     WHERE (cv.name = 'stock_relationship' AND c.name IN ('female_parent', 'male_parent', 'offspring_of'))
                        OR (cv.name = 'stock_type' AND c.name = 'cross')
                        OR (cv.name = 'stock_property' AND c.name = 'crossing_metadata_json')),
              x AS (SELECT DISTINCT r.object_id AS id FROM stock_relationship r
                     WHERE r.subject_id = ANY(?) AND r.type_id IN (SELECT cvterm_id FROM t WHERE name IN ('female_parent', 'male_parent')))
         SELECT s.stock_id, s.uniquename, f.value, f.subject_id, m.subject_id, fs.uniquename, ms.uniquename,
                (SELECT p.value FROM stockprop p WHERE p.stock_id = s.stock_id AND p.type_id = (SELECT cvterm_id FROM t WHERE name = 'crossing_metadata_json') ORDER BY p.rank LIMIT 1),
                (SELECT count(DISTINCT o.subject_id) FROM stock_relationship o WHERE o.object_id = s.stock_id AND o.type_id = (SELECT cvterm_id FROM t WHERE name = 'offspring_of'))
           FROM x JOIN stock s ON s.stock_id = x.id AND s.is_obsolete = false AND s.type_id = (SELECT cvterm_id FROM t WHERE name = 'cross')
           JOIN stock_relationship f ON f.object_id = s.stock_id AND f.type_id = (SELECT cvterm_id FROM t WHERE name = 'female_parent')
           JOIN stock fs ON fs.stock_id = f.subject_id
           LEFT JOIN stock_relationship m ON m.object_id = s.stock_id AND m.type_id = (SELECT cvterm_id FROM t WHERE name = 'male_parent')
           LEFT JOIN stock ms ON ms.stock_id = m.subject_id
          ORDER BY s.uniquename", undef, \@ids);
    my %par = map { $_ => 1 } grep { defined } map { @$_[3, 4] } @$rows;
    my $info = $self->crossability([ keys %par ]);
    my (@out, %seen);
    foreach my $r (@$rows) {
        next if $seen{ $r->[0] }++;
        my $props = $r->[7] ? eval { decode_json($r->[7]) } : {};
        push @out, {
            cross_id => $r->[0], name => $r->[1], type => $r->[2], female_id => $r->[3], male_id => $r->[4], female => $r->[5], male => $r->[6],
            (map { ("female_$_" => ($info->{ $r->[3] } || {})->{$_}, "male_$_" => defined $r->[4] ? ($info->{ $r->[4] } || {})->{$_} : undef) } qw(ploidy ebn)),
            %{ counts_of(ref($props) eq 'HASH' ? $props : {}) }, progeny => $r->[8] + 0,
        };
    }
    return \@out;
}

__PACKAGE__->meta->make_immutable;

1;
