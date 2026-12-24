
=head1 NAME

    SGN::Controller::AJAX::Image - image ajax requests

=head1 DESCRIPTION

Implements the following endpoints:

 GET /ajax/image/<image_id> 

 GET /ajax/image/<image_id>/stock/<stock_id>/display_order

 POST /ajax/image/<image_id>/stock/<stock_id>/display_order/<display_order>

 GET /ajax/image/<image_id>/locus/<locus_id>/display_order

 POST /ajax/image/<image_id>/locus/<locus_id>/display_order/<display_order>

=head1 AUTHOR

Lukas Mueller <lam87@cornell.edu>

=cut

package SGN::Controller::AJAX::Image;

use Moose;
use File::Temp qw(tempdir);
use File::Basename qw(basename);
use JSON;
use List::MoreUtils qw /any /;
use Try::Tiny;
use SGN::Model::Cvterm;
use CXGN::Collection;
use CXGN::File;
use CXGN::Job;
use CXGN::Tools::ShellQuote qw(shell_quote);
use Data::Dumper;

BEGIN { extends 'Catalyst::Controller::REST' };

__PACKAGE__->config(
    default   => 'application/json',
    stash_key => 'rest',
    map       => { 'application/json' => 'JSON' },
   );


# parse /ajax/image/<image_id>
#
sub basic_ajax_image :Chained('/') PathPart('ajax/image') CaptureArgs(1) ActionClass('REST') {  }

sub basic_ajax_image_GET { 
    my $self = shift;
    my $c = shift;
    
    $c->stash->{image_id} = shift;
    $c->stash->{image} = SGN::Image->new($c->dbc->dbh(), $c->stash->{image_id});    
}

sub basic_ajax_image_POST { 
    my $self = shift;
    my $c = shift;
    $c->stash->{image_id} = shift;

    $c->stash->{image} = SGN::Image->new($c->dbc->dbh(), $c->stash->{image_id});
}

# endpoint /ajax/image/<image_id>
#    
sub image_info :Chained('basic_ajax_image') PathPart('') Args(0) ActionClass('REST') {}

sub image_info_GET { 
    my $self = shift;
    my $c = shift;

    my @display_order_info = $c->stash->{image}->get_display_order_info();
    
    
    my $response = { 
	thumbnail => $c->stash->{image}->get_image_url("thumbnail"),
	small => $c->stash->{image}->get_image_url("small"),
	medium => $c->stash->{image}->get_image_url("medium"),
	large => $c->stash->{image}->get_image_url("large"),
	sp_person_id => $c->stash->{image}->get_sp_person_id(),
        md5sum => $c->stash->{image}->get_md5sum(),	    
	display_order => \@display_order_info
    };
    
    $c->stash->{rest} = $response;
}


# parse /ajax/image/<image_id>/stock/<stock_id>
#
sub image_stock_connection :Chained('basic_ajax_image') PathPart('stock') CaptureArgs(1) ActionClass('REST') { }

sub image_stock_connection_GET { 
    my $self = shift;
    my $c = shift;
    my $stock_id = shift;

    $self->image_stock_connection_POST($c, $stock_id);
}

sub image_stock_connection_POST {  
    my $self = shift;
    my $c = shift;

    $c->stash->{stock_id} = shift;
}

sub image_associated_objects : Chained('basic_ajax_image') PathPart('associated_objects') Args(0) ActionClass('REST') { }

sub image_associated_objects_GET {
    my $self = shift;
    my $c = shift;
    my $user_id = $c->user()->get_object->get_sp_person_id;
    my $schema = $c->dbic_schema('Bio::Chado::Schema', undef, $user_id);
    my $image_id = shift;

    my $image = $c->stash->{image};

    my @associated_objects = $image->get_associated_objects();
    my @results;
    my $stock_type;

    foreach my $association (@associated_objects) {
        my ($type, $id, $name) = @$association;
        $name ||= '';
        my $link;
        my $stock_type_name;

        if ($type eq "stock") {
            $link = "<a href=\"/stock/$id/view\">$name.</a>";
            my $stock = $schema->resultset('Stock::Stock')->find({ stock_id => $id });
            $stock_type = $stock->type;
            $stock_type_name = $stock_type->name;
        }

        if ($type eq "trial") {
            $link = "<a href=\"/breeders/trial/$id/\">$name.</a>";
        }

        if ($type eq "experiment") {
            $link = "<a href=\"/insitu/detail/experiment.pl?experiment_id=$id&amp;action=view\">insitu experiment $name</a>";
        }

        if ($type eq "fished_clone") {
            $link = qq { <a href="/maps/physical/clone_info.pl?id=$id">FISHed clone id:$id</a> };
        }
        if ($type eq "locus" ) {
            $link = qq { <a href="/phenome/locus_display.pl?locus_id=$id">Locus name:$name</a> };
        }
        if ($type eq "organism" ) {
            $link = qq { <a href="/organism/$id/view/">Organism name:$name</a> };
        }

        if ($type eq "cvterm" ) {
            $link = qq { <a href="/cvterm/$id/view/">$name</a> };
            $type = "trait";
        }

        push @results, {
            type => $type,
            id => $id,
            name => $link,
            object_name => $name,
            stock_type => $stock_type_name
        }
    }
    $c->stash->{rest} = \@results;
}

# POST endpoint /ajax/image/<image_id>/change_stock_association
#
# Params: old_stock_id   - the stock currently associated with the image
#         new_stock_name - uniquename of the stock to associate instead
#
# Replaces the image-stock link in phenome.stock_image. 

sub change_stock_association : Chained('basic_ajax_image') PathPart('change_stock_association') Args(0) ActionClass('REST') { }

