<?php
declare(strict_types=1);

// ProjectName SDK construction test
//
// make_options over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

require_once __DIR__ . '/../projectname_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\Framework\TestCase;

class ConstructionTest extends TestCase
{
    private static function config(): array
    {
        return [
            'main' => ['name' => 'Probe'],
            'feature' => ['secrets' => [], 'test' => []],
            'options' => Runner::atPath([
                'base' => 'https://{region}.api.example.test',
                'server' => ['region' => 'eu'],
            ]),
            'servers' => [
                ['name' => 'production', 'url' => 'https://{region}.api.example.test',
                    'variables' => ['region' => 'eu']],
                ['name' => 'sandbox', 'url' => 'https://sandbox.example.test'],
            ],
            'credential' => [Runner::pathOf('apikey'), Runner::pathOf('secret')],
        ];
    }

    // The config's options where the generator sets them.
    private static function configured(): array
    {
        $options = Runner::atHome(ProjectNameConfig::shared_config()['options'] ?? []);
        return is_array($options) ? $options : [];
    }

    private static function construct(array $options): array
    {
        $client = ProjectNameSDK::test();
        $utility = $client->get_utility();
        $ctx = ($utility->make_context)(['options' => Runner::atPath($options), 'config' => self::config()], null);
        $ctx->client = $client;
        $ctx->utility = $utility;
        return Runner::atHome(($utility->make_options)($ctx));
    }

    private function refused(array $options, string $code, string ...$words): void
    {
        try {
            self::construct($options);
        } catch (ProjectNameError $err) {
            $this->assertSame($code, $err->sdk_code, $err->getMessage());
            foreach ($words as $word) {
                $this->assertStringContainsString($word, $err->getMessage());
            }
            return;
        }
        $this->fail('expected a ' . $code . ' error for ' . json_encode($options));
    }

    private static function place(?array &$node, string $path, mixed $value): void
    {
        $at = &$node;
        foreach (explode('.', $path) as $key) {
            $at = &$at[$key];
        }
        $at = $value;
    }

    public function test_construction_refuses_a_client_with_no_credential(): void
    {
        $both = Runner::pathOf('apikey') . ' and ' . Runner::pathOf('secret') . ' options';
        $this->refused([], 'auth_required', $both, "'" . Runner::pathOf('auth') . "' => null");
        $this->refused(['apikey' => 'k1'], 'auth_required', 'the ' . Runner::pathOf('secret') . ' option');
        $this->refused(['apikey' => 'k1', 'secret' => ''], 'auth_required',
            'the ' . Runner::pathOf('secret') . ' option');
        $this->refused(['feature' => ['secrets' => ['active' => false]]], 'auth_required');
    }

    public function test_construction_exemptions(): void
    {
        foreach ([
            ['apikey' => 'k1', 'secret' => 's1'],
            ['auth' => null],
            ['test' => ['active' => true]],
            ['feature' => ['test' => ['active' => true]]],
            ['feature' => ['secrets' => ['active' => true]]],
        ] as $options) {
            $this->assertIsArray(self::construct($options));
        }
    }

    public function test_construction_names_a_server(): void
    {
        foreach ([
            [['server' => 'sandbox'], 'https://sandbox.example.test'],
            [['server' => 'production'], 'https://eu.api.example.test'],
            [['server' => 'sandbox', 'base' => 'http://localhost:9000'], 'http://localhost:9000'],
            [[], 'https://eu.api.example.test'],
            [['server' => ['region' => 'us']], 'https://us.api.example.test'],
        ] as [$options, $base]) {
            $options['auth'] = null;
            $this->assertSame($base, self::construct($options)['base'], json_encode($options));
        }
        $this->refused(['auth' => null, 'server' => 'prod'], 'server_unknown',
            "'prod'", 'production, sandbox');
        $this->refused(['auth' => null, 'server' => 'prod', 'test' => ['active' => true]],
            'server_unknown');
    }

