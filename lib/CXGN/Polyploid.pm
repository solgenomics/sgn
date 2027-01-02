package CXGN::Polyploid;

=head1 NAME

CXGN::Polyploid - helpers of the Tools for polyploids (linkage mapping, QTL mapping and GWAS)

=head1 SYNOPSIS

  use CXGN::Polyploid qw(gt_to_dosage trait_source);

  my ($dosage, $problem, $n_alleles) = gt_to_dosage('0/0/1/1', 4);   # (2, undef, 4)

  my $poly = CXGN::Polyploid->new({ schema => $schema });
  my $families = $poly->search_families('B2721');
  my $family = $poly->family($cross_or_family_stock_id);
  my $protocol = $poly->protocol_summary($nd_protocol_id, \@stock_ids);

=head1 DESCRIPTION

Data access for /tools/polyploid: biparental families (crosses and family
names, their two parents and progeny), genotyping protocols (reference
assembly, accessions with genotypes, ploidy seen in a sample of the calls),
ploidy of accessions (stockprop ploidy_level) and the source of a trait
(field, NIRS prediction, image analysis or drone imagery).

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=cut

use strict;
use warnings;
use Moose;
use JSON::XS;
use Exporter 'import';

our @EXPORT_OK = qw(gt_to_dosage trait_source);

has 'schema' => (isa => 'Bio::Chado::Schema', is => 'rw', required => 1);

=head1 FUNCTIONS

=head2 gt_to_dosage($gt, $ploidy)

ALT allele dosage of one VCF GT call (C<0/0/1/1> -> 2). Returns
(dosage or undef, problem or undef, number of alleles in the call). The
problem is one of partly_missing, multi_allelic_calls, other_ploidy; a fully
missing call has no problem and an undef dosage. Missing is never 0.

=cut

sub gt_to_dosage {
    my ($gt, $ploidy) = @_;
    return (undef, undef, 0) if !defined $gt || $gt eq '' || $gt eq 'NA';
    my @a = split /[\/|]/, $gt;
    my $n = scalar(@a);
    my $n_missing = grep { $_ eq '.' || $_ eq '' } @a;
    return (undef, undef, $n) if $n_missing == $n;
    return (undef, 'partly_missing', $n) if $n_missing;
    return (undef, 'multi_allelic_calls', $n) if grep { $_ !~ /^[01]$/ } @a;
    return (undef, 'other_ploidy', $n) if $ploidy && $n != $ploidy;
    my $d = grep { $_ eq '1' } @a;
    return ($d, undef, $n);
}

=head2 trait_source($trait_name, $cv_name)

Where the values of a trait come from: 'nirs' (predicted from NIRS spectra),
'imagery' (drone imagery: vegetative indices, canopy cover...),
'image_analysis' (/tools/image_analysis) or 'field'. Used to label the traits
so that NIRS and image based phenotypes can be mapped like any other trait.

=cut

sub trait_source {
    my ($name, $cv) = @_;
    $name //= '';
    $cv //= '';
    return 'nirs' if $name =~ /\bnirs\b|near[- ]infrared|spectr/i || $cv =~ /nirs/i;
    return 'imagery' if $name =~ /\b(ndvi|ndre|tgi|vari|gndvi|savi|evi|ccc)\b|vegetative index|canopy cover|drone|uav|orthophoto|thermal image|plant height from|imagery/i;
    return 'image_analysis' if $name =~ /image analysis|\bimage\b|pixel|lesion count|spot count|seed count|area from image/i;
    return 'field';
}

=head1 METHODS

=head2 search_families($text, $limit)

Crosses and family names whose name contains $text, with their parents and
number of progeny: [{stock_id, name, type, female, male, n_progeny}].

=cut

