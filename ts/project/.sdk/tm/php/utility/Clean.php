<?php
declare(strict_types=1);

// ProjectName SDK utility: clean

require_once __DIR__ . '/Media.php';
require_once __DIR__ . '/Ring.php';

// What a copy does not enter: the values it is within, and each it cut short,
// as the ways through many that all hold one another are countless.
final class ProjectNameSeen
{
    // By id, with the value itself, whose id is given again once it is let go.
    /** @var array<int|string, mixed> */
    public array $held = [];
    public int $cuts = 0;
}

// Everything that leaves the pipeline passes through clean: the error, the
// explain record, the printed context, and whatever a feature emits. Two
// layers: every registered secret VALUE (and its encoded forms) is replaced
// wherever it appears in a string, and every value under a sensitive KEY
// name is masked whatever it holds. Inside the pipeline data stays raw, so a
// hook can still read the header it must add to. Mirrors
// tm/ts/src/utility/CleanUtility.ts.
class ProjectNameClean
{
    private const MAXDEPTH = 32;
    private const CIRCULAR = '[circular]';

    // The key of what stands in for a body of bytes; its value is the kind.
    private const BINARY = 'binary$';

    // Clean a value on its way out. A string is redacted; a Throwable is
    // redacted IN PLACE (it is about to be thrown, and its identity matters
    // to the caller); anything else comes back as a masked plain-data copy.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $val
     * @return mixed a cleaned plain-data copy
     */
    public static function call(?ProjectNameContext $ctx, mixed $val): mixed
    {
        $cfg = self::config_of($ctx);

        if (false === $cfg->active) {
            return $val;
        }

        if (is_string($val)) {
            return self::clean_string($cfg, $val);
        }

        $bin = self::binary_bodies($ctx);

        if ($val instanceof \Throwable) {
            self::clean_throwable($cfg, $bin, $val);
            return $val;
        }

        return self::snapshot($cfg, $bin, $val, null, 0, new ProjectNameSeen());
    }

    // Register a secret value (clean_add). Idempotent; shorter than `min` is
    // not a secret the SDK can mask without blanking ordinary text.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $value
     * @return void
     */
    public static function add(?ProjectNameContext $ctx, mixed $value): void
    {
        $cfg = self::config_of($ctx);
        if (!is_string($value) || strlen($value) < $cfg->min) {
            return;
        }
        $changed = false;
        foreach (self::forms($value) as $form) {
            if (strlen($form) >= $cfg->min && !in_array($form, $cfg->values, true)) {
                $cfg->values[] = $form;
                $changed = true;
            }
        }
        if ($changed) {
            usort($cfg->values, function (string $a, string $b): int {
                return strlen($b) - strlen($a);
            });
        }
    }

    // Every scalar under a sensitive name, at any depth and of any shape: a
    // credential mistyped as a map or a number is still a credential, and
    // the validation error that rejects it quotes it. Under a credential's own
    // record, every scalar is one, whatever its key.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $val
     * @param bool $under
     * @return void
     */
    public static function add_sensitive(?ProjectNameContext $ctx, mixed $val, bool $under = false): void
    {
        $seen = [];
        self::walk_sensitive($ctx, $val, $under, 0, $seen);
    }

    private static function walk_sensitive(
        ?ProjectNameContext $ctx, mixed $val, bool $under, int $depth, array &$seen
    ): void {
        if (null === $val || self::MAXDEPTH <= $depth || $val instanceof \Closure) {
            return;
        }
        if (is_string($val) || is_int($val) || is_float($val)) {
            if ($under) {
                foreach ([(string)$val, \Voxgig\Struct\Struct::stringify($val), ProjectNamePlain::wireText($val)] as $text) {
                    self::add($ctx, $text);
                }
            }
            return;
        }
        if (is_object($val)) {
            $id = spl_object_id($val);
            if (in_array($id, $seen, true)) {
                return;
            }
            $seen[] = $id;
            $val = get_object_vars($val);
        }
        if (is_array($val)) {
            foreach ($val as $k => $v) {
                self::walk_sensitive($ctx, $v, $under || self::key($ctx, $k), $depth + 1, $seen);
            }
        }
    }

