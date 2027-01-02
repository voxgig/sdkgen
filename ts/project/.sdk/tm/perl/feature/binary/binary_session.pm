# ProjectName SDK binary feature: upload sessions
#
# send() is a loop that reads the offset and appends from it in chunks,
# whichever way the session is reached; the dialect's plugin, read from the
# feature's plugin table, says what goes on the wire.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();
use Hash::Util::FieldHash ();
use Digest::SHA ();
use MIME::Base64 ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../../core/control.pm"));
require(Cwd::abs_path("$__dir/../../utility/binary.pm"));
require(Cwd::abs_path("$__dir/../../utility/media.pm"));
require(Cwd::abs_path("$__dir/../../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../../utility/fetcher.pm"));
require(Cwd::abs_path("$__dir/../../utility/origin.pm"));
require(Cwd::abs_path("$__dir/../../utility/option.pm"));
require(Cwd::abs_path("$__dir/../../utility/plain.pm"));
require(Cwd::abs_path("$__dir/../../utility/prepare_headers.pm"));


package ProjectNameBinarySession;

our %PLUGIN = (tus => 'session-tus', ietf => 'session-rufh', graph => 'session-graph',
  google => 'session-google');
# An upload in parts is reached by its entity's operations alone, and never at a link.
our $PARTS = 'parts';
our $PARTS_PLUGIN = 'session-parts';
our $CHUNK = 8388608;
our $ATTEMPTS = 5;
our $TOKEN = 'session';
# The least a server may hold an append to while more than that is left.
our $APPEND_FLOOR = 1024;
our $DIGEST = qr{\A[A-Za-z0-9+/]{43}=\z};
# The refusals that say how long to wait before another request.
our %WAITED = (429 => 1, 503 => 1);
# The SDK's own refusals, which another request would meet again.
our $REFUSAL = qr/\A(?:binary|cost|fetch|hmac|spec|url)_/;
# Begins the path of a value that stands in a header of the answer.
our $HEADER = 'header:';
# What a control says of its own call alone.
our @OWN_CTRL = qw(accept explain progress);