sub change_stock_association_POST {
    my $self = shift;
    my $c = shift;

    if (!$c->user()) {
        $c->stash->{rest} = { error => 'You must be logged in to change image associations.' };
        return;
    }

    my $image = $c->stash->{image};
    my $image_id = $c->stash->{image_id};
    if (!$image || !$image->get_image_id()) {
        $c->stash->{rest} = { error => "Image $image_id does not exist." };
        return;
    }

    my $user = $c->user()->get_object();
    my $sp_person_id = $user->get_sp_person_id();
    if (!($c->user()->check_roles('curator') || ($image->get_sp_person_id() && $image->get_sp_person_id() == $sp_person_id))) {
        $c->stash->{rest} = { error => 'Only the image owner or a curator can change image associations.' };
        return;
    }

    my $old_stock_id = $c->req->param('old_stock_id');
    my $new_stock_name = $c->req->param('new_stock_name');
    $new_stock_name =~ s/^\s+|\s+$//g if defined $new_stock_name;

    if (!$old_stock_id || $old_stock_id !~ /^\d+$/) {
        $c->stash->{rest} = { error => 'No valid current stock was provided.' };
        return;
    }
    if (!$new_stock_name) {
        $c->stash->{rest} = { error => 'Please provide the name of the new stock.' };
        return;
    }

    my %current_stock_ids = map { $_->stock_id() => 1 } $image->get_stocks();
    if (!$current_stock_ids{$old_stock_id}) {
        $c->stash->{rest} = { error => "Stock $old_stock_id is not associated with this image." };
        return;
    }

    my $schema = $c->dbic_schema('Bio::Chado::Schema', undef, $sp_person_id);
    my $new_stock = $schema->resultset('Stock::Stock')->find({ uniquename => $new_stock_name, is_obsolete => 'f' });
    if (!$new_stock) {
        $c->stash->{rest} = { error => "The stock '$new_stock_name' does not exist in the database." };
        return;
    }
    my $new_stock_id = $new_stock->stock_id();

    if ($new_stock_id == $old_stock_id) {
        $c->stash->{rest} = { error => 'The image is already associated with this stock.' };
        return;
    }
    if ($current_stock_ids{$new_stock_id}) {
        $c->stash->{rest} = { error => "The image is already associated with '$new_stock_name'." };
        return;
    }

    my $dbh = $image->get_dbh();
    my $username = $user->get_username();
    eval {
        $dbh->begin_work() if $dbh->{AutoCommit};
        $image->remove_stock($old_stock_id);
        $image->associate_stock($new_stock_id, $username);
        $dbh->commit();
    };
    if ($@) {
        my $err = $@;
        eval { $dbh->rollback() };
        $c->stash->{rest} = { error => "An error occurred changing the stock association: $err" };
        return;
    }

    my @trials = map { { trial_id => $_->project_id(), trial_name => $_->name() } } $image->get_trials();

    $c->stash->{rest} = {
        success => 1,
        new_stock_id => $new_stock_id,
        new_stock_name => $new_stock->uniquename(),
        trials => \@trials,
    };
}

# GET endpoint /ajax/image/<image_id>/stock/<stock_id>/display_order
#
sub get_image_stock_display_order : Chained('image_stock_connection') PathPart('display_order') Args(0) ActionClass('REST') { }

sub get_image_stock_display_order_GET { 
    my $self = shift;
    my $c = shift;
    
    my $do = $c->stash->{image}->get_stock_page_display_order($c->stash->{stock_id});
    $c->stash->{rest} = { stock_id => $c->stash->{stock_id},
                          image_id => $c->stash->{image_id},
			  display_order => $do,
    };
}

# POST endpoint /ajax/image/<image_id>/stock/<stock_id>/display_order/<display_order>
#
sub add_image_stock_display_order :Chained('image_stock_connection') PathPart('display_order') Args(1) ActionClass('REST') { }

sub add_image_stock_display_order_GET { 
    my $self = shift;
    my $c = shift;
    my $display_order = shift;

    $self->add_image_stock_display_order_POST($c, $display_order);
}

sub add_image_stock_display_order_POST { 
    my $self = shift;
    my $c = shift;
    my $display_order = shift;

    if (!$c->user()) { 
	$c->stash->{rest} = { error => "you need to be logged in to modify the display order of images"};
	return;
    }
    
    if (!$c->user()->check_roles("curator") && $c->stash->{image}->get_sp_person_id() != $c->user()->get_object()->get_sp_person_id()) { 
	$c->stash->{rest} = { error => "You cannot modify an image that you don't own.\n" };
	return;
    }

    my $error = $c->stash->{image}->set_stock_page_display_order($c->stash->{stock_id}, $display_order);    
    if ($error) { 
	$c->stash->{rest} = { error => $error };
    }
    else { 
	$c->stash->{rest} = { success => 1 };
    }    
}

# parse /ajax/image/<image_id>/locus/<locus_id>
#
sub image_locus_connection :Chained('basic_ajax_image') PathPart('locus') CaptureArgs(1) ActionClass('REST') { }

sub image_locus_connection_GET { 
    my $self = shift;
    my $c = shift;
    my $stock_id = shift;

    $self->image_locus_connection_POST($c, $stock_id);
}

sub image_locus_connection_POST {  
    my $self = shift;
    my $c = shift;

    $c->stash->{locus_id} = shift;

    if (!$c->user()) { 
	$c->stash->{rest} = { error => "you need to be logged in to modify the display order of images"};
	return;
    }
    
    if (!$c->user()->check_roles("curator") && $c->stash->{image}->get_sp_person_id() != $c->user()->get_object()->get_sp_person_id()) { 
	$c->stash->{rest} = { error => "You cannot modify an image that you don't own.\n" };
	return;
    }
}

# GET endpoint /ajax/image/<image_id>/locus/<locus_id>/display_order
#
sub get_image_locus_display_order :Chained('image_locus_connection') PathPart('display_order') Args(0) ActionClass('REST') { }

sub get_image_locus_display_order_GET { 
    my $self = shift;
    my $c = shift;
    
    my $do = $c->stash->{image}->get_locus_page_display_order($c->stash->{locus_id});
    $c->stash->{rest} = { locus_id => $c->stash->{locus_id},
                          image_id => $c->stash->{image_id},
			  display_order => $do,
    };
}

# POST endpoint /ajax/image/<image_id>/locus/<locus_id>/display_order/<display_order>
#
sub add_image_locus_display_order :Chained('image_locus_connection') PathPart('display_order') Args(1) ActionClass('REST') { }

sub add_image_locus_display_order_GET { 
    my $self = shift;
    my $c = shift;
    my $display_order = shift;

    $self->add_image_locus_display_order_POST($c, $display_order);
}

sub add_image_locus_display_order_POST { 
    my $self = shift;
    my $c = shift;

    my $display_order = shift;
    
    my $error = $c->stash->{image}->set_locus_page_display_order($c->stash->{image_id}, $display_order);

    if ($error) { 
	$c->stash->{rest} = { error => $error };
    }
    else { 
	$c->stash->{rest} = { success => 1 };
    }
}

sub scan_barcode : Path('/ajax/image/scan_barcode') : Args(0) : ActionClass('REST') { }

