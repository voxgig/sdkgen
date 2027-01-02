<?php
declare(strict_types=1);

// ProjectName SDK utility: fetcher

require_once __DIR__ . '/../core/Error.php';
require_once __DIR__ . '/Binary.php';
require_once __DIR__ . '/Transfer.php';
require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/Origin.php';


// A response body as it arrives: each chunk taken from the connection when
// the caller asks for it, so little is held but the chunk in hand. A file
// transfer's exchange is held to its connect and idle limits here, since
// this loop, not cURL's own clock, decides when to wait for the connection.
class ProjectNameResponseStream implements \IteratorAggregate, \JsonSerializable
{
    public int $status = 0;
    public string $statusText = '';
    public array $headers = [];
    private bool $headed = false;
    private array $chunks = [];
    private mixed $multi;
    private bool $done = false;
    private float $started;
    private ?float $moved = null;
    private ?float $asked = null;
    private ?string $failed = null;
    private ?ProjectNameError $expired = null;

    /**
     * @param mixed $handle
     * @param array<mixed>|null $limits
     * @param mixed $signal
     */
    public function __construct(private mixed $handle, private ?array $limits = null, private mixed $signal = null)
    {
        $this->multi = curl_multi_init();
        $this->started = self::now();
    }

    private static function now(): float
    {
        return hrtime(true) / 1e6;
    }

    // A byte moved, in either direction.
    /**
     * @return void
     */
    public function touch(): void
    {
        $this->moved = self::now();
    }

