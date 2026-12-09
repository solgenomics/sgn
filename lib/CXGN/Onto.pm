package CXGN::Onto;

use Moose;
use Moose::Util::TypeConstraints;
use Data::Dumper;
use JSON::Any;
use Try::Tiny;
use Bio::Chado::Schema;
use SGN::Model::Cvterm;
use Sort::Naturally;
use List::Util qw/max/;

has 'schema' => (
    isa => 'Bio::Chado::Schema',
    is => 'rw',
    required => 1
    );

=head2 get_terms

parameters: cv_id

returns: terms of the cv, as [cvterm_id, 'name|DB:accession'], sorted naturally
by name. Terms with a non-numeric (or zero) accession are left out.

In a cv with relationships between its terms, these are the terms that are the
subject of a relationship (which leaves out the root). In a flat cv (see
_cv_is_flat), every non-obsolete term that is not a relationship type.

Side Effects: none

=cut

sub get_terms {
      my $self = shift;
      my $cv_id = shift;

      my $query = $self->_cv_is_flat($cv_id)
          ? "SELECT cvterm_id, dbxref.accession, (((cvterm.name::text || '|'::text) || db.name::text) || ':'::text) || dbxref.accession::text AS name
                  FROM cvterm
                  JOIN dbxref USING(dbxref_id)
                  JOIN db USING(db_id)
                  WHERE cv_id = ? AND is_obsolete = ? AND is_relationshiptype = 0
                  ORDER BY 3"
          : "SELECT distinct(cvterm_id), dbxref.accession, (((cvterm.name::text || '|'::text) || db.name::text) || ':'::text) || dbxref.accession::text AS name
                  FROM cvterm
                  JOIN dbxref USING(dbxref_id)
                  JOIN db USING(db_id)
                  JOIN cvterm_relationship is_subject ON cvterm.cvterm_id = is_subject.subject_id
                  WHERE cv_id = ? AND is_obsolete = ?
                  GROUP BY 1,2,3
                  ORDER BY 3";

      my $h = $self->schema->storage->dbh->prepare($query);
      $h->execute($cv_id, '0');

      my @results;
      while (my ($id, $accession, $name) = $h->fetchrow_array()) {
          if ($accession +0 != 0) {
              push @results, [$id, $name];
          }
      }
      #sort naturally by cvterm name
      my @sorted = sort { ncmp($a->[1], $b->[1]) } @results;
      return @sorted;
}

=head2 get_variables

parameters: cv_id

returns: terms of the cv with a VARIABLE_OF relationship, like get_terms. A
flat cv (see _cv_is_flat) has no VARIABLE_OF relationships, so for one this
returns get_terms instead.

Side Effects: none

=cut

sub get_variables {
      my $self = shift;
      my $cv_id = shift;

      return $self->get_terms($cv_id) if $self->_cv_is_flat($cv_id);

      my $schema = $self->schema();

      my $relationship_cv = $schema->resultset("Cv::Cv")->find({ name => 'relationship'});
      my $rel_cv_id;
      if ($relationship_cv) {
          $rel_cv_id = $relationship_cv->cv_id ;
      } else {
          print STDERR "relationship ontology is not found in the database\n";
      }

      my $variable_relationship = $schema->resultset("Cv::Cvterm")->find({ name => 'VARIABLE_OF'  , cv_id => $rel_cv_id });

      my $variable_id;
      if ($variable_relationship) {  $variable_id = $variable_relationship->cvterm_id(); }

      my $query = "SELECT distinct(cvterm_id), dbxref.accession, (((cvterm.name::text || '|'::text) || db.name::text) || ':'::text) || dbxref.accession::text AS name
                  FROM cvterm
                  JOIN dbxref USING(dbxref_id)
                  JOIN db USING(db_id)
                  JOIN cvterm_relationship is_subject ON cvterm.cvterm_id = is_subject.subject_id
                  WHERE cv_id = ? AND is_subject.type_id = ? AND is_obsolete = ?
                  GROUP BY 1,2,3
                  ORDER BY 3";


      my $h = $self->schema->storage->dbh->prepare($query);
      $h->execute($cv_id, $variable_id,'0');

      my @results;
      while (my ($id, $accession, $name) = $h->fetchrow_array()) {
          if ($accession +0 != 0) {
              push @results, [$id, $name];
          }
      }
      #sort naturally by cvterm name
      my @sorted = sort { ncmp($a->[1], $b->[1]) } @results;

      return @sorted;
}

=head2 get_root_nodes

parameters: CV type

returns: Root nodes of CVs matching given CV type (as defined in CVProp), as
[cv_id, 'DB:accession name'].

A root node is a term with no parent in its own cv (see _no_parent_in_cv_sql):
relationships to terms of other cvs don't count, such as a composed term's
'contains' link or the split time ontology terms' link to 'Time'. So in a flat
cv every term is a root; use get_ontology_choices for one row per cv.

Side Effects: none

=cut

sub get_root_nodes {
      my $self = shift;
      my $cv_type = shift;

      my $query = "SELECT cv.cv_id, (((db.name::text || ':'::text) || dbxref.accession::text) || ' '::text) || cvterm.name AS name
                    FROM cv
                    JOIN cvprop ON(cv.cv_id = cvprop.cv_id AND cvprop.type_id IN (SELECT cvterm_id from cvterm where cvterm.name = ?))
                    JOIN cvterm on(cvprop.cv_id = cvterm.cv_id)
                    JOIN dbxref USING(dbxref_id)
                    JOIN db USING(db_id)
                    WHERE " . _no_parent_in_cv_sql('cvterm') . " AND cvterm.is_obsolete= 0 AND cvterm.is_relationshiptype = 0 AND db.name <> '' AND db.name <> 'null'";

      my $h = $self->schema->storage->dbh->prepare($query);
      $h->execute($cv_type);

      my @results;
      while (my ($id, $name) = $h->fetchrow_array()) {
        push @results, [$id, $name];
      }

      return @results;
}

=head2 get_ontology_choices

parameters: composable_cvtype (e.g. 'trait_ontology')

returns: one [cv_id, label] per cv assigned the cvtype, sorted by cv_id, for
the composer pages' "Pick an Ontology" box. The label is the cv's root node
label ('DB:accession name', see get_root_nodes) if it has exactly one root, or
'DB: cv_name' if it has several (a flat cv) or none ('cv_name' if the cv has no
terms, so no db).

Dies if the composable_cvtype does not exist (see get_composable_cvs_of_type).

Side Effects: none

=cut

sub get_ontology_choices {
    my $self = shift;
    my $cvtype = shift;

    my $cvs = $self->get_composable_cvs_of_type($cvtype);

    my %roots;
    foreach my $root ($self->get_root_nodes($cvtype)) {
        push @{ $roots{$root->[0]} }, $root->[1];
    }

    my @choices;
    foreach my $cv_id (sort { $a <=> $b } keys %$cvs) {
        my @cv_roots = @{ $roots{$cv_id} || [] };
        my ($cv_name, $db_name) = @{ $cvs->{$cv_id} }{qw(cv_name db_name)};
        my $label = @cv_roots == 1 ? $cv_roots[0]
            : defined $db_name ? "$db_name: $cv_name"
            : $cv_name;
        push @choices, [ $cv_id, $label ];
    }
    return @choices;
}

# SQL condition: the term $alias (a cvterm row) has no parent in its own cv.
# Relationships to terms of other cvs don't count.
sub _no_parent_in_cv_sql {
    my $alias = shift;
    return "NOT EXISTS (
                SELECT 1 FROM cvterm_relationship r
                JOIN cvterm parent ON parent.cvterm_id = r.object_id
                WHERE r.subject_id = $alias.cvterm_id AND parent.cv_id = $alias.cv_id
              )";
}

# True if no relationship has both its subject and object in the cv.
# Relationships to terms of other cvs (e.g. 'contains' links to composed terms) don't count.
sub _cv_is_flat {
    my $self = shift;
    my $cv_id = shift;

    my ($has_relationship) = $self->schema()->storage->dbh->selectrow_array(
        "SELECT EXISTS (
            SELECT 1 FROM cvterm_relationship r
            JOIN cvterm subject ON subject.cvterm_id = r.subject_id
            JOIN cvterm object ON object.cvterm_id = r.object_id
            WHERE subject.cv_id = ? AND object.cv_id = subject.cv_id
        )",
        undef, $cv_id
    );
    return !$has_relationship;
}

=head2 get_cv_root_nodes

parameters: CV id(s) listref

returns: List of root nodes matching the CVs supplied [cv_id, root term full name, cvterm_id]

Side Effects: none

=cut

sub get_cv_root_nodes {
    my $self = shift;
    my $cv_ids = shift;

    my $schema = $self->schema();

    my $visible_term = $schema->resultset('Cv::Cvterm')->find(
        { 'me.name' => 'cv_visible', 'cv.name' => 'cv_property' },
        { join => 'cv' }
    );
    if (!$visible_term) {
        die "The 'cv_visible' term was not found in the 'cv_property' cv. Have the dbpatches been run?\n";
    }

    my $placeholder = join(',', ('?') x @$cv_ids);

    my $q = "SELECT cv.cv_id, (((db.name::text || ':'::text) || dbxref.accession::text) || ' '::text) || cvterm.name AS name, cvterm.cvterm_id
        FROM cv
        JOIN cvprop ON(cvprop.cv_id = cv.cv_id AND cvprop.type_id = ?)
        JOIN cvterm on(cv.cv_id = cvterm.cv_id)
        JOIN dbxref USING(dbxref_id)
        JOIN db USING(db_id)
        LEFT JOIN cvterm_relationship ON(cvterm.cvterm_id=cvterm_relationship.subject_id)
        WHERE cvterm_relationship.subject_id IS NULL AND cvterm.is_obsolete= 0 AND cvterm.is_relationshiptype = 0 AND db.name <> '' AND db.name <> 'null' AND cvprop.value = '1' AND cv.cv_id IN ($placeholder)";

    my $h = $schema->storage->dbh->prepare($q);
    $h->execute($visible_term->cvterm_id, @$cv_ids);

    my @results;
    while (my ($cv_id, $name, $cvterm_id) = $h->fetchrow_array()) {
        push @results, [ $cv_id, $name, $cvterm_id ];
    }

    return @results;
}

