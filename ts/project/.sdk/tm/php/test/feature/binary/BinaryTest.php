<?php
declare(strict_types=1);

// Its own namespace keeps the suite's class out of the one entity classes share.
namespace ProjectNameBinarySuite;

// ProjectName SDK binary feature test
//
// Every binary slot this SDK has, moved through the binary feature against a
// local listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to. The slots come from the
// client's own config, so no case names an entity. The listener is a child
// process: PHP serves nothing while it waits.

require_once __DIR__ . '/../../../projectname_sdk.php';

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use ProjectNameConfig;
use ProjectNameError;
use ProjectNameFetcher;
use ProjectNameSDK;

class BinaryTest extends TestCase
{
    private const ETAG = '"v1"';
    private const SIZE = 70000;
    private const NOSLOT = 'this SDK declares no binary slot';

    private static mixed $proc = null;
    private static array $pipes = [];
    private static string $base = '';
    private static int $ran = 0;
    private static int $failed = 0;
    private static int $seq = 0;
    private static array $media = [];

    // Each line on its stdin sets the case: its number, fault and file name.
    // Each request it serves is a line on its stdout, written before the
    // answer, its body in base64 and tagged with the case.
    private const SERVER = <<<'SERVER'
        $srv = stream_socket_server('tcp://127.0.0.1:0');
        fwrite(STDOUT, explode(':', stream_socket_get_name($srv, false))[1] . "\n");
        fflush(STDOUT);
        $kase = ['seq' => 0, 'fault' => null, 'name' => 'take.bin', 'media' => []];
        $held = [];
        $size = 70000;
        $file = function (string $url) use ($size): string {
            $out = '';
            for ($i = 0; $i < $size; $i++) {
                $out .= chr(($i * 7 + strlen($url)) & 255);
            }
            return $out;
        };
        $sha = fn (string $alg, string $body) => $alg . '=:' .
            base64_encode(hash('sha-512' === $alg ? 'sha512' : 'sha256', $body, true)) . ':';
        $answer = function ($sock, int $status, array $headers, ?string $body) {
            $head = "HTTP/1.1 {$status} X\r\n";
            foreach ($headers as $k => $v) {
                $head .= "{$k}: {$v}\r\n";
            }
            fwrite($sock, $head . "connection: close\r\n\r\n" . ($body ?? ''));
        };
        for (;;) {
            $ready = [STDIN, $srv];
            $none = null;
            if (!stream_select($ready, $none, $none, 60)) {
                break;
            }
            if (in_array(STDIN, $ready, true)) {
                $line = fgets(STDIN);
                if (false === $line) {
                    break;
                }
                $kase = json_decode($line, true);
                foreach ($held as $h) {
                    @fclose($h);
                }
                $held = [];
                continue;
            }
            $sock = stream_socket_accept($srv, 5);
            [$method, $url] = array_pad(explode(' ', trim((string)fgets($sock))), 2, '');
            $url = explode('?', $url)[0];
            $headers = [];
            while (!in_array($hl = fgets($sock), ["\r\n", "\n", false], true)) {
                [$k, $v] = array_pad(explode(':', $hl, 2), 2, '');
                $headers[strtolower(trim($k))] = trim($v);
            }
            $body = '';
            if ('chunked' === strtolower($headers['transfer-encoding'] ?? '')) {
                while (0 < ($n = hexdec(trim((string)fgets($sock))))) {
                    $got = '';
                    while (strlen($got) < $n && !feof($sock)) {
                        $got .= fread($sock, $n - strlen($got));
                    }
                    $body .= $got;
                    fgets($sock);
                }
                fgets($sock);
            } else {
                $length = (int)($headers['content-length'] ?? 0);
                while (strlen($body) < $length && !feof($sock)) {
                    $body .= fread($sock, $length - strlen($body));
                }
            }
            fwrite(STDOUT, json_encode(['seq' => $kase['seq'], 'method' => $method, 'url' => $url,
                'headers' => $headers, 'body' => base64_encode($body)]) . "\n");
            fflush(STDOUT);
            $fault = $kase['fault'];
            if ('GET' !== $method) {
                if ((isset($headers['if-match']) && '"v1"' !== $headers['if-match']) ||
                    '*' === ($headers['if-none-match'] ?? null)) {
                    $answer($sock, 412, ['content-type' => 'application/json', 'content-length' => 2], '{}');
                } else {
                    $answer($sock, 200, ['content-type' => 'application/json', 'etag' => '"v2"',
                        'content-length' => 11], '{"id":"p1"}');
                }
                fclose($sock);
                continue;
            }
            $data = $file($url);
            $name = $kase['name'];
            $out = [
                'content-type' => 'wrongtype' === $fault ? 'text/html' :
                    ($kase['media'][$url] ?? 'application/octet-stream'),
                'etag' => '"v1"',
                'accept-ranges' => 'bytes',
                'content-disposition' => 1 === preg_match('/^[\x20-\x7e]*$/', $name) ?
                    'attachment; filename="' . addcslashes($name, '"\\') . '"' :
                    "attachment; filename*=UTF-8''" . rawurlencode($name),
            ];
            if ('nodigest' !== $fault && 'sha512' !== $fault) {
                $out['repr-digest'] = $sha('sha-256', 'corrupt' === $fault ? 'x' : $data);
            }
            if ('sha512' === $fault) {
                $out['content-digest'] = $sha('sha-512', $data);
            }
            if (1 === preg_match('/^bytes=(\d*)-(\d*)$/', $headers['range'] ?? '', $r) && 'norange' !== $fault) {
                $start = '' === $r[1] ? $size - (int)$r[2] : (int)$r[1];
                $end = '' === $r[1] ? $size - 1 : min((int)$r[2], $size - 1);
                if ('badrange' === $fault) {
                    $start += 1;
                    $end += 1;
                }
                $part = substr($data, $start, $end - $start + 1);
                $answer($sock, 206, $out + ['content-range' => "bytes {$start}-{$end}/{$size}",
                    'content-length' => strlen($part)], $part);
                fclose($sock);
                continue;
            }
            if ('gzip' === $fault) {
                $zipped = gzencode($data);
                $answer($sock, 200, $out + ['content-encoding' => 'gzip', 'content-length' => strlen($zipped)],
                    $zipped);
                fclose($sock);
                continue;
            }
            if ('chunked' === $fault) {
                $answer($sock, 200, $out, $data);
                fclose($sock);
                continue;
            }
            if ('stall' === $fault) {
                $answer($sock, 200, $out + ['content-length' => $size], substr($data, 0, 1000));
                $held[] = $sock;
                continue;
            }
            $answer($sock, 200, $out + ['content-length' => $size], $data);
            fclose($sock);
        }
        SERVER;

