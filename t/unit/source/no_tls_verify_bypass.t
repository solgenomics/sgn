
=head1 NAME

t/unit/source/no_tls_verify_bypass.t - outgoing credentialed requests verify the TLS certificate

=cut

use strict; use warnings;
use Test::More;

for my $file (qw(
    lib/SGN/Controller/AJAX/CrossWishlist.pm
    lib/CXGN/ODK/Crosses.pm
    lib/CXGN/NOAANCDC.pm
)) {
    open(my $fh, '<', $file) or die "cannot read $file: $!";
    my $text = do { local $/; <$fh> }; close($fh);
    unlike($text, qr/verify_hostname\s*=>\s*0/, "$file does not disable TLS hostname verification");
}
done_testing();
