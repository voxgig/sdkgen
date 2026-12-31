<?php
declare(strict_types=1);

// ProjectName SDK primary utility test
//
// Corpus sections run through the vendored omni runner, via the resolver
// in test/Omni.php (struct-runner shape over native Voxgig\Omni). The
// inline corpus engine this file used to carry is retired: omni resolves
// arguments, applies the null rules, and enforces out/err/match - the
// subjects below only adapt each utility's calling convention.
//
// Three conventions to know when adding a section:
//
// - Utilities that answer as a (value, err) TUPLE go through
//   ProjectNameOmni::unwrap, which throws the err so omni can match it
//   against `err:` expectations. Utilities that answer bare values (or
//   throw) are returned straight.
//
// - Contexts stay MAPS across the runner (Omni.php decision 2): a subject
//   builds the typed context with ProjectNameOmni::ctx_from_map, runs the
//   utility, and writes the observable state back with
//   ProjectNameOmni::sync_ctx BEFORE throwing any error - that map is
//   where a `match: {ctx: ...}` assertion reads.
//
// - `runsection` fails loudly when a section would run ZERO cases; a
//   deliberately-empty (pending) section is named in PENDING.

require_once __DIR__ . '/../projectname_sdk.php';
require_once __DIR__ . '/Runner.php';
require_once __DIR__ . '/Omni.php';

use PHPUnit\Framework\TestCase;

class PrimaryUtilityTest extends TestCase
{
    // Resolved against test/Omni.php's own directory, so the suite works
    // from any working directory.
    private const TEST_JSON_FILE = '../SDKREL/.sdk/test/test.json';

    // Sections deliberately left empty in the shared corpus
    // (.sdk/test/primary/<name>.aontu carries a PENDING header). Everything
    // else MUST contribute cases.
    private const PENDING = [
        'fetcher', 'makeFetchDef', 'makeResult',
        'featureAdd', 'featureHook', 'featureInit',
    ];

    private static ?array $run = null;

    /** The 'primary' runpack, built once for the whole class. */
    private static function runpack(): array
    {
        if (self::$run === null) {
            $runner = ProjectNameOmni::makeRunner(
                self::TEST_JSON_FILE, ProjectNameSDK::test(null, null));
            self::$run = $runner('primary');
            self::$run['spec'] = self::translatedCorpus(self::$run['spec']);
        }
        return self::$run;
    }

    /**
     * What a case that gives no option expects: this SDK's own defaults, which
     * its project may set.
     */
    private static function defaults(array $out, string $at = ''): array
    {
        foreach ($out as $key => $value) {
            $out[$key] = is_array($value) ? self::defaults($value, $at . $key . '.')
                : Runner::walk(ProjectNameSchema::optspec(), $at . $key);
        }
        return $out;
    }

    /**
     * The options a case gives, by id or by a former path, where this SDK
     * sets them, with what make_options returns; an error naming an option by
     * a former name names it by today's.
     */
    private static function translatedCorpus(mixed $corpus): mixed
    {
        if (!is_array($corpus)) {
            return $corpus;
        }
        foreach ($corpus as $name => &$section) {
            if (!is_array($section)) {
                continue;
            }
            if (is_array($section['DEF']['setup'] ?? null)) {
                foreach ($section['DEF']['setup'] as $key => $setup) {
                    $section['DEF']['setup'][$key] = Runner::translated($setup);
                }
            }
            foreach ($section as &$group) {
                if (!is_array($group) || !is_array($group['set'] ?? null)) {
                    continue;
                }
                foreach ($group['set'] as &$kase) {
                    if (!is_array($kase)) {
                        continue;
                    }
                    if (is_array($kase['ctx']['options'] ?? null)) {
                        $kase['ctx']['options'] = Runner::translated($kase['ctx']['options']);
                    }
                    if (is_array($kase['in']['options'] ?? null)) {
                        $kase['in']['options'] = Runner::translated($kase['in']['options']);
                    }
                    if (is_array($kase['in']['config']['options'] ?? null)) {
                        $kase['in']['config']['options'] = Runner::translated($kase['in']['config']['options']);
                    }
                    if ('makeOptions' === $name && null !== ($kase['match']['out'] ?? null)) {
                        $out = Runner::translated($kase['match']['out']);
                        $kase['match']['out'] = empty($kase['in']['options']) && empty($kase['in']['config']['options'])
                            ? self::defaults($out) : $out;
                    }
                    if (is_string($kase['err'] ?? null)) {
                        $kase['err'] = Runner::renamedText($kase['err']);
                    }
                }
                unset($kase);
            }
            unset($group);
        }
        unset($section);
        return $corpus;
    }

    /** The live SDK behind the runpack's provider client. */
    private static function client(): ProjectNameSDK
    {
        return self::runpack()['client']['sdk'];
    }