sub search_families {
    my ($self, $text, $limit) = @_;
    $limit ||= 30;
    my $dbh = $self->schema->storage->dbh;
    my $q = "SELECT s.stock_id, s.uniquename, t.name,
               (SELECT p.uniquename FROM stock_relationship r JOIN stock p ON p.stock_id = r.subject_id
                  JOIN cvterm rt ON rt.cvterm_id = r.type_id WHERE r.object_id = s.stock_id AND rt.name = 'female_parent' LIMIT 1),
               (SELECT p.uniquename FROM stock_relationship r JOIN stock p ON p.stock_id = r.subject_id
                  JOIN cvterm rt ON rt.cvterm_id = r.type_id WHERE r.object_id = s.stock_id AND rt.name = 'male_parent' LIMIT 1)
             FROM stock s JOIN cvterm t ON t.cvterm_id = s.type_id
             WHERE t.name IN ('cross', 'family_name') AND s.is_obsolete = false AND s.uniquename ILIKE ?
             ORDER BY s.uniquename LIMIT ?";
    my $h = $dbh->prepare($q);
    $h->execute('%' . ($text // '') . '%', $limit);
    my @out;
    while (my ($id, $name, $type, $female, $male) = $h->fetchrow_array()) {
        push @out, { stock_id => $id, name => $name, type => $type, female => $female, male => $male };
    }
    foreach my $f (@out) {
        $f->{n_progeny} = scalar(@{ $self->_progeny($f->{stock_id}, $f->{type}) });
    }
    return \@out;
}

=head2 protocol_samples($protocol_id)

Every accession genotyped in a protocol (a tissue sample counts as its
accession): [[stock_id, name], ...] sorted by name.

=cut

sub protocol_samples {
    my ($self, $protocol_id) = @_;
    my $rows = $self->schema->storage->dbh->selectall_arrayref(
        "SELECT DISTINCT a.stock_id, a.uniquename
           FROM nd_experiment_protocol nep
           JOIN nd_experiment_stock nes ON nes.nd_experiment_id = nep.nd_experiment_id
           LEFT JOIN stock_relationship ts ON ts.subject_id = nes.stock_id
             AND ts.type_id = (SELECT cvterm_id FROM cvterm WHERE name = 'tissue_sample_of' LIMIT 1)
           JOIN stock a ON a.stock_id = COALESCE(ts.object_id, nes.stock_id)
          WHERE nep.nd_protocol_id = ? ORDER BY a.uniquename", undef, $protocol_id);
    return [ map { [ $_->[0], $_->[1] ] } @$rows ];
}

=head2 cross_types($stock_id)

Cross types recorded for a cross, or for the crosses of a family name (the
value of the female_parent relationship, as CXGN::Cross reads it):
{ type => number of crosses }; 'unknown' when none is recorded.

=cut

sub cross_types {
    my ($self, $stock_id) = @_;
    my $dbh = $self->schema->storage->dbh;
    my $rows = $dbh->selectall_arrayref(
        "SELECT coalesce(nullif(r.value, ''), 'unknown'), count(DISTINCT c.stock_id)
           FROM stock c JOIN cvterm ct ON ct.cvterm_id = c.type_id AND ct.name = 'cross'
           JOIN stock_relationship r ON r.object_id = c.stock_id
           JOIN cvterm rt ON rt.cvterm_id = r.type_id AND rt.name = 'female_parent'
          WHERE c.stock_id = ?
             OR c.stock_id IN (SELECT m.subject_id FROM stock_relationship m
                                 JOIN cvterm mt ON mt.cvterm_id = m.type_id AND mt.name IN ('member_of', 'cross_member_of')
                                WHERE m.object_id = ?)
          GROUP BY 1", undef, $stock_id, $stock_id);
    return { map { $_->[0] => $_->[1] + 0 } @$rows };
}

=head2 pedigree_of(\@stock_ids)

Recorded parents of accessions: { stock_id => { female => {stock_id, name},
male => {stock_id, name}, cross_type } } for those with a parent recorded.

=cut

sub pedigree_of {
    my ($self, $ids) = @_;
    my @ids = grep { defined && /^\d+$/ } @{ $ids || [] };
    return {} if !@ids;
    my $dbh = $self->schema->storage->dbh;
    my $rows = $dbh->selectall_arrayref(
        "SELECT r.object_id, rt.name, p.stock_id, p.uniquename, r.value FROM stock_relationship r
           JOIN cvterm rt ON rt.cvterm_id = r.type_id AND rt.name IN ('female_parent', 'male_parent')
           JOIN stock p ON p.stock_id = r.subject_id
          WHERE r.object_id = ANY(?)", undef, \@ids);
    my %ped;
    foreach my $r (@$rows) {
        my $k = $r->[1] eq 'female_parent' ? 'female' : 'male';
        $ped{ $r->[0] }->{$k} ||= { stock_id => $r->[2], name => $r->[3] };
        $ped{ $r->[0] }->{cross_type} = $r->[4] if $k eq 'female' && defined $r->[4] && $r->[4] ne '';
    }
    return \%ped;
}

=head2 observation_units(\@names)

Plots, plants and subplots by name: [{stock_id, name, type}], in the order
given; names that are not observation units are left out.

=cut

sub observation_units {
    my ($self, $names) = @_;
    my @n = grep { defined && $_ ne '' } @{ $names || [] };
    return [] if !@n;
    my $rows = $self->schema->storage->dbh->selectall_arrayref(
        "SELECT s.stock_id, s.uniquename, t.name FROM stock s JOIN cvterm t ON t.cvterm_id = s.type_id
          WHERE t.name IN ('plot', 'plant', 'subplot') AND s.is_obsolete = false AND s.uniquename = ANY(?)", undef, \@n);
    my %by = map { $_->[1] => { stock_id => $_->[0], name => $_->[1], type => $_->[2] } } @$rows;
    return [ map { $by{$_} || () } @n ];
}

=head2 unit_images(\@stock_ids, $tag)

Images linked to observation units (phenome.stock_image), not obsolete,
newest first; with $tag only images with that tag (metadata.md_tag):
[{stock_id, unit, image_id, original_filename, file_ext, created, tags}].

=cut

sub unit_images {
    my ($self, $ids, $tag) = @_;
    my @ids = grep { defined && /^\d+$/ } @{ $ids || [] };
    return [] if !@ids;
    my @bind = (\@ids);
    my $tag_sql = '';
    if (defined $tag && $tag ne '') {
        $tag_sql = " AND EXISTS (SELECT 1 FROM metadata.md_tag_image ti JOIN metadata.md_tag tg ON tg.tag_id = ti.tag_id
                                  WHERE ti.image_id = i.image_id AND lower(tg.name) = lower(?))";
        push @bind, $tag;
    }
    my $rows = $self->schema->storage->dbh->selectall_arrayref(
        "SELECT si.stock_id, s.uniquename, i.image_id, i.original_filename, i.file_ext, i.create_date,
                (SELECT string_agg(tg.name, ', ') FROM metadata.md_tag_image ti JOIN metadata.md_tag tg ON tg.tag_id = ti.tag_id WHERE ti.image_id = i.image_id)
           FROM phenome.stock_image si JOIN stock s ON s.stock_id = si.stock_id
           JOIN metadata.md_image i ON i.image_id = si.image_id AND coalesce(i.obsolete, false) = false
          WHERE si.stock_id = ANY(?) $tag_sql
          ORDER BY s.uniquename, i.create_date DESC, i.image_id DESC", undef, @bind);
    return [ map { { stock_id => $_->[0], unit => $_->[1], image_id => $_->[2], original_filename => $_->[3],
                     file_ext => $_->[4], created => $_->[5], tags => $_->[6] } } @$rows ];
}

=head2 accession_by_name($name)

The accession with this name (uniquename, case-insensitive, or a synonym):
{stock_id, name, ploidy}, or undef.

=cut

sub accession_by_name {
    my ($self, $name) = @_;
    return undef if !defined $name || $name eq '';
    my $dbh = $self->schema->storage->dbh;
    my ($id, $uname) = $dbh->selectrow_array(
        "SELECT s.stock_id, s.uniquename FROM stock s JOIN cvterm t ON t.cvterm_id = s.type_id AND t.name = 'accession'
         WHERE s.is_obsolete = false AND lower(s.uniquename) = lower(?) LIMIT 1", undef, $name);
    if (!$id) {
        ($id, $uname) = $dbh->selectrow_array(
            "SELECT s.stock_id, s.uniquename FROM stockprop sp JOIN cvterm pt ON pt.cvterm_id = sp.type_id AND pt.name = 'stock_synonym'
               JOIN stock s ON s.stock_id = sp.stock_id JOIN cvterm t ON t.cvterm_id = s.type_id AND t.name = 'accession'
             WHERE s.is_obsolete = false AND lower(sp.value) = lower(?) LIMIT 1", undef, $name);
    }
    return undef if !$id;
    return { stock_id => $id, name => $uname, ploidy => $self->ploidy_of([$id])->{$id} };
}

=head2 families_of_accessions(\@stock_ids)

Crosses and family names whose progeny are among the given accessions (a
dataset), with the number of those progeny in the list, most first:
[{stock_id, name, type, female, male, n_in_list}].

=cut

sub families_of_accessions {
    my ($self, $ids) = @_;
    return [] if !$ids || !@$ids;
    my $dbh = $self->schema->storage->dbh;
    my $ph = join(',', map { '?' } @$ids);
    # progeny -> cross (offspring_of), and cross -> family name (member_of)
    my $q = "WITH x AS (
               SELECT o.object_id AS cross_id, o.subject_id AS acc FROM stock_relationship o
                 JOIN cvterm ot ON ot.cvterm_id = o.type_id AND ot.name = 'offspring_of'
               WHERE o.subject_id IN ($ph)),
             f AS (
               SELECT x.cross_id AS id, x.acc FROM x
               UNION
               SELECT m.object_id AS id, x.acc FROM x JOIN stock_relationship m ON m.subject_id = x.cross_id
                 JOIN cvterm mt ON mt.cvterm_id = m.type_id AND mt.name IN ('member_of', 'cross_member_of'))
             SELECT s.stock_id, s.uniquename, t.name, count(DISTINCT f.acc),
               (SELECT p.uniquename FROM stock_relationship r JOIN stock p ON p.stock_id = r.subject_id
                  JOIN cvterm rt ON rt.cvterm_id = r.type_id WHERE r.object_id = s.stock_id AND rt.name = 'female_parent' LIMIT 1),
               (SELECT p.uniquename FROM stock_relationship r JOIN stock p ON p.stock_id = r.subject_id
                  JOIN cvterm rt ON rt.cvterm_id = r.type_id WHERE r.object_id = s.stock_id AND rt.name = 'male_parent' LIMIT 1)
             FROM f JOIN stock s ON s.stock_id = f.id AND s.is_obsolete = false
               JOIN cvterm t ON t.cvterm_id = s.type_id AND t.name IN ('cross', 'family_name')
             GROUP BY s.stock_id, s.uniquename, t.name ORDER BY count(DISTINCT f.acc) DESC, s.uniquename LIMIT 50";
    my $rows = $dbh->selectall_arrayref($q, undef, @$ids);
    return [ map { { stock_id => $_->[0], name => $_->[1], type => $_->[2], n_in_list => $_->[3] + 0, female => $_->[4], male => $_->[5] } } @$rows ];
}

=head2 validated_traits(\@trial_ids)

Traits validated with the Quality Control tool (projectprop
validated_phenotype, value "trait name|...") in each trial:
{trial_id => [trait names]}.

=cut

sub validated_traits {
    my ($self, $trial_ids) = @_;
    return {} if !$trial_ids || !@$trial_ids;
    my $dbh = $self->schema->storage->dbh;
    my $ph = join(',', map { '?' } @$trial_ids);
    my $rows = $dbh->selectall_arrayref(
        "SELECT pp.project_id, pp.value FROM projectprop pp JOIN cvterm t ON t.cvterm_id = pp.type_id AND t.name = 'validated_phenotype'
         WHERE pp.project_id IN ($ph)", undef, @$trial_ids);
    my %v;
    foreach my $r (@$rows) {
        my ($trait) = split /\|/, $r->[1] // '';
        next if !defined $trait || $trait eq '';
        push @{ $v{ $r->[0] } }, $trait if !grep { $_ eq $trait } @{ $v{ $r->[0] } || [] };
    }
    return \%v;
}

=head2 family($stock_id)

Parents and progeny of a cross or a family name:
{stock_id, name, type, female => {stock_id, name, ploidy}, male => {...},
progeny => [{stock_id, name}], ploidy => ploidy of the parents when known}.
Returns undef when the stock is not a cross or a family name.

=cut

sub family {
    my ($self, $stock_id) = @_;
    my $dbh = $self->schema->storage->dbh;
    my ($name, $type) = $dbh->selectrow_array(
        "SELECT s.uniquename, t.name FROM stock s JOIN cvterm t ON t.cvterm_id = s.type_id
         WHERE s.stock_id = ? AND t.name IN ('cross', 'family_name')", undef, $stock_id);
    return undef if !$name;

    my %parent;
    my $h = $dbh->prepare(
        "SELECT rt.name, p.stock_id, p.uniquename FROM stock_relationship r
           JOIN stock p ON p.stock_id = r.subject_id JOIN cvterm rt ON rt.cvterm_id = r.type_id
         WHERE r.object_id = ? AND rt.name IN ('female_parent', 'male_parent')");
    $h->execute($stock_id);
    while (my ($rel, $pid, $pname) = $h->fetchrow_array()) {
        my $k = $rel eq 'female_parent' ? 'female' : 'male';
        $parent{$k} ||= { stock_id => $pid, name => $pname };
    }
    my $ploidy = $self->ploidy_of([ map { $_->{stock_id} } values %parent ]);
    $_->{ploidy} = $ploidy->{$_->{stock_id}} for values %parent;
    my @pl = grep { defined } map { $_->{ploidy} } values %parent;

    return {
        stock_id => $stock_id + 0,
        name => $name,
        type => $type,
        female => $parent{female},
        male => $parent{male},
        progeny => $self->_progeny($stock_id, $type),
        ploidy => (@pl && !grep { $_ != $pl[0] } @pl) ? $pl[0] : undef,
    };
}

# progeny accessions of a cross (offspring_of) or a family name (its crosses'
# progeny, member_of / cross_member_of)
sub _progeny {
    my ($self, $stock_id, $type) = @_;
    my $dbh = $self->schema->storage->dbh;
    my $q = $type eq 'family_name'
        ? "SELECT DISTINCT a.stock_id, a.uniquename FROM stock_relationship m
             JOIN cvterm mt ON mt.cvterm_id = m.type_id AND mt.name IN ('member_of', 'cross_member_of')
             JOIN stock_relationship o ON o.object_id = m.subject_id
             JOIN cvterm ot ON ot.cvterm_id = o.type_id AND ot.name = 'offspring_of'
             JOIN stock a ON a.stock_id = o.subject_id AND a.is_obsolete = false
           WHERE m.object_id = ? ORDER BY a.uniquename"
        : "SELECT a.stock_id, a.uniquename FROM stock_relationship o
             JOIN cvterm ot ON ot.cvterm_id = o.type_id AND ot.name = 'offspring_of'
             JOIN stock a ON a.stock_id = o.subject_id AND a.is_obsolete = false
           WHERE o.object_id = ? ORDER BY a.uniquename";
    my $rows = $dbh->selectall_arrayref($q, undef, $stock_id);
    return [ map { { stock_id => $_->[0], name => $_->[1] } } @$rows ];
}

=head2 ploidy_of(\@stock_ids)

Ploidy level of accessions (stockprop ploidy_level), as {stock_id => ploidy};
values that are not a whole number are ignored.

=cut

sub ploidy_of {
    my ($self, $ids) = @_;
    return {} if !$ids || !@$ids;
    my $dbh = $self->schema->storage->dbh;
    my $ph = join(',', map { '?' } @$ids);
    my $rows = $dbh->selectall_arrayref(
        "SELECT sp.stock_id, sp.value FROM stockprop sp JOIN cvterm t ON t.cvterm_id = sp.type_id
         WHERE t.name = 'ploidy_level' AND sp.stock_id IN ($ph)", undef, @$ids);
    my %p;
    foreach (@$rows) {
        my ($id, $v) = @$_;
        next if !defined $v;
        if ($v =~ /^\s*(\d+)\s*$/) { $p{$id} = $1; }
        elsif ($v =~ /^\s*dihaploid/i) { $p{$id} = 2; }
        elsif ($v =~ /^\s*(di|tri|tetra|penta|hexa|octo)ploid/i) {
            $p{$id} = { di => 2, tri => 3, tetra => 4, penta => 5, hexa => 6, octo => 8 }->{lc $1};
        }
    }
    return \%p;
}

=head2 protocols()

Genotyping protocols with their reference assembly, species, marker count
and number of genotyped accessions: [{protocol_id, name, reference_genome,
species, n_markers, n_samples}].

=cut

sub protocols {
    my $self = shift;
    my $dbh = $self->schema->storage->dbh;
    my $rows = $dbh->selectall_arrayref(
        "SELECT p.nd_protocol_id, p.name,
                pp.value->>'reference_genome_name', pp.value->>'species_name',
                COALESCE(jsonb_array_length(pp.value->'marker_names'), 0),
                (SELECT count(DISTINCT nes.stock_id) FROM nd_experiment_protocol nep
                   JOIN nd_experiment_stock nes ON nes.nd_experiment_id = nep.nd_experiment_id
                 WHERE nep.nd_protocol_id = p.nd_protocol_id)
         FROM nd_protocol p
           JOIN cvterm t ON t.cvterm_id = p.type_id AND t.name = 'genotyping_experiment'
           LEFT JOIN nd_protocolprop pp ON pp.nd_protocol_id = p.nd_protocol_id
             AND pp.type_id = (SELECT cvterm_id FROM cvterm WHERE name = 'vcf_map_details' LIMIT 1)
         ORDER BY p.name");
    return [ map { {
        protocol_id => $_->[0], name => $_->[1], reference_genome => $_->[2], species => $_->[3],
        n_markers => $_->[4] + 0, n_samples => $_->[5] + 0,
    } } @$rows ];
}

=head2 protocol_markers($protocol_id)

The markers of a genotyping protocol: [{ name, chrom, pos }] (chrom and pos
undef for old protocols, which only have the names).

=cut

sub protocol_markers {
    my ($self, $protocol_id) = @_;
    return [] if !defined $protocol_id || $protocol_id !~ /^\d+$/;
    my $dbh = $self->schema->storage->dbh;
    my $rows = $dbh->selectall_arrayref(
        "SELECT m.key, m.value->>'chrom', m.value->>'pos'
           FROM nd_protocolprop pp JOIN cvterm t ON t.cvterm_id = pp.type_id AND t.name = 'vcf_map_details_markers',
                jsonb_each(pp.value) m
          WHERE pp.nd_protocol_id = ?", undef, $protocol_id);
    $rows = $dbh->selectall_arrayref(
        "SELECT n, NULL, NULL
           FROM nd_protocolprop pp JOIN cvterm t ON t.cvterm_id = pp.type_id AND t.name = 'vcf_map_details',
                jsonb_array_elements_text(pp.value->'marker_names') n
          WHERE pp.nd_protocol_id = ?", undef, $protocol_id) if !@$rows;
    return [ map { { name => $_->[0], chrom => $_->[1], pos => $_->[2] } } @$rows ];
}

=head2 genotyped_accessions($protocol_id, \@stock_ids)

The accessions (among @stock_ids) that have genotypes in the protocol,
directly or through their tissue samples: {stock_id => 1}.

=cut

sub genotyped_accessions {
    my ($self, $protocol_id, $ids) = @_;
    return {} if !$ids || !@$ids;
    my $dbh = $self->schema->storage->dbh;
    my $ph = join(',', map { '?' } @$ids);
    my $rows = $dbh->selectall_arrayref(
        "SELECT DISTINCT COALESCE(ts.object_id, nes.stock_id)
         FROM nd_experiment_protocol nep
           JOIN nd_experiment_stock nes ON nes.nd_experiment_id = nep.nd_experiment_id
           LEFT JOIN stock_relationship ts ON ts.subject_id = nes.stock_id
             AND ts.type_id = (SELECT cvterm_id FROM cvterm WHERE name = 'tissue_sample_of' LIMIT 1)
         WHERE nep.nd_protocol_id = ? AND COALESCE(ts.object_id, nes.stock_id) IN ($ph)",
        undef, $protocol_id, @$ids);
    return { map { $_->[0] => 1 } @$rows };
}

=head2 sample_ploidy($protocol_id, $n)

What the calls of a sample of the protocol look like (first $n markers of up
to 5 genotypes): {gt => {number of alleles in GT => count}, ds_only => calls
with a DS but no GT (old uploads), max_ds => largest integer DS seen, counts =>
calls with read counts (AD, or RA and AO)}. Lets
the page warn before a job starts when the calls do not fit the ploidy.

=cut

sub sample_ploidy {
    my ($self, $protocol_id, $n) = @_;
    $n ||= 200;
    my $dbh = $self->schema->storage->dbh;
    my $rows = $dbh->selectall_arrayref(
        "SELECT gp.value FROM nd_experiment_protocol nep
           JOIN nd_experiment_genotype neg ON neg.nd_experiment_id = nep.nd_experiment_id
           JOIN genotypeprop gp ON gp.genotype_id = neg.genotype_id
         WHERE nep.nd_protocol_id = ? LIMIT 5", undef, $protocol_id);
    my %out = (gt => {}, ds_only => 0, max_ds => undef, counts => 0);
    my $json = JSON::XS->new;
    foreach my $r (@$rows) {
        my $v = eval { $json->decode($r->[0]) } or next;
        my $k = 0;
        foreach my $m (keys %$v) {
            last if $k++ >= $n;
            next if ref($v->{$m}) ne 'HASH';
            my ($gt, $ds) = @{ $v->{$m} }{qw(GT DS)};
            $out{counts}++ if ($v->{$m}->{AD} // '') =~ /^\d+,\d+/ || (($v->{$m}->{RA} // '') =~ /^\d/ && ($v->{$m}->{AO} // '') =~ /^\d/);
            if (defined $gt && $gt ne '') {
                my @a = split /[\/|]/, $gt;
                $out{gt}->{scalar(@a)}++;
            } elsif (defined $ds && $ds =~ /^\d+$/) {
                $out{ds_only}++;
                $out{max_ds} = $ds if !defined($out{max_ds}) || $ds > $out{max_ds};
            }
        }
    }
    return \%out;
}

=head2 trait_sources(\@trait_names)

{trait name => source} (see trait_source), with the cv of each trait cvterm
taken into account when the name is a Breedbase trait name (name|db:acc).

=cut

sub trait_sources {
    my ($self, $names) = @_;
    my %out;
    my $dbh = $self->schema->storage->dbh;
    foreach my $t (@{ $names || [] }) {
        my $cv = '';
        if ($t =~ /\|([A-Za-z0-9_]+):(\w+)\s*$/) {
            ($cv) = $dbh->selectrow_array(
                "SELECT cv.name FROM dbxref x JOIN db ON db.db_id = x.db_id JOIN cvterm c ON c.dbxref_id = x.dbxref_id
                   JOIN cv ON cv.cv_id = c.cv_id WHERE db.name = ? AND x.accession = ? LIMIT 1", undef, $1, $2);
        }
        $out{$t} = trait_source($t, $cv);
    }
    return \%out;
}

__PACKAGE__->meta->make_immutable;

1;
