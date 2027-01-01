<?php
declare(strict_types=1);

// ProjectName SDK binary feature: the session-parts plugin

require_once __DIR__ . '/../../BinarySession.php';
require_once __DIR__ . '/PartsFar.php';
require_once __DIR__ . '/../../../../core/Control.php';
require_once __DIR__ . '/../../../../utility/Binary.php';
require_once __DIR__ . '/../../../../utility/Media.php';
require_once __DIR__ . '/../../../../utility/Option.php';
require_once __DIR__ . '/../../../../utility/Param.php';
require_once __DIR__ . '/../../../../utility/Plain.php';
require_once __DIR__ . '/../../../../utility/Transfer.php';

// What an upload in parts reads of its session, of its entity, and of an answer.
class ProjectNameBinaryParts
{
    // The answers after which the same request can succeed, beside a 5xx and none.
    private const PASSING = [408, 425, 429];
    private const HASHES = ['md5', 'sha1', 'sha256', 'sha512'];
    // The values that the model names in braces. One alone is sent as the number it is.
    private const BRACES = '/\{([A-Za-z0-9_]+)(:hex)?\}/';
    private const LONE = '/^\{(number|offset|size)\}\z/';
    private const ARGUMENTS = ['params', 'query', 'header', 'cookie'];

    // A count, which an API may state as text.
    public static function counted(mixed $value): ?int
    {
        if (is_string($value) && 1 === preg_match('/^0*(\d{1,16})\z/', $value, $digits)) {
            $value = (int)$digits[1];
        } elseif (is_float($value) && floor($value) === $value && abs($value) <= ProjectNameTransfer::MAX_SAFE) {
            $value = (int)$value;
        }
        return ProjectNameBinarySessions::whole($value) ? $value : null;
    }

    // a / b, rounded up.
    public static function times(int $a, int $b): int
    {
        return intdiv($a + $b - 1, $b);
    }

    private static function factOf(object $entity, ?string $name = null): array
    {
        $ctx = $entity->get_client()->get_root_ctx();
        return ProjectNameBinarySessions::entityFact($ctx, $name ?? $entity->get_name());
    }

    public static function sessionOf(object $entity): array
    {
        return self::factOf($entity)['session'];
    }

    // The endpoints of an operation, whichever entity has it.
    private static function pointsOf(object $entity, array $op): array
    {
        return self::factOf($entity, $op['entity'] ?? null)['op'][$op['op']]['points'] ?? [];
    }

    public static function argsOf(object $entity, array $op): array
    {
        $out = [];
        foreach (self::pointsOf($entity, $op) as $point) {
            if (($op['action'] ?? '') === ($point['select']['$action'] ?? '')) {
                foreach (self::ARGUMENTS as $kind) {
                    array_push($out, ...array_values($point['args'][$kind] ?? []));
                }
            }
        }
        return $out;
    }

    // The operations of an upload, and the plain load of its entity with what that requires.
    private static function operations(object $entity): array
    {
        $session = self::sessionOf($entity);
        $load = ['op' => 'load'];
        $load['args'] = array_column(array_filter(self::argsOf($entity, $load),
            fn (array $arg): bool => true === ($arg['reqd'] ?? null)), 'name');
        return array_values(array_filter([$session['part'] ?? null, $session['complete'] ?? null,
            $session['abort'] ?? null, $session['held'] ?? null, $load]));
    }

    // The paths of the values that operations take from the session's record.
    public static function recordPaths(array $ops): array
    {
        $fields = array_merge([], ...array_map(fn (array $op): array => array_values($op['fields'] ?? []),
            array_values($ops)));
        return array_values(array_filter($fields, fn (string $path): bool => !self::braced($path)));
    }

    // An entity's key: its name in a match, and its field in a record.
    public static function keyOf(object $entity): array
    {
        $key = self::factOf($entity)['id'] ?? [];
        return [$key['name'] ?? 'id', $key['field'] ?? $key['name'] ?? 'id'];
    }

    // The key of the record that an entity stands for, which its match names first.
    public static function recordKey(object $entity): mixed
    {
        [$name, $field] = self::keyOf($entity);
        foreach ([$entity->_match()[$name] ?? null, $entity->_data()[$field] ?? null] as $key) {
            if (is_scalar($key)) {
                return $key;
            }
        }
        return null;
    }

    // The record that an entity holds, unless its match names another.
    private static function recordOf(object $entity): mixed
    {
        $data = $entity->_data();
        $key = $data[self::keyOf($entity)[1]] ?? null;
        return !is_scalar($key) ||
            ProjectNamePlain::wireText($key) === ProjectNamePlain::wireText(self::recordKey($entity)) ? $data : null;
    }

