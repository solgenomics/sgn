use strict;
use warnings;

use lib 't/lib';

use Test::More;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Phenotypes::SeparateComposedTraits;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my $dbh = $schema->storage->dbh();
my $class = 'CXGN::Phenotypes::SeparateComposedTraits';

# Everything created here is rolled back at the end, so other tests see the fixture unchanged.
$dbh->begin_work();

my $contains_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'contains', 'relationship')->cvterm_id();
my $composed_cv = $schema->resultset('Cv::Cv')->find_or_create({ name => 'composed_trait' });
my $comp_db = $schema->resultset('General::Db')->find_or_create({ name => 'COMP' });

sub term_id {
    my ($name, $cv_name) = @_;
    return $schema->resultset('Cv::Cvterm')->search({ 'me.name' => $name, 'cv.name' => $cv_name }, { join => 'cv' })->first->cvterm_id();
}
my $dm = term_id('dry matter content percentage', 'cassava_trait');    # trait_ontology
my $adp = term_id('ADP', 'chebi_ontology');                            # attribute_ontology
my $week16 = term_id('week 16', 'cxgn_time_ontology');                 # time_ontology
my $month8 = term_id('month 8', 'cxgn_time_ontology');

sub compose {
    my ($name, $accession, @components) = @_;
    my $dbxref = $schema->resultset('General::Dbxref')->create({ db_id => $comp_db->db_id(), accession => $accession });
    my $term = $schema->resultset('Cv::Cvterm')->create({ name => $name, cv_id => $composed_cv->cv_id(), dbxref_id => $dbxref->dbxref_id() });
    foreach my $component (@components) {
        $schema->resultset('Cv::CvtermRelationship')->create({ subject_id => $component, object_id => $term->cvterm_id(), type_id => $contains_id });
    }
    return "$name|COMP:$accession";
}

my $dm_week16 = compose('dry matter content percentage|ADP|week 16', 'T6331001', $dm, $adp, $week16);
my $dm_month8 = compose('dry matter content percentage|ADP|month 8', 'T6331002', $dm, $adp, $month8);
# A fixture composed trait without a trait_ontology component (object|attribute|unit|time).
my $no_base = 'cass sink leaf|ADP|ug/g|week 16|COMP:0000010';
my $plain = 'fresh root weight|CO_334:0000012';

my $map = $class->component_map($schema, [ $dm_week16, $dm_month8, $no_base, $plain ]);
is_deeply($map, {
    $dm_week16 => { base => 'dry matter content percentage|CO_334:0000092', components => [ [ 'attribute', 'ADP' ], [ 'time', 'week 16' ] ] },
    $dm_month8 => { base => 'dry matter content percentage|CO_334:0000092', components => [ [ 'attribute', 'ADP' ], [ 'time', 'month 8' ] ] },
}, 'components are typed by their cv; terms without a trait component and plain traits are not split');

my @matrix = (
    [ 'studyName', 'observationUnitName', $dm_week16, $dm_month8, $no_base, $plain, 'notes' ],
    [ 'trial1', 'plot1', 30.1, 35.2, 4, 12, '' ],
    [ 'trial1', 'plot2', 31.5, undef, undef, 13, 'lodged' ],
);
my @out = $class->separate_matrix($schema, \@matrix);
is_deeply(\@out, [
    [ 'studyName', 'observationUnitName', 'attribute', 'time', 'dry matter content percentage|CO_334:0000092', $no_base, $plain, 'notes' ],
    [ 'trial1', 'plot1', 'ADP', 'week 16', 30.1, undef, undef, '' ],
    [ 'trial1', 'plot2', 'ADP', 'week 16', 31.5, undef, undef, 'lodged' ],
    [ 'trial1', 'plot1', 'ADP', 'month 8', 35.2, undef, undef, '' ],
    [ 'trial1', 'plot1', '', '', undef, 4, 12, '' ],
    [ 'trial1', 'plot2', '', '', undef, undef, 13, 'lodged' ],
], 'separate_matrix reshapes a matrix read from the database');

$dbh->rollback();

done_testing();
