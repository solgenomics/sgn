use strict;
use warnings;

# Issue #6544, the heritability R scripts:
# - an apostrophe or a '#' in a text column (a trial description) must not
#   change which plots h2_blup_rscript.R reads;
# - its missing-data and number checks look at the chosen trait, and a trait
#   that cannot be fitted does not stop the others;
# - h2_rscript.R does not need na.tools, and a text trait column before or
#   between numeric traits does not drop the numeric traits.

use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use File::Slurp qw(read_file write_file);
use IPC::Run qw(run);

my ($rscript) = grep { -x $_ } map { File::Spec->catfile($_, 'Rscript') } File::Spec->path;
plan skip_all => 'Rscript is not installed' unless $rscript;
my $directory = tempdir('HeritabilityDescriptionXXXXXX', TMPDIR => 1, CLEANUP => 1);

# One RCBD trial: 8 accessions, 3 replicates (= blocks), replicate 2 higher.
my @noise = (0.4, -0.3, 0.1, -0.2, 0.3, -0.1, 0.2, -0.4, 0.0, 0.3, -0.2, 0.1,
    -0.3, 0.2, 0.4, -0.1, 0.0, -0.4, 0.1, 0.3, -0.2, 0.2, -0.3, 0.1);
my @plots;
my $n = 0;
for my $rep (1 .. 3) {
    for my $accession (1 .. 8) {
        push @plots, {
            accession => "G$accession",
            rep       => $rep,
            value     => 20 + 1.5 * $accession + ($rep == 2 ? 6 : 0) + $noise[$n],
            plot      => $n,
        };
        $n++;
    }
}

sub run_blup {
    my ($name, $header, $rows, $trait) = @_;
    my $pheno = "$directory/$name.txt";
    my %out = map { $_ => "$directory/${name}_$_" } qw(h2.json h2.csv error.txt);
    write_file($pheno, join("\n", join("\t", @$header), map { join("\t", @$_) } @$rows) . "\n");
    my ($stdout, $stderr);
    my $ok = run([$rscript, 'R/heritability/h2_blup_rscript.R', $pheno, $trait, @out{qw(h2.json h2.csv error.txt)}],
        '<', \undef, '>', \$stdout, '2>', \$stderr);
    return {
        ok     => $ok,
        stderr => $stderr,
        csv    => (-e $out{'h2.csv'} ? scalar(read_file($out{'h2.csv'})) : ''),
        error  => (-e $out{'error.txt'} ? scalar(read_file($out{'error.txt'})) : ''),
    };
}

subtest 'an apostrophe or a # in a description does not change the result' => sub {
    my @header = (qw(studyYear studyDbId studyDescription locationName germplasmName blockNumber replicate notes),
        'fresh root weight|CO_334:0000012');
    my $rows = sub {
        my ($description, $note) = @_;
        [ map { [2025, 1, $description, 'test_location', $_->{accession}, $_->{rep}, $_->{rep},
                 ($_->{plot} % 5 == 0 ? $note : ''), $_->{value}] } @plots ];
    };
    my $plain = run_blup('plain', \@header, $rows->('An RCBD trial', 'ok'), 'fresh.root.weight');
    ok($plain->{ok}, 'the script completes') or diag($plain->{stderr});
    like($plain->{csv}, qr/"fresh root weight"/, 'the trait has a result') or diag($plain->{stderr});

    my $quoted = run_blup('quoted', \@header,
        $rows->("An RCBD trial, planted after the farmer's maize", "plot #3's border"), 'fresh.root.weight');
    ok($quoted->{ok}, 'the script completes with the apostrophe') or diag($quoted->{stderr});
    is($quoted->{csv}, $plain->{csv}, 'the same heritability, variances and row as without it');
};

subtest 'the checks look at the chosen trait; one trait that fails does not stop the others' => sub {
    my @header = (qw(studyYear studyDbId locationName germplasmName blockNumber replicate),
        'empty trait|CO_334:0000001', 'fresh root weight|CO_334:0000012');
    my @rows = map { [2025, 1, 'test_location', $_->{accession}, $_->{rep}, $_->{rep},
        ($_->{plot} < 2 ? 5 + $_->{plot} : 'NA'), $_->{value}] } @plots;
    my $result = run_blup('chosen', \@header, \@rows, 'fresh.root.weight');
    unlike($result->{error}, qr/60% of missing data/, 'no missing-data warning for the complete chosen trait')
        or diag($result->{error});
    like($result->{csv}, qr/"fresh root weight",/, 'the chosen trait has a row') or diag($result->{stderr}, $result->{error});

    my $empty = run_blup('chosen_empty', \@header, \@rows, 'empty.trait');
    like($empty->{error}, qr/60% of missing data/, 'the warning when the chosen trait is mostly empty');
};

subtest 'h2_rscript.R' => sub {
    unlike(scalar(read_file('R/heritability/h2_rscript.R')), qr/library\(na\.tools\)/, 'does not load na.tools');
    my @packages = qw(ltm rjson data.table phenoAnalysis dplyr lmerTest tibble);
    my $check = 'quit(status = !all(sapply(c(' . join(',', map { "'$_'" } @packages) . '), requireNamespace, quietly = TRUE)))';
    plan skip_all => 'the R packages of h2_rscript.R are not installed'
        unless run([$rscript, '-e', $check], '<', \undef, '>', \my $out, '2>', \my $err);

    my $pheno = "$directory/phenotype_data_h2.txt";
    my $metadata = "$directory/h2_metadata.txt";
    my $table = "$directory/h2_coefficients_table.txt";
    my $json = "$directory/h2_coefficients_json.txt";
    my $inputs = "$directory/h2_input_files.txt";
    my $outputs = "$directory/h2_output_files.txt";
    # a text trait before and one between the numeric traits
    write_file($pheno, join("\n",
        join("\t", qw(studyYear locationName germplasmName blockNumber replicate text_first trait_a text_between trait_b)),
        map { join("\t", 2025, 'test_location', $_->{accession}, $_->{rep}, $_->{rep}, 'good',
            $_->{value}, ($_->{plot} % 2 ? 'yes' : 'no'), 2 * $_->{value} + $noise[($_->{plot} + 5) % @noise]) } @plots) . "\n");
    write_file($metadata, join("\n", qw(studyYear locationName germplasmName blockNumber replicate)) . "\n");
    write_file($inputs, "$pheno\n$metadata\n");
    write_file($outputs, "$table\n$json\n");
    my ($stdout, $stderr);
    ok(run([$rscript, 'R/heritability/h2_rscript.R', $inputs, $outputs], '<', \undef, '>', \$stdout, '2>', \$stderr),
        'the script completes') or diag($stderr);
    my @lines = -e $table ? split(/\n/, read_file($table)) : ();
    my %traits = map { (split /\t/)[0] => 1 } @lines[1 .. $#lines];
    ok($traits{trait_a}, 'the first numeric trait has a result') or diag($stderr);
    ok($traits{trait_b}, 'the numeric trait after a text trait has a result') or diag($stderr);
    ok(!$traits{text_first} && !$traits{text_between}, 'the text traits have none');
};

done_testing();
