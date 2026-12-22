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
    private const OFF = ['active' => false];

    // The first scheme of this SDK, and the options it reads its credential from.
    private static function first(): ?array
    {
        $first = (ProjectNameConfig::shared_config()['schemes'] ?? [])[0] ?? null;
        return is_array($first) ? $first : null;
    }

    private static function bound(): array
    {
        return array_slice(Runner::slotIds(self::first()), 0, 2);
    }

    private static function config(): array
    {
        return [
            'main' => ['name' => 'Probe'],
            'feature' => ['secrets' => [], 'test' => []],
            'options' => Runner::atPath([
                'base' => 'https://{region}.api.example.test',
                'server' => ['variable' => ['region' => 'eu']],
            ]),
            'servers' => [
                ['name' => 'production', 'url' => 'https://{region}.api.example.test',
                    'variables' => ['region' => 'eu']],
                ['name' => 'sandbox', 'url' => 'https://sandbox.example.test'],
            ],
            'credential' => array_map(fn (string $id): string => ProjectNameSchema::option()[$id]['path'],
                self::bound()),
        ];
    }

    // The config's options where the generator sets them.
    private static function configured(): array
    {
        $options = Runner::atHome(ProjectNameConfig::shared_config()['options'] ?? []);
        return is_array($options) ? $options : [];
    }

    // Whether the config itself sets a credential the first scheme reads.
    private static function keyed(): bool
    {
        foreach (array_slice(Runner::slotIds(self::first()), 0, 1) as $id) {
            $val = Runner::walk(self::configured(), $id);
            if (is_string($val) && '' !== $val) {
                return true;
            }
        }
        return false;
    }

    // Options holding a value at each of these paths.
    private static function holding(array $paths, mixed $value): array
    {
        $opts = [];
        foreach ($paths as $path) {
            Runner::place($opts, $path, $value);
        }
        return $opts;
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
        if ([] === self::bound()) {
            $this->markTestSkipped('this SDK declares no scheme, so no credential is required');
        }
        $credential = self::config()['credential'];
        $this->refused([], 'auth_required', 'set the ' . implode(' and ', $credential) . ' option',
            'set ' . Runner::pathOf('auth.active') . ' to false');
        if (1 < count($credential)) {
            $last = 'the ' . $credential[count($credential) - 1] . ' option';
            $some = self::holding(array_slice($credential, 0, -1), 'k1');
            $this->refused($some, 'auth_required', $last);
            $this->refused(array_replace_recursive($some, self::holding(array_slice($credential, -1), '')),
                'auth_required', $last);
        }
        $this->refused(['feature' => ['secrets' => ['active' => false]]], 'auth_required');
    }

    public function test_construction_exemptions(): void
    {
        foreach ([
            Runner::credential('k1', 's1'),
            ['auth' => self::OFF],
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
            [['server' => ['name' => 'sandbox']], 'https://sandbox.example.test'],
            [['server' => ['name' => 'production']], 'https://eu.api.example.test'],
            [['server' => ['name' => 'sandbox'], 'base' => 'http://localhost:9000'], 'http://localhost:9000'],
            [[], 'https://eu.api.example.test'],
            [['server' => ['variable' => ['region' => 'us']]], 'https://us.api.example.test'],
        ] as [$options, $base]) {
            $options['auth'] = self::OFF;
            $this->assertSame($base, self::construct($options)['base'], json_encode($options));
        }
        $this->refused(['auth' => self::OFF, 'server' => ['name' => 'prod']], 'server_unknown',
            "'prod'", 'production, sandbox');
        $this->refused(['auth' => self::OFF, 'server' => ['name' => 'prod'], 'test' => ['active' => true]],
            'server_unknown');
    }

    public function test_construction_refuses_an_unfillable_server_variable(): void
    {
        $this->refused(['auth' => self::OFF, 'server' => ['variable' => ['region' => '']]], 'server_var_required',
            "the server variable 'region' is required", 'https://{region}.api.example.test');
        $this->assertSame('https://test-region.api.example.test',
            self::construct(['server' => ['variable' => ['region' => '']], 'test' => ['active' => true]])['base']);
    }

    public function test_construction_refuses_an_invalid_option(): void
    {
        $this->refused(['auth' => self::OFF, 'base' => ['zz' => 'ZZVALUE1']], 'options_invalid',
            Runner::pathOf('base'), 'ZZVALUE1');
        // The value is a credential where the SDK takes one, else a value to clean.
        $keys = Runner::credential('ZZSECRET1', 's1');
        $keys = [] === $keys ? ['clean' => ['values' => ['ZZSECRET1']]] : $keys;
        try {
            self::construct($keys + ['base' => ['zz' => 'ZZSECRET1']]);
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
        $this->refused(['auth' => self::OFF, 'feature' => ['nosuch' => $on]], 'feature_unknown',
            "no feature is named 'nosuch'", 'the SDK generates secrets, test');
        $this->refused(['auth' => self::OFF, 'feature' => [['name' => 'nosuch', 'active' => true]]],
            'feature_unknown', "'nosuch'");
        $this->refused(['feature' => ['nosuch' => $on, 'secrets' => $on]], 'feature_unknown', "'nosuch'");
        $this->refused(['auth' => self::OFF, 'clean' => ['values' => ['nosuch']], 'feature' => ['nosuch' => $on]],
            'feature_unknown', "no feature is named '[redacted]'");
        $this->assertIsArray(self::construct(['auth' => self::OFF, 'feature' => ['nosuch' => ['active' => false]]]));
        $this->assertIsArray(self::construct(['auth' => self::OFF, 'feature' => ['nosuch' => []]]));
        $carrier = new class {
            public function get_name(): string
            {
                return 'nosuch';
            }
        };
        $carried = ['auth' => self::OFF, 'feature' => ['nosuch' => $on], 'extend' => [$carrier]];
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
        if (self::keyed()) {
            $this->markTestSkipped("keyless: skipped, this SDK's config sets a credential");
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
                foreach (array_merge($credential, ['set ' . Runner::pathOf('auth.active') . ' to false']) as $name) {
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
        if (self::keyed()) {
            $this->markTestSkipped("keyless: skipped, this SDK's config sets a credential");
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
                $this->assertSame($bare . $unset(array_slice($needs, 0, 1)), $answer(self::holding($set, 'k1')));
                fwrite(STDERR, 'keyless: 401 with ' . implode(' and ', $set) . ' set names ' . $needs[0] . "\n");
            }
        }
        if (0 < count($needs)) {
            $this->assertSame($bare . ': auth is switched off for this client',
                $answer(['auth' => self::OFF]));
            fwrite(STDERR, "keyless: 401 with auth off says so\n");
        }
        $keyed = $answer(0 < count($needs) ? self::holding($needs, 'k1') : Runner::credential('k1'));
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
        foreach ([[], ['auth' => self::OFF]] as $off) {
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
    // own that $client->options copies. Its options take no write and no new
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
        $client = new ProjectNameSDK(Runner::atPath(['base' => self::KEYLESS_BASE, 'auth' => self::OFF,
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
        $copy = $client->options;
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
        $read = Runner::atHome($client->options);
        $this->assertSame([self::KEYLESS_BASE, ['x-probe-a']], [$read['base'] ?? null, array_values(array_filter(
            array_keys($read['headers'] ?? []), fn($k) => str_starts_with((string)$k, 'x-probe-')))]);
    }

    // The options make_options returns for these, at this SDK's paths.
    private static function made(array $options): mixed
    {
        $client = ProjectNameSDK::test();
        $utility = $client->get_utility();
        $ctx = ($utility->make_context)(['options' => $options, 'config' => self::config()], null);
        $ctx->client = $client;
        $ctx->utility = $utility;
        return ($utility->make_options)($ctx);
    }

    private static function placed(string $path, mixed $value): array
    {
        $opts = [];
        Runner::place($opts, $path, $value);
        return $opts;
    }

    private function refusal(array $options): array
    {
        try {
            self::made($options);
        } catch (ProjectNameError $err) {
            return [$err->sdk_code, $err->getMessage()];
        }
        $this->fail('expected a refusal for ' . json_encode($options));
    }

    // The cases a constructor refuses before it validates anything: an option set
    // where it was set before 5.0.0, a value of the type it had, and a retired one.
    private static function moved_cases(): array
    {
        $taken = [];
        foreach (ProjectNameSchema::option() as $entry) {
            if (true === ($entry['active'] ?? null)) {
                foreach ($entry['was'] ?? [] as $was) {
                    $taken[$was][] = $entry['path'];
                }
            }
        }
        ksort($taken, SORT_STRING);
        $cases = [];
        foreach ($taken as $was => $paths) {
            sort($paths, SORT_STRING);
            $cases[] = [self::placed((string) $was, 'sample'), 'option_moved', (string) $was,
                'has moved: set ' . implode(' or ', $paths) . ' instead'];
        }
        return $cases;
    }

    // The form a value had, as the option's record writes it.
    private static function literal(string $text): mixed
    {
        if ('null' === $text) {
            return null;
        }
        if (1 === preg_match('/^-?\d+$/', $text)) {
            return (int) $text;
        }
        return in_array($text[0] ?? '', ["'", '"'], true) ? substr($text, 1, -1) : $text;
    }

    private const SAMPLES = ['string' => 'prod', 'map' => ['region' => 'eu']];

    private static function earlier_cases(): array
    {
        $cases = [];
        foreach (ProjectNameSchema::option() as $entry) {
            $earlier = $entry['earlier'] ?? null;
            if (true !== ($entry['active'] ?? null) || !is_array($earlier)) {
                continue;
            }
            $parts = explode(' in place of ', $earlier['text']);
            $value = 'option_retyped' === $earlier['code']
                ? self::literal(end($parts)) : self::SAMPLES[$earlier['from']] ?? null;
            $cases[] = [self::placed($earlier['at'], $value), $earlier['code'], $earlier['at'], $earlier['text']];
        }
        return $cases;
    }

    private static function retired_cases(): array
    {
        $cases = [];
        foreach (ProjectNameSchema::option() as $entry) {
            if (is_string($entry['retired'] ?? null)) {
                $cases[] = [self::placed($entry['path'], true), 'option_retired', $entry['path'],
                    'is retired: ' . $entry['retired']];
            }
        }
        return $cases;
    }

    // A credential no scheme reads, at its path or at a former path that only
    // such options list, the first of them in the table giving the reason.
    private static function unused_cases(): array
    {
        $listed = [];
        $entries = array_values(ProjectNameSchema::option());
        foreach ($entries as $entry) {
            if (true === ($entry['active'] ?? null)) {
                foreach ($entry['was'] ?? [] as $was) {
                    $listed[$was] = true;
                }
            }
        }
        usort($entries, fn (array $a, array $b): int => (int) $a['slot'] <=> (int) $b['slot']);
        $cases = [];
        foreach ($entries as $entry) {
            if (!is_string($entry['unused'] ?? null)) {
                continue;
            }
            foreach ([$entry['path'], ...($entry['was'] ?? [])] as $at) {
                if (!isset($listed[$at]) && !isset($cases[$at])) {
                    $cases[$at] = [self::placed((string) $at, 'sample'), 'option_unused', (string) $at,
                        'is not used: ' . $entry['unused']];
                }
            }
        }
        return array_values($cases);
    }

    private function check(array $cases): void
    {
        $failed = [];
        foreach ($cases as [$options, $code, $at, $text]) {
            [$got, $message] = $this->refusal(array_key_exists('auth', $options)
                ? $options : $options + ['auth' => self::OFF]);
            $words = ': the ' . $at . ' option ' . $text;
            if ($code !== $got || !str_ends_with($message, $words)) {
                $failed[] = json_encode($options) . ': wanted ' . $code . ' ending ' . json_encode($words)
                    . ', got ' . $got . ': ' . $message;
            }
        }
        $this->assertSame([], $failed, implode("\n", $failed));
    }

    public function test_construction_refuses_an_option_at_a_key_it_has_left(): void
    {
        $cases = array_merge(self::moved_cases(), array_values(array_filter(self::earlier_cases(),
            fn (array $c): bool => 'option_moved' === $c[1])));
        $this->assertNotEmpty($cases, "this SDK's table moves no option");
        $this->check($cases);
        $twice = count(array_filter($cases, fn (array $c): bool => str_contains($c[3], ' or ')));
        fwrite(STDERR, 'moved: refused ' . count($cases) . ' key(s), ' . $twice . " naming more than one option\n");
    }

    public function test_construction_refuses_a_value_of_the_type_an_option_had(): void
    {
        $cases = array_values(array_filter(self::earlier_cases(),
            fn (array $c): bool => 'option_retyped' === $c[1]));
        $this->assertNotEmpty($cases, "this SDK's table retypes no option");
        $forms = array_values(array_unique(array_map(
            fn (array $c): string => get_debug_type(Runner::walk($c[0], $c[2])), $cases)));
        $this->assertContains('string', $forms, json_encode($forms));
        $this->assertContains('null', $forms, json_encode($forms));
        $this->check($cases);
        fwrite(STDERR, 'retyped: refused ' . count($cases) . " value(s)\n");
    }

    public function test_construction_refuses_a_retired_option(): void
    {
        $cases = self::retired_cases();
        $this->assertNotEmpty($cases, "this SDK's table retires no option");
        $this->check($cases);
        fwrite(STDERR, 'retired: refused ' . count($cases) . " option(s)\n");
    }

    public function test_construction_refuses_a_credential_no_scheme_reads(): void
    {
        $cases = self::unused_cases();
        // A path an active option lists is refused as moved, though an unused
        // option sits at it.
        $moved = [];
        foreach (self::moved_cases() as $c) {
            $moved[$c[2]] = $c;
        }
        $taken = [];
        foreach (ProjectNameSchema::option() as $entry) {
            if (is_string($entry['unused'] ?? null) && isset($moved[$entry['path']])) {
                $taken[] = $moved[$entry['path']];
            }
        }
        if ([] === $cases && [] === $taken) {
            $this->markTestSkipped('this SDK reads every credential its table holds');
        }
        $this->check(array_merge($cases, $taken));
        fwrite(STDERR, 'unused: refused ' . count($cases) . ' key(s), ' . count($taken)
            . " an active option took over\n");
    }

    // Given several keys it refuses, the constructor names the deepest, and of
    // keys as deep, the first in the option table.
    public function test_construction_refuses_the_deepest_key_first(): void
    {
        $moved = [];
        foreach (self::moved_cases() as $c) {
            $moved[$c[2]] = $c;
        }
        $retired = [];
        foreach (self::retired_cases() as $c) {
            $retired[$c[2]] = $c;
        }
        $this->assertTrue(isset($moved['prefix'], $moved['suffix'], $retired['auth.basic']),
            json_encode(array_merge(array_keys($moved), array_keys($retired))));
        [$code, $message] = $this->refusal(['prefix' => 'x', 'auth' => ['basic' => true]]);
        $this->assertSame('option_retired', $code, $message);
        $this->assertStringEndsWith(': the auth.basic option ' . $retired['auth.basic'][3], $message);
        $slot = [];
        foreach (ProjectNameSchema::option() as $entry) {
            if (is_string($entry['retired'] ?? null)) {
                $slot[$entry['path']] = $entry['slot'];
            }
            if (true === ($entry['active'] ?? null)) {
                foreach ($entry['was'] ?? [] as $was) {
                    $slot[$was] = $entry['slot'];
                }
            }
        }
        // A shallow key early in the table and a deeper one after it: the first in
        // the table alone would name the shallow one.
        $cases = array_merge(self::moved_cases(), self::retired_cases());
        usort($cases, fn (array $a, array $b): int => $slot[$a[2]] <=> $slot[$b[2]]);
        $shallow = null;
        $deep = null;
        foreach ($cases as $c) {
            if (null === $shallow && !str_contains($c[2], '.')) {
                $shallow = $c;
            }
        }
        foreach ($cases as $c) {
            if (null === $deep && null !== $shallow && str_contains($c[2], '.')
                && $slot[$c[2]] > $slot[$shallow[2]] && explode('.', $c[2])[0] !== $shallow[2]) {
                $deep = $c;
            }
        }
        $this->assertNotNull($deep, json_encode(array_map(fn (array $c): string => $c[2], $cases)));
        [$code, $message] = $this->refusal($shallow[0] + $deep[0]);
        $this->assertSame($deep[1], $code, $message);
        $this->assertStringEndsWith(': the ' . $deep[2] . ' option ' . $deep[3], $message);
        $first = $slot['prefix'] <= $slot['suffix'] ? 'prefix' : 'suffix';
        [$code, $message] = $this->refusal(['auth' => self::OFF, 'suffix' => 'y', 'prefix' => 'x']);
        $this->assertSame('option_moved', $code, $message);
        $this->assertStringEndsWith(': the ' . $first . ' option ' . $moved[$first][3], $message);
    }

    public function test_construction_test_active_puts_the_client_in_test_mode(): void
    {
        $out = self::made(['test' => ['active' => true]]);
        $this->assertTrue(Runner::walk($out, ProjectNameSchema::option()['test.active']['path']));
        $this->assertTrue(Runner::walk($out, 'feature.test.active'), json_encode(Runner::walk($out, 'feature')));
        $client = new ProjectNameSDK(Runner::atPath(['test' => ['active' => true]]));
        $this->assertTrue(Runner::walk($client->options, 'feature.test.active'));
    }

    public function test_construction_test_keeps_a_feature_given_in_extend(): void
    {
        if (null !== (ProjectNameSchema::option()['extend']['retired'] ?? null)) {
            $this->markTestSkipped('this SDK retires the extend option');
        }
        $watch = new class extends ProjectNameBaseFeature {
            public function __construct()
            {
                parent::__construct();
                $this->name = 'watch';
            }
        };
        $client = ProjectNameSDK::test(null, Runner::atPath(['extend' => [$watch]]));
        $this->assertContains($watch, $client->features, 'test() dropped the feature given in extend');
    }

    public function test_construction_a_list_replaces_its_default_whole(): void
    {
        $entry = ProjectNameSchema::option()['clean.keys'];
        $this->assertTrue(is_array($entry['default']) && 1 < count($entry['default']),
            json_encode($entry['default']));
        $this->assertSame(['zzkey'], Runner::walk(self::made(['auth' => self::OFF,
            'clean' => self::placed('keys', ['zzkey'])]), $entry['path']));
        $this->assertSame($entry['default'], Runner::walk(self::made(['auth' => self::OFF]), $entry['path']));
    }

    // What one request of a client of these options carried: its URL and headers.
    private function sent(array $options): array
    {
        $seen = [];
        $fetcher = function ($ctx, $fullurl, $fetchdef) use (&$seen) {
            $headers = [];
            foreach ((array)($fetchdef['headers'] ?? []) as $k => $v) {
                $headers[strtolower((string)$k)] = is_scalar($v) ? (string)$v : json_encode($v);
            }
            $seen[] = ['url' => (string)$fullurl, 'headers' => $headers];
            return [['status' => 200, 'statusText' => 'OK', 'headers' => [],
                'json' => function () { return []; }, 'body' => '{}'], null];
        };
        $client = new ProjectNameSDK(Runner::atPath(array_merge($options,
            ['base' => self::KEYLESS_BASE, 'utility' => ['fetcher' => $fetcher]])));
        $res = $client->direct(['path' => '/probe', 'method' => 'GET']);
        $this->assertTrue(true === ($res['ok'] ?? null), 'the request failed: '
            . (($res['err'] ?? null) instanceof \Throwable ? $res['err']->getMessage() : ''));
        return $seen[0];
    }

    // Each scheme of this SDK reads its credential from the options its kind
    // binds, wherever this SDK sets them, and switching auth off sends none.
    public function test_construction_a_credential_goes_through_its_scheme(): void
    {
        $schemes = array_values(array_filter(ProjectNameConfig::shared_config()['schemes'] ?? [],
            fn ($s): bool => is_array($s) && in_array($s['kind'] ?? null, ['apikey', 'bearer', 'basic'], true)));
        if ([] === $schemes) {
            $this->markTestSkipped('this SDK declares no scheme that places a credential');
        }
        foreach ($schemes as $scheme) {
            $keys = Runner::credential('ZZKEY01', 'ZZPASS01', $scheme);
            $this->assertNotEmpty($keys, json_encode($scheme));
            $given = '' === (string)($scheme['name'] ?? '') ? $keys
                : $keys + ['auth' => ['scheme' => $scheme['name']]];
            $wire = $this->sent($given);
            $seen = json_encode($wire, JSON_UNESCAPED_SLASHES);
            if ('basic' === $scheme['kind']) {
                $pair = base64_encode('ZZKEY01:ZZPASS01');
                $this->assertNotEmpty(array_filter($wire['headers'],
                    fn ($v): bool => str_contains((string)$v, $pair)), $seen);
            } else {
                $this->assertStringContainsString('ZZKEY01', $seen);
            }
            $off = json_encode($this->sent($keys + ['auth' => self::OFF]));
            $this->assertStringNotContainsString('ZZKEY01', $off);
            $this->assertStringNotContainsString('ZZPASS01', $off);
            fwrite(STDERR, 'credential: ' . $scheme['kind'] . ' through '
                . implode(', ', array_keys($keys)) . ", none with auth off\n");
        }
    }
}
