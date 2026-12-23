use strict;
use warnings;

use Test::More;
use File::Temp qw(tempdir);
use Storable qw(nstore);

# Count the seconds solGS::JobSubmission sleeps instead of sleeping.
my @sleeps;
BEGIN {
    *CORE::GLOBAL::sleep = sub { push @sleeps, $_[0]; return $_[0] };
}

use solGS::JobSubmission;

# A job that reports it is running for the first two looks, then ended.
package FakeJob {    ## no critic (Modules::RequireFilenameMatchesPackage)
    our @events;
    my $count = 0;

    sub new { my $class = shift; return bless { looks => 0, id => ++$count }, $class }
    sub do_not_cleanup { }
    sub is_cluster { }
    sub run_cluster { my ($self, $cmd) = @_; $self->{cmd} = $cmd; push @events, "submit $cmd" }
    sub cluster_job_id { $_[0]{id} }
    sub jobid { $_[0]{id} }
    sub wait { die "background jobs are not waited for with wait()\n" }

    sub alive {
        my $self = shift;
        return 1 if ++$self->{looks} <= 2;
        push @events, "ended $self->{cmd}";
        return;
    }
}

{
    no warnings qw(redefine once);
    *CXGN::Tools::Run::new = sub { FakeJob->new };
}

my $dir = tempdir(CLEANUP => 1);
my $job = sub { { cmd => $_[0], config => {}, background_job => 1 } };

nstore([ $job->('query') ], "$dir/pre_jobs");
nstore([ $job->('analysis') ], "$dir/dep_jobs");

my $submission = solGS::JobSubmission->new(
    prerequisite_jobs   => "$dir/pre_jobs",
    dependent_jobs      => "$dir/dep_jobs",
    analysis_report_job => 'none',
);

is($submission->run(), 0, 'run finishes');

is_deeply(
    \@FakeJob::events,
    [ 'submit (query)', 'ended (query)', 'submit (analysis)', 'ended (analysis)' ],
    'each step starts only after the jobs of the step before have ended'
);

my @long = grep { $_ > 2 } @sleeps;
is_deeply(\@long, [], 'no pause is longer than 2 seconds')
  or diag("pauses: @sleeps");

my $total = 0;
$total += $_ for @sleeps;
cmp_ok($total, '<=', 8, 'two short jobs cost at most 8 seconds of waiting');

done_testing();
