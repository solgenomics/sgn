
=head1 NAME

t/unit_fixture/CXGN/BrAPI/v2/VariablesSearchValues.t - /brapi/v2/variables filters are data, not SQL

=head1 DESCRIPTION

CXGN::BrAPI::v2::ObservationVariables::search builds the WHERE text that
get_query() runs. Request values (text filters and id lists) must not
change that text: an always-true value matches nothing and a quote does
not break the query. Real values still find variables.

=cut

use strict;
use warnings;
use Test::More;
use Catalyst::Test 'SGN';
use CXGN::BrAPI::v2::ObservationVariables;

my (undef, $context) = ctx_request('/');
ok($context, 'fixture provides a Catalyst context') or BAIL_OUT('No fixture context');
my $schema = $context->dbic_schema('Bio::Chado::Schema', undef);
my $dbh = $schema->storage->dbh;
my ($database) = $dbh->selectrow_array('SELECT current_database()');
BAIL_OUT('Refusing a non-fixture database')
    unless defined($database) && $database =~ /\Atest_db_[0-9_]+\z/;

# a real observation variable of the fixture, with its ontology
my ($name, $db_name, $accession) = $dbh->selectrow_array(q{
    SELECT cvterm.name, db.name, dbxref.accession
      FROM cvterm JOIN dbxref USING (dbxref_id) JOIN db USING (db_id)
      JOIN cvterm_relationship rel ON rel.subject_id = cvterm.cvterm_id
      JOIN cvterm reltype ON reltype.cvterm_id = rel.type_id AND reltype.name = 'VARIABLE_OF'
     WHERE cvterm.name !~ '[''\\\\]'
     ORDER BY cvterm.cvterm_id LIMIT 1});
ok($name, 'fixture has an observation variable') or BAIL_OUT('No observation variable in the fixture');

my %schemas = (
    bcs_schema => $schema,
    metadata_schema => $context->dbic_schema('CXGN::Metadata::Schema', undef),
    phenome_schema => $context->dbic_schema('CXGN::Phenome::Schema', undef),
    people_schema => $context->dbic_schema('CXGN::People::Schema', undef),
    page_size => 1000, page => 0, status => [],
);

sub search {
    my ($class, $inputs) = @_;
    my $response = eval { $class->new({ %schemas, ($class =~ /v2/ ? (context => $context) : ()) })->search($inputs, $context) };
    return { error => $@ || 'no response' } unless $response;
    return { names => [ map { $_->{observationVariableName} // $_->{name} } @{ $response->{result}{data} || [] } ] };
}

my $always_true = "x' OR '1'='1";
my $quote = "it's";

# v2: /brapi/v2/variables
my $v2 = 'CXGN::BrAPI::v2::ObservationVariables';
for my $case (
    [ datatypes => [$always_true] ],
    [ externalReferenceSources => [$always_true] ],
    [ externalReferenceIds => ["x:$always_true"] ],
    [ ontologyDbIds => ['1 OR 1=1'] ],
    [ externalReferenceSources => [$quote] ],
    [ observationVariableDbIds => ['1) OR (1=1'] ],
    [ traitDbIds => ['1) OR (1=1'] ],
) {
    my $result = search($v2, { @$case });
    is($result->{error}, undef, "v2 $case->[0] '$case->[1][0]': the query runs");
    is(scalar(@{ $result->{names} || [] }), 0, "v2 $case->[0] '$case->[1][0]': matches nothing");
}
my $db_id = $dbh->selectrow_array('SELECT db_id FROM db WHERE name = ?', undef, $db_name);
my $by_db = search($v2, { ontologyDbIds => [$db_id] });
ok(!$by_db->{error} && @{ $by_db->{names} || [] }, 'v2: a real ontology id still finds variables') or diag explain $by_db;
my ($variable_id) = $dbh->selectrow_array('SELECT cvterm_id FROM cvterm WHERE name = ?', undef, $name);
my $by_id = search($v2, { observationVariableDbIds => [$variable_id] });
ok(!$by_id->{error} && grep({ index($_, "$name|") == 0 } @{ $by_id->{names} || [] }), 'v2: a real variable id still finds the variable') or diag explain $by_id;

done_testing();
