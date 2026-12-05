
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

  return head + `${'cookie' === spec.where ? "require_once __DIR__ . '/PrepareHeaders.php';\n\n" : ''}${'header' === spec.where ? "require_once __DIR__ . '/Param.php';\n\n" : ''}class ${Name}PrepareAuth
{
${constants(spec)}${authName(spec)}${cookieHelper(spec)}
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
        $options = $ctx->client->options_map();
${ownHeader(spec)}
        // Public APIs that need no auth omit the options.auth block entirely.
        if (!isset($options['auth']) || $options['auth'] === null) {
${clear(spec.where, 'self::' + credConst(spec.where))}            return [$spec, null];
        }
${signedBlock(spec)}
        $name = self::authName($options);

        // A credential left under the declared name would travel beside the renamed one.
        if ($name !== self::${credConst(spec.where)}) {
${clear(spec.where, 'self::' + credConst(spec.where))}        }

        $apikey = \\Voxgig\\Struct\\Struct::getprop($options, self::OPTION_APIKEY, self::NOT_FOUND);
${basicBlock(spec)}${placeBlock(spec)}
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
        $named = [self::HEADER_AUTH, self::authName($options)];
        $own = [];
        foreach (${spec.Name}Param::callArgs($ctx, 'header') as [$_n, $wire, $val]) {
            if (null !== $val && in_array(strtolower($wire), $named, true)) {
                $own[] = $val;
            }
        }
        if ([] !== $own) {
            // A redirect to another origin drops what the registry knows.
            foreach ($own as $val) {
                ($ctx->utility->clean_add)($ctx, \\Voxgig\\Struct\\Struct::stringify($val));
            }
            return [$spec, null];
        }
`
}


// The hmac feature writes a signing scheme's credential on each attempt.
function signedBlock(spec: AuthSpec): string {
  return !spec.signed ? '' : `
        if ('hmac' === \\Voxgig\\Struct\\Struct::getpath($options, '__derived__.scheme.kind')) {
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

  const secretConst = basicActive(spec) ?
    `    private const OPTION_SECRET = 'secret';\n` : ''

  return `    private const ${credConst(spec.where)} = ${phpstr(name)};
${cookieConst}    private const OPTION_APIKEY = 'apikey';
${secretConst}    private const NOT_FOUND = '__NOTFOUND__';
`
}


// A spec reaching prepare_auth may already carry the credential pair, and
// leaving it sends a withdrawn credential.
function clear(where: string, name: string): string {
  if ('cookie' === where) {
    return `            self::applyCookie($headers, ${name}, null);\n`
  }
  return `            unset($${bagVar(where)}[${name}]);\n`
}


function authName(spec: AuthSpec): string {
  const name = 'header' === spec.where ? 'strtolower($name)' : '$name'
  return `
    // The client's auth.name option, when set, replaces the name the API declares.
    private static function authName(array $options): string
    {
        $name = \\Voxgig\\Struct\\Struct::getpath($options, 'auth.name');
        return is_string($name) && '' !== $name ? ${name} : self::${credConst(spec.where)};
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
        // True HTTP Basic Auth joins the two credentials, base64-encoded - a
        // single token in the header (the branch below) can never
        // authenticate against an API that actually checks
        // \`Authorization: Basic base64(user:pass)\`. The password may be
        // empty (RFC 7617): Lob, for one, documents the key as the user with
        // a blank password (\`curl -u key:\`).
        if (true === (\\Voxgig\\Struct\\Struct::getpath($options, 'auth.basic') ?? false)) {
            $secret = \\Voxgig\\Struct\\Struct::getprop($options, self::OPTION_SECRET, self::NOT_FOUND);
            $apikey_val = is_string($apikey) && $apikey !== self::NOT_FOUND ? $apikey : '';
            $secret_val = is_string($secret) && $secret !== self::NOT_FOUND ? $secret : '';

            if ($apikey_val === '') {
                unset($headers[$name]);
            } else {
                $auth_prefix = \\Voxgig\\Struct\\Struct::getpath($options, 'auth.prefix') ?? '';
                $b64 = base64_encode("{$apikey_val}:{$secret_val}");
                // The joined, encoded pair is a wire form neither credential's
                // own registration covers.
                ($ctx->utility->clean_add)($ctx, $b64);
                $headers[$name] = $auth_prefix === ''
                    ? $b64 : "{$auth_prefix} {$b64}";
            }

            return [$spec, null];
        }
`
}


function placeBlock(spec: AuthSpec): string {
  const missing = `(is_string($apikey) && ($apikey === self::NOT_FOUND || $apikey === ''))
            || $apikey === null`

  if ('cookie' === spec.where) {
    return `
        $missing = ${missing};

        if ($missing) {
            self::applyCookie($headers, $name, null);
        } else {
            // One \`Cookie:\` header holds every cookie, separated by '; '.
            self::applyCookie($headers, $name, is_string($apikey) ? $apikey : '');
        }
`
  }

  if ('query' === spec.where) {
    return `
        if (
            ${missing}
        ) {
            unset($query[$name]);
        } else {
            // NO PREFIX IN A QUERY STRING. \`?token=Bearer%20abc\` is not a
            // thing any API reads; the prefix is a header convention and is
            // dropped here deliberately rather than silently concatenated.
            $query[$name] = is_string($apikey) ? $apikey : '';
        }
`
  }

  return `
        if (
            ${missing}
        ) {
            unset($headers[$name]);
        } else {
            $auth_prefix = \\Voxgig\\Struct\\Struct::getpath($options, 'auth.prefix') ?? '';
            $apikey_val = is_string($apikey) ? $apikey : '';
            // Empty prefix (raw apiKey credential) must not add a leading space.
            $headers[$name] = $auth_prefix === ''
                ? $apikey_val : "{$auth_prefix} {$apikey_val}";
        }
`
}


function phpstr(s: string): string {
  return "'" + String(s).replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'"
}


export {
  PrepareAuth,
  render,
}