sub scan_barcode_POST {
    my ($self, $c) = @_;

    # Check if user is logged in and has curator or submitter privileges
    if (!$c->user()) {
        $c->stash->{rest} = { error => "You need to be logged in to upload images." };
        return;
    }
    if (!any { $_ eq "curator" || $_ eq "submitter" } ($c->user()->roles)) {
        $c->stash->{rest} = { error => "You have insufficient privileges to upload images." };
        return;
    }

    my $user_id = $c->user()->get_object->get_sp_person_id;
    my $user_first_name = $c->user()->get_object()->get_first_name();
    my $user_last_name = $c->user()->get_object()->get_last_name();
    my $schema = $c->dbic_schema('Bio::Chado::Schema', undef, $user_id);
    my $metadata_schema = $c->dbic_schema("CXGN::Metadata::Schema", undef, $user_id);
    my $ignore_warnings = $c->req->param('ignore_warnings');

    my @success_status;
    my @warning_status;
    my @error_status;
    my @results;

    # Optional list of already archived image files. When given, the images are read from
    # the archive instead of from the tempfiles of a multipart upload.
    my $archived_file_id_param = $c->req->parameters->{'archived_file_ids'} || $c->req->parameters->{'archived_file_ids[]'} || $c->req->parameters->{'archived_file_id'};
    my @archived_file_ids = ref($archived_file_id_param) eq 'ARRAY' ? @$archived_file_id_param : defined($archived_file_id_param) ? ($archived_file_id_param) : ();

    # Every image to scan, as { filename => ..., file_path => ... }
    my @images_to_scan;

    if (my $access_error = $self->_check_archived_file_access($c, \@archived_file_ids)) {
        $c->stash->{rest} = { error => $access_error };
        return;
    }

    if (scalar(@archived_file_ids) > 0) {
        foreach my $archived_file_id (@archived_file_ids) {
            try {
                my $archived_file = CXGN::File->new({
                    file_id => $archived_file_id,
                    metadata_schema => $metadata_schema,
                    archive_path => $c->config->{archive_path}
                });
                push @images_to_scan, {
                    filename => $archived_file->filename() || $archived_file->basename(),
                    file_path => $archived_file->get_path()
                };
            } catch {
                push @error_status, "Could not retrieve archived file with id $archived_file_id: $_";
            };
        }
    } else {
        my $upload_param = $c->req->uploads->{"images"} || $c->req->uploads->{"images[]"};
        my @uploads = ref($upload_param) eq 'ARRAY' ? @$upload_param : ($upload_param);
        foreach my $upload (@uploads) {
            next if !$upload;
            push @images_to_scan, {
                filename => $upload->filename,
                file_path => $upload->tempname
            };
        }
    }

    if (scalar(@images_to_scan) == 0) {
        push @error_status, "No images were given to scan.";
        $c->stash->{rest} = { images => \@results, success => \@success_status, warning => \@warning_status, error => \@error_status };
        return;
    }

    my $job_name = scalar(@images_to_scan) == 1 ? $images_to_scan[0]->{filename}." image barcode validation" : scalar(@images_to_scan)." images barcode validation";

    my $validation_job = CXGN::Job->new({
        schema => $schema,
        people_schema => $c->dbic_schema("CXGN::People::Schema"),
        sp_person_id => $user_id,
        name => $job_name,
        job_type => 'upload',
        submit_page => ($c->req->referer ? $c->req->referer->as_string : undef),
        additional_args => {
            is_validation => 1,
            file_type => 'images_barcodes',
            ignore_warnings => $ignore_warnings ? 1 : 0,
            user_name => "$user_first_name $user_last_name",
            file_id => $archived_file_ids[0],
            file_ids => \@archived_file_ids
        }
    });

    $validation_job->update_status("submitted");

    # The collection the images will be added to once they are stored, if one was chosen. It is
    # checked now, so a collection the user cannot add to fails validation rather than the upload.
    # The choice is kept on the job so that storing the images can pick it up again.
    my ($upload_collection, $collection_error) = $self->_read_upload_collection($c);
    if ($collection_error) {
        push @error_status, $collection_error;
    } elsif ($upload_collection) {
        $validation_job->additional_args->{upload_collection} = $upload_collection;
    }

    foreach my $image (@images_to_scan) {
        my $filename = $image->{filename};
        my $file_path = $image->{file_path};
        my @file_errors;

        my $stock_exists;
        my $valid_barcode;
        my $multiple_codes;

        my @barcode_data;
        my $read_error;
        try {
            @barcode_data = CXGN::Image->read_barcode($file_path);
        } catch {
            $read_error = $_;
        };

        if ($read_error) {
            push @file_errors, "$filename: could not scan the image for barcodes. $read_error";
            push @error_status, @file_errors;
            push @results, { filename => $filename, stock_id => undef, stock_exists => undef, valid_barcode => "false", timestamp => undef, multiple_codes => undef };
            next;
        }

        if (scalar(@barcode_data) > 1) {
            $multiple_codes = "true";
            push @file_errors, "Multiple barcodes found in $filename. Please make sure each image only contains one barcode.";
        } elsif (scalar(@barcode_data) == 1) {
            $multiple_codes = "false";
        }

        my $stock_id = scalar(@barcode_data) ? $barcode_data[0]->{data} : undef;

        if ($stock_id) {
            $valid_barcode = "true";

            my $stock_found = $schema->resultset('Stock::Stock')->find({stock_id => $stock_id });
            if ($stock_found) {
                $stock_exists = "true";
            } else {
                $stock_exists = "false";
                push @file_errors, "Stock ID $stock_id found in $filename does not exist in the database.";
            }
        } else {
            $valid_barcode = "false";
            push @file_errors, "Barcode not found for $filename.";
        }

        my $create_date;
        try {
            my $exif = CXGN::Image->extract_exif_info($file_path);
            if ($exif) {
                $create_date = $exif->{"CreateDate"};
            }
        } catch {
            push @file_errors, "$filename: could not read EXIF metadata. $_";
        };

        if (scalar(@file_errors) > 0) {
            push @error_status, @file_errors;
        } else {
            push @success_status, "$filename barcode scanned successfully. Associated stock ID: $stock_id.";
        }

        push @results, { filename => $filename, stock_id => $stock_id, stock_exists => $stock_exists, valid_barcode => $valid_barcode, timestamp => $create_date, multiple_codes => $multiple_codes };
    }

    if (scalar(@warning_status) > 0 && !$ignore_warnings) {
        $validation_job->additional_args->{warning_messages} = join("<br>", @warning_status);
    }
    if (scalar(@error_status) > 0) {
        $validation_job->additional_args->{error_messages} = join("<br>", @error_status);
    }
    if (scalar(@success_status) > 0) {
        $validation_job->additional_args->{success_messages} = join("<br>", @success_status);
    }

    if (!$validation_job->additional_args->{error_messages} && !$validation_job->additional_args->{warning_messages}) {
        $validation_job->update_status("finished");
    } else {
        $validation_job->update_status("failed");
    }

    $c->stash->{rest} = { images => \@results, success => \@success_status, warning => \@warning_status, error => \@error_status };
}

