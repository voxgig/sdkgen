<?php
declare(strict_types=1);

// ProjectName SDK binary feature: upload sessions
//
// An upload is a loop that reads the offset and appends from it in chunks,
// whichever way the session is reached: by its entity's own operations, or at a
// link. The dialect's plugin, read from the feature's plugin table, says what
// goes on the wire.

require_once __DIR__ . '/../../core/Control.php';
require_once __DIR__ . '/../../utility/Binary.php';
require_once __DIR__ . '/../../utility/Media.php';
require_once __DIR__ . '/../../utility/Option.php';
require_once __DIR__ . '/../../utility/Transfer.php';
require_once __DIR__ . '/../../utility/Origin.php';
require_once __DIR__ . '/../../utility/Plain.php';
require_once __DIR__ . '/../../utility/PrepareHeaders.php';
require_once __DIR__ . '/../../utility/Fetcher.php';

// How the loop reaches a session.
abstract class ProjectNameBinarySessionWay
{
    // The call that the loop runs for, as its messages name it.
    public string $call = '';
    // Whether the dialect says when an upload is complete.
    public bool $signals = false;
    // Each append but the last is a multiple of `$grain`, and none is over `$most`.
    public int $grain = 1;
    public ?int $most = null;
    // False where the dialect has no empty append.
    public bool $empty = true;

    public function __construct(public readonly ProjectNameContext $ctx)
    {
    }

    // The size of each append but the last.
    public function cut(int $size, int $chunk): int
    {
        return max($this->grain, $chunk - $chunk % $this->grain);
    }

    // `offset`, `size`, `limit`, `complete` and `own`: an offset is `own` where the SDK
    // counted it, which says nothing of a lost answer.
    abstract public function offset(): array;

    // What the answer says of the session, `offset` and `complete`, its refusal
    // as `err`, and as `after` the time that the refusal asks to wait.
    abstract public function append(object $cursor, int $offset, int $length, bool $final): array;

    // Told of each offset that the loop goes on from.
    public function keep(\ArrayObject $state): void
    {
    }
}

// A session reached by its entity's own operations, each request one run of the
// pipeline.
class ProjectNameBinaryEntityWay extends ProjectNameBinarySessionWay
{
    public string $call = 'send()';

    public function __construct(ProjectNameContext $ctx, private object $feature, private object $entity,
        private array $def, private array $dialect, private ?array $ctrl)
    {
        parent::__construct($ctx);
        $this->signals = isset($dialect['completeOf']);
    }

    public function offset(): array
    {
        $dialect = $this->dialect;
        $transfer = $this->transfer('offset', ($dialect['offsetHeaders'])());
        $this->entity->{$this->def['offset']}([], $this->passed($transfer));
        $answer = $transfer['session']['answer'] ?? [];
        $record = $this->entity->data_get();
        $held = fn (string $name): ?int =>
            ProjectNameBinarySessions::whole($record[$name] ?? null) ? $record[$name] : null;
        $told = ($dialect['offsetOf'])($answer);
        $given = ($dialect['sizeOf'])($answer);
        if (ProjectNameTransfer::UNFIT === $told || ProjectNameTransfer::UNFIT === $given) {
            throw ProjectNameBinarySessions::unfit($this->ctx);
        }
        return [
            'offset' => $told ?? $held('offset') ?? 0,
            'size' => $given ?? $held('size'),
            'limit' => isset($dialect['limitOf']) ? ($dialect['limitOf'])($answer) : null,
            'complete' => $this->signals ? ($dialect['completeOf'])($answer) : null,
        ];
    }

