<?php
declare(strict_types=1);

// ProjectName SDK utility: fetcher

require_once __DIR__ . '/../core/Error.php';
require_once __DIR__ . '/BinaryUtility.php';


// A response body as it arrives: each chunk taken from the connection when
// the caller asks for it, so little is held but the chunk in hand.
class ProjectNameResponseStream implements \IteratorAggregate, \JsonSerializable
{
    public int $status = 0;
    public string $statusText = '';
    public array $headers = [];
    private bool $headed = false;
    private array $chunks = [];
    private mixed $multi;
    private bool $done = false;

    public function __construct(private mixed $handle)
    {
        $this->multi = curl_multi_init();
    }

    public function header(mixed $_ch, string $line): int
    {
        $trimmed = trim($line);
        if (1 === preg_match('/^HTTP\/\S+\s+(\d+)\s*(.*)$/i', $trimmed, $m)) {
            $this->status = (int)$m[1];
            $this->statusText = trim($m[2]);
            $this->headers = [];
        } elseif ('' === $trimmed) {
            $this->headed = $this->status >= 200;
        } else {
            $parts = explode(':', $trimmed, 2);
            if (2 === count($parts)) {
                $this->headers[strtolower(trim($parts[0]))] = trim($parts[1]);
            }
        }
        return strlen($line);
    }

    public function write(mixed $_ch, string $chunk): int
    {
        $this->chunks[] = $chunk;
        return strlen($chunk);
    }

    // Runs the request until its headers are in; an error answers why.
    public function start(): ?string
    {
        curl_multi_add_handle($this->multi, $this->handle);
        while (!$this->headed && !$this->done) {
            $this->pump();
        }
        if (!$this->headed) {
            $err = curl_error($this->handle) ?: 'the request got no answer';
            $this->close();
            return $err;
        }
        return null;
    }

    private function pump(): void
    {
        do {
            $status = curl_multi_exec($this->multi, $running);
        } while (CURLM_CALL_MULTI_PERFORM === $status);
        if (0 === $running) {
            $this->done = true;
            return;
        }
        if (empty($this->chunks)) {
            curl_multi_select($this->multi, 1.0);
        }
    }

    public function getIterator(): \Generator
    {
        for (;;) {
            if (!empty($this->chunks)) {
                yield array_shift($this->chunks);
                continue;
            }
            if ($this->done) {
                break;
            }
            $this->pump();
        }
        $this->close();
    }

    // Releases the connection without reading the rest.
    public function close(): void
    {
        $this->done = true;
        $this->chunks = [];
        if (null !== $this->handle) {
            curl_multi_remove_handle($this->multi, $this->handle);
            curl_close($this->handle);
            curl_multi_close($this->multi);
            $this->handle = null;
        }
    }

    public function jsonSerialize(): array
    {
        return ['binary$' => 'stream'];
    }

    public function __debugInfo(): array
    {
        return $this->jsonSerialize();
    }
}


class ProjectNameFetcher
{
    // Default User-Agent — many CDNs (notably Cloudflare) reject requests
    // with PHP's default UA (which file_get_contents doesn't even set),
    // returning 403 before the request reaches the origin. The project's
    // agent (main.kit.http.useragent) is browser-shaped unless the model says
    // otherwise. Users can override by passing a User-Agent header in fetchdef.
    public const DEFAULT_USER_AGENT = 'PROJECTUSERAGENT';

    // One cURL handle per process, reset between calls rather than closed:
    // curl_reset keeps the connection cache, so the next request to the
    // same host reuses the open connection.
    private static $curl = null;

    private static function curlHandle(string $fullurl)
    {
        if (self::$curl === null) {
            self::$curl = curl_init();
        } else {
            curl_reset(self::$curl);
        }
        curl_setopt(self::$curl, CURLOPT_URL, $fullurl);
        return self::$curl;
    }

    public const GETONLY_ENV = 'VOXGIG_GETONLY_GUARD';

    // A GET-only live run refuses any other method before it is sent, on
    // either transport below. The path alone: the query can carry a
    // credential, and nothing has cleaned this line.
    public static function getOnlyRefusal(string $fullurl, string $method): ?ProjectNameError
    {
        if (getenv(self::GETONLY_ENV) !== 'TRUE' || $method === 'GET') {
            return null;
        }
        $path = parse_url($fullurl, PHP_URL_PATH);
        $path = is_string($path) && $path !== '' ? $path : '/';
        fwrite(STDERR, "[GET-ONLY GUARD] blocked {$method} {$path}\n");
        return new ProjectNameError('fetch_getonly_block', "[GET-ONLY GUARD] blocked {$method} {$path}");
    }

