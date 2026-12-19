package CXGN::BrAPI::v2::ObservationUnits;

use Moose;
use Data::Dumper;
use SGN::Model::Cvterm;
use CXGN::Trial;
use CXGN::Trait;
use CXGN::Trial::TrialLayoutSearch;
use CXGN::Trial::FieldMap;
use CXGN::Trial::AccessionChange;
use CXGN::BreederSearch;
use CXGN::BreedersToolbox::Projects;
use CXGN::People::Person;
use CXGN::BrAPI::Pagination;
use CXGN::BrAPI::JSONResponse;
use CXGN::BrAPI::v2::ExternalReferences;
use Try::Tiny;
use CXGN::List::Transform;
use Scalar::Util qw(looks_like_number);
use JSON;


extends 'CXGN::BrAPI::v2::Common';

sub search {
    my $self = shift;
    my $params = shift;
    my $c = shift;
    my $page_size = $self->page_size;
    my $page = $self->page;
    my $status = $self->status;
    my @data_files;
    my $result;
    my $total_count = 0;

    my ($data,$total_count, $page_size,$page,$status) = _search($self, $params,  $c);

    my %results = (data=>$data);
    my $pagination = CXGN::BrAPI::Pagination->pagination_response($total_count,$page_size,$page);
    return CXGN::BrAPI::JSONResponse->return_success(\%results, $pagination, \@data_files, $status, 'Observation Units search result constructed');
}


sub _search {
    my $self = shift;
	my $params = shift;
    my $c = shift;

    my $page_size = $self->page_size;
    my $page = $self->page;
    my $status = $self->status;
    my $total_count = 0;

    my $data_level = $params->{observationUnitLevelName} || ['all'];
    my $years_arrayref = $params->{seasonDbId} || ($params->{seasonDbIds} || ());
    my $location_ids_arrayref = $params->{locationDbId} || ($params->{locationDbIds} || ());
    my $accession_ids_arrayref = $params->{germplasmDbId} || ($params->{germplasmDbIds} || ());
    my $trait_list_arrayref = $params->{observationVariableName} || ($params->{observationVariableNames} || ());
    my $trait_ids_arrayref = $params->{observationVariableDbId} || ($params->{observationVariableDbIds} || ());
    my $program_ids_arrayref = $params->{programDbId} || ($params->{programDbIds} || ());
    my $folder_ids_arrayref = $params->{trialDbId} || ($params->{trialDbIds} || ());
    my $start_time = $params->{observationTimeStampRangeStart}->[0] || undef;
    my $end_time = $params->{observationTimeStampRangeEnd}->[0] || undef;
    my $observation_unit_db_id = $params->{observationUnitDbId} || ($params->{observationUnitDbIds} || ());
    my $observation_unit_names_list = $params->{observationUnitName} || ($params->{observationUnitNames} || ());
    my $include_observations = $params->{includeObservations} || "False";
    $include_observations = ref($include_observations) eq 'ARRAY' ? ${$include_observations}[0] : $include_observations;
    my $level_order_arrayref = $params->{observationUnitLevelOrder} || ($params->{observationUnitLevelOrders} || ());
    my $level_code_arrayref = $params->{observationUnitLevelCode} || ($params->{observationUnitLevelCodes} || ());
    my $levels_relation_arrayref = $params->{observationLevelRelationships} || ();
    my $levels_arrayref = $params->{observationLevels} || ();
    my $reference_ids_arrayref = $params->{externalReferenceId} || $params->{externalReferenceID} || ($params->{externalReferenceIds} || $params->{externalReferenceIDs} || ());
    my $reference_sources_arrayref = $params->{externalReferenceSource} || ($params->{externalReferenceSources} || ());

    my $study_ids_arrayref = $params->{studyDbId} || ($params->{studyDbIds} || ());

    my $phenotype_additional_info_type_id = SGN::Model::Cvterm->get_cvterm_row($self->bcs_schema, 'phenotype_additional_info', 'phenotype_property')->cvterm_id();
    my $external_references_type_id = SGN::Model::Cvterm->get_cvterm_row($self->bcs_schema, 'phenotype_external_references', 'phenotype_property')->cvterm_id();
    my $plot_geo_json_type_id = SGN::Model::Cvterm->get_cvterm_row($self->bcs_schema, 'plot_geo_json', 'stock_property')->cvterm_id();
    my $stock_additional_info_type_id = SGN::Model::Cvterm->get_cvterm_row($self->bcs_schema, 'stock_additional_info', 'stock_property')->cvterm_id();

    if ($levels_arrayref){
        $data_level = ();
        foreach ( @{$levels_arrayref} ){
            push @$level_code_arrayref, $_->{levelCode} if ($_->{levelCode});
            push @{$data_level}, $_->{levelName} if ($_->{levelName});
        }
        if (! $data_level) {
            $data_level = ['all'];
        }
    }
    my $main_production_site_url = $c->config->{main_production_site_url};

    my $lt = CXGN::List::Transform->new();

    if (!$trait_ids_arrayref && $trait_list_arrayref) {
        $trait_ids_arrayref = $lt->transform($self->bcs_schema, "traits_2_trait_ids", $trait_list_arrayref)->{transform};
    }

    my $limit = $page_size;
    my $offset = $page_size*$page;
    print STDERR "ObservationUnits call Checkpoint 1: ".DateTime->now()."\n";

    my $layout_search = CXGN::Trial::TrialLayoutSearch->new(
        {
            bcs_schema=>$self->bcs_schema,
            data_level=>$data_level->[0],
            trial_list=>$study_ids_arrayref,
            location_list=>$location_ids_arrayref,
            accession_list=>$accession_ids_arrayref,
            folder_list=>$folder_ids_arrayref,
            program_list=>$program_ids_arrayref,
            observation_unit_id_list=>$observation_unit_db_id,
            observation_unit_names_list=>$observation_unit_names_list,
            experiment_type=>'field_layout',
            include_observations=>  lc($include_observations) eq 'true' ? 1 : 0,
            xref_id_list=>$reference_ids_arrayref,
            xref_source_list=>$reference_sources_arrayref,
            order_by => $c->config->{brapi_ou_order_plot_num}
                ? q{NULLIF(regexp_replace(plot_number.value, '\D', '', 'g'), '')::numeric}
                : undef,
            limit=>$limit,
            offset=>$offset,
        }
    );
    my ($data,$observations_data) = $layout_search->search();
    print STDERR "ObservationUnits call Checkpoint 2: ".DateTime->now()."\n";
    #print STDERR Dumper $data;
    my $start_index = $page*$page_size;
    my $end_index = $page*$page_size + $page_size - 1;

    my @data_window;

    # Get the plot parents of the plants
    my @plant_ids;
    my %plant_parents;
    foreach my $obs_unit (@$data){
        if ($obs_unit->{obsunit_type_name} eq 'plant') {
            push @plant_ids, $obs_unit->{obsunit_stock_id};
        }
    }
    if (@plant_ids && scalar @plant_ids > 0) {
        %plant_parents = $self->_get_plants_plot_parent(\@plant_ids);
    }
    print STDERR "ObservationUnits call Checkpoint 3: ".DateTime->now()."\n";

    # One external-reference query for the whole page instead of one per unit. An empty id list
    # would drop the WHERE clause and read every stock's references, so it is skipped outright.
    my @page_stock_ids = map { $_->{obsunit_stock_id} } @$data;
    my $external_references_by_unit = @page_stock_ids
        ? CXGN::BrAPI::v2::ExternalReferences->new({
            bcs_schema => $self->bcs_schema,
            table_name => 'stock',
            table_id_key => 'stock_id',
            id => \@page_stock_ids
        })->search()
        : {};

    foreach my $obs_unit (@$data){

        ## Formatting observations
        my $brapi_observations = [];

        if( lc $include_observations eq 'true' && $observations_data) {
            my $observation_id = $obs_unit->{obsunit_stock_id};
            $brapi_observations = %{$observations_data}{$observation_id} ?  %{$observations_data}{$observation_id} : [];
        }

        ## Formatting treatments
        my @brapi_treatments;
        foreach my $treatment (@{$obs_unit->{treatments}}) {
            while (my ($treatment_id, $treatment_data) = each %$treatment) {
                push @brapi_treatments, {
                    factor   => $treatment_data->{name}."|".$treatment_id." | value = ".$treatment_data->{value},
                    modality => $treatment_data->{description},
                };
            }
        }

	my %numbers;

        my $entry_type = $obs_unit->{is_a_control} ? 'check' : 'test';
	$numbers{entry_type} = $entry_type;
	
        my $replicate = $obs_unit->{rep};
	$numbers{replicate} = $replicate;
	
        my $block = $obs_unit->{block};
	$numbers{block} = $block;
	
        my $plot;

        my $plant;

        my $tissue_sample;

        my $family_stock_id;

        my $family_name;
        my $additional_info = $obs_unit->{additional_info};

        ## Following code lines add observationUnitParent to additionalInfo, useful for BI
        if ($obs_unit->{obsunit_type_name} eq 'plant') {
            $plant = $obs_unit->{plant_number};

	    $numbers{plant} = $plant;

            if ($plant_parents{$obs_unit->{obsunit_stock_id}}) {
                my $plot_object = $plant_parents{$obs_unit->{obsunit_stock_id}};
                $plot = $plot_object->{plot_number};

		$numbers{plot} = $plot;

                $additional_info->{observationUnitParent} = $plot_object->{id};
            }
        } else {
            $plot = $obs_unit->{plot_number};
	    $numbers{plot} = $plot;
        }

        ## Format position coordinates
        my $level_name = $obs_unit->{obsunit_type_name};

	    # print STDERR "LEVEL NAME: ".Dumper(\%numbers);

        my $level_order = _order($level_name) + 0;

        my $level_code = $numbers{$level_name}; ###### eval "\$$level_name" || "";

        if ( $level_order_arrayref &&  ! grep { $_ eq $level_order } @{$level_order_arrayref}  ) { next; }
        if ( $level_code_arrayref &&  ! grep { $_ eq $level_code } @{$level_code_arrayref}  ) { next; }

        my @observationLevelRelationships;
        if ($replicate) {
            push @observationLevelRelationships, {
                levelCode => $replicate,
                levelName => "rep",
                levelOrder => _order("rep"),
            };
        }
        if ($block) {
            push @observationLevelRelationships, {
                levelCode => $block,
                levelName => "block",
                levelOrder => _order("block"),
            }
        }
        if ($plot) {
            push @observationLevelRelationships, {
                levelCode => qq|$plot|,
                levelName => "plot",
                levelOrder => _order("plot"),
            }
        }
        if ($plant) {
            push @observationLevelRelationships, {
                levelCode => $plant,
                levelName => "plant",
                levelOrder => _order("plant"),
            }
        }
        if ($tissue_sample) {
            push @observationLevelRelationships, {
                levelCode => $tissue_sample,
                levelName => "tissue_sample",
                levelOrder => _order("tissue_sample"),
            }
        }

        my %observationUnitPosition = (
            entryType => $entry_type,
            geoCoordinates => $obs_unit->{plot_geo_json},
            positionCoordinateX => $obs_unit->{col_number} ? $obs_unit->{col_number} + 0 : undef,
            positionCoordinateXType => 'GRID_COL',
            positionCoordinateY => $obs_unit->{row_number} ? $obs_unit->{row_number} + 0 : undef,
            positionCoordinateYType => 'GRID_ROW',
            observationLevel =>  {
                levelName => $level_name,
                levelOrder => $level_order,
                levelCode => $level_code,
            },
            observationLevelRelationships => \@observationLevelRelationships,
        );

        my $brapi_observationUnitPosition = decode_json(encode_json \%observationUnitPosition);

        #Get external references, already fetched for the whole page above
        my $formatted_external_references = $external_references_by_unit->{$obs_unit->{obsunit_stock_id}} || [];

        if ($obs_unit->{family_stock_id}) {
            $additional_info->{familyDbId} = qq|$obs_unit->{family_stock_id}|;
            $additional_info->{familyName} = $obs_unit->{family_uniquename};
        }

        ## Get intercropping accessions
        if ($obs_unit->{intercrop_stocks}) {
            my @intercrop;
            foreach my $i (@{$obs_unit->{intercrop_stocks}}) {
                push(@intercrop, { germplasmDbId => $i->{id}, germplasmName => $i->{name} });
            }
            $additional_info->{intercropGermplasm} = \@intercrop if scalar(@intercrop) > 0;
        }

        push @data_window, {
            externalReferences => $formatted_external_references,
            additionalInfo => $additional_info,
            germplasmDbId => $obs_unit->{germplasm_stock_id} ? qq|$obs_unit->{germplasm_stock_id}| : undef,
            germplasmName => $obs_unit->{germplasm_uniquename} ? qq|$obs_unit->{germplasm_uniquename}| : undef,
            crossDbId => $obs_unit->{cross_stock_id} ? qq|$obs_unit->{cross_stock_id}| : undef,
            crossName => $obs_unit->{cross_uniquename} ? qq|$obs_unit->{cross_uniquename}| : undef,
            locationDbId => qq|$obs_unit->{location_id}|,
            locationName => $obs_unit->{location_name},
            observationUnitDbId => qq|$obs_unit->{obsunit_stock_id}|,
            observations => $brapi_observations,
            observationUnitName => $obs_unit->{obsunit_uniquename},
            observationUnitPosition => $brapi_observationUnitPosition,
            observationUnitPUI => $main_production_site_url . "/stock/" . $obs_unit->{obsunit_stock_id} . "/view",
            programName => $obs_unit->{breeding_program_name},
            programDbId => qq|$obs_unit->{breeding_program_id}|,
            seedLotDbId => $obs_unit->{seedlot_id} ? qq|$obs_unit->{seedlot_id}| : undef,
            seedLotName => $obs_unit->{seedlot_name} ? qq|$obs_unit->{seedlot_name}| : undef,
            studyDbId => qq|$obs_unit->{trial_id}|,
            studyName => $obs_unit->{trial_name},
            plotImageDbIds => $obs_unit->{image_ids},
            treatments => \@brapi_treatments,
            trialDbId => $obs_unit->{folder_id} ? qq|$obs_unit->{folder_id}| : qq|$obs_unit->{trial_id}|,
            trialName => $obs_unit->{folder_name} ? $obs_unit->{folder_name} : $obs_unit->{trial_name},
        };
        $total_count = $obs_unit->{full_count};

    }
    print STDERR "ObservationUnits call Checkpoint 4: ".DateTime->now()."\n";
    my $results = (data=>\@data_window);

    return ($results,$total_count, $page_size,$page,$status);
}

