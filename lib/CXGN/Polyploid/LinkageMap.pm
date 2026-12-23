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

No database patch is needed: only existing columns are used.

=head1 AUTHOR

Tools for polyploids

=cut

use strict;
use warnings;
use Moose;
use JSON;
use Try::Tiny;

has 'schema' => (isa => 'Bio::Chado::Schema', is => 'rw', required => 1);

# md_files.dirname is relative to the archive path (CXGN::UploadFile)
has 'archive_path' => (isa => 'Maybe[Str]', is => 'rw');

our $FILETYPE = 'polyploid_linkage_map';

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

=head2 list({ map_id })

The stored polyploid maps (not obsolete), newest first: [{ map_id, name,
description, date, parent1, parent2, population, owner_id, file_id, info,
n_markers, n_groups }]. info is the JSON description from md_files.comment.

=cut

sub list {
    my ($self, $args) = @_;
    my $dbh = $self->_dbh;
    my @bind = ($FILETYPE);
    my $where = '';
    if ($args && $args->{map_id}) { $where = ' AND m.map_id = ?'; push @bind, $args->{map_id}; }
    my $rows = $dbh->selectall_arrayref(
        "SELECT m.map_id, m.short_name, m.abstract, mv.date_loaded, mv.map_version_id,
                p1.uniquename, p2.uniquename, pop.uniquename, m.parent1_stock_id, m.parent2_stock_id, m.population_stock_id,
                md.create_person_id, f.file_id, f.comment, f.dirname, f.basename,
                (SELECT count(*) FROM sgn.marker_location l WHERE l.map_version_id = mv.map_version_id),
                (SELECT count(*) FROM sgn.linkage_group g WHERE g.map_version_id = mv.map_version_id)
           FROM sgn.map m
           JOIN sgn.map_version mv ON mv.map_id = m.map_id AND mv.current_version
           JOIN metadata.md_metadata md ON md.metadata_id = mv.metadata_id AND coalesce(md.obsolete, 0) = 0
           JOIN metadata.md_files f ON f.metadata_id = md.metadata_id AND f.filetype = ?
           LEFT JOIN stock p1 ON p1.stock_id = m.parent1_stock_id
           LEFT JOIN stock p2 ON p2.stock_id = m.parent2_stock_id
           LEFT JOIN stock pop ON pop.stock_id = m.population_stock_id
          WHERE true $where
          ORDER BY mv.date_loaded DESC, m.map_id DESC", undef, @bind);
    return [ map {
        my $info = try { decode_json($_->[13] // '{}') } catch { {} };
        {
            map_id => $_->[0], name => $_->[1], description => $_->[2], date => $_->[3], map_version_id => $_->[4],
            parent1 => $_->[5], parent2 => $_->[6], population => $_->[7],
            parent1_stock_id => $_->[8], parent2_stock_id => $_->[9], population_stock_id => $_->[10],
            owner_id => $_->[11], file_id => $_->[12], info => $info, path => $self->_full_path($_->[14], $_->[15]),
            n_markers => $_->[16] + 0, n_groups => $_->[17] + 0,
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
