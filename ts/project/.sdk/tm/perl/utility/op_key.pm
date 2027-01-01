# ProjectName SDK utility: op_key

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use Scalar::Util ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));

package ProjectNameUtilities;

# The custom action a call names: `$action` in its own request argument,
# never in a response.
# (ProjectNameContext $ctx) -> Str|undef
sub op_action {
  my ($ctx) = @_;
  my $op = $ctx->{op} || {};
  my $input = $op->{input} // '';
  my $req = 'data' eq $input ? $ctx->{reqdata} : $ctx->{reqmatch};
  my $action = Voxgig::Struct::ismap($req) ? ProjectNameHelpers::gp($req, '$action') : undef;
  return (defined $action && !ref $action && '' ne $action) ? "$action" : undef;
}

# (Any $val) -> Str|undef
sub _op_part {
  my ($val) = @_;
  return defined $val && !ref $val && '' ne $val ? "$val" : undef;
}

# (ProjectNameContext $ctx) -> HashRef, the operation's `op` and `action`
sub op_called {
  my ($ctx) = @_;
  my $op = $ctx->{op} || {};
  return { op => _op_part($op->{name}) // '_', action => op_action($ctx) };
}

# A file that a link moves is filed as its slot's own operation.
# (ProjectNameContext $ctx) -> HashRef
sub op_filed {
  my ($ctx) = @_;
  my $filed = ref $ctx->{transfer} eq 'HASH' ? $ctx->{transfer}{filed} : undef;
  my $op = ref $filed eq 'HASH' ? _op_part($filed->{op}) : undef;
  return defined $op ? { op => $op, action => _op_part($filed->{action}) } : op_called($ctx);
}

# (ProjectNameContext $ctx) -> HashRef list
sub ops_held {
  my ($ctx) = @_;
  return (op_called($ctx), op_filed($ctx));
}

# The keys an operation is looked up and filed by, most specific first:
# `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
# (ProjectNameContext $ctx, HashRef? $filed) -> Str list
sub op_keys {
  my ($ctx, $filed) = @_;
  $filed //= op_called($ctx);
  my $entity = _op_part(($ctx->{op} || {})->{entity});
  if (!defined $entity) {
    my $e = $ctx->{entity};
    $entity = _op_part($e->get_name) if Scalar::Util::blessed($e) && $e->can('get_name');
  }
  my ($op, $action) = @$filed{qw(op action)};
  my $base = ($entity // '_') . '.' . $op;
  return defined $action ? ("$base:$action", $base, $op, '*') : ($base, $op, '*');
}

# The key a call is filed under where a consumer reads it: the first key,
# with the action cleaned as the `action` field of a record, so a sensitive
# key name masks it as well as a registered value.
# (ProjectNameContext $ctx) -> Str
sub op_file_key {
  my ($ctx) = @_;
  my $filed = op_filed($ctx);
  my @keys = op_keys($ctx, $filed);
  my $action = $filed->{action};
  return $keys[0] unless defined $action;
  my $clean = $ctx->{utility} ? $ctx->{utility}{clean} : undef;
  my $out = ref $clean eq 'CODE' ? $clean->($ctx, { 'action' => $action }) : undef;
  my $cleaned = ref $out eq 'HASH' ? $out->{action} : undef;
  return $keys[1] . ':' . ((defined $cleaned && !ref $cleaned) ? $cleaned : $action);
}

1;
