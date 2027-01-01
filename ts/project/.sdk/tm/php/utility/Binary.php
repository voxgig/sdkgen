<?php
declare(strict_types=1);

// ProjectName SDK utility: binary

require_once __DIR__ . '/struct/Struct.php';
require_once __DIR__ . '/Media.php';

// What every source answers: its size when known, whether it can be read
// again for another attempt, and a fresh reader of its content. A source
// serialised anywhere is described, never copied, and never names a path.
abstract class ProjectNameBinarySourceBase implements \JsonSerializable
{
    public ?string $name = null;
    public ?string $type = null;

    /**
     * @param array<mixed> $opts
     */
    public function __construct(array $opts = [])
    {
        if (is_string($opts['name'] ?? null)) {
            $this->name = $opts['name'];
        }
        if (is_string($opts['type'] ?? null) && '' !== $opts['type']) {
            $this->type = $opts['type'];
        }
    }

    abstract public function kind(): string;

    /**
     * @return int|null
     */
    public function size(): ?int
    {
        return null;
    }

    /**
     * @return bool
     */
    public function replayable(): bool
    {
        return false;
    }

    // A source that is not replayable and has been read.
    /**
     * @return bool
     */
    public function spent(): bool
    {
        return false;
    }

    // Each chunk of the content for one attempt.
    abstract public function open(ProjectNameContext $ctx): iterable;

    // Each chunk of the content from an offset, for one attempt: the bytes
    // before it are read and dropped where a source has no better way.
    /**
     * @param ProjectNameContext $ctx
     * @param int $offset
     * @return iterable
     */
    public function openAt(ProjectNameContext $ctx, int $offset): iterable
    {
        $count = 0;
        foreach ($this->open($ctx) as $chunk) {
            $chunk = ProjectNameBinaryUtility::toBytes($chunk);
            $count += strlen($chunk);
            $skip = max(0, $offset - ($count - strlen($chunk)));
            if ($skip < strlen($chunk)) {
                yield 0 === $skip ? $chunk : substr($chunk, $skip);
            }
        }
    }

    /**
     * @return array<mixed>
     */
    public function jsonSerialize(): array
    {
        $desc = ['binary$' => $this->kind()];
        if (null !== $this->size()) {
            $desc['size'] = $this->size();
        }
        if (null !== $this->type) {
            $desc['type'] = $this->type;
        }
        return $desc;
    }

    /**
     * @return array<mixed>
     */
    public function __debugInfo(): array
    {
        return $this->jsonSerialize();
    }
}


// File content a caller hands the SDK, held as given. A PHP string is bytes
// already, so text is sent as the bytes it holds: nothing here reads a path.
class ProjectNameBinarySource extends ProjectNameBinarySourceBase
{
    public string $data;

    /**
     * @param string $data
     * @param array<mixed> $opts
     */
    public function __construct(string $data, array $opts = [])
    {
        parent::__construct($opts);
        $this->data = $data;
    }

    /**
     * @return string
     */
    public function kind(): string
    {
        return 'bytes';
    }

    /**
     * @return int|null
     */
    public function size(): ?int
    {
        return strlen($this->data);
    }

    /**
     * @return bool
     */
    public function replayable(): bool
    {
        return true;
    }

    /**
     * @param ProjectNameContext $ctx
     * @return iterable
     */
    public function open(ProjectNameContext $ctx): iterable
    {
        return $this->openAt($ctx, 0);
    }

    /**
     * @param ProjectNameContext $ctx
     * @param int $offset
     * @return iterable
     */
    public function openAt(ProjectNameContext $ctx, int $offset): iterable
    {
        yield 0 === $offset ? $this->data : substr($this->data, $offset);
    }
}


