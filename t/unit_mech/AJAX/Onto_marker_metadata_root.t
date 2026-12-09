# Tests for the marker metadata trait ontology root: the trait ontology term marked with a
# cvtermprop of type 'marker_metadata_trait_ontology_root' (trait_property cv). Covers
# CXGN::Onto (marker_metadata_trait_ontology_root, set_marker_metadata_trait_ontology_root,
# search_trait_ontology_terms) and the /ajax/onto/marker_metadata_trait_ontology_root and
# /ajax/onto/trait_ontology_term_autocomplete endpoints.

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

my $type_id = $schema->resultset('Cv::Cvterm')->search(
    { 'me.name' => 'marker_metadata_trait_ontology_root', 'cv.name' => 'trait_property' },
    { join => 'cv' }
)->single()->cvterm_id;

# [cvterm_id, rank] of every row of the property
sub marked_rows {
    return $dbh->selectall_arrayref(
        "SELECT cvterm_id, rank FROM cvtermprop WHERE type_id = ? ORDER BY rank, cvtermprop_id",
        undef, $type_id
    );
}

my $original_root = 'CGIAR cassava trait ontology|CO_334:0000000';
is($onto->marker_metadata_trait_ontology_root(), $original_root, 'the OverhaulCvManagement patch marked the default trait ontology root');
my $root_cvterm_id = SGN::Model::Cvterm->get_cvterm_row_from_trait_name($schema, $original_root)->cvterm_id;
is_deeply(marked_rows(), [ [ $root_cvterm_id, 0 ] ], 'exactly one term is marked');

# a child of the root in the same (trait ontology) cv
my $child = $schema->resultset('Cv::Cvterm')->search(
    { 'cvterm_relationship_subjects.object_id' => $root_cvterm_id, 'me.is_obsolete' => 0 },
    { join => 'cvterm_relationship_subjects', order_by => 'me.cvterm_id', rows => 1 }
)->single();
ok($child, 'the root has a child term');
my $child_id = $child->cvterm_id;
my $child_root = SGN::Model::Cvterm::get_trait_from_cvterm_id($schema, $child_id, 'extended');
ok(grep({ $_ == $child->cv_id } @{ $onto->trait_ontology_cv_ids() }), 'the child is in a trait ontology');

my $non_trait_id = $schema->resultset('Cv::Cvterm')->search(
    { 'me.name' => 'cv_visible', 'cv.name' => 'cv_property' },
    { join => 'cv' }
)->single()->cvterm_id;

#
# CXGN::Onto, inside a transaction that is rolled back at the end
#
{
    # savepoints let a failing nested txn_do roll back without dooming the outer transaction
    $schema->storage->auto_savepoint(1);
    $schema->txn_begin();

    ok($onto->set_marker_metadata_trait_ontology_root($child_id), 'setting another trait ontology term succeeds');
    is($onto->marker_metadata_trait_ontology_root(), $child_root, 'the root moved');
    is_deeply(marked_rows(), [ [ $child_id, 0 ] ], 'and only one row is marked');

    ok($onto->set_marker_metadata_trait_ontology_root($child_id), 'setting the current root again succeeds');
    is_deeply(marked_rows(), [ [ $child_id, 0 ] ], 'and still leaves one row');

    my $trait_cv = $schema->resultset('Cv::Cv')->find({ cv_id => $child->cv_id });
    my $obsolete = $schema->resultset('Cv::Cvterm')->create_with({
        name => 'test marker root obsolete term', cv => $trait_cv->name, db => 'CO_334', dbxref => 'test_marker_root_obsolete',
    });
    $obsolete->update({ is_obsolete => 1 });
    my $reltype = $schema->resultset('Cv::Cvterm')->create_with({
        name => 'test marker root relationship', cv => $trait_cv->name, db => 'CO_334', dbxref => 'test_marker_root_reltype',
    });
    $reltype->update({ is_relationshiptype => 1 });

    foreach my $bad (
        [ $non_trait_id, qr/not a valid term of a trait ontology/, 'a term outside a trait ontology' ],
        [ $obsolete->cvterm_id, qr/not a valid term of a trait ontology/, 'an obsolete term' ],
        [ $reltype->cvterm_id, qr/not a valid term of a trait ontology/, 'a relationship type' ],
        [ 999999999, qr/not a valid term of a trait ontology/, 'a nonexistent cvterm_id' ],
        [ 'abc', qr/valid cvterm_id is required/, 'an invalid cvterm_id' ],
        [ undef, qr/valid cvterm_id is required/, 'no cvterm_id' ],
    ) {
        my ($id, $error, $what) = @$bad;
        eval { $onto->set_marker_metadata_trait_ontology_root($id) };
        like($@, $error, "dies for $what");
    }
    is_deeply(marked_rows(), [ [ $child_id, 0 ] ], 'failed calls leave the root unchanged');

    # extra rows (e.g. added by hand) collapse into one
    $dbh->do("INSERT INTO cvtermprop (cvterm_id, type_id, value, rank) VALUES (?, ?, '1', 1)", undef, $root_cvterm_id, $type_id);
    $dbh->do("INSERT INTO cvtermprop (cvterm_id, type_id, value, rank) VALUES (?, ?, '1', 2)", undef, $child_id, $type_id);
    is(scalar @{ marked_rows() }, 3, 'three rows marked by hand');
    ok($onto->set_marker_metadata_trait_ontology_root($root_cvterm_id), 'setting the root with several rows succeeds');
    is_deeply(marked_rows(), [ [ $root_cvterm_id, 0 ] ], 'and leaves one row');

    # no row at all: one is created
    $dbh->do("DELETE FROM cvtermprop WHERE type_id = ?", undef, $type_id);
    is($onto->marker_metadata_trait_ontology_root(), undef, 'no root once the row is deleted');
    ok($onto->set_marker_metadata_trait_ontology_root($child_id), 'setting a root with no row succeeds');
    is_deeply(marked_rows(), [ [ $child_id, 0 ] ], 'and creates one row');

    # the change locked cvtermprop until this transaction ends
    my $other_dbh = $f->dbh;
    local $other_dbh->{RaiseError} = 1;
    local $other_dbh->{PrintError} = 0;
    $other_dbh->begin_work();
    eval { $other_dbh->do('LOCK TABLE cvtermprop IN SHARE ROW EXCLUSIVE MODE NOWAIT') };
    like($@, qr/could not obtain lock/, 'another connection cannot lock cvtermprop while a change is in progress');
    $other_dbh->rollback();

    # search_trait_ontology_terms offers only valid terms of trait ontologies
    my %is_trait_cv = map { $_ => 1 } @{ $onto->trait_ontology_cv_ids() };
    my $found = $onto->search_trait_ontology_terms('test marker root');
    is_deeply($found, [], 'search leaves out obsolete terms and relationship types');
    $found = $onto->search_trait_ontology_terms($child->name);
    ok(grep({ $_->{cvterm_id} == $child_id } @$found), 'search finds a trait ontology term by name');
    $found = $onto->search_trait_ontology_terms('CO_334:0000000');
    is_deeply([ map { $_->{cvterm_id} } @$found ], [ $root_cvterm_id ], 'search finds a term by DB:accession');
    my $all = $onto->search_trait_ontology_terms('a', 1000);
    ok(@$all, 'a broad search finds terms');
    my @outside = grep { !$is_trait_cv{ $schema->resultset('Cv::Cvterm')->find({ cvterm_id => $_->{cvterm_id} })->cv_id } } @$all;
    is(scalar @outside, 0, 'every term found is in a trait ontology');
    ok(!grep({ $_->{cvterm_id} == $non_trait_id } @{ $onto->search_trait_ontology_terms('cv_visible') }), 'search leaves out terms outside trait ontologies');
    is_deeply($onto->search_trait_ontology_terms('  '), [], 'blank search text finds nothing');

    $schema->txn_rollback();
    $schema->storage->auto_savepoint(0);
    is_deeply(marked_rows(), [ [ $root_cvterm_id, 0 ] ], 'rolled back to the original root');
}

