# ProjectName SDK binary feature
#
# Moves an entity's bytes through its binary handle: ranges, conditional
# requests, verified downloads into memory or a plugin's sink, uploads from
# any source, progress and cancellation. Each call is one run of the
# entity's own operation. The plugins (stream, fs, digest, resume, the
# session dialects) are read from the config's plugin table, never required
# here, so a trimmed one leaves nothing behind. An upload session's driver is
# the feature's own.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();
use Time::HiRes ();
use Hash::Util::FieldHash ();
use Encode ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));
require(Cwd::abs_path("$__dir/../utility/binary.pm"));
require(Cwd::abs_path("$__dir/../utility/media.pm"));
require(Cwd::abs_path("$__dir/../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../utility/option.pm"));
require(Cwd::abs_path("$__dir/binary/binary_session.pm"));

package ProjectNameBinaryFeature;

our @ISA = ('ProjectNameBaseFeature');

my $PROGRESS_INTERVAL = 0.1;

my @DIGESTS = ('sha-512', 'sha-256');

my $DIGEST_VALUE = qr{\A:(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=|[A-Za-z0-9+/]{4}):\z};

my $MAX_BUFFER = 16777216;
my $MAX_BYTES = 1073741824;

my $ATTEMPTS = 5;

# The transfers this feature made, and the last transfer's info per entity
# and slot, keyed by the object so neither keeps it alive.
Hash::Util::FieldHash::fieldhash(my %MINE);
Hash::Util::FieldHash::fieldhash(my %INFO);
# By slot, its token's holder and what of it is that slot's own. Each slot that
# keeps the same upload session shares one holder: what ends the session empties
# it.
Hash::Util::FieldHash::fieldhash(my %TOKENS);

# What the resume plugin's loop needs of this module.
my $RESUME_ENV = {
  body_chunks => \&_body_chunks,
  cancel_body => \&_cancel_body,
  offered_digest => \&offered_digest,
  header_value => \&ProjectNameUtilities::header_value,
};

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.1.0';
  $self->{name} = 'binary';
  $self->{active} = 0;
  $self->{options} = {};
  $self->{plugins} = {};
  # Each holder by its session's URL, weakly: it goes when no slot has it any more.
  $self->{open} = {};
  $self->{sessions} = ProjectNameBinarySessions->new($self);
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{options} = Voxgig::Struct::ismap($options) ? $options : {};
  $self->{active} = ProjectNameHelpers::is_true($self->{options}{active}) ? 1 : 0;
  $self->{plugins} = {};
  my $plugins = ProjectNameConfig->can('feature_plugins')
    ? ProjectNameConfig::feature_plugins($self->{name}) : [];
  for my $plugin (@$plugins) {
    $self->{plugins}{ $plugin->{name} } = $plugin if ref $plugin eq 'HASH';
  }
  $ctx->{client}{_binary} = $self if $self->{active} && ref $ctx->{client};
  return;
}

sub plugins { [ sort keys %{ $_[0]->{plugins} } ] }

my %SOURCES = (stream => 'stream', path => 'fs', link => 'indirect', abort => 'indirect');

