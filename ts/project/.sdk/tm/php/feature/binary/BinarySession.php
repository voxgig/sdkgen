<?php
declare(strict_types=1);

// ProjectName SDK binary feature: upload sessions
//
// send() is a loop over the entity's own operations, reading the offset and
// appending from it in chunks, each one run of the pipeline; the dialect's
// plugin, read from the feature's plugin table, says what goes on the wire.

require_once __DIR__ . '/../../utility/Binary.php';
require_once __DIR__ . '/../../utility/Media.php';
require_once __DIR__ . '/../../utility/Transfer.php';
require_once __DIR__ . '/../../utility/Origin.php';
require_once __DIR__ . '/../../utility/Fetcher.php';

// An upload session's driver: send(), token() and resume() of a session
// entity, over the entity's own operations. What it knows of one session is
// kept for as long as its entity instance lives: where the create said it is,
// and how far it has gone.
class ProjectNameBinarySessions
{
    private const PLUGIN = ['tus' => 'session-tus', 'ietf' => 'session-rufh'];
    private const CHUNK = 8388608;
    private const ATTEMPTS = 5;
    private const PROGRESS_INTERVAL = 0.1;
    private const TOKEN = 'session';
    // The least a server may hold an append to while more than that is left.
    private const APPEND_FLOOR = 1024;
    private const DIGEST = '/^[A-Za-z0-9+\/]{43}=$/D';

    private \WeakMap $states;

    public function __construct(private object $feature)
    {
        $this->states = new \WeakMap();
    }

    private static function whole(mixed $n): bool
    {
        return is_int($n) && 0 <= $n && $n <= ProjectNameTransfer::MAX_SAFE;
    }

    private static function scalar(mixed $value): bool
    {
        return null === $value || is_string($value) || is_int($value) || is_float($value) || is_bool($value);
    }

    private static function gone(ProjectNameContext $ctx, int $status): ProjectNameError
    {
        $err = $ctx->make_error('binary_session_expired', "The upload session is gone (HTTP {$status}): it " .
            'expired or was abandoned; open a new one.');
        $err->status = $status;
        return $err;
    }

    private static function conflict(ProjectNameContext $ctx, string $why): ProjectNameError
    {
        $err = $ctx->make_error('binary_session_conflict', 'The session ' . $why . '.');
        $err->status = 409;
        return $err;
    }

    private static function unfit(ProjectNameContext $ctx): ProjectNameError
    {
        return self::conflict($ctx, 'answered an offset or a length that does not fit a safe integer');
    }

    public static function spent(ProjectNameContext $ctx): ProjectNameError
    {
        return $ctx->make_error('binary_source_spent', 'A stream source is read once: an append that failed ' .
            'after its bytes left cannot be sent again. Send a source that can be read again (bytes or a ' .
            'file) to resume.');
    }

    private static function root(object $entity): ProjectNameContext
    {
        return $entity->get_client()->get_root_ctx();
    }

    // The URL is on an origin the entity's operations go to: the client's base, or
    // a server one of them declares.
    private static function ownOrigin(ProjectNameContext $ctx, string $entity, string $url): bool
    {
        $origins = [];
        foreach ($ctx->config['entity'][$entity]['op'] ?? [] as $op) {
            foreach ($op['points'] ?? [] as $point) {
                foreach ($point['servers'] ?? [] as $server) {
                    $origins[] = ProjectNameOrigin::serverUrl($ctx, $server)['url'];
                }
            }
        }
        return ProjectNameOrigin::apiOrigin($ctx, $url, ['origins' => $origins]);
    }

    // The API's own origin, or a host the hosts option names.
    private static function reachable(ProjectNameContext $ctx, bool $own, string $url): bool
    {
        if ($own) {
            return true;
        }
        $hosts = ProjectNameTransfer::hosts($ctx);
        $host = strtolower((string)parse_url($url, PHP_URL_HOST));
        $port = parse_url($url, PHP_URL_PORT);
        return in_array($host, $hosts, true) || (null !== $port && in_array("{$host}:{$port}", $hosts, true));
    }

