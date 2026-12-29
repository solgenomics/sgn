#!/usr/bin/env perl

=head1 NAME

AddTraitMarkerTables

=head1 SYNOPSIS

mx-run AddTraitMarkerTables [options] -H hostname -D dbname -u username [-F]

this is a subclass of L<CXGN::Metadata::Dbpatch>
see the perldoc of parent class for more details.

=head1 DESCRIPTION

This patch adds the trait marker catalogue of the Tools for polyploids (marker-assisted selection):
phenome.trait_marker (markers of a gene or trait, with the allele to select, reference and status),
phenome.trait_marker_protocol (their name and wanted allele in a genotyping protocol),
phenome.trait_marker_test (their tests against phenotypes of this database) and
phenome.trait_marker_set (markers, copies and rules that a user saved to select with).

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=head1 COPYRIGHT & LICENSE

Copyright 2010 Boyce Thompson Institute for Plant Research

This program is free software; you can redistribute it and/or modify
it under the same terms as Perl itself.

=cut


package AddTraitMarkerTables;

use Moose;
use Bio::Chado::Schema;
use Try::Tiny;

extends 'CXGN::Metadata::Dbpatch';


has '+description' => ( default => <<'' );
This patch creates the tables of the trait marker catalogue


sub patch {
    my $self=shift;

    print STDOUT "Executing the patch:\n " .   $self->name . ".\n\nDescription:\n  ".  $self->description . ".\n\nExecuted by:\n " .  $self->username . " .";

    print STDOUT "\nChecking if this db_patch was executed before or if previous db_patches have been executed.\n";

    print STDOUT "\nExecuting the SQL commands.\n";
    my $schema = Bio::Chado::Schema->connect( sub { $self->dbh->clone } );

    my $coderef = sub {
        $self->dbh->do(<<EOSQL);

--do your SQL here

CREATE TABLE IF NOT EXISTS phenome.trait_marker (
   trait_marker_id serial primary key,
   name text NOT NULL,
   species text NOT NULL,
   gene text,
   trait text NOT NULL,
   assay text,
   primers text,
   sequence text,
   favorable_allele text,
   chrom text,
   position bigint,
   reference_genome text,
   ploidy text,
   citation text,
   doi text,
   germplasm text,
   status text NOT NULL DEFAULT 'candidate' CHECK (status IN ('candidate', 'published', 'validated', 'unreliable')),
   notes text,
   sp_person_id int references sgn_people.sp_person(sp_person_id) ON DELETE SET NULL,
   create_date timestamp DEFAULT now(),
   modified_date timestamp
);
CREATE UNIQUE INDEX IF NOT EXISTS trait_marker_name_idx ON phenome.trait_marker (lower(species), lower(name));

CREATE TABLE IF NOT EXISTS phenome.trait_marker_protocol (
   trait_marker_id int NOT NULL references phenome.trait_marker(trait_marker_id) ON DELETE CASCADE,
   nd_protocol_id int NOT NULL references public.nd_protocol(nd_protocol_id) ON DELETE CASCADE,
   marker_name text NOT NULL,
   wanted text NOT NULL CHECK (wanted IN ('REF', 'ALT')),
   PRIMARY KEY (trait_marker_id, nd_protocol_id)
);

CREATE TABLE IF NOT EXISTS phenome.trait_marker_test (
   trait_marker_test_id serial primary key,
   trait_marker_id int NOT NULL references phenome.trait_marker(trait_marker_id) ON DELETE CASCADE,
   run_id text NOT NULL,
   trait text NOT NULL,
   source text,
   ploidy int,
   n int,
   effect double precision,
   r2 double precision,
   p_value double precision,
   p_adjusted double precision,
   sp_person_id int references sgn_people.sp_person(sp_person_id) ON DELETE SET NULL,
   create_date timestamp DEFAULT now(),
   UNIQUE (trait_marker_id, run_id, trait)
);

CREATE TABLE IF NOT EXISTS phenome.trait_marker_set (
   trait_marker_set_id serial primary key,
   name text NOT NULL,
   rules jsonb NOT NULL,
   is_public boolean NOT NULL DEFAULT false,
   is_default boolean NOT NULL DEFAULT false,
   sp_person_id int NOT NULL references sgn_people.sp_person(sp_person_id) ON DELETE CASCADE,
   create_date timestamp DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS trait_marker_set_name_idx ON phenome.trait_marker_set (sp_person_id, lower(name));
CREATE UNIQUE INDEX IF NOT EXISTS trait_marker_set_default_idx ON phenome.trait_marker_set (sp_person_id) WHERE is_default;

GRANT select,insert,update,delete ON phenome.trait_marker, phenome.trait_marker_protocol, phenome.trait_marker_test, phenome.trait_marker_set TO web_usr;
GRANT USAGE ON phenome.trait_marker_trait_marker_id_seq, phenome.trait_marker_test_trait_marker_test_id_seq, phenome.trait_marker_set_trait_marker_set_id_seq TO web_usr;

EOSQL

        return 1;
    };

    try {
        $schema->txn_do($coderef);
    } catch {
        die "Load failed! " . $_ .  "\n" ;
    };
    print "You're done!\n";
}


####
1; #
####
