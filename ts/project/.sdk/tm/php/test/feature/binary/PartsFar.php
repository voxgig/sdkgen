<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: the far ends of a file that goes in numbered parts
//
// The API of the uploads of one entity, by the facts that a case states for it, and the
// storage that their links lead to. Each request is held against what the model gives it.

require_once __DIR__ . '/LinkFar.php';
require_once __DIR__ . '/PartsUploads.php';

use ProjectNameTestRunner;

class PartsFar extends LinkFar
{
    use BinarySupport;
    use CorpusCase;
    use PartsUploads;

    // The largest file that the API keeps, beside its length and digest.
    private const KEPT = 100000;

    private array $uploads = [];
    // What each link is for: an upload, what it was asked for with, and the record it came in.
    private array $leads = [];
    private int $parts = 0;
    // The name and the type of each file in a form, and what was wrong with a request.
    private array $names = [];
    private array $wrong = [];
    private ?string $data = null;
    // How the answer to a request that was taken ends, where that is not usual.
    private ?string $ends = null;

    // No run of these bytes comes twice, so a part says itself where it stands.
    public static function tape(): string
    {
        return substr(implode('', array_map(fn (int $n): string => hash('sha256', "block {$n}", true),
            range(0, 89))), 0, 2600);
    }

    protected function seen(): array
    {
        return parent::seen() + ['names' => $this->names, 'wrong' => $this->wrong,
            'uploads' => array_map(fn (\stdClass $one): array => ['id' => $one->id,
                'sizes' => array_column(self::piecesOf($one), 'size'), 'file' => base64_encode(self::fileOf($one)),
                'sum' => array_sum(array_column($one->pieces, 'size')) . ' ' . hash_final(hash_copy($one->hash))],
                $this->uploads)];
    }

    protected function planned(array $plan): void
    {
        if ($plan['afresh']) {
            $this->uploads = $this->leads = $this->wrong = [];
            $this->parts = 0;
        }
        $this->names = [];
        self::$entities = $plan['entities'];
        parent::planned($plan + ['before' => 0]);
    }

    // The last version of each part, in the order of the file.
    private static function piecesOf(\stdClass $upload): array
    {
        $last = array_column($upload->pieces, null, 'offset');
        ksort($last);
        return array_values($last);
    }

    private static function fileOf(\stdClass $upload): string
    {
        return implode('', array_column(self::piecesOf($upload), 'data'));
    }

    // `ends` takes the request first, and ends its answer so: lost, late, or cut. `drop` has
    // the API lose a part of its last upload before the request is answered.
    protected function act(?array $rule): void
    {
        [$what, $one, $index] = ($rule ?? ['usual']) + [null, null, null];
        if ('ends' === $what) {
            $this->ends = $one;
            $one = null;
        } elseif ('drop' === $what) {
            $upload = end($this->uploads);
            $upload->pieces = array_filter($upload->pieces,
                fn (array $piece): bool => $index * $this->plan['part'] !== $piece['offset']);
        } else {
            parent::act($rule);
            return;
        }
        $this->act($one);
    }

    protected function read(): void
    {
        if (null === $this->req->size) {
            $this->data = implode('', iterator_to_array($this->body(), false));
            $this->req->size = strlen($this->data);
        }
    }

    protected function reply(int $status, array $headers = [], string $body = ''): void
    {
        [$ends, $this->ends] = [$this->ends, null];
        $this->read();
        if (null === $ends) {
            parent::reply($status, $headers, $body);
        } elseif ('cut' === $ends) {
            $this->begin($status, $headers + ['content-length' => strlen($body) + 10]);
            $this->send($body);
        } else {
            $this->act([$ends]);
        }
    }

    private function says(array $point, array $record, array $headers = []): void
    {
        $out = self::recorded($point, $record, $headers);
        $this->reply(200, $out['headers'], self::jsonText($out['body']['json']));
    }

