<?php
declare(strict_types=1);

// ProjectName SDK construction test
//
// A client at construction: make_options over a config that declares a
// credential, its servers and its features, and over the option keys this
// SDK's own table moves, retypes, retires or does not use.

require_once __DIR__ . '/../projectname_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\Framework\TestCase;

class ConstructionTest extends TestCase
{
    private const OFF = ['active' => false];

    // A base of its own, so the client takes the first scheme, not a server's.
    private const KEYLESS_BASE = 'https://keyless.example.test';

    private static function entries(): array
    {
        $entries = array_values(ProjectNameSchema::option());
        usort($entries, fn (array $a, array $b): int => (int) $a['slot'] <=> (int) $b['slot']);
        return $entries;
    }

    // The text a masked value reads as: the table's default, else the spec's.
    private static function mask(): string
    {
        $entry = ProjectNameSchema::option()['clean.mask'];
        return (string) ($entry['default'] ?? Runner::walk(ProjectNameSchema::optspec(), $entry['path']));
    }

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

    // The sets of schemes a client chooses between, and the first.
    private static function sets(): array
    {
        return array_values(array_filter(ProjectNameConfig::shared_config()['sets'] ?? [], 'is_array'));
    }

    private static function firstSet(): ?array
    {
        return self::sets()[0] ?? null;
    }

    private static function idPath(string $id): string
    {
        return ProjectNameSchema::option()[$id]['path'] ?? $id;
    }

    private static function listed(mixed ...$found): array
    {
        foreach ($found as $each) {
            if (is_array($each)) {
                return $each;
            }
        }
        return [];
    }

    // What the first set is refused without, the options that set it, and
    // whether a scheme of it signs, by path.
    private static function firstRequired(): array
    {
        $first = self::firstSet();
        $config = ProjectNameConfig::shared_config();
        return null === $first ? self::listed(self::first()['credential'] ?? null, $config['credential'] ?? null)
            : array_map(fn ($id) => self::idPath((string)$id), $first['credential'] ?? []);
    }

    private static function firstNeeds(): array
    {
        $first = self::firstSet();
        $config = ProjectNameConfig::shared_config();
        return null === $first ? self::listed(self::first()['needs'] ?? null, $config['needs'] ?? null)
            : array_map(fn ($id) => self::idPath((string)$id), $first['option'] ?? []);
    }

    private static function firstSigns(): bool
    {
        $first = self::firstSet();
        foreach (null === $first ? array_filter([self::first()]) : ($first['scheme'] ?? []) as $s) {
            if ('hmac' === ($s['kind'] ?? null)) {
                return true;
            }
        }
        return false;
    }

