# ProjectName SDK binary feature: session-tus plugin
#
# tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
# request, appends with Upload-Offset, and reads the offset back from the
# answer. No extension is asked for.

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../utility/media.pm"));


package ProjectNameBinarySessionTus;

my $VERSION = '1.0.0';
my $APPEND_TYPE = 'application/offset+octet-stream';

# Each offset or size: digits only; undef when absent, and a true second
# answer when it does not fit a safe integer.
sub offset_of { ProjectNameUtilities::header_integer($_[0], 'upload-offset') }

sub size_of { ProjectNameUtilities::header_integer($_[0], 'upload-length') }


package ProjectNameFeaturePlugins;

sub binarySessionTus {
  return {
    name => 'session-tus',
    dialect => 'tus',
    revision => 'tus 1.0.0',
    offset_headers => sub { { 'tus-resumable' => $VERSION } },
    append_headers => sub {
      my ($offset) = @_;
      return { 'tus-resumable' => $VERSION, 'upload-offset' => "$offset",
        'content-type' => $APPEND_TYPE };
    },
    offset_of => \&ProjectNameBinarySessionTus::offset_of,
    size_of => \&ProjectNameBinarySessionTus::size_of,
  };
}

1;
