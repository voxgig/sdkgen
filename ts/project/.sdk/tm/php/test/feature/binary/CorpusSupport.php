<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: what the runners of the binary feature's shared cases share
//
// The transport of a case, its client, its steps, and the loop over a section.

require_once __DIR__ . '/BinarySupport.php';
require_once __DIR__ . '/CorpusCase.php';

use PHPUnit\Framework\TestCase;
use ProjectNameBaseFeature;
use ProjectNameBodyReader;
use ProjectNameContext;
use ProjectNameError;
use ProjectNameSDK;
use ProjectNameSchema;
use ProjectNameTestRunner;

// A request that the client sent.
class Got
{
    public function __construct(public string $url, public string $method, public array $headers, public string $body)
    {
    }
}

class World
{
    public ?ProjectNameSDK $client = null;
    public ?object $ent = null;
    public ?array $token = null;
    // What of the client's own the API was sent first, as it is then to be each time.
    public ?string $own = null;
    // A client of this case holds no credential.
    public bool $open = false;
    // What a step has yet to send, and the number of the step and of its request.
    public array $wire = [];
    public array $at = [0, 0];
    public array $lines = [];
    public array $found = [];
    // The context of each operation that a step ran: a caller's own explain record is a copy.
    public array $ran = [];

    public function __construct(public array $kase)
    {
    }
}

// A runner of one kind of case, which says for itself what is abstract here.
abstract class CorpusSupport extends TestCase
{
    use BinarySupport;
    use CorpusCase;

    protected const ORIGIN = ['api' => 'https://api.example.test', 'far' => 'https://files.example.test',
        'other' => 'https://other.example.test'];
    private const TRANSPORT_HEADERS = ['accept', 'accept-encoding', 'connection', 'content-length', 'host',
        'user-agent'];
    private const COOKIE = 'sid-w5Nc8Jd2';

    // The entity that a new client's calls are made on, and what a mock holds in test mode.
    abstract protected function begin(World $world): void;
    abstract protected function mocked(World $world, array $options): array;
    // Makes a step's call. The token that this leaves, and how its outcome differs.
    abstract protected function call(World $world, array $step, array $ctrl): mixed;
    abstract protected function token(World $world): ?array;
    abstract protected function outcome(World $world, array $out, mixed $got, ?array $token): array;
    // Holds a request against the one expected, and says whether it leaves the API's origin.
    abstract protected function check(World $world, array $want, Got $got): bool;
    abstract protected function reply(World $world, array $one, Got $got): array;

    // The client's own secrets.
    private static function own(): array
    {
        return [self::SECRETS[0], self::SECRETS[1], self::basic(), self::COOKIE];
    }

    protected static function note(World $world, string $kind, array $whats): void
    {
        foreach ($whats as $what) {
            $world->found[] = "{$kind}: step {$world->at[0]} request {$world->at[1]}: {$what}";
        }
    }

    // Holds what a request carries against the case. A bare one has nothing of the client's,
    // and no header that neither the case names nor a transport adds.
    private static function checkCarried(World $world, array $want, Got $got, bool $bare): void
    {
        $length = (string)strlen($got->body);
        $all = implode("\n", [$got->url, self::jsonText($got->headers), $got->body]);
        self::note($world, 'wire', [
            ...self::differs($got->headers, self::stated($want, 'headers'), 'its header'),
            ...self::differs($got->headers['content-length'] ?? $length, $length, 'its length'),
            ...self::misses($all, $want, 'it'),
        ]);
        if (!$bare) {
            $own = implode(',', array_filter([self::CANARY, ...self::own()],
                fn (string $secret): bool => str_contains($all, $secret)));
            $world->own ??= $own;
            self::note($world, 'wire', [
                ...self::differs($got->headers, ['x-canary' => self::CANARY], 'its header'),
                ...self::differs($own, $world->own, 'what it has of the client'),
            ]);
            return;
        }
        $named = [...self::TRANSPORT_HEADERS, ...array_keys($want['headers'] ?? [])];
        self::note($world, 'bare', [
            ...array_map(fn ($name) => "it has a header that no one stated: {$name}",
                array_values(array_diff(array_keys($got->headers), $named))),
            ...self::misses($all, ['lacks' => [...self::own(), self::CANARY]], 'it'),
        ]);
    }

    // A fault of the runner's own, which an SDK would take for a lost request.
    private static function sure(World $world, callable $run): mixed
    {
        try {
            return $run();
        } catch (\Throwable $err) {
            self::note($world, 'wire', ['the runner failed: ' . $err]);
            throw $err;
        }
    }

