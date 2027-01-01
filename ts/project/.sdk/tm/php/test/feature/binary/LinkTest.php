<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: a file that goes by a link, beyond its shared cases
//
// What data cannot say: streams and files on a disk, real sockets, a limit of the
// transport's own, a call that is given up on, hooks, and a wrapper of the program's own.

require_once __DIR__ . '/LinkSupport.php';

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use ProjectNameContext;
use ProjectNameSDK;
use ProjectNameTestRunner;

class LinkTest extends TestCase
{
    use LinkSupport;

    private const UNLINKED = 'this SDK declares no slot that a link moves';
    private const SENT = ['content-length', 'content-type', 'transfer-encoding'];

    // Each case by its name: the method that holds it, and what it needs.
    private const READS = [
        'each way of reading gives the file, and nothing of the client goes with it' => ['readEachWay'],
        'a file of 64 MB is read in constant memory' => ['readHuge'],
        'a file cut short, one that stalls, and no answer at all' => ['readBroken'],
        'a save that breaks goes on by its link, from the bytes it has' => ['saveOn', 'fs', 'resume'],
        'one that breaks past the end of its link goes on by another' => ['saveByAnother', 'fs', 'resume', 'again'],
        'one whose next link is refused too keeps what it has' => ['saveRefused', 'fs', 'resume'],
        'the token of a kept part holds no link, and goes on in another client' => ['saveByToken', 'fs', 'resume'],
        'a stream left before its end lets its connection go' => ['streamLeft', 'stream'],
        'a redirect is followed with nothing of the client, where hosts let it' => ['readRedirected'],
        'a call given up on ends, wherever it is' => ['readGivenUp'],
        'a call that a hook gives up on sends no request for the file' => ['readHooked', 'again'],
        'a call is one run of the pipeline, done after its file' => ['readStages'],
        'a hook that shows its whole call shows nothing that the link states for itself' => ['readShown', 'again'],
        'a wrapper that adds a header to each request fails every leg' => ['readTraced'],
        'an answer that no file is read from is let go' => ['readLetGo'],
        'an error shows no bytes of an answer, nor a place that it names' => ['readQuoted'],
        'a save is held to the digest that its link states' => ['saveDigest', 'fs', 'resume', 'digest'],
        'a link asked for again goes under another key of the feature' => ['readKeyed', 'idempotency', 'again'],
        'an operation that goes without a key is asked again without one' => ['readUnkeyed', 'again'],
        'an answer that is a list hands out the link of its first record' => ['readListed', 'again'],
        'an action is asked for its link, whatever its entity holds' => ['readAsked', 'again'],
        'each header that a link needs can have a place of its own in the answer' => ['readNamed'],
        'a link is found in the answer to each request, in a header too' => ['readFromHeader', 'again'],
        'a link relative to a redirected answer is at the place it came from' => ['readRelative', 'again'],
        'at the API a link replaces what the client states, and no hosts hold it' => ['readAtApi'],
        'a link states a credential of its own, whose refusal refreshes no token' => ['readCredential', 'secrets'],
        'a wrapper that builds each request anew leaves the file outside the deadline' => ['readAnew', 'timeout'],
        'what a wrapper sends once its call is over is as bare' => ['readLate'],
        'of the endpoints of an operation, the one that states the link is asked' => ['readRouted', 'again'],
        'in test mode a file cut short goes on by its link' => ['mockedCut', 'fs', 'resume'],
        'in test mode the slot is read by a link to no real host, signed for it' => ['mockedLink'],
        'in test mode a plain call answers the link, its end as the model names it' => ['mockedPlain', 'again'],
    ];
    private const WRITES = [
        'each thing that holds a file is sent as it is, with its length' => ['sendEach'],
        'the answer to each request is let go' => ['sendLetGo'],
        'a file of 64 MB is sent in constant memory' => ['sendHuge'],
        'a file that went is held by nothing of its call' => ['sendForgotten'],
        'what is no file, or cannot be sent, is refused before a link is asked for' => ['sendNone'],
        'a link that is refused is asked for again, with what can be sent again' => ['sendAgain'],
        'a source that fails, or is not as long as it says, ends the call' => ['sendFailing', 'stream'],
        'a stream that is not read to its end is let go at each end of its call' => ['sendReleased', 'stream'],
        'a far end that does not answer, and an answer that is lost, have no status' => ['sendUnanswered'],
        'the request for a file is tried again only where that stores it once' => ['sendRetried', 'retry'],
        'a redirect is followed with the file at the origin of the link alone' => ['sendRedirected'],
        'a link that states form fields takes the file after them, in a form' => ['sendForm', 'form'],
        'a call given up on ends, as its file goes and between two reads of it' => ['sendGivenUp'],
        'the operation that ends a write is a call of its own, once the file is there' => ['sendEnd', 'end'],
        'in test mode what is put at a link is kept, and is none to read by' => ['mockedPut'],
        'in test mode a file in a form is kept without the form' => ['mockedForm', 'form'],
    ];
    private const OWN = [
        'each way of reading gives the file, and a printed link shows nothing' => ['ownEachWay'],
        'each thing that holds a file is sent as the link says, and it answers the link' => ['ownSent'],
        'an empty type or method counts as none' => ['ownEmpty'],
        'its end is a time, or counts from when the link was made' => ['ownEnd'],
        'its URL is the one that a browser reads in the same text' => ['ownText'],
        'its first refusal is final, and its error shows none of it' => ['ownRefused'],
        'what the client allows holds it as it holds direct()' => ['ownAllowed'],
        'at the API it carries what direct() sends, the credential of a provider too' => ['ownProvided', 'secrets'],
        'in test mode what is put at a URL is read there, and is in no slot' => ['ownMocked'],
        'the token of a kept part names the link, and goes on by one signed anew' => ['ownToken', 'fs', 'resume'],
        'the token that its error carries goes on in another client' => ['ownErrorToken', 'fs', 'resume'],
    ];

    public static function tearDownAfterClass(): void
    {
        self::told(['indirect' => self::lackingSlot(), 'link' => self::lackingPlugin()]);
    }

    private static function lackingSlot(): ?string
    {
        return self::lackingPlugin() ?? ([] === self::linkSlots() ? self::UNLINKED : null);
    }

    // The first slot of each kind takes every case, and each other the link of its own model.
    public static function slotCases(): array
    {
        if (null !== ($why = self::lackingSlot())) {
            return [$why => [null, '', null]];
        }
        $out = [];
        $ran = [];
        foreach (self::linkSlots() as $ref) {
            [$way, $add] = [$ref['way'], function (string $name, string $method, ?array $more) use (&$out, $ref): void {
                $row = ProjectNameTestRunner::rowName($out, self::label($ref) . " {$ref['way']}: {$name}");
                $out[$row] = [$ref, $method, $more];
            }];
            if ([] !== self::directOps($ref)) {
                if ('write' === $way) {
                    $add('a file without a type has that of its own operation', 'ownType', ['media' => 'audio/other']);
                    $add('its own operation takes a file up to the limit of the slot', 'byLimit', []);
                }
                continue;
            }
            $add('its file goes by the link that the model states', 'byTheModel', null);
            if (isset($ran[$way . $ref['kind']])) {
                continue;
            }
            $ran[$way . $ref['kind']] = true;
            foreach (self::held($ref, 'read' === $way ? self::READS : self::WRITES) as $name => $case) {
                $add($name, $case[0], (in_array('form', $case, true) ? ['fields' => 'link.fields'] : []) +
                    (in_array('end', $case, true) ? ['complete' => $ref['complete']] : []));
            }
        }
        return $out;
    }

