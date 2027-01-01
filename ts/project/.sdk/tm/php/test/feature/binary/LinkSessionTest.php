<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: an upload session at a link, beyond its shared cases
//
// What data cannot say: streams and files on a disk, real sockets, a limit of the
// transport's own, a call that is given up on, and what a client keeps of an upload.

require_once __DIR__ . '/LinkSupport.php';

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use ProjectNameContext;
use ProjectNameSDK;
use ProjectNameTestRunner;

class LinkSessionTest extends TestCase
{
    use LinkSupport;

    private const UNLINKED = 'this SDK declares no slot that such a session writes';
    private const PLAIN = 'this SDK has the plugin of no session that a link opens';

    private const SIZE = 10 * LinkFar::SIZE;
    private const STEP = 327680;
    private const STEPS = ['session' => ['chunk' => self::STEP]];
    private const ONCE = ['session' => ['chunk' => self::STEP, 'attempts' => 1]];

    // The plugin of each dialect, and the sizes that it takes appends in: whole numbers of these.
    private const DIALECTS = ['graph' => ['session-graph', 327680], 'google' => ['session-google', 262144],
        'ietf' => ['session-rufh', 1], 'tus' => ['session-tus', 1]];
    private const SENT = ['content-length', 'content-range', 'content-type', 'tus-resumable', 'upload-complete',
        'upload-draft-interop-version', 'upload-offset'];

    // Each case by its name: the method that holds it, and what it needs.
    private const CASES = [
        'each thing that holds a file goes in appends of a stated length, and nothing of the client with it' =>
            ['sendEach'],
        'a file of 64 MB goes in constant memory, and no more at once than its dialect takes' => ['sendHuge'],
        'a stream of no size goes by the one that the option, its token or the session states' =>
            ['sendUnsized', 'stream'],
        'a source that breaks ends the upload by its own error, and another goes on from there' =>
            ['sendFailing', 'stream'],
        'a stream is read once, so what an append loses of it another file has to bring' => ['sendSpent', 'stream'],
        'an append whose answer is lost or late, or that is cut in two, goes on from what the session has' =>
            ['sendBroken'],
        'a session that does not answer in time is given up on, by the limit that it ran into' => ['sendLate'],
        'a call given up on ends, and leaves what it has to another client' => ['sendGivenUp'],
        'the answers and the file are let go, whatever a transport of the program leaves' => ['sendLetGo'],
        'what an upload leaves on its call does not grow with its appends' => ['leaves'],
        'abort() ends the session, and takes its token from every slot that holds it' => ['aborted'],
        'a client holds nothing of an upload that is done, or whose entity is gone' => ['forgotten'],
        'an upload is one run of the pipeline, and its progress is the file\'s' => ['staged'],
        'an upload that goes on needs no route, and takes no session of another endpoint' => ['unrouted'],
        'a token of a slot is none of an entity\'s own session' => ['resumed'],
        'a request without a body states that length, once' => ['sendNothing', 'session-google'],
        'in test mode a file goes in a session of the mock, and one that is ended is gone' => ['mocked'],
        'in test mode a session is one that the mock handed out, and takes each byte once' => ['mockedOnce'],
        'a link of the caller\'s own opens a session, and its token names it' => ['own'],
    ];

    public static function tearDownAfterClass(): void
    {
        self::told(['linked sessions' => self::lacking()]);
    }

    private static function dialects(): array
    {
        return self::has('indirect') ? array_keys(array_filter(self::DIALECTS,
            fn (array $one): bool => self::has($one[0]))) : [];
    }

    // The slots that a link writes, those without an operation of their own first.
    private static function slots(): array
    {
        $slots = array_values(array_filter(self::linkSlots(self::dialects()),
            fn (array $ref): bool => 'write' === $ref['way']));
        usort($slots, fn (array $a, array $b): int => count(self::directOps($a)) <=> count(self::directOps($b)));
        return $slots;
    }

