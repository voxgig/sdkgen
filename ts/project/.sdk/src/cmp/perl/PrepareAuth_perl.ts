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
  const header = spec.wheres.includes('header')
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
${cookie ? 'require(Cwd::abs_path("$__dir/prepare_headers.pm"));\n' : ''}${header ? 'require(Cwd::abs_path("$__dir/param.pm"));\n' : ''}
package ${Name}Utilities;

our %REGISTRY;

my $OPTION = \\%${Name}Option::OPTION;
${cookie ? `my $COOKIE_HEADER = 'cookie';
` : ''}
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

my $schemes_of = sub {
  my ($set) = @_;
  return grep { Voxgig::Struct::ismap($_) }
    @{ Voxgig::Struct::ismap($set) && Voxgig::Struct::islist($set->{scheme}) ? $set->{scheme} : [] };
};


# Where a scheme sends its credential, and under what name. A set of one
# scheme takes the client's auth.name and auth.prefix options, beneath which
# make_options sets the scheme's own.
my $placement = sub {
  my ($ctx, $scheme, $lone) = @_;
  my $auth = Voxgig::Struct::ismap($scheme->{auth}) ? $scheme->{auth} : {};
  my $where = $text->($auth->{in}) // 'header';
  my $fold = sub { 'header' eq $where ? lc $_[0] : $_[0] };
  my $declared = $fold->($text->($auth->{name}) // '');
  my $asked = $lone ? $text->(${Name}Option::option($ctx, $OPTION->{'auth.name'})) : undef;
  my $prefix = $lone ? ${Name}Option::option($ctx, $OPTION->{'auth.prefix'}) : $auth->{prefix};
  return {
    'where' => $where, 'declared' => $declared,
    'name' => defined $asked ? $fold->($asked) : $declared,
    'prefix' => defined $prefix && !ref $prefix ? "$prefix" : '',
  };
};


# The names a scheme's credential may sit under, each [where, name]: the
# declared one and the client's own; a signature's header, which the hmac
# feature writes.
my $names = sub {
  my ($ctx, $scheme, $lone) = @_;
  if ('hmac' eq ($scheme->{kind} // '')) {
    my $name = Voxgig::Struct::ismap($scheme->{hmac}) ? $text->($scheme->{hmac}{header}) : undef;
    return defined $name ? (['header', lc $name]) : ();
  }
  my $at = $placement->($ctx, $scheme, $lone);
  return ([$at->{where}, $at->{declared}], [$at->{where}, $at->{name}]);
};


# Sets the credential under a name, or with none removes it.
my $place = sub {
  my ($ctx, $where, $name, $value) = @_;
  my $spec = $ctx->{spec};
${query ? `
  if ('query' eq $where) {
    $spec->{query} = {} unless Voxgig::Struct::ismap($spec->{query});
    if (defined $value) {
      $spec->{query}{$name} = $value;
    }
    else {
      delete $spec->{query}{$name};
    }
    return;
  }
` : ''}
  $spec->{headers} = {} unless Voxgig::Struct::ismap($spec->{headers});
  my $headers = $spec->{headers};
${cookie ? `
  # A cookie has no header of its own: its pair sits in the cookie header.
  if ('cookie' eq $where) {
    my $existing = $headers->{$COOKIE_HEADER};
    my @kept = defined $existing && !ref $existing ? @{ cookie_keep($existing, { $name => 1 }) } : ();
    push @kept, "$name=$value" if defined $value;
    if (@kept) {
      $headers->{$COOKIE_HEADER} = join('; ', @kept);
    }
    else {
      delete $headers->{$COOKIE_HEADER};
    }
    return;
  }
` : ''}
  if (defined $value) {
    $headers->{$name} = $value;
  }
  else {
    delete $headers->{$name};
  }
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
${header ? `

# The header names of a set's schemes, declared and the client's own.
my $header_names = sub {
  my ($ctx, $schemes) = @_;
  my $lone = 1 == @$schemes;
  return map { $_->[1] } grep { 'header' eq $_->[0] } map { $names->($ctx, $_, $lone) } @$schemes;
};


# A call's own header under a scheme's name is the caller's credential: each
# is registered, since a redirect to another origin drops what the registry knows.
my $own_headers = sub {
  my ($ctx, $schemes) = @_;
  my %named = map { ($_ => 1) } $header_names->($ctx, $schemes);
  my @own;
  my $keep = sub {
    my ($name, $val) = @_;
    return unless defined $val && !Voxgig::Struct::is_jnull($val) && $named{$name};
    push @own, $name;
    $ctx->{utility}{clean_add}->($ctx, Voxgig::Struct::stringify($val));
  };
  $keep->(lc $_->[1], $_->[2]) for call_args($ctx, 'header');
  my $call = ref $ctx->{ctrl} ? $ctx->{ctrl}{headers} : undef;
  $keep->(lc $_, $call->{$_}) for Voxgig::Struct::ismap($call) ? sort keys %$call : ();
  return @own;
};


# The header names the request carries before this step places a credential:
# a caller's header under a scheme's name in another case is not cleared, and
# goes out.
my $carried_headers = sub {
  my ($ctx) = @_;
  my $headers = ref $ctx->{spec} ? $ctx->{spec}{headers} : undef;
  return Voxgig::Struct::ismap($headers) ? map { lc } keys %$headers : ();
};
` : ''}

# Whether the set's credential went onto this request, kept on the call's
# context for the error a 401 or 403 becomes, with the feature it needed and
# lacked. A scheme this step did not place counts as sent where the caller's
# own header carries it, and with every one so carried there is no mark. None
# where the secrets or station feature places the credential, later and
# perhaps on another thread.
my $credential_mark = sub {
  my ($ctx, $set, $lacking, $carried, $feature) = @_;
  return unless ref($ctx->{out}) eq 'HASH';
  return if ${Name}Option::secrets_active($ctx);
  my $lone = 1 == (() = $schemes_of->($set));
  my %carried = map { ($_ => 1) } @$carried;
  my @missing = grep {
    !grep { 'header' eq $_->[0] && $carried{ $_->[1] } } $names->($ctx, $_, $lone)
  } @$lacking;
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
  my @schemes = $schemes_of->($set);
  my $lone = 1 == @schemes ? 1 : 0;
  my $off = ${Name}Helpers::is_false(${Name}Option::option($ctx, $OPTION->{'auth.active'})) ? 1 : 0;
  my %own = map { ($_ => 1) } ${header ? '$own_headers->($ctx, \\@schemes)' : '()'};

  # Every name the API's first set and this set send under is this step's,
  # and what it does not send there goes: a credential left under one would
  # travel beside the set's.
  my $sets = Voxgig::Struct::ismap($ctx->{config}) ? $ctx->{config}{sets} : undef;
  my @first = $schemes_of->(Voxgig::Struct::islist($sets) ? $sets->[0] : undef);
  for my $each ([\\@first, 0], [\\@schemes, $lone]) {
    my ($list, $alone) = @$each;
    for my $scheme (@$list) {
      for my $at ($names->($ctx, $scheme, $alone)) {
        $place->($ctx, @$at, undef) unless 'header' eq $at->[0] && $own{ $at->[1] };
      }
    }
  }

  my @carried = ${header ? '$carried_headers->($ctx)' : '()'};
  # A call's own header under the scheme's name is its credential.
  my $own_carries = sub {
    my ($scheme) = @_;
    return scalar grep { 'header' eq $_->[0] && $own{ $_->[1] } } $names->($ctx, $scheme, $lone);
  };

  # A client with auth switched off sends no credential, and is marked
  # before its set is read.
  my $marked = $off;
  my @lacking = $off ? grep { !$own_carries->($_) } @schemes : ();
  my $feature;
  for my $scheme ($off ? () : @schemes) {
    if ($own_carries->($scheme)) {
      $marked = 1;
      next;
    }

    # The hmac feature writes the signature on each attempt, after this step.
    if ('hmac' eq ($scheme->{kind} // '')) {
      if (!${Name}Helpers::is_true(${Name}Option::feature_option($ctx, 'hmac', 'active'))) {
        $marked = 1;
        push @lacking, $scheme;
        $feature //= 'hmac';
      }
      next;
    }

    $marked = 1;
    my $at = $placement->($ctx, $scheme, $lone);
    my $cred = $credential->($ctx, $scheme);
    if (!$present->($cred)) {
      push @lacking, $scheme;
      # A token is bought by the secrets feature where the caller holds none.
      $feature //= 'secrets' if 'secrets' eq ($scheme->{feature} // '');
      next;
    }
    my $value = !ref $cred ? "$cred" : '';
    # A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
    # only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
    $place->($ctx, $at->{where}, $at->{name},
      'header' eq $at->{where} && '' ne $at->{prefix} ? "$at->{prefix} $value" : $value);
  }

  $credential_mark->($ctx, $set, \\@lacking, \\@carried, $feature) if $marked;
  return ($spec, undef);
};

1;
`
}


export {
  PrepareAuth
}