sub whole {
  my ($n, $min) = @_;
  return defined $n && !ref $n && ProjectNameUtilities::safe_digits($n) && ($min // 0) <= $n ? 1 : 0;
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

# `$sent` says that the file's last bytes went to the session before.
sub gone {
  my ($ctx, $status, $sent) = @_;
  my $err = $ctx->make_error('binary_session_expired', "The upload session is gone (HTTP $status): "
    . 'it expired or was abandoned; open a new one.' . ($sent ? ' The last bytes of the file had '
    . 'been sent to it, so the file may have arrived.' : ''));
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
  return conflict($ctx, 'answered no offset that can be read, or an offset or a length that does not fit '
    . 'a safe integer');
}

sub spent {
  my ($ctx) = @_;
  return $ctx->make_error('binary_source_spent', 'A stream source is read once: an append that '
    . 'failed after its bytes left cannot be sent again. Send a source that can be read again '
    . '(bytes or a file) to resume.');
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

# (HashRef|undef $headers) -> HashRef, each value as text under its name in small letters
sub header_map {
  my ($headers) = @_;
  return {} unless Voxgig::Struct::ismap($headers);
  return { map { (lc $_ => defined $headers->{$_} ? "$headers->{$_}" : '') } keys %$headers };
}

# The value at a path of an answer: in its record, or among its headers.
sub value_at {
  my ($path, $record, $headers) = @_;
  return undef if !defined $path || ref $path || '' eq $path;
  if (0 == index($path, $HEADER)) {
    my $value = ProjectNameUtilities::header_value($headers, lc substr($path, length $HEADER));
    return '' eq $value ? undef : $value;
  }
  my $at = $record;
  $at = _member($at, $_) for split /\./, $path, -1;
  return $at;
}

sub _member {
  my ($at, $name) = @_;
  return $name =~ /\A\d+\z/ ? $at->[$name] : undef if Voxgig::Struct::islist($at);
  return Voxgig::Struct::ismap($at) ? $at->{$name} : undef;
}

sub key_header {
  my ($ctx) = @_;
  my $named = ProjectNameOption::feature_option($ctx, 'idempotency', 'header');
  return defined $named && !ref $named && '' ne $named ? $named : 'Idempotency-Key';
}

# What the caller's control says to a call that the SDK makes for another one:
# all but what is that one's own, such as its idempotency key.
# (ProjectNameContext $ctx, HashRef|undef $ctrl) -> HashRef
sub inner_ctrl {
  my ($ctx, $ctrl) = @_;
  my %passed = ref $ctrl eq 'HASH' ? %$ctrl : ();
  delete @passed{ @OWN_CTRL, $ProjectNameControl::HEARD };
  if (defined $passed{headers}) {
    $passed{headers} = { %{ ProjectNameUtilities::name_map($passed{headers}) || {} } };
    ProjectNameUtilities::drop_headers($passed{headers}, key_header($ctx));
  }
  return \%passed;
}

# An instance with an entity's record and match, which a call changes in its place.
sub copy_of {
  my ($entity) = @_;
  my $copy = $entity->make;
  $copy->{$_} = Voxgig::Struct::clone($entity->{$_}) for qw(_data _match);
  return $copy;
}

# The record a session transfer's answer leaves for the driver.
sub answer {
  my ($transfer, $headers) = @_;
  my $session = ref $transfer eq 'HASH' ? $transfer->{session} : undef;
  $session->{answer} = header_map($headers) if ref $session eq 'HASH';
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
  if ($offset == $self->{at}) {
    $self->{run} = $self->{base}->clone;
    $self->{run_at} = $offset;
    return 1;
  }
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

# Each of `taps` takes every byte once and in order, however often it is read.
sub new {
  my ($class, $source) = @_;
  return bless { source => $source, taps => [], tapped => 0, held => undef, held_at => 0,
    reader => undef, pending => undef, at => 0, failed => 0, prefix => undef }, $class;
}

sub source { $_[0]->{source} }

sub replayable { $_[0]->{source}->replayable ? 1 : 0 }

sub slice {
  my ($self, $start, $length) = @_;
  return ProjectNameBinarySessionSlice->new($self, $start, $length);
}

# The bytes of one append, which are kept until those of another are asked for.
sub hold {
  my ($self, $ctx, $start, $length) = @_;
  if (defined $self->{held} && $start == $self->{held_at} && $length == length $self->{held}) {
    $self->{prefix}->feed($start, $self->{held}) if $self->{prefix};
    return $self->{held};
  }
  $self->{held} = undef;
  my $bytes = '';
  if (0 < $length) {
    my $reader = $self->read($ctx, $start, $length);
    while (defined(my $chunk = $reader->())) {
      $bytes .= $chunk;
    }
  }
  $self->{held_at} = $start;
  return $self->{held} = $bytes;
}

# Whether an append from this offset can be made again.
sub again {
  my ($self, $at) = @_;
  return 1 if $self->replayable;
  return defined $self->{held}
    && ($at == $self->{held_at} || $at == $self->{held_at} + length $self->{held}) ? 1 : 0;
}

# The digest of the bytes before an offset, for as long as one can be kept.
sub settled {
  my ($self, $ctx, $at) = @_;
  $self->{prefix} = undef unless $self->{prefix} && $self->{prefix}->settle($ctx, $self, $at);
  return $self->{prefix} ? $self->{prefix}->digest : undef;
}

sub _feed {
  my ($self, $at, $chunk) = @_;
  $self->{prefix}->feed($at, $chunk) if $self->{prefix};
  my $end = $at + length $chunk;
  return unless $at <= $self->{tapped} && $self->{tapped} < $end;
  my $fresh = substr($chunk, $self->{tapped} - $at);
  $_->{update}->($fresh) for @{ $self->{taps} };
  $self->{tapped} = $end;
  return;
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
      $self->_feed($start + $length - $left, $chunk);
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
    $self->_feed($self->{at}, $chunk);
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
  return $self->_named({ name => $cursor->source->name, type => $cursor->source->type });
}

sub size { $_[0]->{length} }
sub replayable { $_[0]->{cursor}->replayable }

sub open {
  my ($self, $ctx) = @_;
  return $self->{cursor}->read($ctx, $self->{start}, $self->{length});
}


# How the loop reaches a session. `offset` answers { offset, size, limit,
# complete, own }, `own` where the SDK counted it, which says nothing of a lost
# answer; `append` { offset, complete, err, after }, a refusal and the time that
# it asks to wait. A way holds the context and the call that the loop runs for,
# and whether the dialect says when an upload is complete.
package ProjectNameBinarySessionWay;

sub new {
  my ($class, $held) = @_;
  return bless { %$held }, $class;
}

sub ctx { $_[0]->{ctx} }
sub call_name { $_[0]->{call_name} }
sub signals { $_[0]->{signals} ? 1 : 0 }

# Each append but the last is a multiple of `grain`, and none is over `most`.
sub grain { 1 }
sub most { undef }

# False where the dialect has no empty append.
sub empty { 1 }

# The size of each append but the last, where the way has a say in it.
sub cut { undef }

# Told of each offset that the loop goes on from.
sub keep { return }


# A session reached by its entity's own operations, each request one run of the
# pipeline; the dialect's plugin says what goes on the wire.
package ProjectNameBinaryEntityWay;

our @ISA = ('ProjectNameBinarySessionWay');

# (HashRef $held) with feature, entity, def, dialect and ctrl
sub new {
  my ($class, $held) = @_;
  return ProjectNameBinarySessionWay::new($class, { %$held, ctx => $held->{entity}{_entctx},
    call_name => 'send()', signals => ref $held->{dialect}{complete_of} eq 'CODE' ? 1 : 0 });
}

sub offset {
  my ($self) = @_;
  my ($entity, $dialect) = @$self{qw(entity dialect)};
  my $transfer = $self->_transfer('offset', $dialect->{offset_headers}->());
  my $op = $self->{def}{offset};
  $entity->$op({}, $self->_passed($transfer));
  my $answer = $transfer->{session}{answer} || {};
  my $record = $entity->data_get || {};
  my $told = $dialect->{offset_of}->($answer);
  my $stated = $dialect->{size_of}->($answer);
  die ProjectNameBinarySession::unfit($self->{ctx})
    if grep { $ProjectNameUtilities::UNFIT eq ($_ // '') } $told, $stated;
  my $whole = sub { ProjectNameBinarySession::whole($_[0]) ? $_[0] : undef };
  return {
    offset => 0 + ($told // $whole->($record->{offset}) // 0),
    size => $stated // $whole->($record->{size}),
    limit => (ref $dialect->{limit_of} eq 'CODE' ? $dialect->{limit_of}->($answer) : undef),
    complete => (ref $dialect->{complete_of} eq 'CODE' ? $dialect->{complete_of}->($answer) : undef),
  };
}

sub append {
  my ($self, $cursor, $offset, $length, $final) = @_;
  my $dialect = $self->{dialect};
  my $transfer = $self->_transfer('append', $dialect->{append_headers}->($offset, $length, $final));
  $transfer->{total} = $length;
  my $op = $self->{def}{append};
  my $done = eval {
    $self->{entity}->$op({ $ProjectNameUtilities::RAW_BODY => $cursor->slice($offset, $length) },
      $self->_passed($transfer));
    1;
  };
  my $err = $done ? undef : $@;
  my $answer = $transfer->{session}{answer} || {};
  return {
    offset => scalar $dialect->{offset_of}->($answer),
    complete => (ref $dialect->{complete_of} eq 'CODE' ? $dialect->{complete_of}->($answer) : undef),
    err => $err,
    after => $answer->{'retry-after'},
  };
}

# The caller's control for one run of an operation, less its progress, which
# only send() reports to.
sub _passed {
  my ($self, $transfer) = @_;
  return { %{ ref $self->{ctrl} eq 'HASH' ? $self->{ctrl} : {} }, progress => undef, transfer => $transfer };
}

sub _transfer {
  my ($self, $phase, $headers) = @_;
  my $transfer = $self->{feature}->_session_transfer;
  $transfer->{session} = { dialect => $self->{dialect}{dialect}, phase => $phase, headers => $headers };
  return $transfer;
}


# An upload session's driver: send() is a loop that reads the offset and
# appends from it in chunks, whichever way the session is reached.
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

sub _keep {
  my ($self, $entity, $state) = @_;
  return $STATE{$entity} = $state;
}

sub driver {
  my ($self, $entity, $sdef) = @_;
  return {
    send => sub { $self->send_source($entity, $sdef, @_) },
    token => sub { $self->token($entity, $sdef) },
    resume => sub { $self->resume($entity, $sdef, @_) },
  };
}

# A call that is one of a loop's says what it was answered, and a create of a
# session entity where the session is.
sub done {
  my ($self, $ctx) = @_;
  my ($entity, $result) = @$ctx{qw(entity result)};
  my $heard = ref $ctx->{ctrl} ? $ctx->{ctrl}{heard} : undef;
  @$heard{qw(sent status record headers)} = (defined $ctx->{out}{fetchdef} ? 1 : 0,
    $result ? @$result{qw(status resdata)} : (undef, undef),
    ProjectNameBinarySession::header_map($ctx->{response} ? $ctx->{response}{headers} : undef))
    if ref $heard eq 'HASH';
  return unless Scalar::Util::blessed($entity) && $entity->can('_binary_session')
    && $result && $result->{ok};
  my $dialect = ProjectNameHelpers::gpath($ctx->{config}, 'entity.' . $entity->get_name . '.session.dialect');
  if ($ProjectNameBinarySession::PARTS eq ($dialect // '')) {
    my $parts = $self->{feature}{plugins}{$ProjectNameBinarySession::PARTS_PLUGIN};
    $self->_keep($entity, $parts->{found}->($ctx, $self->state($entity))) if $parts;
  }
  elsif (ref $ctx->{op} && 'create' eq ($ctx->{op}{name} // '')) {
    $self->_located($ctx, $self->state($entity));
  }
  return;
}

sub token {
  my ($self, $entity, $sdef) = @_;
  my $ctx = $entity->{_entctx};
  my $state = $self->_state_of($entity, $sdef, 'token()');
  if ($ProjectNameBinarySession::PARTS eq $sdef->{dialect}) {
    my $made = $self->_spoken($entity, $sdef, 'token()')->{token}->($entity, $state);
    $self->_capability($ctx, { match => { key => $made->{key} } });
    return { 'binary$' => $ProjectNameBinarySession::TOKEN, entity => $entity->get_name,
      dialect => $sdef->{dialect}, %{ $made->{token} } };
  }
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
  $self->_capability($ctx, $token);
  return $token;
}

sub resume {
  my ($self, $entity, $sdef, $token) = @_;
  my $ctx = $entity->{_entctx};
  my $invalid = sub { $ctx->make_error('binary_resume_invalid', "The resume token $_[0].") };
  die $invalid->("is not an upload session's")
    unless ref $token eq 'HASH' && $ProjectNameBinarySession::TOKEN eq ($token->{'binary$'} // '');
  die $invalid->("is a binary slot's: give it to the slot's put() as its resume option")
    if exists $token->{slot};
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
  if ($ProjectNameBinarySession::PARTS eq $sdef->{dialect}) {
    my $taken = $self->_spoken($entity, $sdef, 'resume()')->{resume}->($entity, $token, $invalid);
    $self->_capability($ctx, { match => { key => $taken->{key} } });
    $self->_keep($taken->{next}, $taken->{state});
    return $taken->{next};
  }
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
  my $ctx = $entity->{_entctx};
  my $feature = $self->{feature};
  my $dialect = $self->_spoken($entity, $sdef, 'send()');
  die $feature->_denied($ctx, 'write') if $feature->_option_off('write');

  my $state = $self->_state_of($entity, $sdef, 'send()');
  $self->_origins($ctx, $state);

  my $src = ProjectNameUtilities::as_source($source);
  die $ctx->make_error('binary_source_refused', 'send() takes bytes or a source built by '
    . '$client->binary.') unless $src && $src->can('open_at');
  if (defined $state->{answer}) {
    ProjectNameBinarySessionCursor->new($src)->release;
    return $state->{answer};
  }

  my $transfer = $feature->_session_transfer($ctrl);
  my $way = $ProjectNameBinarySession::PARTS eq $sdef->{dialect}
    ? $dialect->{way}->({ feature => $feature, entity => $entity, state => $state, source => $src,
      transfer => $transfer, ctrl => $ctrl })
    : ProjectNameBinaryEntityWay->new({ feature => $feature, entity => $entity, def => $sdef,
      dialect => $dialect, ctrl => $ctrl });
  $self->drive($way, $state, $src, $transfer, $opts, $ctrl);
  $transfer->{tick}->(1);
  return $state->{answer} // $entity;
}

# Sends a source to a session, however it is reached, and lets the source go.
sub drive {
  my ($self, $way, $state, $source, $transfer, $opts, $ctrl) = @_;
  my $cursor = ProjectNameBinarySessionCursor->new($source);
  my $done = eval { $self->_run($way, $state, $cursor, $transfer, $opts, $ctrl); 1 };
  my $err = $@;
  $cursor->release;
  die $err unless $done;
  return;
}

# An upload in parts counts for itself, and its plugin says of which record.
sub _state_of {
  my ($self, $entity, $sdef, $what) = @_;
  my $state = $self->state($entity);
  return $state unless $ProjectNameBinarySession::PARTS eq $sdef->{dialect};
  return $self->_keep($entity, $self->_spoken($entity, $sdef, $what)->{counted}->($entity, $state));
}

sub _spoken {
  my ($self, $entity, $sdef, $what) = @_;
  my $dialect = $sdef->{dialect} // '';
  my $name = $ProjectNameBinarySession::PARTS eq $dialect ? $ProjectNameBinarySession::PARTS_PLUGIN
    : $ProjectNameBinarySession::PLUGIN{$dialect};
  return $self->{feature}->_plugin($entity->{_entctx}, $name // 'session', $what);
}

sub _located {
  my ($self, $ctx, $state) = @_;
  my $url = $ctx->{spec} ? $ctx->{spec}{url} : undef;
  my $origin = ProjectNameBinarySession::origin_of($url);
  return unless defined $origin;
  $state->{origin} = $origin;
  my $location = ProjectNameUtilities::header_value($ctx->{result}{headers}, 'location');
  my $at = '' eq $location ? undef : ProjectNameUtilities::resolve_location("$url", $location);
  return unless defined $at && ProjectNameUtilities::parse_url($at);
  $state->{location} = $at;
  # The session keeps this URL, so its mask outlives the call that met it.
  $self->_capability($ctx, { url => $at })
    if $origin ne (ProjectNameBinarySession::origin_of($at) // '');
  return;
}

# The transfer is the whole upload's: what it has moved is what was acknowledged.
sub _run {
  my ($self, $way, $state, $cursor, $transfer, $opts, $ctrl) = @_;
  my ($ctx, $signals) = ($way->ctx, $way->signals);
  my $signal = ref $ctrl eq 'HASH' ? $ctrl->{signal} : undef;
  die ProjectNameBinarySession::conflict($ctx, "ended with HTTP $state->{refused} and takes no more "
    . 'bytes: open a new one') if defined $state->{refused};
  my $whole = \&ProjectNameBinarySession::whole;
  my $given = ref $opts eq 'HASH' ? $opts : {};
  my $options = $self->{feature}{options}{session};
  $options = {} unless ref $options eq 'HASH';
  my $attempts = ProjectNameUtilities::numeric_option($options->{attempts}, $ProjectNameBinarySession::ATTEMPTS, 1);
  my $chunk = ProjectNameUtilities::numeric_option($given->{chunk},
    ProjectNameUtilities::numeric_option($options->{chunk}, $ProjectNameBinarySession::CHUNK, 1), 1);

  # Whether the session may hold the file's last bytes: they were sent to it.
  my $tail = $whole->($state->{size}, 1) && $state->{size} == ($state->{offset} // -1) ? 1 : 0;
  my $read = sub {
    my $told = eval { $way->offset };
    return $told if $told;
    my $err = $@;
    my $status = ProjectNameBinarySession::status_of($err);
    die 404 == $status || 410 == $status ? ProjectNameBinarySession::gone($ctx, $status, $tail) : $err;
  };

  my $first = $read->();
  my @sizes = ($given->{size}, $cursor->source->size, $state->{size}, $first->{size});
  my @known = grep { $whole->($_) } @sizes;
  die $ctx->make_error('binary_source_refused', $way->call_name . ' needs the size of what it sends: '
    . 'give a source that knows it, or the size option.') unless @known;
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
  my ($grain, $most) = ($way->grain, $way->most);
  $chunk = $most if defined $most && $most < $chunk;
  my $cut = $way->cut($size, $chunk);
  $chunk = defined $cut ? $cut : $chunk < $grain ? $grain : $chunk - $chunk % $grain;
  $state->{size} = $size;

  $self->_verify($ctx, $state, $cursor, $first->{offset});
  $cursor->check_empty($ctx);
  $way->keep($state);

  my $offset = $first->{offset};
  my $acked = $offset;
  my $sent = $offset;
  my $attempt = 1;
  my $failures = 0;
  my $rewinds = 0;
  my $complete = 0;
  my $refusal;
  my $counted = sub { @$transfer{qw(count total attempt)} = ($offset, $size, $attempt) };

  # An offset the server states: whole, within what was sent and the size;
  # one behind what it acknowledged is a rewind, which no later success
  # forgives.
  my $stated = sub {
    my ($told) = @_;
    die ProjectNameBinarySession::unfit($ctx) if $ProjectNameUtilities::UNFIT eq ($told // '');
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
    my $digest = $cursor->settled($ctx, $at);
    $offset = $at;
    @$state{qw(offset sha256)} = ($at, $digest);
    $way->keep($state);
  };
  my $reread = sub {
    my $again = $read->();
    $settle->($stated->($again->{offset}));
    $judge->($again->{complete});
    $tail = $offset == $size || ($again->{own} && $tail) ? 1 : 0;
  };
  $judge->($first->{complete});

  until ($complete) {
    my $length = $size - $offset < $chunk ? $size - $offset : $chunk;
    die $refusal // ProjectNameBinarySession::conflict($ctx, 'holds the whole file and has not completed it')
      if 0 == $length && !$way->empty;
    my $end = $offset + $length;
    my $final = $end == $size ? 1 : 0;
    my $before = $tail;
    $tail ||= $final;
    $sent = $end if $sent < $end;
    my $said = $way->append($cursor, $offset, $length, $final);
    my $confirms = $said->{complete};

    if (defined(my $err = $said->{err})) {
      my $code = ProjectNameBinarySession::code_of($err);
      die $err if 'request_aborted' eq $code || ProjectNameHelpers::cancelled($signal);
      my $status = ProjectNameBinarySession::status_of($err);
      # The upload is whole, and what it was for refused it: no append changes that.
      if (400 <= $status && $confirms) {
        $state->{refused} = $status;
        die $err;
      }
      die ProjectNameBinarySession::gone($ctx, $status, $before) if 404 == $status || 410 == $status;
      unless ($cursor->again($offset)) {
        $cursor->{failed} = 1;
        die $err if 'binary_source_spent' eq $code;
        die ProjectNameBinarySession::spent($ctx);
      }
      $failures++;
      $attempt++;
      die $err if $attempts <= $failures;
      $refusal = 400 <= $status ? $err : undef;
      $self->_wait($ctx, $status, $said->{after}, $signal);
      $reread->();
      next;
    }

    my $moved = $said->{offset};
    # An answer that says only whether the upload is complete took the whole append.
    $moved = $end if !defined $moved && !$final && defined $confirms;
    if (!defined $moved) {
      die ProjectNameBinarySession::conflict($ctx, 'answered an append without the offset it reached')
        unless $signals && $final;
      unless ($confirms) {
        $reread->();
        die ProjectNameBinarySession::conflict($ctx, 'did not confirm the upload complete')
          unless $complete;
        last;
      }
      $moved = $size;
    }
    my $was = $offset;
    $settle->($stated->($moved));
    $judge->(1) if $confirms;
    if ($final && $offset == $size) {
      if (!$signals || !defined $confirms || $confirms) {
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
    $counted->();
    $transfer->{tick}->();
  }
  $counted->();
  return;
}

# The time that a refusal names passes before the session is asked again, by a
# request that fails at once where the call was given up on.
sub _wait {
  my ($self, $ctx, $status, $after, $signal) = @_;
  return unless $ProjectNameBinarySession::WAITED{$status};
  my $asked = ProjectNameUtilities::retry_after_ms($after // '', ProjectNameHelpers::now_ms());
  eval { $self->{feature}->_pause($ctx, $asked, $signal); 1 } if defined $asked;
  return;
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
  $state->{sha256} = $cursor->settled($ctx, $offset);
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

1;
