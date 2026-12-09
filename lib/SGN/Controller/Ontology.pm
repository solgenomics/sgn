
package SGN::Controller::Ontology;

use CXGN::Chado::Cvterm;
use CXGN::People::Roles;
use URI::FromHash 'uri';
use CXGN::Page::FormattingHelpers qw | simple_selectbox_html |;
use CXGN::Onto;
use Data::Dumper;
use Sort::Naturally;

use Moose;

BEGIN { extends 'Catalyst::Controller' };
with 'Catalyst::Component::ApplicationAttribute';


sub onto_browser : Path('/tools/onto') :Args(0) {
    my $self = shift;
    my $c = shift;

    # Roots default to every visible cv (see /ajax/onto/roots). An optional
    # db_name parameter restricts the text search to that db's visible cvs.
    my $db_name = $c->req->param("db_name");
    if ($db_name) {
        my $onto = CXGN::Onto->new( { schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado') } );
        $c->stash->{search_cv_ids} = join(",", $onto->visible_cv_ids_for_db_names([ $db_name ]));
    }
    $c->stash->{expand} = $c->req->param("expand");

    $c->stash->{template} = '/ontology/standalone.mas';

}

sub compose :Path('/tools/compose') :Args(0) {
    my $self = shift;
    my $c = shift;
    $c->forward('compose_trait');
}

sub compose_trait : Path('/tools/compose_trait') :Args(0) {
    my $self = shift;
    my $c = shift;

    if (!$c->user()) {
      # redirect to login page
      $c->res->redirect( uri( path => '/user/login', query => { goto_url => $c->req->uri->path_query } ) );
      return;
    }
    my $variable_conf = $c->config->{composable_variables};
    my $sp_person_id = $c->user() ? $c->user->get_object()->get_sp_person_id() : undef;
    my $onto = CXGN::Onto->new( { schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado', $sp_person_id) } );
    my %html_hash;
    foreach my $name (@{ $onto->composable_cvs() }) {
        # the page fills the time panels itself, from the children of their root terms
        next if $onto->is_time_composable_cv($name);
        $html_hash{ $onto->composable_cv_cvtype($name) } = _component_select_html($onto, $name, $variable_conf, 'trait');
    }

    $c->stash->{object_select} = $html_hash{'object_ontology'};
    $c->stash->{attribute_select} = $html_hash{'attribute_ontology'};
    $c->stash->{method_select} = $html_hash{'method_ontology'};
    $c->stash->{unit_select} = $html_hash{'unit_ontology'};
    $c->stash->{trait_select} = $html_hash{'trait_ontology'};
    $c->stash->{meta_select} = $html_hash{'metadata_ontology'};

    $c->stash->{composable_cvs_allowed_combinations} = $c->config->{composable_cvs_allowed_combinations};
    # root terms whose children make up the time and metadata panels ('name|DB:accession', or undef)
    foreach my $name (qw(tod toy tiy gen evt meta)) {
        $c->stash->{"composable_${name}_root_cvterm"} = $onto->composable_cv_root_cvterm($name);
    }
    $c->stash->{user} = $c->user();
    $c->stash->{template} = '/ontology/compose_trait.mas';

}

sub compose_treatment : Path('/tools/compose_treatment') :Args(0) {
    my $self = shift;
    my $c = shift;

    if (!$c->user()) {
      # redirect to login page
      $c->res->redirect( uri( path => '/user/login', query => { goto_url => $c->req->uri->path_query } ) );
      return;
    }
    my $variable_conf = $c->config->{composable_variables};
    my $sp_person_id = $c->user() ? $c->user->get_object()->get_sp_person_id() : undef;
    my $onto = CXGN::Onto->new( { schema => $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado', $sp_person_id) } );
    my %html_hash;
    foreach my $name (@{ $onto->composable_cvs() }) {
        # the page fills the time panels itself, from the children of their root terms
        next if $onto->is_time_composable_cv($name);
        $html_hash{ $onto->composable_cv_cvtype($name) } = _component_select_html($onto, $name, $variable_conf, 'experiment_treatment');
    }

    $c->stash->{object_select} = $html_hash{'object_ontology'};
    $c->stash->{attribute_select} = $html_hash{'attribute_ontology'};
    $c->stash->{method_select} = $html_hash{'method_ontology'};
    $c->stash->{unit_select} = $html_hash{'unit_ontology'};
    $c->stash->{treatment_select} = $html_hash{'experiment_treatment_ontology'};
    $c->stash->{meta_select} = $html_hash{'metadata_ontology'};

    $c->stash->{composable_cvs_allowed_combinations} = $c->config->{composable_cvs_allowed_combinations};
    # root terms whose children make up the time and metadata panels ('name|DB:accession', or undef)
    foreach my $name (qw(tod toy tiy gen evt meta)) {
        $c->stash->{"composable_${name}_root_cvterm"} = $onto->composable_cv_root_cvterm($name);
    }
    $c->stash->{user} = $c->user();
    $c->stash->{template} = '/ontology/compose_treatment.mas';

}

# The html for one component panel of the composer pages: a "Pick an Ontology"
# box if more than one cv is assigned the component's cvtype (its change handler
# then loads the terms through /ajax/html/select/trait_components), otherwise the
# terms of the one cv. The $variable_name component lists its variables instead
# when the composable_variables config is set. Returns undef if no cv is assigned.
sub _component_select_html {
    my ($onto, $name, $variable_conf, $variable_name) = @_;
    my $cv_type = $onto->composable_cv_cvtype($name);

    my @choices = $onto->get_ontology_choices($cv_type);
    return undef if !@choices;

    if (@choices > 1) {
        return simple_selectbox_html(
            name => $name."_root_select",
            id => $name."_root_select",
            choices => \@choices,
            class   => "form-control",
            size => '10',
            default => 'Pick an Ontology'
        );
    }

    my $cv_id = $choices[0][0];
    my @components = ($name eq $variable_name && $variable_conf && $variable_conf == 1)
        ? $onto->get_variables($cv_id)
        : $onto->get_terms($cv_id);

    return simple_selectbox_html(
        name => $name."_select",
        multiple => 1,
        id => $name."_select",
        choices => \@components,
        size => '10'
    );
}

1;
