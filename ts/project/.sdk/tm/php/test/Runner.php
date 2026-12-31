<?php
declare(strict_types=1);

// ProjectName SDK test runner

class ProjectNameTestRunner
{
    private static array $env = [];

    // The content a file flow moves, by the rule apidef's content fixture pins.
    public static function file_content(string $content, int $size, int $seed): string
    {
        $n = 'text' === $content ? 96 : 256;
        $out = '';
        for ($i = 0; $i < $size; $i++) {
            $k = ($seed + 7 * intdiv($i, 2)) % $n;
            $out .= 'text' === $content ? (95 === $k ? "\n" : chr(32 + $k)) : chr($k);
        }
        return $out;
    }

    public static function load_env_local(): void
    {
        $env_file = __DIR__ . '/../SDKREL/.env.local';
        if (!file_exists($env_file)) {
            return;
        }

        $lines = file($env_file, FILE_IGNORE_NEW_LINES);
        if ($lines === false) {
            return;
        }

        foreach ($lines as $line) {
            $line = trim($line);
            if ($line === '' || str_starts_with($line, '#')) {
                continue;
            }
            $parts = explode('=', $line, 2);
            if (count($parts) !== 2) {
                continue;
            }
            self::$env[trim($parts[0])] = trim($parts[1]);
        }
    }

    public static function getenv(string $key): ?string
    {
        if (isset(self::$env[$key])) {
            return self::$env[$key];
        }
        $val = \getenv($key);
        return $val !== false ? $val : null;
    }

    public static function env_override(array $m): array
    {
        $live = self::getenv('PROJECTENV_TEST_LIVE');
        $override = self::getenv('PROJECTENV_TEST_OVERRIDE');

        if ($live === 'TRUE' || $override === 'TRUE') {
            foreach (array_keys($m) as $key) {
                $envval = self::getenv($key);
                if ($envval !== null && $envval !== '') {
                    $envval = trim($envval);
                    if (str_starts_with($envval, '{')) {
                        $parsed = json_decode($envval, true);
                        if (json_last_error() === JSON_ERROR_NONE) {
                            $m[$key] = $parsed;
                            continue;
                        }
                    }
                    $m[$key] = $envval;
                }
            }
        }

        $explain = self::getenv('PROJECTENV_TEST_EXPLAIN');
        if ($explain !== null && $explain !== '') {
            $m['PROJECTENV_TEST_EXPLAIN'] = $explain;
        }

        return $m;
    }

    public static function entity_list_to_data(array $list): array
    {
        $out = [];
        foreach ($list as $item) {
            if (is_array($item)) {
                $out[] = $item;
            } elseif (is_object($item) && method_exists($item, 'data_get')) {
                $d = $item->data_get();
                if (is_array($d)) {
                    $out[] = $d;
                }
            }
        }
        return $out;
    }

    private static $test_control = null;

    /**
     * Load sdk-test-control.json from this test dir; cache. Returns an
     * empty-skip default if the file is missing or invalid.
     */
    public static function load_test_control(): array
    {
        if (self::$test_control !== null) {
            return self::$test_control;
        }
        $ctrl_path = __DIR__ . '/sdk-test-control.json';
        $default = [
            'version' => 1,
            'test' => ['skip' => [
                'live' => ['direct' => [], 'entityOp' => []],
                'unit' => ['direct' => [], 'entityOp' => []],
            ]],
        ];
        if (!file_exists($ctrl_path)) {
            self::$test_control = $default;
            return self::$test_control;
        }
        $content = file_get_contents($ctrl_path);
        $parsed = json_decode($content, true);
        self::$test_control = is_array($parsed) ? $parsed : $default;
        return self::$test_control;
    }

    /**
     * Check sdk-test-control.json for a skip entry. Returns [skip, reason].
     */
    public static function is_control_skipped(string $kind, string $name, string $mode): array
    {
        $ctrl = self::load_test_control();
        $skip = $ctrl['test']['skip'][$mode] ?? [];
        $items = $skip[$kind] ?? [];
        foreach ($items as $item) {
            if ($kind === 'direct' && ($item['test'] ?? null) === $name) {
                return [true, $item['reason'] ?? null];
            }
            if ($kind === 'entityOp') {
                $key = ($item['entity'] ?? '') . '.' . ($item['op'] ?? '');
                if ($key === $name) {
                    return [true, $item['reason'] ?? null];
                }
            }
        }
        return [false, null];
    }

    /**
     * Extra SDK options every LIVE client is constructed with, read from
     * sdk-test-control.json `test.client.options`.
     *
     * The generated live client knows two things: the base URL (from the
     * spec) and the credential (from the environment). Everything else
     * about how a particular API wants to be talked to - which features to
     * switch on, and with what settings - is a property of THAT API, known
     * to the project and to nothing in the toolchain.
     *
     * Merged UNDER the generated fields, so the suite's own
     * base/apikey/server values win: this ADDS to the live client, it does
     * not redirect it.
     *
     * Reserved fields are stripped HERE rather than at each merge site: the
     * generated array only names a field when the model calls for one, so a
     * "base" in this block would face no competing value and would silently
     * redirect the whole suite - credential included - to another host.
     */
    private const LIVE_RESERVED = ['base', 'path', 'server', 'apikey', 'token', 'username', 'password',
        'key', 'prefix', 'suffix', 'secret'];

