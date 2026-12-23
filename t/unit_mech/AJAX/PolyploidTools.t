
# Tools for polyploids and the standard genotype loader (VCF, projects and
# protocols):
#  1. read counts of a tetraploid VCF are loaded with /ajax/genotype/upload;
#  2. bin/polyploid_genotypes.pl exports those counts back as a VCF (input of
#     updog) and reads the GT 0/0/1/1 calls as ALT dosages;
#  3. the calls of a dosage calling run are archived (/ajax/polyploid/archive_calls)
#     and loaded into a new project and protocol by the same loader, with GT
#     keeping the four alleles;
#  4. the map of a linkage run is saved as a Breedbase genetic map with its
#     MAPpoly file archived (/ajax/polyploid/save_map), listed, offered to
#     QTL runs and deleted.
# No R package is run here: the R steps are checked by R/polyploid/validate.R.

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use File::Temp qw | tempdir |;
use File::Path qw | make_path |;
use File::Slurp qw | read_file write_file |;
use JSON;
use CXGN::Polyploid;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $dbh = $schema->storage->dbh;
my $base = 'http://localhost:3010';

my $mech = Test::WWW::Mechanize->new;
$mech->post_ok("$base/ajax/user/login", [ username => 'janedoe', password => 'secretpw' ], 'login');
my $person_id = $dbh->selectrow_array("SELECT sp_person_id FROM sgn_people.sp_person WHERE username = 'janedoe'");

sub get_json { my $url = shift; $mech->get_ok("$base$url", "GET $url"); return decode_json($mech->content); }

# ------------------------------------------------------------------ options
my $opt = get_json('/ajax/polyploid/load_options');
is($opt->{can_upload}, 1, 'janedoe can load genotypes');
ok(scalar(@{ $opt->{programs} }), 'breeding programs listed');
ok(scalar(@{ $opt->{locations} }), 'locations listed');
my ($location) = grep { $_->{name} eq 'Cornell Biotech' } @{ $opt->{locations} };
my ($program) = grep { $_->{name} eq 'test' } @{ $opt->{programs} };
ok($location && $program, 'fixture location and program');

