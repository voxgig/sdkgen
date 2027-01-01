<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: a file that an entity sends in numbered parts, beyond its shared cases
//
// What data cannot say: streams and files on a disk, real sockets, a call that is given up
// on, one upload inside another, memory, and what a program runs by hand in test mode. Every
// upload of this SDK goes to an API and a storage in a process of their own.

require_once __DIR__ . '/LinkSupport.php';
require_once __DIR__ . '/PartsFar.php';

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;
use ProjectNameBinarySource;
use ProjectNameBinarySourceBase;
use ProjectNameContext;
use ProjectNameError;
use ProjectNameSDK;
use ProjectNameTestRunner;

// One upload of this SDK, by its model and what a case states in its place, and the far
// ends that take it.
class PartsSite extends FarSite
{
    use CorpusCase;
    use PartsUploads;

    private static ?array $named = null;

    public int $size;
    public int $part;
    public array $opening;
    // What each part's record has beside its own, and an upload's in the answer to a kind.
    public array $more = [];
    public array $tells = [];

    private function __construct(public string $entity, array $kase)
    {
        parent::__construct(__DIR__ . '/PartsFar.php');
        ['size' => $this->size, 'part' => $this->part] = $kase['file'];
        $this->opening = self::openingOf($entity, $kase);
        $this->plan(afresh: true);
    }

    public static function during(string $entity, array $kase, \Closure $run): void
    {
        self::withFacts($entity, $kase, fn () => $run(new self($entity, $kase)));
    }

    // Each entity that is an upload in parts, and what `kindOf` says of it.
    public static function uploads(): array
    {
        $names = array_keys(self::$named ??= self::accessors());
        sort($names);
        $names = array_filter($names, fn (string $name): bool => 'parts' === (self::factsOf($name)['dialect'] ?? null));
        return array_combine($names, array_map(self::kindOf(...), $names));
    }

    public function facts(): array
    {
        return self::factsOf($this->entity);
    }

    public function kind(): array
    {
        return self::kindOf($this->entity);
    }

    // The name of the upload's key in a match, and its field in a record.
    public function key(): array
    {
        return self::keyOf($this->entity);
    }

    public function restate(\Closure $facts): void
    {
        self::$entities[$this->entity]['session'] = $facts($this->facts());
    }

    // Runs where a load of the upload itself hands out the link of each part, and the record
    // that opened the upload states one.
    public function handingOut(\Closure $run): void
    {
        $part = $this->facts()['part'];
        $links = self::pointsOf($this->entity, $part)[0]['links'];
        $this->tells = ['open' => self::linked($this->entity, [], $links, $this->far . '/parts/none')];
        foreach (array_keys(self::$entities[$this->entity]['op']['load']['points']) as $n) {
            self::$entities[$this->entity]['op']['load']['points'][$n]['links'] = $links;
        }
        $itself = ['entity' => null, 'accessor' => null, 'args' => [...($part['args'] ?? []), $this->key()[0]]];
        // The completion then lists each answer whole, but for its link.
        $session = ['part' => $itself, 'complete' => ['item' => null]];
        self::withFacts($this->entity, ['file' => ['part' => $this->part], 'session' => $session,
            'args' => array_fill_keys(array_keys($part['fields']), ['load' => false])], $run);
    }

    // What the far ends do that is not the usual, by the kind of a request and its number.
    // Forgets what has come, and with `afresh` every upload.
    public function plan(array $rules = [], bool $afresh = false): void
    {
        @unlink($this->signal);
        $ops = array_filter(self::named($this->facts(), [...self::ROLES, 'slot']));
        self::tell(['rules' => $rules, 'afresh' => $afresh, 'signal' => $this->signal, 'entity' => $this->entity,
            'entities' => self::named(self::$entities, [$this->entity, ...array_column($ops, 'entity')]),
            'size' => $this->size, 'part' => $this->part, 'opening' => $this->opening, 'more' => $this->more,
            'tells' => $this->tells]);
    }

    public function refusing(int $status, string $role, int ...$nths): void
    {
        $this->plan([$role => array_fill_keys($nths, ['say', $status])]);
    }

    // A client with its credential, but where a signer would refuse the parts: a form has no
    // hash of its bytes, nor has a body that is read as it goes.
    public function client(array $binary = [], array $feature = [], array $options = []): ProjectNameSDK
    {
        $unsigned = self::hashes() && ('form' === $this->kind()['bytes'] || isset($options['limit']));
        $off = self::featured('retry') ? ['retry' => ['active' => false]] : [];
        return self::modelled(new ProjectNameSDK(ProjectNameTestRunner::atPath(array_replace(
            $unsigned ? ['auth' => ['active' => false]] : self::credentialed(),
            ['base' => $this->api, 'path' => ['prefix' => '', 'suffix' => ''],
                'feature' => ['binary' => $binary + ['active' => true]] + $feature + $off], $options))));
    }

    // The entities beside its own that the file goes to, or is completed into, each with the
    // key of its record.
    private function beside(string $id): array
    {
        $names = array_filter([$this->facts()['complete']['entity'] ?? null, $this->facts()['slot']['entity'] ?? null]);
        return array_fill_keys($names, $id);
    }

