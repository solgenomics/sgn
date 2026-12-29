
# Tools for polyploids, "Plan a mapping cross": temporary diploid potato
# accessions with crossing records -> /ajax/polyploid/check, /run, /results;
# then the R step with simulated genotypes. The fixture rows are not changed.

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use File::Temp qw | tempdir |;
use File::Slurp qw | read_file write_file |;
use JSON;
use CXGN::Polyploid;
use CXGN::Polyploid::ReferenceMaps;
use CXGN::Polyploid::LinkageMap;
use CXGN::Polyploid::CrossPlan;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $dbh = $schema->storage->dbh;
my $base = 'http://localhost:3010';
my $mech = Test::WWW::Mechanize->new;
$mech->post_ok("$base/ajax/user/login", [ username => 'janedoe', password => 'secretpw' ], 'login');
my $person_id = $dbh->selectrow_array("SELECT sp_person_id FROM sgn_people.sp_person WHERE username = 'janedoe'");

my @seq = (['stock', 'stock_id'], ['stock_relationship', 'stock_relationship_id'], ['stockprop', 'stockprop_id'],
           ['sgn_people.list', 'list_id'], ['sgn_people.list_item', 'list_item_id']);
my %max = map { $_->[0] => $dbh->selectrow_array("SELECT max($_->[1]) FROM $_->[0]") } @seq;

my $cv = sub {
    return scalar $dbh->selectrow_array("SELECT t.cvterm_id FROM cvterm t JOIN cv ON cv.cv_id = t.cv_id WHERE cv.name = ? AND t.name = ?", undef, @_);
};
my $organism = $dbh->selectrow_array("SELECT organism_id FROM organism ORDER BY organism_id LIMIT 1");
my $stock = sub {
    my ($name, $type) = @_;
    return scalar $dbh->selectrow_array("INSERT INTO stock (organism_id, name, uniquename, type_id) VALUES (?, ?, ?, ?) RETURNING stock_id", undef,
                                        $organism, $name, $name, $cv->('stock_type', $type));
};
my $prop = sub { $dbh->do("INSERT INTO stockprop (stock_id, type_id, value) VALUES (?, ?, ?)", undef, $_[0], $cv->('stock_property', $_[1]), $_[2]); };

my %id;
foreach my $n (qw(A B C D)) {
    $id{$n} = $stock->("pp_plan_$n", 'accession');
    $prop->($id{$n}, 'ploidy_level', 2);
}
$prop->($id{$_}, 'endosperm_balance_number', 2) for qw(A B C D);
$prop->($id{A}, 's_locus_genotype', 'S1S2');
$prop->($id{D}, 's_locus_genotype', 'S1S3');
$id{T} = $stock->('pp_plan_T', 'accession');
$prop->($id{T}, 'endosperm_balance_number', 4);
$prop->($id{T}, 'ploidy_level', 4);
my $k = 0;
my $cross = sub {
    my ($fem, $mal, $info) = @_;
    my $c = $stock->('pp_plan_cross_' . ++$k, 'cross');
    $dbh->do("INSERT INTO stock_relationship (subject_id, object_id, type_id, value) VALUES (?, ?, ?, 'biparental')", undef, $id{$fem}, $c, $cv->('stock_relationship', 'female_parent'));
    $dbh->do("INSERT INTO stock_relationship (subject_id, object_id, type_id) VALUES (?, ?, ?)", undef, $id{$mal}, $c, $cv->('stock_relationship', 'male_parent'));
    $prop->($c, 'crossing_metadata_json', encode_json($info)) if $info;
    return $c;
};
foreach my $n (qw(A B C)) {
    $cross->($n, 'D', { 'Number of Flowers' => '10', 'Number of Seeds' => '40' });
    $cross->('D', $n, { 'Number of Flowers' => '10', 'Number of Seeds' => '40' });
}
$cross->('A', 'B', { 'Number of Flowers' => '25', 'Number of Fruits' => '0' });    # same S genotype
$cross->('B', 'C');                                                                # nothing recorded
$cross->('A', 'T', { 'Number of Flowers' => '30', 'Number of Seeds' => '0' });     # 2x x 4x
my $list = $dbh->selectrow_array("INSERT INTO sgn_people.list (name, description, owner, type_id) VALUES ('pp_plan_list', 'test', ?, ?) RETURNING list_id", undef,
                                 $person_id, $cv->('list_types', 'accessions'));
