# BrAPI v2 PUT /observationunits must not give a plot a plot number that another plot of the trial
# has, the cached layout of the trial must show the new plot numbers, and the plants of a plot
# must get its new block and replicate.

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
        my $layout = trial_layout()->generate_and_cache_layout();
        print STDERR "# after the test: plot numbers ".join(',', map { plot_number($plot{$_}) } sort keys %plot).", plots in the layout ".scalar(keys %$layout)."\n";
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

# a plant of test_trial23, with the copies of the plot number, block and replicate that a new plant gets
my %t = map { $_->[0] => SGN::Model::Cvterm->get_cvterm_row($schema, $_->[0], $_->[1])->cvterm_id() }
    [ 'plant', 'stock_type' ], [ 'plant_of', 'stock_relationship' ], [ 'plot_of', 'stock_relationship' ], [ 'field_layout', 'experiment_type' ],
    [ 'block', 'stock_property' ], [ 'replicate', 'stock_property' ], [ 'plot number', 'stock_property' ], [ 'plant_index_number', 'stock_property' ];
sub prop { my $p = $schema->resultset('Stock::Stockprop')->find({ stock_id => $_[0], type_id => $t{$_[1]} }); return $p ? $p->value : undef; }
my %old_position = map { $_ => prop($plot{3}, $_) } ('block', 'replicate');
diag("before the test: plot numbers ".join(',', map { $number{$_} } sort keys %plot).", plots in the layout $plots_in_layout, test_trial23 block/replicate ".join(',', map { $old_position{$_} // 'none' } 'block', 'replicate'));
my $plot3 = $schema->resultset('Stock::Stock')->find({ stock_id => $plot{3} });
my $plant = $schema->resultset('Stock::Stock')->create({ uniquename => "plot_number_test_plant_$$", name => "plot_number_test_plant_$$", organism_id => $plot3->organism_id, type_id => $t{plant} });
END {
    if ($plant) {
        foreach my $type (keys %old_position) {
            my $props = $schema->resultset('Stock::Stockprop')->search({ stock_id => $plot{3}, type_id => $t{$type} });
            defined $old_position{$type} ? $props->update({ value => $old_position{$type} }) : $props->delete;
        }
        eval { $plant->delete };   # clean_up_db may have removed it already
        print STDERR "# after the test: test_trial23 block/replicate ".join(',', map { prop($plot{3}, $_) // 'none' } 'block', 'replicate')
            .", test plants left ".$schema->resultset('Stock::Stock')->search({ uniquename => { like => 'plot_number_test_plant_%' } })->count."\n";
    }
}
my $accession_id = $schema->resultset('Stock::StockRelationship')->find({ subject_id => $plot{3}, type_id => $t{plot_of} })->object_id;
$schema->resultset('Stock::StockRelationship')->create({ subject_id => $plot{3}, object_id => $plant->stock_id, type_id => $t{plant_of} });
$schema->resultset('Stock::StockRelationship')->create({ subject_id => $plant->stock_id, object_id => $accession_id, type_id => $t{plant_of} });
$schema->resultset('Stock::Stockprop')->create({ stock_id => $plant->stock_id, type_id => $t{$_}, value => prop($plot{3}, $_), rank => 0 }) for grep { defined prop($plot{3}, $_) } ('block', 'replicate', 'plot number');
$schema->resultset('Stock::Stockprop')->create({ stock_id => $plant->stock_id, type_id => $t{plant_index_number}, value => 1, rank => 0 });
my $layout_link = $schema->resultset('NaturalDiversity::NdExperimentStock')->search({ 'me.stock_id' => $plot{3}, 'nd_experiment.type_id' => $t{field_layout} }, { join => 'nd_experiment' })->first;
$schema->resultset('NaturalDiversity::NdExperimentStock')->create({ nd_experiment_id => $layout_link->nd_experiment_id, stock_id => $plant->stock_id, type_id => $layout_link->type_id });

$resp = $ua->put("$base/brapi/v2/observationunits/$plot{3}", Content => encode_json({ observationUnitPosition => { observationLevel => { levelName => 'plot', levelCode => '9003' },
    observationLevelRelationships => [ { levelName => 'block', levelCode => '91' }, { levelName => 'rep', levelCode => '92' } ] } }));
ok($resp->is_success, 'a new plot number, block and replicate of a plot are accepted') or diag($resp->decoded_content);
is(prop($plot{3}, 'block'), '91', 'the plot has the new block');
is(prop($plant->stock_id, 'block'), '91', 'and so has its plant');
is(prop($plant->stock_id, 'replicate'), '92', 'the plant has the new replicate');
is(prop($plant->stock_id, 'plot number'), '9003', 'and the new plot number');
$resp = $ua->get("$base/brapi/v2/observationunits/".$plant->stock_id);
my %level = map { $_->{levelName} => $_->{levelCode} } @{ decode_json($resp->decoded_content)->{result}->{observationUnitPosition}->{observationLevelRelationships} || [] };
is_deeply([ @level{'block', 'rep'} ], [ '91', '92' ], 'BrAPI shows the new block and replicate for the plant');

$f->clean_up_db();

done_testing();
