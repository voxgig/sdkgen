# ProjectName SDK context

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/helpers.pm"));
require(Cwd::abs_path("$__dir/control.pm"));
require(Cwd::abs_path("$__dir/operation.pm"));
require(Cwd::abs_path("$__dir/spec.pm"));
require(Cwd::abs_path("$__dir/result.pm"));
require(Cwd::abs_path("$__dir/response.pm"));
require(Cwd::abs_path("$__dir/error.pm"));
require(Cwd::abs_path("$__dir/../utility/plain.pm"));

package ProjectNameContext;

sub new {
  my ($class, $ctxmap, $basectx) = @_;
  $ctxmap = {} unless defined $ctxmap;

  my $self = bless {}, $class;

  $self->{id} = 'C' . (10000000 + int(rand(90000000)));
  $self->{out} = {};
  # Set by make_error as it fires PreUnexpected, which fires once per
  # operation.
  $self->{unexpected_fired} = 0;

  my $gcp = \&ProjectNameHelpers::get_ctx_prop;

  $self->{client} = $gcp->($ctxmap, 'client');
  $self->{client} = $basectx->{client} if !defined $self->{client} && $basectx;

  $self->{utility} = $gcp->($ctxmap, 'utility');
  $self->{utility} = $basectx->{utility} if !defined $self->{utility} && $basectx;

  $self->{ctrl} = ProjectNameControl->new();
  my $ctrl_raw = $gcp->($ctxmap, 'ctrl');
  if (Voxgig::Struct::ismap($ctrl_raw)) {
    $self->{ctrl}{heard} = $ctrl_raw->{$ProjectNameControl::HEARD};
    $self->{ctrl}{throw_err} = $ctrl_raw->{throw} if exists $ctrl_raw->{throw};
    $self->{ctrl}{explain} = $ctrl_raw->{explain} if Voxgig::Struct::ismap($ctrl_raw->{explain});
    $self->{ctrl}{actor} = $ctrl_raw->{actor} if exists $ctrl_raw->{actor};
    $self->{ctrl}{paging} = $ctrl_raw->{paging} if Voxgig::Struct::ismap($ctrl_raw->{paging});
    $self->{ctrl}{transfer} = $ctrl_raw->{transfer} if Voxgig::Struct::ismap($ctrl_raw->{transfer});
    $self->{ctrl}{progress} = $ctrl_raw->{progress} if ref $ctrl_raw->{progress} eq 'CODE';
    # Perl's cancellation primitive: a coderef answering true once the call
    # is to stop, asked between chunks.
    $self->{ctrl}{signal} = $ctrl_raw->{signal} if ref $ctrl_raw->{signal} eq 'CODE';
    $self->{ctrl}{accept} = $ctrl_raw->{accept}
      if defined $ctrl_raw->{accept} && !ref $ctrl_raw->{accept};
    my $headers = ProjectNameUtilities::header_map($ctrl_raw->{headers});
    $self->{ctrl}{headers} = $headers if defined $headers;
  }
  elsif ($basectx && $basectx->{ctrl}
      && !defined ProjectNameHelpers::get_ctx_prop($ctxmap, 'opname')) {
    $self->{ctrl} = $basectx->{ctrl};
  }

  my $m = $gcp->($ctxmap, 'meta');
  $self->{meta} = Voxgig::Struct::ismap($m) ? $m : (($basectx && $basectx->{meta}) || {});

  my $cfg = $gcp->($ctxmap, 'config');
  $self->{config} = Voxgig::Struct::ismap($cfg) ? $cfg : ($basectx ? $basectx->{config} : undef);

  my $eo = $gcp->($ctxmap, 'entopts');
  $self->{entopts} = Voxgig::Struct::ismap($eo) ? $eo : ($basectx ? $basectx->{entopts} : undef);

  my $o = $gcp->($ctxmap, 'options');
  $self->{options} = Voxgig::Struct::ismap($o) ? $o : ($basectx ? $basectx->{options} : undef);

  # The options read once, by slot, when make_options built them.
  my $ot = $gcp->($ctxmap, 'optable');
  $self->{optable} = Voxgig::Struct::islist($ot) ? $ot : ($basectx ? $basectx->{optable} : undef);

  # The clean registry, beside the options rather than in them.
  $self->{cleancfg} = $gcp->($ctxmap, 'cleancfg') // ($basectx ? $basectx->{cleancfg} : undef);

  my $e = $gcp->($ctxmap, 'entity');
  $self->{entity} = defined $e ? $e : ($basectx ? $basectx->{entity} : undef);

  my $s = $gcp->($ctxmap, 'shared');
  $self->{shared} = Voxgig::Struct::ismap($s) ? $s : ($basectx ? $basectx->{shared} : undef);

  my $om = $gcp->($ctxmap, 'opmap');
  $self->{opmap} = Voxgig::Struct::ismap($om) ? $om : (($basectx && $basectx->{opmap}) || {});

  $self->{data} = ProjectNameUtilities::held_map($gcp->($ctxmap, 'data')) || {};
  $self->{reqdata} = ProjectNameUtilities::record($gcp->($ctxmap, 'reqdata')) || {};
  $self->{match} = ProjectNameUtilities::held_map($gcp->($ctxmap, 'match')) || {};
  $self->{reqmatch} = ProjectNameUtilities::record($gcp->($ctxmap, 'reqmatch')) || {};

  # The values of the point's binary fields, lifted out of reqdata.
  my $src = $gcp->($ctxmap, 'sources');
  $self->{sources} = Voxgig::Struct::ismap($src) ? $src : undef;

  # A binary handle's transfer: the control's own record, counted in place.
  $self->{transfer} = $self->{ctrl}{transfer};

  my $pt = $gcp->($ctxmap, 'point');
  $self->{point} = Voxgig::Struct::ismap($pt) ? $pt : ($basectx ? $basectx->{point} : undef);

  my $sp = $gcp->($ctxmap, 'spec');
  $self->{spec} = (Scalar::Util::blessed($sp) && $sp->isa('ProjectNameSpec'))
    ? $sp : ($basectx ? $basectx->{spec} : undef);

  my $r = $gcp->($ctxmap, 'result');
  $self->{result} = (Scalar::Util::blessed($r) && $r->isa('ProjectNameResult'))
    ? $r : ($basectx ? $basectx->{result} : undef);

  my $rp = $gcp->($ctxmap, 'response');
  $self->{response} = (Scalar::Util::blessed($rp) && $rp->isa('ProjectNameResponse'))
    ? $rp : ($basectx ? $basectx->{response} : undef);

  my $opname = $gcp->($ctxmap, 'opname');
  $opname = '' unless defined $opname && !ref $opname;
  $self->{op} = $self->resolve_op($opname);

  return $self;
}