$dbh->do("INSERT INTO sgn_people.list_item (list_id, content) VALUES (?, ?)", undef, $list, $_) for map({ "pp_plan_$_" } qw(A B C D T)), 'pp_not_an_accession';
$dbh->commit() if !$dbh->{AutoCommit};

$mech->get_ok("$base/tools/polyploid", 'page');
$mech->content_contains('data-wf="crossplan"', 'the page offers the workflow');

my $post = sub { my ($url, $p) = @_; $mech->post_ok("$base$url", [ params => encode_json($p), notify => 0 ], "POST $url"); return decode_json($mech->content); };
my %p = (workflow => 'crossplan', ploidy => 2, traits => [], crossplan => { list_id => $list, min_flowers => 10, germination => 0.7, n_progeny => 200 });

my $chk = $post->('/ajax/polyploid/check', \%p);
ok($chk->{ok}, 'the plan can run') or diag(explain($chk));
is($chk->{facts}->{candidates}, 5, 'five candidates, one tetraploid');
is($chk->{facts}->{with_ebn}, 5, 'EBN read');
is($chk->{facts}->{with_s_genotype}, 2, 'S genotypes read');
is($chk->{facts}->{crossing_records}->{used}, 7, 'seven crosses with a result');
is($chk->{facts}->{crossing_records}->{no_result}, 1, 'one without');
is($chk->{facts}->{crossing_records}->{other_ploidy}, 1, 'one between ploidy levels');
ok(!exists $chk->{plan} && !exists $chk->{records}, 'the plan itself is not sent by the check');
ok((grep { /not accessions/ } @{ $chk->{warnings} }), 'unknown names of the list are reported');
ok(!$post->('/ajax/polyploid/check', { %p, ploidy => 6 })->{ok}, 'ploidy 6 is refused');
ok(!$post->('/ajax/polyploid/check', { %p, ploidy => 4 })->{ok}, 'one tetraploid parent is not enough');
ok(!$post->('/ajax/polyploid/check', { %p, crossplan => {} })->{ok}, 'no list and no dataset');
ok(!$post->('/ajax/polyploid/check', { %p, crossplan => { %{ $p{crossplan} }, germination => 1.5 } })->{ok}, 'germination over 100% is refused');

my $run = $post->('/ajax/polyploid/run', \%p);
ok($run->{run_id}, 'run started') or diag(explain($run));
my $r;
foreach (1 .. 40) {
    $mech->get("$base/ajax/polyploid/status?run_id=$run->{run_id}");
    last if decode_json($mech->content)->{state} =~ /^(finished|failed)$/;
    sleep 2;
}
$mech->get_ok("$base/ajax/polyploid/results?run_id=$run->{run_id}", 'results');
$r = decode_json($mech->content)->{results} || {};
is($r->{workflow}, 'crossplan', 'results of the plan') or diag($mech->content);
is(scalar(@{ $r->{pairs} || [] }), 10, 'ten pairs of five parents');
my %st = map { join(' ', sort($_->{female_name}, $_->{male_name})) => $_ } @{ $r->{pairs} || [] };
is($st{'pp_plan_A pp_plan_D'}->{status}, 'works', 'A and D set seed');
is($st{'pp_plan_A pp_plan_D'}->{flowers_needed}, 72, '200 progeny / 0.7 / 4 seeds per flower');
is($st{'pp_plan_A pp_plan_C'}->{status}, 'expected', 'A and C: untested, fertile');
is($st{'pp_plan_A pp_plan_B'}->{status}, 'same_group', 'A and B: same group (better direction untested)');
is($r->{pairs}->[5]->{status}, 'same_group', 'and placed after the others');
is($r->{pairs}->[-1]->{status}, 'ploidy', '2x x 4x pairs last');
like($st{'pp_plan_A pp_plan_T'}->{reason}, qr/EBN/, 'with their EBN');
is($st{'pp_plan_A pp_plan_D'}->{pollen}, 0.5, 'S1S2 and S1S3: half of the pollen');
is(scalar(@{ $r->{groups} }), 1, 'one incompatibility group');
$mech->get_ok("$base/ajax/polyploid/file?run_id=$run->{run_id}&name=records.csv", 'records file');
is(scalar(split /\n/, $mech->content), 10, 'nine records and the header');

