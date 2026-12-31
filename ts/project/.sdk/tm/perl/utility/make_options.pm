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
require(Cwd::abs_path("$__dir/plain.pm"));
require(Cwd::abs_path("$__dir/ring.pm"));

package ProjectNameUtilities;

our %REGISTRY;

my $OPTION = \%ProjectNameOption::OPTION;

# The options whose names the caller chooses.
my @NAMED = qw(headers params server.variable);

# The auth options a scheme sets, by the key after `auth.` in each option's id.
my @SCHEME_AUTH = qw(prefix name);

# A credential is one by its record, wherever the model moves it.
my @SECRETS = grep { $_->{active} && $_->{secret} } ProjectNameOption::entries();

# The options whose type the spec cannot default: lists and integers.
my @TYPED = grep {
  $_->{active} && defined $_->{default} && !Voxgig::Struct::is_jnull($_->{default})
} ProjectNameOption::entries();

my $CLEAN_DEFAULTS = ProjectNameCleanSupport::clean_defaults();

# The clean settings, wherever the model places them.
my @CLEAN_PATHS = ('clean', map { option_path("clean.$_") } sort keys %$CLEAN_DEFAULTS);

# The secrets and station features supply the credential at the transport,
# after the construction check and the auth step.
sub secrets_active {
  my ($options) = @_;
  return ProjectNameOption::secrets_active({ 'options' => $options });
}

