package SGN::Controller::Captcha;

use Moose;
use CXGN::Login;

BEGIN { extends 'Catalyst::Controller'; }

sub captcha :Path('/captcha') {
    my $self = shift;
    my $c = shift;

    $c->stash->{config} = $c->config->{captcha};
    $c->stash->{goto_url} = CXGN::Login->local_redirect_path(scalar $c->req->param("goto_url"));
    $c->stash->{template} = '/captcha.mas';
}

1;