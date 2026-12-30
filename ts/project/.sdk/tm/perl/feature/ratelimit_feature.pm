# ProjectName SDK ratelimit feature
#
# Client-side rate limiting via a token bucket. Each request consumes a
# token; when the bucket is empty the request waits until the bucket
# refills at "rate" tokens per second (with capacity "burst", default:
# rate). This keeps the client under a server's published quota rather than
# discovering it via 429s. The clock ("now", ms) and the wait ("sleep") are
# injectable so the accounting can be tested deterministically.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use POSIX ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));
require(Cwd::abs_path("$__dir/../utility/origin.pm"));

package ProjectNameRatelimitFeature;

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'ratelimit';
  # Inactive until init (feature_init only fires init when active).
  $self->{active} = 0;
  $self->{client} = undef;
  $self->{options} = {};
  $self->{tokens} = 0;
  $self->{last} = 0;
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{client} = $ctx->{client};
  $self->{options} = Voxgig::Struct::ismap($options) ? $options : {};
  $self->{active} = ProjectNameHelpers::is_true($self->{options}{active});

  return unless $self->{active};

  my $burst = defined $self->{options}{burst}
    ? $self->{options}{burst}
    : (defined $self->{options}{rate} ? $self->{options}{rate} : 5);
  $self->{tokens} = $burst;
  $self->{last} = $self->_now;

  my $feature = $self;
  my $utility = $ctx->{utility};
  my $inner = $utility->{fetcher};

  # A request to another origin is not the API's to pace.
  $utility->{fetcher} = sub {
    my ($fctx, $fullurl, $fetchdef) = @_;
    return (undef, $fctx->make_error('request_aborted', 'request aborted'))
      if !defined ProjectNameUtilities::bare_of($fctx, $fullurl, $fetchdef)
        && $feature->acquire($fctx, $fetchdef);
    return $inner->($fctx, $fullurl, $fetchdef);
  };
  return;
}

sub acquire {
  my ($self, $ctx, $fetchdef) = @_;
  my $rate = defined $self->{options}{rate} ? $self->{options}{rate} : 5;
  my $burst = defined $self->{options}{burst} ? $self->{options}{burst} : $rate;

  # Refill, then reserve this call's token before any wait: a negative
  # count is the calls already queued, so overlapping calls pace in turn.
  my $now = $self->_now;
  my $elapsed = $now - $self->{last};
  $self->{last} = $now;
  my $refilled = $self->{tokens} + ($elapsed / 1000.0) * $rate;
  $self->{tokens} = ($burst < $refilled ? $burst : $refilled) - 1;

  return 0 if $self->{tokens} >= 0;

  my $wait_ms = POSIX::ceil((-$self->{tokens} / (0 + $rate)) * 1000);
  $self->_track($ctx, $wait_ms);
  return $self->_sleep($wait_ms, $fetchdef);
}

sub _now {
  my ($self) = @_;
  my $now = $self->{options}{now};
  return $now->() if ref $now eq 'CODE';
  return ProjectNameHelpers::now_ms();
}

sub _sleep {
  my ($self, $ms, $fetchdef) = @_;
  return ProjectNameHelpers::wait_ms($ms, $self->{options}{sleep}, $fetchdef);
}

sub _track {
  my ($self, $ctx, $wait_ms) = @_;
  my $track = $self->{client}{_ratelimit};
  if (!$track) {
    $track = { 'throttled' => 0, 'waitMs' => 0 };
    $self->{client}{_ratelimit} = $track;
  }
  $track->{throttled} += 1;
  $track->{waitMs} += $wait_ms;
  return;
}

1;
