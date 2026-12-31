<?php
declare(strict_types=1);

// ProjectName SDK paging feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/Origin.php';
require_once __DIR__ . '/../utility/Plain.php';

// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals — a `Link:
// rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case
// forms too) — and records them on `$ctx->result->paging` and `ctrl->paging`. A per-call `ctrl->paging` (page or
// cursor) takes priority over the stamped defaults; parameter names and
// `startPage` are the model's where no option sets them. Mirrors
// ts/src/feature/paging/PagingFeature.ts.
class ProjectNamePagingFeature extends ProjectNameBaseFeature
{
    // What the next page can be asked for with, best first.
    private const PARTS = ['cursor', 'next', 'nextPage'];

    // The places of a next page in a body. A body with one of them, even an
    // empty one, says there whether a page follows, and its counts are not read.
    private const PLACES = ['next', 'cursor', 'nextCursor', 'next_cursor',
        'nextPage', 'next_page', 'hasMore', 'has_more'];

    private const PAGES = ['totalPages', 'total_pages', 'pageCount', 'page_count',
        'lastPage', 'last_page', 'numPages', 'num_pages', 'pages'];

    private const SIZES = ['pageSize', 'page_size', 'perPage', 'per_page',
        'itemsPerPage', 'items_per_page', 'limit'];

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
        if (self::_graphql($ctx->point)) {
            $this->_graphql_pre_request($ctx, $paging);
            return;
        }

        $linked = is_string($paging['next'] ?? null) && !self::_foreign($ctx, $paging['next']);
        $held = array_filter($this->_order($ctx->point), fn($part) =>
            'next' === $part ? $linked : ($paging[$part] ?? null) !== null);
        $part = [...$held][0] ?? null;

        if ('cursor' === $part) {
            self::_put($ctx, $this->_name($ctx->point, $part), $paging['cursor']);
        } elseif ('next' === $part) {
            $ctx->out['paging'] = ['origin' => ProjectNameOrigin::originOf($spec->base)];
            self::_follow($spec, $paging['next']);
        } else {
            // A record written back by PreResult holds the page just fetched
            // as "page" and the one to fetch as "nextPage", so nextPage wins.
            $page_param = $this->_name($ctx->point, 'nextPage');
            self::_fill($ctx, $page_param,
                $paging['nextPage'] ?? $paging['page'] ?? $this->_first($ctx->point));
        }

