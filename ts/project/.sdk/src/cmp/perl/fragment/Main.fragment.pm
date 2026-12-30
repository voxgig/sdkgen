# ProjectName SDK

use strict;
use warnings;

use B ();
use File::Basename ();
use File::Compare ();
use Cwd ();
use Scalar::Util ();

package ProjectNameSDK;

our $VERSION = '0.0.1';

our $DIR;
BEGIN {
  $DIR = File::Basename::dirname(Cwd::abs_path(__FILE__));
  # Makefile.PL installs the SDK's other files in a folder of its own beside this one.
  $DIR = "$DIR/ProjectNameSDK/lib" if -d "$DIR/ProjectNameSDK/lib";
}

# The SDKs of one program each carry the struct library, all under one package name. A copy
# that is the same as the one in use is not compiled over it.
{
  my $own = Cwd::abs_path("$DIR/Voxgig/Struct.pm");
  my $sub = Voxgig::Struct->can('getpath');
  my $used = $sub ? B::svref_2object($sub)->FILE : $own;
  $INC{$own} ||= $used if $used ne $own && 0 == File::Compare::compare($used, $own);
}

require(Cwd::abs_path("$DIR/Voxgig/Struct.pm"));
require(Cwd::abs_path("$DIR/../core/helpers.pm"));
require(Cwd::abs_path("$DIR/../core/utility_type.pm"));
require(Cwd::abs_path("$DIR/../core/spec.pm"));
require(Cwd::abs_path("$DIR/../core/error.pm"));

# Load utility registration
require(Cwd::abs_path("$DIR/../utility/register.pm"));
require(Cwd::abs_path("$DIR/../utility/option.pm"));
require(Cwd::abs_path("$DIR/../utility/origin.pm"));

# Load config and features
require(Cwd::abs_path("$DIR/../config.pm"));
require(Cwd::abs_path("$DIR/../feature/base_feature.pm"));
require(Cwd::abs_path("$DIR/../features.pm"));