// The one source core builds. PHP has no platform blob: bytes and text are
// both strings, and any other value is sent as its text.
class ProjectNameBinary
{
    /**
     * @param string|resource $data
     * @param array<string, mixed> $opts
     * @return ProjectNameBinarySource
     */
    public static function bytes(mixed $data, array $opts = []): ProjectNameBinarySource
    {
        return new ProjectNameBinarySource(ProjectNameBinaryUtility::toBytes($data), $opts);
    }
}


// A client's source constructors, the file at a link, and the end of an upload
// session. Those beyond bytes belong to a plugin of the binary feature,
// reached through the client while it is active.
class ProjectNameBinaryMaker
{
    /**
     * @param mixed $client
     */
    public function __construct(private mixed $client)
    {
    }

    /**
     * @param string|resource $data
     * @param array<string, mixed> $opts
     * @return ProjectNameBinarySource
     */
    public function bytes(mixed $data, array $opts = []): ProjectNameBinarySource
    {
        return ProjectNameBinary::bytes($data, $opts);
    }

    /**
     * @param mixed $stream
     * @param array<mixed> $opts
     * @return ProjectNameBinarySourceBase
     */
    public function stream(mixed $stream, array $opts = []): ProjectNameBinarySourceBase
    {
        return $this->make('stream plugin', 'stream', $stream, $opts);
    }

    /**
     * @param mixed $path
     * @param array<mixed> $opts
     * @return ProjectNameBinarySourceBase
     */
    public function path(mixed $path, array $opts = []): ProjectNameBinarySourceBase
    {
        return $this->make('fs plugin', 'path', $path, $opts);
    }

    // A file at a URL the caller holds, moved as a slot handle moves an entity's.
    // `$opts`: method, headers, type, digest, expires, and session, the kind of
    // upload session that the URL opens (graph, google, tus or ietf).
    /**
     * @param string $url
     * @param array<string, mixed> $opts
     * @return mixed
     */
    public function link(string $url, array $opts = []): mixed
    {
        return $this->make('indirect plugin', 'link', $url, $opts);
    }

    // Ends the upload session that a slot's token names, with what it holds.
    /**
     * @param array<string, mixed>|object $token
     * @param array<string, mixed>|null $ctrl
     * @return void
     */
    public function abort(mixed $token, ?array $ctrl = null): void
    {
        $this->make('indirect plugin', 'abort', $token, $ctrl);
    }

    private function make(string $plugin, string $kind, mixed ...$args): mixed
    {
        $feature = $this->client->_binary;
        $source = null === $feature ? null : $feature->source($kind);
        if (null === $source) {
            throw $this->client->get_root_ctx()->make_error('binary_feature_inactive',
                "\$client->binary()->{$kind}() needs the binary feature's {$plugin}, which this SDK " .
                'does not have active.');
        }
        return $source($this->client->get_root_ctx(), ...$args);
    }
}


// A body that streams from its sources, read part by part per attempt. Only
// a source of the binary feature's plugins makes one.
class ProjectNameBodyPlan implements \JsonSerializable
{
    // What a source threw while the transport read it, which the transport
    // reports as its own failure.
    public ?\Throwable $failure = null;

    /**
     * @param array<mixed> $parts
     * @param string|null $type
     */
    public function __construct(public array $parts, public ?string $type = null)
    {
    }

    /**
     * @return int|null
     */
    public function size(): ?int
    {
        $size = 0;
        foreach ($this->parts as $part) {
            $n = $part instanceof ProjectNameBinarySourceBase ? $part->size() : strlen($part);
            if (null === $n) {
                return null;
            }
            $size += $n;
        }
        return $size;
    }

    /**
     * @return bool
     */
    public function replayable(): bool
    {
        foreach ($this->parts as $part) {
            if ($part instanceof ProjectNameBinarySourceBase && !$part->replayable()) {
                return false;
            }
        }
        return true;
    }

    /**
     * @return bool
     */
    public function spent(): bool
    {
        foreach ($this->parts as $part) {
            if ($part instanceof ProjectNameBinarySourceBase && $part->spent()) {
                return true;
            }
        }
        return false;
    }