    // What names the record of each that an upload is for.
    public function naming(string $id): array
    {
        $beside = $this->beside($id);
        return array_combine(array_map(fn (string $name): string => $name . '_id', array_keys($beside)), $beside);
    }

    // A client in test mode, with records for a file to go to.
    public function offline(array $ids, array $binary = []): ProjectNameSDK
    {
        $held = [];
        foreach ($ids as $id) {
            foreach ($this->beside($id) as $name => $_id) {
                $held[$name][$id] = [self::keyOf($name)[1] => $id];
            }
        }
        $off = self::featured('retry') ? ['retry' => ['active' => false]] : [];
        return self::modelled(ProjectNameSDK::test(['entity' => $held], ProjectNameTestRunner::atPath(
            ['feature' => ['binary' => $binary + ['active' => true]] + $off])));
    }

    public function fresh(ProjectNameSDK $client, ?string $entity = null): object
    {
        return $client->{(self::$named ??= self::accessors())[$entity ?? $this->entity]}();
    }

    // An entity whose upload is open, with the requests before it forgotten.
    public function opened(ProjectNameSDK $client, array $more = []): object
    {
        $this->plan();
        $ent = $this->fresh($client);
        $ent->create(array_replace($this->opening, $more));
        $this->plan();
        return $ent;
    }

    // Another entity that loads the last upload, by what the endpoint takes.
    public function loaded(ProjectNameSDK $client): object
    {
        $ent = $this->fresh($client);
        $ent->load([$this->key()[0] => $this->last()['id']] + $this->loadedBy());
        $this->plan();
        return $ent;
    }

    // What a load of the upload takes beside its key.
    public function loadedBy(): array
    {
        return self::named($this->opening, self::argumentsFor($this->entity, 'load'));
    }

    // Opens an upload of every other entity that has one, under this key.
    public function openOthers(ProjectNameSDK $client, string $key): void
    {
        foreach (array_diff(array_keys(self::uploads()), [$this->entity]) as $name) {
            $opening = self::openingOf($name, ['file' => ['part' => $this->part]]);
            $this->fresh($client, $name)->create([self::keyOf($name)[1] => $key] + $opening);
        }
    }

    // What a call of an operation of the upload is given where a program makes it by hand.
    public function byHand(array $op, array $record): array
    {
        $paths = array_filter($op['fields'] ?? [], fn (string $path): bool => !str_contains($path, '{'));
        return array_replace(self::callArgs(self::pointsOf($this->entity, $op)[0]), isset($op['entity']) ? [] : $record,
            array_map(fn (string $path): mixed => self::inside($record, $path), $paths),
            isset($op['list']) ? [$op['list'] => []] : []);
    }

    // The requests so far, but for those that ask for a link.
    public function requests(): array
    {
        return array_values(array_map(fn (array $req): \stdClass => (object)$req, array_filter(
            self::tell([])['all'] ?? [], fn (array $req): bool => 'ask' !== $req['role'])));
    }

    public function roles(): array
    {
        return array_column($this->requests(), 'role');
    }

    public function took(): array
    {
        return array_map(fn (array $req): \stdClass => (object)$req, self::tell([])['took']);
    }

    // The requests of so many parts of an upload, and of its completion.
    public function flow(int $parts = 3): array
    {
        return [...array_fill(0, $parts, 'part'), ...($this->kind()['complete'] ? ['complete'] : [])];
    }

    // The last upload, or the nth: its key, the sizes of its parts, and what it has of its file.
    public function last(?int $n = null): array
    {
        $all = self::tell([])['uploads'];
        $one = $all[$n ?? count($all) - 1];
        return ['file' => base64_decode($one['file'])] + $one;
    }

    // The name and the type of each file in a form, and what was wrong with the requests.
    public function names(): array
    {
        return self::tell([])['names'];
    }

    public function wrong(): array
    {
        return self::tell([])['wrong'];
    }
}

class PartsSessionTest extends TestCase
{
    use LinkSupport;

    private const NONE = 'this SDK declares no upload in parts';

    private const SIZE = 2600;
    private const PART = 1000;
    private const ONCE = ['session' => ['attempts' => 1]];
    // The size of the parts alone is the case's, so the one that the record states is its own.
    private const SIZE_IN = ['size' => ['part' => self::PART, 'total' => 'bytes']];