    public static function live_client_options(): array
    {
        $ctrl = self::load_test_control();
        $opts = $ctrl['test']['client']['options'] ?? null;
        if (!is_array($opts)) {
            return [];
        }
        $out = [];
        foreach ($opts as $k => $v) {
            if (!in_array($k, self::LIVE_RESERVED, true)) {
                $out[$k] = $v;
            }
        }
        return $out;
    }

    /** Per-test live pacing delay (ms); default 500. */
    public static function live_delay_ms(): int
    {
        $ctrl = self::load_test_control();
        $v = $ctrl['test']['live']['delayMs'] ?? null;
        if (is_int($v) && $v >= 0) {
            return $v;
        }
        return 500;
    }

    /**
     * A live check that did not pass, as main.kit.test.live.strict decides:
     * strict fails the test, lenient skips it with the same reason.
     */
    public static function live_miss(bool $strict, string $reason): void
    {
        if ($strict) {
            \PHPUnit\Framework\Assert::fail($reason);
        }
        \PHPUnit\Framework\Assert::markTestSkipped($reason);
    }

    /** An account holding no record for the test to read skips either way. */
    public static function live_empty(string $reason): void
    {
        \PHPUnit\Framework\Assert::markTestSkipped($reason);
    }

    /** A live list response's records: the body, or the first list an envelope holds. */
    public static function live_list($data): ?array
    {
        if (is_array($data) && array_is_list($data)) {
            return $data;
        }
        if (is_array($data)) {
            foreach ($data as $value) {
                if (is_array($value) && array_is_list($value)) {
                    return $value;
                }
            }
        }
        return null;
    }

    /** A live response for a message: the SDK's error, or its status and content type. */
    public static function live_describe(array $result): string
    {
        $err = $result["err"] ?? null;
        if ($err instanceof \Throwable) {
            return $err->getMessage();
        }
        if (!empty($err)) {
            return is_string($err) ? $err : json_encode($err);
        }
        $type = null;
        foreach (($result["headers"] ?? []) as $k => $v) {
            if (strtolower((string)$k) === "content-type") {
                $type = trim(explode(";", (string)$v)[0]);
            }
        }
        return "HTTP " . ($result["status"] ?? "none") . ($type ? " " . $type : "");
    }

    /**
     * The record a create-less flow reads live: the first its list returns,
     * put where the flow reads the fixture's existing records. A record with
     * no value in the identity field takes the fallback identity.
     */
    public static function live_existing(array &$setup, bool $strict, string $name, callable $list,
        string $field, $fallback): void
    {
        $found = null;
        try {
            $found = $list();
        } catch (\Throwable $e) {
            self::live_miss($strict, "Live list discovery failed: " . $e->getMessage());
        }
        if (!is_array($found)) {
            self::live_miss($strict, "Live list discovery returned no list");
        }
        if (0 === count($found)) {
            self::live_empty("The account has no $name record to load");
        }
        $first = $found[0];
        $record = (is_object($first) && method_exists($first, 'data_get')) ? $first->data_get() : $first;
        if (!is_array($record) || null === ($record[$field] ?? null)) {
            if (null === $fallback) {
                self::live_miss($strict, "Live entity test blocked: the listed $name record has no $field, "
                    . "and neither *_ENTID nor the load route's example gives one");
            }
            $record = is_array($record) ? $record : [];
            $record[$field] = $fallback;
        }
        $setup["data"]["existing"][$name] = ["live01" => $record];
    }

    /**
     * Identities compared by their string forms: a route parameter's
     * value is a string where the record may hold a number.
     */
    public static function live_same_id($a, $b): bool
    {
        if (null === $a || null === $b) {
            return null === $a && null === $b;
        }
        return self::live_id_str($a) === self::live_id_str($b);
    }

    private static function live_id_str($v): string
    {
        if (is_bool($v)) {
            return $v ? 'true' : 'false';
        }
        if (is_float($v) && is_finite($v) && floor($v) == $v && abs($v) < PHP_INT_MAX) {
            return (string)(int)$v;
        }
        return is_scalar($v) ? (string)$v : json_encode($v);
    }

    /** Sleeps test.live.delayMs before a live request. */
    public static function live_pace(): void
    {
        usleep(self::live_delay_ms() * 1000);
    }

