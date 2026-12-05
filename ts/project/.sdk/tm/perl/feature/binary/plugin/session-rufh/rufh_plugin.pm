# ProjectName SDK binary feature: session-rufh plugin
#
# "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-15
# (interop version 10): appends carry Upload-Offset and Upload-Complete, the
# last one true, and a server's Upload-Limit max-append-size bounds each.

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../utility/media.pm"));


package ProjectNameBinarySessionRufh;

my $REVISION = 'draft-ietf-httpbis-resumable-upload-15';
my $INTEROP_VERSION = '10';
my $APPEND_TYPE = 'application/partial-upload';

# Each offset or size: digits only; undef when absent, and a true second
# answer when it does not fit a safe integer.
sub offset_of { ProjectNameUtilities::header_integer($_[0], 'upload-offset') }

sub size_of { ProjectNameUtilities::header_integer($_[0], 'upload-length') }

# Upload-Complete is a structured boolean; anything else says nothing.
sub complete_of {
  my ($headers) = @_;
  my $text = ProjectNameUtilities::header_value($headers, 'upload-complete');
  $text =~ s/\A\s+|\s+\z//g;
  return '?1' eq $text ? 1 : '?0' eq $text ? 0 : undef;
}

# Upload-Limit is a structured dictionary; only max-append-size bounds an append.
sub limit_of {
  my ($headers) = @_;
  for my $item (split /,/, ProjectNameUtilities::header_value($headers, 'upload-limit')) {
    next unless $item =~ /\A\s*max-append-size\s*=\s*(\d+)\s*\z/;
    my $n = $1;
    return 0 + $n if ProjectNameUtilities::safe_digits($n) && 0 < $n;
  }
  return undef;
}


package ProjectNameFeaturePlugins;

sub binarySessionRufh {
  return {
    name => 'session-rufh',
    dialect => 'ietf',
    revision => $REVISION,
    offset_headers => sub { { 'upload-draft-interop-version' => $INTEROP_VERSION } },
    append_headers => sub {
      my ($offset, $length, $last) = @_;
      return { 'upload-draft-interop-version' => $INTEROP_VERSION,
        'upload-offset' => "$offset", 'upload-complete' => ($last ? '?1' : '?0'),
        'content-type' => $APPEND_TYPE };
    },
    offset_of => \&ProjectNameBinarySessionRufh::offset_of,
    size_of => \&ProjectNameBinarySessionRufh::size_of,
    limit_of => \&ProjectNameBinarySessionRufh::limit_of,
    complete_of => \&ProjectNameBinarySessionRufh::complete_of,
  };
}

1;
