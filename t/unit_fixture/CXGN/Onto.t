
use strict;

use lib 't/lib';

use Test::More;
use Data::Dumper;
use SGN::Test::Fixture;
use CXGN::Onto;
use SGN::Model::Cvterm;
use Test::WWW::Mechanize;
use JSON;

my $mech = Test::WWW::Mechanize->new;
my $json = JSON->new->allow_nonref;

my $t = SGN::Test::Fixture->new();
my $schema = $t->bcs_schema();

my $onto = CXGN::Onto->new( { schema => $t->bcs_schema() });

my $cv_type = 'attribute_ontology';
my @results = $onto->get_root_nodes($cv_type);
#print STDERR "test 1 results " .Dumper @results;

is_deeply(@results, [
               59,
               'CHEBI:00000 chebi_compounds'
             ], 'onto get root nodes test');

# composable_cvs replaces the composable_cvs config key: the component categories
# whose composable cvtype is assigned to a cv, in composed-name order
my $composable_cvs = $onto->composable_cvs();
is_deeply($composable_cvs, [qw(trait object attribute tod toy tiy gen evt unit experiment_treatment)], 'composable_cvs lists the assigned component categories in order');

is(CXGN::Onto->composable_cv_cvtype('meta'), 'metadata_ontology', 'meta comes from the metadata ontology');
is(CXGN::Onto->composable_cv_cvtype('tod'), 'tod_ontology', 'tod comes from the time of day ontology');
is(CXGN::Onto->composable_cv_cvtype('not_a_category'), undef, 'unknown category has no cvtype');
ok(CXGN::Onto->is_time_composable_cv('evt'), 'evt is a time category');
ok(!CXGN::Onto->is_time_composable_cv('method'), 'method is not a time category');

# composable_cv_root_cvterm replaces the composable_*_root_cvterm config keys. The test
# database has been through the OverhaulCvManagement dbpatch, which split the time ontology.
is($onto->composable_cv_root_cvterm('tod'), 'time of day|TIME:0000001', 'tod root is time of day');
is($onto->composable_cv_root_cvterm('toy'), 'time of year|TIME:0000005', 'toy root is time of year');
is($onto->composable_cv_root_cvterm('tiy'), 'time in years|TIME:0005000', 'tiy root is time in years');
is($onto->composable_cv_root_cvterm('gen'), 'generation|TIME:0000072', 'gen root is generation');
is($onto->composable_cv_root_cvterm('evt'), undef, 'evt has no root: the fixture has no Event relations term');
is($onto->composable_cv_root_cvterm('meta'), undef, 'meta has no root: no metadata ontology is assigned');
is($onto->composable_cv_root_cvterm('trait_or_nonsense'), undef, 'unknown category has no root');

# marker_metadata_trait_ontology_root replaces the config key of the same name. The
# OverhaulCvManagement dbpatch marks the root of the default trait ontology.
is($onto->marker_metadata_trait_ontology_root(), 'CGIAR cassava trait ontology|CO_334:0000000', 'marker metadata root is the default trait ontology root');
{
    my $type = $schema->resultset('Cv::Cvterm')->search({ 'me.name' => 'marker_metadata_trait_ontology_root', 'cv.name' => 'trait_property' }, { join => 'cv' })->single();
    $schema->txn_begin();
    $schema->resultset('Cv::Cvtermprop')->search({ type_id => $type->cvterm_id })->delete();
    is($onto->marker_metadata_trait_ontology_root(), undef, 'no marker metadata root when no term is marked');
    $schema->txn_rollback();
}

{
    # A time category is listed only when its own cvtype is assigned
    my ($gen_cv_id) = keys %{ $onto->get_composable_cvs_of_type('gen_ontology') };
    ok($gen_cv_id, 'fixture has a generation ontology');

    $onto->unassign_composable_cvtype($gen_cv_id);
    is_deeply($onto->composable_cvs(), [ grep { $_ ne 'gen' } @$composable_cvs ], 'unassigning gen_ontology removes only gen from composable_cvs');
    is($onto->composable_cv_root_cvterm('gen'), undef, 'and gen has no root');

    $onto->assign_composable_cvtype($gen_cv_id, 'gen_ontology');
    is_deeply($onto->composable_cvs(), $composable_cvs, 'reassigning gen_ontology restores composable_cvs');
    is($onto->composable_cv_root_cvterm('gen'), 'generation|TIME:0000072', 'and the gen root');
}