=head2 onto_root_namespaces

parameters: none

returns: hashref of all CVs marked visible (cvprop of type cv_visible with
value 1), in the form cv_id => { db_name => db.name, cv_name => cv.name }.

Replaces the old onto_root_namespaces configuration key.

A CV's db_name is the db that most of its (non-obsolete) terms belong to,
since a CV's terms can in principle come from more than one db. CVs with
no terms, or whose terms only belong to the '' or 'null' dbs, are omitted.

Side Effects: none

=cut

sub onto_root_namespaces {
    my $self = shift;
    my $schema = $self->schema();

    my $visible_term = $schema->resultset('Cv::Cvterm')->find(
        { 'me.name' => 'cv_visible', 'cv.name' => 'cv_property' },
        { join => 'cv' }
    );
    if (!$visible_term) {
        die "The 'cv_visible' term was not found in the 'cv_property' cv. Have the dbpatches been run?\n";
    }

    my $q = "SELECT DISTINCT ON (cv.cv_id) cv.cv_id, cv.name, db.name
        FROM cv
        JOIN cvprop ON(cvprop.cv_id = cv.cv_id AND cvprop.type_id = ?)
        JOIN cvterm ON(cvterm.cv_id = cv.cv_id)
        JOIN dbxref USING(dbxref_id)
        JOIN db USING(db_id)
        WHERE cvprop.value = '1' AND cvterm.is_obsolete = 0 AND db.name <> '' AND db.name <> 'null'
        GROUP BY cv.cv_id, cv.name, db.name
        ORDER BY cv.cv_id, count(*) DESC, db.name";

    my $h = $schema->storage->dbh->prepare($q);
    $h->execute($visible_term->cvterm_id);

    my %namespaces;
    while (my ($cv_id, $cv_name, $db_name) = $h->fetchrow_array()) {
        $namespaces{$cv_id} = { db_name => $db_name, cv_name => $cv_name };
    }

    return \%namespaces;
}

=head2 visible_ontologies

See onto_root_namespaces

=cut

sub visible_ontologies {
    my $self = shift;
    return $self->onto_root_namespaces();
}

=head2 trait_ontology_db_names

Replaces the deprecated config key of the same name.

Returns a listref of the dbnames of trait ontologies, as
determined by the cvprop table. 

=cut

sub trait_ontology_db_names {
    my $self = shift;
    my $trait_ontologies = $self->trait_ontologies();

    # Several trait cvs can share a db, and a cv with no terms has no db_name.
    my %seen;
    my @db_names = grep { defined $_ && !$seen{$_}++ }
        map { $trait_ontologies->{$_}->{db_name} }
        sort { $a <=> $b } keys %$trait_ontologies;

    return \@db_names;
}

=head2 trait_ontology_cv_names

Replaces the deprecated config key of the same name.

Returns a listref of the cv names of trait ontologies, as
determined by the cvprop table. 

=cut

sub trait_ontology_cv_names {
    my $self = shift;
    my $trait_ontologies = $self->trait_ontologies();

    my @cv_names = map { $trait_ontologies->{$_}->{cv_name} }
        sort { $a <=> $b } keys %$trait_ontologies;

    return \@cv_names;
}

=head2 trait_ontology_cv_ids

Returns a listref of the cv_ids of trait ontologies, sorted ascending, as
determined by the cvprop table.

=cut

sub trait_ontology_cv_ids {
    my $self = shift;
    my $trait_ontologies = $self->trait_ontologies();

    my @cv_ids = sort { $a <=> $b } keys %$trait_ontologies;

    return \@cv_ids;
}

=head2 default_trait_ontology_cv_id

Returns the cv_id of the default trait ontology: the trait ontology whose
trait_ontology cvprop row has the value 'default'. This is where new
variables go when no ontology is asked for and there are several trait
ontologies.

Only one trait ontology should be the default; if several are, the one with
the lowest cv_id is returned. Returns undef if none is the default.

The default is kept up to date by set_default_trait_ontology,
assign_composable_cvtype and unassign_composable_cvtype: whenever there is at
least one trait ontology, exactly one of them is the default.

=cut

sub default_trait_ontology_cv_id {
    my $self = shift;

    my $type_term = $self->_get_composable_cvtype_term('trait_ontology');

    my ($cv_id) = $self->schema()->storage->dbh->selectrow_array(
        "SELECT cv_id FROM cvprop WHERE type_id = ? AND value = 'default' ORDER BY cv_id LIMIT 1",
        undef, $type_term->cvterm_id
    );

    return $cv_id;
}

=head2 set_default_trait_ontology

parameters: cv_id (of a trait ontology)

Makes the trait ontology the default one, by setting the value of its
trait_ontology cvprop to 'default'. The previous default (if any) loses its
'default' value in the same transaction, so there is never more or less than
one default. The cvprop table is locked for the transaction (see
assign_composable_cvtype).

There is deliberately no way to unset the default: it only moves from one
trait ontology to another.

Dies if the cv_id does not exist or is not a trait ontology.

=cut

sub set_default_trait_ontology {
    my $self = shift;
    my $cv_id = shift;
    my $schema = $self->schema();

    if (!defined $cv_id || $cv_id !~ /^\d+$/) {
        die "A valid cv_id is required.\n";
    }
    my $cv = $schema->resultset('Cv::Cv')->find({ cv_id => $cv_id });
    if (!$cv) {
        die "No cv found with cv_id $cv_id.\n";
    }
    my $type_id = $self->_get_composable_cvtype_term('trait_ontology')->cvterm_id;

    $schema->txn_do(sub {
        $self->_lock_cvprop();
        my $is_trait_ontology = $schema->resultset('Cv::Cvprop')->search({ cv_id => $cv_id, type_id => $type_id })->count();
        if (!$is_trait_ontology) {
            die "cv_id $cv_id is not a trait ontology.\n";
        }
        $self->_move_default_trait_ontology($type_id, $cv_id);
    });

    return 1;
}

# Makes $cv_id the only default trait ontology: clears 'default' from every other trait_ontology
# cvprop and sets it on $cv_id's. Call it inside a transaction; $cv_id must be a trait ontology.
sub _move_default_trait_ontology {
    my $self = shift;
    my $type_id = shift;
    my $cv_id = shift;

    my $trait_ontology_props = $self->schema()->resultset('Cv::Cvprop')->search({ type_id => $type_id });
    $trait_ontology_props->search({ cv_id => { '!=' => $cv_id }, value => 'default' })->update({ value => undef });
    $trait_ontology_props->search({ cv_id => $cv_id })->update({ value => 'default' });
}

# Makes sure a default trait ontology exists whenever there is a trait ontology. If none is the
# default, $preferred_cv_id becomes the default when given, otherwise the trait ontology with the
# lowest cv_id. Call it inside a transaction.
sub _ensure_default_trait_ontology {
    my $self = shift;
    my $preferred_cv_id = shift;

    my $type_id = $self->_get_composable_cvtype_term('trait_ontology')->cvterm_id;
    my $trait_ontology_props = $self->schema()->resultset('Cv::Cvprop')->search({ type_id => $type_id });

    return if $trait_ontology_props->search({ value => 'default' })->count();

    my $new_default_cv_id = $preferred_cv_id;
    if (!defined $new_default_cv_id) {
        my $first = $trait_ontology_props->search({}, { order_by => 'cv_id', rows => 1 })->single();
        return if !$first; # no trait ontologies left
        $new_default_cv_id = $first->cv_id;
    }
    $self->_move_default_trait_ontology($type_id, $new_default_cv_id);
}

=head2 trait_ontology_cvterm_names

Replaces the deprecated config key of the same name.

Returns a listref of the cvterm names of trait ontologies, as
determined by the cvprop table.

The cvterm name of an ontology is the name of its root term (a non-obsolete
term that is not the subject of any cvterm_relationship), as with the old
config key (e.g. 'Solanaceae trait ontology').

=cut

sub trait_ontology_cvterm_names {
    my $self = shift;
    my $trait_ontologies = $self->trait_ontologies();

    my @cv_ids = sort { $a <=> $b } keys %$trait_ontologies;
    return [] if !@cv_ids;

    # Root terms aren't part of trait_ontologies' data, so look them up for its cvs.
    my $placeholders = join(',', ('?') x @cv_ids);
    my $q = "SELECT cvterm.name
        FROM cvterm
        LEFT JOIN cvterm_relationship ON(cvterm.cvterm_id = cvterm_relationship.subject_id)
        WHERE cvterm_relationship.subject_id IS NULL AND cvterm.is_obsolete = 0
            AND cvterm.is_relationshiptype = 0 AND cvterm.cv_id IN ($placeholders)
        ORDER BY cvterm.cv_id, cvterm.name";

    my $cvterm_names = $self->schema()->storage->dbh->selectcol_arrayref($q, undef, @cv_ids);

    return $cvterm_names;
}

=head2 trait_ontologies

Returns a hash of $cv_id => {cv_name => $cv_name, db_name => $db_name}
for all trait_ontology cvtypes, as defined in the cvprop table.

Returned as a hashref, like onto_root_namespaces. See get_composable_cvs_of_type.

