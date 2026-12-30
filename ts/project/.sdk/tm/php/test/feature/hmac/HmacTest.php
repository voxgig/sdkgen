<?php
declare(strict_types=1);

// Behavioural tests for the hmac feature: each request the transport sends is
// signed as the API's scheme describes, afresh on every attempt.

require_once __DIR__ . '/../../../projectname_sdk.php';
require_once __DIR__ . '/../../Runner.php';

use PHPUnit\Framework\TestCase;

// Placeholder-prefixed: a generated PHP SDK has one class namespace.
class ProjectNameHmacTest extends TestCase
{
    // The vendor's published example request, and the same request as a POST.
    private const VENDOR = [
        'id' => 'api_0c169931aa624727a6d7202ab1e9d320',
        'secret' => '6bf6b48e1794489598bbef89aab69948',
        'nonce' => '42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67',
        'now' => 1664932648,
        'base' => 'https://api.payconex.net',
        'path' => '/api/v4/accounts/220614966801/webhooks/wbh_5249941f13564471b3be9f96a6d532c1',
        'header' => 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", '
            . 'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", '
            . 'timestamp="1664932648", '
            . 'response="9c478d98a80468e42c7acdcd070b7a531042725b28752e631d25118099f9460a"',
    ];

    private const POSTED = [
        'body' => '{"url":"https://example.test/hook","events":["payment.created"]}',
        'header' => 'Hmac id="api_0c169931aa624727a6d7202ab1e9d320", '
            . 'nonce="42bb8a1624ce4273adf2f81a3af564386b91512a71f74cf6b2766edaa0d70e67", '
            . 'timestamp="1664932648", '
            . 'response="71defdfbb5d3835c147534dd8f8d35cf17980f63d51984e73254b7641d227882"',
    ];

    // The vendor's format as the generator compiles it.
    private const VENDOR_FORMAT = [
        'header' => 'authorization',
        'value' => ['Hmac id="', 'id', '", nonce="', 'nonce', '", timestamp="', 'timestamp',
            '", response="', 'signature', '"'],
        'sign' => ['', 'method', ' ', 'path', "\n", 'nonce', "\n", 'timestamp', "\n\n", 'bodyhash', ''],
        'digest' => 'sha256', 'decode' => 'utf8', 'output' => 'hex',
        'body' => ['digest' => 'sha256', 'output' => 'hex'],
        'nonce' => ['bytes' => 32, 'output' => 'hex'],
        'time' => 'unix', 'path' => 'path',
    ];

    private const RFC4231_2 = [
        'key' => 'Jefe',
        'data' => 'what do ya want for nothing?',
        'sha256' => '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843',
        'sha512' => '164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a99'
            . '4a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737',
    ];

    private static function scheme(): ?array
    {
        foreach (ProjectNameConfig::shared_config()['schemes'] ?? [] as $s) {
            if ('hmac' === ($s['kind'] ?? null)) {
                return $s;
            }
        }
        return null;
    }

    // Whether the project requires the credential of the set the scheme is sent alone in.
    private static function required(): bool
    {
        foreach (ProjectNameConfig::shared_config()['sets'] ?? [] as $set) {
            if (1 === count($set['scheme'] ?? [])
                && (self::scheme()['name'] ?? null) === ($set['scheme'][0]['name'] ?? null)) {
                return [] !== ($set['credential'] ?? []);
            }
        }
        return false;
    }

    private static function noScheme(): ?string
    {
        return null === self::scheme() ? "this SDK's API declares no hmac scheme" : null;
    }

    private static function noVendor(): ?string
    {
        return self::noScheme() ?? (self::scheme()['hmac'] == self::VENDOR_FORMAT ? null
            : "this SDK's hmac scheme does not sign as the vendor example does");
    }

    private static function hashes(): bool
    {
        $scheme = self::scheme();
        return null !== $scheme
            && in_array('bodyhash', array_merge($scheme['hmac']['sign'], $scheme['hmac']['value']), true);
    }

    private static function without(string ...$names): ?string
    {
        $features = ProjectNameConfig::shared_config()['feature'] ?? [];
        foreach ($names as $n) {
            if (!array_key_exists($n, $features)) {
                return "this SDK was generated without the $n feature";
            }
        }
        return null;
    }

    private function skipUnless(?string $reason): void
    {
        if (null !== $reason) {
            $this->markTestSkipped($reason);
        }
    }

