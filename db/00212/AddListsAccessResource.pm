#!/usr/bin/env perl


=head1 NAME

 AddListsAccessResource

=head1 SYNOPSIS

mx-run AddListsAccessResource [options] -H hostname -D dbname -u username [-F]

this is a subclass of L<CXGN::Metadata::Dbpatch>
see the perldoc of parent class for more details.

=head1 DESCRIPTION

Adds the 'lists' access resource, used by the BrAPI list calls.

The curator, submitter and user roles get:

=over

=item read: no ownership required (which lists a user sees is decided by the
list code: their own lists and public lists)

=item write: ownership required, so a user can only change their own lists
(creating a list makes the user its owner)

=back

The rows are looked up by name and only inserted if missing, so the patch can
run on a database where some of them were added by hand.

This subclass uses L<Moose>. The parent class uses L<MooseX::Runnable>

=head1 COPYRIGHT & LICENSE

Copyright 2026 Boyce Thompson Institute for Plant Research

This program is free software; you can redistribute it and/or modify
it under the same terms as Perl itself.

=cut


package AddListsAccessResource;

use Moose;
extends 'CXGN::Metadata::Dbpatch';


has '+description' => ( default => <<'' );
Adds the lists access resource with read and write privileges for the curator, submitter and user roles.

has '+prereq' => (
    default => sub {
        ['AddAccessTables', 'AddBasicPrivileges'],
    },
  );

sub patch {
    my $self=shift;

    print STDOUT "Executing the patch:\n " .   $self->name . ".\n\nDescription:\n  ".  $self->description . ".\n\nExecuted by:\n " .  $self->username . " .";

    print STDOUT "\nChecking if this db_patch was executed before or if previous db_patches have been executed.\n";

    print STDOUT "\nExecuting the SQL commands.\n";

    $self->dbh->do(<<EOSQL);

INSERT INTO sgn_people.sp_resource (name)
SELECT 'lists'
WHERE NOT EXISTS (SELECT 1 FROM sgn_people.sp_resource WHERE name = 'lists');

INSERT INTO sgn_people.sp_privilege (sp_resource_id, sp_role_id, sp_access_level_id, require_ownership, require_breeding_program)
SELECT resource.sp_resource_id, role.sp_role_id, level.sp_access_level_id, wanted.require_ownership, false
FROM (VALUES
        ('curator',   'read',  false),
        ('curator',   'write', true),
        ('submitter', 'read',  false),
        ('submitter', 'write', true),
        ('user',      'read',  false),
        ('user',      'write', true)
     ) AS wanted (role_name, level_name, require_ownership)
JOIN sgn_people.sp_resource AS resource ON (resource.name = 'lists')
JOIN sgn_people.sp_roles AS role ON (role.name = wanted.role_name)
JOIN sgn_people.sp_access_level AS level ON (level.name = wanted.level_name)
WHERE NOT EXISTS (
    SELECT 1 FROM sgn_people.sp_privilege AS existing
    WHERE existing.sp_resource_id = resource.sp_resource_id
      AND existing.sp_role_id = role.sp_role_id
      AND existing.sp_access_level_id = level.sp_access_level_id
);

EOSQL

    print "You're done!\n";
}


####
1; #
####