    public const REDIRECT_STATUS = [301, 302, 303, 307, 308];
    public const REDIRECT_MAX = 5;
    public const CREDENTIAL_HEADERS = ['authorization', 'cookie', 'proxy-authorization'];

    // What another origin is not sent: the names every client drops, and
    // whatever the SDK holds as a secret, by its name or by its value. A call
    // with no context is answered from the schema's sensitive names.
    private static function isCredential(?ProjectNameContext $ctx, string $name, mixed $value): bool
    {
        if (in_array(strtolower($name), self::CREDENTIAL_HEADERS, true)) {
            return true;
        }
        $secret = $ctx?->utility?->clean_secret ?? [ProjectNameClean::class, 'secret'];
        return is_callable($secret) && true === $secret($ctx, $name, $value);
    }

    // Neither transport below follows a redirect. A GET or HEAD follows one
    // here, unless the fetch definition says "manual", each hop passing the
    // GET-only guard first; past REDIRECT_MAX hops, or where a body would go
    // to another origin, the 3xx is the answer. Another origin is not sent
    // the request's credentials.
    public static function defaultHttpFetch(
        string $fullurl, array $fetchdef, ?ProjectNameContext $ctx = null
    ): array {
        $method_str = strtoupper($fetchdef['method'] ?? 'GET');
        $follow = in_array($method_str, ['GET', 'HEAD'], true) && ($fetchdef['redirect'] ?? null) !== 'manual';
        $url = $fullurl;
        for ($hops = 0; ; $hops++) {
            $refused = self::getOnlyRefusal($url, $method_str);
            if (null !== $refused) {
                return [null, $refused];
            }
            [$res, $err] = self::sendOnce($url, $method_str, $fetchdef);
            $location = is_array($res) ? ($res['headers']['location'] ?? null) : null;
            $next = $follow && is_string($location) && $hops < self::REDIRECT_MAX
                && in_array($res['status'], self::REDIRECT_STATUS, true)
                ? self::resolveLocation($url, $location) : null;
            if (null === $next) {
                return [$res, $err];
            }
            if (self::origin($next) !== self::origin($url)) {
                if (null !== ($fetchdef['body'] ?? null)) {
                    return [$res, $err];
                }
                $fetchdef['headers'] = array_filter($fetchdef['headers'] ?? [],
                    fn($v, $k) => !self::isCredential($ctx, (string)$k, $v), ARRAY_FILTER_USE_BOTH);
            }
            $url = $next;
        }
    }

    // The Location resolved against the URL that answered with it (RFC 3986 5.2).
    public static function resolveLocation(string $base, string $loc): ?string
    {
        $loc = preg_replace('/#.*$/s', '', preg_replace('/\s+/', '', $loc));
        if (preg_match('/^[A-Za-z][A-Za-z0-9+.-]*:/', $loc)) {
            return $loc;
        }
        if (!preg_match('~^([^:/?#]+):(?://([^/?#]*))?([^?#]*)(\?[^#]*)?~', $base, $m)) {
            return null;
        }
        [$scheme, $auth, $path, $query] = [$m[1], $m[2] ?? '', $m[3] ?? '', $m[4] ?? ''];
        if (str_starts_with($loc, '//')) {
            return $scheme . ':' . $loc;
        }
        $path = '' === $path ? '/' : $path;
        $qat = strpos($loc, '?');
        $lpath = false === $qat ? $loc : substr($loc, 0, $qat);
        $lquery = false === $qat ? null : substr($loc, $qat);
        if ('' === $lpath) {
            $lpath = $path;
            $lquery = $lquery ?? $query;
        } elseif ('/' !== $lpath[0]) {
            $lpath = substr($path, 0, strrpos($path, '/') + 1) . $lpath;
        }
        $out = [];
        foreach (explode('/', $lpath) as $seg) {
            if ('..' === $seg) {
                if (1 < count($out)) {
                    array_pop($out);
                }
            } elseif ('.' !== $seg) {
                $out[] = $seg;
            }
        }
        if (preg_match('~(^|/)\.\.?$~', $lpath)) {
            $out[] = '';
        }
        return $scheme . '://' . $auth . implode('/', $out) . ($lquery ?? '');
    }

