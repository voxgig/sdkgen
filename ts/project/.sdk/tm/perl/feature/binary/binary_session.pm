# ProjectName SDK binary feature: upload sessions
#
# send() is a loop over the entity's own operations, reading the offset and
# appending from it in chunks, each one run of the pipeline; the dialect's
# plugin, read from the feature's plugin table, says what goes on the wire.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();
use Time::HiRes ();
use Hash::Util::FieldHash ();
use Digest::SHA ();
use MIME::Base64 ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../../utility/binary.pm"));
require(Cwd::abs_path("$__dir/../../utility/media.pm"));
require(Cwd::abs_path("$__dir/../../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../../utility/fetcher.pm"));
require(Cwd::abs_path("$__dir/../../utility/origin.pm"));


package ProjectNameBinarySession;

our %PLUGIN = (tus => 'session-tus', ietf => 'session-rufh');
our $CHUNK = 8388608;
our $ATTEMPTS = 5;
our $PROGRESS_INTERVAL = 0.1;
our $TOKEN = 'session';
# The least a server may hold an append to while more than that is left.
our $APPEND_FLOOR = 1024;
our $DIGEST = qr{\A[A-Za-z0-9+/]{43}=\z};

sub whole {
  my ($n) = @_;
  return defined $n && !ref $n && ProjectNameUtilities::safe_digits($n) ? 1 : 0;
}

sub scalar_value {
  my ($v) = @_;
  return 1 if !ref $v || Voxgig::Struct::is_jbool($v) || Voxgig::Struct::is_jnull($v);
  return Scalar::Util::blessed($v) && $v->isa('JSON::PP::Boolean') ? 1 : 0;
}