    // The value at a path of the session's record, from the entity or else from what a
    // load told. A token holds each under the whole of its path.
    public static function recordValue(object $entity, string $path, mixed $told = null): mixed
    {
        $value = $path === self::keyOf($entity)[1] ? self::recordKey($entity) : null;
        foreach ([self::recordOf($entity), $told] as $record) {
            $value ??= $record[$path] ?? ProjectNameBinarySessions::valueAt($path, $record, null);
        }
        return $value;
    }

    // The size of each part that the API fixes, by a number or in the session's record.
    public static function fixedPart(object $entity, mixed $told = null): ?int
    {
        $part = self::sessionOf($entity)['size']['part'] ?? null;
        $size = self::counted(is_string($part) ? self::recordValue($entity, $part, $told) : $part);
        return ProjectNameBinarySessions::whole($size, 1) ? $size : null;
    }

    // The size of the parts that an upload has begun with, which the rest of it keeps.
    public static function begun(\ArrayObject $state): ?int
    {
        return true === ($state['resumed'] ?? null) || 0 < ($state['offset'] ?? 0) ? $state['part'] ?? null : null;
    }

    // Whether a call must give an argument, for each endpoint that takes one of that name.
    private static function argsNamed(object $entity, array $op, string $name): array
    {
        $named = array_filter(self::argsOf($entity, $op), fn (array $arg): bool => $name === ($arg['name'] ?? null));
        return array_map(fn (array $arg): bool => true === ($arg['reqd'] ?? null), $named);
    }

    // What the caller gave for an argument that the session leaves open. One that the
    // operation requires can also stand in the record, or in what opened the upload.
    public static function argOf(object $entity, \ArrayObject $state, array $op, string $name): mixed
    {
        if ($name === self::keyOf($entity)[0]) {
            return self::recordKey($entity);
        }
        $value = $entity->_match()[$name] ?? $state['given'][$name] ?? null;
        $required = self::argsNamed($entity, $op, $name);
        return $value ?? ([] === $required || in_array(true, $required, true) ?
            self::recordOf($entity)[$name] ?? $state['sent'][$name] ?? null : null);
    }

    public static function braced(string $text): bool
    {
        return 1 === preg_match(self::BRACES, $text);
    }

    public static function hashesIn(array $texts): array
    {
        preg_match_all(self::BRACES, implode(' ', $texts), $found);
        return array_values(array_intersect(self::HASHES, $found[1]));
    }

    public static function textsOf(mixed $item): array
    {
        return array_values((array)$item);
    }

    // What the braces of a text stand for: of one part, or of the whole file.
    public static function filled(string $text, array $values): mixed
    {
        if (1 === preg_match(self::LONE, $text, $lone)) {
            return $values[$lone[1]] ?? null;
        }
        return preg_replace_callback(self::BRACES, fn (array $found): string =>
            in_array($found[1], self::HASHES, true) ? ($values['sums'][$found[1]]['digest'])(isset($found[2])) :
                ProjectNamePlain::wireText($values[$found[1]] ?? null), $text);
    }

    // Whether another request can be answered otherwise: none answered this one, or
    // its answer says so.
    public static function passing(\Throwable $err): bool
    {
        $status = ProjectNameBinarySessions::statusOf($err);
        $code = $err instanceof ProjectNameError ? $err->sdk_code : '';
        return in_array($status, self::PASSING, true) || 500 <= $status ||
            ($status < 300 && 1 !== preg_match(ProjectNameBinarySessions::REFUSAL, $code));
    }

    // A value as it is compared: an entity tag without its quotes or its mark as weak.
    private static function plain(mixed $value): string
    {
        return !is_scalar($value) ? ProjectNameBinaryUtility::itemText($value) :
            (string)preg_replace(['/^W\//', '/^"(.*)"\z/s'], ['', '$1'], ProjectNamePlain::wireText($value));
    }

    private static function valuesIn(mixed $record): array
    {
        $out = [];
        foreach (is_array($record) ? $record : [] as $value) {
            array_push($out, self::plain($value), ...(self::isMap($value) ? self::valuesIn($value) : []));
        }
        return $out;
    }

    // An empty array is how php has an empty map.
    private static function isMap(mixed $value): bool
    {
        return is_array($value) && ([] === $value || !array_is_list($value));
    }

    // Whether a record of the API's own list is of the part that an entry names.
    public static function lists(mixed $record, mixed $entry): bool
    {
        $values = self::valuesIn($record);
        foreach (self::isMap($entry) ? $entry : [] as $name => $value) {
            if (null !== $value && (isset($record[$name]) ? self::plain($record[$name]) !== self::plain($value) :
                !in_array(self::plain($value), $values, true))) {
                return false;
            }
        }
        return self::isMap($entry) || in_array(self::plain($entry), $values, true);
    }

