# ProjectName SDK cache feature
#
# Response caching for safe (read) requests, per client: see the features
# reference for the key, the write invalidation and the Cache-Control rules.

use strict;
use warnings;

use B ();
use File::Basename ();
use Cwd ();
use Scalar::Util ();
use Digest::SHA ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));
require(Cwd::abs_path("$__dir/../utility/media.pm"));
require(Cwd::abs_path("$__dir/../utility/plain.pm"));
require(Cwd::abs_path("$__dir/../utility/transfer.pm"));
require(Cwd::abs_path("$__dir/../utility/origin.pm"));

package ProjectNameCacheFeature;

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'cache';
  # Inactive until init (feature_init only fires init when active).
  $self->{active} = 0;
  $self->{client} = undef;
  $self->{options} = {};
  $self->{store} = {};
  # Perl hashes are unordered: keep an explicit insertion-order list so
  # eviction can drop the oldest entry first.
  $self->{order} = [];
  # The total of the entries' sizes.
  $self->{size} = 0;
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{client} = $ctx->{client};
  $self->{options} = Voxgig::Struct::ismap($options) ? $options : {};
  $self->{active} = ProjectNameHelpers::is_true($self->{options}{active});

  return unless $self->{active};

  $self->{store} = {};
  $self->{order} = [];
  $self->{size} = 0;
  $self->{secret} = ProjectNameHelpers::random_bytes(32);

  my $feature = $self;
  my $utility = $ctx->{utility};
  my $inner = $utility->{fetcher};

  # A request to another origin is not the API's to keep.
  $utility->{fetcher} = sub {
    my ($fctx, $fullurl, $fetchdef) = @_;
    return $inner->($fctx, $fullurl, $fetchdef)
      if defined ProjectNameUtilities::bare_of($fctx, $fullurl, $fetchdef);
    return $feature->through($fctx, $fullurl, $fetchdef, $inner);
  };
  return;
}

sub through {
  my ($self, $ctx, $url, $fetchdef, $inner) = @_;
  my $method = Voxgig::Struct::ismap($fetchdef) && defined $fetchdef->{method}
    ? uc("$fetchdef->{method}") : 'GET';
  my $methods = $self->{options}{methods} || ['GET'];

  unless (grep { uc("$_") eq $method } @$methods) {
    return $inner->($ctx, $url, $fetchdef) if $method eq 'GET' || $method eq 'HEAD';
    my @out;
    my $done = eval { @out = $inner->($ctx, $url, $fetchdef); 1 };
    my $failure = $@;
    $self->_invalidate($url);
    die $failure unless $done;
    return @out;
  }

  # A link to a file is good for a while, and may be good once: a stored one
  # would answer the call that asks for a fresh one.
  if (defined ProjectNameHelpers::gp($ctx->{point}, 'links')) {
    $self->_track('bypass');
    return $inner->($ctx, $url, $fetchdef);
  }

  my $headers = Voxgig::Struct::ismap($fetchdef) ? $fetchdef->{headers} : undef;
  my $key = "$method $url " . $self->_digest($ctx, $headers);
  my $now = $self->_now;
  $self->_drop($key) if exists $self->{store}{$key} && $self->{store}{$key}{expiry} <= $now;
  my $hit = $self->{store}{$key};

  if (defined $hit) {
    $self->_track('hit');
    return (_replay($hit->{snapshot}, _cache_body($hit->{snapshot})), undef);
  }

  my ($res, $err) = $inner->($ctx, $url, $fetchdef);

  my $ttl = 0;
  if (!defined $err && $self->_cacheable($res)) {
    $ttl = _cache_lifetime($res->{headers},
      defined $self->{options}{ttl} ? $self->{options}{ttl} : 5000);
  }

  if ($ttl > 0) {
    my $given;
    my $told = ProjectNameUtilities::gives_text($res);
    if (ref $res->{json} eq 'CODE' && ProjectNameUtilities::has_body($res)) {
      my $failed;
      {
        local $@;
        $failed = $@ unless eval { $given = $res->{json}->(); 1 };
      }
      if (defined $failed) {
        # Not stored: the operation meets the failure.
        $self->_track('bypass');
        return ({ %$res, 'json' => sub { die $failed } }, undef);
      }
    }
    else {
      ProjectNameUtilities::cancel_body($res);
    }
    my ($snapshot, $data) = _snapshot($res, $given, $told);
    my $size = _cache_size($snapshot);
    if ($size > $self->_size_max) {
      $self->_track('bypass');
    }
    else {
      $self->_put($key, { 'expiry' => $now + $ttl, 'scope' => _cache_scope($url),
        'size' => $size, 'snapshot' => $snapshot });
      $self->_track('miss');
    }
    return (_replay($snapshot, $data), undef);
  }

  $self->_track('bypass');
  return ($res, $err);
}

