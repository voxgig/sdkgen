# ProjectName SDK EntityName entity

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../utility/ring.pm"));

package EntyClass;

# #BinaryImport

# `active` is the one entity option; any other member of the accessor's
# argument starts the match, so `$client->Moon({ planet_id => ... })` names the parent.
sub new {
  my ($class, $client, $entarg) = @_;
  $entarg = ProjectNameUtilities::record($entarg) // $entarg // {};
  my $entopts = {};
  my $match = {};
  for my $k (keys %$entarg) {
    if ('active' eq $k) {
      $entopts->{$k} = $entarg->{$k};
    }
    else {
      $match->{$k} = $entarg->{$k};
    }
  }
  if (!defined $entopts->{active}) {
    $entopts->{active} = Voxgig::Struct::JTRUE();
  }
  elsif (ProjectNameHelpers::is_false($entopts->{active})) {
    # keep false
  }
  else {
    $entopts->{active} = Voxgig::Struct::JTRUE();
  }

  my $self = bless {
    _name => 'entityname',
    _client => $client,
    # The client's own utility, as every context of the client holds it.
    _utility => $client->get_root_ctx->{utility},
    _entopts => $entopts,
    _data => {},
    _deleted => 0,
    _match => ProjectNameHelpers::to_map(Voxgig::Struct::clone($match)) || {},
  }, $class;

  $self->{_entctx} = $self->{_utility}{make_context}->({
    'entity' => $self,
    'entopts' => $entopts,
  }, $client->get_root_ctx);
  # The entity owns its context; the context's reference back does not.
  Scalar::Util::weaken($self->{_entctx}{entity});

  $self->{_utility}{feature_hook}->($self->{_entctx}, 'PostConstructEntity');

  return $self;
}

sub get_name {
  my ($self) = @_;
  return $self->{_name};
}

# The entity serialises and prints as its data (clean honours TO_JSON),
# never as the client it holds or the match it absorbed: a query
# credential comes back in resmatch. Both end where the data holds itself.
sub TO_JSON {
  my ($self) = @_;
  return Voxgig::Struct::clone(ProjectNameUtilities::ended_form($self->{_data}));
}

sub to_string {
  my ($self) = @_;
  return 'EntityName ' . Voxgig::Struct::jsonify(ProjectNameUtilities::ended_form($self->{_data}));
}

sub make {
  my ($self) = @_;
  my $opts = { %{ $self->{_entopts} } };
  return EntyClass->new($self->{_client}, $opts);
}

# Every operation resolves to the entity; a remove additionally marks it
# deleted. The instance KEEPS the data it held — a caller can still read
# what was deleted — but it is no longer a live record.
sub mark_deleted {
  my ($self) = @_;
  $self->{_deleted} = 1;
  return $self;
}


sub deleted {
  my ($self) = @_;
  return $self->{_deleted} ? 1 : 0;
}


sub data_set {
  my ($self, $args) = @_;
  if (defined $args) {
    $args = ProjectNameUtilities::record($args) // ProjectNameUtilities::plain($args);
    # A record never holds bytes or a source: they move with an operation.
    my $stray = ProjectNameUtilities::source_in($args);
    die $self->{_entctx}->make_error('binary_source_refused', 'A binary source was passed to '
      . "data_set() in \"$stray\": a record never holds one. Send it with the operation that "
      . 'declares the field, or with $entity->binary($slot)->put().') if defined $stray;
    $self->{_data} = Voxgig::Struct::clone($args);
    $self->{_utility}{feature_hook}->($self->{_entctx}, 'SetData');
  }
  return;
}

# Returns the current EntityName data (hashref).
sub data_get {
  my ($self) = @_;
  $self->{_utility}{feature_hook}->($self->{_entctx}, 'GetData');
  return Voxgig::Struct::clone($self->{_data});
}

sub match_set {
  my ($self, $args) = @_;
  if ($args) {
    $self->{_match} = Voxgig::Struct::clone(ProjectNameUtilities::record($args) || {});
    $self->{_utility}{feature_hook}->($self->{_entctx}, 'SetMatch');
  }
  return;
}

# Returns the current match filter (EntityName fields, and path parameters of its routes).
sub match_get {
  my ($self) = @_;
  $self->{_utility}{feature_hook}->($self->{_entctx}, 'GetMatch');
  return Voxgig::Struct::clone($self->{_match});
}

