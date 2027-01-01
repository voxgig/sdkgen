<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: the shared cases of a file that an entity sends in numbered parts
//
// Each case runs on every upload of this SDK that it is for, with what it states in place
// of the model's facts.

require_once __DIR__ . '/PartsApi.php';

use PHPUnit\Framework\Attributes\DataProvider;

class PartsCorpusTest extends CorpusSupport
{
    use PartsUploads;
    use PartsApi;

    // What the words of a case stand for, beside a signature.
    private static function wordOf(string $entity, string $word, int $n): ?string
    {
        $facts = self::factsOf($entity);
        $part = $facts['part'];
        $key = fn (array $op): string => ($op['entity'] ?? $entity) . '.' . $op['op'] .
            ('' === ($op['action'] ?? '') ? '' : ':' . $op['action']);
        return match ($word) {
            'API' => self::ORIGIN['api'],
            'FAR' => self::ORIGIN['far'],
            'NO' => (string)(($part['first'] ?? 1) + $n),
            'MADE' => $facts['complete']['entity'] ?? $entity,
            'PARTOP' => $key($part),
            'WRITEOP' => $key(('load' === $part['op'] ? ['op' => 'update'] : []) + $part),
            'ENDOP' => $key($facts['complete'] ?? ['op' => 'create']),
            'OPENOP' => $key(['op' => 'create']),
            'LOADOP' => $key(['op' => 'load']),
            'GIVEUP' => $facts['abort']['op'] ?? null,
            'GIVEACT' => $facts['abort']['action'] ?? '',
            'KEY' => self::keyOf($entity)[0],
            'FIELD' => self::keyOf($entity)[1],
            default => null,
        };
    }

    // A new client's entity stands for the upload that there is.
    protected function begin(World $world): void
    {
        $world->ent = self::modelled($world->client)->{self::accessors()[$world->entity]}();
        if (null !== $world->record) {
            $world->ent->data_set(array_replace($world->opening, $world->record));
        }
    }

    // In test mode a mock holds records of each entity that an upload's file can go to.
    protected function mocked(World $world, array $options): array
    {
        $facts = self::factsOf($world->entity);
        $others = array_filter([$facts['complete']['entity'] ?? null, $facts['slot']['entity'] ?? null]);
        $held = true === ($options['empty'] ?? null) ? [] : array_fill_keys($others, ['p1' => [], 'p2' => []]);
        unset($options['empty']);
        return ['entity' => $held] + $options;
    }

    // A link is asked for each part before its bytes go, and nothing completes an upload
    // that its last part ends.
    private static function rewired(array $facts, array $wire): array
    {
        $linked = 'link' === $facts['part']['bytes']['kind'];
        $out = [];
        foreach ($wire as $one) {
            ['req' => $req, 'res' => $res] = $one + ['res' => []];
            $leg = ['req' => ['op' => 'leg', 'part' => $req['part'] ?? null, 'headers' => ['content-type' => '#ANY']],
                'res' => $res];
            if ('leg' === $req['op']) {
                $out[] = $leg;
            } elseif ($linked && 'part' === $req['op']) {
                array_push($out, ['req' => ['op' => 'ask'] + $req], $leg);
            } elseif (!$linked && 'ask' === $req['op']) {
                $out[] = ['req' => ['op' => 'part'] + $req, 'res' => $res];
            } elseif ('complete' !== $req['op'] || isset($facts['complete'])) {
                $out[] = $one;
            }
        }
        return $out;
    }

    protected function call(World $world, array $step, array $ctrl): mixed
    {
        $facts = self::factsOf($world->entity);
        [$name, $field] = self::keyOf($world->entity);
        $give = $step['give'] ?? [];
        $match = $step['match'] ?? [];
        $world->before = null;
        if ('open' === $step['do']) {
            $world->record = null;
            $world->ent->create(self::changed($world->opening, $give), $ctrl);
            $world->record ??= $world->ent->data_get();
            $world->records[(string)$world->record[$field]] = $world->record;
            return null;
        }
        // A step can name another upload, by what it loads or by its match.
        $key = $match[$name] ?? $give[$name] ?? null;
        if (null !== $key) {
            $world->record = array_replace($world->records[(string)$key] ?? [], [$field => $key]);
        }
        if ('load' === $step['do']) {
            $world->ent->load(array_replace(self::named($world->opening, self::argumentsFor($world->entity, 'load')),
                [$name => $world->record[$field]], $give), $ctrl);
            return null;
        }
        if ('give up' === $step['do']) {
            $abort = $facts['abort'];
            return $world->ent->{$abort['op']}(self::named($world->opening, $abort['args'] ?? []) +
                (isset($abort['action']) ? ['$action' => $abort['action']] : []), $ctrl);
        }
        if ('abort' === $step['do']) {
            return $world->client->binary()->abort($world->token, $ctrl);
        }
        return $this->send($world, $step, $ctrl, $match);
    }