# A header that a feature writes anew for each call is no part of the request.
sub _digest {
  my ($self, $ctx, $headers) = @_;
  my %percall = map { $_ => 1 } @{ $ctx->{out}{percall} || [] };
  my @pairs;
  if (Voxgig::Struct::ismap($headers)) {
    for my $name (keys %$headers) {
      next if !defined $headers->{$name} || $percall{$name};
      push @pairs, [lc($name), ProjectNameUtilities::header_text($name, $headers->{$name})];
    }
  }
  my $text = join('', map { "$_->[0]:$_->[1]\n" }
    sort { $a->[0] cmp $b->[0] || $a->[1] cmp $b->[1] } @pairs);
  return Digest::SHA::hmac_sha256_hex($text, $self->{secret});
}

sub _invalidate {
  my ($self, $url) = @_;
  my $path = _cache_scope($url);
  my $collection = _cache_parent($path);
  for my $key (keys %{ $self->{store} }) {
    my $scope = $self->{store}{$key}{scope};
    $self->_drop($key) if _cache_under($scope, $path) || $scope eq $collection;
  }
  return;
}

sub _put {
  my ($self, $key, $entry) = @_;
  $self->_drop($key);
  my $max = defined $self->{options}{max} ? $self->{options}{max} : 256;
  while (@{ $self->{order} }
      && (@{ $self->{order} } >= $max || $self->{size} + $entry->{size} > $self->_size_max)) {
    $self->_drop($self->{order}[0]);
  }
  push @{ $self->{order} }, $key;
  $self->{store}{$key} = $entry;
  $self->{size} += $entry->{size};
  return;
}

sub _drop {
  my ($self, $key) = @_;
  return unless exists $self->{store}{$key};
  $self->{size} -= delete($self->{store}{$key})->{size};
  $self->{order} = [grep { $_ ne $key } @{ $self->{order} }];
  return;
}

# No text where the store may hold no entry.
sub _size_max {
  my ($self) = @_;
  return -1 if defined $self->{options}{max} && $self->{options}{max} < 1;
  my $size = $self->{options}{size};
  my $max = Voxgig::Struct::ismap($size) ? $size->{max} : undef;
  return defined $max ? $max : 33554432;
}

# The configured ttl capped by the response's Cache-Control; zero when the
# response may not be stored.
sub _cache_lifetime {
  my ($headers, $ttl) = @_;
  my $control = '';
  $headers = {} unless Voxgig::Struct::ismap($headers);
  for my $name (keys %$headers) {
    $control = lc("$headers->{$name}") if lc($name) eq 'cache-control';
  }
  my $life = $ttl;
  for my $part (split /,/, $control) {
    (my $directive = $part) =~ s/^\s+|\s+$//g;
    return 0 if grep { $_ eq $directive } ('no-store', 'private', 'no-cache');
    if ($directive =~ /^max-age\s*=\s*"?(\d+)"?$/) {
      $life = $1 * 1000 if $1 * 1000 < $life;
    }
  }
  return $life;
}