    // The record a session transfer's answer leaves for the driver.
    public static function answer(mixed $transfer, mixed $headers): void
    {
        if (!($transfer instanceof \ArrayAccess) || !is_array($transfer['session'] ?? null)) {
            return;
        }
        $out = [];
        foreach (is_array($headers) ? $headers : [] as $key => $value) {
            $out[strtolower((string)$key)] = is_array($value) ? implode(', ', $value) : (string)$value;
        }
        $session = $transfer['session'];
        $session['answer'] = $out;
        $transfer['session'] = $session;
    }

    private function state(object $entity): \ArrayObject
    {
        if (!isset($this->states[$entity])) {
            $this->states[$entity] = new \ArrayObject();
        }
        return $this->states[$entity];
    }

    public function driver(object $entity, array $def): array
    {
        return [
            'send' => fn (mixed $source, ?array $opts, ?array $ctrl): object =>
                $this->send($entity, $def, $source, $opts, $ctrl),
            'token' => fn (): array => $this->token($entity, $def),
            'resume' => fn (mixed $token): object => $this->resume($entity, $def, $token),
        ];
    }

    // A create of a session entity says where the session is.
    public function done(ProjectNameContext $ctx): void
    {
        $entity = $ctx->entity;
        $result = $ctx->result;
        if ('create' !== ($ctx->op?->name ?? null) || !is_object($entity) ||
            !method_exists($entity, '_binary_session') || null === $result || true !== $result->ok ||
            null === $ctx->spec || !isset($ctx->spec->url)) {
            return;
        }
        $url = $ctx->spec->url;
        $state = $this->state($entity);
        $state['origin'] = ProjectNameTransfer::origin($url);
        $location = ProjectNameMedia::headerValue($result->headers, 'location');
        if ('' !== $location) {
            $at = ProjectNameFetcher::resolveLocation($url, $location);
            if (null !== $at) {
                $state['location'] = $at;
                // The session keeps this URL, so its mask outlives the call that met it.
                if (ProjectNameTransfer::origin($at) !== $state['origin']) {
                    self::capability($ctx, ['url' => $at]);
                }
            }
        }
    }

    public function token(object $entity, array $def): array
    {
        $state = $this->state($entity);
        $record = $entity->data_get();
        $record = is_array($record) ? $record : [];
        $match = null === ($record['id'] ?? null) ? [] : ['id' => $record['id']];
        // resume() takes no list and no map in a token's match.
        $match = array_filter(array_merge($match, is_array($entity->match_get()) ? $entity->match_get() : []),
            fn ($val) => self::scalar($val));
        $token = [
            'binary$' => self::TOKEN,
            'entity' => $entity->get_name(),
            'dialect' => $def['dialect'],
            'match' => $match,
            'offset' => self::whole($state['offset'] ?? null) ? $state['offset'] : 0,
        ];
        $size = self::whole($state['size'] ?? null) ? $state['size'] :
            (self::whole($record['size'] ?? null) ? $record['size'] : null);
        if (null !== $size) {
            $token['size'] = $size;
        }
        if (null !== ($state['location'] ?? null)) {
            $token['url'] = $state['location'];
        }
        if (null !== ($state['sha256'] ?? null) && self::whole($state['offset'] ?? null)) {
            $token['sha256'] = $state['sha256'];
        }
        if (null !== ($state['refused'] ?? null)) {
            $token['refused'] = $state['refused'];
        }
        self::capability(self::root($entity), $token);
        return $token;
    }

