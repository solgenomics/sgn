#!/usr/bin/env perl

=head1 NAME

polyploid_notify.pl - email the owner of a Tools for polyploids run when it ends

=head1 SYNOPSIS

  perl polyploid_notify.pl <work dir>/<run_id> [--dry-run]

=head1 DESCRIPTION

Last step of every Tools for polyploids job, so nobody has to keep the page
open: reads <run>.meta.json (notify_email, site_url, name), <run>.exit and
<run>.results.json, and sends a short summary with a link to the results, or,
when the run failed, the stage that failed, the hint and the end of the log.
Nothing is sent when the run has no notify_email (the user unticked the box).
--dry-run prints the email instead of sending it.

=head1 AUTHOR

Chris Simoes <ccs263@cornell.edu>

=cut

use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Basename qw | basename |;
use File::Slurp qw | read_file |;
use JSON;

my $run_base = shift @ARGV or die "usage: polyploid_notify.pl <run base> [--dry-run]\n";
my $dry_run = grep { $_ eq '--dry-run' } @ARGV;
my $run_id = basename($run_base);

my $meta = eval { decode_json(read_file("$run_base.meta.json", binmode => ':raw')) } or die "No metadata for $run_id\n";
my $to = $meta->{notify_email} or exit 0;
my $site = $meta->{site_url} // '';
my $name = $meta->{name} // 'Your analysis';
my $url = "$site/tools/polyploid?run_id=$run_id";

my ($code) = -e "$run_base.exit" ? (read_file("$run_base.exit") =~ /(\d+)/) : ();
my $res = -s "$run_base.results.json" ? eval { decode_json(read_file("$run_base.results.json", binmode => ':raw')) } : undef;
my $list = sub { my $x = shift; return !defined($x) ? [] : ref($x) eq 'ARRAY' ? $x : [ $x ] };
my ($subject, @body);

if (defined($code) && $code == 0 && $res && ($res->{status} // '') eq 'ok') {
    $subject = "Breedbase Tools for polyploids: $name finished";
    my $wf = $res->{workflow} // $meta->{workflow} // '';
    if ($wf eq 'linkage_qtl') {
        my @g = @{ $list->($res->{map}->{groups}) };
        my $len = 0;
        my $nm = 0;
        foreach (@g) { $len += $_->{length_cM} // 0; $nm += $_->{n_markers} // 0; }
        push @body, sprintf("Linkage map: %d group(s), %d markers, %.0f cM in total.", scalar(@g), $nm, $len);
        my $q = $res->{qtl};
        if ($q && $q->{failed}) {
            push @body, "QTL mapping ($q->{engine}) failed at: " . ($q->{stage} // '?'), "  $q->{error}", "  What to do: $q->{hint}";
        } elsif ($q && !$q->{skipped}) {
            my @qt = @{ $list->($q->{qtls}) };
            push @body, "QTL ($q->{engine}): " . (@qt ? scalar(@qt) . " QTL found." : 'no QTL above the threshold.');
        }
    } elsif ($wf eq 'gwas') {
        push @body, sprintf("GWAS: %d accessions, %d significant marker-trait-model hits.",
                            $res->{samples}->{used} // 0, $res->{n_significant} // 0);
    } else {
        push @body, "The output files are ready to download.";
    }
    my @w = @{ $list->($res->{warnings}) };
    push @body, '', scalar(@w) . " note(s) - see the results page." if @w;
    push @body, '', 'Results:', $url;
} else {
    $subject = "Breedbase Tools for polyploids: $name did not finish";
    my @log = -e "$run_base.log" ? split(/\n/, read_file("$run_base.log")) : ();
    my @err = grep { /^(ERROR|HINT)/ } @log;
    my @tail = @log > 15 ? @log[-15 .. -1] : @log;
    push @body, "The analysis stopped with an error.";
    push @body, "The process was stopped by the system (signal " . ($code - 128) . ")"
        . ($code == 137 ? ", most often because it ran out of memory: map fewer markers per chromosome." : '.') if defined($code) && $code >= 128;
    push @body, '', @err if @err;
    push @body, '', 'Last lines of the log:', map { "  $_" } @tail;
    push @body, '', 'Diagnostics and the full log:', $url;
}
my $body = join("\n", "$name", '', @body, '', '-- Breedbase Tools for polyploids');

if ($dry_run) {
    print "To: $to\nSubject: $subject\n\n$body\n";
    exit 0;
}
require CXGN::Contact;
CXGN::Contact::send_email($subject, $body, $to);
print STDERR "[polyploid] notification for the owner handed to the mailer\n";
