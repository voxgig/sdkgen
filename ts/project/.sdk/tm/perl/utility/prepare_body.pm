# ProjectName SDK utility: prepare_body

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
require(Cwd::abs_path("$__dir/binary.pm"));
require(Cwd::abs_path("$__dir/option.pm"));
require(Cwd::abs_path("$__dir/prepare_headers.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# A list, load or remove routed to a method with a body sends the match
# fields that body declares, never a path parameter, and never a header,
# cookie or query argument the body does not also declare as a field.
my $match_body = sub {
  my ($ctx, $fields) = @_;
  my $point = $ctx->{point};
  my $params = ProjectNameHelpers::gp($point, 'params');
  my %routed = map { defined $_ && !ref $_ ? ($_ => 1) : () }
    Voxgig::Struct::islist($params) ? @$params : ();
  for my $kind (qw(params header cookie query)) {
    my $defs = ProjectNameHelpers::gpath($point, "args.$kind");
    next unless Voxgig::Struct::islist($defs);
    for my $ad (@$defs) {
      next unless 'params' eq $kind || !ProjectNameHelpers::is_true(ProjectNameHelpers::gp($ad, 'field'));
      my $name = ProjectNameHelpers::gp($ad, 'name');
      $routed{$name} = 1 if defined $name && !ref $name;
    }
  }
  my $body = {};
  for my $name (@$fields) {
    next unless defined $name && !ref $name;
    next if '$action' eq $name || $routed{$name};
    my $val = ProjectNameHelpers::gp($ctx->{reqmatch} || {}, $name);
    $body->{$name} = $val if defined $val && !Voxgig::Struct::is_jnull($val);
  }
  return $body;
};

# The encoded body, with its content type replacing any the headers carry:
# a multipart boundary is the encoder's alone to choose. An error is
# answered as the body, for make_spec to raise.
my $encode_body = sub {
  my ($ctx, $kind, $data) = @_;
  my $codec = $ctx->{utility}{codec};
  my $encode = ref $codec eq 'HASH' ? $codec->{$kind} : undef;
  return $ctx->make_error('body_codec_missing',
    "This SDK was generated without a $kind encoder.") unless ref $encode eq 'CODE';

  my ($encoded, $err) = $encode->($ctx, $data, $ctx->{sources} || {});
  return $err if $err;

  my $headers = $ctx->{spec} ? $ctx->{spec}{headers} : undef;
  if (ref $headers eq 'HASH') {
    delete $headers->{$_} for grep { 'content-type' eq lc $_ } keys %$headers;
    $headers->{'content-type'} = $encoded->{type};
  }
  return $encoded->{body};
};

# The definition declares no body, so one goes out only where the call gives more
# than the operation's arguments. Without one, no content type is left to declare it.
my $undeclared_body = sub {
  my ($ctx, $body) = @_;
  return $body unless Voxgig::Struct::isempty($body);
  drop_headers($ctx->{spec}{headers}, 'content-type')
    if $ctx->{spec} && !grep { placed('header', 'content-type') eq $_ } own_names($ctx);
  return undef;
};

# (ProjectNameContext $ctx) -> Any
$REGISTRY{prepare_body} = sub {
  my ($ctx) = @_;
  my $kind = ProjectNameHelpers::gpath($ctx->{point}, 'body.kind') // '';
  my $body;
  if ('data' eq $ctx->{op}{input}) {
    my $refused = lift_sources($ctx);
    return $refused if $refused;

    if (is_raw_request($ctx->{point})) {
      # A caller's bare stream can be read once; it is read now, within
      # maxBuffer, so that a retry sends the same bytes. A source's stream is
      # never buffered.
      my $max = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'limit.buffer'});
      $max = 16777216 unless defined $max && !ref $max && Scalar::Util::looks_like_number($max);
      my $raw = raw_body($ctx->{sources}, $max);
      return $ctx->make_error('binary_too_large', 'A stream given as the body is read into memory '
        . 'before it is sent, and this one is longer than '
        . $ProjectNameOption::OPTION{'limit.buffer'}{path} . " ($max bytes): send it as "
        . '$client->binary->stream(...), which the binary feature streams.')
        if !defined $raw && defined ProjectNameHelpers::gp($ctx->{sources}, '$body');
      return in_memory($raw) ? $raw->data
        : is_source($raw) ? ProjectNameBodyPlan->new([$raw], $raw->type) : $raw;
    }

    $body = $ctx->{utility}{transform_request}->($ctx);
    return $encode_body->($ctx, $kind, $body) if 'form' eq $kind || 'multipart' eq $kind;
  }
  else {
    my $fields = $ctx->{point} ? ProjectNameHelpers::gp($ctx->{point}, 'fields') : undef;
    $body = $match_body->($ctx, $fields) if Voxgig::Struct::islist($fields) && @$fields;
  }
  return 'none' eq $kind ? $undeclared_body->($ctx, $body) : $body;
};

1;
