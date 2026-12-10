=head1 NAME

t/unit_mech/AJAX/StabilityPreviewOutliers.t - the Stability preview follows the "Exclude dataset outliers" checkbox

=head1 DESCRIPTION

/ajax/stability/shared_phenotypes prepares the file that the Stability page
reads for its trait summary. With dataset_trait_outliers=1 a value marked as
outlier must not be in that file, the same as in the input of
/ajax/stability/generate_results. With dataset_trait_outliers=0 it stays.

=cut

use strict;
use warnings;

use lib 't/lib';
use SGN::Test::Fixture;
use Test::More;
use Test::WWW::Mechanize;
use JSON::PP qw(decode_json);
use CXGN::Dataset;

my $f = SGN::Test::Fixture->new();
my $dbh = $f->dbh;
my $server = 'http://localhost:3010';

my $trial_id = 139;    # Kasese solgs trial
my ($outlier_type_id) = $dbh->selectrow_array(q{
    SELECT cvterm_id FROM cvterm JOIN cv USING (cv_id)
    WHERE cvterm.name = 'phenotype_outlier' AND cv.name = 'phenotype_property'});
ok($outlier_type_id, 'phenotype_outlier type exists') or BAIL_OUT('No phenotype_outlier cvterm');

# One numeric plot value of the trial that is not marked yet.
my ($phenotype_id, $value, $plot, $trait_name, $trait_db, $trait_accession) = $dbh->selectrow_array(q{
    SELECT phenotype.phenotype_id, phenotype.value, plot.uniquename, trait.name, db.name, dbxref.accession
    FROM phenotype
    JOIN nd_experiment_phenotype USING (phenotype_id)
    JOIN nd_experiment_project USING (nd_experiment_id)
    JOIN nd_experiment_stock USING (nd_experiment_id)
    JOIN stock plot ON plot.stock_id = nd_experiment_stock.stock_id
    JOIN cvterm plot_type ON plot_type.cvterm_id = plot.type_id AND plot_type.name = 'plot'
    JOIN cvterm trait ON trait.cvterm_id = phenotype.cvalue_id
    JOIN dbxref ON dbxref.dbxref_id = trait.dbxref_id
    JOIN db ON db.db_id = dbxref.db_id
    WHERE nd_experiment_project.project_id = ?
      AND phenotype.value ~ '^-?[0-9]+([.][0-9]+)?$'
      AND NOT EXISTS (SELECT 1 FROM phenotypeprop
                      WHERE phenotypeprop.phenotype_id = phenotype.phenotype_id AND phenotypeprop.type_id = ?)
    ORDER BY phenotype.phenotype_id
    LIMIT 1}, undef, $trial_id, $outlier_type_id);
ok($phenotype_id, 'the fixture trial has a numeric plot value') or BAIL_OUT('No fixture phenotype');

# /ajax/stability/getdata names the column "trait|DB:accession", without the "|CO_..." part.
my $column = "$trait_name|$trait_db:$trait_accession";
$column =~ s/\|CO\_.*//;

my ($mark_id, $dataset_id, @temp_files);
END {
    $dbh->do('DELETE FROM phenotypeprop WHERE phenotypeprop_id = ?', undef, $mark_id) if $dbh && $mark_id;
    $dbh->do('DELETE FROM sgn_people.sp_dataset WHERE sp_dataset_id = ?', undef, $dataset_id) if $dbh && $dataset_id;
    unlink @temp_files;
}

my $mech = Test::WWW::Mechanize->new(autocheck => 0);
$mech->post("$server/ajax/user/login", { username => 'janedoe', password => 'secretpw' });
my $login = eval { decode_json($mech->content) } || {};
ok($mech->status == 200 && !$login->{error}, 'fixture user signs in') or BAIL_OUT('Fixture login failed');

# Mark the value as outlier, as the trial page does.
($mark_id) = $dbh->selectrow_array(q{
    INSERT INTO phenotypeprop (phenotype_id, type_id, value)
    VALUES (?, ?, '{"value":1,"username":"janedoe","timestamp":"2026-12-10_00:00:00"}')
    RETURNING phenotypeprop_id}, undef, $phenotype_id, $outlier_type_id);
ok($mark_id, 'value marked as outlier');

my $ds = CXGN::Dataset->new({ schema => $f->bcs_schema, people_schema => $f->people_schema });
$ds->trials([ $trial_id ]);
$ds->store();
$dataset_id = $ds->sp_dataset_id();

my %preview;
for my $exclude (0, 1) {
    $mech->get("$server/ajax/stability/shared_phenotypes?dataset_id=$dataset_id&dataset_trait_outliers=$exclude");
    my $prepared = eval { decode_json($mech->content) } || {};
    ok($mech->status == 200 && $prepared->{tempfile}, "preview prepared with dataset_trait_outliers=$exclude")
        or BAIL_OUT('Preview request failed');
    # The preview file and the empty placeholder that $c->tempfile created for it.
    if ($prepared->{tempfile} =~ m{\A(/static/documents/tempfiles/stability_files/trait_\w+)_phenotype\.txt\z}) {
        push @temp_files, map { $f->config->{basepath} . $_ } $prepared->{tempfile}, $1;
    }

    $mech->get("$server/ajax/stability/getdata?file=$prepared->{tempfile}");
    my $data = eval { decode_json($mech->content) } || {};
    ok(ref $data->{data} eq 'ARRAY', "preview data read with dataset_trait_outliers=$exclude")
        or BAIL_OUT('Preview data request failed');

    my ($row) = grep { ($_->{observationUnitName} // '') eq $plot } @{ $data->{data} };
    $preview{$exclude} = $row ? $row->{$column} : undef;
}

is($preview{0}, $value, 'preview keeps the marked value when outliers are not excluded');
ok(!defined($preview{1}) || $preview{1} eq '',
    'preview leaves out the marked value when outliers are excluded')
    or diag("plot $plot, $column: still $preview{1} in the preview");

$dbh->do('DELETE FROM sgn_people.sp_dataset WHERE sp_dataset_id = ?', undef, $dataset_id);
$dataset_id = undef;
$dbh->do('DELETE FROM phenotypeprop WHERE phenotypeprop_id = ?', undef, $mark_id);
$mark_id = undef;

done_testing();
