use strict;
use warnings;

use File::Temp qw(tempfile);
use Test::More;

use lib 't/lib';
use SGN::Test::Fixture;
use CXGN::Trial::ParseUpload;

my $fixture = SGN::Test::Fixture->new();
my $schema = $fixture->bcs_schema();

sub parse_layout {
    my ($schema, $plugin, $weight, $count) = @_;
    my ($file, $filename) = tempfile(SUFFIX => '.csv', UNLINK => 1);

    if ($plugin eq 'TrialGeneric') {
        print {$file} "stock_name,plot_number,block_number,plot_name,seedlot_name,num_seed_per_plot,weight_gram_seed_per_plot\n";
        print {$file} "test_accession1,1,1,weight_upload_single_plot,test_accession1_001,$count,$weight\n";
    } else {
        print {$file} "trial_name,breeding_program,location,year,design_type,description,trial_stock_type,accession_name,plot_number,block_number,plot_name,seedlot_name,num_seed_per_plot,weight_gram_seed_per_plot\n";
        print {$file} "weight_upload_multi,test,test_location,2025,CRD,test,accession,test_accession1,1,1,weight_upload_multi_plot,test_accession1_001,$count,$weight\n";
    }
    close $file or die "Cannot close temporary trial file: $!";

    my $parser = CXGN::Trial::ParseUpload->new({
        chado_schema => $schema,
        filename => $filename,
        trial_name => 'weight_upload_single',
        trial_stock_type => 'accession',
    });
    $parser->load_plugin($plugin);
    my $result = $parser->parse();
    return ($parser, $result);
}

for my $plugin ('TrialGeneric', 'MultipleTrialDesignGeneric') {
    subtest $plugin => sub {
        for my $weight ('1.25', '0.125', '2', '0', '00', '0.0', '') {
            my ($parser, $result) = parse_layout($schema, $plugin, $weight, '3');
            ok(!$parser->has_parse_errors(), "accepts weight '$weight'");
            ok($result, "returns a design for weight '$weight'");
            next unless $result;
            my $design = $plugin eq 'TrialGeneric'
                ? $result->{design}
                : $result->{weight_upload_multi}->{design_details};
            my ($row) = values %$design;
            is(0 + $row->{weight_gram_seed_per_plot}, 0 + ($weight || 0), "preserves weight '$weight'");
        }

        for my $weight ('-1.25', 'NaN', 'Inf', '1e309', '1.2.3') {
            my ($parser) = parse_layout($schema, $plugin, $weight, '3');
            ok($parser->has_parse_errors(), "rejects weight '$weight'");
            like(
                join(' ', @{$parser->get_parse_errors()->{error_messages}}),
                qr/weight_gram_seed_per_plot.*finite non-negative number/,
                "reports invalid weight '$weight'"
            );
        }

        my ($parser) = parse_layout($schema, $plugin, '1.25', '1.5');
        ok($parser->has_parse_errors(), 'rejects a fractional seed count');
        like(
            join(' ', @{$parser->get_parse_errors()->{error_messages}}),
            qr/num_seed_per_plot.*positive integer/,
            'reports invalid seed count'
        );
    };
}

done_testing();
