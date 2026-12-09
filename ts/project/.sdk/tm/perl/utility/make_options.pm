# ProjectName SDK utility: make_options

use strict;
use warnings;

use File::Basename ();
use Scalar::Util ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/../core/error.pm"));
require(Cwd::abs_path("$__dir/../schema.pm"));
require(Cwd::abs_path("$__dir/clean.pm"));

package ProjectNameUtilities;

our %REGISTRY;

# The model's options for a feature sit beneath the caller's, key by key: a
# key the caller sets replaces the default whole, so a list is never merged.
# The secrets feature supplies the credential at the transport, after the
# construction check and the auth step.
sub secrets_active {
  my ($options) = @_;
  return ProjectNameHelpers::is_true(ProjectNameHelpers::gpath($options, 'feature.secrets.active'));
}


sub feature_defaults {
  my ($cfgfeature, $feature) = @_;
  return undef if defined $feature && !Voxgig::Struct::ismap($feature);
  my %out = %{ $feature || {} };
  my $cfg = Voxgig::Struct::ismap($cfgfeature) ? $cfgfeature : {};
  for my $name (keys %$cfg) {
    my $dflt = Voxgig::Struct::ismap($cfg->{$name}) ? $cfg->{$name}{options} : undef;
    my $given = $out{$name};
    next unless Voxgig::Struct::ismap($dflt);
    next if !defined $given && !ProjectNameHelpers::is_true($dflt->{active});
    next if defined $given && !Voxgig::Struct::ismap($given);
    $out{$name} = { %{ Voxgig::Struct::clone($dflt) }, %{ $given || {} } };
  }
  return \%out;
}