sub verify_exif : Path('/ajax/image/verify_exif') : Args(0) : ActionClass('REST') { }

sub verify_exif_POST {
    my ($self, $c) = @_;

    # Check if user is logged in and has curator or submitter privileges
    if (!$c->user()) {
        $c->stash->{rest} = { error => "You need to be logged in to upload images." };
        return;
    }
    if (!any { $_ eq "curator" || $_ eq "submitter" } ($c->user()->roles)) {
        $c->stash->{rest} = { error => "You have insufficient privileges to upload images." };
        return;
    }

    my $user_id = $c->user()->get_object->get_sp_person_id;
    my $user_first_name = $c->user()->get_object()->get_first_name();
    my $user_last_name = $c->user()->get_object()->get_last_name();
    my $schema = $c->dbic_schema('Bio::Chado::Schema', undef, $user_id);
    my $metadata_schema = $c->dbic_schema("CXGN::Metadata::Schema", undef, $user_id);
    my $ignore_warnings = $c->req->param('ignore_warnings');

    my @success_status;
    my @warning_status;
    my @error_status;
    my @results;

    # Optional list of already archived image files. When given, the images are read from
    # the archive instead of from the tempfiles of a multipart upload.
    my $archived_file_id_param = $c->req->parameters->{'archived_file_ids'} || $c->req->parameters->{'archived_file_ids[]'} || $c->req->parameters->{'archived_file_id'};
    my @archived_file_ids = ref($archived_file_id_param) eq 'ARRAY' ? @$archived_file_id_param : defined($archived_file_id_param) ? ($archived_file_id_param) : ();

    # Every image to check, as { filename => ..., file_path => ... }
    my @images_to_verify;

    if (my $access_error = $self->_check_archived_file_access($c, \@archived_file_ids)) {
        $c->stash->{rest} = { error => $access_error };
        return;
    }

    if (scalar(@archived_file_ids) > 0) {
        foreach my $archived_file_id (@archived_file_ids) {
            try {
                my $archived_file = CXGN::File->new({
                    file_id => $archived_file_id,
                    metadata_schema => $metadata_schema,
                    archive_path => $c->config->{archive_path}
                });
                push @images_to_verify, {
                    filename => $archived_file->filename() || $archived_file->basename(),
                    file_path => $archived_file->get_path()
                };
            } catch {
                push @error_status, "Could not retrieve archived file with id $archived_file_id: $_";
            };
        }
    } else {
        my $upload_param = $c->req->uploads->{"images"} || $c->req->uploads->{"images[]"};
        my @uploads = ref($upload_param) eq 'ARRAY' ? @$upload_param : ($upload_param);
        foreach my $upload (@uploads) {
            next if !$upload;
            push @images_to_verify, {
                filename => $upload->filename,
                file_path => $upload->tempname
            };
        }
    }

    if (scalar(@images_to_verify) == 0) {
        push @error_status, "No images were given to verify.";
        $c->stash->{rest} = { images => \@results, success => \@success_status, warning => \@warning_status, error => \@error_status };
        return;
    }

    my $job_name = scalar(@images_to_verify) == 1 ? $images_to_verify[0]->{filename}." image EXIF validation" : scalar(@images_to_verify)." images EXIF validation";

    my $validation_job = CXGN::Job->new({
        schema => $schema,
        people_schema => $c->dbic_schema("CXGN::People::Schema"),
        sp_person_id => $user_id,
        name => $job_name,
        job_type => 'upload',
        submit_page => ($c->req->referer ? $c->req->referer->as_string : undef),
        additional_args => {
            is_validation => 1,
            file_type => 'images',
            ignore_warnings => $ignore_warnings ? 1 : 0,
            user_name => "$user_first_name $user_last_name",
            file_id => $archived_file_ids[0],
            file_ids => \@archived_file_ids
        }
    });

    $validation_job->update_status("submitted");

    # The collection the images will be added to once they are stored, if one was chosen. It is
    # checked now, so a collection the user cannot add to fails validation rather than the upload.
    # The choice is kept on the job so that storing the images can pick it up again.
    my ($upload_collection, $collection_error) = $self->_read_upload_collection($c);
    if ($collection_error) {
        push @error_status, $collection_error;
    } elsif ($upload_collection) {
        $validation_job->additional_args->{upload_collection} = $upload_collection;
    }

    my $exif_files = 0;
    my $non_exif_files = 0;

    foreach my $image (@images_to_verify) {
        my $filename = $image->{filename};
        my $file_path = $image->{file_path};
        my @file_errors;

        my $meta;
        try {
            $meta = CXGN::Image->extract_exif_info_class($file_path);
        } catch {
            push @file_errors, "$filename: could not read EXIF metadata. $_";
        };

        my $decoded_json;
        if ($meta) {
            try {
                $decoded_json = decode_json($meta);
            } catch {
                push @file_errors, "$filename: EXIF metadata is not valid JSON.";
            };
        }

        if (!$decoded_json) {
            $non_exif_files++;
            push @file_errors, "$filename does not have EXIF data." if !scalar(@file_errors);
            push @error_status, @file_errors;
            push @results, { filename => $filename, exif => undef, status => "no_exif" };
            next;
        }
        $exif_files++;

        my $stock_name;
        my $stock_exists;
        my $cvterm_id;
        my $trait_lookup_type;
        my $trait_lookup_value;
        my $trait_matched_name;
        my $lookup_error;

        try {
            my $id_type = $decoded_json->{study}->{study_unique_id_name} || '';
            my $stock_name_found;

            if ($id_type ne 'ObservationUnitDbId' && $id_type ne 'plot_id') {
                # Replace observation unit name with id if there is only is stock name
                $stock_name = $decoded_json->{observation_unit}->{observation_unit_db_id};
                $stock_name_found = $schema->resultset('Stock::Stock')->find({ uniquename => $stock_name});
                if ($stock_name_found) {
                    my $obs_unit_id = $stock_name_found->stock_id();
                    $decoded_json->{observation_unit}->{observation_unit_db_id} = "$obs_unit_id";
                    $stock_exists = "true";
                } else {
                    $stock_exists = "false";
                }
            } else {
                my $stock_id = $decoded_json->{observation_unit}->{observation_unit_db_id};
                my $stock_found = $schema->resultset('Stock::Stock')->find({ stock_id => $stock_id });
                #Check if stock exists in db before creating stock object
                if ($stock_found) {
                    my $stock = CXGN::Chado::Stock->new($schema, $stock_id);
                    $stock_name = $stock->get_name();
                    $stock_exists = "true";
                } else {
                    $stock_exists = "false";
                }
            }
            # Get cvterm_id of recorded trait. Storing the images looks the trait up the same way.
            my $trait = SGN::Model::Cvterm->find_image_trait($schema, $decoded_json->{observation_variable});
            $cvterm_id = $trait->{cvterm_id};
            $trait_lookup_type = $trait->{lookup_type};
            $trait_lookup_value = $trait->{lookup_value};
            $trait_matched_name = $trait->{matched_name};
        } catch {
            $lookup_error = $_;
        };

        if ($lookup_error) {
            push @file_errors, "$filename: error verifying EXIF metadata. $lookup_error";
            push @error_status, @file_errors;
            push @results, { filename => $filename, exif => undef, status => "no_exif" };
            next;
        }

        $decoded_json->{stock_name} = $stock_name;
        if ($cvterm_id) {
            $decoded_json->{cvterm_id} = $cvterm_id;
        }

        my $observation_unit_db_id = $decoded_json->{observation_unit}->{observation_unit_db_id} || '';
        my $observation_variable_name = $decoded_json->{observation_variable}->{observation_variable_name} || '';

        if (!$observation_unit_db_id) {
            push @file_errors, "$filename: missing ObservationUnitDbId.";
        }
        if (!$observation_variable_name) {
            push @file_errors, "$filename: missing observation variable name.";
        }
        if (!$decoded_json->{timestamp}) {
            push @file_errors, "$filename: missing timestamp.";
        }
        if (!$cvterm_id) {
            push @file_errors, "$filename: associated trait $observation_variable_name does not exist in the database.";
        }
        if ($stock_exists eq "false") {
            push @file_errors, "$filename: ObservationUnitDbId $observation_unit_db_id does not exist in the database.";
        } elsif (!$stock_name) {
            push @file_errors, "$filename: could not determine the stock name of ObservationUnitDbId $observation_unit_db_id.";
        }

        if (scalar(@file_errors) > 0) {
            push @error_status, @file_errors;
        } else {
            push @success_status, "$filename has valid EXIF data. Associated stock: $stock_name. Associated trait: $observation_variable_name.";
        }

        push @results, {
            filename           => $filename,
            exif               => $decoded_json,
            status             => "success",
            stock_exists       => $stock_exists,
            trait_present      => $decoded_json->{observation_variable} ? "true" : "false",
            trait_exists       => $cvterm_id ? "true" : "false",
            trait_lookup_type  => $trait_lookup_type,
            trait_lookup_value => $trait_lookup_value,
            trait_matched_name => $trait_matched_name,
        };
    }

    if ($exif_files > 0 && $non_exif_files > 0) {
        push @error_status, "Please upload files that all contain EXIF data, or that all follow the same file naming pattern.";
    }

    if (scalar(@warning_status) > 0 && !$ignore_warnings) {
        $validation_job->additional_args->{warning_messages} = join("<br>", @warning_status);
    }
    if (scalar(@error_status) > 0) {
        $validation_job->additional_args->{error_messages} = join("<br>", @error_status);
    }
    if (scalar(@success_status) > 0) {
        $validation_job->additional_args->{success_messages} = join("<br>", @success_status);
    }

    if (!$validation_job->additional_args->{error_messages} && !$validation_job->additional_args->{warning_messages}) {
        $validation_job->update_status("finished");
    } else {
        $validation_job->update_status("failed");
    }

    $c->stash->{rest} = { images => \@results, success => \@success_status, warning => \@warning_status, error => \@error_status };
}