    /** In a lenient live run a failing check skips, observing the live API. */
    public static function live_observe(\Throwable $e, array $setup, bool $strict): void
    {
        if ($strict || empty($setup["live"]) || $e instanceof \PHPUnit\Framework\SkippedTest) {
            throw $e;
        }
        \PHPUnit\Framework\Assert::markTestSkipped("live run, main.kit.test.live.strict is false: " . $e->getMessage());
    }

    // Each option the model sets elsewhere than the generator, deepest first:
    // from where to where, or back.
    private static function moves(bool $back): array
    {
        $out = [];
        foreach (ProjectNameSchema::option() as $entry) {
            if (isset($entry['home'])) {
                $out[] = $back ? [$entry['path'], $entry['home']] : [$entry['home'], $entry['path']];
            }
        }
        usort($out, fn (array $a, array $b): int =>
            substr_count($b[0], '.') <=> substr_count($a[0], '.'));
        return $out;
    }

    // A name that a provider's rows do not hold yet: they are keyed by name, and two
    // endpoints of one operation give one.
    public static function rowName(array $rows, string $name): string
    {
        for ($n = 2, $free = $name; isset($rows[$free]); $n++) {
            $free = "{$name} ({$n})";
        }
        return $free;
    }

    /**
     * Options a test writes at the generator's paths, at this SDK's model
     * paths, with each one this SDK requires that the test leaves out.
     */
    public static function atPath(mixed $opts): mixed
    {
        return self::filled(self::cleared(self::asGiven($opts)));
    }

    /** The same with nothing added: for a test whose subject is an option left out. */
    public static function asGiven(mixed $opts): mixed
    {
        return self::moved($opts, self::moves(false));
    }

    // Options less each retired one they only clear, which this SDK refuses in any form.
    private static function cleared(mixed $opts): mixed
    {
        $retired = array_filter(ProjectNameSchema::option(), fn (array $entry): bool => isset($entry['retired']));
        return [] === $retired ? $opts : self::changed($opts, function (array &$out) use ($retired): void {
            foreach ($retired as $entry) {
                if (in_array(self::walk($out, $entry['path']), [false, ''], true)) {
                    self::take($out, explode('.', $entry['path']));
                }
            }
        });
    }

    /** Options this SDK hands back, where the generator sets them. */
    public static function atHome(mixed $opts): mixed
    {
        return self::moved($opts, self::moves(true));
    }

    public static function homeOf(string $path): string
    {
        return self::renamed($path, self::moves(true));
    }

    // The option ids a scheme binds, a key or user slot before a secret.
    private const SLOTS = ['key', 'token', 'user', 'id', 'pass', 'secret'];

    /** A scheme's options by slot, the credential's slot first. */
    public static function slotIds(mixed $scheme): array
    {
        $slots = is_array($scheme) ? ($scheme['slot'] ?? null) : null;
        if (!is_array($slots)) {
            return [];
        }
        $rank = fn ($slot): int => false === ($i = array_search($slot, self::SLOTS, true)) ? -1 : $i;
        $order = array_map('strval', array_keys($slots));
        usort($order, fn (string $a, string $b): int => $rank($a) <=> $rank($b));
        return array_map(fn (string $slot) => $slots[$slot], $order);
    }

    private static ?array $names = null;

    /** The option ids the first set binds, a key or user slot before a secret. */
    private static function bound(): array
    {
        $config = ProjectNameConfig::shared_config();
        $first = ($config['sets'] ?? [])[0] ?? null;
        return is_array($first) ? self::setIds($first) : self::slotIds(($config['schemes'] ?? [])[0] ?? null);
    }

    /**
     * Each option by its id, and each active one by each path it was set at:
     * a former path several options list names the one the first set binds,
     * else the first. Built on first use, as the config is.
     */
    private static function names(): array
    {
        if (null !== self::$names) {
            return self::$names;
        }
        $bound = self::bound();
        $entries = [];
        $byname = [];
        foreach (ProjectNameSchema::option() as $id => $entry) {
            $entry['id'] = (string) $id;
            $entries[] = $entry;
            $byname[$entry['id']] = $entry;
        }
        $claimed = $entries;
        $order = fn (array $e): array => [in_array($e['id'], $bound, true) ? 0 : 1, (int) $e['slot']];
        usort($claimed, fn (array $a, array $b): int => $order($a) <=> $order($b));
        foreach ($claimed as $entry) {
            foreach (true === $entry['active'] ? $entry['was'] ?? [] : [] as $was) {
                if (true !== ($byname[$was]['active'] ?? null)) {
                    $byname[$was] = $entry;
                }
            }
        }
        $names = array_map('strval', array_keys($byname));
        // The earlier names a message can quote: camel-cased or dotted, never a word.
        $quoted = array_values(array_filter($names, fn (string $n): bool =>
            $n !== $byname[$n]['id'] && 1 === preg_match('/[A-Z.]/', $n)));
        usort($quoted, fn (string $a, string $b): int => [-strlen($a), $a] <=> [-strlen($b), $b]);
        // A feature's option by the key its source reads, where no id or former path names it.
        $bykey = [];
        foreach ($entries as $entry) {
            if (true === $entry['active'] && isset($entry['feature'])) {
                $key = 'feature.' . $entry['feature'] . '.' . $entry['key'];
                if (!array_key_exists($key, $byname)) {
                    $bykey[$key] = $entry['id'];
                }
            }
        }
        return self::$names = [
            'entries' => $entries,
            'byname' => $byname,
            'names' => $names,
            'quoted' => $quoted,
            'bykey' => $bykey,
        ];
    }