#
# /ajax/onto/marker_metadata_trait_ontology_root and /ajax/onto/trait_ontology_term_autocomplete
#
my $url = '/ajax/onto/marker_metadata_trait_ontology_root';

# a mech logged in as a fixture user (janedoe is a curator, johndoe a submitter)
sub logged_in_mech {
    my $username = shift;
    my $mech = SGN::Test::WWW::Mechanize->new();
    $mech->post_ok('/ajax/user/login', { username => $username, password => 'secretpw' }, "log in as $username");
    return $mech;
}

my $anonymous = SGN::Test::WWW::Mechanize->new();
$anonymous->get_ok($url);
like(decode_json($anonymous->content)->{error}, qr/logged in/, 'GET fails when not logged in');
$anonymous->post_ok($url, { cvterm_id => $child_id });
like(decode_json($anonymous->content)->{error}, qr/logged in/, 'POST fails when not logged in');
$anonymous->get_ok('/ajax/onto/trait_ontology_term_autocomplete?term=CO_334');
like(decode_json($anonymous->content)->{error}, qr/logged in/, 'autocomplete fails when not logged in');

my $submitter = logged_in_mech('johndoe');
$submitter->get_ok($url);
is(decode_json($submitter->content)->{root}, $original_root, 'GET returns the root for any logged in user');
$submitter->post_ok($url, { cvterm_id => $child_id });
like(decode_json($submitter->content)->{error}, qr/curator privileges/, 'POST fails for a non-curator');

my $curator = logged_in_mech('janedoe');

$curator->post_ok($url, { cvterm_id => $non_trait_id });
like(decode_json($curator->content)->{error}, qr/not a valid term of a trait ontology/, 'POST fails for a term outside a trait ontology');
$curator->post_ok($url, {});
like(decode_json($curator->content)->{error}, qr/valid cvterm_id is required/, 'POST fails with no cvterm_id');
is_deeply(marked_rows(), [ [ $root_cvterm_id, 0 ] ], 'failed requests leave the root unchanged');

$curator->post_ok($url, { cvterm_id => $child_id });
my $response = decode_json($curator->content);
ok($response->{success}, 'POST succeeds for a trait ontology term');
is($response->{root}, $child_root, 'and returns the new root');
is_deeply(marked_rows(), [ [ $child_id, 0 ] ], 'the root moved, leaving one row');

$curator->get_ok($url);
is(decode_json($curator->content)->{root}, $child_root, 'GET returns the new root');

$curator->get_ok('/ajax/onto/trait_ontology_term_autocomplete?term=CO_334:0000000');
my $suggestions = decode_json($curator->content);
is_deeply($suggestions, [ {
    cvterm_id => $root_cvterm_id,
    value     => $original_root,
    label     => "$original_root (" . $schema->resultset('Cv::Cvterm')->find({ cvterm_id => $root_cvterm_id })->cv->name . ")",
} ], 'autocomplete returns label, value and cvterm_id');

$curator->post_ok($url, { cvterm_id => $root_cvterm_id });
ok(decode_json($curator->content)->{success}, 'setting the original root back succeeds');
is_deeply(marked_rows(), [ [ $root_cvterm_id, 0 ] ], 'the original root is restored');

done_testing();