    private static function lacking(): ?string
    {
        return self::lackingPlugin() ?? ([] === self::slots() ? self::UNLINKED :
            ([] === self::dialects() ? self::PLAIN : null));
    }

    // A slot of each kind takes the first case, and the first of them every one, in each
    // dialect; and each slot goes by the session that its own model states.
    public static function sessionCases(): array
    {
        if (null !== ($why = self::lacking())) {
            return [$why => [null, '', '']];
        }
        $out = $ran = [];
        foreach (self::slots() as $ref) {
            $add = function (string $dialect, string $name, string $method) use (&$out, $ref): void {
                $out[ProjectNameTestRunner::rowName($out, self::label($ref) . " {$dialect}: {$name}")] =
                    [$ref, $dialect, $method];
            };
            $own = array_column(array_filter($ref['point']['links'], fn (array $link): bool =>
                [$ref['slot'], 'write'] === [$link['slot'], $link['dir']]), 'session')[0] ?? '';
            if ([] === self::directOps($ref) && in_array($own, self::dialects(), true)) {
                $add($own, 'its file goes in the session that the model states', 'byTheModel');
            }
            foreach (isset($ran[$ref['kind']]) ? [] : self::dialects() as $dialect) {
                $others = array_diff(array_column(self::DIALECTS, 0), [self::DIALECTS[$dialect][0]]);
                foreach (array_slice(self::held($ref, self::CASES), 0, [] === $ran ? null : 1) as $name => $case) {
                    if ([] === array_intersect($case, $others)) {
                        $add($dialect, $name, $case[0]);
                    }
                }
            }
            $ran[$ref['kind']] = true;
        }
        return $out;
    }

    /** @dataProvider sessionCases */
    #[DataProvider('sessionCases')]
    public function test_a_file_goes_in_an_upload_session_at_its_link(?array $ref, string $dialect,
        string $method): void
    {
        if (null === $ref) {
            $this->markTestSkipped((string)self::lacking());
        }
        $more = 'byTheModel' === $method ? null : ['session' => $dialect];
        $this->counted('linked sessions', fn () => $this->$method(new LinkSite($ref, $more, $dialect)));
    }

    public static function unfitDialects(): array
    {
        $out = [];
        foreach (array_diff(array_keys(self::DIALECTS), self::dialects()) as $dialect) {
            $out[$dialect] = [$dialect];
        }
        return !self::has('indirect') || [] === $out ? ['none' => [null]] : $out;
    }

    /** @dataProvider unfitDialects */
    #[DataProvider('unfitDialects')]
    public function test_a_dialect_that_this_sdk_cannot_use(?string $dialect): void
    {
        if (null === $dialect) {
            $this->markTestSkipped('this SDK has each plugin of a session, or none of a link');
        }
        $s = new LinkSite(null);
        $by = $s->client()->binary()->link($s->url, ['session' => $dialect]);
        $this->assertStringContainsString(self::DIALECTS[$dialect][0],
            self::refused(fn () => $by->put(self::file()), 'binary_feature_inactive')->getMessage());
        $this->assertSame([0, 0], $s->counts());
    }

    private static function file(): string
    {
        static $file = null;
        return $file ??= LinkFar::file(self::SIZE);
    }

    // The slot's handle on an entity of its own, which opens a session of the dialect.
    private static function opened(LinkSite $s, ProjectNameSDK $client): array
    {
        [$ent, $h] = $s->on($client);
        $ref = $s->ref;
        $link = ['op' => $ref['op'], 'action' => self::actionOf($ref['point']) ?? '', 'session' => [$s->dialect]];
        return [$ent, new (get_class($h))($ent,
            [$ref['slot'] => ['action' => $ref['slot'], 'link' => ['write' => $link]]], $ref['slot'])];
    }

    private function assertWhole(LinkSite $s, string $what = '', ?string $sum = null): void
    {
        $one = $s->session();
        $this->assertSame($sum ?? self::sum(self::file()), $one->at . ' ' . $one->sha, $what);
    }

