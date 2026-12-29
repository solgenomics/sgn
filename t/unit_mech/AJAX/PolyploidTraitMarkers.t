
# Tools for polyploids, trait marker catalogue and "Marker-assisted selection":
# temporary 4x accessions with calls -> catalogue, /check, /run, /results.

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use File::Temp qw | tempdir |;
use File::Slurp qw | read_file write_file |;
use JSON;
use Excel::Writer::XLSX;
use Spreadsheet::ParseXLSX;
use CXGN::Polyploid::TraitMarkers;

my $f = SGN::Test::Fixture->new();
my $dbh = $f->bcs_schema->storage->dbh;
my $base = 'http://localhost:3010';
my $mech = Test::WWW::Mechanize->new;
my $post = sub {
    my ($url, $h, $raw) = @_;
    $mech->post("$base$url", $raw ? $h : [ params => encode_json($h) ]);
    return decode_json($mech->content);
};
my $get = sub { $mech->get("$base$_[0]"); return decode_json($mech->content); };

ok($get->('/ajax/polyploid/trait_markers')->{error}, 'a login is needed');
$mech->post_ok("$base/ajax/user/login", [ username => 'janedoe', password => 'secretpw' ], 'login');

my $cv = sub { return scalar $dbh->selectrow_array("SELECT t.cvterm_id FROM cvterm t JOIN cv ON cv.cv_id = t.cv_id WHERE cv.name = ? AND t.name = ?", undef, @_); };
my %pk = (nd_protocol => 'nd_protocol_id', nd_protocolprop => 'nd_protocolprop_id', nd_experiment => 'nd_experiment_id', genotype => 'genotype_id', stock => 'stock_id', 'sgn_people.list' => 'list_id');
my @tables = ((map { [ $_, $pk{$_} ] } sort keys %pk), ['nd_experiment_protocol', 'nd_experiment_protocol_id'], ['nd_experiment_genotype', 'nd_experiment_genotype_id'],
    ['nd_experiment_project', 'nd_experiment_project_id'], ['nd_experiment_stock', 'nd_experiment_stock_id'], ['genotypeprop', 'genotypeprop_id'], ['stockprop', 'stockprop_id'], ['sgn_people.list_item', 'list_item_id']);
my %max = map { $_->[0] => $dbh->selectrow_array("SELECT max($_->[1]) FROM $_->[0]") } @tables;
my $ins = sub {
    my ($t, %v) = @_;
    my @k = sort keys %v;
    return scalar $dbh->selectrow_array("INSERT INTO $t (" . join(', ', @k) . ") VALUES (" . join(', ', ('?') x @k) . ") RETURNING " . ($pk{$t} || '1'), undef, @v{@k});
};
my ($organism) = $dbh->selectrow_array("SELECT min(organism_id) FROM organism");
my ($geoloc) = $dbh->selectrow_array("SELECT min(nd_geolocation_id) FROM nd_geolocation");
my ($project) = $dbh->selectrow_array("SELECT min(project_id) FROM project");
my ($person) = $dbh->selectrow_array("SELECT sp_person_id FROM sgn_people.sp_person WHERE username = 'janedoe'");
my $gexp = $cv->('experiment_type', 'genotyping_experiment');
my $vcf = $cv->('genotype_property', 'vcf_snp_genotyping');