    public static function ownCases(): array
    {
        $why = self::lackingPlugin();
        return null === $why ? array_map(fn (array $one): array => [$one[0]], self::held(null, self::OWN)) :
            [$why => ['']];
    }

    /** @dataProvider slotCases */
    #[DataProvider('slotCases')]
    public function test_a_file_goes_by_the_link_of_its_slot(?array $ref, string $method, ?array $more): void
    {
        if (null === $ref) {
            $this->markTestSkipped((string)self::lackingSlot());
        }
        $this->counted('indirect', fn () => $this->$method(new LinkSite($ref, $more)));
    }

    /** @dataProvider ownCases */
    #[DataProvider('ownCases')]
    public function test_a_file_goes_by_a_link_that_no_operation_handed_out(string $method): void
    {
        if ('' === $method) {
            $this->markTestSkipped(self::WITHOUT);
        }
        $this->counted('link', fn () => $this->$method(new LinkSite(null)));
    }

    // The file by each way of reading that this SDK has.
    private static function byEach(object $h, string $dir): array
    {
        $got = [self::sum($h->bytes())];
        if (self::has('stream')) {
            $into = fopen('php://temp', 'w+b');
            $h->pipe($into);
            rewind($into);
            array_push($got, self::sum($h->stream()), self::sum($h->open()), self::sum(stream_get_contents($into)));
        }
        if (self::has('fs')) {
            $h->save($dir . '/own.bin');
            $h->saveInto($dir);
            array_push($got, self::sumAt($dir . '/own.bin'), self::sumAt($dir . '/take.bin'));
        }
        return $got;
    }

    private static function sumAt(string $path): string
    {
        return self::sum((string)file_get_contents($path));
    }

    private function assertRead(object $h, string $what = ''): void
    {
        $this->assertSame(self::whole(), self::sum($h->bytes()), $what);
    }

    private function readEachWay(LinkSite $s): void
    {
        [$ent, $h] = $s->on($s->client());
        $record = $ent->data_get();
        $got = self::byEach($h, $s->dir);
        $took = $s->took();
        $this->assertSame(array_fill(0, count($took), self::whole()), $got);
        foreach ($took as $req) {
            $this->assertBare($req);
            $this->assertSame('identity', $req->headers['accept-encoding']);
        }
        // The answer to a plain load is the entity's record.
        $this->assertSame('load' === $s->ref['kind'], $record !== $ent->data_get());
        $this->assertSame([LinkFar::SIZE, 'take.bin'], [$h->info()['size'], $h->info()['name']]);
    }

    private function readHuge(LinkSite $s): void
    {
        $s->plan(holds: [['huge']]);
        [, $h] = $s->on($s->client());
        $got = [];
        if (self::has('stream')) {
            $this->assertLessThan(self::LITTLE, self::heldBy(function () use ($h, &$got): void {
                $got[] = self::sum($h->stream());
            }));
        }
        if (self::has('fs')) {
            $path = $s->dir . '/huge.bin';
            $this->assertLessThan(self::LITTLE, self::heldBy(fn () => $h->save($path)));
            $got[] = filesize($path) . ' ' . hash_file('sha256', $path);
            unlink($path);
        }
        $this->assertSame(array_fill(0, count($got), self::huge()), $got);
    }

    private function readBroken(LinkSite $s): void
    {
        $client = $s->client(['connect' => 200, 'idle' => 200]);
        $s->plan(holds: [['cut']]);
        [, $h] = $s->on($client);
        self::refused(fn () => $h->bytes(), 'binary_truncated');
        foreach (['stall' => ['idle', 200], 'wait' => ['connect', -1]] as $rule => $limit) {
            $s->plan(holds: [[$rule]]);
            $err = self::refused(fn () => $h->bytes(), 'timeout');
            $this->assertSame($limit, [$err->timeout['kind'], $err->status]);
            $this->assertSame([$s->asks(), 1], $s->counts());
            $this->assertTrue($s->letGo(), $rule);
        }
        $s->states = ['url' => 'http://127.0.0.1:1/files/take'];
        $s->plan();
        [, $h] = $s->on($client);
        $this->assertSame(-1, self::refused(fn () => $h->bytes())->status);
    }

    // Saves the slot's file by a client of its own, and gives what its progress said last.
    private static function save(LinkSite $s, array $binary = [], ?array $opts = null): array
    {
        $last = [];
        [, $h] = $s->on($s->client($binary));
        $h->save($s->dir . '/own.bin', $opts, ['progress' => function (array $at) use (&$last): void {
            $last = $at;
        }]);
        return $last;
    }

    // What a save that is cut short asks for, the links that it uses in their order, and the
    // attempt that its last progress names.
    private function assertSaved(LinkSite $s, int $asked, string $sigs, int $attempt): void
    {
        $last = self::save($s);
        $this->assertSame(self::whole(), self::sumAt($s->dir . '/own.bin'));
        $this->assertSame([$asked, $sigs], [count($s->asked()), $s->sigs()]);
        $this->assertSame([$attempt, LinkFar::SIZE], [$last['attempt'], $last['count']]);
        unlink($s->dir . '/own.bin');
    }

    // What a save did that went on from a kept part of 1,000 bytes.
    private function assertWentOn(LinkSite $s): void
    {
        $this->assertSame(self::whole(), self::sumAt($s->dir . '/own.bin'));
        $this->assertSame(['bytes=1000-69999'], array_map(fn (\stdClass $req) => $req->headers['range'], $s->took()));
    }

    private function saveOn(LinkSite $s): void
    {
        $s->plan(holds: [1 => ['cut']]);
        $this->assertSaved($s, $s->asks(), '1,1', 2);
        $next = $s->took()[1];
        $this->assertBare($next, 'if-range', 'range');
        $this->assertSame(['bytes=1000-69999', LinkFar::ETAG], [$next->headers['range'], $next->headers['if-range']]);
    }

    private function saveByAnother(LinkSite $s): void
    {
        // A lifetime counts from the answer: the first is over once it is used.
        $s->states = ['expires' => 1];
        $s->plan(holds: [1 => ['cut']]);
        $this->assertSaved($s, 2, '1,2', 2);
        $s->states = [];
        $s->plan(holds: [1 => ['cut'], 2 => ['say', 403]]);
        $this->assertSaved($s, 2, '1,1,2', 3);
    }

    private function saveRefused(LinkSite $s): void
    {
        $s->plan(holds: [0 => ['say', 403], 1 => ['cut']]);
        $err = self::refused(fn () => self::save($s, [], ['keepPartial' => true]), 'binary_link_expired');
        $this->assertSame([403, 2 * $s->asks(), 2 + $s->asks()], [$err->status, ...$s->counts()]);
        $this->assertSame([1000, 1], [$err->resume['offset'], count(self::partials($s->dir))]);
    }