    // A record without its link, which is a secret that no receipt holds.
    public static function unlinked(object $entity, array $op, mixed $record): mixed
    {
        foreach (array_merge([], ...array_column(self::pointsOf($entity, $op), 'links')) as $link) {
            foreach (['url', 'expires', 'method', 'headers', 'fields', 'digest'] as $part) {
                foreach (self::textsOf($link[$part] ?? null) as $path) {
                    $record = self::without($record, explode('.', $path));
                }
            }
        }
        return $record;
    }

    private static function without(mixed $record, array $names): mixed
    {
        $name = array_shift($names);
        if (is_array($record) && isset($record[$name])) {
            if ([] === $names) {
                unset($record[$name]);
            } else {
                $record[$name] = self::without($record[$name], $names);
            }
        }
        return $record;
    }

    // The client's method for another entity has `_` after it where the client has one
    // of that name already.
    public static function instance(object $client, string $accessor): object
    {
        return method_exists($client, $accessor . '_') ? $client->{$accessor . '_'}() : $client->$accessor();
    }

    // An upload begins with a create, or goes on with the record that a load finds, and
    // its other operations take what either was given, but for the key of that call.
    public static function found(ProjectNameContext $ctx, \ArrayObject $state): \ArrayObject
    {
        $entity = $ctx->entity;
        $opname = $ctx->op?->name;
        if (!in_array($opname, ['create', 'load'], true) || isset($ctx->point['select']['$action'])) {
            return $state;
        }
        [$name, $field] = self::keyOf($entity);
        $key = \Voxgig\Struct\Struct::getprop($ctx->result->resdata, $field);
        $of = is_scalar($key) ? ProjectNamePlain::wireText($key) : null;
        $own = strtolower(ProjectNameBinarySessions::keyHeader($ctx));
        $given = $ctx->spec?->params ?? [];
        $keys = [];
        foreach (['query', 'header', 'cookie'] as $kind) {
            foreach (ProjectNameParam::callArgs($ctx, $kind) as [$arg, $wire, $value]) {
                $given[$arg] = is_scalar($value) ? $value : $given[$arg] ?? null;
                $keys += $own === strtolower($wire) ? [$arg => true] : [];
            }
        }
        $given = array_filter(array_diff_key($given, $keys), is_scalar(...));
        if ('create' === $opname) {
            // A match from before this create would name another record.
            if (null !== $of && isset($entity->_match()[$name])) {
                $entity->_hold($entity->_data(), array_replace($entity->_match(), [$name => $key]));
            }
            $sent = [];
            foreach (array_merge([], ...array_column(self::operations($entity), 'args')) as $arg) {
                $sent[$arg] = \Voxgig\Struct\Struct::getprop($ctx->reqdata, $arg);
            }
            return new \ArrayObject(['of' => $of, 'given' => $given, 'sent' => array_diff_key($sent, $keys)]);
        }
        if (null !== $of && isset($state['of']) && $of !== $state['of']) {
            return new \ArrayObject(['of' => $of, 'given' => $given]);
        }
        $state['of'] ??= $of;
        $state['given'] = array_replace($state['given'] ?? [], $given);
        return $state;
    }

    // The count of an upload is that of one record: an entity that stands for another
    // begins afresh.
    public static function stateOf(object $entity, \ArrayObject $state): \ArrayObject
    {
        $key = self::recordKey($entity);
        $of = null === $key ? null : ProjectNamePlain::wireText($key);
        if (null !== $of && isset($state['of']) && $of !== $state['of']) {
            return new \ArrayObject(['of' => $of]);
        }
        $state['of'] ??= $of;
        return $state;
    }

    // What another client needs to go on: all that the operations take from this entity.
    public static function token(object $entity, \ArrayObject $state): array
    {
        $ops = self::operations($entity);
        $key = self::recordKey($entity);
        $match = [];
        foreach ($ops as $op) {
            foreach ($op['args'] ?? [] as $name) {
                $match[$name] = self::argOf($entity, $state, $op, $name);
            }
        }
        foreach (self::recordPaths($ops) as $path) {
            $match[$path] = self::recordValue($entity, $path);
        }
        $match[self::keyOf($entity)[0]] = $key;
        $total = self::sessionOf($entity)['size']['total'] ?? null;
        return [['match' => array_filter(array_replace($match, $entity->match_get()), is_scalar(...)),
            'offset' => $state['offset'] ?? 0] + array_filter([
                'size' => $state['size'] ??
                    (null === $total ? null : self::counted(self::recordValue($entity, $total))),
                'sha256' => $state['sha256'] ?? null,
                'part' => $state['part'] ?? self::fixedPart($entity),
                'parts' => $state['parts'] ?? null,
            ], fn (mixed $value): bool => null !== $value), $key];
    }

