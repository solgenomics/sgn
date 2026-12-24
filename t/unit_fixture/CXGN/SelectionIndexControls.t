
use strict;
use warnings;

use lib 't/lib';

use Test::More;
use SGN::Test::Fixture;
use CXGN::BreederSearch;

# Selection index rankings must not be calculated when a selected control can't be used (issue #6668)

my $f = SGN::Test::Fixture->new();
my $dbh = $f->dbh();
my $bs = CXGN::BreederSearch->new( { dbh => $dbh });

my $trial_id = 139;
my ($dry_matter, $root_weight) = (70741, 70666);
my @traits = ($dry_matter, $root_weight);
my @weights = (1, -1);

my %name_of = map { $_->[0] => $_->[1] } @{ $dbh->selectall_arrayref("SELECT cvterm_id, name FROM cvterm WHERE cvterm_id IN (?, ?)", undef, @traits) };

# These temporary tables hide the real ones for this connection only, so the fixture is not changed
$dbh->do("CREATE TEMPORARY TABLE materialized_phenoview AS SELECT * FROM public.materialized_phenoview WHERE trial_id = $trial_id");
$dbh->do("CREATE TEMPORARY TABLE phenotype AS SELECT * FROM public.phenotype WHERE phenotype_id IN (SELECT phenotype_id FROM materialized_phenoview)");

sub rank {
    my ($controls, $allow_missing, $trait_ids) = @_;
    return $bs->avg_phenotypes_query($trial_id, $trait_ids || \@traits, \@weights, $controls, $allow_missing || 'false');
}

my $measured = $dbh->selectall_arrayref("SELECT accession_id, accession_name FROM accessions JOIN materialized_phenoview USING (accession_id) JOIN phenotype USING (phenotype_id) WHERE trait_id IN (?, ?) GROUP BY 1, 2 HAVING COUNT(DISTINCT trait_id) = 2 AND MIN(value::REAL) > 0 ORDER BY 1 LIMIT 2", undef, @traits);
my ($good_id, $good_name) = @{$measured->[0]};
my ($partial_id, $partial_name) = @{$measured->[1]};
my ($absent_id, $absent_name) = $dbh->selectrow_array("SELECT accession_id, accession_name FROM accessions WHERE NOT EXISTS (SELECT 1 FROM materialized_phenoview m WHERE m.accession_id = accessions.accession_id) ORDER BY 1 LIMIT 1");
$dbh->do("DELETE FROM materialized_phenoview WHERE accession_id = ? AND trait_id = ?", undef, $partial_id, $dry_matter);
ok($good_id && $partial_id && $absent_id, 'found the controls to test with');

# usable controls
my $valid = rank([$good_id, $good_id]);
ok(!$valid->{error}, 'no error with a control measured for both traits');
my ($good_row) = grep { $_->[0] =~ m{/stock/$good_id/} } @{$valid->{raw_avg_values}};
is_deeply([@$good_row[1, 2]], ['1.00', '1.00'], 'the control is scaled to 1 for both traits');

# empty controls stay optional
my $empty = rank(['', $good_id]);
ok(!$empty->{error}, 'an empty control is allowed');
($good_row) = grep { $_->[0] =~ m{/stock/$good_id/} } @{$empty->{raw_avg_values}};
isnt($good_row->[1], '1.00', 'the trait with an empty control is not scaled');
is($good_row->[2], '1.00', 'the trait with a control is scaled');
ok(!rank(['', ''])->{error}, 'all controls can be empty');

foreach my $allow_missing ('false', 'true') {
    # control from another trial
    my $absent = rank([$absent_id, $good_id], $allow_missing);
    like($absent->{error}, qr/Control \Q$absent_name\E has no value for trait \Q$name_of{$dry_matter}\E/, "absent control is named with its trait (allow_missing $allow_missing)");
    unlike($absent->{error}, qr/\Q$name_of{$root_weight}\E/, 'the trait with a usable control is not named');
    ok(!$absent->{weighted_values} && !$absent->{raw_avg_values}, 'nothing is ranked');

    # control measured for only one of the two traits
    my $partial = rank([$partial_id, $partial_id], $allow_missing);
    like($partial->{error}, qr/Control \Q$partial_name\E has no value for trait \Q$name_of{$dry_matter}\E/, "partly measured control is named with the missing trait (allow_missing $allow_missing)");
    unlike($partial->{error}, qr/\Q$name_of{$root_weight}\E/, 'the measured trait is not named');
    ok(!$partial->{weighted_values}, 'nothing is ranked');
}

# a control is usable for its own trait even if it has no value for another one
my $own_trait = rank([$good_id, $partial_id]);
ok(!$own_trait->{error}, 'control only needs a value for the trait it scales');
my ($mean) = $dbh->selectrow_array("SELECT ROUND(CAST(AVG(value::REAL) AS NUMERIC), 2) FROM materialized_phenoview JOIN phenotype USING (phenotype_id) WHERE trial_id = ? AND trait_id = ? AND accession_id = ?", undef, $trial_id, $root_weight, $partial_id);
my ($good_mean) = $dbh->selectrow_array("SELECT ROUND(CAST(AVG(value::REAL) AS NUMERIC), 2) FROM materialized_phenoview JOIN phenotype USING (phenotype_id) WHERE trial_id = ? AND trait_id = ? AND accession_id = ?", undef, $trial_id, $root_weight, $good_id);
($good_row) = grep { $_->[0] =~ m{/stock/$good_id/} } @{$own_trait->{raw_avg_values}};
is($good_row->[2], sprintf("%.2f", $good_mean / $mean), 'the trait is scaled by that control');

# control with a mean of zero
$dbh->do("UPDATE phenotype SET value = '0' WHERE phenotype_id IN (SELECT phenotype_id FROM materialized_phenoview WHERE trait_id = ? AND accession_id = ?)", undef, $dry_matter, $good_id);
my $zero = rank([$good_id, '']);
like($zero->{error}, qr/Control \Q$good_name\E has a mean that rounds to zero for trait \Q$name_of{$dry_matter}\E/, 'control with a mean of zero is refused');

done_testing();