    /**
     * A client of the hmac scheme, in test mode unless told otherwise, whose
     * transport records what it is sent and answers with the statuses given.
     */
    private static function client(?array $feature = null, ?array $statuses = null, ?array $seam = null,
        bool $test = true, ?string $id = null, ?string $secret = null): array
    {
        $sent = new \ArrayObject();
        $statuses = $statuses ?? [200];
        $fetch = function (string $url, array $fetchdef) use ($sent, $statuses): array {
            $sent[] = ['url' => $url, 'method' => $fetchdef['method'] ?? null,
                'headers' => $fetchdef['headers'] ?? [], 'body' => $fetchdef['body'] ?? null];
            $status = $statuses[min(count($sent), count($statuses)) - 1];
            return [['status' => $status, 'statusText' => '',
                'headers' => ['content-type' => 'application/json'],
                'json' => fn () => ['id' => 'i1'], 'body' => '{"id":"i1"}'], null];
        };

        $system = array_merge(['fetch' => $fetch],
            $seam ?? ['now' => self::VENDOR['now'], 'nonce' => self::VENDOR['nonce']]);
        $sdk = new ProjectNameSDK(Runner::atPath([
            'test' => ['active' => $test],
            'base' => self::VENDOR['base'], 'path' => ['prefix' => '', 'suffix' => ''],
            'auth' => ['scheme' => self::scheme()['name'] ?? null],
            'system' => $system,
            'feature' => self::unmocked($feature ?? ['hmac' => ['active' => true]]),
        ] + Runner::credential($id ?? self::VENDOR['id'], $secret ?? self::VENDOR['secret'], self::scheme())));
        return [$sdk, $sent];
    }

    // Test mode answers from the mock unless the test feature is switched
    // off, as these clients' own transport must answer.
    private static function unmocked(array $feature): array
    {
        if (!array_key_exists('test', ProjectNameConfig::shared_config()['feature'] ?? [])) {
            return $feature;
        }
        if ([] !== $feature && array_is_list($feature)) {
            return array_merge($feature, [['name' => 'test', 'active' => false]]);
        }
        return ['test' => ['active' => false]] + $feature;
    }

    // The client signing with the format given in place of its API's.
    private static function signingAs(ProjectNameSDK $sdk, array $format): ProjectNameSDK
    {
        foreach ($sdk->features as $f) {
            if ('hmac' === $f->name) {
                (fn () => $this->format = $format)->call($f);
            }
        }
        return $sdk;
    }

    private static function signedParts(array $req): array
    {
        preg_match('/nonce="([^"]*)", timestamp="([^"]*)", response="([^"]*)"/',
            $req['headers']['authorization'], $m);
        return array_slice($m, 1);
    }

    // What hash_hmac signs for a request the transport received, in the vendor's format.
    private function verify(array $req, string $secret = self::VENDOR['secret']): string
    {
        [$nonce, $timestamp, $response] = self::signedParts($req);
        $bodyhash = hash('sha256', (string)($req['body'] ?? ''));
        $signed = $req['method'] . ' ' . parse_url($req['url'], PHP_URL_PATH) . "\n" . $nonce . "\n" .
            $timestamp . "\n\n" . $bodyhash;
        $this->assertSame(hash_hmac('sha256', $signed, $secret), $response);
        return $nonce;
    }