    // The entity that a token stands for. Its match takes what found the upload alone, so
    // that a value of the record fills no argument that happens to have its name.
    public static function resume(object $entity, array $given, callable $invalid): array
    {
        ['offset' => $offset, 'size' => $size] = $given + ['size' => null];
        $part = $given['part'] ?? null;
        $parts = $given['parts'] ?? null;
        $listed = self::sessionOf($entity)['complete']['list'] ?? null;
        if (null !== $part && !ProjectNameBinarySessions::whole($part, 1)) {
            throw $invalid('holds a size of its parts that is no whole number above 0');
        }
        if (null === $part ? 0 < $offset : 0 !== $offset % $part && $offset !== $size) {
            throw $invalid('holds an offset that no part ends at');
        }
        if (null !== $parts && (!is_array($parts) || !array_is_list($parts) || in_array(null, $parts, true))) {
            throw $invalid('holds parts that are no list of what each was answered');
        }
        $sent = null === $part ? 0 : self::times($offset, $part);
        if (null === $parts ? 0 < $sent && null !== $listed :
            $sent !== count($parts) && !(0 === $size && null !== $part && 1 === count($parts))) {
            throw $invalid('holds another number of parts than its offset says');
        }

        $name = self::keyOf($entity)[0];
        $ops = self::operations($entity);
        $recorded = self::recordPaths($ops);
        foreach ($ops as $op) {
            array_push($recorded, ...array_filter($op['args'] ?? [],
                fn (string $arg): bool => [] === self::argsNamed($entity, $op, $arg)));
        }
        $fresh = $entity->make();
        $fresh->data_set($given['match']);
        $fresh->match_set(array_filter($given['match'], fn (int|string $arg): bool =>
            $name === (string)$arg || !in_array((string)$arg, $recorded, true), ARRAY_FILTER_USE_KEY));
        $state = new \ArrayObject(['offset' => $offset, 'size' => $size, 'sha256' => $given['sha256'] ?? null,
            'part' => $part, 'parts' => $parts, 'resumed' => true]);
        return [$fresh, self::stateOf($fresh, $state), self::recordKey($fresh)];
    }
}

// An entity whose upload goes in parts: each append is one part, run as an
// operation of its own, and the last is followed by the operation that
// completes the file.
class ProjectNameBinaryPartsWay extends ProjectNameBinarySessionWay
{
    private const MAX_BUFFER = 16777216;
    // The refusals of a completion that no list of parts explains.
    private const UNEXPLAINED = [401, 403, 404, 410];
    private const WRITES = ['create', 'update', 'patch'];

    public string $call = 'send()';
    public bool $signals = true;
    private array $session;
    private int $buffer;
    private int $size = 0;
    // The session's record as a load told it, for what the entity does not hold.
    private mixed $record = null;
    private bool $ready = false;
    // The hashes of the whole file, once the first append has begun them.
    private ?array $sums = null;
    // What the last call was to the upload, and what it was answered.
    private \ArrayObject $heard;
    private int $failures = 0;
    private bool $emptied = false;
    private ?object $last = null;
    // The parts that the API does not hold, and those of them that are still to go again.
    private array $lacked = [];
    private array $owed = [];

    public function __construct(private object $feature, private object $entity, private \ArrayObject $state,
        private ProjectNameBinarySourceBase $source, private \ArrayObject $transfer, private array $ctrl)
    {
        parent::__construct($entity->get_client()->get_root_ctx());
        $this->session = ProjectNameBinaryParts::sessionOf($entity);
        $this->buffer = ProjectNameTransfer::numericOption(
            ProjectNameOption::option($this->ctx, ProjectNameOption::entry('limit.buffer')), self::MAX_BUFFER);
        $this->heard = new \ArrayObject();
    }

    // How far the SDK itself has counted: no request asks the API for it.
    public function offset(): array
    {
        $sizes = $this->session['size'] ?? [];
        if (!$this->ready) {
            $this->plugins();
            $paths = ProjectNameBinaryParts::recordPaths(array_filter(
                [$this->session['part'], $this->session['complete'] ?? null]));
            if (null === ProjectNameBinaryParts::begun($this->state)) {
                $paths[] = $sizes['part'] ?? null;
            }
            if (null === $this->source->size() && !isset($this->state['size'])) {
                $paths[] = $sizes['total'] ?? null;
            }
            $this->reach(array_filter($paths, is_string(...)));
            $this->ready = true;
        }
        $total = isset($sizes['total']) ?
            ProjectNameBinaryParts::recordValue($this->entity, $sizes['total'], $this->record) : null;
        return ['offset' => $this->state['offset'] ?? 0, 'size' => ProjectNameBinaryParts::counted($total),
            'own' => true];
    }