    public static function setUpBeforeClass(): void
    {
        self::$proc = proc_open([PHP_BINARY, '-r', self::SERVER], [0 => ['pipe', 'r'], 1 => ['pipe', 'w']],
            self::$pipes);
        self::$base = 'http://127.0.0.1:' . trim((string)fgets(self::$pipes[1]));
        foreach (self::found() as $kind => $slots) {
            foreach ($kind === 'multipart' ? [] : $slots as $slot) {
                self::$media[self::urlOf($slot['point'])] ??= $slot['point']['response']['media'] ?? null;
            }
        }
        self::$media = array_filter(self::$media);
    }

    public static function tearDownAfterClass(): void
    {
        if (self::noSlot()) {
            fwrite(STDOUT, "binary: skipped, this SDK declares no binary slot\n");
        } else {
            fwrite(STDOUT, 'binary: ran ' . self::$ran . ' case(s), ' . self::$failed . " failed\n");
            fwrite(STDOUT, 'binary: store ran ' . self::$storeRan . ' case(s), ' . self::$storeFailed . " failed\n");
        }
        if (null !== self::$proc) {
            fclose(self::$pipes[0]);
            proc_terminate(self::$proc);
            proc_close(self::$proc);
        }
    }

    private static function plugins(): array
    {
        $sdk = new ProjectNameSDK(['base' => 'http://127.0.0.1:1', 'feature' => ['binary' => ['active' => true]]]);
        $names = array_keys($sdk->_binary->plugins);
        sort($names);
        return $names;
    }

    private static function has(string $plugin): bool
    {
        return in_array($plugin, self::plugins(), true);
    }

    private static function urlOf(array $point): string
    {
        return '/' . implode('/', array_map(fn ($p) => str_starts_with((string)$p, '{') ? 'p1' : $p,
            $point['parts'] ?? []));
    }

    private static function params(array $point): array
    {
        $out = [];
        foreach ($point['parts'] ?? [] as $part) {
            if (1 === preg_match('/^\{(.+)\}$/', (string)$part, $m)) {
                $out[$m[1]] = 'p1';
            }
        }
        return $out;
    }

    private static function file(string $url): string
    {
        $out = '';
        for ($i = 0; $i < self::SIZE; $i++) {
            $out .= chr(($i * 7 + strlen($url)) & 255);
        }
        return $out;
    }

    private static function sha(string $alg, string $body): string
    {
        return $alg . '=:' . base64_encode(hash('sha-512' === $alg ? 'sha512' : 'sha256', $body, true)) . ':';
    }

    // The slots: an action's (or the entity's own) raw binary load, and its
    // raw binary upload by update, patch or create.
    private static function found(): array
    {
        $config = ProjectNameConfig::shared_config();
        $probe = new ProjectNameSDK(['base' => 'http://127.0.0.1:1']);
        $acc = [];
        foreach (get_class_methods($probe) as $m) {
            if (1 !== preg_match('/^[A-Z]/', $m)) {
                continue;
            }
            try {
                $ent = $probe->$m();
            } catch (\Throwable $e) {
                continue;
            }
            if (is_object($ent) && method_exists($ent, 'get_name') && isset($config['entity'][$ent->get_name()])) {
                $acc[$ent->get_name()] = $m;
            }
        }
        $out = ['read' => [], 'write' => [], 'multipart' => []];
        $entities = array_keys($config['entity'] ?? []);
        sort($entities);
        foreach ($entities as $ename) {
            $accessor = $acc[$ename] ?? null;
            if (null === $accessor) {
                continue;
            }
            $ops = $config['entity'][$ename]['op'] ?? [];
            $opnames = array_keys($ops);
            sort($opnames);
            foreach ($opnames as $opname) {
                foreach ($ops[$opname]['points'] ?? [] as $point) {
                    $slot = $point['select']['$action'] ?? '';
                    $one = ['entity' => $ename, 'accessor' => $accessor, 'slot' => $slot, 'op' => $opname,
                        'point' => $point];
                    $res = $point['response'] ?? [];
                    $body = $point['body'] ?? [];
                    if ('load' === $opname && 'raw' === ($res['kind'] ?? null) && true === ($res['binary'] ?? null)) {
                        $out['read'][] = $one;
                    }
                    $seen = array_filter($out['write'], fn ($w) => $w['entity'] === $ename && $w['slot'] === $slot);
                    if (in_array($opname, ['update', 'patch', 'create'], true) && 'raw' === ($body['kind'] ?? null) &&
                        true === ($body['binary'] ?? null) && empty($seen)) {
                        $out['write'][] = $one;
                    }
                    $binaryField = array_filter($body['fields'] ?? [], fn ($f) => true === ($f['binary'] ?? null));
                    if (in_array($opname, ['create', 'update', 'patch'], true) &&
                        'multipart' === ($body['kind'] ?? null) && !empty($binaryField)) {
                        $out['multipart'][] = $one;
                    }
                }
            }
        }
        return $out;
    }