    // A token as text holds it.
    private static function dumped(?array $token): array
    {
        return json_decode(self::jsonText($token), true);
    }

    // Sends half of the file, and gives the token of the upload.
    private function halved(LinkSite $s, ?ProjectNameSDK $client = null): array
    {
        [$ent, $h] = self::opened($s, $client ?? $s->client(self::STEPS));
        $s->plan(breaks: [2 => ['signal']]);
        self::refused(fn () => $h->put(self::file(), null, ['signal' => $s->signal()]), 'request_aborted');
        $s->plan();
        $token = self::dumped($h->token());
        $this->assertSame(self::SIZE, $token['size']);
        $this->assertTrue(0 < $token['offset'] && $token['offset'] < self::SIZE);
        return [$ent, $h, $token];
    }

    private function byTheModel(LinkSite $s): void
    {
        [, $h] = $s->on($s->client(self::STEPS));
        $h->put(self::file());
        $this->assertWhole($s);
    }

    private function sendEach(LinkSite $s): void
    {
        $client = $s->client(self::STEPS);
        foreach (self::sources($client, $s->dir, self::file()) as $name => [$make, , $sized]) {
            [$ent, $h] = self::opened($s, $client);
            $s->plan(afresh: true);
            if (!$sized) {
                self::refused(fn () => $h->put($make()), 'binary_source_refused');
                // Two dialects have a session say how long its file is.
                $asks = in_array($s->dialect, ['ietf', 'tus'], true);
                $this->assertSame($asks ? [$s->asks(), 1] : [0, 0], $s->counts(), $name);
                continue;
            }
            $this->assertSame($ent, $h->put($make()), $name);
            $this->assertWhole($s, $name);
            $sizes = array_filter(array_map(fn (\stdClass $req): int =>
                (int)($req->headers['content-length'] ?? 0), $s->took()));
            $this->assertSame([3, self::SIZE], [count($sizes), array_sum($sizes)], $name);
            foreach ($s->took() as $req) {
                $this->assertBare($req, ...self::SENT);
            }
            $this->assertSame([self::SIZE, null], [$h->info()['size'], $h->token()], $name);
        }
    }

    private function sendHuge(LinkSite $s): void
    {
        $client = $s->client(['session' => ['chunk' => 2 * LinkFar::HUGE]]);
        $by = $client->binary();
        $made = (self::has('fs') ? [$by->path(self::hugeAt($s->dir . '/huge.wav'))] : []) +
            (self::has('stream') ? [1 => $by->stream(LinkFar::pieces(LinkFar::HUGE), ['size' => LinkFar::HUGE])] : []);
        foreach ($made as $source) {
            [, $h] = self::opened($s, $client);
            $s->plan(afresh: true);
            $this->assertLessThan(self::LITTLE, self::heldBy(fn () => $h->put($source)));
            $this->assertWhole($s, '', self::huge());
            $this->assertSame('graph' === $s->dialect ? [62586880, LinkFar::HUGE - 62586880] : [LinkFar::HUGE],
                $s->session()->took);
        }
        @unlink($s->dir . '/huge.wav');
    }

    private function sendUnsized(LinkSite $s): void
    {
        $client = $s->client(self::STEPS);
        $stream = fn () => $client->binary()->stream([self::file()]);
        [, $h] = self::opened($s, $client);
        $h->put($stream(), ['size' => self::SIZE]);
        $this->assertWhole($s, 'by the option');
        $s->plan(afresh: true);
        [, $h, $token] = $this->halved($s);
        $h->put($stream(), ['resume' => $token]);
        $this->assertWhole($s, 'by its token');
        if (in_array($s->dialect, ['ietf', 'tus'], true)) {
            [, $h] = self::opened($s, $client);
            $s->plan(length: self::SIZE, afresh: true);
            $h->put($stream());
            $this->assertWhole($s, 'by the session');
        }
    }

