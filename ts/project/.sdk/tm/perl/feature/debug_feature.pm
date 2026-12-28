# ProjectName SDK debug feature
#
# Request/response capture for debugging: a bounded ring buffer ("max") of
# per-operation traces, cleaned whole, with header names in "redact" masked
# on top. With "trace" on, each entry also holds the context, the spec and
# the fetch definition, by step. "onEntry" receives each finished entry.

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

package ProjectNameDebugFeature;

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'debug';
  # Inactive until init (feature_init only fires init when active).
  $self->{active} = 0;
  $self->{client} = undef;
  $self->{options} = {};
  $self->{entries} = {};
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{client} = $ctx->{client};
  $self->{options} = Voxgig::Struct::ismap($options) ? $options : {};
  $self->{active} = ProjectNameHelpers::is_true($self->{options}{active});
  $self->{entries} = {};

  return unless $self->{active};

  if (!$self->{client}{_debug}) {
    $self->{client}{_debug} = { 'entries' => [] };
  }
  return;
}

# A trace opens the entry with the call, so a call that stops before its
# request is recorded too.
sub PrePoint {
  my ($self, $ctx) = @_;
  return unless $self->{active} && $self->_tracing;
  $self->_open($ctx)->{trace}{context} = $self->_context($ctx);
  return;
}

sub PreRequest {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  my $spec = $ctx->{spec};
  my $entry = $self->_open($ctx);
  if ($spec) {
    $entry->{url} = (defined $spec->{url} && '' ne "$spec->{url}") ? $spec->{url} : $spec->{path};
    $entry->{method} = $spec->{method};
  }
  $entry->{headers} = $self->_redact($ctx, $spec ? $spec->{headers} : undef);

  # Copied now: a later hook adds to the live spec.
  if ($entry->{trace} && $spec) {
    $entry->{trace}{spec} = {
      'method' => $spec->{method},
      'url' => (defined $spec->{url} && '' ne "$spec->{url}") ? $spec->{url} : undef,
      'path' => $spec->{path},
      'params' => { %{ $spec->{params} || {} } },
      'query' => { %{ $spec->{query} || {} } },
      'headers' => $entry->{headers},
      'body' => $spec->{body},
    };
  }
  return;
}

sub PreResponse {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  my $entry = $self->{entries}{Scalar::Util::refaddr($ctx)};
  return unless $entry;
  my $response = $ctx->{response};
  if ($response) {
    $entry->{status} = $response->{status};
    if ((!defined $entry->{url} || '' eq "$entry->{url}") && $ctx->{spec}) {
      $entry->{url} = $ctx->{spec}{url};
    }
  }

  # The body is serialised here, where clean cannot mask a field by its
  # name, so only its size is kept; trace.spec.body holds the payload.
  my $fetchdef = $ctx->{out} ? $ctx->{out}{fetchdef} : undef;
  if ($entry->{trace} && Voxgig::Struct::ismap($fetchdef)) {
    my $sent = {
      'url' => $fetchdef->{url},
      'method' => $fetchdef->{method},
      'headers' => $self->_redact($ctx, $fetchdef->{headers}),
    };
    my $body = $fetchdef->{body};
    $sent->{bodySize} = length($body) if defined $body && !ref $body;
    $entry->{trace}{fetchdef} = $sent;
  }
  return;
}

sub PreDone {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  $self->_finish($ctx, 1);
  return;
}

sub PreUnexpected {
  my ($self, $ctx) = @_;
  return unless $self->{active};
  my $entry = $self->{entries}{Scalar::Util::refaddr($ctx)};
  if ($entry && $ctx->{ctrl} && $ctx->{ctrl}{err}) {
    $entry->{error} = '' . $ctx->{ctrl}{err};
  }
  $self->_finish($ctx, 0);
  return;
}

sub _tracing {
  my ($self) = @_;
  return ProjectNameHelpers::is_true($self->{options}{trace});
}

sub _open {
  my ($self, $ctx) = @_;
  my $key = Scalar::Util::refaddr($ctx);
  my $entry = $self->{entries}{$key};
  return $entry if $entry;
  $entry = {
    'op' => ($ctx->{op} ? $ctx->{op}{entity} : '_') . '.'
      . ($ctx->{op} ? $ctx->{op}{name} : '_'),
    'correlationId' => $ctx->{id},
    'method' => undef,
    'url' => undef,
    'headers' => undef,
    'start' => $self->_now,
    'status' => undef,
    'ok' => undef,
    'durationMs' => undef,
    'error' => undef,
  };
  $entry->{trace} = {} if $self->_tracing;
  $self->{entries}{$key} = $entry;
  return $entry;
}

# Names, never values: bounded whatever the call carries.
sub _context {
  my ($self, $ctx) = @_;
  my $keys = sub {
    my ($val) = @_;
    return Voxgig::Struct::ismap($val) ? [ sort map { "$_" } keys %$val ] : [];
  };
  return {
    'op' => $ctx->{op} ? $ctx->{op}{name} : undef,
    'entity' => $ctx->{op} ? $ctx->{op}{entity} : undef,
    'match' => $keys->($ctx->{match}),
    'data' => $keys->($ctx->{data}),
    'reqmatch' => $keys->($ctx->{reqmatch}),
    'reqdata' => $keys->($ctx->{reqdata}),
  };
}

sub _finish {
  my ($self, $ctx, $ok) = @_;
  my $entry = delete $self->{entries}{Scalar::Util::refaddr($ctx)};
  return unless $entry;
  $entry->{ok} = ($ok && (!$ctx->{result} || $ctx->{result}{ok}))
    ? Voxgig::Struct::JTRUE() : Voxgig::Struct::JFALSE();
  my $dur = $self->_now - $entry->{start};
  $entry->{durationMs} = $dur > 0 ? $dur : 0;
  if (!defined $entry->{status} && $ctx->{result}) {
    $entry->{status} = $ctx->{result}{status};
  }

  # The whole entry leaves through the buffer and the callback: the url
  # and the error message can carry a query credential the header mask
  # above never saw.
  $entry = $ctx->{utility}{clean}->($ctx, $entry);

  my $track = $self->{client}{_debug};
  if (!$track) {
    $track = { 'entries' => [] };
    $self->{client}{_debug} = $track;
  }
  my $buf = $track->{entries};
  push @$buf, $entry;
  my $max = defined $self->{options}{max} ? $self->{options}{max} : 100;
  shift @$buf while @$buf && @$buf > $max;

  my $on_entry = $self->{options}{onEntry};
  if (ref $on_entry eq 'CODE') {
    eval { $on_entry->($entry) };
  }
  return;
}

# The core clean rules apply (clean.keys, every registered value); the
# feature's own `redact` list ADDS header names on top of them.
sub _redact {
  my ($self, $ctx, $headers) = @_;
  return {} unless defined $headers;
  my $patterns = Voxgig::Struct::islist($self->{options}{redact})
    ? [ map { lc("$_") } @{ $self->{options}{redact} } ] : [];
  my $out = {};
  for my $k (keys %$headers) {
    $out->{$k} = (grep { $_ eq lc("$k") } @$patterns)
      ? '[redacted]' : $headers->{$k};
  }
  return $ctx->{utility}{clean}->($ctx, $out);
}

sub _now {
  my ($self) = @_;
  my $now = $self->{options}{now};
  return $now->() if ref $now eq 'CODE';
  return ProjectNameHelpers::now_ms();
}

1;