    // An SDK built with every feature need not declare a binary slot; the
    // binary lane requires the `ran` line, so a skip there still fails it. A
    // provider gives one row to skip, as an empty one is an error.
    private static function noSlot(): bool
    {
        return [] === array_merge(...array_values(self::found()));
    }

    public static function cases(): array
    {
        if (self::noSlot()) {
            return [self::NOSLOT => ['none', 'none', []]];
        }
        $found = self::found();
        $out = [];
        $label = fn (array $s) => "{$s['entity']}.{$s['op']}" . ('' === $s['slot'] ? '' : ':' . $s['slot']);
        foreach ($found['read'] as $s) {
            $names = ['bytes', 'range', 'last', 'norange', 'badrange', 'invalid', 'wrongtype', 'gzip', 'short',
                'maxbuffer', 'maxbuffer-chunked', 'corrupt', 'sha512', 'nodigest', 'read-false', 'progress'];
            if (self::has('stream')) {
                array_push($names, 'stream', 'stream-short', 'pipe');
            } else {
                $names[] = 'no-stream';
            }
            if (self::has('fs')) {
                array_push($names, 'save', 'save-long', 'save-long-multibyte', 'save-link', 'save-short',
                    'save-maxbytes', 'save-cancel');
                foreach ([0, 1, 2, 3, 4, 5] as $i) {
                    $names[] = 'into-' . $i;
                }
            } else {
                $names[] = 'no-fs';
            }
            foreach ($names as $n) {
                $out[$label($s) . ': ' . $n] = ['read', $n, $s];
            }
        }
        foreach ($found['write'] as $s) {
            $names = ['put', 'collected', 'string', 'conditional', 'write-false'];
            if (self::has('digest')) {
                $names[] = 'digest';
            }
            $names = array_merge($names, self::has('fs') ? ['path', 'path-fail', 'path-reopen'] : ['no-path']);
            $names = array_merge($names, self::has('stream') ?
                ['stream', 'stream-noreopen', 'stream-maxbuffer', 'stream-broken'] : ['no-stream']);
            foreach ($names as $n) {
                $out[$label($s) . ': ' . $n] = ['write', $n, $s];
            }
        }
        if (self::has('fs') || self::has('stream')) {
            foreach ($found['multipart'] as $s) {
                $out[$label($s) . ': multipart'] = ['multipart', 'multipart', $s];
            }
        }
        return $out;
    }

    private static function begin(?string $fault = null, string $name = 'take.bin'): void
    {
        fwrite(self::$pipes[0], json_encode(['seq' => self::$seq, 'fault' => $fault, 'name' => $name,
            'media' => (object)self::$media]) . "\n");
        fflush(self::$pipes[0]);
        usleep(20000);
    }

    // What reached the listener for this case; records an earlier case left
    // unread are passed over.
    private function arrivals(): array
    {
        $out = [];
        for (;;) {
            $ready = [self::$pipes[1]];
            $none = null;
            if (0 === (int)stream_select($ready, $none, $none, 0, 200000)) {
                return $out;
            }
            $got = json_decode((string)fgets(self::$pipes[1]), true);
            if (($got['seq'] ?? -1) === self::$seq) {
                $got['body'] = base64_decode($got['body']);
                $out[] = $got;
            }
        }
    }

    private static function client(array $opts = [], array $sdkopts = []): ProjectNameSDK
    {
        return new ProjectNameSDK(array_merge(['base' => self::$base], $sdkopts,
            ['feature' => ['binary' => array_merge(['active' => true], $opts)]]));
    }

    private static function handle(ProjectNameSDK $sdk, array $slot): array
    {
        $ent = $sdk->{$slot['accessor']}();
        $ent->data_set(self::params($slot['point']));
        $ent->match_set(self::params($slot['point']));
        return [$ent, '' === $slot['slot'] ? $ent->binary() : $ent->binary($slot['slot'])];
    }

    private static function refused(callable $fn): ProjectNameError
    {
        try {
            $fn();
        } catch (ProjectNameError $err) {
            return $err;
        }
        throw new \RuntimeException('expected a refusal');
    }

    // A transport that answers with the listener's headers and fewer bytes
    // than they declare, as a reader: the response stream of the contract.
    private static function shortFetch(): \Closure
    {
        return function (string $url, array $fetchdef): array {
            unset($fetchdef['transfer']);
            [$res, $err] = ProjectNameFetcher::defaultHttpFetch($url, $fetchdef);
            if (null !== $err) {
                return [$res, $err];
            }
            $body = (string)$res['body'];
            unset($res['body']);
            $res['stream'] = [substr($body, 0, strlen($body) - 1)];
            return [$res, null];
        };
    }

    // A transport that keeps each fetch definition it is handed, then sends it.
    private static function recording(array &$defs): \Closure
    {
        return function (string $url, array $fetchdef) use (&$defs): array {
            $defs[] = $fetchdef;
            return ProjectNameFetcher::defaultHttpFetch($url, $fetchdef);
        };
    }

