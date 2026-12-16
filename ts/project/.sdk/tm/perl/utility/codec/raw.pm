# ProjectName SDK body codec: raw

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../binary.pm"));
require(Cwd::abs_path("$__dir/../media.pm"));
require(Cwd::abs_path("$__dir/../transfer.pm"));
require(Cwd::abs_path("$__dir/../../schema.pm"));
require(Cwd::abs_path("$__dir/../option.pm"));

package ProjectNameUtilities;

my $CHUNK = 65536;

# (ProjectNameContext $ctx) -> Int
sub max_buffer {
  my ($ctx) = @_;
  my $entry = $ProjectNameOption::OPTION{'limit.buffer'};
  return numeric_option(ProjectNameOption::option($ctx, $entry),
    numeric_option(ProjectNameOption::walk(ProjectNameSchema::optspec(), $entry->{path}), 16777216));
}

sub _too_large {
  my ($ctx, $code, $max, $declared) = @_;
  return $ctx->make_error($code, 'response: body ' . (defined $declared
    ? "of $declared bytes exceeds" : 'is longer than') . ' '
    . $ProjectNameOption::OPTION{'limit.buffer'}{path} . " ($max bytes)");
}

sub _close_body {
  my ($body, $response) = @_;
  close($body) if ref $body && Scalar::Util::openhandle($body);
  $response->{cancel}->()
    if 'HASH' eq (Scalar::Util::reftype($response) // '') && ref $response->{cancel} eq 'CODE';
  return;
}

# The whole body, refused past the bound: by its declared length before a
# byte is read, else by the count as it arrives. A file is held to its
# declared length as well, and a failed read of it is the SDK's. A body is a
# string, a filehandle, or a coderef answering the next chunk and undef at
# the end. Answers (bytes, undef) or (undef, error).
# (ProjectNameContext $ctx, ProjectNameResponse|undef $response, Int $max, Str $code, Bool $file) -> (Str|undef, ProjectNameError|undef)
sub read_bounded {
  my ($ctx, $response, $max, $code, $file) = @_;
  my $body = defined $response->{stream} ? $response->{stream} : $response->{body};
  my ($length, $unfit) = header_integer($response->{headers}, 'content-length');

  if ($unfit || (defined $length && $max < $length)) {
    _close_body($body, $response);
    return (undef, _too_large($ctx, $code, $max, $length));
  }

  my $next;
  if (ref $body eq 'CODE') {
    $next = $body;
  }
  elsif (ref $body && Scalar::Util::openhandle($body)) {
    binmode($body);
    $next = sub {
      my $n = read($body, my $chunk, $CHUNK);
      return $n ? $chunk : undef;
    };
  }
  else {
    my $whole = defined $body && !ref $body ? $body : '';
    $next = sub { my $c = $whole; $whole = undef; return $c };
  }

  my $out = '';
  while (1) {
    my $chunk = eval { $next->() };
    if (my $err = $@) {
      _close_body($body, $response);
      return (undef, $file ? body_failure($ctx, $err, length $out, $length) : $err);
    }
    last unless defined $chunk;
    $out .= ProjectNameBinary::to_bytes($chunk);
    my $over = $max < length $out ? _too_large($ctx, $code, $max)
      : $file ? length_failure($ctx, length $out, $length, 0) : undef;
    if ($over) {
      _close_body($body, $response);
      return (undef, $over);
    }
  }
  my $short = $file ? length_failure($ctx, length $out, $length, 1) : undef;
  return $short ? (undef, $short) : ($out, undef);
}

# A raw success body: text into the record under `$body`, and as the result's
# text; bytes only into a binary handle's read, never into the record. Answers
# an error, else undef.
# (ProjectNameContext $ctx) -> ProjectNameError|undef
sub read_raw {
  my ($ctx) = @_;
  my $response = $ctx->{response};
  my $result = $ctx->{result};
  my $transfer = $ctx->{ctrl}{transfer};
  my $max = max_buffer($ctx);

  if (ProjectNameHelpers::is_true(
    ProjectNameHelpers::gpath($ctx->{point}, 'response.binary'))) {
    $result->{body} = undef;
    if (ref $transfer eq 'HASH' && ref $transfer->{receive} eq 'CODE') {
      my $ok = eval { $transfer->{receive}->($ctx, $response); 1 };
      return $ok ? undef : $@;
    }
    elsif (ref $transfer eq 'HASH' && 'read' eq ($transfer->{direction} // '')) {
      # A file is a 200's body; any other answer is its status's error.
      my $refused = 200 != ($response->{status} // 0)
        ? $ctx->make_error('request_status', "request: $response->{status}: "
          . ($response->{status_text} // ''))
        : eval { answered_file($ctx, $response->{headers}, 1); undef } // $@;
      if ($refused) {
        _close_body($response->{body}, $response);
        return $refused;
      }
      my ($bytes, $err) = read_bounded($ctx, $response, $max, 'binary_too_large', 1);
      return $err if $err;
      $transfer->{bytes} = $bytes;
    }
    else {
      _close_body($response->{body}, $response);
    }
    return undef;
  }

  my ($bytes, $err) = read_bounded($ctx, $response, $max, 'response_too_large');
  return $err if $err;
  utf8::decode($bytes);
  $result->{body} = { $ProjectNameUtilities::RAW_BODY => $bytes };
  $result->{text} = $bytes;
  return undef;
}

1;
