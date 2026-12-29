package CXGN::Polyploid::TraitMarkers;

=head1 NAME

CXGN::Polyploid::TraitMarkers - catalogue of trait markers for marker-assisted selection

=head1 SYNOPSIS

  my $tm = CXGN::Polyploid::TraitMarkers->new({ schema => $schema });
  my $list = $tm->list($protocol_id);
  my $id = $tm->save({ name => 'x', species => 'Solanum tuberosum', trait => 'PVY resistance' }, $sp_person_id);
  $tm->link($id, $protocol_id, 'marker name in the protocol', 'ALT');

=head1 DESCRIPTION

A small table of markers that can be used, or tested, for selection (patch
00216): the gene and trait, the allele to select, the reference and a status
(candidate, published, validated in this germplasm, unreliable).

The same marker has another name in another genotyping protocol, and its
favourable allele can be REF or ALT there: that is the link of the marker to
the protocol. Without a link, a marker with the same name is used when its
favourable nucleotide is the REF or the ALT of the protocol. The strand is not
guessed: if the nucleotide is neither, or the alleles are A/T or C/G (the same
on both strands), the marker must be linked by hand.

A KASP marker has the sequence around its SNP, with the alleles in brackets
(ACGT[A/G]ACGT); primers holds the primers of any assay, as text.

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=cut

use strict;
use warnings;
use Moose;
use JSON;
use Excel::Writer::XLSX;
use CXGN::File::Parse;

has 'schema' => (isa => 'Bio::Chado::Schema', is => 'rw', required => 1);

our @FIELDS = qw(name species gene trait assay primers sequence favorable_allele chrom position reference_genome ploidy citation doi germplasm status notes);
# columns of the upload template: name, field, needed, what to write, example
our @TEMPLATE = (
    ['marker_name', 'name', 1, 'Name of the marker, without spaces, commas, semicolons or "=". Once per species.', 'marker_1'],
    ['species', 'species', 1, 'Species, as in Breedbase.', 'Solanum tuberosum'],
    ['trait', 'trait', 1, 'What the marker selects for.', 'PVY resistance'],
    ['gene', 'gene', 0, 'Gene or QTL.', 'Ryadg'],
    ['favorable_allele', 'favorable_allele', 0, 'The allele to select: a nucleotide (A, C, G, T), or the band of a PCR marker. It must be one of the two alleles in the sequence.', 'A'],
    ['assay', 'assay', 0, 'KASP, SCAR, SSR, SNP array...', 'KASP'],
    ['primers', 'primers', 0, 'Primers, as text. KASP: allele 1, allele 2 and common.', 'F: ACGTACGT; R: TTGGCCAA'],
    ['sequence', 'sequence', 0, 'Sequence around the SNP, with both alleles in brackets.', 'ACGTACGT[G/A]TTGGCCAA'],
    ['chromosome', 'chrom', 0, 'Needed when there is a position.', 'chr11'],
    ['position', 'position', 0, 'Base pairs.', '1234567'],
    ['reference_genome', 'reference_genome', 0, 'Genome version of the position. Needed when there is a position.', 'DM v6.1'],
    ['ploidy', 'ploidy', 0, 'Ploidy levels where it was shown to work, separated by commas.', '2, 4'],
    ['citation', 'citation', 0, 'Authors, year, journal. A published marker needs a citation or a DOI.', 'Author et al. 2020, Journal 1:1'],
    ['doi', 'doi', 0, 'DOI of the publication.', '10.1000/example'],
    ['germplasm', 'germplasm', 0, 'Material where it was tested, and how well it worked.', '78 breeding clones'],
    ['status', 'status', 0, 'candidate (when empty), published, validated (in your germplasm) or unreliable (in your germplasm).', 'published'],
    ['notes', 'notes', 0, 'Anything else.', ''],
);
our $MAX_ROWS = 2000;
our %STATUS = map { $_ => 1 } qw(candidate published validated unreliable);

=head1 FUNCTIONS

=head2 clean(\%values)

The fields trimmed, empty ones undef: (\%fields, \@errors).

=cut