=head2 store_images

Stores a batch of already archived and validated images in the database, associating each one with
the observation unit found in its EXIF metadata ("images") or in its barcode ("images_barcodes").

Images are stored by a background script rather than in-process, because processing an image is slow
and a batch can be arbitrarily large. The script reports its progress back to the job it was
submitted from, so a batch that stores some images and fails on others reports both.

=cut

sub store_images : Path('/ajax/image/store_images') : Args(0) : ActionClass('REST') { }

sub store_images_POST {
    my ($self, $c) = @_;

    # Check if user is logged in and has curator or submitter privileges
    if (!$c->user()) {
        $c->stash->{rest} = { error => "You need to be logged in to upload images." };
        return;
    }
    if (!any { $_ eq "curator" || $_ eq "submitter" } ($c->user()->roles)) {
        $c->stash->{rest} = { error => "You have insufficient privileges to upload images." };
        return;
    }

    my $user_id = $c->user()->get_object->get_sp_person_id;
    my $username = $c->user()->get_object()->get_username();
    my $user_first_name = $c->user()->get_object()->get_first_name();
    my $user_last_name = $c->user()->get_object()->get_last_name();
    my $schema = $c->dbic_schema('Bio::Chado::Schema', undef, $user_id);
    my $ignore_warnings = $c->req->param('ignore_warnings');

    # Which of the two image upload types this batch is. Barcoded images get their observation unit
    # from the barcode, everything else from the EXIF metadata.
    my $image_type = $c->req->param('image_type') || 'images';
    if ($image_type ne 'images' && $image_type ne 'images_barcodes') {
        $c->stash->{rest} = { error => "Unknown image upload type $image_type." };
        return;
    }

    my $archived_file_id_param = $c->req->parameters->{'archived_file_ids'} || $c->req->parameters->{'archived_file_ids[]'} || $c->req->parameters->{'archived_file_id'};
    my @archived_file_ids = ref($archived_file_id_param) eq 'ARRAY' ? @$archived_file_id_param : defined($archived_file_id_param) ? ($archived_file_id_param) : ();

    if (scalar(@archived_file_ids) == 0) {
        $c->stash->{rest} = { error => "No images were given to store." };
        return;
    }

    if (my $access_error = $self->_check_archived_file_access($c, \@archived_file_ids)) {
        $c->stash->{rest} = { error => $access_error };
        return;
    }

    # The collection to add the stored images to, if one was chosen. It is checked again here since
    # the store script runs without a user, and a new collection is only created now, once the
    # images are actually being stored, so an abandoned validation does not leave an empty one.
    my ($upload_collection, $collection_error) = $self->_read_upload_collection($c);
    if ($collection_error) {
        $c->stash->{rest} = { error => $collection_error };
        return;
    }
    if ($upload_collection && !$upload_collection->{collection_id}) {
        my $create_error;
        try {
            $upload_collection->{collection_id} = $self->_collection_object($c)->create_collection({
                name => $upload_collection->{collection_name},
                description => $upload_collection->{collection_description},
                collection_type => 'image',
                sp_person_id => $user_id
            });
        } catch {
            $create_error = $_;
            chomp $create_error;
        };
        if ($create_error) {
            $c->stash->{rest} = { error => "Could not create the collection ".$upload_collection->{collection_name}.": $create_error" };
            return;
        }
        $self->_save_created_collection($c, $c->req->param('validation_job_id'), $image_type, $upload_collection);
    }

    my $dbhost = $c->config->{dbhost};
    my $dbname = $c->config->{dbname};
    my $dbuser = $c->config->{dbuser};
    my $dbpass = $c->config->{dbpass};
    my $basepath = $c->config->{basepath};
    my $archive_path = $c->config->{archive_path};
    my $image_dir = $c->config->{static_datasets_path}."/".$c->config->{image_dir};
    my $file_ids = join(",", @archived_file_ids);

    # __SP_JOB_ID__ is filled in by CXGN::Job when the job is submitted, so that the script can
    # report its messages back to this job. The command runs in a shell, so every value is quoted.
    my @cmd_args = (
        "perl", shell_quote("__BASEPATH__/bin/store_images.pl"),
        "-H", shell_quote("__DBHOST__"),
        "-D", shell_quote("__DBNAME__"),
        "-U", shell_quote("__DBUSER__"),
        "-P", shell_quote("__DBPASS__"),
        "-w", shell_quote("__BASEPATH__"),
        "-ap", shell_quote("__ARCHIVE_PATH__"),
        "-id", shell_quote("__IMAGE_DIR__"),
        "-i", shell_quote($file_ids),
        "-un", shell_quote($username),
        "-t", shell_quote($image_type),
        "-j", "__SP_JOB_ID__"
    );
    if ($upload_collection) {
        push @cmd_args, "-c", shell_quote($upload_collection->{collection_id});
    }
    my $cmd = join(" ", @cmd_args);

    my $job_name = scalar(@archived_file_ids) == 1 ? "1 image upload" : scalar(@archived_file_ids)." images upload";

    my $upload_job = CXGN::Job->new({
        schema => $schema,
        people_schema => $c->dbic_schema("CXGN::People::Schema"),
        sp_person_id => $user_id,
        dbhost => $dbhost,
        dbname => $dbname,
        dbuser => $dbuser,
        dbpass => $dbpass,
        basepath => $basepath,
        cmd => $cmd,
        cmd_placeholders => { ARCHIVE_PATH => $archive_path, IMAGE_DIR => $image_dir },
        name => $job_name,
        job_type => 'upload',
        submit_page => ($c->req->referer ? $c->req->referer->as_string : undef),
        additional_args => {
            final_upload => 1,
            file_type => $image_type,
            ignore_warnings => $ignore_warnings ? 1 : 0,
            user_name => "$user_first_name $user_last_name",
            file_id => $archived_file_ids[0],
            file_ids => \@archived_file_ids,
            upload_collection => $upload_collection
        }
    });

    my $submit_error;
    try {
        $upload_job->submit();
    } catch {
        $submit_error = $_;
    };

    if ($submit_error) {
        $c->stash->{rest} = { error => "Could not submit the image upload job: $submit_error" };
        return;
    }

    $c->stash->{rest} = { success => 1, job_id => $upload_job->sp_job_id() };
}

