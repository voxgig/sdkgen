<?php
declare(strict_types=1);

// ProjectName SDK utility: origin

require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/Plain.php';
require_once __DIR__ . '/Fetcher.php';

final class ProjectNameBareRecord
{
    /**
     * @param array<string, string> $headers
     */
    public function __construct(
        public readonly string $url,
        public readonly string $method,
        public readonly array $headers,
    ) {
    }
}

class ProjectNameOrigin
{
    private const DEFAULT_PORT = ['http' => 80, 'https' => 443];

    private const SERVER_VARIABLE = '/\{([^{}]+)\}/';
    // A variable that opens the URL stands for its origin, as apidef reads it.
    private const ORIGIN_VARIABLE = '~^\{[^{}]+\}($|[/?#])~';

    // Scheme, host and port, a scheme's own port left out; empty for text that
    // names no host.
    /**
     * @param mixed $url
     * @return string
     */
    public static function originOf(mixed $url): string
    {
        if (!is_string($url)) {
            return '';
        }
        $p = parse_url($url);
        if (!is_array($p) || '' === ($p['scheme'] ?? '') || '' === ($p['host'] ?? '')) {
            return '';
        }
        $scheme = strtolower($p['scheme']);
        $port = $p['port'] ?? null;
        $shown = null === $port || $port === (self::DEFAULT_PORT[$scheme] ?? null) ? '' : ':' . $port;
        return $scheme . '://' . strtolower($p['host']) . $shown;
    }

    // The origins a link declares for itself; the model's bn.link.origins.
    /**
     * @param mixed $link
     * @return array<mixed>
     */
    public static function linkOrigins(mixed $link = null): array
    {
        $origins = is_array($link) ? ($link['origins'] ?? null) : null;
        return is_array($origins) ? array_values($origins) : [];
    }

    private static function text(mixed $value): string
    {
        return is_string($value) ? $value : '';
    }

    private static function own(mixed $map, string $name): string
    {
        if (is_array($map)) {
            return array_key_exists($name, $map) ? self::text($map[$name]) : '';
        }
        return is_object($map) && property_exists($map, $name) ? self::text($map->$name) : '';
    }

    // A point's server as the client reaches it: each variable at the caller's
    // value by its name, else its default, else, in test mode, a stand-in.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $server
     * @return array{url: string, missing: list<string>}
     */
    public static function serverUrl(?ProjectNameContext $ctx, mixed $server): array
    {
        $given = \Voxgig\Struct\Struct::getprop(
            ProjectNameOption::option($ctx, ProjectNameOption::derived('server')), 'variable');
        $testmode = true === ProjectNameOption::option($ctx, ProjectNameOption::derived('testmode'));
        $variables = \Voxgig\Struct\Struct::getprop($server, 'variables');
        $missing = [];
        $declared = self::text(\Voxgig\Struct\Struct::getprop($server, 'template'));
        $declared = '' !== $declared ? $declared : self::text(\Voxgig\Struct\Struct::getprop($server, 'url'));
        $url = (string)preg_replace_callback(self::SERVER_VARIABLE,
            function (array $m) use ($given, $variables, $testmode, &$missing): string {
                $value = self::own($given, $m[1]);
                $value = '' !== $value ? $value : self::own($variables, $m[1]);
                if ('' !== $value) {
                    return $value;
                }
                if ($testmode) {
                    return 'test-' . $m[1];
                }
                $missing[] = $m[1];
                return $m[0];
            }, $declared);
        if ([] !== $missing) {
            return ['url' => $url, 'missing' => $missing];
        }
        if (1 === preg_match(self::ORIGIN_VARIABLE, $declared)
            && 1 !== preg_match('~^([a-z][a-z0-9+.-]*:)?//~i', $url) && !str_starts_with($url, '/')) {
            $url = 'https://' . $url;
        }
        $base = self::text(ProjectNameOption::option($ctx, ProjectNameOption::entry('base')));
        if ('' !== $url && 1 !== preg_match('/^[a-z][a-z0-9+.-]*:/i', $url) && '' !== $base) {
            $url = ProjectNameFetcher::resolveLocation($base, $url) ?? $url;
        }
        return ['url' => $url, 'missing' => $missing];
    }

