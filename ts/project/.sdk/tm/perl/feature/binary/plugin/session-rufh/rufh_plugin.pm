# ProjectName SDK binary feature: session-rufh plugin
#
# "Resumable Uploads for HTTP", pinned to draft-ietf-httpbis-resumable-upload-16
# (interop version 11): appends carry Upload-Offset and Upload-Complete, the
# last one true, and a server's Upload-Limit max-append-size bounds each.

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../utility/media.pm"));


package ProjectNameBinarySessionRufh;

my $REVISION = 'draft-ietf-httpbis-resumable-upload-16';
my $INTEROP_VERSION = '11';
my $APPEND_TYPE = 'application/partial-upload';

# A header's value without the parameters a structured field may carry.
sub bare_item {
  my ($headers, $name) = @_;
  my ($item) = split /;/, ProjectNameUtilities::header_value($headers, $name), 2;
  $item //= '';
  $item =~ s/\A\s+|\s+\z//g;
  return $item;
}

# Each offset or size: digits only, undef when absent, $UNFIT past a safe integer.
sub integer_of {
  my ($headers, $name) = @_;
  return ProjectNameUtilities::stated_integer({ $name => bare_item($headers, $name) }, $name);
}

sub offset_of { integer_of($_[0], 'upload-offset') }

sub size_of { integer_of($_[0], 'upload-length') }

# Upload-Complete is a structured boolean; anything else says nothing.
sub complete_of {
  my ($headers) = @_;
  my $text = bare_item($headers, 'upload-complete');
  return '?1' eq $text ? 1 : '?0' eq $text ? 0 : undef;
}

# Upload-Limit is a structured dictionary; only max-append-size bounds an append.
sub limit_of {
  my ($headers) = @_;
  for my $item (split /,/, ProjectNameUtilities::header_value($headers, 'upload-limit')) {
    next unless $item =~ /\A\s*max-append-size\s*=\s*(\d+)\s*(?:;.*)?\z/;
    my $n = $1;
    return 0 + $n if ProjectNameUtilities::safe_digits($n) && 0 < $n;
  }
  return undef;
}

sub offset_headers { return { 'upload-draft-interop-version' => $INTEROP_VERSION } }

sub append_headers {
  my ($offset, $last) = @_;
  return { 'upload-draft-interop-version' => $INTEROP_VERSION,
    'upload-offset' => "$offset", 'upload-complete' => ($last ? '?1' : '?0'),
    'content-type' => $APPEND_TYPE };
}

sub told {
  my ($headers) = ($_[0]->{headers});
  return { offset => offset_of($headers), size => size_of($headers),
    limit => scalar limit_of($headers), complete => scalar complete_of($headers) };
}

sub asked {
  my ($method, $headers) = @_;
  return { phase => 'append', offset => offset_of($headers) } if 'PATCH' eq $method;
  return { phase => 'HEAD' eq $method ? 'offset' : 'abandon' };
}

sub answer {
  my ($made) = @_;
  my $headers = offset_headers();
  @$headers{qw(upload-offset upload-complete)} = ("$made->{offset}", $made->{complete} ? '?1' : '?0')
    unless 'abandon' eq $made->{phase};
  $headers->{'upload-length'} = "$made->{size}" if 'offset' eq $made->{phase} && defined $made->{size};
  return { status => 'append' eq $made->{phase} && $made->{complete} ? 200 : 204, headers => $headers };
}


package ProjectNameFeaturePlugins;

sub binarySessionRufh {
  return {
    name => 'session-rufh',
    dialect => 'ietf',
    revision => $REVISION,
    offset_headers => \&ProjectNameBinarySessionRufh::offset_headers,
    append_headers => sub { ProjectNameBinarySessionRufh::append_headers(@_[0, 2]) },
    offset_of => \&ProjectNameBinarySessionRufh::offset_of,
    size_of => \&ProjectNameBinarySessionRufh::size_of,
    limit_of => \&ProjectNameBinarySessionRufh::limit_of,
    complete_of => \&ProjectNameBinarySessionRufh::complete_of,
    link => {
      signals => 1,
      offset => sub { { method => 'HEAD', headers => ProjectNameBinarySessionRufh::offset_headers() } },
      append => sub {
        my ($offset, $length, $size, $last) = @_;
        return { method => 'PATCH', headers => ProjectNameBinarySessionRufh::append_headers($offset, $last) };
      },
      abandon => sub { { method => 'DELETE', headers => ProjectNameBinarySessionRufh::offset_headers() } },
      told => \&ProjectNameBinarySessionRufh::told,
      far => {
        asked => \&ProjectNameBinarySessionRufh::asked,
        answer => \&ProjectNameBinarySessionRufh::answer,
      },
    },
  };
}

1;
