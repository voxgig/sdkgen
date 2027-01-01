<?php
declare(strict_types=1);

// ProjectName SDK binary feature: the far end of an upload in parts

require_once __DIR__ . '/../../BinarySession.php';
require_once __DIR__ . '/../../../../core/Control.php';
require_once __DIR__ . '/../../../../utility/Param.php';
require_once __DIR__ . '/../../../../utility/Plain.php';

// The API where a file goes in parts, as the mock of test mode stands for it.
class ProjectNameBinaryPartsFar
{
    // How large the parts are of an upload whose create says nothing of it.
    private const PART_SIZE = 8388608;

    // Each upload's parts by their place, or false once it has ended. A part has no
    // data while only its link has been asked for.
    private array $uploads = [];

    // Answers a call of the way's. Any other is the mock's to answer.
    public function answer(object $mock, ProjectNameContext $ctx, array $fetchdef, callable $respond): ?array
    {
        $of = self::heardOf($ctx);
        if (null === $of) {
            $this->ended($ctx);
            return null;
        }
        $upload = $this->uploadOf($mock, $ctx, $of);
        if (null === $upload) {
            return $respond(404, null, ['statusText' => 'Not found']);
        }
        return match ($of['role']) {
            'part' => $this->part($mock, $ctx, $upload, $fetchdef, $respond),
            'complete' => $this->complete($mock, $upload, $respond),
            'held' => $respond(200, array_column($this->there($upload), 'record')),
            default => null,
        };
    }

    // An upload begins with its record, which has what its operations take from it.
    public function opened(ProjectNameContext $ctx, array $record): array
    {
        [$session, , $field] = self::sessionOf($ctx, $ctx->op->entity);
        if (ProjectNameBinarySessions::PARTS !== ($session['dialect'] ?? null) || null !== self::actionOf($ctx)) {
            return $record;
        }
        unset($this->uploads[self::uploadKey($ctx->op->entity, $record[$field] ?? null)]);
        foreach (['part', 'complete', 'abort', 'held'] as $role) {
            $record = self::filled($record, self::pathsIn($session[$role]['fields'] ?? []));
        }
        $size = $session['size'] ?? [];
        return !is_string($size['part'] ?? null) ? $record :
            self::filled($record, [$size['part']], min($size['max'] ?? self::PART_SIZE, self::PART_SIZE));
    }

    // Takes the bytes of a part at its link. Null where they are of no part.
    public function takes(object $mock, ProjectNameContext $ctx, array $sent): ?array
    {
        $of = self::heardOf($ctx);
        $upload = null === $of ? null : $this->uploadOf($mock, $ctx, $of);
        return null === $upload ? (null === $of ? null : []) : $this->keep($mock, $upload, $sent);
    }

    private static function uploadKey(string $entity, mixed $key): string
    {
        return $entity . "\0" . ProjectNamePlain::wireText($key);
    }

    private static function actionOf(ProjectNameContext $ctx): mixed
    {
        return $ctx->point['select']['$action'] ?? null;
    }

    // The session that the config says an entity opens, and the name and the field of its key.
    private static function sessionOf(ProjectNameContext $ctx, string $entity): array
    {
        $fact = ProjectNameBinarySessions::entityFact($ctx, $entity);
        return [$fact['session'] ?? [], $fact['id']['name'] ?? 'id', $fact['id']['field'] ?? 'id'];
    }

    // What a call of the way's says that it is.
    private static function heardOf(ProjectNameContext $ctx): ?array
    {
        return $ctx->ctrl?->heard()['of'] ?? null;
    }

    // What the way says of its call, with what the mock has of the upload. Null where
    // the upload has ended, or its record is gone.
    private function uploadOf(object $mock, ProjectNameContext $ctx, array $of): ?array
    {
        [$session, , $field] = self::sessionOf($ctx, $of['entity']);
        $at = self::uploadKey($of['entity'], $of['key']);
        $record = $mock->recordBy($of['entity'], $field, $of['key']);
        $this->uploads[$at] ??= [];
        return null === $record || false === $this->uploads[$at] ? null :
            ['at' => $at, 'record' => $record, 'session' => $session] + $of;
    }

    private function there(array $upload): array
    {
        $out = [];
        for ($index = 0; $index < $upload['count']; $index++) {
            $part = $this->uploads[$upload['at']][$index] ?? [];
            if (isset($part['data'])) {
                $out[] = $part;
            }
        }
        return $out;
    }

    // The paths that an operation, or an entry of a list, takes its values from.
    private static function pathsIn(array|string $texts): array
    {
        return array_values(array_filter((array)$texts, fn (string $path): bool => !str_contains($path, '{')));
    }

