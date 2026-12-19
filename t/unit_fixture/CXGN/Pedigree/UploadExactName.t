use strict;
use warnings;

use lib 't/lib';

use File::Temp qw(tempfile);
use Test::More;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Pedigree::AddPedigrees;
use CXGN::Pedigree::ParseUpload;

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema();
my $accession_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'accession', 'stock_type')->cvterm_id();
my $synonym_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'stock_synonym', 'stock_property')->cvterm_id();
my $organism_id = $schema->resultset('Organism::Organism')->first()->organism_id();
my ($female_name, $male_name, $progeny_name) = qw(X_name_test X_name_test_alias_stock X_name_test_progeny);

my ($file, $filename) = tempfile(SUFFIX => '.csv', TMPDIR => 1, UNLINK => 1);
print {$file} "progeny name,female parent accession,male parent accession,type\n";
print {$file} "$progeny_name,$female_name,$male_name,biparental\n";
close $file or die "Cannot close $filename: $!";

$schema->txn_begin();
my $completed = eval {
    # Keep the fixture's stock and stock property sequences at their original positions.
    my $stock_id = -1;
    my ($female, $male, $progeny) = map {
        $schema->resultset('Stock::Stock')->create({
            stock_id => $stock_id--,
            name => $_, uniquename => $_, type_id => $accession_id,
            organism_id => $organism_id, is_obsolete => 0,
        });
    } ($female_name, $male_name, $progeny_name);

    my $stockprops = $schema->resultset('Stock::Stockprop');
    $stockprops->create({
        stockprop_id => -1, stock_id => $male->stock_id(), type_id => $synonym_id, value => $female_name, rank => 0,
    });
    # Reciprocal synonyms make one of the two parent links wrong on master
    # regardless of which parent row PostgreSQL returns last.
    $stockprops->create({
        stockprop_id => -2, stock_id => $female->stock_id(), type_id => $synonym_id, value => $male_name, rank => 0,
    });

    my $parser = CXGN::Pedigree::ParseUpload->new(chado_schema => $schema, filename => $filename);
    $parser->load_plugin('PedigreesGeneric');
    my $parsed = $parser->parse();
    ok($parsed && !$parsed->{pedigree_check}, 'Upload verification accepts the exact parent names');
    die 'Pedigree upload could not be parsed' unless $parsed;

    my $upload = CXGN::Pedigree::AddPedigrees->new(schema => $schema);
    $upload->set_pedigrees($upload->generate_pedigrees($parsed->{pedigree_data}));
    is($upload->add_pedigrees()->{error}, undef, 'Pedigree upload stores the parent links');

    for my $parent ([female_parent => $female], [male_parent => $male]) {
        my ($role, $stock) = @$parent;
        my $role_id = SGN::Model::Cvterm->get_cvterm_row($schema, $role, 'stock_relationship')->cvterm_id();
        my $link = $schema->resultset('Stock::StockRelationship')->find({
            type_id => $role_id, object_id => $progeny->stock_id(),
        });
        is($link ? $link->subject_id() : undef, $stock->stock_id(), "$role uses the exact uniquename");
    }
    1;
};
my $error = $@;
$schema->txn_rollback();
die $error unless $completed;

done_testing();