    private function saveByToken(LinkSite $s): void
    {
        $s->plan(holds: [['cut']]);
        $err = self::refused(fn () => self::save($s, ['attempts' => 1], ['keepPartial' => true]), 'binary_truncated');
        $token = self::jsonText($err->resume);
        $this->assertSame(0, preg_match('/sig|http/', $token), $token);
        $s->plan();
        [, $h] = $s->on($s->client());
        $h->save($s->dir . '/own.bin', ['resume' => json_decode($token, true)]);
        $this->assertWentOn($s);
    }

    private function streamLeft(LinkSite $s): void
    {
        $s->plan(holds: [['stall']]);
        [, $h] = $s->on($s->client());
        $h->stream()->cancel();
        foreach ($h->stream() as $piece) {
            $this->assertStringStartsWith($piece, LinkFar::file());
            break;
        }
        $this->assertTrue($s->letGo(2), 'a connection is held');
    }

    private function readRedirected(LinkSite $s): void
    {
        $s->plan(holds: [1 => ['say', 302, ['location' => $s->api . '/files/back']]]);
        [, $h] = $s->on($s->client());
        $this->assertRead($h);
        $this->assertSame('/files/back', $s->took()[1]->url);
        $this->assertBare($s->took()[1]);
        $other = str_replace('127.0.0.1', '0.0.0.0', $s->far);
        $s->plan(holds: [['say', 302, ['location' => $other . '/files/next']]]);
        self::refused(fn () => $h->bytes(), 'binary_redirect_refused');
        $this->assertCount(1, $s->took());
    }

    // The request for a link goes on to its answer, as cURL is not asked to give up on one,
    // and the call ends there.
    private function readGivenUp(LinkSite $s): void
    {
        $client = $s->client();
        $later = ['say', 202, ['retry-after' => '15']];
        foreach ([[['soon', ['stall']], null], [['soon', $later], null],
            ...(0 === $s->asks() ? [] : [[null, ['signal']]])] as [$holds, $hands]) {
            [, $h] = $s->on($client);
            $s->plan(array_filter([$holds]), array_filter([$hands]));
            self::refused(fn () => $h->bytes(null, ['signal' => $s->signal()]), 'request_aborted');
            $this->assertCount(null === $hands ? 1 : 0, $s->took());
            $this->assertTrue('stall' !== ($holds[1][0] ?? null) || $s->letGo(), 'its connection is held');
        }
    }

    private function readHooked(LinkSite $s): void
    {
        [, $h] = $s->on(self::hooked($s->client(), function (string $stage) use ($s): void {
            if ('PreResponse' === $stage) {
                $s->giveUp();
            }
        }));
        self::refused(fn () => $h->bytes(null, ['signal' => $s->signal()]), 'request_aborted');
        $this->assertSame([1, 0], $s->counts());
    }

    private function readStages(LinkSite $s): void
    {
        $stages = new \ArrayObject();
        [, $h] = $s->on(self::hooked($s->client(), fn (string $stage) =>
            $stages[] = $stage . ' ' . count($s->took())));
        $stages->exchangeArray([]);
        $h->bytes();
        $this->assertSame(['PrePoint 0', 'PreSpec 0', 'PreRequest 0', 'PreResponse 0', 'PreResult 1', 'PreDone 1'],
            $stages->getArrayCopy());
    }

    private function readShown(LinkSite $s): void
    {
        $shown = new \ArrayObject();
        $s->states = ['headers' => ['X-Ref' => 'ref-k3Vt8QpL']];
        $s->plan();
        [, $h] = $s->on(self::hooked($s->client(), fn (string $stage, ProjectNameContext $ctx) =>
            $shown[] = [$stage, self::jsonText(($ctx->utility->clean)($ctx, $ctx))]));
        $shown->exchangeArray([]);
        $this->assertRead($h);
        $this->assertCount(6, $shown);
        $this->assertSame([], array_column(array_filter($shown->getArrayCopy(),
            fn (array $one): bool => str_contains($one[1], 'k3Vt8QpL')), 0));
    }

    private function readTraced(LinkSite $s): void
    {
        $client = $s->client();
        [, $h] = $s->on($client);
        self::wrapped($client, function (\Closure $fetch, ProjectNameContext $ctx, string $url, array $def): array {
            $def['headers']['x-trace'] = 't1';
            return $fetch($ctx, $url, $def);
        });
        self::refused(fn () => $h->bytes(), 'binary_link_refused');
        $this->assertCount(0, $s->took());
    }

    private function readLetGo(LinkSite $s): void
    {
        $client = $s->client();
        $s->plan(holds: [1 => ['say', 202, ['retry-after' => '0']], 2 => ['say', 403]]);
        [, $h] = $s->on($client);
        $bodies = self::bodies($s, $client);
        if (0 === $s->asks()) {
            self::refused(fn () => $h->bytes(), 'binary_link_expired');
        } else {
            $this->assertRead($h);
        }
        $this->assertSame([true, true], array_slice(self::released($bodies), 0, 2));
        $bodies = self::bodies($s, $client, new \RuntimeException('lost'));
        [, $h] = $s->on($client);
        self::refused(fn () => $h->bytes());
        $this->assertSame([true], self::released($bodies));
    }

    private function readQuoted(LinkSite $s): void
    {
        $s->plan(holds: [['say', 500, ['content-type' => 'application/octet-stream',
            'location' => $s->far . '/files/other?sig=' . self::signature(7)], 'BYTES of a take']]);
        [, $h] = $s->on($s->client());
        $err = self::refused(fn () => $h->bytes());
        $this->assertSame(500, $err->status);
        foreach (['BYTES', self::signature(7)] as $lacks) {
            $this->assertStringNotContainsString($lacks, self::quoted($err));
        }
    }

    private function saveDigest(LinkSite $s): void
    {
        $file = LinkFar::file();
        foreach ([[$file, null], [substr($file, 1), 'binary_digest_mismatch']] as [$stated, $code]) {
            $by = new LinkSite($s->ref, ['digest' => 'link.digest']);
            $by->states = ['digest' => self::sha('sha-256', $stated)];
            $path = $by->dir . '/own.bin';
            $held = function (\Closure $save) use ($code, $path): void {
                if (null !== $code) {
                    self::refused($save, $code);
                    return;
                }
                $save();
                $this->assertSame(self::whole(), self::sumAt($path));
                unlink($path);
            };
            $by->plan(holds: [1 => ['cut']]);
            $held(fn () => self::save($by));
            $this->assertCount(2, $by->took());

            // A part that an earlier call kept counts as well.
            $by->plan(holds: [['cut']]);
            $token = self::refused(fn () => self::save($by, ['attempts' => 1], ['keepPartial' => true]),
                'binary_truncated')->resume;
            $by->plan();
            [, $h] = $by->on($by->client());
            $held(fn () => $h->save($path, ['resume' => $token]));
        }
    }

    private function readKeyed(LinkSite $s): void
    {
        $made = 0;
        $s->plan(holds: [1 => ['say', 403]]);
        [, $h] = $s->on($s->client([], ['idempotency' => ['active' => true, 'header' => 'X-Once',
            'methods' => [$s->ref['point']['method']], 'keygen' => function () use (&$made): string {
                return 'key' . ++$made;
            }]]));
        $this->assertRead($h);
        $this->assertSame(['key1', 'key2'],
            array_map(fn (\stdClass $req) => $req->headers['x-once'] ?? null, $s->asked()));
    }

