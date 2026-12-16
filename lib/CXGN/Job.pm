=head1 NAME

CXGN::Job - a class to unify background job submission, storage, and reporting

=head1 DESCRIPTION

CXGN::Job is a central location where background jobs can be submitted through cxgn-corelibs/CXGN::Tools::Run. 
By routing all jobs through this module, all submitted jobs regardless of type can be stored in sgn_people.sp_job 
and updated accordingly. To use this module, simply replace all calls to CXGN::Tools:Run with a call to this module,
supplying the Run arguments to the cxgn_tools_run_config hash.

=head1 SYNOPSIS

my $job = CXGN::Job->new({
    people_schema => $people_schema
    schema => $bcs_schema,
    dbhost => $dbhost,
    dbname => $dbname,
    dbuser => $dbuser,
    dbpass => $dbpass,
    basepath => $basepath,
    sp_person_id => $c->user->get_object()->get_sp_person_id(),
    cmd => join(" ", "perl", shell_quote("__BASEPATH__/bin/script.pl"), "-H", shell_quote("__DBHOST__"), "-D", shell_quote("__DBNAME__"), "-U", shell_quote("__DBUSER__"), "-P", shell_quote("__DBPASS__"), "-ap", shell_quote("__ARCHIVE_PATH__"), "-un", shell_quote($username), "-j", "__SP_JOB_ID__"),
    cmd_placeholders => { ARCHIVE_PATH => $archive_path },
    cxgn_tools_run_config => {
        'temp_base' => $temp_base, 
        'submit_host' => 'localhost',
        'queue' => 'batch',
        'max_cluster_jobs' => 1000000000,
        'is_cluster' => 1,
        'do_cleanup' => 0,
        'sleep' => undef,
        'backend' => 'Tsp'
    },
    name => 'Sample download',
    job_type => 'download',
    submit_page => 'https://www.breedbase.org/submit_page_url',
    results_page => 'https://www.breedbase.org/results_page_url',
    additional_args => {$more_stuff}
});

my $job_id = $job->submit();

...

my $job = CXGN::Job->new({
    people_schema => $people_schema
    schema => $bcs_schema
    sp_job_id => $job_id
});

my $create_time = $job->create_timestamp();

my $current_status = $job->check_status();

my $results_page = $job->results_page();

Commands refer to database settings and server paths through placeholders, never by value, since
the command is stored with the job. __DBHOST__, __DBNAME__, __DBUSER__, __DBPASS__ and __BASEPATH__
are filled in from the job's own dbhost, dbname, dbuser, dbpass and basepath. Any other placeholder,
such as __ARCHIVE_PATH__ above, is given in cmd_placeholders (or to submit()), keyed by its name
without the underscores. __SP_JOB_ID__ is filled in with the job's id. The values are only put into
the copy of the command that is run.

The command runs in a shell, so every value in it must be quoted with
CXGN::Tools::ShellQuote::shell_quote(), placeholders included: a placeholder is filled in after
quoting, so it should sit inside single quotes, where its value is taken literally.

To create a job object representing an already submitted job, supply a job ID as sp_job_id. 
If constructing a new job to submit(), do not supply an sp_job_id. To specify 
instance variables as arguments, either supply them in the args hash with the appropriate
name or specify them using the class mutator methods (same as accessors). 

=head1 AUTHOR

Ryan Preble <rsp98@cornell.edu>

=cut 

package CXGN::Job;

use Moose;
use Moose::Util::TypeConstraints;
use DateTime;
use DateTime::Format::ISO8601;
use Data::Dumper;
use File::Slurp qw( write_file read_file );
use File::Path qw( make_path );
use JSON::Any;
use File::Spec;
use CXGN::Tools::Run;
use CXGN::People::Schema;
use CXGN::Metadata::Schema;
use CXGN::File;
use Try::Tiny;

use strict;
use warnings;

=head1 PACKAGE VARIABLES

=head2 @CLIENT_ARG_KEYS

