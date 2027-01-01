<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: what the suites of a file that goes by a link share

require_once __DIR__ . '/BinarySupport.php';
require_once __DIR__ . '/CorpusCase.php';
require_once __DIR__ . '/LinkFar.php';

use PHPUnit\Framework\SkippedTest;
use ProjectNameBaseFeature;
use ProjectNameContext;
use ProjectNameSDK;
use ProjectNameTestRunner;

// What a case has of the far ends, which one process serves for all the cases of a suite.
abstract class FarSite
{
    use BinarySupport;

    private static ?string $served = null;
    private static mixed $process = null;
    private static array $pipes = [];
    private static array $ports = [];

    public string $api;
    public string $far;
    public string $dir;
    protected string $signal;

    protected function __construct(string $file)
    {
        if ($file !== self::$served) {
            self::ended();
            self::$process = proc_open([PHP_BINARY, '-d', 'display_errors=stderr', $file],
                [0 => ['pipe', 'r'], 1 => ['pipe', 'w']], self::$pipes);
            self::$ports = json_decode((string)fgets(self::$pipes[1]), true);
            self::$served = $file;
        }
        [$this->api, $this->far] = array_map(fn (string $name): string => 'http://127.0.0.1:' . self::$ports[$name],
            ['api', 'far']);
        $this->dir = self::tmpdir();
        $this->signal = $this->dir . '/signal';
    }

    public static function ended(): void
    {
        self::swept();
        if (null !== self::$process) {
            fclose(self::$pipes[0]);
            proc_terminate(self::$process);
            proc_close(self::$process);
            self::$process = self::$served = null;
        }
    }

    protected static function tell(array $line): array
    {
        fwrite(self::$pipes[0], self::jsonText($line) . "\n");
        return json_decode((string)fgets(self::$pipes[1]), true) ??
            throw new \RuntimeException('the far ends have stopped');
    }

    // Whether the client lets go of so many connections that are held.
    public function letGo(int $many = 1): bool
    {
        for ($i = 0; $i < 500 && self::tell([])['left'] < $many; $i++) {
            usleep(10000);
        }
        return $i < 500;
    }

    // What a call is given up on by: a far end says so, or `giveUp()`.
    public function signal(): \Closure
    {
        return function (): bool {
            clearstatcache();
            return is_file($this->signal);
        };
    }

    public function giveUp(): void
    {
        touch($this->signal);
    }

    public static function mock(ProjectNameSDK $client): object
    {
        return array_values(array_filter($client->features, fn (object $one): bool => 'test' === $one->get_name()))[0];
    }
}

// A case's own API and storage. With no slot there is the storage alone, and `url` is a link
// at it that no operation handed out.
class LinkSite extends FarSite
{
    use CorpusCase;

    public string $url;
    // What the slot's link states, and where: the model's own facts, or a case's.
    public array $facts = [];
    // What each link states beside its URL, with `{n}` for its number.
    public array $states = [];
    // The endpoints of the link's operation, where they are not the model's.
    public ?array $points = null;
    // How many links were handed out before those of a plan.
    public int $before = 0;
    private array $plan = [];

    public function __construct(public ?array $ref, ?array $more = null, public ?string $dialect = null)
    {
        parent::__construct(__DIR__ . '/LinkFar.php');
        $this->url = $this->far . '/files/take?sig=' . self::signature(1);
        if (null !== $ref) {
            $own = array_filter($ref['point']['links'],
                fn (array $link): bool => [$ref['slot'], $ref['way']] === [$link['slot'], $link['dir']]);
            $this->facts = null === $more ? array_values($own) : [$more + ['url' => 'link.href',
                'expires' => 'link.until', 'method' => 'link.method', 'headers' => 'link.headers',
                'slot' => $ref['slot'], 'dir' => $ref['way']]];
        }
        $this->plan(afresh: true);
    }

    // What the far ends do from now on where it is not the usual, by the number of each
    // request, or 0 for any other. Forgets what has come, and with `afresh` every session.
    public function plan(array $holds = [], array $hands = [], array $keeps = [], array $breaks = [],
        ?int $length = null, bool $afresh = false): void
    {
        $this->plan = get_defined_vars();
        @unlink($this->signal);
        $media = str_replace('*/*', 'application/octet-stream', $this->facts[0]['media'] ?? '*/*');
        self::tell($this->plan + ['session' => $this->dialect, 'signal' => $this->signal, 'before' => $this->before,
            'media' => str_replace('/*', '/x-take', $media)] + (null === $this->ref ? [] : $this->answers()));
    }

