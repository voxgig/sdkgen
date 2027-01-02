<?php
declare(strict_types=1);

namespace ProjectNameBinarySuite;

// ProjectName SDK: what the suites of the binary feature share
//
// The slots come from the client's own config, so no suite names an entity.

require_once __DIR__ . '/../../../projectname_sdk.php';
require_once __DIR__ . '/../../Runner.php';

use ProjectNameConfig;
use ProjectNameError;
use ProjectNameSDK;
use ProjectNameTestRunner;

trait BinarySupport
{
    // Headers that state a transfer's length, range or condition.
    protected const TRANSFER_HEADERS = ['accept-encoding', 'content-length', 'if-match', 'if-none-match',
        'if-range', 'range'];
    // Headers that a transfer, or a feature that is on, sends by itself.
    protected const SET_HEADERS = [...self::TRANSFER_HEADERS, 'accept', 'content-digest', 'content-type', 'cookie',
        'idempotency-key', 'repr-digest', 'traceparent', 'user-agent', 'x-client-id', 'x-request-id',
        'x-span-id', 'x-trace-id'];

    // The client's own secrets: its credential's values, what a refresh brings, and one in a header.
    protected const CANARY = 'canary-t7Yh3Kq9';
    protected const SECRETS = ['cred-t5Rw8Zp1', 'cred-u6Sx9Aq2', 'cred-access-m3Nj7', self::CANARY];

    protected static array $dirs = [];
    protected static ?ProjectNameSDK $probe = null;
    protected static ?array $plugins = null;

    // PHPUnit's progress dots share stdout, so a line printed during a case
    // starts a line of its own.
    protected static function say(string $line): void
    {
        fwrite(STDOUT, "\n" . $line . "\n");
    }

    protected static function config(): array
    {
        return ProjectNameConfig::shared_config();
    }

    // A client to ask of this SDK what it has.
    protected static function probe(): ProjectNameSDK
    {
        return self::$probe ??= new ProjectNameSDK(ProjectNameTestRunner::atPath(
            ['base' => 'http://127.0.0.1:1', 'auth' => ['active' => false]]));
    }

    // The plugins this SDK was generated with, as the active feature holds them.
    protected static function plugins(): array
    {
        if (null === self::$plugins) {
            $sdk = new ProjectNameSDK(ProjectNameTestRunner::atPath(['base' => 'http://127.0.0.1:1',
                'auth' => ['active' => false], 'feature' => ['binary' => ['active' => true]]]));
            self::$plugins = array_keys($sdk->_binary->plugins);
            sort(self::$plugins);
        }
        return self::$plugins;
    }

    protected static function has(string $plugin): bool
    {
        return in_array($plugin, self::plugins(), true);
    }

    protected static function featured(string $name): bool
    {
        return isset(self::config()['feature'][$name]);
    }

    // The client's entity accessors, by entity name.
    protected static function accessors(): array
    {
        $probe = self::probe();
        $acc = [];
        foreach (get_class_methods($probe) as $m) {
            if (1 !== preg_match('/^[A-Z]/', $m)) {
                continue;
            }
            try {
                $ent = $probe->$m();
            } catch (\Throwable $e) {
                continue;
            }
            if (is_object($ent) && method_exists($ent, 'get_name') &&
                isset(self::config()['entity'][$ent->get_name()])) {
                $acc[$ent->get_name()] = $m;
            }
        }
        return $acc;
    }

    // What a call on a point must give: each path parameter, and each field
    // its selector requires.
    protected static function params(array $point): array
    {
        $out = [];
        foreach ($point['parts'] ?? [] as $part) {
            if (1 === preg_match('/^\{(.+)\}$/', (string)$part, $m)) {
                $out[$m[1]] = 'p1';
            }
        }
        foreach (array_column(self::declared($point, 'params'), 'name') as $name) {
            $out[$name] ??= 'p1';
        }
        foreach ($point['select']['exist'] ?? [] as $name) {
            $out[(string)$name] ??= 'p1';
        }
        return $out;
    }

    // The arguments of an operation's call on a point, beside the extra given.
    protected static function callArgs(array $point, array $extra = []): array
    {
        $action = self::actionOf($point);
        return array_replace(self::params($point), null === $action ? [] : ['$action' => $action], $extra);
    }

    protected static function actionOf(array $point): ?string
    {
        return $point['select']['$action'] ?? null;
    }

    protected static function declared(?array $point, string ...$kinds): array
    {
        return array_merge(...array_map(fn ($kind) => $point['args'][$kind] ?? [], $kinds));
    }

