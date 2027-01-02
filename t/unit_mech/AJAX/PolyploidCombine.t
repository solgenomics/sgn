# Tools for polyploids: combining stored maps and the markers of a protocol by
# chromosome position (/ajax/polyploid/combine_run), from the request to the stored map.
use strict;
use warnings;
use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use Test::WWW::Mechanize;
use File::Slurp qw | read_file write_file |;
use File::Path qw | make_path |;
use JSON;
use CXGN::Polyploid::LinkageMap;

my $f = SGN::Test::Fixture->new();
my $dbh = $f->bcs_schema->storage->dbh;
my $mech = Test::WWW::Mechanize->new(autocheck => 0, timeout => 120);
my $base = 'http://localhost:3010';
my $conf = $f->config;
my $work = "$conf->{cluster_shared_tempdir}/polyploid";
make_path($work);
my $post = sub { my ($u, %p) = @_; $mech->post("$base/ajax/polyploid/$u", [ %p ]); return decode_json($mech->content); };
my (@runs, @maps, $protocol_id);

ok($post->('combine_run', map_ids => 1)->{error}, 'login needed');
$mech->post_ok("$base/ajax/user/login", [ username => 'janedoe', password => 'secretpw' ], 'login');

# a genotyping protocol: 40 markers on two chromosomes, one on a scaffold
my %markers = map { my $ch = $_ <= 20 ? 1 : 2; my $k = ($_ - 1) % 20; ("pp_cmb_v$_" => { chrom => "chr0$ch", pos => '' . (1_000_000 + $k * 500_000), name => "pp_cmb_v$_" }) } 1 .. 40;
$markers{pp_cmb_far} = { chrom => 'chr09', pos => '5000', name => 'pp_cmb_far' };
($protocol_id) = $dbh->selectrow_array("INSERT INTO nd_protocol (name, type_id) SELECT 'pp combine test', cvterm_id FROM cvterm WHERE name = 'genotyping_experiment' LIMIT 1 RETURNING nd_protocol_id");
my $prop = sub { $dbh->do("INSERT INTO nd_protocolprop (nd_protocol_id, type_id, value) SELECT ?, cvterm_id, ? FROM cvterm WHERE name = ? LIMIT 1", undef, $protocol_id, encode_json($_[1]), $_[0]) };
$prop->('vcf_map_details', { marker_names => [ sort keys %markers ], species_name => 'Solanum tuberosum', reference_genome_name => 'pp_test_v1' });
$prop->('vcf_map_details_markers', \%markers);

# two stored maps on the same assembly: 2 and 4 cM per Mb
foreach my $m ([ 'pp combine A', 2 ], [ 'pp combine B', 4 ]) {
    my $id = sprintf('pp_20261231_120000_CmbT%02d', scalar(@runs) + 1);
    push @runs, $id;
    my @rows = map { my $ch = $_; map { join(',', "pp_cmb_$m->[1]_${ch}_$_", $ch, $_ * $m->[1], "chr0$ch", 1_000_000 + $_ * 1_000_000) } 0 .. 9 } 1, 2;
    write_file("$work/$id.input.csv", join("\n", 'marker,linkage_group,position_cM,chromosome,position_bp', @rows) . "\n");
    my $params = { workflow => 'refmap', reference => { source => 'file', name => $m->[0], species => 'Solanum tuberosum', ploidy => 4, file_name => 'a.csv' } };
    write_file("$work/$id.params.json", encode_json($params));
    system("Rscript $conf->{basepath}/R/polyploid/reference_map.R --params=$work/$id.params.json --input=$work/$id.input.csv --out=$work/$id > $work/$id.log 2>&1");
    write_file("$work/$id.meta.json", encode_json({ run_id => $id, workflow => 'refmap', sp_person_id => 41, name => $m->[0], created => '2026-12-31 12:00:00', params => $params }));
    push @maps, $post->('save_reference_map', run_id => $id, name => $m->[0])->{map_id};
}
ok($maps[0] && $maps[1], 'two maps stored');

like($post->('combine_run', map_ids => $maps[0], protocol_id => $protocol_id)->{error} // '', qr/name/, 'needs a name');
like($post->('combine_run', map_ids => $maps[0], name => 'x')->{error} // '', qr/second map/, 'one map alone is not combined');
like($post->('combine_run', map_ids => '999999999', protocol_id => $protocol_id, name => 'x')->{error} // '', qr/not found/, 'unknown map');

my $r = $post->('combine_run', map_ids => join(',', @maps), protocol_id => $protocol_id, name => 'pp combined', notify => 0);
ok($r->{run_id}, 'run started') or diag(explain($r));
my $id = $r->{run_id} // 'pp_not_started';
push @runs, $id;
for (1 .. ($r->{run_id} ? 60 : 0)) { last if -e "$work/$id.exit"; sleep 1; }
my $res = eval { decode_json(scalar read_file("$work/$id.results.json")) } || {};
is($res->{status}, 'ok', 'combined') or diag(-e "$work/$id.log" ? scalar read_file("$work/$id.log") : 'no log');
is($res->{combine}->{not_placed}, 1, 'the marker on a chromosome without a map is left out');

$r = $post->('save_reference_map', run_id => $id, name => 'pp combined');
ok($r->{map_id}, 'stored') or diag(explain($r));
push @maps, $r->{map_id};
my $lm = CXGN::Polyploid::LinkageMap->new({ schema => $f->bcs_schema, archive_path => $conf->{archive_path} });
my %cM = map { $_->{marker} => $_->{cM} } @{ $lm->rows($r->{map_id}) };
cmp_ok(abs($cM{pp_cmb_v2} - 1.5), '<', 0.001, 'cM of a new marker: 0.5 Mb at the mean of 2 and 4 cM per Mb');
is($lm->get($r->{map_id})->{info}->{source_label}, 'combined from: pp combine A; pp combine B; markers of pp combine test', 'where it comes from');
my $hit = $lm->match_markers($r->{map_id}, [ map { { name => $_, chrom => $markers{$_}{chrom}, pos => $markers{$_}{pos} } } keys %markers ]);
is($hit->{placed}, 40, 'every marker of the protocol is on the combined map');

# clean up
$lm->delete($_) for grep { $_ } @maps;
$dbh->do('DELETE FROM nd_protocol WHERE nd_protocol_id = ?', undef, $protocol_id);
unlink(glob("$work/$_.*")) for @runs;

done_testing();