    /**
     * Local servers, in one child process since PHP serves nothing while it
     * waits: $listeners of them, answering $requests requests between them.
     * A URL among the redirects $route returns for their base URLs answers
     * 307 to its location (by default /first to /second), anything else 200.
     * $run is handed the base URLs and returns once its requests are made;
     * each request seen is returned, in the order the servers saw them.
     */
    private function serving(int $requests, callable $run, int $listeners = 1, ?callable $route = null): array
    {
        if (!function_exists('proc_open')) {
            $this->fail('the server runs in a child process, and proc_open is unavailable');
        }
        $server = <<<'SERVER'
            $srvs = [];
            for ($i = 0; $i < (int)$argv[2]; $i++) {
                $srvs[] = stream_socket_server('tcp://127.0.0.1:0');
            }
            $base = fn ($srv) => 'http://127.0.0.1:' . explode(':', stream_socket_get_name($srv, false))[1];
            fwrite(STDOUT, implode(' ', array_map($base, $srvs)) . "\n");
            fflush(STDOUT);
            $redirects = json_decode((string)fgets(STDIN), true);
            for ($i = 0; $i < (int)$argv[1]; $i++) {
                $ready = $srvs;
                $write = $except = null;
                if (!@stream_select($ready, $write, $except, 20)) {
                    break;
                }
                $srv = reset($ready);
                if (!($sock = @stream_socket_accept($srv, 20))) {
                    break;
                }
                [$method, $path] = explode(' ', (string)fgets($sock));
                $url = $base($srv) . $path;
                $headers = [];
                while (!in_array($line = fgets($sock), ["\r\n", "\n", false], true)) {
                    [$name, $value] = explode(':', rtrim($line, "\r\n"), 2);
                    $headers[strtolower($name)] = trim($value);
                }
                $length = (int)($headers['content-length'] ?? 0);
                $body = 0 < $length ? fread($sock, $length) : '';
                fwrite(STDOUT, json_encode(['method' => $method, 'path' => $path, 'url' => $url,
                    'headers' => $headers, 'body' => $body]) . "\n");
                fwrite($sock, isset($redirects[$url])
                    ? "HTTP/1.1 307 X\r\nLocation: {$redirects[$url]}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    : "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\n"
                        . "Connection: close\r\n\r\n{\"id\":\"i1\"}");
                fclose($sock);
            }
            SERVER;
        $proc = proc_open([PHP_BINARY, '-r', $server, (string)$requests, (string)$listeners],
            [0 => ['pipe', 'r'], 1 => ['pipe', 'w']], $pipes);
        try {
            $bases = explode(' ', trim((string)fgets($pipes[1])));
            $route ??= fn (string $base): array => [$base . '/first' => '/second'];
            fwrite($pipes[0], json_encode($route(...$bases)) . "\n");
            fflush($pipes[0]);
            $run(...$bases);
            $seen = [];
            for ($i = 0; $i < $requests && false !== ($line = fgets($pipes[1])); $i++) {
                $seen[] = json_decode($line, true);
            }
            return $seen;
        } finally {
            proc_terminate($proc);
            proc_close($proc);
        }
    }

    private static function liveClient(string $base): ProjectNameSDK
    {
        return new ProjectNameSDK(Runner::atPath([
            'test' => ['active' => false],
            'base' => $base, 'path' => ['prefix' => '', 'suffix' => ''],
            'auth' => ['scheme' => self::scheme()['name']],
            'feature' => ['hmac' => ['active' => true]],
        ] + Runner::credential(self::VENDOR['id'], self::VENDOR['secret'], self::scheme())));
    }

    private const OPS = ['create', 'list', 'load', 'patch', 'remove', 'update'];

    /**
     * The first operation, of those named, that completes against a plain
     * 200: with no arguments, else with every path parameter its points declare.
     * Where none does, an error not the SDK's own, or nothing tried, fails the
     * search.
     */
    private static function usableOp(array $only = self::OPS): ?\Closure
    {
        $failures = [];
        [$probe] = self::client([]);
        $entities = ProjectNameConfig::shared_config()['entity'] ?? [];
        $methods = get_class_methods($probe);
        sort($methods);
        foreach ($methods as $attr) {
            if (!ctype_upper($attr[0])) {
                continue;
            }
            try {
                $inst = $probe->$attr();
            } catch (\Throwable $e) {
                continue;
            }
            $name = is_object($inst) && method_exists($inst, 'get_name') ? $inst->get_name() : null;
            $opdefs = $entities[$name]['op'] ?? [];
            foreach ($only as $op) {
                if (!isset($opdefs[$op])) {
                    continue;
                }
                $filled = [];
                foreach ($opdefs[$op]['points'] ?? [] as $point) {
                    foreach ($point['args']['params'] ?? [] as $p) {
                        if (is_string($p['name'] ?? null)) {
                            $filled[$p['name']] = 'p1';
                        }
                    }
                }
                foreach ([[], $filled] as $match) {
                    try {
                        [$fresh] = self::client([]);
                        $fresh->$attr()->$op($match, []);
                    } catch (\Throwable $e) {
                        $failures[] = $e;
                        continue;
                    }
                    return fn ($sdk) => $sdk->$attr()->$op($match, []);
                }
            }
        }
        foreach ($failures as $e) {
            if (!$e instanceof ProjectNameError) {
                throw $e;
            }
        }
        foreach ([] === $failures ? $entities : [] as $entity) {
            self::assertSame([], array_intersect($only, array_keys($entity['op'] ?? [])),
                'the search tried none of the operations this SDK declares');
        }
        return null;
    }

