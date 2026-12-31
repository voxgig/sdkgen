import {
  cmp,
  File,
  Content,
  cleanSkips,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


// The canary sweep, as TestClean_ts emits it: every credential slot holds a
// distinctive value, every diagnostic feature this SDK ships is switched on
// with a capturing sink, a real operation runs through every outcome, and
// every string that leaves is searched for the canaries and their forms;
// further sweeps search for bytes and a capability URL. Clean off MUST show each.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target } = props

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  File({ name: 'CleanTest.' + target.ext }, () =>
    Content(render(model.const.Name, auth, cleanSkips(model))))
})


function phpstr(s: string): string {
  return "'" + String(s).replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'"
}


function render(Name: string, auth: {
  suppressed: boolean, where: string, name: string, basic: boolean
}, skips: { body: string, raw: string[], answer: string }): string {
  const lower = Name.toLowerCase()

  return `<?php
declare(strict_types=1);

// ${Name} SDK clean test
//
// The canary sweep: every credential slot holds a distinctive value, every
// diagnostic feature this SDK ships is switched on with a capturing sink, a
// real operation runs through every outcome, and every string that leaves
// is searched for the canaries and their encoded forms; a second sweep does
// the same for a body of bytes. With clean off the canary MUST show.

require_once __DIR__ . '/../${lower}_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\\Framework\\TestCase;

class CleanTest extends TestCase
{
    // Generated: the credential's wire placement is fixed when the SDK is
    // built.
    private const AUTH = [
        'suppressed' => ${auth.suppressed ? 'true' : 'false'},
        'where' => ${phpstr(auth.where)},
        'name' => ${phpstr(auth.name)},
        'basic' => ${auth.basic ? 'true' : 'false'},
    ];

    // Generated: why no body of bytes is swept, '' where a write sends one,
    // and why no answer is.
    private const NO_BODY = ${phpstr(skips.body)};
    private const NO_ANSWER = ${phpstr(skips.answer)};

    // Generated: the operations that answer a plain call with text or bytes.
    private const RAW_ANSWERS = [${skips.raw.map(phpstr).join(', ')}];

    private const CANARY = [
        'credential' => 'CANARY-APIKEY-k9x2m7q4p1',
        'secret' => 'CANARY-SECRET-w3e8r5t2y6',
        'header' => 'CANARY-HEADER-z1x4c7v0b3',
        'value' => 'CANARY-VALUE-n5m8b2v9c4',
        'config' => 'CANARY-CONFIG-h6j3k8l2m5',
    ];

    private const MASK = '[redacted]';

    // The marker a body of bytes carries.
    private const CONTENT = 'CANARY-CONTENT-b7n3v9x1c5';

    // The marker a response of bytes carries.
    private const RESPONSE = 'CANARY-RESPONSE-k2m8q4w6z0';

    // A secret that the SDK is never told of, which only its field's name gives away.
    private const FIELD = 'CANARY-FIELD-h4g7j2k9l1';

    // A capability URL: another origin's presigned address, with a marker in
    // its path and in a query value.
    private const CAP_HOST = 'files.example.net';
    private const CAP_PATH = 'CANARY-CAPPATH-r6t1y8u3i5';
    private const CAP_SIG = 'CANARY-CAPSIG-o2p7a4s9d3';
    // What a signed URL states beside its signature, which no mask may hide.
    private const PLAIN = ['host', '3600', 'application/x-canary-plain', 'attachment; filename=plain.bin'];
    private const CAPABILITY = 'https://' . self::CAP_HOST . '/' . self::CAP_PATH . '/object.bin?sig=' .
        self::CAP_SIG . '&x0=host&x1=3600&x2=application%2Fx-canary-plain' .
        '&x3=attachment%3B%20filename%3Dplain.bin';

    // Every form a canary can travel in.
    private static function forms(): array
    {
        $out = [];
        foreach (self::CANARY as $v) {
            $out[] = $v;
            $out[] = base64_encode($v);
            $out[] = rawurlencode($v);
        }
        $out[] = base64_encode(self::CANARY['credential'] . ':' . self::CANARY['secret']);
        foreach (self::records() as $v) {
            $out[] = $v;
            $out[] = base64_encode($v);
            $out[] = rawurlencode($v);
        }
        return $out;
    }

    // Every other credential record holds a canary of its own, which the client
    // registers by the record's secret flag, wherever the model moves it.
    private static function records(): array
    {
        $filled = self::credential(self::CANARY['credential'], self::CANARY['secret']);
        $out = [];
        foreach (${Name}Schema::option() as $id => $entry) {
            if (true === ($entry['active'] ?? null) && true === ($entry['secret'] ?? null)
                && null === ${Name}TestRunner::walk($filled, ${Name}TestRunner::settingPath((string)$id))) {
                $out[(string)$id] = 'CANARY-RECORD' . count($out) . '-' .
                    preg_replace('/[^A-Za-z0-9]/', '', (string)$id) . '-q7w3e1';
            }
        }
        return $out;
    }

    // The options the client's set binds, its credential's first.
    private static function keys(): array
    {
        return ${Name}TestRunner::setIds(${Name}TestRunner::setOf());
    }

    // The values a sweep's client registers. Where the client takes no
    // credential, nothing else registers the credential canary the scenarios quote.
    private static function values(): array
    {
        return array_merge([self::CANARY['value']], [] === self::keys() ? [self::CANARY['credential']] : []);
    }

    private static function credential(mixed $value, mixed $second = null): array
    {
        return ${Name}TestRunner::credential($value, $second);
    }

    // Header maps keep the caller's spelling; the assertion should not care.
    private static function header(mixed $map, string $name): mixed
    {
        if (is_object($map)) {
            $map = get_object_vars($map);
        }
        if (!is_array($map)) {
            return null;
        }
        foreach ($map as $k => $v) {
            if (strtolower((string)$k) === strtolower($name)) {
                return $v;
            }
        }
        return null;
    }

    private static function leaks(string $text): array
    {
        $found = [];
        foreach (self::forms() as $f) {
            if (str_contains($text, $f)) {
                $found[] = $f;
            }
        }
        return $found;
    }

    private static function capability_leaks(string $text): array
    {
        $found = [];
        foreach ([self::CAP_PATH, self::CAP_SIG] as $v) {
            foreach ([$v, base64_encode($v), rawurlencode($v)] as $f) {
                if (str_contains($text, $f)) {
                    $found[] = $f;
                }
            }
        }
        return $found;
    }

    // How many of the texts a client masks are ones that the capability URL holds.
    private static function kept(object $sdk): int
    {
        return count(array_filter($sdk->get_root_ctx()->cleancfg->values, fn (string $value): bool =>
            [] !== array_filter([self::CAPABILITY, ...self::PLAIN],
                fn (string $held): bool => str_contains($held, $value))));
    }

    // The forms bytes travel in once copied: a string prints as its text,
    // and a dump of one shows its byte values (which print_r and var_export
    // key by index), hex or base64.
    private static function content_leaks(string $text, string $marker = self::CONTENT): array
    {
        $flat = preg_replace('/\\s+/', '', $text) ?? $text;
        $values = preg_replace(['/\\[\\d+\\]=>/', '/\\b\\d+=>/'], [',', ''], $flat) ?? $flat;
        $found = [];
        if (str_contains($text, $marker)) {
            $found[] = 'text';
        }
        if (str_contains($values, implode(',', unpack('C*', $marker)))) {
            $found[] = 'byte values';
        }
        if (str_contains(strtolower($flat), bin2hex($marker))) {
            $found[] = 'hex';
        }
        if (str_contains($flat, base64_encode($marker))) {
            $found[] = 'base64';
        }
        return $found;
    }

    // Every way a caller renders a value: json and print_r for all of them,
    // var_export where it walks the whole graph (a record, an error), and
    // the error's own message and string form.
    public static function surfaces(string $name, mixed $val): array
    {
        // Xdebug's develop mode writes every frame's arguments onto the
        // exception at the throw; that is a debugger's view, like err.ctx.
        for ($e = $val instanceof \\Throwable ? $val : null; null !== $e; $e = $e->getPrevious()) {
            if (property_exists($e, 'xdebug_message')) {
                unset($e->xdebug_message);
            }
        }

        $out = [];
        $push = function (string $kind, callable $fn) use (&$out, $name): void {
            try {
                $text = $fn();
                if (is_string($text)) {
                    $out[] = ['name' => $name . ':' . $kind, 'text' => $text];
                }
            } catch (\\Throwable $_e) {
                // A renderer that refuses the value is not a surface.
            }
        };
        $push('json', fn () => json_encode($val, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE));
        $push('print_r', fn () => print_r($val, true));
        if (is_array($val) || $val instanceof \\Throwable) {
            $push('var_export', fn () => var_export($val, true));
        }
        if ($val instanceof \\Throwable) {
            $push('message', fn () => $val->getMessage());
            $push('string', fn () => (string)$val);
        }
        return $out;
    }

    private static function response(int $status, mixed $data, array $headers = []): array
    {
        $h = ['content-type' => 'application/json'];
        foreach ($headers as $k => $v) {
            $h[strtolower((string)$k)] = $v;
        }
        return [
            'status' => $status,
            'statusText' => $status < 400 ? 'OK' : 'ERR',
            'headers' => $h,
            'json' => function () use ($data) { return $data; },
            'body' => json_encode($data),
        ];
    }

    // A response under the type it declares, as the default transport hands one
    // on: read into text, and marked where it did not read as JSON. Bytes unless
    // the caller says what it holds.
    private static function text_response(int $status, string $type, string $text = self::RESPONSE): array
    {
        $data = json_decode($text, true);
        return [
            'status' => $status,
            'statusText' => $status < 400 ? 'OK' : 'ERR',
            'headers' => ['content-type' => $type],
            'json' => function () use ($data) { return $data; },
            'body' => $text,
            'unreadable' => JSON_ERROR_NONE !== json_last_error(),
        ];
    }

    // Each scenario is a transport answering the [response, err] pair the
    // fetcher contract names.
    private static function scenarios(): array
    {
        return [
            'ok' => function (string $_url, array $_fetchdef): array {
                return [self::response(200, ['id' => 'i1', 'name' => 'n1'],
                    ['x-session-token' => 'RESP-TOKEN-a1b2c3d4e5']), null];
            },
            'notfound' => function (string $_url, array $_fetchdef): array {
                return [self::response(404, ['error' => 'no such record']), null];
            },
            'server' => function (string $_url, array $_fetchdef): array {
                return [self::response(500, ['error' => 'boom']), null];
            },
            // A transport failure quotes the URL, query credential included.
            'transport' => function (string $url, array $_fetchdef): array {
                return [null, new \\RuntimeException('socket hang up (URL was: "' . $url .
                    '?key=' . self::CANARY['credential'] . '")')];
            },
            // The SDK's own error, its code quoting a registered value.
            'coded' => function (string $_url, array $_fetchdef): array {
                return [null, new ${Name}Error('denied_' . self::CANARY['credential'], 'coded failure')];
            },
            // A body that is not JSON: the fetcher answers no parsed body.
            'notjson' => function (string $_url, array $_fetchdef): array {
                return [[
                    'status' => 200,
                    'statusText' => 'OK',
                    'headers' => [],
                    'json' => function () { return null; },
                    'body' => '<html>',
                ], null];
            },
        ];
    }

    // True when this SDK was generated with the named feature.
    private static function has_feature(string $name): bool
    {
        $config = ${Name}Config::shared_config();
        $f = $config['feature'] ?? [];
        return is_array($f) && isset($f[$name]);
    }

    // Captures the serialised context from inside the pipeline: what a hook
    // author would hand to a logger. It also keeps the operation context,
    // the one place the explain record can be read back from.
    // What the watchers capture, kept out of the SDK's object graph: with
    // clean off, var_export of an error walks into the watcher, and text it
    // held would be rendered again on every later capture.
    public static array $captures = [];

    private static function capture_feature(\\ArrayObject $sinks): ${Name}BaseFeature
    {
        $key = count(self::$captures);
        self::$captures[$key] = $sinks;
        return new class ($key) extends ${Name}BaseFeature {
            public mixed $last = null;

            public function __construct(private int $sinkkey)
            {
                parent::__construct();
                $this->name = 'capture';
                $this->version = '0.0.1';
                $this->active = true;
            }

            private function take(string $name, mixed $val): void
            {
                $sinks = CleanTest::$captures[$this->sinkkey];
                foreach (CleanTest::surfaces($name, $val) as $s) {
                    $sinks[] = $s;
                }
            }

            public function PrePoint(${Name}Context $ctx): void
            {
                $this->last = $ctx;
            }

            public function PreRequest(${Name}Context $ctx): void
            {
                $this->take('ctx@PreRequest', $ctx);
            }

            public function PreResponse(${Name}Context $ctx): void
            {
                $this->take('ctx@PreResponse', $ctx);
            }

            // The SDK's own error as a hook reads it, which an observability
            // feature logs.
            public function PreUnexpected(${Name}Context $ctx): void
            {
                $this->take('ctx@PreUnexpected', $ctx);
                if ($ctx->ctrl->err instanceof ${Name}Error) {
                    $this->take('ctrl.err@PreUnexpected', $ctx->ctrl->err);
                }
            }
        };
    }

    // Asks each call, once it has its answer, whether it hides the plain words.
    private static function plain_feature(\\ArrayObject $seen): ${Name}BaseFeature
    {
        return new class ($seen, implode(' ', self::PLAIN)) extends ${Name}BaseFeature {
            public function __construct(private \\ArrayObject $seen, private string $words)
            {
                parent::__construct();
                $this->name = 'plain';
                $this->version = '0.0.1';
                $this->active = true;
            }

            public function PreResponse(${Name}Context $ctx): void
            {
                $this->seen[] = ($ctx->utility->clean)($ctx, $this->words);
            }
        };
    }

    // Captures the request data as a hook would log it, before the spec
    // exists and after: the other place a raw body sits, and the only one a
    // stream does.
    private static function reqdata_feature(\\ArrayObject $sinks): ${Name}BaseFeature
    {
        $key = count(self::$captures);
        self::$captures[$key] = $sinks;
        return new class ($key) extends ${Name}BaseFeature {
            public function __construct(private int $sinkkey)
            {
                parent::__construct();
                $this->name = 'reqdata';
                $this->version = '0.0.1';
                $this->active = true;
            }

            private function take(string $name, ${Name}Context $ctx): void
            {
                $sinks = CleanTest::$captures[$this->sinkkey];
                foreach (CleanTest::surfaces($name, ($ctx->utility->clean)($ctx, $ctx->reqdata)) as $s) {
                    $sinks[] = $s;
                }
            }

            public function PreSpec(${Name}Context $ctx): void
            {
                $this->take('reqdata@PreSpec', $ctx);
            }

            public function PreRequest(${Name}Context $ctx): void
            {
                $this->take('reqdata@PreRequest', $ctx);
            }
        };
    }

    // A feature that throws from inside the pipeline, quoting the request
    // it saw: an error make_error never handled.
    // Its PreUnexpected variant throws where that hook fires: make_error.
    private static function throw_feature(bool $response = true, bool $unexpected = false): ${Name}BaseFeature
    {
        return new class ($response, $unexpected) extends ${Name}BaseFeature {
            public function __construct(private bool $response, private bool $unexpected)
            {
                parent::__construct();
                $this->name = 'throwhook';
                $this->version = '0.0.1';
                $this->active = true;
            }

            public function PreResponse(${Name}Context $ctx): void
            {
                if ($this->response) {
                    throw new \\RuntimeException('hook saw ' . json_encode($ctx->spec));
                }
            }

            public function PreUnexpected(${Name}Context $ctx): void
            {
                if ($this->unexpected) {
                    throw new \\RuntimeException('hook saw ' . json_encode($ctx->spec));
                }
            }
        };
    }

    // A feature that throws a foreign exception whose string code, as some
    // drivers set one, quotes a registered value.
    private static function coded_throw_feature(string $failcode): ${Name}BaseFeature
    {
        return new class ($failcode) extends ${Name}BaseFeature {
            public function __construct(private string $failcode)
            {
                parent::__construct();
                $this->name = 'codedhook';
                $this->version = '0.0.1';
                $this->active = true;
            }

            public function PreResponse(${Name}Context $ctx): void
            {
                throw new class ('coded hook failure', $this->failcode) extends \\RuntimeException {
                    public function __construct(string $msg, string $code)
                    {
                        parent::__construct($msg);
                        $this->code = $code;
                    }
                };
            }
        };
    }

    // A feature whose stream fails while the caller iterates it, quoting a
    // credential.
    private static function stream_throw_feature(string $key): ${Name}BaseFeature
    {
        return new class ($key) extends ${Name}BaseFeature {
            public function __construct(private string $key)
            {
                parent::__construct();
                $this->name = 'streamthrow';
                $this->version = '0.0.1';
                $this->active = true;
            }

            public function PreDone(${Name}Context $ctx): void
            {
                $key = $this->key;
                $ctx->result->stream = function () use ($key): \\Generator {
                    throw new \\RuntimeException('stream saw ' . $key);
                    yield null;
                };
            }
        };
    }

    // A stream that succeeds, so the pipeline's terminal step never runs.
    private static function stream_ok_feature(): ${Name}BaseFeature
    {
        return new class () extends ${Name}BaseFeature {
            public function __construct()
            {
                parent::__construct();
                $this->name = 'streamok';
                $this->version = '0.0.1';
                $this->active = true;
            }

            public function PreDone(${Name}Context $ctx): void
            {
                $data = $ctx->result->resdata;
                $items = is_array($data) && array_is_list($data) ? $data : (null === $data ? [] : [$data]);
                $ctx->result->stream = function () use ($items): \\Generator {
                    yield from $items;
                };
            }
        };
    }

    // Offline, as every generated suite is: test mode resolves a required
    // server variable to test-<name>, and with the test feature off the
    // scenario's own transport answers.
    private static function offline(array $opts): array
    {
        if (self::has_feature('test')) {
            $feature = is_array($opts['feature'] ?? null) ? $opts['feature'] : [];
            $feature['test'] = array_merge(['active' => false],
                is_array($feature['test'] ?? null) ? $feature['test'] : []);
            $opts['feature'] = $feature;
        }
        return array_merge($opts, ['test' => ['active' => true]]);
    }

    // A signing scheme places no credential in the request: its signature is
    // written on the transport's own copy, which no diagnostic reads.
    private static function signs(): bool
    {
        $sdk = self::construct(self::credential(self::CANARY['credential'], self::CANARY['secret']));
        $name = ${Name}TestRunner::walk(${Name}TestRunner::atHome($sdk->options), 'auth.scheme');
        foreach ($sdk->get_root_ctx()->config['sets'] ?? [] as $set) {
            if (null !== $name && $name === ($set['name'] ?? null)) {
                return [] === array_filter($set['scheme'] ?? [],
                    fn ($s) => 'hmac' !== ($s['kind'] ?? null));
            }
        }
        return false;
    }

    // A client the sweep cannot build leaves nothing swept: a harness error,
    // not a leak.
    private static function construct(array $opts): ${Name}SDK
    {
        try {
            return ${Name}TestRunner::extendedClient(self::offline($opts));
        } catch (\\Throwable $e) {
            throw new \\RuntimeException('clean harness: the client could not be constructed, ' .
                'so nothing was swept: ' . $e->getMessage(), 0, $e);
        }
    }

    private static function make_sdk(
        callable $respond, \\ArrayObject $sinks, ?array $cleanopts = null, array $extra = [],
        ?array $auth = null
    ): array
    {
        $feature = self::diagnostics($sinks);

        $watcher = self::capture_feature($sinks);

        $opts = self::credential(self::CANARY['credential'], self::CANARY['secret']) + [
            'headers' => ['X-Custom-Token' => self::CANARY['header']],
            'clean' => array_merge(['values' => self::values()], $cleanopts ?? []),
            'extend' => array_merge([$watcher], $extra),
            'utility' => [
                'fetcher' => function (${Name}Context $_ctx, string $url, array $fetchdef) use ($respond): array {
                    return $respond($url, $fetchdef);
                },
            ],
        ];
        if (0 < count($feature)) {
            $opts['feature'] = $feature;
        }
        foreach (self::records() as $id => $value) {
            ${Name}TestRunner::place($opts, ${Name}TestRunner::settingPath($id), $value);
        }
        if (null !== $auth) {
            $opts['auth'] = $auth;
        }

        return [self::construct($opts), $watcher];
    }

    // Every diagnostic feature this SDK ships, on, each with a capturing sink.
    private static function diagnostics(\\ArrayObject $sinks): array
    {
        $capture = function (string $name) use ($sinks): callable {
            return function (mixed $rec) use ($name, $sinks): void {
                foreach (self::surfaces($name, $rec) as $s) {
                    $sinks[] = $s;
                }
            };
        };

        $feature = [];
        if (self::has_feature('log')) {
            $feature['log'] = ['active' => true, 'logger' => $capture('log')];
        }
        if (self::has_feature('debug')) {
            $feature['debug'] = ['active' => true, 'trace' => true, 'sink' => $capture('debug')];
        }
        if (self::has_feature('audit')) {
            $feature['audit'] = ['active' => true, 'sink' => $capture('audit')];
        }
        if (self::has_feature('telemetry')) {
            $feature['telemetry'] = ['active' => true, 'exporter' => $capture('telemetry')];
        }
        if (self::has_feature('cost')) {
            $feature['cost'] = ['active' => true, 'sink' => $capture('cost')];
        }
        if (self::has_feature('metrics')) {
            $feature['metrics'] = ['active' => true];
        }
        if (self::has_feature('clienttrack')) {
            $feature['clienttrack'] = ['active' => true];
        }
        if (self::has_feature('retry')) {
            $feature['retry'] = ['active' => true, 'count' => 1, 'delay' => ['min' => 0]];
        }
        return $feature;
    }

    // An entity accessor is a capitalised client method whose result answers
    // get_name(), as the feature corpus runner finds them.
    private static function accessors(object $plain): array
    {
        $found = [];
        foreach (get_class_methods($plain) as $m) {
            if (!preg_match('/^[A-Z]/', $m)) {
                continue;
            }
            try {
                $ent = $plain->$m();
            } catch (\\Throwable $_e) {
                continue;
            }
            if (!is_object($ent) || !method_exists($ent, 'get_name')) {
                continue;
            }
            $found[$ent->get_name()] = $m;
        }
        ksort($found);
        return $found;
    }

    // The first operation that completes against a plain 200: with no
    // arguments, else with every path parameter its points declare filled
    // in. With data asked for, the first whose answer the SDK reads.
    private static function usable_op(bool $data = false): ?array
    {
        $plain = self::construct(self::credential(self::CANARY['credential']) + [
            'utility' => [
                'fetcher' => function (${Name}Context $_ctx, string $_url, array $_fetchdef): array {
                    return [self::response(200, ['id' => 'i1']), null];
                },
            ],
        ]);

        $found = self::accessors($plain);

        $rank = ['list' => 0, 'load' => 1];
        $entities = ${Name}Config::shared_config()['entity'] ?? [];
        foreach ($found as $entname => $accessor) {
            $ent = $plain->$accessor();
            $ops = array_values(array_filter(['list', 'load', 'create', 'update', 'patch', 'remove'],
                function (string $op) use ($ent): bool {
                    return method_exists($ent, $op);
                }));
            usort($ops, function (string $a, string $b) use ($rank): int {
                return ($rank[$a] ?? 2) <=> ($rank[$b] ?? 2);
            });
            foreach ($ops as $op) {
                if ($data && in_array($entname . '.' . $op, self::RAW_ANSWERS, true)) {
                    continue;
                }
                $filled = [];
                foreach ((array)($entities[$entname]['op'][$op]['points'] ?? []) as $point) {
                    foreach ((array)($point['args']['params'] ?? []) as $p) {
                        if (is_string($p['name'] ?? null)) {
                            $filled[$p['name']] = 'p1';
                        }
                    }
                }
                foreach ([[], $filled] as $match) {
                    try {
                        $plain->$accessor()->$op($match, []);
                        return ['accessor' => $accessor, 'op' => $op, 'match' => $match];
                    } catch (\\Throwable $_e) {
                        continue;
                    }
                }
            }
        }
        return null;
    }

    // The first operation with a point that is wanted, with every path
    // parameter of that point filled in and its action named; and that point.
    private static function point_op(callable $wanted): ?array
    {
        $plain = self::construct(self::credential(self::CANARY['credential']));
        $entities = ${Name}Config::shared_config()['entity'] ?? [];
        foreach (self::accessors($plain) as $entname => $accessor) {
            $ops = (array)($entities[$entname]['op'] ?? []);
            ksort($ops);
            foreach ($ops as $op => $opdef) {
                if (!method_exists($plain->$accessor(), (string)$op)) {
                    continue;
                }
                foreach ((array)($opdef['points'] ?? []) as $point) {
                    if (!$wanted($point, (string)$op)) {
                        continue;
                    }
                    $match = self::given($point);
                    if (null !== ($point['select']['$action'] ?? null)) {
                        $match['$action'] = $point['select']['$action'];
                    }
                    return ['accessor' => $accessor, 'op' => (string)$op, 'match' => $match, 'point' => $point];
                }
            }
        }
        return null;
    }

    // A write that sends a raw body the model marks binary.
    private static function binary_op(): ?array
    {
        return self::point_op(fn (array $point, string $op): bool => in_array($op, ['create', 'patch', 'update'], true)
            && is_array($point['body'] ?? null)
            && 'raw' === ($point['body']['kind'] ?? null) && true === ($point['body']['binary'] ?? null));
    }

    // One whose answer hands out a link to a file.
    private static function link_op(): ?array
    {
        return self::point_op(fn (array $point, string $_op): bool => is_array($point['links'] ?? null));
    }

    // Skips a sweep of a body of bytes, where no write sends one.
    private function skip_body(): void
    {
        $this->assertNotSame('', self::NO_BODY,
            'a write of this SDK sends a binary body, and no accessor reaches it');
        $this->markTestSkipped(self::NO_BODY);
    }

    // Every value this SDK accepts as a raw body. A stream is read once, so
    // each run is handed its own.
    private static function carriers(string $path): array
    {
        return [
            'string' => fn () => self::CONTENT,
            'stream' => function () {
                $stream = fopen('php://memory', 'r+b');
                fwrite($stream, self::CONTENT);
                rewind($stream);
                return $stream;
            },
            'file' => fn () => fopen($path, 'rb'),
        ];
    }

    // What a call on a point must give: each path parameter, and each field
    // its selector requires.
    private static function given(array $point): array
    {
        $match = [];
        foreach ((array)($point['args']['params'] ?? []) as $p) {
            if (is_string($p['name'] ?? null)) {
                $match[$p['name']] = 'p1';
            }
        }
        foreach ((array)($point['select']['exist'] ?? []) as $name) {
            $match[(string)$name] ??= 'p1';
        }
        return $match;
    }

    // Every transfer this SDK can make: a slot's read and a slot's write, as
    // the entity's own table (the generator's one definition of a slot)
    // names them, with what its point needs filled in.
    private static function binary_slots(): array
    {
        $plain = self::construct(self::credential(self::CANARY['credential']));
        $entities = ${Name}Config::shared_config()['entity'] ?? [];
        $out = [];
        foreach (self::accessors($plain) as $entname => $accessor) {
            $class = new \\ReflectionClass($plain->$accessor());
            $table = $class->hasConstant('BINARY_SLOTS') ? (array)$class->getConstant('BINARY_SLOTS') : [];
            foreach (['load', 'update', 'patch', 'create'] as $op) {
                foreach ((array)($entities[$entname]['op'][$op]['points'] ?? []) as $point) {
                    $res = $point['response'] ?? null;
                    $body = $point['body'] ?? null;
                    $slot = $table[(string)($point['select']['$action'] ?? '')] ?? [];
                    $read = 'load' === $op && 'load' === ($slot['read'] ?? null) && is_array($res)
                        && 'raw' === ($res['kind'] ?? null) && true === ($res['binary'] ?? null);
                    $write = 'load' !== $op && $op === ($slot['write'] ?? null) && is_array($body)
                        && 'raw' === ($body['kind'] ?? null) && true === ($body['binary'] ?? null);
                    if (!$read && !$write) {
                        continue;
                    }
                    $out[] = ['accessor' => $accessor, 'slot' => (string)($point['select']['$action'] ?? ''),
                        'way' => $read ? 'read' : 'write', 'match' => self::given($point),
                        'media' => $read ? ($res['media'] ?? null) : ($body['media'] ?? null)];
                }
            }
        }
        return $out;
    }

    private const FAR = ['ok', 'denied', 'transport'];

    // The transport's exchange, scripted: the API redirects every request to
    // the capability URL, and that origin answers as far says, in the shape
    // the default transport hands on: a 2xx file read as a stream of chunks,
    // anything else read whole, and a request that got no answer as the
    // message the transport gives. The SDK's own redirect loop runs on it.
    private static function far_fetch(string $far, array $slot, array &$hops): callable
    {
        return function (string $url, array $def) use ($far, $slot, &$hops): array {
            $hops[] = $url;
            if (!str_starts_with($url, 'https://' . self::CAP_HOST . '/')) {
                $get = 'GET' === strtoupper((string)($def['method'] ?? 'GET'));
                return [[
                    'status' => $get ? 302 : 307,
                    'statusText' => 'Found',
                    'headers' => ['location' => self::CAPABILITY],
                    'json' => fn () => null,
                    'body' => '',
                ], null];
            }
            $head = ['content-location' => $url];
            if ('transport' === $far) {
                return [null, 'Could not resolve host: ' . self::CAP_HOST . ' (URL was: "' . $url . '")'];
            }
            if ('denied' === $far) {
                $denied = ['error' => 'signature expired', 'url' => $url];
                return [['url' => $url, 'body' => json_encode($denied, JSON_UNESCAPED_SLASHES)] +
                    self::response(403, $denied, $head), null];
            }
            if ('read' === $slot['way']) {
                return [[
                    'status' => 200,
                    'statusText' => 'OK',
                    'url' => $url,
                    'headers' => $head + ['content-type' => (string)$slot['media']],
                    'json' => fn () => null,
                    'stream' => (function () { yield self::CONTENT; })(),
                ], null];
            }
            return [self::response(200, ['id' => 'p1'], $head) + ['url' => $url], null];
        };
    }

    // A live client, as a transfer's redirect is followed only live, sending
    // through the scripted exchange; the other origin is one a write may
    // follow to when listed.
    private static function capability_sdk(
        \\ArrayObject $sinks, bool $listed, callable $fetch, ?array $cleanopts = null, array $extra = []
    ): array
    {
        $feature = self::diagnostics($sinks);
        $feature['binary'] = ['active' => false, 'hosts' => $listed ? [self::CAP_HOST] : []];
        // Live, a signing scheme is refused without its feature.
        if (self::signs()) {
            $feature['hmac'] = ['active' => true];
        }
        $watcher = self::capture_feature($sinks);
        try {
            $sdk = ${Name}TestRunner::extendedClient(self::credential(self::CANARY['credential'],
                self::CANARY['secret']) + [
                'base' => 'https://api.example.test',
                'feature' => $feature,
                'extend' => [$watcher, ...$extra],
                'clean' => array_merge(['values' => self::values()], $cleanopts ?? []),
                'system' => ['fetch' => $fetch],
            ]);
        } catch (\\Throwable $e) {
            throw new \\RuntimeException('clean harness: the client could not be constructed, ' .
                'so nothing was swept: ' . $e->getMessage(), 0, $e);
        }
        return [$sdk, $watcher];
    }

    private static function transfer(
        object $sdk, object $watcher, array $slot, array $ctrl, \\ArrayObject $sinks
    ): ?\\Throwable
    {
        $held = $ctrl['explain'] ?? null;
        $accessor = $slot['accessor'];
        $entity = $sdk->$accessor();
        $entity->data_set($slot['match']);
        $entity->match_set($slot['match']);
        $handle = '' === $slot['slot'] ? $entity->binary() : $entity->binary($slot['slot']);
        $out = null;
        $err = null;
        try {
            $out = 'read' === $slot['way'] ? $handle->bytes(null, $ctrl) : $handle->put(self::CONTENT, null, $ctrl);
        } catch (\\Throwable $e) {
            $err = $e;
        }
        foreach (array_merge(
            null === $err ? [] : self::surfaces('error', $err),
            null === $out ? [] : self::surfaces('result', $out),
            self::surfaces('match', $entity->match_get())
        ) as $s) {
            $sinks[] = $s;
        }
        $last = $watcher->last;
        $explain = null !== $last && is_array($last->ctrl->explain) ? $last->ctrl->explain : null;
        if (null !== $explain) {
            foreach (self::surfaces('explain', $explain) as $s) {
                $sinks[] = $s;
            }
        }
        if (null !== $held && $held !== $explain) {
            foreach (self::surfaces('explain:held', $held) as $s) {
                $sinks[] = $s;
            }
        }
        foreach (self::surfaces('sdk', $sdk) as $s) {
            $sinks[] = $s;
        }
        return $err;
    }

    private static function drive(
        object $sdk, object $watcher, array $target, array $ctrl, \\ArrayObject $sinks, array $data = []
    ): array
    {
        // What the caller passed and keeps; an array, so the call cannot
        // change it, but it is searched like the record the watcher reads.
        $held = $ctrl['explain'] ?? null;
        $accessor = $target['accessor'];
        $op = $target['op'];
        $entity = $sdk->$accessor();
        $out = null;
        $err = null;
        try {
            $out = $entity->$op(array_merge($target['match'], $data), $ctrl);
        } catch (\\Throwable $e) {
            $err = $e;
        }

        if (null !== $err) {
            foreach (self::surfaces('error', $err) as $s) {
                $sinks[] = $s;
            }
        }
        if (null !== $out) {
            foreach (self::surfaces('result', $out) as $s) {
                $sinks[] = $s;
            }
        }
        // Raw, as a caller copying the match into another query reads it.
        foreach (self::surfaces('match', $entity->match_get()) as $s) {
            $sinks[] = $s;
        }

        $explain = null;
        $last = $watcher->last;
        if (null !== $last && is_array($last->ctrl->explain)) {
            $explain = $last->ctrl->explain;
            foreach (self::surfaces('explain', $explain) as $s) {
                $sinks[] = $s;
            }
        }
        if (null !== $held && $held !== $explain) {
            foreach (self::surfaces('explain:held', $held) as $s) {
                $sinks[] = $s;
            }
        }

        return [$err, $explain];
    }

    // Each text states the canary in a field that a cleaned structure masks by name.
    private static function answers(): array
    {
        return [
            'json' => ['application/json',
                '{ "id":"i1", "access_token" : "' . self::FIELD . '", "size": 12345678901234567890 }'],
            'nested' => ['application/json',
                json_encode(['id' => 'i1', 'note' => json_encode(['password' => self::FIELD])])],
            'events' => ['text/event-stream', 'data: {"token":"' . self::FIELD . "\\"}\\n\\ndata: {\\"id\\":\\"i1\\"}\\n"],
            'lines' => ['application/json', "{\\"id\\":\\"i1\\"}\\n{\\"apikey\\":\\"" . self::FIELD . "\\"}\\n"],
            'cut' => ['application/json', '{"id":"i1","access_token":"' . self::FIELD],
        ];
    }

    // An answer that holds the link wherever the point says one stands, in the
    // record its response transform takes.
    private static function handed(array $target, int $status): array
    {
        $record = ['id' => 'i1'];
        $headers = [];
        foreach ($target['point']['links'] as $link) {
            if (str_starts_with($link['url'], 'header:')) {
                // Another URL than the record's, which its mask would hide.
                $headers[substr($link['url'], 7)] = str_replace(self::CAP_HOST, 'other.example.net', self::CAPABILITY);
            } else {
                ${Name}TestRunner::place($record, $link['url'], self::CAPABILITY);
            }
        }
        $body = 'list' === $target['op'] ? [$record] : $record;
        if (1 === preg_match('/^\`body\\.(.+)\`\\z/', (string)($target['point']['transform']['res'] ?? ''), $at)) {
            $whole = [];
            ${Name}TestRunner::place($whole, $at[1], $body);
            $body = $whole;
        }
        return self::response($status, $body, $headers);
    }

    // The entity that a call resolves to is the caller's data, not a diagnostic.
    private static function diagnostic(\\ArrayObject $sinks): array
    {
        return array_filter($sinks->getArrayCopy(), fn (array $s): bool => !str_starts_with($s['name'], 'result:'));
    }

    public function test_no_credential_leaves_the_sdk_in_any_form(): void
    {
        $this->with_trace_args(fn () => $this->sweep());
    }

    private function with_trace_args(callable $run): void
    {
        // PHP records a frame's arguments unless the ini says otherwise, and
        // they hold every context the failing frames were handed: clean strips
        // them, which the sweep sees only with them recorded. A production ini
        // switches them off, so the sweep switches them on.
        $args = ini_set('zend.exception_ignore_args', '0');
        // Frameworks turn every notice into an exception (PHPUnit 8 did too);
        // one thrown mid-pipeline must still leave clean.
        set_error_handler(static function (int $no, string $str, string $file, int $line): bool {
            throw new \\ErrorException($str, 0, $no, $file, $line);
        });
        try {
            $run();
        } finally {
            restore_error_handler();
            if (false !== $args) {
                ini_set('zend.exception_ignore_args', $args);
            }
        }
    }

    private const VARIANTS = [
        'throw' => [],
        'explain' => ['explain' => ['on' => true]],
        'nothrow' => ['throw' => false, 'explain' => ['on' => true]],
    ];

    private function sweep(): void
    {
        $target = self::usable_op();
        if (null === $target) {
            $this->markTestSkipped('no operation of this SDK completes against a plain 200; nothing to sweep');
        }

        $sinks = new \\ArrayObject();
        $errors = [];
        $explains = [];

        foreach (self::scenarios() as $sname => $respond) {
            foreach (self::VARIANTS as $vname => $ctrl) {
                [$sdk, $watcher] = self::make_sdk($respond, $sinks);
                [$err, $explain] = self::drive($sdk, $watcher, $target, $ctrl, $sinks);
                $key = $sname . '/' . $vname;
                if (null !== $err) {
                    $errors[$key] = $err;
                }
                if (null !== $explain) {
                    $explains[$key] = $explain;
                }
                foreach ([...self::surfaces('sdk', $sdk), ...self::surfaces('retry', $sdk->_retry ?? [])] as $s) {
                    $sinks[] = $s;
                }
            }
        }

        // A name given at run time replaces the declared one: the match leaves
        // out whichever name prepare_auth placed. A set of several schemes
        // takes no name.
        if (count(${Name}TestRunner::setOf()['scheme'] ?? []) < 2) {
            [$sdk, $watcher] = self::make_sdk(self::scenarios()['ok'], $sinks, null, [], ['name' => 'zzcred']);
            self::drive($sdk, $watcher, $target, [], $sinks);
        }

        // A credential mistyped as a map is rejected by validation, whose
        // message quotes the value it rejected.
        foreach ([] === self::keys() ? [] : [['clean' => ['values' => [self::CANARY['value']]]], []]
            as $cleanblock) {
            $rejected = null;
            try {
                new ${Name}SDK(${Name}TestRunner::atPath(self::offline(
                    self::credential(['value' => self::CANARY['credential']]) + $cleanblock)));
            } catch (\\Throwable $e) {
                $rejected = $e;
            }
            $this->assertNotNull($rejected, 'a credential mistyped as a map should be rejected');
            foreach (self::surfaces('rejected', $rejected) as $s) {
                $sinks[] = $s;
            }
        }

        // An error a feature hook throws, quoting the request, skips make_error.
        // PreUnexpected fires only in make_error, which the variant throwing
        // there alone reaches through a 404.
        foreach ([['ok', self::throw_feature()], ['ok', self::throw_feature(true, true)],
            ['notfound', self::throw_feature(false, true)]] as [$sname, $hook]) {
            [$hooked, $hwatcher] = self::make_sdk(self::scenarios()[$sname], $sinks, null, [$hook]);
            [$hookerr, $_hexplain] = self::drive($hooked, $hwatcher, $target, ['explain' => ['on' => true]], $sinks);
            $this->assertNotNull($hookerr, 'the throwing hook should fail the operation');
        }

        // Iterating a stream runs inside the same catch path as the operation,
        // and the explain record is cleaned however it ends. The caller's copy
        // is its own, so the record is read back as the watcher saw it.
        foreach ([['stream', [self::stream_throw_feature(self::CANARY['credential'])]],
            ['stream-ok', [self::stream_ok_feature()]], ['stream-plain', []]] as [$name, $extra]) {
            [$streamed, $swatcher] = self::make_sdk(self::scenarios()['ok'], $sinks, null, $extra);
            $streamerr = null;
            try {
                $accessor = $target['accessor'];
                foreach ($streamed->$accessor()->stream($target['op'], ['reqmatch' => $target['match']],
                    ['ctrl' => ['explain' => ['on' => true]]]) as $_item) {
                }
            } catch (\\Throwable $e) {
                $streamerr = $e;
            }
            $this->assertSame('stream' === $name, null !== $streamerr, $name . ': only the failing stream throws');
            if (null !== $streamerr) {
                foreach (self::surfaces($name, $streamerr) as $s) {
                    $sinks[] = $s;
                }
            }
            $explain = $swatcher->last->ctrl->explain ?? [];
            $this->assertGreaterThan(1, count((array)$explain), $name . ': the explain record was not filled');
            foreach (self::surfaces($name . ':explain', $explain) as $s) {
                $sinks[] = $s;
            }
        }

        // A registered value used as a property name is masked; names that
        // mask alike are all kept.
        $named = ($hooked->get_utility()->clean)($hooked->get_root_ctx(),
            [self::CANARY['header'] => 1, self::CANARY['value'] => 2, 'plain' => 3]);
        $this->assertSame([self::MASK => 1, self::MASK . '#1' => 2, 'plain' => 3], $named);
        foreach (self::surfaces('named', $named) as $s) {
            $sinks[] = $s;
        }

        // A foreign exception a hook throws, its string code quoting the key.
        [$codedhook, $cwatcher] = self::make_sdk(self::scenarios()['ok'], $sinks, null,
            [self::coded_throw_feature('denied_' . self::CANARY['credential'])]);
        [$codederr, $_cexplain] = self::drive($codedhook, $cwatcher, $target, [], $sinks);
        $this->assertNotNull($codederr, 'the coded hook should fail the operation');

        // The generated config's own clean block is read beside the caller's,
        // and is not changed by it. In test mode, where a required option is
        // not asked for.
        $cfgclean = ['keys' => ['zzsens'], 'values' => [self::CANARY['config']]];
        $config = ['options' => ${Name}TestRunner::atPath(['clean' => $cfgclean])];
        $util = $hooked->get_utility();
        $cfgctx = new ${Name}Context([
            'utility' => $util,
            'config' => $config,
            'options' => ${Name}TestRunner::atPath([
                'clean' => ['values' => [self::CANARY['value']]], 'test' => ['active' => true]]),
        ], null);
        $cfgctx->options = ($util->make_options)($cfgctx);
        $seeded = ($util->clean)($cfgctx, 'config ' . self::CANARY['config'] . ' caller ' . self::CANARY['value']);
        $sinks[] = ['name' => 'config-clean', 'text' => (string)$seeded];
        $this->assertSame('config ' . self::MASK . ' caller ' . self::MASK, $seeded);
        $this->assertSame(['my_zzsens' => self::MASK, 'other' => 'y'],
            ($util->clean)($cfgctx, ['my_zzsens' => 'x', 'other' => 'y']));
        $this->assertSame($cfgclean, ${Name}TestRunner::atHome($config['options'])['clean'] ?? null);

        // With no clean option at all, the schema defaults still apply.
        $respond404 = self::scenarios()['notfound'];
        $bwatcher = self::capture_feature($sinks);
        $bare = self::construct(self::credential(self::CANARY['credential'], self::CANARY['secret']) + [
            'headers' => ['X-Custom-Token' => self::CANARY['header']],
            'extend' => [$bwatcher],
            'utility' => [
                'fetcher' => function (${Name}Context $_ctx, string $url, array $fetchdef) use ($respond404): array {
                    return $respond404($url, $fetchdef);
                },
            ],
        ]);
        [$bareerr, $_bexplain] = self::drive($bare, $bwatcher, $target, ['explain' => ['on' => true]], $sinks);
        $this->assertNotNull($bareerr, 'the 404 should fail');

        // A feature's name is not a field name: only the sensitive names
        // inside its settings register. Seeded records keyed by entity name
        // and id are not read, and nor are rbac's rules, keyed by entity and
        // operation names.
        $featured = self::construct(self::credential(self::CANARY['credential']) + [
            'feature' => [
                'zzsecrets' => ['active' => false, 'kind' => 'PLAINSETTING-q8w2e4r6'],
                'zzfeat' => ['active' => false, 'apitoken' => 'FEATTOKEN-z9y8x7w6'],
                'rbac' => ['active' => false, 'rules' => ['zztoken.load' => 'PLAINRULE-k7j5h3g1']],
                'test' => ['active' => false, 'entity' => [
                    'zztoken' => ['ZZTOKEN01' => ['note' => 'PLAINRECORD-t5r3e1w9']]]],
            ],
        ]);
        $fclean = $featured->get_utility()->clean;
        $fplain = $fclean($featured->get_root_ctx(), 'kind PLAINSETTING-q8w2e4r6');
        $ftoken = $fclean($featured->get_root_ctx(), 'token FEATTOKEN-z9y8x7w6');
        $frecord = $fclean($featured->get_root_ctx(), 'record PLAINRECORD-t5r3e1w9');
        $frule = $fclean($featured->get_root_ctx(), 'rule PLAINRULE-k7j5h3g1');

        // The clean registry holds every credential in plain form, and is no option.
        $held = ${Name}TestRunner::atHome(self::construct(self::credential(self::CANARY['credential']))->options);
        $heldjson = (string)json_encode($held, JSON_PARTIAL_OUTPUT_ON_ERROR);
        if ([] !== self::keys()) {
            $this->assertSame(self::CANARY['credential'], ${Name}TestRunner::walk($held, self::keys()[0]));
        }
        $this->assertSame([], self::leaks(preg_replace('/' . preg_quote(json_encode(self::CANARY['credential']), '/') . '/',
            '', $heldjson, 1)), 'options carries a credential beyond the option the caller set: ' . $heldjson);

        $leaked = [];
        $excerpt = '';
        foreach ($sinks as $s) {
            $found = self::leaks($s['text']);
            if (0 < count($found)) {
                $leaked[] = $s['name'] . ' [' . implode(', ', $found) . ']';
                if ('' === $excerpt) {
                    // Where the first leak sits, so a failure names its path.
                    $at = strpos($s['text'], $found[0]);
                    $excerpt = "\\n" . $s['name'] . ' near the leak: ' .
                        substr($s['text'], max(0, $at - 600), 700);
                }
            }
        }

        // The one line the generator's compile lane reads.
        fwrite(STDERR, sprintf("clean: swept %d surface(s), %d leak(s)\\n",
            count($sinks), count($leaked)));
        $records = array_keys(self::records());
        fwrite(STDERR, 'clean: ' . count($records) . ' other credential record(s) carried a canary' .
            ([] === $records ? '' : ': ' . implode(', ', array_map(
                fn ($id) => ${Name}TestRunner::pathOf((string)$id), $records))) . "\\n");

        $this->assertSame([], $leaked, 'credential leaked through: ' . implode('; ', $leaked) . $excerpt);

        // The positive half: the slot the credential travelled in is masked,
        // and an unregistered token in a response header is masked by name.
        $notfound = $errors['notfound/throw'] ?? null;
        $this->assertInstanceOf(${Name}Error::class, $notfound, 'the 404 scenario must throw');
        $this->assertSame(404, $notfound->status);
        $spec = $notfound->spec;
        if (!self::AUTH['suppressed'] && !self::signs()) {
            if ('query' === self::AUTH['where']) {
                $this->assertSame(self::MASK,
                    self::header(self::header($spec, 'query'), self::AUTH['name']));
            } elseif ('cookie' === self::AUTH['where']) {
                $this->assertStringContainsString(self::MASK,
                    (string)self::header(self::header($spec, 'headers'), 'cookie'));
            } else {
                $this->assertStringEndsWith(self::MASK,
                    (string)self::header(self::header($spec, 'headers'), self::AUTH['name']));
            }
        }
        $this->assertSame(self::MASK, self::header(self::header($spec, 'headers'), 'x-custom-token'));

        $coded = $errors['coded/throw'] ?? null;
        $this->assertInstanceOf(${Name}Error::class, $coded, 'the coded scenario must throw');
        $this->assertSame('denied_' . self::MASK, $coded->sdk_code);
        $this->assertSame('denied_' . self::MASK, $codederr->getCode());

        if (self::has_feature('retry')) {
            [$retried, $rwatcher] = self::make_sdk(self::scenarios()['transport'], new \\ArrayObject());
            self::drive($retried, $rwatcher, $target, [], new \\ArrayObject());
            $this->assertStringContainsString('?key=' . self::MASK, $retried->_retry['retries'][0]['error']);
        }

        $this->assertSame('kind PLAINSETTING-q8w2e4r6', $fplain);
        $this->assertSame('token ' . self::MASK, $ftoken);
        $this->assertSame('record PLAINRECORD-t5r3e1w9', $frecord);
        $this->assertSame('rule PLAINRULE-k7j5h3g1', $frule);

        $explained = $explains['ok/explain'] ?? [];
        $this->assertNotNull($explained['result'] ?? null, 'the explain record should carry the result');
        $this->assertSame(self::MASK,
            self::header(self::header($explained['result'], 'headers'), 'x-session-token'));
    }

    public function test_the_sweep_can_see_a_leak_clean_switched_off_shows_the_credential(): void
    {
        $this->without_trace_args(fn () => $this->leak_control());
    }

    private function without_trace_args(callable $run): void
    {
        // With clean off nothing strips the trace arguments, and var_export
        // renders the whole context through them: 43 MB of text on a
        // 31-operation API. The control proves the sweep sees a raw
        // value, which the arguments are not needed for.
        $args = ini_set('zend.exception_ignore_args', '1');
        try {
            $run();
        } finally {
            if (false !== $args) {
                ini_set('zend.exception_ignore_args', $args);
            }
        }
    }

    private function leak_control(): void
    {
        $target = self::usable_op();
        if (null === $target) {
            $this->markTestSkipped('no operation of this SDK completes against a plain 200; nothing to sweep');
        }

        $sinks = new \\ArrayObject();
        [$sdk, $watcher] = self::make_sdk(self::scenarios()['notfound'], $sinks, ['active' => false]);
        [$err, $_explain] = self::drive($sdk, $watcher, $target, [], $sinks);
        $this->assertNotNull($err);

        // Explaining a failure must not cost it its error.
        $discard = new \\ArrayObject();
        [$esdk, $ewatcher] = self::make_sdk(self::scenarios()['notfound'], $discard, ['active' => false]);
        [$explained, $_eexplain] = self::drive($esdk, $ewatcher, $target, ['explain' => ['on' => true]], $discard);
        $this->assertSame($err->getMessage(), $explained?->getMessage(), 'with clean off, explain lost the error');

        $leaked = 0;
        foreach ($sinks as $s) {
            if (0 < count(self::leaks($s['text']))) {
                $leaked++;
            }
        }
        $this->assertGreaterThan(0, $leaked, 'with clean off, nothing showed the canary: the sweep is blind');

        if (!self::AUTH['suppressed'] && !self::signs()) {
            $text = (string)json_encode($err instanceof ${Name}Error ? $err->spec : null);
            // Of two schemes that share a name, only the later one's value
            // goes out.
            $given = [self::CANARY['credential'], self::CANARY['secret'], ...array_values(self::records()),
                base64_encode(self::CANARY['credential'] . ':' . self::CANARY['secret'])];
            $this->assertNotSame([], array_filter($given, fn ($v) => str_contains($text, $v)),
                'the raw spec should carry the credential when clean is off');
        }
    }

    public function test_a_clean_setting_registers_nothing_where_the_model_places_it(): void
    {
        $util = new ${Name}Utility();
        $ctx = new ${Name}Context([
            'utility' => $util,
            'config' => ['options' => []],
            'options' => ${Name}TestRunner::atPath(['clean' => ['keys' => ['key', 'pass']]]),
        ], null);
        $ctx->options = ($util->make_options)($ctx);

        $this->assertSame('a key,pass b', ($util->clean)($ctx, 'a key,pass b'));
        $this->assertSame(['pass' => self::MASK], ($util->clean)($ctx, ['pass' => 'v']));
    }

    public function test_no_body_of_bytes_leaves_the_sdk_in_any_form(): void
    {
        $this->with_trace_args(fn () => $this->content_sweep());
    }

    private function content_sweep(): void
    {
        $target = self::binary_op();
        if (null === $target) {
            $this->skip_body();
        }

        $sinks = new \\ArrayObject();
        $given = [];
        $sent = [];
        $errors = [];
        $explains = [];

        $path = (string)tempnam(sys_get_temp_dir(), 'clean');
        file_put_contents($path, self::CONTENT);
        try {
            $carriers = self::carriers($path);
            foreach ($carriers as $carrier => $make) {
                foreach (array_slice(self::scenarios(), 0, 4, true) as $sname => $respond) {
                    foreach (self::VARIANTS as $vname => $ctrl) {
                        $key = $carrier . '/' . $sname . '/' . $vname;
                        // The transport is where the bytes are meant to arrive, whole.
                        $seen = function (string $url, array $fetchdef) use ($respond, $key, &$sent): array {
                            $sent[$key] = $fetchdef['body'] ?? null;
                            return $respond($url, $fetchdef);
                        };
                        [$sdk, $watcher] = self::make_sdk($seen, $sinks, null, [self::reqdata_feature($sinks)]);
                        $given[$key] = $make();
                        [$err, $explain] = self::drive($sdk, $watcher, $target, $ctrl, $sinks,
                            ['$body' => $given[$key]]);
                        if (null !== $err) {
                            $errors[$key] = $err;
                        }
                        if (null !== $explain) {
                            $explains[$key] = $explain;
                        }
                        foreach (self::surfaces('sdk', $sdk) as $s) {
                            $sinks[] = $s;
                        }
                    }
                }
            }

            $leaked = [];
            foreach ($sinks as $s) {
                $found = self::content_leaks($s['text']);
                if (0 < count($found)) {
                    $leaked[] = $s['name'] . ' [' . implode(', ', $found) . ']';
                }
            }

            // The one line the generator's compile lane reads.
            fwrite(STDERR, sprintf("clean: content swept %d surface(s), %d leak(s)\\n",
                count($sinks), count($leaked)));

            $this->assertSame(0, count($leaked),
                'a body of bytes leaked through: ' . implode('; ', array_unique($leaked)));

            // The request itself is untouched: what the transport was handed
            // is the body.
            foreach (array_keys($carriers) as $carrier) {
                $body = $sent[$carrier . '/notfound/throw'] ?? null;
                $this->assertSame(self::CONTENT, is_resource($body) ? stream_get_contents($body) : $body,
                    $carrier . ': the transport was not handed the body');
            }

            // The positive half: where the body was, what describes it now
            // is. A stream is read into the spec before the first attempt, so
            // there it is bytes.
            $media = $target['point']['body']['media'] ?? null;
            $desc = ['binary$' => 'bytes', 'size' => strlen(self::CONTENT), 'type' => $media];
            $stream = ['binary$' => 'stream', 'type' => $media];
            foreach (array_keys($carriers) as $carrier) {
                $failed = $errors[$carrier . '/notfound/throw'] ?? null;
                $this->assertInstanceOf(${Name}Error::class, $failed, $carrier . ': the 404 scenario must throw');
                $this->assertSame($desc, $failed->spec['body'] ?? null, $carrier . ': the thrown spec');
                $explained = $explains[$carrier . '/ok/explain'] ?? [];
                $this->assertSame($desc, $explained['spec']['body'] ?? null, $carrier . ': the explain record');
                // The explained fetch keeps the size of what was sent, never
                // the body.
                $fetched = $explained['fetchdef'] ?? [];
                $this->assertArrayNotHasKey('body', $fetched, $carrier . ': the explained fetch definition');
                $this->assertSame(strlen(self::CONTENT), $fetched['bodySize'] ?? null,
                    $carrier . ': the explained fetch definition');

                // The sources lifted from the request data hold what the
                // caller gave: a stream is a stream there, and an equal string
                // is the body wherever it sits.
                $ctx = $failed->ctx();
                $body = $given[$carrier . '/notfound/throw'];
                $held = ($ctx->utility->clean)($ctx, ['sources' => $ctx->sources, 'copy' => self::CONTENT]);
                $this->assertSame(is_string($body) ? $desc : $stream, $held['sources']['$body'] ?? null,
                    $carrier . ': the request data');
                $this->assertSame($desc, $held['copy'] ?? null, $carrier . ': an equal string');
                $this->assertSame($body, $ctx->sources['$body'] ?? null, $carrier . ': the live request data');
                $this->assertArrayNotHasKey('$body', $ctx->reqdata,
                    $carrier . ': the body is lifted out of the request data');
            }
        } finally {
            foreach ($given as $body) {
                if (is_resource($body)) {
                    fclose($body);
                }
            }
            unlink($path);
        }
    }

    public function test_the_sweep_can_see_a_body_clean_switched_off_shows_the_bytes(): void
    {
        $this->without_trace_args(fn () => $this->content_control());
    }

    private function content_control(): void
    {
        $target = self::binary_op();
        if (null === $target) {
            $this->skip_body();
        }

        $path = (string)tempnam(sys_get_temp_dir(), 'clean');
        file_put_contents($path, self::CONTENT);
        try {
            foreach (self::carriers($path) as $carrier => $make) {
                $sinks = new \\ArrayObject();
                [$sdk, $watcher] = self::make_sdk(self::scenarios()['notfound'], $sinks, ['active' => false]);
                $body = $make();
                [$err, $_explain] = self::drive($sdk, $watcher, $target, [], $sinks, ['$body' => $body]);
                if (is_resource($body)) {
                    fclose($body);
                }
                $this->assertNotNull($err, $carrier . ': the 404 scenario must throw');

                $leaked = 0;
                foreach ($sinks as $s) {
                    if (0 < count(self::content_leaks($s['text']))) {
                        $leaked++;
                    }
                }
                $this->assertGreaterThan(0, $leaked,
                    $carrier . ': with clean off, nothing showed the bytes: the sweep is blind');
            }
        } finally {
            unlink($path);
        }
    }

    public function test_no_response_of_bytes_leaves_the_sdk_in_any_form(): void
    {
        $this->with_trace_args(fn () => $this->response_sweep());
    }

    private function response_sweep(): void
    {
        $target = self::usable_op(true);
        if (null === $target) {
            $this->markTestSkipped(self::NO_ANSWER);
        }

        $sinks = new \\ArrayObject();
        $errors = [];

        foreach ([200, 404, 500] as $status) {
            foreach (self::VARIANTS as $vname => $ctrl) {
                $respond = fn (string $_url, array $_fetchdef): array =>
                    [self::text_response($status, 'audio/wav'), null];
                [$sdk, $watcher] = self::make_sdk($respond, $sinks);
                [$err, $_explain] = self::drive($sdk, $watcher, $target, $ctrl, $sinks);
                if (null !== $err) {
                    $errors[$status . '/' . $vname] = $err;
                }
                foreach (self::surfaces('sdk', $sdk) as $s) {
                    $sinks[] = $s;
                }
            }
        }

        $leaked = [];
        foreach ($sinks as $s) {
            $found = self::content_leaks($s['text'], self::RESPONSE);
            if (0 < count($found)) {
                $leaked[] = $s['name'] . ' [' . implode(', ', $found) . ']';
            }
        }

        // The one line the generator's compile lane reads.
        fwrite(STDERR, sprintf("clean: response swept %d surface(s), %d leak(s)\\n",
            count($sinks), count($leaked)));

        $this->assertSame(0, count($leaked),
            'a response of bytes leaked through: ' . implode('; ', array_unique($leaked)));

        // The failure still names what it could not read.
        $failed = $errors['200/throw'] ?? null;
        $this->assertInstanceOf(${Name}Error::class, $failed, 'a response of bytes must fail the operation');
        $this->assertSame('response_content_type', $failed->sdk_code);
        $this->assertStringContainsString('audio/wav', $failed->getMessage());
    }

    public function test_the_sweep_can_see_a_response_clean_switched_off_shows_the_bytes(): void
    {
        $this->without_trace_args(fn () => $this->response_control());
    }

    private function response_control(): void
    {
        $target = self::usable_op(true);
        if (null === $target) {
            $this->markTestSkipped(self::NO_ANSWER);
        }

        $sinks = new \\ArrayObject();
        $respond = fn (string $_url, array $_fetchdef): array =>
            [self::text_response(200, 'audio/wav'), null];
        [$sdk, $watcher] = self::make_sdk($respond, $sinks, ['active' => false]);
        [$err, $_explain] = self::drive($sdk, $watcher, $target, [], $sinks);
        $this->assertNotNull($err, 'a response of bytes must fail the operation');

        $leaked = 0;
        foreach ($sinks as $s) {
            if (0 < count(self::content_leaks($s['text'], self::RESPONSE))) {
                $leaked++;
            }
        }
        $this->assertGreaterThan(0, $leaked, 'with clean off, nothing showed the response: the sweep is blind');
    }

    public function test_no_field_of_an_answer_leaves_the_sdk_in_its_text(): void
    {
        $this->with_trace_args(fn () => $this->answer_sweep());
    }

    private function answer_sweep(): void
    {
        $target = self::usable_op(true);
        if (null === $target) {
            $this->markTestSkipped(self::NO_ANSWER);
        }

        $sinks = new \\ArrayObject();
        $texts = [];

        foreach (self::answers() as $name => $answer) {
            foreach ([200, 404] as $status) {
                foreach (self::VARIANTS as $ctrl) {
                    [$sdk, $watcher] = self::make_sdk(fn (string $_url, array $_fetchdef): array =>
                        [self::text_response($status, ...$answer), null], $sinks);
                    [$_err, $explain] = self::drive($sdk, $watcher, $target, $ctrl, $sinks);
                    if (isset($explain['result'])) {
                        $texts[$name . '/' . $status] = self::header($explain['result'], 'text');
                    }
                }
            }
        }

        $left = self::diagnostic($sinks);
        $leaked = [];
        foreach ($left as $s) {
            $found = self::content_leaks($s['text'], self::FIELD);
            if (0 < count($found)) {
                $leaked[] = $s['name'] . ' [' . implode(', ', $found) . ']';
            }
        }

        // The one line the generator's compile lane reads.
        fwrite(STDERR, sprintf("clean: answer swept %d surface(s), %d leak(s)\\n",
            count($left), count($leaked)));

        $this->assertSame(0, count($leaked),
            'a field of an answer leaked through: ' . implode('; ', array_unique($leaked)));

        // The rest of the text is kept as the server wrote it.
        foreach ([200, 404] as $status) {
            $this->assertSame(str_replace(self::FIELD, self::MASK, self::answers()['json'][1]),
                $texts['json/' . $status] ?? null);
        }
    }

    public function test_the_sweep_can_see_a_field_with_clean_switched_off(): void
    {
        $this->without_trace_args(fn () => $this->answer_control());
    }

    private function answer_control(): void
    {
        $target = self::usable_op(true);
        if (null === $target) {
            $this->markTestSkipped(self::NO_ANSWER);
        }

        foreach (self::answers() as $name => $answer) {
            $sinks = new \\ArrayObject();
            [$sdk, $watcher] = self::make_sdk(fn (string $_url, array $_fetchdef): array =>
                [self::text_response(404, ...$answer), null], $sinks, ['active' => false]);
            self::drive($sdk, $watcher, $target, ['explain' => ['on' => true]], $sinks);
            $shown = array_filter($sinks->getArrayCopy(),
                fn (array $s): bool => [] !== self::content_leaks($s['text'], self::FIELD));
            $this->assertNotSame([], $shown, $name . ': with clean off, nothing showed the field: the sweep is blind');
        }
    }

    public function test_no_link_to_a_file_leaves_the_sdk_in_any_form(): void
    {
        $this->with_trace_args(fn () => $this->link_sweep());
    }

    private function link_sweep(): void
    {
        $target = self::link_op();
        if (null === $target) {
            fwrite(STDERR, "clean: link skipped, no answer of this SDK hands out a link to a file\\n");
            fwrite(STDERR, "clean: link swept 0 surface(s), 0 leak(s)\\n");
            $this->markTestSkipped('no answer of this SDK hands out a link to a file; nothing to sweep');
        }

        $sinks = new \\ArrayObject();
        $kept = 0;

        foreach ([200, 404] as $status) {
            foreach (self::VARIANTS as $ctrl) {
                [$sdk, $watcher] = self::make_sdk(fn (string $_url, array $_fetchdef): array =>
                    [self::handed($target, $status), null], $sinks);
                self::drive($sdk, $watcher, $target, $ctrl, $sinks);
                foreach (self::surfaces('sdk', $sdk) as $s) {
                    $sinks[] = $s;
                }
                $kept += self::kept($sdk);
            }
        }

        $left = self::diagnostic($sinks);
        $leaked = [];
        foreach ($left as $s) {
            $found = self::capability_leaks($s['text']);
            if (0 < count($found)) {
                $leaked[] = $s['name'] . ' [' . implode(', ', $found) . ']';
            }
        }

        // The one line the generator's compile lane reads.
        fwrite(STDERR, sprintf("clean: link swept %d surface(s), %d leak(s)\\n",
            count($left), count($leaked)));

        $this->assertSame(0, count($leaked),
            'a link to a file leaked through: ' . implode('; ', array_unique($leaked)));
        $this->assertSame(0, $kept, 'a client kept what a link holds after its call');
    }

    public function test_the_sweep_can_see_a_link_with_clean_switched_off(): void
    {
        $this->without_trace_args(fn () => $this->link_control());
    }

    private function link_control(): void
    {
        $target = self::link_op();
        if (null === $target) {
            $this->markTestSkipped('no answer of this SDK hands out a link to a file; nothing to sweep');
        }

        $sinks = new \\ArrayObject();
        [$sdk, $watcher] = self::make_sdk(fn (string $_url, array $_fetchdef): array =>
            [self::handed($target, 200), null], $sinks, ['active' => false]);
        self::drive($sdk, $watcher, $target, ['explain' => ['on' => true]], $sinks);
        $shown = array_filter(self::diagnostic($sinks),
            fn (array $s): bool => [] !== self::capability_leaks($s['text']));
        $this->assertNotSame([], $shown, 'with clean off, nothing showed the link: the sweep is blind');
    }

    public function test_no_capability_url_leaves_the_sdk_in_any_form(): void
    {
        $this->with_trace_args(fn () => $this->capability_sweep());
    }

    private function capability_sweep(): void
    {
        $slots = self::binary_slots();
        if ([] === $slots) {
            fwrite(STDERR, "clean: capability skipped, this SDK declares no binary slot\\n");
            fwrite(STDERR, "clean: capability swept 0 surface(s), 0 leak(s)\\n");
            $this->markTestSkipped('no slot of this SDK moves bytes; nothing to sweep');
        }

        $sinks = new \\ArrayObject();
        $seen = new \\ArrayObject();
        $hops = [];
        $errors = [];
        $kept = 0;

        foreach ($slots as $slot) {
            // A write follows to another origin only where its host is listed.
            foreach ('write' === $slot['way'] ? [true, false] : [false] as $listed) {
                foreach (self::FAR as $far) {
                    foreach (self::VARIANTS as $vname => $ctrl) {
                        $key = $slot['way'] . '/' . $slot['slot'] . '/' . ($listed ? 'listed' : 'unlisted') .
                            '/' . $far . '/' . $vname;
                        [$sdk, $watcher] = self::capability_sdk($sinks, $listed, self::far_fetch($far, $slot, $hops),
                            null, [self::plain_feature($seen)]);
                        $err = self::transfer($sdk, $watcher, $slot, $ctrl, $sinks);
                        $kept += self::kept($sdk);
                        if (null !== $err) {
                            $errors[$key] = $err;
                        }
                    }
                }
            }
        }

        $leaked = [];
        foreach ($sinks as $s) {
            $found = self::capability_leaks($s['text']);
            if (0 < count($found)) {
                $leaked[] = $s['name'] . ' [' . implode(', ', $found) . ']';
            }
        }

        // The one line the generator's compile lane reads.
        fwrite(STDERR, sprintf("clean: capability swept %d surface(s), %d leak(s)\\n",
            count($sinks), count($leaked)));

        $this->assertSame(0, count($leaked),
            'a capability URL leaked through: ' . implode('; ', array_unique($leaked)));

        // The URL is a secret of its call: the client keeps none of it, and the
        // plain words beside its signature stay readable.
        $hid = array_values(array_filter($seen->getArrayCopy(),
            fn (string $text): bool => implode(' ', self::PLAIN) !== $text));
        fwrite(STDERR, sprintf("clean: capability left %d value(s) with the client, hid plain words in %d call(s)\\n",
            $kept, count($hid)));
        $this->assertSame(0, $kept, 'a client kept what a capability URL holds after its call');
        $this->assertGreaterThan(0, count($seen), 'no call was asked what it hides');
        $this->assertSame([], $hid, 'a call hides plain words');

        // The positive half: the redirect was followed, and what was refused says so.
        $this->assertContains(self::CAPABILITY, $hops, 'no transfer reached the other origin: the sweep followed nothing');
        foreach ($slots as $slot) {
            if ('write' !== $slot['way']) {
                continue;
            }
            $refused = $errors['write/' . $slot['slot'] . '/unlisted/ok/throw'] ?? null;
            $this->assertSame('binary_redirect_refused',
                $refused instanceof ${Name}Error ? $refused->sdk_code : (string)$refused,
                'an unlisted write must refuse the redirect');
        }
    }

    public function test_the_sweep_can_see_a_capability_url_clean_switched_off_shows_it(): void
    {
        $this->without_trace_args(fn () => $this->capability_control());
    }

    private function capability_control(): void
    {
        $slots = self::binary_slots();
        if ([] === $slots) {
            $this->markTestSkipped('no slot of this SDK moves bytes; nothing to sweep');
        }

        $sinks = new \\ArrayObject();
        $hops = [];
        [$sdk, $watcher] = self::capability_sdk($sinks, true, self::far_fetch('transport', $slots[0], $hops),
            ['active' => false]);
        $err = self::transfer($sdk, $watcher, $slots[0], ['explain' => ['on' => true]], $sinks);
        $this->assertNotNull($err, 'a transport failure at the other origin must fail the transfer');

        $leaked = 0;
        foreach ($sinks as $s) {
            if (0 < count(self::capability_leaks($s['text']))) {
                $leaked++;
            }
        }
        $this->assertGreaterThan(0, $leaked, 'with clean off, nothing showed the capability URL: the sweep is blind');
    }
}
`
}


export {
  TestClean
}