    // Puts a value at each of these paths where the record has none, as the API would.
    private static function filled(array $record, array $paths, ?int $value = null): array
    {
        $named = ProjectNamePlain::wireText($record['id'] ?? null);
        foreach ($paths as $path) {
            if (str_starts_with($path, ProjectNameBinarySessions::HEADER) ||
                null !== ProjectNameBinarySessions::valueAt($path, $record, null)) {
                continue;
            }
            $at = &$record;
            foreach (explode('.', $path) as $name) {
                $at = is_array($at) ? $at : [];
                $at = &$at[$name];
            }
            $at = $value ?? $named . '-' . $path;
            unset($at);
        }
        return $record;
    }

    // The record of another entity that an upload's own names, else the first there is.
    private static function beside(object $mock, string $entity, array $record): ?array
    {
        return $mock->recordOr($entity, $record[$entity . '_id'] ?? null);
    }

    // The call with which the model gives an upload up is the caller's own.
    private function ended(ProjectNameContext $ctx): void
    {
        $op = $ctx->op;
        [$session, $name] = self::sessionOf($ctx, $op->entity);
        $abort = $session['abort'] ?? null;
        if (null !== $abort && $op->name === $abort['op'] && !isset($abort['entity']) &&
            self::actionOf($ctx) === ($abort['action'] ?? null)) {
            $this->uploads[self::uploadKey($op->entity, ProjectNameParam::value($ctx, $ctx->point, $name))] = false;
        }
    }

    private function part(object $mock, ProjectNameContext $ctx, array $upload, array $fetchdef,
        callable $respond): array
    {
        ['record' => $record, 'session' => $session, 'index' => $index] = $upload;
        $part = $session['part'];
        $complete = $session['complete'] ?? null;
        $number = ($part['first'] ?? 1) + $index;
        $told = null === $complete && !isset($part['entity']) ? $record :
            ['id' => ProjectNamePlain::wireText($record['id'] ?? null) . '-' . $number];
        $told = self::filled($told, self::pathsIn($complete['item'] ?? []));
        $this->uploads[$upload['at']][$index] = ['record' => $told + ['number' => $number]];
        if ('link' === $part['bytes']['kind']) {
            [$told, $headers] = $mock->linked($ctx, $told);
        } else {
            $headers = $this->keep($mock, $upload, $mock->fileSent($fetchdef, $part['bytes']['field'] ?? null));
        }
        return $respond(200, $told, ['headers' => $headers]);
    }

    // The last part ends an upload that no operation completes.
    private function keep(object $mock, array $upload, array $sent): array
    {
        ['at' => $at, 'session' => $session, 'index' => $index, 'count' => $count] = $upload;
        $complete = $session['complete'] ?? null;
        $headers = [];
        foreach (self::pathsIn($complete['item'] ?? []) as $path) {
            if (str_starts_with($path, ProjectNameBinarySessions::HEADER)) {
                $headers[strtolower(substr($path, strlen(ProjectNameBinarySessions::HEADER)))] = $sent['etag'];
            }
        }
        $asked = $this->uploads[$at][$index]['record'] ?? [];
        $this->uploads[$at][$index] = ['data' => $sent['data'], 'record' => array_replace($asked, $headers)];
        if (null === $complete && $index + 1 === $count && $count === count($this->there($upload))) {
            $this->join($mock, $upload);
            unset($this->uploads[$at]);
        }
        return $headers;
    }

    private function complete(object $mock, array $upload, callable $respond): array
    {
        ['record' => $record, 'session' => $session, 'count' => $count] = $upload;
        $entity = $session['complete']['entity'] ?? null;
        $has = count($this->there($upload));
        $made = null === $entity ? $record : self::beside($mock, $entity, $record);
        if ($has < $count || null === $made) {
            return $respond(400, null, ['statusText' => $has < $count ?
                "The upload has {$has} of its {$count} parts" :
                "The mock has no {$entity} for the upload to go to"]);
        }
        $this->join($mock, $upload);
        $this->uploads[$upload['at']] = false;
        return $respond(200, $made);
    }

    // Gives the slot that the upload is for its file, where the mock has the record.
    private function join(object $mock, array $upload): void
    {
        ['entity' => $entity, 'record' => $record, 'session' => $session] = $upload;
        $slot = $session['slot'] ?? null;
        $to = $slot['entity'] ?? $entity;
        $made = $to === $entity ? $record : self::beside($mock, $to, $record);
        if (null !== $slot && null !== $made) {
            $mock->fill($to, ProjectNamePlain::wireText($made['id'] ?? null), $slot['action'] ?? '',
                implode('', array_column($this->there($upload), 'data')));
        }
    }
}
