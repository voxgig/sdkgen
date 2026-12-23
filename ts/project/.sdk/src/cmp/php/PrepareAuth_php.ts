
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
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const schemes = fact(model.main[KIT], 'schemes')

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuth.' + target.ext }, () => {
      Content(render({
        Name: model.const.Name,
        active: !authFact.suppressed,
        where: authFact.in,
        name: authFact.name,
        basic: authFact.basic || schemes.some((s: any) => 'basic' === s.kind),
        signed: schemes.some((s: any) => 'hmac' === s.kind),
        prefix: authFact.prefix,
      }))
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
  prefix: string,
}


function render(spec: AuthSpec): string {
  const Name = spec.Name

  const head = `<?php
declare(strict_types=1);

// ${Name} SDK utility: prepare_auth

`

  if (!spec.active) {
    return head + `// This SDK is configured with authentication off, so there is no
// credential to place. The class stays in the pipeline because make_spec
// calls prepare_auth unconditionally.
class ${Name}PrepareAuth
{
    /**
     * @param ${Name}Context $ctx
     * @return array{0: ?${Name}Spec, 1: ?${Name}Error}
     */
    public static function call(${Name}Context $ctx): array
    {
        $spec = $ctx->spec;
        if (!$spec) {
            return [null, $ctx->make_error('auth_no_spec', 'Expected context spec property to be defined.')];
        }

        return [$spec, null];
    }
}
`
  }

  const bag = bagVar(spec.where)

  return head + `require_once __DIR__ . '/Option.php';
${'cookie' === spec.where ? "require_once __DIR__ . '/PrepareHeaders.php';\n" : ''}${'header' === spec.where ? "require_once __DIR__ . '/Param.php';\n" : ''}
class ${Name}PrepareAuth
{
${constants(spec)}${authName(spec)}${cookieHelper(spec)}${credentialMark(spec)}
    /**
     * @param ${Name}Context $ctx
     * @return array{0: ?${Name}Spec, 1: ?${Name}Error}
     */
    public static function call(${Name}Context $ctx): array
    {
        $spec = $ctx->spec;
        if (!$spec) {
            return [null, $ctx->make_error('auth_no_spec', 'Expected context spec property to be defined.')];
        }

        $${bag} = &$spec->${bag};
${ownHeader(spec)}
        // A client with auth switched off sends no credential.
        if (false === ${Name}Option::option($ctx, ${Name}Option::entry('auth.active'))) {
${clear(spec.where, 'self::' + credConst(spec.where))}            self::credentialMark($ctx, false);
            return [$spec, null];
        }

        $scheme = ${Name}Option::authSchemeOf($ctx);
${signedBlock(spec)}
        $name = self::authName($ctx);
${renamed(spec)}
        $cred = ${Name}Option::slotOption($ctx, $scheme);
${basicBlock(spec)}${placeBlock(spec)}
        self::credentialMark($ctx, $sent);
        return [$spec, null];
    }
}
`
}


// A call passing the credential header as an argument its operation
// declares sends that value, under the declared or the run-time name.
function ownHeader(spec: AuthSpec): string {
  if ('header' !== spec.where) {
    return ''
  }

  return `
        $named = [self::HEADER_AUTH, self::authName($ctx)];
        $own = [];
        foreach (${spec.Name}Param::callArgs($ctx, 'header') as [$_n, $wire, $val]) {
            if (null !== $val && in_array(strtolower($wire), $named, true)) {
                $own[] = $val;
            }
        }
        // A call's own header of that name is the caller's credential too.
        foreach ($ctx->ctrl->headers ?? [] as $key => $val) {
            if (null !== $val && in_array(strtolower((string) $key), $named, true)) {
                $own[] = $val;
            }
        }
        if ([] !== $own) {
            // A redirect to another origin drops what the registry knows.
            foreach ($own as $val) {
                ($ctx->utility->clean_add)($ctx, \\Voxgig\\Struct\\Struct::stringify($val));
            }
            self::credentialMark($ctx, true);
            return [$spec, null];
        }
`
}