sub clean {
    my $in = shift;
    my (%f, @e);
    foreach my $k (@FIELDS) {
        my $v = $in->{$k} // '';
        $v =~ s/^\s+|\s+$//g;
        $f{$k} = $v eq '' ? undef : $v;
    }
    push @e, 'Give the ' . join(', ', map { { name => 'marker name', species => 'species', trait => 'trait' }->{$_} } grep { !defined $f{$_} } qw(name species trait)) . '.' if grep { !defined $f{$_} } qw(name species trait);
    push @e, 'The marker name cannot have spaces, commas, semicolons or "=".' if defined $f{name} && $f{name} =~ /[\s,;=]/;
    $f{status} //= 'candidate';
    push @e, 'Unknown status.' if !$STATUS{ $f{status} };
    push @e, 'A published marker needs its citation or DOI.' if $f{status} eq 'published' && !defined $f{citation} && !defined $f{doi};
    if (defined $f{position}) {
        $f{position} =~ s/,//g;
        push @e, 'The position is a number of base pairs.' if $f{position} !~ /^\d{1,12}$/;
        push @e, 'A position needs its chromosome and reference genome.' if !defined $f{chrom} || !defined $f{reference_genome};
    }
    $f{favorable_allele} = uc $f{favorable_allele} if ($f{favorable_allele} // '') =~ /^[acgt]$/;
    if (defined $f{doi}) {
        $f{doi} =~ s{^(?:https?://(?:dx\.)?doi\.org/|doi:\s*)}{}i;
        push @e, 'This is not a DOI (10.xxxx/...).' if $f{doi} !~ m{^10\.\d{4,9}/\S+$};
    }
    if (defined $f{sequence}) {
        $f{sequence} =~ s/\s+//g;
        $f{sequence} = uc $f{sequence};
        my ($a, $b) = snp_of($f{sequence});
        push @e, 'The sequence has letters of DNA only, with one SNP or indel in brackets, e.g. ACGT[A/G]ACGT.' if !defined $a && $f{sequence} !~ /^[ACGTRYSWKMBDHVN]+$/;
        push @e, "The allele to select ($f{favorable_allele}) is not in the brackets of the sequence." if defined $a && ($f{favorable_allele} // '') =~ /^[ACGT]$/ && $f{favorable_allele} ne $a && $f{favorable_allele} ne $b;
    }
    push @e, 'Ploidy levels are numbers, e.g. 2, 4.' if defined $f{ploidy} && $f{ploidy} !~ /^\d+(?:\s*,\s*\d+)*$/;
    return (\%f, \@e);
}

=head2 snp_of($sequence)

The two alleles in the brackets of ACGT[A/G]ACGT, or nothing.

=cut

sub snp_of {
    my $n = '[ACGTRYSWKMBDHVN]';
    return ($_[0] // '') =~ m{^$n*\[($n+|-)/($n+|-)\]$n*$}i ? (uc $1, uc $2) : ();
}

=head2 other_strand($favorable_allele, $sequence, $ref, $alt)

When both alleles of the sequence are those of the protocol read on the other
strand: the favourable nucleotide there. Otherwise undef.

=cut

sub other_strand {
    my ($fav, $seq, $ref, $alt) = map { uc($_ // '') } @_;
    my ($a, $b) = snp_of($seq);
    return undef if !defined $a || $fav !~ /^[ACGT]$/;
    tr/ACGT/TGCA/ for ($a, $b, $fav);
    return undef if join('', sort($a, $b)) ne join('', sort($ref, $alt));
    return $fav;
}

=head2 wanted_of($favorable_allele, $ref, $alt)

'REF', 'ALT' or undef when the nucleotide is neither (or not known), or when
the alleles are A/T or C/G and do not tell the strand.

=cut

sub wanted_of {
    my ($a, $ref, $alt) = map { uc($_ // '') } @_;
    return undef if $a eq '' || $ref eq $alt || join('', sort($ref, $alt)) =~ /^(?:AT|CG)$/;
    return $a eq $ref ? 'REF' : $a eq $alt ? 'ALT' : undef;
}

=head1 METHODS

=cut

sub _dbh { return shift->schema->storage->dbh; }

=head2 available()

False when the patch was not run on this database.

=cut

sub available {
    my $self = shift;
    return scalar $self->_dbh->selectrow_array("SELECT to_regclass('phenome.trait_marker') IS NOT NULL");
}

=head2 list($protocol_id)

Every marker with its tests. With a protocol also in_protocol: {marker_name,
wanted, linked} or undef, and problem when it is there but cannot be used.

=cut

sub list {
    my ($self, $protocol_id) = @_;
    my $dbh = $self->_dbh;
    my $rows = $dbh->selectall_arrayref("SELECT m.*, to_char(m.create_date, 'YYYY-MM-DD') AS created, p.first_name || ' ' || p.last_name AS owner
        FROM phenome.trait_marker m LEFT JOIN sgn_people.sp_person p USING (sp_person_id) ORDER BY m.trait, m.gene, m.name", { Slice => {} });
    my $tests = $dbh->selectall_arrayref("SELECT trait_marker_id, run_id, trait, source, ploidy, n, effect, r2, p_value, p_adjusted, to_char(create_date, 'YYYY-MM-DD') AS date
        FROM phenome.trait_marker_test ORDER BY create_date DESC", { Slice => {} });
    my %t;
    push @{ $t{ $_->{trait_marker_id} } }, $_ for @$tests;
    foreach my $m (@$rows) {
        delete @$m{qw(create_date modified_date)};
        $m->{tests} = $t{ $m->{trait_marker_id} } || [];
    }
    $self->_in_protocol($rows, $protocol_id) if $protocol_id;
    return $rows;
}

sub _in_protocol {
    my ($self, $rows, $protocol_id) = @_;
    my $links = $self->_dbh->selectall_hashref("SELECT trait_marker_id, marker_name, wanted FROM phenome.trait_marker_protocol WHERE nd_protocol_id = ?", 'trait_marker_id', undef, $protocol_id);
    my $in = $self->protocol_markers($protocol_id, [ map { ($links->{ $_->{trait_marker_id} } || $_)->{ $links->{ $_->{trait_marker_id} } ? 'marker_name' : 'name' } } @$rows ]);
    foreach my $m (@$rows) {
        if (my $l = $links->{ $m->{trait_marker_id} }) {
            if ($in->{ $l->{marker_name} }) { $m->{in_protocol} = { marker_name => $l->{marker_name}, wanted => $l->{wanted}, linked => JSON::true }; }
            else { $m->{problem} = "linked to $l->{marker_name}, which is not in this protocol"; }
        } elsif (my $x = $in->{ $m->{name} }) {
            my $w = wanted_of($m->{favorable_allele}, $x->{ref}, $x->{alt});
            if ($w) { $m->{in_protocol} = { marker_name => $m->{name}, wanted => $w, linked => JSON::false }; }
            else {
                my $alleles = ($x->{ref} // '?') . '/' . ($x->{alt} // '?');
                my $o = other_strand($m->{favorable_allele}, $m->{sequence}, $x->{ref}, $x->{alt});
                $m->{problem} = $alleles =~ m{^(?:A/T|T/A|C/G|G/C)$}i ? "in this protocol ($alleles), but these alleles look the same on both strands: compare the sequence, link it and say which allele is wanted"
                    : "in this protocol ($alleles), but the favourable allele is " . ($m->{favorable_allele} // 'not recorded') . ': '
                    . ($o ? "it looks like the other strand, where the favourable allele is $o (" . (uc($x->{ref}) eq $o ? 'REF' : 'ALT') . '). Confirm it and link' : 'link it and say which allele is wanted');
            }
        }
    }
    return;
}

=head2 protocol_markers($protocol_id, \@names)

{name => {ref, alt}} of those that the protocol has.

=cut

sub protocol_markers {
    my ($self, $protocol_id, $names) = @_;
    my @n = grep { defined && $_ ne '' } @{ $names || [] };
    return {} if !@n;
    my $rows = $self->_dbh->selectall_arrayref("SELECT n.name, pp.value->n.name->>'ref', pp.value->n.name->>'alt'
        FROM nd_protocolprop pp JOIN cvterm t ON t.cvterm_id = pp.type_id AND t.name = 'vcf_map_details_markers', unnest(?::text[]) AS n(name)
        WHERE pp.nd_protocol_id = ? AND jsonb_exists(pp.value, n.name)", undef, \@n, $protocol_id);
    return { map { $_->[0] => { ref => $_->[1], alt => $_->[2] } } @$rows };
}

=head2 get($id), save(\%values, $person_id, $id), delete($id)

save adds a marker, or changes it with an id; dies with a readable message.

=cut

sub get {
    my ($self, $id) = @_;
    return undef if ($id // '') !~ /^\d+$/;
    return $self->_dbh->selectrow_hashref("SELECT * FROM phenome.trait_marker WHERE trait_marker_id = ?", undef, $id);
}

sub save {
    my ($self, $in, $person_id, $id) = @_;
    my ($f, $e) = clean($in);
    die join(' ', @$e) . "\n" if @$e;
    my $dbh = $self->_dbh;
    my ($other) = $dbh->selectrow_array("SELECT trait_marker_id FROM phenome.trait_marker WHERE lower(name) = lower(?) AND lower(species) = lower(?) AND trait_marker_id <> ?", undef, $f->{name}, $f->{species}, $id || 0);
    die "$f->{name} is already in the catalogue for $f->{species}.\n" if $other;
    if ($id) {
        $dbh->do("UPDATE phenome.trait_marker SET " . join(', ', map { "$_ = ?" } @FIELDS) . ", modified_date = now() WHERE trait_marker_id = ?", undef, @$f{@FIELDS}, $id);
        return $id;
    }
    return scalar $dbh->selectrow_array("INSERT INTO phenome.trait_marker (" . join(', ', @FIELDS) . ", sp_person_id) VALUES (" . join(', ', ('?') x @FIELDS) . ", ?) RETURNING trait_marker_id", undef, @$f{@FIELDS}, $person_id);
}

sub delete {
    my ($self, $id) = @_;
    return $self->_dbh->do("DELETE FROM phenome.trait_marker WHERE trait_marker_id = ?", undef, $id);
}

=head2 write_template($file)

Excel file: an empty sheet with the columns, and the instructions.

=cut

sub write_template {
    my ($class, $file) = @_;
    my $wb = Excel::Writer::XLSX->new($file) or die "The template could not be written: $!\n";
    my $needed = $wb->add_format(bold => 1, bg_color => '#D9EAD3');
    my $bold = $wb->add_format(bold => 1);
    my $wrap = $wb->add_format(text_wrap => 1, valign => 'top');
    my $text = $wb->add_format(num_format => '@');    # a value such as 2,4 stays as typed
    my $data = $wb->add_worksheet('markers');
    my $help = $wb->add_worksheet('instructions');
    $data->set_column(0, $#TEMPLATE, 18, $text);
    $data->freeze_panes(1, 1);
    $help->set_column(0, 0, 20);
    $help->set_column(1, 1, 10);
    $help->set_column(2, 2, 70, $wrap);
    $help->set_column(3, 3, 36);
    $help->write_string(0, 0, 'Fill in the sheet "markers", one marker in each row. Keep its first row. This sheet is not read.');
    $help->write_string(2, $_, ('Column', 'Needed', 'What to write', 'Example')[$_], $bold) for 0 .. 3;
    foreach my $i (0 .. $#TEMPLATE) {
        my ($name, undef, $need, $what, $example) = @{ $TEMPLATE[$i] };
        $data->write_string(0, $i, $name, $need ? $needed : $bold);
        $help->write_string($i + 3, 0, $name, $need ? $needed : undef);
        $help->write_string($i + 3, 1, $need ? 'yes' : '');
        $help->write_string($i + 3, 2, $what, $wrap);
        $help->write_string($i + 3, 3, $example);
    }
    $wb->close() or die "The template could not be written: $!\n";
    return $file;
}

=head2 read_file($file, $type)

Reads a filled in template (xlsx, xls, csv, txt): (\@rows, \@errors), each row
with the fields and _row, its number in the file.

=cut

sub read_file {
    my ($class, $file, $type) = @_;
    my %field = map { $_->[0] => $_->[1] } @TEMPLATE;
    my $parsed = CXGN::File::Parse->new(
        file => $file, type => $type, unique_only_columns => [],
        required_columns => [ map { $_->[0] } grep { $_->[2] } @TEMPLATE ], optional_columns => [ map { $_->[0] } grep { !$_->[2] } @TEMPLATE ],
        column_aliases => { marker_name => ['name', 'marker'], favorable_allele => ['favourable_allele', 'allele to select'], chromosome => ['chrom', 'chr'] },
    )->parse();
    my @errors = @{ $parsed->{errors} || [] };
    push @errors, 'Unknown column(s): ' . join(', ', @{ $parsed->{additional_columns} }) . '. Use the names of the template.' if @{ $parsed->{additional_columns} || [] };
    my @rows = map { my $r = $_; +{ _row => $r->{_row}, map { $field{$_} => $r->{$_} } grep { exists $r->{$_} } keys %field } } @{ $parsed->{data} || [] };
    push @errors, 'The file has no markers.' if !@rows && !@errors;
    push @errors, "The file has more than $MAX_ROWS markers. This catalogue is for the few markers used in selection: load genotyping markers as a genotyping protocol." if @rows > $MAX_ROWS;
    return (\@rows, \@errors);
}

=head2 check_rows(\@rows)

{new => [fields and _row], existing => [names already in the catalogue],
errors => ['Row 3 (name): ...']}. Markers that exist are never changed.

=cut

sub check_rows {
    my ($self, $rows) = @_;
    my %have = map { join("\t", map { lc } @$_) => 1 } @{ $self->_dbh->selectall_arrayref("SELECT species, name FROM phenome.trait_marker") };
    my (%seen, @new, @existing, @errors);
    foreach my $r (@$rows) {
        my ($f, $e) = clean({ %$r, status => lc($r->{status} // '') });
        my $label = "Row $r->{_row}" . (defined $f->{name} ? " ($f->{name})" : '');
        if (!@$e) {
            my $key = lc("$f->{species}\t$f->{name}");
            push @$e, "The same marker is in row $seen{$key}." if $seen{$key};
            $seen{$key} //= $r->{_row};
            if (!@$e) {
                if ($have{$key}) { push @existing, $f->{name}; }
                else { push @new, { %$f, _row => $r->{_row} }; }
            }
        }
        push @errors, "$label: " . join(' ', @$e) if @$e;
    }
    return { new => \@new, existing => \@existing, errors => \@errors };
}

=head2 save_all(\@new, $person_id)

Adds the markers of check_rows, all or none; returns how many.

=cut

sub save_all {
    my ($self, $new, $person_id) = @_;
    $self->schema->txn_do(sub { $self->save($_, $person_id) for @$new; });
    return scalar(@$new);
}

=head2 link($id, $protocol_id, $marker_name, $wanted)

Name and wanted allele (REF or ALT) of the marker in a protocol; no name
removes the link.

=cut

sub link {
    my ($self, $id, $protocol_id, $name, $wanted) = @_;
    my $dbh = $self->_dbh;
    $name //= '';
    $name =~ s/^\s+|\s+$//g;
    if ($name ne '') {
        die "Say which allele is wanted: REF or ALT.\n" if ($wanted // '') !~ /^(?:REF|ALT)$/;
        die "The protocol has no marker named $name.\n" if !$self->protocol_markers($protocol_id, [$name])->{$name};
    }
    $dbh->do("DELETE FROM phenome.trait_marker_protocol WHERE trait_marker_id = ? AND nd_protocol_id = ?", undef, $id, $protocol_id);
    $dbh->do("INSERT INTO phenome.trait_marker_protocol (trait_marker_id, nd_protocol_id, marker_name, wanted) VALUES (?, ?, ?, ?)", undef, $id, $protocol_id, $name, $wanted) if $name ne '';
    return;
}

=head2 labels($protocol_id)

{marker name in the protocol => {trait_marker_id, name, gene, trait, status}}.

=cut

sub labels {
    my ($self, $protocol_id) = @_;
    return {} if !$self->available();
    return { map { $_->{in_protocol}->{marker_name} => { %$_{qw(trait_marker_id name gene trait status favorable_allele)}, wanted => $_->{in_protocol}->{wanted} } } grep { $_->{in_protocol} } @{ $self->list($protocol_id) } };
}

=head2 sets($person_id, $protocol_id)

The marker sets of a person and the shared ones: rules [{marker, wanted,
copies, rule}]. A marker of the catalogue is kept by its id, and gets its name
and wanted allele in the protocol; missing is set when the protocol does not
have it (or cannot use it).

=cut

sub sets {
    my ($self, $person_id, $protocol_id) = @_;
    my $rows = $self->_dbh->selectall_arrayref("SELECT s.trait_marker_set_id, s.name, s.rules, s.is_public, (s.is_default AND s.sp_person_id = ?) AS is_default, s.sp_person_id = ? AS mine, p.first_name || ' ' || p.last_name AS owner
        FROM phenome.trait_marker_set s JOIN sgn_people.sp_person p USING (sp_person_id) WHERE s.sp_person_id = ? OR s.is_public ORDER BY s.sp_person_id <> ?, lower(s.name)", { Slice => {} }, ($person_id) x 4);
    return [] if !@$rows;
    my %tm = map { $_->{trait_marker_id} => $_ } @{ $self->list($protocol_id) };
    my $json = JSON->new;
    $_->{rules} = $json->decode($_->{rules}) for @$rows;
    my $in = $protocol_id ? $self->protocol_markers($protocol_id, [ map { map { $_->{marker} } @{ $_->{rules} } } @$rows ]) : {};
    foreach my $s (@$rows) {
        $s->{$_} = $s->{$_} ? JSON::true : JSON::false for qw(is_public is_default mine);
        foreach my $r (@{ $s->{rules} }) {
            my $m = $r->{trait_marker_id} ? $tm{ $r->{trait_marker_id} } : undef;
            if ($m) {
                @$r{qw(gene trait)} = @$m{qw(gene trait)};
                $r->{band} = JSON::true if defined $m->{favorable_allele} && $m->{favorable_allele} !~ /^[ACGT]$/;
                if (my $p = $m->{in_protocol}) { @$r{qw(marker wanted)} = @$p{qw(marker_name wanted)}; next; }
            }
            $r->{missing} = JSON::true if $protocol_id && ($m || !$in->{ $r->{marker} });
        }
    }
    return $rows;
}

=head2 save_set({ name, rules, is_public, is_default }, $person_id, $protocol_id)

Saves a set, in place of the person's set of that name; returns its id. The
rules are those of the page, with the names of the protocol.

=cut

sub save_set {
    my ($self, $s, $person_id, $protocol_id) = @_;
    my $name = $s->{name} // '';
    $name =~ s/^\s+|\s+$//g;
    die "Give the set a name.\n" if $name eq '';
    die "The name is too long.\n" if length($name) > 200;
    my @rules = ref($s->{rules}) eq 'ARRAY' ? @{ $s->{rules} } : ();
    die "The set has no markers.\n" if !@rules;
    die "A set has 50 markers or fewer.\n" if @rules > 50;
    my $labels = $protocol_id ? $self->labels($protocol_id) : {};
    my @keep;
    foreach my $r (@rules) {
        die "Wrong marker rule.\n" if ref($r) ne 'HASH' || ($r->{marker} // '') !~ /^[^\s,;=]+$/ || ($r->{wanted} // '') !~ /^(?:REF|ALT)$/
            || ($r->{copies} // '') !~ /^[1-8]$/ || ($r->{rule} // '') !~ /^(?:required|preferred)$/;
        my $l = $labels->{ $r->{marker} };
        # the id sent back by a set whose marker is not in the protocol of now
        my $id = $l && $l->{wanted} eq $r->{wanted} ? $l->{trait_marker_id} : !$l && ($r->{trait_marker_id} // '') =~ /^\d+$/ ? $r->{trait_marker_id} : undef;
        push @keep, { marker => $r->{marker}, wanted => $r->{wanted}, copies => $r->{copies} + 0, rule => $r->{rule}, $id ? (trait_marker_id => $id + 0) : () };
    }
    my $id;
    $self->schema->txn_do(sub {
        my $dbh = $self->_dbh;
        $dbh->do("UPDATE phenome.trait_marker_set SET is_default = false WHERE sp_person_id = ? AND is_default", undef, $person_id) if $s->{is_default};
        ($id) = $dbh->selectrow_array("INSERT INTO phenome.trait_marker_set (name, rules, is_public, is_default, sp_person_id) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT (sp_person_id, lower(name)) DO UPDATE SET name = EXCLUDED.name, rules = EXCLUDED.rules, is_public = EXCLUDED.is_public, is_default = EXCLUDED.is_default RETURNING trait_marker_set_id",
            undef, $name, JSON->new->canonical->encode(\@keep), $s->{is_public} ? 't' : 'f', $s->{is_default} ? 't' : 'f', $person_id);
    });
    return $id;
}

=head2 delete_set($id, $person_id)

Deletes a set of this person; returns how many (0 or 1).

=cut

sub delete_set {
    my ($self, $id, $person_id) = @_;
    return 0 if ($id // '') !~ /^\d+$/;
    return $self->_dbh->do("DELETE FROM phenome.trait_marker_set WHERE trait_marker_set_id = ? AND sp_person_id = ?", undef, $id, $person_id) + 0;
}

=head2 add_test($id, \%test, $person_id)

Keeps the result of a marker x trait test (once per run and trait).

=cut

sub add_test {
    my ($self, $id, $t, $person_id) = @_;
    my @k = qw(run_id trait source ploidy n effect r2 p_value p_adjusted);
    return $self->_dbh->do("INSERT INTO phenome.trait_marker_test (trait_marker_id, " . join(', ', @k) . ", sp_person_id) VALUES (?, " . join(', ', ('?') x @k) . ", ?)
        ON CONFLICT (trait_marker_id, run_id, trait) DO NOTHING", undef, $id, @$t{@k}, $person_id) + 0;
}

__PACKAGE__->meta->make_immutable;

1;