    public function test_construction_refuses_an_unfillable_server_variable(): void
    {
        $this->refused(['auth' => null, 'server' => ['region' => '']], 'server_var_required',
            "the server variable 'region' is required", 'https://{region}.api.example.test');
        $this->assertSame('https://test-region.api.example.test',
            self::construct(['server' => ['region' => ''], 'test' => ['active' => true]])['base']);
    }

    public function test_construction_refuses_an_invalid_option(): void
    {
        $this->refused(['auth' => null, 'base' => ['zz' => 'ZZVALUE1']], 'options_invalid',
            Runner::pathOf('base'), 'ZZVALUE1');
        try {
            self::construct(['apikey' => 'ZZSECRET1', 'secret' => 's1', 'base' => ['zz' => 'ZZSECRET1']]);
        } catch (ProjectNameError $err) {
            $this->assertSame('options_invalid', $err->sdk_code, $err->getMessage());
            foreach ([$err->getMessage(), (string)$err, (string)json_encode($err), print_r($err, true)] as $form) {
                $this->assertStringNotContainsString('ZZSECRET1', $form);
            }
            return;
        }
        $this->fail('expected an options_invalid error');
    }

    public function test_construction_refuses_a_feature_the_sdk_does_not_generate(): void
    {
        $on = ['active' => true];
        $this->refused(['auth' => null, 'feature' => ['nosuch' => $on]], 'feature_unknown',
            "no feature is named 'nosuch'", 'the SDK generates secrets, test');
        $this->refused(['auth' => null, 'feature' => [['name' => 'nosuch', 'active' => true]]],
            'feature_unknown', "'nosuch'");
        $this->refused(['feature' => ['nosuch' => $on, 'secrets' => $on]], 'feature_unknown', "'nosuch'");
        $this->refused(['auth' => null, 'clean' => ['values' => 'nosuch'], 'feature' => ['nosuch' => $on]],
            'feature_unknown', "no feature is named '[redacted]'");
        $this->assertIsArray(self::construct(['auth' => null, 'feature' => ['nosuch' => ['active' => false]]]));
        $this->assertIsArray(self::construct(['auth' => null, 'feature' => ['nosuch' => []]]));
        $carrier = new class {
            public function get_name(): string
            {
                return 'nosuch';
            }
        };
        $carried = ['auth' => null, 'feature' => ['nosuch' => $on], 'extend' => [$carrier]];
        if (null === (ProjectNameSchema::option()['extend']['retired'] ?? null)) {
            $this->assertIsArray(self::construct($carried));
        } else {
            $this->refused($carried, 'option_retired', 'the extend option is retired');
        }
    }

    // A base of its own, so the client takes the first scheme, not a server's.
    private const KEYLESS_BASE = 'https://keyless.example.test';

