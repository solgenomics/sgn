use strict;
use warnings;

# Tests SGN::Model::solGS::solGS::get_lists_with_trials: the lists whose
# cached analysis data depends on the given trials, i.e. trials lists naming
# the trials and plots lists with plots of the trials. Also checks the
# sgn_people.list_item indexes (db/00213/AddListItemIndexes.pm) it relies on.

use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use CXGN::List;
use SGN::Model::solGS::solGS;

my $f = SGN::Test::Fixture->new();
END { if ($f) { $f->clean_up_db(); undef $f; } }

my $model = SGN::Model::solGS::solGS->new({
    schema        => $f->bcs_schema,
    people_schema => $f->people_schema,
});

# trials 139 (Kasese solgs trial) and 141 (trial2 NaCRRI)
my @plots_139 = ('KASESE_TP2013_1000', 'KASESE_TP2013_1001');
my @plots_141 = ('UG120001_block:1_plot:TP1_2012_NaCRRI', 'UG120002_block:1_plot:TP2_2012_NaCRRI');

sub create_list {
    my ($name, $type, $items) = @_;

    my $list_id = CXGN::List::create_list($f->dbh, "lists_with_trials_$name", 'test', 41);
    my $list = CXGN::List->new({ dbh => $f->dbh, list_id => $list_id });
    $list->type($type);
    $list->add_bulk($items);

    return $list_id;
}

my %list = (
    trials_139         => create_list('trials_139', 'trials', ['Kasese solgs trial']),
    trials_139_141     => create_list('trials_139_141', 'trials', ['Kasese solgs trial', 'trial2 NaCRRI']),
    plots_141          => create_list('plots_141', 'plots', [@plots_141]),
    plots_139_141      => create_list('plots_139_141', 'plots', [@plots_139, @plots_141]),
    accessions         => create_list('accessions', 'accessions', ['UG120001', 'Kasese solgs trial']),
    plots_named_trials => create_list('plots_named_trials', 'plots', ['Kasese solgs trial']),
    unknown_trial      => create_list('unknown_trial', 'trials', ['no such trial']),
);

sub lists_of {
    my ($trial_ids) = @_;

    my $list_ids = $model->get_lists_with_trials($trial_ids);
    my %test_lists = reverse %list;

    return [ sort map { $test_lists{$_} } grep { $test_lists{$_} } @$list_ids ], $list_ids;
}

my ($lists, $all) = lists_of([139]);
is_deeply($lists, [sort qw(trials_139 trials_139_141 plots_139_141)], 'lists with trial 139');

($lists, $all) = lists_of([141]);
is_deeply($lists, [sort qw(trials_139_141 plots_141 plots_139_141)], 'lists with trial 141');

($lists, $all) = lists_of([139, 141]);
is_deeply($lists, [sort qw(trials_139 trials_139_141 plots_141 plots_139_141)], 'lists with trials 139 or 141');
is_deeply($all, [sort { $a <=> $b } @$all], 'list ids are sorted');
my %seen;
is_deeply([grep { $seen{$_}++ } @$all], [], 'list ids are unique');

($lists, $all) = lists_of([999999999]);
is_deeply($all, [], 'no lists for an unknown trial');

is_deeply($model->get_lists_with_trials([]), [], 'no lists without trials');

my $indexes = $f->dbh->selectall_hashref(
    "SELECT c.relname AS index_name, am.amname, pg_get_indexdef(i.indexrelid) AS definition, i.indisvalid
       FROM pg_index i
       JOIN pg_class c ON c.oid = i.indexrelid
       JOIN pg_am am ON am.oid = c.relam
      WHERE i.indrelid = 'sgn_people.list_item'::regclass",
    'index_name'
);

ok($indexes->{list_item_list_id_idx}, 'list_item list_id index exists');
like($indexes->{list_item_list_id_idx}{definition} // '', qr/\(list_id\)/, 'list_id index is on list_id');
ok($indexes->{list_item_list_id_idx}{indisvalid}, 'list_id index is valid');

ok($indexes->{list_item_content_idx}, 'list_item content index exists');
is($indexes->{list_item_content_idx}{amname}, 'hash', 'content index is a hash index');
like($indexes->{list_item_content_idx}{definition} // '', qr/\(content\)/, 'content index is on content');
ok($indexes->{list_item_content_idx}{indisvalid}, 'content index is valid');

done_testing();
