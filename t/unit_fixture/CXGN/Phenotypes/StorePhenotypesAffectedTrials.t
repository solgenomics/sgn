use strict;
use warnings;

# Tests CXGN::Phenotypes::StorePhenotypes::affected_trial_ids: the trials whose
# phenotype data was changed (new, overwritten or removed values) by the last
# store(). Callers clear the cached analysis data of these trials.

use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use CXGN::Phenotypes::StorePhenotypes;

my $f = SGN::Test::Fixture->new();
END { if ($f) { $f->clean_up_db(); undef $f; } }

# A trait without stored values in the fixture and not used by other tests.
my $trait = 'plant height measurement in cm|CO_334:0000018';

# plots of the trials 139 (Kasese solgs trial) and 141 (trial2 NaCRRI)
my $plot_139 = 'KASESE_TP2013_1000';
my $plot_141 = 'UG120001_block:1_plot:TP1_2012_NaCRRI';

my $store_count = 0;

sub store_values {
    my ($values, %opts) = @_;

    my %values_hash = map { $_ => { $trait => [ $values->{$_}, '' ] } } keys %$values;
    $store_count++;

    my $store_phenotypes = CXGN::Phenotypes::StorePhenotypes->new(
        basepath                   => $f->config->{basepath},
        dbhost                     => $f->config->{dbhost},
        dbname                     => $f->config->{dbname},
        dbuser                     => $f->config->{dbuser},
        dbpass                     => $f->config->{dbpass},
        temp_file_nd_experiment_id => $f->config->{cluster_shared_tempdir} . "/test_temp_nd_experiment_id_delete",
        bcs_schema                 => $f->bcs_schema,
        metadata_schema            => $f->metadata_schema,
        phenome_schema             => $f->phenome_schema,
        user_id                    => 41,
        stock_list                 => [ sort keys %values_hash ],
        trait_list                 => [ $trait ],
        values_hash                => \%values_hash,
        has_timestamps             => 0,
        overwrite_values           => $opts{overwrite} || 0,
        remove_values              => $opts{remove} || 0,
        metadata_hash              => { operator => 'janedoe', date => sprintf('2026-12-08_10:00:%02d', $store_count) },
        composable_validation_check_name => $f->config->{composable_validation_check_name},
    );

    is_deeply($store_phenotypes->affected_trial_ids, [], 'no affected trials before storing');

    my ($error, $success) = $store_phenotypes->store();
    ok(!$error, 'values stored') or diag $error;

    return $store_phenotypes;
}

my $store = store_values({ $plot_141 => 100 });
is_deeply($store->affected_trial_ids, [141], 'a new value affects its trial');

$store = store_values({ $plot_141 => 100 });
is_deeply($store->affected_trial_ids, [], 'a skipped existing value affects no trial');

$store = store_values({ $plot_141 => 120 });
is_deeply($store->affected_trial_ids, [], 'a different value without overwrite affects no trial');

$store = store_values({ $plot_141 => 130 }, overwrite => 1);
is_deeply($store->affected_trial_ids, [141], 'an overwritten value affects its trial');

$store = store_values({ $plot_141 => 130, $plot_139 => 90 }, overwrite => 1);
is_deeply($store->affected_trial_ids, [139], 'only the trial with a changed value is affected');

$store = store_values({ $plot_141 => 140, $plot_139 => 95 }, overwrite => 1);
is_deeply($store->affected_trial_ids, [139, 141], 'all trials with changed values are affected, sorted');

$store->store();
is_deeply($store->affected_trial_ids, [], 'a repeated store() resets the affected trials');

$store = store_values({ $plot_141 => '' }, overwrite => 1, remove => 1);
is_deeply($store->affected_trial_ids, [141], 'a removed value affects its trial');

done_testing();
