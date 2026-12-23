#!/usr/bin/env perl

=head1 NAME

polyploid_genotypes.pl - ALT allele dosages of a genotyping protocol for a Tools for polyploids run

=head1 SYNOPSIS

  perl polyploid_genotypes.pl --conf=<run>.dbconf.json --protocol=<nd_protocol_id> \
       --samples=<file: stock_id TAB name> --ploidy=<expected ploidy> \
       --out=<dosage file> --report=<report json>

  # read counts of the samples as a VCF, for dosage calling (updog)
  perl polyploid_genotypes.pl --conf=... --protocol=<id> --samples=<file> --counts=<vcf> --report=<json>

  # only the marker details (name, chrom, pos, ref, alt) of the protocol
  perl polyploid_genotypes.pl --conf=... --protocol=<id> --markers=<tsv>

=head1 DESCRIPTION

First step of every Tools for polyploids job. Reads the genotype calls of the
accessions of the run and writes one tab separated file: marker, chrom, pos,
ref, alt, then one column per accession with the dosage of the ALT allele
(0..ploidy).

The dosage is computed from the GT call, not taken from DS: a call of
C<0/0/1/1> becomes 2 at ploidy 4. Missing data stay missing (C<NA>), never 0:

=over

=item * a fully missing call (C<./././.>) is NA;

=item * a partly missing call (C<0/./1/1>) is NA (DS would count only the called alleles);

=item * a multi-allelic call (allele 2 or more) is NA and the marker is counted in the report;

=item * a call whose number of alleles differs from the expected ploidy is NA and reported.

=back

When a sample has no GT but an integer DS (old uploads), the DS is used and
the report says so.

With --counts the read counts stored with the calls (the VCF loader keeps every
FORMAT field: AD, or RA and AO, and DP) are written as a VCF, so the reads of
a protocol already loaded in Breedbase can be called again as polyploid
dosages without uploading the file a second time.

With --markers only the marker table of the protocol is written: array
intensities (fitPoly, ClusterCall) carry no positions, and the positions of a
protocol that holds the same markers are taken from it.

The report (JSON) lists the samples without genotypes (unmatched samples), the
ploidy seen in the calls, and the counts of each problem, so the R step and
the results page can show them.

The database connection comes from a JSON file written by the web server for
this run (keys dbhost, dbname, dbuser, dbpass, cache_root). The file is
deleted as soon as it is read, so the password is never on a command line nor
kept on disk.

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=cut

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Getopt::Long;
use JSON::XS;
use Bio::Chado::Schema;
use CXGN::People::Schema;
use CXGN::Genotype::Search;
use CXGN::Genotype::Protocol;
use CXGN::Polyploid qw(gt_to_dosage);

my ($conf_file, $protocol_id, $samples_file, $ploidy, $out, $report_file, $counts_file, $markers_file);
GetOptions('conf=s' => \$conf_file, 'protocol=i' => \$protocol_id, 'samples=s' => \$samples_file,
           'ploidy=i' => \$ploidy, 'out=s' => \$out, 'report=s' => \$report_file,
           'counts=s' => \$counts_file, 'markers=s' => \$markers_file);

sub fail {
    my $msg = shift;
    unlink($conf_file) if $conf_file && -e $conf_file;
    print STDERR "ERROR: The genotypes could not be retrieved: $msg\n";
    exit(1);
}

my $mode = $markers_file ? 'markers' : $counts_file ? 'counts' : 'dosage';
fail('missing arguments') if !$conf_file || !$protocol_id;
fail('missing arguments') if $mode eq 'dosage' && (!$samples_file || !$out || !$report_file || !$ploidy);
fail('missing arguments') if $mode eq 'counts' && (!$samples_file || !$report_file);
my $conf = eval { open(my $F, '<', $conf_file) or die "cannot read the connection file\n"; local $/; my $j = <$F>; close($F); decode_json($j) };
unlink($conf_file);
fail($@ || 'invalid connection file') if !$conf;

my (@ids, %name_of);
if ($mode ne 'markers') {
    open(my $S, '<', $samples_file) or fail("cannot read $samples_file");
    while (my $l = <$S>) {
        chomp $l;
        my ($id, $name) = split /\t/, $l;
        next if !$id || $id !~ /^\d+$/;
        push @ids, $id;
        $name_of{$id} = $name;
    }
    close($S);
    fail('no accessions') if !@ids;
    print STDERR "[polyploid] Reading the " . ($mode eq 'counts' ? 'read counts' : 'genotypes') . " of protocol $protocol_id for " . scalar(@ids) . " accession(s)\n";
}
my $dsn = "dbi:Pg:host=$conf->{dbhost};dbname=$conf->{dbname}";
my $schema = Bio::Chado::Schema->connect($dsn, $conf->{dbuser}, $conf->{dbpass}, { AutoCommit => 1, RaiseError => 1 },
                                         { on_connect_do => ['SET search_path TO public,sgn,phenome,sgn_people'] });