    private static function origin(string $url): string
    {
        $p = parse_url(strtolower($url));
        $scheme = $p['scheme'] ?? '';
        return $scheme . '://' . ($p['host'] ?? '') . ':' . ($p['port'] ?? ('https' === $scheme ? 443 : 80));
    }

    private static function sendOnce(string $fullurl, string $method_str, array $fetchdef): array
    {
        $body_str = $fetchdef['body'] ?? null;
        if (is_resource($body_str)) {
            $body_str = stream_get_contents($body_str);
        }
        // Without cURL a body read from its sources is sent whole.
        if ($body_str instanceof ProjectNameBodyReader && !function_exists('curl_init')) {
            $body_str = $body_str->readAll();
        }
        $headers = $fetchdef['headers'] ?? [];

        $header_lines = [];
        $has_ua = false;
        foreach ($headers as $k => $v) {
            if (is_string($v)) {
                if (strcasecmp($k, 'user-agent') === 0) {
                    $has_ua = true;
                }
                $header_lines[] = "{$k}: {$v}";
            }
        }
        if (!$has_ua) {
            $header_lines[] = 'User-Agent: ' . self::DEFAULT_USER_AGENT;
        }

        // Prefer cURL when available — its header capture is reliable across
        // PHP versions, while file_get_contents + custom stream wrappers
        // don't propagate $http_response_header for user-defined wrappers
        // in PHP 8.3+.
        if (function_exists('curl_init')) {
            $transfer = $fetchdef['transfer'] ?? null;
            if (null !== $transfer && 'read' === ($transfer['direction'] ?? null)) {
                return self::curlStream($fullurl, $method_str, $header_lines);
            }
            return self::curlFetch($fullurl, $method_str, $body_str, $header_lines);
        }

        $opts = [
            'http' => [
                'method' => $method_str,
                'ignore_errors' => true,
                'follow_location' => 0,
            ],
        ];

        if (is_string($body_str)) {
            $opts['http']['content'] = $body_str;
        }

        if (!empty($header_lines)) {
            $opts['http']['header'] = implode("\r\n", $header_lines);
        }

        $context = stream_context_create($opts);
        error_clear_last();
        $response_body = @file_get_contents($fullurl, false, $context);

        // A request that got no answer fails the operation. The stream
        // wrapper's warning names the URL, which is left out.
        if ($response_body === false) {
            $warning = error_get_last()['message'] ?? 'request failed';
            return [null, preg_replace('/^file_get_contents\(.*?\):\s*/', '', $warning)];
        }

        $status = 0;
        $status_text = '';
        $resp_headers = [];

        $response_headers = function_exists('http_get_last_response_headers')
            ? http_get_last_response_headers()
            : ($http_response_header ?? []);

        if (is_array($response_headers)) {
            foreach ($response_headers as $header) {
                if (preg_match('/^HTTP\/\S+\s+(\d+)\s+(.*)$/i', $header, $matches)) {
                    $status = (int)$matches[1];
                    $status_text = trim($matches[2]);
                } else {
                    $parts = explode(':', $header, 2);
                    if (count($parts) === 2) {
                        $resp_headers[strtolower(trim($parts[0]))] = trim($parts[1]);
                    }
                }
            }
        }

        // The stream wrapper does not decode a compressed body, which a
        // server may send whatever the request asked for.
        [$response_body, $decode_err] = self::decodeBody($response_body, $resp_headers['content-encoding'] ?? '');
        if (null !== $decode_err) {
            return [null, $decode_err];
        }

        $json_body = null;
        $unreadable = false;
        if (trim($response_body) !== '') {
            $decoded = json_decode($response_body, true);
            if (json_last_error() === JSON_ERROR_NONE) {
                $json_body = $decoded;
            } else {
                $unreadable = true;
            }
        }

        return [
            [
                'status' => $status,
                'statusText' => $status_text,
                'headers' => $resp_headers,
                'json' => function () use ($json_body) { return $json_body; },
                'body' => $response_body,
                'unreadable' => $unreadable,
            ],
            null,
        ];
    }