    // Each case by its name: the method that holds it, and what an upload needs for it: a
    // plugin, a feature, or what `kindOf` says of one.
    private const CASES = [
        'each thing that holds a file goes as it is, in requests that state their length' => ['sendEach'],
        'a stream of no size goes by the one that the upload\'s record states' => ['sendUnsized', 'stream'],
        'a file of 64 MB goes in the memory of its parts, and in less where that holds none' =>
            ['sendHuge', 'formless'],
        'a part that memory holds is read once, and a larger one each time it goes' => ['readOnce'],
        'a stream goes where its whole alone is over limit.buffer, and where its one part is not' =>
            ['sendWithin', 'stream'],
        'each part in a form has the name of the file and its type' => ['sendNamed', 'form'],
        'a part goes again, alone, where its answer is lost, late or cut, as does a completion' => ['sendBroken'],
        'a stream is read once, and a part of it that failed goes again' => ['sendStream', 'stream'],
        'of a stream, the last part alone goes again once the API has lost it' => ['sendLast', 'stream', 'held'],
        'a stream whose parts are all there is asked for its size alone, also where the completion failed' =>
            ['sendUnread', 'stream', 'complete'],
        'a part that the API\'s list gives without what is null is not missing' => ['listNulls', 'held', 'list'],
        'a stream is let go at each end of its upload, and where that is complete before' => ['sendLetGo', 'stream'],
        'a source that breaks ends the upload by what broke it, and another goes on from there' =>
            ['sendFailing', 'stream'],
        'progress names the part under way and counts whole parts, and a token fits it' => ['progress'],
        'a token names its upload, also where no operation takes the key' => ['named'],
        'a call that fails leaves the upload as it was' => ['failed'],
        'an upload that another entity loads goes on with what the path of that load has' => ['loaded', 'loads'],
        'a size that the upload\'s record alone states is loaded once, before a part goes' =>
            ['loadSize', 'stream', 'loads'],
        'a link is asked for with each part, whatever the upload\'s own record holds' =>
            ['askEach', 'link', 'reads', 'loads'],
        'a call given up on ends with the request under way, and leaves a token to go on by' => ['sendGivenUp'],
        'the retry feature sends a part again by itself, which the upload does not count' => ['retried', 'retry'],
        'explain has what ended an upload, in the context of its error' => ['explained'],
        'what an upload leaves on its client and its calls does not grow with its parts' => ['leaves'],
        'a plugin that an upload needs is named before any request, and no other is needed' => ['needs'],
        'a hash that the completion alone states needs its plugin before anything is loaded' =>
            ['needsFirst', 'digest', 'complete', 'loads'],
        'uploads of one client, each begun in the midst of another, do not mix' => ['nested'],
        'in test mode a stream goes in parts to the slot that its upload is for, beside another' =>
            ['mocked', 'stream'],
        'in test mode a call of the same operations by hand is answered as any, and changes no upload' =>
            ['mockedByHand'],
        'in test mode an upload that is given up as the bytes of a part come is no file' => ['mockedGivenUp', 'abort'],
        'in test mode a part that the mock has lost goes again, and no other' => ['mockedLost', 'held'],
        'in test mode an upload is its entity\'s, and another\'s with its key changes nothing of it' =>
            ['mockedApart'],
    ];

    // What a case states of its upload, beside its file.
    private const STATED = [
        'sendHuge' => ['file' => ['size' => LinkFar::HUGE, 'part' => 4 << 20]],
        'leaves' => ['file' => ['size' => self::SIZE, 'part' => 100]],
        'sendUnsized' => self::SIZE_IN,
        'loadSize' => self::SIZE_IN,
        'needsFirst' => ['size' => ['part' => 'limits.part'],
            'session' => ['complete' => ['fields' => ['x-sum' => '{sha256}']]]],
    ];

    public static function tearDownAfterClass(): void
    {
        self::told(['uploads in parts' => [] === PartsSite::uploads() ? self::NONE : null]);
    }

    private static function fits(array $kind, string $need): bool
    {
        return match ($need) {
            'form', 'link' => $need === $kind['bytes'],
            'formless' => 'form' !== $kind['bytes'],
            default => true === ($kind[$need] ?? null) || self::has($need) || self::featured($need),
        };
    }

    // Every case on each upload, or the one of a plugin that the upload lacks here.
    public static function uploadCases(): array
    {
        $out = [];
        foreach (PartsSite::uploads() as $entity => $kind) {
            $lacks = array_filter(['session-parts', ...$kind['plugins']], fn (string $name): bool => !self::has($name));
            $cases = [] === $lacks ? array_filter(self::CASES, fn (array $case): bool => [] === array_filter(
                array_slice($case, 1), fn (string $need): bool => !self::fits($kind, $need))) :
                ['an upload is refused for the plugin that this SDK lacks' => ['lacking']];
            foreach ($cases as $name => $case) {
                $out[ProjectNameTestRunner::rowName($out, "{$entity}: {$name}")] = [$entity, $case[0]];
            }
        }
        return [] === $out ? [self::NONE => ['', '']] : $out;
    }

    /** @dataProvider uploadCases */
    #[DataProvider('uploadCases')]
    public function test_a_file_goes_in_parts(string $entity, string $method): void
    {
        if ('' === $entity) {
            $this->markTestSkipped(self::NONE);
        }
        $kase = (self::STATED[$method] ?? []) + ['file' => ['size' => self::SIZE, 'part' => self::PART]];
        PartsSite::during($entity, $kase, fn (PartsSite $s) => $this->counted('uploads in parts',
            function () use ($s, $method): void {
                $this->$method($s);
                $this->assertSame([], $s->wrong());
            }));
    }

    private static function digest(string $data): string
    {
        return base64_encode(hash('sha256', $data, true));
    }

    private static function stream(ProjectNameSDK $client, ?string $file = null): ProjectNameBinarySourceBase
    {
        $file ??= PartsFar::tape();
        return $client->binary()->stream([$file], ['size' => strlen($file)]);
    }