    public function resume(object $entity, array $def, mixed $token): object
    {
        $ctx = self::root($entity);
        $invalid = fn (string $why): ProjectNameError =>
            $ctx->make_error('binary_resume_invalid', 'The resume token ' . $why . '.');
        if ($token instanceof \stdClass) {
            $token = json_decode((string)json_encode($token), true);
        }
        if (!is_array($token) || self::TOKEN !== ($token['binary$'] ?? null)) {
            throw $invalid("is not an upload session's");
        }
        if ($entity->get_name() !== ($token['entity'] ?? null) || $def['dialect'] !== ($token['dialect'] ?? null)) {
            throw $invalid('is for another entity or dialect');
        }
        $match = $token['match'] ?? null;
        if (!is_array($match) || ([] !== $match && array_is_list($match)) ||
            [] !== array_filter($match, fn ($v) => !self::scalar($v))) {
            throw $invalid('names no record');
        }
        $size = $token['size'] ?? null;
        if (!self::whole($token['offset'] ?? null) || (null !== $size && !self::whole($size))) {
            throw $invalid('holds no whole offset and size');
        }
        if (null !== $size && $size < $token['offset']) {
            throw $invalid('holds an offset past its size');
        }
        $sha = $token['sha256'] ?? null;
        if (null !== $sha && !(is_string($sha) && 1 === preg_match(self::DIGEST, $sha))) {
            throw $invalid('holds a digest that is not a SHA-256 value');
        }
        if (null !== ($token['refused'] ?? null)) {
            throw $invalid('is of an upload that was refused: open a new one');
        }
        $url = $token['url'] ?? null;
        if (null !== $url) {
            $parts = is_string($url) ? parse_url($url) : false;
            $scheme = strtolower((string)(is_array($parts) ? ($parts['scheme'] ?? '') : ''));
            if (!is_array($parts) || !in_array($scheme, ['http', 'https'], true) || '' === ($parts['host'] ?? '')) {
                throw $invalid('holds a session URL that is not http or https');
            }
            if (isset($parts['user']) || isset($parts['pass'])) {
                throw $invalid('holds a session URL with credentials in it');
            }
            if (!self::reachable($ctx, self::ownOrigin($ctx, $entity->get_name(), $url), $url)) {
                throw $invalid('holds a session URL on an origin this client does not reach');
            }
        }
        self::capability($ctx, $token);

        $fresh = $entity->make();
        $fresh->match_set($match);
        $fresh->data_set($match);
        $state = $this->state($fresh);
        $state['offset'] = $token['offset'];
        $state['size'] = $size;
        $state['sha256'] = $sha;
        $state['location'] = $url;
        $state['origin'] = null === $url ? null : ProjectNameTransfer::origin($url);
        $state['resumed'] = true;
        return $fresh;
    }

    public function send(object $entity, array $def, mixed $source, ?array $opts, ?array $ctrl): object
    {
        $ctx = self::root($entity);
        $name = self::PLUGIN[$def['dialect'] ?? ''] ?? null;
        $dialect = null === $name ? null : ($this->feature->plugins[$name] ?? null);
        if (null === $dialect) {
            throw $ctx->make_error('binary_feature_inactive', "send() needs the binary feature's " .
                ($name ?? 'session') . ' plugin, which this SDK does not have active.');
        }
        if (false === ($this->feature->options()['write'] ?? null)) {
            throw $this->feature->denied($ctx, 'write');
        }

        $state = $this->state($entity);
        $this->origins($ctx, $state);

        $src = ProjectNameBinaryUtility::isSource($source) ? $source :
            (is_string($source) ? ProjectNameBinary::bytes($source) : null);
        if (null === $src) {
            throw $ctx->make_error('binary_source_refused', 'send() takes bytes, as a string, or a source ' .
                'built by $client->binary().');
        }
        $cursor = self::cursor($src);
        try {
            return $this->run($ctx, $entity, $def, $dialect, $state, $cursor, $opts, $ctrl);
        } finally {
            $cursor->release();
        }
    }

    private function run(ProjectNameContext $ctx, object $entity, array $def, array $dialect, \ArrayObject $state,
        object $cursor, ?array $opts, ?array $ctrl): object
    {
        if (null !== ($state['refused'] ?? null)) {
            throw self::conflict($ctx, "ended with HTTP {$state['refused']} and takes no more bytes: open a new one");
        }
        $options = $this->feature->options()['session'] ?? null;
        $options = is_array($options) ? $options : [];
        $attempts = ProjectNameTransfer::numericOption($options['attempts'] ?? null, self::ATTEMPTS, 1);
        $chunk = ProjectNameTransfer::numericOption($opts['chunk'] ?? null,
            ProjectNameTransfer::numericOption($options['chunk'] ?? null, self::CHUNK, 1), 1);
        $signals = isset($dialect['completeOf']);
        $signal = $ctrl['signal'] ?? null;

        $progress = $ctrl['progress'] ?? null;
        $last = null;
        $attempt = 1;
        // A report to the caller never changes the upload it reports on.
        $report = function (int $offset, int $size, bool $final) use ($progress, &$last, &$attempt): void {
            $now = microtime(true);
            if (!is_callable($progress) || (!$final && null !== $last && $now - $last < self::PROGRESS_INTERVAL)) {
                return;
            }
            $last = $now;
            try {
                $progress(['slot' => '', 'direction' => 'write', 'count' => $offset, 'total' => $size,
                    'attempt' => $attempt, 'restarted' => 1 < $attempt]);
            } catch (\Throwable $_e) {
            }
        };