    /**
     * Run one corpus section, failing loudly when it would run ZERO
     * cases. A renamed section or a fixture that compiled to an empty
     * `set` used to pass silently, which defeats the point of a shared
     * oracle. EVERY corpus-backed test goes through here (mirrors ts/py).
     */
    private function runsection(
        string $name, callable $subject, ?callable $adapt = null): void
    {
        $R = self::runpack();
        $spec = $R['spec'];

        $section = is_array($spec) ? ($spec[$name] ?? null) : null;
        $this->assertIsArray($section,
            "test corpus section '{$name}' missing - check the name against .sdk/test/primary/");

        $basic = $section['basic'] ?? null;
        $this->assertTrue(is_array($basic) && is_array($basic['set'] ?? null),
            "test corpus section '{$name}' has no basic.set list");

        if (0 === count($basic['set']) && !in_array($name, self::PENDING, true)) {
            $this->fail(
                "test corpus section '{$name}' is EMPTY - zero cases would run; " .
                "add cases, or mark the fixture PENDING in .sdk/test/primary/");
        }

        if (null !== $adapt) {
            $basic = $adapt($basic);
        }

        $R['runset']($basic, $subject);
        $this->assertTrue(true, "corpus section '{$name}' completed");
    }

    private static function make_test_ctx(
        ProjectNameSDK $client,
        ProjectNameUtility $utility,
        ?array $overrides = null
    ): ProjectNameContext {
        $ctxmap = [
            'opname' => 'load',
            'client' => $client,
            'utility' => $utility,
        ];
        if ($overrides !== null) {
            foreach ($overrides as $k => $v) {
                $ctxmap[$k] = $v;
            }
        }
        return ($utility->make_context)($ctxmap, $client->get_root_ctx());
    }

    /**
     * Where this SDK's prepare_auth actually puts the credential: the name is
     * the API's OWN scheme name, not always `authorization`, so it is
     * discovered by running prepare_auth once.
     *
     * @return array{where:string,name:string}|null
     */
    private static function auth_credential(
        ProjectNameSDK $client,
        ProjectNameUtility $utility
    ): ?array {
        $ctx = self::make_test_ctx($client, $utility);
        $ctx->spec = new ProjectNameSpec(['headers' => [], 'query' => []]);
        [, $err] = ($utility->prepare_auth)($ctx);
        // The client this probes sends a key as given, so there is a credential to find.
        if ($err !== null) {
            return null;
        }
        foreach (['headers', 'query'] as $where) {
            // A cookie credential rides the header bag, because a cookie IS
            // a header.
            $bag = 'query' === $where ? $ctx->spec->query : $ctx->spec->headers;
            foreach ($bag as $name => $value) {
                return ['where' => $where, 'name' => $name];
            }
        }
        return null;
    }

    /**
     * Rename the corpus's `headers` bag to the real container, and the
     * `authorization` key inside it to the real credential name. Applied only
     * to the prepareAuth section, so real header assertions elsewhere are
     * untouched.
     *
     * @param array{where:string,name:string} $cred
     */
    private static function retarget_auth($node, array $cred)
    {
        if (!is_array($node)) {
            return $node;
        }

        $out = [];
        foreach ($node as $key => $value) {
            if ('headers' === $key) {
                $bag = [];
                foreach (is_array($value) ? $value : [] as $bagkey => $bagvalue) {
                    $name = 'authorization' === $bagkey ? $cred['name'] : $bagkey;
                    $bag[$name] = self::retarget_auth($bagvalue, $cred);
                }
                $out[$cred['where']] = $bag;
            } else {
                $out[$key] = self::retarget_auth($value, $cred);
            }
        }
        return $out;
    }

    private static function make_test_full_ctx(
        ProjectNameSDK $client,
        ProjectNameUtility $utility
    ): ProjectNameContext {
        $ctx = self::make_test_ctx($client, $utility);
        $ctx->point = [
            'parts' => ['items', '{id}'],
            'args' => ['params' => [['name' => 'id', 'reqd' => true]]],
            'params' => ['id'],
            'alias' => [],
            'select' => [],
            'active' => true,
            'transform' => [],
        ];
        $ctx->match = ['id' => 'item01'];
        $ctx->reqmatch = ['id' => 'item01'];
        return $ctx;
    }


    // === Test: exists ===

    public function test_exists(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();

        $this->assertNotNull($utility->clean, 'clean should not be null');
        $this->assertNotNull($utility->done, 'done should not be null');
        $this->assertNotNull($utility->make_error, 'make_error should not be null');
        $this->assertNotNull($utility->feature_add, 'feature_add should not be null');
        $this->assertNotNull($utility->feature_hook, 'feature_hook should not be null');
        $this->assertNotNull($utility->feature_init, 'feature_init should not be null');
        $this->assertNotNull($utility->fetcher, 'fetcher should not be null');
        $this->assertNotNull($utility->make_fetch_def, 'make_fetch_def should not be null');
        $this->assertNotNull($utility->make_context, 'make_context should not be null');
        $this->assertNotNull($utility->make_options, 'make_options should not be null');
        $this->assertNotNull($utility->make_request, 'make_request should not be null');
        $this->assertNotNull($utility->make_response, 'make_response should not be null');
        $this->assertNotNull($utility->make_result, 'make_result should not be null');
        $this->assertNotNull($utility->make_point, 'make_point should not be null');
        $this->assertNotNull($utility->make_spec, 'make_spec should not be null');
        $this->assertNotNull($utility->make_url, 'make_url should not be null');
        $this->assertNotNull($utility->param, 'param should not be null');
        $this->assertNotNull($utility->prepare_auth, 'prepare_auth should not be null');
        $this->assertNotNull($utility->prepare_body, 'prepare_body should not be null');
        $this->assertNotNull($utility->prepare_headers, 'prepare_headers should not be null');
        $this->assertNotNull($utility->prepare_method, 'prepare_method should not be null');
        $this->assertNotNull($utility->prepare_params, 'prepare_params should not be null');
        $this->assertNotNull($utility->prepare_path, 'prepare_path should not be null');
        $this->assertNotNull($utility->prepare_query, 'prepare_query should not be null');
        $this->assertNotNull($utility->result_basic, 'result_basic should not be null');
        $this->assertNotNull($utility->result_body, 'result_body should not be null');
        $this->assertNotNull($utility->result_headers, 'result_headers should not be null');
        $this->assertNotNull($utility->transform_request, 'transform_request should not be null');
        $this->assertNotNull($utility->transform_response, 'transform_response should not be null');
    }


