package SGN::Role::Site::I18N;
use strict;
use warnings;
use Moose::Role;
use namespace::autoclean;

use Digest::SHA ();
use File::Spec;
use I18N::LangTags qw( implicate_supers );
use I18N::LangTags::Detect;
use POSIX qw( setlocale LC_MESSAGES );
use Try::Tiny;

requires 'config', 'path_to';

=head1 NAME

SGN::Role::Site::I18N - choose the interface language for each request

=head1 DESCRIPTION

Off unless C<i18n_languages> (for example C<uk,es>) is set in the configuration.
The pages use C<Locale::TextDomain>, so every site needs libintl-perl; with no language enabled they stay in English.
The gettext catalogs are C<< <i18n_locale_dir>/<language>/LC_MESSAGES/sgn.mo >>.
The language is C<?lang=>, then the C<lang> cookie, then Accept-Language.

=cut

sub i18n_languages {
    return grep { length && $_ ne 'en' } split /[\s,]+/, lc( shift->config->{i18n_languages} // '' );
}

after setup_finalize => sub {
    my $app = shift;
    # Texts come back as Perl characters in every mode, English too: their source is UTF-8,
    # and as bytes a non-ASCII letter would be escaped twice in the page ("\x{c2}\x{a0}" -> "&Acirc;&nbsp;").
    if ( eval { require Locale::Messages; 1 } ) {
        Locale::Messages->select_package('gettext_pp');    # the same catalog reader on every install
        Locale::Messages::bind_textdomain_codeset( sgn => 'utf-8' );
        Locale::Messages::bind_textdomain_filter( sgn => \&Locale::Messages::turn_utf_8_on );
    }
    my @languages = $app->i18n_languages or return;
    eval { require Locale::Messages; require Locale::Util; 1 } or die "i18n_languages needs libintl-perl: $@";
    my $dir       = File::Spec->rel2abs( $app->config->{i18n_locale_dir} // $app->path_to( '..', 'sgn-translations', 'locale' ), $app->config->{home} // $app->path_to() );
    $app->config->{i18n_locale_dir} = $dir;
    $app->config->{i18n_js_version} = {};
    # Sites without a browser build keep working with server-only catalogs.
    opendir( my $locale_dir, $dir ) or die "i18n_locale_dir: cannot read $dir: $!\n";
    my $browser_built = grep {
        $_ ne '.' && $_ ne '..' && -d "$dir/$_" && -f "$dir/$_/sgn.js"
    } readdir $locale_dir;
    closedir $locale_dir;
    delete $ENV{LANGUAGE};                             # gettext ranks LANGUAGE above the locale
    Locale::Messages::bindtextdomain( sgn => "$dir" );
    for my $language (@languages) {
        my $js = "$dir/$language/sgn.js";
        die "i18n_languages: no browser catalog $js\n" if $browser_built && !-f $js;
        if ( -f $js ) {
            open( my $catalog, '<:raw', $js ) or die "Cannot read browser catalog $js: $!\n";
            $app->config->{i18n_js_version}{$language} = substr Digest::SHA->new(256)->addfile($catalog)->hexdigest, 0, 12;
            close $catalog;
        }
        Locale::Util::set_locale( LC_MESSAGES, $language, undef, 'utf-8' ) or die "i18n_languages: no system locale for '$language'\n";
        Locale::Messages::dgettext( 'sgn', '' ) or die "i18n_languages: no gettext catalog $dir/$language/LC_MESSAGES/sgn.mo\n";
    }
    setlocale( LC_MESSAGES, 'C' );
};

before dispatch => sub {
    my $c       = shift;
    my @enabled = $c->i18n_languages or return;
    $c->res->headers->push_header( 'Vary', 'Accept-Language' );
    my $asked   = $c->req->param('lang');
    my $cookie  = $c->req->cookie('lang');
    my @wanted  = map { lc } grep { defined } $asked, ( $cookie ? $cookie->value : undef ),
        _requested_languages( $c->req->header('Accept-Language') );
    my ($language) = grep { my $tag = $_; grep { $_ eq $tag } @enabled, 'en' } @wanted;
    $language //= 'en';
    $c->res->cookies->{lang} = { value => $language, expires => '+1y' } if defined $asked && lc $asked eq $language;
    $c->stash->{language} = $language;
    Locale::Util::set_locale( LC_MESSAGES, $language, undef, 'utf-8' ) if $language ne 'en';
};

# A regional tag can imply a base language. Keep explicit exclusions when
# adding those base languages to the browser's preferences.
sub _requested_languages {
    my ($header) = @_;
    my (@accepted, %refused);
    for my $range (split /,/, $header // '') {
        if ($range =~ /^\s*([a-z0-9-]+)\s*;\s*q\s*=\s*0(?:\.0*)?\s*$/i) {
            $refused{lc $1} = 1;
        } else {
            push @accepted, $range;
        }
    }
    return grep { !$refused{lc $_} }
        implicate_supers( I18N::LangTags::Detect->http_accept_langs( join ',', @accepted ) );
}

# The locale belongs to the process: every request starts and ends in English, also when it dies.
sub _reset_language { setlocale( LC_MESSAGES, 'C' ) if shift->i18n_languages; return }
before prepare => \&_reset_language;
around handle_request => sub {
    my ( $orig, $class, @arguments ) = @_;
    # without the catch block, try would swallow the error
    return try { $class->$orig(@arguments) } catch { die $_ } finally { $class->_reset_language };
};

1;
