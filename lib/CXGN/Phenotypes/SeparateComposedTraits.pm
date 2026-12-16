package CXGN::Phenotypes::SeparateComposedTraits;

=head1 NAME

CXGN::Phenotypes::SeparateComposedTraits - reshape a phenotype matrix so that the components of composed traits become columns

=head1 SYNOPSIS

    my @data = $phenotypes_search->get_phenotype_matrix();
    @data = CXGN::Phenotypes::SeparateComposedTraits->separate_matrix($schema, \@data);

=head1 DESCRIPTION

A composed trait such as "Brix|Plant Cane|Early Season|COMP:0000012" is built from
a base trait (a term of a cv typed trait_ontology, here "Brix") and other components
(here an attribute term "Plant Cane" and a time term "Early Season").

In the wide matrix every composed trait is its own column. separate_matrix() turns
it into a long matrix: one column per component type (named after the type of the
component's cv, e.g. "attribute", "time"), one column per base trait, and one row per
observation unit and combination of components.

Only trait columns (the columns before "notes") are reshaped. Traits that are not
composed, and composed traits without a trait_ontology component, keep their own
column, with the component columns left empty. Rows with no value for a combination
are left out, but every observation unit keeps at least one row.

=cut

use strict;
use warnings;
use SGN::Model::Cvterm;

# Header of a trait column: "name|DB:accession", optionally "synonym = name|DB:accession".
my $TRAIT_HEADER_RE = qr/\|([^|:\s]+):([^|:\s]+)\s*$/;

=head2 separate_matrix($schema, \@matrix)

Returns the reshaped matrix (a list of arrayrefs, header first). Returns the matrix
unchanged when it has no composed trait column to split.

=cut

sub separate_matrix {
    my $class = shift;
    my $schema = shift;
    my $matrix = shift;

    return @$matrix if !@$matrix;
    my @headers = @{$matrix->[0]};
    my ($start, $end) = $class->trait_column_range(\@headers);
    return @$matrix if !defined $start;

    my $components = $class->component_map($schema, [ @headers[$start .. $end] ]);
    return $class->separate($matrix, $components);
}

=head2 trait_column_range(\@headers)

Index of the first and last trait column: from the first header that looks like a
trait up to the column before "notes".

=cut

sub trait_column_range {
    my $class = shift;
    my $headers = shift;
    my $notes_index;
    for my $i (0 .. $#$headers) {
        if (defined $headers->[$i] && $headers->[$i] eq 'notes') { $notes_index = $i; last; }
    }
    my $last = defined $notes_index ? $notes_index - 1 : $#$headers;
    my $first;
    for my $i (0 .. $last) {
        if (defined $headers->[$i] && $headers->[$i] =~ $TRAIT_HEADER_RE) { $first = $i; last; }
    }
    return if !defined $first;
    if (!defined $notes_index) {
        ($last) = grep { defined $headers->[$_] && $headers->[$_] =~ $TRAIT_HEADER_RE } reverse($first .. $last);
    }
    return ($first, $last);
}

=head2 component_map($schema, \@trait_headers)

For each header of a composed trait that has a trait_ontology component returns
{ base => "Brix|SC:0001005", components => [ [ "attribute", "Plant Cane" ], [ "time", "Early Season" ] ] }.
Other headers are left out.

=cut

sub component_map {
    my $class = shift;
    my $schema = shift;
    my $trait_headers = shift;
    my $dbh = $schema->storage->dbh();

    my %header_term;
    my $term_h = $dbh->prepare("SELECT cvterm.cvterm_id FROM cvterm JOIN dbxref USING(dbxref_id) JOIN db USING(db_id) WHERE db.name = ? AND dbxref.accession = ?");
    foreach my $header (@$trait_headers) {
        next if !defined $header || $header !~ $TRAIT_HEADER_RE;
        $term_h->execute($1, $2);
        my ($cvterm_id) = $term_h->fetchrow_array();
        $header_term{$header} = $cvterm_id if $cvterm_id;
    }
    return {} if !%header_term;

    my $contains_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'contains', 'relationship')->cvterm_id();
    my @term_ids = values %header_term;
    my $placeholders = join ',', ('?') x @term_ids;
    my $q = "SELECT r.object_id, c.name, cv.name, db.name, dbxref.accession,
                (SELECT t.name FROM cvprop p JOIN cvterm t ON t.cvterm_id = p.type_id
                  WHERE p.cv_id = cv.cv_id AND t.name LIKE '%\\_ontology' ORDER BY t.name LIMIT 1)
             FROM cvterm_relationship r
             JOIN cvterm c ON c.cvterm_id = r.subject_id
             JOIN cv ON cv.cv_id = c.cv_id
             JOIN dbxref ON dbxref.dbxref_id = c.dbxref_id
             JOIN db ON db.db_id = dbxref.db_id
             WHERE r.type_id = ? AND r.object_id IN ($placeholders)
             ORDER BY r.object_id, r.cvterm_relationship_id";
    my $h = $dbh->prepare($q);
    $h->execute($contains_cvterm_id, @term_ids);

    my %term_components;
    while (my ($object_id, $name, $cv_name, $db_name, $accession, $cv_type) = $h->fetchrow_array()) {
        my $category = $cv_type // $cv_name;
        $category =~ s/_ontology$//;
        push @{$term_components{$object_id}}, { category => $category, name => $name, extended => "$name|$db_name:$accession" };
    }

    my %map;
    foreach my $header (keys %header_term) {
        my $components = $term_components{$header_term{$header}} or next;
        my @base = grep { $_->{category} eq 'trait' } @$components;
        next if scalar(@base) != 1;
        my @others = grep { $_->{category} ne 'trait' } @$components;
        next if !@others;
        $map{$header} = {
            base => $base[0]->{extended},
            components => [ map { [ $_->{category}, $_->{name} ] } @others ],
        };
    }
    return \%map;
}

