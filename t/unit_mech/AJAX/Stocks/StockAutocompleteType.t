use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use JSON;
use URI;
use SGN::Model::Cvterm;

# /ajax/stock/stock_autocomplete takes an optional stock_type_id filter.
# It must be a number and must not become part of the SQL text.

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $plot_type_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'plot', 'stock_type')->cvterm_id();

my $mech = Test::WWW::Mechanize->new;

sub autocomplete {
    my %params = @_;
    my $uri = URI->new('http://localhost:3010/ajax/stock/stock_autocomplete');
    $uri->query_form(%params);
    $mech->get_ok($uri, 'request ' . join(', ', map { "$_=$params{$_}" } sort keys %params));
    return decode_json($mech->content);
}

my $all = autocomplete(term => 'UG12000');
ok((grep { $_ eq 'UG120001' } @$all), 'without a type, accessions are listed');

my $plots = autocomplete(term => 'UG12000', stock_type_id => $plot_type_id);
ok(@$plots > 0, 'the plot type returns plots');
ok(!(grep { $_ eq 'UG120001' } @$plots), 'the plot type leaves accessions out');

my $union = autocomplete(term => 'zzzz', stock_type_id => '0 UNION SELECT username FROM sgn_people.sp_person --');
is_deeply($union, { error => 'stock_type_id must be a number.' }, 'SQL text in stock_type_id is refused');

my $or = autocomplete(term => 'UG12000', stock_type_id => "$plot_type_id OR 1=1");
is_deeply($or, { error => 'stock_type_id must be a number.' }, 'a condition in stock_type_id is refused');

done_testing();
