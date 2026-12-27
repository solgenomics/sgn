=head1 NAME

t/unit/SGN/Controller/Image_add.t - input checks and escaping of the image upload page

=head1 DESCRIPTION

Two parts, neither of which needs a database:

=over

=item * SGN::Controller::Image::add is called with a minimal request/response
stand-in. It must send the upload form only for a known native record type and
a positive numeric id, and otherwise answer with a client message instead of
passing missing arguments on to the Mason component.

=item * mason/image/add_image.mas is rendered with HTML::Mason using values
that contain markup. The type, id and referring page must be escaped, and the
Go Back link must appear only for an http(s) or site-relative referrer.

=back

=cut

use strict;
use warnings;

use Test::More;
use File::Temp qw | tempdir |;
use File::Basename qw | dirname |;
use Cwd qw | abs_path |;

use SGN::Controller::Image;

package main;

{
    package Local::Image::Request;
    sub new { my ($class, %a) = @_; return bless { params => $a{params} || {}, referer => $a{referer} }, $class; }
    sub param { my ($self, $name) = @_; return $self->{params}->{$name}; }
    sub referer { return $_[0]->{referer}; }

    package Local::Image::Response;
    sub new { return bless { status => 200 }, shift; }
    sub status { my $self = shift; $self->{status} = shift if @_; return $self->{status}; }

    package Local::Image::Context;
    sub new {
        my ($class, %a) = @_;
        return bless {
            req => Local::Image::Request->new(%a),
            res => Local::Image::Response->new,
            stash => {},
            redirect_status => $a{redirect_status},
        }, $class;
    }
    sub req { return $_[0]->{req}; }
    sub res { return $_[0]->{res}; }
    # require_logged_in is the only forwarded action. Simulate the login
    # redirect when the test asks for one, otherwise behave as logged in.
    sub forward { my ($self) = @_; $self->res->status($self->{redirect_status}) if $self->{redirect_status}; return; }
    sub stash {
        my $self = shift;
        if (@_) { my %h = @_; $self->{stash}->{$_} = $h{$_} for keys %h; }
        return $self->{stash};
    }
}

my $controller = bless {}, 'SGN::Controller::Image';

sub run_add {
    my %a = @_;
    my $c = Local::Image::Context->new(%a);
    $controller->add($c);
    return $c;
}

# A valid native record shows the upload form with its arguments.
{
    my $c = run_add(params => { type => 'stock', type_id => '5' }, referer => 'http://example/stock/5/view');
    is($c->res->status, 200, 'valid record keeps a 200 status');
    is($c->stash->{template}, '/image/add_image.mas', 'valid record renders the upload form');
    is($c->stash->{type}, 'stock', 'the type is stashed');
    is($c->stash->{type_id}, '5', 'the id is stashed');
    is($c->stash->{refering_page}, 'http://example/stock/5/view', 'the referrer is stashed');
}

# Each supported native type is accepted.
for my $type (qw(experiment stock fish locus organism cvterm project)) {
    my $c = run_add(params => { type => $type, type_id => '1' });
    is($c->stash->{template}, '/image/add_image.mas', "native type $type reaches the upload form");
}

# A missing or unusable record is answered with a client message, never passed
# on to the form as missing arguments.
for my $case (
    [ 'no type or id', {} ],
    [ 'no id', { type => 'stock' } ],
    [ 'empty id', { type => 'stock', type_id => '' } ],
    [ 'zero id', { type => 'stock', type_id => '0' } ],
    [ 'non-numeric id', { type => 'stock', type_id => '5; DROP' } ],
    [ 'unknown type', { type => 'wheat', type_id => '5' } ],
    [ 'markup type', { type => '<script>', type_id => '5' } ],
) {
    my ($name, $params) = @$case;
    my $c = run_add(params => $params);
    is($c->res->status, 400, "$name: request is refused");
    is($c->stash->{template}, '/generic_message.mas', "$name: a client message is shown");
    ok(!defined $c->stash->{type_id}, "$name: no upload-form arguments are stashed");
}

# A login redirect is left untouched.
{
    my $c = run_add(params => { type => 'stock', type_id => '5' }, redirect_status => 302);
    is($c->res->status, 302, 'a login redirect is preserved');
    ok(!defined $c->stash->{template}, 'the upload form is not rendered for a logged-out user');
}

# Second part: render the form and check escaping.
my $have_mason = eval { require HTML::Mason::Interp; 1 };
SKIP: {
    skip 'HTML::Mason is not installed', 1 unless $have_mason;

    my $mason_root = abs_path(dirname(__FILE__) . '/../../../../mason');
    skip 'mason component root not found', 1 unless $mason_root && -e "$mason_root/image/add_image.mas";

    my $render = sub {
        my %args = @_;
        my $out = '';
        my $interp = HTML::Mason::Interp->new(
            comp_root        => $mason_root,
            data_dir         => tempdir(CLEANUP => 1),
            autohandler_name => '',           # render the component alone
            preamble         => 'use utf8; ',
            out_method       => \$out,
        );
        $interp->exec('/image/add_image.mas', %args);
        return $out;
    };

    subtest 'add_image.mas escapes its values' => sub {
        my $html = $render->(
            type          => '<script>bad()</script>',
            type_id       => '1"><img onerror=x>',
            refering_page => 'http://example/p"><img onerror=y>',
        );
        unlike($html, qr/<script>bad/, 'the raw type script is not emitted');
        unlike($html, qr/<img onerror/, 'no attacker img tag is emitted');
        like($html, qr/&lt;script&gt;bad\(\)&lt;\/script&gt;/, 'the type is html-escaped');
        like($html, qr/1&quot;&gt;&lt;img onerror=x&gt;/, 'the id is html-escaped');
        like($html, qr/href="http:\/\/example\/p&quot;&gt;&lt;img onerror=y&gt;"/, 'the referrer is html-escaped in the link');

        for my $ref ('http://example/stock/5/view', '/stock/5/view') {
            my $h = $render->(type => 'stock', type_id => '5', refering_page => $ref);
            like($h, qr/class="footer"/, "a Go Back link is shown for $ref");
        }
        for my $ref ('javascript:alert(1)', 'data:text/html,x', undef) {
            my $h = $render->(type => 'stock', type_id => '5', refering_page => $ref);
            unlike($h, qr/class="footer"/, 'no Go Back link for a non-web referrer');
        }
    };
}

done_testing();
