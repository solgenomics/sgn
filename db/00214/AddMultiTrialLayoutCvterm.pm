#!/usr/bin/env perl

=head1 NAME

AddMultiTrialLayoutCvterm

=head1 SYNOPSIS

mx-run AddMultiTrialLayoutCvterm [options] -H hostname -D dbname -u username [-F]

this is a subclass of L<CXGN::Metadata::Dbpatch>
see the perldoc of parent class for more details.

=head1 DESCRIPTION

This patch adds the 'multi_trial_layout_json' geolocation_property cvterm, used by
the Trial Allocation tool to store the field layouts of a location. The tool finds
the term by its name only, so nothing is added if a term with this name was already
created by hand in any cv.

This subclass uses L<Moose>. The parent class uses L<MooseX::Runnable>

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=head1 COPYRIGHT & LICENSE

Copyright 2010 Boyce Thompson Institute for Plant Research

This program is free software; you can redistribute it and/or modify
it under the same terms as Perl itself.

=cut


package AddMultiTrialLayoutCvterm;

use Moose;
use Bio::Chado::Schema;
extends 'CXGN::Metadata::Dbpatch';


has '+description' => ( default => <<'' );
This patch adds the 'multi_trial_layout_json' geolocation_property cvterm

has '+prereq' => (
    default => sub {
        [],
    },
);

sub patch {
    my $self = shift;

    print STDOUT "Executing the patch:\n " . $self->name . ".\n\nDescription:\n  " . $self->description . ".\n\nExecuted by:\n " . $self->username . " .";

    print STDOUT "\nChecking if this db_patch was executed before or if previous db_patches have been executed.\n";

    print STDOUT "\nExecuting the SQL commands.\n";
    my $schema = Bio::Chado::Schema->connect( sub { $self->dbh->clone } );
    my $name = 'multi_trial_layout_json';

    if ($schema->resultset('Cv::Cvterm')->search({ name => $name })->count()) {
        print STDOUT "The cvterm $name already exists. Nothing to add.\n";
    }
    else {
        $schema->resultset('Cv::Cvterm')->create_with({
            name => $name,
            cv => 'geolocation_property'
        });
    }

    print "You're done!\n";
}


####
1; #
####