    // The size of each part but the last: the token's, the one that the API fixes, or
    // one that its limits allow.
    public function cut(int $size, int $chunk): int
    {
        $part = ProjectNameBinaryParts::begun($this->state) ??
            ProjectNameBinaryParts::fixedPart($this->entity, $this->record) ?? $this->chosen($size, $chunk);
        if ($this->buffer < min($part, $size - ($this->state['offset'] ?? 0)) && !$this->source->replayable()) {
            throw $this->ctx->make_error('binary_source_refused', 'A stream is sent in parts that ' .
                ProjectNameOption::path('limit.buffer') . " ({$this->buffer} bytes) can hold, and each of this " .
                "upload has {$part}: raise it, or give a source that can be read again (bytes or a file).");
        }
        if (0 === $size && str_contains(implode(' ', $this->stated()), '{range}')) {
            throw $this->ctx->make_error('binary_source_refused', 'This upload states the range of each part, ' .
                'and an empty file has none.');
        }
        $this->size = $size;
        $this->state['part'] = $part;
        return $part;
    }

    public function append(object $cursor, int $offset, int $length, bool $final): array
    {
        $this->heard = new \ArrayObject();
        try {
            $this->sum($cursor, $offset);
            if (0 < $length || (0 === $this->size && !$this->emptied && [] === ($this->state['parts'] ?? []))) {
                $this->send($cursor, intdiv($offset, $this->state['part']));
            } elseif (!$cursor->again($offset)) {
                $cursor->hold($this->ctx, $offset, 0);
            }
            if ($final) {
                $this->finish($cursor);
            }
        } catch (\Exception $err) {
            // An engine \Error is a defect, never a failed append: it is not retried.
            return $this->failed($err);
        }
        return ['offset' => $offset + $length, 'complete' => $final];
    }

    // A failure that another request can mend goes to the loop, as does a session that
    // is gone. Any other ends the call, and the token stays as good as it was.
    private function failed(\Exception $err): array
    {
        $link = $err instanceof ProjectNameError && str_starts_with($err->sdk_code, 'binary_link_');
        $gone = !$link && in_array(ProjectNameBinarySessions::statusOf($err), [404, 410], true);
        if (true !== ($this->heard['sent'] ?? null) || !(ProjectNameBinaryParts::passing($err) || $gone)) {
            throw $err;
        }
        $this->failures++;
        return ['err' => $err, 'after' => $this->heard['headers']['retry-after'] ?? null];
    }

    // What the model says of one part, to its own operation and to the completion.
    private function stated(): array
    {
        return [...ProjectNameBinaryParts::textsOf($this->session['part']['fields'] ?? null),
            ...ProjectNameBinaryParts::textsOf($this->session['complete']['item'] ?? null)];
    }

    private function plugins(): void
    {
        $call = ['entity' => $this->entity];
        $whole = ProjectNameBinaryParts::textsOf($this->session['complete']['fields'] ?? null);
        if ([] !== ProjectNameBinaryParts::hashesIn([...$this->stated(), ...$whole])) {
            $this->feature->pluginOf($call, 'digest', 'An upload in parts that states a hash');
        }
        if ('link' === $this->session['part']['bytes']['kind']) {
            $this->feature->pluginOf($call, 'indirect', 'An upload whose parts go to a link');
        }
    }

    // Loads the session once where the entity lacks one of these values.
    private function reach(array $paths): void
    {
        $lacks = array_filter($paths, fn (string $path): bool =>
            null === ProjectNameBinaryParts::recordValue($this->entity, $path));
        if (true === ($this->session['loads'] ?? null) && [] !== $lacks) {
            $load = ['op' => 'load'];
            $load['args'] = array_column(ProjectNameBinaryParts::argsOf($this->entity, $load), 'name');
            $this->record = $this->ask('load', $this->args($load))->_data();
        }
    }

