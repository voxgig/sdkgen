<?php
declare(strict_types=1);

// ProjectName SDK cache feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/Media.php';
require_once __DIR__ . '/../utility/Plain.php';
require_once __DIR__ . '/../utility/Transfer.php';
require_once __DIR__ . '/../utility/Origin.php';

// Response caching for safe (read) requests, per client: see the features
// reference for the key, the write invalidation and the Cache-Control rules.
// Mirrors ts/src/feature/cache/CacheFeature.ts.
class ProjectNameCacheFeature extends ProjectNameBaseFeature
{
    private const SAFE_METHODS = ['GET', 'HEAD'];
    private const UNSTORED = ['no-store', 'private', 'no-cache'];

    private mixed $client;
    private ?array $options;
    private array $store;
    // The total of the entries' sizes.
    private int $size = 0;
    private string $secret = '';

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'cache';
        $this->active = true;
        $this->client = null;
        $this->options = null;
        $this->store = [];
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;

        if (!$this->active) {
            return;
        }

        $this->store = [];
        $this->size = 0;
        $this->secret = random_bytes(32);

        $utility = $ctx->utility;
        $inner = $utility->fetcher;

        // A request to another origin is not the API's to keep.
        $utility->fetcher = function (ProjectNameContext $ctx2, string $url, array $fetchdef) use ($inner): array {
            return null !== ProjectNameOrigin::bareOf($ctx2, $url, $fetchdef) ? $inner($ctx2, $url, $fetchdef) :
                $this->_through($ctx2, $url, $fetchdef, $inner);
        };
    }

    private function _through(ProjectNameContext $ctx, string $url, array $fetchdef, callable $inner): array
    {
        $method = strtoupper((string)($fetchdef['method'] ?? 'GET'));
        $methods = $this->options['methods'] ?? ['GET'];

        if (!is_array($methods) || !in_array($method, $methods, true)) {
            if (in_array($method, self::SAFE_METHODS, true)) {
                return $inner($ctx, $url, $fetchdef);
            }
            try {
                return $inner($ctx, $url, $fetchdef);
            } finally {
                $this->_invalidate($url);
            }
        }

        // A link to a file is good for a while, and may be good once: a stored
        // one would answer the call that asks for a fresh one.
        if (null !== ($ctx->point['links'] ?? null)) {
            $this->_track('bypass');
            return $inner($ctx, $url, $fetchdef);
        }

        $key = $method . ' ' . $url . ' ' . $this->_digest($ctx, $fetchdef['headers'] ?? null);
        $now = $this->_now();
        if (isset($this->store[$key]) && $this->store[$key]['expiry'] <= $now) {
            $this->_drop($key);
        }
        $hit = $this->store[$key] ?? null;

        if ($hit !== null) {
            $this->_track('hit');
            return [self::replay($hit['snapshot'], self::body($hit['snapshot'])), null];
        }

        [$res, $err] = $inner($ctx, $url, $fetchdef);

        $ttl = 0.0;
        if ($this->_cacheable($res, $err)) {
            $ttl = self::lifetime($res['headers'] ?? null,
                is_numeric($this->options['ttl'] ?? null) ? (float)$this->options['ttl'] : 5000.0);
        }

        if ($ttl > 0) {
            $given = null;
            if (is_callable($res['json'] ?? null) && ProjectNameMedia::hasBody($res)) {
                try {
                    $given = ($res['json'])();
                } catch (\Throwable $failed) {
                    // Not stored: the operation meets the failure.
                    $this->_track('bypass');
                    return [['json' => static fn () => throw $failed] + $res, null];
                }
            } else {
                ProjectNameTransfer::cancelBody($res);
            }
            [$snapshot, $data] = self::snapshot($res, $given);
            $size = self::size($snapshot);
            if ($size > $this->_sizeMax()) {
                $this->_track('bypass');
            } else {
                $this->_put($key, [
                    'expiry' => $now + $ttl, 'scope' => self::scope($url), 'size' => $size, 'snapshot' => $snapshot,
                ]);
                $this->_track('miss');
            }
            return [self::replay($snapshot, $data), null];
        }

        $this->_track('bypass');
        return [$res, $err];
    }

    // A header that a feature writes anew for each call is no part of the request.
    private function _digest(ProjectNameContext $ctx, mixed $headers): string
    {
        $percall = $ctx->out['percall'] ?? [];
        $pairs = [];
        if (is_array($headers)) {
            foreach ($headers as $name => $val) {
                if ($val !== null && !in_array((string)$name, $percall, true)) {
                    $pairs[] = [strtolower((string)$name), ProjectNamePlain::headerText($name, $val)];
                }
            }
        }
        usort($pairs, fn($a, $b) => strcmp($a[0], $b[0]) ?: strcmp($a[1], $b[1]));
        $text = '';
        foreach ($pairs as [$name, $val]) {
            $text .= $name . ':' . $val . "\n";
        }
        return hash_hmac('sha256', $text, $this->secret);
    }

    private function _invalidate(string $url): void
    {
        $path = self::scope($url);
        $collection = self::parent($path);
        foreach ($this->store as $key => $entry) {
            if (self::under($entry['scope'], $path) || $entry['scope'] === $collection) {
                $this->_drop((string)$key);
            }
        }
    }

    private function _put(string $key, array $entry): void
    {
        $this->_drop($key);
        $max = is_numeric($this->options['max'] ?? null) ? (int)$this->options['max'] : 256;
        while (count($this->store) > 0
            && (count($this->store) >= $max || $this->size + $entry['size'] > $this->_sizeMax())) {
            $this->_drop((string)array_key_first($this->store));
        }
        $this->store[$key] = $entry;
        $this->size += $entry['size'];
    }

    private function _drop(string $key): void
    {
        $this->size -= $this->store[$key]['size'] ?? 0;
        unset($this->store[$key]);
    }

    // No text where the store may hold no entry.
    private function _sizeMax(): int
    {
        if (is_numeric($this->options['max'] ?? null) && (int)$this->options['max'] < 1) {
            return -1;
        }
        $size = $this->options['size'] ?? null;
        $max = is_array($size) ? $size['max'] ?? null : null;
        return is_numeric($max) ? (int)$max : 33554432;
    }

    // The configured ttl capped by the response's Cache-Control; zero when
    // the response may not be stored.
    private static function lifetime(mixed $headers, float $ttl): float
    {
        $control = '';
        foreach (is_array($headers) ? $headers : [] as $name => $val) {
            if (strtolower((string)$name) === 'cache-control') {
                $control = strtolower((string)$val);
            }
        }
        $life = $ttl;
        foreach (explode(',', $control) as $part) {
            $directive = trim($part);
            if (in_array($directive, self::UNSTORED, true)) {
                return 0.0;
            }
            if (preg_match('/^max-age\s*=\s*"?(\d+)"?$/', $directive, $age)) {
                $life = min($life, (float)$age[1] * 1000.0);
            }
        }
        return $life;
    }

    private static function scope(string $url): string
    {
        return rtrim(preg_split('/[?#]/', $url, 2)[0], '/');
    }

    private static function parent(string $scope): string
    {
        $scheme = strpos($scope, '://');
        $root = $scheme === false ? 0 : strpos($scope, '/', $scheme + 3);
        if ($root === false) {
            return $scope;
        }
        $cut = strrpos($scope, '/');
        return substr($scope, 0, max($cut === false ? 0 : $cut, $root));
    }

    private static function under(string $scope, string $prefix): bool
    {
        return $scope === $prefix || str_starts_with($scope, $prefix . '/');
    }

    // A body the transport could not read as JSON passes through, for the operation to report.
    // A body that declares another type than JSON, or is too long, passes by unread.
    private function _cacheable(mixed $res, mixed $err): bool
    {
        if ($err !== null || !is_array($res) || true === ($res['unreadable'] ?? false)) {
            return false;
        }
        $status = $res['status'] ?? null;
        if (!is_numeric($status) || (int)$status < 200 || (int)$status >= 300) {
            return false;
        }
        // An answer that says when to ask again is none for the request that does.
        if (202 === (int)$status && '' !== ProjectNameMedia::headerValue($res['headers'] ?? null, 'retry-after')) {
            return false;
        }
        $body = $res['body'] ?? null;
        return !(is_string($body) && strlen($body) > $this->_sizeMax()) && $this->_json($res);
    }

    private function _json(array $res): bool
    {
        $type = ProjectNameMedia::headerValue($res['headers'] ?? null, 'content-type');
        return '' === $type || ProjectNameMedia::isJsonMedia($type);
    }

    // What the store keeps of a response, and the body of this answer. It
    // keeps the text where reading it gives what the answer's json gave, else
    // a copy of those values.
    private static function snapshot(array $res, mixed $given): array
    {
        $body = $res['body'] ?? null;
        $snapshot = [
            'status' => $res['status'] ?? null,
            'statusText' => $res['statusText'] ?? '',
            'headers' => is_array($res['headers'] ?? null) ? $res['headers'] : [],
            'text' => is_string($body) ? $body : null,
            'url' => $res['url'] ?? null,
            'empty' => !ProjectNameMedia::hasBody($res),
            'valued' => false,
            'data' => null,
        ];
        if ($snapshot['text'] !== null) {
            $data = ProjectNameMedia::givesText($res['json'] ?? null, $body) ? $given : self::body($snapshot);
            if ($data === $given) {
                return [$snapshot, $data];
            }
        }
        $snapshot['valued'] = true;
        $snapshot['data'] = self::copy($given);
        return [$snapshot, self::body($snapshot)];
    }

    // A body of one answer's own, read as the transport reads one.
    private static function body(array $snapshot): mixed
    {
        return $snapshot['valued'] ? self::copy($snapshot['data']) :
            json_decode(ProjectNameMedia::jsonText($snapshot['text']), true);
    }

    // An array is a value of its own already, but for the objects in it. Only
    // a plain object is copied: any other is handed on as it is.
    private static function copy(mixed $val): mixed
    {
        if (is_array($val)) {
            return array_map(fn (mixed $v): mixed => self::copy($v), $val);
        }
        if (is_object($val) && \stdClass::class === get_class($val)) {
            return (object)self::copy((array)$val);
        }
        return $val;
    }

    private static function size(array $snapshot): int
    {
        return strlen($snapshot['text'] ?? '') + ($snapshot['valued']
            ? strlen(\Voxgig\Struct\Struct::jsonify($snapshot['data'], ['indent' => 0])) : 0);
    }

    // The text the transport read, or chunks when it read none: a replay
    // offers no text the original did not.
    private static function replay(array $snapshot, mixed $data): array
    {
        return [
            'status' => $snapshot['status'],
            'statusText' => $snapshot['statusText'],
            'body' => $snapshot['empty'] ? null : $snapshot['text'] ?? ['not-used'],
            'json' => function () use ($data) { return $data; },
            'headers' => $snapshot['headers'],
            // Where the answer came from, which the cost feature checks before it reads a price.
            'url' => $snapshot['url'],
        ];
    }

    private function _now(): float
    {
        $now = $this->options['now'] ?? null;
        if (is_callable($now)) {
            return (float)$now();
        }
        return microtime(true) * 1000.0;
    }

    private function _track(string $kind): void
    {
        $client = $this->client;
        if (!isset($client->_cache)) {
            $client->_cache = ['hit' => 0, 'miss' => 0, 'bypass' => 0];
        }
        $client->_cache[$kind]++;
    }
}
