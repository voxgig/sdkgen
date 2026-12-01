# ProjectName SDK binary feature
#
# Moves an entity's bytes through its binary handle: ranges, conditional
# requests, verified downloads into memory or a plugin's sink, uploads from
# any source, progress and cancellation. Each call is one run of the
# entity's own operation. The plugins (stream, fs, digest) are read from the
# config's plugin table, never required here, so a trimmed one leaves nothing
# behind.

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
require(Cwd::abs_path("$__dir/../utility/binary_source.pm"));
require(Cwd::abs_path("$__dir/../utility/media.pm"));

package ProjectNameBinaryFeature;

our @ISA = ('ProjectNameBaseFeature');

my $PROGRESS_INTERVAL = 0.1;

my @DIGESTS = ('sha-512', 'sha-256');

# The transfers this feature made, and the last transfer's info per entity
# and slot, keyed by the object so neither keeps it alive.
Hash::Util::FieldHash::fieldhash(my %MINE);
Hash::Util::FieldHash::fieldhash(my %INFO);

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.1.0';
  $self->{name} = 'binary';
  $self->{active} = 0;
  $self->{options} = {};
  $self->{plugins} = {};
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

# A source constructor of an active plugin, for the client's `binary`.
sub source {
  my ($self, $kind) = @_;
  my $plugin = 'stream' eq $kind ? $self->{plugins}{stream}
    : 'path' eq $kind ? $self->{plugins}{fs} : undef;
  return $plugin ? $plugin->{source} : undef;
}

sub info {
  my ($self, $entity, $slot) = @_;
  my $info = $INFO{$entity} ? $INFO{$entity}{$slot} : undef;
  return defined $info ? Voxgig::Struct::clone($info) : undef;
}

sub _option_off {
  my ($self, $name) = @_;
  return ProjectNameHelpers::is_false($self->{options}{$name}) ? 1 : 0;
}

# A plain operation that moves bytes is held to the switches too; a transfer
# of this feature's also gets its headers.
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

  if ('read' eq $transfer->{direction}) {
    $set->('range', _range_header($transfer->{range})) if defined $transfer->{range};
    $set->('accept-encoding', 'identity') unless $self->_option_off('identity');
  }
  elsif (defined $transfer->{reprDigest}) {
    $set->('repr-digest', $transfer->{reprDigest});
  }
  $set->('if-match', $transfer->{ifMatch}) if defined $transfer->{ifMatch};
  $set->('if-none-match', $transfer->{ifNoneMatch}) if defined $transfer->{ifNoneMatch};
  return;
}

