<?php

// ProjectName SDK feature corpus test
//
// Feature behaviour, driven by the SHARED corpus.
//
// The same route PrimaryUtilityTest.php takes for the utilities:
// language-neutral cases in .sdk/test/test.json, executed against THIS
// generated SDK. The feature is the ordinary class, built by the generated
// config, installed by the generated constructor, and driven by a real entity
// operation. Not a miniature of the pipeline, which can only be as right as
// the miniature.
//
// Everything in a case is data. The one piece php writes for itself is
// turning scripted responses into a fetcher, through the documented
// `utility.fetcher` override.

declare(strict_types=1);

require_once __DIR__ . '/../projectname_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\Framework\TestCase;

class FeatureCorpusTest extends TestCase
{
    // Features with a corpus section are read from the corpus itself (see
    // testFeatureCorpus), so a project-authored section - a custom feature
    // added under .sdk/test/feature/ - runs without editing this file. An
    // SDK generated without a listed feature still skips, not fails.

    // The standard operation names, in the order the runner prefers them.
    private const FEATURE_CORPUS_OPS = ['load', 'list', 'create', 'update', 'patch', 'remove'];

    private const DIRECT = ['key' => 'direct', 'accessor' => '', 'entity' => '', 'op' => 'direct'];

    private static function pathOf(string $name): string
    {
        return ProjectNameTestRunner::pathOf($name);
    }

    private static function place(array &$node, string $path, mixed $value, bool $replace = false): void
    {
        ProjectNameTestRunner::place($node, $path, $value, $replace);
    }

    /**
     * A case names an option by its id, or a path it was set at, and may
     * give it in a former form: each is placed where this SDK sets it,
     * before tokens are read, so a token stays as the case wrote it.
     */
    private static function translated(array $kase): array
    {
        $given = is_array($kase['options'] ?? null) ? $kase['options'] : [];
        $given['feature'] = $kase['feature'] ?? null;
        $options = ProjectNameTestRunner::translated($given);
        $keys = explode('.', self::pathOf('feature'));
        $last = array_pop($keys);
        $holder = &$options;
        foreach ($keys as $key) {
            if (!is_array($holder[$key] ?? null)) {
                $holder = null;
                break;
            }
            $holder = &$holder[$key];
        }
        $feature = is_array($holder) ? ($holder[$last] ?? null) : null;
        if (is_array($holder)) {
            unset($holder[$last]);
        }
        unset($holder);
        $kase['options'] = $options;
        $kase['feature'] = $feature;
        return $kase;
    }

    /**
     * A case's features, and off where the case does not name it: the mock
     * transport, so test mode answers from the case's script, and each feature
     * the project starts for every client.
     */
    private static function scripted(array &$opts, mixed $feature): void
    {
        $listed = null === $feature || (is_array($feature) && array_is_list($feature));
        $named = $listed ? array_column($feature ?? [], 'name') : array_keys((array) $feature);
        $off = [];
        foreach (array_keys((array) (ProjectNameConfig::shared_config()['feature'] ?? [])) as $name) {
            $on = 'test' === $name ? $listed : ProjectNameTestRunner::turnedOn([], $name);
            if (!$on || in_array($name, $named, true)) {
                continue;
            }
            $path = self::pathOf('feature.' . $name . '.active');
            $own = self::pathOf('feature') . '.' . $name . '.';
            if (str_starts_with($path, $own)) {
                self::place($off, $name . '.' . substr($path, strlen($own)), false);
            } else {
                self::place($opts, $path, false);
            }
        }
        $out = (array) $feature;
        foreach ($off as $name => $own) {
            if ($listed) {
                $out[] = ['name' => $name] + $own;
            } else {
                $out[$name] = $own;
            }
        }
        self::place($opts, self::pathOf('feature'), [] === $out ? $feature : $out, true);
    }

    private static function corpus(): array
    {
        $path = __DIR__ . '/../SDKREL/.sdk/test/test.json';
        $raw = file_get_contents($path);
        if (false === $raw) {
            throw new RuntimeException("Failed to load test.json: $path");
        }
        return json_decode($raw, true);
    }

    /**
     * A scripted transport built from a case's `res` list. Responses are
     * consumed in order and the last one repeats, so a case that does not care
     * how many attempts happen need only declare one.
     *
     * Returns the shape the real fetcher returns: a [response, err] PAIR, with
     * the parsed body behind a `json` closure and `body` as the raw string. A
     * script that only set `body` would look like an empty result, which reads
     * as a feature defect rather than a mis-shaped script. Each URL it is sent
     * is kept in `$sent`, the time it was sent in `$at`, and its method, headers
     * and body in `$got`; a `cut` response is one whose body stops before its end.
     */
    private static function scriptedFetcher($res, ?array &$sent = null, ?array &$at = null,
        ?array &$got = null): callable
    {
        $n = -1;
        $sent = $sent ?? [];
        $at = $at ?? [];
        $got = $got ?? [];
        return function ($ctx, $fullurl, $fetchdef) use ($res, &$n, &$sent, &$at, &$got) {
            $n++;
            $sent[] = $fullurl;
            $got[] = ['method' => $fetchdef['method'] ?? null,
                'headers' => is_array($fetchdef['headers'] ?? null) ? $fetchdef['headers'] : [],
                'body' => $fetchdef['body'] ?? null];
            $at[] = hrtime(true) / 1e6;
            $spec = [];
            if (is_array($res) && count($res) > 0) {
                $i = $n >= count($res) ? count($res) - 1 : $n;
                $spec = $res[$i] ?? [];
            }

            // A delay answers that many ms later: this transport cannot be stopped.
            if (isset($spec['delay'])) {
                usleep((int)($spec['delay'] * 1000));
            }

            if (($spec['throw'] ?? null) === true) {
                return [null, new RuntimeException('scripted transport failure')];
            }

            $status = isset($spec['status']) ? (int)$spec['status'] : 200;
            $body = $spec['body'] ?? [];

            if (($spec['cut'] ?? null) === true) {
                $raw = (string)json_encode($body);
                return [
                    [
                        'status' => $status,
                        'statusText' => $status < 400 ? 'OK' : 'ERR',
                        'headers' => (array)($spec['headers'] ?? []),
                        'json' => function () { return null; },
                        'body' => substr($raw, 0, intdiv(strlen($raw), 2)),
                        'unreadable' => true,
                    ],
                    null,
                ];
            }

            return [
                [
                    'status' => $status,
                    'statusText' => $status < 400 ? 'OK' : 'ERR',
                    'headers' => (array)($spec['headers'] ?? []),
                    'json' => function () use ($body) { return $body; },
                    'body' => json_encode($body),
                ],
                null,
            ];
        };
    }

    /**
     * Build a client the way a caller would.
     *
     * A case's `options` are client options beside its features: a
     * credential, a seam, even `test` itself. A key a token became is a
     * dotted path.
     */
    private static function buildClient(array $kase, ?array &$sent = null, ?array &$at = null,
        ?array &$got = null)
    {
        $sent = $sent ?? [];
        $at = $at ?? [];
        $got = $got ?? [];
        $opts = [];
        self::place($opts, self::pathOf('test.active'), true);
        $given = [];
        foreach (is_array($kase['options'] ?? null) ? $kase['options'] : [] as $key => $val) {
            self::place($given, (string) $key, $val);
        }
        self::extended($given);
        foreach ($given as $key => $val) {
            $opts[$key] = $val;
        }
        self::serverVariables($opts);
        self::scripted($opts, $kase['feature'] ?? null);
        self::place($opts, self::pathOf('utility'),
            ['fetcher' => self::scriptedFetcher($kase['res'] ?? null, $sent, $at, $got)], true);
        // Outside test mode each required option is set, but the one a refusal names.
        preg_match('/the (\S+) option is required/', $kase['refused'] ?? '', $left);
        return new ProjectNameSDK(Runner::filled($opts, $left[1] ?? null));
    }

    /**
     * A live client is refused without a server variable its base URL names
     * and the API leaves empty, so each one a case leaves out takes test
     * mode's value.
     */
    private static function serverVariables(array &$opts): void
    {
        $at = function ($node, string $path) {
            foreach (explode('.', $path) as $key) {
                $node = is_array($node) && array_key_exists($key, $node) ? $node[$key] : null;
            }
            return $node;
        };
        if (false !== $at($opts, self::pathOf('test.active'))) {
            return;
        }
        $own = ProjectNameConfig::shared_config()['options'] ?? [];
        $base = $at($opts, self::pathOf('base')) ?? $at($own, self::pathOf('base'));
        preg_match_all('/\{([A-Za-z0-9_]+)\}/', is_string($base) ? $base : '', $found);
        foreach ($found[1] as $name) {
            $path = self::pathOf('server.variable') . '.' . $name;
            if (in_array($at($opts, $path), [null, ''], true) &&
                in_array($at($own, $path), [null, ''], true)) {
                self::place($opts, $path, 'test-' . $name);
            }
        }
    }