=cut

sub trait_ontologies {
    my $self = shift;
    return $self->get_composable_cvs_of_type('trait_ontology');
}

=head2 treatment_ontologies

Returns a hash of $cv_id => {cv_name => $cv_name, db_name => $db_name}
for all experiment_treatment_ontology cvtypes, as defined in the cvprop table.

Returned as a hashref, like onto_root_namespaces. See get_composable_cvs_of_type.

=cut

sub treatment_ontologies {
    my $self = shift;
    return $self->get_composable_cvs_of_type('experiment_treatment_ontology');
}

=head2 editable_ontologies

Replaces the deprecated allow_trait_edits config key.

Returns a hash of $cv_id => {cv_name => $cv_name, db_name => $db_name}
for all editable ontologies.

Returned as a hashref, like onto_root_namespaces. A cv is editable when it has
a cvprop of type cv_editable (in the cv_property cv) with value 1. db_name is
the db used by most of the cv's non-obsolete terms, or undef if the cv has no
such terms.

Dies if the cv_editable term does not exist.

=cut

sub editable_ontologies {
    my $self = shift;
    my $schema = $self->schema();

    my $editable_term = $schema->resultset('Cv::Cvterm')->find(
        { 'me.name' => 'cv_editable', 'cv.name' => 'cv_property' },
        { join => 'cv' }
    );
    if (!$editable_term) {
        die "The 'cv_editable' term was not found in the 'cv_property' cv. Have the dbpatches been run?\n";
    }

    my $top_db_sql = _top_db_of_cv_sql('cv.cv_id');
    my $q = "SELECT cv.cv_id, cv.name, top_db.name
        FROM cv
        JOIN cvprop ON(cvprop.cv_id = cv.cv_id AND cvprop.type_id = ?)
        LEFT JOIN LATERAL ($top_db_sql) top_db ON true
        WHERE cvprop.value = '1'";

    my $h = $schema->storage->dbh->prepare($q);
    $h->execute($editable_term->cvterm_id);

    my %cvs;
    while (my ($cv_id, $cv_name, $db_name) = $h->fetchrow_array()) {
        $cvs{$cv_id} = { cv_name => $cv_name, db_name => $db_name };
    }

    return \%cvs;
}

=head2 editable_ontology_db_names

Returns a sorted listref of the distinct db names of the editable ontologies
(see editable_ontologies). Editable cvs with no terms have no db and are left out.

=cut

sub editable_ontology_db_names {
    my $self = shift;
    my $editable = $self->editable_ontologies();

    my %seen;
    my @db_names = sort grep { defined $_ && !$seen{$_}++ } map { $_->{db_name} } values %$editable;

    return \@db_names;
}

=head2 editable_ontologies_of_type

parameters: composable_cvtype (e.g. 'trait_ontology', 'experiment_treatment_ontology')

Returns the cvs assigned that composable cvtype (see get_composable_cvs_of_type)
that are also editable (see editable_ontologies), in the same
cv_id => { cv_name, db_name } hashref shape.

=cut

sub editable_ontologies_of_type {
    my $self = shift;
    my $composable_cvtype = shift;

    my $of_type = $self->get_composable_cvs_of_type($composable_cvtype);
    my $editable = $self->editable_ontologies();

    my %cvs = map { $_ => $of_type->{$_} } grep { exists $editable->{$_} } keys %$of_type;

    return \%cvs;
}

=head2 is_cv_editable

parameters: cv_id

Returns 1 if the cv is editable (see editable_ontologies), 0 otherwise.

=cut

sub is_cv_editable {
    my $self = shift;
    my $cv_id = shift;

    return 0 if !defined $cv_id;
    return exists $self->editable_ontologies()->{$cv_id} ? 1 : 0;
}

=head2 visible_cv_ids_for_db_names

parameters: listref of db names

returns: sorted list of the cv_ids of visible CVs (see onto_root_namespaces)
whose db_name is one of those given. Lets pages that are configured by db
name open the ontology browser, which works on cv_ids.

=cut

sub visible_cv_ids_for_db_names {
    my $self = shift;
    my $db_names = shift || [];

    my %wanted = map { $_ => 1 } grep { defined && length } @$db_names;
    my $namespaces = $self->onto_root_namespaces();

    return sort { $a <=> $b } grep { $wanted{ $namespaces->{$_}->{db_name} } } keys %$namespaces;
}

# Returns the cvterm row for $composable_cvtype in the 'composable_cvtypes' cv, or dies.
sub _get_composable_cvtype_term {
    my $self = shift;
    my $composable_cvtype = shift;

    if (!defined $composable_cvtype || !length $composable_cvtype) {
        die "A composable cvtype is required.\n";
    }

    my $term = $self->schema()->resultset('Cv::Cvterm')->find(
        { 'me.name' => $composable_cvtype, 'cv.name' => 'composable_cvtypes' },
        { join => 'cv' }
    );
    if (!$term) {
        die "'$composable_cvtype' is not a cvterm in the 'composable_cvtypes' cv.\n";
    }
    return $term;
}

# The db of a cv is the db used by most of its non-obsolete terms (ties go to the first db name).
# Returns SQL selecting that db's name for the cv whose cv_id is $cv_id_sql (a column or a
# placeholder); it selects no row if the cv has no such terms.
sub _top_db_of_cv_sql {
    my $cv_id_sql = shift;
    return "SELECT db.name
        FROM cvterm
        JOIN dbxref USING(dbxref_id)
        JOIN db USING(db_id)
        WHERE cvterm.cv_id = $cv_id_sql AND cvterm.is_obsolete = 0 AND db.name <> '' AND db.name <> 'null'
        GROUP BY db.name
        ORDER BY count(*) DESC, db.name
        LIMIT 1";
}

# Returns the name of the db of the cv (see _top_db_of_cv_sql), or undef if it has no terms.
sub _cv_db_name {
    my $self = shift;
    my $cv_id = shift;
    my ($db_name) = $self->schema()->storage->dbh->selectrow_array(_top_db_of_cv_sql('?'), undef, $cv_id);
    return $db_name;
}

# Locks the cvprop table against other writers until the current transaction ends, so that
# concurrent changes to composable cvtypes and the default trait ontology are serialized: their
# checks (one default trait ontology, one trait ontology per db) can't race. Readers are not
# blocked. Call it first thing inside a transaction.
sub _lock_cvprop {
    my $self = shift;
    $self->schema()->storage->dbh->do('LOCK TABLE cvprop IN SHARE ROW EXCLUSIVE MODE');
}

# Composable cvtypes whose ontologies are fixed: the cvs that have them are part of how
# composed variables, treatments, time points and units work, so they can't be reassigned.
my @PROTECTED_COMPOSABLE_CVTYPES = qw(
    composed_trait_ontology
    composed_experiment_treatment_ontology
    time_ontology
    unit_ontology
);
my %IS_PROTECTED_COMPOSABLE_CVTYPE = map { $_ => 1 } @PROTECTED_COMPOSABLE_CVTYPES;

=head2 protected_composable_cvtypes

returns: arrayref of the names of the protected composable cvtypes
(composed_trait_ontology, composed_experiment_treatment_ontology, time_ontology
and unit_ontology).

The cv assigned a protected cvtype keeps it: assign_composable_cvtype and
unassign_composable_cvtype die rather than remove it from that cv, give that cv
another cvtype, or assign the protected cvtype to any other cv.

May be called as a class or an object method.

=cut

sub protected_composable_cvtypes {
    return [ @PROTECTED_COMPOSABLE_CVTYPES ];
}

=head2 is_protected_composable_cvtype

parameters: composable_cvtype name

returns: true if it is a protected composable cvtype (see protected_composable_cvtypes).
May be called as a class or an object method.

=cut

sub is_protected_composable_cvtype {
    my $self = shift;
    my $composable_cvtype = shift;
    return (defined $composable_cvtype && $IS_PROTECTED_COMPOSABLE_CVTYPE{$composable_cvtype}) ? 1 : 0;
}

=head2 protected_composable_cvtype_of_cv

parameters: cv_id

returns: the name of the protected composable cvtype assigned to the cv (see
protected_composable_cvtypes), or undef if it has none.

=cut

sub protected_composable_cvtype_of_cv {
    my $self = shift;
    my $cv_id = shift;
    return undef if !defined $cv_id || $cv_id !~ /^\d+$/;

    my ($type) = sort grep { $IS_PROTECTED_COMPOSABLE_CVTYPE{$_} } $self->_composable_cvtypes_of_cv($cv_id);
    return $type;
}

# Names of the composable cvtypes assigned to the cv through cvprop
sub _composable_cvtypes_of_cv {
    my $self = shift;
    my $cv_id = shift;
    return @{ $self->schema()->storage->dbh->selectcol_arrayref(
        "SELECT DISTINCT type.name
        FROM cvprop
        JOIN cvterm type ON type.cvterm_id = cvprop.type_id
        JOIN cv type_cv ON type_cv.cv_id = type.cv_id AND type_cv.name = 'composable_cvtypes'
        WHERE cvprop.cv_id = ?",
        undef, $cv_id
    ) };
}

# Dies if changing the cv's composable cvtype to $new_cvtype (undef to unassign it) would move
# a protected composable cvtype: off the cv that has it, or onto another cv. Reassigning a cv
# its own protected cvtype (and nothing else) is allowed, as it changes nothing.
sub _check_protected_cvtype_change {
    my $self = shift;
    my $cv = shift;
    my $new_cvtype = shift;

    my @current = $self->_composable_cvtypes_of_cv($cv->cv_id());
    my ($protected) = sort grep { $IS_PROTECTED_COMPOSABLE_CVTYPE{$_} } @current;

    if (defined $protected) {
        return if defined $new_cvtype && $new_cvtype eq $protected && @current == 1;
        die "Cannot change the composable cvtype of ".$cv->name().": it is the $protected, which is protected.\n";
    }
    if ($self->is_protected_composable_cvtype($new_cvtype)) {
        die "Cannot assign $new_cvtype to ".$cv->name().": $new_cvtype is a protected composable cvtype and its ontology cannot be changed.\n";
    }
}

