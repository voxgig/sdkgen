<?php
declare(strict_types=1);

// ProjectName SDK test feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/Param.php';
require_once __DIR__ . '/../utility/Binary.php';
require_once __DIR__ . '/../utility/Transfer.php';

class ProjectNameTestFeature extends ProjectNameBaseFeature
{
    private mixed $client;
    private ?array $options;
    private int $_netcalls;
    // A slot's bytes, by entity, record id and slot: beside the records, never in them.
    private array $bytes = [];

    private const SLOT_CHUNK = 65536;
    private const OCTET = 'application/octet-stream';

    private static function actionOf(mixed $point): ?string
    {
        return is_array($point) ? ($point['select']['$action'] ?? null) : null;
    }

    // The record the mock keeps: the request data without `$body`, which only the
    // wire carries, and `$action`. What the path names is the text it has there.
    private static function record(ProjectNameContext $ctx): array
    {
        if (!is_array($ctx->reqdata)) {
            return [];
        }
        $data = $ctx->reqdata;
        unset($data['$body'], $data['$action']);
        $out = ProjectNamePlain::bodyForm($data);
        foreach (self::pathParams($ctx->point) as $name) {
            if (isset($out[$name])) {
                $out[$name] = ProjectNamePlain::sentForm($data[$name]);
            }
        }
        return $out;
    }

    // Merges what a call gives into a stored record. A list takes the stored one's
    // place, where struct's merge joins the two item by item.
    private static function takeOver(mixed $held, mixed $given): mixed
    {
        return \Voxgig\Struct\Struct::merge([self::clearLists($held, $given), $given]);
    }

    private static function clearLists(mixed $held, mixed $given): mixed
    {
        foreach (\Voxgig\Struct\Struct::items($given) as [$key, $val]) {
            $had = \Voxgig\Struct\Struct::getprop($held, $key);
            if (\Voxgig\Struct\Struct::islist($val) && \Voxgig\Struct\Struct::islist($had)) {
                \Voxgig\Struct\Struct::setprop($held, $key, []);
            } elseif (\Voxgig\Struct\Struct::ismap($val) && \Voxgig\Struct\Struct::ismap($had)) {
                \Voxgig\Struct\Struct::setprop($held, $key, self::clearLists($had, $val));
            }
        }
        return $held;
    }

    // What the call or its entity gives a parameter, as the server gets it.
    private static function sent(ProjectNameContext $ctx, mixed $point, string $name): mixed
    {
        return ProjectNamePlain::sentForm(ProjectNameParam::value($ctx, $point, $name));
    }

    // The key a list's response transform
    // ["`$EACH`", "body", ["`$MERGE`" => "`.<key>`"]] reads each item's record under.
    private static function itemEnvelopeKey(mixed $restf): ?string
    {
        if (!is_array($restf) || !array_is_list($restf) || 3 !== count($restf) ||
            '`$EACH`' !== $restf[0] || 'body' !== $restf[1] || !is_array($restf[2])) {
            return null;
        }
        $merge = $restf[2]['`$MERGE`'] ?? null;
        if (!is_string($merge) || !preg_match('/^`\.([^.`$]+)`$/', $merge, $m)) {
            return null;
        }
        return $m[1];
    }

    // The entity's declared identity field (`entity.id.field`), where it names
    // one other than the `id` every record already carries.
    private static function declaredIdField(?array $config, mixed $entityName): ?string
    {
        $field = \Voxgig\Struct\Struct::getpath($config, ['entity', (string)$entityName, 'id', 'field']);
        return is_string($field) && '' !== $field && 'id' !== $field ? $field : null;
    }

    // The keys besides `id` a record is found by: declared field, then route
    // parameter.
    private static function ownIdFields(?array $config, mixed $entityName): array
    {
        $fields = [self::declaredIdField($config, $entityName), self::routeIdField($config, $entityName)];
        return array_values(array_unique(array_filter($fields, fn($f) => null !== $f && 'id' !== $f)));
    }

    // The names of a route's path parameters, in order.
    private static function pathParams(mixed $point): array
    {
        return ProjectNameParam::pathNames(implode('/', self::pathParts($point)));
    }

    // The parameter each part of a path starts with, where it starts with one.
    private static function leadParams(mixed $point): array
    {
        $names = [];
        foreach (self::pathParts($point) as $part) {
            if (str_starts_with((string)$part, '{')) {
                array_push($names, ...array_slice(ProjectNameParam::pathNames((string)$part), 0, 1));
            }
        }
        return $names;
    }

    private static function pathParts(mixed $point): array
    {
        return is_array($point) && is_array($point['parts'] ?? null) ? array_values($point['parts']) : [];
    }