    // Whether the client, a transfer, or a feature that is on, sends a header by itself.
    protected static function setHeader(string $name): bool
    {
        $own = array_keys(ProjectNameConfig::shared_config()['options']['headers'] ?? []);
        return in_array(strtolower($name), array_map('strtolower', [...self::SET_HEADERS, ...$own]), true);
    }

    // The points of an operation, those of one action alone where it is given.
    protected static function opPoints(string $entity, string $opname, ?string $slot = null): array
    {
        $points = ProjectNameConfig::shared_config()['entity'][$entity]['op'][$opname]['points'] ?? [];
        return array_values(array_filter($points,
            fn ($p) => null === $slot || $slot === (string)($p['select']['$action'] ?? '')));
    }

    // What a slot's entity holds: what the endpoint requires, less each transfer header, and
    // less any other header sent by itself where the endpoint is its operation's only one.
    protected static function matchOf(array $slot): array
    {
        $out = self::params($slot['point']);
        $lone = 1 === count(self::opPoints($slot['entity'], $slot['op']));
        foreach (self::declared($slot['point'], 'header') as $arg) {
            $wire = (string)($arg['orig'] ?? $arg['name']);
            if ($lone ? self::setHeader($wire) : in_array(strtolower($wire), self::TRANSFER_HEADERS, true)) {
                unset($out[$arg['name']]);
            }
        }
        return $out;
    }

    protected static function handle(ProjectNameSDK $sdk, array $slot): array
    {
        $ent = $sdk->{$slot['accessor']}();
        $ent->data_set(self::matchOf($slot));
        $ent->match_set(self::matchOf($slot));
        return [$ent, '' === $slot['slot'] ? $ent->binary() : $ent->binary($slot['slot'])];
    }

    protected static function refused(callable $fn, ?string $code = null): ProjectNameError
    {
        try {
            $fn();
        } catch (ProjectNameError $err) {
            if (null !== $code && $code !== $err->sdk_code) {
                throw new \RuntimeException("expected {$code}, not {$err->sdk_code}: {$err->msg}", 0, $err);
            }
            return $err;
        }
        throw new \RuntimeException('expected a refusal');
    }

    protected static function sha(string $alg, string $body): string
    {
        return $alg . '=:' . base64_encode(hash('sha-512' === $alg ? 'sha512' : 'sha256', $body, true)) . ':';
    }

    // A body that gives its pieces in turn and counts each time it is let
    // go. A piece that is a Throwable is thrown; a Closure is called first.
    protected static function let(mixed ...$pieces): object
    {
        return new class($pieces) implements \IteratorAggregate {
            public int $released = 0;

            public function __construct(private array $pieces)
            {
            }

            public function getIterator(): \Generator
            {
                while ([] !== $this->pieces) {
                    $piece = array_shift($this->pieces);
                    if ($piece instanceof \Closure) {
                        $piece = $piece();
                    }
                    if ($piece instanceof \Throwable) {
                        throw $piece;
                    }
                    yield $piece;
                }
            }

            public function close(): void
            {
                $this->released++;
            }
        };
    }

    // Every directory a case makes, removed when the class ends, pass or fail.
    protected static function tmpdir(): string
    {
        $dir = sys_get_temp_dir() . '/binary-test-' . bin2hex(random_bytes(6));
        mkdir($dir, 0700);
        self::$dirs[] = $dir;
        return $dir;
    }

    protected static function swept(): void
    {
        foreach (self::$dirs as $dir) {
            self::removeTree($dir);
        }
        self::$dirs = [];
    }

    protected static function removeTree(string $dir): void
    {
        if (!is_dir($dir) || is_link($dir)) {
            @unlink($dir);
            return;
        }
        foreach (array_diff(scandir($dir), ['.', '..']) as $name) {
            $path = $dir . '/' . $name;
            is_dir($path) && !is_link($path) ? self::removeTree($path) : @unlink($path);
        }
        @rmdir($dir);
    }

    protected static function entries(string $dir): array
    {
        $names = array_values(array_diff(scandir($dir), ['.', '..']));
        sort($names);
        return $names;
    }

    protected static function partials(string $dir): array
    {
        return array_values(array_filter(self::entries($dir), fn ($n) => str_ends_with($n, '.part')));
    }

