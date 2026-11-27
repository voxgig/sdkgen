<?php
declare(strict_types=1);

// ProjectName SDK utility: transfer

require_once __DIR__ . '/../core/Error.php';
require_once __DIR__ . '/BinaryUtility.php';

class ProjectNameTransfer
{
    // A file transfer is bounded by connect and idle time, never by a
    // deadline on the whole exchange.
    public const CONNECT = 10000;
    public const IDLE = 30000;
    public const LOOPBACK = ['127.0.0.1', '[::1]', '::1', 'localhost'];
    public const IDEMPOTENT = ['GET', 'HEAD', 'OPTIONS', 'PUT', 'DELETE', 'TRACE'];

    // The transfer record a request carries: the fetch definition's mark,
    // else the call's own.
    public static function of(?ProjectNameContext $ctx, ?array $fetchdef = null): mixed
    {
        return $fetchdef['transfer'] ?? $ctx?->transfer ?? $ctx?->ctrl?->transfer ?? null;
    }

    public static function binaryOptions(?ProjectNameContext $ctx): array
    {
        $options = $ctx?->options;
        if (!is_array($options) && null !== $ctx?->client && method_exists($ctx->client, 'options_map')) {
            $options = $ctx->client->options_map();
        }
        $found = is_array($options) ? ($options['feature']['binary'] ?? null) : null;
        return is_array($found) ? $found : [];
    }

    private static function limit(mixed $value, int $fallback): int
    {
        return is_numeric($value) && is_finite((float)$value) && 0 <= (float)$value ? (int)$value : $fallback;
    }

    // Zero switches a limit off.
    public static function limits(?ProjectNameContext $ctx): array
    {
        $opts = self::binaryOptions($ctx);
        return [
            'connect' => self::limit($opts['connect'] ?? null, self::CONNECT),
            'idle' => self::limit($opts['idle'] ?? null, self::IDLE),
        ];
    }

    public static function hosts(?ProjectNameContext $ctx): array
    {
        $hosts = self::binaryOptions($ctx)['hosts'] ?? null;
        if (!is_array($hosts)) {
            return [];
        }
        $out = [];
        foreach ($hosts as $host) {
            if (is_string($host) && '' !== trim($host)) {
                $out[] = strtolower(trim($host));
            }
        }
        return $out;
    }

    public static function isUpload(mixed $transfer, ?array $fetchdef): bool
    {
        return 'write' === ($transfer['direction'] ?? null) || null !== ($fetchdef['body'] ?? null);
    }

    // The bytes a transfer moved, for a record of it; never the bytes themselves.
    public static function moved(ProjectNameContext $ctx): ?array
    {
        $transfer = self::of($ctx);
        if (null === $transfer) {
            return null;
        }
        $bytes = $transfer['count'] ?? null;
        if (!is_int($bytes) && !is_float($bytes)) {
            $body = 'read' === ($transfer['direction'] ?? null) ? ($transfer['bytes'] ?? null) : $ctx->spec?->body;
            if (is_string($body)) {
                $bytes = strlen($body);
            } elseif ($body instanceof ProjectNameBodyPlan && null !== $body->size()) {
                $bytes = $body->size();
            } else {
                $bytes = 0;
            }
        }
        return [
            'slot' => (string)($transfer['slot'] ?? ''),
            'direction' => (string)($transfer['direction'] ?? ''),
            'bytes' => $bytes,
        ];
    }

    // A capability URL on another origin is a secret from the moment it is
    // seen: the whole of it, and what its query carries.
    public static function registerCapability(?ProjectNameContext $ctx, string $url): void
    {
        $add = $ctx?->utility?->clean_add;
        if (!is_callable($add)) {
            return;
        }
        $add($ctx, $url);
        $p = parse_url($url);
        if (!is_array($p)) {
            return;
        }
        $query = $p['query'] ?? null;
        $host = ($p['host'] ?? '') . (isset($p['port']) ? ':' . $p['port'] : '');
        $add($ctx, $host . ($p['path'] ?? '') . (null === $query ? '' : '?' . $query));
        if (null === $query || '' === $query) {
            return;
        }
        $add($ctx, $query);
        foreach (explode('&', $query) as $pair) {
            $value = explode('=', $pair, 2)[1] ?? null;
            if (null !== $value) {
                $add($ctx, urldecode($value));
            }
        }
    }