# Component categories of composed terms, in the order their names appear in a composed term's
# name (see SGN::Model::Cvterm::get_traits_from_component_categories), with the composable cvtype
# each comes from. tod, toy, tiy, gen and evt are the parts of the time ontology, each in a cv of
# its own (split out by the OverhaulCvManagement dbpatch); the composer pages list the children of
# their root terms (see composable_cv_root_cvterm).
my @COMPOSABLE_CVS = (
    [ trait                => 'trait_ontology' ],
    [ object               => 'object_ontology' ],
    [ attribute            => 'attribute_ontology' ],
    [ tod                  => 'tod_ontology' ],
    [ toy                  => 'toy_ontology' ],
    [ tiy                  => 'tiy_ontology' ],
    [ gen                  => 'gen_ontology' ],
    [ evt                  => 'evt_ontology' ],
    [ unit                 => 'unit_ontology' ],
    [ method               => 'method_ontology' ],
    [ meta                 => 'metadata_ontology' ],
    [ experiment_treatment => 'experiment_treatment_ontology' ],
);
my %COMPOSABLE_CV_CVTYPE = map { $_->[0] => $_->[1] } @COMPOSABLE_CVS;
my %TIME_COMPOSABLE_CVTYPE = map { $_ => 1 } qw(tod_ontology toy_ontology tiy_ontology gen_ontology evt_ontology);
# The root terms of the time categories' cvs (see composable_cv_root_cvterm)
my %COMPOSABLE_CV_ROOT_NAME = (
    tod => 'time of day',
    toy => 'time of year',
    tiy => 'time in years',
    gen => 'generation',
    evt => 'Event relations',
);

=head2 composable_cvs

returns: arrayref of the component categories that can be composed, as short
names (trait, object, attribute, tod, toy, tiy, gen, evt, unit, method, meta,
experiment_treatment), for every category whose composable cvtype (see
composable_cv_cvtype) is assigned to at least one cv in the cvprop table.

Replaces the deprecated composable_cvs config key. Curators control the list by
assigning and unassigning composable cvtypes in the ontology manager.

The list is always in the same order (the order above), which is the order the
components appear in the names of composed terms.

=cut

sub composable_cvs {
    my $self = shift;

    my %assigned = map { $_ => 1 } @{ $self->schema()->storage->dbh->selectcol_arrayref(
        "SELECT DISTINCT type.name
        FROM cvprop
        JOIN cvterm type ON type.cvterm_id = cvprop.type_id
        JOIN cv type_cv ON type_cv.cv_id = type.cv_id AND type_cv.name = 'composable_cvtypes'"
    ) };

    return [ map { $_->[0] } grep { $assigned{ $_->[1] } } @COMPOSABLE_CVS ];
}

=head2 composable_cv_cvtype

parameters: a component category short name, as returned by composable_cvs

returns: the composable cvtype it comes from (e.g. 'meta' => 'metadata_ontology',
'tod' => 'tod_ontology'), or undef if the name is not a component category.
May be called as a class or an object method.

=cut

sub composable_cv_cvtype {
    my $self = shift;
    my $name = shift;
    return defined $name ? $COMPOSABLE_CV_CVTYPE{$name} : undef;
}

=head2 is_time_composable_cv

parameters: a component category short name, as returned by composable_cvs

returns: true if the category is one of the parts of the time ontology (tod,
toy, tiy, gen, evt). The composer pages list these from the children of the
category's root term (see composable_cv_root_cvterm) rather than from the whole
cv. May be called as a class or an object method.

=cut

sub is_time_composable_cv {
    my $self = shift;
    my $name = shift;
    my $cvtype = $self->composable_cv_cvtype($name);
    return (defined $cvtype && $TIME_COMPOSABLE_CVTYPE{$cvtype}) ? 1 : 0;
}

=head2 composable_cv_root_cvterm

parameters: a component category short name (tod, toy, tiy, gen, evt or meta)

returns: the root term of the cv assigned the category's composable cvtype, as
'name|DB:accession' (e.g. 'time of year|TIME:0000005'), the form the composer
pages pass to /ajax/html/select/ontology_children. Returns undef if no cv is
assigned the cvtype, or if no single root term can be picked.

Replaces the composable_*_root_cvterm config keys. In the assigned cv, the root is:
the term with the category's known root name, if the cv has one (tod 'time of
day', toy 'time of year', tiy 'time in years', gen 'generation', evt 'Event
relations'; meta has none). These are the terms the OverhaulCvManagement dbpatch
split the time ontology on; matching the name also finds 'Event relations' where
a site keeps it, not as a root, in an ontology of its own.
Otherwise the cv's only root (a term with no parent in the same cv; parents in
other cvs, like the split terms' link to 'Time', don't count); or, if it has
several, the only one of them with children in the cv.

=cut

sub composable_cv_root_cvterm {
    my $self = shift;
    my $name = shift;
    my $dbh = $self->schema()->storage->dbh;

    my $cvtype = $self->composable_cv_cvtype($name);
    return undef if !$cvtype;

    my ($cv_id) = sort { $a <=> $b } keys %{ $self->get_composable_cvs_of_type($cvtype) };
    return undef if !defined $cv_id;

    my $root_id;
    if (my $root_name = $COMPOSABLE_CV_ROOT_NAME{$name}) {
        ($root_id) = $dbh->selectrow_array(
            "SELECT cvterm_id FROM cvterm WHERE cv_id = ? AND name = ? AND is_obsolete = 0",
            undef, $cv_id, $root_name
        );
    }

    if (!$root_id) {
        # terms with no parent in this cv, and whether they have children in it
        my $roots = $dbh->selectall_arrayref(
            "SELECT cvterm.cvterm_id,
                EXISTS (
                    SELECT 1 FROM cvterm_relationship r
                    JOIN cvterm child ON child.cvterm_id = r.subject_id
                    WHERE r.object_id = cvterm.cvterm_id AND child.cv_id = cvterm.cv_id
                ) AS has_children
            FROM cvterm
            WHERE cvterm.cv_id = ? AND cvterm.is_obsolete = 0 AND cvterm.is_relationshiptype = 0
              AND " . _no_parent_in_cv_sql('cvterm') . "
            ORDER BY cvterm.cvterm_id",
            undef, $cv_id
        );
        my @with_children = grep { $_->[1] } @$roots;
        if (@$roots == 1) {
            $root_id = $roots->[0][0];
        } elsif (@with_children == 1) {
            $root_id = $with_children[0][0];
        }
    }

    return undef if !$root_id;
    return SGN::Model::Cvterm::get_trait_from_cvterm_id($self->schema(), $root_id, 'extended');
}

=head2 marker_metadata_trait_ontology_root

parameters: none

