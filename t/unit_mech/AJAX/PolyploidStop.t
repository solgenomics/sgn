# Tools for polyploids: stopping a run (/ajax/polyploid/stop). The run is a
# harmless process of this test, with files of its own in the work directory.
use strict;
use warnings;
use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use Test::WWW::Mechanize;
use File::Slurp qw | read_file write_file |;
use File::Path qw | make_path |;
use JSON;

my $f = SGN::Test::Fixture->new();
my $mech = Test::WWW::Mechanize->new(autocheck => 0);
my $base = 'http://localhost:3010';
my $work = $f->config->{cluster_shared_tempdir} . '/polyploid';
make_path($work);
my ($run, $other, $foreign) = map { "pp_20261230_110000_Stop0$_" } 1 .. 3;
my $stop = sub { $mech->post("$base/ajax/polyploid/stop", [ run_id => $_[0] ]); return decode_json($mech->content); };
my $alive = sub { return scalar(grep { chomp; $_ ne '' } `pgrep -f '$_[0]\[.]'`); };

ok($stop->($run)->{error}, 'login needed');
$mech->post_ok("$base/ajax/user/login", [ username => 'janedoe', password => 'secretpw' ], 'login');

# like _submit() without Slurm: a session, a main process, a worker that left
# the tree of the main process, and a next step (exit code, email)
sub start {
    my ($id, $person) = @_;
    write_file("$work/$id.meta.json", encode_json({ run_id => $id, workflow => 'linkage_qtl', sp_person_id => $person, name => 'stop test', created => '2026-12-30 11:00:00', params => {} }));
    write_file("$work/$id.log", "[polyploid] Reading the genotypes \n");
    write_file("$work/$id.dbconf.json", '{}');
    system("setsid nohup bash -c '((sleep 300; true) & sleep 300; echo 0 > $work/$id.exit; echo went on > $work/$id.next)' > /dev/null 2>&1 < /dev/null &");
}
start($run, 41); start($other, 41); start($foreign, 40);
sleep 1;
my ($sid) = `pgrep -o -f '$work/$run\[.]'` =~ /(\d+)/;
ok($sid && `pgrep -s $sid | wc -l` >= 3, 'the run has several processes');

$mech->get("$base/ajax/polyploid/stop?run_id=$run");
ok(decode_json($mech->content)->{error}, 'not with GET');
ok($stop->($foreign)->{error}, 'not the run of someone else');
ok($alive->($foreign), 'which goes on');
my $r = $stop->($run);
is($r->{state}, 'stopped', 'stopped') or diag(explain($r));
is(`pgrep -s $sid | wc -l` + 0, 0, 'no process of the run is left');
ok($alive->($other), 'another run of the same user goes on');
ok(!-e "$work/$run.next", 'the next step did not start');
ok(!-e "$work/$run.dbconf.json", 'the connection file is removed');
$mech->get("$base/ajax/polyploid/status?run_id=$run");
is(decode_json($mech->content)->{state}, 'stopped', 'state of the run');
$mech->get("$base/ajax/polyploid/runs");
my %st = map { $_->{run_id} => $_->{state} } @{ decode_json($mech->content)->{runs} };
is($st{$run}, 'stopped', 'in My runs');
is($st{$other}, 'running', 'the other one is running');
is($stop->($run)->{state}, 'stopped', 'stopping twice is fine');
$stop->($other);
write_file("$work/$foreign.meta.json", encode_json({ %{ decode_json(scalar read_file("$work/$foreign.meta.json")) }, sp_person_id => 41 }));
$stop->($foreign);
ok(!$alive->($foreign), 'cleaned up');
unlink("$work/$other.stopped"); write_file("$work/$other.exit", "0\n");
ok($stop->($other)->{error}, 'a run that ended cannot be stopped');
unlink(glob("$work/$_.*")) for ($run, $other, $foreign);

done_testing();