// A header placement drops the declared name as it writes the renamed one.
function renamed(spec: AuthSpec): string {
  return 'header' === spec.where ? '' : `
        // A credential left under the declared name would travel beside the renamed one.
        if ($name !== self::${credConst(spec.where)}) {
${clear(spec.where, 'self::' + credConst(spec.where))}        }
`
}


// The credential placed replaces the caller's header under either name,
// whatever its case, so the request carries one spelling.
function unspell(indent: number): string {
  const i = ' '.repeat(indent)
  return `${i}foreach (array_keys($headers) as $key) {
${i}    if ($key !== $name && in_array(strtolower((string) $key), $named, true)) {
${i}        unset($headers[$key]);
${i}    }
${i}}
`
}


// The hmac feature writes a signing scheme's credential on each attempt.
function signedBlock(spec: AuthSpec): string {
  return !spec.signed ? '' : `
        if ('hmac' === ($scheme['kind'] ?? null)) {
${clear(spec.where, 'self::' + credConst(spec.where))}            return [$spec, null];
        }
`
}


// The bag the credential lands in, per placement. Cookies ride the header
// bag because a cookie IS a header.
function bagVar(where: string): string {
  return 'query' === where ? 'query' : 'headers'
}


function credConst(where: string): string {
  return 'query' === where ? 'QUERY_AUTH' : 'cookie' === where ? 'COOKIE_AUTH' : 'HEADER_AUTH'
}


function constants(spec: AuthSpec): string {
  const name = 'header' === spec.where ? spec.name.toLowerCase() : spec.name

  const cookieConst = 'cookie' === spec.where ?
    `    private const HEADER_COOKIE = 'cookie';\n` : ''

  return `    private const ${credConst(spec.where)} = ${phpstr(name)};
${cookieConst}`
}


// A spec reaching prepare_auth may already carry the credential pair, and
// leaving it sends a withdrawn credential. A header under the scheme's name
// is the caller's, and goes out.
function clear(where: string, name: string): string {
  if ('cookie' === where) {
    return `            self::applyCookie($headers, ${name}, null);\n`
  }
  return 'header' === where ? '' : `            unset($${bagVar(where)}[${name}]);\n`
}


function authName(spec: AuthSpec): string {
  const name = 'header' === spec.where ? 'strtolower($name)' : '$name'
  return `
    // The client's auth.name option, when set, replaces the name the API declares.
    private static function authName(${spec.Name}Context $ctx): string
    {
        $name = ${spec.Name}Option::option($ctx, ${spec.Name}Option::entry('auth.name'));
        return is_string($name) && '' !== $name ? ${name} : self::${credConst(spec.where)};
    }
`
}


// Whether a credential went onto this request under the scheme's name, kept on
// the call's context for the error of a 401 or 403. None where the secrets
// feature places the credential, later and perhaps on another thread.
function credentialMark(spec: AuthSpec): string {
  const header = 'header' === spec.where
  return (!header ? '' : `
    // A header the caller set under the scheme's name, in any case, goes out
    // where no credential is placed, and is replaced where one is.
    private static function ownSpelled(${spec.Name}Context $ctx, ?array $headers): bool
    {
        $named = [self::HEADER_AUTH, self::authName($ctx)];
        foreach (array_keys($headers ?? []) as $key) {
            if (in_array(strtolower((string) $key), $named, true)) {
                return true;
            }
        }
        return false;
    }
`) + `
    private static function credentialMark(${spec.Name}Context $ctx, bool $sent): void
    {
        if (${spec.Name}Option::secretsActive($ctx)) {
            return;
        }
` + (!header ? '' : `        if (!$sent && self::ownSpelled($ctx, $ctx->spec?->headers)) {
            return;
        }
`) + `        if ($sent) {
            $ctx->out['credential'] = ['sent' => true];
            return;
        }
        $needs = ${spec.Name}Option::authSchemeOf($ctx)['needs'] ?? null;
        if (!\\Voxgig\\Struct\\Struct::islist($needs)) {
            $needs = \\Voxgig\\Struct\\Struct::getprop($ctx->config, 'needs');
        }
        $needs = \\Voxgig\\Struct\\Struct::islist($needs) ? iterator_to_array($needs, false) : [];
        $unset = array_values(array_filter($needs, function ($need) use ($ctx) {
            $val = ${spec.Name}Option::optionAt($ctx, (string) $need);
            return !is_string($val) || '' === $val;
        }));
        $ctx->out['credential'] = [
            'sent' => false,
            'off' => false === ${spec.Name}Option::option($ctx, ${spec.Name}Option::entry('auth.active')),
            'needs' => $needs,
            'unset' => $unset,
        ];
    }
`
}