    // The API's origins: the client's base, a server the point declares, an
    // origin the link declares, and, without a base, a direct() call's URL. A
    // server with a variable left names none.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $url
     * @param mixed $link
     * @return bool
     */
    public static function apiOrigin(?ProjectNameContext $ctx, mixed $url, mixed $link = null): bool
    {
        $origin = self::originOf($url);
        // A transport called without a client's context knows none.
        if ('' === $origin || null === $ctx) {
            return false;
        }
        $base = ProjectNameOption::option($ctx, ProjectNameOption::entry('base'));
        $declared = [$base];
        $servers = \Voxgig\Struct\Struct::getprop($ctx->point, 'servers');
        foreach (is_array($servers) ? $servers : [] as $server) {
            $filled = self::serverUrl($ctx, $server);
            if ([] === $filled['missing']) {
                $declared[] = $filled['url'];
            }
        }
        $declared = array_merge($declared, self::linkOrigins($link));
        if ('' === self::text($base)) {
            $declared[] = $ctx->out['direct']['path'] ?? null;
        }
        foreach ($declared as $one) {
            if (is_string($one) && 1 !== preg_match('/[{}]/', $one) && $origin === self::originOf($one)) {
                return true;
            }
        }
        return false;
    }

    // A bare request's `bare` key holds its URL, method and headers as built,
    // and bareRequest records the same on its call, so a wrapper that rebuilds
    // the definition does not lose it. No wrapper signs it or adds to it, and it
    // is refused unless all three still read as built.
    /**
     * @param string $url
     * @param array<string, mixed> $fetchdef
     * @return array<string, mixed>
     */
    public static function markBare(string $url, array $fetchdef): array
    {
        $fetchdef['bare'] = new ProjectNameBareRecord($url, self::methodOf($fetchdef),
            self::headerRecord($fetchdef['headers'] ?? null) ?? []);
        return $fetchdef;
    }

    /**
     * @param mixed $fetchdef
     * @return bool
     */
    public static function isBare(mixed $fetchdef): bool
    {
        return is_array($fetchdef) && ($fetchdef['bare'] ?? null) instanceof ProjectNameBareRecord;
    }

    // The link whose URL a transfer is at: its definition's, else its call's.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $fetchdef
     * @return mixed
     */
    public static function linkOf(?ProjectNameContext $ctx, mixed $fetchdef = null): mixed
    {
        $marked = is_array($fetchdef) ? ($fetchdef['transfer'] ?? null) : null;
        return ($marked ?? ProjectNameTransfer::callTransfer($ctx))['link'] ?? null;
    }

    // The client's own tls trust judges the API's origins, and where a request
    // that is not bare began, as its credentials went there.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $url
     * @param mixed $first
     * @param mixed $fetchdef
     * @return bool
     */
    public static function trustHolds(?ProjectNameContext $ctx, mixed $url, mixed $first, mixed $fetchdef): bool
    {
        return (!self::isBare($fetchdef) && self::originOf($first) === self::originOf($url))
            || self::apiOrigin($ctx, $url, self::linkOf($ctx, $fetchdef));
    }

    // The record of a bare request: its definition's, else its call's latest for
    // the URL, an ended one too: an attempt given up on can still come. One to
    // neither such a URL nor one of the API's origins is bare with its URL changed.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $url
     * @param mixed $fetchdef
     * @return ?ProjectNameBareRecord
     */
    public static function bareOf(?ProjectNameContext $ctx, mixed $url, mixed $fetchdef): ?ProjectNameBareRecord
    {
        if (self::isBare($fetchdef)) {
            return $fetchdef['bare'];
        }
        $live = $ctx?->out['bare'] ?? [];
        $calls = array_reverse([...($ctx?->out['bared'] ?? []), ...$live]);
        foreach ($calls as $record) {
            if ($url === $record->url) {
                return $record;
            }
        }
        $ours = [] === $calls || self::apiOrigin($ctx, $url, self::linkOf($ctx, $fetchdef)) ||
            ([] === $live && '' === self::originOf($url));
        return $ours ? null : $calls[0];
    }