# #BinarySlot

# #SessionDriver

# #LoadOp

# #ListOp

# #CreateOp

# #UpdateOp

# #PatchOp

# #RemoveOp

# Streaming operation. Runs `action` (an op name, e.g. 'list') through the
# full operation pipeline and returns an ITERATOR coderef: each call yields
# the next item (undef when exhausted), so incremental output is reachable (a
# normal op call materialises the whole result). When the streaming feature
# is active the result carries a `stream` coderef and this yields from it
# (honouring chunk.size and chunk.delay); else it falls back to yielding the
# materialised items so stream() always yields. An entity is yielded as its
# record, the hashref its data_get returns.
#
# $callopts parameterises the call:
#   - ctrl:   per-call pipeline control (threaded onto the op ctx);
#   - signal: an optional coderef; when it returns true the iterator stops.
sub stream {
  my ($self, $action, $args, $callopts) = @_;
  my $utility = $self->{_utility};
  $callopts = ProjectNameHelpers::to_map($callopts) || {};
  my $signal = ProjectNameHelpers::gp($callopts, 'signal');
  # A copy: the caller's ctrl gains no key, and explain stays its own record.
  my $ctrl = { %{ ProjectNameHelpers::to_map(
    ProjectNameHelpers::gp($callopts, 'ctrl')) || {} } };
  $ctrl->{stream} = $callopts;

  my $ctx = $utility->{make_context}->({
    'opname' => $action,
    'ctrl' => $ctrl,
    'match' => $self->{_match},
    'data' => $self->{_data},
    %{ ProjectNameHelpers::to_map($args) || {} },
  }, $self->{_entctx});

  $self->_run_op($ctx, sub { return });

  # Unwrap an Entity instance to its bare record; recurse into chunk arrays.
  my $unwrap;
  $unwrap = sub {
    my ($item) = @_;
    return $item unless defined $item;
    return $item->data_get
      if Scalar::Util::blessed($item) && $item->can('data_get');
    return [map { $unwrap->($_) } @$item] if Voxgig::Struct::islist($item);
    return $item;
  };

  my $aborted = sub {
    return (ref $signal eq 'CODE' && $signal->()) ? 1 : 0;
  };

  my $result = $ctx->{result};

  # Inbound: prefer the streaming feature's incremental iterator; else fall
  # back to the materialised items so stream() always yields.
  # Each pull runs the source, so what it dies with leaves through the same
  # catch path as the operation, and ends the stream.
  if ($result && ref $result->{stream} eq 'CODE') {
    my $src = $result->{stream};
    return sub {
      return undef if $aborted->();
      my $item = eval {
        my $next = $src->();
        defined $next ? $unwrap->($next) : undef;
      };
      if (my $operr = $@) {
        $src = sub { return undef };
        $ctx->{ctrl}{err} = $operr;

        # What a hook dies with here must not escape the cleaning below.
        my $fired = eval {
          $utility->{feature_hook}->($ctx, 'PreUnexpected')
            unless $ctx->{unexpected_fired};
          1;
        };
        if (!$fired) {
          $operr = $@;
          $ctx->{ctrl}{err} = $operr;
        }

        my $e = $self->_unexpected($ctx, $operr);
        die $e if defined $e;
        return undef;
      }
      return $item;
    };
  }

  my $data = $result ? $result->{resdata} : undef;
  my @items = Voxgig::Struct::islist($data) ? @$data
    : (!defined $data ? () : ($data));
  @items = map { $unwrap->($_) } @items;
  return sub {
    return undef if $aborted->();
    return undef unless @items;
    return shift @items;
  };
}

