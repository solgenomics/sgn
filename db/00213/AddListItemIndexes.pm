#!/usr/bin/env perl


=head1 NAME

AddListItemIndexes

=head1 SYNOPSIS

mx-run AddListItemIndexes [options] -H hostname -D dbname -u username [-F]

this is a subclass of L<CXGN::Metadata::Dbpatch>
see the perldoc of parent class for more details.

=head1 DESCRIPTION

This patch adds two indexes on sgn_people.list_item, which has one row for each
element of every list and until now was indexed only by its primary key:

=head1 AUTHOR

Isaak Y Tecle and Claude


=head1 COPYRIGHT & LICENSE

Copyright 2026 Boyce Thompson Institute for Plant Research

This program is free software; you can redistribute it and/or modify
it under the same terms as Perl itself.

=cut


package AddListItemIndexes;

use Moose;
extends 'CXGN::Metadata::Dbpatch';


has '+description' => ( default => <<'' );
Adds indexes on the list_id and content columns of sgn_people.list_item

has '+prereq' => (
    default => sub {
        [],
    },
  );

sub patch {
    my $self=shift;

    print STDOUT "Executing the patch:\n " .   $self->name . ".\n\nDescription:\n  ".  $self->description . ".\n\nExecuted by:\n " .  $self->username . " .";

    print STDOUT "\nChecking if this db_patch was executed before or if previous db_patches have been executed.\n";

    print STDOUT "\nExecuting the SQL commands.\n";

    my $dbh = $self->dbh;

    # The patch framework runs with AutoCommit on, so without this transaction a trial run would keep the indexes.
    # Stop at a failed statement, so a failure is never recorded as applied.
    local $dbh->{RaiseError} = 1;
    $dbh->begin_work();
    $dbh->do(<<EOSQL);
CREATE INDEX IF NOT EXISTS list_item_list_id_idx ON sgn_people.list_item (list_id);
CREATE INDEX IF NOT EXISTS list_item_content_idx ON sgn_people.list_item USING hash (content);
EOSQL

    # IF NOT EXISTS skips any index of the same name, even an invalid one left by
    # an interrupted concurrent build, or one of another type or on another column.
    my $index_definition = <<'SQL';
SELECT 1
FROM pg_index idx
JOIN pg_class ix ON ix.oid = idx.indexrelid
JOIN pg_am am ON am.oid = ix.relam
WHERE idx.indexrelid = to_regclass(?)
  AND idx.indrelid = to_regclass('sgn_people.list_item')
  AND am.amname = ?
  AND idx.indisvalid AND idx.indisready AND idx.indnatts = 1
  AND idx.indpred IS NULL
  AND pg_get_indexdef(idx.indexrelid, 1, true) = ?
SQL
    my @expected = (
        ['list_item_list_id_idx', 'btree', 'list_id'],
        ['list_item_content_idx', 'hash', 'content'],
    );
    my @invalid;
    for my $index (@expected) {
        my ($name, $method, $column) = @$index;
        my ($matches) = $dbh->selectrow_array($index_definition, undef, "sgn_people.$name", $method, $column);
        push @invalid, $name if !$matches;
    }
    if (@invalid) {
        $dbh->rollback();
        die "Invalid or incompatible list_item indexes: @invalid. Drop them and run this patch again.\n";
    }

    if ($self->trial) {
        $dbh->rollback();
        print "Trial mode: the indexes were built and rolled back.\n";
    }
    else {
        $dbh->commit();
    }

    print "You're done!\n";
}

####
1; #
####
