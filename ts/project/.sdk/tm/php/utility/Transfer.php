<?php
declare(strict_types=1);

// ProjectName SDK utility: transfer

require_once __DIR__ . '/../core/Error.php';
require_once __DIR__ . '/Binary.php';
require_once __DIR__ . '/Media.php';
require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/Plain.php';

class ProjectNameTransfer
{
    // A file transfer is bounded by connect and idle time, never by a
    // deadline on the whole exchange.
    public const CONNECT = 10000;
    public const IDLE = 30000;
    public const LOOPBACK = ['127.0.0.1', '[::1]', '::1', 'localhost'];
    public const IDEMPOTENT = ['GET', 'HEAD', 'OPTIONS', 'PUT', 'DELETE', 'TRACE'];
    // The largest whole number every target holds exactly.
    public const MAX_SAFE = 9007199254740991;
    // A numeric header past MAX_SAFE: no header value is negative.
    public const UNFIT = -1;
    // What an error answer to a file point is read to; the rest is let go.
    public const ERROR_BODY_MAX = 65536;
    // The shortest text in a URL's query that is taken for a secret by its length.
    private const SECRET_LENGTH = 16;
    private const STATED_LENGTH = 8;
    private const NUMBER = '/^\d+(\.\d+)?\z/';
    private const MEDIA_TYPE = '~^(application|audio|font|image|message|model|multipart|text|video)/~';

    // The transfer record a request carries: the fetch definition's mark,
    // else the call's own. A call by a link also sends the request that asks
    // for the link, which carries none: its record is the leg's, while one is on
    // its way.
    /**
     * @param ProjectNameContext|null $ctx
     * @param array<mixed>|null $fetchdef
     * @return mixed
     */
    public static function of(?ProjectNameContext $ctx, ?array $fetchdef = null): mixed
    {
        $own = self::callTransfer($ctx);
        return $fetchdef['transfer'] ??
            ('link' === ($own['via'] ?? null) && true !== ($own['leg'] ?? null) ? null : $own);
    }

    /**
     * @param ProjectNameContext|null $ctx
     * @return mixed
     */
    public static function callTransfer(?ProjectNameContext $ctx): mixed
    {
        return $ctx?->transfer ?? $ctx?->ctrl?->transfer ?? null;
    }

    /**
     * @param ProjectNameContext|null $ctx
     * @return array<mixed>
     */
    public static function binaryOptions(?ProjectNameContext $ctx): array
    {
        return ProjectNameOption::featureOptions($ctx, 'binary');
    }

    // A numeric option: a whole number within MAX_SAFE, at least `min`;
    // anything else, a string included, takes the default and never "no limit".
    /**
     * @param mixed $value
     * @param int $fallback
     * @param int $min
     * @return int
     */
    public static function numericOption(mixed $value, int $fallback, int $min = 0): int
    {
        $whole = is_int($value) || (is_float($value) && is_finite($value) && floor($value) === $value);
        return $whole && $min <= $value && $value <= self::MAX_SAFE ? (int)$value : $fallback;
    }

    // A numeric header, digits only: its value, null when absent or not all
    // digits, UNFIT past MAX_SAFE.
    /**
     * @param mixed $headers
     * @param string $name
     * @return int|null
     */
    public static function headerInteger(mixed $headers, string $name): ?int
    {
        $text = trim(ProjectNameMedia::headerValue($headers, $name));
        if (1 !== preg_match('/^\d+$/D', $text)) {
            return null;
        }
        $digits = ltrim($text, '0');
        return 16 < strlen($digits) || self::MAX_SAFE < (int)$digits ? self::UNFIT : (int)$digits;
    }