    // The slots that a link moves, as the generator makes them: each link a point states,
    // by its slot and direction, an action's first, then a plain load's, then a plain
    // create's. One that opens an upload session of `$sessions` comes after any to the file.
    // An action hands a link out at each call, a load answers the record that states one,
    // and what a create or an update answered is the only record that will.
    protected static function linkSlots(array $sessions = []): array
    {
        $accessors = self::accessors();
        ksort($accessors);
        $out = [];
        foreach ($accessors as $entity => $accessor) {
            $found = [];
            foreach (['load', 'list', 'create', 'update', 'patch', 'remove'] as $op) {
                foreach (self::opPoints($entity, $op) as $point) {
                    $kind = null !== self::actionOf($point) ? 'action' : ('load' === $op ? 'load' : 'record');
                    $rank = 'action' === $kind ? 0 : (['load' => 1, 'create' => 2][$op] ?? 3);
                    foreach ($point['links'] ?? [] as $link) {
                        $session = $link['session'] ?? null;
                        if (null !== $session && ('write' !== $link['dir'] || !in_array($session, $sessions, true))) {
                            continue;
                        }
                        $found[] = ['rank' => $rank + (null === $session ? 0 : 4), 'entity' => $entity,
                            'accessor' => $accessor, 'slot' => $link['slot'], 'op' => $op, 'point' => $point,
                            'way' => $link['dir'], 'kind' => $kind, 'complete' => $link['complete'] ?? null];
                    }
                }
            }
            usort($found, fn (array $a, array $b): int => $a['rank'] <=> $b['rank']);
            foreach ($found as $one) {
                $out["{$entity} {$one['slot']} {$one['way']}"] ??= $one;
            }
        }
        return array_values($out);
    }

    // The operations that move the slot's bytes themselves.
    protected static function directOps(array $ref): array
    {
        [$side, $ops] = 'read' === $ref['way'] ? ['response', ['load']] : ['body', ['create', 'update', 'patch']];
        return array_values(array_filter($ops, fn (string $op): bool => [] !== array_filter(
            self::opPoints($ref['entity'], $op, $ref['slot']), fn (array $point): bool =>
                'raw' === ($point[$side]['kind'] ?? null) && true === ($point[$side]['binary'] ?? null))));
    }

    protected static function label(array $slot): string
    {
        return "{$slot['entity']}.{$slot['op']}" . ('' === $slot['slot'] ? '' : ':' . $slot['slot']);
    }

    // The client, with the slot's links stated as `$facts` in place of the model's. Each
    // client holds a config of its own, as an array is a value.
    protected static function stating(ProjectNameSDK $sdk, array $ref, array $facts): ProjectNameSDK
    {
        $entity = &$sdk->get_root_ctx()->config['entity'][$ref['entity']];
        foreach ($entity['op'][$ref['op']]['points'] as &$point) {
            if ($ref['point'] === $point) {
                $point['links'] = $facts;
            }
        }
        $entity['links'] = [...($entity['links'] ?? []), ...array_column($facts, 'url')];
        return $sdk;
    }

    // Each link's own signature, a secret by its length.
    protected static function signature(int|string $n): string
    {
        return 'Zq8tLmW2xYb4Rk0c' . $n;
    }

    // Whether the client has a credential to send, as its scheme places it.
    protected static function authed(): bool
    {
        return null !== (ProjectNameTestRunner::atHome(self::config()['options'] ?? [])['auth'] ?? null);
    }

    protected static function credentialed(array $extra = []): array
    {
        $opts = [];
        if (self::authed()) {
            $opts = ProjectNameTestRunner::credential(self::SECRETS[0], self::SECRETS[1]);
            ProjectNameTestRunner::place($opts, 'auth.active', true);
        }
        return array_replace($opts,
            ['headers' => ['x-canary' => self::CANARY, 'cookie' => 'sid=' . self::CANARY]], $extra);
    }

    protected static function basic(): string
    {
        return base64_encode(self::SECRETS[0] . ':' . self::SECRETS[1]);
    }

    protected static function jsonText(mixed $value): string
    {
        return (string)json_encode($value,
            JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE | JSON_PARTIAL_OUTPUT_ON_ERROR);
    }

    // All that an error shows, with the explain record of its call.
    protected static function quoted(\Throwable $err): string
    {
        $explain = $err instanceof ProjectNameError ? $err->ctx()?->ctrl?->explain : null;
        return implode("\n", [$err->getMessage(), (string)$err, $err->getTraceAsString(), self::jsonText($err),
            print_r($err, true), self::jsonText($explain)]);
    }

    // What a feature keeps, and what a link call is filed under.
    protected static function keptBy(ProjectNameSDK $sdk): string
    {
        return self::jsonText(array_map(fn (string $name) => $sdk->{'_' . $name} ?? null, ['audit', 'cache',
            'clienttrack', 'cost', 'debug', 'idempotency', 'metrics', 'proxy', 'rbac', 'retry', 'telemetry']));
    }
}
