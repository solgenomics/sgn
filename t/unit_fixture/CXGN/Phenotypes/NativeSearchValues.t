# Checks that the Native phenotype search treats filter values as data:
# names and search words with apostrophes are legitimate input and must not
# break the query, and malformed IDs or numbers fail with a clear message.

use strict;
use warnings;

use lib 't/lib';
use Test::More;
use SGN::Test::Fixture;
use CXGN::Phenotypes::SearchFactory;
use CXGN::Phenotypes::Search::Native;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema();
my $trial_id = 139;

sub native_search {
    my %args = @_;
    return CXGN::Phenotypes::SearchFactory->instantiate('Native', {
        bcs_schema => $schema,
        data_level => 'plot',
        trial_list => [ $trial_id ],
        %args,
    });
}

sub search_rows {
    return native_search(@_)->search();
}

sub row_keys {
    my $rows = shift;
    return [ sort map { ($_->{obsunit_stock_id} // '') . ':' . ($_->{phenotype_id} // '') } @$rows ];
}

my $all = search_rows();
ok(scalar(@$all) > 0, "baseline search of trial $trial_id returns rows");

# location_list
my $location_id = $all->[0]->{location_id};
ok($location_id, "baseline rows carry a location id");
my $by_location = search_rows(location_list => [ $location_id ]);
is_deeply(row_keys($by_location), row_keys($all), "location filter on the trial location returns the same rows");
my $by_location_extra = search_rows(location_list => [ $location_id, 999999999 ]);
is_deeply(row_keys($by_location_extra), row_keys($by_location), "extra unknown location id does not change the rows");
eval { search_rows(location_list => [ $location_id, "O'Brien Farm" ]) };
like($@, qr/location_list/, "location_list accepts only location ids (name rejected by the type constraint)");

# year_list
my $year = $all->[0]->{year};
ok($year, "baseline rows carry a year");
my $by_year = search_rows(year_list => [ $year ]);
is_deeply(row_keys($by_year), row_keys($all), "year filter on the trial year returns the same rows");
my $by_year_extra = search_rows(year_list => [ $year, 1899 ]);
is_deeply(row_keys($by_year_extra), row_keys($by_year), "extra unknown year does not change the rows");

# trait_contains
my ($trait_row) = grep { defined($_->{trait_name}) && $_->{trait_name} =~ m/^([a-z]{3,})/ } @$all;
ok($trait_row, "baseline rows include a trait with a lowercase name");
my ($trait_word) = $trait_row->{trait_name} =~ m/^([a-z]{3,})/;
my $expected_trait_rows = [ grep { defined($_->{trait_name}) && index($_->{trait_name}, $trait_word) >= 0 } @$all ];
my $by_trait = search_rows(trait_contains => [ $trait_word ]);
ok(scalar(@$by_trait) > 0, "trait_contains '$trait_word' returns rows");
is_deeply(row_keys($by_trait), row_keys($expected_trait_rows), "trait_contains '$trait_word' returns the matching rows");

my $by_apostrophe_trait;
my $ok = eval { $by_apostrophe_trait = search_rows(trait_contains => [ "o'brien's weight" ]); 1 };
ok($ok, "trait_contains with an apostrophe runs without error") or diag($@);
is(scalar(@{$by_apostrophe_trait || []}), 0, "trait_contains with an apostrophe matches no fixture trait");

my $by_trait_and_apostrophe;
$ok = eval { $by_trait_and_apostrophe = search_rows(trait_contains => [ $trait_word, "x' OR '1'='1" ]); 1 };
ok($ok, "trait_contains with quote characters runs without error") or diag($@);
is(scalar(@{$by_trait_and_apostrophe || []}), 0, "quote characters in trait_contains are matched as text");

# observation_id_list
my @phenotype_ids = (sort { $a <=> $b } grep { defined } map { $_->{phenotype_id} } @$all)[0, 1];
my $by_observation = search_rows(observation_id_list => [ map { "$_" } @phenotype_ids ]);
is_deeply([ sort { $a <=> $b } map { $_->{phenotype_id} } @$by_observation ], \@phenotype_ids, "observation_id_list returns exactly the requested observations");

# integer ID lists
eval { search_rows(trial_list => [ "139 OR 1=1" ]) };
like($@, qr/trial_list/, "trial_list rejects a non-integer id at construction");

# An ID list changed after construction is not checked again by the type
# constraint (trial_list values also pass through CXGN::Trial::TrialLayout
# first), so check the SQL helper through program_list.
my $program_id = $all->[0]->{breeding_program_id};
my $by_program = search_rows(program_list => [ $program_id ]);
is_deeply(row_keys($by_program), row_keys($all), "program filter on the trial program returns the same rows");
my $search = native_search(program_list => [ $program_id ]);
push @{$search->program_list}, "1) OR (1=1";
eval { $search->search() };
like($@, qr/ID lists must contain only integer database IDs/, "non-integer id added to program_list dies with a clear message");
unlike($@, qr/OR \(1=1/, "the error message does not echo the rejected value");

is(CXGN::Phenotypes::Search::Native::_sql_from_arrayref([ ' 12 ', '13', -4 ]), '12,13,-4', "_sql_from_arrayref accepts integers with surrounding whitespace");

# numeric filters
eval { search_rows(phenotype_min_value => 'abc') };
like($@, qr/phenotype_min_value must be a number/, "non-numeric phenotype_min_value dies with a clear message");
eval { search_rows(phenotype_max_value => "1; select 1") };
like($@, qr/phenotype_max_value must be a number/, "non-numeric phenotype_max_value dies with a clear message");

my @numeric_values = sort { $a <=> $b } grep { defined($_) && m/^-?[0-9]+(\.[0-9]+)?$/ } map { $_->{phenotype_value} } @$all;
ok(scalar(@numeric_values) > 1, "baseline rows include numeric values");
my $min = $numeric_values[int(scalar(@numeric_values) / 2)];
my $by_min = search_rows(phenotype_min_value => "$min");
ok(scalar(@$by_min) > 0, "phenotype_min_value $min returns rows");
ok(!(grep { $_->{phenotype_value} < $min } @$by_min), "all rows are at or above phenotype_min_value");
my $by_range = search_rows(phenotype_min_value => "$numeric_values[0]", phenotype_max_value => "$min");
ok(scalar(@$by_range) > 0, "phenotype min/max range returns rows");
ok(!(grep { $_->{phenotype_value} < $numeric_values[0] || $_->{phenotype_value} > $min } @$by_range), "all rows are inside the min/max range");

# limit / offset
my $limited = search_rows(limit => 2);
is(scalar(@$limited), 2, "limit 2 returns two rows");
eval { search_rows(limit => -1) };
like($@, qr/limit must be a non-negative integer/, "negative limit dies with a clear message");

done_testing();
