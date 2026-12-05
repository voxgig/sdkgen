<?php
declare(strict_types=1);

// ProjectName SDK utility: fetcher

require_once __DIR__ . '/../core/Error.php';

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
    /**
     * @param string $fullurl
     * @param string $method
     * @return ?ProjectNameError
     */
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
    /**
     * @param string $fullurl
     * @param array<string, mixed> $fetchdef
     * @param ?ProjectNameContext $ctx
     * @return array{0: ?array<string, mixed>, 1: ?ProjectNameError}
     */
    public static function defaultHttpFetch(
        string $fullurl, array $fetchdef, ?ProjectNameContext $ctx = null
    ): array {
        [$trust, $untrusted] = self::tlsTrust($ctx);
        if (null !== $untrusted) {
            return [null, $untrusted];
        }
        $method_str = strtoupper($fetchdef['method'] ?? 'GET');
        $follow = in_array($method_str, ['GET', 'HEAD'], true) && ($fetchdef['redirect'] ?? null) !== 'manual';
        $signer = $ctx?->client?->_signer ?? null;
        $resign = false;
        $url = $fullurl;
        for ($hops = 0; ; $hops++) {
            $refused = self::getOnlyRefusal($url, $method_str);
            if (null !== $refused) {
                return [null, $refused];
            }
            // A signature covers one request, so a same-origin hop is signed
            // afresh; a cross-origin hop has already lost it with the credentials.
            if ($resign) {
                [$fetchdef, $refused] = $signer($ctx, $url, $fetchdef);
                if (null !== $refused) {
                    return [null, $refused];
                }
            }
            [$res, $err] = self::sendOnce($url, $method_str, $fetchdef, $trust);
            $location = is_array($res) ? ($res['headers']['location'] ?? null) : null;
            $next = $follow && is_string($location) && $hops < self::REDIRECT_MAX
                && in_array($res['status'], self::REDIRECT_STATUS, true)
                ? self::resolveLocation($url, $location) : null;
            if (null === $next) {
                return [$res, $err];
            }
            $crosses = self::origin($next) !== self::origin($url);
            if ($crosses) {
                if (null !== ($fetchdef['body'] ?? null)) {
                    return [$res, $err];
                }
                $fetchdef['headers'] = array_filter($fetchdef['headers'] ?? [],
                    fn($v, $k) => !self::isCredential($ctx, (string)$k, $v), ARRAY_FILTER_USE_BOTH);
            }
            $resign = !$crosses && is_callable($signer);
            $url = $next;
        }
    }

    // The Location resolved against the URL that answered with it (RFC 3986 5.2).
    /**
     * @param string $base
     * @param string $loc
     * @return ?string
     */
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

    // The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted
    // as the authority. Empty is unset; null for neither.
    /**
     * @param ?ProjectNameContext $ctx
     * @return array{0: ?array{pin: ?string, ca: mixed}, 1: ?string}
     */
    public static function tlsTrust(?ProjectNameContext $ctx): array
    {
        $options = null === $ctx ? [] : $ctx->client->options_map();
        $fingerprint = \Voxgig\Struct\Struct::getpath($options, 'tls.fingerprint');
        $ca = \Voxgig\Struct\Struct::getpath($options, 'tls.ca');
        $fingerprint = is_string($fingerprint) ? trim($fingerprint) : '';
        $ca = is_string($ca) ? trim($ca) : '';
        if ('' === $fingerprint && '' === $ca) {
            return [null, null];
        }
        $pin = str_replace(':', '', preg_replace('/^sha256:/', '', strtolower($fingerprint)));
        if ('' !== $fingerprint && !preg_match('/^[0-9a-f]{64}$/', $pin)) {
            return [null, 'tls.fingerprint is not a SHA-256 fingerprint of 64 hex digits'];
        }
        return [['pin' => '' === $fingerprint ? null : $pin, 'ca' => $ca], null];
    }

    // Neither transport takes a certificate pin, so the certificate is read
    // first by a handshake that sends nothing (verified against the ca where
    // one is given) and compared with the pin; the request's own handshake
    // then trusts exactly that certificate, and verifies the chain, the name
    // and the dates against it. Answers the PEM to trust, or a refusal.
    private static function trustAnchor(string $fullurl, array $trust, int $bound): array
    {
        if (null === $trust['pin']) {
            return [$trust['ca'], null];
        }
        $host = parse_url($fullurl, PHP_URL_HOST);
        $port = parse_url($fullurl, PHP_URL_PORT) ?? 443;
        $ssl = ['capture_peer_cert' => true, 'peer_name' => $host,
            'verify_peer' => false, 'verify_peer_name' => false];
        [$cafile, $drop] = '' === $trust['ca'] ? [null, null] : self::pemFile($trust['ca']);
        if (null !== $cafile) {
            $ssl = array_merge($ssl, ['verify_peer' => true, 'verify_peer_name' => true, 'cafile' => $cafile]);
        }
        error_clear_last();
        $socket = @stream_socket_client('tls://' . $host . ':' . $port, $errno, $errstr,
            $bound / 1000, STREAM_CLIENT_CONNECT, stream_context_create(['ssl' => $ssl]));
        if (null !== $drop) {
            $drop();
        }
        if (false === $socket) {
            return [null, $errstr ?: (error_get_last()['message'] ?? 'the TLS handshake failed')];
        }
        $cert = stream_context_get_params($socket)['options']['ssl']['peer_certificate'] ?? null;
        fclose($socket);
        if (null === $cert || openssl_x509_fingerprint($cert, 'sha256') !== $trust['pin']) {
            return [null, "the server's certificate is not the one tls.fingerprint names"];
        }
        openssl_x509_export($cert, $pem);
        return [$pem, null];
    }

    // A PEM in a file of its own, for the options that take only a path, and
    // what removes it.
    private static function pemFile(string $pem): array
    {
        $file = tempnam(sys_get_temp_dir(), 'sdktls');
        file_put_contents($file, $pem);
        return [$file, function () use ($file) { @unlink($file); }];
    }

    private static function sendOnce(string $fullurl, string $method_str, array $fetchdef, ?array $trust = null): array
    {
        if (null !== $trust && 'https' === strtolower((string)parse_url($fullurl, PHP_URL_SCHEME))) {
            $bound = $fetchdef['timeout'] ?? null;
            [$anchor, $refused] = self::trustAnchor($fullurl, $trust,
                is_numeric($bound) && 0 < $bound ? (int)$bound : 30000);
            if (null !== $refused) {
                return [null, $refused];
            }
            $trust['anchor'] = $anchor;
        } else {
            $trust = null;
        }

        $body_str = $fetchdef['body'] ?? null;
        if (is_resource($body_str)) {
            $body_str = stream_get_contents($body_str);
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

        // A bound in milliseconds, for a caller beneath the timeout feature.
        $bound = $fetchdef['timeout'] ?? null;
        $bound = is_numeric($bound) && 0 < $bound ? (int)$bound : 30000;

        // Prefer cURL when available — its header capture is reliable across
        // PHP versions, while file_get_contents + custom stream wrappers
        // don't propagate $http_response_header for user-defined wrappers
        // in PHP 8.3+.
        if (function_exists('curl_init')) {
            return self::curlFetch($fullurl, $method_str, $body_str, $header_lines, $bound, $trust);
        }

        $opts = [
            'http' => [
                'method' => $method_str,
                'ignore_errors' => true,
                'follow_location' => 0,
                'timeout' => $bound / 1000,
            ],
        ];

        $drop = null;
        if (null !== $trust) {
            [$cafile, $drop] = self::pemFile($trust['anchor']);
            $opts['ssl'] = ['verify_peer' => true, 'verify_peer_name' => true, 'cafile' => $cafile];
        }

        if (is_string($body_str)) {
            $opts['http']['content'] = $body_str;
        }

        if (!empty($header_lines)) {
            $opts['http']['header'] = implode("\r\n", $header_lines);
        }

        $context = stream_context_create($opts);
        error_clear_last();
        $response_body = @file_get_contents($fullurl, false, $context);
        if (null !== $drop) {
            $drop();
        }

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
    /**
     * @param string $body
     * @param string $encoding
     * @return array{0: ?string, 1: ?string}
     */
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

    private static function curlFetch(
        string $fullurl, string $method, $body_str, array $header_lines, int $bound, ?array $trust = null
    ): array {
        $ch = self::curlHandle($fullurl);
        if (null !== $trust) {
            // The anchor alone: no system bundle or directory beside it.
            curl_setopt($ch, CURLOPT_SSL_VERIFYPEER, true);
            curl_setopt($ch, CURLOPT_SSL_VERIFYHOST, 2);
            curl_setopt($ch, CURLOPT_CAPATH, null);
            if (defined('CURLOPT_CAINFO_BLOB')) {
                curl_setopt($ch, CURLOPT_CAINFO, null);
                curl_setopt($ch, CURLOPT_CAINFO_BLOB, $trust['anchor']);
            } else {
                [$cafile, $drop] = self::pemFile($trust['anchor']);
                curl_setopt($ch, CURLOPT_CAINFO, $cafile);
            }
        }
        curl_setopt($ch, CURLOPT_RETURNTRANSFER, true);
        curl_setopt($ch, CURLOPT_HEADER, false);
        curl_setopt($ch, CURLOPT_FOLLOWLOCATION, false);
        curl_setopt($ch, CURLOPT_TIMEOUT_MS, $bound);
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
        if (isset($drop)) {
            $drop();
        }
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

    /**
     * @param ProjectNameContext $ctx
     * @param string $fullurl
     * @param array<string, mixed> $fetchdef
     * @return array{0: mixed, 1: ?ProjectNameError}
     */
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
    /**
     * @param mixed $options
     * @return ?callable
     */
    public static function systemFetch(mixed $options): mixed
    {
        $fetch = \Voxgig\Struct\Struct::getpath($options, 'system.fetch');
        return $fetch === \Voxgig\Struct\Struct::undef() ? null : $fetch;
    }

    // An empty map or list for `system.fetch` names no fetcher either.
    /**
     * @param ProjectNameContext $ctx
     * @return bool
     */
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
    /**
     * @param array<string, mixed> $headers
     * @return array<string, mixed>
     */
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
