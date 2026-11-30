package CXGN::Satellite::Image;

=head1 NAME

CXGN::Satellite::Image - images of a field that the server makes: CBERS-4A (INPE) and Planet orders

=head1 SYNOPSIS

  my $img = CXGN::Satellite::Image->new({ sat => $sat, cache_dir => $dir, lib_dir => "$basepath/lib", script => "$basepath/bin/satellite_image.pl" });
  my $spec = $img->spec({ source => 'cbers4a', kind => 'l4', items => [ ... ], epsg => 32723, left => ..., top => ..., size => 1000, lon => ..., lat => ... });
  my $st = $img->status($spec, { order => 0 });   # { png, res } / { pending, message } / { not_ordered, km2 } / { outside } / { error }

=head1 DESCRIPTION

The free Sentinel-2 and Landsat images are read by the browser. These are
not (no CORS, BigTIFF or strip TIFFs, or a paid key), so the server makes a
PNG of the square in the scene's UTM grid, in the background
(bin/satellite_image.pl) and keeps it (cache_dir/<source>/<key>.png); the page
asks again until it is there.

Kinds:

  cbers4a fused   CBERS-4A WPM fused by INPE, 2 m colour (BigTIFF COG)
  cbers4a l4      CBERS-4A WPM L4 (map corrected), 8 m colour from bands 3 2 1 (~25 s)
  cbers4a l4_2m   the same pan-sharpened with the 2 m band 0 (~2 min)
  planet  visual  PlanetScope ortho_visual, 3 m, ordered from Planet (clipped)
  skysat  visual  SkySat Collect ortho_visual, 0.5 m, ordered from Planet (clipped)

A Planet image is only ordered when the user asks (status with order => 1),
after checking that the key may download it; the order id is kept, so a
restarted worker follows the same order instead of ordering again. A CBERS
date lists the scenes that may hold the square: the first that has data at
its centre is used.

=head1 AUTHOR

Chris Simoes

=cut

use Moose;
use JSON;
use Try::Tiny;
use Digest::MD5 qw(md5_hex);
use File::Path qw(make_path);
use File::Slurp qw(read_file write_file);
use HTTP::Request;
use POSIX ();
use CXGN::Satellite;

has 'sat' => (isa => 'CXGN::Satellite', is => 'rw', required => 1);
has 'cache_dir' => (isa => 'Str', is => 'rw', required => 1);
has 'lib_dir' => (isa => 'Maybe[Str]', is => 'rw');
has 'script' => (isa => 'Maybe[Str]', is => 'rw');
has 'planet_orders_url' => (isa => 'Str', is => 'rw', default => 'https://api.planet.com/compute/ops/orders/v2');
has 'order_wait' => (isa => 'Int', is => 'rw', default => 45 * 60);    # seconds a worker follows a Planet order

my %KINDS = (cbers4a => [ 'fused', 'l4', 'l4_2m' ], planet => [ 'visual' ], skysat => [ 'visual' ]);
my %NATIVE = (fused => 2, l4 => 8, l4_2m => 2, planet => 3, skysat => 0.5);
my %ITEM_TYPE = (planet => 'PSScene', skysat => 'SkySatCollect');
my $STALE = 600;    # seconds an error is remembered (then the image may be asked again)

sub _num { my $v = shift; return defined $v && $v =~ /^-?\d+(\.\d+)?([eE][-+]?\d+)?$/ }

=head2 spec

Checks the request: { source, kind, items, epsg, left, top, size, lon, lat }
-> the spec (with res, key, km2) or { error }.

=cut

