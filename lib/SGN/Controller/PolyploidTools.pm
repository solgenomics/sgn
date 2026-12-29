
=head1 NAME

SGN::Controller::PolyploidTools - page of the Tools for polyploids

=head1 DESCRIPTION

/tools/polyploid: linkage mapping and QTL mapping of biparental families
(MAPpoly, QTLpoly, polyqtlR), dosage-aware GWAS (GWASpoly, AGHmatrix),
dosage calling (updog, fitPoly, ClusterCall) and tuber phenotypes from images
(TubAR). The data and the runs are served by
L<SGN::Controller::AJAX::PolyploidTools>. /tools/polyploid?run_id=<run> opens
the results of a run (the link of the job list and of the email).

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=cut

package SGN::Controller::PolyploidTools;

use Moose;
use URI::FromHash qw | uri |;

BEGIN { extends 'Catalyst::Controller' };

sub polyploid_index :Path('/tools/polyploid') Args(0) {
    my $self = shift;
    my $c = shift;

    if (!$c->user()) {
        $c->res->redirect( uri( path => '/user/login', query => { goto_url => $c->req->uri->path_query } ) );
        $c->detach();
    }
    my $run_id = $c->req->param('run_id') // '';
    $c->stash->{run_id} = $run_id =~ /^pp_[0-9]{8}_[0-9]{6}_[A-Za-z0-9]{6}$/ ? $run_id : '';
    my $ds = $c->req->param('dataset_id') // '';
    $c->stash->{dataset_id} = $ds =~ /^\d+$/ ? $ds : '';
    my $tool = $c->req->param('tool') // '';
    $c->stash->{tool} = $tool =~ /^(linkage_qtl|gwas|dosage|tubar|mas)$/ ? $tool : '';
    # the Upload Genotypes wizard of the page
    $c->stash->{facilities} = [ split ',', $c->config->{genotyping_facilities} // '' ];
    $c->stash->{can_upload} = ($c->user->get_object->get_user_type() // '') =~ /^(?:submitter|curator)$/ ? 1 : 0;
    $c->stash->{template} = '/tools/polyploid/index.mas';
}

1;
