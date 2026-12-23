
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


import {
  perlStringLiteral,
} from './utility_perl'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  const active = !authFact.suppressed
  const where = authFact.in
  const name = authFact.name
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.pm' }, () => {
      Content(render({ Name: model.const.Name, active, where, name, basic, signed }))
    })
  })
})


type AuthSpec = {
  Name: string,
  active: boolean,
  where: string,
  name: string,
  basic: boolean,
  signed: boolean,
}


// The hmac feature writes a signing scheme's credential on each attempt.
function signedBlock(spec: AuthSpec): string {
  return !spec.signed ? '' : `
  if (Voxgig::Struct::ismap($scheme) && 'hmac' eq ($scheme->{kind} // '')) {
${clear(spec, '$CRED_NAME', '    ')}    return ($spec, undef);
  }
`
}


function credName(spec: AuthSpec): string {
  return 'header' === spec.where ? spec.name.toLowerCase() : spec.name
}


function render(spec: AuthSpec): string {
  return spec.active ? renderActive(spec) : renderInactive(spec)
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
  const cred = perlStringLiteral(credName(spec))

  // HTTP Basic is header-only by definition: the scheme is
  // `Authorization: Basic base64(user:pass)`. It cannot be expressed as a
  // query parameter or a cookie, so the branch — and the core module it
  // needs — are emitted only where they can mean something.
  const wantBasic = spec.basic && 'header' === spec.where

  const use64 = wantBasic ? `use MIME::Base64 ();\n` : ''

  return `# ${spec.Name} SDK utility: prepare_auth

use strict;
use warnings;

use File::Basename ();
use Cwd ();
${use64}
my $__dir;
BEGIN { $__dir = File::Basename::dirname(Cwd::abs_path(__FILE__)) }
require(Cwd::abs_path("$__dir/../lib/Voxgig/Struct.pm"));
require(Cwd::abs_path("$__dir/../core/helpers.pm"));
require(Cwd::abs_path("$__dir/option.pm"));
${'cookie' === spec.where ? 'require(Cwd::abs_path("$__dir/prepare_headers.pm"));\n' : ''}${'header' === spec.where ? 'require(Cwd::abs_path("$__dir/param.pm"));\n' : ''}
package ${spec.Name}Utilities;

our %REGISTRY;

${placementNote(spec)}my $CRED_NAME = ${cred};
${'cookie' === spec.where ? `my $COOKIE_HEADER = 'cookie';
` : ''}my $OPTION = \\%${spec.Name}Option::OPTION;

# The client's auth.name option, when set, replaces the name the API declares.
my $auth_name = sub {
  my ($ctx) = @_;
  my $name = ${spec.Name}Option::option($ctx, $OPTION->{'auth.name'});
  return (defined $name && !ref $name && '' ne $name) ? ${'header' === spec.where ? 'lc($name)' : '$name'} : $CRED_NAME;
};
${credentialMark(spec)}${cookieHelper(spec)}
# (${spec.Name}Context $ctx) -> (${spec.Name}Spec|undef, ${spec.Name}Error|undef)
$REGISTRY{prepare_auth} = sub {
  my ($ctx) = @_;
  my $spec = $ctx->{spec};
  return (undef, $ctx->make_error('auth_no_spec',
    'Expected context spec property to be defined.')) unless $spec;

${bag(spec)}${'header' !== spec.where ? '' : `
  # A call passing the credential header as an argument its operation
  # declares sends that value, under the declared or the run-time name.
  my %named = ($CRED_NAME => 1, $auth_name->($ctx) => 1);
  my @own = map { $_->[2] } grep { defined $_->[2] && $named{lc($_->[1])} } call_args($ctx, 'header');
  # A call's own header of that name is the caller's credential too.
  my $call = ref $ctx->{ctrl} ? $ctx->{ctrl}{headers} : undef;
  push @own, map { $call->{$_} } grep {
    $named{lc $_} && defined $call->{$_} && !Voxgig::Struct::is_jnull($call->{$_})
  } sort keys %$call if Voxgig::Struct::ismap($call);
  if (@own) {
    # A redirect to another origin drops what the registry knows.
    $ctx->{utility}{clean_add}->($ctx, Voxgig::Struct::stringify($_)) for @own;
    $credential_mark->($ctx, 1);
    return ($spec, undef);
  }
`}
  if (${spec.Name}Helpers::is_false(${spec.Name}Option::option($ctx, $OPTION->{'auth.active'}))) {
${clear(spec, '$CRED_NAME', '    ')}    $credential_mark->($ctx, 0);
    return ($spec, undef);
  }

  my $scheme = ${spec.Name}Option::auth_scheme($ctx);
${signedBlock(spec)}
  my $name = $auth_name->($ctx);
${'header' === spec.where ? '' : `
  # A credential left under the declared name would travel beside the renamed one.
  if ($name ne $CRED_NAME) {
${clear(spec, '$CRED_NAME', '    ')}  }
`}
  my $cred = ${spec.Name}Option::slot_option($ctx, $scheme);
${basicBlock(spec, wantBasic)}${credBlock(spec)}
  return ($spec, undef);
};

1;
`
}


