
=head1 AUTHOR

Isaak Y Tecle <iyt2@cornell.edu>

=head1 Name

SGN::Controller::solGS::Anova - a controller for ANOVA. For now, this implements a one-way
single trial ANOVA with a possibility for simultaneously running anova for multiple traits.

=cut

package SGN::Controller::solGS::Anova;

use Moose;
use namespace::autoclean;

use Carp qw/ carp confess croak /;

use CXGN::Trial;
use Data::Dumper;
use File::Basename;
use File::Copy;
use File::Slurp qw /write_file read_file/;
use File::Spec;
use File::Path qw /make_path/;
use HTML::Entities qw /encode_entities/;
use JSON;
use List::Util qw/first/;
use POSIX qw/isfinite/;
use Scalar::Util qw /weaken reftype looks_like_number/;
use Storable qw/nstore retrieve/;
use URI::FromHash 'uri';

BEGIN { extends 'Catalyst::Controller::REST' }

__PACKAGE__->config(
    default   => 'application/json',
    stash_key => 'rest',
    map       => { 'application/json' => 'JSON' },
);

sub anova_check_design : Path('/anova/check/design/') Args(0) {
    my ( $self, $c ) = @_;

    my $args = $c->req->param('arguments');
    $c->controller('solGS::Utils')->stash_json_args( $c, $args );

    my $design = $self->get_trial_design($c);
    my $supported;
    $supported = $self->check_design_support($design) if $design;

    if ( !$design ) {
        $c->stash->{rest}{'Error'} = 'This trial has no design. ANOVA can not be applied.';
    }
    elsif ( $design && !$supported ) {
        $c->stash->{rest}{'Error'} = $design
          . ' design is not supported yet. Please report this to the database team. ';
    }
    else {
        $c->stash->{rest}{'Design'} = $design;
    }

}

sub anova_traits_list : Path('/anova/traits/list/') Args(0) {
    my ( $self, $c ) = @_;

    my $args = $c->req->param('arguments');
    $c->controller('solGS::Utils')->stash_json_args( $c, $args );

    my $traits = $self->anova_traits($c);
    $c->stash->{rest}{anova_traits} = $traits;

}

sub anova_phenotype_data : Path('/anova/phenotype/data/') Args(0) {
    my ( $self, $c ) = @_;

    my $args = $c->req->param('arguments');
    $c->controller('solGS::Utils')->stash_json_args( $c, $args );
    delete $c->stash->{anova_data_error};

    my $traits_abbrs = $self->get_traits_abbrs($c);
    my $pheno_file = $self->trial_phenotype_file($c);
    $pheno_file = $self->create_anova_phenodata_file($c) unless -s $pheno_file;

    if ( @{ $c->error } ) {
        $c->stash->{rest}{Error} = 'There was error querying for the phenotype data.';
    }
    elsif ( !-s $pheno_file ) {
        $c->stash->{rest}{Error} = 'There is no phenotype data for this trial.';
    }
    elsif ( $c->stash->{anova_data_error} ) {
        $c->stash->{rest}{Error} = $c->stash->{anova_data_error};
    }
    elsif ( $self->is_valid_anova_trait_data($c) ) {
        $c->stash->{rest}{success} = 'Success.';
    }
    else {
        $c->stash->{rest}{Error} = $c->stash->{anova_data_error};
    }

    $c->stash->{rest}{trial_id} = $c->stash->{trial_id};
    $c->stash->{rest}{traits_abbrs} = $traits_abbrs;
}


sub anova_analyis : Path('/anova/analysis/') Args(0) {
    my ( $self, $c ) = @_;

    my $args = $c->req->param('arguments');
    $c->controller('solGS::Utils')->stash_json_args( $c, $args );

    my $anova_result = $self->check_anova_output($c);

    delete $c->stash->{anova_data_error};
    $self->get_traits_abbrs($c);
    if ( $c->stash->{anova_data_error} ) {
        $c->stash->{rest}{Error} = $c->stash->{anova_data_error};
        return;
    }

    if ( !$anova_result ) {
        $self->run_anova($c);
    }

    $self->prepare_response($c);

}

sub anova_traits {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};

    my $traits =
      $c->controller('solGS::Search')->model($c)->trial_traits($trial_id);
    my $clean_traits = $c->controller('solGS::Utils')->remove_ontology($traits);

    return $clean_traits;

}