    // `bytes <first>-<last>/<total or *>`, digits only and within MAX_SAFE,
    // first <= last < total; null for anything else.
    /**
     * @param mixed $header
     * @return array<mixed>|null
     */
    public static function contentRange(mixed $header): ?array
    {
        if (1 !== preg_match('/^bytes (\d+)-(\d+)\/(\d+|\*)$/D', trim((string)$header), $m)) {
            return null;
        }
        $num = function (string $digits): ?int {
            $digits = ltrim($digits, '0');
            return 16 < strlen($digits) || self::MAX_SAFE < (int)$digits ? null : (int)$digits;
        };
        $first = $num($m[1]);
        $last = $num($m[2]);
        $total = '*' === $m[3] ? null : $num($m[3]);
        if (null === $first || null === $last || $last < $first || ('*' !== $m[3] && (null === $total || $total <= $last))) {
            return null;
        }
        return null === $total ? ['first' => $first, 'last' => $last] :
            ['first' => $first, 'last' => $last, 'total' => $total];
    }

    // A 206's range is the one asked for: `{ start, length }` from its start
    // to its end, or the file's end; `{ last }` the file's last bytes, all of
    // them.
    /**
     * @param array<mixed>|null $asked
     * @param array<mixed>|null $answered
     * @return bool
     */
    public static function rangeAnswered(?array $asked, ?array $answered): bool
    {
        if (null === $asked || null === $answered) {
            return false;
        }
        $total = $answered['total'] ?? null;
        if (isset($asked['last'])) {
            return null !== $total && $answered['last'] === $total - 1 &&
                $answered['first'] === max(0, $total - $asked['last']);
        }
        $end = $asked['start'] + $asked['length'] - 1;
        return $answered['first'] === $asked['start'] &&
            $answered['last'] === (null === $total ? $end : min($end, $total - 1));
    }

    // A failure while a body was read, as the SDK's own: one it already
    // coded stands; anything else is a truncated transfer, the cause kept
    // unseen.
    /**
     * @param ProjectNameContext $ctx
     * @param \Throwable $err
     * @param int $count
     * @param int|null $total
     * @return ProjectNameError
     */
    public static function bodyFailure(ProjectNameContext $ctx, \Throwable $err, int $count, ?int $total = null): ProjectNameError
    {
        if ($err instanceof ProjectNameError && (str_starts_with($err->sdk_code, 'binary_') ||
            'timeout' === $err->sdk_code || 'request_aborted' === $err->sdk_code)) {
            return $err;
        }
        $failed = $ctx->make_error('binary_truncated', "The transfer stopped after {$count}" .
            (null === $total ? '' : " of {$total}") . ' bytes.');
        $failed->cause = $err;
        return $failed;
    }

    /**
     * @param mixed $type
     * @return string
     */
    public static function essence(mixed $type): string
    {
        return strtolower(trim(explode(';', is_string($type) ? $type : '')[0]));
    }

    // The codings an answer lists, '' where it lists none but identity.
    /**
     * @param mixed $headers
     * @return string
     */
    public static function contentCoding(mixed $headers): string
    {
        $out = [];
        foreach (explode(',', ProjectNameMedia::headerValue($headers, 'content-encoding')) as $coding) {
            $coding = strtolower(trim($coding));
            if ('' !== $coding && 'identity' !== $coding) {
                $out[] = $coding;
            }
        }
        return implode(', ', $out);
    }

    // A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
    /**
     * @param mixed $point
     * @param string $answered
     * @return bool
     */
    public static function declaredType(mixed $point, string $answered): bool
    {
        $res = \Voxgig\Struct\Struct::getprop($point, 'response');
        $alts = \Voxgig\Struct\Struct::getprop($res, 'alternatives');
        $declared = [\Voxgig\Struct\Struct::getprop($res, 'media')];
        foreach (is_array($alts) ? $alts : [] as $alt) {
            $declared[] = \Voxgig\Struct\Struct::getprop($alt, 'media');
        }
        if ('' === $answered) {
            return false;
        }
        foreach ($declared as $media) {
            $media = self::essence($media);
            if ('' !== $media && ($media === $answered || '*/*' === $media ||
                (str_ends_with($media, '/*') && str_starts_with($answered, substr($media, 0, -1))))) {
                return true;
            }
        }
        return false;
    }