    private function send(PartsWorld $world, array $step, array $ctrl, array $match): object
    {
        if (isset($step['token'])) {
            $world->ent = $world->client->{self::accessors()[$world->entity]}()
                ->resume(self::changed($world->token, $step['token']));
        }
        if ([] !== $match) {
            $world->ent->match_set(array_replace($world->opening, $world->ent->match_get(), $match));
        }
        if (isset($step['data'])) {
            $world->ent->data_set(self::changed($world->ent->data_get(), $step['data']));
        }
        $world->kase['file']['parts'] = $step['parts'] ?? $world->kase['file']['parts'];
        $world->wire = self::rewired(self::factsOf($world->entity), $world->wire);
        $before = $world->ent->data_get();
        $cut = $step['source'] ?? [];
        $called = array_intersect_key($cut, ['name' => 1, 'type' => 1]);
        $source = self::bytesOf($world->kase, array_diff_key($cut, $called) +
            ['size' => $world->kase['file']['size']]);
        $answer = $world->ent->send(isset($called['name']) ? $world->client->binary()->bytes($source, $called) :
            $source, $step['opts'] ?? null, $ctrl);
        $world->before = $before;
        return $answer;
    }

    protected function token(World $world): ?array
    {
        return $world->ent->token();
    }

    // What send() leaves: the token, the entity that it answers, and in test mode the file.
    protected function outcome(World $world, array $out, mixed $got, ?array $token): array
    {
        $facts = self::factsOf($world->entity);
        $file = $world->kase['file'];
        $wrong = self::differs($token, self::stated($out, 'token'), 'the token');
        $holds = function (string $what, mixed $value, mixed $want) use (&$wrong): void {
            if (!self::same($value, $want)) {
                $wrong[] = "{$what} is " . self::jsonText($value) . ', not ' . self::jsonText($want);
            }
        };
        if (isset($out['token']['offset']) && [] !== $world->entries) {
            $went = array_filter(array_keys($file['parts']), fn (int $n): bool =>
                self::valuesOf($world, $n)['offset'] < $token['offset'] || 0 === $file['size']);
            $holds('what the token lists', $token['parts'] ?? null, !isset($facts['complete']['list']) ||
                [] === $went ? null : array_slice($world->entries, 0, count($went)));
        }
        if (null !== $world->before) {
            self::answered($world, $out, $got, $holds);
        }
        if (array_key_exists('slot', $out)) {
            $slot = $facts['slot'] ?? [];
            $of = $slot['entity'] ?? $world->entity;
            $want = $out['slot'] ?? [];
            $id = $want['id'] ?? ($of === $world->entity ? $world->ent->data_get()[self::keyOf($of)[1]] : 'p1');
            $mock = array_column($world->client->features, null, 'name')['test'];
            $held = $mock->slots()[$of][$id][$slot['action'] ?? ''] ?? null;
            $holds('the file in the slot', null !== $held, null !== $out['slot']);
            array_push($wrong, ...self::differs($held, array_diff_key($want, ['id' => 1]), 'the file in the slot'));
        }
        return $wrong;
    }

    // The entity that send() answers, and its record. It keeps its own where nothing that
    // it sends answers one.
    private static function answered(PartsWorld $world, array $out, object $got, callable $holds): void
    {
        $facts = self::factsOf($world->entity);
        $other = $facts['complete']['entity'] ?? null;
        $record = $got->data_get();
        $key = (string)($record[self::keyOf($world->entity)[1]] ?? '');
        $own = !isset($facts['complete']) && isset($facts['part']['entity']) ? $world->before :
            $world->records[$key] ?? null;
        if (null === $other) {
            $holds('what send() answers', $got === $world->ent, true);
        } else {
            $holds('the entity that send() answers', $got->get_name(), $other);
            $holds('the record of the upload', $world->ent->data_get(), $world->before);
        }
        if (isset($out['made'])) {
            $holds('the record of the file', $record[self::keyOf($other ?? $world->entity)[1]] ?? null, $out['made']);
        } elseif (null !== $world->made || null === $other) {
            $holds('the record of the file', $record, $world->made ?? $own);
        }
    }

    private static function missing(array $kase): ?string
    {
        return self::lacksOf($kase, ['session-parts']) ?? ([] !== self::uploadsFor($kase) ? null :
            'an upload like ' . self::jsonText($kase['upload'] ?? new \stdClass()));
    }

    private function runCase(array $raw): array
    {
        $found = [];
        foreach (self::uploadsFor($raw) as $entity) {
            array_push($found, ...array_map(fn (string $what): string => "{$what} ({$entity})",
                self::withFacts($entity, $raw, function () use ($raw, $entity): array {
                    $kase = ['origin' => self::ORIGIN] + self::filledIn($raw, (int)ceil(microtime(true)),
                        fn (string $word, int $n): ?string => self::wordOf($entity, $word, $n));
                    $open = self::hashes() && 'form' === self::kindOf($entity)['bytes'];
                    return $this->runSteps(new PartsWorld($kase, $entity, self::openingOf($entity, $kase), $open));
                })));
        }
        return $found;
    }

    public static function sections(): array
    {
        return ['parts' => ['parts']];
    }

    /** @dataProvider sections */
    #[DataProvider('sections')]
    public function test_parts_corpus(string $name): void
    {
        $this->runSection($name, fn (array $kase): ?string => self::missing($kase),
            fn (array $kase): array => $this->runCase($kase));
    }
}
