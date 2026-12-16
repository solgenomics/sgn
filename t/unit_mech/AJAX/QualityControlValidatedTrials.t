=head1 NAME

t/unit_mech/AJAX/QualityControlValidatedTrials.t - Quality Control applies a validated trial to that trial only, and Validate marks every trial checked

=head1 DESCRIPTION

Issue #6546:

=over

=item * grabdata leaves out the rows of a trial already validated for the
trait and still returns the other trials, with the validated ones listed. Only
when every trial is validated does it answer with the message alone.

=item * storeoutliers marks every trial in 'trials', also when there is no
outlier; without 'trials' it keeps marking the outliers' trials.

=back

=cut

use strict;
use warnings;
use Test::More;
use Catalyst::Test 'SGN';
use JSON::PP qw(decode_json encode_json);
use Test::WWW::Mechanize;
use File::Path qw(make_path);
use File::Spec;
use URI;
use URI::Escape ();

my (undef, $context) = ctx_request('/');
ok($context, 'fixture provides a Catalyst context') or BAIL_OUT('No fixture context');
my $dbh = $context->dbic_schema('Bio::Chado::Schema', undef)->storage->dbh;
my ($database) = $dbh->selectrow_array('SELECT current_database()');
BAIL_OUT('Refusing a non-fixture database')
    unless defined($database) && $database =~ /\Atest_db_[0-9_]+\z/;
my $server = $ENV{SGN_TEST_SERVER} || 'http://localhost:3010';
BAIL_OUT('Refusing HTTP requests outside the disposable fixture')
    unless URI->new($server)->host =~ /\A(?:localhost|127\.0\.0\.1|test_breedbase|breedbase)\z/;

# A trait the controller can resolve ("name|DB:accession") under a name of its own,
# so the validated marks of this test match nothing else.
my ($trait_db, $trait_accession) = $dbh->selectrow_array(q{
    SELECT db.name, dbxref.accession FROM cvterm
    JOIN dbxref USING (dbxref_id) JOIN db USING (db_id)
    WHERE cvterm.cvterm_id = 70741});
ok($trait_db, 'fixture trait 70741 exists') or BAIL_OUT('No fixture trait');
my $marker = 'qcvalidtest trait';
my $trait = "$marker|$trait_db:$trait_accession";

my @trials = ('Kasese solgs trial', 'test_trial');
my %trial_id;
for my $name (@trials) {
    ($trial_id{$name}) = $dbh->selectrow_array('SELECT project_id FROM project WHERE name = ?', undef, $name);
    ok($trial_id{$name}, "fixture trial '$name' exists") or BAIL_OUT('No fixture trial');
}

my $validated_sql = q{
    SELECT count(*) FROM projectprop
    WHERE project_id = ? AND value LIKE ?
      AND type_id = (SELECT cvterm_id FROM cvterm WHERE name = 'validated_phenotype')};
sub validated_count { ($dbh->selectrow_array($validated_sql, undef, $trial_id{$_[0]}, "$marker|%"))[0] }
sub mark_validated {
    $dbh->do(q{INSERT INTO projectprop (project_id, type_id, value, rank)
        VALUES (?, (SELECT cvterm_id FROM cvterm WHERE name = 'validated_phenotype'), ?, 9999)},
        undef, $trial_id{$_[0]}, "$marker|Test Operator");
}

# The phenotype file grabdata reads: three plots in each trial.
my $dir = File::Spec->catdir($context->config->{basepath}, 'static/documents/tempfiles/qualitycontrol');
make_path($dir);
my $file = "qcvalidtest_$$.txt";
my $path = File::Spec->catfile($dir, $file);
open(my $F, '>', $path) or BAIL_OUT("Cannot write $path: $!");
print $F join("\t", 'studyName', 'locationDbId', 'observationUnitName', $trait), "\n";
for my $i (1 .. 3) {
    print $F join("\t", $trials[0], 1, "qcvalidtest_A_$i", "1$i,5"), "\n";
    print $F join("\t", $trials[1], 1, "qcvalidtest_B_$i", "2$i,5"), "\n";
}
close($F);

END {
    $dbh->do("DELETE FROM projectprop WHERE value LIKE 'qcvalidtest%'") if $dbh;
    unlink($path) if $path;
}

my $browser = Test::WWW::Mechanize->new(autocheck => 0);
sub grabdata {
    $browser->get("$server/ajax/qualitycontrol/grabdata?" . join('&',
        'file=' . URI::Escape::uri_escape($file), 'trait=' . URI::Escape::uri_escape($trait)));
    is($browser->status, 200, 'grabdata answers');
    return eval { decode_json($browser->content) } || {};
}

# Nothing validated: both trials come back.
my $r = grabdata();
is(scalar(@{ $r->{data} || [] }), 6, 'no trial validated: all six rows');
is_deeply($r->{validated_trials}, [], 'and no validated trial listed');
ok(!$r->{message}, 'and no message');

# The first trial validated: the second still comes back, the first is listed.
mark_validated($trials[0]);
$r = grabdata();
is_deeply([ sort map { $_->{studyName} } @{ $r->{data} || [] } ], [ ($trials[1]) x 3 ],
    'one trial validated: the rows of the other trial still come back');
is_deeply($r->{validated_trials}, [ $trials[0] ], 'the validated trial is listed');
ok(!$r->{message}, 'no blocking message while a trial is left to check');

# Both validated: only the message.
mark_validated($trials[1]);
$r = grabdata();
like($r->{message} // '', qr/already validated/, 'every trial validated: the message');
ok(!$r->{data}, 'and no rows');
is_deeply($r->{validated_trials}, [ sort @trials ], 'with both trials listed');

$dbh->do("DELETE FROM projectprop WHERE value LIKE 'qcvalidtest%'");

$browser->post("$server/ajax/user/login", { username => 'janedoe', password => 'secretpw' });
my $login = eval { decode_json($browser->content) } || {};
ok($browser->status == 200 && !$login->{error}, 'fixture curator signs in') or BAIL_OUT('Fixture login failed');

# Validate with no outliers: every trial checked gets the mark.
$browser->post("$server/ajax/qualitycontrol/storeoutliers", {
    outliers    => '[]',
    othertraits => '[]',
    trials      => encode_json(\@trials),
    trait       => $trait,
});
is($browser->status, 200, 'store with no outliers answers');
is(validated_count($_), 1, "trial '$_' is marked validated") for @trials;

$dbh->do("DELETE FROM projectprop WHERE value LIKE 'qcvalidtest%'");

# One trial with an outlier, both checked: both get the mark.
$browser->post("$server/ajax/qualitycontrol/storeoutliers", {
    outliers    => encode_json([{ trait => $trait, studyName => $trials[1], plotName => 'qcvalidtest-no-such-plot', value => 99 }]),
    othertraits => '[]',
    trials      => encode_json(\@trials),
    trait       => $trait,
});
is($browser->status, 200, 'store with one outlier answers');
is(validated_count($_), 1, "trial '$_' is marked validated, outlier or not") for @trials;

$dbh->do("DELETE FROM projectprop WHERE value LIKE 'qcvalidtest%'");

# Without 'trials' (an older page): the outliers' trials, as before.
$browser->post("$server/ajax/qualitycontrol/storeoutliers", {
    outliers    => encode_json([{ trait => $trait, studyName => $trials[1], plotName => 'qcvalidtest-no-such-plot', value => 99 }]),
    othertraits => '[]',
    trait       => $trait,
});
is(validated_count($trials[1]), 1, "without 'trials': the outlier's trial is marked");
is(validated_count($trials[0]), 0, 'and the other trial is not');

done_testing();
