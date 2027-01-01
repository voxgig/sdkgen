# ProjectName SDK utility: binary sources

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/media.pm"));
require(Cwd::abs_path("$__dir/../core/context.pm"));
require(Cwd::abs_path("$__dir/plain.pm"));


# What every source answers: its size when known, whether it can be read
# again for another attempt, and a fresh reader of its content (`open`, or
# `open_at` from an offset): a coderef answering the next chunk of bytes,
# undef at the end, dying on a failure.
# A source serialised anywhere is described, never copied, and never names
# a path.
package ProjectNameBinarySourceBase;

sub _named {
  my ($self, $opts) = @_;
  $opts = {} unless ref $opts eq 'HASH';
  $self->{name} = $opts->{name} if defined $opts->{name} && !ref $opts->{name};
  $self->{type} = $opts->{type}
    if defined $opts->{type} && !ref $opts->{type} && '' ne $opts->{type};
  return $self;
}

sub kind { $_[0]->{kind} }
sub name { $_[0]->{name} }
sub type { $_[0]->{type} }
sub size { undef }
sub replayable { 0 }

# A source that is not replayable and has been read.
sub spent { 0 }

sub TO_JSON {
  my ($self) = @_;
  my $desc = { 'binary$' => $self->kind };
  my $size = $self->size;
  $desc->{size} = $size if defined $size;
  $desc->{type} = $self->{type} if defined $self->{type};
  return $desc;
}


# File content a caller hands the SDK, held as bytes. A character string is
# content, held as its UTF-8: nothing here reads a path.
package ProjectNameBinarySource;

our @ISA = ('ProjectNameBinarySourceBase');

sub new {
  my ($class, $data, $opts) = @_;
  my $self = bless {
    kind => 'bytes',
    data => ProjectNameBinary::to_bytes($data),
  }, $class;
  return $self->_named($opts);
}

sub data { $_[0]->{data} }
sub size { length $_[0]->{data} }
sub replayable { 1 }

sub open {
  my ($self, $ctx) = @_;
  return $self->open_at($ctx, 0);
}