    // A request that ended before its body was read whole lets its sources
    // go: a caller's stream is closed, a file closed.
    /**
     * @return void
     */
    public function release(): void
    {
        foreach ($this->parts as $part) {
            if (is_object($part) && method_exists($part, 'release')) {
                try {
                    $part->release();
                } catch (\Throwable $_e) {
                }
            }
        }
    }

    /**
     * @param ProjectNameContext $ctx
     * @return ProjectNameBodyReader
     */
    public function open(ProjectNameContext $ctx): ProjectNameBodyReader
    {
        return new ProjectNameBodyReader($this, $ctx);
    }

    /**
     * @return array<mixed>
     */
    public function jsonSerialize(): array
    {
        $desc = ['binary$' => 'stream'];
        if (null !== $this->size()) {
            $desc['size'] = $this->size();
        }
        if (null !== $this->type) {
            $desc['type'] = $this->type;
        }
        return $desc;
    }

    /**
     * @return array<mixed>
     */
    public function __debugInfo(): array
    {
        return $this->jsonSerialize();
    }
}


// One attempt's request body, read as the transport sends it, one part at a
// time and counted into the transfer.
class ProjectNameBodyReader implements \JsonSerializable
{
    // What its sources failed with.
    public ?\Throwable $failure = null;
    private int $at = 0;
    private ?\Iterator $reader = null;
    private string $pending = '';

    /**
     * @param ProjectNameBodyPlan $plan
     * @param ProjectNameContext $ctx
     */
    public function __construct(private ProjectNameBodyPlan $plan, private ProjectNameContext $ctx)
    {
        if (null !== $ctx->transfer) {
            $ctx->transfer['attempt'] = ($ctx->transfer['attempt'] ?? 0) + 1;
            $ctx->transfer['count'] = 0;
        }
    }

    // Up to $length bytes, '' at the end. A transport asks for no more than the
    // length it states, so the last of them go once the sources have ended.
    /**
     * @param int $length
     * @return string
     */
    public function read(int $length): string
    {
        while (strlen($this->pending) <= $length) {
            $chunk = $this->next();
            if (null === $chunk) {
                break;
            }
            $this->pending .= $chunk;
        }
        $out = substr($this->pending, 0, $length);
        $this->pending = (string)substr($this->pending, strlen($out));
        return $out;
    }

    /**
     * @return string
     */
    public function readAll(): string
    {
        $out = '';
        while (null !== ($chunk = $this->next())) {
            $out .= $chunk;
        }
        return $out;
    }

    private function next(): ?string
    {
        try {
            for (;;) {
                ProjectNameBinaryUtility::cancelled($this->ctx);
                if (null !== $this->reader) {
                    if ($this->reader->valid()) {
                        $chunk = ProjectNameBinaryUtility::toBytes($this->reader->current());
                        $this->reader->next();
                        $this->count(strlen($chunk));
                        return $chunk;
                    }
                    $this->reader = null;
                }
                if (count($this->plan->parts) <= $this->at) {
                    return null;
                }
                $part = $this->plan->parts[$this->at++];
                if ($part instanceof ProjectNameBinarySourceBase) {
                    $opened = $part->open($this->ctx);
                    $this->reader = $opened instanceof \Iterator ? $opened :
                        new \ArrayIterator(is_array($opened) ? $opened : iterator_to_array($opened, false));
                    $this->reader->rewind();
                } elseif ('' !== $part) {
                    return $part;
                }
            }
        } catch (\Throwable $err) {
            $this->failure = $this->plan->failure = $err;
            throw $err;
        }
    }

    // The bytes of its sources, and none of a form's own text.
    private function count(int $bytes): void
    {
        $transfer = $this->ctx->transfer;
        if (null !== $transfer) {
            $transfer['count'] = ($transfer['count'] ?? 0) + $bytes;
            $tick = $transfer['tick'] ?? null;
            // A report that fails is the caller's, never the body's.
            if (is_callable($tick)) {
                try {
                    $tick(false);
                } catch (\Throwable $_e) {
                }
            }
        }
    }