# Whether the constructor turns a feature on, asked before there is a table.
sub feature_active {
  my ($options, $name) = @_;
  return ProjectNameHelpers::is_true(
    ProjectNameOption::feature_option({ 'options' => $options }, $name, 'active'));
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

# A caller's options, with the booleans of a JSON module as the struct library's,
# those names from any form that holds them, and the records that seed the mock
# as JSON has them. The caller's own maps stay as they are.
# (HashRef $options) -> HashRef
sub named_options {
  my ($options) = @_;
  my $out = own_bools($options);
  my $place = sub { $out = ProjectNameOption::within($out, [split /\./, $_[0]], $_[1]) };

  for my $path (map { option_path($_) } @NAMED) {
    my $names = name_map(ProjectNameOption::walk($out, $path));
    $place->($path, $names) if defined $names;
  }
  my $seeds = ProjectNameOption::feature_path('test', 'entity');
  $place->($seeds, plain(ProjectNameOption::walk($out, $seeds))) if ProjectNameOption::present($out, $seeds);

  my $list = option_read($out, 'feature');
  $place->(option_path('feature'), [map {
    Voxgig::Struct::ismap($_) && 'test' eq ($_->{name} // '') && defined $_->{entity}
      ? { %$_, entity => plain($_->{entity}) } : $_
  } @$list]) if Voxgig::Struct::islist($list);
  return $out;
}

# Sets a value at a path, making the maps absent on the way. A value on the
# way that is not a map is left for validation to refuse.
sub option_place {
  my ($map, $path, $value) = @_;
  my @keys = split /\./, $path;
  my $last = pop @keys;
  my $node = $map;
  for my $key (@keys) {
    $node->{$key} = {} unless defined $node->{$key};
    return unless Voxgig::Struct::ismap($node->{$key});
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

# A value as a caller passes it at a path, in the words every target prints:
# `{ a: { b: value } }`.
sub option_passed {
  my ($path, $value) = @_;
  $value = "{ $_: $value }" for reverse split /\./, $path;
  return $value;
}

sub add_secrets {
  my ($cleanctx, $opts) = @_;
  ProjectNameCleanSupport::add_sensitive($cleanctx,
    ProjectNameOption::walk($opts, $_->{path}), 1) for @SECRETS;
  return;
}

# A perl caller writes a boolean as a plain scalar, as the validation below
# coerces it.
sub same_kind {
  my ($val, $dflt) = @_;
  my $kind = ProjectNameOption::kind_of($dflt);
  return 1 if 'boolean' eq $kind && !ref $val;
  return $kind eq ProjectNameOption::kind_of($val) ? 1 : 0;
}

# Registration skips the clean settings wherever the model places them, and the
# extend instances, which are live objects rather than option data; the
# feature blocks are clean's own to shape.
sub option_settings {
  my ($opts) = @_;
  my $out = $opts;
  $out = option_without($out, $_) for @CLEAN_PATHS;
  return option_without($out, option_path('extend'));
}

# The over values on base, which it changes: maps merge at every depth, and
# anything else, a list among them, replaces what is beneath it. Perl's undef
# is no value.
sub overlay {
  my ($base, $over) = @_;
  return defined $over ? $over : $base
    unless ProjectNameOption::is_map($base) && ProjectNameOption::is_map($over);
  $base->{$_} = overlay($base->{$_}, $over->{$_}) for keys %$over;
  return $base;
}

# A copy of the config's options with the primary's auth options replaced by
# the scheme's, each at its option's path.
sub scheme_auth {
  my ($cfgopts, $auth) = @_;
  my $out = Voxgig::Struct::clone($cfgopts);
  for my $key (@SCHEME_AUTH) {
    if (defined $auth->{$key}) {
      option_place($out, option_path("auth.$key"), $auth->{$key});
    }
    else {
      option_drop($out, option_path("auth.$key"));
    }
  }
  return $out;
}

# Whether a feature starts: its switch may sit outside the feature map.
sub starts {
  my ($name, $dflt, @layers) = @_;
  my $path = ProjectNameOption::feature_path($name, 'active');
  my ($given) = grep { defined } map { ProjectNameOption::walk($_, $path) } @layers;
  return ProjectNameHelpers::is_true(defined $given ? $given : $dflt->{active});
}

# The model's options for a feature sit beneath the caller's.
sub feature_defaults {
  my ($cfgfeature, $feature, @layers) = @_;
  return $feature if defined $feature && !ProjectNameOption::is_map($feature);
  my %out = %{ $feature || {} };
  my $cfg = Voxgig::Struct::ismap($cfgfeature) ? $cfgfeature : {};
  for my $name (keys %$cfg) {
    my $dflt = Voxgig::Struct::ismap($cfg->{$name}) ? $cfg->{$name}{options} : undef;
    my $given = $out{$name};
    next unless ProjectNameOption::is_map($dflt);
    next if !defined $given && !starts($name, $dflt, @layers);
    next if defined $given && !ProjectNameOption::is_map($given);
    $out{$name} = overlay(Voxgig::Struct::clone($dflt), $given);
  }
  return !defined $feature && !%out ? $feature : \%out;
}

# The schemes of a set.
sub schemes_of {
  my ($set) = @_;
  return grep { Voxgig::Struct::ismap($_) }
    @{ Voxgig::Struct::ismap($set) && Voxgig::Struct::islist($set->{scheme}) ? $set->{scheme} : [] };
}

# The set the caller names, else the server in use's, else the first whose
# every credential has a value, else the first.
sub auth_set {
  my ($ctx, $cleanctx, $config, $given, $opts, $cfgopts, $sdkname) = @_;
  my $str = sub { defined $_[0] && !ref $_[0] && '' ne $_[0] };
  my @sets = grep { Voxgig::Struct::ismap($_) }
    @{ Voxgig::Struct::islist($config->{sets}) ? $config->{sets} : [] };
  return undef if ProjectNameHelpers::is_false(option_read($given, 'auth.active')) || !@sets;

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
  my $name = $str->($asked) ? $asked : ($server ? $server->{set} // $server->{scheme} : undef);
  if ($str->($name)) {
    return { 'set' => named_set($ctx, $cleanctx, \@sets, $name, $sdkname), 'by' => 'name' };
  }

  my $value = sub {
    my ($id) = @_;
    return 0 unless defined $id;
    my $val = ProjectNameOption::walk($opts, option_path($id))
      // ProjectNameOption::walk($cfgopts, option_path($id));
    return $str->($val) ? 1 : 0;
  };
  my ($met) = grep { my $set = $_; !grep { !scheme_met($_, $value) } schemes_of($set) } @sets;
  return defined $met ? { 'set' => $met, 'by' => 'met' } : { 'set' => $sets[0], 'by' => 'first' };
}

# A scheme has what it sends with: every slot's credential, or for a kind
# that refreshes its token, the token or what refreshes it.
sub scheme_met {
  my ($scheme, $value) = @_;
  my $slot = Voxgig::Struct::ismap($scheme->{slot}) ? $scheme->{slot} : {};
  my $kind = $scheme->{kind} // '';
  return $value->($slot->{token}) || ($value->($slot->{id}) && $value->($slot->{secret}))
    if 'client' eq $kind;
  return $value->($slot->{token}) || $value->($slot->{refresh}) if 'refresh' eq $kind;
  return !grep { !$value->($_) } values %$slot;
}

# A set by its name, its schemes' names joined by + in any order, else the
# set a declared scheme, or a kind only one scheme has, is sent alone in.
sub named_set {
  my ($ctx, $cleanctx, $sets, $name, $sdkname) = @_;
  my $key = sub { join '+', sort split /\+/, $_[0], -1 };
  my ($found) = grep { $key->($name) eq $key->($_->{name} // '') } @$sets;
  return $found if defined $found;

  my @schemes = map { schemes_of($_) } @$sets;
  my %seen;
  my @kinded = grep { !$seen{$_}++ }
    map { $_->{name} // '' } grep { $name eq ($_->{kind} // '') } @schemes;
  my $scheme = (grep { $name eq ($_->{name} // '') } @schemes) ? $name
    : 1 == @kinded ? $kinded[0] : undef;
  my $holding = sub {
    my %names = map { ($_ => 1) } @_;
    return map { $_->{name} // '' } grep { grep { $names{ $_->{name} // '' } } schemes_of($_) } @$sets;
  };

  if (defined $scheme) {
    my ($alone) = grep {
      my @each = schemes_of($_);
      1 == @each && $scheme eq ($each[0]{name} // '')
    } @$sets;
    return $alone if defined $alone;
    my @sending = $holding->($scheme);
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('scheme_unknown',
      "$sdkname: no set sends the auth scheme '$scheme' alone: name "
      . (1 == @sending ? 'the set ' : 'one of the sets ') . join(', ', map { "'$_'" } @sending), $ctx));
  }

  if (1 < @kinded) {
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('scheme_ambiguous',
      "$sdkname: the API declares " . scalar(@kinded) . " '$name' schemes: name one of "
      . join(', ', $holding->(@kinded)), $ctx));
  }

  my @names = grep { '' ne $_ } map { $_->{name} // '' } @$sets;
  die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('scheme_unknown',
    "$sdkname: no auth scheme is named '$name': the API declares "
    . (@names ? join(', ', @names) : 'none'), $ctx));
}

# The chosen set's exchange in the feature's options, where the model's hold
# the primary's. A key bound to an option of its own goes to that option.
sub set_exchange {
  my ($config, $cfgopts, $set) = @_;
  my ($scheme) = grep { Voxgig::Struct::ismap($_->{exchange}) } schemes_of($set);
  my $exchange = defined $scheme ? $scheme->{exchange} : undef;
  my $secrets = Voxgig::Struct::ismap($config->{feature}) ? $config->{feature}{secrets} : undef;
  my $fopts = Voxgig::Struct::ismap($secrets) ? $secrets->{options} : undef;
  return ($config, $cfgopts) unless defined $exchange && Voxgig::Struct::ismap($fopts);
  my $block = ProjectNameOption::feature_path('secrets', 'exchange');
  my %own;
  my $placed = $cfgopts;
  my $copied = 0;
  for my $key (sort keys %$exchange) {
    my $bound = 'scope' eq $key && Voxgig::Struct::ismap($scheme->{slot}) ? $scheme->{slot}{scope} : undef;
    my $at = defined $bound && !ref $bound ? option_path($bound)
      : ProjectNameOption::feature_path('secrets', "exchange.$key");
    if ("$block.$key" eq $at) {
      $own{$key} = Voxgig::Struct::clone($exchange->{$key});
    }
    else {
      ($placed, $copied) = (Voxgig::Struct::clone($cfgopts), 1) unless $copied;
      option_place($placed, $at, Voxgig::Struct::clone($exchange->{$key}));
    }
  }
  my $held = Voxgig::Struct::ismap($fopts->{exchange}) ? Voxgig::Struct::clone($fopts->{exchange}) : {};
  my $options = { %$fopts, 'exchange' => overlay($held, \%own) };
  my $feature = { %{ $config->{feature} }, 'secrets' => { %$secrets, 'options' => $options } };
  return ({ %$config, 'feature' => $feature }, $placed);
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
  my $options = named_options(Voxgig::Struct::ismap($ctx->{options}) ? $ctx->{options} : {});
  my $given = $options;

  my $config = $ctx->{config} || {};
  my $cfgopts = Voxgig::Struct::ismap($config->{options}) ? $config->{options} : {};
  my $sdkname = ProjectNameHelpers::gpath($config, 'main.name');
  $sdkname = 'SDK' unless defined $sdkname && !ref $sdkname && '' ne $sdkname;

  my $circular = ring_at($options);
  die ProjectNameError->new('options_invalid',
    "$sdkname: the " . join('.', @$circular) . ' option is a circular reference', $ctx) if $circular;

  my $fpath = option_path('feature');

  # Feature INSTANCES supplied at construction (the station adopt path) are
  # consumed by the constructor, so they are blessed objects, not data: a
  # list of them is kept out of the clone and validation, and put back after.
  my $xentry = $OPTION->{extend};
  my $extend_raw;
  if (defined $xentry && $xentry->{active}
    && Voxgig::Struct::islist(ProjectNameOption::walk($options, $xentry->{path}))) {
    $extend_raw = ProjectNameOption::walk($options, $xentry->{path});
    $options = option_without($options, $xentry->{path});
  }

  my $opts = Voxgig::Struct::clone($options);
  $opts = {} unless Voxgig::Struct::ismap($opts);

  # The registry exists BEFORE validation, so rejecting a mistyped credential
  # is clean too. A setting of another type than its default's is refused
  # below, and masks nothing meanwhile.
  my %cleanopts = %$CLEAN_DEFAULTS;
  for my $layer ($cfgopts, $opts) {
    for my $key (keys %$CLEAN_DEFAULTS) {
      my $val = option_read($layer, "clean.$key");
      $cleanopts{$key} = $val if defined $val && same_kind($val, $CLEAN_DEFAULTS->{$key});
    }
  }
  my $cleancfg = ProjectNameCleanSupport::make_config(\%cleanopts);
  my $cleanctx = { 'cleancfg' => $cleancfg };
  ProjectNameCleanSupport::add_options($cleanctx, option_settings($opts));
  for my $raw (@{ ProjectNameCleanSupport::clean_values(option_read($cfgopts, 'clean.values')) },
    @{ ProjectNameCleanSupport::clean_values(option_read($opts, 'clean.values')) }) {
    ProjectNameCleanSupport::add($cleanctx, $raw);
  }

  # Feature add-order. The feature option may be given as an ordered ARRAY of
  # { name, active, ...opts } entries (the array position IS the order in
  # which features are added), or as a { name => {opts} } map. An array is
  # normalized to a map, and its order remembered.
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

  # Refused before validation: an option in a former form, at a former path,
  # or retired, naming what to set now.
  my ($code, $at, $text) = ProjectNameOption::refused_option($opts);
  if (defined $code) {
    die ProjectNameCleanSupport::clean($cleanctx,
      ProjectNameError->new($code, "$sdkname: the $at option $text", $ctx));
  }

  # Either switch puts the client in test mode; the mock transport is on
  # unless the caller switched the feature off itself.
  my $testpath = ProjectNameOption::feature_path('test', 'active');
  if (ProjectNameHelpers::is_true(option_read($opts, 'test.active'))
    && Voxgig::Struct::ismap($config->{feature}) && defined $config->{feature}{test}
    && !defined ProjectNameOption::walk($opts, $testpath)) {
    option_place($opts, $testpath, Voxgig::Struct::JTRUE());
  }

  # The chosen set's auth options and exchange sit beneath the caller's, as
  # the primary's do. A set of several schemes places each where the API
  # declares it.
  my $chosen = auth_set($ctx, $cleanctx, $config, $given, $opts, $cfgopts, $sdkname);
  my $set = defined $chosen ? $chosen->{set} : undef;
  if (defined $set) {
    my @schemes = schemes_of($set);
    my $lone = 1 == @schemes ? $schemes[0] : undef;
    my ($placed) = defined $lone ? () : grep {
      my $val = option_read($given, "auth.$_");
      defined $val && !Voxgig::Struct::is_jnull($val) && !(!ref $val && '' eq $val)
    } @SCHEME_AUTH;
    if (defined $placed) {
      die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('set_placement',
        "$sdkname: the auth set '" . ($set->{name} // '') . "' places each of its schemes where"
        . ' the API declares it, so it takes no ' . option_path("auth.$placed") . ' option', $ctx));
    }
    my $secretname = ProjectNameOption::walk($opts, ProjectNameOption::feature_path('secrets', 'name'));
    if (!defined $lone && Voxgig::Struct::ismap($config->{feature}) && defined $config->{feature}{secrets}
      && defined $secretname && !ref $secretname && '' ne $secretname) {
      die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('secrets_name',
        "$sdkname: the auth set '" . ($set->{name} // '') . "' asks the secrets feature for each of"
        . " its credentials by its option's id, so it takes no "
        . ProjectNameOption::feature_path('secrets', 'name') . ' option', $ctx));
    }
    $cfgopts = scheme_auth($cfgopts, defined $lone ? $lone->{auth} : {})
      if !defined $lone || Voxgig::Struct::ismap($lone->{auth});
    ($config, $cfgopts) = set_exchange($config, $cfgopts, $set);
  }

  my $fdefaults = feature_defaults($config->{feature}, ProjectNameOption::walk($opts, $fpath),
    $opts, $cfgopts);
  option_place($opts, $fpath, $fdefaults) if defined $fdefaults;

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

  # The config's options are cloned: the overlay keeps a map it does not
  # replace, and `config` is a process-wide singleton
  # (ProjectNameConfig::shared_config) that must not carry one client's
  # options into the next.
  my $beneath = Voxgig::Struct::clone($cfgopts);
  # A header of the caller's replaces the default of its name in any case.
  my $own = option_read($opts, 'headers');
  drop_headers(option_read($beneath, 'headers'), grep { defined $own->{$_} } keys %$own)
    if Voxgig::Struct::ismap($own);
  $opts = overlay($beneath, $opts);
  for my $entry (@TYPED) {
    option_place($opts, $entry->{path}, Voxgig::Struct::clone($entry->{default}))
      unless defined ProjectNameOption::walk($opts, $entry->{path});
  }
  add_secrets($cleanctx, $opts);

  # Collected, so the message is struct's own, without the place a die adds.
  my @verrs;
  my $validated = eval {
    Voxgig::Struct::validate($opts, given_optspec($optspec, $opts), { 'errs' => \@verrs })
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

  option_place($opts, $xentry->{path}, $extend_raw)
    if defined $xentry && Voxgig::Struct::islist($extend_raw);

  my $authoff = ProjectNameHelpers::is_false(option_read($opts, 'auth.active')) ? 1 : 0;

  my $testmode = ProjectNameHelpers::is_true(option_read($opts, 'test.active'))
    || ProjectNameHelpers::is_true(option_read($opts, 'feature.test.active')) ? 1 : 0;

  if (!$testmode) {
    # A feature's option is required only where that feature is active.
    my ($unset) = grep {
      my $val = ProjectNameOption::walk($opts, $_->{path});
      $_->{required}
        && (!defined $val || Voxgig::Struct::is_jnull($val) || (!ref $val && '' eq $val))
        && (!defined $_->{feature} || feature_active($opts, $_->{feature}))
    } ProjectNameOption::entries();
    if (defined $unset) {
      die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('option_required',
        "$sdkname: the $unset->{path} option is required", $ctx));
    }
  }

  # A server named by the caller gives the base URL, unless the caller gave
  # one, and its variables' defaults, beneath the caller's.
  my $basepath = option_path('base');
  my $named = option_read($given, 'server.name');
  my $variables = option_read($opts, 'server.variable');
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
    $variables = overlay(Voxgig::Struct::clone($found->{variables} || {}),
      option_read($given, 'server.variable'));
    option_place($opts, option_path('server.variable'), $variables);
  }

  # A templated base URL takes each {name} from the server variables. An
  # empty value cannot make a working URL, so it fails construction, except
  # in test mode, where it becomes test-<name>.
  my $base = option_read($opts, 'base');
  if (defined $base && !ref $base && 0 <= index($base, '{')) {
    my $vars = Voxgig::Struct::ismap($variables) ? $variables : {};
    my $fill = sub {
      my ($name) = @_;
      my $val = $vars->{$name};
      return $val if defined $val && !ref $val && '' ne $val;
      return 'test-' . $name if $testmode;
      # The em dash, as UTF-8 bytes: the message is a byte string, as every
      # other this SDK writes.
      die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('server_var_required',
        "$sdkname: the server variable '$name' is required: the API base URL is '$base'"
        . " \xe2\x80\x94 pass " . option_passed(option_path('server.variable'), "{ $name: '...' }")
        . ' in the SDK options', $ctx));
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

  # Where the project requires its credential, a client is refused without
  # the chosen set's, unless auth is off, the client is in test mode, or the
  # secrets or station feature supplies it later. With none chosen, every set
  # is named.
  my @required = grep {
    Voxgig::Struct::ismap($_) && Voxgig::Struct::islist($_->{credential}) && @{ $_->{credential} }
  } @{ Voxgig::Struct::islist($config->{sets}) ? $config->{sets} : [] };
  my $credential = defined $set
    ? [map { option_path($_) } @{ Voxgig::Struct::islist($set->{credential}) ? $set->{credential} : [] }]
    : Voxgig::Struct::islist($config->{credential}) ? $config->{credential} : [];
  my @missing = grep {
    my $val = ProjectNameOption::walk($opts, $_);
    !(defined $val && !ref $val && '' ne $val)
  } @$credential;
  if (@missing && !$authoff && !$testmode && !secrets_active($opts)) {
    my $what = defined $chosen && 'first' eq $chosen->{by} && 1 < @required
      ? 'set ' . join(', or ', map {
        join(' and ', map { '`' . option_path($_) . '`' } @{ $_->{credential} })
      } @required)
      : 'set the ' . join(' and ', @missing) . ' option' . (1 < @missing ? 's' : '');
    die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('auth_required',
      "$sdkname: the API requires a credential: $what, or, for a client that calls only endpoints"
      . ' needing no credential, set ' . option_path('auth.active') . ' to false', $ctx));
  }

  if (defined $set && !$authoff) {
    option_place($opts, option_path('auth.scheme'), $set->{name});
    my ($signs) = grep { 'hmac' eq ($_->{kind} // '') } schemes_of($set);
    if (Voxgig::Struct::islist($set->{credential}) && @{ $set->{credential} } && defined $signs
      && !$testmode && !ProjectNameHelpers::is_true(option_read($opts, 'feature.hmac.active'))) {
      my $which = (grep { 'hmac' eq $_ } @generated)
        ? 'is not active: set ' . ProjectNameOption::feature_path('hmac', 'active') . ', or'
        : 'is not in this SDK:';
      die ProjectNameCleanSupport::clean($cleanctx, ProjectNameError->new('hmac_inactive',
        "$sdkname: the auth scheme '" . ($signs->{name} // '') . "' signs every request, and"
        . " the hmac feature that signs $which choose another scheme with "
        . option_path('auth.scheme'), $ctx));
    }
  }

  # Names an explicit array order leaves out follow it test-first, then
  # sorted, so the outcome is deterministic and `test` is the base transport
  # of a map. A feature this SDK generates is placed too where its switch
  # sits outside the map.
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

  # Beside the options, not in them: options hands them to callers.
  $ctx->{cleancfg} = $cleancfg;

  # Again over the merged result: the config's own defaults can carry one.
  ProjectNameCleanSupport::add_options($cleanctx, option_settings($opts));

  # Last, once the options are final: each is read here, once, by its path.
  my $givenbase = option_read($given, 'base');
  $ctx->{optable} = ProjectNameOption::make_option_table($opts, {
    'featureorder' => \@featureorder, 'testmode' => $testmode,
    'set' => defined $set && !$authoff ? Voxgig::Struct::clone($set) : undef,
    'allowmethod' => ProjectNameOption::allow_set(option_read($opts, 'allow.method')),
    'allowop' => ProjectNameOption::allow_set(option_read($opts, 'allow.op')),
    'server' => { 'base' => (defined $givenbase && !ref $givenbase && '' ne $givenbase ? 1 : 0),
      'variable' => Voxgig::Struct::clone(own_variables($given)) },
  });

  return $opts;
};

# The caller's own variables, else the option's own default; never the base URL's.
# (HashRef $given) -> Any
sub own_variables {
  my ($given) = @_;
  my $own = option_read($given, 'server.variable');
  my $entry = $OPTION->{'server.variable'};
  return $own if defined $own || !defined $entry || !$entry->{active};
  return Voxgig::Struct::is_jnull($entry->{default}) ? undef : $entry->{default};
}

1;
