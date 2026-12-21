package CXGN::Trial::ParseUpload;

use Moose;
use Data::Dumper;
use POSIX qw(isfinite);
use Scalar::Util qw(looks_like_number);
use MooseX::FollowPBP;
use Moose::Util::TypeConstraints;

with 'MooseX::Object::Pluggable';


has 'chado_schema' => (
    is       => 'ro',
    isa      => 'DBIx::Class::Schema',
    required => 1
);

has 'trial_id' => (
    is => 'ro',
    isa => 'Str',
    required => 0
);

has 'filename' => (
    is => 'ro',
    isa => 'Str',
    required => 1
);

has 'parse_warnings' => (
    is => 'ro',
    isa => 'HashRef',
    writer => '_set_parse_warnings',
    reader => 'get_parse_warnings',
    predicate => 'has_parse_warnings'
);

has 'parse_errors' => (
    is => 'ro',
    isa => 'HashRef',
    writer => '_set_parse_errors',
    reader => 'get_parse_errors',
    predicate => 'has_parse_errors'
);

has '_parsed_data' => (
    is => 'ro',
    isa => 'HashRef',
    writer => '_set_parsed_data',
    predicate => '_has_parsed_data'
);

has '_validated_data' => (
    is => 'ro',
    isa => 'HashRef',
    writer => '_set_validated_data',
    reader => '_get_validated_data',
    predicate => '_has_validated_data',
    required => 0
);

has '_location_code_map' => (
    is => 'ro',
    isa => 'HashRef',
    writer => '_set_location_code_map',
    reader => '_get_location_code_map',
    predicate => '_has_location_code_map',
    required => 0
);

has '_plot_name_template_map' => (
    is => 'ro',
    isa => 'HashRef',
    writer => '_set_plot_name_template_map',
    reader => '_get_plot_name_template_map',
    predicate => '_has_plot_name_template_map',
    required => 0
);

has 'trial_stock_type' => (
    isa => 'Str',
    is => 'rw',
    predicate => 'has_trial_stock_type',
    required => 0,
    default => 'accession'
);

has 'trial_name' => (
    isa => 'Str',
    is => 'rw',
    writer => '_set_trial_name',
    reader => 'get_trial_name',
    predicate => 'has_trial_name',
    required => 0
);

has 'plot_name_template' => (
    isa => 'Str',
    is => 'rw',
    predicate => 'has_plot_name_template',
    required => 0,
    default => ''
);

has 'breeding_program_name' => (
    isa => 'Str',
    is => 'rw',
    predicate => 'has_breeding_program_name',
    required => 0,
    default => ''
);

has 'facility_identifiers_included' => (
    isa => 'Bool',
    is => 'ro',
    default => 0,
);

has 'allowed_tissue_list' => (
    is => 'ro',
    isa => 'Str',
    writer => '_set_allowed_tissue_list',
    reader => 'get_allowed_tissue_list',
    required => 0
);


sub parse {
  my $self = shift;
  my $args = shift;

  if (!$self->_validate_with_plugin($args)) {
		my $errors = $self->get_parse_errors();
    print STDERR "\nCould not validate trial file: ".$self->get_filename()."\nError:".Dumper($errors)."\n";
    return;
  }

  # print STDERR "Check 3.1: ".localtime();

  if (!$self->_parse_with_plugin($args)) {
		my $errors = $self->get_parse_errors();
    print STDERR "\nCould not parse trial file: ".$self->get_filename()."\nError:".Dumper($errors)."\n";
    return;
  }

  # print STDERR "Check 3.2: ".localtime();

  if (!$self->_has_parsed_data()) {
		my $errors = $self->get_parse_errors();
    print STDERR "\nNo parsed data for trial file: ".$self->get_filename()."\nError:".Dumper($errors)."\n";
    return;
  } else {
    return $self->_parsed_data();
  }

  #print STDERR "Check 3.3: ".localtime();

	my $errors = $self->get_parse_errors();
  print STDERR "\nError parsing trial file: ".$self->get_filename()."\nError:".Dumper($errors)."\n";
  return;
}

=head2 valid_seed_weight($grams)

An optional seed weight may include a fraction of a gram in either trial layout.

=cut

sub valid_seed_weight {
    my ($self, $grams) = @_;
    return 1 if !defined($grams) || $grams eq '';
    return looks_like_number($grams) && isfinite(0 + $grams) && $grams >= 0;
}

# Splits a trait or treatment cell into its value and optional collection timestamp.
# Cells are either "value" or "value,YYYY-MM-DD HH:MM:SS-0000", as in phenotype spreadsheet uploads.
# Returns ($value, $timestamp, $error); $timestamp is '' when the cell has none, so the value is stored without a collection date.
sub split_value_timestamp {
    my $self = shift;
    my $cell = shift;
    return ($cell, '', undef) if !defined $cell;

    # Only a trailing part that starts like a date is treated as a timestamp, so other values containing commas are kept whole
    if ($cell =~ m/^(.*),\s*(\d{4}-\d{2}-\d{2}.*)$/) {
        my ($value, $timestamp) = ($1, $2);
        $timestamp =~ s/\s+$//;
        if ($timestamp !~ m/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}[+-]\d{4}$/) {
            return ($value, '', "Bad timestamp '$timestamp'. Should be YYYY-MM-DD HH:MM:SS-0000 or YYYY-MM-DD HH:MM:SS+0000");
        }
        return ($value, $timestamp, undef);
    }
    return ($cell, '', undef);
}


1;