    private static function tmpdir(): string
    {
        $dir = sys_get_temp_dir() . '/binary-test-' . bin2hex(random_bytes(6));
        mkdir($dir, 0700);
        return $dir;
    }

    private static function entries(string $dir): array
    {
        $names = array_values(array_diff(scandir($dir), ['.', '..']));
        sort($names);
        return $names;
    }

    public function test_this_sdk_has_a_binary_slot_to_drive(): void
    {
        if (self::noSlot()) {
            $this->markTestSkipped(self::NOSLOT);
        }
        $this->assertNotEmpty(self::cases(), 'no binary slot was found');
    }

    /** @dataProvider cases */
    #[DataProvider('cases')]
    public function test_binary(string $kind, string $name, array $slot): void
    {
        if ('none' === $kind) {
            $this->markTestSkipped(self::NOSLOT);
        }
        self::$ran++;
        self::$seq++;
        try {
            match ($kind) {
                'read' => $this->readCase($name, $slot),
                'write' => $this->writeCase($name, $slot),
                'multipart' => $this->multipartCase($slot),
            };
        } catch (\PHPUnit\Framework\SkippedTest $err) {
            throw $err;
        } catch (\Throwable $err) {
            self::$failed++;
            throw $err;
        }
    }

    private function readCase(string $name, array $slot): void
    {
        $url = self::urlOf($slot['point']);
        $file = self::file($url);
        $faults = ['norange' => 'norange', 'badrange' => 'badrange', 'wrongtype' => 'wrongtype', 'gzip' => 'gzip',
            'maxbuffer-chunked' => 'chunked', 'corrupt' => 'corrupt', 'sha512' => 'sha512',
            'nodigest' => 'nodigest', 'save-maxbytes' => 'chunked', 'save-cancel' => 'stall'];
        $names = ['../../etc/passwd', '/abs/x.wav', 'C:\\dir\\y.wav', 'CON.wav', "a\x01b\r\n.wav", '..'];
        $expected = ['passwd', 'x.wav', 'y.wav', '_CON.wav', 'ab.wav', null];
        $into = str_starts_with($name, 'into-') ? (int)substr($name, 5) : null;
        self::begin($faults[$name] ?? null, null === $into ? 'take.bin' : $names[$into]);

        switch ($name) {
            case 'bytes':
                [, $h] = self::handle(self::client(), $slot);
                $this->assertSame($file, $h->bytes());
                $info = $h->info();
                $this->assertSame(self::SIZE, $info['size']);
                $this->assertSame(self::ETAG, $info['etag']);
                $this->assertSame('take.bin', $info['name']);
                $this->assertSame(self::has('digest'), $info['digest']['verified'] ?? null);
                $this->assertSame('identity', $this->arrivals()[0]['headers']['accept-encoding'] ?? null);
                return;
            case 'range':
                [, $h] = self::handle(self::client(), $slot);
                $this->assertSame(substr($file, 10, 5), $h->bytes(['range' => ['start' => 10, 'length' => 5]]));
                $this->assertSame('bytes=10-14', $this->arrivals()[0]['headers']['range'] ?? null);
                $this->assertSame(['start' => 10, 'end' => 14, 'total' => self::SIZE], $h->info()['range']);
                return;
            case 'last':
                [, $h] = self::handle(self::client(), $slot);
                $this->assertSame(substr($file, -4), $h->bytes(['range' => ['last' => 4]]));
                return;
            case 'norange':
                [, $h] = self::handle(self::client(), $slot);
                $this->assertSame('binary_range_ignored',
                    self::refused(fn () => $h->bytes(['range' => ['start' => 0, 'length' => 4]]))->sdk_code);
                $this->assertSame(self::SIZE,
                    strlen($h->bytes(['range' => ['start' => 0, 'length' => 4], 'acceptWhole' => true])));
                return;
            case 'badrange':
                [, $h] = self::handle(self::client(), $slot);
                $this->assertSame('binary_truncated',
                    self::refused(fn () => $h->bytes(['range' => ['start' => 0, 'length' => 4]]))->sdk_code);
                return;
            case 'invalid':
                [, $h] = self::handle(self::client(), $slot);
                $this->assertSame('binary_range_invalid',
                    self::refused(fn () => $h->bytes(['range' => ['start' => -1, 'length' => 4]]))->sdk_code);
                $this->assertSame([], $this->arrivals());
                return;
            case 'wrongtype':
            case 'gzip':
                [, $h] = self::handle(self::client(), $slot);
                $this->assertSame('binary_type_unexpected', self::refused(fn () => $h->bytes())->sdk_code);
                return;
            case 'short':
                [, $h] = self::handle(self::client([], ['system' => ['fetch' => self::shortFetch()]]), $slot);
                $this->assertSame('binary_truncated', self::refused(fn () => $h->bytes())->sdk_code);
                return;
            case 'maxbuffer':
            case 'maxbuffer-chunked':
                [, $h] = self::handle(self::client([], ['maxBuffer' => 100]), $slot);
                $this->assertSame('binary_too_large', self::refused(fn () => $h->bytes())->sdk_code);
                return;
            case 'corrupt':
                [, $h] = self::handle(self::client(), $slot);
                if (self::has('digest')) {
                    $this->assertSame('binary_digest_mismatch', self::refused(fn () => $h->bytes())->sdk_code);
                } else {
                    $h->bytes();
                    $this->assertFalse($h->info()['digest']['verified']);
                }
                return;
            case 'sha512':
                [, $h] = self::handle(self::client(), $slot);
                $h->bytes();
                $this->assertSame(['algorithm' => 'sha-512', 'verified' => self::has('digest')], $h->info()['digest']);
                return;
            case 'nodigest':
                [, $h] = self::handle(self::client(['requireDigest' => true]), $slot);
                $this->assertSame('binary_digest_required', self::refused(fn () => $h->bytes())->sdk_code);
                return;
            case 'read-false':
                [, $h] = self::handle(self::client(['read' => false]), $slot);
                $this->assertSame('binary_denied', self::refused(fn () => $h->bytes())->sdk_code);
                if (self::has('fs')) {
                    $dir = self::tmpdir();
                    file_put_contents($dir . '/kept.bin', 'mine');
                    $this->assertSame('binary_denied', self::refused(fn () => $h->save($dir . '/kept.bin'))->sdk_code);
                }
                $this->assertSame([], $this->arrivals());
                return;
            case 'progress':
                $seen = [];
                [, $h] = self::handle(self::client(), $slot);
                $h->bytes(null, ['progress' => function (array $p) use (&$seen): void { $seen[] = $p; }]);
                $this->assertNotEmpty($seen);
                $this->assertSame(['slot' => $slot['slot'], 'direction' => 'read', 'count' => self::SIZE,
                    'total' => self::SIZE, 'attempt' => 1, 'restarted' => false], end($seen));
                return;
            case 'stream':
                [, $h] = self::handle(self::client(), $slot);
                $reader = $h->stream();
                $got = '';
                foreach ($reader as $chunk) {
                    $got .= $chunk;
                }
                $this->assertSame($file, $got);
                $this->assertSame(self::SIZE, $reader->info()['size']);
                return;
            case 'stream-short':
                [, $h] = self::handle(self::client([], ['system' => ['fetch' => self::shortFetch()]]), $slot);
                $reader = $h->stream();
                $this->assertSame('binary_truncated', self::refused(function () use ($reader) {
                    foreach ($reader as $_chunk) {
                    }
                })->sdk_code);
                return;
            case 'pipe':
                [$ent, $h] = self::handle(self::client(), $slot);
                $got = '';
                $this->assertSame($ent, $h->pipe(function (string $chunk) use (&$got): void { $got .= $chunk; }));
                $this->assertSame($file, $got);
                $mem = fopen('php://memory', 'w+b');
                $h->pipe($mem);
                rewind($mem);
                $this->assertSame($file, stream_get_contents($mem));
                return;
            case 'no-stream':
                [, $h] = self::handle(self::client(), $slot);
                foreach ([self::refused(fn () => $h->stream()), self::refused(fn () => $h->pipe(fn () => null))] as $err) {
                    $this->assertSame('binary_feature_inactive', $err->sdk_code);
                    $this->assertStringContainsString('stream plugin', $err->getMessage());
                }
                return;
            case 'save':
                $dir = self::tmpdir();
                $out = $dir . '/out.bin';
                [$ent, $h] = self::handle(self::client(), $slot);
                $this->assertSame($ent, $h->save($out));
                $this->assertSame($file, file_get_contents($out));
                if ('Windows' !== PHP_OS_FAMILY) {
                    clearstatcache();
                    $this->assertSame(0600, fileperms($out) & 0777);
                }
                file_put_contents($out, 'mine');
                $this->arrivals();
                $this->assertSame('binary_exists', self::refused(fn () => $h->save($out))->sdk_code);
                $this->assertSame('mine', file_get_contents($out));
                $this->assertSame([], $this->arrivals(), 'an existing file is refused before any request');
                $h->save($out, ['overwrite' => true]);
                $this->assertSame($file, file_get_contents($out));
                $this->assertSame([], array_values(array_filter(self::entries($dir),
                    fn ($f) => str_ends_with($f, '.part'))));
                return;
            case 'save-long':
            case 'save-long-multibyte':
                $base = 'save-long' === $name ? str_repeat('a', 251) . '.bin' : str_repeat("\u{20ac}", 85);
                $dir = self::tmpdir();
                $out = $dir . '/' . $base;
                if (false === @file_put_contents($out, '')) {
                    $this->markTestSkipped('the temporary directory cannot hold a 255-byte name');
                }
                unlink($out);
                [, $h] = self::handle(self::client(), $slot);
                $h->save($out);
                $this->assertSame($file, file_get_contents($out));
                $this->assertSame([$base], self::entries($dir));
                return;
            case 'save-link':
                $dir = self::tmpdir();
                file_put_contents($dir . '/aim.txt', 'kept');
                if (!@symlink($dir . '/aim.txt', $dir . '/link.bin')) {
                    $this->assertTrue(true);
                    return;
                }
                [, $h] = self::handle(self::client(), $slot);
                $this->assertSame('binary_path_refused',
                    self::refused(fn () => $h->save($dir . '/link.bin', ['overwrite' => true]))->sdk_code);
                $this->assertSame('kept', file_get_contents($dir . '/aim.txt'));
                $this->assertSame([], $this->arrivals(), 'a link is refused before any request');
                return;
            case 'save-short':
                $dir = self::tmpdir();
                [, $h] = self::handle(self::client([], ['system' => ['fetch' => self::shortFetch()]]), $slot);
                $this->assertSame('binary_truncated', self::refused(fn () => $h->save($dir . '/x.bin'))->sdk_code);
                $this->assertSame([], self::entries($dir));
                return;
            case 'save-maxbytes':
                $dir = self::tmpdir();
                [, $h] = self::handle(self::client(['maxBytes' => 100]), $slot);
                $this->assertSame('binary_too_large', self::refused(fn () => $h->save($dir . '/x.bin'))->sdk_code);
                $this->assertSame([], self::entries($dir));
                return;
            case 'save-cancel':
                $dir = self::tmpdir();
                $cancelled = false;
                [, $h] = self::handle(self::client(), $slot);
                $err = self::refused(fn () => $h->save($dir . '/x.bin', null, [
                    'signal' => function () use (&$cancelled): bool { return $cancelled; },
                    'progress' => function () use (&$cancelled): void { $cancelled = true; },
                ]));
                $this->assertSame('request_aborted', $err->sdk_code);
                $this->assertSame([], self::entries($dir));
                return;
            case 'no-fs':
                [, $h] = self::handle(self::client(), $slot);
                foreach ([self::refused(fn () => $h->save('x')), self::refused(fn () => $h->saveInto('.'))] as $err) {
                    $this->assertSame('binary_feature_inactive', $err->sdk_code);
                    $this->assertStringContainsString('fs plugin', $err->getMessage());
                }
                return;
        }

        $dir = self::tmpdir();
        [, $h] = self::handle(self::client(), $slot);
        if (null === $expected[$into]) {
            $this->assertSame('binary_path_refused', self::refused(fn () => $h->saveInto($dir))->sdk_code);
            $h->saveInto($dir, ['name' => 'mine.bin']);
            $this->assertSame(['mine.bin'], self::entries($dir));
        } else {
            $h->saveInto($dir);
            $this->assertSame([$expected[$into]], self::entries($dir));
            $this->assertSame($file, file_get_contents($dir . '/' . $expected[$into]));
        }
    }