    // The parameter the entity's own route ends in, else the one query
    // parameter it requires. A route that ends in a literal gives its last
    // parameter, where no operation has a better answer.
    private static function routeIdField(?array $config, mixed $entityName): string
    {
        $parts = self::pathParts(...);
        $terminal = fn($pt): bool => str_starts_with((string)($parts($pt)[count($parts($pt)) - 1] ?? ''), '{');
        $fallback = null;
        foreach (['load', 'remove', 'update', 'patch'] as $opname) {
            $points = \Voxgig\Struct\Struct::getpath($config,
                ['entity', (string)$entityName, 'op', $opname, 'points']);
            $points = is_array($points) ? array_values($points) : [];
            $canonical = array_values(array_filter($points, fn($pt) => null === ($pt['select']['$action'] ?? null)));
            $best = null;
            foreach (0 < count($canonical) ? $canonical : $points as $pt) {
                if (null === $best || ($terminal($pt) !== $terminal($best) ? $terminal($pt) :
                    count($parts($pt)) < count($parts($best)))) {
                    $best = $pt;
                }
            }
            if (null === $best) {
                continue;
            }
            $names = self::leadParams($best);
            if ($terminal($best) && 0 < count($names)) {
                return $names[count($names) - 1];
            }
            $query = is_array($best['args']['query'] ?? null) ? $best['args']['query'] : [];
            $reqd = array_values(array_filter($query, fn($arg) => true === ($arg['reqd'] ?? null)));
            if (1 === count($reqd)) {
                return (string)$reqd[0]['name'];
            }
            $fallback ??= $names[count($names) - 1] ?? null;
        }
        return $fallback ?? 'id';
    }

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'test';
        $this->active = true;
        $this->client = null;
        $this->options = null;
        $this->_netcalls = 0;
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;

        $entity_data = \Voxgig\Struct\Struct::getprop($options, 'entity');
        if (!is_array($entity_data)) {
            $entity_data = [];
        }

        $this->client->mode = 'test';
        $this->bytes = [];
        $this->seedSlots($options['binary'] ?? null);

        // Ensure entity ids are correct (walk is by value: keep its result).
        $config = $ctx->config;
        $entity_data = \Voxgig\Struct\Struct::walk($entity_data, function ($key, $val, $parent, $path) use ($config) {
            if (count($path) === 2 && is_array($val) && $key !== null) {
                $val['id'] = $key;
                $declared = self::declaredIdField($config, $path[0]);
                foreach (self::ownIdFields($config, $path[0]) as $idField) {
                    // A seed that says what its route's parameter holds keeps it.
                    if ($idField === $declared || null === ($val[$idField] ?? null)) {
                        $val[$idField] = $key;
                    }
                }
            }
            return $val;
        });

        // Wrap in object so closure mutations persist (PHP arrays are value types).
        $entity = new \stdClass();
        $entity->data = $entity_data;