sub open_at {
  my ($self, $ctx, $offset) = @_;
  my $data = substr($self->{data}, $offset // 0);
  return sub { my $out = $data; $data = undef; return $out };
}


# The source constructors, the file at a link, and the end of an upload session.
# `$client->binary->bytes($data, { name, type })` is in core; the others belong to
# a plugin of the binary feature, reached through the client while it is active.
# Called on the class, `bytes` alone works.
package ProjectNameBinary;

sub for_client {
  my ($class, $client) = @_;
  my $self = bless {}, $class;
  $self->{client} = $client;
  Scalar::Util::weaken($self->{client});
  return $self;
}

# (ProjectNameBinary|Str $self, Str|GlobRef $data, HashRef|undef $opts) -> ProjectNameBinarySource
sub bytes {
  my ($self, $data, $opts) = @_;
  return ProjectNameBinarySource->new($data, $opts);
}

sub stream {
  my ($self, @args) = @_;
  return $self->_make('stream plugin', 'stream', @args);
}

sub path {
  my ($self, @args) = @_;
  return $self->_make('fs plugin', 'path', @args);
}

# A file at a URL the caller holds, moved as a slot handle moves an entity's.
# The options are method, headers, type, digest, expires, and session, the kind
# of upload session that the URL opens.
# (Str $url, HashRef|undef $opts) -> ProjectNameBinaryHandle
sub link {
  my ($self, @args) = @_;
  return $self->_make('indirect plugin', 'link', @args);
}

# Ends the upload session that a slot's token names, with what it holds.
# (HashRef $token, HashRef|undef $ctrl) -> undef
sub abort {
  my ($self, @args) = @_;
  return $self->_make('indirect plugin', 'abort', @args);
}

sub _make {
  my ($self, $plugin, $kind, @args) = @_;
  my $client = ref $self ? $self->{client} : undef;
  my $feature = $client ? $client->{_binary} : undef;
  my $source = $feature ? $feature->source($kind) : undef;
  my $ctx = $client ? $client->get_root_ctx : ProjectNameContext->new({}, undef);
  die $ctx->make_error('binary_feature_inactive', "\$client->binary->$kind() needs the "
    . "binary feature's $plugin, which this SDK does not have active.")
    unless ref $source eq 'CODE';
  return $source->($ctx, @args);
}

# (Any $value) -> Str
sub to_bytes {
  my ($value) = @_;
  return '' unless defined $value;
  my $bytes = "$value";
  utf8::encode($bytes) if utf8::is_utf8($bytes);
  return $bytes;
}

# Text cut to at most `$max` bytes of UTF-8, before a lead byte: never inside
# a character.
# (Str $text, Int $max) -> Str
sub cut_utf8 {
  my ($text, $max) = @_;
  my $wide = utf8::is_utf8($text);
  my $bytes = $text;
  utf8::encode($bytes) if $wide;
  return $text if $max >= length $bytes;
  my $at = $max;
  $at-- while 0 < $at && 0x80 == (ord(substr($bytes, $at, 1)) & 0xC0);
  $bytes = substr($bytes, 0, $at);
  utf8::decode($bytes) if $wide;
  return $bytes;
}


# A body that streams from its sources, read part by part per attempt: only a
# source of the binary feature's plugins makes one. Parts are literal bytes
# and sources, in wire order.
package ProjectNameBodyPlan;

sub new {
  my ($class, $parts, $type) = @_;
  # `failure`: what a source threw while the transport read it, which the
  # transport reports as its own failure.
  return bless { parts => $parts, type => $type, failure => undef }, $class;
}

sub parts { $_[0]->{parts} }
sub type { $_[0]->{type} }
sub failure { $_[0]->{failure} }

sub size {
  my ($self) = @_;
  my $size = 0;
  for my $part (@{ $self->{parts} }) {
    my $n = ref $part ? $part->size : length $part;
    return undef unless defined $n;
    $size += $n;
  }
  return $size;
}

sub replayable {
  my ($self) = @_;
  return (grep { ref $_ && !$_->replayable } @{ $self->{parts} }) ? 0 : 1;
}

sub spent {
  my ($self) = @_;
  return (grep { ref $_ && $_->spent } @{ $self->{parts} }) ? 1 : 0;
}

# One attempt's body: the chunks of every part in turn. The bytes of its sources
# are counted into the transfer, not those of a form around them.
sub open {
  my ($self, $ctx) = @_;
  my @parts = @{ $self->{parts} };
  my $transfer = $ctx->{transfer};
  if (ref $transfer eq 'HASH') {
    $transfer->{attempt} = ($transfer->{attempt} || 0) + 1;
    $transfer->{count} = 0;
  }
  my $counted = sub {
    my ($chunk) = @_;
    if (ref $transfer eq 'HASH') {
      $transfer->{count} += length $chunk;
      $transfer->{tick}->() if ref $transfer->{tick} eq 'CODE';
    }
    return $chunk;
  };
  my $reader;
  my $next = sub {
    while (1) {
      if ($reader) {
        my $chunk = $reader->();
        return $counted->($chunk) if defined $chunk && length $chunk;
        next if defined $chunk;
        $reader = undef;
      }
      return undef unless @parts;
      my $part = shift @parts;
      if (ref $part) {
        $reader = $part->open($ctx);
      }
      elsif (length $part) {
        return $part;
      }
    }
  };
  return sub {
    my $chunk = eval { $next->() };
    if (my $err = $@) {
      $self->{failure} = $err;
      die $err;
    }
    return $chunk;
  };
}

# A request that declares no bytes is whole with its headers, so what its
# sources give is seen before they go.
sub check_empty {
  my ($self, $body) = @_;
  my $size = $self->size;
  return undef unless defined $size && 0 == $size;
  return eval { $body->(); 1 } ? undef : $self->{failure};
}

# Every source of the plan let go: a caller's stream not read to its end is
# closed, whatever ended the request.
sub release {
  my ($self) = @_;
  for my $part (@{ $self->{parts} }) {
    eval { $part->release; 1 } if Scalar::Util::blessed($part) && $part->can('release');
  }
  return;
}

sub TO_JSON {
  my ($self) = @_;
  my $desc = { 'binary$' => 'stream' };
  my $size = $self->size;
  $desc->{size} = $size if defined $size;
  $desc->{type} = $self->{type} if defined $self->{type};
  return $desc;
}


package ProjectNameUtilities;

my $MAXDEPTH = 32;

# (Any $value) -> Bool
sub is_source {
  my ($value) = @_;
  return Scalar::Util::blessed($value) && $value->isa('ProjectNameBinarySourceBase') ? 1 : 0;
}

# What a write was handed, as a source; undef for what is none, such as a bare
# stream.
# (Any $value) -> ProjectNameBinarySourceBase|undef
sub as_source {
  my ($value) = @_;
  return is_source($value) ? $value : defined $value && !ref $value ? ProjectNameBinary->bytes($value) : undef;
}

# A source read from memory: core sends its bytes as they are.
# (Any $value) -> Bool
sub in_memory {
  my ($value) = @_;
  return Scalar::Util::blessed($value) && $value->isa('ProjectNameBinarySource') ? 1 : 0;
}

# (Any $value) -> Bool
sub is_stream_value {
  my ($value) = @_;
  return 0 unless ref $value;
  my $type = Scalar::Util::reftype($value) // '';
  return 1 if 'GLOB' eq $type || 'IO' eq $type;
  return Scalar::Util::blessed($value) && $value->can('read') ? 1 : 0;
}

# The path of the first source in a value, or undef.
sub _source_at {
  my ($value, $path, $depth, $seen) = @_;
  return undef if settled($value);
  return $path if is_source($value);
  return undef if $MAXDEPTH <= $depth || is_stream_value($value);
  my $type = Scalar::Util::reftype($value) // '';
  return undef unless 'HASH' eq $type || 'ARRAY' eq $type;
  my $addr = Scalar::Util::refaddr($value);
  return undef if $seen->{$addr}++;
  my @keys = 'ARRAY' eq $type ? (0 .. $#$value) : Voxgig::Struct::_map_keys($value);
  for my $key (@keys) {
    my $item = 'ARRAY' eq $type ? $value->[$key] : $value->{$key};
    my $found = _source_at($item, '' eq $path ? "$key" : "$path.$key", $depth + 1, $seen);
    return $found if defined $found;
  }
  return undef;
}

# The dotted path of the first source in a value, or undef.
# (Any $value) -> Str|undef
sub source_in {
  my ($value) = @_;
  return _source_at($value, '', 0, {});
}

# The data keys whose values are file content: a multipart or form body's
# binary fields, and the whole of a raw body.
# (HashRef|undef $point) -> ArrayRef[Str]
sub binary_names {
  my ($point) = @_;
  my $body = ProjectNameHelpers::gp($point, 'body');
  my $kind = ProjectNameHelpers::gp($body, 'kind');
  return () unless defined $kind && !ref $kind;
  return ($ProjectNameUtilities::RAW_BODY) if 'raw' eq $kind;
  return () unless 'multipart' eq $kind || 'form' eq $kind;
  my $fields = ProjectNameHelpers::gp($body, 'fields');
  return map { ProjectNameHelpers::gp($_, 'name') }
    grep {
      my $name = ProjectNameHelpers::gp($_, 'name');
      ProjectNameHelpers::is_true(ProjectNameHelpers::gp($_, 'binary'))
        && defined $name && !ref $name;
    } (Voxgig::Struct::islist($fields) ? @$fields : ());
}

# Moves the values of binary fields out of the request data, before a hook,
# a transform, validation or clean reads it. A source anywhere else is
# refused: answers the error, else undef.
# (ProjectNameContext $ctx) -> ProjectNameError|undef
sub lift_sources {
  my ($ctx) = @_;
  return undef if defined $ctx->{sources};

  my @names = binary_names($ctx->{point});
  my $lifted = {};
  my $reqdata = $ctx->{reqdata};

  if (Voxgig::Struct::ismap($reqdata) && grep { exists $reqdata->{$_} } @names) {
    $reqdata = { %$reqdata };
    for my $name (@names) {
      $lifted->{$name} = delete $reqdata->{$name} if exists $reqdata->{$name};
    }
  }

  my $stray = _source_at($reqdata, '', 0, {}) // _source_at($ctx->{reqmatch}, '', 0, {});
  if (defined $stray) {
    return $ctx->make_error('binary_source_refused', 'A binary source was passed in "'
      . $stray . '", which is not a field the operation declares binary.');
  }

  $ctx->{reqdata} = $reqdata;
  $ctx->{sources} = $lifted;
  return undef;
}

# A response the model declares to be bytes is read only through the
# entity's binary handle, never into its data.
# (ProjectNameContext $ctx) -> ProjectNameError|undef
sub bytes_refused {
  my ($ctx) = @_;
  my $response = ProjectNameHelpers::gp($ctx->{point}, 'response');
  my $kind = ProjectNameHelpers::gp($response, 'kind');
  return undef unless defined $kind && 'raw' eq $kind
    && ProjectNameHelpers::is_true(ProjectNameHelpers::gp($response, 'binary'))
    && !defined $ctx->{ctrl}{transfer};
  my $action = ProjectNameHelpers::gp(ProjectNameHelpers::gp($ctx->{point}, 'select'), '$action');
  my $call = defined $action ? "binary('$action')" : 'binary()';
  my $op = $ctx->{op} || {};
  return $ctx->make_error('binary_sink_required', 'Operation "' . ($op->{name} // '')
    . '" on entity "' . ($op->{entity} // '') . '" answers bytes, which never enter the '
    . "entity's data: read them with \$entity->$call->bytes().");
}

# A plain value as the text of a form pair or a multipart part.
# (Any $value) -> Str
sub item_text {
  my ($value) = @_;
  return Voxgig::Struct::is_jbool($value) ? ($$value ? 'true' : 'false') : 'null'
    if Voxgig::Struct::is_jbool($value) || Voxgig::Struct::is_jnull($value);
  return is_plain_node($value) ? (json_body($value))[0] : ProjectNameHelpers::wire_text($value);
}

# A plain value as the pairs that brackets send: a map's under each name, a list's
# under [] where every item is plain, else under its position. An undef sends nothing.
# (Str $name, Any $value) -> list of [Str, Any]
sub deep_pairs {
  my ($name, $value) = @_;
  my $type = ref $value;
  return ProjectNameHelpers::given($value) ? [$name, $value] : () unless 'HASH' eq $type || 'ARRAY' eq $type;
  return map { deep_pairs($name . '[' . $_ . ']', $value->{$_}) } tied %$value ? keys %$value : sort keys %$value
    if 'HASH' eq $type;
  my $nested = grep { 'HASH' eq ref $_ || 'ARRAY' eq ref $_ } @$value;
  return map { deep_pairs($name . '[' . ($nested ? $_ : '') . ']', $value->[$_]) } 0 .. $#$value;
}

# The values a form or multipart body carries, in wire order: the fields the
# model declares, in its order, then any other key of the data, in code point
# order. An array repeats its field per item, or is one value joined by the
# field's `join`; an absent or null value sends nothing.
# (Any $body, Any $data, HashRef $lifted) -> ArrayRef[HashRef]
sub body_items {
  my ($body, $data, $lifted) = @_;
  my $fdefs = ProjectNameHelpers::gp($body, 'fields');
  my @fields = grep {
    my $n = ProjectNameHelpers::gp($_, 'name');
    defined $n && !ref $n;
  } (Voxgig::Struct::islist($fdefs) ? @$fdefs : ());
  my %declared = map { (ProjectNameHelpers::gp($_, 'name') => $_) } @fields;
  my $plain = Voxgig::Struct::ismap($data) ? $data : {};
  $lifted = {} unless ref $lifted eq 'HASH';

  my @names = (
    (grep { exists $plain->{$_} || exists $lifted->{$_} }
      map { ProjectNameHelpers::gp($_, 'name') } @fields),
    (sort grep { !exists $declared{$_} } keys %$plain),
  );

  my $absent = sub {
    my ($v) = @_;
    return !defined $v || Voxgig::Struct::is_jnull($v) || Voxgig::Struct::is_none($v);
  };

  my @items;
  for my $name (@names) {
    my $field = $declared{$name} || { name => $name };
    my $value = exists $lifted->{$name} ? $lifted->{$name} : $plain->{$name};
    my $file = ProjectNameHelpers::is_true(ProjectNameHelpers::gp($field, 'binary')) ? 1 : 0;
    if ('deepObject' eq (ProjectNameHelpers::gp($field, 'style') // '')) {
      my $held = sub { return $file && read_once($_[0]) ? $_[0] : plain($_[0], 1) };
      push @items, map { { name => $_->[0], field => $field, binary => $file, value => $_->[1] } }
        deep_pairs($name, Voxgig::Struct::islist($value) ? [map { $held->($_) } @$value] : $held->($value));
      next;
    }
    next if $absent->($value);
    if (Voxgig::Struct::islist($value)) {
      my @present = grep { !$absent->($_) } @$value;
      my $join = ProjectNameHelpers::gp($field, 'join');
      if (!$file && defined $join && !ref $join) {
        push @items, { name => $name, field => $field, binary => $file,
          value => join($join, map { item_text($_) } @present) };
      }
      else {
        push @items, map { { name => $name, field => $field, binary => $file, value => $_ } }
          @present;
      }
    }
    else {
      push @items, { name => $name, field => $field, binary => $file, value => $value };
    }
  }
  return @items;
}

1;