    private function writeCase(string $name, array $slot): void
    {
        $label = "{$slot['entity']}.{$slot['op']}" . ('' === $slot['slot'] ? '' : ':' . $slot['slot']);
        $content = "RIFF\x00\xFF" . $label . "\r\n--";
        $select = '' === $slot['slot'] ? [] : ['$action' => $slot['slot']];
        self::begin();

        switch ($name) {
            case 'put':
                $sdk = self::client();
                [$ent, $h] = self::handle($sdk, $slot);
                $this->assertSame($ent, $h->put($sdk->binary()->bytes($content)));
                $this->assertSame($content, $this->arrivals()[0]['body']);
                $this->assertSame('"v2"', $h->info()['etag']);
                return;
            case 'collected':
                $sdk = self::client();
                [$ent, $h] = self::handle($sdk, $slot);
                $h->put($sdk->binary()->bytes($content));
                gc_collect_cycles();
                $this->assertSame('"v2"', $h->info()['etag'] ?? null);
                $this->assertSame($ent, $ent);
                $mine = (new \ReflectionProperty($sdk->_binary, 'mine'))->getValue($sdk->_binary);
                $this->assertSame(0, count($mine), 'a finished transfer record is still held');
                return;
            case 'string':
                [, $h] = self::handle(self::client(), $slot);
                $h->put('/etc/passwd');
                $this->assertSame('/etc/passwd', $this->arrivals()[0]['body']);
                return;
            case 'conditional':
                $sdk = self::client();
                [, $h] = self::handle($sdk, $slot);
                $this->assertSame(412,
                    self::refused(fn () => $h->put($sdk->binary()->bytes($content), ['ifMatch' => '"other"']))->status);
                $h->put($sdk->binary()->bytes($content), ['ifMatch' => self::ETAG]);
                $this->assertSame(412,
                    self::refused(fn () => $h->put($sdk->binary()->bytes($content), ['ifNoneMatch' => '*']))->status);
                $this->assertSame(self::ETAG, $this->arrivals()[1]['headers']['if-match'] ?? null);
                return;
            case 'write-false':
                $sdk = self::client(['write' => false]);
                [$ent, $h] = self::handle($sdk, $slot);
                $this->assertSame('binary_denied', self::refused(fn () => $h->put($sdk->binary()->bytes($content)))->sdk_code);
                $this->assertSame('binary_denied', self::refused(fn () => $ent->{$slot['op']}(array_merge(
                    self::params($slot['point']), $select, ['$body' => $sdk->binary()->bytes($content)])))->sdk_code);
                $this->assertSame([], $this->arrivals());
                return;
            case 'digest':
                $sdk = self::client();
                [, $h] = self::handle($sdk, $slot);
                $h->put($sdk->binary()->bytes($content), ['digest' => 'sha-256']);
                $this->assertSame(self::sha('sha-256', $content), $this->arrivals()[0]['headers']['repr-digest'] ?? null);
                return;
            case 'path':
                $file = self::tmpdir() . '/up.bin';
                file_put_contents($file, $content);
                $sdk = self::client();
                [, $h] = self::handle($sdk, $slot);
                $seen = [];
                $h->put($sdk->binary()->path($file), null,
                    ['progress' => function (array $p) use (&$seen): void { $seen[] = $p; }]);
                $got = $this->arrivals()[0];
                $this->assertSame($content, $got['body']);
                $this->assertSame((string)strlen($content), $got['headers']['content-length'] ?? null);
                $this->assertSame(strlen($content), end($seen)['count']);
                return;
            case 'path-fail':
                $file = self::tmpdir() . '/secret-name.bin';
                file_put_contents($file, $content);
                $sdk = self::client();
                [, $h] = self::handle($sdk, $slot);
                $err = self::refused(fn () => $h->put($sdk->binary()->path($file), ['ifMatch' => '"other"']));
                $text = json_encode($err) . $err->getMessage() . print_r($err, true);
                $this->assertStringNotContainsString($label, $text);
                $this->assertStringNotContainsString('secret-name', $text);
                return;
            case 'path-reopen':
                $file = self::tmpdir() . '/again.bin';
                file_put_contents($file, $content);
                $defs = [];
                $sdk = self::client([], ['system' => ['fetch' => self::recording($defs)]]);
                [, $h] = self::handle($sdk, $slot);
                $h->put($sdk->binary()->path($file));
                $this->assertSame('write', $defs[0]['transfer']['direction']);
                $this->assertTrue(is_callable($defs[0]['reopen'] ?? null));
                $this->assertSame($content, $defs[0]['reopen']()->readAll());
                return;
            case 'no-path':
                $err = self::refused(fn () => self::client()->binary()->path('x'));
                $this->assertSame('binary_feature_inactive', $err->sdk_code);
                $this->assertStringContainsString('fs plugin', $err->getMessage());
                return;
            case 'stream':
                $sdk = self::client();
                [, $h] = self::handle($sdk, $slot);
                $src = $sdk->binary()->stream([substr($content, 0, 3), substr($content, 3)]);
                $h->put($src);
                $this->assertSame($content, $this->arrivals()[0]['body']);
                $this->assertSame('binary_source_spent', self::refused(fn () => $h->put($src))->sdk_code);
                return;
            case 'stream-noreopen':
                $defs = [];
                $sdk = self::client([], ['system' => ['fetch' => self::recording($defs)]]);
                [, $h] = self::handle($sdk, $slot);
                $h->put($sdk->binary()->stream([$content]));
                $this->assertSame('write', $defs[0]['transfer']['direction']);
                $this->assertSame($slot['slot'], $defs[0]['transfer']['slot']);
                $this->assertArrayNotHasKey('reopen', $defs[0]);
                return;
            case 'stream-maxbuffer':
                $sdk = self::client([], ['maxBuffer' => 1024]);
                [, $h] = self::handle($sdk, $slot);
                $h->put($sdk->binary()->stream((function () {
                    for ($i = 0; $i < 64; $i++) {
                        yield str_repeat(chr($i), 512);
                    }
                })()));
                $body = $this->arrivals()[0]['body'];
                $this->assertSame(64 * 512, strlen($body));
                $this->assertSame(63, ord($body[64 * 512 - 1]));
                return;
            case 'stream-broken':
                $sdk = self::client(['idle' => 5000, 'connect' => 5000]);
                [, $h] = self::handle($sdk, $slot);
                $src = $sdk->binary()->stream((function () {
                    yield str_repeat("\0", 65536);
                    throw new \RuntimeException('the source broke mid-send');
                })());
                $err = null;
                try {
                    $h->put($src);
                } catch (\Throwable $e) {
                    $err = $e;
                }
                $this->assertNotNull($err, 'the upload succeeded');
                $this->assertStringContainsString('the source broke mid-send', $err->getMessage());
                // The listener records the cut request late; a later case must not see it.
                $deadline = microtime(true) + 5;
                while ([] === $this->arrivals() && microtime(true) < $deadline) {
                    usleep(10000);
                }
                return;
            case 'no-stream':
                $err = self::refused(fn () => self::client()->binary()->stream([]));
                $this->assertSame('binary_feature_inactive', $err->sdk_code);
                $this->assertStringContainsString('stream plugin', $err->getMessage());
                return;
        }
    }

