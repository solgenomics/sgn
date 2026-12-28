package CXGN::Genotype::ParallelVCF;

=head1 NAME

CXGN::Genotype::ParallelVCF - fast path for CXGN::Genotype::Search::get_cached_file_VCF

=head1 SYNOPSIS

  my $result = CXGN::Genotype::ParallelVCF->write_vcf(
      search   => $genotype_search,   # a CXGN::Genotype::Search
      out_file => $path,
      workers  => 4,                  # 1 = in-process, no fork
      tmp_dir  => $dir,               # scratch space for per-unit files
  );
  if ($result->{unsupported}) { ... use the standard code path ... }

=head1 DESCRIPTION

Writes the same VCF text as get_cached_file_VCF (byte for byte, apart from the
##fileDate line and the order of the ##SynonymsOfAccessions entries, which is random in
both), much faster and with much less memory for protocols with many markers:

=over

=item * Marker metadata is streamed once from nd_protocolprop (vcf_map_details_markers)
with COPY into flat arrays and sorted with packed keys, instead of being decoded into a
Perl hash per marker.

=item * Postgres expands the genotype jsonb (jsonb_each) and builds each VCF cell
(coalesce(GT,'./.'):AD:DP:...), streamed with COPY TO STDOUT, so Perl handles one string
per marker and sample.

