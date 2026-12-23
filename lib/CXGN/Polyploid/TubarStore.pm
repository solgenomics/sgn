package CXGN::Polyploid::TubarStore;

=head1 NAME

CXGN::Polyploid::TubarStore - saves the plot values of a TubAR run
(Tools for polyploids) as phenotypes, in the traits chosen by the user

=head1 DESCRIPTION

Used by the results page (/ajax/polyploid/tubar_store) and, when the user
asks for it before the run, by bin/polyploid_store_traits.pl at the end of
the job. The values are those of <run>.phenotypes.csv (one row per plot:
observationunit_name + one column per TubAR measurement); they go through
CXGN::Phenotypes::StorePhenotypes, so the plots, the traits and the values
are checked as in a phenotype upload.

=head1 AUTHOR

Tools for polyploids

=cut

use strict;
use warnings;
use Text::CSV;
use Try::Tiny;
use POSIX qw | strftime |;
use CXGN::Phenotypes::StorePhenotypes;
use CXGN::BreederSearch;

# TubAR measurements: column, description, unit (sizes are pixels of the photo)
our @COLUMNS = (
    [ 'bbox.height', 'Tuber length (longest side of the minimal box)', 'pixels' ],
    [ 'bbox.width', 'Tuber width (shortest side of the minimal box)', 'pixels' ],
    [ 'lw_ratio', 'Length / width ratio', 'ratio' ],
    [ 'max.length', 'Longest distance across the outline', 'pixels' ],
    [ 'perim', 'Perimeter', 'pixels' ],
    [ 'convex.perim', 'Perimeter of the convex hull', 'pixels' ],
    [ 'area', 'Area', 'pixels²' ],
    [ 'chull.area', 'Area of the convex hull', 'pixels²' ],
    [ 'roundness', 'Roundness (4π hull area / hull perimeter²)', '0-1' ],
    [ 'compactness', 'Compactness (4π area / perimeter²)', '0-1' ],
    [ 'redness', 'Skin redness (a*)', 'CIELAB a*' ],
    [ 'lightness', 'Skin lightness (L*)', 'CIELAB L*' ],
    [ 'skinning', 'Skinning (share of the skin damaged)', 'fraction' ],
);
our %COLUMN = map { $_->[0] => $_ } @COLUMNS;

=head2 clean_mapping(\%mapping)

Keeps the measurements with a full trait name (name|DB:accession). Returns
(\%mapping, $error); error when no trait is chosen or one trait is chosen
for two measurements.

=cut

sub clean_mapping {
    my $map = shift || {};
    my %m = map { $_ => $map->{$_} } grep { defined $map->{$_} && $map->{$_} =~ /\S\|\S+:\S+/ } keys %$map;
    return (undef, 'Choose the trait of at least one TubAR measurement.') if !%m;
    my %dup;
    push @{ $dup{ $m{$_} } }, $_ for sort keys %m;
    my @d = grep { @{ $dup{$_} } > 1 } sort keys %dup;
    return (undef, 'One trait per measurement: ' . join('; ', map { "$_ is chosen for " . join(' and ', @{ $dup{$_} }) } @d) . '.') if @d;
    return (\%m, undef);
}

=head2 overwrite_permission($dbh, $user_id)

Replacing values already stored is for curators only: { allowed, curator }.
Without it the stored values are kept and the new ones skipped.

=cut

