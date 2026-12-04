use strict;
use warnings;

use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use SGN::Model::Cvterm;
use CXGN::Pedigree::AddGrafts;

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema();
$schema->txn_begin();

eval {
    my $seed = $schema->resultset('Stock::Stock')->find({ uniquename => 'test_accession1' });
    my $accession_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'accession', 'stock_type')->cvterm_id();
    my @names = ('graft_collision_A+B', 'graft_collision_C', 'graft_collision_A', 'B+graft_collision_C');
    my @parents = map {
        $schema->resultset('Stock::Stock')->create({
            name => $_, uniquename => $_, type_id => $accession_type, organism_id => $seed->organism_id(),
        })
    } @names;
    my $add = CXGN::Pedigree::AddGrafts->new({ schema => $schema, scion => $names[0], rootstock => $names[1] });
    my $first = $add->add_grafts();
    ok(!$first->{errors}{error}, 'first graft is stored');
    my $retry = $add->add_grafts();
    ok(!$retry->{errors}{error}, 'same parents can be uploaded again');
    is($retry->{graft}, $first->{graft}, 'repeat returns the same graft name');

    my $graft = $schema->resultset('Stock::Stock')->find({ uniquename => $first->{graft} });
    my $scion_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'scion_of', 'stock_relationship')->cvterm_id();
    my $rootstock_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'rootstock_of', 'stock_relationship')->cvterm_id();
    my $conflict = CXGN::Pedigree::AddGrafts->new({ schema => $schema, scion => $names[2], rootstock => $names[3] })->add_grafts();
    like($conflict->{errors}{error} // '', qr/already used by a stock that is not this graft/, 'colliding graft name returns an error');
    my $plain = $schema->resultset('Stock::Stock')->create({
        name => 'graft_plain_X+graft_plain_Y', uniquename => 'graft_plain_X+graft_plain_Y', type_id => $accession_type, organism_id => $seed->organism_id(),
    });
    $schema->resultset('Stock::Stock')->create({ name => $_, uniquename => $_, type_id => $accession_type, organism_id => $seed->organism_id() })
        for qw(graft_plain_X graft_plain_Y);
    my $taken = CXGN::Pedigree::AddGrafts->new({ schema => $schema, scion => 'graft_plain_X', rootstock => 'graft_plain_Y' })->add_grafts();
    like($taken->{errors}{error} // '', qr/already used by a stock that is not this graft/, 'a plain accession with the graft name is refused');
    is($schema->resultset('Stock::StockRelationship')->search({ object_id => $plain->stock_id() })->count(), 0, 'the plain accession gets no graft links');
    my $missing = CXGN::Pedigree::AddGrafts->new({ schema => $schema, scion => 'graft_no_such_scion', rootstock => 'graft_plain_Y' })->add_grafts();
    like($missing->{errors}{error} // '', qr/The scion graft_no_such_scion does not exist/, 'a missing scion is named in the error');

    my @links = $schema->resultset('Stock::StockRelationship')->search({ object_id => $graft->stock_id() })->all();
    is_deeply([sort map { $_->type_id().':'.$_->subject_id() } @links],
        [sort ($scion_type.':'.$parents[0]->stock_id(), $rootstock_type.':'.$parents[1]->stock_id())],
        'the graft retains exactly its original scion and rootstock');
};
my $exception = $@;
$schema->txn_rollback();
die $exception if $exception;
done_testing();