sub spec {
    my ($self, $a) = @_;
    my $src = $a->{source} // '';
    my $kinds = $KINDS{$src} or return { error => 'Unknown satellite.' };
    my $kind = $a->{kind} // $kinds->[0];
    return { error => 'Unknown image kind.' } if !grep { $_ eq $kind } @$kinds;
    my @items = @{ $a->{items} || [] };
    return { error => 'No scene given.' } if !@items || @items > 4;
    my $sat = $self->sat;
    foreach my $id (@items) {
        my $ok = $kind eq 'fused' ? $sat->_cbers_href($id) : $kind =~ /^l4/ ? CXGN::Satellite::cbers_l4_id($id) : $id =~ /^[A-Za-z0-9_]{8,80}$/;
        return { error => 'Unexpected scene id.' } if !$ok;
    }
    my ($epsg, $size) = ($a->{epsg} // '', $a->{size} // '');
    return { error => 'Unexpected projection.' } if $epsg !~ /^32[67]\d\d$/ || $epsg % 100 < 1 || $epsg % 100 > 60;
    return { error => 'The square must be 20 m to 10 km.' } if !_num($size) || $size < 20 || $size > 10000;
    foreach my $k (qw(left top lon lat)) { return { error => "Invalid $k." } if !_num($a->{$k}) }
    return { error => 'Invalid centre.' } if abs($a->{lon}) > 180 || abs($a->{lat}) > 90;
    my $native = $NATIVE{ $src eq 'cbers4a' ? $kind : $src };
    my $maxpx = $src eq 'skysat' ? 2000 : 1000;
    my $res = $size / $native > $maxpx ? $size / $maxpx : $native;
    my $spec = { source => $src, kind => $kind, items => \@items, epsg => $epsg + 0, size => $size + 0, res => $res + 0,
                 left => sprintf('%.1f', $a->{left}) + 0, top => sprintf('%.1f', $a->{top}) + 0,
                 lon => sprintf('%.6f', $a->{lon}) + 0, lat => sprintf('%.6f', $a->{lat}) + 0 };
    $spec->{key} = md5_hex(join '|', @$spec{qw(source kind epsg left top size)}, @items);
    $spec->{km2} = sprintf('%.2f', ($size / 1000) ** 2) + 0;
    return $spec;
}

sub _path {
    my ($self, $spec, $ext) = @_;
    my $dir = $self->cache_dir . "/$spec->{source}";
    make_path($dir) if !-d $dir;
    return "$dir/$spec->{key}.$ext";
}

sub _read_json { my $f = shift; return -e $f ? try { decode_json(read_file($f)) } : undef }

=head2 status

Args: spec, { order => 1 to order a Planet image }. The image if made, else
starts (or keeps following) its making: { png, res } / { pending, message } /
{ not_ordered, km2, orderable } / { outside } / { error }.

=cut

sub status {
    my ($self, $spec, $opt) = @_;
    my $png = $self->_path($spec, 'png');
    return { png => $png, res => $spec->{res} } if -s $png;
    return { outside => 1 } if -e $self->_path($spec, 'outside');
    my $err = $self->_path($spec, 'err');
    if (-e $err) {
        return { error => scalar read_file($err) } if time() - (stat $err)[9] < $STALE && !($opt->{order} && -e $self->_path($spec, 'order'));
        unlink $err;
    }
    my $job = _read_json($self->_path($spec, 'job'));
    if ($job) {
        return { pending => 1, message => $job->{message} // 'Working…', ordered => $job->{ordered} ? 1 : 0 }
            if ($job->{pid} && kill(0, $job->{pid})) || time() - ($job->{started} // 0) < 60;
        unlink $self->_path($spec, 'job');    # the worker died: start again (a Planet order is followed, not made again)
    }
    my $paid = $spec->{source} ne 'cbers4a';
    if ($paid && !$opt->{order} && !-e $self->_path($spec, 'order')) {
        return { not_ordered => 1, km2 => $spec->{km2} };
    }
    return $self->start($spec, $opt);
}

=head2 start

Starts the background worker (bin/satellite_image.pl <spec file>). The
Planet key goes in its environment, never in a file.

=cut

sub start {
    my ($self, $spec, $opt) = @_;
    return { error => 'The image worker is not set up.' } if !$self->script || !-e $self->script;
    my $file = $self->_path($spec, 'spec.json');
    write_file($file, encode_json({ %$spec, order => ($opt->{order} ? 1 : 0) }));
    write_file($self->_path($spec, 'job'), encode_json({ started => time(), message => 'Starting…' }));
    my $pid = fork();
    return { error => "Cannot start the image worker: $!" } if !defined $pid;
    if (!$pid) {
        POSIX::setsid();
        open STDIN, '<', '/dev/null';
        open STDOUT, '>', '/dev/null';
        open STDERR, '>>', $self->cache_dir . '/image_worker.log';
        local $ENV{SATELLITE_PLANET_KEY} = $self->sat->planet_api_key // '';
        exec('perl', ($self->lib_dir ? ('-I' . $self->lib_dir) : ()), $self->script, $file, $self->cache_dir) or POSIX::_exit(1);
    }
    return { pending => 1, message => 'Starting…' };
}

# --- the worker -------------------------------------------------------------

sub _job {
    my ($self, $spec, %set) = @_;
    my $f = $self->_path($spec, 'job');
    my $job = _read_json($f) || {};
    write_file($f, encode_json({ %$job, pid => $$, %set }));
}

sub _fail {
    my ($self, $spec, $msg) = @_;
    $msg =~ s/\s+$//;
    write_file($self->_path($spec, 'err'), $msg);
    unlink $self->_path($spec, 'job');
    return { error => $msg };
}

=head2 make

The worker's job (bin/satellite_image.pl): makes the PNG of a spec, or
writes why not (.err / .outside). Returns the status.

=cut

sub make {
    my ($self, $spec) = @_;
    $self->_job($spec, message => 'Starting…');
    local $ENV{GDAL_DISABLE_READDIR_ON_OPEN} = 'EMPTY_DIR';
    local $ENV{GDAL_HTTP_TIMEOUT} = 60;
    local $ENV{GDAL_HTTP_MAX_RETRY} = 3;
    local $ENV{CPL_VSIL_CURL_ALLOWED_EXTENSIONS} = '.tif';
    my $res = try {
        $spec->{source} eq 'cbers4a' ? $self->_make_cbers($spec) : $self->_make_planet($spec);
    } catch { $self->_fail($spec, "$_" =~ s/ at \S+ line \d+.*//sr) };
    unlink $self->_path($spec, 'job') if !$res->{error};
    return $res;
}

sub _make_cbers {
    my ($self, $spec) = @_;
    my $png = $self->_path($spec, 'png');
    my $tmp = $self->_path($spec, "tmp$$");
    make_path($tmp);
    my $done;
    foreach my $id (@{ $spec->{items} }) {
        my ($bands, $check);
        if ($spec->{kind} eq 'fused') {
            $check = '/vsicurl/' . $self->sat->_cbers_href($id);
        } else {
            $self->_job($spec, message => 'Reading the CBERS-4A catalogue…');
            $bands = $self->_l4_bands($id) or next;
            $check = $bands->{BAND3};
        }
        # the centre: on the 5th overview of the fused COG; the L4 strips have no overview (one row is read)
        $self->_job($spec, message => 'Checking that the image holds the field…');
        my $vals = _run_output('gdallocationinfo', '-valonly', '-wgs84', ($spec->{kind} eq 'fused' ? ('-overview', 5) : ()), $check, $spec->{lon}, $spec->{lat});
        next if !defined $vals || $vals !~ /[1-9]/;
        if ($spec->{kind} eq 'fused') {
            $self->_job($spec, message => 'Cutting the 2 m image out…');
            _warp($spec, $check, "$tmp/rgb.tif", $spec->{res}) or die "The CBERS-4A image could not be read (INPE did not answer in time?).\n";
            _run('gdal_translate', '-q', '-of', 'PNG', '-b', 1, '-b', 2, '-b', 3, "$tmp/rgb.tif", "$png.$$") or die "The image could not be written.\n";
        } else {
            my $two = $spec->{kind} eq 'l4_2m';
            my $cres = $two ? ($spec->{res} > 8 ? $spec->{res} : 8) : $spec->{res};
            $self->_job($spec, message => $two ? 'Reading the 2 m and 8 m bands (about 2 minutes)…' : 'Reading the 8 m colour bands (about 30 s)…');
            my %out = (BAND3 => "$tmp/r.tif", BAND2 => "$tmp/g.tif", BAND1 => "$tmp/b.tif");
            my @jobs = map { [ $bands->{$_}, $out{$_}, $cres ] } qw(BAND3 BAND2 BAND1);
            push @jobs, [ $bands->{BAND0}, "$tmp/pan.tif", $spec->{res} ] if $two;
            _parallel(map { my $j = $_; sub { _warp($spec, @$j) } } @jobs) or die "The CBERS-4A bands could not be read (INPE did not answer in time?).\n";
            my @rgb = map { $out{$_} } qw(BAND3 BAND2 BAND1);
            if ($two) {
                $self->_job($spec, message => 'Pan-sharpening to 2 m…');
                _run('gdal_pansharpen.py', '-q', '-nodata', 0, "$tmp/pan.tif", @rgb, "$tmp/ps.tif") or die "Pan-sharpening failed.\n";
                @rgb = map { "$tmp/ps.tif:$_" } 1 .. 3;
            }
            $self->_job($spec, message => 'Adjusting the colours…');
            _stretch($tmp, \@rgb, "$png.$$") or die "The image could not be written.\n";
        }
        rename "$png.$$", $png;
        unlink glob("$png.aux.xml"), glob("$png.$$.aux.xml");
        $done = { png => $png, res => $spec->{res}, id => $id };
        last;
    }
    _rmtree($tmp);
    return $done if $done;
    write_file($self->_path($spec, 'outside'), time());
    return { outside => 1 };
}

# band urls of an L4 scene, from INPE's catalogue (never from the browser)
sub _l4_bands {
    my ($self, $id) = @_;
    my $sat = $self->sat;
    my $r = $sat->ua->get($sat->inpe_stac_url . '/collections/' . $sat->cbers_l4_collection . "/items/$id", 'Accept' => 'application/geo+json');
    die "The CBERS-4A catalogue did not answer: " . $r->status_line . "\n" if !$r->is_success;
    my $item = try { decode_json($r->decoded_content) } or die "The CBERS-4A catalogue sent an unreadable answer.\n";
    my %b;
    foreach my $k (qw(BAND0 BAND1 BAND2 BAND3)) {
        my $h = (($item->{assets} || {})->{$k} || {})->{href} // '';
        return if $h !~ m{^https://data\.inpe\.br/[\w./-]+\.tif$};
        $b{$k} = "/vsicurl/$h";
    }
    return \%b;
}

sub _warp {
    my ($spec, $src, $out, $res) = @_;
    my ($l, $t, $s) = @$spec{qw(left top size)};
    return _run('gdalwarp', '-q', '-overwrite', '-t_srs', "EPSG:$spec->{epsg}", '-te', $l, $t - $s, $l + $s, $t, '-tr', $res, $res,
                '-r', ($res > $NATIVE{ $spec->{source} eq 'cbers4a' ? $spec->{kind} : $spec->{source} } ? 'average' : 'near'),
                '-srcnodata', 0, '-dstnodata', 0, $src, $out);
}

# 8-bit colour: each band from its 1st to 99th percentile to 1..255 (0 stays "no data")
sub _stretch {
    my ($tmp, $bands, $png) = @_;
    my @byte;
    foreach my $i (0 .. 2) {
        my ($file, $b) = $bands->[$i] =~ /^(.*?)(?::(\d))?$/;
        $b //= 1;
        my $info = try { decode_json(_run_output('gdalinfo', '-json', '-hist', $file) // '') } or return;
        my $h = (($info->{bands} || [])->[ $b - 1 ] || {})->{histogram} or return;
        my ($lo, $hi) = _percentiles($h, 0.01, 0.99);
        $hi = $lo + 1 if $hi <= $lo;
        my $k = 254 / ($hi - $lo);
        push @byte, "$tmp/byte$i.tif";
        _run('gdal_calc.py', '--quiet', '-A', $file, "--A_band=$b", "--outfile=$byte[-1]", '--type=Byte', '--NoDataValue=0', '--hideNoData', '--overwrite',
             "--calc=where(A<=0,0,clip((A-($lo))*$k+1,1,255))") or return;
    }
    _run('gdalbuildvrt', '-q', '-separate', '-overwrite', "$tmp/rgb.vrt", @byte) or return;
    return _run('gdal_translate', '-q', '-of', 'PNG', "$tmp/rgb.vrt", $png);
}

sub _percentiles {
    my ($h, @p) = @_;
    my @c = @{ $h->{buckets} || [] };
    my $w = ($h->{max} - $h->{min}) / (@c || 1);
    # the first bucket holds the no-data zeros when the range starts at 0
    $c[0] = 0 if @c && $h->{min} <= 0.5;
    my $n = 0;
    $n += $_ for @c;
    return ($h->{min}, $h->{max}) if !$n;
    my @out;
    foreach my $q (@p) {
        my ($acc, $i) = (0, 0);
        for ($i = 0; $i < @c; $i++) { $acc += $c[$i]; last if $acc >= $q * $n }
        push @out, $h->{min} + ($i + 0.5) * $w;
    }
    return @out;
}

sub _make_planet {
    my ($self, $spec) = @_;
    my $sat = $self->sat;
    my $key = $sat->planet_api_key;
    die "The Planet key is not set on this server.\n" if !length($key // '');
    my $type = $ITEM_TYPE{ $spec->{source} };
    my $name = $spec->{source} eq 'skysat' ? 'SkySat' : 'PlanetScope';
    my ($id) = @{ $spec->{items} };
    my $order_file = $self->_path($spec, 'order');
    my $order = _read_json($order_file);
    if (!$order) {
        die "Not ordered.\n" if !$self->_spec_order($spec);
        # never order what the key may not download
        $self->_job($spec, message => "Checking your Planet download rights…");
        my $item = $self->_planet_get($sat->planet_data_url . "/item-types/$type/items/$id");
        die "Your Planet plan does not allow downloading this $name image (no download rights). Ask Planet to enable downloads of $name (ortho_visual).\n"
            if !grep { $_ eq 'assets.ortho_visual:download' } @{ $item->{_permissions} || [] };
        my $ring = $self->_square_lonlat($spec);
        $self->_job($spec, message => "Ordering the $name image from Planet…");
        my $req = HTTP::Request->new(POST => $self->planet_orders_url, [ 'Content-Type' => 'application/json' ], encode_json({
            name => "Breedbase $name $id",
            products => [ { item_ids => [ $id ], item_type => $type, product_bundle => 'visual' } ],
            tools => [ { clip => { aoi => { type => 'Polygon', coordinates => [ $ring ] } } } ],
        }));
        $req->authorization_basic($key, '');
        my $r = $sat->ua->request($req);
        my $data = try { decode_json($r->decoded_content) } || {};
        die "Planet refused the order: " . ($data->{general} ? join(' ', map { $_->{message} } @{ $data->{general} }) : $data->{message} // $r->status_line) . "\n" if !$r->is_success || !$data->{id};
        $order = { id => $data->{id}, created => time() };
        write_file($order_file, encode_json($order));
    }
    $self->_job($spec, ordered => 1, message => "Ordered from Planet: waiting for the image (usually a few minutes)…");
    my $until = time() + $self->order_wait;
    my $data;
    while (1) {
        $data = $self->_planet_get($self->planet_orders_url . "/$order->{id}");
        my $state = $data->{state} // '';
        last if $state eq 'success' || $state eq 'partial';
        if ($state eq 'failed' || $state eq 'cancelled') {
            unlink $order_file;
            die "Planet could not make the image ($state): " . join(' ', map { $_->{message} // () } @{ $data->{error_hints} || [] }, $data->{last_message} // ()) . "\n";
        }
        die "Planet is still making the image (order $order->{id}): ask again later.\n" if time() > $until;
        $self->_job($spec, ordered => 1, message => "Planet is making the image (order state: $state)…");
        sleep 20;
    }
    my ($file) = grep { ($_->{name} // '') =~ /\.tif$/i && $_->{name} !~ /udm|_dn_|metadata/i } @{ ($data->{_links} || {})->{results} || [] };
    die "Planet's order has no image file.\n" if !$file;
    $self->_job($spec, ordered => 1, message => 'Downloading the image from Planet…');
    my $tmp = $self->_path($spec, "dl$$.tif");
    my $r = $sat->ua->get($file->{location}, ':content_file' => $tmp);
    if (!$r->is_success || !-s $tmp) { unlink $tmp; die "The image could not be downloaded from Planet: " . $r->status_line . "\n" }
    my $png = $self->_path($spec, 'png');
    my $ok = _warp($spec, $tmp, "$tmp.utm.tif", $spec->{res})
        && _run('gdal_translate', '-q', '-of', 'PNG', '-b', 1, '-b', 2, '-b', 3, "$tmp.utm.tif", "$png.$$");
    unlink $tmp, "$tmp.utm.tif";
    die "The Planet image could not be read.\n" if !$ok || !-s "$png.$$";
    rename "$png.$$", $png;
    unlink glob("$png.$$.aux.xml");
    return { png => $png, res => $spec->{res} };
}

sub _spec_order { my ($self, $spec) = @_; my $s = _read_json($self->_path($spec, 'spec.json')) || {}; return $s->{order} }

sub _planet_get {
    my ($self, $url) = @_;
    my $req = HTTP::Request->new(GET => $url);
    $req->authorization_basic($self->sat->planet_api_key, '');
    my $r = $self->sat->ua->request($req);
    die "Planet did not answer: " . $r->status_line . "\n" if !$r->is_success;
    return try { decode_json($r->decoded_content) } || die "Planet sent an unreadable answer.\n";
}

# the square's corners in lon/lat (Planet clips in WGS84)
sub _square_lonlat {
    my ($self, $spec) = @_;
    my ($l, $t, $s) = @$spec{qw(left top size)};
    my @utm = ([ $l, $t - $s ], [ $l + $s, $t - $s ], [ $l + $s, $t ], [ $l, $t ]);
    my $in = join("\n", map { "$_->[0] $_->[1]" } @utm) . "\n";
    my $f = $self->_path($spec, "pts$$");
    write_file($f, $in);
    my $out = _run_output('sh', '-c', 'gdaltransform -s_srs "EPSG:$1" -t_srs EPSG:4326 < "$2"', 'sh', $spec->{epsg}, $f);
    unlink $f;
    my @ll = map { [ (split ' ')[0, 1] ] } grep { /\S/ } split /\n/, ($out // '');
    die "The square could not be converted to longitude / latitude.\n" if @ll != 4;
    return [ (map { [ $_->[0] + 0, $_->[1] + 0 ] } @ll), [ $ll[0][0] + 0, $ll[0][1] + 0 ] ];
}

# run programs at the same time; true when all ended well
sub _parallel {
    my @subs = @_;
    my @pids;
    foreach my $s (@subs) {
        my $pid = fork();
        die "Cannot fork: $!\n" if !defined $pid;
        if (!$pid) { POSIX::_exit($s->() ? 0 : 1) }
        push @pids, $pid;
    }
    my $ok = 1;
    foreach my $pid (@pids) { waitpid($pid, 0); $ok = 0 if $? }
    return $ok;
}

sub _rmtree { my $d = shift; unlink glob("$d/*"); rmdir $d }

# run a program without a shell: true when it ended well
sub _run { return system({ $_[0] } @_) == 0 }

# its standard output, or undef when it failed
sub _run_output {
    my @cmd = @_;
    open(my $fh, '-|', @cmd) or return;
    local $/;
    my $out = <$fh>;
    close $fh or return;
    return $out;
}

1;