# Archived file ids come straight from the request, so before any of them are read, stored or handed
# to a background script, the user has to be allowed to use every one of them: curators may use any
# archived file, everyone else only the files they archived themselves. Returns an error message
# naming the ids that may not be used, or undef when all of them may.
sub _check_archived_file_access {
    my ($self, $c, $archived_file_ids) = @_;
    my $user_id = $c->user()->get_object()->get_sp_person_id();
    my $inaccessible = CXGN::File->get_inaccessible_file_ids(
        $c->dbic_schema("CXGN::Metadata::Schema", undef, $user_id),
        $user_id,
        $archived_file_ids,
        $c->user()->check_roles("curator") ? 1 : 0
    );
    return if !@$inaccessible;
    return "You do not have access to the archived file(s) with id ".join(", ", @$inaccessible).".";
}

# A validation job can be committed again, for example after a failed store. Once the new collection
# it asked for exists, the job is pointed at it, so committing again adds to that collection instead
# of trying to create a second one with the same name. Only the user's own validation job of the same
# image type is updated, and a failure here never stops the upload.
sub _save_created_collection {
    my ($self, $c, $validation_job_id, $image_type, $upload_collection) = @_;
    return unless defined($validation_job_id) && $validation_job_id =~ /^\d+$/;

    try {
        my $user_id = $c->user()->get_object()->get_sp_person_id();
        my $validation_job = CXGN::Job->new({
            sp_job_id => $validation_job_id,
            schema => $c->dbic_schema('Bio::Chado::Schema', undef, $user_id),
            people_schema => $c->dbic_schema("CXGN::People::Schema")
        });
        my $args = $validation_job->additional_args() || {};
        if (defined($validation_job->sp_person_id()) && $validation_job->sp_person_id() == $user_id && $args->{is_validation} && ($args->{file_type} // '') eq $image_type) {
            $args->{upload_collection} = {
                collection_id => $upload_collection->{collection_id},
                collection_name => $upload_collection->{collection_name}
            };
            $validation_job->additional_args($args);
            $validation_job->store();
        }
    } catch {
        print STDERR "Could not record collection ".$upload_collection->{collection_id}." on validation job $validation_job_id: $_\n";
    };
}

sub _collection_object {
    my ($self, $c) = @_;
    my $sp_person_id = $c->user() ? $c->user->get_object()->get_sp_person_id() : undef;
    return CXGN::Collection->new({ bcs_schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado', $sp_person_id) });
}

=head2 _read_upload_collection($c)

Reads the collection an image upload should add its images to, from these request parameters:

 upload_collection_id          - an existing collection
 upload_collection_name        - the name of a new collection, used when no id is given
 upload_collection_description - the description of that new collection (optional)

Returns ($collection, $error). $collection is undef when no collection was chosen, otherwise a
hashref of collection_id (absent for a new collection), collection_name and collection_description.
An existing collection must be an image collection (or have no type) that the user created, unless
the user is a curator. This matches who /ajax/collection/add_items lets add items.

=cut

sub _read_upload_collection {
    my ($self, $c) = @_;

    my $collection_id = $c->req->param('upload_collection_id');
    my $collection_name = $c->req->param('upload_collection_name');
    my $collection_description = $c->req->param('upload_collection_description');

    if (defined($collection_id) && length($collection_id)) {
        if ($collection_id !~ /^\d+$/) {
            # The rejected value is not repeated back, since this message can end up in a job report.
            return (undef, "The collection ID given is not valid.");
        }

        my $collection = $self->_collection_object($c)->get_collection($collection_id);
        if (!$collection) {
            return (undef, "The collection with ID $collection_id was not found.");
        }

        my $collection_type = $collection->{collection_type};
        if (defined($collection_type) && $collection_type eq 'file') {
            return (undef, "Images cannot be added to ".$collection->{name}.", because it is a file collection.");
        }

        my $user_id = $c->user()->get_object()->get_sp_person_id();
        my $is_owner = defined($collection->{sp_person_id}) && $collection->{sp_person_id} == $user_id;
        if (!$is_owner && !$c->user()->check_roles('curator')) {
            return (undef, "Only the creator of the collection ".$collection->{name}." or a curator can add images to it.");
        }

        return ({ collection_id => $collection_id, collection_name => $collection->{name} }, undef);
    }

    $collection_name =~ s/^\s+|\s+$//g if defined($collection_name);
    if (defined($collection_name) && length($collection_name)) {
        return ({ collection_name => $collection_name, collection_description => $collection_description }, undef);
    }

    return (undef, undef);
}

 sub image_metadata_store {
    my $self = shift;
    my $params = shift;
    my $image_dir = shift;
    my $user_id = shift;
    my $user_type = shift;
    my $image_id = shift;
    my $page_size = $self->page_size;
    my $page = $self->page;
    my $status = $self->status;
    my $dbh = $self->bcs_schema()->storage()->dbh();

    my $imageName = $params->{imageName} ? $params->{imageName}[0] : "";
    my $description = $params->{description} ? $params->{description}[0] : "";
    my $imageFileName = $params->{imageFileName} ? $params->{imageFileName}[0] : "";
    my $mimeType = $params->{mimeType} ? $params->{mimeType}[0] : undef;
    my $observationUnitDbId = $params->{observationUnitDbId} ? $params->{observationUnitDbId}[0] : undef;
    my $descriptiveOntologyTerms_arrayref = $params->{descriptiveOntologyTerms} || ();
    my $observationDbIds_arrayref = $params->{observationDbIds} || ();

    # metadata store for the rest not yet implemented
    my $imageFileSize = $params->{imageFileSize} ? $params->{imageFileSize}[0] : undef;
    my $imageHeight = $params->{imageHeight} ? $params->{imageHeight}[0] : ();
    my $imageWidth = $params->{imageWidth} ? $params->{imageWidth}[0] : ();
    my $copyright = $params->{copyright} || "";
    my $imageTimeStamp = $params->{imageTimeStamp} || "";
    my $imageLocation_hashref = $params->{imageLocation} || ();
    my $additionalInfo_hashref = $params->{additionalInfo} || ();

     # Prechecks before storing
     # Check that our observation unit db id exists. If not return error.
     if ($observationUnitDbId) {
         my $stock = $self->bcs_schema()->resultset("Stock::Stock")->find({ stock_id => $observationUnitDbId });
         if (! defined $stock) {
             return CXGN::BrAPI::JSONResponse->return_error($self->status, 'Stock id is not valid. Cannot generate image metadata');
         }
     }


     # Check that the cvterms are valid before continuing
     my @cvterm_ids;
     foreach (@$descriptiveOntologyTerms_arrayref) {
         my $cvterm_id;
         # If is like number, search for id
         if (looks_like_number($_)) {
             # Check if the trait exists
             $cvterm_id = SGN::Model::Cvterm->find_trait_by_id($self->bcs_schema(), $_);
         }
         else {
             # else search for string
             $cvterm_id = SGN::Model::Cvterm->find_trait_by_name($self->bcs_schema(), $_);
         }

         if (!defined $cvterm_id) {
             return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Descriptive ontology term %s not found. Cannot generate image metadata', $_));
         }

         push(@cvterm_ids, $cvterm_id);
     }

     # Check that the image type they want to pass in is supported.
     # If it is not converted, and is the same after _get_extension, it is not supported.
     my $extension_type = _get_extension($mimeType);
     if ($extension_type eq $mimeType) {
         return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Mime type %s is not supported.', $mimeType));
     }

     # Check if an image id was passed in, and if that image exists
     my $image_obj = CXGN::Image->new( dbh=>$dbh, image_dir => $image_dir, image_id => $image_id);
     if ($image_id && ! defined $image_obj->get_create_date()) {
         return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Image with id of %s, does not exist', $image_id));
     }

     # Check that the observationDbIds they passed exists
     foreach (@$observationDbIds_arrayref) {
         my $phenotype = $self->bcs_schema()->resultset("Phenotype::Phenotype")->find({ phenotype_id => $_ });
         if (! defined $phenotype) {
             return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Observation with id of %s, does not exist', $_));
         }
     }


     # End of prechecks

     # Assign image properties
    unless ($image_id) { $image_obj->set_sp_person_id($user_id); }
    $image_obj->set_name($imageName);
    $image_obj->set_description($description);
    $image_obj->set_original_filename($imageFileName);
    $image_obj->set_file_ext($extension_type);

     # Save the image to the db
    $image_id = $image_obj->store();

     my $image = SGN::Image->new($self->bcs_schema()->storage->dbh(), $image_id);

     # Remove cvterms so we can reassign them later
     my @prev_cvterms = $image->get_cvterms();
     foreach (@prev_cvterms) {
        $image->remove_associated_cvterm($_->cvterm_id);
     }

     # Store desceriptiveOntologyTerms in the cvterm after finding the cvterm here.
     foreach (@cvterm_ids) {
         $image->associate_cvterm($_);
     }

     # Clear previously associated stocks.
     my @stocks = $image->get_stocks();
     foreach(@stocks){
        $image->remove_stock($_->stock_id);
     }

     # Associate our stock with the image, if a stock_id was provided.
    if ($observationUnitDbId) {
        my $person = CXGN::People::Person->new($dbh, $user_id);
        my $user_name = $person->get_username;
        $image->associate_stock($observationUnitDbId, $user_name);
    }

    # Clear previously associated phenotypes
    $image->remove_associated_phenotypes();

    # Associate the image with the observations specified
    foreach (@$observationDbIds_arrayref) {

        my $nd_experiment_phenotype = $self->bcs_schema()->resultset("NaturalDiversity::NdExperimentPhenotype")->find({ phenotype_id => $_ });

        if ($nd_experiment_phenotype) {
            my %image_hash = ($nd_experiment_phenotype->nd_experiment_id => $image_id);
            $image->associate_phenotype(\%image_hash);
        } else {
            return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Cannot find experiment associated with observation with id of %s, does not exist', $_));
        }
    }

    my $url = "";

    my @image_ids;
    push @image_ids, $image_id;
    my $image_search = CXGN::Image::Search->new({
        bcs_schema=>$self->bcs_schema(),
        people_schema=>$self->people_schema(),
        phenome_schema=>$self->phenome_schema(),
        image_id_list=>\@image_ids
    });

    my ($search_result, $total_count) = $image_search->search();
    my %result;

    foreach (@$search_result) {

        # Get the cv terms assigned
        my $image = SGN::Image->new($self->bcs_schema()->storage->dbh(), $_->{'image_id'});
        my @cvterms = $image->get_cvterms();
        # Process cvterms
        my @cvterm_names;
        foreach (@cvterms) {
            if ($_->name) {
                push(@cvterm_names, $_->name);
            }
        }

        # Get the observation variable db ids
        my @observationDbIds;
        my $observations_array = $_->{'observations_array'};

        foreach (@$observations_array) {
            my $observationDbId = $_->{'phenotype_id'};
            push @observationDbIds, $observationDbId
        }

        # Construct the response
        %result = (
            additionalInfo => {
                observationLevel => $_->{'stock_type_name'},
                observationUnitName => $_->{'stock_uniquename'},
            },
            copyright => $_->{'image_username'} . " " . substr($_->{'image_modified_date'},0,4),
            description => $_->{'image_description'},
            descriptiveOntologyTerms => \@cvterm_names,
            imageDbId => $_->{'image_id'},
            imageFileName => $_->{'image_original_filename'},
            # Since breedbase doesn't care what file size is saved when the actual saving happens,
            # just return what the user passes in.
            imageFileSize => $imageFileSize,
            imageHeight => $imageHeight,
            imageWidth => $imageWidth,
            imageName => $_->{'image_name'},
            imageTimeStamp => $_->{'image_modified_date'},
            imageURL => $url,
            mimeType => _get_mimetype($_->{'image_file_ext'}),
            observationUnitDbId => $_->{'stock_id'},
            # location and linked phenotypes are not yet available for images in the db
            imageLocation => {
                geometry => {
                    coordinates => [],
                    type=> '',
                },
                type => '',
            },
            observationDbIds => [@observationDbIds],
        );
    }

    my $total_count = 1;
    my $pagination = CXGN::BrAPI::Pagination->pagination_response($total_count,$page_size,$page);
    return CXGN::BrAPI::JSONResponse->return_success( \%result, $pagination, undef, $self->status());
}


 sub image_data_store {
    my $self = shift;
    my $image_dir = shift;
    my $image_id = shift;
    my $inputs = shift;
    my $content_type = shift;

    print STDERR "Image ID: $image_id. inputs to image metadata store: ".Dumper($inputs);

    # Get our image file extension type from the database
    my @image_ids;
    push @image_ids, $image_id;
    my $image_search = CXGN::Image::Search->new({
     bcs_schema=>$self->bcs_schema(),
     people_schema=>$self->people_schema(),
     phenome_schema=>$self->phenome_schema(),
     image_id_list=>\@image_ids
    });

    my ($search_result, $total_count) = $image_search->search();
    my $file_extension = @$search_result[0]->{'image_file_ext'};

    if (! defined $file_extension) {
        return CXGN::BrAPI::JSONResponse->return_error($self->status, sprintf('Unsupported image type, %s', $file_extension));
    }

    my $tempfile = $inputs->filename();
    my $file_with_extension = $tempfile.$file_extension;
    rename($tempfile, $file_with_extension);

    print STDERR "TEMP FILE : $tempfile\n";

    # process image data through CXGN::Image...
    #
    my $cxgn_img = CXGN::Image->new(dbh=>$self->bcs_schema()->storage()->dbh(), image_dir => $image_dir, image_id => $image_id);

    eval {
        $cxgn_img->process_image($file_with_extension);
    };

    if ($@) {
           print STDERR "An error occurred during image processing... $@\n";
    }
    else {
           print STDERR "Image processed successfully.\n";
    }

    my %result = ( image_id => $image_id);

    foreach (@$search_result) {
        my $sgn_image = SGN::Image->new($self->bcs_schema()->storage->dbh(), $_->{'image_id'});
        my $page_obj = CXGN::Page->new();
        my $hostname = $page_obj->get_hostname();
        my $url = $hostname . $sgn_image->get_image_url('medium');
        my $filename = $sgn_image->get_filename();
        my $size = (stat($filename))[7];
        my ($width, $height) = imgsize($filename);

        # Get the observation variable db ids
        my @observationDbIds;
        my $observations_array = $_->{'observations_array'};

        foreach (@$observations_array) {
            my $observationDbId = $_->{'phenotype_id'};
            push @observationDbIds, $observationDbId
        }

     %result = (
         additionalInfo => {
             observationLevel => $_->{'stock_type_name'},
             observationUnitName => $_->{'stock_uniquename'},
         },
         copyright => $_->{'image_username'} . " " . substr($_->{'image_modified_date'},0,4),
         description => $_->{'image_description'},
         imageDbId => $_->{'image_id'},
         imageFileName => $_->{'image_original_filename'},
         imageFileSize => $size,
         imageHeight => $height,
         imageWidth => $width,
         imageName => $_->{'image_name'},
         imageTimeStamp => $_->{'image_modified_date'},
         imageURL => $url,
         mimeType => _get_mimetype($_->{'image_file_ext'}),
         observationUnitDbId => $_->{'stock_id'},
         # location and linked phenotypes are not yet available for images in the db
         imageLocation => {
             geometry => {
                 coordinates => [],
                 type=> '',
             },
             type => '',
         },
         observationDbIds => [@observationDbIds],
     );
    }

    my $pagination = CXGN::BrAPI::Pagination->pagination_response(1, 10, 0);
    return CXGN::BrAPI::JSONResponse->return_success( \%result, $pagination, [], $self->status(), 'Image data store successful');
}

sub _get_mimetype {
    my $extension = shift;
    my %mimetypes = (
        '.jpg' => 'image/jpeg',
        '.JPG' => 'image/jpeg',
        '.jpeg' => 'image/jpeg',
        '.png' => 'image/png',
        '.gif' => 'image/gif',
        '.svg' => 'image/svg+xml',
        '.pdf' => 'application/pdf',
        '.ps'  => 'application/postscript',
    );
    if ( defined $mimetypes{$extension} ) {
        return $mimetypes{$extension};
    } else {
        return $extension;
    }
}

sub _get_extension {
    my $mimetype = shift;
    my %extensions = (
        'image/jpeg'             => '.jpg',
        'image/png'              => '.png',
        'image/gif'              => '.gif',
        'image/svg+xml'          => '.svg',
        'application/pdf'        => '.pdf',
        'application/postscript' => '.ps'
    );
    if ( defined $extensions{$mimetype} ) {
        return $extensions{$mimetype};
    } else {
        return $mimetype;
    }
}
1;