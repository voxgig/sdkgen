<?php
declare(strict_types=1);

// Its own namespace keeps the suite's class out of the one entity classes share.
namespace ProjectNameOriginSuite;

// ProjectName SDK origin test
//
// The API's origins are the client's base, the servers a point declares, for
// that point, and the origins a link declares, for that link. A request to any
// other origin is built bare and sent bare. The listeners are one child
// process, which prints every request it is sent; 127.0.0.1 and localhost
// differ as hosts, so as origins.

require_once __DIR__ . '/../projectname_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use ProjectNameBinary;
use ProjectNameBodyPlan;
use ProjectNameConfig;
use ProjectNameContext;
use ProjectNameError;
use ProjectNameFetcher;
use ProjectNameOption;
use ProjectNameOrigin;
use ProjectNameSDK;
use ProjectNameTestRunner;

class OriginTest extends TestCase
{
    private const KEY = 'APIKEY-canary-k4f8w2';
    private const BEARER = 'BEARER-canary-b7d2x5';
    private const REFRESH = 'REFRESH-canary-r3n6y8';
    private const BOUGHT = 'BOUGHT-canary-t9q1z4';
    private const OPT = 'OPTION-canary-o5h3j7';
    private const COOKIE = 'COOKIE-canary-c2m8l6';
    private const HSECRET = 'HMAC-secret-s6v4p9';
    private const STATED = 'STATED-canary-l1k5m3';

    private const CREDENTIAL_NAMES = ['authorization', 'cookie', 'x-api-key', 'x-hmac'];

    private const HMAC_SCHEME = [
        'name' => 'hmac', 'kind' => 'hmac', 'credential' => ['apikey', 'secret'],
        'hmac' => [
            'header' => 'x-hmac',
            'value' => ['Hmac id="', 'id', '", nonce="', 'nonce', '", timestamp="', 'timestamp',
                '", response="', 'signature', '"'],
            'sign' => ['', 'method', ' ', 'path', "\n", 'nonce', "\n", 'timestamp', "\n\n", 'bodyhash', ''],
            'digest' => 'sha256', 'decode' => 'utf8', 'output' => 'hex',
            'body' => ['digest' => 'sha256', 'output' => 'hex'],
            'nonce' => ['bytes' => 32, 'output' => 'hex'],
            'time' => 'unix', 'path' => 'path',
        ],
    ];

    private static mixed $proc = null;
    private static array $pipes = [];
    private static array $bases = [];
    private static array $arrivals = [];
    private static array $signatures = [];