    // The first of the servers the tests declare, by the name this SDK's own has
    // where it requires one.
    private static function named(): string
    {
        return ProjectNameSchema::option()['server.name']['example'] ?? 'production';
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
                ['name' => self::named(), 'url' => 'https://{region}.api.example.test',
                    'variables' => ['region' => 'eu']],
                ['name' => 'sandbox', 'url' => 'https://sandbox.example.test'],
            ],
            'credential' => array_map(fn (string $id): string => ProjectNameSchema::option()[$id]['path'],
                self::bound()),
        ];
    }

    // The same with station generated beside secrets.
    private static function stationed(): array
    {
        $config = self::config();
        $config['feature']['station'] = [];
        return $config;
    }

    private static function station(): ProjectNameBaseFeature
    {
        $station = new ProjectNameBaseFeature();
        $station->name = 'station';
        return $station;
    }

    // The config's options where the generator sets them.
    private static function configured(): array
    {
        $options = Runner::atHome(ProjectNameConfig::shared_config()['options'] ?? []);
        return is_array($options) ? $options : [];
    }

    // Whether the config itself sets a credential the first set reads.
    private static function keyed(): bool
    {
        $first = self::firstSet();
        foreach (array_slice(null === $first ? Runner::slotIds(self::first()) : Runner::setIds($first), 0, 1) as $id) {
            $val = Runner::walk(self::configured(), $id);
            if (is_string($val) && '' !== $val) {
                return true;
            }
        }
        return false;
    }

    // The active feature that resolves the credential, in these options.
    private static function resolver(array $options): ?string
    {
        foreach (['secrets', 'station'] as $name) {
            if (true === Runner::walk($options, Runner::pathOf('feature.' . $name . '.active'))) {
                return $name;
            }
        }
        return null;
    }

    // A config that starts such a feature leaves the keyless tests nothing to prove.
    // phpunit shows a skip's reason only under a flag its versions spell differently.
    private function skipResolved(): void
    {
        $client = new ProjectNameSDK(Runner::atPath(['base' => self::KEYLESS_BASE, 'auth' => self::OFF]));
        $name = self::resolver($client->options);
        if (null !== $name) {
            $why = 'keyless: skipped, the ' . $name . ' feature resolves the credential';
            fwrite(STDERR, $why . "\n");
            $this->markTestSkipped($why);
        }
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

    private static function placed(string $path, mixed $value): array
    {
        $opts = [];
        Runner::place($opts, $path, $value);
        return $opts;
    }

    // A header name in lower case, and with its first letter upper case.
    private static function spellings(string $name): array
    {
        return [strtolower($name), ucfirst(strtolower($name))];
    }

    // What a request carries: its URL and each header by lower-cased name, a
    // name spelled twice joined.
    private static function wire(mixed $fullurl, mixed $fetchdef): array
    {
        $headers = [];
        foreach ((array)($fetchdef['headers'] ?? []) as $key => $value) {
            $value = is_scalar($value) ? (string)$value : json_encode($value);
            $name = strtolower((string)$key);
            $headers[$name] = isset($headers[$name]) ? $headers[$name] . ', ' . $value : $value;
        }
        return ['url' => (string)$fullurl, 'headers' => $headers];
    }

    private static function whereOf(array $scheme): string
    {
        return (string)($scheme['auth']['in'] ?? 'header');
    }

    // The config omits the name where it is the default.
    private static function nameOf(array $scheme): string
    {
        return (string)($scheme['auth']['name'] ?? 'Authorization');
    }

    private static function schemeAt(string $where, string $name): array
    {
        return ['auth' => ['in' => $where, 'name' => $name]];
    }

    // The options that set a value under a scheme's name for every call: a header
    // or a cookie, in each spelling of the header, or a parameter's default.
    private static function ways(array $scheme, string $value): array
    {
        [$where, $name] = [self::whereOf($scheme), self::nameOf($scheme)];
        if ('query' === $where) {
            return [['params' => [$name => $value]]];
        }
        if ('cookie' === $where) {
            [$name, $value] = ['cookie', 'theme=dark; ' . $name . '=' . $value];
        }
        return array_map(fn (string $own): array => ['headers' => [$own => $value]], self::spellings($name));
    }

    // The options make_options makes of these under a config, each at its path.
    private static function made(array $options, ?array $config = null): mixed
    {
        $client = ProjectNameSDK::test();
        $utility = $client->get_utility();
        $ctx = ($utility->make_context)(['options' => $options, 'config' => $config ?? self::config()], null);
        $ctx->client = $client;
        $ctx->utility = $utility;
        return ($utility->make_options)($ctx);
    }

    // The same, given and answered where the generator sets each option. A base
    // or a scheme filled in here would replace the config's.
    private static function construct(array $options): array
    {
        return Runner::atHome(self::made(Runner::filled(Runner::asGiven($options),
            Runner::pathOf('base'), Runner::pathOf('auth.scheme'))));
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
        $paths = self::config()['credential'];
        $this->refused([], 'auth_required', 'set the ' . implode(' and ', $paths) . ' option',
            'set ' . Runner::pathOf('auth.active') . ' to false');
        if (1 < count($paths)) {
            $last = 'the ' . $paths[count($paths) - 1] . ' option';
            $some = self::holding(array_slice($paths, 0, -1), 'k1');
            $this->refused($some, 'auth_required', $last);
            Runner::place($some, $paths[count($paths) - 1], '');
            $this->refused($some, 'auth_required', $last);
        }
        $this->refused(['feature' => ['secrets' => ['active' => false]]], 'auth_required');
        $this->refused(['feature' => ['station' => ['active' => false]]], 'auth_required');
    }

    public function test_construction_exemptions(): void
    {
        if ([] === self::bound()) {
            $this->markTestSkipped('this SDK declares no scheme, so no credential is required');
        }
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

    // Station places the credential at the transport, as secrets does: generated,
    // or carried by an extend instance, which is how station adopts a client.
    public function test_construction_an_active_station_exempts_it(): void
    {
        if ([] === self::bound()) {
            $this->markTestSkipped('this SDK declares no scheme, so no credential is required');
        }
        $on = ['active' => true];
        $this->assertIsArray(self::made(Runner::atPath(['feature' => ['station' => $on]]), self::stationed()));
        try {
            self::made(Runner::atPath(['feature' => ['station' => self::OFF]]), self::stationed());
            $this->fail('expected an auth_required error for station off');
        } catch (ProjectNameError $err) {
            $this->assertSame('auth_required', $err->sdk_code, $err->getMessage());
        }
        $this->refused(['feature' => ['station' => $on]], 'feature_unknown', "no feature is named 'station'");
        if (null === (ProjectNameSchema::option()['extend']['retired'] ?? null)) {
            $this->assertIsArray(self::construct(['feature' => ['station' => $on], 'extend' => [self::station()]]));
        }
        $this->assertSame('station', self::resolver(Runner::atPath(['feature' => ['station' => $on]])));
        $this->assertNull(self::resolver(Runner::atPath(['feature' => ['station' => self::OFF]])));
    }

    public function test_construction_names_a_server(): void
    {
        foreach ([
            [['server' => ['name' => 'sandbox']], 'https://sandbox.example.test'],
            [['server' => ['name' => self::named()]], 'https://eu.api.example.test'],
            [['server' => ['name' => 'sandbox'], 'base' => 'http://localhost:9000'], 'http://localhost:9000'],
            [[], 'https://eu.api.example.test'],
            [['server' => ['variable' => ['region' => 'us']]], 'https://us.api.example.test'],
        ] as [$options, $base]) {
            $options['auth'] = self::OFF;
            $this->assertSame($base, self::construct($options)['base'], json_encode($options));
        }
        $this->refused(['auth' => self::OFF, 'server' => ['name' => 'prod']], 'server_unknown',
            "'prod'", self::named() . ', sandbox');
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
        $base = explode('.', Runner::pathOf('base'));
        $this->refused(['auth' => self::OFF, 'base' => ['zz' => 'ZZVALUE1']], 'options_invalid',
            end($base), 'ZZVALUE1');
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
            'feature_unknown', "no feature is named '" . self::mask() . "'");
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
            $this->refused($carried, 'option_retired',
                'the ' . ProjectNameSchema::option()['extend']['path'] . ' option is retired');
        }
    }

    // A client built with no credential, outside test mode, as this SDK's config
    // describes it: created, with its one request carrying none, unless the
    // project requires the credential, when construction is refused.
    public function test_construction_keyless(): void
    {
        $options = self::configured();
        $credential = self::firstRequired();
        $first = self::firstSet();
        $placing = array_values(array_filter(null === $first
            ? [['auth' => is_array($options['auth'] ?? null) ? $options['auth'] : []]] : ($first['scheme'] ?? []),
            fn ($s) => 'hmac' !== ($s['kind'] ?? null)));
        if (self::firstSigns()) {
            $this->markTestSkipped('keyless: skipped, the first scheme signs, which the hmac feature does');
        }
        $this->skipResolved();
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
        foreach ($placing as $scheme) {
            $auth = is_array($scheme['auth'] ?? null) ? $scheme['auth'] : [];
            $name = is_string($auth['name'] ?? null) ? $auth['name'] : '';
            $where = is_string($auth['in'] ?? null) && '' !== $auth['in'] ? $auth['in'] : 'header';
            foreach (['authorization', 'cookie', 'header' === $where ? strtolower($name) : ''] as $header) {
                $this->assertArrayNotHasKey($header, $sent[0]['headers'], $header . ' was sent: ' . $seen);
            }
            if ('query' === $where && '' !== $name) {
                $query = (string)parse_url($sent[0]['url'], PHP_URL_QUERY);
                $names = array_map(fn ($pair) => urldecode(explode('=', $pair, 2)[0]),
                    '' === $query ? [] : explode('&', $query));
                $this->assertNotContains($name, $names, 'the credential parameter was sent: ' . $seen);
            }
        }
        foreach ($sent[0]['headers'] as $value) {
            $this->assertSame(0, preg_match('/^(basic|bearer)\b/i', $value), 'a credential header was sent: ' . $seen);
        }
        fwrite(STDERR, "keyless: sent 1 request, no credential\n");
    }

    // What an unauthorized answer says where the first set lacks these options, and
    // the feature that would place a credential for one of its schemes.
    private static function unset(array $names): string
    {
        $several = 1 < count($names);
        $listed = $several ? implode(', ', array_slice($names, 0, -1)) . ' and ' . end($names) : $names[0];
        $said = ': the ' . $listed . ($several ? ' options are' : ' option is') . ' not set';
        foreach (self::firstSet()['scheme'] ?? [] as $scheme) {
            if (isset($scheme['feature'])
                && [] !== array_intersect($names, array_map([self::class, 'idPath'], Runner::slotIds($scheme)))) {
                return $said . ($several ? ', and' : ' and') . ' the ' . $scheme['feature'] . ' feature is not active';
            }
        }
        return $said;
    }

    // The keyless client's request answered 401, through the steps an operation
    // takes from its point to its response: the error names the options the
    // scheme takes that the client has not set, and only those. With auth
    // switched off it says that, and with a credential it reads as it always has.
    public function test_construction_keyless_401(): void
    {
        $config = ProjectNameConfig::shared_config();
        $options = self::configured();
        $credential = self::firstRequired();
        $needs = self::firstNeeds();
        if (self::firstSigns()) {
            $this->markTestSkipped('keyless: skipped, the first scheme signs, which the hmac feature does');
        }
        $this->skipResolved();
        if (self::keyed()) {
            $this->markTestSkipped("keyless: skipped, this SDK's config sets a credential");
        }

        $answer = fn (array $set): string => $this->answer401($set)[2];

        $bare = 'request: 401: Unauthorized';
        $named = implode(' and ', $needs);
        if (0 === count($credential)) {
            $this->assertSame(0 === count($needs) ? $bare : $bare . self::unset($needs), $answer([]));
            fwrite(STDERR, 'keyless: 401 names ' . (0 === count($needs) ? 'no option' : $named) . "\n");
            if (1 < count($needs)) {
                $set = array_slice($needs, 1);
                $this->assertSame($bare . self::unset(array_slice($needs, 0, 1)), $answer(self::holding($set, 'k1')));
                fwrite(STDERR, 'keyless: 401 with ' . implode(' and ', $set) . ' set names ' . $needs[0] . "\n");
            }
        }
        if (0 < count($needs)) {
            $this->assertSame($bare . ': auth is switched off for this client',
                $answer(['auth' => self::OFF]));
            fwrite(STDERR, "keyless: 401 with auth off says so\n");
        }
        $keys = 0 < count($needs) ? self::holding($needs, 'k1') : Runner::credential('k1');
        $keyed = $answer($keys);
        $this->assertSame($bare, $keyed);
        fwrite(STDERR, 'keyless: 401 with a credential reads ' . $keyed . "\n");
        // Station places the credential after the auth step, which leaves no mark.
        if (null === (ProjectNameSchema::option()['extend']['retired'] ?? null)
            && !array_key_exists('station', (array)($config['feature'] ?? []))) {
            $this->assertSame($bare, $answer(['feature' => ['station' => ['active' => true]],
                'extend' => [self::station()]]));
            fwrite(STDERR, "keyless: 401 with station active reads bare\n");
        }
        if (0 < count($credential)) {
            return;
        }

        // What the caller sets under the scheme's name goes out where the client
        // places no credential and gives way to the one it places, once either way,
        // and the refusal names no option. A set of several schemes has no one name.
        $schemes = self::firstSet()['scheme'] ?? [];
        $scheme = $schemes[0] ?? ['auth' => $options['auth'] ?? null];
        if (1 < count($schemes) || ([] === $needs && !isset($scheme['auth']['name']))) {
            fwrite(STDERR, "keyless: 401 with the caller's own credential: none, the first set has no one name\n");
            return;
        }
        $sent = $replaced = $read = 0;
        foreach (self::ways($scheme, 'OWN01') as $way) {
            foreach ([[[], false], [['auth' => self::OFF], false], [$keys, true]] as [$opts, $held]) {
                [, $wire, $said] = $this->answer401(array_merge($opts, $way), $scheme);
                $which = json_encode([$way, $opts, $wire]);
                $value = self::carried($wire, $scheme);
                if ($held) {
                    $this->assertNotNull($value, $which);
                    $this->assertSame(0, preg_match('/OWN01|, /', $value), $which);
                    $replaced++;
                } else {
                    $this->assertSame('OWN01', $value, $which);
                    $sent++;
                }
                $this->assertSame($bare, $said, $which);
                $read++;
            }
        }
        fwrite(STDERR, "keyless: 401 with the caller's own " . self::whereOf($scheme) . ': sent ' . $sent
            . ', replaced ' . $replaced . ', bare ' . $read . "\n");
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
        // A project may start cache for every client, which would answer the repeats.
        $client = new ProjectNameSDK(Runner::atPath(['base' => self::KEYLESS_BASE, 'auth' => self::OFF,
            'headers' => ['x-probe-a' => '1'], 'feature' => ['cache' => self::OFF],
            'utility' => ['fetcher' => $fetcher]]));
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

    // What make_options refuses these with: its code and message.
    private function refusal(array $options, ?array $config = null): array
    {
        try {
            self::made($options, $config);
        } catch (ProjectNameError $err) {
            return [$err->sdk_code, $err->getMessage()];
        }
        return ['', 'nothing was refused: ' . json_encode($options)];
    }

    // Each refused alone, auth off beside it where that is another key.
    private function check(array $cases): void
    {
        $off = Runner::pathOf('auth.active');
        $failed = [];
        foreach ($cases as [$options, $code, $at, $text]) {
            $given = $options;
            if (explode('.', $off)[0] !== explode('.', $at)[0]) {
                Runner::place($given, $off, false);
            }
            [$got, $message] = $this->refusal($given);
            $words = ': the ' . $at . ' option ' . $text;
            if ($code !== $got || !str_ends_with($message, $words)) {
                $failed[] = json_encode($options) . ': wanted ' . $code . ' ending ' . json_encode($words)
                    . ', got ' . $got . ': ' . $message;
            }
        }
        $this->assertSame([], $failed, implode("\n", $failed));
    }

    // Each former path an active option lists, naming each option set there now.
    private static function moved_cases(): array
    {
        $taken = [];
        foreach (self::entries() as $entry) {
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

    // A value as an option's record writes it: null, an integer, or a quoted string.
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

    private const SAMPLES = ['string' => 'prod', 'map' => ['region' => 'eu'], 'number' => 1, 'null' => null];

    // A value in the form an option had, at the path it had it.
    private static function earlier_cases(): array
    {
        $cases = [];
        foreach (self::entries() as $entry) {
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
        foreach (self::entries() as $entry) {
            if (is_string($entry['retired'] ?? null)) {
                $cases[] = [self::placed($entry['path'], true), 'option_retired', $entry['path'],
                    'is retired: ' . $entry['retired']];
            }
        }
        return $cases;
    }

    // A credential no scheme reads, at its path or at a former path only such
    // options list, the first of them in the table giving the reason.
    private static function unused_cases(): array
    {
        $listed = [];
        foreach (self::entries() as $entry) {
            if (true === ($entry['active'] ?? null)) {
                foreach ($entry['was'] ?? [] as $was) {
                    $listed[$was] = true;
                }
            }
        }
        $cases = [];
        foreach (self::entries() as $entry) {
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
        $values = array_map(fn (array $c): mixed => Runner::walk($c[0], $c[2]), $cases);
        $this->assertTrue([] !== array_filter($values, 'is_string') && in_array(null, $values, true),
            json_encode($values));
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

    // A client outside test mode has to set a required option, and one of a
    // feature's only where it turns the feature on, however it does.
    public function test_construction_a_required_option(): void
    {
        $required = array_values(array_filter(self::entries(),
            fn (array $entry): bool => true === ($entry['required'] ?? null)));
        if ([] === $required) {
            $this->markTestSkipped('this SDK requires no option');
        }
        $config = ProjectNameConfig::shared_config();
        $at = fn (string $name): string => Runner::pathOf('feature.' . $name . '.active');
        $given = function (array $on, bool $testmode = false) use ($at): array {
            $opts = Runner::asGiven(['base' => self::KEYLESS_BASE, 'auth' => self::OFF]);
            $paths = array_map($at, $on);
            foreach ($testmode ? [...$paths, ProjectNameSchema::option()['test.active']['path']] : $paths as $path) {
                Runner::place($opts, $path, true);
            }
            return $opts;
        };
        // The config as a model that turns the feature on leaves it.
        $switched = function (string $name) use ($at, $config): array {
            $inside = Runner::pathOf('feature') . '.' . $name . '.';
            $path = $at($name);
            Runner::place($config, str_starts_with($path, $inside)
                ? 'feature.' . $name . '.options.' . substr($path, strlen($inside)) : 'options.' . $path, true);
            return $config;
        };

        // A test client is refused for none, and shows which start with no value.
        $names = array_values(array_diff(array_unique(array_filter(array_column($required, 'feature'))), ['test']));
        $held = self::made($given($names, true), $config);
        $unset = array_filter($required, fn (array $entry): bool => in_array(
            Runner::walk($held, $entry['path']), [null, ''], true));
        $starts = self::made($given([], true), $config);
        $own = array_values(array_filter($names, fn (string $name): bool => true === Runner::walk($starts, $at($name))));
        $refused = $created = 0;
        $judge = function (array $options, array $on, ?array $cfg = null)
            use ($config, $unset, &$refused, &$created): void {
            $want = null;
            foreach ($unset as $entry) {
                $want ??= !isset($entry['feature']) || in_array($entry['feature'], $on, true) ? $entry : null;
            }
            [$code, $message] = $this->refusal($options, $cfg ?? $config);
            if (null === $want) {
                $this->assertSame('', $code, $message);
                $created++;
                return;
            }
            $this->assertSame('option_required', $code, $message);
            $this->assertStringEndsWith(': the ' . $want['path'] . ' option is required', $message);
            $refused++;
        };

        $judge($given([]), $own);
        foreach ($names as $name) {
            $others = array_values(array_diff($own, [$name]));
            $off = $given([]);
            Runner::place($off, $at($name), false);
            $judge($given([$name]), [...$others, $name]);
            $judge($given([]), [...$others, $name], $switched($name));
            $judge($off, $others);
            $judge($off, $others, $switched($name));
            if ($at($name) === Runner::pathOf('feature') . '.' . $name . '.active') {
                $listed = $given([]);
                Runner::place($listed, Runner::pathOf('feature'), [['name' => $name, 'active' => true]], true);
                $judge($listed, [...$others, $name]);
            }
        }
        fwrite(STDERR, 'required: refused ' . $refused . ' client(s), created ' . $created
            . " with its feature off\n");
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
        foreach (self::entries() as $entry) {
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
    // keys as deep, the first in the option table, whatever order they are given in.
    public function test_construction_refuses_the_deepest_key_first(): void
    {
        $first = [];
        foreach (self::entries() as $entry) {
            $ats = array_merge(true === ($entry['active'] ?? null) ? ($entry['was'] ?? []) : [],
                is_string($entry['retired'] ?? null) ? [$entry['path']] : []);
            foreach ($ats as $at) {
                $first[$at] ??= $entry['slot'];
            }
        }
        $cases = array_merge(self::moved_cases(), self::retired_cases());
        usort($cases, fn (array $a, array $b): int => $first[$a[2]] <=> $first[$b[2]]);
        $depth = fn (array $c): int => count(explode('.', $c[2]));
        $apart = fn (array $a, array $b): bool => explode('.', $a[2])[0] !== explode('.', $b[2])[0];
        $pair = function (bool $deeper) use ($cases, $first, $depth, $apart): array {
            foreach ($cases as $a) {
                foreach ($cases as $c) {
                    if ($first[$c[2]] > $first[$a[2]] && $apart($a, $c)
                        && ($deeper ? $depth($c) > $depth($a) : $depth($c) === $depth($a))) {
                        return [$a, $c];
                    }
                }
            }
            $this->fail('no two keys to compare: ' . implode(', ', array_map(fn (array $c): string => $c[2], $cases)));
        };
        $names = function (array $want, array $options): void {
            [$code, $message] = $this->refusal($options);
            $this->assertSame($want[1], $code, $message);
            $this->assertStringEndsWith(': the ' . $want[2] . ' option ' . $want[3], $message);
        };

        // A shallow key early in the table and a deeper one after it: the first in
        // the table alone would name the shallow one.
        [$shallow, $deep] = $pair(true);
        [$early, $late] = $pair(false);
        foreach ([[$deep, $shallow], [$early, $late]] as [$want, $other]) {
            $names($want, array_merge($want[0], $other[0]));
            $names($want, array_merge($other[0], $want[0]));
        }
        fwrite(STDERR, 'deepest: ' . $deep[2] . ' over ' . $shallow[2] . ', ' . $early[2] . ' over ' . $late[2] . "\n");
    }

    public function test_construction_test_active_puts_the_client_in_test_mode(): void
    {
        $testmode = self::placed(ProjectNameSchema::option()['test.active']['path'], true);
        $out = self::made($testmode);
        $this->assertTrue(Runner::walk($out, ProjectNameSchema::option()['test.active']['path']));
        $this->assertTrue(Runner::walk($out, Runner::pathOf('feature.test.active')),
            json_encode(Runner::walk($out, ProjectNameSchema::option()['feature']['path'])));
        $client = new ProjectNameSDK($testmode);
        $this->assertTrue(Runner::walk($client->options, Runner::pathOf('feature.test.active')));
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

    // A caller's list replaces the default whole, never merged with it by index,
    // whether the option's own default or a config's list sits beneath it.
    public function test_construction_a_list_replaces_its_default_whole(): void
    {
        $lists = array_values(array_filter(self::entries(), fn (array $e): bool => true === ($e['active'] ?? null)
            && is_array($e['default'] ?? null) && array_is_list($e['default']) && 1 < count($e['default'])));
        $this->assertNotEmpty($lists, "this SDK's table has no list of two or more defaults");
        $config = self::config();
        $listed = $config['options'];
        foreach ($lists as $entry) {
            Runner::place($listed, $entry['path'], array_reverse($entry['default']));
        }
        foreach ($lists as $entry) {
            foreach ([$config, array_merge($config, ['options' => $listed])] as $cfg) {
                $beneath = Runner::walk($cfg['options'], $entry['path']) ?? $entry['default'];
                $given = self::placed(Runner::pathOf('auth.active'), false);
                Runner::place($given, $entry['path'], [$entry['default'][0]]);
                $this->assertSame([$entry['default'][0]], Runner::walk(self::made($given, $cfg), $entry['path']),
                    $entry['path']);
                $this->assertSame($beneath, Runner::walk(self::made(self::placed(Runner::pathOf('auth.active'),
                    false), $cfg), $entry['path']), $entry['path']);
            }
        }
        fwrite(STDERR, 'lists: ' . implode(', ', array_map(fn (array $e): string => $e['path'], $lists))
            . " replaced whole\n");
    }

    // A feature that starts has the settings the model gives it, whether its
    // switch alone is given or the model starts it, and wherever this SDK sets
    // the switch.
    public function test_construction_a_feature_that_starts_has_the_models_settings(): void
    {
        $config = ProjectNameConfig::shared_config();
        $features = (array) ($config['feature'] ?? []);
        $held = 0;
        foreach ([null, ...array_keys($features)] as $on) {
            $given = Runner::asGiven(['base' => self::KEYLESS_BASE, 'auth' => self::OFF]);
            if (null !== $on) {
                Runner::place($given, Runner::pathOf('feature.' . $on . '.active'), true);
            }
            $options = Runner::filled($given);
            $out = self::made($options, $config);
            foreach ($features as $name => $own) {
                if (true !== Runner::walk($out, Runner::pathOf('feature.' . $name . '.active'))) {
                    continue;
                }
                foreach ((array) ($own['options'] ?? []) as $key => $value) {
                    $path = Runner::pathOf('feature') . '.' . $name . '.' . $key;
                    if ('active' !== $key && null === Runner::walk($options, $path)) {
                        $this->assertEquals($value, Runner::walk($out, $path), $path);
                        $held++;
                    }
                }
            }
        }
        if (0 === $held) {
            $this->expectNotToPerformAssertions();
        }
        fwrite(STDERR, 'features: a client held ' . $held . " setting(s) of the model\n");
    }

    // An empty array reads as a list, so an empty map laid over an empty one of
    // the config's has to stay a map, in either form a caller gives it.
    public function test_construction_an_empty_map_over_an_empty_map_stays_one(): void
    {
        $path = Runner::pathOf('headers');
        $config = self::config();
        Runner::place($config['options'], $path, []);
        foreach ([[], new \stdClass()] as $empty) {
            $given = self::placed(Runner::pathOf('auth.active'), false);
            Runner::place($given, $path, $empty);
            $this->assertSame([], Runner::walk(self::made($given, $config), $path));
        }
    }

    // An option's type alone says whether an empty array is a map, at any depth.
    public function test_construction_an_empty_array_is_the_map_its_type_asks_for(): void
    {
        $either = ['`$NOF`', ['min' => 1], '`$MAP`', '`$NIL`'];
        $spec = ['plain' => '`$MAP`', 'maybe' => $either, 'list' => '`$LIST`', 'names' => ['`$CHILD`', '`$STRING`'],
            'deep' => ['inner' => new \stdClass(), 'items' => ['`$CHILD`', ['when' => $either, 'tags' => '`$LIST`']]],
            'open' => ['`$CHILD`' => '`$MAP`']];
        $given = ['plain' => [], 'maybe' => [], 'list' => [], 'names' => [], 'open' => ['any' => []],
            'deep' => ['inner' => [], 'items' => [['when' => [], 'tags' => []]]]];
        $this->assertSame('{"plain":{},"maybe":{},"list":[],"names":[],"open":{"any":{}},' .
            '"deep":{"inner":{},"items":[{"when":{},"tags":[]}]}}',
            json_encode(ProjectNameHelpers::empty_maps($given, $spec)));
        $this->assertSame('{}', json_encode(ProjectNameHelpers::empty_maps([], $spec)));
    }

    // Each map an option with a default sits in: an empty one is filled, and a
    // value of another kind is refused, never replaced by the defaults. So is one
    // in place of the feature map that test mode switches the mock on in.
    public function test_construction_refuses_a_value_given_where_an_option_takes_a_map(): void
    {
        $typed = array_values(array_filter(self::entries(), fn (array $e): bool => true === ($e['active'] ?? null)
            && array_key_exists('default', $e)));
        $maps = [];
        foreach ($typed as $entry) {
            $keys = explode('.', $entry['path']);
            for ($i = 1; $i < count($keys); $i++) {
                $maps[implode('.', array_slice($keys, 0, $i))] = true;
            }
        }
        $maps = array_keys($maps);
        sort($maps);
        $this->assertNotEmpty($maps, "this SDK's table has no option with a default inside a map");

        foreach ($maps as $path) {
            $given = self::placed($path, []);
            Runner::place($given, Runner::pathOf('auth.active'), false);
            $out = self::made($given);
            foreach ($typed as $entry) {
                if (str_starts_with($entry['path'], $path . '.')) {
                    $this->assertEquals($entry['default'], Runner::walk($out, $entry['path']), $entry['path']);
                }
            }
        }

        $testmode = function (array $opts): array {
            Runner::place($opts, ProjectNameSchema::option()['test.active']['path'], true);
            return $opts;
        };
        $cases = [];
        foreach ($maps as $path) {
            foreach ([123, 'x'] as $value) {
                $cases[] = self::placed($path, $value);
            }
        }
        foreach ([ProjectNameSchema::option()['feature']['path'], Runner::pathOf('feature.test')] as $path) {
            $cases[] = $testmode(self::placed($path, 5));
        }
        foreach ($cases as $opts) {
            try {
                self::made($opts);
                $this->fail('expected an options_invalid error for ' . json_encode($opts));
            } catch (ProjectNameError $err) {
                $this->assertSame('options_invalid', $err->sdk_code, json_encode($opts) . ': ' . $err->getMessage());
            }
        }
        fwrite(STDERR, 'construction: refused ' . count($cases) . " value(s) given where a map is expected\n");
    }

    // What one request of a client of these options carried.
    private function sent(array $options): string
    {
        return (string) json_encode($this->directly($options)[1], JSON_UNESCAPED_SLASHES);
    }

    // Each scheme a set sends alone, placing a credential, reads it from the
    // options its kind binds, wherever this SDK sets them; auth off sends none.
    public function test_construction_a_credential_goes_through_its_scheme(): void
    {
        $placing = [];
        foreach (self::sets() as $set) {
            $only = $set['scheme'] ?? [];
            if (1 === count($only) && in_array($only[0]['kind'] ?? null, ['apikey', 'bearer', 'basic'], true)) {
                $placing[] = $only[0];
            }
        }
        if ([] === $placing) {
            $this->markTestSkipped('this SDK declares no scheme placing a credential that a set sends alone');
        }
        $pair = base64_encode('ZZKEY01:ZZPASS01');
        foreach ($placing as $scheme) {
            $keys = Runner::credential('ZZKEY01', 'ZZPASS01', $scheme);
            $this->assertNotEmpty($keys, json_encode($scheme));
            $wire = $this->sent('' === (string)($scheme['name'] ?? '') ? $keys
                : array_merge($keys, ['auth' => ['scheme' => $scheme['name']]]));
            $this->assertStringContainsString('basic' === $scheme['kind'] ? $pair : 'ZZKEY01', $wire);
            $off = $this->sent(array_merge($keys, ['auth' => self::OFF]));
            $this->assertStringNotContainsString('ZZKEY01', $off);
            $this->assertStringNotContainsString('ZZPASS01', $off);
            fwrite(STDERR, 'credential: ' . $scheme['kind'] . ' through '
                . implode(', ', Runner::slotIds($scheme)) . ", none with auth off\n");
        }
    }

    // The options a client of this SDK's own config makes, where the generator
    // sets each. A base of its own leaves the set to the caller and the values.
    private static function chose(array $options): array
    {
        $made = Runner::atHome(self::made(Runner::atPath(array_merge(['base' => self::KEYLESS_BASE], $options)),
            ProjectNameConfig::shared_config()));
        return is_array($made) ? $made : [];
    }

    private static function chosen(array $options): mixed
    {
        return self::chose($options)['auth']['scheme'] ?? null;
    }

    private function refusedBy(array $options, string $code, string ...$words): void
    {
        try {
            self::chose($options);
        } catch (ProjectNameError $err) {
            $this->assertSame($code, $err->sdk_code, $err->getMessage());
            foreach ($words as $word) {
                $this->assertStringContainsString($word, $err->getMessage());
            }
            return;
        }
        $this->fail('expected a ' . $code . ' error for ' . json_encode($options));
    }

    private static function carries(mixed $name): bool
    {
        return is_string($name) && array_key_exists($name, ProjectNameConfig::shared_config()['feature'] ?? []);
    }

    // A value for each option a set's schemes read, and the signer on where the
    // set signs and this SDK carries it.
    private static function keysOf(array $set): array
    {
        $keys = self::holding(array_map(fn ($id) => self::idPath((string)$id), Runner::setIds($set)), 'v1');
        foreach ($set['scheme'] ?? [] as $s) {
            if ('hmac' === ($s['kind'] ?? null) && self::carries('hmac')) {
                Runner::place($keys, Runner::pathOf('feature.hmac.active'), true);
            }
        }
        return $keys;
    }

    // The options with the secrets and station features off, where this SDK carries
    // them: a model that switches one on exempts every client from the refusal.
    private static function quietly(array $options): array
    {
        foreach (['secrets', 'station'] as $name) {
            if (self::carries($name)) {
                Runner::place($options, Runner::pathOf('feature.' . $name . '.active'), false);
            }
        }
        return $options;
    }

    // Whether a client of a set can be built outside test mode.
    private static function buildable(array $set): bool
    {
        $signs = [] !== array_filter($set['scheme'] ?? [], fn ($s) => 'hmac' === ($s['kind'] ?? null));
        return !$signs || self::carries('hmac') || [] === ($set['credential'] ?? []);
    }

    private static function names(array $set): array
    {
        return array_map(fn ($s) => $s['name'] ?? null, $set['scheme'] ?? []);
    }

    // A request the server refuses as unauthorized, for a client of these
    // options: the client, what it sent, and the message. Its operation declares
    // the scheme's name as an argument, which the call's match gives or not, or
    // that of the entity whose binary handle makes the call.
    private function answer401(array $options, ?array $scheme = null, array $match = [], ?array $held = null): array
    {
        $wire = null;
        $fetcher = function ($ctx, $fullurl, $fetchdef) use (&$wire) {
            $wire = self::wire($fullurl, $fetchdef);
            return [['status' => 401, 'statusText' => 'Unauthorized',
                'headers' => ['content-type' => 'application/json'],
                'json' => function () { return []; }, 'body' => '{}'], null];
        };
        $client = new ProjectNameSDK(Runner::atPath(array_merge(
            ['base' => self::KEYLESS_BASE, 'utility' => ['fetcher' => $fetcher]], $options)));
        $utility = $client->get_utility();
        $args = ['params' => []];
        if (null !== $scheme) {
            [$where, $name] = [self::whereOf($scheme), self::nameOf($scheme)];
            $args[$where] = [['name' => $name, 'orig' => $name, 'kind' => $where]];
        }
        $point = ['parts' => [], 'args' => $args, 'params' => [], 'alias' => [], 'transform' => []];
        $through = null === $held ? [] :
            ['match' => $held, 'ctrl' => ['transfer' => ['slot' => '', 'direction' => 'write']]];
        $ctx = ($utility->make_context)(['opname' => 'list', 'point' => $point, 'reqmatch' => $match] + $through,
            $client->get_root_ctx());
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
        return [$client, $wire, $err->msg];
    }

    // A set is named by its schemes' declared names joined by +, in any order;
    // a set of one scheme by that name, or by a kind no other scheme has. A
    // name no set sends alone, an unknown name and a shared kind are refused,
    // listing the sets.
    public function test_construction_auth_scheme_names_a_set(): void
    {
        $named = array_values(array_filter(self::sets(), fn ($s) => '' !== ($s['name'] ?? '') && self::buildable($s)));
        if ([] === $named) {
            $this->markTestSkipped('this SDK declares no named set');
        }
        $byname = [];
        foreach (self::sets() as $set) {
            foreach ($set['scheme'] ?? [] as $s) {
                $byname[$s['name']] = $byname[$s['name']] ?? $s;
            }
        }
        $schemes = array_values($byname);
        $kinds = array_map(fn ($s) => $s['kind'] ?? null, $schemes);
        $isname = fn ($k) => [] !== array_filter($schemes, fn ($s) => $k === ($s['name'] ?? null));
        $count = fn ($k) => count(array_filter($kinds, fn ($x) => $k === $x));
        $bykind = 0;
        foreach ($named as $set) {
            $names = self::names($set);
            foreach ([$set['name'], implode('+', array_reverse($names))] as $name) {
                $this->assertSame($set['name'],
                    self::chosen(array_merge(self::keysOf($set), ['auth' => ['scheme' => $name]])), $name);
            }
            $kind = $set['scheme'][0]['kind'] ?? null;
            if (1 === count($names) && 1 === $count($kind) && !$isname($kind)) {
                $this->assertSame($set['name'],
                    self::chosen(array_merge(self::keysOf($set), ['auth' => ['scheme' => $kind]])), (string)$kind);
                $bykind++;
            }
        }
        $this->refusedBy(['auth' => ['scheme' => 'zznoset']], 'scheme_unknown', "'zznoset'",
            implode(', ', array_map(fn ($s) => $s['name'], self::sets())));
        $alone = [];
        foreach (self::sets() as $set) {
            if (1 === count($set['scheme'] ?? [])) {
                $alone[] = $set['scheme'][0]['name'];
            }
        }
        $inner = null;
        foreach ($schemes as $s) {
            if (null === $inner && !in_array($s['name'], $alone, true)) {
                $inner = $s;
            }
        }
        if (null !== $inner) {
            $holder = null;
            foreach (self::sets() as $set) {
                if (null === $holder && in_array($inner['name'], self::names($set), true)) {
                    $holder = $set;
                }
            }
            $this->refusedBy(['auth' => ['scheme' => $inner['name']]], 'scheme_unknown',
                "'" . $inner['name'] . "'", $holder['name']);
        }
        $shared = null;
        foreach ($kinds as $k) {
            if (null === $shared && 1 < $count($k) && !$isname($k)) {
                $shared = $k;
            }
        }
        if (null !== $shared) {
            $this->refusedBy(['auth' => ['scheme' => $shared]], 'scheme_ambiguous', "'" . $shared . "'");
        }
        fwrite(STDERR, 'sets: named ' . count($named) . ' set(s), ' . $bykind . ' by kind, refused '
            . (1 + (null === $inner ? 0 : 1) + (null === $shared ? 0 : 1)) . " name(s)\n");
    }

    // With none named, the server in use names the set; else the first set
    // whose every option has a value; else the first, sent with what it has.
    public function test_construction_with_no_set_named_the_first_whose_every_option_has_a_value(): void
    {
        $usable = array_values(array_filter(self::sets(), fn ($s) => self::buildable($s)));
        if (count(self::sets()) < 2 || count($usable) < 2) {
            $this->markTestSkipped('this SDK declares one set');
        }
        $met = 0;
        foreach ($usable as $set) {
            $given = Runner::setIds($set);
            $expected = null;
            foreach (self::sets() as $s) {
                if (null === $expected && [] === array_diff(Runner::setIds($s), $given)) {
                    $expected = $s;
                }
            }
            $this->assertSame($expected['name'], self::chosen(self::keysOf($set)), (string)$set['name']);
            if ($expected === $set) {
                $met++;
            }
        }
        $this->assertSame(self::firstSet()['name'], self::chosen(['test' => ['active' => true]]));
        $byserver = 0;
        foreach (ProjectNameConfig::shared_config()['servers'] ?? [] as $server) {
            if (!isset($server['set'])) {
                continue;
            }
            $set = null;
            foreach (self::sets() as $s) {
                if (null === $set && $server['set'] === $s['name']) {
                    $set = $s;
                }
            }
            if (null === $set || !self::buildable($set)) {
                continue;
            }
            $this->assertSame($set['name'],
                self::chosen(array_merge(self::keysOf($set), ['server' => ['name' => $server['name']]])));
            $byserver++;
        }
        fwrite(STDERR, 'sets: chose ' . $met . ' of ' . count($usable) . ' set(s) by their values, '
            . $byserver . " by the server\n");
    }

    // Where the project requires its credential, a client no set of which it
    // can send is refused, naming every set that needs one, sets by or and
    // options by and; a set the caller names is refused without its own
    // options, by path.
    public function test_construction_refuses_a_client_that_can_send_no_set_naming_each(): void
    {
        $required = array_values(array_filter(self::sets(), fn ($s) => [] !== ($s['credential'] ?? [])));
        if ([] === $required || [] === (self::firstSet()['credential'] ?? [])) {
            $this->markTestSkipped("this SDK's project requires no credential of its first set");
        }
        $paths = fn (array $set): array => array_map(fn ($id) => self::idPath((string)$id), $set['credential']);
        $words = 1 < count($required)
            ? 'set ' . implode(', or ', array_map(fn ($s) => implode(' and ',
                array_map(fn ($p) => '`' . $p . '`', $paths($s))), $required))
            : 'set the ' . implode(' and ', $paths(self::firstSet())) . ' option';
        $this->refusedBy(self::quietly([]), 'auth_required', $words, 'set ' . Runner::pathOf('auth.active') . ' to false');
        $named = 0;
        foreach ($required as $set) {
            if ('' === ($set['name'] ?? '') || !self::buildable($set)) {
                continue;
            }
            $this->refusedBy(array_merge(self::quietly([]), ['auth' => ['scheme' => $set['name']]]), 'auth_required',
                'set the ' . implode(' and ', $paths($set)) . ' option');
            self::chose(array_merge(self::quietly(self::keysOf($set)), ['auth' => ['scheme' => $set['name']]]));
            $named++;
        }
        fwrite(STDERR, 'sets: refused naming ' . count($required) . ' set(s), and ' . $named
            . " named set(s) without their own options\n");
    }

    // auth.name and auth.prefix place the credential of a set of one scheme; a
    // set of several places each where the API declares it, and refuses either.
    public function test_construction_a_set_of_several_schemes_takes_no_auth_name_or_auth_prefix(): void
    {
        $several = array_values(array_filter(self::sets(),
            fn ($s) => 1 < count($s['scheme'] ?? []) && self::buildable($s)));
        if ([] === $several) {
            $this->markTestSkipped('every set of this SDK holds one scheme');
        }
        foreach ($several as $set) {
            foreach (['name', 'prefix'] as $key) {
                $this->refusedBy(array_merge(self::keysOf($set), ['auth' => ['scheme' => $set['name'], $key => 'zz']]),
                    'set_placement', "'" . $set['name'] . "'", Runner::pathOf('auth.' . $key));
            }
        }
        fwrite(STDERR, 'sets: refused auth.name and auth.prefix for ' . count($several)
            . " set(s) of several schemes\n");
    }

    // What one request carries under a scheme, where that scheme places it.
    private static function carried(array $wire, array $scheme): ?string
    {
        [$where, $name] = [self::whereOf($scheme), self::nameOf($scheme)];
        $found = [];
        if ('query' === $where) {
            $query = (string)parse_url((string)($wire['url'] ?? ''), PHP_URL_QUERY);
            foreach ('' === $query ? [] : explode('&', $query) as $pair) {
                [$key, $val] = array_pad(explode('=', $pair, 2), 2, '');
                if ($name === rawurldecode($key)) {
                    $found[] = rawurldecode($val);
                }
            }
        } elseif ('cookie' === $where) {
            foreach (explode(';', (string)($wire['headers']['cookie'] ?? '')) as $piece) {
                [$key, $val] = array_pad(explode('=', trim($piece), 2), 2, '');
                if ($name === $key) {
                    $found[] = $val;
                }
            }
        } elseif (isset($wire['headers'][strtolower($name)])) {
            $found[] = (string)$wire['headers'][strtolower($name)];
        }
        return [] === $found ? null : implode(', ', $found);
    }

    private static function formed(array $scheme, string $value): string
    {
        $prefix = 'header' === ($scheme['auth']['in'] ?? 'header') && is_string($scheme['auth']['prefix'] ?? null)
            ? $scheme['auth']['prefix'] : '';
        return '' === $prefix ? $value : $prefix . ' ' . $value;
    }

    // Whether both schemes send under one name in one place.
    private static function alike(array $one, array $two): bool
    {
        $at = fn (array $s): string => self::whereOf($s) . ':'
            . ('header' === self::whereOf($s) ? strtolower(self::nameOf($s)) : self::nameOf($s));
        return $at($one) === $at($two);
    }

    // The schemes of a set whose credential goes out: of those alike, the last.
    private static function sending(array $set): array
    {
        return array_filter($set['scheme'], fn (array $x, int $i): bool =>
            [] === array_filter(array_slice($set['scheme'], $i + 1), fn (array $y): bool => self::alike($x, $y)),
            ARRAY_FILTER_USE_BOTH);
    }

    // The schemes of a set that no other scheme of it is alike to.
    private static function unshared(array $set): array
    {
        return array_filter($set['scheme'], fn (array $x): bool =>
            [] === array_filter($set['scheme'], fn (array $y): bool => $x !== $y && self::alike($x, $y)));
    }

    // With no feature placing it, each scheme of a set of several sends its own
    // options where the API declares it, whether the set is named or chosen by
    // its values. Of schemes that share a place the last one's credential is there.
    public function test_construction_a_set_of_several_schemes_places_each_credential_where_its_scheme_declares_it(): void
    {
        $several = array_values(array_filter(self::sets(), fn ($s) => 1 < count($s['scheme'] ?? [])
            && [] === array_diff(array_column($s['scheme'], 'kind'), ['apikey', 'bearer', 'basic'])));
        if ([] === $several) {
            $this->markTestSkipped('this SDK declares no set of several schemes that each place a credential');
        }
        $count = 0;
        foreach ($several as $set) {
            $own = array_map(fn ($i) => ['ZZSET' . $i . 'A', 'ZZSET' . $i . 'B'], array_keys($set['scheme']));
            $keys = [];
            foreach ($set['scheme'] as $i => $scheme) {
                $keys = array_merge($keys,
                    Runner::credential($own[$i][0], 'basic' === $scheme['kind'] ? $own[$i][1] : null, $scheme));
            }
            $ways = [array_merge($keys, ['auth' => ['scheme' => $set['name']]])];
            if ($set['name'] === self::chosen($keys)) {
                $ways[] = $keys;
            }
            foreach ($ways as $options) {
                $wire = json_decode($this->sent(self::quietly($options)), true);
                foreach (self::sending($set) as $i => $scheme) {
                    $value = 'basic' === $scheme['kind']
                        ? base64_encode($own[$i][0] . ':' . $own[$i][1]) : $own[$i][0];
                    $this->assertSame(self::formed($scheme, $value), self::carried($wire, $scheme),
                        $set['name'] . ': ' . $scheme['name'] . ': ' . json_encode($wire, JSON_UNESCAPED_SLASHES));
                    $count++;
                }
            }
        }
        fwrite(STDERR, 'sets: placed ' . $count . ' credential(s) of ' . count($several)
            . " set(s) of several schemes, each where its scheme declares it\n");
    }

    // A client of these options, and what its one direct call sent.
    private function directly(array $options, array $args = []): array
    {
        $seen = [];
        $fetcher = function ($ctx, $fullurl, $fetchdef) use (&$seen) {
            $seen[] = self::wire($fullurl, $fetchdef);
            return [['status' => 200, 'statusText' => 'OK', 'headers' => [],
                'json' => function () { return []; }, 'body' => '{}'], null];
        };
        $client = new ProjectNameSDK(Runner::atPath(array_merge($options,
            ['base' => self::KEYLESS_BASE, 'utility' => ['fetcher' => $fetcher]])));
        $res = $client->direct(array_merge(['path' => '/probe', 'method' => 'GET'], $args));
        $this->assertTrue(true === ($res['ok'] ?? null), 'the request failed: '
            . (($res['err'] ?? null) instanceof \Throwable ? $res['err']->getMessage() : ''));
        $this->assertCount(1, $seen, 'one request');
        return [$client, $seen[0]];
    }

    // The schemes of a set that place a credential, where a signer signs.
    private static function placers(?array $set): array
    {
        return array_values(array_filter($set['scheme'] ?? [], fn (array $s): bool => 'hmac' !== ($s['kind'] ?? null)));
    }

    // Whether a value that went out as a credential is one the cleaned copies mask.
    private static function registered(ProjectNameSDK $client, string $value): bool
    {
        $cleaned = ($client->get_utility()->clean)($client->get_root_ctx(), ['probe' => $value]);
        return !str_contains((string)json_encode($cleaned), $value);
    }

    // A key for the first set, which may need no option.
    private static function firstKeys(string $value): array
    {
        return [] === self::firstNeeds() ? Runner::credential($value) : self::holding(self::firstNeeds(), $value);
    }

    // auth.name moves the credential of a set of one scheme. What the caller sets
    // under either name goes out where the client places none, and is a value to
    // clean; both names give way to a credential the client places.
    public function test_construction_what_a_caller_sets_under_a_renamed_credential(): void
    {
        $declared = self::placers(self::firstSet());
        if (1 !== count($declared) || 1 !== count(self::firstSet()['scheme']) || self::keyed()) {
            $this->markTestSkipped('the first set of this SDK places no one credential a client could rename');
        }
        $this->skipResolved();
        $renamed = 'X-App-Id';
        $without = [['auth' => ['name' => $renamed, 'active' => false]]];
        if ([] === self::firstRequired()) {
            $without[] = ['auth' => ['name' => $renamed]];
        }
        $where = self::whereOf($declared[0]);
        $moved = self::schemeAt($where, $renamed);
        $sent = $replaced = 0;
        foreach ([$declared[0], $moved] as $scheme) {
            foreach (self::ways($scheme, 'RENAMED01') as $way) {
                foreach ($without as $options) {
                    [$client, $wire] = $this->answer401(array_merge($options, $way), $scheme);
                    $this->assertSame('RENAMED01', self::carried($wire, $scheme), json_encode([$way, $options, $wire]));
                    $this->assertTrue(self::registered($client, 'RENAMED01'), json_encode($way) . ' went out unregistered');
                    $sent++;
                }
                [, $wire] = $this->answer401(array_merge(self::firstKeys('KEYED01'),
                    ['auth' => ['name' => $renamed]], $way), $scheme);
                $this->assertStringNotContainsString('RENAMED01', json_encode($wire),
                    json_encode($way) . ' went out beside the credential');
                $this->assertNotNull(self::carried($wire, $moved), json_encode($wire));
                $this->assertStringNotContainsString(', ', self::carried($wire, $moved), json_encode($wire));
                $replaced++;
            }
        }
        fwrite(STDERR, "renamed: the caller's " . $where . ' went out ' . $sent . ' time(s) and gave way ' . $replaced
            . " time(s)\n");
    }

    // A client's header replaces the default of the same name, so one goes out.
    public function test_construction_a_clients_header_replaces_a_default_whatever_its_case(): void
    {
        $names = array_keys((array)(self::configured()['headers'] ?? []));
        if ([] === $names) {
            $this->markTestSkipped('this SDK sends no header by default');
        }
        foreach ($names as $name) {
            foreach (self::spellings((string)$name) as $own) {
                [, $wire] = $this->directly(['auth' => self::OFF, 'headers' => [$own => 'CLIENT01']]);
                $this->assertSame('CLIENT01', $wire['headers'][strtolower($own)] ?? null, json_encode($wire));
            }
        }
    }

    // What a call passes under a name, itself or as its operation's argument, goes
    // out in place of the client's and of the credential, and the call is not
    // changed. A query argument gives way to the credential, and is then no secret.
    public function test_construction_what_a_call_passes_replaces_the_clients_whatever_a_headers_case(): void
    {
        $cases = [[self::schemeAt('header', 'x-probe-a'), ['auth' => self::OFF]]];
        foreach (array_slice(self::placers(self::firstSet()), 0, 1) as $first) {
            $cases[] = [$first, ['auth' => self::OFF]];
            if (1 === count(self::firstSet()['scheme'])) {
                $cases[] = [$first, self::firstKeys('KEYED01')];
            }
        }
        $sent = 0;
        foreach ($cases as $i => [$scheme, $options]) {
            $name = self::nameOf($scheme);
            $clients = self::ways($scheme, 'CLIENT01');
            $calls = 'query' !== self::whereOf($scheme) ? array_reverse(self::ways($scheme, 'CALL01'))
                : [['query' => [$name => 'CALL01']], ['path' => '/probe?' . $name . '=CALL01']];
            foreach ($calls as $j => $call) {
                $given = array_merge($options, $clients[$j % count($clients)]);
                $which = json_encode([$call, $given]);
                [$client, $wire] = $this->directly($given, $call);
                $this->assertSame('CALL01', self::carried($wire, $scheme), $which . json_encode($wire));
                $this->assertTrue(0 === $i || self::registered($client, 'CALL01'), $which . ' went out unregistered');
                [$client, $wire] = $this->answer401($given, $scheme, [$name => 'CALL01']);
                $yields = 'query' === self::whereOf($scheme) && 2 === $i;
                $this->assertSame($yields ? 'KEYED01' : 'CALL01', self::carried($wire, $scheme),
                    'an argument: ' . $which . json_encode($wire));
                $this->assertFalse($yields && self::registered($client, 'CALL01'), 'what gave way was registered');
                // Through a binary handle, what the entity's match holds is the call's own.
                [, $wire] = $this->answer401($given, $scheme, [], [$name => 'HELD01']);
                $this->assertSame($yields ? 'KEYED01' : 'HELD01', self::carried($wire, $scheme),
                    'a handle: ' . $which . json_encode($wire));
                $sent += $yields ? 1 : 2;
            }
        }
        fwrite(STDERR, 'call: what a call passed went out ' . $sent . " time(s)\n");
    }

    // In a set of several, what the caller sets stands in for the one scheme it names
    // and goes out beside the credentials of the others. Under the first set's
    // name it gives way to another set, and goes out where that one sends nothing.
    public function test_construction_what_a_caller_sets_beside_a_set(): void
    {
        $raw = array_filter(self::sets(), fn ($s) => [] === ($s['credential'] ?? [])
            && [] === array_diff(array_column($s['scheme'] ?? [], 'kind'), ['apikey', 'bearer', 'basic']));
        $several = array_filter($raw, fn ($s) => 1 < count($s['scheme']) && [] !== self::unshared($s));
        $first = self::placers(self::firstSet());
        $named = fn (array $x): bool => [] !== array_filter($first, fn ($one) => self::alike($one, $x));
        $others = [] === $first ? [] : array_filter($raw,
            fn ($s) => $s !== self::firstSet() && [] === array_filter($s['scheme'], $named));
        if ([] === $several && [] === $others) {
            $this->markTestSkipped('no set of this SDK leaves a name for the caller to set');
        }
        $this->skipResolved();
        $send = function (array $set, array $way, array $keys, array $scheme): array {
            [, $wire, $said] = $this->answer401(array_merge($keys, ['auth' => ['scheme' => $set['name']]], $way), $scheme);
            return [$wire, $said, $set['name'] . ': ' . json_encode([$way, $wire])];
        };
        $beside = $dropped = $kept = 0;
        foreach ($several as $set) {
            foreach (self::unshared($set) as $scheme) {
                $rest = array_filter($set['scheme'], fn ($x) => $x !== $scheme);
                $keys = array_merge(...array_map(fn ($x) => Runner::credential('SETKEY01', null, $x), array_values($rest)));
                foreach (self::ways($scheme, 'CALLER01') as $way) {
                    [$wire, $said, $which] = $send($set, $way, $keys, $scheme);
                    $this->assertSame('CALLER01', self::carried($wire, $scheme), $which);
                    foreach ($rest as $other) {
                        $this->assertNotNull(self::carried($wire, $other), $which);
                        $this->assertStringNotContainsString(', ', self::carried($wire, $other), $which);
                    }
                    $this->assertSame('request: 401: Unauthorized', $said, $which);
                    $beside++;
                }
            }
        }
        foreach ($others as $set) {
            foreach ($first as $scheme) {
                foreach (self::ways($scheme, 'CALLER01') as $way) {
                    [$wire, , $which] = $send($set, $way, self::keysOf($set), $scheme);
                    $this->assertNull(self::carried($wire, $scheme), $which);
                    $dropped++;
                    [$wire, , $which] = $send($set, $way, [], $scheme);
                    $this->assertSame('CALLER01', self::carried($wire, $scheme), $which);
                    $kept++;
                }
            }
        }
        fwrite(STDERR, "sets: the caller's credential went out beside " . $beside . ' credential(s), gave way to '
            . $dropped . ' other set(s), and went out for ' . $kept . " that sent none\n");
    }

    // A set whose scheme needs a feature that is off, the signer or the secrets
    // feature that refreshes a token the caller does not hold, constructs where the
    // project does not require its credential, and an unauthorized answer names it.
    // What the caller sets under the scheme's name goes out in its place.
    public function test_construction_a_401_names_the_feature_a_set_needs_that_is_off(): void
    {
        $needing = array_values(array_filter(self::sets(), fn ($s) => '' !== ($s['name'] ?? '')
            && [] !== array_filter($s['scheme'] ?? [], fn ($x) => isset($x['feature']))));
        if ([] === $needing) {
            $this->markTestSkipped('no set of this SDK needs a feature');
        }
        $named = 0;
        $refused = 0;
        $stood = 0;
        foreach ($needing as $set) {
            $signs = [] !== array_filter($set['scheme'], fn ($x) => 'hmac' === ($x['kind'] ?? null));
            $options = $signs
                ? self::holding(array_map(fn ($id) => self::idPath((string)$id), Runner::setIds($set)), 'v1') : [];
            foreach ($set['scheme'] as $scheme) {
                if (self::carries($scheme['feature'] ?? null)) {
                    Runner::place($options, Runner::pathOf('feature.' . $scheme['feature'] . '.active'), false);
                }
            }
            $options['auth'] = ['scheme' => $set['name']];
            if ([] !== ($set['credential'] ?? [])) {
                $this->refusedBy($options, $signs ? 'hmac_inactive' : 'auth_required');
                $refused++;
                continue;
            }
            [, , $said] = $this->answer401($options);
            foreach ($set['scheme'] as $scheme) {
                if (isset($scheme['feature'])) {
                    $this->assertStringContainsString('the ' . $scheme['feature'] . ' feature is not active', $said);
                }
            }
            $named++;
            $one = $set['scheme'][0];
            $header = (string)($one['hmac']['header'] ?? '');
            $scheme = $signs ? self::schemeAt('header', $header) : $one;
            $lone = 1 === count($set['scheme']) && (!$signs || '' !== $header);
            foreach ($lone ? self::ways($scheme, 'CALLER01') : [] as $way) {
                [, $wire, $said] = $this->answer401(array_merge($options, $way), $scheme);
                $this->assertSame('request: 401: Unauthorized', $said, json_encode($way));
                $this->assertSame('CALLER01', self::carried($wire, $scheme), json_encode([$way, $wire]));
                $stood++;
            }
        }
        fwrite(STDERR, 'features: ' . $named . ' set(s) constructed with a feature off and a 401 named it, '
            . $refused . " refused, the caller's credential sent for one on " . $stood . " request(s)\n");
    }
}
