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
require(Cwd::abs_path("$__dir/option.pm"));

package ProjectNameUtilities;

our %REGISTRY;

my $OPTION = \%ProjectNameOption::OPTION;

my @CLEAN = qw(active keys values mask hint min);

# The auth options a scheme sets, by the key after `auth.` in each option's id.
my @SCHEME_AUTH = qw(prefix basic in name);

# A credential is one by its record, wherever the model moves it.
my @SECRETS = grep { $_->{active} && $_->{secret} } ProjectNameOption::entries();

# The secrets feature supplies the credential at the transport, after the
# construction check and the auth step.
sub secrets_active {
  my ($options) = @_;
  return ProjectNameOption::secrets_active({ 'options' => $options });
}

# An option's value at its path in a map, by its id. Not `read`, which perl owns.
sub option_read {
  my ($map, $id) = @_;
  return ProjectNameOption::walk($map, option_path($id));
}

sub option_path {
  my ($id) = @_;
  return defined $OPTION->{$id} ? $OPTION->{$id}{path} : $id;
}

# Sets a value at a path, making the maps on the way.
sub option_place {
  my ($map, $path, $value) = @_;
  my @keys = split /\./, $path;
  my $last = pop @keys;
  my $node = $map;
  for my $key (@keys) {
    $node->{$key} = {} unless Voxgig::Struct::ismap($node->{$key});
    $node = $node->{$key};
  }
  $node->{$last} = $value;
  return;
}

sub option_drop {
  my ($map, $path) = @_;
  my @keys = split /\./, $path;
  my $last = pop @keys;
  my $node = $map;
  for my $key (@keys) {
    return unless Voxgig::Struct::ismap($node->{$key});
    $node = $node->{$key};
  }
  delete $node->{$last};
  return;
}

# A copy of the map with the value at the path left out; the given map is untouched.
sub option_without {
  my ($map, $path) = @_;
  my ($key, $rest) = split /\./, $path, 2;
  return $map unless Voxgig::Struct::ismap($map) && exists $map->{$key};
  my %out = %$map;
  if (defined $rest) {
    $out{$key} = option_without($map->{$key}, $rest);
  }
  else {
    delete $out{$key};
  }
  return \%out;
}

# A value as a caller passes it at a path: `{ 'a' => { 'b' => value } }`.
sub option_passed {
  my ($path, $value) = @_;
  $value = "{ '$_' => $value }" for reverse split /\./, $path;
  return $value;
}

sub add_secrets {
  my ($cleanctx, $opts) = @_;
  ProjectNameCleanSupport::add_sensitive($cleanctx,
    ProjectNameOption::walk($opts, $_->{path}), 1) for @SECRETS;
  return;
}

# The clean settings a map holds, by key, each read at its option's path.
sub clean_layer {
  my ($map) = @_;
  my %out;
  for my $key (@CLEAN) {
    my $val = option_read($map, "clean.$key");
    $out{$key} = $val if defined $val;
  }
  return \%out;
}

# Registration skips the clean settings wherever the model places them, and the
# extend instances, which are live objects rather than option data; the
# feature, entity and test blocks are clean's own to shape.
sub option_settings {
  my ($opts) = @_;
  my $out = option_without($opts, 'clean');
  $out = option_without($out, option_path("clean.$_")) for @CLEAN;
  return option_without($out, option_path('extend'));
}

# A copy of the config's options with the primary's auth options replaced by
# the scheme's, each at its option's path.
sub scheme_auth {
  my ($cfgopts, $auth) = @_;
  my $out = Voxgig::Struct::clone($cfgopts);
  option_place($out, option_path('auth'), {});
  for my $key (@SCHEME_AUTH) {
    if (exists $auth->{$key}) {
      option_place($out, option_path("auth.$key"), $auth->{$key});
    }
    else {
      option_drop($out, option_path("auth.$key"));
    }
  }
  return $out;
}