    /**
     * Every operation this SDK declares, in a stable order.
     *
     * The corpus cannot name an entity - it is shared by SDKs with none in
     * common - so the runner finds them here. An entity accessor is a
     * capitalised client method whose result answers get_name().
     */
    private static function candidates($client): array
    {
        $found = [];
        foreach (get_class_methods($client) as $m) {
            if (!preg_match('/^[A-Z]/', $m)) {
                continue;
            }
            try {
                $ent = $client->$m();
            } catch (\Throwable $e) {
                continue;
            }
            if (!is_object($ent) || !method_exists($ent, 'get_name')) {
                continue;
            }
            try {
                $entname = $ent->get_name();
            } catch (\Throwable $e) {
                continue;
            }
            if (!is_string($entname) || '' === $entname) {
                continue;
            }
            $found[$entname] = [$m, $ent];
        }

        ksort($found);

        $out = [];
        foreach ($found as $entname => $pair) {
            [$accessor, $ent] = $pair;
            foreach (self::FEATURE_CORPUS_OPS as $opname) {
                if (method_exists($ent, $opname)) {
                    $out[] = [
                        'key' => $entname . '.' . $opname,
                        'accessor' => $accessor,
                        'op' => $opname,
                    ];
                }
            }
        }

        $safe = ['list' => 0, 'load' => 1];
        usort($out, function ($a, $b) use ($safe) {
            $ra = $safe[$a['op']] ?? 2;
            $rb = $safe[$b['op']] ?? 2;
            return $ra === $rb ? strcmp($a['key'], $b['key']) : $ra - $rb;
        });
        return $out;
    }

    private static function invoke($client, array $op, array $ctrl, array $args = [])
    {
        $acc = $op['accessor'];
        $ent = $client->$acc();
        $fn = $op['op'];
        return $ent->$fn($args, $ctrl);
    }

    /**
     * The method and the path of the request an operation sends against a plain
     * 200 with no feature active; null for both where the call does not complete.
     */
    private static function requestSent(array $cand, array $args = []): array
    {
        $sent = $at = $got = [];
        try {
            self::invoke(self::buildClient([], $sent, $at, $got), $cand, [], $args);
        } catch (\Throwable $e) {
            return [null, null];
        }
        return [$got[0]['method'] ?? null, rtrim(preg_split('/[?#]/', (string) ($sent[0] ?? ''))[0], '/')];
    }

    /**
     * Whether a write to one path drops what a cache holds of another: the same
     * path, one below it, or its parent.
     */
    private static function drops(string $write, string $path): bool
    {
        return $path === $write || str_starts_with($path, $write . '/')
            || $path === substr($write, 0, (int) strrpos($write, '/'));
    }

    private const ITEM_ARGS = ['id' => 'corpus-item'];

    /**
     * A write of the read's entity (#ITEM) that completes when driven with
     * ITEM_ARGS. In a case with a cache, it drops the read.
     */
    private static function usableItem(array $read, bool $cached): ?array
    {
        foreach (self::candidates(self::buildClient([])) as $cand) {
            if ($cand['accessor'] !== $read['accessor']
                || !in_array($cand['op'], ['update', 'patch', 'remove'], true)) {
                continue;
            }
            [$method, $path] = self::requestSent($cand, self::ITEM_ARGS);
            if (!in_array($method, [null, 'GET'], true) && (!$cached || self::drops($path, $read['path']))) {
                return $cand;
            }
        }
        return null;
    }

    /**
     * Pick operations by DRIVING them. Declared operations are not all callable
     * with no arguments, and a case failing for that reason would read as a
     * feature defect. So would one driving an op that a feature of the case
     * does not act on.
     */
    private static function usableOps(int $want, array $acts, ?callable $fits = null): array
    {
        $picked = [];
        $probe = self::buildClient([]);
        foreach (self::candidates($probe) as $cand) {
            if (!self::inEach($cand['op'], $acts['ops'])) {
                continue;
            }
            if ($acts['numbered'] && !self::pagesByNumber($probe, $cand)) {
                continue;
            }
            if ($acts['whole'] && !self::answersWhole($probe, $cand)) {
                continue;
            }
            [$method, $path] = self::requestSent($cand);
            if (null === $method || !self::inEach($method, $acts['methods'])) {
                continue;
            }
            if (null !== $fits && !$fits($cand, $path)) {
                continue;
            }
            $picked[] = $cand;
            if (count($picked) >= $want) {
                break;
            }
        }
        return $picked;
    }

    private static function inEach(string $val, array $lists): bool
    {
        foreach ($lists as $list) {
            if (!in_array($val, $list, true)) {
                return false;
            }
        }
        return true;
    }

    private const READ_OPS = ['list', 'load'];
    private const WRITE_OPS = ['create', 'update', 'patch', 'remove'];

    /**
     * A read and a write of one entity (#READ, #WRITE), a read being sent as a
     * GET and a write as anything else. In a case with a cache, the write drops
     * the read.
     */
    private static function usablePair(bool $cached): ?array
    {
        $reads = [];
        foreach (self::candidates(self::buildClient([])) as $cand) {
            $reading = in_array($cand['op'], self::READ_OPS, true);
            $own = array_filter($reads, fn ($r) => $r['accessor'] === $cand['accessor']);
            if (!$reading && ([] === $own || !in_array($cand['op'], self::WRITE_OPS, true))) {
                continue;
            }
            [$method, $path] = self::requestSent($cand);
            if (null === $method || $reading !== ('GET' === $method)) {
                continue;
            }
            $op = $cand + ['path' => $path];
            if ($reading) {
                $reads[] = $op;
                continue;
            }
            foreach ($own as $read) {
                if (!$cached || self::drops($path, $read['path'])) {
                    return ['read' => $read, 'write' => $op, 'item' => self::usableItem($read, $cached)];
                }
            }
        }
        return null;
    }

    /**
     * #OTHER: an operation of another entity, one that every feature of the case
     * acts on. In a case with a cache, the write of the pair drops nothing of it.
     */
    private static function usableOther(array $pair, array $acts, bool $cached): ?array
    {
        $fits = fn ($cand, $path) => $cand['accessor'] !== $pair['read']['accessor']
            && !($cached && self::drops($pair['write']['path'], $path));
        return self::usableOps(1, $acts, $fits)[0] ?? null;
    }

    /** An operation's endpoints, read from the client's config. */
    private static function pointsOf($client, array $op): array
    {
        [$entity, $opname] = explode('.', $op['key'], 2);
        $node = $client->get_root_ctx()->config;
        foreach (['entity', $entity, 'op', $opname, 'points'] as $key) {
            $node = is_array($node) ? ($node[$key] ?? null) : null;
        }
        return is_array($node) ? $node : [];
    }

    private static function actionOf($point): array
    {
        $select = is_array($point) && is_array($point['select'] ?? null) ? $point['select'] : [];
        return [$select['$action'] ?? null, is_array($select['exist'] ?? null) ? $select['exist'] : []];
    }

    /**
     * #ACTION and #ACTNAME: an operation with an action every endpoint carrying it
     * needs a field for. An operation's only endpoint is taken without that check.
     */
    private static function usableAction(): ?array
    {
        $probe = self::buildClient([]);
        foreach (self::candidates($probe) as $cand) {
            $points = self::pointsOf($probe, $cand);
            if (2 > count($points)) {
                continue;
            }
            foreach ($points as $point) {
                $name = self::actionOf($point)[0];
                if (!is_string($name) || '' === $name) {
                    continue;
                }
                $every = true;
                foreach ($points as $other) {
                    [$act, $exist] = self::actionOf($other);
                    if ($act === $name && 0 === count($exist)) {
                        $every = false;
                    }
                }
                if ($every) {
                    return [$cand, $name];
                }
            }
        }
        return null;
    }

    /**
     * #ALT and #ACCEPT: an operation whose one endpoint declares a response
     * type beside its first, driven as usableOps drives an op.
     */
    private static function usableAlt(): ?array
    {
        $probe = self::buildClient([]);
        foreach (self::candidates($probe) as $cand) {
            $points = self::pointsOf($probe, $cand);
            $alts = 1 === count($points) ? ($points[0]['response']['alternatives'] ?? []) : [];
            $accept = is_array($alts) && count($alts) > 0 ? ($alts[0]['media'] ?? null) : null;
            if (!is_string($accept) || '' === $accept) {
                continue;
            }
            try {
                self::invoke(self::buildClient([]), $cand, []);
            } catch (\Throwable $e) {
                continue;
            }
            return [$cand, $accept];
        }
        return null;
    }

