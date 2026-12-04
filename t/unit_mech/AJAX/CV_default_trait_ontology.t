
# Tests for the default trait ontology: the trait ontology whose trait_ontology cvprop
# has the value 'default'. Covers CXGN::Onto (set_default_trait_ontology and the default
# handling in assign/unassign_composable_cvtype) and /ajax/cv/set_default_trait_ontology.

use strict;
use warnings;

use lib 't/lib';
use Test::More;
use JSON;
use SGN::Test::Fixture;
use SGN::Test::WWW::Mechanize;
use CXGN::Onto;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $dbh = $schema->storage->dbh;
my $onto = CXGN::Onto->new({ schema => $schema });

my $trait_type_id = $schema->resultset('Cv::Cvterm')->find(
    { 'me.name' => 'trait_ontology', 'cv.name' => 'composable_cvtypes' },
    { join => 'cv' }
)->cvterm_id;

# cv_ids whose trait_ontology cvprop is 'default'
sub default_cv_ids {
    return $dbh->selectcol_arrayref(
        "SELECT cv_id FROM cvprop WHERE type_id = ? AND value = 'default' ORDER BY cv_id",
        undef, $trait_type_id
    );
}

sub make_cv {
    my $name = shift;
    return $schema->resultset('Cv::Cv')->create({ name => $name })->cv_id;
}

my $original_default = $onto->default_trait_ontology_cv_id();
ok(defined $original_default, 'the AddCVProperty patch made a trait ontology the default');
is_deeply(default_cv_ids(), [ $original_default ], 'exactly one trait ontology is the default');
ok(grep({ $_ == $original_default } @{ $onto->trait_ontology_cv_ids() }), 'the default is a trait ontology');

my $non_trait_cv_id = $schema->resultset('Cv::Cv')->find({ name => 'cv_property' })->cv_id;

#
# CXGN::Onto, inside a transaction that is rolled back at the end
#
{
    # savepoints let a failing nested txn_do roll back without dooming the outer transaction
    $schema->storage->auto_savepoint(1);
    $schema->txn_begin();

    my $cv_a = make_cv('test_default_trait_ontology_a');
    my $cv_b = make_cv('test_default_trait_ontology_b');

    $onto->assign_composable_cvtype($cv_a, 'trait_ontology');
    is_deeply(default_cv_ids(), [ $original_default ], 'assigning a trait ontology keeps an existing default');

    ok($onto->set_default_trait_ontology($cv_a), 'set_default_trait_ontology succeeds');
    is_deeply(default_cv_ids(), [ $cv_a ], 'the default moved, and the old default lost its value');
    is($onto->default_trait_ontology_cv_id(), $cv_a, 'default_trait_ontology_cv_id returns the new default');

    ok($onto->set_default_trait_ontology($cv_a), 'setting the current default again succeeds');
    is_deeply(default_cv_ids(), [ $cv_a ], 'and still leaves exactly one default');

    eval { $onto->set_default_trait_ontology($non_trait_cv_id) };
    like($@, qr/is not a trait ontology/, 'set_default_trait_ontology dies for a cv that is not a trait ontology');
    eval { $onto->set_default_trait_ontology(999999999) };
    like($@, qr/No cv found/, 'set_default_trait_ontology dies for a nonexistent cv_id');
    eval { $onto->set_default_trait_ontology('abc') };
    like($@, qr/valid cv_id is required/, 'set_default_trait_ontology dies for an invalid cv_id');
    eval { $onto->set_default_trait_ontology() };
    like($@, qr/valid cv_id is required/, 'set_default_trait_ontology dies with no cv_id');
    is_deeply(default_cv_ids(), [ $cv_a ], 'failed calls leave the default unchanged');

    $onto->unassign_composable_cvtype($cv_a);
    is_deeply(default_cv_ids(), [ $original_default ], 'unassigning the default trait ontology moves the default to another one');

    $onto->assign_composable_cvtype($cv_a, 'trait_ontology');
    $onto->set_default_trait_ontology($cv_a);
    $onto->assign_composable_cvtype($cv_a, 'object_ontology');
    is_deeply(default_cv_ids(), [ $original_default ], 'giving the default trait ontology another cvtype moves the default');

    $onto->assign_composable_cvtype($cv_b, 'trait_ontology');
    $onto->unassign_composable_cvtype($cv_b);
    is_deeply(default_cv_ids(), [ $original_default ], 'unassigning a trait ontology that is not the default keeps the default');

    # only one trait ontology per db: a cv whose terms are in the original default's db can't be one
    my $original_db_name = $onto->trait_ontologies()->{$original_default}->{db_name};
    ok(defined $original_db_name, "the original default trait ontology has a db ($original_db_name)");
    my $cv_same_db = make_cv('test_default_trait_ontology_same_db');
    $schema->resultset('Cv::Cvterm')->create_with({
        name   => 'test same db term',
        cv     => 'test_default_trait_ontology_same_db',
        db     => $original_db_name,
        dbxref => 'test_same_db_term_0000001',
    });
    eval { $onto->assign_composable_cvtype($cv_same_db, 'trait_ontology') };
    like($@, qr/is already the trait ontology for the \Q$original_db_name\E db/, 'a second trait ontology for the same db is refused');
    ok(!grep({ $_ == $cv_same_db } @{ $onto->trait_ontology_cv_ids() }), 'and was not assigned');
    ok($onto->assign_composable_cvtype($cv_same_db, 'object_ontology'), 'the cv can still get another cvtype');
    ok($onto->assign_composable_cvtype($original_default, 'trait_ontology'), 'reassigning a trait ontology to trait_ontology is not a conflict with itself');
    is_deeply(default_cv_ids(), [ $original_default ], 'and keeps the default');

    # the changes above locked cvprop until this transaction ends: other writers can't take the lock, readers aren't blocked
    my $other_dbh = $f->dbh;
    local $other_dbh->{RaiseError} = 1;
    local $other_dbh->{PrintError} = 0;
    $other_dbh->begin_work();
    $other_dbh->do("SET LOCAL statement_timeout = '10s'");
    eval { $other_dbh->do('LOCK TABLE cvprop IN SHARE ROW EXCLUSIVE MODE NOWAIT') };
    like($@, qr/could not obtain lock/, 'another connection cannot lock cvprop while a change is in progress');
    $other_dbh->rollback();
    my ($cvprop_count) = $other_dbh->selectrow_array('SELECT count(*) FROM cvprop');
    ok($cvprop_count, 'another connection can still read cvprop');

    # a trait ontology that exists but is not the default: a newly assigned one takes the default
    $dbh->do("UPDATE cvprop SET value = NULL WHERE type_id = ?", undef, $trait_type_id);
    is_deeply(default_cv_ids(), [], 'no default after clearing it by hand');
    $onto->assign_composable_cvtype($cv_b, 'trait_ontology');
    is_deeply(default_cv_ids(), [ $cv_b ], 'a new trait ontology becomes the default when none is');

    # no trait ontologies at all: unassigning the last one leaves no default, and the next one becomes it
    foreach my $cv_id (@{ $onto->trait_ontology_cv_ids() }) {
        $onto->unassign_composable_cvtype($cv_id);
    }
    is_deeply($onto->trait_ontology_cv_ids(), [], 'no trait ontologies left');
    is_deeply(default_cv_ids(), [], 'and no default');
    ok(!defined $onto->default_trait_ontology_cv_id(), 'default_trait_ontology_cv_id returns undef');
    $onto->assign_composable_cvtype($cv_a, 'trait_ontology');
    is_deeply(default_cv_ids(), [ $cv_a ], 'the first trait ontology becomes the default');

    $schema->txn_rollback();
    $schema->storage->auto_savepoint(0);
    is_deeply(default_cv_ids(), [ $original_default ], 'rolled back to the original default');
}