    private function multipartCase(array $slot): void
    {
        $action = $slot['point']['select']['$action'] ?? null;
        $label = "{$slot['entity']}.{$slot['op']}" . (null === $action ? '' : ':' . $action);
        $field = array_values(array_filter($slot['point']['body']['fields'], fn ($f) => true === ($f['binary'] ?? null)))[0];
        $content = "part\x00\xFF" . $label;
        self::begin();
        $sdk = self::client();
        if (self::has('fs')) {
            $file = self::tmpdir() . '/part.bin';
            file_put_contents($file, $content);
            $src = $sdk->binary()->path($file, ['type' => 'application/octet-stream']);
        } else {
            $src = $sdk->binary()->stream([$content], ['name' => 'part.bin']);
        }
        $select = null === $action ? [] : ['$action' => $action];
        $sdk->{$slot['accessor']}()->{$slot['op']}(array_merge(self::params($slot['point']), $select,
            [$field['name'] => $src]));
        $body = $this->arrivals()[0]['body'];
        $this->assertStringContainsString('filename="part.bin"', $body);
        $this->assertStringContainsString($content, $body);
    }

    // The same handle in test mode, against the test feature's byte store:
    // no listener, every slot seeded or written through the feature itself.
    private const STORE = 1000;
    private static int $storeRan = 0;
    private static int $storeFailed = 0;