    /**
     * Where this SDK sets an option a test names by its id or by a path it
     * was set at. A name no option has, beneath one that has, follows it.
     */
    public static function pathOf(string $name): string
    {
        $table = self::names();
        $head = null;
        foreach ($table['names'] as $n) {
            if (($name === $n || str_starts_with($name, $n . '.'))
                && (null === $head || strlen($n) > strlen($head))) {
                $head = $n;
            }
        }
        return null === $head ? self::renamed($name, self::moves(false))
            : $table['byname'][$head]['path'] . substr($name, strlen($head));
    }

    private static function renamed(string $path, array $moves): string
    {
        $found = null;
        foreach ($moves as [$from, $to]) {
            if (($path === $from || str_starts_with($path, $from . '.'))
                && (null === $found || strlen($from) > strlen($found[0]))) {
                $found = [$from, $to];
            }
        }
        return null === $found ? $path : $found[1] . substr($path, strlen($found[0]));
    }

    private static function plain(mixed $val): bool
    {
        return is_array($val) && ([] === $val || !array_is_list($val));
    }

    // Each value leaves the maps it emptied and merges into a map already at
    // its new path.
    private static function moved(mixed $opts, array $moves): mixed
    {
        return [] === $moves ? $opts : self::changed($opts, function (array &$out) use ($moves): void {
            foreach ($moves as [$from, $to]) {
                [$found, $val] = self::take($out, explode('.', $from));
                if ($found) {
                    self::put($out, explode('.', $to), $val);
                }
            }
        });
    }

    /**
     * Options at their paths, with the example of each required one a live
     * client lacks but those at $left: a feature's only where they, or the
     * model, turn the feature on, and for the scheme the set their own
     * credential chooses.
     */
    public static function filled(mixed $opts, ?string ...$left): mixed
    {
        // The options the model requires, each with the value a test that leaves it out gives.
        $asked = array_filter(ProjectNameSchema::option(), fn (array $entry): bool => isset($entry['example']));
        return [] === $asked ? $opts : self::changed($opts ?? [], function (array &$out) use ($asked, $left): void {
            foreach (['test.active', 'feature.test.active'] as $id) {
                if (true === self::walk($out, self::pathOf($id))) {
                    return;
                }
            }
            foreach ($asked as $id => $entry) {
                if (!in_array($entry['path'], $left, true) && self::vacant($out, $entry['path'])
                    && (!isset($entry['feature']) || self::turnedOn($out, $entry['feature']))) {
                    $name = 'auth.scheme' === $id ? (self::setOf($out)['name'] ?? '') : '';
                    self::put($out, explode('.', $entry['path']), '' === $name ? $entry['example'] : $name);
                }
            }
        });
    }

    // Whether a value put at a path would replace none.
    private static function vacant(mixed $node, string $path): bool
    {
        foreach (explode('.', $path) as $key) {
            if (!self::plain($node)) {
                return false;
            }
            if (!array_key_exists($key, $node)) {
                return true;
            }
            $node = $node[$key];
        }
        return false;
    }

    // The options of a client that sets none, read once.
    private static ?array $started = null;

    public static function turnedOn(array $opts, string $name): bool
    {
        $path = self::pathOf('feature.' . $name . '.active');
        return true === (self::walk($opts, $path)
            ?? self::walk(self::$started ??= ProjectNameSDK::test()->options, $path));
    }

    // A copy of options, changed while a feature list is the map it names.
    private static function changed(mixed $opts, callable $change): mixed
    {
        if (!self::plain($opts)) {
            return $opts;
        }
        $out = $opts;
        $named = fn ($item) => is_array($item) && is_string($item['name'] ?? null);
        $list = is_array($out['feature'] ?? null) && [] !== $out['feature'] && array_is_list($out['feature'])
            ? $out['feature'] : null;
        if (null !== $list) {
            $out['feature'] = [];
            foreach (array_filter($list, $named) as $item) {
                $rest = $item;
                unset($rest['name']);
                $out['feature'][$item['name']] = $rest;
            }
        }
        $change($out);
        if (null !== $list) {
            $fmap = self::plain($out['feature'] ?? null) ? $out['feature'] : [];
            $names = array_map(fn ($item) => $item['name'], array_filter($list, $named));
            $out['feature'] = array_map(fn ($item) => $named($item)
                ? array_merge(['name' => $item['name']],
                    is_array($fmap[$item['name']] ?? null) ? $fmap[$item['name']] : [])
                : $item, $list);
            foreach ($fmap as $name => $rest) {
                if (!in_array((string) $name, $names, true)) {
                    $out['feature'][] = array_merge(['name' => (string) $name], is_array($rest) ? $rest : []);
                }
            }
        }
        return $out;
    }

