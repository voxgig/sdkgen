<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: the API of the shared cases of an upload in numbered parts
//
// Holds each request against what the model of the upload says that it is given, and
// answers it.

require_once __DIR__ . '/CorpusSupport.php';
require_once __DIR__ . '/PartsUploads.php';

use ProjectNameTestRunner;

class PartsWorld extends World
{
    // How many uploads the API has opened, its record of each by its key, and of the one
    // that the entity stands for.
    public int $uploads = 0;
    public array $records = [];
    public ?array $record = null;
    // What a completion is to list of each part that the API was sent.
    public array $entries = [];
    // How many parts were asked for, and the link of the last.
    public int $asked = 0;
    public string $url = '';
    // What the upload's entity held before a send, and what it is to hold, or answer, after it.
    public ?array $before = null;
    public ?array $made = null;

    public function __construct(array $kase, public string $entity, public array $opening, bool $open = false)
    {
        parent::__construct($kase);
        $this->open = $open;
    }
}

trait PartsApi
{
    // What the braces stand for in the nth part, or in the whole file after the last.
    private static function valuesOf(PartsWorld $world, int $n): array
    {
        $file = $world->kase['file'];
        [$from, $size] = isset($file['parts'][$n]) ?
            [array_sum(array_slice($file['parts'], 0, $n)), $file['parts'][$n]] : [0, $file['size']];
        $hashes = array_map(fn (array $each): ?string => $each[$n] ?? null, $file['hash'] ?? []);
        return ['number' => (self::factsOf($world->entity)['part']['first'] ?? 1) + $n, 'offset' => $from,
            'size' => $size, 'range' => "bytes {$from}-" . ($from + $size - 1) . "/{$file['size']}"] +
            array_filter($hashes, is_string(...));
    }

    // What a request is to give its endpoint, by the model's names.
    private static function argsOf(PartsWorld $world, string $role, int $n): array
    {
        $op = self::factsOf($world->entity)[$role] ?? [];
        [$key, $field] = self::keyOf($world->entity);
        $values = self::valuesOf($world, $n);
        $args = 'open' === $role ? $world->opening :
            self::named($world->opening, $op['args'] ?? self::argumentsFor($world->entity, $role));
        foreach ($op['fields'] ?? [] as $name => $text) {
            $value = self::valueOf($text, $values, $world->record);
            $args[$name] = null !== $value && in_array($name, $op['text'] ?? [], true) ? (string)$value : $value;
        }
        if (!isset($op['entity']) && 'open' !== $role) {
            $args[$key] = $world->record[$field] ?? null;
        }
        if ('complete' === $role && isset($op['list'])) {
            $args[$op['list']] = array_slice($world->entries, 0, count($world->kase['file']['parts']));
        }
        return array_filter($args, fn (mixed $value): bool => null !== $value);
    }

    // The endpoint that a request is for: the one that asks for the most of what it is given.
    private static function pointOf(PartsWorld $world, string $role, array $args): ?array
    {
        $op = self::factsOf($world->entity)[$role] ?? ['op' => 'open' === $role ? 'create' : $role];
        $fits = array_filter(self::pointsOf($world->entity, $op),
            fn (array $point): bool => [] === array_diff($point['select']['exist'] ?? [], array_keys($args)));
        usort($fits, fn (array $a, array $b): int =>
            count($b['select']['exist'] ?? []) <=> count($a['select']['exist'] ?? []));
        return $fits[0] ?? null;
    }

    // The bytes of the file that a form has under a name.
    private static function fileIn(string $body, string $field): string
    {
        $mark = substr($body, 0, (int)strpos($body, "\r\n"));
        $from = (int)strpos($body, "\r\n\r\n", (int)strpos($body, "; name=\"{$field}\"")) + 4;
        return substr($body, $from, (int)strpos($body, "\r\n{$mark}", $from) - $from);
    }

    // What a request states for an argument: in its query, in a header, or in its JSON.
    private static function given(Got $got, array $point, string $name, mixed $value): array
    {
        $arg = fn (string $kind): array => array_values(array_filter(self::declared($point, $kind),
            fn (array $one): bool => $name === $one['name']));
        if ([] !== $query = $arg('query')) {
            foreach (explode('&', explode('?', $got->url, 2)[1] ?? '') as $pair) {
                [$wire, $text] = array_map(urldecode(...), explode('=', $pair, 2)) + ['', ''];
                if ($wire === ($query[0]['orig'] ?? $name)) {
                    return [$text, (string)$value];
                }
            }
            return [null, (string)$value];
        }
        if ([] !== $header = $arg('header')) {
            return [$got->headers[strtolower($header[0]['orig'] ?? $name)] ?? null, (string)$value];
        }
        $json = str_starts_with($got->headers['content-type'] ?? '', 'application/json');
        return [($json ? json_decode($got->body, true) : [])[$name] ?? null, $value];
    }