# The model's options for a feature sit beneath the caller's, key by key: a
# key the caller sets replaces the default whole, so a list is never merged.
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
  my $named = option_read($given, 'server.name');
  my $server;
  if (defined $named && !ref $named) {
    ($server) = grep { defined $_->{name} && $named eq $_->{name} } @servers;
  }
  elsif (!$str->(option_read($given, 'base'))) {
    $server = $servers[0];
  }
  my $asked = option_read($given, 'auth.scheme');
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
  my $primary = option_read($config->{options}, 'auth.in');
  $primary = 'header' unless $str->($primary);
  if ('hmac' ne ($found->{kind} // '') && $where->($found->{auth}) ne $primary) {
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('scheme_placement',
      "$sdkname: the auth scheme '$name' sends its credential in the "
      . $where->($found->{auth}) . ", and this client places one in the $primary", $ctx));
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
  my $options = Voxgig::Struct::ismap($ctx->{options}) ? $ctx->{options} : {};
  my $given = $options;

  my $config = $ctx->{config} || {};
  my $cfgopts = Voxgig::Struct::ismap($config->{options}) ? $config->{options} : {};
  my $sdkname = ProjectNameHelpers::gpath($config, 'main.name');
  $sdkname = 'SDK' unless defined $sdkname && !ref $sdkname && '' ne $sdkname;

  my $authpath = option_path('auth');
  my $fpath = option_path('feature');

  # Feature INSTANCES supplied at construction (the station adopt path) are
  # consumed by the constructor, so they are blessed objects, not data: kept
  # out of the clone and validation, and put back after. A retired extend
  # stays, to be refused below.
  my $xentry = $OPTION->{extend};
  my $extend_raw;
  if (defined $xentry && $xentry->{active} && ProjectNameOption::present($options, $xentry->{path})) {
    $extend_raw = ProjectNameOption::walk($options, $xentry->{path});
    $options = option_without($options, $xentry->{path});
  }

  # `auth => undef` is the documented way to disable auth outright, and
  # prepare_auth honours it before it ever reads the apikey. It cannot survive
  # validate, which either replaces a stored null with the default or rejects
  # it, so it is withheld for validate and put back. Suppliedness cannot be
  # recovered after validate, and only a present undef suppresses.
  my $authsuppressed = ProjectNameOption::present($options, $authpath)
    && !defined ProjectNameOption::walk($options, $authpath) ? 1 : 0;

  my $opts = Voxgig::Struct::clone($options);
  $opts = {} unless Voxgig::Struct::ismap($opts);

  # The secret registry exists BEFORE validation, fed from the raw input, so
  # the constructor's own rejection of a mistyped credential is clean too. An
  # absent setting is left out, or merge would erase the defaults.
  my $cleancfg = ProjectNameCleanSupport::make_config(Voxgig::Struct::merge([
    {}, clean_layer(ProjectNameSchema::optspec()),
    Voxgig::Struct::clone(clean_layer($cfgopts)), clean_layer($opts),
  ]));
  my $cleanctx = { 'cleancfg' => $cleancfg };
  ProjectNameCleanSupport::add_options($cleanctx, option_settings($opts));
  for my $block ($cfgopts, $opts) {
    for my $raw (@{ ProjectNameCleanSupport::splitvalues(option_read($block, 'clean.values')) }) {
      ProjectNameCleanSupport::add($cleanctx, $raw);
    }
  }

  option_drop($opts, $authpath) if $authsuppressed;

  # Feature add-order. The feature option may be given as an ordered ARRAY of
  # { name, active, ...opts } entries (the array position IS the order in
  # which features are added), or as a { name => {opts} } map. An array is
  # normalized to a map, and its order remembered; a map defaults to
  # test-first so the `test` mock transport is the base of the wrapper chain.
  my @featureorder;
  my $flist = ProjectNameOption::walk($opts, $fpath);
  if (Voxgig::Struct::islist($flist)) {
    my %fmap;
    for my $entry (@$flist) {
      next unless Voxgig::Struct::ismap($entry);
      my $name = $entry->{name};
      next unless defined $name && !ref $name;
      my %fopts = %$entry;
      delete $fopts{name};
      $fmap{$name} = \%fopts;
      push @featureorder, $name;
    }
    option_place($opts, $fpath, \%fmap);
  }
  add_secrets($cleanctx, $opts);

  # Refused before validation: a moved or retired option, naming where it is set now.
  my ($refused, $at, $moved) = ProjectNameOption::refused_option($opts);
  if (defined $refused) {
    my $retired = $refused->{retired};
    die ProjectNameCleanSupport::clean($cleanctx, $moved
      ? ProjectNameError->new('option_moved',
        "$sdkname: the $at option has moved: set $refused->{path} instead", $ctx)
      : ProjectNameError->new('option_retired', "$sdkname: the $at option is retired"
        . (!defined $retired || '' eq $retired ? '' : ": $retired"), $ctx));
  }

  my $fdefaults = feature_defaults($config->{feature}, ProjectNameOption::walk($opts, $fpath));
  option_place($opts, $fpath, $fdefaults) if defined $fdefaults;

  # The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  my $scheme = auth_scheme($ctx, $cleanctx, $config, $given, $authsuppressed, $sdkname);
  $cfgopts = scheme_auth($cfgopts, $scheme->{auth})
    if defined $scheme && Voxgig::Struct::ismap($scheme->{auth});

  # A key naming a real utility member REPLACES it; anything else is attached
  # as a custom extra, as ts's one setprop does both. Option keys are
  # camelCase, as ts spells them, and members snake_case, by one rule; a key
  # with an underscore is the caller's own name, so `make_error` stays an
  # extension rather than replacing the pipeline's. The registrar has already
  # populated every member, so `exists` tells a real one.
  my $custom_utils = option_read($given, 'utility');
  if (Voxgig::Struct::ismap($custom_utils) && $ctx->{utility}) {
    my $utility = $ctx->{utility};
    for my $k (keys %$custom_utils) {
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

  # THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE: schema.pm builds it from
  # the option records and each feature's own options, so an option is added
  # to the model, never here. Parsed once and shared: validate reads the spec
  # and writes into the options, never into the spec.
  my $optspec = ProjectNameSchema::optspec();

  # Perl has no native boolean, and `$BOOLEAN` matches only the struct's own
  # JTRUE/JFALSE, so `cache => 0` - what a perl author writes - is coerced at
  # the slots the spec says are boolean, rather than failing validation.
  ProjectNameHelpers::coerce_bools($opts, $optspec);

  my $sys_fetch = option_read($opts, 'system.fetch');

  # CLONE the config side: `config` is a process-wide singleton
  # (ProjectNameConfig::shared_config) and merge uses its nested hashes as merge
  # TARGETS, so without this one client's options (headers, server, ...) are
  # written into the shared config and inherited by every client after it.
  my $merged = Voxgig::Struct::merge([{}, Voxgig::Struct::clone($cfgopts), $opts]);
  add_secrets($cleanctx, $merged);
  # Collected, so the message is struct's own, without the place a die adds.
  my @verrs;
  my $validated = eval {
    Voxgig::Struct::validate($merged, given_optspec($optspec, $merged), { 'errs' => \@verrs })
  };
  if (my $verr = $@) {
    die ProjectNameCleanSupport::clean($cleanctx, $verr);
  }
  if (@verrs) {
    # The message quotes the offending value.
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('options_invalid',
      join(' | ', map { defined $_ ? "$_" : '' } @verrs), $ctx));
  }
  $opts = Voxgig::Struct::ismap($validated) ? $validated : {};

  option_place($opts, option_path('system.fetch'), $sys_fetch) if defined $sys_fetch;

  # Restore the suppression the optspec default would otherwise erase.
  option_place($opts, $authpath, undef) if $authsuppressed;

  option_place($opts, $xentry->{path}, $extend_raw)
    if defined $xentry && Voxgig::Struct::islist($extend_raw);

  my $testmode = ProjectNameHelpers::is_true(option_read($opts, 'test.active'))
    || ProjectNameHelpers::is_true(option_read($opts, 'feature.test.active')) ? 1 : 0;

  if (!$testmode) {
    my ($unset) = grep {
      my $val = ProjectNameOption::walk($opts, $_->{path});
      $_->{required}
        && (!defined $val || Voxgig::Struct::is_jnull($val) || (!ref $val && '' eq $val))
    } ProjectNameOption::entries();
    if (defined $unset) {
      die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('option_required',
        "$sdkname: the $unset->{path} option is required", $ctx));
    }
  }

  # A server named by the caller gives the base URL, unless the caller gave
  # one, and its own variables' defaults.
  my $basepath = option_path('base');
  my $named = option_read($given, 'server.name');
  my $server = option_read($opts, 'server.name');
  if (defined $named && !ref $named) {
    my @declared = grep { Voxgig::Struct::ismap($_) }
      @{ Voxgig::Struct::islist($config->{servers}) ? $config->{servers} : [] };
    my ($found) = grep { defined $_->{name} && $named eq $_->{name} } @declared;
    if (!defined $found) {
      my @names = map { defined $_->{name} ? $_->{name} : '' } @declared;
      die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('server_unknown',
        "$sdkname: no server is named '$named': the API declares "
        . (@names ? join(', ', @names) : 'none'), $ctx));
    }
    my $givenbase = option_read($given, 'base');
    option_place($opts, $basepath, $found->{url})
      unless defined $givenbase && !ref $givenbase && '' ne $givenbase;
    $server = $found->{variables};
  }

  # A templated base URL takes each {name} from the server option. An empty
  # value cannot make a working URL, so it fails construction, except in test
  # mode, where it becomes test-<name>.
  my $base = option_read($opts, 'base');
  if (defined $base && !ref $base && 0 <= index($base, '{')) {
    $server = ProjectNameHelpers::to_map($server) || {};
    my $fill = sub {
      my ($name) = @_;
      my $val = $server->{$name};
      return $val if defined $val && !ref $val && '' ne $val;
      return 'test-' . $name if $testmode;
      die ProjectNameError->new('server_var_required',
        "$sdkname: the server variable '$name' is required: the API base URL is '$base'"
        . ' - pass ' . option_passed(option_path('server.name'), "{ '$name' => '...' }")
        . ' in the SDK options', $ctx);
    };
    (my $resolved = $base) =~ s/\{([A-Za-z0-9_]+)\}/$fill->($1)/ge;
    option_place($opts, $basepath, $resolved);
  }

  # An active feature is one this SDK generates, or one an extend instance
  # carries (station's adopt path): the constructor can add no other.
  my @generated = sort keys %{ Voxgig::Struct::ismap($config->{feature}) ? $config->{feature} : {} };
  my %known = map { $_ => 1 } @generated,
    map { $_->get_name } grep { Scalar::Util::blessed($_) && $_->can('get_name') }
    @{ Voxgig::Struct::islist($extend_raw) ? $extend_raw : [] };
  my $fmap = ProjectNameHelpers::to_map(ProjectNameOption::walk($opts, $fpath)) || {};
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
    my $val = ProjectNameOption::walk($opts, $_);
    !(defined $val && !ref $val && '' ne $val)
  } @{ Voxgig::Struct::islist($credential) ? $credential : [] };
  if (@missing && !$authsuppressed && !$testmode && !secrets_active($opts)) {
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('auth_required',
      "$sdkname: the API requires a credential: set the " . join(' and ', @missing)
      . ' option' . (1 < @missing ? 's' : '') . ', or, for a client that calls only endpoints'
      . " needing no credential, pass $authpath => undef", $ctx));
  }

  if (defined $scheme && !$authsuppressed) {
    option_place($opts, option_path('auth.scheme'), $scheme->{name});
    if ('hmac' eq ($scheme->{kind} // '') && !$testmode
      && !ProjectNameHelpers::is_true(option_read($opts, 'feature.hmac.active'))) {
      my $which = (grep { 'hmac' eq $_ } @generated)
        ? 'is not active: set ' . ProjectNameOption::feature_path('hmac', 'active') . ', or'
        : 'is not in this SDK:';
      die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('hmac_inactive',
        "$sdkname: the auth scheme '" . ($scheme->{name} // '') . "' signs every request, and"
        . " the hmac feature that signs $which choose another scheme with "
        . option_path('auth.scheme'), $ctx));
    }
  }

  # Resolve the feature add-order: an explicit array order (above) wins, and
  # the names it leaves out follow it test-first, then sorted, so the outcome
  # is deterministic and `test` is the base transport of a map. A feature
  # this SDK generates is placed too where its switch sits outside the map.
  {
    my %listed = map { $_ => 1 } keys %$fmap;
    my %given = map { $_ => 1 } @featureorder;
    my @switched = grep {
      !$listed{$_} && ProjectNameHelpers::is_true(option_read($opts, "feature.$_.active"))
    } @generated;
    my @names = sort grep { !$given{$_} } keys(%listed), @switched;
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

  # Beside the options, not in them: options_map hands them to callers.
  $ctx->{cleancfg} = $cleancfg;

  # Again over the merged result: the config's own defaults can carry one.
  ProjectNameCleanSupport::add_options($cleanctx, option_settings($opts));

  # Last, once the options are final: each is read here, once, by its path.
  $ctx->{optable} = ProjectNameOption::make_option_table($opts, {
    'featureorder' => \@featureorder, 'testmode' => $testmode,
    'scheme' => defined $scheme && !$authsuppressed ? Voxgig::Struct::clone($scheme) : undef,
    'allowmethod' => ProjectNameOption::allow_set(option_read($opts, 'allow.method')),
    'allowop' => ProjectNameOption::allow_set(option_read($opts, 'allow.op')),
  });

  return $opts;
};

1;