    public function testAGetIsSignedAsTheVendorExampleIs(): void
    {
        $this->skipUnless(self::noVendor());
        [$sdk, $sent] = self::client();
        $res = $sdk->direct(['method' => 'GET', 'path' => self::VENDOR['path']]);
        $this->assertTrue($res['ok'], (string)($res['err'] ?? ''));
        $this->assertSame(self::VENDOR['header'], $sent[0]['headers']['authorization']);
        $this->assertSame(['signed' => 1, 'refused' => 0], $sdk->_hmac);
    }

    public function testAPostHashesItsBodyExactlyAsSent(): void
    {
        $this->skipUnless(self::noVendor());
        [$sdk, $sent] = self::client();
        $res = $sdk->direct(['method' => 'POST', 'path' => self::VENDOR['path'], 'body' => self::POSTED['body']]);
        $this->assertTrue($res['ok'], (string)($res['err'] ?? ''));
        $this->assertSame(self::POSTED['body'], $sent[0]['body']);
        $this->assertSame(self::POSTED['header'], $sent[0]['headers']['authorization']);

        foreach ([42, 2.5, true, false] as $body) {
            [$sdk, $sent] = self::client();
            $res = $sdk->direct(['method' => 'POST', 'path' => self::VENDOR['path'], 'body' => $body]);
            $this->assertTrue($res['ok'], (string)($res['err'] ?? ''));
            $this->assertSame(json_encode($body), $sent[0]['body']);
            $this->verify($sent[0]);
        }
    }

    public function testAnUntypedBodyIsSignedWithTheTypeItIsSentWith(): void
    {
        $this->skipUnless(self::noScheme());
        $seen = $this->serving(1, function (string $base): void {
            $sdk = self::signingAs(self::liveClient($base), array_merge(self::VENDOR_FORMAT,
                ['sign' => ['', 'method', ' ', 'path', "\n", 'contenttype', "\n", 'nonce', "\n", 'timestamp', '']]));
            // The request reaches the signer untyped, whatever this SDK's default headers say.
            $utility = (fn () => $this->_utility)->call($sdk);
            $signing = $utility->fetcher;
            $utility->fetcher = function ($ctx, string $url, array $fetchdef) use ($signing): array {
                $fetchdef['headers'] = array_filter($fetchdef['headers'] ?? [],
                    fn ($k) => 'content-type' !== strtolower((string)$k), ARRAY_FILTER_USE_KEY);
                return $signing($ctx, $url, $fetchdef);
            };
            $res = $sdk->direct(['method' => 'POST', 'path' => '/typed', 'body' => self::POSTED['body']]);
            $this->assertTrue($res['ok'], (string)($res['err'] ?? ''));
        });
        $this->assertCount(1, $seen);
        $type = $seen[0]['headers']['content-type'] ?? '';
        $this->assertSame('application/x-www-form-urlencoded', $type);
        [$nonce, $timestamp, $response] = self::signedParts($seen[0]);
        $this->assertSame(hash_hmac('sha256', "POST /typed\n$type\n$nonce\n$timestamp", self::VENDOR['secret']),
            $response);
    }

    public function testTheSigningPrimitiveMeetsRfc4231TestCase2(): void
    {
        foreach (['sha256', 'sha512'] as $digest) {
            $mac = ProjectNameHmacFeature::hmac($digest, self::RFC4231_2['key'], self::RFC4231_2['data']);
            $this->assertSame(self::RFC4231_2[$digest], bin2hex($mac), $digest);
        }
    }

    public function testAHexKeySignsAsTheBytesItSpells(): void
    {
        $this->skipUnless(self::noScheme());
        $headers = [];
        foreach ([[self::RFC4231_2['key'], 'utf8'], ['4a656665', 'hex']] as [$secret, $decode]) {
            [$sdk, $sent] = self::client(null, null, null, true, null, $secret);
            self::signingAs($sdk, array_merge(self::VENDOR_FORMAT, ['decode' => $decode]));
            $res = $sdk->direct(['method' => 'GET', 'path' => self::VENDOR['path']]);
            $this->assertTrue($res['ok'], (string)($res['err'] ?? ''));
            $this->assertSame(['signed' => 1, 'refused' => 0], $sdk->_hmac, $decode);
            $this->verify($sent[0], self::RFC4231_2['key']);
            $headers[] = $sent[0]['headers']['authorization'];
        }
        $this->assertSame($headers[0], $headers[1]);
    }

