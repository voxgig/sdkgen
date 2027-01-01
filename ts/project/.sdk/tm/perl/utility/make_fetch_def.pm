# ProjectName SDK utility: make_fetch_def

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../core/result.pm"));
require(Cwd::abs_path("$__dir/media.pm"));
require(Cwd::abs_path("$__dir/binary.pm"));
require(Cwd::abs_path("$__dir/param.pm"));
require(Cwd::abs_path("$__dir/plain.pm"));
require(Cwd::abs_path("$__dir/prepare_headers.pm"));
require(Cwd::abs_path("$__dir/transfer.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# A body streamed from its sources, as the transport contract's request
# reader: a coderef answering the next chunk, undef at the end, which
# HTTP::Tiny takes as `content`. Sized where every part is, and opened again
# for another attempt only where every source can be read again.
sub _plan_body {
  my ($ctx, $plan, $fetchdef) = @_;
  $fetchdef->{body} = $plan->open($ctx);
  my $headers = Voxgig::Struct::ismap($fetchdef->{headers}) ? $fetchdef->{headers} : {};
  my %kept = map { ($_ => $headers->{$_}) } grep { 'content-length' ne lc $_ } keys %$headers;
  my $size = $plan->size;
  $kept{'content-length'} = "$size" if defined $size;
  $fetchdef->{headers} = \%kept;
  $fetchdef->{reopen} = sub { $plan->open($ctx) } if $plan->replayable;
  return;
}

# The refusal of a value that the URL or a header has no text for, by the name its
# call gives it. A GraphQL operation's parameters travel in its body.
# (ProjectNameContext $ctx, ProjectNameSpec $spec) -> ProjectNameError|undef
sub _refused_text {
  my ($ctx, $spec) = @_;
  my $point = $ctx->{point};
  my $held = sub { return @{ Voxgig::Struct::items($_[0]) || [] } };
  my @given = map { [given_name($ctx, $_->[0], _param_alias($point, $_->[0])), $_->[1]] }
    'graphql' eq (ProjectNameHelpers::gp($point, 'kind') // '') ? () : $held->($spec->{params});
  for my $pair ($held->($spec->{query})) {
    my ($wire, $val) = @$pair;
    my ($name, $style) = map { ProjectNameHelpers::gp(query_arg($point, $wire), $_) } qw(name style);
    push @given, [given_name($ctx, $name // $wire, $wire), $val, 'deepObject' eq ($style // '')];
  }
  push @given, map { [@$_[0, 2]] } map { carried_args($ctx, $_) } qw(header cookie);
  push @given, map { $held->(name_map($_)) } ref $ctx->{ctrl} ? $ctx->{ctrl}{headers} : undef, $spec->{headers};

  for my $arg (@given) {
    my ($place, $kind) = textless($arg->[1], [$arg->[0]], 0, $arg->[2]);
    next unless defined $kind;
    # The error holds a copy of the headers, which one that holds itself would never end.
    $spec->{headers} = plain($spec->{headers});
    return $ctx->make_error('request_param_encode',
      'the value of "' . join('.', @$place) . "\" has no text ($kind)");
  }
  return undef;
}

# A server may refuse a content type without a body. None does for a GET or a
# HEAD, which keep the client's, and a call that passes a type itself keeps it.
sub _drop_unused_type {
  my ($ctx, $spec) = @_;
  my $body = $spec->{body};
  return if defined $body && !Voxgig::Struct::is_none($body) && !Voxgig::Struct::is_jnull($body);
  return if grep { $_ eq ($spec->{method} // '') } 'GET', 'HEAD';
  drop_headers($spec->{headers}, 'content-type')
    unless grep { placed('header', 'content-type') eq $_ } own_names($ctx);
  return;
}

$REGISTRY{make_fetch_def} = sub {
  my ($ctx) = @_;
  my $spec = $ctx->{spec};
  return (undef, $ctx->make_error('fetchdef_no_spec',
    'Expected context spec property to be defined.')) unless $spec;

  $ctx->{result} = ProjectNameResult->new({}) unless $ctx->{result};
  $spec->{step} = 'prepare';

  # A hook may have set these.
  $spec->{$_} = plain($spec->{$_}) for qw(params query);

  my $refused = _refused_text($ctx, $spec);
  return (undef, $refused) if $refused;

  my ($url, $err) = $ctx->{utility}{make_url}->($ctx);
  return (undef, $err) if $err;

  $spec->{url} = $url;
  _drop_unused_type($ctx, $spec);

  my $fetchdef = {
    'url' => $url,
    'method' => $spec->{method},
    'headers' => $spec->{headers},
  };
  my $transfer = transfer_of($ctx);
  $fetchdef->{transfer} = $transfer if ref $transfer eq 'HASH';

  # The core read, without the binary feature, asks for the bytes as stored.
  if (ref $transfer eq 'HASH' && 'read' eq ($transfer->{direction} // '')
    && ref $transfer->{receive} ne 'CODE') {
    my $headers = Voxgig::Struct::ismap($fetchdef->{headers}) ? $fetchdef->{headers} : {};
    $fetchdef->{headers} = { (map { ($_ => $headers->{$_}) }
      grep { 'accept-encoding' ne lc $_ } keys %$headers), 'accept-encoding' => 'identity' };
  }
  $fetchdef->{signal} = $ctx->{ctrl}{signal} if defined $ctx->{ctrl}{signal};

  my $body = $spec->{body};
  if (Scalar::Util::blessed($body) && $body->isa('ProjectNameBodyPlan')) {
    return (undef, $ctx->make_error('binary_source_spent', 'A stream source is read once, and '
      . 'this one has been: build a new one to send it again.')) if $body->spent;
    _plan_body($ctx, $body, $fetchdef);
  }
  elsif (ProjectNameHelpers::given($body)) {
    my ($sent, $refused) = request_body($ctx->{point}, $body);
    if (defined $refused) {
      # The error holds a copy of the body, which one that holds itself would never end.
      $spec->{body} = plain($body);
      return (undef, $ctx->make_error('request_body_encode', $refused));
    }
    $fetchdef->{body} = $sent;
  }

  return ($fetchdef, undef);
};

1;