    private function chosen(int $size, int $chunk): int
    {
        $stated = $this->session['size'] ?? [];
        $multiple = $stated['multiple'] ?? 1;
        $least = max($stated['min'] ?? 1, isset($stated['count']) ?
            ProjectNameBinaryParts::times($size, $stated['count']) : 1, 1);
        $least = $multiple * ProjectNameBinaryParts::times($least, $multiple);
        $most = isset($stated['max']) ? $stated['max'] - $stated['max'] % $multiple : PHP_INT_MAX;
        if ($least <= $most) {
            return min($most, max($least, $chunk - $chunk % $multiple));
        }
        if ($size <= $stated['max']) {
            return max($size, 1);
        }
        $limits = [];
        foreach (['min' => ['at least ', ' bytes'], 'max' => ['at most ', ' bytes'],
            'multiple' => ['a multiple of ', ' bytes'], 'count' => ['at most ', ' of them']] as $name => $words) {
            if (isset($stated[$name])) {
                $limits[] = $words[0] . $stated[$name] . $words[1];
            }
        }
        throw $this->ctx->make_error('binary_source_refused', "No size of a part suits a file of {$size} bytes " .
            'here: this upload takes parts of ' . implode(', ', $limits) . '.');
    }

    private function checksums(array $names): array
    {
        $digest = $this->feature->plugins['digest'] ?? null;
        return array_combine($names, array_map(fn (string $name): array => ($digest['checksum'])($name), $names));
    }

    // Begins the hashes of the whole file, of which another call can have sent the first parts.
    private function sum(object $cursor, int $offset): void
    {
        if (null !== $this->sums) {
            return;
        }
        $names = ProjectNameBinaryParts::hashesIn(
            ProjectNameBinaryParts::textsOf($this->session['complete']['fields'] ?? null));
        $this->sums = $this->checksums($names);
        $cursor->taps = array_values($this->sums);
        if ([] !== $names && 0 < $offset) {
            foreach ($cursor->read($this->ctx, 0, $offset) as $_chunk) {
            }
        }
    }

    // Sends one part, from memory where it fits there. What it counts as it lands is
    // set at once, so that a token taken at any time is whole.
    private function send(object $cursor, int $index): void
    {
        $part = $this->session['part'];
        $each = $this->state['part'];
        $offset = $index * $each;
        $size = min($each, $this->size - $offset);
        $end = $offset + $size;
        $this->heard = new \ArrayObject();
        $piece = $this->buffer < $size ? $cursor->slice($offset, $size) :
            new ProjectNameBinarySource($cursor->hold($this->ctx, $offset, $size),
                ['name' => $this->source->name, 'type' => $this->source->type]);
        $sums = $this->checksums(ProjectNameBinaryParts::hashesIn($this->stated()));
        foreach ([] === $sums ? [] : $piece->open($this->ctx) as $chunk) {
            foreach ($sums as $sum) {
                ($sum['update'])($chunk);
            }
        }
        $number = ($part['first'] ?? 1) + $index;
        $values = ['number' => $number, 'offset' => $offset, 'size' => $size, 'sums' => $sums,
            'range' => "bytes {$offset}-" . ($end - 1) . "/{$this->size}"];
        $this->transfer['part'] = $number;
        $this->transfer['count'] = $this->state['offset'] ?? 0;
        $this->transfer['total'] = $this->size;
        $this->transfer['attempt'] = 1 + $this->failures;
        ($this->transfer['tick'])(true);

        $told = $this->ask('part', $this->args($part, $values), $piece, $index);
        $entry = isset($this->session['complete']['list']) ? $this->entry($values) : null;
        if (($this->state['offset'] ?? 0) < $end) {
            $digest = $cursor->settled($this->ctx, $end);
            $this->state['offset'] = $end;
            $this->state['sha256'] = $digest;
        }
        if (null !== $entry) {
            $this->state['parts'] = array_replace($this->state['parts'] ?? [], [$index => $entry]);
        }
        $this->transfer['part'] = null;
        $this->last = $told;
        $this->emptied = 0 === $this->size;
    }

    // What the completion will list of the part that has just been answered.
    private function entry(array $values): mixed
    {
        $item = $this->session['complete']['item'] ?? null;
        $record = $this->heard['record'] ?? null;
        $at = fn (string $path): mixed => (ProjectNameBinaryParts::braced($path) ?
            ProjectNameBinaryParts::filled($path, $values) :
            ProjectNameBinarySessions::valueAt($path, $record, $this->heard['headers'] ?? null)) ??
            throw ProjectNameBinarySessions::conflict($this->ctx, "answered part {$values['number']} without its " .
                "{$path}, which the completion lists");
        if (null !== $item) {
            return is_string($item) ? $at($item) : array_map($at, $item);
        }
        return null !== $record ? ProjectNameBinaryParts::unlinked($this->entity, $this->session['part'], $record) :
            throw ProjectNameBinarySessions::conflict($this->ctx, "answered part {$values['number']} without a " .
                'record, which the completion lists');
    }

