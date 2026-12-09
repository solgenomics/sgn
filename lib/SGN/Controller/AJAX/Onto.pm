=head1 NAME

SGN::Controller::AJAX::Onto - a REST controller class to provide the
backend for the SGN ontology browser

=head1 DESCRIPTION

Essentially provides four services: roots, children, parents, and
cache, that the SGN ontology browser relies on. Output is JSON, as a
list of hashes, that has the following keys: accession, has_children,
cvterm_name, cvterm_id, and for some functions, parent.

The ontologies that are displayed are the CVs marked visible in the cvprop
table (cvprop type 'cv_visible' with value 1), as returned by
CXGN::Onto->onto_root_namespaces(). Visibility is managed on the Manage
Ontologies page.

=head1 AUTHOR

Lukas Mueller <lam87@cornell.edu>

=head1 PUBLIC ACTIONS

=cut

package SGN::Controller::AJAX::Onto;

use Moose;
use SGN::Model::Cvterm;
use CXGN::Chado::Cvterm;
use CXGN::Onto;
use File::Spec;
use Data::Dumper;
use JSON;
use CXGN::Job;
use Encode;
use HTML::Entities qw(encode_entities);
use Cwd;

use namespace::autoclean;

BEGIN { extends 'Catalyst::Controller::REST' }

__PACKAGE__->config(
    default   => 'application/json',
    stash_key => 'rest',
    map       => { 'application/json' => 'JSON' },
   );

=head2 download_obo

Dumps a DB as a .obo file. Accepts db.name as an argument

=cut

sub download_obo: Path('/ajax/onto/download_obo') Args(1) {
    my $self = shift;
    my $c = shift;
    my $db_name = shift;

    my $dbhost = $c->config->{dbhost};
    my $dbname = $c->config->{dbname};
    my $dbuser = $c->config->{dbuser};
    my $dbpass = $c->config->{dbpass};
    my $basepath = $c->config->{basepath};

    my $sp_person_id = $c->user() ? $c->user->get_object()->get_sp_person_id() : undef;
    my $schema = $c->dbic_schema("Bio::Chado::Schema", undef, $sp_person_id);
    my $people_schema = $c->dbic_schema("CXGN::People::Schema", undef, $sp_person_id);

    my $temp_basedir = $c->config->{cluster_shared_tempdir};

    if (! -d "$temp_basedir/obo_downloads") {
        `mkdir $temp_basedir/obo_downloads`;
    }

    my $outdir = "$temp_basedir/obo_downloads";

    my $cmd = "perl ./bin/download_obo.pl -i $db_name -H $dbhost -D $dbname -U $dbuser -P $dbpass -o $outdir";

    print STDERR "Dumping OBO file at $outdir/$db_name.breedbase.obo\n";

    my $obo_downloader;

    eval {

        $obo_downloader = CXGN::Job->new({
            people_schema => $people_schema, 
            schema => $schema,
            dbhost => $dbhost,
            dbname => $dbname,
            dbuser => $dbuser,
            dbpass => $dbpass,
            basepath => $basepath,
            sp_person_id => $sp_person_id,
            cmd => $cmd,
            name => "$db_name ontology download",
            job_type => 'download',
            submit_page => $c->req->path
        });

        $obo_downloader->submit();

    };

    if ($@) {
        $c->stash->rest = {error => "An error occurred starting the download: $@"};
        return;
    }

    $obo_downloader->wait();

    $c->res->content_type('application/octet-stream');
    $c->res->header('Content-Disposition' => "attachment; filename=\"$db_name.obo\"");
    $c->res->body(do {
        open my $f, '<', "$outdir/$db_name.breedbase.obo" or die "Can't open file: $!";
        local $/; #this slurps a file I think
        <$f>;
    });
}

=head2 make_cvtermpath

Recomputes the transitive closure (the cvtermpath table) for a single
ontology, by running chado_tools/chado/bin/gmod_make_cvtermpath.pl as a
background job.

Accepts an ontology namespace (db.name), e.g. "CO_334". The cv to operate
on is derived from the namespace by joining db to dbxref on db_id, and
the first dbxref that has a cvterm to cvterm on dbxref_id, and taking
that cvterm's cv_id. There is only one cv per db.name, so any
cvterm-bearing dbxref of the db maps to the correct cv.

Returns the sp_job_id of the submitted job. The closure can take a long
time to compute on a large ontology, so the job is not waited on.

=cut

