package SGN::Controller::solGS::Files;

use Moose;
use namespace::autoclean;

use File::Basename;
use File::Copy;
use File::Path qw / make_path /;
use File::Temp qw / tempfile tempdir /;
use File::Spec;
use File::Slurp qw /write_file read_file/;
use Cache::File;
use CXGN::People::Person;
use PDF::Create;


BEGIN { extends 'Catalyst::Controller' }


sub marker_effects_file {
    my ($self, $c) = @_;

    my $pop_id = $c->stash->{training_pop_id} || $c->stash->{pop_id};
    my $trait  = $c->stash->{trait_abbr};

    my $protocol_id = $c->stash->{genotyping_protocol_id};
    my $file_id = "${pop_id}-${trait}-GP-${protocol_id}";

    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);
    no warnings 'uninitialized';

    my $data_set_type = $c->stash->{data_set_type};

    my $cache_data = {
        key       => 'marker_effects_' . $file_id,
        file      => 'marker_effects_' . $file_id,
        stash_key => 'marker_effects_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub variance_components_file {
    my ($self, $c) = @_;

    my $pop_id = $c->stash->{training_pop_id} || $c->stash->{pop_id};
    my $trait  = $c->stash->{trait_abbr};

    my $data_set_type = $c->stash->{data_set_type};
    my $protocol_id = $c->stash->{genotyping_protocol_id};

    my $file_id = "${pop_id}-${trait}-GP-${protocol_id}";
    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);

    no warnings 'uninitialized';

    my $cache_data = {
        key       => 'variance_components_' . $file_id,
        file      => 'variance_components_' . $file_id,
        stash_key => 'variance_components_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);
}


sub model_phenodata_file {
    my ($self, $c) = @_;

    my $pop_id        = $c->stash->{training_pop_id} || $c->stash->{combo_pops_id} ;
    my $trait_abbr    = $c->stash->{trait_abbr};
    my $protocol_id   = $c->stash->{genotyping_protocol_id};

    my $id =   "${pop_id}-${trait_abbr}-GP-${protocol_id}";
    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);

    if ($trait_abbr) {
        no warnings 'uninitialized';

        my $cache_data = {
            key       => 'model_phenodata_' . $id,
            file      => 'model_phenodata_' . $id,
            stash_key => 'model_phenodata_file',
            cache_dir => $cache_dir
        };

        $self->cache_file($c, $cache_data);
    }
}


sub model_genodata_file {
    my ($self, $c) = @_;

    my $pop_id        = $c->stash->{training_pop_id} || $c->stash->{combo_pops_id} ;
    my $trait_abbr    = $c->stash->{trait_abbr};
    my $protocol_id   = $c->stash->{genotyping_protocol_id};

    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);

    my $id =   "${pop_id}-${trait_abbr}-GP-${protocol_id}";
    if ($trait_abbr) {
        no warnings 'uninitialized';

        my $cache_data = {
            key       => 'model_genodata_' . $id,
            file      => 'model_genodata_' . $id,
            stash_key => 'model_genodata_file',
            cache_dir => $cache_dir
        };

        $self->cache_file($c, $cache_data);
    }
}


sub trait_raw_phenodata_file {
    my ($self, $c) = @_;

    my $pop_id        = $c->stash->{training_pop_id} || $c->stash->{combo_pops_id} ;
    my $trait_abbr    = $c->stash->{trait_abbr};

    my $id =   "${pop_id}-${trait_abbr}";
    if ($trait_abbr) {
        no warnings 'uninitialized';

        my $cache_dir = $self->solgs_cache_dir($c, $pop_id);

        my $cache_data = {
            key       => 'trait_raw_phenodata_' . $id,
            file      => 'trait_raw_phenodata_' .  $id,
            stash_key => 'trait_raw_phenodata_file',
            cache_dir => $cache_dir
        };

        $self->cache_file($c, $cache_data);
    }
}


sub model_info_file {
    my ($self, $c) = @_;

    my $pop_id = $c->stash->{training_pop_id} || $c->stash->{combo_pops_id};
    my $trait_id = $c->stash->{trait_id};
    my $trait_abbr = $c->stash->{trait_abbr};
    my $protocol_id = $c->stash->{genotyping_protocol_id};

    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);
    my $file_id  = "${trait_id}-${pop_id}-GP-${protocol_id}";

    my $cache_data = {
        key       => 'model_info_file_' . $file_id,
        file      => 'model_info_file_' . $file_id,
        stash_key => 'model_info_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);
}


sub filtered_training_genotype_file {
    my ($self, $c, $pop_id, $protocol_id) = @_;

    $pop_id = $c->stash->{training_pop_id} || $c->stash->{pop_id} || $c->{stash}->{combo_pops_id} if !$pop_id;

    $protocol_id = $c->stash->{genotyping_protocol_id} if !$protocol_id;
    my $file_id = "${pop_id}-GP-${protocol_id}";
    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);

    my $cache_data = {
        key       => 'filtered_genotype_data_' . $file_id,
        file      => 'filtered_training_genotype_data_' . $file_id,
        stash_key => 'filtered_training_genotype_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);
}