The stored job args that may be sent to a client. Everything else stays on the server: the
cxgn_tools_run_config holds server paths, and the cmd is no use to a client (and, on jobs stored
before commands used placeholders, holds the site's database credentials). See client_args().

=cut

our @CLIENT_ARG_KEYS = qw( name job_type submit_page results_page additional_args );

=head2 $SERVER_ONLY_KEY_PATTERN

Keys, at any depth of a job's additional_args, that describe the site rather than the job, or
that hold data only the background script reads, and that are therefore removed before job data
is sent to a client. This is a backstop: site configuration should be given to background
scripts through command placeholders rather than in additional_args.

=cut

our $SERVER_ONLY_KEY_PATTERN = qr/
    ^(?:
        db(?:host|name|user|pass|port)       # database connection settings
      | .*pass(?:word|wd)?                  # any password
      | .*secret.* | .*token | api_?key      # other credentials
      | basepath | rootpath | .*_path       # server paths
      | .*_dir | temp_base | tempfiles?(?:_\w+)?
      | .*_host                              # submit_host and the like
      | cmd | cxgn_tools_run_config          # stored job internals
      | upload_params                        # read by the genotype upload script only
    )$
/xi;

=head2 %STANDARD_PLACEHOLDERS

The command placeholders every job fills in from its own attributes: placeholder name => attribute.

=cut

our %STANDARD_PLACEHOLDERS = (
    DBHOST => 'dbhost',
    DBNAME => 'dbname',
    DBUSER => 'dbuser',
    DBPASS => 'dbpass',
    BASEPATH => 'basepath',
);

=head2 @CLIENT_SECRET_CONFIG_KEYS

The site configuration values that client_secrets() collects, so that the client filters can take
them out of anything a job recorded, wherever they appear.

=cut

our @CLIENT_SECRET_CONFIG_KEYS = qw( dbpass dbuser dbhost dbname archive_path basepath rootpath
    cluster_shared_tempdir tempfiles_base static_datasets_path );

=head1 ACCESSORS

=head2 people_schema()

accessor for CXGN::People::Schema database object

=cut

has 'people_schema' => (isa => 'CXGN::People::Schema',  is => 'rw', required => 1 );

=head2 schema()

accessor for Bio::Chado::Schema database object

=cut

has 'schema' => ( isa => "Bio::Chado::Schema", is => 'rw', required => 1 );

=head2 dbhost()

Database hostname. Required for submitting background jobs.

=cut

has 'dbhost' => (isa => 'Maybe[Str]', is => 'ro', predicate => 'has_dbhost');

=head2 dbname()

Database name. Required for submitting background jobs.

=cut

has 'dbname' => (isa => 'Maybe[Str]', is => 'ro', predicate => 'has_dbname');

=head2 dbuser()

Database username. Required for submitting background jobs.

=cut

has 'dbuser' => (isa => 'Maybe[Str]', is => 'ro', predicate => 'has_dbuser');

=head2 dbpass()

Database password. Required for submitting background jobs.

=cut

has 'dbpass' => (isa => 'Maybe[Str]', is => 'ro', predicate => 'has_dbpass');

=head2 basepath()

Site basepath from $c->config->{basepath}. Required for submitting background jobs.

=cut

has 'basepath' => (isa => 'Maybe[Str]', is => 'ro', predicate => 'has_basepath');

=head2 sp_job_id()

Database ID for submitted job

=cut 

has 'sp_job_id' => ( isa => 'Maybe[Int]', is => 'rw', predicate => 'has_sp_job_id' );

=head2 sp_person_id()

User ID of the owner (submitter) of the job

=cut 

has 'sp_person_id' => ( isa => 'Maybe[Int]', is => 'rw' );

=head2 backend_id()

ID of the job in the CXGN::Tools::Run backend (Slurm job id, tsp job id, ...). Useful for checking job status. 

=cut

has 'backend_id' => ( isa => 'Maybe[Str]', is => 'rw', predicate => 'has_backend_id');

=head2 create_timestamp()

Timestamp of job submission

=cut

has 'create_timestamp' => ( isa => 'Maybe[Str]', is => 'rw');

=head2 finish_timestamp()

Timestamp of job finishing, either successfully or on job failure

=cut

has 'finish_timestamp' => ( isa => 'Maybe[Str]', is => 'rw', predicate => 'has_finish_timestamp');

=head2 status()

Current status of the job. May be stored in DB or may be gathered from the job backend (and then stored)

One of:

 submitted - queued or running
 finished  - completed successfully
 failed    - completed unsuccessfully
 timed_out - ran too long and was stopped
 canceled  - stopped by a user
 consumed  - finished, and its results have since been used by another process (for example, a
             validation job whose data was committed as a final upload). Only a finished job can
             be consumed; see consume(). Like finished, it is a successful end state.

=cut 

has 'status' => ( 
    isa => 'Maybe[Str]',
    isa => enum([qw( submitted finished failed timed_out canceled consumed )]), 
    is => 'rw'
);

=head2 submit_page()

The URL of the page from which this job was submitted

=cut

has 'submit_page' => (isa => 'Maybe[Str]', is => 'rw');

=head2 results_page()

The URL of the page for viewing results (if any)

=cut

has 'results_page' => ( isa => 'Maybe[Str]', is => 'rw', predicate => 'has_results_page');

=head2 job_type()

CVTerm describing what type of submitted job this is. Gathered using the CVTerm ID stored 
in the database row. Can be one of:
- download
- upload
- report
- genotypic_analysis
- phenotypic_analysis
- genomic_prediction
- sequence_analysis
- tool_compatibility

=cut

has 'job_type' => ( 
    isa => 'Maybe[Str]', 
    # isa => enum([qw( download upload report tool_compatibility phenotypic_analysis genotypic_analysis sequence_analysis genomic_prediction )]),
    is => 'rw', 
    predicate => 'has_type'
);

=head2 type_id()

The cvterm_id stored in the database.

=cut

has 'type_id' => ( isa => 'Maybe[Int]', is => 'rw');

=head2 cxgn_tools_run_config()

The configuration options for CXGN::Tools::Run. Sensible defaults are used and accessed with $self->get_default_cxgn_tools_run_config().

Config keys include:

- err_file      err_file, out_file, and temp_base can be left blank for default temp directories
- out_file
- temp_base
- submit_host (probably localhost, but could be a different server)
- queue (batch by default)
- max_cluster_jobs 
- is_cluster (true by default)
- do_cleanup (0 by default)
- sleep (undef by default)
- backend (CXGN::Tools::Run backend plugin, e.g. Slurm or Tsp)

=cut

has 'cxgn_tools_run_config' => (isa => 'Maybe[HashRef]', is => 'rw', predicate => 'has_cxgn_tools_run_config');

=head2 cmd()

The command submitted to be run. If the command contains the placeholder __SP_JOB_ID__, submit()
replaces it with this job's id once the job row has been created. Use this to let a background
script report its own messages and finish status back into the job that started it.

=cut

has 'cmd' => (isa => 'Maybe[Str]', is => 'rw');

=head2 cmd_placeholders()

Values for the placeholders in cmd beyond the standard ones (see %STANDARD_PLACEHOLDERS), keyed by
placeholder name without the underscores, e.g. { ARCHIVE_PATH => $archive_path } for
__ARCHIVE_PATH__. Never stored.

=cut

has 'cmd_placeholders' => (isa => 'HashRef', is => 'rw', default => sub { {} });

=head2 name()

The name of the job.

=cut

has 'name' => (isa => 'Maybe[Str]', is => 'rw');

=head2 additional_args()

Hashref for additional arguments that may be tailored to a specific job. Not standardized in any way. 

=cut

has 'additional_args' => (isa => 'Maybe[HashRef]', is => 'rw');

=head1 INSTANCE METHODS

=cut

sub BUILD {
    my $self = shift;
    my $args = shift;

    my $bcs_schema = $args->{schema};
    my $people_schema = $args->{people_schema};

    if (!$self->has_sp_job_id()) { # New job, no ID yet.
        $self->type_id(scalar(_job_type_id($bcs_schema, $self->job_type())));
        $self->create_timestamp(DateTime->now(time_zone => 'local')->strftime('%Y-%m-%d %H:%M:%S'));
        if (!$self->has_cxgn_tools_run_config()) {
            $self->cxgn_tools_run_config($self->get_default_cxgn_tools_run_config());
        }

    } else { #existing job, retrieve from DB
        my $row = _prepare_people_schema($self->people_schema())->resultset("SpJob")->find({ sp_job_id => $self->sp_job_id() });
        if (!$row) { die "The job with id ".$self->sp_job_id()." does not exist"; }
        my $job_args = $row->args() ? JSON::Any->decode($row->args()) : undef;
        $self->type_id($row->type_id());
        my $cvterm_row;
        if ($row->type_id()) {
            $cvterm_row = $self->schema()->resultset("Cv::Cvterm")->find({cvterm_id => $row->type_id()});
            $self->job_type($cvterm_row->name());
        } elsif ($job_args && $job_args->{job_type}) {
            # a job stored without its type id: the type name is in its args
            $self->job_type($job_args->{job_type});
            $self->type_id(scalar(_job_type_id($self->schema(), $job_args->{job_type})));
        }
        $self->create_timestamp($row->create_timestamp());
        $self->finish_timestamp($row->finish_timestamp());
        $self->sp_person_id($row->sp_person_id());
        $self->backend_id($row->backend_id());
        $self->status($row->status());
        $self->submit_page($job_args->{submit_page});
        $self->results_page($job_args->{results_page});
        $self->name($job_args->{name});
        $self->additional_args($job_args->{additional_args});
        $self->cxgn_tools_run_config($job_args->{cxgn_tools_run_config});
        $self->cmd($job_args->{cmd});
    }
}

# cvterm_id of a job type (cv 'job_type'), created when missing. Before this
# was fixed, a missing type was created with create_with({ cv_id => ... }),
# which ignores cv_id and puts the term in the 'null' cv: the job got no type
# id and the term was never found again. Such a term is moved to 'job_type'.
sub _job_type_id {
    my ($schema, $job_type) = @_;
    return if !$schema || !defined($job_type) || $job_type eq '';
    my $cv = $schema->resultset("Cv::Cv")->find_or_create({ name => 'job_type' });
    my $cvterm_rs = $schema->resultset("Cv::Cvterm");
    my $cvterm = $cvterm_rs->find({ name => $job_type, cv_id => $cv->cv_id(), is_obsolete => 0 });
    if (!$cvterm) {
        my $misplaced = $cvterm_rs->search(
            { 'me.name' => $job_type, 'cv.name' => 'null', 'dbxref.accession' => "autocreated:$job_type" },
            { join => [ 'cv', 'dbxref' ] }
        )->first();
        if ($misplaced) {
            $misplaced->update({ cv_id => $cv->cv_id() });
            $cvterm = $misplaced;
        } else {
            $cvterm = $cvterm_rs->create_with({ name => $job_type, cv => $cv });
        }
    }
    return $cvterm->cvterm_id();
}

=head2 _prepare_people_schema($people_schema)

Internal helper. people_schema() and schema() (and often metadata_schema()/phenome_schema())
are frequently constructed by callers sharing one physical database handle across all four
DBIx::Class schema objects, each with its own C<on_connect_do> that sets the search path for
its own schema (see e.g. bin/upload_genotype_data.pl). DBIx::Class only runs a schema's
on_connect_do the first time that particular schema object issues a query, so if any of the
other schema objects sharing the connection gets queried for the first time after
people_schema has already connected, it silently overwrites the shared connection's search
path with its own, leaving sgn_people off of it. Every SpJob query after that then fails with
"relation sp_job does not exist", even though people_schema itself was configured correctly.
Call this immediately before any SpJob query to force sgn_people back onto the search path
regardless of what else has touched the shared connection since.

=cut

sub _prepare_people_schema {
    my $people_schema = shift;
    $people_schema->storage->dbh->do('SET search_path TO public, sgn, sgn_people');
    return $people_schema;
}

=head2 check_status()

Checks the status of the job and updates it (including finish_timestamp) as necessary. Returns current job status, or nothing if job is not yet submitted.

=cut

sub check_status {
    my $self = shift;

    my $backend_id = $self->backend_id();

    if ($self->status() eq "canceled" || $self->status() eq "failed" || $self->status() eq "timed_out" || $self->status() eq "finished" || $self->status() eq "consumed") { #just return a finish state if already recorded
        return $self->status();
    }

    my $finish_timestamp = $self->finish_timestamp();
    if ($finish_timestamp) {
        if ($self->status() ne "canceled" && $self->status() ne "failed" && $self->status() ne "timed_out" && $self->status() ne "consumed") { #if there's a timestamp and the job doesn't already have and end state, then mark it as done
            # A job whose script reports its own result has not succeeded just because it
            # ended. Normally record_exit() has already caught this; this covers jobs whose
            # command did not pass on an exit code.
            if (!$self->fail_if_unreported()) {
                $self->status("finished");
                $self->store();
            }
        } 
    } else { # no finish timestamp in db. Is this job running? Or did it die?
        if (defined($backend_id)) {
            return scalar($self->update_status_from_backend());
        } else { #job has no backend ID and no finish timestamp.
            if (!$self->create_timestamp()) { #something is weird if it has no create timestamp. 
                $self->status("failed");
                $self->store();
            } else { # no backend id, but has a create timestamp and no finish timestamp. 
                my $now = DateTime->now(time_zone => 'local');
                my $create_timestamp = $self->create_timestamp();
                $create_timestamp =~ s/ /T/;
                my $start_time = DateTime::Format::ISO8601->parse_datetime($create_timestamp);
                my $age = ( $now->epoch - $start_time->epoch ) / 86400;
                if ($age > 1) {
                    $self->status("timed_out");
                    $self->store();
                } else { # no backend, no create timestamp, no finish timestamp, but hasn't been running long
                    $self->status("submitted");
                    $self->store();
                }
            }
        }
    }
    return $self->status();
}


=head2 delete()

Permanently deletes the job row from the database. Dismissing a job does not use this; see obsolete().

=cut

sub delete {
    my $self = shift;

    if (!$self->has_sp_job_id()) {
        die "Deletion has no meaning for jobs that have not yet been stored.\n";
    } 

    my $row = _prepare_people_schema($self->people_schema())->resultset("SpJob")->find({ sp_job_id => $self->sp_job_id() });

    if (!$row){
        die "The specified job does not exist in the database.\n";
    }

    try {
        $row->delete();
    } catch {
        die "An error occurred deleting job from database: $_\n";
    } ;
}

=head2 obsolete()

Marks the job as obsolete (dismissed). The row stays in sgn_people.sp_job, but the job listing
methods leave it out. The flag is written directly to the row and is not part of store(), so a
background script that still holds this job and stores its result afterwards does not undo it.

=cut

sub obsolete {
    my $self = shift;

    if (!$self->has_sp_job_id()) {
        die "Dismissal has no meaning for jobs that have not yet been stored.\n";
    }

    my $rs = _prepare_people_schema($self->people_schema())->resultset("SpJob")->search({ sp_job_id => $self->sp_job_id() });

    if (!$rs->count()){
        die "The specified job does not exist in the database.\n";
    }

    try {
        $rs->update({ is_obsolete => 1 });
    } catch {
        die "An error occurred dismissing job: $_\n";
    } ;
}

=head2 cancel()

If the job is still alive and running, kills it through its CXGN::Tools::Run backend.

=cut

sub cancel {
    my $self = shift;

    if (!$self->has_backend_id()) {
        die "Cannot cancel a job without a backend ID.\n";
    }

    try {
        $self->run_object()->cancel();

        $self->status('canceled');
        my $formatted_time = DateTime->now(time_zone => 'local')->strftime('%Y-%m-%d %H:%M:%S');
        $self->finish_timestamp($formatted_time);
        $self->store();
    } catch {
        die "Error canceling job: $_\n";
    } ;
}

=head2 consume()

Marks a finished job as consumed, recording that its results have been used by another process,
such as a validation job whose data was committed as a final upload. Dies unless the job is
finished; jobs that are still in progress, failed, timed out or were canceled cannot be consumed.
Consuming an already consumed job does nothing, since its results can be used more than once.
The job is consumed whether or not whatever used its results goes on to succeed.

=cut

sub consume {
    my $self = shift;

    if (!$self->has_sp_job_id()) {
        die "Only stored jobs can be consumed.\n";
    }

    my $status = $self->check_status() // '';

    return if $status eq "consumed";

    if ($status ne "finished") {
        die "Job ".$self->sp_job_id()." cannot be consumed because it is not finished (its status is \"$status\").\n";
    }

    $self->update_status("consumed");
}

=head2 submit()

Creates a CXGN::Tools::Run object and runs the current job. Stores job data in a new db row. Returns sp_job_id. 

=cut

sub submit {
    my $self = shift;
    my $placeholders = shift;
    if ($placeholders) {
        $self->cmd_placeholders({ %{$self->cmd_placeholders()}, %$placeholders });
    }
    if (!$self->has_dbhost() || !$self->has_dbname() || !$self->has_dbuser() || !$self->has_dbpass() || !$self->has_basepath()) {
        die "Cannot submit background jobs without db connection parameters and site basepath!\n";
    }
    my $dbhost = $self->dbhost();
    my $dbname = $self->dbname();
    my $dbuser = $self->dbuser();
    my $dbpass = $self->dbpass();
    my $basepath = $self->basepath();

    if ($self->has_sp_job_id()) {
        die "This job has already been submitted!\n";
    }

    if (!$self->cmd()) {
        die "Background jobs must have a command to run.\n";
    }

    my $cmd = $self->cmd();

    # Fail on a placeholder without a value before anything is stored or run.
    $self->fill_placeholders($cmd);

    my $cxgn_tools_run_config;
    
    if (!$self->has_cxgn_tools_run_config()) {
        $cxgn_tools_run_config = $self->get_default_cxgn_tools_run_config();
    } else {
        $cxgn_tools_run_config = $self->cxgn_tools_run_config();
    }

    my $sp_job_id = $self->store();

    # A background script that reports its own success/error messages needs to know which job
    # it belongs to, but the id doesn't exist until the row above is created. Commands can use
    # __SP_JOB_ID__ as a placeholder and have it filled in here. The id is no secret, so it is
    # filled into the stored command as well.
    if ($cmd =~ m/__SP_JOB_ID__/) {
        $cmd =~ s/__SP_JOB_ID__/$sp_job_id/g;
        $self->cmd($cmd);
    }

    # The other placeholders are only filled into the command that is run, never into the stored one.
    my $finish_timestamp_cmd = $self->generate_finish_timestamp_cmd();
    my $run_cmd = $self->fill_placeholders("(".$cmd.$finish_timestamp_cmd.")");

    my $job;
    my $backend_id;
    my $status;

    try {

        $job = CXGN::Tools::Run->new($cxgn_tools_run_config);
        print STDERR "Submitting job: \n$cmd\n";
        $job->is_cluster(1);
        $job->run_cluster($run_cmd);

        $self->cxgn_tools_run_config->{err} = $job->err_file();
        $self->cxgn_tools_run_config->{out} = $job->out_file();

        $backend_id = $job->cluster_job_id();
        $status = 'submitted';
    } catch {
        $self->update_status('failed');
        # CXGN::Tools::Run puts the failed command, with its placeholders filled in, in its error,
        # and callers pass this error on to the user, so the values are taken out again first.
        die "An error occurred trying to submit a background job.\n".$self->redact_text($_)."\n";
    } ;

    $self->backend_id($backend_id);
    $self->cxgn_tools_run_config->{out_file} = $job->out_file();
    $self->cxgn_tools_run_config->{jobid} = $job->jobid();
    $self->{run_object} = $job; # see run_object()
    $self->update_status($status);

    return $sp_job_id;
}

=head2 store()

Stores job data in a new db row.

The command is stored with its placeholders, not their values. As a safety net, any placeholder
value that was written into the command directly is put back as its placeholder before storing.

=cut

sub store {
    my $self = shift;
    try {
        
        if ($self->has_sp_job_id()) {
            my $row = _prepare_people_schema($self->people_schema())->resultset("SpJob")->find( { sp_job_id => $self->sp_job_id() });
            $row->backend_id($self->backend_id());
            $row->create_timestamp($self->create_timestamp() ? $self->create_timestamp() : DateTime->now(time_zone => 'local')->strftime('%Y-%m-%d %H:%M:%S'));
            $row->finish_timestamp($self->finish_timestamp());
            $row->args(JSON::Any->encode({
                cxgn_tools_run_config => $self->cxgn_tools_run_config(),
                name => $self->name(),
                cmd => $self->mask_placeholder_values($self->cmd()),
                results_page => $self->results_page(),
                submit_page => $self->submit_page(),
                additional_args => $self->additional_args(),
                job_type => $self->job_type()
            }));
            $row->sp_person_id($self->sp_person_id());
            $row->status($self->status());
            $row->type_id($self->type_id());
            $row->update();
        } else {
            my $cvterm_id = $self->type_id() || _job_type_id($self->schema(), $self->job_type());
            my $row = _prepare_people_schema($self->people_schema())->resultset("SpJob")->create({
                backend_id => $self->backend_id(),
                args => JSON::Any->encode({
                    cxgn_tools_run_config => $self->cxgn_tools_run_config(),
                    name => $self->name(),
                    cmd => $self->mask_placeholder_values($self->cmd()),
                    results_page => $self->results_page(),
                    submit_page => $self->submit_page(),
                    additional_args => $self->additional_args(),
                    job_type => $self->job_type()
                }),
                sp_person_id => $self->sp_person_id(),
                status => $self->status(),
                finish_timestamp => $self->finish_timestamp(),
                type_id => $cvterm_id,
                create_timestamp => DateTime->now(time_zone => 'local')->strftime('%Y-%m-%d %H:%M:%S')
            });
            $self->sp_job_id($row->sp_job_id());
        }
    } catch {
        die "Error storing job in database!$_\n";
    } ;
    
    return $self->sp_job_id();
}

=head2 generate_finish_timestamp_cmd();

Generates a command that gives the finish timestamp. Use to append to a cmd before submitting a job.
Like any command, it refers to the database settings through placeholders; see fill_placeholders().

=cut

sub generate_finish_timestamp_cmd {
    my $self = shift;
    if (!$self->has_dbhost() || !$self->has_dbname() || !$self->has_dbuser() || !$self->has_dbpass() || !$self->has_basepath()) {
        die "Cannot create the finish timestamp script without db connection parameters and site basepath!\n";
    }
    if (!$self->has_sp_job_id()) {
        die "Can't generate a finish timestamp if job has no id.\n";
    } 

    my $sp_job_id = $self->sp_job_id();

    # The job's exit code is saved before the timestamp is recorded and given back as the exit
    # code of the whole command, so that the backend (and record_finish_timestamp.pl) see whether
    # the job's own command failed, rather than whether recording the timestamp did.
    return ";
sp_job_exit_code=\$?;
perl '__BASEPATH__/bin/record_finish_timestamp.pl' -H '__DBHOST__' -D '__DBNAME__' -U '__DBUSER__' -P '__DBPASS__' -j $sp_job_id -e \$sp_job_exit_code ;
exit \$sp_job_exit_code
";
}

=head2 retrieve_finish_timestamp()

Check the database for a finish timestamp. Useful if you created a job object for job submission, and want to 
check for a finish timestamp before the object has been destroyed and reformed. 

=cut

sub retrieve_finish_timestamp {
    my $self = shift;

    my $row = _prepare_people_schema($self->people_schema())->resultset("SpJob")->find({ sp_job_id => $self->sp_job_id() });

    my $finish_timestamp = $row->finish_timestamp() ? $row->finish_timestamp() : "";
    $self->finish_timestamp($finish_timestamp);
    return $finish_timestamp;
}

=head2 update_status($status)

Update the status of the job and store with the new value.

=cut

sub update_status {
    my $self = shift;
    my $new_status = shift;

    if ($new_status eq "finished") {
        $self->finish_timestamp(DateTime->now(time_zone => 'local')->strftime('%Y-%m-%d %H:%M:%S'));
    }

    $self->status($new_status);
    $self->store();

    if ($new_status eq "finished") {
        $self->_tag_final_upload_file();
    }
}

=head2 _tag_final_upload_file()

Internal helper called by update_status() whenever a job finishes successfully.
Final upload jobs (job_type "upload" with a true "final_upload" key in
additional_args) carry the file_id of the file they uploaded in additional_args;
tag that file "processed" now that the upload job it belongs to is done. Does
nothing for jobs that aren't final uploads.

=cut

sub _tag_final_upload_file {
    my $self = shift;

    my $additional_args = $self->additional_args();
    my $file_id = $additional_args ? $additional_args->{file_id} : undef;

    return unless $self->has_type() && $self->job_type() eq "upload" && $additional_args->{final_upload} && $file_id;

    my $metadata_schema = CXGN::Metadata::Schema->connect(sub { $self->schema->storage->dbh() });
    my $file = CXGN::File->new({
        file_id => $file_id,
        metadata_schema => $metadata_schema,
        archive_path => '' # not needed to add a tag; only used by get_path()
    });
    $file->add_tag("processed");
}

=head2 reports_own_result()

True for jobs whose command records its own end state and messages on the job, which is every
upload job (validations and final uploads). For these, a job that ends without having recorded
a result has failed, whatever its exit code.

=cut

sub reports_own_result {
    my $self = shift;
    my $additional_args = $self->additional_args() || {};
    return ($self->has_type() && ($self->job_type() // '') eq 'upload'
        && ($additional_args->{final_upload} || $additional_args->{is_validation})) ? 1 : 0;
}

=head2 record_exit($exit_code)

Called by bin/record_finish_timestamp.pl once a job's command has ended, with the command's exit
code. A job that is still "submitted" at that point ended without recording an end state; it is
marked failed, with a message saying so, if its command failed or if it was supposed to report its
own result. Other jobs that exit cleanly are left for check_status() to mark finished.

=cut

sub record_exit {
    my $self = shift;
    my $exit_code = shift;
    return $self->fail_if_unreported($exit_code);
}

=head2 fail_if_unreported($exit_code, $reason)

If the job has not recorded an end state, and either its command failed ($exit_code is non-zero,
or $reason says how the job was stopped) or it reports its own result, marks it failed and adds an
error message explaining that it ended without reporting a result, so that its report is never
empty. Returns true if it marked the job failed.

=cut

sub fail_if_unreported {
    my $self = shift;
    my $exit_code = shift;
    my $reason = shift;

    my $status = $self->status() // '';
    return 0 if $status ne '' && $status ne 'submitted';

    if (!$reason) {
        if (defined($exit_code) && $exit_code =~ /^\d+$/ && $exit_code != 0) {
            if ($exit_code > 128) {
                my $signal = $exit_code - 128;
                $reason = "was stopped by signal $signal";
                $reason .= " (usually because it ran out of memory)" if $signal == 9;
            } else {
                $reason = "exited with code $exit_code";
            }
        } elsif ($self->reports_own_result()) {
            $reason = "ended";
        } else {
            return 0;
        }
    }

    my $message = "Job ".($self->sp_job_id() // '')." $reason without reporting a result. A site administrator can find out why in the job's error log.";

    $self->additional_args({}) if !$self->additional_args();
    my $existing = $self->additional_args->{error_messages};
    $self->additional_args->{error_messages} = $existing ? "$existing<br>$message" : $message;

    $self->update_status('failed');
    return 1;
}

=head2 run_object()

The CXGN::Tools::Run object of a submitted job, rebuilt from its stored
cxgn_tools_run_config and backend_id. All interaction with the job queue
(state, cancel) goes through it, so that CXGN::Job works with any
CXGN::Tools::Run backend.

=cut

sub run_object {
    my $self = shift;

    if (!$self->has_backend_id()) {
        die "Job has not been submitted!\n";
    }
    return $self->{run_object} if $self->{run_object};

    my %config = %{ $self->cxgn_tools_run_config() || $self->get_default_cxgn_tools_run_config() };
    $config{backend} ||= 'Slurm'; # jobs stored before the backend was recorded

    # use the job's own jobid and tempdir, so that no new job dir is created
    my $jobid = $config{jobid} || 'sp_job_'.($self->sp_job_id() // 'unknown');
    my %run_args = (%config, is_cluster => 1, jobid => $jobid, cluster_job_id => "".$self->backend_id());
    $run_args{job_tempdir} = File::Spec->catdir($config{temp_base}, $jobid) if $config{temp_base};

    $self->{run_object} = CXGN::Tools::Run->new(\%run_args);
    return $self->{run_object};
}

=head2 update_status_from_backend()

Query the job's CXGN::Tools::Run backend for the job's state, update the database status,
and return the new status. In list context, also returns the backend's description of the
state. Jobs that are still queued or running after two days are canceled and marked
timed_out. Jobs the backend doesn't know (anymore) stay submitted for a day, then are
marked failed.

=cut

sub update_status_from_backend {
    my $self = shift;

    my ($state, $backend_state) = $self->run_object()->job_state();

    my $job_status;
    if ($state eq 'queued' || $state eq 'running') {
        if ($self->_age_in_days() >= 2) {
            $self->run_object()->cancel();
            $job_status = 'timed_out';
        } else {
            $job_status = 'submitted';
        }
    }
    elsif ($state eq 'finished' || $state eq 'failed' || $state eq 'canceled' || $state eq 'timed_out') {
        $job_status = $state;
    }
    else {
        $job_status = $self->_age_in_days() > 1 ? 'failed' : 'submitted';
    }

    # The job has ended without its script recording a result (the script records an end state
    # itself, so it would not be checked here otherwise). Say why, rather than leaving an empty
    # report, and do not call a job that had to report its own result a success.
    if ($job_status eq 'failed') {
        $self->fail_if_unreported(undef, "was stopped by the job queue (".($backend_state // "unknown state").")");
        return wantarray ? ($self->status(), $backend_state) : $self->status();
    }
    if ($job_status eq 'finished' && $self->fail_if_unreported()) {
        return wantarray ? ($self->status(), $backend_state) : $self->status();
    }

    $self->update_status($job_status);

    return wantarray
        ? ($job_status, $backend_state)
        : $job_status;
}

=head2 update_status_from_slurm()

Old name of update_status_from_backend(), kept for existing callers.

=cut

sub update_status_from_slurm {
    my $self = shift;
    return $self->update_status_from_backend(@_);
}

sub _age_in_days {
    my $self = shift;

    my $create_timestamp = $self->create_timestamp() or return 0;
    $create_timestamp =~ s/ /T/;
    my $start_time = DateTime::Format::ISO8601->parse_datetime($create_timestamp);
    return (DateTime->now(time_zone => 'local')->epoch - $start_time->epoch) / 86400;
}

=head2 get_default_cxgn_tools_run_config()

Returns a hashref of the default config options for cxgn tools run. Used when no cxgn_tools_run_config found.

=cut

sub get_default_cxgn_tools_run_config {
    my $self = shift;

    my $cxgn_tools_run_config = {
        #'err_file' => $err_file,
        'submit_host' => 'localhost',
        #'out_file' => $out_file,
        #'temp_base' => $temp_base, 
        'queue' => 'batch',
        'max_cluster_jobs' => 1000000000,
        'is_cluster' => 1,
        'do_cleanup' => 0,
        'sleep' => undef,
        'backend' => 'Tsp'
    };

    return $cxgn_tools_run_config;
}

=head2 wait($timeout)

Blocking wait. Returns control when the job is finished.

Waits at most $timeout seconds, defaulting to four hours, which is long enough for
anything that legitimately runs this long (a genomic selection model, say) and short
enough that a job that will never finish does not hold its caller forever. A caller
that knows its job should be quicker than that should say so: a web request waiting
on an upload blocks a server worker for as long as it waits, so an upload that stalls
takes a worker with it until the timeout expires.

Gives up by canceling the job and recording it as timed out, then dies, so that a
caller who cannot do anything useful without the job's results hears about it instead
of reading them back as though the job had finished.

=cut 

sub wait {
    my $self = shift;
    my $timeout = shift;
    $timeout = 14400 if !defined($timeout);

    # Elapsed time, not iterations: every pass shells out to the workload manager, so counting
    # loops would make the timeout mean something other than what it says.
    my $started = time();
    while($self->alive()) {
        if (time() - $started >= $timeout) {
            # A job that cannot be canceled is still a job that timed out, so record and report
            # that either way rather than letting the workload manager's failure stand in for it.
            my $cancel_error;
            try {
                $self->cancel();
            } catch {
                $cancel_error = $_;
            } ;
            $self->update_status('timed_out');
            my $message = "Job ".$self->sp_job_id()." did not finish within $timeout seconds.\n";
            $message .= $cancel_error if $cancel_error;
            die $message;
        }
        sleep (1);
    }

    return;
}

=head2 alive()

Returns true as long as the job's CXGN::Tools::Run backend says the job is queued or running.

=cut

sub alive {
    my $self = shift;

    my ($state) = $self->run_object()->job_state();
    return ($state eq 'queued' || $state eq 'running') ? 1 : 0;
}

=head2 placeholder_values()

Returns a hashref of every command placeholder this job has a value for, by name without the
underscores: the standard ones (see %STANDARD_PLACEHOLDERS) from the job's attributes, and those in
cmd_placeholders().

=cut

sub placeholder_values {
    my $self = shift;
    my %values;
    foreach my $name (keys %STANDARD_PLACEHOLDERS) {
        my $attribute = $STANDARD_PLACEHOLDERS{$name};
        $values{$name} = $self->$attribute() if defined($self->$attribute());
    }
    my $extra = $self->cmd_placeholders() || {};
    foreach my $name (keys %$extra) {
        $values{$name} = $extra->{$name} if defined($extra->{$name});
    }
    return \%values;
}

=head2 fill_placeholders($text)

Returns $text with every __NAME__ placeholder this job has a value for replaced by that value.
Dies if $text uses a standard placeholder, or one named in cmd_placeholders(), that has no value,
so that a command never runs with a placeholder left in it. Other text between double underscores
is left alone, since commands also carry names that users chose.

Use this to run a job's command yourself; submit() calls it for you. Never store what it returns.

=cut

sub fill_placeholders {
    my $self = shift;
    my $text = shift;
    return $text if !defined($text);

    my $values = $self->placeholder_values();
    foreach my $name (keys %$values) {
        my $value = $values->{$name};
        $text =~ s/__\Q$name\E__/$value/g;
    }

    my %known = map { $_ => 1 } (keys %STANDARD_PLACEHOLDERS, keys %{$self->cmd_placeholders() || {}});
    my @missing = grep { $known{$_} } ($text =~ m/__([A-Z][A-Z0-9_]*?)__/g);
    if (@missing) {
        my %seen;
        die "No value was given for the command placeholder(s) ".join(", ", map { "__${_}__" } grep { !$seen{$_}++ } @missing).".\n";
    }
    return $text;
}

=head2 mask_placeholder_values($text)

The reverse of fill_placeholders(): returns $text with every value this job has for a placeholder
put back as its __NAME__ placeholder, longest value first (so that a path is masked before a shorter
path it contains). Values shorter than 4 characters are left alone, as they could match anywhere.

=cut

sub mask_placeholder_values {
    my $self = shift;
    my $text = shift;
    return $text if !defined($text) || ref($text);

    my $values = $self->placeholder_values();
    foreach my $name (sort { length($values->{$b}) <=> length($values->{$a}) } keys %$values) {
        my $value = $values->{$name};
        next if length($value) < 4;
        $text =~ s/\Q$value\E/__${name}__/g;
    }
    return $text;
}

=head2 redact_text($text, \@secrets)

Returns $text with database credentials and site configuration taken out:

=over

=item * the value of any -P option, which is how background scripts are given the database password;

=item * when called on a job object, every value it has for a placeholder (see mask_placeholder_values());

=item * every value in \@secrets (see client_secrets()), longest first.

=back

Can also be called as a class method.

=cut

sub redact_text {
    my $self = shift;
    my $text = shift;
    my $secrets = shift || [];
    return $text if !defined($text) || ref($text);

    $text =~ s/(\s-P\s+)("[^"]*"|'[^']*'|\S+)/$1***/g;
    $text = $self->mask_placeholder_values($text) if ref($self);
    foreach my $secret (sort { length($b) <=> length($a) } grep { defined($_) && length($_) >= 4 } @$secrets) {
        $text =~ s/\Q$secret\E/***/g;
    }
    return $text;
}

=head2 client_secrets($config)

Class method. Returns an arrayref of the site configuration values (from a Catalyst config, or any
hashref with the same keys) that must never reach a client; see @CLIENT_SECRET_CONFIG_KEYS. Pass it
to client_args() and scrub_client_data(), which take these values out of anything a job recorded.

=cut

sub client_secrets {
    my $class = shift;
    my $config = shift || {};
    return [ grep { defined($_) && !ref($_) && length($_) >= 4 } map { $config->{$_} } @CLIENT_SECRET_CONFIG_KEYS ];
}

=head2 client_args($job_args, \@secrets)

Class method. Returns a copy of a job's stored args (as decoded from sp_job.args) that is safe
to send to a client: only the keys in @CLIENT_ARG_KEYS are kept, and additional_args goes
through scrub_client_data(). Use this, or scrub_client_data(), wherever job data leaves the server.

=cut

sub client_args {
    my $class = shift;
    my $job_args = shift;
    my $secrets = shift;
    return {} if ref($job_args) ne 'HASH';

    my %client_args;
    foreach my $key (@CLIENT_ARG_KEYS) {
        next if !exists($job_args->{$key});
        $client_args{$key} = $key eq 'additional_args'
            ? $class->scrub_client_data($job_args->{$key}, $secrets)
            : $job_args->{$key};
    }
    return \%client_args;
}

=head2 scrub_client_data($data, \@secrets)

Class method. Returns a deep copy of $data (usually a job's additional_args, or part of it) with
every hash key matching $SERVER_ONLY_KEY_PATTERN removed, at any depth, and every string passed
through redact_text() with \@secrets (see client_secrets()). Messages need the secrets: a script
can repeat a value it was given, and a placeholder value can end up inside text a user chose. The
original is not changed, so server code can keep using it.

=cut

sub scrub_client_data {
    my $class = shift;
    my $data = shift;
    my $secrets = shift;

    if (ref($data) eq 'HASH') {
        my %copy;
        foreach my $key (keys %$data) {
            next if $key =~ $SERVER_ONLY_KEY_PATTERN;
            $copy{$key} = $class->scrub_client_data($data->{$key}, $secrets);
        }
        return \%copy;
    }
    if (ref($data) eq 'ARRAY') {
        return [ map { $class->scrub_client_data($_, $secrets) } @$data ];
    }
    if (!ref($data)) {
        return CXGN::Job->redact_text($data, $secrets);
    }
    return $data; # JSON booleans and the like
}

=head1 CLASS METHODS

=head2 get_user_submitted_jobs(bcs_schema, people_schema, user_id, user_role)

Returns a listref of sp_job_ids submitted by the given user id (all users' jobs if curator). Obsolete (dismissed) jobs are left out.

=cut

sub get_user_submitted_jobs {
    my $class = shift;
    my $bcs_schema = shift;
    my $people_schema = shift;
    my $sp_person_id = shift;
    my $user_role = shift;

    if (!$sp_person_id) {
        die "Need a user id\n";
    }

    my @user_jobs = ();
    
    my $rs;
    if ($user_role eq 'curator') {
        $rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search(
            { 'me.is_obsolete' => 0 },
            {
                join     => 'sp_person',
                order_by => [
                    { -asc  => 'sp_person.first_name' },
                    { -asc  => 'sp_person.last_name' },
                    { -desc => 'me.create_timestamp' },
                ],
            },
        );
    } else {
        $rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search(
            { 'me.sp_person_id' => $sp_person_id, 'me.is_obsolete' => 0 },
            { order_by => { -desc => 'me.create_timestamp' } },
        );
    }

    while (my $row = $rs->next()){
        push @user_jobs, $row->sp_job_id();
    }

    return \@user_jobs;
}

=head2 obsolete_dead_jobs(bcs_schema, people_schema, user_id, is_curator)

Marks dead jobs (failed or timed out) belonging to a user_id as obsolete (dismissed). All such jobs if curator.

=cut

sub obsolete_dead_jobs {
    my $class = shift;
    my $bcs_schema = shift;
    my $people_schema = shift;
    my $sp_person_id = shift;
    my $is_curator = shift;

    if (!$sp_person_id) {
        die "Need to supply a user id.\n";
    } 

    if ($is_curator) {
        try {
            my @job_ids;
            my $rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { is_obsolete => 0, status => { in => ['failed', 'timed_out'] } });
            while(my $row = $rs->next()) {
                push @job_ids, $row->sp_job_id();
            }
            foreach my $job_id (@job_ids){
                my $job = $class->new({
                    people_schema => $people_schema,
                    schema => $bcs_schema,
                    sp_job_id => $job_id
                });
                $job->obsolete();
            }
        } catch {
            die "Encountered an error trying to dismiss jobs: $_\n";
        } ;
    } else {
        try {
            my @job_ids;
            my $rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { sp_person_id => $sp_person_id, is_obsolete => 0, status => { in => ['failed', 'timed_out'] } });
            while(my $row = $rs->next()) {
                push @job_ids, $row->sp_job_id();
            }
            foreach my $job_id (@job_ids){
                my $job = $class->new({
                    people_schema => $people_schema,
                    schema => $bcs_schema,
                    sp_job_id => $job_id
                });
                $job->obsolete();
            }
        } catch {
            die "Encountered an error trying to dismiss jobs: $_\n";
        } ;
    }
} 

=head2 obsolete_jobs_older_than(bcs_schema, people_schema, user_id, time_limit, is_curator)

Marks jobs belonging to user_id older than the given time string as obsolete (dismissed). All such jobs if curator.

=cut

sub obsolete_jobs_older_than {
    my $class = shift;
    my $bcs_schema = shift;
    my $people_schema = shift;
    my $sp_person_id = shift;
    my $time_limit = shift;
    my $is_curator = shift;

    if (!$sp_person_id || !$time_limit) {
        die "Need to supply a user id and a time interval.\n";
    } 

    my $timetable = {
        'one_week' => 7,
        'one_month' => 30,
        'six_months' => 180,
        'one_year' => 365
    };

    $time_limit = $timetable->{$time_limit};

    if ($is_curator) {
        try {
            my @job_ids;
            my $rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { is_obsolete => 0 });
            while(my $row = $rs->next()) {
                my $create_timestamp = $row->create_timestamp();
                $create_timestamp =~ s/ /T/;
                my $start_time = DateTime::Format::ISO8601->parse_datetime($create_timestamp);
                my $now = DateTime->now(time_zone => 'local');
                my $age = ( $now->epoch - $start_time->epoch ) / 86400;

                if ($age > $time_limit) {
                    push @job_ids, $row->sp_job_id();
                }
            }
            foreach my $job_id (@job_ids) {
                my $job = $class->new({
                    people_schema => $people_schema,
                    schema => $bcs_schema,
                    sp_job_id => $job_id
                });
                $job->obsolete();
            }
        } catch {
            die "Encountered an error trying to dismiss jobs: $_\n";
        } ;
    } else {
        try {
            my @job_ids;
            my $rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { sp_person_id => $sp_person_id, is_obsolete => 0 });
            while(my $row = $rs->next()) {
                my $create_timestamp = $row->create_timestamp();
                $create_timestamp =~ s/ /T/;
                my $start_time = DateTime::Format::ISO8601->parse_datetime($create_timestamp);
                my $now = DateTime->now(time_zone => 'local');
                my $age = ( $now->epoch - $start_time->epoch ) / 86400;

                if ($age > $time_limit) {
                    push @job_ids, $row->sp_job_id();
                }
            }
            foreach my $job_id (@job_ids) {
                my $job = $class->new({
                    people_schema => $people_schema,
                    schema => $bcs_schema,
                    sp_job_id => $job_id
                });
                $job->obsolete();
            }
        } catch {
            die "Encountered an error trying to dismiss jobs: $_\n";
        } ;
    }
}

=head2 obsolete_finished_jobs(bcs_schema, people_schema, user_id, is_curator)

Marks finished, consumed and canceled jobs for the given user as obsolete (dismissed). All such jobs if curator.

=cut

sub obsolete_finished_jobs {
    my $class = shift;
    my $bcs_schema = shift;
    my $people_schema = shift;
    my $sp_person_id = shift;
    my $is_curator = shift;

    if (!$sp_person_id) {
        die "Need to supply a user id.\n";
    } 

    if ($is_curator) {
        try {
            my @job_ids;
            my $rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { is_obsolete => 0, status => { in => ['finished', 'consumed', 'canceled'] } });
            while(my $row = $rs->next()) {
                push @job_ids, $row->sp_job_id();
            }
            foreach my $job_id (@job_ids){
                my $job = $class->new({
                    people_schema => $people_schema,
                    schema => $bcs_schema,
                    sp_job_id => $job_id
                });
                $job->obsolete();
            }
        } catch {
            die "Encountered an error trying to dismiss jobs: $_\n";
        } ;
    } else {
        try {
            my @job_ids;
            my $rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { sp_person_id => $sp_person_id, is_obsolete => 0, status => { in => ['finished', 'consumed', 'canceled'] } });
            while(my $row = $rs->next()) {
                push @job_ids, $row->sp_job_id();
            }
            foreach my $job_id (@job_ids){
                my $job = $class->new({
                    people_schema => $people_schema,
                    schema => $bcs_schema,
                    sp_job_id => $job_id
                });
                $job->obsolete();
            }
        } catch {
            die "Encountered an error trying to dismiss jobs: $_\n";
        } ;
    }
}

=head2 obsolete_finished_upload_jobs(bcs_schema, people_schema, user_id)

Marks as obsolete (dismissed) file upload jobs that have finished (including consumed) or canceled for the given user. Does not include validation jobs, which are still "in progress" even if the job itself has a finished status

=cut

sub obsolete_finished_upload_jobs {
    my $class = shift;
    my $bcs_schema = shift;
    my $people_schema = shift;
    my $sp_person_id = shift;

    if (!$sp_person_id) {
        die "Need to supply a user id.\n";
    } 

    eval {
        my @job_ids;
        my $rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { sp_person_id => $sp_person_id, is_obsolete => 0, status => { in => ['finished', 'consumed', 'canceled'] } });
        while(my $row = $rs->next()) {
            push @job_ids, $row->sp_job_id();
        }
        foreach my $job_id (@job_ids){
            my $job = $class->new({
                people_schema => $people_schema,
                schema => $bcs_schema,
                sp_job_id => $job_id
            });
            my $additional_args = $job->additional_args() || {}; # jobs submitted without additional args store none
            if (($job->job_type() // '') eq "upload" && $additional_args->{final_upload}) {
                $job->obsolete();
            }
        }
    };

    if ($@) {
        die "Encountered an error trying to dismiss jobs: $@\n";
    }
}

=head2 obsolete_dead_upload_jobs(bcs_schema, people_schema, user_id)

Marks failed and timed out upload jobs for the given user as obsolete (dismissed)

=cut

sub obsolete_dead_upload_jobs {
    my $class = shift;
    my $bcs_schema = shift;
    my $people_schema = shift;
    my $sp_person_id = shift;

    if (!$sp_person_id) {
        die "Need to supply a user id.\n";
    } 

    eval {
        my @job_ids;
        my $rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { sp_person_id => $sp_person_id, is_obsolete => 0, status => { in => ['failed', 'timed_out'] } });
        while(my $row = $rs->next()) {
            push @job_ids, $row->sp_job_id();
        }
        foreach my $job_id (@job_ids){
            my $job = $class->new({
                people_schema => $people_schema,
                schema => $bcs_schema,
                sp_job_id => $job_id
            });
            my $additional_args = $job->additional_args() || {}; # jobs submitted without additional args store none
            if (($job->job_type() // '') eq "upload" && $additional_args->{final_upload}) {
                $job->obsolete();
            }
        }
    };

    if ($@) {
        die "Encountered an error trying to dismiss jobs: $@\n";
    }
}

=head2 get_user_in_progress_uploads(bcs_schema, people_schema, user_id, user_role, secrets)

Gets all in-progress upload jobs attributed to that user. Gets all upload jobs if curator. 
Note that "in progress" does not mean the same thing as a background job status. If validation and 
final upload are carried out in two steps with different background jobs, they are considered part 
of the same upload. Thus, you may retrieve a "finished" job_id that corresponds to a validation step,
but the upload is in-progress because the final step must be completed. File ids and other data in
the additional arguments hash will tie different jobs together in this way. 

=cut

sub get_user_in_progress_uploads {

    my $class = shift;
    my $bcs_schema = shift;
    my $people_schema = shift;
    my $sp_person_id = shift;
    my $user_role = shift;
    my $secrets = shift; # see client_secrets()

    if (!$sp_person_id) {
        die "Need to supply a user id.";
    }

    my @user_uploads;

    my $cv_rs = $bcs_schema->resultset("Cv::Cv")->find( { name => "job_type" } );
    my $cv_id = $cv_rs->cv_id();
    my $cvterm_row = $bcs_schema->resultset("Cv::Cvterm")->find({name => "upload", cv_id => $cv_id});

    my $upload_cvterm_id = $cvterm_row->cvterm_id();

    my $uploads_rs;
    if ($user_role eq "curator") {
        $uploads_rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { type_id => $upload_cvterm_id, is_obsolete => 0 });
    } else {
        $uploads_rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { sp_person_id => $sp_person_id, type_id => $upload_cvterm_id, is_obsolete => 0 });
    }

    while (my $upload = $uploads_rs->next()) {
        my $job_args = JSON::Any->decode($upload->args());
        my $job_id = $upload->sp_job_id();
        my $job = CXGN::Job->new({
            schema => $bcs_schema,
            people_schema => $people_schema,
            sp_job_id => $job_id
        });
        my $status = $job->check_status();
        if (!$job_args->{additional_args}->{is_validation} && $status eq "submitted") {# validation jobs don't belong in this set. They have a separate function
            if ($user_role eq "curator") {
                push @user_uploads, {
                    job_id => $job->sp_job_id(), 
                    user_id => $job->sp_person_id(),
                    status => $status,
                    create_timestamp => $job->create_timestamp(),
                    finish_timestamp => $job->finish_timestamp() ? $job->finish_timestamp() : "",
                    args => CXGN::Job->client_args($job_args, $secrets)
                };
            } else {
                push @user_uploads, {
                    job_id => $job->sp_job_id(), 
                    status => $status,
                    create_timestamp => $job->create_timestamp(),
                    finish_timestamp => $job->finish_timestamp() ? $job->finish_timestamp() : "",
                    args => CXGN::Job->client_args($job_args, $secrets)
                };
            }
        }  
    }
    
    return \@user_uploads;
}

