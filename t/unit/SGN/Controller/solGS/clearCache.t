use strict;
use warnings;

# Unit tests for SGN::Controller::solGS::clearCache: clearing the cached
# analysis data of trials whose phenotype data changed, and of the populations
# that depend on them (composite training-selection dirs, training-selection
# prediction outputs, combined trials, datasets and lists).
#
# No database is used: the dataset and list lookups are mocked. All files are
# written to a disposable directory laid out like the analysis data root:
#   <root>/<analysis_type>/trials/<pop_id>/{cache,tempfiles}
#   <root>/solgs/tempfiles/{datasets,lists}

use Test::More;
use Test::MockModule;
use Test::MockObject;
use File::Temp qw(tempdir);
use File::Path qw(make_path remove_tree);
use File::Spec::Functions qw(catdir catfile);
use File::Slurp qw(write_file);
use String::CRC32;
use SGN::Controller::solGS::clearCache;
use SGN::Controller::solGS::geneticGain;

my @analysis_types = @SGN::Controller::solGS::clearCache::ANALYSIS_TYPES;
my $root = tempdir('clearCacheXXXXXX', TMPDIR => 1, CLEANUP => 1);
my $clear = SGN::Controller::solGS::clearCache->new;

my $combo_pops_id = crc32(join('', 139, 141));

# Trials of the cached datasets, used instead of CXGN::Dataset.
my %dataset_trials = (8 => [139, 141], 9 => [165]);
my $clear_mock = Test::MockModule->new('SGN::Controller::solGS::clearCache');
$clear_mock->mock(get_dataset_trials => sub {
    my ($self, $c, $dataset_id) = @_;
    $dataset_id =~ s/dataset_//;
    return $dataset_trials{$dataset_id} || [];
});

# Lists with the trials, used instead of the sgn_people.list_item query.
my %trial_lists = (141 => [10]);
my $lists_error;
my @list_queries;
my $model = Test::MockObject->new;
$model->mock(get_lists_with_trials => sub {
    my ($self, $trial_ids) = @_;
    push @list_queries, [ sort @$trial_ids ];
    die $lists_error if $lists_error;
    my %ids = map { $_ => 1 } map { @{ $trial_lists{$_} || [] } } @$trial_ids;
    return [ sort { $a <=> $b } keys %ids ];
});
my $search = Test::MockObject->new;
$search->mock(model => sub { $model });

my $files = Test::MockObject->new;
$files->mock(get_solgs_dirs => sub { die 'the analysis dirs are set in the stash' });

my %controllers = ('solGS::Search' => $search, 'solGS::Files' => $files);

my @logged_errors;
my $logger = Test::MockObject->new;
$logger->mock(error => sub { push @logged_errors, $_[1] });

my ($user, $request_args);
my $context = Test::MockObject->new;
$context->mock(stash => sub { $context->{stash} });
$context->mock(controller => sub {
    my ($self, $name) = @_;
    return $controllers{$name} || die "Unexpected controller: $name";
});
$context->mock(log => sub { $logger });
$context->mock(user => sub { $user });
my $request = Test::MockObject->new;
$request->mock(params => sub { $request_args });
$context->mock(req => sub { $request });

sub reset_context {
    $context->{stash} = {
        (map { ("${_}_dir" => catdir($root, $_, 'trials')) } @analysis_types),
        solgs_lists_dir    => catdir($root, 'solgs', 'tempfiles', 'lists'),
        solgs_datasets_dir => catdir($root, 'solgs', 'tempfiles', 'datasets'),
    };
    @logged_errors = ();
    @list_queries = ();
    $lists_error = undef;
}

sub pop_file {
    my ($type, $pop_id, $sub_dir, $name) = @_;
    return catfile($root, $type, 'trials', $pop_id, $sub_dir, $name);
}

sub shared_file {
    my ($type, $name) = @_;
    return catfile($root, 'solgs', 'tempfiles', "${type}s", $name);
}

sub create_files {
    for my $file (@_) {
        my ($volume, $dir) = File::Spec->splitpath($file);
        make_path($dir);
        write_file($file, 'cached');
    }
}