    public function testARetryIsSignedAfreshWhereverHmacIsActivated(): void
    {
        $this->skipUnless(self::noScheme() ?? self::without('retry'));
        $retry = ['name' => 'retry', 'active' => true, 'delay' => ['min' => 1], 'jitter' => false];
        $signer = ['name' => 'hmac', 'active' => true];
        foreach ([[$signer, $retry], [$retry, $signer]] as $feature) {
            [$sdk, $sent] = self::client($feature, [503, 200], ['now' => self::VENDOR['now']]);
            $res = $sdk->direct(['method' => 'GET', 'path' => self::VENDOR['path']]);
            $this->assertTrue($res['ok'], (string)($res['err'] ?? ''));
            $this->assertCount(2, $sent);
            $header = self::scheme()['hmac']['header'];
            $this->assertNotSame($sent[0]['headers'][$header], $sent[1]['headers'][$header],
                'one signature per attempt');
            if (null === self::noVendor()) {
                $this->assertNotSame($this->verify($sent[0]), $this->verify($sent[1]));
            }
            $this->assertSame(['signed' => 2, 'refused' => 0], $sdk->_hmac);
        }
    }

    public function testARedirectOnTheSameOriginIsSignedAfreshForItsOwnPath(): void
    {
        $this->skipUnless(self::noScheme());
        $sdk = null;
        $seen = $this->serving(2, function (string $base) use (&$sdk): void {
            $sdk = self::signingAs(self::liveClient($base), self::VENDOR_FORMAT);
            $res = $sdk->direct(['method' => 'GET', 'path' => '/first']);
            $this->assertTrue($res['ok'], (string)($res['err'] ?? ''));
        });
        $this->assertSame(['/first', '/second'], array_column($seen, 'path'));
        $this->assertNotSame($this->verify($seen[0]), $this->verify($seen[1]));
        $this->assertSame(['signed' => 2, 'refused' => 0], $sdk->_hmac);
    }

    public function testARedirectChainThatHasLeftItsFirstOriginIsNeverSignedAgain(): void
    {
        $this->skipUnless(self::noScheme());
        $sdk = null;
        $route = fn (string $home, string $away): array => [
            $home . '/first' => $away . '/second',
            $away . '/second' => '/third',
            $away . '/third' => $home . '/fourth',
        ];
        $bases = [];
        $seen = $this->serving(4, function (string $home, string $away) use (&$sdk, &$bases): void {
            $bases = [$home, $away];
            $sdk = self::signingAs(self::liveClient($home), self::VENDOR_FORMAT);
            $res = $sdk->direct(['method' => 'GET', 'path' => '/first']);
            $this->assertTrue($res['ok'], (string)($res['err'] ?? ''));
        }, 2, $route);
        [$home, $away] = $bases;
        $this->assertSame([$home . '/first', $away . '/second', $away . '/third', $home . '/fourth'],
            array_column($seen, 'url'));
        $this->verify($seen[0]);
        foreach (array_slice($seen, 1) as $req) {
            $this->assertArrayNotHasKey(self::VENDOR_FORMAT['header'], $req['headers'], 'signed: ' . $req['url']);
        }
        $this->assertSame(['signed' => 1, 'refused' => 0], $sdk->_hmac);
    }

    public function testARetriedWriteKeepsItsIdempotencyKeyAndIsSignedAfresh(): void
    {
        $this->skipUnless(self::noScheme() ?? self::without('retry', 'idempotency'));
        $write = self::usableOp(['create', 'update', 'remove']);
        if (null === $write) {
            $this->markTestSkipped('no write of this SDK completes against a plain 200');
        }
        [$sdk, $sent] = self::client([
            ['name' => 'idempotency', 'active' => true],
            ['name' => 'retry', 'active' => true, 'delay' => ['min' => 1], 'jitter' => false],
            ['name' => 'hmac', 'active' => true],
        ], [503, 200], ['now' => self::VENDOR['now']]);
        $write($sdk);
        $this->assertCount(2, $sent);
        $keys = [$sent[0]['headers']['Idempotency-Key'] ?? null, $sent[1]['headers']['Idempotency-Key'] ?? null];
        $this->assertTrue(is_string($keys[0]) && $keys[0] === $keys[1], 'one key for both');
        $header = self::scheme()['hmac']['header'];
        $this->assertNotSame($sent[0]['headers'][$header], $sent[1]['headers'][$header],
            'one signature per attempt');
    }