        $first = $this->offsetRead($ctx, $entity, $def, $dialect, $ctrl);
        $known = array_values(array_filter([$opts['size'] ?? null, $cursor->source->size(), $state['size'] ?? null,
            $first['size']], fn ($n) => self::whole($n)));
        if ([] === $known) {
            throw $ctx->make_error('binary_source_refused', 'send() needs the size of what it sends: give a ' .
                'source that knows it, or the size option.');
        }
        $size = $known[0];
        if ([] !== array_filter($known, fn ($n) => $n !== $size)) {
            throw true === ($state['resumed'] ?? null) ?
                $ctx->make_error('binary_resume_invalid', 'The source is not the file the session holds: ' .
                    'their sizes differ.') :
                $ctx->make_error('binary_source_refused', "The source's size, the size option and the " .
                    "session's size do not agree.");
        }
        if ($size < $first['offset']) {
            throw self::conflict($ctx, 'answered an offset past the size of the upload');
        }
        $limit = $first['limit'];
        if (null !== $limit) {
            if ($limit < self::APPEND_FLOOR && $limit < $size - $first['offset']) {
                throw self::conflict($ctx, "limits an append to {$limit} bytes, below the least this SDK sends (" .
                    self::APPEND_FLOOR . ')');
            }
            $chunk = min($chunk, $limit);
        }
        $state['size'] = $size;

        $this->verify($ctx, $state, $cursor, $first['offset']);
        $cursor->checkEmpty($ctx);

        $offset = $first['offset'];
        $acked = $offset;
        $sent = $offset;
        $failures = 0;
        $rewinds = 0;
        $complete = false;

        // An offset the server states: whole, within what was sent and the
        // size; one behind what it acknowledged is a rewind, which no later
        // success forgives.
        $stated = function (?int $told) use ($ctx, $size, $attempts, &$sent, &$acked, &$rewinds): int {
            if (ProjectNameTransfer::UNFIT === $told) {
                throw self::unfit($ctx);
            }
            if (!self::whole($told) || $size < $told || max($sent, $acked) < $told) {
                throw self::conflict($ctx, 'answered an offset past the bytes sent or the size of the upload');
            }
            if ($told < $acked) {
                $rewinds++;
                if ($attempts <= $rewinds) {
                    throw self::conflict($ctx, 'moved its offset back behind bytes it had acknowledged, more ' .
                        'often than the attempts option allows');
                }
            }
            $acked = max($acked, $told);
            return $told;
        };
        // The server's word completes an upload at its last byte, and refuses one before it.
        $judge = function (?bool $said) use ($ctx, $size, $signals, &$offset, &$complete): void {
            if (true === $said && $offset < $size) {
                throw self::conflict($ctx, 'marked the upload complete before its last byte');
            }
            $complete = $offset === $size && (!$signals || true === $said);
        };
        $settle = function (int $at) use ($ctx, $state, $cursor, &$offset): void {
            $offset = $at;
            $state['offset'] = $at;
            $prefix = $cursor->prefix;
            $state['sha256'] = null !== $prefix && $prefix->settle($ctx, $cursor, $at) ? $prefix->digest() : null;
            if (null === $state['sha256']) {
                $cursor->prefix = null;
            }
        };
        $reread = function () use ($ctx, $entity, $def, $dialect, $ctrl, $stated, $settle, $judge): void {
            $read = $this->offsetRead($ctx, $entity, $def, $dialect, $ctrl);
            $settle($stated($read['offset']));
            $judge($read['complete']);
        };
        $judge($first['complete']);