    // Each request is printed before it is answered. The token the API sells
    // is the one argument.
    private const SERVER = <<<'SERVER'
        $bought = $argv[1];
        $api = stream_socket_server('tcp://127.0.0.1:0');
        $other = stream_socket_server('tcp://127.0.0.1:0');
        $port = fn ($s) => (int)explode(':', stream_socket_get_name($s, false))[1];
        $bases = ['api' => 'http://127.0.0.1:' . $port($api), 'declared' => 'http://127.0.0.1:' . $port($other),
            'otherhost' => 'http://localhost:' . $port($other)];
        fwrite(STDOUT, json_encode($bases) . "\n");
        fflush(STDOUT);
        $roles = [(int)$api => 'api', (int)$other => 'other'];
        $servers = [$api, $other];
        $conns = [];
        $route = function (string $where, string $full, array $headers) use ($bases, $bought): array {
            $path = explode('?', $full)[0];
            $json = ['content-type' => 'application/json'];
            if ('api' === $where) {
                if ('/token' === $path) {
                    return [200, $json, json_encode(['access_token' => $bought])];
                }
                if ('/guarded' === $path) {
                    $held = str_contains($full, $bought) ||
                        [] !== array_filter($headers, fn ($v) => str_contains($v, $bought));
                    return $held ? [200, $json, '{"ok":true}'] : [403, $json, '{}'];
                }
                if ('/up' === $path) {
                    return [307, ['location' => $bases['declared'] . '/landed'], ''];
                }
                if ('/up-other' === $path) {
                    return [307, ['location' => $bases['otherhost'] . '/landed'], ''];
                }
                return [200, $json, '{"ok":true}'];
            }
            if ('/denied' === $path || '/unauthorized' === $path) {
                return ['/denied' === $path ? 403 : 401, $json, '{}'];
            }
            if ('/hop' === $path) {
                return [302, ['location' => $bases['otherhost'] . '/landed'], ''];
            }
            if ('/hop-same' === $path) {
                return [302, ['location' => '/landed'], ''];
            }
            return [200, $json + ['x-cost' => '5'], '{"id":"landed","title":"Landed"}'];
        };
        for (;;) {
            $read = array_merge([STDIN], $servers, array_map(fn ($c) => $c['sock'], $conns));
            $none = null;
            if (false === @stream_select($read, $none, $none, 0, 50000)) {
                break;
            }
            foreach ($read as $r) {
                if (STDIN === $r) {
                    if (false === fgets(STDIN)) {
                        exit(0);
                    }
                    continue;
                }
                if (in_array($r, $servers, true)) {
                    $sock = @stream_socket_accept($r, 0);
                    if (false !== $sock) {
                        $conns[(int)$sock] = ['sock' => $sock, 'where' => $roles[(int)$r], 'buf' => '',
                            'continued' => false];
                    }
                    continue;
                }
                $id = (int)$r;
                $piece = @fread($r, 65536);
                if (false === $piece || ('' === $piece && feof($r))) {
                    @fclose($r);
                    unset($conns[$id]);
                    continue;
                }
                $conns[$id]['buf'] .= $piece;
                $buf = $conns[$id]['buf'];
                $end = strpos($buf, "\r\n\r\n");
                if (false === $end) {
                    continue;
                }
                $lines = explode("\r\n", substr($buf, 0, $end));
                [$method, $full] = array_pad(explode(' ', (string)array_shift($lines)), 2, '');
                $headers = [];
                foreach ($lines as $line) {
                    [$k, $v] = array_pad(explode(':', $line, 2), 2, '');
                    $k = strtolower(trim($k));
                    $headers[$k] = isset($headers[$k]) ? $headers[$k] . ', ' . trim($v) : trim($v);
                }
                if (!$conns[$id]['continued'] && '100-continue' === strtolower($headers['expect'] ?? '')) {
                    $conns[$id]['continued'] = true;
                    @fwrite($r, "HTTP/1.1 100 Continue\r\n\r\n");
                }
                $rest = substr($buf, $end + 4);
                if ('chunked' === strtolower($headers['transfer-encoding'] ?? '')) {
                    if (!str_contains($rest, "0\r\n\r\n")) {
                        continue;
                    }
                    $body = '';
                    while (1 === preg_match('/^([0-9a-fA-F]+)\r\n/', $rest, $m) && 0 < hexdec($m[1])) {
                        $size = hexdec($m[1]);
                        $body .= substr($rest, strlen($m[0]), $size);
                        $rest = substr($rest, strlen($m[0]) + $size + 2);
                    }
                } else {
                    $length = (int)($headers['content-length'] ?? 0);
                    if (strlen($rest) < $length) {
                        continue;
                    }
                    $body = substr($rest, 0, $length);
                }
                $where = $conns[$id]['where'];
                unset($conns[$id]);
                fwrite(STDOUT, json_encode(['where' => $where, 'origin' => 'http://' . ($headers['host'] ?? ''),
                    'method' => $method, 'url' => $full, 'headers' => $headers,
                    'body' => base64_encode($body)]) . "\n");
                fflush(STDOUT);
                [$status, $out, $text] = $route($where, $full, $headers);
                $text = 'HEAD' === $method ? '' : $text;
                $answer = "HTTP/1.1 {$status} X\r\n";
                foreach ($out + ['content-length' => strlen($text), 'connection' => 'close'] as $k => $v) {
                    $answer .= "{$k}: {$v}\r\n";
                }
                @fwrite($r, $answer . "\r\n" . $text);
                @fclose($r);
            }
        }
        SERVER;

    public static function setUpBeforeClass(): void
    {
        if (!function_exists('proc_open')) {
            return;
        }
        self::$proc = proc_open([PHP_BINARY, '-r', self::SERVER, self::BOUGHT],
            [0 => ['pipe', 'r'], 1 => ['pipe', 'w']], self::$pipes);
        self::$bases = json_decode((string)fgets(self::$pipes[1]), true);
        stream_set_blocking(self::$pipes[1], false);
    }

