
# Issue #6551: the phenotype summary table and the trait plot of the trial page
# leave out values marked as outliers (phenotypeprop 'phenotype_outlier') when
# the site excludes them (exclude_phenotype_outliers in sgn.conf), like
# downloads and the analysis tools do. The page sends no parameter, so it
# follows the configuration; the tests use exclude_outliers=0/1 to check both
# cases, as they cannot change the configuration of the test server.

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
my $base = 'http://localhost:3010';

my $mech = Test::WWW::Mechanize->new;
$mech->post_ok("$base/brapi/v1/token", [ username => 'janedoe', password => 'secretpw', grant_type => 'password' ], 'login');

my $trial_id = $schema->resultset('Project::Project')->find({ name => 'Kasese solgs trial' })->project_id();
my $trait_id = $schema->resultset('Cv::Cvterm')->search({ name => 'dry matter content percentage' })->first->cvterm_id();
my $outlier_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'phenotype_outlier', 'phenotype_property')->cvterm_id();

# the largest dry matter value of the trial becomes the outlier
my ($outlier_id, $outlier_value) = $dbh->selectrow_array(
    "SELECT phenotype.phenotype_id, phenotype.value
     FROM phenotype
     JOIN nd_experiment_phenotype USING(phenotype_id)
     JOIN nd_experiment_project USING(nd_experiment_id)
     WHERE nd_experiment_project.project_id = ? AND phenotype.cvalue_id = ?
     AND phenotype.value ~ '^-?[0-9]+([,.][0-9]+)?\$'
     ORDER BY phenotype.value::real DESC LIMIT 1", undef, $trial_id, $trait_id);
ok($outlier_id, "largest dry matter value of the trial ($outlier_value)");

my $marked = 0;
END {
    local $?;
    $dbh->do('DELETE FROM phenotypeprop WHERE phenotype_id = ? AND type_id = ?', undef, $outlier_id, $outlier_type_id) if $marked;
    $f->clean_up_db() if $f;
}

# the summary rows of the trait: [(accession,) trait, mean, min, max, sd, cv, count, % missing, histogram]
sub summary_rows {
    my $params = shift;
    my $trait_col = $params =~ m/group_by_accession=1/ ? 1 : 0;
    $mech->get_ok("$base/ajax/breeders/trial/$trial_id/phenotypes?display=plots$params", "summary table $params");
    return [ grep { $_->[$trait_col] =~ m{/cvterm/$trait_id/view} } @{ decode_json($mech->content)->{data} } ];
}
sub summary_row { return summary_rows(@_)->[0] }

# the trait's values in the trait plot
sub plot_values {
    my $params = shift;
    $mech->post_ok("$base/ajax/breeders/trial/$trial_id/trait_phenotypes?trait=$trait_id&display=plot$params", "trait plot $params");
    my @matrix = @{ decode_json($mech->content)->{data} };
    my $header = shift @matrix;
    my ($col) = grep { $header->[$_] =~ m/^dry matter content percentage/ } 0 .. $#$header;
    return [ grep { defined($_) && $_ ne '' } map { $_->[$col] } @matrix ];
}

my $before = summary_row('&exclude_outliers=1');
my $before_plot = plot_values('&exclude_outliers=1');

$dbh->do('INSERT INTO phenotypeprop (phenotype_id, type_id, value) VALUES (?, ?, ?)', undef, $outlier_id, $outlier_type_id, $outlier_value);
$marked = 1;

# excluded
my $without = summary_row('&exclude_outliers=1');
is($without->[6], $before->[6] - 1, 'outlier left out of the count');
cmp_ok($without->[3], '<', $outlier_value, 'outlier not in the maximum');
isnt($without->[1], $before->[1], 'outlier left out of the mean');
my $plot_without = plot_values('&exclude_outliers=1');
is(scalar(@$plot_without), scalar(@$before_plot) - 1, 'outlier left out of the trait plot');

# counted
my $with = summary_row('&exclude_outliers=0');
is($with->[6], $before->[6], 'outlier counted when outliers are not excluded');
is($with->[1], $before->[1], 'same mean as before marking when outliers are not excluded');
is(scalar(@{ plot_values('&exclude_outliers=0') }), scalar(@$before_plot), 'outlier in the trait plot when outliers are not excluded');

# grouped by accession: the outlier's accession loses one value
my $count = sub { my $t = 0; $t += $_->[7] for @{ $_[0] }; $t };
my $grouped_with = summary_rows('&group_by_accession=1&exclude_outliers=0');
my $grouped_without = summary_rows('&group_by_accession=1&exclude_outliers=1');
ok(scalar(@$grouped_with), 'grouped by accession: rows for the trait');
is($count->($grouped_without), $count->($grouped_with) - 1, 'grouped by accession: one value fewer in all');

# the page itself sends no parameter: the configuration decides
my $config_excludes = $f->config->{exclude_phenotype_outliers} ? 1 : 0;
is_deeply(summary_row(''), $config_excludes ? $without : $with, "summary without parameter follows exclude_phenotype_outliers ($config_excludes)");
is(scalar(@{ plot_values('') }), scalar(@{ $config_excludes ? $plot_without : $before_plot }), 'trait plot without parameter follows the configuration');

done_testing();
