# ProjectName SDK timeout feature
#
# Per-request timeout. Wraps the active transport with a deadline of "ms"
# milliseconds (default 30000; <= 0 disables). The transport is synchronous
# (HTTP::Tiny), so a hanging request is interrupted with a SIGALRM timer
# (Time::HiRes::ualarm) where the platform has one. Windows has none: there
# the fetch definition holds "timeout", the milliseconds, and "deadline", an
# instant of Time::HiRes::time() that the SDK's own transport ends at. A
# response that arrives past the deadline is a timeout all the same: macos
# restarts the wait a transport sleeps in after the alarm. When an
# injectable "now" clock is supplied the elapsed clock time is checked
# instead, so tests can assert the deadline deterministically. Expiry
# yields an error with code "timeout".

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Time::HiRes ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));
require(Cwd::abs_path("$__dir/../utility/transfer.pm"));

package ProjectNameTimeoutFeature;

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'timeout';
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
    return $feature->with_timeout($fctx, $fullurl, $fetchdef, $inner);
  };
  return;
}

sub with_timeout {
  my ($self, $ctx, $url, $fetchdef, $inner) = @_;
  # A file transfer is bounded by its connect and idle limits instead.
  return ProjectNameUtilities::timed_transfer($ctx, $fetchdef,
    sub { $inner->($ctx, $url, $_[0]) })
    if defined ProjectNameUtilities::transfer_of($ctx, $fetchdef);

  my $ms = defined $self->{options}{ms} ? $self->{options}{ms} : 30000;
  return $inner->($ctx, $url, $fetchdef) if $ms <= 0;

  my $now = $self->{options}{now};
  if (ref $now eq 'CODE') {
    # Deterministic path: measure the (virtual) clock around the call.
    my $start = $now->();
    my ($res, $err) = $inner->($ctx, $url, $fetchdef);
    if ($now->() - $start > $ms) {
      ProjectNameUtilities::cancel_body($res);
      $self->_track($ctx, $ms);
      return (undef, $ctx->make_error('timeout', "Request exceeded timeout of ${ms}ms"));
    }
    return ($res, $err);
  }

  # Live path: interrupt a hanging synchronous transport.
  my ($res, $err);
  my $timed_out = 0;
  my $start = Time::HiRes::time();
  local $SIG{ALRM} = sub { $timed_out = 1; die "ProjectNameTimeout\n" };
  my $armed = eval { Time::HiRes::ualarm(int($ms * 1000)); 1 };
  $fetchdef = { %$fetchdef, 'timeout' => $ms, 'deadline' => $start + $ms / 1000 } unless $armed;
  my $ok = eval {
    local $ProjectNameUtilities::ARMED = $armed;
    ($res, $err) = $inner->($ctx, $url, $fetchdef);
    1;
  };
  my $e = $@;
  eval { Time::HiRes::ualarm(0) } if $armed;
  # HTTP::Tiny turns the alarm's die into a 599 answer, so the call returns.
  if (!$ok || $timed_out) {
    if ($timed_out) {
      ProjectNameUtilities::cancel_body($res);
      $self->_track($ctx, $ms);
      return (undef, $ctx->make_error('timeout', "Request exceeded timeout of ${ms}ms"));
    }
    die $e;
  }
  if ((Time::HiRes::time() - $start) * 1000 > $ms) {
    ProjectNameUtilities::cancel_body($res);
    $self->_track($ctx, $ms);
    return (undef, $ctx->make_error('timeout', "Request exceeded timeout of ${ms}ms"));
  }
  return ($res, $err);
}

sub _track {
  my ($self, $ctx, $ms) = @_;
  my $track = $self->{client}{_timeout};
  if (!$track) {
    $track = { 'count' => 0, 'ms' => $ms };
    $self->{client}{_timeout} = $track;
  }
  $track->{count} += 1;
  return;
}

1;