    private function sendFailing(LinkSite $s): void
    {
        $client = $s->client(self::ONCE);
        $stream = self::let(substr(self::file(), 0, 400000), new \RuntimeException('take-x9Kd2Lm5'));
        [, $h] = self::opened($s, $client);
        $err = self::refused(fn () => $h->put($client->binary()->stream($stream, ['size' => self::SIZE])),
            'binary_source_refused');
        $this->assertStringContainsString('failed while it was sent', $err->getMessage());
        $this->assertStringNotContainsString('take-x9Kd2Lm5', self::quoted($err));
        $token = self::dumped($h->token());
        $grain = self::DIALECTS[$s->dialect][1];
        $this->assertSame(intdiv(self::STEP, $grain) * $grain, $token['offset']);
        $this->assertLessThanOrEqual($s->session()->at, $token['offset']);
        self::opened($s, $s->client(self::STEPS))[1]->put(self::file(), ['resume' => $token]);
        $this->assertWhole($s);
    }

    private function sendSpent(LinkSite $s): void
    {
        $client = $s->client(self::STEPS);
        [, $h] = self::opened($s, $client);
        $s->plan(keeps: [1 => 1000], breaks: [1 => ['lose']]);
        $source = $client->binary()->stream([self::file()], ['size' => self::SIZE]);
        self::refused(fn () => $h->put($source), 'binary_source_spent');
        $s->plan();
        self::opened($s, $s->client(self::STEPS))[1]->put(self::file(), ['resume' => self::dumped($h->token())]);
        $this->assertWhole($s);
    }

    private function sendBroken(LinkSite $s): void
    {
        $client = $s->client(self::STEPS + ['connect' => 300, 'idle' => 300]);
        foreach (self::sources($client, $s->dir, self::file()) as $name => [$make, $again]) {
            foreach ($again ? [[[], ['lose']], [[], ['wait']], [[1 => 100000], null]] : [] as $i => [$keeps, $breaks]) {
                [, $h] = self::opened($s, $client);
                $s->plan(keeps: $keeps, breaks: array_filter([1 => $breaks]), afresh: true);
                $h->put($make());
                $this->assertWhole($s, "{$name} {$i}");
                $this->assertNull($h->token(), "{$name} {$i}");
            }
        }
    }

    private function sendLate(LinkSite $s): void
    {
        foreach (['connect' => [['holds' => [1 => ['wait']]], null],
            'idle' => [['breaks' => [1 => ['wait']]], 0]] as $limit => [$plan, $offset]) {
            [, $h] = self::opened($s, $s->client(self::ONCE + [$limit => 200]));
            $s->plan(...$plan, afresh: true);
            $err = self::refused(fn () => $h->put(self::file()), 'timeout');
            $this->assertSame([$limit, $offset], [$err->timeout['kind'], $h->token()['offset'] ?? null]);
            $this->assertTrue($s->letGo(), $limit);
        }
    }

    private function sendGivenUp(LinkSite $s): void
    {
        [, , $token] = $this->halved($s);
        $this->assertSame($s->url, $token['url']);
        [, $other] = self::opened($s, $s->client(self::STEPS));
        $s->plan();
        $other->put(self::file(), ['resume' => $token]);
        $this->assertWhole($s);
        $this->assertSame([0, null], [count($s->asked()), $other->token()]);

        // As it waits for a session that is busy, and before it begins.
        [, $h] = self::opened($s, $s->client(self::STEPS));
        $s->plan(breaks: [2 => ['signal', ['say', 503, ['retry-after' => '15']]]], afresh: true);
        $put = fn () => $h->put(self::file(), null, ['signal' => $s->signal()]);
        self::refused($put, 'request_aborted');
        $this->assertNotNull($h->token());
        $s->plan();
        $s->giveUp();
        self::refused($put, 'request_aborted');
        $this->assertSame([0, 0], $s->counts());
    }