    public static function tearDownAfterClass(): void
    {
        if (null !== self::$proc) {
            fclose(self::$pipes[0]);
            proc_terminate(self::$proc);
            proc_close(self::$proc);
            self::$proc = null;
        }
    }

    protected function setUp(): void
    {
        if (null === self::$proc) {
            $this->markTestSkipped('the listeners run in a child process, and proc_open is unavailable');
        }
        $this->reset();
    }

    // Every request the listeners printed so far.
    private function arrivals(): array
    {
        $ready = [self::$pipes[1]];
        $none = null;
        while (0 < (int)@stream_select($ready, $none, $none, 0, 50000)) {
            $line = fgets(self::$pipes[1]);
            if (false === $line || '' === $line) {
                break;
            }
            $got = json_decode($line, true);
            $got['body'] = base64_decode($got['body']);
            if ('api' === $got['where'] && isset($got['headers']['x-hmac'])) {
                self::$signatures[] = $got['headers']['x-hmac'];
            }
            self::$arrivals[] = $got;
            $ready = [self::$pipes[1]];
        }
        return self::$arrivals;
    }

    private function reset(): void
    {
        $this->arrivals();
        self::$arrivals = [];
    }

    private function at(string $where): array
    {
        return array_values(array_filter($this->arrivals(), fn ($a) => $where === $a['where']));
    }

    private function tokens(): int
    {
        return count(array_filter($this->at('api'), fn ($a) => '/token' === explode('?', $a['url'])[0]));
    }

    // Every canary a request to another origin must not carry, wherever it hides.
    private function leaked(array $arrival): array
    {
        $text = $arrival['url'] . "\n" . $arrival['body'];
        foreach ($arrival['headers'] as $name => $value) {
            $text .= "\n" . $name . ': ' . $value;
        }
        $canaries = array_merge([self::KEY, self::BEARER, self::REFRESH, self::BOUGHT, self::OPT, self::COOKIE,
            self::HSECRET], self::$signatures);
        return array_merge(
            array_values(array_filter($canaries, fn ($c) => str_contains($text, $c))),
            array_values(array_filter(self::CREDENTIAL_NAMES, fn ($n) => array_key_exists($n, $arrival['headers']))));
    }

    private static function without(string $name): ?string
    {
        $features = ProjectNameConfig::shared_config()['feature'] ?? [];
        return array_key_exists($name, $features) ? null : "this SDK was generated without the {$name} feature";
    }

    // A client as its constructor leaves it, signing with an hmac scheme of the
    // test's own, its features' wrappers made again over the base transport, or
    // over $send where one is given.
    private function stack(array $features = [], ?callable $send = null, ?callable $wrap = null,
        array $over = []): array
    {
        $fmap = [];
        foreach ($features as $name => $fopts) {
            $reason = self::without($name);
            if (null !== $reason) {
                $this->markTestSkipped($reason);
            }
            $fmap[$name] = array_merge(['active' => true], $fopts ?? []);
        }
        $options = array_merge([
            'base' => self::$bases['api'], 'apikey' => self::KEY, 'secret' => self::HSECRET,
            'headers' => ['x-opt' => self::OPT, 'cookie' => 'sid=' . self::COOKIE],
            'auth' => ['prefix' => 'Bearer'], 'feature' => $fmap,
        ], $over);
        $client = new ProjectNameSDK(ProjectNameTestRunner::atPath($options));
        $utility = $client->get_utility();
        $utility->fetcher = $send ?? [ProjectNameFetcher::class, 'call'];
        $table = $client->get_root_ctx()->optable;
        $table[ProjectNameOption::derived('scheme')['slot']] = self::HMAC_SCHEME;
        $rootctx = ($utility->make_context)(['client' => $client, 'utility' => $utility, 'optable' => $table],
            $client->get_root_ctx());
        foreach ($fmap as $name => $fopts) {
            foreach ($client->features as $made) {
                if ($name === $made->name) {
                    $made->init($rootctx, $fopts);
                }
            }
        }
        if (null !== $wrap) {
            $utility->fetcher = $wrap($utility->fetcher);
        }
        return [$client, $utility, $rootctx];
    }

    private static function ctx(ProjectNameContext $rootctx, ?array $point = null): ProjectNameContext
    {
        return ($rootctx->utility->make_context)(['point' => $point], $rootctx);
    }