    // What the API answers: the record of the point that is asked, with the next link.
    private function answers(): array
    {
        [$ref, $fact] = [$this->ref, $this->facts[0]];
        $stated = $this->states + ['url' => $this->far . '/files/take?sig=' . self::signature('{n}')];
        $record = ['id' => 'p1'] + self::params($ref['point']);
        $headers = [];
        foreach (array_intersect_key($stated, array_filter($fact, 'is_string')) as $name => $value) {
            if (str_starts_with($fact[$name], 'header:')) {
                $headers[substr($fact[$name], 7)] = $value;
            } else {
                ProjectNameTestRunner::place($record, $fact[$name], $value);
            }
        }
        $said = function (array $point, array $record, array $headers): array {
            $out = self::recorded($point, $record, $headers);
            return ['headers' => $out['headers'], 'body' => self::jsonText($out['body']['json'])];
        };
        $out = ['link' => $said($ref['point'], 'list' === $ref['op'] ? [$record] : $record, $headers)];
        if (isset($fact['complete'])) {
            [$op, $action] = [$ref['complete']['op'], $ref['complete']['action'] ?? ''];
            $end = self::opPoints($ref['entity'], $op, (string)$action)[0];
            $path = array_map(fn ($part): string => str_starts_with((string)$part, '{') ? 'p1' : (string)$part,
                $end['parts'] ?? []);
            $out['end'] = ['to' => $end['method'] . ' /' . implode('/', $path)] +
                $said($end, ['id' => 'p1'] + self::params($end), []);
        }
        return $out;
    }

    // Each request that came to the API since the plan, or to the storage.
    public function asked(): array
    {
        return $this->seen('asked');
    }

    public function took(): array
    {
        return $this->seen('took');
    }

    private function seen(string $end): array
    {
        return array_map(fn (array $req): \stdClass => (object)(['body' => base64_decode($req['body'] ?? ''),
            'sum' => $req['size'] . ' ' . ($req['sha'] ?? '')] + $req), self::tell([])[$end]);
    }

    // The upload session at the storage that the nth link opens.
    public function session(int $n = 1): \stdClass
    {
        $all = self::tell([])['sessions'];
        return (object)$all['/files/take?sig=' . self::signature($n)];
    }

    // How many requests came to the API, and to the storage.
    public function counts(): array
    {
        $seen = self::tell([]);
        return [count($seen['asked']), count($seen['took'])];
    }

    // The links that the storage was asked by, as the number in each one's signature.
    public function sigs(): string
    {
        return implode(',', array_map(fn (\stdClass $req): string => explode(self::signature(''), $req->url)[1],
            $this->took()));
    }

    // How often the API is asked for a link: never where the record has it already.
    public function asks(): int
    {
        return 'record' === $this->ref['kind'] ? 0 : 1;
    }

    // A client of the case's own. A project can start `retry`, so it is off where a case
    // does not ask for it.
    public function client(array $binary = [], array $feature = [], array $options = []): ProjectNameSDK
    {
        $off = self::featured('retry') ? ['retry' => ['active' => false]] : [];
        return $this->stated(new ProjectNameSDK(ProjectNameTestRunner::atPath($options + ['base' => $this->api,
            'auth' => ['active' => false], 'path' => ['prefix' => '', 'suffix' => ''],
            'headers' => ['x-canary' => self::CANARY, 'cookie' => 'sid=' . self::CANARY],
            'feature' => ['binary' => $binary + ['active' => true]] + $feature + $off])));
    }

    // A client in test mode, whose slot holds the file.
    public function offline(array $net = []): ProjectNameSDK
    {
        $given = ['net' => $net];
        if (null !== $this->ref) {
            [$entity, $media] = [$this->ref['entity'], $this->facts[0]['media'] ?? '*'];
            $held = ['data' => array_values(unpack('C*', LinkFar::file())),
                'type' => str_contains($media, '*') ? 'application/octet-stream' : $media];
            $given += ['entity' => [$entity => ['p1' => ['id' => 'p1'] + self::params($this->ref['point'])]],
                'binary' => [$entity => ['p1' => [$this->ref['slot'] ?: '$body' => $held]]]];
        }
        return $this->stated(ProjectNameSDK::test($given,
            ProjectNameTestRunner::atPath(['feature' => ['binary' => ['active' => true]]])));
    }