    // A token as text holds it.
    private static function dumped(array $token): array
    {
        return json_decode(self::jsonText($token), true);
    }

    // Sends a file whose requests are to be these, after which the API has it whole.
    private function assertSends(PartsSite $s, object $ent, mixed $source, array $want, ?array $ctrl = null): object
    {
        $answer = $ent->send($source, null, $ctrl);
        $this->assertSame($want, $s->roles());
        $this->assertSame(bin2hex(substr(PartsFar::tape(), 0, $s->size)), bin2hex($s->last()['file']));
        return $answer;
    }

    // Holds a refusal to its code, to what it names, and to the requests before it.
    private function assertRefuses(PartsSite $s, \Closure $call, string $code, string $naming = '',
        array $want = []): ProjectNameError
    {
        $err = self::refused($call, $code);
        $this->assertStringContainsString($naming, $err->getMessage());
        $this->assertSame($want, $s->roles());
        return $err;
    }

    // Holds the file in the slot that an upload is for, of the record beside where it names one.
    private function assertInSlot(PartsSite $s, ProjectNameSDK $client, object $ent, string $beside = 'p1',
        ?string $file = null): void
    {
        $file ??= PartsFar::tape();
        $slot = $s->facts()['slot'];
        $of = $slot['entity'] ?? $s->entity;
        $id = $of === $s->entity ? $ent->data_get()[$s->key()[1]] : $beside;
        $held = PartsSite::mock($client)->slots()[$of][$id][$slot['action']];
        $this->assertSame([strlen($file), '"' . substr(hash('sha256', $file), 0, 32) . '"'],
            [$held['size'], $held['etag']]);
    }

    // Runs what a case does as the nth request with a part's bytes comes, whose answer it can
    // give, and lists those requests.
    private static function meeting(ProjectNameSDK $client, int $nth, \Closure $does): \ArrayObject
    {
        $met = new \ArrayObject();
        self::wrapped($client, function (\Closure $fetch, ProjectNameContext $ctx, string $url, array $def) use
            ($met, $nth, $does): array {
            if (isset($def['body']) && 'write' === ($def['transfer']['direction'] ?? null)) {
                $met[] = $url;
                $own = $nth === count($met) ? $does() : null;
                if (is_array($own)) {
                    return $own;
                }
            }
            return $fetch($ctx, $url, $def);
        });
        return $met;
    }

    // How many members each array and object has that is reached from a value, by the way to it.
    private static function sizes(mixed $value, string $at = '', array &$seen = []): array
    {
        if ($value instanceof \Closure || is_scalar($value) || null === $value || is_resource($value) ||
            (is_object($value) && isset($seen[spl_object_id($value)]))) {
            return [];
        }
        if (is_object($value)) {
            $seen[spl_object_id($value)] = $value;
        }
        $members = $value instanceof \ArrayObject ? $value->getArrayCopy() : (array)$value;
        $out = [$at => is_countable($value) ? count($value) : count($members)];
        foreach ($members as $name => $one) {
            $out += self::sizes($one, $at . '.' . str_replace("\0", '', (string)$name), $seen);
        }
        return $out;
    }

    private function lacking(PartsSite $s): void
    {
        $lacks = array_values(array_filter(['session-parts', ...$s->kind()['plugins']],
            fn (string $name): bool => !self::has($name)))[0];
        $ent = $s->opened($s->client());
        $this->assertRefuses($s, fn () => $ent->send(PartsFar::tape()), 'binary_feature_inactive', $lacks);
    }

    private function sendEach(PartsSite $s): void
    {
        $client = $s->client();
        foreach (self::sources($client, $s->dir, PartsFar::tape()) as $name => [$make, , $sized]) {
            $ent = $s->opened($client);
            if (!$sized) {
                $this->assertRefuses($s, fn () => $ent->send($make()), 'binary_source_refused', 'size');
                continue;
            }
            $this->assertSends($s, $ent, $make(), $s->flow());
            $sizes = [self::PART, self::PART, 600];
            $lengths = array_map(fn (\stdClass $req): int => (int)($req->headers['content-length'] ?? -1),
                array_slice($s->requests(), 0, 3));
            $this->assertSame($sizes, $s->last()['sizes'], $name);
            'form' === $s->kind()['bytes'] ? $this->assertNotContains(-1, $lengths, $name) :
                $this->assertSame($sizes, $lengths, $name);
            foreach ($s->took() as $req) {
                $this->assertBare($req, 'content-length', 'content-type');
            }
        }
    }

    private function sendUnsized(PartsSite $s): void
    {
        $client = $s->client();
        $ent = $s->opened($client);
        // An API can write a whole number with a point.
        $ent->data_set(['bytes' => (float)self::SIZE] + $ent->data_get());
        $this->assertSends($s, $ent, $client->binary()->stream([PartsFar::tape()]), $s->flow());
    }