    /**
     * @return array<mixed>
     */
    public function jsonSerialize(): array
    {
        return $this->plan->jsonSerialize();
    }

    /**
     * @return array<mixed>
     */
    public function __debugInfo(): array
    {
        return $this->jsonSerialize();
    }
}


class ProjectNameBinaryUtility
{
    private const MAXDEPTH = 32;

    // A string cut to at most `max` bytes of UTF-8, never inside a character.
    /**
     * @param string $text
     * @param int $max
     * @return string
     */
    public static function cutUtf8(string $text, int $max): string
    {
        $out = '';
        foreach (mb_str_split($text, 1, 'UTF-8') as $char) {
            if ($max < strlen($out) + strlen($char)) {
                break;
            }
            $out .= $char;
        }
        return $out;
    }

    /**
     * @param mixed $value
     * @return bool
     */
    public static function isSource(mixed $value): bool
    {
        return $value instanceof ProjectNameBinarySourceBase;
    }

    // What a write was handed, as a source. Null for what is none, such as a bare
    // stream.
    /**
     * @param mixed $value
     * @return ProjectNameBinarySourceBase|null
     */
    public static function asSource(mixed $value): ?ProjectNameBinarySourceBase
    {
        return self::isSource($value) ? $value : (is_string($value) ? ProjectNameBinary::bytes($value) : null);
    }

    // A caller's cancellation: a callable answering true, checked between chunks.
    /**
     * @param ProjectNameContext $ctx
     * @return void
     */
    public static function cancelled(ProjectNameContext $ctx): void
    {
        $signal = $ctx->ctrl->signal ?? null;
        if (is_callable($signal) && true === (bool)$signal()) {
            throw $ctx->make_error('request_aborted', "request: aborted by the caller's signal");
        }
    }

    /**
     * @param mixed $value
     * @return bool
     */
    public static function isStream(mixed $value): bool
    {
        return is_resource($value);
    }

    /**
     * @param mixed $value
     * @return string
     */
    public static function toBytes(mixed $value): string
    {
        return is_string($value) ? $value : self::itemText($value);
    }

    // The dotted path of the first source anywhere in a value, or null.
    /**
     * @param mixed $value
     * @return string|null
     */
    public static function sourceIn(mixed $value): ?string
    {
        $seen = [];
        return self::sourceAt($value, '', 0, $seen);
    }

    // The path of the first source in a value, or null.
    private static function sourceAt(mixed $value, string $path, int $depth, array &$seen): ?string
    {
        if (self::MAXDEPTH <= $depth) {
            return null;
        }
        if (self::isSource($value)) {
            return $path;
        }
        if ($value instanceof \stdClass) {
            $id = spl_object_id($value);
            if (isset($seen[$id])) {
                return null;
            }
            $seen[$id] = true;
            $value = get_object_vars($value);
        }
        if (!is_array($value)) {
            return null;
        }
        foreach ($value as $key => $item) {
            if ((!is_array($item) && !is_object($item)) || ProjectNamePlain::settled($item)) {
                continue;
            }
            // An array has an identity only where it is held by reference.
            $id = is_array($item) ? \ReflectionReference::fromArrayElement($value, $key)?->getId() : null;
            if (null !== $id) {
                if (isset($seen[$id])) {
                    continue;
                }
                $seen[$id] = true;
            }
            $found = self::sourceAt($item, '' === $path ? (string)$key : $path . '.' . $key,
                $depth + 1, $seen);
            if (null !== $found) {
                return $found;
            }
        }
        return null;
    }

