<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: the shared cases of a file that goes by a link
//
// A link is one that an answer hands out, and the file goes by it alone, or in an upload
// session at it: calls on a slot's handle.

require_once __DIR__ . '/CorpusSupport.php';

use PHPUnit\Framework\Attributes\DataProvider;
use ProjectNameBinaryLinkRequest;
use ProjectNameTestRunner;

// A case runs on a slot of this SDK, with what the model is to say of its links.
class LinkWorld extends World
{
    public ?object $handle = null;
    // How many links the API gave, and the URL of the last.
    public int $links = 0;
    public string $url = '';

    public function __construct(array $kase, public array $ref, public array $facts)
    {
        parent::__construct($kase);
    }
}

class LinkCorpusTest extends CorpusSupport
{
    private const SESSION_PLUGIN = ['graph' => 'session-graph', 'google' => 'session-google',
        'ietf' => 'session-rufh', 'tus' => 'session-tus'];
    private const WRITES = ['create', 'update', 'patch'];

    private static ?array $slots = null;

    // What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
    // `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
    // hands its link out, and `#ENDOP` for that of the one that completes a write.
    private static function wordsOf(array $ref, array $origin): array
    {
        $words = [];
        foreach ($origin as $name => $url) {
            $words[strtoupper($name)] = $url;
            $words[strtoupper($name) . 'HOST'] = parse_url($url, PHP_URL_HOST);
        }
        $key = fn (?string $op, ?string $name): string => "{$ref['entity']}.{$op}" .
            ('' === (string)$name ? '' : ":{$name}");
        $writes = in_array($ref['op'], self::WRITES, true) ? $ref['op'] : 'update';
        return $words + [
            'SLOTOP' => $key('read' === $ref['way'] ? 'load' : $writes, $ref['slot']),
            'LINKOP' => $key($ref['op'], self::actionOf($ref['point'])),
            'ENDOP' => $key($ref['complete']['op'] ?? null, $ref['complete']['action'] ?? null),
        ];
    }

    // The point that a request calls: of the link, of a completion, or of the slot's own operation.
    private static function pointOf(array $ref, string $which): array
    {
        if ('link' === $which) {
            return $ref['point'];
        }
        [$op, $name] = 'complete' === $which ? [$ref['complete']['op'], $ref['complete']['action'] ?? ''] :
            [self::directOps($ref)[0], $ref['slot']];
        return self::opPoints($ref['entity'], $op, $name)[0];
    }

    // What the API answers with a record: the case's own, and in it each part of a
    // link where the model says that it stands, as the operation's answer holds it.
    protected function reply(World $world, array $one, Got $got): array
    {
        ['req' => $req, 'res' => $res] = $one;
        $link = $res['link'] ?? null;
        if (null === $link && !isset($res['record'])) {
            return $res;
        }
        $point = self::pointOf($world->ref, $req['op'] ?? 'link');
        $record = array_replace(self::params($point), ['id' => 'p1'], $res['record'] ?? []);
        $headers = [];
        if (null !== $link) {
            $world->links += 1;
            $far = $world->kase['origin']['far'] . '/files/take?sig=' . self::signature($world->links);
            $parts = $link + ['url' => $far];
            $world->url = (string)ProjectNameBinaryLinkRequest::parsed((string)$parts['url'], $got->url);
            $put = function (mixed $path, mixed $value) use (&$record, &$headers): void {
                if (!is_string($path) || null === $value) {
                    return;
                }
                if (str_starts_with($path, 'header:')) {
                    $headers[substr($path, 7)] = $value;
                } else {
                    ProjectNameTestRunner::place($record, $path, $value);
                }
            };
            $fact = $world->facts[0];
            foreach ($parts as $name => $value) {
                $put('complete' === $name ? null : $fact[$name] ?? null, $value);
            }
            foreach ($fact['complete']['fields'] ?? [] as $path) {
                $put($path, $link['part'] ?? null);
            }
        }
        $listed = 'list' === $world->ref['op'] && $point === $world->ref['point'];
        return ['status' => $res['status'] ?? null] + self::recorded($point, $listed ? [$record] : $record, $headers);
    }

