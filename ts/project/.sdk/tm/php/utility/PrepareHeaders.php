<?php
declare(strict_types=1);

// ProjectName SDK utility: prepare_headers

require_once __DIR__ . '/Param.php';
require_once __DIR__ . '/Media.php';
require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/Clean.php';

class ProjectNamePrepareHeaders
{
    /**
     * @param ProjectNameContext $ctx
     * @return array<string, mixed>
     */
    public static function call(ProjectNameContext $ctx): array
    {
        $out = ProjectNameOption::option($ctx, ProjectNameOption::entry('headers'));
        $out = is_array($out) ? $out : [];
        // A call's own headers replace the client's of the same name, whatever its case.
        $call = $ctx->ctrl->headers ?? null;
        if (is_array($call)) {
            ProjectNameClean::add_sensitive($ctx, ['headers' => $call]);
            foreach ($call as $name => $val) {
                self::dropHeaders($out, [strtolower((string)$name)]);
                if (null !== $val) {
                    $out[$name] = $val;
                }
            }
        }
        $out = ProjectNameMedia::headers($ctx->point, $out);
        // A header argument replaces a default of the same name, whatever its
        // case.
        foreach (ProjectNameParam::callArgs($ctx, 'header') as [$name, $orig, $val]) {
            if (null !== $val) {
                $wire = strtolower($orig);
                self::dropHeaders($out, [$wire]);
                $out[$wire] = \Voxgig\Struct\Struct::stringify($val);
            }
        }
        // A cookie argument travels in the cookie header, form serialized and
        // percent-encoded, replacing a cookie of the same name among those the
        // caller's headers already send.
        $sent = [];
        foreach (ProjectNameParam::callArgs($ctx, 'cookie') as [$name, $orig, $val]) {
            if (null !== $val) {
                $sent[] = [$orig, $val];
            }
        }
        if (0 < count($sent)) {
            $names = array_merge(...array_map(
                fn($arg) => \Voxgig\Struct\Struct::ismap($arg[1])
                    ? array_map(fn($key) => \Voxgig\Struct\Struct::escurl((string) $key),
                        \Voxgig\Struct\Struct::keysof($arg[1]))
                    : [$arg[0]],
                $sent
            ));
            $kept = [];
            foreach (array_keys($out) as $key) {
                if (!is_string($key) || 'cookie' !== strtolower($key)) {
                    continue;
                }
                $given = $out[$key];
                unset($out[$key]);
                if (!is_string($given)) {
                    continue;
                }
                $kept = array_merge($kept, self::cookieKeep($given, $names));
            }
            foreach ($sent as [$orig, $val]) {
                $pair = self::cookiePair($orig, $val);
                if ('' !== $pair) {
                    $kept[] = $pair;
                }
            }
            if (0 < count($kept)) {
                $out['cookie'] = implode('; ', $kept);
            }
        }
        return $out;
    }

    // The form style of a cookie parameter: a list repeats the name, a map
    // sends its own keys, and every value is percent-encoded.
    private static function cookiePair(string $wire, mixed $val): string
    {
        $esc = fn($v) => \Voxgig\Struct\Struct::escurl(\Voxgig\Struct\Struct::stringify($v));
        if (\Voxgig\Struct\Struct::islist($val)) {
            $pairs = array_map(fn($item) => $wire . '=' . $esc($item), $val);
        } elseif (\Voxgig\Struct\Struct::ismap($val)) {
            $pairs = array_map(
                fn($key) => \Voxgig\Struct\Struct::escurl((string) $key) . '='
                    . $esc(\Voxgig\Struct\Struct::getprop($val, $key)),
                \Voxgig\Struct\Struct::keysof($val)
            );
        } else {
            $pairs = [$wire . '=' . $esc($val)];
        }
        return implode('; ', $pairs);
    }

    // The caller's cookie pieces with the named cookies removed: a cookie is
    // one ;-delimited piece, whatever its value holds.
    /**
     * @param string $header
     * @param list<string> $names
     * @return list<string>
     */
    public static function cookieKeep(string $header, array $names): array
    {
        $kept = [];
        foreach (explode(';', $header) as $piece) {
            $cookie = trim($piece);
            if ('' !== $cookie && !in_array(trim(explode('=', $cookie, 2)[0]), $names, true)) {
                $kept[] = $cookie;
            }
        }
        return $kept;
    }