    private static function feature(ProjectNameSDK $client, string $name): object
    {
        foreach ($client->features as $made) {
            if ($name === $made->name) {
                return $made;
            }
        }
        throw new \RuntimeException('no ' . $name . ' feature');
    }

    // What the pipeline gives an API request before the transport.
    private static function apiHeaders(): array
    {
        return ['authorization' => 'Bearer ' . self::BEARER, 'x-api-key' => self::KEY, 'x-opt' => self::OPT,
            'cookie' => 'sid=' . self::COOKIE];
    }

    private static function statedHeaders(): array
    {
        return ['content-type' => 'application/octet-stream', 'range' => 'bytes=0-9'];
    }

    private static function declaring(string $server): array
    {
        return ['servers' => [['url' => $server . '/api/2.0']]];
    }

    private function refused(string $label, mixed $err, string $name, string ...$values): void
    {
        $this->assertInstanceOf(ProjectNameError::class, $err, $label . ': not refused');
        $this->assertSame('binary_link_refused', $err->sdk_code, $label . ': ' . $err->getMessage());
        $this->assertStringContainsString($name, $err->getMessage(), $label);
        foreach ($values as $value) {
            $this->assertStringNotContainsString($value, $err->getMessage(), $label);
        }
    }

    public function testApiOriginBase(): void
    {
        [, , $rootctx] = $this->stack([], null, null, ['base' => 'https://api.example.test/v1']);
        $ctx = self::ctx($rootctx);
        foreach (['https://api.example.test/v2/x', 'https://API.example.test', 'https://api.example.test:443/x',
            'HTTPS://api.example.test/v1/a?b=c#d'] as $url) {
            $this->assertTrue(ProjectNameOrigin::apiOrigin($ctx, $url), $url);
        }
        foreach (['http://api.example.test/v1/x', 'https://api.example.test:8443/v1/x',
            'https://upload.example.test/v1/x', 'https://example.test/v1', 'https://api.example.test.evil.test/v1',
            'https://user:pw@api.example.test.evil.test/', '//api.example.test/x', '/v1/x', 'v1/x', '',
            'not a url', 'file:///etc/passwd', 'http://[::1', 'https://api.example.test:99999/x', null, 42] as $url) {
            $this->assertFalse(ProjectNameOrigin::apiOrigin($ctx, $url), var_export($url, true));
        }
    }

    public function testApiOriginServer(): void
    {
        [, , $rootctx] = $this->stack([], null, null, ['base' => 'https://api.example.test']);
        $point = ['servers' => [['url' => 'https://upload.example.test/api/2.0'],
            ['url' => 'https://{region}.example.test']]];
        $this->assertTrue(ProjectNameOrigin::apiOrigin(self::ctx($rootctx, $point), 'https://upload.example.test/x'));
        $this->assertFalse(ProjectNameOrigin::apiOrigin(self::ctx($rootctx, []), 'https://upload.example.test/x'));
        $this->assertFalse(ProjectNameOrigin::apiOrigin(self::ctx($rootctx), 'https://upload.example.test/x'));
        $this->assertFalse(ProjectNameOrigin::apiOrigin(self::ctx($rootctx, $point), 'http://upload.example.test/x'));
        $this->assertFalse(ProjectNameOrigin::apiOrigin(self::ctx($rootctx, $point),
            'https://{region}.example.test/x'));
    }

    public function testApiOriginLink(): void
    {
        [, , $rootctx] = $this->stack([], null, null, ['base' => 'https://api.example.test']);
        $ctx = self::ctx($rootctx);
        $link = ['origins' => ['https://files.example.test']];
        $this->assertTrue(ProjectNameOrigin::apiOrigin($ctx, 'https://files.example.test/f/1', $link));
        $this->assertFalse(ProjectNameOrigin::apiOrigin($ctx, 'https://files.example.test/f/1'));
        $this->assertFalse(ProjectNameOrigin::apiOrigin($ctx, 'https://files.example.test/f/1', ['origins' => []]));
        $this->assertFalse(ProjectNameOrigin::apiOrigin($ctx, 'https://files.example.test:444/f/1', $link));
    }

    public function testApiOriginNoBase(): void
    {
        [, , $rootctx] = $this->stack([], null, null, ['base' => '']);
        $this->assertFalse(ProjectNameOrigin::apiOrigin(self::ctx($rootctx), self::$bases['api'] . '/x'));
        $this->assertFalse(ProjectNameOrigin::apiOrigin(self::ctx($rootctx, ['servers' => [['url' => '/relative']]]),
            self::$bases['api'] . '/x'));
    }