# The caller's scheme, else the named server's, else the default server's
# where the caller gave no base, else the primary.
sub auth_scheme {
  my ($ctx, $cleanctx, $config, $given, $authsuppressed, $sdkname) = @_;
  my $str = sub { defined $_[0] && !ref $_[0] && '' ne $_[0] };
  my @schemes = grep { Voxgig::Struct::ismap($_) }
    @{ Voxgig::Struct::islist($config->{schemes}) ? $config->{schemes} : [] };
  return undef if $authsuppressed || !@schemes;

  my @servers = grep { Voxgig::Struct::ismap($_) }
    @{ Voxgig::Struct::islist($config->{servers}) ? $config->{servers} : [] };
  my $server;
  if (defined $given->{server} && !ref $given->{server}) {
    ($server) = grep { defined $_->{name} && $given->{server} eq $_->{name} } @servers;
  }
  elsif (!$str->($given->{base})) {
    $server = $servers[0];
  }
  my $asked = ProjectNameHelpers::gpath($given, 'auth.scheme');
  my $name = $str->($asked) ? $asked : ($server ? $server->{scheme} : undef);
  return $schemes[0] unless $str->($name);

  # A declared name, else a kind exactly one scheme has.
  my ($found) = grep { defined $_->{name} && $name eq $_->{name} } @schemes;
  my @kinded = grep { defined $_->{kind} && $name eq $_->{kind} } @schemes;
  $found = $kinded[0] if !defined $found && 1 == @kinded;
  if (!defined $found && 1 < @kinded) {
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('scheme_ambiguous',
      "$sdkname: the API declares " . scalar(@kinded) . " '$name' schemes: name one of "
      . join(', ', map { $_->{name} // '' } @kinded), $ctx));
  }
  if (!defined $found) {
    my @names = grep { '' ne $_ } map { $_->{name} // '' } @schemes;
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('scheme_unknown',
      "$sdkname: no auth scheme is named '$name': the API declares "
      . (@names ? join(', ', @names) : 'none'), $ctx));
  }

  # prepare_auth places a credential where the primary scheme does, and nowhere else.
  my $where = sub {
    my ($auth) = @_;
    my $in = Voxgig::Struct::ismap($auth) ? $auth->{in} : undef;
    $str->($in) ? $in : 'header';
  };
  my $cfgauth = ProjectNameHelpers::gpath($config, 'options.auth');
  if ('hmac' ne ($found->{kind} // '') && $where->($found->{auth}) ne $where->($cfgauth)) {
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('scheme_placement',
      "$sdkname: the auth scheme '$name' sends its credential in the "
      . $where->($found->{auth}) . ', and this client places one in the ' . $where->($cfgauth),
      $ctx));
  }

  return $found;
}

# The spec less the optional entries the options leave out, one per set:
# validating their alternatives is the bulk of a client's construction.
my %GIVEN_OPTSPEC;

sub given_optspec {
  my ($optspec, $opts) = @_;
  my @top = unused_optional($optspec, $opts);
  my @named = unused_optional($optspec->{feature}, $opts->{feature});
  return $optspec unless @top || @named;
  return $GIVEN_OPTSPEC{ join("\0", @top, '', @named) } //= do {
    my $spec = Voxgig::Struct::clone($optspec);
    delete $spec->{$_} for @top;
    delete $spec->{feature}{$_} for @named;
    $spec;
  };
}

# An absent value gives no keys. A map spec left with no named key validates
# as open, unless its `$CHILD` names every given key anyway.
sub unused_optional {
  my ($spec, $given) = @_;
  $given //= {};
  return () unless Voxgig::Struct::ismap($spec) && Voxgig::Struct::ismap($given);
  my @keys = @{ Voxgig::Struct::keysof($spec) };
  my @drop = grep { !/\$/ && !exists $given->{$_} && optional_entry($spec->{$_}) } @keys;
  my %drop = map { $_ => 1 } @drop;
  my $named = grep { !/\$/ && !$drop{$_} } @keys;
  return ($named || Voxgig::Struct::haskey($spec, '`$CHILD`')) ? @drop : ();
}

# [`$NOF`, {min => 1}, ..., `$NIL`]: an absent value passes it and stays absent.
sub optional_entry {
  my ($spec) = @_;
  return 0 unless Voxgig::Struct::islist($spec) && 2 < @$spec;
  my ($first, $count, $last) = ($spec->[0], $spec->[1], $spec->[-1]);
  return 0 unless !ref $first && '`$NOF`' eq $first && !ref $last && '`$NIL`' eq $last;
  return 0 unless Voxgig::Struct::ismap($count)
    && 1 == @{ Voxgig::Struct::keysof($count) };
  my $min = $count->{min};
  return defined $min && !ref $min && '1' eq $min ? 1 : 0;
}

# (ProjectNameContext $ctx) -> HashRef
$REGISTRY{make_options} = sub {
  my ($ctx) = @_;
  my $options = $ctx->{options} || {};

  # Merge custom utility overrides.
  #
  # A key naming a real utility member REPLACES it; anything else is attached
  # as a custom extra. This mirrors ts, where the utility is an open object
  # and one setprop does both.
  #
  # Without the replace half this was a no-op: every entry went to
  # `{utility}{custom}`, which nothing reads, so a caller passing
  # `utility => { fetcher => $my_transport }` - the documented way to script
  # the transport, and the seam the shared feature corpus runs on - was
  # silently ignored while ts and js honoured it.
  #
  # Option keys are camelCase, as ts spells them; members here are
  # snake_case. Converting rather than listing keeps the mapping to one rule,
  # so a utility added later is overridable without touching this. The
  # registrar has already populated every member, so `exists` is the test for
  # "is this a real one" - once the key is known to be a PUBLIC name.
  my $custom_utils = ProjectNameHelpers::gp($options, 'utility');
  if (Voxgig::Struct::ismap($custom_utils) && $ctx->{utility}) {
    my $utility = $ctx->{utility};
    for my $k (keys %$custom_utils) {
      # Public utility names are camelCase and carry no underscore, so an
      # underscore means the caller named something of their own - possibly
      # the INTERNAL spelling of a real member. `make_error` must stay an
      # extension in `custom`; replacing the pipeline function with it (ts,
      # js and go all keep it) would break the error path on the next
      # request, silently.
      my $public_name = ($k !~ /_/);
      my $member = $k;
      $member =~ s/([A-Z])/'_' . lc($1)/ge;
      if ($public_name && 'custom' ne $member && exists $utility->{$member}) {
        $utility->{$member} = $custom_utils->{$k};
      }
      else {
        $utility->{custom}{$k} = $custom_utils->{$k};
      }
    }
  }

  # Feature INSTANCES supplied at construction (the station adopt path):
  # consumed by the constructor's extend loop, so they are blessed class
  # instances, not data. This is the perl form of the ts/rb targets'
  # `extend => $ANY` optspec entry: this port deep-clones its options, and
  # Voxgig::Struct::clone would flatten a blessed feature to a plain
  # unblessed hash (and validate rejects the key outright), so the RAW
  # list is captured here and re-attached after validation - the
  # system.fetch idiom. Without this the seam is dead: the constructor
  # reads options.extend, but clone/validate dropped the instances.
  my $extend_raw = ProjectNameHelpers::gp($options, 'extend');

  # `auth => undef` is the documented way to disable auth outright, and
  # prepare_auth honours it before it ever reads the apikey. It cannot survive
  # validate: depending on the struct port a stored null is either REPLACED by
  # the optspec default - transmitting the credential the caller withheld - or
  # REJECTED outright. Withhold the key for validate, then put the undef back.
  # Same fix as ts/js/go make_options.
  #
  # Suppliedness cannot be recovered after validate, hence here, and it must
  # tell an ABSENT auth from a present undef: exists rather than defined,
  # which is false for both.
  my $authsuppressed =
    (ref($options) eq 'HASH' && exists $options->{auth} && !defined $options->{auth}) ? 1 : 0;

  my $opts = Voxgig::Struct::clone($options);

  delete $opts->{auth} if $authsuppressed && ref($opts) eq 'HASH';
  $opts = {} unless Voxgig::Struct::ismap($opts);
  delete $opts->{extend};

  my $config = $ctx->{config} || {};
  my $cfgopts = Voxgig::Struct::ismap($config->{options}) ? $config->{options} : {};

  # The secret registry exists BEFORE validation, fed from the raw input, so
  # the constructor's own rejection of a mistyped credential is clean too.
  my $cleancfg = ProjectNameCleanSupport::make_config(Voxgig::Struct::merge([
    {},
    grep { Voxgig::Struct::ismap($_) }
      (Voxgig::Struct::clone(ProjectNameSchema::optspec()->{clean}),
        Voxgig::Struct::clone($cfgopts->{clean}), $opts->{clean}),
  ]));
  my $cleanctx = { 'cleancfg' => $cleancfg };
  my %rawscan = %$opts;
  delete $rawscan{clean};
  ProjectNameCleanSupport::add_options($cleanctx, \%rawscan);
  for my $block ($cfgopts, $opts) {
    for my $raw (@{ ProjectNameCleanSupport::splitvalues(ProjectNameHelpers::gpath($block, 'clean.values')) }) {
      ProjectNameCleanSupport::add($cleanctx, $raw);
    }
  }

  # Feature add-order. options.feature may be given as an ordered ARRAY of
  # { name, active, ...opts } entries (the array position IS the order in
  # which features are added), or as a { name => {opts} } map. Normalize an
  # array to a map (so merge/validate/init are unchanged) and remember the
  # explicit order; a map defaults to test-first so the `test` mock transport
  # is installed as the base of the transport wrapper chain.
  my @featureorder;
  my $feature_raw = ProjectNameHelpers::gp($opts, 'feature');
  if (Voxgig::Struct::islist($feature_raw)) {
    my %fmap;
    for my $entry (@$feature_raw) {
      next unless Voxgig::Struct::ismap($entry);
      my $name = ProjectNameHelpers::gp($entry, 'name');
      next unless defined $name && !ref $name;
      my %fopts = %$entry;
      delete $fopts{name};
      $fmap{$name} = \%fopts;
      push @featureorder, $name;
    }
    $opts->{feature} = \%fmap;
  }

  my $fdefaults = ProjectNameUtilities::feature_defaults($config->{feature}, $opts->{feature});
  $opts->{feature} = $fdefaults if defined $fdefaults;

  my $sdkname = ProjectNameHelpers::gpath($config, 'main.name');
  $sdkname = 'SDK' unless defined $sdkname && !ref $sdkname && '' ne $sdkname;
  my $given = ref($options) eq 'HASH' ? $options : {};

  # The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  my $scheme = ProjectNameUtilities::auth_scheme($ctx, $cleanctx, $config, $given,
    $authsuppressed, $sdkname);
  $cfgopts = { %$cfgopts, auth => $scheme->{auth} }
    if defined $scheme && Voxgig::Struct::ismap($scheme->{auth});

  # THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
  #
  # Built from the model: `main.kit.optspec` for the standard options, plus one
  # entry per feature this target carries, from that feature's own
  # `config.options` / `config.optspec`. Editing this file to add an option
  # would put it back where it was - one of twenty hand-maintained copies of a
  # schema nothing cross-checked - so add it to the model instead and every
  # ported target validates it.
  #
  # It also carries perl's booleans correctly without anyone remembering to:
  # schema.pm parses its JSON, so every boolean slot holds the JTRUE/JFALSE
  # singleton `$BOOLEAN` matches, where the literal this replaces had to name
  # them by hand.
  #
  # Parsed once and shared: validate reads the spec and writes into the
  # options, never into the spec.
  my $optspec = ProjectNameSchema::optspec();

  # Normalize plain-scalar booleans at the slots the SPEC says are boolean, so
  # validation sees proper JSON booleans. AFTER the spec is in hand, because
  # this reads it: perl has no native boolean, and `$BOOLEAN` matches only the
  # struct's own JTRUE/JFALSE singletons, so `cache => 0` - what a perl author
  # writes - is otherwise a validation error rather than a false.
  ProjectNameHelpers::coerce_bools($opts, $optspec);

  my $sys_fetch = ProjectNameHelpers::gpath($opts, 'system.fetch');

  # CLONE the config side: `config` is a process-wide singleton
  # (ProjectNameConfig::shared_config) and merge uses its nested hashes as merge
  # TARGETS, so without this one client's options (headers, server, ...) are
  # written into the shared config and inherited by every client after it.
  my $merged = Voxgig::Struct::merge([{}, Voxgig::Struct::clone($cfgopts), $opts]);
  my $validated = eval {
    Voxgig::Struct::validate($merged, given_optspec($optspec, $merged))
  };
  if (my $verr = $@) {
    die ProjectNameCleanSupport::clean($cleanctx, $verr);
  }
  $opts = Voxgig::Struct::ismap($validated) ? $validated : {};

  # Restore the suppression the optspec default would otherwise erase.
  $opts->{auth} = undef if $authsuppressed;

  if ($sys_fetch) {
    $opts->{system} = {} unless Voxgig::Struct::ismap($opts->{system});
    $opts->{system}{fetch} = $sys_fetch;
  }

  # Re-attach the raw extend instances captured above.
  if (Voxgig::Struct::islist($extend_raw)) {
    $opts->{extend} = $extend_raw;
  }

  # A templated base URL takes each {name} from options.server. An empty value
  # cannot make a working URL, so it fails construction, except in test mode,
  # where it becomes test-<name>.
  my $testmode = ProjectNameHelpers::is_true(ProjectNameHelpers::gpath($opts, 'test.active'))
    || ProjectNameHelpers::is_true(ProjectNameHelpers::gpath($opts, 'feature.test.active'));

  # A server named by the caller gives the base URL, unless the caller gave
  # one, and its own variables' defaults.
  my $server = $opts->{server};
  if (defined $given->{server} && !ref $given->{server}) {
    my @declared = grep { Voxgig::Struct::ismap($_) }
      @{ Voxgig::Struct::islist($config->{servers}) ? $config->{servers} : [] };
    my ($named) = grep { defined $_->{name} && $given->{server} eq $_->{name} } @declared;
    if (!defined $named) {
      my @names = map { defined $_->{name} ? $_->{name} : '' } @declared;
      die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('server_unknown',
        "$sdkname: no server is named '$given->{server}': the API declares "
        . (@names ? join(', ', @names) : 'none'), $ctx));
    }
    my $givenbase = $given->{base};
    $opts->{base} = $named->{url}
      unless defined $givenbase && !ref $givenbase && '' ne $givenbase;
    $server = $named->{variables};
  }

  my $base = $opts->{base};
  if (defined $base && !ref $base && 0 <= index($base, '{')) {
    $server = ProjectNameHelpers::to_map($server) || {};
    my $fill = sub {
      my ($name) = @_;
      my $val = $server->{$name};
      return $val if defined $val && !ref $val && '' ne $val;
      return 'test-' . $name if $testmode;
      die ProjectNameError->new('server_var_required',
        "$sdkname: the server variable '$name' is required: the API base URL is '$base'"
        . " - pass { 'server' => { '$name' => '...' } } in the SDK options", $ctx);
    };
    (my $resolved = $base) =~ s/\{([A-Za-z0-9_]+)\}/$fill->($1)/ge;
    $opts->{base} = $resolved;
  }

  # An active feature is one this SDK generates, or one an extend instance
  # carries (station's adopt path): the constructor can add no other.
  my @generated = sort keys %{ Voxgig::Struct::ismap($config->{feature}) ? $config->{feature} : {} };
  my %known = map { $_ => 1 } @generated,
    map { $_->get_name } grep { Scalar::Util::blessed($_) && $_->can('get_name') }
    @{ Voxgig::Struct::islist($opts->{extend}) ? $opts->{extend} : [] };
  my $fmap = ProjectNameHelpers::to_map($opts->{feature}) || {};
  my ($unknown) = grep {
    my $fopts = ProjectNameHelpers::to_map($fmap->{$_});
    !$known{$_} && $fopts && ProjectNameHelpers::is_true($fopts->{active})
  } sort keys %$fmap;
  if (defined $unknown) {
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('feature_unknown',
      "$sdkname: no feature is named '$unknown': the SDK generates "
      . (@generated ? join(', ', @generated) : 'none'), $ctx));
  }

  # Refused without the credential the scheme needs, unless auth is off, the
  # client is in test mode, or the secrets feature supplies it later.
  my $credential = defined $scheme && Voxgig::Struct::islist($scheme->{credential})
    ? $scheme->{credential} : $config->{credential};
  my @missing = grep {
    my $val = $opts->{$_};
    !(defined $val && !ref $val && '' ne $val)
  } @{ Voxgig::Struct::islist($credential) ? $credential : [] };
  if (@missing && !$authsuppressed && !$testmode && !secrets_active($opts)) {
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('auth_required',
      "$sdkname: the API requires a credential: set the " . join(' and ', @missing)
      . ' option' . (1 < @missing ? 's' : '') . ', or, for a client that calls only endpoints'
      . ' needing no credential, pass auth => undef', $ctx));
  }

  if (defined $scheme) {
    $opts->{auth}{scheme} = $scheme->{name} if Voxgig::Struct::ismap($opts->{auth});
    if ('hmac' eq ($scheme->{kind} // '') && !$testmode
      && !ProjectNameHelpers::is_true(ProjectNameHelpers::gpath($opts, 'feature.hmac.active'))) {
      my $which = (grep { 'hmac' eq $_ } @generated)
        ? 'is not active: set feature.hmac.active, or' : 'is not in this SDK:';
      die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('hmac_inactive',
        "$sdkname: the auth scheme '" . ($scheme->{name} // '') . "' signs every request, and"
        . " the hmac feature that signs $which choose another scheme with auth.scheme", $ctx));
    }
  }

  # Resolve the feature add-order: an explicit array order (above) wins, and
  # the names it leaves out follow it test-first, then sorted, so the outcome
  # is deterministic and `test` is the base transport of a map.
  {
    my $fmap = ProjectNameHelpers::to_map(
      ProjectNameHelpers::gp($opts, 'feature')) || {};
    my %given = map { $_ => 1 } @featureorder;
    my @names = sort grep { !$given{$_} } keys %$fmap;
    my @rest = (grep { 'test' eq $_ } @names)
      ? ('test', grep { 'test' ne $_ } @names)
      : @names;

    # Station special case, mirroring test's: its transport wrap must
    # sit immediately outside the base transport (inside every other
    # transport wrap), so map-form activation hoists it to just after
    # test - or first, when no test entry exists. Without this the
    # sorted default would init station last and wrap OUTSIDE the
    # recording features, turning its wire-truth events into fiction.
    my ($si) = grep { 'station' eq $rest[$_] } 0 .. $#rest;
    if (defined $si) {
      splice @rest, $si, 1;
      my ($ti) = grep { 'test' eq $rest[$_] } 0 .. $#rest;
      splice @rest, (defined $ti ? $ti + 1 : 0), 0, 'station';
    }
    push @featureorder, @rest;
  }

  $opts->{__derived__} = {
    'featureorder' => \@featureorder, 'testmode' => ($testmode ? 1 : 0),
    'scheme' => defined $scheme ? Voxgig::Struct::clone($scheme) : undef,
  };

  # Beside the options, not in them: options_map hands them to callers.
  $ctx->{cleancfg} = $cleancfg;

  # Again over the merged result: the config's own defaults can carry one.
  # The extend instances are live objects, not option data.
  my %scan = %$opts;
  delete @scan{qw(__derived__ extend clean)};
  ProjectNameCleanSupport::add_options($cleanctx, \%scan);

  return $opts;
};

1;