    private static function seeded(array $slot): string
    {
        $out = '';
        for ($i = 0; $i < self::STORE; $i++) {
            $out .= chr(($i * 13 + strlen($slot['slot'])) & 255);
        }
        return $out;
    }

    // A test client whose slot holds the seed, served as the point declares.
    private static function offline(array $slot, array $extra = []): ProjectNameSDK
    {
        $media = $slot['point']['response']['media'] ?? $slot['point']['body']['media'] ?? 'application/octet-stream';
        return ProjectNameSDK::test([
            'entity' => [$slot['entity'] => ['p1' => self::params($slot['point'])]],
            'binary' => [$slot['entity'] => ['p1' => [('' === $slot['slot'] ? '$body' : $slot['slot']) =>
                ['data' => array_values(unpack('C*', self::seeded($slot))), 'type' => $media] + $extra]]],
        ], ['feature' => ['binary' => ['active' => true]]]);
    }

    public static function storeCases(): array
    {
        if (self::noSlot()) {
            return [self::NOSLOT => ['none', [], []]];
        }
        $found = self::found();
        $out = [];
        $label = fn (array $s, string $n) => $s['entity'] . ':' . ('' === $s['slot'] ? '(unnamed)' : $s['slot']) . ': ' . $n;
        foreach ($found['read'] as $s) {
            $names = ['bytes', 'range', 'ifmatch', 'digest'];
            if (self::has('stream')) {
                $names[] = 'stream';
            }
            if (self::has('fs')) {
                $names[] = 'save';
            }
            foreach ($names as $n) {
                $out[$label($s, $n)] = [$n, $s, $s];
            }
        }
        foreach ($found['write'] as $s) {
            $read = array_values(array_filter($found['read'],
                fn ($r) => $r['entity'] === $s['entity'] && $r['slot'] === $s['slot']))[0] ?? null;
            if (null === $read) {
                continue;
            }
            $names = ['put'];
            if (self::has('digest')) {
                $names[] = 'put-digest';
            }
            if (self::has('stream')) {
                $names[] = 'put-stream';
            }
            foreach ($names as $n) {
                $out[$label($s, $n)] = [$n, $s, $read];
            }
        }
        return $out;
    }