    // A gzip or deflate body decoded, as cURL does with CURLOPT_ENCODING; a
    // deflate body is zlib-wrapped, or raw as some servers
    // send it. Any other encoding is left as it came.
    public static function decodeBody(string $body, string $encoding): array
    {
        $encoding = strtolower(trim($encoding));
        if ('' === $body || !in_array($encoding, ['gzip', 'x-gzip', 'deflate'], true)) {
            return [$body, null];
        }
        if (!function_exists('gzdecode')) {
            return [null, "response body is {$encoding} encoded, and this PHP has no zlib to decode it"];
        }
        if ('deflate' === $encoding) {
            $decoded = @gzuncompress($body);
            if (false === $decoded) {
                $decoded = @gzinflate($body);
            }
        } else {
            $decoded = @gzdecode($body);
        }
        if (!is_string($decoded)) {
            return [null, "response body is not valid {$encoding} data"];
        }
        return [$decoded, null];
    }

    private static function curlFetch(string $fullurl, string $method, $body_str, array $header_lines): array
    {
        $ch = self::curlHandle($fullurl);
        curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
        curl_setopt($ch, CURLOPT_HEADER, false);
        curl_setopt($ch, CURLOPT_FOLLOWLOCATION, false);
        curl_setopt($ch, CURLOPT_TIMEOUT, 30);
        curl_setopt($ch, CURLOPT_CONNECTTIMEOUT, 10);
        curl_setopt($ch, CURLOPT_CUSTOMREQUEST, $method);
        // '' offers every encoding this cURL decodes, and decodes it: a
        // server may compress its answer whatever the request asked for.
        curl_setopt($ch, CURLOPT_ENCODING, '');
        if (!empty($header_lines)) {
            curl_setopt($ch, CURLOPT_HTTPHEADER, $header_lines);
        }
        if (is_string($body_str)) {
            curl_setopt($ch, CURLOPT_POSTFIELDS, $body_str);
        } elseif ($body_str instanceof ProjectNameBodyReader) {
            // Read as it is sent: a declared length, else chunked.
            curl_setopt($ch, CURLOPT_UPLOAD, true);
            curl_setopt($ch, CURLOPT_READFUNCTION,
                fn ($_ch, $_fd, int $length): string => $body_str->read($length));
            $length = null;
            foreach ($header_lines as $line) {
                if (1 === preg_match('/^content-length:\s*(\d+)$/i', $line, $m)) {
                    $length = (int)$m[1];
                }
            }
            if (null !== $length) {
                curl_setopt($ch, CURLOPT_INFILESIZE, $length);
            } else {
                $header_lines[] = 'Transfer-Encoding: chunked';
                curl_setopt($ch, CURLOPT_HTTPHEADER, $header_lines);
            }
        }

        $resp_headers = [];
        curl_setopt($ch, CURLOPT_HEADERFUNCTION,
            function ($_ch, $hdr) use (&$resp_headers) {
                $trimmed = trim($hdr);
                if ($trimmed !== '') {
                    $resp_headers[] = $trimmed;
                }
                return strlen($hdr);
            });

        $response_body = curl_exec($ch);
        if ($response_body === false) {
            $err = curl_error($ch) ?: 'curl_exec failed';
            return [
                [
                    'status' => 0,
                    'statusText' => 'Error',
                    'headers' => [],
                    'json' => function () { return null; },
                    'body' => '',
                ],
                $err,
            ];
        }

        $status = 0;
        $status_text = '';
        $resp_kv = [];
        foreach ($resp_headers as $h) {
            if (preg_match('/^HTTP\/\S+\s+(\d+)\s*(.*)$/i', $h, $m)) {
                $status = (int)$m[1];
                $status_text = trim($m[2]);
            } else {
                $parts = explode(':', $h, 2);
                if (count($parts) === 2) {
                    $resp_kv[strtolower(trim($parts[0]))] = trim($parts[1]);
                }
            }
        }

        $json_body = null;
        $unreadable = false;
        if ($response_body !== false && trim((string)$response_body) !== '') {
            $decoded = json_decode($response_body, true);
            if (json_last_error() === JSON_ERROR_NONE) {
                $json_body = $decoded;
            } else {
                $unreadable = true;
            }
        }

        return [
            [
                'status' => $status,
                'statusText' => $status_text,
                'headers' => $resp_kv,
                'json' => function () use ($json_body) { return $json_body; },
                'body' => (string)$response_body,
                'unreadable' => $unreadable,
            ],
            null,
        ];
    }