    private function sendHuge(PartsSite $s): void
    {
        $by = $s->client()->binary();
        $made = (self::has('fs') ? [$by->path(self::hugeAt($s->dir . '/huge.wav'))] : []) +
            (self::has('stream') ? [1 => $by->stream(LinkFar::pieces(LinkFar::HUGE), ['size' => LinkFar::HUGE])] : []);
        foreach ($made as $source) {
            foreach ($source->replayable() ? [16 << 20, 1 << 20] : [16 << 20] as $buffer) {
                $ent = $s->opened($s->client([], [], ['limit' => ['buffer' => $buffer]]));
                $most = self::heldBy(fn () => $ent->send($source));
                $this->assertSame([$s->flow(16), self::huge()], [$s->roles(), $s->last()['sum']]);
                $this->assertLessThan($buffer < $s->part ? 2 << 20 : 12 << 20, $most);
            }
        }
        @unlink($s->dir . '/huge.wav');
    }

    private function readOnce(PartsSite $s): void
    {
        foreach ([self::PART, self::PART - 1] as $buffer) {
            $client = $s->client([], [], ['limit' => ['buffer' => $buffer]]);
            $source = new class(PartsFar::tape()) extends ProjectNameBinarySource {
                public array $opens = [];

                public function openAt(ProjectNameContext $ctx, int $offset): iterable
                {
                    $this->opens[] = $offset;
                    return parent::openAt($ctx, $offset);
                }
            };
            $ent = $s->opened($client);
            $s->refusing(500, 'part', 2);
            $this->assertSends($s, $ent, $source, $s->flow(4));
            $opens = count(array_keys($source->opens, self::PART, true));
            self::PART === $buffer ? $this->assertSame(1, $opens) : $this->assertGreaterThan(1, $opens);
            if (self::PART !== $buffer && self::has('stream')) {
                $ent = $s->opened($client);
                $send = fn () => $ent->send(self::stream($client));
                $this->assertRefuses($s, $send, 'binary_source_refused', 'raise it');
            }
        }
    }

    private function sendWithin(PartsSite $s): void
    {
        foreach ([[self::PART, self::SIZE], [self::PART - 1, 600]] as [$buffer, $size]) {
            $client = $s->client([], [], ['limit' => ['buffer' => $buffer]]);
            $s->size = $size;
            $this->assertSends($s, $s->opened($client), self::stream($client, substr(PartsFar::tape(), 0, $size)),
                $s->flow(1 + intdiv($size, self::PART)));
        }
    }

    private function sendNamed(PartsSite $s): void
    {
        file_put_contents($s->dir . '/tape.wav', PartsFar::tape());
        $typed = ['type' => 'audio/wav'];
        foreach ([self::PART, self::PART - 1] as $buffer) {
            $client = $s->client([], [], ['limit' => ['buffer' => $buffer]]);
            $by = $client->binary();
            foreach ([$by->bytes(PartsFar::tape(), ['name' => 'tape.wav'] + $typed),
                ...(self::has('fs') ? [$by->path($s->dir . '/tape.wav', $typed)] : [])] as $file) {
                $this->assertSends($s, $s->opened($client), $file, $s->flow());
                $this->assertSame(array_fill(0, 3, ['tape.wav', 'audio/wav']), $s->names());
            }
        }
    }

    private function sendBroken(PartsSite $s): void
    {
        $client = $s->client(['connect' => 500, 'idle' => 500]);
        $turns = [['part', 2, 'lose'], ['part', 2, 'wait']];
        // What a storage says beside its headers is not read.
        if ('link' !== $s->kind()['bytes']) {
            $turns[] = ['part', 2, 'cut'];
        }
        if ($s->kind()['complete']) {
            array_push($turns, ['complete', 1, 'lose'], ['complete', 1, 'cut']);
        }
        foreach ($turns as [$role, $nth, $ends]) {
            $ent = $s->opened($client);
            $s->plan([$role => [$nth => ['ends', $ends]]]);
            $this->assertSends($s, $ent, PartsFar::tape(), 'part' === $role ? $s->flow(4) : [...$s->flow(), $role]);
            $token = $ent->token();
            $this->assertSame([[self::PART, self::PART, 600], self::SIZE, self::digest(PartsFar::tape())],
                [$s->last()['sizes'], $token['offset'], $token['sha256']], "{$role} {$ends}");
        }
    }

    private function sendStream(PartsSite $s): void
    {
        $client = $s->client();
        $ent = $s->opened($client);
        $s->refusing(503, 'part', 2, 4);
        $this->assertSends($s, $ent, self::stream($client), $s->flow(5));
        $this->assertSame(self::digest(PartsFar::tape()), $ent->token()['sha256']);
    }

    private function sendLast(PartsSite $s): void
    {
        $client = $s->client();
        // The API loses a part before its nth answer to a completion, those before which fail for now.
        $losing = fn (int $index, int $nth) => $s->plan(['complete' =>
            array_fill(1, $nth - 1, ['say', 500]) + [$nth => ['drop', null, $index]]]);
        foreach ([1, 2] as $nth) {
            $ent = $s->opened($client);
            $losing(2, $nth);
            $this->assertSends($s, $ent, self::stream($client),
                [...$s->flow(), ...array_fill(0, $nth - 1, 'complete'), 'held', 'part', 'complete']);
        }
        $ent = $s->opened($client);
        $losing(1, 1);
        $err = $this->assertRefuses($s, fn () => $ent->send(self::stream($client)), 'binary_parts_incomplete', 'stream',
            [...$s->flow(), 'held']);
        $this->assertSame([400, 'request_status', 400], [$err->status, $err->cause->sdk_code, $err->cause->status]);
    }

