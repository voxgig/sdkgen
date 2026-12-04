# ProjectName SDK test feature

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));
require(Cwd::abs_path("$__dir/../utility/param.pm"));

package ProjectNameTestFeature;

# The key a list's response transform
# ["`$EACH`", "body", { "`$MERGE`" => "`.<key>`" }] reads each item's record under.
sub item_envelope_key {
  my ($spec) = @_;
  return undef unless ref($spec) eq 'ARRAY' && 3 == @$spec &&
    '`$EACH`' eq ($spec->[0] // '') && 'body' eq ($spec->[1] // '') && ref($spec->[2]) eq 'HASH';
  my $merge = $spec->[2]{'`$MERGE`'};
  return undef unless defined $merge && !ref($merge) && $merge =~ /^`\.([^.`\$]+)`$/;
  return $1;
}

# The entity's declared identity field (`entity.id.field`), where it names
# one other than the `id` every record already carries.
sub declared_id_field {
  my ($config, $entity_name) = @_;
  my $field = ProjectNameHelpers::gpath($config, ['entity', "$entity_name", 'id', 'field']);
  return (defined $field && !ref($field) && '' ne $field && 'id' ne $field) ? $field : undef;
}

our @ISA = ('ProjectNameBaseFeature');

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.0.1';
  $self->{name} = 'test';
  $self->{active} = 1;
  $self->{client} = undef;
  $self->{options} = undef;
  $self->{netcalls} = 0;
  return $self;
}

sub init {
  my ($self, $ctx, $options) = @_;
  $self->{client} = $ctx->{client};
  $self->{options} = $options;

  my $entity = ProjectNameHelpers::gp($options, 'entity');
  $entity = {} unless Voxgig::Struct::ismap($entity);

  $self->{client}{mode} = 'test';

  # Ensure entity ids are correct.
  Voxgig::Struct::walk($entity, sub {
    my ($key, $val, $parent, $path) = @_;
    if (Voxgig::Struct::islist($path) && 2 == @$path
      && Voxgig::Struct::ismap($val) && defined $key) {
      $val->{id} = $key;
      my $id_field = declared_id_field($ctx->{config}, $path->[0]);
      $val->{$id_field} = $key if defined $id_field;
    }
    return $val;
  });

  my $test_self = $self;

  # THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
  # `transform.res: `body.item`` describes an API that answers {"item": {...}}
  # and the response transform unwraps that key on the way back. Returning the
  # bare payload means the transform unwraps a property that is not there and
  # the caller gets nothing. Mirrors the go/ts/lua/php mocks.
  #
  # Takes the PER-REQUEST context: the point is resolved per call, so the
  # init-time $ctx this closure would otherwise capture is the wrong one.
  my $envelope = sub {
    my ($fctx, $data) = @_;
    return $data unless defined $data;
    return $data unless defined $fctx && defined $fctx->{point};
    my $tm = ProjectNameHelpers::gp($fctx->{point}, 'transform');
    my $spec = ProjectNameHelpers::gp($tm, 'res');
    my $key = item_envelope_key($spec);
    return [ map { +{ $key => $_ } } @$data ] if defined $key && ref($data) eq 'ARRAY';
    return $data unless defined $spec && !ref($spec);
    # Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
    # GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
    return $data unless $spec =~ /^`body\.(.+)`$/;
    my $out = $data;
    $out = { $_ => $out } for reverse split /\./, $1, -1;
    return $out;
  };

  my $respond = sub {
    my ($fctx, $status, $data, $extra) = @_;
    my $payload = $envelope->($fctx, $data);
    my $out = {
      'status' => $status,
      'statusText' => 'OK',
      'json' => sub { $payload },
      # A stream, not text: the mock offers no text.
      'body' => do { open(my $fh, '<', \'not-used'); $fh },
    };
    if (Voxgig::Struct::ismap($extra)) {
      $out->{$_} = $extra->{$_} for keys %$extra;
    }
    return ($out, undef);
  };

  my $test_fetcher = sub {
    my ($fctx, $_fullurl, $_fetchdef) = @_;

    my $op = $fctx->{op};
    my $entmap = ProjectNameHelpers::gp($entity, $op->{entity});
    $entmap = {} unless Voxgig::Struct::ismap($entmap);

    if ('load' eq $op->{name}) {
      my $args = $test_self->build_args($fctx, $op, $fctx->{reqmatch});
      my $found = Voxgig::Struct::select($entmap, $args);
      my $ent = ProjectNameHelpers::ge($found, 0);
      return $respond->($fctx, 404, undef, { 'statusText' => 'Not found' })
        unless ProjectNameHelpers::rb_truthy($ent);
      Voxgig::Struct::delprop($ent, '$KEY');
      my $out = Voxgig::Struct::clone($ent);
      return $respond->($fctx, 200, $out, undef);
    }
    elsif ('list' eq $op->{name}) {
      my $args = $test_self->build_args($fctx, $op, $fctx->{reqmatch});
      my $found = Voxgig::Struct::select($entmap, $args);
      return $respond->($fctx, 404, undef, { 'statusText' => 'Not found' })
        unless defined $found && !Voxgig::Struct::is_none($found);
      if (Voxgig::Struct::islist($found)) {
        Voxgig::Struct::delprop($_, '$KEY') for @$found;
      }
      my $out = Voxgig::Struct::clone($found);
      return $respond->($fctx, 200, $out, undef);
    }
    elsif ('update' eq $op->{name} || 'patch' eq $op->{name}) {
      my $args = $test_self->build_args($fctx, $op, _record($fctx->{reqdata}));
      my $found = Voxgig::Struct::select($entmap, $args);
      my $ent = ProjectNameHelpers::ge($found, 0);
      # update miss: 404, never another record
      return $respond->($fctx, 404, undef, { 'statusText' => 'Not found' })
        unless ProjectNameHelpers::rb_truthy($ent);
      if (Voxgig::Struct::ismap($ent) && Voxgig::Struct::ismap($fctx->{reqdata})) {
        Voxgig::Struct::merge([$ent, _record($fctx->{reqdata})]);
      }
      Voxgig::Struct::delprop($ent, '$KEY');
      my $out = Voxgig::Struct::clone($ent);
      return $respond->($fctx, 200, $out, undef);
    }
    elsif ('remove' eq $op->{name}) {
      my $args = $test_self->build_args($fctx, $op, $fctx->{reqmatch});
      my $found = Voxgig::Struct::select($entmap, $args);
      my $ent = ProjectNameHelpers::ge($found, 0);
      # Remove only the first matched entity. If nothing matches,
      # succeed as a no-op rather than erroring.
      if (Voxgig::Struct::ismap($ent)) {
        my $id = ProjectNameHelpers::gp($ent, 'id');
        Voxgig::Struct::delprop($entmap, $id);
      }
      return $respond->($fctx, 200, undef, undef);
    }
    elsif ('create' eq $op->{name}) {
      $test_self->build_args($fctx, $op, $fctx->{reqdata});
      my $id = ProjectNameUtilities::param_value($fctx, $fctx->{point}, 'id');
      $id = sprintf('%04x%04x%04x%04x',
        int(rand(0x10000)), int(rand(0x10000)),
        int(rand(0x10000)), int(rand(0x10000))) unless defined $id;

      my $ent = Voxgig::Struct::clone(_record($fctx->{reqdata}));
      if (Voxgig::Struct::ismap($ent)) {
        $ent->{id} = $id;
        my $id_field = declared_id_field($fctx->{config}, $op->{entity});
        $ent->{$id_field} = $id if defined $id_field && !defined $ent->{$id_field};
        $entmap->{"$id"} = $ent if defined $id && !ref $id;
        Voxgig::Struct::delprop($ent, '$KEY');
        my $out = Voxgig::Struct::clone($ent);
        return $respond->($fctx, 200, $out, undef);
      }
      return $respond->($fctx, 200, $ent, undef);
    }
    else {
      return $respond->($fctx, 404, undef, { 'statusText' => 'Unknown operation' });
    }
  };

  # Optional network behaviour simulation over the mock transport. Enable
  # per test via `SDK->test({ net => { latency => ..., ... } })`. When
  # "net" is absent the mock behaves exactly as before (no wrapping), so
  # existing generated tests are unaffected.
  my $net = ProjectNameHelpers::gp($options, 'net');
  $net = undef unless Voxgig::Struct::ismap($net);
  $ctx->{utility}{fetcher} = defined $net
    ? $self->make_netsim($net, $test_fetcher)
    : $test_fetcher;
  return;
}

# Wrap a transport with simulated network conditions: latency (fixed or
# {min,max}), a budget of first-N failures ("failTimes" -> "failStatus"),
# first-N connection errors ("errorTimes"), or a hard "offline" outage.
# Counter-driven, so simulations are deterministic across a test.
# The record the mock keeps: the request data without `$body`, which only the
# wire carries.
sub _record {
  my ($reqdata) = @_;
  return $reqdata unless ref $reqdata eq 'HASH';
  my %out = %$reqdata;
  delete $out{'$body'};
  return \%out;
}

sub make_netsim {
  my ($self, $net, $inner) = @_;
  $self->{netcalls} = 0;

  my $pick_latency = sub {
    my $l = $net->{latency};
    return 0 unless defined $l;
    if (!ref($l) && Scalar::Util::looks_like_number($l)) {
      return $l < 0 ? 0 : $l;
    }
    return 0 unless Voxgig::Struct::ismap($l);
    my $min = defined $l->{min} ? int($l->{min}) : 0;
    my $max = defined $l->{max} ? int($l->{max}) : $min;
    return $max <= $min ? $min : $min + (($max - $min) >> 1);
  };

  my $do_sleep = sub {
    my ($ms, $fetchdef) = @_;
    return ProjectNameHelpers::wait_ms($ms, $net->{sleep}, $fetchdef);
  };

  my $n = sub {
    my ($v) = @_;
    return 0 unless defined $v && !ref($v) && Scalar::Util::looks_like_number($v);
    return int($v);
  };

  my $test_self = $self;

  return sub {
    my ($fctx, $fullurl, $fetchdef) = @_;
    $test_self->{netcalls} += 1;
    my $call = $test_self->{netcalls};

    if (ProjectNameHelpers::is_true($net->{offline})) {
      return (undef, $fctx->make_error('request_aborted', 'request aborted'))
        if $do_sleep->($pick_latency->(), $fetchdef);
      return (undef, $fctx->make_error('netsim_offline',
        "Simulated network offline (URL was: \"$fullurl\")"));
    }

    if ($call <= $n->($net->{errorTimes})) {
      return (undef, $fctx->make_error('request_aborted', 'request aborted'))
        if $do_sleep->($pick_latency->(), $fetchdef);
      return (undef, $fctx->make_error('netsim_conn',
        "Simulated connection error (call $call)"));
    }

    if ($call <= $n->($net->{failTimes})) {
      return (undef, $fctx->make_error('request_aborted', 'request aborted'))
        if $do_sleep->($pick_latency->(), $fetchdef);
      my $status = defined $net->{failStatus} ? $net->{failStatus} : 503;
      return ({
        'status' => $status,
        'statusText' => 'Simulated Failure',
        'body' => do { open(my $fh, '<', \'not-used'); $fh },
        'json' => sub { undef },
        'headers' => {},
      }, undef);
    }

    return (undef, $fctx->make_error('request_aborted', 'request aborted'))
      if $do_sleep->($pick_latency->(), $fetchdef);
    return $inner->($fctx, $fullurl, $fetchdef);
  };
}

sub _point_terminal {
  my ($p) = @_;
  my $parts = ProjectNameHelpers::gp($p, 'parts');
  return 0 unless Voxgig::Struct::islist($parts) && @$parts;
  my $last = $parts->[-1];
  return (defined $last && !ref $last && 0 == index($last, '{')) ? 1 : 0;
}

sub _point_depth {
  my ($p) = @_;
  my $parts = ProjectNameHelpers::gp($p, 'parts');
  return Voxgig::Struct::islist($parts) ? scalar @$parts : 0;
}

# The entity's own endpoint: a terminal `{param}` marks a record route, and
# among equals the shallower path wins (the same rule as make_point).
sub _pick_point {
  my ($points) = @_;
  return undef unless Voxgig::Struct::islist($points) && @$points;
  my $point = $points->[0];
  for my $cand (@$points[1 .. $#$points]) {
    if (_point_terminal($cand) != _point_terminal($point)) {
      $point = $cand if _point_terminal($cand);
    }
    elsif (_point_depth($cand) < _point_depth($point)) {
      $point = $cand;
    }
  }
  return $point;
}

sub build_args {
  my ($self, $ctx, $op, $args) = @_;
  my $opname = $op->{name};
  my $entname = $ctx->{entity}->get_name;
  my $points = ProjectNameHelpers::gpath($ctx->{config},
    "entity.$entname.op.$opname.points");
  my $point = _pick_point($points);

  # Path AND query: a path-only read misses a query-addressed record
  # (e.g. GET /result?trace_id=), which has no path param at all.
  my $reqd = [];
  for my $kind ('params', 'query') {
    my $args_path = ProjectNameHelpers::gpath($point, "args.$kind");
    my $reqd_args = Voxgig::Struct::select($args_path,
      { 'reqd' => Voxgig::Struct::JTRUE() });
    my $names = Voxgig::Struct::transform($reqd_args, ['`$EACH`', '', '`$KEY.name`']);
    push @$reqd, @$names if Voxgig::Struct::islist($names);
  }

  my $qand = [];
  my $q = { '`$AND`' => $qand };

  my $idfrom = ProjectNameHelpers::gpath($ctx->{config}, "entity.$entname.id.from");
  $idfrom = {} unless Voxgig::Struct::ismap($idfrom);

  my @names = $args ? @{ Voxgig::Struct::keysof($args) || [] } : ();

  # With no id in the call, the entity's held id (or composite parts) stands in.
  unless (defined ProjectNameHelpers::gp($args, 'id')) {
    my $parts = ProjectNameHelpers::gpath($ctx->{config}, "entity.$entname.id.parts");
    $parts = ('list' eq $opname ? [] : ['id']) unless Voxgig::Struct::islist($parts);
    for my $part (@$parts) {
      my $pname = "$part";
      push @names, $pname
        if !grep({ $_ eq $pname } @names)
        && (_held($ctx->{match}, $pname) || _held($ctx->{data}, $pname));
    }
  }

  for my $key (@names) {
    my $is_id = ('id' eq $key);
    my $selected = Voxgig::Struct::select($reqd, $key);
    my $is_reqd = !Voxgig::Struct::isempty($selected);

    if ($is_id || $is_reqd) {
      my $v = ProjectNameUtilities::param_value($ctx, $ctx->{point}, $key);
      my $ka = $op->{alias} ? ProjectNameHelpers::gp($op->{alias}, $key) : undef;

      my $qor = [{ $key => $v }];
      push @$qor, { $ka => $v } if defined $ka && !ref $ka;

      # An alternative, never a replacement: a seed keeping the parameter
      # flat is still found.
      my $kf = $idfrom->{$key};
      if (defined $kf && !ref $kf && $kf ne $key) {
        my $nest = $v;
        $nest = { $_ => $nest } for reverse split /\./, $kf;
        push @$qor, $nest;
      }

      push @$qand, { '`$OR`' => $qor };
    }
  }

  $q->{'`$AND`'} = $qand;
  if ($ctx->{ctrl}{explain}) {
    $ctx->{ctrl}{explain}{test} = { 'query' => $q };
  }

  return $q;
}

sub _held {
  my ($src, $key) = @_;
  return 0 unless defined $src;
  my $v = ProjectNameHelpers::gp($src, $key);
  return defined $v && "$v" ne '__UNDEFINED__';
}

1;
