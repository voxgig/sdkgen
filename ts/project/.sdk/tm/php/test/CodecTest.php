<?php
declare(strict_types=1);

// Its own namespace keeps the suite's class out of the one entity classes share.
namespace ProjectNameCodecSuite;

// ProjectName SDK codec test
//
// Every form, multipart and raw point this SDK has, driven through a real
// entity operation against a local listener that decodes what arrives. The
// cases come from the client's own config, so no case names an entity. The
// listener is a child process: PHP serves nothing while it waits.

require_once __DIR__ . '/../projectname_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use ProjectNameBaseFeature;
use ProjectNameConfig;
use ProjectNameContext;
use ProjectNameError;
use ProjectNameSDK;
use ProjectNameTestRunner;

class CodecTest extends TestCase
{
    private static mixed $proc = null;
    private static array $pipes = [];
    private static string $base = '';
    private static int $ran = 0;
    private static int $failed = 0;
    private static int $seq = 0;
    private static mixed $oproc = null;
    private static array $opipes = [];
    private static string $obase = '';
    private static array $tally = ['refused' => 0, 'followed' => 0, 'leaked' => 0];

    private const ORIGIN_SECRET = 'ORIGIN-SECRET-w2e3r4t5';
    private const CAPABILITY = 'CAPSIG-q1w2e3r4t5';
    private const NOSLOT = 'this SDK declares no binary slot';
    private const NONE = 'this SDK has no endpoint the suite can drive';

    // The API redirects every request to the other origin, which records what
    // reaches it and answers 200; each prints what it received.
    private const ORIGINS = <<<'ORIGINS'
        $api = stream_socket_server('tcp://127.0.0.1:0');
        $other = stream_socket_server('tcp://127.0.0.1:0');
        $otherbase = 'http://localhost:' . explode(':', stream_socket_get_name($other, false))[1];
        fwrite(STDOUT, 'http://127.0.0.1:' . explode(':', stream_socket_get_name($api, false))[1] . "\n");
        fflush(STDOUT);
        for (;;) {
            $ready = [STDIN, $api, $other];
            $none = null;
            if (!stream_select($ready, $none, $none, 60)) {
                break;
            }
            if (in_array(STDIN, $ready, true) && false === fgets(STDIN)) {
                break;
            }
            foreach ($ready as $srv) {
                if (STDIN === $srv) {
                    continue;
                }
                $sock = stream_socket_accept($srv, 5);
                $first = explode(' ', trim((string)fgets($sock)));
                $method = $first[0] ?? '';
                $headers = [];
                while (!in_array($hl = fgets($sock), ["\r\n", "\n", false], true)) {
                    [$k, $v] = array_pad(explode(':', $hl, 2), 2, '');
                    $headers[strtolower(trim($k))] = trim($v);
                }
                $length = (int)($headers['content-length'] ?? 0);
                $read = 0;
                while ($read < $length && !feof($sock)) {
                    $read += strlen((string)fread($sock, $length - $read));
                }
                $where = $srv === $api ? 'api' : 'other';
                fwrite(STDOUT, json_encode(['where' => $where, 'method' => $method, 'url' => $first[1] ?? '',
                    'headers' => $headers]) . "\n");
                fflush(STDOUT);
                if ('other' === $where) {
                    $body = 'GET' === $method ? 'FAR-BYTES' : '{}';
                    fwrite($sock, "HTTP/1.1 200 OK\r\ncontent-type: " . ($headers['x-want'] ?? 'application/octet-stream') .
                        "\r\ncontent-length: " . strlen($body) . "\r\nconnection: close\r\n\r\n" . $body);
                } else {
                    fwrite($sock, 'HTTP/1.1 ' . ('GET' === $method ? 302 : 307) . " Found\r\nlocation: {$otherbase}/far?sig=" .
                        'CAPSIG-q1w2e3r4t5' . "\r\ncontent-length: 0\r\nconnection: close\r\n\r\n");
                }
                fclose($sock);
            }
        }
        ORIGINS;

