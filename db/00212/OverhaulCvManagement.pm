#!/usr/bin/env perl

=head1 NAME

OverhaulCvManagement

=head1 SYNOPSIS

mx-run OverhaulCvManagement [options] -H hostname -D dbname -u username [-F]

this is a subclass of L<CXGN::Metadata::Dbpatch>
see the perldoc of parent class for more details.

=head1 DESCRIPTION

This patch adds the 'cv_property' cv, with the cvterms 'cv_visible' and
'cv_editable', which control whether a CV is visible and editable through
the user interface. Relevant to ontology browser and trait designer.
Where several trait ontologies share a db, it keeps only the one with the
lowest cv_id as a trait ontology. It then makes the first trait ontology
(lowest cv_id) the default trait ontology, by setting the value of its
trait_ontology cvprop to 'default'.
Finally, it splits the composable parts of the time ontology into cvs of their
own: the subtrees under 'time of year', 'time of day', 'time in years',
'generation' and 'Event relations' move to the new cvs time_of_year,
time_of_day, time_in_years, generation and event_relations, which are assigned
the new composable cvtypes toy_ontology, tod_ontology, tiy_ontology,
gen_ontology and evt_ontology. Only terms in the time ontology are moved; where
one of these root terms belongs to another ontology, that ontology's cv is given
the cvtype instead.
Last, it adds the 'marker_metadata_trait_ontology_root' cvterm to the
trait_property cv. A cvtermprop of this type marks a trait ontology term whose
child variables can annotate genetic marker data (replacing the config key of
the same name). The root term of the default trait ontology is marked with it.
This subclass uses L<Moose>. The parent class uses L<MooseX::Runnable>

=head1 AUTHOR

Ryan Preble <rsp98@cornell.edu>

=head1 COPYRIGHT & LICENSE

Copyright 2010 Boyce Thompson Institute for Plant Research

This program is free software; you can redistribute it and/or modify
it under the same terms as Perl itself.

=cut


package OverhaulCvManagement;

use Moose;
use Bio::Chado::Schema;
use Try::Tiny;
extends 'CXGN::Metadata::Dbpatch';


has '+description' => ( default => <<'' );
This patch adds the 'cv_property' cv with the 'cv_visible' and 'cv_editable' cvterms, keeps one trait ontology per db, makes the first trait ontology the default, and splits the time ontology into the toy, tod, tiy, gen and evt composable cvs, and adds the 'marker_metadata_trait_ontology_root' trait_property, marking the default trait ontology's root with it

has '+prereq' => (
    default => sub {
        [],
    },

);