{
    # Without its known root name in the cv, the root is the cv's only root term
    my ($tod_cv_id) = keys %{ $onto->get_composable_cvs_of_type('tod_ontology') };
    my $time_of_day = $schema->resultset('Cv::Cvterm')->find({ name => 'time of day', cv_id => $tod_cv_id });
    $schema->txn_begin();
    $time_of_day->update({ name => 'times of the day' });
    is($onto->composable_cv_root_cvterm('tod'), 'times of the day|TIME:0000001', 'tod root found as the only root of its cv');
    $schema->txn_rollback();
}

{
    my ($attribute_cv_id) = keys %{ $onto->get_composable_cvs_of_type('attribute_ontology') };
    ok($attribute_cv_id, 'fixture has an attribute ontology');

    $onto->unassign_composable_cvtype($attribute_cv_id);
    is_deeply($onto->composable_cvs(), [ grep { $_ ne 'attribute' } @$composable_cvs ], 'unassigning attribute_ontology removes attribute from composable_cvs');

    $onto->assign_composable_cvtype($attribute_cv_id, 'attribute_ontology');
    is_deeply($onto->composable_cvs(), $composable_cvs, 'reassigning attribute_ontology restores composable_cvs');
}

# Flat ontologies (no relationships between their terms, like a method ontology):
# the composer pages offer one choice per cv, and list all of a flat cv's terms.
# Done in a transaction that is rolled back.
{
    $schema->txn_begin();

    my $flat_cv = $schema->resultset('Cv::Cv')->create({ name => 'flat_test_methods' });
    my @flat_terms = map {
        $schema->resultset('Cv::Cvterm')->create_with({ name => "flat method $_", cv => $flat_cv, db => 'FLATTEST', dbxref => "000000$_" })
    } 1..3;
    $onto->assign_composable_cvtype($flat_cv->cv_id, 'method_ontology');

    is(scalar($onto->get_root_nodes('method_ontology')), 3, 'every term of a flat cv is a root node');
    is_deeply([ $onto->get_ontology_choices('method_ontology') ], [ [ $flat_cv->cv_id, 'FLATTEST: flat_test_methods' ] ], 'a flat cv is one ontology choice, labelled by db and cv name');
    is_deeply([ $onto->get_terms($flat_cv->cv_id) ], [ map { [ $_->cvterm_id, $_->name . '|FLATTEST:' . $_->dbxref->accession ] } @flat_terms ], 'get_terms lists every term of a flat cv');
    is(scalar($onto->get_variables($flat_cv->cv_id)), 3, 'get_variables lists them too');

    # composing with a term makes it the subject of a 'contains' link to a term of another cv
    my $composed_cv = $schema->resultset('Cv::Cv')->find({ name => 'composed_trait' });
    my $composed = $schema->resultset('Cv::Cvterm')->create_with({ name => 'flat composed test', cv => $composed_cv });
    my $contains = SGN::Model::Cvterm->get_cvterm_row($schema, 'contains', 'relationship');
    $schema->resultset('Cv::CvtermRelationship')->create({ subject_id => $flat_terms[0]->cvterm_id, object_id => $composed->cvterm_id, type_id => $contains->cvterm_id });
    is(scalar($onto->get_root_nodes('method_ontology')), 3, 'a link to another cv does not stop a term being a root node');
    is(scalar($onto->get_terms($flat_cv->cv_id)), 3, 'and the cv is still flat');

    is_deeply([ $onto->get_ontology_choices('attribute_ontology') ], [ [ 59, 'CHEBI:00000 chebi_compounds' ] ], 'a cv with one root is labelled by its root, as before');

    # a second trait ontology makes the trait component a choice between the two
    my @trait_choices = $onto->get_ontology_choices('trait_ontology');
    is(scalar(@trait_choices), 1, 'the fixture has one trait ontology');
    $onto->assign_composable_cvtype($flat_cv->cv_id, 'trait_ontology');
    is_deeply([ map { $_->[0] } $onto->get_ontology_choices('trait_ontology') ], [ sort { $a <=> $b } ($trait_choices[0][0], $flat_cv->cv_id) ], 'a second trait ontology is a second choice');

    $schema->txn_rollback();
}