    private function sendLetGo(LinkSite $s): void
    {
        $client = $s->client(self::ONCE);
        $bodies = self::bodies($s, $client);
        foreach (self::sources($client, $s->dir, self::file()) as [$make, , $sized]) {
            if ($sized) {
                [, $h] = self::opened($s, $client);
                $s->plan(afresh: true);
                $h->put($make());
            }
        }
        [, $h] = self::opened($s, $client);
        $token = null;
        $h->put(self::file(), null, ['progress' => function () use (&$token, $h): void {
            $token ??= $h->token();
        }]);
        $client->binary()->abort($token);
        $this->assertNotEmpty($bodies);
        $this->assertNotContains(false, self::released($bodies));
        foreach (self::has('stream') ? [false, true] : [] as $leaves) {
            $client = $s->client(self::ONCE);
            [, $h] = self::opened($s, $client);
            $s->plan(afresh: true);
            self::wrapped($client, function (\Closure $fetch, ProjectNameContext $ctx, string $url, array $def) use
                ($leaves): array {
                if ($leaves && ($def['transfer']['append'] ?? false)) {
                    $def['body']->read(1000);
                    return [['status' => 400, 'statusText' => 'Bad Request', 'headers' => [], 'body' => ''], null];
                }
                return $fetch($ctx, $url, $def);
            });
            $stream = self::let(...str_split(self::file(), 50000));
            $put = fn () => $h->put($client->binary()->stream($stream, ['size' => self::SIZE]));
            $leaves ? self::refused($put, 'binary_source_spent') : $put();
            $this->assertSame(1, $stream->released);
        }
    }

    private function leaves(LinkSite $s): void
    {
        $on = [];
        foreach (['audit', 'cache', 'clienttrack', 'cost', 'debug', 'idempotency', 'metrics', 'ratelimit', 'retry',
            'telemetry', 'timeout'] as $name) {
            $on += self::featured($name) ? [$name => ['active' => true]] : [];
        }
        $left = [];
        foreach ([2, 8] as $steps) {
            $client = self::hooked($s->client(self::STEPS, $on), function (string $stage, ProjectNameContext $ctx) use
                (&$left, $steps): void {
                if ('PreDone' === $stage) {
                    $left[$steps] = array_map(fn (mixed $one): int => is_countable($one) ? count($one) : 1, $ctx->out);
                }
            });
            [, $h] = self::opened($s, $client);
            $s->plan(afresh: true);
            $h->put(str_repeat("\0", $steps * self::STEP));
        }
        $this->assertSame($left[2], $left[8]);
    }

    private function aborted(LinkSite $s): void
    {
        $client = $s->client(self::STEPS);
        [, $h, $token] = $this->halved($s, $client);
        [, $other] = self::opened($s, $client);
        $s->plan(breaks: [1 => ['signal']]);
        self::refused(fn () => $other->put(self::file(), ['resume' => $token], ['signal' => $s->signal()]),
            'request_aborted');
        $this->assertNotNull($other->token());
        $this->assertNotNull($h->token());
        $s->plan();
        $client->binary()->abort($token);
        $this->assertSame(['DELETE'], array_column($s->took(), 'method'));
        $this->assertTrue($s->session()->gone);
        $this->assertBare($s->took()[0], ...self::SENT);
        $this->assertSame([null, null], [$other->token(), $h->token()]);

        // One of no slot is ended as direct() asks, where the client allows that.
        $client = $s->client([], [], ['allow' => ['op' => ['load']]]);
        $raw = $client->direct(['path' => '/thing'])['err'];
        $err = self::refused(fn () => $client->binary()->abort(['entity' => 'link', 'slot' => ''] + $token));
        $this->assertSame($raw->getMessage(), $err->getMessage());
    }