sub create_anova_phenodata_file {
    my ( $self, $c ) = @_;

    my $cached = $c->controller('solGS::CachedResult')
      ->check_cached_phenotype_data( $c, $c->stash->{trial_id} );

    if ( !$cached ) {
        $self->anova_query_jobs_file($c);
        my $queries = $c->stash->{anova_query_jobs_file};

        $c->stash->{dependent_jobs} = $queries;
        $c->controller('solGS::AsyncJob')->run_async($c);
    }

    return $self->trial_phenotype_file($c);

}

sub trial_phenotype_file {
    my ( $self, $c, $trial_id ) = @_;

    $trial_id = $c->stash->{trial_id} if !$trial_id;

    $c->controller('solGS::Files')
      ->phenotype_file_name( $c, $trial_id );
    return $c->stash->{phenotype_file_name};

}

sub get_trial_design {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};

    my $trial = CXGN::Trial->new(
        {
            bcs_schema => $self->schema($c),
            trial_id   => $trial_id
        }
    );

    return $trial->get_design_type();


}

sub check_design_support {
    my ( $self, $design ) = @_;

    my $supported_designs = $self->supported_designs();

    my ($match) = grep( /$design/, @$supported_designs );

    return $match;

}

sub supported_designs {
    my $self = shift;

    my $supported_designs = [qw(Alpha, Augmented, RCBD, CRD)];

    return $supported_designs;

}

sub get_traits_abbrs {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $trait_id = $c->stash->{trait_id};

    $c->stash->{pop_id} = $trial_id;
    $c->controller('solGS::Trait')->get_all_traits( $c, $trial_id );
    $c->controller('solGS::Files')->all_traits_file( $c, $trial_id );

    $c->controller('solGS::Trait')->get_trait_details( $c, $trait_id );
    my $trait_abbr = $self->plot_trait_columns($c, $trial_id)->{$trait_id};
    if (!defined $trait_abbr) {
        $c->stash->{anova_data_error} = 'The selected trait is not present in the phenotype data.';
    }
    $c->stash->{trait_abbr} = $trait_abbr;

    my $id_abbr      = { 'trait_id' => $trait_id, 'trait_abbr' => $trait_abbr };
    my $json         = JSON->new();
    my $traits_abbrs = $json->encode($id_abbr);

    return $traits_abbrs;
}