=head2 separate(\@matrix, \%component_map)

Reshapes the matrix with a component map as returned by component_map(). Does not
touch the database.

=cut

sub separate {
    my $class = shift;
    my $matrix = shift;
    my $map = shift;

    return @$matrix if !@$matrix || !$map || !%$map;
    my @headers = @{$matrix->[0]};
    my ($start, $end) = $class->trait_column_range(\@headers);
    return @$matrix if !defined $start;
    return @$matrix if !grep { defined $headers[$_] && $map->{$headers[$_]} } ($start .. $end);

    # Component columns, in order of first appearance. A trait with two components of
    # the same type puts the second in "<type>_2".
    my @category_columns;
    my %seen_category;
    my %column_values;    # trait column index => { category column => value }
    foreach my $i ($start .. $end) {
        my $entry = $map->{$headers[$i] // ''} or next;
        my %count;
        foreach my $component (@{$entry->{components}}) {
            my ($category, $value) = @$component;
            my $n = ++$count{$category};
            my $column = $n == 1 ? $category : $category."_$n";
            push @category_columns, $column if !$seen_category{$column}++;
            $column_values{$i}->{$column} = $value;
        }
    }

    my @value_columns;
    my %seen_value;
    my @combinations;
    my %combination_values;
    my %cell;             # combination key => { value column => trait column index }
    foreach my $i ($start .. $end) {
        my $entry = $map->{$headers[$i] // ''};
        my $base = $entry ? $entry->{base} : $headers[$i];
        my @values = map { $column_values{$i}->{$_} // '' } @category_columns;
        my $key = join "\x1f", @values;
        if ($cell{$key} && exists $cell{$key}->{$base}) {
            # Two columns for the same trait and combination: keep this one apart.
            $base = $headers[$i];
            @values = ('') x @category_columns;
            $key = join "\x1f", @values;
        }
        push @value_columns, $base if !$seen_value{$base}++;
        if (!exists $cell{$key}) {
            push @combinations, $key;
            $combination_values{$key} = \@values;
        }
        $cell{$key}->{$base} = $i;
    }

    my @new_header = (@headers[0 .. $start - 1], @category_columns, @value_columns, @headers[$end + 1 .. $#headers]);
    my @rows = @{$matrix}[1 .. $#$matrix];

    my %row_has_data;
    my %block;            # combination key => [ row index, ... ]
    foreach my $key (@combinations) {
        foreach my $r (0 .. $#rows) {
            my $has_data = grep { my $v = $rows[$r]->[$_]; defined $v && $v ne '' } values %{$cell{$key}};
            if ($has_data) {
                push @{$block{$key}}, $r;
                $row_has_data{$r} = 1;
            }
        }
    }

    my @out = (\@new_header);
    my $first_block = 1;
    foreach my $key (@combinations) {
        my @block_rows = @{$block{$key} // []};
        if ($first_block) {
            # Observation units with no value at all keep one row, with empty components.
            my %in_block = map { $_ => 1 } @block_rows;
            @block_rows = sort { $a <=> $b } (@block_rows, grep { !$row_has_data{$_} && !$in_block{$_} } (0 .. $#rows));
            $first_block = 0;
        }
        foreach my $r (@block_rows) {
            my $row = $rows[$r];
            my @components = $row_has_data{$r} ? @{$combination_values{$key}} : ('') x @category_columns;
            my @values = map { my $i = $cell{$key}->{$_}; defined $i ? $row->[$i] : undef } @value_columns;
            push @out, [ @{$row}[0 .. $start - 1], @components, @values, @{$row}[$end + 1 .. $#headers] ];
        }
    }
    return @out;
}

1;
