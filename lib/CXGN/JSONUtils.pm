package CXGN::JSONUtils;

=encoding utf8

=head1 NAME

CXGN::JSONUtils - helpers for JSON text with non-ASCII characters

=head1 SYNOPSIS

  use CXGN::JSONUtils qw(decode_stored_json safe_encode_json);

  my $additional_info = decode_stored_json($projectprop_row->value());

  print "Content-type: application/json; charset=utf-8\n\n";
  print safe_encode_json(\%results);

=head1 DESCRIPTION

The database connections are opened with C<pg_enable_utf8> (see
L<SGN::Role::Site::DBConnector>), so DBD::Pg returns every text and jsonb
value as a Perl character string. A JSON value can therefore come back from
the database in two forms:

=over 4

=item *

JSON that was written as characters (C<to_json()>, C<< JSON->new->encode() >>,
SQL, jsonb built in the database) comes back as the same characters.
C<decode_json()> expects UTF-8 octets, so it dies on these values as soon as
they contain non-ASCII text ("Wide character in subroutine entry" for
characters above U+00FF, "malformed UTF-8 character in JSON string" for
characters such as "é" or "°").

=item *

JSON that was written with C<encode_json()> (UTF-8 octets) is upgraded by
DBD::Pg on the way in, so every octet is stored as one character.
C<decode_json()> returns the original text for these values, while decoding
them as characters returns mojibake ("MÃ¼ller" instead of "Müller").

=back

Checking C<utf8::is_utf8()> does not tell the two apart, because DBD::Pg sets
the flag on both.

=head1 FUNCTIONS

=head2 decode_stored_json

 Usage:   my $data = decode_stored_json($json_text);
 Desc:    decodes JSON text read from the database. It first decodes the
          text as UTF-8 octets, exactly like decode_json(); if that fails,
          it decodes the text as characters.
 Ret:     the decoded data structure
 Args:    a JSON string as returned by DBI or DBIx::Class
 Side Effects: dies, like decode_json(), if the text is not valid JSON
          either way; the error is reported at the caller's line, and $@
          is left untouched by this call when it succeeds.
 Note:    text that was stored as characters, consists only of characters
          below U+0100 and also happens to be valid UTF-8 (for example the
          literal mojibake "Ã©") is decoded as UTF-8 ("é").

=head2 safe_encode_json

 Usage:   print safe_encode_json(\%results);
 Desc:    a drop-in replacement for encode_json() for data that may mix
          Perl character strings (e.g. values read through DBD::Pg) with
          strings that still hold raw UTF-8 octets (e.g. CGI parameters or
          file contents that were never decoded). encode_json() treats each
          octet of the latter as a separate character and encodes it again,
          so "é" comes out as "Ã©". This function first decodes every string
          that is not yet a character string and holds valid UTF-8, then
          encodes the result like encode_json().
 Ret:     the JSON text as UTF-8 octets, like encode_json(); print it to a
          handle without an :utf8 or :encoding layer
 Args:    a reference to the data structure to encode
 Side Effects: none; the data passed in is not modified. Like encode_json(),
          dies on data JSON cannot encode (e.g. objects other than JSON
          booleans).
 Note:    strings that are already character strings, ASCII strings and
          numbers are left as they are (numbers stay JSON numbers). Octet
          strings that are not valid UTF-8 are kept as they are, i.e. read
          as Latin-1. A genuine Latin-1 octet string that also happens to
          be valid UTF-8 (for example the octets of "Ã©") is decoded as
          UTF-8. Prefer decoding input where it enters the program; this
          function is a safety net for output code that cannot rely on it.

=cut

use strict;
use warnings;

use B ();
use Carp qw(croak);
use Encode ();
use JSON;

use base 'Exporter';

our @EXPORT_OK = qw/
    decode_stored_json
    safe_encode_json
/;
our @EXPORT = ();

my $octet_json = JSON->new->utf8();
my $character_json = JSON->new();

sub decode_stored_json {
    my $json_text = shift;
    local $@;

    my $data = eval { $octet_json->decode($json_text) };
    return $data if !$@;
    my $octet_error = $@;

    $data = eval { $character_json->decode($json_text) };
    return $data if !$@;

    # neither decode worked: report the error at the caller's call site
    # (like decode_json() does), not at this line.
    croak $octet_error;
}

sub safe_encode_json {
    my $data = shift;
    return $octet_json->encode(_decode_octet_strings($data, {}));
}

# Returns a copy of $value in which every octet string holding valid UTF-8
# (in hash keys too) is decoded to characters. $seen maps references that
# were already copied to their copy, so shared and circular references keep
# their shape.
sub _decode_octet_strings {
    my ($value, $seen) = @_;
    my $type = ref($value);

    if ($type eq 'HASH') {
        return $seen->{$value} if $seen->{$value};
        my %copy;
        $seen->{$value} = \%copy;
        foreach my $key (keys %$value) {
            $copy{ _decode_octet_string($key) } = _decode_octet_strings($value->{$key}, $seen);
        }
        return \%copy;
    }
    if ($type eq 'ARRAY') {
        return $seen->{$value} if $seen->{$value};
        my @copy;
        $seen->{$value} = \@copy;
        push @copy, _decode_octet_strings($_, $seen) foreach @$value;
        return \@copy;
    }

    # JSON booleans, \1 / \0 and other references are passed to JSON as they are
    return $value if $type;

    return _decode_octet_string($value);
}

sub _decode_octet_string {
    my $value = shift;

    return $value if !defined($value) || utf8::is_utf8($value);

    # A number must not be used as a string here: that would make JSON
    # encode it as a string ("5" instead of 5) on older perls
    my $flags = B::svref_2object(\$value)->FLAGS();
    return $value if !($flags & B::SVp_POK()) && ($flags & (B::SVp_IOK() | B::SVp_NOK()));

    return $value if $value !~ /[\x80-\xff]/;

    my $decoded = eval { Encode::decode('UTF-8', $value, Encode::FB_CROAK()) };
    return defined($decoded) ? $decoded : $value;
}

1;
