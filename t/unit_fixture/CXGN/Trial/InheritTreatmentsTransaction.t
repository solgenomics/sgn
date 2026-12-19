# New plants, subplots and tissue samples and the treatments they inherit from their parent
# are saved in one transaction: if storing the inherited treatments fails, no new unit is left behind.

use strict;
use warnings;

use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use JSON;
use DateTime;
use File::Temp 'tempfile';
use CXGN::Trial;
use CXGN::Trial::TrialDesign;
use CXGN::Trial::TrialCreate;
use CXGN::Trial::TrialLayout;
use CXGN::Trait::Treatment;
use CXGN::Phenotypes::StorePhenotypes;

my $f = SGN::Test::Fixture->new();
END { $f->clean_up_db() if $f; }
my $schema = $f->bcs_schema;
my $dbh = $schema->storage->dbh();

my (undef, $nd_experiment_ids_file) = tempfile(TMPDIR => 1, UNLINK => 1);
my $timestamp = DateTime->now()->ymd()."_".DateTime->now()->hms();
my $phenotype_store_config = {
    basepath => $f->config->{basepath},
    dbhost => $f->config->{dbhost},
    dbuser => $f->config->{dbuser},
    dbname => $f->config->{dbname},
    dbpass => $f->config->{dbpass},
    temp_file_nd_experiment_id => $nd_experiment_ids_file,
    user_id => 41,
    metadata_hash => { archived_file => 'none', archived_file_type => 'new stock treatment auto inheritance', operator => 'janedoe', date => $timestamp },
};

my $treatment = CXGN::Trait::Treatment->new({
    bcs_schema => $schema,
    name => 'transaction inheritance test treatment',
    definition => 'A treatment used to test that inherited treatments are stored with the new units.',
    format => 'numeric'
});
$treatment->store(encode_json(['Experimental treatment ontology|EXPERIMENT_TREATMENT:0000000']));
my $treatment_id = $treatment->cvterm_id();
my ($treatment_name) = $dbh->selectrow_array(
    "SELECT cvterm.name || '|' || db.name || ':' || dbxref.accession FROM cvterm JOIN dbxref USING(dbxref_id) JOIN db USING(db_id) WHERE cvterm_id = ?",
    undef, $treatment_id);

# A trial with treatment values 3 and 5 on two of its plots
sub trial_with_treated_plots {
    my $name = shift;
    my $design = CXGN::Trial::TrialDesign->new();
    $design->set_trial_name($name);
    $design->set_stock_list([ 'test_accession1', 'test_accession2' ]);
    $design->set_plot_start_number(1);
    $design->set_plot_number_increment(1);
    $design->set_number_of_blocks(1);
    $design->set_design_type('RCBD');
    $design->calculate_design();
    my $trial_id = CXGN::Trial::TrialCreate->new({
        chado_schema => $schema, dbh => $f->dbh(), owner_id => 41, design => $design->get_design(), program => 'test',
        trial_year => '2026', trial_description => 'InheritTreatmentsTransaction.t', trial_location => 'test_location',
        trial_name => $name, design_type => 'RCBD', operator => 'janedoe',
    })->save_trial()->{trial_id};
    ok($trial_id, "trial $name created");

    my $layout = CXGN::Trial::TrialLayout->new({ schema => $schema, trial_id => $trial_id, experiment_type => 'field_layout' })->get_design();
    my @plots = sort { $a cmp $b } map { $_->{plot_name} } values %$layout;
    my %plot_value = ($plots[0] => '3', $plots[1] => '5');
    my $store = CXGN::Phenotypes::StorePhenotypes->new(
        %$phenotype_store_config,
        bcs_schema => $schema,
        metadata_schema => $f->metadata_schema,
        phenome_schema => $f->phenome_schema,
        stock_list => \@plots,
        trait_list => [ $treatment_name ],
        values_hash => { map { $_ => { $treatment_name => [ $plot_value{$_}, $timestamp, 'janedoe', '', '' ] } } @plots },
        metadata_hash => { archived_file => 'none', archived_file_type => 'treatment inheritance test', operator => 'janedoe', date => $timestamp },
        composable_validation_check_name => $f->config->{composable_validation_check_name}
    );
    my ($verify_warning, $verify_error) = $store->verify();
    ok(!$verify_error, "$name plot treatments verify") or diag($verify_error);
    my ($store_error) = $store->store();
    ok(!$store_error, "$name plot treatments stored") or diag($store_error);

    my $trial = CXGN::Trial->new({ bcs_schema => $schema, trial_id => $trial_id, phenome_schema => $f->phenome_schema, metadata_schema => $f->metadata_schema });
    return ($trial, \%plot_value);
}

sub stock_count {
    my $type = SGN::Model::Cvterm->get_cvterm_row($schema, $_[0], 'stock_type')->cvterm_id();
    return $schema->resultset('Stock::Stock')->search({ type_id => $type })->count();
}

sub treatment_value_count {
    my ($count) = $dbh->selectrow_array("SELECT count(*) FROM phenotype WHERE cvalue_id = ?", undef, $treatment_id);
    return $count;
}