    // The transport of a case: holds each request against the next one expected, and answers it.
    private function answer(World $world, string $url, array $def): array
    {
        $world->at[1] += 1;
        ['req' => $want, 'res' => $res] = (array_shift($world->wire) ?? []) + ['req' => null, 'res' => []];
        $headers = array_map('strval', array_change_key_case($def['headers'] ?? []));
        $body = $def['body'] ?? '';
        $got = new Got($url, strtoupper($def['method'] ?? 'GET'), $headers,
            $body instanceof ProjectNameBodyReader ? $body->readAll() : $body);
        if ('bare' === ($world->kase['control'] ?? null)) {
            $got->headers['x-added'] = self::CANARY;
        }
        if (null === $want) {
            self::note($world, 'wire', ["it is one more than the case has: {$got->method} {$got->url}"]);
            return [null, new \RuntimeException('the case answers no such request')];
        }
        self::sure($world, fn () => self::checkCarried($world, $want, $got, $this->check($world, $want, $got)));
        usleep(1000 * ($res['delay'] ?? 0));
        if (true === ($res['lost'] ?? null)) {
            return [null, new \RuntimeException('the connection was lost')];
        }
        $said = self::sure($world, fn () => $this->reply($world, ['req' => $want, 'res' => $res], $got));
        $text = self::bytesOf($world->kase, $said['body'] ?? null);
        $leg = true === ($def['transfer']['leg'] ?? null);
        $json = json_decode($text, true);
        $held = $leg ? ['stream' => [$text]] : ['body' => $text, 'json' => fn () => $json,
            'unreadable' => '' !== $text && JSON_ERROR_NONE !== json_last_error()];
        return [['status' => $said['status'] ?? 200, 'statusText' => '', 'url' => $url,
            'headers' => $said['headers'] ?? []] + $held, null];
    }

    private function openClient(World $world, array $how): void
    {
        $kase = $world->kase;
        $feature = array_map(fn (array $one): array => 'test' === $one['name'] ? $this->mocked($world, $one) : $one,
            $how['feature'] ?? $kase['feature'] ?? []);
        if (self::featured('log')) {
            $feature[] = ['name' => 'log', 'active' => true, 'logger' => function (string $line) use ($world): void {
                $world->lines[] = $line;
            }];
        }
        // What the project starts for every client would add to the requests of a case.
        foreach (array_diff(array_keys(self::config()['feature'] ?? []), array_column($feature, 'name')) as $name) {
            if (ProjectNameTestRunner::turnedOn([], $name)) {
                $feature[] = ['name' => $name, 'active' => false];
            }
        }
        $headers = ['headers' => ['x-canary' => self::CANARY, 'cookie' => 'sid=' . self::COOKIE]];
        $world->client = new ProjectNameSDK(ProjectNameTestRunner::filled(ProjectNameTestRunner::translated(
            array_replace(['base' => $kase['origin']['api'], 'path' => ['prefix' => '', 'suffix' => ''],
                'system' => ['fetch' => fn (string $url, array $def): array => $this->answer($world, $url, $def)]],
                $world->open ? $headers : self::credentialed($headers), $how['options'] ?? $kase['options'] ?? [],
                ['feature' => $feature]))));
        ($world->client->get_utility()->feature_add)($world->client->get_root_ctx(), self::watching($world));
        $this->begin($world);
    }

    private static function watching(World $world): ProjectNameBaseFeature
    {
        return new class($world) extends ProjectNameBaseFeature {
            public function __construct(private World $world)
            {
                parent::__construct();
                $this->name = 'watching';
            }

            public function PrePoint(ProjectNameContext $ctx): void
            {
                $this->world->ran[] = $ctx;
            }
        };
    }