    /**
     * @param array<string, mixed> $headers
     * @param array<string> $names in lower case
     */
    public static function dropHeaders(array &$headers, array $names): void
    {
        foreach (array_keys($headers) as $key) {
            if (in_array(strtolower((string)$key), $names, true)) {
                unset($headers[$key]);
            }
        }
    }

    // The control of a direct call, with the headers it passes beside it over the control's own.
    /**
     * @param array<string, mixed> $fetchargs
     * @return array<string, mixed>
     */
    public static function directCtrl(array $fetchargs): array
    {
        $ctrl = ProjectNameHelpers::to_map($fetchargs['ctrl'] ?? null) ?? [];
        $own = $fetchargs['headers'] ?? null;
        if (is_array($own)) {
            $headers = ProjectNameHelpers::to_map($ctrl['headers'] ?? null) ?? [];
            self::dropHeaders($headers, array_map(fn ($name) => strtolower((string)$name), array_keys($own)));
            $ctrl['headers'] = $own + $headers;
        }
        return $ctrl;
    }

    // The lower-case names of the headers a call passes itself.
    /** @return list<string> */
    public static function ownHeaders(ProjectNameContext $ctx): array
    {
        $own = [];
        foreach (ProjectNameParam::callArgs($ctx, 'header') as [$_n, $wire, $val]) {
            if (null !== $val) {
                $own[] = strtolower($wire);
            }
        }
        foreach ($ctx->ctrl->headers ?? [] as $name => $val) {
            if (null !== $val) {
                $own[] = strtolower((string)$name);
            }
        }
        return $own;
    }

    // The lower-case names of the headers the schemes send a credential in.
    /**
     * @param array<array<string, mixed>> $schemes
     * @return list<string>
     */
    public static function schemeHeaders(ProjectNameContext $ctx, array $schemes, bool $lone): array
    {
        $asked = $lone ? ProjectNameOption::option($ctx, ProjectNameOption::entry('auth.name')) : null;
        $names = [];
        foreach ($schemes as $scheme) {
            if ('hmac' === ($scheme['kind'] ?? null)) {
                $names[] = $scheme['hmac']['header'] ?? null;
            } elseif ('header' === ($scheme['auth']['in'] ?? 'header')) {
                array_push($names, $scheme['auth']['name'] ?? null, $asked);
            }
        }
        $names = array_filter($names, fn (mixed $name): bool => is_string($name) && '' !== $name);
        return array_map('strtolower', array_values($names));
    }

    // Beside a credential of the client's, a caller's header under a scheme's
    // name stays only where the call passes it or its scheme lacks a credential.
    /**
     * @param array<string, mixed> $headers
     * @param array<string> $own
     * @param array<array<string, mixed>> $lacking
     */
    public static function dropCallerHeaders(ProjectNameContext $ctx, array &$headers, array $own,
        array $lacking): void
    {
        $lone = 1 === count(self::setSchemes(ProjectNameOption::declaredSet($ctx)));
        self::dropHeaders($headers,
            array_diff(self::setHeaders($ctx), $own, self::schemeHeaders($ctx, $lacking, $lone)));
    }

    // The lower-case names the API's first set and the client's set send under.
    /** @return list<string> */
    public static function setHeaders(ProjectNameContext $ctx): array
    {
        $schemes = self::setSchemes(ProjectNameOption::declaredSet($ctx));
        return array_merge(
            self::schemeHeaders($ctx, self::setSchemes($ctx->config['sets'][0] ?? null), false),
            self::schemeHeaders($ctx, $schemes, 1 === count($schemes)));
    }

    // A redirect to another origin drops only the headers the registry knows.
    public static function registerHeaders(ProjectNameContext $ctx): void
    {
        $names = self::setHeaders($ctx);
        $sets = $ctx->config['sets'] ?? null;
        foreach (is_array($sets) ? $sets : [] as $set) {
            array_push($names, ...self::schemeHeaders($ctx, self::setSchemes($set), false));
        }
        foreach ($ctx->spec->headers ?? [] as $name => $val) {
            if (null !== $val && in_array(strtolower((string)$name), $names, true)) {
                ($ctx->utility->clean_add)($ctx, \Voxgig\Struct\Struct::stringify($val));
            }
        }
    }

    /** @return list<array<string, mixed>> */
    public static function setSchemes(mixed $set): array
    {
        $schemes = is_array($set) ? ($set['scheme'] ?? null) : null;
        return is_array($schemes) ? array_values(array_filter($schemes, 'is_array')) : [];
    }
}