    private function sendUnread(PartsSite $s): void
    {
        $ent = $s->opened($s->client(self::ONCE));
        $s->refusing(500, 'complete', 1);
        $this->assertRefuses($s, fn () => $ent->send(PartsFar::tape()), 'request_status', '500', $s->flow());
        $this->assertSame(self::digest(PartsFar::tape()), $ent->token()['sha256']);
        $client = $s->client();
        $by = $s->fresh($client)->resume(self::dumped($ent->token()));
        $s->refusing(500, 'complete', 1);
        // A hash of the whole file takes the bytes as well.
        $hashed = preg_grep('/\{(md5|sha\d+)/', $s->facts()['complete']['fields'] ?? []);
        $unread = $client->binary()->stream(self::let(new \RuntimeException('it is read')), ['size' => self::SIZE]);
        $this->assertSends($s, $by, [] === $hashed ? $unread : self::stream($client), ['complete', 'complete']);
    }

    private function listNulls(PartsSite $s): void
    {
        $s->more = ['kind' => 'part', 'until' => null];
        $ent = $s->opened($s->client());
        $s->plan(['complete' => [1 => ['drop', null, 1]]]);
        $this->assertSends($s, $ent, PartsFar::tape(), [...$s->flow(), 'held', 'part', 'complete']);
    }

    private function sendLetGo(PartsSite $s): void
    {
        $client = $s->client();
        $of = fn (object $file): object => $client->binary()->stream($file, ['size' => self::SIZE]);
        $ent = $s->opened($client);
        foreach ([1, 2] as $_time) {
            $file = self::let(PartsFar::tape());
            $this->assertSends($s, $ent, $of($file), $s->flow());
            $this->assertSame(1, $file->released);
        }
        $ent = $s->opened($client);
        $file = self::let(PartsFar::tape());
        $s->refusing(422, 'part', 1, 2);
        $this->assertSame(422, self::refused(fn () => $ent->send($of($file)))->status);
        $this->assertSame(1, $file->released);
    }

    private function sendFailing(PartsSite $s): void
    {
        $client = $s->client();
        $file = PartsFar::tape();
        $ent = $s->opened($client);
        $broken = self::let(substr($file, 0, 700), substr($file, 700, 700), new \RuntimeException('the tape broke'));
        $err = $this->assertRefuses($s, fn () => $ent->send($client->binary()->stream($broken, ['size' => self::SIZE])),
            'binary_source_refused', '', ['part']);
        $this->assertSame('the tape broke', $err->cause->getMessage());
        $token = self::dumped($ent->token());
        $this->assertSame(self::PART, $token['offset']);
        $by = $s->fresh($client)->resume($token);
        $s->plan();
        $this->assertSends($s, $by, self::stream($client), $s->flow(2));
        $ent = $s->opened($client);
        $short = $client->binary()->stream([substr($file, 0, 1500)], ['size' => self::SIZE]);
        $this->assertRefuses($s, fn () => $ent->send($short), 'binary_source_refused', '', ['part']);
    }

    private function progress(PartsSite $s): void
    {
        $ent = $s->opened($s->client());
        $seen = [];
        $progress = function (array $at) use ($ent, &$seen): void {
            $token = $ent->token();
            $seen[] = [$at['part'] ?? null, $at['attempt'], $at['count'], $at['total'], $token['offset'],
                count($token['parts'] ?? [])];
        };
        $s->refusing(500, 'part', 2);
        $this->assertSends($s, $ent, PartsFar::tape(), $s->flow(4), ['progress' => $progress]);
        $first = $s->facts()['part']['first'] ?? 1;
        $went = fn (int $n, int $attempt): array => [$first + $n, $attempt, $n * self::PART, self::SIZE,
            $n * self::PART, $s->kind()['list'] ? $n : 0];
        $this->assertSame([$went(0, 1), $went(1, 1), $went(1, 2), $went(2, 2)],
            array_values(array_filter($seen, fn (array $one): bool => null !== $one[0])));
        [$part, , $count, $total, $offset] = end($seen);
        $this->assertSame([null, self::SIZE, self::SIZE, self::SIZE], [$part, $count, $total, $offset]);
    }

    private function named(PartsSite $s): void
    {
        $s->restate(function (array $facts): array {
            unset($facts['part']['args'], $facts['part']['fields']);
            return array_diff_key($facts, array_flip(['complete', 'abort', 'held', 'loads']));
        });
        $client = $s->client();
        $token = $s->opened($client)->token();
        [$name, $id] = [$s->key()[0], $s->last()['id']];
        $this->assertSame([$id, $id],
            [$token['match'][$name], $s->fresh($client)->resume($token)->match_get()[$name]]);
    }

