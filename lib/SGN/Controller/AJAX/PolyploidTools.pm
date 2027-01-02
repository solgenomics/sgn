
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
  POST /ajax/polyploid/run                 also plans a mapping cross (workflow crossplan):
                                           crossing records, then markers and family size;
                                           or the induction of dihaploids (workflow dihaploid);
                                           or selects the dihaploids obtained (workflow dhselect);
                                           or applies trait markers to accessions (workflow mas)
  GET  /ajax/polyploid/trait_markers?protocol_id=  catalogue of trait markers
  GET  /ajax/polyploid/trait_marker_template       Excel template to load markers
  POST /ajax/polyploid/upload_trait_markers        checks a filled in template; confirm=1 stores it
  POST /ajax/polyploid/save_trait_marker, delete_trait_marker, link_trait_marker
  GET  /ajax/polyploid/marker_sets?protocol_id=    saved marker sets, own and shared
  POST /ajax/polyploid/save_marker_set, delete_marker_set
  POST /ajax/polyploid/save_marker_tests   keeps the marker tests of a run in the catalogue
  POST /ajax/polyploid/upload_run          starts a dosage calling (updog, fitPoly, ClusterCall) or TubAR run on an uploaded file
  GET  /ajax/polyploid/status?run_id=      state of a run and the end of its log
  POST /ajax/polyploid/stop                stops a run that is queued or running (run_id)
  GET  /ajax/polyploid/results?run_id=     results and manifest of a finished run
  GET  /ajax/polyploid/runs                the user's runs
  GET  /ajax/polyploid/file?run_id=&name=  a result file of a run (csv, json)
  GET  /ajax/polyploid/candidates?run_id=&region=  genes in a QTL / GWAS region
  GET  /ajax/polyploid/load_options        genotyping projects (with their protocol),
                                           breeding programs, facilities: where to load calls
  GET  /ajax/polyploid/call_defaults?run_id=  names proposed for the protocol of called dosages
  POST /ajax/polyploid/archive_calls       archives the VCF of a dosage calling run as a
                                           genotype upload file (file_id)

A VCF, new or of called dosages, goes into Breedbase through the Upload
Genotypes wizard (upload_genotyping_data_dialogs.mas) opened by the page, in a
genotyping project and protocol, new or existing. The loader keeps GT 0/0/1/1, so the protocol is then read by the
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
use File::Temp;
use JSON;
use Try::Tiny;
use POSIX qw | strftime |;
use CXGN::Dataset;
use CXGN::Job;
use CXGN::Polyploid;
use CXGN::Polyploid::CrossPlan;
use CXGN::Polyploid::Dihaploid;
use CXGN::Polyploid::LinkageMap;
use CXGN::Polyploid::ReferenceMaps;
use CXGN::Polyploid::TraitMarkers;
use Text::CSV;
use CXGN::UploadFile;
use SGN::Image;
use CXGN::Onto;
use CXGN::Polyploid::TubarStore;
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
    my $trials = $ds->retrieve_trials() || [];
    my $validated = $poly->validated_traits([ map { $_->[0] } @$trials ]);
    return {
        dataset_id => $id + 0,
        name => $ds->name(),
        n_accessions => scalar(@$acc),
        trials => [ map { { id => $_->[0], name => $_->[1], validated_traits => $validated->{ $_->[0] } || [] } } @$trials ],
        families => $poly->families_of_accessions([ map { $_->[0] } @$acc ]),
        traits => [ map { { id => $_->[0], name => $_->[1], source => $sources->{$_->[1]} } } @$traits ],
        protocols => [ map { { id => $_->[0], name => $_->[1] } } @{ $ds->retrieve_genotyping_protocols() || [] } ],
        accession_ploidy => \%pcount,
    };
}

# plot level phenotypes of a dataset: accession, trial, then the traits;
# returns the accessions ({stock_id => name}) that have a value
sub _write_phenotypes {
    my ($c, $schema, $dataset_id, $traits, $file, $validated) = @_;
    # validated trials: values marked as outliers (Quality Control, dataset
    # outliers) are left out, as "Use validated trials" in the other tools
    my $ds = CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $dataset_id,
                                  exclude_dataset_outliers => $validated ? 1 : 0, exclude_phenotype_outlier => $validated ? 1 : 0 });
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
    my $r = try { _check($c, $p) } catch { { error => "The checks could not run: $_" } };
    delete @$r{qw(plan records clone_samples)};    # only for the run
    $c->stash->{rest} = $r;
}

