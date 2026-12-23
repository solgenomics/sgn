
=head1 NAME

SGN::Controller::AJAX::PolyploidTools - REST API of the Tools for polyploids

=head1 DESCRIPTION

Linkage mapping (MAPpoly), QTL mapping (QTLpoly, polyqtlR) and dosage-aware
GWAS (GWASpoly, kinship from GWASpoly or AGHmatrix) on the genotypes,
pedigrees and phenotypes stored in Breedbase, plus dosage calling from read
counts (updog) or array intensities (fitPoly, ClusterCall) and tuber
phenotypes from images (TubAR).

Every run is a background job (CXGN::Job). Its inputs (dataset, family,
genotyping protocol, reference assembly, filters, settings), the package
versions and the results are saved with the run: the work files live in
cluster_shared_tempdir/polyploid, and a finished run is archived under
archive_path/polyploid/<sp_person_id>/<run_id> so it stays available.

Endpoints (all need a login; a run is only visible to its owner):

  GET  /ajax/polyploid/engines             R packages and versions on this server
  GET  /ajax/polyploid/protocols           genotyping protocols
  GET  /ajax/polyploid/families?q=         crosses and family names
  GET  /ajax/polyploid/family?stock_id=    parents, progeny and ploidy of a family
  GET  /ajax/polyploid/dataset?dataset_id= accessions, trials and traits (with their source)
  POST /ajax/polyploid/check               checks before a run (blocking errors + warnings)
  POST /ajax/polyploid/run                 starts a linkage/QTL or GWAS run
  POST /ajax/polyploid/upload_run          starts a dosage calling (updog, fitPoly, ClusterCall) or TubAR run on an uploaded file
  GET  /ajax/polyploid/status?run_id=      state of a run and the end of its log
  GET  /ajax/polyploid/results?run_id=     results and manifest of a finished run
  GET  /ajax/polyploid/runs                the user's runs
  GET  /ajax/polyploid/file?run_id=&name=  a result file of a run (csv, json)
  GET  /ajax/polyploid/candidates?run_id=&region=  genes in a QTL / GWAS region
  GET  /ajax/polyploid/load_options        genotyping projects (with their protocol),
                                           breeding programs, facilities: where to load calls
  POST /ajax/polyploid/archive_calls       archives the VCF of a dosage calling run as a
                                           genotype upload file (file_id)

Called dosages go into Breedbase through the standard genotype loader: the
page posts the archived file to /ajax/genotype/upload (archived_vcf_file_id,
as the upload manager does) with a genotyping project and protocol, new or
existing. The loader keeps GT 0/0/1/1, so the protocol is then read by the
linkage and GWAS workflows like any other. Read counts can also come from a
protocol already loaded (updog: source=protocol), and array markers can take
their positions from a protocol with the same marker names.

Candidate genes: BrAPI has no gene annotation call, so the markers of a
region come from BrAPI v2 /markerpositions (on the page) and the genes from
a GFF3 annotation of the reference genome (sgn.conf polyploid_gene_gff3: a
path, or a block of "reference genome name  path" lines) or, when
polyploid_ensembl_species maps the reference genome to an Ensembl species
(e.g. "DM_v6.1  solanum_tuberosum"), from the Ensembl REST API. Only the
chromosome and the start/end of the region are sent to Ensembl. For
Solanaceae species (curated on SGN, solgenomics.net; sgn.conf
polyploid_sgn_url changes the site) every gene links to its SGN page, and a
gene that is a feature of this database links to its local page.

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=cut

package SGN::Controller::AJAX::PolyploidTools;

use Moose;
use File::Basename qw | basename |;
use File::Copy qw | copy |;
use File::Path qw | make_path |;
use File::Slurp qw | read_file write_file |;
use JSON;
use Try::Tiny;
use POSIX qw | strftime |;
use CXGN::Dataset;
use CXGN::Job;
use CXGN::Polyploid;
use CXGN::UploadFile;
use CXGN::Trial::Search;
use CXGN::BreedersToolbox::Projects;

BEGIN { extends 'Catalyst::Controller::REST' }

__PACKAGE__->config(
    default => 'application/json',
    stash_key => 'rest',
    map => { 'application/json' => 'JSON' },
);

# R packages used by the tools; 'needed' = a workflow cannot run without it
our %PACKAGES = (
    mappoly => 'Linkage maps and phasing (MAPpoly)',
    qtlpoly => 'Multiple-QTL mapping (QTLpoly)',
    polyqtlR => 'QTL interval mapping (polyqtlR)',
    GWASpoly => 'Dosage-aware GWAS (GWASpoly)',
    AGHmatrix => 'Relationship matrices for polyploids (AGHmatrix)',
    updog => 'Dosage calling from read counts (updog)',
    fitPoly => 'Dosage calling from array intensities (fitPoly)',
    ClusterCall => 'Tetraploid dosage calling from array intensities (ClusterCall)',
    TubAR => 'Tuber shape and skin traits from images (TubAR)',
);

my $RUN_RE = qr/^pp_[0-9]{8}_[0-9]{6}_[A-Za-z0-9]{6}$/;

sub _require_login {
    my $c = shift;
    if (!$c->user()) {
        $c->stash->{rest} = { error => 'You must be logged in to use the Tools for polyploids.' };
        return 0;
    }
    return 1;
}

sub _work_dir {
    my $c = shift;
    my $dir = $c->config->{cluster_shared_tempdir} . '/polyploid';
    make_path($dir) if !-d $dir;
    return $dir;
}

sub _archive_dir {
    my ($c, $person_id) = @_;
    my $base = $c->config->{archive_path} or return undef;
    return "$base/polyploid/$person_id";
}

sub _schema {
    my $c = shift;
    my $person_id = $c->user ? $c->user->get_object->get_sp_person_id : undef;
    return $c->dbic_schema('Bio::Chado::Schema', 'sgn_chado', $person_id);
}

sub _people_schema {
    my $c = shift;
    my $person_id = $c->user ? $c->user->get_object->get_sp_person_id : undef;
    return $c->dbic_schema('CXGN::People::Schema', undef, $person_id);
}

sub _json { return JSON->new->utf8->canonical; }

sub _shell_quote {
    my $s = shift;
    $s =~ s/'/'\\''/g;
    return "'$s'";
}

# ---------------------------------------------------------------------------
# R packages
# ---------------------------------------------------------------------------

=head2 package_versions($c)

{package => version or undef}, read with Rscript and cached for an hour in
the work directory (the page and every check use it).

=cut

sub package_versions {
    my $c = shift;
    my $cache = _work_dir($c) . '/packages.json';
    if (-e $cache && time() - (stat($cache))[9] < 3600) {
        my $v = try { decode_json(read_file($cache)) };
        return $v if $v;
    }
    my $list = join(',', map { "\"$_\"" } sort keys %PACKAGES);
    my $r = "for (p in c($list)) cat(p, if (requireNamespace(p, quietly=TRUE)) as.character(packageVersion(p)) else \"NA\", \"\\n\")";
    my $out = '';
    # no shell: the R code is passed as one argument
    if (open(my $P, '-|', 'timeout', '60', 'Rscript', '-e', $r)) {
        local $/;
        $out = <$P> // '';
        close($P);
    }
    my %v;
    foreach my $l (split /\n/, $out) {
        my ($p, $ver) = split /\s+/, $l;
        next if !$p || !exists $PACKAGES{$p};
        $v{$p} = ($ver && $ver ne 'NA') ? $ver : undef;
    }
    if (grep { defined } values %v) { try { write_file($cache, encode_json(\%v)) }; }
    return \%v;
}

sub engines : Path('/ajax/polyploid/engines') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $v = package_versions($c);
    $c->stash->{rest} = { packages => [ map { { name => $_, label => $PACKAGES{$_}, version => $v->{$_} } } sort { lc $a cmp lc $b } keys %PACKAGES ] };
}