    private function runStep(World $world, array $step): void
    {
        $world->at = [$world->at[0] + 1, 0];
        $world->wire = $step['wire'] ?? [];
        $world->ran = [];
        if (null === $world->client || isset($step['client'])) {
            $this->openClient($world, is_array($step['client'] ?? null) ? $step['client'] : []);
        }
        $began = microtime(true);
        $got = $err = null;
        try {
            $got = $this->call($world, $step, ($step['ctrl'] ?? []) + ['explain' => ['on' => true]]);
        } catch (\Throwable $raised) {
            $err = $raised;
        }
        $took = (int)round(1000 * (microtime(true) - $began));
        $out = $step['out'] ?? [];
        $want = $out['err'] ?? null;
        $code = $err->sdk_code ?? null;
        // A message names a method as php calls it, and a case as ts does.
        $message = strtr((string)$err?->getMessage(), ['$client->binary()->' => 'client.binary.']);
        $kept = array_map(fn (string $name) => $world->client->{'_' . $name} ?? null,
            array_combine($names = array_keys($out['kept'] ?? []), $names));
        $token = $this->token($world);
        $world->token = $token ?? $world->token;
        if ([] !== $world->wire) {
            self::note($world, 'wire', [count($world->wire) . ' more were to follow']);
        }
        self::note($world, 'out', [
            ...($took < ($out['took'] ?? 0) ? ["it took no more than {$took} ms"] : []),
            ...(null !== $want && null === $err ? ['the call was to fail'] : []),
            ...(null === $want && null !== $err ? ["the call failed: {$code} {$message}"] : []),
            ...self::differs(['code' => $code, 'status' => $err->status ?? null],
                array_intersect_key($want ?? [], ['code' => 1, 'status' => 1]), 'the error'),
            ...self::misses($message, $want ?? [], "the message {$message}"),
            ...self::differs($kept, $out['kept'] ?? [], 'what it keeps'),
            ...$this->outcome($world, $out, $got, $token),
        ]);

        // A token's own URL is all that shows a link, by what each signature begins with.
        $lacks = [...self::own(), self::signature(''), ...($world->kase['secret'] ?? [])];
        foreach (['error' => null === $err ? '' : self::quoted($err),
            'explain' => self::jsonText(array_map(fn (ProjectNameContext $ctx) => $ctx->ctrl->explain, $world->ran)),
            'log' => implode("\n", $world->lines), 'token' => self::jsonText(['url' => ''] + ($token ?? [])),
            'feature' => self::keptBy($world->client)] as $name => $text) {
            self::note($world, 'secret', self::misses($text, ['lacks' => $lacks], "its {$name}"));
        }
    }

    // Runs the steps of a case. What is wrong with it: a control must have a finding of
    // its own, and no other case has any.
    protected function runSteps(World $world): array
    {
        foreach ($world->kase['steps'] as $step) {
            $this->runStep($world, $step);
        }
        $control = $world->kase['control'] ?? null;
        $other = array_values(array_filter($world->found, fn ($what) => !str_starts_with($what, "{$control}: ")));
        return null === $control || count($other) < count($world->found) ? $other :
            ['the check that it is a control of found nothing'];
    }

    // The first plugin, feature or option of a case that this SDK does not have.
    protected static function lacksOf(array $kase, array $plugins): ?string
    {
        $clients = [$kase, ...array_filter(array_column($kase['steps'], 'client'), 'is_array')];
        $features = array_column(array_merge(...array_map(fn ($how) => $how['feature'] ?? [], $clients)), 'name');
        $ids = array_keys(array_merge(...array_map(fn ($how) => $how['options'] ?? [], $clients)));
        return [
            ...array_filter([...$plugins, ...($kase['plugin'] ?? [])], fn ($name) => !self::has($name)),
            ...array_filter($features, fn ($name) => !self::featured($name)),
            ...array_filter($ids, fn ($id) => null !== (ProjectNameSchema::option()[$id]['retired'] ?? null)),
        ][0] ?? null;
    }

    // Runs each case of a section that this SDK can drive, and says how many that were.
    protected function runSection(string $name, callable $missing, callable $runCase): void
    {
        $section = 'feature.binary.' . $name;
        $file = __DIR__ . '/../../../SDKREL/.sdk/test/test.json';
        $corpus = is_file($file) ? json_decode((string)file_get_contents($file), true) : [];
        $held = $corpus['feature']['binary'][$name] ?? null;
        if (null === $held) {
            $this->markTestSkipped("{$section}: no such section in this project's corpus");
        }
        $cases = $held['set'] ?? [];
        $this->assertNotEmpty($cases, "corpus section {$section} holds ZERO cases");
        $failed = [];
        $ran = 0;
        foreach ($cases as $kase) {
            $lacking = $missing($kase);
            if (null !== $lacking) {
                self::say("skip \"{$kase['name']}\": needs {$lacking}, which this SDK does not have");
                continue;
            }
            $ran++;
            try {
                $found = $runCase($kase);
            } catch (\Throwable $err) {
                $found = ['threw: ' . get_class($err) . ' ' . $err->getMessage() . "\n" . $err->getTraceAsString()];
            }
            array_push($failed, ...array_map(fn ($what) => "{$kase['name']}: {$what}", $found));
        }
        self::say("{$section}: ran {$ran} of " . count($cases) . ' case(s)');
        $this->assertSame([], $failed, "{$section}: " . count($failed) . " finding(s)\n" . implode("\n", $failed));
        if (0 === $ran) {
            $this->markTestSkipped("{$section}: inert (this SDK can drive none of its cases)");
        }
    }
}
