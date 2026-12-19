use strict;
use warnings;

use File::Slurp qw(write_file);
use File::Temp qw(tempdir);
use Test::MockObject;
use Test::More;
use SGN::Controller::solGS::Files;
use SGN::Controller::solGS::Utils;

my $files = SGN::Controller::solGS::Files->new;
my $utils = SGN::Controller::solGS::Utils->new;
my $context = Test::MockObject->new;
my $stash = {
    solgs_dir => tempdir(CLEANUP => 1),
    trait_abbr => 'YLD',
    genotyping_protocol_id => 7,
};
$context->mock(stash => sub { return $stash });

my $combined_model_id = 100;
my $component_trial_id = 200;
$stash->{pop_id} = $combined_model_id;
my $combined_file = $files->marker_effects_file($context);
write_file($combined_file, "\tMarker.Effects\ncombined-marker\t0.8\n");
$stash->{pop_id} = $component_trial_id;
my $trial_file = $files->marker_effects_file($context);
write_file($trial_file, "\tMarker.Effects\ntrial-marker\t-0.3\n");

# Rendering a combined model leaves the last component trial in pop_id.
$stash->{training_pop_id} = $combined_model_id;
is_deeply(
    $utils->top_10($files->marker_effects_file($context)),
    [['combined-marker', '0.8']],
    'marker effects are read from the combined training model'
);

delete $stash->{pop_id};
is($files->marker_effects_file($context), $combined_file, 'downloads can identify the model by training_pop_id alone');

$stash->{pop_id} = $component_trial_id;
$stash->{training_pop_id} = $component_trial_id;
is($files->marker_effects_file($context), $trial_file, 'a single-trial model keeps its marker effects');

delete $stash->{training_pop_id};
is($files->marker_effects_file($context), $trial_file, 'a caller with only pop_id still finds its marker effects');

done_testing();
