
=head1 NAME

t/unit_mech/Controller/AnalysisTrialPage.t - a saved analysis opened as a trial leads to its analysis page

=head1 DESCRIPTION

/breeders/trial/<id> and /breeders/trial/view_by_name/<name> of an analysis
redirect to /analyses/<id>. Both addresses still show the page of a trial.

=cut

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use JSON;
use SGN::Model::Cvterm;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $server = 'http://localhost:3010';
my $name = "analysis_trial_page_test_$$";

# The smallest project that the site treats as a saved analysis.
my $project = $schema->resultset('Project::Project')->create({ name => $name, description => 'test analysis' });
my $project_id = $project->project_id;
my $location = $schema->resultset('NaturalDiversity::NdGeolocation')->search({}, { order_by => 'nd_geolocation_id', rows => 1 })->single;
my $analysis_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'analysis_experiment', 'experiment_type')->cvterm_id;
my $location_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'project location', 'project_property')->cvterm_id;
$project->create_related('projectprops', { type_id => $analysis_type_id, value => 1 });
$project->create_related('projectprops', { type_id => $location_type_id, value => $location->nd_geolocation_id });
my $experiment = $schema->resultset('NaturalDiversity::NdExperiment')->create({
    nd_geolocation_id => $location->nd_geolocation_id,
    type_id => $analysis_type_id,
});
$experiment->create_related('nd_experiment_projects', { project_id => $project_id });

my $mech = Test::WWW::Mechanize->new(autocheck => 0);
$mech->post("$server/ajax/user/login", { username => 'janedoe', password => 'secretpw' });
my $login = eval { decode_json($mech->content) } || {};
ok($mech->status == 200 && !$login->{error}, 'fixture user signs in');

$mech->requests_redirectable([]);
foreach my $path ("/breeders/trial/$project_id", "/breeders/trial/view_by_name/$name") {
    $mech->get("$server$path");
    is($mech->status, 302, "$path of an analysis redirects");
    like($mech->response->header('Location') || '', qr{/analyses/$project_id$}, '... to the analysis page');
}

foreach my $path ('/breeders/trial/139', '/breeders/trial/view_by_name/Kasese%20solgs%20trial') {
    $mech->get("$server$path");
    is($mech->status, 200, "$path of a trial opens");
    $mech->content_contains('Kasese solgs trial', '... and shows the trial');
}

$f->clean_up_db();

done_testing();