# m1 A/G, m2 C/T, m3 A/T
my %mk = (m1 => ['A', 'G'], m2 => ['C', 'T'], m3 => ['A', 'T']);
my $pr = $ins->('nd_protocol', name => 'pp_tm_kasp', type_id => $gexp);
$ins->('nd_protocolprop', nd_protocol_id => $pr, type_id => $cv->('protocol_property', 'vcf_map_details'), value => encode_json({ marker_names => [ sort keys %mk ], species_name => 'Solanum tuberosum', reference_genome_name => 'DM' }));
$ins->('nd_protocolprop', nd_protocol_id => $pr, type_id => $cv->('protocol_property', 'vcf_map_details_markers'), value => encode_json({ map { $_ => { name => $_, chrom => 'chr11', pos => 1000, ref => $mk{$_}[0], alt => $mk{$_}[1] } } keys %mk }));
my %gt = (pp_tm_1 => ['0/0/1/1', '0/0/0/0', '0/0/0/0'], pp_tm_2 => ['0/0/0/1', '1/1/1/1', './././.'], pp_tm_3 => ['0/0/0/0', '0/1/1/1', '0/0/0/0']);
my $list = $ins->('sgn_people.list', name => 'pp_tm_list', owner => $person);
foreach my $n (sort keys %gt, 'pp_tm_4') {
    my $s = $ins->('stock', organism_id => $organism, name => $n, uniquename => $n, type_id => $cv->('stock_type', 'accession'));
    $ins->('stockprop', stock_id => $s, type_id => $cv->('stock_property', 'ploidy_level'), value => 4);
    $ins->('sgn_people.list_item', list_id => $list, content => $n);
    next if !$gt{$n};
    my $e = $ins->('nd_experiment', nd_geolocation_id => $geoloc, type_id => $gexp);
    my $g = $ins->('genotype', name => $n, uniquename => $n, type_id => $vcf);
    $ins->('nd_experiment_protocol', nd_experiment_id => $e, nd_protocol_id => $pr);
    $ins->('nd_experiment_genotype', nd_experiment_id => $e, genotype_id => $g);
    $ins->('nd_experiment_project', nd_experiment_id => $e, project_id => $project);
    $ins->('nd_experiment_stock', nd_experiment_id => $e, stock_id => $s, type_id => $gexp);
    $ins->('genotypeprop', genotype_id => $g, type_id => $vcf, value => encode_json({ map { ("m$_" => { GT => $gt{$n}[$_ - 1] }) } 1 .. 3 }));
}

# ------------------------------------------------------------------ catalogue
my %new = (species => 'Solanum tuberosum', trait => 'PVY resistance', gene => 'Ry');
my $r1 = $post->('/ajax/polyploid/save_trait_marker', { %new, name => 'm1', favorable_allele => 'g' }, 1);
ok($r1->{trait_marker_id}, 'marker added') or diag(explain($r1));
like($post->('/ajax/polyploid/save_trait_marker', { %new, name => 'M1' }, 1)->{error}, qr/already in the catalogue/, 'once per species');
like($post->('/ajax/polyploid/save_trait_marker', { %new, name => 'x', status => 'published' }, 1)->{error}, qr/citation or DOI/, 'published needs a reference');
my $r2 = $post->('/ajax/polyploid/save_trait_marker', { %new, name => 'm2', favorable_allele => 'C' }, 1);
my $r3 = $post->('/ajax/polyploid/save_trait_marker', { %new, name => 'assay3', favorable_allele => 'T' }, 1);
my $r4 = $post->('/ajax/polyploid/save_trait_marker', { %new, name => 'm3', favorable_allele => 'A', primers => 'F: ACGT; R: TTGG', sequence => 'acg[a/t]ttt' }, 1);
like($get->("/ajax/polyploid/delete_trait_marker?trait_marker_id=$r1->{trait_marker_id}")->{error}, qr/POST/, 'a link cannot delete');
my $all = sub { return { map { $_->{name} => $_ } @{ $get->("/ajax/polyploid/trait_markers?protocol_id=$pr")->{markers} } } };
my $l = $all->();
is($l->{m1}->{in_protocol}->{wanted}, 'ALT', 'm1 by its name: G is ALT');
is($l->{m2}->{in_protocol}->{wanted}, 'REF', 'm2: C is REF');
ok(!$l->{assay3}->{in_protocol}, 'assay3 has another name there');
like($l->{m3}->{problem}, qr{A/T.*both strands}, 'm3: A/T does not tell the strand, not guessed');
is($l->{m3}->{sequence}, 'ACG[A/T]TTT', 'its sequence');
is($l->{m3}->{primers}, 'F: ACGT; R: TTGG', 'and primers');
like($post->('/ajax/polyploid/link_trait_marker', { trait_marker_id => $r3->{trait_marker_id}, protocol_id => $pr, marker_name => 'nope', wanted => 'ALT' }, 1)->{error}, qr/no marker named/, 'only a marker of the protocol');
ok($post->('/ajax/polyploid/link_trait_marker', { trait_marker_id => $r3->{trait_marker_id}, protocol_id => $pr, marker_name => 'm3', wanted => 'ALT' }, 1)->{linked}, 'linked');
is($all->()->{assay3}->{in_protocol}->{marker_name}, 'm3', 'under its name in the protocol');
ok($post->('/ajax/polyploid/save_trait_marker', { %new, trait_marker_id => $r1->{trait_marker_id}, name => 'm1', favorable_allele => 'G', status => 'validated' }, 1)->{trait_marker_id}, 'changed');
is($all->()->{m1}->{status}, 'validated', 'the status');

