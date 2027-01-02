package CXGN::Polyploid::LinkageMap;

=head1 NAME

CXGN::Polyploid::LinkageMap - linkage maps built by Tools for polyploids,
stored as Breedbase genetic maps

=head1 DESCRIPTION

A saved map has two linked parts:

=over 4

=item * a genetic map in the sgn map tables (sgn.map, map_version,
linkage_group, marker_location, marker_experiment), with the two parents
and the family as stocks. The map viewer and BrAPI (/maps,
/markerpositions) read it from there.

=item * the complete MAPpoly result (phases, dosages and genotype
probabilities, an R .rds file) archived in metadata.md_files with filetype
'polyploid_linkage_map'. The file and map_version share the same
metadata_id, which is the link between them; md_files.comment holds the
description of the map (ploidy, protocol, parents, progeny, settings) as
JSON. QTL runs start from this file instead of rebuilding the map.

=back

A reference map (published, downloaded from the catalogue, or uploaded by
a user) is stored the same way, with filetype 'polyploid_reference_map':
its archived file is the normalised map table (group, marker, cM, chrom,
bp). It has no genotype probabilities: it gives the groups and the marker
order of a new MAPpoly map, it is not a starting point for QTL.

No database patch is needed: only existing columns are used.

=head1 AUTHOR

Tools for polyploids

=cut

use strict;
use warnings;
use Moose;
use JSON;
use Try::Tiny;
use Text::CSV;
use POSIX qw(strftime);
use CXGN::UploadFile;

has 'schema' => (isa => 'Bio::Chado::Schema', is => 'rw', required => 1);

# md_files.dirname is relative to the archive path (CXGN::UploadFile)
has 'archive_path' => (isa => 'Maybe[Str]', is => 'rw');

our $FILETYPE = 'polyploid_linkage_map';
our $REF_FILETYPE = 'polyploid_reference_map';
my %KIND = ($FILETYPE => 'mappoly', $REF_FILETYPE => 'reference');

sub _dbh { return shift->schema->storage->dbh; }

=head2 store({ name, description, rows, info, metadata_id, parent1_stock_id, parent2_stock_id, population_stock_id })

rows: [{ group, marker, cM }, ...] in map order. Inserts the genetic map in
one transaction and returns { map_id, map_version_id, n_markers, n_groups }.
Dies (nothing stored) on error.

=cut