=head2 get_user_completed_uploads(bcs_schema, people_schema, user_id, user_role, secrets)

Get all completed upload jobs for this user. Gets all jobs if curator. 
Completed upload jobs are jobs that have a finished status and have a "final_upload"
attribute in the args hash.

=cut

sub get_user_completed_uploads {
    my $class = shift;
    my $bcs_schema = shift;
    my $people_schema = shift;
    my $sp_person_id = shift;
    my $user_role = shift;
    my $secrets = shift; # see client_secrets()

    if (!$sp_person_id) {
        die "Need to supply a user id.";
    }

    my @user_uploads;

    my $cv_rs = $bcs_schema->resultset("Cv::Cv")->find( { name => "job_type" } );
    my $cv_id = $cv_rs->cv_id();
    my $cvterm_row = $bcs_schema->resultset("Cv::Cvterm")->find({name => "upload", cv_id => $cv_id});

    my $upload_cvterm_id = $cvterm_row->cvterm_id();

    my $uploads_rs;
    if ($user_role eq "curator") {
        $uploads_rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { type_id => $upload_cvterm_id, is_obsolete => 0 });
    } else {
        $uploads_rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { sp_person_id => $sp_person_id, type_id => $upload_cvterm_id, is_obsolete => 0 });
    }

    while (my $upload = $uploads_rs->next()) {
        my $job_args = JSON::Any->decode($upload->args());
        my $job_id = $upload->sp_job_id();
        my $job = CXGN::Job->new({
            schema => $bcs_schema,
            people_schema => $people_schema,
            sp_job_id => $job_id
        });
        my $status = $job->check_status();
        if ($job_args->{additional_args}->{final_upload} && $status ne "submitted" ) { #This includes failed, canceled, etc.
            if ($user_role eq "curator") {
                push @user_uploads, {
                    job_id => $job->sp_job_id(), 
                    user_id => $job->sp_person_id(),
                    status => $status,
                    create_timestamp => $job->create_timestamp(),
                    finish_timestamp => $job->finish_timestamp() ? $job->finish_timestamp() : "",
                    args => CXGN::Job->client_args($job_args, $secrets)
                };
            } else {
                push @user_uploads, {
                    job_id => $job->sp_job_id(), 
                    status => $status,
                    create_timestamp => $job->create_timestamp(),
                    finish_timestamp => $job->finish_timestamp() ? $job->finish_timestamp() : "",
                    args => CXGN::Job->client_args($job_args, $secrets)
                };
            }
        }  
    }
    
    return \@user_uploads;
}