    // A client built with no credential, outside test mode, as this SDK's config
    // describes it: created, with its one request carrying none, unless the
    // project requires the credential, when construction is refused.
    public function test_construction_keyless(): void
    {
        $config = ProjectNameConfig::shared_config();
        $options = self::configured();
        $schemes = is_array($config['schemes'] ?? null) ? $config['schemes'] : [];
        $scheme = is_array($schemes[0] ?? null) ? $schemes[0] : [];
        $credential = is_array($scheme['credential'] ?? null) ? $scheme['credential']
            : (is_array($config['credential'] ?? null) ? $config['credential'] : []);
        $auth = is_array($scheme['auth'] ?? null) ? $scheme['auth']
            : (is_array($options['auth'] ?? null) ? $options['auth'] : []);
        if ('hmac' === ($scheme['kind'] ?? null)) {
            $this->markTestSkipped('keyless: skipped, the first scheme signs, which the hmac feature does');
        }
        foreach (['apikey', 'secret'] as $name) {
            if (is_string($options[$name] ?? null) && '' !== $options[$name]) {
                $this->markTestSkipped("keyless: skipped, this SDK's config sets a credential");
            }
        }

        $sent = [];
        $fetcher = function ($ctx, $fullurl, $fetchdef) use (&$sent) {
            $headers = [];
            foreach ((array)($fetchdef['headers'] ?? []) as $k => $v) {
                $headers[strtolower((string)$k)] = is_scalar($v) ? (string)$v : json_encode($v);
            }
            $sent[] = ['url' => (string)$fullurl, 'headers' => $headers];
            return [['status' => 200, 'statusText' => 'OK', 'headers' => [],
                'json' => function () { return []; }, 'body' => '{}'], null];
        };
        $opts = ['base' => self::KEYLESS_BASE, 'utility' => ['fetcher' => $fetcher]];

        if (0 < count($credential)) {
            try {
                new ProjectNameSDK(Runner::atPath($opts));
                $this->fail('a client built without its credential was created');
            } catch (ProjectNameError $err) {
                $this->assertSame('auth_required', $err->sdk_code, $err->getMessage());
                foreach (array_merge($credential, ["'" . Runner::pathOf('auth') . "' => null"]) as $name) {
                    $this->assertStringContainsString($name, $err->getMessage());
                }
            }
            $this->assertCount(0, $sent, 'a refused client sent a request');
            fwrite(STDERR, 'keyless: refused without ' . implode(', ', $credential) . "\n");
            return;
        }

        $res = (new ProjectNameSDK(Runner::atPath($opts)))->direct(['path' => '/keyless', 'method' => 'GET']);
        $this->assertTrue(true === ($res['ok'] ?? null), 'the request failed: '
            . (($res['err'] ?? null) instanceof \Throwable ? $res['err']->getMessage() : ''));
        $this->assertCount(1, $sent, 'one request');

        $seen = json_encode($sent[0]);
        $name = is_string($auth['name'] ?? null) ? $auth['name'] : '';
        $where = is_string($auth['in'] ?? null) && '' !== $auth['in'] ? $auth['in'] : 'header';
        foreach (['authorization', 'cookie', 'header' === $where ? strtolower($name) : ''] as $header) {
            $this->assertArrayNotHasKey($header, $sent[0]['headers'], $header . ' was sent: ' . $seen);
        }
        foreach ($sent[0]['headers'] as $value) {
            $this->assertSame(0, preg_match('/^(basic|bearer)\b/i', $value), 'a credential header was sent: ' . $seen);
        }
        if ('query' === $where && '' !== $name) {
            $query = (string)parse_url($sent[0]['url'], PHP_URL_QUERY);
            $names = array_map(fn ($pair) => urldecode(explode('=', $pair, 2)[0]),
                '' === $query ? [] : explode('&', $query));
            $this->assertNotContains($name, $names, 'the credential parameter was sent: ' . $seen);
        }
        fwrite(STDERR, "keyless: sent 1 request, no credential\n");
    }