    // A feature's name is not a field name: only the sensitive names inside
    // its settings count, so `secrets` does not make every setting a secret.
    // The test feature's entity data holds no credential, and nor do rbac's
    // rules, keyed by entity and operation names.
    /**
     * @param ?ProjectNameContext $ctx
     * @param array<string, mixed> $opts
     * @return void
     */
    public static function add_options(?ProjectNameContext $ctx, array $opts): void
    {
        $feature = $opts['feature'] ?? null;
        unset($opts['feature']);
        self::add_sensitive($ctx, $opts);
        $feature = is_object($feature) ? get_object_vars($feature) : $feature;
        foreach (is_array($feature) ? $feature : [$feature] as $fname => $fopts) {
            self::add_sensitive($ctx, self::plain_settings($fopts, is_string($fname) ? $fname : null));
        }
    }

    private static function plain_settings(mixed $block, ?string $name): mixed
    {
        $block = is_object($block) ? get_object_vars($block) : $block;
        if (is_array($block)) {
            $name ??= is_string($block['name'] ?? null) ? $block['name'] : null;
            unset($block['entity']);
            if ('rbac' === $name) {
                unset($block['rules']);
            }
        }
        return $block;
    }

    // Whether `call` cleans for this context: off, it returns what it is given.
    /**
     * @param ?ProjectNameContext $ctx
     * @return bool
     */
    public static function active(?ProjectNameContext $ctx): bool
    {
        return false !== self::config_of($ctx)->active;
    }

    // Is this key name sensitive under the context's clean configuration?
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $key
     * @return bool
     */
    public static function key(?ProjectNameContext $ctx, mixed $key): bool
    {
        return self::sensitive_key(self::config_of($ctx), $key);
    }

    // The derived clean block make_options builds from the option spec. An
    // OBJECT, deliberately: every context copies the options array, and the
    // registry must be one shared, mutable thing for a feature to add to
    // after construction.
    /**
     * @param array<string, mixed>|\stdClass|null $cleanopts
     * @return \stdClass
     */
    public static function config(mixed $cleanopts): \stdClass
    {
        $opts = is_object($cleanopts) ? get_object_vars($cleanopts)
            : (is_array($cleanopts) ? $cleanopts : []);
        return (object)[
            'active' => ($opts['active'] ?? null) !== false,
            'keys' => self::clean_keys($opts['keys'] ?? null),
            'values' => [],
            'mask' => is_string($opts['mask'] ?? null) ? $opts['mask'] : '[redacted]',
            'hint' => self::count($opts['hint'] ?? null, 0),
            'min' => max(1, self::count($opts['min'] ?? null, 4)),
        ];
    }

    /**
     * @param mixed $values
     * @return list<string>
     */
    public static function clean_values(mixed $values): array
    {
        return is_array($values) ? array_values(array_filter($values, 'is_string')) : [];
    }

    // Each clean setting's default: the table's where the spec holds a type, else the spec's.
    /**
     * @return array<string, mixed>
     */
    public static function defaults(): array
    {
        require_once __DIR__ . '/Option.php';
        $out = [];
        foreach (['active', 'keys', 'values', 'mask', 'hint', 'min'] as $key) {
            $entry = ProjectNameOption::entry('clean.' . $key) ?? [];
            $out[$key] = array_key_exists('default', $entry) ? $entry['default']
                : ProjectNameOption::walk(ProjectNameSchema::optspec(), ProjectNameOption::path('clean.' . $key));
        }
        return $out;
    }

    // A context without a registry (make_error is reached with a bare one)
    // falls back to the schema defaults, read where the option records put
    // them, so nothing leaves raw for want of a constructor.
    private static function config_of(?ProjectNameContext $ctx): \stdClass
    {
        if (null !== $ctx && $ctx->cleancfg instanceof \stdClass) {
            return $ctx->cleancfg;
        }
        return self::config(self::defaults());
    }

    private static function normkey(mixed $key): string
    {
        return str_replace(['-', '_'], '', strtolower((string)$key));
    }

    // The names a list of keys gives, each as a key is compared.
    private static function clean_keys(mixed $keys): array
    {
        $out = [];
        foreach (self::clean_values($keys) as $key) {
            $nk = self::normkey($key);
            if ('' !== $nk) {
                $out[] = $nk;
            }
        }
        return $out;
    }

    private static function count(mixed $val, int $dflt): int
    {
        if (is_float($val) && is_finite($val) && floor($val) === $val) {
            $val = (int)$val;
        }
        return is_int($val) && 0 <= $val ? $val : $dflt;
    }

