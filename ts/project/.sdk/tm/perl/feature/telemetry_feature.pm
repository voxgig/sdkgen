# ProjectName SDK telemetry feature
#
# Distributed-tracing telemetry. Opens a span per operation (PrePoint),
# propagates trace context to the server as W3C "traceparent" plus
# "X-Trace-Id" / "X-Span-Id" headers (PreRequest), and closes the span on
# completion (PreDone) or failure (PreUnexpected) - exactly once. Finished
# spans are kept on the client; an "exporter" callback, when provided, is
# invoked with each finished span. Trace/span id generation ("idgen") and
# the clock ("now", ms) are injectable for deterministic tests.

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

package ProjectNameTelemetryFeature;

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'telemetry';
  # Inactive until init (feature_init only fires init when active).
  $self->{active} = 0;
  $self->{client} = undef;
  $self->{options} = {};
  $self->{spans} = {};
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{client} = $ctx->{client};
  $self->{options} = Voxgig::Struct::ismap($options) ? $options : {};
  $self->{active} = ProjectNameHelpers::is_true($self->{options}{active});
  $self->{spans} = {};

  return unless $self->{active};

  if (!$self->{client}{_telemetry}) {
    $self->{client}{_telemetry} = { 'spans' => [], 'active' => 0 };
  }
  return;
}

sub PrePoint {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  my $span = {
    'traceId' => $self->_id('trace'),
    'spanId' => $self->_id('span'),
    'correlationId' => $ctx->{id},
    'name' => ($ctx->{op} ? $ctx->{op}{entity} : '_') . '.'
      . ($ctx->{op} ? $ctx->{op}{name} : '_'),
    'start' => $self->_now,
    'end' => undef,
    'durationMs' => undef,
    'ok' => undef,
  };
  $self->{spans}{Scalar::Util::refaddr($ctx)} = $span;
  my $t = $self->_telemetry;
  $t->{active} += 1 if $t;
  return;
}

sub PreRequest {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  my $span = $self->{spans}{Scalar::Util::refaddr($ctx)};
  my $spec = $ctx->{spec};
  return if !$span || !$spec;
  $spec->{headers} = {} unless defined $spec->{headers};
  my $h = $self->{options}{headers} || {};
  my @names = ($h->{trace} || 'X-Trace-Id', $h->{span} || 'X-Span-Id', $h->{parent} || 'traceparent');
  $spec->{headers}{ $names[0] } = $span->{traceId};
  $spec->{headers}{ $names[1] } = $span->{spanId};
  $spec->{headers}{ $names[2] } = "00-$span->{traceId}-$span->{spanId}-01";
  push @{ $ctx->{out}{percall} }, @names;
  return;
}

sub PreDone {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  my $ok = ($ctx->{result} && $ctx->{result}{ok} && !defined $ctx->{result}{err}) ? 1 : 0;
  $self->_close($ctx, $ok);
  return;
}

sub PreUnexpected {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  $self->_close($ctx, 0);
  return;
}

sub _close {
  my ($self, $ctx, $ok) = @_;
  # Close once per operation; a PreDone followed by a pipeline die
  # (non-2xx) fires PreUnexpected too, which then finds no open span.
  my $span = delete $self->{spans}{Scalar::Util::refaddr($ctx)};
  return unless $span;
  $span->{end} = $self->_now;
  my $dur = $span->{end} - $span->{start};
  $span->{durationMs} = $dur > 0 ? $dur : 0;
  $span->{ok} = $ok ? Voxgig::Struct::JTRUE() : Voxgig::Struct::JFALSE();

  my $out = $ctx->{utility}{clean}->($ctx, $span);

  my $t = $self->_telemetry;
  if ($t) {
    $t->{active} -= 1;
    my $spans = $t->{spans};
    push @$spans, $out;
    my $max = defined $self->{options}{max} ? $self->{options}{max} : 1000;
    shift @$spans while @$spans && @$spans > $max;
  }

  my $exporter = $self->{options}{exporter};
  if (ref $exporter eq 'CODE') {
    eval { $exporter->($out) };
  }
  return;
}

sub _telemetry {
  my ($self) = @_;
  return $self->{client}{_telemetry};
}

sub _id {
  my ($self, $kind) = @_;
  my $idgen = $self->{options}{idgen};
  return $idgen->($kind) if ref $idgen eq 'CODE';
  return _random_hex('trace' eq $kind ? 16 : 8);
}

# W3C trace context: lowercase hex from the platform's random source, never all
# zeros. Where the system has no /dev/urandom, perl's own rand stands in.
sub _random_hex {
  my ($nbytes) = @_;
  while (1) {
    my $buf = '';
    if (open(my $fh, '<:raw', '/dev/urandom')) {
      read($fh, $buf, $nbytes);
      close $fh;
    }
    $buf = join('', map { chr(int(rand(256))) } 1 .. $nbytes) if $nbytes != length $buf;
    my $hex = unpack('H*', $buf);
    return $hex if $hex =~ /[^0]/;
  }
}

sub _now {
  my ($self) = @_;
  my $now = $self->{options}{now};
  return $now->() if ref $now eq 'CODE';
  return ProjectNameHelpers::now_ms();
}

1;