sub new {
  my ($class, $options) = @_;
  $options = {} unless defined $options;

  my $self = bless {
    mode => 'live',
    features => [],
    options => undef,
  }, $class;

  my $utility = ProjectNameUtility->new;
  $self->{_utility} = $utility;

  # The process-wide config (sdkgen rung L2): read-only on the request path,
  # so every client shares one rather than rebuilding it.
  my $config = ProjectNameConfig::shared_config();

  $self->{_rootctx} = $utility->{make_context}->({
    'client' => $self,
    'utility' => $utility,
    'config' => $config,
    'options' => $options,
    'shared' => {},
  }, undef);

  $self->{_options} = $utility->{make_options}->($self->{_rootctx});

  # The caller's copy, which takes no new map. The client reads _options, so
  # a write inside it changes no request and nothing options returns. It
  # is not locked, since a locked hash dies on a read of an absent key.
  $self->{options} = Voxgig::Struct::clone($self->{_options});
  Internals::SvREADONLY($self->{options}, 1);

  my $rootctx = $self->{_rootctx};

  if (ProjectNameHelpers::is_true(ProjectNameOption::feature_option($rootctx, 'test', 'active'))) {
    $self->{mode} = 'test';
  }

  # The root context holds a copy of its own and takes no other map, so no
  # write into its options reaches the maps the option table reads.
  $self->{_rootctx}{options} = Voxgig::Struct::clone($self->{_options});
  $self->{_rootctx}->fix_options;

  # Add features in the resolved order (make_options records an explicit
  # array order, else defaults to test-first). Ordering matters: the `test`
  # feature installs the base mock transport and the features whose model
  # declares `transport: 'wrap'` wrap whatever is current, so `test`
  # must be added before them to sit at the base of the wrapper chain.
  my $featureorder = ProjectNameOption::option($rootctx, $ProjectNameOption::DERIVED{featureorder});
  $featureorder = [] unless Voxgig::Struct::islist($featureorder);
  my $extend = ProjectNameOption::option($rootctx, $ProjectNameOption::OPTION{extend});
  my @extend = grep { Scalar::Util::blessed($_) && $_->can('get_name') }
    (Voxgig::Struct::islist($extend) ? @$extend : ());
  my $active = sub {
    return ProjectNameHelpers::is_true(ProjectNameOption::feature_option($rootctx, $_[0], 'active'));
  };
  my %placed;
  for my $fname (@$featureorder) {
    next unless $active->($fname);
    my $gen = ProjectNameFeatures::make_feature($fname);
    # An active name with no generated class is legal when an
    # extend-supplied instance carries that name (station's adopt path):
    # the instance takes the slot the order gives its name.
    my ($carried) = $gen->get_name eq $fname ? () :
      grep { $_->get_name eq $fname } @extend;
    if ($carried) {
      $placed{ Scalar::Util::refaddr($carried) } = 1;
      $utility->{feature_add}->($self->{_rootctx}, $carried);
      next;
    }
    $utility->{feature_add}->($self->{_rootctx}, $gen);
  }

  # An extend feature is active by its option, else by its own flag.
  my $ext_active = sub {
    my ($f) = @_;
    my $fa = ProjectNameOption::feature_option($rootctx, $f->get_name, 'active');
    return ProjectNameHelpers::is_true($fa) if defined $fa;
    return $f->can('get_active') && ProjectNameHelpers::is_true($f->get_active);
  };
  for my $f (@extend) {
    next if $placed{ Scalar::Util::refaddr($f) } || !$ext_active->($f);
    $utility->{feature_add}->($self->{_rootctx}, $f);
  }

  # Base features init first, then the check of a bare request wraps their
  # transport, then signers, wherever they sit in the order, then the rest.
  my $role = sub {
    my ($f) = @_;
    return '' unless Scalar::Util::blessed($f) && $f->can('get_name');
    ProjectNameHelpers::gpath($config, 'feature.' . $f->get_name . '.transport') // '';
  };
  my @rest = grep { 'sign' ne $role->($_) } @{ $self->{features} };
  my ($last) = reverse grep { 'base' eq $role->($rest[$_]) } 0 .. $#rest;
  my $at = defined $last ? $last + 1 : 0;
  $utility->{feature_init}->($self->{_rootctx}, $_) for @rest[0 .. $at - 1];
  $utility->{fetcher} = ProjectNameUtilities::bare_guard($utility->{fetcher});
  $utility->{feature_init}->($self->{_rootctx}, $_)
    for (grep { 'sign' eq $role->($_) } @{ $self->{features} }), @rest[$at .. $#rest];

  $utility->{feature_hook}->($self->{_rootctx}, 'PostConstruct');

  return $self;
}

sub options {
  my ($self) = @_;
  my $out = Voxgig::Struct::clone($self->{_options});
  return Voxgig::Struct::ismap($out) ? $out : {};
}

sub get_utility {
  my ($self) = @_;
  return ProjectNameUtility->copy($self->{_utility});
}

sub get_root_ctx {
  my ($self) = @_;
  return $self->{_rootctx};
}

# Builds the file sources a binary field or a raw body takes, per client:
# `$client->binary->bytes($data, { name => ..., type => ... })`; `stream`
# and `path` belong to the binary feature's plugins.
sub binary {
  my ($self) = @_;
  return ref $self ? ($self->{_binary_sources} //= ProjectNameBinary->for_client($self))
    : 'ProjectNameBinary';
}

# The options and the root context both hold the credential, so the
# client's printed form is its name alone; `options` is the documented
# way to read them back.
sub TO_JSON {
  return { 'name' => 'ProjectName' };
}

sub to_string {
  my ($self) = @_;
  return 'ProjectName ' . Voxgig::Struct::jsonify($self->TO_JSON);
}

# #SecretsAccessor
sub prepare {
  my ($self, @given) = @_;
  my $utility = $self->{_utility};
  my ($fetchargs, $refused) = ProjectNameUtilities::direct_args(@given);

  my $ctx = $utility->{make_context}->({
    'opname' => 'prepare',
    'ctrl' => ProjectNameUtilities::direct_ctrl($fetchargs),
  }, $self->{_rootctx});
  die $ctx->make_error('request_args_invalid', $refused) if defined $refused;
  my $path = $fetchargs->{path};
  $ctx->{out}{direct} = { 'query' => $fetchargs->{query}, 'path' => $path };

  my $method_val = uc $fetchargs->{method};
  unless (ProjectNameOption::allows(
    ProjectNameOption::option($ctx, $ProjectNameOption::DERIVED{allowmethod}), $method_val)) {
    my $allow_method = ProjectNameOption::listed(
      ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'allow.method'}));
    die $ctx->make_error('spec_method_allow', "Method \"$method_val\" not allowed by SDK option "
      . $ProjectNameOption::OPTION{'allow.method'}{path} . " value: \"$allow_method\"");
  }
  my $params = ProjectNameUtilities::direct_params($ctx, $path, $fetchargs->{params});
  my $query = { %{ $fetchargs->{query} || {} } };
  my $headers = $utility->{prepare_headers}->($ctx);

  my $base = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{base});
  $base = '' unless defined $base && !ref $base;
  my $prefix = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'path.prefix'});
  $prefix = '' unless defined $prefix && !ref $prefix;
  my $suffix = ProjectNameOption::option($ctx, $ProjectNameOption::OPTION{'path.suffix'});
  $suffix = '' unless defined $suffix && !ref $suffix;

  $ctx->{spec} = ProjectNameSpec->new({
    'base' => $base, 'prefix' => $prefix, 'suffix' => $suffix,
    'path' => $path, 'method' => $method_val,
    'params' => $params, 'query' => $query, 'headers' => $headers,
    'body' => $fetchargs->{body},
    'step' => 'start',
  });

  # A raw request has no point to declare its response type, so it asks
  # for the JSON it reads: an API that negotiates on Accept otherwise
  # answers in its own default format. A caller's own accept wins.
  $ctx->{spec}{headers}{'accept'} = 'application/json'
    unless grep { 'accept' eq lc $_ } keys %{ $ctx->{spec}{headers} };

  my (undef, $err) = $utility->{prepare_auth}->($ctx);
  die $err if $err;

  # make_fetch_def returns a (fetchdef, err) tuple; destructure it and
  # return just the fetchdef hashref (dying on error) so callers -
  # including direct(), which indexes fetchdef->{url} - receive a hashref,
  # mirroring the ts/py/rb prepare().
  my ($fetchdef, $fd_err) = $utility->{make_fetch_def}->($ctx);
  die $fd_err if $fd_err;

  return $fetchdef;
}