    // What a file answer must be before a byte of it is taken: uncoded where
    // `identity` holds, and of a type the operation, or its link, declares. A
    // link that takes any type takes a file whose server states none. Its
    // essence.
    /**
     * @param ProjectNameContext $ctx
     * @param mixed $headers
     * @param bool $identity
     * @param string|null $linked
     * @return string
     */
    public static function answeredFile(ProjectNameContext $ctx, mixed $headers, bool $identity,
        ?string $linked = null): string
    {
        $coding = self::contentCoding($headers);
        if ('' !== $coding && $identity) {
            throw $ctx->make_error('binary_type_unexpected', 'The server answered a file compressed ' .
                "(content-encoding {$coding}), which a file transfer never decodes.");
        }
        $type = self::essence(ProjectNameMedia::headerValue($headers, 'content-type'));
        $point = null === $linked ? $ctx->point : ['response' => ['media' => $linked]];
        if ('*/*' !== $linked && !self::declaredType($point, $type)) {
            throw $ctx->make_error('binary_type_unexpected', 'The server answered ' .
                ('' === $type ? 'no media type' : $type) . ' where the ' .
                (null === $linked ? 'operation' : 'link') . ' declares ' .
                self::essence(\Voxgig\Struct\Struct::getpath($point, 'response.media')) . '.');
        }
        return $type;
    }

    // A body's count against its declared length: past it as it arrives,
    // short of it at the end.
    /**
     * @param ProjectNameContext $ctx
     * @param int $count
     * @param int|null $length
     * @param bool $ended
     * @return ProjectNameError|null
     */
    public static function lengthFailure(ProjectNameContext $ctx, int $count, ?int $length, bool $ended): ?ProjectNameError
    {
        if (null === $length) {
            return null;
        }
        if ($length < $count) {
            return $ctx->make_error('binary_truncated', "The server sent more than the {$length} bytes it declared.");
        }
        if ($ended && $count !== $length) {
            return $ctx->make_error('binary_truncated', "The server sent {$count} of the {$length} bytes it declared.");
        }
        return null;
    }

    // Zero switches a limit off.
    /**
     * @param ProjectNameContext|null $ctx
     * @return array<mixed>
     */
    public static function limits(?ProjectNameContext $ctx): array
    {
        $opts = self::binaryOptions($ctx);
        return [
            'connect' => self::numericOption($opts['connect'] ?? null, self::CONNECT),
            'idle' => self::numericOption($opts['idle'] ?? null, self::IDLE),
        ];
    }

    /**
     * @param ProjectNameContext|null $ctx
     * @return array<mixed>
     */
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

    /**
     * @param mixed $transfer
     * @param array<mixed>|null $fetchdef
     * @return bool
     */
    public static function isUpload(mixed $transfer, ?array $fetchdef): bool
    {
        return 'write' === ($transfer['direction'] ?? null) || null !== ($fetchdef['body'] ?? null);
    }

