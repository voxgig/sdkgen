<?php
declare(strict_types=1);

// ProjectName SDK paging feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/Origin.php';

// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals — a `Link:
// rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case
// forms too) — and records them on `$ctx->result->paging` and `ctrl->paging`. A per-call `ctrl->paging` (page or
// cursor) takes priority over the stamped defaults; parameter names and
// page size are configurable; `startPage` defaults to 1. Mirrors
// ts/src/feature/paging/PagingFeature.ts.
class ProjectNamePagingFeature extends ProjectNameBaseFeature
{
    private mixed $client;
    private ?array $options;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'paging';
        $this->active = true;
        $this->client = null;
        $this->options = null;
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;
    }

    public function PreRequest(ProjectNameContext $ctx): void
    {
        if (!$this->active || !$this->_is_list($ctx)) {
            return;
        }
        $spec = $ctx->spec;
        if ($spec === null) {
            return;
        }

        $page_param = $this->options['pageParam'] ?? 'page';
        $limit_param = $this->options['limitParam'] ?? 'limit';
        $cursor_param = $this->options['cursorParam'] ?? 'cursor';

        // A per-call cursor/page from ctrl takes priority (used by
        // auto-iteration). ctrl->paging is an optional extension property.
        $paging = $ctx->ctrl->paging ?? null;
        if (!is_array($paging)) {
            $paging = [];
        }

        // GraphQL paginates through operation VARIABLES, not the query
        // string. This hook runs after makeSpec, so spec->body already holds
        // the { query, variables } envelope, and before makeFetchDef
        // serialises it.
        if ('graphql' === \Voxgig\Struct\Struct::getprop($ctx->point, 'kind')) {
            $this->_graphql_pre_request($ctx, $paging);
            return;
        }

        if (($paging['cursor'] ?? null) !== null) {
            $spec->query[$cursor_param] = $paging['cursor'];
        } elseif (is_string($paging['next'] ?? null) && !self::_foreign($ctx, $paging['next'])) {
            $ctx->out['paging'] = ['origin' => ProjectNameOrigin::originOf($spec->base)];
            self::_follow($spec, $paging['next']);
        } elseif (($spec->query[$page_param] ?? null) === null) {
            $start_page = is_numeric($this->options['startPage'] ?? null)
                ? $this->options['startPage'] : 1;
            // A record written back by PreResult holds the page just fetched
            // as "page" and the one to fetch as "nextPage", so nextPage wins.
            $page = $paging['nextPage'] ?? $paging['page'] ?? null;
            $spec->query[$page_param] = $page !== null ? $page : $start_page;
        }

        if (($this->options['limit'] ?? null) !== null
            && ($spec->query[$limit_param] ?? null) === null) {
            $spec->query[$limit_param] = $this->options['limit'];
        }
    }

    // Relay pagination: the cursor is the `after` variable (or whatever the
    // model named it), and the page size is `first`.
    private function _graphql_pre_request(ProjectNameContext $ctx, array $paging): void
    {
        $body = $ctx->spec->body;
        if (!is_array($body)) {
            return;
        }

        $variables = $body['variables'] ?? null;
        if (!is_array($variables)) {
            $variables = [];
        }

        $after_var = $this->options['afterVar'] ?? 'after';
        $first_var = $this->options['firstVar'] ?? 'first';

        // Only bind variables the operation actually declares, or the server
        // rejects the document.
        $declared = [];
        $varlist = \Voxgig\Struct\Struct::getpath($ctx->point, 'graphql.vars');
        if (is_array($varlist)) {
            foreach ($varlist as $v) {
                $name = \Voxgig\Struct\Struct::getprop($v, 'name');
                if (null !== $name) {
                    $declared[$name] = true;
                }
            }
        }

        if (($paging['cursor'] ?? null) !== null
            && ($declared[$after_var] ?? false)) {
            $variables[$after_var] = $paging['cursor'];
        }

        if (($this->options['limit'] ?? null) !== null
            && ($variables[$first_var] ?? null) === null
            && ($declared[$first_var] ?? false)) {
            $variables[$first_var] = $this->options['limit'];
        }

        // PHP arrays are values, not references: write the whole envelope
        // back or the bindings are lost.
        $body['variables'] = $variables;
        $ctx->spec->body = $body;
    }

    public function PreResult(ProjectNameContext $ctx): void
    {
        if (!$this->active || !$this->_is_list($ctx)) {
            return;
        }
        $result = $ctx->result;
        if ($result === null) {
            return;
        }

        $headers = is_array($result->headers) ? $result->headers : [];
        $body = $result->body;

        $paging = [
            'page' => $this->_num($this->_header($headers, 'x-page')),
            'totalCount' => $this->_num($this->_header($headers, 'x-total-count')),
            'nextPage' => $this->_num($this->_header($headers, 'x-next-page')),
            'next' => null,
            'cursor' => null,
            'foreign' => null,
            'hasMore' => false,
        ];

        // Link: <...>; rel="next"
        $link = $this->_header($headers, 'link');
        if (is_string($link) && preg_match('/<([^>]+)>\s*;\s*rel="?next"?/i', $link, $m)) {
            $paging['next'] = $m[1];
        }

        // Set when the response states hasMore outright, rather than leaving
        // it to be inferred from the presence of a cursor.
        $explicit_more = false;

        // Relay connections carry the cursor in pageInfo, at the path the
        // model recorded for this op.
        $page = \Voxgig\Struct\Struct::getpath($ctx->point, 'graphql.page');
        if (is_array($page) && is_array($body)) {
            // `connpath` locates the connection object inside the response
            // envelope (data.<field>); the cursor/more paths are relative
            // to it.
            $connpath = $page['connpath'] ?? null;
            $conn = $body;
            if (is_string($connpath) && '' !== $connpath) {
                $sub = \Voxgig\Struct\Struct::getpath($body, $connpath);
                if (null !== $sub) {
                    $conn = $sub;
                }
            }

            $cursorpath = $page['cursor'] ?? null;
            if (is_string($cursorpath) && '' !== $cursorpath) {
                $cursor = \Voxgig\Struct\Struct::getpath($conn, $cursorpath);
                if (null !== $cursor) {
                    $paging['cursor'] = $cursor;
                }
            }

            $morepath = $page['more'] ?? null;
            if (is_string($morepath) && '' !== $morepath) {
                $more = \Voxgig\Struct\Struct::getpath($conn, $morepath);
                if (is_bool($more)) {
                    $paging['hasMore'] = $more;
                    $explicit_more = true;
                }
            }
        }

        // Body-level signals; snake_case forms are read first so camelCase wins.
        if (is_array($body)) {
            if (($body['next'] ?? null) !== null) {
                if (self::_is_link($body['next'], $this->options['next'] ?? 'auto')) {
                    $paging['next'] = $paging['next'] ?? $body['next'];
                } else {
                    $paging['cursor'] = $body['next'];
                }
            }
            if (($body['next_cursor'] ?? null) !== null) {
                $paging['cursor'] = $body['next_cursor'];
            }
            if (($body['cursor'] ?? null) !== null) {
                $paging['cursor'] = $body['cursor'];
            }
            if (($body['nextCursor'] ?? null) !== null) {
                $paging['cursor'] = $body['nextCursor'];
            }
            if ($paging['nextPage'] === null) {
                $np = $body['nextPage'] ?? $body['next_page'] ?? null;
                if (is_int($np) || is_float($np) || is_string($np)) {
                    $paging['nextPage'] = $np;
                }
            }
            if (is_bool($body['has_more'] ?? null)) {
                $paging['hasMore'] = $body['has_more'];
                $explicit_more = true;
            }
            if (is_bool($body['hasMore'] ?? null)) {
                $paging['hasMore'] = $body['hasMore'];
                $explicit_more = true;
            }
        }

        // A link to an origin that is not the API's is recorded, never followed,
        // and ends the walk.
        if (is_string($paging['next']) && $ctx->spec !== null) {
            $paging['next'] = self::_resolve($paging['next'], $ctx->spec->url ?? '',
                $ctx->out['paging']['origin'] ?? null);
        }
        if ($paging['next'] !== null && self::_foreign($ctx, $paging['next'])) {
            $paging['foreign'] = $paging['next'];
            $paging['next'] = null;
        }

        // Cursor presence only INFERS another page. When the server stated
        // the answer outright — relay's `hasNextPage: false`, or a body
        // `hasMore` — that wins: a final page normally carries both an end
        // cursor and hasNextPage false, and inferring from the cursor there
        // would send the caller back for a page that does not exist, forever.
        if (!$explicit_more) {
            $paging['hasMore'] = $paging['hasMore']
                || $paging['next'] !== null
                || $paging['cursor'] !== null
                || $paging['nextPage'] !== null;
        }

        if ($paging['foreign'] !== null && $paging['cursor'] === null && $paging['nextPage'] === null) {
            $paging['hasMore'] = false;
        }

        $result->paging = $paging;

        // PHP arrays are values, so the record lands on this call's Control
        // rather than on an array the caller passed.
        if ($ctx->ctrl !== null) {
            $ctx->ctrl->paging = $paging;
        }

        $this->client->_paging = ['last' => $paging];
    }

    private const ORIGIN = '~^[a-z][a-z0-9+.-]*://[^/?#]*~i';

    // Under the `next` option's default, a URL or an absolute path is a link
    // and anything else a cursor; `cursor` and `url` pin the reading.
    private static function _is_link(mixed $next, mixed $mode): bool
    {
        if (!is_string($next)) {
            return false;
        }
        return $mode === 'url' || ($mode !== 'cursor'
            && (preg_match(self::ORIGIN, $next) === 1 || str_starts_with($next, '/')));
    }

    private static function _origin(mixed $text): string
    {
        return is_string($text) && preg_match(self::ORIGIN, $text, $m) === 1 ? strtolower($m[0]) : '';
    }

    private static function _foreign(ProjectNameContext $ctx, mixed $link): bool
    {
        return self::_origin($link) !== '' && !ProjectNameOrigin::apiOrigin($ctx, $link);
    }

    // RFC 3986 reference resolution against the URL of the request that
    // returned the link, by hand: PHP has no resolver. A link on the
    // operation's own origin, which a followed request passes as own, comes
    // back as its path and query, any other whole; an absolute link is left
    // as the server wrote it.
    private static function _resolve(string $link, mixed $url, ?string $own = null): string
    {
        if (!is_string($url) || $url === '' || preg_match('~^[a-z][a-z0-9+.-]*:~i', $link) === 1) {
            return $link;
        }
        $link = explode('#', $link, 2)[0];
        $origin = preg_match(self::ORIGIN, $url, $m) === 1 ? $m[0] : '';
        if (str_starts_with($link, '//')) {
            return $origin === '' ? $link : explode(':', $origin, 2)[0] . ':' . $link;
        }
        $from = explode('?', explode('#', substr($url, strlen($origin)), 2)[0], 2);
        $ref = explode('?', $link, 2);
        if ($ref[0] === '') {
            $path = $from[0];
            $query = count($ref) > 1 ? $ref[1] : ($from[1] ?? null);
        } else {
            $query = $ref[1] ?? null;
            if (str_starts_with($ref[0], '/')) {
                $path = $ref[0];
            } else {
                $k = strrpos($from[0], '/');
                $path = ($k === false ? '' : substr($from[0], 0, $k + 1)) . $ref[0];
            }
            $path = self::_remove_dots($path);
        }
        if (!str_starts_with($path, '/')) {
            $path = '/' . $path;
        }
        $rel = $path . ($query === null ? '' : '?' . $query);
        return $origin !== '' && null !== $own && '' !== $own &&
            ProjectNameOrigin::originOf($origin . $rel) !== $own ? $origin . $rel : $rel;
    }

    // RFC 3986 section 5.2.4.
    private static function _remove_dots(string $path): string
    {
        $abs = str_starts_with($path, '/');
        $segs = explode('/', $path);
        $out = [];
        for ($i = $abs ? 1 : 0, $n = count($segs); $i < $n; $i++) {
            $seg = $segs[$i];
            if ($seg === '.' || $seg === '..') {
                if ($seg === '..') {
                    array_pop($out);
                }
                if ($i === $n - 1) {
                    $out[] = '';
                }
            } else {
                $out[] = $seg;
            }
        }
        return ($abs ? '/' : '') . implode('/', $out);
    }

    // The request goes to the link's path and query, on its base's origin
    // unless the link names another of the API's.
    private static function _follow(ProjectNameSpec $spec, string $next): void
    {
        $rest = explode('#', (string)preg_replace(self::ORIGIN, '', $next), 2)[0];
        $parts = explode('?', $rest, 2);

        $query = [];
        foreach (explode('&', $parts[1] ?? '') as $pair) {
            if ($pair === '') {
                continue;
            }
            $kv = explode('=', $pair, 2);
            $query[urldecode($kv[0])] = urldecode($kv[1] ?? '');
        }
        foreach ($spec->authquery as $key) {
            $query[$key] = $spec->query[$key] ?? null;
        }

        $other = ProjectNameOrigin::originOf($next);
        $spec->base = '' !== $other && $other !== ProjectNameOrigin::originOf($spec->base) ? $other :
            (preg_match(self::ORIGIN, $spec->base, $m) === 1 ? $m[0] : '');
        $spec->prefix = '';
        $spec->path = $parts[0];
        $spec->suffix = '';
        $spec->followed = true;
        $spec->query = $query;
    }

    private function _is_list(ProjectNameContext $ctx): bool
    {
        $ops = $this->options['ops'] ?? ['list'];
        return is_array($ops) && in_array($ctx->op->name, $ops, true);
    }

    private function _header(array $headers, string $name): mixed
    {
        $lower = strtolower($name);
        foreach ($headers as $k => $v) {
            if (is_string($k) && strtolower($k) === $lower) {
                return $v;
            }
        }
        return null;
    }

    private function _num(mixed $v): mixed
    {
        if ($v === null || !is_numeric($v)) {
            return null;
        }
        return $v + 0;
    }
}