    private function readUnkeyed(LinkSite $s): void
    {
        $s->plan(holds: [1 => ['say', 403]]);
        [, $h] = $s->on($s->client());
        $this->assertRead($h);
        [$first, $next] = array_map(fn (\stdClass $req): array => array_keys($req->headers), $s->asked());
        $this->assertSame($first, $next);
    }

    private function readListed(LinkSite $s): void
    {
        $client = $s->client();
        $utility = $client->get_root_ctx()->utility;
        [$transform, $many] = [$utility->transform_response, 1];
        $utility->transform_response = function (ProjectNameContext $ctx) use ($transform, &$many): array {
            return $ctx->result->resdata = array_fill(0, $many, $transform($ctx));
        };
        [, $h] = $s->on($client);
        $this->assertRead($h);
        $many = 0;
        self::refused(fn () => $h->bytes(), 'binary_link_missing');
    }

    private function readAsked(LinkSite $s): void
    {
        $by = new LinkSite($s->ref, []);
        [$ent, $h] = $by->on($by->client());
        $url = $by->far . '/files/take?sig=' . self::signature(9);
        $ent->data_set(['link' => ['href' => $url, 'until' => '2999-01-01T00:00:00Z']] + (array)$ent->data_get());
        $this->assertRead($h);
        $this->assertTrue('load' === $s->ref['kind'] || 1 === count($by->asked()));
    }

    private function readNamed(LinkSite $s): void
    {
        $by = new LinkSite($s->ref, ['headers' => ['X-Way' => 'link.method']]);
        $by->states = ['method' => 'GET'];
        $by->plan();
        [, $h] = $by->on($by->client());
        $this->assertRead($h);
        $this->assertSame('GET', $by->took()[0]->headers['x-way'] ?? null);
    }

    private function readFromHeader(LinkSite $s): void
    {
        $by = new LinkSite($s->ref, ['url' => 'header:x-link']);
        $by->plan(holds: [1 => ['say', 403]]);
        [, $h] = $by->on($by->client());
        $this->assertRead($h);
        $this->assertSame('1,2', $by->sigs());
    }

    private function readRelative(LinkSite $s): void
    {
        $s->states = ['url' => 'take?sig=' . self::signature('{n}')];
        $s->plan(hands: [1 => ['say', 307, ['location' => '/moved/to/it']], 3 => ['file']]);
        [, $h] = $s->on($s->client());
        $this->assertRead($h);
        $this->assertSame('/moved/to/take?sig=' . self::signature(1), $s->asked()[2]->url);
    }

    private function readAtApi(LinkSite $s): void
    {
        $s->states = ['url' => $s->api . '/files/take?sig=' . self::signature('{n}'),
            'headers' => ['X-Canary' => 'mine']];
        $s->plan();
        [, $h] = $s->on($s->client(['hosts' => ['files.example.test']]));
        $this->assertRead($h);
        [$sent] = $s->took();
        $this->assertSame(['mine', 'sid=' . self::CANARY], [$sent->headers['x-canary'], $sent->headers['cookie']]);
        $this->assertSame(1, array_count_values($sent->names)['x-canary']);
    }

    private function readCredential(LinkSite $s): void
    {
        if (!self::authed()) {
            $this->markTestSkipped('this SDK declares no credential');
        }
        $secrets = ['active' => true, 'exchange' => ['active' => true, 'refresh' => 'cred-w8Vz4Cs6',
            'url' => $s->api . '/token', 'statuses' => [401, 403]]];
        $own = ProjectNameTestRunner::keyed(ProjectNameTestRunner::filled(ProjectNameTestRunner::translated(
            self::credentialed(['base' => $s->api, 'path' => ['prefix' => '', 'suffix' => ''], 'feature' =>
                ['binary' => ['active' => true], 'secrets' => $secrets] +
                (self::featured('retry') ? ['retry' => ['active' => false]] : [])]))));
        if (null === $own) {
            $this->markTestSkipped(ProjectNameTestRunner::UNKEYED);
        }
        $client = $s->stated(new ProjectNameSDK($own));
        $secrets = [self::basic(), self::SECRETS[0], self::SECRETS[1]];
        $theirs = fn (string $text): string => str_replace($secrets, 'cred-x9Kd2Lm5', $text);
        // Where the client's own credential goes, a link's can as well.
        $client->direct(['path' => '/files/take']);
        [$sent] = $s->took();
        [$url, $headers] = [$theirs($sent->url), array_diff_assoc(array_map($theirs, $sent->headers), $sent->headers)];
        $this->assertTrue($url !== $sent->url || [] !== $headers, 'no credential is sent');
        $s->states = ['url' => $s->api . $url, 'headers' => $headers];
        $s->plan(holds: [['say', 401]]);
        [, $h] = $s->on($client);
        self::refused(fn () => $h->bytes(), 'binary_link_expired');
        $this->assertSame([2 * $s->asks(), 1 + $s->asks()], $s->counts());
        foreach ($s->took() as $req) {
            $this->assertSame($url, $req->url);
            $this->assertEquals($headers, array_intersect_key($req->headers, $headers));
            foreach ($secrets as $secret) {
                $this->assertStringNotContainsString($secret, self::jsonText($req->headers));
            }
        }
    }

    private function readAnew(LinkSite $s): void
    {
        $client = self::wrapped($s->client([], ['timeout' => ['active' => true, 'ms' => 300]]),
            fn (\Closure $fetch, ProjectNameContext $ctx, string $url, array $def): array =>
                $fetch($ctx, $url, array_diff_key($def, ['transfer' => 1])));
        foreach ([$s->far, $s->api] as $at) {
            $s->states = ['url' => $at . '/files/take?sig=' . self::signature('{n}')];
            $s->plan(holds: [['sleep', null, 600]]);
            [, $h] = $s->on($client);
            $this->assertRead($h, $at);
        }
    }

    private function readLate(LinkSite $s): void
    {
        $late = null;
        $client = self::wrapped($s->client(), function (\Closure $fetch, ProjectNameContext $ctx, string $url,
            array $def) use ($s, &$late): array {
            $send = fn (): array => $fetch($ctx, $url, $def);
            if (!str_starts_with($url, $s->far)) {
                return $send();
            }
            $late = $send;
            return [null, new \RuntimeException('given up')];
        });
        [, $h] = $s->on($client);
        self::refused(fn () => $h->bytes());
        $late();
        $this->assertCount(1, $s->took());
        $this->assertBare($s->took()[0]);
    }

    private function readRouted(LinkSite $s): void
    {
        $s->points = [array_diff_key($s->ref['point'], ['links' => 1]), $s->ref['point']];
        [, $h] = $s->on($s->client());
        $this->assertRead($h);
    }

    private function mockedCut(LinkSite $s): void
    {
        [, $h] = $s->on($s->offline(['body' => ['cut' => ['after' => 1000]]]));
        $h->save($s->dir . '/own.bin');
        $this->assertSame(self::whole(), self::sumAt($s->dir . '/own.bin'));
    }