# ------------------------------------------------------------------ R step with genotypes
my $tmp = tempdir(CLEANUP => 1);
my $recs = CXGN::Polyploid::CrossPlan->new({ schema => $schema })->records([ @id{qw(A B C D)} ]);
my $plan = CXGN::Polyploid::CrossPlan::analyse($recs, [ map { { stock_id => $id{$_}, name => "pp_plan_$_", ploidy => 2 } } qw(A B C D) ], { ploidy => 2, min_flowers => 10 });
write_file("$tmp/x.plan.json", encode_json($plan));
write_file("$tmp/x.params.json", encode_json({ ploidy => 2, traits => [], inputs => {}, crossplan => { n_progeny => 200, germination => 0.7, targets => [ 'm01', 'nope' ], s_markers => [ 'm01', 'm03', 'm05' ] } }));
# A, C, D: heterozygous in every window / half of them / none
my @g = (join("\t", qw(marker chrom pos ref alt), map { "pp_plan_$_" } qw(A B C D)));
foreach my $i (1 .. 20) {
    push @g, join("\t", sprintf('m%02d', $i), 'chr01', 5_000_000 * $i + 1, 'A', 'G', 1, 'NA', $i % 2 ? 1 : 0, 0);
}
write_file("$tmp/x.geno.txt", join("\n", @g) . "\n");
is(system("Rscript R/polyploid/cross_plan.R --params=$tmp/x.params.json --plan=$tmp/x.plan.json --geno=$tmp/x.geno.txt --out=$tmp/x > $tmp/log 2>&1"), 0, 'R step with genotypes') or diag(scalar read_file("$tmp/log"));
$r = decode_json(read_file("$tmp/x.results.json"));
%st = map { join(' ', sort($_->{female_name}, $_->{male_name})) => $_ } @{ $r->{pairs} };
my $ac = $st{'pp_plan_A pp_plan_C'};
is_deeply([ sort { $a <=> $b } @$ac{qw(coverage_p1 coverage_p2)} ], [ 0.5, 1 ], 'genome coverage of each parent');
is($ac->{seg_both}, 10, 'markers segregating in both');
is($ac->{targets}, 1, 'the target marker segregates');
is($ac->{s_different}, 0, 'A and C: same S-locus markers');
is($ac->{rank}, 2.5, 'placed below a cross without that doubt');
like($ac->{target_text}, qr/0: 25%, 1: 50%, 2: 25%/, 'expected progeny dosages');
ok(!defined $st{'pp_plan_B pp_plan_D'}->{markers}, 'a parent without calls has no marker information');
is($st{'pp_plan_C pp_plan_D'}->{status}, 'works', 'crossing status kept with genotypes');
is($r->{n_targets}, 1, 'only targets of the protocol count');