    // The encoded forms a value travels in: Basic and Bearer both carry
    // base64, a query credential is percent-encoded, and a JSON dump escapes
    // it.
    private static function forms(string $value): array
    {
        $out = [$value];
        $add = function (mixed $s) use (&$out): void {
            if (is_string($s) && '' !== $s && !in_array($s, $out, true)) {
                $out[] = $s;
            }
        };
        $add(base64_encode($value));
        $add(rawurlencode($value));
        $json = json_encode($value, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);
        if (is_string($json)) {
            $add(substr($json, 1, -1));
        }
        return $out;
    }

    private static function mask_value(\stdClass $cfg, string $value): string
    {
        if (0 < $cfg->hint && strlen($value) > 2 * $cfg->hint) {
            return $cfg->mask . substr($value, -$cfg->hint);
        }
        return $cfg->mask;
    }

    private static function clean_string(\stdClass $cfg, string $text): string
    {
        $out = $text;
        foreach ($cfg->values as $value) {
            if (is_string($value) && '' !== $value && str_contains($out, $value)) {
                $out = str_replace($value, self::mask_value($cfg, $value), $out);
            }
        }
        return $out;
    }

    private static function sensitive_key(\stdClass $cfg, mixed $key): bool
    {
        if (null === $key || is_int($key)) {
            return false;
        }
        $nk = self::normkey($key);
        foreach ($cfg->keys as $k) {
            if (str_contains($nk, $k)) {
                return true;
            }
        }
        return false;
    }

    // The request body of a point the model marks binary, an encoded body
    // that carries a file, and a response body that is bytes, each with its
    // type. A response read as text does
    // not say how many bytes it was, so it is not sized.
    private static function binary_bodies(?ProjectNameContext $ctx): array
    {
        if (null === $ctx) {
            return [];
        }
        // A string shorter than the registry accepts is not told from
        // ordinary text.
        $min = self::config_of($ctx)->min;
        $known = fn (array $vals): array => array_values(array_filter($vals,
            fn (mixed $v): bool => null !== $v && (!is_string($v) || $min <= strlen($v))));
        $bodies = [];

        $body = $ctx->point['body'] ?? null;
        if (is_array($body) && 'raw' === ($body['kind'] ?? null) && true === ($body['binary'] ?? null)) {
            $media = $body['media'] ?? null;
            $raw = $ctx->sources[ProjectNameMedia::RAW_BODY] ?? $ctx->reqdata[ProjectNameMedia::RAW_BODY] ?? null;
            $bodies[] = [
                'live' => $known([$ctx->spec?->body, $raw,
                    $raw instanceof ProjectNameBinarySource ? $raw->data : null]),
                'type' => is_string($media) ? $media : null,
                'sized' => true,
            ];
        }

        // An encoded multipart body, and a form body that carries a file.
        $kind = is_array($body) ? ($body['kind'] ?? null) : null;
        $files = is_array($body) && is_array($body['fields'] ?? null) && 0 < count(array_filter($body['fields'],
            fn (mixed $f): bool => is_array($f) && true === ($f['binary'] ?? null)));
        if ('multipart' === $kind || ('form' === $kind && $files)) {
            $type = ProjectNameMedia::headerValue($ctx->spec?->headers, 'content-type');
            $bodies[] = [
                'live' => $known([$ctx->spec?->body]),
                'type' => '' === $type ? null : $type,
                'sized' => true,
            ];
        }

        // What a binary handle read into memory travels in its transfer record.
        $read = null === $ctx->transfer ? null : ($ctx->transfer['bytes'] ?? null);
        if (is_string($read)) {
            $bodies[] = ['live' => $known([$read]), 'type' => null, 'sized' => true];
        }

        $response = $ctx->response ?? null;
        $type = ProjectNameMedia::headerValue($response?->headers, 'content-type');
        if (null !== $response && ProjectNameMedia::isBinaryResponse($ctx->point ?? null, $type)) {
            $text = $ctx->result?->text ?? null;
            $bodies[] = ['live' => $known([$response->body, $text]), 'type' => '' === $type ? null : $type,
                'sized' => false];
        }

        return array_values(array_filter($bodies, fn (array $bin): bool => 0 < count($bin['live'])));
    }

    // A closed stream is a stream still, which is_resource denies.
    private static function is_stream(mixed $val): bool
    {
        return is_resource($val) || 'resource (closed)' === gettype($val);
    }

