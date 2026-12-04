package SGN::Controller::Trait;

use Moose;
use Data::Dumper;
use CXGN::Onto;
use CXGN::Cvterm;

BEGIN { extends 'Catalyst::Controller'; }

sub trait_design_page : Path('/traits/design/') Args(0) {
    my $self = shift;
    my $c = shift;

    my $sp_person_id = $c->user() ? $c->user->get_object()->get_sp_person_id() : undef;
    my $schema = $c->dbic_schema("Bio::Chado::Schema", undef, $sp_person_id);

    if (!($c->user() && $c->user->check_roles('curator'))) {
        $c->stash->{template} = '/site/error/permission_denied.mas';
        return;
    }

    my $ontology_obj = CXGN::Onto->new({
        schema => $schema
    });

    # db names of the trait ontologies (set in cvprop) that are marked editable
    my $editable_trait_ontologies = $ontology_obj->editable_ontologies_of_type('trait_ontology');
    my %seen; # several cvs could share a db, but it should only be listed once
    my @editable_dbnames = sort grep { defined $_ && !$seen{$_}++ } map { $_->{db_name} } values %$editable_trait_ontologies;

    if (@editable_dbnames) {
        $c->stash(
            template => '/tools/trait_designer.mas',
            db_names => join(",",@editable_dbnames),
            cv_ids   => join(",", $ontology_obj->visible_cv_ids_for_db_names(\@editable_dbnames)),
        );
    } else {
        $c->stash->{template} = '/site/error/permission_denied.mas';
    }
}

1;