    /**
     * Each option written #SINK or #FAILSINK becomes a closure keeping what it
     * is called with in `$sunk`; #FAILSINK then throws.
     */
    private static function sinks($node, array &$sunk)
    {
        if ('#SINK' === $node || '#FAILSINK' === $node) {
            return function ($value) use ($node, &$sunk) {
                $sunk[] = $value;
                if ('#FAILSINK' === $node) {
                    throw new \RuntimeException('corpus sink failure');
                }
            };
        }
        if (is_array($node)) {
            $out = [];
            foreach ($node as $k => $v) {
                $out[$k] = self::sinks($v, $sunk);
            }
            return $out;
        }
        return $node;
    }

    /**
     * The cases of `paging` name the page and the cursor in their usual way and
     * start at page 1. A model or a project can name them otherwise.
     */
    private static function fromPageOne($features)
    {
        $usual = ['start' => 1, 'param' => ['page' => 'page', 'cursor' => 'cursor']];
        return !is_array($features) ? $features : array_map(
            fn($item) => 'paging' === ($item['name'] ?? null) ? $item + $usual : $item, $features);
    }

    /** A `refused` case builds no client: construction fails, naming the text. */
    private function refusal(array $kase, string $label): void
    {
        $none = [];
        try {
            self::buildClient(['feature' => self::sinks($kase['feature'] ?? null, $none),
                'options' => $kase['options'] ?? null, 'refused' => $kase['refused']]);
        } catch (\Throwable $e) {
            $this->assertStringContainsString($kase['refused'], $e->getMessage(),
                "$label: refused with \"" . $e->getMessage() . "\", which does not name {$kase['refused']}");
            return;
        }
        $this->fail("$label: the client was built, want it refused naming {$kase['refused']}");
    }

    /** Read one operation through the entity's stream(); how many it yields. */
    private static function streamItems($client, array $op, array $ctrl, array $args): int
    {
        $acc = $op['accessor'];
        $items = 0;
        foreach ($client->$acc()->stream($op['op'], $args, ['ctrl' => $ctrl]) as $_item) {
            $items++;
        }
        return $items;
    }

    /**
     * #HMAC: a declared scheme that signs, sent alone; where the case carries
     * `format`, one that signs with exactly that compiled format.
     */
    private static function signingScheme($client, $format): ?array
    {
        $config = $client->get_root_ctx()->config;
        $alone = null;
        if (is_array($config['sets'] ?? null)) {
            $alone = [];
            foreach ($config['sets'] as $set) {
                if (1 === count($set['scheme'] ?? [])) {
                    $alone[] = $set['scheme'][0]['name'] ?? null;
                }
            }
        }
        foreach ($config['schemes'] ?? [] as $s) {
            if ('hmac' === ($s['kind'] ?? null) && (null === $alone || in_array($s['name'] ?? null, $alone, true))
                && (null === $format || $s['hmac'] == $format)) {
                return $s;
            }
        }
        return null;
    }

    // The other scheme tokens: the first declared scheme of the kind that a set
    // sends alone, read from the sets, where a scheme that refreshes its token has
    // its own kind.
    private const KIND_TOKENS = ['#APIKEY' => 'apikey', '#BEARER' => 'bearer', '#BASIC' => 'basic',
        '#CLIENT' => 'client', '#REFRESH' => 'refresh'];

    private const SCHEME_TOKENS = ['#APIKEY', '#BEARER', '#BASIC', '#CLIENT', '#REFRESH', '#HMAC'];

    private static function setsOf($client): array
    {
        $sets = $client->get_root_ctx()->config['sets'] ?? null;
        return is_array($sets) ? $sets : [];
    }

    private static function schemeTokens($client, $format): array
    {
        $alone = [];
        foreach (self::setsOf($client) as $set) {
            if (1 === count($set['scheme'] ?? [])) {
                $alone[] = $set['scheme'][0];
            }
        }
        $tokens = [];
        foreach (self::KIND_TOKENS as $tok => $kind) {
            foreach ($alone as $scheme) {
                if ($kind === ($scheme['kind'] ?? null)) {
                    $tokens[$tok] = $scheme['name'];
                    break;
                }
            }
        }
        $signing = self::signingScheme($client, $format);
        if (null !== $signing) {
            $tokens['#HMAC'] = $signing['name'];
        }
        return $tokens;
    }

    /** Every scheme a set sends, once. */
    private static function declaredSchemes($client): array
    {
        $out = [];
        foreach (self::setsOf($client) as $set) {
            foreach ($set['scheme'] ?? [] as $scheme) {
                $out[$scheme['name']] ??= $scheme;
            }
        }
        return array_values($out);
    }

    /**
     * A case's `credential` gives values by scheme token and slot, each set by
     * the id of the option the slot binds; or names the first token whose
     * scheme binds no option for a slot the case gives.
     */
    private static function credentialOptions($client, $credential, array $tokens): array
    {
        $options = [];
        foreach (is_array($credential) ? $credential : [] as $tok => $slots) {
            $scheme = null;
            foreach (self::declaredSchemes($client) as $s) {
                if (($tokens[$tok] ?? null) === $s['name']) {
                    $scheme = $s;
                    break;
                }
            }
            foreach (is_array($slots) ? $slots : [] as $slot => $value) {
                $id = $scheme['slot'][$slot] ?? null;
                if (!is_string($id)) {
                    return [$options, (string)$tok];
                }
                $options[$id] = $value;
            }
        }
        return [$options, null];
    }

    /**
     * A case with `required: true` runs only where a client made without its
     * credential is refused: a set lists one, and no feature the model
     * switches on supplies it later. With `required: false`, only where the
     * sets list none.
     */
    private static function requiredLacking($client, array $kase): ?string
    {
        if (!is_bool($kase['required'] ?? null)) {
            return null;
        }
        $sets = self::setsOf($client);
        $listed = false;
        foreach ($sets as $set) {
            $listed = $listed || 0 < count($set['credential'] ?? []);
        }
        $supplied = ProjectNameTestRunner::turnedOn([], 'secrets') || ProjectNameTestRunner::turnedOn([], 'station');
        if ($kase['required']) {
            return $listed && !$supplied ? null : 'a credential the project requires';
        }
        return 0 < count($sets) && !$listed ? null : 'a credential the project does not require';
    }

    private static function headerOf($headers, string $name)
    {
        foreach (is_array($headers) ? $headers : [] as $k => $v) {
            if (strtolower((string)$k) === strtolower($name)) {
                return $v;
            }
        }
        return null;
    }

    // What a request carries where a scheme places its credential: a header,
    // query parameter or cookie by name, or the header a signature goes in.
    private static function carried(array $url, $headers, array $scheme): ?string
    {
        $signs = 'hmac' === ($scheme['kind'] ?? null);
        $auth = is_array($scheme['auth'] ?? null) ? $scheme['auth'] : [];
        $where = $signs ? 'header' : ($auth['in'] ?? 'header');
        $name = (string)($signs ? ($scheme['hmac']['header'] ?? '') : ($auth['name'] ?? 'Authorization'));
        $found = [];
        if ('query' === $where) {
            foreach (explode('&', $url['query'] ?? '') as $pair) {
                $kv = explode('=', $pair, 2);
                if ('' !== $pair && $name === urldecode($kv[0])) {
                    $found[] = urldecode($kv[1] ?? '');
                }
            }
        } elseif ('cookie' === $where) {
            foreach (explode(';', (string)(self::headerOf($headers, 'cookie') ?? '')) as $piece) {
                $piece = trim($piece);
                if (str_starts_with($piece, $name . '=')) {
                    $found[] = substr($piece, strlen($name) + 1);
                }
            }
        } elseif (null !== self::headerOf($headers, $name)) {
            $found[] = (string)self::headerOf($headers, $name);
        }
        $held = array_values(array_filter($found, fn ($value) => '' !== $value));
        return [] === $held ? null : implode(', ', $held);
    }

    private static function formed(array $scheme, string $value): string
    {
        $auth = is_array($scheme['auth'] ?? null) ? $scheme['auth'] : [];
        $prefix = 'header' === ($auth['in'] ?? 'header') && is_string($auth['prefix'] ?? null) ? $auth['prefix'] : '';
        return '' === $prefix ? $value : $prefix . ' ' . $value;
    }

    // A body stated as a map is compared as the map the request's body
    // encodes, by the content type it names. Keys are sorted, since PHP holds
    // a map's order and the corpus does not promise one.
    private static function decoded($headers, $body)
    {
        $text = is_string($body) ? $body : '';
        if (1 === preg_match('#^application/x-www-form-urlencoded\b#i', (string)(self::headerOf($headers, 'content-type') ?? ''))) {
            $map = [];
            foreach (explode('&', $text) as $pair) {
                if ('' !== $pair) {
                    $kv = explode('=', $pair, 2);
                    $map[urldecode($kv[0])] = urldecode($kv[1] ?? '');
                }
            }
            return self::canonical($map);
        }
        $json = json_decode($text, true);
        return null === $json && 'null' !== trim($text) ? $body : self::canonical($json);
    }

