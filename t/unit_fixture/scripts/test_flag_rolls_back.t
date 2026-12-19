# Checks that a test run (-t) of the loading scripts leaves the database
# unchanged: each script makes its changes, then rolls them back.

use strict;
use warnings;

use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use Excel::Writer::XLSX;
use SGN::Test::Fixture;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my $dbh = $f->dbh();
my @phenotype_ids;
my $username = "test_flag_user_$$";
my $title = "test flag blast db $$";
my $group = "test flag group $$";

# clean_up_db does not cover accounts and BLAST entries: remove them here,
# in case a test run does store them.
END {
    if ($f) {
        $dbh->do('DELETE FROM sgn_people.sp_person_roles WHERE sp_person_id IN (SELECT sp_person_id FROM sgn_people.sp_person WHERE username = ?)', undef, $username);
        $dbh->do('DELETE FROM sgn_people.sp_person WHERE username = ?', undef, $username);
        $dbh->do('DELETE FROM sgn.blast_db_blast_db_group WHERE blast_db_id IN (SELECT blast_db_id FROM sgn.blast_db WHERE title = ?) OR blast_db_group_id IN (SELECT blast_db_group_id FROM sgn.blast_db_group WHERE name = ?)', undef, $title, $group);
        $dbh->do('DELETE FROM sgn.blast_db WHERE title = ?', undef, $title);
        $dbh->do('DELETE FROM sgn.blast_db_group WHERE name = ?', undef, $group);
        $schema->resultset('Phenotype::Phenotype')->search({ phenotype_id => \@phenotype_ids })->delete() if @phenotype_ids;
        $f->clean_up_db();
    }
}

# The scripts read their credentials from the environment (CXGN::DB::InsertDBH).
local $ENV{PGUSER} = $f->config->{dbuser};
local $ENV{PGPASSWORD} = $f->config->{dbpass};
my $db_args = '-H ' . $f->config->{dbhost} . ' -D ' . $f->config->{dbname};
my $dir = tempdir(CLEANUP => 1);

sub write_xlsx {
    my ($file, @rows) = @_;
    my $book = Excel::Writer::XLSX->new($file);
    my $sheet = $book->add_worksheet();
    $sheet->write_row($_, 0, $rows[$_]) for 0 .. $#rows;
    $book->close();
}

sub test_run {
    my ($script, $file) = @_;
    return `perl bin/$script $db_args -i $file -t 2>&1`;
}

# update_cvterm_annotations.pl: the phenotype must stay on the old term.
my $template = $schema->resultset('Cv::Cvterm')->find(70741);
my $db = $template->dbxref->db;
my %term;
for my $which ('old', 'new') {
    my $dbxref = $schema->resultset('General::Dbxref')->create({
        db_id => $db->db_id, accession => "test_flag_${which}_$$",
    });
    $term{$which} = $schema->resultset('Cv::Cvterm')->create({
        name => "test flag $which term $$", cv_id => $template->cv_id,
        dbxref_id => $dbxref->dbxref_id,
    });
}
my $phenotype = $schema->resultset('Phenotype::Phenotype')->create({
    uniquename    => "test_flag_phenotype_$$",
    observable_id => $term{old}->cvterm_id,
    cvalue_id     => $term{old}->cvterm_id,
    value         => 1,
});
push @phenotype_ids, $phenotype->phenotype_id;

my $terms_file = "$dir/terms.xlsx";
write_xlsx($terms_file, [ map { $db->name . ':' . $term{$_}->dbxref->accession } ('old', 'new') ]);
my $output = test_run('update_cvterm_annotations.pl', $terms_file);
like($output, qr/Updating cvterm .*Test run \(-t\)/s, 'update_cvterm_annotations.pl updated, then rolled back') or diag($output);
$phenotype->discard_changes();
is($phenotype->observable_id, $term{old}->cvterm_id, 'update_cvterm_annotations.pl -t left the phenotype on the old term');

# load_people.pl: no account may be created.
my $people_file = "$dir/people.xlsx";
write_xlsx($people_file, [qw(first_name last_name username email)], ['Test', 'Flag', $username, "$username\@example.org"]);
$output = test_run('load_people.pl', $people_file);
like($output, qr/SP PERSON ID = \d+.*Test run \(-t\)/s, 'load_people.pl stored the account, then rolled back') or diag($output);
my ($people) = $dbh->selectrow_array('SELECT count(*) FROM sgn_people.sp_person WHERE username = ?', undef, $username);
is($people, 0, 'load_people.pl -t created no account');

# load_blast.pl: no BLAST database entry may be created.
my $blast_file = "$dir/blast.xlsx";
write_xlsx($blast_file, [qw(file_base title type update_freq index_seqs blast_db_group)], ["test_flag_$$", $title, 'nucleotide', 'monthly', 't', $group]);
$output = test_run('load_blast.pl', $blast_file);
like($output, qr/\Q$title\E.*Test run \(-t\)/s, 'load_blast.pl read the row, then rolled back') or diag($output);
my ($blast_dbs) = $dbh->selectrow_array('SELECT count(*) FROM sgn.blast_db WHERE title = ?', undef, $title);
is($blast_dbs, 0, 'load_blast.pl -t created no BLAST database entry');

done_testing();