# What an upload's answer says of the stored version.
sub PreDone {
  my ($self, $ctx) = @_;
  my $transfer = $ctx->{transfer};
  return unless ref $transfer eq 'HASH' && $MINE{$transfer} && 'write' eq $transfer->{direction};
  my $result = $ctx->{result};
  my $info = { status => ($result ? $result->{status} : undef), size => $transfer->{count} };
  my $etag = ProjectNameUtilities::header_value($result ? $result->{headers} : undef, 'etag');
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

sub stream {
  my ($self, $call, $opts, $ctrl) = @_;
  my $plugin = $self->_plugin($call, 'stream', 'stream()');
  my $transfer = $self->_read($call, $opts, $ctrl, undef, 'defer');
  $self->_record($call, $transfer);
  return $plugin->{readable}->($transfer->{chunks}, $transfer);
}

sub pipe {
  my ($self, $call, $sink, $opts, $ctrl) = @_;
  my $plugin = $self->_plugin($call, 'stream', 'pipe()');
  my $target = $plugin->{sink}->($call->{entity}{_entctx}, $sink);
  $self->_read($call, $opts, $ctrl, sub { $target }, 'sink');
  return $call->{entity};
}

sub save {
  my ($self, $call, $path, $opts, $ctrl) = @_;
  my $plugin = $self->_plugin($call, 'fs', 'save()');
  $self->_allowed($call);
  my $file = $plugin->{target}->($call->{entity}{_entctx}, $path, $opts);
  $self->_read($call, $opts, $ctrl, sub { $plugin->{sink}->($_[0], $file, $opts) }, 'sink');
  return $call->{entity};
}

sub saveInto {
  my ($self, $call, $dir, $opts, $ctrl) = @_;
  my $plugin = $self->_plugin($call, 'fs', 'saveInto()');
  $self->_allowed($call);
  my $into = $plugin->{directory}->($call->{entity}{_entctx}, $dir);
  $self->_read($call, $opts, $ctrl, sub {
    my ($ctx, $transfer) = @_;
    my $name = $transfer->{info}{name} // safe_name(ref $opts eq 'HASH' ? $opts->{name} : undef);
    die $ctx->make_error('binary_path_refused', 'The server gave no usable file name, and '
      . 'saveInto() was given none in its name option.') unless defined $name;
    my $file = $plugin->{target}->($ctx, $plugin->{inside}->($ctx, $into, $name), $opts);
    return $plugin->{sink}->($ctx, $file, $opts);
  }, 'sink');
  return $call->{entity};
}

sub put {
  my ($self, $call, $source, $opts, $ctrl) = @_;
  $self->_allowed($call);
  my $transfer = $self->_transfer($call, $opts, $ctrl);
  $transfer->{total} = ProjectNameUtilities::is_source($source) ? $source->size
    : defined $source && !ref $source ? length(ProjectNameBinary::to_bytes($source)) : undef;

  if (ref $opts eq 'HASH' && defined $opts->{digest}) {
    $transfer->{reprDigest} = $self->_upload_digest($call, $source, $opts->{digest});
  }

  my $op = $call->{op};
  $call->{entity}->$op({ %{ $call->{select} }, $ProjectNameUtilities::RAW_BODY => $source },
    { %{ $ctrl || {} }, transfer => $transfer });

  if (0 == $transfer->{attempt}) {
    $transfer->{attempt} = 1;
    $transfer->{count} = $transfer->{total} // 0;
  }
  $self->_finish($call, $transfer);
  return $call->{entity};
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
  my ($self, $call, $name, $what) = @_;
  my $plugin = $self->{plugins}{$name};
  die $call->{entity}{_entctx}->make_error('binary_feature_inactive', "$what needs the binary "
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
  $transfer->{tick} = sub {
    my ($final) = @_;
    my $now = Time::HiRes::time();
    return unless $held && ref $progress eq 'CODE' && ($final || $PROGRESS_INTERVAL <= $now - $last);
    $last = $now;
    # A callback that dies is the caller's own; cancelling is the signal's job.
    eval { $progress->({
      slot => $held->{slot}, direction => $held->{direction},
      count => $held->{count}, total => $held->{total},
      attempt => $held->{attempt}, restarted => (1 < $held->{attempt} ? 1 : 0),
    }) };
    return;
  };
  $MINE{$transfer} = 1;
  return $transfer;
}

sub _read {
  my ($self, $call, $opts, $ctrl, $sink, $mode) = @_;
  $self->_allowed($call);
  my $range = ref $opts eq 'HASH' ? $opts->{range} : undef;
  die $call->{entity}{_entctx}->make_error('binary_range_invalid', 'A range is { start, length } '
    . 'or { last }, in whole bytes, with length and last at least 1.')
    if defined $range && !_valid_range($range);
  my $transfer = $self->_transfer($call, $opts, $ctrl);
  $transfer->{range} = { %$range } if defined $range;
  $transfer->{acceptWhole} = ref $opts eq 'HASH' && ProjectNameHelpers::is_true($opts->{acceptWhole})
    ? 1 : 0;
  my $signal = ref $ctrl eq 'HASH' && ref $ctrl->{signal} eq 'CODE' ? $ctrl->{signal} : undef;
  my $held = $transfer;
  Scalar::Util::weaken($held);
  $transfer->{receive} = sub {
    my ($ctx, $response) = @_;
    return $self->_receive($ctx, $response, $held, $sink, $mode, $signal);
  };

  my $op = $call->{op};
  $call->{entity}->$op($call->{select}, { %{ $ctrl || {} }, transfer => $transfer });

  $self->_finish($call, $transfer) unless 'defer' eq $mode;
  return $transfer;
}

sub _finish {
  my ($self, $call, $transfer) = @_;
  $transfer->{tick}->(1);
  $self->_record($call, $transfer);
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

  my $chunks = $self->_verified($ctx, $response, $transfer, $expect, $signal);
  if ('defer' eq $mode || !$sink) {
    $transfer->{chunks} = $chunks;
    return;
  }

  my $out = eval { $sink->($ctx, $transfer) };
  if (my $err = $@) {
    _cancel_body($response);
    die $err;
  }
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

  my $encoding = _essence($hv->('content-encoding'));
  my $encoded = '' ne $encoding && 'identity' ne $encoding;
  die $ctx->make_error('binary_type_unexpected', "The server answered a file compressed "
    . "(content-encoding $encoding), which a file transfer never decodes.")
    if $encoded && !$self->_option_off('identity');

  my $type = _essence($hv->('content-type'));
  die $ctx->make_error('binary_type_unexpected', 'The server answered '
    . ('' eq $type ? 'no media type' : $type) . ' where the operation declares '
    . _essence(ProjectNameHelpers::gpath($ctx->{point}, 'response.media')) . '.')
    unless _declared_type($ctx->{point}, $type);
  $info->{type} = $type;

  my $etag = $hv->('etag');
  $info->{etag} = $etag if length $etag;
  my $name = disposition_name($hv->('content-disposition'));
  $info->{name} = $name if defined $name;

  my $cl = $hv->('content-length');
  $cl =~ s/^\s+|\s+$//g;
  my $declared = $cl =~ /\A\d+\z/ && !$encoded ? 0 + $cl : undef;
  my $length = $declared;
  my $range = $transfer->{range};

  if (206 == $status) {
    my $cr = $hv->('content-range');
    $cr =~ s/^\s+|\s+$//g;
    my ($first, $lastbyte, $total) = $cr =~ /\Abytes\s+(\d+)-(\d+)\/(\d+|\*)\z/i;
    $total = undef if defined $total && '*' eq $total;
    my $asked = 0;
    if (defined $range && defined $first) {
      if (defined $range->{last}) {
        $asked = defined $total
          ? ($lastbyte == $total - 1 && $lastbyte - $first + 1 == _min($range->{last}, $total))
          : ($lastbyte - $first + 1 <= $range->{last});
      }
      else {
        my $want = $range->{start} + $range->{length} - 1;
        $asked = $first == $range->{start} && $first <= $lastbyte
          && ($lastbyte == $want || (defined $total && $lastbyte == $total - 1 && $lastbyte < $want));
      }
    }
    unless ($asked) {
      die $ctx->make_error('binary_truncated', !defined $range
        ? 'The server answered part of a file where the whole was asked for.'
        : 'The server answered a range other than the one asked for ('
          . substr(_range_header($range), 6) . ').');
    }
    $length = $lastbyte - $first + 1;
    $info->{range} = { start => 0 + $first, end => 0 + $lastbyte,
      (defined $total ? (total => 0 + $total) : ()) };
    $info->{size} = 0 + $total if defined $total;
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
  my $max = ProjectNameUtilities->can('max_buffer') ? ProjectNameUtilities::max_buffer($ctx)
    : ProjectNameHelpers::gp($ctx->{options}, 'maxBuffer') // 16777216;
  die $ctx->make_error('binary_too_large', "response: body of $length bytes exceeds maxBuffer "
    . "($max bytes)") if $memory && defined $length && $length > $max;

  my $offered = 206 == $status ? undef : $hv->('repr-digest');
  my $digest = offered_digest($hv->('content-digest'))
    // (defined $offered ? offered_digest($offered) : undef);
  my $require = ProjectNameHelpers::is_true($self->{options}{requireDigest});
  die $ctx->make_error('binary_digest_required', 'The server offered no SHA-256 or SHA-512 '
    . 'digest, and this SDK requires one (option requireDigest).') if !$digest && $require;
  if ($digest) {
    die $ctx->make_error('binary_feature_inactive', 'A digest cannot be verified without the '
      . "binary feature's digest plugin, which this SDK does not have active.")
      if !$self->{plugins}{digest} && $require;
    $info->{digest} = { algorithm => $digest->{algorithm}, verified => Voxgig::Struct::JFALSE() };
  }

  my $maxbytes = $self->{options}{maxBytes};
  return {
    length => $length,
    cap => ($memory ? $max : !defined $length ? (defined $maxbytes ? 0 + $maxbytes : 1073741824)
      : undef),
    capname => ($memory ? 'maxBuffer' : 'maxBytes'),
    digest => ($self->{plugins}{digest} ? $digest : undef),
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

  return sub {
    return undef if $done;
    if ($signal && $signal->()) {
      $done = 1;
      _cancel_body($response);
      die $ctx->make_error('request_aborted', 'request aborted');
    }
    my $chunk = $next->();
    if (defined $chunk) {
      $chunk = ProjectNameBinary::to_bytes($chunk);
      $held->{count} += length $chunk;
      if (defined $expect->{length} && $expect->{length} < $held->{count}) {
        $done = 1;
        die $ctx->make_error('binary_truncated', "The server sent more than the "
          . "$expect->{length} bytes it declared.");
      }
      if (defined $expect->{cap} && $expect->{cap} < $held->{count}) {
        $done = 1;
        die $ctx->make_error('binary_too_large', "response: body is longer than "
          . "$expect->{capname} ($expect->{cap} bytes)");
      }
      $hasher->{update}->($chunk) if $hasher;
      $held->{tick}->();
      return $chunk;
    }

    $done = 1;
    if (defined $expect->{length} && $held->{count} != $expect->{length}) {
      die $ctx->make_error('binary_truncated', "The server sent $held->{count} of the "
        . "$expect->{length} bytes it declared.");
    }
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
  my $plugin = $self->_plugin($call, 'digest', 'put() with a digest');
  my $ctx = $call->{entity}{_entctx};
  die $ctx->make_error('binary_source_refused', 'A digest is sha-256 or sha-512.')
    unless grep { defined $algorithm && $_ eq $algorithm } @DIGESTS;
  my $src = ProjectNameUtilities::is_source($source) ? $source
    : defined $source && !ref $source ? ProjectNameBinarySource->new($source) : undef;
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

sub _essence {
  my ($type) = @_;
  my ($e) = split /;/, (defined $type ? "$type" : '');
  $e = defined $e ? lc $e : '';
  $e =~ s/^\s+|\s+$//g;
  return $e;
}

# A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
sub _declared_type {
  my ($point, $answered) = @_;
  return 0 if '' eq $answered;
  my $res = ProjectNameHelpers::gp($point, 'response');
  my $alts = ProjectNameHelpers::gp($res, 'alternatives');
  my @declared = grep { '' ne $_ } map { _essence($_) } (ProjectNameHelpers::gp($res, 'media'),
    map { ProjectNameHelpers::gp($_, 'media') } (ref $alts eq 'ARRAY' ? @$alts : ()));
  for my $media (@declared) {
    return 1 if $media eq $answered || '*/*' eq $media
      || ($media =~ m{/\*\z} && index($answered, substr($media, 0, -1)) == 0);
  }
  return 0;
}

sub _range_header {
  my ($range) = @_;
  return defined $range->{last} ? "bytes=-$range->{last}"
    : "bytes=$range->{start}-" . ($range->{start} + $range->{length} - 1);
}

sub _whole {
  my ($n, $min) = @_;
  return defined $n && !ref $n && "$n" =~ /\A\d+\z/ && $min <= $n ? 1 : 0;
}

sub _valid_range {
  my ($range) = @_;
  return 0 unless ref $range eq 'HASH';
  return 1 if _whole($range->{last}, 1) && !defined $range->{start} && !defined $range->{length};
  return 1 if _whole($range->{start}, 0) && _whole($range->{length}, 1) && !defined $range->{last};
  return 0;
}

# The name a server gives a file, made safe to join to a directory: its base
# name, without control or reserved characters, never `.` or `..`.
sub safe_name {
  my ($name) = @_;
  return undef unless defined $name && !ref $name;
  my ($base) = "$name" =~ m{([^/\\]*)\z};
  $base //= '';
  $base =~ s/[\x00-\x1f\x7f:*?"<>|]//g;
  $base =~ s/[. ]+\z//;
  (my $bare = $base) =~ s/\.//g;
  $bare =~ s/^\s+|\s+$//g;
  return undef if '' eq $bare;
  $base = "_$base" if $base =~ /\A(?:con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|\z)/i;
  chop $base while 255 < length(Encode::encode('UTF-8', $base));
  return $base;
}

# RFC 6266: an extended `filename*` wins over a plain `filename`.
sub disposition_name {
  my ($header) = @_;
  return undef unless defined $header && length $header;
  if ($header =~ /filename\*\s*=\s*[^']*'[^']*'([^;]*)/i) {
    (my $raw = $1) =~ s/^\s+|\s+$//g;
    $raw =~ s/%([0-9A-Fa-f]{2})/chr(hex $1)/ge;
    my $text = eval { Encode::decode('UTF-8', $raw, Encode::FB_CROAK()) };
    return safe_name($text) if defined $text;
  }
  if ($header =~ /filename\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;]*))/i) {
    my $plain = defined $1 ? $1 : $2;
    if (defined $1) {
      $plain =~ s/\\(.)/$1/g;
    }
    else {
      $plain =~ s/^\s+|\s+$//g;
    }
    return safe_name($plain);
  }
  return undef;
}

# Digest fields: the strongest SHA-2 digest offered, if any.
sub offered_digest {
  my ($header) = @_;
  return undef unless defined $header && length $header;
  my %found;
  for my $item (split /,/, $header) {
    $found{ lc $1 } = $2 if $item =~ /\A\s*([a-z0-9-]+)\s*=\s*:([A-Za-z0-9+\/=]*):\s*\z/i;
  }
  for my $algorithm (@DIGESTS) {
    return { algorithm => $algorithm, value => $found{$algorithm} } if defined $found{$algorithm};
  }
  return undef;
}

1;
