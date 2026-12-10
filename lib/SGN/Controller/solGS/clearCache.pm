package SGN::Controller::solGS::clearCache;

use Moose;
use namespace::autoclean;

use File::Path qw /remove_tree/;
use File::Spec;
use Try::Tiny;
use CXGN::Dataset;
use JSON;
use List::Util qw /uniq/;
#use Data::Dumper;


__PACKAGE__->config(
    default   => 'application/json',
    stash_key => 'rest',
    map       => { 'application/json' => 'JSON' },
);


BEGIN { extends 'Catalyst::Controller::REST' }

our @ANALYSIS_TYPES = (
    "solgs", "solqtl","anova", "correlation", 
    "cluster", "kinship", "pca", "qualityControl", 
    "heritability", "selectionIndex", "histogram", 
);

sub solgs_cache_clear : Path('/solgs/cache/clear') Args(0) {
    my ($self, $c) = @_;

    if (!$c->user()) {
        $c->stash->{rest} = { error => 'You must be logged in to clear the cache.' };
        return;
    }
    if (!$c->user()->check_roles('curator') && !$c->user()->check_roles('submitter')) {
        $c->stash->{rest} = { error => 'You must be a curator or submitter to clear the cache.' };
        return;
    }

    my $args = $c->req->params;
    
    my $cache_cleared = $self->clear_cached_analyses_result($c, $args);

    if ($cache_cleared) {
        $c->stash->{rest}{'success'} = 1;
        $c->stash->{rest}{'message'} = "Cache cleared for analysis type.";

    } else {
        $c->stash->{rest}{'success'} = 0;
        $c->stash->{rest}{'message'} = "Failed to clear cache for analysis type.";
    }

}

sub clear_cached_analyses_result {
    my ($self, $c, $args) = @_;

    my @changed_trial_ids = grep { /^\d+$/ }
        @{ $self->_get_data_dir_ids({ trials => $args->{trials}, trial_id => $args->{trial_id} }) };

    if ($args->{dataset_id}) {
        if (ref($args->{trials}) ne 'ARRAY') {
            $args->{trials} = $self->get_dataset_trials($c, $args->{dataset_id});
        }
    }

    my $dependents = $self->get_populations_with_trials($c, \@changed_trial_ids);

    my @data_dir_ids = uniq (
        @{ $self->_get_data_dir_ids($args) },
        @{ $dependents->{dataset_dir_ids} },
        @{ $dependents->{list_dir_ids} },
    );

    my $cache_dirs = {
        data_dir_ids  => \@data_dir_ids,
        combined_pops_ids => $dependents->{combined_pops_ids},
        analysis_type_dirs => $self->_get_analysis_type_dirs($args),
    };

    my $delete_dirs_result = $self->delete_cache_dirs($c, $cache_dirs);
    my $delete_combined_pops_result = $self->delete_combined_pops_cache_files($c, $cache_dirs);
    my $delete_shared_files_result = $self->delete_shared_population_files($c, $cache_dirs);
    my $delete_selection_pop_result = $self->delete_selection_population_related_outputs($c, {
        %$cache_dirs,
        data_dir_ids => [ @data_dir_ids, @{ $dependents->{combined_pops_ids} } ],
    });

    return $delete_dirs_result
        && $delete_combined_pops_result
        && $delete_shared_files_result
        && $delete_selection_pop_result;
}


sub clear_trials_cache {
    my ($self, $c, $trial_ids) = @_;

    my @trial_ids = grep { defined($_) && /^\d+$/ } @{ $trial_ids || [] };
    @trial_ids = uniq(@trial_ids);
    
    if (!@trial_ids) {
        return 1;
    };

    my $cleared = 0;
    try {
        $cleared = $self->clear_cached_analyses_result($c, { trials => \@trial_ids });
    } catch {
        $c->log->error("Could not clear the cached analyses of trials " . join(', ', @trial_ids) . ": $_");
    };

    return $cleared;
}

sub get_dataset_trials {
    my ($self, $c, $dataset_id) = @_;

    $dataset_id =~ s/dataset_//; 

    my $user_id = $c->user() ? $c->user()->get_object()->get_sp_person_id() : undef;
    my $dataset = CXGN::Dataset->new({ 
        schema => $c->dbic_schema('Bio::Chado::Schema'),  
        people_schema => $c->dbic_schema("CXGN::People::Schema", undef, $user_id),
        sp_dataset_id => $dataset_id 
    });

    if ($dataset) {
        my $trials = $dataset->retrieve_trials();
        my @trial_ids = ();
    
        foreach my $trial (@$trials){
            push @trial_ids, $trial->[0];
        }
    
        return \@trial_ids;
    } else {
        return;
    }
}