# ------------------------------------------------------------------ dihaploids: T (4x) x I (inducer)
$prop->($id{T}, 's_locus_genotype', 'S1S1S2S3');
$id{I} = $stock->('pp_plan_I', 'accession');
$prop->($id{I}, 'ploidy_level', 2);
my $made = $cross->('T', 'I', { 'Number of Flowers' => '200', 'Number of Seeds' => '30' });
foreach my $n (1 .. 4) {    # two dihaploids, two hybrids
    my $x = $stock->("pp_plan_DH$n", 'accession');
    $prop->($x, 'ploidy_level', $n > 2 ? 4 : 2);
    $dbh->do("INSERT INTO stock_relationship (subject_id, object_id, type_id) VALUES (?, ?, ?)", undef, $x, $made, $cv->('stock_relationship', 'offspring_of'));
    $dbh->do("INSERT INTO stock_relationship (subject_id, object_id, type_id, value) VALUES (?, ?, ?, 'biparental')", undef, $id{T}, $x, $cv->('stock_relationship', 'female_parent'));
    $dbh->do("INSERT INTO stock_relationship (subject_id, object_id, type_id) VALUES (?, ?, ?)", undef, $id{I}, $x, $cv->('stock_relationship', 'male_parent'));
    $id{"DH$n"} = $x;
}
my %h = (workflow => 'dihaploid', traits => [], dihaploid => { list_id => $list, inducers => 'pp_plan_I', n_parents => 5, usable => 0.5 });
ok((grep { /list of 4x clones/ } @{ $post->('/ajax/polyploid/check', { %h, dataset_id => 1, dihaploid => { inducers => 'pp_plan_I' } })->{errors} }), 'the clones come from a list, not from a dataset');
ok((grep { /haploid inducer/ } @{ $post->('/ajax/polyploid/check', { %h, dihaploid => { list_id => $list } })->{errors} }), 'the inducer is asked for');
ok((grep { /recorded as 4x/ } @{ $post->('/ajax/polyploid/check', { %h, dihaploid => { %{ $h{dihaploid} }, inducers => 'pp_plan_DH3' } })->{errors} }), 'an inducer is 2x');
$chk = $post->('/ajax/polyploid/check', \%h);
ok($chk->{ok}, 'the induction plan can run') or diag(explain($chk));
is($chk->{facts}->{clones}, 1, 'the 4x clone of the list');
is($chk->{facts}->{dihaploids}, 2, 'two dihaploids recorded');
my $run2 = $post->('/ajax/polyploid/run', \%h);
foreach (1 .. 40) {
    $mech->get("$base/ajax/polyploid/status?run_id=$run2->{run_id}");
    last if decode_json($mech->content)->{state} =~ /^(finished|failed)$/;
    sleep 2;
}
$mech->get_ok("$base/ajax/polyploid/results?run_id=$run2->{run_id}", 'results');
$r = decode_json($mech->content)->{results} || {};
my $t = ($r->{clones} || [ {} ])->[0];
is($t->{rate}, 0.01, 'two dihaploids from 200 flowers') or diag($mech->content);
is($t->{dihaploids}, 16, 'five good ones at 50% with 95% confidence: 16');
is($t->{flowers}, 1600, 'and 1600 flowers');
is(scalar(@{ $r->{s_types}->[0]->{types} }), 4, 'S1S1S2S3: four S genotypes');

# the dihaploids as parents of 2x crosses
$dbh->do("INSERT INTO sgn_people.list_item (list_id, content) VALUES (?, ?)", undef, $list, "pp_plan_DH$_") for 1, 2;
$chk = $post->('/ajax/polyploid/check', \%p);
is($chk->{facts}->{dihaploids}, 2, 'recognised from the pedigree and the ploidy');
is($chk->{facts}->{candidates}, 7, 'and among the candidates');

# R step with 4x genotypes: one, two and no copies
write_file("$tmp/h.plan.json", encode_json({ clones => [ map { { stock_id => $_, name => "c$_", rate => 0.01, rate_source => 'your estimate' } } 1 .. 3 ], inducers => [], s_types => [], records => [], pollen => [] }));
write_file("$tmp/h.params.json", encode_json({ ploidy => 4, inputs => {}, dihaploid => { n_parents => 1, usable => 1, targets => [ 'r1', 'r2=REF' ] } }));
write_file("$tmp/h.geno.txt", join("\n", join("\t", qw(marker chrom pos ref alt c1 c2 c3)), join("\t", qw(r1 chr01 1 A G 1 2 0)), join("\t", qw(r2 chr02 1 A G 0 0 0))) . "\n");
is(system("Rscript R/polyploid/dihaploid_plan.R --params=$tmp/h.params.json --plan=$tmp/h.plan.json --geno=$tmp/h.geno.txt --out=$tmp/h > $tmp/log 2>&1"), 0, 'R step') or diag(scalar read_file("$tmp/log"));
my %c = map { $_->{name} => $_ } @{ decode_json(read_file("$tmp/h.results.json"))->{clones} };
is($c{c1}->{carry}, 0.5, 'simplex: 1 in 2');
is(sprintf('%.4f', $c{c2}->{carry}), '0.8333', 'duplex: 5 in 6');
is($c{c1}->{dihaploids}, 5, 'one carrier at 1 in 2 with 95%: 5');
ok($c{c3}->{carry} == 0 && !defined $c{c3}->{dihaploids}, 'a clone without the allele cannot give it');

# ------------------------------------------------------------------ linkage map: genotypes from reads, reference maps
my @gtab = (['genotypeprop', 'genotypeprop_id'], ['genotype', 'genotype_id'], ['nd_experiment_genotype', 'nd_experiment_genotype_id'],
            ['nd_experiment_project', 'nd_experiment_project_id'], ['nd_experiment_stock', 'nd_experiment_stock_id'],
            ['nd_experiment_protocol', 'nd_experiment_protocol_id'], ['nd_experiment', 'nd_experiment_id'], ['nd_protocolprop', 'nd_protocolprop_id'], ['nd_protocol', 'nd_protocol_id']);