#
# /ajax/cv/set_default_trait_ontology
#
my $url = '/ajax/cv/set_default_trait_ontology';

# a mech logged in as a fixture user (janedoe is a curator, johndoe a submitter)
sub logged_in_mech {
    my $username = shift;
    my $mech = SGN::Test::WWW::Mechanize->new();
    $mech->post_ok('/ajax/user/login', { username => $username, password => 'secretpw' }, "log in as $username");
    return $mech;
}

my $anonymous = SGN::Test::WWW::Mechanize->new();
$anonymous->post_ok($url, { cv_id => $original_default });
like(decode_json($anonymous->content)->{error}, qr/logged in/, 'fails when not logged in');

my $submitter = logged_in_mech('johndoe');
$submitter->post_ok($url, { cv_id => $original_default });
like(decode_json($submitter->content)->{error}, qr/curator privileges/, 'fails for a non-curator');

my $cv_c = make_cv('test_default_trait_ontology_c');
$onto->assign_composable_cvtype($cv_c, 'trait_ontology');

my $curator = logged_in_mech('janedoe');

$curator->post_ok($url, {});
like(decode_json($curator->content)->{error}, qr/valid cv_id is required/, 'fails with no cv_id');

$curator->post_ok($url, { cv_id => 'abc' });
like(decode_json($curator->content)->{error}, qr/valid cv_id is required/, 'fails with an invalid cv_id');

$curator->post_ok($url, { cv_id => 999999999 });
like(decode_json($curator->content)->{error}, qr/No cv found/, 'fails with a nonexistent cv_id');

$curator->post_ok($url, { cv_id => $non_trait_cv_id });
like(decode_json($curator->content)->{error}, qr/is not a trait ontology/, 'fails for a cv that is not a trait ontology');
is_deeply(default_cv_ids(), [ $original_default ], 'failed requests leave the default unchanged');

$curator->post_ok($url, { cv_id => $cv_c });
my $response = decode_json($curator->content);
ok($response->{success}, 'succeeds for a trait ontology');
is($response->{cv_id}, $cv_c, 'returns the cv_id');
is_deeply(default_cv_ids(), [ $cv_c ], 'the default moved to the requested trait ontology');

$curator->get_ok("/ajax/cv/get_properties?cv_ids=$original_default,$cv_c");
my %default_flag = map { $_->{cv_id} => $_->{default_trait_ontology} } @{ decode_json($curator->content)->{cvs} };
is_deeply(\%default_flag, { $original_default => 0, $cv_c => 1 }, 'get_properties flags the default trait ontology');

$curator->post_ok($url, { cv_id => $original_default });
ok(decode_json($curator->content)->{success}, 'setting the original default back succeeds');
is_deeply(default_cv_ids(), [ $original_default ], 'the original default is restored');

# clean up
$onto->unassign_composable_cvtype($cv_c);
$schema->resultset('Cv::Cv')->find({ cv_id => $cv_c })->delete();
is_deeply(default_cv_ids(), [ $original_default ], 'cleanup leaves the original default');

done_testing();
