package RemoveDanglingFixtureFileLinks;

use Moose;

extends 'CXGN::Metadata::Dbpatch';

has '+description' => (
    default => 'Remove links to missing files from the demo fixture before AddCascadeDeletes.',
);

sub patch {
    my $self = shift;
    my $dbh = $self->dbh;

    local $dbh->{RaiseError} = 1;
    $dbh->begin_work;
    my $removed = $dbh->do(<<'SQL');
DELETE FROM phenome.nd_experiment_md_files AS link
WHERE link.file_id IS NOT NULL
  AND NOT EXISTS (
      SELECT 1 FROM metadata.md_files AS file WHERE file.file_id = link.file_id
  )
SQL

    if ($self->trial) {
        $dbh->rollback;
        printf "Trial mode: rolled back removal of %d dangling fixture file links.\n", $removed;
    } else {
        $dbh->commit;
        printf "Removed %d dangling fixture file links.\n", $removed;
    }
    return 1;
}

1;