my @gseq = map { my ($s) = $dbh->selectrow_array("SELECT pg_get_serial_sequence(?, ?)", undef, @$_); [ $s, $dbh->selectrow_array("SELECT last_value, is_called FROM $s") ] } @gtab;
my $ins = sub { my ($t, %v) = @_; my @k = sort keys %v;
    return scalar $dbh->selectrow_array("INSERT INTO $t (" . join(',', @k) . ") VALUES (" . join(',', ('?') x @k) . ") RETURNING ${t}_id", undef, @v{@k}) };
my $gexp = $cv->('experiment_type', 'genotyping_experiment');
my ($geoloc) = $dbh->selectrow_array("SELECT min(nd_geolocation_id) FROM nd_geolocation");
my $gt_protocol = $ins->('nd_protocol', name => 'pp_plan_protocol', type_id => $gexp);
$ins->('nd_protocolprop', nd_protocol_id => $gt_protocol, type_id => $cv->('protocol_property', 'vcf_map_details'),
       value => encode_json({ marker_names => [ 'r1' ], species_name => 'Solanum tuberosum', reference_genome_name => 'DM' }));
my $gexpt = $ins->('nd_experiment', nd_geolocation_id => $geoloc, type_id => $gexp);
$ins->('nd_experiment_protocol', nd_experiment_id => $gexpt, nd_protocol_id => $gt_protocol);
my $gt_id = $ins->('genotype', name => 'pp_plan_g', uniquename => 'pp_plan_g', type_id => $cv->('genotype_property', 'vcf_snp_genotyping'));
$ins->('nd_experiment_genotype', nd_experiment_id => $gexpt, genotype_id => $gt_id);
my $gprop = $ins->('genotypeprop', genotype_id => $gt_id, type_id => $cv->('genotype_property', 'vcf_snp_genotyping'), value => encode_json({ r1 => { GT => '0/1', AD => '20,20' } }));
my %l = (workflow => 'linkage_qtl', ploidy => 4, protocol_id => $gt_protocol, traits => [], family_id => $made, qtl => { engine => 'none' }, map => { grouping => 'chromosome' });
$chk = $post->('/ajax/polyploid/check', { %l, dosage => { from => 'counts' } });
is($chk->{facts}->{from_counts}, 1, 'dosages called in the run') or diag(explain($chk));
ok(!(grep { /No read counts/ } @{ $chk->{errors} }), 'the reads of the protocol are found');
ok(!(grep { /does not hold dosage calls/ } @{ $chk->{errors} }), 'its diploid GT is not a problem');
$chk = $post->('/ajax/polyploid/check', \%l);
ok((grep { /does not hold dosage calls/ } @{ $chk->{errors} }), 'the calls of the protocol are the default, and here they are diploid');
$dbh->do("UPDATE genotypeprop SET value = ? WHERE genotypeprop_id = ?", undef, encode_json({ r1 => { GT => '0/1' } }), $gprop);
$chk = $post->('/ajax/polyploid/check', { %l, dosage => { from => 'counts' } });
ok((grep { /No read counts/ } @{ $chk->{errors} }), 'a protocol without reads is refused');

