=head1 NAME

t/unit/SGN/Controller/AJAX/Onto_compose_trait.t - access control and escaping of /ajax/onto/store_composed_term

=head1 DESCRIPTION

Calls SGN::Controller::AJAX::Onto::compose_trait with a minimal request stand-in
and a stubbed CXGN::Onto, so no database is needed. The action stored composed
cvterms for any request, signed in or not, and echoed the stored names into its
HTML answer. It must now refuse anyone who is not a signed-in curator before it
reads the request, and html-escape the stored names in the success message.

=cut

use strict;
use warnings;

use Test::More;

use SGN::Controller::AJAX::Onto;
use CXGN::Onto;

package main;

# Stub CXGN::Onto so the action never touches a database. The stub records
# whether it was reached and returns a name that contains markup.
our $store_calls = 0;
our @stored_names;
{
    no warnings qw(redefine once);
    *CXGN::Onto::new = sub { return bless {}, 'CXGN::Onto'; };
    *CXGN::Onto::store_composed_term = sub {
        $store_calls++;
        return [ map { [ 42, $_ ] } @stored_names ];
    };
}

{
    package Local::Onto::Request;
    sub new { my ($class, %a) = @_; return bless { params => $a{params} || {} }, $class; }
    sub param { my ($self, $name) = @_; return $self->{params}->{$name}; }

    package Local::Onto::User;
    sub new { my ($class, %a) = @_; return bless { roles => { map { $_ => 1 } @{ $a{roles} || [] } } }, $class; }
    sub check_roles { my ($self, $role) = @_; return $self->{roles}->{$role} ? 1 : 0; }

    package Local::Onto::Context;
    sub new {
        my ($class, %a) = @_;
        return bless { req => Local::Onto::Request->new(%a), user => $a{user}, stash => {} }, $class;
    }
    sub req { return $_[0]->{req}; }
    sub user { return $_[0]->{user}; }
    sub stash { return $_[0]->{stash}; }
    sub dbic_schema { return bless {}, 'Local::Onto::Schema'; }

    package Local::Onto::Schema;
    sub storage { return bless {}, 'Local::Onto::Storage'; }
    package Local::Onto::Storage;
    sub dbh { return; }
}

my $controller = bless {}, 'SGN::Controller::AJAX::Onto';

sub compose {
    my %a = @_;
    local $store_calls = 0;
    local @stored_names = @{ $a{names} || ['leaf length'] };
    my $c = Local::Onto::Context->new(
        user   => $a{user},
        params => { new_trait_names => $a{new_trait_names}, type => 'trait' },
    );
    $controller->compose_trait($c);
    return ($c->stash->{rest}, $store_calls);
}

# Anonymous: refused, and refused before the request body is read. The request
# body is deliberately invalid JSON, so reaching decode_json would die.
{
    my ($rest, $calls) = compose(user => undef, new_trait_names => 'not valid json');
    is($rest->{error}, 'You must be logged in to compose terms.', 'an anonymous request is refused');
    ok(!exists $rest->{success}, 'an anonymous request stores nothing');
    is($calls, 0, 'an anonymous request never reaches store_composed_term');
}

# Signed in without the curator role: refused, also before reading the request.
{
    my $user = Local::Onto::User->new(roles => ['submitter']);
    my ($rest, $calls) = compose(user => $user, new_trait_names => 'not valid json');
    is($rest->{error}, 'You have insufficient privileges to compose terms.', 'a non-curator is refused');
    ok(!exists $rest->{success}, 'a non-curator stores nothing');
    is($calls, 0, 'a non-curator never reaches store_composed_term');
}

# Curator: the request is processed and the composed term is stored.
{
    my $user = Local::Onto::User->new(roles => ['curator']);
    my ($rest, $calls) = compose(user => $user, new_trait_names => '["leaf length"]', names => ['leaf length']);
    is($calls, 1, 'a curator reaches store_composed_term');
    like($rest->{success}, qr/Saved new trait/, 'the curator gets the saved-trait message');
}

# The stored names are escaped in the success message.
{
    my $user = Local::Onto::User->new(roles => ['curator']);
    my $evil = 'leaf <img src=x onerror=alert(1)> length';
    my ($rest, $calls) = compose(user => $user, new_trait_names => '["x"]', names => [$evil]);
    is($calls, 1, 'the composed term with markup in its name is stored');
    unlike($rest->{success}, qr/<img src=x onerror/, 'the raw markup is not in the message');
    like($rest->{success}, qr/&lt;img src=x onerror=alert\(1\)&gt;/, 'the name is html-escaped in the message');
}

done_testing();
