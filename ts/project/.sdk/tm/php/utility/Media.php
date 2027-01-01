<?php
declare(strict_types=1);

// ProjectName SDK utility: media

require_once __DIR__ . '/Plain.php';

// The media types a point declares: `response` (the model's `rs`) for the
// Accept header, and `body` (the model's `rb`) for the request body.
class ProjectNameMedia
{
    // The data key holding a raw request body. Like `$action`, it can never
    // be a declared argument name.
    public const RAW_BODY = '$body';

    // A body's text as the JSON parser takes it, without a byte-order mark at
    // its start.
    /**
     * @param string $text
     * @return string
     */
    public static function jsonText(string $text): string
    {
        return str_starts_with($text, "\u{FEFF}") ? substr($text, 3) : $text;
    }

    // The text that each json of the SDK's own transport was read from.
    private static ?\WeakMap $texts = null;

    // The json of an answer whose text its transport has read already.
    /**
     * @param string|null $text null where the value is not what the text gives
     * @param mixed $value
     * @return \Closure
     */
    public static function textJson(?string $text, mixed $value): \Closure
    {
        $json = static fn (): mixed => $value;
        self::$texts ??= new \WeakMap();
        self::$texts[$json] = $text;
        return $json;
    }

    // Whether to read a text would give what a json gives.
    /**
     * @param mixed $json
     * @param mixed $text
     * @return bool
     */
    public static function givesText(mixed $json, mixed $text): bool
    {
        return is_string($text) && $json instanceof \Closure && $text === (self::$texts[$json] ?? null);
    }

    /**
     * @param mixed $media
     * @return bool
     */
    public static function isJsonMedia(mixed $media): bool
    {
        $m = strtolower(trim(explode(';', is_string($media) ? $media : '')[0]));
        return 'application/json' === $m || 'text/json' === $m || str_ends_with($m, '+json');
    }

    // Text is no declared type, text/*, or a structured text format.
    /**
     * @param mixed $type
     * @return bool
     */
    public static function isTextMedia(mixed $type): bool
    {
        $media = strtolower(trim(explode(';', is_string($type) ? $type : '', 2)[0]));
        return '' === $media || str_starts_with($media, 'text/') ||
            1 === preg_match('/json|xml|html|javascript|ecmascript|yaml|urlencoded|graphql/', $media);
    }

    // A response whose body is bytes: by the model, or by the type it declares.
    /**
     * @param array<string, mixed>|null $point
     * @param mixed $type
     * @return bool
     */
    public static function isBinaryResponse(mixed $point, mixed $type): bool
    {
        $res = is_array($point) ? ($point['response'] ?? null) : null;
        return (is_array($res) && true === ($res['binary'] ?? null)) || !self::isTextMedia($type);
    }

    // Whether an answer has a body to read. A null one is no content; one left out
    // is read by the answer's json, unless its status or its length says none.
    /**
     * @param array<string, mixed> $res
     * @return bool
     */
    public static function hasBody(array $res): bool
    {
        if (array_key_exists('body', $res)) {
            return null !== $res['body'];
        }
        return !in_array($res['status'] ?? null, [204, 304], true)
            && '0' !== self::headerValue($res['headers'] ?? null, 'content-length');
    }

    // A header's value, from a map in any spelling.
    /**
     * @param mixed $headers
     * @param string $name
     * @return string
     */
    public static function headerValue(mixed $headers, string $name): string
    {
        if (!is_array($headers)) {
            return '';
        }
        foreach ($headers as $key => $val) {
            if (strtolower((string)$key) === $name) {
                return is_array($val) ? implode(', ', $val) : (string)$val;
            }
        }
        return '';
    }

    // A server's event stream: text, and no record. A 204 or a 304 has no body.
    /**
     * @param int $status
     * @param mixed $headers
     * @return bool
     */
    public static function isEventStream(int $status, mixed $headers): bool
    {
        return $status < 400 && 204 !== $status && 304 !== $status &&
            'text/event-stream' === strtolower(trim(explode(';', self::headerValue($headers, 'content-type'), 2)[0]));
    }

    // Every response type a point declares, in model order.
    /**
     * @param array<string, mixed>|null $point
     * @return list<string>
     */
    public static function declaredMedia(mixed $point): array
    {
        $res = \Voxgig\Struct\Struct::getprop($point, 'response');
        $media = \Voxgig\Struct\Struct::getprop($res, 'media');
        $types = is_string($media) && '' !== $media ? [$media] : [];
        $alts = \Voxgig\Struct\Struct::getprop($res, 'alternatives');
        foreach (is_array($alts) ? $alts : [] as $alt) {
            $m = \Voxgig\Struct\Struct::getprop($alt, 'media');
            if (is_string($m) && '' !== $m) {
                $types[] = $m;
            }
        }
        return $types;
    }

    // The declared type a call names with ctrl.accept, in its declared spelling.
    /**
     * @param array<string, mixed>|null $point
     * @param string $accept
     * @return ?string
     */
    public static function chosenMedia(mixed $point, string $accept): ?string
    {
        $want = strtolower(trim($accept));
        foreach (self::declaredMedia($point) as $media) {
            if ($want === strtolower($media)) {
                return $media;
            }
        }
        return null;
    }