    protected function check(World $world, array $want, Got $got): bool
    {
        $api = $world->kase['origin']['api'];
        $far = 'api' !== $want['to'];
        if (!$far && !isset($want['url']) && 'file' !== ($want['op'] ?? null)) {
            $point = self::pointOf($world->ref, $want['op'] ?? 'link');
            $parts = $point['parts'] ?? [];
            $path = explode('/', substr(explode('?', $got->url)[0], strlen($api) + 1));
            $fixed = array_filter($parts, fn (string $part): bool => !str_starts_with($part, '{'));
            $whats = self::differs($got->method, $want['method'] ?? $point['method'], 'its method');
            if (!str_starts_with($got->url, "{$api}/") || count($path) !== count($parts) ||
                $fixed !== array_intersect_key($path, $fixed)) {
                $whats[] = "it goes to {$got->url}, not to " . implode('/', $parts);
            }
        } else {
            $whats = self::differs($got, ['url' => $want['url'] ?? $world->url] +
                (isset($want['method']) ? ['method' => $want['method']] : []), 'it');
        }
        $bare = $want['bare'] ?? $far;
        $body = $want['body'] ?? ($bare ? '' : '#ANY');
        if ('#ANY' !== $body && $got->body !== self::bytesOf($world->kase, $body)) {
            $whats[] = 'its body of ' . strlen($got->body) . ' byte(s) is not ' . self::jsonText($body);
        }
        self::note($world, 'wire', $whats);
        return $bare;
    }

    // In test mode a mock holds a record of the slot's entity, and a file in the slot.
    protected function mocked(World $world, array $options): array
    {
        ['file' => $file, 'record' => $record] = $options + ['file' => null, 'record' => []];
        unset($options['file'], $options['record']);
        $ref = $world->ref;
        $at = fn (array $one): array => [$ref['entity'] => ['p1' => $one]];
        return array_replace($options, ['entity' => $at(array_replace(self::params($ref['point']), $record)),
            'binary' => null === $file ? [] : $at(['' === $ref['slot'] ? '$body' : $ref['slot'] =>
                ['type' => $file['type'] ?? null, 'data' => self::bytesOf($world->kase, $file['body'] ?? null)]])]);
    }

    // The entity is one that names its record: that of a token, where there is one.
    protected function begin(World $world): void
    {
        $world->handle = null;
        $world->ent = self::stating($world->client, $world->ref, $world->facts)->{$world->ref['accessor']}();
        if (null !== $world->token) {
            $world->ent->match_set($world->token['match']);
        } elseif ('record' !== $world->ref['kind']) {
            $world->ent->data_set(self::matchOf($world->ref));
            $world->ent->match_set(self::matchOf($world->ref));
        }
    }

    // The handle that a step calls: a link of the caller's own, by default the last, or the
    // slot by its link alone, but where the case is about one that an operation writes as well.
    private static function handleOf(LinkWorld $world, array $step): object
    {
        if (isset($step['own'])) {
            $own = $step['own'] + ['url' => $world->url];
            $world->url = (string)$own['url'];
            return $world->client->binary()->link($own['url'], array_diff_key($own, ['url' => 1]));
        }
        $ref = $world->ref;
        ['session' => $session, 'direct' => $direct] = $world->kase['slot'] + ['session' => null, 'direct' => null];
        $link = ['op' => $ref['op'], 'action' => self::actionOf($ref['point']) ?? ''] +
            (null === $session ? [] : ['session' => [$session]]);
        $definition = ['action' => $ref['slot'],
            'link' => array_fill_keys(array_column($world->facts, 'dir'), $link)] +
            (null === $direct ? [] : [$ref['way'] => self::directOps($ref)[0], 'max' => $direct]);
        $made = '' === $ref['slot'] ? $world->ent->binary() : $world->ent->binary($ref['slot']);
        return new (get_class($made))($world->ent, [$ref['slot'] => $definition], $ref['slot']);
    }

    protected function call(World $world, array $step, array $ctrl): mixed
    {
        $ref = $world->ref;
        $opts = $step['opts'] ?? null;
        $source = $step['source'] ?? null;
        // The last token, or else the last link's URL.
        $held = array_replace(['url' => $world->url], $world->token ?? []);
        $token = array_key_exists('token', $step) ? self::changed($held, $step['token']) : $held;
        switch ($step['do']) {
            case 'abort':
                return $world->client->binary()->abort($token, $ctrl);
            case 'call':
                $made = $world->ent->{$ref['op']}(self::callArgs($ref['point']), $ctrl);
                $world->ent = is_array($made) ? $made[0] : $made;
                return null;
            case 'link':
                $world->handle = self::handleOf($world, $step);
                $link = $world->handle->link($ref['way'], $opts, $ctrl);
                $world->url = $link['url'] ?? $world->url;
                return $link;
            case 'put':
                $world->handle = self::handleOf($world, $step);
                $given = self::bytesOf($world->kase, is_string($source) ? $source : $source ?? []);
                if (isset($source['type'])) {
                    $given = $world->client->binary()->bytes($given, ['type' => $source['type']]);
                }
                return $world->handle->put($given,
                    array_key_exists('token', $step) ? array_replace($opts ?? [], ['resume' => $token]) : $opts, $ctrl);
            default:
                $world->handle = self::handleOf($world, $step);
                return $world->handle->bytes($opts, $ctrl);
        }
    }