    // The data keys whose values are file content: a multipart or form
    // body's binary fields, and the whole of a raw body.
    /**
     * @param array<string, mixed>|null $point
     * @return list<string>
     */
    public static function binaryNames(mixed $point): array
    {
        $body = \Voxgig\Struct\Struct::getprop($point, 'body');
        $kind = \Voxgig\Struct\Struct::getprop($body, 'kind');
        if ('raw' === $kind) {
            return [ProjectNameMedia::RAW_BODY];
        }
        if ('multipart' !== $kind && 'form' !== $kind) {
            return [];
        }
        $names = [];
        $fields = \Voxgig\Struct\Struct::getprop($body, 'fields');
        foreach (is_array($fields) ? $fields : [] as $field) {
            if (is_array($field) && true === ($field['binary'] ?? null) && is_string($field['name'] ?? null)) {
                $names[] = $field['name'];
            }
        }
        return $names;
    }

    // Moves the values of binary fields out of the request data, before a
    // hook, a transform, validation or clean reads it. A source anywhere
    // else is refused, and a value in pieces is the list of them. Answers the
    // refusal, or null.
    /**
     * @param ProjectNameContext $ctx
     * @return ?ProjectNameError
     */
    public static function liftSources(ProjectNameContext $ctx): ?ProjectNameError
    {
        if (null !== $ctx->sources) {
            return null;
        }

        $lifted = [];
        $reqdata = $ctx->reqdata;
        foreach (self::binaryNames($ctx->point) as $name) {
            if (array_key_exists($name, $reqdata)) {
                $lifted[$name] = $reqdata[$name];
                unset($reqdata[$name]);
            }
        }
        if ([] !== ProjectNamePlain::inPieces($reqdata)) {
            $reqdata = ProjectNamePlain::plain($reqdata);
        }

        $seen = [];
        $stray = self::sourceAt($reqdata, '', 0, $seen) ?? self::sourceAt($ctx->reqmatch, '', 0, $seen);
        if (null !== $stray) {
            return $ctx->make_error('binary_source_refused', "A binary source was passed in \"{$stray}\", " .
                'which is not a field the operation declares binary.');
        }

        $ctx->reqdata = $reqdata;
        $ctx->sources = $lifted;
        return null;
    }

    // A response the model declares to be bytes is read only through the
    // entity's binary handle, never into its data.
    /**
     * @param ProjectNameContext $ctx
     * @return ?ProjectNameError
     */
    public static function bytesRefused(ProjectNameContext $ctx): ?ProjectNameError
    {
        $response = \Voxgig\Struct\Struct::getprop($ctx->point, 'response');
        if ('raw' !== \Voxgig\Struct\Struct::getprop($response, 'kind') ||
            true !== \Voxgig\Struct\Struct::getprop($response, 'binary') || null !== $ctx->ctrl->transfer) {
            return null;
        }
        $action = \Voxgig\Struct\Struct::getprop(\Voxgig\Struct\Struct::getprop($ctx->point, 'select'), '$action');
        $call = is_string($action) ? "binary('{$action}')" : 'binary()';
        return $ctx->make_error('binary_sink_required', "Operation \"{$ctx->op->name}\" on entity " .
            "\"{$ctx->op->entity}\" answers bytes, which never enter the entity's data: read them with " .
            "\$entity->{$call}->bytes().");
    }

