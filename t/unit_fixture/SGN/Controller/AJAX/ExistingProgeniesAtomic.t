use strict;
use warnings;

use lib 't/lib';
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use SGN::Controller::AJAX::Cross;
use SGN::Model::Cvterm;
use SGN::Test::Fixture;
use Spreadsheet::WriteExcel;
use Test::More;

## no critic (Modules::RequireFilenameMatchesPackage)
{
    package Local::ExistingProgenies::User;
    sub new { return bless {}, shift; }
    sub check_roles { return 1; }

    package Local::ExistingProgenies::Request;
    sub new { return bless { params => $_[1] }, $_[0]; }
    sub param { return $_[0]->{params}->{$_[1]}; }

    package Local::ExistingProgenies::Database;
    sub new { return bless { dbh => $_[1] }, $_[0]; }
    sub dbh { return $_[0]->{dbh}; }

    package Local::ExistingProgenies::Context;
    sub new { my ($class, %args) = @_; return bless \%args, $class; }
    sub user { return $_[0]->{user}; }
    sub req { return $_[0]->{request}; }
    sub dbc { return $_[0]->{database}; }
    sub dbic_schema { return $_[0]->{schemas}->{$_[1]}; }
    sub config { return $_[0]->{config}; }
    sub stash { return $_[0]->{stash}; }
}
## use critic

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema;
my $dbh = $schema->storage->dbh;
my $metadata = CXGN::Metadata::Schema->connect(sub { return $dbh; });
my $phenome = CXGN::Phenome::Schema->connect(sub { return $dbh; });
my $controller = SGN::Controller::AJAX::Cross->new();
my $directory = tempdir(CLEANUP => 1);
my $suffix = join('_', time, $$);
my $cross_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'cross', 'stock_type')->cvterm_id;
my $accession_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'accession', 'stock_type')->cvterm_id;
my $offspring_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'offspring_of', 'stock_relationship')->cvterm_id;
my $female_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'female_parent', 'stock_relationship')->cvterm_id;
my $experiment_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'cross_experiment', 'experiment_type')->cvterm_id;
my $organism = $schema->resultset('Organism::Organism')->first;
my $geolocation = $schema->resultset('NaturalDiversity::NdGeolocation')->first;

$schema->storage->auto_savepoint(1);
$schema->txn_begin();
$dbh->do('SET LOCAL search_path TO phenome, public, sgn, metadata');

my (%stocks, %experiment_links);
for my $spec (
    [cross_a => $cross_type], [cross_b => $cross_type], [other_cross => $cross_type],
    [progeny_a => $accession_type], [progeny_b => $accession_type],
    [parent_a => $accession_type], [parent_b => $accession_type],
) {
    my ($key, $type) = @$spec;
    my $name = "existing_progenies_${key}_$suffix";
    $stocks{$key} = $schema->resultset('Stock::Stock')->create({
        organism_id => $organism->organism_id,
        name => $name,
        uniquename => $name,
        type_id => $type,
    });
}

for my $letter (qw(a b)) {
    my $cross = $stocks{"cross_$letter"};
    $schema->resultset('Stock::StockRelationship')->create({
        object_id => $cross->stock_id,
        subject_id => $stocks{"parent_$letter"}->stock_id,
        type_id => $female_type,
    });
    my $experiment = $schema->resultset('NaturalDiversity::NdExperiment')->create({
        nd_geolocation_id => $geolocation->nd_geolocation_id,
        type_id => $experiment_type,
    });
    $experiment_links{$letter} = $schema->resultset('NaturalDiversity::NdExperimentStock')->create({
        nd_experiment_id => $experiment->nd_experiment_id,
        stock_id => $cross->stock_id,
        type_id => $experiment_type,
    });
}

my $occupied = $schema->resultset('Stock::StockRelationship')->create({
    object_id => $stocks{other_cross}->stock_id,
    subject_id => $stocks{progeny_b}->stock_id,
    type_id => $offspring_type,
});