# find_or_create_time_term, after the time ontology is split by the OverhaulCvManagement
# dbpatch. Done in a transaction that is rolled back, so the rest of the tests see the fixture.
{
    require 'db/00212/OverhaulCvManagement.pm';
    my $dbh = $schema->storage->dbh;
    my $term_id = sub { $schema->resultset('Cv::Cvterm')->find({ cvterm_id => shift }) };
    my $time_cv = $schema->resultset('Cv::Cv')->find({ name => 'cxgn_time_ontology' });

    $schema->txn_begin();

    # A parentless day term in the time ontology, as DroneImagery made before the split
    my $legacy_day = $schema->resultset('Cv::Cvterm')->create_with({ name => 'day 998', cv => $time_cv });

    my $visible_id  = SGN::Model::Cvterm->get_cvterm_row($schema, 'cv_visible', 'cv_property')->cvterm_id;
    my $editable_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'cv_editable', 'cv_property')->cvterm_id;
    OverhaulCvManagement::_split_time_ontology($schema, $dbh, $visible_id, $editable_id);

    my ($toy_cv_id) = keys %{ $onto->get_composable_cvs_of_type('toy_ontology') };
    my $time_of_year = $schema->resultset('Cv::Cvterm')->find({ name => 'time of year', cv_id => $toy_cv_id });
    ok($time_of_year, 'time of year moved to the toy cv');
    my $is_a_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'is_a', 'relationship')->cvterm_id;

    my $week_1 = $schema->resultset('Cv::Cvterm')->find({ name => 'week 1', cv_id => $toy_cv_id });
    ok($week_1, 'week 1 moved to the toy cv');
    is($onto->find_or_create_time_term('week 1'), $week_1->cvterm_id, 'finds the moved week term');

    is($onto->find_or_create_time_term('day 998'), $legacy_day->cvterm_id, 'finds a parentless day term left in the time ontology');
    is($term_id->($legacy_day->cvterm_id)->cv_id, $time_cv->cv_id, 'and leaves it where it is');

    my $day_id = $onto->find_or_create_time_term('day 999');
    my $day = $term_id->($day_id);
    is($day->cv_id, $toy_cv_id, 'new day term goes in the toy cv');
    ok($schema->resultset('Cv::CvtermRelationship')->find({ subject_id => $day_id, object_id => $time_of_year->cvterm_id, type_id => $is_a_id }), 'new day term is_a time of year');
    is($onto->find_or_create_time_term('day 999'), $day_id, 'finding it again returns the same term');

    my $gdd_id = $onto->find_or_create_time_term('GDD 123');
    is($term_id->($gdd_id)->cv_id, $time_cv->cv_id, 'new GDD term goes in the time ontology');
    is($schema->resultset('Cv::CvtermRelationship')->search({ subject_id => $gdd_id })->count, 0, 'new GDD term has no parent');

    $schema->txn_rollback();
}

=for comment
my $cv_id = 58; # CASSTISS ontology with cvprop 'object'
@results = $onto->get_terms($cv_id);
print STDERR "test 2 results: @results";
my @cass_tissues = ["[77181,'cass fibrous root|CASSTISS:0000011']",
                    "[77176,'cass lower leaf|CASSTISS:0000006']",
                    "[77171,'cass lower stem bark|CASSTISS:0000010']",
                    "[77174,'cass lower stem whole|CASSTISS:0000009']",
                    "[77178,'cass pre-storage root|CASSTISS:0000012']",
                    "[77180,'cass sink leaf|CASSTISS:0000004']",
                    "[77170,'cass source leaf|CASSTISS:0000005']",
                    "[77168,'cass storage root|CASSTISS:0000013']",
                    "[77172,'cass upper stem|CASSTISS:0000007']"];
                    # problem with this data structure
is_deeply(@results, @cass_tissues, 'onto get terms test');
=cut