sub resolve_op {
  my ($self, $opname) = @_;

  # Cache key is `<entity>:<opname>` so two entities with the same op
  # (e.g. both have a "list") get distinct cached Operations. Keying
  # on opname alone caused the first-resolved entity's points to be
  # served to every subsequent entity's call.
  my $ent = $self->{entity};
  my $entname = (Scalar::Util::blessed($ent) && $ent->can('get_name')) ? $ent->get_name : '_';
  my $cache_key = "$entname:$opname";
  return $self->{opmap}{$cache_key} if $self->{opmap}{$cache_key};
  return ProjectNameOperation->new({}) if '' eq $opname;

  my $opcfg = ProjectNameHelpers::gpath($self->{config}, "entity.$entname.op.$opname");

  my $input = ($opname eq 'update' || $opname eq 'create' || $opname eq 'patch') ? 'data' : 'match';

  my $points = [];
  if (Voxgig::Struct::ismap($opcfg)) {
    my $t = ProjectNameHelpers::gp($opcfg, 'points');
    $points = $t if Voxgig::Struct::islist($t);
  }

  my $op = ProjectNameOperation->new({
    entity => $entname,
    name   => $opname,
    input  => $input,
    points => $points,
  });
  $self->{opmap}{$cache_key} = $op;
  return $op;
}

sub make_error {
  my ($self, $code, $msg) = @_;
  return ProjectNameError->new($code, $msg, $self);
}

# A built client's root context keeps the options it holds: assigning
# another map dies.
sub fix_options {
  my ($self) = @_;
  Internals::SvREADONLY($self->{options}, 1);
  return $self;
}

# The serialised context leaves the pipeline (a logger, an error dump), so
# it is cleaned; the live fields stay raw for the pipeline's own use. The
# entity goes in as its own record: it holds the client, and the struct's
# serialisers walk a blessed hash whole.
sub TO_JSON {
  my ($self) = @_;
  my $entity = $self->{entity};
  $entity = $entity->TO_JSON
    if Scalar::Util::blessed($entity) && $entity->can('TO_JSON');
  my $record = {
    'id'       => $self->{id},
    'op'       => $self->{op},
    'spec'     => $self->{spec},
    'entity'   => $entity,
    'result'   => $self->{result},
    'response' => $self->{response},
    'meta'     => $self->{meta},
  };
  my $clean = $self->{utility} ? $self->{utility}{clean} : undef;
  return ref $clean eq 'CODE' ? $clean->($self, $record) : $record;
}

sub to_string {
  my ($self) = @_;
  return 'Context ' . Voxgig::Struct::jsonify($self->TO_JSON);
}

1;