sub make_cvtermpath : Path('/ajax/onto/make_cvtermpath') Args(1) {
    my $self = shift;
    my $c = shift;
    my $namespace = shift;

    if (!$c->user()) {
        $c->stash->{rest} = { error => "You must be logged in to recompute an ontology's cvtermpath." };
        return;
    }

    if ($c->user->get_object->get_user_type() ne 'curator') {
        $c->stash->{rest} = { error => "You have insufficient privileges to recompute an ontology's cvtermpath." };
        return;
    }

    if (!defined($namespace)) {
        $c->stash->{rest} = { error => "An ontology namespace is required." };
        return;
    }

    # accept either the bare namespace ("CO_334") or the full root accession
    # ("CO_334:0000000") and normalize to the bare namespace.
    $namespace =~ s/^\s+|\s+$//g;
    $namespace =~ s/:.*$//;

    if (!$namespace) {
        $c->stash->{rest} = { error => "An ontology namespace is required." };
        return;
    }

    my $dbhost = $c->config->{dbhost};
    my $dbname = $c->config->{dbname};
    my $dbuser = $c->config->{dbuser};
    my $dbpass = $c->config->{dbpass};
    my $basepath = $c->config->{basepath};

    my $sp_person_id = $c->user->get_object()->get_sp_person_id();
    my $schema = $c->dbic_schema("Bio::Chado::Schema", undef, $sp_person_id);
    my $people_schema = $c->dbic_schema("CXGN::People::Schema", undef, $sp_person_id);

    # There is one db row per namespace, and one cv per namespace, so the cv
    # can be derived from any of the db's dbxrefs (assuming it has a cvterm).
    my $db = $schema->resultset('General::Db')->search(
        { 'upper(me.name)' => uc($namespace) }
        )->first();

    if (!$db) {
        $c->stash->{rest} = { error => "No db row found for ontology namespace $namespace. Cannot determine the cv name." };
        return;
    }

    my $dbxref = $db->search_related('dbxrefs',
        { 'cvterm.cvterm_id' => { '!=', undef } },
        { join => 'cvterm', rows => 1 }
        )->first();

    if (!$dbxref) {
        $c->stash->{rest} = { error => "No cvterms found for ontology namespace $namespace. Cannot determine the cv name." };
        return;
    }

    my $cv_name = $dbxref->cvterm->cv->name();
    my $cv_id = $dbxref->cvterm->cv_id();

    # Don't queue a second build for a cv that is already being built. The
    # script performs this check again when it starts, which is the check that
    # actually guards the table; this one is here so the user finds out now
    # instead of from a job that quietly exits.
    my $build_status;

    eval {
        $build_status = $schema->storage->dbh()->selectrow_hashref(
            "SELECT currently_building::int AS currently_building, build_start FROM public.cvtermpath_build WHERE cv_id = ?",
            undef,
            $cv_id
        );
    };

    if ($@) {
        $c->stash->{rest} = { error => "Could not check the cvtermpath build status for $cv_name: $@" };
        return;
    }

    if ($build_status && $build_status->{currently_building}) {
        $c->stash->{rest} = { error => "A transitive closure is already being built for $cv_name ($namespace), started at ".($build_status->{build_start} || 'an unknown time').". Please wait for it to finish before starting another one." };
        return;
    }

    my $script = File::Spec->catfile($basepath, 'bin', 'sgn_gmod_make_cvtermpath.pl');

    my $cmd = "perl $script -H $dbhost -D $dbname -d Pg -u $dbuser -p '$dbpass' -c '$cv_name'";

    my $sp_job_id;

    eval {
        my $job = CXGN::Job->new({
            people_schema => $people_schema,
            schema => $schema,
            dbhost => $dbhost,
            dbname => $dbname,
            dbuser => $dbuser,
            dbpass => $dbpass,
            basepath => $basepath,
            sp_person_id => $sp_person_id,
            cmd => $cmd,
            name => "$cv_name cvtermpath calculation",
            job_type => 'ontology_indexing',
            submit_page => $c->req->path
        });

        $sp_job_id = $job->submit();
    };

    if ($@) {
        $c->stash->{rest} = { error => "An error occurred submitting the cvtermpath job: $@" };
        return;
    }

    $c->stash->{rest} = {
        success => "Submitted a transitive closure calculation for $cv_name ($namespace).",
        sp_job_id => $sp_job_id,
        cv_name => $cv_name
    };
}

=head2 compose_trait

Creates a new term in the designated composed trait cv and links it to component terms through cvterm_relationship

=cut

