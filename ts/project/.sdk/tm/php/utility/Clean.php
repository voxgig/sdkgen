<?php
declare(strict_types=1);

// ProjectName SDK utility: clean

require_once __DIR__ . '/Media.php';
require_once __DIR__ . '/Option.php';

// Everything that leaves the pipeline passes through clean: the error, the
// explain record, the printed context, and whatever a feature emits. Two
// layers: every registered secret VALUE (and its encoded forms) is replaced
// wherever it appears in a string, and every value under a sensitive KEY
// name is masked whatever it holds. Inside the pipeline data stays raw, so a
// hook can still read the header it must add to. Mirrors
// tm/ts/src/utility/CleanUtility.ts.
class ProjectNameClean
{
    private const MAXDEPTH = 32;
    private const CIRCULAR = '[circular]';

    // The key of what stands in for a body of bytes; its value is the kind.
    private const BINARY = 'binary$';

    // An escape that can hide what a JSON string says from a search of the text.
    private const ESCAPED = '~\\\\["/u\\\\]~';

    // An escape that the end of a text cuts short.
    private const CUT = '~\\\\(u[0-9a-f]{0,3})?\z~i';

    // Where a URL begins in a text, its scheme in any case: as it stands, percent-encoded or in base64.
    private const URL_START = '~https?(?:://|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl)~i';

    // The search of a text for held links stays linear while no link holds more URLs than this.
    private const MOST_URLS = 8;

    // How many JSON strings deep a text is searched: each doubles the backslashes of what it holds.
    private const MAXNEST = 8;

    // What no JSON string holds between its quotes.
    private const NO_JSON = '~\\\\(?:["\\\\/bfnrt]|u[0-9a-fA-F]{4})(*SKIP)(*FAIL)|[\x00-\x1f"\\\\]~';

    // An escape in a JSON string, both halves of a surrogate pair in one.
    private const ESCAPE = '~\\\\(?:u(?:d[89ab]..\\\\ud[c-f]..|....)|.)~is';

    // What stands between a name and its value, and what else ends a value that is no list or map.
    private const SPACE = " \n\r\t\0\x01\x02\x03\x04\x05\x06\x07\x08\x0b\x0c\x0e\x0f" .
        "\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f";
    private const VALUE_END = '",[]{}' . self::SPACE;

    // Clean a value on its way out. A string is redacted; a Throwable is
    // redacted IN PLACE (it is about to be thrown, and its identity matters
    // to the caller); anything else comes back as a masked plain-data copy.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $val
     * @return mixed a cleaned plain-data copy
     */
    public static function call(?ProjectNameContext $ctx, mixed $val): mixed
    {
        if (false === self::config_of($ctx)->active) {
            return $val;
        }

        $cfg = self::call_config($ctx);

        if (is_string($val)) {
            return self::clean_string($cfg, $val);
        }

        $bin = self::binary_bodies($ctx);

        if ($val instanceof \Throwable) {
            self::clean_throwable($cfg, $bin, $val);
            return $val;
        }

        $seen = [];
        return self::snapshot($cfg, $bin, $val, null, 0, $seen);
    }

    // Register a secret value (clean_add). Idempotent; shorter than `min` is
    // not a secret the SDK can mask without blanking ordinary text.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $value
     * @return void
     */
    public static function add(?ProjectNameContext $ctx, mixed $value): void
    {
        $cfg = self::config_of($ctx);
        self::register($cfg->values, $cfg->min, $value);
    }

    // For a value that is a secret of this call alone (clean_add_call), which
    // ends with it: a client that kept each would hold and search more with
    // every download.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $value
     * @return void
     */
    public static function add_call(?ProjectNameContext $ctx, mixed $value): void
    {
        if (null !== $ctx) {
            $ctx->out['clean'] ??= [];
            self::register($ctx->out['clean'], self::config_of($ctx)->min, $value);
        }
    }

    private static function register(array &$values, int $min, mixed $value): void
    {
        if (!is_string($value) || strlen($value) < $min) {
            return;
        }
        $held = count($values);
        foreach (self::forms($value) as $form) {
            if (strlen($form) >= $min && !in_array($form, $values, true)) {
                $values[] = $form;
            }
        }
        if ($held < count($values)) {
            $values = self::longest_first($values);
        }
    }

    // Longest first, so a prefix of one value cannot break another.
    private static function longest_first(array $values): array
    {
        usort($values, fn (string $a, string $b): int => strlen($b) - strlen($a));
        return $values;
    }