returns: the trait ontology term whose child variables can be used to annotate
genetic marker data, as 'name|DB:accession' (e.g. 'CGIAR cassava trait
ontology|CO_334:0000000'). Returns undef if no term is marked.

Replaces the marker_metadata_trait_ontology_root config key. The term is marked
with a cvtermprop whose type is the 'marker_metadata_trait_ontology_root' term of
the trait_property cv; the OverhaulCvManagement dbpatch marks the root of the
default trait ontology. Obsolete terms are skipped. If several terms are marked,
the one with the lowest rank (then cvtermprop_id) is returned.

=cut

sub marker_metadata_trait_ontology_root {
    my $self = shift;

    my ($cvterm_id) = $self->schema()->storage->dbh->selectrow_array(<<'EOSQL');
SELECT marked.cvterm_id
FROM cvtermprop prop
JOIN cvterm type ON type.cvterm_id = prop.type_id
JOIN cv type_cv ON type_cv.cv_id = type.cv_id
JOIN cvterm marked ON marked.cvterm_id = prop.cvterm_id
WHERE type_cv.name = 'trait_property' AND type.name = 'marker_metadata_trait_ontology_root'
  AND marked.is_obsolete = 0
ORDER BY prop.rank, prop.cvtermprop_id
LIMIT 1
EOSQL

    return undef if !$cvterm_id;
    return SGN::Model::Cvterm::get_trait_from_cvterm_id($self->schema(), $cvterm_id, 'extended');
}

=head2 set_marker_metadata_trait_ontology_root

parameters: cvterm_id of a term of a trait ontology

Makes the term the marker metadata trait ontology root (see
marker_metadata_trait_ontology_root). There is only ever one cvtermprop row of
this type: the existing row is moved to the new term (any extra rows are
deleted first), or a row is created if there is none. The cvtermprop table is
locked for the transaction.

The term must be a valid term of a trait ontology: not obsolete, not a
relationship type, and in a cv assigned the trait_ontology cvtype (see
trait_ontology_cv_ids). search_trait_ontology_terms offers only such terms.

Returns 1. Dies if the cvterm_id is not valid, is not a valid term of a trait
ontology, or if the marker_metadata_trait_ontology_root property term does not
exist (it is created by the OverhaulCvManagement dbpatch).

=cut

sub set_marker_metadata_trait_ontology_root {
    my $self = shift;
    my $cvterm_id = shift;
    my $schema = $self->schema();

    if (!defined $cvterm_id || $cvterm_id !~ /^\d+$/) {
        die "A valid cvterm_id is required.\n";
    }

    my $type = $schema->resultset('Cv::Cvterm')->search(
        { 'me.name' => 'marker_metadata_trait_ontology_root', 'cv.name' => 'trait_property' },
        { join => 'cv' }
    )->single();
    if (!$type) {
        die "The marker_metadata_trait_ontology_root property does not exist. Run the OverhaulCvManagement dbpatch.\n";
    }
    my $type_id = $type->cvterm_id;

    $schema->txn_do(sub {
        my $dbh = $schema->storage->dbh;
        $dbh->do('LOCK TABLE cvtermprop IN SHARE ROW EXCLUSIVE MODE');

        my $term = $schema->resultset('Cv::Cvterm')->find({ cvterm_id => $cvterm_id });
        my %is_trait_cv = map { $_ => 1 } @{ $self->trait_ontology_cv_ids() };
        if (!$term || $term->is_obsolete || $term->is_relationshiptype || !$is_trait_cv{ $term->cv_id }) {
            die "cvterm_id $cvterm_id is not a valid term of a trait ontology.\n";
        }

        my ($first, @extra) = $schema->resultset('Cv::Cvtermprop')->search(
            { type_id => $type_id },
            { order_by => [ 'rank', 'cvtermprop_id' ] }
        )->all();

        if ($first) {
            # Delete the extra rows first, so the move can't clash with them on (cvterm_id, type_id, rank)
            $_->delete() for @extra;
            $first->update({ cvterm_id => $cvterm_id, value => '1', rank => 0 });
        } else {
            $schema->resultset('Cv::Cvtermprop')->create({ cvterm_id => $cvterm_id, type_id => $type_id, value => '1', rank => 0 });
        }
    });

    return 1;
}

=head2 search_trait_ontology_terms

parameters: search text, optional limit (default 30)

returns: an arrayref of the terms that can be made the marker metadata trait
ontology root (see set_marker_metadata_trait_ontology_root) whose name contains
the text (case ignored), or whose 'DB:accession' starts with it, as
{ cvterm_id, name, accession ('DB:accession'), cv_name }, sorted by name.
Returns an empty list for empty text, or if there are no trait ontologies.

=cut

sub search_trait_ontology_terms {
    my $self = shift;
    my $text = shift;
    my $limit = shift || 30;

    $text = '' if !defined $text;
    $text =~ s/^\s+|\s+$//g;
    return [] if $text eq '';
    $limit = 30 if $limit !~ /^\d+$/;

    my $cv_ids = $self->trait_ontology_cv_ids();
    return [] if !@$cv_ids;
    my $placeholders = join(',', ('?') x @$cv_ids);

    # Escape LIKE wildcards in the search text
    (my $pattern = $text) =~ s/([\\%_])/\\$1/g;

    my $terms = $self->schema()->storage->dbh->selectall_arrayref(
        "SELECT cvterm.cvterm_id, cvterm.name, db.name || ':' || dbxref.accession AS accession, cv.name AS cv_name
        FROM cvterm
        JOIN cv USING(cv_id)
        JOIN dbxref USING(dbxref_id)
        JOIN db USING(db_id)
        WHERE cvterm.cv_id IN ($placeholders)
          AND cvterm.is_obsolete = 0 AND cvterm.is_relationshiptype = 0
          AND (cvterm.name ILIKE ? OR db.name || ':' || dbxref.accession ILIKE ?)
        ORDER BY cvterm.name, cvterm.cvterm_id
        LIMIT ?",
        { Slice => {} }, @$cv_ids, "%$pattern%", "$pattern%", $limit
    );

    return $terms;
}

# The composable cvtypes whose cvs hold time terms: the time ontology and the cvs split out of it.
my @TIME_CVTYPES = qw(time_ontology toy_ontology tod_ontology tiy_ontology gen_ontology evt_ontology);

=head2 find_or_create_time_term

parameters: the name of a time term, e.g. 'day 30', 'week 4' or 'GDD 250'

returns: the cvterm_id of the time term with that exact name, creating it if
there is none.

Looks for the term in every cv assigned one of the time cvtypes
(time_ontology, toy_ontology, tod_ontology, tiy_ontology, gen_ontology,
evt_ontology), preferring the cv the term belongs in (see below), then the
lowest cvterm_id. Looking in all of them matters: before the time ontology was
split, terms like 'day 30' were created in the time ontology without a parent,
so the split left them there rather than moving them with the 'time of year'
subtree.

A new term goes in the cv it belongs in:
'day N' and 'week N' terms go in the toy_ontology cv, as children (is_a) of its
'time of year' term, like the day and week terms of the time ontology;
anything else (e.g. 'GDD N') goes in the time_ontology cv, without a parent.

Dies if the cvtype for the term's cv is not assigned to a cv (i.e. the time
ontology has not been split by the OverhaulCvManagement dbpatch).

=cut

sub find_or_create_time_term {
    my $self = shift;
    my $name = shift;
    my $schema = $self->schema();

    die "A time term name is required.\n" if !defined $name || $name eq '';

    my $is_time_of_year = $name =~ /^(day|week) /;
    my $home_cvtype = $is_time_of_year ? 'toy_ontology' : 'time_ontology';
    my ($home_cv_id) = sort { $a <=> $b } keys %{ $self->get_composable_cvs_of_type($home_cvtype) };
    if (!defined $home_cv_id) {
        die "No cv is assigned the $home_cvtype composable cvtype, so the time term '$name' can't be stored. Has the OverhaulCvManagement dbpatch been run?\n";
    }

    my $placeholders = join(',', ('?') x @TIME_CVTYPES);
    my ($cvterm_id) = $schema->storage->dbh->selectrow_array(
        "SELECT cvterm.cvterm_id
        FROM cvterm
        WHERE cvterm.name = ?
          AND cvterm.cv_id IN (
            SELECT cvprop.cv_id
            FROM cvprop
            JOIN cvterm type ON type.cvterm_id = cvprop.type_id
            JOIN cv type_cv ON type_cv.cv_id = type.cv_id AND type_cv.name = 'composable_cvtypes'
            WHERE type.name IN ($placeholders)
          )
        ORDER BY (cvterm.cv_id = ?) DESC, cvterm.cvterm_id
        LIMIT 1",
        undef, $name, @TIME_CVTYPES, $home_cv_id
    );
    return $cvterm_id if $cvterm_id;

    my $home_cv = $schema->resultset('Cv::Cv')->find({ cv_id => $home_cv_id });
    my $new_term = $schema->resultset('Cv::Cvterm')->create_with({
        name => $name,
        cv   => $home_cv,
    });

    if ($is_time_of_year) {
        my $parent = $schema->resultset('Cv::Cvterm')->find({ name => 'time of year', cv_id => $home_cv_id, is_obsolete => 0 });
        my $is_a = SGN::Model::Cvterm->get_cvterm_row($schema, 'is_a', 'relationship');
        if ($parent && $is_a) {
            $schema->resultset('Cv::CvtermRelationship')->find_or_create({
                subject_id => $new_term->cvterm_id(),
                object_id  => $parent->cvterm_id(),
                type_id    => $is_a->cvterm_id(),
            });
        }
    }

    return $new_term->cvterm_id();
}

=head2 get_composable_cvs_of_type

parameters: composable_cvtype (the name of a cvterm in the 'composable_cvtypes'
cv, e.g. 'trait_ontology')

returns: hashref of cv_id => { cv_name => $cv_name, db_name => $db_name } for
every cv assigned that type through cvprop (same shape as onto_root_namespaces).
db_name is the db used by most of the cv's non-obsolete terms, or undef if the
cv has no such terms.

Dies if the composable_cvtype does not exist in the 'composable_cvtypes' cv.

=cut

sub get_composable_cvs_of_type {
    my $self = shift;
    my $composable_cvtype = shift;

    my $type_term = $self->_get_composable_cvtype_term($composable_cvtype);

    my $top_db_sql = _top_db_of_cv_sql('cv.cv_id');
    my $q = "SELECT cv.cv_id, cv.name, top_db.name
        FROM cv
        JOIN cvprop ON(cvprop.cv_id = cv.cv_id AND cvprop.type_id = ?)
        LEFT JOIN LATERAL ($top_db_sql) top_db ON true";

    my $h = $self->schema()->storage->dbh->prepare($q);
    $h->execute($type_term->cvterm_id);

    my %cvs;
    while (my ($cv_id, $cv_name, $db_name) = $h->fetchrow_array()) {
        $cvs{$cv_id} = { cv_name => $cv_name, db_name => $db_name };
    }

    return \%cvs;
}

=head2 assign_composable_cvtype

parameters: cv_id, composable_cvtype (the name of a cvterm in the
'composable_cvtypes' cv)