        while (!$complete) {
            $length = min($chunk, $size - $offset);
            $end = $offset + $length;
            $final = $end === $size;
            $sent = max($sent, $end);
            $transfer = $this->transfer($dialect, 'append', ($dialect['appendHeaders'])($offset, $length, $final));
            try {
                $this->append($entity, $def, $transfer, $cursor, $offset, $length, $ctrl);
            } catch (\Exception $err) {
                // An engine \Error is a defect, never a failed append: it is not retried.
                $code = $err instanceof ProjectNameError ? $err->sdk_code : null;
                if ('request_aborted' === $code || ProjectNameControl::cancelled($signal)) {
                    throw $err;
                }
                $status = $err instanceof ProjectNameError ? $err->status : -1;
                // The upload is whole, and what it was for refused it: no append changes that.
                if (400 <= $status && $signals &&
                    true === ($dialect['completeOf'])($transfer['session']['answer'] ?? [])) {
                    $state['refused'] = $status;
                    throw $err;
                }
                if (404 === $status || 410 === $status) {
                    throw self::gone($ctx, $status);
                }
                if (!$cursor->replayable()) {
                    $cursor->failed = true;
                    throw 'binary_source_spent' === $code ? $err : self::spent($ctx);
                }
                $failures++;
                $attempt++;
                if ($attempts <= $failures) {
                    throw $err;
                }
                $reread();
                continue;
            }

            $answer = $transfer['session']['answer'] ?? [];
            $moved = ($dialect['offsetOf'])($answer);
            $confirms = $signals ? ($dialect['completeOf'])($answer) : null;
            // An answer that says only whether the upload is complete took the whole append.
            if (null === $moved && !$final && null !== $confirms) {
                $moved = $end;
            }
            if (null === $moved) {
                if (!($signals && $final)) {
                    throw self::conflict($ctx, 'answered an append without the offset it reached');
                }
                if (true !== $confirms) {
                    $reread();
                    if (!$complete) {
                        throw self::conflict($ctx, 'did not confirm the upload complete');
                    }
                    break;
                }
                $moved = $size;
            }
            $was = $offset;
            $settle($stated($moved));
            if (true === $confirms) {
                $judge(true);
            }
            if ($final && $offset === $size) {
                if (self::completes($signals, $confirms)) {
                    $complete = true;
                } else {
                    $reread();
                    if (!$complete) {
                        throw self::conflict($ctx, 'did not confirm the upload complete');
                    }
                }
            } elseif ($offset <= $was) {
                $failures++;
                $attempt++;
                if ($attempts <= $failures) {
                    throw self::conflict($ctx, 'took no bytes of an append, more often than the attempts option ' .
                        'allows');
                }
                continue;
            } else {
                $failures = 0;
            }
            $report($offset, $size, false);
        }

        $report($offset, $size, true);
        return $entity;
    }

    // The last append's answer, having stated the whole size, completes the
    // upload unless the dialect signals completion and it said not complete.
    // An IETF answer that omits Upload-Complete is taken as complete.
    private static function completes(bool $signals, ?bool $confirms): bool
    {
        return !$signals || false !== $confirms;
    }

    // A source that can be read from its start must begin with the bytes the
    // session already holds, as far as a digest of them was kept.
    private function verify(ProjectNameContext $ctx, \ArrayObject $state, object $cursor, int $offset): void
    {
        $cursor->prefix = self::prefix();
        $held = $state['offset'] ?? null;
        if (null !== ($state['sha256'] ?? null) && self::whole($held) && $cursor->replayable()) {
            if (!$cursor->prefix->settle($ctx, $cursor, $held) || $state['sha256'] !== $cursor->prefix->digest()) {
                throw $ctx->make_error('binary_resume_invalid', 'The source is not the file the session holds: ' .
                    "its first {$held} bytes differ.");
            }
        }
        $state['offset'] = $offset;
        $state['sha256'] = $cursor->prefix->settle($ctx, $cursor, $offset) ? $cursor->prefix->digest() : null;
        if (null === $state['sha256']) {
            $cursor->prefix = null;
        }
    }

    // A session URL is a capability and no request follows it. One on another
    // origin refuses the session unless the hosts option names its host.
    private function origins(ProjectNameContext $ctx, \ArrayObject $state): void
    {
        $location = $state['location'] ?? null;
        if (null === $location || self::reachable($ctx,
            ProjectNameTransfer::origin($location) === ($state['origin'] ?? null), $location)) {
            return;
        }
        throw $ctx->make_error('binary_redirect_refused', 'The upload session is on another origin, which no ' .
            "append reaches unless the binary feature's hosts option names it.");
    }