    // Every scalar under a sensitive name, at any depth and of any shape: a
    // credential mistyped as a map or a number is still a credential, and
    // the validation error that rejects it quotes it. Under a credential's own
    // record, every scalar is one, whatever its key.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $val
     * @param bool $under
     * @return void
     */
    public static function add_sensitive(?ProjectNameContext $ctx, mixed $val, bool $under = false): void
    {
        $seen = [];
        self::walk_sensitive($ctx, $val, $under, 0, $seen);
    }

    private static function walk_sensitive(
        ?ProjectNameContext $ctx, mixed $val, bool $under, int $depth, array &$seen
    ): void {
        if (null === $val || self::MAXDEPTH <= $depth || $val instanceof \Closure) {
            return;
        }
        if (is_string($val) || is_int($val) || is_float($val)) {
            if ($under) {
                foreach ([(string)$val, \Voxgig\Struct\Struct::stringify($val), ProjectNamePlain::wireText($val)] as $text) {
                    self::add($ctx, $text);
                }
            }
            return;
        }
        if (is_object($val)) {
            $id = spl_object_id($val);
            if (in_array($id, $seen, true)) {
                return;
            }
            $seen[] = $id;
            $val = get_object_vars($val);
        }
        if (is_array($val)) {
            foreach ($val as $k => $v) {
                self::walk_sensitive($ctx, $v, $under || self::key($ctx, $k), $depth + 1, $seen);
            }
        }
    }

    // A feature's name is not a field name: only the sensitive names inside
    // its settings count, so `secrets` does not make every setting a secret.
    // The test feature's entity data holds no credential, and nor do rbac's
    // rules, keyed by entity and operation names.
    /**
     * @param ?ProjectNameContext $ctx
     * @param array<string, mixed> $opts
     * @return void
     */
    public static function add_options(?ProjectNameContext $ctx, array $opts): void
    {
        $feature = $opts['feature'] ?? null;
        unset($opts['feature']);
        self::add_sensitive($ctx, $opts);
        $feature = is_object($feature) ? get_object_vars($feature) : $feature;
        foreach (is_array($feature) ? $feature : [$feature] as $fname => $fopts) {
            self::add_sensitive($ctx, self::plain_settings($fopts, is_string($fname) ? $fname : null));
        }
    }

    private static function plain_settings(mixed $block, ?string $name): mixed
    {
        $block = is_object($block) ? get_object_vars($block) : $block;
        if (is_array($block)) {
            $name ??= is_string($block['name'] ?? null) ? $block['name'] : null;
            unset($block['entity']);
            if ('rbac' === $name) {
                unset($block['rules']);
            }
        }
        return $block;
    }

    // Whether `call` cleans for this context: off, it returns what it is given.
    /**
     * @param ?ProjectNameContext $ctx
     * @return bool
     */
    public static function active(?ProjectNameContext $ctx): bool
    {
        return false !== self::config_of($ctx)->active;
    }

    // Is this key name sensitive under the context's clean configuration?
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $key
     * @return bool
     */
    public static function key(?ProjectNameContext $ctx, mixed $key): bool
    {
        return self::sensitive_key(self::config_of($ctx), $key);
    }

    // The derived clean block make_options builds from the option spec. An
    // OBJECT, deliberately: every context copies the options array, and the
    // registry must be one shared, mutable thing for a feature to add to
    // after construction.
    /**
     * @param array<string, mixed>|\stdClass|null $cleanopts
     * @return \stdClass
     */
    public static function config(mixed $cleanopts): \stdClass
    {
        $opts = is_object($cleanopts) ? get_object_vars($cleanopts)
            : (is_array($cleanopts) ? $cleanopts : []);
        return (object)[
            'active' => ($opts['active'] ?? null) !== false,
            'keys' => self::clean_keys($opts['keys'] ?? null),
            'values' => [],
            'mask' => is_string($opts['mask'] ?? null) ? $opts['mask'] : '[redacted]',
            'hint' => self::count($opts['hint'] ?? null, 0),
            'min' => max(1, self::count($opts['min'] ?? null, 4)),
        ];
    }

    /**
     * @param mixed $values
     * @return list<string>
     */
    public static function clean_values(mixed $values): array
    {
        return is_array($values) ? array_values(array_filter($values, 'is_string')) : [];
    }

    // Each clean setting's default: the table's where the spec holds a type, else the spec's.
    /**
     * @return array<string, mixed>
     */
    public static function defaults(): array
    {
        $out = [];
        foreach (['active', 'keys', 'values', 'mask', 'hint', 'min'] as $key) {
            $entry = ProjectNameOption::entry('clean.' . $key) ?? [];
            $out[$key] = array_key_exists('default', $entry) ? $entry['default']
                : ProjectNameOption::walk(ProjectNameSchema::optspec(), ProjectNameOption::path('clean.' . $key));
        }
        return $out;
    }