# A cache tree with trials 139, 141 and 165, the 139 (training) - 141
# (selection) pair, the combined trials 139+141, the datasets 8 (139, 141) and
# 9 (165), and the lists 10 (141) and 99 (none).
sub build_cache_tree {
    remove_tree($root, { keep_root => 1 });

    my $boxplot_context = Test::MockObject->new;
    $boxplot_context->{stash} = {
        training_pop_id => 139, selection_pop_id => 141,
        trait_id => 70666, genotyping_protocol_id => 1,
    };
    $boxplot_context->mock(stash => sub { $boxplot_context->{stash} });
    SGN::Controller::solGS::geneticGain->new->boxplot_id($boxplot_context);
    my $boxplot_id = $boxplot_context->stash->{boxplot_id};

    my %f = (
        trial_141_solgs   => pop_file('solgs', 141, 'cache', 'phenotype_data_141.txt'),
        trial_141_geno    => pop_file('solgs', 141, 'cache', 'genotype_data_141-GP-1.txt'),
        trial_141_temp    => pop_file('solgs', 141, 'tempfiles', 'input_files_DMCP-141.txt'),
        trial_141_anova   => pop_file('anova', 141, 'cache', 'anova_table_html_141-70666.txt'),
        trial_141_kinship => pop_file('kinship', 141, 'cache', 'kinship_141-GP-1.txt'),
        trial_139_solgs   => pop_file('solgs', 139, 'cache', 'phenotype_data_139.txt'),
        trial_139_model   => pop_file('solgs', 139, 'cache', 'rrblup_training_gebvs_DMCP-139-GP-1.txt'),
        trial_139_anova   => pop_file('anova', 139, 'cache', 'anova_table_html_139-70666.txt'),
        trial_165_solgs   => pop_file('solgs', 165, 'cache', 'phenotype_data_165.txt'),
        trial_165_anova   => pop_file('anova', 165, 'cache', 'anova_table_html_165-70666.txt'),

        # training 139 - selection 141 pair
        pair_dir_file     => pop_file('solgs', '139-141', 'cache', 'selection_report.txt'),
        pair_gebvs        => pop_file('solgs', 139, 'cache', 'rrblup_selection_gebvs_DMCP-139-141-GP-1.txt'),
        pair_output_files => pop_file('solgs', 139, 'tempfiles', 'output_files_DMCP-139-141.txt'),
        pair_legacy_name  => pop_file('solgs', 139, 'cache', 'selected_traits_gebv_139_141.txt'),
        pair_boxplot      => pop_file('solgs', $boxplot_id, 'cache', "genetic_gain_plot_${boxplot_id}.png"),
        # similar ids that are not the changed trials
        pair_1410         => pop_file('solgs', 139, 'cache', 'rrblup_selection_gebvs_DMCP-139-1410-GP-1.txt'),
        pair_dir_1410     => pop_file('solgs', '139-1410', 'cache', 'selection_report.txt'),
        pair_dir_165_139  => pop_file('solgs', '165-139', 'cache', 'selection_report.txt'),

        # combined trials 139 + 141
        combo_catalogue   => pop_file('solgs', $combo_pops_id, 'cache', 'combined_pops_catalogue_file'),
        combo_index       => pop_file('solgs', $combo_pops_id, 'cache', 'index.db'),
        combo_pheno       => pop_file('solgs', $combo_pops_id, 'cache', "phenotype_data_${combo_pops_id}.txt"),
        combo_temp        => pop_file('solgs', $combo_pops_id, 'tempfiles', "combine-pops-${combo_pops_id}-DMCP.txt"),
        combo_anova       => pop_file('anova', $combo_pops_id, 'cache', "anova_table_html_${combo_pops_id}-1.txt"),
        combo_pair        => pop_file('solgs', 165, 'cache', "rrblup_selection_gebvs_DMCP-165-${combo_pops_id}-GP-1.txt"),

        # datasets
        dataset_8_dir     => pop_file('solgs', 'dataset_8', 'cache', 'phenotype_data_dataset_8.txt'),
        dataset_8_shared  => shared_file('dataset', 'phenotype_data_dataset_8.txt'),
        dataset_8_geno    => shared_file('dataset', 'genotype_data_dataset_8-GP-1.txt'),
        dataset_9_dir     => pop_file('solgs', 'dataset_9', 'cache', 'phenotype_data_dataset_9.txt'),
        dataset_9_shared  => shared_file('dataset', 'phenotype_data_dataset_9.txt'),
        dataset_8_pair    => pop_file('solgs', 165, 'cache', 'rrblup_selection_gebvs_DMCP-165-dataset_8-GP-1.txt'),

        # lists
        list_10_shared    => shared_file('list', 'phenotype_data_list_10.txt'),
        list_10_geno      => shared_file('list', 'genotype_data_list_10-GP-1.txt'),
        list_10_dir       => pop_file('pca', 'list_10', 'cache', 'pca_scores_list_10.txt'),
        list_10_pair      => pop_file('solgs', 139, 'cache', 'rrblup_selection_gebvs_DMCP-139-list_10-GP-1.txt'),
        list_99_shared    => shared_file('list', 'phenotype_data_list_99.txt'),
        list_100_shared   => shared_file('list', 'phenotype_data_list_100.txt'),
    );

    create_files(values %f);
    write_file($f{combo_catalogue}, "combo_pops_id\ttrials_ids\n${combo_pops_id}\t139,141");

    return \%f;
}