# Raw endpoint access is operator-controllable, like every entity op.
# Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
# either one reaches the same endpoint.
sub direct {
  my ($self, @fetchargs) = @_;

  return $self->_op_denied('direct') unless $self->_op_allowed('direct');

  return $self->_raw_request(@fetchargs);
}

# Is this raw-access op permitted by the SDK's allow.op option?
sub _op_allowed {
  my ($self, $op) = @_;
  return ProjectNameOption::allows(
    ProjectNameOption::option($self->{_rootctx}, $ProjectNameOption::DERIVED{allowop}), $op);
}

sub _op_denied {
  my ($self, $op) = @_;
  my $allow = ProjectNameOption::option($self->{_rootctx}, $ProjectNameOption::OPTION{'allow.op'});
  $allow = '' unless defined $allow && !ref $allow;
  return {
    'ok' => 0,
    'err' => "ProjectNameSDK: $op: operation not allowed by" .
      ' SDK option ' . $ProjectNameOption::OPTION{'allow.op'}{path} . " value: \"$allow\"",
  };
}

# Ungated request path shared by direct and graphql, each of which checks its
# own allow.op token first. Private, rather than a flag on fetchargs: a
# caller-supplied marker would let anyone opt straight back out of the gate
# by passing it.
sub _raw_request {
  my ($self, @given) = @_;
  my $utility = $self->{_utility};

  # direct() is the raw-HTTP escape hatch: it always returns a result hash
  # ({ ok => ..., ... }) and never dies. prepare() dies on error, so trap
  # that and surface it in the hash.
  my ($fetchargs, $refused);
  my $fetchdef = eval {
    ($fetchargs, $refused) = ProjectNameUtilities::direct_args(@given);
    $self->prepare(defined $refused ? @given : $fetchargs);
  };
  if (my $prep_err = $@) {
    return { 'ok' => 0, 'err' => $prep_err };
  }

  my $ctx = $utility->{make_context}->({
    'opname' => 'direct',
    'ctrl' => ProjectNameUtilities::direct_ctrl($fetchargs),
  }, $self->{_rootctx});
  $ctx->{out}{direct} = { 'query' => $fetchargs->{query}, 'path' => $fetchargs->{path} };

  my $url = defined $fetchdef->{url} ? $fetchdef->{url} : '';
  my ($fetched, $fetch_err) = $utility->{fetcher}->($ctx, $url, $fetchdef);

  if ($fetch_err) {
    ProjectNameUtilities::cancel_body($fetched);
    # An error object of another class is the fetcher's own, and is handed
    # back as it is: clean would hand back a copy of it.
    my $own = Scalar::Util::blessed($fetch_err) && !$fetch_err->isa('ProjectNameError');
    return { 'ok' => 0, 'err' => $own ? $fetch_err : $utility->{clean}->($ctx, $fetch_err) };
  }

  if (!defined $fetched) {
    return {
      'ok' => 0,
      'err' => $ctx->make_error('direct_no_response', 'response: undefined'),
    };
  }

  if (Voxgig::Struct::ismap($fetched)) {
    my $status = ProjectNameHelpers::to_int(
      ProjectNameHelpers::gp($fetched, 'status'));
    my $headers = ProjectNameHelpers::gp($fetched, 'headers') || {};

    # No-body responses (204, 304) and explicit zero content-length must
    # skip JSON parsing - calling json() on an empty body errors.
    my $content_length = Voxgig::Struct::ismap($headers)
      ? $headers->{'content-length'} : undef;
    my $no_body = (204 == $status || 304 == $status
      || (defined $content_length && '0' eq "$content_length")) ? 1 : 0;

    my $events = ProjectNameUtilities::is_event_stream($status, $headers);
    my $json_data;
    my $body_err;
    my $jf = ProjectNameHelpers::gp($fetched, 'json');
    my $reads = !$no_body && ref $jf eq 'CODE' && ProjectNameUtilities::has_body($fetched);
    unless ($no_body) {
      my $read = !$reads || eval { $json_data = $jf->(); 1 };
      my $raised = $read ? undef : $@;
      my $body = ProjectNameHelpers::gp($fetched, 'body');
      if ((!$read || ProjectNameHelpers::gp($fetched, 'unreadable'))
        && !($events && defined $body && !ref $body)) {
        my $reason = ProjectNameHelpers::gp($fetched, 'statusText');
        my $failed = ($status >= 200 && $status < 300) ? undef
          : $ctx->make_error('request_status',
            "request: $status: " . (defined $reason ? $reason : ''));
        my $sent = $fetchdef->{headers};
        $body_err = $read
          ? ProjectNameUtilities::unreadable_body($ctx, $status, $headers, $body, $sent, $failed)
          : ProjectNameUtilities::body_error($ctx, $status, $headers, $sent, $failed, $raised);
      }
    }
    # An answer whose body direct() does not read is let go.
    ProjectNameUtilities::cancel_body($fetched) unless $reads;

    my $out = {
      'ok' => (!defined $body_err && $status >= 200 && $status < 300) ? 1 : 0,
      'status' => $status,
      'headers' => $headers,
      'data' => $json_data,
    };
    # Bytes are not text: decoding them would invent characters.
    my $text = $no_body ? '' : ProjectNameHelpers::gp($fetched, 'body');
    $out->{text} = $text
      if defined $text && !ref $text && !ProjectNameUtilities::is_binary_response(undef,
        ProjectNameUtilities::header_value($headers, 'content-type'));
    $out->{data} = ProjectNameUtilities::body_text($text)
      if $events && defined $out->{text} && (!defined $json_data || Voxgig::Struct::is_jnull($json_data));
    if (defined $body_err) {
      $body_err->{status} = $status;
      $out->{err} = $utility->{clean}->($ctx, $body_err);
    }
    return $out;
  }

  return {
    'ok' => 0,
    'err' => $ctx->make_error('direct_invalid', 'invalid response type'),
  };
}