    // What an operation is given: what found the upload, then what the model names.
    private function args(array $op, ?array $values = null): array
    {
        $args = [];
        foreach ($op['args'] ?? [] as $name) {
            $args[$name] = ProjectNameBinaryParts::argOf($this->entity, $this->state, $op, $name);
        }
        foreach ($op['fields'] ?? [] as $name => $text) {
            $value = null !== $values && ProjectNameBinaryParts::braced($text) ?
                ProjectNameBinaryParts::filled($text, $values) :
                ProjectNameBinaryParts::recordValue($this->entity, $text, $this->record);
            $texts = null !== $value && in_array((string)$name, $op['text'] ?? [], true);
            $args[$name] = ($texts ? ProjectNamePlain::wireText($value) : $value) ?? $args[$name] ?? null;
        }
        return array_filter($args, fn (mixed $value): bool => null !== $value);
    }

    // Runs an operation of the upload on an instance of its own, which the caller's
    // entity learns nothing from, and hears what it was answered.
    private function ask(string $role, array $args, ?ProjectNameBinarySourceBase $piece = null, ?int $index = null,
        ?array $paging = null): mixed
    {
        $op = $this->session[$role] ?? ['op' => $role];
        $told = isset($op['entity']) ?
            ProjectNameBinaryParts::instance($this->entity->get_client(), $op['accessor']) :
            ProjectNameBinarySessions::copyOf($this->entity);
        $select = isset($op['action']) ? ['$action' => $op['action']] : [];
        $this->heard = new \ArrayObject(['of' => ['entity' => $this->entity->get_name(),
            'key' => ProjectNameBinaryParts::recordKey($this->entity), 'role' => $role, 'index' => $index,
            'count' => $this->count()]]);
        $control = $this->control() + (null === $paging ? [] : ['paging' => $paging]);
        if (null === $piece) {
            $answer = $told->{$op['op']}(array_replace($args, $select), $control);
            return is_array($answer) ? $answer : $told;
        }
        $to = $this->session['part']['bytes'];
        $transfer = $this->feature->makeTransfer(['slot' => '', 'direction' => 'write'], null, null);
        $transfer['total'] = $piece->size();
        if ('link' === $to['kind']) {
            $filed = ['op' => in_array($op['op'], self::WRITES, true) ? $op['op'] : 'update',
                'action' => $op['action'] ?? ''];
            ($this->feature->plugins['indirect']['write'])($this->feature, [
                'entity' => $told, 'slot' => $to['slot'], 'op' => $op['op'], 'select' => $select,
                'direction' => 'write', 'filed' => $filed, 'parts' => true,
            ], $piece, ['args' => $args], $control, $transfer);
        } else {
            $body = 'raw' === $to['kind'] ? ProjectNameMedia::RAW_BODY : $to['field'];
            $told->{$op['op']}(array_replace($args, $select, [$body => $piece]), ['transfer' => $transfer] + $control);
        }
        return $told;
    }

    // How many parts the file has. An empty one is a part.
    private function count(): int
    {
        return max(1, ProjectNameBinaryParts::times($this->size, $this->state['part'] ?? 1));
    }

    private function control(): array
    {
        $passed = ProjectNameBinarySessions::innerCtrl($this->ctx, $this->ctrl);
        unset($passed['paging']);
        return [ProjectNameControl::HEARD => $this->heard] + $passed +
            (isset($this->ctrl['explain']) ? ['explain' => $this->ctrl['explain']] : []);
    }

    // The end of the upload: its completion where it has one, else its last part.
    private function finish(object $cursor): void
    {
        $complete = $this->session['complete'] ?? null;
        $told = null === $complete ? $this->last : null;
        while (null !== $complete && null === $told) {
            while ([] !== $this->owed) {
                $this->send($cursor, $this->owed[0]);
                array_shift($this->owed);
            }
            try {
                $told = $this->complete();
            } catch (\Exception $err) {
                $this->lack($cursor, $err);
            }
        }
        $ends = $complete ?? $this->session['part'];
        if (isset($ends['entity'])) {
            $this->state['answer'] = null === $complete ? true : $told;
            return;
        }
        if (null !== $told) {
            $key = ProjectNameBinaryParts::recordKey($this->entity);
            $name = ProjectNameBinaryParts::keyOf($this->entity)[0];
            $this->entity->_hold($told->_data(),
                array_replace($this->entity->_match(), null === $key ? [] : [$name => $key]));
        }
        $this->state['answer'] = true;
    }