# returns {ok, errors => [...], warnings => [...], facts => {...}, samples => [{stock_id, name, role}]}
sub _check {
    my ($c, $p) = @_;
    my $schema = _schema($c);
    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my (@errors, @warnings, %facts, @samples);
    my $wf = $p->{workflow} // '';
    return _check_stored_map($c, $p) if $wf eq 'linkage_qtl' && $p->{stored_map_id};
    return _check_crossplan($c, $p) if $wf eq 'crossplan';
    return _check_dihaploid($c, $p) if $wf eq 'dihaploid';
    return _check_dhselect($c, $p) if $wf eq 'dhselect';
    return _check_mas($c, $p) if $wf eq 'mas';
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
        push @errors, 'updog is not installed on this server: choose a protocol with dosage calls.' if _from_counts($p) && !$versions->{updog};
        push @errors, 'MAPpoly maps even ploidy levels only (2, 4, 6, 8...).' if $ploidy && $ploidy % 2;
        push @errors, _polyqtlr_ploidy_msg($ploidy) if $engine eq 'polyqtlR' && $ploidy && $ploidy > 6;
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
        # mapping population: a cross / family name (parents from the pedigree,
        # which can be replaced), or two parents chosen by name with the
        # accessions of the dataset as progeny
        my $source = ($p->{progeny_source} // '') eq 'dataset' ? 'dataset' : 'family';
        my $fam = $source eq 'family' && $p->{family_id} && $p->{family_id} =~ /^\d+$/ ? $poly->family($p->{family_id}) : undef;
        if ($source eq 'family' && !$fam) {
            return { ok => 0, errors => ['Choose a biparental family (a cross or a family name), or give the two parents and use the accessions of the dataset as progeny.'], warnings => [], facts => {} };
        }
        if ($source eq 'dataset' && !$p->{dataset_id}) {
            return { ok => 0, errors => ['Choose the dataset whose accessions are the progeny.'], warnings => [], facts => {} };
        }
        my %par = (P1 => $fam ? $fam->{female} : undef, P2 => $fam ? $fam->{male} : undef);
        foreach my $k (qw(P1 P2)) {
            my $name = ($p->{parents} || {})->{lc $k} // '';
            $name =~ s/^\s+|\s+$//g;
            next if $name eq '';
            my $acc = $poly->accession_by_name($name);
            if (!$acc) { push @errors, "Parent $k: no accession named '$name' in the database."; next; }
            push @warnings, "Parent $k: $acc->{name} is used instead of $par{$k}->{name} recorded in the pedigree." if $par{$k} && $par{$k}->{stock_id} != $acc->{stock_id};
            $par{$k} = $acc;
        }
        $facts{family} = $fam ? $fam->{name} : undef;
        my @progeny = $fam ? @{ $fam->{progeny} }
                           : map { { stock_id => $_, name => $pheno_acc{$_} } } sort { $pheno_acc{$a} cmp $pheno_acc{$b} } keys %pheno_acc;
        if (!$par{P1} || !$par{P2}) {
            push @errors, $fam ? 'The family has no ' . join(' and ', map { $_ eq 'P1' ? 'female parent (P1)' : 'male parent (P2)' } grep { !$par{$_} } qw(P1 P2))
                                 . ' recorded: give the parent accession(s) by name.'
                               : 'Give both parent accessions.';
        } elsif ($par{P1}->{stock_id} == $par{P2}->{stock_id}) {
            push @errors, 'Both parents are the same accession (a selfed family): MAPpoly needs a full-sib family of two different parents.';
        } else {
            push @samples, { stock_id => $par{P1}->{stock_id}, name => $par{P1}->{name}, role => 'P1' };
            push @samples, { stock_id => $par{P2}->{stock_id}, name => $par{P2}->{name}, role => 'P2' };
            # the parents are never progeny of themselves
            @progeny = grep { $_->{stock_id} != $par{P1}->{stock_id} && $_->{stock_id} != $par{P2}->{stock_id} } @progeny;
        }
        # optional: is this an F1 full-sib family of P1 x P2? (MAPpoly, QTLpoly
        # and polyqtlR assume it). Pedigree here; genotypes in the job.
        if ($p->{population_check} && $p->{population_check}->{on} && $par{P1} && $par{P2}) {
            my %pop = (checked => JSON::true);
            if ($fam) {
                my $types = $poly->cross_types($fam->{stock_id});
                $pop{cross_types} = $types;
                my %why = (
                    self => 'a self (S1) has one parent', bulk_self => 'bulk selfs have one parent',
                    open => 'the pollen parent of open pollination is unknown', bulk_open => 'the pollen parent of open pollination is unknown',
                    polycross => 'the pollen parent of a polycross is unknown', bulk => 'a bulk mixes several crosses',
                    doubled_haploid => 'doubled haploids are not an F1 family',
                );
                my @bad = grep { $why{$_} } sort keys %$types;
                push @warnings, "Population: $fam->{name} has crosses of type " . join(', ', map { "$_ ($types->{$_}: $why{$_})" } @bad)
                    . '. MAPpoly and the QTL tools assume an F1 full-sib family of two outcrossing parents; the map may be wrong.' if @bad;
                push @warnings, "Population: no cross type is recorded for $fam->{name}; check it is an F1 of the two parents." if !%$types || (keys(%$types) == 1 && $types->{unknown});
            }
            # progeny whose recorded parents are not P1 x P2 (another cross, a
            # later generation, a self) are left out
            my %pp = map { $_ => 1 } ($par{P1}->{stock_id}, $par{P2}->{stock_id});
            my $ped = $poly->pedigree_of([ map { $_->{stock_id} } @progeny ]);
            my (@keep, @out);
            foreach my $pr (@progeny) {
                my $d = $ped->{ $pr->{stock_id} };
                my @rec = grep { $_ } ($d->{female}, $d->{male});
                my $reason;
                if (@rec == 2 && $rec[0]->{stock_id} == $rec[1]->{stock_id}) {
                    $reason = "self of $rec[0]->{name}";
                } elsif (my @other = grep { !$pp{ $_->{stock_id} } } @rec) {
                    $reason = 'recorded parent(s) ' . join(' x ', map { $_->{name} } @rec) . ' are not P1 x P2';
                }
                if ($reason) { push @out, { name => $pr->{name}, reason => $reason }; } else { push @keep, $pr; }
            }
            $pop{n_with_pedigree} = scalar(grep { $ped->{ $_->{stock_id} } } @progeny);
            $pop{excluded} = \@out;
            if (@out) {
                push @warnings, 'Population: ' . scalar(@out) . ' progeny are left out because their pedigree is not P1 x P2 (e.g. '
                    . join('; ', map { "$_->{name}: $_->{reason}" } @out[0 .. ($#out < 2 ? $#out : 2)]) . ').';
                @progeny = @keep;
            }
            $facts{population} = \%pop;
        }
        push @samples, map { { %$_, role => 'progeny' } } @progeny;
        $facts{progeny} = scalar(@progeny);
        $facts{parents} = { p1 => $par{P1} ? $par{P1}->{name} : undef, p2 => $par{P2} ? $par{P2}->{name} : undef };
        my $fam_ploidy = $fam ? $fam->{ploidy} : undef;
        if ($fam_ploidy && $ploidy && $fam_ploidy != $ploidy) {
            push @warnings, "The parents are recorded as ploidy $fam_ploidy in Breedbase, not $ploidy.";
        }
        if ($p->{dataset_id} && $fam) {
            my $n = grep { exists $pheno_acc{$_->{stock_id}} } @progeny;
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
    if (_from_counts($p)) {
        # the job calls the dosages: the protocol must hold reads, whatever its GT
        $facts{from_counts} = 1;
        push @errors, 'No read counts (FORMAT AD, or RA and AO) were found in this protocol: dosages cannot be called from it. Choose a protocol loaded from a VCF with reads, or use the dosage calls.' if !$sp->{counts};
    } elsif ($total && $ploidy) {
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
    my $sp_warning = CXGN::Polyploid::ReferenceMaps->species_warning($proto->{species}, $ploidy, $wf);
    push @warnings, $sp_warning if $sp_warning;
    $facts{protocol} = $proto->{name};
    $facts{n_markers} = $proto->{n_markers};
    push @errors, 'This protocol has no marker details (old format): its read counts cannot be exported. Load the VCF again.' if _from_counts($p) && !$proto->{n_markers};
    if (!$proto->{n_markers}) {
        # old protocols: no marker details (chromosome, position) stored
        if ($wf eq 'gwas') {
            push @errors, 'This protocol has no marker positions (it was loaded in the old format without marker details); GWAS needs chromosome and position. Reload the genotypes from a VCF.';
        } elsif (($p->{map}->{grouping} // '') !~ /^(rf|reference)$/) {
            push @warnings, 'This protocol has no marker positions: markers will be grouped and ordered from recombination fractions (slower).';
        }
    }
    if ($wf eq 'linkage_qtl' && ($p->{map}->{grouping} // '') eq 'reference') {
        my $lm = CXGN::Polyploid::LinkageMap->new({ schema => $schema, archive_path => $c->config->{archive_path} });
        my $ref = $lm->get($p->{map}->{reference_map_id});
        if (!$ref) {
            push @errors, 'Choose the reference linkage map that groups and orders the markers.';
        } else {
            my $ri = $ref->{info} || {};
            $facts{reference_map} = { map_id => $ref->{map_id}, name => $ref->{name}, n_markers => $ref->{n_markers}, n_groups => $ref->{n_groups}, species => $ri->{species} };
            push @warnings, "The reference map is for $ri->{species}, the genotyping protocol for $proto->{species}."
                if $ri->{species} && $proto->{species} && lc($ri->{species}) ne lc($proto->{species});
            # the run places the markers by name, or by chromosome and position:
            # count them now, not after the job has started
            my $markers = $poly->protocol_markers($protocol_id);
            my $hit = @$markers ? $lm->match_markers($ref->{map_id}, $markers) : undef;
            $facts{reference_map}->{match} = $hit;
            if (!$hit) {
                push @warnings, 'The markers of this protocol are not listed in Breedbase: the run tells how many are on the reference map.';
            } elsif ($hit->{placed} < 20) {
                my ($best) = sort { $b->{placed} <=> $a->{placed} } grep { $_->{map_id} != $ref->{map_id} && $_->{placed} >= 20 } @{ _map_matches($c, $lm, $markers) };
                push @errors, "Only $hit->{placed} of the $hit->{markers} markers of '" . ($proto->{name} // $protocol_id) . "' are on the reference map '$ref->{name}' (by name, or by chromosome and position); at least 20 are needed. "
                    . ($best ? "Choose '$best->{name}' instead: $best->{placed} of $best->{markers} markers are on it."
                             : 'No other reference map of this site fits: group the markers by chromosome or by recombination (step 3), or load a map with these markers.');
            } elsif ($hit->{placed} < $hit->{markers}) {
                push @warnings, "$hit->{placed} of the $hit->{markers} markers of the protocol are on the reference map; the other " . ($hit->{markers} - $hit->{placed}) . ' are left out.';
            }
        }
    }
    push @warnings, 'The protocol has no reference assembly recorded: candidate genes cannot be looked up.' if !$proto->{reference_genome};

    _validated_facts($c, $schema, $poly, $p, \@traits, \@warnings, \%facts);

    return { ok => @errors ? 0 : 1, errors => \@errors, warnings => \@warnings, facts => \%facts, samples => \@samples };
}

# how many of these markers are on each reference map shown on this site
sub _map_matches {
    my ($c, $lm, $markers) = @_;
    return [ map { { map_id => $_->{map_id}, name => $_->{name}, %{ $lm->match_markers($_->{map_id}, $markers) } } }
             grep { $_->{kind} eq 'reference' && CXGN::Polyploid::ReferenceMaps->shown($c->config->{polyploid_reference_maps}, $_->{info}->{catalogue_id}) } @{ $lm->list() } ];
}

# for the map picker: the markers of a protocol on each reference map
sub map_match : Path('/ajax/polyploid/map_match') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $schema = _schema($c);
    my $markers = CXGN::Polyploid->new({ schema => $schema })->protocol_markers(scalar $c->req->param('protocol_id'));
    my $lm = CXGN::Polyploid::LinkageMap->new({ schema => $schema, archive_path => $c->config->{archive_path} });
    $c->stash->{rest} = { maps => @$markers ? _map_matches($c, $lm, $markers) : [] };
}

# a new linkage map from read counts: the job calls the dosages first
sub _from_counts { my $p = shift; return ($p->{workflow} // '') eq 'linkage_qtl' && !$p->{stored_map_id} && (($p->{dosage} || {})->{from} // '') eq 'counts'; }

# the accessions of a list, or of a dataset when there is no list:
# ([[stock_id, name]], name of the source, error)
sub _accessions_of {
    my ($c, $schema, $list_id, $dataset_id, $warnings) = @_;
    my $dbh = $schema->storage->dbh;
    my ($acc, $source);
    if (($list_id // '') =~ /^\d+$/) {
        my ($lname, $owner, $public) = $dbh->selectrow_array('SELECT name, owner, is_public FROM sgn_people.list WHERE list_id = ?', undef, $list_id);
        return (undef, undef, 'List not found.') if !defined $lname;
        return (undef, undef, 'This list is private to another user.') if !$public && ($owner // -1) != _person_id($c);
        my $names = $dbh->selectcol_arrayref('SELECT content FROM sgn_people.list_item WHERE list_id = ? ORDER BY list_item_id', undef, $list_id);
        $acc = $dbh->selectall_arrayref("SELECT s.stock_id, s.uniquename FROM stock s JOIN cvterm t ON t.cvterm_id = s.type_id AND t.name = 'accession'
                                          WHERE s.is_obsolete = false AND s.uniquename = ANY(?) ORDER BY s.uniquename", undef, $names);
        my %ok = map { $_->[1] => 1 } @$acc;
        my @unknown = grep { !$ok{$_} } @$names;
        push @$warnings, scalar(@unknown) . ' name(s) of the list are not accessions and are left out (e.g. ' . join(', ', @unknown[0 .. ($#unknown < 4 ? $#unknown : 4)]) . ').' if @unknown;
        $source = "list $lname";
    } elsif (($dataset_id // '') =~ /^\d+$/) {
        my $ds = CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $dataset_id });
        $acc = $ds->retrieve_accessions() || [];
        $source = 'dataset ' . $ds->name();
    } else {
        return (undef, undef, 'Choose the accessions: a list of accessions or a dataset.');
    }
    return ($acc, $source);
}

# plan a mapping cross (crossplan): the candidate parents (an accession list or
# the accessions of a dataset), their crossing records and genotypes. The plan
# (CXGN::Polyploid::CrossPlan) is made here, the R step reads it.
sub _check_crossplan {
    my ($c, $p) = @_;
    my $schema = _schema($c);
    my $dbh = $schema->storage->dbh;
    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my $o = $p->{crossplan} || {};
    my (@errors, @warnings, %facts);
    my $stop = sub { return { ok => 0, errors => [@_], warnings => [], facts => {} } };

    my $ploidy = $p->{ploidy} // '';
    return $stop->('Choose the ploidy of the parents: 2 or 4. The crossing rules are those of potato at these two levels.') if $ploidy !~ /^[24]$/;

    my ($acc, $source, $err) = _accessions_of($c, $schema, $o->{list_id}, $p->{dataset_id}, \@warnings);
    return $stop->($err) if $err;
    return $stop->(scalar(@$acc) . ' candidate parents: choose 60 or fewer.') if @$acc > 60;
    my $cp = CXGN::Polyploid::CrossPlan->new({ schema => $schema });
    my $level = $poly->ploidy_of([ map { $_->[0] } @$acc ]);
    my $info = $cp->crossability([ map { $_->[0] } @$acc ], $ploidy);
    # dihaploids: their 4x clone, and a pedigree without the haploid inducer
    my $ped = $poly->pedigree_of([ map { $_->[0] } @$acc ]);
    my @mothers = map { $_->{female} ? $_->{female}->{stock_id} : () } values %$ped;
    my ($clone_of, $clean_ped) = CXGN::Polyploid::Dihaploid::sources($ped, { %$level, %{ $poly->ploidy_of(\@mothers) } });
    my $clone_info = $cp->crossability([ map { $_->{stock_id} } values %$clone_of ]);
    my %same_s;
    foreach my $id (keys %$clone_of) {
        my $s = CXGN::Polyploid::CrossPlan::s_alleles($clone_info->{ $clone_of->{$id}->{stock_id} }->{s_genotype}, 4);
        $same_s{$id} = CXGN::Polyploid::Dihaploid::same_type_chance($s) if $s;
    }
    my @cand = map { { stock_id => $_->[0] + 0, name => $_->[1], ploidy => $level->{ $_->[0] },
                       ebn => $clone_of->{ $_->[0] } ? CXGN::Polyploid::Dihaploid::dihaploid_ebn($info->{ $_->[0] }->{ebn}, ($clone_info->{ $clone_of->{ $_->[0] }->{stock_id} } || {})->{ebn}) : $info->{ $_->[0] }->{ebn},
                       s_genotype => $info->{ $_->[0] }->{s_genotype},
                       source => ($clone_of->{ $_->[0] } || {})->{name}, source_id => ($clone_of->{ $_->[0] } || {})->{stock_id}, same_s => $same_s{ $_->[0] } } } sort { $a->[1] cmp $b->[1] } @$acc;
    my @fit = grep { !$_->{ploidy} || $_->{ploidy} == $ploidy } @cand;
    push @warnings, (@cand - @fit) . " candidate(s) have another ploidy: they are shown in the table, but a mapping family needs both parents at ${ploidy}x." if @fit < @cand;
    my $unknown = grep { !$_->{ploidy} } @cand;
    push @warnings, "$unknown candidate(s) have no ploidy recorded and are taken as ${ploidy}x: record it (ploidy_level) if this is wrong." if $unknown;
    return $stop->('Only ' . scalar(@fit) . " candidate parent(s) at ${ploidy}x: at least 2 are needed.") if @fit < 2;
    my $no_ebn = grep { !$_->{ebn} } @cand;
    push @warnings, "$no_ebn candidate(s) have no EBN: record endosperm_balance_number, their EBN is not checked." if $no_ebn;
    my @bad_s = grep { ($_->{s_genotype} // '') ne '' && !CXGN::Polyploid::CrossPlan::s_alleles($_->{s_genotype}, $_->{ploidy} || $ploidy) } @cand;
    push @warnings, 'S genotype not used, it needs one allele per chromosome copy (e.g. S1S2 at 2x): ' . join(', ', map { "$_->{name} ($_->{s_genotype})" } @bad_s) . '.' if @bad_s;
    $facts{with_s_genotype} = scalar(grep { ($_->{s_genotype} // '') ne '' } @cand) - @bad_s;
    $facts{with_ebn} = @cand - $no_ebn;
    $facts{dihaploids} = scalar(keys %$clone_of);

    my @ids = map { $_->{stock_id} } @cand;
    my $species = $dbh->selectcol_arrayref('SELECT DISTINCT o.species FROM stock s JOIN organism o ON o.organism_id = s.organism_id WHERE s.stock_id = ANY(?)', undef, \@ids);
    my @foreign = grep { ($_ // '') !~ /^solanum\b/i } @$species;
    push @warnings, 'The self-incompatibility rules are those of potato; these accessions include ' . join(', ', map { $_ // 'an unknown species' } @foreign) . '.' if @foreign;

    my $min = int(_num($o->{min_flowers}, 10));
    my $germ = _num($o->{germination}, 0.7);
    my $n = int(_num($o->{n_progeny}, 200));
    push @errors, 'Flowers for a clear failure: 3 to 200.' if $min < 3 || $min > 200;
    push @errors, 'Seeds that become a plant in the trial: more than 0 and up to 100%.' if $germ <= 0 || $germ > 1;
    push @errors, 'Family size: 50 to 2000.' if $n < 50 || $n > 2000;
    return { ok => 0, errors => \@errors, warnings => \@warnings, facts => \%facts } if @errors;

    my $records = $cp->records(\@ids);
    my $plan = CXGN::Polyploid::CrossPlan::analyse($records, \@cand, { ploidy => $ploidy, min_flowers => $min, pedigree => $clean_ped });
    my $k = $plan->{counts};
    $facts{candidates} = scalar(@cand);
    $facts{crossing_records} = $k;
    push @warnings, 'No cross of these parents has a result (fruits, seeds or progeny) recorded: every cross will be "unknown".' if !$k->{used};
    push @warnings, "$k->{no_result} cross(es) have no fruits, seeds or progeny recorded and are ignored (they are not counted as failures)." if $k->{no_result};
    push @warnings, "$k->{other_ploidy} cross(es) between ploidy levels say nothing about S alleles or fertility and are not used for them." if $k->{other_ploidy};
    push @warnings, "$k->{other_ebn} cross(es) between parents of different EBN are not used for S alleles or fertility." if $k->{other_ebn};

    my (@samples, $proto);
    if (($p->{protocol_id} // '') =~ /^\d+$/) {
        ($proto) = grep { $_->{protocol_id} == $p->{protocol_id} } @{ $poly->protocols() };
        return $stop->('Genotyping protocol not found.') if !$proto;
        my $geno = $poly->genotyped_accessions($p->{protocol_id}, [ map { $_->{stock_id} } @fit ]);
        @samples = map { { stock_id => $_->{stock_id}, name => $_->{name}, role => 'parent' } } grep { $geno->{ $_->{stock_id} } } @fit;
        $facts{samples} = scalar(@fit);
        $facts{genotyped} = scalar(@samples);
        my @un = grep { !$geno->{ $_->{stock_id} } } @fit;
        $facts{n_unmatched} = scalar(@un);
        $facts{unmatched} = [ map { $_->{name} } @un[0 .. ($#un < 49 ? $#un : 49)] ];
        $facts{$_} = $proto->{$_} for qw(n_markers reference_genome species);
        $facts{protocol} = $proto->{name};
        if (@samples < 2) {
            push @errors, 'Fewer than 2 candidate parents have genotypes in this protocol: choose another one, or none to use the crossing records only.';
        } else {
            my $gt = $poly->sample_ploidy($p->{protocol_id}, 200)->{gt} || {};
            $facts{alleles_per_call} = $gt;
            push @errors, "The calls of this protocol have " . join(' or ', sort keys %$gt) . " alleles, not $ploidy: choose a protocol with ${ploidy}x dosage calls, or none." if %$gt && !$gt->{$ploidy};
            push @warnings, scalar(@un) . ' candidate(s) have no genotypes: their crosses are ranked without marker information.' if @un;
        }
    } else {
        push @warnings, 'No genotyping protocol: the crosses are ordered by the crossing records only.';
    }
    return { ok => @errors ? 0 : 1, errors => \@errors, warnings => \@warnings, facts => \%facts, samples => \@samples, plan => $plan, records => $records,
             source => $source, options => { min_flowers => $min, germination => $germ, n_progeny => $n } };
}

# induction of dihaploids: 4x clones (list) as females, 2x haploid
# inducers as males, the induction crosses already made and the 4x genotypes
sub _check_dihaploid {
    my ($c, $p) = @_;
    my $schema = _schema($c);
    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my $cp = CXGN::Polyploid::CrossPlan->new({ schema => $schema });
    my $dh = CXGN::Polyploid::Dihaploid->new({ schema => $schema });
    my $o = $p->{dihaploid} || {};
    my (@warnings, %facts);
    my $stop = sub { return { ok => 0, errors => [@_], warnings => [], facts => {} } };

    return $stop->('Choose the list of 4x clones.') if ($o->{list_id} // '') !~ /^\d+$/;
    my ($acc, $source, $err) = _accessions_of($c, $schema, $o->{list_id}, undef, \@warnings);
    return $stop->($err) if $err;
    my $level = $poly->ploidy_of([ map { $_->[0] } @$acc ]);
    my @clones = map { { stock_id => $_->[0] + 0, name => $_->[1] } } sort { $a->[1] cmp $b->[1] } grep { ($level->{ $_->[0] } || 4) == 4 } @$acc;
    push @warnings, (@$acc - @clones) . ' accession(s) are not 4x and are left out.' if @clones < @$acc;
    my $unknown = grep { !$level->{ $_->{stock_id} } } @clones;
    push @warnings, "$unknown clone(s) have no ploidy recorded and are taken as 4x." if $unknown;
    return $stop->('No 4x clone among these accessions.') if !@clones;
    return $stop->(scalar(@clones) . ' clones: choose 60 or fewer.') if @clones > 60;

    my (@ind, %seen, @errors);
    foreach my $name (grep { $_ ne '' } map { s/^\s+|\s+$//gr } split /[\n,;]+/, ($o->{inducers} // '')) {
        my $i = $poly->accession_by_name($name);
        if (!$i) { push @errors, "Inducer: no accession named '$name' in the database."; next; }
        push @ind, $i if !$seen{ $i->{stock_id} }++;
    }
    if (!@ind && !@errors) {
        my $known = $dh->known_inducers();
        push @errors, 'Give the haploid inducer(s).' . (@$known ? ' Found in this database: ' . join(', ', @$known) . '.' : ' None of the common Phureja inducers (IVP101, IVP35, IVP48, PL-4) was found in this database: add yours as an accession.');
    }
    push @errors, map { "Inducer $_->{name} is recorded as $_->{ploidy}x: haploid inducers of potato are 2x." } grep { $_->{ploidy} && $_->{ploidy} != 2 } @ind;
    my $k = int(_num($o->{n_parents}, 5));
    my $usable = _num($o->{usable}, 1);
    my $rate = _num($o->{per_100}, 0) / 100;
    push @errors, 'Dihaploids wanted as parents: 1 to 200.' if $k < 1 || $k > 200;
    push @errors, 'Share of the dihaploids good enough as parents: more than 0 and up to 100%.' if $usable <= 0 || $usable > 1;
    return { ok => 0, errors => \@errors, warnings => \@warnings, facts => {} } if @errors;

    # induction crosses already made: the rate of the clone, or of all clones
    my @ids = map { $_->{stock_id} } @clones;
    my $records = $dh->induction_records(\@ids, [ map { $_->{stock_id} } @ind ]);
    my (%by, %pair);
    foreach my $r (@$records) {
        push @{ $by{ $r->{female_id} } }, $r;
        push @{ $pair{"$r->{female}\t$r->{male}"} }, $r;
    }
    my $all = CXGN::Polyploid::Dihaploid::summarise($records);
    push @warnings, "$all->{unscreened} induction cross(es) have seed but progeny without a recorded ploidy: they are not used for the rate. Record ploidy_level of the progeny." if $all->{unscreened};
    foreach my $x (@clones) {
        my $own = CXGN::Polyploid::Dihaploid::summarise($by{ $x->{stock_id} } || []);
        ($x->{rate}, $x->{rate_source}) = $own->{per_flower} ? ($own->{per_flower}, 'this clone') : $all->{per_flower} ? ($all->{per_flower}, 'all clones') : $rate > 0 ? ($rate, 'your estimate') : (undef, undef);
    }
    push @warnings, 'No induction cross with flowers and screened progeny is recorded, and no estimate was given: the flowers to pollinate cannot be computed.' if !$clones[0]->{rate};

    # S alleles: what the dihaploids will carry, and whether the style accepts the inducer
    my $info = $cp->crossability([ @ids, map { $_->{stock_id} } @ind ]);
    my (@types, @pollen);
    foreach my $x (@clones) {
        my $s = CXGN::Polyploid::CrossPlan::s_alleles($info->{ $x->{stock_id} }->{s_genotype}, 4) or next;
        push @types, { clone => $x->{name}, alleles => join('', @$s), types => CXGN::Polyploid::Dihaploid::s_types($s), same => CXGN::Polyploid::Dihaploid::same_type_chance($s) };
        foreach my $i (@ind) {
            my $m = CXGN::Polyploid::CrossPlan::s_alleles($info->{ $i->{stock_id} }->{s_genotype}, 2) or next;
            my $ok = CXGN::Polyploid::CrossPlan::pollen_accepted($s, $m);
            push @pollen, { clone => $x->{name}, inducer => $i->{name}, accepted => $ok };
            push @warnings, "$x->{name} x $i->{name}: every pollen grain of the inducer carries an S allele of the clone. The cross can fail, unless the inducer is self-compatible: use another inducer." if !$ok;
        }
    }
    # EBN: does the seed of the induction cross develop?
    my @ebn;
    foreach my $x (@clones) {
        foreach my $i (@ind) {
            my ($f, $m) = map { $info->{ $_->{stock_id} }->{ebn} } ($x, $i);
            my ($s, $why) = CXGN::Polyploid::Dihaploid::induction_ebn($f, $m);
            push @ebn, { clone => $x->{name}, inducer => $i->{name}, clone_ebn => $f, inducer_ebn => $m, status => $s, reason => $why };
            push @warnings, "$x->{name} x $i->{name}: $why" if $s eq 'fails' || $s eq 'hybrids';
        }
    }
    my $no_ebn = grep { $_->{status} eq 'unknown' } @ebn;
    push @warnings, "$no_ebn clone x inducer pair(s) have no EBN: record endosperm_balance_number, their EBN is not checked." if $no_ebn;
    $facts{clones} = scalar(@clones);
    $facts{inducers} = scalar(@ind);
    $facts{induction_crosses} = $all->{crosses};
    $facts{dihaploids} = $all->{dihaploids};

    my @samples;
    if (($p->{protocol_id} // '') =~ /^\d+$/) {
        my ($proto) = grep { $_->{protocol_id} == $p->{protocol_id} } @{ $poly->protocols() };
        return $stop->('Genotyping protocol not found.') if !$proto;
        my $geno = $poly->genotyped_accessions($p->{protocol_id}, \@ids);
        @samples = map { { %$_{qw(stock_id name)}, role => 'clone' } } grep { $geno->{ $_->{stock_id} } } @clones;
        return $stop->('None of the clones has genotypes in this protocol: choose another one, or none.') if !@samples;
        my $gt = $poly->sample_ploidy($p->{protocol_id}, 200)->{gt} || {};
        return $stop->('The calls of this protocol have ' . join(' or ', sort keys %$gt) . ' alleles, not 4: choose a protocol with tetraploid dosage calls, or none.') if %$gt && !$gt->{4};
        push @warnings, (@clones - @samples) . ' clone(s) have no genotypes in this protocol.' if @samples < @clones;
        @facts{qw(samples genotyped protocol n_markers reference_genome species)} = (scalar(@clones), scalar(@samples), @$proto{qw(name n_markers reference_genome species)});
    } elsif (($o->{targets} // '') =~ /\S/) {
        push @warnings, 'Target markers need a genotyping protocol: they are not used.';
    }
    return { ok => 1, errors => [], warnings => \@warnings, facts => \%facts, samples => \@samples, records => $records, source => $source,
             options => { n_parents => $k, usable => $usable, per_100 => 100 * $rate, inducers => [ map { $_->{name} } @ind ] },
             plan => { clones => \@clones, inducers => [ map { { stock_id => $_->{stock_id}, name => $_->{name}, ebn => $info->{ $_->{stock_id} }->{ebn}, s_genotype => $info->{ $_->{stock_id} }->{s_genotype} } } @ind ],
                       s_types => \@types, pollen => \@pollen, ebn => \@ebn,
                       records => [ map { my ($f, $m) = split /\t/; { clone => $f, inducer => $m, %{ CXGN::Polyploid::Dihaploid::summarise($pair{$_}) } } } sort keys %pair ] } };
}

# select dihaploids: 2x progeny of 4x clones, their 2x genotypes, and those of
# the inducers (same protocol) and of the 4x clones (4x protocol) to find
# inducer DNA. The tests are made by R/polyploid/dihaploid_select.R
sub _check_dhselect {
    my ($c, $p) = @_;
    my $schema = _schema($c);
    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my $o = $p->{dhselect} || {};
    my (@errors, @warnings, %facts);
    my $stop = sub { return { ok => 0, errors => [@_], warnings => \@warnings, facts => {} } };

    my ($acc, $source, $err) = _accessions_of($c, $schema, $o->{list_id}, $p->{dataset_id}, \@warnings);
    return $stop->($err) if $err;
    my $limit = _num($o->{max_inducer}, 0.05);
    return $stop->('Inducer DNA tolerated: more than 0 and less than 50%.') if $limit <= 0 || $limit >= 0.5;

    my (@given, %seen);
    foreach my $name (grep { $_ ne '' } map { s/^\s+|\s+$//gr } split /[\n,;]+/, ($o->{inducers} // '')) {
        my $i = $poly->accession_by_name($name);
        if (!$i) { push @errors, "Inducer: no accession named '$name' in the database."; next; }
        push @given, { %$i{qw(stock_id name)} } if !$seen{ $i->{stock_id} }++;
    }
    return $stop->(@errors) if @errors;

    my @ids = map { $_->[0] } @$acc;
    my $ped = $poly->pedigree_of(\@ids);
    my $level = $poly->ploidy_of([ @ids, map { $_->{female} ? $_->{female}->{stock_id} : () } values %$ped ]);
    my ($cand, $left) = CXGN::Polyploid::Dihaploid::candidates($acc, $ped, $level, \@given);
    push @warnings, scalar(@{ $left->{ploidy} }) . ' accession(s) are not 2x and are left out.' if $left->{ploidy};
    push @warnings, scalar(@{ $left->{female} }) . ' accession(s) have a female parent that is not 4x: they are not dihaploids and are left out.' if $left->{female};
    return $stop->('No putative dihaploid among these accessions: they must be 2x (or have no ploidy recorded), from a 4x female.') if !@$cand;
    return $stop->(scalar(@$cand) . ' dihaploids: choose 1000 or fewer.') if @$cand > 1000;
    my $n = grep { !$_->{ploidy} } @$cand;
    push @warnings, "$n accession(s) have no ploidy recorded: confirm that they are 2x and record ploidy_level." if $n;
    $n = grep { !$_->{clone_id} } @$cand;
    push @warnings, "$n accession(s) have no female parent recorded: they cannot be tested against their 4x clone." if $n;

    my $info = CXGN::Polyploid::CrossPlan->new({ schema => $schema })->crossability([ map { ($_->{stock_id}, $_->{clone_id} // ()) } @$cand ]);
    foreach my $x (@$cand) {
        my $i = $info->{ $x->{stock_id} } || {};
        $x->{ebn} = CXGN::Polyploid::Dihaploid::dihaploid_ebn($i->{ebn}, $x->{clone_id} ? ($info->{ $x->{clone_id} } || {})->{ebn} : undef);
        $x->{s_genotype} = $i->{s_genotype};
    }

    # genotypes: a protocol with calls of this ploidy, and the accessions in it
    my %protocols = map { $_->{protocol_id} => $_ } @{ $poly->protocols() };
    my $read = sub {
        my ($id, $ploidy, $stocks) = @_;
        my $proto = $protocols{$id} or return (undef, undef, "Genotyping protocol (${ploidy}x) not found.");
        my $gt = $poly->sample_ploidy($id, 200)->{gt} || {};
        return (undef, undef, "The calls of $proto->{name} have " . join(' or ', sort keys %$gt) . " alleles, not $ploidy: choose a protocol with ${ploidy}x dosage calls.") if %$gt && !$gt->{$ploidy};
        return ($proto, $poly->genotyped_accessions($id, $stocks));
    };
    return $stop->('Choose the genotyping protocol with the 2x calls of the dihaploids.') if ($p->{protocol_id} // '') !~ /^\d+$/;
    my %inducer = map { my $x = $_; map { $x->{inducer_ids}->[$_] => $x->{inducers}->[$_] } 0 .. $#{ $x->{inducers} } } @$cand;
    my ($proto, $geno, $e) = $read->($p->{protocol_id}, 2, [ keys %inducer, map { $_->{stock_id} } @$cand ]);
    return $stop->($e) if $e;
    my @typed = grep { $geno->{ $_->{stock_id} } } @$cand;
    return $stop->('None of these accessions has genotypes in this protocol.') if !@typed;
    my %is_cand = map { $_->{stock_id} => 1 } @typed;
    my @ind = grep { $geno->{$_} && !$is_cand{$_} } keys %inducer;
    my @samples = ((map { { %$_{qw(stock_id name)}, role => 'dihaploid' } } @typed), map { { stock_id => $_, name => $inducer{$_}, role => 'inducer' } } sort @ind);
    my @un = grep { !$geno->{ $_->{stock_id} } } @$cand;
    push @warnings, scalar(@un) . ' accession(s) have no genotypes in this protocol: they are listed without a result.' if @un;

    my (@clones, $proto4);
    my %clone = map { $_->{clone_id} => $_->{clone} } grep { $_->{clone_id} } @$cand;
    if (($o->{protocol4_id} // '') =~ /^\d+$/ && %clone) {
        my $g4;
        ($proto4, $g4, $e) = $read->($o->{protocol4_id}, 4, [ keys %clone ]);
        return $stop->($e) if $e;
        @clones = map { { stock_id => $_, name => $clone{$_}, role => 'clone' } } grep { $g4->{$_} } sort keys %clone;
        my @no = grep { !$g4->{$_} } sort keys %clone;
        push @warnings, 'No 4x genotypes for: ' . join(', ', map { $clone{$_} } @no) . '. Their dihaploids cannot be tested for inducer DNA.' if @no;
    }
    push @warnings, 'Inducer DNA is not tested: it needs the 4x genotypes of the clones.' if !@clones;
    push @warnings, 'No inducer has genotypes in the 2x protocol: alleles that the clone does not have are found, but not whether they come from the inducer.' if @clones && !@ind;

    $facts{putative_dihaploids} = scalar(@$cand);
    $facts{source_clones} = scalar(keys %clone);
    $facts{clones_genotyped} = scalar(@clones);
    $facts{inducers_genotyped} = scalar(@ind);
    $facts{samples} = scalar(@$cand);
    $facts{genotyped} = scalar(@typed);
    $facts{n_unmatched} = scalar(@un);
    $facts{unmatched} = [ map { $_->{name} } @un[0 .. ($#un < 49 ? $#un : 49)] ];
    $facts{protocol} = $proto->{name};
    $facts{$_} = $proto->{$_} for qw(n_markers reference_genome species);
    return { ok => 1, errors => [], warnings => \@warnings, facts => \%facts, samples => \@samples, clone_samples => \@clones, source => $source,
             plan => { candidates => $cand }, options => { max_inducer => $limit, protocol4_id => $proto4 ? $proto4->{protocol_id} + 0 : undef, protocol4_name => $proto4 ? $proto4->{name} : undef } };
}

# starts the selection of dihaploids from its checks
sub _run_dhselect {
    my ($c, $p, $chk) = @_;
    my $run_id = _new_run_id();
    my $base = _work_dir($c) . "/$run_id";
    my $basepath = $c->config->{basepath};
    my %markers;
    foreach my $k (qw(sli targets)) {
        my @m = grep { $_ ne '' } split /[\s,;]+/, ($p->{dhselect}->{$k} // '');
        $markers{$k} = [ @m > 50 ? @m[0 .. 49] : @m ];
    }
    my $f = $chk->{facts};
    my %params = (
        workflow => 'dhselect', ploidy => 2, traits => [], dhselect => { %{ $chk->{options} }, %markers },
        inputs => { source_name => $chk->{source}, dataset_id => $p->{dataset_id}, list_id => $p->{dhselect}->{list_id}, protocol_id => $p->{protocol_id} + 0,
                    protocol_name => $f->{protocol}, reference_genome => $f->{reference_genome}, species => $f->{species}, n_samples => $f->{samples} },
    );
    write_file("$base.params.json", { binmode => ':raw' }, _json()->encode(\%params));
    write_file("$base.plan.json", { binmode => ':raw' }, _json()->encode($chk->{plan}));
    my @dbconf;
    my $read = sub {    # genotypes of these samples; the step deletes its connection file
        my ($b, $protocol, $ploidy, $samples) = @_;
        write_file("$b.samples.txt", { binmode => ':encoding(UTF-8)' }, join('', map { "$_->{stock_id}\t$_->{name}\n" } @$samples));
        push @dbconf, _write_dbconf($c, $b);
        return 'perl -I' . _shell_quote("$basepath/lib") . ' ' . _shell_quote("$basepath/bin/polyploid_genotypes.pl") . ' --conf=' . _shell_quote($dbconf[-1])
            . " --protocol=$protocol --samples=" . _shell_quote("$b.samples.txt") . " --ploidy=$ploidy --out=" . _shell_quote("$b.geno.txt") . ' --report=' . _shell_quote("$b.report.json") . ' && ';
    };
    my @clones = @{ $chk->{clone_samples} };
    my $cmd = '( ' . $read->($base, $params{inputs}->{protocol_id}, 2, $chk->{samples}) . (@clones ? $read->("$base.clones", $chk->{options}->{protocol4_id}, 4, \@clones) : '')
        . 'Rscript ' . _shell_quote("$basepath/R/polyploid/dihaploid_select.R") . ' --params=' . _shell_quote("$base.params.json") . ' --plan=' . _shell_quote("$base.plan.json")
        . ' --geno=' . _shell_quote("$base.geno.txt") . (@clones ? ' --clones=' . _shell_quote("$base.clones.geno.txt") : '')
        . ' --out=' . _shell_quote($base) . ' ) > ' . _shell_quote("$base.log") . ' 2>&1; E=$?; rm -f ' . join(' ', map { _shell_quote($_) } @dbconf) . '; echo $E > ' . _shell_quote("$base.exit");
    my $name = "Selection of dihaploids: $chk->{source}";
    my $meta = { run_id => $run_id, workflow => 'dhselect', name => $name, sp_person_id => _person_id($c),
                 created => strftime('%Y-%m-%d %H:%M:%S', localtime), params => \%params };
    my $err = _submit($c, $run_id, $cmd, $name, $meta);
    if ($err) {
        unlink(@dbconf);
        $c->stash->{rest} = { error => $err };
        return;
    }
    $c->stash->{rest} = { run_id => $run_id, job_id => $meta->{job_id}, warnings => $chk->{warnings} };
    return;
}

# marker-assisted selection: copies of the wanted alleles in the accessions of
# a list or dataset and, with traits, a test of each marker in the dataset
sub _check_mas {
    my ($c, $p) = @_;
    my $schema = _schema($c);
    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my $o = $p->{mas} || {};
    my (@warnings, %facts);
    my $stop = sub { return { ok => 0, errors => [@_], warnings => \@warnings, facts => {} } };

    my $ploidy = $p->{ploidy} // '';
    return $stop->('Set the ploidy: 2, 4, 6 or 8.') if $ploidy !~ /^[2468]$/;
    return $stop->('Choose the genotyping protocol.') if ($p->{protocol_id} // '') !~ /^\d+$/;
    my ($proto) = grep { $_->{protocol_id} == $p->{protocol_id} } @{ $poly->protocols() };
    return $stop->('Genotyping protocol not found.') if !$proto;
    # markers: [{marker, wanted => REF or ALT, copies => at least, rule => required or preferred}]
    my @markers = ref($o->{markers}) eq 'ARRAY' ? grep { ref($_) eq 'HASH' && ($_->{marker} // '') =~ /\S/ } @{ $o->{markers} } : ();
    return $stop->('Choose the markers: from the catalogue, or type their names.') if !@markers;
    return $stop->(scalar(@markers) . ' markers: choose 50 or fewer.') if @markers > 50;
    my %name;
    foreach my $m (@markers) {
        $m = { marker => $m->{marker}, wanted => uc($m->{wanted} // 'ALT'), copies => $m->{copies} // 1, rule => $m->{rule} // 'required' };
        return $stop->("$m->{marker} is there twice.") if $name{ $m->{marker} };
        return $stop->("$m->{marker}: the wanted allele is REF or ALT.") if $m->{wanted} !~ /^(?:REF|ALT)$/;
        return $stop->("$m->{marker}: the rule is required or preferred.") if $m->{rule} !~ /^(?:required|preferred)$/;
        return $stop->("$m->{marker}: copies of the wanted allele, 1 to $ploidy.") if $m->{copies} !~ /^\d+$/ || $m->{copies} < 1 || $m->{copies} > $ploidy;
        $m->{copies} += 0;
        $name{ $m->{marker} } = $m;
    }
    return $stop->('Make at least one marker required: the required markers decide which accessions are selected.') if !grep { $_->{rule} eq 'required' } @markers;
    my $tm = CXGN::Polyploid::TraitMarkers->new({ schema => $schema });
    my $in = $tm->protocol_markers($p->{protocol_id}, [ keys %name ]);
    my @gone = grep { !$in->{$_} } sort keys %name;
    my @need = grep { $name{$_}->{rule} eq 'required' } @gone;
    return $stop->('Required, but not in the protocol: ' . join(', ', @need) . '. Remove them, or choose another protocol.') if @need;
    push @warnings, 'Not in the protocol, not used: ' . join(', ', @gone) . '.' if @gone;
    @markers = grep { $in->{ $_->{marker} } } @markers;
    # a band is there or not: it does not count copies
    my $labels = $tm->labels($p->{protocol_id});
    my @band = map { $_->{marker} } grep { my $a = ($labels->{ $_->{marker} } || {})->{favorable_allele}; $_->{copies} > 1 && defined $a && $a !~ /^[ACGT]$/ } @markers;
    push @warnings, 'More than 1 copy asked of a marker that only shows a band (present or absent): ' . join(', ', @band) . '. Use 1.' if @band;
    my $gt = $poly->sample_ploidy($p->{protocol_id}, 200)->{gt} || {};
    return $stop->("The calls of $proto->{name} have " . join(' or ', sort keys %$gt) . " alleles, not $ploidy: change the ploidy or the protocol.") if %$gt && !$gt->{$ploidy};

    my ($acc, $source, $err) = _accessions_of($c, $schema, $o->{list_id}, $p->{dataset_id}, \@warnings);
    return $stop->($err) if $err;
    return $stop->('No accession to select from.') if !@$acc;
    return $stop->(scalar(@$acc) . ' accessions: choose 5000 or fewer.') if @$acc > 5000;
    my @traits = @{ $p->{traits} || [] };
    return $stop->('Choose the dataset with the phenotypes, or no trait.') if @traits && ($p->{dataset_id} // '') !~ /^\d+$/;
    my %all = map { $_->[0] => $_->[1] } @$acc;
    if (@traits) {    # the test uses the whole dataset
        my $ds = CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $p->{dataset_id} });
        $all{ $_->[0] } //= $_->[1] for @{ $ds->retrieve_accessions() || [] };
    }
    my $geno = $poly->genotyped_accessions($p->{protocol_id}, [ keys %all ]);
    my @un = grep { !$geno->{ $_->[0] } } @$acc;
    return $stop->('None of these accessions has genotypes in this protocol.') if @un == @$acc;
    push @warnings, scalar(@un) . ' accession(s) have no genotypes in this protocol.' if @un;
    my $level = $poly->ploidy_of([ map { $_->[0] } @$acc ]);
    my $other = grep { $_ != $ploidy } values %$level;
    push @warnings, "$other accession(s) are recorded with another ploidy: their calls are not used." if $other;
    push @warnings, 'No trait chosen: the markers are applied, not tested.' if !@traits;
    %facts = (samples => scalar(@$acc), genotyped => @$acc - @un, n_unmatched => scalar(@un), unmatched => [ map { $_->[1] } @un[0 .. ($#un < 49 ? $#un : 49)] ],
              n_mas_markers => keys(%name) - @gone, protocol => $proto->{name}, map { $_ => $proto->{$_} } qw(n_markers reference_genome species));
    return { ok => 1, errors => [], warnings => \@warnings, facts => \%facts, source => $source, options => { markers => \@markers },
             samples => [ map { { stock_id => $_, name => $all{$_} } } sort { $a <=> $b } grep { $geno->{$_} } keys %all ],
             plan => { candidates => [ map { { stock_id => $_->[0] + 0, name => $_->[1] } } sort { $a->[1] cmp $b->[1] } @$acc ] } };
}

sub _run_mas {
    my ($c, $p, $chk) = @_;
    my $schema = _schema($c);
    my $run_id = _new_run_id();
    my $base = _work_dir($c) . "/$run_id";
    my $basepath = $c->config->{basepath};
    my @traits = @{ $p->{traits} || [] };
    if (@traits) {
        my $err;
        try { _write_phenotypes($c, $schema, $p->{dataset_id}, \@traits, "$base.pheno.txt", $p->{validated}) } catch { $err = $_; };
        if ($err) { $c->stash->{rest} = { error => "The phenotypes could not be read: $err" }; return; }
    }
    my $f = $chk->{facts};
    my $labels = CXGN::Polyploid::TraitMarkers->new({ schema => $schema })->labels($p->{protocol_id});
    # the catalogue entry only when the same allele is wanted: a test of the other allele is not its test
    my %used = map { $_->{marker} => $_->{wanted} } @{ $chk->{options}->{markers} };
    delete $labels->{$_} for grep { $labels->{$_} && $labels->{$_}->{wanted} ne $used{$_} } keys %used;
    my %params = (
        workflow => 'mas', ploidy => $p->{ploidy} + 0, traits => \@traits, mas => $chk->{options}, catalogue => { map { $_ => $labels->{$_} } grep { $labels->{$_} } keys %used },
        inputs => { source_name => $chk->{source}, dataset_id => $p->{dataset_id}, list_id => $p->{mas}->{list_id}, validated_trials => $p->{validated} ? JSON::true : JSON::false,
                    protocol_id => $p->{protocol_id} + 0, protocol_name => $f->{protocol}, reference_genome => $f->{reference_genome}, species => $f->{species}, n_samples => $f->{samples} },
    );
    write_file("$base.params.json", { binmode => ':raw' }, _json()->encode(\%params));
    write_file("$base.plan.json", { binmode => ':raw' }, _json()->encode($chk->{plan}));
    write_file("$base.samples.txt", { binmode => ':encoding(UTF-8)' }, join('', map { "$_->{stock_id}\t$_->{name}\n" } @{ $chk->{samples} }));
    my $dbconf = _write_dbconf($c, $base);
    my $cmd = '( perl -I' . _shell_quote("$basepath/lib") . ' ' . _shell_quote("$basepath/bin/polyploid_genotypes.pl") . ' --conf=' . _shell_quote($dbconf)
        . " --protocol=$params{inputs}->{protocol_id} --samples=" . _shell_quote("$base.samples.txt") . " --ploidy=$params{ploidy} --out=" . _shell_quote("$base.geno.txt") . ' --report=' . _shell_quote("$base.report.json")
        . ' && Rscript ' . _shell_quote("$basepath/R/polyploid/mas.R") . ' --params=' . _shell_quote("$base.params.json") . ' --plan=' . _shell_quote("$base.plan.json") . ' --geno=' . _shell_quote("$base.geno.txt")
        . (@traits ? ' --pheno=' . _shell_quote("$base.pheno.txt") : '') . ' --out=' . _shell_quote($base) . ' ) > ' . _shell_quote("$base.log") . ' 2>&1; echo $? > ' . _shell_quote("$base.exit");
    my $name = "Marker-assisted selection: $chk->{source}";
    my $meta = { run_id => $run_id, workflow => 'mas', name => $name, sp_person_id => _person_id($c), created => strftime('%Y-%m-%d %H:%M:%S', localtime), params => \%params };
    my $err = _submit($c, $run_id, $cmd, $name, $meta);
    if ($err) {
        unlink($dbconf);
        $c->stash->{rest} = { error => $err };
        return;
    }
    $c->stash->{rest} = { run_id => $run_id, job_id => $meta->{job_id}, warnings => $chk->{warnings} };
    return;
}

# ---------------------------------------------------------------------------
# catalogue of trait markers
# ---------------------------------------------------------------------------

# who can add or change trait markers: the roles breeder (patch 00187) and
# curator. A submitter without the role breeder cannot
sub _can_edit_catalogue {
    my $c = shift;
    return scalar grep { /^(?:curator|breeder)$/ } $c->user->roles;
}

# the catalogue, or undef with the error in the response; $write: breeders and curators
sub _catalogue {
    my ($c, $write) = @_;
    return undef if !_require_login($c);
    my $tm = CXGN::Polyploid::TraitMarkers->new({ schema => _schema($c) });
    my $e = !$tm->available() ? 'The trait marker catalogue is not installed: run the database patch 00216.'
          : $write && !_can_edit_catalogue($c) ? 'Only users with the role breeder or curator can add or change trait markers.' : undef;
    if ($e) { $c->stash->{rest} = { error => $e }; return undef; }
    return $tm;
}

sub _may_edit { my ($c, $m) = @_; return _is_curator($c) || (_can_edit_catalogue($c) && ($m->{sp_person_id} // -1) == _person_id($c)); }

# this request must be a POST: it changes the database
sub _is_post {
    my $c = shift;
    return 1 if $c->req->method eq 'POST';
    $c->stash->{rest} = { error => 'Use POST.' };
    return 0;
}

sub trait_markers : Path('/ajax/polyploid/trait_markers') Args(0) {
    my ($self, $c) = @_;
    my $tm = _catalogue($c) or return;
    my $pr = $c->req->param('protocol_id') // '';
    my $list = $tm->list($pr =~ /^\d+$/ ? $pr : undef);
    $_->{can_edit} = _may_edit($c, $_) ? JSON::true : JSON::false for @$list;
    $c->stash->{rest} = { markers => $list, can_add => _can_edit_catalogue($c) ? JSON::true : JSON::false };
}

sub save_trait_marker : Path('/ajax/polyploid/save_trait_marker') Args(0) {
    my ($self, $c) = @_;
    return if !_is_post($c);
    my $tm = _catalogue($c, 1) or return;
    my $id = $c->req->param('trait_marker_id') || undef;
    if ($id) {
        my $m = $tm->get($id);
        if (!$m || !_may_edit($c, $m)) { $c->stash->{rest} = { error => $m ? 'Only who added the marker or a curator can change it.' : 'Marker not found.' }; return; }
    }
    my %v = map { $_ => scalar($c->req->param($_)) } @CXGN::Polyploid::TraitMarkers::FIELDS;
    $c->stash->{rest} = try { { trait_marker_id => $tm->save(\%v, _person_id($c), $id) + 0 } } catch { { error => s/\n\z//r } };
}

sub trait_marker_template : Path('/ajax/polyploid/trait_marker_template') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $file = File::Temp->new(SUFFIX => '.xlsx');
    CXGN::Polyploid::TraitMarkers->write_template($file->filename);
    $c->res->content_type('application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    $c->res->header('Content-Disposition', 'attachment; filename="trait_marker_template.xlsx"');
    $c->res->body(scalar read_file($file->filename, binmode => ':raw'));
}

# a filled in template: checked, and stored only with confirm=1 and no error
sub upload_trait_markers : Path('/ajax/polyploid/upload_trait_markers') Args(0) {
    my ($self, $c) = @_;
    return if !_is_post($c);
    my $tm = _catalogue($c, 1) or return;
    my $upload = $c->req->upload('file');
    if (!$upload) { $c->stash->{rest} = { error => 'Choose the file.' }; return; }
    my ($type) = lc($upload->filename) =~ /\.(xlsx|xls|csv|txt|tsv)$/;
    if (!$type) { $c->stash->{rest} = { error => 'The file must be xlsx, xls, csv or tab separated txt.' }; return; }
    if ($upload->size > 5_000_000) { $c->stash->{rest} = { error => 'The file is larger than 5 MB.' }; return; }
    $c->stash->{rest} = try {
        my ($rows, $errors) = $tm->read_file($upload->tempname, $type);
        my $r = @$errors ? { new => [], existing => [], errors => $errors } : $tm->check_rows($rows);
        $r->{saved} = $tm->save_all($r->{new}, _person_id($c)) if $c->req->param('confirm') && !@{ $r->{errors} } && @{ $r->{new} };
        $r;
    } catch { { error => 'The file could not be loaded: ' . s/\n\z//r } };
}

sub delete_trait_marker : Path('/ajax/polyploid/delete_trait_marker') Args(0) {
    my ($self, $c) = @_;
    return if !_is_post($c);
    my $tm = _catalogue($c, 1) or return;
    my $m = $tm->get($c->req->param('trait_marker_id'));
    if (!$m || !_may_edit($c, $m)) { $c->stash->{rest} = { error => $m ? 'Only who added the marker or a curator can delete it.' : 'Marker not found.' }; return; }
    $tm->delete($m->{trait_marker_id});
    $c->stash->{rest} = { deleted => $m->{trait_marker_id} + 0 };
}

sub link_trait_marker : Path('/ajax/polyploid/link_trait_marker') Args(0) {
    my ($self, $c) = @_;
    return if !_is_post($c);
    my $tm = _catalogue($c, 1) or return;
    my $m = $tm->get($c->req->param('trait_marker_id'));
    my $pr = $c->req->param('protocol_id') // '';
    if (!$m || $pr !~ /^\d+$/) { $c->stash->{rest} = { error => 'Choose a marker and a protocol.' }; return; }
    $c->stash->{rest} = try { $tm->link($m->{trait_marker_id}, $pr, scalar($c->req->param('marker_name')), scalar($c->req->param('wanted'))); { linked => 1 } } catch { { error => s/\n\z//r } };
}

# marker sets to select with: every user keeps their own, and may share them
sub marker_sets : Path('/ajax/polyploid/marker_sets') Args(0) {
    my ($self, $c) = @_;
    my $tm = _catalogue($c) or return;
    my $pr = $c->req->param('protocol_id') // '';
    $c->stash->{rest} = { sets => $tm->sets(_person_id($c), $pr =~ /^\d+$/ ? $pr : undef) };
}

sub save_marker_set : Path('/ajax/polyploid/save_marker_set') Args(0) {
    my ($self, $c) = @_;
    return if !_is_post($c);
    my $tm = _catalogue($c) or return;
    my $pr = $c->req->param('protocol_id') // '';
    $c->stash->{rest} = try {
        my $rules = try { JSON->new->decode($c->req->param('rules') // '') } catch { undef };
        { trait_marker_set_id => $tm->save_set({ name => scalar($c->req->param('name')), rules => $rules, map { $_ => scalar($c->req->param($_)) } qw(is_public is_default) }, _person_id($c), $pr =~ /^\d+$/ ? $pr : undef) + 0 };
    } catch { { error => s/\n\z//r } };
}

sub delete_marker_set : Path('/ajax/polyploid/delete_marker_set') Args(0) {
    my ($self, $c) = @_;
    return if !_is_post($c);
    my $tm = _catalogue($c) or return;
    $c->stash->{rest} = $tm->delete_set(scalar($c->req->param('trait_marker_set_id')), _person_id($c)) ? { deleted => 1 } : { error => 'Only who saved a set can delete it.' };
}

# the tests are read from the results of the run, not from the request
sub save_marker_tests : Path('/ajax/polyploid/save_marker_tests') Args(0) {
    my ($self, $c) = @_;
    return if !_is_post($c);
    my $tm = _catalogue($c, 1) or return;
    my $run_id = $c->req->param('run_id');
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta || $meta->{workflow} ne 'mas') { $c->stash->{rest} = { error => 'Run not found.' }; return; }
    my $res = try { decode_json(read_file("$dir/$run_id.results.json", binmode => ':raw')) } catch { {} };
    my $n = 0;
    foreach my $t (@{ $res->{tests} || [] }) {
        next if !$t->{trait_marker_id} || !defined $t->{p_value} || !$tm->get($t->{trait_marker_id});
        $n += $tm->add_test($t->{trait_marker_id}, { %$t, run_id => $run_id, source => $meta->{params}->{inputs}->{source_name}, ploidy => $meta->{params}->{ploidy} }, _person_id($c));
    }
    $c->stash->{rest} = { saved => $n };
}

# starts a crossplan or dihaploid run from its checks
sub _run_crossplan {
    my ($c, $p, $chk) = @_;
    my $wf = $p->{workflow};
    my $dh = $wf eq 'dihaploid';
    my $in = $p->{$wf} || {};
    my $schema = _schema($c);
    my $run_id = _new_run_id();
    my $base = _work_dir($c) . "/$run_id";
    my $basepath = $c->config->{basepath};
    my @traits = @{ $p->{traits} || [] };
    my $has_pheno = 0;
    if (!$dh && @traits && ($p->{dataset_id} // '') =~ /^\d+$/) {
        my $err;
        try { _write_phenotypes($c, $schema, $p->{dataset_id}, \@traits, "$base.pheno.txt", $p->{validated}); $has_pheno = 1; } catch { $err = $_; };
        if ($err) { $c->stash->{rest} = { error => "The phenotypes could not be read: $err" }; return; }
    }
    my %markers;
    foreach my $k (qw(targets s_markers)) {
        my @m = grep { $_ ne '' } split /[\s,;]+/, ($in->{$k} // '');
        $markers{$k} = [ @m > 50 ? @m[0 .. 49] : @m ];
    }
    my $geno = @{ $chk->{samples} } ? 1 : 0;
    my %params = (
        workflow => $wf, ploidy => $dh ? 4 : $p->{ploidy} + 0, traits => $has_pheno ? \@traits : [],
        $wf => { %{ $chk->{options} }, %markers },
        inputs => {
            source_name => $chk->{source}, dataset_id => $p->{dataset_id}, list_id => $in->{list_id},
            protocol_id => $geno ? $p->{protocol_id} + 0 : undef, protocol_name => $chk->{facts}->{protocol},
            reference_genome => $chk->{facts}->{reference_genome}, species => $chk->{facts}->{species}, n_samples => $chk->{facts}->{ $dh ? 'clones' : 'candidates' },
        },
    );
    write_file("$base.params.json", { binmode => ':raw' }, _json()->encode(\%params));
    write_file("$base.plan.json", { binmode => ':raw' }, _json()->encode($chk->{plan}));
    # the records behind the plan, so a breeder can check them
    my $csv = Text::CSV->new({ binary => 1, eol => "\n" });
    my @col = (qw(name type female male female_ploidy male_ploidy female_ebn male_ebn flowers fruits seeds progeny), $dh ? qw(dihaploids hybrids) : ());
    open(my $F, '>:encoding(UTF-8)', "$base.records.csv") or die "Cannot write the crossing records\n";
    $csv->print($F, [ 'cross', @col[1 .. $#col], 'outcome' ]);
    $csv->print($F, [ @$_{@col}, scalar(CXGN::Polyploid::CrossPlan::outcome($_)) // 'no result' ]) for @{ $chk->{records} };
    close($F);

    my $dbconf;
    my $cmd = '( ';
    if ($geno) {
        write_file("$base.samples.txt", { binmode => ':encoding(UTF-8)' }, join('', map { "$_->{stock_id}\t$_->{name}\n" } @{ $chk->{samples} }));
        $dbconf = _write_dbconf($c, $base);
        $cmd .= 'perl -I' . _shell_quote("$basepath/lib") . ' ' . _shell_quote("$basepath/bin/polyploid_genotypes.pl") . ' --conf=' . _shell_quote($dbconf)
            . " --protocol=$params{inputs}->{protocol_id} --samples=" . _shell_quote("$base.samples.txt") . " --ploidy=$params{ploidy} --out=" . _shell_quote("$base.geno.txt")
            . ' --report=' . _shell_quote("$base.report.json") . ' && ';
    }
    $cmd .= 'Rscript ' . _shell_quote("$basepath/R/polyploid/" . ($dh ? 'dihaploid_plan.R' : 'cross_plan.R')) . ' --params=' . _shell_quote("$base.params.json") . ' --plan=' . _shell_quote("$base.plan.json")
        . ($geno ? ' --geno=' . _shell_quote("$base.geno.txt") : '') . ($has_pheno ? ' --pheno=' . _shell_quote("$base.pheno.txt") : '')
        . ' --out=' . _shell_quote($base) . ' ) > ' . _shell_quote("$base.log") . ' 2>&1; echo $? > ' . _shell_quote("$base.exit");
    my $name = ($dh ? 'Dihaploid induction plan' : "Mapping cross plan ($params{ploidy}x)") . ": $chk->{source}";
    my $meta = { run_id => $run_id, workflow => $wf, name => $name, sp_person_id => _person_id($c),
                 created => strftime('%Y-%m-%d %H:%M:%S', localtime), params => \%params };
    my $err = _submit($c, $run_id, $cmd, $name, $meta);
    if ($err) {
        unlink($dbconf) if $dbconf;
        $c->stash->{rest} = { error => $err };
        return;
    }
    $c->stash->{rest} = { run_id => $run_id, job_id => $meta->{job_id}, warnings => $chk->{warnings} };
    return;
}

# trials validated in Quality Control for the selected traits
sub _validated_facts {
    my ($c, $schema, $poly, $p, $traits, $warnings, $facts) = @_;
    my @traits = @$traits;
    if ($p->{dataset_id} && @traits) {
        my $ds = CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $p->{dataset_id} });
        my $trials = $ds->retrieve_trials() || [];
        my $val = $poly->validated_traits([ map { $_->[0] } @$trials ]);
        my @not;
        foreach my $t (@traits) {
            my $short = $t =~ s/\|.*$//r;
            my @miss = map { $_->[1] } grep { my $tid = $_->[0]; !grep { $_ eq $short } @{ $val->{$tid} || [] } } @$trials;
            push @not, "$short (" . join(', ', @miss) . ')' if @miss;
        }
        $facts->{validated} = $p->{validated} ? 1 : 0;
        $facts->{trials_not_validated} = \@not;
        if ($p->{validated}) {
            push @$warnings, 'Not validated in Quality Control: ' . join('; ', @not) . '. Outliers marked there (if any) are still left out.' if @not;
        } elsif (grep { @$_ } values %$val) {
            push @$warnings, 'Some trials of the dataset were validated in Quality Control: tick "Use validated trials" to leave out the outliers marked there.';
        }
    }

}

# QTL on a map stored in Breedbase: no genotypes are read, the progeny and
# parents are those of the map
sub _check_stored_map {
    my ($c, $p) = @_;
    my $schema = _schema($c);
    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my (@errors, @warnings, %facts, @samples);
    my $versions = package_versions($c);
    my $map = CXGN::Polyploid::LinkageMap->new({ schema => $schema, archive_path => $c->config->{archive_path} })->get($p->{stored_map_id});
    return { ok => 0, errors => ['The stored map was not found (it may have been deleted).'], warnings => [], facts => {} } if !$map;
    return { ok => 0, errors => ["'$map->{name}' is a reference map (marker positions only, no genotype probabilities of a family): QTL runs start from a map built by MAPpoly. Use it to order the markers of a new map instead."], warnings => [], facts => {} }
        if ($map->{kind} // '') eq 'reference';
    my $info = $map->{info} || {};
    $facts{stored_map} = { map_id => $map->{map_id}, name => $map->{name}, n_markers => $map->{n_markers}, n_groups => $map->{n_groups} };
    push @errors, 'The MAPpoly file of this map is missing on the server; save the map again from its run.' if !-e $map->{path};
    my $engine = $p->{qtl}->{engine} // 'qtlpoly';
    push @errors, 'QTLpoly is not installed on this server; choose polyqtlR.' if $engine eq 'qtlpoly' && !$versions->{qtlpoly};
    push @errors, 'polyqtlR is not installed on this server; choose QTLpoly.' if $engine eq 'polyqtlR' && !$versions->{polyqtlR};
    push @errors, 'QTLpoly needs at least two linkage groups; this map has one: use polyqtlR.' if $engine eq 'qtlpoly' && $map->{n_groups} < 2;
    my @traits = @{ $p->{traits} || [] };
    push @errors, 'Choose the dataset with the phenotypes of the progeny.' if !$p->{dataset_id};
    push @errors, 'Choose at least one trait: a stored map is used to map QTL.' if !@traits;
    return { ok => 0, errors => \@errors, warnings => \@warnings, facts => \%facts } if @errors;

    my $ploidy = $info->{ploidy};
    $facts{ploidy} = $ploidy;
    push @errors, _polyqtlr_ploidy_msg($ploidy) if $engine eq 'polyqtlR' && $ploidy && $ploidy > 6;
    push @warnings, "The stored map has ploidy $ploidy: it is used instead of $p->{ploidy}." if $p->{ploidy} && $ploidy && $p->{ploidy} != $ploidy;
    my $ds = CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $p->{dataset_id} });
    my %in_ds = map { $_->[1] => $_->[0] } @{ $ds->retrieve_accessions() || [] };
    my @progeny = @{ $info->{progeny} || [] };
    my $n = grep { exists $in_ds{$_} } @progeny;
    $facts{progeny} = scalar(@progeny);
    $facts{progeny_in_dataset} = $n;
    $facts{family} = $map->{population};
    $map->{parent1} //= ($info->{parents} || {})->{p1};
    $map->{parent2} //= ($info->{parents} || {})->{p2};
    $facts{parents} = { p1 => $map->{parent1}, p2 => $map->{parent2} };
    push @errors, "Only $n of the $facts{progeny} progeny of the map are in the phenotype dataset; QTL mapping needs at least 30." if $n < 30;
    push @warnings, ($facts{progeny} - $n) . " progeny of the map are not in the phenotype dataset; their phenotypes are missing." if $n >= 30 && $n < @progeny;
    push @samples, { stock_id => $map->{parent1_stock_id}, name => $map->{parent1}, role => 'P1' },
                   { stock_id => $map->{parent2_stock_id}, name => $map->{parent2}, role => 'P2' },
                   map { { stock_id => $in_ds{$_}, name => $_, role => 'progeny' } } @progeny;
    $facts{$_} = $info->{$_} for qw(reference_genome species protocol_id);
    my $sp_warning = CXGN::Polyploid::ReferenceMaps->species_warning($info->{species}, $ploidy, 'linkage_qtl');
    push @warnings, $sp_warning if $sp_warning;
    $facts{protocol} = $info->{protocol_name};
    push @warnings, 'The map has no reference assembly recorded: candidate genes cannot be looked up.' if !$info->{reference_genome};
    _validated_facts($c, $schema, $poly, $p, \@traits, \@warnings, \%facts);
    return { ok => @errors ? 0 : 1, errors => \@errors, warnings => \@warnings, facts => \%facts, samples => \@samples, stored_map => $map };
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
    return _run_mas($c, $p, $chk) if ($p->{workflow} // '') eq 'mas';
    return _run_dhselect($c, $p, $chk) if ($p->{workflow} // '') eq 'dhselect';
    return _run_crossplan($c, $p, $chk) if ($p->{workflow} // '') =~ /^(?:crossplan|dihaploid)$/;

    my $schema = _schema($c);
    my $dir = _work_dir($c);
    my $run_id = _new_run_id();
    my $base = "$dir/$run_id";
    my $wf = $p->{workflow};
    my $stored = $chk->{stored_map};
    $p->{ploidy} = $stored->{info}->{ploidy} if $stored;

    # samples (stock id, name) for the genotype step
    write_file("$base.samples.txt", join('', map { "$_->{stock_id}\t$_->{name}\n" } @{ $chk->{samples} }));

    # phenotypes
    my @traits = @{ $p->{traits} || [] };
    my $has_pheno = 0;
    if ($p->{dataset_id} && @traits) {
        my $err;
        try { _write_phenotypes($c, $schema, $p->{dataset_id}, \@traits, "$base.pheno.txt", $p->{validated}); $has_pheno = 1; } catch { $err = $_; };
        if ($err) { $c->stash->{rest} = { error => "The phenotypes could not be read: $err" }; return; }
    }

    my $fam = $wf eq 'linkage_qtl' && ($p->{progeny_source} // '') ne 'dataset' && ($p->{family_id} // '') =~ /^\d+$/
        ? CXGN::Polyploid->new({ schema => $schema })->family($p->{family_id}) : undef;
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
            validated_trials => $p->{validated} ? JSON::true : JSON::false,
            protocol_id => ($stored ? $stored->{info}->{protocol_id} : $p->{protocol_id}) // 0, protocol_name => $chk->{facts}->{protocol},
            reference_genome => $chk->{facts}->{reference_genome},
            species => $chk->{facts}->{species},
            family_id => $fam ? $fam->{stock_id} : undef, family_name => $fam ? $fam->{name} : undef,
            n_samples => scalar(@{ $chk->{samples} }),
        },
    );
    if ($wf eq 'linkage_qtl') {
        my %role;
        push @{ $role{ $_->{role} } }, $_->{name} for @{ $chk->{samples} };
        $params{parents} = { p1 => $role{P1}->[0], p2 => $role{P2}->[0] };
        $params{progeny} = $role{progeny} || [];
        $params{inputs}->{progeny_source} = ($p->{progeny_source} // '') eq 'dataset' ? 'dataset' : 'family';
        my $pc = $p->{population_check} || {};
        $params{population_check} = {
            on => (!$stored && $pc->{on}) ? JSON::true : JSON::false,
            max_incompatible => _num($pc->{max_incompatible}, 0.05),
            pedigree => $chk->{facts}->{population},
        };
        if ($stored) {
            $params{inputs}->{progeny_source} = 'stored_map';
            $params{inputs}->{family_name} = $stored->{population};
            $params{stored_map} = { map_id => $stored->{map_id} + 0, name => $stored->{name}, date => $stored->{date},
                                    n_markers => $stored->{n_markers}, n_groups => $stored->{n_groups} };
        }
        $params{dosage} = { from => 'counts', min_prob => _num($p->{dosage}->{min_prob}, 0.95) } if _from_counts($p);
        my $m = $p->{map} || {};
        $params{map} = {
            grouping => (($m->{grouping} // '') =~ /^(rf|reference)$/) ? $m->{grouping} : 'chromosome',
            (($m->{grouping} // '') eq 'reference' ? (reference_map_id => $chk->{facts}->{reference_map}->{map_id} + 0,
                                                      reference_map_name => $chk->{facts}->{reference_map}->{name}) : ()),
            order => ($m->{order} // '') eq 'mds' ? 'mds' : 'genome',
            max_markers => int(_num($m->{max_markers}, 150)),
            error => _num($m->{error}, 0.05),
            expected_groups => $m->{expected_groups} && $m->{expected_groups} =~ /^\d+$/ ? $m->{expected_groups} + 0 : undef,
            chromosomes => [ grep { /^[\w.\-]+$/ } @{ $m->{chromosomes} || [] } ],
        };
        my $q = $p->{qtl} || {};
        $params{qtl} = {
            engine => $has_pheno ? ((($q->{engine} // '') =~ /^(qtlpoly|polyqtlR)$/) ? $q->{engine} : 'qtlpoly') : 'none',
            # QTLpoly
            strategy => ($q->{strategy} // '') eq 'stepwise' ? 'stepwise' : 'remim',
            w_size => _num($q->{w_size}, 15), sig_fwd => _num($q->{sig_fwd}, 0.01), sig_bwd => _num($q->{sig_bwd}, 1e-4),
            n_rounds => ($q->{n_rounds} // '') =~ /^\d+$/ && $q->{n_rounds} > 0 ? $q->{n_rounds} + 0 : 0,    # 0 = until no new QTL
            optimize => ($q->{optimize} // 1) ? JSON::true : JSON::false,
            polygenes_search => $q->{polygenes_search} ? JSON::true : JSON::false,
            threshold => ($q->{threshold} // '') eq 'permutation' ? 'permutation' : 'pvalue',
            n_sim => int(_num($q->{n_sim}, 1000)),
            polygenes => (($q->{polygenes} // '') =~ /^(none|most|all)$/) ? $q->{polygenes} : 'none',
            probs => ($q->{probs} // '') eq 'marginal' ? 'marginal' : 'joint',
            d_sint => _num($q->{d_sint}, 1.5),
            # polyqtlR
            perm => int(_num($q->{perm}, 100)), alpha => _num($q->{alpha}, 0.05),
            cofactors => $q->{cofactors} ? JSON::true : JSON::false,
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

    my $basepath = $c->config->{basepath};
    my $script = $wf eq 'gwas' ? 'gwas.R' : 'linkage_qtl.R';
    my $log = _shell_quote("$base.log");
    # database connection for the genotype step: read once, then deleted
    my $dbconf = $stored ? undef : _write_dbconf($c, $base);
    # groups and marker order from a reference map: its table goes with the run
    my $refcsv = '';
    if ($wf eq 'linkage_qtl' && !$stored && $params{map}->{reference_map_id}) {
        my $rows = CXGN::Polyploid::LinkageMap->new({ schema => $schema, archive_path => $c->config->{archive_path} })->rows($params{map}->{reference_map_id});
        my $csv = Text::CSV->new({ binary => 1, eol => "\n" });
        open(my $F, '>:encoding(UTF-8)', "$base.refmap.csv") or die "Cannot write the reference map";
        $csv->print($F, [qw(group marker cM chrom bp)]);
        $csv->print($F, [ @$_{qw(group marker cM chrom bp)} ]) for @$rows;
        close($F);
        $refcsv = ' --reference_map=' . _shell_quote("$base.refmap.csv");
    }
    my $cmd = $stored
        ? '( Rscript ' . _shell_quote("$basepath/R/polyploid/linkage_qtl.R") . ' --stored_map=' . _shell_quote($stored->{path})
          . ' --pheno=' . _shell_quote("$base.pheno.txt") . ' --params=' . _shell_quote("$base.params.json")
          . ' --out=' . _shell_quote($base) . " ) > $log 2>&1; echo \$? > " . _shell_quote("$base.exit")
        : '( perl -I' . _shell_quote("$basepath/lib") . ' ' . _shell_quote("$basepath/bin/polyploid_genotypes.pl")
        . ' --conf=' . _shell_quote($dbconf) . " --protocol=$params{inputs}->{protocol_id} --samples=" . _shell_quote("$base.samples.txt")
        . ($params{dosage} ? ' --counts=' . _shell_quote("$base.counts.vcf") : " --ploidy=$params{ploidy} --out=" . _shell_quote("$base.geno.txt")) . ' --report=' . _shell_quote("$base.report.json")
        . ' && Rscript ' . _shell_quote("$basepath/R/polyploid/$script") . ($params{dosage} ? ' --counts=' . _shell_quote("$base.counts.vcf") : ' --geno=' . _shell_quote("$base.geno.txt"))
        . ($has_pheno ? ' --pheno=' . _shell_quote("$base.pheno.txt") : '')
        . ' --params=' . _shell_quote("$base.params.json") . ' --report=' . _shell_quote("$base.report.json") . $refcsv
        . ' --out=' . _shell_quote($base) . " ) > $log 2>&1; echo \$? > " . _shell_quote("$base.exit");

    my $label = $wf eq 'gwas' ? 'GWAS' : $stored ? "QTL on map $stored->{name}" : 'Linkage map' . ($params{qtl}->{engine} ne 'none' ? ' and QTL' : '');
    my $name = $stored ? "Polyploid $label" . ($ds_name ? ": $ds_name" : '') : "Polyploid $label: " . ($fam ? $fam->{name} : $wf eq 'linkage_qtl' ? "$params{parents}->{p1} x $params{parents}->{p2}" : $ds_name // "dataset $p->{dataset_id}");
    my $meta = {
        run_id => $run_id, workflow => $wf, name => $name, sp_person_id => _person_id($c),
        created => strftime('%Y-%m-%d %H:%M:%S', localtime), params => \%params,
    };
    my $err = _submit($c, $run_id, $cmd, $name, $meta);
    if ($err) {
        unlink($dbconf) if $dbconf;    # never leave the connection file of a run that did not start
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
    # TubAR: photos already in Breedbase, linked to the plots of a list or a dataset
    $source = 'images' if $tool eq 'tubar';
    my ($upload, $fname, $ext, $counts_protocol, $samples, $images);
    if ($source eq 'images') {
        my $sel = _tubar_images($c, { map { $_ => scalar $c->req->param($_) } qw(list_id dataset_id tag per_unit exclude) });
        if ($sel->{error}) { $c->stash->{rest} = { error => $sel->{error} }; return; }
        if (!$sel->{n_used} && $sel->{n_excluded}) { $c->stash->{rest} = { error => 'Every photo is unticked: tick the photos to measure.' }; return; }
        if (!$sel->{n_used}) {
            $c->stash->{rest} = { error => 'None of the ' . $sel->{n_units} . ' observation units has a JPEG photo' . ($sel->{tag} ? " tagged '$sel->{tag}'" : '')
                . '. Add the photos to the plots first (plot page, Field Book or the image upload).' };
            return;
        }
        $images = $sel;
        $fname = "$sel->{n_used} photo(s) of $sel->{n_units_with_images} unit(s) from $sel->{source_name}";
        $ext = 'tsv';
    } elsif ($source eq 'protocol') {
        my $pid = $c->req->param('counts_protocol_id') // '';
        my $dsid = $c->req->param('dataset_id') // '';
        if ($pid !~ /^\d+$/) { $c->stash->{rest} = { error => 'Choose the genotyping protocol with the read counts.' }; return; }
        my $schema = _schema($c);
        my $poly = CXGN::Polyploid->new({ schema => $schema });
        # the accessions to call: those of a dataset, or every sample of the protocol
        my ($ds, $acc);
        if ($dsid =~ /^\d+$/) {
            $ds = try { CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $dsid }) };
            $acc = $ds ? (try { $ds->retrieve_accessions() } || []) : [];
            if (!@$acc) { $c->stash->{rest} = { error => 'The dataset has no accessions.' }; return; }
        } else {
            $dsid = '';
            $acc = $poly->protocol_samples($pid);
            if (!@$acc) { $c->stash->{rest} = { error => 'This protocol has no genotyped samples.' }; return; }
        }
        ($counts_protocol) = grep { $_->{protocol_id} == $pid } @{ $poly->protocols() };
        if (!$counts_protocol) { $c->stash->{rest} = { error => 'Genotyping protocol not found.' }; return; }
        if (!$counts_protocol->{n_markers}) {
            $c->stash->{rest} = { error => 'This protocol has no marker details (old format): its read counts cannot be exported. Upload the VCF instead.' };
            return;
        }
        $samples = $acc;
        $fname = "$counts_protocol->{name} (" . scalar(@$acc) . ($ds ? ' accessions of dataset ' . $ds->name() : ' samples, the whole protocol') . ')';
        $ext = 'vcf';
    } else {
        $upload = $c->req->upload('file');
        if (!$upload) { $c->stash->{rest} = { error => 'Choose a file to upload.' }; return; }
        $fname = basename($upload->filename);
        $ext = lc(($fname =~ /\.([A-Za-z0-9]+(\.gz)?)$/)[0] // '');
        # a new VCF is loaded into a genotyping project and protocol first (standard loader), then called from the protocol
        if ($tool eq 'updog') {
            $c->stash->{rest} = { error => 'Load the VCF into Breedbase first (a genotyping project and protocol), then call the dosages from that protocol.' };
            return;
        }
        my %ok = (fitpoly => [qw(csv txt tsv)], clustercall => [qw(csv txt tsv)]);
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
    if ($images) {
        # unit, image id, path of the original: the job links them as <unit>__<image id>.jpg
        write_file($input, join('', "unit\timage_id\tpath\n", map { "$_->{unit}\t$_->{image_id}\t$_->{path}\n" } @{ $images->{used} }));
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
            # several photos of a plot: pool their tubers, or average the photos
            combine => (($c->req->param('combine') // '') eq 'mean') ? 'mean' : 'pool',
        },
    );
    $params{inputs} = { source => $source };
    my $auto_save;
    if ($tool eq 'tubar' && $c->req->param('auto_save')) {
        my $role = $c->user->get_object->get_user_type() // '';
        if ($role ne 'submitter' && $role ne 'curator') { $c->stash->{rest} = { error => 'Saving phenotypes needs a submitter or curator account: untick "Save in Breedbase when finished".' }; return; }
        my $overwrite = $c->req->param('overwrite') ? 1 : 0;
        if ($overwrite && !CXGN::Polyploid::TubarStore::overwrite_permission(_schema($c)->storage->dbh, _person_id($c))->{allowed}) {
            $c->stash->{rest} = { error => 'Only a curator can replace values already stored: untick "Replace values already stored" (the stored values are then kept).' };
            return;
        }
        my ($map, $merr) = CXGN::Polyploid::TubarStore::clean_mapping(try { decode_json($c->req->param('mapping') // '{}') } catch { {} });
        if ($merr) { $c->stash->{rest} = { error => $merr }; return; }
        # the traits must exist now, not only when the job ends
        my $sch = _schema($c);
        my $dbs = _trait_dbs($sch);
        my @missing;
        foreach my $t (sort values %$map) {
            my ($name, $db, $acc) = $t =~ /^(.*)\|([^|:]+):(\S+)$/;
            my ($ok) = $sch->storage->dbh->selectrow_array(
                "SELECT t.cvterm_id FROM cvterm t JOIN dbxref x ON x.dbxref_id = t.dbxref_id JOIN db ON db.db_id = x.db_id
                  WHERE db.name = ? AND x.accession = ? AND db.name = ANY(?) AND t.is_obsolete = 0", undef, $db // '', $acc // '', $dbs);
            push @missing, $t if !$ok;
        }
        if (@missing) { $c->stash->{rest} = { error => 'Not a trait of the trait ontologies (' . join(', ', @$dbs) . '): ' . join('; ', @missing) . '.' }; return; }
        $auto_save = { mapping => $map, overwrite => $overwrite, confirmed => strftime('%Y-%m-%d %H:%M:%S', localtime) };
    }
    if ($images) {
        $params{inputs}->{$_} = $images->{$_} for qw(list_id dataset_id source_name tag per_unit n_units n_units_with_images n_used n_skipped n_excluded);
        $params{inputs}->{excluded_image_ids} = [ map { $_->{image_id} + 0 } @{ $images->{excluded} } ];
    }
    if ($counts_protocol) {
        $params{inputs}->{counts_protocol_id} = $counts_protocol->{protocol_id} + 0;
        $params{inputs}->{protocol_id} = $counts_protocol->{protocol_id} + 0;
        $params{inputs}->{dataset_id} = ($c->req->param('dataset_id') // '') =~ /^\d+$/ ? $c->req->param('dataset_id') + 0 : undef;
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
    # automatic save of the TubAR traits: its own connection file, read at the end
    my $store_conf = $auto_save ? _write_dbconf($c, "$base.store") : undef;
    my $export = '';
    my $perl = 'perl -I' . _shell_quote("$basepath/lib") . ' ' . _shell_quote("$basepath/bin/polyploid_genotypes.pl") . ' --conf=' . _shell_quote($dbconf // '');
    if ($counts_protocol) {
        write_file("$base.samples.txt", join('', map { "$_->[0]\t$_->[1]\n" } @$samples));
        $export = "$perl --protocol=$counts_protocol->{protocol_id} --samples=" . _shell_quote("$base.samples.txt")
            . ' --counts=' . _shell_quote($input) . ' --report=' . _shell_quote("$base.report.json") . ' && ';
    } elsif ($pos_pid) {
        $export = "$perl --protocol=$pos_pid --markers=" . _shell_quote("$base.markers.txt") . ' && ';
    }
    my $cmd = '( ' . $export . 'Rscript ' . _shell_quote("$basepath/R/polyploid/$script{$tool}") . " --engine=$tool " . ($images ? '--images=' : '--input=') . _shell_quote($input)
        . ' --params=' . _shell_quote("$base.params.json") . ' --out=' . _shell_quote($base)
        . ($pos_pid ? ' --markers=' . _shell_quote("$base.markers.txt") : '')
        # the save never fails the run: the exit code is TubAR's
        . ($store_conf ? ' && { perl -I' . _shell_quote("$basepath/lib") . ' ' . _shell_quote("$basepath/bin/polyploid_store_traits.pl")
            . ' --conf=' . _shell_quote($store_conf) . " --run=$run_id --dir=" . _shell_quote($dir) . ' --basepath=' . _shell_quote($basepath)
            . ' --composable_check=' . ($c->config->{composable_validation_check_name} ? 1 : 0) . ' --repeat_measures=' . ($c->config->{allow_repeat_measures} ? 1 : 0)
            . ' || true; }' : '')
        . ' ) > ' . _shell_quote("$base.log") . ' 2>&1; echo $? > ' . _shell_quote("$base.exit");
    my %label = (updog => 'Dosage calling (updog)', fitpoly => 'Dosage calling (fitPoly)', clustercall => 'Dosage calling (ClusterCall)', tubar => 'Tuber images (TubAR)');
    my $meta = { run_id => $run_id, workflow => $tool, name => "$label{$tool}: $fname", sp_person_id => _person_id($c),
                 created => strftime('%Y-%m-%d %H:%M:%S', localtime), params => \%params, ($auto_save ? (auto_save => $auto_save) : ()) };
    my $err = _submit($c, $run_id, $cmd, $meta->{name}, $meta);
    if ($err) {
        unlink(grep { $_ } ($dbconf, $store_conf));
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
    # the page shows the log without the messages of the libraries that say
    # nothing about the analysis; the file keeps them
    my @lines = grep { !/^(?:Any::Moose is deprecated|"my" variable .* masks earlier|Smartmatch is deprecated|Name "[^"]+" used only once|Fontconfig )/ } split /\n/, $log;
    my @tail = @lines > 60 ? @lines[-60 .. -1] : @lines;
    my $state;
    if (-e "$base.stopped") {
        $state = 'stopped';
    } elsif (defined $exit) {
        $state = $exit == 0 ? 'finished' : 'failed';
        _archive($c, $meta, $dir) if $state eq 'finished' || -e "$base.results.json";
    } else {
        $state = $log ne '' ? 'running' : 'queued';
    }
    my ($progress) = reverse grep { /^\[polyploid\]/ } @lines;
    my @errors = grep { /^(ERROR|Error)/ } @lines;
    # progress: the events of the run (time of each stage), the stages named in
    # the log before R starts (or for runs without events) and what the QTL
    # search says it found
    my @events;
    if (-e "$base.progress.jsonl") {
        foreach my $l (split /\n/, read_file("$base.progress.jsonl", binmode => ':raw')) {
            my $e = try { decode_json($l) } catch { undef };    # the last line may be half written
            push @events, $e if ref($e) eq 'HASH';
        }
    }
    my @labels = map { s/^\[polyploid\]\s*//r =~ s/\s+$//r } grep { /^\[polyploid\]/ } @lines;
    my @search = grep { /^(?:REMIM for|Permutations for|Forward search|Model optimization|QTL profile|\s+(?:QTL was|No QTL|No more QTL|Excluding|Refining|Profiling))/ } @lines;
    my $prm = $meta->{params} || {};
    my $started = ($meta->{created} // '') =~ /^(\d+)-(\d+)-(\d+) (\d+):(\d+):(\d+)$/ ? POSIX::mktime($6, $5, $4, $3, $2 - 1, $1 - 1900, 0, 0, -1) : undef;
    my $ended = !defined $exit ? undef : -e "$base.archived" ? (@events ? $events[-1]->{t} : undef) : (stat("$base.exit"))[9];
    $c->stash->{rest} = { run_id => $run_id, state => $state, progress => ($progress // '') =~ s/^\[polyploid\]\s*//r,
                          log => join("\n", @tail), errors => \@errors, name => $meta->{name}, workflow => $meta->{workflow},
                          now => time, started => $started, ended => $ended, events => \@events, labels => \@labels,
                          search => [ @search > 200 ? @search[-200 .. -1] : @search ],
                          plan => { engine => ($prm->{qtl} || {})->{engine}, stored_map => $prm->{stored_map} ? 1 : 0, counts => $prm->{dosage} ? 1 : 0,
                                    traits => $prm->{traits} || [] } };
}

# stops a run of the user. A run on the job queue is cancelled there; a run
# started on the web server (no Slurm node) has a session of its own, and
# all the processes of that session (parallel R workers too) are ended.
sub stop : Path('/ajax/polyploid/stop') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    if ($c->req->method ne 'POST') { $c->stash->{rest} = { error => 'Use POST to stop a run.' }; return; }
    my $run_id = $c->req->param('run_id');
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta) { $c->stash->{rest} = { error => 'Run not found.' }; return; }
    my $base = "$dir/$run_id";
    if (-e "$base.stopped") { $c->stash->{rest} = { success => 1, state => 'stopped' }; return; }
    if (-e "$base.exit") { $c->stash->{rest} = { error => 'This run has already ended.' }; return; }

    my $job = !$meta->{job_id} ? undef : try {
        CXGN::Job->new({ schema => _schema($c), people_schema => _people_schema($c), sp_job_id => $meta->{job_id} })
    } catch { print STDERR "Tools for polyploids: job of run $run_id: $_\n"; undef };
    my $err;
    if ($job && $job->backend_id()) {
        try { $job->cancel() } catch { $err = "The job could not be cancelled: $_" };
    } else {
        my @left = _end_processes($base);
        if (@left) { $err = 'Some processes of the run could not be ended (' . join(', ', @left) . '). Tell the site administrator.'; }
        elsif ($job) {
            try {
                $job->finish_timestamp(strftime('%Y-%m-%d %H:%M:%S', localtime));
                $job->update_status('canceled');
            } catch { print STDERR "Tools for polyploids: status of the job of run $run_id: $_\n" };
        }
    }
    if ($err) { $c->stash->{rest} = { error => $err }; return; }
    write_file("$base.stopped", strftime('%Y-%m-%d %H:%M:%S', localtime));
    write_file("$base.exit", "143\n") if !-e "$base.exit";
    unlink(glob("$base*dbconf.json"));    # connection file of a step that did not start
    $c->stash->{rest} = { success => 1, state => 'stopped' };
}

# processes of a run started on the web server: those in the session whose
# leader (setsid) has the files of the run in its command. Never our own session.
sub _run_processes {
    my $base = shift;
    my (%sid, %leader);
    foreach my $d (glob('/proc/[0-9]*')) {
        my ($pid) = $d =~ /(\d+)$/;
        my $stat = read_file("$d/stat", err_mode => 'quiet') or next;
        # after the name, in brackets: state ppid pgrp session
        my ($st, $sid) = $stat =~ /^.*\)\s+(\S)\s+\d+\s+\d+\s+(\d+)/s or next;
        next if $st eq 'Z';
        $sid{$pid} = $sid;
        next if $pid != $sid;
        my $cmd = read_file("$d/cmdline", err_mode => 'quiet') // '';
        $leader{$pid} = 1 if index($cmd, "$base.") >= 0;
    }
    delete $leader{$sid{$$}} if defined $sid{$$};
    return sort { $a <=> $b } grep { $leader{$sid{$_}} } keys %sid;
}

# ends them, first the leader so that it does not go on with the next step;
# returns the processes still alive
sub _end_processes {
    my $base = shift;
    my @pids = _run_processes($base);
    return () if !@pids;
    kill('TERM', @pids);
    for my $i (1 .. 20) {
        @pids = grep { kill(0, $_) && _alive($_) } @pids or return ();
        kill('KILL', @pids) if $i == 10;
        select(undef, undef, undef, 0.3);
    }
    return @pids;
}

sub _alive {
    my $stat = read_file("/proc/$_[0]/stat", err_mode => 'quiet') // '';
    return $stat =~ /^.*\)\s+[^ZX\s]/s ? 1 : 0;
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
        foreach my $f (grep { /^\Q$run_id\E\.(meta\.json|params\.json|manifest\.json|results\.json|report\.json|log|exit|archived|progress\.jsonl|\w+\.csv|plot_\w+\.png|calls\.vcf|genoprob\.rds|autosave\.json)$/ } readdir($D)) {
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
                                  state => -e "$base.stopped" ? 'stopped' : defined($exit) ? ($exit == 0 ? 'finished' : 'failed') : 'running',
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
    if (!$meta || $name !~ /^(\w+\.csv|plot_\w+\.png|calls\.vcf|manifest\.json|results\.json|params\.json|log|genoprob\.rds)$/) {
        $c->stash->{rest} = { error => 'File not found.' };
        return;
    }
    my $f = "$dir/$run_id.$name";
    if (!-e $f) { $c->stash->{rest} = { error => 'File not found.' }; return; }
    my $type = $name =~ /\.csv$/ ? 'text/csv' : $name =~ /\.png$/ ? 'image/png' : $name =~ /\.vcf$/ ? 'text/plain' : $name =~ /\.json$/ ? 'application/json' : $name =~ /\.rds$/ ? 'application/octet-stream' : 'text/plain';
    $c->res->content_type($type);
    # figures are shown in the page, unless downloaded
    my $inline = $name =~ /\.png$/ && !$c->req->param('download');
    $c->res->header('Content-Disposition', ($inline ? 'inline' : 'attachment') . qq{; filename="$run_id.$name"});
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

sub call_defaults : Path('/ajax/polyploid/call_defaults') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my ($meta) = _run($c, $c->req->param('run_id'));
    $c->stash->{rest} = $meta ? { defaults => _load_defaults($meta) } : { error => 'Run not found.' };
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
    my $f1 = ($p->{workflow} // '') eq 'linkage_qtl';    # dosages called for a new map
    my $eng = $f1 ? 'updog' : $engine{ $p->{workflow} // '' } // $p->{workflow};
    return {
        protocol_name => "$eng dosage calls ploidy $p->{ploidy} " . strftime('%Y-%m-%d', localtime),
        protocol_description => "Allele dosages (ploidy $p->{ploidy}) called with $eng in Breedbase Tools for polyploids, run $meta->{run_id}"
            . ($f1 ? " (F1 model) from the read counts of genotyping protocol $in->{protocol_id}" : $in->{source} && $in->{source} eq 'protocol' ? " from the read counts of genotyping protocol $in->{counts_protocol_id}" : " from $p->{input_name}") . '.',
        reference_genome => $in->{reference_genome} // '',
        species => $in->{species} // '',
        has_positions => ($in->{source} && $in->{source} eq 'protocol') || $in->{positions_protocol_id} || $p->{workflow} eq 'updog' || $f1 ? 1 : 0,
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


# ---------------------------------------------------------------------------
# linkage maps stored in Breedbase
# ---------------------------------------------------------------------------

sub _is_curator { my $c = shift; return ($c->user->get_object->get_user_type() // '') eq 'curator'; }

sub _read_csv {
    my $f = shift;
    my $csv = Text::CSV->new({ binary => 1 });
    open(my $F, '<:encoding(UTF-8)', $f) or die "cannot read $f\n";
    my $head = $csv->getline($F) or die "empty file $f\n";
    my @rows;
    while (my $r = $csv->getline($F)) { my %h; @h{@$head} = @$r; push @rows, \%h; }
    close($F);
    return \@rows;
}

# saves the map of a finished linkage run: genetic map in the sgn map tables
# plus the MAPpoly result (.rds) archived and linked to it
sub save_map : Path('/ajax/polyploid/save_map') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    if (!_can_upload_genotypes($c)) {
        $c->stash->{rest} = { error => 'Saving a map in the database needs a submitter or curator account.' };
        return;
    }
    my $run_id = $c->req->param('run_id');
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta || ($meta->{workflow} // '') ne 'linkage_qtl') { $c->stash->{rest} = { error => 'Linkage run not found.' }; return; }
    my $schema = _schema($c);
    my $lm = CXGN::Polyploid::LinkageMap->new({ schema => $schema, archive_path => $c->config->{archive_path} });
    if ($meta->{saved_map_id} && (my $m = $lm->get($meta->{saved_map_id}))) {
        $c->stash->{rest} = { map_id => $m->{map_id}, name => $m->{name}, already => 1 };
        return;
    }
    my $params = $meta->{params} || {};
    if ($params->{stored_map}) { $c->stash->{rest} = { error => 'This run used a stored map: there is no new map to save.' }; return; }
    my $base = "$dir/$run_id";
    if (!-e "$base.genoprob.rds" || !-e "$base.map.csv") {
        $c->stash->{rest} = { error => 'This run has no finished map to save (map and genotype probabilities).' };
        return;
    }
    my $name = $c->req->param('name') // '';
    $name =~ s/^\s+|\s+$//g;
    if ($name eq '' || length($name) > 200) { $c->stash->{rest} = { error => 'Give the map a name (at most 200 characters).' }; return; }
    my $description = $c->req->param('description') // '';

    my $res = try { decode_json(read_file("$base.results.json", binmode => ':raw')) } catch { {} };
    my $rows = try { _read_csv("$base.map.csv") } catch { undef };
    if (!$rows || !@$rows) { $c->stash->{rest} = { error => 'The map file of this run could not be read.' }; return; }

    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my $par = $params->{parents} || {};
    my ($a1, $a2) = map { $poly->accession_by_name($_) } ($par->{p1}, $par->{p2});
    my $inp = $params->{inputs} || {};
    my $info = {
        ploidy => $params->{ploidy}, run_id => $run_id, created => $meta->{created},
        protocol_id => $inp->{protocol_id}, protocol_name => $inp->{protocol_name},
        reference_genome => $inp->{reference_genome}, species => $inp->{species},
        parents => $par, family_id => $inp->{family_id}, family_name => $inp->{family_name},
        progeny_source => $inp->{progeny_source},
        progeny => $res->{map}->{individuals} || [],
        population => {
            type => 'F1 full-sib', checked => ($params->{population_check} || {})->{on} ? JSON::true : JSON::false,
            pedigree => ($params->{population_check} || {})->{pedigree},
            genotypes => $res->{population} ? { map { $_ => $res->{population}->{$_} } grep { $_ ne 'individuals' } keys %{ $res->{population} } } : undef,
            removed => $res->{population} ? [ map { { name => $_->{individual}, reason => $_->{likely} } } grep { $_->{removed} } @{ $res->{population}->{individuals} || [] } ] : [],
        },
        map_settings => $params->{map}, filters => $params->{filters},
        versions => $res->{versions},
    };
    if (!@{ $info->{progeny} }) { $c->stash->{rest} = { error => 'The run does not list the progeny of the map; rerun the map with this version of the tool.' }; return; }

    my $person = $c->user->get_object;
    my $uploader = CXGN::UploadFile->new({
        tempfile => "$base.genoprob.rds",
        subdirectory => 'polyploid_linkage_map',
        archive_path => $c->config->{archive_path},
        archive_filename => "$run_id.mappoly.rds",
        timestamp => strftime('%Y-%m-%d_%H:%M:%S', localtime),
        user_id => $person->get_sp_person_id(),
        user_role => $person->get_user_type(),
        file_type => $CXGN::Polyploid::LinkageMap::FILETYPE,
        metadata_schema => $c->dbic_schema('CXGN::Metadata::Schema'),
    });
    my ($file_id, $path) = try { $uploader->archive() } catch { () };
    if (!$file_id) { $c->stash->{rest} = { error => 'The MAPpoly file could not be archived.' }; return; }
    my $dbh = $schema->storage->dbh;
    my ($md_id) = $dbh->selectrow_array("SELECT metadata_id FROM metadata.md_files WHERE file_id = ?", undef, $file_id);
    $dbh->do("UPDATE metadata.md_files SET comment = ? WHERE file_id = ?", undef, _json()->encode($info), $file_id);

    my $abstract = $description ne '' ? $description
        : "Linkage map (MAPpoly, ploidy $params->{ploidy}) of " . ($inp->{family_name} // "$par->{p1} x $par->{p2}")
          . ", " . scalar(@{ $info->{progeny} }) . " progeny, genotyping protocol " . ($inp->{protocol_name} // '?') . ". Tools for polyploids run $run_id.";
    my $stored = try {
        $lm->store({
            name => $name, description => $abstract, metadata_id => $md_id,
            rows => [ map { { group => $_->{group}, marker => $_->{marker}, cM => $_->{cM} } } @$rows ],
            parent1_stock_id => $a1 ? $a1->{stock_id} : undef, parent2_stock_id => $a2 ? $a2->{stock_id} : undef,
            population_stock_id => $inp->{family_id},
        });
    } catch {
        my $err = "$_";
        $dbh->do("UPDATE metadata.md_metadata SET obsolete = 1, obsolete_note = 'polyploid map not stored' WHERE metadata_id = ?", undef, $md_id);
        $c->stash->{rest} = { error => "The map could not be stored: $err" };
        undef;
    };
    return if !$stored;
    $meta->{saved_map_id} = $stored->{map_id} + 0;
    try { write_file("$dir/$run_id.meta.json", { binmode => ':raw' }, _json()->encode($meta)) };
    $c->stash->{rest} = { %$stored, name => $name };
}

sub maps : Path('/ajax/polyploid/maps') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $pid = _person_id($c);
    my $cur = _is_curator($c);
    my $list = CXGN::Polyploid::LinkageMap->new({ schema => _schema($c), archive_path => $c->config->{archive_path} })->list();
    my %warning = map { $_->{id} => $_->{warning} } @{ CXGN::Polyploid::ReferenceMaps->catalogue() };
    $c->stash->{rest} = { can_save => _can_upload_genotypes($c) ? 1 : 0, maps => [ map {
        my $i = $_->{info} || {};
        {
            map_id => $_->{map_id}, name => $_->{name}, description => $_->{description}, date => $_->{date},
            parent1 => $_->{parent1} // ($i->{parents} || {})->{p1}, parent2 => $_->{parent2} // ($i->{parents} || {})->{p2},
            population => $_->{population} // $i->{family_name},
            n_markers => $_->{n_markers}, n_groups => $_->{n_groups},
            ploidy => $i->{ploidy}, ploidy_label => $i->{ploidy_label}, species => $i->{species}, protocol => $i->{protocol_name}, reference_genome => $i->{reference_genome},
            n_progeny => scalar(@{ $i->{progeny} || [] }), kind => $_->{kind},
            citation => $i->{citation}, doi => $i->{doi}, source => $i->{source_label}, with_physical => $i->{with_physical},
            warning => $warning{ $i->{catalogue_id} // '' },
            can_delete => ($cur || ($_->{owner_id} // -1) == $pid) ? 1 : 0,
        }
    } grep { $_->{kind} ne 'reference' || CXGN::Polyploid::ReferenceMaps->shown($c->config->{polyploid_reference_maps}, $_->{info}->{catalogue_id}) } @$list ] };
}

sub delete_map : Path('/ajax/polyploid/delete_map') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $lm = CXGN::Polyploid::LinkageMap->new({ schema => _schema($c), archive_path => $c->config->{archive_path} });
    my $m = $lm->get($c->req->param('map_id'));
    if (!$m) { $c->stash->{rest} = { error => 'Map not found.' }; return; }
    if (!_is_curator($c) && ($m->{owner_id} // -1) != _person_id($c)) {
        $c->stash->{rest} = { error => 'Only who saved the map or a curator can delete it.' };
        return;
    }
    my $err;
    try { $lm->delete($m->{map_id}) } catch { $err = "$_" };
    $c->stash->{rest} = $err ? { error => "The map could not be deleted: $err" } : { deleted => $m->{map_id} + 0 };
}


# ---------------------------------------------------------------------------
# TubAR on photos stored in Breedbase
# ---------------------------------------------------------------------------

# observation units of a plot list or a dataset, and their JPEG photos.
# per_unit: 'all' (every photo, traits averaged per unit) or 'latest'
sub _tubar_images {
    my ($c, $a) = @_;
    my $schema = _schema($c);
    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my $dbh = $schema->storage->dbh;
    my ($units, $name, %src);
    if (($a->{list_id} // '') =~ /^\d+$/) {
        my ($lname, $owner, $public, $type) = $dbh->selectrow_array(
            "SELECT l.name, l.owner, l.is_public, t.name FROM sgn_people.list l LEFT JOIN cvterm t ON t.cvterm_id = l.type_id WHERE l.list_id = ?", undef, $a->{list_id});
        return { error => 'List not found.' } if !defined $lname;
        return { error => 'This list is private to another user.' } if !$public && ($owner // -1) != _person_id($c);
        my $items = $dbh->selectcol_arrayref("SELECT content FROM sgn_people.list_item WHERE list_id = ? ORDER BY list_item_id", undef, $a->{list_id});
        $units = $poly->observation_units($items);
        return { error => "The list '$lname' has no plots, plants or subplots" . ($type ? " (it is a list of $type)" : '') . '.' } if !@$units;
        $name = "list $lname";
        %src = (list_id => $a->{list_id} + 0);
    } elsif (($a->{dataset_id} // '') =~ /^\d+$/) {
        my $ds = try { CXGN::Dataset->new({ people_schema => _people_schema($c), schema => $schema, sp_dataset_id => $a->{dataset_id} }) };
        return { error => 'Dataset not found.' } if !$ds;
        my $plots = try { $ds->retrieve_plots() } || [];
        my $plants = try { $ds->retrieve_plants() } || [];
        $units = [ map { { stock_id => $_->[0], name => $_->[1] } } @$plots, @$plants ];
        return { error => 'The dataset has no plots or plants (add its trials, or choose a plot list).' } if !@$units;
        $name = 'dataset ' . $ds->name();
        %src = (dataset_id => $a->{dataset_id} + 0);
    } else {
        return { error => 'Choose a plot list or a dataset.' };
    }
    my $tag = $a->{tag} // '';
    $tag =~ s/^\s+|\s+$//g;
    my $per_unit = ($a->{per_unit} // '') eq 'latest' ? 'latest' : 'all';
    # photos the user unticked
    my %excl = map { $_ => 1 } grep { /^\d+$/ } split /[\s,]+/, ($a->{exclude} // '');
    my $imgs = $poly->unit_images([ map { $_->{stock_id} } @$units ], $tag);
    my (@used, @excluded, @skip, %seen, %with, $skipped, %tags);
    foreach my $i (@$imgs) {
        $tags{$_}++ for grep { $_ ne '' } split /,\s*/, ($i->{tags} // '');
        $with{ $i->{stock_id} } = 1;
        next if $per_unit eq 'latest' && $seen{ $i->{stock_id} }++;
        my $img = try { SGN::Image->new($dbh, $i->{image_id}, $c) };
        my $path = $img ? $img->get_filename('original') : undef;
        # TubAR reads JPEG: the original, or the JPEG copy Breedbase made of it
        if (!$path || !-e $path || $path !~ /\.jpe?g$/i) {
            my $conv = $img ? $img->get_filename('original_converted') : undef;
            $path = ($conv && -e $conv) ? $conv : undef;
        }
        my %ph = (unit => $i->{unit}, image_id => $i->{image_id}, filename => ($i->{original_filename} // '') . ($i->{file_ext} // ''),
                  created => $i->{created}, tags => $i->{tags}, _img => $img);
        if (!$path) {
            $skipped++;
            push @skip, { %ph, reason => (($i->{file_ext} // '') =~ /jpe?g/i ? 'file missing on the server' : 'not JPEG (' . ($i->{file_ext} // '?') . ')') };
            next;
        }
        if ($excl{ $i->{image_id} }) { push @excluded, \%ph; next; }
        push @used, { %ph, path => $path };
    }
    return {
        %src, source_name => $name, tag => $tag, per_unit => $per_unit,
        n_units => scalar(@$units), n_units_with_images => scalar(keys %with), n_images => scalar(@$imgs),
        n_used => scalar(@used), n_skipped => $skipped // 0, n_excluded => scalar(@excluded), tags => \%tags,
        used => \@used, excluded => \@excluded, skipped => \@skip,
    };
}

sub tubar_images : Path('/ajax/polyploid/tubar_images') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $sel = _tubar_images($c, { map { $_ => scalar $c->req->param($_) } qw(list_id dataset_id tag per_unit exclude) });
    if ($sel->{error}) { $c->stash->{rest} = { error => $sel->{error} }; return; }
    # every photo, for the selection: used, unticked, or not usable
    my @photos = ((map { { %$_, state => 'used' } } @{ $sel->{used} }), (map { { %$_, state => 'excluded' } } @{ $sel->{excluded} }),
                  (map { { %$_, state => 'skipped' } } @{ $sel->{skipped} }));
    my $max = 3000;
    my $truncated = @photos > $max ? scalar(@photos) : 0;
    @photos = sort { $a->{unit} cmp $b->{unit} || ($b->{created} // '') cmp ($a->{created} // '') } @photos;
    @photos = @photos[0 .. $max - 1] if $truncated;
    foreach my $x (@photos) {
        my $img = delete $x->{_img};
        $x->{thumb} = $img ? (try { $img->get_image_url('thumbnail') }) : undef;
        delete $x->{path};
    }
    my $perm = CXGN::Polyploid::TubarStore::overwrite_permission(_schema($c)->storage->dbh, _person_id($c));
    my $role = $c->user->get_object->get_user_type() // '';
    delete $sel->{$_} for qw(used excluded skipped);
    $c->stash->{rest} = { %$sel, photos => \@photos, truncated => $truncated, overwrite => $perm,
                          can_store => ($role eq 'submitter' || $role eq 'curator') ? 1 : 0 };
}


# ---------------------------------------------------------------------------
# TubAR traits saved in Breedbase: each measurement goes to a trait of the
# ontology (or a post-composed trait) chosen by the user
# ---------------------------------------------------------------------------


sub _trait_dbs {
    my $schema = shift;
    my %db;
    foreach my $n (CXGN::Onto->new({ schema => $schema })->get_root_nodes(['trait_ontology', 'composed_trait_ontology'])) {
        my ($d) = split /:/, $n->[1];
        $db{$d} = 1 if $d;
    }
    return [ sort keys %db ];
}

# ontology variables and post-composed traits matching a term
sub trait_search : Path('/ajax/polyploid/trait_search') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $term = $c->req->param('term') // '';
    $term =~ s/^\s+|\s+$//g;
    if (length($term) < 2) { $c->stash->{rest} = { traits => [] }; return; }
    my $schema = _schema($c);
    my $dbs = _trait_dbs($schema);
    my $rows = $schema->storage->dbh->selectall_arrayref(
        "SELECT DISTINCT t.name, db.name, x.accession
           FROM cvterm t JOIN dbxref x ON x.dbxref_id = t.dbxref_id JOIN db ON db.db_id = x.db_id
          WHERE db.name = ANY(?) AND t.is_obsolete = 0 AND t.is_relationshiptype = 0
            AND (t.name ILIKE ? OR EXISTS (SELECT 1 FROM cvtermsynonym sy WHERE sy.cvterm_id = t.cvterm_id AND sy.synonym ILIKE ?))
            AND (db.name LIKE 'COMP%' OR EXISTS (SELECT 1 FROM cvterm_relationship r JOIN cvterm rt ON rt.cvterm_id = r.type_id AND rt.name = 'VARIABLE_OF'
                                               WHERE r.subject_id = t.cvterm_id))
          ORDER BY t.name LIMIT 40", undef, $dbs, "%$term%", "%$term%");
    $c->stash->{rest} = { traits => [ map { { trait => "$_->[0]|$_->[1]:$_->[2]", name => $_->[0], db => $_->[1], composed => $_->[1] =~ /^COMP/ ? 1 : 0 } } @$rows ] };
}

# the TubAR columns of a finished run, to choose their traits
sub tubar_traits : Path('/ajax/polyploid/tubar_traits') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $run_id = $c->req->param('run_id');
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta || ($meta->{workflow} // '') ne 'tubar') { $c->stash->{rest} = { error => 'TubAR run not found.' }; return; }
    my $f = "$dir/$run_id.phenotypes.csv";
    my $rows = -e $f ? (try { _read_csv($f) } || []) : [];
    if (!@$rows) { $c->stash->{rest} = { error => 'This run has no plot values to save.' }; return; }
    my @cols = grep { $_ ne 'observationunit_name' } keys %{ $rows->[0] };
    my @columns = map {
        my $col = $_;
        my $n = grep { defined $_->{$col} && $_->{$col} =~ /^-?[0-9.]+(e[-+]?\d+)?$/i } @$rows;
        my $d = $CXGN::Polyploid::TubarStore::COLUMN{$col};
        { column => $col, label => $d ? $d->[1] : "TubAR $col", unit => $d ? $d->[2] : '', n_values => $n + 0 }
    } sort { (exists $CXGN::Polyploid::TubarStore::COLUMN{$a} ? 0 : 1) <=> (exists $CXGN::Polyploid::TubarStore::COLUMN{$b} ? 0 : 1) || $a cmp $b } @cols;
    my $role = $c->user->get_object->get_user_type() // '';
    my $perm = CXGN::Polyploid::TubarStore::overwrite_permission(_schema($c)->storage->dbh, _person_id($c));
    $c->stash->{rest} = {
        columns => \@columns, n_plots => scalar(@$rows), stored => $meta->{stored_traits}, overwrite => $perm,
        auto_save => $meta->{auto_save},
        auto_result => -e "$dir/$run_id.autosave.json" ? (try { decode_json(read_file("$dir/$run_id.autosave.json", binmode => ':raw')) }) : undef,
        can_store => ($role eq 'submitter' || $role eq 'curator') ? 1 : 0, can_overwrite => $perm->{allowed},
        ontologies => _trait_dbs(_schema($c)),
    };
}

# stores the chosen columns as phenotypes of the plots (standard phenotype storage)
sub tubar_store : Path('/ajax/polyploid/tubar_store') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $role = $c->user->get_object->get_user_type() // '';
    if ($role ne 'submitter' && $role ne 'curator') { $c->stash->{rest} = { error => 'Saving phenotypes needs a submitter or curator account.' }; return; }
    my $overwrite = $c->req->param('overwrite') ? 1 : 0;
    my $run_id = $c->req->param('run_id');
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta || ($meta->{workflow} // '') ne 'tubar') { $c->stash->{rest} = { error => 'TubAR run not found.' }; return; }
    my $map = try { decode_json($c->req->param('mapping') // '{}') } catch { {} };
    my $pid = _person_id($c);
    $c->tempfiles_subdir('/delete_nd_experiment_ids');
    my $r = CXGN::Polyploid::TubarStore::store(
        bcs_schema => $c->dbic_schema('Bio::Chado::Schema', undef, $pid),
        metadata_schema => $c->dbic_schema('CXGN::Metadata::Schema', undef, $pid),
        phenome_schema => $c->dbic_schema('CXGN::Phenome::Schema', undef, $pid),
        user_id => $pid, file => "$dir/$run_id.phenotypes.csv", mapping => $map, overwrite => $overwrite, run_id => $run_id,
        basepath => $c->config->{basepath},
        temp_file_nd_experiment_id => $c->config->{basepath} . '/' . $c->tempfile(TEMPLATE => 'delete_nd_experiment_ids/fileXXXX'),
        (map { $_ => $c->config->{$_} } qw(dbhost dbname dbuser dbpass composable_validation_check_name allow_repeat_measures)),
    );
    if ($r->{error}) { $c->stash->{rest} = { error => $r->{error} }; return; }
    $meta->{stored_traits} = { %$r };
    delete $meta->{stored_traits}->{success};
    try { write_file("$dir/$run_id.meta.json", { binmode => ':raw' }, _json()->encode($meta)) };
    $c->stash->{rest} = { success => 1, (map { $_ => $r->{$_} } qw(n_values n_plots warnings n_existing existing)) };
}


# a new VCF for dosage calling: archived for the standard genotype loader
# (/ajax/genotype/upload with archived_vcf_file_id), which stores it in a
# genotyping project and protocol; updog then reads it from the protocol
# MAPpoly (HMM, any even ploidy) builds every map; QTLpoly, the default, uses
# its HMM genotype probabilities. polyqtlR's own IBD HMM covers ploidy 2-6.
sub _polyqtlr_ploidy_msg {
    my $ploidy = shift;
    return "polyqtlR computes its IBD probabilities with a hidden Markov model only for ploidy 2, 4 and 6; for ploidy $ploidy use QTLpoly, which works on the MAPpoly HMM genotype probabilities at any even ploidy.";
}

sub archive_vcf : Path('/ajax/polyploid/archive_vcf') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    if (!_can_upload_genotypes($c)) { $c->stash->{rest} = { error => 'Loading genotypes needs a submitter or curator account.' }; return; }
    my $upload = $c->req->upload('file');
    if (!$upload) { $c->stash->{rest} = { error => 'Choose the VCF file.' }; return; }
    my $fname = basename($upload->filename);
    if ($fname !~ /\.vcf$/i) { $c->stash->{rest} = { error => 'Choose an uncompressed .vcf file (the genotype loader reads plain VCF).' }; return; }
    # header: samples and the read-count fields updog needs
    my (%format, @samples, $n_lines);
    if (open(my $F, '<', $upload->tempname)) {
        while (my $l = <$F>) {
            if ($l =~ /^##FORMAT=<ID=([^,>]+)/) { $format{$1} = 1; next; }
            if ($l =~ /^#CHROM/) { chomp $l; my @h = split /\t/, $l; @samples = @h[9 .. $#h]; next; }
            next if $l =~ /^#/;
            last if ++$n_lines >= 1;
        }
        close($F);
    }
    if (!@samples) { $c->stash->{rest} = { error => 'This file has no #CHROM header line with sample columns: is it a VCF?' }; return; }
    my $counts = ($format{AD} || ($format{RA} && $format{AO})) ? 1 : 0;
    my $person = $c->user->get_object;
    my ($file_id) = try {
        CXGN::UploadFile->new({
            tempfile => $upload->tempname, subdirectory => 'genotype_vcf_upload', archive_path => $c->config->{archive_path},
            archive_filename => $fname, timestamp => strftime('%Y-%m-%d_%H:%M:%S', localtime),
            user_id => $person->get_sp_person_id(), user_role => $person->get_user_type(), file_type => 'genotype_data_vcf',
            metadata_schema => $c->dbic_schema('CXGN::Metadata::Schema'),
        })->archive();
    } catch { () };
    if (!$file_id) { $c->stash->{rest} = { error => 'The VCF could not be archived for the loader.' }; return; }
    (my $base = $fname) =~ s/\.vcf$//i;
    $c->stash->{rest} = {
        file_id => $file_id + 0, n_samples => scalar(@samples), has_counts => $counts, format => [ sort keys %format ],
        defaults => {
            project_name => $base, protocol_name => "$base read counts",
            protocol_description => "Read counts of $fname (" . scalar(@samples) . " samples), loaded for allele dosage calling in Tools for polyploids.",
            reference_genome => '', species => '', has_positions => 1,
        },
    };
}


# ---------------------------------------------------------------------------
# Reference linkage maps: suggested for the species of the database
# (catalogue), or uploaded from the template; stored as genetic maps and
# used to group and order the markers of a new MAPpoly map
# ---------------------------------------------------------------------------

sub reference_catalogue : Path('/ajax/polyploid/reference_catalogue') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    my $dbh = _schema($c)->storage->dbh;
    my $species = CXGN::Polyploid::ReferenceMaps->database_species($dbh, $c->config->{preferred_species});
    # only maps of the species (or genus) of this database
    my $entries = [ grep { $_->{match} } @{ CXGN::Polyploid::ReferenceMaps->for_species([ map { $_->{species} } @$species ]) } ];
    my $versions = package_versions($c);
    my %stored = map { (($_->{info} || {})->{catalogue_id} // '') => $_->{map_id} }
                 @{ CXGN::Polyploid::LinkageMap->new({ schema => _schema($c), archive_path => $c->config->{archive_path} })->list({ kind => 'reference' }) };
    foreach my $e (@$entries) {
        my $src = $e->{source};
        $e->{available} = ($src->{type} eq 'mappoly' && !$versions->{mappoly}) ? 0 : 1;
        $e->{source_label} = $src->{type} eq 'mappoly' ? "MAPpoly R package ($src->{object}), no download" : $src->{url};
        $e->{stored_map_id} = $stored{ $e->{id} } if $stored{ $e->{id} };
        delete $e->{source};
    }
    $c->stash->{rest} = { species => $species, entries => $entries, can_save => _can_upload_genotypes($c) ? 1 : 0 };
}

sub map_template : Path('/ajax/polyploid/map_template') Args(0) {
    my ($self, $c) = @_;
    $c->res->content_type('text/csv');
    $c->res->header('Content-Disposition' => 'attachment; filename="linkage_map_template.csv"');
    $c->res->body(join("\n",
        'marker,linkage_group,position_cM,chromosome,position_bp',
        'solcap_snp_c2_51460,1,0.0,chr01,151147',
        'solcap_snp_c2_36608,1,3.2,chr01,251032',
        'chr01_2504114,1,5.9,chr01,2504114',
        'solcap_snp_c1_8018,2,0.0,chr02,212765',
        'solcap_snp_c2_23149,2,1.7,,',
    ) . "\n");
}

# downloads (catalogue) or reads (upload) a map in a background job
sub reference_run : Path('/ajax/polyploid/reference_run') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    if (!_can_upload_genotypes($c)) { $c->stash->{rest} = { error => 'Storing a reference map needs a submitter or curator account.' }; return; }
    my %ref;
    my ($upload, $fname, $ext);
    my $cat_id = $c->req->param('catalogue_id') // '';
    if ($cat_id ne '') {
        my $species = CXGN::Polyploid::ReferenceMaps->database_species(_schema($c)->storage->dbh, $c->config->{preferred_species});
        my ($e) = grep { $_->{id} eq $cat_id && $_->{match} } @{ CXGN::Polyploid::ReferenceMaps->for_species([ map { $_->{species} } @$species ]) };
        if (!$e) { $c->stash->{rest} = { error => 'This reference map is not for a species of this database.' }; return; }
        if ($e->{source}->{type} eq 'mappoly' && !package_versions($c)->{mappoly}) { $c->stash->{rest} = { error => 'MAPpoly is not installed on this server.' }; return; }
        %ref = (%{ $e->{source} }, source => $e->{source}->{type}, catalogue_id => $e->{id},
                map { $_ => $e->{$_} } qw(name ploidy ploidy_label population parents citation doi license markers));
        $ref{species} = $e->{species}->[0];
        $fname = $e->{name};
    } else {
        $upload = $c->req->upload('file');
        if (!$upload) { $c->stash->{rest} = { error => 'Choose the map file (see the template).' }; return; }
        $fname = basename($upload->filename);
        $ext = lc(($fname =~ /\.([A-Za-z0-9]+)$/)[0] // '');
        if (!grep { $_ eq $ext } qw(csv tsv txt xlsx xls zip)) { $c->stash->{rest} = { error => 'Upload a .csv, .tsv, .txt, .xlsx or .zip file.' }; return; }
        my %in = map { $_ => scalar($c->req->param($_)) // '' } qw(name species ploidy population parents citation doi description);
        s/^\s+|\s+$//g for values %in;
        my @need = grep { $in{$_} eq '' } qw(name species ploidy);
        if (@need) { $c->stash->{rest} = { error => 'Give the ' . join(', ', @need) . ' of the map.' }; return; }
        if ($in{ploidy} !~ /^\d+$/ || $in{ploidy} < 2 || $in{ploidy} > 16) { $c->stash->{rest} = { error => 'Set the ploidy (2 to 16).' }; return; }
        %ref = (source => 'file', file_name => $fname, %in, ploidy => $in{ploidy} + 0);
        my %cols = map { $_ => scalar($c->req->param("col_$_")) // '' } qw(marker group cM chrom bp);
        $ref{columns} = { map { $_ => $cols{$_} } grep { $cols{$_} =~ /\S/ } keys %cols };
        $ref{sheet} = $c->req->param('sheet') if ($c->req->param('sheet') // '') =~ /\S/;
    }
    my $dir = _work_dir($c);
    my $run_id = _new_run_id();
    my $base = "$dir/$run_id";
    my $input = '';
    if ($upload) {
        $input = "$base.input.$ext";
        copy($upload->tempname, $input) or do { $c->stash->{rest} = { error => 'The file could not be saved.' }; return; };
    }
    my %params = (workflow => 'refmap', ploidy => ($ref{ploidy} // 0) + 0, input_name => $fname, reference => \%ref,
                  inputs => { source => $ref{source}, species => $ref{species} });
    write_file("$base.params.json", { binmode => ':raw' }, _json()->encode(\%params));
    my $basepath = $c->config->{basepath};
    my $cmd = '( Rscript ' . _shell_quote("$basepath/R/polyploid/reference_map.R") . ' --params=' . _shell_quote("$base.params.json")
        . ($input ? ' --input=' . _shell_quote($input) : '') . ' --out=' . _shell_quote($base)
        . ' ) > ' . _shell_quote("$base.log") . ' 2>&1; echo $? > ' . _shell_quote("$base.exit");
    my $meta = { run_id => $run_id, workflow => 'refmap', name => "Reference linkage map: $fname", sp_person_id => _person_id($c),
                 created => strftime('%Y-%m-%d %H:%M:%S', localtime), params => \%params };
    my $err = _submit($c, $run_id, $cmd, $meta->{name}, $meta);
    if ($err) { $c->stash->{rest} = { error => $err }; return; }
    $c->stash->{rest} = { run_id => $run_id, job_id => $meta->{job_id} };
}

# combines stored maps, and the markers of a protocol, by chromosome position
# in a background job; its result is stored like any reference map
sub combine_run : Path('/ajax/polyploid/combine_run') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    if (!_can_upload_genotypes($c)) { $c->stash->{rest} = { error => 'Storing a combined map needs a submitter or curator account.' }; return; }
    my $stop = sub { $c->stash->{rest} = { error => $_[0] }; return; };
    my %seen;
    my @ids = grep { /^\d+$/ && !$seen{$_}++ } split /,/, ($c->req->param('map_ids') // '');
    my $protocol_id = $c->req->param('protocol_id') // '';
    my $name = $c->req->param('name') // '';
    $name =~ s/^\s+|\s+$//g;
    return $stop->('Give the combined map a name (at most 200 characters).') if $name eq '' || length($name) > 200;
    return $stop->('Choose at least one map.') if !@ids;
    return $stop->('Choose at most 6 maps.') if @ids > 6;
    return $stop->('Choose a second map, or the genotyping protocol with your markers.') if @ids < 2 && $protocol_id !~ /^\d+$/;
    my $schema = _schema($c);
    my $lm = CXGN::Polyploid::LinkageMap->new({ schema => $schema, archive_path => $c->config->{archive_path} });
    my $poly = CXGN::Polyploid->new({ schema => $schema });
    my @maps;
    foreach my $id (@ids) {
        my $m = $lm->get($id) or return $stop->("Map $id was not found.");
        push @maps, $m;
    }
    my %species = map { lc($_) => $_ } grep { $_ } map { $_->{info}->{species} } @maps;
    my $proto;
    if ($protocol_id =~ /^\d+$/) {
        ($proto) = grep { $_->{protocol_id} == $protocol_id } @{ $poly->protocols() };
        return $stop->('The genotyping protocol was not found.') if !$proto;
        $species{ lc $proto->{species} } = $proto->{species} if $proto->{species};
    }
    return $stop->('The maps and the genotypes are of different species: ' . join(', ', sort values %species) . '.') if keys %species > 1;
    my ($ploidy) = grep { $_ } map { $_->{info}->{ploidy} } @maps;

    my $dir = _work_dir($c);
    my $run_id = _new_run_id();
    my $base = "$dir/$run_id";
    my $table = sub {
        my ($file, $cols, $rows) = @_;
        my $csv = Text::CSV->new({ binary => 1, eol => "\n" });
        open(my $F, '>:encoding(UTF-8)', $file) or die "Cannot write $file\n";
        $csv->print($F, $cols);
        $csv->print($F, $_) for @$rows;
        close($F);
    };
    my %combine = (maps => []);
    foreach my $m (@maps) {
        my $file = "$base.in_$m->{map_id}.csv";
        my $rows = $lm->positioned_rows($m->{map_id}, sub { $poly->protocol_markers($_[0]) });
        $table->($file, [qw(group marker cM chrom bp)], [ map { [ @$_{qw(group marker cM chrom bp)} ] } @$rows ]);
        push @{ $combine{maps} }, { map_id => $m->{map_id} + 0, name => $m->{name}, file => $file };
    }
    if ($proto) {
        $combine{genotypes} = "$base.in_genotypes.csv";
        $combine{genotypes_name} = $proto->{name};
        $table->($combine{genotypes}, [qw(marker chrom bp)], [ map { [ @$_{qw(name chrom pos)} ] } @{ $poly->protocol_markers($protocol_id) } ]);
    }
    my %ref = (source => 'combined', name => $name, species => (values %species)[0] // '', ploidy => $ploidy,
               combined_map_ids => [ map { $_->{map_id} + 0 } @maps ],
               combined_from => join('; ', (map { $_->{name} } @maps), $proto ? "markers of $proto->{name}" : ()),
               $proto ? (protocol_id => $proto->{protocol_id} + 0, protocol_name => $proto->{name}, reference_genome => $proto->{reference_genome}) : ());
    my %params = (workflow => 'refmap', ploidy => ($ploidy // 0) + 0, input_name => $name, reference => \%ref, combine => \%combine,
                  inputs => { source => 'combined', species => $ref{species} });
    write_file("$base.params.json", { binmode => ':raw' }, _json()->encode(\%params));
    my $cmd = '( Rscript ' . _shell_quote($c->config->{basepath} . '/R/polyploid/combine_maps.R') . ' --params=' . _shell_quote("$base.params.json")
        . ' --out=' . _shell_quote($base) . ' ) > ' . _shell_quote("$base.log") . ' 2>&1; echo $? > ' . _shell_quote("$base.exit");
    my $meta = { run_id => $run_id, workflow => 'refmap', name => "Combined linkage map: $name", sp_person_id => _person_id($c),
                 created => strftime('%Y-%m-%d %H:%M:%S', localtime), params => \%params };
    my $err = _submit($c, $run_id, $cmd, $meta->{name}, $meta);
    return $stop->($err) if $err;
    $c->stash->{rest} = { run_id => $run_id, job_id => $meta->{job_id} };
}

sub save_reference_map : Path('/ajax/polyploid/save_reference_map') Args(0) {
    my ($self, $c) = @_;
    return if !_require_login($c);
    if (!_can_upload_genotypes($c)) { $c->stash->{rest} = { error => 'Storing a reference map needs a submitter or curator account.' }; return; }
    my $run_id = $c->req->param('run_id');
    my ($meta, $dir) = _run($c, $run_id);
    if (!$meta || ($meta->{workflow} // '') ne 'refmap') { $c->stash->{rest} = { error => 'Reference map run not found.' }; return; }
    my $schema = _schema($c);
    my $lm = CXGN::Polyploid::LinkageMap->new({ schema => $schema, archive_path => $c->config->{archive_path} });
    if ($meta->{saved_map_id} && (my $m = $lm->get($meta->{saved_map_id}))) {
        $c->stash->{rest} = { map_id => $m->{map_id}, name => $m->{name}, already => 1 };
        return;
    }
    my $base = "$dir/$run_id";
    my $res = try { decode_json(read_file("$base.results.json", binmode => ':raw')) } catch { {} };
    if (($res->{status} // '') ne 'ok' || !-e "$base.map.csv") { $c->stash->{rest} = { error => 'This run has no finished map to store.' }; return; }
    my $name = $c->req->param('name') // '';
    $name =~ s/^\s+|\s+$//g;
    if ($name eq '' || length($name) > 200) { $c->stash->{rest} = { error => 'Give the map a name (at most 200 characters).' }; return; }
    my $person = $c->user->get_object;
    my $stored = try {
        $lm->store_reference({
            csv => "$base.map.csv", reference => $meta->{params}->{reference}, results => $res, run_id => $run_id, created => $meta->{created},
            name => $name, description => scalar($c->req->param('description')), person_id => $person->get_sp_person_id(), person_role => $person->get_user_type(),
            metadata_schema => $c->dbic_schema('CXGN::Metadata::Schema'),
        });
    } catch {
        $c->stash->{rest} = { error => "The map could not be stored: $_" };
        undef;
    };
    return if !$stored;
    $meta->{saved_map_id} = $stored->{map_id} + 0;
    try { write_file("$dir/$run_id.meta.json", { binmode => ':raw' }, _json()->encode($meta)) };
    $c->stash->{rest} = { %$stored, name => $name };
}

1;