sub compose_trait: Path('/ajax/onto/store_composed_term') Args(0) {

  my $self = shift;
  my $c = shift;

  if (!$c->user()) {
      $c->stash->{rest} = { error => 'You must be logged in to store composed terms.' };
      return;
  }

  #my @ids = $c->req->param("ids[]");
  #print STDERR "Ids array for composing in AJAX Onto = @ids\n";

  my $new_trait_names = decode_json( encode("utf8", $c->req->param("new_trait_names")) );
  my $term_type = $c->req->param("type") ? $c->req->param("type") : 'trait';
  #print STDERR Dumper $new_trait_names;
  my $new_terms;
  eval {
      my $onto = CXGN::Onto->new( { schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado') } );
      $new_terms = $onto->store_composed_term($new_trait_names, $term_type);
  };
  if ($@) {
      $c->stash->{rest} = { error => "An error occurred saving the new trait details: $@" };
  }
  else {
      my $message = '';
      my @names;
      foreach (@$new_terms){
          $message .= 'Saved new trait <a href="/cvterm/'.$_->[0].'/view">'.$_->[1].'</a><br>';
          push @names, $_->[1];
      }
      $c->stash->{rest} = { success => $message,
                            names => \@names };
  }

}

=head2 store_ontology_identifier

Creates a ontology identifier by adding an entry in the DB, cv, and cvterm tables.

=cut

sub store_ontology_identifier: Path('/ajax/onto/store_ontology_identifier') Args(0) {
    my $self = shift;
    my $c = shift;
    #print STDERR Dumper $c->req->params();

    my $user_id;
    my $user_name;
    my $user_role;
    my $session_id = $c->req->param("sgn_session_id");

    if ($session_id){
        my $dbh = $c->dbc->dbh;
        my @user_info = CXGN::Login->new($dbh)->query_from_cookie($session_id);
        if (!$user_info[0]){
            $c->stash->{rest} = {error=>'You must be logged in to create ontology!'};
            $c->detach();
        }
        $user_id = $user_info[0];
        $user_role = $user_info[1];
        my $p = CXGN::People::Person->new($dbh, $user_id);
        $user_name = $p->get_username;
    } else{
        if (!$c->user){
            $c->stash->{rest} = {error=>'You must be logged in to create ontology!'};
            $c->detach();
        }
        $user_id = $c->user()->get_object()->get_sp_person_id();
        $user_name = $c->user()->get_object()->get_username();
        $user_role = $c->user->get_object->get_user_type();
    }

    if ($user_role ne 'curator') {
        $c->stash->{rest} = {error =>  "You have insufficient privileges to add ontology." };
        $c->detach();
    }

    my $ontology_name = $c->req->param("ontology_name");
    my $ontology_description = $c->req->param("ontology_description");
    my $ontology_identifier = $c->req->param("ontology_identifier");
    my $ontology_type = $c->req->param("ontology_type");

    my %finish;
    if ($c->config->{allow_observation_variable_submission_interface}) {
        my $onto = CXGN::Onto->new( { schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado') } );
        my $return = $onto->store_ontology_identifier(
            $ontology_name,
            $ontology_description,
            $ontology_identifier,
            $ontology_type
        );
        if ($return->{error}) {
            $finish{error} = $return->{error};
        } elsif ($return->{success}) {
            $finish{success} = 'Saved new ontology <a href="/cvterm/'.$return->{new_term}->[0].'/view">'.$return->{new_term}->[1].'</a><br>';
        } else {
            $finish{error} = 'Something went wrong!';
        }
    } else {
        $finish{error} = 'On this database it is not allowed for users to add their own ontology! Please contact us!';
    }
    $c->stash->{rest} = \%finish;
}

=head2 store_trait_method_scale_observation_variable

Creates a new term in the designated observation variable cv and links it to component trait, method, and scale terms through cvterm_relationship. will create trait, method, and scale terms in their own ontologies if they need to be.

=cut

sub store_trait_method_scale_observation_variable: Path('/ajax/onto/store_trait_method_scale_observation_variable') Args(0) {
    my $self = shift;
    my $c = shift;
    #print STDERR Dumper $c->req->params();

    my $user_id;
    my $user_name;
    my $user_role;
    my $session_id = $c->req->param("sgn_session_id");

    if ($session_id){
        my $dbh = $c->dbc->dbh;
        my @user_info = CXGN::Login->new($dbh)->query_from_cookie($session_id);
        if (!$user_info[0]){
            $c->stash->{rest} = {error=>'You must be logged in to create observation variables!'};
            $c->detach();
        }
        $user_id = $user_info[0];
        $user_role = $user_info[1];
        my $p = CXGN::People::Person->new($dbh, $user_id);
        $user_name = $p->get_username;
    } else{
        if (!$c->user){
            $c->stash->{rest} = {error=>'You must be logged in to create observation variables!'};
            $c->detach();
        }
        $user_id = $c->user()->get_object()->get_sp_person_id();
        $user_name = $c->user()->get_object()->get_username();
        $user_role = $c->user->get_object->get_user_type();
    }

    if ($user_role ne 'curator') {
        $c->stash->{rest} = {error =>  "You have insufficient privileges to add observation variables." };
        $c->detach();
    }

    my $selected_observation_variable_db_id = $c->req->param("selected_observation_variable_db_id");
    my $new_observation_variable_name = $c->req->param("new_observation_variable_name");
    my $new_observation_variable_definition = $c->req->param("new_observation_variable_definition");
    my $selected_trait_db_id = $c->req->param("selected_trait_db_id");
    my $selected_trait_cvterm_id = $c->req->param("selected_trait_cvterm_id");
    my $new_trait_name = $c->req->param("new_trait_name");
    my $new_trait_definition = $c->req->param("new_trait_definition");
    my $selected_method_db_id = $c->req->param("selected_method_db_id");
    my $selected_method_cvterm_id = $c->req->param("selected_method_cvterm_id");
    my $new_method_name = $c->req->param("new_method_name");
    my $new_method_definition = $c->req->param("new_method_definition");
    my $selected_scale_db_id = $c->req->param("selected_scale_db_id");
    my $selected_scale_cvterm_id = $c->req->param("selected_scale_cvterm_id");
    my $new_scale_name = $c->req->param("new_scale_name");
    my $new_scale_definition = $c->req->param("new_scale_definition");
    my $new_scale_format = $c->req->param("new_scale_format");
    my $new_scale_minumum = $c->req->param("new_scale_minimum");
    my $new_scale_maximum = $c->req->param("new_scale_maximum");
    my $new_scale_default = $c->req->param("new_scale_default");
    my $new_scale_categories = $c->req->param("new_scale_categories");

    my %finish;
    if ($c->config->{allow_observation_variable_submission_interface}) {
        my $onto = CXGN::Onto->new( { schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado') } );
        my $return = $onto->store_observation_variable_trait_method_scale(
            $selected_observation_variable_db_id,
            $new_observation_variable_name,
            $new_observation_variable_definition,
            $selected_trait_db_id,
            $selected_trait_cvterm_id,
            $new_trait_name,
            $new_trait_definition,
            $selected_method_db_id,
            $selected_method_cvterm_id,
            $new_method_name,
            $new_method_definition,
            $selected_scale_db_id,
            $selected_scale_cvterm_id,
            $new_scale_name,
            $new_scale_definition,
            $new_scale_format,
            $new_scale_minumum,
            $new_scale_maximum,
            $new_scale_default,
            $new_scale_categories
        );
        if ($return->{error}) {
            $finish{error} = $return->{error};
        } elsif ($return->{success}) {
            $finish{success} = 'Saved new observation variable <a href="/cvterm/'.$return->{new_term}->[0].'/view">'.$return->{new_term}->[1].'</a><br>';
        } else {
            $finish{error} = 'Something went wrong!';
        }
    } else {
        $finish{error} = 'On this database it is not allowed for users to add their own observation variables! Please contact us!';
    }
    $c->stash->{rest} = \%finish;
}

=head2 get_populated_ontologies

Returns the ontologies that have cvterms loaded in this database, as
returned by CXGN::Onto->get_populated_ontologies(): a hash in the form
db.name => { cv_id => cv.name }.

On failure, returns { error => $message }.

=cut

sub get_populated_ontologies: Path('/ajax/onto/get_populated_ontologies') Args(0) {
    my $self = shift;
    my $c = shift;

    my $ontologies;
    eval {
        my $onto = CXGN::Onto->new( { schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado') } );
        $ontologies = $onto->get_populated_ontologies();
    };
    if ($@) {
        my $error = $@;
        $error =~ s/\s+$//;
        print STDERR "Error in get_populated_ontologies: $error\n";
        $c->stash->{rest} = { error => $error };
        return;
    }

    $c->stash->{rest} = $ontologies;
}

=head2 get_cv_root_nodes

Public Path: /ajax/onto/get_cv_root_nodes

GET parameters: cv_ids (list of cv_ids, separated by commas and/or whitespace)

Returns the root nodes of the visible cvs among those requested, from
CXGN::Onto->get_cv_root_nodes(), in the same format as /ajax/onto/roots
(a list of { accession, cvterm_name, cvterm_id, has_children, relationship })
so they can be handed straight to the ontology browser.

On failure, returns { error => $message }. Requires login.

=cut

sub get_cv_root_nodes: Path('/ajax/onto/get_cv_root_nodes') Args(0) {
    my $self = shift;
    my $c = shift;

    if (!$c->user()) {
        $c->stash->{rest} = { error => "You must be logged in to view ontology root nodes." };
        return;
    }

    my $cv_ids = $self->_parse_cv_ids($c);
    if (!$cv_ids || !@$cv_ids) {
        $c->stash->{rest} = { error => "cv_ids must be a list of cv_ids." };
        return;
    }

    $self->_stash_cv_roots($c, $cv_ids);
}

=head2 marker_metadata_trait_ontology_root

Public Path: /ajax/onto/marker_metadata_trait_ontology_root

The trait ontology term whose child variables can be used to annotate genetic
marker data (see CXGN::Onto::marker_metadata_trait_ontology_root).

GET: returns { root => 'name|DB:accession' }, or { root => undef } if no term
is marked. Requires login.

POST parameters: cvterm_id (of a term of a trait ontology)

Makes the term the marker metadata trait ontology root (see
CXGN::Onto::set_marker_metadata_trait_ontology_root). There is only ever one:
the previous root loses the mark in the same transaction. Returns
{ success => 1, root => 'name|DB:accession' }. Requires curator privileges.

On failure, both return { error => $message }.

=cut

sub marker_metadata_trait_ontology_root : Path('/ajax/onto/marker_metadata_trait_ontology_root') : ActionClass('REST') { }

sub marker_metadata_trait_ontology_root_GET {
    my ($self, $c) = @_;

    if (!$c->user()) {
        $c->stash->{rest} = { error => "You must be logged in to view the marker metadata trait ontology root." };
        return;
    }

    my $onto = CXGN::Onto->new({ schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado') });
    $c->stash->{rest} = { root => $onto->marker_metadata_trait_ontology_root() };
}

sub marker_metadata_trait_ontology_root_POST {
    my ($self, $c) = @_;

    if (!$c->user()) {
        $c->stash->{rest} = { error => "You must be logged in to change the marker metadata trait ontology root." };
        return;
    }
    if (!$c->user()->check_roles('curator')) {
        $c->stash->{rest} = { error => "You must have curator privileges to change the marker metadata trait ontology root." };
        return;
    }

    my $cvterm_id = $c->req->param('cvterm_id');
    my $sp_person_id = $c->user()->get_object()->get_sp_person_id();
    my $schema = $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado', $sp_person_id);
    my $onto = CXGN::Onto->new({ schema => $schema });

    # Dies if the cvterm_id isn't a valid term of a trait ontology
    eval { $onto->set_marker_metadata_trait_ontology_root($cvterm_id) };
    if (my $error = $@) {
        chomp $error;
        print STDERR "Error setting the marker metadata trait ontology root to cvterm_id ".($cvterm_id // '').": $error\n";
        $c->stash->{rest} = { error => $error };
        return;
    }

    $c->stash->{rest} = { success => 1, root => $onto->marker_metadata_trait_ontology_root() };
}

=head2 trait_ontology_term_autocomplete

Public Path: /ajax/onto/trait_ontology_term_autocomplete

GET parameters: term (search text)

Autocompletes the terms of trait ontologies that can be made the marker
metadata trait ontology root (see CXGN::Onto::search_trait_ontology_terms),
in jQuery UI autocomplete format: a list of
{ label => 'name|DB:accession (cv name)', value => 'name|DB:accession', cvterm_id }.
Requires login.

=cut

sub trait_ontology_term_autocomplete : Path('/ajax/onto/trait_ontology_term_autocomplete') : ActionClass('REST') { }

sub trait_ontology_term_autocomplete_GET {
    my ($self, $c) = @_;

    if (!$c->user()) {
        $c->stash->{rest} = { error => "You must be logged in to search trait ontology terms." };
        return;
    }

    my $onto = CXGN::Onto->new({ schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado') });
    my $terms = $onto->search_trait_ontology_terms($c->req->param('term'));
    $c->stash->{rest} = [ map {
        my $value = $_->{name} . '|' . $_->{accession};
        +{ label => "$value ($_->{cv_name})", value => $value, cvterm_id => $_->{cvterm_id} }
    } @$terms ];
}

# Parses the cv_ids request parameter (cv_ids separated by commas and/or whitespace).
# Returns an arrayref (empty if the parameter is absent), or undef if any entry is not a number.
sub _parse_cv_ids {
    my ($self, $c) = @_;
    my @cv_ids = grep { length } split /[\s,]+/, ($c->req->param('cv_ids') // '');
    return undef if grep { !/^\d+$/ } @cv_ids;
    return \@cv_ids;
}

# cv_ids of every CV marked visible
sub _visible_cv_ids {
    my ($self, $c) = @_;
    my $onto = CXGN::Onto->new( { schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado') } );
    return [ keys %{ $onto->onto_root_namespaces() } ];
}

# Stashes the browser-format root nodes of the visible cvs among $cv_ids, or an error.
sub _stash_cv_roots {
    my ($self, $c, $cv_ids) = @_;

    my $schema = $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado');

    my @roots;
    eval {
        my $onto = CXGN::Onto->new( { schema => $schema } );
        foreach my $root ($onto->get_cv_root_nodes($cv_ids)) {
            my ($cv_id, $name, $cvterm_id) = @$root;
            my $cvterm = $schema->resultset('Cv::Cvterm')->find({ cvterm_id => $cvterm_id });
            push @roots, $self->flatten_node($cvterm, undef) if $cvterm;
        }
    };
    if ($@) {
        my $error = $@;
        $error =~ s/\s+$//;
        print STDERR "Error retrieving cv root nodes: $error\n";
        $c->stash->{rest} = { error => $error };
        return;
    }

    $c->stash->{rest} = [ sort { $a->{accession} cmp $b->{accession} } @roots ];
}

=head2 get_trait_from_exact_components

searches for and returns (if found) a composed trait that contains the exact components supplied

=cut

sub get_trait_from_exact_components: Path('/ajax/onto/get_trait_from_exact_components') Args(0) {

  my $self = shift;
  my $c = shift;
  my @component_ids = $c->req->param("ids[]");
  my $schema = $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado');

  my $trait_id = SGN::Model::Cvterm->get_trait_from_exact_components($schema, \@component_ids);
  if (!$trait_id) {
    $c->stash->{rest} = { error => "No exact matches found."};
  }
  else {
    $c->stash->{rest} = { trait_id => $trait_id };
  }
}

=head2 get_trait_from_component_categories

searches for and returns traits that contain one of the ids from each id category supplied

=cut

sub get_traits_from_component_categories: Path('/ajax/onto/get_traits_from_component_categories') Args(0) {

  my $self = shift;
  my $c = shift;
  my $schema = $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado');
  my @allowed_composed_cvs = @{ CXGN::Onto->new({ schema => $schema })->composable_cvs() };
  my $composable_cvterm_delimiter = $c->config->{composable_cvterm_delimiter};
  my $composable_cvterm_format = $c->config->{composable_cvterm_format};
  my @object_ids = $c->req->param("object_ids[]");
  my @attribute_ids = $c->req->param("attribute_ids[]");
  my @method_ids = $c->req->param("method_ids[]");
  my @unit_ids = $c->req->param("unit_ids[]");
  my @trait_ids = $c->req->param("trait_ids[]");
  my @tod_ids = $c->req->param("tod_ids[]");
  my @toy_ids = $c->req->param("toy_ids[]");
  my @tiy_ids = $c->req->param("tiy_ids[]");
  my @gen_ids = $c->req->param("gen_ids[]");
  my @evt_ids = $c->req->param("evt_ids[]");
  my @meta_ids = $c->req->param("meta_ids[]");

  print STDERR "Obj ids are @object_ids\n Attr ids are @attribute_ids\n Method ids are @method_ids\n unit ids are @unit_ids\n trait ids are @trait_ids\n tod ids are @tod_ids\n toy ids are @toy_ids\n tiy ids are @tiy_ids\n gen ids are @gen_ids\n evt ids are @evt_ids\n metadata ids are @meta_ids\n";
  my $traits = SGN::Model::Cvterm->get_traits_from_component_categories($schema, \@allowed_composed_cvs, $composable_cvterm_delimiter, $composable_cvterm_format, {
      object => \@object_ids,
      attribute => \@attribute_ids,
      method => \@method_ids,
      unit => \@unit_ids,
      trait => \@trait_ids,
      tod => \@tod_ids,
      toy => \@toy_ids,
      tiy => \@tiy_ids,
      gen => \@gen_ids,
      evt => \@evt_ids,
      meta => \@meta_ids,
  });

  if (!$traits) {
    $c->stash->{rest} = { error => "No matches found."};
  }
  else {
    $c->stash->{rest} = {
      existing_traits => $traits->{existing_traits},
      new_traits => $traits->{new_traits}
    };
  }
}


=head2 children

Public Path: /<ns>/children

L<Catalyst::Action::REST> action.

Provides a list of child terms, each child term being a hashref (or
equivalent) with keys accession, cvterm_name, cvterm_id, has_children,
and relationship.

=cut

sub children : Local : ActionClass('REST') { }

sub children_GET {
    my ( $self, $c ) = @_;
    my $schema = $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado');

    my ($db_name, $accession) = split ":", $c->request->param('node');

    my $db = $schema->resultset('General::Db')->search({ 'UPPER(name)' => uc($db_name) })->first();
    my $dbxref = $db->find_related('dbxrefs', { accession => $accession });

    my $cvterm = $dbxref->cvterm;

    my $cvrel_rs = $cvterm->children(); # returns a result set

    my @response_list = ();
    while (my $cvrel_row = $cvrel_rs->next()) {
        my $relationship_node = $cvrel_row->type();
        my $child_node = $cvrel_row->subject();

        #only report back children of the same cv namespace
      #  if ($child_node->cv_id() != $cvterm->cv_id()) {
      #      next();
      #  }

        my $responsehash = $self->flatten_node($child_node, $relationship_node);
        push @response_list, $responsehash;
    }
    @response_list = sort { lc $a->{cvterm_name} cmp lc $b->{cvterm_name} } @response_list;
    $c->stash->{rest} = \@response_list;
}


=head2 parents

Public Path: /<ns>/parents

L<Catalyst::Action::REST> action.

Returns a list of hashes with parents information in json, a list of
hashrefs with the keys: accession, relationship, has_children, cvterm_id
and cvterm_name.

=cut

sub parents  : Local : ActionClass('REST') { }

sub parents_GET  {
    my ($self, $c) = @_;

    my $schema = $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado');

    my ($db_name, $accession) = split ":", $c->request->param('node');
    my $dbxref;
    my %response;
    my $db = $schema->resultset('General::Db')->search(
	{ 'upper(me.name)'   => uc($db_name),
	  'cvterm.name'      => {'!=', undef },
	  'dbxrefs.accession' => $accession
	},
	{join   =>  { 'dbxrefs'  => 'cvterm' }
	}
	);
    my $db_id;

    if ($db->count() == 0) {
        $c->stash->{rest} = { error => "The term $db_name:$accession does not exist." };
        $c->detach();
    }
    
    if (!$db || !$accession) {
	#not sure we need here to send an error key, since cache is usually called after parents (? )
	$response{error} = "Did not pass a legal ontology term ID! ( $db_name : $accession)";
	$c->stash->{rest} = \%response;
	return;
    } elsif ( $db->count > 1 ) {
	$response{error} = "Found more than one db row for  db.name $db_name : check your database";
	$c->stash->{rest} = \%response;
	return;
    }
    $db_id=$db->next->db_id;
    my $sql = 'IS NOT NULL ';
    my $dbxref_rs = $schema->resultset('General::Dbxref')->search(
	{ 'me.accession' => $accession,
	  'db_id'       => $db_id,
	  'cvterm.cvterm_id' => \$sql

	},
	{ join =>  'cvterm'    },
	);

    if ($dbxref_rs->count >1 ) {
	while (my $d = $dbxref_rs->next() ) { print STDERR "DBXREF = " . $d->dbxref_id . " CVTERM = " . $d->cvterm->cvterm_id . "NAME = " . $d->cvterm->name . " \n\n" ; }
	$response{error} = "Found more than one dbxref row for  accession  $accession : check your database";
	$c->stash->{rest} = \%response;
	return;
    } else {
	$dbxref = $dbxref_rs->next();
    }
    #print STDERR "***Onto.pm:   My db_name  = $db_name , accession = $accession, db = " . $db_name . "db id = " . $db_id . " cvterm = " . $dbxref->cvterm->cvterm_id . "\n\n";
    if (!$dbxref) {
        $response{error} = "Could not find term $db_name : $accession in the database! Check your input and try again";
        $c->stash->{rest} = \%response;
        return;
    }
    my $cvterm = $dbxref->cvterm;

    my @response_list = ();
    if ($cvterm) {
        my $parents_rs = $cvterm->recursive_parents(); # returns a result set
        while (my $parent = $parents_rs->next()) {
            #only report back children of the same cv namespace
            if ($parent->cv_id() != $cvterm->cv_id()) {
                next();
            }
            my $responsehash = $self->flatten_node($parent, undef);
            push @response_list, $responsehash;
        }
    } else {
        $response{error} = "Could not find term $db_name : $accession in the database! Check your input and try again. THIS MAY BE AN INTERNAL DATABASE PROBLEM! Please contact sgn-feedback\@sgn.cornell.edu for help.";
        $c->stash->{rest} = \%response;
        return;
    }
    $c->stash->{rest} = \@response_list;
}

=head2 menu

 Usage:
 Desc:
 Ret:
 Args:
 Side Effects:
 Example:

=cut

sub menu  : Local : ActionClass('REST') { }

sub menu_GET  {
    my $self = shift;
    my $c = shift;

    my $namespaces;
    eval {
        my $onto = CXGN::Onto->new( { schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado') } );
        $namespaces = $onto->onto_root_namespaces();
    };
    if ($@) {
        my $error = $@;
        $error =~ s/\s+$//;
        print STDERR "Error in menu: $error\n";
        $c->stash->{rest} = { error => $error };
        return;
    }

    # One option per visible cv (the search is by cv_id), labelled "cv_name (db_name)"
    my $menu = '<select class="form-control" name="cv_select">';
    foreach my $cv_id (sort { $namespaces->{$a}->{db_name} cmp $namespaces->{$b}->{db_name}
                              || lc($namespaces->{$a}->{cv_name}) cmp lc($namespaces->{$b}->{cv_name}) } keys %$namespaces) {
        my $label = encode_entities("$namespaces->{$cv_id}->{cv_name} ($namespaces->{$cv_id}->{db_name})");
        $menu .= qq { <option value="$cv_id">$label</option>\n };
    }
    $menu .= "</select>\n";
    $c->stash->{rest} = [ $menu ];

}




=head2 roots

Public Path: /<ns>/roots

L<Catalyst::Action::REST> action.

Provides the roots for drawing the ontology browser. Only CVs marked visible
(cvprop cv_visible = 1) contribute roots.

Query/Body Params:

  cv_ids: optional, cv_ids separated by commas and/or whitespace
          (for example, "4 7 8 9"). If not provided, the roots of every
          visible CV are returned.

=cut

sub roots    : Local : ActionClass('REST') { }

sub roots_GET {
    my $self = shift;
    my $c = shift;

    my $cv_ids = $self->_parse_cv_ids($c);
    if (!$cv_ids) {
        $c->stash->{rest} = { error => "cv_ids must be a list of cv_ids." };
        return;
    }

    if (!@$cv_ids) {
        eval { $cv_ids = $self->_visible_cv_ids($c); };
        if ($@) {
            my $error = $@;
            $error =~ s/\s+$//;
            print STDERR "Error in roots: $error\n";
            $c->stash->{rest} = { error => $error };
            return;
        }
        if (!@$cv_ids) {
            $c->stash->{rest} = [];
            return;
        }
    }

    $self->_stash_cv_roots($c, $cv_ids);
}

=head2 match

Public Path: /<ns>/match

L<Catalyst::Action::REST> action.

Searches term names, synonyms and definitions within visible CVs.

Query/Body Params:

  cv_ids: optional, cv_ids separated by commas and/or whitespace. Hidden CVs
          are ignored. If not provided, all visible CVs are searched.
  term_name

=cut

sub match    : Local : ActionClass('REST') { }

sub match_GET {
    my $self = shift;
    my $c    = shift;
    my $term_name = $c->request->param("term_name") // '';

    my $requested = $self->_parse_cv_ids($c);
    if (!$requested) {
        $c->stash->{rest} = { error => "cv_ids must be a list of cv_ids." };
        return;
    }

    my $visible;
    eval { $visible = $self->_visible_cv_ids($c); };
    if ($@) {
        my $error = $@;
        $error =~ s/\s+$//;
        print STDERR "Error in match: $error\n";
        $c->stash->{rest} = { error => $error };
        return;
    }

    my @cv_ids = @$visible;
    if (@$requested) {
        my %is_visible = map { $_ => 1 } @$visible;
        @cv_ids = grep { $is_visible{$_} } @$requested;
    }
    if (!@cv_ids) {
        $c->stash->{rest} = [];
        return;
    }
    my $placeholder = join(',', ('?') x @cv_ids);

    my $schema = $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado');
    my $query = "SELECT distinct cvterm.cvterm_id as cvterm_id  , cv.name as cv_name , cvterm.name as cvterm_name , db.name || ':' || dbxref.accession as accession
                FROM db
               JOIN dbxref USING (db_id ) JOIN cvterm USING (dbxref_id)
               JOIN cv USING (cv_id )
               LEFT JOIN cvtermsynonym USING (cvterm_id )
               WHERE cv.cv_id IN ($placeholder) AND (cvterm.name ilike ? OR cvtermsynonym.synonym ilike ? OR cvterm.definition ilike ?) AND cvterm.is_obsolete = 0
GROUP BY cvterm.cvterm_id,cv.name, cvterm.name, dbxref.accession, db.name ";
    my $sth= $schema->storage->dbh->prepare($query);
    $sth->execute(@cv_ids, "\%$term_name\%", "\%$term_name\%", "\%$term_name\%");
    my @response_list;
    while  (my $hashref = $sth->fetchrow_hashref ) {
        push @response_list, $hashref;
    }
    $c->stash->{rest} = \@response_list;
}

=head2 cache

Public Path: /<ns>/cache

L<Catalyst::Action::REST> action.

Provides a list of parents and their direct children in a denormalized
list. The parameter node is used to determine all the children that
need to be cached for the parentage view to render fast (without
having to call the children ajax function).

=cut

sub cache    : Local : ActionClass('REST') { }

sub cache_GET {
    my $self =shift;
    my $c = shift;

    $self->{duplicates} = {};
    $self->{cache_list} = [];

    my $schema = $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado');
    my %response;
    my ($db_name, $accession) = split ":", $c->request->param('node');
    if (!$db_name || !$accession) {
        $response{error} = "Looks like you passed an illegal ontology term ID ! ($db_name : $accession) Please try again.";
        $c->stash->{rest} = \%response;
        return;
    }

###############
    my $db = $schema->resultset('General::Db')->search(
	{ 'upper(me.name)'   => uc($db_name),
	  'cvterm.name'      => {'!=', undef },
	  'dbxrefs.accession' => $accession
	},
	{join   =>  { 'dbxrefs'  => 'cvterm' }
	}
	);
    my ($db_id, $dbxref);
    $db_id=$db->next->db_id;
    my $sql = 'IS NOT NULL ';
    my $dbxref_rs = $schema->resultset('General::Dbxref')->search(
	{ 'me.accession' => $accession,
	  'db_id'       => $db_id,
	  'cvterm.cvterm_id' => \$sql

	},
	{ join =>  'cvterm'    },
	);

    if ($dbxref_rs->count >1 ) {
	while (my $d = $dbxref_rs->next() ) { print STDERR "DBXREF = " . $d->dbxref_id . " CVTERM = " . $d->cvterm->cvterm_id . "NAME = " . $d->cvterm->name . " \n\n" ; }
	$response{error} = "Found more than one dbxref row for  accession  $accession : check your database";
	$c->stash->{rest} = \%response;
	return;
    } else {
	$dbxref = $dbxref_rs->next();
    }
    if (!$dbxref) {
	$response{error} = "Did not find ontology term $db_name : $accession in the database. Please try again. If you think this term should exist please contact sgn-feedback\@sgn.cornell.edu";
	$c->stash->{rest} = \%response;
	return;
    }
    ######################
    my $cvterm = $dbxref->cvterm;
    if (!$cvterm) {
        $response{error} = "Did not find ontology term $db_name : $accession in the database. This may be an internal database issue. Please contact sgn-feedback\@sgn.cornell.edu and we will fix this error ASAP";
        $c->stash->{rest} = \%response;
        return;
    }
    my $parents_rs = $cvterm->recursive_parents(); # returns a result set
    if (!$parents_rs->next) {
        $response{error} = "did not find recursive parents for cvterm " . $cvterm->name;
        $c->stash->{rest} = \%response;
        return;
    }

#    $self->add_cache_list(undef, $cvterm, $cvterm->type());
    while (my $p = $parents_rs->next()) {
        my $children_rs = $p->children();
        while (my $rel_rs = $children_rs->next()) { # returns a list of cvterm rows
            my $child = $rel_rs->subject();
            $self->add_cache_list($p, $child, $rel_rs->type());
        }
    }
    $c->stash->{rest} = $self->{cache_list};
}


=head1 PRIVATE ACTIONS

=head2 add_cache_list

Private action.

Adds an entry to the cache list.

Argsuments: 3 cvterm row objects: Parent, child, relationship

=cut

sub add_cache_list :Private {
    my $self = shift;
    my $parent = shift; # object
    my $child  = shift; # object
    my $relationship = shift; #object

    my $unique_hashkey = $parent->cvterm_id()." ".$child->cvterm_id();
    if (exists($self->{duplicates}->{$unique_hashkey})) {
        return;
    }

    $self->{duplicates}->{$unique_hashkey}++;

    my $hashref = $self->flatten_node($child, $relationship);
    ###$hashref->{parent} = $parent->get_full_accession();

    my $dbxref = $parent->dbxref();
    my $parent_accession = $dbxref->db()->name().":".$dbxref->accession();
    $hashref->{parent} = $parent_accession;
    ##print STDERR "Adding to cache list: parent=$parent. child=$child\n";
    push @{$self->{cache_list}}, $hashref;

}

### used for cvterm resultset
sub flatten_node {
    my $self = shift;
    my $node_row = shift;
    my $rel_row = shift;

    my $has_children = 0;
    if ($node_row->children()->first()) {
        $has_children = 1;
    }

    my $rel_name = "";
    if ($rel_row) {
        $rel_name = $rel_row->name();
    }

    my $dbxref = $node_row->dbxref();

    my $hashref =
    { accession    => $dbxref->db->name().":".$dbxref->accession,
      cvterm_name  => $node_row->name(),
      cvterm_id    => $node_row->cvterm_id(),
      has_children => $has_children,
      relationship => $rel_name,
    };
}

1;
