# ProjectName SDK binary feature: session-google plugin
#
# Google's resumable upload: ranges put to the URL that opening one answers. Its
# status says whether the file is there, and a header how much of it is until then.

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../utility/media.pm"));


package ProjectNameBinarySessionGoogle;

my $REVISION = 'google resumable upload';
my $PARTIAL = 308;
# Each append but the last is a multiple of this.
my $GRAIN = 262144;

# How many bytes are held: none where the answer names no range.
sub offset_of {
  my ($headers) = @_;
  my $range = ProjectNameUtilities::header_value($headers, 'range');
  return 0 if '' eq $range;
  my ($last) = $range =~ /\A\s*bytes=0-(\d+)\s*\z/ai;
  return defined $last && ProjectNameUtilities::safe_digits($last) && $last < $ProjectNameUtilities::MAX_SAFE
    ? 1 + $last : $ProjectNameUtilities::UNFIT;
}

sub told {
  my ($said) = @_;
  my ($phase, $status) = @$said{qw(phase status)};
  return { offset => scalar offset_of($said->{headers}), complete => 0 } if $PARTIAL == $status;
  return {} unless 200 == $status || 201 == $status;
  return { offset => ('offset' eq $phase ? $said->{size} : undef), complete => 1 };
}

sub offset {
  my ($size) = @_;
  return { method => 'PUT', headers => { 'content-length' => '0', 'content-range' => 'bytes */' . ($size // '') } };
}

sub append {
  my ($offset, $length, $size) = @_;
  my $range = 0 == $length ? '*' : $offset . '-' . ($offset + $length - 1);
  return { method => 'PUT', headers => { 'content-range' => "bytes $range/" . ($size // '') } };
}

sub asked {
  my ($method, $headers) = @_;
  return { phase => 'abandon' } if 'DELETE' eq $method;
  my $range = ProjectNameUtilities::header_value($headers, 'content-range');
  my ($from) = $range =~ /\Abytes (\d+)/a;
  return { phase => 'offset' } if !defined $from && $range !~ m{/0\z};
  return { phase => 'append', offset => 0 + ($from // 0) };
}

sub answer {
  my ($made) = @_;
  return { status => 499 } if 'abandon' eq $made->{phase};
  return { status => 200, json => $made->{record} } if $made->{complete};
  return { status => $PARTIAL,
    headers => ($made->{offset} ? { range => 'bytes=0-' . ($made->{offset} - 1) } : {}) };
}


package ProjectNameFeaturePlugins;

sub binarySessionGoogle {
  return {
    name => 'session-google',
    dialect => 'google',
    revision => $REVISION,
    link => {
      signals => 1,
      grain => $GRAIN,
      sized => 1,
      partial => [$PARTIAL],
      offset => \&ProjectNameBinarySessionGoogle::offset,
      append => \&ProjectNameBinarySessionGoogle::append,
      abandon => sub { { method => 'DELETE', headers => { 'content-length' => '0' } } },
      told => \&ProjectNameBinarySessionGoogle::told,
      far => {
        asked => \&ProjectNameBinarySessionGoogle::asked,
        answer => \&ProjectNameBinarySessionGoogle::answer,
      },
    },
  };
}

1;
