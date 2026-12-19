# BrAPI v2 PUT /observationunits must not give a plot a plot number that another plot of the trial
# has, and the cached layout of the trial must show the new plot numbers.

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use LWP::UserAgent;
use JSON::XS;
use SGN::Model::Cvterm;
use CXGN::Trial::TrialLayout;

my $f = SGN::Test::Fixture->new();
my $schema = $f->bcs_schema;
my $base = 'http://localhost:3010';

my $mech = Test::WWW::Mechanize->new;
$mech->post_ok("$base/brapi/v1/token", [ username => 'janedoe', password => 'secretpw', grant_type => 'password' ], 'login');
my $ua = LWP::UserAgent->new;
$ua->default_header('Content-Type' => 'application/json');
$ua->default_header('Authorization' => 'Bearer '.decode_json($mech->content)->{access_token});

my $trial_id = $schema->resultset('Project::Project')->find({ name => 'test_trial' })->project_id();
my $plot_number_type = SGN::Model::Cvterm->get_cvterm_row($schema, 'plot number', 'stock_property')->cvterm_id();
my %plot = map { $_ => $schema->resultset('Stock::Stock')->find({ uniquename => "test_trial2$_" })->stock_id } 1 .. 3;

sub plot_number { return $schema->resultset('Stock::Stockprop')->find({ stock_id => shift, type_id => $plot_number_type })->value; }
sub trial_layout { return CXGN::Trial::TrialLayout->new({ schema => $schema, trial_id => $trial_id, experiment_type => 'field_layout' }); }
sub layout { return trial_layout()->get_design(); }
sub unit { return { observationUnitPosition => { observationLevel => { levelName => 'plot', levelCode => shift } } }; }

my %number = map { $_ => plot_number($plot{$_}) } keys %plot;
my $plots_in_layout = scalar(keys %{trial_layout()->generate_and_cache_layout()});

# the plots get their numbers back also when a test fails
END {
    if (%number) {
        $schema->resultset('Stock::Stockprop')->update_or_create({ stock_id => $plot{$_}, type_id => $plot_number_type, rank => 0, value => $number{$_} }, { key => 'stockprop_c1' }) for keys %number;
        trial_layout()->generate_and_cache_layout();
    }
}

my $resp = $ua->put("$base/brapi/v2/observationunits/$plot{1}", Content => encode_json(unit($number{2})));
is($resp->code, 422, 'a plot number of another plot of the trial is refused');
my $taken = $number{2};
like($resp->decoded_content, qr/Plot number '\Q$taken\E' already exists/, 'and the client is told why');
is(plot_number($plot{1}), $number{1}, 'the plot keeps its number');

$resp = $ua->put("$base/brapi/v2/observationunits/$plot{1}", Content => encode_json(unit($number{1})));
ok($resp->is_success, 'a plot may be sent with its own number') or diag($resp->decoded_content);

$resp = $ua->put("$base/brapi/v2/observationunits/$plot{1}", Content => encode_json(unit('9001')));
ok($resp->is_success, 'a free plot number is accepted') or diag($resp->decoded_content);
is(plot_number($plot{1}), '9001', 'and stored');
my $layout = layout();
is($layout->{9001}->{plot_id}, $plot{1}, 'the cached layout has the plot under its new number');
ok(!exists $layout->{ $number{1} }, 'and not under the old one');
is(scalar(keys %$layout), $plots_in_layout, 'no plot is missing from the layout');

$resp = $ua->put("$base/brapi/v2/observationunits", Content => encode_json({ $plot{1} => unit($number{2}), $plot{2} => unit('9001') }));
ok($resp->is_success, 'two plots of a request may swap their numbers') or diag($resp->decoded_content);
is(plot_number($plot{1}), $number{2}, 'the first plot has the number of the second');
is(plot_number($plot{2}), '9001', 'the second plot has the number of the first');

$resp = $ua->put("$base/brapi/v2/observationunits", Content => encode_json({ $plot{1} => unit('9002'), $plot{3} => unit('9002') }));
is($resp->code, 422, 'two plots of a request with the same new number are refused');
is(plot_number($plot{1}), $number{2}, 'the first plot keeps its number');
is(plot_number($plot{3}), $number{3}, 'the other plot keeps its number');

$resp = $ua->put("$base/brapi/v2/observationunits", Content => encode_json({ $plot{1} => unit($number{1}), $plot{2} => unit($number{2}) }));
ok($resp->is_success, 'the plots get their numbers back') or diag($resp->decoded_content);
$layout = layout();
is($layout->{ $number{$_} }->{plot_id}, $plot{$_}, "test_trial2$_ is in the layout under its number") for keys %plot;
is(scalar(keys %$layout), $plots_in_layout, 'the layout has all plots');

$f->clean_up_db();

done_testing();