my @allowed_composed_cvs = ('trait','toy');
my $composable_cvterm_delimiter = '|';
my $composable_cvterm_format = 'concise';
my $traits1 = SGN::Model::Cvterm->get_traits_from_component_categories($t->bcs_schema(), \@allowed_composed_cvs, $composable_cvterm_delimiter, $composable_cvterm_format, {
    object => [],
    attribute => [],
    method => [],
    unit => [],
    trait => [70775,76555],
    tod => [],
    toy => [77526,77499],
    gen => [],
});
#print STDERR Dumper $traits1;
is_deeply($traits1, {
          'existing_traits' => [],
          'new_traits' => [
                            [
                              [
                                70775,
                                77526
                              ],
                              'anthocyanin pigmentation visual rating 0-3|month 1'
                            ],
                            [
                              [
                                70775,
                                77499
                              ],
                              'anthocyanin pigmentation visual rating 0-3|month 10'
                            ],
                            [
                              [
                                76555,
                                77526
                              ],
                              'ease of harvest assessment 1-3|month 1'
                            ],
                            [
                              [
                                76555,
                                77499
                              ],
                              'ease of harvest assessment 1-3|month 10'
                            ]
                          ]
        }, 'check composed trait creation 1');

@allowed_composed_cvs = ('trait','toy','tod','object');
$composable_cvterm_delimiter = '||';
$composable_cvterm_format = 'concise';
my $traits2 = SGN::Model::Cvterm->get_traits_from_component_categories($t->bcs_schema(), \@allowed_composed_cvs, $composable_cvterm_delimiter, $composable_cvterm_format, {
  object => [77176, 77180],
  attribute => [],
  method => [],
  unit => [],
  trait => [70775,76555],
  tod => [77536],
  toy => [77526,77499],
  gen => [],
});
#print STDERR Dumper $traits2;
is_deeply($traits2, {
          'existing_traits' => [],
          'new_traits' => [
                            [
                              [
                                70775,
                                77499,
                                77536,
                                77176
                              ],
                              'anthocyanin pigmentation visual rating 0-3||month 10||end of day||cass lower leaf'
                            ],
                            [
                              [
                                70775,
                                77499,
                                77536,
                                77180
                              ],
                              'anthocyanin pigmentation visual rating 0-3||month 10||end of day||cass sink leaf'
                            ],
                            [
                              [
                                70775,
                                77526,
                                77536,
                                77176
                              ],
                              'anthocyanin pigmentation visual rating 0-3||month 1||end of day||cass lower leaf'
                            ],
                            [
                              [
                                70775,
                                77526,
                                77536,
                                77180
                              ],
                              'anthocyanin pigmentation visual rating 0-3||month 1||end of day||cass sink leaf'
                            ],
                            [
                              [
                                76555,
                                77499,
                                77536,
                                77176
                              ],
                              'ease of harvest assessment 1-3||month 10||end of day||cass lower leaf'
                            ],
                            [
                              [
                                76555,
                                77499,
                                77536,
                                77180
                              ],
                              'ease of harvest assessment 1-3||month 10||end of day||cass sink leaf'
                            ],
                            [
                              [
                                76555,
                                77526,
                                77536,
                                77176
                              ],
                              'ease of harvest assessment 1-3||month 1||end of day||cass lower leaf'
                            ],
                            [
                              [
                                76555,
                                77526,
                                77536,
                                77180
                              ],
                              'ease of harvest assessment 1-3||month 1||end of day||cass sink leaf'
                            ]
                          ]
        }, 'check composed trait creation 2');

@allowed_composed_cvs = ('trait','toy','tod','object');
$composable_cvterm_delimiter = '||';
$composable_cvterm_format = 'extended';
my $traits3 = SGN::Model::Cvterm->get_traits_from_component_categories($t->bcs_schema(), \@allowed_composed_cvs, $composable_cvterm_delimiter, $composable_cvterm_format, {
  object => [77171, 77174],
  attribute => [],
  method => [],
  unit => [],
  trait => [70775,76555],
  tod => [77536],
  toy => [77526,77499],
  gen => [],
});
#print STDERR Dumper $traits3;
is_deeply($traits3, {
          'existing_traits' => [],
          'new_traits' => [
                            [
                              [
                                70775,
                                77499,
                                77536,
                                77171
                              ],
                              'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010'
                            ],
                            [
                              [
                                70775,
                                77499,
                                77536,
                                77174
                              ],
                              'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009'
                            ],
                            [
                              [
                                70775,
                                77526,
                                77536,
                                77171
                              ],
                              'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010'
                            ],
                            [
                              [
                                70775,
                                77526,
                                77536,
                                77174
                              ],
                              'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009'
                            ],
                            [
                              [
                                76555,
                                77499,
                                77536,
                                77171
                              ],
                              'ease of harvest assessment 1-3|CO_334:0000225||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010'
                            ],
                            [
                              [
                                76555,
                                77499,
                                77536,
                                77174
                              ],
                              'ease of harvest assessment 1-3|CO_334:0000225||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009'
                            ],
                            [
                              [
                                76555,
                                77526,
                                77536,
                                77171
                              ],
                              'ease of harvest assessment 1-3|CO_334:0000225||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010'
                            ],
                            [
                              [
                                76555,
                                77526,
                                77536,
                                77174
                              ],
                              'ease of harvest assessment 1-3|CO_334:0000225||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009'
                            ]
                          ]
        }, 'check composed trait creation 3');