sub removed {
    my ($f, @keys) = @_;
    ok(!-e $f->{$_}, "removed: $_") for @keys;
}

sub kept {
    my ($f, @keys) = @_;
    ok(-e $f->{$_}, "kept: $_") for @keys;
}

subtest 'clearing a changed trial clears its data and the populations that depend on it' => sub {
    reset_context();
    my $f = build_cache_tree();

    ok($clear->clear_trials_cache($context, [141]), 'clear_trials_cache returns true');
    is_deeply(\@list_queries, [[141]], 'the lists are looked up for the changed trial');

    removed($f, qw(trial_141_solgs trial_141_geno trial_141_temp trial_141_anova trial_141_kinship));
    removed($f, qw(pair_dir_file pair_gebvs pair_output_files pair_legacy_name));
    removed($f, qw(combo_pheno combo_temp combo_anova combo_pair));
    removed($f, qw(dataset_8_dir dataset_8_shared dataset_8_geno dataset_8_pair));
    removed($f, qw(list_10_shared list_10_geno list_10_dir list_10_pair));

    kept($f, qw(trial_139_solgs trial_139_model trial_139_anova trial_165_solgs trial_165_anova));
    kept($f, qw(pair_1410 pair_dir_1410 pair_dir_165_139));
    kept($f, qw(combo_catalogue combo_index));
    kept($f, qw(dataset_9_dir dataset_9_shared list_99_shared list_100_shared));

    ok(!-d catdir($root, 'solgs', 'trials', '141', 'cache'), 'the trial cache dir is removed');
    ok(!-d catdir($root, 'solgs', 'trials', '141', 'tempfiles'), 'the trial tempfiles dir is removed');
    is_deeply(\@logged_errors, [], 'no errors logged');
};

subtest 'training-selection outputs are cleared when the training trial changes' => sub {
    reset_context();
    my $f = build_cache_tree();

    ok($clear->clear_trials_cache($context, [139]), 'clear_trials_cache returns true');

    removed($f, qw(trial_139_solgs trial_139_model trial_139_anova));
    removed($f, qw(pair_dir_file pair_gebvs pair_output_files pair_legacy_name));
    removed($f, qw(pair_dir_1410 pair_1410 pair_dir_165_139));
    removed($f, qw(combo_pheno dataset_8_dir dataset_8_shared));

    kept($f, qw(trial_141_solgs trial_165_solgs combo_catalogue combo_index));
    kept($f, qw(dataset_9_dir list_10_shared list_10_dir list_99_shared));
};

subtest 'the geneticGain boxplot id is recognized as a training-selection output' => sub {
    reset_context();
    my $f = build_cache_tree();

    $clear->clear_trials_cache($context, [141]);
    like($f->{pair_boxplot}, qr{/139-141-70666-GP-1/cache/}, 'the boxplot id uses the - separator');
    removed($f, qw(pair_boxplot));
};

subtest 'clearing an unrelated trial keeps the dependent populations of others' => sub {
    reset_context();
    my $f = build_cache_tree();

    ok($clear->clear_trials_cache($context, [165]), 'clear_trials_cache returns true');

    removed($f, qw(trial_165_solgs trial_165_anova dataset_9_dir dataset_9_shared combo_pair dataset_8_pair));
    removed($f, qw(pair_dir_165_139));
    kept($f, qw(trial_139_solgs trial_141_solgs pair_dir_file pair_gebvs pair_boxplot));
    kept($f, qw(combo_pheno dataset_8_dir dataset_8_shared list_10_shared list_99_shared));
};