// The missing-credential test: undef, the NONE sentinel, a JSON null or an
// empty string.
const missing = (v: string) => `!defined ${v} || Voxgig::Struct::is_none(${v})
    || Voxgig::Struct::is_jnull(${v}) || (!ref ${v} && ${v} eq '')`


function credBlock(spec: AuthSpec): string {
  return `
  my $sent = !(${missing('$cred')});
  if ($sent) {
${place(spec)}  }
${'header' === spec.where ? '' : `  else {
${clear(spec, '$name', '    ')}  }
`}
  $credential_mark->($ctx, $sent);
`
}


// Whether a credential went onto this request under the scheme's name, kept on
// the call's context for the error of a 401 or 403. None where the secrets
// feature places the credential, later and perhaps on another thread.
function credentialMark(spec: AuthSpec): string {
  const header = 'header' === spec.where
  return (!header ? '' : `
# A header the caller set under the scheme's name, in any case, goes out
# where no credential is placed, and is replaced where one is.
my $own_spelled = sub {
  my ($ctx, $headers) = @_;
  my %named = ($CRED_NAME => 1, $auth_name->($ctx) => 1);
  return ref($headers) eq 'HASH' && grep { $named{lc $_} } keys %$headers;
};
`) + `
my $credential_mark = sub {
  my ($ctx, $sent) = @_;
  return unless ref($ctx->{out}) eq 'HASH';
  return if ${spec.Name}Option::secrets_active($ctx);
` + (!header ? '' : `  return if !$sent && $own_spelled->($ctx, ref($ctx->{spec}) ? $ctx->{spec}{headers} : undef);
`) + `  if ($sent) {
    $ctx->{out}{credential} = { sent => Voxgig::Struct::JTRUE() };
    return;
  }
  my $scheme = ${spec.Name}Option::auth_scheme($ctx);
  my $needs = Voxgig::Struct::ismap($scheme) ? $scheme->{needs} : undef;
  $needs = ${spec.Name}Helpers::gp($ctx->{config}, 'needs') unless Voxgig::Struct::islist($needs);
  $needs = Voxgig::Struct::islist($needs) ? [@$needs] : [];
  my @unset = grep {
    my $value = ${spec.Name}Option::option_at($ctx, $_);
    !defined($value) || ref($value) || '' eq $value
  } @$needs;
  $ctx->{out}{credential} = {
    sent => Voxgig::Struct::JFALSE(),
    off => Voxgig::Struct::jbool(
      ${spec.Name}Helpers::is_false(${spec.Name}Option::option($ctx, $OPTION->{'auth.active'}))),
    needs => $needs,
    unset => [@unset],
  };
};
`
}


// The cookie header is shared with whatever cookies the caller set, so the
// credential's pair is spliced in and out rather than appended.
function cookieHelper(spec: AuthSpec): string {
  if ('cookie' !== spec.where) {
    return ''
  }

  return `
# Rewrite the cookie header with the named pair removed, then set to VALUE
# when VALUE is defined; every other cookie is kept in order.
my $set_cookie = sub {
  my ($headers, $name, $value) = @_;
  my $existing = $headers->{$COOKIE_HEADER};
  my @kept = defined $existing && !ref $existing ? @{ cookie_keep($existing, { $name => 1 }) } : ();
  push @kept, "$name=$value" if defined $value;
  if (@kept) {
    $headers->{$COOKIE_HEADER} = join('; ', @kept);
  }
  else {
    delete $headers->{$COOKIE_HEADER};
  }
};
`
}