    protected function check(World $world, array $want, Got $got): bool
    {
        [$role, $wrong] = ['ask' === $want['op'] ? 'part' : $want['op'], []];
        $n = $want['part'] ?? count($world->kase['file']['parts']);
        $values = self::valuesOf($world, $n);
        $whole = fn (string $body): array => $body === self::bytesOf($world->kase,
            ['from' => $values['offset'], 'size' => $values['size']]) ? [] :
            ['its ' . strlen($body) . " byte(s) are not part {$n}"];
        if ('leg' === $role) {
            self::note($world, 'wire', [...self::differs($got, ['url' => $world->url, 'method' => 'PUT'], 'it'),
                ...$whole($got->body)]);
            return true;
        }
        $args = self::argsOf($world, $role, $n);
        $point = self::pointOf($world, $role, $args) ?? [];
        $parts = $point['parts'] ?? [];
        $path = array_map(fn (string $part): string => str_starts_with($part, '{') ?
            rawurlencode((string)($args[substr($part, 1, -1)] ?? '')) : $part, $parts);
        $at = ['method' => $got->method, 'url' => explode('?', $got->url)[0]];
        array_push($wrong, ...self::differs($at, ['method' => $point['method'] ?? null,
            'url' => self::ORIGIN['api'] . '/' . implode('/', $path)], 'it'));

        $to = self::factsOf($world->entity)['part']['bytes'];
        if ('part' === $want['op']) {
            array_push($wrong, ...$whole('raw' === $to['kind'] ? $got->body : self::fileIn($got->body, $to['field'])));
        }
        foreach ($args as $name => $value) {
            if (in_array('{' . $name . '}', $parts, true)) {
                continue;
            }
            [$given, $stated] = self::given($got, $point, $name, $value);
            if ('#ANY' === $value ? null === $given : !self::same($given, $stated)) {
                $wrong[] = "its {$name} is " . self::jsonText($given) . ', not ' . self::jsonText($value);
            }
        }
        self::note($world, 'wire', $wrong);
        return false;
    }

    // What the API answers, where the case does not say it: a part with values for the
    // completion to list, which a link's bytes are answered with in part.
    protected function reply(World $world, array $one, Got $got): array
    {
        ['req' => $req, 'res' => $res] = $one;
        if (!isset($res['record']) && (isset($res['status']) || isset($res['body']))) {
            return $res;
        }
        [$entity, $headers] = [$world->entity, $res['headers'] ?? []];
        $facts = self::factsOf($entity);
        $complete = $facts['complete'] ?? null;
        $item = $complete['item'] ?? null;
        $role = 'ask' === $req['op'] ? 'part' : $req['op'];
        if ('leg' === $role) {
            return ['headers' => self::tags($item, $world->asked)];
        }

        $args = 'open' === $role ? $world->opening : self::argsOf($world, $role, $req['part'] ?? 0);
        $point = self::pointOf($world, $role, $args);
        $field = self::keyOf($entity)[1];
        $record = fn (string $id): array => self::recordOf($entity, $world->kase, $id, $res['record'] ?? null);
        switch ($role) {
            case 'open':
                $world->uploads += 1;
                [$world->entries, $world->made] = [[], null];
                $world->record = $record("up-{$world->uploads}");
                break;
            case 'load':
                $world->record = array_replace($world->opening, $record((string)$world->record[$field]));
                break;
            case 'complete':
                $made = isset($complete['entity']) ? [self::keyOf($complete['entity'])[1] => 'made-1'] :
                    $world->record;
                $world->made = self::changed(array_replace($made, ['title' => 'finished']), $res['record'] ?? []);
                return array_replace($res, self::recorded($point, $world->made, $headers));
            case 'held':
                return self::recorded($point, $res['record'] ?? $this->listed($world, $res['parts'] ?? []), $headers);
            case 'part':
                return $this->sent($world, $req, $point, $item);
        }
        return self::recorded($point, $world->record, $headers);
    }

    // The headers that a completion is to list of the nth answer.
    private static function tags(mixed $item, int $n): array
    {
        $paths = preg_replace('/^header:/', '', preg_grep('/^header:/', self::textsOf($item)));
        return array_fill_keys($paths, '"tag-' . $n . '"');
    }

    // The API lists its parts in records of its own, with their tags bare of quotes. It
    // gives the number of each only where the completion lists nothing.
    private function listed(PartsWorld $world, array $parts): array
    {
        $list = isset(self::factsOf($world->entity)['complete']['list']);
        $records = array_map(function (int $n) use ($world, $list): array {
            $entry = $world->entries[$n] ?? null;
            return !$list ? ['no' => self::valuesOf($world, $n)['number']] :
                (is_array($entry) ? $entry : ['tag' => $entry]);
        }, $parts);
        return json_decode(str_replace('\\"', '', self::jsonText($records)), true);
    }

    // The answer to a part, or to what asks for its link.
    private function sent(PartsWorld $world, array $req, array $point, array|string|null $item): array
    {
        $world->asked += 1;
        $n = $world->asked;
        $facts = self::factsOf($world->entity);
        $own = !isset($facts['complete']) && !isset($facts['part']['entity']);
        $record = ['note' => "n{$n}"] + ($own ? $world->record : ['id' => "part-{$n}"]);
        foreach (self::textsOf($item) as $path) {
            if (1 !== preg_match('/[{:]/', $path) && 'id' !== $path) {
                ProjectNameTestRunner::place($record, $path, "value-{$n}");
            }
        }
        $headers = self::tags($item, $n);
        $values = self::valuesOf($world, $req['part']);
        $at = fn (string $path): mixed => str_starts_with($path, 'header:') ? $headers[substr($path, 7)] :
            self::valueOf($path, $values, $record);
        $world->entries = array_pad($world->entries, $req['part'], null);
        $world->entries[$req['part']] = null === $item ? $record :
            (is_string($item) ? $at($item) : array_map($at, $item));
        $world->made = $own ? $record : $world->made;
        if ('ask' === $req['op']) {
            $world->url = self::ORIGIN['far'] . "/parts/{$n}?sig=" . self::signature($n);
            $record = self::linked($world->entity, $record, $point['links'], $world->url);
        }
        return self::recorded($point, $record, $headers);
    }
}
