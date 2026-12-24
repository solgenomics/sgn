# Adding a phenotype on the stock page ignores NA, '.' and blank values: nothing is stored.

use strict;
use warnings;

use Test::More;
use SGN::Controller::AJAX::Stock;

{
    package TestObject; ## no critic (RequireFilenameMatchesPackage)
    sub new { my ($class, %methods) = @_; return bless {%methods}, $class; }
    our $AUTOLOAD;
    sub AUTOLOAD {
        my ($self, @args) = @_;
        my ($name) = $AUTOLOAD =~ /(\w+)$/;
        return if $name eq 'DESTROY';
        die "unexpected call of $name\n" if !exists $self->{$name};
        return $self->{$name}->(@args);
    }
}

sub add_phenotype {
    my %params = @_;
    my %stash;
    my $person = TestObject->new(get_sp_person_id => sub { 41 });
    my $c = TestObject->new(
        # any use of the schema would be an attempt to store
        dbic_schema => sub { TestObject->new() },
        user => sub { TestObject->new(roles => sub { ('curator') }, get_object => sub { $person }) },
        req => sub { TestObject->new(param => sub { $params{$_[0]} }) },
        stash => sub { \%stash },
    );
    SGN::Controller::AJAX::Stock->add_phenotype_POST($c);
    return $stash{rest};
}

like(add_phenotype(value => $_)->{error}, qr/ignored and nothing was stored/, "'$_' is ignored") for ('NA', '', '.', ' NA ');
like(add_phenotype()->{error}, qr/no value/, 'a request without a value is refused');
like(add_phenotype(value => '12')->{error}, qr/^Failed/, 'a number goes on to be stored, and a failure is reported');

done_testing();