sub delete_cache_dirs {
    my ($self, $c, $cache_dirs) = @_;

    my @data_id_dirs = @{$cache_dirs->{data_dir_ids}};
    my @analysis_types = @{$cache_dirs->{analysis_type_dirs}};
    
    for my $analysis_type (@analysis_types) {

        for my $data_id (@data_id_dirs) {
            print STDERR "\nDeleting cache directories for trial_id/dataset_id: $data_id, analysis_type: $analysis_type\n";
            my $analysis_cache_dir = $self->analysis_cache_dir($c, $data_id, $analysis_type);
            my $analysis_tempfiles_dir = $self->analysis_tempfiles_dir($c, $data_id, $analysis_type);

            my @dirs_to_delete = (
                $analysis_cache_dir, 
                $analysis_tempfiles_dir
            );

            remove_tree(@dirs_to_delete, {
                error => \my $err,
                safe  => 1,
            });

            if (@$err) {
                $c->log->error("Error removing a directory: " . $err->[0]->{message} . " at " . $err->[0]->{path});
                return 0;
            }
        }
    }
    
    return 1;

}

sub delete_selection_population_related_outputs {
    my ($self, $c, $cache_dirs) = @_;

    my @data_ids = @{$cache_dirs->{data_dir_ids}};
    my @analysis_types = @{$cache_dirs->{analysis_type_dirs}};

     if (!@data_ids) {
        return 1;

    }

    my %changed_ids = map { $_ => 1 } @data_ids;
    my $success = 1;

    for my $analysis_type (@analysis_types) {
        my $analysis_dir = $self->_analysis_type_dir($c, $analysis_type);
        next if !$analysis_dir || !-d $analysis_dir;

        my $pop_dirs = $self->_list_dir_entries($c, $analysis_dir, sub { -d $_[0] });
        if (!$pop_dirs) {
            $success = 0;
            next;
        }

        for my $pop_dir (@$pop_dirs) {
            next if $changed_ids{$pop_dir}; 

            my $pop_path = File::Spec->catdir($analysis_dir, $pop_dir);
            my @pop_dir_parts = split(/-/, $pop_dir);

            if (@pop_dir_parts > 1 && grep { $changed_ids{$_} } @pop_dir_parts) {
                print STDERR "\nDeleting composite population cache directory: $pop_path\n";
                remove_tree($pop_path, { error => \my $err, safe => 1 });
                if (@$err) {
                    $c->log->error("Error removing a directory: " . $err->[0]->{message} . " at " . $err->[0]->{path});
                    $success = 0;
                }
                next;
            }

            my @patterns = map {
                qr/(?:^|[^0-9A-Za-z])\Q$pop_dir\E[-_]\Q$_\E(?:[-_.]|$)/
            } @data_ids;

            for my $sub_dir (qw(cache tempfiles)) {
                my $dir = File::Spec->catdir($pop_path, $sub_dir);
                my $file_matches = sub { my $file = shift; grep { $file =~ $_ } @patterns };
                $success = 0 if !$self->_delete_files($c, $dir, $file_matches);
            }
        }
    }

    return $success;
}


sub get_populations_with_trials {
    my ($self, $c, $trial_ids) = @_;

    my $dependents = { combined_pops_ids => [], dataset_dir_ids => [], list_dir_ids => [] };
    my %changed_trials = map { $_ => 1 } @{ $trial_ids || [] };

    if (!%changed_trials) {
        return $dependents;
    }

    $dependents->{combined_pops_ids} = $self->_get_combined_pops_with_trials($c, \%changed_trials);
    $dependents->{dataset_dir_ids} = $self->_get_cached_datasets_with_trials($c, \%changed_trials);
    $dependents->{list_dir_ids} = $self->_get_lists_with_trials($c, \%changed_trials);

    return $dependents;
}