    private function mockedLink(LinkSite $s): void
    {
        $client = $s->offline();
        [, $h] = $s->on($client);
        $this->assertRead($h);
        ['url' => $url, 'method' => $method, 'expires' => $ends] = $h->link('read');
        $this->assertStringContainsString('.invalid/', $url);
        $this->assertSame('GET', $method);
        $this->assertGreaterThan(time(), strtotime($ends));
        $this->assertRead($client->binary()->link($url));
        foreach (['/p1/' => '/p2/', 'expires=' => 'expires=9'] as $from => $to) {
            $other = $client->binary()->link(str_replace($from, $to, $url));
            $this->assertSame(403, self::refused(fn () => $other->bytes(), 'binary_link_expired')->status);
        }
        $this->assertSame([0, 0], $s->counts());
    }

    private function mockedPlain(LinkSite $s): void
    {
        $now = time();
        $forms = ['link.expires_in' => fn (mixed $end): bool => 0 < $end && $end <= 86400,
            'link.until' => fn (mixed $end): bool => $now < strtotime($end)];
        foreach (self::config()['entity'][$s->ref['entity']]['fields'] as $field) {
            if (in_array($field['type'], ['`$INTEGER`', '`$NUMBER`'], true)) {
                $forms[$field['name']] = fn (mixed $end): bool => $now < $end && $end < $now + 86400;
            }
        }
        foreach ($forms as $path => $fits) {
            $by = new LinkSite($s->ref, ['url' => 'header:x-link', 'expires' => $path]);
            $client = $by->offline();
            $end = array_reduce(explode('.', $path), fn (array $held, string $name) => $held[$name],
                $by->record($client)->data_get());
            $this->assertTrue($fits($end), $path . ' is ' . self::jsonText($end));
            [, $h] = $by->on($client);
            $this->assertRead($h, $path);
        }
    }

    private function sendEach(LinkSite $s): void
    {
        $client = $s->client();
        [$ent, $h] = $s->on($client);
        foreach (self::sources($client, $s->dir, LinkFar::file()) as $name => [$make, , $sized]) {
            $s->plan();
            $this->assertSame($ent, $h->put($make()), $name);
            [$req] = $s->took();
            $this->assertSame(['PUT', $sized ? (string)LinkFar::SIZE : null, self::whole()],
                [$req->method, $req->headers['content-length'] ?? null, $req->sum], $name);
            $this->assertBare($req, ...self::SENT);
            $info = $h->info();
            $this->assertSame([LinkFar::SIZE, LinkFar::ETAG, 200], [$info['size'], $info['etag'], $info['status']]);
        }
        foreach ([['héllo', 'héllo'], ['', ''],
            ...(self::has('stream') ? [['', $client->binary()->stream([], ['size' => 0])]] : [])] as [$text, $file]) {
            $s->plan();
            $h->put($file);
            [$req] = $s->took();
            $this->assertSame([$text, (string)strlen($text)], [$req->body, $req->headers['content-length'] ?? null]);
        }
    }

    private function sendLetGo(LinkSite $s): void
    {
        $client = $s->client();
        $s->plan(holds: [1 => ['say', 403]]);
        [, $h] = $s->on($client);
        $bodies = self::bodies($s, $client);
        $put = fn () => $h->put(LinkFar::file());
        0 === $s->asks() ? self::refused($put, 'binary_link_expired') : $put();
        $this->assertSame(array_fill(0, 1 + $s->asks(), true), self::released($bodies));
    }

    private function sendHuge(LinkSite $s): void
    {
        $client = $s->client();
        [, $h] = $s->on($client);
        $by = $client->binary();
        $made = self::has('fs') ? ['a path' => $by->path(self::hugeAt($s->dir . '/huge.wav'))] : [];
        if (self::has('stream')) {
            $made['a stream of its size'] = $by->stream(LinkFar::pieces(LinkFar::HUGE), ['size' => LinkFar::HUGE]);
            $made['a stream'] = $by->stream(LinkFar::pieces(LinkFar::HUGE));
        }
        foreach ($made as $name => $source) {
            $s->plan();
            $this->assertLessThan(self::LITTLE, self::heldBy(fn () => $h->put($source)), $name);
            $this->assertSame(self::huge(), $s->took()[0]->sum, $name);
        }
        @unlink($s->dir . '/huge.wav');
    }

    private function sendForgotten(LinkSite $s): void
    {
        $client = $s->client();
        [, $h] = $s->on($client);
        $source = $client->binary()->bytes(LinkFar::file());
        $held = \WeakReference::create($source);
        gc_disable();
        try {
            $h->put($source);
            unset($source);
            $this->assertNull($held->get());
        } finally {
            gc_enable();
        }
    }

    private function sendNone(LinkSite $s): void
    {
        $client = $s->client();
        [, $h] = $s->on($client);
        foreach ([null, 7, [], ['take']] as $source) {
            self::refused(fn () => $h->put($source), 'binary_source_refused');
        }
        self::refused(fn () => $h->put(LinkFar::file(), ['digest' => 'sha-256']), 'binary_link_refused');
        if (self::has('stream')) {
            $spent = $client->binary()->stream([LinkFar::file()]);
            $spent->open($client->get_root_ctx());
            self::refused(fn () => $h->put($spent), 'binary_source_spent');
        }
        $this->assertSame([0, 0], $s->counts());
    }

    private function sendAgain(LinkSite $s): void
    {
        $client = $s->client();
        foreach (self::sources($client, $s->dir, LinkFar::file()) as $name => [$make, $again]) {
            [, $h] = $s->on($client);
            $s->plan(holds: [1 => ['say', 403]]);
            $seen = new \ArrayObject();
            $put = fn () => $h->put($make(), null, ['progress' => fn (array $at) => $seen[] = $at]);
            if (!$again || 0 === $s->asks()) {
                $err = self::refused($put, 'binary_link_expired');
                $this->assertSame([403, 1], [$err->status, count($s->took())], $name);
                continue;
            }
            $put();
            $this->assertSame('1,2', $s->sigs(), $name);
            $this->assertSame([self::whole(), self::whole()], array_column($s->took(), 'sum'), $name);
            $last = $seen[count($seen) - 1];
            $this->assertSame([2, LinkFar::SIZE, 'write'], [$last['attempt'], $last['count'], $last['direction']]);
        }
    }

    private function sendFailing(LinkSite $s): void
    {
        $client = $s->client();
        [, $h] = $s->on($client);
        [$file, $lost] = [LinkFar::file(), new \RuntimeException('take-x9Kd2Lm5')];
        foreach ([['failed while it was sent', null, [$file, $file, $lost]],
            ['gave 70000 of the 70009', LinkFar::SIZE + 9, [$file]],
            ['gave more than the 70000', LinkFar::SIZE, [$file, 'more']],
            ['gave more than the 0', 0, ['more']],
            ['failed while it was sent', 0, [$lost]]] as [$why, $size, $pieces]) {
            $s->plan();
            $source = $client->binary()->stream(self::let(...$pieces), null === $size ? [] : ['size' => $size]);
            $err = self::refused(fn () => $h->put($source), 'binary_source_refused');
            $this->assertStringContainsString($why, $err->getMessage());
            $this->assertSame(-1, $err->status, $why);
            $this->assertStringNotContainsString($lost->getMessage(), self::quoted($err), $why);
            // A request that the far end took for a whole one would store a cut file.
            $this->assertNotContains(true, array_column($s->took(), 'whole'), $why);
            $this->assertNotContains('0', array_column(array_column($s->took(), 'headers'), 'content-length'), $why);
        }
    }