sub code_of {
  my ($err) = @_;
  return Scalar::Util::blessed($err) && $err->can('code') ? ($err->code // '') : '';
}

sub status_of {
  my ($err) = @_;
  return Scalar::Util::blessed($err) && $err->can('status') ? ($err->status // -1) : -1;
}

sub gone {
  my ($ctx, $status) = @_;
  my $err = $ctx->make_error('binary_session_expired', "The upload session is gone (HTTP $status): "
    . 'it expired or was abandoned; open a new one.');
  $err->{status} = $status;
  return $err;
}

sub conflict {
  my ($ctx, $why) = @_;
  my $err = $ctx->make_error('binary_session_conflict', "The session $why.");
  $err->{status} = 409;
  return $err;
}

sub unfit {
  my ($ctx) = @_;
  return conflict($ctx, 'answered an offset or a length that does not fit a safe integer');
}

sub spent {
  my ($ctx) = @_;
  return $ctx->make_error('binary_source_spent', 'A stream source is read once: an append that '
    . 'failed after its bytes left cannot be sent again. Send a source that can be read again '
    . '(bytes or a file) to resume.');
}

# A last append answered with the whole size completes the upload unless the
# dialect's own signal says otherwise: an answer without Upload-Complete
# counts as complete.
sub final_complete {
  my ($signals, $confirms) = @_;
  return !$signals || !defined $confirms || $confirms ? 1 : 0;
}

sub origin_of {
  my ($url) = @_;
  my $u = defined $url ? ProjectNameUtilities::parse_url("$url") : undef;
  return $u && '' ne $u->{hostname} ? ProjectNameUtilities::_url_origin($u) : undef;
}

# The URL is on an origin the entity's operations go to: the client's base, or
# a server one of them declares.
sub own_origin {
  my ($ctx, $entity, $url) = @_;
  my $ops = (($ctx->{config}{entity} || {})->{$entity} || {})->{op} || {};
  my @servers = map { @{ $_->{servers} || [] } } map { @{ $_->{points} || [] } } values %$ops;
  return ProjectNameUtilities::api_origin($ctx, $url,
    { origins => [map { ProjectNameUtilities::server_url($ctx, $_)->{url} } @servers] });
}

# The API's own origin, or a host the hosts option names.
sub reachable {
  my ($ctx, $own, $url) = @_;
  my $u = ProjectNameUtilities::parse_url("$url");
  return 0 unless $u;
  return 1 if $own;
  my @hosts = ProjectNameUtilities::transfer_hosts($ctx);
  return (grep { $_ eq $u->{hostname} || $_ eq $u->{host} } @hosts) ? 1 : 0;
}

# The record a session transfer's answer leaves for the driver.
sub answer {
  my ($transfer, $headers) = @_;
  my $session = ref $transfer eq 'HASH' ? $transfer->{session} : undef;
  return unless ref $session eq 'HASH';
  my %out;
  if (Voxgig::Struct::ismap($headers)) {
    $out{ lc $_ } = defined $headers->{$_} ? "$headers->{$_}" : '' for keys %$headers;
  }
  $session->{answer} = \%out;
  return;
}


# A running SHA-256 of a source's bytes from its start: `base` holds the
# bytes the server has acknowledged, `run` those read in order beyond them.
package ProjectNameBinarySessionPrefix;

sub new {
  my ($class) = @_;
  my $base = Digest::SHA->new(256);
  return bless { base => $base, run => $base->clone, at => 0, run_at => 0 }, $class;
}

sub at { $_[0]->{at} }

sub feed {
  my ($self, $at, $chunk) = @_;
  return unless $at <= $self->{run_at} && $self->{run_at} < $at + length $chunk;
  $self->{run}->add(substr($chunk, $self->{run_at} - $at));
  $self->{run_at} = $at + length $chunk;
  return;
}

# The digest moves to a stated offset; false when the bytes up to it cannot
# be read again.
sub settle {
  my ($self, $ctx, $cursor, $offset) = @_;
  if ($offset != $self->{run_at}) {
    return 0 unless $cursor->replayable;
    my $from = $offset < $self->{at} ? 0 : $self->{at};
    $self->{run} = 0 == $from ? Digest::SHA->new(256) : $self->{base}->clone;
    $self->{run_at} = $from;
    if ($from < $offset) {
      my $reader = $cursor->source->open_at($ctx, $from);
      while (defined(my $chunk = $reader->())) {
        my $left = $offset - $self->{run_at};
        my $part = length $chunk > $left ? substr($chunk, 0, $left) : $chunk;
        $self->{run}->add($part);
        $self->{run_at} += length $part;
        last if $offset <= $self->{run_at};
      }
    }
    return 0 if $offset != $self->{run_at};
  }
  $self->{base} = $self->{run}->clone;
  $self->{at} = $offset;
  return 1;
}

sub digest {
  my ($self) = @_;
  return MIME::Base64::encode_base64($self->{base}->clone->digest, '');
}


# The bytes of a source from an offset, one attempt each. A source that can
# be read again opens there afresh; a stream is read once, by every slice in
# turn, and is spent the moment a slice it fed fails.
package ProjectNameBinarySessionCursor;

sub new {
  my ($class, $source) = @_;
  return bless { source => $source, reader => undef, pending => undef, at => 0, failed => 0,
    prefix => undef }, $class;
}

sub source { $_[0]->{source} }

sub replayable { $_[0]->{source}->replayable ? 1 : 0 }

sub slice {
  my ($self, $start, $length) = @_;
  return ProjectNameBinarySessionSlice->new($self, $start, $length);
}

# No append reads a source that declares no bytes: what it gives is seen here.
sub check_empty {
  my ($self, $ctx) = @_;
  my $size = $self->{source}->size;
  return unless defined $size && 0 == $size;
  my $reader = $self->{source}->open_at($ctx, 0);
  1 while defined $reader->();
  $self->{reader} = $reader unless $self->replayable;
  return;
}

sub read {
  my ($self, $ctx, $start, $length) = @_;
  my $left = $length;
  my $ended = 0;
  my $short = sub {
    $ended = 1;
    die $ctx->make_error('binary_source_refused', "The source ended $left bytes before the size "
      . 'the session was given.') if 0 < $left;
    return undef;
  };

  if ($self->replayable) {
    my $reader;
    return sub {
      return undef if $ended;
      return $short->() if 0 >= $left;
      $reader //= $self->{source}->open_at($ctx, $start);
      my $chunk = $reader->();
      return $short->() unless defined $chunk;
      $chunk = substr($chunk, 0, $left) if length $chunk > $left;
      $self->{prefix}->feed($start + $length - $left, $chunk) if $self->{prefix};
      $left -= length $chunk;
      return $chunk;
    };
  }

  return sub {
    return undef if $ended;
    return $short->() if 0 >= $left;
    unless ($self->{reader}) {
      $self->{reader} = $self->{source}->open_at($ctx, $start);
      $self->{at} = $start;
    }
    die ProjectNameBinarySession::spent($ctx) if $self->{failed} || $start + $length - $left != $self->{at};
    my $chunk = $self->{pending};
    $self->{pending} = undef;
    unless (defined $chunk) {
      $chunk = $self->{reader}->();
      return $short->() unless defined $chunk;
      $chunk = ProjectNameBinary::to_bytes($chunk);
    }
    if (length $chunk > $left) {
      $self->{pending} = substr($chunk, $left);
      $chunk = substr($chunk, 0, $left);
    }
    $left -= length $chunk;
    $self->{prefix}->feed($self->{at}, $chunk) if $self->{prefix};
    $self->{at} += length $chunk;
    return $chunk;
  };
}

# The caller's source is let go: a filehandle not read to its end closed.
sub release {
  my ($self) = @_;
  $self->{reader} = undef;
  $self->{failed} = 1;
  my $source = $self->{source};
  eval { $source->release; 1 } if Scalar::Util::blessed($source) && $source->can('release');
  return;
}


# One append's share of a source. It has no release of its own, so the end
# of one append's body never lets the caller's stream go.
package ProjectNameBinarySessionSlice;

our @ISA = ('ProjectNameBinarySourceBase');

sub new {
  my ($class, $cursor, $start, $length) = @_;
  my $self = bless { kind => 'bytes', cursor => $cursor, start => $start, length => $length },
    $class;
  return $self->_named({ type => $cursor->source->type });
}

sub size { $_[0]->{length} }
sub replayable { $_[0]->{cursor}->replayable }

sub open {
  my ($self, $ctx) = @_;
  return $self->{cursor}->read($ctx, $self->{start}, $self->{length});
}


# An upload session's driver: send(), token() and resume() of a session
# entity, over the entity's own operations.
package ProjectNameBinarySessions;

# What the SDK knows of one session, kept for as long as its entity
# instance lives: where the create said it is, and how far it has gone.
Hash::Util::FieldHash::fieldhash(my %STATE);

sub new {
  my ($class, $feature) = @_;
  my $self = bless { feature => $feature }, $class;
  Scalar::Util::weaken($self->{feature});
  return $self;
}

sub state {
  my ($self, $entity) = @_;
  return $STATE{$entity} //= {};
}

sub driver {
  my ($self, $entity, $sdef) = @_;
  return {
    send => sub { $self->send_source($entity, $sdef, @_) },
    token => sub { $self->token($entity, $sdef) },
    resume => sub { $self->resume($entity, $sdef, @_) },
  };
}

# A create of a session entity says where the session is.
sub done {
  my ($self, $ctx) = @_;
  my $entity = $ctx->{entity};
  my $result = $ctx->{result};
  return unless ref $ctx->{op} && 'create' eq ($ctx->{op}{name} // '')
    && Scalar::Util::blessed($entity) && $entity->can('_binary_session')
    && $result && $result->{ok};
  my $url = $ctx->{spec} ? $ctx->{spec}{url} : undef;
  my $origin = ProjectNameBinarySession::origin_of($url);
  return unless defined $origin;
  my $state = $self->state($entity);
  $state->{origin} = $origin;
  my $location = ProjectNameUtilities::header_value($result->{headers}, 'location');
  my $at = '' eq $location ? undef : ProjectNameUtilities::resolve_location("$url", $location);
  return unless defined $at && ProjectNameUtilities::parse_url($at);
  $state->{location} = $at;
  # The session keeps this URL, so its mask outlives the call that met it.
  $self->_capability($ctx, { url => $at })
    if $origin ne (ProjectNameBinarySession::origin_of($at) // '');
  return;
}

sub _ctx { $_[1]->{_entctx} }

sub token {
  my ($self, $entity, $sdef) = @_;
  my $state = $self->state($entity);
  my $record = $entity->data_get || {};
  my $match = { (defined $record->{id} ? (id => $record->{id}) : ()), %{ $entity->match_get || {} } };
  # resume() takes no list and no map in a token's match.
  delete $match->{$_} for grep { !ProjectNameBinarySession::scalar_value($match->{$_}) } keys %$match;
  my $token = {
    'binary$' => $ProjectNameBinarySession::TOKEN,
    entity => $entity->get_name,
    dialect => $sdef->{dialect},
    match => $match,
    offset => ProjectNameBinarySession::whole($state->{offset}) ? 0 + $state->{offset} : 0,
  };
  my $size = ProjectNameBinarySession::whole($state->{size}) ? $state->{size}
    : ProjectNameBinarySession::whole($record->{size}) ? $record->{size} : undef;
  $token->{size} = 0 + $size if defined $size;
  $token->{url} = $state->{location} if defined $state->{location};
  $token->{sha256} = $state->{sha256}
    if defined $state->{sha256} && ProjectNameBinarySession::whole($state->{offset});
  $token->{refused} = $state->{refused} if defined $state->{refused};
  $self->_capability($self->_ctx($entity), $token);
  return $token;
}

sub resume {
  my ($self, $entity, $sdef, $token) = @_;
  my $ctx = $self->_ctx($entity);
  my $invalid = sub { $ctx->make_error('binary_resume_invalid', "The resume token $_[0].") };
  die $invalid->("is not an upload session's")
    unless ref $token eq 'HASH' && $ProjectNameBinarySession::TOKEN eq ($token->{'binary$'} // '');
  die $invalid->('is for another entity or dialect')
    if $entity->get_name ne ($token->{entity} // '') || ($sdef->{dialect} // '') ne ($token->{dialect} // '');
  my $match = $token->{match};
  die $invalid->('names no record') unless ref $match eq 'HASH'
    && !grep { !ProjectNameBinarySession::scalar_value($_) } values %$match;
  die $invalid->('holds no whole offset and size')
    if !ProjectNameBinarySession::whole($token->{offset})
      || (defined $token->{size} && !ProjectNameBinarySession::whole($token->{size}));
  die $invalid->('holds an offset past its size')
    if defined $token->{size} && $token->{size} < $token->{offset};
  my $sha = $token->{sha256};
  die $invalid->('holds a digest that is not a SHA-256 value')
    if defined $sha && !(!ref $sha && $sha =~ $ProjectNameBinarySession::DIGEST);
  die $invalid->('is of an upload that was refused: open a new one') if defined $token->{refused};
  my $url = $token->{url};
  if (defined $url) {
    my $u = !ref $url ? ProjectNameUtilities::parse_url("$url") : undef;
    die $invalid->('holds a session URL that is not http or https')
      unless $u && ('http' eq $u->{scheme} || 'https' eq $u->{scheme}) && '' ne $u->{hostname}
        && "$url" =~ m{\A[A-Za-z][A-Za-z0-9+.-]*://};
    my ($authority) = "$url" =~ m{\A[^:]*://([^/?#]*)};
    die $invalid->('holds a session URL with credentials in it') if ($authority // '') =~ /@/;
    die $invalid->('holds a session URL on an origin this client does not reach')
      unless ProjectNameBinarySession::reachable($ctx,
        ProjectNameBinarySession::own_origin($ctx, $entity->get_name, "$url"), $url);
  }
  $self->_capability($ctx, $token);

  my $next = $entity->make;
  $next->match_set({ %$match });
  $next->data_set({ %$match });
  my $state = $self->state($next);
  $state->{offset} = 0 + $token->{offset};
  $state->{size} = defined $token->{size} ? 0 + $token->{size} : undef;
  $state->{sha256} = $sha;
  $state->{location} = defined $url ? "$url" : undef;
  $state->{origin} = ProjectNameBinarySession::origin_of($url);
  $state->{resumed} = 1;
  return $next;
}

sub send_source {
  my ($self, $entity, $sdef, $source, $opts, $ctrl) = @_;
  my $ctx = $self->_ctx($entity);
  my $feature = $self->{feature};
  my $name = $ProjectNameBinarySession::PLUGIN{ $sdef->{dialect} // '' };
  my $dialect = defined $name ? $feature->{plugins}{$name} : undef;
  die $ctx->make_error('binary_feature_inactive', "send() needs the binary feature's "
    . ($name // 'session') . ' plugin, which this SDK does not have active.') unless $dialect;
  die $feature->_denied($ctx, 'write') if $feature->_option_off('write');

  my $state = $self->state($entity);
  $self->_origins($ctx, $state);

  my $src = ProjectNameUtilities::is_source($source) ? $source
    : defined $source && !ref $source ? ProjectNameBinarySource->new($source) : undef;
  die $ctx->make_error('binary_source_refused', 'send() takes bytes or a source built by '
    . '$client->binary.') unless $src && $src->can('open_at');

  my $cursor = ProjectNameBinarySessionCursor->new($src);
  my ($out, $err);
  my $ok = eval { $out = $self->_send($ctx, $entity, $sdef, $dialect, $state, $cursor, $opts, $ctrl); 1 };
  $err = $@;
  $cursor->release;
  die $err unless $ok;
  return $out;
}

sub _send {
  my ($self, $ctx, $entity, $sdef, $dialect, $state, $cursor, $opts, $ctrl) = @_;
  die ProjectNameBinarySession::conflict($ctx, "ended with HTTP $state->{refused} and takes no more "
    . 'bytes: open a new one') if defined $state->{refused};
  my $whole = \&ProjectNameBinarySession::whole;
  my $options = $self->{feature}{options}{session};
  $options = {} unless ref $options eq 'HASH';
  my $attempts = ProjectNameUtilities::numeric_option($options->{attempts}, $ProjectNameBinarySession::ATTEMPTS, 1);
  my $chunk = ProjectNameUtilities::numeric_option(ref $opts eq 'HASH' ? $opts->{chunk} : undef,
    ProjectNameUtilities::numeric_option($options->{chunk}, $ProjectNameBinarySession::CHUNK, 1), 1);
  my $signals = ref $dialect->{complete_of} eq 'CODE' ? 1 : 0;
  my $signal = ref $ctrl eq 'HASH' ? $ctrl->{signal} : undef;

  my $progress = ref $ctrl eq 'HASH' ? $ctrl->{progress} : undef;
  my $last;
  my $attempt = 1;
  # A report to the caller never changes the upload it reports on.
  my $report = sub {
    my ($offset, $size, $final) = @_;
    my $now = Time::HiRes::time();
    return unless ref $progress eq 'CODE'
      && ($final || !defined $last || $ProjectNameBinarySession::PROGRESS_INTERVAL <= $now - $last);
    $last = $now;
    eval { $progress->({ slot => '', direction => 'write', count => $offset, total => $size,
      attempt => $attempt, restarted => (1 < $attempt ? 1 : 0) }); 1 };
    return;
  };

  my $first = $self->_offset($ctx, $entity, $sdef, $dialect, $ctrl);
  my @known = grep { $whole->($_) } (ref $opts eq 'HASH' ? $opts->{size} : undef),
    $cursor->source->size, $state->{size}, $first->{size};
  die $ctx->make_error('binary_source_refused', 'send() needs the size of what it sends: give a '
    . 'source that knows it, or the size option.') unless @known;
  my $size = 0 + $known[0];
  if (grep { $_ != $size } @known) {
    die $state->{resumed}
      ? $ctx->make_error('binary_resume_invalid', 'The source is not the file the session holds: '
        . 'their sizes differ.')
      : $ctx->make_error('binary_source_refused', "The source's size, the size option and the "
        . "session's size do not agree.");
  }
  die ProjectNameBinarySession::conflict($ctx, 'answered an offset past the size of the upload')
    if $size < $first->{offset};
  my $limit = $first->{limit};
  if (defined $limit) {
    die ProjectNameBinarySession::conflict($ctx, "limits an append to $limit bytes, below the least "
      . "this SDK sends ($ProjectNameBinarySession::APPEND_FLOOR)")
      if $limit < $ProjectNameBinarySession::APPEND_FLOOR && $limit < $size - $first->{offset};
    $chunk = $limit if $limit < $chunk;
  }
  $state->{size} = $size;

  $self->_verify($ctx, $state, $cursor, $first->{offset});
  $cursor->check_empty($ctx);

  my $offset = $first->{offset};
  my $acked = $offset;
  my $sent = $offset;
  my $failures = 0;
  my $rewinds = 0;
  my $complete = 0;

  # An offset the server states: whole, within what was sent and the size;
  # one behind what it acknowledged is a rewind, which no later success
  # forgives.
  my $stated = sub {
    my ($told, $unfit) = @_;
    die ProjectNameBinarySession::unfit($ctx) if $unfit;
    die ProjectNameBinarySession::conflict($ctx, 'answered an offset past the bytes sent or the '
      . 'size of the upload')
      if !$whole->($told) || $size < $told || ($sent > $acked ? $sent : $acked) < $told;
    if ($told < $acked) {
      $rewinds++;
      die ProjectNameBinarySession::conflict($ctx, 'moved its offset back behind bytes it had '
        . 'acknowledged, more often than the attempts option allows') if $attempts <= $rewinds;
    }
    $acked = $told if $acked < $told;
    return 0 + $told;
  };
  # The server's word completes an upload at its last byte, and refuses one before it.
  my $judge = sub {
    my ($said) = @_;
    die ProjectNameBinarySession::conflict($ctx, 'marked the upload complete before its last byte')
      if $said && $offset < $size;
    $complete = $offset == $size && (!$signals || $said) ? 1 : 0;
  };
  my $settle = sub {
    my ($at) = @_;
    $offset = $at;
    $state->{offset} = $at;
    my $prefix = $cursor->{prefix};
    $state->{sha256} = $prefix && $prefix->settle($ctx, $cursor, $at) ? $prefix->digest : undef;
    $cursor->{prefix} = undef unless defined $state->{sha256};
  };
  my $reread = sub {
    my $read = $self->_offset($ctx, $entity, $sdef, $dialect, $ctrl);
    $settle->($stated->($read->{offset}, 0));
    $judge->($read->{complete});
  };
  $judge->($first->{complete});

  until ($complete) {
    my $length = $size - $offset < $chunk ? $size - $offset : $chunk;
    my $end = $offset + $length;
    my $final = $end == $size ? 1 : 0;
    $sent = $end if $sent < $end;
    my $transfer = $self->_transfer($dialect, 'append', $dialect->{append_headers}->($offset, $length, $final));
    my $ok = eval { $self->_append($entity, $sdef, $transfer, $cursor, $offset, $length, $ctrl); 1 };
    unless ($ok) {
      my $err = $@;
      my $code = ProjectNameBinarySession::code_of($err);
      die $err if 'request_aborted' eq $code || ProjectNameHelpers::cancelled($signal);
      my $status = ProjectNameBinarySession::status_of($err);
      # The upload is whole, and what it was for refused it: no append changes that.
      if (400 <= $status && $signals && $dialect->{complete_of}->($transfer->{session}{answer} || {})) {
        $state->{refused} = $status;
        die $err;
      }
      die ProjectNameBinarySession::gone($ctx, $status) if 404 == $status || 410 == $status;
      unless ($cursor->replayable) {
        $cursor->{failed} = 1;
        die $err if 'binary_source_spent' eq $code;
        die ProjectNameBinarySession::spent($ctx);
      }
      $failures++;
      $attempt++;
      die $err if $attempts <= $failures;
      $reread->();
      next;
    }

    my $answer = $transfer->{session}{answer} || {};
    my ($moved, $unfit) = $dialect->{offset_of}->($answer);
    my $confirms = $signals ? $dialect->{complete_of}->($answer) : undef;
    # An answer that says only whether the upload is complete took the whole append.
    $moved = $end if !defined $moved && !$unfit && !$final && defined $confirms;
    if (!defined $moved && !$unfit) {
      die ProjectNameBinarySession::conflict($ctx, 'answered an append without the offset it reached')
        unless $signals && $final;
      unless (defined $confirms && $confirms) {
        $reread->();
        die ProjectNameBinarySession::conflict($ctx, 'did not confirm the upload complete')
          unless $complete;
        last;
      }
      $moved = $size;
    }
    my $was = $offset;
    $settle->($stated->($moved, $unfit));
    $judge->(1) if $confirms;
    if ($final && $offset == $size) {
      if (ProjectNameBinarySession::final_complete($signals, $confirms)) {
        $complete = 1;
      }
      else {
        $reread->();
        die ProjectNameBinarySession::conflict($ctx, 'did not confirm the upload complete')
          unless $complete;
      }
    }
    elsif ($offset <= $was) {
      $failures++;
      $attempt++;
      die ProjectNameBinarySession::conflict($ctx, 'took no bytes of an append, more often than '
        . 'the attempts option allows') if $attempts <= $failures;
      next;
    }
    else {
      $failures = 0;
    }
    $report->($offset, $size, 0);
  }

  $report->($offset, $size, 1);
  return $entity;
}

# A source that can be read from its start must begin with the bytes the
# session already holds, as far as a digest of them was kept.
sub _verify {
  my ($self, $ctx, $state, $cursor, $offset) = @_;
  my $prefix = $cursor->{prefix} = ProjectNameBinarySessionPrefix->new;
  if (defined $state->{sha256} && ProjectNameBinarySession::whole($state->{offset})
    && $cursor->replayable) {
    die $ctx->make_error('binary_resume_invalid', 'The source is not the file the session holds: '
      . "its first $state->{offset} bytes differ.")
      if !$prefix->settle($ctx, $cursor, $state->{offset}) || $state->{sha256} ne $prefix->digest;
  }
  $state->{offset} = $offset;
  $state->{sha256} = $prefix->settle($ctx, $cursor, $offset) ? $prefix->digest : undef;
  $cursor->{prefix} = undef unless defined $state->{sha256};
  return;
}

# A session URL is a capability and no request follows it. One on another
# origin refuses the session unless the hosts option names its host.
sub _origins {
  my ($self, $ctx, $state) = @_;
  return unless defined $state->{location};
  my $origin = ProjectNameBinarySession::origin_of($state->{location});
  my $own = defined $origin && defined $state->{origin} && $origin eq $state->{origin};
  return if ProjectNameBinarySession::reachable($ctx, $own, $state->{location});
  die $ctx->make_error('binary_redirect_refused', 'The upload session is on another origin, which '
    . "no append reaches unless the binary feature's hosts option names it.");
}

sub _capability {
  my ($self, $ctx, $token) = @_;
  my $add = ref $ctx && $ctx->{utility} ? $ctx->{utility}{clean_add} : undef;
  return unless ref $add eq 'CODE';
  if (defined $token->{url} && !ref $token->{url}) {
    $add->($ctx, $_) for ProjectNameUtilities::capability_forms($ctx, $token->{url});
  }
  for my $value (values %{ ref $token->{match} eq 'HASH' ? $token->{match} : {} }) {
    $add->($ctx, $value) if defined $value && !ref $value;
  }
  return;
}

sub _transfer {
  my ($self, $dialect, $phase, $headers) = @_;
  my $transfer = $self->{feature}->_session_transfer;
  $transfer->{session} = { dialect => $dialect->{dialect}, phase => $phase, headers => $headers };
  return $transfer;
}

# The caller's control for one run of an operation, less its progress, which
# only send() reports to.
sub _ctrl {
  my ($ctrl, $transfer) = @_;
  return { %{ ref $ctrl eq 'HASH' ? $ctrl : {} }, progress => undef, transfer => $transfer };
}

sub _offset {
  my ($self, $ctx, $entity, $sdef, $dialect, $ctrl) = @_;
  my $transfer = $self->_transfer($dialect, 'offset', $dialect->{offset_headers}->());
  my $op = $sdef->{offset};
  my $ok = eval { $entity->$op({}, _ctrl($ctrl, $transfer)); 1 };
  unless ($ok) {
    my $err = $@;
    my $status = ProjectNameBinarySession::status_of($err);
    die ProjectNameBinarySession::gone($ctx, $status) if 404 == $status || 410 == $status;
    die $err;
  }
  my $answer = $transfer->{session}{answer} || {};
  my $record = $entity->data_get || {};
  my ($told, $tunfit) = $dialect->{offset_of}->($answer);
  my ($given, $gunfit) = $dialect->{size_of}->($answer);
  die ProjectNameBinarySession::unfit($ctx) if $tunfit || $gunfit;
  my $whole = \&ProjectNameBinarySession::whole;
  return {
    offset => 0 + ($told // ($whole->($record->{offset}) ? $record->{offset} : 0)),
    size => $given // ($whole->($record->{size}) ? $record->{size} : undef),
    limit => (ref $dialect->{limit_of} eq 'CODE' ? $dialect->{limit_of}->($answer) : undef),
    complete => (ref $dialect->{complete_of} eq 'CODE' ? $dialect->{complete_of}->($answer) : undef),
  };
}

sub _append {
  my ($self, $entity, $sdef, $transfer, $cursor, $offset, $length, $ctrl) = @_;
  my $body = $cursor->slice($offset, $length);
  $transfer->{total} = $length;
  my $op = $sdef->{append};
  $entity->$op({ $ProjectNameUtilities::RAW_BODY => $body }, _ctrl($ctrl, $transfer));
  return;
}

1;