my $new_traits2 = $traits2->{new_traits};
my %new_composed_terms2;
foreach (@$new_traits2){
  $new_composed_terms2{$_->[1]} = join ',', @{$_->[0]};
}
my $results2 = $onto->store_composed_term(\%new_composed_terms2);
#print STDERR Dumper $results2;
my @results2_names;
foreach (@$results2){
    ok($_->[0], 'check that cvterm_id saved');
    push @results2_names, $_->[1];
}
print STDERR Dumper \@results2_names;
is_deeply(\@results2_names, [
          'anthocyanin pigmentation visual rating 0-3||month 10||end of day||cass lower leaf|COMP:0000014',
          'anthocyanin pigmentation visual rating 0-3||month 10||end of day||cass sink leaf|COMP:0000015',
          'anthocyanin pigmentation visual rating 0-3||month 1||end of day||cass lower leaf|COMP:0000016',
          'anthocyanin pigmentation visual rating 0-3||month 1||end of day||cass sink leaf|COMP:0000017',
          'ease of harvest assessment 1-3||month 10||end of day||cass lower leaf|COMP:0000018',
          'ease of harvest assessment 1-3||month 10||end of day||cass sink leaf|COMP:0000019',
          'ease of harvest assessment 1-3||month 1||end of day||cass lower leaf|COMP:0000020',
          'ease of harvest assessment 1-3||month 1||end of day||cass sink leaf|COMP:0000021'
        ], 'check store composed terms 2');

my $new_traits3 = $traits3->{new_traits};
my %new_composed_terms3;
foreach (@$new_traits3){
    $new_composed_terms3{$_->[1]} = join ',', @{$_->[0]};
}
my $results3 = $onto->store_composed_term(\%new_composed_terms3);
#print STDERR Dumper $results3;
my @results3_names;
foreach (@$results3){
    ok($_->[0], 'check that cvterm_id saved');
    push @results3_names, $_->[1];
}
print STDERR Dumper \@results3_names;
is_deeply(\@results3_names, [
          'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010|COMP:0000022',
          'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009|COMP:0000023',
          'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010|COMP:0000024',
          'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009|COMP:0000025',
          'ease of harvest assessment 1-3|CO_334:0000225||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010|COMP:0000026',
          'ease of harvest assessment 1-3|CO_334:0000225||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009|COMP:0000027',
          'ease of harvest assessment 1-3|CO_334:0000225||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010|COMP:0000028',
          'ease of harvest assessment 1-3|CO_334:0000225||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009|COMP:0000029'
        ], 'test save composed terms 3');

my $traits3_duplicate = SGN::Model::Cvterm->get_traits_from_component_categories($t->bcs_schema(), \@allowed_composed_cvs, $composable_cvterm_delimiter, $composable_cvterm_format, {
  object => [77171, 77174],
  attribute => [],
  method => [],
  unit => [],
  trait => [70775,76555],
  tod => [77536],
  toy => [77526,77499],
  gen => [],
});
#print STDERR Dumper $traits3_duplicate;
my $new_traits = $traits3_duplicate->{new_traits};
my $existing_traits = $traits3_duplicate->{existing_traits};
my @check_names;
foreach (@$existing_traits){
    ok($_->[0], 'check that cvterm_id saved');
    push @check_names, $_->[1];
}
is_deeply($new_traits, [], 'check that duplicate traits are not added');
print STDERR Dumper \@check_names;
is_deeply(\@check_names, [
          'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010|COMP:0000022',
          'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009|COMP:0000023',
          'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010|COMP:0000024',
          'anthocyanin pigmentation visual rating 0-3|CO_334:0000103||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009|COMP:0000025',
          'ease of harvest assessment 1-3|CO_334:0000225||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010|COMP:0000026',
          'ease of harvest assessment 1-3|CO_334:0000225||month 10|TIME:0000069||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009|COMP:0000027',
          'ease of harvest assessment 1-3|CO_334:0000225||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem bark|CASSTISS:0000010|COMP:0000028',
          'ease of harvest assessment 1-3|CO_334:0000225||month 1|TIME:0000060||end of day|TIME:0000003||cass lower stem whole|CASSTISS:0000009|COMP:0000029'
        ], 'check that duplicate traits are separated from new_traits');