    public function stated(ProjectNameSDK $client): ProjectNameSDK
    {
        if (null === $this->ref) {
            return $client;
        }
        if (null !== $this->points) {
            $op = &$client->get_root_ctx()->config['entity'][$this->ref['entity']]['op'][$this->ref['op']];
            $op['points'] = $this->points;
        }
        return self::stating($client, $this->ref, $this->facts);
    }

    // An entity that has what the slot's link comes from, and the slot's handle. The call
    // that answers a record is no part of a case.
    public function on(ProjectNameSDK $client): array
    {
        $ref = $this->ref;
        if ('record' !== $ref['kind']) {
            return self::handle($client, $ref);
        }
        $plan = $this->plan;
        $this->plan();
        $ent = $this->record($client);
        $this->plan(...$plan);
        return [$ent, '' === $ref['slot'] ? $ent->binary() : $ent->binary($ref['slot'])];
    }

    // What a plain call of the operation that hands the link out answers, or the first of it.
    public function record(ProjectNameSDK $client): object
    {
        $ref = $this->ref;
        $made = $client->{$ref['accessor']}()->{$ref['op']}(self::callArgs($ref['point'], ['id' => 'p1']));
        return is_array($made) ? $made[0] : $made;
    }

    // What the mock holds in the slot.
    public function slot(ProjectNameSDK $client): array
    {
        return self::mock($client)->slots()[$this->ref['entity']]['p1'][$this->ref['slot'] ?: '$body'];
    }
}

trait LinkSupport
{
    use BinarySupport;

    // The most that a call may hold of a file of 64 MB.
    protected const LITTLE = 16 << 20;
    protected const WITHOUT = 'this SDK does not have the indirect plugin active';

    // How many cases each block has run, and how many of them failed.
    private static array $ran = [];

    protected static function lackingPlugin(): ?string
    {
        return self::has('indirect') ? null : self::WITHOUT;
    }

    // Ends the suite: what each block ran, or why it was left out.
    protected static function told(array $blocks): void
    {
        FarSite::ended();
        fwrite(STDOUT, "\n");
        foreach ($blocks as $block => $why) {
            [$ran, $failed] = self::$ran[$block] ?? [0, 0];
            fwrite(STDOUT, (null === $why ? '' : "binary: {$block} skipped, {$why}\n") .
                "binary: {$block} ran {$ran} case(s), {$failed} failed\n");
        }
    }

    protected function counted(string $block, \Closure $run): void
    {
        self::$ran[$block] ??= [0, 0];
        self::$ran[$block][0]++;
        try {
            $run();
        } catch (SkippedTest $err) {
            throw $err;
        } catch (\Throwable $err) {
            self::$ran[$block][1]++;
            throw $err;
        }
    }

    // The cases whose needs this SDK, or a slot, has: a plugin, a feature, a form, an
    // operation that ends the write, or a link that can be asked for again.
    protected static function held(?array $ref, array $cases): array
    {
        $has = fn (string $need): bool => match ($need) {
            'form' => is_callable(self::probe()->get_utility()->codec['multipart'] ?? null),
            'end' => null !== $ref['complete'],
            'again' => 'record' !== $ref['kind'],
            default => self::has($need) || self::featured($need),
        };
        return array_filter($cases, fn (array $one): bool => array_slice($one, 1) ===
            array_values(array_filter(array_slice($one, 1), $has)));
    }

    // A file by its length and digest, which a failure shows in place of it.
    protected static function sum(iterable|string $file): string
    {
        [$size, $hash] = [0, hash_init('sha256')];
        foreach (is_string($file) ? [$file] : $file as $piece) {
            $size += strlen($piece);
            hash_update($hash, $piece);
        }
        return $size . ' ' . hash_final($hash);
    }

    protected static function whole(): string
    {
        return self::sum(LinkFar::file());
    }

    protected static function huge(): string
    {
        static $sum = null;
        return $sum ??= self::sum(LinkFar::pieces(LinkFar::HUGE));
    }

    // The same as a file on a disk.
    protected static function hugeAt(string $path): string
    {
        $out = fopen($path, 'wb');
        foreach (LinkFar::pieces(LinkFar::HUGE) as $piece) {
            fwrite($out, $piece);
        }
        fclose($out);
        return $path;
    }

