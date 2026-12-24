use strict;
use warnings;

# Issue #6542: the stability script takes one location in one year as an
# environment, keeps running when some plots have no value, returns a GGE
# result for GGE, and reports why a dataset cannot be analyzed.

use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use File::Slurp qw(read_file write_file);
use IPC::Run qw(run);
use JSON;
use List::Util qw(sum max);

my ($rscript) = grep { -x $_ } map { File::Spec->catfile($_, 'Rscript') } File::Spec->path;
plan skip_all => 'Rscript is not installed' unless $rscript;
my $directory = tempdir('StabilityXXXXXX', TMPDIR => 1, CLEANUP => 1);

my @environments = (['test-location (A)', 2024], ['test-location (A)', 2025], ['second place', 2025], ['third', 2025]);

# value of an accession in an environment: accession effect, environment effect, interaction
sub cell { my ($g, $e) = @_; return 20 + 2 * $g + 5 * $e + (($g * ($e + 2)) % 5); }

# plots as [accession number, environment number, replicate, value]
sub plots {
    my ($n_env, $n_rep) = @_;
    my @plots;
    for my $e (0 .. $n_env - 1) {
        for my $g (1 .. 8) {
            push @plots, map { [$g, $e, $_, cell($g, $e) + (($g + $e + $_) % 3 - 1) * 0.3] } 1 .. $n_rep;
        }
    }
    return @plots;
}

my $n_run = 0;
our $trait = 'fresh.root.weight';
sub analyze {
    my ($method, $imputation, $plots, @extra) = @_;
    my $base = "$directory/run".(++$n_run);
    write_file("$base.txt", join("\n",
        join("\t", qw(studyYear locationName germplasmName replicate entryType), 'fresh root weight|CO_334:0000012'),
        (map { join("\t", @{$environments[$_->[1]]}[1, 0], "acc $_->[0]", $_->[2], 'test', $_->[3]) } @$plots),
        (map { join("\t", @$_) } @extra))."\n");
    my ($stdout, $stderr);
    my $ok = run([$rscript, 'R/stability/ammi_script.R', "$base.txt", $trait, $imputation, $method,
        map { "$base.$_" } qw(result graph message summary)], '<', \undef, '>', \$stdout, '2>', \$stderr);
    ok($ok, "$method script completes") or diag($stderr);
    my %out = (message => -e "$base.message" ? read_file("$base.message") : '');
    for my $name (qw(result graph)) {
        # the files hold JSON text as a JSON string, as the page reads them
        $out{$name} = decode_json(decode_json(read_file("$base.$name"))->[0]) if -s "$base.$name";
    }
    return \%out;
}

sub names { my ($rows, $key) = @_; my %seen = map { $_->{$key} => 1 } @$rows; return [sort keys %seen]; }

my @names = sort map { join(' ', @$_) } @environments;

for my $method (qw(ammi gge)) {
    subtest "$method: each year of a location is an environment" => sub {
        my $out = analyze($method, 'imput_no', [plots(4, 3)], ([2025, 'third', 'Filler', 1, 'test', 99]) x 1);
        is($out->{message}, '', 'no message');
        is_deeply(names($out->{result}, 'location'), \@names, 'four environments');
        is(scalar(@{$out->{result}}), 32, 'one row per accession and environment, without the filler');
        my %mean = map { ("$_->{Accession}/$_->{location}" => $_->{means}) } @{$out->{result}};
        cmp_ok(abs($mean{'acc 5/test-location (A) 2024'} - cell(5, 0)), '<', 0.01, 'mean of 2024');
        cmp_ok(abs($mean{'acc 5/test-location (A) 2025'} - cell(5, 1)), '<', 0.01, 'mean of 2025');
    };

    subtest "$method: plots without a value" => sub {
        my @plots = plots(4, 3);
        $_->[3] = '' for @plots[0, 40];
        my $out = analyze($method, 'imput_no', \@plots);
        is($out->{message}, '', 'no message');
        is(scalar(@{$out->{result}}), 32, 'all accessions and environments have a result');
        # acc 1 in environment 0 keeps its replicates 2 and 3
        my ($row) = grep { $_->{Accession} eq 'acc 1' && $_->{location} eq 'test-location (A) 2024' } @{$out->{result}};
        cmp_ok(abs($row->{means} - ($plots[1][3] + $plots[2][3]) / 2), '<', 0.001, 'the mean comes from the other plots');
    };

    subtest "$method: accession without any value in an environment" => sub {
        my @plots = plots(4, 3);
        $_->[3] = '' for @plots[0 .. 2];
        my $out = analyze($method, 'imput_no', \@plots);
        ok(!$out->{result}, 'no result without imputation');
        like($out->{message}, qr/acc 1 in test-location \(A\) 2024\./, 'the message names it');
        $out = analyze($method, 'imput_yes', \@plots);
        is($out->{message}, '', 'no message with imputation');
        is_deeply(names($out->{result} || [], 'location'), \@names, 'imputation keeps the environment names');
    };

    subtest "$method: fewer than three environments" => sub {
        for my $n (1, 2) {
            my $out = analyze($method, 'imput_no', [plots($n, 3)]);
            ok(!$out->{result}, "no result with $n");
            like($out->{message}, qr/at least 3 environments.*has $n\./, "message with $n");
        }
    };
}

subtest 'GGE result' => sub {
    my $out = analyze('gge', 'imput_no', [plots(4, 3)]);
    my %score = map { $_->{Accession} => $_ } @{$out->{result}};
    is(scalar(keys %score), 8, 'scores of all accessions');
    is_deeply([sort { $a <=> $b } map { $_->{genotypeRank} } values %score], [1 .. 8], 'ranks');

    # the two components rebuild the variation they explain of the means centered by environment
    my %by_env;
    push @{$by_env{$_->{location}}}, $_ for @{$out->{result}};
    my $total = 0;
    for my $rows (values %by_env) {
        my $mean = sum(map { $_->{means} } @$rows) / @$rows;
        $total += ($_->{means} - $mean) ** 2 for @$rows;
    }
    my ($first) = @{$out->{graph}};
    for my $pc (1, 2) {
        my $ss = sum(map { $_->{"PC$pc"} ** 2 } values %score);
        cmp_ok(abs(100 * $ss / $total - $first->{"explained$pc"}), '<', 0.05, "variation explained by PC$pc");
    }
    is(scalar(grep { $_->{type} eq 'environment' } @{$out->{graph}}), 4, 'environments in the biplot');
    is(scalar(grep { $_->{type} eq 'accession' } @{$out->{graph}}), 8, 'accessions in the biplot');
};

subtest 'trait with its ontology id' => sub {
    local $trait = 'fresh.root.weight|CO_334:0000012';
    my $out = analyze('ammi', 'imput_no', [plots(4, 3)]);
    is(scalar(@{$out->{result} || []}), 32, 'result');
};

subtest 'one replicate' => sub {
    my @single = plots(4, 1);
    my $out = analyze('ammi', 'imput_no', \@single);
    like($out->{message}, qr/one replicate/, 'AMMI says that there is no error term');
    is(scalar(@{$out->{result}}), 32, 'AMMI result');
    my $total = sum(map { $_->{Effect} } @{$out->{result}});
    cmp_ok(abs($total), '<', 0.01, 'interaction effects sum to zero');
    $out = analyze('gge', 'imput_no', \@single);
    ok(!$out->{result}, 'no GGE result');
    like($out->{message}, qr/replication must be greater than 1/, 'GGE message');
};

done_testing();
