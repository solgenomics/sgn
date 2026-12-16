use strict;
use warnings;

use Test::More;
use CXGN::Login;

# Paths on this site are kept as they are.
for my $path ('/', '/breeders/trials', '/stock/38840/view?x=1&y=2', '/user/login?goto_url=%2F', q{/a'b"c<d>}) {
    is(CXGN::Login->local_redirect_path($path), $path, "kept: $path");
}

# Anything else becomes "/".
my @replaced = (
    [ undef,                         'undef' ],
    [ '',                            'empty' ],
    [ 'breeders/trials',             'relative path' ],
    [ 'https://example.org/',        'absolute URL' ],
    [ 'HTTP://example.org',          'absolute URL, upper case' ],
    [ '//example.org/',              'scheme-relative URL' ],
    [ '/\\example.org/',             'slash backslash' ],
    [ '\\\\example.org',             'two backslashes' ],
    [ 'javascript:alert(1)',         'javascript: URL' ],
    [ ' /breeders/trials',           'leading space' ],
    [ "/\t/example.org",             'tab after the slash' ],
    [ "/\n/example.org",             'newline after the slash' ],
    [ "/breeders\r\nSet-Cookie: a=b", 'CR LF in the path' ],
);
for my $case (@replaced) {
    is(CXGN::Login->local_redirect_path($case->[0]), '/', "replaced: $case->[1]");
}

done_testing();