# Values of the treatment for every stock whose name starts with the prefix
sub treatment_values {
    my $prefix = shift;
    my $rows = $dbh->selectall_arrayref(
        "SELECT stock.uniquename, phenotype.value FROM stock JOIN nd_experiment_stock USING(stock_id) JOIN nd_experiment_phenotype USING(nd_experiment_id)
         JOIN phenotype USING(phenotype_id) WHERE phenotype.cvalue_id = ? AND left(stock.uniquename, length(?)) = ?", undef, $treatment_id, $prefix, $prefix);
    return { map { $_->[0] => $_->[1] } @$rows };
}

# Runs the code while storing the inherited treatments writes the values and then reports an error
my $original_store = \&CXGN::Phenotypes::StorePhenotypes::store;
sub with_failing_inheritance {
    my $code = shift;
    no warnings 'redefine';
    local *CXGN::Phenotypes::StorePhenotypes::store = sub {
        $original_store->(@_);
        return ('Synthetic failure after inherited treatment inserts');
    };
    return $code->();
}

# Creates the units with a failing inheritance, checks nothing is left, then creates them for real.
sub check_unit_type {
    my (%args) = @_;
    my ($label, $type, $create, $is_success, $has_entries) = @args{qw(label type create is_success has_entries)};
    my $units_before = stock_count($type);
    my $values_before = treatment_value_count();

    my $result = with_failing_inheritance($create);
    ok(!$is_success->($result), "$label: failure of the treatment inheritance is reported");
    is(stock_count($type), $units_before, "$label: no new unit is left after the failure");
    is(treatment_value_count(), $values_before, "$label: no inherited treatment value is left after the failure");
    ok(!$has_entries->(), "$label: the trial does not record the units after the failure");

    $result = $create->();
    ok($is_success->($result), "$label: units are created when the inheritance succeeds");
    cmp_ok(stock_count($type), '>', $units_before, "$label: new units exist");
    ok($has_entries->(), "$label: the trial records the units");
}

my ($plant_trial, $plant_plot_values) = trial_with_treated_plots('inherit_txn_plant_trial');
check_unit_type(
    label => 'plants',
    type => 'plant',
    create => sub { $plant_trial->create_plant_entities(2, 1, undef, undef, undef, undef, $phenotype_store_config) },
    is_success => sub { ref($_[0]) eq 'HASH' && $_[0]->{success} },
    has_entries => sub { $plant_trial->has_plant_entries() },
);
foreach my $plot (sort keys %$plant_plot_values) {
    is_deeply(treatment_values($plot.'_plant_'), { map { $plot."_plant_$_" => $plant_plot_values->{$plot} } (1, 2) }, "plants of $plot inherit its treatment");
}

check_unit_type(
    label => 'tissue samples',
    type => 'tissue_sample',
    create => sub { $plant_trial->create_tissue_samples(['leaf'], 1, 0, undef, undef, $phenotype_store_config) },
    is_success => sub { $_[0] },
    has_entries => sub { $plant_trial->has_tissue_sample_entries() },
);
foreach my $plot (sort keys %$plant_plot_values) {
    is_deeply(treatment_values($plot.'_plant_'), { map { ($plot."_plant_$_" => $plant_plot_values->{$plot}, $plot."_plant_$_"."_leaf" => $plant_plot_values->{$plot}) } (1, 2) }, "tissue samples of the plants of $plot inherit its treatment");
}

my ($subplot_trial, $subplot_plot_values) = trial_with_treated_plots('inherit_txn_subplot_trial');
check_unit_type(
    label => 'subplots',
    type => 'subplot',
    create => sub { $subplot_trial->create_subplot_entities(2, 1, undef, undef, $phenotype_store_config) },
    is_success => sub { $_[0] },
    has_entries => sub { $subplot_trial->has_subplot_entries() },
);
foreach my $plot (sort keys %$subplot_plot_values) {
    is_deeply(treatment_values($plot.'_subplot_'), { map { $plot."_subplot_$_" => $subplot_plot_values->{$plot} } (1, 2) }, "subplots of $plot inherit its treatment");
}

# The trial has a treatment, but no parent of the new units has a value of it: the units are created without inherited values
my ($untreated_trial, $untreated_plot_values) = trial_with_treated_plots('inherit_txn_untreated_parents_trial');
ok($untreated_trial->create_plant_entities(2, 0, undef, undef, undef, undef, $phenotype_store_config)->{success}, 'plants created without inheriting the plot treatments');
my $untreated_layout = CXGN::Trial::TrialLayout->new({ schema => $schema, trial_id => $untreated_trial->get_trial_id(), experiment_type => 'field_layout' })->get_design();
my $plant_number = scalar(map { @{ $_->{plant_names} || [] } } values %$untreated_layout);
cmp_ok($plant_number, '>', 0, 'the trial has plants');
my $samples_before = stock_count('tissue_sample');
my $values_before = treatment_value_count();
is($untreated_trial->create_tissue_samples(['leaf'], 1, 0, undef, undef, $phenotype_store_config), 1, 'tissue samples of plants without treatment values: no error');
is(stock_count('tissue_sample') - $samples_before, $plant_number, 'tissue samples of plants without treatment values: created');
is(treatment_value_count(), $values_before, 'tissue samples of plants without treatment values: no value inherited');

done_testing();