sub _get_plants_plot_parent {
    my $self = shift;
    my $plant_id_array = shift;
    my $schema = $self->bcs_schema;

    my $plant_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'plant_of', 'stock_relationship')->cvterm_id();
    my $plot_number_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'plot number', 'stock_property')->cvterm_id();
    my $plant_ids_string = join ',', @{$plant_id_array};
    my $select = "select stock.stock_id, stock_relationship.subject_id, stockprop.value from stock join stock_relationship on stock.stock_id = stock_relationship.object_id join stockprop on stock_relationship.subject_id = stockprop.stock_id where stockprop.type_id = $plot_number_cvterm_id and stock_relationship.type_id = $plant_cvterm_id and stock.stock_id in ($plant_ids_string);";
    my $h = $schema->storage->dbh()->prepare($select);
    $h->execute();

    my %plant_hash;
    while (my ($plant_id, $plot_id, $plot_number) = $h->fetchrow_array()) {
        $plant_hash{$plant_id} = { id => $plot_id, plot_number => $plot_number };
    }

    return %plant_hash;
}

sub detail {
    my $self = shift;
    my $observation_unit_db_id = shift;
    my $c = shift;

    my $search_params = {
        observationUnitDbIds => [ $observation_unit_db_id ],
        includeObservations  => 'true'
    };

    my @data_files;
    my ($data,$total_count, $page_size,$page,$status) = _search($self, $search_params,  $c);
    my $results = $data->[0];
    my $pagination = CXGN::BrAPI::Pagination->pagination_response($total_count,$page_size,$page);
    return CXGN::BrAPI::JSONResponse->return_success($results, $pagination, \@data_files, $status, 'Observation Units search result constructed');
}

