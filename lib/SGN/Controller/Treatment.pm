package SGN::Controller::Treatment;

use Moose;
use CXGN::Cvterm;
use CXGN::Onto;

BEGIN { extends 'Catalyst::Controller'; }

sub treatment_design_page : Path('/treatments/design/') Args(0) {
    my $self = shift;
    my $c = shift;

    my $sp_person_id = $c->user() ? $c->user->get_object()->get_sp_person_id() : undef;
    my $schema = $c->dbic_schema("Bio::Chado::Schema", undef, $sp_person_id);

    if (!($c->user() && $c->user->check_roles('curator'))) {
        $c->stash->{template} = '/site/error/permission_denied.mas';
        return;
    }

    # The experiment treatment ontology (set in cvprop) must be marked editable
    my $onto = CXGN::Onto->new({ schema => $schema });
    my $editable_treatment_ontologies = $onto->editable_ontologies_of_type('experiment_treatment_ontology');
    my ($db_name) = sort grep { defined $_ } map { $_->{db_name} } values %$editable_treatment_ontologies;

    if ($db_name) {
        $c->stash(
            template => '/tools/treatment_designer.mas',
            db_name => $db_name,
            cv_ids  => join(",", $onto->visible_cv_ids_for_db_names([ $db_name ])),
        );
    } else {
        $c->stash->{template} = '/site/error/permission_denied.mas';
    }
}

1;