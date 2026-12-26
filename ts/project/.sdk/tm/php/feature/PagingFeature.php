<?php
declare(strict_types=1);

// ProjectName SDK paging feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/Option.php';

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
            self::_put($ctx, $cursor_param, $paging['cursor']);
        } elseif (is_string($paging['next'] ?? null) && !self::_foreign($paging['next'], $spec->base)) {
            self::_follow($spec, $paging['next']);
        } else {
            $start_page = is_numeric($this->options['startPage'] ?? null)
                ? $this->options['startPage'] : 1;
            // A record written back by PreResult holds the page just fetched
            // as "page" and the one to fetch as "nextPage", so nextPage wins.
            self::_fill($ctx, $page_param, $paging['nextPage'] ?? $paging['page'] ??
                (self::_by_cursor($ctx->point, $cursor_param, $page_param) ? null : $start_page));
        }

        self::_fill($ctx, $limit_param, $this->options['limit'] ?? null);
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

        // The parts of a page the model finds in the answer. Each is read at
        // its path alone, and the others under their usual names in the body.
        $form = self::_form($ctx->point);

        $paging = [
            'page' => $this->_num($this->_header($headers, 'x-page')),
            'totalCount' => $this->_num($this->_header($headers, 'x-total-count'))
                ?? $this->_num(self::_mark(self::_at($result, $form['total'] ?? null))),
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

        $mode = $this->options['next'] ?? 'auto';
        $next = self::_mark(self::_at($result, $form['next'] ?? null));
        if ($next !== null) {
            $paging[self::_is_link($next, $mode) ? 'next' : 'cursor'] = $next;
        }
        if (isset($form['cursor'])) {
            $paging['cursor'] = self::_mark(self::_at($result, $form['cursor']));
        }
        $more = self::_at($result, $form['more'] ?? null);
        if (is_bool($more)) {
            $paging['hasMore'] = $more;
            $explicit_more = true;
        }

        // Body-level signals; snake_case forms are read first so camelCase wins.
        if (is_array($body)) {
            if (!isset($form['next']) && ($body['next'] ?? null) !== null) {
                if (self::_is_link($body['next'], $mode)) {
                    $paging['next'] = $paging['next'] ?? $body['next'];
                } elseif (!isset($form['cursor'])) {
                    $paging['cursor'] = $body['next'];
                }
            }
            if (!isset($form['cursor'])) {
                foreach (['next_cursor', 'cursor', 'nextCursor'] as $name) {
                    $paging['cursor'] = $body[$name] ?? $paging['cursor'];
                }
            }
            if ($paging['nextPage'] === null) {
                $np = $body['nextPage'] ?? $body['next_page'] ?? null;
                if (is_int($np) || is_float($np) || is_string($np)) {
                    $paging['nextPage'] = $np;
                }
            }
            foreach (['has_more', 'hasMore'] as $name) {
                if (!isset($form['more']) && is_bool($body[$name] ?? null)) {
                    $paging['hasMore'] = $body[$name];
                    $explicit_more = true;
                }
            }
        }

        // A link to another origin is recorded, never followed, and ends the walk.
        $base = $ctx->spec !== null ? $ctx->spec->base
            : (ProjectNameOption::option($ctx, ProjectNameOption::entry('base')) ?? '');
        if (is_string($paging['next']) && $ctx->spec !== null) {
            $paging['next'] = self::_resolve($paging['next'], $ctx->spec->url ?? '');
        }
        if ($paging['next'] !== null && self::_foreign($paging['next'], $base)) {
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

    // Where the model says a list on this point puts the parts of a page.
    private static function _form(mixed $point): array
    {
        $form = \Voxgig\Struct\Struct::getpath($point, 'transform.page');
        return is_array($form) ? $form : [];
    }

    // What the answer holds at a path the model writes between backticks.
    private static function _at(ProjectNameResult $result, mixed $path): mixed
    {
        return !is_string($path) ? null : \Voxgig\Struct\Struct::getpath(
            ['headers' => $result->headers, 'body' => $result->body],
            str_replace('`', '', $path)
        );
    }

    // A cursor, a link or a count is text or a number. An empty text is none,
    // as a last page's cursor often is.
    private static function _mark(mixed $val): mixed
    {
        return is_int($val) || is_float($val) || (is_string($val) && $val !== '') ? $val : null;
    }

    // Where a name travels: in the body where the route's body declares it,
    // else in the query.
    private static function _place(ProjectNameContext $ctx, string $name): string
    {
        $body = $ctx->spec->body;
        return self::_in_body($ctx->point, $name)
            && ($body === null || is_array($body) || $body instanceof \stdClass) ? 'body' : 'query';
    }

    // An empty body arrives as an object, so the map written back is an array.
    private static function _put(ProjectNameContext $ctx, string $name, mixed $val): void
    {
        $place = self::_place($ctx, $name);
        $held = (array)$ctx->spec->{$place};
        $held[$name] = $val;
        $ctx->spec->{$place} = $held;
    }

    private static function _fill(ProjectNameContext $ctx, string $name, mixed $val): void
    {
        $held = (array)$ctx->spec->{self::_place($ctx, $name)};
        if ($val !== null && ($held[$name] ?? null) === null) {
            self::_put($ctx, $name, $val);
        }
    }

    private static function _in_body(mixed $point, string $name): bool
    {
        $fields = \Voxgig\Struct\Struct::getprop($point, 'fields');
        return is_array($fields) && in_array($name, $fields, true);
    }

    private static function _declares(mixed $point, string $name): bool
    {
        $query = \Voxgig\Struct\Struct::getpath($point, 'args.query');
        foreach (is_array($query) ? $query : [] as $arg) {
            if ($name === ($arg['name'] ?? null) || $name === ($arg['orig'] ?? null)) {
                return true;
            }
        }
        return self::_in_body($point, $name);
    }

    // A route that takes or answers a cursor and declares no page number
    // starts without one, since its server may refuse a parameter it does not
    // declare.
    private static function _by_cursor(mixed $point, string $cursor_param, string $page_param): bool
    {
        return !self::_declares($point, $page_param)
            && (isset(self::_form($point)['cursor']) || self::_declares($point, $cursor_param));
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

    private static function _foreign(mixed $link, mixed $base): bool
    {
        $origin = self::_origin($link);
        return $origin !== '' && $origin !== self::_origin($base);
    }

    // RFC 3986 reference resolution against the URL of the request that
    // returned the link, by hand: PHP has no resolver. A link on that URL's
    // origin comes back as its path and query; an absolute link is left as
    // the server wrote it.
    private static function _resolve(string $link, mixed $url): string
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
        return $path . ($query === null ? '' : '?' . $query);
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

    // The request goes to the link's path and query, on the SDK's own origin.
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

        $spec->base = preg_match(self::ORIGIN, $spec->base, $m) === 1 ? $m[0] : '';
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