sub observationunits_update {
    my ($self, $data, $c, $user_id) = @_;

    my (%refresh, $error_response);
    try {
        $self->bcs_schema->txn_do(sub {
            %refresh = ();
            $error_response = $self->_apply_observation_unit_updates($data, $user_id, \%refresh);
            die "Observation unit update rejected\n" if $error_response;
        });
    } catch {
        if (!$error_response) {
            print STDERR "Updating observation units failed: $_\n";
            $error_response = CXGN::BrAPI::JSONResponse->return_error(
                $self->status, 'The observation unit updates could not be saved.', 500);
        }
    };
    return $error_response if $error_response;

    # The refresh uses a separate database connection and must see committed changes.
    if (%refresh) {
        my @trials = sort { $a <=> $b } keys %refresh;
        my $matviews = grep($_ eq 'fullview', values %refresh) ? 'fullview' : 'phenotypes';
        try {
            my $bs = CXGN::BreederSearch->new({ dbh => $c->dbc->dbh(), dbname => $c->config->{dbname} });
            $bs->refresh_matviews($c->config->{dbhost}, $c->config->{dbname}, $c->config->{dbuser}, $c->config->{dbpass}, $matviews, 'concurrent', $c->config->{basepath});
        } catch {
            print STDERR "Could not refresh views after updating observation units: $_\n";
        };
        try {
            $c->controller('solGS::clearCache')->clear_cached_analyses_result($c, { trials => \@trials });
        } catch {
            print STDERR "Could not clear cached analyses after updating observation units: $_\n";
        };
    }

    return $self->search({ observationUnitDbIds => [map { $_->{observationUnitDbId} } @$data] }, $c);
}