        self::_fill($ctx, $this->_name($ctx->point, 'limit'), $this->options['limit'] ?? null);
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
        $this->_read($ctx, false);
    }

    // Only now are the records of a page unwrapped, and one without any ends
    // a scroll.
    public function PreDone(ProjectNameContext $ctx): void
    {
        if (($ctx->result->paging ?? null) !== null && $ctx->result->resdata === []) {
            $this->_read($ctx, true);
        }
    }

    private function _read(ProjectNameContext $ctx, bool $empty): void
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
            'nextPage' => self::_next($this->_num($this->_header($headers, 'x-next-page'))),
            'next' => null,
            'cursor' => null,
            'foreign' => null,
            'hasMore' => false,
        ];

        // Link: <...>; rel="next"
        $link = $this->_header($headers, 'link');
        if (is_string($link) && preg_match('/<([^>]+)>\s*;\s*rel="?next"?/i', $link, $m)) {
            $paging['next'] = self::_mark($m[1]);
        }

        // Whether another page follows, where the answer states it.
        $explicit_more = null;
        $flag = function (mixed $val) use (&$explicit_more): void {
            $explicit_more = is_bool($val) ? $val : $explicit_more;
        };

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
                $paging['cursor'] = self::_mark(\Voxgig\Struct\Struct::getpath($conn, $cursorpath));
            }

            $morepath = $page['more'] ?? null;
            if (is_string($morepath) && '' !== $morepath) {
                $flag(\Voxgig\Struct\Struct::getpath($conn, $morepath));
            }
        }

        // A `next` is a link, the number of a page, a cursor, or whether one
        // follows.
        $held = isset($form['next']) ? self::_at($result, $form['next'])
            : (is_array($body) ? $body['next'] ?? null : null);
        $next = $this->_cursor($ctx->point, $held);
        $href = $this->_link($held);
        if ($href !== null) {
            $paging['next'] = isset($form['next']) ? $href : $paging['next'] ?? $href;
        } elseif ($this->_by_number($ctx->point, $next)) {
            $paging['nextPage'] = $paging['nextPage'] ?? self::_whole($next);
        } else {
            $paging['cursor'] = $next ?? $paging['cursor'];
        }
        if (isset($form['cursor'])) {
            $paging['cursor'] = $this->_cursor($ctx->point, self::_at($result, $form['cursor']));
        }
        $flag(isset($form['more']) ? self::_at($result, $form['more']) : $held);

        // Body-level signals; camelCase forms win over snake_case ones.
        if (is_array($body)) {
            if (!isset($form['cursor'])) {
                // Beside a next cursor, even an empty one, `cursor` names the
                // page at hand.
                $named = array_key_exists('nextCursor', $body) || array_key_exists('next_cursor', $body);
                foreach ($named ? ['next_cursor', 'nextCursor'] : ['cursor'] as $name) {
                    $paging['cursor'] = $this->_cursor($ctx->point, $body[$name] ?? null) ?? $paging['cursor'];
                }
            }
            $page = self::_next($body['nextPage'] ?? null) ?? self::_next($body['next_page'] ?? null);
            $href = self::_whole($page) !== null ? null :
                $this->_link($body['nextPage'] ?? null) ?? $this->_link($body['next_page'] ?? null);
            if ($href === null) {
                $paging['nextPage'] = $paging['nextPage'] ?? $page;
            } elseif (!isset($form['next'])) {
                $paging['next'] = $paging['next'] ?? $href;
            }
            if (!isset($form['more'])) {
                $flag($body['has_more'] ?? null);
                $flag($body['hasMore'] ?? null);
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

        // An unchanged cursor is no next one where no record came with it, or
        // where the link that was followed held it.
        if (($empty || ($ctx->spec->followed ?? false)) && $this->_same($ctx, 'cursor', $paging['cursor'])) {
            $paging['cursor'] = null;
        }

        // What the server states wins over what a cursor implies: a last page
        // normally carries both an end cursor and `hasNextPage: false`.
        $given = [] !== array_filter([...self::PARTS, 'foreign'], fn($part) => $paging[$part] !== null);
        if ($explicit_more ?? ($given || (!$empty && $this->_counts($ctx, $paging)))) {
            if (!$given) {
                $paging['nextPage'] = $this->_page_after($ctx);
            }
            $this->_advance($ctx, $paging);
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

    // What the answer holds at a path the model writes between backticks. The
    // last name can hold dots, as `@odata.nextLink` does.
    private static function _at(ProjectNameResult $result, mixed $path): mixed
    {
        if (!is_string($path)) {
            return null;
        }
        $held = ['headers' => $result->headers, 'body' => $result->body];
        $rest = str_replace('`', '', $path);
        while (\Voxgig\Struct\Struct::getprop($held, $rest) === null && str_contains($rest, '.')) {
            [$name, $rest] = explode('.', $rest, 2);
            $held = \Voxgig\Struct\Struct::getprop($held, $name);
        }
        return \Voxgig\Struct\Struct::getprop($held, $rest);
    }

    // A last page often holds blank text where the others hold a cursor.
    private static function _none(mixed $val): bool
    {
        return $val === null || (is_string($val) && trim($val) === '');
    }

    // A link, a page number or a count is text or a number.
    private static function _mark(mixed $val): mixed
    {
        return (is_int($val) || is_float($val) || is_string($val)) && !self::_none($val) ? $val : null;
    }

    // What stands for a next page. A scan that is over holds 0 there.
    private static function _next(mixed $val): mixed
    {
        $mark = self::_mark($val);
        return in_array($mark, [0, 0.0, '0'], true) ? null : $mark;
    }

    // A whole number, or text of digits alone.
    private static function _whole(mixed $val): ?int
    {
        $text = null === self::_mark($val) ? '' : ProjectNamePlain::wireText($val);
        return preg_match('/^[0-9]+$/D', $text) === 1 ? (int)$val : null;
    }

    // Whether a `next` is the number of a page: the route takes one, and no
    // cursor.
    private function _by_number(mixed $point, mixed $next): bool
    {
        return self::_whole($next) !== null && 'cursor' !== ($this->options['next'] ?? null)
            && self::_declares($point, $this->_name($point, 'nextPage'))
            && !self::_declares($point, $this->_name($point, 'cursor'));
    }

    // The link a value holds. HAL writes one as an object.
    private function _link(mixed $val): ?string
    {
        if (is_array($val)) {
            $links = array_filter([$val['href'] ?? null, $val['url'] ?? null, $val['uri'] ?? null],
                fn($text) => is_string($text) && !self::_none($text));
            return [...$links][0] ?? null;
        }
        $next = self::_next($val);
        return self::_is_link($next, $this->options['next'] ?? 'auto') ? $next : null;
    }

    // Text or a number, and a map or a list too where the body carries it.
    private function _cursor(mixed $point, mixed $val): mixed
    {
        $held = is_array($val) && [] !== $val && self::_in_body($point, $this->_name($point, 'cursor'));
        return $held ? $val : self::_next($val);
    }

    // The walk goes on with the first part that asks for something new, else
    // with the cursor of a scroll. A part that comes before it leaves the
    // record.
    private function _advance(ProjectNameContext $ctx, array &$paging): void
    {
        $point = $ctx->point;
        $order = $this->_order($point);
        $given = array_filter($order, fn($part) => $paging[$part] !== null);
        $fresh = array_filter($given, fn($part) => !$this->_same($ctx, $part, $paging[$part]));
        $scroll = array_filter($given, fn($part) =>
            'cursor' === $part && self::_declares($point, $this->_name($point, $part)));
        $part = [...$fresh, ...$scroll][0] ?? null;
        $paging['hasMore'] = $part !== null;
        if ($part === null) {
            $paging['unreachable'] = true;
            return;
        }
        foreach (array_slice($order, 0, (int)array_search($part, $order, true)) as $before) {
            $paging[$before] = null;
        }
    }

    // The parts a route can be asked with, best first. A link holds its own
    // request, and a server may ignore a name that its route does not declare.
    private function _order(mixed $point): array
    {
        $loose = fn($part) => 'next' !== $part && !self::_declares($point, $this->_name($point, $part));
        if (self::_graphql($point)) {
            return $loose('cursor') ? [] : ['cursor'];
        }
        return [...array_filter(self::PARTS, fn($part) => !$loose($part)), ...array_filter(self::PARTS, $loose)];
    }

    private static function _graphql(mixed $point): bool
    {
        return 'graphql' === \Voxgig\Struct\Struct::getprop($point, 'kind');
    }

    // What a route calls a part: an option's name for it, else the model's.
    private function _name(mixed $point, string $part): string
    {
        if ('cursor' === $part && self::_graphql($point)) {
            return $this->options['afterVar'] ?? 'after';
        }
        $kind = 'nextPage' === $part ? 'page' : $part;
        return $this->options[$kind . 'Param'] ?? self::_form($point)['param'][$kind] ?? $kind;
    }

    private function _start(mixed $point): mixed
    {
        $start = $this->options['startPage'] ?? self::_form($point)['start'] ?? null;
        return is_numeric($start) ? $start : 1;
    }

    // The number that asks for the first page, where the route declares one or
    // an option does. Else none, as a server may refuse what it does not
    // declare.
    private function _first(mixed $point): mixed
    {
        $declares = fn($part) => self::_declares($point, $this->_name($point, $part));
        $cursor = isset(self::_form($point)['cursor']) || $declares('cursor');
        $set = isset($this->options['pageParam']) || isset($this->options['startPage']);
        return $declares('nextPage') || ($set && !$cursor) ? $this->_start($point) : null;
    }

    // Whether a part holds what the request just answered was asked for with.
    private function _same(ProjectNameContext $ctx, string $part, mixed $val): bool
    {
        if ('next' === $part && $val !== null) {
            return $this->_repeats($ctx, $val);
        }
        $asked = $this->_asked($ctx, $part);
        return $asked !== null && $val !== null && self::_text($asked) === self::_text($val);
    }

    // A cursor's text, whatever the order of the names in one that is a map.
    private static function _text(mixed $val): string
    {
        return ProjectNamePlain::isNode($val) ? \Voxgig\Struct\Struct::stringify($val) : ProjectNamePlain::wireText($val);
    }

    private function _asked(ProjectNameContext $ctx, string $part): mixed
    {
        if ($ctx->spec === null) {
            return null;
        }
        $name = $this->_name($ctx->point, $part);
        $body = (array)($ctx->spec->body ?? []);
        if (self::_graphql($ctx->point)) {
            return ((array)($body['variables'] ?? []))[$name] ?? null;
        }
        return (self::_in_body($ctx->point, $name) ? $body : $ctx->spec->query)[$name] ?? null;
    }

    // The page after the one asked for, on a route that takes a page number.
    private function _page_after(ProjectNameContext $ctx): mixed
    {
        $point = $ctx->point;
        if (self::_graphql($point)
            || !self::_declares($point, $this->_name($point, 'nextPage'))) {
            return null;
        }
        $page = $this->_num($this->_asked($ctx, 'nextPage'));
        return $page === null ? null : $page + 1;
    }

    // Whether the counts in an answer leave a page after this one: the number
    // of pages, else a page's size and the total.
    private function _counts(ProjectNameContext $ctx, array $paging): bool
    {
        $form = self::_form($ctx->point);
        $held = is_array($ctx->result->body) ? $ctx->result->body : [];
        $headers = is_array($ctx->result->headers) ? $ctx->result->headers : [];
        $after = $this->_page_after($ctx);
        if ($after === null || isset($form['cursor']) || isset($form['next']) || isset($form['more'])
            || [] !== array_intersect_key($held, array_flip(self::PLACES))
            || $this->_header($headers, 'link') !== null
            || $this->_header($headers, 'x-next-page') !== null) {
            return false;
        }

        $count = function (string $part, array $names) use ($ctx, $form, $held): ?int {
            $vals = isset($form[$part]) ? [self::_at($ctx->result, $form[$part])]
                : array_map(fn($name) => $held[$name] ?? null, $names);
            $vals = array_filter(array_map(fn($val) => self::_whole($val), $vals), fn($val) => $val !== null);
            return [...$vals][0] ?? null;
        };
        $asked = $after - $this->_start($ctx->point);
        $pages = $count('pages', self::PAGES);
        $size = $count('size', self::SIZES) ?? 0;
        return $pages === null ? 0 < $size && $asked * $size < ($paging['totalCount'] ?? 0) : $asked < $pages;
    }

    // Whether following a link would send the request just answered once more,
    // with the credential and the page size a followed link is given.
    private function _repeats(ProjectNameContext $ctx, string $link): bool
    {
        $url = $ctx->spec->url ?? '';
        if ($url === '') {
            return false;
        }
        $limit_param = $this->_name($ctx->point, 'limit');
        $limit = $this->options['limit'] ?? null;
        $home = $ctx->out['paging']['origin'] ?? '';
        $home = '' !== $home ? $home : ProjectNameOrigin::originOf($url);
        $own = function (string $text) use ($ctx, $limit_param, $limit, $home): array {
            [$path, $query] = self::_split($text);
            if ($limit !== null && !in_array($limit_param, array_column($query, 0), true)) {
                $query[] = [$limit_param, ProjectNamePlain::wireText($limit)];
            }
            $pairs = array_filter($query, fn($pair) => !in_array($pair[0], $ctx->spec->authquery, true));
            $pairs = array_map(fn($pair) => $pair[0] . '=' . $pair[1], $pairs);
            sort($pairs, SORT_STRING);
            $origin = ProjectNameOrigin::originOf($text);
            return ['' !== $origin ? $origin : $home, ltrim($path, '/'), ...$pairs];
        };
        return $own($link) === $own($url);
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
        foreach (['args.query', 'graphql.vars'] as $path) {
            $args = \Voxgig\Struct\Struct::getpath($point, $path);
            foreach (is_array($args) ? $args : [] as $arg) {
                if ($name === ($arg['name'] ?? null) || $name === ($arg['orig'] ?? null)) {
                    return true;
                }
            }
        }
        return self::_in_body($point, $name);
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

    // A URL's path as it is written, and the pairs of its query decoded.
    private static function _split(string $url): array
    {
        $rest = explode('#', (string)preg_replace(self::ORIGIN, '', $url), 2)[0];
        $parts = explode('?', $rest, 2);

        $query = [];
        foreach (explode('&', $parts[1] ?? '') as $pair) {
            if ($pair === '') {
                continue;
            }
            $kv = explode('=', $pair, 2);
            $query[] = [urldecode($kv[0]), urldecode($kv[1] ?? '')];
        }
        return [$parts[0], $query];
    }

    // The request goes to the link's path and query, on its base's origin
    // unless the link names another of the API's. A name that the link repeats
    // holds a list.
    private static function _follow(ProjectNameSpec $spec, string $next): void
    {
        [$path, $pairs] = self::_split($next);
        $named = [];
        foreach ($pairs as [$key, $val]) {
            $named[$key][] = $val;
        }
        $query = array_map(static fn (array $vals) => 1 === count($vals) ? $vals[0] : $vals, $named);
        foreach ($spec->authquery as $key) {
            $query[$key] = $spec->query[$key] ?? null;
        }

        $other = ProjectNameOrigin::originOf($next);
        $spec->base = '' !== $other && $other !== ProjectNameOrigin::originOf($spec->base) ? $other :
            (preg_match(self::ORIGIN, $spec->base, $m) === 1 ? $m[0] : '');
        $spec->prefix = '';
        $spec->path = $path;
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
