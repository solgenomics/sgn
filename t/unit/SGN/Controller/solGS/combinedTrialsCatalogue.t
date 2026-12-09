use strict;
use warnings;

# Unit tests for the combined trials catalogue in
# SGN::Controller::solGS::combinedTrials: the catalogue maps a combined
# population id to its trials and is read when the cached data of a trial is
# cleared. It is a plain file in the combined population's solgs cache dir,
# not a Cache::File entry, so it is not emptied when a cache entry expires.
#
# No database is used. Files are written to a disposable directory.

use Test::More;
use Test::MockObject;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use File::Spec::Functions qw(catdir catfile);
use File::Slurp qw(read_file write_file);
use String::CRC32;
use SGN::Controller::solGS::combinedTrials;
use SGN::Controller::solGS::Files;

my $root = tempdir('combinedTrialsXXXXXX', TMPDIR => 1, CLEANUP => 1);
my $solgs_dir = catdir($root, 'solgs', 'trials');
make_path($solgs_dir);

my $combined = SGN::Controller::solGS::combinedTrials->new;
my $files = SGN::Controller::solGS::Files->new;

my $context = Test::MockObject->new;
$context->mock(stash => sub { $context->{stash} });
$context->mock(controller => sub {
    my ($self, $name) = @_;
    return $files if $name eq 'solGS::Files';
    die "Unexpected controller: $name";
});

sub reset_stash { $context->{stash} = { solgs_dir => $solgs_dir, @_ } }

sub catalogue_path {
    my $combo_pops_id = shift;
    return catfile($solgs_dir, $combo_pops_id, 'cache', 'combined_pops_catalogue_file');
}

my $combo_pops_id = crc32(join('', 139, 141));

subtest 'combined_pops_catalogue_file' => sub {
    reset_stash();
    my $file = $combined->combined_pops_catalogue_file($context, $combo_pops_id);
    is($file, catalogue_path($combo_pops_id), 'is in the combined population cache dir');
    is($context->stash->{combined_pops_catalogue_file}, $file, 'is stashed');
    ok(!-e $file, 'is not created');

    reset_stash(combo_pops_id => 123);
    is($combined->combined_pops_catalogue_file($context), catalogue_path(123),
        'defaults to the stashed combo_pops_id');

    reset_stash(training_pop_id => 456);
    is($combined->combined_pops_catalogue_file($context), catalogue_path(456),
        'falls back to the stashed training_pop_id');

    reset_stash();
    my $old_file = catalogue_path(789) . '.txt';
    make_path(catdir($solgs_dir, 789, 'cache'));
    write_file($old_file, "combo_pops_id\ttrials_ids\n789\t1,2");
    is($combined->combined_pops_catalogue_file($context, 789), $old_file,
        'uses an existing catalogue written by Cache::File with a .txt extension');

    write_file(catalogue_path(789), "combo_pops_id\ttrials_ids\n789\t1,2");
    is($combined->combined_pops_catalogue_file($context, 789), catalogue_path(789),
        'prefers the catalogue without an extension');
};

subtest 'catalogue_combined_pops' => sub {
    reset_stash();
    $combined->catalogue_combined_pops($context, [139, 141]);
    is($context->stash->{combo_pops_id}, $combo_pops_id, 'creates the combined population id');

    my $file = catalogue_path($combo_pops_id);
    is(scalar read_file($file), "combo_pops_id\ttrials_ids\n${combo_pops_id}\t139,141",
        'writes the header and the entry');

    $combined->catalogue_combined_pops($context, [139, 141]) for 1 .. 3;
    is(scalar read_file($file), "combo_pops_id\ttrials_ids\n${combo_pops_id}\t139,141",
        'does not duplicate the entry on repeated calls');

    my @cache_index = grep { /\.db$/ } map { s{.*/}{}r } glob(catfile($solgs_dir, $combo_pops_id, 'cache', '*'));
    is_deeply(\@cache_index, [], 'does not use Cache::File');
};

subtest 'get_combined_pops_list' => sub {
    reset_stash();
    $combined->catalogue_combined_pops($context, [139, 141]);

    reset_stash();
    is_deeply($combined->get_combined_pops_list($context, $combo_pops_id), [139, 141],
        'returns the trials of the combined population');
    is_deeply($context->stash->{combined_pops_list}, [139, 141], 'stashes the trials');

    reset_stash(combo_pops_id => $combo_pops_id);
    is_deeply($combined->get_combined_pops_list($context), [139, 141],
        'defaults to the stashed combo_pops_id');

    reset_stash();
    is_deeply($combined->get_combined_pops_list($context, 999), [],
        'returns an empty list without a catalogue');

    make_path(catdir($solgs_dir, 998, 'cache'));
    write_file(catalogue_path(998), '');
    is_deeply($combined->get_combined_pops_list($context, 998), [],
        'returns an empty list for an empty catalogue');
};

done_testing();