# What an active plugin adds to the client's `binary`.
sub source {
  my ($self, $kind) = @_;
  my $plugin = $self->{plugins}{ $SOURCES{$kind} // '' };
  return $plugin ? $plugin->{'abort' eq $kind ? 'abort' : 'source'} : undef;
}

# How an upload session at a link is spoken, where this SDK has its dialect.
sub _spoken {
  my ($self, $dialect) = @_;
  my $plugin = $self->{plugins}{ $ProjectNameBinarySession::PLUGIN{ $dialect // '' } // '' };
  return $plugin ? $plugin->{link} : undef;
}

# An upload session entity's driver: send(), token() and resume().
sub session {
  my ($self, $entity, $sdef) = @_;
  return $self->{sessions}->driver($entity, $sdef);
}

# A transfer record of this feature's, for a session or one of its requests.
sub _session_transfer {
  my ($self, $ctrl) = @_;
  return $self->_transfer({ slot => '', direction => 'write' }, undef, $ctrl);
}

sub info {
  my ($self, $entity, $slot) = @_;
  my $info = $INFO{$entity} ? $INFO{$entity}{$slot} : undef;
  return defined $info ? Voxgig::Struct::clone($info) : undef;
}

sub token {
  my ($self, $entity, $slot) = @_;
  my $found = $TOKENS{$entity} ? $TOKENS{$entity}{$slot} : undef;
  return undef unless $found && defined $found->{kept}{token};
  my $token = { %{ $found->{kept}{token} }, %{ $found->{own} } };
  return Voxgig::Struct::clone({ map { ($_ => $token->{$_}) } grep { defined $token->{$_} } keys %$token });
}

# The slot's last kept partial, a convenience: the call that kept it also
# has it on its error.
sub _keep_token {
  my ($self, $entity, $slot, $token, $kept, $own) = @_;
  $kept //= {};
  $kept->{token} = $token;
  ($TOKENS{$entity} //= {})->{$slot} = { kept => $kept, own => $own // {} };
  return;
}

# An upload session's token, which its URL alone finds again. One that is
# `begun`, so of bytes that this call has not sent, gives way to any that is
# there, which may hold their digest. A holder that no slot has any more is let
# go as the next session opens.
sub _keep_session {
  my ($self, $entity, $slot, $token, $begun) = @_;
  my ($open, $url) = ($self->{open}, $token->{url});
  my $kept = $open->{$url};
  if (!$kept) {
    delete $open->{$_} for grep { !defined $open->{$_} } keys %$open;
    $kept = $open->{$url} = {};
    Scalar::Util::weaken($open->{$url});
  }
  $self->_keep_token($entity, $slot, $begun && defined $kept->{token} ? $kept->{token} : $token, $kept,
    { slot => $slot, map { ($_ => $token->{$_}) } qw(entity match completes) });
  return;
}

sub _drop_session {
  my ($self, $url) = @_;
  my $kept = delete $self->{open}{$url};
  $kept->{token} = undef if $kept;
  return;
}

# A call forgets the slot's token only when it is that call's own partial.
sub _drop_token {
  my ($self, $entity, $slot, $part) = @_;
  my $slots = $TOKENS{$entity};
  my $token = $slots && $slots->{$slot} ? $slots->{$slot}{kept}{token} : undef;
  delete $slots->{$slot} if defined $token && defined $part && ($token->{part} // '') eq $part;
  return;
}

# Of a link the caller gave: nothing else could find its file again.
sub _url_of {
  my ($entity) = @_;
  return $entity->can('_url') ? $entity->_url : undef;
}

sub _option_off {
  my ($self, $name) = @_;
  return ProjectNameHelpers::is_false($self->{options}{$name}) ? 1 : 0;
}

# A plain operation that moves bytes is held to the switches too; a transfer
# of this feature's also gets its headers. By a link, those of the file are the
# leg's, and this request is only the one that asks for it.
sub PreRequest {
  my ($self, $ctx) = @_;
  my $transfer = $ctx->{transfer};
  my $way = _moves($ctx);
  if (defined $way && $self->_option_off($way)) {
    $ctx->{out}{request} = $self->_denied($ctx, $way);
    return;
  }

  return unless ref $transfer eq 'HASH' && $MINE{$transfer} && $ctx->{spec};

  my $headers = $ctx->{spec}{headers} //= {};
  my $set = sub {
    my ($name, $value) = @_;
    delete $headers->{$_} for grep { $name eq lc $_ } keys %$headers;
    $headers->{$name} = "$value";
  };

  my $session = $transfer->{session};
  my $own = ref $session eq 'HASH' && ref $session->{headers} eq 'HASH' ? $session->{headers} : {};
  $set->(lc $_, $own->{$_}) for sort keys %$own;

  if ('link' eq ($transfer->{via} // '')) {
    $transfer->{before}->($ctx);
  }
  elsif ('read' eq $transfer->{direction}) {
    my $asked = $self->_file_headers($transfer);
    $set->($_, $asked->{$_}) for sort keys %$asked;
  }
  elsif (defined $transfer->{reprDigest}) {
    $set->('repr-digest', $transfer->{reprDigest});
  }
  $set->('if-match', $transfer->{ifMatch}) if defined $transfer->{ifMatch};
  $set->('if-none-match', $transfer->{ifNoneMatch}) if defined $transfer->{ifNoneMatch};
  return;
}

# What a request for a file asks of it: a part, unchanged, uncoded.
sub _file_headers {
  my ($self, $transfer) = @_;
  return {
    (defined $transfer->{range} ? (range => _range_header($transfer->{range})) : ()),
    ($self->_option_off('identity') ? () : ('accept-encoding' => 'identity')),
    (defined $transfer->{ifRange} ? ('if-range' => $transfer->{ifRange}) : ()),
  };
}

sub PreDone {
  my ($self, $ctx) = @_;
  my $transfer = $ctx->{transfer};
  ProjectNameBinarySession::answer($transfer, $ctx->{result} ? $ctx->{result}{headers} : undef);
  $self->{sessions}->done($ctx);
  return unless ref $transfer eq 'HASH' && $MINE{$transfer} && 'write' eq $transfer->{direction}
    && 'link' ne ($transfer->{via} // '');
  _sent($transfer);
  $self->_stored($transfer, $ctx->{result});
  return;
}

# What an upload's answer says of the stored version.
sub _stored {
  my ($self, $transfer, $answer) = @_;
  my $info = { status => ($answer ? $answer->{status} : undef), size => $transfer->{count} };
  my $etag = ProjectNameUtilities::header_value($answer ? $answer->{headers} : undef, 'etag');
  $info->{etag} = $etag if length $etag;
  $transfer->{status} = $info->{status};
  $transfer->{info} = $info;
  return;
}

sub bytes {
  my ($self, $call, $opts, $ctrl) = @_;
  my $transfer = $self->_read($call, $opts, $ctrl, sub {
    my ($ctx, $into) = @_;
    my $out = '';
    return {
      write => sub { $out .= $_[0] },
      commit => sub { $into->{bytes} = $out },
      abort => sub { $out = '' },
    };
  }, 'memory');
  return defined $transfer->{bytes} ? $transfer->{bytes} : '';
}

# Where a slot's bytes move, as its link states it; none of them moves.
sub link {
  my ($self, $call, $opts, $ctrl) = @_;
  $self->_allowed($call);
  my $transfer = $self->_transfer($call, $opts, $ctrl);
  $self->{plugins}{indirect}{show}->($self, $call, $opts, $ctrl, $transfer);
  return $transfer->{stated};
}

sub stream {
  my ($self, $call, $opts, $ctrl) = @_;
  my $plugin = $self->_plugin($call->{entity}{_entctx}, 'stream', 'stream()');
  my $transfer = $self->_read($call, $opts, $ctrl, undef, 'defer');
  $self->_record($call, $transfer);
  # The chunks hold the call's context, which holds the transfer.
  return $plugin->{readable}->(delete $transfer->{chunks}, $transfer);
}

sub pipe {
  my ($self, $call, $sink, $opts, $ctrl) = @_;
  my $plugin = $self->_plugin($call->{entity}{_entctx}, 'stream', 'pipe()');
  my $target = $plugin->{sink}->($call->{entity}{_entctx}, $sink);
  $self->_read($call, $opts, $ctrl, sub { $target }, 'sink');
  return $call->{entity};
}

sub save {
  my ($self, $call, $path, $opts, $ctrl) = @_;
  my $plugin = $self->_plugin($call->{entity}{_entctx}, 'fs', 'save()');
  $self->_allowed($call);
  my $resume = $self->_resume_from($call, $opts);
  my $file = $plugin->{target}->($call->{entity}{_entctx}, $path, $opts);
  my $kept = $resume ? $plugin->{resumePart}->($call->{entity}{_entctx}, $file, $resume->{token})
    : undef;
  my $ok = eval {
    $self->_read($call, $resume ? $resume->{opts} : $opts, $ctrl,
      sub { $plugin->{sink}->($_[0], $file, $opts, $kept) }, 'sink',
      $resume ? { ifRange => $resume->{token}{etag}, resumeFrom => $resume->{token} } : undef);
    1;
  };
  my $err = $@;
  eval { $kept->{close}->() } if $kept;
  die $err unless $ok;
  return $call->{entity};
}

# A save asked to continue a kept partial: its token checked against this
# call, and the request it makes, from the offset, only if unchanged.
sub _resume_from {
  my ($self, $call, $opts) = @_;
  return undef unless ref $opts eq 'HASH' && defined $opts->{resume};
  my $entity = $call->{entity};
  my $plugin = $self->_plugin($entity->{_entctx}, 'resume', 'save() with a resume token');
  my $token = $plugin->{check}->($entity->{_entctx}, $opts->{resume}, {
    entity => $entity->get_name, match => $entity->match_get, slot => $call->{slot},
    url => _url_of($entity) });
  return {
    token => $token,
    opts => { %$opts, range => { start => $token->{offset}, length => $token->{size} - $token->{offset} },
      acceptWhole => Voxgig::Struct::JTRUE() },
  };
}

sub saveInto {
  my ($self, $call, $dir, $opts, $ctrl) = @_;
  my $plugin = $self->_plugin($call->{entity}{_entctx}, 'fs', 'saveInto()');
  $self->_allowed($call);
  die $call->{entity}{_entctx}->make_error('binary_resume_invalid', 'saveInto() takes no resume '
    . 'token: resume with save() and the path the partial belongs to.')
    if ref $opts eq 'HASH' && defined $opts->{resume};
  my $into = $plugin->{directory}->($call->{entity}{_entctx}, $dir);
  $self->_read($call, $opts, $ctrl, sub {
    my ($ctx, $transfer) = @_;
    my $given = $transfer->{info}{name};
    my $name = $given // safe_name(ref $opts eq 'HASH' ? $opts->{name} : undef);
    die $ctx->make_error('binary_path_refused', 'The server gave no usable file name, and '
      . 'saveInto() was given none in its name option.') unless defined $name;
    # overwrite is the caller's say over the caller's own name only.
    my $own = !defined $given ? $opts : { %{ ref $opts eq 'HASH' ? $opts : {} }, overwrite => 0 };
    my $file = eval { $plugin->{target}->($ctx, $plugin->{inside}->($ctx, $into, $name), $own) };
    if (my $err = $@) {
      die $ctx->make_error('binary_exists', "The server named the file \"$name\", and a file of "
        . 'that name exists: a name the server gives never replaces a file.')
        if defined $given && 'binary_exists' eq _code($err);
      die $err;
    }
    return $plugin->{sink}->($ctx, $file, $own);
  }, 'sink');
  return $call->{entity};
}

sub put {
  my ($self, $call, $source, $opts, $ctrl) = @_;
  $self->_allowed($call);
  my $transfer = $self->_transfer($call, $opts, $ctrl);
  if ($call->{filed}) {
    $self->{plugins}{indirect}{write}->($self, $call, $source, $opts, $ctrl, $transfer);
    $self->_finish($call, $transfer);
    return $call->{entity};
  }
  $transfer->{total} = ProjectNameUtilities::is_source($source) ? $source->size
    : defined $source && !ref $source ? length(ProjectNameBinary::to_bytes($source)) : undef;

  if (ref $opts eq 'HASH' && defined $opts->{digest}) {
    $transfer->{reprDigest} = $self->_upload_digest($call, $source, $opts->{digest});
  }

  my $op = $call->{op};
  $call->{entity}->$op({ %{ $call->{select} }, $ProjectNameUtilities::RAW_BODY => $source },
    { %{ $ctrl || {} }, transfer => $transfer });

  _sent($transfer);
  $self->_finish($call, $transfer);
  return $call->{entity};
}

# The API answers for a file that is still to be made with status 202 and a time
# to wait. A GET is then sent again, after `idle` at the latest, and in one call
# fewer times than `attempts`.
sub _ready {
  my ($self, $ctx, $transfer, $method, $ask) = @_;
  my $attempts = ProjectNameUtilities::numeric_option($self->{options}{attempts}, $ATTEMPTS, 1);
  while (1) {
    my ($response, $err) = $ask->();
    my $wait = !defined $err && ref $response eq 'HASH' && 202 == ($response->{status} // 0)
      && 'GET' eq uc($method // '')
      ? ProjectNameUtilities::retry_after_ms(
        ProjectNameUtilities::header_value($response->{headers}, 'retry-after'), ProjectNameHelpers::now_ms())
      : undef;
    my $waits = 1 + ($transfer->{waits} || 0);
    return ($response, $err) if !defined $wait || $attempts <= $waits;
    $transfer->{waits} = $waits;
    ProjectNameUtilities::cancel_body($response);
    eval { $self->_pause($ctx, $wait, $ctx->{ctrl}{signal}); 1 } or return (undef, $@);
  }
}

# Waits as long as an answer asks, after `idle` at the latest.
sub _pause {
  my ($self, $ctx, $wait, $signal) = @_;
  my (undef, $idle) = ProjectNameUtilities::transfer_limits($ctx);
  die $ctx->make_error('request_aborted', "request: aborted by the caller's signal")
    if ProjectNameHelpers::wait_ms(0 < $idle && $idle < $wait ? $idle : $wait, undef, { signal => $signal });
  return;
}

# An upload whose body went from memory counts its bytes as sent once the
# answer arrives, before anything records the count.
sub _sent {
  my ($transfer) = @_;
  if (0 == $transfer->{attempt}) {
    $transfer->{attempt} = 1;
    $transfer->{count} = $transfer->{total} // 0;
  }
  return;
}

sub _moves {
  my ($ctx) = @_;
  my $point = $ctx->{point};
  my $response = ProjectNameHelpers::gp($point, 'response');
  return 'read' if 'raw' eq (ProjectNameHelpers::gp($response, 'kind') // '')
    && ProjectNameHelpers::is_true(ProjectNameHelpers::gp($response, 'binary'))
    && defined $ctx->{transfer};
  my $body = ProjectNameHelpers::gp($point, 'body');
  return 'write' if ('raw' eq (ProjectNameHelpers::gp($body, 'kind') // '')
    && ProjectNameHelpers::is_true(ProjectNameHelpers::gp($body, 'binary')))
    || (ref $ctx->{sources} eq 'HASH' && %{ $ctx->{sources} });
  return undef;
}

sub _denied {
  my ($self, $ctx, $way) = @_;
  return $ctx->make_error('binary_denied', "This SDK's binary feature is set not to "
    . ('read' eq $way ? 'download' : 'upload') . " bytes (option $way: false).");
}

sub _allowed {
  my ($self, $call) = @_;
  die $self->_denied($call->{entity}{_entctx}, $call->{direction})
    if $self->_option_off($call->{direction});
  return;
}

sub _plugin {
  my ($self, $ctx, $name, $what) = @_;
  my $plugin = $self->{plugins}{$name};
  die $ctx->make_error('binary_feature_inactive', "$what needs the binary "
    . "feature's $name plugin, which this SDK does not have active.") unless $plugin;
  return $plugin;
}

sub _transfer {
  my ($self, $call, $opts, $ctrl) = @_;
  my $transfer = {
    slot => $call->{slot},
    direction => $call->{direction},
    count => 0,
    attempt => 0,
  };
  for my $key (qw(ifMatch ifNoneMatch)) {
    $transfer->{$key} = $opts->{$key}
      if ref $opts eq 'HASH' && defined $opts->{$key} && !ref $opts->{$key};
  }
  my $last = 0;
  my $progress = ref $ctrl eq 'HASH' ? $ctrl->{progress} : undef;
  # The record's own closures hold it weakly, so it is freed with its call.
  my $held = $transfer;
  Scalar::Util::weaken($held);
  $transfer->{ready} = sub { $self->_ready($_[0], $held, @_[1, 2]) } if 'read' eq $call->{direction};
  $transfer->{tick} = sub {
    my ($final) = @_;
    my $now = Time::HiRes::time();
    return unless $held && ref $progress eq 'CODE' && ($final || $PROGRESS_INTERVAL <= $now - $last);
    $last = $now;
    # A callback that dies is the caller's own; cancelling is the signal's job.
    eval { $progress->({
      slot => $held->{slot}, direction => $held->{direction},
      count => $held->{count}, total => $held->{total}, attempt => $held->{attempt},
      (defined $held->{part} ? (part => $held->{part}) : ()), restarted => (defined $held->{restarted}
        ? ($held->{restarted} ? 1 : 0) : 1 < $held->{attempt} ? 1 : 0),
    }) };
    return;
  };
  $MINE{$transfer} = 1;
  return $transfer;
}

sub _read {
  my ($self, $call, $opts, $ctrl, $sink, $mode, $resuming) = @_;
  $self->_allowed($call);
  my $range = ref $opts eq 'HASH' ? $opts->{range} : undef;
  die $call->{entity}{_entctx}->make_error('binary_range_invalid', 'A range is { start, length } '
    . 'or { last }, in whole bytes, with length and last at least 1.')
    if defined $range && !_valid_range($range);
  my $transfer = $self->_transfer($call, $opts, $ctrl);
  $transfer->{range} = { %$range } if defined $range;
  $transfer->{acceptWhole} = ref $opts eq 'HASH' && ProjectNameHelpers::is_true($opts->{acceptWhole})
    ? 1 : 0;
  $transfer->{keepPartial} = ref $opts eq 'HASH' && ProjectNameHelpers::is_true($opts->{keepPartial})
    ? 1 : 0;
  @$transfer{ keys %$resuming } = values %$resuming if $resuming;
  $transfer->{streamed} = 1 if 'defer' eq $mode;
  my $signal = ref $ctrl eq 'HASH' && ref $ctrl->{signal} eq 'CODE' ? $ctrl->{signal} : undef;
  my $held = $transfer;
  Scalar::Util::weaken($held);
  $transfer->{receive} = sub {
    my ($ctx, $response) = @_;
    return $self->_receive($ctx, $response, $held, $sink, $mode, $signal);
  };

  if ($call->{filed}) {
    $self->{plugins}{indirect}{read}->($self, $call, $opts, $ctrl, $transfer);
  }
  else {
    my $op = $call->{op};
    $call->{entity}->$op($call->{select}, { %{ $ctrl || {} }, transfer => $transfer });
  }

  $self->_finish($call, $transfer) unless 'defer' eq $mode;
  return $transfer;
}

sub _finish {
  my ($self, $call, $transfer) = @_;
  $self->_record($call, $transfer);
  $transfer->{tick}->(1);
  return;
}

sub _record {
  my ($self, $call, $transfer) = @_;
  return unless defined $transfer->{info};
  my $slots = $INFO{ $call->{entity} } //= {};
  $slots->{ $call->{slot} } = $transfer->{info};
  return;
}

sub _receive {
  my ($self, $ctx, $response, $transfer, $sink, $mode, $signal) = @_;
  my $expect = eval { $self->_expect($ctx, $response, $transfer, $mode) };
  if (my $err = $@) {
    _cancel_body($response);
    die $err;
  }

  if ('defer' eq $mode || !$sink) {
    $transfer->{chunks} = _reported($ctx, $self->_verified($ctx, $response, $transfer, $expect, $signal));
    $transfer->{release} = sub { _cancel_body($response) };
    return;
  }

  my $out = eval { $sink->($ctx, $transfer) };
  if (my $err = $@) {
    _cancel_body($response);
    die $err;
  }

  # A sink that can be kept is resumed through, where the plugin is.
  my $resume = $self->{plugins}{resume};
  return $resume->{receive}->($self, $RESUME_ENV, $ctx, $response, $transfer, $expect, $out)
    if $resume && ref $out->{keep} eq 'CODE';

  my $chunks = $self->_verified($ctx, $response, $transfer, $expect, $signal);
  my $ok = eval {
    while (defined(my $chunk = $chunks->())) {
      $out->{write}->($chunk);
    }
    $out->{commit}->();
    1;
  };
  unless ($ok) {
    my $err = $@;
    eval { $out->{abort}->() };
    _cancel_body($response);
    die $err;
  }
  return;
}

# The checks an answer must pass before a byte of it is taken, and what its
# body must then add up to.
sub _expect {
  my ($self, $ctx, $response, $transfer, $mode) = @_;
  my $headers = $response->{headers};
  my $hv = sub { ProjectNameUtilities::header_value($headers, $_[0]) };
  my $status = $response->{status};
  my $info = { status => $status };
  $transfer->{status} = $status;
  $transfer->{info} = $info;

  # Only a 200, or a 206 to a range, carries the file; any other answer is
  # its status's error, before a sink exists.
  die $ctx->make_error('request_status', "request: $status: " . ($response->{status_text} // ''))
    if 200 != $status && 206 != $status;

  my $type = ProjectNameUtilities::answered_file($ctx, $headers,
    !$self->_option_off('identity'), $transfer->{media});
  my $encoded = '' ne ProjectNameUtilities::content_coding($headers);
  $info->{type} = $type;

  my $etag = $hv->('etag');
  $info->{etag} = $etag if length $etag;
  my $name = disposition_name($hv->('content-disposition'));
  $info->{name} = $name if defined $name;

  my ($declared, $unfit) = $encoded ? (undef, 0)
    : ProjectNameUtilities::header_integer($headers, 'content-length');
  die $ctx->make_error('binary_too_large', 'response: body declares a length that does not fit '
    . 'a safe integer') if $unfit;
  my $length = $declared;
  my $range = $transfer->{range};

  if (206 == $status) {
    my $answered = ProjectNameUtilities::content_range($hv->('content-range'));
    unless (ProjectNameUtilities::range_answered($range, $answered)) {
      die $ctx->make_error('binary_resume_invalid', 'The resume token does not fit this '
        . 'download: the server answered a range other than the rest of the file.')
        if $transfer->{resumeFrom};
      die $ctx->make_error('binary_truncated', !defined $range
        ? 'The server answered part of a file where the whole was asked for.'
        : 'The server answered a range other than the one asked for ('
          . substr(_range_header($range), 6) . ').');
    }
    $length = $answered->{last} - $answered->{first} + 1;
    $info->{range} = { start => $answered->{first}, end => $answered->{last},
      (defined $answered->{total} ? (total => $answered->{total}) : ()) };
    $info->{size} = $answered->{total} if defined $answered->{total};
  }
  elsif (defined $range && !$transfer->{acceptWhole}) {
    die $ctx->make_error('binary_range_ignored', 'The server answered the whole file where a '
      . 'range was asked for; pass acceptWhole: true to take it.');
  }
  elsif (defined $declared) {
    $info->{size} = $declared;
  }

  $transfer->{total} = $length;

  my $memory = 'memory' eq $mode;
  my $bufferpath = $ProjectNameOption::OPTION{'limit.buffer'}{path};
  my $max = ProjectNameUtilities->can('max_buffer') ? ProjectNameUtilities::max_buffer($ctx)
    : ProjectNameUtilities::numeric_option(
      ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'limit.buffer'}), $MAX_BUFFER);
  die $ctx->make_error('binary_too_large', "response: body of $length bytes exceeds $bufferpath "
    . "($max bytes)") if $memory && defined $length && $length > $max;

  # Of the whole file: what its link states, and a Repr-Digest.
  my $whole = 200 == $status;
  my $named = ($whole ? $transfer->{digest} : undef) // offered_digest($hv->('content-digest'))
    // ($whole ? offered_digest($hv->('repr-digest')) : undef);
  # Both digest fields cover the coded bytes (RFC 9530), and a coded answer
  # reaches the SDK decoded: neither can be compared.
  my $digest = $encoded ? undef : $named;
  die $ctx->make_error('binary_digest_mismatch', "The server's $digest->{algorithm} digest is not a "
    . 'base64 value.') if $digest && $digest->{invalid};
  my $require = ProjectNameHelpers::is_true($self->{options}{requireDigest});
  # A resume's partial answer: the plugin asks for a digest of the whole file.
  my $resuming = 206 == $status && $transfer->{resumeFrom};
  my $requirepath = ProjectNameOption::feature_path('binary', 'requireDigest');
  die $ctx->make_error('binary_digest_required', $encoded ? 'The server answered a coded file, '
    . "whose digest cannot be verified, and this SDK requires one (option $requirepath)."
    : 'The server offered no SHA-256 or SHA-512 digest, and this SDK requires one '
    . "(option $requirepath).") if !$digest && $require && !$resuming;
  $info->{digest} = { algorithm => $named->{algorithm}, verified => Voxgig::Struct::JFALSE(),
    reason => 'coded' } if $encoded && $named && !$named->{invalid};
  if ($digest) {
    die $ctx->make_error('binary_feature_inactive', 'A digest cannot be verified without the '
      . "binary feature's digest plugin, which this SDK does not have active.")
      if !$self->{plugins}{digest} && $require;
    $info->{digest} = { algorithm => $digest->{algorithm}, verified => Voxgig::Struct::JFALSE() };
  }

  return {
    length => $length,
    cap => ($memory ? $max : !defined $length
      ? ProjectNameUtilities::numeric_option($self->{options}{maxBytes}, $MAX_BYTES) : undef),
    capname => ($memory ? $bufferpath : ProjectNameOption::feature_path('binary', 'maxBytes')),
    digest => ($self->{plugins}{digest} ? $digest : undef),
    coded => ($encoded ? 1 : 0),
  };
}

# The body's chunks, counted and hashed as they pass: a reader whose last
# read fails when the count or the digest is not what the answer declared.
sub _verified {
  my ($self, $ctx, $response, $transfer, $expect, $signal) = @_;
  my $hasher = $expect->{digest}
    ? $self->{plugins}{digest}{hasher}->($expect->{digest}{algorithm}) : undef;
  $transfer->{attempt} += 1;
  $transfer->{count} = 0;
  my $next = _body_chunks($response);
  my $done = 0;
  my $held = $transfer;
  Scalar::Util::weaken($held);
  $transfer = undef;
  my $fail = sub {
    my ($err) = @_;
    $done = 1;
    _cancel_body($response);
    die $err;
  };

  return sub {
    return undef if $done;
    $fail->($ctx->make_error('request_aborted', 'request aborted')) if $signal && $signal->();
    my $chunk = eval { $next->() };
    if (my $err = $@) {
      $fail->($signal && $signal->() ? $ctx->make_error('request_aborted', 'request aborted')
        : ProjectNameUtilities::body_failure($ctx, $err, $held->{count}, $expect->{length}));
    }
    if (defined $chunk) {
      $chunk = ProjectNameBinary::to_bytes($chunk);
      $held->{count} += length $chunk;
      my $more = ProjectNameUtilities::length_failure($ctx, $held->{count}, $expect->{length}, 0);
      $fail->($more) if $more;
      $fail->($ctx->make_error('binary_too_large', "response: body is longer than "
        . "$expect->{capname} ($expect->{cap} bytes)"))
        if defined $expect->{cap} && $expect->{cap} < $held->{count};
      $hasher->{update}->($chunk) if $hasher;
      $held->{tick}->();
      return $chunk;
    }

    $done = 1;
    my $short = ProjectNameUtilities::length_failure($ctx, $held->{count}, $expect->{length}, 1);
    die $short if $short;
    if ($hasher) {
      die $ctx->make_error('binary_digest_mismatch', 'The file does not match its '
        . "$expect->{digest}{algorithm} digest.")
        if $hasher->{digest}->() ne $expect->{digest}{value};
      $held->{info}{digest}{verified} = Voxgig::Struct::JTRUE();
    }
    return undef;
  };
}

sub _upload_digest {
  my ($self, $call, $source, $algorithm) = @_;
  my $ctx = $call->{entity}{_entctx};
  my $plugin = $self->_plugin($ctx, 'digest', 'put() with a digest');
  die $ctx->make_error('binary_source_refused', 'A digest is sha-256 or sha-512.')
    unless grep { defined $algorithm && $_ eq $algorithm } @DIGESTS;
  my $src = ProjectNameUtilities::as_source($source);
  die $ctx->make_error('binary_source_refused', 'A digest is sent only for a source that can '
    . 'be read twice: bytes or a file.') unless $src && $src->replayable;
  my $hasher = $plugin->{hasher}->($algorithm);
  my $reader = $src->open($ctx);
  while (defined(my $chunk = $reader->())) {
    $hasher->{update}->($chunk);
  }
  return "$algorithm=:" . $hasher->{digest}->() . ':';
}


# Every chunk of a response body: from its reader where it has one, else the
# whole body as one chunk.
sub _body_chunks {
  my ($response) = @_;
  return $response->{stream} if ref $response->{stream} eq 'CODE';
  my $body = $response->{body};
  return sub { my $out = $body; $body = undef; return $out };
}

sub _cancel_body {
  my ($response) = @_;
  eval { $response->{cancel}->() if ref $response->{cancel} eq 'CODE'; 1 };
  return;
}

sub _min { $_[0] < $_[1] ? $_[0] : $_[1] }

sub _code {
  my ($err) = @_;
  return Scalar::Util::blessed($err) && $err->can('code') ? ($err->code // '') : '';
}

# A stream()'s chunks: a coded error thrown while the caller reads gets the
# SDK's prefix, once, as one raised in the operation does. No hook runs.
sub _reported {
  my ($ctx, $chunks) = @_;
  my $op = ref $ctx->{op} ? $ctx->{op}{name} : undef;
  $op = 'unknown operation' if !defined $op || '' eq $op;
  my $prefix = "ProjectNameSDK: $op: ";
  return sub {
    my $chunk = eval { $chunks->() };
    if (my $err = $@) {
      $err->{msg} = $prefix . $err->{msg}
        if Scalar::Util::blessed($err) && $err->isa('ProjectNameError')
          && 0 != index($err->{msg} // '', $prefix);
      die $err;
    }
    return $chunk;
  };
}

sub _range_header {
  my ($range) = @_;
  return defined $range->{last} ? "bytes=-$range->{last}"
    : "bytes=$range->{start}-" . ($range->{start} + $range->{length} - 1);
}

sub _whole {
  my ($n, $min) = @_;
  return ProjectNameUtilities::safe_digits($n) && $min <= $n ? 1 : 0;
}

# Whole numbers, and an end within 2^53 - 1.
sub _valid_range {
  my ($range) = @_;
  return 0 unless ref $range eq 'HASH';
  return 1 if _whole($range->{last}, 1) && !defined $range->{start} && !defined $range->{length};
  return 1 if _whole($range->{start}, 0) && _whole($range->{length}, 1) && !defined $range->{last}
    && $range->{start} <= $ProjectNameUtilities::MAX_SAFE - $range->{length} + 1;
  return 0;
}

# Controls (C0, C1), line and paragraph separators, format characters (the
# bidirectional and zero-width ones among them), and the characters a file
# system reserves.
my $UNSAFE_NAME = qr/[\x{0}-\x{1f}\x{7f}-\x{9f}\x{2028}\x{2029}\p{Cf}:*?"<>|]/;

# The name a server gives a file, made safe to join to a directory: its base
# name, without control or reserved characters, never a dotfile, `.` or `..`.
sub safe_name {
  my ($name) = @_;
  return undef unless defined $name && !ref $name;
  my $base = "$name";
  utf8::upgrade($base);
  ($base) = $base =~ m{([^/\\]*)\z};
  $base //= '';
  $base =~ s/$UNSAFE_NAME//g;
  $base =~ s/\A\.+//;
  $base =~ s/[. ]+\z//;
  (my $bare = $base) =~ s/[\s.]//g;
  return undef if '' eq $bare;
  $base = "_$base" if $base =~ /\A(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)/i;
  return ProjectNameBinary::cut_utf8($base, 255);
}

# The parameters after a Content-Disposition type, by lowercased name: each
# value a token or a quoted string, so a quoted value never holds a parameter.
# The first of a repeated name counts.
sub disposition_params {
  my ($header) = @_;
  my %params;
  my $at = index($header, ';');
  while (0 <= $at) {
    my $eq = index($header, '=', $at + 1);
    my $semi = index($header, ';', $at + 1);
    last if $eq < 0;
    if (0 <= $semi && $semi < $eq) {
      $at = $semi;
      next;
    }
    my $name = lc substr($header, $at + 1, $eq - $at - 1);
    $name =~ s/\A\s+|\s+\z//g;
    my $i = $eq + 1;
    $i++ while $i < length($header) && substr($header, $i, 1) =~ /[ \t]/;
    my $value = '';
    if ('"' eq substr($header, $i, 1)) {
      for ($i++; $i < length($header) && '"' ne substr($header, $i, 1); $i++) {
        $i++ if '\\' eq substr($header, $i, 1) && $i + 1 < length $header;
        $value .= substr($header, $i, 1);
      }
      $at = index($header, ';', $i);
    }
    else {
      $at = index($header, ';', $i);
      $value = substr($header, $i, $at < 0 ? length($header) - $i : $at - $i);
      $value =~ s/\A\s+|\s+\z//g;
    }
    $params{$name} //= $value;
  }
  return \%params;
}

# RFC 6266: an extended `filename*` wins over a plain `filename`; one that
# does not decode, as an escape or as UTF-8, is no name.
sub disposition_name {
  my ($header) = @_;
  return undef unless defined $header && length $header;
  my $params = disposition_params("$header");
  if (($params->{'filename*'} // '') =~ /\Autf-8'[^']*'(.*)\z/is) {
    my $raw = $1;
    if ($raw !~ /%(?![0-9A-Fa-f]{2})/) {
      $raw =~ s/%([0-9A-Fa-f]{2})/chr(hex $1)/ge;
      my $text = eval { Encode::decode('UTF-8', $raw, Encode::FB_CROAK()) };
      return safe_name($text) if defined $text;
    }
  }
  my $plain = $params->{filename};
  return undef unless defined $plain;
  my $text = eval { Encode::decode('UTF-8', "$plain", Encode::FB_CROAK()) };
  return safe_name($text // $plain);
}

# Digest fields: the strongest SHA-2 digest offered, if any. An offered
# SHA-2 value that is not `:<base64>:` fails closed, answered as invalid,
# never as no digest. The last of a repeated key counts.
sub offered_digest {
  my ($header) = @_;
  return undef unless defined $header && length $header;
  my %found;
  for my $item (split /,/, $header) {
    $found{ lc $1 } = $2 if $item =~ /\A\s*([a-z0-9-]+)\s*=\s*(.*?)\s*\z/i;
  }
  my @offered = grep { defined $found{$_} } @DIGESTS;
  my ($bad) = grep { $found{$_} !~ $DIGEST_VALUE } @offered;
  return { algorithm => $bad, value => '', invalid => 1 } if defined $bad;
  return undef unless @offered;
  return { algorithm => $offered[0], value => substr($found{ $offered[0] }, 1, -1) };
}

1;