    public function append(object $cursor, int $offset, int $length, bool $final): array
    {
        $dialect = $this->dialect;
        $transfer = $this->transfer('append', ($dialect['appendHeaders'])($offset, $length, $final));
        $transfer['total'] = $length;
        $failed = null;
        try {
            $this->entity->{$this->def['append']}(
                [ProjectNameMedia::RAW_BODY => $cursor->slice($offset, $length)], $this->passed($transfer));
        } catch (\Exception $err) {
            // An engine \Error is a defect, never a failed append: it is not retried.
            $failed = $err;
        }
        $answer = $transfer['session']['answer'] ?? [];
        return [
            'offset' => ($dialect['offsetOf'])($answer),
            'complete' => $this->signals ? ($dialect['completeOf'])($answer) : null,
            'err' => $failed, 'after' => $answer['retry-after'] ?? null,
        ];
    }

    // The caller's control for one run of an operation, less its progress,
    // which is the whole upload's.
    private function passed(\ArrayObject $transfer): array
    {
        return array_merge($this->ctrl ?? [], ['progress' => null, 'transfer' => $transfer]);
    }

    private function transfer(string $phase, array $headers): \ArrayObject
    {
        $transfer = $this->feature->makeTransfer(['slot' => '', 'direction' => 'write'], null, null);
        $transfer['session'] = ['dialect' => $this->dialect['dialect'], 'phase' => $phase, 'headers' => $headers];
        return $transfer;
    }
}

// An upload session's driver: send(), token() and resume() of a session
// entity, and the loop that sends a source, whichever way the session is
// reached. What it knows of one session is kept for as long as its entity
// instance lives: where the create said it is, and how far it has gone.
class ProjectNameBinarySessions
{
    private const PLUGIN = ['tus' => 'session-tus', 'ietf' => 'session-rufh',
        'graph' => 'session-graph', 'google' => 'session-google'];
    // An upload in parts is reached by its entity's operations alone, and never at a link.
    public const PARTS = 'parts';
    public const PARTS_PLUGIN = 'session-parts';
    private const CHUNK = 8388608;
    public const ATTEMPTS = 5;
    public const TOKEN = 'session';
    // The least a server may hold an append to while more than that is left.
    private const APPEND_FLOOR = 1024;
    public const DIGEST = '/^[A-Za-z0-9+\/]{43}=$/D';
    // The refusals that say how long to wait before another request.
    private const WAITED = [429, 503];
    // The SDK's own refusals, which another request would meet again.
    public const REFUSAL = '/^(binary|cost|fetch|hmac|spec|url)_/';
    // Begins the path of a value that stands in a header of the answer.
    public const HEADER = 'header:';

    private \WeakMap $states;

    public function __construct(private object $feature)
    {
        $this->states = new \WeakMap();
    }

    // The plugin that speaks a dialect, null for one that this SDK does not know.
    public static function plugin(mixed $dialect): ?string
    {
        return is_string($dialect) ? (self::PLUGIN[$dialect] ?? null) : null;
    }

    public static function whole(mixed $n, int $least = 0): bool
    {
        return is_int($n) && $least <= $n && $n <= ProjectNameTransfer::MAX_SAFE;
    }

    private static function scalar(mixed $value): bool
    {
        return null === $value || is_string($value) || is_int($value) || is_float($value) || is_bool($value);
    }

    public static function statusOf(\Throwable $err): int
    {
        return $err instanceof ProjectNameError ? $err->status : -1;
    }

    // What the generated config says of an entity.
    public static function entityFact(ProjectNameContext $ctx, string $name): array
    {
        return $ctx->config['entity'][$name] ?? [];
    }

    // The value a part's path names, in an answer's record or among its headers.
    public static function valueAt(mixed $path, mixed $record, ?array $headers): mixed
    {
        if (!is_string($path) || '' === $path) {
            return null;
        }
        if (str_starts_with($path, self::HEADER)) {
            $value = ProjectNameMedia::headerValue($headers, strtolower(substr($path, strlen(self::HEADER))));
            return '' === $value ? null : $value;
        }
        foreach (explode('.', $path) as $name) {
            $record = \Voxgig\Struct\Struct::getprop($record, $name);
        }
        return $record;
    }

    public static function keyHeader(ProjectNameContext $ctx): string
    {
        return (string)(ProjectNameOption::featureOption($ctx, 'idempotency', 'header') ?: 'Idempotency-Key');
    }