        $test_fetcher = function (ProjectNameContext $fctx, string $_fullurl, array $_fetchdef) use ($entity): array {
            // Shape the mock payload the way the real API would, so the op's
            // response transform recovers the entity from it. A point carrying
            // transform.res of `body.item` describes an API that answers
            // {"item": {...}}; handing back the bare entity means the
            // transform unwraps a property that is not there and the caller
            // gets null. The mock has to agree with the model, or it only
            // ever simulates APIs whose responses happen to be unwrapped.
            // Mirrors the ts/py mocks.
            $envelope = function (mixed $data) use ($fctx): mixed {
                $point = $fctx->point ?? null;
                if ($data === null || !is_array($point)) {
                    return $data;
                }
                $transform = $point['transform'] ?? null;
                if (!is_array($transform)) {
                    return $data;
                }
                $restf = $transform['res'] ?? null;
                $key = self::itemEnvelopeKey($restf);
                if ($key !== null && is_array($data) && array_is_list($data)) {
                    return array_map(fn($item) => [$key => $item], $data);
                }
                if (!is_string($restf)) {
                    return $data;
                }
                if (!preg_match('/^`body\.(.+)`$/', $restf, $m)) {
                    return $data;
                }
                // Multi-segment on purpose: GraphQL ops unwrap body.data.<field>
                // (and body.data.<field>.<entity> for mutations), not just one level.
                $out = $data;
                foreach (array_reverse(explode('.', $m[1])) as $seg) {
                    $out = [$seg => $out];
                }
                return $out;
            };

            $respond = function (int $status, mixed $data, ?array $extra = null) use ($envelope): array {
                $payload = $envelope($data);
                $out = [
                    'status' => $status,
                    'statusText' => 'OK',
                    'json' => function () use ($payload) { return $payload; },
                    // Chunks, not text: the mock offers no text.
                    'body' => ['not-used'],
                ];
                if ($extra) {
                    foreach ($extra as $k => $v) {
                        $out[$k] = $v;
                    }
                }
                return [$out, null];
            };

            $op = $fctx->op;
            $entname = $op->entity;
            $entmap = is_array($entity->data[$entname] ?? null) ? $entity->data[$entname] : [];

            $slotkind = self::slotKind($fctx->point, $op->name,
                $fctx->config['entity'][$entname]['op']['load']['points'] ?? []);

            if ('read' === $slotkind || 'write' === $slotkind) {
                $ent = $this->slotRecord($fctx, $op, $entmap);
                return $this->slotAnswer($fctx, $ent, $_fetchdef, $slotkind, $respond);
            }

            if ($op->name === 'load') {
                $ent = $this->matching($fctx, $op, $entmap, ProjectNamePlain::sentForm($fctx->reqmatch))[0] ?? null;
                if ($ent === null) {
                    return $respond(404, null, ['statusText' => 'Not found']);
                }
                if (is_array($ent)) unset($ent['$KEY']);
                $out = \Voxgig\Struct\Struct::clone($ent);
                return $respond(200, $out);

            } elseif ($op->name === 'list') {
                $cleaned = [];
                foreach ($this->matching($fctx, $op, $entmap, ProjectNamePlain::sentForm($fctx->reqmatch)) as $e) {
                    if (is_array($e)) unset($e['$KEY']);
                    $cleaned[] = $e;
                }
                $out = \Voxgig\Struct\Struct::clone($cleaned);
                return $respond(200, $out);

            } elseif ($op->name === 'update' || $op->name === 'patch') {
                $ent = $this->matching($fctx, $op, $entmap, self::record($fctx))[0] ?? null;
                if ($ent === null) {
                    // update miss: 404, never another record
                    return $respond(404, null, ['statusText' => 'Not found']);
                }
                if (is_array($fctx->reqdata)) {
                    $ent = self::takeOver($ent, self::record($fctx));
                }
                $id = is_array($ent) ? ($ent['id'] ?? null) : null;
                if ($id !== null) {
                    $entmap[$id] = $ent;
                    $entity->data[$entname] = $entmap;
                }
                if (is_array($ent)) unset($ent['$KEY']);
                if ('parts' === $slotkind && null !== $id) {
                    $this->partsAnswer($fctx, $entname, $id, $_fetchdef);
                }
                $out = \Voxgig\Struct\Struct::clone($ent);
                return $respond(200, $out);

            } elseif ($op->name === 'remove') {
                $ent = $this->matching($fctx, $op, $entmap, ProjectNamePlain::sentForm($fctx->reqmatch))[0] ?? null;
                // Remove only the first matched entity. If nothing matches,
                // succeed as a no-op rather than erroring. An action has an
                // endpoint of its own, which leaves the record.
                $id = is_array($ent) ? ($ent['id'] ?? null) : null;
                if ($id !== null && null === self::actionOf($fctx->point)) {
                    unset($entmap[$id]);
                    $entity->data[$entname] = $entmap;
                }
                return $respond(200, null);

            } elseif ($op->name === 'create') {
                $id = self::sent($fctx, $fctx->point, 'id');
                if ($id === null || $id === '__UNDEFINED__') {
                    $id = sprintf('%04x%04x%04x%04x',
                        random_int(0, 0xFFFF), random_int(0, 0xFFFF),
                        random_int(0, 0xFFFF), random_int(0, 0xFFFF));
                }

                $ent = self::record($fctx);
                $held = null === self::actionOf($fctx->point) ? null : ($entmap[$id] ?? null);
                if (is_array($held)) {
                    $ent = self::takeOver($held, $ent);
                }
                $ent['id'] = $id;
                foreach (self::ownIdFields($fctx->config, $entname) as $idField) {
                    $ent[$idField] ??= $id;
                }
                $entmap[$id] = $ent;
                $entity->data[$entname] = $entmap;
                if (is_array($ent)) unset($ent['$KEY']);
                if ('parts' === $slotkind) {
                    $this->partsAnswer($fctx, $entname, $id, $_fetchdef);
                }
                $out = \Voxgig\Struct\Struct::clone($ent);
                return $respond(200, $out);

            } else {
                return $respond(404, null, ['statusText' => 'Unknown operation']);
            }
        };