    private function sendReleased(LinkSite $s): void
    {
        $piece = str_repeat("\0", 1 << 20);
        foreach (['binary_link_refused' => ['states' => ['method' => 'GET']], '' => ['holds' => [['lose']]],
            'request_aborted' => ['holds' => [['bite', ['signal', ['lose']]]]]] +
            (0 === $s->asks() ? [] : ['request_status' => ['hands' => [['say', 500]]]]) as $code => $over) {
            $s->states = $over['states'] ?? [];
            $s->plan();
            $client = $s->client();
            [, $h] = $s->on($client);
            $s->plan($over['holds'] ?? [], $over['hands'] ?? []);
            $stream = self::let(...array_fill(0, 64, $piece));
            $source = $client->binary()->stream($stream);
            self::refused(fn () => $h->put($source, null, ['signal' => $s->signal()]), $code ?: null);
            $this->assertSame(1, $stream->released, $code);
        }
    }

    private function sendUnanswered(LinkSite $s): void
    {
        $client = $s->client(['connect' => 200, 'idle' => 200]);
        foreach (self::sources($client, $s->dir, LinkFar::file()) as $name => [$make]) {
            foreach (['timeout' => 'wait', '' => 'lose'] as $code => $rule) {
                [, $h] = $s->on($client);
                $s->plan(holds: [['read', [$rule]]]);
                $err = self::refused(fn () => $h->put($make()), $code ?: null);
                $this->assertSame([-1, 1], [$err->status, count($s->took())], $name);
            }
        }
    }

    private function sendRetried(LinkSite $s): void
    {
        $client = $s->client([], ['retry' => ['active' => true, 'delay' => ['min' => 1, 'max' => 2]]]);
        foreach (['PUT', 'POST', 'PATCH'] as $method) {
            $s->states = ['method' => $method];
            foreach (self::sources($client, $s->dir, LinkFar::file()) as $name => [$make, $again]) {
                $s->plan();
                [, $h] = $s->on($client);
                $s->plan(holds: [1 => ['say', 503]]);
                $twice = 'PUT' === $method && $again;
                $put = fn () => $h->put($make());
                $twice ? $put() : self::refused($put);
                $this->assertSame(array_fill(0, $twice ? 2 : 1, self::whole()), array_column($s->took(), 'sum'),
                    "{$method} {$name}");
            }
        }
    }

    private function sendRedirected(LinkSite $s): void
    {
        $client = $s->client();
        foreach ([[307, '/files/next', 'PUT', true], [308, '/files/next', 'POST', true],
            [302, '/files/next', 'POST', false], [301, '/files/next', 'POST', false],
            [307, $s->api . '/files/back', 'PUT', false]] as [$status, $to, $method, $followed]) {
            $s->states = ['method' => $method];
            $s->plan();
            [, $h] = $s->on($client);
            $s->plan(holds: [1 => ['say', $status, ['location' => $to]]]);
            $put = fn () => $h->put(LinkFar::file());
            if (!$followed) {
                self::refused($put, 'binary_redirect_refused');
                $this->assertCount(1, $s->took(), (string)$status);
                continue;
            }
            $put();
            $this->assertSame(array_fill(0, 2, $method . ' ' . self::whole()),
                array_map(fn (\stdClass $req): string => $req->method . ' ' . $req->sum, $s->took()));
            $this->assertBare($s->took()[1], ...self::SENT);
        }
    }

    private static function formIn(\stdClass $req): array
    {
        preg_match('/boundary="?([^";]+)/', $req->headers['content-type'], $mark);
        $out = [];
        foreach (array_slice(explode('--' . $mark[1], $req->body), 1, -1) as $part) {
            [$head, $body] = explode("\r\n\r\n", $part, 2);
            preg_match('/ name="([^"]*)"/', $head, $name);
            $out[] = [$name[1], substr($body, 0, -2)];
        }
        return $out;
    }

    private function sendForm(LinkSite $s): void
    {
        $client = $s->client();
        $s->states = ['fields' => ['key' => 'take/1', 'policy' => 'cG9saWN5', 'size' => 7]];
        foreach (self::sources($client, $s->dir, LinkFar::file()) as $name => [$make, , $sized]) {
            $seen = new \ArrayObject();
            $s->plan();
            [, $h] = $s->on($client);
            $h->put($make(), null, ['progress' => fn (array $at) => $seen[] = $at]);
            [$req] = $s->took();
            $this->assertBare($req, ...self::SENT);
            $this->assertSame(['POST', $sized ? (string)$req->size : null],
                [$req->method, $req->headers['content-length'] ?? null], $name);
            $form = self::formIn($req);
            $this->assertSame(['file', self::whole()], [$form[3][0], self::sum($form[3][1])], $name);
            $this->assertSame([['key', 'take/1'], ['policy', 'cG9saWN5'], ['size', '7']], array_slice($form, 0, 3));
            $this->assertSame([LinkFar::SIZE, LinkFar::SIZE], [$seen[count($seen) - 1]['count'], $h->info()['size']]);
        }
    }

    private function sendGivenUp(LinkSite $s): void
    {
        $client = $s->client();
        [, $h] = $s->on($client);
        $s->plan(holds: [['signal']]);
        self::refused(fn () => $h->put(LinkFar::file(), null, ['signal' => $s->signal()]), 'request_aborted');
        $this->assertSame([$s->asks(), 1], $s->counts());
        $begun = 0;
        self::hooked($client, function (string $stage) use (&$begun): void {
            $begun += 'PrePoint' === $stage ? 1 : 0;
        });
        // A stream that is no source of the SDK's is read whole before a link is asked for.
        foreach ([[fn (object $given) => $given, [0, 0]],
            ...(self::has('stream') ? [[$client->binary()->stream(...), [$s->asks(), 1]]] : [])] as [$make, $counts]) {
            $s->plan();
            // cURL can read a piece of the body before it sends the headers.
            $source = $make(self::let(str_repeat('take', 1 << 16), function () use ($s): string {
                $s->giveUp();
                return 'take';
            }, 'take'));
            self::refused(fn () => $h->put($source, null, ['signal' => $s->signal()]), 'request_aborted');
            $this->assertSame($counts, $s->counts());
        }
        $this->assertSame(self::has('stream') ? 2 : 1, $begun, 'a call that is no run of the pipeline');
    }

