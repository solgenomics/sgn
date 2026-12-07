# Tests for protected composable cvtypes (composed_trait_ontology,
# composed_experiment_treatment_ontology, time_ontology, unit_ontology): the cv that has one
# keeps it, and it can't be given to another cv. Covers CXGN::Onto (assign/unassign_composable_cvtype)
# and /ajax/cv/assign_composable_cvtype and /ajax/cv/unassign_composable_cvtype.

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
my $onto = CXGN::Onto->new({ schema => $schema });

my $protected_type = 'time_ontology';

is_deeply(
    [ sort @{ CXGN::Onto->protected_composable_cvtypes() } ],
    [ sort qw(composed_trait_ontology composed_experiment_treatment_ontology time_ontology unit_ontology) ],
    'protected_composable_cvtypes lists the four protected cvtypes'
);
ok($onto->is_protected_composable_cvtype($protected_type), "$protected_type is protected");
ok(!$onto->is_protected_composable_cvtype('trait_ontology'), 'trait_ontology is not protected');
ok(!$onto->is_protected_composable_cvtype(undef), 'undef is not protected');

my $protected_type_id = $schema->resultset('Cv::Cvterm')->find(
    { 'me.name' => $protected_type, 'cv.name' => 'composable_cvtypes' },
    { join => 'cv' }
)->cvterm_id;

sub make_cv {
    my $name = shift;
    return $schema->resultset('Cv::Cv')->create({ name => $name })->cv_id;
}

# Gives the cv the protected cvtype directly, as the patches that set them up do
sub give_protected_type {
    my $cv_id = shift;
    $schema->resultset('Cv::Cvprop')->create({ cv_id => $cv_id, type_id => $protected_type_id, rank => 0 });
}

sub cvtypes_of {
    my $cv_id = shift;
    return [ sort @{ $schema->storage->dbh->selectcol_arrayref(
        "SELECT type.name FROM cvprop JOIN cvterm type ON type.cvterm_id = cvprop.type_id
         JOIN cv ON cv.cv_id = type.cv_id AND cv.name = 'composable_cvtypes' WHERE cvprop.cv_id = ?",
        undef, $cv_id
    ) } ];
}

#
# CXGN::Onto, inside a transaction that is rolled back at the end
#
{
    $schema->storage->auto_savepoint(1);
    $schema->txn_begin();

    my $cv_protected = make_cv('test_protected_cvtype_protected');
    my $cv_other = make_cv('test_protected_cvtype_other');
    give_protected_type($cv_protected);

    is($onto->protected_composable_cvtype_of_cv($cv_protected), $protected_type, 'protected_composable_cvtype_of_cv finds the protected cvtype');
    ok(!defined $onto->protected_composable_cvtype_of_cv($cv_other), 'and returns undef for a cv without one');

    eval { $onto->unassign_composable_cvtype($cv_protected) };
    like($@, qr/is protected/, 'a protected cvtype cannot be unassigned');
    is_deeply(cvtypes_of($cv_protected), [ $protected_type ], 'and the cv keeps it');

    eval { $onto->assign_composable_cvtype($cv_protected, 'object_ontology') };
    like($@, qr/is protected/, 'a cv with a protected cvtype cannot be given another cvtype');
    is_deeply(cvtypes_of($cv_protected), [ $protected_type ], 'and the cv keeps it');

    eval { $onto->assign_composable_cvtype($cv_other, $protected_type) };
    like($@, qr/protected composable cvtype/, 'a protected cvtype cannot be assigned to another cv');
    is_deeply(cvtypes_of($cv_other), [], 'and the other cv was not assigned it');
    is_deeply(cvtypes_of($cv_protected), [ $protected_type ], 'and the protected cv keeps it');

    $onto->assign_composable_cvtype($cv_other, 'object_ontology');
    eval { $onto->assign_composable_cvtype($cv_other, $protected_type) };
    like($@, qr/protected composable cvtype/, 'a cv with another cvtype cannot be given a protected cvtype either');
    is_deeply(cvtypes_of($cv_other), [ 'object_ontology' ], 'and keeps its cvtype');

    ok($onto->assign_composable_cvtype($cv_protected, $protected_type), 'reassigning a cv its own protected cvtype is allowed');
    is_deeply(cvtypes_of($cv_protected), [ $protected_type ], 'and changes nothing');

    $schema->txn_rollback();
    $schema->storage->auto_savepoint(0);
}

#
# /ajax/cv/assign_composable_cvtype and /ajax/cv/unassign_composable_cvtype
#
my $cv_protected = make_cv('test_protected_cvtype_endpoint_protected');
my $cv_other = make_cv('test_protected_cvtype_endpoint_other');
give_protected_type($cv_protected);

my $curator = SGN::Test::WWW::Mechanize->new();
$curator->post_ok('/ajax/user/login', { username => 'janedoe', password => 'secretpw' }, 'log in as a curator');

$curator->post_ok('/ajax/cv/unassign_composable_cvtype', { cv_id => $cv_protected });
like(decode_json($curator->content)->{error}, qr/protected/, 'unassign_composable_cvtype refuses a protected cv');

$curator->post_ok('/ajax/cv/assign_composable_cvtype', { cv_id => $cv_protected, composable_cvtype => 'object_ontology' });
like(decode_json($curator->content)->{error}, qr/protected/, 'assign_composable_cvtype refuses to give a protected cv another cvtype');

$curator->post_ok('/ajax/cv/assign_composable_cvtype', { cv_id => $cv_other, composable_cvtype => $protected_type });
like(decode_json($curator->content)->{error}, qr/protected composable cvtype/, 'assign_composable_cvtype refuses to give a protected cvtype to another cv');

is_deeply(cvtypes_of($cv_protected), [ $protected_type ], 'the protected cv still has its cvtype');
is_deeply(cvtypes_of($cv_other), [], 'the other cv still has none');

# trait_ontology, as it can be added without unassigning another cv (the cv has no terms, so no db conflict)
$curator->post_ok('/ajax/cv/assign_composable_cvtype', { cv_id => $cv_other, composable_cvtype => 'trait_ontology' });
ok(decode_json($curator->content)->{success}, 'unprotected cvtypes can still be assigned');

# clean up
$onto->unassign_composable_cvtype($cv_other);
foreach my $cv_id ($cv_protected, $cv_other) {
    $schema->resultset('Cv::Cvprop')->search({ cv_id => $cv_id })->delete();
    $schema->resultset('Cv::Cv')->find({ cv_id => $cv_id })->delete();
}

done_testing();
