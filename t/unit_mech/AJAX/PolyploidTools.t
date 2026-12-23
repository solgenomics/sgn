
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
#     QTL runs and deleted;
#  5. the optional population check (pedigree);
#  6. TubAR takes the photos stored for the plots of a list (no upload);
#  7. the TubAR measurements are saved to the plots in the traits the user
#     chooses (standard phenotype storage); values already stored are kept,
#     only a curator replaces them; the automatic save at the end of the job.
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
use CXGN::Polyploid::LinkageMap;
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

# ------------------------------------------------------------------ dosage calling: the whole protocol, a new VCF loaded first
is_deeply([ map { $_->[1] } @{ $poly->protocol_samples($reads_protocol) } ], [ sort @$acc ], 'without a dataset every sample of the protocol is called');
$mech->post("$base/ajax/polyploid/archive_vcf", Content_Type => 'form-data', Content => [ file => [ "$tmp/reads.vcf", 'new_reads.vcf' ] ]);
my $av = decode_json($mech->content);
ok($av->{file_id}, 'a new VCF is archived for the genotype loader') or diag($mech->content);
is($av->{n_samples}, 30, 'its samples are read');
is($av->{has_counts}, 1, 'its read counts (AD) are seen');
is($av->{defaults}->{protocol_name}, 'new_reads read counts', 'protocol name suggested from the file');
$mech->post("$base/ajax/polyploid/archive_vcf", Content_Type => 'form-data', Content => [ file => [ "$tmp/reads.vcf", 'reads.txt' ] ]);
like(decode_json($mech->content)->{error} // '', qr/\.vcf/, 'only a VCF is accepted');
$mech->post("$base/ajax/polyploid/upload_run", Content_Type => 'form-data', Content => [ tool => 'updog', ploidy => 4, file => [ "$tmp/reads.vcf", 'reads.vcf' ] ]);
like(decode_json($mech->content)->{error} // '', qr/(Load the VCF into Breedbase first|not installed)/, 'updog does not take a VCF that is not stored in a protocol');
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
# A temporary cross test_accession4 x test_accession5 with 10 progeny, made and
# removed here: the fixture crosses stay untouched (later tests count them and
# list their progeny in storage order). One progeny has another recorded
# father, one is recorded as a self.
my %sid = map { $_ => scalar $dbh->selectrow_array("SELECT stock_id FROM stock WHERE uniquename = ?", undef, $_) } qw(test_accession1 test_accession4 test_accession5);
my %ct = map { $_->[0] => scalar $dbh->selectrow_array("SELECT cvterm_id FROM cvterm c JOIN cv USING (cv_id) WHERE c.name = ? AND cv.name = ?", undef, @$_) }
    ([ 'cross', 'stock_type' ], [ 'accession', 'stock_type' ]);
my %rt = map { $_ => scalar $dbh->selectrow_array("SELECT cvterm_id FROM cvterm c JOIN cv USING (cv_id) WHERE c.name = ? AND cv.name = 'stock_relationship'", undef, $_) }
    qw(female_parent male_parent offspring_of);
my ($org) = $dbh->selectrow_array("SELECT organism_id FROM stock WHERE stock_id = ?", undef, $sid{test_accession4});
my %seq = map { $_ => scalar $dbh->selectrow_array("SELECT last_value FROM ${_}") } qw(stock_stock_id_seq stock_relationship_stock_relationship_id_seq);
my $new_stock = sub { $dbh->selectrow_array("INSERT INTO stock (organism_id, name, uniquename, type_id) VALUES (?, ?, ?, ?) RETURNING stock_id", undef, $org, $_[0], $_[0], $_[1]) };
my $rel = sub { $dbh->do("INSERT INTO stock_relationship (subject_id, object_id, type_id, value) VALUES (?, ?, ?, ?)", undef, @_) };
my $cross = $new_stock->('pp_test_cross', $ct{cross});
$rel->($sid{test_accession4}, $cross, $rt{female_parent}, 'biparental');
$rel->($sid{test_accession5}, $cross, $rt{male_parent}, undef);
my @kids;
foreach my $k (1 .. 10) {
    my $id = $new_stock->(sprintf('pp_test_cross_%03d', $k), $ct{accession});
    push @kids, $id;
    $rel->($id, $cross, $rt{offspring_of}, undef);
    my $father = $k == 1 ? $sid{test_accession1} : $k == 2 ? $sid{test_accession4} : $sid{test_accession5};
    $rel->($sid{test_accession4}, $id, $rt{female_parent}, $k == 2 ? 'self' : 'biparental');
    $rel->($father, $id, $rt{male_parent}, undef);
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
like($ex{pp_test_cross_001} // '', qr/not P1 x P2/, 'progeny of another father left out');
like($ex{pp_test_cross_002} // '', qr/self of test_accession4/, 'self left out');
ok(exists $on->{facts}->{population}->{cross_types}, 'cross type read');
ok((grep { /^Population: 2 progeny are left out/ } @{ $on->{warnings} }), 'the user is told');
$dbh->do("DELETE FROM stock WHERE stock_id = ANY(?)", undef, [ $cross, @kids ]);    # relationships follow
$dbh->do("SELECT setval(?, ?)", undef, $_, $seq{$_}) for keys %seq;
ok(!$dbh->selectrow_array("SELECT count(*) FROM stock WHERE uniquename LIKE 'pp_test_cross%'"), 'the temporary cross is removed');

# ------------------------------------------------------------------ 6. TubAR: photos of the plots of a list
use CXGN::Image;
my $plots = $dbh->selectall_arrayref("SELECT s.stock_id, s.uniquename FROM stock s JOIN cvterm t ON t.cvterm_id = s.type_id AND t.name = 'plot'
                                       ORDER BY s.stock_id LIMIT 3");
my ($plots_type) = $dbh->selectrow_array("SELECT c.cvterm_id FROM cvterm c JOIN cv USING (cv_id) WHERE c.name = 'plots' AND cv.name = 'list_types'");
my ($list_id) = $dbh->selectrow_array("INSERT INTO sgn_people.list (name, owner, type_id) VALUES ('pp_test_plots', ?, ?) RETURNING list_id", undef, $person_id, $plots_type);
$dbh->do("INSERT INTO sgn_people.list_item (list_id, content) VALUES (?, ?)", undef, $list_id, $_->[1]) for @$plots;
my ($tag_id) = $dbh->selectrow_array("INSERT INTO metadata.md_tag (name) VALUES ('pp_test_tuber') RETURNING tag_id");
my $image_dir = $conf->{static_datasets_path} . '/' . $conf->{image_dir};
my (@img, @files);
# plot 1: a JPEG with its file and the tag, and a PNG; plot 2: a JPEG whose file is missing
foreach my $i ([ $plots->[0], '.jpg', 1, 1 ], [ $plots->[0], '.png', 0, 0 ], [ $plots->[1], '.jpg', 0, 0 ]) {
    my $md5 = join('', map { sprintf('%x', int(rand(16))) } 1 .. 32);
    my ($iid) = $dbh->selectrow_array("INSERT INTO metadata.md_image (original_filename, file_ext, md5sum, sp_person_id) VALUES (?, ?, ?, ?) RETURNING image_id",
                                      undef, "pp_test_tuber_" . scalar(@img), $i->[1], $md5, $person_id);
    $dbh->do("INSERT INTO phenome.stock_image (stock_id, image_id) VALUES (?, ?)", undef, $i->[0]->[0], $iid);
    $dbh->do("INSERT INTO metadata.md_tag_image (image_id, tag_id) VALUES (?, ?)", undef, $iid, $tag_id) if $i->[3];
    if ($i->[2]) {
        my $path = CXGN::Image->new(dbh => $dbh, image_id => $iid, image_dir => $image_dir)->get_filename('original');
        make_path($path =~ s{/[^/]+$}{}r);
        write_file($path, 'jpeg bytes');
        push @files, $path;
    }
    push @img, $iid;
}
my $ti = get_json("/ajax/polyploid/tubar_images?list_id=$list_id");
ok(!$ti->{error}, 'photos of a plot list') or diag(explain($ti));
is($ti->{n_units}, 3, '3 plots in the list');
is($ti->{n_units_with_images}, 2, '2 plots with photos');
is($ti->{n_images}, 3, '3 photos');
is($ti->{n_used}, 1, 'one JPEG with its file is measured');
is($ti->{n_skipped}, 2, 'the PNG and the missing file are skipped');
my %st = map { $_->{image_id} => $_ } @{ $ti->{photos} };
is(scalar(keys %st), 3, 'every photo listed for the selection');
is($st{ $img[0] }->{state}, 'used', 'the JPEG is chosen');
is($st{ $img[0] }->{unit}, $plots->[0]->[1], 'photo named by its plot');
like($st{ $img[1] }->{reason} // '', qr/not JPEG/, 'the PNG is shown as not usable');
like($st{ $img[2] }->{reason} // '', qr/missing/, 'the missing file is shown as not usable');
my $tx = get_json("/ajax/polyploid/tubar_images?list_id=$list_id&exclude=$img[0]");
is($tx->{n_used} . '/' . $tx->{n_excluded}, '0/1', 'an unticked photo is not measured');
$mech->post("$base/ajax/polyploid/upload_run", [ tool => 'tubar', list_id => $list_id, exclude => $img[0] ]);
like(decode_json($mech->content)->{error} // '', qr/(unticked|not installed)/, 'no run with every photo unticked');
is($ti->{tags}->{pp_test_tuber}, 1, 'tags of the photos listed');
is(get_json("/ajax/polyploid/tubar_images?list_id=$list_id&tag=pp_test_tuber")->{n_images}, 1, 'photos filtered by tag');
is(get_json("/ajax/polyploid/tubar_images?list_id=$list_id&tag=pp_test_none")->{n_used}, 0, 'no photo with an unknown tag');
$mech->post("$base/ajax/polyploid/upload_run", [ tool => 'tubar', list_id => $list_id, tag => 'pp_test_none' ]);
my $tr = decode_json($mech->content);
like($tr->{error} // '', qr/(has a JPEG photo|not installed)/, 'TubAR is not started without photos') or diag($mech->content);
is(get_json('/ajax/polyploid/tubar_images')->{error}, 'Choose a plot list or a dataset.', 'a source is needed');

$dbh->do("DELETE FROM metadata.md_tag_image WHERE tag_id = ?", undef, $tag_id);
$dbh->do("DELETE FROM metadata.md_tag WHERE tag_id = ?", undef, $tag_id);
$dbh->do("DELETE FROM phenome.stock_image WHERE image_id = ANY(?)", undef, \@img);
$dbh->do("DELETE FROM metadata.md_image WHERE image_id = ANY(?)", undef, \@img);
$dbh->do("DELETE FROM sgn_people.list_item WHERE list_id = ?", undef, $list_id);
$dbh->do("DELETE FROM sgn_people.list WHERE list_id = ?", undef, $list_id);
unlink(@files);

# ------------------------------------------------------------------ 7. TubAR traits saved in Breedbase
my $tub_run = 'pp_20261223_120000_TeSt03';
my $tplots = $dbh->selectcol_arrayref("SELECT s.uniquename FROM stock s JOIN cvterm t ON t.cvterm_id = s.type_id AND t.name = 'plot'
                                        JOIN nd_experiment_stock es ON es.stock_id = s.stock_id ORDER BY s.stock_id LIMIT 3");
write_file("$work/$tub_run.phenotypes.csv", join("\n", '"observationunit_name","area","roundness","lw_ratio"',
    map { qq{"$tplots->[$_]",} . (1000 + $_) . ',0.8' . $_ . ',' . ($_ == 2 ? 'NA' : '1.5') } 0 .. 2) . "\n");
write_file("$work/$tub_run.meta.json", encode_json({ run_id => $tub_run, workflow => 'tubar', sp_person_id => $person_id, name => 'tubar test', params => { workflow => 'tubar' } }));
my $max_ph = $dbh->selectrow_array("SELECT coalesce(max(phenotype_id), 0) FROM phenotype");

my $tt = get_json("/ajax/polyploid/tubar_traits?run_id=$tub_run");
is($tt->{n_plots}, 3, 'TubAR run: 3 plots');
my %tc = map { $_->{column} => $_ } @{ $tt->{columns} };
is($tc{area}->{unit}, 'pixels²', 'area is in pixels');
is($tc{lw_ratio}->{n_values}, 2, 'NA values are not counted');
is($tt->{can_store}, 1, 'janedoe can save phenotypes');
my $ts = get_json('/ajax/polyploid/trait_search?term=fresh%20root%20weight');
ok((grep { $_->{trait} eq 'fresh root weight|CO_334:0000012' } @{ $ts->{traits} }), 'trait search finds the ontology variable');

$mech->post("$base/ajax/polyploid/tubar_store", [ run_id => $tub_run, mapping => encode_json({ area => 'fresh root weight|CO_334:0000012', roundness => 'fresh root weight|CO_334:0000012' }) ]);
like(decode_json($mech->content)->{error} // '', qr/One trait per measurement/, 'one trait cannot take two measurements');
$mech->post("$base/ajax/polyploid/tubar_store", [ run_id => $tub_run, mapping => encode_json({ area => 'no such trait|CO_334:9999999' }) ]);
ok(decode_json($mech->content)->{error}, 'an unknown trait is refused by the phenotype checks');
$mech->post_ok("$base/ajax/polyploid/tubar_store", [ run_id => $tub_run, mapping => encode_json({ area => 'fresh root weight|CO_334:0000012', compactness => '' }) ], 'save the area');
my $st = decode_json($mech->content);
is($st->{n_values} . '/' . $st->{n_plots}, '3/3', '3 values saved') or diag($mech->content);
my $saved = $dbh->selectcol_arrayref("SELECT p.value FROM phenotype p JOIN cvterm t ON t.cvterm_id = p.cvalue_id
                                       WHERE p.phenotype_id > ? AND t.name = 'fresh root weight' ORDER BY p.value", undef, $max_ph);
is_deeply($saved, [ 1000, 1001, 1002 ], 'values stored as phenotypes of the plots');
is(get_json("/ajax/polyploid/tubar_traits?run_id=$tub_run")->{stored}->{mapping}->{area}, 'fresh root weight|CO_334:0000012', 'the run records what was saved');

# values already stored: kept, unless a curator replaces them
write_file("$work/$tub_run.phenotypes.csv", join("\n", '"observationunit_name","area"', map { qq{"$tplots->[$_]",} . (2000 + $_) } 0 .. 2) . "\n");
my $mech2 = Test::WWW::Mechanize->new;
$mech2->post_ok("$base/ajax/user/login", [ username => 'johndoe', password => 'secretpw' ], 'login as a submitter');
my $jd = $dbh->selectrow_array("SELECT sp_person_id FROM sgn_people.sp_person WHERE username = 'johndoe'");
my $tub_run2 = 'pp_20261223_120000_TeSt04';
write_file("$work/$tub_run2.phenotypes.csv", read_file("$work/$tub_run.phenotypes.csv"));
write_file("$work/$tub_run2.meta.json", encode_json({ run_id => $tub_run2, workflow => 'tubar', sp_person_id => $jd, name => 'tubar test', params => { workflow => 'tubar' } }));
is(decode_json(do { $mech2->get("$base/ajax/polyploid/tubar_traits?run_id=$tub_run2"); $mech2->content })->{can_overwrite}, 0, 'a submitter cannot replace stored values');
$mech2->post("$base/ajax/polyploid/tubar_store", [ run_id => $tub_run2, overwrite => 1, mapping => encode_json({ area => 'fresh root weight|CO_334:0000012' }) ]);
like(decode_json($mech2->content)->{error} // '', qr/Only a curator/, 'replacing is refused to a submitter');
$mech2->post("$base/ajax/polyploid/tubar_store", [ run_id => $tub_run2, mapping => encode_json({ area => 'fresh root weight|CO_334:0000012' }) ]);
my $kept = decode_json($mech2->content);
is($kept->{n_existing} . ' ' . ($kept->{existing} // ''), '3 kept', 'the 3 stored values are reported as kept') or diag($mech2->content);
my $now = sub { $dbh->selectcol_arrayref("SELECT p.value FROM phenotype p JOIN cvterm t ON t.cvterm_id = p.cvalue_id
                                           WHERE p.phenotype_id > ? AND t.name = 'fresh root weight' ORDER BY p.value", undef, $max_ph) };
is_deeply($now->(), [ 1000, 1001, 1002 ], 'stored values unchanged without overwrite');
is(get_json("/ajax/polyploid/tubar_traits?run_id=$tub_run")->{can_overwrite}, 1, 'a curator can replace');
$mech->post_ok("$base/ajax/polyploid/tubar_store", [ run_id => $tub_run, overwrite => 1, mapping => encode_json({ area => 'fresh root weight|CO_334:0000012' }) ], 'curator replaces');
is(decode_json($mech->content)->{existing}, 'replaced', 'reported as replaced');
is_deeply($now->(), [ 2000, 2001, 2002 ], 'values replaced by the curator');
unlink(map { "$work/$tub_run2.$_" } qw(phenotypes.csv meta.json));

# automatic save at the end of the job (bin/polyploid_store_traits.pl)
$mech2->post("$base/ajax/polyploid/upload_run", [ tool => 'tubar', list_id => 0, auto_save => 1, overwrite => 1, mapping => '{}' ]);
ok(decode_json($mech2->content)->{error}, 'automatic save checked before the run');
my $tub_run3 = 'pp_20261223_120000_TeSt05';
write_file("$work/$tub_run3.phenotypes.csv", join("\n", '"observationunit_name","roundness"', map { qq{"$tplots->[$_]",0.} . (70 + $_) } 0 .. 2) . "\n");
write_file("$work/$tub_run3.meta.json", encode_json({ run_id => $tub_run3, workflow => 'tubar', sp_person_id => $person_id, name => 'tubar auto', params => { workflow => 'tubar' },
                                                      auto_save => { mapping => { roundness => 'dry matter content percentage|CO_334:0000092' }, overwrite => 0 } }));
write_file("$work/$tub_run3.store.dbconf.json", encode_json({ map { $_ => $conf->{$_} } qw(dbhost dbname dbuser dbpass) }));
is(system('perl', "-I$conf->{basepath}/lib", "$conf->{basepath}/bin/polyploid_store_traits.pl", "--conf=$work/$tub_run3.store.dbconf.json",
          "--run=$tub_run3", "--dir=$work", "--basepath=$conf->{basepath}"), 0, 'end-of-job save script');
ok(!-e "$work/$tub_run3.store.dbconf.json", 'its connection file is deleted');
my $auto = decode_json(read_file("$work/$tub_run3.autosave.json"));
is($auto->{n_values}, 3, 'automatic save: 3 values') or diag(explain($auto));
my $at = get_json("/ajax/polyploid/tubar_traits?run_id=$tub_run3");
ok($at->{stored}->{automatic} && $at->{auto_result}->{success}, 'the results page shows the automatic save');
unlink(map { "$work/$tub_run3.$_" } qw(phenotypes.csv meta.json autosave.json nd_experiment_ids));

my $nde = $dbh->selectcol_arrayref("SELECT nd_experiment_id FROM nd_experiment_phenotype WHERE phenotype_id > ?", undef, $max_ph);
$dbh->do("DELETE FROM nd_experiment_phenotype WHERE phenotype_id > ?", undef, $max_ph);
$dbh->do("DELETE FROM phenotype WHERE phenotype_id > ?", undef, $max_ph);
$dbh->do("DELETE FROM nd_experiment WHERE nd_experiment_id = ANY(?)", undef, $nde) if @$nde;
unlink(map { "$work/$tub_run.$_" } qw(phenotypes.csv meta.json));

# ------------------------------------------------------------------ 8. reference linkage maps
# species of the database (preferred_species: Manihot esculenta), the catalogue,
# the upload template, a map read and normalised by reference_map.R, stored,
# then offered to order a new map (not to start a QTL run)
my $cat = get_json('/ajax/polyploid/reference_catalogue');
is($cat->{species}->[0]->{species}, 'Manihot esculenta', 'database species: the preferred species first');
ok($cat->{species}->[0]->{preferred}, 'marked as preferred');
my ($cassava) = grep { $_->{id} eq 'cassava_icgmc_2015' } @{ $cat->{entries} };
ok($cassava && $cassava->{match} eq 'species' && !exists $cassava->{source}, 'the cassava map is offered, without the download details');
ok(!(grep { $_->{id} eq 'potato_solcap_b2721' } @{ $cat->{entries} }), 'maps of species not in the database are not offered');
$mech->post("$base/ajax/polyploid/reference_run", [ catalogue_id => 'potato_solcap_b2721' ]);
like(decode_json($mech->content)->{error} // '', qr/not for a species of this database/, 'and cannot be downloaded');
$mech->get_ok("$base/ajax/polyploid/map_template", 'template');
like($mech->content, qr/^marker,linkage_group,position_cM,chromosome,position_bp\n/, 'template header');

my $ref_run = 'pp_20261223_120000_TeSt06';
write_file("$work/$ref_run.input.csv", join("\n", 'SNP;LG;Position (cM)',
    (map { "pp_ref_mk$_;LG0" . ($_ <= 8 ? 1 : 2) . ';' . (($_ - 1) % 8) * 3 } 1 .. 16), 'pp_ref_mk3;LG02;9', 'chr01_5000;LG01;30') . "\n");
write_file("$work/$ref_run.params.json", encode_json({ workflow => 'refmap', reference => { source => 'file', name => 'pp test reference', species => 'Solanum tuberosum', ploidy => 4,
                                                                                        file_name => 'ref.csv', citation => 'Test (2026)' } }));
is(system("Rscript $conf->{basepath}/R/polyploid/reference_map.R --params=$work/$ref_run.params.json --input=$work/$ref_run.input.csv --out=$work/$ref_run > $work/$ref_run.log 2>&1"),
   0, 'reference map read and normalised') or diag(read_file("$work/$ref_run.log"));
my $rres = decode_json(read_file("$work/$ref_run.results.json"));
is($rres->{map}->{n_markers}, 17, '17 markers (a duplicated one kept once)');
is($rres->{map}->{columns}->{group}, 'LG', 'linkage group column recognised');
is_deeply([ map { $_->{group} } @{ $rres->{map}->{groups} } ], [ 1, 2 ], 'group names normalised (LG01 -> 1)');
is($rres->{map}->{with_physical}, 1, 'chromosome and position read from a marker name');
write_file("$work/$ref_run.meta.json", encode_json({ run_id => $ref_run, workflow => 'refmap', sp_person_id => $person_id, name => 'reference test',
                                                     created => '2026-12-23 12:00:00', params => decode_json(read_file("$work/$ref_run.params.json")) }));
$mech->post_ok("$base/ajax/polyploid/save_reference_map", [ run_id => $ref_run, name => 'pp test reference' ], 'store the reference map');
my $rsaved = decode_json($mech->content);
ok($rsaved->{map_id}, 'reference map stored') or diag($mech->content);
is($rsaved->{n_markers}, 17, '17 positions stored');
my ($rm) = grep { $_->{map_id} == ($rsaved->{map_id} // -1) } @{ get_json('/ajax/polyploid/maps')->{maps} };
is($rm->{kind} // '', 'reference', 'listed as a reference map');
is($rm->{species} // '', 'Solanum tuberosum', 'species recorded');
my $rrows = CXGN::Polyploid::LinkageMap->new({ schema => $schema, archive_path => $conf->{archive_path} })->rows($rsaved->{map_id});
my ($phys) = grep { $_->{marker} eq 'chr01_5000' } @$rrows;
is(($phys->{chrom} // '') . ':' . ($phys->{bp} // ''), 'chr01:5000', 'the archived table keeps the physical positions');
$mech->post_ok("$base/ajax/polyploid/check", [ params => encode_json({ workflow => 'linkage_qtl', stored_map_id => $rsaved->{map_id}, traits => [], qtl => { engine => 'qtlpoly' } }) ]);
ok((grep { /is a reference map/ } @{ decode_json($mech->content)->{errors} }), 'a reference map does not start a QTL run');
my ($fixture_cross) = $dbh->selectrow_array("SELECT stock_id FROM stock WHERE uniquename = 'new_test_cross'");    # read only
my $refchk = sub {
    $mech->post_ok("$base/ajax/polyploid/check", [ params => encode_json({ workflow => 'linkage_qtl', protocol_id => $reads_protocol, ploidy => 4,
        family_id => $fixture_cross, traits => [], map => { grouping => 'reference', reference_map_id => shift } }) ]);
    return decode_json($mech->content);
};
ok((grep { /Choose the reference linkage map/ } @{ $refchk->(undef)->{errors} }), 'grouping by a reference map needs the map');
my $rc = $refchk->($rsaved->{map_id});
is($rc->{facts}->{reference_map}->{name} // '', 'pp test reference', 'the reference map is checked');
ok((grep { /reference map is for Solanum tuberosum/ } @{ $rc->{warnings} }), 'another species than the protocol is reported');
$mech->post_ok("$base/ajax/polyploid/delete_map", [ map_id => $rsaved->{map_id} ], 'delete the reference map');
unlink(glob("$work/$ref_run.*"));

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