    // The most that was held at once while it ran.
    protected static function heldBy(callable $run): int
    {
        gc_collect_cycles();
        memory_reset_peak_usage();
        $from = memory_get_usage();
        $run();
        return memory_get_peak_usage() - $from;
    }

    // A file to send, in each thing that can hold one: what makes it, whether it can be sent
    // again, and whether its request states a length.
    protected static function sources(ProjectNameSDK $client, string $dir, string $file): array
    {
        $by = $client->binary();
        $out = [
            'bytes' => [fn () => $file, true, true],
            'typed bytes' => [fn () => $by->bytes($file, ['type' => 'audio/x-take']), true, true],
        ];
        if (self::has('fs')) {
            file_put_contents($dir . '/take.wav', $file);
            $out['a path'] = [fn () => $by->path($dir . '/take.wav'), true, true];
        }
        if (self::has('stream')) {
            $out['a stream of its size'] = [fn () => $by->stream([$file], ['size' => strlen($file)]), false, true];
            $out['a stream'] = [fn () => $by->stream([substr($file, 0, 9), substr($file, 9)]), false, false];
        }
        return $out;
    }

    // A request at the storage has these headers and no others, each once: none of the
    // client's, and of those that cURL adds only the host, an encoding and a length.
    protected function assertBare(\stdClass $req, string ...$names): void
    {
        $this->assertSame([], array_values(array_diff($req->names, ['accept-encoding', 'host', ...$names])));
        $this->assertSame(array_unique($req->names), $req->names);
        $this->assertStringNotContainsString(self::CANARY, $req->url . self::jsonText($req->headers));
    }

    // A client with a feature of the program's own, which tells each stage of a call.
    protected static function hooked(ProjectNameSDK $client, \Closure $saw): ProjectNameSDK
    {
        ($client->get_utility()->feature_add)($client->get_root_ctx(),
            new class($saw) extends ProjectNameBaseFeature {
                public function __construct(private \Closure $saw)
                {
                    parent::__construct();
                    $this->name = 'stages';
                }

                public function PrePoint(ProjectNameContext $ctx): void { ($this->saw)('PrePoint', $ctx); }
                public function PreSpec(ProjectNameContext $ctx): void { ($this->saw)('PreSpec', $ctx); }
                public function PreRequest(ProjectNameContext $ctx): void { ($this->saw)('PreRequest', $ctx); }
                public function PreResponse(ProjectNameContext $ctx): void { ($this->saw)('PreResponse', $ctx); }
                public function PreResult(ProjectNameContext $ctx): void { ($this->saw)('PreResult', $ctx); }
                public function PreDone(ProjectNameContext $ctx): void { ($this->saw)('PreDone', $ctx); }
            });
        return $client;
    }

    // A client whose every request goes through a wrapper of the program's own, which is
    // given the transport that it wraps.
    protected static function wrapped(ProjectNameSDK $client, \Closure $wrap): ProjectNameSDK
    {
        $utility = $client->get_root_ctx()->utility;
        $inner = $utility->fetcher;
        $utility->fetcher = fn (ProjectNameContext $ctx, string $url, array $def): array =>
            $wrap($inner(...), $ctx, $url, $def);
        return $client;
    }

    // The bodies of the storage's answers from now on, each of which counts how often it is
    // let go, and each given beside an error where there is one.
    protected static function bodies(LinkSite $s, ProjectNameSDK $client, ?\Throwable $beside = null): \ArrayObject
    {
        $bodies = new \ArrayObject();
        self::wrapped($client, function (\Closure $fetch, ProjectNameContext $ctx, string $url, array $def) use
            ($s, $bodies, $beside): array {
            [$answer, $err] = $fetch($ctx, $url, $def);
            if (null === $answer || !str_starts_with($url, $s->far)) {
                return [$answer, $err];
            }
            $body = self::let(...(isset($answer['stream']) ? iterator_to_array($answer['stream'], false) :
                [$answer['body']]));
            $bodies[] = $body;
            unset($answer['body']);
            return [['stream' => $body] + $answer, $beside];
        });
        return $bodies;
    }

    // Whether each was let go.
    protected static function released(\ArrayObject $bodies): array
    {
        return array_map(fn (object $body): bool => 0 < $body->released, $bodies->getArrayCopy());
    }
}