    protected function token(World $world): ?array
    {
        return $world->handle?->token();
    }

    protected function outcome(World $world, array $out, mixed $got, ?array $token): array
    {
        $wrong = [
            ...self::differs($got, self::stated($out, 'link'), 'the link'),
            ...self::differs($token, self::stated($out, 'token'), 'the token'),
            ...self::differs($world->handle?->info(), self::stated($out, 'info'), 'info'),
            ...self::differs($world->ent->data_get(), self::stated($out, 'record'), 'the record'),
        ];
        if (array_key_exists('bytes', $out) && self::bytesOf($world->kase, $out['bytes']) !== (string)$got) {
            $wrong[] = 'the ' . strlen((string)$got) . ' byte(s) read are not ' . self::jsonText($out['bytes']);
        }
        return $wrong;
    }

    // The slot that a case runs on: the first of its kind, by default of one whose link can
    // be asked for again, which no operation moves the bytes of. `apart` says whether its
    // own operation has another key than the one that hands out its link.
    private static function slotOf(array $want): ?array
    {
        // A link's form takes the encoder that only an SDK with such a body has.
        $forms = is_callable(self::probe()->get_utility()->codec['multipart'] ?? null);
        foreach (self::$slots ??= self::linkSlots(array_keys(self::SESSION_PLUGIN)) as $ref) {
            $words = self::wordsOf($ref, []);
            if ($want['way'] === $ref['way'] &&
                (isset($want['kind']) ? $want['kind'] === $ref['kind'] : 'record' !== $ref['kind']) &&
                in_array($want['method'] ?? null, [null, $ref['point']['method']], true) &&
                isset($want['direct']) === ([] !== self::directOps($ref)) &&
                (true !== ($want['complete'] ?? null) || null !== $ref['complete']) &&
                (true !== ($want['form'] ?? null) || $forms) &&
                in_array($want['apart'] ?? null, [null, $words['SLOTOP'] !== $words['LINKOP']], true)) {
                return $ref;
            }
        }
        return null;
    }

    private static function missing(array $kase): ?string
    {
        $session = self::SESSION_PLUGIN[$kase['slot']['session'] ?? ''] ?? 'indirect';
        $slot = null === self::slotOf($kase['slot']) ? 'a slot like ' . self::jsonText($kase['slot']) : null;
        return self::lacksOf($kase, ['indirect', $session]) ?? $slot ??
            (self::isLate($kase) ? 'a supplied transport that a limit can interrupt' : null);
    }

    // Whether a limit of the transport is to end a request that is answered too late. Nothing
    // outside can interrupt one that the caller supplies, and the deadline of `timeout`, a
    // feature, is looked at once the answer is there.
    private static function isLate(array $kase): bool
    {
        foreach ($kase['steps'] as $step) {
            $delays = array_column(array_column($step['wire'] ?? [], 'res'), 'delay');
            if ([] !== $delays && isset($step['out']['err']) &&
                !in_array('timeout', array_column($kase['feature'] ?? [], 'name'), true)) {
                return true;
            }
        }
        return false;
    }

    private function runCase(array $raw): array
    {
        $origin = array_replace(self::ORIGIN, $raw['origin'] ?? []);
        $ref = self::slotOf($raw['slot']);
        $words = self::wordsOf($ref, $origin);
        $wordOf = fn (string $word): ?string => $words[$word] ?? null;
        $kase = ['origin' => $origin] + self::filledIn($raw, (int)ceil(microtime(true)), $wordOf);
        $given = $kase['fact'] ?? [];
        $facts = array_map(fn (array $fact): array => array_replace(['url' => 'link.href', 'slot' => $ref['slot'],
            'dir' => $ref['way'], 'session' => $kase['slot']['session'] ?? null,
            'complete' => true === ($kase['slot']['complete'] ?? null) ? $ref['complete'] : null], $fact),
            [] !== $given && array_is_list($given) ? $given : [$given]);
        return $this->runSteps(new LinkWorld($kase, $ref, $facts));
    }

    public static function sections(): array
    {
        return ['link' => ['link'], 'session' => ['session']];
    }

    /** @dataProvider sections */
    #[DataProvider('sections')]
    public function test_link_corpus(string $name): void
    {
        $this->runSection($name, fn (array $kase): ?string => self::missing($kase),
            fn (array $kase): array => $this->runCase($kase));
    }
}
