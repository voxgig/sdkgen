# ProjectName SDK test feature

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();
use Digest::SHA ();
use MIME::Base64 ();
use POSIX ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));
require(Cwd::abs_path("$__dir/../utility/media.pm"));
require(Cwd::abs_path("$__dir/../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../utility/param.pm"));

package ProjectNameTestFeature;

# The key a list's response transform
# ["`$EACH`", "body", { "`$MERGE`" => "`.<key>`" }] reads each item's record under.
sub item_envelope_key {
  my ($spec) = @_;
  return undef unless ref($spec) eq 'ARRAY' && 3 == @$spec &&
    '`$EACH`' eq ($spec->[0] // '') && 'body' eq ($spec->[1] // '') && ref($spec->[2]) eq 'HASH';
  my $merge = $spec->[2]{'`$MERGE`'};
  return undef unless defined $merge && !ref($merge) && $merge =~ /^`\.([^.`\$]+)`$/;
  return $1;
}

# The entity's declared identity field (`entity.id.field`), where it names
# one other than the `id` every record already carries.
sub declared_id_field {
  my ($config, $entity_name) = @_;
  my $field = ProjectNameHelpers::gpath($config, ['entity', "$entity_name", 'id', 'field']);
  return (defined $field && !ref($field) && '' ne $field && 'id' ne $field) ? $field : undef;
}

# The keys besides `id` a record is found by: declared field, then route
# parameter.
sub own_id_fields {
  my ($config, $entity_name) = @_;
  my %seen;
  return grep { defined $_ && 'id' ne $_ && !$seen{$_}++ }
    (declared_id_field($config, $entity_name), route_id_field($config, $entity_name));
}

# The parameter the entity's own route ends in, else the one query parameter
# it requires. A route that ends in a literal gives its last parameter, where
# no operation has a better answer.
sub route_id_field {
  my ($config, $entity_name) = @_;
  my $list = sub { Voxgig::Struct::islist($_[0]) ? @{ $_[0] } : () };
  my $parts = sub { $list->(ProjectNameHelpers::gp($_[0], 'parts')) };
  my $terminal = sub { my @parts = $parts->($_[0]); (@parts && $parts[-1] =~ /\A\{/) ? 1 : 0 };
  my $fallback;
  for my $opname (qw(load remove update patch)) {
    my @points = $list->(ProjectNameHelpers::gpath($config, ['entity', "$entity_name", 'op', $opname, 'points']));
    my @canonical = grep { !defined ProjectNameHelpers::gpath($_, ['select', '$action']) } @points;
    my $best;
    for my $pt (@canonical ? @canonical : @points) {
      my $better = !defined $best || ($terminal->($pt) != $terminal->($best) ? $terminal->($pt) :
        scalar(my @a = $parts->($pt)) < scalar(my @b = $parts->($best)));
      $best = $pt if $better;
    }
    next unless defined $best;
    my @names = _path_params($best);
    return $names[-1] if $terminal->($best) && @names;
    my @reqd = grep { ProjectNameHelpers::is_true(ProjectNameHelpers::gp($_, 'reqd')) }
      $list->(ProjectNameHelpers::gpath($best, ['args', 'query']));
    return ProjectNameHelpers::gp($reqd[0], 'name') if 1 == @reqd;
    $fallback //= $names[-1] if @names;
  }
  return $fallback // 'id';
}

our @ISA = ('ProjectNameBaseFeature');

my $SLOT_CHUNK = 65536;

# Where the links that the mock hands out point, and how long one lasts.
my $LINK_ORIGIN = 'https://files.test.invalid';
my $LINK_LASTS = 3600000;

sub mint_id {
  return sprintf('%04x%04x%04x%04x', int(rand(0x10000)), int(rand(0x10000)),
    int(rand(0x10000)), int(rand(0x10000)));
}

# What a point moves: bytes out of a slot, bytes into one, or a multipart body
# whose binary fields each fill a slot. An unnamed raw write is a slot's only
# beside an unnamed read among the entity's load points; else it is the
# operation's own body, and its bytes are not kept.
sub slot_kind {
  my ($point, $opname, $loads) = @_;
  my $writes = grep { $_ eq $opname } qw(create update patch);
  my $res = ProjectNameHelpers::gp($point, 'response');
  my $body = ProjectNameHelpers::gp($point, 'body');
  my $true = sub { ProjectNameHelpers::is_true($_[0]) };
  return 'read' if 'load' eq $opname && 'raw' eq (ProjectNameHelpers::gp($res, 'kind') // '')
    && $true->(ProjectNameHelpers::gp($res, 'binary'));
  if ($writes && 'raw' eq (ProjectNameHelpers::gp($body, 'kind') // '')
    && $true->(ProjectNameHelpers::gp($body, 'binary'))) {
    my $named = sub { defined ProjectNameHelpers::gp(ProjectNameHelpers::gp($_[0], 'select'), '$action') };
    return 'write' if $named->($point) || grep { !$named->($_) && 'read' eq (slot_kind($_, 'load') // '') }
      (Voxgig::Struct::islist($loads) ? @$loads : ());
    return undef;
  }
  if ($writes && 'multipart' eq (ProjectNameHelpers::gp($body, 'kind') // '')) {
    my $fields = ProjectNameHelpers::gp($body, 'fields');
    return 'parts' if grep { $true->(ProjectNameHelpers::gp($_, 'binary')) }
      (Voxgig::Struct::islist($fields) ? @$fields : ());
  }
  return undef;
}

sub _path_params {
  my ($point) = @_;
  my $parts = ProjectNameHelpers::gp($point, 'parts');
  return map { /\A\{([^{}\/]+)\}\z/ ? ($1) : () }
    grep { defined $_ && !ref $_ } (Voxgig::Struct::islist($parts) ? @$parts : ());
}

sub _seed_bytes {
  my ($value) = @_;
  return pack('C*', @$value) if ref $value eq 'ARRAY';
  return '' unless defined $value && !ref $value;
  my $bytes = "$value";
  utf8::encode($bytes) if utf8::is_utf8($bytes);
  return $bytes;
}

# The whole request body as bytes: the server reads what was sent.
sub _body_bytes {
  my ($body) = @_;
  return '' unless defined $body;
  if (ref $body eq 'CODE') {
    my $out = '';
    while (defined(my $chunk = $body->())) {
      $out .= _seed_bytes($chunk);
    }
    return $out;
  }
  if (ref $body && Scalar::Util::openhandle($body)) {
    local $/;
    my $data = <$body>;
    return defined $data ? $data : '';
  }
  return _seed_bytes(ref $body ? Voxgig::Struct::jsonify($body) : $body);
}

# The parts of a multipart body: name, the declared content type, the bytes.
sub _multipart_parts {
  my ($bytes, $type) = @_;
  my ($boundary) = ($type // '') =~ /boundary=(?:"([^"]+)"|([^;\s]+))/i;
  $boundary //= $2;
  return undef unless defined $boundary;
  my $delim = "--$boundary";
  my @parts;
  my $at = index($bytes, $delim);
  while (0 <= $at) {
    my $start = $at + length $delim;
    return \@parts if '--' eq substr($bytes, $start, 2);
    my $next = index($bytes, "\r\n$delim", $start);
    return undef if $next < 0;
    my $part = substr($bytes, $start + 2, $next - $start - 2);
    my $split = index($part, "\r\n\r\n");
    return undef if $split < 0;
    my $head = substr($part, 0, $split);
    if ($head =~ /^content-disposition:[^\r\n]*;\s*name="([^"]*)"/im) {
      my $name = $1;
      my ($ctype) = $head =~ /^content-type:\s*([^\r\n]*)$/im;
      push @parts, { name => $name, type => $ctype, data => substr($part, $split + 4) };
    }
    $at = $next + 2;
  }
  return undef;
}

sub _etag_list {
  my ($header) = @_;
  return grep { '' ne $_ } map { my $t = $_; $t =~ s/^\s+|\s+$//g; $t } split /,/, $header;
}

# The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), if any.
sub _precondition {
  my ($stored, $headers, $read) = @_;
  my $if_match = ProjectNameUtilities::header_value($headers, 'if-match');
  $if_match =~ s/^\s+|\s+$//g;
  if ('' ne $if_match) {
    return 412 if !$stored
      || ('*' ne $if_match && !grep { $_ eq $stored->{etag} } _etag_list($if_match));
  }
  my $if_none = ProjectNameUtilities::header_value($headers, 'if-none-match');
  $if_none =~ s/^\s+|\s+$//g;
  if ('' ne $if_none && $stored) {
    (my $mine = $stored->{etag}) =~ s{\AW/}{};
    if ('*' eq $if_none || grep { (my $t = $_) =~ s{\AW/}{}; $t eq $mine } _etag_list($if_none)) {
      return $read ? 304 : 412;
    }
  }
  return undef;
}

# One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`. Anything else is
# ignored, as a server may: the whole answers. 'none' is unsatisfiable.
sub _range_of {
  my ($header, $size) = @_;
  my ($a, $b) = ($header // '') =~ /\A\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*\z/i;
  return undef if !defined $a || ('' eq $a && '' eq $b);
  if ('' eq $a) {
    return 'none' if 0 == $b || 0 == $size;
    return { start => ($size - $b < 0 ? 0 : $size - $b), end => $size - 1 };
  }
  return 'none' if $size <= $a;
  my $end = '' eq $b ? $size - 1 : $b;
  return undef if $end < $a;
  return { start => 0 + $a, end => ($end < $size - 1 ? 0 + $end : $size - 1) };
}

# An answer of bytes: a reader in chunks, as the default transport gives one.
sub _bytes_answer {
  my ($status, $text, $headers, $data) = @_;
  my $at = 0;
  return ({
    status => $status,
    statusText => $text,
    headers => $headers,
    json => sub { undef },
    (defined $data ? (stream => sub {
      return undef if length($data) <= $at;
      my $chunk = substr($data, $at, $SLOT_CHUNK);
      $at += $SLOT_CHUNK;
      return $chunk;
    }) : ()),
  }, undef);
}

sub _text_answer {
  my ($status, $status_text, $text) = @_;
  return _bytes_answer($status, $status_text, { 'content-type' => 'text/plain' }, $text);
}

# It names no body: a text would pass for a file's with the faults of a
# simulated network.
sub _json_answer {
  my ($status, $headers, $json) = @_;
  return ({ status => $status, statusText => '', json => sub { $json },
    headers => { (defined $json ? ('content-type' => 'application/json') : ()), %$headers } }, undef);
}

# When a link ends, as an answer states it there: how many seconds are left
# where the name says so, else a time, as a number where the field holds one.
sub _end_stated {
  my ($path, $type, $at) = @_;
  return POSIX::ceil(($at - ProjectNameHelpers::now_ms()) / 1000) if $path =~ /(?:in|seconds|ttl)\z/i;
  my $seconds = int($at / 1000);
  return $seconds if ($type // '') =~ /NUMBER|INTEGER/;
  return POSIX::strftime('%Y-%m-%dT%H:%M:%S', gmtime $seconds) . sprintf('.%03dZ', $at % 1000);
}

# The key of the slot that a link of the mock's names, when it ends, and the
# upload session that it is of.
# (Str $url) -> (Str, Int, Str)
sub _minted_for {
  my ($url) = @_;
  my ($path, $query) = $url =~ m{\A[^:]+://[^/?#]*/?([^?#]*)\??([^#]*)};
  my %query = map { my ($name, $value) = split /=/, $_, 2; ($name => $value // '') } split /&/, $query;
  return (join("\x00", map { ProjectNameUtilities::unescaped($_) } split m{/}, $path, -1),
    $query{expires} || 0, $query{upload} // '');
}

sub _describe_slot {
  my ($stored) = @_;
  return { size => length $stored->{data}, type => $stored->{type}, etag => $stored->{etag} };
}

sub _tagged {
  my ($stored) = @_;
  unless (defined $stored->{etag}) {
    my $sum = Digest::SHA::sha256($stored->{data});
    $stored->{digest} //= 'sha-256=:' . MIME::Base64::encode_base64($sum, '') . ':';
    $stored->{etag} = '"' . unpack('H*', substr($sum, 0, 16)) . '"';
  }
  return $stored;
}

# An upload's `Repr-Digest` in SHA-256 or SHA-512, where it sends one, must
# match what arrived.
sub _digest_holds {
  my ($header, $data) = @_;
  for my $pair (['sha-256', 256], ['sha-512', 512]) {
    if (($header // '') =~ /(?:\A|,)\s*\Q$pair->[0]\E\s*=\s*:([^:]*):/i) {
      return $1 eq MIME::Base64::encode_base64(Digest::SHA->new($pair->[1])->add($data)->digest, '');
    }
  }
  return 1;
}

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'test';
  $self->{active} = 1;
  $self->{client} = undef;
  $self->{options} = undef;
  $self->{netcalls} = 0;
  $self->{bytes} = {};
  # By URL. Undef where the session was ended.
  $self->{uploads} = {};
  $self->{secret} = mint_id();
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{client} = $ctx->{client};
  $self->{options} = $options;
  my $own = Voxgig::Struct::ismap($options) ? $options : {};

  my $entity = $own->{entity};
  unless (Voxgig::Struct::ismap($entity)) {
    $entity = {};
    $own->{entity} = $entity;
  }
  @$self{qw(records bytes uploads)} = ($entity, {}, {});
  $self->_seed_slots($own->{binary});

  $self->{client}{mode} = 'test';

  # Ensure entity ids are correct.
  Voxgig::Struct::walk($entity, sub {
    my ($key, $val, $parent, $path) = @_;
    if (Voxgig::Struct::islist($path) && 2 == @$path
      && Voxgig::Struct::ismap($val) && defined $key) {
      $val->{id} = $key;
      my $declared = declared_id_field($ctx->{config}, $path->[0]) // '';
      for my $id_field (own_id_fields($ctx->{config}, $path->[0])) {
        # A seed that says what its route's parameter holds keeps it.
        $val->{$id_field} = $key if $id_field eq $declared || !defined $val->{$id_field};
      }
    }
    return $val;
  });

  my $test_self = $self;

  # THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
  # `transform.res: `body.item`` describes an API that answers {"item": {...}}
  # and the response transform unwraps that key on the way back. Returning the
  # bare payload means the transform unwraps a property that is not there and
  # the caller gets nothing. Mirrors the go/ts/lua/php mocks.
  #
  # Takes the PER-REQUEST context: the point is resolved per call, so the
  # init-time $ctx this closure would otherwise capture is the wrong one.
  my $envelope = sub {
    my ($fctx, $data) = @_;
    return $data unless defined $data;
    return $data unless defined $fctx && defined $fctx->{point};
    my $tm = ProjectNameHelpers::gp($fctx->{point}, 'transform');
    my $spec = ProjectNameHelpers::gp($tm, 'res');
    my $key = item_envelope_key($spec);
    return [ map { +{ $key => $_ } } @$data ] if defined $key && ref($data) eq 'ARRAY';
    return $data unless defined $spec && !ref($spec);
    # Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
    # GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
    return $data unless $spec =~ /^`body\.(.+)`$/;
    my $out = $data;
    $out = { $_ => $out } for reverse split /\./, $1, -1;
    return $out;
  };

  my $respond = sub {
    my ($fctx, $status, $data, $extra) = @_;
    my $payload = $envelope->($fctx, $data);
    my $out = {
      'status' => $status,
      'statusText' => 'OK',
      'json' => sub { $payload },
      # Neither text nor a stream: the mock offers its JSON alone.
      'body' => ['not-used'],
    };
    if (Voxgig::Struct::ismap($extra)) {
      $out->{$_} = $extra->{$_} for keys %$extra;
    }
    return ($out, undef);
  };

  # What an operation answers, with the links that its point hands out.
  my $handing = sub {
    my ($fctx, $out) = @_;
    my $links = ($fctx->{point} || {})->{links} || [];
    return $respond->($fctx, 200, $out,
      @$links ? { headers => $test_self->_linked($fctx, $out) } : undef);
  };

  my $test_fetcher = sub {
    my ($fctx, $fullurl, $_fetchdef) = @_;

    return $test_self->_link_answer($fctx, "$fullurl", $_fetchdef)
      if 0 == index("$fullurl", $LINK_ORIGIN)
      || (ProjectNameUtilities::transfer_of($fctx, $_fetchdef) || {})->{leg};

    my $far = $test_self->_parts_far($fctx);
    my @told = $far ? $far->{answer}->($test_self, $fctx, $_fetchdef, sub { $respond->($fctx, @_) }) : ();
    return @told if @told;

    my $op = $fctx->{op};
    # A record created for an entity nothing seeded is kept for the next call.
    my $entmap = ProjectNameHelpers::gp($entity, $op->{entity});
    unless (Voxgig::Struct::ismap($entmap)) {
      $entmap = {};
      $entity->{ $op->{entity} } = $entmap;
    }

    my $slotkind = slot_kind($fctx->{point}, $op->{name},
      ProjectNameHelpers::gpath($fctx->{config}, ['entity', $op->{entity}, 'op', 'load', 'points']));
    return $test_self->_slot_answer($fctx, $op, $entmap, $_fetchdef, $slotkind, $respond)
      if defined $slotkind && ('read' eq $slotkind || 'write' eq $slotkind);

    if ('load' eq $op->{name}) {
      my $ent = $test_self->_matching($fctx, $op, $entmap, $fctx->{reqmatch})->[0];
      return $respond->($fctx, 404, undef, { 'statusText' => 'Not found' })
        unless ProjectNameHelpers::rb_truthy($ent);
      Voxgig::Struct::delprop($ent, '$KEY');
      return $handing->($fctx, Voxgig::Struct::clone($ent));
    }
    elsif ('list' eq $op->{name}) {
      my $found = $test_self->_matching($fctx, $op, $entmap, $fctx->{reqmatch});
      Voxgig::Struct::delprop($_, '$KEY') for @$found;
      return $handing->($fctx, Voxgig::Struct::clone($found));
    }
    elsif ('update' eq $op->{name} || 'patch' eq $op->{name}) {
      my $ent = $test_self->_matching($fctx, $op, $entmap, _record($fctx->{reqdata}))->[0];
      # update miss: 404, never another record
      return $respond->($fctx, 404, undef, { 'statusText' => 'Not found' })
        unless ProjectNameHelpers::rb_truthy($ent);
      if (Voxgig::Struct::ismap($ent) && Voxgig::Struct::ismap($fctx->{reqdata})) {
        _take_over($ent, _record($fctx->{reqdata}));
      }
      Voxgig::Struct::delprop($ent, '$KEY');
      my $out = Voxgig::Struct::clone($ent);
      return $test_self->_parts_answer($fctx, $op->{entity}, $ent->{id}, $_fetchdef,
        sub { $handing->($fctx, $out) }) if defined $slotkind;
      return $handing->($fctx, $out);
    }
    elsif ('remove' eq $op->{name}) {
      my $ent = $test_self->_matching($fctx, $op, $entmap, $fctx->{reqmatch})->[0];
      # Remove only the first matched entity. If nothing matches,
      # succeed as a no-op rather than erroring. An action has an endpoint
      # of its own, which leaves the record.
      if (Voxgig::Struct::ismap($ent) && !defined _action_of($fctx->{point})) {
        my $id = ProjectNameHelpers::gp($ent, 'id');
        Voxgig::Struct::delprop($entmap, $id);
      }
      return $respond->($fctx, 200, undef, undef);
    }
    elsif ('create' eq $op->{name}) {
      $test_self->build_args($fctx, $op, $fctx->{reqdata});
      my $id = ProjectNameUtilities::param_value($fctx, $fctx->{point}, 'id');
      $id = mint_id() unless defined $id;

      my $ent = Voxgig::Struct::clone(_record($fctx->{reqdata}));
      if (Voxgig::Struct::ismap($ent)) {
        my $held = defined _action_of($fctx->{point}) ? ProjectNameHelpers::gp($entmap, $id) : undef;
        $ent = _take_over($held, $ent) if Voxgig::Struct::ismap($held);
        $ent->{id} = $id;
        for my $id_field (own_id_fields($fctx->{config}, $op->{entity})) {
          $ent->{$id_field} = $id unless defined $ent->{$id_field};
        }
        $far->{opened}->($test_self, $fctx, $ent) if $far;
        $entmap->{"$id"} = $ent if defined $id && !ref $id;
        Voxgig::Struct::delprop($ent, '$KEY');
        my $out = Voxgig::Struct::clone($ent);
        return $test_self->_parts_answer($fctx, $op->{entity}, $id, $_fetchdef,
          sub { $handing->($fctx, $out) }) if defined $slotkind;
        return $handing->($fctx, $out);
      }
      return $respond->($fctx, 200, $ent, undef);
    }
    else {
      return $respond->($fctx, 404, undef, { 'statusText' => 'Unknown operation' });
    }
  };

  # Optional network behaviour simulation over the mock transport. Enable
  # per test via `SDK->test({ net => { latency => ..., ... } })`. When
  # "net" is absent the mock behaves exactly as before (no wrapping), so
  # existing generated tests are unaffected.
  my $net = $own->{net};
  $net = undef unless Voxgig::Struct::ismap($net);
  $ctx->{utility}{fetcher} = defined $net
    ? $self->make_netsim($net, $test_fetcher)
    : $test_fetcher;
  return;
}

# Wrap a transport with simulated network conditions: latency (fixed or
# {min,max}), a budget of first-N failures ("failTimes" -> "failStatus"),
# first-N connection errors ("errorTimes"), or a hard "offline" outage.
# Counter-driven, so simulations are deterministic across a test.
sub _action_of { return ProjectNameHelpers::gpath($_[0], ['select', '$action']) }

# The record the mock keeps: the request data without `$body`, which only the
# wire carries, and `$action`.
sub _record {
  my ($reqdata) = @_;
  return $reqdata unless ref $reqdata eq 'HASH';
  my %out = %$reqdata;
  delete @out{'$body', '$action'};
  return \%out;
}

# Merges what a call gives into a stored record. A list takes the stored one's
# place, where struct's merge joins the two item by item.
sub _take_over {
  my ($held, $given) = @_;
  _clear_lists($held, $given);
  return Voxgig::Struct::merge([$held, $given]);
}

sub _clear_lists {
  my ($held, $given) = @_;
  for my $key (keys %$given) {
    my ($had, $val) = ($held->{$key}, $given->{$key});
    if (Voxgig::Struct::islist($val) && Voxgig::Struct::islist($had)) {
      $held->{$key} = [];
    }
    elsif (Voxgig::Struct::ismap($val) && Voxgig::Struct::ismap($had)) {
      _clear_lists($had, $val);
    }
  }
  return;
}

sub make_netsim {
  my ($self, $net, $inner) = @_;
  $self->{netcalls} = 0;

  my $pick_latency = sub {
    my $l = $net->{latency};
    return 0 unless defined $l;
    if (!ref($l) && Scalar::Util::looks_like_number($l)) {
      return $l < 0 ? 0 : $l;
    }
    return 0 unless Voxgig::Struct::ismap($l);
    my $min = defined $l->{min} ? int($l->{min}) : 0;
    my $max = defined $l->{max} ? int($l->{max}) : $min;
    return $max <= $min ? $min : $min + (($max - $min) >> 1);
  };

  my $do_sleep = sub {
    my ($ms, $fetchdef) = @_;
    return ProjectNameHelpers::wait_ms($ms, $net->{sleep}, $fetchdef);
  };

  my $n = sub {
    my ($v) = @_;
    return 0 unless defined $v && !ref($v) && Scalar::Util::looks_like_number($v);
    return int($v);
  };

  my $test_self = $self;
  my $faults = ProjectNameUtilities::body_faults($net->{body},
    sub { ProjectNameHelpers::wait_ms($_[0], $net->{sleep}, undef) });

  return sub {
    my ($fctx, $fullurl, $fetchdef) = @_;
    $test_self->{netcalls} += 1;
    my $call = $test_self->{netcalls};

    if (ProjectNameHelpers::is_true($net->{offline})) {
      return (undef, $fctx->make_error('request_aborted', 'request aborted'))
        if $do_sleep->($pick_latency->(), $fetchdef);
      return (undef, $fctx->make_error('netsim_offline',
        "Simulated network offline (URL was: \"$fullurl\")"));
    }

    if ($call <= $n->($net->{errorTimes})) {
      return (undef, $fctx->make_error('request_aborted', 'request aborted'))
        if $do_sleep->($pick_latency->(), $fetchdef);
      return (undef, $fctx->make_error('netsim_conn',
        "Simulated connection error (call $call)"));
    }

    if ($call <= $n->($net->{failTimes})) {
      return (undef, $fctx->make_error('request_aborted', 'request aborted'))
        if $do_sleep->($pick_latency->(), $fetchdef);
      my $status = defined $net->{failStatus} ? $net->{failStatus} : 503;
      return ({
        'status' => $status,
        'statusText' => 'Simulated Failure',
        'body' => ['not-used'],
        'json' => sub { undef },
        'headers' => {},
      }, undef);
    }

    return (undef, $fctx->make_error('request_aborted', 'request aborted'))
      if $do_sleep->($pick_latency->(), $fetchdef);
    my ($res, $err) = $inner->($fctx, $fullurl, $fetchdef);
    return ($res, $err) if defined $err;
    return ($faults->($fctx, $res, $fetchdef), undef);
  };
}

sub _point_terminal {
  my ($p) = @_;
  my $parts = ProjectNameHelpers::gp($p, 'parts');
  return 0 unless Voxgig::Struct::islist($parts) && @$parts;
  my $last = $parts->[-1];
  return (defined $last && !ref $last && 0 == index($last, '{')) ? 1 : 0;
}

sub _point_depth {
  my ($p) = @_;
  my $parts = ProjectNameHelpers::gp($p, 'parts');
  return Voxgig::Struct::islist($parts) ? scalar @$parts : 0;
}

# The entity's own endpoint: a terminal `{param}` marks a record route, and
# among equals the shallower path wins (the same rule as make_point).
sub _pick_point {
  my ($points) = @_;
  return undef unless Voxgig::Struct::islist($points) && @$points;
  my @plain = grep { !defined _action_of($_) } @$points;
  $points = \@plain if @plain;
  my $point = $points->[0];
  for my $cand (@$points[1 .. $#$points]) {
    if (_point_terminal($cand) != _point_terminal($point)) {
      $point = $cand if _point_terminal($cand);
    }
    elsif (_point_depth($cand) < _point_depth($point)) {
      $point = $cand;
    }
  }
  return $point;
}

# Slots described, never their bytes:
# `{ entity => { id => { slot => { size, type, etag } } } }`. A file at a URL that
# a caller gave is in none.
sub slots {
  my ($self) = @_;
  my $out = {};
  for my $key (grep { /\x00/ } sort keys %{ $self->{bytes} }) {
    my ($entity, $id, $slot) = split /\x00/, $key, 3;
    $out->{$entity}{$id}{$slot} = _describe_slot(_tagged($self->{bytes}{$key}));
  }
  return $out;
}

sub _slot_key { join("\x00", map { defined $_ ? "$_" : '' } @_[1 .. 3]) }

# `binary => { <entity> => { <id> => { <slot> => content | { data, type, digest } } } }`,
# where content is a string (its UTF-8), bytes, or a list of byte values. The
# entity's unnamed slot is seeded as `$body`. A seed with no type is answered
# as the type its operation declares. A seeded digest is answered as given, so
# a test can serve one that does not match.
sub _seed_slots {
  my ($self, $seeds) = @_;
  return unless Voxgig::Struct::ismap($seeds);
  for my $entity (keys %$seeds) {
    my $ids = $seeds->{$entity};
    next unless Voxgig::Struct::ismap($ids);
    for my $id (keys %$ids) {
      my $slots = $ids->{$id};
      next unless Voxgig::Struct::ismap($slots);
      for my $slot (keys %$slots) {
        my $seed = $slots->{$slot};
        my $plain = Voxgig::Struct::ismap($seed);
        my $typed = $plain && defined $seed->{type} && !ref $seed->{type};
        my $stored = { data => _seed_bytes($plain ? $seed->{data} : $seed),
          type => ($typed ? $seed->{type} : 'application/octet-stream') };
        $stored->{untyped} = 1 unless $typed;
        $stored->{digest} = $seed->{digest}
          if $plain && defined $seed->{digest} && !ref $seed->{digest};
        $self->{bytes}{ $self->_slot_key($entity, $id, '$body' eq $slot ? '' : $slot) } = $stored;
      }
    }
  }
  return;
}

# The record a slot point names by its path parameters. A point with none
# names the entity's one record: the first by key, where more are held.
sub _slot_record {
  my ($self, $ctx, $op, $entmap) = @_;
  my @names = _path_params($ctx->{point});
  my $ent;
  if (@names) {
    my %args;
    $args{$_} = ProjectNameUtilities::param_value($ctx, $ctx->{point}, $_) for @names;
    $ent = $self->_matching($ctx, $op, $entmap, \%args)->[0];
  }
  else {
    my $first = Voxgig::Struct::keysof($entmap)->[0];
    $ent = defined $first ? $entmap->{$first} : undef;
  }
  return undef unless Voxgig::Struct::ismap($ent);
  Voxgig::Struct::delprop($ent, '$KEY');
  return $ent;
}

sub _slot_answer {
  my ($self, $ctx, $op, $entmap, $fetchdef, $way, $respond) = @_;
  my $ent = $self->_slot_record($ctx, $op, $entmap);
  return $respond->($ctx, 404, undef, { 'statusText' => 'Not found' }) unless $ent;

  my $slot = ProjectNameHelpers::gpath($ctx->{point}, 'select.$action') // '';
  my $key = $self->_slot_key($op->{entity}, $ent->{id}, $slot);
  my $headers = ref $fetchdef eq 'HASH' && ref $fetchdef->{headers} eq 'HASH' ? $fetchdef->{headers} : {};
  my $stored = $self->{bytes}{$key};
  _tagged($stored) if $stored;

  if ('write' eq $way) {
    my $data = _body_bytes(ref $fetchdef eq 'HASH' ? $fetchdef->{body} : undef);
    return $respond->($ctx, 412, undef, { 'statusText' => 'Precondition Failed' })
      if defined _precondition($stored, $headers, 0);
    return $respond->($ctx, 400, undef, { 'statusText' => 'Digest Mismatch' })
      unless _digest_holds(ProjectNameUtilities::header_value($headers, 'repr-digest'), $data);
    my $type = ProjectNameUtilities::header_value($headers, 'content-type');
    $type =~ s/^\s+|\s+$//g;
    $stored = _tagged({ data => $data, type => ('' eq $type ? 'application/octet-stream' : $type) });
    $self->{bytes}{$key} = $stored;
    $self->_explain_slot($ctx, $stored);
    return $respond->($ctx, 200, Voxgig::Struct::clone($ent), { headers => { etag => $stored->{etag} } });
  }

  return $respond->($ctx, 404, undef, { 'statusText' => 'Not found' }) unless $stored;
  return $self->_read_answer($ctx, $stored, $headers,
    ProjectNameHelpers::gpath($ctx->{point}, 'response.media'));
}

# A stored slot, whole or a range of it, as the request's conditions ask.
# (ProjectNameContext $ctx, HashRef $stored, HashRef $headers, Str|undef $media)
#   -> (HashRef, undef)
sub _read_answer {
  my ($self, $ctx, $stored, $headers, $media) = @_;
  $self->_explain_slot($ctx, $stored);

  my $size = length $stored->{data};
  my $type = $stored->{untyped} && defined $media && !ref $media ? $media : $stored->{type};
  my %tags = (etag => $stored->{etag}, 'accept-ranges' => 'bytes', 'repr-digest' => $stored->{digest});

  my $failed = _precondition($stored, $headers, 1);
  return _bytes_answer(412, 'Precondition Failed', {}) if defined $failed && 412 == $failed;
  return _bytes_answer(304, 'Not Modified', { etag => $tags{etag} }) if defined $failed;

  my $if_range = ProjectNameUtilities::header_value($headers, 'if-range');
  $if_range =~ s/^\s+|\s+$//g;
  my $range = '' eq $if_range || $if_range eq $stored->{etag}
    ? _range_of(ProjectNameUtilities::header_value($headers, 'range'), $size) : undef;

  return _bytes_answer(416, 'Range Not Satisfiable', { 'content-range' => "bytes */$size" })
    if defined $range && !ref $range;
  if (ref $range) {
    return _bytes_answer(206, 'Partial Content', { %tags, 'content-type' => $type,
      'content-length' => $range->{end} - $range->{start} + 1,
      'content-range' => "bytes $range->{start}-$range->{end}/$size" },
      substr($stored->{data}, $range->{start}, $range->{end} - $range->{start} + 1));
  }
  return _bytes_answer(200, 'OK', { %tags, 'content-type' => $type,
    'content-length' => $size }, $stored->{data});
}

# The far end of uploads in parts, where this SDK has their plugin. A harness
# can drive the mock with a client of its own.
sub _parts_far {
  my ($self, $ctx) = @_;
  my $binary = ($ctx->{client} || {})->{_binary};
  return $binary ? ($binary->{plugins}{'session-parts'} || {})->{far} : undef;
}

# Puts a link into the record, or its headers, for each slot the point names,
# and with one to write by what its form and its completion take. An action's
# is always new. Any other record keeps the one it states, and has none for
# a slot that holds nothing to read.
# (ProjectNameContext $ctx, Any $answer) -> HashRef
sub _linked {
  my ($self, $ctx, $answer) = @_;
  my ($binary, $entity, $point) = ($ctx->{client}{_binary}, $ctx->{op}{entity}, $ctx->{point});
  my %headers;
  for my $record (grep { Voxgig::Struct::ismap($_) } Voxgig::Struct::islist($answer) ? @$answer : $answer) {
    for my $fact (@{ $point->{links} || [] }) {
      my ($url, $slot, $dir, $expires, $session, $fields) = @$fact{qw(url slot dir expires session fields)};
      my $held = sub { defined ProjectNameHelpers::gpath($record, $_[0]) };
      my $key = $self->_slot_key($entity, $record->{id}, $slot);
      next if defined $session && ('write' ne $dir || !($binary && $binary->_spoken($session)));
      next if !defined _action_of($point)
        && ($held->($url) || ('read' eq $dir && !$self->{bytes}{$key}));
      my $at = ProjectNameHelpers::now_ms() + $LINK_LASTS;
      my $put = sub {
        my ($path, $value) = @_;
        return $headers{ lc $1 } = "$value" if $path =~ /\Aheader:(.*)/;
        return Voxgig::Struct::setpath($record, $path, $value);
      };
      $put->($url, $self->_minted($key, $session // $dir, $at, defined $session ? mint_id() : ''));
      if (defined $expires) {
        my ($field) = grep { $expires eq ($_->{name} // '') }
          @{ ProjectNameHelpers::gpath($ctx->{config}, ['entity', $entity, 'fields']) || [] };
        $put->($expires, _end_stated($expires, $field ? $field->{type} : undef, $at));
      }
      $put->($fields, { key => mint_id() }) if defined $fields;
      for my $path (values %{ ($fact->{complete} || {})->{fields} || {} }) {
        $put->($path, mint_id()) unless $held->($path);
      }
    }
  }
  return \%headers;
}

# The link to a slot, for a direction or a kind of upload session, until a
# time: signed, as storage signs one. Each session has a name of its own.
# (Str $key, Str $use, Int $at, Str $upload) -> Str
sub _minted {
  my ($self, $key, $use, $at, $upload) = @_;
  my $path = join '', map { '/' . ProjectNameHelpers::escurl($_) } split /\x00/, $key, -1;
  my $sum = Digest::SHA::sha256_hex(join ' ', $self->{secret}, $use, $path, $at, $upload);
  return "$LINK_ORIGIN$path?" . ('' eq $upload ? '' : "upload=$upload&")
    . "expires=$at&signature=" . substr($sum, 0, 32);
}

# What storage beside the API answers at a link: a minted one for the slot
# it was signed for, one that an answer held for the slot of its call, and
# one that the caller gave for what was put there.
# (ProjectNameContext $ctx, Str $url, HashRef $fetchdef) -> (HashRef, undef)
sub _link_answer {
  my ($self, $ctx, $url, $fetchdef) = @_;
  my ($fact, $size) = @{ ProjectNameUtilities::transfer_of($ctx, $fetchdef) || {} }{qw(link size)};
  $fact ||= {};
  return $self->_session_answer($ctx, $url, $fetchdef, $fact->{session}, $size) if defined $fact->{session};
  my $writes = 'GET' ne ($fetchdef->{method} // 'GET');
  my $key = $url;
  if ($ctx->{entity}) {
    my $record = ($ctx->{result} || {})->{resdata} // $ctx->{entity}{_data};
    $key = $self->_slot_key($ctx->{op}{entity}, ProjectNameHelpers::gp($record, 'id'), $fact->{slot});
  }
  if (0 == index $url, $LINK_ORIGIN) {
    ($key, my $ends) = _minted_for($url);
    return _text_answer(403, 'Forbidden', 'The signature does not match.')
      if $url ne $self->_minted($key, $writes ? 'write' : 'read', $ends, '');
    return _text_answer(403, 'Forbidden', 'The link has expired.') if $ends <= ProjectNameHelpers::now_ms();
  }
  return $self->_link_takes($ctx, $key, ($fact->{send} || {})->{file}, $fetchdef) if $writes;
  my $stored = $self->{bytes}{$key};
  return _text_answer(404, 'Not found', 'The link names no file.') unless $stored;
  return $self->_read_answer($ctx, _tagged($stored), $fetchdef->{headers} || {}, $fact->{media});
}

# What the far end of an upload session answers, at a URL that the mock handed
# out for one: the plugin of its dialect reads the request and words the answer.
# The slot gets its file once the whole size is here.
# (ProjectNameContext $ctx, Str $url, HashRef $fetchdef, Str $dialect, Int|undef $size)
#   -> (HashRef, undef)
sub _session_answer {
  my ($self, $ctx, $url, $fetchdef, $dialect, $size) = @_;
  my $spoken = $ctx->{client}{_binary}->_spoken($dialect);
  my ($key, $ends, $named) = _minted_for($url);
  my $upload = exists $self->{uploads}{$url} ? $self->{uploads}{$url} : { chunks => [], held => 0 };
  return _text_answer(404, 'Not found', 'The URL names no upload session.')
    if !$upload || '' eq $named || $ends <= ProjectNameHelpers::now_ms()
    || $url ne $self->_minted($key, $dialect, $ends, $named);

  my ($phase, $offset) = @{ $spoken->{far}{asked}->("$fetchdef->{method}", $fetchdef->{headers}) }{qw(phase offset)};
  $self->{uploads}{$url} = 'abandon' eq $phase ? undef : $upload;
  if ('append' eq $phase && !$upload->{complete}) {
    my $data = _body_bytes($fetchdef->{body});
    return _text_answer(409, 'Conflict', "The session holds $upload->{held} bytes.")
      if $offset != $upload->{held};
    push @{ $upload->{chunks} }, $data;
    $upload->{held} += length $data;
  }
  if (!$upload->{complete} && defined $size && $size == $upload->{held}
    && ('append' eq $phase || !$spoken->{signals})) {
    $self->{bytes}{$key} = _tagged({ data => join('', @{ $upload->{chunks} }),
      type => 'application/octet-stream', untyped => 1 });
    @$upload{qw(complete chunks)} = (1, []);
  }

  my ($entity, $id) = split /\x00/, $key;
  my $said = $spoken->{far}{answer}->({ phase => $phase, offset => $upload->{held}, size => $size,
    complete => $upload->{complete} ? 1 : 0, expires => _end_stated('', undef, $ends),
    record => Voxgig::Struct::clone(ProjectNameHelpers::gp($self->{records}{$entity}, $id)) });
  return _json_answer($said->{status}, $said->{headers} || {}, $said->{json});
}

# The file that a write carries: its body, or that part of a form.
# (HashRef $fetchdef, Str|undef $field) -> HashRef|undef
sub _file_sent {
  my ($fetchdef, $field) = @_;
  my $sent = ProjectNameUtilities::header_value($fetchdef->{headers}, 'content-type') =~ s/^\s+|\s+$//gr;
  my $data = _body_bytes($fetchdef->{body});
  return { data => $data, type => $sent } unless $sent =~ m{\Amultipart/form-data}i;
  $field = 'file' if '' eq ($field // '');
  my ($part) = grep { $field eq $_->{name} } @{ _multipart_parts($data, $sent) || [] };
  return $part;
}

# Keeps the file that a write at a link carries, or the part of one.
sub _link_takes {
  my ($self, $ctx, $key, $field, $fetchdef) = @_;
  my $file = _file_sent($fetchdef, $field)
    or return _text_answer(400, 'Bad Request', 'The form holds no file.');
  my ($type) = grep { '' ne ($_ // '') } $file->{type}, 'application/octet-stream';
  my $stored = _tagged({ data => $file->{data}, type => $type });
  my $far = $self->_parts_far($ctx);
  my $headers = $far ? $far->{takes}->($self, $ctx, $stored) : undef;
  $self->{bytes}{$key} = $stored unless $headers;
  return _bytes_answer(200, 'OK', { etag => $stored->{etag}, %{ $headers || {} } });
}

# A multipart write fills a slot per binary field, named for the field.
sub _parts_answer {
  my ($self, $ctx, $entity, $id, $fetchdef, $answer) = @_;
  my $fields = ProjectNameHelpers::gpath($ctx->{point}, 'body.fields');
  my %binary = map { (ProjectNameHelpers::gp($_, 'name') => 1) }
    grep { ProjectNameHelpers::is_true(ProjectNameHelpers::gp($_, 'binary')) }
    (Voxgig::Struct::islist($fields) ? @$fields : ());
  my $headers = ref $fetchdef eq 'HASH' ? $fetchdef->{headers} : undef;
  my $parts = _multipart_parts(_body_bytes(ref $fetchdef eq 'HASH' ? $fetchdef->{body} : undef),
    ProjectNameUtilities::header_value($headers, 'content-type'));
  return ({ status => 400, statusText => 'Bad Request', json => sub { undef } }, undef)
    unless $parts;
  for my $part (@$parts) {
    next unless $binary{ $part->{name} };
    $self->{bytes}{ $self->_slot_key($entity, $id, $part->{name}) } = _tagged({
      data => $part->{data}, type => (defined $part->{type} && '' ne $part->{type}
        ? $part->{type} : 'application/octet-stream') });
  }
  return $answer->();
}

sub _explain_slot {
  my ($self, $ctx, $stored) = @_;
  my $explain = $ctx->{ctrl} ? $ctx->{ctrl}{explain} : undef;
  return unless ref $explain eq 'HASH';
  $explain->{test} = { %{ $explain->{test} || {} }, slot => _describe_slot($stored) };
  return;
}

# The stored records a call means. The route it took may ask for more than the
# one build_args reads, or take it from the entity. Most seeds name no parent,
# so that rules out only a record that holds another value.
sub _matching {
  my ($self, $ctx, $op, $entmap, $args) = @_;
  my $point = $ctx->{point};
  my $found = Voxgig::Struct::select($entmap, $self->build_args($ctx, $op, $args));
  return [] unless Voxgig::Struct::islist($found);
  return $found
    if !defined $point || defined ProjectNameHelpers::gpath($point, 'select.$action');

  my %needs;
  for my $kind ('params', 'query') {
    for my $arg (@{ ProjectNameHelpers::gpath($point, "args.$kind") || [] }) {
      my $name = ProjectNameHelpers::gp($arg, 'name');
      my $val = 'query' eq $kind ? ProjectNameHelpers::gp($args, $name)
        : ProjectNameUtilities::param_value($ctx, $point, $name);
      $needs{$name} = Voxgig::Struct::stringify($val)
        if 'id' ne $name && defined $val
        && ProjectNameHelpers::is_true(ProjectNameHelpers::gp($arg, 'reqd'));
    }
  }

  my $idfrom = ProjectNameHelpers::gpath($ctx->{config}, "entity.$op->{entity}.id.from");
  my $other = sub {
    my ($ent, $name) = @_;
    my $from = ProjectNameHelpers::gp($idfrom, $name);
    my @held = map { Voxgig::Struct::stringify($_) }
      grep { defined $_ && !Voxgig::Struct::isnode($_) }
      (ProjectNameHelpers::gp($ent, $name), defined $from ? ProjectNameHelpers::gpath($ent, $from) : undef);
    return @held && !grep { $needs{$name} eq $_ } @held;
  };
  my @means;
  for my $ent (@$found) {
    push @means, $ent unless grep { $other->($ent, $_) } keys %needs;
  }
  return \@means;
}

# An id is compared as text: the call or the record may hold it as a number.
sub _id_forms {
  my ($val) = @_;
  my $text = Voxgig::Struct::stringify($val);
  return ({ '`$LIKE`' => "^$text\$" }) if $text =~ /\A[0-9]+\z/;
  return Voxgig::Struct::T_number() & Voxgig::Struct::typify($val) ? ($val, $text) : ($val);
}

sub build_args {
  my ($self, $ctx, $op, $args) = @_;
  my $opname = $op->{name};
  my $entname = $ctx->{entity}->get_name;
  my $points = ProjectNameHelpers::gpath($ctx->{config},
    "entity.$entname.op.$opname.points");
  my $point = _pick_point($points);

  # Path AND query: a path-only read misses a query-addressed record
  # (e.g. GET /result?trace_id=), which has no path param at all.
  my $reqd = [];
  for my $kind ('params', 'query') {
    # select marks each child it reads, and the point is the shared config's.
    my $args_path = Voxgig::Struct::clone(ProjectNameHelpers::gpath($point, "args.$kind"));
    my $reqd_args = Voxgig::Struct::select($args_path,
      { 'reqd' => Voxgig::Struct::JTRUE() });
    my $names = Voxgig::Struct::transform($reqd_args, ['`$EACH`', '', '`$KEY.name`']);
    push @$reqd, @$names if Voxgig::Struct::islist($names);
  }

  my $qand = [];
  my $q = { '`$AND`' => $qand };

  my $idfrom = ProjectNameHelpers::gpath($ctx->{config}, "entity.$entname.id.from");
  $idfrom = {} unless Voxgig::Struct::ismap($idfrom);

  my @names = $args ? @{ Voxgig::Struct::keysof($args) || [] } : ();

  # With no id in the call, the entity's held id (or composite parts) stands in.
  unless (defined ProjectNameHelpers::gp($args, 'id')) {
    my $parts = ProjectNameHelpers::gpath($ctx->{config}, "entity.$entname.id.parts");
    $parts = ('list' eq $opname ? [] : ['id']) unless Voxgig::Struct::islist($parts);
    for my $part (@$parts) {
      my $pname = "$part";
      push @names, $pname
        if !grep({ $_ eq $pname } @names)
        && (_held($ctx->{match}, $pname) || _held($ctx->{data}, $pname));
    }
  }

  for my $key (@names) {
    if ('id' eq $key || grep { $_ eq $key } @$reqd) {
      my $v = ProjectNameUtilities::param_value($ctx, $ctx->{point}, $key);
      my $ka = $op->{alias} ? ProjectNameHelpers::gp($op->{alias}, $key) : undef;

      my $kf = $idfrom->{$key};

      my $qor = [];
      for my $form (_id_forms($v)) {
        push @$qor, { $key => $form };
        push @$qor, { $ka => $form } if defined $ka && !ref $ka;

        # An alternative, never a replacement: a seed keeping the parameter
        # flat is still found.
        if (defined $kf && !ref $kf && $kf ne $key) {
          my $nest = $form;
          $nest = { $_ => $nest } for reverse split /\./, $kf;
          push @$qor, $nest;
        }
      }

      push @$qand, { '`$OR`' => $qor };
    }
  }

  $q->{'`$AND`'} = $qand;
  if ($ctx->{ctrl}{explain}) {
    $ctx->{ctrl}{explain}{test} = { 'query' => $q };
  }

  return $q;
}

sub _held {
  my ($src, $key) = @_;
  return 0 unless defined $src;
  my $v = ProjectNameHelpers::gp($src, $key);
  return defined $v && "$v" ne '__UNDEFINED__';
}

1;
