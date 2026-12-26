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
require(Cwd::abs_path("$__dir/prepare_headers.pm"));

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

# A server may refuse a content type without a body. A GET, where none does,
# keeps the client's, and a call that passes a type itself keeps its own.
sub _drop_unused_type {
  my ($ctx, $spec) = @_;
  my $body = $spec->{body};
  return if defined $body && !Voxgig::Struct::is_none($body) && !Voxgig::Struct::is_jnull($body);
  return unless 'DELETE' eq ($spec->{method} // '')
    || 'none' eq (ProjectNameHelpers::gpath($ctx->{point}, 'body.kind') // '');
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

  my ($url, $err) = $ctx->{utility}{make_url}->($ctx);
  return (undef, $err) if $err;

  $spec->{url} = $url;
  _drop_unused_type($ctx, $spec);

  my $fetchdef = {
    'url' => $url,
    'method' => $spec->{method},
    'headers' => $spec->{headers},
  };
  $fetchdef->{transfer} = $ctx->{transfer} if ref $ctx->{transfer} eq 'HASH';

  # The core read, without the binary feature, asks for the bytes as stored.
  my $transfer = $ctx->{transfer};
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
  elsif (defined $body && !Voxgig::Struct::is_none($body) && !Voxgig::Struct::is_jnull($body)) {
    $fetchdef->{body} = request_body($ctx->{point}, $body);
  }

  return ($fetchdef, undef);
};

1;
