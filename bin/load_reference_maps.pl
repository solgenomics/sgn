#!/usr/bin/env perl

=head1 NAME

load_reference_maps.pl - stores the published reference linkage maps of a species in Breedbase

=head1 SYNOPSIS

  perl bin/load_reference_maps.pl -H <dbhost> -D <dbname> -U <dbuser> -p <dbpass> \
       -u <breedbase user> -a <archive_path> -s "Solanum tuberosum" [-t]

  -H  database host
  -D  database name
  -U  database user
  -p  password (or the environment variable PGPASSWORD)
  -u  Breedbase user name that owns the maps (submitter or curator)
  -a  archive_path of sgn_local.conf
  -s  species; repeat it for several
  -t  test: read the maps, store nothing

=head1 DESCRIPTION

Downloads and stores the latest maps of CXGN::Polyploid::ReferenceMaps for the
species, so users of Tools for polyploids pick one without loading anything.
Maps already stored are skipped: it can be run again. Run it as the user of the
web server, which reads the archived files. The setting polyploid_reference_maps
of sgn_local.conf chooses which of the stored maps users see.

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=cut

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Getopt::Long qw(:config no_ignore_case);
use Pod::Usage;
use File::Slurp qw(read_file write_file);
use File::Temp qw(tempdir);
use POSIX qw(strftime);
use JSON;
use Bio::Chado::Schema;
use CXGN::Metadata::Schema;
use CXGN::People::Person;
use CXGN::Polyploid::LinkageMap;
use CXGN::Polyploid::ReferenceMaps;

my ($host, $db, $user, $pass, $owner, $archive, @species, $test);
GetOptions('H=s' => \$host, 'D=s' => \$db, 'U=s' => \$user, 'p=s' => \$pass, 'u=s' => \$owner, 'a=s' => \$archive, 's=s' => \@species, 't' => \$test)
    or pod2usage(1);
pod2usage(-exitval => 1, -message => 'Missing options.') if grep { !$_ } ($host, $db, $user, $owner, $archive, scalar(@species));
$pass //= $ENV{PGPASSWORD};

my $dsn = "dbi:Pg:host=$host;dbname=$db";
my %opt = (AutoCommit => 1, RaiseError => 1);
my $schema = Bio::Chado::Schema->connect($dsn, $user, $pass, {%opt}, { on_connect_do => ['SET search_path TO public,sgn,metadata,phenome'] });
my $metadata = CXGN::Metadata::Schema->connect($dsn, $user, $pass, {%opt}, { on_connect_do => ['SET search_path TO metadata,public'] });
my ($person_id) = $schema->storage->dbh->selectrow_array('SELECT sp_person_id FROM sgn_people.sp_person WHERE username = ?', undef, $owner);
die "No user '$owner' in the database.\n" if !$person_id;
my $role = CXGN::People::Person->new($schema->storage->dbh, $person_id)->get_user_type() // '';
die "$owner must be a submitter or curator.\n" if $role !~ /^(?:submitter|curator)$/;

my $maps = CXGN::Polyploid::LinkageMap->new({ schema => $schema, archive_path => $archive });
my %stored = map { (($_->{info} || {})->{catalogue_id} // '') => $_->{name} } @{ $maps->list({ kind => 'reference' }) };
my %want = map { lc($_) => 1 } @species;
my @load = grep { !$_->{superseded_by} && grep { $want{ lc($_) } } @{ $_->{species} } } @{ CXGN::Polyploid::ReferenceMaps->catalogue() };
die 'No reference map is known for ' . join(', ', @species) . ".\n" if !@load;

my $tmp = tempdir(CLEANUP => 1);
my $failed = 0;
foreach my $e (@load) {
    if ($stored{ $e->{id} }) { print "already stored: $e->{name}\n"; next; }
    my %ref = (%{ $e->{source} }, source => $e->{source}->{type}, catalogue_id => $e->{id}, species => $e->{species}->[0],
               map { $_ => $e->{$_} } qw(name ploidy ploidy_label population parents citation doi license markers));
    my $base = "$tmp/$e->{id}";
    write_file("$base.params.json", { binmode => ':raw' }, encode_json({ workflow => 'refmap', ploidy => $e->{ploidy}, reference => \%ref }));
    my $ok = eval {
        system('Rscript', "$FindBin::Bin/../R/polyploid/reference_map.R", "--params=$base.params.json", "--out=$base") == 0 or die "the map could not be read (see above)\n";
        my $res = decode_json(read_file("$base.results.json", binmode => ':raw'));
        die 'the file has ' . $res->{map}->{n_markers} . " markers, $e->{n_markers} expected\n" if $res->{map}->{n_markers} != $e->{n_markers};
        if ($test) { print "test, not stored: $e->{name} ($res->{map}->{n_markers} markers)\n"; return 1; }
        my $r = $maps->store_reference({ csv => "$base.map.csv", reference => \%ref, results => $res, run_id => "catalogue_$e->{id}",
            created => strftime('%Y-%m-%d %H:%M:%S', localtime), name => $e->{name}, person_id => $person_id, person_role => $role, metadata_schema => $metadata });
        print "stored: $e->{name} (map $r->{map_id}, $r->{n_markers} markers in $r->{n_groups} groups)\n";
        1;
    };
    if (!$ok) { $failed++; print STDERR "FAILED: $e->{name}: $@"; }
}
exit($failed ? 1 : 0);