    // A context without a registry (make_error is reached with a bare one)
    // falls back to the schema defaults, read where the option records put
    // them, so nothing leaves raw for want of a constructor.
    private static function config_of(?ProjectNameContext $ctx): \stdClass
    {
        if (null !== $ctx && $ctx->cleancfg instanceof \stdClass) {
            return $ctx->cleancfg;
        }
        return self::config(self::defaults());
    }

    // The client's registry, and what this call alone masks beside it.
    private static function call_config(?ProjectNameContext $ctx): \stdClass
    {
        $cfg = self::config_of($ctx);
        $own = $ctx?->out['clean'] ?? null;
        $links = null === $ctx ? null : self::call_links($ctx, $cfg->min);
        if (null === $own && null === $links) {
            return $cfg;
        }
        $cfg = clone $cfg;
        $cfg->values = self::longest_first([...$cfg->values, ...$own ?? []]);
        $cfg->links = $links;
        return $cfg;
    }

    // The model says where a link may stand: its name need not tell a capability.
    // None is registered, for a list holds many, and an entity keeps its own. The
    // URLs come sorted, each with the place of the longest other that it begins
    // with; the forms that name no host are told by standing alone.
    private static function call_links(ProjectNameContext $ctx, int $min): ?array
    {
        $paths = is_object($ctx->entity) ? $ctx->config['entity'][$ctx->entity->get_name()]['links'] ?? null : null;
        if (!is_array($paths)) {
            return null;
        }

        $met = $held = $alone = [];
        $add = function (mixed $link) use ($min, &$met, &$held, &$alone): void {
            if (!is_string($link) || strlen($link) < $min || isset($met[$link]) || 1 !== preg_match('~[/?]~', $link)) {
                return;
            }
            $met[$link] = true;
            foreach (self::forms($link) as $form) {
                if (1 === preg_match(self::URL_START . 'A', $form) &&
                    preg_match_all(self::URL_START, $form) <= self::MOST_URLS) {
                    $held[$form] = true;
                } else {
                    $alone[$form] = true;
                }
            }
        };

        $fields = [];
        foreach ($paths as $path) {
            if (str_starts_with($path, 'header:')) {
                $add(ProjectNameMedia::headerValue($ctx->response?->headers, strtolower(substr($path, 7))));
            } else {
                $fields[] = $path;
            }
        }

        // An object may hold itself, as may an array held by reference: each is read once.
        $body = $ctx->result?->body;
        $data = $ctx->result?->resdata;
        $nodes = [$ctx->entity, $ctx->reqdata, $body, ...(is_array($data) && array_is_list($data) ? $data : [$data])];
        $read = [];
        while ([] !== $nodes) {
            $node = array_pop($nodes);
            if (is_object($node)) {
                if (isset($read[spl_object_id($node)])) {
                    continue;
                }
                $read[spl_object_id($node)] = true;
                $node = method_exists($node, '_data') ? $node->_data() : $node;
                $node = $node instanceof \stdClass ? get_object_vars($node) : $node;
            }
            if (!is_array($node)) {
                continue;
            }
            foreach ($fields as $path) {
                $add(ProjectNameOption::walk($node, $path));
            }
            foreach ($node as $name => $sub) {
                if ($sub instanceof \stdClass) {
                    $nodes[] = $sub;
                } elseif (is_array($sub)) {
                    $shared = \ReflectionReference::fromArrayElement($node, $name)?->getId() ?? '';
                    if (!isset($read[$shared])) {
                        $nodes[] = $sub;
                    }
                    if ('' !== $shared) {
                        $read[$shared] = true;
                    }
                }
            }
        }

        // An answer already read has its text on the response before a result is made.
        $type = ProjectNameMedia::headerValue($ctx->response?->headers, 'content-type');
        $read = ProjectNameMedia::isBinaryResponse($ctx->point, $type) ? null : $ctx->response?->body;
        $text = $ctx->result?->text ?? $read;
        // An event stream, or an answer that did not parse, has its fields there alone.
        if (is_string($text) && (null === $body || (is_array($body) && isset($body[ProjectNameMedia::RAW_BODY])))) {
            $names = array_map(fn (string $path): string => array_slice(explode('.', $path), -1)[0], $fields);
            foreach (self::field_texts($text, $names) as $link) {
                $add($link);
            }
        }

        return [] === $held && [] === $alone ? null : self::sort_links(array_keys($held)) + ['alone' => $alone];
    }