    // An API that still puts the parts together says when to ask again.
    private function complete(): object
    {
        $complete = $this->session['complete'];
        $options = $this->feature->options()['session'] ?? null;
        $attempts = ProjectNameTransfer::numericOption(is_array($options) ? $options['attempts'] ?? null : null,
            ProjectNameBinarySessions::ATTEMPTS, 1);
        $args = array_replace($this->args($complete, ['size' => $this->size, 'sums' => $this->sums]),
            isset($complete['list']) ? [$complete['list'] => $this->state['parts'] ?? []] : []);
        for ($asked = 1;; $asked++) {
            $told = $this->ask('complete', $args);
            $wait = 202 !== ($this->heard['status'] ?? null) ? null : ProjectNameMedia::retryAfterMs(
                (string)($this->heard['headers']['retry-after'] ?? ''), microtime(true) * 1000);
            if (null === $wait) {
                return $told;
            }
            if ($attempts <= $asked) {
                $err = ProjectNameBinarySessions::conflict($this->ctx, 'holds every part, and the API still works ' .
                    'on them: send again later, with the token, to ask it once more');
                $err->status = $this->heard['status'];
                throw $err;
            }
            $this->feature->pause($this->ctx, $wait, $this->ctrl['signal'] ?? null);
        }
    }

    // A completion that was refused goes again after the parts that the API's own list
    // lacks. Without one, or where it lacks none, the refusal stands.
    private function lack(object $cursor, \Exception $refusal): void
    {
        $held = $this->session['held'] ?? null;
        $heard = $this->heard;
        $status = ProjectNameBinarySessions::statusOf($refusal);
        if ($status < 400 || 500 <= $status || ProjectNameBinaryParts::passing($refusal) ||
            in_array($status, self::UNEXPLAINED, true)) {
            throw $refusal;
        }
        if ([] !== $this->lacked) {
            throw $this->incomplete($refusal, 'also after they were sent again');
        }
        if (null === $held) {
            throw $refusal;
        }
        try {
            $records = $this->listed($held);
        } catch (\Exception $err) {
            if (true === ($this->heard['sent'] ?? null) && ProjectNameBinaryParts::passing($err)) {
                throw $err;
            }
            $this->heard = $heard;
            throw $refusal;
        }
        $first = $this->session['part']['first'] ?? 1;
        $entries = isset($this->session['complete']['list']) ? $this->state['parts'] :
            range($first, $first + $this->count() - 1);
        $lacked = array_keys(array_filter($entries, fn (mixed $entry): bool => [] === array_filter($records,
            fn (mixed $record): bool => ProjectNameBinaryParts::lists($record, $entry))));
        $this->heard = $heard;
        if ([] === $lacked) {
            throw $refusal;
        }
        $this->lacked = array_map(fn (int $index): int => $first + $index, $lacked);
        foreach ($lacked as $index) {
            if (!$cursor->again($index * $this->state['part'])) {
                throw $this->incomplete($refusal, 'and the source, a stream, cannot give them again');
            }
        }
        $this->owed = $lacked;
    }

    // The API's own list of the parts. Each page holds one at least, which bounds how
    // many are asked for.
    private function listed(array $held): array
    {
        $args = $this->args($held);
        $paging = [];
        $records = [];
        for ($asked = 0; $asked < $this->count(); $asked++) {
            $page = $this->ask('held', $args, paging: $paging);
            foreach (is_array($page) ? $page : [$page] as $one) {
                $records[] = $one->data_get();
            }
            $paging = ($this->heard['ctrl'] ?? null)?->paging ?? [];
            if (true !== ($paging['hasMore'] ?? null)) {
                break;
            }
        }
        return $records;
    }

    private function incomplete(\Exception $refusal, string $why): ProjectNameError
    {
        $status = ProjectNameBinarySessions::statusOf($refusal);
        $err = $this->ctx->make_error('binary_parts_incomplete', 'The API does not hold these parts of the upload: ' .
            implode(', ', $this->lacked) . ". It refused to complete it (HTTP {$status}), {$why}.");
        $err->cause = $refusal;
        $err->status = $status;
        return $err;
    }
}

class ProjectNameBinarySessionPartsPlugin
{
    public static function plugin(): array
    {
        return [
            'name' => 'session-parts',
            'dialect' => 'parts',
            'way' => fn (object $feature, object $entity, \ArrayObject $state, ProjectNameBinarySourceBase $source,
                \ArrayObject $transfer, array $ctrl): ProjectNameBinaryPartsWay =>
                new ProjectNameBinaryPartsWay($feature, $entity, $state, $source, $transfer, $ctrl),
            'found' => ProjectNameBinaryParts::found(...),
            'counted' => ProjectNameBinaryParts::stateOf(...),
            'token' => ProjectNameBinaryParts::token(...),
            'resume' => ProjectNameBinaryParts::resume(...),
            'far' => new ProjectNameBinaryPartsFar(),
        ];
    }
}
