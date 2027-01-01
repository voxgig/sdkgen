<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: what a shared case of the binary feature says
//
// A case is a conversation: calls, and for each the requests that it sends, with their
// answers. Every word of it is data, in .sdk/test/test.json.

use ProjectNameTestRunner;

trait CorpusCase
{
    // What a case does not state, where null is a value that it states. No case holds a U+0000.
    private const ABSENT = "\0";

    private static function timeAs(string $form, int $at): string|int
    {
        $plain = fn (int $at): string => gmdate('Y-m-d\TH:i:s', $at);
        return match ($form) {
            'iso' => $plain($at) . '.000Z',
            'seconds' => $at,
            'millis' => 1000 * $at,
            'local' => $plain($at),
            'offset' => $plain($at + 7200) . '+02:00',
            'http' => gmdate('D, d M Y H:i:s', $at) . ' GMT',
        };
    }

    // A case with each word replaced, as `#SIG1` by the signature of the first link, and
    // `{ in: 60 }` by a time so many seconds from `$now`.
    protected static function filledIn(mixed $node, int $now, callable $wordOf): mixed
    {
        if (is_string($node)) {
            return preg_replace_callback('/#([A-Z]+)(\d?)/', fn (array $m): string =>
                'SIG' === $m[1] ? self::signature((int)$m[2]) : $wordOf($m[1], (int)$m[2]) ?? $m[0], $node);
        }
        if (!is_array($node)) {
            return $node;
        }
        if (isset($node['in'])) {
            return self::timeAs($node['as'] ?? 'iso', $now + $node['in']);
        }
        $out = [];
        foreach ($node as $name => $value) {
            $out[is_string($name) ? self::filledIn($name, $now, $wordOf) : $name] =
                self::filledIn($value, $now, $wordOf);
        }
        return $out;
    }

    // Bytes as a case writes them: a text, JSON after `pad` spaces, or a part of its file,
    // `from` where and how many, else to the file's end.
    protected static function bytesOf(array $kase, mixed $body): string
    {
        if (!is_array($body)) {
            return (string)$body;
        }
        if (array_key_exists('json', $body)) {
            $json = [] === $body['json'] ? new \stdClass() : $body['json'];
            return str_repeat(' ', $body['pad'] ?? 0) . self::jsonText($json);
        }
        static $block = null;
        $block ??= implode('', array_map(fn (int $i): string => chr(($i * 7 + ($i >> 8)) & 255), range(0, 65535)));
        $from = $body['from'] ?? 0;
        $size = $body['size'] ?? max(0, $kase['file']['size'] - $from);
        return substr(str_repeat($block, intdiv($from + $size, strlen($block)) + 1), $from, $size);
    }

    protected static function stated(array $out, string $name): mixed
    {
        return array_key_exists($name, $out) ? $out[$name] : self::ABSENT;
    }

    // How a value differs from what a case says of it, if anything: a map names only
    // what the case is about, null is nothing, and `#ANY` is anything else.
    protected static function differs(mixed $got, mixed $want, string $at): array
    {
        if (self::ABSENT === $want) {
            return [];
        }
        if (is_array($want)) {
            $out = [];
            foreach ($want as $name => $one) {
                $held = is_array($got) ? $got[$name] ?? null : (is_object($got) ? $got->{$name} ?? null : null);
                array_push($out, ...self::differs($held, $one, "{$at}.{$name}"));
            }
            return $out;
        }
        $same = '#ANY' === $want ? null !== $got : $got === $want || (is_float($got) && is_int($want) && $got == $want);
        return $same ? [] : ["{$at} is " . self::jsonText($got) . ', not ' . self::jsonText($want)];
    }

    // A map laid over another at every level, where null takes a member out. An empty one
    // is a list where it is laid over a list.
    protected static function changed(mixed $held, mixed $given): mixed
    {
        $listed = [] === $given ? $held : $given;
        if (!is_array($given) || (is_array($listed) && [] !== $listed && array_is_list($listed))) {
            return $given;
        }
        $out = is_array($held) ? $held : [];
        foreach ($given as $name => $value) {
            $out[$name] = self::changed($out[$name] ?? null, $value);
        }
        return array_filter($out, fn (mixed $value): bool => null !== $value);
    }

    // The words that a text does not have in their order, and those it is to lack.
    protected static function misses(string $text, array $want, string $at): array
    {
        $from = 0;
        $out = [];
        foreach ($want['has'] ?? [] as $word) {
            $found = strpos($text, $word, $from);
            if (false === $found) {
                $out[] = "{$at} lacks {$word}";
            } else {
                $from = $found + strlen($word);
            }
        }
        foreach ($want['lacks'] ?? [] as $word) {
            if (str_contains($text, $word)) {
                $out[] = "{$at} has {$word}";
            }
        }
        return $out;
    }

    // The answer of an endpoint that has this for its record, where the model takes it from.
    protected static function recorded(array $point, array $record, array $headers = []): array
    {
        $json = [];
        $under = 1 === preg_match('/^`(body.*)`$/', $point['transform']['res'] ?? '', $m) ? $m[1] : 'body';
        ProjectNameTestRunner::place($json, $under, $record);
        return ['headers' => ['content-type' => 'application/json'] + $headers, 'body' => ['json' => $json['body']]];
    }
}
