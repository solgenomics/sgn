# Runs bin/store_plants.pl the way a plot-level plant upload job does, and checks that the job
# finishes and the plants are stored.

use strict;
use warnings;

use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use Excel::Writer::XLSX;
use SGN::Test::Fixture;
use CXGN::Job;
use CXGN::Trial;
use CXGN::Trial::TrialLayout;
use CXGN::UploadFile;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my $trial_id = 137;
my $job;

# clean_up_db does not cover jobs. It also removes the layouts cached during the test, so the
# trial's layout is built again, without the deleted plants, the next time it is read.
END {
    if ($f) {
        $job->delete() if $job && $job->has_sp_job_id();
        $f->clean_up_db();
    }
}

my $trial = CXGN::Trial->new({ bcs_schema => $schema, phenome_schema => $f->phenome_schema(), metadata_schema => $f->metadata_schema(), trial_id => $trial_id });
ok(!$trial->has_plant_entries(), 'the trial starts without plants');

my $design = CXGN::Trial::TrialLayout->new({ schema => $schema, trial_id => $trial_id, experiment_type => 'field_layout' })->get_design();
my @plot_names = (sort map { $_->{plot_name} } values %$design)[0, 1];
my @plant_names = map { ("${_}_store_plants_1", "${_}_store_plants_2") } @plot_names;

my $dir = tempdir(CLEANUP => 1);
my $upload = "$dir/plants.xlsx";
my $book = Excel::Writer::XLSX->new($upload);
my $sheet = $book->add_worksheet();
$sheet->write_row(0, 0, ['plot_name', 'plant_name']);
for my $i (0 .. $#plant_names) {
    $sheet->write_row($i + 1, 0, [$plot_names[int($i / 2)], $plant_names[$i]]);
}
$book->close();

my ($file_id) = CXGN::UploadFile->new({
    tempfile => $upload,
    subdirectory => 'trial_plants_upload',
    archive_path => "$dir/archive",
    archive_filename => 'plants.xlsx',
    timestamp => 'store_plants_test',
    user_id => 41,
    user_role => 'curator',
    file_type => 'plants',
    metadata_schema => $f->metadata_schema()
})->archive();

$job = CXGN::Job->new({
    schema => $schema,
    people_schema => $f->people_schema(),
    sp_person_id => 41,
    name => 'store_plants.pl test',
    cmd => 'store_plants.pl',
    job_type => 'upload',
    status => 'submitted',
    additional_args => { final_upload => 1, file_type => 'plants_by_name', trial_id => $trial_id, file_id => $file_id }
});
$job->store();

mkdir("$dir/tempfiles");
my $config = $f->config();
my $output = `perl bin/store_plants.pl -H $config->{dbhost} -D $config->{dbname} -U $config->{dbuser} -P $config->{dbpass} -w $dir -ap $dir/archive -tf tempfiles -i $file_id -un janedoe -t plants_by_name -tr $trial_id -n 2 -j ${\ $job->sp_job_id()} 2>&1`;
my $exit_code = $? >> 8;

is($exit_code, 0, 'store_plants.pl exits cleanly') or diag($output);
unlike($output, qr/HASH ref/, 'store_plants.pl does not die after saving');

my $finished = CXGN::Job->new({ schema => $schema, people_schema => $f->people_schema(), sp_job_id => $job->sp_job_id() });
is($finished->status(), 'finished', 'the job is marked finished');
ok(!$finished->additional_args()->{error_messages}, 'the job reports no error') or diag($finished->additional_args()->{error_messages});
like($finished->additional_args()->{success_messages}, qr/Stored 4 plants in 2 plots/, 'the job reports the stored plants');

my $stored = $schema->resultset('Stock::Stock')->search({ uniquename => { -in => \@plant_names } })->count();
is($stored, 4, 'the plants are stored');

done_testing();