# ------------------------------------------------------------------ 1. read counts VCF
my $acc = $dbh->selectcol_arrayref("SELECT uniquename FROM stock s JOIN cvterm t ON t.cvterm_id = s.type_id
                                    WHERE t.name = 'accession' AND uniquename LIKE 'UG12%' ORDER BY uniquename LIMIT 30");
is(scalar(@$acc), 30, '30 fixture accessions');

srand(7);
my $tmp = tempdir(CLEANUP => 1);
my (%gt, %ad);
my @vcf = ('##fileformat=VCFv4.2', '##FORMAT=<ID=GT,Number=1,Type=String,Description="Genotype">',
           '##FORMAT=<ID=AD,Number=R,Type=Integer,Description="Allele depth">', '##FORMAT=<ID=DP,Number=1,Type=Integer,Description="Depth">',
           join("\t", ('#CHROM', qw(POS ID REF ALT QUAL FILTER INFO FORMAT)), @$acc));
foreach my $i (1 .. 20) {
    my $m = sprintf('pp_test_snp_%02d', $i);
    my @row = ('chr01', 10000 + 5000 * $i, $m, 'A', 'G', '.', 'PASS', '.', 'GT:AD:DP');
    foreach my $a (@$acc) {
        my $k = int(rand(5));
        my $n = 40 + int(rand(40));
        my $alt = int($n * $k / 4);
        $gt{$m}{$a} = join('/', ('0') x (4 - $k), ('1') x $k);
        $ad{$m}{$a} = ($n - $alt) . ",$alt";
        push @row, "$gt{$m}{$a}:$ad{$m}{$a}:$n";
    }
    push @vcf, join("\t", @row);
}
write_file("$tmp/reads.vcf", join("\n", @vcf) . "\n");

my %project = (
    upload_genotype_breeding_program_select => $program->{id}, upload_genotype_year_select => 2026,
    upload_genotype_location_select => $location->{id}, upload_genotype_vcf_facility_select => 'IGD',
    upload_genotypes_species_name_input => 'Manihot esculenta', upload_genotype_vcf_observation_type => 'accession',
    upload_genotype_vcf_reference_genome_name => 'Mesculenta_511_v7', upload_genotype_accept_warnings => 1,
);
$mech->post("$base/ajax/genotype/upload", Content_Type => 'form-data', Content => [
    upload_genotype_vcf_file_input => [ "$tmp/reads.vcf", 'pp_reads.vcf' ],
    %project,
    upload_genotype_vcf_project_name => 'pp_test_reads_project', upload_genotype_vcf_project_description => 'Tools for polyploids test',
    upload_genotype_vcf_protocol_name => 'pp_test_reads_protocol', upload_genotypes_protocol_description_input => 'tetraploid read counts',
]);
my $up = decode_json($mech->content);
is($up->{success}, 1, 'read counts loaded with the standard loader') or diag($mech->content);
my ($reads_protocol, $reads_project) = ($up->{nd_protocol_id}, $up->{project_id});
ok($reads_protocol, 'read counts protocol');

my ($p) = grep { $_->{protocol_id} == $reads_protocol } @{ get_json('/ajax/polyploid/protocols')->{protocols} };
is($p->{n_markers}, 20, 'protocol listed with its markers');
is($p->{reference_genome}, 'Mesculenta_511_v7', 'reference genome of the protocol');

my $poly = CXGN::Polyploid->new({ schema => $schema });
is_deeply($poly->sample_ploidy($reads_protocol, 50)->{gt}, { 4 => 100 }, 'the loader kept four alleles in GT');

# ------------------------------------------------------------------ 2. export
my $conf = $f->config;
my $ids = $dbh->selectall_arrayref("SELECT stock_id, uniquename FROM stock WHERE uniquename IN (" . join(',', map { '?' } @$acc) . ")", undef, @$acc);
write_file("$tmp/samples.txt", join('', map { "$_->[0]\t$_->[1]\n" } @$ids));
sub dbconf {
    write_file("$tmp/db.json", encode_json({ (map { $_ => $conf->{$_} } qw(dbhost dbname dbuser dbpass)), cache_root => "$tmp/cache" }));
    return "$tmp/db.json";
}
my $script = $conf->{basepath} . '/bin/polyploid_genotypes.pl';

is(system('perl', "-I$conf->{basepath}/lib", $script, '--conf=' . dbconf(), "--protocol=$reads_protocol", "--samples=$tmp/samples.txt",
          "--counts=$tmp/counts.vcf", "--report=$tmp/counts.json"), 0, 'read counts exported');
ok(!-e "$tmp/db.json", 'connection file deleted after reading');
my @lines = grep { !/^##/ } split /\n/, read_file("$tmp/counts.vcf");
my @h = split /\t/, shift @lines;
is(scalar(@lines), 20, 'one line per marker');
my %col = map { $h[$_] => $_ } 9 .. $#h;
my @r = split /\t/, $lines[0];
is($r[8], 'AD:DP', 'FORMAT AD:DP');
is((split /:/, $r[ $col{ $acc->[0] } ])[0], $ad{ $r[2] }{ $acc->[0] }, 'AD of the first sample is the one loaded');
is(decode_json(read_file("$tmp/counts.json"))->{n_genotyped}, 30, 'all samples have counts');

is(system('perl', "-I$conf->{basepath}/lib", $script, '--conf=' . dbconf(), "--protocol=$reads_protocol", "--samples=$tmp/samples.txt",
          '--ploidy=4', "--out=$tmp/dose.txt", "--report=$tmp/dose.json"), 0, 'dosages exported');
my @d = split /\n/, read_file("$tmp/dose.txt");
my @dh = split /\t/, shift @d;
my %dcol = map { $dh[$_] => $_ } 5 .. $#dh;
my $ok = 1;
foreach my $l (@d) {
    my @v = split /\t/, $l;
    foreach my $a (@$acc) {
        my $expected = () = $gt{ $v[0] }{$a} =~ /1/g;
        $ok = 0 if $v[ $dcol{$a} ] ne $expected;
    }
}
ok($ok, 'every dosage is the ALT count of its GT (0/0/1/1 -> 2)');
is(decode_json(read_file("$tmp/dose.json"))->{ploidy_in_calls}->{4}, 600, '600 calls with 4 alleles');

# ------------------------------------------------------------------ 3. calls of a run into the loader
my $work = $conf->{cluster_shared_tempdir} . '/polyploid';
make_path($work);
my $run_id = 'pp_20261223_120000_TeSt01';
my @calls = ('##fileformat=VCFv4.2', '##FORMAT=<ID=GT,Number=1,Type=String,Description="Genotype">', '##FORMAT=<ID=DS,Number=1,Type=Float,Description="ALT dosage">',
             join("\t", ('#CHROM', qw(POS ID REF ALT QUAL FILTER INFO FORMAT)), @$acc));
foreach my $l (@lines) {
    my @v = split /\t/, $l;
    push @calls, join("\t", @v[0 .. 7], 'GT:DS', map { my $g = $gt{ $v[2] }{$_}; my $k = () = $g =~ /1/g; "$g:$k" } @$acc);
}
write_file("$work/$run_id.calls.vcf", join("\n", @calls) . "\n");
write_file("$work/$run_id.meta.json", encode_json({
    run_id => $run_id, workflow => 'updog', sp_person_id => $person_id, name => 'test',
    params => { workflow => 'updog', ploidy => 4, input_name => 'test',
                inputs => { source => 'protocol', counts_protocol_id => $reads_protocol, reference_genome => 'Mesculenta_511_v7', species => 'Manihot esculenta' } },
}));

$mech->post_ok("$base/ajax/polyploid/archive_calls", [ run_id => $run_id ], 'archive the calls');
my $arch = decode_json($mech->content);
ok($arch->{file_id}, 'archived file id') or diag($mech->content);
is($arch->{defaults}->{reference_genome}, 'Mesculenta_511_v7', 'reference genome suggested from the source protocol');
is($arch->{defaults}->{has_positions}, 1, 'calls have positions');
ok(-e "$work/$run_id.calls.vcf", 'the run keeps its VCF');

$mech->post("$base/ajax/genotype/upload", [
    archived_vcf_file_id => $arch->{file_id}, %project,
    upload_genotype_vcf_project_name => 'pp_test_calls_project', upload_genotype_vcf_project_description => 'called dosages',
    upload_genotype_vcf_protocol_name => 'pp_test_calls_protocol', upload_genotypes_protocol_description_input => $arch->{defaults}->{protocol_description},
]);
my $sub = decode_json($mech->content);
ok($sub->{success} && $sub->{job_id}, 'calls sent to the genotype loader as a job') or diag($mech->content);

my $calls_protocol;
for (1 .. 60) {
    ($calls_protocol) = $dbh->selectrow_array("SELECT nd_protocol_id FROM nd_protocol WHERE name = 'pp_test_calls_protocol'");
    last if $calls_protocol && $dbh->selectrow_array("SELECT count(*) FROM nd_experiment_protocol WHERE nd_protocol_id = ?", undef, $calls_protocol) >= 30;
    sleep(3);
}
ok($calls_protocol, 'calls protocol stored');
is_deeply($poly->sample_ploidy($calls_protocol, 50)->{gt}, { 4 => 100 }, 'loaded calls keep four alleles in GT');

# ------------------------------------------------------------------ 4. a linkage map stored in Breedbase
my $map_run = 'pp_20261223_120000_TeSt02';
my @mk = map { "pp_test_map_mk$_" } 1 .. 12;
write_file("$work/$map_run.map.csv", join("\n", '"group","marker","cM","chrom","genome_pos"',
    map { my $g = $_ < 6 ? 1 : 2; qq{"$g","$mk[$_]",} . (($_ % 6) * 2.5) . qq{,"chr0$g",} . (1000 * $_) } 0 .. $#mk) . "\n");
write_file("$work/$map_run.genoprob.rds", 'not really an rds: only archived here');
my @progeny = map { sprintf('pp_test_progeny_%03d', $_) } 1 .. 40;
write_file("$work/$map_run.results.json", encode_json({ workflow => 'linkage_qtl', map => { individuals => \@progeny }, files => { genoprob => "$map_run.genoprob.rds" } }));
write_file("$work/$map_run.meta.json", encode_json({
    run_id => $map_run, workflow => 'linkage_qtl', sp_person_id => $person_id, name => 'map test', created => '2026-12-23 12:00:00',
    params => { workflow => 'linkage_qtl', ploidy => 4, parents => { p1 => 'UG120001', p2 => 'UG120002' },
                inputs => { protocol_id => 1, protocol_name => 'test protocol', reference_genome => 'Mesculenta_511_v7', species => 'Manihot esculenta', progeny_source => 'dataset' } },
}));

$mech->post_ok("$base/ajax/polyploid/save_map", [ run_id => $map_run, name => 'pp test map' ], 'save the map');
my $saved = decode_json($mech->content);
ok($saved->{map_id}, 'map stored') or diag($mech->content);
is($saved->{n_markers}, 12, '12 marker positions');
is($saved->{n_groups}, 2, '2 linkage groups');
$mech->post_ok("$base/ajax/polyploid/save_map", [ run_id => $map_run, name => 'another name' ], 'save the same run again');
is(decode_json($mech->content)->{map_id}, $saved->{map_id}, 'a run is stored once');

my ($sm) = grep { $_->{map_id} == $saved->{map_id} } @{ get_json('/ajax/polyploid/maps')->{maps} };
ok($sm, 'the map is listed');
is($sm->{parent1} . ' x ' . $sm->{parent2}, 'UG120001 x UG120002', 'parents linked as accessions');
is($sm->{n_progeny}, 40, 'progeny of the map recorded');
is($sm->{ploidy}, 4, 'ploidy recorded');
is($sm->{can_delete}, 1, 'who saved it can delete it');
my ($mv) = $dbh->selectrow_array("SELECT map_version_id FROM sgn.map_version WHERE map_id = ? AND current_version", undef, $saved->{map_id});
is($dbh->selectrow_array("SELECT count(*) FROM sgn.marker_location l JOIN sgn.marker_experiment e USING (location_id) WHERE l.map_version_id = ? AND e.protocol = 'SNP'", undef, $mv), 12, 'marker positions in the map tables');
my $brapi = get_json('/brapi/v2/maps?pageSize=100');
ok((grep { $_->{mapName} eq 'pp test map' } @{ $brapi->{result}->{data} || [] }), 'BrAPI /maps lists the map');

$mech->post_ok("$base/ajax/polyploid/check", [ params => encode_json({ workflow => 'linkage_qtl', stored_map_id => $saved->{map_id}, traits => [], qtl => { engine => 'qtlpoly' } }) ]);
my $sc = decode_json($mech->content);
ok(!$sc->{ok} && (grep { /dataset/ } @{ $sc->{errors} }), 'a QTL run on a stored map needs the phenotype dataset');

$mech->post_ok("$base/ajax/polyploid/delete_map", [ map_id => $saved->{map_id} ], 'delete the map');
is(decode_json($mech->content)->{deleted}, $saved->{map_id}, 'map deleted');
ok(!$dbh->selectrow_array("SELECT map_id FROM sgn.map WHERE map_id = ?", undef, $saved->{map_id}), 'map gone from sgn.map');
ok(!(grep { $_->{map_id} == $saved->{map_id} } @{ get_json('/ajax/polyploid/maps')->{maps} }), 'map no longer listed');

# ------------------------------------------------------------------ 5. optional population check (pedigree)
# new_test_cross: test_accession4 x test_accession5, 10 progeny. One progeny
# gets another recorded father, one is recorded as a self.
my ($cross) = $dbh->selectrow_array("SELECT stock_id FROM stock WHERE uniquename = 'new_test_cross'");
my %sid = map { $_ => scalar $dbh->selectrow_array("SELECT stock_id FROM stock WHERE uniquename = ?", undef, $_) }
    qw(new_test_crossP001 new_test_crossP002 test_accession1 test_accession4);
my %rt = map { $_ => scalar $dbh->selectrow_array("SELECT cvterm_id FROM cvterm WHERE name = ?", undef, $_) } qw(female_parent male_parent);
my @added;
foreach my $r ([ $sid{new_test_crossP001}, 'female_parent', $sid{test_accession4} ], [ $sid{new_test_crossP001}, 'male_parent', $sid{test_accession1} ],
               [ $sid{new_test_crossP002}, 'female_parent', $sid{test_accession4} ], [ $sid{new_test_crossP002}, 'male_parent', $sid{test_accession4} ]) {
    $dbh->do("DELETE FROM stock_relationship WHERE object_id = ? AND type_id = ?", undef, $r->[0], $rt{ $r->[1] });
    push @added, $dbh->selectrow_array("INSERT INTO stock_relationship (subject_id, object_id, type_id) VALUES (?, ?, ?) RETURNING stock_relationship_id",
                                       undef, $r->[2], $r->[0], $rt{ $r->[1] });
}
my $pc = sub {
    $mech->post_ok("$base/ajax/polyploid/check", [ params => encode_json({ workflow => 'linkage_qtl', protocol_id => $reads_protocol, ploidy => 4,
        family_id => $cross, traits => [], population_check => { on => shift } }) ]);
    return decode_json($mech->content);
};
my $off = $pc->(0);
is($off->{facts}->{progeny}, 10, 'population check off: every progeny of the cross is used');
ok(!$off->{facts}->{population}, 'population check off: nothing reported');
my $on = $pc->(1);
my %ex = map { $_->{name} => $_->{reason} } @{ $on->{facts}->{population}->{excluded} };
is($on->{facts}->{progeny}, 8, 'population check on: 2 progeny left out');
like($ex{new_test_crossP001} // '', qr/not P1 x P2/, 'progeny of another father left out');
like($ex{new_test_crossP002} // '', qr/self of test_accession4/, 'self left out');
ok(exists $on->{facts}->{population}->{cross_types}, 'cross type read');
ok((grep { /^Population: 2 progeny are left out/ } @{ $on->{warnings} }), 'the user is told');
$dbh->do("DELETE FROM stock_relationship WHERE stock_relationship_id = ANY(?)", undef, \@added);

# ------------------------------------------------------------------ clean up
unlink(map { "$work/$map_run.$_" } qw(map.csv genoprob.rds results.json meta.json));
unlink("$work/$run_id.calls.vcf", "$work/$run_id.meta.json");
foreach my $pr (grep { $_ } ($calls_protocol, $reads_protocol)) {
    $mech->get("$base/ajax/genotyping_protocol/delete/$pr");
}
my $calls_project = $dbh->selectrow_array("SELECT project_id FROM project WHERE name = 'pp_test_calls_project'");
foreach my $pid (grep { $_ } ($reads_project, $calls_project)) {
    my $row = $schema->resultset('Project::Project')->find({ project_id => $pid });
    $row->delete() if $row;
}
$f->clean_up_db();

done_testing();