    // Counts a request of a kind, which the case may answer or end.
    private function ruled(string $role, \Closure $usual): void
    {
        $this->req->role = $role;
        $this->usual = $usual;
        $this->came['all'][] = $this->req;
        $nth = count(array_filter($this->came['all'], fn (\stdClass $req): bool => $role === $req->role));
        $this->act($this->plan['rules'][$role][$nth] ?? null);
    }

    // The API: a part, or the link that its bytes are to go to, and what is beside the parts.
    protected function hand(): void
    {
        [$role, $op, $point, $args] = $this->meant($this->members());
        if (null === $role) {
            $this->wrong[] = "{$this->req->method} {$this->req->url} is no request of this upload's";
            $this->reply(404);
            return;
        }
        $asks = 'part' === $role && 'link' === self::kindOf($this->plan['entity'])['bytes'];
        $this->ruled($asks ? 'ask' : $role, fn () => $this->taken($role, $op, $point, $args));
    }

    // The storage, which takes the bytes of a part at the link that it was asked for.
    protected function store(): void
    {
        $lead = $this->leads[$this->req->url] ?? null;
        if (null === $lead) {
            $this->wrong[] = "no link leads to {$this->req->url}";
            $this->reply(404);
            return;
        }
        $this->ruled('part', function () use ($lead): void {
            [$upload, $args, $record] = $lead;
            $this->read();
            $this->reply(200, $this->keep($upload, $args, (string)$this->data, $record));
        });
    }

    // What a request has in a form or as JSON, by name.
    private function members(): array
    {
        $media = $this->req->headers['content-type'] ?? '';
        $json = str_starts_with($media, 'application/json');
        if (!$json && !str_starts_with($media, 'multipart/')) {
            return [];
        }
        $this->read();
        if ($json) {
            return json_decode((string)$this->data, true) ?? [];
        }
        preg_match('/boundary="?([^";]+)/', $media, $mark);
        $out = [];
        foreach (array_slice(explode('--' . $mark[1], (string)$this->data), 1, -1) as $member) {
            [$head, $data] = explode("\r\n\r\n", substr($member, 0, -2), 2);
            preg_match('/; name="([^"]*)"/i', $head, $name);
            $out[$name[1]] = $data;
            if (1 === preg_match('/; filename="([^"]*)"/i', $head, $file)) {
                preg_match('/^content-type: *(\S+)/im', $head, $type);
                $this->names[] = [$file[1], $type[1] ?? null];
            }
        }
        return $out;
    }

    // The operation that a request is of: the one whose endpoint asks for the most of what it
    // is given, and that of a part before the plain load that it can share one with.
    private function meant(array $sent): array
    {
        $facts = self::factsOf($this->plan['entity']);
        $found = [null, null, null, null];
        $most = -1;
        foreach ([...self::ROLES, 'open', 'load'] as $role) {
            $plain = ['open' => ['op' => 'create'], 'load' => ['op' => 'load']][$role] ?? null;
            $op = $facts[$role] ?? $plain;
            foreach (null === $op ? [] : self::pointsOf($this->plan['entity'], $op) as $point) {
                $args = $this->given($point, $sent);
                $asks = $point['select']['exist'] ?? [];
                if (null !== $args && $most < count($asks) &&
                    count($asks) === count(array_filter(self::named($args, $asks), fn ($one) => null !== $one))) {
                    $found = [$role, $op, $point, $args];
                    $most = count($asks);
                }
            }
        }
        return $found;
    }

    // What a request gives an endpoint, by the model's names, or null where it is another's.
    private function given(array $point, array $sent): ?array
    {
        [$path, $query] = explode('?', $this->req->url, 2) + ['', ''];
        $path = array_map(rawurldecode(...), array_slice(explode('/', $path), 1));
        $parts = $point['parts'] ?? [];
        if ($this->req->method !== $point['method'] || count($path) !== count($parts)) {
            return null;
        }
        foreach ($parts as $n => $part) {
            if (str_starts_with($part, '{')) {
                $sent[substr($part, 1, -1)] = $path[$n];
            } elseif ($part !== $path[$n]) {
                return null;
            }
        }
        $asked = [];
        foreach (array_filter(explode('&', $query)) as $pair) {
            [$name, $value] = explode('=', $pair, 2) + ['', ''];
            $asked[urldecode($name)] = urldecode($value);
        }
        foreach (['query' => $asked, 'header' => $this->req->headers] as $kind => $has) {
            foreach (self::declared($point, $kind) as $arg) {
                $wire = $arg['orig'] ?? $arg['name'];
                $value = $has['header' === $kind ? strtolower($wire) : $wire] ?? null;
                $sent = null === $value ? $sent : [$arg['name'] => $value] + $sent;
            }
        }
        return $sent;
    }

