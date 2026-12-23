# Checks that a test run (-t) of bin/load_genotypes.pl leaves the database
# unchanged, and that a normal run stores the genotype.

use strict;
use warnings;

use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use SGN::Test::Fixture;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my $dbh = $f->dbh();

# clean_up_db removes the genotypeprops but not the genotypes: remove them here.
my ($max_genotype_id) = $dbh->selectrow_array('SELECT coalesce(max(genotype_id), 0) FROM genotype');
END {
    if ($f) {
        $dbh->do('DELETE FROM genotype WHERE genotype_id > ?', undef, $max_genotype_id);
        $f->clean_up_db();
    }
}

# The script reads its credentials from the environment (CXGN::DB::InsertDBH).
local $ENV{PGUSER} = $f->config->{dbuser};
local $ENV{PGPASSWORD} = $f->config->{dbpass};

my $accession = "load_genotypes_test_accession_$$";
my $project = "load_genotypes_test_project_$$";
my $protocol = "load_genotypes_test_protocol_$$";
my $population = "load_genotypes_test_population_$$";

# One accession (name:IGD number) with two markers, in the dosage_transposed format.
my $dir = tempdir(CLEANUP => 1);
my $file = "$dir/genotypes.txt";
open(my $fh, '>', $file) or die "Cannot write $file: $!";
print $fh "\tS1_100\tS1_200\n$accession:1234\t0\t2\n";
close($fh);

my $command = 'perl bin/load_genotypes.pl -H ' . $f->config->{dbhost} . ' -D ' . $f->config->{dbname}
    . " -i $file -p $project -y 2026 -g $population -m $protocol -a";

my @tables = qw(project projectprop nd_protocol nd_geolocation organism stock stock_relationship
                nd_experiment nd_experiment_protocol nd_experiment_project nd_experiment_stock
                nd_experiment_genotype genotype genotypeprop cvterm);

sub row_counts {
    return { map { $_ => ($dbh->selectrow_array("SELECT count(*) FROM public.$_"))[0] } @tables };
}

my $before = row_counts();
my $output = `$command -t 2>&1`;
like($output, qr/Storing new genotype for stock \Q$accession\E.*Test run \(-t\)/s, 'test run stored the genotype, then rolled back') or diag($output);
is_deeply(row_counts(), $before, 'test run (-t) left every table unchanged');

$output = `$command 2>&1`;
like($output, qr/Transaction succeeded/, 'normal run succeeded') or diag($output);
my ($genotypes) = $dbh->selectrow_array(
    'SELECT count(*) FROM genotype JOIN nd_experiment_genotype USING (genotype_id)
     JOIN nd_experiment_project USING (nd_experiment_id) JOIN project USING (project_id)
     WHERE project.name = ?', undef, $project);
is($genotypes, 1, 'normal run stored the genotype in the project');

done_testing();