    private function signed(): array
    {
        if (!array_key_exists('auth',
            ProjectNameTestRunner::atHome(ProjectNameConfig::shared_config()['options'] ?? []))) {
            $this->markTestSkipped("this SDK's config declares no auth, so its secrets feature buys no token");
        }
        $made = $this->stack([
            'hmac' => null,
            'secrets' => ['exchange' => ['active' => true, 'url' => self::$bases['api'] . '/token',
                'statuses' => [403], 'refresh' => self::REFRESH]],
        ]);
        self::feature($made[0], 'secrets')->resolve();
        return $made;
    }

    public function testBareControl(): void
    {
        [, $utility, $rootctx] = $this->signed();
        [$res, $err] = ($utility->fetcher)(self::ctx($rootctx), self::$bases['api'] . '/guarded',
            ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->assertNull($err);
        $this->assertSame(200, $res['status'] ?? null);
        $this->assertSame(1, $this->tokens());
        $guarded = array_values(array_filter($this->at('api'), fn ($a) => '/guarded' === explode('?', $a['url'])[0]));
        $this->assertCount(2, $guarded);
        $this->assertStringContainsString(self::BOUGHT, $guarded[1]['url'] . ' ' . implode(' ', $guarded[1]['headers']));
        foreach ($guarded as $a) {
            $this->assertNotEmpty($a['headers']['x-hmac'] ?? null, 'the API was not sent a signature');
            $this->assertSame(self::OPT, $a['headers']['x-opt'] ?? null);
        }
    }

    public function testBareOther(): void
    {
        [$client, $utility, $rootctx] = $this->signed();
        ($utility->fetcher)(self::ctx($rootctx), self::$bases['api'] . '/guarded',
            ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->assertSame(1, $this->tokens());
        $count = $client->_hmac['signed'];
        $this->reset();

        foreach ([['GET', '/denied', 403], ['PUT', '/denied', 403], ['GET', '/unauthorized', 401],
            ['HEAD', '/landed', 200]] as [$method, $path, $code]) {
            $spec = ['method' => $method, 'headers' => self::statedHeaders()];
            if ('PUT' === $method) {
                $spec['body'] = 'BYTES';
            }
            [$res, $err] = ProjectNameFetcher::bareRequest(self::ctx($rootctx), self::$bases['declared'] . $path,
                $spec);
            $this->assertNull($err, $method . ' ' . $path);
            $this->assertSame($code, $res['status'] ?? null, $method . ' ' . $path);
        }
        $this->assertSame(0, $this->tokens(), 'a refusal from another origin bought a token');
        $this->assertSame($count, $client->_hmac['signed'], 'a request to another origin was signed');
        $this->assertCount(0, $this->at('api'));
        $this->assertCount(4, $this->at('other'));
        foreach ($this->at('other') as $a) {
            $this->assertSame([], $this->leaked($a), $a['method'] . ' ' . $a['url']);
            $this->assertSame('bytes=0-9', $a['headers']['range'] ?? null);
            $this->assertSame('application/octet-stream', $a['headers']['content-type'] ?? null);
            $this->assertNotSame(ProjectNameFetcher::DEFAULT_USER_AGENT, $a['headers']['user-agent'] ?? null);
        }
    }

    public function testBareStated(): void
    {
        [, $utility, $rootctx] = $this->stack(['hmac' => null]);
        $ctx = self::ctx($rootctx);
        $this->assertFalse(($utility->clean_secret)($ctx, 'x-note', 'Token ' . self::STATED));
        [$res, $err] = ProjectNameFetcher::bareRequest($ctx, self::$bases['declared'] . '/landed', [
            'method' => 'GET', 'headers' => ['authorization' => 'Token ' . self::STATED, 'x-amz-meta-note' => 'kept']]);
        $this->assertNull($err);
        $this->assertSame(200, $res['status'] ?? null);
        $other = $this->at('other');
        $this->assertCount(1, $other);
        $this->assertSame('Token ' . self::STATED, $other[0]['headers']['authorization'] ?? null);
        $this->assertSame('kept', $other[0]['headers']['x-amz-meta-note'] ?? null);
        $this->assertArrayNotHasKey('x-hmac', $other[0]['headers']);
        $this->assertTrue(($utility->clean_secret)($ctx, 'x-note', 'Token ' . self::STATED));
        $this->assertStringNotContainsString(self::STATED,
            json_encode(($utility->clean)($ctx, ['note' => 'the token is ' . self::STATED])));
    }

    public function testBareRedirected(): void
    {
        [$client, , $rootctx] = $this->stack(['hmac' => null]);
        $count = $client->_hmac['signed'];
        foreach (['/hop-same', '/hop'] as $path) {
            [$res, $err] = ProjectNameFetcher::bareRequest(self::ctx($rootctx), self::$bases['declared'] . $path,
                ['method' => 'GET', 'headers' => ['authorization' => 'Token ' . self::STATED]]);
            $this->assertNull($err, $path);
            $this->assertSame(200, $res['status'] ?? null, $path);
        }
        $this->assertSame($count, $client->_hmac['signed']);
        $this->assertSame([
            self::$bases['declared'] . '/hop-same Token ' . self::STATED,
            self::$bases['declared'] . '/landed Token ' . self::STATED,
            self::$bases['declared'] . '/hop Token ' . self::STATED,
            self::$bases['otherhost'] . '/landed -',
        ], array_map(fn ($a) => $a['origin'] . $a['url'] . ' ' . ($a['headers']['authorization'] ?? '-'),
            $this->at('other')));
        foreach ($this->at('other') as $a) {
            $this->assertArrayNotHasKey('x-hmac', $a['headers'], $a['url']);
        }
    }

    public static function wrappers(): array
    {
        $headed = fn (callable $change) => fn (callable $inner) =>
            fn (ProjectNameContext $ctx, string $url, array $fetchdef): array =>
                $inner($ctx, $url, array_merge($fetchdef, ['headers' => $change($fetchdef['headers'])]));
        $cases = [
            'adds' => [$headed(fn (array $h) => $h + ['x-added' => 'added-value']), 'x-added'],
            'adds, spelled otherwise' => [$headed(fn (array $h) => $h + ['X-Added' => 'added-value']), 'x-added'],
            'changes' => [$headed(fn (array $h) => array_merge($h, ['range' => 'bytes=0-99999'])), 'range'],
            'changes, spelled otherwise' => [$headed(fn (array $h) => $h + ['Range' => 'bytes=0-99999']), 'range'],
            'removes' => [$headed(fn (array $h) => array_diff_key($h, ['content-type' => true])), 'content-type'],
        ];
        $out = [];
        foreach (['alone' => [], 'under hmac' => ['hmac' => null]] as $under => $features) {
            foreach ($cases as $label => [$wrap, $name]) {
                $out[$label . ', ' . $under] = [$label, $wrap, $name, $features];
            }
        }
        return $out;
    }

    /** @dataProvider wrappers */
    #[DataProvider('wrappers')]
    public function testBareWrapped(string $label, callable $wrap, string $name, array $features): void
    {
        [, $utility, $rootctx] = $this->stack($features, null, $wrap);
        foreach (['GET', 'HEAD', 'PUT'] as $method) {
            $spec = ['method' => $method, 'headers' => self::statedHeaders()];
            if ('PUT' === $method) {
                $spec['body'] = 'BYTES';
            }
            [, $err] = ProjectNameFetcher::bareRequest(self::ctx($rootctx), self::$bases['declared'] . '/landed', $spec);
            $this->refused($label . ' ' . $method, $err, $name, 'added-value', '99999');
        }
        $this->assertCount(0, $this->at('other'), $label . ': a refused request was sent');
        [$res, $err] = ($utility->fetcher)(self::ctx($rootctx), self::$bases['api'] . '/ok',
            ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->assertNull($err, $label . ': the wrapper broke an API request');
        $this->assertSame(200, $res['status'] ?? null, $label . ': the wrapper broke an API request');
        $this->assertCount(1, $this->at('api'));
    }

    // The transport sends the string values of whatever its headers iterate.
    public static function carriers(): array
    {
        $added = fn (array $h) => $h + ['authorization' => 'Bearer ' . self::BEARER];
        return [
            'an ArrayObject' => ['an ArrayObject', fn (array $h) => new \ArrayObject($added($h))],
            'an object' => ['an object', fn (array $h) => (object)$added($h)],
            'a generator' => ['a generator', function (array $h) use ($added) {
                yield from $added($h);
            }],
        ];
    }

    /** @dataProvider carriers */
    #[DataProvider('carriers')]
    public function testBareCarried(string $label, callable $carry): void
    {
        $wrap = fn (callable $inner) => fn (ProjectNameContext $ctx, string $url, array $fetchdef): array =>
            $inner($ctx, $url, array_merge($fetchdef, ['headers' => $carry($fetchdef['headers'])]));
        [, , $rootctx] = $this->stack([], null, $wrap);
        [, $err] = ProjectNameFetcher::bareRequest(self::ctx($rootctx), self::$bases['declared'] . '/landed',
            ['method' => 'GET', 'headers' => self::statedHeaders()]);
        $this->refused($label, $err, 'authorization', self::BEARER);
        $this->assertCount(0, $this->at('other'), 'a refused request was sent');
    }

    public static function unreadable(): array
    {
        return [
            'a string' => ['a string', fn () => 'authorization: Bearer ' . self::BEARER],
            'a key that is not a name' => ['a key that is not a name', function () {
                yield ['authorization'] => 'Bearer ' . self::BEARER;
            }],
        ];
    }

    /** @dataProvider unreadable */
    #[DataProvider('unreadable')]
    public function testBareUnreadable(string $label, callable $carry): void
    {
        $wrap = fn (callable $inner) => fn (ProjectNameContext $ctx, string $url, array $fetchdef): array =>
            $inner($ctx, $url, array_merge($fetchdef, ['headers' => $carry()]));
        [, , $rootctx] = $this->stack([], null, $wrap);
        [, $err] = ProjectNameFetcher::bareRequest(self::ctx($rootctx), self::$bases['declared'] . '/landed',
            ['method' => 'GET']);
        $this->refused($label, $err, 'cannot be read', self::BEARER);
        $this->assertCount(0, $this->at('other'), 'a refused request was sent');
    }

    public static function streams(): array
    {
        $file = function (string $name) {
            $handle = fopen($name, 'w+');
            fwrite($handle, 'STREAMED-BYTES');
            rewind($handle);
            return $handle;
        };
        return [
            'a memory stream' => [fn (ProjectNameContext $ctx) => $file('php://memory')],
            'a temporary file' => [fn (ProjectNameContext $ctx) => $file('php://temp/maxmemory:0')],
            'a body read as it is sent' => [fn (ProjectNameContext $ctx) =>
                (new ProjectNameBodyPlan([ProjectNameBinary::bytes('STREAMED-BYTES')]))->open($ctx)],
        ];
    }

    /** @dataProvider streams */
    #[DataProvider('streams')]
    public function testBareStream(callable $body): void
    {
        [, , $rootctx] = $this->stack();
        $ctx = self::ctx($rootctx);
        [$res, $err] = ProjectNameFetcher::bareRequest($ctx, self::$bases['declared'] . '/landed', [
            'method' => 'PUT', 'headers' => ['content-type' => 'application/octet-stream'], 'body' => $body($ctx)]);
        $this->assertNull($err);
        $this->assertSame(200, $res['status'] ?? null);
        $other = $this->at('other');
        $this->assertCount(1, $other);
        $this->assertSame('STREAMED-BYTES', $other[0]['body']);
    }

    public static function features(): array
    {
        return [
            'cache' => ['cache', null],
            'cost' => ['cost', ['header' => 'x-cost']],
            'hmac' => ['hmac', null],
            'netsim' => ['netsim', null],
            'proxy' => ['proxy', ['url' => 'http://proxy.example.test:3128']],
            'ratelimit' => ['ratelimit', ['rate' => 100]],
            'retry' => ['retry', null],
            'secrets' => ['secrets', ['exchange' => ['active' => true, 'statuses' => [401, 403]]]],
            'timeout' => ['timeout', ['ms' => 5000]],
        ];
    }

    /** @dataProvider features */
    #[DataProvider('features')]
    public function testBareFeatures(string $name, ?array $fopts): void
    {
        $sent = new \ArrayObject();
        $recorder = function (ProjectNameContext $ctx, string $url, array $fetchdef) use ($sent): array {
            $sent[] = $fetchdef;
            return [['status' => 403, 'statusText' => 'Forbidden', 'headers' => ['content-type' => 'application/json'],
                'json' => fn () => [], 'body' => '{}'], null];
        };
        if ('secrets' === $name) {
            $fopts = ['exchange' => array_merge($fopts['exchange'], ['url' => self::$bases['api'] . '/token'])];
        }
        [, , $rootctx] = $this->stack([$name => $fopts], $recorder);
        [$res, $err] = ProjectNameFetcher::bareRequest(self::ctx($rootctx), self::$bases['declared'] . '/denied',
            ['method' => 'GET', 'headers' => self::statedHeaders()]);
        $this->assertNull($err);
        $this->assertSame(403, $res['status'] ?? null);
        $this->assertCount(1, $sent, $name . ': sent ' . count($sent) . ' times');
        $this->assertSame(self::statedHeaders(), $sent[0]['headers']);
        $this->assertTrue(ProjectNameOrigin::isBare($sent[0]));
        $this->assertSame('omit', $sent[0]['credentials'] ?? null);
    }

    public function testRedirectDeclared(): void
    {
        [, $utility, $rootctx] = $this->stack();
        [$res, $err] = ($utility->fetcher)(self::ctx($rootctx, self::declaring(self::$bases['declared'])),
            self::$bases['api'] . '/up', ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->assertNull($err);
        $this->assertSame(200, $res['status'] ?? null);
        $landed = $this->at('other');
        $this->assertCount(1, $landed);
        $this->assertSame(self::$bases['declared'], $landed[0]['origin']);
        foreach (self::apiHeaders() as $name => $value) {
            $this->assertSame($value, $landed[0]['headers'][$name] ?? null, $name);
        }
    }

    public static function elsewhere(): array
    {
        return [
            'another host than the declared server' => ['/up-other', 'declared'],
            'a point that declares none' => ['/up', []],
            'no point' => ['/up', null],
        ];
    }

    /** @dataProvider elsewhere */
    #[DataProvider('elsewhere')]
    public function testRedirectElsewhere(string $path, string|array|null $point): void
    {
        [, $utility, $rootctx] = $this->stack();
        $point = 'declared' === $point ? self::declaring(self::$bases['declared']) : $point;
        [$res, $err] = ($utility->fetcher)(self::ctx($rootctx, $point), self::$bases['api'] . $path,
            ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->assertNull($err);
        $this->assertSame(200, $res['status'] ?? null);
        $landed = $this->at('other');
        $this->assertCount(1, $landed);
        foreach (['authorization', 'x-api-key', 'cookie'] as $name) {
            $this->assertArrayNotHasKey($name, $landed[0]['headers'], $path . ': ' . $name);
        }
        $this->assertSame(self::OPT, $landed[0]['headers']['x-opt'] ?? null);
    }

    // A declared server named by another host than the base's.
    public static function hosts(): array
    {
        return ['to the declared host' => ['/up-other', true], 'to the base host' => ['/up', false]];
    }

    /** @dataProvider hosts */
    #[DataProvider('hosts')]
    public function testRedirectHost(string $path, bool $kept): void
    {
        [, $utility, $rootctx] = $this->stack();
        [$res, $err] = ($utility->fetcher)(self::ctx($rootctx, self::declaring(self::$bases['otherhost'])),
            self::$bases['api'] . $path, ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->assertNull($err);
        $this->assertSame(200, $res['status'] ?? null);
        $landed = $this->at('other');
        $this->assertCount(1, $landed);
        foreach (['authorization', 'x-api-key', 'cookie'] as $name) {
            $this->assertSame($kept, array_key_exists($name, $landed[0]['headers']), $path . ': ' . $name);
        }
    }

    public function testRedirectNotSignedAgain(): void
    {
        [$client, $utility, $rootctx] = $this->stack(['hmac' => null]);
        [$res, $err] = ($utility->fetcher)(self::ctx($rootctx, self::declaring(self::$bases['declared'])),
            self::$bases['api'] . '/up', ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->assertNull($err);
        $this->assertSame(200, $res['status'] ?? null);
        $this->assertSame(1, $client->_hmac['signed']);
        [$api, $other] = [$this->at('api'), $this->at('other')];
        $this->assertNotEmpty($api[0]['headers']['x-hmac'] ?? null);
        $this->assertSame($api[0]['headers']['x-hmac'], $other[0]['headers']['x-hmac'] ?? null);
    }
}
