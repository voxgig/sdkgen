# ProjectName SDK response

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/helpers.pm"));
require(Cwd::abs_path("$__dir/../utility/media.pm"));

package ProjectNameResponse;

sub new {
  my ($class, $resmap) = @_;
  $resmap = {} unless defined $resmap;

  my $s = ProjectNameHelpers::gp($resmap, 'status');
  my $status = (defined $s && !ref $s && Scalar::Util::looks_like_number($s)) ? int($s) : -1;

  my $st = ProjectNameHelpers::gp($resmap, 'statusText');
  my $status_text = (defined $st && !ref $st) ? "$st" : '';

  my $jf = ProjectNameHelpers::gp($resmap, 'json');
  my $json_func = (ref $jf eq 'CODE') ? $jf : undef;

  my $body = ProjectNameUtilities::handle_ref(ProjectNameHelpers::gp($resmap, 'body'));
  # An answer that names no body is read by its json alone.
  my $json_only = !defined $resmap->{body} && ProjectNameUtilities::has_body($resmap);
  # An HTTP failure stays the error where its json dies.
  if ($json_func && 400 <= $status) {
    my $read = $json_func;
    $json_func = sub { local $@; return scalar eval { $read->() } };
  }

  return bless {
    status      => $status,
    status_text => $status_text,
    headers     => ProjectNameHelpers::gp($resmap, 'headers'),
    json_func   => $json_func,
    json_only   => ($json_only ? 1 : 0),
    body        => $body,
    err         => ProjectNameHelpers::gp($resmap, 'err'),
    # Set by a transport that could not read a non-blank body as JSON.
    unreadable  => (ProjectNameHelpers::gp($resmap, 'unreadable') ? 1 : 0),
    # A reader of the body, its headers readable before the first byte: a
    # coderef answering the next chunk, or a filehandle given as the body.
    stream      => _reader(ProjectNameHelpers::gp($resmap, 'stream'), $body),
    cancel      => (ref ProjectNameHelpers::gp($resmap, 'cancel') eq 'CODE'
      ? ProjectNameHelpers::gp($resmap, 'cancel') : undef),
  }, $class;
}

sub _reader {
  my ($stream, $body) = @_;
  return $stream if ref $stream eq 'CODE';
  return $body if ref $body eq 'CODE';
  return undef unless ref $body && Scalar::Util::openhandle($body);
  return sub {
    my $n = read($body, my $chunk, 65536);
    return $n ? $chunk : undef;
  };
}


1;