    // The value at the keys, taken out with each map it leaves empty: [found, value].
    private static function take(array &$node, array $keys): array
    {
        $key = array_shift($keys);
        if (!array_key_exists($key, $node)) {
            return [false, null];
        }
        if ([] === $keys) {
            $val = $node[$key];
            unset($node[$key]);
            return [true, $val];
        }
        if (!self::plain($node[$key])) {
            return [false, null];
        }
        $taken = self::take($node[$key], $keys);
        if ($taken[0] && [] === $node[$key]) {
            unset($node[$key]);
        }
        return $taken;
    }

    private static function put(array &$node, array $keys, mixed $val): void
    {
        $key = array_shift($keys);
        if ([] === $keys) {
            $node[$key] = self::plain($node[$key] ?? null) && self::plain($val)
                ? array_replace($val, $node[$key]) : $val;
            return;
        }
        if (!self::plain($node[$key] ?? null)) {
            $node[$key] = [];
        }
        self::put($node[$key], $keys, $val);
    }

    /**
     * A client with features of a test's own, given as `extend`. Where this
     * SDK retires that option, each active one joins the client after
     * construction, at the end of its features, as the constructor would
     * have added it.
     */
    public static function extendedClient(array $opts): ProjectNameSDK
    {
        $placed = self::atPath($opts);
        $extend = $placed['extend'] ?? null;
        if (null === (ProjectNameSchema::option()['extend']['retired'] ?? null) || !is_array($extend)) {
            return new ProjectNameSDK($placed);
        }
        unset($placed['extend']);
        $client = new ProjectNameSDK($placed);
        $root = $client->get_root_ctx();
        $utility = $client->get_utility();
        foreach ($extend as $f) {
            if (!is_object($f) || !method_exists($f, 'get_name')) {
                continue;
            }
            $active = ProjectNameOption::featureOption($root, $f->get_name(), 'active');
            $own = method_exists($f, 'get_active') ? $f->get_active() : ($f->active ?? null);
            if (true === $active || (null === $active && true === $own)) {
                ($utility->feature_add)($root, $f);
                // A php feature wraps the transport in init, so it is initialised as
                // the constructor initialises it.
                ($utility->feature_init)($root, $f);
            }
        }
        return $client;
    }

    /** A value at a dotted path, merged with a map already there unless it replaces it. */
    public static function place(array &$node, string $path, mixed $value, bool $replace = false): void
    {
        $keys = explode('.', $path);
        $last = array_pop($keys);
        $here = &$node;
        foreach ($keys as $key) {
            if (!self::plain($here[$key] ?? null)) {
                $here[$key] = [];
            }
            $here = &$here[$key];
        }
        $old = $here[$last] ?? null;
        $here[$last] = !$replace && self::plain($old) && self::plain($value)
            ? array_replace($old, $value) : $value;
    }

    public static function walk(mixed $node, string $path): mixed
    {
        foreach (explode('.', $path) as $key) {
            $node = $node instanceof \stdClass ? get_object_vars($node) : $node;
            if (!is_array($node)) {
                return null;
            }
            $node = $node[$key] ?? null;
        }
        return $node;
    }

    public static function present(mixed $node, string $path): bool
    {
        foreach (explode('.', $path) as $key) {
            $node = $node instanceof \stdClass ? get_object_vars($node) : $node;
            if (!is_array($node) || !array_key_exists($key, $node)) {
                return false;
            }
            $node = $node[$key];
        }
        return true;
    }

    /** The options giving a scheme (the first set's by default) `value` and `second` by slot. */
    public static function credential(mixed $value, mixed $second = null, ?array $scheme = null): array
    {
        $ids = null === $scheme ? self::bound() : self::slotIds($scheme);
        $opts = [];
        foreach (array_slice($ids, 0, 2) as $i => $id) {
            $val = 0 === $i ? $value : $second;
            if (null !== $val) {
                self::place($opts, self::settingPath($id), $val);
            }
        }
        return $opts;
    }

    public static function settingPath(string $id): string
    {
        $entry = ProjectNameSchema::option()[$id] ?? [];
        return $entry['home'] ?? $entry['path'] ?? $id;
    }

    // An empty array is a list: JSON's empty map decodes to one too.
    public static function kind(mixed $val): string
    {
        return match (true) {
            null === $val => 'null',
            is_array($val) && array_is_list($val) => 'list',
            is_array($val) || $val instanceof \stdClass => 'map',
            is_bool($val) => 'boolean',
            is_int($val) || is_float($val) => 'number',
            is_string($val) => 'string',
            default => 'other',
        };
    }