=item * Work is split into units of (group of genotypeprop ranks, chunk of samples), using the
chromosome -> rank map stored in vcf_map_details; small ranks (e.g. thousands of contigs)
are bundled so a unit holds a fair share of the markers. With workers > 1 the units run in forked
processes, each with its own database connection (cloned from the search's handle). Each
unit writes marker-per-row text, so no transpose step is needed.

=back

Sample order and names come from CXGN::Genotype::Search::init_genotype_iterator (run on a
copy of the search that does not load protocolprop marker data), header lines from
CXGN::Genotype::Protocol.

Chromosome, position and marker-name filters restrict the marker list the same way
CXGN::Genotype::Protocol->markers does.

Read-only: only SELECT and COPY (SELECT ...) TO STDOUT statements are run, in read-only
transactions in the workers.

write_vcf returns { unsupported => $reason } without writing a usable file when the
request is something it cannot reproduce exactly (several protocols, old protocols without marker metadata, markers of one rank with
different FORMATs, several genotypeprop rows per sample and rank, a first cell without GT,
...). It dies on errors. In both cases the caller should use the standard code path.

=cut

use strict;
use warnings;

use DBI;
use JSON::XS;
use POSIX ();
use DateTime;
use File::Temp;
use File::Spec;
use Time::HiRes qw(time);
use Parallel::ForkManager;
use CXGN::Genotype::Protocol;
use CXGN::Stock::StockLookup;
use SGN::Model::Cvterm;

my @FIXED_KEYS = qw(chrom pos ref alt qual filter info);

sub write_vcf {
    my ($class, %args) = @_;
    my $search = $args{search} or die "search required\n";
    my $out_file = $args{out_file} or die "out_file required\n";
    my $workers = $args{workers} || 1;
    my $t_start = time;

    # ---- cheap eligibility checks ----
    my $protocol_ids = $search->protocol_id_list || [];
    return { unsupported => 'more or less than one protocol' } if @$protocol_ids != 1;
    my $protocol_id = $protocol_ids->[0];
    return { unsupported => 'protocol id is not an integer' } if !defined $protocol_id || $protocol_id !~ /^\d+$/;
    my $start_position = $search->start_position;
    my $end_position = $search->end_position;
    for ($start_position, $end_position) {
        return { unsupported => 'position filter is not an integer' } if defined $_ && $_ !~ /^-?\d+$/;
    }
    return { unsupported => 'marker search filter' } if ($search->marker_search_hash_list && @{$search->marker_search_hash_list})
        || ($search->marker_score_search_hash_list && @{$search->marker_score_search_hash_list});

    my $schema = $search->bcs_schema;
    my $dbh = $schema->storage->dbh;
    my %gt_selected = map { $_ => 1 } @{$search->genotypeprop_hash_select || []};
    my %marker_selected = map { $_ => 1 } @{$search->protocolprop_marker_hash_select || []};

    # Marker filters, as CXGN::Genotype::Protocol->markers (used by get_cached_file_VCF)
    # applies them to vcf_map_details_markers
    my $marker_filter_sql = '';
    if ($search->chromosome_list && @{$search->chromosome_list}) {
        $marker_filter_sql .= " AND (s.value->>'chrom')::text IN (" . join(', ', map { $dbh->quote($_) } @{$search->chromosome_list}) . ")";
    }
    $marker_filter_sql .= " AND (s.value->>'pos')::int >= $start_position" if defined $start_position;
    $marker_filter_sql .= " AND (s.value->>'pos')::int <= $end_position" if defined $end_position;
    if ($search->marker_name_list && @{$search->marker_name_list}) {
        $marker_filter_sql .= " AND (s.value->>'name')::text IN (" . join(', ', map { $dbh->quote($_) } @{$search->marker_name_list}) . ")";
    }

    # ---- samples: init_genotype_iterator on a copy that loads no protocolprop marker data ----
    my %clone_args;
    for my $attr ($search->meta->get_all_attributes) {
        next if !defined $attr->init_arg || $attr->name =~ /^_/ || !$attr->has_value($search);
        $clone_args{$attr->init_arg} = $attr->get_value($search);
    }
    my $sample_search = ref($search)->new({ %clone_args, protocolprop_top_key_select => [], protocolprop_marker_hash_select => [] });
    $sample_search->init_genotype_iterator();
    my @samples = @{$sample_search->_genotypeprop_infos || []};
    return { unsupported => 'no samples' } if !@samples;
    return { unsupported => 'samples from more than one protocol' } if grep { $_->{analysisMethodDbId} != $protocol_id } @samples;
    my @genotype_ids = map { int $_->{genotypeDbId} } @samples;
    my %seen_gid;
    return { unsupported => 'duplicate genotype ids' } if grep { $seen_gid{$_}++ } @genotype_ids;

    # ---- chromosome -> genotypeprop rank ----
    my $map_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'vcf_map_details', 'protocol_property')->cvterm_id();
    my $markers_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'vcf_map_details_markers', 'protocol_property')->cvterm_id();
    my $vcf_cvterm_id = SGN::Model::Cvterm->get_cvterm_row($schema, 'vcf_snp_genotyping', 'genotype_property')->cvterm_id();
    my ($chrom_json) = $dbh->selectrow_array("SELECT value->'chromosomes' FROM nd_protocolprop WHERE nd_protocol_id = ? AND type_id = ?", undef, $protocol_id, $map_cvterm_id);
    return { unsupported => 'no vcf_map_details.chromosomes' } if !$chrom_json;
    my $chrom_map = decode_json($chrom_json);
    return { unsupported => 'vcf_map_details.chromosomes is not an object' } if ref $chrom_map ne 'HASH';
    my %rank_of_chrom;
    for my $c (keys %$chrom_map) {
        my $r = ref $chrom_map->{$c} eq 'HASH' ? $chrom_map->{$c}->{rank} : undef;
        return { unsupported => "chromosome $c has no integer rank" } if !defined $r || $r !~ /^\d+$/;
        $rank_of_chrom{$c} = $r;
    }

    # get_next_genotype_info lets a later genotypeprop row overwrite an earlier one
    my $gid_list = join ',', @genotype_ids;
    my ($dups) = $dbh->selectrow_array("SELECT count(*) FROM (SELECT 1 FROM genotypeprop WHERE type_id = ? AND genotype_id IN ($gid_list) GROUP BY genotype_id, rank HAVING count(*) > 1) x", undef, $vcf_cvterm_id);
    return { unsupported => "$dups sample/rank pairs with more than one genotypeprop row" } if $dups;

    # ---- marker metadata: one COPY over vcf_map_details_markers ----
    my (@m_name, @m_chrom, @m_pos, @m_fixed, @m_fmt, %fmt_id, @fmt_string);
    my $unsupported;
    {
        $dbh->do("COPY (SELECT s.key, s.value->>'name', s.value->>'format', " . join(', ', map { "s.value->>'$_'" } @FIXED_KEYS)
            . " FROM nd_protocolprop, jsonb_each(nd_protocolprop.value) s WHERE nd_protocol_id = " . int($protocol_id) . " AND type_id = $markers_cvterm_id$marker_filter_sql) TO STDOUT");
        my $line;
        no warnings 'uninitialized';
        # read the whole COPY even after a problem, so the connection stays usable
        while ($dbh->pg_getcopydata($line) >= 0) {
            next if $unsupported;
            chop $line;
            my ($key, $name, $format, @v) = map { _copy_field($_) } split /\t/, $line, -1;
            if (!defined $name || $name ne $key) { $unsupported = "marker key '$key' differs from its name"; next }
            if (!$format) { $unsupported = "marker $name has no FORMAT"; next }
            my %f;
            @f{@FIXED_KEYS} = @v;
            push @m_name, $name;
            push @m_chrom, $f{chrom};   # sort and rank use the stored value
            push @m_pos, $f{pos};
            # columns as get_cached_file_VCF prints them (selected keys only, CHROM / POS fallbacks)
            my %p = map { $_ => ($marker_selected{$_} ? $f{$_} : undef) } @FIXED_KEYS;
            ($p{chrom}) = split /\_/, $name if !$p{chrom};
            if ($p{pos} eq "") {
                (undef, $p{pos}) = split /\_/, $name;
                $p{pos} = 0 if !$p{pos};
            } elsif ($p{pos} eq ".") {
                $p{pos} = 0;
            }
            # transpose_matrix.pl joins a line plainly only once its text has a word character
            if ($p{chrom} !~ /[\w.]/) { $unsupported = "marker $name: CHROM without a word character"; next }
            my $fid = $fmt_id{$format} //= do { push @fmt_string, $format; $#fmt_string };
            push @m_fmt, $fid;
            push @m_fixed, join("\t", $p{chrom}, $p{pos}, $name, $p{ref}, $p{alt}, $p{qual}, $p{filter}, $p{info}, '');
        }
    }
    return { unsupported => $unsupported } if $unsupported;
    if (!@m_name) {
        # get_cached_file_VCF then takes markers from the genotype data (old protocols), or
        # nothing matched the filters
        return { unsupported => $marker_filter_sql ? 'no markers match the filters' : 'no marker metadata (old protocol)' };
    }

    # FORMAT column and cell keys per distinct format (FORMAT row logic of get_cached_file_VCF)
    my (@fmt_out, @fmt_keys);
    for my $fid (0 .. $#fmt_string) {
        my @format_array = split ':', $fmt_string[$fid];
        if (@format_array > 1) {
            my %fc = map { $_ => 1 } @format_array;
            push @format_array, 'NT' if !$fc{NT};
            push @format_array, 'DS' if !$fc{DS};
        }
        $fmt_out[$fid] = join ':', @format_array;
        $fmt_keys[$fid] = [grep { $_ ne 'GT' } @format_array];
    }

    # Sort as get_cached_file_VCF (chrom cmp, pos <=>, name cmp) with packed keys and the
    # built-in string sort; a big-endian double sorts bytewise for pos >= 0.
    {
        no warnings qw(uninitialized numeric);
        my @keys;
        for my $i (0 .. $#m_name) {
            my $p = 0 + $m_pos[$i];
            return { unsupported => "marker $m_name[$i]: negative or non-finite POS" } if !($p >= 0) || $p == 9**9**9;
            push @keys, $m_chrom[$i] . "\0" . pack('d>', $p) . $m_name[$i] . "\0" . pack('N', $i);
        }
        my @order = map { unpack('N', substr($_, -4)) } sort @keys;
        @keys = ();
        @m_fixed = map { $m_fixed[$_] . $fmt_out[$m_fmt[$_]] } @order;
        @m_name  = @m_name[@order];
        @m_chrom = @m_chrom[@order];
        @m_fmt   = @m_fmt[@order];
        @m_pos = ();
    }

    # markers per rank
    my (%markers_of_rank, @rank_of_marker, %gi_of_name);
    for my $gi (0 .. $#m_name) {
        my $c = $m_chrom[$gi];
        my $r = defined $c ? $rank_of_chrom{$c} : undef;
        return { unsupported => "marker $m_name[$gi]: chromosome without a rank" } if !defined $r;
        push @{$markers_of_rank{$r}}, $gi;
        $rank_of_marker[$gi] = $r;
        $gi_of_name{$m_name[$gi]} = $gi;
    }
    @m_chrom = ();

    # one SQL cell expression per rank
    my %cell_sql;
    for my $r (keys %markers_of_rank) {
        my %f = map { $m_fmt[$_] => 1 } @{$markers_of_rank{$r}};
        return { unsupported => "rank $r has markers with different FORMATs" } if keys %f > 1;
        my @parts = ($gt_selected{GT} ? "coalesce(e.value->>'GT', './.')" : "'./.'");
        push @parts, $gt_selected{$_} ? "coalesce(e.value->>" . $dbh->quote($_) . ", '')" : "''" for @{$fmt_keys[$m_fmt[$markers_of_rank{$r}->[0]]]};
        $cell_sql{$r} = join(" || ':' || ", @parts);
    }

    # ---- rank groups: big ranks alone, small ranks bundled (some protocols store each of
    # ~17,000 contigs in its own rank), each group about 1/(4 x workers) of the markers.
    # A group's ranks share one cell expression and are read with one query per sample. ----
    my $n_markers = scalar @m_name;
    my $target = POSIX::ceil($n_markers / (4 * $workers));
    my (@groups, %group_of_rank, %open_group);
    for my $r (sort { @{$markers_of_rank{$b}} <=> @{$markers_of_rank{$a}} || $a <=> $b } keys %markers_of_rank) {
        my $g = $open_group{$cell_sql{$r}};
        if (!defined $g) {
            push @groups, { ranks => [], n => 0, cell_sql => $cell_sql{$r} };
            $g = $open_group{$cell_sql{$r}} = $#groups;
        }
        push @{$groups[$g]{ranks}}, $r;
        $groups[$g]{n} += @{$markers_of_rank{$r}};
        $group_of_rank{$r} = $g;
        delete $open_group{$cell_sql{$r}} if $groups[$g]{n} >= $target;
    }
    %markers_of_rank = ();
    # markers of each group in output order, and each marker's index within its group
    my (@local_index, @group_of_marker);
    for my $gi (0 .. $#m_name) {
        my $g = $group_of_marker[$gi] = $group_of_rank{$rank_of_marker[$gi]};
        $local_index[$gi] = push(@{$groups[$g]{markers}}, $gi) - 1;
    }
    my $t_metadata = time - $t_start;

    # ---- work units: rank group x balanced sample chunk ----
    my $n_samples = scalar @samples;
    my $chunks = POSIX::ceil($workers / scalar(@groups));
    $chunks = $n_samples if $chunks > $n_samples;
    my @units;
    for my $g (0 .. $#groups) {
        for my $c (0 .. $chunks - 1) {
            push @units, { group => $g, chunk => $c, ident => "g${g}_c$c",
                from => int($c * $n_samples / $chunks), to => int(($c + 1) * $n_samples / $chunks) - 1 };
        }
    }

    my $tmp = File::Temp->newdir('parallel_vcf_XXXXX', DIR => $args{tmp_dir} || File::Spec->tmpdir, CLEANUP => 1);
    my $tmpdir = "$tmp";
    my %ctx = (
        dbh => $dbh, tmpdir => $tmpdir, vcf_cvterm_id => $vcf_cvterm_id, genotype_ids => \@genotype_ids,
        groups => \@groups, rank_of_marker => \@rank_of_marker, local_index => \@local_index,
        gi_of_name => \%gi_of_name, fmt_keys => \@fmt_keys, m_fmt => \@m_fmt,
    );

    # ---- run the units ----
    my $t0 = time;
    my %res;
    if ($workers <= 1) {
        for my $u (@units) { $res{$u->{ident}} = _run_unit(\%ctx, $u) }
    } else {
        local $SIG{CHLD} = 'DEFAULT';   # Parallel::ForkManager needs waitpid exit codes
        my @failures;
        my $pm = Parallel::ForkManager->new($workers);
        # Children leave with POSIX::_exit, so nothing inherited (the web process's database
        # handles, buffered output, the copied metadata) is torn down or flushed by them;
        # results come back through a JSON file.
        $pm->run_on_finish(sub {
            my ($pid, $exit, $ident, $signal) = @_;
            my $data = eval { local $/; open my $R, '<', "$tmpdir/$ident.res" or die "no result file\n"; decode_json(<$R>) };
            if ($exit || $signal || !$data || $data->{error}) {
                push @failures, "unit $ident (exit $exit, signal $signal): " . ($data && $data->{error} ? $data->{error} : $@ || 'no result');
            } else {
                $res{$ident} = $data;
            }
        });
        for my $u (@units) {
            last if @failures;
            $pm->start($u->{ident}) and next;
            my $data = eval { _run_unit(\%ctx, $u) } || { error => ($@ || 'unknown error') };
            if (open my $R, '>', "$tmpdir/$u->{ident}.res") {
                print $R encode_json($data);
                close $R;
            }
            POSIX::_exit($data->{error} ? 1 : 0);
        }
        $pm->wait_all_children;
        die join("\n", @failures) . "\n" if @failures;
    }
    my $t_units = time - $t0;
    for (values %res) {
        return { unsupported => "genotype data of marker $_->{misplaced} is not in the rank of its chromosome" } if $_->{misplaced};
    }

    # get_cached_file_VCF leaves out './.' for cells before the first GT it sees
    return { unsupported => 'first sample has no GT for the first marker' } if !$res{"g$group_of_marker[0]_c0"}->{first_cell_has_gt};

    # ---- assemble: header, then fixed columns + each chunk's line for the marker's group ----
    $t0 = time;
    my $protocol = CXGN::Genotype::Protocol->new({ bcs_schema => $schema, nd_protocol_id => $protocol_id });
    my @header_lines = @{$protocol->header_information_lines || []};
    my $time = DateTime->now();
    push @header_lines, "##source=FILE GENERATED BY BREEDBASE";
    push @header_lines, "##fileDate=" . $time->ymd() . "_" . $time->hms();
    push @header_lines, "##Genotyping protocol id(s)=$protocol_id";
    push @header_lines, "##Genotyping protocol name(s)=" . $protocol->protocol_name();
    my %unique_germplasm = map { $_->{germplasmDbId} => 1 } @samples;
    my $synonym_hash = CXGN::Stock::StockLookup->new({ schema => $schema })->get_stock_synonyms('stock_id', 'accession', [keys %unique_germplasm]);
    my $synonym_string = "##SynonymsOfAccessions=\"";
    while (my ($uniquename, $synonym_list) = each %$synonym_hash) {
        if (@$synonym_list > 0) {
            $synonym_string .= " " if length($synonym_string) >= 1;
            $synonym_string .= $uniquename . "=(" . join(", ", @$synonym_list) . ")";
        }
    }
    push @header_lines, $synonym_string . "\"";

    open my $OUT, '>', $out_file or die "$out_file: $!\n";
    print $OUT join("\n", @header_lines), "\n";
    my @col0 = ('#CHROM', 'POS', 'ID', 'REF', 'ALT', 'QUAL', 'FILTER', 'INFO', 'FORMAT');
    push @col0, map { $search->return_only_first_genotypeprop_for_stock ? $_->{germplasmName} : $_->{germplasmName} . "|" . $_->{markerProfileDbId} } @samples;
    my $line0 = _transpose_join(\@col0);
    $line0 =~ s/[\f\n\r]*$//g;
    print $OUT $line0, "\n";

    my %fh;
    for my $u (@units) {
        open $fh{$u->{group}}[$u->{chunk}], '<', "$tmpdir/$u->{ident}.part" or die "$u->{ident}.part: $!\n";
    }
    for my $gi (0 .. $#m_fixed) {
        my $line = $m_fixed[$gi];
        for my $F (@{$fh{$group_of_marker[$gi]}}) {
            my $l = readline($F);
            die "short part file for group $group_of_marker[$gi]\n" if !defined $l;
            chomp $l;
            $line .= $l;
        }
        print $OUT $line, "\n";
    }
    for my $g (keys %fh) { for my $F (@{$fh{$g}}) { die "extra lines in group $g part file\n" if defined readline($F); close $F } }
    close $OUT or die "$out_file: $!\n";

    my $max_rss = 0;
    for (values %res) { $max_rss = $_->{max_rss_kb} if $_->{max_rss_kb} > $max_rss }
    return {
        ok => 1, samples => $n_samples, markers => scalar(@m_name), ranks => scalar(keys %group_of_rank), groups => scalar(@groups), units => scalar(@units), workers => $workers,
        time_metadata => $t_metadata, time_units => $t_units, time_assemble => time - $t0, time_total => time - $t_start,
        max_unit_rss_kb => $max_rss,
    };
}