Assigns the cv to the composable cvtype by adding a cvprop row
(cv_id, type_id = the cvtype's cvterm_id).

A cv may only have one composable cvtype, so any other composable cvtype
cvprop rows on the cv are deleted.

Only 'trait_ontology' may be assigned to more than one cv. For every other
cvtype, any existing cvprop rows of that type (on any cv) are deleted first, so
that the given cv is the only one of that type. The delete and insert run in a
single transaction that is rolled back on error.

Two trait ontologies may not share a db (the db used by most of a cv's
non-obsolete terms): assigning trait_ontology to a cv dies if another trait
ontology has the same db. A cv with no terms has no db, so it never conflicts.

Protected cvtypes (see protected_composable_cvtypes) can't move: this dies if
the cv has a protected cvtype (unless it is being assigned that same cvtype), or
if composable_cvtype is a protected cvtype the cv doesn't already have.

When a cv becomes a trait ontology and no trait ontology is the default, it
becomes the default (see set_default_trait_ontology). When a cv that was the
default trait ontology is given another cvtype, the default moves to the
trait ontology with the lowest cv_id, if there is one left.

The cvprop table is locked for the transaction, so concurrent calls can't
break these rules.

Dies if the cv_id does not exist, the composable_cvtype does not exist in the
'composable_cvtypes' cv, another trait ontology has the cv's db, or the change
would move a protected cvtype.

=cut

sub assign_composable_cvtype {
    my $self = shift;
    my $cv_id = shift;
    my $composable_cvtype = shift;
    my $schema = $self->schema();

    if (!defined $cv_id || $cv_id !~ /^\d+$/) {
        die "A valid cv_id is required.\n";
    }
    my $cv = $schema->resultset('Cv::Cv')->find({ cv_id => $cv_id });
    if (!$cv) {
        die "No cv found with cv_id $cv_id.\n";
    }
    my $type_id = $self->_get_composable_cvtype_term($composable_cvtype)->cvterm_id;

    my $composable_type_ids = $schema->resultset('Cv::Cvterm')->search(
        { 'cv.name' => 'composable_cvtypes' },
        { join => 'cv' }
    )->get_column('cvterm_id')->as_query;

    $schema->txn_do(sub {
        $self->_lock_cvprop();
        my $cvprop_rs = $schema->resultset('Cv::Cvprop');

        $self->_check_protected_cvtype_change($cv, $composable_cvtype);

        # Only one trait ontology per db
        if ($composable_cvtype eq 'trait_ontology') {
            my $db_name = $self->_cv_db_name($cv_id);
            if (defined $db_name) {
                my $trait_ontologies = $self->trait_ontologies();
                my ($other_cv_id) = sort { $a <=> $b } grep {
                    $_ != $cv_id
                    && defined $trait_ontologies->{$_}->{db_name}
                    && $trait_ontologies->{$_}->{db_name} eq $db_name
                } keys %$trait_ontologies;
                if (defined $other_cv_id) {
                    die "Cannot make ".$cv->name()." a trait ontology: ".$trait_ontologies->{$other_cv_id}->{cv_name}
                        ." is already the trait ontology for the $db_name db.\n";
                }
            }
        }

        # A cv may only have one composable cvtype: drop any other type it currently has.
        $cvprop_rs->search({
            cv_id   => $cv_id,
            type_id => { -in => $composable_type_ids, '!=' => $type_id },
        })->delete();

        if ($composable_cvtype ne 'trait_ontology') {
            $cvprop_rs->search({ type_id => $type_id })->delete();
        }

        $cvprop_rs->find_or_create(
            { cv_id => $cv_id, type_id => $type_id, rank => 0 },
            { key => 'cvprop_c1' }
        );

        # Keep exactly one default trait ontology: a new trait ontology becomes the default if
        # there is none, and a default moved off trait_ontology hands it to another trait ontology.
        $self->_ensure_default_trait_ontology($composable_cvtype eq 'trait_ontology' ? $cv_id : undef);
    });

    return 1;
}

=head2 unassign_composable_cvtype

parameters: cv_id

Removes the cv's composable cvtype by deleting every cvprop row on the cv whose
type is a cvterm in the 'composable_cvtypes' cv. Does nothing if the cv has no
composable cvtype.

If the cv was the default trait ontology, the default moves to the trait
ontology with the lowest cv_id, if there is one left. The delete and the move
run in a single transaction that is rolled back on error, with the cvprop table
locked (see assign_composable_cvtype).

returns: the number of cvprop rows deleted

Dies if the cv_id does not exist, or if the cv has a protected cvtype (see
protected_composable_cvtypes).

=cut

sub unassign_composable_cvtype {
    my $self = shift;
    my $cv_id = shift;
    my $schema = $self->schema();

    if (!defined $cv_id || $cv_id !~ /^\d+$/) {
        die "A valid cv_id is required.\n";
    }
    my $cv = $schema->resultset('Cv::Cv')->find({ cv_id => $cv_id });
    if (!$cv) {
        die "No cv found with cv_id $cv_id.\n";
    }

    my $composable_type_ids = $schema->resultset('Cv::Cvterm')->search(
        { 'cv.name' => 'composable_cvtypes' },
        { join => 'cv' }
    )->get_column('cvterm_id')->as_query;

    my $deleted;
    $schema->txn_do(sub {
        $self->_lock_cvprop();
        $self->_check_protected_cvtype_change($cv, undef);
        $deleted = $schema->resultset('Cv::Cvprop')->search({
            cv_id   => $cv_id,
            type_id => { -in => $composable_type_ids },
        })->delete();

        # If this was the default trait ontology, hand the default to another trait ontology
        $self->_ensure_default_trait_ontology();
    });

    return $deleted + 0;
}

sub store_composed_term {
    my $self = shift;
    my $new_trait_names = shift;
    my $type = shift || 'trait';
    #print STDERR Dumper $new_trait_names;

    my $schema = $self->schema();
    my $dbh = $schema->storage->dbh;

    my $relationship_cv = $schema->resultset("Cv::Cv")->find({ name => 'relationship'});
    my $rel_cv_id;
    if ($relationship_cv) {
        $rel_cv_id = $relationship_cv->cv_id ;
    } else {
        print STDERR "relationship ontology is not found in the database\n";
    }

    my $contains_relationship = $schema->resultset("Cv::Cvterm")->find({ name => 'contains' , cv_id => $rel_cv_id });
    my $variable_relationship = $schema->resultset("Cv::Cvterm")->find({ name => 'VARIABLE_OF'  , cv_id => $rel_cv_id });

    my @new_terms;
    foreach my $name (sort keys %$new_trait_names){
        my $ids = $new_trait_names->{$name};
        my @component_ids = split ',', $ids;

        if (scalar(@component_ids)<2){
            die "Should not save postcomposed term with less than 2 components\n";
        }

        my $existing_trait_id = SGN::Model::Cvterm->get_trait_from_exact_components($schema, \@component_ids);
        if ($existing_trait_id) {
            print STDERR "Skipping: This trait already exists $name with the following component_ids".Dumper(\@component_ids)."\n";
            next;
        }

        my $db;
        my $cv;
        my $root_term_name;
        my $accession;
        my $dbname;

        my $h;

        if ($type eq 'trait') {
            $db = $schema->resultset("General::Db")->find_or_create({ name => 'COMP' });
            $dbname = 'COMP';
            $cv= $schema->resultset('Cv::Cv')->find_or_create( { name => 'composed_trait' });
            $root_term_name = 'Composed traits';

            my $accession_query = "SELECT nextval('composed_trait_ids')";
            $h = $dbh->prepare($accession_query);
            $h->execute();
            $accession = $h->fetchrow_array();
        } elsif ($type eq 'experiment_treatment') {
            $db = $schema->resultset("General::Db")->find_or_create({ name => 'COMP_EXP_TREATMENT' });
            $dbname = 'COMP_EXP_TREATMENT';
            $cv= $schema->resultset('Cv::Cv')->find_or_create( { name => 'composed_experiment_treatment' });
            $root_term_name = 'Composed experimental treatment ontology';

            my $get_db_accessions_sql = "SELECT accession FROM dbxref JOIN db USING (db_id) WHERE db.name='COMP_EXP_TREATMENT';";

            $h = $schema->storage->dbh->prepare($get_db_accessions_sql);
            $h->execute();

            my @accessions;

            while (my $accession = $h->fetchrow_array()) {
                push @accessions, int($accession =~ s/^0+//r);
            }

            if (scalar(@accessions) > 0) {
                $accession = max(@accessions) + 1;
            } else {
                $accession = 1;
            }
        }

        my $new_term_dbxref =  $schema->resultset("General::Dbxref")->create( {
            db_id     => $db->get_column('db_id'),
            accession => sprintf("%07d",$accession)
        });

        #parent term for post-composed traits should already be in the database.
        #Using here create_with if for some reason the root term for the COMP ontology needs to be created
        my $parent_term= $schema->resultset("Cv::Cvterm")->create_with(
            { cv     =>$cv,
            name   => $root_term_name,
            db     => $db
        });

        print STDERR "Parent cvterm_id = " . $parent_term->cvterm_id();

        my $new_term = $schema->resultset('Cv::Cvterm')->find({ name=>$name });
        if ($new_term){
            print STDERR "Cvterm with name $name already exists... so components must be new\n";
        } else {
            $new_term= $schema->resultset("Cv::Cvterm")->create_with({
                cv     =>$cv,
                name   => $name,
                dbxref => $new_term_dbxref
            });
        }
        #print STDERR "New term cvterm_id = " . $new_term->cvterm_id();

        my $variable_rel = $schema->resultset('Cv::CvtermRelationship')->find_or_create({
            subject_id => $new_term->cvterm_id(),
            object_id  => $parent_term->cvterm_id(),
            type_id    => $variable_relationship->cvterm_id()
        });

        foreach my $component_id (@component_ids) {
            my $contains_rel = $schema->resultset('Cv::CvtermRelationship')->find_or_create({
                subject_id => $component_id,
                object_id  => $new_term->cvterm_id(),
                type_id    => $contains_relationship->cvterm_id()
            });

            #copy cvtermprops from the component to the new post-composed term
            my $component = $schema->resultset('Cv::Cvterm')->find({ cvterm_id => $component_id });
            my $component_props_rs = $component->cvtermprops();
            while ( my $component_prop = $component_props_rs->next() ) {
                my $new_term_prop = $schema->resultset('Cv::Cvtermprop')->find_or_create({
                    cvterm_id => $new_term->cvterm_id(),
                    type_id   => $component_prop->type_id(),
                    value     => $component_prop->value(),
                    rank      => $component_prop->rank()
                });
            }
        }

        push @new_terms, [$new_term->cvterm_id, $new_term->name()."|$dbname:".sprintf("%07d",$accession)];
    }

    #Takes long on cassavabase.. instead the materialized view is refreshed automatically in a background ajax process.
    #my $refresh1 = "REFRESH MATERIALIZED VIEW traits";
    #my $h = $dbh->prepare($refresh1);
    #$h->execute();

    #my $refresh2 = "REFRESH MATERIALIZED VIEW trait_componentsXtraits";
    #$h = $dbh->prepare($refresh2);
    #$h->execute();

    return \@new_terms;
}

sub store_ontology_identifier {
    my $self = shift;
    my $ontology_name = shift;
    my $ontology_description = shift;
    my $ontology_identifier = shift;
    my $ontology_type = shift;
    my $schema = $self->schema();
    my $dbh = $schema->storage->dbh;

    my $cv_check = $schema->resultset("Cv::Cv")->find({name=>$ontology_name});
    if ($cv_check) {
        return {
            error => "The ontology name $ontology_name has already been used!"
        };
    }

    my $db_check = $schema->resultset("General::Db")->find({name=>$ontology_name});
    if ($db_check) {
        return {
            error => "The ontology identifier $ontology_identifier has already been used!"
        };
    }

    my $cv_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, $ontology_type, 'composable_cvtypes')->cvterm_id();

    my $coderef = sub {
        my $cv_rs = $schema->resultset("Cv::Cv")->create({
            name => $ontology_name,
            definition => $ontology_description
        });
        my $new_cv_id = $cv_rs->cv_id();

        my $new_ontology_cvprop = $schema->resultset("Cv::Cvprop")->create({
            cv_id   => $new_cv_id,
            type_id => $cv_type_id
        });

        my $db_rs = $schema->resultset("General::Db")->create({
            name => $ontology_identifier
        });
        my $new_db_id = $db_rs->db_id();

        my $dbxref_rs = $schema->resultset("General::Dbxref")->create({
            db_id => $new_db_id,
            accession => "0000000"
        });
        my $new_dbxref_id = $dbxref_rs->dbxref_id();

        my $cvterm_rs = $schema->resultset("Cv::Cvterm")->create({
            name => $ontology_name,
            definition => $ontology_description,
            dbxref_id => $new_dbxref_id,
            cv_id => $new_cv_id
        });

        return {
            success => 1,
            new_term => [$cvterm_rs->cvterm_id(), $cvterm_rs->name()]
        };
    };

    try {
        $schema->txn_do($coderef);
    } catch {
        return {
            error => $_
        };
    };
}

sub store_observation_variable_trait_method_scale {
    my $self = shift;
    my $selected_observation_variable_db_id = shift;
    my $new_observation_variable_name = shift;
    my $new_observation_variable_definition = shift;
    my $selected_trait_db_id = shift;
    my $selected_trait_cvterm_id = shift;
    my $new_trait_name = shift;
    my $new_trait_definition = shift;
    my $selected_method_db_id = shift;
    my $selected_method_cvterm_id = shift;
    my $new_method_name = shift;
    my $new_method_definition = shift;
    my $selected_scale_db_id = shift;
    my $selected_scale_cvterm_id = shift;
    my $new_scale_name = shift;
    my $new_scale_definition = shift;
    my $new_scale_format = shift;
    my $new_scale_minimum = shift;
    my $new_scale_maximum = shift;
    my $new_scale_default = shift;
    my $new_scale_categories = shift;

    my $schema = $self->schema();
    my $dbh = $schema->storage->dbh;
    my $numeric_regex = '^-?[0-9]+([,.][0-9]+)?$';

    my $new_observation_variable_cvterm_check = $schema->resultset("Cv::Cvterm")->search({
        name => $new_observation_variable_name,
    });
    if ($new_observation_variable_cvterm_check->count() > 0) {
        return { error => "The observation variable $new_observation_variable_name already exists in the database!" };
    }

    if (!$selected_trait_cvterm_id) {
        my $new_trait_cvterm_check = $schema->resultset("Cv::Cvterm")->search({
            name => $new_trait_name,
        });
        if ($new_trait_cvterm_check->count() > 0) {
            return { error => "The trait $new_trait_name already exists in the database!" };
        }
    }

    if (!$selected_method_cvterm_id) {
        my $new_method_cvterm_check = $schema->resultset("Cv::Cvterm")->search({
            name => $new_method_name,
        });
        if ($new_method_cvterm_check->count() > 0) {
            return { error => "The method $new_method_name already exists in the database!" };
        }
    }

    if (!$selected_scale_cvterm_id) {
        my $new_scale_cvterm_check = $schema->resultset("Cv::Cvterm")->search({
            name => $new_scale_name,
        });
        if ($new_scale_cvterm_check->count() > 0) {
            return { error => "The scale $new_scale_name already exists in the database!" };
        }
    }

    my $coderef = sub {
        my $observation_variable_db_q = "SELECT db.name, dbxref.accession, cv.name, cv.cv_id FROM dbxref JOIN db USING(db_id) JOIN cvterm USING(dbxref_id) JOIN cv USING(cv_id) WHERE db_id=$selected_observation_variable_db_id AND dbxref.accession ~ '$numeric_regex' ORDER BY dbxref.accession::int DESC LIMIT 1;";
        my $observation_variable_db_sth = $dbh->prepare($observation_variable_db_q);
        $observation_variable_db_sth->execute();
        my ($observation_variable_db_name, $observation_variable_last_accession, $observation_variable_cv_name, $observation_variable_cv_id) = $observation_variable_db_sth->fetchrow_array();
        my $observation_variable_new_accession = sprintf("%07d", $observation_variable_last_accession + 1);

        my $parent_observation_variable_cvterm_q = "SELECT cvterm.cvterm_id, cvterm.name FROM dbxref JOIN cvterm USING(dbxref_id) JOIN cv USING(cv_id) WHERE db_id=$selected_observation_variable_db_id AND dbxref.accession ~ '$numeric_regex' ORDER BY dbxref.accession::int ASC LIMIT 1;";
        my $parent_observation_variable_cvterm_sth = $dbh->prepare($parent_observation_variable_cvterm_q);
        $parent_observation_variable_cvterm_sth->execute();
        my ($parent_observation_variable_cvterm_id, $parent_observation_variable_cvterm_name) = $parent_observation_variable_cvterm_sth->fetchrow_array();

        my $new_term_observation_variable_dbxref = $schema->resultset("General::Dbxref")->find_or_create({
            db_id => $selected_observation_variable_db_id,
            accession => $observation_variable_new_accession
        });

        my $new_observation_variable_cvterm = $schema->resultset("Cv::Cvterm")->create({
            cv_id => $observation_variable_cv_id,
            name => $new_observation_variable_name,
            definition => $new_observation_variable_definition,
            dbxref_id => $new_term_observation_variable_dbxref->dbxref_id()
        });
        my $relationship_cv = $schema->resultset("Cv::Cv")->find({ name => 'relationship'});
        my $rel_cv_id;
        if ($relationship_cv) {
            $rel_cv_id = $relationship_cv->cv_id ;
        } else {
            print STDERR "relationship ontology is not found in the database\n";
        }
        my $contains_relationship = $schema->resultset("Cv::Cvterm")->find({ name => 'contains' , cv_id => $rel_cv_id });
        my $variable_relationship = $schema->resultset("Cv::Cvterm")->find({ name => 'VARIABLE_OF'  , cv_id => $rel_cv_id });
        my $is_a_relationship = $schema->resultset("Cv::Cvterm")->find({ name => 'is_a' , cv_id => $rel_cv_id });

        my $variable_rel = $schema->resultset('Cv::CvtermRelationship')->create({
            subject_id => $new_observation_variable_cvterm->cvterm_id(),
            object_id  => $parent_observation_variable_cvterm_id,
            type_id    => $variable_relationship->cvterm_id()
        });

        if (!$selected_trait_cvterm_id) {

            my $trait_db_q = "SELECT db.name, dbxref.accession, cv.name, cv.cv_id FROM dbxref JOIN db USING(db_id) JOIN cvterm USING(dbxref_id) JOIN cv USING(cv_id) WHERE db_id=$selected_trait_db_id AND dbxref.accession ~ '$numeric_regex' ORDER BY dbxref.accession::int DESC LIMIT 1;";
            my $trait_db_sth = $dbh->prepare($trait_db_q);
            $trait_db_sth->execute();
            my ($trait_db_name, $trait_last_accession, $trait_cv_name, $trait_cv_id) = $trait_db_sth->fetchrow_array();
            my $trait_new_accession = sprintf("%07d", $trait_last_accession + 1);

            my $parent_trait_cvterm_q = "SELECT cvterm.cvterm_id, cvterm.name FROM dbxref JOIN cvterm USING(dbxref_id) JOIN cv USING(cv_id) WHERE db_id=$selected_trait_db_id AND dbxref.accession ~ '$numeric_regex' ORDER BY dbxref.accession::int ASC LIMIT 1;";
            my $parent_trait_cvterm_sth = $dbh->prepare($parent_trait_cvterm_q);
            $parent_trait_cvterm_sth->execute();
            my ($parent_trait_cvterm_id, $parent_trait_cvterm_name) = $parent_trait_cvterm_sth->fetchrow_array();

            my $new_term_trait_dbxref = $schema->resultset("General::Dbxref")->create({
                db_id => $selected_trait_db_id,
                accession => $trait_new_accession
            });

            my $new_trait_cvterm = $schema->resultset("Cv::Cvterm")->create({
                cv_id => $trait_cv_id,
                name => $new_trait_name,
                definition => $new_trait_definition,
                dbxref_id => $new_term_trait_dbxref->dbxref_id()
            });
            $selected_trait_cvterm_id = $new_trait_cvterm->cvterm_id();

            my $trait_rel = $schema->resultset('Cv::CvtermRelationship')->create({
                subject_id => $new_trait_cvterm->cvterm_id(),
                object_id  => $parent_trait_cvterm_id,
                type_id    => $is_a_relationship->cvterm_id()
            });
        }

        my $observation_variable_to_trait_contains_rel = $schema->resultset('Cv::CvtermRelationship')->create({
            subject_id => $selected_trait_cvterm_id,
            object_id  => $new_observation_variable_cvterm->cvterm_id(),
            type_id    => $contains_relationship->cvterm_id()
        });

        if (!$selected_method_cvterm_id) {
            my $method_db_q = "SELECT db.name, dbxref.accession, cv.name, cv.cv_id FROM dbxref JOIN db USING(db_id) JOIN cvterm USING(dbxref_id) JOIN cv USING(cv_id) WHERE db_id=$selected_method_db_id AND dbxref.accession ~ '$numeric_regex' ORDER BY dbxref.accession::int DESC LIMIT 1;";
            my $method_db_sth = $dbh->prepare($method_db_q);
            $method_db_sth->execute();
            my ($method_db_name, $method_last_accession, $method_cv_name, $method_cv_id) = $method_db_sth->fetchrow_array();
            my $method_new_accession = sprintf("%07d", $method_last_accession + 1);

            my $parent_method_cvterm_q = "SELECT cvterm.cvterm_id, cvterm.name FROM dbxref JOIN cvterm USING(dbxref_id) JOIN cv USING(cv_id) WHERE db_id=$selected_method_db_id AND dbxref.accession ~ '$numeric_regex' ORDER BY dbxref.accession::int ASC LIMIT 1;";
            my $parent_method_cvterm_sth = $dbh->prepare($parent_method_cvterm_q);
            $parent_method_cvterm_sth->execute();
            my ($parent_method_cvterm_id, $parent_method_cvterm_name) = $parent_method_cvterm_sth->fetchrow_array();

            my $new_term_method_dbxref = $schema->resultset("General::Dbxref")->create({
                db_id => $selected_method_db_id,
                accession => $method_new_accession
            });

            my $new_method_cvterm = $schema->resultset("Cv::Cvterm")->create({
                cv_id => $method_cv_id,
                name => $new_method_name,
                definition => $new_method_definition,
                dbxref_id => $new_term_method_dbxref->dbxref_id()
            });
            $selected_method_cvterm_id = $new_method_cvterm->cvterm_id();

            my $method_rel = $schema->resultset('Cv::CvtermRelationship')->create({
                subject_id => $new_method_cvterm->cvterm_id(),
                object_id  => $parent_method_cvterm_id,
                type_id    => $is_a_relationship->cvterm_id()
            });
        }

        my $observation_variable_to_method_contains_rel = $schema->resultset('Cv::CvtermRelationship')->create({
            subject_id => $selected_method_cvterm_id,
            object_id  => $new_observation_variable_cvterm->cvterm_id(),
            type_id    => $contains_relationship->cvterm_id()
        });

        if (!$selected_scale_cvterm_id) {
            my $scale_db_q = "SELECT db.name, dbxref.accession, cv.name, cv.cv_id FROM dbxref JOIN db USING(db_id) JOIN cvterm USING(dbxref_id) JOIN cv USING(cv_id) WHERE db_id=$selected_scale_db_id AND dbxref.accession ~ '$numeric_regex' ORDER BY dbxref.accession::int DESC LIMIT 1;";
            my $scale_db_sth = $dbh->prepare($scale_db_q);
            $scale_db_sth->execute();
            my ($scale_db_name, $scale_last_accession, $scale_cv_name, $scale_cv_id) = $scale_db_sth->fetchrow_array();
            my $scale_new_accession = sprintf("%07d", $scale_last_accession + 1);

            my $parent_scale_cvterm_q = "SELECT cvterm.cvterm_id, cvterm.name FROM dbxref JOIN cvterm USING(dbxref_id) JOIN cv USING(cv_id) WHERE db_id=$selected_scale_db_id AND dbxref.accession ~ '$numeric_regex' ORDER BY dbxref.accession::int ASC LIMIT 1;";
            my $parent_scale_cvterm_sth = $dbh->prepare($parent_scale_cvterm_q);
            $parent_scale_cvterm_sth->execute();
            my ($parent_scale_cvterm_id, $parent_scale_cvterm_name) = $parent_scale_cvterm_sth->fetchrow_array();

            my $new_term_scale_dbxref = $schema->resultset("General::Dbxref")->create({
                db_id => $selected_scale_db_id,
                accession => $scale_new_accession
            });

            my $scale_categories_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'trait_categories', 'trait_property')->cvterm_id();
            my $scale_default_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'trait_default_value', 'trait_property')->cvterm_id();
            my $scale_format_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'trait_format', 'trait_property')->cvterm_id();
            my $scale_maximum_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'trait_maximum', 'trait_property')->cvterm_id();
            my $scale_minimum_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'trait_minimum', 'trait_property')->cvterm_id();

            my @cvtermprops;
            if (defined $new_scale_format && length $new_scale_format) {
                push @cvtermprops, {type_id => $scale_format_cvterm_id, value => $new_scale_format};
            }
            if (defined $new_scale_minimum && length $new_scale_minimum) {
                push @cvtermprops, {type_id => $scale_minimum_cvterm_id, value => $new_scale_minimum};
            }
            if (defined $new_scale_maximum && length $new_scale_maximum) {
                push @cvtermprops, {type_id => $scale_maximum_cvterm_id, value => $new_scale_maximum};
            }
            if (defined $new_scale_default && length $new_scale_default) {
                push @cvtermprops, {type_id => $scale_default_cvterm_id, value => $new_scale_default};
            }
            if (defined $new_scale_categories && length $new_scale_categories) {
                push @cvtermprops, {type_id => $scale_categories_cvterm_id, value => $new_scale_categories};
            }

            my $new_scale_cvterm = $schema->resultset("Cv::Cvterm")->create({
                cv_id => $scale_cv_id,
                name => $new_scale_name,
                definition => $new_scale_definition,
                dbxref_id => $new_term_scale_dbxref->dbxref_id(),
                cvtermprops => \@cvtermprops
            });
            $selected_scale_cvterm_id = $new_scale_cvterm->cvterm_id();

            my $scale_rel = $schema->resultset('Cv::CvtermRelationship')->create({
                subject_id => $new_scale_cvterm->cvterm_id(),
                object_id  => $parent_scale_cvterm_id,
                type_id    => $is_a_relationship->cvterm_id()
            });
        }

        my $observation_variable_to_scale_contains_rel = $schema->resultset('Cv::CvtermRelationship')->create({
            subject_id => $selected_scale_cvterm_id,
            object_id  => $new_observation_variable_cvterm->cvterm_id(),
            type_id    => $contains_relationship->cvterm_id()
        });

        return {
            success => 1,
            new_term => [$new_observation_variable_cvterm->cvterm_id(), $new_observation_variable_cvterm->name()]
        };
    };

    try {
        $schema->txn_do($coderef);
    } catch {
        return {
            error => $_
        };
    };
}


