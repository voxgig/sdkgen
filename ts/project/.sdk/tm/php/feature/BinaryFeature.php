<?php
declare(strict_types=1);

// ProjectName SDK binary feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/BinaryUtility.php';
require_once __DIR__ . '/../utility/Media.php';

// Moves an entity's bytes through its binary handle: ranges, conditional
// requests, verified downloads into memory or a plugin's sink, uploads from
// any source, progress and cancellation. Each call is one run of the
// entity's own operation. The plugins (stream, fs, digest) are read from the
// config's plugin table, never required here, so a trimmed one leaves
// nothing behind.
class ProjectNameBinaryFeature extends ProjectNameBaseFeature
{
    private const PROGRESS_INTERVAL = 0.1;
    private const DIGESTS = ['sha-512', 'sha-256'];
    private const DEFAULT_MAX_BUFFER = 16777216;

    private array $options = [];
    public array $plugins = [];
    private \WeakMap $mine;
    private \WeakMap $infos;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.1.0';
        $this->name = 'binary';
        $this->active = false;
        $this->mine = new \WeakMap();
        $this->infos = new \WeakMap();
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->options = $options;
        $this->active = true === ($options['active'] ?? null);
        $this->plugins = [];
        $table = method_exists('ProjectNameConfig', 'feature_plugins') ?
            ProjectNameConfig::feature_plugins($this->name) : [];
        foreach ($table as $plugin) {
            $this->plugins[$plugin['name']] = $plugin;
        }
        if ($this->active && property_exists($ctx->client, '_binary')) {
            $ctx->client->_binary = $this;
        }
    }

    // A source constructor of an active plugin, for the client's `binary()`.
    public function source(string $kind): ?callable
    {
        $plugin = 'stream' === $kind ? ($this->plugins['stream'] ?? null) :
            ('path' === $kind ? ($this->plugins['fs'] ?? null) : null);
        return null === $plugin ? null : $plugin['source'];
    }

    public function info(object $entity, string $slot): ?array
    {
        $found = isset($this->infos[$entity]) ? ($this->infos[$entity][$slot] ?? null) : null;
        return null === $found ? null : json_decode(json_encode($found), true);
    }

    // The name a server gives a file, made safe to join to a directory: its
    // base name, without control or reserved characters, never `.` or `..`.
    public static function safeName(mixed $name): ?string
    {
        if (!is_string($name) || !mb_check_encoding($name, 'UTF-8')) {
            return null;
        }
        $parts = preg_split('/[\\\\\/]/', $name);
        $base = (string)end($parts);
        $base = (string)preg_replace('/[\x00-\x1f\x7f:*?"<>|]/', '', $base);
        $base = (string)preg_replace('/[. ]+$/', '', $base);
        if ('' === trim(str_replace('.', '', $base))) {
            return null;
        }
        if (1 === preg_match('/^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)/i', $base)) {
            $base = '_' . $base;
        }
        while (255 < strlen($base)) {
            $base = mb_substr($base, 0, mb_strlen($base, 'UTF-8') - 1, 'UTF-8');
        }
        return $base;
    }

    // RFC 6266: an extended `filename*` wins over a plain `filename`.
    public static function dispositionName(string $header): ?string
    {
        if (1 === preg_match("/filename\\*\\s*=\\s*[^']*'[^']*'([^;]*)/i", $header, $ext)) {
            $named = self::safeName(rawurldecode(trim($ext[1])));
            if (null !== $named) {
                return $named;
            }
        }
        if (1 !== preg_match('/filename\s*=\s*(?:"((?:[^"\\\\]|\\\\.)*)"|([^;]*))/i', $header, $plain)) {
            return null;
        }
        return self::safeName(isset($plain[2]) ? trim($plain[2]) :
            preg_replace('/\\\\(.)/', '$1', $plain[1]));
    }

    // Digest fields: the strongest SHA-2 digest offered, if any.
    public static function offeredDigest(string $header): ?array
    {
        $found = [];
        foreach (explode(',', $header) as $item) {
            if (1 === preg_match('/^\s*([a-z0-9-]+)\s*=\s*:([A-Za-z0-9+\/=]*):\s*$/i', $item, $m)) {
                $found[strtolower($m[1])] = $m[2];
            }
        }
        foreach (self::DIGESTS as $alg) {
            if (isset($found[$alg])) {
                return ['algorithm' => $alg, 'value' => $found[$alg]];
            }
        }
        return null;
    }

    public static function essence(mixed $type): string
    {
        return strtolower(trim(explode(';', is_string($type) ? $type : '')[0]));
    }

    // A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
    public static function declaredType(mixed $point, string $answered): bool
    {
        $res = \Voxgig\Struct\Struct::getprop($point, 'response');
        $alts = \Voxgig\Struct\Struct::getprop($res, 'alternatives');
        $declared = [\Voxgig\Struct\Struct::getprop($res, 'media')];
        foreach (is_array($alts) ? $alts : [] as $alt) {
            $declared[] = \Voxgig\Struct\Struct::getprop($alt, 'media');
        }
        if ('' === $answered) {
            return false;
        }
        foreach ($declared as $media) {
            $media = self::essence($media);
            if ('' !== $media && ($media === $answered || '*/*' === $media ||
                (str_ends_with($media, '/*') && str_starts_with($answered, substr($media, 0, -1))))) {
                return true;
            }
        }
        return false;
    }

    public static function rangeHeader(array $range): string
    {
        return isset($range['last']) ? 'bytes=-' . $range['last'] :
            'bytes=' . $range['start'] . '-' . ($range['start'] + $range['length'] - 1);
    }

    public static function validRange(mixed $range): bool
    {
        $whole = fn ($n, int $min): bool => is_int($n) && $min <= $n;
        return is_array($range) && (
            ($whole($range['last'] ?? null, 1) && !isset($range['start']) && !isset($range['length'])) ||
            ($whole($range['start'] ?? null, 0) && $whole($range['length'] ?? null, 1) && !isset($range['last'])));
    }

    // Every chunk of a response body, as bytes: from its reader where it has one.
    public static function bodyChunks(?ProjectNameResponse $response): \Generator
    {
        $stream = $response?->stream;
        if (is_resource($stream)) {
            while (!feof($stream)) {
                $piece = fread($stream, 65536);
                if (false === $piece || '' === $piece) {
                    break;
                }
                yield $piece;
            }
        } elseif (is_iterable($stream)) {
            foreach ($stream as $chunk) {
                yield ProjectNameBinaryUtility::toBytes($chunk);
            }
        } elseif (null !== $response?->body) {
            yield ProjectNameBinaryUtility::toBytes($response->body);
        }
    }

    public static function cancelBody(?ProjectNameResponse $response): void
    {
        $reader = $response?->stream ?? $response?->body;
        if (is_resource($reader)) {
            @fclose($reader);
        } elseif (is_object($reader) && method_exists($reader, 'close')) {
            $reader->close();
        }
    }

    // A plain operation that moves bytes is held to the switches too; a
    // transfer of this feature's also gets its headers.
    public function PreRequest(ProjectNameContext $ctx): void
    {
        $transfer = $ctx->transfer;
        $way = $this->moves($ctx);
        if (null !== $way && false === ($this->options[$way] ?? null)) {
            $ctx->out['request'] = $this->denied($ctx, $way);
            return;
        }

        if (!is_object($transfer) || !isset($this->mine[$transfer]) || null === $ctx->spec) {
            return;
        }

        $headers = $ctx->spec->headers ?? [];
        $set = function (string $name, string $value) use (&$headers): void {
            foreach (array_keys($headers) as $key) {
                if ($name === strtolower((string)$key)) {
                    unset($headers[$key]);
                }
            }
            $headers[$name] = $value;
        };

        if ('read' === $transfer['direction']) {
            if (isset($transfer['range'])) {
                $set('range', self::rangeHeader($transfer['range']));
            }
            if (false !== ($this->options['identity'] ?? null)) {
                $set('accept-encoding', 'identity');
            }
        } elseif (isset($transfer['reprDigest'])) {
            $set('repr-digest', $transfer['reprDigest']);
        }
        if (isset($transfer['ifMatch'])) {
            $set('if-match', $transfer['ifMatch']);
        }
        if (isset($transfer['ifNoneMatch'])) {
            $set('if-none-match', $transfer['ifNoneMatch']);
        }
        $ctx->spec->headers = $headers;
    }

    // What an upload's answer says of the stored version.
    public function PreDone(ProjectNameContext $ctx): void
    {
        $transfer = $ctx->transfer;
        if (!is_object($transfer) || !isset($this->mine[$transfer]) || 'write' !== $transfer['direction']) {
            return;
        }
        $info = ['status' => $ctx->result?->status, 'size' => $transfer['count']];
        $etag = ProjectNameMedia::headerValue($ctx->result?->headers, 'etag');
        if ('' !== $etag) {
            $info['etag'] = $etag;
        }
        $transfer['status'] = $info['status'];
        $transfer['info'] = $info;
    }

    public function bytes(array $call, ?array $opts, ?array $ctrl): string
    {
        $transfer = $this->read($call, $opts, $ctrl, 'memory', function ($_ctx, $into) {
            $chunks = [];
            return [
                'write' => function (string $chunk) use (&$chunks): void { $chunks[] = $chunk; },
                'commit' => function () use (&$chunks, $into): void { $into['bytes'] = implode('', $chunks); },
                'abort' => function () use (&$chunks): void { $chunks = []; },
            ];
        });
        return (string)($transfer['bytes'] ?? '');
    }

    public function stream(array $call, ?array $opts, ?array $ctrl): mixed
    {
        $plugin = $this->pluginOf($call, 'stream', 'stream()');
        $transfer = $this->read($call, $opts, $ctrl, 'defer', null);
        $this->record($call, $transfer);
        return ($plugin['readable'])($transfer['chunks'] ?? new \EmptyIterator(), $transfer);
    }

    public function pipe(array $call, mixed $sink, ?array $opts, ?array $ctrl): mixed
    {
        $plugin = $this->pluginOf($call, 'stream', 'pipe()');
        $target = ($plugin['sink'])($this->root($call), $sink);
        $this->read($call, $opts, $ctrl, 'sink', fn () => $target);
        return $call['entity'];
    }

    public function save(array $call, mixed $path, ?array $opts, ?array $ctrl): mixed
    {
        $plugin = $this->pluginOf($call, 'fs', 'save()');
        $this->allowed($call);
        $file = ($plugin['target'])($this->root($call), $path, $opts);
        $this->read($call, $opts, $ctrl, 'sink', fn ($ctx) => ($plugin['sink'])($ctx, $file, $opts));
        return $call['entity'];
    }

    public function saveInto(array $call, mixed $dir, ?array $opts, ?array $ctrl): mixed
    {
        $plugin = $this->pluginOf($call, 'fs', 'saveInto()');
        $this->allowed($call);
        $into = ($plugin['directory'])($this->root($call), $dir);
        $this->read($call, $opts, $ctrl, 'sink', function ($ctx, $transfer) use ($plugin, $into, $opts) {
            $name = $transfer['info']['name'] ?? self::safeName($opts['name'] ?? null);
            if (null === $name) {
                throw $ctx->make_error('binary_path_refused', 'The server gave no usable file name, and ' .
                    'saveInto() was given none in its name option.');
            }
            $file = ($plugin['target'])($ctx, ($plugin['inside'])($ctx, $into, $name), $opts);
            return ($plugin['sink'])($ctx, $file, $opts);
        });
        return $call['entity'];
    }

    public function put(array $call, mixed $source, ?array $opts, ?array $ctrl): mixed
    {
        $this->allowed($call);
        $transfer = $this->makeTransfer($call, $opts, $ctrl);
        $transfer['total'] = ProjectNameBinaryUtility::isSource($source) ? $source->size() :
            (is_string($source) ? strlen($source) : null);

        if (null !== ($opts['digest'] ?? null)) {
            $transfer['reprDigest'] = $this->uploadDigest($call, $source, $opts['digest']);
        }

        $call['entity']->{$call['op']}(
            array_merge($call['select'], [ProjectNameMedia::RAW_BODY => $source]),
            array_merge($ctrl ?? [], ['transfer' => $transfer]));

        if (0 === $transfer['attempt']) {
            $transfer['attempt'] = 1;
            $transfer['count'] = $transfer['total'] ?? 0;
        }
        $this->finish($call, $transfer);
        return $call['entity'];
    }

    private function root(array $call): ProjectNameContext
    {
        return $call['entity']->get_client()->get_root_ctx();
    }

    private function moves(ProjectNameContext $ctx): ?string
    {
        $point = $ctx->point;
        $res = \Voxgig\Struct\Struct::getprop($point, 'response');
        if ('raw' === \Voxgig\Struct\Struct::getprop($res, 'kind') &&
            true === \Voxgig\Struct\Struct::getprop($res, 'binary') && null !== $ctx->transfer) {
            return 'read';
        }
        $body = \Voxgig\Struct\Struct::getprop($point, 'body');
        if (('raw' === \Voxgig\Struct\Struct::getprop($body, 'kind') &&
            true === \Voxgig\Struct\Struct::getprop($body, 'binary')) || !empty($ctx->sources)) {
            return 'write';
        }
        return null;
    }

    private function denied(ProjectNameContext $ctx, string $way): ProjectNameError
    {
        return $ctx->make_error('binary_denied', "This SDK's binary feature is set not to " .
            ('read' === $way ? 'download' : 'upload') . " bytes (option {$way}: false).");
    }

    private function allowed(array $call): void
    {
        if (false === ($this->options[$call['direction']] ?? null)) {
            throw $this->denied($this->root($call), $call['direction']);
        }
    }

    private function pluginOf(array $call, string $name, string $what): array
    {
        $plugin = $this->plugins[$name] ?? null;
        if (null === $plugin) {
            throw $this->root($call)->make_error('binary_feature_inactive', "{$what} needs the binary " .
                "feature's {$name} plugin, which this SDK does not have active.");
        }
        return $plugin;
    }

    private function makeTransfer(array $call, ?array $opts, ?array $ctrl): \ArrayObject
    {
        $transfer = new \ArrayObject([
            'slot' => $call['slot'],
            'direction' => $call['direction'],
            'count' => 0,
            'attempt' => 0,
        ]);
        foreach (['ifMatch', 'ifNoneMatch'] as $key) {
            if (is_string($opts[$key] ?? null)) {
                $transfer[$key] = $opts[$key];
            }
        }
        $progress = $ctrl['progress'] ?? null;
        $last = null;
        $transfer['tick'] = function (bool $final = false) use ($transfer, $progress, &$last): void {
            $now = microtime(true);
            if (!is_callable($progress) || (true !== $final && null !== $last &&
                $now - $last < self::PROGRESS_INTERVAL)) {
                return;
            }
            $last = $now;
            $progress([
                'slot' => $transfer['slot'], 'direction' => $transfer['direction'],
                'count' => $transfer['count'], 'total' => $transfer['total'] ?? null,
                'attempt' => $transfer['attempt'], 'restarted' => 1 < $transfer['attempt'],
            ]);
        };
        $this->mine[$transfer] = true;
        return $transfer;
    }

    private function read(array $call, ?array $opts, ?array $ctrl, string $mode, ?callable $sink): \ArrayObject
    {
        $this->allowed($call);
        $range = $opts['range'] ?? null;
        if (null !== $range && !self::validRange($range)) {
            throw $this->root($call)->make_error('binary_range_invalid', 'A range is { start, length } or ' .
                '{ last }, in whole bytes, with length and last at least 1.');
        }
        $transfer = $this->makeTransfer($call, $opts, $ctrl);
        if (null !== $range) {
            $transfer['range'] = $range;
        }
        $transfer['acceptWhole'] = true === ($opts['acceptWhole'] ?? null);
        $transfer['receive'] = fn ($ctx, $response) => $this->receive($ctx, $response, $transfer, $sink, $mode);

        $call['entity']->{$call['op']}($call['select'], array_merge($ctrl ?? [], ['transfer' => $transfer]));

        if ('defer' !== $mode) {
            $this->finish($call, $transfer);
        }
        return $transfer;
    }

    private function finish(array $call, \ArrayObject $transfer): void
    {
        ($transfer['tick'])(true);
        $this->record($call, $transfer);
    }

    private function record(array $call, \ArrayObject $transfer): void
    {
        if (!isset($transfer['info'])) {
            return;
        }
        $entity = $call['entity'];
        $slots = isset($this->infos[$entity]) ? $this->infos[$entity] : [];
        $slots[$call['slot']] = $transfer['info'];
        $this->infos[$entity] = $slots;
    }

    private function receive(ProjectNameContext $ctx, ?ProjectNameResponse $response, \ArrayObject $transfer,
        ?callable $sink, string $mode): void
    {
        try {
            $expect = $this->expected($ctx, $response, $transfer, $mode);
        } catch (\Throwable $err) {
            self::cancelBody($response);
            throw $err;
        }

        $chunks = $this->verified($ctx, $response, $transfer, $expect);
        if ('defer' === $mode || null === $sink) {
            $transfer['chunks'] = $chunks;
            $transfer['cancel'] = fn () => self::cancelBody($response);
            return;
        }

        try {
            $out = $sink($ctx, $transfer);
        } catch (\Throwable $err) {
            self::cancelBody($response);
            throw $err;
        }
        try {
            foreach ($chunks as $chunk) {
                ($out['write'])($chunk);
            }
            ($out['commit'])();
        } catch (\Throwable $err) {
            try {
                ($out['abort'])();
            } catch (\Throwable $_e) {
            }
            self::cancelBody($response);
            throw $err;
        }
    }

    // The checks an answer must pass before a byte of it is taken, and what
    // its body must then add up to.
    private function expected(ProjectNameContext $ctx, ?ProjectNameResponse $response, \ArrayObject $transfer,
        string $mode): array
    {
        $headers = $response?->headers;
        $value = fn (string $name): string => ProjectNameMedia::headerValue($headers, $name);
        $status = (int)($response?->status ?? 0);
        $info = ['status' => $status];
        $transfer['status'] = $status;

        $encoding = self::essence($value('content-encoding'));
        $encoded = '' !== $encoding && 'identity' !== $encoding;
        if ($encoded && false !== ($this->options['identity'] ?? null)) {
            $transfer['info'] = $info;
            throw $ctx->make_error('binary_type_unexpected', 'The server answered a file compressed ' .
                "(content-encoding {$encoding}), which a file transfer never decodes.");
        }

        $type = self::essence($value('content-type'));
        if (!self::declaredType($ctx->point, $type)) {
            $transfer['info'] = $info;
            throw $ctx->make_error('binary_type_unexpected', 'The server answered ' .
                ('' === $type ? 'no media type' : $type) . ' where the operation declares ' .
                self::essence(\Voxgig\Struct\Struct::getpath($ctx->point, 'response.media')) . '.');
        }
        $info['type'] = $type;

        $etag = $value('etag');
        if ('' !== $etag) {
            $info['etag'] = $etag;
        }
        $name = self::dispositionName($value('content-disposition'));
        if (null !== $name) {
            $info['name'] = $name;
        }

        $lengthText = trim($value('content-length'));
        $declared = 1 === preg_match('/^\d+$/D', $lengthText) && !$encoded ? (int)$lengthText : null;
        $length = $declared;
        $range = $transfer['range'] ?? null;

        if (206 === $status) {
            $m = null;
            $matched = 1 === preg_match('/^bytes\s+(\d+)-(\d+)\/(\d+|\*)$/iD', trim($value('content-range')), $m);
            $first = $matched ? (int)$m[1] : null;
            $lastbyte = $matched ? (int)$m[2] : null;
            $total = !$matched || '*' === $m[3] ? null : (int)$m[3];
            if (!$matched || null === $range) {
                $asked = false;
            } elseif (isset($range['last'])) {
                $asked = null === $total ? $lastbyte - $first + 1 <= $range['last'] :
                    $lastbyte === $total - 1 && $lastbyte - $first + 1 === min($range['last'], $total);
            } else {
                $asked = $first === $range['start'] && $first <= $lastbyte &&
                    ($lastbyte === $range['start'] + $range['length'] - 1 ||
                        (null !== $total && $lastbyte === $total - 1 &&
                            $lastbyte < $range['start'] + $range['length'] - 1));
            }
            if (!$asked) {
                $transfer['info'] = $info;
                throw $ctx->make_error('binary_truncated', null === $range ?
                    'The server answered part of a file where the whole was asked for.' :
                    'The server answered a range other than the one asked for (' .
                    str_replace('bytes=', '', self::rangeHeader($range)) . ').');
            }
            $length = $lastbyte - $first + 1;
            $info['range'] = ['start' => $first, 'end' => $lastbyte];
            if (null !== $total) {
                $info['range']['total'] = $total;
                $info['size'] = $total;
            }
        } elseif (null !== $range && true !== $transfer['acceptWhole']) {
            $transfer['info'] = $info;
            throw $ctx->make_error('binary_range_ignored', 'The server answered the whole file where a ' .
                'range was asked for; pass acceptWhole: true to take it.');
        } elseif (null !== $declared) {
            $info['size'] = $declared;
        }

        $transfer['total'] = $length;

        $memory = 'memory' === $mode;
        $max = $this->maxBuffer($ctx);
        if ($memory && null !== $length && $length > $max) {
            $transfer['info'] = $info;
            throw $ctx->make_error('binary_too_large', "response: body of {$length} bytes exceeds " .
                "maxBuffer ({$max} bytes)");
        }

        $offered = 206 === $status ? null : $value('repr-digest');
        $digest = self::offeredDigest($value('content-digest'));
        if (null === $digest && null !== $offered) {
            $digest = self::offeredDigest($offered);
        }
        if (null === $digest && true === ($this->options['requireDigest'] ?? null)) {
            $transfer['info'] = $info;
            throw $ctx->make_error('binary_digest_required', 'The server offered no SHA-256 or SHA-512 ' .
                'digest, and this SDK requires one (option requireDigest).');
        }
        if (null !== $digest) {
            if (!isset($this->plugins['digest']) && true === ($this->options['requireDigest'] ?? null)) {
                $transfer['info'] = $info;
                throw $ctx->make_error('binary_feature_inactive', 'A digest cannot be verified without the ' .
                    "binary feature's digest plugin, which this SDK does not have active.");
            }
            $info['digest'] = ['algorithm' => $digest['algorithm'], 'verified' => false];
        }
        $transfer['info'] = $info;

        return [
            'length' => $length,
            'cap' => $memory ? $max : (null === $length ? (int)($this->options['maxBytes'] ?? 1073741824) : null),
            'capName' => $memory ? 'maxBuffer' : 'maxBytes',
            'digest' => isset($this->plugins['digest']) ? $digest : null,
        ];
    }

    private function maxBuffer(ProjectNameContext $ctx): int
    {
        $val = $ctx->options['maxBuffer'] ?? null;
        return is_numeric($val) && 0 <= (float)$val ? (int)floor((float)$val) : self::DEFAULT_MAX_BUFFER;
    }

    // The body's chunks, counted and hashed as they pass; the last one fails
    // when the count or the digest is not what the answer declared.
    private function verified(ProjectNameContext $ctx, ?ProjectNameResponse $response, \ArrayObject $transfer,
        array $expect): \Generator
    {
        $digest = $expect['digest'];
        $hasher = null === $digest ? null : ($this->plugins['digest']['hasher'])($digest['algorithm']);
        $transfer['attempt'] = $transfer['attempt'] + 1;
        $transfer['count'] = 0;

        foreach (self::bodyChunks($response) as $chunk) {
            $transfer['count'] = $transfer['count'] + strlen($chunk);
            if (null !== $expect['length'] && $expect['length'] < $transfer['count']) {
                throw $ctx->make_error('binary_truncated', "The server sent more than the {$expect['length']} " .
                    'bytes it declared.');
            }
            if (null !== $expect['cap'] && $expect['cap'] < $transfer['count']) {
                throw $ctx->make_error('binary_too_large', "response: body is longer than {$expect['capName']} " .
                    "({$expect['cap']} bytes)");
            }
            if (null !== $hasher) {
                ($hasher['update'])($chunk);
            }
            ($transfer['tick'])(false);
            yield $chunk;
            // Checked before the next chunk is asked of the transport.
            ProjectNameBinaryUtility::cancelled($ctx);
        }

        if (null !== $expect['length'] && $transfer['count'] !== $expect['length']) {
            throw $ctx->make_error('binary_truncated', "The server sent {$transfer['count']} of the " .
                "{$expect['length']} bytes it declared.");
        }

        if (null !== $hasher) {
            if (($hasher['digest'])() !== $digest['value']) {
                throw $ctx->make_error('binary_digest_mismatch', "The file does not match its " .
                    "{$digest['algorithm']} digest.");
            }
            $info = $transfer['info'];
            $info['digest']['verified'] = true;
            $transfer['info'] = $info;
        }
    }

    private function uploadDigest(array $call, mixed $source, mixed $algorithm): string
    {
        $plugin = $this->pluginOf($call, 'digest', 'put() with a digest');
        $ctx = $this->root($call);
        if (!in_array($algorithm, self::DIGESTS, true)) {
            throw $ctx->make_error('binary_source_refused', 'A digest is sha-256 or sha-512.');
        }
        $src = ProjectNameBinaryUtility::isSource($source) ? $source :
            (is_string($source) ? ProjectNameBinary::bytes($source) : null);
        if (null === $src || !$src->replayable()) {
            throw $ctx->make_error('binary_source_refused', 'A digest is sent only for a source that can ' .
                'be read twice: bytes or a file.');
        }
        $hasher = ($plugin['hasher'])($algorithm);
        foreach ($src->open($ctx) as $chunk) {
            ($hasher['update'])($chunk);
        }
        return $algorithm . '=:' . ($hasher['digest'])() . ':';
    }
}
