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

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuth.' + target.ext }, () => {
      Content(render({ Name: model.const.Name, active: !authFact.suppressed, wheres, basic }))
    })
  })
})


type AuthSpec = { Name: string, active: boolean, wheres: string[], basic: boolean }


function render(spec: AuthSpec): string {
  const N = spec.Name
  const header = spec.wheres.includes('header')
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  const head = `<?php
declare(strict_types=1);

// ${N} SDK utility: prepare_auth

`

  const guard = `    /**
     * @param ${N}Context $ctx
     * @return array{0: ?${N}Spec, 1: ?${N}Error}
     */
    public static function call(${N}Context $ctx): array
    {
        $spec = $ctx->spec;
        if (!$spec) {
            return [null, $ctx->make_error('auth_no_spec', 'Expected context spec property to be defined.')];
        }
`

  if (!spec.active) {
    return head + `// This SDK is configured with authentication off, so there is no
// credential to place. The class stays in the pipeline because make_spec
// calls prepare_auth unconditionally.
class ${N}PrepareAuth
{
${guard}
        return [$spec, null];
    }
}
`
  }

  return head + `require_once __DIR__ . '/Option.php';
${cookie ? "require_once __DIR__ . '/PrepareHeaders.php';\n" : ''}${header ? "require_once __DIR__ . '/Param.php';\n" : ''}
class ${N}PrepareAuth
{
${cookie ? `    private const COOKIE_HEADER = 'cookie';

` : ''}    // Where a scheme sends its credential, and under what name. A set of one
    // scheme takes the client's auth.name and auth.prefix options, beneath which
    // make_options sets the scheme's own.
    private static function placement(${N}Context $ctx, array $scheme, bool $lone): array
    {
        $auth = is_array($scheme['auth'] ?? null) ? $scheme['auth'] : [];
        $where = (string)($auth['in'] ?? 'header');
        $fold = fn (string $name): string => 'header' === $where ? strtolower($name) : $name;
        $declared = $fold((string)($auth['name'] ?? ''));
        $asked = $lone ? ${N}Option::option($ctx, ${N}Option::entry('auth.name')) : null;
        $prefix = $lone ? ${N}Option::option($ctx, ${N}Option::entry('auth.prefix')) : ($auth['prefix'] ?? null);
        return [
            'where' => $where,
            'declared' => $declared,
            'name' => is_string($asked) && '' !== $asked ? $fold($asked) : $declared,
            'prefix' => is_string($prefix) ? $prefix : '',
        ];
    }

    // The names a scheme's credential may sit under: the declared one and the
    // client's own; a signature's header, which the hmac feature writes.
    public static function names(${N}Context $ctx, array $scheme, bool $lone): array
    {
        if ('hmac' === ($scheme['kind'] ?? null)) {
            $name = is_array($scheme['hmac'] ?? null) ? ($scheme['hmac']['header'] ?? null) : null;
            return is_string($name) && '' !== $name ? [['header', strtolower($name)]] : [];
        }
        $at = self::placement($ctx, $scheme, $lone);
        return [[$at['where'], $at['declared']], [$at['where'], $at['name']]];
    }

    // Sets the credential under a name, or with none removes it.
    private static function place(${N}Context $ctx, string $where, string $name, mixed $value): void
    {
        $spec = $ctx->spec;
${query ? `
        if ('query' === $where) {
            if (null === $value) {
                unset($spec->query[$name]);
            } else {
                $spec->query[$name] = $value;
            }
            return;
        }
` : ''}${cookie ? `
        // A cookie has no header of its own: its pair sits in the cookie header.
        if ('cookie' === $where) {
            $existing = $spec->headers[self::COOKIE_HEADER] ?? '';
            $kept = is_string($existing) ? ${N}PrepareHeaders::cookieKeep($existing, [$name]) : [];
            if (null !== $value) {
                $kept[] = $name . '=' . $value;
            }
            if ([] === $kept) {
                unset($spec->headers[self::COOKIE_HEADER]);
            } else {
                $spec->headers[self::COOKIE_HEADER] = implode('; ', $kept);
            }
            return;
        }
` : ''}
        if (null === $value) {
            unset($spec->headers[$name]);
        } else {
            $spec->headers[$name] = $value;
        }
    }

    // What a scheme sends: the secrets feature's value for its record, else the option's.
    private static function credential(${N}Context $ctx, array $scheme): mixed
    {
${spec.basic ? `        // HTTP Basic joins the user and the password, base64-encoded. The
        // password may be empty (RFC 7617): Lob, for one, documents the key as
        // the user with a blank password (\`curl -u key:\`).
        if ('basic' === ($scheme['kind'] ?? null)) {
            $slot = is_array($scheme['slot'] ?? null) ? $scheme['slot'] : [];
            $user = ${N}Option::heldOption($ctx, $slot['user'] ?? null);
            if (!is_scalar($user) || '' === (string)$user) {
                return null;
            }
            $pass = ${N}Option::heldOption($ctx, $slot['pass'] ?? null);
            $b64 = base64_encode($user . ':' . (is_scalar($pass) ? (string)$pass : ''));
            // The joined, encoded pair is a wire form neither credential's
            // own registration covers.
            ($ctx->utility->clean_add)($ctx, $b64);
            return $b64;
        }
` : ''}        return ${N}Option::heldOption($ctx, ${N}Option::slotId($scheme));
    }
${header ? `
    // The header names of a set's schemes, declared and the client's own.
    private static function headerNames(${N}Context $ctx, array $schemes): array
    {
        $out = [];
        foreach ($schemes as $scheme) {
            foreach (self::names($ctx, $scheme, 1 === count($schemes)) as [$where, $name]) {
                if ('header' === $where) {
                    $out[] = $name;
                }
            }
        }
        return $out;
    }

    // A call's own header under a scheme's name is the caller's credential: each
    // is registered, since a redirect to another origin drops what the registry knows.
    public static function ownHeaders(${N}Context $ctx, array $schemes): array
    {
        $named = self::headerNames($ctx, $schemes);
        $own = [];
        $keep = function (string $name, mixed $val) use ($ctx, $named, &$own): void {
            if (null !== $val && in_array($name, $named, true)) {
                $own[] = $name;
                ($ctx->utility->clean_add)($ctx, \\Voxgig\\Struct\\Struct::stringify($val));
            }
        };
        foreach (${N}Param::callArgs($ctx, 'header') as [$_n, $wire, $val]) {
            $keep(strtolower((string)$wire), $val);
        }
        foreach ($ctx->ctrl->headers ?? [] as $key => $val) {
            $keep(strtolower((string)$key), $val);
        }
        return $own;
    }

    // The header names the request carries before this step places a credential:
    // a caller's header under a scheme's name in another case is not cleared, and
    // goes out.
    private static function carriedHeaders(${N}Context $ctx): array
    {
        return array_map(fn ($key): string => strtolower((string)$key), array_keys($ctx->spec?->headers ?? []));
    }
` : ''}
    // Whether the set's credential went onto this request, kept on the call's
    // context for the error a 401 or 403 becomes, with the feature it needed and
    // lacked. A scheme this step did not place counts as sent where the caller's
    // own header carries it, and with every one so carried there is no mark. None
    // where the secrets or station feature places the credential, later and
    // perhaps on another thread.
    private static function credentialMark(${N}Context $ctx, ?array $set, array $lacking,
        array $carried, ?string $feature = null): void
    {
        if (${N}Option::secretsActive($ctx)) {
            return;
        }
        $lone = 1 === count(is_array($set['scheme'] ?? null) ? $set['scheme'] : []);
        $missing = array_values(array_filter($lacking, function (array $scheme) use ($ctx, $lone, $carried): bool {
            foreach (self::names($ctx, $scheme, $lone) as [$where, $name]) {
                if ('header' === $where && in_array($name, $carried, true)) {
                    return false;
                }
            }
            return true;
        }));
        if ([] === $missing) {
            if ([] === $lacking) {
                $ctx->out['credential'] = ['sent' => true];
            }
            return;
        }
        $path = fn (mixed $id): string => ${N}Option::path((string)$id);
        $needs = array_map($path, is_array($set['option'] ?? null) ? $set['option'] : []);
        $theirs = [];
        foreach ($missing as $scheme) {
            foreach (is_array($scheme['slot'] ?? null) ? $scheme['slot'] : [] as $id) {
                $theirs[] = $path($id);
            }
        }
        $mark = [
            'sent' => false,
            'off' => false === ${N}Option::option($ctx, ${N}Option::entry('auth.active')),
            'needs' => $needs,
            'unset' => array_values(array_filter($needs, function (string $need) use ($ctx, $theirs): bool {
                $val = ${N}Option::optionAt($ctx, $need);
                return in_array($need, $theirs, true) && (!is_string($val) || '' === $val);
            })),
        ];
        if (null !== $feature) {
            $mark['feature'] = $feature;
        }
        $ctx->out['credential'] = $mark;
    }

${guard}
        $set = ${N}Option::declaredSet($ctx);
        $schemes = array_values(array_filter(is_array($set['scheme'] ?? null) ? $set['scheme'] : [], 'is_array'));
        $lone = 1 === count($schemes);
        $off = false === ${N}Option::option($ctx, ${N}Option::entry('auth.active'));
        $own = ${header ? 'self::ownHeaders($ctx, $schemes)' : '[]'};

        // Every name the API's first set and this set send under is this step's,
        // and what it does not send there goes: a credential left under one would
        // travel beside the set's.
        $first = $ctx->config['sets'][0]['scheme'] ?? [];
        foreach (array_merge(is_array($first) ? $first : [], $schemes) as $scheme) {
            if (!is_array($scheme)) {
                continue;
            }
            foreach (self::names($ctx, $scheme, $lone && in_array($scheme, $schemes, true)) as [$where, $name]) {
                if (!('header' === $where && in_array($name, $own, true))) {
                    self::place($ctx, $where, $name, null);
                }
            }
        }

        $carried = ${header ? 'self::carriedHeaders($ctx)' : '[]'};
        // A call's own header under the scheme's name is its credential.
        $ownCarries = function (array $scheme) use ($ctx, $lone, $own): bool {
            foreach (self::names($ctx, $scheme, $lone) as [$where, $name]) {
                if ('header' === $where && in_array($name, $own, true)) {
                    return true;
                }
            }
            return false;
        };

        // A client with auth switched off sends no credential, and is marked
        // before its set is read.
        $marked = $off;
        $lacking = $off ? array_values(array_filter($schemes, fn (array $scheme): bool => !$ownCarries($scheme))) : [];
        $feature = null;
        foreach ($off ? [] : $schemes as $scheme) {
            if ($ownCarries($scheme)) {
                $marked = true;
                continue;
            }

            // The hmac feature writes the signature on each attempt, after this step.
            if ('hmac' === ($scheme['kind'] ?? null)) {
                if (true !== ${N}Option::featureOption($ctx, 'hmac', 'active')) {
                    $marked = true;
                    $lacking[] = $scheme;
                    $feature = $feature ?? 'hmac';
                }
                continue;
            }

            $marked = true;
            $at = self::placement($ctx, $scheme, $lone);
            $cred = self::credential($ctx, $scheme);
            if (null === $cred || '' === $cred) {
                $lacking[] = $scheme;
                // A token is bought by the secrets feature where the caller holds none.
                $feature = $feature ?? ('secrets' === ($scheme['feature'] ?? null) ? 'secrets' : null);
            } else {
                // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
                // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
                self::place($ctx, $at['where'], $at['name'],
                    'header' === $at['where'] && '' !== $at['prefix'] ? $at['prefix'] . ' ' . $cred : $cred);
            }
        }

        if ($marked) {
            self::credentialMark($ctx, $set, $lacking, $carried, $feature);
        }
        return [$spec, null];
    }
}
`
}


export {
  PrepareAuth,
  render,
}