    private function failed(PartsSite $s): void
    {
        $ent = $s->opened($s->client());
        $s->refusing(422, 'part', 2, 3);
        $this->assertSame(422, self::refused(fn () => $ent->send(PartsFar::tape()))->status);
        $token = $ent->token();
        $s->refusing(422, 'open', 1);
        $this->assertRefuses($s, fn () => $ent->create($s->opening), 'request_status', '422', ['open']);
        $this->assertSame([$token, self::PART], [$ent->token(), $token['offset']]);
        $s->plan();
        $this->assertSends($s, $ent, PartsFar::tape(), $s->flow(2));
    }

    private function loaded(PartsSite $s): void
    {
        // The record says nothing of what it was loaded by.
        $s->tells = ['load' => array_fill_keys(array_keys($s->loadedBy()), null)];
        $client = $s->client();
        $s->opened($client);
        $ent = $s->loaded($client);
        $match = $ent->match_get();
        $this->assertSame($match, $s->fresh($client)->resume($ent->token())->match_get());
        $this->assertSends($s, $ent, PartsFar::tape(), $s->flow());
        $this->assertSame($match, $ent->match_get());
    }

    private function loadSize(PartsSite $s): void
    {
        $s->tells = ['load' => ['bytes' => self::SIZE]];
        $client = $s->client();
        $ent = $s->opened($client);
        $s->refusing(500, 'part', 1);
        $this->assertSends($s, $ent, $client->binary()->stream([PartsFar::tape()]), ['load', ...$s->flow(4)]);
    }

    private function askEach(PartsSite $s): void
    {
        $s->handingOut(function () use ($s): void {
            $this->assertSends($s, $s->opened($s->client()), PartsFar::tape(), $s->flow());
            $this->assertCount(3, $s->took());
        });
    }

    private function sendGivenUp(PartsSite $s): void
    {
        $client = $s->client();
        $waits = fn (int $status): array => ['soon', ['say', $status, ['retry-after' => '20']]];
        $turns = [['part', 2, ['signal', ['sleep', null, 500]], self::PART], ['part', 2, $waits(503), self::PART]];
        if ($s->kind()['complete']) {
            array_push($turns, ['complete', 1, $waits(503), self::SIZE], ['complete', 1, $waits(202), self::SIZE]);
        }
        $send = fn (object $ent): \Closure => fn () => $ent->send(PartsFar::tape(), null, ['signal' => $s->signal()]);
        foreach ($turns as [$role, $nth, $rule, $offset]) {
            $ent = $s->opened($client);
            $s->plan([$role => [$nth => $rule]]);
            $began = microtime(true);
            self::refused($send($ent), 'request_aborted');
            $this->assertLessThan(10, microtime(true) - $began);
            $token = $ent->token();
            $this->assertSame([$offset, self::digest(substr(PartsFar::tape(), 0, $offset))],
                [$token['offset'], $token['sha256']]);
            $s->plan();
            $this->assertSends($s, $ent, PartsFar::tape(), $s->flow(self::PART === $offset ? 2 : 0));
        }
        $ent = $s->opened($client);
        $s->giveUp();
        $this->assertRefuses($s, $send($ent), 'request_aborted');
    }

    private function retried(PartsSite $s): void
    {
        $client = $s->client(self::ONCE, ['retry' => ['active' => true, 'delay' => ['min' => 1, 'max' => 2]]]);
        foreach (self::sources($client, $s->dir, PartsFar::tape()) as [$make, , $sized]) {
            if ($sized) {
                $ent = $s->opened($client);
                $s->refusing(503, 'part', 2);
                $this->assertSends($s, $ent, $make(), $s->flow(4));
            }
        }
    }

    // Explain goes to a call by its value, so what it gathers is read from a context.
    private function explained(PartsSite $s): void
    {
        $ent = $s->opened($s->client());
        $s->refusing(422, 'part', 1, 2);
        $err = self::refused(fn () => $ent->send(PartsFar::tape(), null, ['explain' => ['on' => true]]));
        $this->assertSame($err->getMessage(), $err->ctx()->ctrl->explain['err']['message'] ?? null);
    }

    private function leaves(PartsSite $s): void
    {
        $left = [];
        foreach ([3, 12] as $parts) {
            $outs = [];
            $client = self::hooked($s->client(), function (string $stage, ProjectNameContext $ctx) use (&$outs): void {
                if ('PreDone' === $stage) {
                    $outs[] = self::sizes($ctx->out);
                }
            });
            $s->size = $s->part * $parts;
            $ent = $s->opened($client);
            $outs = [];
            $this->assertSends($s, $ent, substr(PartsFar::tape(), 0, $s->size), $s->flow($parts));
            // PHP frees what refers to itself, as a call and its file's transfer do, in a run of its collector.
            gc_collect_cycles();
            $left[] = [$outs[$parts - 1], self::sizes($client)];
        }
        $this->assertSame($left[0], $left[1]);
    }

    private function needs(PartsSite $s): void
    {
        $token = $s->opened($s->client())->token();
        foreach (['session-parts', 'digest', 'indirect'] as $name) {
            $client = $s->client();
            $ent = $s->opened($client);
            unset($client->_binary->plugins[$name]);
            if (!in_array($name, ['session-parts', ...$s->kind()['plugins']], true)) {
                $this->assertSends($s, $ent, PartsFar::tape(), $s->flow());
                continue;
            }
            $others = [$ent->token(...), fn () => $s->fresh($client)->resume($token)];
            foreach ([fn () => $ent->send(PartsFar::tape()), ...('session-parts' === $name ? $others : [])] as $call) {
                $this->assertRefuses($s, $call, 'binary_feature_inactive', $name);
            }
        }
    }