    private function agrees(string $name, string $role, array $args, mixed $want): void
    {
        $got = self::jsonText($args[$name] ?? null);
        if ((string)$want !== (string)($args[$name] ?? '')) {
            $this->wrong[] = "the {$name} of a {$role} is {$got}, not " . self::jsonText($want);
        }
    }

    // Holds what the model's braces stand for in an operation against what it was given.
    private function stands(string $role, array $op, array $args, array $values): void
    {
        foreach ($op['fields'] ?? [] as $name => $text) {
            if (str_contains($text, '{')) {
                $this->agrees($name, $role, $args, self::valueOf($text, $values, null));
            }
        }
    }

    // What the braces of a hash stand for, in both of its forms.
    private static function hashesOf(string $data): array
    {
        $out = [];
        foreach (['md5', 'sha1', 'sha256', 'sha512'] as $name) {
            $out[$name] = base64_encode(hash($name, $data, true));
            $out[$name . ':hex'] = hash($name, $data);
        }
        return $out;
    }

    // The usual answer to a request, which names an open upload by a value that begins with its key.
    private function taken(string $role, array $op, array $point, array $args): void
    {
        $opening = $this->plan['opening'];
        if ('open' === $role) {
            $id = 'up-' . (1 + count($this->uploads));
            $record = self::recordOf($this->plan['entity'], ['file' => ['part' => $this->plan['part']]], $id);
            $this->uploads[] = (object)['id' => $id, 'record' => $record, 'pieces' => [], 'gone' => false,
                'hash' => hash_init('sha256')];
            $this->says($point, array_replace($record, $this->plan['tells']['open'] ?? []));
            return;
        }
        $texts = array_map(strval(...), array_filter($args, is_scalar(...)));
        $upload = array_values(array_filter($this->uploads, fn (\stdClass $one): bool =>
            !$one->gone && [] !== preg_grep("/^{$one->id}(-|\\z)/", $texts)))[0] ?? null;
        if (null === $upload) {
            $this->reply(404, ['reason' => 'no such upload']);
            return;
        }
        foreach ($op['args'] ?? self::argumentsFor($this->plan['entity'], $role) as $name) {
            if (isset($opening[$name])) {
                $this->agrees($name, $role, $args, $opening[$name]);
            }
        }
        switch ($role) {
            case 'part':
                $this->part($op, $point, $args, $upload);
                break;
            case 'complete':
                $this->complete($op, $point, $args, $upload);
                break;
            case 'held':
                $this->says($point, $this->listed($upload));
                break;
            case 'load':
                // The record has what opened the upload, but not what the path says already.
                $told = array_filter($opening, fn (string $name): bool =>
                    !in_array('{' . $name . '}', $point['parts'] ?? [], true), ARRAY_FILTER_USE_KEY);
                $this->says($point, array_replace($told, $upload->record, $this->plan['tells']['load'] ?? []));
                break;
            default:
                $upload->gone = true;
                $this->says($point, $upload->record);
        }
    }