# One work unit: every marker of one rank group for a chunk of samples. One COPY per
# sample (covering all ranks of the group), so each sample's cells are appended to the
# marker lines in sample order.
sub _run_unit {
    my ($ctx, $u) = @_;
    my $group = $ctx->{groups}->[$u->{group}];
    my $marker_gis = $group->{markers};
    my $rank_list = join ',', map { int } @{$group->{ranks}};
    my $gi_of_name = $ctx->{gi_of_name};
    my $rank_of_marker = $ctx->{rank_of_marker};
    my $local_index = $ctx->{local_index};
    my $empty = join ':', './.', ('') x @{$ctx->{fmt_keys}->[$ctx->{m_fmt}->[$marker_gis->[0]]]};
    my @rows = ('') x @$marker_gis;
    my ($first_cell_has_gt, $misplaced) = (0, undef);

    my $cdbh = $ctx->{dbh}->clone({ AutoCommit => 0, RaiseError => 1, PrintError => 0 });
    $cdbh->do("SET TRANSACTION READ ONLY");
    for my $sidx ($u->{from} .. $u->{to}) {
        my $want_gt_flag = ($sidx == 0 && $marker_gis->[0] == 0);
        $cdbh->do("COPY (SELECT g.rank, e.key, $group->{cell_sql}" . ($want_gt_flag ? ", (e.value ? 'GT')::int" : '')
            . " FROM genotypeprop g, jsonb_each(g.value) e WHERE g.genotype_id = $ctx->{genotype_ids}->[$sidx] AND g.type_id = $ctx->{vcf_cvterm_id}"
            . " AND g.rank IN ($rank_list) AND e.key <> 'CHROM') TO STDOUT");
        my @cur;
        my $line;
        while ($cdbh->pg_getcopydata($line) >= 0) {
            chop $line;
            $line =~ s/\\(.)/$1 eq 't' ? "\t" : $1 eq 'n' ? "\n" : $1 eq 'r' ? "\r" : $1/ge if index($line, '\\') >= 0;
            my $t1 = index($line, "\t");
            my $t2 = index($line, "\t", $t1 + 1);
            my $key = substr($line, $t1 + 1, $t2 - $t1 - 1);
            my $gi = $gi_of_name->{$key};
            next if !defined $gi;   # not in the protocol's marker list: ignored, as get_cached_file_VCF does
            if ($rank_of_marker->[$gi] != substr($line, 0, $t1)) { $misplaced //= $key; next }
            my $li = $local_index->[$gi];
            if ($want_gt_flag) {
                my ($cell, $flag) = split /\t/, substr($line, $t2 + 1);
                $first_cell_has_gt = 0 + $flag if $li == 0;
                $cur[$li] = $cell;
            } else {
                $cur[$li] = substr($line, $t2 + 1);
            }
        }
        $rows[$_] .= "\t" . ($cur[$_] // $empty) for 0 .. $#rows;
    }
    $cdbh->rollback;
    $cdbh->disconnect;

    open my $P, '>', "$ctx->{tmpdir}/$u->{ident}.part" or die "$u->{ident}.part: $!\n";
    print $P $_, "\n" for @rows;
    close $P or die "$u->{ident}.part: $!\n";
    return { first_cell_has_gt => $first_cell_has_gt, misplaced => $misplaced, max_rss_kb => _max_rss_kb() };
}

# A COPY text-format field: \N is NULL, backslash escapes otherwise.
# Always returns exactly one value (undef for NULL): it is called in list context, where a
# bare return would drop the field and shift the columns after it.
sub _copy_field {
    my ($f) = @_;
    if ($f eq '\N') {
        $f = undef;
    } elsif (index($f, '\\') >= 0) {
        $f =~ s/\\(.)/$1 eq 't' ? "\t" : $1 eq 'n' ? "\n" : $1 eq 'r' ? "\r" : $1/ge;
    }
    return $f;
}

# Joins tokens the way bin/transpose_matrix.pl builds an output line: a token is appended
# with a tab only if the text so far contains a word character or '.', otherwise it
# replaces the text so far.
sub _transpose_join {
    my ($tokens) = @_;
    my $s;
    my $i = 0;
    no warnings 'uninitialized';
    for (; $i < @$tokens; $i++) {
        last if defined $s && $s =~ /[\w.]/;
        $s = $tokens->[$i];
    }
    return join("\t", $s, @{$tokens}[$i .. $#$tokens]) if $i < @$tokens;
    return $s // '';
}

sub _max_rss_kb {
    open my $S, '<', "/proc/$$/status" or return 0;
    while (my $l = <$S>) { return $1 if $l =~ /^VmHWM:\s+(\d+)/ }
    return 0;
}

1;