    private static function methodOf(array $fetchdef): string
    {
        $method = $fetchdef['method'] ?? null;
        return strtoupper(is_string($method) && '' !== $method ? $method : 'GET');
    }

    // The transport sends the text of each value that is not null under its
    // name as given, so a name spelled twice is read joined, in the order the
    // headers give them.
    private static function headerRecord(mixed $headers): ?array
    {
        if (null === $headers) {
            return [];
        }
        if (!is_array($headers) && !is_object($headers)) {
            return null;
        }
        $out = [];
        try {
            foreach ($headers as $name => $value) {
                if (null === $value) {
                    continue;
                }
                if (!is_string($name) && !is_int($name)) {
                    return null;
                }
                $value = ProjectNamePlain::headerText($name, $value);
                $name = strtolower((string)$name);
                $out[$name] = array_key_exists($name, $out) ? $out[$name] . ', ' . $value : $value;
            }
        } catch (\Throwable $_e) {
            return null;
        }
        return $out;
    }

    /**
     * @param ProjectNameContext $ctx
     * @param string $url
     * @param array<string, mixed> $fetchdef
     * @param ProjectNameBareRecord $built
     * @return ?ProjectNameError
     */
    public static function bareRefusal(ProjectNameContext $ctx, string $url, array $fetchdef,
        ProjectNameBareRecord $built): ?ProjectNameError
    {
        $changed = $url !== $built->url ? 'URL' : (self::methodOf($fetchdef) !== $built->method ? 'method' : null);
        if (null !== $changed) {
            return $ctx->make_error('binary_link_refused',
                'a request to another origin had its ' . $changed . ' changed after it was built');
        }
        $now = self::headerRecord($fetchdef['headers'] ?? null);
        if (null === $now) {
            return $ctx->make_error('binary_link_refused',
                'a request to another origin carries headers that cannot be read');
        }
        $names = [];
        foreach (array_unique(array_merge(array_keys($built->headers), array_keys($now))) as $name) {
            if (($built->headers[$name] ?? null) !== ($now[$name] ?? null)) {
                $names[] = (string)$name;
            }
        }
        if ([] === $names) {
            return null;
        }
        sort($names, SORT_STRING);
        return $ctx->make_error('binary_link_refused',
            'a request to another origin had its headers changed after it was built: ' . implode(', ', $names));
    }

    // A bare request as sent, with its own headers and none of the platform's
    // credentials, else refused; any other request as it is.
    /**
     * @param ProjectNameContext $ctx
     * @param string $url
     * @param array<string, mixed> $fetchdef
     * @return array{0: ?array<string, mixed>, 1: ?ProjectNameError}
     */
    public static function bareChecked(ProjectNameContext $ctx, string $url, array $fetchdef): array
    {
        $bare = self::bareOf($ctx, $url, $fetchdef);
        if (null === $bare) {
            return [$fetchdef, null];
        }
        $refused = self::bareRefusal($ctx, $url, $fetchdef, $bare);
        if (null !== $refused) {
            return [null, $refused];
        }
        return [array_merge($fetchdef, ['headers' => $bare->headers, 'credentials' => 'omit', 'bare' => $bare]),
            null];
    }

    // The check in front of the transport the client installed: its own, the
    // test feature's mock or a caller's fetcher.
    /**
     * @param callable $inner
     * @return \Closure
     */
    public static function bareGuard(callable $inner): \Closure
    {
        return function (ProjectNameContext $ctx, string $url, array $fetchdef) use ($inner): array {
            [$checked, $refused] = self::bareChecked($ctx, $url, $fetchdef);
            if (null === $checked) {
                return [null, $refused];
            }
            return $inner($ctx, $url, $checked);
        };
    }
}
