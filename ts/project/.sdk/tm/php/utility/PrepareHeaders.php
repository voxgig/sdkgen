<?php
declare(strict_types=1);

// ProjectName SDK utility: prepare_headers

require_once __DIR__ . '/Param.php';
require_once __DIR__ . '/Media.php';
require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/Clean.php';
require_once __DIR__ . '/MakeUrl.php';
require_once __DIR__ . '/Plain.php';

class ProjectNamePrepareHeaders
{
    /**
     * @param ProjectNameContext $ctx
     * @return array<string, mixed>
     */
    public static function call(ProjectNameContext $ctx): array
    {
        $out = ProjectNamePlain::headerMap(ProjectNameOption::option($ctx, ProjectNameOption::entry('headers'))) ?? [];
        // A call's own headers replace the client's of the same name, whatever its case.
        $call = ProjectNamePlain::headerMap($ctx->ctrl->headers ?? null);
        if (null !== $call) {
            $ctx->ctrl->headers = $call;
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
        foreach (self::carriedArgs($ctx, 'header') as [, $orig, $val]) {
            $wire = strtolower($orig);
            self::dropHeaders($out, [$wire]);
            $out[$wire] = ProjectNamePlain::headerText($wire, $val);
        }
        // A cookie argument travels in the cookie header, form serialized and
        // percent-encoded, replacing a same-named cookie the caller's headers send.
        $names = [];
        $pairs = [];
        foreach (self::carriedArgs($ctx, 'cookie') as [, $orig, $val]) {
            array_push($names, ...(ProjectNamePlain::isNode($val) && !\Voxgig\Struct\Struct::islist($val)
                ? array_map(fn($key) => \Voxgig\Struct\Struct::escurl((string) $key),
                    \Voxgig\Struct\Struct::keysof($val))
                : [$orig]));
            $pairs[] = self::cookiePair($orig, $val);
        }
        if ([] !== $names) {
            self::setCookies($out, array_merge(self::sentCookies($out, $names), array_filter($pairs, 'strlen')));
        }
        // One cookie header goes out, however often the caller spells its name.
        if (1 < count(array_filter(array_keys($out), fn ($key): bool => 'cookie' === strtolower((string)$key)))) {
            self::setCookies($out, self::sentCookies($out, []));
        }
        return $out;
    }

    // The arguments a call gives in its headers or cookies, each with its wire
    // name. One that the entity's match holds gives way to the call's own headers.
    /** @return list<array{0: string, 1: string, 2: mixed}> */
    public static function carriedArgs(ProjectNameContext $ctx, string $kind): array
    {
        $headers = $ctx->ctrl->headers ?? [];
        $own = array_merge(self::cookieNames(self::sentCookies($headers, [])),
            array_map(fn ($name) => self::placed('header', $name), array_keys($headers)));
        $out = [];
        foreach (ProjectNameParam::callArgs($ctx, $kind) as [$name, $wire, $val, $held]) {
            if (null !== $val && !($held && in_array(self::placed($kind, $wire), $own, true))) {
                $out[] = [$name, $wire, $val];
            }
        }
        return $out;
    }

    // The form style of a cookie parameter: a list repeats the name, a map
    // sends its own keys, and every value is percent-encoded.
    private static function cookiePair(string $wire, mixed $val): string
    {
        $esc = fn($v) => \Voxgig\Struct\Struct::escurl(null === $v ? 'null' : ProjectNamePlain::wireText($v));
        if (!ProjectNamePlain::isNode($val)) {
            $pairs = [$wire . '=' . $esc($val)];
        } elseif (\Voxgig\Struct\Struct::islist($val)) {
            $pairs = array_map(fn($item) => $wire . '=' . $esc($item), $val);
        } else {
            $pairs = array_map(
                fn($key) => \Voxgig\Struct\Struct::escurl((string) $key) . '='
                    . $esc(\Voxgig\Struct\Struct::getprop($val, $key)),
                \Voxgig\Struct\Struct::keysof($val)
            );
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

    // The cookies these headers send, however the header is spelled, less the named ones.
    /**
     * @param array<string, mixed> $headers
     * @param array<string> $names
     * @return list<string>
     */
    public static function sentCookies(array $headers, array $names): array
    {
        $cookies = [];
        foreach ($headers as $key => $val) {
            if (is_string($val) && 'cookie' === strtolower((string)$key)) {
                array_push($cookies, ...self::cookieKeep($val, $names));
            }
        }
        return $cookies;
    }

    /**
     * @param array<string, mixed> $headers
     * @param array<string> $cookies
     */
    public static function setCookies(array &$headers, array $cookies): void
    {
        self::dropHeaders($headers, ['cookie']);
        if ([] !== $cookies) {
            $headers['cookie'] = implode('; ', $cookies);
        }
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
            $ctrl = ['headers' => $own + $headers] + $ctrl;
        }
        return $ctrl;
    }

    // A name after the place it is sent in. A header's has no case; a cookie's
    // and a query parameter's have one.
    public static function placed(string $where, int|string $name): string
    {
        return $where . ':' . ('header' === $where ? strtolower((string)$name) : $name);
    }

    /** @return array{0: string, 1: string} */
    private static function parted(string $pair): array
    {
        $parts = explode('=', $pair, 2);
        return [trim($parts[0]), trim($parts[1] ?? '')];
    }

    /** @return list<array{0: string, 1: string}> */
    private static function pathQuery(mixed $path): array
    {
        $query = is_string($path) ? substr(ProjectNameMakeUrl::partUrl($path)[1], 1) : '';
        $pairs = [];
        foreach (array_filter(explode('&', $query), 'strlen') as $pair) {
            [$name, $value] = self::parted($pair);
            $pairs[] = [rawurldecode($name), $value];
        }
        return $pairs;
    }

    /**
     * @param array<string> $cookies
     * @return list<string>
     */
    public static function cookieNames(array $cookies): array
    {
        return array_map(fn (string $cookie): string => self::placed('cookie', self::parted($cookie)[0]),
            array_values($cookies));
    }

    /**
     * @param array<string, mixed> $headers
     * @param array<string, mixed> $query
     * @return list<string>
     */
    public static function namesIn(array $headers, array $query, mixed $path): array
    {
        $names = self::cookieNames(self::sentCookies($headers, []));
        foreach (['header' => $headers, 'query' => $query] as $where => $bag) {
            foreach ($bag as $name => $val) {
                if (null !== $val) {
                    $names[] = self::placed($where, $name);
                }
            }
        }
        foreach (self::pathQuery($path) as [$name]) {
            $names[] = self::placed('query', $name);
        }
        return $names;
    }

    // The names a call passes itself: in its headers, its declared header and
    // cookie arguments, the query of a direct call or of the path, and the headers
    // that its link states. A query argument gives way to the client's credential:
    // the types name it, so a call may pass a placeholder there.
    /** @return list<string> */
    public static function ownNames(ProjectNameContext $ctx): array
    {
        $own = [];
        foreach (['header', 'cookie'] as $where) {
            foreach (self::carriedArgs($ctx, $where) as [, $wire, $val]) {
                array_push($own, ...('cookie' === $where
                    ? self::cookieNames(self::cookieKeep(self::cookiePair($wire, $val), []))
                    : [self::placed($where, $wire)]));
            }
        }
        $direct = $ctx->out['direct'] ?? [];
        $query = $direct['query'] ?? null;
        $stated = $direct['headers'] ?? null;
        return array_merge($own, self::namesIn($ctx->ctrl->headers ?? [], is_array($query) ? $query : [],
            $direct['path'] ?? $ctx->point['orig'] ?? null),
            self::namesIn(is_array($stated) ? $stated : [], [], null));
    }

    /** @return list<string> */
    public static function sentNames(ProjectNameContext $ctx): array
    {
        $spec = $ctx->spec;
        return self::namesIn($spec->headers, $spec->query, $spec->path);
    }

    /**
     * @param array<array<string, mixed>> $schemes
     * @return list<string>
     */
    public static function schemeNames(ProjectNameContext $ctx, array $schemes, bool $lone): array
    {
        $asked = $lone ? ProjectNameOption::option($ctx, ProjectNameOption::entry('auth.name')) : null;
        $names = [];
        foreach ($schemes as $scheme) {
            $signs = 'hmac' === ($scheme['kind'] ?? null);
            $where = $signs ? 'header' : $scheme['auth']['in'] ?? 'header';
            foreach ($signs ? [$scheme['hmac']['header'] ?? null] : [$scheme['auth']['name'] ?? null, $asked] as $name) {
                if (is_string($name) && '' !== $name) {
                    $names[] = self::placed($where, $name);
                }
            }
        }
        return $names;
    }

    // The names these sets and the client's own send a credential under.
    /**
     * @param array<mixed> $sets
     * @return list<string>
     */
    public static function credentialNames(ProjectNameContext $ctx, array $sets): array
    {
        $schemes = self::setSchemes(ProjectNameOption::declaredSet($ctx));
        $names = self::schemeNames($ctx, $schemes, 1 === count($schemes));
        foreach ($sets as $set) {
            array_push($names, ...self::schemeNames($ctx, self::setSchemes($set), false));
        }
        return $names;
    }

    // Takes these names out of the headers, and returns those of query parameters.
    /**
     * @param array<string, mixed> $headers
     * @param array<string> $names
     * @return list<string>
     */
    public static function takeOut(array &$headers, array $names): array
    {
        $out = ['header' => [], 'cookie' => [], 'query' => []];
        foreach ($names as $name) {
            [$where, $bare] = explode(':', $name, 2);
            $out[$where][] = $bare;
        }
        self::dropHeaders($headers, $out['header']);
        $cookies = self::sentCookies($headers, $out['cookie']);
        if (count($cookies) < count(self::sentCookies($headers, []))) {
            self::setCookies($headers, $cookies);
        }
        return $out['query'];
    }

    // Beside a credential of the client's, what the caller set under a scheme's
    // name stays only where the call passes it or its scheme lacks a credential.
    /**
     * @param array<string, mixed> $headers
     * @param array<string> $own
     * @param array<array<string, mixed>> $lacking
     * @return list<string> the query parameters that go
     */
    public static function dropCaller(ProjectNameContext $ctx, array &$headers, array $own, array $lacking): array
    {
        $lone = 1 === count(self::setSchemes(ProjectNameOption::declaredSet($ctx)));
        return self::takeOut($headers, array_diff(
            self::credentialNames($ctx, array_slice(self::configSets($ctx), 0, 1)),
            $own, self::schemeNames($ctx, $lacking, $lone)));
    }

    /** @param list<string> $names */
    private static function registerNamed(
        ProjectNameContext $ctx, array $names, string $where, int|string $name, mixed ...$values): void
    {
        foreach (in_array(self::placed($where, $name), $names, true) ? $values : [] as $val) {
            if (null !== $val) {
                ($ctx->utility->clean_add)($ctx, ProjectNamePlain::wireText($val));
            }
        }
    }

    // A value the caller sends under a scheme's name is a credential: a redirect
    // to another origin and a cleaned copy drop only what the registry knows. A
    // parameter the call does not pass itself may yet give way to what the
    // secrets feature resolves, so that feature registers those it leaves.
    /** @param list<string> $own */
    public static function registerCaller(ProjectNameContext $ctx, array $own): void
    {
        $names = self::credentialNames($ctx, self::configSets($ctx));
        $spec = $ctx->spec;
        foreach ($spec->headers as $name => $val) {
            self::registerNamed($ctx, $names, 'header', $name, $val);
        }
        foreach (self::sentCookies($spec->headers, []) as $cookie) {
            [$name, $value] = self::parted($cookie);
            self::registerNamed($ctx, $names, 'cookie', $name, $value, rawurldecode($value));
        }
        $resolves = true === ProjectNameOption::featureOption($ctx, 'secrets', 'active');
        foreach ($spec->query as $name => $val) {
            if (!$resolves || in_array(self::placed('query', $name), $own, true)) {
                self::registerNamed($ctx, $names, 'query', $name, $val);
            }
        }
        self::registerQuery($ctx, $spec->path, $spec->params);
    }

    // Registers what the query of a URL or a path carries under a scheme's name.
    /** @param array<mixed> $params */
    public static function registerQuery(ProjectNameContext $ctx, string $url, array $params = []): void
    {
        $names = self::credentialNames($ctx, self::configSets($ctx));
        foreach (self::pathQuery($url) as [$name, $value]) {
            if (1 === preg_match('/^\{(.*)\}$/', $value, $param)) {
                self::registerNamed($ctx, $names, 'query', $name, $params[$param[1]] ?? null);
            } else {
                self::registerNamed($ctx, $names, 'query', $name, $value, rawurldecode($value));
            }
        }
    }

    /** @return array<mixed> */
    public static function configSets(ProjectNameContext $ctx): array
    {
        $sets = $ctx->config['sets'] ?? null;
        return is_array($sets) ? $sets : [];
    }

    /** @return list<array<string, mixed>> */
    public static function setSchemes(mixed $set): array
    {
        $schemes = is_array($set) ? ($set['scheme'] ?? null) : null;
        return is_array($schemes) ? array_values(array_filter($schemes, 'is_array')) : [];
    }
}