sub _get_combined_pops_with_trials {
    my ($self, $c, $changed_trials) = @_;

    my $solgs_dir = $self->_analysis_type_dir($c, 'solgs');
    return [] if !$solgs_dir || !-d $solgs_dir;

    my $pop_dirs = $self->_list_dir_entries($c, $solgs_dir, sub { -d $_[0] }) || [];

    my @combo_pops_ids;
    for my $pop_dir (@$pop_dirs) {
        my $catalogue_file = File::Spec->catfile($solgs_dir, $pop_dir, 'cache', 'combined_pops_catalogue_file');
        $catalogue_file .= '.txt' if !-f $catalogue_file;
        next if !-f $catalogue_file;

        my $fh;
        if (!open($fh, '<', $catalogue_file)) {
            $c->log->error("Error reading combined trials catalogue: $! at $catalogue_file");
            next;
        }

        while (my $line = <$fh>) {
            chomp($line);
            my ($combo_pops_id, $trials) = split(/\t/, $line);
            next if !$combo_pops_id || $combo_pops_id !~ /^\d+$/ || !$trials;

            if (grep { $changed_trials->{$_} } split(/,/, $trials)) {
                push @combo_pops_ids, $combo_pops_id;
            }
        }
        close($fh);
    }

    my %seen;
    return [ grep { !$seen{$_}++ } @combo_pops_ids ];
}


sub _get_cached_population_ids {
    my ($self, $c, $type) = @_;

    my %cached_ids;
    for my $analysis_type (@ANALYSIS_TYPES) {
        my $analysis_dir = $self->_analysis_type_dir($c, $analysis_type);
        next if !$analysis_dir || !-d $analysis_dir;

        my $pop_dirs = $self->_list_dir_entries($c, $analysis_dir, sub { -d $_[0] }) || [];
        $cached_ids{$_} = 1 for map { /^${type}_(\d+)$/ ? $1 : () } @$pop_dirs;
    }

    my $shared_dir = $self->_solgs_shared_dir($c, $type);
    if ($shared_dir && -d $shared_dir) {
        my $files = $self->_list_dir_entries($c, $shared_dir, sub { -f $_[0] }) || [];
        for my $file (@$files) {
            $cached_ids{$1} = 1 if $file =~ /(?:^|[^0-9A-Za-z])${type}_(\d+)(?:[-_.]|$)/;
        }
    }

    return [ sort { $a <=> $b } keys %cached_ids ];
}

sub _get_lists_with_trials {
    my ($self, $c, $changed_trials) = @_;

    my $list_ids = [];
    try {
        $list_ids = $c->controller('solGS::Search')->model($c)->get_lists_with_trials([ keys %$changed_trials ]);
    } catch {
        $c->log->error("Could not retrieve the lists with the changed trials: $_");
    };

    return [ map { "list_$_" } @$list_ids ];
}

sub _get_cached_datasets_with_trials {
    my ($self, $c, $changed_trials) = @_;

    my @dataset_dir_ids;
    for my $dataset_id (@{ $self->_get_cached_population_ids($c, 'dataset') }) {
        my $dataset_trials;
        try {
            $dataset_trials = $self->get_dataset_trials($c, $dataset_id);
        } catch {
            print STDERR "Could not retrieve the trials of dataset $dataset_id: $_\n";
        };

        if ($dataset_trials && grep { $changed_trials->{$_} } @$dataset_trials) {
            push @dataset_dir_ids, "dataset_${dataset_id}";
        }
    }

    return \@dataset_dir_ids;
}


sub delete_combined_pops_cache_files {
    my ($self, $c, $cache_dirs) = @_;

    my @combo_pops_ids = @{ $cache_dirs->{combined_pops_ids} || [] };
    my @analysis_types = @{ $cache_dirs->{analysis_type_dirs} };

    return 1 if !@combo_pops_ids;

    my $keep = qr/^(?:combined_pops_catalogue_file(?:\.txt)?|(?:index|ageheap|expheap|useheap)\.db)$/;
    my $success = 1;

    for my $analysis_type (@analysis_types) {
        for my $combo_pops_id (@combo_pops_ids) {
            print STDERR "\nDeleting cached files for combined trials population: $combo_pops_id, analysis_type: $analysis_type\n";
            for my $dir ($self->analysis_cache_dir($c, $combo_pops_id, $analysis_type),
                         $self->analysis_tempfiles_dir($c, $combo_pops_id, $analysis_type)) {
                $success = 0 if !$self->_delete_files($c, $dir, sub { $_[0] !~ $keep });
            }
        }
    }

    return $success;
}

