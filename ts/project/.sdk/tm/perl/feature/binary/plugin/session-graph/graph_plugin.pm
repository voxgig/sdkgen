# ProjectName SDK binary feature: session-graph plugin
#
# Microsoft Graph's upload session: ranges put to the URL that
# createUploadSession answers, which says in JSON what it still expects.

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../../../../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../../../../utility/media.pm"));


package ProjectNameBinarySessionGraph;

my $REVISION = 'microsoft graph 1.0';
# Each append but the last is a multiple of this, and each is under 60 MiB.
my $GRAIN = 327680;
my $MOST = 191 * $GRAIN;

# The lowest start of the ranges a session expects: its list need not name
# each of them. $UNFIT where the answer holds no list that can be read.
sub offset_of {
  my ($record, $size) = @_;
  my $ranges = Voxgig::Struct::ismap($record) ? $record->{nextExpectedRanges} : undef;
  return $ProjectNameUtilities::UNFIT unless Voxgig::Struct::islist($ranges);
  my $low;
  for my $range (@$ranges) {
    my ($at) = defined $range && !ref $range ? $range =~ /\A\s*(\d+)\s*-\s*\d*\s*\z/a : ();
    return $ProjectNameUtilities::UNFIT unless defined $at && ProjectNameUtilities::safe_digits($at);
    $low = 0 + $at if !defined $low || $at < $low;
  }
  return $low // $size;
}

# An offset read never completes an upload: the URL is gone once one is.
sub told {
  my ($said) = @_;
  my ($phase, $status, $record) = @$said{qw(phase status record)};
  return { complete => 1 } if 'append' eq $phase && (200 == $status || 201 == $status);
  return {} unless 200 <= $status && $status < 300;
  return { offset => scalar offset_of($record, $said->{size}), complete => 0,
    expires => (Voxgig::Struct::ismap($record) ? $record->{expirationDateTime} : undef) };
}

sub append {
  my ($offset, $length, $size) = @_;
  my $last = $offset + $length - 1;
  return { method => 'PUT', headers => { 'content-range' => "bytes $offset-$last/" . ($size // '') } };
}

sub asked {
  my ($method, $headers) = @_;
  return { phase => 'GET' eq $method ? 'offset' : 'abandon' } if 'PUT' ne $method;
  my ($from) = ProjectNameUtilities::header_value($headers, 'content-range') =~ /(\d+)/a;
  return { phase => 'append', offset => 0 + ($from // 0) };
}

sub answer {
  my ($made) = @_;
  return { status => 204 } if 'abandon' eq $made->{phase};
  my $append = 'append' eq $made->{phase};
  return $append ? { status => 201, json => $made->{record} } : { status => 404 } if $made->{complete};
  return { status => $append ? 202 : 200,
    json => { expirationDateTime => $made->{expires}, nextExpectedRanges => ["$made->{offset}-"] } };
}


package ProjectNameFeaturePlugins;

sub binarySessionGraph {
  return {
    name => 'session-graph',
    dialect => 'graph',
    revision => $REVISION,
    link => {
      signals => 1,
      grain => $GRAIN,
      most => $MOST,
      empty => 0,
      sized => 1,
      bodied => 1,
      offset => sub { { method => 'GET', headers => {} } },
      append => \&ProjectNameBinarySessionGraph::append,
      abandon => sub { { method => 'DELETE', headers => {} } },
      told => \&ProjectNameBinarySessionGraph::told,
      far => {
        asked => \&ProjectNameBinarySessionGraph::asked,
        answer => \&ProjectNameBinarySessionGraph::answer,
      },
    },
  };
}

1;
