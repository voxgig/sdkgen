# ProjectName SDK secrets feature
#
# Secret access via a vendored @voxgig/sekreto provider chain, and the
# access-token exchange some APIs require on top of it. The perl port of
# tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, perl idiom,
# and the GO port's structure (see THE TRANSPORT SEAM below).
#
# The credential option of the client's scheme keeps exactly its meaning:
# an explicit credential given in code. This feature makes it ONE SOURCE
# among several rather than the only one: when active, the credential is
# resolved through a sekreto chain in which the explicit option (when set)
# is the FIRST provider - a `memory` store named `options` - so an explicit
# value always wins, by sekreto's own first-hit rule rather than by
# special-case logic.
# When the option is unset, the remaining providers (env, dotenv, a vault)
# are asked in order, and moving a credential from code to a vault becomes
# a configuration change.
#
# MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
# op proceeds, unauthenticated if nothing else supplies a credential. A
# provider ERROR (unreachable vault, bad creds) must FAIL the op: a broken
# vault never degrades into an unauthenticated request. Voxgig::Sekreto
# spells that difference exactly - `try` returns undef on a miss and DIES
# on a provider error - so the rule is inherited rather than reimplemented.
#
# THE TRANSPORT SEAM, and why this port follows go rather than ts.
#
# ProjectNameSDK::prepare() runs NO feature hooks - it calls prepare_auth
# directly - and _raw_request (which BOTH direct() and graphql() funnel
# through) reaches the wire through it. A feature that resolved only in
# PreSpec would leave those two paths unauthenticated and never notice,
# which is why the py port had to bolt an explicit resolve seam into its
# generated client. perl needs none: entity ops (utility/make_request.pm),
# direct() and graphql() all call `$utility->{fetcher}` on contexts that
# INHERIT the one utility object this feature wraps in init - so wrapping
# the fetcher covers every wire path at once, with no edit to the
# generated client.
#
# So the resolved credential lives in FEATURE STATE (`cred`) and the
# credential prepare_auth placed is rewritten HERE, at the seam, the same way
# prepare_auth builds it (utility/prepare_auth.pm) and honouring the same
# `auth.active` switch. The shared options map is never written.
#
# EXCHANGE: some APIs will not take a long-lived credential at all. What
# the chain resolves is then a REFRESH token, which buys a short-lived
# ACCESS token from a token endpoint (`exchange.path`, relative to
# options.base); the access token is what every request carries, and when
# a response status in `exchange.statuses` (401) says it is spent the
# wrapper buys another and retries the same request once. Test mode buys
# nothing and answers with a deterministic fake token.

use strict;
use warnings;

use File::Basename ();
use Cwd ();
use MIME::Base64 ();
use Scalar::Util ();
use Time::HiRes ();

my $__dir;

BEGIN {
  $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__));

  # The vendored sekreto and plugin ports keep their UPSTREAM package
  # layout (Voxgig/Sekreto.pm, Voxgig/Plugin/*.pm,
  # Voxgig/Sekreto/Plugins/*.pm), so they resolve through @INC rather than
  # a file-path require - the same convention t/omni.pm uses for the
  # vendored omni port. `plugins` is on the path even when no plugin group
  # is selected: the roots cost nothing, and a group added later needs no
  # edit here.
  unshift @INC,
    "$__dir/secrets/sekreto",
    "$__dir/secrets/plugin",
    "$__dir/secrets/plugins";
}

require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/base_feature.pm"));
require(Cwd::abs_path("$__dir/../utility/option.pm"));
require(Cwd::abs_path("$__dir/../utility/prepare_headers.pm"));

use Voxgig::Sekreto ();

package ProjectNameSecretsFeature;

our @ISA = ('ProjectNameBaseFeature');

my %OPTION = %ProjectNameOption::OPTION;

my $REDIRECT_MAX = 5;

my $GRANT_CLIENT = 'client_credentials';

# An env store holds these as CLIENT_ID and CLIENT_SECRET.
my $CLIENT_ID = 'client.id';
my $CLIENT_SECRET = 'client.secret';

