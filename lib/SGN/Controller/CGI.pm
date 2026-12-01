=head1 NAME

SGN::Controller::CGI - run SGN CGI scripts

=cut

package SGN::Controller::CGI;

use Moose;
use namespace::autoclean;

BEGIN{ extends 'Catalyst::Controller::CGIBin'; }

__PACKAGE__->config(
    cgi_root_path => '/',
    CGI => {
        pass_env => [qw[
            PERL5LIB
            PATH
            PROJECT_NAME
            HOME
            R_LIBS
            R_LIBS_USER
            R_LIBS_SITE
        ]],
    },
    cgi_file_pattern => '*.pl',
);


use Carp;
use Encode ();
use File::Basename;

my %skip = map { $_ => 1 } qw(
  another_page_that_doesnt_compile.pl
  page_with_syntax_error.pl
);

# all our .pl cgis are perl, just match the filenames, which speeds up
# startup considerably.
sub is_perl_cgi {
    my ($self,$path) = @_;
    return 0 if $skip{ basename($path) };
    return $path =~ /\.pl$/;
}

if( $ENV{SGN_SKIP_CGI} ) {
    override 'cgi_dir' => sub { File::Spec->devnull },
}

# force CGI backtrace only if app is starting, and is in debug mode
if( eval{ SGN->debug } ) {
    around 'wrap_cgi' => sub {
        my $orig = shift;
        my $self = shift;
        my ($c) = @_;
        local $SIG{__DIE__} =
            $c->debug
                ? sub {
                    die map {
                        s/\sCatalyst::Controller::CGIBin.+//s;
                        $_
                    } Carp::longmess(@_);
                  }
                : $SIG{__DIE__};
        $self->$orig( @_ );
    };
}

# remove the content-length for CGI responses after running them, let
# catalyst recalculate it later in the response cycle.  this works
# around a bug somewhere in HTTP::Request::AsCGI
after 'cgi_to_response' => sub {
    my ( $self, $c ) = @_;
    $c->res->headers->remove_header('content-length');
    _decode_cgi_text_body( $c );
};

# The captured output of a CGI script is a byte string, but Catalyst
# encodes text responses (text/*, *xml, *javascript) as UTF-8 again in
# finalize_encoding, which treats every byte as one character.  Scripts can
# produce three kinds of output, and only the first came out right before:
#
#  - characters below U+0100 printed as they are: written as one Latin-1
#    byte each
#  - text containing wider characters printed as it is: perl writes the
#    whole string as UTF-8 (with a "Wide character" warning)
#  - text the script encoded to UTF-8 itself: written as UTF-8
#
# So decode the body before Catalyst encodes it: valid UTF-8 sequences are
# read as UTF-8 and every other byte as Latin-1, which gives back the
# characters for all three, also when one page mixes them.  Responses that
# Catalyst does not encode (application/json, images, downloads, or a
# charset other than the app's encoding) are left alone.
sub _decode_cgi_text_body {
    my ( $c ) = @_;
    my $res = $c->res;

    # Pages built with CXGN::Page set the content type on $c->res, but
    # cgi_to_response replaces the headers with the ones the script printed,
    # which often have none; SGN::Controller::Root::end then defaults to
    # text/html.  Apply that default here so those pages are decoded too.
    $res->content_type('text/html') unless $res->content_type;

    return unless $res->encodable_response;
    my $body = $res->body;
    return if !defined($body) || ref($body) || utf8::is_utf8($body);
    return if $body !~ /[\x80-\xff]/;

    my $octets = $body; # decode with a CHECK coderef may modify its argument
    $res->body( Encode::decode( 'UTF-8', $octets, sub { chr( $_[0] ) } ) );
}

sub cgi_action_for {
    my ( $self, $path ) = @_;

    my $action_name = $self->cgi_action($path)
        or return;

    return $self->action_for( $action_name )
}

1;