    // A download of a binary transfer is answered as a stream: its headers
    // first, its body read as the caller takes it. cURL's multi interface is
    // driven only when the reader needs another chunk. A redirect or an error
    // status is read whole, as before, and the body is never decoded here.
    private static function curlStream(string $fullurl, string $method, array $header_lines): array
    {
        $ch = curl_init($fullurl);
        $stream = new ProjectNameResponseStream($ch);
        curl_setopt($ch, CURLOPT_FOLLOWLOCATION, false);
        curl_setopt($ch, CURLOPT_CONNECTTIMEOUT, 10);
        curl_setopt($ch, CURLOPT_CUSTOMREQUEST, $method);
        if (!empty($header_lines)) {
            curl_setopt($ch, CURLOPT_HTTPHEADER, $header_lines);
        }
        curl_setopt($ch, CURLOPT_HEADERFUNCTION, [$stream, 'header']);
        curl_setopt($ch, CURLOPT_WRITEFUNCTION, [$stream, 'write']);

        $err = $stream->start();
        if (null !== $err) {
            return [null, $err];
        }

        $status = $stream->status;
        if ($status < 200 || 299 < $status) {
            $body = '';
            foreach ($stream as $chunk) {
                $body .= $chunk;
            }
            [$body, $decode_err] = self::decodeBody($body, $stream->headers['content-encoding'] ?? '');
            $body = $body ?? '';
            $decoded = '' === trim($body) ? null : json_decode($body, true);
            return [[
                'status' => $status,
                'statusText' => $stream->statusText,
                'headers' => $stream->headers,
                'json' => fn () => $decoded,
                'body' => $body,
                'unreadable' => false,
            ], null];
        }

        return [[
            'status' => $status,
            'statusText' => $stream->statusText,
            'headers' => $stream->headers,
            'json' => fn () => null,
            'stream' => $stream,
        ], null];
    }

    public static function call(ProjectNameContext $ctx, string $fullurl, array $fetchdef): array
    {
        if ($ctx->client->mode !== 'live') {
            return [null, $ctx->make_error('fetch_mode_block',
                "Request blocked by mode: \"{$ctx->client->mode}\" (URL was: \"{$fullurl}\")")];
        }

        $options = $ctx->client->options_map();
        if (\Voxgig\Struct\Struct::getpath($options, 'feature.test.active') === true) {
            return [null, $ctx->make_error('fetch_test_block',
                "Request blocked as test feature is active (URL was: \"{$fullurl}\")")];
        }

        $sys_fetch = self::systemFetch($options);

        if (self::usesDefault($ctx)) {
            if (null !== $ctx->spec) {
                $ctx->spec->headers = self::sentHeaders($ctx->spec->headers);
            }
            return self::defaultHttpFetch($fullurl, $fetchdef, $ctx);
        }
        if (is_callable($sys_fetch)) {
            return $sys_fetch($fullurl, $fetchdef);
        }

        return [null, $ctx->make_error('fetch_invalid', 'system.fetch is not a valid function')];
    }

    // getpath answers a missing path with the struct port's UNDEF sentinel:
    // one stdClass for the whole process, which setprop writes into when it
    // is handed as a parent. It must never be read, or kept, as a fetcher.
    public static function systemFetch(mixed $options): mixed
    {
        $fetch = \Voxgig\Struct\Struct::getpath($options, 'system.fetch');
        return $fetch === \Voxgig\Struct\Struct::undef() ? null : $fetch;
    }

    // An empty map or list for `system.fetch` names no fetcher either.
    public static function usesDefault(ProjectNameContext $ctx): bool
    {
        $sys_fetch = self::systemFetch($ctx->client->options_map());
        $is_empty_obj = ($sys_fetch instanceof \stdClass) && empty(get_object_vars($sys_fetch));
        $is_empty_arr = is_array($sys_fetch) && empty($sys_fetch);
        return $sys_fetch === null || $is_empty_obj || $is_empty_arr;
    }

    // The headers the default transport sends: the request's own, with its
    // agent when they name none. A request's headers travel by value, so the
    // transport cannot record the agent where the response is read.
    public static function sentHeaders(array $headers): array
    {
        foreach ($headers as $k => $v) {
            if (is_string($v) && strcasecmp((string)$k, 'user-agent') === 0) {
                return $headers;
            }
        }
        $headers['user-agent'] = self::DEFAULT_USER_AGENT;
        return $headers;
    }
}
