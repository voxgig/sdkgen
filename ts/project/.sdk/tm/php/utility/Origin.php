<?php
declare(strict_types=1);

// ProjectName SDK utility: origin

require_once __DIR__ . '/Option.php';

class ProjectNameOrigin
{
    // Scheme, host and port; a URL that names no port is on its scheme's own.
    /**
     * @param string $url
     * @return string
     */
    public static function originOf(string $url): string
    {
        $p = parse_url(strtolower($url));
        $scheme = $p['scheme'] ?? '';
        return $scheme . '://' . ($p['host'] ?? '') . ':' . ($p['port'] ?? ('https' === $scheme ? 443 : 80));
    }

    // An absolute http or https URL's origin; null for any other text.
    private static function urlOrigin(mixed $url): ?string
    {
        if (!is_string($url)) {
            return null;
        }
        $p = parse_url($url);
        if (!is_array($p) || !in_array(strtolower($p['scheme'] ?? ''), ['http', 'https'], true)
            || '' === ($p['host'] ?? '')) {
            return null;
        }
        return self::originOf($url);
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

    // The API's origins: the client's base, a server the context's point
    // declares, and an origin the link declares, compared by exact origin. A URL
    // that does not parse, and a server still naming a variable, name none.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $url
     * @param mixed $link
     * @return bool
     */
    public static function apiOrigin(?ProjectNameContext $ctx, mixed $url, mixed $link = null): bool
    {
        $origin = self::urlOrigin($url);
        if (null === $origin) {
            return false;
        }
        $declared = [ProjectNameOption::option($ctx, ProjectNameOption::entry('base'))];
        $servers = $ctx?->point['servers'] ?? null;
        foreach (is_array($servers) ? $servers : [] as $server) {
            $declared[] = is_array($server) ? ($server['url'] ?? null) : null;
        }
        foreach (array_merge($declared, self::linkOrigins($link)) as $one) {
            if (is_string($one) && 1 !== preg_match('/[{}]/', $one) && $origin === self::urlOrigin($one)) {
                return true;
            }
        }
        return false;
    }

    // A bare request is a fetch definition whose `bare` key holds its headers as
    // the transport sends them. No wrapper adds to it, signs it or answers its
    // refusal with a credential; the base transport refuses it unless its
    // headers still read the same, and sends that record.
    /**
     * @param array<string, mixed> $fetchdef
     * @return array<string, mixed>
     */
    public static function markBare(array $fetchdef): array
    {
        $fetchdef['bare'] = self::headerRecord($fetchdef['headers'] ?? null) ?? [];
        return $fetchdef;
    }

    /**
     * @param mixed $fetchdef
     * @return bool
     */
    public static function isBare(mixed $fetchdef): bool
    {
        return is_array($fetchdef) && is_array($fetchdef['bare'] ?? null);
    }

    // The transport sends each string value under its name as given, so a
    // name spelled twice is read joined, in the order the headers give them.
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
                if (!is_string($value)) {
                    continue;
                }
                if (!is_string($name) && !is_int($name)) {
                    return null;
                }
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
     * @param array<string, mixed> $fetchdef
     * @return ?ProjectNameError
     */
    public static function bareRefusal(ProjectNameContext $ctx, array $fetchdef): ?ProjectNameError
    {
        $built = $fetchdef['bare'];
        $now = self::headerRecord($fetchdef['headers'] ?? null);
        if (null === $now) {
            return $ctx->make_error('binary_link_refused',
                'a request to another origin carries headers that cannot be read');
        }
        $names = [];
        foreach (array_unique(array_merge(array_keys($built), array_keys($now))) as $name) {
            if (($built[$name] ?? null) !== ($now[$name] ?? null)) {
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
}