    private static function canonical($node)
    {
        if (!is_array($node)) {
            return $node;
        }
        $node = array_map([self::class, 'canonical'], $node);
        if (!array_is_list($node)) {
            ksort($node);
        }
        return $node;
    }

    // A token endpoint scripted as the case's own `res` scripts the API. A
    // feature asks it through system.fetch, beneath the transport.
    private static function exchangeFetch($res, array &$sent, array &$got): callable
    {
        $at = [];
        $answer = self::scriptedFetcher($res ?? [['status' => 200, 'body' => []]], $sent, $at, $got);
        return fn (string $url, array $fetchdef): array => $answer(null, $url, $fetchdef);
    }

    // An `extend` entry a case names becomes a feature of that name whose
    // stages do nothing, as an instance a caller extends the client with.
    private static function extended(array &$given): void
    {
        $keys = explode('.', self::pathOf('extend'));
        $last = array_pop($keys);
        $holder = &$given;
        foreach ($keys as $key) {
            if (!is_array($holder[$key] ?? null)) {
                return;
            }
            $holder = &$holder[$key];
        }
        if (!is_array($holder[$last] ?? null)) {
            return;
        }
        foreach ($holder[$last] as $i => $entry) {
            if (is_array($entry) && is_string($entry['name'] ?? null)) {
                $feature = new ProjectNameBaseFeature();
                $feature->version = '0.0.0';
                // A PHP class takes only the properties it declares.
                foreach ($entry as $key => $value) {
                    if (is_string($key) && property_exists($feature, $key)) {
                        $feature->$key = $value;
                    }
                }
                $holder[$last][$i] = $feature;
            }
        }
    }

    /**
     * Each request a case expects, in order: its path, its whole query, the
     * headers it names, matched in any case and null where one must be
     * absent, its body, and the credential each scheme it names places. A
     * path is compared without its leading slash, which an SDK with no base
     * omits.
     */
    private function checkSent(array $sent, array $got, array $expect, string $label, array $schemes = []): void
    {
        $this->assertCount(count($expect), $sent, "$label: requests sent: " . implode(' | ', $sent));
        foreach ($expect as $i => $want) {
            $url = parse_url($sent[$i]);
            if (isset($want['path'])) {
                $this->assertSame(ltrim($want['path'], '/'), ltrim($url['path'] ?? '', '/'),
                    "$label: request $i path");
            }
            if (isset($want['query'])) {
                $query = [];
                foreach (explode('&', $url['query'] ?? '') as $pair) {
                    if ($pair === '') {
                        continue;
                    }
                    $kv = explode('=', $pair, 2);
                    $query[urldecode($kv[0])] = urldecode($kv[1] ?? '');
                }
                ksort($query);
                $wq = $want['query'];
                ksort($wq);
                $this->assertSame($wq, $query, "$label: request $i query");
            }
            foreach (is_array($want['headers'] ?? null) ? $want['headers'] : [] as $hname => $hwant) {
                $have = null;
                foreach ($got[$i]['headers'] as $k => $v) {
                    if (strtolower((string)$k) === strtolower((string)$hname)) {
                        $have = $v;
                    }
                }
                $this->assertSame($hwant, $have, "$label: request $i header $hname");
            }
            if (isset($want['body'])) {
                if (is_string($want['body'])) {
                    $this->assertSame($want['body'], $got[$i]['body'], "$label: request $i body");
                } else {
                    $this->assertSame(self::canonical($want['body']),
                        self::decoded($got[$i]['headers'], $got[$i]['body']), "$label: request $i body");
                }
            }
            if (array_key_exists('credential', $want)) {
                // null: no declared scheme's place carries anything.
                $each = [];
                if (null === $want['credential']) {
                    foreach ($schemes as $s) {
                        $each[] = [$s['name'], null];
                    }
                } else {
                    foreach ($want['credential'] as $sname => $value) {
                        $each[] = [(string)$sname, $value];
                    }
                }
                foreach ($each as [$sname, $value]) {
                    $scheme = null;
                    foreach ($schemes as $s) {
                        if ($sname === $s['name']) {
                            $scheme = $s;
                        }
                    }
                    $this->assertNotNull($scheme, "$label: request $i: no declared scheme $sname");
                    $has = self::carried(is_array($url) ? $url : [], $got[$i]['headers'], $scheme);
                    if (true === $value) {
                        $this->assertNotNull($has, "$label: request $i carries no credential for $sname");
                    } else {
                        $this->assertSame(null === $value ? null : self::formed($scheme, (string)$value), $has,
                            "$label: request $i credential for $sname");
                    }
                }
            }
        }
    }

    /**
     * One step: it may wait, may add request headers, may cancel its call
     * `cancel` ms after it starts, and may pass `args` as the first argument.
     * A `stream` step reads the operation through stream(), and `items` is
     * how many it yields. The call must settle `within` ms of its start.
     */
    private static function step($client, array $op, array $step, array $ctrl)
    {
        if (isset($step['wait'])) {
            usleep((int)($step['wait'] * 1000));
        }
        $started = microtime(true);
        if (isset($step['cancel'])) {
            $deadline = $started + $step['cancel'] / 1000.0;
            $ctrl['signal'] = fn () => microtime(true) >= $deadline;
        }
        try {
            return self::stepCall($client, $op, $step, $ctrl);
        } finally {
            $took = (int)round((microtime(true) - $started) * 1000);
            if (isset($step['within']) && $took > $step['within']) {
                throw new \RuntimeException(
                    "{$op['key']}: settled after $took ms, want within {$step['within']} ms");
            }
        }
    }

    private static function stepCall($client, array $op, array $step, array $ctrl)
    {
        // A step's headers are its call's own, passed through the control.
        if (isset($step['headers'])) {
            $ctrl['headers'] = array_replace(is_array($ctrl['headers'] ?? null) ? $ctrl['headers'] : [],
                $step['headers']);
        }
        // A `direct` step is a raw request, which fails unless it answers 2xx.
        if (isset($step['direct'])) {
            $res = $client->direct(array_merge($step['direct'], ['ctrl' => $ctrl]));
            if (true !== ($res['ok'] ?? null)) {
                throw $res['err'] ?? new \RuntimeException('direct: ' . ($res['status'] ?? ''));
            }
            return $res;
        }
        $args = is_array($step['args'] ?? null) ? $step['args'] : [];
        if (($step['stream'] ?? null) === true) {
            $items = self::streamItems($client, $op, $ctrl, $args);
            if (isset($step['items']) && $items !== $step['items']) {
                throw new \PHPUnit\Framework\AssertionFailedError(
                    "{$op['key']}: streamed $items item(s), want {$step['items']}");
            }
            return $items;
        }
        return self::invoke($client, $op, $ctrl, $args);
    }

    /** Replace #OPn throughout a case, keys included. */
    /**
     * A step with `together: N` is N calls. PHP runs one call at a time, so
     * they go in turn; each call's throwable, or null, is returned.
     */
    private static function calls($client, array $op, array $step, array $ctrl): array
    {
        $errs = [];
        for ($i = 0; $i < (int)($step['together'] ?? 1); $i++) {
            try {
                self::step($client, $op, $step, $ctrl);
                $errs[] = null;
            } catch (\Throwable $err) {
                $errs[] = $err;
            }
        }
        return $errs;
    }

    /** The most requests seen in any window of `ms`. */
    private static function busiest(array $sent, float $ms): int
    {
        $most = 0;
        foreach ($sent as $from) {
            $most = max($most, count(array_filter($sent, fn ($t) => $from <= $t && $t < $from + $ms)));
        }
        return $most;
    }

    private static function resolve($node, array $tokens)
    {
        if (is_string($node)) {
            return strtr($node, $tokens);
        }
        if (is_array($node)) {
            $out = [];
            foreach ($node as $k => $v) {
                $key = is_string($k) ? strtr($k, $tokens) : $k;
                $out[$key] = self::resolve($v, $tokens);
            }
            return $out;
        }
        return $node;
    }

    /** The highest #OPn a case mentions. */
    private static function tokensUsed(array $kase): int
    {
        preg_match_all('/#OP(\d+)/', json_encode($kase), $m);
        $nums = array_map('intval', $m[1] ?? []);
        return count($nums) > 0 ? max($nums) : 0;
    }

    private static function member($actual, string $key): array
    {
        if (null === $actual) {
            return [null, false];
        }
        if (is_array($actual)) {
            return array_key_exists($key, $actual) ? [$actual[$key], true] : [null, false];
        }
        if (is_object($actual) && property_exists($actual, $key)) {
            return [$actual->$key, true];
        }
        return [null, false];
    }