sub _cache_scope {
  my ($url) = @_;
  my ($scope) = split /[?#]/, "$url", 2;
  $scope = '' unless defined $scope;
  $scope =~ s{/+$}{};
  return $scope;
}

sub _cache_parent {
  my ($scope) = @_;
  my $scheme = index($scope, '://');
  my $root = $scheme < 0 ? 0 : index($scope, '/', $scheme + 3);
  return $scope if $root < 0;
  my $cut = rindex($scope, '/');
  return substr($scope, 0, $cut < $root ? $root : $cut);
}

sub _cache_under {
  my ($scope, $prefix) = @_;
  return $scope eq $prefix || index($scope, "$prefix/") == 0;
}

# A body the transport could not read as JSON passes through, for the operation to report.
# A body that declares another type than JSON, or is too long, passes by unread.
# An answer that says when to ask again is none for the request that does.
sub _cacheable {
  my ($self, $res) = @_;
  return 0 unless Voxgig::Struct::ismap($res);
  return 0 if $res->{unreadable};
  my $status = $res->{status};
  return 0 unless defined $status && !ref($status)
    && Scalar::Util::looks_like_number($status);
  return 0 unless $status >= 200 && $status < 300;
  return 0 if 202 == $status && '' ne ProjectNameUtilities::header_value($res->{headers}, 'retry-after');
  my $body = $res->{body};
  return 0 if defined $body && !ref $body && length($body) > $self->_size_max;
  return _json($res);
}

sub _json {
  my ($res) = @_;
  my $type = ProjectNameUtilities::header_value($res->{headers}, 'content-type');
  return '' eq $type || ProjectNameUtilities::is_json_media($type);
}

# Whether two bodies are the same in kind, in value and in order. An object is
# the same only as itself.
sub _cache_same {
  my ($x, $y) = @_;
  return !defined $x && !defined $y if !defined $x || !defined $y;
  return 0 if ref $x ne ref $y;
  if ('HASH' eq ref $x) {
    # A tied hash has an order, a plain one has none.
    my $ordered = tied %$x && tied %$y;
    return 0 if $ordered && ref(tied %$x) ne ref(tied %$y);
    my @names = keys %$x;
    my @others = $ordered ? keys %$y : grep { exists $y->{$_} } @names;
    return 0 if @names != @others || @names != keys %$y;
    for my $i (0 .. $#names) {
      return 0 if $names[$i] ne $others[$i]
        || !_cache_same($x->{$names[$i]}, $y->{$names[$i]});
    }
    return 1;
  }
  if ('ARRAY' eq ref $x) {
    return 0 if @$x != @$y;
    for my $i (0 .. $#$x) {
      return 0 unless _cache_same($x->[$i], $y->[$i]);
    }
    return 1;
  }
  return Scalar::Util::refaddr($x) == Scalar::Util::refaddr($y) if ref $x;
  my $kinds = B::SVf_IOK() | B::SVf_NOK() | B::SVf_POK();
  my $kind = $kinds & B::svref_2object(\$x)->FLAGS;
  return 0 if $kind != ($kinds & B::svref_2object(\$y)->FLAGS) || $x ne $y;
  return B::SVf_POK() == $kind || $x == $y;
}

# What the store keeps of a response, and the body of this answer. It keeps
# the text where reading it gives what the answer's json gave, else a copy of
# those values.
sub _snapshot {
  my ($res, $given, $told) = @_;
  my $body = $res->{body};
  my $snapshot = {
    'status' => $res->{status},
    'statusText' => $res->{statusText},
    'headers' => Voxgig::Struct::ismap($res->{headers}) ? { %{ $res->{headers} } } : {},
    'text' => defined $body && !ref $body ? $body : undef,
    'url' => $res->{url},
    'empty' => !ProjectNameUtilities::has_body($res),
    'valued' => 0,
    'data' => undef,
  };
  if (defined $snapshot->{text}) {
    return ($snapshot, $given) if $told;
    my $data = _cache_body($snapshot);
    return ($snapshot, $data) if _cache_same($data, $given);
  }
  $snapshot->{valued} = 1;
  $snapshot->{data} = Voxgig::Struct::clone($given);
  return ($snapshot, _cache_body($snapshot));
}

# A body of one answer's own, read as the transport reads one.
sub _cache_body {
  my ($snapshot) = @_;
  return Voxgig::Struct::clone($snapshot->{data}) if $snapshot->{valued};
  my $data;
  if ($snapshot->{text} =~ /\S/) {
    local $@;
    eval { $data = Voxgig::Struct::parse_json(ProjectNameUtilities::json_text($snapshot->{text})); 1 };
  }
  return $data;
}

sub _cache_size {
  my ($snapshot) = @_;
  my $size = defined $snapshot->{text} ? length($snapshot->{text}) : 0;
  $size += length(Voxgig::Struct::jsonify($snapshot->{data}, { 'indent' => 0 })) if $snapshot->{valued};
  return $size;
}

# The text the transport read, or a stream when it read none: a replay offers
# no text the original did not.
sub _replay {
  my ($snapshot, $data) = @_;
  my $body = $snapshot->{text};
  if (!defined $body && !$snapshot->{empty}) {
    open(my $unread, '<', \'not-used');
    $body = $unread;
  }
  return {
    'status' => $snapshot->{status},
    'statusText' => $snapshot->{statusText},
    'body' => $body,
    'json' => sub { $data },
    'headers' => { %{ $snapshot->{headers} } },
    # Where the answer came from, which the cost feature checks before it reads a price.
    defined $snapshot->{url} && !ref $snapshot->{url} ? ('url' => $snapshot->{url}) : (),
  };
}

sub _now {
  my ($self) = @_;
  my $now = $self->{options}{now};
  return $now->() if ref $now eq 'CODE';
  return ProjectNameHelpers::now_ms();
}

sub _track {
  my ($self, $kind) = @_;
  my $track = $self->{client}{_cache};
  if (!$track) {
    $track = { 'hit' => 0, 'miss' => 0, 'bypass' => 0 };
    $self->{client}{_cache} = $track;
  }
  $track->{$kind} += 1;
  return;
}

1;
