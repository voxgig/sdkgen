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

# Each offset or size: digits only, undef when absent, $UNFIT past a safe integer.
sub offset_of { ProjectNameUtilities::stated_integer($_[0], 'upload-offset') }

sub size_of { ProjectNameUtilities::stated_integer($_[0], 'upload-length') }

sub offset_headers { return { 'tus-resumable' => $VERSION } }

sub append_headers {
  my ($offset) = @_;
  return { 'tus-resumable' => $VERSION, 'upload-offset' => "$offset", 'content-type' => $APPEND_TYPE };
}

sub asked {
  my ($method, $headers) = @_;
  return { phase => 'append', offset => offset_of($headers) } if 'PATCH' eq $method;
  return { phase => 'HEAD' eq $method ? 'offset' : 'abandon' };
}

sub answer {
  my ($made) = @_;
  my $headers = offset_headers();
  $headers->{'upload-offset'} = "$made->{offset}" unless 'abandon' eq $made->{phase};
  $headers->{'upload-length'} = "$made->{size}" if 'offset' eq $made->{phase} && defined $made->{size};
  return { status => 'offset' eq $made->{phase} ? 200 : 204, headers => $headers };
}


package ProjectNameFeaturePlugins;

sub binarySessionTus {
  return {
    name => 'session-tus',
    dialect => 'tus',
    revision => 'tus 1.0.0',
    offset_headers => \&ProjectNameBinarySessionTus::offset_headers,
    append_headers => \&ProjectNameBinarySessionTus::append_headers,
    offset_of => \&ProjectNameBinarySessionTus::offset_of,
    size_of => \&ProjectNameBinarySessionTus::size_of,
    link => {
      signals => 0,
      offset => sub { { method => 'HEAD', headers => ProjectNameBinarySessionTus::offset_headers() } },
      append => sub { { method => 'PATCH', headers => ProjectNameBinarySessionTus::append_headers($_[0]) } },
      abandon => sub { { method => 'DELETE', headers => ProjectNameBinarySessionTus::offset_headers() } },
      told => sub {
        my ($said) = @_;
        return { offset => ProjectNameBinarySessionTus::offset_of($said->{headers}),
          size => ProjectNameBinarySessionTus::size_of($said->{headers}) };
      },
      far => {
        asked => \&ProjectNameBinarySessionTus::asked,
        answer => \&ProjectNameBinarySessionTus::answer,
      },
    },
  };
}

1;