sub _apply_observation_unit_updates {
    my ($self, $data, $user_id, $refresh) = @_;

    my $schema = $self->bcs_schema;
    my $plot_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($self->bcs_schema, 'plot', 'stock_type')->cvterm_id();
    my $plant_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($self->bcs_schema, 'plant', 'stock_type')->cvterm_id();
    my $stock_geo_json_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'plot_geo_json', 'stock_property');
    my $plot_number_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'plot number', 'stock_property');
    my $plant_number_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'plant_index_number', 'stock_property');
    my $block_number_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'block', 'stock_property');
    my $is_a_control_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'is a control', 'stock_property');
    my $rep_number_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'replicate', 'stock_property');
    my $range_number_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'range', 'stock_property');
    my $row_number_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'row_number', 'stock_property');
    my $col_number_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'col_number', 'stock_property');
    my $additional_info_cvterm = SGN::Model::Cvterm->get_cvterm_row($schema, 'stock_additional_info', 'stock_property');

    # the units whose germplasm, replicate or check mark a change of germplasm in this request
    # set (see _change_plot); the values sent for them are the ones from before the change
    my %set_by_change = ( germplasm => {}, replicate => {}, check => {} );

    my %stock_type_of;
    my %new_plot_numbers;  # plot id => the plot number sent, when it is not the stored one
    my %layout_units;      # units whose number or position in the trial layout this request sets
    my %accession_change;  # trial id => CXGN::Trial::AccessionChange, to find the plants, subplots and tissue samples of plots
    my $copy_h = $schema->storage->dbh->prepare("UPDATE stockprop SET value = ? WHERE stock_id = ANY(?) AND type_id = ?");
    foreach my $params (@$data) {
        my $id = $params->{observationUnitDbId};
        my $position = $params->{observationUnitPosition};
        my $level = ref($position) eq 'HASH' && ref($position->{observationLevel}) eq 'HASH'
            ? $position->{observationLevel}->{levelName} // '' : '';
        my $stock = defined($id) && $id =~ /\A[0-9]+\z/
            ? $schema->resultset('Stock::Stock')->find({ stock_id => $id }) : undef;
        if (!$stock || ($stock->type_id != $plot_cvterm_id && $stock->type_id != $plant_cvterm_id)
            || ($level ne 'plot' && $level ne 'plant' && $level ne 'tissue_sample')) {
            return CXGN::BrAPI::JSONResponse->return_error($self->status,
                "Only 'plot', 'plant' or 'tissue_sample' allowed for observation level and observationUnitDbId.", 400);
        }
        $stock_type_of{$id} = $stock->type_id;
    }
    # A plot update can also change its plants. Apply plots first, so a plant's
    # payload is checked against the same parent change regardless of JSON key order.
    my @ordered = sort {
        ($stock_type_of{$b->{observationUnitDbId}} == $plot_cvterm_id)
            <=> ($stock_type_of{$a->{observationUnitDbId}} == $plot_cvterm_id)
        || $a->{observationUnitDbId} <=> $b->{observationUnitDbId}
    } @$data;
    foreach my $params (@ordered) {
        my $observation_unit_db_id = $params->{observationUnitDbId} ? $params->{observationUnitDbId} : undef;
        my $data_level = $params->{observationUnitLevelName}->[0] || 'all';
        my $years_arrayref = $params->{seasonDbId} ? $params->{seasonDbId} : undef;
        my $location_ids_arrayref = $params->{locationDbId} ? $params->{locationDbId} : undef;
        my $study_ids_arrayref = $params->{studyDbId} ? $params->{studyDbId} : undef;
        my $accession_id = $params->{germplasmDbId} ? $params->{germplasmDbId} : undef;
        my $accession_name = $params->{germplasmName} ? $params->{germplasmName}: undef;
        my $trait_list_arrayref = $params->{observationVariableDbId} ? $params->{observationVariableDbId} : undef;
        my $program_ids_arrayref = $params->{programDbId} ? $params->{programDbId} : undef;
        my $folder_ids_arrayref = $params->{trialDbId} ? $params->{trialDbId} : undef;
        my $observationUnit_name = $params->{observationUnitName} ? $params->{observationUnitName} : undef;
        my $observationUnit_position_arrayref = $params->{observationUnitPosition} ? $params->{observationUnitPosition} : undef;
        my $observationUnit_x_ref = $params->{externalReferences} ? $params->{externalReferences} : undef;
        my $seedlot_id = $params->{seedLotDbId} || ""; #not implemented yet
        #my $treatments = $params->{treatments} || ""; #not implemented yet

        my $row_number = $params->{observationUnitPosition}->{positionCoordinateY} ? $params->{observationUnitPosition}->{positionCoordinateY} : undef;
        my $col_number = $params->{observationUnitPosition}->{positionCoordinateX} ? $params->{observationUnitPosition}->{positionCoordinateX} : undef;
        my $plot_geo_json = $params->{observationUnitPosition}->{geoCoordinates} ? $params->{observationUnitPosition}->{geoCoordinates} : undef;
        my $level_relations = $params->{observationUnitPosition}->{observationLevelRelationships} ? $params->{observationUnitPosition}->{observationLevelRelationships} : undef;
        my $level_name = $params->{observationUnitPosition}->{observationLevel}->{levelName} || undef;
        my $level_number = $params->{observationUnitPosition}->{observationLevel}->{levelCode} ? $params->{observationUnitPosition}->{observationLevel}->{levelCode} : undef;
        my $raw_additional_info = $params->{additionalInfo} || {};

        my $entry_type = $params->{observationUnitPosition}->{entryType} ? $params->{observationUnitPosition}->{entryType} : undef;
        my $is_a_control = $raw_additional_info->{control} ? $raw_additional_info->{control} : undef;

        # BrAPI entryType overrides additionalinfo.control
        if ($entry_type) {
            $is_a_control = uc($entry_type) eq 'CHECK' ? 1 : 0;
        }

        my $range_number = $raw_additional_info->{range} ? $raw_additional_info->{range} : undef;
        my %specific_keys = map { $_ => 1 } ("observationUnitParent","control","range");
        my %additional_info;
        my $block_number;
        my $rep_number;

        foreach (@$level_relations){
            if($_->{levelName} eq 'block'){
                $block_number = $_->{levelCode} ? $_->{levelCode} : undef;
            }
            if($_->{levelName} eq 'rep'){
                $rep_number = $_->{levelCode} ? $_->{levelCode} : undef;
                $_->{levelName} = 'rep';
            }
        }
        if (defined $raw_additional_info) {
            foreach my $key (keys %$raw_additional_info) {
                if (!exists($specific_keys{$key})) {
                    $additional_info{$key} = $raw_additional_info->{$key};
                }
            }
        }

        my $stock_type = $stock_type_of{$observation_unit_db_id};

        #Update: accession
        # if (! defined $accession_id && ! defined $accession_name) {
        #     return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Either germplasmDbId or germplasmName is required.'), 400);
        # }
        # my $germplasm_search_result = $self->_get_existing_germplasm($schema, $accession_id, $accession_name);
        # if ($germplasm_search_result->{error}) {
        #     return $germplasm_search_result->{error};
        # } else {
        #     $accession_name = $germplasm_search_result->{name};
        # }


        # a plant, subplot or tissue sample of a plot changed in this request already has the new
        # germplasm; the germplasm sent for it is the old one of its plot
        my $moved_from = $set_by_change{germplasm}->{$observation_unit_db_id};
        if(defined $accession_id && !(defined($moved_from) && $accession_id eq $moved_from)){
            # Speed can be improved here by adding a simple query
            my $layout_accession_search = CXGN::Trial::TrialLayoutSearch->new(
            {
                bcs_schema=>$schema,
                data_level=>'all',
                observation_unit_id_list=>[$observation_unit_db_id],
                # experiment_type=>'field_layout',
                include_observations=>1,
            });

            my ($data_accession,$data_accession_observations) = $layout_accession_search->search();
            my $old_accession;
            my $old_accession_id;

            foreach my $obs_unit (@$data_accession){
                $old_accession = $obs_unit->{germplasm_uniquename};
                $old_accession_id = $obs_unit->{germplasm_stock_id};
            }

            if($accession_id ne $old_accession_id){
                if (! defined $accession_id && ! defined $accession_name) {
                    return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Either germplasmDbId or germplasmName is required.'), 400);
                }
                my $germplasm_search_result = $self->_get_existing_germplasm($schema, $accession_id, $accession_name);
                if ($germplasm_search_result->{error}) {
                    return $germplasm_search_result->{error};
                } else {
                    $accession_name = $germplasm_search_result->{name};
                }

                #update accession
                if ($old_accession && $accession_id && $old_accession_id ne $accession_id) {
                    if ($stock_type ne $plot_cvterm_id) {
                        return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('The germplasm can only be changed for plots.'), 400);
                    }
                    # a trial with phenotypes or seedlots keeps its germplasm here, also for a curator
                    my $error_response = $self->_change_plot($user_id, { plot_id => $observation_unit_db_id, new_stock_id => $accession_id }, \%set_by_change, $refresh);
                    return $error_response if $error_response;
                }
            }
        }

        #Update: geo coordinates
        my $geo_coordinates = $observationUnit_position_arrayref->{geoCoordinates} || undef;
        if($geo_coordinates) {

            my $geno_json_string = encode_json $geo_coordinates;

            #sub upload coordinates
            my $upload_plot_gps_txn = sub {

                my $plots_rs = $schema->resultset("Stock::Stock")->search({stock_id => {-in=>$observation_unit_db_id}});

                while (my $plot=$plots_rs->next){
                    my $previous_plot_gps_rs = $schema->resultset("Stock::Stockprop")->search({stock_id=>$plot->stock_id, type_id=>$stock_geo_json_cvterm->cvterm_id});
                    $previous_plot_gps_rs->delete_all();
                    $plot->create_stockprops({$stock_geo_json_cvterm->name() => $geno_json_string});
                }
            };

            eval {
                $schema->txn_do($upload_plot_gps_txn);
            };
            if ($@) {
                return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('An error condition occurred, was not able to upload trial plot GPS coordinates. ($@)'));
            }
        }

        # the stored plot number, block and replicate of a plot, to see what this request changes
        my %old_value = $stock_type == $plot_cvterm_id ? (map { $_->type_id => $_->value } $schema->resultset("Stock::Stockprop")->search({ stock_id => $observation_unit_db_id,
            type_id => [ map { $_->cvterm_id } $plot_number_cvterm, $block_number_cvterm, $rep_number_cvterm ] })->all) : ();

        #update stockprops
        if ($level_number){
            if ($level_name eq 'plot'){
                $new_plot_numbers{$observation_unit_db_id} = $level_number if $stock_type == $plot_cvterm_id && ($old_value{$plot_number_cvterm->cvterm_id} // '') ne $level_number;
                $schema->resultset("Stock::Stockprop")->update_or_create({ type_id=>$plot_number_cvterm->cvterm_id, stock_id=>$observation_unit_db_id, rank=>0, value=>$level_number }, { key=>'stockprop_c1' });
            }
            if ($level_name eq 'plant'){ $schema->resultset("Stock::Stockprop")->update_or_create({ type_id=>$plant_number_cvterm->cvterm_id, stock_id=>$observation_unit_db_id, rank=>0, value=>$level_number }, { key=>'stockprop_c1' }); }
        }
        if ($block_number){ $schema->resultset("Stock::Stockprop")->update_or_create({ type_id=>$block_number_cvterm->cvterm_id, stock_id=>$observation_unit_db_id, rank=>0, value=>$block_number },{ key=>'stockprop_c1' }); }
        # a change of germplasm in this request set the check mark and numbered the replicates again,
        # also of other units of the trial; the check mark and the replicate sent for them are the old ones
        if ($is_a_control && !$set_by_change{check}->{$observation_unit_db_id}){ $schema->resultset("Stock::Stockprop")->update_or_create({ type_id=>$is_a_control_cvterm->cvterm_id, stock_id=>$observation_unit_db_id, rank=>0, value=>$is_a_control },{ key=>'stockprop_c1' }); }
        if ($rep_number && !$set_by_change{replicate}->{$observation_unit_db_id}){ $schema->resultset("Stock::Stockprop")->update_or_create({ type_id=>$rep_number_cvterm->cvterm_id, stock_id=>$observation_unit_db_id, rank=>0, value=>$rep_number },{ key=>'stockprop_c1' }); }
        if ($range_number){ $schema->resultset("Stock::Stockprop")->update_or_create({ type_id=>$range_number_cvterm->cvterm_id, stock_id=>$observation_unit_db_id, rank=>0, value=>$range_number },{ key=>'stockprop_c1' }); }
        if ($row_number){ $schema->resultset("Stock::Stockprop")->update_or_create({ type_id=>$row_number_cvterm->cvterm_id, stock_id=>$observation_unit_db_id, rank=>0, value=>$row_number },{ key=>'stockprop_c1' }); }
        if ($col_number){ $schema->resultset("Stock::Stockprop")->update_or_create({ type_id=>$col_number_cvterm->cvterm_id, stock_id=>$observation_unit_db_id, rank=>0, value=>$col_number },{ key=>'stockprop_c1' }); }
        $layout_units{$observation_unit_db_id} = 1 if $level_number || $geo_coordinates || $block_number || $is_a_control || $rep_number || $range_number || $row_number || $col_number;

        # the plants, subplots and tissue samples of a plot have a copy of its plot number, block and replicate
        my %sent = ( $plot_number_cvterm->cvterm_id => $level_name eq 'plot' ? $level_number : undef, $block_number_cvterm->cvterm_id => $block_number,
            $rep_number_cvterm->cvterm_id => $set_by_change{replicate}->{$observation_unit_db_id} ? undef : $rep_number );
        my @changed = grep { $sent{$_} && ($old_value{$_} // '') ne $sent{$_} } ($stock_type == $plot_cvterm_id ? keys %sent : ());
        my $trial_id = @changed ? CXGN::Trial::AccessionChange->field_trial_of_plot($schema, $observation_unit_db_id) : undef;
        if ($trial_id) {
            my $children = ($accession_change{$trial_id} //= CXGN::Trial::AccessionChange->new({ schema => $schema, trial_id => $trial_id }))->_children([ $observation_unit_db_id ]);
            my @child_ids = map { $_->{stock_id} } @{ $children->{$observation_unit_db_id}->{in_trial} || [] };
            if (@child_ids) { $copy_h->execute($sent{$_}, \@child_ids, $_) for @changed; }
            $refresh->{$trial_id} ||= 'phenotypes';
        }
        if (%additional_info){ $schema->resultset("Stock::Stockprop")->update_or_create({ type_id=>$additional_info_cvterm->cvterm_id, stock_id=>$observation_unit_db_id, rank=>0, value=>encode_json \%additional_info },{ key=>'stockprop_c1' }); }

        #store/update external references
        if ($observationUnit_x_ref){
            my $references = CXGN::BrAPI::v2::ExternalReferences->new({
                bcs_schema => $self->bcs_schema,
                table_name => 'stock',
                table_id_key => 'stock_id',
                external_references => $observationUnit_x_ref,
                id => $observation_unit_db_id
            });
            my $reference_result = $references->store();
        }
    }

    # The trial layout is keyed by plot number, so a plot number used by two plots of a trial drops
    # one of them from the layout. Checked after all updates, so plots of a request can swap numbers.
    my $field_layout_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'field_layout', 'experiment_type')->cvterm_id();
    my $same_number = $schema->storage->dbh->prepare("SELECT other.uniquename FROM stockprop
        JOIN stock other ON other.stock_id = stockprop.stock_id AND other.type_id = ?
        JOIN nd_experiment_stock nes ON nes.stock_id = other.stock_id
        JOIN nd_experiment ne ON ne.nd_experiment_id = nes.nd_experiment_id AND ne.type_id = ?
        JOIN nd_experiment_project nep ON nep.nd_experiment_id = ne.nd_experiment_id AND nep.project_id = ?
        WHERE stockprop.type_id = ? AND stockprop.value = ? AND other.stock_id <> ? LIMIT 1");
    foreach my $plot_id (sort { $a <=> $b } keys %new_plot_numbers) {
        my $trial_id = CXGN::Trial::AccessionChange->field_trial_of_plot($schema, $plot_id) or next;
        $same_number->execute($plot_cvterm_id, $field_layout_cvterm_id, $trial_id, $plot_number_cvterm->cvterm_id, $new_plot_numbers{$plot_id}, $plot_id);
        my ($other_plot) = $same_number->fetchrow_array();
        $same_number->finish();
        if ($other_plot) {
            return CXGN::BrAPI::JSONResponse->return_error($self->status, "Plot number '$new_plot_numbers{$plot_id}' already exists in the database for that study (plot $other_plot). Plot number must be unique.", 422);
        }
    }

    # The layout positions and numbers sent are in the cached layout of the trial
    my %trials = map { (CXGN::Trial::AccessionChange->field_trial_of_plot($schema, $_) // 0) => 1 } keys %layout_units;
    foreach my $trial_id (sort { $a <=> $b } grep { $_ } keys %trials) {
        CXGN::Trial::TrialLayout->new({ schema => $schema, trial_id => $trial_id, experiment_type => 'field_layout' })->generate_and_cache_layout();
    }

    return;
}

# Changes one plot through CXGN::Trial::AccessionChange, with the rules of the
# trial page: a curator, or a submitter of the trial's breeding program; plots
# with phenotypes or with samples in other trials only by a curator. Once the
# trial has phenotypes or seedlots this endpoint refuses the change.
# Returns an error response, or undef when the change
# was made or there was nothing to change. $set_by_change, when given, gets the
# units whose replicate ({replicate}) or check mark ({check}) the change set: the
# changed plot, the plots numbered again, and their plants, subplots and tissue
# samples in the trial; and the old germplasm of the plants, subplots and tissue
# samples that got the new one with their plot ({germplasm}).
sub _change_plot {
    my ($self, $user_id, $change, $set_by_change, $refresh) = @_;
    my $schema = $self->bcs_schema;

    my $trial_id = CXGN::Trial::AccessionChange->field_trial_of_plot($schema, $change->{plot_id});
    if (!$trial_id) {
        return CXGN::BrAPI::JSONResponse->return_error($self->status, 'The plot is not part of a field trial.', 400);
    }
    my %roles = $user_id ? (map { $_ => 1 } CXGN::People::Person->new($schema->storage->dbh(), $user_id)->get_roles()) : ();
    my $accession_change = CXGN::Trial::AccessionChange->new({ schema => $schema, trial_id => $trial_id });
    my $options = { rename_plots => 'none', curator => $roles{curator} ? 1 : 0 };
    my $plan = $accession_change->plan([ $change ], $options);
    if (@{$plan->{errors}}) {
        return CXGN::BrAPI::JSONResponse->return_error($self->status, join(' ', @{$plan->{errors}}), 400);
    }
    if (!@{$plan->{changes}}) {
        return;
    }

    if (!$user_id) {
        return CXGN::BrAPI::JSONResponse->return_error($self->status, 'You must be logged in to change a plot.', 401);
    }
    if (!$roles{curator}) {
        my $programs = CXGN::BreedersToolbox::Projects->new({ schema => $schema })->get_breeding_programs_by_trial($trial_id);
        my $program_name = $programs->[0] ? $programs->[0]->[1] : undef;
        if (!$roles{submitter} || !defined($program_name) || !$roles{$program_name}) {
            return CXGN::BrAPI::JSONResponse->return_error($self->status, "You need to be either a curator, or a submitter associated with breeding program ".($program_name // '')." to change this trial.", 403);
        }
    }
    my $precheck_error = CXGN::Trial::FieldMap->new({ bcs_schema => $schema, trial_id => $trial_id, experiment_type => 'field_layout' })->update_fieldmap_precheck();
    if ($precheck_error) {
        return CXGN::BrAPI::JSONResponse->return_error($self->status, $precheck_error, 403);
    }

    my $error;
    try {
        $plan = $accession_change->apply([ $change ], $options);
    } catch {
        $error = $_;
    };
    if ($error) {
        print STDERR "Changing plot $change->{plot_id} failed: $error\n";
        $error =~ s/\s+at \/\S+ line \d+\.?//g;
        $error =~ s/\s+$//;
        return CXGN::BrAPI::JSONResponse->return_error($self->status, "Nothing was changed: $error", 400);
    }
    if ($set_by_change) {
        my $with_children = sub {
            return map { my $unit_id = $_; ($unit_id, map { $_->{stock_id} } @{ $plan->{_children}->{$unit_id}->{in_trial} || [] }) } @_;
        };
        my @changed = map { $_->{plot_id} } @{$plan->{changes}};
        $set_by_change->{replicate}->{$_} = 1 for $with_children->(@changed, map { $_->{plot_id} } @{$plan->{replicates}});
        $set_by_change->{check}->{$_} = 1 for $with_children->(@changed);
        foreach my $change (@{$plan->{changes}}) {
            my $children = $plan->{_children}->{ $change->{plot_id} } || {};
            $set_by_change->{germplasm}->{ $_->{stock_id} } = $change->{old_stock_id}
                for map { @{ $children->{$_} || [] } } qw(in_trial external);
        }
    }

    $refresh->{$trial_id} ||= 'phenotypes';
    $refresh->{$trial_id} = 'fullview' if @{ $plan->{external_samples} || [] };
    return;
}

sub _get_existing_germplasm {
    my $self = shift;
    my $schema = shift;
    my $accession_id = shift;
    my $accession_name = shift;

    if (!looks_like_number($accession_id)) {
        return {error => CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Verify Germplasm Id.'), 404)};
    }

    # Get the germplasm name from germplasmDbId. Check if a germplasm name passed exists
    my $rs = $schema->resultset("Stock::Stock")->search({stock_id=>$accession_id});
    if ($rs->count() eq 0 && ! defined $accession_name){
        return {error => CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Germplasm with that id does not exist.'), 404)};
    } elsif ($rs->count() > 0) {
        my $stock = $rs->first;
        $accession_name = $stock->uniquename();
    } else {
        # Check that a germplasm exists with that name
        my $rs = $schema->resultset("Stock::Stock")->search({uniquename=>$accession_name});
        if ($rs->count() eq 0) {
            return {error => CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Germplasm with that name does not exist.'), 404)};
        }
    }

    return {name => $accession_name};
}

# Returns true if the stock is linked to the study through any nd_experiment
sub _stock_in_study {
    my ($self, $schema, $stock_id, $study_id) = @_;
    return $schema->resultset("NaturalDiversity::NdExperimentStock")->search(
        { 'me.stock_id' => $stock_id, 'nd_experiment_projects.project_id' => $study_id },
        { join => { 'nd_experiment' => 'nd_experiment_projects' } }
    )->count() > 0;
}

# Returns the uniquename of the accession, cross or family_name linked to a plot, subplot or plant
sub _get_parent_accession_name {
    my ($self, $schema, $parent_id) = @_;
    my @relationship_type_ids = map { SGN::Model::Cvterm->get_cvterm_row($schema, $_, 'stock_relationship')->cvterm_id() } ('plot_of', 'subplot_of', 'plant_of');
    my @germplasm_type_ids = map { SGN::Model::Cvterm->get_cvterm_row($schema, $_, 'stock_type')->cvterm_id() } ('accession', 'cross', 'family_name');
    my $rs = $schema->resultset("Stock::StockRelationship")->search(
        { 'me.subject_id' => $parent_id, 'me.type_id' => \@relationship_type_ids, 'object.type_id' => \@germplasm_type_ids },
        { join => 'object', '+select' => ['object.uniquename'], '+as' => ['germplasm_name'] }
    );
    return if $rs->count() != 1;
    return $rs->first->get_column('germplasm_name');
}

# Checks the plants and tissue samples of a store request for the errors that save_plant_entries and
# save_tissue_sample_entries would raise. Returns { error, errorCode } on the first problem found, otherwise undef.
sub _validate_new_plants_and_tissue_samples {
    my ($self, $study_plots, $study_plants, $study_tissue_samples, $child_details) = @_;
    my $schema = $self->bcs_schema;

    # Names must be unique within the request, including the names of new plots
    my %request_name_count;
    foreach my $plots (values %$study_plots) {
        $request_name_count{$_->{plot_name}}++ for grep { defined $_->{plot_name} } values %$plots;
    }
    foreach my $plots (values %$study_plants) {
        $request_name_count{$_}++ for map { @{$_->{plant_names}} } values %$plots;
    }
    foreach my $samples (values %$study_tissue_samples) {
        $request_name_count{$_}++ for keys %$samples;
    }

    my @child_names = (
        (map { map { @{$_->{plant_names}} } values %$_ } values %$study_plants),
        (map { keys %$_ } values %$study_tissue_samples)
    );
    return if !@child_names;

    foreach my $name (@child_names) {
        if (!defined $name || $name eq '') {
            return { error => 'observationUnitName is required for plant and tissue_sample observation units.', errorCode => 400 };
        }
        if ($request_name_count{$name} > 1) {
            return { error => "Observation unit name '$name' is duplicated in the data sent. Observation unit names must be unique.", errorCode => 422 };
        }
    }

    # Names must not already exist in the database
    my @existing = $schema->resultset("Stock::Stock")->search({ uniquename => { -in => \@child_names } }, { columns => ['uniquename'] })->get_column('uniquename')->all();
    if (@existing) {
        return { error => sprintf('Observation unit name(s) already exist: %s', join(', ', sort @existing)), errorCode => 409 };
    }

    my $field_layout_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'field_layout', 'experiment_type')->cvterm_id();

    # Tissue samples must have a plot, subplot or plant parent in the study's field layout
    if (%$study_tissue_samples) {
        my %parent_type_ids = map { SGN::Model::Cvterm->get_cvterm_row($schema, $_, 'stock_type')->cvterm_id() => 1 } ('plot', 'subplot', 'plant');
        foreach my $study_id (keys %$study_tissue_samples) {
            foreach my $sample_name (keys %{$study_tissue_samples->{$study_id}}) {
                my $parent_id = $study_tissue_samples->{$study_id}{$sample_name}{parent_stock_id};
                my $parent_row = $schema->resultset("Stock::Stock")->find({ stock_id => $parent_id });
                if (!$parent_type_ids{$parent_row->type_id()}) {
                    return { error => sprintf('The parent of tissue sample %s must be a plot, subplot or plant; %s is not.', $sample_name, $parent_row->uniquename()), errorCode => 400 };
                }
                my $in_field_layout = $schema->resultset("NaturalDiversity::NdExperimentStock")->search(
                    { 'me.stock_id' => $parent_id, 'nd_experiment.type_id' => $field_layout_cvterm_id, 'nd_experiment_projects.project_id' => $study_id },
                    { join => { 'nd_experiment' => 'nd_experiment_projects' } }
                )->count();
                if (!$in_field_layout) {
                    return { error => sprintf('The parent %s of tissue sample %s is not part of the field layout of study %s.', $parent_row->uniquename(), $sample_name, $study_id), errorCode => 400 };
                }
            }
        }
    }

    # A new plant's coordinates must not be occupied by an existing plant of the same plot
    my $plant_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'plant', 'stock_type')->cvterm_id();
    my $plant_of_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'plant_of', 'stock_relationship')->cvterm_id();
    my $row_number_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'row_number', 'stock_property')->cvterm_id();
    my $col_number_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'col_number', 'stock_property')->cvterm_id();
    foreach my $study_id (keys %$study_plants) {
        foreach my $plot_id (keys %{$study_plants->{$study_id}}) {
            my $plot_entry = $study_plants->{$study_id}{$plot_id};
            my @plants_with_coords = grep {
                my $props = $child_details->{$study_id}{$_}{stockprops};
                $props->{row_number} && $props->{col_number};
            } @{$plot_entry->{plant_names}};
            next if !@plants_with_coords;

            my $existing_plants = $schema->resultset("Stock::StockRelationship")->search(
                { 'me.subject_id' => $plot_id, 'me.type_id' => $plant_of_cvterm_id, 'object.type_id' => $plant_type_id },
                { join => 'object' }
            );
            my %occupied;
            while (my $rel = $existing_plants->next()) {
                my %coords = map { $_->type_id() => $_->value() } $schema->resultset("Stock::Stockprop")->search({ stock_id => $rel->object_id(), type_id => [$row_number_cvterm_id, $col_number_cvterm_id] })->all();
                if (defined $coords{$row_number_cvterm_id} && defined $coords{$col_number_cvterm_id}) {
                    $occupied{"$coords{$row_number_cvterm_id},$coords{$col_number_cvterm_id}"} = 1;
                }
            }
            foreach my $plant_name (@plants_with_coords) {
                my $props = $child_details->{$study_id}{$plant_name}{stockprops};
                my $coord = "$props->{row_number},$props->{col_number}";
                if ($occupied{$coord}) {
                    return { error => sprintf('Plant %s cannot be placed at row,col %s of plot %s: that position is occupied by an existing plant.', $plant_name, $coord, $plot_entry->{plot_name}), errorCode => 409 };
                }
            }
        }
    }

    return;
}

sub observationunits_store {
    my $self = shift;
    my $data = shift;
    my $c = shift;
    my $user_id = shift;

    my $schema = $self->bcs_schema;
    my $dbh = $self->bcs_schema()->storage()->dbh();
    my $person = CXGN::People::Person->new($dbh, $user_id);
    my $user_name = $person->get_username;

    my %study_plots;
    my %seen_plot_numbers;
    # Plants and tissue samples are created under existing parents with CXGN::Trial methods so they inherit the parent's treatments
    # Plant coordinates are not passed to save_plant_entries, which needs every new plant in a plot to have them;
    # each plant's own row and column are stored with the other layout properties in %child_details instead
    my %study_plants;          # study_id => plot_stock_id => { plot_name, plant_names, plant_index_numbers }
    my %study_tissue_samples;  # study_id => tissue_sample_name => { parent_stock_id, tissue_index_number, additional_info }
    my %child_details;         # study_id => plant/tissue_sample name => { additional_info, external_refs }
    foreach my $params (@{$data}) {
        my $study_id = $params->{studyDbId} || undef;
        my $plot_name = $params->{observationUnitName} ? $params->{observationUnitName} : undef;
        my $plot_number = $params->{observationUnitPosition}->{observationLevel}->{levelCode} ? $params->{observationUnitPosition}->{observationLevel}->{levelCode} : undef;
        my $plot_parent_id = $params->{additionalInfo}->{observationUnitParent} ? $params->{additionalInfo}->{observationUnitParent} : undef;
        my $accession_id = $params->{germplasmDbId} ? $params->{germplasmDbId} : undef;
        my $accession_name = $params->{germplasmName} ? $params->{germplasmName} : undef;
        my $entry_type = $params->{observationUnitPosition}->{entryType} ? $params->{observationUnitPosition}->{entryType} : undef;
        my $is_a_control = $params->{additionalInfo}->{control} ? $params->{additionalInfo}->{control} : undef;

        # BrAPI entryType overrides additionalinfo.control
        if ($entry_type) {
            $is_a_control = uc($entry_type) eq 'CHECK' ? 1 : 0;
        }

        my $range_number = $params->{additionalInfo}->{range}  ? $params->{additionalInfo}->{range}  : undef;
        my $row_number = $params->{observationUnitPosition}->{positionCoordinateY} ? $params->{observationUnitPosition}->{positionCoordinateY} : undef;
        my $col_number = $params->{observationUnitPosition}->{positionCoordinateX} ? $params->{observationUnitPosition}->{positionCoordinateX} : undef;
        my $seedlot_id = $params->{seedLotDbId} ? $params->{seedLotDbId} : undef;
        my $plot_geo_json = $params->{observationUnitPosition}->{geoCoordinates} ? $params->{observationUnitPosition}->{geoCoordinates} : undef;
        my $levels = $params->{observationUnitPosition}->{observationLevelRelationships} ? $params->{observationUnitPosition}->{observationLevelRelationships} : undef;
        my $ou_level = $params->{observationUnitPosition}->{observationLevel}->{levelName} || undef;
        my $observationUnit_x_ref = $params->{externalReferences} ? $params->{externalReferences} : undef;
        my $raw_additional_info = $params->{additionalInfo} || undef;
        my %specific_keys = map { $_ => 1 } ("observationUnitParent","control");
        my %additional_info;
        if (defined $raw_additional_info) {
            foreach my $key (keys %$raw_additional_info) {
                if (!exists($specific_keys{$key})) {
                    $additional_info{$key} = $raw_additional_info->{$key};
                }
            }
        }
        my $block_number;
        my $rep_number;

        # Required fields check
        if (! defined $accession_id && ! defined $accession_name) {
            return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Either germplasmDbId or germplasmName is required.'), 400);
        }

        if ($ou_level ne 'plant' && $ou_level ne 'plot' && $ou_level ne 'tissue_sample') {
            return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Only "plot", "plant" or "tissue_sample" allowed for observation level.'), 400);
        }

        my $project = $self->bcs_schema->resultset("Project::Project")->find({ project_id => $study_id });
        if (! defined $project) {
            return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf("A study with id $study_id does not exist"), 404);
        }

        # Get the germplasm name from germplasmDbId. Check if a germplasm name passed exists
        my $germplasm_search_result = $self->_get_existing_germplasm($schema, $accession_id, $accession_name);
        if ($germplasm_search_result->{error}) {
            return $germplasm_search_result->{error};
        } else {
            $accession_name = $germplasm_search_result->{name};
        }

        foreach (@$levels){
            if($_->{levelName} eq 'block'){
                $block_number = $_->{levelCode} ? $_->{levelCode} : undef;
            }
            if($_->{levelName} eq 'rep'){
                $rep_number = $_->{levelCode} ? $_->{levelCode} : undef;
                $_->{levelName} = 'rep';
            }
        }

        my $plot_hash;
        if ($ou_level eq 'plant' || $ou_level eq 'tissue_sample') {
            # Check that the parent already exists, belongs to this study, and has the same germplasm
            if (!$plot_parent_id) {
                return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('addtionalInfo.observationUnitParent for observation unit with level "%s" is required', $ou_level), 404);
            }
            my $parent_row = $schema->resultset("Stock::Stock")->find({stock_id=>$plot_parent_id});
            if (!$parent_row) {
                return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Observation unit parent with id %s does not exist.', $plot_parent_id), 404);
            }
            my $parent_name = $parent_row->uniquename();
            if (!$self->_stock_in_study($schema, $plot_parent_id, $study_id)) {
                return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Observation unit parent %s is not part of study %s.', $parent_name, $study_id), 400);
            }
            my $parent_accession_name = $self->_get_parent_accession_name($schema, $plot_parent_id);
            if (!defined $parent_accession_name || $parent_accession_name ne $accession_name) {
                return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Germplasm %s does not match the germplasm of observation unit parent %s.', $accession_name, $parent_name), 400);
            }

            if ($ou_level eq 'plant') {
                my $plot_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'plot', 'stock_type')->cvterm_id();
                if ($parent_row->type_id() != $plot_type_id) {
                    return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('The parent of a plant must be a plot; %s is not a plot.', $parent_name), 400);
                }
                my $plot_entry = $study_plants{$study_id}{$plot_parent_id} //= {
                    plot_name => $parent_name,
                    plant_names => [],
                    plant_index_numbers => []
                };
                push @{$plot_entry->{plant_names}}, $plot_name;
                # Only numeric level codes are used as plant index numbers; otherwise the next free index is used
                push @{$plot_entry->{plant_index_numbers}}, (defined $plot_number && $plot_number =~ /^\d+$/) ? $plot_number : undef;
            } else {
                $study_tissue_samples{$study_id}{$plot_name} = {
                    parent_stock_id => $plot_parent_id,
                    tissue_index_number => (defined $plot_number && $plot_number =~ /^\d+$/) ? $plot_number : undef,
                    additional_info => \%additional_info
                };
            }
            $child_details{$study_id}{$plot_name} = {
                additional_info => \%additional_info,
                external_refs => $observationUnit_x_ref,
                # Layout properties that save_plant_entries and save_tissue_sample_entries do not always store
                stockprops => {
                    'is a control' => $is_a_control,
                    'range' => $range_number,
                    'row_number' => $row_number,
                    'col_number' => $col_number
                }
            };
            next;
        } else {
            $plot_hash = {
                plot_name => $plot_name,
                # accession_name => $accession_name,
                stock_name => $accession_name,
                plot_number => $plot_number,
                block_number => $block_number,
                is_a_control => $is_a_control,
                rep_number => $rep_number,
                range_number => $range_number,
                row_number => $row_number,
                col_number => $col_number,
                # plot_geo_json => $plot_geo_json,
                additional_info => \%additional_info,
                external_refs   => $observationUnit_x_ref
            };
        }

        $study_plots{$study_id}{$plot_number} = $plot_hash;
        $seen_plot_numbers{$study_id}{$plot_number}++;
    }

    # Check that the plot numbers passed are unique per study
    foreach my $study_design (values %seen_plot_numbers) {
        foreach my $seen_plot_number (keys %{$study_design}) {
            if ($study_design->{$seen_plot_number} > 1) {
                return CXGN::BrAPI::JSONResponse->return_error($self->status, "Plot number '$seen_plot_number' is duplicated in the data sent. Plot Number must be unique", 422);
            }
        }
    }

    # Plants and tissue samples are stored after the plots are committed, so anything that would make
    # save_plant_entries or save_tissue_sample_entries fail is checked first to avoid storing the plots on their own
    my $child_validation_error = $self->_validate_new_plants_and_tissue_samples(\%study_plots, \%study_plants, \%study_tissue_samples, \%child_details);
    if ($child_validation_error) {
        return CXGN::BrAPI::JSONResponse->return_error($self->status, $child_validation_error->{error}, $child_validation_error->{errorCode});
    }

    my $phenotype_store_config;
    if (%study_plants || %study_tissue_samples) {
        $phenotype_store_config = $self->phenotype_store_config($c, $user_id, $user_name);
    }

    # Plots are stored in a single transaction
    my $coderef = sub {
        foreach my $study_id (keys %study_plots) {

            # Get the study design type
            my $study = $study_plots{$study_id};
            my $project = $self->bcs_schema->resultset("Project::Project")->find({ project_id => $study_id });
            my $design_prop = $project->projectprops->find({ 'type.name' => 'design' }, { join => 'type' }); #there should be only one design prop.
            if (!$design_prop) {
                die {error => 'Study does not have a study type.', errorCode => 500};
            }
            my $design_type = $design_prop->value;

            # Get the study location
            my $location_id;
            my $location_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'project location', 'project_property');
            my $row = $self->bcs_schema()->resultset('Project::Projectprop')->find({
                project_id => $project->project_id(),
                type_id    => $location_type_id->cvterm_id(),
            });
            if ($row) {
                print('Row value: ' . $row->value());
                $location_id = $row->value();
            }
            else {
                die {error => sprintf('Error retrieving the location of the study'), errorCode => 500};
            }

            my $trial_design_store = CXGN::Trial::TrialDesignStore->new({
                bcs_schema                        => $schema,
                trial_id                          => $study_id,
                nd_geolocation_id                 => $location_id,
                # nd_experiment_id => $nd_experiment->nd_experiment_id(), #optional
                is_genotyping                     => 0,
                #new_treatment_has_plant_entries   => 0,
                #new_treatment_has_subplot_entries => 0,
                operator                          => $user_name,
                trial_stock_type                  => 'accessions',
                design_type                       => $design_type,
                design                            => $study,
                operator                          => $user_name
            });

            my $error;
            my $validate_design_error = $trial_design_store->validate_design();
            if ($validate_design_error) {
                die {error => sprintf('Error validating study design: ' . $validate_design_error), errorCode => 422};
            }
            else {
                $error = $trial_design_store->store();
                if ($error) {
                    die {error => sprintf('ERROR store: ' . $error), errorCode => 500};
                }
                # Refresh the trial layout property
                my %param = ( schema => $schema, trial_id => $study_id );
                if ($design_type eq 'genotyping_plate'){
                    $param{experiment_type} = 'genotyping_layout';
                } else {
                    $param{experiment_type} = 'field_layout';
                }
                my $trial_layout = CXGN::Trial::TrialLayout->new(\%param);
                my $design = $trial_layout->generate_and_cache_layout();

                foreach my $plot_num (keys %{$design}) {
                    my $observationUnit_x_ref = $study->{$plot_num}->{external_refs};
                    if ($observationUnit_x_ref){
                        my $references = CXGN::BrAPI::v2::ExternalReferences->new({
                            bcs_schema => $self->bcs_schema,
                            table_name => 'stock',
                            table_id_key => 'stock_id',
                            external_references => $observationUnit_x_ref,
                            id => $design->{$plot_num}->{plot_id}
                        });
                        my $reference_result = $references->store();
                    }
                }
            }
        }
    };

    my $error_resp;
    try {
        $schema->txn_do($coderef) if %study_plots;
    }
    catch {
        print "Error: :". Dumper($_);
        # print Dumper("Error: $_\n");
        $error_resp = CXGN::BrAPI::JSONResponse->return_error($self->status, $_->{error}, $_->{errorCode} || 500);
    };
    if ($error_resp) { return $error_resp; }

    # Plants and tissue samples are created after the plots are committed, outside any enclosing transaction.
    # save_plant_entries and save_tissue_sample_entries commit the new stocks and then store the inherited treatments
    # with StorePhenotypes, which writes to the phenome schema over a separate database connection that cannot
    # see rows from an uncommitted chado transaction.
    my %child_study_ids = map { $_ => 1 } (keys %study_plants, keys %study_tissue_samples);
    foreach my $study_id (keys %child_study_ids) {
        try {
            my $trial = CXGN::Trial->new({
                bcs_schema => $schema,
                metadata_schema => $self->metadata_schema,
                phenome_schema => $self->phenome_schema,
                trial_id => $study_id
            });

            # Plants inherit their plot's treatments
            if ($study_plants{$study_id}) {
                my $plants = $study_plants{$study_id};
                my $has_plants_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'project_has_plant_entries', 'project_property')->cvterm_id();
                my $add_additional_plants = $schema->resultset("Project::Projectprop")->search({ project_id => $study_id, type_id => $has_plants_cvterm_id })->count() > 0 ? 1 : 0;
                my ($plants_per_plot) = sort { $b <=> $a } map { scalar(@{$_->{plant_names}}) } values %$plants;

                if (!$trial->save_plant_entries($plants, $plants_per_plot, 1, $user_id, $phenotype_store_config, $add_additional_plants)) {
                    die {error => 'Error creating plant observation units or inheriting plot treatments.', errorCode => 500};
                }
            }

            # Tissue samples inherit their parent's treatments
            if ($study_tissue_samples{$study_id}) {
                my $result = $trial->save_tissue_sample_entries($study_tissue_samples{$study_id}, 1, $user_id, $user_name, $phenotype_store_config);
                if ($result->{error}) {
                    die {error => $result->{error}, errorCode => 500};
                }
            }

            # save_plant_entries does not store additional info; external references are stored for both plants and tissue samples.
            # Control status, range and row/col coordinates are stored here unless the save method already stored them.
            my $additional_info_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'stock_additional_info', 'stock_property')->cvterm_id();
            my %stockprop_type_ids = map { $_ => SGN::Model::Cvterm->get_cvterm_row($schema, $_, 'stock_property')->cvterm_id() } ('is a control', 'range', 'row_number', 'col_number');
            foreach my $child_name (keys %{$child_details{$study_id}}) {
                my $details = $child_details{$study_id}{$child_name};
                my $child = $schema->resultset("Stock::Stock")->find({ uniquename => $child_name });
                if (!$child) {
                    die {error => "Observation unit $child_name was not created.", errorCode => 500};
                }
                if (!$study_tissue_samples{$study_id}{$child_name} && %{$details->{additional_info}}) {
                    $schema->resultset("Stock::Stockprop")->create({
                        stock_id => $child->stock_id(),
                        type_id => $additional_info_type_id,
                        value => encode_json($details->{additional_info})
                    });
                }
                foreach my $prop_name (keys %stockprop_type_ids) {
                    my $value = $details->{stockprops}{$prop_name};
                    next if !$value;
                    my $type_id = $stockprop_type_ids{$prop_name};
                    next if $schema->resultset("Stock::Stockprop")->search({ stock_id => $child->stock_id(), type_id => $type_id })->count();
                    $schema->resultset("Stock::Stockprop")->create({ stock_id => $child->stock_id(), type_id => $type_id, value => $value });
                }
                if ($details->{external_refs}) {
                    my $references = CXGN::BrAPI::v2::ExternalReferences->new({
                        bcs_schema => $self->bcs_schema,
                        table_name => 'stock',
                        table_id_key => 'stock_id',
                        external_references => $details->{external_refs},
                        id => $child->stock_id()
                    });
                    $references->store();
                }
            }
        }
        catch {
            print "Error: :". Dumper($_);
            my $error = ref($_) eq 'HASH' ? $_->{error} : "$_";
            my $code = ref($_) eq 'HASH' ? ($_->{errorCode} || 500) : 500;
            $error_resp = CXGN::BrAPI::JSONResponse->return_error($self->status, $error, $code);
        };
        if ($error_resp) { return $error_resp; }
    }

    # Get our new OUs by name. Not ideal, but names are unique and its the quickest solution
    my @observationUnitNames;
    foreach my $ou (@{$data}) { push @observationUnitNames, $ou->{observationUnitName}; }
    my $search_params = {observationUnitNames => \@observationUnitNames};
    $self->page_size(scalar @{$data});
    return $self->search($search_params, $c);
}

sub _order {
    my $value = shift;
    my %levels = (
        "rep"  => 0,
        "block"  => 1,
        "plot" => 2,
        "subplot"=> 3,
        "plant"=> 4,
        "tissue_sample"=> 5,

    );
    return $levels{$value} + 0;
}

1;
