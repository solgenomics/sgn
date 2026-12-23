#!/usr/bin/perl

=head1 NAME

polyploid_store_traits.pl - saves the plot values of a finished TubAR run
(Tools for polyploids) in the traits chosen before the run

=head1 SYNOPSIS

  perl polyploid_store_traits.pl --conf=<run>.dbconf.json --run=<run id> --dir=<work dir> \
      --basepath=<site> [--composable_check=0] [--repeat_measures=0]

The connection file is read once and deleted. The user, the traits and the
overwrite choice are in <dir>/<run>.meta.json (auto_save). The outcome is
written to <dir>/<run>.autosave.json and, when the values are saved, to the
stored_traits of the meta file. It never fails the run: the TubAR results
stay, and the results page shows the error with a button to retry.

=head1 AUTHOR

Tools for polyploids

=cut

use strict;
use warnings;
use Getopt::Long;
use JSON;
use Try::Tiny;
use POSIX qw | strftime |;
use Bio::Chado::Schema;
use CXGN::Metadata::Schema;
use CXGN::Phenome::Schema;
use CXGN::Polyploid::TubarStore;

my ($conf_file, $run_id, $dir, $basepath, $composable, $repeat);
GetOptions('conf=s' => \$conf_file, 'run=s' => \$run_id, 'dir=s' => \$dir, 'basepath=s' => \$basepath,
           'composable_check=s' => \$composable, 'repeat_measures=s' => \$repeat);

sub slurp { my $f = shift; open(my $F, '<', $f) or die "cannot read $f\n"; local $/; my $j = <$F>; close($F); return $j; }
sub spew { my ($f, $t) = @_; open(my $F, '>', $f) or die "cannot write $f\n"; print $F $t; close($F); }

my $conf = try { decode_json(slurp($conf_file)) } catch { undef };
unlink($conf_file) if $conf_file;
my $out = "$dir/$run_id.autosave.json";
my $res = try {
    die "missing arguments\n" if !$conf || !$run_id || !$dir || $run_id !~ /^pp_[\w]+$/;
    my $meta = decode_json(slurp("$dir/$run_id.meta.json"));
    my $auto = $meta->{auto_save} or die "no traits were chosen for this run\n";
    my $dsn = "dbi:Pg:database=$conf->{dbname};host=$conf->{dbhost}";
    my $schema = Bio::Chado::Schema->connect($dsn, $conf->{dbuser}, $conf->{dbpass}, { AutoCommit => 1, RaiseError => 1 });
    my $dbh = $schema->storage->dbh;
    my $r = CXGN::Polyploid::TubarStore::store(
        bcs_schema => $schema,
        metadata_schema => CXGN::Metadata::Schema->connect(sub { $dbh }, { on_connect_do => ['SET search_path TO public,metadata;'] }),
        phenome_schema => CXGN::Phenome::Schema->connect(sub { $dbh }, { on_connect_do => ['SET search_path TO public,phenome;'] }),
        user_id => $meta->{sp_person_id}, file => "$dir/$run_id.phenotypes.csv", mapping => $auto->{mapping},
        overwrite => $auto->{overwrite}, run_id => $run_id, basepath => $basepath,
        temp_file_nd_experiment_id => "$dir/$run_id.nd_experiment_ids",
        dbhost => $conf->{dbhost}, dbname => $conf->{dbname}, dbuser => $conf->{dbuser}, dbpass => $conf->{dbpass},
        composable_validation_check_name => $composable, allow_repeat_measures => $repeat,
    );
    if ($r->{success}) {
        $meta->{stored_traits} = { %$r, automatic => JSON::true };
        delete $meta->{stored_traits}->{success};
        spew("$dir/$run_id.meta.json", JSON->new->utf8->canonical->encode($meta));
    }
    $r;
} catch {
    { error => "$_" };
};
$res->{finished} = strftime('%Y-%m-%d %H:%M:%S', localtime);
spew($out, JSON->new->utf8->canonical->encode($res));
print STDERR $res->{success} ? "[polyploid] Saved $res->{n_values} values of $res->{n_plots} plots in Breedbase\n"
                             : "WARNING: the traits were not saved automatically: $res->{error}\n";
exit(0);