    // The bytes a transfer moved, for a record of it; never the bytes themselves.
    /**
     * @param ProjectNameContext $ctx
     * @return array<mixed>|null
     */
    public static function moved(ProjectNameContext $ctx): ?array
    {
        $transfer = self::callTransfer($ctx);
        if (null === $transfer) {
            return null;
        }
        $moved = ['slot' => (string)($transfer['slot'] ?? ''), 'direction' => (string)($transfer['direction'] ?? '')] +
            ('link' === ($transfer['via'] ?? null) ? ['via' => 'link'] : []);
        // A stream handed to the caller is read after the record: it has no count.
        if (true === ($transfer['streamed'] ?? null)) {
            return $moved + ['streamed' => true];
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
        return $moved + ['bytes' => $bytes];
    }

    // What a capability URL holds that is a secret: the whole of it, its query,
    // and each value there that may be one.
    /**
     * @param ProjectNameContext|null $ctx
     * @param string $url
     * @return list<string>
     */
    public static function capabilityForms(?ProjectNameContext $ctx, string $url): array
    {
        $p = parse_url($url);
        if (!is_array($p)) {
            return [$url];
        }
        $at = ($p['host'] ?? '') . (isset($p['port']) ? ':' . $p['port'] : '') . ($p['path'] ?? '');
        $query = $p['query'] ?? '';
        if ('' === $query) {
            return [$url, $at];
        }
        $forms = [$url, $at . '?' . $query, $query];
        foreach (explode('&', $query) as $pair) {
            [$name, $value] = array_map('urldecode', explode('=', $pair, 2) + ['', '']);
            if (self::secretValue($ctx, $name, $value)) {
                $forms[] = $value;
            }
        }
        return $forms;
    }

    // A capability URL on another origin is a secret of this call from the
    // moment it is seen.
    /**
     * @param ProjectNameContext|null $ctx
     * @param string $url
     * @return void
     */
    public static function registerCapability(?ProjectNameContext $ctx, string $url): void
    {
        $add = $ctx?->utility?->clean_add_call;
        if (!is_callable($add)) {
            return;
        }
        foreach (self::capabilityForms($ctx, $url) as $form) {
            $add($ctx, $form);
        }
    }

    // What a link states as a header or a form field is a secret of its call
    // too, but for a media type, a short word, or a number whose name does not
    // say so.
    /**
     * @param ProjectNameContext|null $ctx
     * @param array<mixed>|null $stated
     * @return void
     */
    public static function registerStated(?ProjectNameContext $ctx, ?array $stated): void
    {
        $add = $ctx?->utility?->clean_add_call;
        foreach (is_callable($add) ? $stated ?? [] : [] as $name => $given) {
            $value = ProjectNamePlain::wireText($given);
            $held = array_filter(preg_split('/\s+/', $value, -1, PREG_SPLIT_NO_EMPTY), fn (string $part): bool =>
                self::secretValue($ctx, (string)$name, $part,
                    1 === preg_match(self::NUMBER, $part) ? null : self::STATED_LENGTH));
            foreach ([] === $held ? [] : [$value, ...$held] as $form) {
                $add($ctx, $form);
            }
        }
    }

    // By its name, or as text of `$length`, too long for a word. A signed URL
    // states plain values too, such as `host` and `3600`, which a mask would hide
    // wherever they occur.
    private static function secretValue(?ProjectNameContext $ctx, string $name, string $value,
        ?int $length = self::SECRET_LENGTH): bool
    {
        $secret = $ctx?->utility?->clean_secret;
        if (is_callable($secret) && true === $secret($ctx, $name, '')) {
            return true;
        }
        // False for a value that is no UTF-8, which is no word either.
        return null !== $length && 0 !== preg_match('~^\S{' . $length . ',}\z~u', $value) &&
            1 !== preg_match(self::MEDIA_TYPE, $value);
    }

    // A Location an answer gives on another origin than the request's names
    // a resource there, such as an upload session: a capability from the
    // moment the answer arrives.
    /**
     * @param ProjectNameContext|null $ctx
     * @param mixed $requested
     * @param mixed $response
     * @return void
     */
    public static function registerLocation(?ProjectNameContext $ctx, mixed $requested, mixed $response): void
    {
        $location = ProjectNameMedia::headerValue(is_array($response) ? ($response['headers'] ?? null) : null,
            'location');
        if ('' === $location || !is_string($requested) || !class_exists('ProjectNameFetcher', false)) {
            return;
        }
        $to = ProjectNameFetcher::resolveLocation($requested, $location);
        if (null !== $to && self::origin($to) !== self::origin($requested)) {
            self::registerCapability($ctx, $to);
        }
    }

    // An answer the SDK does not hand on, its body unread.
    /**
     * @param mixed $res
     * @return void
     */
    public static function cancelBody(mixed $res): void
    {
        $body = is_array($res) ? ($res['stream'] ?? $res['body'] ?? null) :
            ($res instanceof ProjectNameResponse ? ($res->stream ?? $res->body) : null);
        try {
            if (is_resource($body)) {
                @fclose($body);
            } elseif (is_object($body) && method_exists($body, 'close')) {
                $body->close();
            }
        } catch (\Throwable $_e) {
        }
    }

    /**
     * @param string $url
     * @return array<mixed>
     */
    public static function origin(string $url): array
    {
        $p = parse_url($url) ?: [];
        $scheme = strtolower($p['scheme'] ?? '');
        return [$scheme, strtolower($p['host'] ?? ''), $p['port'] ?? ('https' === $scheme ? 443 : 80)];
    }

    /**
     * @param string $url
     * @return bool
     */
    public static function isLoopback(string $url): bool
    {
        return in_array(strtolower(parse_url($url, PHP_URL_HOST) ?? ''), self::LOOPBACK, true);
    }

    private static function hostListed(?ProjectNameContext $ctx, string $url): bool
    {
        $hosts = self::hosts($ctx);
        [, $host, $port] = self::origin($url);
        return in_array($host, $hosts, true) || in_array($host . ':' . $port, $hosts, true);
    }

    // Why a file transfer may not go from one URL to another by its scheme.
    private static function schemeRefusal(?string $from, string $to): ?string
    {
        [$scheme] = self::origin($to);
        if (!in_array($scheme, ['http', 'https'], true)) {
            return 'it leaves http and https';
        }
        return 'http' === $scheme && null !== $from && 'https' === self::origin($from)[0] ?
            'it leaves https for http' : null;
    }

    // Why a file transfer may not reach a URL on another origin.
    private static function hostRefusal(?ProjectNameContext $ctx, ?string $from, string $to): ?string
    {
        $listed = self::hostListed($ctx, $to);
        if (0 < count(self::hosts($ctx)) && !$listed) {
            return "its host is not one the binary feature's hosts option names";
        }
        if ('http' === self::origin($to)[0] && !$listed &&
            !(null !== $from && self::isLoopback($from) && self::isLoopback($to))) {
            return 'another origin is reached only over https';
        }
        return null;
    }

    // Why a file transfer may not take a redirect hop, or null.
    public static function hopRefusal(?ProjectNameContext $ctx, mixed $transfer, ?array $fetchdef,
        string $from, string $to): ?string
    {
        $scheme = self::schemeRefusal($from, $to);
        if (null !== $scheme || self::origin($from) === self::origin($to)) {
            return $scheme;
        }
        return self::isUpload($transfer, $fetchdef) && !self::hostListed($ctx, $to) ?
            'an upload never follows a redirect to another origin' : self::hostRefusal($ctx, $from, $to);
    }

    // Why a file transfer may not go to the URL a link states, or null. `$from`
    // is the request that answered the link, where its URL can be read. An upload
    // may go to another origin: the API's own answer names it.
    public static function linkRefusal(?ProjectNameContext $ctx, ?string $from, string $to): ?string
    {
        $parts = parse_url($to);
        return self::schemeRefusal($from, $to) ??
            (isset($parts['user']) || isset($parts['pass']) ? 'it holds a user name or a password' : null) ??
            (null !== $from && self::origin($from) === self::origin($to) ? null :
                self::hostRefusal($ctx, $from, $to));
    }

    // Whether a token's match is the call's. The token that an error carries is
    // a cleaned copy, its match too.
    /**
     * @param ProjectNameContext $ctx
     * @param mixed $held
     * @param mixed $match
     * @return bool
     */
    public static function sameMatch(ProjectNameContext $ctx, mixed $held, mixed $match): bool
    {
        $sorted = function (mixed $value) use (&$sorted): mixed {
            if (!is_array($value)) {
                return $value;
            }
            if (!array_is_list($value)) {
                ksort($value, SORT_STRING);
            }
            return array_map($sorted, $value);
        };
        $text = fn (mixed $value): string => (string)json_encode($sorted($value ?? []), JSON_PARTIAL_OUTPUT_ON_ERROR);
        return in_array($text($held), [$text($match), $text(($ctx->utility->clean)($ctx, $match ?? []))], true);
    }

    /**
     * @param ProjectNameContext|null $ctx
     * @param int $status
     * @param string $why
     * @return ProjectNameError
     */
    public static function redirectRefused(?ProjectNameContext $ctx, int $status, string $why): ProjectNameError
    {
        $msg = "The file transfer was answered by a redirect ({$status}) that it does not follow: {$why}.";
        return null === $ctx ? new ProjectNameError('binary_redirect_refused', $msg) :
            $ctx->make_error('binary_redirect_refused', $msg);
    }

    // A method whose request may be sent again with the same effect, or one the
    // idempotency feature keyed.
    /**
     * @param ProjectNameContext|null $ctx
     * @param array<mixed> $fetchdef
     * @return bool
     */
    public static function idempotent(?ProjectNameContext $ctx, array $fetchdef): bool
    {
        if (in_array(strtoupper((string)($fetchdef['method'] ?? 'GET')), self::IDEMPOTENT, true)) {
            return true;
        }
        $header = ProjectNameOption::featureOption($ctx, 'idempotency', 'header');
        $name = strtolower(is_string($header) && '' !== $header ? $header : 'idempotency-key');
        foreach (array_keys($fetchdef['headers'] ?? []) as $key) {
            if (strtolower((string)$key) === $name) {
                return true;
            }
        }
        return false;
    }

    /**
     * @param mixed $body
     * @return bool
     */
    public static function isStreamBody(mixed $body): bool
    {
        return null !== $body && !is_string($body) && !is_array($body);
    }

    // The body for another attempt: a stream only from its reopen, never a
    // stream read twice and never one buffered to make it re-sendable.
    /**
     * @param array<mixed> $fetchdef
     * @return array<mixed>
     */
    public static function resendBody(array $fetchdef): array
    {
        $body = $fetchdef['body'] ?? null;
        if (!self::isStreamBody($body)) {
            return ['body' => $body, 'spent' => false];
        }
        $reopen = $fetchdef['reopen'] ?? null;
        return is_callable($reopen) ? ['body' => $reopen(), 'spent' => false] : ['spent' => true];
    }

    // A request that failed and cannot go again, with its failure as the cause.
    /**
     * @param ProjectNameContext $ctx
     * @param mixed $res
     * @param mixed $err
     * @param string $again
     * @return ProjectNameError
     */
    public static function bodySpent(
        ProjectNameContext $ctx, mixed $res, mixed $err, string $again
    ): ProjectNameError {
        $failed = null !== $err ? ($err instanceof \Throwable ? $err->getMessage() : (string)$err) :
            'status ' . (is_array($res) ? ($res['status'] ?? 'none') : 'none');
        $spent = $ctx->make_error('binary_source_spent', "The request failed ({$failed}) and is not " .
            "{$again}: its body is a stream, which cannot be sent again.");
        $spent->cause = $err ?? $res;
        return $spent;
    }

    // A request that states no bytes is whole with its headers, so what its
    // body gives is read before they go.
    /**
     * @param array<mixed> $fetchdef
     * @return \Throwable|null
     */
    public static function checkEmpty(array $fetchdef): ?\Throwable
    {
        $body = $fetchdef['body'] ?? null;
        if (!$body instanceof ProjectNameBodyReader ||
            '0' !== ProjectNameMedia::headerValue($fetchdef['headers'] ?? null, 'content-length')) {
            return null;
        }
        try {
            $body->read(0);
        } catch (\Throwable $err) {
            return $err;
        }
        return null;
    }

    public const BODY_FAULTS = ['cut', 'stall', 'corrupt'];

    // Faults inside a body, for netsim and the test feature's net block: each
    // kind applies to the next `times` answers (default 1) to a file transfer
    // that have a 2xx status and a body; any other answer passes untouched
    // and leaves the count as it was.
    /**
     * @param mixed $spec
     * @param callable $sleep
     * @return \Closure
     */
    public static function bodyFaults(mixed $spec, callable $sleep): \Closure
    {
        $spec = is_array($spec) ? $spec : null;
        $left = [];
        foreach (self::BODY_FAULTS as $kind) {
            $fault = $spec[$kind] ?? null;
            $left[$kind] = is_array($fault) ? self::numericOption($fault['times'] ?? null, 1) : 0;
        }

        return function (?ProjectNameContext $ctx, mixed $res, ?array $fetchdef = null) use ($spec, &$left, $sleep) {
            if (!is_array($res) || null === $spec || null === self::of($ctx, $fetchdef)) {
                return $res;
            }
            // The mock's answer with a record alone has an array as the body that nothing reads.
            $raw = $res['stream'] ?? (is_array($res['body'] ?? null) ? null : $res['body'] ?? null);
            $status = $res['status'] ?? null;
            if (!(is_string($raw) || is_resource($raw) || is_iterable($raw)) || !is_int($status) ||
                $status < 200 || 300 <= $status) {
                return $res;
            }
            $apply = [];
            foreach ($left as $kind => $n) {
                if (0 < $n) {
                    $left[$kind] = $n - 1;
                    $apply[$kind] = $spec[$kind];
                }
            }
            if ([] === $apply) {
                return $res;
            }
            $res['stream'] = self::faultyBody($ctx, $raw, $apply, $sleep);
            $res['body'] = null;
            return $res;
        };
    }

    private static function faultyBody(?ProjectNameContext $ctx, mixed $raw, array $apply, callable $sleep): object
    {
        $cut = isset($apply['cut']) ? self::numericOption($apply['cut']['after'] ?? null, 0) : null;
        $stall = isset($apply['stall']) ? self::numericOption($apply['stall']['after'] ?? null, 0) : null;
        $corrupt = isset($apply['corrupt']) ? self::numericOption($apply['corrupt']['at'] ?? null, 0) : null;
        $ms = isset($apply['stall']) ? self::numericOption($apply['stall']['ms'] ?? null, 0) : 0;
        $marks = array_values(array_filter([$cut, $stall], fn ($m) => null !== $m));
        $cutting = fn () => null === $ctx ? new ProjectNameError('netsim_cut', "Simulated connection cut after {$cut} bytes") :
            $ctx->make_error('netsim_cut', "Simulated connection cut after {$cut} bytes");

        $chunks = function () use ($raw): \Generator {
            if (is_string($raw)) {
                yield $raw;
            } elseif (is_resource($raw)) {
                while (!feof($raw)) {
                    $piece = fread($raw, 65536);
                    if (false === $piece || '' === $piece) {
                        break;
                    }
                    yield $piece;
                }
            } else {
                foreach ($raw as $chunk) {
                    yield ProjectNameBinaryUtility::toBytes($chunk);
                }
            }
        };

        // Each chunk split at the marks, so a cut or a stall falls on its byte.
        $faulted = function () use ($chunks, $marks, $cut, $stall, $corrupt, $ms, $cutting, $sleep): \Generator {
            $at = 0;
            $stalled = false;
            foreach ($chunks() as $whole) {
                $chunk = (string)$whole;
                while ('' !== $chunk) {
                    $len = strlen($chunk);
                    $inside = array_filter($marks, fn ($m) => $at < $m && $m < $at + $len);
                    $mark = [] === $inside ? null : min($inside);
                    $piece = null === $mark ? $chunk : substr($chunk, 0, $mark - $at);
                    $chunk = null === $mark ? '' : substr($chunk, $mark - $at);
                    if (null !== $corrupt && $at <= $corrupt && $corrupt < $at + strlen($piece)) {
                        $piece[$corrupt - $at] = chr(ord($piece[$corrupt - $at]) ^ 0xff);
                    }
                    if (null !== $cut && $cut <= $at) {
                        throw $cutting();
                    }
                    if (null !== $stall && !$stalled && $stall <= $at) {
                        $stalled = true;
                        $sleep($ms);
                    }
                    $at += strlen($piece);
                    yield $piece;
                }
            }
            if (null !== $cut && $cut <= $at) {
                throw $cutting();
            }
        };

        return new class($faulted, $raw) implements \IteratorAggregate {
            /**
             * @param \Closure $faulted
             * @param mixed $raw
             */
            public function __construct(private \Closure $faulted, private mixed $raw)
            {
            }

            /**
             * @return \Generator
             */
            public function getIterator(): \Generator
            {
                return ($this->faulted)();
            }

            /**
             * @return void
             */
            public function close(): void
            {
                if (is_resource($this->raw)) {
                    @fclose($this->raw);
                } elseif (is_object($this->raw) && method_exists($this->raw, 'close')) {
                    $this->raw->close();
                }
            }
        };
    }

    /**
     * @param string $kind
     * @param int $ms
     * @return ProjectNameError
     */
    public static function timeoutError(string $kind, int $ms): ProjectNameError
    {
        $err = new ProjectNameError('timeout', 'File transfer ' . ('connect' === $kind ?
            'did not start within its connect timeout' : 'moved no byte within its idle timeout') .
            " of {$ms}ms");
        $err->timeout = ['kind' => $kind, 'ms' => $ms];
        return $err;
    }
}