    /**
     * Assert that `actual` contains `expect`, recursively. Cases assert only
     * the fields they are about, so a full equality check would force every
     * case to restate the whole record.
     */
    private function subset($actual, $expect, string $path): void
    {
        if (is_array($expect) && (0 === count($expect) || !array_is_list($expect))) {
            foreach ($expect as $k => $want) {
                [$got, $found] = self::member($actual, (string)$k);
                $this->assertTrue($found, "$path.$k: no such member");
                $this->subset($got, $want, "$path.$k");
            }
            return;
        }

        if (is_array($expect)) {
            $this->assertTrue(is_array($actual) && array_is_list($actual) && count($actual) === count($expect),
                "$path: want " . count($expect) . ' item(s), got ' . var_export($actual, true));
            foreach ($expect as $i => $want) {
                $this->subset($actual[$i], $want, "{$path}[$i]");
            }
            return;
        }

        if (is_int($expect) || is_float($expect)) {
            $this->assertTrue(is_int($actual) || is_float($actual),
                "$path: expected a number, got " . var_export($actual, true));
            // Money is float arithmetic; compare with a tolerance far below
            // any amount a case states.
            $this->assertLessThan(1e-9, abs((float)$actual - (float)$expect), $path);
            return;
        }

        $this->assertSame($expect, $actual, $path);
    }

    // Whether this SDK was generated with the feature: a client switching on
    // one it was not is refused at construction.
    private static function generated(string $name): bool
    {
        $feature = ProjectNameConfig::shared_config()['feature'] ?? null;
        return is_array($feature) && isset($feature[$name]);
    }

    /**
     * What some features act on: a list for each `ops` option, which names
     * operations, and for each `methods` option, which names request methods.
     * The cases of `paging` script a list that is asked for by page number, and
     * those of `streaming` an answer that is the list alone.
     */
    private static function actsOn(array $features): array
    {
        $config = ProjectNameConfig::shared_config()['feature'] ?? [];
        $acts = ['ops' => [], 'methods' => []];
        foreach ($features as $name) {
            foreach (array_keys($acts) as $key) {
                $list = $config[$name]['options'][$key] ?? null;
                if (is_array($list)) {
                    $acts[$key][] = $list;
                }
            }
        }
        $acts['numbered'] = in_array('paging', $features, true) && self::generated('paging');
        $acts['whole'] = in_array('streaming', $features, true) && self::generated('streaming');
        return $acts;
    }

    /**
     * Whether every endpoint of an operation is asked for by page number and
     * keeps the parts of a page where the cases of `paging` script them.
     */
    private static function pagesByNumber($client, array $op): bool
    {
        foreach (self::pointsOf($client, $op) as $point) {
            $form = $point['transform']['page'] ?? [];
            $at = static fn($part) => str_replace('`', '', (string) ($form[$part] ?? ''));
            $query = [];
            foreach ($point['args']['query'] ?? [] as $arg) {
                array_push($query, $arg['name'] ?? null, $arg['orig'] ?? null);
            }
            $body = $point['fields'] ?? [];
            $numbered = 'graphql' !== ($point['kind'] ?? null) && '' === $at('cursor')
                && in_array($at('next'), ['', 'body.next'], true)
                && in_array($at('more'), ['', 'body.has_more'], true)
                && !in_array('page', $body, true) && !in_array('cursor', $body, true)
                && (in_array('page', $query, true) || !in_array('cursor', $query, true));
            if (!$numbered) {
                return false;
            }
        }
        return true;
    }

    /**
     * Whether every endpoint of an operation answers with its records alone, and
     * not under a field of the body, as many APIs and all of GraphQL do.
     */
    private static function answersWhole($client, array $op): bool
    {
        foreach (self::pointsOf($client, $op) as $point) {
            if (!in_array($point['transform']['res'] ?? '', ['', '`body`'], true)) {
                return false;
            }
        }
        return true;
    }

    private static array $acting = [];

    /** What a case may drive as `#OP1` and `#OP2`: each of its features acts on them. */
    private static function actingOps(array $features = []): array
    {
        $acts = self::actsOn($features);
        return self::$acting[json_encode($acts)] ??= self::usableOps(2, $acts);
    }

    private static function record($client, string $name)
    {
        $prop = '_' . $name;
        return $client->$prop ?? null;
    }

    private static function featuresOf(array $kase): array
    {
        $spec = $kase['feature'] ?? null;
        $names = [];
        if (is_array($spec) && array_is_list($spec)) {
            foreach ($spec as $f) {
                if (is_array($f) && is_string($f['name'] ?? null)) {
                    $names[] = $f['name'];
                }
            }
        } elseif (is_array($spec)) {
            $names = array_keys($spec);
            sort($names);
        }
        return $names;
    }

    // The first feature a case composes that this SDK neither generates nor is
    // extended with by the case. Such a case is skipped rather than failed.
    private static function missingFeature(array $kase, array &$have): ?string
    {
        $carried = [];
        foreach (is_array($kase['options']['extend'] ?? null) ? $kase['options']['extend'] : [] as $f) {
            $carried[] = is_array($f) ? ($f['name'] ?? null) : null;
        }
        foreach (self::featuresOf($kase) as $name) {
            if (!is_string($name) || in_array($name, $carried, true)) {
                continue;
            }
            if (!array_key_exists($name, $have)) {
                $have[$name] = self::generated($name);
            }
            if (!$have[$name]) {
                return $name;
            }
        }
        return null;
    }

    // The first option a case sets that the model switched off: one retired, or a
    // feature's own, which validation refuses. The case is skipped too. It may
    // name the option by the key the feature's source reads.
    private static function missingOption(array $kase): ?string
    {
        $given = [];
        $visit = function (mixed $node, string $prefix) use (&$visit, &$given): void {
            foreach (is_array($node) ? $node : [] as $key => $value) {
                $given[$prefix . $key] = true;
                $visit($value, $prefix . $key . '.');
            }
        };
        $feature = $kase['feature'] ?? [];
        $visit($kase['options'] ?? [], '');
        $visit($feature, 'feature.');
        foreach (array_is_list($feature) ? $feature : [] as $item) {
            $visit($item, 'feature.' . ($item['name'] ?? '') . '.');
        }
        $options = ProjectNameSchema::option();
        ksort($options);
        foreach ($options as $id => $entry) {
            $off = null !== ($entry['retired'] ?? null) || (isset($entry['feature']) && !$entry['active']);
            $key = 'feature.' . ($entry['feature'] ?? '') . '.' . ($entry['key'] ?? '');
            if ($off && (isset($given[$id]) || isset($given[$entry['path']]) || isset($given[$key]))) {
                return (string) $id;
            }
        }
        return null;
    }

    // Every case of a section was skipped, each for the reason printed: this
    // SDK lacks what they need, which is no failure of it.
    private static function inert(string $section): void
    {
        fwrite(STDERR, "$section: inert (this SDK can drive none of its cases)\n");
    }

    /**
     * The slot the corpus drives: the first read slot, by entity then slot
     * name, that its entity can also write, neither way needing an argument
     * outside its path. `#SLOT1` names it, and `#MEDIA` is the media type its
     * read declares.
     */
    private static function slotFor($client): ?array
    {
        $entities = ProjectNameConfig::shared_config()['entity'] ?? [];
        $accessor = [];
        foreach (self::candidates($client) as $op) {
            $accessor[explode('.', $op['key'])[0]] = $op['accessor'];
        }
        $slotOf = function ($pt): string {
            $act = $pt['select']['$action'] ?? null;
            return null === $act ? '' : (string)$act;
        };
        $names = array_keys($entities);
        sort($names);
        foreach ($names as $entity) {
            if (!isset($accessor[$entity])) {
                continue;
            }
            $ops = $entities[$entity]['op'] ?? [];
            $points = function (string $name) use ($ops): array {
                return $ops[$name]['points'] ?? [];
            };
            $reads = array_values(array_filter($points('load'), function ($pt) {
                return 'raw' === ($pt['response']['kind'] ?? null) && true === ($pt['response']['binary'] ?? null);
            }));
            $writes = [];
            foreach (['update', 'patch', 'create'] as $name) {
                foreach ($points($name) as $pt) {
                    if ('raw' === ($pt['body']['kind'] ?? null) && true === ($pt['body']['binary'] ?? null)) {
                        $writes[] = $pt;
                    }
                }
            }
            $slots = array_unique(array_map($slotOf, $reads));
            sort($slots, SORT_STRING);
            foreach ($slots as $slot) {
                $ofSlot = function ($pt) use ($slotOf, $slot): bool {
                    return $slot === $slotOf($pt);
                };
                $read = array_values(array_filter($reads, $ofSlot));
                $write = array_values(array_filter($writes, $ofSlot));
                $params = self::pathParams(array_merge($read, $write));
                if ([] === $write || null === $params) {
                    continue;
                }
                return ['accessor' => $accessor[$entity], 'slot' => $slot,
                    'media' => (string)($read[0]['response']['media'] ?? ''), 'params' => $params];
            }
        }
        return null;
    }

