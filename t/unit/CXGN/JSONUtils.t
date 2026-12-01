use strict;
use warnings;
use utf8;

use Test::More;
use Encode;
use JSON;

use CXGN::JSONUtils qw(decode_stored_json safe_encode_json);

my $cyrillic = { note => 'Висота рослини', unit => 'см' };
my $latin1 = { note => 'Müller', unit => '°C' };
my $mixed = { note => 'café – Висота', list => [ 'ü', 'é', 1 ] };

# with pg_enable_utf8, DBD::Pg upgrades octet strings on the way in, so a
# value written with encode_json() is stored and read back with one
# character per UTF-8 octet
sub as_read_back_from_encode_json {
    my $data = shift;
    return Encode::decode('iso-8859-1', encode_json($data));
}

is_deeply(decode_stored_json('{"a":1,"b":"x"}'), { a => 1, b => 'x' }, "ASCII JSON");
is_deeply(decode_stored_json('[]'), [], "empty array");

foreach my $case ([ 'Cyrillic', $cyrillic ], [ 'Latin-1 range', $latin1 ], [ 'mixed', $mixed ]) {
    my ($name, $data) = @$case;

    my $characters = JSON->new->encode($data);
    is_deeply(decode_stored_json($characters), $data, "$name: JSON as characters");

    my $octets = encode_json($data);
    is_deeply(decode_stored_json($octets), $data, "$name: JSON as UTF-8 octets");

    my $read_back = as_read_back_from_encode_json($data);
    is_deeply(decode_stored_json($read_back), $data, "$name: encode_json() value read back from the database");
}

eval { decode_stored_json('{"a":') };
ok($@, "invalid JSON dies");

eval { decode_stored_json('{"note":"Висота"') };
ok($@, "invalid non-ASCII JSON dies");

eval { decode_stored_json('') };
ok($@, "empty string dies, like decode_json");

{
    my $line = __LINE__ + 1;
    eval { decode_stored_json('{"a":') };
    like($@, qr/ at \Q$0\E line $line\b/, "decode error is reported at the caller's line, not inside JSONUtils.pm");
}

{
    eval { die "unrelated failure\n" };
    decode_stored_json('{"a":1}');
    is($@, "unrelated failure\n", "a successful decode does not clobber the caller's \$@");
}

# safe_encode_json

sub octets { return Encode::encode('UTF-8', shift) }

foreach my $case ([ 'Cyrillic', $cyrillic ], [ 'Latin-1 range', $latin1 ], [ 'mixed', $mixed ]) {
    my ($name, $data) = @$case;

    is_deeply(decode_json(safe_encode_json($data)), $data, "safe_encode_json, $name: character strings encode like encode_json");

    my $as_octets = {
        map { $_ => (ref $data->{$_} ? [ map { octets($_) } @{$data->{$_}} ] : octets($data->{$_})) } keys %$data
    };
    is_deeply(decode_json(safe_encode_json($as_octets)), $data, "safe_encode_json, $name: UTF-8 octet strings are not encoded twice");
}

{
    my $data = { characters => 'Müller', octets => octets('Müller'), octets_key => { octets('°C') => 1 } };
    my $json = safe_encode_json($data);
    ok(!utf8::is_utf8($json), "safe_encode_json returns UTF-8 octets, like encode_json");
    is_deeply(decode_json($json), { characters => 'Müller', octets => 'Müller', octets_key => { '°C' => 1 } }, "mixed character and octet strings, including hash keys");
    ok(!utf8::is_utf8($data->{octets}), "the data passed in is not modified");
    is($data->{octets}, octets('Müller'), "the data passed in keeps its octets");
}

is(safe_encode_json([ "caf\xe9" ]), encode_json([ "caf\xe9" ]), "octets that are not valid UTF-8 are read as Latin-1, like encode_json");

is(safe_encode_json([ 5, 1.5, -2, '7', 'abc', undef ]), '[5,1.5,-2,"7","abc",null]', "numbers stay numbers, strings stay strings");
is(safe_encode_json([ JSON::true, JSON::false, \1, \0 ]), '[true,false,true,false]', "JSON booleans and \\1 / \\0 are kept");

{
    my $shared = { name => octets('Висота') };
    my $decoded = decode_json(safe_encode_json([ $shared, $shared ]));
    is_deeply($decoded, [ { name => 'Висота' }, { name => 'Висота' } ], "a reference used twice is encoded twice");
}

eval { safe_encode_json({ object => bless({}, 'Some::Class') }) };
ok($@, "objects JSON cannot encode die, like encode_json");

done_testing();
