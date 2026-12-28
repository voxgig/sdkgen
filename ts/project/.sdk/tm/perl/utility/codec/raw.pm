# ProjectName SDK body codec: raw

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../media.pm"));
require(Cwd::abs_path("$__dir/../result_body.pm"));
require(Cwd::abs_path("$__dir/../transfer.pm"));

package ProjectNameUtilities;

# A raw success body: text into the record under `$body`, and as the result's
# text; bytes only into a binary handle's read, never into the record. Answers
# an error, else undef.
# (ProjectNameContext $ctx) -> ProjectNameError|undef
sub read_raw {
  my ($ctx) = @_;
  my $response = $ctx->{response};
  my $result = $ctx->{result};
  my $transfer = $ctx->{ctrl}{transfer};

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
      my ($bytes, $err) = read_bounded($ctx, $response, max_buffer($ctx), 'binary_too_large', 1);
      return $err if $err;
      $transfer->{bytes} = $bytes;
    }
    else {
      _close_body($response->{body}, $response);
    }
    return undef;
  }

  my ($text, $err) = read_text($ctx, $response);
  return $err if $err;
  $result->{body} = { $ProjectNameUtilities::RAW_BODY => $text };
  $result->{text} = $text;
  return undef;
}

1;