# ------------------------------------------------------------------ template
my $dir = tempdir(CLEANUP => 1);
my $send = sub {
    my ($name, $body, %o) = @_;
    write_file("$dir/$name", { binmode => ':raw' }, $body) if defined $body;
    $mech->post("$base/ajax/polyploid/upload_trait_markers", Content_Type => 'form-data', Content => [ file => ["$dir/$name"], %o ]);
    return decode_json($mech->content);
};
$mech->get_ok("$base/ajax/polyploid/trait_marker_template", 'the template');
write_file("$dir/template.xlsx", { binmode => ':raw' }, $mech->content);
like(join(' ', @{ $send->('template.xlsx')->{errors} }), qr/no markers|no data/i, 'the empty template is read, and has no marker');
my $wb = Spreadsheet::ParseXLSX->new->parse("$dir/template.xlsx");
my @col = map { $wb->worksheet('markers')->get_cell(0, $_)->value } 0 .. ($wb->worksheet('markers')->col_range)[1];
is_deeply(\@col, [ map { $_->[0] } @CXGN::Polyploid::TraitMarkers::TEMPLATE ], 'with every column');
{   # the example of the instructions, in the template, is a valid marker
    my $x = Excel::Writer::XLSX->new("$dir/filled.xlsx");
    my $s = $x->add_worksheet();
    foreach my $i (0 .. $#col) { $s->write_string(0, $i, $col[$i]); $s->write_string(1, $i, $CXGN::Polyploid::TraitMarkers::TEMPLATE[$i]->[4]); }
    $x->close;
}
my $up = $send->('filled.xlsx');
is_deeply($up->{errors}, [], 'the example is right') or diag(explain($up));
is($up->{new}->[0]->{sequence}, 'ACGTACGT[G/A]TTGGCCAA', 'read');
ok(!$up->{saved} && !$all->()->{marker_1}, 'a check stores nothing');
my $csv = "marker_name,species,trait,status,sequence,favorable_allele\n";
$up = $send->('bad.csv', $csv . "up_1,Solanum tuberosum,x,,,\nup_2,Solanum tuberosum,x,published,,\nup_3,Solanum tuberosum,x,,ACG[A/G]T,C\nUP_1,Solanum tuberosum,y,,,\n", confirm => 1);
is(scalar(@{ $up->{errors} }), 3, 'three rows are wrong') or diag(explain($up));
like($up->{errors}->[0], qr/^Row 3 \(up_2\): .*citation/, 'with their row and reason');
like($up->{errors}->[2], qr/same marker is in row 2/, 'a repeated marker');
ok(!$up->{saved} && !$all->()->{up_1}, 'nothing is stored with an error, not even the right row');
$up = $send->('good.csv', $csv . "up_1,Solanum tuberosum,x,Candidate,,\nm1,Solanum tuberosum,changed,,,\n", confirm => 1);
is($up->{saved}, 1, 'the new marker is stored') or diag(explain($up));
is_deeply($up->{existing}, ['m1'], 'm1 was there');
is($all->()->{m1}->{trait}, 'PVY resistance', 'and is not changed');
like(join(' ', @{ $send->('cols.csv', "marker_name,species,trait,colour\na,b,c,d\n")->{errors} }), qr/Unknown column.*colour/, 'an unknown column');
like($send->('x.pdf', 'x')->{error}, qr/must be xlsx/, 'other files are refused');
ok($post->('/ajax/polyploid/delete_trait_marker', { trait_marker_id => $all->()->{up_1}->{trait_marker_id} }, 1)->{deleted}, 'removed');

# ------------------------------------------------------------------ selection
my $mas = sub { return { list_id => $list, markers => [ map { my %m; @m{qw(marker wanted copies rule)} = @$_; \%m } @_ ] } };
my %p = (workflow => 'mas', ploidy => 4, protocol_id => $pr, traits => [], mas => $mas->(['m1', 'ALT', 1, 'required'], ['m2', 'REF', 1, 'required'], ['zz', 'ALT', 1, 'preferred']));
my $chk = $post->('/ajax/polyploid/check', \%p);
ok($chk->{ok}, 'the selection can run') or diag(explain($chk));
is($chk->{facts}->{genotyped}, 3, 'three are genotyped');
ok((grep { /not used: zz/ } @{ $chk->{warnings} }), 'an unknown marker is reported');
ok(!exists $chk->{plan}, 'only the facts are sent');
ok(!$post->('/ajax/polyploid/check', { %p, ploidy => 2 })->{ok}, 'the ploidy of the calls');
ok(!$post->('/ajax/polyploid/check', { %p, mas => $mas->() })->{ok}, 'markers are needed');
my $why = sub { my $r = $post->('/ajax/polyploid/check', { %p, mas => $mas->(@_) }); return $r->{ok} ? 'ok' : join(' ', @{ $r->{errors} }); };
like($why->(['m1', 'ALT', 5, 'required']), qr/m1: copies .* 1 to 4/, 'copies up to the ploidy');
like($why->(['m1', 'ALT', 1, 'preferred']), qr/at least one marker required/, 'something must select');
like($why->(['m1', 'ALT', 1, 'required'], ['zz', 'ALT', 1, 'required']), qr/Required, but not in the protocol: zz/, 'a required marker is never left out');
like($why->(['m1', 'ALT', 1, 'required'], ['m1', 'REF', 1, 'required']), qr/twice/, 'one rule for each marker');
like($why->(['m1', 'ALT', 1, 'maybe']), qr/required or preferred/, 'known rules');
my $run = $post->('/ajax/polyploid/run', \%p);
foreach (1 .. 40) {
    last if $get->("/ajax/polyploid/status?run_id=$run->{run_id}")->{state} =~ /^(finished|failed)$/;
    sleep 1;
}
my $res = $get->("/ajax/polyploid/results?run_id=$run->{run_id}")->{results} || {};
my @a = @{ $res->{accessions} || [] };
is(join(' ', map { $_->{name} } @a), 'pp_tm_1 pp_tm_2 pp_tm_3 pp_tm_4', 'ordered by the wanted alleles') or diag($mech->content);
is_deeply($res->{copies}, [ [2, 4], [1, 0], [0, 1], [undef, undef] ], 'copies of ALT at m1 and of REF at m2');
is(join(' ', map { $_->{selected} ? 1 : 0 } @a), '1 0 0 0', 'one carries both');
is($res->{markers}->[0]->{trait_marker_id}, $r1->{trait_marker_id}, 'm1 of the catalogue');
is($res->{markers}->[1]->{nucleotide}, 'C', 'the wanted nucleotide');
is($post->('/ajax/polyploid/save_marker_tests', { run_id => $run->{run_id} }, 1)->{saved}, 0, 'without traits there is no test to keep');
my $work = $f->config->{cluster_shared_tempdir} . '/polyploid';
ok(!glob("$work/$run->{run_id}*dbconf.json"), 'no connection file is left');

# copies and rule of each marker: 2 of m1 required, 4 of REF at m2 preferred, m3 not called in pp_tm_2
my $go = sub {
    my $r = $post->('/ajax/polyploid/run', { %p, mas => $mas->(@_) });
    foreach (1 .. 40) { last if $get->("/ajax/polyploid/status?run_id=$r->{run_id}")->{state} =~ /^(finished|failed)$/; sleep 1; }
    return $get->("/ajax/polyploid/results?run_id=$r->{run_id}")->{results} || {};
};
$res = $go->(['m1', 'ALT', 2, 'required'], ['m2', 'REF', 4, 'preferred']);
my %by = map { $_->{name} => $_ } @{ $res->{accessions} || [] };
ok($by{pp_tm_1}->{selected} && !$by{pp_tm_2}->{selected}, '2 copies are enough, 1 is not') or diag(explain($res));
is($by{pp_tm_2}->{short}, 'm1: 1 of 2', 'with the reason');
is(join(' ', map { $_->{carriers} } @{ $res->{markers} }), '1 1', 'each marker against its own number');
$res = $go->(['m1', 'ALT', 1, 'required'], ['m2', 'REF', 4, 'preferred']);
is(join(' ', map { $_->{name} } grep { $_->{selected} } @{ $res->{accessions} }), 'pp_tm_1 pp_tm_2', 'a preferred marker only ranks: pp_tm_2 has none of it and is selected, second');
$res = $go->(['m1', 'ALT', 1, 'required'], ['m3', 'REF', 1, 'required']);
%by = map { $_->{name} => $_ } @{ $res->{accessions} || [] };
ok(!$by{pp_tm_2}->{selected} && $by{pp_tm_2}->{short} eq 'm3: no call', 'without a call it is not selected, and it says so') or diag(explain($by{pp_tm_2}));

# the entry of the catalogue is not used for the other allele
$run = $post->('/ajax/polyploid/run', { %p, mas => $mas->(['m1', 'REF', 1, 'required']) });
foreach (1 .. 40) { last if $get->("/ajax/polyploid/status?run_id=$run->{run_id}")->{state} =~ /^(finished|failed)$/; sleep 1; }
$res = $get->("/ajax/polyploid/results?run_id=$run->{run_id}")->{results} || {};
ok(@{ $res->{markers} || [] } && !defined $res->{markers}->[0]->{trait_marker_id}, 'm1=REF is not the marker of the catalogue') or diag($mech->content);

# ------------------------------------------------------------------ saved sets
my $sets = sub { my $u = shift // "?protocol_id=$pr"; return { map { $_->{name} => $_ } @{ $get->("/ajax/polyploid/marker_sets$u")->{sets} || [] } } };
my $keep = sub { my ($name, $rules, %o) = @_; return $post->('/ajax/polyploid/save_marker_set', { name => $name, protocol_id => $pr, rules => encode_json($mas->(@$rules)->{markers}), %o }, 1) };
my $s1 = $keep->('PVY set', [ ['m1', 'ALT', 2, 'required'], ['m3', 'ALT', 1, 'preferred'] ], is_default => 1);
ok($s1->{trait_marker_set_id}, 'set saved') or diag(explain($s1));
my $x = $sets->()->{'PVY set'};
ok($x->{is_default} && $x->{mine} && !$x->{is_public}, 'my default, not shared');
is(join(' ', map { "$_->{marker} $_->{wanted} $_->{copies} $_->{rule}" } @{ $x->{rules} }), 'm1 ALT 2 required m3 ALT 1 preferred', 'its copies and rules');
is($x->{rules}->[1]->{trait_marker_id}, $r3->{trait_marker_id}, 'm3 is kept as the marker of the catalogue');
# another protocol, where that marker has another name and the other allele is the wanted one
my $pr2 = $ins->('nd_protocol', name => 'pp_tm_other', type_id => $gexp);
$ins->('nd_protocolprop', nd_protocol_id => $pr2, type_id => $cv->('protocol_property', 'vcf_map_details_markers'), value => encode_json({ other3 => { name => 'other3', ref => 'T', alt => 'A' } }));
$post->('/ajax/polyploid/link_trait_marker', { trait_marker_id => $r3->{trait_marker_id}, protocol_id => $pr2, marker_name => 'other3', wanted => 'REF' }, 1);
$x = $sets->("?protocol_id=$pr2")->{'PVY set'};
is("$x->{rules}->[1]->{marker} $x->{rules}->[1]->{wanted}", 'other3 REF', 'there it takes the name and the allele of that protocol');
ok($x->{rules}->[0]->{missing} && !$x->{rules}->[1]->{missing}, 'and m1 is reported as missing');
$keep->('Second', [ ['m1', 'ALT', 1, 'required'] ], is_default => 1, is_public => 1);
$x = $sets->();
ok($x->{Second}->{is_default} && !$x->{'PVY set'}->{is_default}, 'one default only');
$keep->('pvy SET', [ ['m2', 'REF', 1, 'required'] ]);
is(scalar(keys %{ $sets->() }), 2, 'the same name replaces the set');
like($keep->(' ', [ ['m1', 'ALT', 1, 'required'] ])->{error}, qr/name/, 'a name is needed');
like($keep->('x', [])->{error}, qr/no markers/, 'and markers');
like($keep->('x', [ ['m1', 'ALT', 9, 'required'] ])->{error}, qr/Wrong/, 'with right rules');

# ------------------------------------------------------------------ R step with phenotypes: qtl follows the trait, null does not
my $tmp = tempdir(CLEANUP => 1);
srand(3);
my (@g, @y);
foreach my $i (1 .. 120) {
    my $d = grep { rand() < 0.3 } 1 .. 4;
    my $n = grep { rand() < 0.4 } 1 .. 4;
    push @g, [ $d, $n ];
    push @y, "a$i\tT1\t" . (10 - 2 * $d + rand(2));
}
write_file("$tmp/g.txt", join("\t", qw(marker chrom pos ref alt), map { "a$_" } 1 .. 120) . "\n", join("\t", qw(qtl 1 1 A G), map { $_->[0] } @g) . "\n", join("\t", qw(null 2 1 A G), map { $_->[1] } @g) . "\n");
write_file("$tmp/p.txt", "accession\ttrial\tscore|X:1\n", map { "$_\n" } @y);
write_file("$tmp/plan.json", encode_json({ candidates => [ map { { stock_id => $_, name => "a$_" } } 1 .. 120 ] }));
write_file("$tmp/par.json", encode_json({ workflow => 'mas', ploidy => 4, traits => ['score|X:1'], mas => { markers => [ map { { marker => $_, wanted => 'ALT', copies => 1, rule => 'required' } } qw(qtl null) ] }, catalogue => { qtl => { trait_marker_id => $r1->{trait_marker_id}, gene => 'Ry' } }, inputs => {} }));
is(system("Rscript R/polyploid/mas.R --params=$tmp/par.json --plan=$tmp/plan.json --geno=$tmp/g.txt --pheno=$tmp/p.txt --out=$tmp/o > $tmp/log 2>&1"), 0, 'test of the markers') or diag(scalar read_file("$tmp/log"));
my $t = decode_json(read_file("$tmp/o.results.json"));
ok(abs($t->{tests}->[0]->{effect} + 2) < 0.3 && $t->{tests}->[0]->{p_value} < 1e-20, 'the marker of the trait: 2 less for each copy');
ok($t->{tests}->[1]->{p_value} > 0.001, 'not the other');
ok(!defined $t->{tests}->[0]->{p_adjusted} && encode_json([ $t->{warnings} ]) =~ /not corrected/, 'two markers do not describe the structure: said, not corrected');

# ------------------------------------------------------------------ rights, page, clean up
$mech->get_ok("$base/tools/polyploid", 'the page');
like($mech->content, qr/id="$_"/, "with $_") for qw(pp_cat_modal pp_k_markers pp_k_list);
$dbh->do("UPDATE phenome.trait_marker SET sp_person_id = NULL WHERE trait_marker_id = ?", undef, $r1->{trait_marker_id});
$mech->get("$base/ajax/user/logout");
$mech->post("$base/ajax/user/login", [ username => 'johndoe', password => 'secretpw' ]);
my $o = $post->('/ajax/polyploid/delete_trait_marker', { trait_marker_id => $r1->{trait_marker_id} }, 1);
ok($o->{error} && !$o->{deleted}, 'only the owner or a curator deletes') or diag(explain($o));
my $js = $sets->();
is(join(' ', keys %$js), 'Second', 'another user sees the shared set only');
ok(!$js->{Second}->{mine} && !$js->{Second}->{is_default}, 'not as their own, nor as their default');
ok($post->('/ajax/polyploid/delete_marker_set', { trait_marker_set_id => $js->{Second}->{trait_marker_set_id} }, 1)->{error}, 'and cannot delete it');
my $own = $keep->('Mine', [ ['m1', 'ALT', 1, 'required'] ]);
ok($own->{trait_marker_set_id}, 'a submitter keeps own sets');
ok($post->('/ajax/polyploid/delete_marker_set', { trait_marker_set_id => $own->{trait_marker_set_id} }, 1)->{deleted}, 'and deletes them');
# the account of johndoe with each role
my ($john) = $dbh->selectrow_array("SELECT sp_person_id FROM sgn_people.sp_person WHERE username = 'johndoe'");
my $roles = $dbh->selectall_arrayref("SELECT sp_person_role_id, sp_role_id FROM sgn_people.sp_person_roles WHERE sp_person_id = ?", undef, $john);
foreach my $x ([ 'user', 0 ], [ 'sequencer', 0 ], [ 'submitter', 0 ], [ 'breeder', 1 ], [ 'curator', 1 ]) {
    my ($rid) = $dbh->selectrow_array("SELECT sp_role_id FROM sgn_people.sp_roles WHERE name = ?", undef, $x->[0]);
    ok($rid, "role $x->[0]") or next;
    $dbh->do("DELETE FROM sgn_people.sp_person_roles WHERE sp_person_id = ?", undef, $john);
    $dbh->do("INSERT INTO sgn_people.sp_person_roles (sp_person_id, sp_role_id) VALUES (?, ?)", undef, $john, $rid);
    my $u = $send->('good.csv');
    is(($u->{error} // '') =~ /role breeder or curator/ ? 0 : $u->{new} ? 1 : -1, $x->[1], "$x->[0]: " . ($x->[1] ? 'can load' : 'cannot load')) or diag(explain($u));
    is($get->('/ajax/polyploid/trait_markers')->{can_add} ? 1 : 0, $x->[1], 'and the page knows');
    like($post->('/ajax/polyploid/save_trait_marker', { %new, name => 'no' }, 1)->{error}, qr/role breeder or curator/, 'nor add one by hand') if !$x->[1];
}
$dbh->do("DELETE FROM sgn_people.sp_person_roles WHERE sp_person_id = ?", undef, $john);
# with their ids: Roles.t deletes one by its id
$dbh->do("INSERT INTO sgn_people.sp_person_roles (sp_person_id, sp_person_role_id, sp_role_id) VALUES (?, ?, ?)", undef, $john, @$_) for @$roles;
$mech->get("$base/ajax/user/logout");
$mech->post("$base/ajax/user/login", [ username => 'janedoe', password => 'secretpw' ]);
ok($post->('/ajax/polyploid/delete_trait_marker', { trait_marker_id => $_->{trait_marker_id} }, 1)->{deleted}, 'deleted') for ($r1, $r2, $r3, $r4);

$post->('/ajax/polyploid/delete_marker_set', { trait_marker_set_id => $_->{trait_marker_set_id} }, 1) for values %{ $sets->() };
$dbh->do("DELETE FROM nd_protocol WHERE nd_protocol_id = ?", undef, $pr2);
$dbh->do("DELETE FROM genotype WHERE genotype_id > ?", undef, $max{genotype});
$dbh->do("DELETE FROM nd_experiment WHERE nd_experiment_id > ?", undef, $max{nd_experiment});
$dbh->do("DELETE FROM nd_protocol WHERE nd_protocol_id = ?", undef, $pr);
$dbh->do("DELETE FROM sgn_people.list_item WHERE list_id = ?", undef, $list);
$dbh->do("DELETE FROM sgn_people.list WHERE list_id = ?", undef, $list);
$dbh->do("DELETE FROM stock WHERE uniquename LIKE 'pp\\_tm\\_%'");
$dbh->do("SELECT setval(pg_get_serial_sequence('$_->[0]', '$_->[1]'), $max{$_->[0]})") for grep { $max{ $_->[0] } } @tables;
$dbh->commit() if !$dbh->{AutoCommit};
$f->clean_up_db();

done_testing();