sub delete_shared_population_files {
    my ($self, $c, $cache_dirs) = @_;

    return 1 if !grep { $_ eq 'solgs' } @{ $cache_dirs->{analysis_type_dirs} };

    my $success = 1;
    for my $type (qw(dataset list)) {
        my @pop_ids = grep { /^${type}_\d+$/ } @{ $cache_dirs->{data_dir_ids} };
        next if !@pop_ids;

        my $shared_dir = $self->_solgs_shared_dir($c, $type);
        my @patterns = map { qr/(?:^|[^0-9A-Za-z])\Q$_\E(?:[-_.]|$)/ } @pop_ids;

        print STDERR "\nDeleting shared cached files of: @pop_ids\n";
        $success = 0 if !$self->_delete_files($c, $shared_dir, sub { my $file = shift; grep { $file =~ $_ } @patterns });
    }

    return $success;
}

sub _delete_files {
    my ($self, $c, $dir, $matches) = @_;

    return 1 if !$dir || !-d $dir;

    my $files = $self->_list_dir_entries($c, $dir, sub { -f $_[0] });
    return 0 if !$files;

    my $success = 1;
    for my $file (grep { $matches->($_) } @$files) {
        my $file_path = File::Spec->catfile($dir, $file);
        if (!unlink($file_path)) {
            $c->log->error("Error removing a file: $! at $file_path");
            $success = 0;
        }
    }

    return $success;
}

sub _solgs_shared_dir {
    my ($self, $c, $type) = @_;

    my $stash_key = "solgs_${type}s_dir";
    if (!$c->stash->{$stash_key}) {
        $c->controller('solGS::Files')->get_solgs_dirs($c);
    }

    return $c->stash->{$stash_key};
}

sub _list_dir_entries {
    my ($self, $c, $dir, $filter) = @_;

    my $dh;
    if (!opendir($dh, $dir)) {
        $c->log->error("Error reading directory: $! at $dir");
        return;
    }

    my @entries = grep {
        $_ !~ /^\./ && $filter->(File::Spec->catfile($dir, $_))
    } readdir($dh);
    closedir($dh);

    return \@entries;
}

sub _analysis_type_dir {
    my ($self, $c, $analysis_type) = @_;

    my $analysis_dir = $c->stash->{"${analysis_type}_dir"};

    if (!$analysis_dir) {
        $c->controller('solGS::Files')->get_solgs_dirs($c);
        $analysis_dir = $c->stash->{"${analysis_type}_dir"};
    }

    return $analysis_dir;
}


sub _get_analysis_type_dirs {
    my ($self, $args) = @_;

    my @analysis_types;

    if ($args->{analysis_types} || $args->{analysis_type}) {
        if (ref($args->{analysis_types}) eq 'ARRAY') {
            @analysis_types = @{$args->{analysis_types}};
        } else {
            @analysis_types = $args->{analysis_types} || $args->{analysis_type};
        }

        return \@analysis_types;
    } else {
        return \@ANALYSIS_TYPES;
    } 

}

sub _get_data_dir_ids {
    my ($self, $args) = @_;
    my $trials = $args->{trials};
    my @data_dir_ids = ();
    
    if (ref($trials) eq 'ARRAY') {  
        push @data_dir_ids, @$trials;
    } else {
        push @data_dir_ids, $trials;
    }

    if ($args->{dataset_id}) {
        my $dataset_id = $args->{dataset_id};
        if ($dataset_id !~ /dataset_/) {
            $dataset_id = 'dataset_' . $dataset_id;
        }

        push @data_dir_ids, $dataset_id;
    }

    if ($args->{trial_id}) {
        push @data_dir_ids, $args->{trial_id};
    }

    @data_dir_ids = grep { defined($_) && /^\w+$/ } @data_dir_ids;
    
    return \@data_dir_ids;

}

sub analysis_cache_dir {
    my ($self, $c, $data_id, $analysis_type) = @_;

    my $analysis_dir = $c->stash->{"${analysis_type}_dir"};

    if (!$analysis_dir) {
        $c->controller('solGS::Files')->get_solgs_dirs($c);
        $analysis_dir = $c->stash->{"${analysis_type}_dir"};
    }

    return File::Spec->catdir($analysis_dir, $data_id, 'cache');
}

sub analysis_tempfiles_dir {
    my ($self, $c, $data_id, $analysis_type) = @_;

    my $analysis_dir = $c->stash->{"${analysis_type}_dir"};

    if (!$analysis_dir) {
        $c->controller('solGS::Files')->get_solgs_dirs($c);
        $analysis_dir = $c->stash->{"${analysis_type}_dir"};
    }

    return File::Spec->catdir($analysis_dir, $data_id, 'tempfiles');
}


sub begin : Private {
    my ( $self, $c ) = @_;

    return if !$c->user();
    $c->controller('solGS::Files')->get_solgs_dirs($c);

}