## Test adding observation variables, traits, methods, scales

my $response;
$mech->post_ok('http://localhost:3010/brapi/v1/token', [ "username"=> "janedoe", "password"=> "secretpw", "grant_type"=> "password" ]);
$response = decode_json $mech->content;
print STDERR Dumper $response;
my $sgn_session_id = $response->{access_token};
print STDERR $sgn_session_id."\n";

my $q = "Select db_id FROM db where name = 'CO_334';";
my $sth = $schema->storage->dbh->prepare($q);
$sth->execute();
my ($db_id) = $sth->fetchrow_array();

$mech->post_ok('http://localhost:3010/ajax/onto/store_trait_method_scale_observation_variable',
    [
        "sgn_session_id"=>$sgn_session_id,
        "selected_observation_variable_db_id"=> $db_id,
        "new_observation_variable_name"=> "new observation variable name",
        "new_observation_variable_definition"=> "new observation variable definition",
        "selected_trait_db_id"=> $db_id,
        "selected_trait_cvterm_id"=> undef,
        "new_trait_name"=> "new trait name",
        "new_trait_definition"=> "new trait definition",
        "selected_method_db_id"=> $db_id,
        "selected_method_cvterm_id"=> undef,
        "new_method_name"=> "new method name",
        "new_method_definition"=> "new method definition",
        "selected_scale_db_id"=> $db_id,
        "selected_scale_cvterm_id"=> undef,
        "new_scale_name"=> "new scale name",
        "new_scale_definition"=> "new scale definition",
        "new_scale_format"=> "",
        "new_scale_minimum"=> "",
        "new_scale_maximum"=> "",
        "new_scale_default"=> "",
        "new_scale_categories"=> ""
    ]
);
$response = decode_json $mech->content;
print STDERR Dumper $response;
ok($response->{success});

$q = "Select cvterm_id FROM cvterm where name = 'new trait name';";
$sth = $schema->storage->dbh->prepare($q);
$sth->execute();
my ($trait_cvterm_id) = $sth->fetchrow_array();

$mech->post_ok('http://localhost:3010/ajax/onto/store_trait_method_scale_observation_variable',
    [
        "selected_observation_variable_db_id"=> $db_id,
        "new_observation_variable_name"=> "new observation variable name 2",
        "new_observation_variable_definition"=> "new observation variable definition 2",
        "selected_trait_db_id"=> $db_id,
        "selected_trait_cvterm_id"=> $trait_cvterm_id,
        "new_trait_name"=> "",
        "new_trait_definition"=> "",
        "selected_method_db_id"=> $db_id,
        "selected_method_cvterm_id"=> "",
        "new_method_name"=> "new method name 2",
        "new_method_definition"=> "new method definition 2",
        "selected_scale_db_id"=> $db_id,
        "selected_scale_cvterm_id"=> "",
        "new_scale_name"=> "new scale name 2",
        "new_scale_definition"=> "new scale definition 2",
        "new_scale_format"=> "",
        "new_scale_minimum"=> "",
        "new_scale_maximum"=> "",
        "new_scale_default"=> "",
        "new_scale_categories"=> ""
    ]
);
$response = decode_json $mech->content;
print STDERR Dumper $response;
ok($response->{success});

$mech->post_ok('http://localhost:3010/ajax/onto/store_ontology_identifier',
    [
        "sgn_session_id"=>$sgn_session_id,
        "ontology_name"=> "NewOntology1",
        "ontology_description"=> "new ontology",
        "ontology_identifier"=> "NOO1",
        "ontology_type"=> "method_ontology",
    ]
);
$response = decode_json $mech->content;
print STDERR Dumper $response;
ok($response->{success});

done_testing();