sub workbook {
    my ($path, $rows) = @_;
    my $book = Spreadsheet::WriteExcel->new($path);
    my $sheet = $book->add_worksheet();
    $sheet->write(0, 0, 'Cross');
    $sheet->write(0, 1, 'Progeny');
    my $row = 1;
    for my $pair (@$rows) {
        $sheet->write($row, 0, $pair->[0]->uniquename);
        $sheet->write($row, 1, $pair->[1]->uniquename);
        $row++;
    }
    $book->close();
}

# Archive a spreadsheet the way the validate step does: a file row plus the file under archive_path.
sub archived {
    my ($name, $rows) = @_;
    my $dirname = $fixture->sp_person_id . '/existing_progenies';
    make_path("$directory/$dirname");
    my $basename = "2026-12-01_10:00:00_$name";
    workbook("$directory/$dirname/$basename", $rows);
    my $metadata_row = $metadata->resultset('MdMetadata')->create({ create_person_id => $fixture->sp_person_id });
    return $metadata->resultset('MdFiles')->create({
        basename => $basename,
        dirname => $dirname,
        filetype => 'existing_progenies',
        md5checksum => 'test',
        metadata_id => $metadata_row->metadata_id,
    })->file_id;
}

sub store {
    my ($file_id, $user_id) = @_;
    my $context = Local::ExistingProgenies::Context->new(
        user => Local::ExistingProgenies::User->new(),
        request => Local::ExistingProgenies::Request->new({
            archived_file_id => $file_id,
            user_id => $user_id,
            overwrite_pedigrees => 'false',
        }),
        database => Local::ExistingProgenies::Database->new($dbh),
        schemas => {
            'Bio::Chado::Schema' => $schema,
            'CXGN::Metadata::Schema' => $metadata,
            'CXGN::Phenome::Schema' => $phenome,
        },
        stash => {},
        config => { archive_path => $directory },
    );
    $controller->store_upload_existing_progenies($context);
    return $context->stash->{rest};
}

sub links {
    my ($progeny, $type) = @_;
    return $schema->resultset('Stock::StockRelationship')->search({
        subject_id => $progeny->stock_id,
        type_id => $type,
    })->count;
}

sub file_links {
    my ($file_id) = @_;
    my ($count) = $dbh->selectrow_array(
        'SELECT count(*) FROM phenome.nd_experiment_md_files WHERE file_id = ?', undef, $file_id);
    return $count;
}

my $bad_file = archived("existing_bad_$suffix.xls", [
    [$stocks{cross_a}, $stocks{progeny_a}],
    [$stocks{cross_b}, $stocks{progeny_b}],
]);
{
    my $scenario = $schema->txn_scope_guard();
    my $result = store($bad_file, $fixture->sp_person_id);
    my $progeny_name = $stocks{progeny_b}->uniquename;
    is($result->{error}, "Accession $progeny_name already belongs to a different cross.", 'conflict names the accession');
    is(links($stocks{progeny_a}, $offspring_type), 0, 'failure rolls back the first cross');
    is($schema->resultset('Stock::StockRelationship')->search({
        object_id => $stocks{progeny_a}->stock_id, type_id => $female_type,
    })->count, 0, 'failure rolls back the first progeny parent link');
    is(links($stocks{progeny_b}, $offspring_type), 1, 'the original membership is the only link');
    is(file_links($bad_file), 0, 'failure leaves the file unlinked');
}

$occupied->delete();
my $log_failure_file = archived("existing_log_failure_$suffix.xls", [
    [$stocks{cross_a}, $stocks{progeny_a}],
    [$stocks{cross_b}, $stocks{progeny_b}],
]);
{
    my $scenario = $schema->txn_scope_guard();
    # The second experiment link cannot be logged after both groups are stored.
    $experiment_links{b}->delete();
    my $result = store($log_failure_file, $fixture->sp_person_id);
    my $cross_name = $stocks{cross_b}->uniquename;
    is($result->{error}, "Cross $cross_name has no crossing experiment to log the upload.",
        'file log failure returns an error');
    is(links($stocks{progeny_a}, $offspring_type), 0, 'file log failure rolls back the first cross');
    is(links($stocks{progeny_b}, $offspring_type), 0, 'file log failure rolls back the second cross');
    is(file_links($log_failure_file), 0, 'file log failure leaves the file unlinked');
}