    // The keyless client's request answered 401, through the steps an operation
    // takes from its point to its response: the error names the options the
    // scheme takes that the client has not set, and only those. With auth
    // switched off it says that, and with a credential it reads as it always has.
    public function test_construction_keyless_401(): void
    {
        $config = ProjectNameConfig::shared_config();
        $options = self::configured();
        $schemes = is_array($config['schemes'] ?? null) ? $config['schemes'] : [];
        $scheme = is_array($schemes[0] ?? null) ? $schemes[0] : [];
        $credential = is_array($scheme['credential'] ?? null) ? $scheme['credential']
            : (is_array($config['credential'] ?? null) ? $config['credential'] : []);
        $needs = is_array($scheme['needs'] ?? null) ? $scheme['needs']
            : (is_array($config['needs'] ?? null) ? $config['needs'] : []);
        if ('hmac' === ($scheme['kind'] ?? null)) {
            $this->markTestSkipped('keyless: skipped, the first scheme signs, which the hmac feature does');
        }
        foreach (['apikey', 'secret'] as $name) {
            if (is_string($options[$name] ?? null) && '' !== $options[$name]) {
                $this->markTestSkipped("keyless: skipped, this SDK's config sets a credential");
            }
        }

        // What the transport was given last, by lower-cased name.
        $given = [];
        $fetcher = function ($ctx, $fullurl, $fetchdef) use (&$given) {
            $given = [];
            foreach ((array)($fetchdef['headers'] ?? []) as $k => $v) {
                $given[strtolower((string)$k)] = (string)$v;
            }
            return [['status' => 401, 'statusText' => 'Unauthorized',
                'headers' => ['content-type' => 'application/json'],
                'json' => function () { return []; }, 'body' => '{}'], null];
        };
        $point = ['parts' => [], 'args' => ['params' => []], 'params' => [], 'alias' => [], 'transform' => []];

        $answer = function (array $set) use ($fetcher, $point): string {
            $client = new ProjectNameSDK(Runner::atPath(array_merge(
                ['base' => self::KEYLESS_BASE, 'utility' => ['fetcher' => $fetcher]], $set)));
            $utility = $client->get_utility();
            $ctx = ($utility->make_context)(['opname' => 'list', 'point' => $point], $client->get_root_ctx());
            foreach ([$utility->make_spec, $utility->make_request, $utility->make_response] as $step) {
                [, $err] = $step($ctx);
                if (null !== $err) {
                    throw $err;
                }
            }
            $err = $ctx->result?->err;
            $this->assertSame('request_status', $err instanceof ProjectNameError ? $err->sdk_code : null,
                (string)($err?->msg ?? ''));
            $this->assertSame(401, $ctx->result->status);
            return $err->msg;
        };

        $bare = 'request: 401: Unauthorized';
        $named = implode(' and ', $needs);
        $unset = fn (array $names) => ': the ' . implode(' and ', $names)
            . (1 < count($names) ? ' options are' : ' option is') . ' not set';
        if (0 === count($credential)) {
            $this->assertSame(0 === count($needs) ? $bare : $bare . $unset($needs), $answer([]));
            fwrite(STDERR, 'keyless: 401 names ' . (0 === count($needs) ? 'no option' : $named) . "\n");
            if (1 < count($needs)) {
                $set = array_slice($needs, 1);
                $this->assertSame($bare . $unset(array_slice($needs, 0, 1)),
                    $answer(array_fill_keys(array_map([Runner::class, 'homeOf'], $set), 'k1')));
                fwrite(STDERR, 'keyless: 401 with ' . implode(' and ', $set) . ' set names ' . $needs[0] . "\n");
            }
        }
        if (0 < count($needs)) {
            $this->assertSame($bare . ': auth is switched off for this client',
                $answer(['auth' => null]));
            fwrite(STDERR, "keyless: 401 with auth off says so\n");
        }
        $keyed = $answer(array_fill_keys(
            array_map([Runner::class, 'homeOf'], 0 < count($needs) ? $needs : ['apikey']), 'k1'));
        $this->assertSame($bare, $keyed);
        fwrite(STDERR, 'keyless: 401 with a credential reads ' . $keyed . "\n");
        if (0 < count($credential)) {
            return;
        }

        // The caller's own header under the scheme's name, its first letter upper
        // case: where it went out, the refusal names no option.
        $auth = is_array($scheme['auth'] ?? null) ? $scheme['auth']
            : (is_array($options['auth'] ?? null) ? $options['auth'] : []);
        // The config omits the name where it is the default.
        $lower = strtolower(is_string($auth['name'] ?? null) ? $auth['name'] : (0 < count($needs) ? 'authorization' : ''));
        $where = is_string($auth['in'] ?? null) && '' !== $auth['in'] ? $auth['in'] : 'header';
        if ('header' !== $where || '' === $lower) {
            fwrite(STDERR, "keyless: 401 with the caller's own header: none, the scheme places no header\n");
            return;
        }
        $own = ucfirst($lower);
        $sent = $read = $removed = 0;
        foreach ([[], ['auth' => null]] as $off) {
            $said = $answer(array_merge(['headers' => [$own => 'OWN01']], $off));
            if ('OWN01' === ($given[$lower] ?? null)) {
                $sent++;
                $this->assertSame($bare, $said, $own . ' went out, yet the refusal reads: ' . $said);
                $read++;
            } else {
                $removed++;
                $this->assertTrue(0 === count($needs) || str_starts_with($said, $bare . ': '), $said);
            }
        }
        fwrite(STDERR, "keyless: 401 with the caller's own header: sent " . $sent . ', bare ' . $read
            . (0 < $removed ? ', removed ' . $removed : '') . "\n");
    }

