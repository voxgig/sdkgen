<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: the uploads in numbered parts that this SDK has
//
// What a case's requests hold, by the model of an upload and by what the case states in its place.

require_once __DIR__ . '/BinarySupport.php';
require_once __DIR__ . '/CorpusCase.php';

use ProjectNameSDK;
use ProjectNameTestRunner;

trait PartsUploads
{
    protected const ROLES = ['part', 'complete', 'abort', 'held'];

    // The entities of the config, with the facts of the case that runs for one of them.
    protected static ?array $entities = null;

    protected static function entityOf(string $entity): array
    {
        return (self::$entities ?? self::config()['entity'])[$entity] ?? [];
    }

    protected static function factsOf(string $entity): array
    {
        return self::entityOf($entity)['session'] ?? [];
    }

    protected static function textsOf(mixed $item): array
    {
        return array_values((array)$item);
    }

    protected static function inside(mixed $node, string $path): mixed
    {
        foreach (explode('.', $path) as $name) {
            $node = is_array($node) ? $node[$name] ?? null : null;
        }
        return $node;
    }

    private static function partSize(array $kase): int
    {
        return $kase['file']['part'] ?? $kase['file']['parts'][0];
    }

    // The names of all that an operation's endpoints declare.
    private static function argumentsOf(string $entity, array $op): array
    {
        return array_merge([], ...array_map(fn (array $point): array =>
            array_column(self::declared($point, 'params', 'query', 'header', 'cookie'), 'name'),
            self::pointsOf($entity, $op)));
    }

    // The names of what a load is to be given, which the model's facts leave out.
    protected static function argumentsFor(string $entity, string $role): array
    {
        return 'load' === $role ? self::argumentsOf($entity, ['op' => $role]) : [];
    }

    // The name of an entity's key in a match, and its field in a record.
    protected static function keyOf(string $entity): array
    {
        $key = self::entityOf($entity)['id'] ?? [];
        return [$key['name'] ?? 'id', $key['field'] ?? $key['name'] ?? 'id'];
    }

    private static function operations(string $entity): array
    {
        return array_values(array_filter(array_replace(array_fill_keys(self::ROLES, null),
            array_intersect_key(self::factsOf($entity), array_flip(self::ROLES)))));
    }

    protected static function pointsOf(string $own, array $op): array
    {
        return array_values(array_filter(self::entityOf($op['entity'] ?? $own)['op'][$op['op']]['points'] ?? [],
            fn (array $point): bool => ($op['action'] ?? '') === (self::actionOf($point) ?? '')));
    }

    // Whether the API's own signature holds a hash of the body, which a form has none of.
    protected static function hashes(): bool
    {
        $signer = (self::config()['schemes'] ?? [])[0]['hmac'] ?? [];
        return str_contains(self::jsonText([$signer['sign'] ?? null, $signer['value'] ?? null]), 'bodyhash');
    }

    protected static function kindOf(string $entity): array
    {
        $facts = self::factsOf($entity);
        $part = $facts['part'];
        $complete = $facts['complete'] ?? null;
        $stated = implode(',', [...self::textsOf($part['fields'] ?? null),
            ...self::textsOf($complete['item'] ?? null), ...self::textsOf($complete['fields'] ?? null)]);
        return [
            'bytes' => $part['bytes']['kind'], 'reads' => 'load' === $part['op'],
            'loads' => true === ($facts['loads'] ?? null),
            'apart' => isset($part['entity']) || !in_array($part['op'], ['create', 'load'], true),
            'complete' => null !== $complete, 'made' => isset($complete['entity']),
            'list' => isset($complete['list']), 'held' => isset($facts['held']),
            'abort' => isset($facts['abort']), 'ranged' => str_contains($stated, '{range}'),
            'plugins' => [...(1 === preg_match('/\{(md5|sha\d+)/', $stated) ? ['digest'] : []),
                ...('link' === $part['bytes']['kind'] ? ['indirect'] : [])],
        ];
    }

    // What opens an upload: what its endpoint needs, the size of its parts where the API
    // says that, and what of this body another operation requires as well.
    protected static function openingOf(string $entity, array $kase): array
    {
        $size = self::factsOf($entity)['size']['part'] ?? null;
        $ops = self::operations($entity);
        $declared = array_merge([], ...array_map(fn (array $op): array => self::argumentsOf($entity, $op), $ops));
        $opening = self::callArgs(self::pointsOf($entity, ['op' => 'create'])[0]);
        foreach (array_diff(array_merge([], ...array_column($ops, 'args')), $declared) as $name) {
            $opening[$name] = "{$name}-1";
        }
        if (is_string($size)) {
            ProjectNameTestRunner::place($opening, $size, self::partSize($kase));
        }
        return $opening;
    }

    // The API's record of an upload, which has what its operations take from it.
    protected static function recordOf(string $entity, array $kase, string $id, ?array $given = null): array
    {
        $record = [];
        $size = self::factsOf($entity)['size']['part'] ?? null;
        foreach (self::operations($entity) as $op) {
            foreach (self::textsOf($op['fields'] ?? null) as $path) {
                if (!str_contains($path, '{')) {
                    ProjectNameTestRunner::place($record, $path,
                        $id . '-' . preg_replace('/[^A-Za-z0-9_]/', '-', $path));
                }
            }
        }
        if (is_string($size)) {
            ProjectNameTestRunner::place($record, $size, self::partSize($kase));
        }
        return array_replace($record, [self::keyOf($entity)[1] => $id], $given ?? []);
    }