    private static function sort_links(array $urls): array
    {
        sort($urls, SORT_STRING);
        $inner = [];
        foreach ($urls as $i => $url) {
            $at = $i - 1;
            while (-1 < $at && !str_starts_with($url, $urls[$at])) {
                $at = $inner[$at];
            }
            $inner[] = $at;
        }
        return ['urls' => $urls, 'inner' => $inner];
    }

    // The longest URL held that a text begins with at a place. Each one that it
    // does begins the last of them sorted before the text as well. The text is
    // compared where it stands, since a slice copies.
    private static function link_at(array $links, string $text, int $start): ?string
    {
        ['urls' => $urls, 'inner' => $inner] = $links;
        $at = -1;
        for ($end = count($urls); $at + 1 < $end;) {
            $mid = ($at + 1 + $end) >> 1;
            if (0 <= substr_compare($text, $urls[$mid], $start, strlen($urls[$mid]))) {
                $at = $mid;
            } else {
                $end = $mid;
            }
        }
        while (-1 < $at && 0 !== substr_compare($text, $urls[$at], $start, strlen($urls[$at]))) {
            $at = $inner[$at];
        }
        return $urls[$at] ?? null;
    }

    private static function normkey(mixed $key): string
    {
        return str_replace(['-', '_'], '', strtolower((string)$key));
    }

    // The names a list of keys gives, each as a key is compared.
    private static function clean_keys(mixed $keys): array
    {
        $out = [];
        foreach (self::clean_values($keys) as $key) {
            $nk = self::normkey($key);
            if ('' !== $nk) {
                $out[] = $nk;
            }
        }
        return $out;
    }

    private static function count(mixed $val, int $dflt): int
    {
        if (is_float($val) && is_finite($val) && floor($val) === $val) {
            $val = (int)$val;
        }
        return is_int($val) && 0 <= $val ? $val : $dflt;
    }