#
# Recursively get the children (and all granchildren, etc) of the specified cvterm
# ARGS:
#   - cvterm_id = id of the root cvterm
# RETURNS: an arrayref of hashes of the children of the cvterm, with the following keys:
#   - cvterm_id = id of the child cvterm
#   - name = name of the child cvterm
#   - definition = definition of the child cvterm
#   - children = children of the child cvterm
#   - accession = dbxref accession of the child cvterm
#
sub get_children {
    my $self = shift;
    my $cvterm_id = shift;
    my $schema = $self->schema();

    my @children;
    my $cvterm = $schema->resultset('Cv::Cvterm')->find({ cvterm_id => $cvterm_id });
    if ( defined $cvterm ) {
        my $cvterm_rs = $cvterm->children();
        while (my $r = $cvterm_rs->next()) {
            my $child = $r->subject();
            if ( !$child->is_obsolete() ) {
                my $gc = $self->get_children($child->cvterm_id);
                my $dbxref_rs = $schema->resultset('General::Dbxref')->find({ dbxref_id => $child->dbxref_id() });
                my %c = (
                    cvterm_id => $child->cvterm_id(),
                    name => $child->name(),
                    definition => $child->definition(),
                    children => scalar(@$gc) > 0 ? $gc : undef,
                    accession => $dbxref_rs->accession()
                );
                push(@children, \%c);
            }
        }
    }

    my @sorted =  sort { $a->{accession} <=> $b->{accession} } @children;
    return \@sorted;
}

=head2 get_populated_ontologies

Retrieves a hash in the form db.name => { cv_id => cv.name };
A single db can have cvterms in more than one cv, so each db may have several cv children.
This represents the ontologies in this database with actual cvterms, excluding
a few specific ontologies found in all breedbase instances that should not be
shown in the UI. 

=cut

sub get_populated_ontologies {
    my $self = shift;
    my $schema = $self->schema();
    my $dbh = $schema->storage->dbh;

    my $q = "SELECT DISTINCT db.name, cvterm.cv_id, cv.name FROM db 
    JOIN dbxref USING (db_id) 
    JOIN cvterm USING (dbxref_id)
    JOIN cv     USING (cv_id)
    WHERE db.name NOT IN ('local','null','species_taxonomy','SGN_ref');"; #this is hardcoded intentionally.

    my $h = $dbh->prepare($q);
    $h->execute();

    my $return = {};

    while (my ($db_name, $cv_id, $cv_name) = $h->fetchrow_array()) {
        $return->{$db_name}->{$cv_id} = $cv_name;
    }

    if (%{$return}){
        return $return;
    } else {
        die "No ontologies populated with cvterms in this database.\n";
    }
}

1;
