import {
  Content,
  File,
  Folder,
  cmp,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.pm' }, () => {
      Content(render({ Name: model.const.Name, suppressed: authFact.suppressed, wheres, basic }))
    })
  })
})


type AuthSpec = {
  Name: string,
  suppressed: boolean,
  wheres: string[],
  basic: boolean,
}


function render(spec: AuthSpec): string {
  return spec.suppressed ? renderInactive(spec) : renderActive(spec)
}


function renderInactive(spec: AuthSpec): string {
  return `# ${spec.Name} SDK utility: prepare_auth

use strict;
use warnings;

use File::Basename ();
use Cwd ();

my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));

package ${spec.Name}Utilities;

our %REGISTRY;

# This SDK is configured with authentication off, so there is no credential
# to place. The entry stays in the registry because make_spec calls it
# unconditionally, and still guards the spec so the auth_no_spec contract
# holds for every SDK.
# (${spec.Name}Context $ctx) -> (${spec.Name}Spec|undef, ${spec.Name}Error|undef)
$REGISTRY{prepare_auth} = sub {
  my ($ctx) = @_;
  my $spec = $ctx->{spec};
  return (undef, $ctx->make_error('auth_no_spec',
    'Expected context spec property to be defined.')) unless $spec;

  return ($spec, undef);
};

1;
`
}