    // The encoded forms a value travels in: Basic and Bearer both carry
    // base64, a query credential is percent-encoded, and a JSON dump escapes
    // it.
    private static function forms(string $value): array
    {
        $out = [$value];
        $add = function (mixed $s) use (&$out): void {
            if (is_string($s) && '' !== $s && !in_array($s, $out, true)) {
                $out[] = $s;
            }
        };
        $add(base64_encode($value));
        $add(rawurlencode($value));
        $json = json_encode($value, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
        if (is_string($json)) {
            $add(substr($json, 1, -1));
        }
        return $out;
    }

    private static function mask_value(\stdClass $cfg, string $value): string
    {
        if (0 < $cfg->hint && strlen($value) > 2 * $cfg->hint) {
            return $cfg->mask . substr($value, -$cfg->hint);
        }
        return $cfg->mask;
    }

    private static function clean_string(\stdClass $cfg, string $text, int $nest = 0): string
    {
        $links = $cfg->links ?? null;
        if (isset($links['alone'][$text])) {
            return self::mask_value($cfg, $text);
        }
        $fields = self::field_spans($cfg, $text, $nest);
        $out = self::mask_spans($cfg, $text,
            null === $links ? $fields : array_merge($fields, self::link_spans($cfg, $links, $text)));
        foreach ($cfg->values as $value) {
            if (is_string($value) && '' !== $value && str_contains($out, $value)) {
                $out = str_replace($value, self::mask_value($cfg, $value), $out);
            }
        }
        return $out;
    }

    // The secrets of a text are masked at once: a mask could hide a name or a
    // link from the next search. A registered value that holds a field, as a key
    // file does, is masked whole. A span is where it stands, from one place to
    // another, and what to write there.
    private static function mask_spans(\stdClass $cfg, string $text, array $spans): string
    {
        if ([] === $spans) {
            return $text;
        }

        foreach ($cfg->values as $value) {
            for ($from = strpos($text, $value); false !== $from; $from = strpos($text, $value, $to)) {
                $to = $from + strlen($value);
                $spans[] = [$from, $to, self::mask_value($cfg, $value)];
            }
        }
        usort($spans, fn (array $a, array $b): int => $a[0] <=> $b[0] ?: $b[1] <=> $a[1]);

        $out = '';
        $last = [0, 0, ''];
        foreach ($spans as $span) {
            if ($last[1] <= $span[0]) {
                $out .= $last[2] . substr($text, $last[1], $span[0] - $last[1]);
                $last = $span;
            } elseif ($last[1] < $span[1]) {
                $last = [$last[0], $span[1], $cfg->mask];
            }
        }
        return $out . $last[2] . substr($text, $last[1]);
    }

    private static function link_spans(\stdClass $cfg, array $links, string $text): array
    {
        $spans = [];
        for ($at = 0; 1 === preg_match(self::URL_START, $text, $found, PREG_OFFSET_CAPTURE, $at);) {
            [$start, $from] = $found[0];
            $link = self::link_at($links, $text, $from);
            if (null !== $link) {
                $spans[] = [$from, $from + strlen($link), self::mask_value($cfg, $link)];
            }
            $at = $from + strlen($start);
        }
        return $spans;
    }

    // JSON inside a text: what stands under a sensitive name, and each string that
    // holds JSON or a link in turn. A text need not begin where a string does, so
    // each quote may open one: every second quote belongs to the same reading,
    // which masks a value within another once.
    private static function field_spans(\stdClass $cfg, string $text, int $nest): array
    {
        $spans = [];
        $named = [];
        $alone = $cfg->links['alone'] ?? [];
        $masked = [0, 0];
        $reading = 0;
        for ($at = strpos($text, '"'); false !== $at; $at = strpos($text, '"', max($at + 1, $next - 1))) {
            $next = self::string_end($text, $at);
            $token = substr($text, $at, $next - $at);
            $from = self::field_value($text, $next);
            if ($masked[$reading] <= $from) {
                $named[$token] ??= self::sensitive_key($cfg, self::unquote($token));
                if ($named[$token]) {
                    $to = $masked[$reading] = self::value_end($text, $from);
                    $value = substr($text, $from, $to - $from);
                    if ('' !== $value && 'null' !== $value) {
                        $held = self::unquote($value);
                        $clear = self::quote(null === $held ? $cfg->mask : self::mask_value($cfg, $held));
                        $spans[] = [$from, $to, $clear];
                    }
                }
            }
            $held = 1 === preg_match(self::ESCAPED, $token) ? self::unquote_cut($token) : null;
            $clear = null === $held ? null
                : ($nest < self::MAXNEST ? self::clean_string($cfg, $held, $nest + 1) : $cfg->mask);
            if ($held !== $clear) {
                $spans[] = [$at, $next, self::quote($clear)];
            }
            $link = [] === $alone ? '' : self::between($token);
            if (isset($alone[$link])) {
                $spans[] = [$at + 1, $at + 1 + strlen($link), self::mask_value($cfg, $link)];
            }
            $reading = 1 - $reading;
        }
        return $spans;
    }

    // Where the value of a JSON field begins, for a name that ends at `end`; -1
    // where no value follows it.
    private static function field_value(string $text, int $end): int
    {
        $colon = self::past_space($text, $end);
        return ':' === ($text[$colon] ?? '') ? self::past_space($text, $colon + 1) : -1;
    }

    // What a text states, as JSON does, for each field of these names, however
    // it spells them.
    private static function field_texts(string $text, array $names): array
    {
        $out = [];
        for ($at = strpos($text, '"'); false !== $at; $at = strpos($text, '"', max($at + 1, $next - 1))) {
            $next = self::string_end($text, $at);
            $from = self::field_value($text, $next);
            if (-1 < $from && '"' === ($text[$from] ?? '')
                && in_array(self::unquote(substr($text, $at, $next - $at)), $names, true)) {
                $out[] = self::unquote_cut(substr($text, $from, self::string_end($text, $from) - $from));
            }
        }
        return $out;
    }

    private static function past_space(string $text, int $at): int
    {
        return $at + strspn($text, self::SPACE, $at);
    }

    // Past the JSON string that begins at `at`.
    private static function string_end(string $text, int $at): int
    {
        for ($i = $at + 1; ($i += strcspn($text, '"\\', $i)) < strlen($text); $i += 2) {
            if ('"' === $text[$i]) {
                return $i + 1;
            }
        }
        return strlen($text);
    }

    // Past the JSON value that begins at `at`, a list or a map whole.
    private static function value_end(string $text, int $at): int
    {
        $depth = 0;
        for ($i = $at; ($i += strcspn($text, 0 === $depth ? self::VALUE_END : '"[]{}', $i)) < strlen($text);) {
            $char = $text[$i];
            if ('"' === $char) {
                $i = self::string_end($text, $i);
                if (0 === $depth) {
                    return $i;
                }
            } elseif ('{' === $char || '[' === $char) {
                $run = strspn($text, '{[', $i);
                $depth += $run;
                $i += $run;
            } elseif (0 === $depth) {
                return $i;
            } else {
                $run = min($depth, strspn($text, '}]', $i));
                $depth -= $run;
                $i += $run;
                if (0 === $depth) {
                    return $i;
                }
            }
        }
        return strlen($text);
    }

    // What a JSON string says; null where the text is no whole one.
    private static function unquote(string $token): ?string
    {
        if (strlen($token) < 2 || '"' !== $token[0] || '"' !== $token[-1]) {
            return null;
        }
        $inner = substr($token, 1, -1);
        if (!str_contains($inner, '\\')) {
            return $inner;
        }
        $said = json_decode($token);
        if (is_string($said) || 1 === preg_match(self::NO_JSON, $inner)) {
            return $said;
        }
        // json_decode refuses half of a surrogate pair, and a byte that is no UTF-8.
        return preg_replace_callback(self::ESCAPE, function (array $found): string {
            $char = json_decode('"' . $found[0] . '"');
            if (is_string($char)) {
                return $char;
            }
            $half = hexdec(substr($found[0], 2));
            return "\xed" . chr(0x80 | $half >> 6 & 0x3F) . chr(0x80 | $half & 0x3F);
        }, $inner);
    }

    // As JSON.stringify writes a text, one that json_encode refuses too.
    private static function quote(string $text): string
    {
        $json = json_encode($text, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_LINE_TERMINATORS);
        if (is_string($json)) {
            return $json;
        }
        $said = preg_replace_callback('~[\x00-\x1f"\\\\]|\xed([\xa0-\xbf])([\x80-\xbf])~', fn (array $found): string =>
            1 === strlen($found[0]) ? substr((string)json_encode($found[0]), 1, -1) :
                sprintf('\\u%04x', 0xD000 | (ord($found[1]) & 0x3F) << 6 | ord($found[2]) & 0x3F), $text);
        return '"' . $said . '"';
    }

    // What stands between a string's quotes, the last of which a cut text lacks.
    private static function between(string $token): string
    {
        return substr($token, 1, 1 < strlen($token) && '"' === $token[-1] ? -1 : null);
    }

    // As unquote, for a string that may run past the end of its text.
    private static function unquote_cut(string $token): ?string
    {
        return self::unquote($token) ?? self::unquote($token . '"') ??
            self::unquote(preg_replace(self::CUT, '', $token) . '"');
    }

    private static function sensitive_key(\stdClass $cfg, mixed $key): bool
    {
        if (null === $key || is_int($key)) {
            return false;
        }
        $nk = self::normkey($key);
        foreach ($cfg->keys as $k) {
            if (str_contains($nk, $k)) {
                return true;
            }
        }
        return false;
    }

    // The request body of a point the model marks binary, an encoded body
    // that carries a file, and a response body that is bytes, each with its
    // type. A response read as text does
    // not say how many bytes it was, so it is not sized.
    private static function binary_bodies(?ProjectNameContext $ctx): array
    {
        if (null === $ctx) {
            return [];
        }
        // A string shorter than the registry accepts is not told from
        // ordinary text.
        $min = self::config_of($ctx)->min;
        $known = fn (array $vals): array => array_values(array_filter($vals,
            fn (mixed $v): bool => null !== $v && (!is_string($v) || $min <= strlen($v))));
        $bodies = [];

        $body = $ctx->point['body'] ?? null;
        if (is_array($body) && 'raw' === ($body['kind'] ?? null) && true === ($body['binary'] ?? null)) {
            $media = $body['media'] ?? null;
            $raw = $ctx->sources[ProjectNameMedia::RAW_BODY] ?? $ctx->reqdata[ProjectNameMedia::RAW_BODY] ?? null;
            $bodies[] = [
                'live' => $known([$ctx->spec?->body, $raw,
                    $raw instanceof ProjectNameBinarySource ? $raw->data : null]),
                'type' => is_string($media) ? $media : null,
                'sized' => true,
            ];
        }

        // An encoded multipart body, and a form body that carries a file.
        $kind = is_array($body) ? ($body['kind'] ?? null) : null;
        $files = is_array($body) && is_array($body['fields'] ?? null) && 0 < count(array_filter($body['fields'],
            fn (mixed $f): bool => is_array($f) && true === ($f['binary'] ?? null)));
        if ('multipart' === $kind || ('form' === $kind && $files)) {
            $type = ProjectNameMedia::headerValue($ctx->spec?->headers, 'content-type');
            $bodies[] = [
                'live' => $known([$ctx->spec?->body]),
                'type' => '' === $type ? null : $type,
                'sized' => true,
            ];
        }

        // What a binary handle read into memory travels in its transfer record.
        $read = null === $ctx->transfer ? null : ($ctx->transfer['bytes'] ?? null);
        if (is_string($read)) {
            $bodies[] = ['live' => $known([$read]), 'type' => null, 'sized' => true];
        }

        $response = $ctx->response ?? null;
        $type = ProjectNameMedia::headerValue($response?->headers, 'content-type');
        if (null !== $response &&
            (self::untaken_link($ctx) || ProjectNameMedia::isBinaryResponse($ctx->point ?? null, $type))) {
            $text = $ctx->result?->text ?? null;
            $bodies[] = ['live' => $known([$response->body, $text]), 'type' => '' === $type ? null : $type,
                'sized' => false];
        }

        return array_values(array_filter($bodies, fn (array $bin): bool => 0 < count($bin['live'])));
    }

    // What a link states for itself is a secret of its call once the link is taken, so
    // the text of the answer that holds the link is not shown before.
    private static function untaken_link(ProjectNameContext $ctx): bool
    {
        return is_callable($ctx->transfer['answered'] ?? null) && null !== $ctx->result &&
            null === ($ctx->result->body ?? null);
    }

    // A closed stream is a stream still, which is_resource denies.
    private static function is_stream(mixed $val): bool
    {
        return is_resource($val) || 'resource (closed)' === gettype($val);
    }

    // Bytes are described, never copied (ADR-006): the kind, and the size and
    // media type where they are known. A string is bytes only as a live
    // body; a resource is read once, so a stream.
    private static function describe_binary(mixed $val, array $bins): ?array
    {
        $bin = null;
        foreach ($bins as $b) {
            if (in_array($val, $b['live'], true)) {
                $bin = $b;
                break;
            }
        }
        $desc = null;
        if (is_string($val)) {
            if (null !== $bin) {
                $desc = $bin['sized'] ? [self::BINARY => 'bytes', 'size' => strlen($val)] : [self::BINARY => 'bytes'];
            }
        } elseif (self::is_stream($val) || $val instanceof \Generator || $val instanceof \SplFileObject) {
            $desc = [self::BINARY => 'stream'];
        }
        if (null !== $desc && null !== $bin && null !== $bin['type']) {
            $desc['type'] = $bin['type'];
        }
        return $desc;
    }

    // A plain-data copy of what is about to leave: jsonSerialize is honoured
    // (a context serialises as its record), closures are dropped, cycles are
    // cut, and no live object is shared with the copy - masking the copy
    // must never mask the pipeline's own spec.
    private static function snapshot(
        \stdClass $cfg, array $bin, mixed $val, mixed $key, int $depth, array &$seen
    ): mixed {
        if (null === $val) {
            return null;
        }

        if (is_string($val)) {
            if (self::sensitive_key($cfg, $key)) {
                return self::mask_value($cfg, $val);
            }
            return self::describe_binary($val, $bin) ?? self::clean_string($cfg, $val);
        }

        if ($val instanceof \Closure) {
            return null;
        }

        if (!is_array($val) && !is_object($val)) {
            if (self::sensitive_key($cfg, $key)) {
                return $cfg->mask;
            }
            return self::describe_binary($val, $bin) ?? $val;
        }

        if (self::MAXDEPTH <= $depth) {
            return self::CIRCULAR;
        }

        if (self::sensitive_key($cfg, $key)) {
            return $cfg->mask;
        }

        if (is_array($val)) {
            return self::plain($cfg, $bin, $val, $depth, $seen);
        }

        $stream = self::describe_binary($val, $bin);
        if (null !== $stream) {
            return $stream;
        }

        $id = spl_object_id($val);
        if (in_array($id, $seen, true)) {
            return self::CIRCULAR;
        }

        $seen[] = $id;
        try {
            if ($val instanceof \Throwable) {
                $out = [
                    'message' => self::clean_string($cfg, $val->getMessage()),
                    'stack' => self::clean_string($cfg, $val->getTraceAsString()),
                ];
                foreach (get_object_vars($val) as $k => $v) {
                    if (!($v instanceof \Closure)) {
                        $out[self::clean_name($cfg, $out, $k)] =
                            self::snapshot($cfg, $bin, $v, $k, $depth + 1, $seen);
                    }
                }
                return $out;
            }

            if ($val instanceof \JsonSerializable) {
                $json = $val->jsonSerialize();
                return $json === $val
                    ? self::plain($cfg, $bin, get_object_vars($val), $depth, $seen)
                    : self::snapshot($cfg, $bin, $json, $key, $depth + 1, $seen);
            }

            return self::plain($cfg, $bin, get_object_vars($val), $depth, $seen);
        } finally {
            array_pop($seen);
        }
    }

    private static function plain(\stdClass $cfg, array $bin, array $val, int $depth, array &$seen): array
    {
        $out = [];
        foreach ($val as $k => $v) {
            if (!($v instanceof \Closure)) {
                $out[self::clean_name($cfg, $out, $k)] = self::snapshot($cfg, $bin, $v, $k, $depth + 1, $seen);
            }
        }
        return $out;
    }

    // A registered value used as a property name is masked like any other
    // string; names that mask alike take a counter, so none is lost.
    private static function clean_name(\stdClass $cfg, array|object $out, int|string $key): int|string
    {
        if (!is_string($key)) {
            return $key;
        }
        $name = self::clean_string($cfg, $key);
        $has = fn (string $n): bool => is_array($out) ? array_key_exists($n, $out) : property_exists($out, $n);
        if ($name === $key || !$has($name)) {
            return $name;
        }
        $i = 1;
        while ($has($name . '#' . $i)) {
            $i++;
        }
        return $name . '#' . $i;
    }

    // In place: the message, the public fields, and the trace arguments,
    // which hold every context the failing frames were handed. The previous
    // chain too, since var_export walks it.
    private static function clean_throwable(\stdClass $cfg, array $bin, \Throwable $top): void
    {
        $seen = [];
        for ($err = $top; null !== $err && !in_array(spl_object_id($err), $seen, true);
             $err = $err->getPrevious()) {
            $seen[] = spl_object_id($err);
            self::clean_one($cfg, $bin, $err);
        }
    }

    private static function clean_one(\stdClass $cfg, array $bin, \Throwable $err): void
    {
        $msg = self::clean_string($cfg, $err->getMessage());
        if ($msg !== $err->getMessage()) {
            self::rewrite($err, 'message', $msg);
        }

        // print_r and var_export show the protected code, a string for some
        // drivers.
        $code = $err->getCode();
        $cleancode = is_string($code) ? self::clean_string($cfg, $code) : $code;
        if ($cleancode !== $code) {
            self::rewrite($err, 'code', $cleancode);
        }

        // The base __toString caches its text, raw message and all.
        if ('' !== self::read($err, 'string')) {
            self::rewrite($err, 'string', '');
        }

        $trace = $err->getTrace();
        $stripped = false;
        foreach ($trace as $i => $frame) {
            if (is_array($frame) && array_key_exists('args', $frame)) {
                unset($trace[$i]['args']);
                $stripped = true;
            }
        }
        if ($stripped) {
            self::rewrite($err, 'trace', $trace);
        }

        foreach (get_object_vars($err) as $k => $raw) {
            $v = $raw;
            if (is_string($v)) {
                $v = self::sensitive_key($cfg, $k)
                    ? self::mask_value($cfg, $v) : self::clean_string($cfg, $v);
            } elseif ((is_array($v) || is_object($v) || self::is_stream($v)) && !($v instanceof \Closure)) {
                $seen = [];
                $v = self::snapshot($cfg, $bin, $v, $k, 1, $seen);
            }
            $name = is_string($k) ? self::clean_string($cfg, $k) : $k;
            if ($name === $k) {
                if ($v !== $raw) {
                    $err->$k = $v;
                }
                continue;
            }
            // Only a dynamic property can carry a secret name. Re-adding it
            // may raise a deprecation a handler turns into an exception; the
            // raw name is gone either way.
            unset($err->$k);
            try {
                $err->{self::clean_name($cfg, $err, $k)} = $v;
            } catch (\Throwable $_e) {
            }
        }
    }

    private static function read(\Throwable $err, string $prop): mixed
    {
        $owner = $err instanceof \Exception ? \Exception::class : \Error::class;
        return (new \ReflectionProperty($owner, $prop))->getValue($err);
    }

    // Exception::$message and ::$trace cannot be assigned from outside, and
    // a closure cannot be bound to an internal class, so reflection is the
    // one door to cleaning a thrown error in place.
    private static function rewrite(\Throwable $err, string $prop, mixed $value): void
    {
        $owner = $err instanceof \Exception ? \Exception::class : \Error::class;
        $rp = new \ReflectionProperty($owner, $prop);
        $rp->setValue($err, $value);
    }

    // Whether a named value is a secret (clean_secret): by its name, or since
    // `call` would mask what it holds. Answered with clean off too: a redirect
    // asks, not a diagnostic.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $key
     * @param mixed $value
     * @return bool
     */
    public static function secret(?ProjectNameContext $ctx, mixed $key, mixed $value): bool
    {
        $cfg = self::call_config($ctx);
        return self::sensitive_key($cfg, $key) || (is_string($value) && $value !== self::clean_string($cfg, $value));
    }
}
