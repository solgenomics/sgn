# Checks that bin/update_cvterm_annotations.pl moves phenotypes to the new
# term in both observable_id and cvalue_id.

use strict;
use warnings;

use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use Spreadsheet::WriteExcel;
use SGN::Test::Fixture;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my @phenotype_ids;

END {
    if ($f) {
        $schema->resultset('Phenotype::Phenotype')->search({ phenotype_id => \@phenotype_ids })->delete() if @phenotype_ids;
        $f->clean_up_db();
    }
}

# Two temporary terms in the same cv and db as a fixture trait.
my $template = $schema->resultset('Cv::Cvterm')->find(70741);
my $db = $template->dbxref->db;
my %term;
for my $which ('old', 'new') {
    my $dbxref = $schema->resultset('General::Dbxref')->create({
        db_id => $db->db_id, accession => "update_annot_${which}_$$",
    });
    $term{$which} = $schema->resultset('Cv::Cvterm')->create({
        name => "update annotations $which term $$", cv_id => $template->cv_id,
        dbxref_id => $dbxref->dbxref_id,
    });
}

for my $n (1 .. 2) {
    my $phenotype = $schema->resultset('Phenotype::Phenotype')->create({
        uniquename    => "update_annot_phenotype_${n}_$$",
        observable_id => $term{old}->cvterm_id,
        cvalue_id     => $term{old}->cvterm_id,
        value         => $n,
    });
    push @phenotype_ids, $phenotype->phenotype_id;
}

my $dir = tempdir(CLEANUP => 1);
my $file = "$dir/terms.xls";
my $book = Spreadsheet::WriteExcel->new($file);
$book->add_worksheet()->write_row(0, 0, [
    $db->name . ':' . $term{old}->dbxref->accession,
    $db->name . ':' . $term{new}->dbxref->accession,
]);
$book->close();

# The script reads its credentials from the environment (CXGN::DB::InsertDBH).
local $ENV{PGUSER} = $f->config->{dbuser};
local $ENV{PGPASSWORD} = $f->config->{dbpass};
my $dbhost = $f->config->{dbhost};
my $dbname = $f->config->{dbname};
my $output = `perl bin/update_cvterm_annotations.pl -H $dbhost -D $dbname -i $file 2>&1`;
like($output, qr/Script Complete/, 'script finished') or diag($output);

my $rows = $schema->resultset('Phenotype::Phenotype')->search({ phenotype_id => \@phenotype_ids });
is($rows->search({ observable_id => $term{new}->cvterm_id })->count(), 2, 'observable_id moved to the new term');
is($rows->search({ cvalue_id => $term{new}->cvterm_id })->count(), 2, 'cvalue_id moved to the new term');

done_testing();