# ---------------------------------------------------------------------------
# data
# ---------------------------------------------------------------------------

sub protocols : Path('/ajax/polyploid/protocols') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $poly = CXGN::Polyploid->new({ schema => _schema($c) });
    $c->stash->{rest} = { protocols => $poly->protocols() };
}

sub families : Path('/ajax/polyploid/families') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $q = $c->req->param('q') // '';
    $q =~ s/^\s+|\s+$//g;
    if (length($q) < 2) {
        $c->stash->{rest} = { families => [] };
        return;
    }
    my $poly = CXGN::Polyploid->new({ schema => _schema($c) });
    $c->stash->{rest} = { families => $poly->search_families($q, 30) };
}

sub family : Path('/ajax/polyploid/family') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $id = $c->req->param('stock_id') // '';
    if ($id !~ /^\d+$/) { $c->stash->{rest} = { error => 'Invalid family.' }; return; }
    my $poly = CXGN::Polyploid->new({ schema => _schema($c) });
    my $f = $poly->family($id);
    $c->stash->{rest} = $f ? { family => $f } : { error => 'This is not a cross or a family name.' };
}

# accessions, trials and traits of a dataset, with the source of each trait
sub dataset : Path('/ajax/polyploid/dataset') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $id = $c->req->param('dataset_id') // '';
    if ($id !~ /^\d+$/) { $c->stash->{rest} = { error => 'Invalid dataset.' }; return; }
    my $schema = _schema($c);
    my $info = try { _dataset_info($c, $schema, $id) } catch { { error => "The dataset could not be read: $_" } };
    $c->stash->{rest} = $info;
}

sub _dataset_info {
    my ($c, $schema, $id) = @_;
    my $ds = CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $id });
    my $traits = $ds->retrieve_traits() || [];
    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my $sources = $poly->trait_sources([ map { $_->[1] } @$traits ]);
    my $acc = $ds->retrieve_accessions() || [];
    my $ploidy = $poly->ploidy_of([ map { $_->[0] } @$acc ]);
    my %pcount;
    $pcount{$_}++ for values %$ploidy;
    return {
        dataset_id => $id + 0,
        name => $ds->name(),
        n_accessions => scalar(@$acc),
        trials => [ map { { id => $_->[0], name => $_->[1] } } @{ $ds->retrieve_trials() || [] } ],
        traits => [ map { { id => $_->[0], name => $_->[1], source => $sources->{$_->[1]} } } @$traits ],
        protocols => [ map { { id => $_->[0], name => $_->[1] } } @{ $ds->retrieve_genotyping_protocols() || [] } ],
        accession_ploidy => \%pcount,
    };
}