sub new {
  my ($class) = @_;
  my $self = ProjectNameBaseFeature::new($class);
  $self->{version} = '0.1.0';
  $self->{name} = 'secrets';
  # Inactive until init (feature_init only fires init when active).
  $self->{active} = 0;
  $self->{client} = undef;
  $self->{options} = {};

  $self->{declared} = 0;
  $self->{basic} = 0;
  $self->{where} = 'header';
  $self->{credname} = 'Authorization';

  $self->{secretname} = '';
  $self->{cache} = 1;
  $self->{sek} = undef;

  # The RESOLVED credential, held in feature state and injected into each
  # request at the transport seam.
  $self->{cred} = '';
  $self->{resolved} = 0;

  # Exchange state: undef config when off, the refresh credential the
  # chain resolved, and the access token bought with it. The client grant
  # holds the client's pair instead; `renewat` is when a token that stated
  # its life is bought again, in epoch seconds.
  $self->{exchange} = undef;
  $self->{refresh} = '';
  $self->{clientid} = '';
  $self->{clientsecret} = '';
  $self->{renewat} = undef;

  # A configuration error that init could not raise (an unknown provider
  # kind, a provider given in a shape this port cannot carry). Held rather
  # than thrown so the transport gate refuses to send: a misconfigured
  # chain is fail-closed, never silently unauthenticated.
  $self->{initerr} = undef;

  # The root context, for registering what this feature resolves.
  $self->{ctx} = undef;

  return $self;
}