sub store {
    my ($self, $a) = @_;
    my $dbh = $self->_dbh;
    my @rows = grep { defined $_->{marker} && $_->{marker} ne '' && defined $_->{cM} && $_->{cM} =~ /^-?[0-9.eE+-]+$/ } @{ $a->{rows} || [] };
    die "The map has no markers with positions.\n" if !@rows;
    die "A map name is needed.\n" if !defined $a->{name} || $a->{name} !~ /\S/;
    my ($exists) = $dbh->selectrow_array("SELECT map_id FROM sgn.map WHERE lower(short_name) = lower(?)", undef, $a->{name});
    die "A map named '$a->{name}' already exists: choose another name.\n" if $exists;

    my $res;
    my $own_tx = $dbh->{AutoCommit};
    $dbh->begin_work if $own_tx;
    try {
        my ($map_id) = $dbh->selectrow_array(
            "INSERT INTO sgn.map (short_name, long_name, abstract, map_type, units, parent1_stock_id, parent2_stock_id, population_stock_id)
             VALUES (?, ?, ?, 'genetic', 'cM', ?, ?, ?) RETURNING map_id", undef,
            $a->{name}, $a->{long_name} // $a->{name}, $a->{description}, $a->{parent1_stock_id}, $a->{parent2_stock_id}, $a->{population_stock_id});
        $dbh->do("UPDATE sgn.map_version SET current_version = false WHERE map_id = ?", undef, $map_id);
        my ($mv_id) = $dbh->selectrow_array(
            "INSERT INTO sgn.map_version (map_id, date_loaded, current_version, has_il, has_physical, metadata_id)
             VALUES (?, now()::date, true, false, false, ?) RETURNING map_version_id", undef, $map_id, $a->{metadata_id});
        my ($conf_id) = $dbh->selectrow_array("SELECT confidence_id FROM sgn.marker_confidence WHERE confidence_name = 'uncalculated'");
        die "The marker confidence 'uncalculated' is missing in sgn.marker_confidence.\n" if !$conf_id;

        # linkage groups, in map order
        my (%lg, $order);
        foreach my $r (@rows) {
            my $g = "$r->{group}";
            next if $lg{$g};
            ($lg{$g}) = $dbh->selectrow_array("INSERT INTO sgn.linkage_group (map_version_id, lg_order, lg_name) VALUES (?, ?, ?) RETURNING lg_id",
                                              undef, $mv_id, ++$order, $g);
        }

        my $find = $dbh->prepare("SELECT marker_id FROM sgn.marker_alias WHERE alias = ?");
        my $new_marker = $dbh->prepare("INSERT INTO sgn.marker (dummy_field) VALUES (NULL) RETURNING marker_id");
        my $new_alias = $dbh->prepare("INSERT INTO sgn.marker_alias (alias, marker_id, preferred) VALUES (?, ?, true)");
        my $loc = $dbh->prepare("INSERT INTO sgn.marker_location (lg_id, map_version_id, position, confidence_id) VALUES (?, ?, ?, ?) RETURNING location_id");
        my $exp = $dbh->prepare("INSERT INTO sgn.marker_experiment (marker_id, location_id, protocol) VALUES (?, ?, 'SNP')");
        my (%seen, $n, $new);
        foreach my $r (@rows) {
            next if $seen{ $r->{marker} }++;    # a marker has one position on a map
            $find->execute($r->{marker});
            my ($marker_id) = $find->fetchrow_array;
            $find->finish;
            if (!$marker_id) {
                $new_marker->execute;
                ($marker_id) = $new_marker->fetchrow_array;
                $new_alias->execute($r->{marker}, $marker_id);
                $new++;
            }
            $loc->execute($lg{ "$r->{group}" }, $mv_id, sprintf('%.6f', $r->{cM}), $conf_id);
            my ($location_id) = $loc->fetchrow_array;
            $exp->execute($marker_id, $location_id);
            $n++;
        }
        $dbh->commit if $own_tx;
        $res = { map_id => $map_id, map_version_id => $mv_id, n_markers => $n, n_groups => scalar(keys %lg), new_markers => $new // 0 };
    } catch {
        my $err = $_;
        $dbh->rollback if $own_tx;
        die $err;
    };
    return $res;
}

=head2 store_reference({ csv, reference, results, run_id, created, name, description, person_id, person_role, metadata_schema })

Stores a reference map read by R/polyploid/reference_map.R: csv is its map
table (archived), results its results, reference the description of the map
(catalogue entry or upload). Returns the result of store(). Dies on error.

=cut

sub store_reference {
    my ($self, $a) = @_;
    my ($ref, $map) = ($a->{reference} || {}, $a->{results}->{map} || {});
    my $csv = Text::CSV->new({ binary => 1 });
    open(my $F, '<:encoding(UTF-8)', $a->{csv}) or die "The map table could not be read.\n";
    $csv->column_names(@{ $csv->getline($F) || [] });
    my @rows;
    while (my $r = $csv->getline_hr($F)) { push @rows, { map { $_ => $r->{$_} } qw(group marker cM) }; }
    close($F);
    die "The map table is empty.\n" if !@rows;
    my $info = {
        kind => 'reference', run_id => $a->{run_id}, created => $a->{created},
        catalogue_id => $ref->{catalogue_id}, source => $ref->{source}, url => $ref->{url}, file_name => $ref->{file_name},
        source_label => $ref->{catalogue_id} ? ($ref->{source} eq 'mappoly' ? "MAPpoly R package ($ref->{object})" : $ref->{url})
            : $ref->{source} eq 'combined' ? "combined from: $ref->{combined_from}" : "uploaded file $ref->{file_name}",
        combined_map_ids => $ref->{combined_map_ids}, protocol_id => $ref->{protocol_id}, protocol_name => $ref->{protocol_name}, reference_genome => $ref->{reference_genome},
        (map { $_ => $ref->{$_} } qw(species ploidy ploidy_label population parents citation doi license markers)),
        n_markers => $map->{n_markers}, n_groups => $map->{n_groups}, with_physical => $map->{with_physical},
        columns => $map->{columns}, warnings => $a->{results}->{warnings},
    };
    my ($file_id) = CXGN::UploadFile->new({
        tempfile => $a->{csv}, subdirectory => 'polyploid_reference_map', archive_path => $self->archive_path,
        archive_filename => "$a->{run_id}.reference_map.csv", timestamp => strftime('%Y-%m-%d_%H:%M:%S', localtime),
        user_id => $a->{person_id}, user_role => $a->{person_role}, file_type => $REF_FILETYPE, metadata_schema => $a->{metadata_schema},
    })->archive();
    die "The map table could not be archived.\n" if !$file_id;
    my $dbh = $self->_dbh;
    my ($md_id) = $dbh->selectrow_array("SELECT metadata_id FROM metadata.md_files WHERE file_id = ?", undef, $file_id);
    $dbh->do("UPDATE metadata.md_files SET comment = ? WHERE file_id = ?", undef, JSON->new->utf8->canonical->encode($info), $file_id);
    my $abstract = ($a->{description} // '') =~ /\S/ ? $a->{description}
        : "Reference linkage map of $ref->{species}" . ($ref->{ploidy_label} ? " ($ref->{ploidy_label})" : $ref->{ploidy} ? " (ploidy $ref->{ploidy})" : '')
          . ($ref->{population} ? ", $ref->{population}" : '') . ". $info->{source_label}." . ($ref->{citation} ? " $ref->{citation}" : '')
          . ($ref->{doi} ? " doi:$ref->{doi}" : '');
    return try {
        $self->store({ name => $a->{name}, description => $abstract, metadata_id => $md_id, rows => \@rows });
    } catch {
        my $err = $_;
        $dbh->do("UPDATE metadata.md_metadata SET obsolete = 1, obsolete_note = 'reference map not stored' WHERE metadata_id = ?", undef, $md_id);
        die $err;
    };
}

=head2 list({ map_id, kind })

The stored polyploid maps (not obsolete), newest first: [{ map_id, name,
description, date, parent1, parent2, population, owner_id, file_id, info,
n_markers, n_groups, kind }]. info is the JSON description from
md_files.comment; kind is 'mappoly' (a MAPpoly result) or 'reference'.

=cut

sub list {
    my ($self, $args) = @_;
    my $dbh = $self->_dbh;
    my @types = ($args && $args->{kind}) ? grep { $KIND{$_} eq $args->{kind} } keys %KIND : keys %KIND;
    my @bind = ([ @types ]);
    my $where = '';
    if ($args && $args->{map_id}) { $where = ' AND m.map_id = ?'; push @bind, $args->{map_id}; }
    my $rows = $dbh->selectall_arrayref(
        "SELECT m.map_id, m.short_name, m.abstract, mv.date_loaded, mv.map_version_id,
                p1.uniquename, p2.uniquename, pop.uniquename, m.parent1_stock_id, m.parent2_stock_id, m.population_stock_id,
                md.create_person_id, f.file_id, f.comment, f.dirname, f.basename, f.filetype,
                (SELECT count(*) FROM sgn.marker_location l WHERE l.map_version_id = mv.map_version_id),
                (SELECT count(*) FROM sgn.linkage_group g WHERE g.map_version_id = mv.map_version_id)
           FROM sgn.map m
           JOIN sgn.map_version mv ON mv.map_id = m.map_id AND mv.current_version
           JOIN metadata.md_metadata md ON md.metadata_id = mv.metadata_id AND coalesce(md.obsolete, 0) = 0
           JOIN metadata.md_files f ON f.metadata_id = md.metadata_id AND f.filetype = ANY(?)
           LEFT JOIN stock p1 ON p1.stock_id = m.parent1_stock_id
           LEFT JOIN stock p2 ON p2.stock_id = m.parent2_stock_id
           LEFT JOIN stock pop ON pop.stock_id = m.population_stock_id
          WHERE true $where
          ORDER BY mv.date_loaded DESC, m.map_id DESC", undef, @bind);
    return [ map {
        my $info = try { decode_json($_->[13] // '{}') } catch { {} };
        # a published map has its parents as text (P1 x P2)
        if (defined $info->{parents} && !ref $info->{parents}) {
            my ($p1, $p2) = split /\s+x\s+/, $info->{parents}, 2;
            $info->{parents} = { p1 => $p1, p2 => $p2 };
        }
        {
            map_id => $_->[0], name => $_->[1], description => $_->[2], date => $_->[3], map_version_id => $_->[4],
            parent1 => $_->[5], parent2 => $_->[6], population => $_->[7],
            parent1_stock_id => $_->[8], parent2_stock_id => $_->[9], population_stock_id => $_->[10],
            owner_id => $_->[11], file_id => $_->[12], info => $info, path => $self->_full_path($_->[14], $_->[15]),
            kind => $KIND{ $_->[16] }, n_markers => $_->[17] + 0, n_groups => $_->[18] + 0,
        }
    } @$rows ];
}

sub _full_path {
    my ($self, $dir, $base) = @_;
    my $rel = "$dir/$base";
    return $rel if $rel =~ m{^/} && -e $rel;
    my $root = $self->archive_path // '';
    $root =~ s{/+$}{};
    $rel =~ s{^/+}{};
    return "$root/$rel";
}

=head2 rows($map_id)

The positions of a stored map, in map order: [{ group, marker, cM, chrom,
bp }]. A reference map is read from its archived table (which keeps the
physical positions), any other map from the map tables.

=cut

sub rows {
    my ($self, $map_id) = @_;
    my $m = $self->get($map_id) or return [];
    if ($m->{kind} eq 'reference' && -e $m->{path}) {
        my $csv = Text::CSV->new({ binary => 1 });
        open(my $F, '<:encoding(UTF-8)', $m->{path}) or die "Cannot read $m->{path}\n";
        $csv->column_names(@{ $csv->getline($F) || [] });
        my @rows;
        while (my $r = $csv->getline_hr($F)) {
            push @rows, { group => $r->{group}, marker => $r->{marker}, cM => $r->{cM},
                          chrom => (defined $r->{chrom} && $r->{chrom} ne '') ? $r->{chrom} : undef,
                          bp => (defined $r->{bp} && $r->{bp} ne '') ? $r->{bp} : undef };
        }
        close($F);
        return \@rows;
    }
    my $r = $self->_dbh->selectall_arrayref(
        "SELECT g.lg_name, a.alias, l.position
           FROM sgn.map_version mv
           JOIN sgn.linkage_group g ON g.map_version_id = mv.map_version_id
           JOIN sgn.marker_location l ON l.lg_id = g.lg_id
           JOIN sgn.marker_experiment e ON e.location_id = l.location_id
           JOIN sgn.marker_alias a ON a.marker_id = e.marker_id AND a.preferred
          WHERE mv.map_id = ? AND mv.current_version ORDER BY g.lg_order, l.position", undef, $map_id);
    return [ map { { group => $_->[0], marker => $_->[1], cM => $_->[2] + 0, chrom => undef, bp => undef } } @$r ];
}

=head2 positioned_rows($map_id, \&protocol_markers)

rows() with the chromosome and base pair of the markers of a MAPpoly map,
which are those of its genotyping protocol; protocol_markers is a function
that returns the markers ([{ name, chrom, pos }]) of a protocol id.

=cut

sub positioned_rows {
    my ($self, $map_id, $protocol_markers) = @_;
    my $rows = $self->rows($map_id);
    return $rows if grep { defined $_->{bp} } @$rows;
    my $pid = (($self->get($map_id) || {})->{info} || {})->{protocol_id} or return $rows;
    my %at = map { lc($_->{name}) => $_ } @{ $protocol_markers->($pid) || [] };
    foreach my $r (@$rows) {
        my $p = $at{ lc $r->{marker} } or next;
        @$r{qw(chrom bp)} = @$p{qw(chrom pos)};
    }
    return $rows;
}

=head2 match_markers($map_id, \@markers)

How many markers ([{ name, chrom, pos }]) are on a stored map: { markers,
placed, by_name, by_position }. Same rule as pp_reference_match() of
R/polyploid/polyploid_lib.R, which places them in the run: the marker name
(upper or lower case), or the same chromosome and position.

=cut

sub match_markers {
    my ($self, $map_id, $markers) = @_;
    my (%name, %place);
    foreach my $r (@{ $self->rows($map_id) }) {
        $name{ lc $r->{marker} } = 1;
        $place{ chrom_key($r->{chrom}) . ' ' . sprintf('%.0f', $r->{bp}) } = 1
            if defined $r->{chrom} && defined $r->{bp} && $r->{bp} =~ /^[0-9.]+(?:[eE][+]?[0-9]+)?$/;
    }
    my ($by_name, $by_position) = (0, 0);
    foreach my $m (@{ $markers || [] }) {
        if ($name{ lc $m->{name} }) { $by_name++; next; }
        next if !%place || !defined $m->{chrom} || !defined $m->{pos} || $m->{pos} !~ /^[0-9]+$/;
        $by_position++ if $place{ chrom_key($m->{chrom}) . ' ' . $m->{pos} };
    }
    return { markers => scalar(@{ $markers || [] }), placed => $by_name + $by_position, by_name => $by_name, by_position => $by_position };
}

=head2 chrom_key($name)

Chromosome or linkage group names written differently: 'chr01', 'ST4.03ch01',
'LG1' => '1'; 'LG1a' => '1a'; 'LG1-1' => '1-1'; 'chromosomeIV' => '4'. The
Perl twin of pp_chrom_key().

=cut

my %ROMAN = (i => 1, v => 5, x => 10, l => 50);

sub chrom_key {
    my $x = lc(shift // '');
    $x =~ s/^\s+|\s+$//g;
    if ($x =~ /^(?:chromosome|chrom|chr|lg|group)?[ _.-]*([ivxl]+)$/) {
        my ($n, $prev) = (0, 0);
        foreach my $v (map { $ROMAN{$_} } reverse split //, $1) { $n += $v < $prev ? -$v : $v; $prev = $v if $v > $prev; }
        return "$n";
    }
    return $x if $x !~ /([0-9]+(?:[-.][0-9]+)?[a-z]?)$/;
    my $k = $1;
    $k =~ s/(^|[-.])0+(?=[0-9])/$1/g;
    return $k;
}

=head2 get($map_id)

One stored map as in list(), or undef.

=cut

sub get {
    my ($self, $map_id) = @_;
    return undef if !defined $map_id || $map_id !~ /^\d+$/;
    return $self->list({ map_id => $map_id })->[0];
}

=head2 delete($map_id)

Deletes the genetic map (its version, linkage groups and marker positions
follow by cascade) and marks the archived MAPpoly file obsolete. The marker
names stay: other maps may use them.

=cut

sub delete {
    my ($self, $map_id) = @_;
    my $map = $self->get($map_id) or die "Map not found.\n";
    my $dbh = $self->_dbh;
    my $own_tx = $dbh->{AutoCommit};
    $dbh->begin_work if $own_tx;
    try {
        my ($md) = $dbh->selectrow_array("SELECT metadata_id FROM metadata.md_files WHERE file_id = ?", undef, $map->{file_id});
        $dbh->do("DELETE FROM sgn.map WHERE map_id = ?", undef, $map_id);
        $dbh->do("UPDATE metadata.md_metadata SET obsolete = 1, obsolete_note = 'polyploid linkage map deleted' WHERE metadata_id = ?", undef, $md) if $md;
        $dbh->commit if $own_tx;
    } catch {
        my $err = $_;
        $dbh->rollback if $own_tx;
        die $err;
    };
    return 1;
}

__PACKAGE__->meta->make_immutable;

1;
