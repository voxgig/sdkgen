<?php
declare(strict_types=1);

// ProjectName SDK feature test
//
// Behavioural + coverage tests for the enterprise features shipped with
// this SDK. Each block runs only when its feature is present (see
// FtHarness::hasFeature), driving the real generated feature class through
// an offline harness pipeline against a simulated network. The harness is a
// faithful miniature of the real operation pipeline — the same hook order
// and short-circuit rules as the generated entity op code (PrePoint,
// PreSpec, PreRequest, PreResponse, PreResult, PreDone, PreUnexpected) —
// with no live server and no API-specific fixtures. Mirrors
// tm/ts/test/feature.test.ts + tm/ts/test/feature/harness.ts.
//
// Note: the harness failure path dispatches PreUnexpected, as make_error
// and an operation's catch path do in the real pipeline, which keeps the
// features' emit-once semantics covered.

require_once __DIR__ . '/../projectname_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\Framework\TestCase;

// A deterministic virtual clock: `now()` reads a counter that advances only
// when `sleep(ms)` is called, so timing-based features can be asserted
// without real delays.
class FtClock
{
    public float $t;

    public function __construct(float $start = 0.0)
    {
        $this->t = $start;
    }

    public function now(): callable
    {
        return function (): float {
            return $this->t;
        };
    }

    public function sleep(): callable
    {
        return function (mixed $ms): void {
            $this->t += is_numeric($ms) ? (float)$ms : 0.0;
        };
    }

    public function advance(float $ms): void
    {
        $this->t += $ms;
    }
}

// Control extension carrying the optional per-call fields some features
// read (audit: actor; paging: paging).
class FtCtrl extends ProjectNameControl
{
    public mixed $actor = null;
    public mixed $paging = null;
}

// Fake entity: just enough for Context::resolve_op and rbac's entity name.
class FtEntity
{
    private string $name;

    public function __construct(string $name)
    {
        $this->name = $name;
    }

    public function get_name(): string
    {
        return $this->name;
    }
}

// Fake client: the surface features touch — mode, features list, options
// map — plus dynamic diagnostic properties (_retry, _cache, ...).
#[\AllowDynamicProperties]
class FtClient
{
    public string $mode = 'test';
    public array $features = [];
    public array $options;
    private ProjectNameUtility $utility;

    public function __construct(ProjectNameUtility $utility, array $options)
    {
        $this->utility = $utility;
        $this->options = $options;
    }

    public function get_utility(): ProjectNameUtility
    {
        return $this->utility;
    }
}

// Records every transport call; an optional reply callback shapes the
// response (either a response array, or a full [response, err] tuple).
class FtRecorder
{
    public array $calls = [];
    public mixed $reply;

    public function __construct(?callable $reply = null)
    {
        $this->reply = $reply;
    }

    public function server(): callable
    {
        return function (ProjectNameContext $_ctx, string $url, array $fetchdef): array {
            $this->calls[] = ['url' => $url, 'fetchdef' => $fetchdef];
            $n = count($this->calls);
            if ($this->reply !== null) {
                $r = ($this->reply)($n, $fetchdef);
                if (is_array($r) && array_is_list($r) && count($r) === 2) {
                    return $r;
                }
                return [$r, null];
            }
            return [FtHarness::response(200, ['ok' => true, 'n' => $n]), null];
        };
    }
}

// Constructs a fake client wired with the given features (in init order —
// each transport-wrapping feature wraps the previous fetcher) and a mini
// operation pipeline.
class FtHarness
{
    private static ?array $feature_config = null;

    public FtClient $client;
    public ProjectNameUtility $utility;
    public ProjectNameContext $rootctx;

    // True when this SDK was generated with the named feature.
    public static function hasFeature(string $name): bool
    {
        if (self::$feature_config === null) {
            $config = ProjectNameConfig::shared_config();
            $f = $config['feature'] ?? [];
            self::$feature_config = is_array($f) ? $f : [];
        }
        return isset(self::$feature_config[$name]);
    }

    // Build a transport-shaped response the pipeline understands.
    public static function response(int $status, mixed $data = null, array $headers = []): array
    {
        $h = [];
        foreach ($headers as $k => $v) {
            $h[strtolower((string)$k)] = $v;
        }
        return [
            'status' => $status,
            'statusText' => $status < 400 ? 'OK' : 'ERR',
            'body' => 'not-used',
            'json' => function () use ($data) { return $data; },
            'headers' => $h,
        ];
    }

    // response as the SDK's own transport answers: the text it read, and the
    // values it parsed from it.
    public static function texted(string $text, array $headers = []): array
    {
        return array_merge(self::response(200, null, $headers), ['body' => $text,
            'json' => ProjectNameMedia::textJson($text, json_decode($text, true)), 'unreadable' => false]);
    }

    // A body that counts the times it is let go.
    public static function letGo(): object
    {
        return new class {
            public int $released = 0;

            public function close(): void
            {
                $this->released++;
            }
        };
    }

    // A response whose body counts the times it is let go.
    public static function held(int $status, object $body): array
    {
        return array_merge(self::response($status, ['ok' => $status < 400]), ['body' => $body]);
    }

    /**
     * @param array $features list of ['name' => ..., 'options' => [...]]
     */
    public function __construct(
        array $features,
        ?callable $server = null,
        string $base = 'http://api.test',
        array $headers = []
    ) {
        $utility = new ProjectNameUtility();
        $this->utility = $utility;

        $utility->fetcher = $server ?? function (ProjectNameContext $_ctx, string $_url, array $fetchdef): array {
            $method = strtoupper((string)($fetchdef['method'] ?? 'GET'));
            return [self::response(200, ['ok' => true, 'method' => $method]), null];
        };

        $this->client = new FtClient($utility, Runner::atPath([
            'base' => $base,
            'headers' => $headers,
            'feature' => [],
        ]));

        $this->rootctx = ($utility->make_context)([
            'client' => $this->client,
            'utility' => $utility,
        ], null);

        // Instantiate + init the requested features (skipping any not present
        // in this SDK), then fire PostConstruct.
        foreach ($features as $fspec) {
            $name = $fspec['name'];
            if (!self::hasFeature($name)) {
                continue;
            }
            $f = ProjectNameConfig::make_feature($name);
            $fopts = array_merge(['active' => true], $fspec['options'] ?? []);
            $this->client->options['feature'][$f->get_name()] = $fopts;
            $f->init($this->rootctx, $fopts);
            $this->client->features[] = $f;
        }

        ($utility->feature_hook)($this->rootctx, 'PostConstruct');
    }

    // Registers a secret value with the SDK's own clean configuration, as
    // make_options registers a credential.
    public function registerSecret(string $value): \stdClass
    {
        $cfg = $this->cleanConfig();
        ($this->utility->clean_add)($this->rootctx, $value);
        return $cfg;
    }

    // The SDK's own clean configuration, installed as make_options does.
    public function cleanConfig(): \stdClass
    {
        if (!$this->rootctx->cleancfg instanceof \stdClass) {
            $this->rootctx->cleancfg =
                ProjectNameClean::config(ProjectNameClean::defaults());
        }
        return $this->rootctx->cleancfg;
    }

    public function feature(string $name): mixed
    {
        foreach ($this->client->features as $f) {
            if ($f->get_name() === $name) {
                return $f;
            }
        }
        return null;
    }

    private static function defaultMethod(string $op): string
    {
        if ($op === 'create') {
            return 'POST';
        }
        if ($op === 'update' || $op === 'patch') {
            return 'PATCH';
        }
        if ($op === 'remove') {
            return 'DELETE';
        }
        return 'GET';
    }

    private static function buildUrl(ProjectNameSpec $spec): string
    {
        $keys = [];
        foreach ($spec->query as $k => $v) {
            if ($v !== null) {
                $keys[] = $k;
            }
        }
        sort($keys);
        $parts = [];
        foreach ($keys as $k) {
            $parts[] = rawurlencode((string)$k) . '=' . rawurlencode((string)$spec->query[$k]);
        }
        $qs = implode('&', $parts);
        return $spec->base . $spec->path . ($qs !== '' ? '?' . $qs : '');
    }

    // Run one operation through the mini pipeline (mirrors the generated
    // entity op fragment: hook, short-circuit, transport, hook, ...).
    public function op(array $o = []): array
    {
        $entity = $o['entity'] ?? 'widget';
        $opname = $o['op'] ?? 'load';
        $method = $o['method'] ?? self::defaultMethod($opname);
        $utility = $this->utility;

        $ctx = ($utility->make_context)([
            'opname' => $opname,
            'client' => $this->client,
            'utility' => $utility,
            'entity' => new FtEntity($entity),
            'reqmatch' => $o['reqmatch'] ?? [],
            'reqdata' => $o['reqdata'] ?? [],
        ], $this->rootctx);

        $ctrl = new FtCtrl();
        $co = $o['ctrl'] ?? [];
        $ctrl->actor = $co['actor'] ?? null;
        $ctrl->paging = $co['paging'] ?? null;
        if (isset($co['explain']) && is_array($co['explain'])) {
            $ctrl->explain = $co['explain'];
        }
        if (isset($co['transfer'])) {
            $ctrl->transfer = $co['transfer'];
            $ctx->transfer = $co['transfer'];
        }
        $ctx->ctrl = $ctrl;
        $ctx->point = $o['point'] ?? null;

        ($utility->feature_hook)($ctx, 'PostConstructEntity');

        ($utility->feature_hook)($ctx, 'PrePoint');
        if (($ctx->out['point'] ?? null) instanceof ProjectNameError) {
            return $this->fail($ctx, $ctx->out['point']);
        }

        ($utility->feature_hook)($ctx, 'PreSpec');
        $given = Runner::atHome($this->client->options);
        $ctx->spec = new ProjectNameSpec([
            'method' => $method,
            'base' => $given['base'],
            'path' => $o['path'] ?? ('/' . $entity),
            'headers' => array_merge($given['headers'], $o['headers'] ?? []),
            'query' => $o['query'] ?? [],
            'body' => $o['body'] ?? null,
            'step' => 'start',
        ]);

        ($utility->feature_hook)($ctx, 'PreRequest');
        $ctx->spec->url = self::buildUrl($ctx->spec);

        $fetchdef = [
            'url' => $ctx->spec->url,
            'method' => $ctx->spec->method,
            'headers' => $ctx->spec->headers,
        ];
        if ($ctx->spec->body !== null) {
            $fetchdef['body'] = is_string($ctx->spec->body)
                ? $ctx->spec->body : json_encode($ctx->spec->body);
        }
        $ctx->out['fetchdef'] = $fetchdef;

        [$fetched, $fetch_err] = ($utility->fetcher)($ctx, $fetchdef['url'], $fetchdef);

        if (is_array($fetched)) {
            $ctx->response = new ProjectNameResponse($fetched);
        }

        ($utility->feature_hook)($ctx, 'PreResponse');

        $result = new ProjectNameResult([]);
        $ctx->result = $result;

        if ($fetch_err !== null) {
            $result->err = $fetch_err;
        } elseif (is_array($fetched)) {
            $result->status = is_numeric($fetched['status'] ?? null) ? (int)$fetched['status'] : -1;
            $result->status_text = (string)($fetched['statusText'] ?? '');
            $h = $fetched['headers'] ?? [];
            $result->headers = is_array($h) ? $h : [];
            $jf = $fetched['json'] ?? null;
            $result->body = is_callable($jf) ? $jf() : null;
            $result->resdata = $result->body;
            if ($result->status >= 400) {
                $result->err = $ctx->make_error('request_status',
                    "request: {$result->status}: {$result->status_text}");
            }
            if ($result->err === null) {
                $result->ok = true;
            }
        } else {
            $result->err = $ctx->make_error('op_failed', 'no response');
        }

        ($utility->feature_hook)($ctx, 'PreResult');
        ($utility->feature_hook)($ctx, 'PreDone');

        if ($result->ok) {
            return [
                'ok' => true, 'data' => $result->resdata, 'err' => null,
                'result' => $result, 'ctx' => $ctx,
            ];
        }
        return $this->fail($ctx, $result->err);
    }

    private function fail(ProjectNameContext $ctx, mixed $err): array
    {
        ($this->utility->feature_hook)($ctx, 'PreUnexpected');
        return [
            'ok' => false, 'data' => null, 'err' => $err,
            'result' => $ctx->result, 'ctx' => $ctx,
        ];
    }
}

class FeatureTest extends TestCase
{
    // What a feature that lists its records on the client keeps of them. The
    // default keeps a thousand.
    private const MAX_CASES = [[3, 2, ['max' => 2]], [3, 0, ['max' => 0]], [1001, 1000, []]];

    private static function held(FtHarness $h, string $prop): mixed
    {
        $cache = $h->feature('cache');
        return (new ReflectionProperty($cache, $prop))->getValue($cache);
    }

    private function needs(string ...$names): void
    {
        foreach ($names as $n) {
            if (!FtHarness::hasFeature($n)) {
                $this->markTestSkipped("feature '{$n}' not generated in this SDK");
            }
        }
    }

    private static function code(mixed $err): string
    {
        return ($err instanceof ProjectNameError) ? $err->sdk_code : '';
    }

    public function test_at_least_the_test_feature_is_present(): void
    {
        $this->assertTrue(FtHarness::hasFeature('test'));
    }


    // --- netsim -----------------------------------------------------------

