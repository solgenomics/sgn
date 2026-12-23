use strict;
use warnings;

# R/environment_stratification.R fitted one lm() with a column for every
# environment x accession pair for the ANOVA table, and again for every pair
# of environments and every grouping step, so a dataset with many
# environments did not finish. Every model term from environment:accession_name
# on is nested in the environment, so the error sums of squares are now summed
# from one small fit per environment.
# 1. 18 environments of 400 accessions finish within 120 seconds (master
#    takes several minutes).
# 2. The ANOVA table and the error mean square of a group are the numbers of
#    the single lm(), on an alpha-lattice with missing plots and accessions.

use Test::More;
use File::Temp qw(tempdir);
use File::Spec;
use File::Slurp qw(read_file write_file);
use JSON::XS qw(decode_json);
use IPC::Run qw(run timeout);

my ($rscript) = grep { -x $_ } map { File::Spec->catfile($_, 'Rscript') } File::Spec->path;
plan skip_all => 'Rscript is not installed' unless $rscript;
my $directory = tempdir('EnvironmentStratificationXXXXXX', TMPDIR => 1, CLEANUP => 1);

# A dataset download: environments in three clusters of genotype x environment
# interaction; RCBD blocks are the replicates, other designs split each
# replicate into blocks of five plots. Plots in @missing
# (environment, accession, replicate) are left out.
my $seed = 12345;
sub noise { $seed = (1103515245 * $seed + 12345) % 2147483648; return $seed / 2147483648 - 0.5 }
sub write_dataset {
    my ($file, $environments, $accessions, $replicates, $design, @missing) = @_;
    my %missing = map { join(',', @$_) => 1 } @missing;
    my @accession_effect = map { 4 * noise() } 1 .. $accessions;
    my @interaction = map { [ map { 3 * noise() } 1 .. 3 ] } 1 .. $accessions;
    my @rows = (join("\t", qw(studyYear studyName studyDesign locationName germplasmName replicate blockNumber rowNumber colNumber), 'yield|CO_000:0000001'));
    for my $e (1 .. $environments) {
        my $environment_effect = 50 + 20 * noise();
        for my $r (1 .. $replicates) {
            my $replicate_effect = 2 * noise();
            for my $a (1 .. $accessions) {
                next if $missing{"$e,$a,$r"} || $missing{"$e,$a,*"};
                my $block = $design eq 'RCBD' ? $r : ($r - 1) * int(($accessions + 4) / 5) + int(($a - 1) / 5) + 1;
                my $y = $environment_effect + $replicate_effect + $accession_effect[$a - 1] + $interaction[$a - 1][$e % 3] + noise();
                push @rows, join("\t", 2025, "trial_$e", $design, "location_$e", "accession_$a", $r, $block, $a, $r, sprintf('%.3f', $y));
            }
        }
    }
    write_file($file, join("\n", @rows) . "\n");
}

sub run_script {
    my ($pheno, $name, $seconds) = @_;
    my @out = map { "$directory/${name}_$_" } qw(pairwise.json group_summary.json group_membership.json ungrouped.json summary.json anova.json message.txt);
    my ($stdout, $stderr) = ('', '');
    my $finished = eval {
        run([$rscript, 'R/environment_stratification.R', $pheno, 'yield', '0.05', @out], '<', \undef, '>', \$stdout, '2>', \$stderr, timeout($seconds));
        1;
    };
    return ($finished, -e $out[6] ? read_file($out[6]) : $stderr, @out);
}

subtest 'many environments finish' => sub {
    my $pheno = "$directory/many.txt";
    write_dataset($pheno, 18, 400, 2, 'RCBD');
    my ($finished, $message, @out) = run_script($pheno, 'many', 120);
    ok($finished, 'the script finishes within 120 seconds');
    like($message, qr/^Environment stratification finished/, 'the analysis finishes') or diag($message);
    is(decode_json(read_file($out[4]))->[0]->{n_environments}, 18, 'all environments are analysed') if $finished;
};

subtest 'the numbers are those of the single lm()' => sub {
    my $pheno = "$directory/alpha.txt";
    write_dataset($pheno, 4, 12, 2, 'Alpha', [1, 3, 1], [2, 5, 2], [3, 7, '*'], [4, 2, 1], [4, 11, 2]);
    my $check = <<'R';
args <- commandArgs(trailingOnly = TRUE)
suppressPackageStartupMessages(library(dplyr))
for (e in parse(args[1])) {
  if (is.call(e) && identical(e[[1]], as.name("<-")) && is.call(e[[3]]) && identical(e[[3]][[1]], as.name("function"))) eval(e, globalenv())
}
p <- read.delim(args[2], check.names = FALSE, stringsAsFactors = FALSE)
df <- data.frame(environment = p$studyName, study_design = p$studyDesign, accession_name = p$germplasmName,
  rep_number = as.character(p$replicate), block_number = as.character(p$blockNumber), row_number = "1", col_number = "1",
  phenotype = p[["yield|CO_000:0000001"]], stringsAsFactors = FALSE)
rel <- function(a, b) max(abs(a - b) / pmax(abs(a), abs(b)), na.rm = TRUE)
d <- prepare_design_factors(df)
reference <- as.data.frame(anova(lm(detect_design(d)$formula, data = d)))
got <- calculate_anova(df)
stopifnot(identical(got$term, rownames(reference)), all(got$df == reference$Df))
cat("anova", rel(got$sum_sq, reference$`Sum Sq`), rel(got$p_value, reference$`Pr(>F)`), "\n")
envs <- c("trial_1", "trial_3", "trial_4")
genotypes <- lin_ss_ge(df, envs)$common_genotypes
d <- prepare_design_factors(df[df$environment %in% envs & df$accession_name %in% genotypes, ])
fit <- lm(detect_design(d)$formula, data = d)
got <- lin_error_mse(df, envs, genotypes)
stopifnot(got$df_error == df.residual(fit))
cat("mse", rel(got$mse, sum(residuals(fit)^2) / df.residual(fit)), "\n")
R
    write_file("$directory/check.R", $check);
    my ($stdout, $stderr) = ('', '');
    run([$rscript, "$directory/check.R", 'R/environment_stratification.R', $pheno], '<', \undef, '>', \$stdout, '2>', \$stderr);
    my %difference = map { /^(anova|mse) (.*)$/ ? ($1 => [split(' ', $2)]) : () } split(/\n/, $stdout);
    ok($difference{anova} && $difference{anova}[0] < 1e-9 && $difference{anova}[1] < 1e-9, 'the ANOVA table is the same')
        or diag("$stdout$stderr");
    ok($difference{mse} && $difference{mse}[0] < 1e-9, 'the error mean square is the same') or diag("$stdout$stderr");
};

done_testing();