    public function testAResponseServedFromTheCacheIsNeverSigned(): void
    {
        $this->skipUnless(self::noScheme() ?? self::without('cache'));
        [$sdk, $sent] = self::client([['name' => 'cache', 'active' => true, 'ttl' => 10000],
            ['name' => 'hmac', 'active' => true]]);
        $sdk->direct(['method' => 'GET', 'path' => self::VENDOR['path']]);
        $sdk->direct(['method' => 'GET', 'path' => self::VENDOR['path']]);
        $this->assertCount(1, $sent);
        $this->assertSame(['signed' => 1, 'refused' => 0], $sdk->_hmac);
    }

    public function testAStreamBodyIsRefusedNamingItBeforeItIsSent(): void
    {
        $this->skipUnless(self::noScheme());
        if (!self::hashes()) {
            $this->markTestSkipped("this SDK's hmac scheme does not hash the body");
        }
        [$sdk, $sent] = self::client();
        $stream = fopen('php://memory', 'r+');
        fwrite($stream, "\x01\x02\x03");
        rewind($stream);
        $res = $sdk->direct(['method' => 'POST', 'path' => self::VENDOR['path'], 'body' => $stream]);
        $this->assertFalse($res['ok']);
        $this->assertSame('hmac_body', $res['err']->sdk_code);
        $this->assertStringContainsString('a stream body', $res['err']->getMessage());
        $this->assertCount(0, $sent);
        $this->assertSame(['signed' => 0, 'refused' => 1], $sdk->_hmac);

        // A body planned from sources reaches the transport as a reader.
        [$sdk, $sent] = self::client();
        $res = $sdk->direct(['method' => 'POST', 'path' => self::VENDOR['path'],
            'body' => new ProjectNameBodyPlan([ProjectNameBinary::bytes("\x01\x02\x03")])]);
        $this->assertFalse($res['ok']);
        $this->assertSame('hmac_body', $res['err']->sdk_code);
        $this->assertStringContainsString('a stream body', $res['err']->getMessage());
        $this->assertCount(0, $sent);
        $this->assertSame(['signed' => 0, 'refused' => 1], $sdk->_hmac);
    }

    public function testTheTimeAndNonceOptionsAreReadInTestModeOnly(): void
    {
        $this->skipUnless(self::noScheme());
        [$first, $firstSent] = self::client();
        [$second, $secondSent] = self::client();
        $first->direct(['method' => 'GET', 'path' => self::VENDOR['path']]);
        $second->direct(['method' => 'GET', 'path' => self::VENDOR['path']]);
        $header = self::scheme()['hmac']['header'];
        $this->assertSame($firstSent[0]['headers'][$header], $secondSent[0]['headers'][$header]);

        [$live, $liveSent] = self::client(null, null, null, false);
        $live->direct(['method' => 'GET', 'path' => self::VENDOR['path']]);
        $this->assertNotSame($firstSent[0]['headers'][$header], $liveSent[0]['headers'][$header]);
        $this->assertStringNotContainsString(self::VENDOR['nonce'], $liveSent[0]['headers'][$header]);
    }

    public function testATestClientWithoutItsCredentialsIsSentUnsigned(): void
    {
        $this->skipUnless(self::noScheme());
        [$sdk, $sent] = self::client(null, null, null, true, '', '');
        $this->assertTrue($sdk->direct(['method' => 'GET', 'path' => self::VENDOR['path']])['ok']);
        $this->assertArrayNotHasKey(self::scheme()['hmac']['header'], $sent[0]['headers']);
        $this->assertSame(['signed' => 0, 'refused' => 0], $sdk->_hmac);
    }

