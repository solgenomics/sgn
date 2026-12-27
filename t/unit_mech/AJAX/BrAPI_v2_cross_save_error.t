use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use JSON;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my $mech = Test::WWW::Mechanize->new;
my $cross_name = 'brapi_v2_failed_cross_save';
my $parent = $schema->resultset('Stock::Stock')->find({ uniquename => 'new_test_cross' });
my $project = $schema->resultset('Project::Project')->find({ name => 'new_test_cross' });

ok($parent && $project, 'fixture cross and crossing project exist') or BAIL_OUT('Missing fixture data');
is($schema->resultset('Stock::Stock')->search({ uniquename => $cross_name })->count, 0, 'cross name is unused')
    or BAIL_OUT('Cross name already exists');

$mech->post_ok('http://localhost:3010/brapi/v2/token', [ username => 'janedoe', password => 'secretpw', grant_type => 'password' ]);
my $token = decode_json($mech->content)->{access_token};
ok($token, 'BrAPI token received') or BAIL_OUT('Login failed');
$mech->default_header('Content-Type' => 'application/json');
$mech->default_header('Authorization' => 'Bearer ' . $token);

# A cross exists as a stock but is not a valid accession parent for a self cross.
my $data = [{
    crossName => $cross_name,
    crossType => 'self',
    crossingProjectDbId => $project->project_id,
    crossingProjectName => $project->name,
    parent1 => { parentType => 'FEMALE', germplasmName => $parent->uniquename },
    parent2 => { parentType => 'MALE', germplasmName => $parent->uniquename },
}];
$mech->post('http://localhost:3010/brapi/v2/crosses', Content => encode_json($data));
my $response = decode_json($mech->content);
ok(scalar(grep { $_->{messageType} eq 'ERROR' && $_->{message} eq 'Error adding crosses.' } @{$response->{metadata}->{status}}), 'failed save returns a BrAPI error');
is($response->{result}, undef, 'failed save has no result');
is($schema->resultset('Stock::Stock')->search({ uniquename => $cross_name })->count, 0, 'failed cross is not stored');

done_testing();