    // Xdebug's develop mode holds the last eight exceptions, with what their callers held.
    private static function collect(): void
    {
        for ($n = 0; $n < 8; $n++) {
            try {
                throw new \Exception();
            } catch (\Exception) {
            }
        }
        gc_collect_cycles();
    }

    private function forgotten(LinkSite $s): void
    {
        $client = $s->client(self::STEPS);
        $open = new \ReflectionProperty($client->_binary, 'open');
        $held = [];
        foreach ([true, false, true, false] as $i => $done) {
            $s->before = $i;
            $s->plan(afresh: true);
            $held[$i] = $done ? self::opened($s, $client) : $this->halved($s, $client);
            if ($done) {
                $held[$i][1]->put(self::file());
            }
        }
        self::collect();
        $this->assertCount(2, $open->getValue($client->_binary));
        // One that is gone goes from the list as the next comes.
        $held = [];
        self::collect();
        $s->before = 4;
        $s->plan(afresh: true);
        $held = $this->halved($s, $client);
        $this->assertCount(1, $open->getValue($client->_binary));
    }

    private function staged(LinkSite $s): void
    {
        $stages = new \ArrayObject();
        $client = self::hooked($s->client(self::STEPS), fn (string $stage) => $stages[] = $stage);
        [, $h] = self::opened($s, $client);
        $stages->exchangeArray([]);
        $counts = [];
        $h->put(self::file(), null, ['progress' => function (array $at) use (&$counts): void {
            $counts[] = $at['count'];
        }]);
        $this->assertSame(['PrePoint', 'PreSpec', 'PreRequest', 'PreResponse', 'PreResult', 'PreDone'],
            $stages->getArrayCopy());
        $rising = $counts;
        sort($rising);
        $this->assertSame([$rising, self::SIZE], [$counts, end($counts)]);
        // Its token can outlive the call, so the session's URL is a secret of the client's.
        $this->assertStringNotContainsString(self::signature(1),
            ($client->get_utility()->clean)($client->get_root_ctx(), $s->url));
    }

    private function unrouted(LinkSite $s): void
    {
        $point = ['links' => $s->facts] + $s->ref['point'];
        [, , $token] = $this->halved($s);
        $select = $point['select'] ?? [];
        $asking = fn (string $name): array =>
            ['select' => ['exist' => [...($select['exist'] ?? []), $name]] + $select] + $point;
        $s->points = [$asking('quality'), $asking('bitrate')];
        [, $h] = self::opened($s, $s->client(self::STEPS));
        $s->plan();
        if (0 < $s->asks()) {
            self::refused(fn () => $h->put(self::file()), 'point_no_match');
        }
        $h->put(self::file(), ['resume' => $token]);
        $this->assertCount(0, $s->asked());
        $this->assertWhole($s);

        $others = array_values(array_diff(self::dialects(), [$s->dialect]));
        if ([] === $others || 'action' !== $s->ref['kind']) {
            return;
        }
        // The session of another endpoint of the operation, which no field of the match names.
        $s->points = [$point, ['links' => [['session' => $others[0]] + $s->facts[0]],
            'select' => ['$action' => 'other'] + $select] + $point];
        [, $h] = self::opened($s, $s->client(self::STEPS));
        $s->plan();
        self::refused(fn () => $h->put(self::file(), ['resume' => ['dialect' => $others[0]] + $token]),
            'binary_resume_invalid');
        $this->assertSame([0, 0], $s->counts());
    }

    private function resumed(LinkSite $s): void
    {
        [, , $token] = $this->halved($s);
        $client = $s->client();
        $s->plan();
        foreach (self::accessors() as $accessor) {
            $ent = $client->$accessor();
            if (method_exists($ent, 'resume')) {
                self::refused(fn () => $ent->resume(['entity' => $ent->get_name()] + $token), 'binary_resume_invalid');
            }
        }
        $this->assertSame([0, 0], $s->counts());
    }

