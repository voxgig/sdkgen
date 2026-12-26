# ProjectName SDK utility: result_body

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/media.pm"));
require(Cwd::abs_path("$__dir/binary.pm"));
require(Cwd::abs_path("$__dir/transfer.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# What an error answer to a file point is read to.
my $ERROR_BODY_MAX = 65536;

$REGISTRY{result_body} = sub {
  my ($ctx) = @_;
  my $response = $ctx->{response};
  my $result = $ctx->{result};
  my $codec = $ctx->{utility} ? $ctx->{utility}{codec} : undef;
  my $raw = ref $codec eq 'HASH' ? $codec->{raw} : undef;
  my $kind = ProjectNameHelpers::gpath($ctx->{point}, 'response.kind');
  if ($result && $response && ref $raw eq 'CODE' && defined $kind && 'raw' eq $kind
    && !$result->{err} && !$response->{err} && ($result->{status} // 0) < 400) {
    my $err = $raw->($ctx);
    $result->{err} = $err if $err;
    return $result;
  }
  # An error answer to a file point is read to a bound, the rest cancelled.
  if ($result && $response && !$response->{err} && 400 <= ($result->{status} // 0)
    && ProjectNameHelpers::is_true(ProjectNameHelpers::gpath($ctx->{point}, 'response.binary'))
    && ref $response->{stream} eq 'CODE') {
    my $text = '';
    while (length($text) < $ERROR_BODY_MAX) {
      my $chunk = eval { $response->{stream}->() };
      last unless defined $chunk;
      $text .= ProjectNameBinary::to_bytes($chunk);
    }
    $response->{cancel}->() if ref $response->{cancel} eq 'CODE';
    $text = substr($text, 0, $ERROR_BODY_MAX);
    # A body that is not JSON is no record; the parser's own complaint about
    # it is not the caller's to read.
    my $parsed = $text =~ /\S/
      ? eval { local $SIG{__WARN__} = sub { }; Voxgig::Struct::parse_json($text) } : undef;
    $result->{body} = $parsed if defined $parsed;
    return $result;
  }
  if ($result && $response && $response->{json_func}
    && ProjectNameHelpers::rb_truthy($response->{body})) {
    $result->{body} = $response->{json_func}->();
  }
  elsif ($result && $response && $result->{err}) {
    cancel_body($response);
  }
  if ($result && $response && defined $response->{body} && !ref $response->{body}) {
    $result->{text} = $response->{body};
  }
  if ($result && $response && $response->{unreadable}) {
    my $sent = $ctx->{spec} ? $ctx->{spec}{headers} : undef;
    $result->{err} = unreadable_body($ctx, $result->{status}, $result->{headers},
      $response->{body}, $sent, $result->{err});
  }
  return $result;
};

use constant BODY_PREVIEW_LENGTH => 160;

# A body that is not JSON. An HTTP failure keeps its own error, with the
# response described; otherwise the code tells a wrong content type from
# malformed JSON.
# (ProjectNameContext $ctx, Int $status, HashRef|undef $headers, Any $text, Any $sent, Any $failed) -> Any
sub unreadable_body {
  my ($ctx, $status, $headers, $text, $sent, $failed) = @_;
  my $type = header_value($headers, 'content-type');
  my $agent = $ctx->{utility}{clean}->($ctx, header_value($sent, 'user-agent'));
  $agent = 'transport default' unless defined $agent && length $agent;
  my $detail = 'HTTP ' . (defined $status ? $status : -1) . ', content-type '
    . (length $type ? $type : 'none') . ", user-agent $agent";
  # Only text is quoted: bytes are a file's, by the model or by their type.
  $detail .= ', body: ' . _body_preview($ctx, $text)
    if defined $text && !is_binary_response($ctx->{point}, $type);

  if (defined $failed) {
    if (Scalar::Util::blessed($failed) && 'HASH' eq Scalar::Util::reftype($failed)
      && exists $failed->{msg}) {
      $failed->{msg} .= " ($detail)";
      return $failed;
    }
    return "$failed ($detail)";
  }

  if (!length $type || $type =~ /json/i) {
    return $ctx->make_error('response_json_invalid',
      "response: body is not valid JSON ($detail)");
  }
  return $ctx->make_error('response_content_type',
    "response: expected JSON, got $type ($detail)");
}

# Cleaned whole: a secret the bound would split could leave its prefix.
sub _body_preview {
  my ($ctx, $text) = @_;
  my $flat = "$text";
  utf8::decode($flat);
  $flat =~ s/\s+/ /g;
  $flat =~ s/^ | $//g;
  $flat = $ctx->{utility}{clean}->($ctx, $flat);
  $flat = defined $flat ? "$flat" : '';
  return length($flat) > BODY_PREVIEW_LENGTH
    ? substr($flat, 0, BODY_PREVIEW_LENGTH) . '...' : $flat;
}

1;