    // What the caller's control says to a call that the SDK makes for another one:
    // all but what is that one's own, such as its idempotency key.
    public static function innerCtrl(ProjectNameContext $ctx, ?array $ctrl): array
    {
        // The control never shows its error to its caller here, so each failure is thrown.
        $passed = ['throw' => true] + array_diff_key($ctrl ?? [],
            ['accept' => 1, 'explain' => 1, 'progress' => 1, ProjectNameControl::HEARD => 1]);
        if (isset($passed['headers'])) {
            $headers = ProjectNamePlain::nameMap($passed['headers']) ?? [];
            ProjectNamePrepareHeaders::dropHeaders($headers, [strtolower(self::keyHeader($ctx))]);
            $passed['headers'] = $headers;
        }
        return $passed;
    }

    // An instance with an entity's record and match, which a call changes in its place.
    public static function copyOf(object $entity): object
    {
        $copy = $entity->make();
        $copy->_take($entity);
        return $copy;
    }

    // `$sent` says that the file's last bytes went to the session before.
    private static function gone(ProjectNameContext $ctx, int $status, bool $sent): ProjectNameError
    {
        $err = $ctx->make_error('binary_session_expired', "The upload session is gone (HTTP {$status}): it " .
            'expired or was abandoned; open a new one.' . ($sent ? ' The last bytes of the file had been sent to ' .
            'it, so the file may have arrived.' : ''));
        $err->status = $status;
        return $err;
    }

    public static function conflict(ProjectNameContext $ctx, string $why): ProjectNameError
    {
        $err = $ctx->make_error('binary_session_conflict', 'The session ' . $why . '.');
        $err->status = 409;
        return $err;
    }