sub patch {
    my $self=shift;

    print STDOUT "Executing the patch:\n " .   $self->name . ".\n\nDescription:\n  ".  $self->description . ".\n\nExecuted by:\n " .  $self->username . " .";

    print STDOUT "\nChecking if this db_patch was executed before or if previous db_patches have been executed.\n";

    print STDOUT "\nExecuting the SQL commands.\n";
    my $schema = Bio::Chado::Schema->connect( sub { $self->dbh->clone } );

    my $cv_name = 'cv_property';
    my @terms = (
        [ 'cv_visible',  'Whether a CV is visible through the user interface. 1 for visible, 0 for not.' ],
        [ 'cv_editable', 'Whether a CV is editable through the user interface. 1 for editable, 0 for not.' ],
    );

    my $coderef = sub {
        print STDERR "INSERTING CV $cv_name...\n";
        my $cv = $schema->resultset('Cv::Cv')->find_or_create({ name => $cv_name });

        print STDERR "INSERTING CV TERMS...\n";
        my %cvterm_id;
        foreach my $term (@terms) {
            my ($name, $definition) = @$term;
            my $cvterm = $schema->resultset('Cv::Cvterm')->create_with({
                name => $name,
                cv   => $cv,
            });
            # create_with() ignores 'definition', so set it explicitly
            $cvterm->update({ definition => $definition });
            $cvterm_id{$name} = $cvterm->cvterm_id;
        }

        # Use the schema's own handle so these statements run inside txn_do's transaction.
        my $dbh = $schema->storage->dbh;
        my $visible_id  = $cvterm_id{cv_visible};
        my $editable_id = $cvterm_id{cv_editable};

        # Each insert skips cvs that already have the property (cvprop_c1 is unique on cv_id, type_id, rank).

        # Step 1: Mark every cv that already has a row in cvprop as visible.
        print STDERR "MARKING CVS IN CVPROP AS VISIBLE...\n";
        $dbh->do(<<'EOSQL', undef, $visible_id, $visible_id);
INSERT INTO cvprop (cv_id, type_id, value)
SELECT DISTINCT cp.cv_id, ?::int, '1'
FROM cvprop cp
WHERE NOT EXISTS (
    SELECT 1 FROM cvprop existing
    WHERE existing.cv_id = cp.cv_id AND existing.type_id = ?
)
EOSQL

        # Step 2: Mark trait and experiment treatment ontologies (plain and composed) as editable.
        print STDERR "MARKING TRAIT AND TREATMENT ONTOLOGIES AS EDITABLE...\n";
        $dbh->do(<<'EOSQL', undef, $editable_id, $editable_id);
INSERT INTO cvprop (cv_id, type_id, value)
SELECT DISTINCT cp.cv_id, ?::int, '1'
FROM cvprop cp
JOIN cvterm type ON type.cvterm_id = cp.type_id
JOIN cv type_cv ON type_cv.cv_id = type.cv_id
WHERE type_cv.name = 'composable_cvtypes'
  AND type.name IN ('trait_ontology', 'composed_trait_ontology',
                    'experiment_treatment_ontology', 'composed_experiment_treatment_ontology')
  AND NOT EXISTS (
    SELECT 1 FROM cvprop existing
    WHERE existing.cv_id = cp.cv_id AND existing.type_id = ?
  )
EOSQL

        # Step 3: Mark the cvs whose terms come from the GO, PO, SO and PATO dbs as visible.
        print STDERR "MARKING GO, PO, SO AND PATO CVS AS VISIBLE...\n";
        $dbh->do(<<'EOSQL', undef, $visible_id, $visible_id);
INSERT INTO cvprop (cv_id, type_id, value)
SELECT DISTINCT cvterm.cv_id, ?::int, '1'
FROM db
JOIN dbxref ON dbxref.db_id = db.db_id
JOIN cvterm ON cvterm.dbxref_id = dbxref.dbxref_id
WHERE db.name IN ('GO', 'PO', 'SO', 'PATO')
  AND NOT EXISTS (
    SELECT 1 FROM cvprop existing
    WHERE existing.cv_id = cvterm.cv_id AND existing.type_id = ?
  )
EOSQL

        # Step 4: Only one trait ontology is allowed per db (the db used by most of a cv's
        # non-obsolete terms, as in CXGN::Onto). Where several trait ontologies share a db, keep
        # the one with the lowest cv_id and drop the trait_ontology cvprop of the others.
        print STDERR "DROPPING TRAIT ONTOLOGIES THAT SHARE A DB WITH ANOTHER ONE...\n";
        my $dropped = $dbh->do(<<'EOSQL');
WITH trait_cvs AS (
    SELECT DISTINCT cp.cv_id, top_db.name AS db_name
    FROM cvprop cp
    JOIN cvterm type ON type.cvterm_id = cp.type_id
    JOIN cv type_cv ON type_cv.cv_id = type.cv_id
    LEFT JOIN LATERAL (
        SELECT db.name
        FROM cvterm
        JOIN dbxref USING(dbxref_id)
        JOIN db USING(db_id)
        WHERE cvterm.cv_id = cp.cv_id AND cvterm.is_obsolete = 0 AND db.name <> '' AND db.name <> 'null'
        GROUP BY db.name
        ORDER BY count(*) DESC, db.name
        LIMIT 1
    ) top_db ON true
    WHERE type_cv.name = 'composable_cvtypes' AND type.name = 'trait_ontology'
)
DELETE FROM cvprop
USING cvterm type, cv type_cv
WHERE type.cvterm_id = cvprop.type_id
  AND type_cv.cv_id = type.cv_id
  AND type_cv.name = 'composable_cvtypes' AND type.name = 'trait_ontology'
  AND EXISTS (
    SELECT 1
    FROM trait_cvs this_cv
    JOIN trait_cvs lower_cv ON lower_cv.db_name = this_cv.db_name AND lower_cv.cv_id < this_cv.cv_id
    WHERE this_cv.cv_id = cvprop.cv_id
  )
EOSQL
        print STDERR "DROPPED ".($dropped + 0)." TRAIT_ONTOLOGY CVPROP(S).\n";

        # Step 5: Make the first trait ontology (lowest cv_id) the default one, where new
        # variables go when no ontology is asked for, by giving its trait_ontology cvprop the
        # value 'default'. Skipped if a trait ontology is already the default, or if there are none.
        print STDERR "MARKING THE FIRST TRAIT ONTOLOGY AS THE DEFAULT...\n";
        $dbh->do(<<'EOSQL');
UPDATE cvprop SET value = 'default'
WHERE cvprop_id = (
    SELECT cp.cvprop_id
    FROM cvprop cp
    JOIN cvterm type ON type.cvterm_id = cp.type_id
    JOIN cv type_cv ON type_cv.cv_id = type.cv_id
    WHERE type_cv.name = 'composable_cvtypes' AND type.name = 'trait_ontology'
    ORDER BY cp.cv_id, cp.rank, cp.cvprop_id
    LIMIT 1
)
AND NOT EXISTS (
    SELECT 1
    FROM cvprop cp
    JOIN cvterm type ON type.cvterm_id = cp.type_id
    JOIN cv type_cv ON type_cv.cv_id = type.cv_id
    WHERE type_cv.name = 'composable_cvtypes' AND type.name = 'trait_ontology'
      AND cp.value = 'default'
)
EOSQL

        # Step 6: Split the time ontology's composable subtrees into cvs of their own.
        print STDERR "SPLITTING THE TIME ONTOLOGY INTO COMPOSABLE CVS...\n";
        _split_time_ontology($schema, $dbh, $visible_id, $editable_id);

        # Step 7: Add the marker_metadata_trait_ontology_root trait_property and mark the root of
        # the default trait ontology with it.
        print STDERR "ADDING THE MARKER METADATA TRAIT ONTOLOGY ROOT PROPERTY...\n";
        _mark_marker_metadata_root($schema, $dbh);
    };

    try {
        $schema->txn_do($coderef);
    } catch {
        die "Load failed! " . $_ .  "\n" ;
    };

    print "You're done!\n";
}