    // Switched off by name: an empty map keeps a model default that turns it on.
    // Where the project requires the credential the client is refused; else it
    // sends the request unsigned, and the refusal names the feature.
    public function testALiveClientOfTheSchemeWithoutTheFeatureIsRefusedOnlyWhereItsCredentialIsRequired(): void
    {
        $this->skipUnless(self::noScheme());
        if (self::required()) {
            try {
                self::client(['hmac' => ['active' => false]], null, null, false);
            } catch (\Throwable $e) {
                // preg_match rather than assertMatchesRegularExpression, which
                // PHPUnit 8 does not have.
                $this->assertSame(1, preg_match('/hmac_inactive|signs every request/', $e->getMessage()),
                    $e->getMessage());
                return;
            }
            $this->fail('the client was built');
        }
        [$sdk, $sent] = self::client(['hmac' => ['active' => false]], [401], null, false);
        $utility = $sdk->get_utility();
        $point = ['parts' => [], 'args' => ['params' => []], 'params' => [], 'alias' => [], 'transform' => []];
        $ctx = ($utility->make_context)(['opname' => 'list', 'point' => $point], $sdk->get_root_ctx());
        foreach ([$utility->make_spec, $utility->make_request, $utility->make_response] as $step) {
            [, $err] = $step($ctx);
            if (null !== $err) {
                throw $err;
            }
        }
        $this->assertCount(1, $sent);
        $this->assertNotContains(strtolower(self::scheme()['hmac']['header']),
            array_map(fn ($k) => strtolower((string)$k), array_keys((array)$sent[0]['headers'])));
        $this->assertSame(401, $ctx->result?->status);
        $this->assertSame(1, preg_match('/: the hmac feature is not active$/', (string)($ctx->result?->err?->msg ?? '')),
            (string)($ctx->result?->err?->msg ?? ''));
        fwrite(STDERR, "hmac: a client without the feature constructed and its 401 named the feature\n");
    }

    public function testNeitherACredentialNorASignatureReachesADiagnostic(): void
    {
        $this->skipUnless(self::noScheme());
        $canary = ['id' => 'CANARY-ID-r4t7y1u3i9', 'secret' => 'CANARY-SECRET-o2p5a8s1d4'];
        $forms = [];
        foreach ($canary as $v) {
            array_push($forms, $v, base64_encode($v), rawurlencode($v));
        }
        $records = new \ArrayObject();
        $sink = function ($rec) use ($records) {
            $records[] = $rec;
        };

        $feature = ['hmac' => ['active' => true]];
        if (null === self::without('log')) {
            $feature['log'] = ['active' => true, 'logger' => $sink];
        }
        if (null === self::without('debug')) {
            $feature['debug'] = ['active' => true, 'trace' => true, 'sink' => $sink];
        }
        if (null === self::without('audit')) {
            $feature['audit'] = ['active' => true, 'sink' => $sink];
        }
        if (null === self::without('telemetry')) {
            $feature['telemetry'] = ['active' => true, 'exporter' => $sink];
        }

        // Each call is answered once with success and once with a failure.
        $op = self::usableOp();
        [$sdk, $sent] = self::client($feature, [200, 401, 200, 401], null, true,
            $canary['id'], $canary['secret']);
        $results = [];
        foreach (null === $op ? [] : [$op, $op] as $call) {
            try {
                $results[] = $call($sdk);
            } catch (\Throwable $e) {
                $results[] = $e;
            }
        }
        foreach ([null, self::POSTED['body']] as $body) {
            $res = $sdk->direct(['method' => null === $body ? 'GET' : 'POST',
                'path' => self::VENDOR['path'], 'body' => $body]);
            array_push($results, $res, $res['err'] ?? null);
        }
        print("\nhmac: swept " . (null === $op ? 0 : 2) . " operation call(s), 2 direct call(s)\n");

        $header = self::scheme()['hmac']['header'];
        $this->assertGreaterThan(0, count($sent));
        foreach ($sent as $req) {
            $this->assertIsString($req['headers'][$header] ?? null);
        }
        if (null !== $op && 1 < count($feature)) {
            $this->assertGreaterThan(0, count($records), 'the diagnostics recorded the calls they are swept for');
        }

        $swept = print_r([$records->getArrayCopy(), $results], true) . ' '
            . json_encode([$records->getArrayCopy(), $results], JSON_PARTIAL_OUTPUT_ON_ERROR);
        foreach ($results as $r) {
            if ($r instanceof \Throwable) {
                $swept .= ' ' . $r->getMessage() . ' ' . (string)$r;
            }
        }
        $values = $forms;
        foreach ($sent as $req) {
            $values[] = $req['headers'][$header];
        }
        foreach ($values as $value) {
            $this->assertStringNotContainsString($value, $swept, "emitted: $value");
        }
    }
}