    public static function number(mixed $val): mixed
    {
        if (!(is_int($val) || is_float($val) || (is_string($val) && is_numeric($val)))) {
            return $val;
        }
        $num = (float) $val;
        return is_finite($num) && floor($num) === $num ? (int) $num : $num;
    }

    /**
     * A corpus value in a former form, given to `into` in today's; true where
     * it was one. A map holding keys no option has replaced a scalar: a
     * number sets each leaf; a string sets a list of its comma-separated
     * parts, or a number; null switches it off.
     */
    private static function former(string $name, mixed $value, callable $into): bool
    {
        $table = self::names();
        $vkind = self::kind($value);
        $mapped = 'map' !== $vkind;
        foreach ($mapped ? [] : array_keys((array) $value) as $key) {
            $none = true;
            foreach ($table['names'] as $n) {
                if ($n === $name . '.' . $key || str_starts_with($n, $name . '.' . $key . '.')) {
                    $none = false;
                    break;
                }
            }
            if ($none) {
                $mapped = true;
                break;
            }
        }
        $entry = null;
        foreach ($table['entries'] as $e) {
            if (is_array($e['earlier'] ?? null) && in_array($e['earlier']['at'], [$name, self::pathOf($name)], true)
                && $vkind === $e['earlier']['from'] && $mapped) {
                $entry = $e;
                break;
            }
        }
        if (null === $entry) {
            return false;
        }
        if ('option_moved' === $entry['earlier']['code']) {
            $into($entry['id'], $value);
        } elseif ('null' === $vkind) {
            $into($name . '.active', false);
        } elseif ($entry['id'] !== $name) {
            foreach ($table['entries'] as $e) {
                if (true === $e['active'] && str_starts_with($e['id'], $name . '.')) {
                    $into($e['id'], $value);
                }
            }
        } else {
            $into($entry['id'], is_array($entry['default'] ?? null)
                ? array_values(array_filter(array_map('trim', explode(',', (string) $value)),
                    fn (string $part): bool => '' !== $part))
                : self::number($value));
        }
        return true;
    }

    /**
     * The options a corpus case writes, where this SDK sets them: by id or
     * former path, in today's form, less any it does not take, a retired one
     * among them. A feature's options in the array form of `feature` stay in
     * its entry.
     */
    public static function translated(mixed $opts): array
    {
        $table = self::names();
        $out = [];
        $visit = function (array $node, string $prefix, callable $into) use (&$visit, $table): void {
            foreach ($node as $key => $value) {
                $name = '' === $prefix ? (string) $key : $prefix . '.' . $key;
                if (self::former($name, $value, $into)) {
                    continue;
                }
                $deeper = false;
                if (is_array($value) && [] !== $value && !array_is_list($value)) {
                    foreach ($table['names'] as $n) {
                        if (str_starts_with($n, $name . '.')) {
                            $deeper = true;
                            break;
                        }
                    }
                }
                if ($deeper) {
                    $visit($value, $name, $into);
                } elseif (false !== ($table['byname'][$name]['active'] ?? null)) {
                    $into($name, $value);
                }
            }
        };
        $at = fn (string $name): string => self::pathOf($table['bykey'][$name] ?? $name);
        $opts = is_array($opts) ? $opts : [];
        $feature = is_array($opts['feature'] ?? null) && array_is_list($opts['feature']) ? $opts['feature'] : null;
        $rest = $opts;
        if (null !== $feature) {
            unset($rest['feature']);
        }
        $visit($rest, '', function (string $name, mixed $value) use (&$out, $at): void {
            self::place($out, $at($name), $value);
        });
        if (null !== $feature) {
            $own = self::pathOf('feature') . '.';
            $entries = [];
            foreach ($feature as $item) {
                if (!is_array($item) || !is_string($item['name'] ?? null)) {
                    $entries[] = $item;
                    continue;
                }
                $fentry = ['name' => $item['name']];
                $block = $own . $item['name'] . '.';
                $into = function (string $key, mixed $value) use (&$fentry, &$out, $block, $at): void {
                    $path = $at($key);
                    if (str_starts_with($path, $block)) {
                        self::place($fentry, substr($path, strlen($block)), $value);
                    } else {
                        self::place($out, $path, $value);
                    }
                };
                $given = $item;
                unset($given['name']);
                $visit($given, 'feature.' . $item['name'], $into);
                $entries[] = $fentry;
            }
            self::place($out, self::pathOf('feature'), $entries, true);
        }
        return $out;
    }

    /** A message naming an option by a former name, renamed as this SDK sets it. */
    public static function renamedText(string $text): string
    {
        $table = self::names();
        foreach ($table['quoted'] as $name) {
            $path = $table['byname'][$name]['path'];
            $text = preg_replace_callback('/(?<![\w.$])' . preg_quote($name, '/') . '(?![\w$])/',
                fn () => $path, $text);
        }
        return $text;
    }

