use strict;
use warnings;

use lib 't/lib';
use Test::More;
use File::Temp qw(tempdir);
use Excel::Writer::XLSX;
use Text::CSV;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Phenotypes::ParseUpload;
use CXGN::Phenotypes::StorePhenotypes;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my $directory = tempdir(CLEANUP => 1);
$schema->storage->auto_savepoint(1);
my $txn = $schema->txn_scope_guard();

my ($single, $multiple) = map { SGN::Model::Cvterm->get_cvterm_row($schema, $_, 'cassava_trait') }
    ('fresh root weight', 'dry matter content percentage');
$multiple->create_related('cvtermprops', {
    type_id => SGN::Model::Cvterm->get_cvterm_row($schema, 'trait_repeat_type', 'trait_property')->cvterm_id(),
    value => 'multiple',
});

# Both writers put every value of the same plot in its own row.
sub write_csv {
    my ($file, $plot, $trait, @values) = @_;
    my $csv = Text::CSV->new({ eol => "\n", always_quote => 1 });
    open(my $out, '>', $file) or die "Cannot write $file: $!";
    $csv->print($out, [qw(studyYear studyDbId studyName studyDesign locationDbId locationName germplasmDbId germplasmName
        germplasmSynonyms observationLevel observationUnitDbId observationUnitName replicate blockNumber plotNumber), $trait]);
    $csv->print($out, [('') x 11, $plot, ('') x 3, $_]) for @values;
    close($out) or die "Cannot close $file: $!";
}

sub write_data_collector {
    my ($file, $plot, $trait, @values) = @_;
    my $book = Excel::Writer::XLSX->new($file);
    my @sheets = map { $book->add_worksheet() } 1 .. 8;
    $sheets[7]->write_row(0, 0, [qw(plot_name accession_name plot_number block_number is_a_control rep_number), $trait]);
    $sheets[7]->write_row($_ + 1, 0, [$plot, 'test_accession1', 1, 1, '', 1, $values[$_]]) for 0 .. $#values;
    $book->close();
}

sub parsed_store {
    my ($type, $file, $timestamps) = @_;
    my $parser = CXGN::Phenotypes::ParseUpload->new();
    is($parser->validate($type, $file, $timestamps, 'plots', $schema), 1, 'the file passes validation');
    my $parsed = $parser->parse($type, $file, $timestamps, 'plots', $schema);
    return CXGN::Phenotypes::StorePhenotypes->new(
        (map { $_ => $f->config->{$_} } qw(basepath dbhost dbname dbuser dbpass composable_validation_check_name)),
        temp_file_nd_experiment_id => "$directory/nd_experiment_ids",
        bcs_schema => $schema, metadata_schema => $f->metadata_schema(), phenome_schema => $f->phenome_schema(),
        user_id => 41, stock_list => $parsed->{units}, trait_list => $parsed->{variables},
        values_hash => $parsed->{data}, has_timestamps => $timestamps,
        metadata_hash => { archived_file => undef, archived_file_type => 'new stock phenotypes',
            operator => 'janedoe', date => '2030-06-01_12:00:00' },
    );
}

for my $format (
    ['phenotype spreadsheet csv', 'csv', \&write_csv, 'test_trial21'],
    ['datacollector spreadsheet', 'xlsx', \&write_data_collector, 'test_trial22'],
) {
    my ($type, $extension, $write, $plot) = @$format;
    subtest $type => sub {
        my $file = "$directory/multiple.$extension";
        $write->($file, $plot, SGN::Model::Cvterm::get_trait_from_cvterm_id($schema, $multiple->cvterm_id(), 'extended'),
            '31,2030-05-20 09:00:00+0000', '33,2030-05-27 09:00:00+0000');
        my $store = parsed_store($type, $file, 1);
        my ($warning, $error) = $store->verify();
        ok(!$error, 'readings on two dates are valid for a "multiple" trait') or diag $error;
        ($error) = $store->store();
        ok(!$error, 'the file is stored') or diag $error;
        is_deeply($schema->storage->dbh->selectcol_arrayref(q{
            SELECT value FROM phenotype JOIN nd_experiment_phenotype USING(phenotype_id)
            JOIN nd_experiment_stock USING(nd_experiment_id) JOIN stock USING(stock_id)
            WHERE stock.uniquename = ? AND cvalue_id = ? AND collect_date > '2030-01-01' ORDER BY collect_date
        }, undef, $plot, $multiple->cvterm_id()), ['31', '33'], 'both readings are stored');

        $file = "$directory/single.$extension";
        $write->($file, $plot, SGN::Model::Cvterm::get_trait_from_cvterm_id($schema, $single->cvterm_id(), 'extended'), '12', '99');
        ($warning) = parsed_store($type, $file, 0)->verify();
        like($warning, qr/$plot has a duplicate value for trait/, 'two readings of a single-value trait give a warning');
    };
}

# Roll back the readings and the repeat type.
undef $txn;
done_testing();