# The composable parts of the time ontology: each gets a composable cvtype and a cv of its own,
# holding the subtree under the root term with this exact name. Moved in this order, so a term
# under two of these roots goes with the first.
my @TIME_SPLITS = (
    { cvtype => 'toy_ontology', cv => 'time_of_year',    root => 'time of year' },
    { cvtype => 'tod_ontology', cv => 'time_of_day',     root => 'time of day' },
    { cvtype => 'tiy_ontology', cv => 'time_in_years',   root => 'time in years' },
    { cvtype => 'gen_ontology', cv => 'generation',      root => 'generation' },
    { cvtype => 'evt_ontology', cv => 'event_relations', root => 'Event relations' },
);

# For each entry of @TIME_SPLITS:
#  - adds the cvtype to the composable_cvtypes cv.
#  - if the root term is in the time ontology (the cv(s) with the time_ontology cvprop), creates
#    the new cv and moves the root and every term below it into it. "Below" follows
#    cvterm_relationship (subject is the child), only through terms in the root's own cv, so
#    terms of other ontologies are never moved. The new cv gets the cv_visible and cv_editable
#    cvprops of the time ontology, and cvtermpath rows between moved terms follow them.
#  - if the root term is not in the time ontology but is in exactly one other cv, that cv is left
#    as it is (its terms keep their cv) and is given the cvtype, unless it already has another
#    composable cvtype.
#  - otherwise (no root term, or no usable cv for it), creates the new cv empty and gives it the
#    cvtype, so a curator can fill or reassign it.
# Safe to run again: a root moved by an earlier run is found in its new cv, which is kept.
sub _split_time_ontology {
    my ($schema, $dbh, $visible_id, $editable_id) = @_;

    my $composable_cv = $schema->resultset('Cv::Cv')->find_or_create({ name => 'composable_cvtypes' });

    my $time_cv_ids = $dbh->selectcol_arrayref(<<'EOSQL');
SELECT DISTINCT cp.cv_id
FROM cvprop cp
JOIN cvterm type ON type.cvterm_id = cp.type_id
JOIN cv type_cv ON type_cv.cv_id = type.cv_id
WHERE type_cv.name = 'composable_cvtypes' AND type.name = 'time_ontology'
EOSQL
    my %is_time_cv = map { $_ => 1 } @$time_cv_ids;
    print STDERR "TIME ONTOLOGY CV(S): ".(@$time_cv_ids ? join(', ', @$time_cv_ids) : 'none')."\n";

    foreach my $split (@TIME_SPLITS) {
        my ($cvtype_name, $cv_name, $root_name) = @$split{qw(cvtype cv root)};

        # Same db and accession pattern as the other composable cvtypes (db 'null', accession = name).
        my $cvtype = $schema->resultset('Cv::Cvterm')->create_with({
            name   => $cvtype_name,
            cv     => $composable_cv,
            db     => 'null',
            dbxref => $cvtype_name,
        });
        my $cvtype_id = $cvtype->cvterm_id;

        my $roots = $dbh->selectall_arrayref(
            "SELECT cvterm_id, cv_id FROM cvterm WHERE name = ? AND is_obsolete = 0 AND is_relationshiptype = 0 ORDER BY cvterm_id",
            { Slice => {} }, $root_name
        );
        my @time_roots  = grep {  $is_time_cv{ $_->{cv_id} } } @$roots;
        my @other_roots = grep { !$is_time_cv{ $_->{cv_id} } } @$roots;
        my %other_cv_ids = map { $_->{cv_id} => 1 } @other_roots;

        my $target_cv_id;

        if (@time_roots) {
            my $root = $time_roots[0];
            my $source_cv_id = $root->{cv_id};
            my $cv = $schema->resultset('Cv::Cv')->find_or_create({ name => $cv_name });
            $target_cv_id = $cv->cv_id;

            my $subtree = $dbh->selectcol_arrayref(<<'EOSQL', undef, $root->{cvterm_id}, $source_cv_id);
WITH RECURSIVE subtree(cvterm_id) AS (
    SELECT ?::int
  UNION
    SELECT r.subject_id
    FROM subtree
    JOIN cvterm_relationship r ON r.object_id = subtree.cvterm_id
    JOIN cvterm child ON child.cvterm_id = r.subject_id
    WHERE child.cv_id = ?
)
SELECT cvterm_id FROM subtree
EOSQL

            my $ids = join(',', map { int } @$subtree);
            my $moved = $dbh->do("UPDATE cvterm SET cv_id = ? WHERE cvterm_id IN ($ids)", undef, $target_cv_id);
            my $paths = $dbh->do(
                "UPDATE cvtermpath SET cv_id = ? WHERE cv_id = ? AND subject_id IN ($ids) AND object_id IN ($ids)",
                undef, $target_cv_id, $source_cv_id
            );
            print STDERR "MOVED ".($moved + 0)." TERM(S) UNDER '$root_name' FROM CV $source_cv_id TO $cv_name ($target_cv_id), AND ".($paths + 0)." CVTERMPATH ROW(S).\n";

            # The new cv is shown and edited like the time ontology it came from.
            $dbh->do(<<'EOSQL', undef, $target_cv_id, $source_cv_id, $visible_id, $editable_id, $target_cv_id);
INSERT INTO cvprop (cv_id, type_id, value, rank)
SELECT ?, source.type_id, source.value, source.rank
FROM cvprop source
WHERE source.cv_id = ? AND source.type_id IN (?, ?)
  AND NOT EXISTS (
    SELECT 1 FROM cvprop existing
    WHERE existing.cv_id = ? AND existing.type_id = source.type_id
  )
EOSQL
        }
        elsif (keys %other_cv_ids == 1) {
            my ($other_cv_id) = keys %other_cv_ids;
            my ($other_cvtype) = $dbh->selectrow_array(<<'EOSQL', undef, $other_cv_id, $cvtype_id);
SELECT type.name
FROM cvprop cp
JOIN cvterm type ON type.cvterm_id = cp.type_id
JOIN cv type_cv ON type_cv.cv_id = type.cv_id
WHERE type_cv.name = 'composable_cvtypes' AND cp.cv_id = ? AND cp.type_id <> ?
LIMIT 1
EOSQL
            if ($other_cvtype) {
                print STDERR "'$root_name' IS IN CV $other_cv_id, WHICH IS ALREADY THE $other_cvtype; NOT USING IT FOR $cvtype_name.\n";
            } else {
                $target_cv_id = $other_cv_id;
                print STDERR "'$root_name' IS NOT IN THE TIME ONTOLOGY; USING ITS CV $other_cv_id FOR $cvtype_name WITHOUT MOVING ANY TERMS.\n";
            }
        }
        else {
            print STDERR (@other_roots
                ? "'$root_name' IS IN SEVERAL CVS OUTSIDE THE TIME ONTOLOGY; NOT USING ANY OF THEM FOR $cvtype_name.\n"
                : "NO '$root_name' TERM FOUND.\n");
        }

        if (!defined $target_cv_id) {
            $target_cv_id = $schema->resultset('Cv::Cv')->find_or_create({ name => $cv_name })->cv_id;
            print STDERR "USING CV $cv_name ($target_cv_id) FOR $cvtype_name.\n";
        }

        # Only one cv per (non-trait) composable cvtype.
        $dbh->do("DELETE FROM cvprop WHERE type_id = ? AND cv_id <> ?", undef, $cvtype_id, $target_cv_id);
        $dbh->do(<<'EOSQL', undef, $target_cv_id, $cvtype_id, $target_cv_id, $cvtype_id);
INSERT INTO cvprop (cv_id, type_id)
SELECT ?, ?
WHERE NOT EXISTS (SELECT 1 FROM cvprop WHERE cv_id = ? AND type_id = ?)
EOSQL
    }
}

