use strict;
use warnings;

# Issue #6542: the Stability compatibility of a dataset counts environments (a
# location in a year), as the analysis does, not locations.

use Test::More;
use CXGN::Dataset;

my $traits = [[1, 'yield']];

# plots of all accessions in all environments ([location id, year])
sub plots {
    my ($environments, $n_accessions, $n_replicates) = @_;
    my @plots;
    foreach my $environment (@$environments) {
        foreach my $accession (1 .. $n_accessions) {
            push @plots, map { {
                trial_location_id => $environment->[0], year => $environment->[1],
                germplasm_stock_id => $accession, germplasm_uniquename => "acc$accession",
                observations => [{ trait_id => 1, value => 10 + $_ }],
            } } 1 .. $n_replicates;
        }
    }
    return \@plots;
}

sub check { return CXGN::Dataset->stability_compatibility(shift, $traits); }

my $years = [[5, 2023], [5, 2024], [5, 2025]];

my $result = check(plots($years, 30, 2));
is($result->{compatible}, 1, 'one location in three years is compatible');
is_deeply($result->{environments}, ['yield : 3'], 'three environments');
is_deeply($result->{traits}, ['yield'], 'trait');
ok(!$result->{warn}, 'no warning for 30 accessions with replicates in all environments');

$result = check(plots([[5, 2025], [6, 2025]], 30, 2));
is($result->{compatible}, 0, 'two locations in one year are not enough');
is_deeply($result->{environments}, ['yield : 2'], 'two environments');

is(check(plots([[5, 2025], [6, 2025], [5, 2024]], 30, 2))->{compatible}, 1, 'two locations, one of them in two years');
is(check(plots($years, 2, 2))->{compatible}, 0, 'two accessions are not enough');
is(check([])->{compatible}, 0, 'no phenotypes');

like(join("\n", keys %{check(plots($years, 10, 2))->{warn}}), qr/enough accessions \(n=10\)/, 'warning: few accessions');
like(join("\n", keys %{check(plots($years, 30, 1))->{warn}}), qr/GGE is not available/, 'warning: no replicates');

my $plots = plots($years, 30, 2);
$_->{observations} = [] for @{$plots}[0, 1];
like(join("\n", keys %{check($plots)->{warn}}), qr/needs the phenotype imputation/, 'warning: accession without a value in an environment');

$plots = plots($years, 30, 2);
$_->{observations}->[0]->{value} = '' for grep { $_->{year} == 2025 } @$plots;
is(check($plots)->{compatible}, 0, 'an environment without values does not count');

$plots = plots($years, 3, 2);
$_->{germplasm_uniquename} = 'Filler' for grep { $_->{germplasm_stock_id} == 3 } @$plots;
is(check($plots)->{compatible}, 0, 'the filler is not an accession');

done_testing();
