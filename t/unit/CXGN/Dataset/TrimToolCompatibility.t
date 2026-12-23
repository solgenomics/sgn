use strict;
use warnings;

use Test::More;
use CXGN::Dataset;

my $long = join("\n", map { "There may not be enough observations (n=$_) of trait $_ to identify associated loci." } 1..500);

my $data = {
    categories => { accessions => [ 1, 2, 3 ] },
    tool_compatibility => {
        GWAS => { compatible => 1, warn => $long, types => [ 'Genotype' ] },
        'Population Structure' => { compatible => 1, warn => "short warning" },
        'Correlation' => { compatible => 0 },
        'Data Summary' => { 'trait observations per location' => { 'Ithaca, NY' => [ 'trait 1 : 5' ] } },
    },
};

my $ret = CXGN::Dataset->trim_tool_compatibility($data);
is($ret, $data, 'returns the same hashref');

my @lines = split /\n/, $data->{tool_compatibility}->{GWAS}->{warn};
is(scalar(@lines), 11, 'long warning kept to 10 lines plus a note');
is($lines[0], 'There may not be enough observations (n=1) of trait 1 to identify associated loci.', 'first line kept');
is($lines[-1], '... and 490 more warnings', 'note gives the number of lines left out');
is($data->{tool_compatibility}->{'Population Structure'}->{warn}, 'short warning', 'short warning unchanged');
ok(!exists $data->{tool_compatibility}->{Correlation}->{warn}, 'no warn key added');
is_deeply($data->{tool_compatibility}->{GWAS}->{types}, [ 'Genotype' ], 'other keys unchanged');
ok(!exists $data->{tool_compatibility}->{'Data Summary'}, 'Data Summary removed');
is_deeply([ sort keys %{$data->{tool_compatibility}} ], [ 'Correlation', 'GWAS', 'Population Structure' ], 'other tools kept');
is_deeply($data->{categories}, { accessions => [ 1, 2, 3 ] }, 'categories unchanged');

# character limit: few but very long lines
my $wide = { tool_compatibility => { GWAS => { warn => join("\n", ('x' x 1500) x 3) } } };
CXGN::Dataset->trim_tool_compatibility($wide);
is($wide->{tool_compatibility}->{GWAS}->{warn}, ('x' x 1500)."\n... and 2 more warnings", 'character limit applied');

# a single line longer than the limit is cut
my $one = { tool_compatibility => { GWAS => { warn => 'y' x 5000 } } };
CXGN::Dataset->trim_tool_compatibility($one);
is(length($one->{tool_compatibility}->{GWAS}->{warn}), 2000, 'single long line cut to the character limit');

# values that are not hashes are left alone
my $not_calc = { tool_compatibility => '(not calculated)' };
CXGN::Dataset->trim_tool_compatibility($not_calc);
is($not_calc->{tool_compatibility}, '(not calculated)', 'string tool_compatibility unchanged');
is_deeply(CXGN::Dataset->trim_tool_compatibility({}), {}, 'empty dataset unchanged');

done_testing();