    // What a text of the model stands for: a value alone in braces keeps its type, and a
    // text without braces is a path.
    protected static function valueOf(string $text, array $values, ?array $record): mixed
    {
        if (!str_contains($text, '{')) {
            return self::inside($record, $text);
        }
        $value = 1 === preg_match('/^\{(\w+)\}\z/', $text, $lone) ? $values[$lone[1]] ?? '#ANY' :
            preg_replace_callback('/\{([\w:]+)\}/', fn (array $one): string => (string)($values[$one[1]] ?? '#ANY'),
                $text);
        return str_contains((string)$value, '#ANY') ? '#ANY' : $value;
    }

    // Those of some values that are named.
    protected static function named(array $values, array $names): array
    {
        return array_intersect_key($values, array_flip($names));
    }

    // A record with a link in it, which is good for an hour and leads the bytes of a part there.
    protected static function linked(string $entity, array $record, array $links, string $url): array
    {
        $slot = self::factsOf($entity)['part']['bytes']['slot'];
        $link = array_values(array_filter($links,
            fn (array $link): bool => ['write', $slot] === [$link['dir'], $link['slot']]))[0];
        ProjectNameTestRunner::place($record, $link['url'], $url);
        if (isset($link['expires'])) {
            ProjectNameTestRunner::place($record, $link['expires'], gmdate('Y-m-d\TH:i:s\Z', time() + 3600));
        }
        return $record;
    }

    // Runs with the facts of a case. An operation takes each value whose name begins with
    // `x-`, which only a case gives it, in a header, and there each of the case's own
    // arguments too.
    protected static function withFacts(string $entity, array $kase, callable $run): mixed
    {
        $held = self::$entities;
        $all = $held ?? self::config()['entity'];
        [$name, $field] = self::keyOf($entity);
        $session = $all[$entity]['session'];
        $given = $kase['session'] ?? [];
        $facts = ['size' => array_key_exists('size', $kase) ? $kase['size'] :
            (is_string($session['size']['part'] ?? null) ? $session['size'] : ['part' => self::partSize($kase)])] +
            self::changed($session, $given) +
            (array_key_exists('slot', $given) ? [] : ['slot' => ['action' => 'whole']]);
        $all[$entity]['id'] = ['name' => $name, 'field' => $kase['key'] ?? $field];
        foreach (['open', 'load', ...self::ROLES] as $role) {
            $op = $facts[$role] ?? null;
            $added = array_filter(array_map(fn (array $reqd): ?bool => $reqd[$role] ?? null, $kase['args'] ?? []),
                is_bool(...));
            $headers = array_fill_keys(preg_grep('/^x-/', array_keys($op['fields'] ?? [])), false) + $added;
            if (null !== $op) {
                // The model names the key of the record, which a case can spell otherwise.
                $facts[$role] = ['args' => [...($op['args'] ?? []), ...array_keys($added)],
                    'fields' => array_map(fn (string $text): string => $text === $field ? $kase['key'] ?? $field :
                        $text, $op['fields'] ?? [])] + $op;
            }
            $op ??= ['op' => 'open' === $role ? 'create' : $role];
            foreach ($all[$op['entity'] ?? $entity]['op'][$op['op']]['points'] ?? [] as $at => $point) {
                if (($op['action'] ?? '') === (self::actionOf($point) ?? '')) {
                    foreach ($headers as $arg => $reqd) {
                        $point['args']['header'][] = ['name' => $arg, 'orig' => $arg, 'type' => '`$STRING`',
                            'kind' => 'header', 'reqd' => $reqd];
                    }
                    $all[$op['entity'] ?? $entity]['op'][$op['op']]['points'][$at] = $point;
                }
            }
        }
        $all[$entity]['session'] = $facts;
        self::$entities = $all;
        try {
            return $run();
        } finally {
            self::$entities = $held;
        }
    }

    // The client, whose config says what the case does.
    protected static function modelled(ProjectNameSDK $client): ProjectNameSDK
    {
        $client->get_root_ctx()->config['entity'] = self::$entities ?? self::config()['entity'];
        return $client;
    }

    protected static function uploadsFor(array $kase): array
    {
        $names = array_keys(self::accessors());
        sort($names);
        return array_values(array_filter($names, function (string $entity) use ($kase): bool {
            $facts = self::factsOf($entity);
            // send() declares the class that the model's completion answers, which no case changes.
            if ('parts' !== ($facts['dialect'] ?? null) || (isset($facts['complete']['entity']) &&
                array_key_exists('complete', $kase['session'] ?? []) && !isset($kase['session']['complete']))) {
                return false;
            }
            $kind = self::kindOf($entity);
            foreach ($kase['upload'] ?? [] as $name => $want) {
                if (!in_array($kind[$name], (array)$want, true)) {
                    return false;
                }
            }
            return [] === array_filter($kind['plugins'], fn (string $plugin): bool => !self::has($plugin));
        }));
    }

    // Whether two values are the same, in whatever order their members are.
    protected static function same(mixed $value, mixed $want): bool
    {
        return self::jsonText(self::sorted($value)) === self::jsonText(self::sorted($want));
    }

    private static function sorted(mixed $value): mixed
    {
        if (!is_array($value)) {
            return $value;
        }
        if (!array_is_list($value)) {
            ksort($value);
        }
        return array_map(self::sorted(...), $value);
    }
}