    public static function origin(string $url): array
    {
        $p = parse_url($url) ?: [];
        $scheme = strtolower($p['scheme'] ?? '');
        return [$scheme, strtolower($p['host'] ?? ''), $p['port'] ?? ('https' === $scheme ? 443 : 80)];
    }

    public static function isLoopback(string $url): bool
    {
        return in_array(strtolower(parse_url($url, PHP_URL_HOST) ?? ''), self::LOOPBACK, true);
    }

    // Why a file transfer may not take a redirect hop, or null.
    public static function hopRefusal(?ProjectNameContext $ctx, mixed $transfer, ?array $fetchdef,
        string $from, string $to): ?string
    {
        [$fscheme] = self::origin($from);
        [$scheme, $host, $port] = self::origin($to);
        if (!in_array($scheme, ['http', 'https'], true)) {
            return 'it leaves http and https';
        }
        if ('https' === $fscheme && 'http' === $scheme) {
            return 'it leaves https for http';
        }
        if (self::origin($from) === self::origin($to)) {
            return null;
        }
        $hosts = self::hosts($ctx);
        $listed = in_array($host, $hosts, true) || in_array($host . ':' . $port, $hosts, true);
        if (self::isUpload($transfer, $fetchdef) && !$listed) {
            return 'an upload never follows a redirect to another origin';
        }
        if (0 < count($hosts) && !$listed) {
            return "its host is not one the binary feature's hosts option names";
        }
        if ('http' === $scheme && !$listed && !(self::isLoopback($from) && self::isLoopback($to))) {
            return 'another origin is reached only over https';
        }
        return null;
    }

    public static function redirectRefused(?ProjectNameContext $ctx, int $status, string $why): ProjectNameError
    {
        $msg = "The file transfer was answered by a redirect ({$status}) that it does not follow: {$why}.";
        return null === $ctx ? new ProjectNameError('binary_redirect_refused', $msg) :
            $ctx->make_error('binary_redirect_refused', $msg);
    }

    // A method whose request may be sent again with the same effect, or one the
    // idempotency feature keyed.
    public static function idempotent(?ProjectNameContext $ctx, array $fetchdef): bool
    {
        if (in_array(strtoupper((string)($fetchdef['method'] ?? 'GET')), self::IDEMPOTENT, true)) {
            return true;
        }
        $name = strtolower((string)($ctx?->options['feature']['idempotency']['header'] ?? 'idempotency-key'));
        foreach (array_keys($fetchdef['headers'] ?? []) as $key) {
            if (strtolower((string)$key) === $name) {
                return true;
            }
        }
        return false;
    }

    public static function isStreamBody(mixed $body): bool
    {
        return null !== $body && !is_string($body) && !is_array($body);
    }

    // The body for another attempt: a stream only from its reopen, never a
    // stream read twice and never one buffered to make it re-sendable.
    public static function resendBody(array $fetchdef): array
    {
        $body = $fetchdef['body'] ?? null;
        if (!self::isStreamBody($body)) {
            return ['body' => $body, 'spent' => false];
        }
        $reopen = $fetchdef['reopen'] ?? null;
        return is_callable($reopen) ? ['body' => $reopen(), 'spent' => false] : ['spent' => true];
    }

    public static function timeoutError(string $kind, int $ms): ProjectNameError
    {
        $err = new ProjectNameError('timeout', 'File transfer ' . ('connect' === $kind ?
            'did not start within its connect timeout' : 'moved no byte within its idle timeout') .
            " of {$ms}ms");
        $err->timeout = ['kind' => $kind, 'ms' => $ms];
        return $err;
    }
}
