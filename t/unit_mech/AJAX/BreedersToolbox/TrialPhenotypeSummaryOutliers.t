
# Values marked as outliers (phenotypeprop 'phenotype_outlier') must be left
# out of the trial page summary table and trait histogram when asked
# (exclude_outliers=1), and counted when not (exclude_outliers=0). Without the
# parameter, the exclude_phenotype_outliers config value decides.

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use JSON::XS;
use SGN::Model::Cvterm;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $dbh = $schema->storage->dbh();

my $mech = Test::WWW::Mechanize->new;
$mech->post_ok('http://localhost:3010/brapi/v1/token', [ "username"=> "janedoe", "password"=> "secretpw", "grant_type"=> "password" ], "login post");

my $trial_id = $schema->resultset('Project::Project')->find({name=>'Kasese solgs trial'})->project_id();
my $trait_id = $schema->resultset('Cv::Cvterm')->search({ name => 'dry matter content percentage' })->first->cvterm_id();
my $outlier_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'phenotype_outlier', 'phenotype_property')->cvterm_id();

# the largest dry matter value of the trial's plots becomes the outlier
my ($outlier_phenotype_id, $outlier_value) = $dbh->selectrow_array(
    "SELECT phenotype.phenotype_id, phenotype.value
     FROM phenotype
     JOIN nd_experiment_phenotype USING(phenotype_id)
     JOIN nd_experiment_project USING(nd_experiment_id)
     WHERE nd_experiment_project.project_id = ? AND phenotype.cvalue_id = ?
     AND phenotype.value ~ '^-?[0-9]+([,.][0-9]+)?\$'
     ORDER BY phenotype.value::real DESC LIMIT 1", undef, $trial_id, $trait_id);
ok($outlier_phenotype_id, "found the largest dry matter value ($outlier_value)");

sub summary_row {
    my $params = shift;
    my $trait_col = $params =~ m/group_by_accession=1/ ? 1 : 0;
    $mech->get_ok("http://localhost:3010/ajax/breeders/trial/$trial_id/phenotypes?display=plots$params", "summary table $params");
    my $response = decode_json $mech->content;
    my ($row) = grep { $_->[$trait_col] =~ m{/cvterm/$trait_id/view} } @{$response->{data}};
    return $row; # [(accession,) trait, mean, min, max, sd, cv, count, % missing, histogram]
}

sub histogram_values {
    my $params = shift;
    $mech->post_ok("http://localhost:3010/ajax/breeders/trial/$trial_id/trait_phenotypes?trait=$trait_id&display=plot$params", "trait histogram $params");
    my $response = decode_json $mech->content;
    my @matrix = @{$response->{data}};
    my $header = shift @matrix;
    my ($col) = grep { $header->[$_] =~ m/^dry matter content percentage/ } 0..$#$header;
    return [ grep { defined($_) && $_ ne '' } map { $_->[$col] } @matrix ];
}

my $before = summary_row('&exclude_outliers=1');
my $before_hist = histogram_values('&exclude_outliers=1');

$dbh->do("INSERT INTO phenotypeprop (phenotype_id, type_id, value) VALUES (?, ?, ?)", undef, $outlier_phenotype_id, $outlier_type_id, $outlier_value);

my $with = summary_row('&exclude_outliers=0');
my $without = summary_row('&exclude_outliers=1');

is($with->[6], $before->[6], "outliers counted with exclude_outliers=0");
is($with->[3], $before->[3], "max includes the outlier with exclude_outliers=0");
is($without->[6], $before->[6] - 1, "outlier left out of the count with exclude_outliers=1");
cmp_ok($without->[3], '<=', $with->[3], "outlier not raising the max with exclude_outliers=1");
isnt($without->[1], $with->[1], "outlier left out of the mean with exclude_outliers=1");

my $grouped_with = summary_row('&group_by_accession=1&exclude_outliers=0');
my $grouped_without = summary_row('&group_by_accession=1&exclude_outliers=1');
ok($grouped_with && $grouped_without, "grouped summary still answers with either setting");

my $hist_with = histogram_values('&exclude_outliers=0');
my $hist_without = histogram_values('&exclude_outliers=1');
is(scalar(@$hist_with), scalar(@$before_hist), "histogram keeps the outlier with exclude_outliers=0");
is(scalar(@$hist_without), scalar(@$before_hist) - 1, "histogram leaves the outlier out with exclude_outliers=1");

# without the parameter, the config value decides
my $config_excludes = $f->config->{exclude_phenotype_outliers} ? 1 : 0;
my $default = summary_row('');
is_deeply($default, $config_excludes ? $without : $with, "no parameter follows exclude_phenotype_outliers ($config_excludes)");
my $hist_default = histogram_values('');
is(scalar(@$hist_default), scalar(@{ $config_excludes ? $hist_without : $hist_with }), "histogram without the parameter follows the config");

$dbh->do("DELETE FROM phenotypeprop WHERE phenotype_id = ? AND type_id = ?", undef, $outlier_phenotype_id, $outlier_type_id);

$f->clean_up_db();

done_testing();