    // Each line on its stdin replaces the answer; each request it serves is
    // a line on its stdout, the body in base64, tagged with the answer's case.
    private const SERVER = <<<'SERVER'
        $srv = stream_socket_server('tcp://127.0.0.1:0');
        fwrite(STDOUT, explode(':', stream_socket_get_name($srv, false))[1] . "\n");
        fflush(STDOUT);
        $answer = [];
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
                $answer = json_decode($line, true);
                continue;
            }
            $sock = stream_socket_accept($srv, 5);
            $first = explode(' ', trim((string)fgets($sock)));
            $headers = [];
            while (!in_array($hl = fgets($sock), ["\r\n", "\n", false], true)) {
                [$k, $v] = array_pad(explode(':', $hl, 2), 2, '');
                $headers[strtolower(trim($k))] = trim($v);
            }
            $length = (int)($headers['content-length'] ?? 0);
            $body = '';
            while (strlen($body) < $length && !feof($sock)) {
                $body .= fread($sock, $length - strlen($body));
            }
            $out = base64_decode($answer['body'] ?? '');
            fwrite($sock, 'HTTP/1.1 ' . ($answer['status'] ?? 200) . " OK\r\n" .
                'Content-Type: ' . ($answer['type'] ?? 'application/json') . "\r\n" .
                'Content-Length: ' . strlen($out) . "\r\nConnection: close\r\n\r\n" . $out);
            fclose($sock);
            fwrite(STDOUT, json_encode(['seq' => $answer['seq'] ?? 0, 'method' => $first[0] ?? '', 'url' => $first[1] ?? '',
                'headers' => $headers, 'body' => base64_encode($body)]) . "\n");
            fflush(STDOUT);
        }
        SERVER;

    public static function setUpBeforeClass(): void
    {
        self::$proc = proc_open([PHP_BINARY, '-r', self::SERVER], [0 => ['pipe', 'r'], 1 => ['pipe', 'w']],
            self::$pipes);
        self::$base = 'http://127.0.0.1:' . trim((string)fgets(self::$pipes[1]));
    }

    public static function tearDownAfterClass(): void
    {
        // The progress line PHPUnit is writing has no newline yet.
        fwrite(STDOUT, "\ncodec: ran " . self::$ran . ' case(s), ' . self::$failed . " failed\n");
        foreach (array_keys(self::$left) as $line) {
            fwrite(STDOUT, "{$line}\n");
        }
        $ways = array_column(self::originSlots(), 3);
        $lack = array_filter([in_array('read', $ways, true) ? '' : 'no read slot to follow',
            in_array('write', $ways, true) ? '' : 'no write slot to refuse']);
        if ([] === $ways) {
            fwrite(STDOUT, 'binary: origins skipped, ' . self::NOSLOT . "\n");
        } elseif ([] !== $lack) {
            fwrite(STDOUT, 'binary: origins has ' . implode(' and ', $lack) . "\n");
        }
        fwrite(STDOUT, 'binary: origins refused ' . self::$tally['refused'] . ' redirect(s), followed ' .
            self::$tally['followed'] . ', leaked ' . self::$tally['leaked'] . " credential(s)\n");
        foreach ([[self::$proc, self::$pipes], [self::$oproc, self::$opipes]] as [$proc, $pipes]) {
            if (null !== $proc) {
                fclose($pipes[0]);
                proc_terminate($proc);
                proc_close($proc);
            }
        }
        self::$oproc = null;
    }

    private static function answer(array $answer): void
    {
        $answer['body'] = base64_encode($answer['body'] ?? '');
        $answer['seq'] = self::$seq;
        fwrite(self::$pipes[0], json_encode($answer) . "\n");
        fflush(self::$pipes[0]);
    }

    // What reached the listener for this case; a record an earlier case
    // left unread is passed over.
    private function arrived(): array
    {
        do {
            $ready = [self::$pipes[1]];
            $none = null;
            $this->assertGreaterThan(0, (int)stream_select($ready, $none, $none, 10), 'nothing arrived');
            $got = json_decode((string)fgets(self::$pipes[1]), true);
        } while (($got['seq'] ?? -1) !== self::$seq);
        $got['body'] = base64_decode($got['body']);
        return $got;
    }

    // The client's entity accessors, by entity name.
    private static function accessors(ProjectNameSDK $client, array $config): array
    {
        $out = [];
        foreach (get_class_methods($client) as $m) {
            if (!preg_match('/^[A-Z]/', $m)) {
                continue;
            }
            try {
                $ent = $client->$m();
            } catch (\Throwable $e) {
                continue;
            }
            if (is_object($ent) && method_exists($ent, 'get_name') && isset($config['entity'][$ent->get_name()])) {
                $out[$ent->get_name()] = $m;
            }
        }
        return $out;
    }

    // Headers that state a transfer's length, coding, range or condition. A value of a
    // test's own there would spoil it, so a point that requires one goes without.
    private const TRANSFER_HEADERS = ['accept-encoding', 'content-length', 'if-match', 'if-none-match',
        'if-range', 'range', 'transfer-encoding'];

    // The endpoints left out, by the line that names each.
    private static array $left = [];

    private const WRITES = ['create', 'update', 'patch'];

    private static function label(string $ename, string $opname, array $point): string
    {
        $action = $point['select']['$action'] ?? null;
        return "{$ename}.{$opname}" . (null === $action ? '' : ":{$action}");
    }

    // Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
    // sends the body of a write and reads the answer of a load.
    private static function coded(): array
    {
        $out = [];
        foreach (ProjectNameConfig::shared_config()['entity'] ?? [] as $ename => $entcfg) {
            foreach ($entcfg['op'] ?? [] as $opname => $op) {
                foreach ($op['points'] ?? [] as $point) {
                    $sends = in_array($point['body']['kind'] ?? null, ['form', 'multipart', 'raw'], true);
                    $answers = 'raw' === ($point['response']['kind'] ?? null);
                    if ($sends || $answers) {
                        $out[] = [self::label($ename, $opname, $point),
                            ($sends && in_array($opname, self::WRITES, true)) || ($answers && 'load' === $opname)];
                    }
                }
            }
        }
        return $out;
    }

    // The transfer header a call must give to reach an endpoint. The suite has no value
    // for one, so it leaves the endpoint out and says so. A call reaches its operation's
    // only endpoint, and the only one without an action, whatever it lacks.
    private static function transferHeader(array $points, array $point): ?string
    {
        $rivals = isset($point['select']['$action']) ? $points :
            array_filter($points, fn ($one) => !isset($one['select']['$action']));
        foreach ($point['args']['header'] ?? [] as $arg) {
            $wire = (string)($arg['orig'] ?? $arg['name']);
            if (1 < count($rivals) && in_array($arg['name'], $point['select']['exist'] ?? [], true) &&
                in_array(strtolower($wire), self::TRANSFER_HEADERS, true)) {
                return $wire;
            }
        }
        return null;
    }

    // What a call on a point must give: each path parameter, and each field
    // its selector requires.
    private static function params(array $point): array
    {
        $out = [];
        foreach ($point['parts'] ?? [] as $part) {
            if (preg_match('/^\{(.+)\}$/', (string)$part, $m)) {
                $out[$m[1]] = 'p1';
            }
        }
        foreach ($point['select']['exist'] ?? [] as $name) {
            $out[(string)$name] ??= 'p1';
        }
        foreach ($point['args']['header'] ?? [] as $arg) {
            if (in_array(strtolower((string)($arg['orig'] ?? $arg['name'])), self::TRANSFER_HEADERS, true)) {
                unset($out[$arg['name']]);
            }
        }
        return $out;
    }

    // Whether a point moves a slot's bytes, as the entity's own table (the
    // generator's one definition of a slot) names its read and write.
    private static function isSlot(object $ent, string $opname, array $point): bool
    {
        $slot = self::slots($ent)[(string)($point['select']['$action'] ?? '')] ?? [];
        if ('load' === $opname) {
            return 'load' === ($slot['read'] ?? null) && 'raw' === ($point['response']['kind'] ?? null) &&
                true === ($point['response']['binary'] ?? null);
        }
        return $opname === ($slot['write'] ?? null) && 'raw' === ($point['body']['kind'] ?? null) &&
            true === ($point['body']['binary'] ?? null);
    }

    private static function slots(object $ent): array
    {
        $class = new \ReflectionClass($ent);
        return $class->hasConstant('BINARY_SLOTS') ? (array)$class->getConstant('BINARY_SLOTS') : [];
    }

    private static function select(array $point): array
    {
        $action = $point['select']['$action'] ?? null;
        return null === $action ? [] : ['$action' => $action];
    }

    private static function content(string $name): string
    {
        return 'file:' . $name . "\x00\xFF\r\n--";
    }

    // The unnamed slot is reached with no name; an entity with no other takes none.
    private static function handle(object $ent, ?string $action): object
    {
        return null === $action ? $ent->binary() : $ent->binary($action);
    }

    // The data a form or multipart point is sent, and the parts it must arrive as.
    // The caller's explain array is copied in, so the record is read back
    // from the operation's own context.
    private static function watcher(): ProjectNameBaseFeature
    {
        return new class () extends ProjectNameBaseFeature {
            public ?ProjectNameContext $last = null;

            public function __construct()
            {
                parent::__construct();
                $this->name = 'watcher';
            }

            public function PrePoint(ProjectNameContext $ctx): void
            {
                $this->last = $ctx;
            }
        };
    }

    private static function plan(ProjectNameSDK $client, array $body): array
    {
        $data = [];
        $expect = [];
        foreach ($body['fields'] ?? [] as $field) {
            $name = $field['name'];
            if (true === ($field['binary'] ?? null)) {
                $type = 'form' === $body['kind'] ? null : ($field['media'] ?? 'application/octet-stream');
                $data[$name] = $client->binary()->bytes(self::content($name),
                    ['name' => "/local/dir/{$name}.bin", 'type' => $type]);
                $expect[] = 'form' === $body['kind'] ? ['name' => $name, 'value' => self::content($name)] :
                    ['name' => $name, 'file' => self::content($name),
                        'filename' => preg_replace('~^.*[\\\\/]~s', '', $name) . '.bin', 'type' => $type];
            } elseif ('deepObject' === ($field['style'] ?? null)) {
                $listed = true === ($field['list'] ?? null);
                $data[$name] = $listed ? ['a', 'b c'] : ['a' => 'b c', 'd' => [['e' => ['f']]]];
                foreach ($listed ? [['[]', 'a'], ['[]', 'b c']] : [['[a]', 'b c'], ['[d][0][e][]', 'f']] as [$at, $value]) {
                    $expect[] = ['name' => $name . $at, 'value' => $value];
                }
            } elseif (true === ($field['list'] ?? null)) {
                $data[$name] = ['a', 'b c'];
                $expect[] = ['name' => $name, 'value' => 'a'];
                $expect[] = ['name' => $name, 'value' => 'b c'];
            } elseif (is_string($field['join'] ?? null)) {
                $data[$name] = ['a', 'b'];
                $expect[] = ['name' => $name, 'value' => 'a' . $field['join'] . 'b'];
            } else {
                $data[$name] = "v\"{$name}\r\n";
                $expect[] = ['name' => $name, 'value' => "v\"{$name}\r\n"];
            }
        }
        return [$data, $expect];
    }

    private function multipart(array $arrived): array
    {
        $type = (string)($arrived['headers']['content-type'] ?? '');
        // preg_match rather than assertMatchesRegularExpression, which
        // PHPUnit 8 does not have.
        $this->assertSame(1, preg_match('/boundary=([^;]+)/', $type, $m), $type);
        $boundary = $m[1];
        $text = $arrived['body'];
        $this->assertStringEndsWith("--{$boundary}--\r\n", $text, 'the body does not close');
        $parts = [];
        foreach (array_slice(explode('--' . $boundary, $text), 1, -1) as $chunk) {
            $at = strpos($chunk, "\r\n\r\n");
            $head = substr($chunk, 2, $at - 2);
            $body = substr($chunk, $at + 4, -2);
            $this->assertSame(1, preg_match('/^Content-Disposition: form-data; name="([^"]*)"(?:; filename="([^"]*)")?\r?$/m',
                $head, $disp), 'a part without a disposition: ' . $head);
            $ctype = preg_match('/^Content-Type: (.*?)\r?$/m', $head, $cm) ? $cm[1] : null;
            $parts[] = isset($disp[2]) ? ['name' => $disp[1], 'file' => $body, 'filename' => $disp[2], 'type' => $ctype] :
                ['name' => $disp[1], 'value' => $body];
        }
        return $parts;
    }

    public static function cases(): array
    {
        $config = ProjectNameConfig::shared_config();
        $probe = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://127.0.0.1:1', 'auth' => ['active' => false]]));
        $acc = self::accessors($probe, $config);
        $out = [];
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
                    $label = self::label($ename, $opname, $point);
                    $rb = $point['body'] ?? [];
                    $rs = $point['response'] ?? [];
                    $writes = in_array($opname, self::WRITES, true);
                    $header = self::transferHeader($ops[$opname]['points'], $point);
                    if (null !== $header) {
                        if (in_array($rb['kind'] ?? null, ['form', 'multipart', 'raw'], true) ||
                            'raw' === ($rs['kind'] ?? null)) {
                            self::$left["codec: {$label} left out, its endpoint requires {$header}"] = $label;
                        }
                        continue;
                    }
                    if (in_array($rb['kind'] ?? null, ['form', 'multipart'], true) && $writes) {
                        $out[ProjectNameTestRunner::rowName($out, "{$label} sends a {$rb['kind']} body")] = ['send', $accessor, $opname, $point];
                    }
                    if ('raw' === ($rb['kind'] ?? null) && $writes) {
                        $binary = true === ($rb['binary'] ?? null);
                        $slot = $binary && self::isSlot($probe->$accessor(), $opname, $point);
                        // Beside no slot, an upload session's append is its driver's.
                        if ($slot || !$binary || !method_exists($probe->$accessor(), 'send')) {
                            $out[ProjectNameTestRunner::rowName($out, "{$label} sends a raw " . ($binary ? 'binary' : 'text') . ' body')] =
                                [$slot ? 'raw' : 'plain', $accessor, $opname, $point];
                        }
                        $out[ProjectNameTestRunner::rowName($out, "{$label} refuses a bare stream past limit.buffer, read no further")] =
                            ['bare', $accessor, $opname, $point];
                    }
                    if ('raw' === ($rs['kind'] ?? null) && 'load' === $opname) {
                        $out[ProjectNameTestRunner::rowName($out, "{$label} reads a raw " . (true === ($rs['binary'] ?? null) ? 'binary' : 'text') . ' body')] =
                            ['read', $accessor, $opname, $point];
                    }
                }
            }
            $out += self::storeCases($probe, $ename, $accessor, $ops);
        }
        // A provider gives one row to skip, as an empty one is an error.
        return [] === $out ? [self::NONE => ['none', '', '', []]] : $out;
    }

    // The slots of an entity that answer bytes, by name, and the write points
    // of any binary field, so the test feature's byte store is driven offline.
    private static function storeCases(ProjectNameSDK $probe, string $ename, string $accessor, array $ops): array
    {
        $out = [];
        $reads = [];
        foreach ($ops['load']['points'] ?? [] as $point) {
            if ('raw' === ($point['response']['kind'] ?? null) && true === ($point['response']['binary'] ?? null) &&
                null === self::transferHeader($ops['load']['points'], $point)) {
                $reads[(string)($point['select']['$action'] ?? '')] = $point;
            }
        }
        if (0 < count($reads)) {
            $out["{$ename}: data() refuses a binary source, and keeps the record it had"] =
                ['refuse', $accessor, $ename, ['reads' => $reads]];
        }
        foreach ($reads as $slot => $point) {
            $out["{$ename}: slot \"{$slot}\" never written answers 404, and a seeded one its bytes"] =
                ['seeded', $accessor, $ename, ['slot' => (string)$slot, 'point' => $point]];
        }
        foreach (['create', 'update', 'patch'] as $opname) {
            foreach ($ops[$opname]['points'] ?? [] as $point) {
                if (null !== self::transferHeader($ops[$opname]['points'], $point)) {
                    continue;
                }
                $rb = $point['body'] ?? [];
                $slot = (string)($point['select']['$action'] ?? '');
                if ('raw' === ($rb['kind'] ?? null) && true === ($rb['binary'] ?? null) && isset($reads[$slot])) {
                    $out[ProjectNameTestRunner::rowName($out, "{$ename}.{$opname}: slot \"{$slot}\" round-trips offline, outside the record")] =
                        ['offline', $accessor, $ename, ['slot' => $slot, 'point' => $point,
                            'read' => $reads[$slot]]];
                }
                // A raw binary body that is no slot is the operation's own: in test
                // mode it answers as declared, a record or text, and no bytes are kept.
                if ('raw' === ($rb['kind'] ?? null) && true === ($rb['binary'] ?? null) &&
                    !isset(self::slots($probe->$accessor())[$slot]) && !method_exists($probe->$accessor(), 'send')) {
                    $out[ProjectNameTestRunner::rowName($out, "{$ename}.{$opname}: a plain raw binary body answers a record offline")] =
                        ['record', $accessor, $ename, ['op' => $opname, 'point' => $point]];
                }
                if ('multipart' !== ($rb['kind'] ?? null) || 'create' !== $opname) {
                    continue;
                }
                foreach ($rb['fields'] ?? [] as $field) {
                    if (true === ($field['binary'] ?? null) && isset($reads[$field['name']])) {
                        $out[ProjectNameTestRunner::rowName($out, "{$ename}.create: multipart field \"{$field['name']}\" fills its slot offline")] =
                            ['parts', $accessor, $ename, ['field' => $field, 'point' => $point,
                                'read' => $reads[$field['name']]]];
                    }
                }
            }
        }
        return $out;
    }

    // A test client holding one record of the entity, its entity addressed to it.
    private static function offline(string $accessor, string $ename, array $point, array $extra = []): array
    {
        $id = self::params($point);
        $client = ProjectNameSDK::test(['entity' => [$ename => ['p1' => $id]]] + $extra);
        $ent = $client->$accessor();
        $ent->data_set($id);
        $ent->match_set($id);
        return [$client, $ent];
    }

    private static function store(ProjectNameSDK $client): mixed
    {
        foreach ($client->features as $f) {
            if ('test' === $f->get_name()) {
                return $f;
            }
        }
        return null;
    }

    private function run_store(string $kind, string $accessor, string $ename, array $c): void
    {
        if ('refuse' === $kind) {
            $client = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => self::$base, 'auth' => ['active' => false]]));
            $ent = $client->$accessor();
            $ent->data_set(['title' => 'kept']);
            $refused = null;
            try {
                $ent->data_set(['title' => 'lost', 'meta' => ['file' => $client->binary()->bytes('x')]]);
            } catch (ProjectNameError $err) {
                $refused = $err;
            }
            $this->assertSame('binary_source_refused', $refused?->sdk_code);
            $this->assertStringContainsString('meta.file', $refused->getMessage());
            $this->assertSame(['title' => 'kept'], $ent->data_get());
            return;
        }
        if ('seeded' === $kind) {
            $slot = $c['slot'];
            [, $ent] = self::offline($accessor, $ename, $c['point']);
            $missing = null;
            try {
                self::handle($ent, '' === $slot ? null : $slot)->bytes();
            } catch (ProjectNameError $err) {
                $missing = $err;
            }
            $this->assertSame(404, $missing?->status);
            [, $seeded] = self::offline($accessor, $ename, $c['point'], ['binary' => [$ename => ['p1' => [
                ('' === $slot ? '$body' : $slot) => ['data' => array_values(unpack('C*', "seed\0" . $slot)),
                    'type' => $c['point']['response']['media']]]]]]);
            $this->assertSame("seed\0" . $slot, self::handle($seeded, '' === $slot ? null : $slot)->bytes());
            return;
        }
        if ('record' === $kind) {
            $point = $c['point'];
            $create = 'create' === $c['op'];
            $client = ProjectNameSDK::test(['entity' => [$ename => ['p1' => self::params($point)]]]);
            $ent = $client->$accessor();
            if (!$create) {
                $ent->data_set(self::params($point));
                $ent->match_set(self::params($point));
            }
            $got = $ent->{$c['op']}(array_merge(self::params($point), self::select($point),
                ['$body' => $client->binary()->bytes(self::content('plain ' . $c['op']),
                    ['type' => $point['body']['media'] ?? null])]));
            $this->assertSame($ent, $got);
            $record = $ent->data_get();
            if ('raw' !== ($point['response']['kind'] ?? null)) {
                $this->assertNotNull($record['id'] ?? null, 'the record has no id: ' . json_encode($record));
            }
            $this->assertStringNotContainsString('plain ', (string)json_encode($record), 'the bytes reached the record');
            $this->assertSame([], self::store($client)->slots()[$ename] ?? [], 'the bytes were kept');
            return;
        }
        if ('offline' === $kind) {
            $slot = $c['slot'];
            [$client, $ent] = self::offline($accessor, $ename, $c['point']);
            $ent->match_set(array_merge(self::params($c['read']), self::params($c['point'])));
            $bytes = self::content("offline {$slot}");
            $got = self::handle($ent, '' === $slot ? null : $slot)->put($client->binary()->bytes($bytes,
                ['type' => $c['point']['body']['media']]));
            $this->assertSame($ent, $got);
            $this->assertSame($bytes, self::handle($ent, '' === $slot ? null : $slot)->bytes());
            $this->assertStringNotContainsString('offline', (string)json_encode($ent->data_get()),
                'the bytes reached the record');
            $described = self::store($client)->slots()[$ename]['p1'][$slot];
            $keys = array_keys($described);
            sort($keys);
            $this->assertSame(['etag', 'size', 'type'], $keys);
            $this->assertSame(strlen($bytes), $described['size']);
            return;
        }
        $field = $c['field'];
        $client = ProjectNameSDK::test(['entity' => [$ename => []]]);
        $bytes = self::content("part {$field['name']}");
        $ent = $client->$accessor();
        $ent->create(array_merge(self::params($c['point']), self::select($c['point']),
            [$field['name'] => $client->binary()->bytes($bytes, ['type' => $field['media'] ?? null])]));
        $this->assertStringNotContainsString('part ', (string)json_encode($ent->data_get()),
            'the bytes reached the record');
        $made = $ent->data_get();
        $match = [];
        foreach (array_keys(self::params($c['read'])) as $name) {
            $match[$name] = $made[$name] ?? $made['id'];
        }
        $ent->match_set($match);
        $this->assertSame($bytes, $ent->binary($field['name'])->bytes());
    }

    // Each slot that moves bytes, and the way it moves them.
    public static function originSlots(): array
    {
        $config = ProjectNameConfig::shared_config();
        $probe = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://127.0.0.1:1', 'auth' => ['active' => false]]));
        $acc = self::accessors($probe, $config);
        $out = [];
        $entities = array_keys($config['entity'] ?? []);
        sort($entities);
        foreach ($entities as $ename) {
            if (null === ($acc[$ename] ?? null)) {
                continue;
            }
            $ent = $probe->{$acc[$ename]}();
            $ops = $config['entity'][$ename]['op'] ?? [];
            foreach (['load', 'update', 'patch', 'create'] as $opname) {
                foreach ($ops[$opname]['points'] ?? [] as $point) {
                    if (null !== self::transferHeader($ops[$opname]['points'], $point)) {
                        continue;
                    }
                    $read = 'load' === $opname && self::isSlot($ent, $opname, $point);
                    $write = 'load' !== $opname && self::isSlot($ent, $opname, $point);
                    if ($read || $write) {
                        $slot = (string)($point['select']['$action'] ?? '');
                        $out["{$ename}.{$opname}:{$slot} " . ($read ? 'download follows bare' : 'upload refused')] =
                            [$acc[$ename], $slot, $point, $read ? 'read' : 'write'];
                    }
                }
            }
        }
        return $out;
    }

    // What reached the two origins since the last call.
    private function originArrivals(): array
    {
        if (null === self::$oproc) {
            self::$oproc = proc_open([PHP_BINARY, '-r', self::ORIGINS], [0 => ['pipe', 'r'], 1 => ['pipe', 'w']],
                self::$opipes);
            self::$obase = trim((string)fgets(self::$opipes[1]));
        }
        $out = [];
        $ready = [self::$opipes[1]];
        $none = null;
        while (0 < (int)stream_select($ready, $none, $none, 0, 100000)) {
            $line = fgets(self::$opipes[1]);
            if (false === $line || '' === $line) {
                break;
            }
            $out[] = json_decode($line, true);
            $ready = [self::$opipes[1]];
        }
        return $out;
    }

    // The credential where a listener may see it: where this API's own auth
    // puts it (a header, a Basic pair, a cookie, the query), or in the header
    // these cases set, which is all an API declaring no auth carries.
    private static function carries(array $a): bool
    {
        $pair = 1 === preg_match('/^basic\s+(\S+)/i', (string)($a['headers']['authorization'] ?? ''), $m) ?
            (string)base64_decode($m[1]) : '';
        return str_contains((string)json_encode($a['headers']), self::ORIGIN_SECRET) ||
            str_contains((string)($a['url'] ?? ''), self::ORIGIN_SECRET) || str_contains($pair, self::ORIGIN_SECRET);
    }

    public function test_this_sdk_has_a_slot_to_send_to_another_origin(): void
    {
        if ([] === self::originSlots()) {
            $this->markTestSkipped(self::NOSLOT);
        }
        $this->assertNotEmpty(self::originSlots(), 'no binary slot was found');
    }

    // A provider gives one row to skip, as an empty one is an error.
    public static function origins(): array
    {
        return self::originSlots() ?: [self::NOSLOT => ['', '', [], 'none']];
    }

    /** @dataProvider origins */
    #[DataProvider('origins')]
    public function test_origins(string $accessor, string $slot, array $point, string $way): void
    {
        if ('none' === $way) {
            $this->markTestSkipped(self::NOSLOT);
        }
        $this->originArrivals();
        $want = 'read' === $way ? $point['response']['media'] : 'application/json';
        $client = new ProjectNameSDK(ProjectNameTestRunner::atPath(ProjectNameTestRunner::signed(['base' => self::$obase,
            'clean' => ['values' => [self::ORIGIN_SECRET]],
            'headers' => ['authorization' => 'Bearer ' . self::ORIGIN_SECRET, 'x-want' => $want]]
            + ProjectNameTestRunner::credential(self::ORIGIN_SECRET, self::ORIGIN_SECRET))));
        $ent = $client->$accessor();
        $ent->data_set(self::params($point));
        $ent->match_set(self::params($point));
        $h = self::handle($ent, '' === $slot ? null : $slot);
        if ('read' === $way) {
            $this->assertSame('FAR-BYTES', $h->bytes(null, ['explain' => []]));
            $arrived = $this->originArrivals();
            $this->assertSame(['api', 'other'], array_column($arrived, 'where'));
            $this->assertTrue(self::carries($arrived[0]), 'the API itself was not sent the credential');
            if (self::carries($arrived[1])) {
                self::$tally['leaked']++;
            }
            $this->assertSame(0, self::$tally['leaked'], 'a credential reached another origin');
            self::$tally['followed']++;
            return;
        }
        $refused = null;
        try {
            $h->put($client->binary()->bytes('UP', ['type' => $point['body']['media']]), null,
                ['explain' => ['on' => true]]);
        } catch (ProjectNameError $err) {
            $refused = $err;
        }
        $this->assertSame('binary_redirect_refused', $refused?->sdk_code);
        $this->assertSame(['api'], array_column($this->originArrivals(), 'where'));
        $explain = $refused->ctx()?->ctrl?->explain;
        $this->assertNotEmpty($explain['fetchdef'] ?? null, 'the explain record is empty');
        $text = json_encode(['refused' => $refused, 'message' => $refused->getMessage(),
            'explain' => ($client->get_utility()->clean)($client->get_root_ctx(), $explain)]);
        $this->assertStringNotContainsString(self::CAPABILITY, (string)$text, 'the Location reached a diagnostic');
        self::$tally['refused']++;
    }

    public function test_this_sdk_has_a_point_to_drive(): void
    {
        $coded = self::coded();
        $this->assertNotEmpty($coded, 'no form, multipart or raw point was found');
        $names = array_keys(self::cases());
        $missed = array_filter($coded, fn ($it) => $it[1] && !in_array($it[0], self::$left, true) &&
            [] === array_filter($names, fn ($name) => str_starts_with($name, $it[0] . ' ')));
        $this->assertSame([], array_column($missed, 0), 'no case drives these');
        if (!in_array(true, array_column($coded, 1), true)) {
            $this->markTestSkipped('the suite sends what a write sends and reads what a load reads, so it drives ' .
                'none of ' . implode(', ', array_column($coded, 0)));
        }
    }

    // Both spellings: PHPUnit 8 and 9 read the annotation, later ones the
    // attribute.
    /** @dataProvider cases */
    #[DataProvider('cases')]
    public function test_codec(string $kind, string $accessor, string $opname, array $point): void
    {
        if ('none' === $kind) {
            $this->markTestSkipped(self::NONE);
        }
        self::$ran++;
        self::$seq++;
        try {
            $this->run_case($kind, $accessor, $opname, $point,
                new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => self::$base, 'auth' => ['active' => false]])));
        } catch (\Throwable $err) {
            self::$failed++;
            throw $err;
        }
    }

    private function run_case(string $kind, string $accessor, string $opname, array $point, ProjectNameSDK $client): void
    {
        if (in_array($kind, ['refuse', 'seeded', 'offline', 'parts', 'record'], true)) {
            $this->run_store($kind, $accessor, $opname, $point);
            return;
        }
        $action = $point['select']['$action'] ?? null;
        $label = "{$accessor}.{$opname}" . (null === $action ? '' : ":{$action}");
        $rb = $point['body'] ?? [];
        $rs = $point['response'] ?? [];

        if ('send' === $kind) {
            [$data, $expect] = self::plan($client, $rb);
            self::answer(['body' => json_encode(['id' => 'p1'])]);
            $client->$accessor()->$opname(array_merge(self::params($point), self::select($point), $data));
            $arrived = $this->arrived();
            $names = array_column($expect, 'name');
            if ('form' === $rb['kind']) {
                $this->assertSame($rb['media'], $arrived['headers']['content-type'] ?? null);
                $got = [];
                foreach (explode('&', $arrived['body']) as $pair) {
                    [$n, $v] = array_pad(explode('=', $pair, 2), 2, '');
                    $got[] = ['name' => urldecode($n), 'value' => urldecode($v)];
                }
                $got = array_values(array_filter($got, fn ($g) => in_array($g['name'], $names, true)));
                $this->assertSame($expect, $got);
            } else {
                $got = array_values(array_filter($this->multipart($arrived),
                    fn ($g) => in_array($g['name'], $names, true)));
                $this->assertSame($expect, $got);
            }
            return;
        }

        $ent = $client->$accessor();
        $ent->data_set(self::params($point));
        $ent->match_set(self::params($point));

        if ('bare' === $kind) {
            $small = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => self::$base, 'auth' => ['active' => false], 'limit' => ['buffer' => 1024]]));
            $pulled = 0;
            $stream = (function () use (&$pulled) {
                for ($i = 0; $i < 64; $i++) {
                    $pulled++;
                    yield str_repeat("\0", 512);
                }
            })();
            $sent = $small->$accessor();
            $sent->data_set(self::params($point));
            $sent->match_set(self::params($point));
            $refused = null;
            try {
                $sent->$opname(array_merge(self::params($point), self::select($point), ['$body' => $stream]));
            } catch (ProjectNameError $err) {
                $refused = $err;
            }
            $this->assertSame('binary_too_large', $refused?->sdk_code);
            $this->assertStringContainsString('binary()->stream(', $refused->getMessage());
            $this->assertLessThanOrEqual(4, $pulled, "the stream was read on to chunk {$pulled}");
            $ready = [self::$pipes[1]];
            $none = null;
            $this->assertSame(0, (int)stream_select($ready, $none, $none, 0, 200000), 'the body was sent');

            self::$seq++;
            self::answer(['body' => json_encode(['id' => 'p1'])]);
            $sent->$opname(array_merge(self::params($point), self::select($point),
                ['$body' => (function () { yield str_repeat("\0", 1024); })()]));
            $this->assertSame(1024, strlen($this->arrived()['body']));
            return;
        }

        if ('plain' === $kind) {
            self::answer(['body' => json_encode(['id' => 'p1'])]);
            $sent = true === ($rb['binary'] ?? null) ?
                $client->binary()->bytes(self::content($label), ['type' => $rb['media']]) : "text \"{$label}\"\n";
            $this->assertSame($ent, $ent->$opname(array_merge(self::params($point), self::select($point),
                ['$body' => $sent])));
            $arrived = $this->arrived();
            $this->assertSame(is_string($sent) ? $sent : self::content($label), $arrived['body']);
            $this->assertSame($rb['media'], $arrived['headers']['content-type'] ?? null);
            return;
        }

        if ('raw' === $kind) {
            self::answer(['body' => json_encode(['id' => 'p1'])]);
            $got = self::handle($ent, $action)->put($client->binary()->bytes(self::content($label),
                ['type' => $rb['media']]));
            $this->assertSame($ent, $got);
            $arrived = $this->arrived();
            $this->assertSame(self::content($label), $arrived['body']);
            $this->assertSame($rb['media'], $arrived['headers']['content-type'] ?? null);
            return;
        }

        if (true === ($rs['binary'] ?? null)) {
            self::answer(['type' => $rs['media'], 'body' => self::content($label)]);
            $this->assertSame(self::content($label), self::handle($ent, $action)->bytes());
            $this->arrived();
            $refused = null;
            try {
                $ent->load(array_merge(self::params($point), self::select($point)));
            } catch (ProjectNameError $err) {
                $refused = $err;
            }
            $this->assertSame('binary_sink_required', $refused?->sdk_code);
        } else {
            $watcher = self::watcher();
            $ent = ProjectNameTestRunner::extendedClient(['base' => self::$base, 'auth' => ['active' => false], 'extend' => [$watcher]])->$accessor();
            $ent->data_set(self::params($point));
            $ent->match_set(self::params($point));
            self::answer(['type' => $rs['media'], 'body' => "café {$label}"]);
            $this->assertSame($ent, $ent->load(array_merge(self::params($point), self::select($point)),
                ['explain' => ['on' => true]]));
            $this->arrived();
            $this->assertSame("café {$label}", $ent->data_get()['$body'] ?? null);
            $this->assertSame("café {$label}", $watcher->last?->ctrl->explain['result']['text'] ?? null);
        }
    }

    // The core read of a slot, with the binary feature off: the same type,
    // identity and length rules as the feature's, by the same functions.
    private static function coreRead(): ?array
    {
        foreach (self::originSlots() as [$accessor, $slot, $point, $way]) {
            if ('read' === $way) {
                return [$accessor, $slot, $point];
            }
        }
        return null;
    }

    private static function core(int $status, array $headers, mixed $body, array &$sent): object
    {
        [$accessor, $slot, $point] = self::coreRead();
        $fetch = function (string $_url, array $def) use ($status, $headers, $body, &$sent): array {
            $sent[] = $def['headers'] ?? [];
            $res = ['status' => $status, 'statusText' => 'OK', 'headers' => $headers];
            $res[is_string($body) ? 'body' : 'stream'] = $body;
            return [$res, null];
        };
        $client = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://api.test', 'auth' => ['active' => false],
            'system' => ['fetch' => $fetch]]));
        $ent = $client->$accessor();
        $ent->data_set(self::params($point));
        $ent->match_set(self::params($point));
        return self::handle($ent, '' === $slot ? null : $slot);
    }

    private static function refusal(callable $fn): ProjectNameError
    {
        try {
            $fn();
        } catch (ProjectNameError $err) {
            return $err;
        }
        throw new \RuntimeException('expected a refusal');
    }

    public function test_h31_the_core_read_refuses_a_coded_answer_another_type_and_a_short_body(): void
    {
        if (null === self::coreRead()) {
            $this->markTestSkipped('this SDK has no binary read');
        }
        $file = 'CORE-' . str_repeat('c', 95);
        $media = (string)self::coreRead()[2]['response']['media'];
        $typed = ['content-type' => $media, 'content-length' => (string)strlen($file)];

        $sent = [];
        $this->assertSame($file, self::core(200, $typed + ['content-encoding' => 'identity, IDENTITY'], $file, $sent)->bytes());
        $asked = [];
        foreach ($sent[0] ?? [] as $name => $value) {
            if ('accept-encoding' === strtolower((string)$name)) {
                $asked[] = $value;
            }
        }
        $this->assertSame(['identity'], $asked);

        $coded = self::refusal(fn () => self::core(200, $typed + ['content-encoding' => 'gzip'], $file, $sent)->bytes());
        $this->assertSame('binary_type_unexpected', $coded->sdk_code, $coded->getMessage());
        $this->assertStringContainsString('content-encoding gzip', $coded->getMessage());

        $other = self::refusal(fn () => self::core(200, ['content-type' => 'text/html'], '<b>x', $sent)->bytes());
        $this->assertSame('binary_type_unexpected', $other->sdk_code, $other->getMessage());

        $short = self::refusal(fn () => self::core(200, ['content-length' => '200'] + $typed, $file, $sent)->bytes());
        $this->assertSame('binary_truncated', $short->sdk_code, $short->getMessage());
        $this->assertStringContainsString('100 of the 200 bytes', $short->getMessage());

        $broken = (function () use ($file) {
            yield substr($file, 0, 40);
            throw new \RuntimeException('socket hang up');
        })();
        $failed = self::refusal(fn () => self::core(200, $typed, $broken, $sent)->bytes());
        $this->assertSame('binary_truncated', $failed->sdk_code, $failed->getMessage());
        $this->assertStringNotContainsString('socket hang up', $failed->getMessage());

        $unchanged = self::refusal(fn () => self::core(304, $typed, null, $sent)->bytes());
        $this->assertSame('request_status', $unchanged->sdk_code);
        $this->assertSame(304, $unchanged->status);
    }
}