    // The client reads its options once, at construction, from a map of its
    // own that options_map() copies. Its options take no write and no new
    // map, and a write into that copy or into the root context's options, at
    // any depth, or a new map assigned there, changes no request, whether
    // sent directly or by an operation's steps.
    public function test_construction_a_write_into_the_options_changes_no_request(): void
    {
        $sent = [];
        $fetcher = function ($ctx, $fullurl, $fetchdef) use (&$sent) {
            $probe = [];
            foreach ((array)($fetchdef['headers'] ?? []) as $k => $v) {
                if (str_starts_with(strtolower((string)$k), 'x-probe-')) {
                    $probe[] = strtolower((string)$k);
                }
            }
            sort($probe);
            $sent[] = [(string)parse_url((string)$fullurl, PHP_URL_HOST), $probe];
            return [['status' => 200, 'statusText' => 'OK', 'headers' => [],
                'json' => function () { return []; }, 'body' => '{}'], null];
        };
        $client = new ProjectNameSDK(Runner::atPath(['base' => self::KEYLESS_BASE, 'auth' => null,
            'headers' => ['x-probe-a' => '1'], 'utility' => ['fetcher' => $fetcher]]));
        $point = ['parts' => [], 'args' => ['params' => []], 'params' => [], 'alias' => [], 'transform' => []];

        $call = function () use ($client, $point): void {
            $res = $client->direct(['path' => '/probe', 'method' => 'GET']);
            $this->assertTrue(true === ($res['ok'] ?? null), 'the request failed: '
                . (($res['err'] ?? null) instanceof \Throwable ? $res['err']->getMessage() : ''));
            $utility = $client->get_utility();
            $ctx = ($utility->make_context)(['opname' => 'list', 'point' => $point], $client->get_root_ctx());
            foreach ([$utility->make_spec, $utility->make_request, $utility->make_response] as $step) {
                [, $err] = $step($ctx);
                if (null !== $err) {
                    throw $err;
                }
            }
            $this->assertNull($ctx->result?->err, (string)($ctx->result?->err?->getMessage() ?? ''));
        };

        $written = 'https://written.example.test';
        $call();
        foreach ([
            fn() => self::place($client->options, Runner::pathOf('headers') . '.x-probe-b', '2'),
            fn() => self::place($client->options, Runner::pathOf('base'), $written),
            function () use ($client, $written): void {
                $client->options = Runner::atPath(['base' => $written, 'headers' => ['x-probe-c' => '3']]);
            },
        ] as $write) {
            try {
                $write();
            } catch (\Error $err) {
                $this->assertStringContainsString('readonly', $err->getMessage());
                continue;
            }
            $this->fail('the client options took a write');
        }
        $held = Runner::atHome($client->options);
        $this->assertSame([self::KEYLESS_BASE, null], [$held['base'] ?? null, $held['headers']['x-probe-b'] ?? null]);
        $copy = $client->options_map();
        self::place($copy, Runner::pathOf('headers') . '.x-probe-b', '2');
        self::place($copy, Runner::pathOf('base'), $written);
        $call();
        $root = $client->get_root_ctx();
        self::place($root->options, Runner::pathOf('headers') . '.x-probe-d', '4');
        self::place($root->options, Runner::pathOf('base'), $written);
        $call();
        $root->options = Runner::atPath(['base' => $written, 'headers' => ['x-probe-c' => '3']]);
        $call();
        $this->assertSame(array_fill(0, 8, ['keyless.example.test', ['x-probe-a']]), $sent);
        $read = Runner::atHome($client->options_map());
        $this->assertSame([self::KEYLESS_BASE, ['x-probe-a']], [$read['base'] ?? null, array_values(array_filter(
            array_keys($read['headers'] ?? []), fn($k) => str_starts_with((string)$k, 'x-probe-')))]);
    }
}