    private static function capability(ProjectNameContext $ctx, array $token): void
    {
        $add = $ctx->utility?->clean_add;
        if (!is_callable($add)) {
            return;
        }
        if (is_string($token['url'] ?? null)) {
            foreach (ProjectNameTransfer::capabilityForms($ctx, $token['url']) as $form) {
                $add($ctx, $form);
            }
        }
        foreach (is_array($token['match'] ?? null) ? $token['match'] : [] as $value) {
            if (is_string($value)) {
                $add($ctx, $value);
            }
        }
    }

    private function transfer(array $dialect, string $phase, array $headers): \ArrayObject
    {
        $transfer = $this->feature->sessionTransfer();
        $transfer['session'] = ['dialect' => $dialect['dialect'], 'phase' => $phase, 'headers' => $headers];
        return $transfer;
    }

    // The caller's control for one run of an operation, less its progress,
    // which only send() reports to.
    private static function callCtrl(?array $ctrl, \ArrayObject $transfer): array
    {
        return array_merge($ctrl ?? [], ['progress' => null, 'transfer' => $transfer]);
    }

    private function offsetRead(ProjectNameContext $ctx, object $entity, array $def, array $dialect,
        ?array $ctrl): array
    {
        $transfer = $this->transfer($dialect, 'offset', ($dialect['offsetHeaders'])());
        try {
            $entity->{$def['offset']}([], self::callCtrl($ctrl, $transfer));
        } catch (ProjectNameError $err) {
            throw 404 === $err->status || 410 === $err->status ? self::gone($ctx, $err->status) : $err;
        }
        $answer = $transfer['session']['answer'] ?? [];
        $record = $entity->data_get();
        $record = is_array($record) ? $record : [];
        $told = ($dialect['offsetOf'])($answer);
        $given = ($dialect['sizeOf'])($answer);
        if (ProjectNameTransfer::UNFIT === $told || ProjectNameTransfer::UNFIT === $given) {
            throw self::unfit($ctx);
        }
        return [
            'offset' => $told ?? (self::whole($record['offset'] ?? null) ? $record['offset'] : 0),
            'size' => $given ?? (self::whole($record['size'] ?? null) ? $record['size'] : null),
            'limit' => isset($dialect['limitOf']) ? ($dialect['limitOf'])($answer) : null,
            'complete' => isset($dialect['completeOf']) ? ($dialect['completeOf'])($answer) : null,
        ];
    }

    private function append(object $entity, array $def, \ArrayObject $transfer, object $cursor, int $offset,
        int $length, ?array $ctrl): void
    {
        $body = $cursor->slice($offset, $length);
        $transfer['total'] = $length;
        $entity->{$def['append']}([ProjectNameMedia::RAW_BODY => $body], self::callCtrl($ctrl, $transfer));
    }

    // A running SHA-256 of a source's bytes from its start: `base` holds the
    // bytes the server has acknowledged, `run` those read in order beyond
    // them.
    private static function prefix(): object
    {
        return new class {
            public int $at = 0;
            private \HashContext $base;
            private \HashContext $run;
            private int $runAt = 0;

            public function __construct()
            {
                $this->base = hash_init('sha256');
                $this->run = hash_copy($this->base);
            }

            public function feed(int $at, string $chunk): void
            {
                if ($at <= $this->runAt && $this->runAt < $at + strlen($chunk)) {
                    hash_update($this->run, substr($chunk, $this->runAt - $at));
                    $this->runAt = $at + strlen($chunk);
                }
            }

            // The digest moves to a stated offset; false when the bytes up to
            // it cannot be read again.
            public function settle(ProjectNameContext $ctx, object $cursor, int $offset): bool
            {
                if ($offset !== $this->runAt) {
                    if (!$cursor->replayable()) {
                        return false;
                    }
                    $from = $offset < $this->at ? 0 : $this->at;
                    $this->run = 0 === $from ? hash_init('sha256') : hash_copy($this->base);
                    $this->runAt = $from;
                    if ($this->runAt < $offset) {
                        foreach ($cursor->source->openAt($ctx, $from) as $chunk) {
                            $part = substr(ProjectNameBinaryUtility::toBytes($chunk), 0, max(0, $offset - $this->runAt));
                            hash_update($this->run, $part);
                            $this->runAt += strlen($part);
                            if ($offset <= $this->runAt) {
                                break;
                            }
                        }
                    }
                    if ($offset !== $this->runAt) {
                        return false;
                    }
                }
                $this->base = hash_copy($this->run);
                $this->at = $offset;
                return true;
            }

            public function digest(): string
            {
                return base64_encode(hash_final(hash_copy($this->base), true));
            }
        };
    }

