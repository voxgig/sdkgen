<?php
declare(strict_types=1);

// Its own namespace keeps the suite's class out of the one entity classes share.
namespace ProjectNameTransferSuite;

// ProjectName SDK transfer test
//
// A file transfer at the fetcher: other origins (a capability URL, uploads,
// bodies sent again) and the connect and idle limits, against local
// listeners. A request that is not a transfer keeps the rule it had. The
// listeners are one child process: PHP serves nothing while it waits.

require_once __DIR__ . '/../projectname_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\Framework\TestCase;
use ProjectNameBinary;
use ProjectNameBinarySourceBase;
use ProjectNameBodyPlan;
use ProjectNameConfig;
use ProjectNameContext;
use ProjectNameError;
use ProjectNameSDK;
use ProjectNameTestRunner;
use ProjectNameTransfer;

class TransferTest extends TestCase
{
    private const SECRET = 'XFER-SECRET-a1s2d3f4';
    private const CAPABILITY = 'CAPSIG-z9x8c7v6';

    private static mixed $proc = null;
    private static array $pipes = [];
    private static array $bases = [];
    private static array $arrivals = [];

    // The API and the other origin print each request before they answer;
    // the listener of limits stalls or trickles by path.
    private const SERVER = <<<'SERVER'
        // Seconds a stalled answer holds its connection, past every limit put
        // against it; nothing waits for it.
        $stall = 10;
        $other = stream_socket_server('tcp://127.0.0.1:0');
        $api = stream_socket_server('tcp://127.0.0.1:0');
        $limits = stream_socket_server('tcp://127.0.0.1:0');
        $port = fn ($s) => (int)explode(':', stream_socket_get_name($s, false))[1];
        $otherbase = 'http://localhost:' . $port($other);
        fwrite(STDOUT, json_encode(['api' => 'http://127.0.0.1:' . $port($api), 'other' => $otherbase,
            'limits' => 'http://127.0.0.1:' . $port($limits)]) . "\n");
        fflush(STDOUT);
        $roles = [(int)$other => 'other', (int)$api => 'api', (int)$limits => 'limits'];
        $servers = [$other, $api, $limits];
        $conns = [];
        $held = [];
        $trickles = [];
        $answer = function ($sock, int $status, array $headers, string $body): void {
            $out = "HTTP/1.1 {$status} X\r\n";
            foreach ($headers + ['content-length' => strlen($body), 'connection' => 'close'] as $k => $v) {
                $out .= "{$k}: {$v}\r\n";
            }
            @fwrite($sock, $out . "\r\n" . $body);
            @fclose($sock);
        };
        $serve = function (array $c) use (&$held, &$trickles, $answer, $otherbase, $stall): void {
            [$sock, $role, $method, $path, $headers, $body] =
                [$c['sock'], $c['role'], $c['method'], $c['path'], $c['headers'], $c['body']];
            if ('limits' === $role) {
                if ('/stall-headers' === $path) {
                    @fwrite($sock, "HTTP/1.1 200 OK\r\ncontent-type: application/octet-stream\r\ncontent-length: 100\r\n\r\n");
                } elseif ('/stall-body' === $path) {
                    @fwrite($sock, "HTTP/1.1 200 OK\r\ncontent-type: application/octet-stream\r\ncontent-length: 100\r\n\r\nabc");
                } elseif ('/trickle' === $path) {
                    @fwrite($sock, "HTTP/1.1 200 OK\r\ncontent-type: application/octet-stream\r\ncontent-length: 8\r\n\r\n");
                    $trickles[] = ['sock' => $sock, 'left' => 8, 'at' => microtime(true) + 0.08];
                    return;
                }
                $held[] = [$sock, microtime(true) + $stall];
                return;
            }
            fwrite(STDOUT, json_encode(['where' => $role, 'method' => $method, 'path' => $path,
                'headers' => $headers, 'body' => base64_encode($body)]) . "\n");
            fflush(STDOUT);
            $route = 'api' === $role ? ([
                '/dl-out' => [302, $otherbase . '/file?sig=' . 'CAPSIG-z9x8c7v6' . '&x=1'],
                '/dl-in' => [302, '/file'],
                '/up-out' => [307, $otherbase . '/up'],
                '/up-in' => [307, '/up-landed'],
            ][explode('?', $path)[0]] ?? null) : null;
            if (null !== $route) {
                $answer($sock, $route[0], ['location' => $route[1]], '');
            } else {
                $answer($sock, 200, ['content-type' => 'application/octet-stream'], 'GET' === $method ? 'BYTES' : '{}');
            }
        };
        for (;;) {
            $read = array_merge([STDIN], $servers, array_map(fn ($c) => $c['sock'],
                array_filter($conns, fn ($c) => !$c['parked'])));
            $none = null;
            $wait = 0.05;
            if (false === @stream_select($read, $none, $none, 0, (int)($wait * 1e6))) {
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
                        $conns[(int)$sock] = ['sock' => $sock, 'role' => $roles[(int)$r], 'buf' => '', 'parked' => false];
                    }
                    continue;
                }
                $c = &$conns[(int)$r];
                $piece = @fread($r, 65536);
                if (false === $piece || ('' === $piece && feof($r))) {
                    @fclose($r);
                    unset($conns[(int)$r]);
                    unset($c);
                    continue;
                }
                $c['buf'] .= $piece;
                $end = strpos($c['buf'], "\r\n\r\n");
                if (false === $end) {
                    unset($c);
                    continue;
                }
                $lines = explode("\r\n", substr($c['buf'], 0, $end));
                [$method, $path] = array_pad(explode(' ', (string)array_shift($lines)), 2, '');
                $headers = [];
                foreach ($lines as $line) {
                    [$k, $v] = array_pad(explode(':', $line, 2), 2, '');
                    $headers[strtolower(trim($k))] = trim($v);
                }
                if ('limits' === $c['role'] && '/stall-upload' === $path) {
                    $c['parked'] = true;
                    $held[] = [$r, microtime(true) + $stall];
                    unset($c);
                    continue;
                }
                $rest = substr($c['buf'], $end + 4);
                if ('chunked' === strtolower($headers['transfer-encoding'] ?? '')) {
                    if (!str_contains($rest, "0\r\n\r\n")) {
                        unset($c);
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
                        unset($c);
                        continue;
                    }
                    $body = substr($rest, 0, $length);
                }
                $done = $c + ['method' => $method, 'path' => $path, 'headers' => $headers, 'body' => $body];
                unset($c);
                unset($conns[(int)$r]);
                $serve($done);
            }
            $now = microtime(true);
            foreach ($trickles as $i => &$t) {
                if ($t['at'] <= $now) {
                    @fwrite($t['sock'], 'x');
                    $t['left']--;
                    $t['at'] = $now + 0.08;
                    if (0 === $t['left']) {
                        @fclose($t['sock']);
                        unset($trickles[$i]);
                    }
                }
            }
            unset($t);
            foreach ($held as $i => [$sock, $until]) {
                if ($until <= $now) {
                    unset($held[$i], $conns[(int)$sock]);
                    @fclose($sock);
                }
            }
        }
        SERVER;

    public static function setUpBeforeClass(): void
    {
        if (!function_exists('proc_open') || !function_exists('curl_init')) {
            return;
        }
        self::$proc = proc_open([PHP_BINARY, '-r', self::SERVER], [0 => ['pipe', 'r'], 1 => ['pipe', 'w']],
            self::$pipes);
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
            $this->markTestSkipped('the listeners run in a child process, and the transport is cURL');
        }
        $this->arrivals();
        self::$arrivals = [];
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
            self::$arrivals[] = $got;
            $ready = [self::$pipes[1]];
        }
        return self::$arrivals;
    }

    private function where(): array
    {
        return array_map(fn ($a) => $a['where'], $this->arrivals());
    }

    private function ctxFor(array $binary = [], array $feature = []): array
    {
        $client = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://127.0.0.1:1', 'auth' => ['active' => false],
            'clean' => ['values' => [self::SECRET]], 'feature' => ['binary' => $binary] + $feature]));
        $utility = $client->get_utility();
        $ctx = ($utility->make_context)(['opname' => 'load', 'client' => $client, 'utility' => $utility],
            $client->get_root_ctx());
        return [$ctx, $utility];
    }

    private static function fetchdef(string $method, ?array $transfer, mixed $body = null,
        ?callable $reopen = null): array
    {
        $def = ['method' => $method, 'headers' => ['authorization' => 'Bearer ' . self::SECRET]];
        if (null !== $transfer) {
            $def['transfer'] = new \ArrayObject($transfer);
        }
        if (null !== $body) {
            $def['body'] = $body;
        }
        if (null !== $reopen) {
            $def['reopen'] = $reopen;
        }
        return $def;
    }

    // A body read as it is sent, from bytes, as an attempt of a body plan is.
    private static function streamed(ProjectNameContext $ctx, string $text): mixed
    {
        return (new ProjectNameBodyPlan([ProjectNameBinary::bytes($text)]))->open($ctx);
    }

    private static function readAll(array $res): string
    {
        if (!isset($res['stream'])) {
            return (string)($res['body'] ?? '');
        }
        $out = '';
        foreach ($res['stream'] as $chunk) {
            $out .= $chunk;
        }
        return $out;
    }

    private function refused(array $tuple): ProjectNameError
    {
        [$res, $err] = $tuple;
        $this->assertNull($res);
        $this->assertInstanceOf(ProjectNameError::class, $err);
        return $err;
    }

    public function test_o1_a_download_follows_to_another_origin_bare_and_masks_the_capability(): void
    {
        [$ctx, $utility] = $this->ctxFor();
        [$res, $err] = ($utility->fetcher)($ctx, self::$bases['api'] . '/dl-out',
            self::fetchdef('GET', ['direction' => 'read']));
        $this->assertNull($err);
        $this->assertSame(200, $res['status']);
        $this->assertSame('BYTES', self::readAll($res));
        $this->assertSame(['api', 'other'], $this->where());
        $this->assertStringNotContainsString(self::SECRET, json_encode(self::$arrivals[1]['headers']));
        $this->assertStringNotContainsString(self::CAPABILITY,
            ($utility->clean)($ctx, 'at ' . self::$bases['other'] . '/file?sig=' . self::CAPABILITY . '&x=1'));
    }

    public function test_o2_a_request_that_is_no_transfer_keeps_its_rule(): void
    {
        [$ctx, $utility] = $this->ctxFor();
        [$res] = ($utility->fetcher)($ctx, self::$bases['api'] . '/dl-out', self::fetchdef('GET', null));
        $this->assertSame(200, $res['status']);
        $this->assertStringContainsString(self::CAPABILITY, ($utility->clean)($ctx, 'sig=' . self::CAPABILITY));
        [$res] = ($utility->fetcher)($ctx, self::$bases['api'] . '/up-out', self::fetchdef('PUT', null, 'UP'));
        $this->assertSame(307, $res['status']);
    }

    // With retry on, where this SDK carries it: it repeats no refusal.
    public function test_o3_an_upload_never_follows_to_another_origin(): void
    {
        [$ctx, $utility] = $this->ctxFor([], isset(ProjectNameConfig::shared_config()['feature']['retry'])
            ? ['retry' => ['active' => true, 'delay' => ['min' => 1]]] : []);
        foreach ([self::fetchdef('PUT', ['direction' => 'write'], 'UP'),
            self::fetchdef('PUT', ['direction' => 'write'], self::streamed($ctx, 'UP')),
            self::fetchdef('PUT', ['direction' => 'read'], 'UP')] as $def) {
            $this->arrivals();
            self::$arrivals = [];
            $err = $this->refused(($utility->fetcher)($ctx, self::$bases['api'] . '/up-out', $def));
            $this->assertSame('binary_redirect_refused', $err->sdk_code);
            $this->assertStringContainsString('an upload never follows a redirect to another origin',
                $err->getMessage());
            $this->assertSame(['api'], $this->where());
        }
    }

    public function test_o4_a_listed_host_takes_the_upload_bare(): void
    {
        [$ctx, $utility] = $this->ctxFor(['hosts' => ['localhost']]);
        [$res, $err] = ($utility->fetcher)($ctx, self::$bases['api'] . '/up-out',
            self::fetchdef('PUT', ['direction' => 'write'], 'UP'));
        $this->assertNull($err);
        $this->assertSame(200, $res['status']);
        $arrivals = $this->arrivals();
        $this->assertSame('UP', $arrivals[1]['body']);
        $this->assertStringNotContainsString(self::SECRET, json_encode($arrivals[1]['headers']));
    }

    public function test_o5_a_stream_without_reopen_is_not_sent_again(): void
    {
        [$ctx, $utility] = $this->ctxFor();
        $err = $this->refused(($utility->fetcher)($ctx, self::$bases['api'] . '/up-in',
            self::fetchdef('PUT', ['direction' => 'write'], self::streamed($ctx, 'UP'))));
        $this->assertStringContainsString('cannot be sent again', $err->getMessage());
        $this->assertCount(1, $this->arrivals());
    }

    public function test_o6_a_stream_with_reopen_is_sent_again_from_it(): void
    {
        [$ctx, $utility] = $this->ctxFor();
        $reopened = 0;
        $reopen = function () use (&$reopened, $ctx) {
            $reopened++;
            return self::streamed($ctx, 'UP');
        };
        [$res, $err] = ($utility->fetcher)($ctx, self::$bases['api'] . '/up-in',
            self::fetchdef('PUT', ['direction' => 'write'], self::streamed($ctx, 'UP'), $reopen));
        $this->assertNull($err);
        $this->assertSame(200, $res['status']);
        $this->assertSame(1, $reopened);
        $arrivals = $this->arrivals();
        $this->assertSame(['UP', 'UP'], array_map(fn ($a) => $a['body'], $arrivals));
        $this->assertStringContainsString(self::SECRET, (string)($arrivals[1]['headers']['authorization'] ?? ''));
    }

    public function test_o7_a_hosts_list_narrows_a_download(): void
    {
        [$ctx, $utility] = $this->ctxFor(['hosts' => ['cdn.example.com']]);
        $err = $this->refused(($utility->fetcher)($ctx, self::$bases['api'] . '/dl-out',
            self::fetchdef('GET', ['direction' => 'read'])));
        $this->assertSame('binary_redirect_refused', $err->sdk_code);
        $this->assertStringNotContainsString(self::CAPABILITY, $err->getMessage());
        $this->assertSame(['api'], $this->where());
    }

    public function test_o8_the_hop_rule(): void
    {
        $hop = function (string $from, string $to, string $way = 'read', array $listed = []): ?string {
            [$ctx] = $this->ctxFor(['hosts' => $listed]);
            return ProjectNameTransfer::hopRefusal($ctx, ['direction' => $way], [], $from, $to);
        };
        $this->assertNull($hop('https://a.test/x', 'https://b.test/y'));
        $this->assertNotNull($hop('https://a.test/x', 'http://b.test/y'));
        $this->assertNotNull($hop('https://a.test/x', 'http://a.test/y'));
        $this->assertNotNull($hop('https://127.0.0.1/x', 'http://localhost/y'));
        $this->assertNotNull($hop('http://a.test/x', 'http://b.test/y'));
        $this->assertNotNull($hop('http://a.test/x', 'ftp://a.test/y'));
        $this->assertNull($hop('http://127.0.0.1:1/x', 'http://localhost:2/y'));
        $this->assertNull($hop('http://a.test/x', 'http://b.test/y', 'read', ['b.test']));
        $this->assertNotNull($hop('https://a.test/x', 'http://b.test/y', 'read', ['b.test']));
        $this->assertNotNull($hop('https://a.test/x', 'https://b.test/y', 'write'));
    }

    private function limited(array $binary, string $method, string $path, ?array $transfer,
        mixed $body = null, array $feature = []): array
    {
        [$ctx, $utility] = $this->ctxFor($binary, $feature);
        if ($body instanceof \Closure) {
            $body = $body($ctx);
        }
        return ($utility->fetcher)($ctx, self::$bases['limits'] . $path,
            self::fetchdef($method, $transfer, $body));
    }

    private function assertTimeout(mixed $err, string $kind, int $ms): void
    {
        $this->assertInstanceOf(ProjectNameError::class, $err);
        $this->assertSame('timeout', $err->sdk_code);
        $this->assertSame(['kind' => $kind, 'ms' => $ms], $err->timeout);
    }

    private function failedRead(array $res): mixed
    {
        try {
            self::readAll($res);
            return null;
        } catch (ProjectNameError $e) {
            return $e;
        }
    }

    public function test_l1_nothing_answers_within_connect(): void
    {
        [$res, $err] = $this->limited(['connect' => 60], 'GET', '/silent', ['direction' => 'read']);
        $this->assertNull($res);
        $this->assertTimeout($err, 'connect', 60);
    }

    public function test_l2_l3_a_body_that_stops_fails_idle(): void
    {
        foreach (['/stall-headers', '/stall-body'] as $path) {
            [$res, $err] = $this->limited(['idle' => 1000], 'GET', $path, ['direction' => 'read']);
            $this->assertNull($err);
            $this->assertSame(200, $res['status']);
            $failed = $this->failedRead($res);
            $this->assertTimeout($failed, 'idle', 1000);
            $this->assertTimeout($this->failedRead($res), 'idle', 1000);
        }
    }

    // With retry off: another attempt would find the stream spent.
    public function test_l4_an_upload_the_server_never_reads_fails_idle(): void
    {
        $endless = new class([]) extends ProjectNameBinarySourceBase {
            public function kind(): string
            {
                return 'stream';
            }

            public function open(ProjectNameContext $ctx): iterable
            {
                for (;;) {
                    yield str_repeat("\0", 65536);
                }
            }
        };
        [$res, $err] = $this->limited(['idle' => 100], 'PUT', '/stall-upload', ['direction' => 'write'],
            fn (ProjectNameContext $ctx) => (new ProjectNameBodyPlan([$endless]))->open($ctx),
            ['retry' => ['active' => false]]);
        $this->assertNull($res);
        $this->assertTimeout($err, 'idle', 100);
    }

    // The limit is many times the gap, for a loaded machine.
    public function test_l5_a_trickle_within_idle_arrives(): void
    {
        [$res, $err] = $this->limited(['idle' => 1500], 'GET', '/trickle', ['direction' => 'read']);
        $this->assertNull($err);
        $this->assertSame('xxxxxxxx', self::readAll($res));
    }

    public function test_l6_a_record_request_is_not_timed_by_the_limits(): void
    {
        [$res, $err] = $this->limited(['connect' => 1, 'idle' => 1], 'GET', '/trickle', null);
        $this->assertNull($err);
        $this->assertSame('xxxxxxxx', self::readAll($res));
    }

    public function test_l7_the_timeout_feature_leaves_a_transfer_to_its_limits(): void
    {
        // Made by name, so the suite outlives a trim that drops the feature.
        $feature = ProjectNameConfig::make_feature('timeout');
        if ('timeout' !== $feature->get_name()) {
            $this->markTestSkipped('this SDK was generated without the timeout feature');
        }
        $run = function (array $binary, string $path, ?array $transfer) use ($feature): array {
            [$ctx, $utility] = $this->ctxFor($binary);
            $feature->init($ctx, ['active' => true, 'ms' => 50]);
            return ($ctx->utility->fetcher)($ctx, self::$bases['limits'] . $path, self::fetchdef('GET', $transfer));
        };
        [$res, $err] = $run(['idle' => 1500], '/trickle', ['direction' => 'read']);
        $this->assertNull($err);
        $this->assertSame('xxxxxxxx', self::readAll($res));
        [$res] = $run(['idle' => 1000], '/stall-body', ['direction' => 'read']);
        $this->assertTimeout($this->failedRead($res), 'idle', 1000);
        [, $err] = $run(['connect' => 200], '/silent', ['direction' => 'read']);
        $this->assertTimeout($err, 'connect', 200);
        [, $err] = $run([], '/silent', null);
        $this->assertSame('timeout', $err->sdk_code);
        $this->assertNull($err->timeout);
    }
}
