<?php
declare(strict_types=1);

// ProjectName SDK binary feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/Binary.php';
require_once __DIR__ . '/../utility/Media.php';
require_once __DIR__ . '/../utility/Transfer.php';
require_once __DIR__ . '/../utility/Option.php';
require_once __DIR__ . '/binary/BinarySession.php';

// Moves an entity's bytes through its binary handle: ranges, conditional
// requests, verified downloads into memory or a plugin's sink, uploads from
// any source, progress and cancellation. Each call is one run of the
// entity's own operation. The plugins (stream, fs, digest, resume and the
// session dialects) are read from the config's plugin table, never required
// here, so a trimmed one leaves nothing behind. An upload session's driver is
// the feature's own.
class ProjectNameBinaryFeature extends ProjectNameBaseFeature
{
    private const PROGRESS_INTERVAL = 0.1;
    private const ATTEMPTS = 5;
    private const DIGESTS = ['sha-512', 'sha-256'];
    private const DIGEST_VALUE =
        '/^:(?:[A-Za-z0-9+\/]{4})*(?:[A-Za-z0-9+\/]{2}==|[A-Za-z0-9+\/]{3}=|[A-Za-z0-9+\/]{4}):$/D';
    private const MAX_BUFFER = 16777216;
    private const MAX_BYTES = 1073741824;
    // Controls (C0, C1), line and paragraph separators, format characters
    // (the bidirectional and zero-width ones among them), and the characters
    // a file system reserves.
    private const UNSAFE_NAME = '/[\x{0000}-\x{001f}\x{007f}-\x{009f}\x{2028}\x{2029}\p{Cf}:*?"<>|]/u';