subtest 'invalid trial ids are ignored' => sub {
    reset_context();
    my $f = build_cache_tree();

    ok($clear->clear_trials_cache($context, []), 'empty trial ids');
    ok($clear->clear_trials_cache($context, undef), 'undefined trial ids');
    ok($clear->clear_trials_cache($context, ['../141', '141 ', 'abc', undef]), 'non-numeric trial ids');
    is_deeply(\@list_queries, [], 'nothing is looked up');
    kept($f, keys %$f);
};

subtest 'clear_trials_cache logs errors instead of dying' => sub {
    reset_context();
    my $f = build_cache_tree();
    # Test::MockModule->new returns the existing mock of the package; unmock explicitly.
    $clear_mock->mock(clear_cached_analyses_result => sub { die "disk on fire\n" });

    my $cleared;
    my $lived = eval { $cleared = $clear->clear_trials_cache($context, [141]); 1 };
    $clear_mock->unmock('clear_cached_analyses_result');

    ok($lived, 'the caller is not interrupted');
    ok(!$cleared, 'returns false');
    like($logged_errors[0] // '', qr/trials 141: disk on fire/, 'the error is logged');
};

subtest 'a failed list lookup is logged and the rest is still cleared' => sub {
    reset_context();
    my $f = build_cache_tree();
    $lists_error = "db is down\n";

    ok($clear->clear_trials_cache($context, [141]), 'clear_trials_cache returns true');
    like($logged_errors[0] // '', qr/lists with the changed trials: db is down/, 'the error is logged');
    removed($f, qw(trial_141_solgs pair_dir_file combo_pheno dataset_8_dir));
    kept($f, qw(list_10_shared list_10_dir));
};

subtest 'analysis_types limits the clearing to those analysis dirs' => sub {
    reset_context();
    my $f = build_cache_tree();

    ok($clear->clear_cached_analyses_result($context, { trials => 141, analysis_types => 'anova' }),
        'clearing anova only');
    removed($f, qw(trial_141_anova));
    kept($f, qw(trial_141_solgs trial_141_kinship pair_dir_file pair_gebvs combo_pheno));
    kept($f, qw(dataset_8_dir dataset_8_shared list_10_shared list_10_dir));

    ok($clear->clear_cached_analyses_result($context, { trials => [141], analysis_types => ['solgs', 'pca'] }),
        'clearing solgs and pca');
    removed($f, qw(trial_141_solgs pair_dir_file pair_gebvs combo_pheno dataset_8_dir dataset_8_shared));
    removed($f, qw(list_10_shared list_10_dir));
    kept($f, qw(trial_141_kinship));
};

subtest 'a dataset clear expands to its trials' => sub {
    reset_context();
    my $f = build_cache_tree();

    ok($clear->clear_cached_analyses_result($context, { dataset_id => 9 }), 'clearing dataset 9');
    removed($f, qw(dataset_9_dir dataset_9_shared trial_165_solgs trial_165_anova));
    kept($f, qw(trial_139_solgs trial_141_solgs dataset_8_dir dataset_8_shared));
};

subtest 'the manual clear action' => sub {
    reset_context();
    my $f = build_cache_tree();
    $request_args = { trials => 141, analysis_types => 'anova' };

    $user = undef;
    $clear->solgs_cache_clear($context);
    like($context->stash->{rest}{error}, qr/logged in/, 'requires login');
    kept($f, qw(trial_141_anova));

    my $role;
    $user = Test::MockObject->new;
    $user->mock(check_roles => sub { $_[1] eq $role });

    $role = 'user';
    $context->stash->{rest} = {};
    $clear->solgs_cache_clear($context);
    like($context->stash->{rest}{error}, qr/curator or submitter/, 'requires the curator or submitter role');
    kept($f, qw(trial_141_anova));

    for my $allowed (qw(submitter curator)) {
        $role = $allowed;
        $context->stash->{rest} = {};
        create_files($f->{trial_141_anova});
        $clear->solgs_cache_clear($context);
        is($context->stash->{rest}{success}, 1, "a $allowed can clear the cache");
        removed($f, qw(trial_141_anova));
    }
};

done_testing();