my $people_schema = CXGN::People::Schema->connect($dsn, $conf->{dbuser}, $conf->{dbpass}, { AutoCommit => 1, RaiseError => 1 },
                                                  { on_connect_do => ['SET search_path TO sgn_people,public'] });

my $protocol = CXGN::Genotype::Protocol->new({ bcs_schema => $schema, nd_protocol_id => $protocol_id });
my @markers = values %{ $protocol->markers() || {} };
{
    no warnings 'uninitialized';
    @markers = sort { $a->{chrom} cmp $b->{chrom} || $a->{pos} <=> $b->{pos} || $a->{name} cmp $b->{name} } @markers;
}

if ($mode eq 'markers') {
    fail('the protocol has no marker details (chromosome, position)') if !@markers;
    open(my $M, '>', $markers_file) or fail("cannot write $markers_file");
    print $M join("\t", qw(marker chrom pos ref alt)), "\n";
    print $M join("\t", map { $_ // '' } @$_{qw(name chrom pos ref alt)}), "\n" for @markers;
    close($M);
    print STDERR "[polyploid] Marker positions: " . scalar(@markers) . " marker(s) of protocol $protocol_id\n";
    exit(0);
}

if ($mode eq 'counts') {
    write_counts();
    exit(0);
}

my $search = CXGN::Genotype::Search->new({
    bcs_schema => $schema,
    people_schema => $people_schema,
    cache_root => $conf->{cache_root},
    protocol_id_list => [ $protocol_id ],
    accession_list => \@ids,
    genotypeprop_hash_select => [ 'GT', 'DS' ],
    protocolprop_top_key_select => [],
    protocolprop_marker_hash_select => [],
    return_only_first_genotypeprop_for_stock => 1,
});
$search->init_genotype_iterator();

my %id_of_name = map { $name_of{$_} => $_ } keys %name_of;
my (%dose, %seen, %ploidy_count, %from_ds);
my %problems = (partly_missing => 0, multi_allelic_calls => 0, other_ploidy => 0, missing => 0, calls => 0);
my %multi_marker;
while (my $geno = $search->get_next_genotype_info()) {
    my $name = $geno->{germplasmName};
    next if !defined $name || $seen{$name}++;
    my $h = $geno->{selected_genotype_hash} || {};
    if (!@markers) {    # old protocols without marker details
        @markers = map { { name => $_, chrom => '', pos => '' } } sort keys %$h;
    }
    my %d;
    foreach my $m (@markers) {
        my $call = $h->{$m->{name}} or next;
        $problems{calls}++;
        my ($v, $why, $n_alleles) = gt_to_dosage($call->{GT}, $ploidy);
        if (!defined $why && !defined $v && defined $call->{DS} && $call->{DS} =~ /^\d+$/ && $call->{DS} <= $ploidy) {
            # no GT: integer DS of an old upload
            $v = $call->{DS};
            $from_ds{$name}++;
        }
        $ploidy_count{$n_alleles}++ if $n_alleles;
        if (defined $why) {
            $problems{$why}++;
            $multi_marker{$m->{name}}++ if $why eq 'multi_allelic_calls';
        }
        $problems{missing}++ if !defined $v;
        $d{$m->{name}} = $v if defined $v;
    }
    $dose{$name} = \%d;
}

my @found = grep { $dose{$name_of{$_}} } @ids;
my @unmatched = grep { !$dose{$name_of{$_}} } @ids;
fail('none of the accessions has genotypes in this protocol') if !@found;

open(my $O, '>', $out) or fail("cannot write $out");
print $O join("\t", 'marker', 'chrom', 'pos', 'ref', 'alt', map { $name_of{$_} } @found), "\n";
my $n_out = 0;
foreach my $m (@markers) {
    my @v = map { $dose{$name_of{$_}}->{$m->{name}} } @found;
    next if !grep { defined } @v;    # marker with no call at all
    print $O join("\t", $m->{name}, $m->{chrom} // '', $m->{pos} // '', $m->{ref} // '', $m->{alt} // '',
                  map { defined $_ ? $_ : 'NA' } @v), "\n";
    $n_out++;
}
close($O);

my %report = (
    protocol_id => $protocol_id + 0,
    protocol_name => $protocol->protocol_name(),
    reference_genome => $protocol->reference_genome_name(),
    species => $protocol->species_name(),
    expected_ploidy => $ploidy + 0,
    ploidy_in_calls => { map { $_ => $ploidy_count{$_} } keys %ploidy_count },
    n_requested => scalar(@ids),
    n_genotyped => scalar(@found),
    n_markers_protocol => scalar(@markers),
    n_markers_written => $n_out,
    unmatched_samples => [ map { { stock_id => $_ + 0, name => $name_of{$_} } } @unmatched ],
    n_dosage_from_ds => scalar(keys %from_ds),
    dosage_from_ds => [ (sort keys %from_ds)[0 .. (keys(%from_ds) > 20 ? 19 : scalar(keys %from_ds) - 1)] ],
    problems => \%problems,
    n_multi_allelic_markers => scalar(keys %multi_marker),
);
open(my $R, '>', $report_file) or fail("cannot write $report_file");
print $R JSON::XS->new->canonical->encode(\%report);
close($R);

print STDERR "[polyploid] Genotypes: " . scalar(@found) . " accession(s) x $n_out marker(s); "
    . scalar(@unmatched) . " accession(s) without genotypes\n";
print STDERR "WARNING: " . scalar(keys %from_ds) . " accession(s) have no GT in this protocol: their dosages were taken from DS (older upload)\n" if %from_ds;
print STDERR "WARNING: $problems{other_ploidy} call(s) did not have $ploidy alleles and were set to missing\n" if $problems{other_ploidy};
print STDERR "WARNING: $problems{partly_missing} partly missing call(s) were set to missing\n" if $problems{partly_missing};
print STDERR "WARNING: $problems{multi_allelic_calls} multi-allelic call(s) in " . scalar(keys %multi_marker)
    . " marker(s) were set to missing (only biallelic SNPs are supported)\n" if $problems{multi_allelic_calls};
exit(0);

# VCF of the read counts of the samples (AD, or RA and AO, plus DP)
sub write_counts {
    fail('the protocol has no marker details (chromosome, position): read counts cannot be exported') if !@markers;
    my $search = CXGN::Genotype::Search->new({
        bcs_schema => $schema,
        people_schema => $people_schema,
        cache_root => $conf->{cache_root},
        protocol_id_list => [ $protocol_id ],
        accession_list => \@ids,
        genotypeprop_hash_select => [ 'AD', 'RA', 'AO', 'DP' ],
        protocolprop_top_key_select => [],
        protocolprop_marker_hash_select => [],
        return_only_first_genotypeprop_for_stock => 1,
    });
    $search->init_genotype_iterator();
    my (%calls, %seen, %fields);
    while (my $geno = $search->get_next_genotype_info()) {
        my $name = $geno->{germplasmName};
        next if !defined $name || $seen{$name}++;
        my $h = $geno->{selected_genotype_hash} || {};
        my %c;
        foreach my $m (@markers) {
            my $v = $h->{$m->{name}} or next;
            if (defined $v->{AD} && $v->{AD} =~ /^\d+(,\d+)+$/) { $c{$m->{name}} = { AD => $v->{AD}, DP => $v->{DP} }; $fields{AD}++; }
            elsif (defined $v->{RA} && $v->{RA} =~ /^\d+$/ && defined $v->{AO} && $v->{AO} =~ /^\d+(,\d+)*$/) { $c{$m->{name}} = { AD => "$v->{RA},$v->{AO}", DP => $v->{DP} }; $fields{RA}++; }
        }
        $calls{$name} = \%c if %c;
    }
    my @found = grep { $calls{$name_of{$_}} } @ids;
    my @unmatched = grep { !$calls{$name_of{$_}} } @ids;
    fail('none of the accessions has read counts (FORMAT AD, or RA and AO) in this protocol: dosage calling needs the reads of the VCF that was loaded') if !@found;
    open(my $O, '>', $counts_file) or fail("cannot write $counts_file");
    print $O "##fileformat=VCFv4.2\n##source=Breedbase genotyping protocol $protocol_id\n",
        qq{##FORMAT=<ID=AD,Number=R,Type=Integer,Description="Read depth of each allele">\n},
        qq{##FORMAT=<ID=DP,Number=1,Type=Integer,Description="Read depth">\n},
        join("\t", ('#CHROM', qw(POS ID REF ALT QUAL FILTER INFO FORMAT)), map { $name_of{$_} } @found), "\n";
    my $n = 0;
    foreach my $m (@markers) {
        my @v = map { $calls{$name_of{$_}}->{$m->{name}} } @found;
        next if !grep { defined } @v;
        print $O join("\t", $m->{chrom} // '0', $m->{pos} // '0', $m->{name}, $m->{ref} || 'N', $m->{alt} || 'N', '.', 'PASS', '.', 'AD:DP',
                      map { defined $_ ? "$_->{AD}:" . ($_->{DP} // '.') : '.:.' } @v), "\n";
        $n++;
    }
    close($O);
    my %report = (
        protocol_id => $protocol_id + 0, protocol_name => $protocol->protocol_name(),
        reference_genome => $protocol->reference_genome_name(), species => $protocol->species_name(),
        n_requested => scalar(@ids), n_genotyped => scalar(@found), n_markers_written => $n,
        unmatched_samples => [ map { { stock_id => $_ + 0, name => $name_of{$_} } } @unmatched ],
        count_fields => [ sort keys %fields ],
    );
    open(my $R, '>', $report_file) or fail("cannot write $report_file");
    print $R JSON::XS->new->canonical->encode(\%report);
    close($R);
    print STDERR "[polyploid] Read counts: " . scalar(@found) . " accession(s) x $n marker(s); " . scalar(@unmatched) . " accession(s) without reads\n";
}