// Splicing keeps the caller's other cookies and makes placement idempotent.
function cookieHelper(spec: AuthSpec): string {
  if ('cookie' !== spec.where) {
    return ''
  }

  return `
    private static function applyCookie(array &$headers, string $name, ?string $value): void
    {
        $existing = $headers[self::HEADER_COOKIE] ?? '';
        $kept = is_string($existing) ? ${spec.Name}PrepareHeaders::cookieKeep($existing, [$name]) : [];

        if (null !== $value) {
            $kept[] = $name . '=' . $value;
        }

        if ([] === $kept) {
            unset($headers[self::HEADER_COOKIE]);
        } else {
            $headers[self::HEADER_COOKIE] = implode('; ', $kept);
        }
    }
`
}


// HTTP Basic is header-only by definition: the scheme is
// `Authorization: Basic base64(user:pass)`. It cannot be expressed as a
// query parameter or a cookie, so the branch is emitted only where it can
// mean something.
function basicActive(spec: AuthSpec): boolean {
  return spec.basic && 'header' === spec.where
}


function basicBlock(spec: AuthSpec): string {
  if (!basicActive(spec)) {
    return ''
  }

  return `
        // HTTP Basic joins the user and the password, base64-encoded. The
        // password may be empty (RFC 7617): Lob, for one, documents the key as
        // the user with a blank password (\`curl -u key:\`).
        if ('basic' === ($scheme['kind'] ?? null)) {
            $secret = ${spec.Name}Option::slotOption($ctx, $scheme, 'pass');
            $cred_val = is_string($cred) ? $cred : '';
            $secret_val = is_string($secret) ? $secret : '';

            if ($cred_val !== '') {
                $auth_prefix = ${spec.Name}Option::option($ctx, ${spec.Name}Option::entry('auth.prefix')) ?? '';
                $b64 = base64_encode("{$cred_val}:{$secret_val}");
                // The joined, encoded pair is a wire form neither credential's
                // own registration covers.
                ($ctx->utility->clean_add)($ctx, $b64);
${unspell(16)}                $headers[$name] = $auth_prefix === ''
                    ? $b64 : "{$auth_prefix} {$b64}";
            }

            self::credentialMark($ctx, $cred_val !== '');
            return [$spec, null];
        }
`
}


function placeBlock(spec: AuthSpec): string {
  const missing = `null === $cred || '' === $cred`

  if ('cookie' === spec.where) {
    return `
        $sent = !(${missing});

        if ($sent) {
            // One \`Cookie:\` header holds every cookie, separated by '; '.
            self::applyCookie($headers, $name, is_string($cred) ? $cred : '');
        } else {
            self::applyCookie($headers, $name, null);
        }
`
  }

  if ('query' === spec.where) {
    return `
        $sent = !(${missing});

        if ($sent) {
            // NO PREFIX IN A QUERY STRING. \`?token=Bearer%20abc\` is not a
            // thing any API reads; the prefix is a header convention and is
            // dropped here deliberately rather than silently concatenated.
            $query[$name] = is_string($cred) ? $cred : '';
        } else {
            unset($query[$name]);
        }
`
  }

  return `
        $sent = !(${missing});

        if ($sent) {
            $auth_prefix = ${spec.Name}Option::option($ctx, ${spec.Name}Option::entry('auth.prefix')) ?? '';
            $cred_val = is_string($cred) ? $cred : '';
${'header' === spec.where ? unspell(12) : ''}            // Empty prefix (raw apiKey credential) must not add a leading space.
            $headers[$name] = $auth_prefix === ''
                ? $cred_val : "{$auth_prefix} {$cred_val}";
        }${'header' === spec.where ? '' : ` else {
${clear(spec.where, '$name')}        }`}
`
}


function phpstr(s: string): string {
  return "'" + String(s).replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'"
}


export {
  PrepareAuth,
  render,
}