my $parents_file = archived("existing_parents_$suffix.xls", [
    [$stocks{cross_b}, $stocks{progeny_b}],
    [$stocks{cross_a}, $stocks{progeny_a}],
]);
for my $stored (qw(parent_b parent_a)) {
    my $scenario = $schema->txn_scope_guard();
    my $female_parents = $schema->resultset('Stock::StockRelationship')->search({
        object_id => $stocks{progeny_a}->stock_id, type_id => $female_type,
    });
    $female_parents->create({ subject_id => $stocks{$stored}->stock_id });
    my $result = store($parents_file, $fixture->sp_person_id);
    if ($stored eq 'parent_b') {
        my $progeny_name = $stocks{progeny_a}->uniquename;
        is($result->{error}, "Accession $progeny_name already has a different female parent and overwriting parents is turned off.",
            'without overwrite, a cross with another female parent is refused');
        is(links($stocks{progeny_a}, $offspring_type), 0, 'the refused progeny is not linked to the cross');
    } else {
        ok($result->{success}, 'a progeny that already has the parent of the cross is accepted');
    }
    is_deeply([map { $_->subject_id } $female_parents->all], [$stocks{$stored}->stock_id], 'the stored female parent is the only one');
}

my $good_file = archived("existing_good_$suffix.xls", [
    [$stocks{cross_a}, $stocks{progeny_a}],
    [$stocks{cross_b}, $stocks{progeny_b}],
]);
my $result = store($good_file, $fixture->sp_person_id);
ok($result->{success}, 'valid file stores successfully');
for my $letter (qw(a b)) {
    is($schema->resultset('Stock::StockRelationship')->search({
        subject_id => $stocks{"progeny_$letter"}->stock_id,
        object_id => $stocks{"cross_$letter"}->stock_id,
        type_id => $offspring_type,
    })->count, 1, "progeny $letter is linked to its cross");
}
is($schema->resultset('Stock::StockRelationship')->search({
    object_id => $stocks{progeny_a}->stock_id, subject_id => $stocks{parent_a}->stock_id, type_id => $female_type,
})->count, 1, 'first progeny has the cross parent');
is(file_links($good_file), 2, 'file log is linked to both crossing experiments');

# The first successful upload made parent_a a parent of progeny_a.
# Linking parent_a as progeny of a cross whose parent is progeny_a closes a cycle.
my $cycle_cross = $schema->resultset('Stock::Stock')->create({
    organism_id => $organism->organism_id,
    name => "existing_cycle_$suffix",
    uniquename => "existing_cycle_$suffix",
    type_id => $cross_type,
});
$schema->resultset('Stock::StockRelationship')->create({
    object_id => $cycle_cross->stock_id,
    subject_id => $stocks{progeny_a}->stock_id,
    type_id => $female_type,
});
my $cycle_experiment = $schema->resultset('NaturalDiversity::NdExperiment')->create({
    nd_geolocation_id => $geolocation->nd_geolocation_id,
    type_id => $experiment_type,
});
$schema->resultset('NaturalDiversity::NdExperimentStock')->create({
    nd_experiment_id => $cycle_experiment->nd_experiment_id,
    stock_id => $cycle_cross->stock_id,
    type_id => $experiment_type,
});
my $cycle_file = archived("existing_cycle_$suffix.xls", [[$cycle_cross, $stocks{parent_a}]]);
$result = store($cycle_file, $fixture->sp_person_id);
like($result->{error} || '', qr/descends from .* and cannot be its parent/,
    'a parent link that closes a cycle is rejected');
is(links($stocks{parent_a}, $offspring_type), 0, 'cycle rejection leaves no cross membership');

$schema->txn_rollback();
done_testing();