# Raw GraphQL access: the pressure valve that makes the generated surface's
# deliberate omissions (per-call selection sets, typed filter builders,
# batching, subscriptions) livable — the whole schema stays reachable.
#
# Thin wrapper over the same prepare/fetch path direct uses, with the one
# thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP 200 as
# a top-level `errors` array, so status alone would report a failed query as
# ok.
#
# NOTE: like direct, this bypasses the feature pipeline: no feature hook runs
# on this path.
sub graphql {
  my ($self, $query, $variables, $ctrl) = @_;

  return $self->_op_denied('graphql') unless $self->_op_allowed('graphql');

  my $res = $self->_raw_request({
    'method' => 'POST',
    'headers' => { 'content-type' => 'application/json' },
    'body' => {
      'query' => defined $query ? $query : '',
      'variables' => ProjectNameUtilities::record($variables) || {},
    },
    'ctrl' => (ref $ctrl eq 'HASH') ? $ctrl : {},
  });

  return $res unless ref $res eq 'HASH';

  # Errors are read BEFORE any status check: a GraphQL parse or validation
  # failure comes back as HTTP 400 carrying the standard { errors: [...] }
  # body, and the raw path represents a non-2xx as ok:0 with no err — so
  # returning early on status would discard the server's own diagnostics,
  # which are the only useful part of that response.
  my $errors = ProjectNameHelpers::gpath($res, 'data.errors');

  if (ref $errors eq 'ARRAY' && 0 < scalar @$errors) {
    my $first = $errors->[0];
    my $msg = (ref $first eq 'HASH') ? $first->{'message'} : undef;
    $msg = 'graphql error' unless defined $msg && $msg ne '';
    my $err = $self->{_rootctx}->make_error(ProjectNameUtilities::graphql_error_code($first),
      "ProjectNameSDK: graphql: $msg");
    $err->{status} = $res->{'status'};
    $res->{'ok'} = 0;
    $res->{'err'} = $self->{_utility}->{clean}->($self->{_rootctx}, $err);
    $res->{'graphql'} = $errors;
  }

  return $res;
}

# <[SLOT]>

sub test {
  my ($class, $testopts, $sdkopts) = @_;
  $sdkopts = {} unless Voxgig::Struct::ismap($sdkopts);
  $sdkopts = Voxgig::Struct::clone(ProjectNameUtilities::named_options($sdkopts));

  $testopts = Voxgig::Struct::clone(ProjectNameUtilities::plain($testopts));
  $testopts = {} unless Voxgig::Struct::ismap($testopts);
  $testopts->{active} = Voxgig::Struct::JTRUE();

  # Each test option goes where the model puts it.
  Voxgig::Struct::setpath($sdkopts, $ProjectNameOption::OPTION{feature}{path} . '.test', {});
  Voxgig::Struct::setpath($sdkopts, ProjectNameOption::feature_path('test', $_), $testopts->{$_})
    for sort keys %$testopts;

  my $sdk = $class->new($sdkopts);
  $sdk->{mode} = 'test';
  return $sdk;
}

1;