        // Optional network behaviour simulation over the mock transport.
        // Enable per test via `SDK::test(['net' => ['latency' => ..., ...]])`.
        // When `net` is absent the mock behaves exactly as before (no
        // wrapping), so existing generated tests are unaffected. Mirrors
        // ts/src/feature/test/TestFeature.ts (makeNetsim).
        $net = \Voxgig\Struct\Struct::getprop($options, 'net');
        $ctx->utility->fetcher = !is_array($net)
            ? $test_fetcher
            : $this->makeNetsim($net, $test_fetcher);
    }

    // What a point moves: bytes out of a slot, bytes into one, or a multipart
    // body whose binary fields each fill a slot. An unnamed raw write is a
    // slot's only beside an unnamed read among the entity's load points;
    // else it is the operation's own body, and its bytes are not kept.
    public static function slotKind(mixed $point, string $opname, mixed $loads = []): ?string
    {
        if (!is_array($point)) {
            return null;
        }
        $writes = in_array($opname, ['create', 'update', 'patch'], true);
        $res = is_array($point['response'] ?? null) ? $point['response'] : [];
        $body = is_array($point['body'] ?? null) ? $point['body'] : [];
        if ('load' === $opname && 'raw' === ($res['kind'] ?? null) && true === ($res['binary'] ?? null)) {
            return 'read';
        }
        if ($writes && 'raw' === ($body['kind'] ?? null) && true === ($body['binary'] ?? null)) {
            if (null !== ($point['select']['$action'] ?? null)) {
                return 'write';
            }
            foreach (is_array($loads) ? $loads : [] as $load) {
                if (is_array($load) && null === ($load['select']['$action'] ?? null) &&
                    'read' === self::slotKind($load, 'load')) {
                    return 'write';
                }
            }
        }
        if ($writes && 'multipart' === ($body['kind'] ?? null)) {
            foreach ($body['fields'] ?? [] as $field) {
                if (is_array($field) && true === ($field['binary'] ?? null)) {
                    return 'parts';
                }
            }
        }
        return null;
    }

    private static function slotKey(string $entity, string $id, string $slot): string
    {
        return $entity . "\0" . $id . "\0" . $slot;
    }

    private static function seedBytes(mixed $value): string
    {
        if (is_string($value)) {
            return $value;
        }
        if (is_array($value)) {
            return pack('C*', ...array_map('intval', $value));
        }
        return '';
    }

    // `binary => [entity => [id => [slot => content | [data, type, digest]]]]`,
    // content a string or a list of byte values. The unnamed slot is seeded as
    // `$body`. A seeded digest is answered as given.
    public function seedSlots(mixed $seeds): void
    {
        if (!is_array($seeds)) {
            return;
        }
        foreach ($seeds as $entity => $ids) {
            foreach (is_array($ids) ? $ids : [] as $id => $slots) {
                foreach (is_array($slots) ? $slots : [] as $slot => $seed) {
                    $plain = is_array($seed) && !array_is_list($seed);
                    $stored = [
                        'data' => self::seedBytes($plain ? ($seed['data'] ?? '') : $seed),
                        'type' => $plain && is_string($seed['type'] ?? null) ? $seed['type'] : self::OCTET,
                    ];
                    if ($plain && is_string($seed['digest'] ?? null)) {
                        $stored['digest'] = $seed['digest'];
                    }
                    // A seed that names no type is served as the operation declares.
                    if (!$plain || !is_string($seed['type'] ?? null)) {
                        $stored['untyped'] = true;
                    }
                    $this->bytes[self::slotKey((string)$entity, (string)$id,
                        '$body' === $slot ? '' : (string)$slot)] = $stored;
                }
            }
        }
    }

    // Slots described, never their bytes: `[entity => [id => [slot => [size, type, etag]]]]`.
    public function slots(): array
    {
        $out = [];
        foreach (array_keys($this->bytes) as $key) {
            [$entity, $id, $slot] = explode("\0", (string)$key, 3);
            $out[$entity][$id][$slot] = $this->describeSlot($this->tagged($key));
        }
        return $out;
    }

    private function describeSlot(array $stored): array
    {
        return ['size' => strlen($stored['data']), 'type' => $stored['type'], 'etag' => $stored['etag']];
    }

    private function tagged(string $key): array
    {
        if (!isset($this->bytes[$key]['etag'])) {
            $sum = hash('sha256', $this->bytes[$key]['data'], true);
            $this->bytes[$key]['digest'] ??= 'sha-256=:' . base64_encode($sum) . ':';
            $this->bytes[$key]['etag'] = '"' . bin2hex(substr($sum, 0, 16)) . '"';
        }
        return $this->bytes[$key];
    }

    private static function bodyBytes(mixed $body): string
    {
        if (null === $body) {
            return '';
        }
        if (is_string($body)) {
            return $body;
        }
        if ($body instanceof ProjectNameBodyReader) {
            return $body->readAll();
        }
        if (is_resource($body)) {
            return (string)stream_get_contents($body);
        }
        if (is_iterable($body)) {
            $out = '';
            foreach ($body as $chunk) {
                $out .= ProjectNameBinaryUtility::toBytes($chunk);
            }
            return $out;
        }
        return ProjectNameBinaryUtility::toBytes($body);
    }

    private static function header(mixed $headers, string $name): string
    {
        foreach (is_array($headers) ? $headers : [] as $k => $v) {
            if (strtolower((string)$k) === $name) {
                return trim((string)$v);
            }
        }
        return '';
    }

    private static function etagList(string $header): array
    {
        return array_values(array_filter(array_map('trim', explode(',', $header)), fn ($t) => '' !== $t));
    }

    // The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), if any.
    private static function precondition(?array $stored, mixed $headers, bool $read): ?int
    {
        $ifMatch = self::header($headers, 'if-match');
        if ('' !== $ifMatch &&
            (null === $stored || ('*' !== $ifMatch && !in_array($stored['etag'], self::etagList($ifMatch), true)))) {
            return 412;
        }
        $ifNone = self::header($headers, 'if-none-match');
        if ('' !== $ifNone && null !== $stored) {
            $weak = array_map(fn ($t) => preg_replace('/^W\//', '', $t), self::etagList($ifNone));
            if ('*' === $ifNone || in_array($stored['etag'], $weak, true)) {
                return $read ? 304 : 412;
            }
        }
        return null;
    }

    // One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`; anything else is
    // ignored, as a server may: the whole answers.
    private static function rangeOf(string $header, int $size): array|string|null
    {
        if (1 !== preg_match('/^\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*$/i', $header, $m) || ('' === $m[1] && '' === $m[2])) {
            return null;
        }
        if ('' === $m[1]) {
            $last = (int)$m[2];
            return 0 === $last || 0 === $size ? 'none' : [max(0, $size - $last), $size - 1];
        }
        $start = (int)$m[1];
        $stop = '' === $m[2] ? $size - 1 : (int)$m[2];
        if ($size <= $start) {
            return 'none';
        }
        return $stop < $start ? null : [$start, min($stop, $size - 1)];
    }

    private static function digestHolds(string $header, string $data): bool
    {
        foreach (['sha-256' => 'sha256', 'sha-512' => 'sha512'] as $label => $algo) {
            if (1 === preg_match('/(?:^|,)\s*' . $label . '\s*=\s*:([^:]*):/i', $header, $m)) {
                return $m[1] === base64_encode(hash($algo, $data, true));
            }
        }
        return true;
    }

    // An answer of bytes: a stream in chunks, as a transport that streams gives one.
    private static function bytesAnswer(int $status, string $statusText, array $headers, ?string $data = null): array
    {
        return [[
            'status' => $status, 'statusText' => $statusText, 'headers' => $headers,
            'json' => fn () => null,
            'stream' => null === $data ? null : ('' === $data ? [] : str_split($data, self::SLOT_CHUNK)),
        ], null];
    }

    private function explainSlot(ProjectNameContext $ctx, array $stored): void
    {
        if (!is_array($ctx->ctrl->explain)) {
            return;
        }
        $test = is_array($ctx->ctrl->explain['test'] ?? null) ? $ctx->ctrl->explain['test'] : [];
        $test['slot'] = $this->describeSlot($stored);
        $ctx->ctrl->explain['test'] = $test;
    }

    // The record a slot point names by its path parameters. A point with none
    // names the entity's one record: the first by key, where more are held.
    private function slotRecord(ProjectNameContext $ctx, $op, array $entmap): ?array
    {
        $args = [];
        foreach (self::pathParams($ctx->point) as $name) {
            $args[$name] = self::sent($ctx, $ctx->point, $name);
        }
        if (0 === count($args)) {
            $keys = array_map('strval', array_keys($entmap));
            sort($keys, SORT_STRING);
            $ent = 0 < count($keys) ? $entmap[$keys[0]] : null;
        } else {
            $ent = $this->matching($ctx, $op, $entmap, $args)[0] ?? null;
        }
        if (is_array($ent)) {
            unset($ent['$KEY']);
        }
        return is_array($ent) ? $ent : null;
    }

    private function slotAnswer(ProjectNameContext $ctx, ?array $ent, array $fetchdef, string $way,
        callable $respond): array
    {
        if (null === $ent) {
            return $respond(404, null, ['statusText' => 'Not found']);
        }
        $slot = (string)($ctx->point['select']['$action'] ?? '');
        $key = self::slotKey((string)$ctx->op->entity, (string)($ent['id'] ?? ''), $slot);
        $headers = $fetchdef['headers'] ?? [];
        $stored = isset($this->bytes[$key]) ? $this->tagged($key) : null;

        if ('write' === $way) {
            $data = self::bodyBytes($fetchdef['body'] ?? null);
            if (null !== self::precondition($stored, $headers, false)) {
                return $respond(412, null, ['statusText' => 'Precondition Failed']);
            }
            if (!self::digestHolds(self::header($headers, 'repr-digest'), $data)) {
                return $respond(400, null, ['statusText' => 'Digest Mismatch']);
            }
            $type = self::header($headers, 'content-type');
            $this->bytes[$key] = ['data' => $data, 'type' => '' === $type ? self::OCTET : $type];
            $stored = $this->tagged($key);
            $this->explainSlot($ctx, $stored);
            return $respond(200, \Voxgig\Struct\Struct::clone($ent), ['headers' => ['etag' => $stored['etag']]]);
        }

        if (null === $stored) {
            return $respond(404, null, ['statusText' => 'Not found']);
        }
        $this->explainSlot($ctx, $stored);

        $size = strlen($stored['data']);
        // A type that the read does not declare gives way to the one that it does.
        $media = \Voxgig\Struct\Struct::getpath($ctx->point, 'response.media');
        $undeclared = true === ($stored['untyped'] ?? null) ||
            !ProjectNameTransfer::declaredType($ctx->point, ProjectNameTransfer::essence($stored['type']));
        $type = $undeclared && is_string($media) ? $media : $stored['type'];
        $tags = ['etag' => $stored['etag'], 'accept-ranges' => 'bytes', 'repr-digest' => $stored['digest']];
        $failed = self::precondition($stored, $headers, true);
        if (412 === $failed) {
            return self::bytesAnswer(412, 'Precondition Failed', []);
        }
        if (304 === $failed) {
            return self::bytesAnswer(304, 'Not Modified', ['etag' => $stored['etag']]);
        }

        $ifRange = self::header($headers, 'if-range');
        $range = '' === $ifRange || $ifRange === $stored['etag'] ?
            self::rangeOf(self::header($headers, 'range'), $size) : null;
        if ('none' === $range) {
            return self::bytesAnswer(416, 'Range Not Satisfiable', ['content-range' => "bytes */{$size}"]);
        }
        if (is_array($range)) {
            [$first, $last] = $range;
            return self::bytesAnswer(206, 'Partial Content', $tags + [
                'content-type' => $type, 'content-length' => (string)($last - $first + 1),
                'content-range' => "bytes {$first}-{$last}/{$size}"], substr($stored['data'], $first, $last - $first + 1));
        }
        return self::bytesAnswer(200, 'OK', $tags + ['content-type' => $type,
            'content-length' => (string)$size], $stored['data']);
    }

    // A multipart write fills a slot per binary field, named for the field; a
    // list field keeps its last part.
    private function partsAnswer(ProjectNameContext $ctx, string $entity, mixed $id, array $fetchdef): void
    {
        $binary = [];
        foreach ($ctx->point['body']['fields'] ?? [] as $field) {
            if (is_array($field) && true === ($field['binary'] ?? null)) {
                $binary[] = $field['name'];
            }
        }
        $type = self::header($fetchdef['headers'] ?? [], 'content-type');
        if (1 !== preg_match('/boundary=(?:"([^"]+)"|([^;\s]+))/i', $type, $m)) {
            return;
        }
        $boundary = '' !== $m[1] ? $m[1] : $m[2];
        $data = self::bodyBytes($fetchdef['body'] ?? null);
        $chunks = explode('--' . $boundary, $data);
        array_shift($chunks);
        foreach ($chunks as $chunk) {
            if (str_starts_with($chunk, '--')) {
                break;
            }
            $split = explode("\r\n\r\n", substr($chunk, 2), 2);
            if (2 !== count($split)) {
                continue;
            }
            [$head, $part] = $split;
            if (1 !== preg_match('/content-disposition:[^\r\n]*;\s*name="([^"]*)"/i', $head, $nm) ||
                !in_array($nm[1], $binary, true)) {
                continue;
            }
            $ctype = 1 === preg_match('/^content-type:\s*([^\r\n]*)$/im', $head, $tm) ? trim($tm[1]) : '';
            $this->bytes[self::slotKey($entity, (string)$id, $nm[1])] = [
                'data' => substr($part, 0, strlen($part) - 2), 'type' => '' === $ctype ? self::OCTET : $ctype];
        }
    }

    /**
     * Wrap a transport with simulated network conditions: latency (fixed or
     * {min,max} midpoint), a budget of first-N failures (`failTimes` ->
     * `failStatus`), first-N connection errors (`errorTimes`), or a hard
     * `offline` outage. Counter-driven, so simulations are deterministic
     * across a test. Mirrors ts/src/feature/test/TestFeature.ts makeNetsim.
     */
    public function makeNetsim(array $net, callable $inner): callable
    {
        $this->_netcalls = 0;

        $pick_latency = function () use ($net): float {
            $l = $net['latency'] ?? null;
            if ($l === null) {
                return 0.0;
            }
            if (is_numeric($l)) {
                return $l < 0 ? 0.0 : (float)$l;
            }
            if (!is_array($l)) {
                return 0.0;
            }
            $min = (int)($l['min'] ?? 0);
            $max = isset($l['max']) && is_numeric($l['max']) ? (int)$l['max'] : $min;
            return $max <= $min ? (float)$min : (float)($min + (($max - $min) >> 1));
        };

        $sleep = function (mixed $ms, array $fetchdef) use ($net): bool {
            return $this->_wait($ms, $net['sleep'] ?? null, $fetchdef);
        };
        $faults = ProjectNameTransfer::bodyFaults($net['body'] ?? null,
            fn (mixed $ms) => $this->_wait($ms, $net['sleep'] ?? null, []));

        return function (ProjectNameContext $fctx, string $url, array $fetchdef) use ($net, $inner, $pick_latency, $sleep, $faults): array {
            $this->_netcalls++;
            $call = $this->_netcalls;

            if (($net['offline'] ?? null) === true) {
                if ($sleep($pick_latency(), $fetchdef)) {
                    return [null, $this->_aborted($fctx)];
                }
                return [null, $fctx->make_error('netsim_offline',
                    "Simulated network offline (URL was: \"{$url}\")")];
            }
            if ($call <= (int)($net['errorTimes'] ?? 0)) {
                if ($sleep($pick_latency(), $fetchdef)) {
                    return [null, $this->_aborted($fctx)];
                }
                return [null, $fctx->make_error('netsim_conn',
                    "Simulated connection error (call {$call})")];
            }
            if ($call <= (int)($net['failTimes'] ?? 0)) {
                if ($sleep($pick_latency(), $fetchdef)) {
                    return [null, $this->_aborted($fctx)];
                }
                $status = is_numeric($net['failStatus'] ?? null) ? (int)$net['failStatus'] : 503;
                return [[
                    'status' => $status,
                    'statusText' => 'Simulated Failure',
                    'body' => ['not-used'],
                    'json' => function () { return null; },
                    'headers' => [],
                ], null];
            }
            if ($sleep($pick_latency(), $fetchdef)) {
                return [null, $this->_aborted($fctx)];
            }
            [$res, $err] = $inner($fctx, $url, $fetchdef);
            return [$faults($fctx, $res, $fetchdef), $err];
        };
    }

    // PHP holds an array key such as '8' as an integer, so a number is compared as text.
    private static function text(mixed $val): mixed
    {
        return is_int($val) || is_float($val) ? ProjectNamePlain::wireText($val) : $val;
    }

    // The stored records a call means: those that hold what buildArgs asks
    // for, under the name, its alias or the place `id.from` gives it. The
    // route the call took may ask for more, or take it from the entity. Most
    // seeds name no parent, so that rules out only another value.
    private function matching(ProjectNameContext $ctx, $op, array $entmap, mixed $args): array
    {
        $alias = $op->alias ?? null;
        $idfrom = \Voxgig\Struct\Struct::getpath($ctx->config, ['entity', $op->entity, 'id', 'from']);
        $needs = self::needs($ctx, $args);
        $query = [];
        foreach ($this->buildArgs($ctx, $op, $args)['$AND'] ?? [] as $clause) {
            $query += $clause['$OR'][0] ?? [];
        }

        $means = function (array $ent) use ($alias, $idfrom, $needs, $query): bool {
            $held = function (string $name) use ($ent, $idfrom): array {
                $from = is_array($idfrom) ? ($idfrom[$name] ?? null) : null;
                $vals = [$ent[$name] ?? null,
                    is_string($from) ? \Voxgig\Struct\Struct::getpath($ent, explode('.', $from)) : null];
                return array_filter(array_map([self::class, 'text'], $vals), fn($val) => null !== $val);
            };
            foreach ($query as $name => $val) {
                $other = is_array($alias) ? ($alias[$name] ?? null) : null;
                $vals = [...$held((string)$name), null === $other ? null : self::text($ent[$other] ?? null)];
                if (null !== $val && '__UNDEFINED__' !== $val && !in_array(self::text($val), $vals, true)) {
                    return false;
                }
            }
            foreach ($needs as $name => $val) {
                $vals = array_map(['\Voxgig\Struct\Struct', 'stringify'],
                    array_filter($held((string)$name), fn($one) => !is_array($one)));
                if ([] !== $vals && !in_array($val, $vals, true)) {
                    return false;
                }
            }
            return true;
        };
        // An item that is no record holds none of the names a call asks by.
        return array_values(array_filter($entmap, fn($ent) => $means(is_array($ent) ? $ent : [])));
    }

    // What the route a call took requires, as text, by name.
    private static function needs(ProjectNameContext $ctx, mixed $args): array
    {
        $point = $ctx->point;
        $needs = [];
        if (!is_array($point) || null !== ($point['select']['$action'] ?? null)) {
            return $needs;
        }
        foreach (['params', 'query'] as $kind) {
            foreach ($point['args'][$kind] ?? [] as $arg) {
                $name = $arg['name'] ?? 'id';
                $val = 'query' === $kind ? (is_array($args) ? ($args[$name] ?? null) : null)
                    : self::sent($ctx, $point, $name);
                if (true === ($arg['reqd'] ?? null) && 'id' !== $name
                    && null !== $val && '__UNDEFINED__' !== $val) {
                    $needs[$name] = \Voxgig\Struct\Struct::stringify(self::text($val));
                }
            }
        }
        return $needs;
    }

    /**
     * Build a structured `$AND` query from the request match/data dict,
     * matching the TS test feature's buildArgs in ts/src/feature/test/TestFeature.ts.
     *
     * For each key in $args that is 'id' OR a required-param key on the
     * current operation point, emit a `$OR` clause matching the key (and
     * its alias, if any) against the supplied value.
     */
    public function buildArgs(ProjectNameContext $ctx, $op, $args): array
    {
        // If args is empty/missing, return an empty $AND so select() matches
        // every entry — the TS test feature relies on this for empty-match
        // load against fixture entries.
        $keys = is_array($args) ? \Voxgig\Struct\Struct::keysof($args) : [];

        $opname = is_object($op) ? ($op->name ?? null) : (\Voxgig\Struct\Struct::getprop($op, 'name'));

        // An entity keeps its name private, behind get_name(); a context
        // with no entity has the name its operation was resolved for.
        $entityName = (is_object($ctx->entity) && method_exists($ctx->entity, 'get_name'))
            ? $ctx->entity->get_name()
            : (is_object($op) ? ($op->entity ?? null) : \Voxgig\Struct\Struct::getprop($op, 'entity'));

        // Resolve required-param names from the op's last point. Defensive:
        // any missing piece falls back to "no required params".
        $reqd_names = [];
        if (is_string($opname) && is_string($entityName) && isset($ctx->config)) {
            // Pick the entity's own endpoint, not a cross-reference from
            // another resource that also returns it — the same rule
            // MakePoint falls back to, so the seed-data query is built from
            // the endpoint the request will actually be sent to: a terminal
            // `{id}` marks a record route, and failing that the shallower
            // path wins.
            $points = \Voxgig\Struct\Struct::getpath(
                $ctx->config,
                ['entity', $entityName, 'op', $opname, 'points']
            );
            if (is_array($points)) {
                $plain = array_values(array_filter($points, fn($p) => null === self::actionOf($p)));
                $points = [] === $plain ? $points : $plain;
            }
            $point = \Voxgig\Struct\Struct::getelem($points, 0);
            if (is_array($points)) {
                $point_parts_len = function ($p) {
                    $parts = \Voxgig\Struct\Struct::getprop($p, 'parts');
                    return is_array($parts) ? count($parts) : 0;
                };
                $point_terminal_param = function ($p) {
                    $parts = \Voxgig\Struct\Struct::getprop($p, 'parts');
                    if (!is_array($parts) || 0 === count($parts)) {
                        return false;
                    }
                    $last = $parts[count($parts) - 1];
                    return is_string($last) && 0 === strpos($last, '{');
                };
                foreach ($points as $cand) {
                    if ($point_terminal_param($cand) !== $point_terminal_param($point)) {
                        if ($point_terminal_param($cand)) {
                            $point = $cand;
                        }
                    } elseif ($point_parts_len($cand) < $point_parts_len($point)) {
                        $point = $cand;
                    }
                }
            }
            // Path AND query: a path-only read misses a query-addressed
            // record (e.g. GET /result?trace_id=), which has no path param.
            $params = is_array($point) ? ($point['args']['params'] ?? null) : null;
            $query = is_array($point) ? ($point['args']['query'] ?? null) : null;
            foreach ([$params, $query] as $arglist) {
                if (is_array($arglist)) {
                    foreach ($arglist as $p) {
                        if (is_array($p) && (($p['reqd'] ?? false) === true)) {
                            $n = $p['name'] ?? null;
                            if ($n !== null) {
                                $reqd_names[] = $n;
                            }
                        }
                    }
                }
            }
        }

        $alias = is_object($op) ? ($op->alias ?? null) : \Voxgig\Struct\Struct::getprop($op, 'alias');
        $qand = [];

        $idpath = function ($leaf) use ($ctx, $entityName) {
            return is_string($entityName) && isset($ctx->config)
                ? \Voxgig\Struct\Struct::getpath($ctx->config, ['entity', $entityName, 'id', $leaf]) : null;
        };

        // With no id in the call, the entity's held id (or composite parts) stands in.
        if (!is_array($args) || null === ($args['id'] ?? null)) {
            $parts = $idpath('parts');
            if (!is_array($parts)) {
                $parts = 'list' === $opname ? [] : ['id'];
            }
            foreach ($parts as $part) {
                $pname = (string) $part;
                if (!in_array($pname, $keys, true) &&
                    (self::held($ctx->match, $pname) || self::held($ctx->data, $pname))) {
                    $keys[] = $pname;
                }
            }
        }

        $idfrom = $idpath('from');

        foreach ($keys as $k) {
            $is_id = ($k === 'id');
            $in_reqd = in_array($k, $reqd_names, true);
            if ($is_id || $in_reqd) {
                $v = self::sent($ctx, $ctx->point, (string)$k);
                $ka = \Voxgig\Struct\Struct::getprop($alias, $k);

                $qor = [[$k => $v]];
                if ($ka !== null) {
                    $qor[] = [$ka => $v];
                }

                // An alternative, never a replacement: a seed keeping the
                // parameter flat is still found.
                $kf = is_array($idfrom) ? ($idfrom[$k] ?? null) : null;
                if (is_string($kf) && $kf !== $k) {
                    $nest = $v;
                    foreach (array_reverse(explode('.', $kf)) as $seg) {
                        $nest = [$seg => $nest];
                    }
                    $qor[] = $nest;
                }

                $qand[] = ['$OR' => $qor];
            }
        }

        return ['$AND' => $qand];
    }

    private static function held($src, string $key): bool
    {
        $arr = is_array($src) ? $src : (is_object($src) ? (array) $src : []);
        $v = $arr[$key] ?? null;
        return null !== $v && '__UNDEFINED__' !== $v;
    }
}
