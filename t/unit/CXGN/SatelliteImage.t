# CXGN::Satellite PlanetScope / SkySat / CBERS-4A searches and CXGN::Satellite::Image requests, with fake
# catalogues (no network): download rights, one scene per date, the key never in an answer or a file, nothing
# ordered without the user asking and without download rights.

use strict;
use warnings;

use Test::More;
use JSON;
use File::Temp qw(tempdir);
use File::Slurp qw(read_file write_file);
use LWP::UserAgent;
use HTTP::Response;
use CXGN::Satellite;
use CXGN::Satellite::Image;

my $key = 'PLAK-secret-0123456789';
my (@requests, %answer);
my $ua = LWP::UserAgent->new();
$ua->add_handler(request_send => sub {
    my $req = shift;
    my $url = $req->uri . '';
    push @requests, [ $req->method, $url, $req->header('Authorization') // '' ];
    my ($k) = grep { $url =~ /\Q$_\E/ } sort { length $b <=> length $a } keys %answer;
    return HTTP::Response->new(404, 'not in this test') if !defined $k;
    my $r = HTTP::Response->new(200, 'OK');
    $r->content(encode_json($answer{$k}));
    return $r;
});

sub ps_feature {
    my ($id, $time, $cloud, $rights) = @_;
    return { id => $id, type => 'Feature', properties => { acquired => $time, cloud_percent => $cloud, pixel_resolution => 3, strip_id => 'st1', satellite_id => 'ssc5' },
             assets => [ 'ortho_analytic_4b', 'ortho_visual' ], _permissions => ($rights ? [ 'assets.ortho_visual:download' ] : []), _links => {} };
}

my $bbox = [ -44.177, -19.460, -44.168, -19.451 ];

# --- offered ---
my $sat = CXGN::Satellite->new({ ua => $ua, planet_api_key => $key });
is_deeply([ map { $_->{id} } @{ $sat->sources } ], [ 'sentinel2', 'landsat', 'planet' ], 'Planet key: PlanetScope offered, SkySat not without its switch');
my $all = CXGN::Satellite->new({ ua => $ua, planet_api_key => $key, skysat => 1, cbers => 1 });
is_deeply([ map { $_->{id} } @{ $all->sources } ], [ 'sentinel2', 'landsat', 'cbers4a', 'planet', 'skysat' ], 'all switched on: five satellites');
my ($sk) = grep { $_->{id} eq 'skysat' } @{ $all->sources };
is($sk->{res}, 0.5, 'SkySat 0.5 m');
ok(!CXGN::Satellite->new({ ua => $ua, skysat => 1 })->source_available('skysat'), 'SkySat needs the Planet key');

# --- PlanetScope: no download rights ---
%answer = ('quick-search' => { type => 'FeatureCollection', _links => {}, features => [
    ps_feature('20250601_133116_74_24de', '2025-06-01T13:31:16Z', 40, 0),
    ps_feature('20250601_133118_10_24de', '2025-06-01T13:31:18Z', 5, 0),
    ps_feature('20250605_131000_00_2401', '2025-06-05T13:10:00Z', 0, 0),
] });
my $res = $sat->scenes({ bbox => $bbox, start => '2025-06-01', end => '2025-06-30', sources => [ 'planet' ] });
ok(!$res->{error}, 'PlanetScope search') or diag($res->{error});
is(scalar @{ $res->{scenes} }, 2, 'one scene per date');
is($res->{scenes}[0]{id}, '20250601_133118_10_24de', 'the clearer scene of a date');
is($res->{scenes}[0]{orderable}, 0, 'not orderable without download rights');
is($res->{scenes}[0]{epsg}, 32723, 'UTM zone of the area');
like(join(' ', @{ $res->{warnings} }), qr/can search PlanetScope but not download it/, 'warned: the plan cannot download');
unlike(encode_json($res), qr/\Q$key\E/, 'the key is not in the answer');
my ($auth) = map { $_->[2] } grep { $_->[1] =~ /quick-search/ } @requests;
like($auth, qr/^Basic /, 'the key is sent to Planet as basic authentication');

# --- with download rights ---
%answer = ('quick-search' => { type => 'FeatureCollection', _links => {}, features => [ ps_feature('20250605_131000_00_2401', '2025-06-05T13:10:00Z', 0, 1) ] });
$res = $sat->scenes({ bbox => $bbox, start => '2025-06-01', end => '2025-06-30', sources => [ 'planet' ] });
is($res->{scenes}[0]{orderable}, 1, 'orderable with download rights');
is_deeply($res->{warnings}, [], 'no warning');

# --- CBERS-4A: fused 2 m preferred, else L4 8 m; the scenes of a date most centred first ---
my $stac = $all->inpe_stac_url;
my $fused = sub { my ($id, $t, $b) = @_; return { id => $id, bbox => $b, properties => { datetime => $t } } };
my $c = CXGN::Satellite->new({ ua => LWP::UserAgent->new(), cbers => 1 });
{
    no warnings 'redefine';
    local *CXGN::Satellite::_search = sub {
        my ($self, $name, $base, $body) = @_;
        return { features => [
            $fused->('CBERS4A_WPM_PCA_RGB321_20250816_200_137', '2025-08-16T13:00:00Z', [ -44.23, -19.59, -43.14, -18.53 ]),
            $fused->('CBERS4A_WPM_PCA_RGB321_20250816_200_138', '2025-08-16T13:00:05Z', [ -44.40, -20.38, -43.31, -19.32 ]),
        ] } if $body->{collections}[0] eq 'CB4A-WPM-PCA-FUSED-1';
        return { features => [
            $fused->('CBERS_4A_WPM_20250816_200_138_L4', '2025-08-16T13:00:05Z', [ -44.40, -20.38, -43.31, -19.32 ]),
            $fused->('CBERS_4A_WPM_20250901_200_138_L4', '2025-09-01T13:00:05Z', [ -44.40, -20.38, -43.31, -19.32 ]),
            $fused->('../etc/passwd', '2025-09-02T13:00:05Z', [ -44.40, -20.38, -43.31, -19.32 ]),
        ] };
    };
    $res = $c->scenes({ bbox => $bbox, start => '2025-08-01', end => '2025-09-30', sources => [ 'cbers4a' ] });
}
ok(!$res->{error}, 'CBERS-4A search') or diag($res->{error});
is(scalar @{ $res->{scenes} }, 2, 'two dates (an unexpected id is dropped)');
my ($aug, $sep) = @{ $res->{scenes} };
is($aug->{kind}, 'fused', 'a date with the fused image: fused');
is($aug->{res}, 2, 'fused: 2 m');
is($aug->{items}[0], 'CBERS4A_WPM_PCA_RGB321_20250816_200_138', 'the scene holding the area first');
is_deeply($aug->{l4_items}, [ 'CBERS_4A_WPM_20250816_200_138_L4' ], 'its L4 scenes kept');
is($sep->{kind}, 'l4', 'a date with only L4: l4');
is($sep->{res}, 8, 'L4: 8 m');

# --- image requests ---
my $dir = tempdir(CLEANUP => 1);
my $img = CXGN::Satellite::Image->new({ sat => $all, cache_dir => $dir, script => '/nonexistent/satellite_image.pl' });
my %sq = (epsg => 32723, left => 585844.6, top => 7847283.1, size => 300, lon => -44.1725, lat => -19.4556);
like($img->spec({ source => 'planet', items => [ '../x' ], %sq })->{error}, qr/Unexpected scene id/, 'a bad scene id is refused');
like($img->spec({ source => 'cbers4a', kind => 'fused', items => [ 'CBERS_4A_WPM_20250816_200_138_L4' ], %sq })->{error}, qr/Unexpected scene id/, 'an L4 id is not a fused image');
like($img->spec({ source => 'planet', items => [ '20250605_131000_00_2401' ], %sq, epsg => 4326 })->{error}, qr/projection/, 'only UTM');
like($img->spec({ source => 'planet', items => [ '20250605_131000_00_2401' ], %sq, size => 20000 })->{error}, qr/20 m to 10 km/, 'square size limited');
like($img->spec({ source => 'modis', items => [ 'x' ], %sq })->{error}, qr/Unknown satellite/, 'unknown satellite');
my $spec = $img->spec({ source => 'skysat', items => [ '20250830_114017_ssc5_u0001' ], %sq });
ok(!$spec->{error}, 'SkySat spec') or diag($spec->{error});
is($spec->{res}, 0.5, 'SkySat 0.5 m for a 300 m square');
is($spec->{km2}, 0.09, 'quota area of the square');
is($img->spec({ source => 'skysat', items => [ '20250830_114017_ssc5_u0001' ], %sq, size => 5000 })->{res}, 2.5, 'large square: at most 2000 pixels');
is($img->spec({ source => 'cbers4a', kind => 'l4', items => [ 'CBERS_4A_WPM_20250816_200_138_L4' ], %sq })->{res}, 8, 'L4: 8 m');

@requests = ();
is_deeply($img->status($spec, {}), { not_ordered => 1, km2 => 0.09 }, 'Planet image not ordered: nothing started');
is(scalar @requests, 0, 'no request to Planet');
ok(!-e "$dir/skysat/$spec->{key}.spec.json", 'no worker started');

# the worker refuses to order without download rights (nothing is ordered)
write_file("$dir/skysat/$spec->{key}.spec.json", encode_json({ %$spec, order => 1 }));
%answer = ('items/20250830_114017_ssc5_u0001' => { id => '20250830_114017_ssc5_u0001', _permissions => [] });
@requests = ();
$res = $img->make($spec);
like($res->{error} // '', qr/does not allow downloading this SkySat image/, 'no download rights: refused');
ok(!grep({ $_->[0] eq 'POST' } @requests), 'no order sent');
ok(!-e "$dir/skysat/$spec->{key}.order", 'no order kept');
like($img->status($spec, {})->{error} // '', qr/does not allow downloading/, 'the refusal is reported to the page');
my @files = glob("$dir/skysat/*");
ok(!grep({ read_file($_) =~ /\Q$key\E/ } @files), 'the key is in no file');

# a worker that cannot start
my $cb = $img->spec({ source => 'cbers4a', kind => 'fused', items => [ 'CBERS4A_WPM_PCA_RGB321_20250816_200_138' ], %sq });
like($img->status($cb, {})->{error} // '', qr/worker is not set up/, 'CBERS image without the worker script: error');

done_testing();