    public function test_netsim_fixed_latency_then_delegate(): void
    {
        $this->needs('netsim');
        $clock = new FtClock();
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['latency' => 250, 'sleep' => $clock->sleep()]],
        ]);
        $res = $h->op(['op' => 'load', 'ctrl' => ['explain' => ['on' => true]]]);
        $this->assertTrue($res['ok']);
        $this->assertEquals(250, $clock->t);
        $this->assertSame(1, $h->client->_netsim['calls']);
        $this->assertSame(1, $res['ctx']->ctrl->explain['netsim']['calls']);
    }

    public function test_netsim_ranged_latency_samples_within_range(): void
    {
        $this->needs('netsim');
        $clock = new FtClock();
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => [
                'latency' => ['min' => 100, 'max' => 300], 'seed' => 7, 'sleep' => $clock->sleep(),
            ]],
        ]);
        $h->op(['op' => 'load']);
        $this->assertTrue($clock->t >= 100 && $clock->t < 300, 'latency in range, got ' . $clock->t);
    }

    public function test_netsim_equal_min_max_latency_is_exact(): void
    {
        $this->needs('netsim');
        $clock = new FtClock();
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => [
                'latency' => ['min' => 50, 'max' => 50], 'sleep' => $clock->sleep(),
            ]],
        ]);
        $h->op(['op' => 'load']);
        $this->assertEquals(50, $clock->t);
    }

    public function test_netsim_fail_times_returns_retryable_status(): void
    {
        $this->needs('netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['failTimes' => 2, 'failStatus' => 503]],
        ]);
        $this->assertSame(503, $h->op(['op' => 'load'])['result']->status);
        $this->assertSame(503, $h->op(['op' => 'load'])['result']->status);
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
    }

    public function test_netsim_fail_every_fails_every_nth_call(): void
    {
        $this->needs('netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['failEvery' => 2]],
        ]);
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
        $this->assertFalse($h->op(['op' => 'load'])['ok']);
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
    }

    public function test_netsim_fail_rate_with_seed_is_deterministic(): void
    {
        $this->needs('netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['failRate' => 1, 'seed' => 5]],
        ]);
        $this->assertFalse($h->op(['op' => 'load'])['ok']);
    }

    public function test_netsim_error_times_yields_connection_error(): void
    {
        $this->needs('netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['errorTimes' => 1]],
        ]);
        $this->assertSame('netsim_conn', self::code($h->op(['op' => 'load'])['err']));
    }

    public function test_netsim_offline_fails_every_call(): void
    {
        $this->needs('netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['offline' => true]],
        ]);
        $this->assertSame('netsim_offline', self::code($h->op(['op' => 'load'])['err']));
    }

    public function test_netsim_rate_limit_times_returns_429_and_retry_after(): void
    {
        $this->needs('netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['rateLimitTimes' => 1, 'retryAfter' => 3]],
        ]);
        $res = $h->op(['op' => 'load']);
        $this->assertSame(429, $res['result']->status);
        $this->assertSame('3', $res['result']->headers['retry-after']);
    }

    public function test_netsim_keeps_the_last_max_records(): void
    {
        $this->needs('netsim');
        foreach (self::MAX_CASES as [$records, $kept, $options]) {
            $h = new FtHarness([['name' => 'netsim', 'options' => ['errorTimes' => 1, 'failTimes' => 2] + $options]]);
            for ($n = 0; $n < $records; $n++) {
                $h->op();
            }
            $track = $h->client->_netsim;
            $this->assertSame([$records, $kept], [$track['calls'], count($track['applied'])]);
            $this->assertSame($kept > 0 ? 503 : null, $track['applied'][0]['failStatus'] ?? null);
        }
    }

    public function test_netsim_inactive_does_not_wrap(): void
    {
        $this->needs('netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['active' => false]],
        ]);
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
        $this->assertFalse(isset($h->client->_netsim));
    }

    // The body faults of netsim and of the test feature's net block, one
    // implementation behind both: each fetcher is driven on its own answers.
    private static function bodyFaultFetchers(array $net, int $status = 200, mixed $body = 'split'): array
    {
        $inner = function (ProjectNameContext $_c, string $_u, array $_d) use ($status, $body): array {
            $res = FtHarness::response($status);
            $res['body'] = null;
            $res['stream'] = 'split' === $body ? ['abcde', 'fghij'] : $body;
            return [$res, null];
        };
        $out = [];
        if (FtHarness::hasFeature('netsim')) {
            $h = new FtHarness([['name' => 'netsim', 'options' => $net]], $inner);
            $out[] = ['netsim', $h->rootctx, $h->utility->fetcher];
        }
        $out[] = ['test', (new FtHarness([]))->rootctx, (new ProjectNameTestFeature())->makeNetsim($net, $inner)];
        return $out;
    }

    private const MOVING = ['transfer' => ['slot' => '', 'direction' => 'read']];

    private static function drained(?array $res): array
    {
        $got = '';
        try {
            foreach ($res['stream'] ?? [] as $chunk) {
                $got .= $chunk;
            }
        } catch (ProjectNameError $err) {
            return [$got, $err->sdk_code];
        }
        return [$got, null];
    }

    public function test_netsim_body_cut_fails_the_body_once_after_its_bytes(): void
    {
        foreach (self::bodyFaultFetchers(['body' => ['cut' => ['after' => 4, 'times' => 1]]]) as [$name, $ctx, $f]) {
            [$res] = $f($ctx, 'u', self::MOVING);
            $this->assertSame(200, $res['status'], $name);
            $this->assertSame(['abcd', 'netsim_cut'], self::drained($res), $name);
            $this->assertSame(['abcdefghij', null], self::drained($f($ctx, 'u', self::MOVING)[0]), $name);
        }
    }

    public function test_netsim_body_corrupt_flips_its_byte_times_answers(): void
    {
        $flipped = 'abcdef' . chr(ord('g') ^ 0xff) . 'hij';
        foreach (self::bodyFaultFetchers(['body' => ['corrupt' => ['at' => 6, 'times' => 2]]]) as [$name, $ctx, $f]) {
            $this->assertSame([$flipped, null], self::drained($f($ctx, 'u', self::MOVING)[0]), $name);
            $this->assertSame([$flipped, null], self::drained($f($ctx, 'u', self::MOVING)[0]), $name);
            $this->assertSame(['abcdefghij', null], self::drained($f($ctx, 'u', self::MOVING)[0]), $name);
        }
    }

    public function test_netsim_body_stall_waits_through_the_injected_sleep(): void
    {
        $slept = [];
        $net = ['sleep' => function (mixed $ms) use (&$slept): void { $slept[] = $ms; },
            'body' => ['stall' => ['after' => 3, 'ms' => 250]]];
        foreach (self::bodyFaultFetchers($net) as [$name, $ctx, $f]) {
            $slept = [];
            $this->assertSame(['abcdefghij', null], self::drained($f($ctx, 'u', self::MOVING)[0]), $name);
            $this->assertSame([250], $slept, $name);
        }
    }

    public function test_netsim_body_fault_leaves_an_error_and_an_empty_answer_untouched(): void
    {
        $net = ['body' => ['cut' => ['after' => 1]]];
        foreach (self::bodyFaultFetchers($net, 404) as [$name, $ctx, $f]) {
            $this->assertSame(['abcdefghij', null], self::drained($f($ctx, 'u', self::MOVING)[0]), $name);
        }
        foreach (self::bodyFaultFetchers($net, 200, null) as [$name, $ctx, $f]) {
            [$res] = $f($ctx, 'u', self::MOVING);
            $this->assertNull($res['stream'], $name);
            $this->assertNull($res['body'], $name);
        }
    }

    public function test_netsim_body_fault_touches_only_a_transfer_counted_fail_closed(): void
    {
        foreach (self::bodyFaultFetchers(['body' => ['cut' => ['after' => 2, 'times' => -1]]]) as [$name, $ctx, $f]) {
            $this->assertSame(['abcdefghij', null], self::drained($f($ctx, 'u', [])[0]), $name);
            $this->assertSame(['ab', 'netsim_cut'], self::drained($f($ctx, 'u', self::MOVING)[0]), $name);
            $this->assertSame(['abcdefghij', null], self::drained($f($ctx, 'u', self::MOVING)[0]), $name);
        }
    }


    // --- retry ------------------------------------------------------------

    public function test_retry_retries_transient_failures_then_succeeds(): void
    {
        $this->needs('retry', 'netsim');
        $clock = new FtClock();
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['failTimes' => 2, 'failStatus' => 503]],
            ['name' => 'retry', 'options' => [
                'retries' => 3, 'minDelay' => 10, 'jitter' => false, 'sleep' => $clock->sleep(),
            ]],
        ]);
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
        $this->assertSame(2, $h->client->_retry['attempts']);
    }

    public function test_retry_gives_up_after_the_budget(): void
    {
        $this->needs('retry', 'netsim');
        $clock = new FtClock();
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['failTimes' => 9, 'failStatus' => 500]],
            ['name' => 'retry', 'options' => [
                'retries' => 2, 'minDelay' => 1, 'jitter' => false, 'sleep' => $clock->sleep(),
            ]],
        ]);
        $this->assertSame(500, $h->op(['op' => 'load'])['result']->status);
    }

    public function test_retry_keeps_the_last_max_records(): void
    {
        $this->needs('retry');
        foreach (self::MAX_CASES as [$records, $kept, $options]) {
            $clock = new FtClock();
            $rec = new FtRecorder(fn (int $n) => FtHarness::response($n <= $records ? 503 : 200, []));
            $h = new FtHarness([['name' => 'retry', 'options' => [
                'retries' => $records, 'minDelay' => 1, 'factor' => 1, 'jitter' => false, 'sleep' => $clock->sleep(),
            ] + $options]], $rec->server());
            $this->assertTrue($h->op()['ok']);
            $track = $h->client->_retry;
            $this->assertSame([$records, $kept], [$track['attempts'], count($track['retries'])]);
            $this->assertSame($kept > 0 ? 2 : null, $track['retries'][0]['attempt'] ?? null);
        }
    }

    public function test_retry_does_not_retry_a_non_retryable_status(): void
    {
        $this->needs('retry');
        $rec = new FtRecorder(function (int $_n) { return FtHarness::response(404); });
        $h = new FtHarness([
            ['name' => 'retry', 'options' => ['retries' => 3, 'minDelay' => 0]],
        ], $rec->server());
        $h->op(['op' => 'load']);
        $this->assertCount(1, $rec->calls);
    }

    public function test_retry_retries_a_transport_error_until_exhausted(): void
    {
        $this->needs('retry');
        $clock = new FtClock();
        $n = 0;
        $server = function (ProjectNameContext $ctx, string $_url, array $_fd) use (&$n): array {
            $n++;
            return [null, $ctx->make_error('boom', 'boom')];
        };
        $h = new FtHarness([
            ['name' => 'retry', 'options' => [
                'retries' => 2, 'minDelay' => 1, 'jitter' => false, 'sleep' => $clock->sleep(),
            ]],
        ], $server);
        $res = $h->op(['op' => 'load']);
        $this->assertFalse($res['ok']);
        $this->assertSame(3, $n);
        $this->assertSame('boom', self::code($res['err']));
    }

    public function test_retry_a_refusal_of_the_sdks_own_is_not_repeated_a_failure_is(): void
    {
        $this->needs('retry');
        $once = [1, 0, 0.0];
        $thrice = [3, 2, 3.0];
        foreach ([
            'fetch_getonly_block' => $once, 'fetch_tls' => $once, 'hmac_secret' => $once, 'request_aborted' => $once,
            'request_body_encode' => $once, 'timeout' => $thrice, 'netsim_conn' => $thrice, '' => $thrice,
        ] as $code => $want) {
            foreach ([true, false] as $thrown) {
                $clock = new FtClock();
                $calls = 0;
                $server = function (ProjectNameContext $ctx, string $_url, array $_fd) use (&$calls, $code, $thrown): array {
                    $calls++;
                    $err = $code === '' ? new \RuntimeException('no answer') : $ctx->make_error($code, 'no answer');
                    if ($thrown) {
                        throw $err;
                    }
                    return [null, $err];
                };
                $h = new FtHarness([
                    ['name' => 'retry', 'options' => [
                        'retries' => 2, 'minDelay' => 1, 'jitter' => false, 'sleep' => $clock->sleep(),
                    ]],
                ], $server);
                $this->assertFalse($h->op(['op' => 'load'])['ok']);
                $records = $h->client->_retry['retries'] ?? [];
                $this->assertSame($want, [$calls, count($records), $clock->t], $code);
            }
        }
    }

    public function test_retry_a_fingerprint_that_is_none_is_refused_once(): void
    {
        $this->needs('retry');
        $clock = new FtClock();
        $client = new ProjectNameSDK(Runner::atPath([
            'base' => 'https://127.0.0.1:1', 'auth' => ['active' => false], 'tls' => ['fingerprint' => 'none'],
            'feature' => ['retry' => ['active' => true, 'sleep' => $clock->sleep()]],
        ]));
        $res = $client->direct(['path' => '/w']);
        $this->assertSame(['fetch_tls', 0.0], [$res['err']->sdk_code, $clock->t]);
    }

    public function test_retry_honours_a_server_retry_after(): void
    {
        $this->needs('retry', 'netsim');
        $clock = new FtClock();
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['rateLimitTimes' => 1, 'retryAfter' => 2]],
            ['name' => 'retry', 'options' => [
                'retries' => 2, 'minDelay' => 10, 'maxDelay' => 60000,
                'jitter' => false, 'sleep' => $clock->sleep(),
            ]],
        ]);
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
        $this->assertEquals(2000, $clock->t);
    }

    public function test_retry_inactive_does_not_wrap(): void
    {
        $this->needs('retry');
        $rec = new FtRecorder(function (int $_n) { return FtHarness::response(503); });
        $h = new FtHarness([
            ['name' => 'retry', 'options' => ['active' => false]],
        ], $rec->server());
        $h->op(['op' => 'load']);
        $this->assertCount(1, $rec->calls);
    }

    public function test_retry_an_answer_it_tries_again_after_is_let_go_once(): void
    {
        $this->needs('retry');
        $clock = new FtClock();
        $bodies = [];
        $rec = new FtRecorder(function (int $n) use (&$bodies) {
            $bodies[] = FtHarness::letGo();
            return FtHarness::held($n < 3 ? 503 : 200, $bodies[$n - 1]);
        });
        $h = new FtHarness([
            ['name' => 'retry', 'options' => [
                'retries' => 3, 'minDelay' => 1, 'jitter' => false, 'sleep' => $clock->sleep(),
            ]],
        ], $rec->server());
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
        $released = array_map(fn (object $b): int => $b->released, $bodies);
        $this->assertSame([1, 1, 0], $released, 'the answers were let go ' . json_encode($released) . ' time(s)');
    }

    public function test_retry_an_answer_a_spent_stream_is_not_sent_again_for_is_let_go_once(): void
    {
        $this->needs('retry');
        $body = FtHarness::letGo();
        [$fetch] = $this->retrying(fn (int $_n) => FtHarness::held(503, $body), ['retries' => 3]);
        $err = $fetch(['method' => 'PUT', 'headers' => [], 'body' => self::stream('B')]);
        $this->assertSame('binary_source_spent', self::code($err));
        $this->assertSame(1, $body->released, "the answer was let go {$body->released} time(s)");
    }

    public function test_retry_an_answer_in_hand_as_the_wait_is_aborted_is_let_go_once(): void
    {
        $this->needs('retry');
        $body = FtHarness::letGo();
        $stopped = false;
        $rec = new FtRecorder(fn (int $_n) => FtHarness::held(503, $body));
        $h = new FtHarness([
            ['name' => 'retry', 'options' => [
                'retries' => 3, 'minDelay' => 1, 'jitter' => false,
                'sleep' => function (mixed $_ms) use (&$stopped): void {
                    $stopped = true;
                },
            ]],
        ], $rec->server());
        [$res, $err] = ($h->utility->fetcher)($h->rootctx, 'http://api.test/x', [
            'method' => 'GET', 'headers' => [],
            'signal' => function () use (&$stopped): bool {
                return $stopped;
            },
        ]);
        $this->assertNull($res);
        $this->assertSame('request_aborted', self::code($err));
        $this->assertSame(1, $body->released, "the answer was let go {$body->released} time(s)");
    }


    // --- timeout ------------------------------------------------------------

    public function test_timeout_a_slow_request_times_out(): void
    {
        $this->needs('timeout', 'netsim');
        $clock = new FtClock();
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['latency' => 80, 'sleep' => $clock->sleep()]],
            ['name' => 'timeout', 'options' => ['ms' => 10, 'now' => $clock->now()]],
        ]);
        $res = $h->op(['op' => 'load']);
        $this->assertSame('timeout', self::code($res['err']));
        $this->assertSame(1, $h->client->_timeout['count']);
    }

    public function test_timeout_a_fast_request_passes_and_annotates(): void
    {
        $this->needs('timeout');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'timeout', 'options' => ['ms' => 1000]],
        ], $rec->server());
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
        // The fetch definition carries the transport-level timeout hint.
        $this->assertEquals(1000, $rec->calls[0]['fetchdef']['timeout']);
    }

    public function test_timeout_zero_disables_the_deadline(): void
    {
        $this->needs('timeout');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'timeout', 'options' => ['ms' => 0]],
        ], $rec->server());
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
        $this->assertArrayNotHasKey('timeout', $rec->calls[0]['fetchdef']);
    }

    public function test_timeout_inactive_does_not_wrap(): void
    {
        $this->needs('timeout');
        $h = new FtHarness([
            ['name' => 'timeout', 'options' => ['active' => false]],
        ]);
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
    }

    public function test_timeout_a_deadline_ends_the_retry_beneath_it(): void
    {
        $this->needs('timeout', 'retry');
        $rec = new FtRecorder(function (int $_n, array $fetchdef): array {
            $end = microtime(true) + 5;
            while (microtime(true) < $end && !($fetchdef['signal'])()) {
                usleep(1000);
            }
            return [null, new \RuntimeException('the request was ended')];
        });
        $h = new FtHarness([
            ['name' => 'retry', 'options' => ['minDelay' => 1]],
            ['name' => 'timeout', 'options' => ['ms' => 30]],
        ], $rec->server());
        $this->assertSame('timeout', self::code($h->op(['op' => 'load'])['err']));
        $this->assertCount(1, $rec->calls, 'requests');
    }

    public function test_timeout_an_answer_that_comes_after_the_deadline_is_let_go_once(): void
    {
        $this->needs('timeout');
        $clock = new FtClock();
        $body = FtHarness::letGo();
        $rec = new FtRecorder(function (int $_n) use ($clock, $body) {
            $clock->advance(80);
            return FtHarness::held(200, $body);
        });
        $h = new FtHarness([
            ['name' => 'timeout', 'options' => ['ms' => 10, 'now' => $clock->now()]],
        ], $rec->server());
        $res = $h->op(['op' => 'load']);
        $this->assertSame('timeout', self::code($res['err']));
        $this->assertSame(1, $body->released, "the late answer was let go {$body->released} time(s)");
    }


    // --- ratelimit ----------------------------------------------------------

    public function test_ratelimit_throttles_once_the_burst_is_spent(): void
    {
        $this->needs('ratelimit');
        $clock = new FtClock();
        $h = new FtHarness([
            ['name' => 'ratelimit', 'options' => [
                'rate' => 1, 'burst' => 2, 'now' => $clock->now(), 'sleep' => $clock->sleep(),
            ]],
        ]);
        $h->op(['op' => 'load']);
        $h->op(['op' => 'load']);
        $h->op(['op' => 'load']);
        $this->assertSame(1, $h->client->_ratelimit['throttled']);
        $this->assertTrue($clock->t > 0);
    }

    public function test_ratelimit_burst_defaults_to_rate_and_refills(): void
    {
        $this->needs('ratelimit');
        $clock = new FtClock();
        $h = new FtHarness([
            ['name' => 'ratelimit', 'options' => [
                'rate' => 2, 'now' => $clock->now(), 'sleep' => $clock->sleep(),
            ]],
        ]);
        $h->op(['op' => 'load']);
        $h->op(['op' => 'load']);
        $clock->advance(1000); // refill
        $h->op(['op' => 'load']);
        $this->assertFalse(isset($h->client->_ratelimit));
    }


    // --- cache --------------------------------------------------------------

    public function test_cache_serves_a_repeated_read_from_cache(): void
    {
        $this->needs('cache');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'cache', 'options' => ['ttl' => 10000]],
        ], $rec->server());
        $a = $h->op(['op' => 'load', 'path' => '/w/1']);
        $b = $h->op(['op' => 'load', 'path' => '/w/1']);
        $this->assertCount(1, $rec->calls);
        $this->assertEquals($a['data'], $b['data']);
        $this->assertSame(1, $h->client->_cache['hit']);
    }

    public function test_cache_does_not_cache_non_get(): void
    {
        $this->needs('cache');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'cache'],
        ], $rec->server());
        $h->op(['op' => 'create', 'path' => '/w']);
        $h->op(['op' => 'create', 'path' => '/w']);
        $this->assertCount(2, $rec->calls);
    }

    public function test_cache_does_not_cache_a_non_2xx(): void
    {
        $this->needs('cache');
        $rec = new FtRecorder(function (int $_n) { return FtHarness::response(500); });
        $h = new FtHarness([
            ['name' => 'cache'],
        ], $rec->server());
        $h->op(['op' => 'load', 'path' => '/w']);
        $h->op(['op' => 'load', 'path' => '/w']);
        $this->assertCount(2, $rec->calls);
        $this->assertSame(2, $h->client->_cache['bypass']);
    }

    public function test_cache_does_not_cache_an_answer_that_says_to_ask_again(): void
    {
        $this->needs('cache');
        $rec = new FtRecorder(fn (int $n) => FtHarness::response(202, ['n' => $n],
            2 === $n ? [] : ['Retry-After' => '1']));
        $h = new FtHarness([['name' => 'cache']], $rec->server());
        $seen = [];
        for ($i = 0; $i < 3; $i++) {
            $seen[] = $h->op(['op' => 'load', 'path' => '/w'])['data']['n'];
        }
        $this->assertSame([1, 2, 2], $seen);
        $this->assertSame(['hit' => 1, 'miss' => 1, 'bypass' => 1], $h->client->_cache);
    }

    public function test_cache_an_answer_is_kept_as_its_text(): void
    {
        $this->needs('cache');
        $text = '{"id":"w1","list":[1,{"deep":true}],"whole":3,"part":1.5,"none":null,"empty":[],"bare":{}}';
        $rec = new FtRecorder(fn () => FtHarness::texted($text));
        $h = new FtHarness([['name' => 'cache', 'options' => ['ttl' => 10000]]], $rec->server());
        for ($n = 0; $n < 3; $n++) {
            $seen = $h->op(['path' => '/w/1']);
            $this->assertSame(json_decode($text, true), $seen['data']);
            $this->assertSame($text, $seen['ctx']->response->body);
        }
        $this->assertCount(1, $rec->calls);
        foreach (self::held($h, 'store') as $entry) {
            $this->assertNull($entry['snapshot']['data'], 'the entry holds a parsed body beside the text');
            $this->assertSame(strlen($text), $entry['size']);
        }
    }

    public function test_cache_a_byte_order_mark_stays_in_the_text_alone(): void
    {
        $this->needs('cache');
        $text = "\u{FEFF}" . '{"id":"w1"}';
        $rec = new FtRecorder(fn () => array_merge(FtHarness::texted('{"id":"w1"}'), ['body' => $text]));
        $h = new FtHarness([['name' => 'cache', 'options' => ['ttl' => 10000]]], $rec->server());
        for ($n = 0; $n < 2; $n++) {
            $seen = $h->op(['path' => '/w/1']);
            $this->assertSame(['id' => 'w1'], $seen['data']);
            $this->assertSame($text, $seen['ctx']->response->body);
        }
        $this->assertCount(1, $rec->calls);
        $this->assertSame([strlen($text)], array_column(self::held($h, 'store'), 'size'));
    }

    // Read from its text, the price would be an integer and the object an array.
    public function test_cache_values_come_back_as_the_transport_gave_them(): void
    {
        $this->needs('cache');
        $made = fn (): array => ['id' => 'w1', 'price' => 3.0, 'list' => [1, (object)['deep' => true]]];
        $want = serialize($made());
        foreach (['not-used', '{"id":"w1","price":3,"list":[1,{"deep":true}]}'] as $text) {
            $seed = $made();
            $rec = new FtRecorder(fn () => array_merge(FtHarness::response(200, $seed), ['body' => $text]));
            $h = new FtHarness([['name' => 'cache', 'options' => ['ttl' => 10000]]], $rec->server());
            for ($n = 0; $n < 2; $n++) {
                $seen = $h->op(['path' => '/w/1'])['data'];
                $this->assertSame($want, serialize($seen));
                $seen['list'][1]->deep = 'changed';
                $this->assertSame($want, serialize($seed), "a change reached the transport's own value");
            }
            $seed['list'][1]->deep = 'theirs';
            $this->assertSame($want, serialize($h->op(['path' => '/w/1'])['data']));
            $this->assertCount(1, $rec->calls);
        }
    }

    public function test_cache_keeps_what_a_wrapper_beneath_it_changed(): void
    {
        $this->needs('cache');
        $ours = ['id' => 'w1', 'price' => 3.0];
        foreach ([
            'its own json' => ['json' => fn () => $ours],
            'its own text' => ['json' => fn () => $ours, 'body' => '{"id":"w1","price":4}'],
        ] as $how => $change) {
            $rec = new FtRecorder(fn () => array_merge(FtHarness::texted('{"id":"w1","price":3}'), $change));
            $h = new FtHarness([['name' => 'cache', 'options' => ['ttl' => 10000]]], $rec->server());
            $this->assertSame($ours, $h->op(['path' => '/w/1'])['data'], $how);
            $this->assertSame($ours, $h->op(['path' => '/w/1'])['data'], $how);
            $this->assertCount(1, $rec->calls, $how);
        }
    }

    // No JSON, so that a reading of it shows.
    public function test_cache_a_miss_takes_the_value_the_transport_read_and_reads_no_text(): void
    {
        $this->needs('cache');
        $h = new FtHarness([['name' => 'cache', 'options' => ['ttl' => 10000]]],
            fn (): array => [array_merge(FtHarness::response(200),
                ['body' => 'unread', 'json' => ProjectNameMedia::textJson('unread', ['id' => 'w1'])]), null]);
        $this->assertSame(['id' => 'w1'], $h->op(['path' => '/w/1'])['data']);
        $this->assertSame([6], array_column(self::held($h, 'store'), 'size'));
    }

    public function test_cache_hands_on_unread_what_it_will_not_store(): void
    {
        $this->needs('cache');
        $long = str_repeat('x', 99);
        foreach ([
            'a text over the bound' => [FtHarness::texted('"' . $long . '"'), 0],
            'no lifetime' => [FtHarness::texted('"x"', ['cache-control' => 'no-store']), 0],
            // How long values are shows only once they are read.
            'values over the bound' => [FtHarness::response(200, $long), 1],
        ] as $what => [$res, $reads]) {
            $want = $res['json']();
            $seen = 0;
            $res['json'] = function () use (&$seen, $want): mixed {
                $seen++;
                return $want;
            };
            $h = new FtHarness([['name' => 'cache', 'options' => ['ttl' => 10000, 'size' => ['max' => 100]]]],
                fn (): array => [$res, null]);
            [$out] = ($h->utility->fetcher)($h->rootctx, 'http://api.test/w/1', ['method' => 'GET']);
            $this->assertSame($reads, $seen, $what);
            $this->assertSame($want, $out['json'](), $what);
            $this->assertSame(1, $h->client->_cache['bypass'], $what);
            $this->assertCount(0, self::held($h, 'store'), $what);
        }
    }

    public function test_cache_a_max_of_zero_or_below_stores_nothing(): void
    {
        $this->needs('cache');
        foreach ([0, -1] as $max) {
            $rec = new FtRecorder(fn (int $n) => FtHarness::texted('"' . $n . '"'));
            $h = new FtHarness([['name' => 'cache', 'options' => ['max' => $max]]], $rec->server());
            $this->assertSame(['1', '2'], [$h->op()['data'], $h->op()['data']], "max {$max}");
            $this->assertSame(['hit' => 0, 'miss' => 0, 'bypass' => 2], $h->client->_cache, "max {$max}");
            $this->assertCount(0, self::held($h, 'store'));
        }
    }

    public function test_cache_bounds_the_text_of_the_store(): void
    {
        $this->needs('cache');
        $sizes = ['/a' => 40, '/b' => 40, '/c' => 40, '/large' => 90, '/over' => 101];
        $calls = 0;
        $server = function (ProjectNameContext $_ctx, string $url) use ($sizes, &$calls): array {
            $calls++;
            return [FtHarness::texted('"' . str_repeat('x', $sizes[str_replace('http://api.test', '', $url)] - 2) . '"'), null];
        };
        $h = new FtHarness([['name' => 'cache', 'options' => ['ttl' => 10000, 'size' => ['max' => 100]]]], $server);
        foreach ([
            ['/a', 1, 40], ['/b', 2, 80],
            // The oldest goes, and the two newest stay.
            ['/c', 3, 80], ['/b', 3, 80], ['/c', 3, 80],
            // Longer than the bound by itself: handed on whole, and nothing goes.
            ['/over', 4, 80], ['/b', 4, 80],
            ['/large', 5, 90], ['/large', 5, 90], ['/b', 6, 40],
        ] as $n => [$path, $wanted, $total]) {
            $data = $h->op(['path' => $path])['data'];
            $this->assertSame([$sizes[$path] - 2, $wanted, $total],
                [strlen($data), $calls, self::held($h, 'size')], "read {$n}, {$path}");
        }
        $this->assertSame(1, $h->client->_cache['bypass']);
    }

    public function test_cache_an_entry_gives_its_text_back(): void
    {
        $this->needs('cache');
        $clock = new FtClock();
        $rec = new FtRecorder(fn (int $n) => 9 === $n ? FtHarness::response(500) : FtHarness::texted('"' . $n . '"'));
        $h = new FtHarness([['name' => 'cache', 'options' => ['ttl' => 10000, 'max' => 2, 'now' => $clock->now()]]],
            $rec->server());
        foreach ([
            ['load', '/a', 0, 3],
            ['load', '/a', 20000, 3], // replaces the expired one
            ['load', '/b', 0, 6],
            ['load', '/c', 0, 6], // evicts /a
            ['update', '/b', 0, 3],
            ['update', '/c', 0, 0],
            ['load', '/d', 0, 3],
            ['load', '/e', 20000, 6],
            ['load', '/d', 0, 3], // expired, and the read then failed
        ] as [$op, $path, $wait, $total]) {
            $clock->advance($wait);
            $h->op(['op' => $op, 'path' => $path]);
            $this->assertSame($total, self::held($h, 'size'), "{$op} {$path}");
        }
    }

    public function test_cache_a_body_that_declares_another_type_than_json_passes_by_unread(): void
    {
        $this->needs('cache');
        $sent = [];
        $rec = new FtRecorder(function (int $n) use (&$sent) {
            $res = FtHarness::response(200, null, ['content-type' => 'audio/wav']);
            $res['body'] = 'RIFF' . $n;
            $sent[] = $res;
            return $res;
        });
        $h = new FtHarness([
            ['name' => 'cache'],
        ], $rec->server());
        $a = $h->op(['op' => 'load', 'path' => '/w/1/audio'])['ctx']->response;
        $b = $h->op(['op' => 'load', 'path' => '/w/1/audio'])['ctx']->response;
        $this->assertCount(2, $rec->calls, 'the body was stored');
        $this->assertSame($sent[0]['json'], $a->json_func, 'the cache handed on a copy it had read');
        $this->assertSame('RIFF1', $a->body);
        $this->assertSame($sent[1]['json'], $b->json_func);
        $this->assertSame('RIFF2', $b->body);
        $this->assertSame(2, $h->client->_cache['bypass']);
    }

    public function test_cache_asks_each_time_for_the_answer_of_a_point_that_hands_out_a_link_to_a_file(): void
    {
        $this->needs('cache');
        $rec = new FtRecorder(fn (int $n) =>
            FtHarness::texted('{"url":"https://files.example.test/e1?sig=' . $n . '"}'));
        $h = new FtHarness([['name' => 'cache', 'options' => ['ttl' => 10000]]], $rec->server());
        $load = fn (array $point): string => $h->op(['op' => 'load', 'path' => '/episode/e1/audio-link',
            'point' => $point])['data']['url'];

        $linked = ['links' => [['url' => 'url', 'slot' => 'audio', 'dir' => 'read']]];
        $this->assertSame('https://files.example.test/e1?sig=1', $load($linked));
        $this->assertSame('https://files.example.test/e1?sig=2', $load($linked));
        $this->assertSame(['hit' => 0, 'miss' => 0, 'bypass' => 2], $h->client->_cache);
        $this->assertCount(0, self::held($h, 'store'));

        // Another point's answer is stored as before.
        $this->assertSame($load([]), $load([]));
        $this->assertCount(3, $rec->calls);
    }

    public function test_cache_an_answer_the_replay_stands_in_for_its_body_unread_is_let_go_once(): void
    {
        $this->needs('cache');
        $shapes = [];
        foreach ([['no reader', false, null], ['a null body', true, null], ['read by its json', true, null],
            ['another type than json', false, 'audio/wav']] as [$shape, $reads, $mtype]) {
            $body = FtHarness::letGo();
            $answer = FtHarness::held(200, $body);
            if (!$reads) {
                unset($answer['json']);
            }
            if ('a null body' === $shape) {
                $answer = ['stream' => $body, 'body' => null] + $answer;
            }
            if (null !== $mtype) {
                $answer['headers'] = ['content-type' => $mtype];
            }
            $rec = new FtRecorder(fn (int $_n) => $answer);
            $h = new FtHarness([
                ['name' => 'cache'],
            ], $rec->server());
            $h->op(['op' => 'load', 'path' => '/w/1']);
            $shapes[$shape] = $body->released;
        }
        $this->assertSame(['no reader' => 1, 'a null body' => 1, 'read by its json' => 0,
            'another type than json' => 0], $shapes,
            'the answers were let go ' . json_encode($shapes) . ' time(s)');
    }

    public function test_cache_refetches_after_the_ttl(): void
    {
        $this->needs('cache');
        $clock = new FtClock();
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'cache', 'options' => ['ttl' => 1000, 'now' => $clock->now()]],
        ], $rec->server());
        $h->op(['op' => 'load', 'path' => '/w']);
        $clock->advance(1500);
        $h->op(['op' => 'load', 'path' => '/w']);
        $this->assertCount(2, $rec->calls);
    }

    public function test_cache_evicts_the_oldest_entry_past_max(): void
    {
        $this->needs('cache');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'cache', 'options' => ['ttl' => 10000, 'max' => 1]],
        ], $rec->server());
        $h->op(['op' => 'load', 'path' => '/a']);
        $h->op(['op' => 'load', 'path' => '/b']); // evicts /a
        $h->op(['op' => 'load', 'path' => '/a']); // miss again
        $this->assertCount(3, $rec->calls);
    }

    public function test_cache_keys_on_the_request_headers(): void
    {
        $this->needs('cache');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'cache', 'options' => ['ttl' => 10000]],
        ], $rec->server());
        $h->op(['op' => 'load', 'path' => '/w/1', 'headers' => ['x-tenant' => 'tenant-a']]);
        $h->op(['op' => 'load', 'path' => '/w/1', 'headers' => ['X-Tenant' => 'tenant-b']]);
        $this->assertCount(2, $rec->calls);
        $h->op(['op' => 'load', 'path' => '/w/1', 'headers' => ['x-tenant' => 'tenant-b']]);
        $this->assertCount(2, $rec->calls);
        // As the text that goes out: a hook may set another value.
        foreach ([[['a', 'b'], 3], [['a', 'c'], 4], [['a', 'c'], 4], [['a' => 'c'], 4],
            [["\xfe"], 5], [["\xff"], 6], [true, 7], [1, 8]] as [$val, $calls]) {
            $h->op(['op' => 'load', 'path' => '/w/1', 'headers' => ['x-tenant' => $val]]);
            $this->assertCount($calls, $rec->calls, bin2hex(serialize($val)));
        }
    }

    public function test_cache_a_header_written_anew_for_each_call_stays_out_of_the_key(): void
    {
        $this->needs('cache', 'clienttrack', 'telemetry');
        // A feature, the names it gives its headers, and a header of the caller's.
        foreach ([
            ['clienttrack', [], 'X-Client-Id'],
            ['clienttrack', ['request' => 'X-Call'], 'X-Request-Id'],
            ['telemetry', [], 'X-Mine'],
            ['telemetry', ['trace' => 'X-A', 'span' => 'X-B', 'parent' => 'X-C'], 'traceparent'],
        ] as [$name, $headers, $own]) {
            $rec = new FtRecorder();
            $h = new FtHarness([
                ['name' => 'cache', 'options' => ['ttl' => 10000]],
                ['name' => $name, 'options' => ['headers' => $headers]],
            ], $rec->server());
            $sent = [];
            foreach ([[], [], [$own => 'a'], [$own => 'b'], [$own => 'b']] as $mine) {
                $h->op(['op' => 'load', 'path' => '/w/1', 'headers' => $mine]);
                $sent[] = count($rec->calls);
            }
            $this->assertSame([1, 1, 2, 3, 3], $sent, "{$name} beside {$own}");
        }
    }

    public function test_cache_idempotency_keys_keep_two_equal_writes_apart(): void
    {
        $this->needs('cache', 'idempotency');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'cache', 'options' => ['methods' => ['GET', 'POST']]],
            ['name' => 'idempotency'],
        ], $rec->server());
        $h->op(['op' => 'create', 'path' => '/w']);
        $h->op(['op' => 'create', 'path' => '/w']);
        $this->assertCount(2, $rec->calls);
    }

    public function test_cache_a_write_drops_its_collection(): void
    {
        $this->needs('cache');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'cache', 'options' => ['ttl' => 10000]],
        ], $rec->server());
        $paths = ['/w/1', '/w', '/w/1/part', '/other/1', '/w/2'];
        foreach ($paths as $p) {
            $h->op(['op' => 'load', 'path' => $p]);
        }
        $h->op(['op' => 'update', 'method' => 'PUT', 'path' => '/w/1']);
        foreach ($paths as $p) {
            $h->op(['op' => 'load', 'path' => $p]);
        }
        $this->assertCount(9, $rec->calls);
        $this->assertSame(2, $h->client->_cache['hit']);
    }

    public function test_cache_control_prevents_storing(): void
    {
        $this->needs('cache');
        foreach (['no-store', 'private', 'No-Cache', 'max-age=60, private'] as $control) {
            $rec = new FtRecorder(function (int $_n) use ($control) {
                return FtHarness::response(200, ['ok' => true], ['Cache-Control' => $control]);
            });
            $h = new FtHarness([
                ['name' => 'cache', 'options' => ['ttl' => 10000]],
            ], $rec->server());
            $h->op(['op' => 'load', 'path' => '/w']);
            $h->op(['op' => 'load', 'path' => '/w']);
            $this->assertCount(2, $rec->calls, $control);
        }
    }

    public function test_cache_max_age_caps_the_ttl(): void
    {
        $this->needs('cache');
        $clock = new FtClock();
        $rec = new FtRecorder(function (int $_n) {
            return FtHarness::response(200, ['ok' => true], ['cache-control' => 'max-age=1']);
        });
        $h = new FtHarness([
            ['name' => 'cache', 'options' => ['ttl' => 10000, 'now' => $clock->now()]],
        ], $rec->server());
        $h->op(['op' => 'load', 'path' => '/w']);
        $clock->advance(500);
        $h->op(['op' => 'load', 'path' => '/w']);
        $this->assertCount(1, $rec->calls);
        $clock->advance(600);
        $h->op(['op' => 'load', 'path' => '/w']);
        $this->assertCount(2, $rec->calls);
    }


    // --- idempotency ----------------------------------------------------------

    public function test_idempotency_adds_a_key_to_mutating_ops(): void
    {
        $this->needs('idempotency');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'idempotency'],
        ], $rec->server());
        $h->op(['op' => 'create', 'path' => '/w']);
        $this->assertNotNull($rec->calls[0]['fetchdef']['headers']['Idempotency-Key'] ?? null);
    }

    public function test_idempotency_adds_a_key_based_on_http_method(): void
    {
        $this->needs('idempotency');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'idempotency'],
        ], $rec->server());
        $h->op(['op' => 'act', 'method' => 'PUT', 'path' => '/w']);
        $this->assertNotNull($rec->calls[0]['fetchdef']['headers']['Idempotency-Key'] ?? null);
    }

    public function test_idempotency_leaves_reads_untouched(): void
    {
        $this->needs('idempotency');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'idempotency'],
        ], $rec->server());
        $h->op(['op' => 'load', 'path' => '/w/1']);
        $this->assertArrayNotHasKey('Idempotency-Key', $rec->calls[0]['fetchdef']['headers']);
    }

    public function test_idempotency_preserves_caller_key_and_custom_header(): void
    {
        $this->needs('idempotency');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'idempotency', 'options' => ['header' => 'X-Idem']],
        ], $rec->server());
        $h->op(['op' => 'create', 'path' => '/w', 'headers' => ['X-Idem' => 'caller-1']]);
        $this->assertSame('caller-1', $rec->calls[0]['fetchdef']['headers']['X-Idem']);
    }

    public function test_idempotency_injectable_keygen(): void
    {
        $this->needs('idempotency');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'idempotency', 'options' => ['keygen' => function () { return 'K-1'; }]],
        ], $rec->server());
        $h->op(['op' => 'create', 'path' => '/w']);
        $this->assertSame('K-1', $rec->calls[0]['fetchdef']['headers']['Idempotency-Key']);
        $this->assertSame('K-1', $h->client->_idempotency['last']);
    }

    public function test_idempotency_an_empty_header_option_reads_as_the_default(): void
    {
        $this->needs('idempotency');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'idempotency', 'options' => ['header' => '']],
        ], $rec->server());
        $h->op(['op' => 'create', 'path' => '/w']);
        $this->assertNotNull($rec->calls[0]['fetchdef']['headers']['Idempotency-Key'] ?? null);
        $this->assertTrue(ProjectNameTransfer::idempotent($h->rootctx,
            ['method' => 'POST', 'headers' => ['Idempotency-Key' => 'k1']]));
    }


    // --- rbac -----------------------------------------------------------------

    public function test_rbac_denies_before_any_call(): void
    {
        $this->needs('rbac');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'rbac', 'options' => [
                'rules' => ['widget.remove' => 'admin'], 'permissions' => [],
            ]],
        ], $rec->server());
        $res = $h->op(['op' => 'remove', 'path' => '/w/1']);
        $this->assertSame('rbac_denied', self::code($res['err']));
        $this->assertCount(0, $rec->calls);
        $this->assertSame(1, $h->client->_rbac['denied']);
    }

    public function test_rbac_allows_a_held_permission(): void
    {
        $this->needs('rbac');
        $h = new FtHarness([
            ['name' => 'rbac', 'options' => [
                'rules' => ['widget.remove' => 'admin'], 'permissions' => ['admin'],
            ]],
        ]);
        $this->assertTrue($h->op(['op' => 'remove', 'path' => '/w/1'])['ok']);
    }

    public function test_rbac_rule_by_op_name_and_wildcard_grant(): void
    {
        $this->needs('rbac');
        $h = new FtHarness([
            ['name' => 'rbac', 'options' => [
                'rules' => ['load' => 'read'], 'permissions' => ['*'],
            ]],
        ]);
        $this->assertTrue($h->op(['op' => 'load'])['ok']);
    }

    public function test_rbac_no_rule_allows_by_default_and_deny_true_blocks(): void
    {
        $this->needs('rbac');
        $allow = new FtHarness([
            ['name' => 'rbac', 'options' => ['permissions' => []]],
        ]);
        $this->assertTrue($allow->op(['op' => 'load'])['ok']);

        $deny = new FtHarness([
            ['name' => 'rbac', 'options' => ['deny' => true, 'permissions' => []]],
        ]);
        $this->assertSame('rbac_denied', self::code($deny->op(['op' => 'load'])['err']));
    }


    // --- metrics --------------------------------------------------------------

    public function test_metrics_counts_ok_and_err_per_op(): void
    {
        $this->needs('metrics', 'netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['failTimes' => 1, 'failStatus' => 500]],
            ['name' => 'metrics', 'options' => []],
        ]);
        $h->op(['op' => 'load']);
        $h->op(['op' => 'load']);
        $h->op(['op' => 'list']);
        $m = $h->client->_metrics;
        $this->assertSame(3, $m['total']['count']);
        $this->assertSame(2, $m['total']['ok']);
        $this->assertSame(1, $m['total']['err']);
        $this->assertSame(2, $m['ops']['widget.load']['count']);
    }

    public function test_metrics_injected_clock(): void
    {
        $this->needs('metrics');
        $t = 0;
        $h = new FtHarness([
            ['name' => 'metrics', 'options' => ['now' => function () use (&$t) { return $t += 10; }]],
        ]);
        $h->op(['op' => 'load']);
        $this->assertSame(1, $h->client->_metrics['total']['count']);
        $this->assertEquals(10, $h->client->_metrics['total']['totalMs']);
    }


    // --- sensitive names ------------------------------------------------------
    // clean masks a value by the name of its field, and an operation or an
    // actor is no field: a name holding a sensitive word reaches the sink in full.

    public function test_sensitive_names_metrics_the_sink_gets_the_counters_of_each_such_operation(): void
    {
        $this->needs('metrics');
        $seen = [];
        $h = new FtHarness([
            ['name' => 'metrics', 'options' => ['sink' => function ($m) use (&$seen) { $seen[] = $m; }]],
        ]);
        $h->op(['entity' => 'api_key_scope', 'op' => 'list']);
        $h->op(['entity' => 'token', 'op' => 'load']);
        $this->assertCount(2, $seen);
        $this->assertSame(1, $seen[1]['ops']['api_key_scope.list']['count']);
        $this->assertSame(1, $seen[1]['ops']['token.load']['count']);
        $this->assertSame(2, $seen[1]['total']['count']);
    }

    public function test_sensitive_names_cost_the_sink_gets_each_such_actor_and_operation(): void
    {
        $this->needs('cost');
        $sink = [];
        $h = new FtHarness([
            ['name' => 'cost', 'options' => [
                'unit' => 1,
                'sink' => function ($r) use (&$sink) { $sink[] = $r; },
            ]],
        ]);
        $h->op(['entity' => 'api_key_scope', 'op' => 'list', 'ctrl' => ['actor' => 'token-bot']]);
        $this->assertSame('api_key_scope', $sink[0]['entity']);
        $this->assertSame('token-bot', $sink[0]['actor']);
        $cost = $h->client->_cost;
        $this->assertEquals(['calls' => 1, 'amount' => 1], $cost['ops']['api_key_scope.list']);
        $this->assertEquals(['calls' => 1, 'amount' => 1], $cost['actors']['token-bot']);
    }


    // --- telemetry ------------------------------------------------------------

    public function test_telemetry_opens_spans_and_propagates_trace_headers(): void
    {
        $this->needs('telemetry');
        $rec = new FtRecorder();
        $spans = [];
        $h = new FtHarness([
            ['name' => 'telemetry', 'options' => [
                'exporter' => function ($s) use (&$spans) { $spans[] = $s; },
            ]],
        ], $rec->server());
        $res = $h->op(['op' => 'load']);
        $this->assertTrue($res['ok']);
        $this->assertCount(1, $h->client->_telemetry['spans']);
        $this->assertCount(1, $spans);
        $sent = $rec->calls[0]['fetchdef']['headers'];
        $this->assertSame($h->client->_telemetry['spans'][0]['traceId'], $sent['X-Trace-Id']);
        // preg_match rather than assertMatchesRegularExpression, which
        // PHPUnit 8 does not have.
        $this->assertSame(1, preg_match('/^00-.+-.+-01$/', (string) $sent['traceparent']),
            (string) $sent['traceparent']);
    }

    public function test_telemetry_records_a_failed_span_on_error(): void
    {
        $this->needs('telemetry', 'netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['failTimes' => 1, 'failStatus' => 500]],
            ['name' => 'telemetry', 'options' => []],
        ]);
        $h->op(['op' => 'load']);
        $this->assertFalse($h->client->_telemetry['spans'][0]['ok']);
    }

    public function test_telemetry_keeps_the_last_max_spans(): void
    {
        $this->needs('telemetry');
        foreach (self::MAX_CASES as [$records, $kept, $options]) {
            $exported = 0;
            $h = new FtHarness([['name' => 'telemetry', 'options' => [
                'exporter' => function () use (&$exported): void { $exported++; },
            ] + $options]]);
            for ($n = 1; $n <= $records; $n++) {
                $h->op(['entity' => 'w' . $n]);
            }
            $track = $h->client->_telemetry;
            $this->assertSame([$records, $kept, 0], [$exported, count($track['spans']), $track['active']]);
            $this->assertSame($kept > 0 ? 'w2.load' : null, $track['spans'][0]['name'] ?? null);
        }
    }

    public function test_telemetry_injected_idgen_and_clock(): void
    {
        $this->needs('telemetry');
        $h = new FtHarness([
            ['name' => 'telemetry', 'options' => [
                'idgen' => function (string $k) { return $k . '-X'; },
                'now' => function () { return 5; },
            ]],
        ]);
        $h->op(['op' => 'load']);
        $span = $h->client->_telemetry['spans'][0];
        $this->assertSame('trace-X', $span['traceId']);
        $this->assertEquals(0, $span['durationMs']);
    }


    // --- debug ----------------------------------------------------------------

    public function test_debug_a_max_of_zero_or_below_keeps_nothing(): void
    {
        $this->needs('debug');
        foreach ([0, -1] as $max) {
            $seen = 0;
            $h = new FtHarness([['name' => 'debug', 'options' => [
                'max' => $max, 'onEntry' => function () use (&$seen) { $seen++; },
            ]]]);
            $h->op(['op' => 'load']);
            $h->op(['op' => 'list']);
            $this->assertSame([0, 2], [count($h->client->_debug['entries']), $seen], "max {$max}");
        }
    }

    public function test_debug_captures_redacted_trace_and_honours_on_entry_and_max(): void
    {
        $this->needs('debug');
        $seen = [];
        $h = new FtHarness([
            ['name' => 'debug', 'options' => [
                'max' => 1, 'onEntry' => function ($e) use (&$seen) { $seen[] = $e; },
            ]],
        ]);
        $h->op(['op' => 'load', 'headers' => ['authorization' => 'Bearer secret']]);
        $h->op(['op' => 'list']);
        $this->assertCount(1, $h->client->_debug['entries']); // ring buffer capped at max
        $this->assertCount(2, $seen);
        $this->assertSame('[redacted]', $seen[0]['headers']['authorization']);
    }

    public function test_debug_captures_failures(): void
    {
        $this->needs('debug', 'netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['failTimes' => 1, 'failStatus' => 500]],
            ['name' => 'debug', 'options' => []],
        ]);
        $h->op(['op' => 'load']);
        $this->assertFalse($h->client->_debug['entries'][0]['ok']);
        $this->assertSame(500, $h->client->_debug['entries'][0]['status']);
    }

    public function test_debug_injected_clock_and_custom_redact(): void
    {
        $this->needs('debug');
        $h = new FtHarness([
            ['name' => 'debug', 'options' => [
                'now' => function () { return 7; }, 'redact' => ['x-secret'],
            ]],
        ]);
        $h->op(['op' => 'load', 'headers' => ['x-secret' => 'hide', 'x-ok' => 'show']]);
        $e = $h->client->_debug['entries'][0];
        $this->assertSame('[redacted]', $e['headers']['x-secret']);
        $this->assertSame('show', $e['headers']['x-ok']);
    }

    public function test_debug_trace_off_by_default_and_on_records_context_spec_fetchdef(): void
    {
        $this->needs('debug');
        $off = new FtHarness([['name' => 'debug']]);
        $off->op(['op' => 'load']);
        $this->assertArrayNotHasKey('trace', $off->client->_debug['entries'][0]);

        $h = new FtHarness([['name' => 'debug', 'options' => ['trace' => true]]]);
        $h->op(['op' => 'create', 'reqdata' => ['name' => 'w1'], 'query' => ['q' => 'x'],
            'body' => ['name' => 'w1'],
            'headers' => ['authorization' => 'Bearer secret', 'x-plain' => 'kept']]);
        $trace = $h->client->_debug['entries'][0]['trace'];
        $this->assertSame('create', $trace['context']['op']);
        $this->assertSame(['name'], $trace['context']['reqdata']);
        $this->assertSame('POST', $trace['spec']['method']);
        $this->assertSame(['q' => 'x'], $trace['spec']['query']);
        $this->assertSame(['name' => 'w1'], $trace['spec']['body']);
        $this->assertSame('[redacted]', $trace['spec']['headers']['authorization']);
        $this->assertSame('POST', $trace['fetchdef']['method']);
        $this->assertStringContainsString('q=x', $trace['fetchdef']['url']);
        $this->assertSame('kept', $trace['fetchdef']['headers']['x-plain']);
    }

    public function test_debug_trace_keeps_the_body_size_never_a_sensitive_field(): void
    {
        $this->needs('debug');
        $field = 'CANARY-PW-j4k8m2n6p0';
        $seen = [];
        $rec = new FtRecorder();
        $h = new FtHarness([['name' => 'debug', 'options' => [
            'trace' => true, 'onEntry' => function ($e) use (&$seen) { $seen[] = $e; },
        ]]], $rec->server());
        $data = ['name' => 'w1', 'password' => $field];
        $h->op(['op' => 'create', 'reqdata' => $data, 'body' => $data]);
        $sent = $rec->calls[0]['fetchdef']['body'];
        $this->assertIsString($sent);
        $this->assertStringContainsString($field, $sent);
        foreach (array_merge([$h->client->_debug['entries']], $seen) as $out) {
            $this->assertStringNotContainsString($field, json_encode($out, JSON_THROW_ON_ERROR));
        }
        $fetchdef = $h->client->_debug['entries'][0]['trace']['fetchdef'];
        $this->assertSame(strlen($sent), $fetchdef['bodySize']);
        $this->assertArrayNotHasKey('body', $fetchdef);
    }


    // --- audit ----------------------------------------------------------------

    public function test_audit_a_max_of_zero_or_below_keeps_nothing(): void
    {
        $this->needs('audit');
        foreach ([0, -1] as $max) {
            $sunk = 0;
            $h = new FtHarness([['name' => 'audit', 'options' => [
                'max' => $max, 'sink' => function () use (&$sunk) { $sunk++; },
            ]]]);
            $h->op(['op' => 'load']);
            $h->op(['op' => 'list']);
            $this->assertSame([0, 2], [count($h->client->_audit['records']), $sunk], "max {$max}");
        }
    }

    public function test_audit_one_record_per_op_with_sink_and_actor(): void
    {
        $this->needs('audit', 'netsim');
        $sink = [];
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['failTimes' => 1, 'failStatus' => 500]],
            ['name' => 'audit', 'options' => [
                'actor' => 'svc', 'max' => 5,
                'sink' => function ($r) use (&$sink) { $sink[] = $r; },
            ]],
        ]);
        $h->op(['op' => 'remove', 'path' => '/w/1']);
        $h->op(['op' => 'load', 'ctrl' => ['actor' => 'per-call']]);
        $recs = $h->client->_audit['records'];
        $this->assertCount(2, $recs);
        $this->assertSame('error', $recs[0]['outcome']);
        $this->assertSame('svc', $recs[0]['actor']);
        $this->assertSame('per-call', $recs[1]['actor']);
        $this->assertCount(2, $sink);
        $this->assertNotSame('', (string)$recs[0]['correlationId']);
    }

    public function test_audit_default_actor_and_injected_clock(): void
    {
        $this->needs('audit');
        $h = new FtHarness([
            ['name' => 'audit', 'options' => ['now' => function () { return 42; }]],
        ]);
        $h->op(['op' => 'load']);
        $rec = $h->client->_audit['records'][0];
        $this->assertSame('anonymous', $rec['actor']);
        $this->assertEquals(42, $rec['ts']);
    }


    // --- action keys ----------------------------------------------------------
    // A custom action is `$action` in the request argument, and its keys name
    // it: `<entity>.<op>:<action>`, most specific first.

    private const AUDIO = ['$action' => 'audio', 'id' => 'e1'];
    private const RECORD = ['id' => 'e1'];
    private const ACTION_RULES = ['episode.load' => 'read', 'episode.load:audio' => 'audio'];

    public function test_action_keys_rbac_the_record_is_granted_and_the_action_refused(): void
    {
        $this->needs('rbac');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'rbac', 'options' => ['rules' => self::ACTION_RULES, 'permissions' => ['read']]],
        ], $rec->server());
        $this->assertTrue($h->op(['entity' => 'episode', 'reqmatch' => self::RECORD])['ok']);
        $res = $h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO]);
        $this->assertSame('rbac_denied', self::code($res['err']));
        $this->assertStringContainsString('operation "load:audio"', $res['err']->getMessage());
        $this->assertCount(1, $rec->calls);
        $this->assertSame('audio', $h->client->_rbac['last']['action']);
    }

    public function test_action_keys_rbac_the_action_is_granted_and_the_record_refused(): void
    {
        $this->needs('rbac');
        $h = new FtHarness([
            ['name' => 'rbac', 'options' => ['rules' => self::ACTION_RULES, 'permissions' => ['audio']]],
        ]);
        $this->assertSame('rbac_denied',
            self::code($h->op(['entity' => 'episode', 'reqmatch' => self::RECORD])['err']));
        $this->assertArrayNotHasKey('action', $h->client->_rbac['last']);
        $this->assertTrue($h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO])['ok']);
    }

    public function test_action_keys_rbac_with_no_action_rule_an_action_falls_back_to_its_operation(): void
    {
        $this->needs('rbac');
        $h = new FtHarness([
            ['name' => 'rbac', 'options' => ['rules' => ['episode.load' => 'read'], 'permissions' => []]],
        ]);
        $this->assertSame('rbac_denied',
            self::code($h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO])['err']));
    }

    public function test_action_keys_rbac_a_data_op_reads_its_action_from_reqdata(): void
    {
        $this->needs('rbac');
        $h = new FtHarness([
            ['name' => 'rbac', 'options' => ['rules' => ['episode.create:upload' => 'write'], 'permissions' => []]],
        ]);
        $upload = ['$action' => 'upload'];
        $this->assertSame('rbac_denied',
            self::code($h->op(['op' => 'create', 'entity' => 'episode', 'reqdata' => $upload])['err']));
        $this->assertTrue($h->op(['op' => 'create', 'entity' => 'episode', 'reqmatch' => $upload])['ok']);
    }

    public function test_action_keys_metrics_an_action_is_counted_apart_from_its_operation(): void
    {
        $this->needs('metrics');
        $h = new FtHarness([['name' => 'metrics', 'options' => []]]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::RECORD]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO]);
        $m = $h->client->_metrics;
        $this->assertSame(3, $m['total']['count']);
        $this->assertSame(1, $m['ops']['episode.load']['count']);
        $this->assertSame(2, $m['ops']['episode.load:audio']['count']);
    }

    public function test_action_keys_audit_a_record_names_its_action_and_a_plain_one_has_none(): void
    {
        $this->needs('audit');
        $h = new FtHarness([['name' => 'audit', 'options' => []]]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::RECORD]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO]);
        $recs = $h->client->_audit['records'];
        $this->assertArrayNotHasKey('action', $recs[0]);
        $this->assertSame('load', $recs[0]['op']);
        $this->assertSame('audio', $recs[1]['action']);
        $this->assertSame('load', $recs[1]['op']);
    }

    public function test_action_keys_cost_an_action_is_priced_and_attributed_apart_from_its_operation(): void
    {
        $this->needs('cost');
        $sink = [];
        $h = new FtHarness([
            ['name' => 'cost', 'options' => [
                'rates' => ['episode.load' => 1, 'episode.load:audio' => 5],
                'sink' => function ($r) use (&$sink) { $sink[] = $r; },
            ]],
        ]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::RECORD]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO]);
        $cost = $h->client->_cost;
        $this->assertEquals(6, $cost['total']['amount']);
        $this->assertEquals(['calls' => 1, 'amount' => 1], $cost['ops']['episode.load']);
        $this->assertEquals(['calls' => 1, 'amount' => 5], $cost['ops']['episode.load:audio']);
        $this->assertArrayNotHasKey('action', $sink[0]);
        $this->assertSame('audio', $sink[1]['action']);
        $this->assertSame('audio', $cost['last']['action']);
    }

    public function test_action_keys_cost_an_action_with_no_rate_of_its_own_takes_its_operations(): void
    {
        $this->needs('cost');
        $h = new FtHarness([
            ['name' => 'cost', 'options' => ['rates' => ['episode.load' => 2, '*' => 9]]],
        ]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO]);
        $this->assertEquals(['calls' => 1, 'amount' => 2], $h->client->_cost['ops']['episode.load:audio']);
    }

    // An action is the caller's own string, so what a consumer reads of it is
    // cleaned; the rule or rate it names still matches the raw action.
    private const SECRET_ACTION = 'CANARY-ACTION-k9x2m7q4p1';
    private const SECRET_REQ = ['$action' => self::SECRET_ACTION, 'id' => 'e1'];

    private static function noKeyHolds(array $map, string $secret): bool
    {
        foreach (array_keys($map) as $k) {
            if (str_contains((string)$k, $secret)) {
                return false;
            }
        }
        return true;
    }

    public function test_action_keys_rbac_a_secret_action_is_cleaned_in_its_record(): void
    {
        $this->needs('rbac');
        $h = new FtHarness([
            ['name' => 'rbac', 'options' => [
                'rules' => ['episode.load:' . self::SECRET_ACTION => 'never'], 'permissions' => []]],
        ]);
        $h->registerSecret(self::SECRET_ACTION);
        $res = $h->op(['entity' => 'episode', 'reqmatch' => self::SECRET_REQ]);
        $this->assertSame('rbac_denied', self::code($res['err']));
        $last = $h->client->_rbac['last'];
        $this->assertSame('[redacted]', $last['action']);
        $this->assertStringNotContainsString(self::SECRET_ACTION, json_encode($last));
    }

    public function test_action_keys_metrics_a_secret_action_is_cleaned_in_its_bucket_name(): void
    {
        $this->needs('metrics');
        $h = new FtHarness([['name' => 'metrics', 'options' => []]]);
        $h->registerSecret(self::SECRET_ACTION);
        $h->op(['entity' => 'episode', 'reqmatch' => self::SECRET_REQ]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO]);
        $ops = $h->client->_metrics['ops'];
        $this->assertTrue(self::noKeyHolds($ops, self::SECRET_ACTION), implode(', ', array_keys($ops)));
        $this->assertSame(1, $ops['episode.load:[redacted]']['count']);
        $this->assertSame(1, $ops['episode.load:audio']['count']);
    }

    public function test_action_keys_cost_a_secret_action_is_cleaned_in_its_bucket_name(): void
    {
        $this->needs('cost');
        $h = new FtHarness([
            ['name' => 'cost', 'options' => [
                'rates' => ['episode.load:' . self::SECRET_ACTION => 5, 'episode.load' => 1]]],
        ]);
        $h->registerSecret(self::SECRET_ACTION);
        $h->op(['entity' => 'episode', 'reqmatch' => self::SECRET_REQ]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO]);
        $ops = $h->client->_cost['ops'];
        $this->assertTrue(self::noKeyHolds($ops, self::SECRET_ACTION), implode(', ', array_keys($ops)));
        $this->assertEquals(['calls' => 1, 'amount' => 5], $ops['episode.load:[redacted]']);
        $this->assertEquals(['calls' => 1, 'amount' => 1], $ops['episode.load:audio']);
    }

    public function test_action_keys_a_sensitive_action_key_masks_the_action(): void
    {
        $this->needs('rbac', 'metrics', 'cost');
        $h = new FtHarness([
            ['name' => 'rbac', 'options' => ['rules' => ['episode.load:audio' => 'read'], 'permissions' => ['read']]],
            ['name' => 'metrics', 'options' => []],
            ['name' => 'cost', 'options' => ['rates' => ['episode.load:audio' => 3]]],
        ]);
        $h->cleanConfig()->keys[] = 'action';
        $this->assertTrue($h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO])['ok']);
        $this->assertSame('[redacted]', $h->client->_rbac['last']['action']);
        $this->assertSame(['episode.load:[redacted]'], array_keys($h->client->_metrics['ops']));
        $this->assertEquals(['episode.load:[redacted]' => ['calls' => 1, 'amount' => 3]], $h->client->_cost['ops']);
    }

    public function test_action_keys_a_secret_action_stays_raw_with_clean_off(): void
    {
        $this->needs('metrics');
        $h = new FtHarness([['name' => 'metrics', 'options' => []]]);
        $h->registerSecret(self::SECRET_ACTION)->active = false;
        $h->op(['entity' => 'episode', 'reqmatch' => self::SECRET_REQ]);
        $this->assertSame(1, $h->client->_metrics['ops']['episode.load:' . self::SECRET_ACTION]['count']);
    }


    // --- one call, one id -----------------------------------------------------

    public function test_telemetry_debug_and_audit_carry_one_calls_context_id(): void
    {
        $this->needs('telemetry', 'debug', 'audit');
        $h = new FtHarness([
            ['name' => 'telemetry'], ['name' => 'debug'], ['name' => 'audit'],
        ]);
        $h->op(['op' => 'load']);
        $h->op(['op' => 'list']);
        $calls = array_column($h->client->_audit['records'], 'correlationId');
        $this->assertCount(2, $calls);
        foreach ($calls as $id) {
            $this->assertIsString($id);
            $this->assertNotSame('', $id);
        }
        $this->assertNotSame($calls[0], $calls[1]);
        $this->assertSame($calls, array_column($h->client->_telemetry['spans'], 'correlationId'));
        $this->assertSame($calls, array_column($h->client->_debug['entries'], 'correlationId'));
    }


    // --- clienttrack ----------------------------------------------------------

    public function test_clienttrack_stable_client_id_unique_request_ids_ua(): void
    {
        $this->needs('clienttrack');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'clienttrack', 'options' => [
                'clientName' => 'Acme', 'clientVersion' => '2.0.0',
            ]],
        ], $rec->server());
        $h->op(['op' => 'load']);
        $h->op(['op' => 'load']);
        $h0 = $rec->calls[0]['fetchdef']['headers'];
        $h1 = $rec->calls[1]['fetchdef']['headers'];
        $this->assertSame('Acme/2.0.0', $h0['User-Agent']);
        $this->assertSame($h0['X-Client-Id'], $h1['X-Client-Id']);
        $this->assertNotSame($h0['X-Request-Id'], $h1['X-Request-Id']);
        $this->assertSame(2, $h->client->_clienttrack['requests']);
    }

    public function test_clienttrack_does_not_clobber_a_caller_user_agent(): void
    {
        $this->needs('clienttrack');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'clienttrack'],
        ], $rec->server());
        $h->op(['op' => 'load', 'headers' => ['User-Agent' => 'mine']]);
        $this->assertSame('mine', $rec->calls[0]['fetchdef']['headers']['User-Agent']);
    }

    public function test_clienttrack_injected_idgen_and_fixed_session(): void
    {
        $this->needs('clienttrack');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'clienttrack', 'options' => [
                'sessionId' => 'S1', 'idgen' => function (string $k) { return $k . '-1'; },
            ]],
        ], $rec->server());
        $h->op(['op' => 'load']);
        $this->assertSame('S1', $rec->calls[0]['fetchdef']['headers']['X-Client-Id']);
        $this->assertSame('request-1', $rec->calls[0]['fetchdef']['headers']['X-Request-Id']);
    }


    // --- paging ---------------------------------------------------------------

    // What the config says of a list's paging, the answer the list gets, the
    // requests it sends and the record it leaves. One with `answers` gets them
    // in turn, and its record is that of the last one.
    private const PAGING_CASES = <<<'JSON'
        [
          {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
            "res": {"cursor": "c1", "meta": {"after": "c2"}},
            "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
          {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
            "res": {"cursor": "c1", "meta": {"after": ""}},
            "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
            "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
            "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
            "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
          {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
            "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
            "bodies": [{"page": 1}, {"page": 2}]},
          {"name": "a more flag that wins over a cursor",
            "page": {"cursor": "body.page.end", "more": "body.page.more"},
            "res": {"has_more": true, "page": {"end": "c9", "more": false}},
            "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
          {"name": "a total", "page": {"total": "body.meta.count"},
            "res": {"meta": {"count": 240}},
            "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
          {"name": "a total the header states", "page": {"total": "body.meta.count"},
            "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
            "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
          {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
            "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
            "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
          {"name": "a route that takes a cursor", "query": ["cursor"],
            "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
          {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
            "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
          {"name": "a blank cursor",
            "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
            "urls": ["/w", "/w?cursor=c2"],
            "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
          {"name": "a blank header",
            "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
              {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
            "urls": ["/w", "/w?page=2"],
            "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
          {"name": "a cursor of 0", "query": ["cursor"],
            "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
            "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a next page of 0",
            "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
              {"res": {}, "headers": {"x-next-page": "0"}}],
            "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
          {"name": "a next page of false",
            "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
            "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
          {"name": "more pages by their number", "query": ["page"],
            "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
              {"res": {"has_more": false}}],
            "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "more pages by their number in the body", "fields": ["page"],
            "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
            "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
            "bodies": [{"page": 1}, {"page": 2}]},
          {"name": "more pages and nothing to ask with",
            "answers": [{"res": {"has_more": true}}],
            "urls": ["/w"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
          {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
            "answers": [{"res": {"next": "/w?page=1"}}],
            "urls": ["/w?limit=5&page=1"],
            "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
          {"name": "the page number just asked for", "query": ["page"],
            "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
            "urls": ["/w?page=1", "/w?page=2"],
            "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
          {"name": "a cursor that comes back",
            "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
            "urls": ["/w", "/w?cursor=c2"],
            "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
          {"name": "a scroll until a page is empty", "query": ["cursor"],
            "page": {"cursor": "headers.x-cursor"},
            "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
              {"res": [2], "headers": {"x-cursor": "s1"}},
              {"res": [], "headers": {"x-cursor": "s1"}}],
            "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
            "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
          {"name": "an empty page with a new cursor", "query": ["cursor"],
            "page": {"cursor": "headers.x-cursor"},
            "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
            "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a link beside the cursor just asked for", "query": ["cursor"],
            "answers": [{"res": {"next_cursor": "c2"}},
              {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
            "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
            "paging": {"cursor": null, "hasMore": false}},
          {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
            "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
            "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
          {"name": "a cursor beside an empty next cursor",
            "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
            "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a link to another origin",
            "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
            "urls": ["/w"],
            "paging": {"next": null, "foreign": "https://other.test/w?page=2",
              "hasMore": false, "unreachable": true}},
          {"name": "a URL for the next page",
            "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
            "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
          {"name": "a path for the next page",
            "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
            "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
          {"name": "a page number where a next is a link", "options": {"next": "url"},
            "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
            "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
          {"name": "a next that is a page number", "query": ["page"],
            "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
            "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
            "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
          {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
            "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
            "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
            "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
            "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
            "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
            "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a link inside a next",
            "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
              {"res": {"next": {"page": 4}}}],
            "urls": ["/w", "/w?after=2", "/w?after=3"],
            "paging": {"next": null, "cursor": null, "hasMore": false}},
          {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
            "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
            "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
          {"name": "a next that is a flag", "query": ["page"],
            "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
            "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
          {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
            "answers": [{"res": {"meta": {"after": true}}}],
            "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "an object where a cursor goes in the query", "query": ["cursor"],
            "answers": [{"res": {"next_cursor": {"id": 5}}}],
            "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
            "body": {"about": "x"},
            "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
              {"res": {"next_cursor": {}}}],
            "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
            "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
          {"name": "a page count", "query": ["page"],
            "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
            "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
            "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
            "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
            "bodies": [{"page": 1}, {"page": 2}]},
          {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
            "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
              {"res": {"pages": [3], "limit": 2, "total": 4}}],
            "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
          {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
            "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
              {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
            "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
          {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
            "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
            "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
          {"name": "a page size of 0", "query": ["page"],
            "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
            "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
          {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
            "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
            "urls": ["/w?page=1", "/w?page=2"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a next link whose URL holds a comma", "query": ["page"],
            "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
            "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a next page given as an object", "query": ["page"],
            "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
              {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
            "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
            "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
            "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count beside a link that is not next", "query": ["page"],
            "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
            "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count beside an empty header", "query": ["page"],
            "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
            "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count beside a next of null", "query": ["page"],
            "answers": [{"res": {"totalPages": 3, "next": null}}],
            "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
            "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
            "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count on a route that takes no page",
            "answers": [{"res": {"totalPages": 3}}],
            "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
            "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
              {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
            "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
            "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
              {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
            "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
          {"name": "a cursor under the name the model records", "query": ["marker"],
            "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
            "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
            "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
            "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
            "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
            "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
            "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
            "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
            "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
            "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a first page an option sets over the one the model records", "query": ["page"],
            "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
            "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
          {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
            "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
            "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
          {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
            "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
            "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
            "answers": [{"res": {"next_page": 2}}, {"res": {}}],
            "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
          {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
            "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
          {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
            "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
              {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
            "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
            "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
          {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
            "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
            "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
          {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
            "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
            "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
        ]
        JSON;

    // A point as the generated config writes it.
    private static function pagingPoint(array $case): array
    {
        if (isset($case['vars'])) {
            return ['kind' => 'graphql', 'method' => 'POST', 'graphql' => [
                'vars' => array_map(fn($name) => ['name' => $name], $case['vars']),
                'page' => ['connpath' => 'data.w', 'cursor' => 'pageInfo.endCursor',
                    'more' => 'pageInfo.hasNextPage'],
            ]];
        }
        $query = array_map(fn($name) => ['name' => $name, 'orig' => $name, 'kind' => 'query'],
            $case['query'] ?? []);
        $point = ['kind' => 'http', 'method' => 'GET', 'args' => ['query' => $query],
            'transform' => ['res' => '`body.items`']];
        foreach ($case['page'] ?? [] as $part => $held) {
            $point['transform']['page'][$part] = is_string($held) ? "`$held`" : $held;
        }
        return isset($case['fields'])
            ? array_merge($point, ['method' => 'POST', 'fields' => $case['fields']]) : $point;
    }

    public function test_paging_follows_what_the_config_says(): void
    {
        $this->needs('paging');
        foreach (json_decode(self::PAGING_CASES, true) as $case) {
            $answers = $case['answers'] ?? [$case];
            $rec = new FtRecorder(function (int $n) use ($answers) {
                $answer = $answers[min($n, count($answers)) - 1];
                return FtHarness::response(200, $answer['res'], $answer['headers'] ?? []);
            });
            $h = new FtHarness([
                ['name' => 'paging', 'options' => $case['options'] ?? []],
            ], $rec->server());
            $written = [];
            foreach ($case['urls'] as $n => $url) {
                $point = self::pagingPoint($case);
                $res = $h->op(['op' => 'list', 'method' => $point['method'], 'path' => '/w',
                    'point' => $point, 'body' => $case['body'] ?? null, 'ctrl' => ['paging' => $written]]);
                $written = $res['ctx']->ctrl->paging;
                $this->assertSame('http://api.test' . $url, $rec->calls[$n]['url'], $case['name']);
                if (isset($case['bodies'])) {
                    $this->assertEquals($case['bodies'][$n],
                        json_decode($rec->calls[$n]['fetchdef']['body'], true), $case['name']);
                }
                if ($n + 1 < count($answers)) {
                    $this->assertTrue($written['hasMore'], $case['name']);
                }
                foreach ($n + 1 === count($answers) ? $case['paging'] : [] as $part => $want) {
                    $this->assertSame($want, $written[$part] ?? null, $case['name'] . ': ' . $part);
                }
            }
        }
    }

    public function test_paging_stamps_page_limit_and_reads_header_signals(): void
    {
        $this->needs('paging');
        $rec = new FtRecorder(function (int $_n) {
            return FtHarness::response(200, ['items' => [1, 2]], [
                'x-next-page' => '2',
                'x-total-count' => '5',
                'link' => '</w?page=2>; rel="next"',
            ]);
        });
        $h = new FtHarness([
            ['name' => 'paging', 'options' => ['limit' => 2]],
        ], $rec->server());
        $res = $h->op(['op' => 'list', 'path' => '/w', 'point' => self::pagingPoint(['query' => ['page']])]);
        $this->assertStringContainsString('page=1', $rec->calls[0]['url']);
        $this->assertStringContainsString('limit=2', $rec->calls[0]['url']);
        $paging = $res['result']->paging;
        $this->assertEquals(2, $paging['nextPage']);
        $this->assertEquals(5, $paging['totalCount']);
        $this->assertSame('/w?page=2', $paging['next']);
        $this->assertTrue($paging['hasMore']);
    }

    public function test_paging_body_cursor_and_explicit_cursor_request(): void
    {
        $this->needs('paging');
        $rec = new FtRecorder(function (int $_n) {
            return FtHarness::response(200, ['nextCursor' => 'abc', 'hasMore' => true]);
        });
        $h = new FtHarness([
            ['name' => 'paging'],
        ], $rec->server());
        $res = $h->op(['op' => 'list', 'path' => '/w', 'ctrl' => ['paging' => ['cursor' => 'xyz']]]);
        $this->assertStringContainsString('cursor=xyz', $rec->calls[0]['url']);
        $this->assertSame('abc', $res['result']->paging['cursor']);
        $this->assertTrue($res['result']->paging['hasMore']);
    }

    public function test_paging_snake_case_signals_and_ctrl_write_back(): void
    {
        $this->needs('paging');
        $rec = new FtRecorder(function (int $n) {
            return FtHarness::response(200, 1 === $n
                ? ['has_more' => true, 'next_cursor' => 'c2']
                : ['has_more' => false]);
        });
        $h = new FtHarness([
            ['name' => 'paging'],
        ], $rec->server());
        $res = $h->op(['op' => 'list', 'path' => '/w', 'ctrl' => ['paging' => []]]);
        $this->assertTrue($res['result']->paging['hasMore']);
        $this->assertSame('c2', $res['result']->paging['cursor']);
        $written = $res['ctx']->ctrl->paging;
        $this->assertSame('c2', $written['cursor']);
        $this->assertTrue($written['hasMore']);
        // Arrays are values here, so the written-back record is passed on by hand.
        $res = $h->op(['op' => 'list', 'path' => '/w', 'ctrl' => ['paging' => $written]]);
        $this->assertStringContainsString('cursor=c2', $rec->calls[1]['url']);
        $this->assertFalse($res['ctx']->ctrl->paging['hasMore']);
        $this->assertNull($res['ctx']->ctrl->paging['cursor']);
    }

    public function test_paging_continues_from_written_back_next_page(): void
    {
        $this->needs('paging');
        $rec = new FtRecorder(function (int $n) {
            return FtHarness::response(200, 1 === $n ? ['next_page' => 2] : [],
                ['x-page' => (string) $n]);
        });
        $h = new FtHarness([
            ['name' => 'paging'],
        ], $rec->server());
        $res = $h->op(['op' => 'list', 'path' => '/w']);
        $written = $res['ctx']->ctrl->paging;
        $this->assertEquals(1, $written['page']);
        $this->assertEquals(2, $written['nextPage']);
        $this->assertTrue($written['hasMore']);
        $res = $h->op(['op' => 'list', 'path' => '/w', 'ctrl' => ['paging' => $written]]);
        $this->assertStringContainsString('page=2', $rec->calls[1]['url']);
        $this->assertFalse($res['ctx']->ctrl->paging['hasMore']);
    }

    public function test_paging_follows_a_link_to_a_server_the_operation_declares(): void
    {
        $this->needs('paging');
        $point = ['servers' => [['url' => 'https://files.api.test/v1']]];
        $link = 'https://files.api.test/v1/widget?after=b3';
        $rec = new FtRecorder(fn (int $n) => 1 === $n
            ? FtHarness::response(200, [1], ['link' => '<' . $link . '>; rel="next"'])
            : FtHarness::response(200, [2]));
        $h = new FtHarness([['name' => 'paging']], $rec->server());
        $res = $h->op(['op' => 'list', 'path' => '/widget', 'ctrl' => ['paging' => []], 'point' => $point]);
        $written = $res['ctx']->ctrl->paging;
        $this->assertNull($written['foreign']);
        $this->assertTrue($written['hasMore']);
        $res = $h->op(['op' => 'list', 'path' => '/widget', 'ctrl' => ['paging' => $written], 'point' => $point]);
        $this->assertSame(['http://api.test/widget', $link], array_column($rec->calls, 'url'));
        $this->assertFalse($res['ctx']->ctrl->paging['hasMore']);

        $other = new FtRecorder(fn (int $_n) => FtHarness::response(200, [1], ['link' => '<' . $link . '>; rel="next"']));
        $without = new FtHarness([['name' => 'paging']], $other->server());
        $res = $without->op(['op' => 'list', 'path' => '/widget', 'ctrl' => ['paging' => []]]);
        $this->assertSame($link, $res['ctx']->ctrl->paging['foreign']);
        $this->assertFalse($res['ctx']->ctrl->paging['hasMore']);
    }

    public function test_paging_keeps_a_path_from_a_declared_server_it_followed_on_that_server(): void
    {
        $this->needs('paging');
        $point = ['servers' => [['url' => 'https://files.api.test/v1']]];
        $links = ['<https://files.api.test/v1/widget?after=b3>; rel="next"', '</v1/widget?after=c4>; rel="next"'];
        $rec = new FtRecorder(fn (int $n) => FtHarness::response(200, [$n],
            isset($links[$n - 1]) ? ['link' => $links[$n - 1]] : []));
        $h = new FtHarness([['name' => 'paging']], $rec->server());
        $res = $h->op(['op' => 'list', 'path' => '/widget', 'ctrl' => ['paging' => []], 'point' => $point]);
        $res = $h->op(['op' => 'list', 'path' => '/widget', 'ctrl' => ['paging' => $res['ctx']->ctrl->paging],
            'point' => $point]);
        $this->assertSame('https://files.api.test/v1/widget?after=c4', $res['ctx']->ctrl->paging['next']);
        $res = $h->op(['op' => 'list', 'path' => '/widget', 'ctrl' => ['paging' => $res['ctx']->ctrl->paging],
            'point' => $point]);
        $this->assertSame(['http://api.test/widget', 'https://files.api.test/v1/widget?after=b3',
            'https://files.api.test/v1/widget?after=c4'], array_column($rec->calls, 'url'));
        $this->assertFalse($res['ctx']->ctrl->paging['hasMore']);
    }

    public function test_paging_non_list_op_is_not_paged(): void
    {
        $this->needs('paging');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'paging'],
        ], $rec->server());
        $h->op(['op' => 'load', 'path' => '/w/1', 'point' => self::pagingPoint(['query' => ['page']])]);
        $this->assertStringNotContainsString('page=', $rec->calls[0]['url']);
    }


    // --- streaming ------------------------------------------------------------

    public function test_streaming_streams_list_items(): void
    {
        $this->needs('streaming');
        $clock = new FtClock();
        $rec = new FtRecorder(function (int $_n) {
            return FtHarness::response(200, ['a', 'b', 'c']);
        });
        $h = new FtHarness([
            ['name' => 'streaming', 'options' => ['chunkDelay' => 5, 'sleep' => $clock->sleep()]],
        ], $rec->server());
        $res = $h->op(['op' => 'list', 'path' => '/w']);
        $this->assertTrue($res['result']->streaming);
        $seen = [];
        foreach (($res['result']->stream)() as $item) {
            $seen[] = $item;
        }
        $this->assertSame(['a', 'b', 'c'], $seen);
        $this->assertEquals(15, $clock->t);
        $this->assertSame(1, $h->client->_streaming['opened']);
    }

    public function test_streaming_batches_with_chunk_size(): void
    {
        $this->needs('streaming');
        $rec = new FtRecorder(function (int $_n) {
            return FtHarness::response(200, [1, 2, 3, 4, 5]);
        });
        $h = new FtHarness([
            ['name' => 'streaming', 'options' => ['chunkSize' => 2]],
        ], $rec->server());
        $res = $h->op(['op' => 'list', 'path' => '/w']);
        $batches = [];
        foreach (($res['result']->stream)() as $b) {
            $batches[] = $b;
        }
        $this->assertSame([[1, 2], [3, 4], [5]], $batches);
    }

    public function test_streaming_non_list_op_is_not_streamed(): void
    {
        $this->needs('streaming');
        $h = new FtHarness([
            ['name' => 'streaming'],
        ]);
        $res = $h->op(['op' => 'load']);
        $this->assertFalse($res['result']->streaming);
    }


    // --- proxy ----------------------------------------------------------------

    public function test_proxy_routes_through_proxy_and_invokes_agent_factory(): void
    {
        $this->needs('proxy');
        $rec = new FtRecorder();
        $agent_url = '';
        $h = new FtHarness([
            ['name' => 'proxy', 'options' => [
                'url' => 'http://proxy:8080',
                'agent' => function (string $u) use (&$agent_url) {
                    $agent_url = $u;
                    return ['a' => 1];
                },
            ]],
        ], $rec->server());
        $h->op(['op' => 'load']);
        $this->assertSame('http://proxy:8080', $rec->calls[0]['fetchdef']['proxy']);
        $this->assertSame(1, $rec->calls[0]['fetchdef']['dispatcher']['a']);
        $this->assertSame('http://proxy:8080', $agent_url);
        $this->assertSame(1, $h->client->_proxy['routed']);
    }

    public function test_proxy_bypasses_no_proxy_hosts(): void
    {
        $this->needs('proxy');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'proxy', 'options' => [
                'url' => 'http://proxy:8080', 'noProxy' => ['api.test'],
            ]],
        ], $rec->server(), 'http://api.test');
        $h->op(['op' => 'load']);
        $this->assertArrayNotHasKey('proxy', $rec->calls[0]['fetchdef']);
    }

    public function test_proxy_from_env_reads_https_proxy(): void
    {
        $this->needs('proxy');
        $prev = getenv('HTTPS_PROXY');
        putenv('HTTPS_PROXY=http://env-proxy:8080');
        try {
            $rec = new FtRecorder();
            $h = new FtHarness([
                ['name' => 'proxy', 'options' => ['fromEnv' => true]],
            ], $rec->server());
            $h->op(['op' => 'load']);
            $this->assertSame('http://env-proxy:8080', $rec->calls[0]['fetchdef']['proxy']);
        } finally {
            if ($prev === false) {
                putenv('HTTPS_PROXY');
            } else {
                putenv('HTTPS_PROXY=' . $prev);
            }
        }
    }

    public function test_proxy_from_env_fills_an_empty_option(): void
    {
        $this->needs('proxy');
        $vars = ['HTTPS_PROXY' => 'http://env-proxy:8080', 'NO_PROXY' => 'api.test'];
        $prev = [];
        foreach ($vars as $k => $v) {
            $prev[$k] = getenv($k);
            putenv("$k=$v");
        }
        try {
            foreach ([[[], null], [['other.test'], 'http://env-proxy:8080']] as [$no_proxy, $expected]) {
                $rec = new FtRecorder();
                $h = new FtHarness([
                    ['name' => 'proxy', 'options' => ['fromEnv' => true, 'url' => '', 'noProxy' => $no_proxy]],
                ], $rec->server(), 'http://api.test');
                $h->op(['op' => 'load']);
                $this->assertSame($expected, $rec->calls[0]['fetchdef']['proxy'] ?? null);
            }
        } finally {
            foreach ($prev as $k => $v) {
                putenv($v === false ? $k : "$k=$v");
            }
        }
    }

    public function test_proxy_inactive_or_no_url_is_a_no_op(): void
    {
        $this->needs('proxy');
        $rec = new FtRecorder();
        $h = new FtHarness([
            ['name' => 'proxy', 'options' => ['active' => false]],
        ], $rec->server());
        $h->op(['op' => 'load']);
        $this->assertArrayNotHasKey('proxy', $rec->calls[0]['fetchdef']);

        $rec2 = new FtRecorder();
        $h2 = new FtHarness([
            ['name' => 'proxy', 'options' => []],
        ], $rec2->server());
        $h2->op(['op' => 'load']);
        $this->assertArrayNotHasKey('proxy', $rec2->calls[0]['fetchdef']);

        $rec3 = new FtRecorder();
        $h3 = new FtHarness([
            ['name' => 'proxy', 'options' => ['url' => '', 'noProxy' => []]],
        ], $rec3->server());
        $h3->op(['op' => 'load']);
        $this->assertArrayNotHasKey('proxy', $rec3->calls[0]['fetchdef']);
    }


    // --- composition ------------------------------------------------------------

    public function test_cache_plus_netsim_a_hit_skips_the_simulated_failure(): void
    {
        $this->needs('cache', 'netsim');
        $h = new FtHarness([
            ['name' => 'netsim', 'options' => ['failEvery' => 2]],
            ['name' => 'cache', 'options' => ['ttl' => 10000]],
        ]);
        $this->assertTrue($h->op(['op' => 'load', 'path' => '/w'])['ok']);
        $this->assertTrue($h->op(['op' => 'load', 'path' => '/w'])['ok']);
        $this->assertSame(1, $h->client->_netsim['calls']);
    }

    // === file transfers: retry, metrics, audit, validate ===

    // A retry wrapped round a scripted transport; the fetch answers the
    // response, or the error.
    private function retrying(callable $reply, array $options = []): array
    {
        $rec = new FtRecorder($reply);
        $clock = new FtClock();
        $h = new FtHarness([['name' => 'retry', 'options' => array_merge(
            ['minDelay' => 0, 'jitter' => false, 'sleep' => $clock->sleep()], $options)]], $rec->server());
        $fetch = function (array $fetchdef) use ($h): mixed {
            [$res, $err] = ($h->utility->fetcher)($h->rootctx, 'http://api.test/x', $fetchdef);
            return $err ?? $res;
        };
        return [$fetch, $rec];
    }

    private static function stream(string $text): \Generator
    {
        yield $text;
    }

    private static function text(mixed $body): string
    {
        $out = '';
        foreach ($body as $chunk) {
            $out .= $chunk;
        }
        return $out;
    }

    public function test_file_transfer_retry_sends_a_stream_body_again_only_from_its_reopen(): void
    {
        $this->needs('retry');
        $bodies = [];
        $opened = 0;
        [$fetch, $rec] = $this->retrying(function (int $n, array $fd) use (&$bodies) {
            $bodies[] = self::text($fd['body']);
            return FtHarness::response($n < 3 ? 503 : 200);
        });
        $res = $fetch(['method' => 'PUT', 'headers' => [], 'body' => self::stream('B'),
            'reopen' => function () use (&$opened) { $opened++; return self::stream('B'); }]);
        $this->assertSame(200, $res['status']);
        $this->assertSame(2, $opened);
        $this->assertSame(['B', 'B', 'B'], $bodies);
        $this->assertNotSame($rec->calls[0]['fetchdef']['body'], $rec->calls[1]['fetchdef']['body']);
    }

    public function test_file_transfer_without_a_reopen_the_first_failure_is_final(): void
    {
        $this->needs('retry');
        [$fetch, $rec] = $this->retrying(fn (int $_n) => FtHarness::response(503));
        $err = $fetch(['method' => 'PUT', 'headers' => [], 'body' => self::stream('B')]);
        $this->assertCount(1, $rec->calls);
        $this->assertSame('binary_source_spent', self::code($err));
        $this->assertStringContainsString('status 503', $err->getMessage());
        $this->assertStringContainsString('cannot be sent again', $err->getMessage());
        $this->assertSame(503, $err->cause['status']);
    }

    public function test_file_transfer_a_stream_body_is_retried_only_on_a_repeatable_method(): void
    {
        $this->needs('retry');
        [$post, $prec] = $this->retrying(fn (int $_n) => FtHarness::response(503));
        $res = $post(['method' => 'POST', 'headers' => [], 'body' => self::stream('B'),
            'reopen' => fn () => self::stream('B')]);
        $this->assertCount(1, $prec->calls);
        $this->assertSame(503, $res['status']);

        [$keyed, $krec] = $this->retrying(fn (int $n) => FtHarness::response($n < 2 ? 503 : 200));
        $res = $keyed(['method' => 'POST', 'headers' => ['Idempotency-Key' => 'k1'],
            'body' => self::stream('B'), 'reopen' => fn () => self::stream('B')]);
        $this->assertSame(200, $res['status']);
        $this->assertCount(2, $krec->calls);

        [$bytes, $brec] = $this->retrying(fn (int $n) => FtHarness::response($n < 3 ? 503 : 200));
        $this->assertSame(200, $bytes(['method' => 'POST', 'headers' => [], 'body' => "\x01"])['status']);
        $this->assertCount(3, $brec->calls);
    }

    public function test_file_transfer_retry_never_rerequests_a_download_that_failed_inside_its_body(): void
    {
        $this->needs('retry');
        [$fetch, $rec] = $this->retrying(function (int $_n) {
            $body = (function () {
                yield 'half';
                throw new \RuntimeException('cut');
            })();
            return FtHarness::response(200) + ['stream' => $body];
        });
        $res = $fetch(['method' => 'GET', 'headers' => [],
            'transfer' => ['slot' => 'a', 'direction' => 'read']]);
        $this->assertSame(200, $res['status']);
        try {
            self::text($res['stream']);
            $this->fail('the body did not fail');
        } catch (\RuntimeException $e) {
            $this->assertSame('cut', $e->getMessage());
        }
        $this->assertCount(1, $rec->calls);
    }

    public function test_file_transfer_metrics_and_audit_count_the_bytes_a_transfer_moved(): void
    {
        $this->needs('metrics', 'audit');
        $h = new FtHarness([['name' => 'metrics'], ['name' => 'audit']]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO,
            'ctrl' => ['transfer' => new \ArrayObject(['slot' => 'audio', 'direction' => 'read', 'count' => 5])]]);
        $h->op(['entity' => 'episode', 'reqmatch' => self::AUDIO,
            'ctrl' => ['transfer' => new \ArrayObject(['slot' => 'audio', 'direction' => 'read', 'bytes' => 'ZQZ'])]]);
        $h->op(['entity' => 'episode', 'op' => 'update', 'reqdata' => ['$action' => 'audio'], 'body' => 'WXYZ',
            'ctrl' => ['transfer' => new \ArrayObject(['slot' => 'audio', 'direction' => 'write'])]]);
        $h->op(['entity' => 'episode', 'op' => 'list']);
        $m = $h->client->_metrics;
        $this->assertSame(['read' => 8, 'written' => 4], $m['total']['bytes']);
        $this->assertSame(['read' => 8, 'written' => 0], $m['ops']['episode.load:audio']['bytes']);
        $this->assertArrayNotHasKey('bytes', $m['ops']['episode.list']);
        $recs = $h->client->_audit['records'];
        $this->assertSame([['load', 'audio', 5], ['load', 'audio', 3], ['update', 'audio', 4], ['list', null, null]],
            array_map(fn ($r) => [$r['op'], $r['slot'] ?? null, $r['bytes'] ?? null], $recs));
        $this->assertArrayNotHasKey('slot', $recs[3]);
        $this->assertArrayNotHasKey('bytes', $recs[3]);
        $seen = json_encode(['m' => $m, 'recs' => $recs]);
        $this->assertStringNotContainsString('ZQZ', $seen);
        $this->assertStringNotContainsString('WXYZ', $seen);
    }

    private const VALIDATE_SPEC = ['episode' => ['op' => ['create' => [
        '`$OPEN`' => true, 'title' => '`$STRING`', 'audio' => '`$STRING`',
    ]]]];

    public function test_file_transfer_validate_checks_a_lifted_binary_field_as_file_content(): void
    {
        $this->needs('validate');
        $h = new FtHarness([]);
        $seen = [];
        $run = function (array $sources, array $options = [], array $reqdata = ['title' => 't'])
            use ($h, &$seen): ?ProjectNameError {
            $strict = $options['strict'] ?? false;
            $v = ProjectNameConfig::make_feature('validate');
            $v->init($h->rootctx, $options + ['active' => true,
                'onInvalid' => function ($x) use (&$seen) { $seen[] = $x; }]);
            $close = new \ReflectionMethod($v, '_close');
            $prop = new \ReflectionProperty($v, 'spec');
            $prop->setValue($v, $strict ? $close->invoke(null, self::VALIDATE_SPEC) : self::VALIDATE_SPEC);
            $ctx = ($h->utility->make_context)(['opname' => 'create', 'client' => $h->client,
                'utility' => $h->utility, 'entity' => new FtEntity('episode'),
                'reqdata' => $reqdata], $h->rootctx);
            $ctx->sources = $sources;
            $v->PreSpec($ctx);
            return $ctx->out['spec'] ?? null;
        };
        $src = ProjectNameBinary::bytes('RIFF-CONTENT', ['type' => 'audio/wav']);
        $this->assertNull($run(['audio' => $src]));
        $this->assertNull($run(['audio' => $src], ['strict' => true]));
        $this->assertNull($run(['audio' => [$src, "\x00\x01", 'text']]));
        $bad = $run(['audio' => 7]);
        $this->assertSame('validate_failed', self::code($bad));
        $this->assertStringContainsString('audio to be file content', $bad->getMessage());
        $this->assertStringContainsString('audio', $run([])->getMessage());
        $this->assertStringNotContainsString('RIFF-CONTENT', json_encode($seen));

        foreach (['throw', 'report'] as $mode) {
            foreach ([['t', 1], [5, 2]] as [$title, $count]) {
                $seen = [];
                $out = $run(['audio' => 7], ['mode' => $mode], ['title' => $title, 'password' => 'hunter22']);
                $this->assertSame($mode === 'report', $out === null);
                $this->assertSame([$count], array_map(fn ($r) => count($r['errs']), $seen), $mode);
                $this->assertStringContainsString('audio to be file content', $seen[0]['errs'][0]);
                $this->assertSame('[redacted]', $seen[0]['data']['password']);
            }
        }

        $ctx = ($h->utility->make_context)(['opname' => 'create', 'client' => $h->client,
            'utility' => $h->utility, 'entity' => new FtEntity('episode'), 'reqdata' => ['title' => $src],
            'point' => ['body' => ['kind' => 'multipart',
                'fields' => [['name' => 'audio', 'binary' => true], ['name' => 'title']]]]], $h->rootctx);
        $this->assertSame('binary_source_refused', self::code(ProjectNameBinaryUtility::liftSources($ctx)));
    }

    public function test_validate_holds_an_action_to_what_its_own_route_takes(): void
    {
        $this->needs('validate');
        $h = new FtHarness([]);
        $v = ProjectNameConfig::make_feature('validate');
        $v->init($h->rootctx, ['active' => true]);
        (new \ReflectionProperty($v, 'spec'))->setValue($v, ['episode' => [
            'op' => ['create' => ['`$OPEN`' => true, 'title' => '`$STRING`']],
            'action' => ['create' => ['publish' => ['title' => '`$ANY`', 'shelf' => '`$STRING`']]],
        ]]);
        foreach ([['publish', 'shelf', null], ['publish', 'title', 'shelf'],
            [null, 'shelf', 'title'], ['copy', 'title', null]] as [$action, $given, $lacks]) {
            $ctx = ($h->utility->make_context)(['opname' => 'create', 'client' => $h->client,
                'utility' => $h->utility, 'entity' => new FtEntity('episode'), 'reqdata' => [$given => 'a'],
                'point' => null === $action ? [] : ['select' => ['$action' => $action]]], $h->rootctx);
            $v->PreSpec($ctx);
            $err = $ctx->out['spec'] ?? null;
            $this->assertSame(null === $lacks, null === $err, "{$action} given {$given}");
            $this->assertStringContainsString(null === $lacks ? '' : "field {$lacks}", $err?->getMessage() ?? '');
        }
    }


    // === the test feature's byte store, at the mock transport ===

    private const FILE_POINT = [
        'parts' => ['doc', '{id}', 'file'], 'select' => ['$action' => 'file', 'exist' => ['id']],
        'args' => ['params' => [['name' => 'id', 'reqd' => true]]], 'alias' => [],
    ];

    private static function readPoint(): array
    {
        return self::FILE_POINT + ['response' => ['kind' => 'raw', 'media' => 'text/plain', 'binary' => true]];
    }

    private static function writePoint(): array
    {
        return self::FILE_POINT + ['body' => ['kind' => 'raw', 'media' => 'text/plain', 'binary' => true]];
    }

    private const CREATE_POINT = ['parts' => ['doc'], 'args' => [], 'alias' => [],
        'body' => ['kind' => 'multipart', 'media' => 'multipart/form-data',
            'fields' => [['name' => 'file', 'binary' => true], ['name' => 'title']]]];

    private static function storeConfig(): array
    {
        return ['entity' => ['doc' => ['op' => [
            'load' => ['points' => [['parts' => ['doc', '{id}'],
                'args' => ['params' => [['name' => 'id', 'reqd' => true]]]], self::readPoint()]],
            'update' => ['points' => [self::writePoint()]],
            'create' => ['points' => [self::CREATE_POINT]],
        ]]]];
    }

    private static function storeSeed(): array
    {
        return ['entity' => ['doc' => ['d1' => ['title' => 't']]],
            'binary' => ['doc' => ['d1' => ['file' => ['data' => '0123456789', 'type' => 'text/plain']]]]];
    }

    private function store(array $seeds): array
    {
        $utility = new ProjectNameUtility();
        $client = new FtClient($utility, []);
        $root = ($utility->make_context)(['client' => $client, 'utility' => $utility,
            'config' => self::storeConfig()], null);
        $inst = ProjectNameConfig::make_feature('test');
        $inst->init($root, $seeds);
        $call = function (string $opname, array $point, array $headers = [], mixed $body = null,
            ?array &$explain = null, array $match = ['id' => 'd1', '$action' => 'file'],
            array $data = ['$action' => 'file']) use ($utility, $client, $root): array {
            $ctx = ($utility->make_context)(['opname' => $opname, 'client' => $client, 'utility' => $utility,
                'entity' => new FtEntity('doc'), 'point' => $point, 'reqmatch' => $match, 'reqdata' => $data,
                'ctrl' => null === $explain ? [] : ['explain' => $explain]], $root);
            [$res] = ($utility->fetcher)($ctx, 'doc/d1/file', ['method' => 'GET', 'headers' => $headers,
                'body' => $body]);
            if (null !== $explain) {
                $explain = $ctx->ctrl->explain;
            }
            return $res;
        };
        return [$inst, $call];
    }

    private static function bodyOf(array $res): string
    {
        return implode('', $res['stream'] ?? []);
    }

    public function test_store_a_read_answers_the_bytes_with_their_validators(): void
    {
        [, $call] = $this->store(self::storeSeed());
        $res = $call('load', self::readPoint());
        $this->assertSame(200, $res['status']);
        $this->assertSame('0123456789', self::bodyOf($res));
        $this->assertSame('text/plain', $res['headers']['content-type']);
        $this->assertSame('10', $res['headers']['content-length']);
        $this->assertSame('bytes', $res['headers']['accept-ranges']);
        $this->assertSame(1, preg_match('/^"[0-9a-f]{32}"$/', $res['headers']['etag']));
        $this->assertSame('sha-256=:' . base64_encode(hash('sha256', '0123456789', true)) . ':',
            $res['headers']['repr-digest']);
    }

    public function test_store_one_range_answers_206_and_an_unsatisfiable_one_416(): void
    {
        [, $call] = $this->store(self::storeSeed());
        foreach ([
            ['bytes=2-4', 206, '234', 'bytes 2-4/10'],
            ['bytes=7-', 206, '789', 'bytes 7-9/10'],
            ['bytes=-3', 206, '789', 'bytes 7-9/10'],
            ['bytes=8-20', 206, '89', 'bytes 8-9/10'],
            ['bytes=-20', 206, '0123456789', 'bytes 0-9/10'],
            ['bytes=10-', 416, '', 'bytes */10'],
            ['bytes=-0', 416, '', 'bytes */10'],
            ['bytes=4-2', 200, '0123456789', ''],
            ['bytes=0-1,4-5', 200, '0123456789', ''],
        ] as [$range, $status, $body, $crange]) {
            $res = $call('load', self::readPoint(), ['Range' => $range]);
            $this->assertSame($status, $res['status'], $range);
            $this->assertSame($body, self::bodyOf($res), $range);
            $this->assertSame($crange, $res['headers']['content-range'] ?? '', $range);
            if (206 === $status) {
                $this->assertSame((string)strlen($body), $res['headers']['content-length'], $range);
            }
        }
    }

    public function test_store_if_none_match_304_if_match_412_a_stale_if_range_the_whole(): void
    {
        [, $call] = $this->store(self::storeSeed());
        $read = self::readPoint();
        $etag = $call('load', $read)['headers']['etag'];
        $this->assertSame(304, $call('load', $read, ['if-none-match' => $etag])['status']);
        $this->assertSame(304, $call('load', $read, ['if-none-match' => '"other", W/' . $etag])['status']);
        $this->assertSame(200, $call('load', $read, ['if-none-match' => '"other"'])['status']);
        $this->assertSame(412, $call('load', $read, ['if-match' => '"other"'])['status']);
        $this->assertSame(200, $call('load', $read, ['if-match' => $etag])['status']);
        $this->assertSame(412, $call('load', $read, ['if-match' => 'W/' . $etag])['status']);
        $this->assertSame(200, $call('load', $read, ['range' => 'bytes=0-0', 'if-range' => '"other"'])['status']);
        $this->assertSame(206, $call('load', $read, ['range' => 'bytes=0-0', 'if-range' => $etag])['status']);
    }

    public function test_store_a_write_stores_the_bytes_honours_its_conditions_and_a_digest(): void
    {
        [$inst, $call] = $this->store(self::storeSeed());
        $read = self::readPoint();
        $write = self::writePoint();
        $before = $call('load', $read)['headers']['etag'];
        $this->assertSame(412, $call('update', $write, ['if-match' => '"other"'], 'x')['status']);
        $this->assertSame(412, $call('update', $write, ['if-none-match' => '*'], 'x')['status']);
        $this->assertSame(400, $call('update', $write, ['repr-digest' => 'sha-256=:AAAA:'], 'x')['status']);

        $put = $call('update', $write, ['content-type' => 'image/png', 'if-match' => $before], "\x00\xff\x01");
        $this->assertSame(200, $put['status']);
        $this->assertSame(['title' => 't', 'id' => 'd1'], $put['json']());
        $res = $call('load', $read);
        $this->assertSame("\x00\xff\x01", self::bodyOf($res));
        $this->assertSame('image/png', $res['headers']['content-type']);
        $this->assertNotSame($before, $res['headers']['etag']);

        $sum = base64_encode(hash('sha256', 'abc', true));
        $this->assertSame(200, $call('update', $write, ['repr-digest' => "sha-256=:{$sum}:"],
            self::stream('abc'))['status']);
        $this->assertSame('abc', self::bodyOf($call('load', $read)));
        $keys = array_keys($inst->slots()['doc']['d1']['file']);
        sort($keys);
        $this->assertSame(['etag', 'size', 'type'], $keys);
    }

    public function test_store_a_slot_never_written_or_of_a_missing_record_answers_404(): void
    {
        [, $call] = $this->store(['entity' => ['doc' => ['d1' => ['title' => 't']]]]);
        $this->assertSame(404, $call('load', self::readPoint())['status']);
        $this->assertSame(404, $call('load', self::readPoint(), ['if-match' => '*'])['status']);
        [, $none] = $this->store(['entity' => ['doc' => []]]);
        $this->assertSame(404, $none('update', self::writePoint(), [], 'x')['status']);
    }

    public function test_store_bytes_never_enter_a_record_or_the_explain_output(): void
    {
        [$inst, $call] = $this->store(self::storeSeed());
        $explain = [];
        self::bodyOf($call('load', self::readPoint(), [], null, $explain));
        $this->assertSame($inst->slots()['doc']['d1']['file'], $explain['test']['slot']);
        $this->assertSame(10, $explain['test']['slot']['size']);
        $leaked = json_encode(['explain' => $explain, 'slots' => $inst->slots()]);
        $this->assertStringNotContainsString('0123456789', $leaked);
    }

    public function test_store_a_multipart_create_fills_the_slot_of_its_binary_field(): void
    {
        [, $call] = $this->store(['entity' => ['doc' => []]]);
        $body = "--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.bin\"\r\n" .
            "Content-Type: image/png\r\n\r\n\x00PART\r\n--B\r\nContent-Disposition: form-data; " .
            "name=\"title\"\r\n\r\nT\r\n--B--\r\n";
        $none = null;
        $made = $call('create', self::CREATE_POINT, ['content-type' => 'multipart/form-data; boundary=B'],
            $body, $none, [], ['title' => 'T', 'id' => 'd9']);
        $this->assertSame(['title' => 'T', 'id' => 'd9'], $made['json']());
        $res = $call('load', self::readPoint(), [], null, $none, ['id' => 'd9', '$action' => 'file']);
        $this->assertSame("\x00PART", self::bodyOf($res));
        $this->assertSame('image/png', $res['headers']['content-type']);
    }

}