function placementNote(spec: AuthSpec): string {
  if ('query' === spec.where) {
    return `# This API carries its credential as a QUERY PARAMETER (the spec's\n` +
      `# securityScheme says in: query), not as a header.\n`
  }
  if ('cookie' === spec.where) {
    return `# This API carries its credential as a COOKIE (the spec's\n` +
      `# securityScheme says in: cookie), not as a header.\n`
  }
  return ''
}


// The bag the credential lands in. Cookies ride the header bag, because a
// cookie IS a header.
function bag(spec: AuthSpec): string {
  if ('query' === spec.where) {
    return `  my $query = $spec->{query};
  unless (Voxgig::Struct::ismap($query)) {
    $query = {};
    $spec->{query} = $query;
  }

`
  }

  return `  my $headers = $spec->{headers};
`
}


// A header under the scheme's name is the caller's, and goes out.
function clear(spec: AuthSpec, name: string, ind: string): string {
  if ('query' === spec.where) {
    return `${ind}delete $query->{${name}};\n`
  }

  if ('cookie' === spec.where) {
    return `${ind}$set_cookie->($headers, ${name}, undef);\n`
  }

  return 'header' === spec.where ? '' : `${ind}delete $headers->{${name}};\n`
}


// The credential placed replaces the caller's header under either name,
// whatever its case, so the request carries one spelling.
function unspell(ind: string): string {
  return `${ind}delete $headers->{$_} for grep { $_ ne $name && $named{lc $_} } keys %$headers;\n`
}


function place(spec: AuthSpec): string {
  if ('query' === spec.where) {
    return `    # NO PREFIX IN A QUERY STRING: \`?token=Bearer%20abc\` is not a thing
    # any API reads. The prefix is a header convention, and is dropped
    # here deliberately rather than silently concatenated. make_url
    # url-encodes both the name and the value.
    $query->{$name} = (!ref $cred) ? "$cred" : '';
`
  }

  if ('cookie' === spec.where) {
    return `    my $cred_val = (!ref $cred) ? "$cred" : '';
    # Spliced in, replacing an earlier pair of the same name, beside any
    # session or consent pair the caller's own cookie header carries.
    $set_cookie->($headers, $name, $cred_val);
`
  }

  return `    my $auth_prefix = ${spec.Name}Option::option($ctx, $OPTION->{'auth.prefix'});
    $auth_prefix = '' unless defined $auth_prefix && !ref $auth_prefix;
    my $cred_val = (!ref $cred) ? "$cred" : '';
${'header' === spec.where ? unspell('    ') : ''}    # Empty prefix (raw apiKey credential) must not add a leading space.
    $headers->{$name} =
      ('' eq $auth_prefix) ? $cred_val : "$auth_prefix $cred_val";
`
}


function basicBlock(spec: AuthSpec, wantBasic: boolean): string {
  if (!wantBasic) {
    return ''
  }

  return `
  # HTTP Basic joins the user and the password, base64-encoded. The password
  # may be empty (RFC 7617): Lob, for one, documents the key as the user
  # with a blank password (\`curl -u key:\`).
  if (Voxgig::Struct::ismap($scheme) && 'basic' eq ($scheme->{kind} // '')) {
    my $secret = ${spec.Name}Option::slot_option($ctx, $scheme, 'pass');

    my $no_apikey = ${missing('$cred')};
    my $no_secret = ${missing('$secret')};

    if (!$no_apikey) {
      my $auth_prefix = ${spec.Name}Option::option($ctx, $OPTION->{'auth.prefix'});
      $auth_prefix = '' unless defined $auth_prefix && !ref $auth_prefix;
      # '' as the eol: encode_base64 wraps at 76 columns by default, and a
      # newline inside a header value is not a header value.
      my $pass = $no_secret ? '' : $secret;
      my $b64 = MIME::Base64::encode_base64("$cred:$pass", '');
      # The joined, encoded pair is a wire form neither credential's own
      # registration covers.
      $ctx->{utility}{clean_add}->($ctx, $b64);
${unspell('      ')}      $headers->{$name} =
        ('' eq $auth_prefix) ? $b64 : "$auth_prefix $b64";
    }

    $credential_mark->($ctx, !$no_apikey);
    return ($spec, undef);
  }
`
}


export {
  PrepareAuth
}