    private function sendEnd(LinkSite $s): void
    {
        $stages = new \ArrayObject();
        $client = self::hooked($s->client(), function (string $stage) use ($s, $stages): void {
            if (in_array($stage, ['PrePoint', 'PreDone'], true)) {
                $stages[] = $stage . ' ' . count($s->took());
            }
        });
        [$ent, $h] = $s->on($client);
        $stages->exchangeArray([]);
        $this->assertSame($ent, $h->put(LinkFar::file(), null, ['headers' => ['x-call' => 'c1']]));
        $this->assertSame(['PrePoint 0', 'PreDone 1', 'PrePoint 1', 'PreDone 1'], $stages->getArrayCopy());
        $this->assertSame('c1', $s->asked()[$s->asks()]->headers['x-call']);

        // Given up on as it is asked for, the file is there and the call is not done.
        [, $h] = $s->on($client);
        $s->plan(hands: [1 + $s->asks() => ['signal']]);
        self::refused(fn () => $h->put(LinkFar::file(), null, ['signal' => $s->signal()]), 'request_aborted');
        $this->assertCount(1, $s->took());
    }

    private function mockedPut(LinkSite $s): void
    {
        $client = $s->offline();
        [, $h] = $s->on($client);
        $h->put(self::let('another ', 'take'));
        $this->assertSame(12, $s->slot($client)['size']);
        $by = $client->binary()->link($h->link('write')['url']);
        $this->assertSame($by, $by->put('one more'));
        $this->assertSame(8, $s->slot($client)['size']);
        self::refused(fn () => $by->bytes(), 'binary_link_expired');
    }

    private function mockedForm(LinkSite $s): void
    {
        $client = $s->offline();
        [, $h] = $s->on($client);
        $link = $h->link('write');
        $this->assertSame('POST', $link['method']);
        $this->assertNotEmpty($link['fields']['key']);
        $h->put($client->binary()->bytes('another take', ['type' => 'audio/x-take']));
        $this->assertSame([12, 'audio/x-take'], [$s->slot($client)['size'], $s->slot($client)['type']]);
        $by = $client->binary()->link($link['url'],
            ['headers' => ['content-type' => 'multipart/form-data; boundary=x']]);
        $this->assertSame(400, self::refused(fn () => $by->put('--x--'))->status);
    }

    // Each slot by the links that the model itself states.
    private function byTheModel(LinkSite $s): void
    {
        $fact = $s->facts[0];
        [, $h] = $s->on($s->client());
        if ('read' === $s->ref['way']) {
            $this->assertRead($h);
        } else {
            $h->put(LinkFar::file());
            $this->assertTrue(str_contains($s->took()[0]->body, LinkFar::file()), 'its file is not sent');
        }
        $this->assertSame([$s->asks() + (null === $s->ref['complete'] ? 0 : 1), 1], $s->counts());
        $stated = array_filter([$fact['headers'] ?? null, $fact['send']['headers'] ?? null], 'is_array');
        $this->assertBare($s->took()[0], ...self::SENT,
            ...array_map('strtolower', array_keys(array_merge(...array_values($stated)))));
    }

    // The slot's handle as a generated entity makes it, with the operation of its own that
    // writes, and the one that hands its link out.
    private static function limited(LinkSite $s, object $ent, object $h, array $link, ?int $most): object
    {
        [$slot, $ref] = [$s->ref['slot'], $s->ref];
        $link += ['op' => $ref['op'], 'action' => self::actionOf($ref['point']) ?? ''];
        return new (get_class($h))($ent, [$slot => ['action' => $slot, 'write' => self::directOps($ref)[0],
            'link' => ['write' => $link]] + (null === $most ? [] : ['max' => $most])], $slot);
    }

    private function ownType(LinkSite $s): void
    {
        [$ent, $h] = $s->on($s->client());
        $own = self::opPoints($s->ref['entity'], self::directOps($s->ref)[0], $s->ref['slot'])[0];
        $media = $own['body']['media'] ?? '*';
        self::limited($s, $ent, $h, [], 1)->put(LinkFar::file());
        $this->assertSame(str_contains($media, '*') ? 'audio/other' : $media,
            $s->took()[0]->headers['content-type']);
    }

    // The operation that a write goes by: the slot's own up to its limit, where it has one.
    private function byLimit(LinkSite $s): void
    {
        $client = $s->client();
        foreach ([[null, false], [LinkFar::SIZE, false], [LinkFar::SIZE - 1, true]] as [$most, $linked]) {
            foreach ([LinkFar::file(), self::let(LinkFar::file())] as $source) {
                [$ent, $h] = $s->on($client);
                $s->plan();
                self::limited($s, $ent, $h, ['session' => ['tus']], $most)->put($source, ['size' => LinkFar::SIZE]);
                $this->assertSame($linked, !str_contains($s->asked()[0]->body, LinkFar::file()), "at most {$most}");
            }
        }
        $none = new (get_class($h))($ent, [], 'none');
        foreach ([fn () => $none->bytes(), fn () => $none->put(LinkFar::file(), ['resume' => []]),
            fn () => $none->link('write')] as $move) {
            self::refused($move, 'binary_slot_unknown');
        }
    }

    private static function printed(mixed $value): string
    {
        ob_start();
        var_dump($value);
        return ob_get_clean() . print_r($value, true) . json_encode($value);
    }

    private function ownEachWay(LinkSite $s): void
    {
        $by = $s->client()->binary()->link($s->url, ['headers' => ['X-Ref' => 'r1']]);
        $this->assertSame([null, null], [$by->info(), $by->token()]);
        $got = self::byEach($by, $s->dir);
        $this->assertSame([0, count($got)], $s->counts());
        $this->assertSame(array_fill(0, count($got), self::whole()), $got);
        foreach ($s->took() as $req) {
            $this->assertBare($req, 'x-ref');
        }
        foreach ([self::signature(''), '127.0.0.1'] as $lacks) {
            $this->assertStringNotContainsString($lacks, self::printed($by));
        }
        $this->assertSame([LinkFar::SIZE, 'take.bin'], [$by->info()['size'], $by->info()['name']]);
    }

    private function ownSent(LinkSite $s): void
    {
        $client = $s->client();
        foreach (self::sources($client, $s->dir, LinkFar::file()) as $name => [$make, , $sized]) {
            $s->plan();
            $by = $client->binary()->link($s->url, ['method' => 'post', 'type' => 'audio/wav']);
            $this->assertSame($by, $by->put($make()), $name);
            [$req] = $s->took();
            $this->assertSame(['POST', $sized ? (string)LinkFar::SIZE : null, self::whole()],
                [$req->method, $req->headers['content-length'] ?? null, $req->sum], $name);
            $this->assertSame('typed bytes' === $name ? 'audio/x-take' : 'audio/wav', $req->headers['content-type']);
            $this->assertBare($req, ...self::SENT);
            $this->assertSame([LinkFar::SIZE, LinkFar::ETAG], [$by->info()['size'], $by->info()['etag']], $name);
        }
    }

    private function ownEmpty(LinkSite $s): void
    {
        $by = $s->client()->binary()->link($s->url, ['type' => '', 'method' => '']);
        $this->assertRead($by);
        $by->put(LinkFar::file());
        $put = $s->took()[1];
        $this->assertSame(['PUT', 'application/octet-stream'], [$put->method, $put->headers['content-type']]);
    }

    private function ownEnd(LinkSite $s): void
    {
        $by = $s->client()->binary();
        foreach ([3600, new \DateTimeImmutable('+1 hour')] as $ends) {
            $this->assertRead($by->link($s->url, ['expires' => $ends]));
        }
        $over = $by->link($s->url, ['expires' => new \DateTimeImmutable('-1 hour')]);
        self::refused(fn () => $over->bytes(), 'binary_link_expired');
        $this->assertCount(2, $s->took());
    }