    public static function unfit(ProjectNameContext $ctx): ProjectNameError
    {
        return self::conflict($ctx, 'answered no offset that can be read, or an offset or a length that does not ' .
            'fit a safe integer');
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
        foreach (self::entityFact($ctx, $entity)['op'] ?? [] as $op) {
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

    public static function headerMap(mixed $headers): array
    {
        $out = [];
        foreach (is_array($headers) ? $headers : [] as $key => $value) {
            $out[strtolower((string)$key)] = is_array($value) ? implode(', ', $value) : (string)$value;
        }
        return $out;
    }

    // The record a session transfer's answer leaves for the driver.
    public static function answer(mixed $transfer, mixed $headers): void
    {
        if (!($transfer instanceof \ArrayAccess) || !is_array($transfer['session'] ?? null)) {
            return;
        }
        $session = $transfer['session'];
        $session['answer'] = self::headerMap($headers);
        $transfer['session'] = $session;
    }

    private function state(object $entity): \ArrayObject
    {
        return $this->states[$entity] ?? $this->keep($entity, new \ArrayObject());
    }

    private function keep(object $entity, \ArrayObject $state): \ArrayObject
    {
        return $this->states[$entity] = $state;
    }

    // An upload in parts counts for itself, and its plugin says of which record.
    private function stateOf(object $entity, array $def, string $what): \ArrayObject
    {
        $state = $this->state($entity);
        return self::PARTS !== ($def['dialect'] ?? null) ? $state :
            $this->keep($entity, ($this->spoken($entity, $def, $what)['counted'])($entity, $state));
    }

    private function spoken(object $entity, array $def, string $what): array
    {
        $dialect = $def['dialect'] ?? null;
        $name = self::PARTS === $dialect ? self::PARTS_PLUGIN : self::plugin($dialect);
        return $this->feature->plugins[$name ?? ''] ?? throw self::root($entity)->make_error(
            'binary_feature_inactive', "{$what} needs the binary feature's " . ($name ?? 'session') .
            ' plugin, which this SDK does not have active.');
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

    // A call that is one of a loop's says what it was answered, and a create of a
    // session entity where the session is.
    public function done(ProjectNameContext $ctx): void
    {
        $entity = $ctx->entity;
        $result = $ctx->result;
        $heard = $ctx->ctrl?->heard();
        if (null !== $heard) {
            $heard['sent'] = isset($ctx->out['fetchdef']);
            $heard['status'] = $result?->status;
            $heard['record'] = $result?->resdata;
            $heard['headers'] = self::headerMap($ctx->response?->headers);
            // A call that asks for pages leaves its control, where the paging feature keeps its place.
            $heard['ctrl'] = is_array($ctx->ctrl->paging) ? $ctx->ctrl : null;
        }
        if (!is_object($entity) || !method_exists($entity, '_binary_session') || null === $result ||
            true !== $result->ok) {
            return;
        }
        if (self::PARTS === (self::entityFact($ctx, $entity->get_name())['session']['dialect'] ?? null)) {
            $parts = $this->feature->plugins[self::PARTS_PLUGIN] ?? null;
            if (null !== $parts) {
                $this->keep($entity, ($parts['found'])($ctx, $this->state($entity)));
            }
            return;
        }
        if ('create' !== ($ctx->op?->name ?? null) || null === $ctx->spec || !isset($ctx->spec->url)) {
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
        $state = $this->stateOf($entity, $def, 'token()');
        if (self::PARTS === $def['dialect']) {
            [$token, $key] = ($this->spoken($entity, $def, 'token()')['token'])($entity, $state);
            self::capability(self::root($entity), ['match' => ['key' => $key]]);
            return ['binary$' => self::TOKEN, 'entity' => $entity->get_name(), 'dialect' => self::PARTS] + $token;
        }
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
        if (array_key_exists('slot', $token)) {
            throw $invalid("is a binary slot's: give it to the slot's put() as its resume option");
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
        if (self::PARTS === $def['dialect']) {
            [$fresh, $state, $key] = ($this->spoken($entity, $def, 'resume()')['resume'])($entity, $token, $invalid);
            self::capability($ctx, ['match' => ['key' => $key]]);
            $this->keep($fresh, $state);
            return $fresh;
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
        $dialect = $this->spoken($entity, $def, 'send()');
        if (false === ($this->feature->options()['write'] ?? null)) {
            throw $this->feature->denied($ctx, 'write');
        }

        $state = $this->stateOf($entity, $def, 'send()');
        $this->origins($ctx, $state);

        $src = ProjectNameBinaryUtility::asSource($source);
        if (null === $src) {
            throw $ctx->make_error('binary_source_refused', 'send() takes bytes, as a string, or a source ' .
                'built by $client->binary().');
        }
        if (isset($state['answer'])) {
            self::cursor($src)->release();
        } else {
            $transfer = $this->feature->makeTransfer(['slot' => '', 'direction' => 'write'], null, $ctrl);
            $way = self::PARTS !== $def['dialect'] ?
                new ProjectNameBinaryEntityWay($ctx, $this->feature, $entity, $def, $dialect, $ctrl) :
                ($dialect['way'])($this->feature, $entity, $state, $src, $transfer, $ctrl ?? []);
            $this->drive($way, $state, $src, $transfer, $opts, $ctrl);
            ($transfer['tick'])(true);
        }
        // `true` stands for the entity itself: a value of a WeakMap that refers to its
        // own key is never freed in PHP 8.2.
        $answer = $state['answer'] ?? true;
        return true === $answer ? $entity : $answer;
    }

    // Sends a source to a session, however it is reached, and lets the source go.
    public function drive(ProjectNameBinarySessionWay $way, \ArrayObject $state, ProjectNameBinarySourceBase $source,
        \ArrayObject $transfer, ?array $opts, ?array $ctrl): void
    {
        $cursor = self::cursor($source);
        try {
            $this->run($way, $state, $cursor, $transfer, $opts ?? [], $ctrl['signal'] ?? null);
        } finally {
            $cursor->release();
        }
    }

    // The transfer is the whole upload's: what it has moved is what was
    // acknowledged.
    private function run(ProjectNameBinarySessionWay $way, \ArrayObject $state, object $cursor,
        \ArrayObject $transfer, array $opts, mixed $signal): void
    {
        $ctx = $way->ctx;
        $signals = $way->signals;
        if (null !== ($state['refused'] ?? null)) {
            throw self::conflict($ctx, "ended with HTTP {$state['refused']} and takes no more bytes: open a new one");
        }
        $options = $this->feature->options()['session'] ?? null;
        $options = is_array($options) ? $options : [];
        $attempts = ProjectNameTransfer::numericOption($options['attempts'] ?? null, self::ATTEMPTS, 1);
        $chunk = ProjectNameTransfer::numericOption($opts['chunk'] ?? null,
            ProjectNameTransfer::numericOption($options['chunk'] ?? null, self::CHUNK, 1), 1);

        // Whether the session may hold the file's last bytes: they were sent to it.
        $tail = self::whole($state['size'] ?? null, 1) && $state['size'] === ($state['offset'] ?? null);
        $read = function () use ($ctx, $way, &$tail): array {
            try {
                return $way->offset();
            } catch (ProjectNameError $err) {
                throw in_array($err->status, [404, 410], true) ? self::gone($ctx, $err->status, $tail) : $err;
            }
        };

        $first = $read();
        $known = array_values(array_filter([$opts['size'] ?? null, $cursor->source->size(), $state['size'] ?? null,
            $first['size'] ?? null], fn ($n) => self::whole($n)));
        if ([] === $known) {
            throw $ctx->make_error('binary_source_refused', $way->call . ' needs the size of what it sends: give a ' .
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
        $limit = $first['limit'] ?? null;
        if (null !== $limit) {
            if ($limit < self::APPEND_FLOOR && $limit < $size - $first['offset']) {
                throw self::conflict($ctx, "limits an append to {$limit} bytes, below the least this SDK sends (" .
                    self::APPEND_FLOOR . ')');
            }
            $chunk = min($chunk, $limit);
        }
        $chunk = null === $way->most ? $chunk : min($chunk, $way->most);
        $chunk = $way->cut($size, $chunk);
        $state['size'] = $size;

        $this->verify($ctx, $state, $cursor, $first['offset']);
        $cursor->checkEmpty($ctx);
        $way->keep($state);

        $offset = $first['offset'];
        $acked = $offset;
        $sent = $offset;
        $attempt = 1;
        $failures = 0;
        $rewinds = 0;
        $complete = false;
        $refusal = null;

        $counted = function () use ($transfer, $size, &$offset, &$attempt): void {
            $transfer['count'] = $offset;
            $transfer['total'] = $size;
            $transfer['attempt'] = $attempt;
        };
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
        $settle = function (int $at) use ($ctx, $way, $state, $cursor, &$offset): void {
            $digest = $cursor->settled($ctx, $at);
            $offset = $at;
            $state['offset'] = $at;
            $state['sha256'] = $digest;
            $way->keep($state);
        };
        $reread = function () use ($read, $stated, $settle, $judge, $size, &$offset, &$tail): void {
            $again = $read();
            $settle($stated($again['offset']));
            $judge($again['complete'] ?? null);
            $tail = $offset === $size || (true === ($again['own'] ?? null) && $tail);
        };

        $judge($first['complete'] ?? null);
        while (!$complete) {
            $length = min($chunk, $size - $offset);
            if (0 === $length && !$way->empty) {
                throw $refusal ?? self::conflict($ctx, 'holds the whole file and has not completed it');
            }
            $end = $offset + $length;
            $final = $end === $size;
            $before = $tail;
            $tail = $tail || $final;
            $sent = max($sent, $end);
            $said = $way->append($cursor, $offset, $length, $final);
            $err = $said['err'] ?? null;
            $confirms = $said['complete'] ?? null;
            if (null !== $err) {
                $code = $err instanceof ProjectNameError ? $err->sdk_code : null;
                if ('request_aborted' === $code || ProjectNameControl::cancelled($signal)) {
                    throw $err;
                }
                $status = $err instanceof ProjectNameError ? $err->status : -1;
                // The upload is whole, and what it was for refused it: no append changes that.
                if (400 <= $status && true === $confirms) {
                    $state['refused'] = $status;
                    throw $err;
                }
                if (404 === $status || 410 === $status) {
                    throw self::gone($ctx, $status, $before);
                }
                if (!$cursor->again($offset)) {
                    throw 'binary_source_spent' === $code ? $err : self::spent($ctx);
                }
                $failures++;
                $attempt++;
                if ($attempts <= $failures) {
                    throw $err;
                }
                $refusal = 400 <= $status ? $err : null;
                $this->wait($ctx, $status, $said['after'] ?? null, $signal);
                $reread();
                continue;
            }

            $moved = $said['offset'] ?? null;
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
                if (!$signals || false !== $confirms) {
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
            $counted();
            ($transfer['tick'])();
        }
        $counted();
    }

    // The time that a refusal names passes before the session is asked again, by a
    // request that fails at once where the call was given up on.
    private function wait(ProjectNameContext $ctx, int $status, ?string $after, mixed $signal): void
    {
        $ms = in_array($status, self::WAITED, true) ?
            ProjectNameMedia::retryAfterMs((string)$after, microtime(true) * 1000) : null;
        if (null !== $ms) {
            $this->feature->pause($ctx, $ms, $signal);
        }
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
        $state['sha256'] = $cursor->settled($ctx, $offset);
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
                if ($offset === $this->at) {
                    $this->run = hash_copy($this->base);
                    $this->runAt = $offset;
                    return true;
                }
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
            // Each takes every byte once and in order, however often it is read.
            public array $taps = [];
            private int $tapped = 0;
            private ?array $held = null;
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

            // The bytes of one append, which are kept until those of another are asked for.
            public function hold(ProjectNameContext $ctx, int $start, int $length): string
            {
                if (null !== $this->held && [$start, $length] === [$this->held[0], strlen($this->held[1])]) {
                    $this->prefix?->feed($start, $this->held[1]);
                    return $this->held[1];
                }
                $this->held = null;
                $data = '';
                foreach (0 < $length ? $this->read($ctx, $start, $length) : [] as $chunk) {
                    $data .= $chunk;
                }
                $this->held = [$start, $data];
                return $data;
            }

            // Whether an append from this offset can be made again.
            public function again(int $at): bool
            {
                return $this->replayable() || (null !== $this->held &&
                    in_array($at, [$this->held[0], $this->held[0] + strlen($this->held[1])], true));
            }

            // The digest of the bytes before an offset, for as long as one can be kept.
            public function settled(ProjectNameContext $ctx, int $at): ?string
            {
                if (true !== $this->prefix?->settle($ctx, $this, $at)) {
                    $this->prefix = null;
                }
                return $this->prefix?->digest();
            }

            private function feed(int $at, string $chunk): void
            {
                $this->prefix?->feed($at, $chunk);
                $end = $at + strlen($chunk);
                if ($at <= $this->tapped && $this->tapped < $end) {
                    $fresh = substr($chunk, $this->tapped - $at);
                    foreach ($this->taps as $tap) {
                        ($tap['update'])($fresh);
                    }
                    $this->tapped = $end;
                }
            }

            // One append's share of the source. It has no release of its own,
            // so the end of one append's body never lets the caller's stream go.
            public function slice(int $start, int $length): ProjectNameBinarySourceBase
            {
                return new class($this, $start, $length, $this->source) extends ProjectNameBinarySourceBase {
                    public function __construct(private object $cursor, private int $start, private int $length,
                        ProjectNameBinarySourceBase $source)
                    {
                        parent::__construct(['name' => $source->name, 'type' => $source->type]);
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
                            $this->feed($start + $length - $left, $part);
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
                        $this->feed($this->at, $chunk);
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