# The column names of the traits in the phenotype file of a trial, by cvterm ID.
# The file has the traits of the plots only, each once and sorted by raw name,
# named by format_phenotype_dataset_headers. The abbreviations of the trial page also
# count the traits of plants: a plant trait that sorts first takes the plain
# abbreviation there, and the plot trait a suffixed one that is not in the file.
sub plot_trait_columns {
    my ( $self, $c, $trial_id ) = @_;

    my $trial = CXGN::Trial->new({ bcs_schema => $self->schema($c), trial_id => $trial_id });
    my %seen;
    my @traits = grep { !$seen{$_->[0]}++ }
        sort { $a->[1] cmp $b->[1] } @{ $trial->get_traits_assayed('plot') };
    my $metadata = $c->controller('solGS::Search')->model($c)->trial_metadata();
    my @columns = split /\t/, $c->controller('solGS::solGS')
        ->format_phenotype_dataset_headers(join("\t", @$metadata, map { $_->[1] } @traits), $metadata);

    return { map { $traits[$_][0] => $columns[ @$metadata + $_ ] } 0 .. $#traits };
}

sub is_valid_anova_trait_data {
    my ( $self, $c ) = @_;

    my $error = $self->_anova_trait_data_error($c);
    $c->stash->{anova_data_error} = $error if $error;

    return $error ? 0 : 1;
}

sub _anova_trait_data_error {
    my ( $self, $c ) = @_;

    my $pheno_file = $self->trial_phenotype_file($c);
    open(my $input, '<:encoding(UTF-8)', $pheno_file)
        or return 'Could not read phenotype data. '
            . 'You may have to delete trial data, '
            . 'check and re-uploadit and try anova analysis again.';

    # The phenotype file is plain tab-separated text without quoting, the same
    # way the R job reads it, so a double quote in a free-text column is data.
    my $header_line = <$input>;
    my $column = _trait_column_index($header_line, $c->stash->{trait_abbr});
    if (!defined $column) {
        close $input;
        return 'The selected trait is not present in the phenotype data. '
            . 'Check the trait name and if it has trait data.';
    }

    my $summary = _summarize_trait_values($input, $column);
    close $input;

    if (defined $summary->{nonnumeric_row}) {
        return 'The trait data is not all numeric. '
            . 'The first nonnumeric or non-finite value is on '
            . "row $summary->{nonnumeric_row}.";
    }

    if (!$summary->{numeric_count}) {
        return 'The trait data has no numeric observations.';
    }

    if (!$summary->{varies}) {
        # One value in every plot: the model has nothing to compare.
        return $self->_no_variation_message($c);
    }

    return;
}

# The position of the trait's column in the header line, or undef.
sub _trait_column_index {
    my ($header_line, $trait_abbr) = @_;

    return if !defined $header_line || !defined $trait_abbr;
    my $headers = _split_tsv_line($header_line);

    return first { $headers->[$_] eq $trait_abbr } 0 .. $#$headers;
}

# Values the R job reads as missing.
my %MISSING_TRAIT_VALUES = map { $_ => 1 } ('', 'NA', '-', '.', '..', 'NaN');

sub _summarize_trait_values {
    my ($input, $column) = @_;

    my %summary = (numeric_count => 0, varies => 0);
    my $first_value;
    my $row_number = 1;
    while (my $line = <$input>) {
        $row_number++;
        my $value = _trait_value($line, $column);
        next if $MISSING_TRAIT_VALUES{$value};

        my $number = _finite_number($value);
        if (!defined $number) {
            $summary{nonnumeric_row} = $row_number;
            last;
        }
        $summary{numeric_count}++;
        if (!defined $first_value) {
            $first_value = $number;
        }
        elsif ($number != $first_value) {
            $summary{varies} = 1;
        }
    }

    return \%summary;
}

sub _trait_value {
    my ($line, $column) = @_;

    my $value = _split_tsv_line($line)->[$column];
    return '' if !defined $value;
    $value =~ s/^\s+|\s+$//g;

    return $value;
}

sub _finite_number {
    my ($value) = @_;

    return if !looks_like_number($value);
    my $number = 0 + $value;

    return isfinite($number) ? $number : undef;
}

sub _no_variation_message {
    my ( $self, $c ) = @_;

    my $trait_name = $c->stash->{trait_name};
    if (defined $trait_name) {
        $trait_name = $c->controller('solGS::Utils')->clean_traits($trait_name);
    }
    else {
        $trait_name = $c->stash->{trait_abbr};
    }
    $trait_name =~ s/\s+/ /g;

    # the page shows the message as HTML
    return 'There is no variation in ' . encode_entities($trait_name)
        . '. Therefore, ANOVA cannot be performed.';
}

sub _split_tsv_line {
    my ($line) = @_;
    $line =~ s/\r?\n\z//;
    return [ split /\t/, $line, -1 ];
}

sub check_anova_output {
    my ( $self, $c ) = @_;

    $self->anova_table_file($c);
    my $html_file = $c->stash->{anova_table_html_file};

    my $exists = -s $html_file ? 1 : 0;

    return $exists;

}

sub prepare_response {
    my ( $self, $c ) = @_;

    $self->anova_table_file($c);
    my $anova_txt_file  = $c->stash->{anova_table_txt_file};
    my $anova_html_file = $c->stash->{anova_table_html_file};

    if ( -s $anova_html_file ) {
        $self->anova_model_file($c);
        my $model_file = $c->stash->{anova_model_file};

        $self->adj_means_file($c);
        my $means_file = $c->stash->{adj_means_file};

        $self->anova_diagnostics_file($c);
        my $diagnostics_file = $c->stash->{anova_diagnostics_file};

        my $trial_id = $c->stash->{trial_id};
        my $trial_anova_dir = File::Spec->catdir('anova', 'trials', $trial_id);
        $anova_txt_file = $c->controller('solGS::Files')
          ->copy_to_tempfiles_subdir( $c, $anova_txt_file, $trial_anova_dir );
        $model_file = $c->controller('solGS::Files')
          ->copy_to_tempfiles_subdir( $c, $model_file, $trial_anova_dir );
        $means_file = $c->controller('solGS::Files')
          ->copy_to_tempfiles_subdir( $c, $means_file, $trial_anova_dir );
        $diagnostics_file = $c->controller('solGS::Files')
          ->copy_to_tempfiles_subdir( $c, $diagnostics_file, $trial_anova_dir );

        $c->stash->{rest}{anova_table_html_file} =
          read_file( $anova_html_file, { binmode => ':utf8' } );
        $c->stash->{rest}{anova_table_txt_file}       = $anova_txt_file;
        $c->stash->{rest}{anova_model_file}       = $model_file;
        $c->stash->{rest}{adj_means_file}         = $means_file;
        $c->stash->{rest}{anova_diagnostics_file} = $diagnostics_file;

        # Written by R/solGS/anova.r when phenoAnalysis has compareMeans.
        $self->means_comparison_files($c);
        my $comparison_file = $c->stash->{means_comparison_table_file};
        if ( -s $comparison_file ) {
            $c->stash->{rest}{means_comparison_file} = $c->controller('solGS::Files')
              ->copy_to_tempfiles_subdir( $c, $comparison_file, $trial_anova_dir );
            my $summary_file = $c->stash->{means_comparison_summary_file};
            $c->stash->{rest}{means_comparison_summary} =
              read_file( $summary_file, { binmode => ':utf8' } ) if -s $summary_file;
        }
    }
    else {
        $self->anova_error_file($c);
        my $error_file = $c->stash->{anova_error_file};

        my $error = read_file( $error_file, { binmode => ':utf8' } );
        $c->stash->{rest}{Error} = $error;
    }

}

sub run_anova {
    my ( $self, $c ) = @_;

    $self->anova_query_jobs_file($c);
    $c->stash->{prerequisite_jobs} = $c->stash->{anova_query_jobs_file};

    $self->anova_r_jobs_file($c);
    $c->stash->{dependent_jobs} = $c->stash->{anova_r_jobs_file};

    $c->controller('solGS::AsyncJob')->run_async($c);

}

sub run_anova_single_core {
    my ( $self, $c ) = @_;

    $self->anova_query_jobs($c);
    my $queries = $c->stash->{anova_query_jobs};

    $self->anova_r_jobs($c);
    my $r_jobs = $c->stash->{anova_r_jobs};

    foreach my $job (@$queries) {
        $c->controller('solGS::AsyncJob')->submit_job_cluster( $c, $job );
    }

    foreach my $job (@$r_jobs) {
        $c->controller('solGS::AsyncJob')->submit_job_cluster( $c, $job );
    }

}

sub run_anova_multi_cores {
    my ( $self, $c ) = @_;

    $self->anova_query_jobs_file($c);
    $c->stash->{prerequisite_jobs} = $c->stash->{anova_query_jobs_file};

    $self->anova_r_jobs_file($c);
    $c->stash->{dependent_jobs} = $c->stash->{anova_r_jobs_file};

    $c->controller('solGS::AsyncJob')->run_async($c);

}

sub anova_r_jobs {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $trait_id = $c->stash->{trait_id};

    $self->anova_input_files($c);
    my $input_file = $c->stash->{anova_input_files};

    $self->anova_output_files($c);
    my $output_file = $c->stash->{anova_output_files};

    $c->stash->{analysis_tempfiles_dir} = $self->anova_trial_temp_dir($c, $trial_id);;

    $c->stash->{input_files}  = $input_file;
    $c->stash->{output_files} = $output_file;
    $c->stash->{r_temp_file}  = "anova-${trial_id}-${trait_id}";
    $c->stash->{r_script}     = 'R/solGS/anova.r';

    $c->controller('solGS::AsyncJob')->get_cluster_r_job_args($c);
    my $jobs = $c->stash->{cluster_r_job_args};

    if ( reftype $jobs ne 'ARRAY' ) {
        $jobs = [$jobs];
    }

    $c->stash->{anova_r_jobs} = $jobs;

}

sub anova_r_jobs_file {
    my ( $self, $c ) = @_;

    $self->anova_r_jobs($c);
    my $jobs = $c->stash->{anova_r_jobs};

    my $trial_id = $c->stash->{trial_id};
    my $temp_dir  = $self->anova_trial_temp_dir($c, $trial_id);
    my $jobs_file = $c->controller('solGS::Files')
      ->create_tempfile( $temp_dir, 'anova-r-jobs-file' );

    nstore $jobs, $jobs_file
      or croak "anova r jobs : $! serializing anova r jobs to $jobs_file";

    $c->stash->{anova_r_jobs_file} = $jobs_file;

}

sub anova_query_jobs {
    my ( $self, $c ) = @_;

    $self->create_anova_phenotype_data_query_jobs($c);
    my $jobs = $c->stash->{anova_pheno_query_jobs};

    if ( reftype $jobs ne 'ARRAY' ) {
        $jobs = [$jobs];
    }

    $c->stash->{anova_query_jobs} = $jobs;
}

sub anova_query_jobs_file {
    my ( $self, $c ) = @_;

    $self->anova_query_jobs($c);
    my $jobs = $c->stash->{anova_query_jobs};

    if ( $jobs->[0] ) {
        my $trial_id = $c->stash->{trial_id};
        my $temp_dir  = $self->anova_trial_temp_dir($c, $trial_id);
        my $jobs_file = $c->controller('solGS::Files')
          ->create_tempfile( $temp_dir, 'anova-query-jobs-file' );

        nstore $jobs, $jobs_file
          or croak
          "anova query jobs : $! serializing anova query jobs to $jobs_file";

        $c->stash->{anova_query_jobs_file} = $jobs_file;
    }

}

sub create_anova_phenotype_data_query_jobs {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{pop_id} || $c->stash->{trial_id};
    $c->controller('solGS::AsyncJob')
      ->get_trials_phenotype_query_jobs_args( $c, [$trial_id] );
    my $jobs = $c->stash->{trials_phenotype_query_jobs_args};

    if ( reftype $jobs ne 'ARRAY' ) {
        $jobs = [$jobs];
    }

    $c->stash->{anova_pheno_query_jobs} = $jobs;

}

sub copy_pheno_file_to_anova_dir {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $pheno_file  = $self->trial_phenotype_file($c);
    my $anova_cache = $self->anova_trial_cache_dir($c, $trial_id);

    $c->stash->{phenotype_file} =
      $c->controller('solGS::Files')->copy_file( $pheno_file, $anova_cache );

}

sub anova_input_files {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $trait_id = $c->stash->{trait_id};

    my $pheno_file = $self->trial_phenotype_file($c);

    $self->anova_traits_file($c);
    my $traits_file = $c->stash->{anova_traits_file};

    $c->controller("solGS::Files")->phenotype_metadata_file($c);
    my $metadata_file = $c->stash->{phenotype_metadata_file};

    my $file_list = join( "\t", $pheno_file, $traits_file, $metadata_file );

    my $tmp_dir = $self->anova_trial_temp_dir($c, $trial_id);;
    my $name    = "anova_input_files_${trial_id}_${trait_id}";
    my $tempfile =
      $c->controller('solGS::Files')->create_tempfile( $tmp_dir, $name );
    write_file( $tempfile, { binmode => ':utf8' }, $file_list );

    $c->stash->{anova_input_files} = $tempfile;

}

sub anova_traits_file {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $traits   = $c->stash->{trait_abbr};

    my $tmp_dir = $self->anova_trial_temp_dir($c, $trial_id);;
    my $name    = "anova_traits_file_${trial_id}";
    my $traits_file =
      $c->controller('solGS::Files')->create_tempfile( $tmp_dir, $name );
    write_file( $traits_file, { binmode => ':utf8' }, $traits );

    $c->stash->{anova_traits_file} = $traits_file;

}

sub anova_output_files {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $trait_id = $c->stash->{trait_id};

    $self->anova_table_file($c);
    $self->anova_model_file($c);
    $self->adj_means_file($c);
    $self->anova_diagnostics_file($c);
    $self->anova_error_file($c);
    $self->means_comparison_files($c);

    my @files = $c->stash->{anova_table_file};

    my $file_list = join( "\t",
        $c->stash->{anova_model_file},
        $c->stash->{anova_table_html_file},
        $c->stash->{anova_table_txt_file},
        $c->stash->{adj_means_file},
        $c->stash->{anova_diagnostics_file},
        $c->stash->{anova_error_file},
        $c->stash->{means_comparison_table_file},
        $c->stash->{means_comparison_summary_file},
    );

    my $tmp_dir = $self->anova_trial_temp_dir($c, $trial_id);
    my $name    = "anova_output_files_${trial_id}_${trait_id}";
    my $tempfile =
      $c->controller('solGS::Files')->create_tempfile( $tmp_dir, $name );
    write_file( $tempfile, { binmode => ':utf8' }, $file_list );

    $c->stash->{anova_output_files} = $tempfile;

}

sub anova_table_file {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $trait_id = $c->stash->{trait_id};

    my $cache_dir = $self->anova_trial_cache_dir($c, $trial_id);

    my $cache_data = {
        key       => "anova_table_html_${trial_id}_${trait_id}",
        file      => "anova_table_html_${trial_id}_${trait_id}",
        ext       => 'html',
        stash_key => "anova_table_html_file",
        cache_dir => $cache_dir
    };

    $c->controller('solGS::Files')->cache_file( $c, $cache_data );

    $cache_data = {
        key       => "anova_table_txt_${trial_id}_${trait_id}",
        file      => "anova_table_txt_${trial_id}_${trait_id}",
        ext       => 'txt',
        stash_key => "anova_table_txt_file",
        cache_dir => $cache_dir
    };

    $c->controller('solGS::Files')->cache_file( $c, $cache_data );

}

sub anova_diagnostics_file {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $trait_id = $c->stash->{trait_id};

    my $cache_dir = $self->anova_trial_cache_dir($c, $trial_id);

    my $cache_data = {
        key       => "anova_diagnosics_${trial_id}_${trait_id}",
        file      => "anova_diagnostics_${trial_id}_${trait_id}",
        ext       => '.png',
        stash_key => "anova_diagnostics_file",
        cache_dir => $cache_dir
    };

    $c->controller('solGS::Files')->cache_file( $c, $cache_data );

}

sub anova_model_file {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $trait_id = $c->stash->{trait_id};

    my $cache_dir = $self->anova_trial_cache_dir($c, $trial_id);

    my $cache_data = {
        key       => "anova_model_${trial_id}_${trait_id}",
        file      => "anova_model_${trial_id}_${trait_id}",
        stash_key => "anova_model_file",
        cache_dir => $cache_dir
    };

    $c->controller('solGS::Files')->cache_file( $c, $cache_data );

}

sub anova_error_file {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $trait_id = $c->stash->{trait_id};

    my $file_id = "${trial_id}_${trait_id}";
    
    my $cache_dir = $self->anova_trial_cache_dir($c, $trial_id);

    my $cache_data = {
        key       => "anova_error_file_${file_id}",
        file      => "anova_error_file_${file_id}",
        stash_key => "anova_error_file",
        cache_dir => $cache_dir,
    };

    $c->controller('solGS::Files')->cache_file( $c, $cache_data );

}

sub adj_means_file {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $trait_id = $c->stash->{trait_id};

    my $cache_dir = $self->anova_trial_cache_dir($c, $trial_id);

    my $cache_data = {
        key       => "adj_means_${trial_id}_${trait_id}",
        file      => "adj_means_${trial_id}_${trait_id}",
        stash_key => "adj_means_file",
        cache_dir => $cache_dir
    };

    $c->controller('solGS::Files')->cache_file( $c, $cache_data );

}

# The means of the accessions with their standard errors and letter groups,
# and a line with the LSD of the comparison.
sub means_comparison_files {
    my ( $self, $c ) = @_;

    my $trial_id = $c->stash->{trial_id};
    my $trait_id = $c->stash->{trait_id};

    my $cache_dir = $self->anova_trial_cache_dir($c, $trial_id);

    foreach my $part (qw(table summary)) {
        $c->controller('solGS::Files')->cache_file( $c, {
            key       => "means_comparison_${part}_${trial_id}_${trait_id}",
            file      => "means_comparison_${part}_${trial_id}_${trait_id}",
            stash_key => "means_comparison_${part}_file",
            cache_dir => $cache_dir
        });
    }

}

sub anova_trial_cache_dir {
    my ( $self, $c, $trial_id ) = @_;

    $trial_id = $c->stash->{trial_id} if !$trial_id;

    my $cache_dir = File::Spec->catdir( $c->stash->{anova_dir}, $trial_id, 'cache' );
    make_path($cache_dir, { mode => oct('0755') }) unless -d $cache_dir;

    return $cache_dir;

}


sub anova_trial_temp_dir {
    my ( $self, $c, $trial_id ) = @_;

    $trial_id = $c->stash->{trial_id} if !$trial_id;

    my $temp_dir = File::Spec->catdir( $c->stash->{anova_dir}, $trial_id, 'tempfiles' );
    make_path($temp_dir, { mode => oct('0755') }) unless -d $temp_dir;

    return $temp_dir;

}   

sub schema {
    my ( $self, $c ) = @_;

    return $c->dbic_schema("Bio::Chado::Schema");

}

sub begin : Private {
    my ( $self, $c ) = @_;

    $c->controller('solGS::Files')->get_solgs_dirs($c);

}

__PACKAGE__->meta->make_immutable;

1;