sub overwrite_permission {
    my ($dbh, $user_id) = @_;
    my ($cur) = $dbh->selectrow_array(
        "SELECT 1 FROM sgn_people.sp_person_roles pr JOIN sgn_people.sp_roles r ON r.sp_role_id = pr.sp_role_id
          WHERE pr.sp_person_id = ? AND r.name = 'curator' LIMIT 1", undef, $user_id);
    return { allowed => $cur ? 1 : 0, curator => $cur ? 1 : 0 };
}

sub read_csv {
    my $f = shift;
    my $csv = Text::CSV->new({ binary => 1 });
    open(my $F, '<:encoding(UTF-8)', $f) or die "cannot read $f\n";
    my $head = $csv->getline($F) or die "empty file $f\n";
    my @rows;
    while (my $r = $csv->getline($F)) { my %h; @h{@$head} = @$r; push @rows, \%h; }
    close($F);
    return \@rows;
}

sub text {
    my $h = shift // '';
    $h =~ s{<br\s*/?>}{\n}gi;
    $h =~ s/<[^>]+>//g;
    $h =~ s/&gt;/>/g; $h =~ s/&lt;/</g; $h =~ s/&amp;/&/g;
    $h =~ s/\n{3,}/\n\n/g;
    $h =~ s/^\s+|\s+$//g;
    return $h;
}

=head2 store(%args)

Args: bcs_schema, metadata_schema, phenome_schema, user_id, file (the
phenotypes.csv of the run), mapping, overwrite, run_id, basepath,
temp_file_nd_experiment_id, dbhost, dbname, dbuser, dbpass,
composable_validation_check_name, allow_repeat_measures.

Returns { success, n_values, n_plots, warnings, mapping, date } or { error }.

=cut

sub store {
    my %a = @_;
    my ($map, $merr) = clean_mapping($a{mapping});
    return { error => $merr } if $merr;
    my $rows = try { read_csv($a{file}) } catch { undef };
    return { error => 'The plot values of the run could not be read.' } if !$rows || !@$rows;
    my (%values, %plots, $n);
    foreach my $r (@$rows) {
        my $plot = $r->{observationunit_name} // next;
        foreach my $col (keys %$map) {
            my $v = $r->{$col};
            next if !defined $v || $v !~ /^-?[0-9.]+(e[-+]?\d+)?$/i;
            $values{$plot}->{ $map->{$col} } = [ $v + 0, '' ];
            $plots{$plot} = 1;
            $n++;
        }
    }
    return { error => 'The chosen measurements have no value.' } if !$n;
    # values already stored are kept unless a curator replaces them
    if ($a{overwrite}) {
        return { error => 'Only a curator can replace values already stored. Save without replacing: the stored values are kept.' }
            if !overwrite_permission($a{bcs_schema}->storage->dbh, $a{user_id})->{allowed};
    }
    my $date = strftime('%Y-%m-%d_%H:%M:%S', localtime);
    my $sp = CXGN::Phenotypes::StorePhenotypes->new(
        basepath => $a{basepath}, dbhost => $a{dbhost}, dbname => $a{dbname}, dbuser => $a{dbuser}, dbpass => $a{dbpass},
        temp_file_nd_experiment_id => $a{temp_file_nd_experiment_id},
        bcs_schema => $a{bcs_schema}, metadata_schema => $a{metadata_schema}, phenome_schema => $a{phenome_schema},
        user_id => $a{user_id}, stock_list => [ sort keys %plots ], trait_list => [ sort values %$map ], values_hash => \%values,
        has_timestamps => 0, overwrite_values => $a{overwrite} ? 1 : 0,
        metadata_hash => { archived_file => 'none', archived_file_type => "TubAR, Tools for polyploids run " . ($a{run_id} // ''),
                           operator => $a{user_id}, date => $date },
        composable_validation_check_name => $a{composable_validation_check_name},
        allow_repeat_measures => $a{allow_repeat_measures},
    );
    my ($warn, $err) = $sp->verify();
    return { error => text($err) } if $err;
    # plot and trait pairs that already hold another value
    my $n_existing = () = ($warn // '') =~ /already has a <strong>different value/g;
    my ($serr) = $sp->store();
    return { error => text($serr) } if $serr;
    # the values show in the search and the datasets
    try {
        CXGN::BreederSearch->new({ dbh => $a{bcs_schema}->storage->dbh, dbname => $a{dbname} })
            ->refresh_matviews($a{dbhost}, $a{dbname}, $a{dbuser}, $a{dbpass}, 'fullview', 'concurrent', $a{basepath});
    };
    return { success => 1, n_values => $n, n_plots => scalar(keys %plots), warnings => $warn ? text($warn) : undef,
             n_existing => $n_existing, existing => $n_existing ? ($a{overwrite} ? 'replaced' : 'kept') : undef,
             mapping => $map, date => $date, overwrite => $a{overwrite} ? 1 : 0 };
}

1;