    /**
     * A value for each parameter in the paths of some endpoints; null where one
     * of them needs an argument besides, which no case gives.
     */
    private static function pathParams(array $points): ?array
    {
        $params = [];
        foreach ($points as $pt) {
            $names = [];
            foreach ($pt['parts'] ?? [] as $part) {
                if (1 === preg_match('/^\{(.+)\}$/', (string)$part, $m)) {
                    $names[$m[1]] = 'p1';
                }
            }
            if ([] !== array_diff($pt['select']['exist'] ?? [], array_keys($names))) {
                return null;
            }
            $params = $names + $params;
        }
        return $params;
    }

    /** The text a case states as a string or as a repeat rule. */
    private static function caseText($body): string
    {
        if (is_string($body)) {
            return $body;
        }
        if (is_array($body) && null !== ($body['repeat'] ?? null)) {
            return str_repeat((string)$body['repeat'], max(0, (int)($body['times'] ?? 0)));
        }
        return '';
    }

    /**
     * A scripted transport for byte bodies: each answer's body is the case's
     * text as bytes, a download's as the stream the transport answers it
     * with, and every request is kept as it was sent.
     */
    private static function bytesFetcher(array $res, array &$sent): callable
    {
        $n = -1;
        return function ($ctx, $fullurl, $fetchdef) use ($res, &$sent, &$n) {
            $n++;
            $headers = [];
            foreach (($fetchdef['headers'] ?? []) as $k => $v) {
                $headers[strtolower((string)$k)] = (string)$v;
            }
            $body = $fetchdef['body'] ?? null;
            if (null === $body) {
                $text = '';
            } elseif (is_string($body)) {
                $text = $body;
            } elseif (is_resource($body)) {
                $text = (string)stream_get_contents($body);
            } elseif (is_iterable($body)) {
                $text = '';
                foreach ($body as $chunk) {
                    $text .= (string)$chunk;
                }
            } else {
                $text = (string)$body;
            }
            $sent[] = ['headers' => $headers, 'body' => $text];
            $spec = $res[$n < count($res) ? $n : count($res) - 1] ?? [];
            $answer = [];
            foreach (($spec['headers'] ?? []) as $k => $v) {
                $answer[strtolower((string)$k)] = (string)$v;
            }
            $status = isset($spec['status']) ? (int)$spec['status'] : 200;
            $bytes = self::caseText($spec['body'] ?? null);
            $json = '' === trim($bytes) ? null : json_decode($bytes, true);
            $reply = [
                'status' => $status,
                'statusText' => $status < 400 ? 'OK' : 'ERR',
                'headers' => $answer,
                'json' => function () use ($json) { return $json; },
            ];
            $transfer = $fetchdef['transfer'] ?? null;
            if (null !== $transfer && 'read' === ($transfer['direction'] ?? null)
                && $status >= 200 && $status < 300) {
                $reply['stream'] = (function () use ($bytes) { yield $bytes; })();
            } else {
                $reply['body'] = $bytes;
            }
            return [$reply, null];
        };
    }

    /**
     * A feature.binary case: one handle call on #SLOT1, and what it resolved
     * to, what it refused with, what the handle records, and what was sent.
     */
    private function runBinaryCase(array $kase, array $ref): void
    {
        $label = (string)($kase['name'] ?? '');
        $sent = [];
        $opts = [];
        foreach (is_array($kase['options'] ?? null) ? $kase['options'] : [] as $key => $val) {
            self::place($opts, (string) $key, $val);
        }
        self::place($opts, self::pathOf('test.active'), true);
        self::scripted($opts, $kase['feature'] ?? null);
        self::place($opts, self::pathOf('utility'),
            ['fetcher' => self::bytesFetcher($kase['res'] ?? [['status' => 200, 'body' => '']], $sent)], true);
        $client = new ProjectNameSDK($opts);
        $acc = $ref['accessor'];
        $ent = $client->$acc();
        $ent->data_set($ref['params']);
        $ent->match_set($ref['params']);
        $handle = '' === $ref['slot'] ? $ent->binary() : $ent->binary($ref['slot']);
        $call = $kase['slot'] ?? [];

        $got = null;
        $err = null;
        try {
            $got = 'put' === ($call['call'] ?? null)
                ? $handle->put($call['source'] ?? null, $call['opts'] ?? null, $call['ctrl'] ?? null)
                : $handle->bytes($call['opts'] ?? null, $call['ctrl'] ?? null);
        } catch (\Throwable $e) {
            $err = $e;
        }

        $out = $kase['out'] ?? [];
        if (null === ($out['err'] ?? null)) {
            $this->assertNull($err, "$label: failed unexpectedly: "
                . (null === $err ? '' : (($err->sdk_code ?? '') . ' ' . $err->getMessage())));
        } else {
            $this->assertNotNull($err, "$label: was expected to fail, and did not");
            if (1 === preg_match('/^status:(\d+)$/', (string)$out['err'], $m)) {
                $this->assertSame((int)$m[1], $err->status ?? null,
                    "$label: wrong status (" . $err->getMessage() . ')');
            } else {
                $this->assertSame($out['err'], $err->sdk_code ?? null,
                    "$label: wrong error code (" . $err->getMessage() . ')');
            }
        }
        if (null !== ($out['bytes'] ?? null)) {
            $this->assertSame(self::caseText($out['bytes']), (string)$got, "$label: bytes");
        }
        if (null !== ($out['info'] ?? null)) {
            $this->subset($handle->info(), $out['info'], "$label: info");
        }
        if (is_int($out['sent'] ?? null)) {
            $this->assertSame($out['sent'], count($sent), "$label: requests sent");
        } elseif (null !== ($out['sent'] ?? null)) {
            $this->assertNotEmpty($sent, "$label: nothing was sent");
            $this->subset($sent[count($sent) - 1], $out['sent'], "$label: sent");
        }
    }

    // The binary section drives a slot's handle rather than an operation.
    private function runBinarySection(array $cases, array &$failed): void
    {
        $ref = self::slotFor(self::buildClient([]));
        if (null === $ref) {
            fwrite(STDERR, "feature.binary: this SDK has no binary slot to drive\n");
            return;
        }
        $ran = 0;
        foreach ($cases as $raw) {
            $off = self::missingOption($raw);
            if (null !== $off) {
                fwrite(STDERR, sprintf("skip \"%s\": needs the %s option, which this SDK does not have\n",
                    $raw['name'] ?? '', $off));
                continue;
            }
            $kase = self::resolve(self::translated($raw), ['#SLOT1' => $ref['slot'], '#MEDIA' => $ref['media']]);
            $label = (string)($kase['name'] ?? '');
            $ran++;
            try {
                $this->runBinaryCase($kase, $ref);
            } catch (\Throwable $e) {
                $msg = $e->getMessage();
                $failed[] = str_starts_with($msg, $label) ? $msg : "$label: $msg";
            }
        }
        if (0 === $ran) {
            self::inert('feature.binary');
            return;
        }
        fwrite(STDERR, sprintf("feature.binary: ran %d of %d case(s) against slot %s\n",
            $ran, count($cases), json_encode($ref['slot'])));
    }

    /**
     * One case: refused at construction, or its steps run against a client of
     * its options, then what it expects of the requests, the sink and, for a
     * feature section, the feature's own record.
     */
    private function runCase(array $kase, array $byKey, ?string $feature = null): void
    {
        $label = (string)($kase['name'] ?? '');
        if (isset($kase['refused'])) {
            $this->refusal($kase, $label);
            return;
        }

        $sent = [];
        $at = [];
        $got = [];
        $sunk = [];
        $xsent = [];
        $xgot = [];
        $kase['feature'] = self::fromPageOne(self::sinks($kase['feature'] ?? null, $sunk));
        if (isset($kase['exchange'])) {
            $kase['options'] = is_array($kase['options'] ?? null) ? $kase['options'] : [];
            self::place($kase['options'], self::pathOf('system.fetch'),
                self::exchangeFetch($kase['exchange']['res'] ?? null, $xsent, $xgot));
        }
        $client = self::buildClient($kase, $sent, $at, $got);
        $schemes = self::declaredSchemes($client);

        // A case-level ctrl is one control every step shares. PHP passes
        // arrays by value, so the paging record is carried on by hand, as the
        // features reference describes.
        $shared = $kase['ctrl'] ?? null;
        foreach (($kase['op'] ?? []) as $step) {
            $op = isset($step['direct']) ? self::DIRECT : ($byKey[$step['op'] ?? ''] ?? null);
            $this->assertNotNull($op, "$label: no operation " . ($step['op'] ?? ''));
            if (is_array($shared) && isset($client->_paging['last'])) {
                $shared['paging'] = $client->_paging['last'];
            }
            $ctrl = $step['ctrl'] ?? $shared ?? [];
            $wanterr = $step['err'] ?? null;

            foreach (self::calls($client, $op, $step, $ctrl) as $err) {
                if (null === $err) {
                    $this->assertNull($wanterr,
                        "$label: {$op['key']} was expected to fail, and did not");
                    continue;
                }
                if ($err instanceof \PHPUnit\Framework\AssertionFailedError) {
                    throw $err;
                }
                $this->assertNotNull($wanterr,
                    "$label: {$op['key']} failed unexpectedly: " . $err->getMessage());
                if (is_string($wanterr)) {
                    // The CODE, not the message: make_error prefixes and
                    // humanises the text, so matching it would pass on any
                    // error that mentioned the word.
                    //
                    // `sdk_code`, not `code`: Exception::$code is a protected
                    // int on every PHP throwable, so the SDK carries its own
                    // string code beside it.
                    $code = property_exists($err, 'sdk_code') ? $err->sdk_code : null;
                    $this->assertSame($wanterr, $code,
                        "$label: wrong error code (" . $err->getMessage() . ')');
                }
            }
        }

        if (isset($kase['pace'])) {
            $most = self::busiest($at, (float)$kase['pace']['ms']);
            $this->assertLessThanOrEqual($kase['pace']['max'], $most,
                "$label: $most requests within {$kase['pace']['ms']} ms, "
                . "want at most {$kase['pace']['max']}");
        }

        if (isset($kase['sent'])) {
            $this->checkSent($sent, $got, $kase['sent'], $label, $schemes);
        }
        if (isset($kase['exchange']['sent'])) {
            $this->checkSent($xsent, $xgot, $kase['exchange']['sent'], "$label: exchange", $schemes);
        }
        if (isset($kase['sink'])) {
            $this->subset($sunk, $kase['sink'], "$label: sink");
        }
        if (null !== $feature) {
            $this->subset(self::record($client, $feature), $kase['out'] ?? [], "$label: _$feature");
        }
    }

