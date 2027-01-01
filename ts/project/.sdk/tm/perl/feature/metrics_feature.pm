# ProjectName SDK metrics feature
#
# Statistics capture. Records per-operation counters and latency for every
# call: totals plus a breakdown keyed by "<entity>.<op>", or
# "<entity>.<op>:<action>" for a custom action. Timing starts at
# endpoint resolution (PrePoint) and stops when the call returns (PreDone)
# or fails (PreUnexpected) - exactly once per operation. The clock is
# injectable ("now", ms) for deterministic tests.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));
require(Cwd::abs_path("$__dir/../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../utility/op_key.pm"));

package ProjectNameMetricsFeature;

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'metrics';
  # Inactive until init (feature_init only fires init when active).
  $self->{active} = 0;
  $self->{client} = undef;
  $self->{options} = {};
  $self->{starts} = {};
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{client} = $ctx->{client};
  $self->{options} = Voxgig::Struct::ismap($options) ? $options : {};
  $self->{active} = ProjectNameHelpers::is_true($self->{options}{active});
  $self->{starts} = {};

  return unless $self->{active};

  if (!$self->{client}{_metrics}) {
    $self->{client}{_metrics} = {
      'total' => { 'count' => 0, 'ok' => 0, 'err' => 0, 'totalMs' => 0, 'maxMs' => 0 },
      'ops' => {},
    };
  }
  return;
}

sub PrePoint {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  $self->{starts}{Scalar::Util::refaddr($ctx)} = $self->_now;
  return;
}

sub PreDone {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  # Classify by the actual result: a 4xx/5xx that flows through still
  # reaches PreDone before the pipeline dies.
  my $ok = ($ctx->{result} && $ctx->{result}{ok} && !defined $ctx->{result}{err}) ? 1 : 0;
  $self->_record($ctx, $ok);
  return;
}

sub PreUnexpected {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  $self->_record($ctx, 0);
  return;
}

sub _record {
  my ($self, $ctx, $ok) = @_;
  # Record once per operation. When a non-2xx result reaches PreDone the
  # pipeline then dies, firing PreUnexpected too; the missing start
  # marker makes the second call a no-op.
  my $addr = Scalar::Util::refaddr($ctx);
  return unless exists $self->{starts}{$addr};
  my $start = delete $self->{starts}{$addr};
  my $dur = defined $start ? $self->_now - $start : 0;
  $dur = 0 if $dur < 0;

  my $m = $self->{client}{_metrics};
  return unless $m;
  my $key = ProjectNameUtilities::op_file_key($ctx);

  my $op = $m->{ops}{$key};
  if (!$op) {
    $op = { 'count' => 0, 'ok' => 0, 'err' => 0, 'totalMs' => 0, 'maxMs' => 0 };
    $m->{ops}{$key} = $op;
  }

  $self->_bump($m->{total}, $ok, $dur);
  $self->_bump($op, $ok, $dur);

  # Bytes a file transfer moved, beside the counts; never the bytes.
  my $moved = ProjectNameUtilities::transfer_moved($ctx);
  if ($moved && defined $moved->{bytes}) {
    my $way = 'read' eq $moved->{direction} ? 'read' : 'written';
    for my $bucket ($m->{total}, $op) {
      $bucket->{bytes} //= { 'read' => 0, 'written' => 0 };
      $bucket->{bytes}{$way} += $moved->{bytes};
    }
  }
  if ($moved && 'link' eq ($moved->{via} // '')) {
    $_->{via}{link} += 1 for $m->{total}, $op;
  }

  my $sink = $self->{options}{sink};
  if (ref $sink eq 'CODE') {
    eval { $sink->($self->_counters($ctx, $m)) };
  }
  return;
}

# Each bucket is cleaned on its own, so a sensitive word in an operation name
# cannot mask the counters filed under it.
sub _counters {
  my ($self, $ctx, $m) = @_;
  my $clean = $ctx->{utility}{clean};
  my %ops = map { $_ => $clean->($ctx, $m->{ops}{$_}) } keys %{ $m->{ops} };
  return { 'total' => $clean->($ctx, $m->{total}), 'ops' => \%ops };
}

sub _bump {
  my ($self, $bucket, $ok, $dur) = @_;
  $bucket->{count} += 1;
  $bucket->{ $ok ? 'ok' : 'err' } += 1;
  $bucket->{totalMs} += $dur;
  $bucket->{maxMs} = $dur if $dur > $bucket->{maxMs};
  return;
}

sub _now {
  my ($self) = @_;
  my $now = $self->{options}{now};
  return $now->() if ref $now eq 'CODE';
  return ProjectNameHelpers::now_ms();
}

1;