# Sync by contract (init cannot do IO on the caller's behalf): build the
# chain only, never look anything up here.
sub init {
  my ($self, $ctx, $options) = @_;

  $self->{client} = $ctx->{client};
  $self->{ctx} = $ctx;
  $self->{options} = Voxgig::Struct::ismap($options) ? $options : {};
  $self->{active} = ProjectNameHelpers::is_true($self->{options}{active});

  # What prepare_auth places: the config declares auth only where it places
  # a credential, and the client's scheme gives its kind and placement.
  my $scheme = ProjectNameOption::auth_scheme($ctx);
  $self->{declared} =
    Voxgig::Struct::ismap(ProjectNameOption::config_option($ctx, $OPTION{auth})) ? 1 : 0;
  $self->{basic} = Voxgig::Struct::ismap($scheme) && 'basic' eq ($scheme->{kind} // '') ? 1 : 0;
  my $where = _str(ProjectNameHelpers::gpath($scheme, 'auth.in'), 'header');
  $self->{where} = 'query' eq $where || 'cookie' eq $where ? $where : 'header';
  $self->{credname} =
    _str(ProjectNameOption::config_option($ctx, $OPTION{'auth.name'}), 'Authorization');

  return unless $self->{active};

  # THE CHAIN IS BUILT FIRST AND THE TRANSPORT IS WRAPPED UNCONDITIONALLY.
  #
  # _build returns a configuration error rather than raising one, and the
  # wrap below happens EVEN THEN. That ordering is the whole fail-closed
  # guarantee: a chain that could not be built - an unknown provider kind,
  # a provider in a shape this port cannot carry - must make every request
  # REFUSE, not sail past an unwrapped transport unauthenticated. Bailing
  # out of init early was exactly that bug, and it looked like a tidy
  # guard clause.
  $self->{initerr} = $self->_build($ctx);

  # The seam the public secrets() accessor reads.
  $self->{client}{_secrets} = $self;

  # WRAP THE TRANSPORT. The fail-closed gate needs the seam whenever the
  # feature is active, and the exchange (when on) additionally needs to
  # SEE responses - a spent token is only ever discovered from one, and
  # this is the one place a response can be seen and the request tried
  # again.
  my $feature = $self;
  my $utility = $ctx->{utility};
  my $inner = $utility->{fetcher};

  $utility->{fetcher} = sub {
    my ($fctx, $fullurl, $fetchdef) = @_;
    return $feature->transport($fctx, $fullurl, $fetchdef, $inner);
  };

  return;
}


# Build the provider chain. Returns a configuration-error MESSAGE, or
# undef. Never raises: init's caller is the SDK constructor, and a client
# that refuses every request says more than one that failed to exist.
sub _build {
  my ($self, $ctx) = @_;

  my $o = $self->{options};
  my $scheme = ProjectNameOption::auth_scheme($ctx);

  # The provider chain is asked for the credential by its option's id.
  my $name = $o->{name};
  $self->{secretname} = (defined $name && !ref $name && '' ne $name)
    ? $name : ProjectNameOption::slot_id($scheme) // '';

  $self->{cache} = ProjectNameHelpers::is_false($o->{cache}) ? 0 : 1;

  # Exchange config, normalised once. undef when off, so every later
  # decision is a defined check rather than a repeated `active` test.
  my $xopts = ProjectNameHelpers::to_map($o->{exchange});
  if ($xopts && ProjectNameHelpers::is_true($xopts->{active})) {
    my @statuses;
    if (Voxgig::Struct::islist($xopts->{statuses})) {
      for my $s (@{ $xopts->{statuses} }) {
        my $i = ProjectNameHelpers::to_int($s);
        push @statuses, $i if 0 <= $i;
      }
    }
    @statuses = (401) unless @statuses;

    $self->{exchange} = {
      'grant' => ($GRANT_CLIENT eq _str($xopts->{grant}, '') ? $GRANT_CLIENT : 'refresh_token'),
      'path' => _str($xopts->{path}, 'auth/token'),
      'url' => _str($xopts->{url}, ''),
      'method' => _str($xopts->{method}, 'POST'),
      'request' => _str($xopts->{request}, 'refresh_token'),
      'response' => _str($xopts->{response}, 'access_token'),
      'scope' => _str($xopts->{scope}, ''),
      'statuses' => \@statuses,
      'retries' => (defined $xopts->{retries}
        ? ProjectNameHelpers::to_int($xopts->{retries}) : 1),
      'redirect' => ('same-origin' eq _str($xopts->{redirect}, '') ? 'same-origin' : 'refuse'),
    };
    $self->{exchange}{retries} = 1 if 0 > $self->{exchange}{retries};
  }

  # The explicit credential, when set, is the first store in the chain.
  #
  # WHICH option that is depends on the exchange. Without one, the secret
  # being resolved IS the credential the transport sends, so the scheme's
  # credential option is it. With one, the secret is a REFRESH token and
  # that option means the opposite thing - an access token the caller
  # already holds - so the explicit seat belongs to `refresh`, and the
  # credential is left alone to serve as the starting access token (see
  # _resolve_once). The client grant seats its client id and secret there
  # instead.
  my @given = !defined $self->{exchange}
    ? ([$self->{secretname}, ProjectNameOption::slot_option($ctx, $scheme)])
    : $GRANT_CLIENT eq $self->{exchange}{grant}
    ? ([$CLIENT_ID, $xopts->{clientid}], [$CLIENT_SECRET, $xopts->{clientsecret}])
    : ([$self->{secretname}, $xopts->{refresh}]);

  my @providers;
  my %values;

  for my $given (@given) {
    my ($name, $explicit) = @$given;
    next unless defined $explicit && !ref $explicit && '' ne $explicit;
    $self->_register($explicit);
    my $key = eval { Voxgig::Sekreto::envkey($name, '') };
    return _trim("$@") if !defined $key;
    $values{$key} = "$explicit";
  }

  if (%values) {
    push @providers, {
      'kind' => 'memory',
      'name' => 'options',
      'values' => \%values,
    };
  }

  my $given = $o->{providers};
  if (Voxgig::Struct::islist($given)) {
    my $i = -1;
    for my $p (@$given) {
      $i++;
      my ($entry, $err) = $self->_provider($p, $i);
      return $err if defined $err;
      push @providers, $entry;
    }
  }

  # The plugin DEFINITIONS the model selected for this feature, emitted by
  # Config from the catalogue's active `plugin.def` entries. Upstream
  # sekreto's contract since the registry was retired: a kind not passed
  # in `plugins` is unknown to this Sekreto, so the model's choice of
  # plugin groups IS the SDK's provider vocabulary.
  #
  # Read through `can` at INIT time, not at load time: config.pm is
  # required before features.pm, but a project whose model selects no
  # plugin group gets a config.pm with no such sub at all, and that is a
  # supported shape rather than an error.
  my $plugins = [];
  if (ProjectNameConfig->can('feature_plugins')) {
    my $got = ProjectNameConfig::feature_plugins($self->{name});
    $plugins = $got if Voxgig::Struct::islist($got);
  }

  my $sek = eval {
    Voxgig::Sekreto->new({
      'providers' => \@providers,
      'plugins' => $plugins,
      'cache' => $self->{cache},
      # A vault provider's own requests meet the GET-only guard too.
      'refuse' => sub { ProjectNameUtilities::getonly_refusal($_[1], $_[0]) },
    });
  };

  # An unknown provider kind is refused HERE, at construction. init
  # cannot fail the client the way the ts reference's throwing
  # constructor does, so the transport gate refuses to send instead -
  # fail-closed, not silently unauthenticated.
  return _trim("$@") if !defined $sek;

  $self->{sek} = $sek;

  return undef;
}


# The LIVE Sekreto instance, for the SDK's secrets() accessor and for
# callers who want arbitrary secrets or redaction:
#
#   $sdk->secrets->get('db.password')
#   $sdk->secrets->redactall($logline)
#
# Never a clone: sekreto holds provider state (caches, vault leases) that
# has to stay live to be worth anything.
sub sekreto {
  my ($self) = @_;
  return $self->{sek};
}


# prepare_auth's decision: auth the config declares, not switched off by the caller.
sub _authon {
  my ($self) = @_;
  return $self->{declared}
    && !ProjectNameHelpers::is_false(ProjectNameOption::option($self->{ctx}, $OPTION{'auth.active'}));
}


# The resolved credential (empty when none) - the state the transport
# injects. Tests and callers read it here rather than from the options
# map, which this feature never mutates.
sub credential {
  my ($self) = @_;
  return $self->{cred};
}


# transport wraps whatever transport was current at init.
sub transport {
  my ($self, $ctx, $url, $fetchdef, $inner) = @_;

  # FAIL-CLOSED, at the ONE seam every wire path crosses. Entity ops,
  # direct(), graphql() and the exchange retries all come through this
  # wrapper, so resolving HERE is what gives the raw paths - which run no
  # feature hooks at all - the same credential the entity pipeline gets. A
  # provider ERROR refuses the request with the provider's own message;
  # never an unauthenticated send.
  my $err = $self->resolve();
  return (undef, $err) if Scalar::Util::blessed($err) && $err->isa('ProjectNameError');
  if (defined $err) {
    return (undef, $ctx->make_error('secrets_resolve', $err));
  }

  $self->_renew();

  # Inject the resolved credential into THIS request, where prepare_auth
  # placed the credential option; the chain-resolved value lives in feature
  # state instead, so the wrapper writes it here - same construction, same
  # suppression rules. A call that passes its own credential header sends
  # that, as prepare_auth leaves it, and buys nothing on its refusal.
  my $own = $self->_own($ctx);
  $url = $self->_reauth($url, $fetchdef, $self->{cred}) if '' ne $self->{cred} && !$own;

  return $inner->($ctx, $url, $fetchdef) if !defined $self->{exchange} || $own;

  return $self->_with_refresh($ctx, $url, $fetchdef, $inner);
}


# One resolution, shared by every request. A settled HIT is kept only when
# caching is on (`cache: false` means every resolve asks the chain again);
# a FAILURE is never kept, so a transient vault outage cannot poison the
# client permanently - the next request asks the chain again.
#
# A MISS is not kept either, however caching is set. That rule is
# sekreto's, not this feature's: `A miss is never cached: the next read
# asks again`, in sekreto's own source. Keeping a settled miss here would
# override that from the layer above, and a secret provisioned after
# startup - a mounted file, a policy granted a minute late - would never be
# picked up for the life of the client. `cache` is about caching a HIT; it
# was never a promise to keep saying no.
#
# Returns an error MESSAGE (a string), the guard's refusal, or undef.
sub resolve {
  my ($self) = @_;

  return $self->{initerr} if defined $self->{initerr};
  return undef if $self->{resolved} && $self->{cache};

  my ($err, $hit) = $self->_resolve_once();
  $self->{resolved} = (defined($err) || !$hit) ? 0 : 1;

  return $err;
}


# Resolve once, answering ($err, $hit): whether a credential came out of
# it. That flag is the whole of what resolve needs to tell a cacheable HIT
# from a miss it must not keep.
sub _resolve_once {
  my ($self) = @_;

  return (undef, 0) unless defined $self->{sek} && $self->_authon();

  # The client-credentials grant asks the chain for the client's pair, not
  # for `name`.
  if (defined $self->{exchange} && $GRANT_CLIENT eq $self->{exchange}{grant}) {
    my ($id, $iderr) = $self->_secret($CLIENT_ID);
    return ($iderr, 0) if defined $iderr;
    my ($secret, $secreterr) = $self->_secret($CLIENT_SECRET);
    return ($secreterr, 0) if defined $secreterr;
    $self->{clientid} = defined $id ? "$id" : '';
    $self->{clientsecret} = defined $secret ? "$secret" : '';
    return $self->_hold();
  }

  my ($found, $err) = $self->_secret($self->{secretname});
  return ($err, 0) if defined $err;

  if (!defined $self->{exchange}) {
    # An UNCACHED miss after an earlier hit is a REVOCATION: the chain now
    # says no provider has the secret, so the resolved value must not keep
    # going out on the wire. (An explicit credential OPTION is never lost this
    # way - it seats FIRST in the chain as a memory provider, so the chain
    # HITS while one is set and this branch is unreachable.)
    $self->{cred} = defined $found ? "$found" : '';
    return (undef, defined($found) ? 1 : 0);
  }

  # Exchanging: what the chain resolved is the REFRESH token, kept for
  # every later purchase. A miss is not fatal here - the credential the
  # caller set may already be a usable access token, and the API is what
  # gets to say whether it does.
  $self->{refresh} = defined $found ? "$found" : '';

  return $self->_hold();
}


# sekreto's miss-vs-error rule, inherited: `try` returns undef on a MISS and
# dies on a provider ERROR. Answers ($value, $err).
sub _secret {
  my ($self, $name) = @_;
  my $found;
  my $ok = eval { $found = $self->{sek}->try($name); 1 };
  if (!$ok) {
    my $e = $@;
    # The guard's refusal, which sekreto dies with as the guard returned it.
    return (undef, $e) if Scalar::Util::blessed($e) && $e->isa('ProjectNameError');
    return (undef, _trim(defined $e && '' ne "$e" ? "$e" : 'secrets: provider failed'));
  }
  $self->_register($found);
  return ($found, undef);
}


sub _hold {
  my ($self) = @_;

  if ('' eq $self->{cred}) {
    # A starting access token supplied as the scheme's credential option.
    my $given = ProjectNameOption::slot_option($self->{ctx},
      ProjectNameOption::auth_scheme($self->{ctx}));
    $self->{cred} = (defined $given && !ref $given) ? "$given" : '';
  }

  # A starting access token was supplied. Spend it: if it is stale the API
  # answers with an expiry status and the wrapper buys another, which is
  # the same path expiry takes anyway.
  return (undef, 1) if '' ne $self->{cred};

  my ($token, $err) = $self->_buy();
  return ($err, 0) if defined $err;

  $self->{cred} = $token;
  return (undef, 1);
}


# A token past the life its purchase stated is replaced before it is sent.
# A failed purchase leaves it held for the API to judge, as a failed
# purchase on a refusal does.
sub _renew {
  my ($self) = @_;
  return if !defined $self->{renewat} || Time::HiRes::time() < $self->{renewat};
  my ($token, $err) = $self->_buy();
  $self->{cred} = $token if !defined $err;
  return;
}


# _with_refresh buys a token and tries the request again when the API says
# the current one is spent.
#
# The retry places the credential again, because the synchronous
# prepare_auth placed it before this request left and it carries the token
# that just failed. Rebuilt the way prepare_auth builds it, from the same
# options auth.prefix, so the two cannot drift.
sub _with_refresh {
  my ($self, $ctx, $url, $fetchdef, $inner) = @_;

  # A refusal of an unauthenticated request is not an expired token, and
  # retrying would transmit the credential that auth off withholds.
  return $inner->($ctx, $url, $fetchdef) if !$self->_authon();

  my $max = $self->{exchange}{retries};
  my $attempt = 0;

  while (1) {
    # The credential THIS attempt goes out with, captured before it
    # leaves: it is what tells a stale refusal apart from a fresh one.
    my $used = $self->{cred};

    my ($res, $err) = $inner->($ctx, $url, $fetchdef);

    return ($res, $err)
      if defined $err || $attempt >= $max || !$self->_spent($res);

    # Another request may have refreshed while this one was in flight.
    # Spend what is current before buying: a second exchange for a token
    # that is already fresh is wasted, and on a provider that invalidates
    # the previous credential on issuance it breaks the first request's
    # own retry.
    my $current = $self->{cred};
    my $token;

    if ('' ne $current && $current ne $used) {
      $token = $current;
    }
    else {
      my ($bought, $berr) = $self->_buy();
      if (defined $berr) {
        # The purchase failed: answer with the API's own refusal rather
        # than this one. The caller asked for data, and the refusal is the
        # more useful of the two - the exchange error is a symptom.
        return ($res, undef);
      }
      $token = $bought;
      $self->{cred} = $token;
    }

    $url = $self->_reauth($url, $fetchdef, $token);

    $attempt++;
  }
}


sub _spent {
  my ($self, $res) = @_;
  return 0 unless Voxgig::Struct::ismap($res);
  my $status = ProjectNameHelpers::to_int($res->{status});
  for my $s (@{ $self->{exchange}{statuses} }) {
    return 1 if $s == $status;
  }
  return 0;
}


# Where prepare_auth placed the credential the API refused: a header, the
# query of the URL it returns, or the cookie. With auth off a query or cookie
# credential is taken away.
sub _reauth {
  my ($self, $url, $fetchdef, $token) = @_;

  return $url if $self->_signs();

  my $headers = Voxgig::Struct::ismap($fetchdef) ? $fetchdef->{headers} : undef;

  if ('header' ne $self->{where}) {
    my $name = _str(ProjectNameOption::option($self->{ctx}, $OPTION{'auth.name'}),
      $self->{credname});
    $token = undef unless $self->_authon();
    return _requery($url, $name, $token) if 'query' eq $self->{where};
    if (Voxgig::Struct::ismap($headers)) {
      # As prepare_auth's set_cookie: another cookie the caller set survives.
      my $existing = $headers->{cookie};
      my @kept = defined $existing && !ref $existing
        ? @{ ProjectNameUtilities::cookie_keep($existing, { $name => 1 }) } : ();
      push @kept, "$name=$token" if defined $token;
      if (@kept) {
        $headers->{cookie} = join('; ', @kept);
      }
      else {
        delete $headers->{cookie};
      }
    }
    return $url;
  }

  # As prepare_auth: with auth off the headers go as they are.
  return $url unless Voxgig::Struct::ismap($headers) && $self->_authon();

  my $name = $self->_headername();

  my $value = $self->{basic} ? $self->_pair($token) : "$token";

  my $prefix = ProjectNameOption::option($self->{ctx}, $OPTION{'auth.prefix'});
  $prefix = '' unless defined $prefix && !ref $prefix;

  # The credential replaces a header of either name, whatever its case, as
  # prepare_auth's does.
  my $declared = lc $self->{credname};
  for my $key (keys %$headers) {
    delete $headers->{$key} if $key ne $name && (lc($key) eq $name || lc($key) eq $declared);
  }

  # Empty prefix (raw apiKey credential) must not add a leading space.
  $headers->{$name} = ('' eq $prefix) ? $value : "$prefix $value";

  return $url;
}


# The header prepare_auth writes: auth.name, or the declared name, lower-cased.
sub _headername {
  my ($self) = @_;
  return lc _str(ProjectNameOption::option($self->{ctx}, $OPTION{'auth.name'}), $self->{credname});
}


# prepare_auth's first exit: the call passes the credential header itself,
# under the declared or the run-time name, in any case.
sub _own {
  my ($self, $ctx) = @_;
  return 0 unless 'header' eq $self->{where} && ref $ctx;
  my %named = (lc($self->{credname}) => 1, $self->_headername() => 1);
  for my $arg (ProjectNameUtilities::call_args($ctx, 'header')) {
    return 1 if defined $arg->[2] && $named{lc $arg->[1]};
  }
  my $call = ref $ctx->{ctrl} ? $ctx->{ctrl}{headers} : undef;
  return 0 unless Voxgig::Struct::ismap($call);
  for my $key (keys %$call) {
    return 1 if $named{lc $key} && defined $call->{$key} && !Voxgig::Struct::is_jnull($call->{$key});
  }
  return 0;
}


# prepare_auth's other exit: a signing scheme's credential is the signature
# the hmac feature writes on each attempt.
sub _signs {
  my ($self) = @_;
  my $scheme = ProjectNameOption::auth_scheme($self->{ctx});
  return Voxgig::Struct::ismap($scheme) && 'hmac' eq ($scheme->{kind} // '');
}


# The URL with the credential's pair in its query, as make_url writes one,
# holding the token in place of the one the API refused; with no token the
# pair is taken out.
sub _requery {
  my ($url, $name, $token) = @_;
  my $key = Voxgig::Struct::escurl("$name");
  my ($base, $query) = split /\?/, "$url", 2;
  my ($first, @kept);
  for my $pair (defined $query ? split(/&/, $query) : ()) {
    my ($k) = split /=/, $pair, 2;
    if ($key eq ($k // '')) {
      $first //= scalar @kept;
    }
    else {
      push @kept, $pair;
    }
  }
  splice @kept, $first // scalar(@kept), 0, "$key=" . Voxgig::Struct::escurl("$token")
    if defined $token;
  return @kept ? "$base?" . join('&', @kept) : $base;
}


# Under Basic the token is the user half: prepare_auth's pair.
sub _pair {
  my ($self, $token) = @_;
  my $pass = ProjectNameOption::slot_option($self->{ctx},
    ProjectNameOption::auth_scheme($self->{ctx}), 'pass');
  $pass = '' unless defined $pass && !ref $pass;
  my $pair = MIME::Base64::encode_base64("$token:$pass", '');
  $self->_register($pair);
  return $pair;
}


# Buy an access token by the exchange's grant. Returns (token, undef) or
# (undef, message).
sub _buy {
  my ($self) = @_;

  # TEST MODE BUYS NOTHING.
  #
  # The test feature replaces the transport so that no request leaves the
  # process; an exchange here would be the one HTTP call it could not
  # stop, and it would need a live token endpoint for a suite whose whole
  # point is not needing one. So test mode gets a deterministic,
  # obviously-fake token instead - the same answer make_options gives a
  # required server variable, for the same reason.
  my $mode = $self->{client}{mode};
  $mode = '' unless defined $mode;
  return ('test-' . $self->{exchange}{response}, undef) if 'live' ne $mode;

  my ($token, $err) = $self->_buy_once();
  $self->_register($token);
  return ($token, $err);
}


# Every value this feature resolves or buys is a secret the SDK handles,
# and none arrives under an option key the intake registration saw.
sub _register {
  my ($self, $value) = @_;
  my $ctx = $self->{ctx};
  return unless $ctx && $ctx->{utility} && ref $ctx->{utility}{clean_add} eq 'CODE';
  $ctx->{utility}{clean_add}->($ctx, $value);
  return;
}


sub _buy_once {
  my ($self) = @_;
  my $x = $self->{exchange};
  my $client = $GRANT_CLIENT eq $x->{grant};

  if ($client) {
    for my $held ([$self->{clientid}, $CLIENT_ID, 'exchange.clientid'],
      [$self->{clientsecret}, $CLIENT_SECRET, 'exchange.clientsecret']) {
      return (undef, "secrets: no client credentials: the provider chain has no '"
        . $held->[1] . "', and " . ProjectNameOption::feature_path('secrets', $held->[2])
        . ' is unset')
        if '' eq $held->[0];
    }
  }
  elsif ('' eq $self->{refresh}) {
    return (undef,
      "secrets: no refresh token: the provider chain has no '"
        . $self->{secretname}
        . "', and " . ProjectNameOption::feature_path('secrets', 'exchange.refresh') . ' is unset');
  }

  # Without exchange.url the token endpoint is RELATIVE to the base, which
  # already carries whatever account or tenant segment the server URL declares.
  my $base = ProjectNameOption::option($self->{ctx}, $OPTION{base});
  $base = '' unless defined $base && !ref $base;
  $base =~ s{/+\z}{};
  my $path = $x->{path};
  $path =~ s{\A/+}{};
  my $url = '' ne $x->{url} ? $x->{url} : "$base/$path";

  # The SDK's own transport, beneath every feature's wrapper: it holds the
  # test feature's block and the GET-only guard, and the wrapped one would
  # recurse on the first expiry.
  my $ctx = $self->{ctx};
  no warnings 'once';
  my $fetch = sub { $ProjectNameUtilities::REGISTRY{fetcher}->($ctx, @_) };

  # The body is MARSHALLED, never concatenated: a refresh token (or a
  # configured request-field name) carrying a quote, backslash or newline
  # must arrive as that literal value, not as malformed JSON.
  my $body = $client ? $self->_grantbody()
    : Voxgig::Struct::jsonify({ $x->{request} => $self->{refresh} }, { indent => 0 });

  my $fetchdef = {
    'method' => $x->{method},
    'headers' => $client ? {
      'content-type' => 'application/x-www-form-urlencoded',
      'authorization' => 'Basic ' . $self->_clientpair(),
    } : { 'content-type' => 'application/json' },
    'body' => $body,
    # Never followed by the client: a redirect would carry the refresh token on.
    'redirect' => 'manual',
    # Its own bound, in milliseconds: the timeout feature's wrapper is above it.
    'timeout' => 30000,
  };

  my ($res, $err);
  my $ok = eval {
    ($res, $err) = $fetch->($url, $fetchdef);

    # By option alone, and only while the exchange stays on its own origin.
    my $at = $url;
    for (my $hops = 0;
      !defined $err && 'same-origin' eq $x->{redirect} && $hops < $REDIRECT_MAX; $hops++) {
      my $next = _moved($url, $at, $res);
      last unless defined $next;
      $at = $next;
      ($res, $err) = $fetch->($at, $fetchdef);
    }
    1;
  };

  return (undef, _trim("$@")) if !$ok;

  # The transport's own refusal, the GET-only guard's among them, is the
  # operation's error.
  return (undef, $err) if Scalar::Util::blessed($err) && $err->isa('ProjectNameError');

  return (undef, 'secrets: token exchange failed: ' . _trim("$err") . " from $url")
    if defined $err;

  my $status = Voxgig::Struct::ismap($res)
    ? ProjectNameHelpers::to_int($res->{status}) : 0;

  return (undef, "secrets: token exchange failed: $status from $url")
    if 200 > $status || 300 <= $status;

  my $data;
  my $jf = $res->{json};
  if ('CODE' eq (ref($jf) || '')) {
    $data = eval { $jf->() };
  }
  else {
    $data = $res->{body};
  }

  my $token = Voxgig::Struct::ismap($data) ? $data->{ $x->{response} } : undef;

  return (undef,
    "secrets: token exchange returned no '" . $x->{response} . "' field from $url")
    if !(defined $token && !ref $token && '' ne "$token");

  $self->{renewat} = _expiry($data->{expires_in});

  return ("$token", undef);
}


# RFC 6749 section 2.3.1: each half form-encoded before the pair is joined.
sub _clientpair {
  my ($self) = @_;
  my $pair = MIME::Base64::encode_base64(
    _form_part($self->{clientid}) . ':' . _form_part($self->{clientsecret}), '');
  $self->_register($pair);
  return $pair;
}


sub _grantbody {
  my ($self) = @_;
  my $scope = $self->{exchange}{scope};
  return 'grant_type=' . $GRANT_CLIENT . ('' eq $scope ? '' : '&scope=' . _form_part($scope));
}


# Renewed a minute early, as sekreto renews its own tokens, and never
# within a second of the purchase. No expires_in sets no expiry.
sub _expiry {
  my ($expires) = @_;
  return undef unless defined $expires && !ref $expires
    && $expires =~ /\A\s*\d+(?:\.\d+)?\s*\z/ && 0 < $expires;
  my $life = $expires - 60;
  return Time::HiRes::time() + ($life < 1 ? 1 : $life);
}


# The form codec's serialisation, repeated: that codec ships only with a
# model whose points send a form body, and the grant is chosen at run time.
sub _form_part {
  my ($value) = @_;
  my $out = "$value";
  utf8::encode($out) if utf8::is_utf8($out);
  $out =~ s/([^A-Za-z0-9*\-._ ])/sprintf('%%%02X', ord($1))/ge;
  $out =~ tr/ /+/;
  return $out;
}


# One chain entry from a caller-supplied `providers` list.
#
# THE PERL SPELLING OF A CUSTOM PROVIDER IS A MAP OF CALLABLES:
#
#     providers => [ { lookup => sub { ... }, describe => sub { 'my:store' } } ]
#
# not a blessed object. make_options deep-clones the option tree
# (Voxgig::Struct::clone), which UNBLESSES objects while preserving
# coderefs, and it rescues only `system.fetch` and `extend` raw - so a
# blessed provider handed in here arrives at this feature as a plain hash
# with no methods at all. Rather than let that fail deep inside the plugin
# host with an unrelated message, the shape is checked and named here.
sub _provider {
  my ($self, $p, $i) = @_;

  # An object that really is a provider (constructed inside a subclassed
  # feature, say, where no cloning happened) joins the chain as it is.
  if (Scalar::Util::blessed($p)) {
    return ($p, undef) if $p->can('lookup') && $p->can('describe');
    return (undef, "secrets: provider $i: " . ref($p)
      . ' has no lookup/describe methods');
  }

  if (Voxgig::Struct::ismap($p)) {
    my $kind = $p->{kind};
    return ($p, undef) if defined $kind && !ref $kind && '' ne $kind;

    return (ProjectNameSecretsProvider->new($p), undef)
      if 'CODE' eq (ref($p->{lookup}) || '');

    return (undef, "secrets: provider $i: neither a { kind => ... } spec"
      . ' nor a { lookup => sub {...} } provider'
      . ' (a blessed provider object cannot survive option cloning in this'
      . ' port - pass a map of callables)');
  }

  return (undef, "secrets: provider $i: expected a map, got "
    . (ref($p) || (defined $p ? 'a scalar' : 'undef')));
}


# Where a method-keeping redirect points, when that is on the exchange's
# own origin. Any other redirect would drop the body or leave the origin.
sub _moved {
  my ($url, $at, $res) = @_;
  return undef unless Voxgig::Struct::ismap($res);
  my $status = ProjectNameHelpers::to_int($res->{status});
  return undef unless 307 == $status || 308 == $status;
  my $location = Voxgig::Struct::ismap($res->{headers}) ? $res->{headers}{location} : undef;
  return undef unless defined $location && !ref $location && '' ne $location;
  my $next = ProjectNameUtilities::resolve_location($at, $location);
  my $origin = sub {
    my ($scheme, $host, $port) = lc($_[0] // '')
      =~ m{\A([a-z][a-z0-9+.-]*)://(?:[^@/?#]*@)?(\[[^\]]*\]|[^:/?#]+)(?::(\d+))?};
    return undef unless defined $host;
    return join ':', $scheme, $host, $port // ('https' eq $scheme ? 443 : 80);
  };
  my $here = $origin->($url);
  my $there = $origin->($next);
  return defined $here && defined $there && $here eq $there ? $next : undef;
}


sub _str {
  my ($v, $dflt) = @_;
  return (defined $v && !ref $v && '' ne $v) ? "$v" : $dflt;
}


sub _trim {
  my ($s) = @_;
  $s = '' unless defined $s;
  $s = "$s";
  $s =~ s/\s+\z//;
  return '' eq $s ? 'secrets: unknown error' : $s;
}


# The adapter that makes a map of callables a real sekreto provider.
package ProjectNameSecretsProvider;

sub new {
  my ($class, $map) = @_;
  return bless { map => $map }, $class;
}

sub lookup {
  my ($self, $name) = @_;
  return $self->{map}{lookup}->($name);
}

sub describe {
  my ($self) = @_;
  my $d = $self->{map}{describe};
  return 'CODE' eq (ref($d) || '') ? "" . $d->() : 'custom';
}

1;