    /**
     * #WAS and #NOW: a former path of one option alone, and the path that
     * option is set at now; #RETIRED: an option that is retired; #REQUIRED:
     * a required one that a test client, which is refused for none, starts
     * without. Each is one a case's options can hold: none is in the feature
     * or utility map, which its client is given whole.
     */
    private static function optionTokens(): array
    {
        $whole = [self::pathOf('feature'), self::pathOf('utility')];
        $held = function (string $path) use ($whole): bool {
            foreach ($whole as $at) {
                if ($path === $at || str_starts_with($path, $at . '.')) {
                    return false;
                }
            }
            return true;
        };
        $entries = ProjectNameSchema::option();
        ksort($entries, SORT_STRING);
        $sole = function (string $path) use ($held, $entries): bool {
            $count = 0;
            foreach ($entries as $e) {
                if (true === $e['active'] && in_array($path, $e['was'] ?? [], true)) {
                    $count++;
                }
            }
            return $held($path) && 1 === $count;
        };
        $start = ProjectNameSDK::test()->options;
        $tokens = [];
        foreach ($entries as $e) {
            if (!isset($tokens['#WAS']) && true === $e['active'] && $held($e['path'])) {
                foreach ($e['was'] ?? [] as $was) {
                    if ($sole($was)) {
                        $tokens['#WAS'] = $was;
                        $tokens['#NOW'] = $e['path'];
                        break;
                    }
                }
            }
            if (!isset($tokens['#RETIRED']) && null !== ($e['retired'] ?? null) && $held($e['path'])) {
                $tokens['#RETIRED'] = $e['path'];
            }
            if (!isset($tokens['#REQUIRED']) && true === $e['active'] && true === ($e['required'] ?? null)
                && !isset($e['feature']) && $held($e['path'])
                && in_array(Runner::walk($start, $e['path']), [null, ''], true)) {
                $tokens['#REQUIRED'] = $e['path'];
            }
        }
        return $tokens;
    }

    public function testCorpusCarriesAFeatureSection(): void
    {
        // A corpus with no `feature` section is a SKIP, not a failure. Each
        // project carries its OWN materialised copy of .sdk/test/test.json, so a
        // project scaffolded before the section existed legitimately has no cases
        // to run - and a hard assertion here turned that into a red suite in every
        // SDK on the fleet, for a corpus the project had simply not re-pulled yet.
        // The strict check belongs where the corpus is CONTROLLED: sdkgen's own
        // end-to-end lane supplies one and requires the cases to actually run.
        if (null === (self::corpus()['feature'] ?? null)) {
            $this->markTestSkipped(
                "this project's test.json has no `feature` section - re-scaffold the "
                . 'project with the current create-sdkgen to add it');
        }
        $this->assertNotNull(self::corpus()['feature']);
    }

    // With every operation needing an argument there is nothing to drive:
    // skip and say so, as the clean test does, rather than fail.
    public function testSdkHasAnOperationTheCorpusCanDrive(): void
    {
        if (empty(self::actingOps())) {
            $this->markTestSkipped('no declared operation completes against a plain 200 with no arguments (each needs a path parameter or a body); nothing for the corpus to drive');
        }
        $this->assertNotEmpty(self::actingOps());
    }