sub genotype_filtering_log_file {
    my ($self, $c) = @_;

    my $tr_pop_id = $c->stash->{training_pop_id};
    my $sel_pop_id = $c->stash->{selection_pop_id};
    my $protocol_id = $c->stash->{genotyping_protocol_id};

    my $file_id = "${tr_pop_id}";
    $file_id .=  "-${sel_pop_id}" if $sel_pop_id;
    $file_id .= "-GP-${protocol_id}";

    my $cache_dir = $self->solgs_cache_dir($c, $tr_pop_id);

    my $cache_data = {
        key       => 'genotype_filtering_log' . $file_id,
        file      => 'genotype_filtering_log_' . $file_id,
        stash_key => 'genotype_filtering_log_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);
}


sub filtered_selection_genotype_file {
    my ($self, $c) = @_;

    my $tr_pop_id = $c->stash->{training_pop_id};
    my $sel_pop_id = $c->stash->{selection_pop_id};
    my $protocol_id = $c->stash->{genotyping_protocol_id};
    my $file_id = "${tr_pop_id}-${sel_pop_id}-GP-${protocol_id}";

    my $cache_dir = $self->solgs_cache_dir($c, $tr_pop_id);

    my $cache_data = {
        key       => 'filtered_genotype_data_' . $file_id,
        file      => 'filtered_selection_genotype_data_' . $file_id,
        stash_key => 'filtered_selection_genotype_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);
}


sub formatted_phenotype_file {
    my ($self, $c, $pop_id) = @_;

    $pop_id = $c->stash->{pop_id} if !$pop_id;
    $pop_id = $c->{stash}->{combo_pops_id} if !$pop_id;
        
    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);

    my $cache_data = {
        key       => 'formatted_phenotype_data_' . $pop_id,
        file      => 'formatted_phenotype_data_' . $pop_id,
        stash_key => 'formatted_phenotype_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);
}


sub phenotype_file_name {
    my ($self, $c, $pop_id) = @_;
    
    $pop_id = $c->stash->{training_pop_id} || $c->{stash}->{combo_pops_id} if !$pop_id;

    unless ($pop_id) {
       die "No population ID (pop_id) provided for phenotype file name.\n";
    }

    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);
    if ($pop_id =~ /list/) {
            $cache_dir = $c->stash->{solgs_lists_dir};
    } elsif ($pop_id =~ /dataset/) {
            $cache_dir = $c->stash->{solgs_datasets_dir};
    } 

    my $cache_data = {
        key       => 'phenotype_data_' . $pop_id,
        file      => 'phenotype_data_' . $pop_id,
        stash_key => 'phenotype_file_name',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

        return $c->stash->{phenotype_file_name};

}


sub analysis_error_file {
    my ($self, $c) = @_;

    my $type = $c->stash->{analysis_type};
    my $solgs_cache_dir = $self->solgs_cache_dir($c);
    my $cache_dir = $c->stash->{"${type}_dir"} || $solgs_cache_dir;
    my $file_id   = $c->stash->{file_id};

    my $name = "${type}_error_${file_id}";

    my $cache_data = {
        key       => $name,
        file      => $name,
        stash_key => "${type}_error_file",
        cache_dir => $cache_dir,
    };

    $self->cache_file($c, $cache_data);

}


sub analysis_report_file {
    my ($self, $c) = @_;

    my $page_type = $c->controller('solGS::Path')->page_type($c, $c->req->referer);
    my $analysis_type = $c->stash->{analysis_type}  || $page_type;
    $analysis_type =~ s/\s+/_/g;

    my $solgs_cache_dir = $self->solgs_cache_dir($c);
    my $cache_dir = $c->stash->{$analysis_type . '_cache_dir'} || $solgs_cache_dir;

    my $file_id   = $c->stash->{file_id};

    if (!$file_id) {
        my $pop_id = $c->stash->{training_pop_id} || $c->stash->{combo_pops_id};
        my $trait_abbr = $c->stash->{trait_abbr};
        my $protocol_id = $c->stash->{genotyping_protocol_id};

        if ($analysis_type =~ /selection_prediction/) {     
            $pop_id .= "_" . $c->stash->{selection_pop_id};
        }

        $file_id  = "${pop_id}-${trait_abbr}-GP-${protocol_id}";
    }

    my $name = "${analysis_type}_report_${file_id}";

    my $cache_data = {
        key       => $name,
        file      => $name,
        cache_dir => $cache_dir,
        stash_key => "${analysis_type}_report_file",
    };

    $self->cache_file($c, $cache_data);

}


sub genotype_file_name {
    my ($self, $c, $pop_id, $protocol_id) = @_;

    $protocol_id = $c->stash->{genotyping_protocol_id} if !$protocol_id;

    $c->controller('solGS::genotypingProtocol')->stash_protocol_id($c, $protocol_id);
    $protocol_id = $c->stash->{genotyping_protocol_id};

    unless ($pop_id && $protocol_id) {
       die "No population ID (pop_id) and/or genotype protocol id provided for genotype file name.\n";
    }

    $c->stash->{pop_id} = $pop_id;

    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);
    if ($pop_id =~ /list/) {
            $cache_dir = $c->stash->{solgs_lists_dir};
    } elsif ($pop_id =~ /dataset/) {
            $cache_dir = $c->stash->{solgs_datasets_dir};
    }

    my $file_id = $pop_id . '-GP-' . $protocol_id;

    my $cache_data = {
        key       => 'genotype_data_' . $file_id,
        file      => 'genotype_data_' . $file_id,
        stash_key => 'genotype_file_name',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub validation_file {
    my ($self, $c) = @_;

    my $pop_id = $c->stash->{training_pop_id} || $c->stash->{pop_id};
    my $trait  = $c->stash->{trait_abbr};

    my $protocol_id = $c->stash->{genotyping_protocol_id};
    my $file_id = $pop_id . '-' . $trait . '-GP-' . $protocol_id;


    my $data_set_type = $c->stash->{data_set_type};
    no warnings 'uninitialized';

    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);
    my $cache_data = {
        key       => 'cross_validation_' . $file_id,
        file      => 'cross_validation_' . $file_id,
        stash_key => 'validation_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);
}


sub combined_gebvs_file {
    my ($self, $c, $identifier) = @_;

    my $pop_id = $c->stash->{pop_id};
    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);

    my $cache_data = {
        key       => 'selected_traits_gebv_' . $pop_id . '_' . $identifier,
        file      => 'selected_traits_gebv_' . $pop_id . '_' . $identifier,
        stash_key => 'selected_traits_gebv_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub trait_phenotype_file {
    my ($self, $c, $pop_id, $trait) = @_;

    my $protocol_id = $c->stash->{genotyping_protocol_id};

    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);
    my $exp = "phenotype_data_${trait}_${pop_id}";
    my $file = $self->grep_file($cache_dir, $exp);

    $c->stash->{trait_phenotype_file} = $file;

}


sub all_traits_file {
    my ($self, $c, $pop_id) = @_;

    $pop_id = $c->stash->{pop_id} ||  $c->stash->{training_pop_id} if !$pop_id;
    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);

    my $cache_data = {
        key       => 'all_traits_pop' . $pop_id,
        file      => 'all_traits_pop_' . $pop_id,
        stash_key => 'all_traits_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub traits_list_file {
    my ($self, $c, $pop_id) = @_;

    $pop_id = $c->stash->{pop_id} || $c->stash->{training_pop_id} if !$pop_id;
    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);
    my $cache_data = {
        key       => 'traits_list_pop' . $pop_id,
        file      => 'traits_list_pop_' . $pop_id,
        stash_key => 'traits_list_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub population_metadata_file {
    my ($self, $c, $dir, $file_id) = @_;

    my $user_id;
    my $owner_id;

    if ($c->stash->{list_id}) {
        my $list = CXGN::List->new({ dbh => $c->dbc()->dbh(),
                        list_id => $c->stash->{list_id}
                    });

        $owner_id = $list->owner;

    } elsif ($c->stash->{dataset_id}) {
            $owner_id = $c->controller('solGS::Search')->model($c)->get_dataset_owner($c->stash->{dataset_id});
    }

    my $person = CXGN::People::Person->new($c->dbc()->dbh(), $owner_id);
    $user_id = $person->get_username();

    my $cache_data = {
        key => "metadata_${user_id}_${file_id}",
        file => "metadata_${user_id}_${file_id}",
        stash_key => 'population_metadata_file',
        cache_dir => $dir,
    };

    $self->cache_file($c, $cache_data);

}


sub phenotype_metadata_file {
    my ($self, $c) = @_;

    my $cache_data = {
        key  => 'phenotype_metadata',
        file => 'phenotype_metadata',
        stash_key => 'phenotype_metadata_file',
        cache_dir => $c->stash->{analysis_metadata_dir}
    };

    $self->cache_file($c, $cache_data);

}


sub rrblup_training_gebvs_file {
    my ($self, $c, $training_pop_id, $trait_id, $protocol_id) = @_;

    $training_pop_id = $c->stash->{training_pop_id} if !$training_pop_id;

    my $type = 'training';
    my $file_id = $self->gebvs_file_id($c, $type,
        { training_pop_id => $training_pop_id, trait_id => $trait_id, protocol_id => $protocol_id });

    my $cache_dir = $self->solgs_cache_dir($c, $training_pop_id);

    my $cache_data = {
        key       => 'rrblup_training_gebvs_' . $file_id,
        file      => 'rrblup_training_gebvs_' . $file_id,
        stash_key => 'rrblup_training_gebvs_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub rrblup_training_genetic_values_file {
    my ($self, $c, $training_pop_id, $trait_id, $protocol_id) = @_;

    my $type = 'training';
    my $file_id = $self->gebvs_file_id($c, $type,
        { training_pop_id => $training_pop_id, trait_id => $trait_id, protocol_id => $protocol_id });

    $training_pop_id = $c->stash->{training_pop_id} if !$training_pop_id;

    my $cache_dir = $self->solgs_cache_dir($c, $training_pop_id);

    my $cache_data = {
        key       => 'rrblup_training_genetic_values_' . $file_id,
        file      => 'rrblup_training_genetic_values_' . $file_id,
        stash_key => 'rrblup_training_genetic_values_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}

sub rrblup_combined_training_gebvs_genetic_values_file {
    my ($self, $c, $training_pop_id, $trait_id, $protocol_id) = @_;

    my $type = 'training';
    my $file_id = $self->gebvs_file_id($c, $type,
        { training_pop_id => $training_pop_id, trait_id => $trait_id, protocol_id => $protocol_id });

    $training_pop_id = $c->stash->{training_pop_id} if !$training_pop_id;

    my $cache_dir = $self->solgs_cache_dir($c, $training_pop_id);
    my $tempfiles_dir = $self->solgs_tempfiles_dir($c);

    my $cache_data = {
        key  => 'rrblup_combined_training_gebvs_genetic_values_' . $file_id,
        file => 'rrblup_combined_training_gebvs_genetic_values_' . $file_id,
        stash_key => 'rrblup_combined_training_gebvs_genetic_values_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}

sub rrblup_selection_genetic_values_file {
    my ($self, $c, $training_pop_id, $selection_pop_id, $trait_id, $protocol_id) = @_;

    my $type = 'selection';
    $c->stash->{selection_pop_id} = $selection_pop_id if $selection_pop_id;
    $c->stash->{training_pop_id} = $training_pop_id  if $training_pop_id;

    my $file_id = $self->gebvs_file_id($c, $type,
        { training_pop_id => $training_pop_id, selection_pop_id => $selection_pop_id,
          trait_id => $trait_id, protocol_id => $protocol_id });
    my $cache_dir = $self->solgs_cache_dir($c, $training_pop_id);

    my $cache_data = {
        key  => 'rrblup_selection_genetic_values_' . $file_id,
        file => 'rrblup_selection_genetic_values_' . $file_id,
        stash_key => 'rrblup_selection_genetic_values_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub rrblup_combined_selection_gebvs_genetic_values_file {
    my ($self, $c, $training_pop_id, $selection_pop_id, $trait_id, $protocol_id) = @_;

    my $type = 'selection';
    $c->stash->{selection_pop_id} = $selection_pop_id if $selection_pop_id;
    $c->stash->{training_pop_id} = $training_pop_id  if $training_pop_id;

    my $file_id = $self->gebvs_file_id($c, $type,
        { training_pop_id => $training_pop_id, selection_pop_id => $selection_pop_id,
          trait_id => $trait_id, protocol_id => $protocol_id });
    my $cache_dir = $self->solgs_cache_dir($c, $training_pop_id);

    my $cache_data = {
        key  => 'rrblup_combined_selection_gebvs_genetic_values_' . $file_id,
        file => 'rrblup_combined_selection_gebvs_genetic_values_' . $file_id,
        stash_key => 'rrblup_combined_selection_gebvs_genetic_values_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub gebvs_file_id {
    my ($self, $c, $type, $ids) = @_;

    my $training_pop_id  = $ids->{training_pop_id}  || $c->stash->{training_pop_id};
    my $selection_pop_id = $ids->{selection_pop_id} || $c->stash->{selection_pop_id};
    my $trait_id         = $ids->{trait_id}         || $c->stash->{trait_id};
    my $protocol_id      = $ids->{protocol_id}      || $c->stash->{genotyping_protocol_id};

    my $identifier = $training_pop_id;

    if ($type =~ /selection/) {
        $identifier = "${identifier}-${selection_pop_id}";
    }

    $c->controller('solGS::Trait')->get_trait_details($c, $trait_id);
    my $trait_abbr  = $c->stash->{trait_abbr};

    my $file_id = "${identifier}-${trait_abbr}-GP-${protocol_id}";

    return $file_id;
}

sub rrblup_selection_gebvs_file {
    my ($self, $c, $training_pop_id, $selection_pop_id, $trait_id, $protocol_id) = @_;

    $c->stash->{selection_pop_id} = $selection_pop_id if $selection_pop_id;
    $c->stash->{training_pop_id} = $training_pop_id  if $training_pop_id;

    my $type = 'selection';
    my $file_id = $self->gebvs_file_id($c, $type,
        { training_pop_id => $training_pop_id, selection_pop_id => $selection_pop_id,
          trait_id => $trait_id, protocol_id => $protocol_id });

    my $cache_dir = $self->solgs_cache_dir($c, $training_pop_id);

    my $cache_data = {
        key       => 'rrblup_selection_gebvs_' . $file_id,
        file      => 'rrblup_selection_gebvs_' . $file_id,
        stash_key => 'rrblup_selection_gebvs_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub list_of_prediction_pops_file {
    my ($self, $c, $training_pop_id)= @_;

    my $protocol_id = $c->stash->{genotyping_protocol_id};
    my $file_id = $training_pop_id . '-GP-' . $protocol_id;

    my $cache_dir = $self->solgs_cache_dir($c, $training_pop_id);
    my $cache_data = {
        key       => 'list_of_prediction_pops_' . $file_id,
        file      => 'list_of_prediction_pops_' . $file_id,
        stash_key => 'list_of_prediction_pops_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub first_stock_genotype_file {
    my ($self, $c, $pop_id, $protocol_id) = @_;

    $protocol_id = $c->stash->{genotyping_protocol_id} if !$protocol_id;

    my $file_id = $pop_id . '-GP-' . $protocol_id;
    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);

    my $cache_data = {
        key       => 'first_stock_genotype_file_'. $file_id,
        file      => 'first_stock_genotype_file_' . $file_id,
        stash_key => 'first_stock_genotype_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub selection_population_file {
    my ($self, $c, $selection_pop_id) = @_;

    my $tmp_dir = $self->solgs_tempfiles_dir($c);;

    my $file = "selection_population_file_${selection_pop_id}";
    my $tempfile = $self->create_tempfile($tmp_dir, $file);

    $c->stash->{selection_pop_id}  = $selection_pop_id;
    $self->filtered_selection_genotype_file($c);
    my $filtered_geno_file = $c->stash->{filtered_selection_genotype_file};

    my $geno_files = $filtered_geno_file;

    $self->genotype_file_name($c, $selection_pop_id);
    $geno_files .= "\t" . $c->stash->{genotype_file_name};

    write_file($tempfile, {binmode => ':utf8'}, $geno_files);

    $c->stash->{selection_population_file} = $tempfile;

}


sub traits_acronym_file {
    my ($self, $c, $pop_id) = @_;

    my $cache_dir = $self->solgs_cache_dir($c, $pop_id);

    my $cache_data = {
        key       => 'traits_acronym_pop' . $pop_id,
        file      => 'traits_acronym_pop_' . $pop_id,
        stash_key => 'traits_acronym_file',
        cache_dir => $cache_dir
    };

    $self->cache_file($c, $cache_data);

}


sub genotyping_protocols_file {
    my ($self, $c) = @_;

     my $cache_dir = $self->analysis_metadata_dir($c);

    print STDERR "cache dir for genotyping protocols file: $cache_dir\n";

    my $cache_data = {
        key       => 'solgs_genotyping_protocols',
        file      => 'genotyping_protocols',
        ext       => 'json',
        stash_key => 'genotyping_protocols_file',
        cache_dir => $cache_dir,
    };

    $self->cache_file($c, $cache_data);

}

sub template {
    my ($self, $file) = @_;

    $file =~ s/(^\/)//;
    my $dir = '/solgs';

    return  File::Spec->catfile($dir, $file);

}


sub cache_file {
    my ($self, $c, $cache_data) = @_;

    my $cache_dir = $cache_data->{cache_dir};
    if (!$cache_dir) {
        $cache_dir = $c->stash->{cache_dir} || $c->stash->{analysis_cache_dir};
    }

    $self->clear_stale_trial_cache($c, $cache_dir);

    my $file_cache  = Cache::File->new(cache_root => $cache_dir,
                                       lock_level => Cache::File::LOCK_NFS()
        );

    $file_cache->purge();

    my $file  = $file_cache->get($cache_data->{key});

    no warnings 'uninitialized';

    unless (-s $file) { 
        $file = File::Spec->catfile($cache_dir, $cache_data->{file});

        if ($file !~ /(\.\w+)/) {
            my $ext = $cache_data->{ext};
            if ($ext) {
                if ($ext !~ /^\./) { $ext = '.' . $ext }
            } else {
                $ext = '.txt';
            }

            $file = $file . $ext;
        }

        write_file($file, {binmode => ':utf8'});
        $file_cache->set($cache_data->{key}, $file, '30 days');
    }

    $c->stash->{$cache_data->{stash_key}} = $file;

}

# The phenotype file of a trial and the results computed from it are cached
# for 30 days. Deleting phenotypes clears them (solGS::clearCache), but nothing
# does when values are stored or changed, so the analysis tools kept showing
# the old data. The fingerprint of the trial's stored phenotypes is kept next
# to its cache and compared with the database once per request; when it
# differs (or was never written), the trial's cached analyses are cleared.
# As with solGS::clearCache, a job of the trial that is running at that moment
# loses its files.
sub clear_stale_trial_cache {
    my ($self, $c, $cache_dir) = @_;

    my $trial_id = $self->trial_id_of_cache_dir($cache_dir);
    return if !$trial_id;
    return if $c->stash->{trial_cache_checked}->{$trial_id}++;

    my $fingerprint = eval { $self->trial_phenotypes_fingerprint($c, $trial_id) };
    if ($@) {
        $c->log->error("Could not read the phenotypes fingerprint of trial $trial_id: $@");
        return;
    }
    # A combined population keeps its cache under a numeric id too.
    return if !defined $fingerprint;

    my $fingerprint_file = $self->trial_phenotypes_fingerprint_file($c, $trial_id);
    my $stored = -e $fingerprint_file ? read_file($fingerprint_file, {binmode => ':utf8'}) : '';
    return if $stored eq $fingerprint;

    # The request may already have made some of the trial's directories;
    # they are emptied, not taken away from it.
    my $clear_cache = $c->controller('solGS::clearCache');
    my @trial_dirs = grep { -d $_ } map {
        ($clear_cache->analysis_cache_dir($c, $trial_id, $_), $clear_cache->analysis_tempfiles_dir($c, $trial_id, $_))
    } @SGN::Controller::solGS::clearCache::ANALYSIS_TYPES;

    my $cleared = $clear_cache->clear_cached_analyses_result($c, {'trials' => [$trial_id]});
    if (!$cleared) {
        $c->log->error("Could not clear the cached analyses of trial $trial_id after its phenotypes changed.");
        return;
    }

    make_path(@trial_dirs, $cache_dir, { mode => oct('0755') });
    write_file($fingerprint_file, {binmode => ':utf8'}, $fingerprint);
}

# .../<analysis type>/trials/<id>/cache -> the id; nothing for the caches of
# lists, datasets and other analyses.
sub trial_id_of_cache_dir {
    my ($self, $cache_dir) = @_;

    return if !defined $cache_dir;
    my ($trial_id) = $cache_dir =~ m{/trials/(\d+)/cache/?$};

    return $trial_id;
}

sub trial_phenotypes_fingerprint_file {
    my ($self, $c, $trial_id) = @_;

    $self->get_solgs_dirs($c) if !$c->stash->{solgs_dir};
    my $trial_dir = File::Spec->catdir($c->stash->{solgs_dir}, $trial_id);
    make_path($trial_dir, { mode => oct('0755') }) unless -d $trial_dir;

    return File::Spec->catfile($trial_dir, 'phenotypes_fingerprint');
}

sub trial_phenotypes_fingerprint {
    my ($self, $c, $trial_id) = @_;

    my $dbh = $c->dbic_schema('Bio::Chado::Schema')->storage->dbh;

    return $self->phenotypes_fingerprint($dbh, $trial_id);
}

# Number of the trial's stored phenotype values and a checksum of their ids,
# observation units, traits and values: it changes when a value is added,
# changed, deleted or moved to another plot. Nothing when no project has this
# id (the id of a combined population is a checksum, not a project).
sub phenotypes_fingerprint {
    my ($self, $dbh, $trial_id) = @_;

    my ($is_project) = $dbh->selectrow_array("SELECT 1 FROM project WHERE project_id = ?::bigint", undef, $trial_id);
    return if !$is_project;

    my $q = "SELECT count(DISTINCT phenotype.phenotype_id), md5(coalesce(string_agg(
                 format('%s:%s:%s:%L', phenotype.phenotype_id, nd_experiment_stock.stock_id, phenotype.cvalue_id, phenotype.value),
                 ',' ORDER BY phenotype.phenotype_id, nd_experiment_stock.stock_id), ''))
             FROM nd_experiment_project
             JOIN nd_experiment_phenotype ON nd_experiment_phenotype.nd_experiment_id = nd_experiment_project.nd_experiment_id
             JOIN phenotype ON phenotype.phenotype_id = nd_experiment_phenotype.phenotype_id
             LEFT JOIN nd_experiment_stock ON nd_experiment_stock.nd_experiment_id = nd_experiment_project.nd_experiment_id
             WHERE nd_experiment_project.project_id = ?::bigint";

    my ($count, $checksum) = $dbh->selectrow_array($q, undef, $trial_id);

    return "$count:$checksum";
}

sub copy_to_tempfiles_subdir {
    my ($self, $c, $file, $dir_name) = @_;

    my $tmp_dir      = File::Spec->catfile($c->config->{tempfiles_subdir}, $dir_name);
    my $base_tmp_dir = File::Spec->catfile($c->config->{basepath}, $tmp_dir);

    make_path($base_tmp_dir, { mode => oct('0755') });

    $self->copy_file($file, $base_tmp_dir);
    $file = File::Spec->catfile($tmp_dir, basename($file));

    return $file;

}


sub create_file_id {
    my ($self, $c) = @_;

    my $training_pop_id  = $c->stash->{training_pop_id};
    my $selection_pop_id = $c->stash->{selection_pop_id};
    my $data_structure   = $c->stash->{data_structure};
    my $list_id          = $c->stash->{list_id};
    my $list_type        = $c->stash->{list_type};
    my $dataset_id       = $c->stash->{dataset_id};
    my $cluster_type     = $c->stash->{cluster_type};
    my $combo_pops_id    = $c->stash->{combo_pops_id};
    my $data_type        = $c->stash->{data_type};
    my $k_number         = $c->stash->{k_number};
    my $sindex_name      = $c->stash->{sindex_weigths} || $c->stash->{sindex_name};
    my $sel_prop         = $c->stash->{selection_proportion};
    my $protocol_id      = $c->stash->{genotyping_protocol_id};
    my $cluster_pop_id   = $c->stash->{cluster_pop_id};
    my $pca_pop_id   = $c->stash->{pca_pop_id};
    my $training_traits_code = $c->stash->{training_traits_code};

    $c->controller('solGS::genotypingProtocol')->stash_protocol_id($c, $protocol_id);
    $protocol_id = $c->stash->{genotyping_protocol_id};

    my $traits_ids = $c->stash->{training_traits_ids};
    my @traits_ids =   ref($traits_ids) eq 'ARRAY' ? @{$traits_ids} : ($c->stash->{trait_id});
    my $trait_id;

    if (scalar(@traits_ids == 1)){
        $trait_id = $traits_ids[0];
    }

    my $file_id;
    my $referer = $c->req->referer;

    my $selection_pages = 'solgs\/selection\/'
        . '|solgs\/combined\/model\/\d+\/selection\/'
        . '|/solgs\/traits\/all\/population\/'
        . '|solgs\/models\/combined\/trials\/';


    if ($referer =~ /cluster\/analysis\/|\/solgs\/model\/combined\/populations\// && $combo_pops_id) {
        $c->controller('solGS::combinedTrials')->get_combined_pops_list($c, $combo_pops_id);
        $c->stash->{pops_ids_list} = $c->stash->{combined_pops_list};
        $file_id = $combo_pops_id;
        $c->stash->{data_set_type} = 'combined_populations';
    } elsif ($referer =~ /$selection_pages/
             || ($referer =~ /pca\/analysis\// && $training_pop_id && $selection_pop_id)) {
        if ($selection_pop_id) {
            if ($selection_pop_id !~ /^$training_pop_id$/) {
                $file_id = $training_pop_id . '-' . $selection_pop_id;
            } else {
                $file_id = $training_pop_id;
            }
        } else {
            if ($cluster_pop_id && $cluster_pop_id != $training_pop_id) {
                $file_id = $training_pop_id . '-' . $cluster_pop_id;
            } else {
                $file_id = $training_pop_id;
            }
        }
    } else{
        $file_id = $training_pop_id || $cluster_pop_id || $pca_pop_id;
    }


    if ($sindex_name) {
        if ($sindex_name ne $selection_pop_id){
            $file_id .= '-' . $sindex_name;
        }
    }

    if (!$sindex_name && $training_traits_code) {
        $file_id .= '-traits-' . $training_traits_code;
    }

    if (!$training_traits_code && $trait_id) {
        $file_id .= '-' . $trait_id;
    }

    if ($data_type) {
        $file_id .= '-' . lc($data_type);
    }

    if ($cluster_type !~ /hierarchical/i && $k_number) {
        $file_id .= '-k-' . $k_number;
    }

    if ($protocol_id && $data_type =~ /genotype/i) {
        $file_id .= '-gp-' . $protocol_id;
    }

    if ($sindex_name && $sel_prop) {
        $file_id .= '-sp-' . $sel_prop;
    }

    return $file_id;

}


sub format_cluster_output_url {
    my ($self, $c, $path) = @_;

    my $pop_id = $c->stash->{pop_id};

    my $host = $c->req->base;

    if ($host !~ /localhost/) {
        $host =~ s/:\d+//;
        $host =~ s/http\w?/https/;
    }

    my $end = substr($path, -1, 1);
    my $front = substr($path, 0, 1);

    $path = $path . '/' if $end !~ /\//;
    $path =~ s/\///  if $front =~ /\//;

    my $output_link = $host . $path . $pop_id;

    return $output_link;
}


sub create_tempfile {
    my ($self, $dir, $name, $ext) = @_;

    $ext = '.' . $ext if $ext;

    my ($fh, $file) = tempfile(
        $name . "-XXXXX",
        SUFFIX => $ext,
        DIR => $dir,
    );

    $fh->close;

    return $file;

}

sub copy_file {
    my ($self, $file, $dir) = @_;

    make_path($dir, { mode => oct('0755') });

    copy($file, $dir)
        or die "could not copy $file to $dir";

    return File::Spec->catfile($dir, basename($file));
}

sub grep_file {
    my ($self, $dir, $exp) = @_;

    my ($file) = $self->grep_files($dir, qr/^$exp/);

    return $file;
}

sub grep_files {
    my ($self, $dir, $pattern) = @_;

    opendir my $dh, $dir
        or die "can't open $dir: $!\n";

    my @files = grep { $_ =~ $pattern && -f File::Spec->catfile($dir, $_) } readdir($dh);
    closedir $dh;

    return map { File::Spec->catfile($dir, $_) } @files;
}

sub predicted_list_dataset_selection_pops_ids {
    my ($self, $c, $training_pop_id, $protocol_id) = @_;

    my $cache_dir = $self->solgs_cache_dir($c, $training_pop_id);

    my $pattern = qr/^rrblup_selection_gebvs_\Q$training_pop_id\E-((?:list|dataset)_\d+)-.+-GP-\Q$protocol_id\E(?:\.txt)?$/;

    my %ids = map { basename($_) =~ $pattern ? ($1 => 1) : () }
        $self->grep_files($cache_dir, $pattern);

    return [ sort keys %ids ];
}

sub solgs_cache_dir {
    my ($self, $c, $pop_id) = @_;

    if (!$pop_id) {
        $pop_id = $c->stash->{training_pop_id} || $c->stash->{combo_pops_id} || $c->stash->{model_id} || $c->stash->{pop_id};
    }

    my $cache_dir = File::Spec->catdir($c->stash->{solgs_dir}, $pop_id, 'cache');
    make_path($cache_dir, { mode => oct('0755') });

    $c->stash->{solgs_cache_dir} = $cache_dir;

    return $cache_dir;
}

sub solgs_tempfiles_dir {
    my ($self, $c, $pop_id) = @_;

    if (!$pop_id) {
        $pop_id = $c->stash->{training_pop_id} || $c->stash->{combo_pops_id} || $c->stash->{pop_id};
    }

    my $tempfiles_dir = File::Spec->catdir($c->stash->{solgs_dir}, $pop_id, 'tempfiles');
    make_path($tempfiles_dir, { mode => oct('0755') });

    $c->stash->{solgs_tempfiles_dir} = $tempfiles_dir;

    return $tempfiles_dir;
}

sub analysis_metadata_dir {
    my ($self, $c) = @_;

    my $cluster_shared_dir = $self->get_cluster_shared_dir($c);
    my $metadata_dir = File::Spec->catdir($cluster_shared_dir, 'metadata');

    make_path($metadata_dir, { mode => oct('0755') })
        unless -d $metadata_dir;

    $c->stash->{analysis_metadata_dir} = $metadata_dir;

    return $metadata_dir;
}

sub get_cluster_shared_dir {
    my ($self, $c) = @_;

    my $geno_version = $c->config->{default_genotyping_protocol};

    if (!$geno_version || $geno_version =~ /undefined/) {
        $geno_version = 'analysis-data';
    }

    $geno_version =~ s/\s+//g;

    my $cluster_shared_dir = File::Spec->catdir(
        $c->site_cluster_shared_dir,
        $geno_version
    );

    return $cluster_shared_dir;
}

sub get_solgs_dirs {
    my ($self, $c) = @_;

    my $cluster_shared_dir = $self->get_cluster_shared_dir($c);

    my @analysis_types = qw(
        solgs histogram anova
        correlation heritability qualityControl
        pca cluster selectionIndex kinship
        solqtl
    );

    for my $analysis_type (@analysis_types) {
        my $analysis_dir = File::Spec->catdir($cluster_shared_dir, $analysis_type, 'trials');

        make_path($analysis_dir, { mode => oct('0755') }) unless -d $analysis_dir;
        $c->stash->{"${analysis_type}_dir"} = $analysis_dir;
    }

    my $analysis_log_dir = File::Spec->catdir($cluster_shared_dir, 'log');
    my $analysis_metadata_dir = File::Spec->catdir($cluster_shared_dir, 'metadata');
    my $solgs_lists     = File::Spec->catdir($cluster_shared_dir, 'solgs', 'tempfiles', 'lists');
    my $solgs_datasets  = File::Spec->catdir($cluster_shared_dir, 'solgs', 'tempfiles', 'datasets');

    my @solgs_dirs = ($analysis_log_dir, $solgs_lists, $solgs_datasets, $analysis_metadata_dir);
    foreach my $solgs_dir (@solgs_dirs) {
        make_path($solgs_dir, { mode => oct('0755') }) unless -d $solgs_dir;
    }

    $c->stash->{solgs_lists_dir} = $solgs_lists;
    $c->stash->{solgs_datasets_dir} = $solgs_datasets;
    $c->stash->{analysis_log_dir} = $analysis_log_dir;
    $c->stash->{analysis_metadata_dir} = $analysis_metadata_dir;

}



###
1;#
##