# plot level phenotypes of a dataset: accession, trial, then the traits;
# returns the accessions ({stock_id => name}) that have a value
sub _write_phenotypes {
    my ($c, $schema, $dataset_id, $traits, $file) = @_;
    my $ds = CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $dataset_id });
    my $rows = $ds->retrieve_phenotypes();
    die "the dataset has no phenotypes\n" if !$rows || @$rows < 2;
    my @h = @{ $rows->[0] };
    my %i;
    @i{@h} = (0 .. $#h);
    for my $need ('germplasmName', 'germplasmDbId', 'studyName') {
        die "the phenotypes have no $need column\n" if !defined $i{$need};
    }
    # matrix columns are 'trait name|ONTOLOGY:0000000'; datasets may list the bare name
    foreach my $t (@$traits) {
        next if defined $i{$t};
        my ($col) = grep { index($_, "$t|") == 0 } @h;
        $i{$t} = $i{$col} if defined $col;
    }
    my @missing = grep { !defined $i{$_} } @$traits;
    die "trait(s) not in the dataset: " . join(', ', @missing) . "\n" if @missing;
    my %acc;
    open(my $F, '>', $file) or die "cannot write $file\n";
    print $F join("\t", 'accession', 'trial', @$traits), "\n";
    foreach my $r (@$rows[1 .. $#$rows]) {
        my @v = map { my $x = $r->[$i{$_}]; (defined $x && $x =~ /^\s*-?[0-9.]+(e[-+]?\d+)?\s*$/i) ? $x + 0 : 'NA' } @$traits;
        next if !grep { $_ ne 'NA' } @v;
        my $name = $r->[$i{germplasmName}];
        $acc{$r->[$i{germplasmDbId}]} = $name;
        my $trial = $r->[$i{studyName}] // '';
        s/[\t\n]/ /g for ($name, $trial);
        print $F join("\t", $name, $trial, @v), "\n";
    }
    close($F);
    return \%acc;
}

# ---------------------------------------------------------------------------
# checks before a run
# ---------------------------------------------------------------------------

sub check : Path('/ajax/polyploid/check') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $p = try { decode_json($c->req->param('params') // '{}') } catch { undef };
    if (!$p) { $c->stash->{rest} = { error => 'Invalid parameters.' }; return; }
    $c->stash->{rest} = try { _check($c, $p) } catch { { error => "The checks could not run: $_" } };
}

# returns {ok, errors => [...], warnings => [...], facts => {...}, samples => [{stock_id, name, role}]}
sub _check {
    my ($c, $p) = @_;
    my $schema = _schema($c);
    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my (@errors, @warnings, %facts, @samples);
    my $wf = $p->{workflow} // '';
    my $versions = package_versions($c);

    push @errors, 'Choose a workflow.' if $wf ne 'linkage_qtl' && $wf ne 'gwas';
    my $protocol_id = $p->{protocol_id};
    push @errors, 'Choose a genotyping protocol.' if !$protocol_id || $protocol_id !~ /^\d+$/;
    my $ploidy = $p->{ploidy};
    if (!$ploidy || $ploidy !~ /^\d+$/ || $ploidy < 2 || $ploidy > 12) {
        push @errors, 'Set the ploidy (2 to 12).';
        $ploidy = undef;
    }

    # packages
    if ($wf eq 'linkage_qtl') {
        push @errors, 'MAPpoly is not installed on this server.' if !$versions->{mappoly};
        my $engine = $p->{qtl}->{engine} // 'qtlpoly';
        push @errors, 'QTLpoly is not installed on this server; choose polyqtlR or map only.' if $engine eq 'qtlpoly' && !$versions->{qtlpoly};
        push @errors, 'polyqtlR is not installed on this server; choose QTLpoly or map only.' if $engine eq 'polyqtlR' && !$versions->{polyqtlR};
        push @errors, 'MAPpoly maps even ploidy levels only (2, 4, 6, 8...).' if $ploidy && $ploidy % 2;
    }
    if ($wf eq 'gwas') {
        push @errors, 'GWASpoly is not installed on this server.' if !$versions->{GWASpoly};
        push @errors, 'AGHmatrix is not installed on this server; use the GWASpoly kinship.' if ($p->{gwas}->{kinship} // '') eq 'agh' && !$versions->{AGHmatrix};
    }

    my @traits = @{ $p->{traits} || [] };
    if ($wf eq 'gwas') {
        push @errors, 'Choose a dataset with the panel and its phenotypes.' if !$p->{dataset_id};
        push @errors, 'Choose at least one trait.' if !@traits;
    }
    if ($wf eq 'linkage_qtl' && @traits && !$p->{dataset_id}) {
        push @errors, 'Choose the dataset with the phenotypes of the family, or no trait (map only).';
    }
    return { ok => 0, errors => \@errors, warnings => \@warnings, facts => \%facts } if @errors;

    # samples
    my %pheno_acc;
    if ($p->{dataset_id}) {
        my $ds = CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $p->{dataset_id} });
        %pheno_acc = map { $_->[0] => $_->[1] } @{ $ds->retrieve_accessions() || [] };
        $facts{dataset_accessions} = scalar(keys %pheno_acc);
    }
    if ($wf eq 'linkage_qtl') {
        my $fam = $p->{family_id} && $p->{family_id} =~ /^\d+$/ ? $poly->family($p->{family_id}) : undef;
        return { ok => 0, errors => ['Choose a biparental family (a cross or a family name).'], warnings => [], facts => {} } if !$fam;
        $facts{family} = $fam->{name};
        if (!$fam->{female} || !$fam->{male}) {
            push @errors, 'The family needs both parents recorded in Breedbase (female and male parent).';
        } elsif ($fam->{female}->{stock_id} == $fam->{male}->{stock_id}) {
            push @errors, 'Both parents are the same accession (a selfed family): MAPpoly needs a full-sib family of two different parents.';
        } else {
            push @samples, { stock_id => $fam->{female}->{stock_id}, name => $fam->{female}->{name}, role => 'P1' };
            push @samples, { stock_id => $fam->{male}->{stock_id}, name => $fam->{male}->{name}, role => 'P2' };
        }
        push @samples, map { { %$_, role => 'progeny' } } @{ $fam->{progeny} };
        $facts{progeny} = scalar(@{ $fam->{progeny} });
        if ($fam->{ploidy} && $ploidy && $fam->{ploidy} != $ploidy) {
            push @warnings, "The parents are recorded as ploidy $fam->{ploidy} in Breedbase, not $ploidy.";
        }
        if ($p->{dataset_id}) {
            my $n = grep { exists $pheno_acc{$_->{stock_id}} } @{ $fam->{progeny} };
            $facts{progeny_in_dataset} = $n;
            push @warnings, "Only $n progeny of the family are in the phenotype dataset." if $n < 30;
        }
    } else {
        @samples = map { { stock_id => $_, name => $pheno_acc{$_}, role => 'panel' } } sort { $pheno_acc{$a} cmp $pheno_acc{$b} } keys %pheno_acc;
        my $pl = $poly->ploidy_of([ keys %pheno_acc ]);
        my %count;
        $count{$_}++ for values %$pl;
        $facts{accession_ploidy} = \%count;
        my @other = grep { $_ != $ploidy } keys %count;
        if (@other) {
            push @warnings, join(', ', map { "$count{$_} accession(s) are recorded with ploidy $_" } sort @other)
                . ": GWASpoly analyses one ploidy level; their calls with another number of alleles will be missing.";
        }
    }

    # genotypes
    my $geno = $poly->genotyped_accessions($protocol_id, [ map { $_->{stock_id} } @samples ]);
    my @unmatched = grep { !$geno->{$_->{stock_id}} } @samples;
    $facts{samples} = scalar(@samples);
    $facts{genotyped} = scalar(@samples) - scalar(@unmatched);
    $facts{unmatched} = [ map { $_->{name} } @unmatched[0 .. ($#unmatched < 49 ? $#unmatched : 49)] ];
    $facts{n_unmatched} = scalar(@unmatched);
    if ($wf eq 'linkage_qtl') {
        my @np = grep { $_->{role} =~ /^P[12]$/ } @unmatched;
        push @errors, 'No genotypes in this protocol for the parent(s) ' . join(', ', map { $_->{name} } @np)
            . '. A linkage map needs the dosages of both parents.' if @np;
        my $ng = grep { $_->{role} eq 'progeny' && $geno->{$_->{stock_id}} } @samples;
        $facts{progeny_genotyped} = $ng;
        push @errors, "Only $ng progeny have genotypes in this protocol; a linkage map needs at least 30." if $ng < 30;
        push @warnings, "Only $ng progeny have genotypes: map distances and QTL positions will be imprecise (100 or more is better)." if $ng >= 30 && $ng < 100;
    } else {
        my $ng = $facts{genotyped};
        push @errors, "Only $ng accessions of the dataset have genotypes in this protocol; GWAS needs at least 30." if $ng < 30;
        push @warnings, "Only $ng accessions have genotypes: the power to find associations is low." if $ng >= 30 && $ng < 100;
    }
    push @warnings, scalar(@unmatched) . ' accession(s) have no genotypes in this protocol and will be left out.' if @unmatched && !@errors;

    # ploidy of the calls
    my $sp = $poly->sample_ploidy($protocol_id, 200);
    my $gt = $sp->{gt} || {};
    $facts{alleles_per_call} = $gt;
    my $total = 0;
    $total += $_ for values %$gt;
    if ($total && $ploidy) {
        my $match = $gt->{$ploidy} // 0;
        if ($match == 0) {
            my ($top) = sort { $gt->{$b} <=> $gt->{$a} } keys %$gt;
            push @errors, "The calls of this protocol have $top allele(s) per genotype (e.g. GT " . join('/', ('0') x ($top - 1), '1')
                . "), not $ploidy: this protocol does not hold dosage calls for ploidy $ploidy. Upload the calls with all $ploidy alleles in GT (e.g. "
                . join('/', ('0') x ($ploidy - 2), '1', '1') . ") or call dosages first (Call dosages).";
        } elsif ($match < $total) {
            push @warnings, sprintf('%.0f%% of the sampled calls do not have %d alleles; they will be set to missing.', 100 * (1 - $match / $total), $ploidy);
        }
    } elsif ($sp->{ds_only} && $ploidy) {
        $facts{dosage_from_ds} = 1;
        if (defined $sp->{max_ds} && $sp->{max_ds} > $ploidy) {
            push @errors, "The calls of this protocol have dosages up to $sp->{max_ds}, more than ploidy $ploidy: check the ploidy.";
        } else {
            push @warnings, 'The calls of this protocol have no GT, only a dosage (DS, older upload): the dosages are used as they are and the ploidy cannot be confirmed from the calls'
                . (defined $sp->{max_ds} && $sp->{max_ds} <= 2 && $ploidy > 2 ? " (no dosage above $sp->{max_ds} was seen: these may be diploid 0/1/2 calls)." : '.');
        }
    } elsif ($ploidy) {
        push @warnings, 'No calls could be sampled from this protocol to confirm the ploidy.';
    }
    my $proto = (grep { $_->{protocol_id} == $protocol_id } @{ $poly->protocols() })[0] || {};
    $facts{reference_genome} = $proto->{reference_genome};
    $facts{species} = $proto->{species};
    $facts{protocol} = $proto->{name};
    $facts{n_markers} = $proto->{n_markers};
    if (!$proto->{n_markers}) {
        # old protocols: no marker details (chromosome, position) stored
        if ($wf eq 'gwas') {
            push @errors, 'This protocol has no marker positions (it was loaded in the old format without marker details); GWAS needs chromosome and position. Reload the genotypes from a VCF.';
        } elsif (($p->{map}->{grouping} // '') ne 'rf') {
            push @warnings, 'This protocol has no marker positions: markers will be grouped and ordered from recombination fractions (slower).';
        }
    }
    push @warnings, 'The protocol has no reference assembly recorded: candidate genes cannot be looked up.' if !$proto->{reference_genome};

    return { ok => @errors ? 0 : 1, errors => \@errors, warnings => \@warnings, facts => \%facts, samples => \@samples };
}

# ---------------------------------------------------------------------------
# runs
# ---------------------------------------------------------------------------

sub _new_run_id {
    my @c = ('a' .. 'z', 'A' .. 'Z', 0 .. 9);
    return 'pp_' . strftime('%Y%m%d_%H%M%S', localtime) . '_' . join('', map { $c[int(rand(@c))] } 1 .. 6);
}

sub _person_id { my $c = shift; return $c->user->get_object->get_sp_person_id; }

sub run : Path('/ajax/polyploid/run') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $p = try { decode_json($c->req->param('params') // '{}') } catch { undef };
    if (!$p) { $c->stash->{rest} = { error => 'Invalid parameters.' }; return; }

    my $chk = try { _check($c, $p) } catch { { ok => 0, errors => ["The checks could not run: $_"] } };
    if (!$chk->{ok}) {
        $c->stash->{rest} = { error => join(' ', @{ $chk->{errors} || [] }), check => $chk };
        return;
    }

    my $schema = _schema($c);
    my $dir = _work_dir($c);
    my $run_id = _new_run_id();
    my $base = "$dir/$run_id";
    my $wf = $p->{workflow};

    # samples (stock id, name) for the genotype step
    write_file("$base.samples.txt", join('', map { "$_->{stock_id}\t$_->{name}\n" } @{ $chk->{samples} }));

    # phenotypes
    my @traits = @{ $p->{traits} || [] };
    my $has_pheno = 0;
    if ($p->{dataset_id} && @traits) {
        my $err;
        try { _write_phenotypes($c, $schema, $p->{dataset_id}, \@traits, "$base.pheno.txt"); $has_pheno = 1; } catch { $err = $_; };
        if ($err) { $c->stash->{rest} = { error => "The phenotypes could not be read: $err" }; return; }
    }

    my $fam = $wf eq 'linkage_qtl' ? CXGN::Polyploid->new({ schema => $schema })->family($p->{family_id}) : undef;
    my $ds_name = $p->{dataset_id} ? try { CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $p->{dataset_id} })->name() } : undef;
    # 0 = cores available minus 2, decided on the node that runs the job
    my $ncpus = $c->config->{polyploid_ncpus} || 0;

    my %params = (
        workflow => $wf,
        ploidy => $p->{ploidy} + 0,
        traits => \@traits,
        pheno_summary => ($p->{pheno_summary} // 'mean') =~ /^(mean|blue|plots)$/ ? $p->{pheno_summary} : 'mean',
        filters => {
            marker_missing => _num($p->{filters}->{marker_missing}, 0.2),
            ind_missing => _num($p->{filters}->{ind_missing}, 0.2),
            maf => _num($p->{filters}->{maf}, 0.05),
            ($wf eq 'linkage_qtl' ? (seg_pval => (($p->{filters}->{seg_pval} // '') eq 'none' ? 'none' : 'bonferroni')) : ()),
        },
        ncpus => $ncpus + 0,
        inputs => {
            dataset_id => $p->{dataset_id}, dataset_name => $ds_name,
            protocol_id => $p->{protocol_id} + 0, protocol_name => $chk->{facts}->{protocol},
            reference_genome => $chk->{facts}->{reference_genome},
            species => $chk->{facts}->{species},
            family_id => $fam ? $fam->{stock_id} : undef, family_name => $fam ? $fam->{name} : undef,
            n_samples => scalar(@{ $chk->{samples} }),
        },
    );
    if ($wf eq 'linkage_qtl') {
        $params{parents} = { p1 => $fam->{female}->{name}, p2 => $fam->{male}->{name} };
        $params{progeny} = [ map { $_->{name} } @{ $fam->{progeny} } ];
        my $m = $p->{map} || {};
        $params{map} = {
            grouping => ($m->{grouping} // '') eq 'rf' ? 'rf' : 'chromosome',
            order => ($m->{order} // '') eq 'mds' ? 'mds' : 'genome',
            max_markers => int(_num($m->{max_markers}, 150)),
            error => _num($m->{error}, 0.05),
            expected_groups => $m->{expected_groups} && $m->{expected_groups} =~ /^\d+$/ ? $m->{expected_groups} + 0 : undef,
            chromosomes => [ grep { /^[\w.\-]+$/ } @{ $m->{chromosomes} || [] } ],
        };
        my $q = $p->{qtl} || {};
        $params{qtl} = {
            engine => $has_pheno ? ((($q->{engine} // '') =~ /^(qtlpoly|polyqtlR)$/) ? $q->{engine} : 'qtlpoly') : 'none',
            w_size => _num($q->{w_size}, 15), sig_fwd => _num($q->{sig_fwd}, 0.01), sig_bwd => _num($q->{sig_bwd}, 1e-4),
            d_sint => _num($q->{d_sint}, 1.5), perm => int(_num($q->{perm}, 100)),
        };
    } else {
        my $g = $p->{gwas} || {};
        my @models = grep { /^(additive|general|[1-3]-dom|diplo-additive|diplo-general)$/ } @{ $g->{models} || ['additive', '1-dom'] };
        $params{gwas} = {
            models => \@models,
            kinship => ($g->{kinship} // '') eq 'agh' ? 'agh' : 'gwaspoly',
            loco => $g->{loco} ? JSON::true : JSON::false,
            n_pc => int(_num($g->{n_pc}, 0)),
            threshold => (($g->{threshold} // '') =~ /^(M\.eff|Bonferroni|FDR|permute)$/) ? $g->{threshold} : 'M.eff',
            level => _num($g->{level}, 0.05),
            n_perm => int(_num($g->{n_perm}, 1000)),
        };
    }
    write_file("$base.params.json", { binmode => ':raw' }, _json()->encode(\%params));

    # database connection for the genotype step: read once, then deleted
    my $dbconf = _write_dbconf($c, $base);

    my $basepath = $c->config->{basepath};
    my $script = $wf eq 'gwas' ? 'gwas.R' : 'linkage_qtl.R';
    my $log = _shell_quote("$base.log");
    my $cmd = '( perl -I' . _shell_quote("$basepath/lib") . ' ' . _shell_quote("$basepath/bin/polyploid_genotypes.pl")
        . ' --conf=' . _shell_quote($dbconf) . " --protocol=$params{inputs}->{protocol_id} --samples=" . _shell_quote("$base.samples.txt")
        . " --ploidy=$params{ploidy} --out=" . _shell_quote("$base.geno.txt") . ' --report=' . _shell_quote("$base.report.json")
        . ' && Rscript ' . _shell_quote("$basepath/R/polyploid/$script") . ' --geno=' . _shell_quote("$base.geno.txt")
        . ($has_pheno ? ' --pheno=' . _shell_quote("$base.pheno.txt") : '')
        . ' --params=' . _shell_quote("$base.params.json") . ' --report=' . _shell_quote("$base.report.json")
        . ' --out=' . _shell_quote($base) . " ) > $log 2>&1; echo \$? > " . _shell_quote("$base.exit");

    my $label = $wf eq 'gwas' ? 'GWAS' : 'Linkage map' . ($params{qtl}->{engine} ne 'none' ? ' and QTL' : '');
    my $name = "Polyploid $label: " . ($fam ? $fam->{name} : $ds_name // "dataset $p->{dataset_id}");
    my $meta = {
        run_id => $run_id, workflow => $wf, name => $name, sp_person_id => _person_id($c),
        created => strftime('%Y-%m-%d %H:%M:%S', localtime), params => \%params,
    };
    my $err = _submit($c, $run_id, $cmd, $name, $meta);
    if ($err) {
        unlink($dbconf);    # never leave the connection file of a run that did not start
        $c->stash->{rest} = { error => $err };
        return;
    }
    $c->stash->{rest} = { run_id => $run_id, job_id => $meta->{job_id}, warnings => $chk->{warnings} };
}

# database connection for the genotype step of a run: read once by
# polyploid_genotypes.pl, then deleted
sub _write_dbconf {
    my ($c, $base) = @_;
    my $dbconf = "$base.dbconf.json";
    my $old_umask = umask(077);    # the file holds the database password: owner only from the start
    write_file($dbconf, encode_json({ (map { $_ => $c->config->{$_} } qw(dbhost dbname dbuser dbpass)), cache_root => $c->config->{cache_file_path} }));
    umask($old_umask);
    return $dbconf;
}

sub _num {
    my ($v, $default) = @_;
    return (defined $v && $v =~ /^\s*[0-9]*\.?[0-9]+([eE][-+]?[0-9]+)?\s*$/) ? $v + 0 : $default;
}

# dosage calling (updog / fitPoly / ClusterCall) or TubAR on an uploaded file
sub upload_run : Path('/ajax/polyploid/upload_run') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $tool = $c->req->param('tool') // '';
    my %script = (updog => 'dosage_call.R', fitpoly => 'dosage_call.R', clustercall => 'dosage_call.R', tubar => 'tubar.R');
    my %pkg = (updog => 'updog', fitpoly => 'fitPoly', clustercall => 'ClusterCall', tubar => 'TubAR');
    if (!$script{$tool}) { $c->stash->{rest} = { error => 'Unknown tool.' }; return; }
    my $versions = package_versions($c);
    if (!$versions->{$pkg{$tool}}) { $c->stash->{rest} = { error => "$pkg{$tool} is not installed on this server." }; return; }
    # read counts of updog: an uploaded VCF, or a protocol already loaded in Breedbase
    my $source = ($tool eq 'updog' && ($c->req->param('source') // '') eq 'protocol') ? 'protocol' : 'file';
    my ($upload, $fname, $ext, $counts_protocol, $samples);
    if ($source eq 'protocol') {
        my $pid = $c->req->param('counts_protocol_id') // '';
        my $dsid = $c->req->param('dataset_id') // '';
        if ($pid !~ /^\d+$/) { $c->stash->{rest} = { error => 'Choose the genotyping protocol with the read counts.' }; return; }
        if ($dsid !~ /^\d+$/) { $c->stash->{rest} = { error => 'Choose a dataset with the accessions to call.' }; return; }
        my $schema = _schema($c);
        my $ds = try { CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $dsid }) };
        my $acc = $ds ? (try { $ds->retrieve_accessions() } || []) : [];
        if (!@$acc) { $c->stash->{rest} = { error => 'The dataset has no accessions.' }; return; }
        my $poly = CXGN::Polyploid->new({ schema => $schema });
        ($counts_protocol) = grep { $_->{protocol_id} == $pid } @{ $poly->protocols() };
        if (!$counts_protocol) { $c->stash->{rest} = { error => 'Genotyping protocol not found.' }; return; }
        if (!$counts_protocol->{n_markers}) {
            $c->stash->{rest} = { error => 'This protocol has no marker details (old format): its read counts cannot be exported. Upload the VCF instead.' };
            return;
        }
        $samples = $acc;
        $fname = "$counts_protocol->{name} (" . scalar(@$acc) . ' accessions of dataset ' . $ds->name() . ')';
        $ext = 'vcf';
    } else {
        $upload = $c->req->upload('file');
        if (!$upload) { $c->stash->{rest} = { error => 'Choose a file to upload.' }; return; }
        $fname = basename($upload->filename);
        $ext = lc(($fname =~ /\.([A-Za-z0-9]+(\.gz)?)$/)[0] // '');
        my %ok = (tubar => [qw(zip)], updog => [qw(vcf vcf.gz csv txt tsv)], fitpoly => [qw(csv txt tsv)], clustercall => [qw(csv txt tsv)]);
        if (!grep { $_ eq $ext } @{ $ok{$tool} }) {
            $c->stash->{rest} = { error => "Upload a " . join(' or ', map { ".$_" } @{ $ok{$tool} }) . " file." };
            return;
        }
    }
    # positions of array markers from a protocol with the same marker names
    my $pos_pid = ($tool eq 'fitpoly' || $tool eq 'clustercall') ? ($c->req->param('positions_protocol_id') // '') : '';
    $pos_pid = '' if $pos_pid !~ /^\d+$/;
    my $ploidy = $c->req->param('ploidy') // 4;
    if ($tool ne 'tubar' && ($ploidy !~ /^\d+$/ || $ploidy < 2 || $ploidy > 12)) { $c->stash->{rest} = { error => 'Set the ploidy (2 to 12).' }; return; }
    if ($tool eq 'clustercall' && $ploidy != 4) { $c->stash->{rest} = { error => 'ClusterCall calls autotetraploids only (ploidy 4).' }; return; }

    my $dir = _work_dir($c);
    my $run_id = _new_run_id();
    my $base = "$dir/$run_id";
    my $input = "$base.input.$ext";
    if ($upload) {
        copy($upload->tempname, $input) or do { $c->stash->{rest} = { error => 'The file could not be saved.' }; return; };
    }

    my %params = (
        workflow => $tool, ploidy => $ploidy + 0, input_name => $fname, ncpus => ($c->config->{polyploid_ncpus} || 0) + 0,
        options => {
            model => scalar($c->req->param('model')) // 'norm',
            p1 => scalar($c->req->param('p1')) // '', p2 => scalar($c->req->param('p2')) // '',
            population => scalar($c->req->param('population')) // '',
            min_prob => _num(scalar($c->req->param('min_prob')), 0.95),
            colorcard => scalar($c->req->param('colorcard')) // 'none',
            unit_pattern => scalar($c->req->param('unit_pattern')) // '',
        },
    );
    $params{inputs} = { source => $source };
    if ($counts_protocol) {
        $params{inputs}->{counts_protocol_id} = $counts_protocol->{protocol_id} + 0;
        $params{inputs}->{protocol_id} = $counts_protocol->{protocol_id} + 0;
        $params{inputs}->{dataset_id} = $c->req->param('dataset_id') + 0;
        $params{inputs}->{reference_genome} = $counts_protocol->{reference_genome};
        $params{inputs}->{species} = $counts_protocol->{species};
    }
    if ($pos_pid) {
        my ($pp) = grep { $_->{protocol_id} == $pos_pid } @{ CXGN::Polyploid->new({ schema => _schema($c) })->protocols() };
        if (!$pp || !$pp->{n_markers}) { $c->stash->{rest} = { error => 'The protocol chosen for the marker positions has no marker details.' }; return; }
        $params{inputs}->{positions_protocol_id} = $pos_pid + 0;
        $params{inputs}->{reference_genome} = $pp->{reference_genome};
        $params{inputs}->{species} = $pp->{species};
    }
    write_file("$base.params.json", { binmode => ':raw' }, _json()->encode(\%params));
    my $basepath = $c->config->{basepath};
    my $dbconf = ($counts_protocol || $pos_pid) ? _write_dbconf($c, $base) : undef;
    my $export = '';
    my $perl = 'perl -I' . _shell_quote("$basepath/lib") . ' ' . _shell_quote("$basepath/bin/polyploid_genotypes.pl") . ' --conf=' . _shell_quote($dbconf // '');
    if ($counts_protocol) {
        write_file("$base.samples.txt", join('', map { "$_->[0]\t$_->[1]\n" } @$samples));
        $export = "$perl --protocol=$counts_protocol->{protocol_id} --samples=" . _shell_quote("$base.samples.txt")
            . ' --counts=' . _shell_quote($input) . ' --report=' . _shell_quote("$base.report.json") . ' && ';
    } elsif ($pos_pid) {
        $export = "$perl --protocol=$pos_pid --markers=" . _shell_quote("$base.markers.txt") . ' && ';
    }
    my $cmd = '( ' . $export . 'Rscript ' . _shell_quote("$basepath/R/polyploid/$script{$tool}") . " --engine=$tool --input=" . _shell_quote($input)
        . ' --params=' . _shell_quote("$base.params.json") . ' --out=' . _shell_quote($base)
        . ($pos_pid ? ' --markers=' . _shell_quote("$base.markers.txt") : '')
        . ' ) > ' . _shell_quote("$base.log") . ' 2>&1; echo $? > ' . _shell_quote("$base.exit");
    my %label = (updog => 'Dosage calling (updog)', fitpoly => 'Dosage calling (fitPoly)', clustercall => 'Dosage calling (ClusterCall)', tubar => 'Tuber images (TubAR)');
    my $meta = { run_id => $run_id, workflow => $tool, name => "$label{$tool}: $fname", sp_person_id => _person_id($c),
                 created => strftime('%Y-%m-%d %H:%M:%S', localtime), params => \%params };
    my $err = _submit($c, $run_id, $cmd, $meta->{name}, $meta);
    if ($err) {
        unlink($dbconf) if $dbconf;
        $c->stash->{rest} = { error => $err };
        return;
    }
    $c->stash->{rest} = { run_id => $run_id, job_id => $meta->{job_id} };
}

# submits the job; when Slurm has no usable node the command starts on the
# web server (same job record), as in the Analysis Pipeline
sub _submit {
    my ($c, $run_id, $cmd, $name, $meta) = @_;
    my $dir = _work_dir($c);
    # email at the end (default on), so the page does not need to stay open
    my $notify = $c->req->param('notify') // 1;
    if ($notify && $notify ne '0') {
        my $person = $c->user->get_object;
        my $email = $person->get_contact_email() || $person->get_private_email();
        my $site = $c->config->{main_production_site_url} || ($c->req->base =~ s{/$}{}r);
        if ($email) {
            $meta->{notify_email} = $email;
            $meta->{site_url} = $site;
            $cmd .= '; perl -I' . _shell_quote($c->config->{basepath} . '/lib') . ' '
                . _shell_quote($c->config->{basepath} . '/bin/polyploid_notify.pl') . ' ' . _shell_quote("$dir/$run_id")
                . ' >> ' . _shell_quote("$dir/$run_id.log") . ' 2>&1';
        }
    }
    write_file("$dir/$run_id.meta.json", { binmode => ':raw' }, _json()->encode($meta));
    my $job;
    my $err;
    try {
        $job = CXGN::Job->new({
            schema => _schema($c),
            people_schema => _people_schema($c),
            dbhost => $c->config->{dbhost}, dbname => $c->config->{dbname},
            dbuser => $c->config->{dbuser}, dbpass => $c->config->{dbpass},
            basepath => $c->config->{basepath},
            sp_person_id => $meta->{sp_person_id},
            name => $name,
            job_type => 'genotypic_analysis',
            cmd => $cmd,
            results_page => "/tools/polyploid?run_id=$run_id",
            cxgn_tools_run_config => {
                backend => $c->config->{backend},
                submit_host => $c->config->{cluster_host},
                temp_base => $dir,
                queue => $c->config->{web_cluster_queue},
                do_cleanup => 0,
                max_cluster_jobs => 1_000_000_000,
            },
        });
        if (_slurm_ready($c)) {
            $job->submit();
        } else {
            $job->store();
            my $finish = try { $job->generate_finish_timestamp_cmd() } catch { '' };
            system('setsid nohup bash -c ' . _shell_quote("($cmd$finish)") . ' > /dev/null 2>&1 < /dev/null &');
            $job->update_status('submitted');
            $meta->{started_locally} = 1;
        }
        $meta->{job_id} = $job->sp_job_id();
    } catch {
        $err = "The analysis could not be submitted: $_";
    };
    return $err if $err;
    write_file("$dir/$run_id.meta.json", { binmode => ':raw' }, _json()->encode($meta));
    return undef;
}

sub _slurm_ready {
    my $c = shift;
    return 1 if lc($c->config->{backend} // '') ne 'slurm';
    my $out = `timeout 5 sinfo -h -o %t 2>/dev/null` // '';
    return scalar(grep { /^\s*(idle|mix|mixed|alloc|allocated|comp|completing)\s*$/ } split /\n/, $out);
}

# meta of a run of the logged-in user, from the work dir or the archive;
# returns ($meta, $dir holding the files) or () when not found / not the owner
sub _run {
    my ($c, $run_id) = @_;
    return () if !defined $run_id || $run_id !~ $RUN_RE;
    my $pid = _person_id($c);
    foreach my $dir (_work_dir($c), _archive_dir($c, $pid) ? (_archive_dir($c, $pid) . "/$run_id") : ()) {
        my $f = "$dir/$run_id.meta.json";
        next if !-e $f;
        my $meta = try { decode_json(read_file($f, binmode => ':raw')) } or next;
        return () if ($meta->{sp_person_id} // -1) != $pid;
        return ($meta, $dir);
    }
    return ();
}

sub status : Path('/ajax/polyploid/status') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $run_id = $c->req->param('run_id');
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta) { $c->stash->{rest} = { error => 'Run not found.' }; return; }
    my $base = "$dir/$run_id";
    my $exit = -e "$base.exit" ? (read_file("$base.exit") =~ /(\d+)/)[0] : undef;
    my $log = -e "$base.log" ? read_file("$base.log") : '';
    my @lines = split /\n/, $log;
    my @tail = @lines > 30 ? @lines[-30 .. -1] : @lines;
    my $state;
    if (defined $exit) {
        $state = $exit == 0 ? 'finished' : 'failed';
        _archive($c, $meta, $dir) if $state eq 'finished' || -e "$base.results.json";
    } else {
        $state = $log ne '' ? 'running' : 'queued';
    }
    my ($progress) = reverse grep { /^\[polyploid\]/ } @lines;
    my @errors = grep { /^(ERROR|Error)/ } @lines;
    $c->stash->{rest} = { run_id => $run_id, state => $state, progress => ($progress // '') =~ s/^\[polyploid\]\s*//r,
                          log => join("\n", @tail), errors => \@errors, name => $meta->{name}, workflow => $meta->{workflow} };
}

# copies a finished run (meta, params, manifest, results, csv) to the archive
sub _archive {
    my ($c, $meta, $dir) = @_;
    my $adir = _archive_dir($c, $meta->{sp_person_id}) or return;
    my $run_id = $meta->{run_id};
    my $to = "$adir/$run_id";
    return if -e "$to/$run_id.archived";
    try {
        make_path($to);
        opendir(my $D, $dir) or die "cannot read $dir";
        foreach my $f (grep { /^\Q$run_id\E\.(meta\.json|params\.json|manifest\.json|results\.json|report\.json|log|exit|archived|\w+\.csv|calls\.vcf|genoprob\.rds)$/ } readdir($D)) {
            copy("$dir/$f", "$to/$f");
        }
        closedir($D);
        write_file("$to/$run_id.archived", strftime('%Y-%m-%d %H:%M:%S', localtime));
    } catch {
        print STDERR "Tools for polyploids: could not archive run $run_id: $_\n";
    };
}

sub results : Path('/ajax/polyploid/results') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $run_id = $c->req->param('run_id');
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta) { $c->stash->{rest} = { error => 'Run not found.' }; return; }
    my $base = "$dir/$run_id";
    if (!-e "$base.results.json") {
        my $log = -e "$base.log" ? read_file("$base.log") : '';
        my @err = grep { /^(ERROR|Error)/ } split /\n/, $log;
        $c->stash->{rest} = { error => @err ? join(' ', @err) : 'This run has no results.', meta => $meta };
        return;
    }
    my $res = try { decode_json(read_file("$base.results.json", binmode => ':raw')) } catch { undef };
    if (!$res) { $c->stash->{rest} = { error => 'The results could not be read.' }; return; }
    my $manifest = -e "$base.manifest.json" ? try { decode_json(read_file("$base.manifest.json", binmode => ':raw')) } : undef;
    my $report = -e "$base.report.json" ? try { decode_json(read_file("$base.report.json", binmode => ':raw')) } : undef;
    $c->stash->{rest} = { meta => $meta, results => $res, manifest => $manifest, genotype_report => $report };
}

sub runs : Path('/ajax/polyploid/runs') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $pid = _person_id($c);
    my %runs;
    my $add = sub {
        my $f = shift;
        my $m = try { decode_json(read_file($f, binmode => ':raw')) } or return;
        return if ($m->{sp_person_id} // -1) != $pid;
        my $d = $f =~ s{/[^/]+$}{}r;
        my $base = "$d/$m->{run_id}";
        my $exit = -e "$base.exit" ? (read_file("$base.exit") =~ /(\d+)/)[0] : undef;
        $runs{$m->{run_id}} ||= { run_id => $m->{run_id}, name => $m->{name}, workflow => $m->{workflow}, created => $m->{created},
                                  state => defined($exit) ? ($exit == 0 ? 'finished' : 'failed') : 'running',
                                  archived => -e "$base.archived" ? 1 : 0 };
    };
    my $wd = _work_dir($c);
    $add->($_) for glob("$wd/pp_*.meta.json");
    my $ad = _archive_dir($c, $pid);
    $add->($_) for ($ad && -d $ad) ? glob("$ad/pp_*/pp_*.meta.json") : ();
    $c->stash->{rest} = { runs => [ sort { $b->{created} cmp $a->{created} } values %runs ] };
}

# a file of a run: name is the part after the run id (e.g. map.csv)
sub file : Path('/ajax/polyploid/file') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $run_id = $c->req->param('run_id');
    my $name = $c->req->param('name') // '';
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta || $name !~ /^(\w+\.csv|calls\.vcf|manifest\.json|results\.json|params\.json|log|genoprob\.rds)$/) {
        $c->stash->{rest} = { error => 'File not found.' };
        return;
    }
    my $f = "$dir/$run_id.$name";
    if (!-e $f) { $c->stash->{rest} = { error => 'File not found.' }; return; }
    my $type = $name =~ /\.csv$/ ? 'text/csv' : $name =~ /\.vcf$/ ? 'text/plain' : $name =~ /\.json$/ ? 'application/json' : $name =~ /\.rds$/ ? 'application/octet-stream' : 'text/plain';
    $c->res->content_type($type);
    $c->res->header('Content-Disposition', qq{attachment; filename="$run_id.$name"});
    $c->res->body(scalar(read_file($f, binmode => ':raw')));
    $c->detach();
}

# ---------------------------------------------------------------------------
# loading called dosages with the standard genotype loader
# ---------------------------------------------------------------------------

sub _can_upload_genotypes {
    my $c = shift;
    my $role = $c->user->get_object->get_user_type() // '';
    return $role eq 'submitter' || $role eq 'curator';
}

sub load_options : Path('/ajax/polyploid/load_options') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $schema = _schema($c);
    my ($data) = try {
        CXGN::Trial::Search->new({ bcs_schema => $schema, trial_design_list => [ 'genotype_data_project' ] })->search();
    } catch { [] };
    my $dbh = $schema->storage->dbh;
    my $proto_q = $dbh->prepare("SELECT DISTINCT p.nd_protocol_id, p.name FROM nd_experiment_project nep
        JOIN nd_experiment_protocol npr ON npr.nd_experiment_id = nep.nd_experiment_id
        JOIN nd_protocol p ON p.nd_protocol_id = npr.nd_protocol_id WHERE nep.project_id = ?");
    my @projects;
    foreach my $t (@{ $data || [] }) {
        $proto_q->execute($t->{trial_id});
        my $pr = $proto_q->fetchall_arrayref();
        push @projects, {
            id => $t->{trial_id} + 0, name => $t->{trial_name}, year => $t->{year}, program => $t->{breeding_program_name},
            facility => $t->{genotyping_facility},
            protocols => [ map { { id => $_->[0] + 0, name => $_->[1] } } @$pr ],
        };
    }
    my $programs = try { CXGN::BreedersToolbox::Projects->new({ schema => $schema })->get_breeding_programs() } catch { [] };
    my @facilities = grep { length } map { s/^\s+|\s+$//gr } split /,/, ($c->config->{genotyping_facilities} // '');
    my $locations = $dbh->selectall_arrayref("SELECT nd_geolocation_id, description FROM nd_geolocation WHERE description IS NOT NULL AND description <> '' ORDER BY description") || [];
    my @species = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT DISTINCT species FROM organism o JOIN stock s ON s.organism_id = o.organism_id ORDER BY 1") || [] };
    $c->stash->{rest} = {
        can_upload => _can_upload_genotypes($c) ? 1 : 0,
        projects => [ sort { lc($a->{name}) cmp lc($b->{name}) } @projects ],
        programs => [ map { { id => $_->[0] + 0, name => $_->[1] } } @$programs ],
        facilities => \@facilities,
        locations => [ map { { id => $_->[0] + 0, name => $_->[1] } } @$locations ],
        species => \@species,
    };
}

sub archive_calls : Path('/ajax/polyploid/archive_calls') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    if (!_can_upload_genotypes($c)) {
        $c->stash->{rest} = { error => 'Loading genotypes needs a submitter or curator account.' };
        return;
    }
    my $run_id = $c->req->param('run_id');
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta) { $c->stash->{rest} = { error => 'Run not found.' }; return; }
    my $vcf = "$dir/$run_id.calls.vcf";
    if (!-e $vcf) { $c->stash->{rest} = { error => 'This run has no called genotypes (calls.vcf).' }; return; }
    if ($meta->{archived_calls_file_id}) {
        $c->stash->{rest} = { file_id => $meta->{archived_calls_file_id}, defaults => _load_defaults($meta) };
        return;
    }
    my $person = $c->user->get_object;
    my $uploader = CXGN::UploadFile->new({
        tempfile => $vcf,
        subdirectory => 'genotype_vcf_upload',
        archive_path => $c->config->{archive_path},
        archive_filename => "$run_id.calls.vcf",
        timestamp => strftime('%Y-%m-%d_%H:%M:%S', localtime),
        user_id => $person->get_sp_person_id(),
        user_role => $person->get_user_type(),
        file_type => 'genotype_data_vcf',
        metadata_schema => $c->dbic_schema('CXGN::Metadata::Schema'),
    });
    my ($file_id, $path) = try { $uploader->archive() } catch { () };
    if (!$file_id || !$path) { $c->stash->{rest} = { error => 'The called genotypes could not be archived for the upload.' }; return; }
    $meta->{archived_calls_file_id} = $file_id + 0;
    try { write_file("$dir/$run_id.meta.json", { binmode => ':raw' }, _json()->encode($meta)) };
    $c->stash->{rest} = { file_id => $file_id + 0, defaults => _load_defaults($meta) };
}

# suggested protocol fields for the calls of a run
sub _load_defaults {
    my $meta = shift;
    my $p = $meta->{params} || {};
    my $in = $p->{inputs} || {};
    my %engine = (updog => 'updog', fitpoly => 'fitPoly', clustercall => 'ClusterCall');
    my $eng = $engine{ $p->{workflow} // '' } // $p->{workflow};
    return {
        protocol_name => "$eng dosage calls ploidy $p->{ploidy} " . strftime('%Y-%m-%d', localtime),
        protocol_description => "Allele dosages (ploidy $p->{ploidy}) called with $eng in Breedbase Tools for polyploids, run $meta->{run_id}"
            . ($in->{source} && $in->{source} eq 'protocol' ? " from the read counts of genotyping protocol $in->{counts_protocol_id}" : " from $p->{input_name}") . '.',
        reference_genome => $in->{reference_genome} // '',
        species => $in->{species} // '',
        has_positions => ($in->{source} && $in->{source} eq 'protocol') || $in->{positions_protocol_id} || $p->{workflow} eq 'updog' ? 1 : 0,
    };
}

# ---------------------------------------------------------------------------
# candidate genes
# ---------------------------------------------------------------------------

# value of a config option for a reference genome: a plain value, or a hash
# (Config::General block) keyed by genome name, with 'default'
sub _per_genome {
    my ($c, $key, $genome) = @_;
    my $v = $c->config->{$key};
    return undef if !$v;
    return $v if !ref($v);
    return $v->{$genome // ''} // $v->{default} if ref($v) eq 'HASH';
    return undef;
}

sub _norm_chrom {
    my $ch = lc(shift // '');
    $ch =~ s/^(chr|chromosome|ch)[_ ]?//;
    $ch =~ s/^0+(?=\d)//;
    return $ch;
}

sub candidates : Path('/ajax/polyploid/candidates') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $run_id = $c->req->param('run_id');
    my $region_id = $c->req->param('region') // '';
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta) { $c->stash->{rest} = { error => 'Run not found.' }; return; }
    my $base = "$dir/$run_id";
    my $res = try { decode_json(read_file("$base.results.json", binmode => ':raw')) };
    my ($region) = grep { ($_->{region} // '') eq $region_id } @{ ($res || {})->{regions} || [] };
    if (!$region) { $c->stash->{rest} = { error => 'Region not found.' }; return; }
    my $genome = ($meta->{params}->{inputs} || {})->{reference_genome};

    my $cache = "$base.candidates.json";
    my $cached = -e $cache ? try { decode_json(read_file($cache, binmode => ':raw')) } : undef;
    if ($cached && $cached->{$region_id}) { $c->stash->{rest} = $cached->{$region_id}; return; }

    my %out = (region => $region, reference_genome => $genome, genes => [], sources => []);
    my $gff = _per_genome($c, 'polyploid_gene_gff3', $genome);
    my $species = _per_genome($c, 'polyploid_ensembl_species', $genome);
    if ($gff && -e $gff) {
        my $genes = try { _gff_genes($gff, $region) } catch { push @{ $out{errors} }, "GFF3: $_"; [] };
        push @{ $out{genes} }, @$genes;
        push @{ $out{sources} }, 'GFF3 ' . basename($gff);
    }
    if ($species && !@{ $out{genes} }) {
        my $genes = try { _ensembl_genes($species, $region) } catch { push @{ $out{errors} }, "Ensembl: $_"; [] };
        push @{ $out{genes} }, @$genes;
        push @{ $out{sources} }, "Ensembl REST ($species)";
    }
    if (!$gff && !$species) {
        $out{note} = 'No gene annotation is configured for ' . ($genome || 'this reference genome')
            . '. Ask the site administrator to set polyploid_gene_gff3 (or polyploid_ensembl_species) in sgn_local.conf.';
    }
    _link_genes($c, $out{genes}, ($meta->{params}->{inputs} || {})->{species});
    $out{sgn} = _sgn_species(($meta->{params}->{inputs} || {})->{species}) ? 1 : 0;
    @{ $out{genes} } = sort { $a->{start} <=> $b->{start} } @{ $out{genes} };
    $cached ||= {};
    $cached->{$region_id} = \%out;
    try { write_file($cache, { binmode => ':raw' }, _json()->encode($cached)) };
    $c->stash->{rest} = \%out;
}

# Solanaceae (and coffee) species are curated on SGN, solgenomics.net
sub _sgn_species {
    my $species = shift // '';
    return $species =~ /^\s*(Solanum|Capsicum|Nicotiana|Petunia|Coffea|Physalis|tomato|potato|pepper|eggplant|tobacco)\b/i;
}

# links of each gene: its page in this database when the gene is a feature
# here (as on SGN itself), and its SGN page for species curated there
sub _link_genes {
    my ($c, $genes, $species) = @_;
    return if !$genes || !@$genes;
    my $sgn = _sgn_species($species) ? ($c->config->{polyploid_sgn_url} || 'https://solgenomics.net') : undef;
    my %by;
    foreach my $g (@$genes) {
        push @{ $by{$_} }, $g for grep { defined && length } ($g->{id}, $g->{name});
        if ($sgn) {
            my $term = $g->{name} // $g->{id};
            $term =~ s/^gene://;
            $g->{sgn_url} = "$sgn/search/quick?term=" . _uri_escape($term);
        }
    }
    my @names = keys %by;
    return if !@names;
    my $rows = try {
        my $dbh = _schema($c)->storage->dbh;
        my $ph = join(',', map { '?' } @names);
        $dbh->selectall_arrayref("SELECT f.feature_id, f.uniquename, f.name FROM feature f
                                    JOIN cvterm t ON t.cvterm_id = f.type_id AND t.name IN ('gene', 'mRNA')
                                  WHERE f.uniquename IN ($ph) OR f.name IN ($ph)", undef, @names, @names);
    } catch { [] };
    foreach my $r (@$rows) {
        foreach my $k (grep { defined } ($r->[1], $r->[2])) {
            $_->{local_url} ||= "/feature/$r->[0]/details" for @{ $by{$k} || [] };
        }
    }
}

sub _uri_escape { my $s = shift // ''; $s =~ s/([^A-Za-z0-9._~-])/sprintf('%%%02X', ord($1))/ge; return $s; }

# genes of a GFF3 file (plain or .gz) that overlap the region
sub _gff_genes {
    my ($file, $r) = @_;
    my $fh;
    if ($file =~ /\.gz$/) {
        require IO::Uncompress::Gunzip;
        $fh = IO::Uncompress::Gunzip->new($file) or die "cannot read $file\n";
    } else {
        open($fh, '<', $file) or die "cannot read $file\n";
    }
    my $want = _norm_chrom($r->{chrom});
    my @g;
    while (my $l = <$fh>) {
        next if $l =~ /^#/;
        my @f = split /\t/, $l;
        next if @f < 9 || $f[2] ne 'gene';
        next if _norm_chrom($f[0]) ne $want;
        next if $f[4] < $r->{start} || $f[3] > $r->{end};
        my %a = map { my ($k, $v) = split /=/, $_, 2; ($k => _unescape($v)) } split /;/, ($f[8] =~ s/\s+$//r);
        push @g, { id => $a{ID} // $a{Name}, name => $a{Name} // $a{ID}, chrom => $f[0], start => $f[3] + 0, end => $f[4] + 0,
                   strand => $f[6], description => $a{Note} // $a{description} // $a{product} // $a{function} // '',
                   biotype => $a{biotype} // $a{gene_biotype} // '' };
        last if @g >= 2000;
    }
    close($fh);
    return \@g;
}

sub _unescape { my $v = shift // ''; $v =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge; return $v; }

# genes of a region from the Ensembl REST API (Ensembl Plants species)
sub _ensembl_genes {
    my ($species, $r) = @_;
    require LWP::UserAgent;
    my $ua = LWP::UserAgent->new(timeout => 20, agent => 'Breedbase');
    my $chrom = _norm_chrom($r->{chrom});
    my ($start, $end) = (int($r->{start}), int($r->{end}));
    die "the region is larger than 5 Mb\n" if $end - $start > 5_000_000;
    my $url = "https://rest.ensembl.org/overlap/region/$species/$chrom:$start-$end?feature=gene;content-type=application/json";
    my $resp = $ua->get($url);
    die $resp->status_line . "\n" if !$resp->is_success;
    my $list = decode_json($resp->decoded_content(charset => 'none'));
    return [ map { {
        id => $_->{gene_id} // $_->{id}, name => $_->{external_name} // $_->{gene_id} // $_->{id}, chrom => $_->{seq_region_name},
        start => $_->{start}, end => $_->{end}, strand => ($_->{strand} // 0) > 0 ? '+' : '-',
        description => $_->{description} // '', biotype => $_->{biotype} // '',
        url => "https://plants.ensembl.org/$species/Gene/Summary?g=" . ($_->{gene_id} // $_->{id}),
    } } @$list ];
}

1;
