package SGN::Controller::TrialAllocation;

use Moose;
use URI::FromHash qw | uri |;
use CXGN::BreedersToolbox::Projects;

BEGIN { extends 'Catalyst::Controller' };


sub trial_field_index :Path('/tools/trialallocation') Args(0) { 

    my $self = shift;
    my $c = shift;

    if (!$c->user()) { 
	$c->res->redirect( uri( path => '/user/login', query => { goto_url => $c->req->uri->path_query } ) );
    }
    
    my $projects = CXGN::BreedersToolbox::Projects->new({ schema => $c->dbic_schema('Bio::Chado::Schema') });
    $c->stash->{breeding_programs} = $projects->get_breeding_programs();
    $c->stash->{template} = '/tools/trialallocation.mas';
}

1;