# ProjectName SDK retry feature
#
# Automatic retry of transient failures with exponential backoff and
# jitter. Wraps the active transport so a single operation call may make
# several HTTP attempts. A failure is retryable when the transport returns
# an error, or responds with a status in "statuses"
# (default: 408, 425, 429, 500, 502, 503, 504). An HTTP 429/503 with a
# "Retry-After" header overrides the computed backoff.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();
use Time::Local ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));
require(Cwd::abs_path("$__dir/../utility/transfer.pm"));

package ProjectNameRetryFeature;

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'retry';
  # Inactive until init (feature_init only fires init when active).
  $self->{active} = 0;
  $self->{client} = undef;
  $self->{options} = {};
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{client} = $ctx->{client};
  $self->{options} = Voxgig::Struct::ismap($options) ? $options : {};
  $self->{active} = ProjectNameHelpers::is_true($self->{options}{active});

  return unless $self->{active};

  my $feature = $self;
  my $utility = $ctx->{utility};
  my $inner = $utility->{fetcher};

  $utility->{fetcher} = sub {
    my ($fctx, $fullurl, $fetchdef) = @_;
    return $feature->with_retry($fctx, $fullurl, $fetchdef, $inner);
  };
  return;
}

sub with_retry {
  my ($self, $ctx, $url, $fetchdef, $inner) = @_;
  my $o = $self->{options};
  my $max = defined $o->{retries} ? int($o->{retries}) : 2;
  my $min_delay = defined $o->{minDelay} ? $o->{minDelay} : 50;
  my $max_delay = defined $o->{maxDelay} ? $o->{maxDelay} : 2000;
  my $factor = defined $o->{factor} ? $o->{factor} : 2;

  my $attempt = 0;
  while (1) {
    my ($res, $err) = $inner->($ctx, $url, $fetchdef);

    my $retryable = $self->_retryable($res, $err);
    if (ProjectNameHelpers::cancelled($fetchdef->{signal}) || !$retryable || $attempt >= $max) {
      # Out of attempts: return the last response/error tuple to preserve
      # pipeline semantics.
      return ($res, $err);
    }

    # A stream body is sent again only from its reopen, and only where the
    # method may be repeated; nothing buffers it to make it so.
    if (ProjectNameUtilities::is_stream_body($fetchdef->{body})) {
      return ($res, $err) unless ProjectNameUtilities::idempotent($ctx, $fetchdef);
      if (ref $fetchdef->{reopen} ne 'CODE') {
        ProjectNameUtilities::cancel_body($res);
        return (undef, $self->_spent($ctx, $res, $err));
      }
      my ($body) = ProjectNameUtilities::resend_body($fetchdef);
      $fetchdef = { %$fetchdef, body => $body };
    }

    my $wait = $self->_backoff($res, $attempt, $min_delay, $max_delay, $factor);
    $self->_track($ctx, $attempt + 1, $res, $err, $wait);
    ProjectNameUtilities::cancel_body($res);
    return (undef, $ctx->make_error('request_aborted', 'request aborted'))
      if $self->_sleep($wait, $fetchdef);
    $attempt++;
  }
}

sub _spent {
  my ($self, $ctx, $res, $err) = @_;
  my $failed = defined $err ? (Scalar::Util::blessed($err) ? $err->msg : "$err")
    : 'status ' . (Voxgig::Struct::ismap($res) ? $res->{status} : 'none');
  my $spent = $ctx->make_error('binary_source_spent', "The request failed ($failed) and is "
    . 'not retried: its body is a stream, which cannot be sent again.');
  $spent->cause(defined $err ? $err : $res);
  return $spent;
}

# The SDK's own refusals: another attempt would be refused the same way.
my %REFUSED = map { $_ => 1 } qw(
  binary_redirect_refused binary_source_refused binary_source_spent
  fetch_getonly_block fetch_invalid fetch_mode_block fetch_test_block fetch_tls
  hmac_body hmac_credential hmac_secret request_aborted request_body_encode
);

sub _retryable {
  my ($self, $res, $err) = @_;
  return Scalar::Util::blessed($err) && $err->isa('ProjectNameError') && $REFUSED{$err->code} ? 0 : 1
    if defined $err;
  return 1 if !defined $res;
  my $status = Voxgig::Struct::ismap($res) ? $res->{status} : undef;
  return 0 unless defined $status && !ref($status)
    && Scalar::Util::looks_like_number($status);
  my $statuses = $self->{options}{statuses} // [408, 425, 429, 500, 502, 503, 504];
  return (grep { $_ == int($status) } @$statuses) ? 1 : 0;
}

sub _backoff {
  my ($self, $res, $attempt, $min_delay, $max_delay, $factor) = @_;
  # A server-provided Retry-After wins over the computed backoff.
  my $ra = $self->_retry_after($res);
  if (defined $ra) {
    return $max_delay < $ra ? $max_delay : $ra;
  }
  my $base = $min_delay * ($factor ** $attempt);
  my $jitter = ProjectNameHelpers::is_false($self->{options}{jitter})
    ? 0 : int(rand() * $min_delay);
  my $total = $base + $jitter;
  return $max_delay < $total ? $max_delay : $total;
}

sub _retry_after {
  my ($self, $res) = @_;
  return undef unless Voxgig::Struct::ismap($res);
  my $headers = $res->{headers};
  return undef unless Voxgig::Struct::ismap($headers);
  my $v;
  for my $k (keys %$headers) {
    $v = $headers->{$k} if lc("$k") eq 'retry-after';
  }
  return undef unless defined $v;
  return retry_after_ms("$v", ProjectNameHelpers::now_ms());
}

my @MONTHS = qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec);

# RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else undef.
sub retry_after_ms {
  my ($value, $now) = @_;
  (my $s = $value) =~ s/\A[ \t]+|[ \t]+\z//g;
  return $s * 1000 if $s =~ /\A[0-9]+\z/;
  my @m = $s =~ /\A(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) ([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT\z/;
  return undef unless @m;
  my ($month) = grep { $MONTHS[$_] eq $m[1] } 0 .. 11;
  my ($day, $year, $hour, $min, $sec) = map { 0 + $_ } @m[0, 2, 3, 4, 5];
  return undef if !defined $month || $day < 1 || $day > 31 || $hour > 23 || $min > 59 || $sec > 60;
  my $at = eval { Time::Local::timegm($sec > 59 ? 59 : $sec, $min, $hour, $day, $month, $year) };
  return undef unless defined $at;
  $at = ($at + ($sec > 59 ? 1 : 0)) * 1000;
  return $at > $now ? $at - $now : 0;
}

sub _sleep {
  my ($self, $ms, $fetchdef) = @_;
  return ProjectNameHelpers::wait_ms($ms, $self->{options}{sleep}, $fetchdef);
}

sub _track {
  my ($self, $ctx, $attempt, $res, $err, $wait) = @_;
  my $track = $self->{client}{_retry};
  if (!$track) {
    $track = { 'attempts' => 0, 'retries' => [] };
    $self->{client}{_retry} = $track;
  }
  $track->{attempts} += 1;
  my $retries = $track->{retries};
  push @$retries, {
    'attempt' => $attempt,
    'status' => (Voxgig::Struct::ismap($res) ? $res->{status} : undef),
    'error' => (defined $err ? $ctx->{utility}{clean}->($ctx, "$err") : undef),
    'wait' => $wait,
  };
  my $max = defined $self->{options}{max} ? $self->{options}{max} : 1000;
  shift @$retries while @$retries && @$retries > $max;
  return;
}

1;