# ------------------------------------------------------------------ select dihaploids: 2x calls of DH1, DH2 and the inducer, 4x calls of T
my @mk = map { sprintf 's%02d', $_ } 1 .. 40;
my ($project) = $dbh->selectrow_array("SELECT min(project_id) FROM project");
my $load = sub {    # a protocol with these calls: stock => sub (marker number) { GT }
    my ($name, %calls) = @_;
    my $pr = $ins->('nd_protocol', name => $name, type_id => $gexp);
    $ins->('nd_protocolprop', nd_protocol_id => $pr, type_id => $cv->('protocol_property', 'vcf_map_details'), value => encode_json({ marker_names => \@mk, species_name => 'Solanum tuberosum', reference_genome_name => 'DM' }));
    $ins->('nd_protocolprop', nd_protocol_id => $pr, type_id => $cv->('protocol_property', 'vcf_map_details_markers'),
           value => encode_json({ map { $mk[$_] => { name => $mk[$_], chrom => $_ < 20 ? 'chr01' : 'chr02', pos => ($_ + 1) * 1000, ref => 'A', alt => 'G' } } 0 .. $#mk }));
    my (@e, @g);
    foreach my $n (sort keys %calls) {
        push @e, $ins->('nd_experiment', nd_geolocation_id => $geoloc, type_id => $gexp);
        push @g, $ins->('genotype', name => "$name $n", uniquename => "$name $n", type_id => $cv->('genotype_property', 'vcf_snp_genotyping'));
        $ins->('nd_experiment_protocol', nd_experiment_id => $e[-1], nd_protocol_id => $pr);
        $ins->('nd_experiment_genotype', nd_experiment_id => $e[-1], genotype_id => $g[-1]);
        $dbh->do("INSERT INTO nd_experiment_project (nd_experiment_id, project_id) VALUES (?, ?)", undef, $e[-1], $project);
        $dbh->do("INSERT INTO nd_experiment_stock (nd_experiment_id, stock_id, type_id) VALUES (?, ?, ?)", undef, $e[-1], $id{$n}, $gexp);
        $ins->('genotypeprop', genotype_id => $g[-1], type_id => $cv->('genotype_property', 'vcf_snp_genotyping'), value => encode_json({ map { $mk[$_] => { GT => $calls{$n}->($_) } } 0 .. $#mk }));
    }
    return { protocol => $pr, experiments => \@e, genotypes => \@g };
};
# the clone has two copies at the last two markers and none before; the inducer has only the other allele
my $two = $load->('pp_plan_2x', DH1 => sub { $_[0] == 39 ? '0/1' : '0/0' }, DH2 => sub { $_[0] == 38 ? '0/1' : $_[0] < 38 ? '0/1' : '0/0' }, I => sub { '1/1' });
my $four = $load->('pp_plan_4x', T => sub { $_[0] >= 38 ? '0/0/1/1' : '0/0/0/0' });
$dbh->do("INSERT INTO sgn_people.list_item (list_id, content) VALUES (?, 'pp_plan_DH3')", undef, $list);
my %s = (workflow => 'dhselect', protocol_id => $two->{protocol}, traits => [], dhselect => { list_id => $list, protocol4_id => $four->{protocol}, max_inducer => 0.05, sli => 's40', targets => '' });
ok(!$post->('/ajax/polyploid/check', { %s, protocol_id => undef })->{ok}, 'a 2x protocol is needed');
ok(!$post->('/ajax/polyploid/check', { %s, protocol_id => $four->{protocol} })->{ok}, 'with 2x calls');
$dbh->do("DELETE FROM sgn_people.list_item WHERE list_id = ? AND content ~ 'plan_[A-D]\$'", undef, $list);
$chk = $post->('/ajax/polyploid/check', \%s);
ok($chk->{ok}, 'the selection can run') or diag(explain($chk));
is($chk->{facts}->{putative_dihaploids}, 2, 'two dihaploids: not the 4x clone nor the 4x hybrid');
is($chk->{facts}->{inducers_genotyped}, 1, 'the inducer of the pedigree is genotyped');
is($chk->{facts}->{clones_genotyped}, 1, 'and the clone');
ok(!exists $chk->{clone_samples} && !exists $chk->{plan}, 'only the facts are sent');
my $run3 = $post->('/ajax/polyploid/run', \%s);
foreach (1 .. 40) {
    $mech->get("$base/ajax/polyploid/status?run_id=$run3->{run_id}");
    last if decode_json($mech->content)->{state} =~ /^(finished|failed)$/;
    sleep 2;
}
$mech->get_ok("$base/ajax/polyploid/results?run_id=$run3->{run_id}", 'results');
my %d = map { $_->{name} => $_ } @{ (decode_json($mech->content)->{results} || {})->{dihaploids} || [] };
is($d{pp_plan_DH1}->{status}, 'clean', 'DH1 has no inducer allele') or diag($mech->content);
is($d{pp_plan_DH1}->{n_inducer}, 38, 'tested at 38 markers');
is($d{pp_plan_DH1}->{sli}, 'yes', 'and carries the Sli marker');
ok($d{pp_plan_DH1}->{proposed}, 'proposed');
is($d{pp_plan_DH1}->{ebn}, 2, 'EBN: half of the clone');
is($d{pp_plan_DH2}->{status}, 'hybrid', 'DH2 has an inducer allele at every marker');
is($d{pp_plan_DH2}->{chromosomes}, 'chr01, chr02', 'on both chromosomes');
is($d{pp_plan_DH2}->{sli}, 'no', 'without the Sli marker');
ok(!$d{pp_plan_DH2}->{proposed}, 'not proposed');
ok(!glob($f->config->{cluster_shared_tempdir} . "/polyploid/$run3->{run_id}*dbconf.json"), 'no connection file is left');

# EBN of the induction cross
$prop->($id{I}, 'endosperm_balance_number', 4);
$chk = $post->('/ajax/polyploid/check', \%h);
ok((grep { /pp_plan_T x pp_plan_I: EBN 4 x 4/ } @{ $chk->{warnings} }), 'an inducer with the EBN of the clone is reported') or diag(explain($chk));
$dbh->do("UPDATE stockprop SET value = '2' WHERE stock_id = ? AND type_id = ?", undef, $id{I}, $cv->('stock_property', 'endosperm_balance_number'));
$chk = $post->('/ajax/polyploid/check', \%h);
ok(!(grep { /pp_plan_T x pp_plan_I: EBN/ } @{ $chk->{warnings} }), 'EBN 4 x 2 works');

# reference maps ready in the database: what bin/load_reference_maps.pl loads
my @load = grep { !$_->{superseded_by} && grep { $_ eq 'Solanum tuberosum' } @{ $_->{species} } } @{ CXGN::Polyploid::ReferenceMaps->catalogue() };
is(scalar(@load), 3, 'three potato maps to load');
ok(!(grep { $_->{id} eq 'potato_solcap_b2721' } @load), 'not the one with a newer version');

# VCF files are loaded with the Upload Genotypes wizard of Breedbase (project, protocol, file)
$mech->get_ok("$base/tools/polyploid", 'the page');
my $html = $mech->content;
like($html, qr/id="$_"/, "the wizard is in the page: $_") for qw(upload_genotypes_dialog upload_genotyping_data_project_search_results upload_genotyping_data_protocol_search_results upload_genotype_vcf_file_input);
like($html, qr/<option value="Intertek">/, 'with the genotyping facilities');
like($html, qr/iframe-post-form/, 'and the plugin that sends its form');
$mech->get_ok("$base/ajax/polyploid/call_defaults?run_id=pp_20200101_000000_AbCdEf", 'names for called dosages');
is(decode_json($mech->content)->{error} // '', 'Run not found.', 'of an own run only');

# a published map with its parents as text, stored as the script does, is listed with its warning
{
    my $dir = tempdir(CLEANUP => 1);
    write_file("$dir/map.csv", "group,marker,cM,chrom,bp\n1,pp_cat_mk1,0,,\n1,pp_cat_mk2,5,,\n");
    my $maps = CXGN::Polyploid::LinkageMap->new({ schema => $schema, archive_path => $f->config->{archive_path} });
    my $m = $maps->store_reference({ csv => "$dir/map.csv", name => 'pp catalogue map', run_id => 'catalogue_test', results => { map => { n_markers => 2, n_groups => 1 } },
        reference => { catalogue_id => 'cassava_icgmc_2015', source => 'url', url => 'http://localhost/', species => 'Manihot esculenta', ploidy => 2, parents => 'Parent A x Parent B' },
        person_id => $person_id, person_role => 'curator', metadata_schema => $f->metadata_schema });
    $mech->get_ok("$base/ajax/polyploid/maps", 'list of maps');
    my ($l) = grep { $_->{map_id} == $m->{map_id} } @{ decode_json($mech->content)->{maps} };
    is(($l->{parent1} // '') . '/' . ($l->{parent2} // ''), 'Parent A/Parent B', 'both parents read from the text');
    like($l->{warning} // '', qr/old v4\/v5 scaffolds/, 'with the warning of the catalogue');
    $maps->delete($m->{map_id});
}

# R step: a 2x family from its reads (24 markers on one chromosome, 60 progeny)
srand(5);
my @kid = map { "k$_" } 1 .. 60;
my %origin;    # homolog passed by each parent, with a few crossovers
my @snp;
foreach my $i (1 .. 24) {
    my @par = $i % 3 == 0 ? ([ 0, 1 ], [ 1, 0 ]) : $i % 3 == 1 ? ([ 0, 1 ], [ 0, 0 ]) : ([ 0, 0 ], [ 0, 1 ]);
    my @d = map { $_->[0] + $_->[1] } @par;
    foreach my $k (@kid) {
        my $sum = 0;
        foreach my $h (0, 1) {
            $origin{$k}[$h] = $i == 1 ? int(rand(2)) : rand() < 0.03 ? 1 - $origin{$k}[$h] : $origin{$k}[$h];
            $sum += $par[$h][ $origin{$k}[$h] ];
        }
        push @d, $sum;
    }
    push @snp, join("\t", 'chr01', $i * 1_000_000, "r$i", qw(A G . PASS . AD:DP), map { my $alt = 20 * $_; (40 - $alt) . ",$alt:40" } @d);
}
write_file("$tmp/reads.vcf", join("\n", '##fileformat=VCFv4.2', '##FORMAT=<ID=AD,Number=R,Type=Integer,Description="reads">', '##FORMAT=<ID=DP,Number=1,Type=Integer,Description="depth">',
    join("\t", '#CHROM', qw(POS ID REF ALT QUAL FILTER INFO FORMAT mum dad), @kid), @snp) . "\n");
write_file("$tmp/m.params.json", encode_json({ workflow => 'linkage_qtl', ploidy => 2, ncpus => 1, parents => { p1 => 'mum', p2 => 'dad' }, progeny => \@kid,
    dosage => { from => 'counts', min_prob => 0.9 }, filters => { seg_pval => 'bonferroni' }, map => { grouping => 'chromosome', order => 'genome' }, qtl => { engine => 'none' }, inputs => {} }));
is(system("Rscript R/polyploid/linkage_qtl.R --counts=$tmp/reads.vcf --params=$tmp/m.params.json --out=$tmp/m > $tmp/log 2>&1"), 0, 'map from read counts') or diag(scalar read_file("$tmp/log"));
my $mr = decode_json(read_file("$tmp/m.results.json"));
is($mr->{dosage}->{markers_called}, 24, 'dosages called');
ok($mr->{map}->{groups}->[0]->{n_markers} >= 20, 'markers mapped and phased') or diag(explain($mr->{map}->{groups}));
like(read_file("$tmp/m.calls.vcf"), qr/\tr1\tA\tG\t.*\tGT:DS\t0\/1:1\t0\/0:0\t/, 'the called dosages, ready to load');

# ------------------------------------------------------------------ clean up
my $work = $f->config->{cluster_shared_tempdir} . '/polyploid';
unlink(glob("$work/$_->{run_id}.*")) for grep { $_->{run_id} } ($run, $run2, $run3);
$dbh->do("DELETE FROM genotype WHERE genotype_id = ?", undef, $gt_id);
$dbh->do("DELETE FROM nd_experiment WHERE nd_experiment_id = ?", undef, $gexpt);
$dbh->do("DELETE FROM nd_protocol WHERE nd_protocol_id = ?", undef, $gt_protocol);
foreach my $x ($two, $four) {
    $dbh->do("DELETE FROM genotype WHERE genotype_id = ANY(?)", undef, $x->{genotypes});
    $dbh->do("DELETE FROM nd_experiment WHERE nd_experiment_id = ANY(?)", undef, $x->{experiments});
    $dbh->do("DELETE FROM nd_protocol WHERE nd_protocol_id = ?", undef, $x->{protocol});
}
$dbh->do("SELECT setval(?, ?, ?)", undef, @$_) for @gseq;
$dbh->do("DELETE FROM sgn_people.list_item WHERE list_id = ?", undef, $list);
$dbh->do("DELETE FROM sgn_people.list WHERE list_id = ?", undef, $list);
$dbh->do("DELETE FROM stock WHERE stock_id > ? AND uniquename LIKE 'pp\\_plan\\_%'", undef, $max{stock});
$dbh->do("SELECT setval(pg_get_serial_sequence('$_->[0]', '$_->[1]'), $max{$_->[0]})") for grep { $max{ $_->[0] } } @seq;
$dbh->commit() if !$dbh->{AutoCommit};
$f->clean_up_db();

done_testing();