=head2 get_user_in_progress_validations(bcs_schema, people_schema, user_id, user_role, secrets)

Get all running validation jobs for this user. Gets all validation jobs for curators. 
Validation jobs are determined by the "is_validation" attribute in the additional arguments hash. 

=cut

sub get_user_in_progress_validations {
    my $class = shift;
    my $bcs_schema = shift;
    my $people_schema = shift;
    my $sp_person_id = shift;
    my $user_role = shift;
    my $secrets = shift; # see client_secrets()

    if (!$sp_person_id) {
        die "Need to supply a user id.";
    }

    my @user_validations;

    my $cv_rs = $bcs_schema->resultset("Cv::Cv")->find( { name => "job_type" } );
    my $cv_id = $cv_rs->cv_id();
    my $cvterm_row = $bcs_schema->resultset("Cv::Cvterm")->find({name => "upload", cv_id => $cv_id});

    my $upload_cvterm_id = $cvterm_row->cvterm_id();

    my $validation_rs;
    if ($user_role eq "curator") {
        $validation_rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { type_id => $upload_cvterm_id, is_obsolete => 0 });
    } else {
        $validation_rs = _prepare_people_schema($people_schema)->resultset("SpJob")->search( { sp_person_id => $sp_person_id, type_id => $upload_cvterm_id, is_obsolete => 0 });
    }

    while (my $validation = $validation_rs->next()) {
        my $job_args = JSON::Any->decode($validation->args());
        my $job_id = $validation->sp_job_id();
        my $job = CXGN::Job->new({
            schema => $bcs_schema,
            people_schema => $people_schema,
            sp_job_id => $job_id
        });
        my $status = $job->check_status();
        if ($job_args->{additional_args}->{is_validation}) { #get all validation jobs, don't care about status here
            if ($user_role eq "curator") {
                push @user_validations, {
                    job_id => $job->sp_job_id(), 
                    user_id => $job->sp_person_id(),
                    status => $status,
                    create_timestamp => $job->create_timestamp(),
                    finish_timestamp => $job->finish_timestamp() ? $job->finish_timestamp() : "",
                    args => CXGN::Job->client_args($job_args, $secrets)
                };
            } else {
                push @user_validations, {
                    job_id => $job->sp_job_id(), 
                    status => $status,
                    create_timestamp => $job->create_timestamp(),
                    finish_timestamp => $job->finish_timestamp() ? $job->finish_timestamp() : "",
                    args => CXGN::Job->client_args($job_args, $secrets)
                };
            }
        }  
    }
    
    return \@user_validations;
}

1;