    // Bytes are described, never copied (ADR-006): the kind, and the size and
    // media type where they are known. A string is bytes only as a live
    // body; a resource is read once, so a stream.
    private static function describe_binary(mixed $val, array $bins): ?array
    {
        $bin = null;
        foreach ($bins as $b) {
            if (in_array($val, $b['live'], true)) {
                $bin = $b;
                break;
            }
        }
        $desc = null;
        if (is_string($val)) {
            if (null !== $bin) {
                $desc = $bin['sized'] ? [self::BINARY => 'bytes', 'size' => strlen($val)] : [self::BINARY => 'bytes'];
            }
        } elseif (self::is_stream($val) || $val instanceof \Generator || $val instanceof \SplFileObject) {
            $desc = [self::BINARY => 'stream'];
        }
        if (null !== $desc && null !== $bin && null !== $bin['type']) {
            $desc['type'] = $bin['type'];
        }
        return $desc;
    }

    // A plain-data copy of what is about to leave: jsonSerialize is honoured
    // (a context serialises as its record), closures are dropped, cycles are
    // cut, and no live object is shared with the copy - masking the copy
    // must never mask the pipeline's own spec.
    private static function snapshot(
        \stdClass $cfg, array $bin, mixed $val, mixed $key, int $depth, ProjectNameSeen $seen, ?string $ref = null
    ): mixed {
        if (null === $val) {
            return null;
        }

        if (is_string($val)) {
            if (self::sensitive_key($cfg, $key)) {
                return self::mask_value($cfg, $val);
            }
            return self::describe_binary($val, $bin) ?? self::clean_string($cfg, $val);
        }

        if ($val instanceof \Closure) {
            return null;
        }

        if (!is_array($val) && !is_object($val)) {
            if (self::sensitive_key($cfg, $key)) {
                return $cfg->mask;
            }
            return self::describe_binary($val, $bin) ?? $val;
        }

        if (self::MAXDEPTH <= $depth || $val instanceof ProjectNameLoop) {
            return self::CIRCULAR;
        }

        if (self::sensitive_key($cfg, $key)) {
            return $cfg->mask;
        }

        $id = is_array($val) ? $ref : spl_object_id($val);
        if (null === $id) {
            return self::plain($cfg, $bin, $val, $depth, $seen);
        }

        $stream = is_array($val) ? null : self::describe_binary($val, $bin);
        if (null !== $stream) {
            return $stream;
        }

        if (isset($seen->held[$id])) {
            $seen->cuts++;
            return self::CIRCULAR;
        }

        $cuts = $seen->cuts;
        $seen->held[$id] = $val;
        try {
            if (is_array($val)) {
                return self::plain($cfg, $bin, $val, $depth, $seen);
            }

            if ($val instanceof \Throwable) {
                $out = [
                    'message' => self::clean_string($cfg, $val->getMessage()),
                    'stack' => self::clean_string($cfg, $val->getTraceAsString()),
                ];
                foreach (get_object_vars($val) as $k => $v) {
                    if (!($v instanceof \Closure)) {
                        $out[self::clean_name($cfg, $out, $k)] =
                            self::snapshot($cfg, $bin, $v, $k, $depth + 1, $seen);
                    }
                }
                return $out;
            }

            if ($val instanceof \JsonSerializable) {
                $json = $val->jsonSerialize();
                return $json === $val
                    ? self::plain($cfg, $bin, get_object_vars($val), $depth, $seen)
                    : self::snapshot($cfg, $bin, $json, $key, $depth + 1, $seen);
            }

            return self::plain($cfg, $bin, get_object_vars($val), $depth, $seen);
        } finally {
            if ($cuts === $seen->cuts) {
                unset($seen->held[$id]);
            }
        }
    }

    private static function plain(\stdClass $cfg, array $bin, array $val, int $depth, ProjectNameSeen $seen): array
    {
        $out = [];
        foreach ($val as $k => $v) {
            if (!($v instanceof \Closure)) {
                $out[self::clean_name($cfg, $out, $k)] =
                    self::snapshot($cfg, $bin, $v, $k, $depth + 1, $seen, ProjectNameRing::refOf($val, $k));
            }
        }
        return $out;
    }