function renderActive(spec: AuthSpec): string {
  const Name = spec.Name
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  return `# ${Name} SDK utility: prepare_auth

use strict;
use warnings;

use File::Basename ();
use Cwd ();
${spec.basic ? 'use MIME::Base64 ();\n' : ''}
my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/option.pm"));
require(Cwd::abs_path("$__dir/prepare_headers.pm"));

package ${Name}Utilities;

our %REGISTRY;

my $OPTION = \\%${Name}Option::OPTION;

my $text = sub {
  my ($v) = @_;
  return defined $v && !ref $v && '' ne $v ? "$v" : undef;
};

# Not undef, the NONE sentinel, a JSON null or an empty string.
my $present = sub {
  my ($v) = @_;
  return !(!defined $v || Voxgig::Struct::is_none($v) || Voxgig::Struct::is_jnull($v)
    || (!ref $v && '' eq $v));
};


# Where a scheme sends its credential, and under what name. A set of one
# scheme takes the client's auth.name and auth.prefix options, beneath which
# make_options sets the scheme's own.
my $placement = sub {
  my ($ctx, $scheme, $lone) = @_;
  my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth} : {};
  my $where = $text->($auth->{in}) // 'header';
  my $fold = sub { 'header' eq $where ? lc $_[0] : $_[0] };
  my $asked = $lone ? $text->(${Name}Option::option($ctx, $OPTION->{'auth.name'})) : undef;
  my $prefix = $lone ? ${Name}Option::option($ctx, $OPTION->{'auth.prefix'}) : $auth->{prefix};
  return {
    'where' => $where, 'name' => $fold->($asked // $text->($auth->{name}) // ''),
    'prefix' => defined $prefix && !ref $prefix ? "$prefix" : '',
  };
};


# Sets the credential under a name.
my $place = sub {
  my ($ctx, $where, $name, $value) = @_;
  my $spec = $ctx->{spec};
${query ? `
  if ('query' eq $where) {
    $spec->{query} = {} unless Voxgig::Struct::ismap($spec->{query});
    $spec->{query}{$name} = $value;
    return;
  }
` : ''}
  $spec->{headers} = {} unless Voxgig::Struct::ismap($spec->{headers});
  my $headers = $spec->{headers};
${cookie ? `
  # A cookie has no header of its own: its pair sits in the cookie header.
  if ('cookie' eq $where) {
    set_cookies($headers, sent_cookies($headers, $name), "$name=$value");
    return;
  }
` : ''}
  drop_headers($headers, $name);
  $headers->{$name} = $value;
  return;
};


# What a scheme sends: its option. The secrets feature resolves at the
# transport, after this step, and places what it holds there; read here, a
# value it held would outlive a revocation.
my $credential = sub {
  my ($ctx, $scheme) = @_;
${spec.basic ? `
  # HTTP Basic joins the user and the password, base64-encoded. The password
  # may be empty (RFC 7617): Lob, for one, documents the key as the user
  # with a blank password (\`curl -u key:\`).
  if ('basic' eq ($scheme->{kind} // '')) {
    my $user = ${Name}Option::slot_option($ctx, $scheme, 'user');
    return undef unless $present->($user);
    my $pass = ${Name}Option::slot_option($ctx, $scheme, 'pass');
    $pass = '' unless $present->($pass) && !ref $pass;
    # '' as the eol: encode_base64 wraps at 76 columns by default, and a
    # newline inside a header value is not a header value.
    my $b64 = MIME::Base64::encode_base64("$user:$pass", '');
    # The joined, encoded pair is a wire form neither credential's own
    # registration covers.
    $ctx->{utility}{clean_add}->($ctx, $b64);
    return $b64;
  }
` : ''}
  return ${Name}Option::slot_option($ctx, $scheme);
};


# Whether one of these names is one the scheme sends under.
my $carries = sub {
  my ($ctx, $scheme, $lone, $names) = @_;
  return scalar grep { $names->{$_} } scheme_names($ctx, [$scheme], $lone);
};


# Whether the set's credential went onto this request, kept on the call's
# context for the error a 401 or 403 becomes, with the feature it needed and
# lacked. A scheme this step did not place counts as sent where what the
# caller set carries it, and with every one so carried there is no mark. None
# where the secrets or station feature places the credential, later and
# perhaps on another thread.
my $credential_mark = sub {
  my ($ctx, $set, $lacking, $carried, $feature) = @_;
  return unless ref($ctx->{out}) eq 'HASH';
  return if ${Name}Option::secrets_active($ctx);
  my $lone = 1 == @{ set_schemes($set) } ? 1 : 0;
  my @missing = grep { !$carries->($ctx, $_, $lone, $carried) } @$lacking;
  if (!@missing) {
    $ctx->{out}{credential} = { 'sent' => Voxgig::Struct::JTRUE() } unless @$lacking;
    return;
  }
  my $path = sub { defined $OPTION->{ $_[0] } ? $OPTION->{ $_[0] }{path} : $_[0] };
  my @needs = map { $path->($_) }
    @{ Voxgig::Struct::ismap($set) && Voxgig::Struct::islist($set->{option}) ? $set->{option} : [] };
  my %theirs = map { ($path->($_) => 1) }
    map { Voxgig::Struct::ismap($_->{slot}) ? values %{ $_->{slot} } : () } @missing;
  my @unset = grep {
    my $value = ${Name}Option::option_at($ctx, $_);
    $theirs{$_} && (!defined($value) || ref($value) || '' eq $value)
  } @needs;
  $ctx->{out}{credential} = {
    'sent' => Voxgig::Struct::JFALSE(),
    'off' => Voxgig::Struct::jbool(
      ${Name}Helpers::is_false(${Name}Option::option($ctx, $OPTION->{'auth.active'}))),
    'needs' => \\@needs,
    'unset' => \\@unset,
    (defined $feature ? ('feature' => $feature) : ()),
  };
  return;
};


# (${Name}Context $ctx) -> (${Name}Spec|undef, ${Name}Error|undef)
$REGISTRY{prepare_auth} = sub {
  my ($ctx) = @_;
  my $spec = $ctx->{spec};
  return (undef, $ctx->make_error('auth_no_spec',
    'Expected context spec property to be defined.')) unless $spec;

  my $set = ${Name}Option::declared_set($ctx);
  my @schemes = @{ set_schemes($set) };
  my $lone = 1 == @schemes ? 1 : 0;
  my $off = ${Name}Helpers::is_false(${Name}Option::option($ctx, $OPTION->{'auth.active'})) ? 1 : 0;
  my %own = map { ($_ => 1) } own_names($ctx);

  # A client with auth switched off sends no credential, and is marked
  # before its set is read.
  my $marked = $off;
  my $signed = 0;
  my @sends;
  my @lacking = $off ? grep { !$carries->($ctx, $_, $lone, \\%own) } @schemes : ();
  my $feature;
  for my $scheme ($off ? () : @schemes) {
    my $signs = 'hmac' eq ($scheme->{kind} // '');
    # The hmac feature writes the signature on each attempt, after this step.
    if ($signs && ${Name}Helpers::is_true(${Name}Option::feature_option($ctx, 'hmac', 'active'))) {
      $signed = 1;
      next;
    }

    $marked = 1;
    # What a call passes itself under the scheme's name is its credential.
    next if $carries->($ctx, $scheme, $lone, \\%own);

    if ($signs) {
      push @lacking, $scheme;
      $feature //= 'hmac';
      next;
    }

    my $at = $placement->($ctx, $scheme, $lone);
    my $cred = $credential->($ctx, $scheme);
    if (!$present->($cred)) {
      push @lacking, $scheme;
      # A token is refreshed by the secrets feature where the caller holds none.
      $feature //= 'secrets' if 'secrets' eq ($scheme->{feature} // '');
      next;
    }
    my $value = !ref $cred ? "$cred" : '';
    # A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
    # only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
    push @sends, [$at, 'header' eq $at->{where} && '' ne $at->{prefix} ? "$at->{prefix} $value" : $value];
  }

  if ($signed || @sends) {
    delete $spec->{query}{$_} for drop_caller($ctx, $spec->{headers}, [keys %own], \\@lacking);
  }
  # What the caller set carries, read before the credentials go in.
  register_caller($ctx, keys %own);
  my %carried = map { ($_ => 1) } sent_names($ctx);
  $place->($ctx, $_->[0]{where}, $_->[0]{name}, $_->[1]) for @sends;

  $credential_mark->($ctx, $set, \\@lacking, \\%carried, $feature) if $marked;
  return ($spec, undef);
};

1;
`
}


export {
  PrepareAuth
}
