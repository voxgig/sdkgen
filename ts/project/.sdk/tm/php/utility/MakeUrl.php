<?php
declare(strict_types=1);

// ProjectName SDK utility: make_url

require_once __DIR__ . '/Param.php';

class ProjectNameMakeUrl
{
    /**
     * @param ProjectNameContext $ctx
     * @return array{0: string, 1: ?ProjectNameError}
     */
    public static function call(ProjectNameContext $ctx): array
    {
        $spec = $ctx->spec;
        $result = $ctx->result;

        if (!$spec) {
            return ['', $ctx->make_error('url_no_spec', 'Expected context spec property to be defined.')];
        }
        if (!$result) {
            return ['', $ctx->make_error('url_no_result', 'Expected context result property to be defined.')];
        }

        // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
        $path = is_string($spec->path) ? $spec->path : '';
        [$route] = self::partUrl($path);
        $tail = substr($path, strlen($route));
        $url = \Voxgig\Struct\Struct::join([$spec->base, $spec->prefix, $route, $spec->suffix], '/', true);
        if ($spec->followed ?? false) {
            $url = $spec->base . '/' . preg_replace('' === $spec->base ? '~^/+~' : '~^/~', '', $route);
        }
        $handled = ProjectNameParam::throughHandle($ctx);
        $resmatch = $handled ? $ctx->match ?? [] : [];

        // Sent with the request, never recorded as the entity's match.
        $authquery = $spec->authquery ?? [];

        // A route ending in a slash keeps it, as defined or as passed to direct(), for
        // Django, and a host with no path takes /, or luasocket reads a query as the host.
        // A followed link keeps its own ending, whatever the route's.
        $orig = $ctx->point && !($spec->followed ?? false)
            ? \Voxgig\Struct\Struct::getprop($ctx->point, 'orig') : null;
        $slashed = (is_string($orig) && str_ends_with(self::partUrl($orig)[0], '/')) || str_ends_with($route, '/');
        if ($slashed && '' === $spec->suffix && !str_ends_with($url, '/')) {
            $url .= '/';
        }
        $authority = strpos($url, '://');
        if (is_int($authority) && 0 < $authority && false === strpbrk(substr($url, $authority + 3), '/?#')) {
            $url .= '/';
        }

        $param_items = \Voxgig\Struct\Struct::items($spec->params);
        if ($param_items) {
            foreach ($param_items as $item) {
                $key = $item[0];
                $val = $item[1];
                if ($val !== null && is_string($key)) {
                    $placeholder = '{' . $key . '}';
                    $val_str = self::text($val);
                    // A whole . or .. is a dot segment, which moves the request to another route.
                    if ('.' === $val_str || '..' === $val_str) {
                        return ['', $ctx->make_error('url_param_invalid',
                            'URL path parameter ' . $key . ' cannot be "' . $val_str . '".')];
                    }
                    $encoded = \Voxgig\Struct\Struct::escurl($val_str);
                    $url = str_replace($placeholder, $encoded, $url);
                    $tail = str_replace($placeholder, $encoded, $tail);
                    $resmatch[$key] = $val;
                }
            }
        }

        // A placeholder left in the route would send the request to the wrong
        // route. The base's own placeholders are server variables, resolved
        // with the options.
        $base = is_string($spec->base) ? rtrim($spec->base, '/') : '';
        $filled = (str_starts_with($url, $base) ? substr($url, strlen($base)) : $url) . $tail;
        if (preg_match_all('/\{[^{}\/]+\}/', $filled, $unfilled) > 0) {
            return ['', $ctx->make_error('url_param_missing',
                'URL path has no value for ' . implode(', ', $unfilled[0]) . '.')];
        }

        // Append query string from spec.query.
        [, $own, $fragment] = self::partUrl($tail);
        $url .= $own;
        $qsep = '' === $own ? '?' : (in_array($own[-1], ['?', '&'], true) ? '' : '&');
        $query_items = \Voxgig\Struct\Struct::items($spec->query ?? null);
        if ($query_items) {
            foreach ($query_items as $item) {
                $key = $item[0];
                $val = $item[1];
                if ($val !== null && is_string($key)) {
                    foreach (self::query_pairs($ctx, $key, $val) as $pair) {
                        $url .= $qsep . $pair;
                        $qsep = '&';
                    }
                    if (!$handled && !in_array($key, $authquery, true)) {
                        $resmatch[$key] = $val;
                    }
                }
            }
        }

        $result->resmatch = $resmatch;
        return [$url . $fragment, null];
    }

    /**
     * A URL's or a path's route, its query with the ?, and its fragment with the #.
     *
     * @return array{string, string, string}
     */
    public static function partUrl(string $url): array
    {
        $route = strcspn($url, '?#');
        $query = strcspn($url, '#', $route);
        return [substr($url, 0, $route), substr($url, $route, $query), substr($url, $route + $query)];
    }

    private const QUERY_DELIMITER = [
        'spaceDelimited' => '%20', 'pipeDelimited' => '%7C', 'tabDelimited' => '%09',
    ];

    // A value as its text in a URL. PHP's own text for a boolean is 1 or nothing.
    private static function text(mixed $val): string
    {
        return is_bool($val) ? ($val ? 'true' : 'false')
            : (is_scalar($val) ? (string)$val : \Voxgig\Struct\Struct::stringify($val));
    }

    private static function esc(mixed $val): string
    {
        return \Voxgig\Struct\Struct::escurl(self::text($val));
    }

    /**
     * A query value as its parameter's style and explode send it, where
     * OpenAPI's default is form and exploded. An empty list or map sends nothing.
     *
     * @return list<string>
     */
    private static function query_pairs(ProjectNameContext $ctx, string $key, mixed $val): array
    {
        $islist = \Voxgig\Struct\Struct::islist($val);
        $ismap = \Voxgig\Struct\Struct::ismap($val);
        if (!$islist && !$ismap) {
            return [self::esc($key) . '=' . self::esc($val)];
        }
        $arg = null;
        $ql = $ctx->point ? \Voxgig\Struct\Struct::getpath($ctx->point, 'args.query') : null;
        foreach (['orig', 'name'] as $field) {
            foreach (is_array($ql) ? $ql : [] as $qd) {
                if (null === $arg && $key === \Voxgig\Struct\Struct::getprop($qd, $field)) {
                    $arg = $qd;
                }
            }
        }
        $style = \Voxgig\Struct\Struct::getprop($arg, 'style');
        $style = is_string($style) ? $style : 'form';
        $explode = \Voxgig\Struct\Struct::getprop($arg, 'explode');
        $explode = is_bool($explode) ? $explode : 'form' === $style;
        $pairs = [];
        $parts = [];
        foreach (\Voxgig\Struct\Struct::items($val) as [$k, $v]) {
            if ($ismap && 'deepObject' === $style) {
                $pairs[] = self::esc($key . '[' . $k . ']') . '=' . self::esc($v);
            } elseif ($explode) {
                $pairs[] = self::esc($islist ? $key : $k) . '=' . self::esc($v);
            } elseif ($islist) {
                $parts[] = self::esc($v);
            } else {
                $parts[] = self::esc($k);
                $parts[] = self::esc($v);
            }
        }
        if ([] !== $parts) {
            $pairs[] = self::esc($key) . '=' . implode(self::QUERY_DELIMITER[$style] ?? ',', $parts);
        }
        return $pairs;
    }
}