    private array $options = [];
    public array $plugins = [];
    private \WeakMap $mine;
    private \WeakMap $infos;
    private \WeakMap $tokens;
    // The holder of each upload session at a link, by its URL.
    private array $open = [];
    public readonly ProjectNameBinarySessions $sessions;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.1.0';
        $this->name = 'binary';
        $this->active = false;
        $this->mine = new \WeakMap();
        $this->infos = new \WeakMap();
        $this->tokens = new \WeakMap();
        $this->sessions = new ProjectNameBinarySessions($this);
    }

    // An upload session entity's driver: send(), token() and resume().
    public function session(object $entity, array $def): array
    {
        return $this->sessions->driver($entity, $def);
    }

    public function options(): array
    {
        return $this->options;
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

    // What an active plugin adds to the client's `binary()`.
    public function source(string $kind): ?callable
    {
        $name = ['stream' => 'stream', 'path' => 'fs', 'link' => 'indirect', 'abort' => 'indirect'][$kind] ?? '';
        return $this->plugins[$name]['abort' === $kind ? 'abort' : 'source'] ?? null;
    }

    // How an upload session at a link is spoken, where this SDK has its dialect.
    public function spoken(mixed $dialect): ?array
    {
        return $this->plugins[ProjectNameBinarySessions::plugin($dialect) ?? '']['link'] ?? null;
    }

    public function info(object $entity, string $slot): ?array
    {
        $found = isset($this->infos[$entity]) ? ($this->infos[$entity][$slot] ?? null) : null;
        return null === $found ? null : json_decode(json_encode($found), true);
    }

    public function token(object $entity, string $slot): ?array
    {
        $held = isset($this->tokens[$entity]) ? ($this->tokens[$entity][$slot] ?? null) : null;
        $token = $held['kept']->token ?? null;
        return null === $token ? null : array_merge($token, $held['own']);
    }

    // The slot's last kept partial, a convenience: the call that kept it also
    // has it on its error. Each slot that keeps the same upload session shares
    // its holder, and what ends the session empties that; `$own` is what of a
    // token is this slot's, whoever filled the holder.
    public function keepToken(object $entity, string $slot, array $token, ?\stdClass $kept = null,
        array $own = []): void
    {
        $kept ??= new \stdClass();
        $kept->token = $token;
        $slots = isset($this->tokens[$entity]) ? $this->tokens[$entity] : [];
        $slots[$slot] = ['kept' => $kept, 'own' => $own];
        $this->tokens[$entity] = $slots;
    }

    // An upload session's token, which its URL alone finds again. One that is
    // `$begun`, so of bytes that this call has not sent, gives way to any that is
    // there, which may hold their digest. A holder that no slot has any more is
    // let go as the next session opens.
    public function keepSession(object $entity, string $slot, array $token, bool $begun = false): void
    {
        $kept = ($this->open[$token['url']] ?? null)?->get();
        if (null === $kept) {
            $this->open = array_filter($this->open, fn (\WeakReference $held) => null !== $held->get());
            $kept = new \stdClass();
            $this->open[$token['url']] = \WeakReference::create($kept);
        }
        $own = array_intersect_key($token, array_flip(['entity', 'slot', 'match', 'completes']));
        $this->keepToken($entity, $slot, $begun ? ($kept->token ?? $token) : $token, $kept, $own);
    }

    public function dropSession(string $url): void
    {
        $kept = ($this->open[$url] ?? null)?->get();
        unset($this->open[$url]);
        if (null !== $kept) {
            $kept->token = null;
        }
    }

    // A call forgets the slot's token only when it is that call's own partial.
    public function dropToken(object $entity, string $slot, string $part): void
    {
        if (!isset($this->tokens[$entity])) {
            return;
        }
        $slots = $this->tokens[$entity];
        if (($slots[$slot]['kept']->token['part'] ?? null) === $part) {
            unset($slots[$slot]);
            $this->tokens[$entity] = $slots;
        }
    }

    // What the resume plugin's loop needs of this module.
    private static function resumeEnv(): array
    {
        return [
            'bodyChunks' => fn (?ProjectNameResponse $res): \Generator => self::bodyChunks($res),
            'cancelBody' => fn (?ProjectNameResponse $res) => self::cancelBody($res),
            'offeredDigest' => fn (string $header): ?array => self::offeredDigest($header),
            'headerValue' => fn (mixed $headers, string $name): string => ProjectNameMedia::headerValue($headers, $name),
        ];
    }

    // The name a server gives a file, made safe to join to a directory: its
    // base name, without control or reserved characters, never a dotfile,
    // `.` or `..`.
    public static function safeName(mixed $name): ?string
    {
        if (!is_string($name) || !mb_check_encoding($name, 'UTF-8')) {
            return null;
        }
        $parts = preg_split('/[\\\\\/]/', $name);
        $base = (string)end($parts);
        $base = (string)preg_replace(self::UNSAFE_NAME, '', $base);
        $base = (string)preg_replace('/^\.+/', '', $base);
        $base = (string)preg_replace('/[. ]+$/D', '', $base);
        if ('' === (string)preg_replace('/[\s.]/u', '', $base)) {
            return null;
        }
        if (1 === preg_match('/^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)/i', $base)) {
            $base = '_' . $base;
        }
        return ProjectNameBinaryUtility::cutUtf8($base, 255);
    }

    // The parameters after a Content-Disposition type, by lowercased name:
    // each value a token or a quoted string, so a quoted value never holds a
    // parameter. The first of a repeated name counts.
    public static function dispositionParams(string $header): array
    {
        $params = [];
        $len = strlen($header);
        $at = strpos($header, ';');
        while (false !== $at) {
            $eq = strpos($header, '=', $at + 1);
            $semi = strpos($header, ';', $at + 1);
            if (false === $eq) {
                break;
            }
            if (false !== $semi && $semi < $eq) {
                $at = $semi;
                continue;
            }
            $name = strtolower(trim(substr($header, $at + 1, $eq - $at - 1)));
            $i = $eq + 1;
            while ($i < $len && (' ' === $header[$i] || "\t" === $header[$i])) {
                $i++;
            }
            $value = '';
            if ($i < $len && '"' === $header[$i]) {
                for ($i++; $i < $len && '"' !== $header[$i]; $i++) {
                    if ('\\' === $header[$i] && $i + 1 < $len) {
                        $i++;
                    }
                    $value .= $header[$i];
                }
                $at = $i < $len ? strpos($header, ';', $i) : false;
            } else {
                $at = $i < $len ? strpos($header, ';', $i) : false;
                $value = trim(false === $at ? substr($header, $i) : substr($header, $i, $at - $i));
            }
            if (!array_key_exists($name, $params)) {
                $params[$name] = $value;
            }
        }
        return $params;
    }

    // RFC 6266: an extended `filename*` wins over a plain `filename`. An
    // extended value that does not decode to UTF-8 is no name.
    public static function dispositionName(string $header): ?string
    {
        $params = self::dispositionParams($header);
        if (1 === preg_match("/^utf-8'[^']*'(.*)$/isD", $params['filename*'] ?? '', $ext) &&
            1 !== preg_match('/%(?![0-9A-Fa-f]{2})/', $ext[1])) {
            $decoded = rawurldecode($ext[1]);
            if (mb_check_encoding($decoded, 'UTF-8')) {
                return self::safeName($decoded);
            }
        }
        return self::safeName($params['filename'] ?? null);
    }

    // Digest fields: the strongest SHA-2 digest offered, if any. An offered
    // SHA-2 value that is not `:<base64>:` fails closed: it is answered as
    // invalid, never as no digest. The last of a repeated key counts.
    public static function offeredDigest(string $header): ?array
    {
        $found = [];
        foreach (explode(',', $header) as $item) {
            if (1 === preg_match('/^\s*([a-z0-9-]+)\s*=\s*(.*?)\s*$/isD', $item, $m)) {
                $found[strtolower($m[1])] = $m[2];
            }
        }
        $offered = array_values(array_filter(self::DIGESTS, fn ($alg) => array_key_exists($alg, $found)));
        foreach ($offered as $alg) {
            if (1 !== preg_match(self::DIGEST_VALUE, (string)$found[$alg])) {
                return ['algorithm' => $alg, 'value' => '', 'invalid' => true];
            }
        }
        if ([] === $offered) {
            return null;
        }
        return ['algorithm' => $offered[0], 'value' => substr($found[$offered[0]], 1, -1)];
    }

    public static function rangeHeader(array $range): string
    {
        return isset($range['last']) ? 'bytes=-' . $range['last'] :
            'bytes=' . $range['start'] . '-' . ($range['start'] + $range['length'] - 1);
    }

    public static function validRange(mixed $range): bool
    {
        $safe = ProjectNameTransfer::MAX_SAFE;
        $whole = fn ($n, int $min): bool => is_int($n) && $min <= $n && $n <= $safe;
        return is_array($range) && (
            ($whole($range['last'] ?? null, 1) && !isset($range['start']) && !isset($range['length'])) ||
            ($whole($range['start'] ?? null, 0) && $whole($range['length'] ?? null, 1) && !isset($range['last']) &&
                $range['start'] <= $safe - $range['length'] + 1));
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

    // A stream() completes its operation before it is read, so a failure
    // while it is read takes the operation's prefix here, as any other
    // call's does.
    public static function reported(ProjectNameContext $ctx, iterable $chunks): \Generator
    {
        try {
            yield from $chunks;
        } catch (ProjectNameError $err) {
            $name = (string)($ctx->op?->name ?? '');
            $prefix = 'ProjectNameSDK: ' . ('' === $name || '_' === $name ? 'unknown operation' : $name) . ': ';
            if (str_starts_with($err->msg, $prefix)) {
                throw $err;
            }
            $out = new ProjectNameError($err->sdk_code, $prefix . $err->msg);
            $out->status = $err->status;
            $out->cause = $err->cause;
            throw $out;
        }
    }

    // An upload whose body went from memory counts its bytes as sent once
    // the answer arrives, before anything records the count.
    private static function sent(\ArrayObject $transfer): void
    {
        if (0 === $transfer['attempt']) {
            $transfer['attempt'] = 1;
            $transfer['count'] = $transfer['total'] ?? 0;
        }
    }

    // A plain operation that moves bytes is held to the switches too; a
    // transfer of this feature's also gets its headers. By a link, those of the
    // file are the leg's, and this request is only the one that asks for it.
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

        foreach ($transfer['session']['headers'] ?? [] as $name => $value) {
            $set(strtolower((string)$name), (string)$value);
        }

        if ('link' === ($transfer['via'] ?? null)) {
            ($transfer['before'])($ctx);
        } elseif ('read' === $transfer['direction']) {
            foreach ($this->fileHeaders($transfer) as $name => $value) {
                $set($name, $value);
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

    // What a request for a file asks of it: a part, unchanged, uncoded.
    public function fileHeaders(\ArrayObject $transfer): array
    {
        $headers = [];
        if (isset($transfer['range'])) {
            $headers['range'] = self::rangeHeader($transfer['range']);
        }
        if (false !== ($this->options['identity'] ?? null)) {
            $headers['accept-encoding'] = 'identity';
        }
        if (isset($transfer['ifRange'])) {
            $headers['if-range'] = $transfer['ifRange'];
        }
        return $headers;
    }

    public function PreDone(ProjectNameContext $ctx): void
    {
        $transfer = $ctx->transfer;
        ProjectNameBinarySessions::answer($transfer, $ctx->result?->headers ?? null);
        $this->sessions->done($ctx);
        if (!is_object($transfer) || !isset($this->mine[$transfer]) || 'write' !== $transfer['direction'] ||
            'link' === ($transfer['via'] ?? null)) {
            return;
        }
        self::sent($transfer);
        $this->stored($transfer, $ctx->result);
    }

    // What an upload's answer says of the stored version.
    public function stored(\ArrayObject $transfer, ?object $answer): void
    {
        $info = ['status' => $answer?->status, 'size' => $transfer['count']];
        $etag = ProjectNameMedia::headerValue($answer?->headers, 'etag');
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

    // Where a slot's bytes move, as its link states it; none of them moves.
    public function link(array $call, ?array $opts, ?array $ctrl): ?array
    {
        $this->allowed($call);
        $transfer = $this->makeTransfer($call, $opts, $ctrl);
        ($this->plugins['indirect']['show'])($this, $call, $opts, $ctrl, $transfer);
        return $transfer['stated'] ?? null;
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
        $resume = $this->resumeFrom($call, $opts);
        $file = ($plugin['target'])($this->root($call), $path, $opts);
        $kept = null === $resume ? null : ($plugin['resumePart'])($this->root($call), $file, $resume['token']);
        try {
            $this->read($call, $resume['opts'] ?? $opts, $ctrl, 'sink',
                fn ($ctx) => ($plugin['sink'])($ctx, $file, $opts, $kept), $resume['resuming'] ?? null);
        } finally {
            if (null !== $kept) {
                ($kept['close'])();
            }
        }
        return $call['entity'];
    }

    // A save asked to continue a kept partial: its token checked against
    // this call, and the request it makes, from the offset, only if
    // unchanged. The resume's own transfer fields travel beside the options,
    // out of the caller's reach.
    private function resumeFrom(array $call, ?array $opts): ?array
    {
        if (null === ($opts['resume'] ?? null)) {
            return null;
        }
        $plugin = $this->pluginOf($call, 'resume', 'save() with a resume token');
        $token = ($plugin['check'])($this->root($call), $opts['resume'], [
            'entity' => $call['entity']->get_name(), 'match' => $call['entity']->match_get(), 'slot' => $call['slot'],
            'url' => $call['url'] ?? null,
        ]);
        $own = $opts;
        unset($own['resume']);
        return [
            'token' => $token,
            'opts' => array_merge($own, [
                'range' => ['start' => $token['offset'], 'length' => $token['size'] - $token['offset']],
                'acceptWhole' => true,
            ]),
            'resuming' => ['ifRange' => $token['etag'], 'resumeFrom' => $token],
        ];
    }

    public function saveInto(array $call, mixed $dir, ?array $opts, ?array $ctrl): mixed
    {
        $plugin = $this->pluginOf($call, 'fs', 'saveInto()');
        $this->allowed($call);
        if (null !== ($opts['resume'] ?? null)) {
            throw $this->root($call)->make_error('binary_resume_invalid', 'saveInto() takes no resume ' .
                'token: resume with save() and the path the partial belongs to.');
        }
        $into = ($plugin['directory'])($this->root($call), $dir);
        $this->read($call, $opts, $ctrl, 'sink', function ($ctx, $transfer) use ($plugin, $into, $opts) {
            $given = $transfer['info']['name'] ?? null;
            $name = $given ?? self::safeName($opts['name'] ?? null);
            if (null === $name) {
                throw $ctx->make_error('binary_path_refused', 'The server gave no usable file name, and ' .
                    'saveInto() was given none in its name option.');
            }
            // overwrite is the caller's say over the caller's own name only.
            $own = null === $given ? $opts : array_merge($opts ?? [], ['overwrite' => false]);
            try {
                $file = ($plugin['target'])($ctx, ($plugin['inside'])($ctx, $into, $name), $own);
            } catch (ProjectNameError $err) {
                if (null === $given || 'binary_exists' !== $err->sdk_code) {
                    throw $err;
                }
                throw $ctx->make_error('binary_exists', "The server named the file \"{$name}\", and a file of " .
                    'that name exists: a name the server gives never replaces a file.');
            }
            return ($plugin['sink'])($ctx, $file, $own);
        });
        return $call['entity'];
    }

    public function put(array $call, mixed $source, ?array $opts, ?array $ctrl): mixed
    {
        $this->allowed($call);
        $transfer = $this->makeTransfer($call, $opts, $ctrl);
        if (isset($call['filed'])) {
            ($this->plugins['indirect']['write'])($this, $call, $source, $opts, $ctrl, $transfer);
            $this->finish($call, $transfer);
            return $call['entity'];
        }
        $transfer['total'] = ProjectNameBinaryUtility::isSource($source) ? $source->size() :
            (is_string($source) ? strlen($source) : null);

        if (null !== ($opts['digest'] ?? null)) {
            $transfer['reprDigest'] = $this->uploadDigest($call, $source, $opts['digest']);
        }

        $call['entity']->{$call['op']}(
            array_merge($call['select'], [ProjectNameMedia::RAW_BODY => $source]),
            array_merge($ctrl ?? [], ['transfer' => $transfer]));

        self::sent($transfer);
        $this->finish($call, $transfer);
        return $call['entity'];
    }

    // The context that a refusal is made in, and a token checked: a call without an
    // entity, and one by a link of the caller's own, name theirs.
    public function root(array $call): ProjectNameContext
    {
        return $call['ctx'] ?? $call['entity']->get_client()->get_root_ctx();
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

    public function denied(ProjectNameContext $ctx, string $way): ProjectNameError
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

    public function pluginOf(array $call, string $name, string $what): array
    {
        $plugin = $this->plugins[$name] ?? null;
        if (null === $plugin) {
            throw $this->root($call)->make_error('binary_feature_inactive', "{$what} needs the binary " .
                "feature's {$name} plugin, which this SDK does not have active.");
        }
        return $plugin;
    }

    public function makeTransfer(array $call, ?array $opts, ?array $ctrl): \ArrayObject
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
        if ('read' === $call['direction']) {
            $transfer['ready'] = fn (ProjectNameContext $ctx, string $method, callable $ask): array =>
                $this->ready($ctx, $transfer, $method, $ask);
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
            // A report to the caller never changes the transfer it reports on.
            try {
                $progress([
                    'slot' => $transfer['slot'], 'direction' => $transfer['direction'],
                    'count' => $transfer['count'], 'total' => $transfer['total'] ?? null,
                    'attempt' => $transfer['attempt'],
                    'restarted' => $transfer['restarted'] ?? 1 < $transfer['attempt'],
                ] + (isset($transfer['part']) ? ['part' => $transfer['part']] : []));
            } catch (\Throwable $_e) {
            }
        };
        $this->mine[$transfer] = true;
        return $transfer;
    }

    // The API answers for a file that is still to be made with status 202 and a
    // time to wait. A GET is then sent again, after `idle` at the latest, and in
    // one call fewer times than `attempts`.
    public function ready(ProjectNameContext $ctx, \ArrayObject $transfer, string $method, callable $ask): array
    {
        $attempts = ProjectNameTransfer::numericOption($this->options['attempts'] ?? null, self::ATTEMPTS, 1);
        for (;;) {
            [$answer, $err] = $ask();
            $asked = is_array($answer) && 202 === ($answer['status'] ?? null) && 'GET' === strtoupper($method);
            $after = $asked ? ProjectNameMedia::headerValue($answer['headers'] ?? null, 'retry-after') : '';
            $wait = ProjectNameMedia::retryAfterMs($after, microtime(true) * 1000);
            $waits = 1 + ($transfer['waits'] ?? 0);
            if (null !== $err || null === $wait || $attempts <= $waits) {
                return [$answer, $err];
            }
            $transfer['waits'] = $waits;
            ProjectNameTransfer::cancelBody($answer);
            if ($this->pause($ctx, $wait, $ctx->ctrl->signal ?? null)) {
                return [null, $ctx->make_error('request_aborted', "request: aborted by the caller's signal")];
            }
        }
    }

    // Waits as long as an answer asks, after `idle` at the latest: true where the
    // call was given up on.
    public function pause(ProjectNameContext $ctx, float $wait, mixed $signal): bool
    {
        $idle = ProjectNameTransfer::limits($ctx)['idle'];
        return $this->_wait(0 < $idle ? min($wait, $idle) : $wait, null, ['signal' => $signal]);
    }

    private function read(array $call, ?array $opts, ?array $ctrl, string $mode, ?callable $sink,
        ?array $resuming = null): \ArrayObject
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
        foreach ($resuming ?? [] as $key => $value) {
            $transfer[$key] = $value;
        }
        $transfer['acceptWhole'] = true === ($opts['acceptWhole'] ?? null);
        $transfer['keepPartial'] = true === ($opts['keepPartial'] ?? null);
        if ('defer' === $mode) {
            $transfer['streamed'] = true;
        }
        $transfer['receive'] = fn ($ctx, $response) => $this->receive($ctx, $response, $transfer, $sink, $mode);

        if (isset($call['filed'])) {
            ($this->plugins['indirect']['read'])($this, $call, $opts, $ctrl, $transfer);
        } else {
            $call['entity']->{$call['op']}($call['select'], array_merge($ctrl ?? [], ['transfer' => $transfer]));
        }

        if ('defer' !== $mode) {
            $this->finish($call, $transfer);
        }
        return $transfer;
    }

    private function finish(array $call, \ArrayObject $transfer): void
    {
        $this->record($call, $transfer);
        ($transfer['tick'])(true);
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
            $transfer['chunks'] = self::reported($ctx, $chunks);
            $transfer['cancel'] = fn () => self::cancelBody($response);
            return;
        }

        try {
            $out = $sink($ctx, $transfer);
        } catch (\Throwable $err) {
            self::cancelBody($response);
            throw $err;
        }

        // A sink that can be kept is resumed through, where the plugin is.
        // The verified chunks were never started, so nothing of them runs.
        $resume = $this->plugins['resume'] ?? null;
        if (null !== $resume && isset($out['keep'])) {
            ($resume['receive'])($this, self::resumeEnv(), $ctx, $response, $transfer, $expect, $out);
            return;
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
    public function expected(ProjectNameContext $ctx, ?ProjectNameResponse $response, \ArrayObject $transfer,
        string $mode): array
    {
        $headers = $response?->headers;
        $value = fn (string $name): string => ProjectNameMedia::headerValue($headers, $name);
        $status = (int)($response?->status ?? 0);
        $info = ['status' => $status];
        $transfer['status'] = $status;
        $transfer['info'] = $info;

        // Only a 200, or a 206 to a range, carries the file; any other
        // answer is its status's error, before a sink exists.
        if (200 !== $status && 206 !== $status) {
            throw $ctx->make_error('request_status', "request: {$status}: " . ($response?->status_text ?? ''));
        }

        $type = ProjectNameTransfer::answeredFile($ctx, $headers, false !== ($this->options['identity'] ?? null),
            $transfer['media'] ?? null);
        $encoded = '' !== ProjectNameTransfer::contentCoding($headers);
        $info['type'] = $type;

        $etag = $value('etag');
        if ('' !== $etag) {
            $info['etag'] = $etag;
        }
        $name = self::dispositionName($value('content-disposition'));
        if (null !== $name) {
            $info['name'] = $name;
        }
        $transfer['info'] = $info;

        $declared = $encoded ? null : ProjectNameTransfer::headerInteger($headers, 'content-length');
        if (ProjectNameTransfer::UNFIT === $declared) {
            throw $ctx->make_error('binary_too_large', 'response: body declares a length that does not fit ' .
                'a safe integer');
        }
        $length = $declared;
        $range = $transfer['range'] ?? null;

        if (206 === $status) {
            $answered = ProjectNameTransfer::contentRange($value('content-range'));
            if (!ProjectNameTransfer::rangeAnswered($range, $answered)) {
                throw isset($transfer['resumeFrom']) ? $ctx->make_error('binary_resume_invalid', 'The resume ' .
                    'token does not fit this download: the server answered a range other than the rest ' .
                    'of the file.') : $ctx->make_error('binary_truncated', null === $range ?
                    'The server answered part of a file where the whole was asked for.' :
                    'The server answered a range other than the one asked for (' .
                    str_replace('bytes=', '', self::rangeHeader($range)) . ').');
            }
            $length = $answered['last'] - $answered['first'] + 1;
            $info['range'] = ['start' => $answered['first'], 'end' => $answered['last']];
            if (isset($answered['total'])) {
                $info['range']['total'] = $answered['total'];
                $info['size'] = $answered['total'];
            }
        } elseif (null !== $range && true !== $transfer['acceptWhole']) {
            throw $ctx->make_error('binary_range_ignored', 'The server answered the whole file where a ' .
                'range was asked for; pass acceptWhole: true to take it.');
        } elseif (null !== $declared) {
            $info['size'] = $declared;
        }
        $transfer['info'] = $info;

        $transfer['total'] = $length;

        $memory = 'memory' === $mode;
        $max = ProjectNameTransfer::numericOption(
            ProjectNameOption::option($ctx, ProjectNameOption::entry('limit.buffer')), self::MAX_BUFFER);
        if ($memory && null !== $length && $length > $max) {
            throw $ctx->make_error('binary_too_large', "response: body of {$length} bytes exceeds " .
                ProjectNameOption::path('limit.buffer') . " ({$max} bytes)");
        }

        // Of the whole file: what its link states, and a Repr-Digest.
        $whole = 200 === $status;
        $named = ($whole ? $transfer['digest'] ?? null : null) ?? self::offeredDigest($value('content-digest')) ??
            ($whole ? self::offeredDigest($value('repr-digest')) : null);
        // Both digest fields cover the coded bytes (RFC 9530), and a coded
        // answer reaches the SDK decoded: neither can be compared.
        $digest = $encoded ? null : $named;
        if (true === ($digest['invalid'] ?? null)) {
            throw $ctx->make_error('binary_digest_mismatch', "The server's {$digest['algorithm']} digest is " .
                'not a base64 value.');
        }
        // A resume's partial answer: the plugin asks for a digest of the whole file.
        $resuming = 206 === $status && isset($transfer['resumeFrom']);
        if (null === $digest && true === ($this->options['requireDigest'] ?? null) && !$resuming) {
            $named_option = ProjectNameOption::featurePath('binary', 'requireDigest');
            throw $ctx->make_error('binary_digest_required', $encoded ? 'The server answered a coded file, ' .
                'whose digest cannot be verified, and this SDK requires one (option ' . $named_option . ').' :
                'The server offered no SHA-256 or SHA-512 digest, and this SDK requires one ' .
                '(option ' . $named_option . ').');
        }
        if ($encoded && null !== $named && true !== ($named['invalid'] ?? null)) {
            $info['digest'] = ['algorithm' => $named['algorithm'], 'verified' => false, 'reason' => 'coded'];
        }
        if (null !== $digest) {
            if (!isset($this->plugins['digest']) && true === ($this->options['requireDigest'] ?? null)) {
                throw $ctx->make_error('binary_feature_inactive', 'A digest cannot be verified without the ' .
                    "binary feature's digest plugin, which this SDK does not have active.");
            }
            $info['digest'] = ['algorithm' => $digest['algorithm'], 'verified' => false];
        }
        $transfer['info'] = $info;

        return [
            'length' => $length,
            'cap' => $memory ? $max : (null === $length ?
                ProjectNameTransfer::numericOption($this->options['maxBytes'] ?? null, self::MAX_BYTES) : null),
            'capName' => $memory ? ProjectNameOption::path('limit.buffer')
                : ProjectNameOption::featurePath('binary', 'maxBytes'),
            'digest' => isset($this->plugins['digest']) ? $digest : null,
            'coded' => $encoded,
        ];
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

        $body = self::bodyChunks($response);
        $ended = false;
        $first = true;
        try {
            while (true) {
                try {
                    if ($first) {
                        $first = false;
                    } else {
                        $body->next();
                    }
                    $more = $body->valid();
                } catch (\Throwable $err) {
                    $ended = true;
                    ProjectNameBinaryUtility::cancelled($ctx);
                    throw ProjectNameTransfer::bodyFailure($ctx, $err, $transfer['count'], $expect['length']);
                }
                if (!$more) {
                    $ended = true;
                    break;
                }
                $chunk = (string)$body->current();
                $transfer['count'] = $transfer['count'] + strlen($chunk);
                $over = ProjectNameTransfer::lengthFailure($ctx, $transfer['count'], $expect['length'], false);
                if (null !== $over) {
                    throw $over;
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
        } finally {
            // Left before its end, by a refusal or a reader that stopped: the
            // response is let go.
            if (!$ended) {
                self::cancelBody($response);
            }
        }

        $short = ProjectNameTransfer::lengthFailure($ctx, $transfer['count'], $expect['length'], true);
        if (null !== $short) {
            throw $short;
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
