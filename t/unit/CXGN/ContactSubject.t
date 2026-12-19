# CXGN::Contact::send_email keeps a non-ASCII subject readable on both send paths.
# The SMTP sender (Email::Send::SMTP::Gmail) MIME-encodes the subject it gets, so
# it must get text; the sendmail path must get an encoded header.
# The configuration and both senders are replaced by stubs: nothing is sent.

use strict;
use warnings;
use utf8;

use Test::More;
use Encode ();
use CXGN::Contact;

my %conf;
my (@smtp_sent, @sendmail_sent);
{
    no warnings 'redefine';
    *SGN::Context::new = sub { return bless {}, 'ContactSubjectConf' };
    *ContactSubjectConf::get_conf = sub { return $conf{ $_[1] } };
    *Email::Send::SMTP::Gmail::new = sub { return bless {}, 'ContactSubjectSMTP' };
    *ContactSubjectSMTP::send = sub { my ($self, %mail) = @_; push @smtp_sent, \%mail; return 1 };
    *CXGN::Contact::sendmail = sub { my %mail = @_; push @sendmail_sent, \%mail; return 1 };
}

# The subject is also printed to the log; that must not warn "Wide character".
my @warnings;
$SIG{__WARN__} = sub { push @warnings, $_[0] };

my $text = 'Ріпак 2026: рейтинг у % до стандартів';
my $bytes = Encode::encode('UTF-8', $text);
%conf = (main_production_site_url => 'https://example.org', www_user => 'www-data', smtp_server => 'smtp.example.org');

for my $case ([ 'text', $text ], [ 'UTF-8 bytes', $bytes ]) {
    my ($label, $subject) = @$case;

    $conf{smtp_server} = 'smtp.example.org';
    @smtp_sent = ();
    CXGN::Contact::send_email($subject, 'body', 'user@example.org');
    is(scalar(@smtp_sent), 1, "SMTP: one email ($label)");
    is($smtp_sent[0]->{-subject}, $text, "SMTP: the sender gets the subject as text ($label)");

    $conf{smtp_server} = undef;
    @sendmail_sent = ();
    CXGN::Contact::send_email($subject, 'body', 'user@example.org');
    is(scalar(@sendmail_sent), 1, "sendmail: one email ($label)");
    unlike($sendmail_sent[0]->{Subject}, qr/[^\x20-\x7e\r\n]/, "sendmail: the subject header is plain ASCII, folded lines allowed ($label)");
    is(Encode::decode('MIME-Header', $sendmail_sent[0]->{Subject}), $text, "sendmail: the header decodes to the subject ($label)");
}

# an ASCII subject is unchanged on the SMTP path
$conf{smtp_server} = 'smtp.example.org';
@smtp_sent = ();
CXGN::Contact::send_email('Analysis finished', 'body', 'user@example.org');
is($smtp_sent[0]->{-subject}, 'Analysis finished', 'SMTP: ASCII subject unchanged');

is_deeply([ grep { /Wide character/ } @warnings ], [], 'no "Wide character" warning when the subject is logged');

done_testing();
