
# Genotype loads that cannot be stored tell the user why: a new protocol with
# the name of an existing one (refused before the job), and a database error
# in the job.

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use File::Temp qw | tempdir |;
use File::Slurp qw | write_file |;
use JSON;

my $f = SGN::Test::Fixture->new();
my $dbh = $f->bcs_schema->storage->dbh;
my $base = 'http://localhost:3010';
my $mech = Test::WWW::Mechanize->new(timeout => 400);
$mech->post_ok("$base/ajax/user/login", [ username => 'janedoe', password => 'secretpw' ], 'login');

my $acc = $dbh->selectcol_arrayref("SELECT uniquename FROM stock s JOIN cvterm t ON t.cvterm_id = s.type_id
                                    WHERE t.name = 'accession' AND uniquename LIKE 'UG12%' ORDER BY uniquename LIMIT 5");
my ($location) = $dbh->selectrow_array("SELECT nd_geolocation_id FROM nd_geolocation WHERE description = 'Cornell Biotech'");
my ($program) = $dbh->selectrow_array("SELECT p.project_id FROM project p JOIN projectprop pp USING (project_id) JOIN cvterm t ON t.cvterm_id = pp.type_id WHERE t.name = 'breeding_program' AND p.name = 'test'");
my $dir = tempdir(CLEANUP => 1);
write_file("$dir/calls.vcf", join("\n", '##fileformat=VCFv4.2', '##FORMAT=<ID=GT,Number=1,Type=String,Description="Genotype">',
    join("\t", '#CHROM', qw(POS ID REF ALT QUAL FILTER INFO FORMAT), @$acc),
    map { my $i = $_; join("\t", 'chr01', 1000 * $i, "gt_error_mk$i", 'A', 'G', '.', 'PASS', '.', 'GT', map { ('0/0', '0/1', '1/1')[($_ + $i) % 3] } 1 .. @$acc) } 1 .. 4) . "\n");

my $upload = sub {
    my ($project, $protocol) = @_;
    $mech->post("$base/ajax/genotype/upload", Content_Type => 'form-data', Content => [
        upload_genotype_vcf_file_input => [ "$dir/calls.vcf", 'calls.vcf' ], upload_genotype_vcf_observation_type => 'accession',
        upload_genotype_vcf_project_name => $project, upload_genotype_vcf_project_description => 'test', upload_genotype_breeding_program_select => $program,
        upload_genotype_year_select => 2026, upload_genotype_location_select => $location, upload_genotype_vcf_facility_select => 'None',
        upload_genotype_vcf_protocol_name => $protocol, upload_genotypes_protocol_description_input => 'test',
        upload_genotype_vcf_reference_genome_name => 'Mesculenta_511_v7', upload_genotypes_species_name_input => 'Manihot esculenta', upload_genotype_accept_warnings => 1,
    ]);
    return decode_json($mech->content);
};
my $count = sub { return ($dbh->selectrow_array("SELECT count(*) FROM $_[0]"))[0]; };
my $first = $upload->('gt_error_project_1', 'gt_error_protocol');
is($first->{success}, 1, 'first load') or diag($mech->content);

# the name of an existing protocol is refused before anything is archived or started
my ($jobs, $files) = map { $count->($_) } qw(sgn_people.sp_job metadata.md_files);
my $same = $upload->('gt_error_project_2', 'gt_error_protocol');
ok(!$same->{success}, 'a new protocol with the name of another is refused');
like($same->{error} // '', qr/^A protocol with the name 'gt_error_protocol' already exists\. Select that protocol/, 'in plain words');
is($count->('sgn_people.sp_job'), $jobs, 'no job was started');
is($count->('metadata.md_files'), $files, 'no file was archived');

# a database error in the job: a name longer than its column
my $failed = $upload->('gt_error_project_2', 'x' x 300);
ok(!$failed->{success}, 'a load with a database error fails');
like($failed->{error} // '', qr/value too long/, 'and the answer gives the reason');
my ($status, $message) = $dbh->selectrow_array("SELECT status, args->'additional_args'->>'error_messages' FROM sgn_people.sp_job ORDER BY sp_job_id DESC LIMIT 1");
is($status, 'failed', 'the job is marked failed');
like($message // '', qr/value too long/, 'and keeps the reason');

$mech->get("$base/ajax/genotyping_protocol/delete/$first->{nd_protocol_id}") if $first->{nd_protocol_id};
foreach my $name (qw(gt_error_project_1 gt_error_project_2)) {
    my $row = $f->bcs_schema->resultset('Project::Project')->find({ name => $name });
    $row->delete() if $row;
}
$f->clean_up_db();
done_testing();