    private function needsFirst(PartsSite $s): void
    {
        $client = $s->client();
        $ent = $s->opened($client);
        $ent->data_set(array_diff_key($ent->data_get(), ['limits' => true]));
        $digest = $client->_binary->plugins['digest'];
        unset($client->_binary->plugins['digest']);
        $this->assertRefuses($s, fn () => $ent->send(PartsFar::tape()), 'binary_feature_inactive', 'digest');
        $client->_binary->plugins['digest'] = $digest;
        $this->assertSends($s, $ent, PartsFar::tape(), ['load', ...$s->flow()]);
    }

    // PHP runs one thing at a time, so what reports an upload's progress is what begins the next.
    private function nested(PartsSite $s): void
    {
        $client = $s->client();
        $ents = [$s->opened($client), $s->opened($client), $s->opened($client)];
        $send = function (int $n) use (&$send, $ents): void {
            $next = $n + 1;
            $progress = function (array $at) use (&$send, &$next, $ents): void {
                if (self::PART === $at['count'] && isset($ents[$next])) {
                    [$begun, $next] = [$next, PHP_INT_MAX];
                    $send($begun);
                }
            };
            $ents[$n]->send(PartsFar::tape(), null, ['progress' => $progress]);
        };
        $send(0);
        foreach ($ents as $n => $ent) {
            $token = $ent->token();
            $this->assertSame([self::SIZE, self::digest(PartsFar::tape())], [$token['offset'], $token['sha256']]);
            $this->assertSame(bin2hex(PartsFar::tape()), bin2hex($s->last($n)['file']));
        }
    }

    private function mocked(PartsSite $s): void
    {
        $client = $s->offline(['p1', 'p2']);
        $ents = [$s->opened($client, $s->naming('p1')), $s->opened($client, $s->naming('p2'))];
        $file = PartsFar::tape();
        $other = function () use ($client, $ents, $file): string {
            $ents[1]->send(self::stream($client, strrev($file)));
            return substr($file, 1200);
        };
        $ents[0]->send($client->binary()->stream(self::let(substr($file, 0, 1200), $other), ['size' => self::SIZE]));
        $this->assertInSlot($s, $client, $ents[0]);
        $this->assertInSlot($s, $client, $ents[1], 'p2', strrev($file));
    }

    private function mockedByHand(PartsSite $s): void
    {
        $client = $s->offline(['p1']);
        $ent = $s->opened($client, $s->naming('p1'));
        foreach ([$s->facts()['part'], $s->facts()['complete'] ?? []] as $op) {
            if ('create' === ($op['op'] ?? null)) {
                $other = $s->fresh($client, $op['entity'] ?? null);
                $this->assertSame($other, $other->create($s->byHand($op, $ent->data_get())));
            }
        }
        $this->assertSame([], PartsSite::mock($client)->slots());
        $ent->send(PartsFar::tape());
        $this->assertInSlot($s, $client, $ent);
    }

    private function mockedGivenUp(PartsSite $s): void
    {
        $client = $s->offline(['p1']);
        $abort = $s->facts()['abort'];
        $ent = $s->opened($client, $s->naming('p1'));
        self::meeting($client, 2, function () use ($s, $client, $ent, $abort): void {
            $other = $s->fresh($client);
            $other->data_set($ent->data_get());
            $other->{$abort['op']}(isset($abort['action']) ? ['$action' => $abort['action']] : []);
        });
        self::refused(fn () => $ent->send(PartsFar::tape()), 'binary_session_expired');
        $this->assertSame([], PartsSite::mock($client)->slots());
    }

    private function mockedLost(PartsSite $s): void
    {
        $client = $s->offline(['p1']);
        $ent = $s->opened($client, $s->naming('p1'));
        $far = $client->_binary->plugins['session-parts']['far'];
        $uploads = new \ReflectionProperty($far, 'uploads');
        $met = self::meeting($client, 3, fn () => $uploads->setValue($far, array_map(
            fn (array|bool $parts): array|bool => is_array($parts) ? array_diff_key($parts, [1 => true]) : $parts,
            $uploads->getValue($far))));
        $ent->send(PartsFar::tape());
        $this->assertCount(4, $met);
        $this->assertInSlot($s, $client, $ent);
    }

    private function mockedApart(PartsSite $s): void
    {
        $client = $s->offline(['p1'], self::ONCE);
        $ent = $s->opened($client, $s->naming('p1'));
        self::meeting($client, 2, fn (): array => [null, new \RuntimeException('the connection was lost')]);
        self::refused(fn () => $ent->send(PartsFar::tape()));
        $s->openOthers($client, (string)$ent->data_get()[$s->key()[1]]);
        $ent->send(PartsFar::tape());
        $this->assertInSlot($s, $client, $ent);
    }
}