    private function ownText(LinkSite $s): void
    {
        $by = $s->offline()->binary();
        foreach ([["HTTPS://Files.example.test:443/a b/\u{e9}\\take?sig='\"\u{e9}",
            'https://files.example.test/a%20b/%C3%A9/take?sig=%27%22%C3%A9'],
            ['https://files.example.test?sig=1', 'https://files.example.test/?sig=1']] as [$text, $url]) {
            $by->link($text)->put('take');
            $this->assertSame('take', $by->link($url)->bytes(), $text);
        }
        $other = $by->link('https://files.example.test:80/?sig=1');
        $this->assertSame(404, self::refused(fn () => $other->bytes())->status);
    }

    private function ownAllowed(LinkSite $s): void
    {
        foreach ([['op' => ['load']], ['method' => ['PUT']]] as $allow) {
            $client = $s->client([], [], ['allow' => $allow]);
            $raw = $client->direct(['path' => '/thing'])['err'];
            $err = self::refused(fn () => $client->binary()->link($s->url)->bytes());
            // A method that it does not allow is refused before direct() has a request to send.
            $this->assertSame([$raw->sdk_code, str_replace(': prepare: ', ': direct: ', $raw->getMessage())],
                [$err->sdk_code, $err->getMessage()]);
        }
        $this->assertSame([0, 0], $s->counts());
    }

    private function ownProvided(LinkSite $s): void
    {
        if (!self::authed()) {
            $this->markTestSkipped('this SDK declares no credential');
        }
        $found = ['lookup' => fn (string $name): string => self::SECRETS[0], 'describe' => fn (): string => 'the case'];
        $client = $s->client([], ['secrets' => ['active' => true, 'providers' => [$found]]],
            ['auth' => ['active' => true]]);
        $client->direct(['path' => '/files/take']);
        $this->assertRead($client->binary()->link($s->api . '/files/take'));
        // A signature is of its one request.
        $signer = strtolower(self::config()['schemes'][0]['hmac']['header'] ?? '');
        [$raw, $own] = array_map(fn (\stdClass $req): array => [$req->url, isset($req->headers[$signer]),
            array_diff_key($req->headers, [$signer => 1, 'accept' => 1, 'accept-encoding' => 1])], $s->took());
        $this->assertSame($raw, $own);
    }

    private function ownRefused(LinkSite $s): void
    {
        $s->plan(holds: [['say', 403, ['content-type' => 'text/plain'], 'gone: ' . $s->url]]);
        $client = $s->client();
        $by = $client->binary()->link($s->url);
        $shown = self::quoted(self::refused(fn () => $by->bytes(), 'binary_link_expired'));
        $this->assertCount(1, $s->took());
        $this->assertStringContainsString('gone: ', $shown);
        $this->assertStringNotContainsString(self::signature(1), $shown . self::keptBy($client));
    }

    private function ownMocked(LinkSite $s): void
    {
        [$client, $url] = [$s->offline(), 'https://files.example.test/take?sig=' . self::signature(1)];
        $by = $client->binary();
        $this->assertSame(404, self::refused(fn () => $by->link($url)->bytes())->status);
        $by->link($url)->put(LinkFar::file());
        $this->assertRead($by->link($url));
        $this->assertSame([0, 0], $s->counts());
        $this->assertStringNotContainsString($url, self::jsonText(LinkSite::mock($client)->slots()));
    }

    private function ownToken(LinkSite $s): void
    {
        [$client, $path] = [$s->client(['attempts' => 1]), $s->dir . '/own.bin'];
        $s->plan(holds: [['cut']]);
        $by = $client->binary()->link($s->url);
        $err = self::refused(fn () => $by->save($path, ['keepPartial' => true]), 'binary_truncated');
        $token = json_decode(self::jsonText($by->token()), true);
        $this->assertSame($s->url, $token['url']);
        // A token is kept for later, so its URL is a secret from then on.
        foreach ([self::quoted($err), ($client->get_utility()->clean)($client->get_root_ctx(), $s->url)] as $shown) {
            $this->assertStringNotContainsString(self::signature(1), $shown);
        }
        $s->plan();
        $other = $s->client()->binary();
        self::refused(fn () => $other->link(str_replace('take', 'other', $s->url))->save($path, ['resume' => $token]),
            'binary_resume_invalid');
        $other->link(str_replace(self::signature(1), self::signature(2), $s->url))->save($path, ['resume' => $token]);
        $this->assertWentOn($s);
    }

    // Its URL is masked there, and only the client that made it has masked it before.
    private function ownErrorToken(LinkSite $s): void
    {
        $s->plan(holds: [['cut']]);
        $by = $s->client(['attempts' => 1])->binary()->link($s->url);
        $err = self::refused(fn () => $by->save($s->dir . '/own.bin', ['keepPartial' => true]), 'binary_truncated');
        $token = json_decode(self::jsonText($err->resume), true);
        $this->assertNotEmpty($token['url']);
        $this->assertStringNotContainsString(self::signature(1), $token['url']);
        $s->plan();
        $s->client()->binary()->link($s->url)->save($s->dir . '/own.bin', ['resume' => $token]);
        $this->assertWentOn($s);
    }

    public static function offCases(): array
    {
        return ['the feature off' => [['active' => false]]] +
            (self::has('indirect') ? [] : ['the feature on, without its plugin' => [['active' => true]]]);
    }

    // The methods of a slot that a link moves, where this SDK cannot use one.
    /** @dataProvider offCases */
    #[DataProvider('offCases')]
    public function test_a_link_that_this_sdk_cannot_use(array $binary): void
    {
        $url = 'http://localhost:1/files/take';
        $answer = ['status' => 200, 'statusText' => 'OK', 'headers' => ['content-type' => 'application/json'],
            'json' => fn (): array => ['id' => 'p1', 'url' => $url]];
        $client = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://api.test',
            'auth' => ['active' => false], 'path' => ['prefix' => '', 'suffix' => ''],
            'system' => ['fetch' => fn (): array => [$answer, null]], 'feature' => ['binary' => $binary]]));
        $moves = [fn () => $client->binary()->link($url)];
        foreach (self::linkSlots() as $ref) {
            [, $h] = self::handle($client, $ref);
            $moves[] = fn () => $h->link($ref['way']);
            if ([] !== self::directOps($ref)) {
                continue;
            }
            array_push($moves, ...('write' === $ref['way'] ? [fn () => $h->put(LinkFar::file())] : [
                fn () => $h->bytes(), fn () => $h->stream(), fn () => $h->open(), fn () => $h->pipe(STDERR),
                fn () => $h->save(self::tmpdir() . '/x'), fn () => $h->saveInto(self::tmpdir())]));
            // The operation that hands the link out is one as any other.
            $got = $client->{$ref['accessor']}()->{$ref['op']}(self::callArgs($ref['point']));
            $this->assertTrue('list' === $ref['op'] || str_contains(self::jsonText($got->data_get()), $url));
        }
        foreach ($moves as $move) {
            $this->assertStringContainsString('indirect plugin',
                self::refused($move, 'binary_feature_inactive')->getMessage());
        }
    }
}