    public function test_this_sdk_has_a_slot_to_store(): void
    {
        if (self::noSlot()) {
            $this->markTestSkipped(self::NOSLOT);
        }
        $this->assertNotEmpty(self::storeCases(), 'no binary slot was found');
    }

    /** @dataProvider storeCases */
    #[DataProvider('storeCases')]
    public function test_store(string $name, array $slot, array $read): void
    {
        if ('none' === $name) {
            $this->markTestSkipped(self::NOSLOT);
        }
        self::$storeRan++;
        try {
            $this->storeCase($name, $slot, $read);
        } catch (\Throwable $err) {
            self::$storeFailed++;
            throw $err;
        }
    }

    private function storeCase(string $name, array $slot, array $read): void
    {
        $seed = self::seeded($read);
        $content = "stored\x00\xFF" . $slot['slot'];
        switch ($name) {
            case 'bytes':
                [, $h] = self::handle(self::offline($slot), $slot);
                $this->assertSame($seed, $h->bytes());
                $info = $h->info();
                $this->assertSame(self::STORE, $info['size']);
                $this->assertSame(1, preg_match('/^"[0-9a-f]{32}"$/', (string)$info['etag']));
                $this->assertSame(self::has('digest'), $info['digest']['verified'] ?? null);
                return;
            case 'range':
                [, $h] = self::handle(self::offline($slot), $slot);
                $this->assertSame(substr($seed, 10, 5), $h->bytes(['range' => ['start' => 10, 'length' => 5]]));
                $this->assertSame(['start' => 10, 'end' => 14, 'total' => self::STORE], $h->info()['range']);
                $this->assertSame(substr($seed, self::STORE - 4), $h->bytes(['range' => ['last' => 4]]));
                return;
            case 'ifmatch':
                [, $h] = self::handle(self::offline($slot), $slot);
                $h->bytes();
                $etag = $h->info()['etag'];
                $this->assertSame($seed, $h->bytes(['ifMatch' => $etag]));
                $this->assertSame(412, self::refused(fn () => $h->bytes(['ifMatch' => '"other"']))->status);
                return;
            case 'digest':
                [, $h] = self::handle(self::offline($slot, ['digest' => self::sha('sha-256', 'not the content')]), $slot);
                if (self::has('digest')) {
                    $this->assertSame('binary_digest_mismatch', self::refused(fn () => $h->bytes())->sdk_code);
                } else {
                    $h->bytes();
                    $this->assertFalse($h->info()['digest']['verified']);
                }
                return;
            case 'stream':
                [, $h] = self::handle(self::offline($slot), $slot);
                $got = '';
                foreach ($h->stream() as $chunk) {
                    $got .= $chunk;
                }
                $this->assertSame($seed, $got);
                $piped = '';
                $h->pipe(function (string $chunk) use (&$piped): void { $piped .= $chunk; });
                $this->assertSame($seed, $piped);
                return;
            case 'save':
                [$ent, $h] = self::handle(self::offline($slot), $slot);
                $file = self::tmpdir() . '/saved.bin';
                $this->assertSame($ent, $h->save($file));
                $this->assertSame($seed, file_get_contents($file));
                return;
            case 'put':
                $sdk = self::offline($read);
                [, $h] = self::handle($sdk, $slot);
                $h->bytes();
                $before = $h->info()['etag'];
                $this->assertSame(412, self::refused(fn () => $h->put($sdk->binary()->bytes($content),
                    ['ifMatch' => '"other"']))->status);
                $this->assertSame(412, self::refused(fn () => $h->put($sdk->binary()->bytes($content),
                    ['ifNoneMatch' => '*']))->status);
                $h->put($sdk->binary()->bytes($content), ['ifMatch' => $before]);
                $this->assertNotSame($before, $h->info()['etag'], 'the stored version did not change');
                $this->assertSame($content, $h->bytes());
                return;
            case 'put-digest':
                $sdk = self::offline($read);
                [, $h] = self::handle($sdk, $slot);
                $h->put($sdk->binary()->bytes($content), ['digest' => 'sha-256']);
                $this->assertSame($content, $h->bytes());
                return;
            case 'put-stream':
                $sdk = self::offline($read);
                [, $h] = self::handle($sdk, $slot);
                $h->put($sdk->binary()->stream([substr($content, 0, 3), substr($content, 3)]));
                $this->assertSame($content, $h->bytes());
                return;
        }
    }

}