    // A registered value used as a property name is masked like any other
    // string; names that mask alike take a counter, so none is lost.
    private static function clean_name(\stdClass $cfg, array|object $out, int|string $key): int|string
    {
        if (!is_string($key)) {
            return $key;
        }
        $name = self::clean_string($cfg, $key);
        $has = fn (string $n): bool => is_array($out) ? array_key_exists($n, $out) : property_exists($out, $n);
        if ($name === $key || !$has($name)) {
            return $name;
        }
        $i = 1;
        while ($has($name . '#' . $i)) {
            $i++;
        }
        return $name . '#' . $i;
    }

    // In place: the message, the public fields, and the trace arguments,
    // which hold every context the failing frames were handed. The previous
    // chain too, since var_export walks it.
    private static function clean_throwable(\stdClass $cfg, array $bin, \Throwable $top): void
    {
        $seen = [];
        for ($err = $top; null !== $err && !in_array(spl_object_id($err), $seen, true);
             $err = $err->getPrevious()) {
            $seen[] = spl_object_id($err);
            self::clean_one($cfg, $bin, $err);
        }
    }

    private static function clean_one(\stdClass $cfg, array $bin, \Throwable $err): void
    {
        $msg = self::clean_string($cfg, $err->getMessage());
        if ($msg !== $err->getMessage()) {
            self::rewrite($err, 'message', $msg);
        }

        // print_r and var_export show the protected code, a string for some
        // drivers.
        $code = $err->getCode();
        $cleancode = is_string($code) ? self::clean_string($cfg, $code) : $code;
        if ($cleancode !== $code) {
            self::rewrite($err, 'code', $cleancode);
        }

        // The base __toString caches its text, raw message and all.
        if ('' !== self::read($err, 'string')) {
            self::rewrite($err, 'string', '');
        }

        $trace = $err->getTrace();
        $stripped = false;
        foreach ($trace as $i => $frame) {
            if (is_array($frame) && array_key_exists('args', $frame)) {
                unset($trace[$i]['args']);
                $stripped = true;
            }
        }
        if ($stripped) {
            self::rewrite($err, 'trace', $trace);
        }

        foreach (get_object_vars($err) as $k => $raw) {
            $v = $raw;
            if (is_string($v)) {
                $v = self::sensitive_key($cfg, $k)
                    ? self::mask_value($cfg, $v) : self::clean_string($cfg, $v);
            } elseif ((is_array($v) || is_object($v) || self::is_stream($v)) && !($v instanceof \Closure)) {
                $v = self::snapshot($cfg, $bin, $v, $k, 1, new ProjectNameSeen());
            }
            $name = is_string($k) ? self::clean_string($cfg, $k) : $k;
            if ($name === $k) {
                if ($v !== $raw) {
                    $err->$k = $v;
                }
                continue;
            }
            // Only a dynamic property can carry a secret name. Re-adding it
            // may raise a deprecation a handler turns into an exception; the
            // raw name is gone either way.
            unset($err->$k);
            try {
                $err->{self::clean_name($cfg, $err, $k)} = $v;
            } catch (\Throwable $_e) {
            }
        }
    }

    private static function read(\Throwable $err, string $prop): mixed
    {
        $owner = $err instanceof \Exception ? \Exception::class : \Error::class;
        return (new \ReflectionProperty($owner, $prop))->getValue($err);
    }

    // Exception::$message and ::$trace cannot be assigned from outside, and
    // a closure cannot be bound to an internal class, so reflection is the
    // one door to cleaning a thrown error in place.
    private static function rewrite(\Throwable $err, string $prop, mixed $value): void
    {
        $owner = $err instanceof \Exception ? \Exception::class : \Error::class;
        $rp = new \ReflectionProperty($owner, $prop);
        $rp->setValue($err, $value);
    }

    // Whether a named value is a secret (clean_secret): by its name, or by a
    // registered value it holds. Answered with clean off too: a redirect
    // asks, not a diagnostic.
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $key
     * @param mixed $value
     * @return bool
     */
    public static function secret(?ProjectNameContext $ctx, mixed $key, mixed $value): bool
    {
        $cfg = self::config_of($ctx);
        if (self::sensitive_key($cfg, $key)) {
            return true;
        }
        if (is_string($value)) {
            foreach ($cfg->values as $v) {
                if (is_string($v) && '' !== $v && str_contains($value, $v)) {
                    return true;
                }
            }
        }
        return false;
    }
}