    /**
     * The set a client of these options (at their paths) uses. A set is
     * chosen by the values its records hold too.
     */
    public static function setOf(?array $opts = null): ?array
    {
        $opts = $opts ?? [];
        $sets = ProjectNameConfig::shared_config()['sets'] ?? [];
        $ids = ['auth.active', 'auth.scheme', 'server.name', 'base'];
        foreach ($sets as $set) {
            foreach ($set['scheme'] ?? [] as $s) {
                foreach (is_array($s['slot'] ?? null) ? $s['slot'] : [] as $id) {
                    $ids[] = $id;
                }
            }
        }
        $scope = [];
        foreach (array_unique($ids) as $id) {
            $path = self::pathOf($id);
            if (self::present($opts, $path)) {
                self::place($scope, $path, self::walk($opts, $path));
            }
        }
        $name = self::walk(ProjectNameSDK::test(null, $scope)->options, self::pathOf('auth.scheme'));
        foreach ($sets as $set) {
            if (null !== $name && $name === ($set['name'] ?? null)) {
                return $set;
            }
        }
        return null;
    }

    /** The scheme of a set of one a client of these options uses. */
    public static function schemeOf(?array $opts = null): ?array
    {
        $set = self::setOf($opts);
        if (1 !== count($set['scheme'] ?? [])) {
            return null;
        }
        foreach (ProjectNameConfig::shared_config()['schemes'] ?? [] as $scheme) {
            if (($set['scheme'][0]['name'] ?? null) === ($scheme['name'] ?? null)) {
                return $scheme;
            }
        }
        return null;
    }

    /** Whether a client of these options would sign. */
    public static function signs(?array $opts = null): bool
    {
        foreach (self::setOf($opts)['scheme'] ?? [] as $s) {
            if ('hmac' === ($s['kind'] ?? null)) {
                return true;
            }
        }
        return false;
    }

    /** A set's options, scheme by scheme; of a scheme that refreshes its token, the token. */
    public static function setIds(?array $set): array
    {
        $ids = [];
        foreach ($set['scheme'] ?? [] as $scheme) {
            $each = in_array($scheme['kind'] ?? null, ['client', 'refresh'], true)
                ? [$scheme['slot']['token'] ?? null] : self::slotIds($scheme);
            foreach ($each as $id) {
                if (is_string($id) && !in_array($id, $ids, true)) {
                    $ids[] = $id;
                }
            }
        }
        return $ids;
    }

    // The kinds of scheme that place a credential, and those that send it as given.
    public const PLACING = ['apikey', 'bearer', 'basic'];
    public const RAW = ['apikey', 'bearer'];

    /**
     * A test of where the credential goes needs a scheme of one of `kinds`,
     * sent alone: options whose client would use another set, or that give
     * only another scheme's records, are pinned to the first such scheme
     * placing it where the primary does, each credential at the option of
     * its slot by position; null where there is none.
     */
    public static function keyed(?array $opts = null, array $kinds = self::PLACING): ?array
    {
        $opts = $opts ?? [];
        $config = ProjectNameConfig::shared_config();
        $schemes = $config['schemes'] ?? [];
        $set = self::setOf($opts);
        if (null === $set) {
            return $opts;
        }
        $chosen = self::schemeOf($opts);
        $own = null === $chosen ? self::setIds($set) : self::slotIds($chosen);
        $table = ProjectNameSchema::option();
        $held = fn (string $id): bool => self::present($opts, $table[$id]['path']);
        $given = null;
        if ([] === array_filter($own, $held)) {
            foreach ($config['sets'] ?? [] as $each) {
                foreach ($each['scheme'] ?? [] as $s) {
                    if (null === $given && in_array($s['kind'] ?? null, $kinds, true)
                        && [] !== array_filter(self::slotIds($s), $held)) {
                        $given = $s;
                    }
                }
            }
        }
        if (in_array($chosen['kind'] ?? null, $kinds, true) && null === $given) {
            return $opts;
        }
        $alone = [];
        foreach ($config['sets'] ?? [] as $each) {
            if (1 === count($each['scheme'] ?? [])) {
                $alone[] = $each['scheme'][0]['name'] ?? null;
            }
        }
        $where = fn ($s): string => (is_array($s) && is_array($s['auth'] ?? null)
            ? ($s['auth']['in'] ?? null) : null) ?? 'header';
        $scheme = null;
        foreach ($schemes as $s) {
            if (in_array($s['name'] ?? null, $alone, true) && in_array($s['kind'] ?? null, $kinds, true)
                && $where($s) === $where($schemes[0] ?? null)) {
                $scheme = $s;
                break;
            }
        }
        if (null === $scheme) {
            return null;
        }
        $out = $opts;
        $to = self::slotIds($scheme);
        $values = [];
        foreach (null === $given ? $own : self::slotIds($given) as $id) {
            $values[] = self::take($out, explode('.', $table[$id]['path']));
        }
        self::place($out, self::pathOf('auth.scheme'), $scheme['name']);
        foreach ($values as $i => [$found, $value]) {
            if ($found && $i < count($to)) {
                self::place($out, $table[$to[$i]]['path'], $value);
            }
        }
        return $out;
    }