    // The bytes of a source from an offset, one attempt each. A source that
    // can be read again opens there afresh; a stream is read once, by every
    // slice in turn, and is spent the moment a slice it fed fails.
    private static function cursor(ProjectNameBinarySourceBase $source): object
    {
        return new class($source) {
            public ?object $prefix = null;
            public bool $failed = false;
            private ?\Iterator $reader = null;
            private bool $started = false;
            private string $pending = '';
            private int $at = 0;

            public function __construct(public ProjectNameBinarySourceBase $source)
            {
            }

            public function replayable(): bool
            {
                return true === $this->source->replayable();
            }

            // One append's share of the source. It has no release of its own,
            // so the end of one append's body never lets the caller's stream go.
            public function slice(int $start, int $length): ProjectNameBinarySourceBase
            {
                return new class($this, $start, $length, $this->source->type) extends ProjectNameBinarySourceBase {
                    public function __construct(private object $cursor, private int $start, private int $length,
                        ?string $type)
                    {
                        parent::__construct(['type' => $type]);
                    }

                    public function kind(): string
                    {
                        return 'bytes';
                    }

                    public function size(): ?int
                    {
                        return $this->length;
                    }

                    public function replayable(): bool
                    {
                        return $this->cursor->replayable();
                    }

                    public function open(ProjectNameContext $ctx): iterable
                    {
                        return $this->cursor->read($ctx, $this->start, $this->length);
                    }
                };
            }

            // No append reads a source that declares no bytes: what it gives is
            // seen here.
            public function checkEmpty(ProjectNameContext $ctx): void
            {
                if (0 !== $this->source->size()) {
                    return;
                }
                foreach ($this->source->openAt($ctx, 0) as $_chunk) {
                }
                $this->reader = $this->replayable() ? null : new \EmptyIterator();
            }

            public function read(ProjectNameContext $ctx, int $start, int $length): \Generator
            {
                $left = $length;
                if ($this->replayable()) {
                    if (0 < $left) {
                        foreach ($this->source->openAt($ctx, $start) as $chunk) {
                            $chunk = ProjectNameBinaryUtility::toBytes($chunk);
                            $part = strlen($chunk) > $left ? substr($chunk, 0, $left) : $chunk;
                            $this->prefix?->feed($start + $length - $left, $part);
                            $left -= strlen($part);
                            yield $part;
                            if ($left <= 0) {
                                break;
                            }
                        }
                    }
                } else {
                    if (null === $this->reader) {
                        $opened = $this->source->openAt($ctx, $start);
                        $this->reader = $opened instanceof \Iterator ? $opened : (is_array($opened) ?
                            new \ArrayIterator($opened) : new \IteratorIterator($opened));
                        $this->at = $start;
                    }
                    if ($this->failed || $start !== $this->at) {
                        throw ProjectNameBinarySessions::spent($ctx);
                    }
                    while (0 < $left) {
                        $chunk = $this->pending;
                        $this->pending = '';
                        if ('' === $chunk) {
                            if ($this->started) {
                                $this->reader->next();
                            } else {
                                $this->started = true;
                                $this->reader->rewind();
                            }
                            if (!$this->reader->valid()) {
                                break;
                            }
                            $chunk = ProjectNameBinaryUtility::toBytes($this->reader->current());
                        }
                        if (strlen($chunk) > $left) {
                            $this->pending = substr($chunk, $left);
                            $chunk = substr($chunk, 0, $left);
                        }
                        $left -= strlen($chunk);
                        $this->prefix?->feed($this->at, $chunk);
                        $this->at += strlen($chunk);
                        yield $chunk;
                    }
                }
                if (0 < $left) {
                    throw $ctx->make_error('binary_source_refused', "The source ended {$left} bytes before the " .
                        'size the session was given.');
                }
            }

            // The caller's source is let go: a stream closed, a file closed.
            public function release(): void
            {
                $this->reader = null;
                $this->failed = true;
                if (method_exists($this->source, 'release')) {
                    try {
                        $this->source->release();
                    } catch (\Throwable $_e) {
                    }
                }
            }
        };
    }
}
