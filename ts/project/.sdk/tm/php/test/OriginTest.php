<?php
declare(strict_types=1);

// Its own namespace keeps the suite's classes out of the one entity classes share.
namespace ProjectNameOriginSuite;

// ProjectName SDK origin test: the API's credential goes to its own origins,
// and a request to any other is built bare and sent bare. The listeners are
// one child process, which prints every request it is sent; 127.0.0.1 and
// localhost differ as hosts, so as origins.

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
use ProjectNameResult;
use ProjectNameSchema;
use ProjectNameSDK;
use ProjectNameSpec;
use ProjectNameTestRunner;
use ProjectNameUtility;

// A client as the generated constructor leaves it, with the context its
// features were given.
final class Stack
{
    public function __construct(
        public ProjectNameSDK $client,
        public ProjectNameUtility $utility,
        public ProjectNameContext $rootctx,
    ) {
    }

    public function ctx(?array $point = null): ProjectNameContext
    {
        return ($this->utility->make_context)(['point' => $point], $this->rootctx);
    }

    public function feature(string $name): object
    {
        foreach ($this->client->features as $made) {
            if ($name === $made->get_name()) {
                return $made;
            }
        }
        throw new \RuntimeException('no ' . $name . ' feature');
    }

    // A feature's own record, read by name.
    public function state(string $name, string $field): mixed
    {
        $made = $this->feature($name);
        return (new \ReflectionProperty($made, $field))->getValue($made);
    }

    public function signed(): int
    {
        return $this->client->_hmac['signed'] ?? 0;
    }

    public function attempts(): int
    {
        return $this->client->_cost['total']['attempts'] ?? 0;
    }

    public function costSource(): mixed
    {
        return $this->client->_cost['last']['source'] ?? null;
    }
}

class OriginTest extends TestCase
{
    private const KEY = 'APIKEY-canary-k4f8w2';
    private const BEARER = 'BEARER-canary-b7d2x5';
    private const REFRESH = 'REFRESH-canary-r3n6y8';
    private const REFRESHED = 'REFRESHED-canary-t9q1z4';
    private const OPT = 'OPTION-canary-o5h3j7';
    private const COOKIE = 'COOKIE-canary-c2m8l6';
    private const HSECRET = 'HMAC-secret-s6v4p9';
    private const STATED = 'STATED-canary-l1k5m3';
    private const CAPSIG = 'CAPSIG-p9o8i7u6y5';
    private const CAPKEY = 'CAPKEY-q1w2e3/20261230/eu-west-1/s3/request';
    private const CAPTOKEN = 'captok-7';

    // As a store signs a download, plain values beside the secret ones.
    private const SIGNED_LINK = '/file?X-Amz-Algorithm=HMAC-SHA256' .
        '&X-Amz-Credential=CAPKEY-q1w2e3%2F20261230%2Feu-west-1%2Fs3%2Frequest&X-Amz-Expires=3600' .
        '&X-Amz-SignedHeaders=host&X-Amz-Security-Token=' . self::CAPTOKEN . '&X-Amz-Signature=' . self::CAPSIG .
        '&response-content-type=application%2Foctet-stream' .
        '&response-content-disposition=attachment%3B%20filename%3Dtalk.wav';

    private const CREDENTIAL_NAMES = ['authorization', 'cookie', 'x-api-key', 'x-hmac'];