    // === Test: clean-basic ===

    public function test_clean_basic(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_ctx($client, $utility);
        $val = ['key' => 'secret123', 'name' => 'test'];
        $cleaned = ($utility->clean)($ctx, $val);
        $this->assertNotNull($cleaned, 'cleaned should not be null');
    }


    // === Test: done-basic ===

    public function test_done_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('done', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            // done returns the bare result data, or raises on error - which
            // omni matches against the entry's `err`.
            return ($utility->done)($ctx);
        });
    }


    // === Test: makeError-basic ===

    public function test_make_error_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('makeError', function ($ctxmap = null, $errmap = null) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map(
                is_array($ctxmap) ? $ctxmap : [], $client, $utility);
            $err = ProjectNameOmni::err_from_map(is_array($errmap) ? $errmap : null);
            // make_error RAISES the constructed exception on the default
            // (throw) path; omni matches it against the entry's err. On the
            // no-throw path it returns the bare result data.
            return ($utility->make_error)($ctx, $err);
        });
    }


    // === Test: makeError-no-throw ===

    public function test_make_error_no_throw(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_full_ctx($client, $utility);
        $ctx->ctrl->throw_err = false;
        $ctx->result = new ProjectNameResult([
            'ok' => false,
            'resdata' => ['id' => 'safe01'],
        ]);

        // throw_err === false: make_error returns the bare result data instead
        // of raising (the result-object / no-throw escape hatch).
        $out = ($utility->make_error)($ctx, $ctx->make_error('test_code', 'test message'));
        $this->assertIsArray($out);
        $this->assertEquals('safe01', $out['id']);
    }


    // === Test: featureAdd-basic ===

    public function test_feature_add_basic(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_ctx($client, $utility);
        $start_len = count($client->features);

        $feature = new ProjectNameBaseFeature();
        ($utility->feature_add)($ctx, $feature);

        $this->assertEquals($start_len + 1, count($client->features));
    }


    // === Test: featureHook-basic ===

    public function test_feature_hook_basic(): void
    {
        $hook_client = ProjectNameSDK::test(null, null);
        $hook_utility = $hook_client->get_utility();
        $ctx = self::make_test_ctx($hook_client, $hook_utility);

        $called = false;
        $hook_feature = new class extends ProjectNameBaseFeature {
            public $hook_fn = null;
            public function TestHook(ProjectNameContext $ctx): void
            {
                if ($this->hook_fn !== null) {
                    ($this->hook_fn)();
                }
            }
        };
        $hook_feature->hook_fn = function () use (&$called) { $called = true; };
        $hook_client->features = [$hook_feature];

        ($hook_utility->feature_hook)($ctx, 'TestHook');
        $this->assertTrue($called, 'expected TestHook to be called');
    }


    // === Test: featureInit-basic ===

    public function test_feature_init_basic(): void
    {
        $init_client = ProjectNameSDK::test(null, null);
        $init_utility = $init_client->get_utility();
        $ctx = self::make_test_ctx($init_client, $init_utility);
        // The context reads the options it holds, not its client's table.
        $ctx->optable = null;
        $ctx->options['feature'] = [
            'initfeat' => ['active' => true],
        ];

        $init_called = false;
        $feature = new class extends ProjectNameBaseFeature {
            public $init_fn = null;
            public function __construct()
            {
                parent::__construct();
                $this->name = 'initfeat';
                $this->active = true;
            }
            public function init(ProjectNameContext $ctx, array $options): void
            {
                if ($this->init_fn !== null) {
                    ($this->init_fn)();
                }
            }
        };
        $feature->init_fn = function () use (&$init_called) { $init_called = true; };

        ($init_utility->feature_init)($ctx, $feature);
        $this->assertTrue($init_called, 'expected init to be called');
    }


    // === Test: featureInit-inactive ===

    public function test_feature_init_inactive(): void
    {
        $init_client = ProjectNameSDK::test(null, null);
        $init_utility = $init_client->get_utility();
        $ctx = self::make_test_ctx($init_client, $init_utility);
        $ctx->optable = null;
        $ctx->options['feature'] = [
            'nofeat' => ['active' => false],
        ];

        $init_called = false;
        $feature = new class extends ProjectNameBaseFeature {
            public $init_fn = null;
            public function __construct()
            {
                parent::__construct();
                $this->name = 'nofeat';
                $this->active = false;
            }
            public function init(ProjectNameContext $ctx, array $options): void
            {
                if ($this->init_fn !== null) {
                    ($this->init_fn)();
                }
            }
        };
        $feature->init_fn = function () use (&$init_called) { $init_called = true; };

        ($init_utility->feature_init)($ctx, $feature);
        $this->assertFalse($init_called, 'expected init NOT to be called for inactive feature');
    }


    // === Test: fetcher-live ===

    public function test_fetcher_live(): void
    {
        $calls = [];
        $live_client = new ProjectNameSDK(Runner::atPath([
            'auth' => ['active' => false],
            // Concrete base: a live construction must satisfy any server
            // variables a templated base URL declares; a literal base
            // sidesteps the requirement.
            'base' => 'http://localhost:8080',
            'system' => [
                'fetch' => function (string $url, array $fetchdef) use (&$calls) {
                    $calls[] = ['url' => $url, 'init' => $fetchdef];
                    return [['status' => 200, 'statusText' => 'OK'], null];
                },
            ],
        ]));
        $live_utility = $live_client->get_utility();
        $ctx = ($live_utility->make_context)([
            'opname' => 'load',
            'client' => $live_client,
            'utility' => $live_utility,
        ], null);

        $fetchdef = ['method' => 'GET', 'headers' => []];
        [$_, $err] = ($live_utility->fetcher)($ctx, 'http://example.com/test', $fetchdef);
        $this->assertNull($err, 'expected no error');
        $this->assertCount(1, $calls, 'expected 1 call');
        $this->assertEquals('http://example.com/test', $calls[0]['url']);
    }


    // === Test: fetcher-blocked-test-mode ===

    public function test_fetcher_blocked_test_mode(): void
    {
        $blocked_client = new ProjectNameSDK(Runner::atPath([
            'auth' => ['active' => false],
            'base' => 'http://localhost:8080',
            'system' => [
                'fetch' => function (string $url, array $fetchdef) {
                    return [[], null];
                },
            ],
        ]));
        $blocked_client->mode = 'test';

        $blocked_utility = $blocked_client->get_utility();
        $ctx = ($blocked_utility->make_context)([
            'opname' => 'load',
            'client' => $blocked_client,
            'utility' => $blocked_utility,
        ], null);

        $fetchdef = ['method' => 'GET', 'headers' => []];
        [$_, $err] = ($blocked_utility->fetcher)($ctx, 'http://example.com/test', $fetchdef);
        $this->assertNotNull($err, 'expected error for test mode fetch');
        $err_msg = ($err instanceof \Throwable) ? $err->getMessage() : (string)$err;
        $this->assertTrue(
            str_contains(strtolower($err_msg), 'blocked'),
            "expected error containing 'blocked', got: {$err_msg}"
        );
    }


    // === Test: makeContext-basic ===

    public function test_make_context_basic(): void
    {
        $utility = self::client()->get_utility();

        $this->runsection('makeContext', function ($vin = null) use ($utility) {
            if (!is_array($vin)) {
                return null;
            }
            $ctx = ($utility->make_context)($vin, null);
            $out = [
                'id' => $ctx->id,
            ];
            if ($ctx->op !== null) {
                $out['op'] = [
                    'name' => $ctx->op->name,
                    'input' => $ctx->op->input,
                ];
            }
            return $out;
        });
    }


    // === Test: makeFetchDef-basic ===

    public function test_make_fetch_def_basic(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_full_ctx($client, $utility);
        $ctx->spec = new ProjectNameSpec([
            'base' => 'http://localhost:8080',
            'prefix' => '/api',
            'path' => 'items/{id}',
            'suffix' => '',
            'params' => ['id' => 'item01'],
            'query' => [],
            'headers' => ['content-type' => 'application/json'],
            'method' => 'GET',
            'step' => 'start',
        ]);
        $ctx->result = new ProjectNameResult([]);

        [$fetchdef, $err] = ($utility->make_fetch_def)($ctx);
        $this->assertNull($err, 'should not be error');
        $this->assertNotNull($fetchdef);
        $this->assertEquals('GET', $fetchdef['method']);
        $url = $fetchdef['url'] ?? '';
        $this->assertTrue(str_contains($url, '/api/items/item01'), "expected url to contain /api/items/item01, got {$url}");
        $this->assertEquals('application/json', $fetchdef['headers']['content-type']);
        $this->assertArrayNotHasKey('body', $fetchdef);
    }


    // === Test: makeFetchDef-with-body ===

    public function test_make_fetch_def_with_body(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_full_ctx($client, $utility);
        $ctx->spec = new ProjectNameSpec([
            'base' => 'http://localhost:8080',
            'prefix' => '',
            'path' => 'items',
            'suffix' => '',
            'params' => [],
            'query' => [],
            'headers' => [],
            'method' => 'POST',
            'step' => 'start',
            'body' => ['name' => 'test'],
        ]);
        $ctx->result = new ProjectNameResult([]);

        [$fetchdef, $err] = ($utility->make_fetch_def)($ctx);
        $this->assertNull($err, 'should not be error');
        $this->assertNotNull($fetchdef);
        $this->assertEquals('POST', $fetchdef['method']);
        $body_str = $fetchdef['body'] ?? null;
        $this->assertIsString($body_str, 'expected body string');
        $this->assertTrue(str_contains($body_str, '"name"'), "expected body to contain name, got {$body_str}");
    }

    public function test_make_fetch_def_compact_body(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_full_ctx($client, $utility);
        $body = ['thing' => ['items' => [1, true, ['box' => 'a  b']]]];
        $ctx->spec = new ProjectNameSpec([
            'base' => 'http://localhost:8080', 'prefix' => '', 'path' => 'items', 'suffix' => '',
            'params' => [], 'query' => [], 'headers' => [], 'method' => 'POST', 'step' => 'start',
            'body' => $body,
        ]);
        $ctx->result = new ProjectNameResult([]);

        [$fetchdef, $err] = ($utility->make_fetch_def)($ctx);
        $this->assertNull($err, 'should not be error');
        $this->assertSame('{"thing":{"items":[1,true,{"box":"a  b"}]}}', $fetchdef['body']);
        $this->assertSame($body, json_decode($fetchdef['body'], true));

        // A string on a point that declares no JSON body goes as given.
        $given = "{\n  \"box\": 1\n}";
        $ctx->spec->body = $given;
        [$fetchdef, $err] = ($utility->make_fetch_def)($ctx);
        $this->assertNull($err, 'should not be error');
        $this->assertSame($given, $fetchdef['body']);
    }

    public function test_make_fetch_def_number_digits(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_full_ctx($client, $utility);
        $body = ['n' => [1234567.89, 0.1234567890123456, 9007199254740993]];
        $ctx->spec = new ProjectNameSpec([
            'base' => 'http://localhost:8080', 'prefix' => '', 'path' => 'items', 'suffix' => '',
            'params' => [], 'query' => [], 'headers' => [], 'method' => 'POST', 'step' => 'start',
            'body' => $body,
        ]);
        $ctx->result = new ProjectNameResult([]);

        [$fetchdef, $err] = ($utility->make_fetch_def)($ctx);
        $this->assertNull($err, 'should not be error');
        $this->assertSame('{"n":[1234567.89,0.1234567890123456,9007199254740993]}', $fetchdef['body']);
        $this->assertSame($body, json_decode($fetchdef['body'], true));
    }


    // === Test: makeOptions-basic ===

    public function test_make_options_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('makeOptions', function ($vin = null) use ($client, $utility) {
            if (!is_array($vin)) {
                $vin = [];
            }
            // Test mode, so a case may leave out an option this SDK requires.
            $options = $vin['options'] ?? [];
            Runner::place($options, Runner::pathOf('test.active'), true);
            $ctx = ($utility->make_context)([
                'options' => $options,
                'config' => $vin['config'] ?? null,
            ], null);
            $ctx->client = $client;
            $ctx->utility = $utility;
            return ($utility->make_options)($ctx);
        });
    }


    // === Test: makeRequest-basic ===

    public function test_make_request_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('makeRequest', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            $ctx->options = $client->options;

            [$_, $err] = ($utility->make_request)($ctx);

            ProjectNameOmni::sync_ctx($ctxmap, $ctx);
            if ($err !== null) {
                throw $err;
            }
            return null;
        });
    }


    // === Test: makeResponse-basic ===

    public function test_make_response_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('makeResponse', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);

            [$_, $err] = ($utility->make_response)($ctx);

            ProjectNameOmni::sync_ctx($ctxmap, $ctx);
            if ($err !== null) {
                throw $err;
            }
            return null;
        });
    }


    // === Test: makeResult-basic ===

    public function test_make_result_basic(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_full_ctx($client, $utility);
        $ctx->spec = new ProjectNameSpec([
            'base' => 'http://localhost:8080',
            'prefix' => '/api',
            'path' => 'items/{id}',
            'suffix' => '',
            'params' => ['id' => 'item01'],
            'query' => [],
            'headers' => [],
            'method' => 'GET',
            'step' => 'start',
        ]);
        $ctx->result = new ProjectNameResult([
            'ok' => true,
            'status' => 200,
            'statusText' => 'OK',
            'headers' => [],
            'resdata' => ['id' => 'item01', 'name' => 'Test'],
        ]);

        [$result, $err] = ($utility->make_result)($ctx);
        $this->assertNull($err, 'expected no error');
        $this->assertNotNull($result);
        $this->assertEquals(200, $result->status);
    }


    // === Test: makeResult-no-spec ===

    public function test_make_result_no_spec(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_full_ctx($client, $utility);
        $ctx->spec = null;
        $ctx->result = new ProjectNameResult([
            'ok' => true,
            'status' => 200,
            'statusText' => 'OK',
            'headers' => [],
        ]);

        [$_, $err] = ($utility->make_result)($ctx);
        $this->assertNotNull($err, 'expected error for null spec');
    }


    // === Test: makeResult-no-result ===

    public function test_make_result_no_result(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_full_ctx($client, $utility);
        $ctx->spec = new ProjectNameSpec(['step' => 'start']);
        $ctx->result = null;

        [$_, $err] = ($utility->make_result)($ctx);
        $this->assertNotNull($err, 'expected error for null result');
    }


    // === Test: makeSpec-basic ===

    public function test_make_spec_basic(): void
    {
        $R = self::runpack();
        $setup = $R['spec']['makeSpec']['DEF']['setup']['a'] ?? null;
        $spec_client = ProjectNameSDK::test(null, is_array($setup) ? $setup : null);
        $spec_utility = $spec_client->get_utility();
        $utility = self::client()->get_utility();

        $this->runsection('makeSpec', function (array $ctxmap) use ($spec_client, $spec_utility, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $spec_client, $spec_utility);
            $ctx->options = $spec_client->options;

            [$_, $err] = ($utility->make_spec)($ctx);

            ProjectNameOmni::sync_ctx($ctxmap, $ctx);
            if ($err !== null) {
                throw $err;
            }
            return null;
        });
    }


    // === Test: makePoint-basic ===

    public function test_make_point_basic(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_ctx($client, $utility);
        $point = [
            'parts' => ['items', '{id}'],
            'args' => ['params' => []],
            'params' => [],
            'alias' => [],
            'select' => [],
            'active' => true,
            'transform' => [],
        ];
        $ctx->op->points = [$point];

        [$_, $err] = ($utility->make_point)($ctx);
        $this->assertNull($err, 'expected no error');
        $this->assertNotNull($ctx->point, 'expected point to be set');
    }


    // === Test: makePoint-corpus ===

    // makePoint answers a refusal as its second value; the corpus reads its code.
    public function test_make_point_corpus(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('makePoint', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            // The case names its entity by a map, which the context cannot resolve an op from.
            $ent = (string) \Voxgig\Struct\Struct::getpath($ctxmap, 'entity.name');
            $opname = (string) ($ctxmap['opname'] ?? '');
            $ctx->op = new ProjectNameOperation([
                'entity' => $ent,
                'name' => $opname,
                'input' => in_array($opname, ['create', 'update', 'patch'], true) ? 'data' : 'match',
                'points' => \Voxgig\Struct\Struct::getpath($ctx->config, "entity.{$ent}.op.{$opname}.points") ?? [],
            ]);
            [$point, $err] = ($utility->make_point)($ctx);
            return null === $err ? $point : ['code' => $err->sdk_code];
        });
    }


    // === Test: makeUrl-basic ===

    public function test_make_url_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('makeUrl', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            if ($ctx->result === null) {
                $ctx->result = new ProjectNameResult([]);
            }
            return ProjectNameOmni::unwrap(($utility->make_url)($ctx));
        });
    }


    // === Test: operator-basic ===

    public function test_operator_basic(): void
    {
        $this->runsection('operator', function ($vin = null) {
            if (!is_array($vin)) {
                $vin = [];
            }
            $op = new ProjectNameOperation($vin);
            return [
                'entity' => $op->entity,
                'name' => $op->name,
                'input' => $op->input,
                'points' => $op->points,
            ];
        });
    }


    // === Test: param-basic ===

    public function test_param_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('param', function ($ctxmap = null, $name = null) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map(
                is_array($ctxmap) ? $ctxmap : [], $client, $utility);

            $result = ($utility->param)($ctx, is_string($name) ? ['name' => $name] : $name);

            if (is_array($ctxmap)) {
                ProjectNameOmni::sync_ctx($ctxmap, $ctx);
            }
            return $result;
        });
    }


    // === Test: prepareAuth-basic ===

    // phpunit shows a skip's reason only under a flag its versions spell differently.
    private function skipPrepareAuth(string $why): never
    {
        fwrite(STDERR, 'SKIP prepareAuth: ' . $why . "\n");
        $this->markTestSkipped($why);
    }

    public function test_prepare_auth_basic(): void
    {
        // Read from the config, never from a probe: a probe that finds no
        // credential is the regression this section exists to catch.
        if (!array_key_exists('auth', Runner::atHome(ProjectNameConfig::shared_config()['options'] ?? []))) {
            $this->skipPrepareAuth("this SDK's config declares no auth, so it places no credential");
        }

        $R = self::runpack();
        // The case sends its key as given: a scheme that encodes or signs it cannot.
        $given = $R['spec']['prepareAuth']['DEF']['setup']['a'] ?? null;
        $given = is_array($given) ? $given : [];
        $setup = ProjectNameTestRunner::keyed($given, ProjectNameTestRunner::RAW);
        if (null === $setup) {
            $this->skipPrepareAuth(null === ProjectNameTestRunner::keyed($given)
                ? ProjectNameTestRunner::UNKEYED : ProjectNameTestRunner::UNRAW);
        }
        $auth_client = ProjectNameSDK::test(null, $setup);
        $auth_utility = $auth_client->get_utility();
        $utility = self::client()->get_utility();

        // The corpus writes the credential as `headers.authorization`: a
        // PLACEHOLDER each runner points at the container and name this API
        // actually uses.
        $cred = self::auth_credential($auth_client, $auth_utility);
        $this->assertIsArray($cred,
            'prepare_auth placed no credential in headers or query');

        $adapt = ('headers' === $cred['where'] && 'authorization' === $cred['name'])
            ? null
            : function (array $basic) use ($cred) {
                return self::retarget_auth($basic, $cred);
            };

        // The client's own option table, scheme and all: the case's context
        // read its client's options map when it was made, so it drops that and
        // reads its client's table.
        $this->runsection('prepareAuth', function (array $ctxmap) use ($auth_client, $auth_utility, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $auth_client, $auth_utility);
            $ctx->options = null;
            $ctx->optable = null;

            [$_, $err] = ($utility->prepare_auth)($ctx);

            ProjectNameOmni::sync_ctx($ctxmap, $ctx);
            if ($err !== null) {
                throw $err;
            }
            return null;
        }, $adapt);
    }


    // === Test: prepareBody-basic ===

    public function test_prepare_body_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('prepareBody', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            return ($utility->prepare_body)($ctx);
        });
    }


    // === Test: prepareHeaders-basic ===

    public function test_prepare_headers_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('prepareHeaders', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            return ($utility->prepare_headers)($ctx);
        });
    }


    // === Test: prepareMethod-basic ===

    public function test_prepare_method_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('prepareMethod', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            return ($utility->prepare_method)($ctx);
        });
    }


    // === Test: prepareParams-basic ===

    public function test_prepare_params_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('prepareParams', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            return ($utility->prepare_params)($ctx);
        });
    }


    // === Test: preparePath-basic ===

    public function test_prepare_path_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('preparePath', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            return ($utility->prepare_path)($ctx);
        });
    }


    // === Test: preparePath-single ===

    public function test_prepare_path_single(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = self::make_test_full_ctx($client, $utility);
        $ctx->point = [
            'parts' => ['items'],
            'args' => ['params' => []],
        ];

        $path = ($utility->prepare_path)($ctx);
        $this->assertEquals('items', $path);
    }


    // === Test: prepareQuery-basic ===

    public function test_prepare_query_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('prepareQuery', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            return ($utility->prepare_query)($ctx);
        });
    }


    // === Test: resultBasic-basic ===

    public function test_result_basic_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('resultBasic', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);

            $result = ($utility->result_basic)($ctx);

            $out = [
                'status' => $result->status,
                'statusText' => $result->status_text,
            ];
            if ($result->err !== null) {
                $err_msg = ($result->err instanceof ProjectNameError)
                    ? $result->err->msg : (string) $result->err;
                $out['err'] = ['message' => $err_msg];
            }

            return $out;
        });
    }


    // === Test: resultBody-basic ===

    public function test_result_body_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('resultBody', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);

            ($utility->result_body)($ctx);

            ProjectNameOmni::sync_ctx($ctxmap, $ctx);
            return null;
        });
    }


    // === Test: body codecs ===

    // A codec section a project's corpus has not pulled yet is skipped, as is
    // one for a codec this SDK was generated without: its model has no such point.
    private function runcodec(string $name, string $kind, ?string $codec, callable $subject): void
    {
        $R = self::runpack();
        $section = is_array($R['spec']) ? ($R['spec'][$name][$kind] ?? null) : null;
        if (null === $section) {
            $this->markTestSkipped("this project's test.json has no {$name}.{$kind} section");
        }
        $utility = self::client()->get_utility();
        if (null !== $codec && !is_callable(is_array($utility->codec) ? ($utility->codec[$codec] ?? null) : null)) {
            $this->markTestSkipped("this SDK was generated without a {$codec} codec");
        }
        $this->assertTrue(is_array($section['set'] ?? null) && 0 < count($section['set']),
            "test corpus section '{$name}.{$kind}' is EMPTY");
        $R['runset']($section, $subject);
        $this->assertTrue(true, "corpus section '{$name}.{$kind}' completed");
    }

    private static function unlatin1(string $text): string
    {
        return mb_convert_encoding($text, 'ISO-8859-1', 'UTF-8');
    }

    // `source$` is a source built by binary()->bytes, `bytes$` bytes; both
    // latin1. PHP has no platform blob, so a `blob` source is built from its bytes.
    private static function sourced(mixed $val): mixed
    {
        if (!is_array($val)) {
            return $val;
        }
        if (is_string($val['source$'] ?? null)) {
            return self::client()->binary()->bytes(self::unlatin1($val['source$']),
                ['name' => $val['name'] ?? null, 'type' => $val['type'] ?? null]);
        }
        if (is_string($val['bytes$'] ?? null)) {
            return self::unlatin1($val['bytes$']);
        }
        return array_map([self::class, 'sourced'], $val);
    }

    private static function latin1(mixed $body): mixed
    {
        return is_string($body) ? mb_convert_encoding($body, 'UTF-8', 'ISO-8859-1') : $body;
    }

    public static function codecKinds(): array
    {
        return ['form' => ['form'], 'multipart' => ['multipart'], 'raw' => ['raw']];
    }

    /** @dataProvider codecKinds */
    #[\PHPUnit\Framework\Attributes\DataProvider('codecKinds')]
    public function test_prepare_body_codec(string $kind): void
    {
        $client = self::client();
        $utility = $client->get_utility();
        $utility->multipart_boundary = fn ($ctx) => 'BOUNDARY';

        $this->runcodec('prepareBody', $kind, 'raw' === $kind ? null : $kind,
            function (array $ctxmap) use ($client, $utility) {
                $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
                $ctx->reqdata = self::sourced($ctx->reqdata);
                $ctx->reqmatch = self::sourced($ctx->reqmatch);
                $ctx->spec = new ProjectNameSpec(['headers' => []]);
                $body = ($utility->prepare_body)($ctx);
                if ($body instanceof ProjectNameError) {
                    throw $body;
                }
                $type = $ctx->spec->headers['content-type'] ?? null;
                return null === $type ? ['body' => self::latin1($body)] :
                    ['type' => $type, 'body' => self::latin1($body)];
            });
    }

    public function test_result_body_raw(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runcodec('resultBody', 'raw', 'raw', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            $ctx->response->body = self::sourced($ctx->response->body);
            ($utility->result_body)($ctx);
            if ($ctx->result->err instanceof \Throwable) {
                throw $ctx->result->err;
            }
            ProjectNameOmni::sync_ctx($ctxmap, $ctx);
            if (isset($ctx->ctrl->transfer['bytes'])) {
                $ctxmap['ctrl']['transfer']['bytes'] = self::latin1($ctx->ctrl->transfer['bytes']);
            }
            return null;
        });
    }

    public function test_make_fetch_def_encoded(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runcodec('makeFetchDef', 'encoded', null, function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);
            $ctx->spec->body = self::sourced($ctx->spec->body);
            $own = ProjectNameUtility::copy($utility);
            $own->make_url = fn ($c) => [$c->spec->url, null];
            $ctx->utility = $own;
            $fetchdef = ProjectNameOmni::unwrap(($own->make_fetch_def)($ctx));
            $fetchdef['body'] = self::latin1($fetchdef['body'] ?? null);
            return $fetchdef;
        });
    }

    // `spec$` names the context's spec by the fields the corpus gives it:
    // the rest of a spec object is its defaults, which the corpus does not write.
    public function test_clean_binary(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runcodec('clean', 'binary', null, function ($ctxmap, $val) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map(is_array($ctxmap) ? $ctxmap : [], $client, $utility);
            if (null !== $ctx->spec) {
                $ctx->spec->body = self::sourced($ctx->spec->body);
            }
            $target = 'spec$' === $val ? ['headers' => $ctx->spec->headers, 'body' => $ctx->spec->body] :
                self::sourced($val);
            return ($utility->clean)($ctx, $target);
        });
    }

    // The clean settings a case is written for, whatever this project sets.
    private const CLEANING = [
        'active' => true,
        'hint' => 0,
        'keys' => ['key', 'secret', 'token', 'refresh', 'password', 'passwd', 'authorization', 'cookie',
            'credential', 'signature'],
        'mask' => '[redacted]',
        'min' => 4,
    ];

    // A call that holds what a case says it does: its client's clean settings,
    // the places of its entity's links, the entity's data, and the answer.
    private static function holding(array $held): ProjectNameContext
    {
        $settings = Runner::translated(['clean' => ($held['clean'] ?? []) + self::CLEANING]);
        $entity = new class ($held['data'] ?? null) {
            public function __construct(private mixed $data)
            {
            }

            public function get_name(): string
            {
                return 'file';
            }

            public function _data(): mixed
            {
                return $this->data;
            }
        };
        return new ProjectNameContext([
            'cleancfg' => ProjectNameSDK::test(null, $settings)->get_root_ctx()->cleancfg,
            'reqdata' => $held['reqdata'] ?? null,
            'result' => is_array($held['result'] ?? null) ? new ProjectNameResult($held['result']) : null,
            'response' => is_array($held['response'] ?? null) ? new ProjectNameResponse($held['response']) : null,
            'config' => ['entity' => ['file' => ['links' => $held['links'] ?? null]]],
            'entity' => $entity,
        ], null);
    }

    public static function cleanKinds(): array
    {
        return ['text' => ['text'], 'link' => ['link']];
    }

    /** @dataProvider cleanKinds */
    #[\PHPUnit\Framework\Attributes\DataProvider('cleanKinds')]
    public function test_clean(string $kind): void
    {
        $clean = self::client()->get_utility()->clean;

        $this->runcodec('clean', $kind, null, fn (array $held) => $clean(self::holding($held), $held['value']));
    }


    // === Test: resultHeaders-basic ===

    public function test_result_headers_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('resultHeaders', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);

            ($utility->result_headers)($ctx);

            ProjectNameOmni::sync_ctx($ctxmap, $ctx);
            return null;
        });
    }


    // === Test: transformRequest-basic ===

    public function test_transform_request_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('transformRequest', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);

            $result = ($utility->transform_request)($ctx);

            ProjectNameOmni::sync_ctx($ctxmap, $ctx);
            return $result;
        });
    }


    // === Test: transformResponse-basic ===

    public function test_transform_response_basic(): void
    {
        $client = self::client();
        $utility = $client->get_utility();

        $this->runsection('transformResponse', function (array $ctxmap) use ($client, $utility) {
            $ctx = ProjectNameOmni::ctx_from_map($ctxmap, $client, $utility);

            $result = ($utility->transform_response)($ctx);

            ProjectNameOmni::sync_ctx($ctxmap, $ctx);
            return $result;
        });
    }

    // A 204 has no body: struct's no-value sentinel is truthy, so held as
    // resdata an update would take it for data and replace the entity's.
    public function test_transform_response_no_value(): void
    {
        $client = self::client();
        $utility = $client->get_utility();
        $ctx = ProjectNameOmni::ctx_from_map([
            'result' => ['ok' => true, 'status' => 204, 'body' => null],
            'spec' => ['step' => ''],
            'point' => ['transform' => ['res' => '`body.data`']],
        ], $client, $utility);

        $this->assertNull(($utility->transform_response)($ctx));
        $this->assertNull($ctx->result->resdata);
    }
}
