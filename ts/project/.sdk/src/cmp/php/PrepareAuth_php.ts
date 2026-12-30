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
require_once __DIR__ . '/PrepareHeaders.php';

class ${N}PrepareAuth
{
    // Where a scheme sends its credential, and under what name. A set of one
    // scheme takes the client's auth.name and auth.prefix options, beneath which
    // make_options sets the scheme's own.
    private static function placement(${N}Context $ctx, array $scheme, bool $lone): array
    {
        $auth = is_array($scheme['auth'] ?? null) ? $scheme['auth'] : [];
        $where = (string)($auth['in'] ?? 'header');
        $fold = fn (string $name): string => 'header' === $where ? strtolower($name) : $name;
        $declared = (string)($auth['name'] ?? '');
        $asked = $lone ? ${N}Option::option($ctx, ${N}Option::entry('auth.name')) : null;
        $prefix = $lone ? ${N}Option::option($ctx, ${N}Option::entry('auth.prefix')) : ($auth['prefix'] ?? null);
        return [
            'where' => $where,
            'name' => $fold(is_string($asked) && '' !== $asked ? $asked : $declared),
            'prefix' => is_string($prefix) ? $prefix : '',
        ];
    }

    // Sets the credential under a name.
    private static function place(${N}Context $ctx, string $where, string $name, mixed $value): void
    {
        $spec = $ctx->spec;
${query ? `
        if ('query' === $where) {
            $spec->query[$name] = $value;
            return;
        }
` : ''}${cookie ? `
        // A cookie has no header of its own: its pair sits in the cookie header.
        if ('cookie' === $where) {
            $kept = ${N}PrepareHeaders::sentCookies($spec->headers, [$name]);
            ${N}PrepareHeaders::setCookies($spec->headers, [...$kept, $name . '=' . $value]);
            return;
        }
` : ''}
        ${N}PrepareHeaders::dropHeaders($spec->headers, [strtolower($name)]);
        $spec->headers[$name] = $value;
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

    // Whether one of these names is one the scheme sends under.
    private static function carries(${N}Context $ctx, array $scheme, bool $lone, array $names): bool
    {
        return [] !== array_intersect(${N}PrepareHeaders::schemeNames($ctx, [$scheme], $lone), $names);
    }

    // Whether the set's credential went onto this request, kept on the call's
    // context for the error a 401 or 403 becomes, with the feature it needed and
    // lacked. A scheme this step did not place counts as sent where what the
    // caller set carries it, and with every one so carried there is no mark. None
    // where the secrets or station feature places the credential, later and
    // perhaps on another thread.
    private static function credentialMark(${N}Context $ctx, ?array $set, array $lacking,
        array $carried, ?string $feature = null): void
    {
        if (${N}Option::secretsActive($ctx)) {
            return;
        }
        $lone = 1 === count(${N}PrepareHeaders::setSchemes($set));
        $missing = array_filter($lacking,
            fn (array $scheme): bool => !self::carries($ctx, $scheme, $lone, $carried));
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
        $schemes = ${N}PrepareHeaders::setSchemes($set);
        $lone = 1 === count($schemes);
        $off = false === ${N}Option::option($ctx, ${N}Option::entry('auth.active'));
        $own = ${N}PrepareHeaders::ownNames($ctx);

        // What a call passes itself under the scheme's name is its credential.
        $ownCarries = fn (array $scheme): bool => self::carries($ctx, $scheme, $lone, $own);

        // A client with auth switched off sends no credential, and is marked
        // before its set is read.
        $marked = $off;
        $signed = false;
        $sends = [];
        $lacking = $off ? array_filter($schemes, fn (array $scheme): bool => !$ownCarries($scheme)) : [];
        $feature = null;
        foreach ($off ? [] : $schemes as $scheme) {
            // The hmac feature writes the signature on each attempt, after this step.
            if ('hmac' === ($scheme['kind'] ?? null) && true === ${N}Option::featureOption($ctx, 'hmac', 'active')) {
                $signed = true;
                continue;
            }

            $marked = true;
            if ($ownCarries($scheme)) {
                continue;
            }

            if ('hmac' === ($scheme['kind'] ?? null)) {
                $lacking[] = $scheme;
                $feature = $feature ?? 'hmac';
                continue;
            }

            $at = self::placement($ctx, $scheme, $lone);
            $cred = self::credential($ctx, $scheme);
            if (null === $cred || '' === $cred) {
                $lacking[] = $scheme;
                // A token is refreshed by the secrets feature where the caller holds none.
                $feature = $feature ?? ('secrets' === ($scheme['feature'] ?? null) ? 'secrets' : null);
            } else {
                // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
                // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
                $sends[] = [$at, 'header' === $at['where'] && '' !== $at['prefix'] ? $at['prefix'] . ' ' . $cred : $cred];
            }
        }

        if ($signed || [] !== $sends) {
            foreach (${N}PrepareHeaders::dropCaller($ctx, $spec->headers, $own, $lacking) as $name) {
                unset($spec->query[$name]);
            }
        }
        // What the caller set carries, read before the credentials go in.
        ${N}PrepareHeaders::registerCaller($ctx, $own);
        $carried = ${N}PrepareHeaders::sentNames($ctx);
        foreach ($sends as [$at, $value]) {
            self::place($ctx, $at['where'], $at['name'], $value);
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