    private function sendNothing(LinkSite $s): void
    {
        $client = $s->client(self::ONCE);
        [, $h] = self::opened($s, $client);
        $s->plan(breaks: [1 => ['say', 500]], afresh: true);
        $this->assertSame(500, self::refused(fn () => $h->put(self::file()))->status);
        $client->binary()->abort($h->token());
        $this->assertSame([['PUT', '0'], ['PUT', '262144'], ['DELETE', '0']], array_map(fn (\stdClass $req): array =>
            [$req->method, $req->headers['content-length'] ?? null], $s->took()));
        foreach ($s->took() as $req) {
            $this->assertBare($req, ...self::SENT);
        }
    }

    private function assertInSlot(LinkSite $s, ProjectNameSDK $client): void
    {
        $held = $s->slot($client);
        $this->assertSame([self::SIZE, '"' . substr(hash('sha256', self::file()), 0, 32) . '"'],
            [$held['size'], $held['etag']]);
    }

    private function mocked(LinkSite $s): void
    {
        $client = $s->offline();
        [, $h] = self::opened($s, $client);
        $h->put(self::file(), ['chunk' => self::STEP]);
        $this->assertInSlot($s, $client);

        $appends = 0;
        self::wrapped($client, function (\Closure $fetch, ProjectNameContext $ctx, string $url, array $def) use
            ($s, &$appends): array {
            if (($def['transfer']['append'] ?? false) && 2 === ++$appends) {
                $s->giveUp();
            }
            return $fetch($ctx, $url, $def);
        });
        [, $h] = self::opened($s, $client);
        self::refused(fn () => $h->put(self::file(), ['chunk' => self::STEP], ['signal' => $s->signal()]),
            'request_aborted');
        $token = self::dumped($h->token());
        $client->binary()->abort($token);
        $this->assertSame(404, self::refused(fn () => $h->put(self::file(), ['resume' => $token]),
            'binary_session_expired')->status);
    }

    private function mockedOnce(LinkSite $s): void
    {
        $client = $s->offline();
        [, $h] = self::opened($s, $client);
        $put = fn (string $url, ?string $dialect = null) => $client->binary()->link($url,
            ['session' => $dialect ?? $s->dialect])->put(self::file(), ['chunk' => self::STEP]);
        $url = $h->link('write')['url'];
        $this->assertSame(1 === $s->asks(), $url !== $h->link('write')['url']);
        foreach (['https://files.example.test/take', explode('?', $url)[0], str_replace('/p1/', '/p2/', $url),
            str_replace('expires=', 'expires=9', $url), str_replace('upload=', 'upload=9', $url)] as $other) {
            $this->assertSame(404, self::refused(fn () => $put($other), 'binary_session_expired')->status, $other);
        }
        foreach (array_diff(self::dialects(), [$s->dialect]) as $other) {
            self::refused(fn () => $put($url, $other), 'binary_session_expired');
        }
        $put($url);
        $this->assertInSlot($s, $client);
        self::refused(fn () => $put($url),
            'graph' === $s->dialect ? 'binary_session_expired' : 'binary_session_conflict');
        $this->assertSame([0, 0], $s->counts());
    }

    private function own(LinkSite $s): void
    {
        $link = fn () => $s->client(self::STEPS)->binary()->link($s->url, ['session' => $s->dialect]);
        $by = $link();
        $s->plan(breaks: [2 => ['signal']]);
        $err = self::refused(fn () => $by->put(self::file(), null, ['signal' => $s->signal()]), 'request_aborted');
        $token = self::dumped($by->token());
        $this->assertSame($s->url, $token['url']);
        $this->assertStringNotContainsString(self::signature(1), self::quoted($err));
        $s->plan();
        $by = $link();
        $this->assertSame($by, $by->put(self::file(), ['resume' => $token]));
        $this->assertWhole($s);
        $this->assertSame([0, self::SIZE], [count($s->asked()), $by->info()['size']]);
        self::refused(fn () => $by->bytes(), 'binary_link_refused');
    }
}
