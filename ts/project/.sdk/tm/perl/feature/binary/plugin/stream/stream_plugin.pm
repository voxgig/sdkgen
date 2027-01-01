# ProjectName SDK binary feature: stream plugin

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use IO::Handle ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../utility/binary.pm"));


# Content read as it is sent, once. Perl's reader idiom: a coderef answering
# the next chunk and undef at the end, or a filehandle the caller opened. It
# is never buffered to be sent again.
package ProjectNameBinaryStreamSource;

our @ISA = ('ProjectNameBinarySourceBase');

sub new {
  my ($class, $ctx, $stream, $opts) = @_;
  $opts = {} unless ref $opts eq 'HASH';
  my $handle = ref $stream && Scalar::Util::openhandle($stream);
  die $ctx->make_error('binary_source_refused', 'binary->stream() takes a coderef answering '
    . 'the next chunk, or an open filehandle.') unless ref $stream eq 'CODE' || $handle;
  my $size = $opts->{size};
  die $ctx->make_error('binary_source_refused', 'The size given to binary->stream() is not a '
    . 'whole number of bytes.') if defined $size && "$size" !~ /\A\d+\z/;
  my $self = bless { kind => 'stream', stream => $stream, size => $size, spent => 0 }, $class;
  return $self->_named($opts);
}

sub size { $_[0]->{size} }
sub replayable { 0 }
sub spent { $_[0]->{spent} }

# A caller's filehandle not read to its end is closed when the request ends.
sub release {
  my ($self) = @_;
  my $stream = $self->{stream};
  close($stream) if !$self->{ended} && ref $stream ne 'CODE' && Scalar::Util::openhandle($stream);
  return;
}

sub open {
  my ($self, $ctx) = @_;
  return $self->open_at($ctx, 0);
}

# From an offset, the bytes before it are read and dropped: a stream cannot
# seek, and is read once either way.
sub open_at {
  my ($self, $ctx, $offset) = @_;
  $offset //= 0;
  die $ctx->make_error('binary_source_spent', 'A stream source is read once, and this one has '
    . 'been: build a new one to send it again.') if $self->{spent};
  $self->{spent} = 1;
  my $stream = $self->{stream};
  my $next = ref $stream eq 'CODE' ? $stream : do {
    binmode($stream);
    sub { my $n = read($stream, my $chunk, 65536); $n ? $chunk : undef };
  };
  my $size = $self->{size};
  my $count = 0;
  my $done = 0;
  my $pull = sub {
    return undef if $done;
    my $chunk = eval { $next->() };
    if (my $err = $@) {
      # The caller's own failure is named by its class or code alone: its
      # message is the caller's, and may hold anything.
      my $code = Scalar::Util::blessed($err) && $err->can('code') ? $err->code : undef;
      die $err if defined $code && $code =~ /\Abinary_/;
      my $what = defined $code && '' ne $code ? $code : Scalar::Util::blessed($err) || 'Error';
      die $ctx->make_error('binary_source_refused', "The stream source failed while it was sent "
        . "($what).");
    }
    if (defined $chunk) {
      $chunk = ProjectNameBinary::to_bytes($chunk);
      $count += length $chunk;
      die $ctx->make_error('binary_source_refused', "A stream source gave more than the $size "
        . 'bytes it declared.') if defined $size && $size < $count;
      return $chunk;
    }
    $done = 1;
    $self->{ended} = 1;
    die $ctx->make_error('binary_source_refused', "A stream source gave $count of the $size "
      . 'bytes it declared.') if defined $size && $count != $size;
    return undef;
  };
  # A request is whole with the bytes declared, so the last go once the source
  # has ended.
  my $read = sub {
    my $chunk = $pull->();
    if (defined $chunk && defined $size && $count == $size) {
      1 while defined $pull->();
    }
    $self->{ended} = !defined $chunk;
    return $chunk;
  };
  return $read unless $offset;
  my $skip = $offset;
  return sub {
    while (0 < $skip) {
      my $chunk = $read->();
      return undef unless defined $chunk;
      if (length $chunk > $skip) {
        $chunk = substr($chunk, $skip);
        $skip = 0;
        return $chunk;
      }
      $skip -= length $chunk;
    }
    return $read->();
  };
}


# A download as it arrives, one chunk in memory: `read` answers the next
# chunk, undef at the end. Its last read verifies the length and the digest;
# it does not resume.
package ProjectNameBinaryReadStream;

sub new {
  my ($class, $chunks, $transfer) = @_;
  return bless { chunks => $chunks, transfer => $transfer, done => 0 }, $class;
}

sub info { $_[0]->{transfer}{info} }

sub read {
  my ($self) = @_;
  return undef if $self->{done};
  my $chunk = eval { $self->{chunks}->() };
  if (my $err = $@) {
    $self->cancel;
    die $err;
  }
  return $chunk if defined $chunk;
  $self->{done} = 1;
  $self->{transfer}{tick}->(1);
  return undef;
}

# Lets the response go, read or not; cancelling again is harmless.
sub cancel {
  my ($self) = @_;
  $self->{done} = 1;
  my $release = $self->{transfer}{release};
  eval { $release->(); 1 } if ref $release eq 'CODE';
  return;
}

# A reader dropped before its end lets the response go too.
sub DESTROY {
  my ($self) = @_;
  local ($!, $@);
  $self->cancel unless $self->{done};
  return;
}


package ProjectNameFeaturePlugins;

# A tied handle has no buffer of its own to flush.
sub _stream_flushed {
  my ($target) = @_;
  return 1 if 'GLOB' eq (Scalar::Util::reftype($target) // '') && tied *$target;
  return Scalar::Util::blessed($target)
    ? (!$target->can('flush') || $target->flush) : IO::Handle::flush($target);
}

# Where pipe() writes: a filehandle, or a coderef called per chunk.
sub _stream_sink {
  my ($ctx, $target) = @_;
  if (ref $target && (Scalar::Util::openhandle($target)
    || (Scalar::Util::blessed($target) && $target->can('print')))) {
    binmode($target) if Scalar::Util::openhandle($target);
    return {
      write => sub { print {$target} $_[0] or die "write failed: $!\n" },
      commit => sub { _stream_flushed($target) or die "write failed: $!\n" },
      abort => sub { },
    };
  }
  if (ref $target eq 'CODE') {
    return { write => sub { $target->($_[0]) }, commit => sub { }, abort => sub { } };
  }
  die $ctx->make_error('binary_sink_required', 'pipe() takes a filehandle or a coderef.');
}

sub binaryStream {
  return {
    name => 'stream',
    source => sub { ProjectNameBinaryStreamSource->new(@_) },
    readable => sub { ProjectNameBinaryReadStream->new(@_) },
    sink => \&_stream_sink,
  };
}

1;