# Adds the 'marker_metadata_trait_ontology_root' cvterm to the trait_property cv. A cvtermprop of
# this type on a trait ontology term marks it as a root whose child variables can annotate genetic
# marker data (this replaces the marker_metadata_trait_ontology_root config key). Marks the root of
# the default trait ontology, unless some term already has the property. The root is picked as in
# CXGN::Onto::composable_cv_root_cvterm: the cv's only term with no parent in the cv or, if it has
# several, the only one of them with children in the cv. If there is no default trait ontology or
# no single root, nothing is marked.
sub _mark_marker_metadata_root {
    my ($schema, $dbh) = @_;

    my $name = 'marker_metadata_trait_ontology_root';
    my $type = $schema->resultset('Cv::Cvterm')->create_with({
        name => $name,
        cv   => 'trait_property',
    });
    # create_with() ignores 'definition', so set it explicitly
    $type->update({ definition => 'Marks a trait ontology term whose child variables can be used to annotate genetic marker data.' });
    my $type_id = $type->cvterm_id;

    my ($already_marked) = $dbh->selectrow_array("SELECT count(*) FROM cvtermprop WHERE type_id = ?", undef, $type_id);
    if ($already_marked) {
        print STDERR "$already_marked TERM(S) ALREADY MARKED AS $name; NOT MARKING ANOTHER.\n";
        return;
    }

    my ($default_cv_id) = $dbh->selectrow_array(<<'EOSQL');
SELECT cp.cv_id
FROM cvprop cp
JOIN cvterm type ON type.cvterm_id = cp.type_id
JOIN cv type_cv ON type_cv.cv_id = type.cv_id
WHERE type_cv.name = 'composable_cvtypes' AND type.name = 'trait_ontology' AND cp.value = 'default'
ORDER BY cp.cv_id
LIMIT 1
EOSQL
    if (!defined $default_cv_id) {
        print STDERR "NO DEFAULT TRAIT ONTOLOGY; NOT MARKING A $name.\n";
        return;
    }

    # Terms with no parent in the cv, and whether they have children in it.
    my $roots = $dbh->selectall_arrayref(<<'EOSQL', undef, $default_cv_id);
SELECT cvterm.cvterm_id,
    EXISTS (
        SELECT 1 FROM cvterm_relationship r
        JOIN cvterm child ON child.cvterm_id = r.subject_id
        WHERE r.object_id = cvterm.cvterm_id AND child.cv_id = cvterm.cv_id
    ) AS has_children
FROM cvterm
WHERE cvterm.cv_id = ? AND cvterm.is_obsolete = 0 AND cvterm.is_relationshiptype = 0
  AND NOT EXISTS (
    SELECT 1 FROM cvterm_relationship r
    JOIN cvterm parent ON parent.cvterm_id = r.object_id
    WHERE r.subject_id = cvterm.cvterm_id AND parent.cv_id = cvterm.cv_id
  )
ORDER BY cvterm.cvterm_id
EOSQL
    my @with_children = grep { $_->[1] } @$roots;
    my $root_id = @$roots == 1        ? $roots->[0][0]
                : @with_children == 1 ? $with_children[0][0]
                :                       undef;
    if (!defined $root_id) {
        print STDERR "NO SINGLE ROOT TERM IN THE DEFAULT TRAIT ONTOLOGY (CV $default_cv_id); NOT MARKING A $name.\n";
        return;
    }

    $dbh->do("INSERT INTO cvtermprop (cvterm_id, type_id, value, rank) VALUES (?, ?, '1', 0)", undef, $root_id, $type_id);
    print STDERR "MARKED TERM $root_id, THE ROOT OF THE DEFAULT TRAIT ONTOLOGY (CV $default_cv_id), AS $name.\n";
}


####
1; #
####