    public function testFeatureCorpus(): void
    {
        // Skip rather than run vacuously: with no section this asserts
        // nothing, which PHPUnit reports as RISKY - a third state that reads
        // like neither a pass nor a skip.
        if (null === (self::corpus()['feature'] ?? null)) {
            $this->markTestSkipped(
                "this project's test.json has no `feature` section - re-scaffold the "
                . 'project with the current create-sdkgen to add it');
        }

        $failed = [];
        $have = [];
        $names = array_keys(self::corpus()['feature'] ?? []);
        sort($names);
        foreach ($names as $name) {
            $section = self::corpus()['feature'][$name] ?? null;
            if (null === $section) {
                continue;
            }

            $cases = $section['basic']['set'] ?? [];
            $this->assertNotEmpty($cases,
                "corpus section feature.$name ran ZERO cases - a renamed "
                . 'section or an emptied fixture must fail loudly');

            if (!self::generated($name)) {
                // The one line every runner prints for an inert section.
                fwrite(STDERR, sprintf(
                    "feature.%s: inert (this SDK does not generate the feature)\n", $name));
                continue;
            }

            if ('binary' === $name) {
                $this->runBinarySection($cases, $failed);
                continue;
            }

            $byKey = $pairs = [];
            $action = self::usableAction();
            $alt = self::usableAlt();
            foreach ([$action, $alt] as $found) {
                if (null !== $found) {
                    $byKey[$found[0]['key']] = $found[0];
                }
            }

            $acts = self::actsOn([$name]);
            $actedOn = array_merge(...$acts['ops'], ...$acts['methods']);
            $usable = self::actingOps([$name]);
            if ([] === $usable && [] !== $actedOn) {
                fwrite(STDERR, sprintf(
                    "feature.%s: inert (this SDK has no usable operation the feature acts on: %s%s%s)\n",
                    $name, implode(', ', $actedOn), $acts['numbered'] ? ', by page number' : '',
                    $acts['whole'] ? ', answered with the records alone' : ''));
                continue;
            }

            $probe = self::buildClient([]);
            $ran = 0;
            foreach ($cases as $raw) {
                $unmet = self::requiredLacking($probe, $raw);
                if (null !== $unmet) {
                    fwrite(STDERR, sprintf("skip \"%s\": needs %s, which this SDK does not have\n",
                        $raw['name'] ?? '', $unmet));
                    continue;
                }
                $need = self::tokensUsed($raw);
                $features = [$name, ...self::featuresOf($raw)];
                $ops = self::actingOps($features);
                if ($need > count($ops)) {
                    fwrite(STDERR, sprintf(
                        "skip \"%s\": needs %d operation(s) its features act on, this SDK offers %d\n",
                        $raw['name'] ?? '', $need, count($ops)));
                    continue;
                }
                foreach ($ops as $o) {
                    $byKey[$o['key']] = $o;
                }

                $cached = in_array('cache', $features, true);
                $pair = $item = $other = null;
                preg_match_all('/#(?:READ|WRITE|ITEM|OTHER)\b/', json_encode($raw), $roles);
                if ([] !== $roles[0]) {
                    if (!array_key_exists((int) $cached, $pairs)) {
                        $pairs[(int) $cached] = self::usablePair($cached);
                    }
                    $pair = $pairs[(int) $cached];
                    if (null === $pair) {
                        fwrite(STDERR, sprintf(
                            "skip \"%s\": needs a read and a write of one entity%s, this SDK offers none\n",
                            $raw['name'] ?? '', $cached ? ' that drops it from a cache' : ''));
                        continue;
                    }
                    $item = $pair['item'];
                    if (in_array('#OTHER', $roles[0], true)) {
                        $other = self::usableOther($pair, self::actsOn($features), $cached);
                    }
                    foreach (array_filter([...array_values($pair), $other]) as $o) {
                        $byKey[$o['key']] = $o;
                    }
                }

                $lacking = null;
                $schemes = self::schemeTokens($probe, $raw['format'] ?? null);
                $optional = ['#ITEM' => $item, '#OTHER' => $other, '#ACTION' => $action,
                    '#ACTNAME' => $action, '#ALT' => $alt, '#ACCEPT' => $alt];
                foreach (self::SCHEME_TOKENS as $tok) {
                    $optional[$tok] = $schemes[$tok] ?? null;
                }
                foreach ($optional as $tok => $found) {
                    if (null === $found && 1 === preg_match('/' . $tok . '\b/', json_encode($raw))) {
                        $lacking = $tok;
                        break;
                    }
                }
                if (null !== $lacking) {
                    fwrite(STDERR, sprintf("skip \"%s\": needs %s, which this SDK cannot drive\n",
                        $raw['name'] ?? '', $lacking));
                    continue;
                }
                [$credential, $unslotted] = self::credentialOptions($probe, $raw['credential'] ?? null, $schemes);
                if (null !== $unslotted) {
                    fwrite(STDERR, sprintf("skip \"%s\": needs %s, which this SDK cannot drive\n",
                        $raw['name'] ?? '', $unslotted));
                    continue;
                }
                $raw['options'] = array_merge(is_array($raw['options'] ?? null) ? $raw['options'] : [], $credential);

                $missing = self::missingFeature($raw, $have);
                if (null !== $missing) {
                    fwrite(STDERR, sprintf(
                        "skip \"%s\": needs the %s feature, which this SDK does not generate\n",
                        $raw['name'] ?? '', $missing));
                    continue;
                }
                $off = self::missingOption($raw);
                if (null !== $off) {
                    fwrite(STDERR, sprintf("skip \"%s\": needs the %s option, which this SDK does not have\n",
                        $raw['name'] ?? '', $off));
                    continue;
                }

                $tokens = [];
                for ($i = 0; $i < $need; $i++) {
                    $tokens['#OP' . ($i + 1)] = $ops[$i]['key'];
                }
                if (null !== $pair) {
                    $tokens['#READ'] = $pair['read']['key'];
                    $tokens['#WRITE'] = $pair['write']['key'];
                    if (null !== $item) {
                        $tokens['#ITEM'] = $item['key'];
                    }
                    if (null !== $other) {
                        $tokens['#OTHER'] = $other['key'];
                    }
                }
                if (null !== $action) {
                    $tokens['#ACTION'] = $action[0]['key'];
                    $tokens['#ACTNAME'] = $action[1];
                }
                if (null !== $alt) {
                    $tokens['#ALT'] = $alt[0]['key'];
                    $tokens['#ACCEPT'] = $alt[1];
                }
                $tokens = array_merge($tokens, $schemes);
                $kase = self::resolve(self::translated($raw), $tokens);
                $label = (string)($kase['name'] ?? '');
                $ran++;

                // Every failing case is reported, not only the first.
                try {
                    $this->runCase($kase, $byKey, $name);
                } catch (\Throwable $e) {
                    $msg = $e->getMessage();
                    $failed[] = str_starts_with($msg, $label) ? $msg : "$label: $msg";
                }
            }

            // A section whose every case composes a feature this SDK does not
            // generate is inert, as one naming such a feature is.
            $absent = [];
            foreach (0 === $ran ? $cases : [] as $c) {
                $absent[] = self::missingFeature($c, $have);
            }
            if ([] !== $absent && !in_array(null, $absent, true)) {
                $absent = array_unique($absent);
                sort($absent);
                fwrite(STDERR, sprintf(
                    "feature.%s: inert (every case needs a feature this SDK does not generate: %s)\n",
                    $name, implode(', ', $absent)));
                continue;
            }
            if (0 === $ran) {
                self::inert("feature.$name");
                continue;
            }

            // Say how many ran. A partial run is legitimate (an SDK with one
            // operation skips the cases needing two) but it should be visible
            // rather than inferred from a green tick.
            fwrite(STDERR, sprintf(
                "feature.%s: ran %d of %d case(s) against %d operation(s)\n",
                $name, $ran, count($cases), count($usable)));
        }

        $this->assertSame([], $failed, count($failed) . ' feature corpus case(s) failed');
    }

    public function testCorpusCarriesAnOptionSection(): void
    {
        if (null === (self::corpus()['option'] ?? null)) {
            $this->markTestSkipped("this project's test.json has no `option` section - re-scaffold the "
                . 'project with the current create-sdkgen to add it');
        }
        $this->assertNotNull(self::corpus()['option']);
    }

    // A case needing an option this SDK does not have (#WAS, #RETIRED,
    // #REQUIRED) skips by name, and a section whose every case does is inert.
    public function testOptionCorpus(): void
    {
        if (null === (self::corpus()['option'] ?? null)) {
            $this->markTestSkipped("this project's test.json has no `option` section - re-scaffold the "
                . 'project with the current create-sdkgen to add it');
        }

        $failed = [];
        $have = [];
        $options = self::optionTokens();
        $probe = self::buildClient([]);
        $names = array_keys(self::corpus()['option']);
        sort($names);
        foreach ($names as $name) {
            $cases = self::corpus()['option'][$name]['basic']['set'] ?? [];
            $this->assertNotEmpty($cases, "corpus section option.$name ran ZERO cases");

            $ran = 0;
            $lacking = [];
            foreach ($cases as $raw) {
                $text = json_encode($raw);
                $need = self::tokensUsed($raw);
                $unmet = self::requiredLacking($probe, $raw);
                if (null !== $unmet) {
                    fwrite(STDERR, sprintf("skip \"%s\": needs %s, which this SDK does not have\n",
                        $raw['name'] ?? '', $unmet));
                    continue;
                }
                $absent = null;
                foreach (['#WAS', '#NOW', '#RETIRED', '#REQUIRED'] as $tok) {
                    if (!isset($options[$tok]) && 1 === preg_match('/' . $tok . '\b/', $text)) {
                        $absent = $tok;
                        break;
                    }
                }
                if (null !== $absent) {
                    fwrite(STDERR, sprintf("skip \"%s\": needs %s, which this SDK does not have\n",
                        $raw['name'] ?? '', $absent));
                    $lacking[] = $absent;
                    continue;
                }
                $schemes = self::schemeTokens($probe, $raw['format'] ?? null);
                $undriven = null;
                foreach (self::SCHEME_TOKENS as $tok) {
                    if (!isset($schemes[$tok]) && 1 === preg_match('/' . $tok . '\b/', $text)) {
                        $undriven = $tok;
                        break;
                    }
                }
                [$credential, $unslotted] = self::credentialOptions($probe, $raw['credential'] ?? null, $schemes);
                $undriven ??= $unslotted;
                if (null !== $undriven) {
                    fwrite(STDERR, sprintf("skip \"%s\": needs %s, which this SDK cannot drive\n",
                        $raw['name'] ?? '', $undriven));
                    continue;
                }
                $raw['options'] = array_merge(is_array($raw['options'] ?? null) ? $raw['options'] : [], $credential);
                $ops = self::actingOps(self::featuresOf($raw));
                if ($need > count($ops)) {
                    fwrite(STDERR, sprintf(
                        "skip \"%s\": needs %d operation(s) its features act on, this SDK offers %d\n",
                        $raw['name'] ?? '', $need, count($ops)));
                    continue;
                }
                $missing = self::missingFeature($raw, $have);
                if (null !== $missing) {
                    fwrite(STDERR, sprintf(
                        "skip \"%s\": needs the %s feature, which this SDK does not generate\n",
                        $raw['name'] ?? '', $missing));
                    continue;
                }
                $off = self::missingOption($raw);
                if (null !== $off) {
                    fwrite(STDERR, sprintf("skip \"%s\": needs the %s option, which this SDK does not have\n",
                        $raw['name'] ?? '', $off));
                    continue;
                }

                $tokens = array_merge($options, $schemes);
                for ($i = 0; $i < $need; $i++) {
                    $tokens['#OP' . ($i + 1)] = $ops[$i]['key'];
                }
                $kase = self::resolve(self::translated($raw), $tokens);
                $label = (string)($kase['name'] ?? '');
                $ran++;
                try {
                    $this->runCase($kase, array_column($ops, null, 'key'));
                } catch (\Throwable $e) {
                    $msg = $e->getMessage();
                    $failed[] = str_starts_with($msg, $label) ? $msg : "$label: $msg";
                }
            }

            if (0 === $ran && count($lacking) === count($cases)) {
                $lacking = array_values(array_unique($lacking));
                sort($lacking);
                fwrite(STDERR, sprintf(
                    "option.%s: inert (every case needs an option this SDK does not have: %s)\n",
                    $name, implode(', ', $lacking)));
                continue;
            }
            if (0 === $ran) {
                self::inert("option.$name");
                continue;
            }
            fwrite(STDERR, sprintf("option.%s: ran %d of %d case(s)\n", $name, $ran, count($cases)));
        }

        $this->assertSame([], $failed, count($failed) . ' option corpus case(s) failed');
    }
}