    // The declared JSON type alone, else every declared type in the model's
    // order; null when no success response declares a body.
    /**
     * @param array<string, mixed>|null $point
     * @return ?string
     */
    public static function acceptOf(mixed $point): ?string
    {
        $res = \Voxgig\Struct\Struct::getprop($point, 'response');
        $media = \Voxgig\Struct\Struct::getprop($res, 'media');
        if (!is_string($media) || '' === $media) {
            return null;
        }
        if ('json' === \Voxgig\Struct\Struct::getprop($res, 'kind')) {
            return $media;
        }
        $types = [$media];
        $alts = \Voxgig\Struct\Struct::getprop($res, 'alternatives');
        foreach (is_array($alts) ? $alts : [] as $alt) {
            $m = \Voxgig\Struct\Struct::getprop($alt, 'media');
            if (is_string($m) && '' !== $m) {
                $types[] = $m;
            }
        }
        return implode(', ', $types);
    }

    /**
     * @param array<string, mixed>|null $point
     * @return bool
     */
    public static function isRawRequest(mixed $point): bool
    {
        return 'raw' === \Voxgig\Struct\Struct::getprop(\Voxgig\Struct\Struct::getprop($point, 'body'), 'kind');
    }

    /**
     * @param array<string, mixed>|null $point
     * @return bool
     */
    public static function isJsonRequest(mixed $point): bool
    {
        return 'json' === \Voxgig\Struct\Struct::getprop(\Voxgig\Struct\Struct::getprop($point, 'body'), 'kind');
    }

    // A stream or a body in pieces goes as given. On a point that declares no
    // JSON body so do text, an object that is text and has no JSON of its own among
    // it, and a body of a type JSON has no form for: the transport decides. Anything
    // else is JSON; an InvalidArgumentException says what cannot be.
    /**
     * @param array<string, mixed>|null $point
     * @param mixed $body
     * @return mixed
     */
    public static function requestBody(mixed $point, mixed $body): mixed
    {
        if (is_resource($body) || ProjectNamePlain::pieces($body)) {
            return $body;
        }
        if ('graphql' === \Voxgig\Struct\Struct::getprop($point, 'kind')) {
            $body = ProjectNameGraphql::objects($point, $body);
        }
        $form = is_array($body) ? $body : ProjectNamePlain::bodyForm($body);
        $text = is_string($form) &&
            (is_string($body) || ($body instanceof \Stringable && !$body instanceof \JsonSerializable));
        if (self::isJsonRequest($point) || !($text || ProjectNamePlain::unknownBody($form))) {
            return ProjectNamePlain::jsonBody($form);
        }
        return $text ? $form : $body;
    }

    private const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

    // RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else null.
    /**
     * @param string $value
     * @param float $now
     * @return float|null
     */
    public static function retryAfterMs(string $value, float $now): ?float
    {
        $s = trim($value, " \t");
        if (preg_match('/^[0-9]+$/D', $s)) {
            return (float)$s * 1000.0;
        }
        $re = '/^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) ([A-Z][a-z]{2}) ([0-9]{4}) '
            . '([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT$/D';
        if (!preg_match($re, $s, $m)) {
            return null;
        }
        $month = array_search($m[2], self::MONTHS, true);
        [$day, $year, $hour, $min, $sec] = [(int)$m[1], (int)$m[3], (int)$m[4], (int)$m[5], (int)$m[6]];
        if ($month === false || $day < 1 || $day > 31 || $hour > 23 || $min > 59 || $sec > 60) {
            return null;
        }
        $at = (float)gmmktime($hour, $min, $sec, $month + 1, $day, $year) * 1000.0;
        return max(0.0, $at - $now);
    }

    private static function hasHeader(array $headers, string $name): bool
    {
        foreach (array_keys($headers) as $key) {
            if (is_string($key) && strtolower($key) === $name) {
                return true;
            }
        }
        return false;
    }

    // A caller's accept wins. A declared request type replaces each JSON
    // content-type, the SDK default, and leaves any other the caller set.
    /**
     * @param array<string, mixed>|null $point
     * @param array<string, mixed> $headers
     * @return array<string, mixed>
     */
    public static function headers(mixed $point, array $headers): array
    {
        $accept = self::acceptOf($point);
        if (null !== $accept && !self::hasHeader($headers, 'accept')) {
            $headers['accept'] = $accept;
        }

        $body = \Voxgig\Struct\Struct::getprop($point, 'body');
        $kind = \Voxgig\Struct\Struct::getprop($body, 'kind');
        $media = \Voxgig\Struct\Struct::getprop($body, 'media');
        if (('raw' === $kind || 'json' === $kind) && is_string($media) && '' !== $media) {
            foreach (array_keys($headers) as $key) {
                if (is_string($key) && 'content-type' === strtolower($key) &&
                    self::isJsonMedia($headers[$key])) {
                    unset($headers[$key]);
                }
            }
            if (!self::hasHeader($headers, 'content-type')) {
                $headers['content-type'] = $media;
            }
        }

        return $headers;
    }
}