sub _run_op {
  my ($self, $ctx, $post_done) = @_;
  my $utility = $self->{_utility};
  my $predone = 0;

  my $out = eval {
    # #PrePoint-Hook

    my ($point, $point_err) = $utility->{make_point}->($ctx);
    $ctx->{out}{point} = $point;
    return $utility->{make_error}->($ctx, $point_err) if $point_err;

    # #PreSpec-Hook

    my ($spec, $spec_err) = $utility->{make_spec}->($ctx);
    $ctx->{out}{spec} = $spec;
    return $utility->{make_error}->($ctx, $spec_err) if $spec_err;

    # #PreRequest-Hook

    my ($resp, $req_err) = $utility->{make_request}->($ctx);
    $ctx->{out}{request} = $resp;
    return $utility->{make_error}->($ctx, $req_err) if $req_err;

    # #PreResponse-Hook

    my ($resp2, $res_err) = $utility->{make_response}->($ctx);
    $ctx->{out}{response} = $resp2;
    return $utility->{make_error}->($ctx, $res_err) if $res_err;

    # #PreResult-Hook

    my ($result, $result_err) = $utility->{make_result}->($ctx);
    $ctx->{out}{result} = $result;
    return $utility->{make_error}->($ctx, $result_err) if $result_err;

    $predone = 1;
    # #PreDone-Hook

    $post_done->();

    my $out = $utility->{done}->($ctx);

    # An operation resolves to the ENTITY, not the raw data. Entities are
    # stateful: post_done has just absorbed resdata/resmatch into this
    # instance, and the caller reaches the record through data(). Two
    # structural exceptions: `list` resolves to the ARRAY of entity
    # instances make_result built, and a failed op with throwing disabled
    # hands back the error payload unchanged. A remove additionally marks
    # the entity deleted; it KEEPS its data, so a caller can still read
    # what was removed.
    my $opname = $ctx->{op} ? $ctx->{op}{name} : undef;

    if ($ctx->{result} && $ctx->{result}{ok}
      && (!defined $opname || $opname ne 'list')) {
      $self->mark_deleted if defined $opname && $opname eq 'remove';
      return $self;
    }

    $out;
  };
  if (my $operr = $@) {
    $ctx->{ctrl}{err} = $operr;

    # What a hook dies with here must not escape the cleaning below.
    my $fired = eval {
      # Once per operation: make_error fires it for its own error.
      unless ($ctx->{unexpected_fired}) {
        # #PreUnexpected-Hook
      }
      1;
    };
    if (!$fired) {
      $operr = $@;
      $ctx->{ctrl}{err} = $operr;
    }

    my $e = $self->_unexpected($ctx, $operr);
    # A refusal, a failed step or a die left before PreDone.
    $self->_late_done($ctx) unless $predone;
    die $e if defined $e;
    return undef;
  }
  $self->_late_done($ctx) unless $predone;
  return $out;
}

# PreDone on an exit that left before it. What the hook dies with leaves
# cleaned, in place of the error already on its way out.
sub _late_done {
  my ($self, $ctx) = @_;
  my $fired = eval {
    $self->{_utility}{feature_hook}->($ctx, 'PreDone');
    1;
  };
  return if $fired;
  my $hookerr = $@;
  $ctx->{ctrl}{err} = $hookerr;
  my $e = $self->_unexpected($ctx, $hookerr);
  die $e if defined $e;
  return;
}

# An exception the pipeline did not build still leaves through the
# caller: it is cleaned, and so is the explain record it interrupted.
# Answers undef when throwing is disabled, as the pipeline's own errors do.
sub _unexpected {
  my ($self, $ctx, $err) = @_;
  my $clean = $self->{_utility}{clean};
  my $explain = $ctx->{ctrl}{explain};
  if (Voxgig::Struct::ismap($explain)) {
    $self->{_utility}{clean_explain}->($ctx);
    my $msg = "$err";
    $msg =~ s/\s+\z//;
    my $cleanerr = $clean->($ctx, {
      'message' => $msg,
      'class' => (Scalar::Util::blessed($err) || ref($err) || 'die'),
    });
    if (!Voxgig::Struct::ismap($explain->{err})) {
      $explain->{err} = $cleanerr;
    }
    elsif (($explain->{err}{message} // '') ne $cleanerr->{message}) {
      $explain->{unexpected} = $cleanerr;
    }
  }
  return undef if defined $ctx->{ctrl}{throw_err} && !$ctx->{ctrl}{throw_err};
  # An exception object of another class leaves as the SDK's error carrying
  # its message cleaned; the object itself is the cause.
  if (Scalar::Util::blessed($err) && !$err->isa('ProjectNameError')) {
    my $msg = "$err";
    $msg =~ s/\s+\z//;
    my $sdkerr = ProjectNameError->new('', $clean->($ctx, $msg), $ctx);
    $sdkerr->cause($err);
    return $sdkerr;
  }
  return $clean->($ctx, $err);
}

1;