    // Why a test of where the credential goes skips: no scheme places one
    // alone where the client signs or sends several, or each encodes the key
    // a raw case sends as given.
    public const UNKEYED = 'a client of these options signs or sends several credentials, and this SDK declares no scheme '
        . 'placing one alone where its primary does';
    public const UNRAW = 'this SDK declares no scheme sending a key as given where its primary '
        . 'places one';

    /**
     * A client that would sign is refused while the signer is off, so where
     * this SDK carries the signer these options switch it on, as a caller
     * would.
     */
    public static function signed(?array $opts = null): array
    {
        $opts = $opts ?? [];
        if (!array_key_exists('hmac', ProjectNameConfig::shared_config()['feature'] ?? [])
            || !self::signs($opts)) {
            return $opts;
        }
        $feature = self::plain($opts['feature'] ?? null) ? $opts['feature'] : [];
        $hmac = self::plain($feature['hmac'] ?? null) ? $feature['hmac'] : [];
        $feature['hmac'] = array_merge($hmac, ['active' => true]);
        $opts['feature'] = $feature;
        return $opts;
    }

    /** Every endpoint of these operations, entity by entity. */
    private static function endpoints(array $opnames): array
    {
        $entities = (array)(ProjectNameConfig::shared_config()['entity'] ?? []);
        ksort($entities);
        $out = [];
        foreach ($entities as $entity => $def) {
            foreach ($opnames as $op) {
                foreach ($def['op'][$op]['points'] ?? [] as $point) {
                    $out[] = [(string)$entity, $op, $point];
                }
            }
        }
        return $out;
    }

    /**
     * What this SDK can be asked: its lists and loads, or its writes where it
     * declares neither.
     */
    public static function askable(): array
    {
        return self::endpoints(['list', 'load']) ?: self::endpoints(['remove', 'update', 'patch', 'create']);
    }

    // Why a test that calls an operation skips.
    public const UNCALLED = 'this SDK declares no operation to call';

    private const SAMPLE = ['INTEGER' => 1, 'NUMBER' => 1, 'BOOLEAN' => true];

    /**
     * What a call has to give an endpoint: each argument it requires, by its
     * type, any other name that chooses the endpoint but one the client
     * sends, and its action.
     */
    public static function neededArgs(array $point): array
    {
        $declared = $point['args'] ?? [];
        $routed = array_merge($declared['query'] ?? [], $declared['header'] ?? [], $declared['cookie'] ?? []);
        $args = array_fill_keys(
            array_diff($point['select']['exist'] ?? [], array_column($routed, 'name')), 'x01');
        foreach (array_merge($declared['params'] ?? [], $routed) as $arg) {
            if (true === ($arg['reqd'] ?? null)) {
                $type = is_string($arg['type'] ?? null) ? preg_replace('/[^A-Z]/', '', $arg['type']) : '';
                $args[$arg['name']] = self::SAMPLE[$type] ?? 'x01';
            }
        }
        $action = $point['select']['$action'] ?? null;
        return null === $action ? $args : array_merge($args, ['$action' => $action]);
    }

    /**
     * The calls of a client that can reach the API, each to be run with what
     * its endpoint needs. An operation the config declares and no accessor
     * answers is an error.
     */
    public static function calls(ProjectNameSDK $client): array
    {
        $found = [];
        foreach (preg_grep('/^[A-Z]/', get_class_methods($client)) as $accessor) {
            try {
                $found[$client->$accessor()->get_name()] = $accessor;
            } catch (\Throwable $e) {
                continue;
            }
        }
        return array_map(function (array $one) use ($client, $found): callable {
            [$entity, $op, $point] = $one;
            $accessor = $found[$entity] ?? null;
            if (null === $accessor || !method_exists($client->$accessor(), $op)) {
                throw new \LogicException("no accessor of this client answers {$entity}.{$op}");
            }
            return fn () => $client->$accessor()->$op(self::neededArgs($point));
        }, self::askable());
    }
}

// Aliases for test convenience.
class_alias('ProjectNameTestRunner', 'Runner');
class_alias('ProjectNameHelpers', 'Helpers');
class_alias('Voxgig\Struct\Struct', 'Vs');

// Filter array of maps by matching key-value criteria.
function sdk_select(array $list, array $criteria): array
{
    $out = [];
    foreach ($list as $item) {
        if (!is_array($item)) continue;
        $match = true;
        foreach ($criteria as $k => $v) {
            if (!isset($item[$k]) || $item[$k] !== $v) {
                $match = false;
                break;
            }
        }
        if ($match) $out[] = $item;
    }
    return $out;
}