    // A plain value as the text of a form pair or a multipart part.
    /**
     * @param mixed $value
     * @return string
     */
    public static function itemText(mixed $value): string
    {
        if (is_string($value)) {
            return $value;
        }
        if (is_bool($value)) {
            return $value ? 'true' : 'false';
        }
        if (is_int($value) || is_float($value)) {
            return ProjectNamePlain::wireText($value);
        }
        return (string)json_encode($value, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
    }

    // The names of the body's fields that go out in brackets.
    /**
     * @param array<string, mixed>|null $point
     * @return list<string>
     */
    public static function deepNames(mixed $point): array
    {
        $fields = \Voxgig\Struct\Struct::getprop(\Voxgig\Struct\Struct::getprop($point, 'body'), 'fields');
        return array_column(array_filter(is_array($fields) ? $fields : [],
            static fn (mixed $field): bool => 'deepObject' === \Voxgig\Struct\Struct::getprop($field, 'style')), 'name');
    }

    // Whether a value is a list or a map, and no content for a file slot.
    private static function holdsItems(mixed $value): bool
    {
        return ProjectNamePlain::isNode($value) && !self::isSource($value) && !ProjectNamePlain::readOnce($value);
    }

    // A value as the pairs that brackets send: a map's under each name, a
    // list's under [] where every item is plain, else under its position. A
    // null sends nothing.
    /**
     * @param string $name
     * @param mixed $value
     * @return list<array{0: string, 1: mixed}>
     */
    public static function deepPairs(string $name, mixed $value): array
    {
        if (null === $value) {
            return [];
        }
        if (!self::holdsItems($value)) {
            return [[$name, $value]];
        }
        $held = is_array($value) ? $value : get_object_vars($value);
        $bare = is_array($value) && array_is_list($value) && [] === array_filter($value, [self::class, 'holdsItems']);
        $pairs = [];
        foreach ($held as $key => $item) {
            array_push($pairs, ...self::deepPairs($name . '[' . ($bare ? '' : $key) . ']', $item));
        }
        return $pairs;
    }

    // The values a form or multipart body carries, in wire order: the fields
    // the model declares, in its order, then any other key of the data, in
    // code point order. A list repeats its field per item, or is one value
    // joined by the field's `join`; an absent or null value sends nothing.
    /**
     * @param mixed $body
     * @param mixed $data
     * @param array<string, mixed> $lifted
     * @return list<array<string, mixed>>
     */
    public static function bodyItems(mixed $body, mixed $data, array $lifted): array
    {
        $fields = [];
        $raw = \Voxgig\Struct\Struct::getprop($body, 'fields');
        foreach (is_array($raw) ? $raw : [] as $field) {
            if (is_array($field) && is_string($field['name'] ?? null)) {
                $fields[$field['name']] = $field;
            }
        }
        $plain = is_array($data) && !array_is_list($data) ? $data : [];

        $names = [];
        foreach (array_keys($fields) as $name) {
            if (array_key_exists($name, $plain) || array_key_exists($name, $lifted)) {
                $names[] = (string)$name;
            }
        }
        $rest = [];
        foreach (array_keys($plain) as $key) {
            if (!array_key_exists((string)$key, $fields)) {
                $rest[] = (string)$key;
            }
        }
        sort($rest, SORT_STRING);

        $items = [];
        foreach (array_merge($names, $rest) as $name) {
            $field = $fields[$name] ?? ['name' => $name];
            $value = array_key_exists($name, $lifted) ? $lifted[$name] : $plain[$name];
            $file = true === ($field['binary'] ?? null);
            if ('deepObject' === ($field['style'] ?? null)) {
                foreach (self::deepPairs($name, $value) as [$at, $item]) {
                    $items[] = ['name' => $at, 'field' => $field, 'value' => $item, 'binary' => $file];
                }
                continue;
            }
            if (null === $value) {
                continue;
            }
            if (is_array($value) && array_is_list($value)) {
                $present = array_values(array_filter($value, fn (mixed $item): bool => null !== $item));
                if (!$file && is_string($field['join'] ?? null)) {
                    $items[] = ['name' => $name, 'field' => $field, 'binary' => $file,
                        'value' => implode($field['join'], array_map([self::class, 'itemText'], $present))];
                } else {
                    foreach ($present as $item) {
                        $items[] = ['name' => $name, 'field' => $field, 'value' => $item, 'binary' => $file];
                    }
                }
            } else {
                $items[] = ['name' => $name, 'field' => $field, 'value' => $value, 'binary' => $file];
            }
        }
        return $items;
    }
}