    // PayConex's format, signing into a header of its own.
    private const HMAC_SCHEME = [
        'name' => 'hmac', 'kind' => 'hmac',
        'slot' => ['id' => 'key.id', 'secret' => 'key.secret'],
        'credential' => ['key.id', 'key.secret'],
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

    // The scheme a refreshed token goes to, beside the one that signs.
    private const BEARER_TOKEN = [
        'name' => 'bearer', 'kind' => 'bearer',
        'slot' => ['token' => 'token'],
        'credential' => ['token'],
        'auth' => ['in' => 'header', 'name' => 'Authorization', 'prefix' => 'Bearer'],
    ];

    private const FILES_SERVER = [
        'url' => 'https://eu.files.example.test/v1',
        'template' => 'https://{region}.files.example.test/{version}',
        'variables' => ['region' => 'eu', 'version' => 'v1'],
    ];

    private static mixed $proc = null;
    private static array $pipes = [];
    private static array $bases = [];
    private static array $arrivals = [];
    private static array $signatures = [];
    private static string $pending = '';
    private static int $acks = 0;

    // Each request is printed before it is answered. The token the API sells
    // and the link a store signs are the arguments; a line on stdin resets the
    // state or sets where the API sends what no route of its own answers, and
    // is acknowledged.
    private const SERVER = <<<'SERVER'
        [, $refreshed, $signed] = $argv;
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
        $guarded = 0;
        $move = '';
        $acks = 0;
        $route = function (string $where, string $full, array $headers) use (
            $bases, $refreshed, $signed, &$guarded, &$move
        ): array {
            $path = explode('?', $full)[0];
            $json = ['content-type' => 'application/json'];
            $holds = fn (string $value) => str_contains($full, $value) ||
                [] !== array_filter($headers, fn ($v) => str_contains($v, $value));
            if ('api' === $where) {
                switch ($path) {
                    case '/token':
                        return [200, $json, json_encode(['access_token' => $refreshed])];
                    case '/guarded':
                        // The token a client holds before its first call there is spent.
                        $guarded++;
                        return 1 < $guarded && $holds($refreshed) ? [200, $json, '{"ok":true}'] : [403, $json, '{}'];
                    case '/up':
                        return [307, ['location' => $bases['declared'] . '/landed'], ''];
                    case '/up-other':
                        return [307, ['location' => $bases['otherhost'] . '/landed'], ''];
                    case '/away-back':
                        return [307, ['location' => $bases['otherhost'] . '/back'], ''];
                    case '/signed':
                        return [302, ['location' => $bases['otherhost'] . $signed], ''];
                    case '/created':
                        return [201, $json + ['location' => $bases['otherhost'] . $signed], '{"id":"c1"}'];
                    case '/home':
                    case '/ok':
                        return [200, $json, '{"ok":true}'];
                }
                return '' !== $move ? [307, ['location' => $move], ''] : [200, $json, '{"ok":true}'];
            }
            switch ($path) {
                case '/denied':
                    return [403, $json, '{}'];
                case '/unauthorized':
                    return [401, $json, '{}'];
                case '/hop':
                    return [302, ['location' => $bases['otherhost'] . '/landed'], ''];
                case '/hop-same':
                    return [302, ['location' => '/landed'], ''];
                case '/back':
                    return [307, ['location' => $bases['api'] . '/home'], ''];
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
                    $line = fgets(STDIN);
                    if (false === $line) {
                        exit(0);
                    }
                    [$command, $arg] = array_pad(explode(' ', trim($line), 2), 2, '');
                    if ('reset' === $command) {
                        $guarded = 0;
                        $move = '';
                    } elseif ('move' === $command) {
                        $move = $arg;
                    }
                    fwrite(STDOUT, json_encode(['ack' => ++$acks]) . "\n");
                    fflush(STDOUT);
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
        self::$proc = proc_open([PHP_BINARY, '-r', self::SERVER, self::REFRESHED, self::SIGNED_LINK],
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
        $this->command('reset');
        $this->reset();
    }

    // Reads what the listeners printed, until an acknowledgement past $acked
    // where one is awaited.
    private function drain(int $acked = -1): void
    {
        $deadline = microtime(true) + 10;
        for (;;) {
            $ready = [self::$pipes[1]];
            $none = null;
            $waiting = self::$acks < $acked;
            if (0 < (int)@stream_select($ready, $none, $none, 0, $waiting ? 200000 : 50000)) {
                $piece = fread(self::$pipes[1], 65536);
                if (false !== $piece && '' !== $piece) {
                    self::$pending .= $piece;
                    while (false !== ($at = strpos(self::$pending, "\n"))) {
                        $got = json_decode(substr(self::$pending, 0, $at), true);
                        self::$pending = substr(self::$pending, $at + 1);
                        if (isset($got['ack'])) {
                            self::$acks = $got['ack'];
                            continue;
                        }
                        $got['body'] = base64_decode($got['body']);
                        if ('api' === $got['where'] && isset($got['headers']['x-hmac'])) {
                            self::$signatures[] = $got['headers']['x-hmac'];
                        }
                        self::$arrivals[] = $got;
                    }
                    continue;
                }
            }
            if (!$waiting || $deadline < microtime(true)) {
                return;
            }
        }
    }

    private function command(string $line): void
    {
        fwrite(self::$pipes[0], $line . "\n");
        fflush(self::$pipes[0]);
        $this->drain(self::$acks + 1);
    }

    // Where the API sends any request no route of its own answers.
    private function move(string $url): void
    {
        $this->command('move ' . $url);
    }

    private function all(): array
    {
        $this->drain();
        return self::$arrivals;
    }

    private function reset(): void
    {
        $this->drain();
        self::$arrivals = [];
    }

    private function arrived(string $where): array
    {
        return array_values(array_filter($this->all(), fn ($a) => $where === $a['where']));
    }

    private function refreshed(): int
    {
        return count(array_filter($this->arrived('api'), fn ($a) => '/token' === explode('?', $a['url'])[0]));
    }

    // Wherever the config places the credential: a header, the query or the cookie.
    private static function holds(array $arrival, string $value): bool
    {
        return str_contains($arrival['url'], $value) ||
            [] !== array_filter($arrival['headers'], fn ($v) => str_contains($v, $value));
    }

    // Every canary a request to another origin must not carry, wherever it hides.
    private function leaked(array $arrival): array
    {
        $text = $arrival['url'] . "\n" . $arrival['body'];
        foreach ($arrival['headers'] as $name => $value) {
            $text .= "\n" . $name . ': ' . $value;
        }
        $canaries = array_merge([self::KEY, self::BEARER, self::REFRESH, self::REFRESHED, self::OPT, self::COOKIE,
            self::HSECRET], self::$signatures);
        return array_merge(
            array_values(array_filter($canaries, fn ($c) => str_contains($text, $c))),
            array_values(array_filter(self::CREDENTIAL_NAMES, fn ($n) => array_key_exists($n, $arrival['headers']))));
    }

    private static function set(array ...$schemes): array
    {
        return ['name' => implode('+', array_column($schemes, 'name')), 'scheme' => $schemes,
            'option' => [], 'credential' => []];
    }

    private function needs(string $name): void
    {
        if (!array_key_exists($name, ProjectNameConfig::shared_config()['feature'] ?? [])) {
            $this->markTestSkipped("this SDK was generated without the {$name} feature");
        }
    }

    // A client as the generated constructor leaves it: the options table, the
    // clean registry, the check of a bare request in front of the transport,
    // and the features' wrappers over it, in the order given.
    private function stack(array $features = [], ?callable $base = null, ?callable $wrap = null,
        array $options = [], ?array $set = null, bool $testmode = false): Stack
    {
        // The constructor is given each feature on; its options go to the init
        // below, as a project's model would give them.
        $fmap = [];
        foreach ($features as $name => $fopts) {
            $this->needs($name);
            $fmap[$name] = ['active' => true];
        }
        // Auth is off where no feature supplies the credential, which this SDK may
        // require, and on in the table the features read.
        $options = array_merge([
            'base' => self::$bases['api'],
            'headers' => ['x-opt' => self::OPT, 'cookie' => 'origin-probe=' . self::COOKIE],
            'feature' => $fmap,
            'auth' => ['active' => array_key_exists('secrets', $fmap)],
        ], $options);
        $client = new ProjectNameSDK(ProjectNameTestRunner::atPath(ProjectNameTestRunner::signed($options)));
        $utility = $client->get_utility();
        $utility->fetcher = ProjectNameOrigin::bareGuard($base ?? [ProjectNameFetcher::class, 'call']);

        $table = $client->get_root_ctx()->optable;
        $table[ProjectNameOption::derived('set')['slot']] = $set ?? self::set(self::HMAC_SCHEME);
        $table[ProjectNameOption::derived('testmode')['slot']] = $testmode;
        $table[ProjectNameOption::entry('auth.active')['slot']] = true;
        $table[ProjectNameOption::derived('server')['slot']] = ['base' => true,
            'variable' => ProjectNameTestRunner::walk($options, 'server.variable')];
        $table[ProjectNameOption::entry('key.id')['slot']] = self::KEY;
        $table[ProjectNameOption::entry('key.secret')['slot']] = self::HSECRET;

        $rootctx = ($utility->make_context)(['client' => $client, 'utility' => $utility, 'optable' => $table],
            $client->get_root_ctx());
        foreach ([self::KEY, self::HSECRET, 'origin-probe=' . self::COOKIE] as $value) {
            ($utility->clean_add)($rootctx, $value);
        }
        $stack = new Stack($client, $utility, $rootctx);
        foreach ($features as $name => $fopts) {
            $stack->feature($name)->init($rootctx, array_merge(['active' => true], $fopts ?? []));
        }
        if (null !== $wrap) {
            $utility->fetcher = $wrap($utility->fetcher);
        }
        return $stack;
    }

    // What the pipeline gives an API request before the transport.
    private static function apiHeaders(): array
    {
        return ['authorization' => 'Bearer ' . self::BEARER, 'x-api-key' => self::KEY, 'x-opt' => self::OPT,
            'cookie' => 'origin-probe=' . self::COOKIE];
    }

    private static function statedHeaders(): array
    {
        return ['content-type' => 'application/octet-stream', 'range' => 'bytes=0-9'];
    }

    private static function response(int $status, array $headers = []): array
    {
        return ['status' => $status, 'statusText' => 'X', 'headers' => $headers, 'json' => fn () => [],
            'body' => '{}'];
    }

    // An answer that prices itself, from no origin.
    private static function answer(): array
    {
        return self::response(200, ['content-type' => 'application/json', 'x-cost' => '5']);
    }

    private function skipWithoutAuth(): void
    {
        $options = ProjectNameTestRunner::atHome(ProjectNameConfig::shared_config()['options'] ?? []);
        if (null === (is_array($options) ? ($options['auth'] ?? null) : null)) {
            $this->markTestSkipped("this SDK's config declares no auth, so its secrets feature refreshes no token");
        }
    }

    private function refused(string $label, mixed $err, string $word, string ...$values): void
    {
        $this->assertInstanceOf(ProjectNameError::class, $err, $label . ': not refused');
        $this->assertSame('binary_link_refused', $err->sdk_code, $label . ': ' . $err->getMessage());
        $this->assertStringContainsString($word, $err->getMessage(), $label);
        foreach ($values as $value) {
            $this->assertStringNotContainsString($value, $err->getMessage(), $label . ': the refusal names a value');
        }
    }

    private function ok(string $label, mixed $res, mixed $err, int $status = 200): void
    {
        $this->assertNull($err, $label . ': ' . ($err instanceof \Throwable ? $err->getMessage() : ''));
        $this->assertSame($status, $res['status'] ?? null, $label);
    }

    // --- apiOrigin -----------------------------------------------------------------

    public function testApiOriginBase(): void
    {
        $ctx = $this->stack(options: ['base' => 'https://api.example.test/v1'])->ctx();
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
        $s = $this->stack(options: ['base' => 'https://api.example.test']);
        $point = ['servers' => [['url' => 'https://upload.example.test/api/2.0'],
            ['url' => 'https://{region}.example.test']]];
        $this->assertTrue(ProjectNameOrigin::apiOrigin($s->ctx($point), 'https://upload.example.test/x'));
        foreach ([[], null] as $other) {
            $this->assertFalse(ProjectNameOrigin::apiOrigin($s->ctx($other), 'https://upload.example.test/x'),
                "another point's server is the API's");
        }
        $this->assertFalse(ProjectNameOrigin::apiOrigin($s->ctx($point), 'http://upload.example.test/x'));
        $this->assertFalse(ProjectNameOrigin::apiOrigin($s->ctx($point), 'https://{region}.example.test/x'),
            'a server still naming a variable names an origin');
    }

    public function testApiOriginLink(): void
    {
        $ctx = $this->stack(options: ['base' => 'https://api.example.test'])->ctx();
        $link = ['origins' => ['https://files.example.test']];
        $this->assertTrue(ProjectNameOrigin::apiOrigin($ctx, 'https://files.example.test/f/1', $link));
        $this->assertFalse(ProjectNameOrigin::apiOrigin($ctx, 'https://files.example.test/f/1'));
        $this->assertFalse(ProjectNameOrigin::apiOrigin($ctx, 'https://files.example.test/f/1', ['origins' => []]));
        $this->assertFalse(ProjectNameOrigin::apiOrigin($ctx, 'https://files.example.test:444/f/1', $link));
    }

    public function testApiOriginNoBase(): void
    {
        $s = $this->stack(options: ['base' => '']);
        $this->assertFalse(ProjectNameOrigin::apiOrigin($s->ctx(), self::$bases['api'] . '/x'),
            'an empty base names an origin');
        $this->assertFalse(ProjectNameOrigin::apiOrigin($s->ctx(['servers' => [['url' => '/relative']]]),
            self::$bases['api'] . '/x'), 'a relative server names an origin');
    }

    public function testApiOriginDirectWithoutBase(): void
    {
        $ctx = $this->stack(options: ['base' => ''])->ctx();
        $ctx->out['direct'] = ['path' => self::$bases['otherhost'] . '/direct', 'query' => []];
        $this->assertTrue(ProjectNameOrigin::apiOrigin($ctx, self::$bases['otherhost'] . '/elsewhere'),
            'without a base, the URL direct() was given is not the API\'s');
        $this->assertFalse(ProjectNameOrigin::apiOrigin($ctx, self::$bases['api'] . '/elsewhere'));
        $based = $this->stack(options: ['base' => self::$bases['api']])->ctx();
        $based->out['direct'] = ['path' => self::$bases['otherhost'] . '/direct', 'query' => []];
        $this->assertFalse(ProjectNameOrigin::apiOrigin($based, self::$bases['otherhost'] . '/elsewhere'),
            'with a base, the URL direct() was given is the API\'s');
    }

    public function testTrustHolds(): void
    {
        $s = $this->stack(options: ['base' => 'https://api.example.test']);
        [$api, $files, $moved] = ['https://api.example.test/x', 'https://files.example.test/f',
            'https://eu.example.test/x'];
        $bare = ProjectNameOrigin::markBare($files, ['headers' => []]);
        $declared = ['servers' => [['url' => 'https://files.example.test']]];
        foreach ([
            [$api, $api, [], null, true], [$files, $api, [], null, false],
            ['http://api.example.test/x', $api, [], null, false],
            // A chain that comes back, and a server that the operation declares.
            [$api, $files, [], null, true], [$files, $api, [], $declared, true],
            // A request that a feature sent elsewhere, credentials and all.
            [$moved, $moved, [], null, true], [$files, $moved, [], null, false],
            [$files, $files, $bare, null, false], [$api, $files, $bare, null, true],
        ] as $i => [$url, $first, $def, $point, $held]) {
            $this->assertSame($held, ProjectNameOrigin::trustHolds($s->ctx($point), $url, $first, $def),
                'row ' . $i . ': ' . $url . ' after ' . $first);
        }
    }

    // --- a server a point declares, as the client reaches it ----------------------

    private function serverUrl(Stack $s, array $server, string $url, string ...$missing): void
    {
        $this->assertSame(['url' => $url, 'missing' => $missing], ProjectNameOrigin::serverUrl($s->ctx(), $server),
            json_encode($server));
    }

    private static function variables(array $variable, array $over = []): array
    {
        return array_merge(['server' => ['variable' => $variable]], $over);
    }

    public function testServerVariables(): void
    {
        $this->serverUrl($this->stack(), self::FILES_SERVER, 'https://eu.files.example.test/v1');
        $given = $this->stack(options: self::variables(['region' => 'us', 'other' => 'x']));
        $this->serverUrl($given, self::FILES_SERVER, 'https://us.files.example.test/v1');
        // Without the template, only a variable the URL still names can be given.
        $this->serverUrl($given, ['url' => self::FILES_SERVER['url'], 'variables' => self::FILES_SERVER['variables']],
            'https://eu.files.example.test/v1');
    }

    public function testServerMissing(): void
    {
        $open = ['url' => 'https://{tenant}.example.test', 'variables' => []];
        $this->serverUrl($this->stack(), $open, 'https://{tenant}.example.test', 'tenant');
        $this->serverUrl($this->stack(testmode: true), $open, 'https://test-tenant.example.test');
    }

    public function testServerRelative(): void
    {
        $s = $this->stack(options: ['base' => 'https://api.example.test/v2/']);
        $this->serverUrl($s, ['url' => '/upload'], 'https://api.example.test/upload');
        $this->serverUrl($s, ['url' => 'upload'], 'https://api.example.test/v2/upload');
        $this->serverUrl($s, ['url' => '/open?next=https://files.example.test/a'],
            'https://api.example.test/open?next=https://files.example.test/a');
        $bare = $this->stack(options: ['base' => 'https://api.example.test/v2']);
        $this->serverUrl($bare, ['url' => '?version=2'], 'https://api.example.test/v2?version=2');
    }

    public function testServerOriginVariable(): void
    {
        $lead = ['url' => 'https://files.example.test/files', 'template' => '{origin}/files',
            'variables' => ['origin' => 'files.example.test']];
        $plain = $this->stack();
        $this->serverUrl($plain, $lead, 'https://files.example.test/files');
        $this->serverUrl($this->stack(options: self::variables(['origin' => 'http://localhost:9000'])), $lead,
            'http://localhost:9000/files');
        $this->serverUrl($this->stack(options: self::variables(['host' => 'eu.example.test:8443'],
            ['base' => 'https://api.example.test/v2/'])), ['url' => '{host}/v1'], 'https://eu.example.test:8443/v1');
        $this->serverUrl($this->stack(options: self::variables(['host' => '/up'],
            ['base' => 'https://api.example.test/v2/'])), ['url' => '{host}/v1'], 'https://api.example.test/up/v1');
        $this->serverUrl($plain, ['url' => '{host}/v1'], '{host}/v1', 'host');
    }

    public function testServerHyphenName(): void
    {
        $box = ['url' => 'https://upload.box.test/api/2.0', 'template' => 'https://{box-upload-server}/api/2.0',
            'variables' => ['box-upload-server' => 'upload.box.test']];
        $plain = $this->stack();
        $this->serverUrl($plain, $box, 'https://upload.box.test/api/2.0');
        $this->serverUrl($this->stack(options: self::variables(['box-upload-server' => 'eu.box.test'])), $box,
            'https://eu.box.test/api/2.0');
        $this->serverUrl($plain, ['url' => 'https://{tenant-id}.example.test'], 'https://{tenant-id}.example.test',
            'tenant-id');
    }

    public function testServerAsFilled(): void
    {
        $given = $this->stack(options: self::variables(['region' => 'us'], ['base' => 'https://api.example.test']));
        $point = ['servers' => [self::FILES_SERVER]];
        $this->assertTrue(ProjectNameOrigin::apiOrigin($given->ctx($point), 'https://us.files.example.test/f'));
        $this->assertFalse(ProjectNameOrigin::apiOrigin($given->ctx($point), 'https://eu.files.example.test/f'),
            'the server at its default is the API\'s where the caller filled it');
        $open = $this->stack(options: ['base' => 'https://api.example.test']);
        $this->assertFalse(ProjectNameOrigin::apiOrigin(
            $open->ctx(['servers' => [['url' => 'https://{tenant}.example.test']]]), 'https://acme.example.test/f'),
            'a server with a variable missing names an origin');
    }

    // --- a bare request -----------------------------------------------------------

    private function signedStack(array $statuses = [403]): Stack
    {
        $this->skipWithoutAuth();
        return $this->stack(features: [
            'hmac' => null,
            'secrets' => ['exchange' => ['active' => true, 'url' => self::$bases['api'] . '/token',
                'statuses' => $statuses, 'refresh' => self::REFRESH]],
        ], set: self::set(self::HMAC_SCHEME, self::BEARER_TOKEN));
    }

    // The chain refreshes the scheme's first token as it resolves, at the first call.
    private function resolved(Stack $s): void
    {
        [$res, $err] = ($s->utility->fetcher)($s->ctx(), self::$bases['api'] . '/ok',
            ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->ok('resolve', $res, $err);
        $this->reset();
    }

    public function testBareControl(): void
    {
        $s = $this->signedStack();
        $this->resolved($s);
        [$res, $err] = ($s->utility->fetcher)($s->ctx(), self::$bases['api'] . '/guarded',
            ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->ok('the API refused its own credential', $res, $err);
        $this->assertSame(1, $this->refreshed(), 'tokens refreshed');
        $guarded = array_values(array_filter($this->arrived('api'), fn ($a) => '/guarded' === explode('?', $a['url'])[0]));
        $this->assertCount(2, $guarded);
        $this->assertTrue(self::holds($guarded[1], self::REFRESHED), 'the refreshed token was not sent again');
        foreach ($guarded as $a) {
            $this->assertNotEmpty($a['headers']['x-hmac'] ?? null, 'the API was not sent a signature');
            $this->assertSame(self::OPT, $a['headers']['x-opt'] ?? null);
        }
    }

    public function testBareOther(): void
    {
        $s = $this->signedStack();
        $this->resolved($s);
        ($s->utility->fetcher)($s->ctx(), self::$bases['api'] . '/guarded',
            ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->assertSame(1, $this->refreshed(), 'tokens refreshed');
        $count = $s->signed();
        $this->reset();

        foreach ([['GET', '/denied', 403], ['PUT', '/denied', 403], ['GET', '/unauthorized', 401],
            ['HEAD', '/landed', 200]] as [$method, $path, $status]) {
            $spec = ['method' => $method, 'headers' => self::statedHeaders()];
            if ('PUT' === $method) {
                $spec['body'] = 'BYTES';
            }
            [$res, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . $path, $spec);
            $this->ok($method . ' ' . $path, $res, $err, $status);
        }
        $this->assertSame(0, $this->refreshed(), 'a refusal from another origin refreshed a token');
        $this->assertSame($count, $s->signed(), 'a request to another origin was signed');
        $this->assertCount(0, $this->arrived('api'));
        $this->assertCount(4, $this->arrived('other'));
        foreach ($this->arrived('other') as $a) {
            $this->assertSame([], $this->leaked($a), $a['method'] . ' ' . $a['url']);
            $this->assertSame('bytes=0-9', $a['headers']['range'] ?? null);
            $this->assertSame('application/octet-stream', $a['headers']['content-type'] ?? null);
            $this->assertNotSame(ProjectNameFetcher::DEFAULT_USER_AGENT, $a['headers']['user-agent'] ?? null,
                "sent the SDK's user agent");
        }
    }

    public function testBareStated(): void
    {
        $s = $this->stack(features: ['hmac' => null]);
        $ctx = $s->ctx();
        $this->assertFalse(($s->utility->clean_secret)($ctx, 'x-note', 'Token ' . self::STATED),
            'the stated credential was a secret before it was stated');
        [$res, $err] = ProjectNameFetcher::bareRequest($ctx, self::$bases['declared'] . '/landed', [
            'method' => 'GET', 'headers' => ['authorization' => 'Token ' . self::STATED, 'x-amz-meta-note' => 'kept']]);
        $this->ok('stated', $res, $err);
        $other = $this->arrived('other');
        $this->assertCount(1, $other);
        $this->assertSame('Token ' . self::STATED, $other[0]['headers']['authorization'] ?? null);
        $this->assertSame('kept', $other[0]['headers']['x-amz-meta-note'] ?? null);
        $this->assertArrayNotHasKey('x-hmac', $other[0]['headers']);
        $this->assertTrue(($s->utility->clean_secret)($ctx, 'x-note', 'Token ' . self::STATED),
            'the stated credential is not masked');
        $this->assertStringNotContainsString(self::STATED,
            json_encode(($s->utility->clean)($ctx, ['note' => 'the token is ' . self::STATED])));
        $this->assertFalse(($s->utility->clean_secret)($s->ctx(), 'x-note', 'Token ' . self::STATED),
            'a later call masks what this one stated');
        $this->assertSame([], array_filter($s->rootctx->cleancfg->values,
            fn (string $value): bool => str_contains($value, self::STATED)), 'the client kept the stated credential');
    }

    public function testRedirectNamed(): void
    {
        $s = $this->stack();
        $kept = $s->rootctx->cleancfg->values;
        $seen = implode(' ', ['CAPSIG', self::CAPSIG, self::CAPKEY, self::CAPTOKEN,
            self::$bases['otherhost'] . self::SIGNED_LINK]);
        $hidden = 'CAPSIG' . str_repeat(' [redacted]', 4);
        $plain = 'host 3600 application/octet-stream attachment; filename=talk.wav';

        $download = $s->ctx();
        [$res, $err] = ($s->utility->fetcher)($download, self::$bases['api'] . '/signed', ['method' => 'GET',
            'headers' => self::apiHeaders(),
            'transfer' => new \ArrayObject(['slot' => 'file', 'direction' => 'read'])]);
        $this->ok('signed', $res, $err);
        $this->assertCount(1, $this->arrived('other'));
        $this->assertSame($hidden, ($s->utility->clean)($download, $seen));
        $this->assertSame($plain, ($s->utility->clean)($download, $plain));

        // An answer that names a resource there, as the create of an upload session does.
        $create = $s->ctx([]);
        $create->spec = new ProjectNameSpec(['base' => self::$bases['api'], 'path' => 'created', 'method' => 'POST']);
        $create->result = new ProjectNameResult([]);
        [$response, $err] = ($s->utility->make_request)($create);
        $this->assertNull($err);
        $this->assertSame(201, $response->status);
        $this->assertSame($hidden, ($s->utility->clean)($create, $seen));
        $this->assertSame($plain, ($s->utility->clean)($create, $plain));

        $this->assertSame($kept, $s->rootctx->cleancfg->values);
        $this->assertSame($seen, ($s->utility->clean)($s->ctx(), $seen));
    }

    public function testBareRedirected(): void
    {
        $s = $this->stack(features: ['hmac' => null]);
        $count = $s->signed();
        foreach (['/hop-same', '/hop'] as $path) {
            [$res, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . $path,
                ['method' => 'GET', 'headers' => ['authorization' => 'Token ' . self::STATED]]);
            $this->ok($path, $res, $err);
        }
        $this->assertSame($count, $s->signed(), 'a hop of a bare request was signed');
        $this->assertSame([
            self::$bases['declared'] . '/hop-same Token ' . self::STATED,
            self::$bases['declared'] . '/landed Token ' . self::STATED,
            self::$bases['declared'] . '/hop Token ' . self::STATED,
            self::$bases['otherhost'] . '/landed -',
        ], array_map(fn ($a) => $a['origin'] . $a['url'] . ' ' . ($a['headers']['authorization'] ?? '-'),
            $this->arrived('other')));
        foreach ($this->arrived('other') as $a) {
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
            'adds, as a number' => [$headed(fn (array $h) => $h + ['x-added' => 99999]), 'x-added'],
            'adds, as a list' => [$headed(fn (array $h) => $h + ['x-added' => ['added-value', 'b']]), 'x-added'],
            'changes' => [$headed(fn (array $h) => array_merge($h, ['range' => 'bytes=0-99999'])), 'range'],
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
        $s = $this->stack(features: $features, wrap: $wrap);
        foreach (['GET', 'HEAD', 'PUT'] as $method) {
            $spec = ['method' => $method, 'headers' => self::statedHeaders()];
            if ('PUT' === $method) {
                $spec['body'] = 'BYTES';
            }
            [, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . '/landed', $spec);
            $this->refused($label . ' ' . $method, $err, $name, 'added-value', '99999');
        }
        $this->assertCount(0, $this->arrived('other'), $label . ': a refused request was sent');
        [$res, $err] = ($s->utility->fetcher)($s->ctx(), self::$bases['api'] . '/ok',
            ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->ok($label . ': the wrapper broke an API request', $res, $err);
        $this->assertCount(1, $this->arrived('api'));
    }

    public function testBareMoved(): void
    {
        $moved = fn (callable $inner) => fn (ProjectNameContext $ctx, string $url, array $fetchdef): array =>
            $inner($ctx, self::$bases['otherhost'] . '/moved', $fetchdef);
        $posted = fn (callable $inner) => fn (ProjectNameContext $ctx, string $url, array $fetchdef): array =>
            $inner($ctx, $url, array_merge($fetchdef, ['method' => 'POST']));
        foreach (['moves' => [$moved, 'URL'], 'posts' => [$posted, 'method']] as $label => [$wrap, $word]) {
            $this->reset();
            $s = $this->stack(wrap: $wrap);
            [, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . '/landed',
                ['method' => 'GET']);
            $this->refused($label, $err, $word);
            $this->assertCount(0, $this->all(), $label . ': a refused request was sent');
        }
    }

    public function testBareRebuilt(): void
    {
        $rebuilt = fn (callable $inner) => fn (ProjectNameContext $ctx, string $url, array $fetchdef): array =>
            $inner($ctx, $url, ['method' => $fetchdef['method'], 'headers' => $fetchdef['headers']]);
        $added = fn (callable $inner) => fn (ProjectNameContext $ctx, string $url, array $fetchdef): array =>
            $inner($ctx, $url, ['method' => $fetchdef['method'],
                'headers' => $fetchdef['headers'] + ['authorization' => 'Bearer ' . self::BEARER]]);
        $features = fn () => [
            'hmac' => null,
            'secrets' => ['exchange' => ['active' => true, 'url' => self::$bases['api'] . '/token',
                'statuses' => [401, 403]]],
        ];

        $s = $this->stack(features: $features(), wrap: $rebuilt, set: self::set(self::HMAC_SCHEME, self::BEARER_TOKEN));
        $ctx = $s->ctx();
        [$res, $err] = ProjectNameFetcher::bareRequest($ctx, self::$bases['declared'] . '/unauthorized',
            ['method' => 'GET', 'headers' => ['range' => 'bytes=0-9']]);
        $this->ok('rebuilt', $res, $err, 401);
        $this->assertSame(0, $s->signed(), 'a request to another origin was signed');
        $this->assertSame(0, $this->refreshed(), 'a refusal from another origin refreshed a token');
        $other = $this->arrived('other');
        $this->assertCount(1, $other);
        $this->assertSame([], $this->leaked($other[0]));
        $this->assertSame('bytes=0-9', $other[0]['headers']['range'] ?? null);
        $this->assertSame([], $ctx->out['bare'] ?? null, 'the call holds a request it sent');

        $this->reset();
        $u = $this->stack(features: $features(), wrap: $added, set: self::set(self::HMAC_SCHEME, self::BEARER_TOKEN));
        [, $err] = ProjectNameFetcher::bareRequest($u->ctx(), self::$bases['declared'] . '/landed',
            ['method' => 'GET']);
        $this->refused('added', $err, 'authorization', self::BEARER);
        $this->assertCount(0, $this->all(), 'a refused request was sent');
    }

    public function testBareRebuiltMoved(): void
    {
        $moves = [
            'adds a query' => fn (string $url): string => $url . '?added=1',
            'another host' => fn (string $url): string => self::$bases['otherhost'] . '/moved',
        ];
        foreach ($moves as $label => $move) {
            foreach ([[], ['authorization' => 'Bearer ' . self::BEARER]] as $added) {
                $this->reset();
                $wrap = fn (callable $inner) => fn (ProjectNameContext $ctx, string $url, array $fetchdef): array =>
                    $inner($ctx, $move($url), ['method' => $fetchdef['method'],
                        'headers' => $fetchdef['headers'] + $added]);
                $s = $this->stack(features: [
                    'hmac' => null,
                    'secrets' => ['exchange' => ['active' => true, 'url' => self::$bases['api'] . '/token',
                        'statuses' => [401, 403]]],
                ], wrap: $wrap, set: self::set(self::HMAC_SCHEME, self::BEARER_TOKEN));
                [, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . '/landed',
                    ['method' => 'GET']);
                $this->refused($label, $err, 'URL', self::BEARER);
                $this->assertSame(0, $s->signed(), $label . ': a request to another origin was signed');
                $this->assertCount(0, $this->all(), $label . ': a refused request was sent');
            }
        }
    }

    public function testBareBesideApi(): void
    {
        $wrap = fn (callable $inner) => function (ProjectNameContext $ctx, string $url, array $fetchdef) use ($inner): array {
            [$own, $err] = $inner($ctx, self::$bases['api'] . '/ok', ['method' => 'GET', 'headers' => []]);
            $this->ok('the API request beside it', $own, $err);
            return $inner($ctx, $url, $fetchdef);
        };
        $s = $this->stack(features: ['hmac' => null], wrap: $wrap);
        [$res, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . '/landed',
            ['method' => 'GET']);
        $this->ok('bare', $res, $err);
        $this->assertSame([['api', '/ok', true], ['other', '/landed', false]],
            array_map(fn ($a) => [$a['where'], $a['url'], isset($a['headers']['x-hmac'])], $this->all()));
    }

    public function testBareUncounted(): void
    {
        $sent = new \ArrayObject();
        $answer = function (ProjectNameContext $ctx, string $url, array $fetchdef) use ($sent): array {
            $sent[] = (isset($fetchdef['bare']) ? 'bare ' : 'api ') . $url;
            return [self::answer(), null];
        };
        $s = $this->stack(base: $answer, features: [
            'cost' => ['header' => 'x-cost'],
            'ratelimit' => ['rate' => 100, 'burst' => 3],
            'cache' => ['ttl' => 10000],
        ]);
        for ($i = 0; $i < 2; $i++) {
            [$res, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . '/file',
                ['method' => 'GET']);
            $this->ok('bare', $res, $err);
        }
        $file = 'bare ' . self::$bases['declared'] . '/file';
        $this->assertSame([$file, $file], $sent->getArrayCopy());
        $this->assertSame(0, $s->attempts(), 'cost counted a bare request');
        $this->assertNull($s->client->_cost['last'] ?? null, 'cost recorded a bare request');
        $this->assertSame(3.0, $s->state('ratelimit', 'tokens'), 'ratelimit spent a token on a bare request');
        $this->assertCount(0, $s->state('cache', 'store'), "cache stored a bare request's answer");

        for ($i = 0; $i < 2; $i++) {
            [$res, $err] = ($s->utility->fetcher)($s->ctx(), self::$bases['api'] . '/ok',
                ['method' => 'GET', 'headers' => self::apiHeaders()]);
            $this->ok('api', $res, $err);
        }
        $this->assertSame(['api ' . self::$bases['api'] . '/ok'], array_slice($sent->getArrayCopy(), 2));
        $this->assertSame(1, $s->attempts());
        $this->assertSame('header', $s->costSource());
        $this->assertLessThan(3.0, $s->state('ratelimit', 'tokens'), 'ratelimit spent no token on an API request');
        $this->assertCount(1, $s->state('cache', 'store'), 'cache did not store an API answer');
    }

    public function testBareRespelled(): void
    {
        $respelled = fn (callable $inner) => fn (ProjectNameContext $ctx, string $url, array $fetchdef): array =>
            $inner($ctx, $url, array_merge($fetchdef,
                ['headers' => $fetchdef['headers'] + ['Authorization' => 'Bearer ' . self::BEARER]]));
        $s = $this->stack(wrap: $respelled);
        [, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . '/landed',
            ['method' => 'GET', 'headers' => ['authorization' => 'Token ' . self::STATED]]);
        $this->refused('respelled', $err, 'authorization', self::BEARER, self::STATED);
        $this->assertCount(0, $this->arrived('other'), 'a refused request was sent');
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
        $s = $this->stack(wrap: $wrap);
        [, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . '/landed',
            ['method' => 'GET', 'headers' => self::statedHeaders()]);
        $this->refused($label, $err, 'authorization', self::BEARER);
        $this->assertCount(0, $this->arrived('other'), $label . ': a refused request was sent');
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
        $s = $this->stack(wrap: $wrap);
        [, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . '/landed',
            ['method' => 'GET']);
        $this->refused($label, $err, 'cannot be read', self::BEARER);
        $this->assertCount(0, $this->arrived('other'), $label . ': a refused request was sent');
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
        $ctx = $this->stack()->ctx();
        [$res, $err] = ProjectNameFetcher::bareRequest($ctx, self::$bases['declared'] . '/landed', [
            'method' => 'PUT', 'headers' => ['content-type' => 'application/octet-stream'], 'body' => $body($ctx)]);
        $this->ok('stream', $res, $err);
        $other = $this->arrived('other');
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
            return [self::response(403, ['content-type' => 'application/json']), null];
        };
        if ('secrets' === $name) {
            $fopts['exchange']['url'] = self::$bases['api'] . '/token';
        }
        $s = $this->stack(features: [$name => $fopts], base: $recorder);
        [$res, $err] = ProjectNameFetcher::bareRequest($s->ctx(), self::$bases['declared'] . '/denied',
            ['method' => 'GET', 'headers' => self::statedHeaders()]);
        $this->ok($name, $res, $err, 403);
        $this->assertCount(1, $sent, $name . ': sent ' . count($sent) . ' times');
        $this->assertSame(self::statedHeaders(), $sent[0]['headers']);
        $this->assertTrue(ProjectNameOrigin::isBare($sent[0]), $name . ': no longer bare');
        $this->assertSame('omit', $sent[0]['credentials'] ?? null);
    }

    // --- the redirect loop asks apiOrigin -----------------------------------------

    private static function declaring(string $server): array
    {
        return ['servers' => [['url' => $server . '/api/2.0']]];
    }

    public function testRedirectDeclared(): void
    {
        $s = $this->stack();
        [$res, $err] = ProjectNameFetcher::call($s->ctx(self::declaring(self::$bases['declared'])),
            self::$bases['api'] . '/up', ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->ok('declared', $res, $err);
        $landed = $this->arrived('other');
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
        $s = $this->stack();
        $point = 'declared' === $point ? self::declaring(self::$bases['declared']) : $point;
        [$res, $err] = ProjectNameFetcher::call($s->ctx($point), self::$bases['api'] . $path,
            ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->ok($path, $res, $err);
        $landed = $this->arrived('other');
        $this->assertCount(1, $landed);
        foreach (['authorization', 'x-api-key', 'cookie'] as $name) {
            $this->assertArrayNotHasKey($name, $landed[0]['headers'], $path . ': carried ' . $name);
        }
        $this->assertSame(self::OPT, $landed[0]['headers']['x-opt'] ?? null);
    }

    public function testRedirectSignedAgain(): void
    {
        $s = $this->stack(features: ['hmac' => null]);
        [$res, $err] = ($s->utility->fetcher)($s->ctx(self::declaring(self::$bases['declared'])),
            self::$bases['api'] . '/up', ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->ok('signed again', $res, $err);
        $this->assertSame(2, $s->signed());
        [$api, $other] = [$this->arrived('api'), $this->arrived('other')];
        $this->assertCount(1, $api);
        $this->assertCount(1, $other);
        $first = $api[0]['headers']['x-hmac'] ?? '';
        $again = $other[0]['headers']['x-hmac'] ?? '';
        $this->assertNotSame('', $first);
        $this->assertNotSame('', $again);
        $this->assertNotSame($first, $again, 'not signed afresh');
    }

    public function testRedirectLeftNeverSigned(): void
    {
        $s = $this->stack(features: ['hmac' => null]);
        [$res, $err] = ($s->utility->fetcher)($s->ctx(self::declaring(self::$bases['declared'])),
            self::$bases['api'] . '/away-back', ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->ok('left', $res, $err);
        $this->assertSame(1, $s->signed());
        $this->assertSame(['api /away-back signed', 'other /back -', 'api /home -'],
            array_map(fn ($a) => $a['where'] . ' ' . $a['url'] . ' ' . (isset($a['headers']['x-hmac']) ? 'signed' : '-'),
                $this->all()));
    }

    public static function priced(): array
    {
        return [
            'a declared server' => ['/up', true, 'header'],
            'another host than the declared server' => ['/up-other', true, 'unit'],
            'a point that declares none' => ['/up', false, 'unit'],
        ];
    }

    /** @dataProvider priced */
    #[DataProvider('priced')]
    public function testRedirectCostPrice(string $path, bool $declares, string $source): void
    {
        $s = $this->stack(features: ['cost' => ['header' => 'x-cost', 'unit' => 1]]);
        $point = $declares ? self::declaring(self::$bases['declared']) : [];
        [$res, $err] = ($s->utility->fetcher)($s->ctx($point), self::$bases['api'] . $path,
            ['method' => 'GET', 'headers' => self::apiHeaders()]);
        $this->ok($path, $res, $err);
        $this->assertSame($source, $s->costSource());
    }

    public function testRedirectCostNoOrigin(): void
    {
        $answer = fn (ProjectNameContext $ctx, string $url, array $fetchdef): array => [self::answer(), null];
        foreach (['', self::$bases['api']] as $base) {
            $s = $this->stack(base: $answer, options: ['base' => $base],
                features: ['cost' => ['header' => 'x-cost', 'unit' => 1]]);
            [$res, $err] = ($s->utility->fetcher)($s->ctx(), '/planet/p01', ['method' => 'GET', 'headers' => []]);
            $this->ok(var_export($base, true), $res, $err);
            $this->assertSame('header', $s->costSource(), var_export($base, true));
        }
    }

    public function testRedirectCostCached(): void
    {
        $s = $this->stack(features: ['cache' => ['ttl' => 10000], 'cost' => ['header' => 'x-cost', 'unit' => 1]]);
        foreach (['stored', 'replayed'] as $round) {
            [$res, $err] = ($s->utility->fetcher)($s->ctx(self::declaring(self::$bases['declared'])),
                self::$bases['api'] . '/up-other', ['method' => 'GET', 'headers' => self::apiHeaders()]);
            $this->ok($round, $res, $err);
            $this->assertSame(self::$bases['otherhost'] . '/landed', $res['url'] ?? null, $round . ': answered by');
            $this->assertSame('unit', $s->costSource(), $round);
        }
        $this->assertCount(1, $s->state('cache', 'store'));
    }

    // --- what a generated client sends to another origin --------------------------

    // The first entity, by name, whose load the config declares at one point with
    // no path parameter, and that point; null where none. A plain load takes no
    // action and gives no bytes.
    private static function load(ProjectNameSDK $client): ?array
    {
        $entities = $client->get_root_ctx()->config['entity'] ?? [];
        ksort($entities);
        foreach ($entities as $name => $entity) {
            $points = $entity['op']['load']['points'] ?? [];
            if (1 !== count($points) || isset($points[0]['select']['$action']) ||
                true === ($points[0]['response']['binary'] ?? null)) {
                continue;
            }
            $params = array_filter($points[0]['parts'] ?? [], fn ($part) => is_string($part) && str_starts_with($part, '{'));
            if ([] === $params) {
                return [(string)$name, $points[0]];
            }
        }
        return null;
    }

    // A client of these options, its auth off unless they say otherwise, whose
    // entity's load declares these servers, and the load itself, which answers the
    // error it raised, if any.
    private function entity(array $options, ?array $servers = null): array
    {
        $client = new ProjectNameSDK(ProjectNameTestRunner::atPath($options + ['auth' => ['active' => false]]));
        $found = self::load($client);
        if (null === $found) {
            $this->markTestSkipped('this SDK has no entity whose load takes no path parameter');
        }
        [$name, $point] = $found;
        if (null !== $servers) {
            // The client reads its own copy of the config.
            $rootctx = $client->get_root_ctx();
            $config = $rootctx->config;
            $config['entity'][$name]['op']['load']['points'] = [array_merge($point, ['servers' => $servers])];
            $rootctx->config = $config;
        }
        return [$client, function () use ($client, $name): ?\Throwable {
            foreach ((new \ReflectionObject($client))->getMethods(\ReflectionMethod::IS_PUBLIC) as $method) {
                if ($method->isStatic() || !ctype_upper($method->name[0]) || 1 < $method->getNumberOfRequiredParameters()) {
                    continue;
                }
                try {
                    $made = $method->invoke($client, null);
                } catch (\Throwable $_e) {
                    continue;
                }
                if (!is_object($made) || !method_exists($made, 'get_name') || $name !== $made->get_name()) {
                    continue;
                }
                try {
                    $made->load([], null);
                    return null;
                } catch (\Throwable $err) {
                    return $err;
                }
            }
            return new \RuntimeException('no accessor for ' . $name);
        }];
    }

    // The options of a client holding a credential its scheme sends as given,
    // where this SDK declares one; else its auth is off.
    private static function credentialed(array $over = []): array
    {
        $options = ['headers' => ['x-opt' => self::OPT, 'cookie' => 'origin-probe=' . self::COOKIE],
            'auth' => ['active' => false]];
        $keyed = false;
        if ([] !== (ProjectNameConfig::shared_config()['sets'] ?? [])) {
            $opts = ProjectNameTestRunner::keyed(ProjectNameTestRunner::credential(self::BEARER),
                ProjectNameTestRunner::RAW);
            if (null !== $opts) {
                $options = array_merge($options, ['auth' => ['active' => true]], $opts);
                $keyed = true;
            }
        }
        return [array_merge($options, $over), $keyed];
    }

    // Whether this SDK's credential is itself a header named Cookie, which the
    // API is then sent in place of the options'.
    private static function replaced(): bool
    {
        $keyed = ProjectNameTestRunner::keyed(ProjectNameTestRunner::credential(self::BEARER),
            ProjectNameTestRunner::RAW);
        $auth = ProjectNameTestRunner::schemeOf($keyed)['auth'] ?? [];
        return !in_array($auth['in'] ?? 'header', ['query', 'cookie'], true)
            && 'cookie' === strtolower($auth['name'] ?? '');
    }

    // The caller's own cookie, beside which the SDK may place its credential's.
    private static function cookieHeld(array $arrival): bool
    {
        return self::replaced() || in_array('origin-probe=' . self::COOKIE, explode('; ', $arrival['headers']['cookie'] ?? ''), true);
    }

    private function skipUnkeyed(bool $keyed): void
    {
        if (!$keyed) {
            $this->markTestSkipped(ProjectNameTestRunner::UNRAW);
        }
    }

    private static function failed(?\Throwable $err): string
    {
        return null === $err ? '' : $err->getMessage();
    }

    public function testClientDirectWithoutBase(): void
    {
        [$options, $keyed] = self::credentialed(['base' => '']);
        $this->skipUnkeyed($keyed);
        $client = new ProjectNameSDK(ProjectNameTestRunner::atPath($options));
        $res = $client->direct(['path' => self::$bases['otherhost'] . '/direct', 'method' => 'GET']);
        $this->assertTrue($res['ok'] ?? null, json_encode($res));
        $got = $this->arrived('other');
        $this->assertCount(0, $this->arrived('api'));
        $this->assertCount(1, $got);
        $this->assertSame(self::$bases['otherhost'], $got[0]['origin']);
        $this->assertTrue(self::holds($got[0], self::BEARER), 'not sent with its credential');
        $this->assertSame(self::OPT, $got[0]['headers']['x-opt'] ?? null);
        $this->assertTrue(self::cookieHeld($got[0]), json_encode($got[0]['headers']));
    }

    public function testClientDirectWithBase(): void
    {
        [$options] = self::credentialed(['base' => self::$bases['api']]);
        $client = new ProjectNameSDK(ProjectNameTestRunner::atPath($options));
        $client->direct(['path' => self::$bases['otherhost'] . '/direct', 'method' => 'GET']);
        $this->assertCount(0, $this->arrived('other'));
        $this->assertCount(1, $this->arrived('api'));
    }

    // Where the SDK places its credential in a header, a redirect carries it.
    private static function headerHeld(array $arrival): bool
    {
        return [] !== array_filter($arrival['headers'], fn ($v) => str_contains($v, self::BEARER));
    }

    public function testClientRedirectDeclared(): void
    {
        [$options, $keyed] = self::credentialed(['base' => self::$bases['api']]);
        $this->skipUnkeyed($keyed);
        [, $load] = $this->entity($options, [['url' => self::$bases['declared']]]);
        $this->move(self::$bases['declared'] . '/landed');
        $err = $load();
        $this->assertNull($err, self::failed($err));
        [$api, $got] = [$this->arrived('api'), $this->arrived('other')];
        if (1 !== count($api) || !self::headerHeld($api[0])) {
            $this->markTestSkipped("this SDK places its credential outside the headers, where a redirect's " .
                'Location replaces it');
        }
        // A redirect to another origin carries no body, and so ends there.
        if ('' !== $api[0]['body']) {
            $this->assertCount(0, $got, json_encode($this->all()));
            return;
        }
        $this->assertCount(1, $got);
        $this->assertSame(self::$bases['declared'] . '/landed', $got[0]['origin'] . $got[0]['url']);
        $this->assertTrue(self::headerHeld($got[0]), 'not carried to the declared server');
        $this->assertTrue(self::cookieHeld($got[0]), json_encode($got[0]['headers']));
        $this->assertSame(self::OPT, $got[0]['headers']['x-opt'] ?? null);
    }

    public function testClientDeclaredServer(): void
    {
        [$options, $keyed] = self::credentialed(self::baseless());
        [, $control] = $this->entity(array_merge($options, ['base' => self::$bases['api']]));
        $err = $control();
        $this->assertNull($err, self::failed($err));
        $path = $this->arrived('api')[0]['url'];
        $this->reset();

        [, $load] = $this->entity($options, [['url' => self::$bases['declared']]]);
        $err = $load();
        $this->assertNull($err, self::failed($err));
        $got = $this->arrived('other');
        $this->assertCount(0, $this->arrived('api'), 'not sent to the declared server');
        $this->assertCount(1, $got);
        $this->assertSame(self::$bases['declared'] . $path, $got[0]['origin'] . $got[0]['url']);
        if ($keyed) {
            $this->assertTrue(self::holds($got[0], self::BEARER), 'sent without its credential');
        }

        $this->reset();
        [, $load] = $this->entity(array_merge($options, ['base' => self::$bases['api']]),
            [['url' => self::$bases['declared']]]);
        $err = $load();
        $this->assertNull($err, self::failed($err));
        $this->assertCount(0, $this->arrived('other'), "the caller's base did not win");
        $this->assertCount(1, $this->arrived('api'));
        $this->assertSame($path, $this->arrived('api')[0]['url']);
    }

    // The server variables the API's own base names and leaves empty, each at test
    // mode's value: a client that gives no base is refused where one is missing.
    private static function ownVariables(array $more = []): array
    {
        $own = ProjectNameConfig::shared_config()['options'] ?? [];
        $base = ProjectNameTestRunner::walk($own, ProjectNameTestRunner::pathOf('base'));
        $held = ProjectNameTestRunner::walk($own, ProjectNameTestRunner::pathOf('server.variable')) ?? [];
        preg_match_all('/\{([A-Za-z0-9_]+)\}/', is_string($base) ? $base : '', $found);
        $names = array_filter($found[1], fn ($name) => in_array($held[$name] ?? null, [null, ''], true));
        return array_merge(array_combine($names, array_map(fn ($name) => 'test-' . $name, $names)), $more);
    }

    // Options that give no base.
    private static function baseless(array $variable = []): array
    {
        $own = self::ownVariables($variable);
        return [] === $own ? [] : self::variables($own);
    }

    // An operation with no route of its own, as a GraphQL one has none, arrives at
    // "/", and at a server's own path without that slash.
    private static function ownRoute(array $arrival): string
    {
        return '/' === $arrival['url'] ? '' : $arrival['url'];
    }

    private function sent(): array
    {
        return array_map(fn ($a) => $a['method'] . ' ' . $a['origin'] . $a['url'], $this->arrived('other'));
    }

    private function required(?\Throwable $err, string $name): void
    {
        $this->assertInstanceOf(ProjectNameError::class, $err, 'not refused for ' . $name);
        $this->assertSame('server_var_required', $err->sdk_code, $err->getMessage());
        $this->assertStringContainsString("'" . $name . "'", $err->getMessage());
        $this->assertStringContainsString(ProjectNameOption::path('server.variable'), $err->getMessage());
    }

    public function testClientServerVariable(): void
    {
        [, $control] = $this->entity(['base' => self::$bases['api']]);
        $err = $control();
        $this->assertNull($err, self::failed($err));
        $arrival = $this->arrived('api')[0];
        $this->reset();

        $servers = [['url' => self::$bases['declared'] . '/{ver}', 'variables' => ['ver' => '']]];
        [, $load] = $this->entity(self::baseless(['ver' => 'v9']), $servers);
        $err = $load();
        $this->assertNull($err, self::failed($err));
        $this->assertSame([$arrival['method'] . ' ' . self::$bases['declared'] . '/v9' . self::ownRoute($arrival)],
            $this->sent());

        $this->reset();
        [, $load] = $this->entity(self::baseless(), $servers);
        $this->required($load(), 'ver');
        $this->assertCount(0, $this->all(), 'a call without its server variable was sent');
    }

    public function testClientServerVariableDefault(): void
    {
        $entry = ProjectNameOption::entry('server.variable');
        if (true !== ($entry['active'] ?? null)) {
            $this->markTestSkipped('this SDK has no server.variable option');
        }
        if ([] !== self::ownVariables()) {
            $this->markTestSkipped("this API's own base names a server variable, so a client that sets none " .
                'is refused');
        }
        $records = new \ReflectionProperty(ProjectNameSchema::class, 'option');
        $prior = ProjectNameSchema::option();
        $changed = $prior;
        $changed['server.variable']['default'] = ['zone' => 'z1'];
        $records->setValue(null, $changed);
        try {
            [, $control] = $this->entity(['base' => self::$bases['api']]);
            $err = $control();
            $this->assertNull($err, self::failed($err));
            $arrival = $this->arrived('api')[0];
            $at = fn (string $zone) => [$arrival['method'] . ' ' . self::$bases['declared'] . '/' . $zone .
                self::ownRoute($arrival)];
            $servers = [['url' => self::$bases['declared'] . '/{zone}', 'variables' => ['zone' => '']]];

            $this->reset();
            [, $load] = $this->entity([], $servers);
            $err = $load();
            $this->assertNull($err, self::failed($err));
            $this->assertSame($at('z1'), $this->sent());

            $this->reset();
            [, $load] = $this->entity(self::baseless(['zone' => 'z2']), $servers);
            $err = $load();
            $this->assertNull($err, self::failed($err));
            $this->assertSame($at('z2'), $this->sent());

            $this->reset();
            [, $load] = $this->entity(self::baseless(['ver' => 'v9']), $servers);
            $this->required($load(), 'zone');
            $this->assertCount(0, $this->all(), 'a call without its server variable was sent');
        } finally {
            $records->setValue(null, $prior);
        }
    }

    public function testClientGuarded(): void
    {
        $sent = new \ArrayObject();
        $mine = function (ProjectNameContext $ctx, string $url, array $fetchdef) use ($sent): array {
            $sent[] = ($fetchdef['credentials'] ?? '') . ' ' . $url . ' ' . json_encode($fetchdef['headers']);
            return [self::response(200, ['content-type' => 'application/json']), null];
        };
        $built = fn () => ProjectNameOrigin::markBare(self::$bases['declared'] . '/file',
            ['method' => 'GET', 'headers' => ['range' => 'bytes=0-9']]);
        $caller = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => self::$bases['api'],
            'auth' => ['active' => false], 'utility' => ['fetcher' => $mine]]));
        foreach ([$caller, ProjectNameSDK::test()] as $client) {
            $utility = $client->get_utility();
            $ctx = ($utility->make_context)(['opname' => 'direct'], $client->get_root_ctx());
            $added = $built();
            $added['headers']['authorization'] = 'Bearer ' . self::BEARER;
            foreach ([[self::$bases['declared'] . '/file', $added], [self::$bases['otherhost'] . '/file', $built()]]
                as [$url, $def]) {
                [, $err] = ($utility->fetcher)($ctx, $url, $def);
                $this->refused($url, $err, '', self::BEARER);
            }
        }
        $this->assertCount(0, $sent);
        $utility = $caller->get_utility();
        $ctx = ($utility->make_context)(['opname' => 'direct'], $caller->get_root_ctx());
        [$res, $err] = ($utility->fetcher)($ctx, self::$bases['declared'] . '/file', $built());
        $this->ok('guarded', $res, $err);
        $this->assertSame(['omit ' . self::$bases['declared'] . '/file {"range":"bytes=0-9"}'],
            $sent->getArrayCopy());
    }

    public static function moves(): array
    {
        return ['from a declared server' => [true], 'from the base' => [false]];
    }

    /** @dataProvider moves */
    #[DataProvider('moves')]
    public function testClientRedirectElsewhere(bool $declares): void
    {
        [$options] = self::credentialed(['base' => self::$bases['api']]);
        $servers = null;
        if ($declares) {
            $servers = [['url' => self::$bases['declared']]];
            $this->move(self::$bases['otherhost'] . '/landed');
        } else {
            $this->move(self::$bases['declared'] . '/landed');
        }
        [, $load] = $this->entity($options, $servers);
        $err = $load();
        $this->assertNull($err, self::failed($err));
        $got = $this->arrived('other');
        // A redirect to another origin carries no body, and so ends there.
        if ('' !== $this->arrived('api')[0]['body']) {
            $this->assertCount(0, $got, json_encode($this->all()));
            return;
        }
        $this->assertCount(1, $got, json_encode($this->all()));
        foreach (['authorization', 'cookie'] as $name) {
            $this->assertArrayNotHasKey($name, $got[0]['headers'], 'carried ' . $name);
        }
        $this->assertFalse(self::holds($got[0], self::BEARER), 'carried the credential');
        $this->assertSame(self::OPT, $got[0]['headers']['x-opt'] ?? null);
    }
}
