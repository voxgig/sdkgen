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
require_once __DIR__ . '/../../Runner.php';

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use ProjectNameConfig;
use ProjectNameError;
use ProjectNameFetcher;
use ProjectNameSDK;
use ProjectNameTestRunner;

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
    private static array $media = [];
    // The type a read that sends data is answered with, by its method and route.
    private static array $made = [];

    // Each line on its stdin sets the case: its fault and file name. An empty
    // one asks for the requests of the case, a line of JSON on its stdout with
    // each body in base64. It writes nothing unasked, which no one would read
    // before the call returns: a pipe holds 4 KB on Windows.
    private const SERVER = <<<'SERVER'
        $srv = stream_socket_server('tcp://127.0.0.1:0');
        fwrite(STDOUT, explode(':', stream_socket_get_name($srv, false))[1] . "\n");
        fflush(STDOUT);
        $kase = ['fault' => null, 'name' => 'take.bin', 'media' => []];
        $seen = [];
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
                if ("\n" === $line) {
                    fwrite(STDOUT, json_encode($seen, JSON_INVALID_UTF8_SUBSTITUTE) . "\n");
                    fflush(STDOUT);
                    $seen = [];
                    continue;
                }
                $kase = json_decode($line, true);
                $seen = [];
                foreach ($held as $h) {
                    @fclose($h);
                }
                $held = [];
                continue;
            }
            $sock = stream_socket_accept($srv, 5);
            [$method, $asked] = array_pad(explode(' ', trim((string)fgets($sock))), 2, '');
            $url = explode('?', $asked)[0];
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
            $seen[] = ['method' => $method, 'url' => $url, 'to' => $asked, 'headers' => $headers,
                'body' => base64_encode($body)];
            $fault = $kase['fault'];
            $made = $kase['made']["{$method} {$url}"] ?? null;
            $stale = 'GET' !== $method && ((isset($headers['if-match']) && '"v1"' !== $headers['if-match']) ||
                '*' === ($headers['if-none-match'] ?? null));
            if ($stale || ('GET' !== $method && null === $made)) {
                if ($stale) {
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
                    ($made ?? $kase['media'][$url] ?? 'application/octet-stream'),
                'etag' => null === $made ? '"v1"' : '"v2"',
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
                $media = $slot['point']['response']['media'] ?? null;
                $url = self::urlOf($slot['point']);
                if ('made' === $kind) {
                    self::$made["{$slot['point']['method']} {$url}"] = $media ?? 'application/octet-stream';
                } else {
                    self::$media[$url] ??= $media;
                }
            }
        }
        self::$media = array_filter(self::$media);
    }

    public static function tearDownAfterClass(): void
    {
        // The progress line PHPUnit is writing has no newline yet.
        fwrite(STDOUT, "\n");
        foreach (array_keys(self::$left) as $line) {
            fwrite(STDOUT, "{$line}\n");
        }
        if (self::noSlot() && [] === self::sessions()) {
            fwrite(STDOUT, 'binary: skipped, ' . self::NOSLOT . "\n");
            foreach (['binary: ran', 'binary: store ran', 'binary: arguments ran', 'binary: resume ran',
                'binary: session ran', 'binary: hardening ran', 'binary: transport ran'] as $line) {
                fwrite(STDOUT, "{$line} 0 case(s), 0 failed\n");
            }
        } else {
            $lack = self::lack();
            $read = null === self::readSlot() ? self::toRead() : null;
            foreach ([
                ['binary: ran', 'binary: skipped', self::$ran, self::$failed, self::noSlot() ? $lack : null],
                ['binary: store ran', 'binary: store skipped', self::$storeRan, self::$storeFailed,
                    [] === self::reads() ? $read : null],
                ['binary: arguments ran', 'binary: arguments skipped', self::$argRan, self::$argFailed,
                    isset(self::argumentCases()[self::UNARGUED]) ? self::UNARGUED : null],
                ['binary: hardening ran', 'binary: hardening skipped', self::$hardRan, self::$hardFailed, $lack],
                ['binary: transport ran', 'binary: transport skipped', self::$wireRan, self::$wireFailed, $lack],
                ['binary: resume ran', 'binary: resume skipped', self::$resumeRan, self::$resumeFailed, $read],
                ['binary: session ran', 'binary: session skipped', self::$sessionRan, self::$sessionFailed,
                    [] === self::sessions() ? 'this SDK declares no upload session' : null],
            ] as [$ranLine, $skipLine, $ran, $failed, $why]) {
                // A block left out says why, with its counted line at zero.
                if (null !== $why) {
                    fwrite(STDOUT, "{$skipLine}, {$why}\n");
                }
                fwrite(STDOUT, "{$ranLine} {$ran} case(s), {$failed} failed\n");
            }
        }
        if (null !== self::$sessionProc) {
            fclose(self::$sessionPipes[0]);
            proc_terminate(self::$sessionProc);
            proc_close(self::$sessionProc);
        }
        if (null !== self::$resumeProc) {
            fclose(self::$resumePipes[0]);
            proc_terminate(self::$resumeProc);
            proc_close(self::$resumeProc);
        }
        foreach (self::$listeners as $listener) {
            fclose($listener['pipes'][0]);
            proc_terminate($listener['proc']);
            proc_close($listener['proc']);
        }
        foreach (self::$dirs as $dir) {
            self::removeTree($dir);
        }
        if (null !== self::$proc) {
            fclose(self::$pipes[0]);
            proc_terminate(self::$proc);
            proc_close(self::$proc);
        }
    }

    private static function plugins(): array
    {
        $sdk = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://127.0.0.1:1', 'auth' => ['active' => false], 'feature' => ['binary' => ['active' => true]]]));
        $names = array_keys($sdk->_binary->plugins);
        sort($names);
        return $names;
    }

    // PHPUnit's progress dots share stdout, so a line printed during a case
    // starts a line of its own.
    private static function say(string $line): void
    {
        fwrite(STDOUT, "\n" . $line . "\n");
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

    // What a call on a point must give: each path parameter, and each field
    // its selector requires.
    private static function params(array $point): array
    {
        $out = [];
        foreach ($point['parts'] ?? [] as $part) {
            if (1 === preg_match('/^\{(.+)\}$/', (string)$part, $m)) {
                $out[$m[1]] = 'p1';
            }
        }
        foreach ($point['select']['exist'] ?? [] as $name) {
            $out[(string)$name] ??= 'p1';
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

    private static function rawBinary(mixed $side): bool
    {
        return 'raw' === ($side['kind'] ?? null) && true === ($side['binary'] ?? null);
    }

    // The slots, as the entity's own table names them (the generator's one
    // definition): a read is its raw binary load, what is made the answer of the
    // other operation that reads it, a write its raw binary upload. Multipart
    // points with a binary field are found on every entity.
    private static function found(): array
    {
        $config = ProjectNameConfig::shared_config();
        $probe = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://127.0.0.1:1', 'auth' => ['active' => false]]));
        $acc = self::accessors();
        $out = ['read' => [], 'made' => [], 'write' => [], 'multipart' => []];
        $entities = array_keys($config['entity'] ?? []);
        sort($entities);
        foreach ($entities as $ename) {
            $accessor = $acc[$ename] ?? null;
            if (null === $accessor) {
                continue;
            }
            $table = self::slotTable($probe->$accessor());
            $ops = $config['entity'][$ename]['op'] ?? [];
            $opnames = array_keys($ops);
            sort($opnames);
            foreach ($opnames as $opname) {
                foreach ($ops[$opname]['points'] ?? [] as $point) {
                    $slot = (string)($point['select']['$action'] ?? '');
                    $one = ['entity' => $ename, 'accessor' => $accessor, 'slot' => $slot, 'op' => $opname,
                        'point' => $point];
                    $body = $point['body'] ?? [];
                    if (self::rawBinary($point['response'] ?? null)) {
                        if ($opname === ($table[$slot]['read'] ?? null)) {
                            $out['load' === $opname ? 'read' : 'made'][] = $one;
                        }
                        continue;
                    }
                    if ($opname === ($table[$slot]['write'] ?? null) && self::rawBinary($body)) {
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
        return array_map(fn ($slots) => array_values(array_filter($slots, fn ($s) => self::reached($s))), $out);
    }

    // The endpoints left out, each named by one line.
    private static array $left = [];

    // Whether a call reaches a slot's endpoint without a transfer header, for which the
    // suite has no value: else it is left out, by name. A call reaches its operation's
    // only endpoint, and the only one without an action, whatever it lacks.
    private static function reached(array $slot): bool
    {
        $rivals = self::opPoints($slot['entity'], $slot['op'], '' === $slot['slot'] ? '' : null);
        foreach (self::declared($slot['point'], 'header') as $arg) {
            $wire = (string)($arg['orig'] ?? $arg['name']);
            if (1 < count($rivals) &&
                in_array($arg['name'], $slot['point']['select']['exist'] ?? [], true) &&
                in_array(strtolower($wire), self::TRANSFER_HEADERS, true)) {
                $at = "{$slot['entity']}.{$slot['op']}" . ('' === $slot['slot'] ? '' : ':' . $slot['slot']);
                self::$left["binary: {$at} left out, its endpoint requires {$wire}"] = true;
                return false;
            }
        }
        return true;
    }

    // The client's entity accessors, by entity name.
    private static function accessors(): array
    {
        $config = ProjectNameConfig::shared_config();
        $probe = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://127.0.0.1:1', 'auth' => ['active' => false]]));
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
        return $acc;
    }

    // The entity's slot table, by slot name: ['action', 'read'?, 'write'?].
    private static function slotTable(object $ent): array
    {
        $class = new \ReflectionClass($ent);
        return $class->hasConstant('BINARY_SLOTS') ? (array)$class->getConstant('BINARY_SLOTS') : [];
    }

    // An SDK built with every feature need not declare a binary slot; the
    // binary lane requires the `ran` line, so a skip there still fails it. A
    // provider gives one row to skip, as an empty one is an error.
    private static function noSlot(): bool
    {
        return [] === array_merge(...array_values(self::found()));
    }

    // Every slot this SDK can read, by a load or by another operation.
    private static function reads(): array
    {
        return array_merge(self::found()['read'], self::found()['made']);
    }

    private static function toRead(): string
    {
        return self::NOSLOT . ([] === self::found()['made'] ? ' to read' : ' that a load reads');
    }

    // What the cases lack that need a load, an upload or a form with a file.
    private static function lack(): ?string
    {
        if (self::noSlot()) {
            return self::NOSLOT . ', only upload sessions';
        }
        ['read' => $read, 'write' => $write, 'multipart' => $multipart] = self::found();
        return [] === array_merge($read, $write, $multipart) ? self::toRead() : null;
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
                $out[ProjectNameTestRunner::rowName($out, $label($s) . ': ' . $n)] = ['read', $n, $s];
            }
        }
        foreach ($found['made'] as $s) {
            $names = ['made', 'args', 'server', 'whole', 'broken', 'progress', 'conditional', 'read-false'];
            if (self::has('stream') || self::has('fs')) {
                $names[] = 'other ways';
            }
            if (self::sendsFile($s)) {
                $names[] = 'answered early';
            }
            foreach ($names as $n) {
                $out[ProjectNameTestRunner::rowName($out, $label($s) . ': ' . $n)] = ['made', $n, $s];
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
                $out[ProjectNameTestRunner::rowName($out, $label($s) . ': ' . $n)] = ['write', $n, $s];
            }
        }
        foreach ($found['multipart'] as $s) {
            $out[ProjectNameTestRunner::rowName($out, $label($s) . ': multipart')] = ['multipart', 'multipart', $s];
        }
        return $out;
    }

    private static function begin(?string $fault = null, string $name = 'take.bin'): void
    {
        fwrite(self::$pipes[0], json_encode(['fault' => $fault, 'name' => $name,
            'media' => (object)self::$media, 'made' => (object)self::$made]) . "\n");
        fflush(self::$pipes[0]);
        usleep(20000);
    }

    // What reached the listener for this case since the last time it was asked.
    private function arrivals(): array
    {
        fwrite(self::$pipes[0], "\n");
        fflush(self::$pipes[0]);
        return array_map(fn (array $got) => ['body' => base64_decode($got['body'])] + $got,
            json_decode((string)fgets(self::$pipes[1]), true));
    }

    // The listener finds a file by its route, to which a project may add a prefix.
    private static function client(array $opts = [], array $sdkopts = [], array $feature = []): ProjectNameSDK
    {
        return new ProjectNameSDK(ProjectNameTestRunner::atPath(array_merge(['base' => self::$base, 'auth' => ['active' => false],
            'path' => ['prefix' => '', 'suffix' => '']], $sdkopts,
            ['feature' => array_merge(['binary' => array_merge(['active' => true], $opts)], $feature)])));
    }

    // What a slot's entity holds: what the endpoint requires, less each transfer header, and
    // less any other header sent by itself where the endpoint is its operation's only one.
    private static function matchOf(array $slot): array
    {
        $out = self::params($slot['point']);
        $lone = 1 === count(self::opPoints($slot['entity'], $slot['op']));
        foreach (self::declared($slot['point'], 'header') as $arg) {
            $wire = (string)($arg['orig'] ?? $arg['name']);
            if ($lone ? self::setHeader($wire) : in_array(strtolower($wire), self::TRANSFER_HEADERS, true)) {
                unset($out[$arg['name']]);
            }
        }
        return $out;
    }

    private static function handle(ProjectNameSDK $sdk, array $slot): array
    {
        $ent = $sdk->{$slot['accessor']}();
        $ent->data_set(self::matchOf($slot));
        $ent->match_set(self::matchOf($slot));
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

    // Every directory a case makes, removed when the class ends, pass or fail.
    private static function tmpdir(): string
    {
        $dir = sys_get_temp_dir() . '/binary-test-' . bin2hex(random_bytes(6));
        mkdir($dir, 0700);
        self::$dirs[] = $dir;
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
        try {
            match ($kind) {
                'read' => $this->readCase($name, $slot),
                'made' => $this->madeCase($name, $slot),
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
                [, $h] = self::handle(self::client([], ['limit' => ['buffer' => 100]]), $slot);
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
                [, $h] = self::handle(self::client(['digest' => ['required' => true]]), $slot);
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
                [, $h] = self::handle(self::client(['size' => ['max' => 100]]), $slot);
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

    private const MARK = 'MADE-BODY-q7w8';

    // Whether a read that sends data sends a value the suite can give a file for.
    private static function sendsFile(array $slot): bool
    {
        $body = $slot['point']['body'] ?? [];
        return 'raw' === ($body['kind'] ?? null) ||
            ('multipart' === ($body['kind'] ?? null) && [] !== ($body['fields'] ?? []));
    }

    // What a read that sends data is given for its body: a value for its file or its first
    // part, its bytes or text, or a name of JSON, each holding MARK. Nothing where the suite
    // has no value.
    private static function marked(ProjectNameSDK $sdk, array $slot, string $content = self::MARK): array
    {
        $body = $slot['point']['body'] ?? [];
        $kind = $body['kind'] ?? null;
        if (in_array($kind, ['multipart', 'form'], true)) {
            $fields = $body['fields'] ?? [];
            $field = array_values(array_filter($fields, fn ($f) => true === ($f['binary'] ?? null)))[0] ??
                $fields[0] ?? null;
            if (null === $field) {
                return [];
            }
            $value = $content;
            if (true === ($field['binary'] ?? null) && self::has('fs')) {
                $file = self::tmpdir() . '/part.bin';
                file_put_contents($file, $content);
                $value = $sdk->binary()->path($file);
            } elseif (true === ($field['binary'] ?? null)) {
                $value = $sdk->binary()->bytes($content, ['name' => 'part.bin']);
            }
            return [$field['name'] => true === ($field['list'] ?? null) ? [$value] : $value];
        }
        if ('raw' === $kind) {
            return ['$body' => true === ($body['binary'] ?? null) ? $sdk->binary()->bytes($content) : $content];
        }
        return 'none' === $kind || 'remove' === $slot['op'] ||
            '`reqdata`' !== ($slot['point']['transform']['req'] ?? null) ? [] : ['binary_note' => $content];
    }

    // The records of a client in test mode, in whichever closure wraps its transport.
    private static function records(mixed $fetcher): ?\stdClass
    {
        $held = $fetcher instanceof \Closure ? (new \ReflectionFunction($fetcher))->getStaticVariables() : [];
        foreach ($held as $name => $one) {
            $found = 'entity' === $name && $one instanceof \stdClass ? $one : self::records($one);
            if (null !== $found) {
                return $found;
            }
        }
        return null;
    }

    // A slot that no load reads: the call sends what the entity's match holds, and its file
    // comes back in one piece.
    private function madeCase(string $name, array $slot): void
    {
        $point = $slot['point'];
        $body = $point['body'] ?? [];
        $url = self::urlOf($point);
        $file = self::file($url);
        self::begin();
        switch ($name) {
            // It sends what the match holds, and leaves the entity as it was.
            case 'made':
                $part = 'multipart' === ($body['kind'] ?? null) &&
                    in_array(true, array_column($body['fields'] ?? [], 'binary'), true);
                $sdk = self::client();
                [$ent, $h] = self::handle($sdk, $slot);
                $args = self::slotArgs($point);
                $given = self::marked($sdk, $slot);
                $ent->match_set(array_merge(self::matchOf($slot), self::named($args), $given));
                $holds = fn (): string => json_encode([$ent->data_get(), $ent->match_get()], JSON_THROW_ON_ERROR);
                $before = $holds();
                foreach ([1, 2] as $_n) {
                    $this->assertSame($file, $h->bytes());
                    [$at] = $this->arrivals();
                    $this->assertSame([$point['method'], $url, null],
                        [$at['method'], $at['url'], $at['headers']['range'] ?? null]);
                    $this->assertSame(self::expected($args), self::carried($at['to'], $at['headers'], $args));
                    $this->assertSame([] !== $given, str_contains($at['body'], self::MARK), $at['body']);
                    if ($part) {
                        $this->assertStringContainsString('filename="part.bin"', $at['body']);
                        $this->assertStringNotContainsString(self::MARK, $before);
                    }
                }
                $this->assertSame($before, $holds());
                $info = $h->info();
                $this->assertSame([self::SIZE, '"v2"', 'take.bin', self::has('digest')],
                    [$info['size'], $info['etag'], $info['name'], $info['digest']['verified'] ?? null]);
                if (self::rawBinary($body)) {
                    $this->assertSame($ent, $h->put($sdk->binary()->bytes(self::MARK)));
                    $this->assertSame(self::MARK, $this->arrivals()[0]['body']);
                }
                return;
            // They go out with one call, over what the match holds.
            case 'args':
                $sdk = self::client();
                [$ent, $h] = self::handle($sdk, $slot);
                $args = self::marked($sdk, $slot);
                $ent->match_set(array_merge(self::matchOf($slot), array_map(fn () => 'held-u3', $args)));
                foreach ([['args' => $args], null] as $opts) {
                    $h->bytes($opts);
                    $this->assertSame(null !== $opts && [] !== $args,
                        str_contains($this->arrivals()[0]['body'], self::MARK));
                }
                $ent->match_set([]);
                $h->bytes(['args' => self::matchOf($slot)]);
                $this->assertSame([], $ent->match_get());
                $this->assertCount(1, $this->arrivals());
                foreach (['held-u3', [1], 7] as $bad) {
                    $this->assertSame('request_args_invalid',
                        self::refused(fn () => $h->bytes(['args' => $bad]))->sdk_code);
                }
                $this->assertSame([], $this->arrivals());
                return;
            // What it sends goes to the server its operation declares.
            case 'server':
                $sdk = self::client([], ['base' => '']);
                // The client reads its own copy of the config.
                $rootctx = $sdk->get_root_ctx();
                $config = $rootctx->config;
                $points = &$config['entity'][$slot['entity']]['op'][$slot['op']]['points'];
                $points = array_map(fn ($one) => $one === $point ?
                    array_merge($one, ['servers' => [['url' => self::$base]]]) : $one, $points);
                unset($points);
                $rootctx->config = $config;
                [$ent, $h] = self::handle($sdk, $slot);
                $ent->match_set(array_merge(self::matchOf($slot), self::marked($sdk, $slot)));
                $this->assertSame($file, $h->bytes());
                $this->assertCount(1, $this->arrivals());
                return;
            // A range, a resume token and a partial file to keep are refused, unsent.
            case 'whole':
                [, $h] = self::handle(self::client(), $slot);
                foreach ([[['range' => ['start' => 0, 'length' => 4]], 'binary_range_invalid'],
                    [['resume' => []], 'binary_resume_invalid'],
                    [['keepPartial' => true], 'binary_resume_invalid']] as [$opts, $code]) {
                    $err = self::refused(fn () => $h->bytes($opts));
                    $this->assertSame($code, $err->sdk_code);
                    $this->assertStringContainsString("\"{$slot['op']}\" reads the file in one piece",
                        $err->getMessage());
                }
                $this->assertSame([], $this->arrivals());
                return;
            // A download that breaks is asked for once, and leaves nothing.
            case 'broken':
                $dir = self::tmpdir();
                [, $h] = self::handle(self::client([], ['system' => ['fetch' => self::shortFetch()]]), $slot);
                $err = self::refused(fn () => self::has('fs') ? $h->save($dir . '/x.bin') : $h->bytes());
                $this->assertSame('binary_truncated', $err->sdk_code);
                $this->assertNull($err->resume ?? null);
                $this->assertCount(1, $this->arrivals());
                $this->assertSame([], self::entries($dir));
                return;
            // It counts the file that comes, not the body that goes out.
            case 'progress':
                $seen = [];
                $sdk = self::client();
                [$ent, $h] = self::handle($sdk, $slot);
                $ent->match_set(array_merge(self::matchOf($slot), self::marked($sdk, $slot)));
                $h->bytes(null, ['progress' => function (array $p) use (&$seen): void { $seen[] = $p; }]);
                $this->assertSame(['slot' => $slot['slot'], 'direction' => 'read', 'count' => self::SIZE,
                    'total' => self::SIZE, 'attempt' => 1, 'restarted' => false], end($seen));
                return;
            case 'conditional':
                [, $h] = self::handle(self::client(), $slot);
                $this->assertSame(412, self::refused(fn () => $h->bytes(['ifMatch' => '"other"']))->status);
                $this->assertSame(412, self::refused(fn () => $h->bytes(['ifNoneMatch' => '*']))->status);
                $h->bytes(['ifMatch' => self::ETAG]);
                $this->assertSame(self::ETAG, $this->arrivals()[2]['headers']['if-match'] ?? null);
                return;
            case 'read-false':
                [, $h] = self::handle(self::client(['read' => false]), $slot);
                $this->assertSame('binary_denied', self::refused(fn () => $h->bytes())->sdk_code);
                $this->assertSame([], $this->arrivals());
                return;
            // Every other way to read gives the same file.
            case 'other ways':
                [$ent, $h] = self::handle(self::client(), $slot);
                if (self::has('stream')) {
                    $this->assertSame($file, implode('', iterator_to_array($h->stream(), false)));
                    $mem = fopen('php://memory', 'w+b');
                    $this->assertSame($ent, $h->pipe($mem));
                    rewind($mem);
                    $this->assertSame($file, stream_get_contents($mem));
                }
                if (self::has('fs')) {
                    $dir = self::tmpdir();
                    $this->assertSame($ent, $h->save($dir . '/x.bin'));
                    $h->saveInto($dir);
                    foreach (['x.bin', 'take.bin'] as $saved) {
                        $this->assertSame($file, file_get_contents($dir . '/' . $saved));
                    }
                }
                return;
            // An answer that starts before its request has ended cuts neither, and a source
            // that fails then says why.
            case 'answered early':
                $content = str_repeat(self::MARK, 200000);
                $sdk = self::client([], ['base' => self::listener('eager'),
                    'headers' => ['x-want' => $point['response']['media'] ?? 'application/octet-stream']]);
                [$ent, $h] = self::handle($sdk, $slot);
                $given = self::marked($sdk, $slot, $content);
                $ent->match_set(array_merge(self::matchOf($slot), $given));
                self::asks('eager');
                $this->assertSame('first last', $h->bytes());
                $this->assertGreaterThanOrEqual(strlen($content), (int)(self::asks('eager')[0] ?? 0));
                $value = current($given);
                if (self::has('stream') && !is_string($value)) {
                    $came = false;
                    $broken = $sdk->binary()->stream((function () use (&$came) {
                        // cURL looks for the answer between two of its reads.
                        for ($i = 0; !$came && $i < 40; $i++) {
                            yield str_repeat('x', 65536);
                            usleep(50000);
                        }
                        throw new \RuntimeException('the tape broke');
                    })(), ['size' => strlen($content)]);
                    $ent->match_set(array_merge(self::matchOf($slot),
                        [key($given) => is_array($value) ? [$broken] : $broken]));
                    $watch = function () use (&$came): void { $came = true; };
                    $err = self::refused(fn () => $h->bytes(null, ['progress' => $watch]));
                    $this->assertTrue($came, 'the source failed before the answer');
                    $this->assertSame('binary_source_refused', $err->sdk_code);
                }
                return;
        }
        throw new \LogicException('no case ' . $name);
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
                $sdk = self::client([], ['limit' => ['buffer' => 1024]]);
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
                $this->assertSame('binary_source_refused', $err->sdk_code ?? null);
                $this->assertStringNotContainsString('the source broke mid-send', $err->getMessage() . json_encode($err));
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
        } elseif (self::has('stream')) {
            $src = $sdk->binary()->stream([$content], ['name' => 'part.bin']);
        } else {
            $src = $sdk->binary()->bytes($content, ['name' => 'part.bin']);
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

    // The handle that writes a slot, on an entity whose match serves its read too.
    private static function storing(ProjectNameSDK $sdk, array $slot, array $read): mixed
    {
        [$ent, $h] = self::handle($sdk, $slot);
        $ent->match_set(array_merge(self::matchOf($read), self::matchOf($slot)));
        return $h;
    }

    // A test client whose slot holds the seed, served as the point declares.
    private static function offline(array $slot, array $extra = []): ProjectNameSDK
    {
        $media = $slot['point']['response']['media'] ?? $slot['point']['body']['media'] ?? 'application/octet-stream';
        return ProjectNameSDK::test([
            'entity' => [$slot['entity'] => ['p1' => self::params($slot['point'])]],
            'binary' => [$slot['entity'] => ['p1' => [('' === $slot['slot'] ? '$body' : $slot['slot']) =>
                ['data' => array_values(unpack('C*', self::seeded($slot))), 'type' => $media] + $extra]]],
        ], ProjectNameTestRunner::atPath(['feature' => ['binary' => ['active' => true]]]));
    }

    public static function storeCases(): array
    {
        $reads = self::reads();
        if ([] === $reads) {
            return [self::NOSLOT => ['none', [], []]];
        }
        $out = [];
        $label = fn (array $s, string $n) => $s['entity'] . ':' . ('' === $s['slot'] ? '(unnamed)' : $s['slot']) . ': ' . $n;
        foreach ($reads as $s) {
            $names = ['bytes', 'ifmatch', 'digest'];
            if ('load' === $s['op']) {
                $names[] = 'range';
            }
            if (self::has('stream')) {
                $names[] = 'stream';
            }
            if (self::has('fs')) {
                $names[] = 'save';
            }
            foreach ($names as $n) {
                $out[ProjectNameTestRunner::rowName($out, $label($s, $n))] = [$n, $s, $s];
            }
        }
        foreach (self::found()['write'] as $s) {
            $read = array_values(array_filter($reads,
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
                $out[ProjectNameTestRunner::rowName($out, $label($s, $n))] = [$n, $s, $read];
            }
        }
        return $out;
    }

    public function test_this_sdk_has_a_slot_to_store(): void
    {
        if ([] === self::reads()) {
            $this->markTestSkipped(self::toRead());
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
                $sdk = self::offline($slot);
                [, $h] = self::handle($sdk, $slot);
                $records = fn (): string => serialize(self::records($sdk->get_utility()->fetcher));
                $before = $records();
                $this->assertSame($seed, $h->bytes());
                $this->assertSame($before, $records());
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
                $h = self::storing($sdk, $slot, $read);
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
                $h = self::storing($sdk, $slot, $read);
                $h->put($sdk->binary()->bytes($content), ['digest' => 'sha-256']);
                $this->assertSame($content, $h->bytes());
                return;
            case 'put-stream':
                $sdk = self::offline($read);
                $h = self::storing($sdk, $slot, $read);
                $h->put($sdk->binary()->stream([substr($content, 0, 3), substr($content, 3)]));
                $this->assertSame($content, $h->bytes());
                return;
        }
    }

    // Each call through a slot's handle takes the query, header and cookie
    // arguments of its endpoint from the entity's match. The transport is
    // scripted: it keeps what each request carried of them.

    // Headers that state a transfer's length, range or condition.
    private const TRANSFER_HEADERS = ['accept-encoding', 'content-length', 'if-match', 'if-none-match',
        'if-range', 'range'];
    // Headers that a transfer, or a feature that is on, sends by itself.
    private const SET_HEADERS = [...self::TRANSFER_HEADERS, 'accept', 'content-digest', 'content-type', 'cookie',
        'idempotency-key', 'repr-digest', 'traceparent', 'user-agent', 'x-client-id', 'x-request-id',
        'x-span-id', 'x-trace-id'];
    private const UNARGUED = 'this SDK declares no binary slot that takes an argument outside its path';
    private static int $argRan = 0;
    private static int $argFailed = 0;

    private static function declared(?array $point, string ...$kinds): array
    {
        return array_merge(...array_map(fn ($kind) => $point['args'][$kind] ?? [], $kinds));
    }

    // Whether the client, a transfer, or a feature that is on, sends a header by itself.
    private static function setHeader(string $name): bool
    {
        $own = array_keys(ProjectNameConfig::shared_config()['options']['headers'] ?? []);
        return in_array(strtolower($name), array_map('strtolower', [...self::SET_HEADERS, ...$own]), true);
    }

    // A value of its own for the nth argument, where its type is a plain one.
    private static function plainValue(array $arg, int $n): mixed
    {
        return match (preg_replace('/[^A-Z]/', '', (string)($arg['type'] ?? ''))) {
            'STRING', 'ANY' => 'a' . $n,
            'INTEGER', 'NUMBER' => 10 + $n,
            default => null,
        };
    }

    // The arguments an endpoint takes outside its path that hold one plain value,
    // each by a name no other one has.
    private static function slotArgs(?array $point): array
    {
        $out = [];
        $names = array_column(self::declared($point, 'params', 'query', 'header', 'cookie'), 'name');
        foreach (['query', 'header', 'cookie'] as $kind) {
            foreach (self::declared($point, $kind) as $arg) {
                $wire = (string)($arg['orig'] ?? $arg['name']);
                $value = self::plainValue($arg, count($out));
                if (null !== $value && 1 === count(array_keys($names, $arg['name'], true)) &&
                    !('header' === $kind && self::setHeader($wire))) {
                    $out[] = ['kind' => $kind, 'name' => $arg['name'], 'wire' => $wire, 'value' => $value,
                        'needed' => in_array($arg['name'], $point['select']['exist'] ?? [], true)];
                }
            }
        }
        return $out;
    }

    private static function changed(array $arg): array
    {
        return array_merge($arg, ['value' => is_int($arg['value']) ? $arg['value'] + 100 : $arg['value'] . 'x']);
    }

    private static function named(array $args): array
    {
        return array_column($args, 'value', 'name');
    }

    // What a request carries under any name of these arguments, and what it is to.
    private static function carried(string $url, array $headers, array $args): array
    {
        $out = [];
        $note = function (string $kind, string $name, string $value) use ($args, &$out): void {
            $key = fn (string $one): string => 'header' === $kind ? strtolower($one) : $one;
            foreach ('header' === $kind && self::setHeader($name) ? [] : $args as $arg) {
                if (in_array($key($name), [$key($arg['name']), $key($arg['wire'])], true)) {
                    $out[] = "{$kind} {$key($name)}={$value}";
                    return;
                }
            }
        };
        foreach (array_filter(explode('&', (string)parse_url($url, PHP_URL_QUERY))) as $pair) {
            $note('query', ...array_map('rawurldecode', array_pad(explode('=', $pair, 2), 2, '')));
        }
        foreach ($headers as $name => $value) {
            $note('header', (string)$name, (string)$value);
            foreach ('cookie' === strtolower((string)$name) ? explode(';', (string)$value) : [] as $pair) {
                $note('cookie', ...array_pad(explode('=', trim($pair), 2), 2, ''));
            }
        }
        sort($out);
        return $out;
    }

    private static function expected(array $args): array
    {
        $out = array_map(fn ($arg) => $arg['kind'] . ' ' .
            ('header' === $arg['kind'] ? strtolower($arg['wire']) : $arg['wire']) . '=' . $arg['value'], $args);
        sort($out);
        return $out;
    }

    // The points of an operation, those of one action alone where it is given.
    private static function opPoints(string $entity, string $opname, ?string $slot = null): array
    {
        $points = ProjectNameConfig::shared_config()['entity'][$entity]['op'][$opname]['points'] ?? [];
        return array_values(array_filter($points,
            fn ($p) => null === $slot || $slot === (string)($p['select']['$action'] ?? '')));
    }

    // The slot's handle on an entity that holds `match` alone, and what each
    // request carried. A read is cut short at each of `cuts` in turn, or
    // answered by a record.
    private static function argued(array $slot, array $args, array $match, array $with = []): array
    {
        $file = self::hfile();
        $sent = new \ArrayObject();
        $cuts = $with['cuts'] ?? [];
        $fetch = function (string $url, array $def) use ($slot, $args, $file, $sent, &$cuts, $with): array {
            $headers = $def['headers'] ?? [];
            $sent[] = self::carried($url, $headers, $args);
            if (true === ($with['record'] ?? null) || 'load' !== $slot['op']) {
                return [self::json('{"id":"p1"}'), null];
            }
            $asked = 1 === preg_match('/^bytes=(\d+)-(\d+)$/', (string)(array_change_key_case($headers)['range'] ?? ''), $m);
            $start = $asked ? (int)$m[1] : 0;
            $part = substr($file, $start, $asked ? (int)$m[2] - $start + 1 : null);
            $out = ['content-type' => $slot['point']['response']['media'] ?? 'application/octet-stream',
                'content-length' => (string)strlen($part), 'etag' => self::ETAG];
            if ($asked) {
                $out['content-range'] = sprintf('bytes %d-%d/%d', $start, $start + strlen($part) - 1, strlen($file));
            }
            return [self::answer($asked ? 206 : 200, $out, substr($part, 0, array_shift($cuts))), null];
        };
        $sdk = self::client($with['opts'] ?? [], ['base' => 'http://api.test', 'system' => ['fetch' => $fetch]] +
            (isset($with['params']) ? ['params' => $with['params']] : []), $with['feature'] ?? []);
        $ent = $sdk->{$slot['accessor']}();
        $ent->match_set($match);
        $h = '' === $slot['slot'] ? $ent->binary() : $ent->binary($slot['slot']);
        $send = fn (?array $ctrl = null) => 'load' === $slot['op'] ? $h->bytes(null, $ctrl) :
            $h->put($sdk->binary()->bytes($file), null, $ctrl);
        return [$sent, $ent, $h, $send];
    }

    // The slots that take one, where no other endpoint of the operation serves
    // the slot, each with the cases it has.
    public static function argumentCases(): array
    {
        $out = [];
        foreach (array_merge(self::found()['read'], self::found()['write']) as $slot) {
            $args = self::slotArgs($slot['point']);
            $side = 'load' === $slot['op'] ? 'response' : 'body';
            $moving = array_filter(self::opPoints($slot['entity'], $slot['op'], $slot['slot']),
                fn ($p) => self::rawBinary($p[$side] ?? null));
            if ([] === $args || 1 !== count($moving)) {
                continue;
            }
            $names = ['once', 'less'];
            if ([] !== self::renamed($slot, $args)) {
                $names[] = 'renamed';
            }
            $names[] = 'again';
            if (in_array('header', array_column($args, 'kind'), true)) {
                $names[] = 'own';
            }
            if (in_array('query', array_column($args, 'kind'), true)) {
                $names[] = 'params';
            }
            // An operation's only endpoint is taken whatever the match lacks.
            if (in_array(true, array_column($args, 'needed'), true) && '' !== $slot['slot'] &&
                1 < count(self::opPoints($slot['entity'], $slot['op']))) {
                $names[] = 'lacking';
            }
            if (null !== self::routeArg($slot) && 1 < count(self::opPoints($slot['entity'], $slot['op']))) {
                $names[] = 'route';
            }
            if ([] !== self::shared($slot, $args)) {
                $names[] = 'plain';
            }
            if (isset(ProjectNameConfig::shared_config()['feature']['validate']) &&
                !in_array(null, self::given($slot), true)) {
                $names[] = 'validate';
            }
            if ('load' === $slot['op'] && self::has('fs') && self::has('resume')) {
                $names[] = 'resumed';
            }
            foreach ($names as $name) {
                $out["{$slot['entity']}.{$slot['op']}:" . ('' === $slot['slot'] ? '(unnamed)' : $slot['slot']) .
                    ': ' . $name] = [$name, $slot, $args];
            }
        }
        return [] === $out ? [self::UNARGUED => ['none', [], []]] : $out;
    }

    // The last argument of the endpoint's path.
    private static function routeArg(array $slot): ?string
    {
        preg_match_all('/^\{(.+)\}$/m', implode("\n", $slot['point']['parts'] ?? []), $m);
        return [] === $m[1] ? null : end($m[1]);
    }

    // The arguments whose wire name no argument of the endpoint has.
    private static function renamed(array $slot, array $args): array
    {
        $names = array_column(self::declared($slot['point'], 'params', 'query', 'header', 'cookie'), 'name');
        return array_filter($args, fn ($arg) => !in_array($arg['wire'], $names, true));
    }

    // What every call gives, each a value of its type where that is a plain one.
    private static function given(array $slot): array
    {
        $out = [];
        foreach (self::declared($slot['point'], 'params', 'query', 'header', 'cookie') as $arg) {
            if (isset(self::matchOf($slot)[$arg['name']])) {
                $out[$arg['name']] = self::plainValue($arg, 0);
            }
        }
        return $out;
    }

    private static function plainLoad(array $slot): ?array
    {
        return array_values(array_filter(self::opPoints($slot['entity'], 'load', ''),
            fn ($p) => true !== ($p['response']['binary'] ?? null)))[0] ?? null;
    }

    // The arguments the entity's own load takes too, without needing them.
    private static function shared(array $slot, array $args): array
    {
        $plain = self::plainLoad($slot);
        return array_filter($args, fn ($arg) => !in_array($arg['name'], $plain['select']['exist'] ?? [], true) &&
            in_array($arg['name'], array_column(self::declared($plain, $arg['kind']), 'name'), true));
    }

    /** @dataProvider argumentCases */
    #[DataProvider('argumentCases')]
    public function test_arguments(string $name, array $slot, array $args): void
    {
        if ('none' === $name) {
            $this->markTestSkipped(self::UNARGUED);
        }
        self::$argRan++;
        try {
            $this->argumentCase($name, $slot, $args);
        } catch (\Throwable $err) {
            self::$argFailed++;
            throw $err;
        }
    }

    private function argumentCase(string $name, array $slot, array $args): void
    {
        $match = array_merge(self::matchOf($slot), self::named($args));
        $needed = array_values(array_filter($args, fn ($arg) => $arg['needed']));
        $others = array_map(fn ($arg) => self::changed($arg), $args);
        $all = self::expected($args);
        switch ($name) {
            // Each argument the match holds is sent once, by its own name.
            case 'once':
                [$sent, , $h, $send] = self::argued($slot, $args, $match);
                $send();
                if ('load' === $slot['op']) {
                    $h->bytes(['range' => ['start' => 0, 'length' => 5]]);
                    foreach (self::has('stream') ? $h->stream() : [] as $_chunk) {
                    }
                }
                $this->assertSame(array_fill(0, 'load' !== $slot['op'] ? 1 : (self::has('stream') ? 3 : 2), $all),
                    $sent->getArrayCopy());
                return;
            // An argument the match leaves out is not sent.
            case 'less':
                [$sent, , , $send] = self::argued($slot, $args,
                    array_merge(self::matchOf($slot), self::named($needed)));
                $send();
                $this->assertSame([self::expected($needed)], $sent->getArrayCopy());
                return;
            // The match may hold an argument by the name it is sent under.
            case 'renamed':
                foreach (self::renamed($slot, $args) as $arg) {
                    unset($match[$arg['name']]);
                    $match[$arg['wire']] = $arg['value'];
                }
                [$sent, , , $send] = self::argued($slot, $args, $match);
                $send();
                $this->assertSame([$all], $sent->getArrayCopy());
                return;
            // A call leaves the match as it was, and the next one sends what it then holds.
            case 'again':
                [$sent, $ent, , $send] = self::argued($slot, $args, $match);
                $send();
                $send();
                $this->assertEquals($match, $ent->match_get());
                $ent->match_set(array_merge($match, self::named($others)));
                $send();
                $this->assertSame([$all, $all, self::expected($others)], $sent->getArrayCopy());
                return;
            // A header the call passes itself is sent instead.
            case 'own':
                $at = array_search('header', array_column($args, 'kind'), true);
                [$sent, , , $send] = self::argued($slot, $args, $match);
                $send(['headers' => [$args[$at]['wire'] => 'own']]);
                $args[$at]['value'] = 'own';
                $this->assertSame([self::expected($args)], $sent->getArrayCopy());
                return;
            // The match comes before the client's params, which give what it lacks.
            case 'params':
                $given = array_map(fn ($arg) => 'query' === $arg['kind'] ? self::changed($arg) : $arg, $args);
                $params = self::named(array_filter($given, fn ($arg) => 'query' === $arg['kind']));
                [$sent, $ent, , $send] = self::argued($slot, $args, $match, ['params' => $params]);
                $send();
                $ent->match_set(array_diff_key($match, $params));
                $send();
                $this->assertSame([$all, self::expected($given)], $sent->getArrayCopy());
                return;
            // A required argument the match lacks stops the call before a request.
            case 'lacking':
                unset($match[end($needed)['name']]);
                [$sent, , , $send] = self::argued($slot, $args, $match);
                $this->assertSame('point_no_match', self::refused($send)->sdk_code);
                $this->assertCount(0, $sent);
                return;
            // A path argument the match lacks is named before a request.
            case 'route':
                $route = self::routeArg($slot);
                unset($match[$route]);
                [$sent, , , $send] = self::argued($slot, $args, $match);
                $err = self::refused($send);
                $this->assertSame('point_no_match', $err->sdk_code);
                $this->assertStringContainsString($route, $err->getMessage());
                $this->assertCount(0, $sent);
                return;
            // The entity's own load takes them from its call alone.
            case 'plain':
                $shared = self::shared($slot, $args);
                $params = self::params(self::plainLoad($slot));
                [$sent, $ent] = self::argued($slot, $shared, $match, ['record' => true]);
                $ent->load($params);
                $ent->load(array_merge($params, self::named($shared)));
                $this->assertSame([[], self::expected($shared)], $sent->getArrayCopy());
                return;
            // The validate feature passes what the match holds, strict or not.
            case 'validate':
                $match = array_merge($match, self::given($slot), self::named($args));
                foreach ([false, true] as $strict) {
                    [$sent, , , $send] = self::argued($slot, $args, $match,
                        ['feature' => ['validate' => ['active' => true, 'strict' => $strict]]]);
                    $send();
                    $this->assertSame([$all], $sent->getArrayCopy());
                }
                return;
            // A save that is resumed sends them on each request, from a kept token too.
            case 'resumed':
                $file = self::tmpdir() . '/args.bin';
                [$sent, , $h] = self::argued($slot, $args, $match, ['cuts' => [400]]);
                $h->save($file);
                $this->assertSame(self::hfile(), file_get_contents($file));
                $this->assertSame([$all, $all], $sent->getArrayCopy());

                unlink($file);
                [, , $h] = self::argued($slot, $args, $match, ['cuts' => [400], 'opts' => ['attempts' => 1]]);
                $token = self::refused(fn () => $h->save($file, ['keepPartial' => true]))->resume;
                [$sent, , $h] = self::argued($slot, $args, $match);
                $h->save($file, ['resume' => $token]);
                $this->assertSame(self::hfile(), file_get_contents($file));
                $this->assertSame([$all], $sent->getArrayCopy());
                return;
        }
        throw new \LogicException('no arguments case ' . $name);
    }

    // A broken save() resumed: against a listener that cuts its answers, and
    // against the test feature's store with its simulated body faults.

    private const RSIZE = 70000;

    private static int $resumeRan = 0;
    private static int $resumeFailed = 0;
    private static mixed $resumeProc = null;
    private static array $resumePipes = [];
    private static string $resumeBase = '';

    // Each line on its stdin is a case's plan; it answers `ready`. Each
    // request is a line on its stdout, written before the answer. A cut
    // sends that many bytes of the body and closes the connection. An answer
    // of no declared length is chunked, and a cut one stops inside its chunk.
    private const RESUME_SERVER = <<<'SERVER'
        $size = (int)$argv[1];
        $media = $argv[2];
        $srv = stream_socket_server('tcp://127.0.0.1:0');
        fwrite(STDOUT, explode(':', stream_socket_get_name($srv, false))[1] . "\n");
        fflush(STDOUT);
        $plan = ['cuts' => [], 'weak' => false, 'norange' => false, 'lie' => false, 'retagAfter' => null,
            'unsized' => false, 'shortRange' => 0, 'starShort' => null, 'nodigest' => false];
        $gets = 0;
        $body = function (int $v) use ($size): string {
            $out = '';
            for ($i = 0; $i < $size; $i++) {
                $out .= chr(($i * 7 + $v * 31) & 255);
            }
            return $out;
        };
        $bodies = [1 => $body(1), 2 => $body(2)];
        for (;;) {
            $ready = [STDIN, $srv];
            $none = null;
            if (!stream_select($ready, $none, $none, 120)) {
                break;
            }
            if (in_array(STDIN, $ready, true)) {
                $line = fgets(STDIN);
                if (false === $line) {
                    break;
                }
                $plan = json_decode($line, true);
                $gets = 0;
                fwrite(STDOUT, "ready\n");
                fflush(STDOUT);
                continue;
            }
            $sock = @stream_socket_accept($srv, 5);
            if (false === $sock) {
                continue;
            }
            fgets($sock);
            $headers = [];
            while (!in_array($hl = fgets($sock), ["\r\n", "\n", false], true)) {
                [$k, $v] = array_pad(explode(':', $hl, 2), 2, '');
                $headers[strtolower(trim($k))] = trim($v);
            }
            $gets++;
            fwrite(STDOUT, json_encode(['range' => $headers['range'] ?? null,
                'if-range' => $headers['if-range'] ?? null]) . "\n");
            fflush(STDOUT);
            $version = null !== $plan['retagAfter'] && $plan['retagAfter'] < $gets ? 2 : 1;
            $tag = ($plan['weak'] ? 'W/' : '') . '"r' . $version . '"';
            $data = $bodies[$version];
            $out = ['content-type' => $media, 'etag' => $tag, 'accept-ranges' => 'bytes'];
            if (!$plan['nodigest']) {
                $out['repr-digest'] = 'sha-256=:' . base64_encode(hash('sha256', $data, true)) . ':';
            }
            $status = '200 OK';
            $part = $data;
            $star = false;
            $range = preg_match('/^bytes=(\d+)-(\d*)$/', $headers['range'] ?? '', $r) ? $r : null;
            $ifRange = $headers['if-range'] ?? null;
            $honour = null !== $range && !$plan['norange'] && (null === $ifRange || $ifRange === $tag);
            if ($honour || ($plan['lie'] && null !== $range)) {
                $start = (int)$range[1];
                $end = ('' === $range[2] ? $size - 1 : (int)$range[2]) - $plan['shortRange'];
                $part = substr($data, $start, $end - $start + 1);
                $status = '206 Partial Content';
                $star = null !== $plan['starShort'];
                $out['content-range'] = "bytes {$start}-{$end}/" . ($star ? '*' : $size);
                if ($star) {
                    $part = substr($part, 0, strlen($part) - $plan['starShort']);
                    $plan['starShort'] = null;
                }
            }
            $chunked = $star || ($plan['unsized'] && '200 OK' === $status);
            if ($chunked) {
                $out['transfer-encoding'] = 'chunked';
            } else {
                $out['content-length'] = strlen($part);
            }
            $head = "HTTP/1.1 {$status}\r\n";
            foreach ($out as $k => $v) {
                $head .= "{$k}: {$v}\r\n";
            }
            $cut = array_shift($plan['cuts']);
            $sent = null === $cut ? $part : substr($part, 0, $cut);
            if ($chunked) {
                $sent = dechex(strlen($part)) . "\r\n" . $sent . (null === $cut ? "\r\n0\r\n\r\n" : '');
            }
            fwrite($sock, $head . "connection: close\r\n\r\n" . $sent);
            fflush($sock);
            if (null !== $cut) {
                usleep(20000);
            }
            fclose($sock);
        }
        SERVER;

    private static function version(int $v): string
    {
        $out = '';
        for ($i = 0; $i < self::RSIZE; $i++) {
            $out .= chr(($i * 7 + $v * 31) & 255);
        }
        return $out;
    }

    private static function resumeListener(): string
    {
        if (null === self::$resumeProc) {
            $media = self::typed()['content-type'];
            self::$resumeProc = proc_open([PHP_BINARY, '-r', self::RESUME_SERVER, '--', (string)self::RSIZE, $media],
                [0 => ['pipe', 'r'], 1 => ['pipe', 'w']], self::$resumePipes);
            self::$resumeBase = 'http://127.0.0.1:' . trim((string)fgets(self::$resumePipes[1]));
        }
        return self::$resumeBase;
    }

    private static function plan(array $plan = []): void
    {
        self::resumeListener();
        fwrite(self::$resumePipes[0], json_encode(array_merge(['cuts' => [], 'weak' => false, 'norange' => false,
            'lie' => false, 'retagAfter' => null, 'unsized' => false, 'shortRange' => 0, 'starShort' => null,
            'nodigest' => false], $plan)) . "\n");
        fflush(self::$resumePipes[0]);
        while (false !== ($line = fgets(self::$resumePipes[1])) && "ready\n" !== $line) {
        }
    }

    // The requests the listener has seen since the case's plan.
    private static function gets(): array
    {
        $out = [];
        for (;;) {
            $ready = [self::$resumePipes[1]];
            $none = null;
            if (0 === (int)stream_select($ready, $none, $none, 0, 100000)) {
                return $out;
            }
            $out[] = json_decode((string)fgets(self::$resumePipes[1]), true);
        }
    }

    private static function rclient(array $opts = []): ProjectNameSDK
    {
        return new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => self::resumeListener(), 'auth' => ['active' => false],
            'feature' => ['binary' => array_merge(['active' => true], $opts)]]));
    }

    private static function resumeOffline(array $read, array $net, array $opts = []): ProjectNameSDK
    {
        return ProjectNameSDK::test([
            'entity' => [$read['entity'] => ['p1' => self::params($read['point'])]],
            'binary' => [$read['entity'] => ['p1' => [('' === $read['slot'] ? '$body' : $read['slot']) =>
                ['data' => self::version(3), 'type' => self::typed()['content-type']]]]],
            'net' => $net,
        ], ProjectNameTestRunner::atPath(['feature' => ['binary' => array_merge(['active' => true], $opts)]]));
    }

    public static function resumeCases(): array
    {
        if (self::noSlot() || null === self::readSlot() || !self::has('fs')) {
            return ['no save() to resume' => ['none']];
        }
        $names = [];
        if (self::has('resume')) {
            array_push($names, 'RS1 cut', 'RS2 cuts', 'RS3 norange', 'RS4 retag', 'RS5 restart false',
                'RS6 lie', 'RS7 weak', 'RS8 attempts', 'RS10 token', 'RO1 offline cut', 'RO3 offline stall',
                'a cut body of no declared length takes its length from the resume',
                'a resume of no declared length that stops short of the file is refused',
                'a resume of unknown total is held to its own range, and asked again');
            if (self::has('digest')) {
                array_push($names, 'RS9 digest', 'RO2 offline corrupt');
            }
            if (self::has('stream')) {
                $names[] = 'RS11 stream';
            }
        } else {
            $names[] = 'no resume plugin';
        }
        $out = [];
        foreach ($names as $n) {
            $out[$n] = [$n];
        }
        return $out;
    }

    public function test_this_sdk_has_a_save_to_resume(): void
    {
        if (self::noSlot()) {
            $this->markTestSkipped(self::NOSLOT);
        }
        $built = !isset(self::resumeCases()['no save() to resume']);
        $this->assertTrue($built || null === self::readSlot() || !self::has('fs'), 'no resume case was built');
    }

    /** @dataProvider resumeCases */
    #[DataProvider('resumeCases')]
    public function test_resume(string $name): void
    {
        if ('none' === $name) {
            $this->markTestSkipped('this SDK has no save() to resume');
        }
        self::$resumeRan++;
        try {
            $this->resumeCase($name);
        } catch (\Throwable $err) {
            self::$resumeFailed++;
            throw $err;
        }
    }

    private function resumeCase(string $name): void
    {
        $read = self::readSlot();
        $v1 = self::version(1);
        $last = self::RSIZE - 1;
        switch ($name) {
            case 'RS1 cut':
                self::plan(['cuts' => [1000]]);
                $file = self::tmpdir() . '/r.bin';
                $seen = [];
                self::h(self::rclient(), $read)->save($file, null,
                    ['progress' => function (array $p) use (&$seen): void { $seen[] = $p; }]);
                $this->assertSame($v1, file_get_contents($file));
                $gets = self::gets();
                $this->assertCount(2, $gets);
                $this->assertSame("bytes=1000-{$last}", $gets[1]['range']);
                $this->assertSame('"r1"', $gets[1]['if-range']);
                $p = end($seen);
                $this->assertSame([self::RSIZE, 2, false], [$p['count'], $p['attempt'], $p['restarted']]);
                $this->assertSame([], self::partials(dirname($file)));
                return;
            case 'a cut body of no declared length takes its length from the resume':
                self::plan(['cuts' => [1000], 'unsized' => true]);
                $file = self::tmpdir() . '/r.bin';
                $seen = [];
                self::h(self::rclient(), $read)->save($file, null,
                    ['progress' => function (array $p) use (&$seen): void { $seen[] = $p; }]);
                $this->assertSame($v1, file_get_contents($file));
                $this->assertSame('bytes=1000-', self::gets()[1]['range']);
                $this->assertSame(self::RSIZE, end($seen)['total']);
                return;
            case 'a resume of no declared length that stops short of the file is refused':
                self::plan(['cuts' => [1000], 'unsized' => true, 'shortRange' => 100, 'nodigest' => true]);
                $dir = self::tmpdir();
                $h = self::h(self::rclient(), $read);
                $this->assertSame('binary_truncated', self::refused(fn () => $h->save($dir . '/r.bin'))->sdk_code);
                $this->assertSame([], self::entries($dir));
                return;
            case 'a resume of unknown total is held to its own range, and asked again':
                self::plan(['cuts' => [1000], 'unsized' => true, 'starShort' => 2000, 'nodigest' => true]);
                $file = self::tmpdir() . '/r.bin';
                self::h(self::rclient(), $read)->save($file);
                $this->assertSame($v1, file_get_contents($file));
                $this->assertSame(['bytes=1000-', 'bytes=' . (self::RSIZE - 2000) . "-{$last}"],
                    array_column(array_slice(self::gets(), 1), 'range'));
                return;
            case 'RS2 cuts':
                self::plan(['cuts' => [500, 20000, 9000]]);
                $file = self::tmpdir() . '/r.bin';
                self::h(self::rclient(), $read)->save($file);
                $this->assertSame($v1, file_get_contents($file));
                $gets = self::gets();
                $this->assertCount(4, $gets);
                $this->assertSame(["bytes=500-{$last}", "bytes=20500-{$last}", "bytes=29500-{$last}"],
                    array_column(array_slice($gets, 1), 'range'));
                return;
            case 'RS3 norange':
                self::plan(['cuts' => [4000], 'norange' => true]);
                $file = self::tmpdir() . '/r.bin';
                $seen = [];
                self::h(self::rclient(), $read)->save($file, null,
                    ['progress' => function (array $p) use (&$seen): void { $seen[] = $p; }]);
                $this->assertSame($v1, file_get_contents($file));
                $this->assertTrue(end($seen)['restarted']);
                return;
            case 'RS4 retag':
                self::plan(['cuts' => [30000], 'retagAfter' => 1]);
                $file = self::tmpdir() . '/r.bin';
                self::h(self::rclient(), $read)->save($file);
                $this->assertSame(self::version(2), file_get_contents($file));
                $this->assertSame('"r1"', self::gets()[1]['if-range']);
                return;
            case 'RS5 restart false':
                self::plan(['cuts' => [30000], 'retagAfter' => 1]);
                $dir = self::tmpdir();
                $h = self::h(self::rclient(['restart' => false]), $read);
                $this->assertSame('binary_changed', self::refused(fn () => $h->save($dir . '/r.bin'))->sdk_code);
                $this->assertSame([], self::entries($dir));
                return;
            case 'RS6 lie':
                self::plan(['cuts' => [30000], 'retagAfter' => 1, 'lie' => true]);
                $dir = self::tmpdir();
                $h = self::h(self::rclient(), $read);
                $this->assertSame('binary_truncated', self::refused(fn () => $h->save($dir . '/r.bin'))->sdk_code);
                $this->assertSame([], self::entries($dir));
                return;
            case 'RS7 weak':
                self::plan(['cuts' => [1000], 'weak' => true]);
                $dir = self::tmpdir();
                $h = self::h(self::rclient(), $read);
                self::refused(fn () => $h->save($dir . '/r.bin', ['keepPartial' => true]));
                $this->assertCount(1, self::gets());
                $this->assertSame([], self::entries($dir));
                $this->assertNull($h->token());
                return;
            case 'RS8 attempts':
                self::plan(['cuts' => [100, 100, 100, 100]]);
                $dir = self::tmpdir();
                $h = self::h(self::rclient(['attempts' => 3]), $read);
                self::refused(fn () => $h->save($dir . '/r.bin'));
                $this->assertCount(3, self::gets());
                $this->assertSame([], self::entries($dir));
                return;
            case 'RS9 digest':
                self::plan(['cuts' => [33333]]);
                $h = self::h(self::rclient(), $read);
                $h->save(self::tmpdir() . '/r.bin');
                $this->assertSame(['algorithm' => 'sha-256', 'verified' => true], $h->info()['digest']);
                return;
            case 'RS10 token':
                self::plan(['cuts' => [5000]]);
                $dir = self::tmpdir();
                $file = $dir . '/r.bin';
                $first = self::h(self::rclient(['attempts' => 1]), $read);
                self::refused(fn () => $first->save($file, ['keepPartial' => true]));
                $token = $first->token();
                $this->assertSame([5000, self::RSIZE, '"r1"'], [$token['offset'], $token['size'], $token['etag']]);
                $this->assertStringNotContainsString($dir, json_encode($token), 'the token names a path');
                $this->assertCount(1, self::partials($dir));
                $other = self::h(self::rclient(), $read);
                foreach ([['slot' => 'other'], ['offset' => 4000], ['etag' => 'W/"r1"'], ['part' => '../x.part']] as $bad) {
                    $this->assertSame('binary_resume_invalid',
                        self::refused(fn () => $other->save($file, ['resume' => array_merge($token, $bad)]))->sdk_code,
                        json_encode($bad));
                }
                $this->assertCount(1, self::gets());
                $other->save($file, ['resume' => $token]);
                $this->assertSame($v1, file_get_contents($file));
                $gets = self::gets();
                $this->assertCount(1, $gets);
                $this->assertSame("bytes=5000-{$last}", $gets[0]['range']);
                $this->assertSame('"r1"', $gets[0]['if-range']);
                $this->assertSame([], self::partials($dir));
                return;
            case 'RS11 stream':
                self::plan(['cuts' => [1000]]);
                $reader = self::h(self::rclient(), $read)->stream();
                self::refused(function () use ($reader) {
                    foreach ($reader as $_c) {
                    }
                });
                $this->assertCount(1, self::gets());
                return;
            case 'no resume plugin':
                self::plan(['cuts' => [1000]]);
                $dir = self::tmpdir();
                $h = self::h(self::rclient(), $read);
                self::refused(fn () => $h->save($dir . '/r.bin', ['keepPartial' => true]));
                $this->assertCount(1, self::gets());
                $this->assertSame([], self::entries($dir));
                $err = self::refused(fn () => $h->save($dir . '/r.bin', ['resume' => ['binary$' => 'resume']]));
                $this->assertSame('binary_feature_inactive', $err->sdk_code);
                $this->assertStringContainsString('resume plugin', $err->getMessage());
                return;
            case 'RO1 offline cut':
                $h = self::h(self::resumeOffline($read, ['body' => ['cut' => ['after' => 12345, 'times' => 2]]]), $read);
                $file = self::tmpdir() . '/r.bin';
                $h->save($file);
                $this->assertSame(self::version(3), file_get_contents($file));
                if (self::has('digest')) {
                    $this->assertTrue($h->info()['digest']['verified'] ?? null);
                }
                return;
            case 'RO2 offline corrupt':
                $h = self::h(self::resumeOffline($read, ['body' => ['corrupt' => ['at' => 777]]]), $read);
                $dir = self::tmpdir();
                $this->assertSame('binary_digest_mismatch',
                    self::refused(fn () => $h->save($dir . '/r.bin', ['keepPartial' => true]))->sdk_code);
                $this->assertSame([], self::entries($dir));
                return;
            case 'RO3 offline stall':
                $slept = [];
                $h = self::h(self::resumeOffline($read, ['sleep' => function (mixed $ms) use (&$slept): void {
                    $slept[] = $ms;
                }, 'body' => ['stall' => ['after' => 100, 'ms' => 5]]]), $read);
                $file = self::tmpdir() . '/r.bin';
                $h->save($file);
                $this->assertSame(self::version(3), file_get_contents($file));
                $this->assertSame([5], $slept);
                return;
        }
        $this->fail('no such case: ' . $name);
    }

    // What a server, the path or the caller's own code may do to a transfer,
    // and what the SDK holds against each, mostly on a scripted system.fetch.
    // A second block, the transport's, adds listeners that close early and
    // that send a body at once.

    private const HFILE = 'FILE-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx';
    private const REASONS = [200 => 'OK', 204 => 'No Content', 206 => 'Partial Content', 300 => 'Multiple Choices',
        301 => 'Moved Permanently', 302 => 'Found', 303 => 'See Other', 304 => 'Not Modified',
        307 => 'Temporary Redirect', 308 => 'Permanent Redirect', 413 => 'Content Too Large',
        500 => 'Internal Server Error'];
    private const BIG = 1048576;
    private const CUT = 200000;

    private static int $hardRan = 0;
    private static int $hardFailed = 0;
    private static int $wireRan = 0;
    private static int $wireFailed = 0;
    private static array $dirs = [];
    private static array $listeners = [];

    private static function hfile(int $n = 1000): string
    {
        return substr(str_repeat(self::HFILE, 1 + intdiv($n, strlen(self::HFILE))), 0, $n);
    }

    // A body that counts what its consumer has pulled from it, and its close.
    private static function counted(int $chunks, int $size): object
    {
        return new class($chunks, $size) implements \IteratorAggregate {
            public int $pulls = 0;
            public bool $cancelled = false;

            public function __construct(private int $chunks, private int $size)
            {
            }

            public function getIterator(): \Generator
            {
                for (;;) {
                    $this->pulls++;
                    if ($this->chunks < $this->pulls) {
                        return;
                    }
                    yield str_repeat(chr($this->pulls & 255), $this->size);
                }
            }

            public function close(): void
            {
                $this->cancelled = true;
            }
        };
    }

    // A body that gives its pieces in turn and counts each time it is let
    // go. A piece that is a Throwable is thrown; a Closure is called first.
    private static function let(mixed ...$pieces): object
    {
        return new class($pieces) implements \IteratorAggregate {
            public int $released = 0;

            public function __construct(private array $pieces)
            {
            }

            public function getIterator(): \Generator
            {
                while ([] !== $this->pieces) {
                    $piece = array_shift($this->pieces);
                    if ($piece instanceof \Closure) {
                        $piece = $piece();
                    }
                    if ($piece instanceof \Throwable) {
                        throw $piece;
                    }
                    yield $piece;
                }
            }

            public function close(): void
            {
                $this->released++;
            }
        };
    }

    // A system.fetch that answers each request from a script, and records
    // each with the size of the body it was sent, read whole first.
    private static function scripted(callable $reply, array &$calls): \Closure
    {
        return function (string $url, array $def) use ($reply, &$calls): array {
            try {
                $body = $def['body'] ?? null;
                $size = 0;
                if (is_string($body)) {
                    $size = strlen($body);
                } elseif ($body instanceof \ProjectNameBodyReader) {
                    $size = strlen($body->readAll());
                }
                $calls[] = ['url' => $url, 'def' => $def, 'size' => $size];
                return [$reply($url, $def, count($calls)), null];
            } catch (\Throwable $err) {
                return [null, $err];
            }
        };
    }

    private static function answer(int $status, array $headers = [], mixed $body = null): array
    {
        $res = ['status' => $status, 'statusText' => self::REASONS[$status] ?? 'X', 'headers' => $headers];
        if (in_array($status, [204, 304], true) || null === $body) {
            return $res;
        }
        if (is_string($body)) {
            $res['body'] = $body;
            if (str_contains(strtolower((string)($headers['content-type'] ?? '')), 'json')) {
                $res['json'] = fn () => json_decode($body, true);
            }
        } else {
            $res['stream'] = $body;
        }
        return $res;
    }

    private static function json(string $text): array
    {
        return self::answer(200, ['content-type' => 'application/json'], $text);
    }

    private static function via(callable $fetch, array $opts = [], array $sdkopts = []): ProjectNameSDK
    {
        return new ProjectNameSDK(ProjectNameTestRunner::atPath(array_merge(['base' => 'http://api.test', 'auth' => ['active' => false]], $sdkopts, ['system' => ['fetch' => $fetch],
            'feature' => ['binary' => array_merge(['active' => true], $opts)]])));
    }

    private static function readSlot(): ?array
    {
        return self::found()['read'][0] ?? null;
    }

    private static function writeSlot(): ?array
    {
        $found = self::found();
        foreach ($found['write'] as $w) {
            foreach ($found['read'] as $r) {
                if ($r['entity'] === $w['entity'] && $r['slot'] === $w['slot']) {
                    return $w;
                }
            }
        }
        return $found['write'][0] ?? null;
    }

    private static function typed(array $extra = []): array
    {
        $media = self::readSlot()['point']['response']['media'] ?? 'application/octet-stream';
        return array_merge(['content-type' => $media], $extra);
    }

    private static function h(ProjectNameSDK $sdk, array $slot): mixed
    {
        return self::handle($sdk, $slot)[1];
    }

    private static function encode(string $text): string
    {
        return implode('', array_map(fn ($b) => sprintf('%%%02X', $b), unpack('C*', $text)));
    }

    private static function partials(string $dir): array
    {
        return array_values(array_filter(self::entries($dir), fn ($n) => str_ends_with($n, '.part')));
    }

    private static function hardDir(): string
    {
        return self::tmpdir();
    }

    private static function removeTree(string $dir): void
    {
        if (!is_dir($dir) || is_link($dir)) {
            @unlink($dir);
            return;
        }
        foreach (array_diff(scandir($dir), ['.', '..']) as $name) {
            $path = $dir . '/' . $name;
            is_dir($path) && !is_link($path) ? self::removeTree($path) : @unlink($path);
        }
        @rmdir($dir);
    }

    private static function gzip(string $data): string
    {
        return (string)gzencode($data);
    }

    // A listener in a child process, as PHP serves nothing while it waits:
    // `early` declares a megabyte and closes after a part of it; `flood`
    // sends its whole body at once; `eager` starts its answer before it has
    // read the request, and reports the size of the body that came.
    private static function listener(string $kind): string
    {
        if (isset(self::$listeners[$kind])) {
            return self::$listeners[$kind]['base'];
        }
        $media = var_export(self::typed()['content-type'], true);
        $big = self::BIG;
        $cut = self::CUT;
        $code = <<<CODE
            \$srv = stream_socket_server('tcp://127.0.0.1:0');
            fwrite(STDOUT, explode(':', stream_socket_get_name(\$srv, false))[1] . "\\n");
            fflush(STDOUT);
            \$whole = '';
            for (\$i = 0; \$i < {$big}; \$i++) { \$whole .= chr((\$i * 13 + 5) & 255); }
            for (;;) {
                \$sock = @stream_socket_accept(\$srv, -1);
                if (false === \$sock) { continue; }
                \$head = '';
                while (false !== (\$line = fgets(\$sock)) && "\\r\\n" !== \$line) { \$head .= \$line; }
                if ('eager' === '{$kind}') {
                    \$want = preg_match('/^x-want: *(.+?)\\r?\$/im', \$head, \$m) ? \$m[1] : 'application/json';
                    \$parts = 'application/json' === \$want ? ['{"id":', '"p1"}'] : ['first ', 'last'];
                    fwrite(\$sock, "HTTP/1.1 200 OK\\r\\ncontent-type: \$want\\r\\nconnection: close\\r\\n\\r\\n" . \$parts[0]);
                    \$length = preg_match('/^content-length: *(\\d+)/im', \$head, \$m) ? (int)\$m[1] : null;
                    \$got = 0;
                    do {
                        \$size = \$length ?? hexdec(trim((string)fgets(\$sock)));
                        for (\$at = 0; \$at < \$size && !feof(\$sock); \$at += strlen(\$piece)) {
                            \$piece = (string)fread(\$sock, \$size - \$at);
                        }
                        \$got += \$at;
                        if (null === \$length) { fgets(\$sock); }
                    } while (null === \$length && 0 < \$size && !feof(\$sock));
                    fwrite(STDOUT, 'ASK ' . \$got . "\\n");
                    fflush(STDOUT);
                    @fwrite(\$sock, \$parts[1]);
                } elseif ('flood' === '{$kind}') {
                    fwrite(\$sock, "HTTP/1.1 200 OK\\r\\ncontent-type: " . {$media} . "\\r\\ncontent-length: {$cut}\\r\\nconnection: close\\r\\n\\r\\n");
                    fwrite(\$sock, substr(\$whole, 0, {$cut}));
                } else {
                    // A range is answered whole from its start; each asked start is reported.
                    \$start = preg_match('/\\r?\\nrange: *bytes=(\\d+)-/i', "\\n" . \$head, \$m) ? (int)\$m[1] : null;
                    fwrite(STDOUT, 'ASK ' . (null === \$start ? '' : \$start) . "\\n");
                    fflush(STDOUT);
                    if (null === \$start) {
                        fwrite(\$sock, "HTTP/1.1 200 OK\\r\\ncontent-type: " . {$media} . "\\r\\ncontent-length: {$big}\\r\\netag: \\"t1\\"\\r\\nconnection: close\\r\\n\\r\\n");
                        fwrite(\$sock, substr(\$whole, 0, {$cut}));
                    } else {
                        \$last = {$big} - 1;
                        fwrite(\$sock, "HTTP/1.1 206 Partial Content\\r\\ncontent-type: " . {$media} . "\\r\\ncontent-length: " . ({$big} - \$start) . "\\r\\ncontent-range: bytes \$start-\$last/{$big}\\r\\netag: \\"t1\\"\\r\\nconnection: close\\r\\n\\r\\n");
                        fwrite(\$sock, substr(\$whole, \$start));
                    }
                }
                fclose(\$sock);
            }
            CODE;
        $pipes = [];
        $proc = proc_open([PHP_BINARY, '-r', $code], [0 => ['pipe', 'r'], 1 => ['pipe', 'w']], $pipes);
        $base = 'http://127.0.0.1:' . trim((string)fgets($pipes[1]));
        self::$listeners[$kind] = ['proc' => $proc, 'pipes' => $pipes, 'base' => $base];
        return $base;
    }

    // The range starts a listener was asked for since this was last read.
    private static function asks(string $kind): array
    {
        $out = [];
        for (;;) {
            $ready = [self::$listeners[$kind]['pipes'][1]];
            $none = null;
            if (0 === (int)stream_select($ready, $none, $none, 0, 100000)) {
                return $out;
            }
            $line = fgets(self::$listeners[$kind]['pipes'][1]);
            if (false === $line) {
                return $out;
            }
            if (str_starts_with($line, 'ASK ')) {
                $out[] = trim(substr($line, 4));
            }
        }
    }

    public static function hardeningCases(): array
    {
        if (null !== self::lack()) {
            return [self::lack() => ['none']];
        }
        $found = self::found();
        $names = [];
        if (null !== self::readSlot()) {
            array_push($names, 'H1 statuses', 'H2 content-range', 'H3 content-length', 'H4 short body', 'H5 options',
                'H6 digest', 'H7 error body', 'H13 explain', 'H16 release', 'H17 weak', 'H20 supplied fetch',
                'H22 read', 'H29 coded', 'A11 slots', 'A11 unread body');
            if (self::has('stream')) {
                array_push($names, 'H42 cancel unread', 'H19 slow reader', self::H45_FLUSH);
                if (self::has('digest')) {
                    $names[] = 'A6 stream prefix';
                }
            }
            if (self::has('fs')) {
                array_push($names, 'H1 conditional save', 'H8 H9 destination', 'H9 special file', 'H10 long name',
                    'H11 names', 'H12 partial', 'H14 cancel', 'H22 save', 'H27 server name', 'A11 format names');
                if (self::has('resume')) {
                    array_push($names, 'H24 continuation', 'H24 final', 'H40 continuation checked',
                        'H25 kept partial', 'H25 swapped partial', 'H26 token on error', self::H44_PARTWAY,
                        self::H44_UNCUT, self::H44_RESTART, self::H45_COMMIT, self::LETGO, self::H46_CONTINUATION,
                        self::H46_FIRST);
                    if (self::has('digest')) {
                        $names[] = 'H41 resumed digest';
                    }
                }
            }
            if (self::has('stream') && class_exists('ProjectNameMetricsFeature') && class_exists('ProjectNameAuditFeature')) {
                $names[] = 'A6 stream record';
            }
        }
        if (null !== self::writeSlot()) {
            $names[] = 'H22 B10 put';
            if (self::has('fs')) {
                array_push($names, 'H8 path source', 'H37 path source');
            }
            if (self::has('stream')) {
                array_push($names, 'stream size', 'H15 release', 'H19 slow transport');
            }
        }
        if ([] !== $found['multipart']) {
            $names[] = 'H21 multipart';
        }
        $out = [];
        foreach ($names as $n) {
            $out[$n] = [$n];
        }
        return $out;
    }

    public static function transportCases(): array
    {
        if (null !== self::lack()) {
            return [self::lack() => ['none']];
        }
        $found = self::found();
        $names = [];
        if (null !== self::readSlot()) {
            if (self::has('stream')) {
                $names[] = 'H23 slow reader';
            }
            if (self::has('fs')) {
                $names[] = 'H23 save';
                if (self::has('resume')) {
                    $names[] = 'H23 resumed';
                }
            }
            if (class_exists('ProjectNameNetsimFeature')) {
                $names[] = 'H38 body fault';
            }
            $names[] = 'H28 suffix';
            if (self::has('stream')) {
                $names[] = 'H30 idle';
            }
            $names[] = 'A11 redirect body';
        }
        if ([] !== $found['multipart']) {
            $names[] = 'H34 multipart';
        }
        if ([] !== $found['write']) {
            $names[] = 'H34 raw body';
        }
        if ((self::has('fs') || self::has('stream')) && [] !== array_merge($found['write'], $found['multipart'])) {
            $names[] = 'early answer';
        }
        $out = [];
        foreach ($names as $n) {
            $out[$n] = [$n];
        }
        return $out;
    }

    public function test_this_sdk_has_a_slot_to_harden(): void
    {
        if (null !== self::lack()) {
            $this->markTestSkipped(self::lack());
        }
        $this->assertNotEmpty(self::hardeningCases(), 'no binary slot was found');
        $this->assertNotEmpty(self::transportCases(), 'no binary slot was found');
    }

    /** @dataProvider hardeningCases */
    #[DataProvider('hardeningCases')]
    public function test_hardening(string $name): void
    {
        if ('none' === $name) {
            $this->markTestSkipped(self::lack());
        }
        self::$hardRan++;
        try {
            $this->hardening($name);
        } catch (\Throwable $err) {
            self::$hardFailed++;
            throw $err;
        }
    }

    /** @dataProvider transportCases */
    #[DataProvider('transportCases')]
    public function test_transport(string $name): void
    {
        if ('none' === $name) {
            $this->markTestSkipped(self::lack());
        }
        self::$wireRan++;
        try {
            $this->transport($name);
        } catch (\Throwable $err) {
            self::$wireFailed++;
            throw $err;
        }
    }

    // A resume's file in the hardening block: 20000 bytes, ETag "k1".
    private const KSIZE = 20000;

    private const LETGO = 'every answer the loop leaves is let go once, a broken one before the rest is asked for';

    private const H46_CONTINUATION = 'H46: an answer returned beside an error is let go';
    private const H46_FIRST = "H46: an answer returned beside an error to a save's first request is let go";

    private const H44_PARTWAY = 'H44: a write that fails partway through a chunk keeps the partial its token resumes';
    private const H44_UNCUT = 'H44: a partial that cannot be rolled back is not kept';
    private const H44_RESTART = 'H44: a restart whose truncation fails lets its answer go';

    private const H45_FLUSH = 'H45: a stream sink whose final flush fails fails the transfer';
    private const H45_COMMIT = 'H45: a save whose final sync or close fails places nothing';

    private static function kfull(): string
    {
        $out = '';
        for ($i = 0; $i < self::KSIZE; $i++) {
            $out .= chr(($i * 11 + 17) & 255);
        }
        return $out;
    }

    // The whole file's answer, whose body gives `at` bytes and then fails.
    private static function kcut(int $at, array $headers = []): array
    {
        $head = substr(self::kfull(), 0, $at);
        return self::answer(200, self::typed(array_merge(['etag' => '"k1"', 'content-length' => (string)self::KSIZE],
            $headers)), (function () use ($head) {
                yield $head;
                throw new \TypeError('cut');
            })());
    }

    // A 206 for the rest of the file from `first`, each header overridable,
    // or left out when given as null.
    private static function krest(int $first, array $over = [], ?string $body = null): array
    {
        $headers = self::typed(['etag' => '"k1"', 'content-range' => "bytes {$first}-" . (self::KSIZE - 1) . '/' . self::KSIZE,
            'content-length' => (string)(self::KSIZE - $first)]);
        foreach ($over as $name => $value) {
            if (null === $value) {
                unset($headers[$name]);
            } else {
                $headers[$name] = $value;
            }
        }
        return self::answer(206, $headers, [$body ?? substr(self::kfull(), $first)]);
    }

    // A save broken at `at` bytes that kept its partial.
    private static function kept(int $at = 5000): array
    {
        $dir = self::tmpdir();
        $file = $dir . '/k.bin';
        $calls = [];
        $h = self::h(self::via(self::scripted(fn () => self::kcut($at), $calls), ['attempts' => 1]), self::readSlot());
        $err = self::refused(fn () => $h->save($file, ['keepPartial' => true]));
        $token = $h->token();
        $part = $dir . '/' . ($token['part'] ?? '');
        return ['dir' => $dir, 'file' => $file, 'err' => $err, 'token' => $token, 'part' => $part, 'h' => $h,
            'bytes' => fn () => (string)@file_get_contents($part)];
    }

    // A save() from a token through a scripted fetch: its error, if any, and
    // how many requests it made.
    private static function resumed(array $k, callable $reply, array $opts = [], ?string $file = null): array
    {
        $calls = [];
        $h = self::h(self::via(self::scripted($reply, $calls), $opts), self::readSlot());
        $err = null;
        try {
            $h->save($file ?? $k['file'], ['resume' => $k['token']]);
        } catch (ProjectNameError $e) {
            $err = $e;
        }
        return ['err' => $err, 'calls' => count($calls), 'h' => $h];
    }

    // The whole file, with a strong validator, a quarter at a time.
    private static function quarters(): object
    {
        $full = self::kfull();
        $size = intdiv(self::KSIZE, 4);
        return self::let(...array_map(fn (int $i): string => substr($full, $i * $size, $size), range(0, 3)));
    }

    private static function kwhole(object $body, string $etag = '"k1"'): array
    {
        return self::answer(200, self::typed(['etag' => $etag, 'content-length' => (string)self::KSIZE]), $body);
    }

    // The sink's file calls, faulted through the fs plugin's own seam.
    private static function faulted(array $calls, callable $run): mixed
    {
        $was = [];
        foreach ($calls as $name => $call) {
            $prop = new \ReflectionProperty(\ProjectNameBinaryFsPlugin::class, $name);
            if (PHP_VERSION_ID < 80100) {
                $prop->setAccessible(true);
            }
            $was[$name] = [$prop, $prop->getValue()];
            $prop->setValue(null, $call);
        }
        try {
            return $run();
        } finally {
            foreach ($was as [$prop, $value]) {
                $prop->setValue(null, $value);
            }
        }
    }

    // A disk that fills: the first write passes, the second writes half of
    // what it is given, and every one after fails.
    private static function filling(): \Closure
    {
        $calls = 0;
        return function ($handle, string $data) use (&$calls): int|false {
            $calls++;
            if (2 < $calls) {
                return false;
            }
            return fwrite($handle, 2 === $calls ? substr($data, 0, intdiv(strlen($data), 2)) : $data);
        };
    }

    // A truncation that fails as ftruncate() reports one, counting each tried.
    private static function stuck(int &$tried): \Closure
    {
        return function () use (&$tried): bool {
            $tried++;
            return false;
        };
    }

    private function resumeHardening(string $name): void
    {
        $read = self::readSlot();
        $full = self::kfull();
        $calls = [];
        switch ($name) {
            case 'H24 continuation':
                $k = self::kept();
                $this->assertSame('binary_truncated', $k['err']->sdk_code);
                $before = ($k['bytes'])();
                foreach ([['no etag', ['etag' => null]], ['a weak etag', ['etag' => 'W/"k1"']],
                    ['another etag', ['etag' => '"k2"']], ['another first byte', 4000],
                    ['another total', ['content-range' => 'bytes 5000-19999/30000']],
                    ['no total', ['content-range' => 'bytes 5000-19999/*']]] as [$what, $over]) {
                    $r = self::resumed($k, fn () => is_int($over) ? self::krest($over) : self::krest(5000, $over));
                    $this->assertSame('binary_resume_invalid', $r['err']?->sdk_code, $what);
                    $this->assertSame($before, ($k['bytes'])(), $what);
                    $this->assertFalse(file_exists($k['file']), $what);
                }
                $r = self::resumed($k, fn () => self::answer(200, self::typed(['etag' => '"k2"',
                    'content-length' => (string)self::KSIZE]), $full), ['restart' => false]);
                $this->assertSame('binary_changed', $r['err']?->sdk_code);
                $this->assertSame($before, ($k['bytes'])());
                $elsewhere = $k;
                $elsewhere['token']['match'] = array_merge($k['token']['match'], ['other' => 'p2']);
                $r = self::resumed($elsewhere, fn () => self::krest(5000));
                $this->assertSame('binary_resume_invalid', $r['err']?->sdk_code);
                $this->assertSame(0, $r['calls']);
                $r = self::resumed($k, fn () => self::krest(5000, ['content-digest' => self::sha('sha-256',
                    substr($full, 5000))]));
                $this->assertNull($r['err']);
                $this->assertSame($full, file_get_contents($k['file']));
                $this->assertNotTrue($r['h']->info()['digest']['verified'] ?? null, 'a digest of the part verified the file');
                $this->assertSame([], self::partials($k['dir']));
                return;
            case 'H24 final':
                $k = self::kept();
                $r = self::resumed($k, fn () => self::krest(5000, [], substr($full, 5000) . str_repeat("\0", 100)));
                $this->assertSame('binary_truncated', $r['err']?->sdk_code);
                $this->assertSame(1, $r['calls']);
                $this->assertFalse(file_exists($k['file']));
                $dir = self::tmpdir();
                $fetch = self::scripted(fn ($_u, $_d, $n) => 1 === $n ? self::kcut(5000) : self::krest(6000), $calls);
                $this->assertSame('binary_truncated', self::refused(fn () => self::h(self::via($fetch), $read)
                    ->save($dir . '/g.bin'))->sdk_code);
                $this->assertCount(2, $calls);
                $this->assertSame([], self::entries($dir));
                return;
            case 'H40 continuation checked':
                foreach ([['another media type', ['content-type' => 'text/html']],
                    ['a coded answer', ['content-encoding' => 'gzip']]] as [$what, $over]) {
                    $dir = self::tmpdir();
                    $calls = [];
                    $fetch = self::scripted(fn ($_u, $_d, $n) => 1 === $n ? self::kcut(5000) : self::krest(5000, $over), $calls);
                    $err = self::refused(fn () => self::h(self::via($fetch), $read)->save($dir . '/g.bin',
                        ['keepPartial' => true]));
                    $this->assertSame('binary_type_unexpected', $err->sdk_code, $what);
                    $this->assertCount(2, $calls, $what);
                    $this->assertFalse(file_exists($dir . '/g.bin'), $what);
                    $this->assertSame(substr($full, 0, 5000), file_get_contents($dir . '/' . ($err->resume['part'] ?? '')),
                        $what . ': the continuation was written');

                    $bare = self::tmpdir();
                    $calls = [];
                    $fetch = self::scripted(fn ($_u, $_d, $n) => 1 === $n ? self::kcut(5000) : self::krest(5000, $over), $calls);
                    $this->assertSame('binary_type_unexpected', self::refused(fn () => self::h(self::via($fetch), $read)
                        ->save($bare . '/g.bin'))->sdk_code, $what);
                    $this->assertSame([], self::entries($bare), $what);
                    $this->assertCount(2, $calls, $what);

                    $k = self::kept();
                    $before = ($k['bytes'])();
                    $r = self::resumed($k, fn () => self::krest(5000, $over));
                    $this->assertSame('binary_type_unexpected', $r['err']?->sdk_code, $what);
                    $this->assertSame($before, ($k['bytes'])(), $what);
                    $this->assertFalse(file_exists($k['file']), $what);
                }
                return;
            case 'H41 resumed digest':
                $part = fn (string $alg) => self::sha($alg, substr($full, 5000));
                $wrong = self::sha('sha-256', 'another file');

                $k = self::kept();
                $r = self::resumed($k, fn () => self::krest(5000, ['content-digest' => $wrong]));
                $this->assertSame('binary_digest_mismatch', $r['err']?->sdk_code, 'a wrong digest of the part passed');
                $this->assertFalse(file_exists($k['file']));

                $k = self::kept();
                $before = ($k['bytes'])();
                $r = self::resumed($k, fn () => self::krest(5000, ['content-digest' => $part('sha-256')]),
                    ['digest' => ['required' => true]]);
                $this->assertSame('binary_digest_required', $r['err']?->sdk_code, 'a digest of the part stood for the file');
                $this->assertFalse(file_exists($k['file']));
                $this->assertSame($before, ($k['bytes'])());

                $k = self::kept();
                $r = self::resumed($k, fn () => self::krest(5000, ['content-digest' => $part('sha-256')]));
                $this->assertNull($r['err']);
                $this->assertNotTrue($r['h']->info()['digest']['verified'] ?? null, 'a digest of the part verified the file');

                foreach (['sha-256', 'sha-512'] as $alg) {
                    $k = self::kept();
                    $r = self::resumed($k, fn () => self::krest(5000, ['repr-digest' => self::sha($alg, $full)]),
                        ['digest' => ['required' => true]]);
                    $this->assertNull($r['err'], $alg);
                    $this->assertSame($full, file_get_contents($k['file']), $alg);
                    $this->assertSame(['algorithm' => $alg, 'verified' => true], $r['h']->info()['digest'], $alg);
                }

                $k = self::kept();
                $r = self::resumed($k, fn () => self::krest(5000, ['repr-digest' => $wrong]));
                $this->assertSame('binary_digest_mismatch', $r['err']?->sdk_code);
                $this->assertFalse(file_exists($k['file']));

                $dir = self::tmpdir();
                $fetch = self::scripted(fn ($_u, $_d, $n) => 1 === $n ? self::kcut(5000) :
                    self::krest(5000, ['content-digest' => $wrong]), $calls);
                $this->assertSame('binary_digest_mismatch', self::refused(fn () => self::h(self::via($fetch), $read)
                    ->save($dir . '/g.bin'))->sdk_code, "a continuation's wrong digest passed");
                $this->assertSame([], self::entries($dir));
                $calls = [];
                $fetch = self::scripted(fn ($_u, $_d, $n) => 1 === $n ?
                    self::kcut(5000, ['repr-digest' => self::sha('sha-256', $full)]) :
                    self::krest(5000, ['content-digest' => $part('sha-256')]), $calls);
                $h = self::h(self::via($fetch), $read);
                $h->save($dir . '/g.bin');
                $this->assertSame($full, file_get_contents($dir . '/g.bin'));
                $this->assertTrue($h->info()['digest']['verified']);
                return;
            case 'H25 kept partial':
                $k = self::kept();
                $this->assertIsString($k['token']['sha256'] ?? null, 'the token binds no content');
                $before = ($k['bytes'])();
                $victim = self::tmpdir() . '/victim.bin';
                $resume = function (?string $file = null, ?array $token = null) use ($k): string {
                    $r = self::resumed(array_merge($k, ['token' => $token ?? $k['token']]), fn () => self::krest(5000),
                        [], $file);
                    $this->assertSame(0, $r['calls']);
                    return (string)$r['err']?->sdk_code;
                };

                file_put_contents($victim, $before);
                rename($k['part'], $k['part'] . '.away');
                if (@symlink($victim, $k['part'])) {
                    $this->assertSame('binary_resume_invalid', $resume(), 'a link');
                    $this->assertSame($before, file_get_contents($victim));
                    unlink($k['part']);
                } else {
                    self::say("binary: hardening: no symbolic link on this platform; the link half is not run");
                }
                rename($k['part'] . '.away', $k['part']);

                if (@link($k['part'], $victim . '.hard')) {
                    $this->assertSame('binary_resume_invalid', $resume(), 'a second link');
                    unlink($victim . '.hard');
                }

                $other = $before;
                $other[100] = chr(ord($other[100]) ^ 0xff);
                file_put_contents($k['part'], $other);
                $this->assertSame('binary_resume_invalid', $resume(), 'other content');
                $this->assertSame($other, ($k['bytes'])());
                file_put_contents($k['part'], $before);

                $this->assertSame('binary_resume_invalid', $resume($k['dir'] . '/z.bin'), 'another destination');
                $this->assertSame('binary_resume_invalid', $resume($k['dir'] . '/k'), 'a destination it prefixes');
                $bare = $k['token'];
                unset($bare['sha256']);
                $this->assertSame('binary_resume_invalid', $resume(null, $bare), 'no hash');
                $this->assertSame($before, ($k['bytes'])());
                $this->assertFalse(file_exists($k['file']));
                return;
            case 'H25 swapped partial':
                $k = self::kept();
                $victim = self::tmpdir() . '/victim.bin';
                file_put_contents($victim, 'VICTIM');
                if (!@symlink($victim, $victim . '.probe')) {
                    self::say("binary: hardening: no symbolic link on this platform; the swap is not run");
                    $this->assertTrue(true);
                    return;
                }
                unlink($victim . '.probe');
                $swapped = false;
                $fetch = self::scripted(fn () => self::krest(5000), $calls);
                $swap = function () use (&$swapped, $k, $victim): void {
                    if ($swapped) {
                        return;
                    }
                    $swapped = true;
                    rename($k['part'], $k['part'] . '.away');
                    symlink($victim, $k['part']);
                };
                $err = self::refused(fn () => self::h(self::via($fetch), $read)->save($k['file'], ['resume' => $k['token']],
                    ['progress' => $swap]));
                $this->assertTrue($swapped, 'no progress was reported');
                $this->assertSame('binary_resume_invalid', $err->sdk_code);
                $this->assertSame('VICTIM', file_get_contents($victim));
                $this->assertFalse(file_exists($k['file']), 'the destination was written');
                return;
            case 'H26 token on error':
                $dir = self::tmpdir();
                $fetch = self::scripted(fn ($_u, $def, $n) => 1 === $n ? self::kcut(7000) :
                    (isset($def['headers']['range']) ? self::krest(7000) :
                    self::answer(200, self::typed(['etag' => '"k1"']), $full)), $calls);
                $h = self::h(self::via($fetch, ['attempts' => 1]), $read);
                $err = self::refused(fn () => $h->save($dir . '/a.bin', ['keepPartial' => true]));
                $this->assertSame(7000, $err->resume['offset'] ?? null);
                $this->assertStringNotContainsString($dir, json_encode($err), 'the error names a path');
                // The error masks a credential that the token's match holds.
                $token = $h->token();
                $this->assertSame($token, array_merge($err->resume, ['match' => $token['match']]));
                $h->save($dir . '/b.bin');
                $this->assertSame($token, $h->token());
                $h->save($dir . '/a.bin', ['resume' => $err->resume]);
                $this->assertSame($full, file_get_contents($dir . '/a.bin'));
                $this->assertNull($h->token());
                $this->assertSame(['a.bin', 'b.bin'], self::entries($dir));
                return;
            case self::H44_PARTWAY:
                $dir = self::tmpdir();
                $file = $dir . '/w.bin';
                $h = self::h(self::via(self::scripted(fn () => self::kwhole(self::quarters()), $calls)), $read);
                $err = self::faulted(['fwrite' => self::filling()],
                    fn () => self::refused(fn () => $h->save($file, ['keepPartial' => true])));
                $this->assertSame('binary_path_refused', $err->sdk_code, $err->getMessage());
                $token = $err->resume;
                $this->assertTrue(0 < ($token['offset'] ?? 0), 'the error carries no token');
                $part = $dir . '/' . $token['part'];
                $this->assertTrue(file_exists($part), "the token's partial is gone");
                clearstatcache(true, $part);
                $held = filesize($part);
                $this->assertSame($token['offset'], $held, "the partial holds {$held} bytes, its token {$token['offset']}");
                $calls = [];
                self::h(self::via(self::scripted(fn () => self::krest($token['offset']), $calls)), $read)
                    ->save($file, ['resume' => $token]);
                $this->assertSame($full, file_get_contents($file));
                $this->assertSame([], self::partials($dir));
                return;
            case self::H44_UNCUT:
                $dir = self::tmpdir();
                $file = $dir . '/w.bin';
                $h = self::h(self::via(self::scripted(fn () => self::kwhole(self::quarters()), $calls)), $read);
                $tried = 0;
                $err = self::faulted(['fwrite' => self::filling(), 'ftruncate' => self::stuck($tried)],
                    fn () => self::refused(fn () => $h->save($file, ['keepPartial' => true])));
                $this->assertSame('binary_path_refused', $err->sdk_code, $err->getMessage());
                $this->assertNull($err->resume, 'the error carries a token from ' . ($err->resume['offset'] ?? ''));
                $this->assertNull($h->token(), 'the client holds a token for the slot');
                $this->assertSame([], self::partials($dir), 'a partial is left beside the destination');
                $this->assertFalse(file_exists($file), 'the destination was written');
                $this->assertTrue(0 < $tried, 'the partial was never cut back');
                return;
            case self::H44_RESTART:
                $dir = self::tmpdir();
                $restarted = self::quarters();
                $h = self::h(self::via(self::scripted(fn ($_u, $_d, int $n): array => 1 === $n ? self::kcut(5000) :
                    self::kwhole($restarted, '"k2"'), $calls)), $read);
                $tried = 0;
                $err = self::faulted(['ftruncate' => self::stuck($tried)],
                    fn () => self::refused(fn () => $h->save($dir . '/g.bin', ['keepPartial' => true])));
                $this->assertSame('binary_path_refused', $err->sdk_code, $err->getMessage());
                $this->assertSame(2, count($calls));
                $this->assertSame(1, $restarted->released, "the restart's answer was let go {$restarted->released} time(s)");
                $this->assertSame([], self::partials($dir), 'a partial is left beside the destination');
                $this->assertNull($h->token(), 'the client holds a token for the slot');
                return;
            case self::H45_COMMIT:
                // A close that fails has still let its handle go.
                $faults = ['fflush' => fn ($handle): bool => false, 'fsync' => fn ($handle): bool => false,
                    'fclose' => fn ($handle): bool => fclose($handle) && false];
                foreach ($faults as $call => $fault) {
                    $dir = self::tmpdir();
                    $file = $dir . '/c.bin';
                    $h = self::h(self::via(self::scripted(fn () => self::kwhole(self::quarters()), $calls)), $read);
                    $err = self::faulted([$call => $fault], fn () => self::refused(fn () => $h->save($file)));
                    $this->assertSame('binary_path_refused', $err->sdk_code, $call . ': ' . $err->getMessage());
                    $this->assertFalse(file_exists($file), $call . ': the destination was written');
                    $this->assertSame([], self::partials($dir), $call . ': a partial is left beside the destination');
                }
                $k = self::kept();
                $h = self::h(self::via(self::scripted(fn () => self::krest(5000), $calls)), $read);
                $err = self::faulted(['fclose' => $faults['fclose']],
                    fn () => self::refused(fn () => $h->save($k['file'], ['resume' => $k['token']])));
                $this->assertSame('binary_path_refused', $err->sdk_code, 'resumed: ' . $err->getMessage());
                $this->assertFalse(file_exists($k['file']), 'resumed: the destination was written');
                $this->assertSame([], self::partials($k['dir']), 'resumed: a partial is left beside the destination');
                return;
        }
        $this->fail('no such case: ' . $name);
    }

    private function hardening(string $name): void
    {
        $read = self::readSlot();
        $write = self::writeSlot();
        $file = self::hfile();
        $calls = [];
        if (1 === preg_match('/^H(24|25|26|40|41|44)\b/', $name) || self::H45_COMMIT === $name) {
            $this->resumeHardening($name);
            return;
        }
        switch ($name) {
            case 'H1 statuses':
                foreach ([[204, null], [300, 'CHOICES']] as [$status, $body]) {
                    $calls = [];
                    $fetch = self::scripted(fn () => self::answer($status, self::typed(), $body), $calls);
                    $err = self::refused(fn () => self::h(self::via($fetch), $read)->bytes());
                    $this->assertSame('request_status', $err->sdk_code, (string)$status);
                    $this->assertSame($status, $err->status);
                }
                $calls = [];
                $loop = self::scripted(fn ($url) => self::answer(302, self::typed(['location' => $url]), 'NOT-THE-FILE'), $calls);
                $err = self::refused(fn () => self::h(self::via($loop), $read)->bytes());
                $this->assertSame('request_status', $err->sdk_code);
                $this->assertSame(302, $err->status);
                $this->assertCount(6, $calls);
                return;
            case 'H2 content-range':
                foreach ([[['last' => 10], 'bytes 0-9/*'], [['start' => 0, 'length' => 10], 'bytes 0-9/5'],
                    [['start' => 5, 'length' => 3], 'bytes 7-5/*'],
                    [['start' => 0, 'length' => 10], 'bytes 0-9/99999999999999999999'],
                    [['start' => 0, 'length' => 10], 'bytes +0-9/10'],
                    [['start' => 0, 'length' => 10], 'bytes 0x0-9/10']] as [$range, $header]) {
                    $fetch = self::scripted(fn () => self::answer(206, self::typed(['content-range' => $header,
                        'content-length' => '10']), substr($file, 0, 10)), $calls);
                    $this->assertSame('binary_truncated', self::refused(fn () =>
                        self::h(self::via($fetch), $read)->bytes(['range' => $range]))->sdk_code, $header);
                }
                $fetch = self::scripted(fn () => self::answer(206, self::typed(['content-range' => 'bytes 0-9/1000',
                    'content-length' => '10']), substr($file, 0, 10)), $calls);
                $this->assertSame(substr($file, 0, 10),
                    self::h(self::via($fetch), $read)->bytes(['range' => ['start' => 0, 'length' => 10]]));
                return;
            case 'H3 content-length':
                $hex = self::scripted(fn () => self::answer(200, self::typed(['content-length' => '0x10']), $file), $calls);
                $this->assertSame(strlen($file), strlen(self::h(self::via($hex), $read)->bytes()));
                $big = self::scripted(fn () => self::answer(200, self::typed(['content-length' => '99999999999999999999']),
                    $file), $calls);
                $this->assertSame('binary_too_large', self::refused(fn () => self::h(self::via($big), $read)->bytes())->sdk_code);
                if (self::has('stream')) {
                    $this->assertSame('binary_too_large', self::refused(function () use ($big, $read) {
                        foreach (self::h(self::via($big), $read)->stream() as $_c) {
                        }
                    })->sdk_code);
                }
                return;
            case 'H4 short body':
                $fetch = self::scripted(fn () => self::answer(200, self::typed(['content-length' => '10']), (function () {
                    yield str_repeat("\0", 5);
                    throw new \TypeError('terminated at /local/x');
                })()), $calls);
                $err = self::refused(fn () => self::h(self::via($fetch), $read)->bytes());
                $this->assertSame('binary_truncated', $err->sdk_code);
                $this->assertArrayNotHasKey('cause', $err->jsonSerialize());
                $this->assertStringNotContainsString('/local/x', json_encode($err) . $err->getMessage());
                return;
            case 'H5 options':
                if (self::has('stream')) {
                    // The options' own validation takes numbers only.
                    foreach ([-1, 1.5, 2 ** 60] as $bad) {
                        $fetch = self::scripted(fn () => self::answer(200, self::typed(), $file), $calls);
                        $n = 0;
                        foreach (self::h(self::via($fetch, ['size' => ['max' => $bad]]), $read)->stream() as $chunk) {
                            $n += strlen($chunk);
                        }
                        $this->assertSame(strlen($file), $n, 'size.max ' . var_export($bad, true));
                    }
                }
                $calls = [];
                $fetch = self::scripted(fn () => self::answer(200, self::typed(), $file), $calls);
                $this->assertSame('binary_range_invalid', self::refused(fn () => self::h(self::via($fetch), $read)
                    ->bytes(['range' => ['start' => 9007199254740991, 'length' => 2]]))->sdk_code);
                $this->assertCount(0, $calls);
                return;
            case 'H6 digest':
                $bad = self::scripted(fn () => self::answer(200, self::typed(['repr-digest' => 'sha-256=:not base64!:']),
                    $file), $calls);
                $this->assertSame('binary_digest_mismatch', self::refused(fn () => self::h(self::via($bad), $read)->bytes())->sdk_code);
                $twice = self::scripted(fn () => self::answer(200, self::typed(['repr-digest' =>
                    self::sha('sha-256', 'x') . ', ' . self::sha('sha-256', $file)]), $file), $calls);
                $h = self::h(self::via($twice), $read);
                $this->assertSame($file, $h->bytes());
                $this->assertSame(self::has('digest'), $h->info()['digest']['verified'] ?? null);
                return;
            case 'H7 error body':
                $body = self::counted(1024, 1024);
                $fetch = self::scripted(fn () => self::answer(500, ['content-type' => 'application/json'], $body), $calls);
                $err = self::refused(fn () => self::h(self::via($fetch), $read)->bytes());
                $this->assertSame(500, $err->status);
                $this->assertLessThanOrEqual(64 + 3, $body->pulls, 'pulled ' . $body->pulls . ' chunks of the error body');
                $this->assertTrue($body->cancelled, 'the rest of the error body was not let go');
                return;
            case 'H13 explain':
                // php hands the record back only on a failure: the body is cut
                // short after the canary has been read.
                $canary = 'H13-CANARY-' . str_repeat('z', 40);
                $fetch = self::scripted(fn () => self::answer(200, self::typed(['content-length' =>
                    (string)(strlen($canary) + 5)]), $canary), $calls);
                $err = self::refused(fn () => self::h(self::via($fetch), $read)->bytes(null, ['explain' => ['on' => true]]));
                $explain = $err->ctx()?->ctrl?->explain ?? [];
                $this->assertNotNull($explain['fetchdef'] ?? null, 'no explain record');
                $this->assertArrayNotHasKey('transfer', $explain['fetchdef']);
                $this->assertArrayNotHasKey('reopen', $explain['fetchdef']);
                $this->assertStringNotContainsString($canary, print_r($explain, true));
                return;
            case 'H16 release':
                $wrong = self::counted(10, 100);
                $fetch = self::scripted(fn () => self::answer(200, ['content-type' => 'text/html'], $wrong), $calls);
                $this->assertSame('binary_type_unexpected', self::refused(fn () => self::h(self::via($fetch), $read)->bytes())->sdk_code);
                $this->assertTrue($wrong->cancelled, 'the refused body was not let go');
                if (self::has('stream')) {
                    $left = self::counted(10, 100);
                    $fetch = self::scripted(fn () => self::answer(200, self::typed(), $left), $calls);
                    $reader = self::h(self::via($fetch), $read)->stream();
                    foreach ($reader as $_c) {
                        break;
                    }
                    unset($reader);
                    gc_collect_cycles();
                    $this->assertTrue($left->cancelled, 'an abandoned stream() did not let its body go');
                }
                return;
            case self::LETGO:
                // Every answer the loop leaves behind is let go once: a cut one
                // before the rest is asked for, a refused continuation as it
                // fails, an aborted one where the signal stopped it.
                $full = self::kfull();
                $head = 5000;
                $dir = self::tmpdir();
                $problems = [];
                $expect = function (bool $good, string $what) use (&$problems): void {
                    if (!$good) {
                        $problems[] = $what;
                    }
                };
                $whole = fn (object $body): array => self::answer(200, self::typed(['etag' => '"k1"',
                    'content-length' => (string)self::KSIZE]), $body);
                $rest = fn (int $first, object $body): array => array_merge(self::krest($first), ['stream' => $body]);
                $reset = fn () => new \RuntimeException('connection reset');
                $asked = fn (array $seen): string => '[' . implode(', ', $seen) . ']';

                $a = self::let(substr($full, 0, $head), $reset());
                $b = self::let(substr($full, $head, $head), $reset());
                $c = self::let(substr($full, 2 * $head));
                $seen = [];
                $calls = [];
                $fetch = self::scripted(function ($_u, $_d, int $n) use ($whole, $rest, $a, $b, $c, $head, &$seen): array {
                    if (1 === $n) {
                        return $whole($a);
                    }
                    $seen[] = (2 === $n ? $a : $b)->released;
                    return 2 === $n ? $rest($head, $b) : $rest(2 * $head, $c);
                }, $calls);
                self::h(self::via($fetch), $read)->save($dir . '/cut.bin');
                $this->assertSame($full, file_get_contents($dir . '/cut.bin'), 'the file is not the whole');
                $expect([1, 1] === $seen, 'cut: released before each ask ' . $asked($seen));
                $expect([1, 1, 1] === [$a->released, $b->released, $c->released],
                    "cut: released {$a->released}, {$b->released}, {$c->released}");

                $d = self::let(substr($full, 0, $head), $reset());
                $e = self::let(substr($full, $head + 1));
                $calls = [];
                $fetch = self::scripted(fn ($_u, $_d, int $n): array => 1 === $n ? $whole($d) : $rest($head + 1, $e),
                    $calls);
                $this->assertSame('binary_truncated',
                    self::refused(fn () => self::h(self::via($fetch), $read)->save($dir . '/refused.bin'))->sdk_code);
                $expect(1 === $d->released && 1 === $e->released, "refused: released {$d->released}, {$e->released}");

                $f = self::let(substr($full, 0, $head), substr($full, $head));
                $stopped = false;
                $calls = [];
                $fetch = self::scripted(fn (): array => $whole($f), $calls);
                $err = self::refused(fn () => self::h(self::via($fetch), $read)->save($dir . '/aborted.bin', null, [
                    'signal' => function () use (&$stopped): bool { return $stopped; },
                    'progress' => function () use (&$stopped): void { $stopped = true; },
                ]));
                $this->assertSame('request_aborted', $err->sdk_code);
                $expect(1 === $f->released, "aborted: released {$f->released}");

                // A supplied fetch holds its own clock, so the stalled body
                // fails as the transport's reader does at the idle limit.
                $g = self::let(substr($full, 0, $head), function () {
                    usleep(200000);
                    return \ProjectNameTransfer::timeoutError('idle', 200);
                });
                $g2 = self::let(substr($full, $head));
                $stallSeen = [];
                $calls = [];
                $fetch = self::scripted(function ($_u, $_d, int $n) use ($whole, $rest, $g, $g2, $head, &$stallSeen): array {
                    if (1 === $n) {
                        return $whole($g);
                    }
                    $stallSeen[] = $g->released;
                    return $rest($head, $g2);
                }, $calls);
                self::h(self::via($fetch, ['idle' => 200]), $read)->save($dir . '/stall.bin');
                $this->assertSame($full, file_get_contents($dir . '/stall.bin'), 'the stalled file is not the whole');
                $expect([1] === $stallSeen && 1 === $g->released && 1 === $g2->released,
                    'stall: at ask ' . $asked($stallSeen) . ", released {$g->released}, {$g2->released}");

                $s1 = self::let(substr($full, 0, $head));
                $s2 = self::let(substr($full, $head));
                $shortSeen = [];
                $calls = [];
                $fetch = self::scripted(function ($_u, $_d, int $n) use ($whole, $rest, $s1, $s2, $head, &$shortSeen): array {
                    if (1 === $n) {
                        return $whole($s1);
                    }
                    $shortSeen[] = $s1->released;
                    return $rest($head, $s2);
                }, $calls);
                self::h(self::via($fetch), $read)->save($dir . '/short.bin');
                $this->assertSame($full, file_get_contents($dir . '/short.bin'), 'the short file is not the whole');
                $expect([1] === $shortSeen && 1 === $s1->released && 1 === $s2->released,
                    'short: at ask ' . $asked($shortSeen) . ", released {$s1->released}, {$s2->released}");
                $this->assertSame([], $problems, implode('; ', $problems));
                return;
            case self::H46_CONTINUATION:
            case self::H46_FIRST:
                // A transport of the caller's may return an answer and an error at once.
                $first = self::H46_FIRST === $name;
                $full = self::kfull();
                $besideError = function (?object $body) use ($read, $first): array {
                    $asked = 0;
                    $fetch = function (string $_u, array $_d) use ($body, $first, &$asked): array {
                        $asked++;
                        if (!$first && 1 === $asked) {
                            return [self::kcut(5000), null];
                        }
                        $answer = null === $body ? null : ($first ? self::answer(200,
                            self::typed(['etag' => '"k1"', 'content-length' => (string)self::KSIZE]), $body) :
                            array_merge(self::krest(5000), ['stream' => $body]));
                        return [$answer, new \RuntimeException('read: connection reset by peer')];
                    };
                    try {
                        self::h(self::via($fetch, ['attempts' => 2]), $read)->save(self::tmpdir() . '/e.bin');
                    } catch (\Throwable $err) {
                        return [$asked, $err];
                    }
                    throw new \RuntimeException('expected a refusal');
                };
                $failure = fn (\Throwable $err): array => [get_class($err),
                    $err instanceof ProjectNameError ? $err->sdk_code : '', $err->getMessage()];
                [, $alone] = $besideError(null);
                $beside = self::let($first ? $full : substr($full, 5000));
                [$asked, $err] = $besideError($beside);
                $this->assertSame($first ? 1 : 2, $asked, "{$asked} request(s)");
                $this->assertSame($failure($alone), $failure($err), 'the save failed otherwise than with the error alone');
                $this->assertSame(1, $beside->released,
                    "the answer returned beside the error was let go {$beside->released} time(s)");
                return;
            case 'H17 weak':
                $fetch = self::scripted(fn () => self::answer(200, self::typed(), $file), $calls);
                $sdk = self::via($fetch);
                [$ent, $h] = self::handle($sdk, $read);
                $h->bytes();
                $feature = $sdk->_binary;
                foreach (['mine', 'infos'] as $field) {
                    $prop = new \ReflectionProperty($feature, $field);
                    if (PHP_VERSION_ID < 80100) {
                        $prop->setAccessible(true);
                    }
                    $this->assertInstanceOf(\WeakMap::class, $prop->getValue($feature), $field);
                }
                $this->assertSame(200, $h->info()['status'] ?? null);
                return;
            case 'H20 supplied fetch':
                $calls = [];
                $hop = self::scripted(fn () => self::answer(302, self::typed(['location' => 'http://elsewhere.test/f']), ''), $calls);
                $this->assertSame('binary_redirect_refused', self::refused(fn () => self::h(self::via($hop), $read)->bytes())->sdk_code);
                $this->assertSame('manual', $calls[0]['def']['redirect'] ?? null);
                $followed = self::scripted(fn () => array_merge(self::answer(200, self::typed(), $file),
                    ['redirected' => true, 'url' => 'http://elsewhere.test/f']), $calls);
                $this->assertSame('binary_redirect_refused', self::refused(fn () => self::h(self::via($followed), $read)->bytes())->sdk_code);
                $moved = self::scripted(fn () => array_merge(self::answer(200, self::typed(), $file),
                    ['url' => 'http://elsewhere.test/f']), $calls);
                $this->assertSame('binary_redirect_refused', self::refused(fn () => self::h(self::via($moved), $read)->bytes())->sdk_code);
                return;
            case 'H22 read':
                $progress = function (): void {
                    throw new \RuntimeException('CALLER-CALLBACK');
                };
                $calls = [];
                $fetch = self::scripted(fn () => self::answer(200, self::typed(), $file), $calls);
                $this->assertSame($file, self::h(self::via($fetch), $read)->bytes(null, ['progress' => $progress]));
                $this->assertCount(1, $calls);
                if (self::has('stream')) {
                    $got = '';
                    foreach (self::h(self::via($fetch), $read)->stream(null, ['progress' => $progress]) as $chunk) {
                        $got .= $chunk;
                    }
                    $this->assertSame($file, $got);
                }
                return;
            case 'H29 coded':
                $coded = self::gzip($file);
                $digests = ['content-digest' => self::sha('sha-256', $coded), 'repr-digest' => self::sha('sha-256', $coded)];
                $fetch = self::scripted(fn () => self::answer(200, self::typed(['content-encoding' => 'gzip'] + $digests), $file), $calls);
                $h = self::h(self::via($fetch, ['identity' => false]), $read);
                $this->assertSame($file, $h->bytes());
                $this->assertSame(['algorithm' => 'sha-256', 'verified' => false, 'reason' => 'coded'], $h->info()['digest']);
                $this->assertSame('binary_digest_required', self::refused(fn () => self::h(self::via($fetch,
                    ['identity' => false, 'digest' => ['required' => true]]), $read)->bytes())->sdk_code);
                foreach (['identity, identity', ' IDENTITY ,identity'] as $listed) {
                    $fetch = self::scripted(fn () => self::answer(200, self::typed(['content-encoding' => $listed,
                        'repr-digest' => self::sha('sha-256', $file)]), $file), $calls);
                    $one = self::h(self::via($fetch), $read);
                    $this->assertSame($file, $one->bytes(), $listed);
                    $this->assertSame(self::has('digest'), $one->info()['digest']['verified'] ?? null, $listed);
                }
                return;
            case 'A11 slots':
                $fetch = self::scripted(fn () => self::answer(200, self::typed(['repr-digest' =>
                    '__proto__=:AAAA:, constructor=x, ' . self::sha('sha-256', $file)]), $file), $calls);
                $h = self::h(self::via($fetch), $read);
                $h->bytes();
                $this->assertSame(self::has('digest'), $h->info()['digest']['verified'] ?? null);
                foreach (self::found()['read'] as $named) {
                    if ('' === $named['slot']) {
                        continue;
                    }
                    [$ent] = self::handle(self::via($fetch), $named);
                    foreach (['toString', '__proto__', 'constructor', 'nope'] as $slot) {
                        $this->assertSame('binary_slot_unknown', self::refused(fn () => $ent->binary($slot)->info())->sdk_code, $slot);
                    }
                    break;
                }
                return;
            case 'A11 unread body':
                foreach ([304, 200] as $status) {
                    $body = self::counted(10, 10);
                    $fetch = self::scripted(fn () => ['status' => $status, 'statusText' => 'x',
                        'headers' => ['content-type' => 304 === $status ? self::typed()['content-type'] : 'text/html'],
                        'stream' => $body], $calls);
                    self::refused(fn () => self::h(self::via($fetch), $read)->bytes());
                    $this->assertTrue($body->cancelled, 'the body of a ' . $status . ' was not let go');
                }
                return;
            case 'H42 cancel unread':
                foreach ([1, 2] as $times) {
                    $body = self::counted(64, 1024);
                    $fetch = self::scripted(fn () => self::answer(200, self::typed(), $body), $calls);
                    $reader = self::h(self::via($fetch), $read)->stream();
                    for ($i = 0; $i < $times; $i++) {
                        $reader->cancel();
                    }
                    $this->assertTrue($body->cancelled, $times . ': the response of an unread stream was kept open');
                    $this->assertSame(0, $body->pulls);
                }
                return;
            case 'H19 slow reader':
                $body = self::counted(64, 1024);
                $fetch = self::scripted(fn () => self::answer(200, self::typed(), $body), $calls);
                $taken = 0;
                foreach (self::h(self::via($fetch), $read)->stream() as $_c) {
                    if (3 <= ++$taken) {
                        break;
                    }
                }
                $this->assertLessThanOrEqual($taken + 3, $body->pulls, 'pulled ' . $body->pulls . ' for ' . $taken . ' read');
                return;
            case self::H45_FLUSH:
                // A stream is committed by its flush.
                $piped = function (bool $flushes) use ($read, $file, &$calls): \Throwable {
                    FullStream::$writes = $flushes;
                    $sink = fopen(FullStream::SCHEME . '://sink', 'wb');
                    try {
                        self::h(self::via(self::scripted(fn () => self::answer(200, self::typed(), $file), $calls)),
                            $read)->pipe($sink);
                    } catch (\Throwable $err) {
                        return $err;
                    } finally {
                        fclose($sink);
                    }
                    $this->fail('the pipe was not refused');
                };
                stream_wrapper_register(FullStream::SCHEME, FullStream::class);
                try {
                    $wrote = $piped(false);
                    $flushed = $piped(true);
                } finally {
                    stream_wrapper_unregister(FullStream::SCHEME);
                }
                $this->assertSame(strlen($file), FullStream::$took, 'the flush came before the last write');
                $this->assertSame([get_class($wrote), $wrote->getMessage()], [get_class($flushed), $flushed->getMessage()]);
                return;
            case 'A6 stream prefix':
                $fetch = self::scripted(fn () => self::answer(200, self::typed(['repr-digest' => self::sha('sha-256', 'other')]),
                    $file), $calls);
                $reader = self::h(self::via($fetch), $read)->stream();
                $err = self::refused(function () use ($reader) {
                    foreach ($reader as $_c) {
                    }
                });
                $this->assertSame('binary_digest_mismatch', $err->sdk_code);
                $this->assertSame(1, preg_match('/^\w+SDK: \w+: The file does not match/', $err->getMessage()), $err->getMessage());
                return;
            case 'A6 stream record':
                $fetch = self::scripted(fn () => self::answer(200, self::typed(['content-length' => (string)strlen($file)]), $file), $calls);
                $sdk = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://api.test', 'auth' => ['active' => false], 'system' => ['fetch' => $fetch],
                    'feature' => ['binary' => ['active' => true], 'metrics' => ['active' => true], 'audit' => ['active' => true]]]));
                $h = self::h($sdk, $read);
                $size = 0;
                foreach ($h->stream() as $chunk) {
                    $size += strlen($chunk);
                }
                $this->assertSame(strlen($file), $size);
                $records = $sdk->_audit['records'];
                $this->assertNull($sdk->_metrics['total']['bytes'] ?? null);
                $this->assertTrue(end($records)['streamed'] ?? null);
                $this->assertArrayNotHasKey('bytes', end($records));
                $this->assertSame($file, $h->bytes());
                $records = $sdk->_audit['records'];
                $this->assertSame(['read' => strlen($file), 'written' => 0], $sdk->_metrics['total']['bytes']);
                $this->assertSame(strlen($file), end($records)['bytes']);
                $this->assertArrayNotHasKey('streamed', end($records));
                return;
            case 'H1 conditional save':
                $dir = self::hardDir();
                file_put_contents($dir . '/keep.wav', 'PRECIOUS-LOCAL-COPY');
                $fetch = self::scripted(fn () => self::answer(304, self::typed(['etag' => '"v1"'])), $calls);
                $err = self::refused(fn () => self::h(self::via($fetch), $read)->save($dir . '/keep.wav',
                    ['overwrite' => true, 'ifNoneMatch' => '"v1"']));
                $this->assertSame('request_status', $err->sdk_code);
                $this->assertSame(304, $err->status);
                $this->assertSame('PRECIOUS-LOCAL-COPY', file_get_contents($dir . '/keep.wav'));
                $this->assertSame(['keep.wav'], self::entries($dir));
                return;
            case 'H8 H9 destination':
                $dir = self::hardDir();
                foreach ([[$dir . '/no-such-sub/x.wav', 'no-such-sub'], [$dir . '/' . str_repeat('n', 300) . '.wav', 'nnnnnnnnnn']]
                    as [$path, $secret]) {
                    $calls = [];
                    $fetch = self::scripted(fn () => self::answer(200, self::typed(), $file), $calls);
                    $ctrl = ['explain' => []];
                    $err = self::refused(fn () => self::h(self::via($fetch), $read)->save($path, null, $ctrl));
                    $this->assertSame('binary_path_refused', $err->sdk_code, $err->getMessage());
                    $this->assertCount(0, $calls);
                    $text = $err->getMessage() . json_encode($err) . print_r($ctrl, true);
                    $this->assertStringNotContainsString($dir, $text);
                    $this->assertStringNotContainsString($secret, $text);
                }
                file_put_contents($dir . '/plain-file', 'x');
                $fetch = self::scripted(fn () => self::answer(200, self::typed(), $file), $calls);
                $err = self::refused(fn () => self::h(self::via($fetch), $read)->save($dir . '/plain-file/x.wav'));
                $this->assertSame('binary_path_refused', $err->sdk_code);
                $this->assertStringNotContainsString($dir, $err->getMessage());
                return;
            case 'H9 special file':
                $dir = self::hardDir();
                $fifo = $dir . '/pipe';
                if (function_exists('posix_mkfifo') && posix_mkfifo($fifo, 0600)) {
                    $calls = [];
                    $fetch = self::scripted(fn () => self::answer(200, self::typed(), $file), $calls);
                    $this->assertSame('binary_path_refused', self::refused(fn () => self::h(self::via($fetch), $read)
                        ->save($fifo, ['overwrite' => true]))->sdk_code);
                    $this->assertCount(0, $calls);
                } else {
                    self::say("binary: hardening: no FIFO on this platform; the destination half is not run");
                }
                if (file_exists('/dev/zero')) {
                    $fetch = self::scripted(fn () => self::answer(200, self::typed(), $file), $calls);
                    $this->assertSame('binary_source_refused', self::refused(fn () => self::via($fetch)->binary()->path('/dev/zero'))->sdk_code);
                }
                return;
            case 'H10 long name':
                foreach ([str_repeat('a', 246) . '.wav', str_repeat("\u{e9}", 150) . '.wav'] as $long) {
                    $dir = self::hardDir();
                    $fetch = self::scripted(fn () => self::answer(200, self::typed(['content-disposition' =>
                        "attachment; filename*=UTF-8''" . self::encode($long)]), $file), $calls);
                    self::h(self::via($fetch), $read)->saveInto($dir);
                    $saved = self::entries($dir)[0];
                    $this->assertLessThanOrEqual(255, strlen($saved), $saved);
                    $this->assertTrue(mb_check_encoding($saved, 'UTF-8'), 'cut inside a character');
                    $this->assertTrue(str_starts_with($long, (string)preg_replace('/\.wav$/', '', $saved)) || $saved === $long, $saved);
                    $this->assertSame([], self::partials($dir));
                }
                return;
            case 'H11 names':
                foreach ([['attachment; filename=".bashrc"', 'bashrc'],
                    ["attachment; filename*=UTF-8''" . self::encode("invoice\u{202e}txt.exe"), 'invoicetxt.exe'],
                    ["attachment; filename*=UTF-8''" . self::encode("a\u{85}b\u{2028}c.wav"), 'abc.wav'],
                    ["attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", 'plain.wav'],
                    ["attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%FF.wav", 'plain.wav'],
                    ["attachment; filename*=UTF-8''%E3%80%80", null]] as [$header, $want]) {
                    $this->savedAs($header, $want);
                }
                return;
            case 'A11 format names':
                foreach ([["attachment; filename*=UTF-8''" . self::encode("invoice\u{61c}txt.exe"), 'invoicetxt.exe'],
                    ["attachment; filename*=UTF-8''" . self::encode("pay\u{200b}pal.exe"), 'paypal.exe'],
                    ["attachment; filename*=UTF-8''" . self::encode("\u{feff}report.pdf"), 'report.pdf'],
                    ["attachment; filename*=UTF-8''" . self::encode("\u{200b}"), null],
                    ["attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", "safe.txt; filename=UTF-8''evil.exe"],
                    ['attachment; xfilename="chosen.exe"', null],
                    ["attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", 'a.wav']] as [$header, $want]) {
                    $this->savedAs($header, $want);
                }
                return;
            case 'H12 partial':
                $dir = self::hardDir();
                $fetch = self::scripted(fn () => self::answer(200, self::typed(), $file), $calls);
                self::h(self::via($fetch), $read)->save($dir . '/p.wav', null, ['progress' => function (): void {
                    throw new \RuntimeException('caller');
                }]);
                $this->assertSame(['p.wav'], self::entries($dir));
                $broken = self::hardDir();
                $fetch = self::scripted(fn () => self::answer(200, self::typed(['content-length' => (string)strlen($file)]),
                    (function () use ($file) {
                        yield substr($file, 0, 100);
                        throw new \TypeError('cut');
                    })()), $calls);
                self::refused(fn () => self::h(self::via($fetch), $read)->save($broken . '/p.wav'));
                $this->assertSame([], self::entries($broken));
                return;
            case 'H14 cancel':
                self::begin('stall');
                $dir = self::hardDir();
                // php runs one task: the other side's cancel is a signal that
                // turns true a moment after the stall begins.
                $at = null;
                $began = microtime(true);
                $err = self::refused(fn () => self::h(self::client(), $read)->save($dir . '/s.wav', null, [
                    'signal' => function () use (&$at): bool { return null !== $at && $at <= microtime(true); },
                    'progress' => function () use (&$at): void { $at ??= microtime(true) + 0.05; },
                ]));
                $this->assertSame('request_aborted', $err->sdk_code);
                $this->assertLessThan(10, microtime(true) - $began, 'the stalled read was not interrupted');
                $this->assertSame([], self::entries($dir));
                self::begin(null);
                return;
            case 'H22 save':
                $dir = self::hardDir();
                $calls = [];
                $fetch = self::scripted(fn () => self::answer(200, self::typed(['etag' => '"k1"']), $file), $calls);
                $h = self::h(self::via($fetch), $read);
                $seen = [];
                $h->save($dir . '/g.bin', null, ['progress' => function () use (&$seen, $h): void {
                    $seen[] = $h->info()['status'] ?? null;
                    throw new \RuntimeException('CALLER-CALLBACK');
                }]);
                $this->assertSame($file, file_get_contents($dir . '/g.bin'));
                $this->assertCount(1, $calls);
                $this->assertSame(200, $h->info()['status']);
                $this->assertSame(200, end($seen), 'the final report came before the record');
                $this->assertSame(['g.bin'], self::entries($dir));
                return;
            case 'H27 server name':
                $dir = self::hardDir();
                file_put_contents($dir . '/keep-me.cfg', 'LOCAL');
                $fetch = self::scripted(fn () => self::answer(200, self::typed(['content-disposition' =>
                    'attachment; filename="keep-me.cfg"']), $file), $calls);
                $err = self::refused(fn () => self::h(self::via($fetch), $read)->saveInto($dir, ['overwrite' => true, 'name' => 'mine.bin']));
                $this->assertSame('binary_exists', $err->sdk_code);
                $this->assertStringContainsString('keep-me.cfg', $err->getMessage());
                $this->assertStringContainsString('server', $err->getMessage());
                $this->assertStringNotContainsString($dir, $err->getMessage());
                $this->assertSame('LOCAL', file_get_contents($dir . '/keep-me.cfg'));
                $this->assertSame(['keep-me.cfg'], self::entries($dir));
                file_put_contents($dir . '/mine.bin', 'OLD');
                $fetch = self::scripted(fn () => self::answer(200, self::typed(), $file), $calls);
                self::h(self::via($fetch), $read)->saveInto($dir, ['overwrite' => true, 'name' => 'mine.bin']);
                $this->assertSame($file, file_get_contents($dir . '/mine.bin'));
                return;
            case 'H22 B10 put':
                $progress = function (): void {
                    throw new \RuntimeException('CALLER-CALLBACK');
                };
                $fetch = self::scripted(fn () => self::json('{}'), $calls);
                $sdk = self::via($fetch);
                $h = self::h($sdk, $write);
                $h->put(str_repeat("\0", 300), null, ['progress' => $progress]);
                $this->assertSame(300, $h->info()['size']);
                if (self::has('stream')) {
                    $h->put($sdk->binary()->stream([str_repeat("\0", 400)], ['size' => 400]), null, ['progress' => $progress]);
                    $this->assertSame(400, $h->info()['size']);
                }
                return;
            case 'H8 path source':
                $dir = self::hardDir();
                $src = $dir . '/secret-source-name.wav';
                file_put_contents($src, $file);
                $sdk = self::via(self::scripted(fn () => self::json('{}'), $calls));
                $source = $sdk->binary()->path($src);
                unlink($src);
                $err = self::refused(fn () => self::h($sdk, $write)->put($source));
                $this->assertSame('binary_source_refused', $err->sdk_code, $err->getMessage());
                $text = $err->getMessage() . json_encode($err);
                $this->assertStringNotContainsString($dir, $text);
                $this->assertStringNotContainsString('secret-source-name', $text);
                return;
            case 'H37 path source':
                $dir = self::hardDir();
                $src = $dir . '/src.bin';
                $sdk = self::via(self::scripted(fn () => self::json('{}'), $calls));
                file_put_contents($src, $file);
                $same = $sdk->binary()->path($src);
                file_put_contents($src . '.new', str_repeat("\x01", strlen($file)));
                rename($src . '.new', $src);
                $this->assertSame('binary_source_refused', self::refused(fn () => self::h($sdk, $write)->put($same))->sdk_code);
                $fifo = $sdk->binary()->path($src);
                unlink($src);
                if (function_exists('posix_mkfifo') && posix_mkfifo($src, 0600)) {
                    $began = microtime(true);
                    $this->assertSame('binary_source_refused', self::refused(fn () => self::h($sdk, $write)->put($fifo))->sdk_code);
                    $this->assertLessThan(5, microtime(true) - $began, 'the open blocked');
                } else {
                    self::say("binary: hardening: no FIFO on this platform; the FIFO half is not run");
                }
                return;
            case 'stream size':
                foreach ([10, 3] as $size) {
                    $sdk = self::via(self::scripted(fn () => self::json('{}'), $calls));
                    $source = $sdk->binary()->stream([str_repeat("\0", 5)], ['size' => $size]);
                    $this->assertSame('binary_source_refused', self::refused(fn () => self::h($sdk, $write)->put($source))->sdk_code,
                        'size ' . $size);
                }
                return;
            case 'H15 release':
                $stream = fopen('php://temp', 'w+b');
                fwrite($stream, str_repeat("\0", 4096));
                rewind($stream);
                $sdk = self::via(fn () => [self::answer(413, ['content-type' => 'application/json'], '{}'), null]);
                $this->assertSame(413, self::refused(fn () => self::h($sdk, $write)->put($sdk->binary()->stream($stream)))->status);
                $this->assertFalse(is_resource($stream), "the caller's stream was not closed");
                return;
            case 'H19 slow transport':
                $produced = 0;
                $seen = -1;
                $sdk = self::via(function (string $_url, array $def) use (&$produced, &$seen): array {
                    $def['body']->read(1024);
                    $def['body']->read(1024);
                    $seen = $produced;
                    return [self::answer(413, ['content-type' => 'application/json'], '{}'), null];
                });
                $source = $sdk->binary()->stream((function () use (&$produced) {
                    for (;;) {
                        $produced++;
                        yield str_repeat("\0", 1024);
                    }
                })());
                self::refused(fn () => self::h($sdk, $write)->put($source));
                $this->assertTrue(0 <= $seen && $seen <= 2 + 3, 'produced ' . $seen . ' chunks for 2 read');
                return;
            case 'H21 multipart':
                $multi = self::found()['multipart'][0];
                [$field, $select] = self::multiField($multi);
                foreach ([302, 301] as $status) {
                    $fetch = self::scripted(fn ($_u, $def) => 'POST' === $def['method'] ?
                        self::answer($status, ['location' => '/elsewhere'], '') : self::json('{"id":"p1"}'), $calls);
                    $sdk = self::via($fetch);
                    $err = self::refused(fn () => $sdk->{$multi['accessor']}()->{$multi['op']}(array_merge(
                        self::params($multi['point']), $select, [$field['name'] => $sdk->binary()->bytes($file)])));
                    $this->assertSame('binary_redirect_refused', $err->sdk_code, (string)$status);
                }
                $calls = [];
                $fetch = self::scripted(fn ($_u, $def) => 'POST' === $def['method'] ?
                    self::answer(303, ['location' => '/done'], '') : self::json('{"id":"p1"}'), $calls);
                $sdk = self::via($fetch);
                $sdk->{$multi['accessor']}()->{$multi['op']}(array_merge(self::params($multi['point']), $select,
                    [$field['name'] => $sdk->binary()->bytes($file)]));
                $this->assertSame(['POST', 'GET'], array_map(fn ($c) => $c['def']['method'], $calls));
                return;
        }
        throw new \LogicException('no hardening case ' . $name);
    }

    private static function multiField(array $multi): array
    {
        foreach ($multi['point']['body']['fields'] as $field) {
            if (true === ($field['binary'] ?? null)) {
                $action = $multi['point']['select']['$action'] ?? null;
                return [$field, null === $action ? [] : ['$action' => $action]];
            }
        }
        throw new \LogicException('no binary field');
    }

    private function savedAs(string $header, ?string $want): void
    {
        $dir = self::hardDir();
        $calls = [];
        $fetch = self::scripted(fn () => self::answer(200, self::typed(['content-disposition' => $header]), self::hfile()), $calls);
        $h = self::h(self::via($fetch), self::readSlot());
        if (null === $want) {
            $this->assertSame('binary_path_refused', self::refused(fn () => $h->saveInto($dir))->sdk_code, $header);
        } else {
            $h->saveInto($dir);
            $this->assertSame([$want], self::entries($dir), $header);
        }
    }

    private function transport(string $name): void
    {
        $read = self::readSlot();
        $file = self::hfile();
        $calls = [];
        $client = fn (string $base, array $opts = []) => new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => $base, 'auth' => ['active' => false],
            'feature' => ['binary' => array_merge(['active' => true], $opts)]]));
        switch ($name) {
            case 'H23 slow reader':
                $took = 0;
                $err = self::refused(function () use ($client, $read, &$took) {
                    self::h($client(self::listener('early')), $read)->pipe(function (string $chunk) use (&$took): void {
                        $took += strlen($chunk);
                        usleep(15000);
                    });
                });
                $this->assertSame('binary_truncated', $err->sdk_code, $err->getMessage());
                $this->assertLessThan(self::BIG, $took);
                return;
            case 'H23 save':
                $dir = self::hardDir();
                $err = self::refused(fn () => self::h($client(self::listener('early'), ['attempts' => 1]), $read)
                    ->save($dir . '/early.bin'));
                $this->assertSame('binary_truncated', $err->sdk_code, $err->getMessage());
                $this->assertSame([], self::entries($dir));
                return;
            case 'H23 resumed':
                self::listener('early');
                self::asks('early');
                $file = self::hardDir() . '/resumed.bin';
                self::h($client(self::listener('early')), $read)->save($file);
                $asked = self::asks('early');
                $this->assertCount(2, $asked, json_encode($asked));
                $this->assertSame('', $asked[0]);
                $this->assertTrue(0 < (int)$asked[1] && (int)$asked[1] <= self::CUT, json_encode($asked));
                $whole = '';
                for ($i = 0; $i < self::BIG; $i++) {
                    $whole .= chr(($i * 13 + 5) & 255);
                }
                $this->assertSame(hash('sha256', $whole), hash_file('sha256', $file));
                return;
            case 'H38 body fault':
                $calls = [];
                $fetch = self::scripted(fn ($url) => str_contains($url, '/plain') ?
                    self::json('{"id":"p1","pad":"' . str_repeat('z', 40) . '"}') : self::answer(200, self::typed(), $file), $calls);
                $sdk = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://api.test', 'auth' => ['active' => false], 'system' => ['fetch' => $fetch],
                    'feature' => ['binary' => ['active' => true],
                        'netsim' => ['active' => true, 'body' => ['cut' => ['after' => 10], 'corrupt' => ['at' => 2]]]]]));
                $plain = $sdk->direct(['path' => '/plain']);
                $this->assertTrue($plain['ok']);
                $this->assertSame(['id' => 'p1', 'pad' => str_repeat('z', 40)], $plain['data']);
                $this->assertSame('binary_truncated', self::refused(fn () => self::h($sdk, $read)->bytes())->sdk_code);
                $this->assertSame($file, self::h($sdk, $read)->bytes());
                return;
            case 'H28 suffix':
                $short = self::scripted(fn () => self::answer(206, self::typed(['content-range' => 'bytes 998-999/1000',
                    'content-length' => '2']), substr($file, 0, 2)), $calls);
                $this->assertSame('binary_truncated', self::refused(fn () => self::h(self::via($short), $read)
                    ->bytes(['range' => ['last' => 100]]))->sdk_code);
                $whole = self::scripted(fn () => self::answer(206, self::typed(['content-range' => 'bytes 0-69/70',
                    'content-length' => '70']), substr($file, 0, 70)), $calls);
                $this->assertSame(substr($file, 0, 70), self::h(self::via($whole), $read)->bytes(['range' => ['last' => 100]]));
                return;
            case 'H30 idle':
                // Each reader waits once, half as long again as the idle limit;
                // the network, which sent the whole body at once, never does.
                // The three run one after another: the test has one thread.
                $opts = ['idle' => 1000];
                $wait = 1500000;
                $got = 0;
                foreach (self::h($client(self::listener('flood'), $opts), $read)->stream() as $chunk) {
                    if (0 === $got) {
                        usleep($wait);
                    }
                    $got += strlen($chunk);
                }
                $this->assertSame(self::CUT, $got);
                $piped = 0;
                self::h($client(self::listener('flood'), $opts), $read)->pipe(function (string $chunk) use (&$piped, $wait): void {
                    if (0 === $piped) {
                        usleep($wait);
                    }
                    $piped += strlen($chunk);
                });
                $this->assertSame(self::CUT, $piped);
                $unread = self::h($client(self::listener('flood'), $opts), $read)->stream();
                usleep($wait);
                $late = 0;
                foreach ($unread as $chunk) {
                    $late += strlen($chunk);
                }
                $this->assertSame(self::CUT, $late);
                return;
            case 'A11 redirect body':
                $released = [];
                $body = function (string $tag) use (&$released): object {
                    return new class($tag, $released) implements \IteratorAggregate {
                        public function __construct(private string $tag, private array &$released)
                        {
                        }

                        public function getIterator(): \Generator
                        {
                            yield 'x';
                        }

                        public function close(): void
                        {
                            $this->released[] = $this->tag;
                        }
                    };
                };
                $hop = self::scripted(fn ($url) => str_ends_with($url, '/g') ? self::answer(200, self::typed(), self::hfile()) :
                    ['status' => 302, 'statusText' => 'Found', 'headers' => ['location' => '/g'], 'stream' => $body('hop')], $calls);
                $this->assertSame($file, self::h(self::via($hop), $read)->bytes());
                $away = self::scripted(fn () => ['status' => 302, 'statusText' => 'Found',
                    'headers' => ['location' => 'http://elsewhere.test/f'], 'stream' => $body('away')], $calls);
                $this->assertSame('binary_redirect_refused', self::refused(fn () => self::h(self::via($away), $read)->bytes())->sdk_code);
                $this->assertSame(['hop', 'away'], $released);
                return;
            // A server may start its answer before it has read the request: neither is cut.
            case 'early answer':
                $sends = [];
                foreach (self::found()['write'] as $write) {
                    $select = '' === $write['slot'] ? [] : ['$action' => $write['slot']];
                    $sends = [
                        fn ($sdk, $source) => self::h($sdk, $write)->put($source),
                        fn ($sdk, $source) => $sdk->{$write['accessor']}()->{$write['op']}(array_merge(
                            self::params($write['point']), $select, ['$body' => $source])),
                    ];
                    break;
                }
                foreach (self::found()['multipart'] as $multi) {
                    [$field, $chosen] = self::multiField($multi);
                    $sends[] = fn ($sdk, $source) => $sdk->{$multi['accessor']}()->{$multi['op']}(array_merge(
                        self::params($multi['point']), $chosen, [$field['name'] => $source]));
                    break;
                }
                $size = 3 * self::BIG;
                $up = self::hardDir() . '/up.bin';
                file_put_contents($up, str_repeat('u', $size));
                $sources = [];
                if (self::has('fs')) {
                    $sources[] = fn ($sdk) => $sdk->binary()->path($up);
                }
                if (self::has('stream')) {
                    $sources[] = fn ($sdk) => $sdk->binary()->stream(self::chunked(str_repeat('u', $size), 65536),
                        ['size' => $size]);
                }
                $sdk = $client(self::listener('eager'));
                foreach ($sends as $send) {
                    foreach ($sources as $source) {
                        self::asks('eager');
                        $send($sdk, $source($sdk));
                        $this->assertGreaterThanOrEqual($size, (int)(self::asks('eager')[0] ?? 0));
                    }
                }
                return;
            case 'H34 multipart':
                $multi = self::found()['multipart'][0];
                [$field, $select] = self::multiField($multi);
                $this->redirected((string)($field['media'] ?? 'application/octet-stream'),
                    fn ($sdk, $source) => $sdk->{$multi['accessor']}()->{$multi['op']}(array_merge(
                        self::params($multi['point']), $select, [$field['name'] => $source])));
                return;
            case 'H34 raw body':
                $write = self::found()['write'][0];
                $action = $write['point']['select']['$action'] ?? null;
                $select = null === $action ? [] : ['$action' => $action];
                $this->redirected((string)($write['point']['body']['media'] ?? 'application/octet-stream'),
                    fn ($sdk, $source) => $sdk->{$write['accessor']}()->{$write['op']}(array_merge(
                        self::params($write['point']), $select, ['$body' => $source])));
                return;
        }
        throw new \LogicException('no transport case ' . $name);
    }

    // A request that carries a file follows a 307 or 308 by the upload rule,
    // or fails; the redirect is never its answer.
    private function redirected(string $type, callable $send): void
    {
        $file = self::hfile();
        foreach ([307, 308] as $status) {
            $near = [];
            $fetch = self::scripted(fn ($url) => str_ends_with($url, '/moved') ? self::json('{"id":"p1"}') :
                self::answer($status, ['location' => '/moved'], ''), $near);
            $sdk = self::via($fetch);
            if (self::has('fs')) {
                $dir = self::hardDir();
                file_put_contents($dir . '/up.bin', $file);
                $source = $sdk->binary()->path($dir . '/up.bin', ['type' => $type]);
            } else {
                $source = $sdk->binary()->bytes($file, ['type' => $type]);
            }
            $send($sdk, $source);
            $this->assertSame(['http://api.test/moved'], array_column(array_slice($near, 1), 'url'), (string)$status);
            $this->assertSame($near[0]['size'], $near[1]['size'], (string)$status);
            $this->assertGreaterThanOrEqual(strlen($file), $near[1]['size'], (string)$status);
            foreach (['https://elsewhere.test/moved', null] as $location) {
                $far = [];
                $fetch = self::scripted(fn () => self::answer($status, null === $location ? [] : ['location' => $location], ''), $far);
                $sdk = self::via($fetch);
                $err = self::refused(fn () => $send($sdk, $sdk->binary()->bytes($file, ['type' => $type])));
                $this->assertSame('binary_redirect_refused', $err->sdk_code, $status . ' ' . $location);
                $this->assertCount(1, $far);
            }
        }
    }


    // Upload sessions: every session entity this SDK has, in its dialect,
    // against a listener that serves both dialects by path and misbehaves
    // when a case asks it to, and against a scripted system.fetch.

    private const SSIZE = 5000;

    private static int $sessionRan = 0;
    private static int $sessionFailed = 0;
    private static mixed $sessionProc = null;
    private static array $sessionPipes = [];
    private static string $sessionBase = '';
    private static string $sessionOther = '';

    // The listener. Each line on its stdin is a command: `plan` sets the
    // case's fault and forgets the requests counted so far, `state` answers
    // what it holds. It serves one connection at a time in one process, so
    // what a case planned for a request is read as the request arrives,
    // before a byte is answered, and no later case can take it.
    private const SESSION_SERVER = <<<'SERVER'
        $found = json_decode($argv[1], true);
        $srv = stream_socket_server('tcp://127.0.0.1:0');
        $far = stream_socket_server('tcp://127.0.0.1:0');
        fwrite(STDOUT, explode(':', stream_socket_get_name($srv, false))[1] . ' ' .
            explode(':', stream_socket_get_name($far, false))[1] . "\n");
        fflush(STDOUT);
        $other = 'http://localhost:' . explode(':', stream_socket_get_name($far, false))[1];
        $fault = null;
        $kept = [];
        $patches = [];
        $reads = [];
        $reply = function ($sock, int $status, array $headers, mixed $body = null): void {
            $text = null === $body ? '' : json_encode($body);
            $head = "HTTP/1.1 {$status} X\r\n";
            foreach (['content-type' => 'application/json'] + $headers + ['content-length' => strlen($text)] as $k => $v) {
                $head .= "{$k}: {$v}\r\n";
            }
            @fwrite($sock, $head . "connection: close\r\n\r\n" . $text);
        };
        $dialectOf = function (string $url) use ($found): ?string {
            foreach ($found as $f) {
                if ($url === $f['path'] || str_starts_with($url, $f['path'] . '/')) {
                    return $f['dialect'];
                }
            }
            return null;
        };
        for (;;) {
            $ready = [STDIN, $srv, $far];
            $none = null;
            if (!stream_select($ready, $none, $none, 120)) {
                break;
            }
            if (in_array(STDIN, $ready, true)) {
                $line = fgets(STDIN);
                if (false === $line) {
                    break;
                }
                $cmd = json_decode($line, true);
                if ('plan' === $cmd['cmd']) {
                    $fault = $cmd['fault'];
                    $patches = [];
                    $reads = [];
                    fwrite(STDOUT, "ready\n");
                } else {
                    $out = [];
                    foreach ($kept as $id => $k) {
                        $out[$id] = ['size' => $k['size'], 'bytes' => base64_encode($k['bytes']),
                            'location' => $k['location']];
                    }
                    fwrite(STDOUT, json_encode(['kept' => (object)$out, 'patches' => $patches,
                        'reads' => $reads]) . "\n");
                }
                fflush(STDOUT);
                continue;
            }
            if (in_array($far, $ready, true)) {
                $sock = @stream_socket_accept($far, 5);
                if (false !== $sock) {
                    fgets($sock);
                    $reply($sock, 500, []);
                    fclose($sock);
                }
                continue;
            }
            $sock = @stream_socket_accept($srv, 5);
            if (false === $sock) {
                continue;
            }
            [$method, $url] = array_pad(explode(' ', trim((string)fgets($sock))), 2, '');
            $url = explode('?', $url)[0];
            $headers = [];
            while (!in_array($hl = fgets($sock), ["\r\n", "\n", false], true)) {
                [$k, $v] = array_pad(explode(':', $hl, 2), 2, '');
                $headers[strtolower(trim($k))] = trim($v);
            }
            if ('100-continue' === strtolower($headers['expect'] ?? '')) {
                fwrite($sock, "HTTP/1.1 100 Continue\r\n\r\n");
            }
            $length = (int)($headers['content-length'] ?? 0);
            $planned = $fault;
            if ('PATCH' === $method && in_array($fault, ['drop', 'advance'], true)) {
                $fault = null;
            }
            $id = preg_match('~/([^/]+)$~', $url, $m) ? $m[1] : '';
            if ('drop' === $planned && 'PATCH' === $method) {
                $got = '';
                while (strlen($got) < min(1000, $length) && !feof($sock)) {
                    $got .= (string)fread($sock, min(1000, $length) - strlen($got));
                }
                if (isset($kept[$id])) {
                    $kept[$id]['bytes'] .= substr($got, 0, 600);
                }
                fclose($sock);
                continue;
            }
            $body = '';
            while (strlen($body) < $length && !feof($sock)) {
                $body .= (string)fread($sock, $length - strlen($body));
            }
            $dialect = $dialectOf($url);
            $own = 'tus' === $dialect ? ['tus-resumable' => '1.0.0'] : [];
            if ('POST' === $method) {
                $spec = json_decode('' === $body ? '{}' : $body, true);
                $id = 's' . count($kept);
                $location = ('elsewhere' === $planned ? $other : '') . $url . '/' . $id;
                $kept[$id] = ['size' => (int)($spec['size'] ?? 0), 'bytes' => '', 'dialect' => (string)$dialect,
                    'location' => $location];
                $reply($sock, 201, ['location' => $location] + $own, ['id' => $id, 'size' => $kept[$id]['size'],
                    'offset' => 0]);
                fclose($sock);
                continue;
            }
            $k = $kept[$id] ?? null;
            if (null === $k || 'expire' === $planned || ('lapse' === $planned && 'PATCH' === $method)) {
                $reply($sock, 404, [], ['error' => 'gone']);
                fclose($sock);
                continue;
            }
            if ('GET' === $method) {
                $reads[] = $id;
                $out = $own;
                if ('ietf' === $k['dialect']) {
                    $out['upload-offset'] = strlen($k['bytes']);
                }
                if ('limit' === $planned) {
                    $out['upload-limit'] = 'max-append-size=1024';
                }
                $reply($sock, 200, $out, ['id' => $id, 'size' => $k['size'], 'offset' => strlen($k['bytes'])]);
                fclose($sock);
                continue;
            }
            $patches[] = ['headers' => $headers, 'length' => strlen($body)];
            $type = $headers['content-type'] ?? '';
            if ('tus' === $k['dialect'] && ('1.0.0' !== ($headers['tus-resumable'] ?? null) ||
                'application/offset+octet-stream' !== $type)) {
                $reply($sock, 412, $own);
            } elseif ('ietf' === $k['dialect'] && ('10' !== ($headers['upload-draft-interop-version'] ?? null) ||
                'application/partial-upload' !== $type)) {
                $reply($sock, 400, []);
            } else {
                if ('advance' === $planned) {
                    $kept[$id]['bytes'] .= substr($body, 0, 100);
                }
                $held = strlen($kept[$id]['bytes']);
                if (1 !== preg_match('/^\d+$/D', $headers['upload-offset'] ?? '') ||
                    (int)$headers['upload-offset'] !== $held) {
                    $reply($sock, 409, $own + ['upload-offset' => $held] +
                        ('ietf' === $k['dialect'] ? ['upload-complete' => '?0'] : []));
                } else {
                    $kept[$id]['bytes'] .= $body;
                    $held = strlen($kept[$id]['bytes']);
                    $complete = $held === $k['size'];
                    if ('ietf' === $k['dialect'] && $complete !== ('?1' === ($headers['upload-complete'] ?? null))) {
                        $reply($sock, 400, []);
                    } else {
                        $reply($sock, 204, $own + ['upload-offset' => $held] +
                            ('ietf' === $k['dialect'] ? ['upload-complete' => $complete ? '?1' : '?0'] : []));
                    }
                }
            }
            fclose($sock);
        }
        SERVER;

    // Every upload session entity: one whose instance has send(), with the
    // path its create posts to and the dialect its token names.
    private static function sessions(): array
    {
        $config = ProjectNameConfig::shared_config();
        $probe = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://127.0.0.1:1', 'auth' => ['active' => false]]));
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
        $entities = array_keys($config['entity'] ?? []);
        sort($entities);
        $out = [];
        foreach ($entities as $ename) {
            $accessor = $acc[$ename] ?? null;
            if (null === $accessor || !method_exists($probe->$accessor(), 'send')) {
                continue;
            }
            $dialect = null;
            $sessioned = self::sclient('http://127.0.0.1:1')->$accessor();
            try {
                $dialect = $sessioned->token()['dialect'] ?? null;
            } catch (\Throwable $_e) {
            }
            $create = $config['entity'][$ename]['op']['create']['points'][0] ?? null;
            if (null === $create || !is_string($dialect)) {
                continue;
            }
            $out[] = ['entity' => $ename, 'accessor' => $accessor, 'dialect' => $dialect,
                'path' => '/' . implode('/', $create['parts'] ?? [])];
        }
        return $out;
    }

    private static function sclient(string $base, array $opts = [], array $sdkopts = []): ProjectNameSDK
    {
        return new ProjectNameSDK(ProjectNameTestRunner::atPath(array_merge(['base' => $base, 'auth' => ['active' => false]], $sdkopts,
            ['feature' => ['binary' => array_merge(['active' => true], $opts)]])));
    }

    private static function content(int $seed, int $size = self::SSIZE): string
    {
        $out = '';
        for ($i = 0; $i < $size; $i++) {
            $out .= chr(($i * 13 + $seed) & 255);
        }
        return $out;
    }

    private static function sessionListener(): void
    {
        if (null !== self::$sessionProc) {
            return;
        }
        $found = array_map(fn ($f) => ['path' => $f['path'], 'dialect' => $f['dialect']], self::sessions());
        self::$sessionProc = proc_open([PHP_BINARY, '-r', self::SESSION_SERVER, '--', json_encode($found)],
            [0 => ['pipe', 'r'], 1 => ['pipe', 'w']], self::$sessionPipes);
        [$port, $far] = explode(' ', trim((string)fgets(self::$sessionPipes[1])));
        self::$sessionBase = 'http://127.0.0.1:' . $port;
        self::$sessionOther = 'http://localhost:' . $far;
    }

    private static function fault(?string $fault): void
    {
        self::sessionListener();
        fwrite(self::$sessionPipes[0], json_encode(['cmd' => 'plan', 'fault' => $fault]) . "\n");
        fflush(self::$sessionPipes[0]);
        while (false !== ($line = fgets(self::$sessionPipes[1])) && "ready\n" !== $line) {
        }
    }

    // What the listener holds: each session's bytes, and the appends and
    // offset reads since the case's plan.
    private static function held(): array
    {
        fwrite(self::$sessionPipes[0], json_encode(['cmd' => 'state']) . "\n");
        fflush(self::$sessionPipes[0]);
        $state = json_decode((string)fgets(self::$sessionPipes[1]), true);
        foreach ($state['kept'] as $id => $k) {
            $state['kept'][$id]['bytes'] = base64_decode($k['bytes']);
        }
        return $state;
    }

    private static function opened(ProjectNameSDK $sdk, array $ref, int $size = self::SSIZE): object
    {
        $ent = $sdk->{$ref['accessor']}();
        $ent->create(['size' => $size]);
        return $ent;
    }

    private static function stored(object $ent): ?string
    {
        return self::held()['kept'][$ent->data_get()['id']]['bytes'] ?? null;
    }

    private static function plugin(array $ref): string
    {
        return 'tus' === $ref['dialect'] ? 'session-tus' : 'session-rufh';
    }

    private static function cleaned(ProjectNameSDK $sdk, array $value): string
    {
        return (string)json_encode(($sdk->get_utility()->clean)($sdk->get_root_ctx(), $value));
    }

    // A caller's iterable that says whether it was let go.
    private static function callerStream(int $total): object
    {
        return new class($total) implements \IteratorAggregate {
            public bool $closed = false;
            public int $given = 0;

            public function __construct(private int $total)
            {
            }

            public function getIterator(): \Generator
            {
                while ($this->given < $this->total) {
                    $this->given += 500;
                    yield str_repeat(chr($this->given & 255), 500);
                }
            }

            public function close(): void
            {
                $this->closed = true;
            }
        };
    }

    private static function chunked(string $content, int $size): \Generator
    {
        for ($i = 0; $i < strlen($content); $i += $size) {
            yield substr($content, $i, $size);
        }
    }

    private static function ietfDone(array $ref, bool $done): array
    {
        return 'ietf' === $ref['dialect'] ? ['upload-complete' => $done ? '?1' : '?0'] : [];
    }

    // A session server that keeps one upload and answers as its dialect
    // does, unless the case's script answers first. Its record is an
    // ArrayObject, so the script and the case see one state.
    private static function scriptedSession(array $ref, ?callable $read = null, ?callable $append = null): \ArrayObject
    {
        $s = new \ArrayObject(['size' => 0, 'bytes' => '', 'patches' => 0, 'reads' => 0, 'puts' => [],
            'complete' => false]);
        $say = function (array $said) use ($ref): array {
            $headers = array_merge(['content-type' => 'application/json'],
                'tus' === $ref['dialect'] ? ['tus-resumable' => '1.0.0'] : [], $said['headers'] ?? []);
            return self::answer($said['status'], $headers, array_key_exists('body', $said) ?
                json_encode($said['body']) : null);
        };
        $s['fetch'] = function (string $url, array $def) use ($s, $ref, $read, $append, $say): array {
            try {
                $method = strtoupper((string)($def['method'] ?? 'GET'));
                $body = $def['body'] ?? '';
                $body = $body instanceof \ProjectNameBodyReader ? $body->readAll() : (string)$body;
                $headers = array_change_key_case($def['headers'] ?? []);
                if ('POST' === $method) {
                    $s['size'] = (int)(json_decode('' === $body ? '{}' : $body, true)['size'] ?? 0);
                    $s['complete'] = 'tus' === $ref['dialect'] && 0 === $s['size'];
                    return [$say(['status' => 201, 'headers' => ['location' => parse_url($url, PHP_URL_PATH) . '/s1'],
                        'body' => ['id' => 's1', 'size' => $s['size'], 'offset' => 0]]), null];
                }
                if ('GET' === $method) {
                    $s['reads'] = $s['reads'] + 1;
                    return [$say((null === $read ? null : $read($s)) ?? ['status' => 200,
                        'headers' => ['upload-offset' => (string)strlen($s['bytes'])] + self::ietfDone($ref, $s['complete']),
                        'body' => ['id' => 's1', 'size' => $s['size'], 'offset' => strlen($s['bytes'])]]), null];
                }
                $s['patches'] = $s['patches'] + 1;
                $s['puts'] = array_merge($s['puts'], [(string)($headers['upload-complete'] ?? '')]);
                $offset = (int)($headers['upload-offset'] ?? -1);
                $last = '?1' === ($headers['upload-complete'] ?? null);
                $scripted = null === $append ? null : $append($s, $offset, $body, $last);
                if (null !== $scripted) {
                    return [$say($scripted), null];
                }
                if ($offset !== strlen($s['bytes'])) {
                    return [$say(['status' => 409, 'headers' => ['upload-offset' => (string)strlen($s['bytes'])]]), null];
                }
                $s['bytes'] .= $body;
                $s['complete'] = strlen($s['bytes']) === $s['size'] && ('tus' === $ref['dialect'] || $last);
                return [$say(['status' => 204, 'headers' => ['upload-offset' => (string)strlen($s['bytes'])] +
                    self::ietfDone($ref, $s['complete'])]), null];
            } catch (\Throwable $err) {
                return [null, $err];
            }
        };
        return $s;
    }

    private static function scriptedOpen(array $ref, \ArrayObject $s, array $opts = [], int $size = self::SSIZE): array
    {
        $sdk = self::sclient('http://api.test', $opts, ['system' => ['fetch' => $s['fetch']]]);
        $ent = $sdk->{$ref['accessor']}();
        $ent->create(['size' => $size]);
        return [$sdk, $ent];
    }

    private function conflicted(callable $fn, string $why): ProjectNameError
    {
        $err = self::refused($fn);
        $this->assertSame('binary_session_conflict', $err->sdk_code, $why . ': ' . $err->getMessage());
        $this->assertSame(409, $err->status, $why);
        return $err;
    }

    private const SESSION_CASES = [
        'send() moves the whole source in chunks, with the dialect\'s own headers',
        'send() takes the arguments its entity\'s match holds',
        'a dropped append resumes from the offset the server holds',
        'a stream source that failed after bytes left is spent, never buffered',
        'a 409 moves the append to the offset read after it',
        'an expired session is final, with its status',
        'a token resumes the session in another client',
        'a token on the server its operations declare resumes there',
        'a token for another entity, or none, is refused',
        'a session on another origin is refused, and its URL is a secret',
        'write: false refuses before any request',
        'a server\'s max-append-size bounds each append',
        'send() names the dialect\'s plugin when the SDK lacks it',
        'H32: an append answered with an offset past what it sent is refused for good',
        'H32: an offset read past the size is refused before any append',
        'H32: an offset that does not fit a safe integer is refused, read or answered',
        'H32: a 409 is judged by the offset read after it, never by its own header',
        'H32: an append answered without the offset it reached is refused',
        'H32: an offset short of what was sent is continued from',
        'H32: an append the server takes no bytes of is a failure',
        'H32: an empty source completes the session the dialect\'s way',
        'H32: the IETF upload ends only when the server says it is complete',
        'H33: a server that rewinds after every success fails within attempts',
        'H22: a progress callback that throws changes nothing in send()',
        'H22: a progress callback that throws does not cut a put()\'s body',
        'H35: send() lets the caller\'s stream go, whatever the end',
        'H36: a resumed session refuses a source of another size',
        'H36: a resumed session refuses a source of other content, and takes its own',
        'H39: a token naming credentials, another scheme or an unlisted origin is refused',
        'H39: resume() makes the token\'s URL and record a secret of the client',
        'H39: an append limit below the floor is refused; a limit of zero is none',
        'a chunk option of 0 takes the default chunk',
        'a source in a field the operation does not declare binary is refused, unsent',
        'a source that changes, says more than it has, or is spent is refused',
    ];

    // The arguments outside their path that both endpoints send() calls declare.
    private static function sessionArgs(array $ref): array
    {
        $append = [];
        foreach (['update', 'patch', 'create'] as $opname) {
            array_push($append, ...array_filter(self::opPoints($ref['entity'], $opname),
                fn ($p) => 'raw' === ($p['body']['kind'] ?? null) && true === ($p['body']['binary'] ?? null)));
        }
        $key = fn ($arg) => [$arg['kind'], $arg['name'], $arg['wire']];
        $others = array_map($key, self::slotArgs($append[0] ?? null));
        return array_values(array_filter(self::slotArgs(self::opPoints($ref['entity'], 'load')[0] ?? null),
            fn ($arg) => in_array($key($arg), $others, true)));
    }

    // A case that is one dialect's only returns at once on the other's
    // entity and still counts as run. The case naming a missing plugin runs
    // exactly where the plugin is missing, and the rest where it is present.
    public static function sessionCases(): array
    {
        $found = self::sessions();
        if ([] === $found) {
            return ['this SDK has no upload session' => [null, '']];
        }
        $out = [];
        foreach ($found as $ref) {
            foreach (self::SESSION_CASES as $name) {
                if (str_starts_with($name, 'send() names') === self::has(self::plugin($ref)) ||
                    (str_starts_with($name, 'send() takes the arguments') && [] === self::sessionArgs($ref))) {
                    continue;
                }
                $out["{$ref['entity']} ({$ref['dialect']}): {$name}"] = [$ref, $name];
            }
        }
        return $out;
    }

    /** @dataProvider sessionCases */
    #[DataProvider('sessionCases')]
    public function test_session(?array $ref, string $name): void
    {
        if (null === $ref) {
            $this->markTestSkipped('this SDK has no upload session');
        }
        self::$sessionRan++;
        try {
            self::fault(null);
            $this->sessionCase($ref, $name);
        } catch (\Throwable $err) {
            self::$sessionFailed++;
            throw $err;
        }
    }

    private function sessionCase(array $ref, string $name): void
    {
        $base = (function (): string {
            self::sessionListener();
            return self::$sessionBase;
        })();
        $accessor = $ref['accessor'];
        switch ($name) {
            case 'send() moves the whole source in chunks, with the dialect\'s own headers':
                $sdk = self::sclient($base, ['session' => ['chunk' => 1000]]);
                $ent = self::opened($sdk, $ref);
                $seen = [];
                $this->assertSame($ent, $ent->send(self::content(1), null,
                    ['progress' => function (array $p) use (&$seen): void { $seen[] = $p; }]));
                $this->assertSame(self::content(1), self::stored($ent));
                $patches = self::held()['patches'];
                $this->assertCount(5, $patches);
                $last = end($patches)['headers'];
                if ('tus' === $ref['dialect']) {
                    $this->assertSame('1.0.0', $last['tus-resumable']);
                } else {
                    $this->assertSame('?1', $last['upload-complete']);
                    $this->assertSame('?0', $patches[0]['headers']['upload-complete']);
                }
                $this->assertSame(self::SSIZE, end($seen)['count']);
                return;

            case 'send() takes the arguments its entity\'s match holds':
                $args = self::sessionArgs($ref);
                $s = self::scriptedSession($ref);
                $fetch = $s['fetch'];
                $sent = [];
                $s['fetch'] = function (string $url, array $def) use ($fetch, $args, &$sent): array {
                    if ('POST' !== strtoupper((string)($def['method'] ?? 'GET'))) {
                        $sent[] = self::carried($url, $def['headers'] ?? [], $args);
                    }
                    return $fetch($url, $def);
                };
                [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 2000]]);
                $ent->match_set(array_merge($ent->match_get(), self::named($args)));
                $ent->send(self::content(16));
                $this->assertSame(self::SSIZE, strlen($s['bytes']));
                $this->assertTrue(0 < $s['reads'] && 0 < $s['patches'], $s['reads'] . ' ' . $s['patches']);
                $this->assertSame(array_fill(0, $s['reads'] + $s['patches'], self::expected($args)), $sent);
                return;

            case 'a dropped append resumes from the offset the server holds':
                if (!self::has('fs')) {
                    return;
                }
                $file = self::tmpdir() . '/up.bin';
                file_put_contents($file, self::content(2));
                $sdk = self::sclient($base, ['session' => ['chunk' => 2000]]);
                $ent = self::opened($sdk, $ref);
                self::fault('drop');
                $ent->send($sdk->binary()->path($file));
                $this->assertSame(self::content(2), self::stored($ent));
                return;

            case 'a stream source that failed after bytes left is spent, never buffered':
                if (!self::has('stream')) {
                    return;
                }
                $sdk = self::sclient($base, ['session' => ['chunk' => 2000]]);
                $ent = self::opened($sdk, $ref);
                self::fault('drop');
                $src = $sdk->binary()->stream(self::chunked(self::content(3), 500), ['size' => self::SSIZE]);
                $this->assertSame('binary_source_spent', self::refused(fn () => $ent->send($src))->sdk_code);
                $this->assertCount(1, self::held()['reads']);
                return;

            case 'a 409 moves the append to the offset read after it':
                $sdk = self::sclient($base, ['session' => ['chunk' => 1000]]);
                $ent = self::opened($sdk, $ref);
                self::fault('advance');
                $ent->send(self::content(4));
                $this->assertSame(self::content(4), self::stored($ent));
                $this->assertCount(2, self::held()['reads']);
                return;

            case 'an expired session is final, with its status':
                foreach (['expire', 'lapse'] as $lapse) {
                    self::fault(null);
                    $ent = self::opened(self::sclient($base), $ref);
                    self::fault($lapse);
                    $err = self::refused(fn () => $ent->send(self::content(5)));
                    $this->assertSame('binary_session_expired', $err->sdk_code, $lapse);
                    $this->assertSame(404, $err->status, $lapse);
                }
                return;

            case 'a token resumes the session in another client':
                $sdk = self::sclient($base, ['session' => ['chunk' => 2000, 'attempts' => 1]]);
                $ent = self::opened($sdk, $ref);
                self::fault('drop');
                self::refused(fn () => $ent->send(self::content(6)));
                $token = json_decode((string)json_encode($ent->token()), true);
                $this->assertSame('session', $token['binary$']);
                $this->assertSame($ref['entity'], $token['entity']);
                $again = self::sclient($base, ['session' => ['chunk' => 2000]])->$accessor()->resume($token);
                $again->send(self::content(6));
                $this->assertSame(self::content(6), self::held()['kept'][$token['match']['id']]['bytes']);
                return;

            case 'a token on the server its operations declare resumes there':
                $shared = new \ReflectionProperty(ProjectNameConfig::class, 'shared_config');
                $held = ProjectNameConfig::shared_config();
                $config = $held;
                foreach ($config['entity'][$ref['entity']]['op'] as &$op) {
                    foreach ($op['points'] as &$point) {
                        $point['servers'] = [['url' => $base]];
                    }
                    unset($point);
                }
                unset($op);
                $shared->setValue(null, $config);
                try {
                    $own = fn () => self::sclient('', ['session' => ['chunk' => 2000, 'attempts' => 1]])->$accessor();
                    $ent = $own();
                    $ent->create(['size' => self::SSIZE]);
                    self::fault('drop');
                    self::refused(fn () => $ent->send(self::content(10)));
                    $token = json_decode((string)json_encode($ent->token()), true);
                    $this->assertStringStartsWith($base, $token['url']);
                    $own()->resume($token)->send(self::content(10));
                    $this->assertSame(self::content(10), self::held()['kept'][$token['match']['id']]['bytes']);
                    $this->assertSame('binary_resume_invalid', self::refused(fn () =>
                        $own()->resume(array_merge($token, ['url' => self::$sessionOther . '/x'])))->sdk_code);
                } finally {
                    $shared->setValue(null, $held);
                }
                return;

            case 'a token for another entity, or none, is refused':
                $ent = self::sclient($base)->$accessor();
                foreach ([null, ['binary$' => 'session', 'entity' => 'other', 'dialect' => $ref['dialect'],
                    'match' => [], 'offset' => 0], ['binary$' => 'session', 'entity' => $ref['entity'],
                    'dialect' => $ref['dialect'], 'match' => ['id' => []], 'offset' => 0],
                    ['binary$' => 'session', 'entity' => $ref['entity'], 'dialect' => $ref['dialect'],
                    'match' => [], 'offset' => -1]] as $token) {
                    $this->assertSame('binary_resume_invalid',
                        self::refused(fn () => $ent->resume($token))->sdk_code, (string)json_encode($token));
                }
                return;

            case 'a session on another origin is refused, and its URL is a secret':
                $sdk = self::sclient($base);
                self::fault('elsewhere');
                $ent = self::opened($sdk, $ref);
                self::fault(null);
                $told = self::held()['kept'][$ent->data_get()['id']]['location'];
                $this->assertStringStartsWith(self::$sessionOther, $told);
                $this->assertStringNotContainsString($told, self::cleaned($sdk, ['told' => $told]));
                $this->assertSame('binary_redirect_refused',
                    self::refused(fn () => $ent->send(self::content(7)))->sdk_code);
                $url = $ent->token()['url'];
                $this->assertStringStartsWith(self::$sessionOther, $url);
                $this->assertStringNotContainsString($url, self::cleaned($sdk, ['url' => $url]));
                return;

            case 'write: false refuses before any request':
                $ent = self::opened(self::sclient($base, ['write' => false]), $ref);
                $this->assertSame('binary_denied', self::refused(fn () => $ent->send(self::content(8)))->sdk_code);
                $this->assertCount(0, self::held()['patches']);
                return;

            case 'a server\'s max-append-size bounds each append':
                if ('ietf' !== $ref['dialect']) {
                    return;
                }
                $sdk = self::sclient($base, ['session' => ['chunk' => 4000]]);
                $ent = self::opened($sdk, $ref);
                self::fault('limit');
                $ent->send(self::content(9));
                $lengths = array_map(fn ($p) => $p['length'], self::held()['patches']);
                $this->assertEmpty(array_filter($lengths, fn ($n) => 1024 < $n), (string)json_encode($lengths));
                $this->assertSame(self::content(9), self::stored($ent));
                return;

            case 'send() names the dialect\'s plugin when the SDK lacks it':
                $ent = self::opened(self::sclient($base), $ref);
                $err = self::refused(fn () => $ent->send(self::content(10)));
                $this->assertSame('binary_feature_inactive', $err->sdk_code);
                $this->assertStringContainsString(self::plugin($ref) . ' plugin', $err->getMessage());
                return;
        }
        $this->scriptedCase($ref, $name);
    }

    // What a session server, a token or the caller's own code may not do to
    // a send(): each case scripts the server on system.fetch, so none
    // depends on the listener or on a clock.
    private function scriptedCase(array $ref, string $name): void
    {
        $accessor = $ref['accessor'];
        $sha = fn (string $bytes): string => base64_encode(hash('sha256', $bytes, true));
        // A session the server dropped after its first append, and its token.
        $dropped = function (string $content) use ($ref): array {
            $s = self::scriptedSession($ref, null, fn ($s) => 2 === $s['patches'] ? ['status' => 500, 'body' => []] : null);
            [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000, 'attempts' => 1]]);
            self::refused(fn () => $ent->send($content));
            return [$s, json_decode((string)json_encode($ent->token()), true)];
        };
        switch ($name) {
            case 'H32: an append answered with an offset past what it sent is refused for good':
                $s = self::scriptedSession($ref, null, function ($s, $_offset, $body) {
                    $s['bytes'] .= $body;
                    return ['status' => 204, 'headers' => ['upload-offset' => (string)self::SSIZE]];
                });
                [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000]]);
                $this->conflicted(fn () => $ent->send(self::content(11)), 'offset past the bytes sent');
                $this->assertSame(1, $s['patches']);
                $this->assertSame(1000, strlen($s['bytes']));
                return;

            case 'H32: an offset read past the size is refused before any append':
                $s = self::scriptedSession($ref, fn ($s) => ['status' => 200, 'headers' => ['upload-offset' => '999999'],
                    'body' => ['id' => 's1', 'size' => $s['size'], 'offset' => 999999]]);
                [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000]]);
                $this->conflicted(fn () => $ent->send(self::content(12)), 'read past the size');
                $this->assertSame(0, $s['patches']);
                return;

            case 'H32: an offset that does not fit a safe integer is refused, read or answered':
                $huge = '99999999999999999999';
                $read = self::scriptedSession($ref, fn ($s) => ['status' => 200, 'headers' => ['upload-offset' => $huge],
                    'body' => ['id' => 's1', 'size' => $s['size']]]);
                [, $ent] = self::scriptedOpen($ref, $read);
                $this->conflicted(fn () => $ent->send(self::content(13)), 'read');
                $this->assertSame(0, $read['patches']);
                $answered = self::scriptedSession($ref, null,
                    fn () => ['status' => 204, 'headers' => ['upload-offset' => $huge]]);
                [, $ent] = self::scriptedOpen($ref, $answered, ['session' => ['chunk' => 1000]]);
                $this->assertStringContainsString('safe integer',
                    $this->conflicted(fn () => $ent->send(self::content(13)), 'answered')->getMessage());
                $this->assertSame(1, $answered['patches']);
                return;

            case 'H32: a 409 is judged by the offset read after it, never by its own header':
                $s = self::scriptedSession($ref, null,
                    fn () => ['status' => 409, 'headers' => ['upload-offset' => (string)self::SSIZE]]);
                [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000, 'attempts' => 3]]);
                self::refused(fn () => $ent->send(self::content(14)));
                $this->assertSame('', $s['bytes']);
                $this->assertSame(3, $s['patches']);
                $this->assertSame(3, $s['reads']);
                return;

            case 'H32: an append answered without the offset it reached is refused':
                $s = self::scriptedSession($ref, null, function ($s, $_offset, $body) {
                    $s['bytes'] .= $body;
                    return ['status' => 204];
                });
                [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000]]);
                $this->assertStringContainsString('without the offset',
                    $this->conflicted(fn () => $ent->send(self::content(15)), 'no offset')->getMessage());
                $this->assertSame(1, $s['patches']);
                return;

            case 'H32: an offset short of what was sent is continued from':
                $s = self::scriptedSession($ref, null, function ($s, $offset, $body, $last) use ($ref) {
                    if ($offset !== strlen($s['bytes'])) {
                        return null;
                    }
                    $s['bytes'] .= strlen($body) <= 100 ? $body : substr($body, 0, strlen($body) - 100);
                    $s['complete'] = strlen($s['bytes']) === $s['size'] && ('tus' === $ref['dialect'] || $last);
                    return ['status' => 204, 'headers' => ['upload-offset' => (string)strlen($s['bytes'])] +
                        self::ietfDone($ref, $s['complete'])];
                });
                [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000]]);
                $ent->send(self::content(16));
                $this->assertSame(self::content(16), $s['bytes']);
                return;

            case 'H32: an append the server takes no bytes of is a failure':
                $s = self::scriptedSession($ref, null, fn ($s) => 20 < $s['patches'] ? ['status' => 410, 'body' => []] :
                    ['status' => 204, 'headers' => ['upload-offset' => (string)strlen($s['bytes'])] +
                        self::ietfDone($ref, false)]);
                [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000, 'attempts' => 3]]);
                $this->conflicted(fn () => $ent->send(self::content(17)), 'no advance');
                $this->assertSame(3, $s['patches']);
                return;

            case 'H32: an empty source completes the session the dialect\'s way':
                $s = self::scriptedSession($ref);
                [, $ent] = self::scriptedOpen($ref, $s, [], 0);
                $this->assertSame($ent, $ent->send(''));
                $this->assertSame('ietf' === $ref['dialect'] ? ['?1'] : [], $s['puts']);
                $this->assertTrue($s['complete'], 'the server does not hold the upload complete');
                return;

            case 'H32: the IETF upload ends only when the server says it is complete':
                if ('ietf' !== $ref['dialect']) {
                    return;
                }
                $unconfirmed = self::scriptedSession($ref, null, function ($s, $offset, $body, $last) {
                    if ($offset !== strlen($s['bytes'])) {
                        return null;
                    }
                    $s['bytes'] .= $body;
                    return ['status' => 204, 'headers' => ['upload-offset' => (string)strlen($s['bytes'])] +
                        ($last ? ['upload-complete' => '?0'] : [])];
                });
                [, $ent] = self::scriptedOpen($ref, $unconfirmed, ['session' => ['chunk' => 1000]]);
                $this->conflicted(fn () => $ent->send(self::content(18)), 'unconfirmed');
                $this->assertSame(2, $unconfirmed['reads']);
                $confirmed = self::scriptedSession($ref, null, function ($s, $offset, $body, $last) {
                    if ($offset !== strlen($s['bytes'])) {
                        return null;
                    }
                    $s['bytes'] .= $body;
                    $s['complete'] = $last;
                    return $last ? ['status' => 200, 'headers' => ['upload-complete' => '?1'], 'body' => ['id' => 's1']] :
                        ['status' => 204, 'headers' => ['upload-offset' => (string)strlen($s['bytes'])]];
                });
                [, $ent] = self::scriptedOpen($ref, $confirmed, ['session' => ['chunk' => 1000]]);
                $this->assertSame($ent, $ent->send(self::content(18)));
                $this->assertSame(self::content(18), $confirmed['bytes']);
                return;

            case 'H33: a server that rewinds after every success fails within attempts':
                $s = self::scriptedSession($ref, null, function ($s, $offset, $body) use ($ref) {
                    if (50 < $s['patches']) {
                        return null;
                    }
                    if (0 !== $offset) {
                        $s['bytes'] = '';
                        return ['status' => 409, 'headers' => ['upload-offset' => '0']];
                    }
                    $s['bytes'] = $body;
                    return ['status' => 204, 'headers' => ['upload-offset' => (string)strlen($s['bytes'])] +
                        self::ietfDone($ref, false)];
                });
                [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000, 'attempts' => 3]]);
                $this->conflicted(fn () => $ent->send(self::content(19)), 'rewinds');
                $this->assertLessThanOrEqual(6, $s['patches'], 'appends sent: ' . $s['patches']);
                return;

            case 'H22: a progress callback that throws changes nothing in send()':
                $sources = ['bytes' => fn ($sdk) => self::content(20)];
                if (self::has('stream')) {
                    $sources['stream'] = fn ($sdk) => $sdk->binary()->stream(self::chunked(self::content(20), 500),
                        ['size' => self::SSIZE]);
                }
                foreach ($sources as $kind => $make) {
                    foreach ([fn () => throw new \RuntimeException('caller bug'),
                        fn () => throw new \TypeError('caller bug')] as $fails) {
                        $s = self::scriptedSession($ref);
                        [$sdk, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000]]);
                        $calls = 0;
                        $this->assertSame($ent, $ent->send($make($sdk), null,
                            ['progress' => function () use (&$calls, $fails): void {
                                $calls++;
                                $fails();
                            }]), $kind);
                        $this->assertSame(self::content(20), $s['bytes'], $kind);
                        $this->assertSame(1, $s['reads'], $kind);
                        $this->assertGreaterThan(0, $calls, $kind);
                    }
                }
                return;

            case 'H22: a progress callback that throws does not cut a put()\'s body':
                $write = self::found()['write'][0] ?? null;
                if ($ref !== self::sessions()[0] || null === $write) {
                    return;
                }
                $content = str_repeat("\x07", 70000);
                $file = self::tmpdir() . '/up.bin';
                file_put_contents($file, $content);
                $sources = [];
                if (self::has('stream')) {
                    $sources['stream'] = fn ($sdk) => $sdk->binary()->stream(self::chunked($content, 7000),
                        ['size' => strlen($content)]);
                }
                if (self::has('fs')) {
                    $sources['path'] = fn ($sdk) => $sdk->binary()->path($file);
                }
                foreach ($sources as $kind => $make) {
                    $calls = [];
                    $sdk = self::via(self::scripted(fn () => self::json('{}'), $calls));
                    [$ent, $h] = self::handle($sdk, $write);
                    $this->assertSame($ent, $h->put($make($sdk), null,
                        ['progress' => fn () => throw new \RuntimeException('caller bug')]), $kind);
                    $this->assertSame([strlen($content)], array_map(fn ($c) => $c['size'], $calls), $kind);
                }
                return;

            case 'H35: send() lets the caller\'s stream go, whatever the end':
                if (!self::has('stream')) {
                    return;
                }
                foreach ([410, 413] as $status) {
                    $s = self::scriptedSession($ref, null, fn () => ['status' => $status, 'body' => []]);
                    [$sdk, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000]]);
                    $caller = self::callerStream(self::SSIZE);
                    self::refused(fn () => $ent->send($sdk->binary()->stream($caller, ['size' => self::SSIZE])));
                    $this->assertTrue($caller->closed, $status . ": the caller's stream was kept");
                }
                $unread = self::scriptedSession($ref, fn () => ['status' => 410, 'body' => []]);
                [$sdk, $ent] = self::scriptedOpen($ref, $unread);
                $caller = self::callerStream(self::SSIZE);
                $this->assertSame('binary_session_expired', self::refused(fn () =>
                    $ent->send($sdk->binary()->stream($caller, ['size' => self::SSIZE])))->sdk_code);
                $this->assertTrue($caller->closed, 'the unread stream was kept');
                $s = self::scriptedSession($ref);
                [$sdk, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000]], 3000);
                $caller = self::callerStream(self::SSIZE);
                $this->assertSame($ent, $ent->send($sdk->binary()->stream($caller), ['size' => 3000]));
                $this->assertSame(3000, strlen($s['bytes']));
                $this->assertTrue($caller->closed, 'the longer stream was kept after the send');
                return;

            case 'H36: a resumed session refuses a source of another size':
                [$s, $token] = $dropped(self::content(21));
                $this->assertSame(1000, $token['offset']);
                $again = self::sclient('http://api.test', [], ['system' => ['fetch' => $s['fetch']]])->$accessor();
                $patches = $s['patches'];
                $bigger = self::content(21) . self::content(21);
                $this->assertSame('binary_resume_invalid',
                    self::refused(fn () => $again->resume($token)->send($bigger))->sdk_code);
                $this->assertSame('binary_resume_invalid',
                    self::refused(fn () => $again->resume($token)->send(self::content(21), ['size' => 6000]))->sdk_code);
                $this->assertSame($patches, $s['patches']);
                $fresh = self::scriptedSession($ref);
                [, $ent] = self::scriptedOpen($ref, $fresh);
                $this->assertSame('binary_source_refused',
                    self::refused(fn () => $ent->send(self::content(21), ['size' => 6000]))->sdk_code);
                $told = self::scriptedSession($ref, fn ($s) => ['status' => 200,
                    'headers' => ['upload-offset' => '0', 'upload-length' => '6000'],
                    'body' => ['id' => 's1', 'size' => $s['size'], 'offset' => 0]]);
                [, $ent] = self::scriptedOpen($ref, $told);
                $this->assertSame('binary_source_refused', self::refused(fn () => $ent->send(self::content(21)))->sdk_code);
                $this->assertSame(0, $fresh['patches'] + $told['patches']);
                return;

            case 'H36: a resumed session refuses a source of other content, and takes its own':
                [$s, $token] = $dropped(self::content(22));
                $this->assertSame($sha(substr(self::content(22), 0, 1000)), $token['sha256']);
                $again = self::sclient('http://api.test', ['session' => ['chunk' => 1000]],
                    ['system' => ['fetch' => $s['fetch']]])->$accessor();
                $patches = $s['patches'];
                $this->assertSame('binary_resume_invalid',
                    self::refused(fn () => $again->resume($token)->send(self::content(23)))->sdk_code);
                $this->assertSame($patches, $s['patches']);
                $resumed = $again->resume($token);
                $this->assertSame($resumed, $resumed->send(self::content(22)));
                $this->assertSame(self::content(22), $s['bytes']);
                $this->assertSame($sha(self::content(22)), $resumed->token()['sha256']);
                return;

            case 'H39: a token naming credentials, another scheme or an unlisted origin is refused':
                $token = fn (array $extra) => array_merge(['binary$' => 'session', 'entity' => $ref['entity'],
                    'dialect' => $ref['dialect'], 'match' => ['id' => 's1'], 'offset' => 0, 'size' => 10], $extra);
                $ent = self::sclient('http://api.test', ['hosts' => ['cdn.test']])->$accessor();
                foreach ([
                    ['url' => 'http://user:pw@api.test/upload/s1'],
                    ['url' => 'ftp://api.test/upload/s1'],
                    ['url' => 'ftp://cdn.test/upload/s1'],
                    ['url' => 'javascript:alert(1)'],
                    ['url' => 'http://elsewhere.test/upload/s1'],
                    ['offset' => 11],
                    ['sha256' => 'not a digest'],
                ] as $extra) {
                    $this->assertSame('binary_resume_invalid',
                        self::refused(fn () => $ent->resume($token($extra)))->sdk_code, (string)json_encode($extra));
                }
                foreach (['http://api.test/upload/s1', 'https://cdn.test/upload/s1'] as $url) {
                    $this->assertSame($url, $ent->resume($token(['url' => $url]))->token()['url']);
                }
                return;

            case 'H39: resume() makes the token\'s URL and record a secret of the client':
                $sdk = self::sclient('http://api.test');
                $url = 'http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9';
                $id = 'CAPID-o9i8u7y6t5';
                $sdk->$accessor()->resume(['binary$' => 'session', 'entity' => $ref['entity'],
                    'dialect' => $ref['dialect'], 'match' => ['id' => $id], 'offset' => 0, 'url' => $url]);
                $seen = self::cleaned($sdk, ['url' => $url, 'id' => $id]);
                $this->assertStringNotContainsString('CAPSIG', $seen);
                $this->assertStringNotContainsString($id, $seen);
                return;

            case 'H39: an append limit below the floor is refused; a limit of zero is none':
                if ('ietf' !== $ref['dialect']) {
                    return;
                }
                foreach ([['500', 0], ['0', 5]] as [$limit, $patches]) {
                    $s = self::scriptedSession($ref, fn ($s) => ['status' => 200,
                        'headers' => ['upload-offset' => (string)strlen($s['bytes']),
                            'upload-limit' => 'max-append-size=' . $limit] + self::ietfDone($ref, $s['complete']),
                        'body' => ['id' => 's1', 'size' => $s['size'], 'offset' => strlen($s['bytes'])]]);
                    [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 1000]]);
                    if ('500' === $limit) {
                        $this->assertStringContainsString('500',
                            $this->conflicted(fn () => $ent->send(self::content(24)), 'limit')->getMessage());
                    } else {
                        $ent->send(self::content(24));
                    }
                    $this->assertSame($patches, $s['patches'], 'max-append-size=' . $limit);
                }
                return;

            case 'a chunk option of 0 takes the default chunk':
                $s = self::scriptedSession($ref);
                [, $ent] = self::scriptedOpen($ref, $s, ['session' => ['chunk' => 0]]);
                $ent->send(self::content(25));
                $this->assertSame(1, $s['patches']);
                $this->assertSame(self::content(25), $s['bytes']);
                return;

            case 'a source in a field the operation does not declare binary is refused, unsent':
                $s = self::scriptedSession($ref);
                $sdk = self::sclient('http://api.test', [], ['system' => ['fetch' => $s['fetch']]]);
                $this->assertSame('binary_source_refused', self::refused(fn () =>
                    $sdk->$accessor()->create(['size' => 5, 'note' => $sdk->binary()->bytes('x')]))->sdk_code);
                $this->assertSame(0, $s['size']);
                return;

            case 'a source that changes, says more than it has, or is spent is refused':
                $write = self::found()['write'][0] ?? null;
                if ($ref !== self::sessions()[0] || null === $write) {
                    return;
                }
                $calls = [];
                $sdk = self::via(self::scripted(fn () => self::json('{}'), $calls));
                if (self::has('stream')) {
                    $more = $sdk->binary()->stream((function () {
                        yield str_repeat("\0", 4000);
                    })(), ['size' => 3000]);
                    $err = self::refused(fn () => self::h($sdk, $write)->put($more));
                    $this->assertSame('binary_source_refused', $err->sdk_code);
                    $this->assertStringContainsString('more than the 3000 bytes', $err->getMessage());
                    $calls = [];
                    $once = $sdk->binary()->stream((function () {
                        yield str_repeat("\0", 100);
                    })(), ['size' => 100]);
                    self::h($sdk, $write)->put($once);
                    $this->assertSame('binary_source_spent', self::refused(fn () => self::h($sdk, $write)->put($once))->sdk_code);
                    $this->assertSame([100], array_map(fn ($c) => $c['size'], $calls));
                }
                if (self::has('fs')) {
                    $file = self::tmpdir() . '/grows.bin';
                    file_put_contents($file, str_repeat("\x01", 3000));
                    $named = $sdk->binary()->path($file);
                    file_put_contents($file, str_repeat("\x02", 10), FILE_APPEND);
                    $err = self::refused(fn () => self::h($sdk, $write)->put($named));
                    $this->assertSame('binary_source_refused', $err->sdk_code);
                    $this->assertStringContainsString('changed size', $err->getMessage());
                }
                return;
        }
        $this->fail('no session case is named ' . $name);
    }
}

// A stream that takes its writes and fails its flush, or refuses its writes,
// as a full disk does.
class FullStream
{
    public const SCHEME = 'binarysuite-full';

    public static bool $writes = false;
    public static int $took = 0;

    public $context;

    public function stream_open(string $path, string $mode, int $options, ?string &$opened): bool
    {
        self::$took = 0;
        return true;
    }

    public function stream_write(string $data): int
    {
        if (!self::$writes) {
            return 0;
        }
        self::$took += strlen($data);
        return strlen($data);
    }

    public function stream_flush(): bool
    {
        return false;
    }
}
