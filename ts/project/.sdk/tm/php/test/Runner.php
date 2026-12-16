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
    public static function live_client_options(): array
    {
        $ctrl = self::load_test_control();
        $opts = $ctrl['test']['client']['options'] ?? null;
        if (!is_array($opts)) {
            return [];
        }
        $reserved = ['base', 'prefix', 'suffix', 'server', 'apikey', 'secret'];
        $out = [];
        foreach ($opts as $k => $v) {
            if (!in_array($k, $reserved, true)) {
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

    /** Options a test writes at the generator's paths, at this SDK's model paths. */
    public static function atPath(mixed $opts): mixed
    {
        return self::moved($opts, self::moves(false));
    }

    /** Options this SDK hands back, where the generator sets them. */
    public static function atHome(mixed $opts): mixed
    {
        return self::moved($opts, self::moves(true));
    }

    /** Where this SDK's model sets what the generator sets at a path, and back. */
    public static function pathOf(string $home): string
    {
        return self::renamed($home, self::moves(false));
    }

    public static function homeOf(string $path): string
    {
        return self::renamed($path, self::moves(true));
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
    // its new path. A feature list is moved as the map it names.
    private static function moved(mixed $opts, array $moves): mixed
    {
        if ([] === $moves || !self::plain($opts)) {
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
        foreach ($moves as [$from, $to]) {
            [$found, $val] = self::take($out, explode('.', $from));
            if ($found) {
                self::put($out, explode('.', $to), $val);
            }
        }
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

    public const UNKEYED = 'a client of these options signs, and this SDK declares no scheme '
        . 'placing a credential where its primary does';

    /**
     * Whether a client of these options would sign: its scheme is one the
     * hmac feature signs with.
     */
    public static function signs(?array $opts = null): bool
    {
        $scope = array_intersect_key($opts ?? [], array_flip(['auth', 'server', 'base']));
        $held = self::atHome(ProjectNameSDK::test(null, self::atPath($scope))->options_map());
        $name = is_array($held['auth'] ?? null) ? ($held['auth']['scheme'] ?? null) : null;
        foreach (ProjectNameConfig::shared_config()['schemes'] ?? [] as $scheme) {
            if ($name === ($scheme['name'] ?? null)) {
                return 'hmac' === ($scheme['kind'] ?? null);
            }
        }
        return false;
    }

    /**
     * A test of where the credential goes needs a scheme that places one.
     * Where a client of these options would sign, they are pinned to the
     * first declared scheme placing a key where the primary does; null where
     * there is none.
     */
    public static function keyed(?array $opts = null): ?array
    {
        $opts = $opts ?? [];
        if (!self::signs($opts)) {
            return $opts;
        }
        $config = ProjectNameConfig::shared_config();
        $where = fn ($auth) => (is_array($auth) ? ($auth['in'] ?? null) : null) ?? 'header';
        $primary = $where(self::atHome($config['options'] ?? [])['auth'] ?? null);
        foreach ($config['schemes'] ?? [] as $scheme) {
            if ('hmac' !== ($scheme['kind'] ?? null) && $primary === $where($scheme['auth'] ?? null)) {
                $opts['auth'] = array_merge(is_array($opts['auth'] ?? null) ? $opts['auth'] : [],
                    ['scheme' => $scheme['name']]);
                return $opts;
            }
        }
        return null;
    }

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
        $hmac = $opts['feature']['hmac'] ?? [];
        $opts['feature']['hmac'] = array_merge(is_array($hmac) ? $hmac : [], ['active' => true]);
        return $opts;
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