    /**
     * @param mixed $_ch
     * @param string $line
     * @return int
     */
    public function header(mixed $_ch, string $line): int
    {
        $this->touch();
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

    /**
     * @param mixed $_ch
     * @param string $chunk
     * @return int
     */
    public function write(mixed $_ch, string $chunk): int
    {
        $this->touch();
        $this->chunks[] = $chunk;
        return strlen($chunk);
    }

    // Runs the request until its headers are in; an error answers why.
    /**
     * @return ProjectNameError|string|null
     */
    public function start(): ProjectNameError|string|null
    {
        curl_multi_add_handle($this->multi, $this->handle);
        while (!$this->headed && !$this->done) {
            $this->pump();
        }
        if (null !== $this->expired) {
            return $this->expired;
        }
        if (!$this->headed) {
            $err = curl_error($this->handle) ?: 'the request got no answer';
            $this->close();
            return $err;
        }
        return null;
    }

    // The limit that runs now, and the time left on it in ms, or null.
    private function remaining(): ?array
    {
        if (null === $this->limits) {
            return null;
        }
        $kind = null === $this->moved ? 'connect' : 'idle';
        $ms = $this->limits[$kind];
        if (0 >= $ms) {
            return null;
        }
        // The idle limit times the network from when the reader asked, never
        // the reader itself.
        $since = max($this->moved ?? $this->started, $this->asked ?? 0.0);
        return [$kind, $ms, $ms - (self::now() - $since)];
    }

    private function pump(): void
    {
        do {
            $status = curl_multi_exec($this->multi, $running);
        } while (CURLM_CALL_MULTI_PERFORM === $status);
        if (0 === $running) {
            $info = curl_multi_info_read($this->multi);
            // A server may answer an upload and close before it has read it whole.
            $answered = $this->headed && CURLE_SEND_ERROR === ($info['result'] ?? null);
            if (is_array($info) && CURLE_OK !== $info['result'] && !$answered) {
                $this->failed = curl_strerror($info['result']);
                // cURL holds the connection to the connect limit as well, and may end it first.
                if (CURLE_OPERATION_TIMEDOUT === $info['result'] && null === $this->moved && null !== $this->limits) {
                    $this->expired = ProjectNameTransfer::timeoutError('connect', (int)$this->limits['connect']);
                    $this->close();
                }
            }
            $this->done = true;
            return;
        }
        // A read waiting on the network ends as soon as the call is cancelled.
        if (null !== $this->signal && ProjectNameControl::cancelled($this->signal)) {
            $this->expired = new ProjectNameError('request_aborted', "request: aborted by the caller's signal");
            $this->close();
            return;
        }
        $left = $this->remaining();
        if (null !== $left && 0 >= $left[2]) {
            $this->expired = ProjectNameTransfer::timeoutError($left[0], (int)$left[1]);
            $this->close();
            return;
        }
        if (empty($this->chunks)) {
            $wait = null === $left ? 1.0 : min(1.0, max(0.001, $left[2] / 1000));
            $wait = null === $this->signal ? $wait : min($wait, 0.05);
            if (-1 === curl_multi_select($this->multi, $wait)) {
                usleep((int)($wait * 1e6));
            }
        }
    }

    /**
     * @return \Generator
     */
    public function getIterator(): \Generator
    {
        $this->asked = self::now();
        for (;;) {
            if (null !== $this->expired) {
                throw $this->expired;
            }
            if (!empty($this->chunks)) {
                yield array_shift($this->chunks);
                $this->asked = self::now();
                continue;
            }
            if ($this->done) {
                break;
            }
            $this->pump();
        }
        $this->close();
        if (null !== $this->failed) {
            throw new \RuntimeException('the transfer failed: ' . $this->failed);
        }
    }

    // Releases the connection without reading the rest.
    /**
     * @return void
     */
    public function close(): void
    {
        $this->done = true;
        $this->chunks = [];
        if (null !== $this->handle) {
            curl_multi_remove_handle($this->multi, $this->handle);
            curl_multi_close($this->multi);
            $this->handle = null;
        }
    }

    /**
     * @return array<mixed>
     */
    public function jsonSerialize(): array
    {
        return ['binary$' => 'stream'];
    }

    /**
     * @return array<mixed>
     */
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

    // Neither transport below follows a redirect: this loop does, reading
    // each Location itself. A GET or HEAD follows one here, unless the fetch
    // definition says "manual", each hop passing the GET-only guard first;
    // past REDIRECT_MAX hops, or where a body would go to another origin, the
    // 3xx is the answer. A credential crosses origins only between two of the
    // API's own. A file transfer follows a hop of any method under its own
    // rule (ProjectNameTransfer::hopRefusal), its capability URL registered
    // as a secret before anything can record it.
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
            return [null, $ctx->make_error('fetch_tls', $untrusted)];
        }
        $method_str = strtoupper($fetchdef['method'] ?? 'GET');
        $transfer = ProjectNameTransfer::of($ctx, $fetchdef);
        $limits = null === $transfer ? null : ProjectNameTransfer::limits($ctx);
        $refused = self::getOnlyRefusal($fullurl, $method_str);
        if (null !== $refused) {
            return [null, $refused];
        }
        $body = $fetchdef['body'] ?? null;
        if (!is_resource($body) && !($body instanceof ProjectNameBodyReader)) {
            $body = ProjectNamePlain::sentBody($body);
            if ($body instanceof \InvalidArgumentException) {
                return [null, new ProjectNameError('request_body_encode', $body->getMessage())];
            }
            $fetchdef['body'] = $body;
        }
        $most = null === $ctx ? null :
            fn (int $status, array $headers): ?int => ProjectNameResultBody::textBound($ctx, $status, $headers);
        // Each answer names the URL that gave it, which the cost feature checks
        // before it reads a price. Every attempt and every hop looks at an empty
        // body: a file can have grown since the last one.
        $own = function (string $url, array $def) use ($ctx, $fullurl, $trust, $limits, $most): array {
            $failure = ProjectNameTransfer::checkEmpty($def);
            if (null !== $failure) {
                return [null, $failure];
            }
            $held = null !== $trust && ProjectNameOrigin::trustHolds($ctx, $url, $fullurl, $def) ? $trust : null;
            [$res, $err] = self::sendOnce($url, strtoupper($def['method'] ?? 'GET'), $def, $held, $limits, $most);
            if (is_array($res)) {
                $res['url'] = $url;
            }
            return [$res, $err];
        };
        $follow = (self::governed($ctx, $fetchdef) || in_array($method_str, ['GET', 'HEAD'], true))
            && ($fetchdef['redirect'] ?? null) !== 'manual';
        return $follow ? self::followRedirects($ctx, $own, $fullurl, $fetchdef) : $own($fullurl, $fetchdef);
    }

    private const FILE_REDIRECT = [301, 302, 307, 308];

    // A request whose body was built from a binary source.
    /**
     * @param ProjectNameContext|null $ctx
     * @return bool
     */
    public static function carriesFile(?ProjectNameContext $ctx): bool
    {
        return !empty($ctx?->sources);
    }

    // Whether a request's body is a file, its operation's or one written by a link.
    private static function sendsFile(?ProjectNameContext $ctx, array $fetchdef): bool
    {
        return self::carriesFile($ctx) || (null !== ($fetchdef['body'] ?? null) &&
            'write' === (ProjectNameTransfer::of($ctx, $fetchdef)['direction'] ?? null));
    }

    // A transfer, or a request that carries a file.
    /**
     * @param ProjectNameContext|null $ctx
     * @param array<mixed> $fetchdef
     * @return bool
     */
    public static function governed(?ProjectNameContext $ctx, array $fetchdef): bool
    {
        return null !== ProjectNameTransfer::of($ctx, $fetchdef) || self::carriesFile($ctx);
    }

    // A GET or HEAD follows a redirect, unless the fetch definition says
    // "manual", each hop passing the GET-only guard first; past REDIRECT_MAX
    // hops, or where a body would go to another origin, the 3xx is the
    // answer. A credential crosses origins only between two of the API's own.
    // A file transfer, or a request that carries a file, decides each hop for
    // itself, whatever its method and whatever fetch sends it: a supplied
    // fetch is asked not to follow, and one that followed anyway is refused.
    /**
     * @param ?ProjectNameContext $ctx
     * @param callable $fetch
     * @param string $fullurl
     * @param array<string, mixed> $fetchdef
     * @return array{0: ?array<string, mixed>, 1: mixed}
     */
    public static function followRedirects(?ProjectNameContext $ctx, callable $fetch, string $fullurl,
        array $fetchdef): array
    {
        $governed = self::governed($ctx, $fetchdef);
        $signer = ProjectNameOrigin::isBare($fetchdef) ? null : ($ctx?->client?->_signer ?? null);
        $link = ProjectNameOrigin::linkOf($ctx, $fetchdef);
        $url = $fullurl;
        $def = $governed ? array_merge($fetchdef, ['redirect' => 'manual']) : $fetchdef;
        $left = false;
        for ($hops = 0; ; $hops++) {
            [$res, $err] = $fetch($url, $def);
            if (null !== $err || !is_array($res)) {
                return [$res, $err];
            }
            $status = (int)($res['status'] ?? 0);

            if ($governed && (true === ($res['redirected'] ?? null) ||
                (is_string($res['url'] ?? null) && '' !== $res['url'] &&
                ProjectNameOrigin::originOf($res['url']) !== ProjectNameOrigin::originOf($url)))) {
                ProjectNameTransfer::cancelBody($res);
                return [null, ProjectNameTransfer::redirectRefused($ctx, $status,
                    'the transport followed a redirect itself')];
            }

            // A request that carries a file never resolves on a redirect it leaves.
            $filed = null === ProjectNameTransfer::of($ctx, $def) && self::carriesFile($ctx) &&
                in_array($status, self::FILE_REDIRECT, true);
            $unfollowed = function (string $why) use ($ctx, $res, $status): array {
                ProjectNameTransfer::cancelBody($res);
                return [null, ProjectNameTransfer::redirectRefused($ctx, $status, $why)];
            };

            $location = ProjectNameMedia::headerValue($res['headers'] ?? [], 'location');
            if ('' === $location || !in_array($status, self::REDIRECT_STATUS, true) || self::REDIRECT_MAX <= $hops) {
                return !$filed ? [$res, $err] :
                    $unfollowed('' === $location ? 'it names no location' : 'it is past the redirect limit');
            }
            $next = self::resolveLocation($url, $location);
            if (null === $next) {
                return !$filed ? [$res, $err] : $unfollowed('its location is not a URL');
            }

            // As a browser does: a 303, or a 301 or 302 to a POST, becomes a GET.
            $method = strtoupper($def['method'] ?? 'GET');
            $toget = 303 === $status ? !in_array($method, ['GET', 'HEAD'], true) :
                'POST' === $method && !in_array($status, [307, 308], true);
            $cross = ProjectNameOrigin::originOf($next) !== ProjectNameOrigin::originOf($url);
            // A credential crosses origins only between two of the API's own.
            $leaves = $cross && !(ProjectNameOrigin::apiOrigin($ctx, $url, $link) &&
                ProjectNameOrigin::apiOrigin($ctx, $next, $link));
            $body = $toget ? null : ($def['body'] ?? null);

            if ($toget && 303 !== $status && self::sendsFile($ctx, $def)) {
                return $unfollowed('it would send the request again without its file');
            }

            $transfer = ProjectNameTransfer::of($ctx, $def) ??
                (null !== $body && self::carriesFile($ctx) ? ['direction' => 'write'] : null);
            if (null !== $transfer) {
                if ($cross) {
                    ProjectNameTransfer::registerCapability($ctx, $next);
                }
                $resent = null === $body ? ['body' => null, 'spent' => false] : ProjectNameTransfer::resendBody($def);
                $why = ProjectNameTransfer::hopRefusal($ctx, $transfer, $def, $url, $next) ??
                    ($resent['spent'] ? 'its body, a stream, cannot be sent again' : null);
                if (null !== $why) {
                    return $unfollowed($why);
                }
                $body = $resent['body'];
            } elseif (null !== $body && ($cross || ProjectNameTransfer::isStreamBody($body))) {
                return [$res, $err];
            }

            $headers = [];
            foreach ($def['headers'] ?? [] as $name => $value) {
                $dropped = ($toget && str_starts_with(strtolower((string)$name), 'content-')) ||
                    ($leaves && self::isCredential($ctx, (string)$name, $value));
                if (!$dropped) {
                    $headers[$name] = $value;
                }
            }
            $nextdef = array_merge($def, ['method' => $toget ? 'GET' : $method, 'headers' => $headers]);
            if (null === $body) {
                unset($nextdef['body'], $nextdef['reopen']);
            } else {
                $nextdef['body'] = $body;
            }

            $refused = self::getOnlyRefusal($next, $nextdef['method']);
            if (null !== $refused) {
                ProjectNameTransfer::cancelBody($res);
                return [null, $refused];
            }

            // A signature covers one request, so a hop is signed afresh while
            // the chain stays on the API's origins; once it has left them, no
            // hop is signed, and a bare request never is.
            $left = $left || $leaves;
            if (!$left && is_callable($signer)) {
                [$nextdef, $refused] = $signer($ctx, $next, $nextdef);
                if (null !== $refused) {
                    ProjectNameTransfer::cancelBody($res);
                    return [null, $refused];
                }
            }

            ProjectNameTransfer::cancelBody($res);
            $url = $next;
            $def = $nextdef;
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

    // The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted
    // as the authority. Empty is unset; null for neither.
    /**
     * @param ?ProjectNameContext $ctx
     * @return array{0: ?array{pin: ?string, ca: mixed}, 1: ?string}
     */
    public static function tlsTrust(?ProjectNameContext $ctx): array
    {
        $fingerprint = ProjectNameOption::option($ctx, ProjectNameOption::entry('tls.fingerprint'));
        $ca = ProjectNameOption::option($ctx, ProjectNameOption::entry('tls.ca'));
        $fingerprint = is_string($fingerprint) ? trim($fingerprint) : '';
        $ca = is_string($ca) ? trim($ca) : '';
        if ('' === $fingerprint && '' === $ca) {
            return [null, null];
        }
        $pin = str_replace(':', '', preg_replace('/^sha256:/', '', strtolower($fingerprint)));
        if ('' !== $fingerprint && !preg_match('/^[0-9a-f]{64}$/', $pin)) {
            return [null, ProjectNameOption::path('tls.fingerprint') .
                ' is not a SHA-256 fingerprint of 64 hex digits'];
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
            return [null, "the server's certificate is not the one " .
                ProjectNameOption::path('tls.fingerprint') . ' names'];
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

    // The milliseconds that a request has: the timeout feature's, or what an
    // attempt before this one has left of them.
    private static function bound(array $fetchdef): int
    {
        $bound = $fetchdef['timeout'] ?? null;
        $bound = is_numeric($bound) && 0 < $bound ? (int)$bound : 30000;
        $end = $fetchdef['deadline'] ?? null;
        return is_float($end) ? max(1, min($bound, (int)ceil(1000 * ($end - microtime(true))))) : $bound;
    }

    // `$most` gives the most bytes to read of an answer that is text.
    private static function sendOnce(
        string $fullurl, string $method_str, array $fetchdef, ?array $trust = null, ?array $limits = null,
        ?\Closure $most = null
    ): array
    {
        if (null !== $trust && 'https' === strtolower((string)parse_url($fullurl, PHP_URL_SCHEME))) {
            $connect = (int)($limits['connect'] ?? 0);
            $end = 0 < $connect ? microtime(true) + $connect / 1000 : INF;
            [$anchor, $refused] = self::trustAnchor($fullurl, $trust, 0 < $connect ? $connect : self::bound($fetchdef));
            if (null !== $refused) {
                return [null, $end <= microtime(true) ? ProjectNameTransfer::timeoutError('connect', $connect) : $refused];
            }
            $trust['anchor'] = $anchor;
        } else {
            $trust = null;
        }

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
        // cURL sends a header without a value only where its line ends in ";".
        $bare = function_exists('curl_init') ? ';' : ':';
        foreach ($headers as $k => $v) {
            if (null !== $v) {
                if (strcasecmp((string)$k, 'user-agent') === 0) {
                    $has_ua = true;
                }
                $text = ProjectNamePlain::headerText($k, $v);
                $header_lines[] = '' === trim($text) ? $k . $bare : $k . ': ' . $text;
            }
        }
        if (!$has_ua && !ProjectNameOrigin::isBare($fetchdef)) {
            $header_lines[] = 'User-Agent: ' . self::DEFAULT_USER_AGENT;
        }
        // A server may refuse a write that does not state its body's length.
        if (null === $body_str && in_array(strtoupper($method_str), ['POST', 'PUT', 'PATCH'], true)
            && !isset(array_change_key_case($headers)['content-length'])) {
            $header_lines[] = 'Content-Length: 0';
        }

        // What cURL adds by itself, another origin is not sent.
        if (ProjectNameOrigin::isBare($fetchdef) && function_exists('curl_init')) {
            $stated = array_change_key_case($headers);
            foreach (['Accept', 'Content-Type', 'Expect'] as $name) {
                if (!isset($stated[strtolower($name)])) {
                    $header_lines[] = $name . ':';
                }
            }
        }

        $bound = self::bound($fetchdef);

        // Prefer cURL when available — its header capture is reliable across
        // PHP versions, while file_get_contents + custom stream wrappers
        // don't propagate $http_response_header for user-defined wrappers
        // in PHP 8.3+.
        if (function_exists('curl_init')) {
            if (null !== $limits) {
                $transfer = $fetchdef['transfer'] ?? null;
                $streamed = null === $body_str && 'read' === ($transfer['direction'] ?? null);
                $leg = true === ($transfer['leg'] ?? null);
                try {
                    return self::curlStream($fullurl, $method_str, $header_lines, $body_str, $limits, $streamed, $leg,
                        $trust, $fetchdef['signal'] ?? null);
                } catch (\Throwable $err) {
                    return [null, $err];
                }
            }
            return self::curlFetch($fullurl, $method_str, $body_str, $header_lines, $bound, $trust, $most);
        }

        $opts = [
            'http' => [
                'method' => $method_str,
                'ignore_errors' => true,
                'follow_location' => 0,
                'timeout' => $bound / 1000,
                'auto_decode' => false,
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
        $response_stream = @fopen($fullurl, 'rb', false, $context);
        if (null !== $drop) {
            $drop();
        }

        // A request that got no answer fails the operation. The stream
        // wrapper's warning names the URL, which is left out.
        if ($response_stream === false) {
            $warning = error_get_last()['message'] ?? 'request failed';
            return [null, preg_replace('/^fopen\(.*?\):\s*/', '', $warning)];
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
        $encoding = $resp_headers['content-encoding'] ?? '';
        $take = null === $most ? null : $most($status, $resp_headers);
        $bodiless = 'HEAD' === strtoupper($method_str) || in_array($status, [204, 304], true);
        $pieces = self::bodyPieces($response_stream, $bodiless ? ['content-length' => '0'] : $resp_headers);
        [$response_body, $decode_err] = null === $take ?
            self::decodeBody(implode('', iterator_to_array($pieces, false)), $encoding) :
            self::bodyStart($pieces, $encoding, $take);
        $cut = null !== $take && null === $decode_err && $take <= strlen($response_body);
        if (!$cut && !$pieces->valid() && !$pieces->getReturn()) {
            $decode_err = 'response body ' . (stream_get_meta_data($response_stream)['timed_out'] ?
                'timed out' : 'ended before it was complete');
        }
        fclose($response_stream);
        // A file's refusal keeps its status, whatever is the matter with its text.
        if (null !== $decode_err && (400 > $status || 'read' !== ($fetchdef['transfer']['direction'] ?? null))) {
            return [null, $decode_err];
        }
        $response_body ??= '';

        $json_body = null;
        $unreadable = false;
        $text = $cut ? '' : ProjectNameMedia::jsonText($response_body);
        if (trim($text) !== '') {
            $decoded = json_decode($text, true);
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
                'json' => ProjectNameMedia::textJson($cut ? null : $response_body, $json_body),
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

    // A body's bytes as they arrive, out of its chunks, and at the end whether
    // it came whole: the stream wrapper does not say that one was cut short.
    private static function bodyPieces(mixed $stream, array $headers): \Generator
    {
        if (false === stripos($headers['transfer-encoding'] ?? '', 'chunked')) {
            $stated = 1 === preg_match('/\A[0-9]+\z/', $headers['content-length'] ?? '');
            $left = yield from self::readUpTo($stream, $stated ? (int)$headers['content-length'] : PHP_INT_MAX);
            return $stated ? 0 >= $left : !stream_get_meta_data($stream)['timed_out'];
        }
        while (1 === preg_match('/^[0-9a-f]+/i', (string)fgets($stream, 1024), $size)) {
            if (0 >= hexdec($size[0])) {
                return true;
            }
            if (0 < yield from self::readUpTo($stream, (int)hexdec($size[0]))) {
                return false;
            }
            fgets($stream, 3);
        }
        return false;
    }

    // Answers how much of `$left` did not come.
    private static function readUpTo(mixed $stream, int $left): \Generator
    {
        while (0 < $left && '' !== ($piece = (string)fread($stream, min(8192, $left)))) {
            $left -= strlen($piece);
            yield $piece;
        }
        return $left;
    }

    // The start of a body, decoded as it arrives, `$most` bytes of it at the
    // most.
    private static function bodyStart(\Generator $pieces, string $encoding, int $most): array
    {
        $encoding = strtolower(trim($encoding));
        $coded = in_array($encoding, ['gzip', 'x-gzip', 'deflate'], true);
        if ($coded && !function_exists('inflate_init')) {
            return self::decodeBody('-', $encoding);
        }
        $invalid = [null, "response body is not valid {$encoding} data"];
        $out = $held = '';
        $inflate = null;
        for ($at = 0; strlen($out) < $most; $at++) {
            // Nothing past the bound is waited for: it may never come. What ends the
            // wait for a refusal's text leaves the status that it came with.
            try {
                if (0 < $at) {
                    $pieces->next();
                }
                if (!$pieces->valid()) {
                    break;
                }
            } catch (\Exception) {
                break;
            }
            if (!$coded) {
                $out .= $pieces->current();
                continue;
            }
            $held .= $pieces->current();
            if (null === $inflate) {
                if (strlen($held) < 2) {
                    continue;
                }
                // Deflate is zlib-wrapped, or raw as some servers send it.
                $wrapped = 8 === (ord($held[0]) & 15) && 0 === ((ord($held[0]) << 8) | ord($held[1])) % 31;
                $inflate = inflate_init('deflate' !== $encoding ? ZLIB_ENCODING_GZIP :
                    ($wrapped ? ZLIB_ENCODING_DEFLATE : ZLIB_ENCODING_RAW));
            }
            $piece = @inflate_add($inflate, $held, ZLIB_SYNC_FLUSH);
            $held = '';
            if (false === $piece) {
                return $invalid;
            }
            $out .= $piece;
            if (ZLIB_STREAM_END === inflate_get_status($inflate)) {
                return [substr($out, 0, $most), null];
            }
        }
        $short = strlen($out) < $most && (null !== $inflate || '' !== $held);
        return $short ? $invalid : [substr($out, 0, $most), null];
    }

    // The anchor alone: no system bundle or directory beside it. Answers
    // what removes a file written for it, or null.
    private static function curlTrust(mixed $ch, ?array $trust): ?\Closure
    {
        if (null === $trust) {
            return null;
        }
        curl_setopt($ch, CURLOPT_SSL_VERIFYPEER, true);
        curl_setopt($ch, CURLOPT_SSL_VERIFYHOST, 2);
        curl_setopt($ch, CURLOPT_CAPATH, null);
        if (defined('CURLOPT_CAINFO_BLOB')) {
            curl_setopt($ch, CURLOPT_CAINFO, null);
            curl_setopt($ch, CURLOPT_CAINFO_BLOB, $trust['anchor']);
            return null;
        }
        [$cafile, $drop] = self::pemFile($trust['anchor']);
        curl_setopt($ch, CURLOPT_CAINFO, $cafile);
        return $drop;
    }

    // libcurl's CURL_READFUNC_ABORT, which PHP has no name for.
    private const READ_ABORT = 0x10000000;

    // A body read as it is sent, of its own length or the one that the headers
    // state, else chunked: the headers with what that adds.
    private static function curlUpload(\CurlHandle $ch, \Closure $read, array $header_lines,
        ?\Closure $moved = null, ?int $length = null): array
    {
        foreach (null === $length ? $header_lines : [] as $line) {
            if (1 === preg_match('/^content-length:\s*(\d+)$/i', $line, $m)) {
                $length = (int)$m[1];
            }
        }
        curl_setopt($ch, CURLOPT_UPLOAD, true);
        curl_setopt($ch, CURLOPT_READFUNCTION, function ($_ch, $_fd, int $most) use ($read, $moved): string|int {
            try {
                $chunk = $read($most);
            } catch (\Throwable $_e) {
                // One thrown on is the end of the body to cURL, and the request
                // whole: the reader keeps it for the caller.
                return self::READ_ABORT;
            }
            if (null !== $moved) {
                $moved();
            }
            return $chunk;
        });
        if (null === $length) {
            return [...$header_lines, 'Transfer-Encoding: chunked'];
        }
        curl_setopt($ch, CURLOPT_INFILESIZE, $length);
        return $header_lines;
    }

    // A record request is held to a deadline on the whole exchange: the
    // timeout feature's, where it set one, else the transport's own.
    private static function curlFetch(
        string $fullurl, string $method, $body_str, array $header_lines, int $bound, ?array $trust = null,
        ?\Closure $most = null
    ): array {
        $ch = self::curlHandle($fullurl);
        curl_setopt($ch, CURLOPT_HEADER, false);
        curl_setopt($ch, CURLOPT_FOLLOWLOCATION, false);
        curl_setopt($ch, CURLOPT_TIMEOUT_MS, $bound);
        curl_setopt($ch, CURLOPT_CONNECTTIMEOUT, 10);
        curl_setopt($ch, CURLOPT_CUSTOMREQUEST, $method);
        curl_setopt($ch, CURLOPT_NOBODY, 'HEAD' === $method);
        // '' offers every encoding this cURL decodes, and decodes it: a
        // server may compress its answer whatever the request asked for.
        curl_setopt($ch, CURLOPT_ENCODING, '');
        if (is_string($body_str)) {
            curl_setopt($ch, CURLOPT_POSTFIELDS, $body_str);
        } elseif ($body_str instanceof ProjectNameBodyReader) {
            $header_lines = self::curlUpload($ch, $body_str->read(...), $header_lines);
        }
        if (!empty($header_lines)) {
            curl_setopt($ch, CURLOPT_HTTPHEADER, $header_lines);
        }
        $drop = self::curlTrust($ch, $trust);

        $status = 0;
        $status_text = '';
        $resp_kv = [];
        $response_body = '';
        $take = null;
        $cut = false;
        // A callback that takes less than it is given ends the transfer.
        curl_setopt($ch, CURLOPT_HEADERFUNCTION,
            function ($_ch, $hdr) use ($most, &$status, &$status_text, &$resp_kv, &$take, &$cut) {
                $line = trim($hdr);
                if (preg_match('/^HTTP\/\S+\s+(\d+)\s*(.*)$/i', $line, $m)) {
                    $status = (int)$m[1];
                    $status_text = trim($m[2]);
                    $resp_kv = [];
                } elseif ('' !== $line) {
                    $parts = explode(':', $line, 2);
                    if (count($parts) === 2) {
                        $resp_kv[strtolower(trim($parts[0]))] = trim($parts[1]);
                    }
                } elseif (null !== $most && 200 <= $status && 204 !== $status) {
                    $take = $most($status, $resp_kv);
                    $cut = 0 === $take;
                }
                return $cut ? 0 : strlen($hdr);
            });
        curl_setopt($ch, CURLOPT_WRITEFUNCTION,
            function ($_ch, $chunk) use (&$response_body, &$take, &$cut) {
                $response_body .= $chunk;
                $cut = null !== $take && $take <= strlen($response_body);
                return $cut ? 0 : strlen($chunk);
            });

        // A server may answer an upload and close before it has read it whole.
        $ended = curl_exec($ch) || CURLE_SEND_ERROR === curl_errno($ch) && 200 <= $status;
        $err = curl_error($ch) ?: 'curl_exec failed';
        // The handle outlives the call, whose body and context these hold:
        // curl_reset lets go of none.
        foreach ([CURLOPT_READFUNCTION, CURLOPT_HEADERFUNCTION, CURLOPT_WRITEFUNCTION] as $callback) {
            curl_setopt($ch, $callback, null);
        }
        if (null !== $drop) {
            $drop();
        }
        if ($body_str instanceof ProjectNameBodyReader && null !== $body_str->failure) {
            throw $body_str->failure;
        }
        if (!$ended && !$cut) {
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

        $json_body = null;
        $unreadable = false;
        $text = $cut ? '' : ProjectNameMedia::jsonText($response_body);
        if (trim($text) !== '') {
            $decoded = json_decode($text, true);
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
                'json' => ProjectNameMedia::textJson($cut ? null : $response_body, $json_body),
                'body' => $response_body,
                'unreadable' => $unreadable,
            ],
            null,
        ];
    }

    // A file transfer, on a handle of its own: a download is answered as a
    // stream, its headers first and its body read as the caller takes it,
    // cURL's multi interface driven only when the reader needs another
    // chunk; an upload, a redirect or an error status is read whole, and
    // only that is decoded. The transfer's limits replace the deadline a
    // record request is held to: cURL's connect timeout covers the real
    // connect, and the stream's own clock runs the connect limit on until
    // the first byte moves, then idle between bytes.
    private static function curlStream(string $fullurl, string $method, array $header_lines,
        mixed $body, array $limits, bool $streamed, bool $leg, ?array $trust = null, mixed $signal = null): array
    {
        $ch = curl_init($fullurl);
        $stream = new ProjectNameResponseStream($ch, $limits, $signal);
        curl_setopt($ch, CURLOPT_FOLLOWLOCATION, false);
        curl_setopt($ch, CURLOPT_CONNECTTIMEOUT_MS, 0 < $limits['connect'] ? $limits['connect'] : 2147483647);
        curl_setopt($ch, CURLOPT_CUSTOMREQUEST, $method);
        curl_setopt($ch, CURLOPT_NOBODY, 'HEAD' === $method);
        if ('' === $body) {
            curl_setopt($ch, CURLOPT_POSTFIELDS, $body);
        } elseif (null !== $body) {
            // What is held in memory goes in pieces too, as the clock has to see it move.
            $at = 0;
            $read = $body instanceof ProjectNameBodyReader ? $body->read(...) :
                function (int $most) use ($body, &$at): string {
                    $piece = substr($body, $at, $most);
                    $at += strlen($piece);
                    return $piece;
                };
            // No wait on a 100-continue before the body moves.
            $header_lines = self::curlUpload($ch, $read, [...$header_lines, 'Expect:'], $stream->touch(...),
                is_string($body) ? strlen($body) : null);
        }
        if (!empty($header_lines)) {
            curl_setopt($ch, CURLOPT_HTTPHEADER, $header_lines);
        }
        curl_setopt($ch, CURLOPT_HEADERFUNCTION, [$stream, 'header']);
        curl_setopt($ch, CURLOPT_WRITEFUNCTION, [$stream, 'write']);
        $drop = self::curlTrust($ch, $trust);

        $err = $stream->start();
        if (null !== $drop) {
            $drop();
        }
        if ($body instanceof ProjectNameBodyReader && null !== $body->failure) {
            $stream->close();
            return [null, $body->failure];
        }
        if (null !== $err) {
            return [null, $err];
        }

        $status = $stream->status;
        // Nothing is read of a redirect to a file, whose text may have no end.
        if (!$streamed || $status < 200 || 299 < $status && !in_array($status, self::REDIRECT_STATUS, true)) {
            $encoding = $stream->headers['content-encoding'] ?? '';
            // An error answer to a file is read only as far as its preview, and so
            // is any that a link's URL gives, but for the file.
            if ($leg || ($streamed && 400 <= $status)) {
                [$whole] = self::bodyStart($stream->getIterator(), $encoding, ProjectNameTransfer::ERROR_BODY_MAX);
                $whole ??= '';
                $stream->close();
            } else {
                $whole = '';
                foreach ($stream as $chunk) {
                    $whole .= $chunk;
                }
                [$whole, $decode_err] = self::decodeBody($whole, $encoding);
                if (null !== $decode_err) {
                    return [null, $decode_err];
                }
            }
            $headers = $stream->headers;
            unset($headers['content-encoding']);
            $text = ProjectNameMedia::jsonText($whole);
            $decoded = '' === trim($text) ? null : json_decode($text, true);
            $unreadable = '' !== trim($text) && JSON_ERROR_NONE !== json_last_error();
            return [[
                'status' => $status,
                'statusText' => $stream->statusText,
                'headers' => $headers,
                'json' => ProjectNameMedia::textJson($whole, $decoded),
                'body' => $whole,
                'unreadable' => $unreadable && 200 <= $status && $status <= 299,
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

    /**
     * @param ProjectNameContext $ctx
     * @param string $fullurl
     * @param array<string, mixed> $fetchdef
     * @return array{0: mixed, 1: ?ProjectNameError}
     */
    public static function call(ProjectNameContext $ctx, string $fullurl, array $fetchdef): array
    {
        [$checked, $changed] = ProjectNameOrigin::bareChecked($ctx, $fullurl, $fetchdef);
        if (null === $checked) {
            return [null, $changed];
        }
        $fetchdef = $checked;
        $bare = ProjectNameOrigin::isBare($fetchdef);

        if ($ctx->client->mode !== 'live') {
            return [null, $ctx->make_error('fetch_mode_block',
                "Request blocked by mode: \"{$ctx->client->mode}\" (URL was: \"{$fullurl}\")")];
        }

        if (true === ProjectNameOption::featureOption($ctx, 'test', 'active')) {
            return [null, $ctx->make_error('fetch_test_block',
                "Request blocked as test feature is active (URL was: \"{$fullurl}\")")];
        }

        $sys_fetch = self::fetchOption($ctx);

        if (self::usesDefault($ctx)) {
            if (!$bare && null !== $ctx->spec) {
                $ctx->spec->headers = self::sentHeaders($ctx->spec->headers);
            }
            return self::defaultHttpFetch($fullurl, $fetchdef, $ctx);
        }
        // A supplied fetch holds its own clock: a php call cannot be
        // interrupted from outside it, so a transfer's limits bind only the
        // default transport here. A transfer, or a request carrying a file,
        // is held to the hop rule whatever fetch sends it.
        if (is_callable($sys_fetch)) {
            $supplied = function (string $url, array $def) use ($sys_fetch): array {
                $failure = ProjectNameTransfer::checkEmpty($def);
                return null === $failure ? $sys_fetch($url, $def) : [null, $failure];
            };
            $follows = null === ($fetchdef['redirect'] ?? null) || 'follow' === $fetchdef['redirect'];
            return $follows && self::governed($ctx, $fetchdef) ?
                self::followRedirects($ctx, $supplied, $fullurl, $fetchdef) : $supplied($fullurl, $fetchdef);
        }

        return [null, $ctx->make_error('fetch_invalid',
            ProjectNameOption::path('system.fetch') . ' is not a valid function')];
    }

    // The one way to send a request to another origin: bare, with the headers
    // given and nothing of the client's. A credential among them is the link's
    // own, sent as stated and masked for this call.
    /**
     * @param ProjectNameContext $ctx
     * @param string $fullurl
     * @param array<string, mixed> $spec
     * @return array{0: mixed, 1: mixed}
     */
    public static function bareRequest(ProjectNameContext $ctx, string $fullurl, array $spec = []): array
    {
        $headers = [];
        foreach ($spec['headers'] ?? [] as $name => $value) {
            $value = (string)$value;
            $headers[strtolower((string)$name)] = $value;
            if (self::isCredential($ctx, (string)$name, $value)) {
                self::stated($ctx, $value);
            }
        }
        $fetchdef = [
            'method' => strtoupper((string)($spec['method'] ?? 'GET')),
            'headers' => $headers,
            'credentials' => 'omit',
        ];
        foreach (['body', 'signal', 'transfer', 'reopen'] as $key) {
            if (null !== ($spec[$key] ?? null)) {
                $fetchdef[$key] = $spec[$key];
            }
        }
        $fetchdef = ProjectNameOrigin::markBare($fullurl, $fetchdef);
        $record = $fetchdef['bare'];
        $ctx->out['bare'] = [...($ctx->out['bare'] ?? []), $record];
        // What bareOf asks once this has returned: the last request to each URL.
        $ctx->out['bared'] = [...array_filter($ctx->out['bared'] ?? [], fn ($one) => $fullurl !== $one->url), $record];
        try {
            return ($ctx->utility->fetcher)($ctx, $fullurl, $fetchdef);
        } finally {
            $ctx->out['bare'] = array_values(array_filter($ctx->out['bare'] ?? [], fn ($one) => $record !== $one));
        }
    }

    // The whole value, and the token after a scheme word.
    private static function stated(ProjectNameContext $ctx, string $value): void
    {
        $add = $ctx->utility?->clean_add_call;
        if (!is_callable($add)) {
            return;
        }
        $add($ctx, $value);
        if (1 === preg_match('/^[A-Za-z][\w.+-]*\s+(\S+)$/', trim($value), $m)) {
            $add($ctx, $m[1]);
        }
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
        $fetch = ProjectNameOption::walk($options, ProjectNameOption::path('system.fetch'));
        return $fetch === \Voxgig\Struct\Struct::undef() ? null : $fetch;
    }

    private static function fetchOption(ProjectNameContext $ctx): mixed
    {
        $fetch = ProjectNameOption::option($ctx, ProjectNameOption::entry('system.fetch'));
        return $fetch === \Voxgig\Struct\Struct::undef() ? null : $fetch;
    }

    // An empty map or list for `system.fetch` names no fetcher either.
    /**
     * @param ProjectNameContext $ctx
     * @return bool
     */
    public static function usesDefault(ProjectNameContext $ctx): bool
    {
        $sys_fetch = self::fetchOption($ctx);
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
            if (null !== $v && strcasecmp((string)$k, 'user-agent') === 0) {
                return $headers;
            }
        }
        $headers['user-agent'] = self::DEFAULT_USER_AGENT;
        return $headers;
    }
}