    private function part(array $op, array $point, array $args, \stdClass $upload): void
    {
        $n = ++$this->parts;
        $kind = self::kindOf($this->plan['entity']);
        $own = !$kind['complete'] && !$kind['apart'];
        $record = array_replace($own ? $upload->record : ['id' => "part-{$n}"], $this->plan['more']);
        foreach (self::textsOf(self::factsOf($this->plan['entity'])['complete']['item'] ?? null) as $path) {
            if ('id' !== $path && 1 !== preg_match('/[{:]/', $path)) {
                ProjectNameTestRunner::place($record, $path, "value-{$n}");
            }
        }
        if ('link' === $kind['bytes']) {
            $to = "/parts/{$n}?sig=" . self::signature($n);
            $this->leads[$to] = [$upload, $args, $record];
            $this->says($point, self::linked($this->plan['entity'], $record, $point['links'],
                "http://127.0.0.1:{$this->ports['far']}{$to}"));
            return;
        }
        $this->read();
        $data = 'raw' === $kind['bytes'] ? (string)$this->data : $args[$op['bytes']['field']];
        $this->says($point, $record, $this->keep($upload, $args, $data, $record));
    }

    // Holds what a request states of its bytes against them. Gives the headers that the
    // completion is to list.
    private function keep(\stdClass $upload, array $args, string $data, array $record): array
    {
        ['entity' => $entity, 'size' => $whole, 'part' => $each] = $this->plan;
        $facts = self::factsOf($entity);
        $item = $facts['complete']['item'] ?? null;
        $size = strlen($data);
        hash_update($upload->hash, $data);
        $offset = $whole <= self::KEPT && '' !== $data ? strpos(self::tape(), $data) :
            array_sum(array_column(self::piecesOf($upload), 'size'));
        if (false === $offset) {
            $this->wrong[] = "{$size} bytes of a part are none of the file's";
            return [];
        }
        $number = ($facts['part']['first'] ?? 1) + intdiv($offset, $each);
        $values = ['number' => $number, 'offset' => $offset, 'size' => $size,
            'range' => "bytes {$offset}-" . ($offset + $size - 1) . "/{$whole}"] + self::hashesOf($data);
        $this->stands('part', $facts['part'], $args, $values);
        $tags = array_fill_keys(preg_replace('/^header:/', '', preg_grep('/^header:/', self::textsOf($item))),
            '"tag-' . $number . '"');
        $told = fn (string $path): mixed => str_starts_with($path, 'header:') ? $tags[substr($path, 7)] :
            self::valueOf($path, $values, $record);
        $upload->pieces[] = ['offset' => $offset, 'size' => $size, 'data' => $whole <= self::KEPT ? $data : '',
            'entry' => null === $item ? $record : (is_string($item) ? $told($item) : array_map($told, $item))];
        return $tags;
    }

    // The API lists its parts in records of its own, with their tags bare of quotes, and
    // without what is null. It gives the number of each only where no completion lists them.
    private function listed(\stdClass $upload): array
    {
        ['entity' => $entity, 'part' => $each] = $this->plan;
        $first = self::factsOf($entity)['part']['first'] ?? 1;
        $records = array_map(fn (array $piece): array => !self::kindOf($entity)['list'] ?
            ['no' => $first + intdiv($piece['offset'], $each)] : (is_array($piece['entry']) ?
                array_filter($piece['entry'], fn (mixed $value): bool => null !== $value) :
                ['tag' => $piece['entry']]), self::piecesOf($upload));
        return json_decode(str_replace('\\"', '', self::jsonText($records)), true);
    }

    private function complete(array $op, array $point, array $args, \stdClass $upload): void
    {
        $held = self::piecesOf($upload);
        $size = array_sum(array_column($held, 'size'));
        if ($size !== $this->plan['size'] ||
            (isset($op['list']) && !self::same(array_column($held, 'entry'), $args[$op['list']] ?? null))) {
            $this->reply(400, ['reason' => 'not every part is here']);
            return;
        }
        if ($size <= self::KEPT) {
            $this->stands('complete', $op, $args, ['size' => $size] + self::hashesOf(self::fileOf($upload)));
        }
        $made = isset($op['entity']) ? [self::keyOf($op['entity'])[1] => 'made-' . $upload->id] : $upload->record;
        $this->says($point, array_replace($made, ['title' => 'finished']));
    }
}

if (__FILE__ === realpath($_SERVER['SCRIPT_FILENAME'] ?? '')) {
    (new PartsFar())->serve();
}
