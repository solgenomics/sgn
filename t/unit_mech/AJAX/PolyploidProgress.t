# Tools for polyploids: progress of a run (/ajax/polyploid/status), and the
# match of the markers of a protocol with the reference maps. Works on files of
# its own in the work directory; nothing of the fixture is changed.
use strict;
use warnings;
use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use Test::WWW::Mechanize;
use File::Slurp qw | read_file write_file |;
use File::Path qw | make_path |;
use JSON;
use CXGN::Polyploid;
use CXGN::Polyploid::LinkageMap;

my $f = SGN::Test::Fixture->new();
my $mech = Test::WWW::Mechanize->new;
my $base = 'http://localhost:3010';

$mech->get("$base/ajax/polyploid/status?run_id=pp_20261230_100000_Prog01");
ok(decode_json($mech->content)->{error}, 'login needed');
$mech->get("$base/ajax/polyploid/map_match?protocol_id=1");
ok(decode_json($mech->content)->{error}, 'login needed for the map match');
$mech->post_ok("$base/ajax/user/login", [ username => 'janedoe', password => 'secretpw' ], 'login');
$mech->get_ok("$base/ajax/polyploid/map_match?protocol_id=1");
is(ref(decode_json($mech->content)->{maps}), 'ARRAY', 'match per reference map');

# the page script reaches the browser as it was built (the x of the parents was
# encoded twice)
my $built = $f->config->{basepath} . '/js/build/polyploid_tools.min.js';
SKIP: {
    skip 'the page scripts are not built', 1 if !-e $built;
    $mech->get("$base/js/build/polyploid_tools.min.js");
    ok($mech->response->content eq read_file($built, binmode => ':raw'), 'script served without changing its characters');
}

# a run in the middle of the QTL search
my $work = $f->config->{cluster_shared_tempdir} . '/polyploid';
make_path($work);
my $run = 'pp_20261230_100000_Prog01';
write_file("$work/$run.meta.json", encode_json({ run_id => $run, workflow => 'linkage_qtl', sp_person_id => 41, name => 'progress test', created => '2026-12-30 10:00:00',
    params => { qtl => { engine => 'qtlpoly' }, traits => ['t1'] } }));
write_file("$work/$run.log", join("\n", 'Smartmatch is deprecated at x.pm line 1.', 'Name "A::B" used only once: possible typo at x line 2.',
    '[polyploid] Reading the genotypes ', '[polyploid] Mapping 1 (49 markers) ', "REMIM for trait 1 't1' ", '  QTL was found on LG 1 at 12.5 cM (position number 13)', ''));
write_file("$work/$run.progress.jsonl", qq({"t":100,"event":"start","stage":"genotypes","label":"Reading the genotypes"}\n{"t":101,"event":"end","stage":"genotypes","ok":true,"seconds":1}\n{"t":102,"eve));
my $status = sub { $mech->get_ok("$base/ajax/polyploid/status?run_id=$run"); return decode_json($mech->content); };
my $s = $status->();
is($s->{state}, 'running', 'running');
is(scalar(@{ $s->{events} }), 2, 'a half-written event is skipped');
is_deeply($s->{labels}, [ 'Reading the genotypes', 'Mapping 1 (49 markers)' ], 'stages of the log');
is(scalar(@{ $s->{search} }), 2, 'what the QTL search found');
is($s->{plan}->{engine}, 'qtlpoly', 'plan of the run');
unlike($s->{log}, qr/deprecated|used only once/, 'no library messages in the log shown');
ok($s->{started} && $s->{now} && !defined $s->{ended}, 'clock of a running analysis');
write_file("$work/$run.exit", "1\n");
$s = $status->();
is($s->{state}, 'failed', 'failed');
ok($s->{ended}, 'end of the run');
unlink(glob("$work/$run.*"));

is(CXGN::Polyploid::LinkageMap::chrom_key($_->[0]), $_->[1], "chromosome key of $_->[0]")
    for ([ 'chr01', '1' ], [ 'ST4.03ch01', '1' ], [ 'LG1a', '1a' ], [ 'Fvb1-01', '1-1' ], [ 'chromosomeIV', '4' ], [ 'XII', '12' ], [ 'scaffold', 'scaffold' ]);
is_deeply(CXGN::Polyploid->new({ schema => $f->bcs_schema })->protocol_markers('x'), [], 'no protocol, no markers');

done_testing();
