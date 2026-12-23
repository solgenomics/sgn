use strict;
use warnings;

use lib 't/lib';
use Test::More;
use Bio::Chado::Schema;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Pedigree::AddProgeniesExistingAccessions;

# Two existing progeny uploads stored at the same moment must not put one accession
# into two crosses. The first store keeps its transaction open; the second store runs
# on its own connection with a short lock timeout, so the test cannot hang.
# The rows are committed, so the test deletes them at the end.

my $fixture = SGN::Test::Fixture->new();
my $first = $fixture->bcs_schema();
my $dbh = $fixture->dbh();
my $config = $fixture->config();
my $dsn = 'dbi:Pg:database='.$config->{dbname}.';host='.$config->{dbhost}.';port=5432';
my $second = Bio::Chado::Schema->connect($dsn, $config->{dbuser}, $config->{dbpass},
    { on_connect_do => ["SET lock_timeout = '2s'"] });

my $cross_type = SGN::Model::Cvterm->get_cvterm_row($first, 'cross', 'stock_type')->cvterm_id();
my $accession_type = SGN::Model::Cvterm->get_cvterm_row($first, 'accession', 'stock_type')->cvterm_id();
my $offspring_type = SGN::Model::Cvterm->get_cvterm_row($first, 'offspring_of', 'stock_relationship')->cvterm_id();
my $female_type = SGN::Model::Cvterm->get_cvterm_row($first, 'female_parent', 'stock_relationship')->cvterm_id();
my $organism_id = $first->resultset('Organism::Organism')->first()->organism_id();
my $suffix = join('_', time, $$);

my %stock;
for my $spec ([cross_a => $cross_type], [cross_b => $cross_type], [parent_a => $accession_type],
    [parent_b => $accession_type], [progeny => $accession_type]) {
    my ($key, $type) = @$spec;
    my $name = "parallel_progeny_${key}_$suffix";
    $stock{$key} = $first->resultset('Stock::Stock')->create({
        organism_id => $organism_id, name => $name, uniquename => $name, type_id => $type,
    });
}
for my $letter (qw(a b)) {
    $first->resultset('Stock::StockRelationship')->create({
        object_id => $stock{"cross_$letter"}->stock_id(),
        subject_id => $stock{"parent_$letter"}->stock_id(),
        type_id => $female_type,
    });
}
my @ids = map { $_->stock_id() } values %stock;
my $progeny_id = $stock{progeny}->stock_id();
my $progeny_name = $stock{progeny}->uniquename();

sub store {
    my ($schema, $cross) = @_;
    return CXGN::Pedigree::AddProgeniesExistingAccessions->new({
        chado_schema => $schema,
        cross_name => $cross->uniquename(),
        progeny_names => [$progeny_name],
    })->add_progenies_existing_accessions(0);
}

# Count committed links on a third connection.
sub committed_links {
    my ($type) = @_;
    my ($count) = $dbh->selectrow_array(
        'SELECT count(*) FROM public.stock_relationship WHERE subject_id = ? AND type_id = ?',
        undef, $progeny_id, $type);
    return $count;
}
sub committed_female_parents {
    my ($count) = $dbh->selectrow_array(
        'SELECT count(*) FROM public.stock_relationship WHERE object_id = ? AND type_id = ?',
        undef, $progeny_id, $female_type);
    return $count;
}

my $ok = eval {
    $first->txn_begin();
    is_deeply(store($first, $stock{cross_a}), {}, 'first store succeeds and its transaction stays open');

    my $parallel = store($second, $stock{cross_b});
    ok($parallel->{error}, 'a store of the same accession at the same moment is not saved')
        or diag explain $parallel;

    $first->txn_commit();
    is(committed_links($offspring_type), 1, 'the accession belongs to one cross');
    is(committed_female_parents(), 1, 'the accession has one female parent');

    is(store($second, $stock{cross_b})->{error}, "Accession $progeny_name already belongs to a different cross.",
        'the same store after the first one commits is refused');
    is(committed_links($offspring_type), 1, 'the refused store adds no cross link');
    1;
};
diag("Test died: $@") unless $ok;
ok($ok, 'scenario ran to the end');

# Clean up the committed rows, also after a failure.
$first->txn_rollback() if $first->storage->transaction_depth();
my $in = join(',', ('?') x @ids);
$dbh->do("DELETE FROM public.stock_relationship WHERE subject_id IN ($in) OR object_id IN ($in)",
    undef, @ids, @ids);
$dbh->do("DELETE FROM public.stock WHERE stock_id IN ($in)", undef, @ids);
my ($left) = $dbh->selectrow_array("SELECT count(*) FROM public.stock WHERE stock_id IN ($in)", undef, @ids);
is($left, 0, 'cleanup removed the test stocks');
$second->storage->disconnect();

done_testing();
