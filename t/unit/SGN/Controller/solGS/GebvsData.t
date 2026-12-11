use strict;
use warnings;

use File::Slurp qw(write_file);
use File::Temp qw(tempdir);
use JSON qw(encode_json);
use Test::MockObject;
use Test::More;
use SGN::Controller::solGS::Files;
use SGN::Controller::solGS::Gebvs;
use SGN::Controller::solGS::Utils;

my $files = SGN::Controller::solGS::Files->new;
my $gebvs = SGN::Controller::solGS::Gebvs->new;
my $utils = SGN::Controller::solGS::Utils->new;
my $trait = Test::MockObject->new;
$trait->mock(get_trait_details => sub {
    my ($self, $context) = @_;
    $context->stash->{trait_abbr} = 'YLD';
});
my $protocol = Test::MockObject->new;
$protocol->mock(stash_protocol_id => sub {
    my ($self, $context, $id) = @_;
    $context->stash->{genotyping_protocol_id} = $id;
});

my %controllers = (
    'solGS::Files' => $files,
    'solGS::Trait' => $trait,
    'solGS::Utils' => $utils,
    'solGS::genotypingProtocol' => $protocol,
);
my $directory = tempdir(CLEANUP => 1);
my %model = (training_pop_id => 100, trait_id => 25, genotyping_protocol_id => 7);
my $context = Test::MockObject->new;
my $stash = { %model, solgs_dir => $directory, selection_pop_id => 200 };
$context->mock(stash => sub { return $stash });
$context->mock(controller => sub {
    my ($self, $name) = @_;
    return $controllers{$name} // die "Unexpected controller: $name";
});

write_file($files->rrblup_training_gebvs_file($context), "\tYLD\ntraining-line\t1\n");
write_file($files->rrblup_selection_gebvs_file($context), "\tYLD\nselection-line\t3\n");

my $request = Test::MockObject->new;
$context->mock(req => sub { return $request });

for my $case (
    ['combined prediction', '/solgs/combined/model/100/selection/200/trait/25/gp/7', 200, 'selection-line', '100-200-YLD-GP-7'],
    ['single-trial prediction', '/solgs/selection/200/model/100/trait/25/gp/7', 200, 'selection-line', '100-200-YLD-GP-7'],
    ['prediction without a Referer', undef, 200, 'selection-line', '100-200-YLD-GP-7'],
    ['training model', '/solgs/model/combined/trials/100/trait/25/gp/7', '', 'training-line', '100-YLD-GP-7'],
    ['target with no prediction', '/solgs/combined/model/100/selection/300/trait/25/gp/7', 300, undef, undef],
) {
    my ($label, $referer, $selection_id, $line, $file_id) = @$case;
    subtest $label => sub {
        $stash = { solgs_dir => $directory, data_set_type => 'combined_populations' };
        my $arguments = encode_json({ %model, selection_pop_id => $selection_id });
        $request->mock(param => sub {
            my ($self, $name) = @_;
            die "Unexpected parameter: $name" unless $name eq 'arguments';
            return $arguments;
        });
        $request->mock(referer => sub { return $referer });

        $gebvs->gebvs_data($context);

        if (defined $file_id) {
            my $value = $line eq 'selection-line' ? '3' : '1';
            is_deeply(
                $stash->{rest},
                { status => 'success', gebvs_file_id => $file_id, gebvs_data => [[$line, $value]] },
                'histogram reads the selected population and reports the matching file'
            );
        } else {
            is_deeply($stash->{rest}, { status => 'failed' }, 'missing prediction does not show training values');
        }
    };
}

done_testing();
