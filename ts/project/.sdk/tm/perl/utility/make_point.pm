# ProjectName SDK utility: make_point

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../core/error.pm"));
require(Cwd::abs_path("$__dir/prepare_method.pm"));
require(Cwd::abs_path("$__dir/param.pm"));
require(Cwd::abs_path("$__dir/op_key.pm"));
require(Cwd::abs_path("$__dir/binary.pm"));
require(Cwd::abs_path("$__dir/option.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# How many path segments a point has.
sub _parts_len {
  my ($point) = @_;
  my $parts = ProjectNameHelpers::gp($point, 'parts');
  return Voxgig::Struct::islist($parts) ? scalar(@$parts) : 0;
}

# Does this point's path end in a parameter? A record route ends in the
# record's identifier (/boards/{id}); a cross-reference that also returns the
# entity ends in the relationship's name (/posts/{id}/author). That, then
# fewest segments, is what tells the entity's own route from a
# cross-reference. The same rule runs at generation time, in
# helpers/opShape.ts — both sides must move together.
sub _terminal_param {
  my ($point) = @_;
  my $parts = ProjectNameHelpers::gp($point, 'parts');
  return 0 unless Voxgig::Struct::islist($parts) && 0 < scalar(@$parts);
  my $last = $parts->[-1];
  return (defined $last && !ref $last && $last =~ /^\{/) ? 1 : 0;
}

# The entity's own route among some points.
sub _own_point {
  my (@points) = @_;
  my $best = $points[0];
  for my $p (@points) {
    if (_terminal_param($p) != _terminal_param($best)) {
      $best = $p if _terminal_param($p);
    }
    elsif (_parts_len($p) < _parts_len($best)) {
      $best = $p;
    }
  }
  return $best;
}

# The path parameters of a point that neither the call nor the entity gives a
# value for, looked up as prepare_params looks them up.
sub _unfilled {
  my ($ctx, $point) = @_;
  my $parts = ProjectNameHelpers::gp($point, 'parts');
  return () unless Voxgig::Struct::islist($parts);
  my @missing;
  for my $part (@$parts) {
    next unless defined $part && !ref $part && $part =~ /\A\{([^{}\/]+)\}\z/;
    my $name = $1;
    push @missing, $name unless defined param_value($ctx, $point, $name);
  }
  return @missing;
}

# A handle's call chooses only among the points that move its file.
sub _eligible {
  my ($ctx) = @_;
  my $transfer = through_handle($ctx) ? $ctx->{ctrl}{transfer} : {};
  my $way = $transfer->{direction};
  my @points = @{ $ctx->{op}{points} };
  return @points if !defined $way || defined $transfer->{session};
  return grep {
    my $moved = ProjectNameHelpers::gp($_, 'read' eq $way ? 'response' : 'body');
    'raw' eq (ProjectNameHelpers::gp($moved, 'kind') // '')
      && ProjectNameHelpers::is_true(ProjectNameHelpers::gp($moved, 'binary'));
  } @points;
}

sub _point_params {
  my ($point) = @_;
  my $params = ProjectNameHelpers::gpath($point, 'args.params');
  return grep { defined $_ && !ref $_ }
    map { ProjectNameHelpers::gp($_, 'name') } (ref $params eq 'ARRAY' ? @$params : ());
}

# Whether the call or its entity holds a select.exist key of a point: one of
# the point's path parameters wherever param() would find it, any other key in
# the call's argument, the entity's selector or what a handle's call takes.
sub _point_has {
  my ($ctx, $reqselector, $selector, $point, $key) = @_;
  if (grep { $_ eq $key } _point_params($point)) {
    return defined param_value($ctx, $point, $key) ? 1 : 0;
  }
  return 1 if defined ProjectNameHelpers::gp($reqselector, $key)
    || defined ProjectNameHelpers::gp($selector, $key);
  for my $kind (qw(query header cookie)) {
    return 1 if grep { $key eq (ProjectNameHelpers::gp($_, 'name') // '')
      && defined handle_arg($ctx, $point, $kind, $_) } declared_args($point, $kind);
  }
  return 0;
}

# Whether the call gives what another point asks for beyond all this one does.
sub _point_outdone {
  my ($ctx, $reqselector, $point) = @_;
  my $unless = ProjectNameHelpers::gp(ProjectNameHelpers::gp($point, 'select'), 'unless');
  for my $names (Voxgig::Struct::islist($unless) ? @$unless : ()) {
    return 1 unless grep { !_point_has($ctx, $reqselector, undef, $point, $_) } @$names;
  }
  return 0;
}

# How many of a point's path parameters the call's own argument names, under
# the parameter's name or the point's alias for it.
sub _point_named {
  my ($reqselector, $point) = @_;
  my $count = 0;
  for my $name (_point_params($point)) {
    my $akey = _param_alias($point, $name);
    $count++ if defined ProjectNameHelpers::gp($reqselector, $name)
      || (defined $akey && '' ne $akey && defined ProjectNameHelpers::gp($reqselector, $akey));
  }
  return $count;
}

# Once the point is known, a body of bytes it answers is refused and the
# sources its binary fields carry are lifted out of the data.
# (ProjectNameContext $ctx) -> (HashRef|undef, ProjectNameError|undef)
$REGISTRY{make_point} = sub {
  my ($ctx) = @_;
  my ($point, $err) = _select_point($ctx);
  return (undef, $err) if $err;
  $err = bytes_refused($ctx) // lift_sources($ctx);
  return $err ? (undef, $err) : ($point, undef);
};

sub _select_point {
  my ($ctx) = @_;

  if ($ctx->{out}{point}) {
    my $preset = $ctx->{out}{point};
    # A feature may short-circuit endpoint resolution by placing an error
    # in ctx.out.point (e.g. an rbac denial): surface it as the error
    # tuple slot so the operation fails before any network use.
    return (undef, $preset)
      if Scalar::Util::blessed($preset) && $preset->isa('ProjectNameError');
    $ctx->{point} = $preset;
    return ($ctx->{point}, undef);
  }

  my $op = $ctx->{op};

  my $allowop = ProjectNameOption::option($ctx, $ProjectNameOption::DERIVED{allowop});
  my $allow_ok = grep { ProjectNameOption::allows($allowop, $_) }
    ProjectNameUtilities::op_keys($ctx);
  unless ($allow_ok) {
    my $allow_op = ProjectNameOption::listed(
      ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'allow.op'}));
    my $action = ProjectNameUtilities::op_action($ctx);
    my $named = defined $action ? "$op->{name}:$action" : $op->{name};
    return (undef, $ctx->make_error('point_op_allow', "Operation \"$named\" not allowed by SDK option "
      . $ProjectNameOption::OPTION{'allow.op'}{path} . " value: \"$allow_op\""));
  }

  if (!@{ $op->{points} }) {
    return (undef, $ctx->make_error('point_no_points',
      "Operation \"$op->{name}\" has no endpoint definitions."));
  }

  my @points = _eligible($ctx);
  my $reqselector = ('data' eq $op->{input}) ? $ctx->{reqdata} : $ctx->{reqmatch};
  my $selector = ('data' eq $op->{input}) ? $ctx->{data} : $ctx->{match};

  # A lone point still needs the call's action to agree with its own; the
  # selection below refuses a mismatch either way.
  if (1 == @{ $op->{points} } &&
    ProjectNameHelpers::eqv(ProjectNameHelpers::gp($reqselector, '$action'),
      ProjectNameHelpers::gp(ProjectNameHelpers::gp($op->{points}[0], 'select'), '$action'))) {
    $ctx->{point} = $op->{points}[0];
  }
  else {
    # Of the points the call satisfies, the one whose path it names most
    # closely; the first of equals.
    my $point;
    my $best = -1;
    for my $p (@points) {
      my $select_def = ProjectNameHelpers::to_map(ProjectNameHelpers::gp($p, 'select'));
      my $found = 1;

      if ($selector && $select_def) {
        my $exist = ProjectNameHelpers::gp($select_def, 'exist');
        if (Voxgig::Struct::islist($exist)) {
          for my $ek (@$exist) {
            if (!_point_has($ctx, $reqselector, $selector, $p, "$ek")) {
              $found = 0;
              last;
            }
          }
        }
      }

      if ($found) {
        my $req_action = ProjectNameHelpers::gp($reqselector, '$action');
        my $select_action = ProjectNameHelpers::gp($select_def, '$action');
        $found = 0 unless ProjectNameHelpers::eqv($req_action, $select_action);
      }

      if ($found && !_point_outdone($ctx, $reqselector, $p)) {
        my $score = _point_named($reqselector, $p);
        if ($best < $score) {
          $point = $p;
          $best = $score;
        }
      }
    }
    my $matched = -1 < $best;

    # select.exist can list more than the params needed to pick a point, so
    # nothing matches — fall back to the entity's own route rather than
    # whichever point came last.
    unless ($matched) {
      # A request naming an action reaches here only because that action's
      # own point failed its exist test, so it is unbuildable whatever we
      # pick. Refuse it BEFORE choosing a fallback: the guard below compares
      # the chosen point's $action and would wave the request through
      # whenever the fallback lands on the action point itself.
      my $unmatched_action = $reqselector
        ? ProjectNameHelpers::gp($reqselector, '$action') : undef;
      my @acting = defined $unmatched_action ? grep {
        ProjectNameHelpers::eqv($unmatched_action,
          ProjectNameHelpers::gp(ProjectNameHelpers::gp($_, 'select'), '$action'))
      } @points : ();
      if (@acting) {
        my @missing;
        for my $cand (@acting) {
          my $exist = ProjectNameHelpers::gp(ProjectNameHelpers::gp($cand, 'select'), 'exist');
          for my $key (map { "$_" } (ref $exist eq 'ARRAY' ? @$exist : ())) {
            next if _point_has($ctx, $reqselector, $selector, $cand, $key);
            push @missing, $key unless grep { $_ eq $key } @missing;
          }
        }
        return (undef, $ctx->make_error('point_no_match',
          'Operation "' . $op->{name} . '" action "' .
          Voxgig::Struct::stringify($unmatched_action) .
          '" has no endpoint whose required fields are all given (missing: ' .
          join(', ', @missing) . ').'));
      }
      if (defined $unmatched_action) {
        return (undef, $ctx->make_error('point_action_invalid',
          'Operation "' . $op->{name} . '" action "' .
          Voxgig::Struct::stringify($unmatched_action) . '" is not valid.'));
      }

      # A call without an action falls back to a point without one, as
      # generation does, and only to a route the call can fill.
      my @plain = grep {
        !defined ProjectNameHelpers::gp(
          ProjectNameHelpers::to_map(ProjectNameHelpers::gp($_, 'select')), '$action')
      } @points;
      unless (@plain) {
        return (undef, $ctx->make_error('point_action_required',
          'Operation "' . $op->{name} .
          '" has only action endpoints; pass $action to choose one.'));
      }

      my @fillable = grep { my @missing = _unfilled($ctx, $_); !@missing } @plain;

      unless (@fillable) {
        return (undef, $ctx->make_error('point_no_match',
          'Operation "' . $op->{name} .
          '" has no endpoint whose path parameters are all given (missing: ' .
          join(', ', _unfilled($ctx, _own_point(@plain))) . ').'));
      }

      $point = _own_point(@fillable);
    }

    if ($reqselector) {
      my $req_action = ProjectNameHelpers::gp($reqselector, '$action');
      if (defined $req_action && $point) {
        my $point_select = ProjectNameHelpers::to_map(ProjectNameHelpers::gp($point, 'select'));
        my $point_action = ProjectNameHelpers::gp($point_select, '$action');
        unless (ProjectNameHelpers::eqv($req_action, $point_action)) {
          return (undef, $ctx->make_error('point_action_invalid',
            "Operation \"$op->{name}\" action \""
            . Voxgig::Struct::stringify($req_action) . "\" is not valid."));
        }
      }
    }

    $ctx->{point} = $point;
  }

  return ($ctx->{point}, undef);
}

1;
