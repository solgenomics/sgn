=head1 NAME

t/unit_mech/AJAX/HeritabilityTrialSection.t - the heritability section of a trial page gives a result on a trial without a cache

=head1 DESCRIPTION

Issue #6544: on a trial with no phenotype cache yet, the controller copied
the phenotype file onto the path of the heritability cache directory before
that directory existed, so 'cache' became a file. The first run answered "This
population has no phenotype data", the next ones failed. Both runs must give
a result, and a 'cache' file left by that version must not stop the section.

=cut

use strict;
use warnings;
use Test::More;
use Catalyst::Test 'SGN';
use JSON::PP qw(decode_json);
use Test::WWW::Mechanize;
use File::Path qw(remove_tree);
use File::Spec;
use URI;

my (undef, $context) = ctx_request('/');
ok($context, 'fixture provides a Catalyst context') or BAIL_OUT('No fixture context');
my $dbh = $context->dbic_schema('Bio::Chado::Schema', undef)->storage->dbh;
my ($database) = $dbh->selectrow_array('SELECT current_database()');
BAIL_OUT('Refusing a non-fixture database')
    unless defined($database) && $database =~ /\Atest_db_[0-9_]+\z/;
my $server = $ENV{SGN_TEST_SERVER} || 'http://localhost:3010';
BAIL_OUT('Refusing HTTP requests outside the disposable fixture')
    unless URI->new($server)->host =~ /\A(?:localhost|127\.0\.0\.1|test_breedbase|breedbase)\z/;

my $trial_id = 139;    # a fixture trial with replicated numeric traits

# Start as a trial without any heritability or phenotype cache.
$context->controller('solGS::Files')->get_solgs_dirs($context);
my $trial_dir = File::Spec->catdir($context->stash->{heritability_dir}, $trial_id);
my $cache_path = File::Spec->catdir($trial_dir, 'cache');
$context->stash->{pop_id} = $trial_id;
$context->controller('solGS::Files')->phenotype_file_name($context, $trial_id);
my $phenotype_file = $context->stash->{phenotype_file_name};
ok($phenotype_file, 'the phenotype file path of the trial') or BAIL_OUT('No phenotype file path');
remove_tree($trial_dir);
unlink($phenotype_file);

my $mech = Test::WWW::Mechanize->new(timeout => 600, autocheck => 0);
$mech->add_header(Referer => "$server/breeders/trial/$trial_id");

sub run_section {
    my ($label) = @_;
    $mech->post("$server/heritability/phenotype/data/", { population_id => $trial_id });
    is($mech->status, 200, "$label: phenotype data answers");
    my $data = eval { decode_json($mech->content) } || {};
    ok($data->{result}, "$label: the trial has phenotype data") or diag($mech->content);

    $mech->post("$server/phenotypic/heritability/analysis/output", { population_id => $trial_id });
    is($mech->status, 200, "$label: analysis answers") or diag(substr($mech->content, 0, 500));
    my $output = eval { decode_json($mech->content) } || {};
    is($output->{status}, 'success', "$label: heritability result") or diag($mech->content);
    ok(ref $output->{data} eq 'ARRAY' && @{ $output->{data} } > 1, "$label: a table with the traits");
}

run_section('first run');
ok(-d $cache_path, 'the cache path is a directory');
run_section('second run');

# A 'cache' file left by the earlier version is replaced by the directory.
remove_tree($trial_dir);
mkdir($trial_dir);
open(my $F, '>', $cache_path) or die "Cannot write $cache_path: $!";
print $F "phenotype data\n";
close($F);
run_section('with a leftover cache file');
ok(-d $cache_path, 'the cache path is a directory again');

done_testing();
