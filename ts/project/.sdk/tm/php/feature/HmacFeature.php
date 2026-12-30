<?php
declare(strict_types=1);

// ProjectName SDK hmac feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/Media.php';
require_once __DIR__ . '/../utility/Binary.php';
require_once __DIR__ . '/../utility/Transfer.php';
require_once __DIR__ . '/../utility/Option.php';
require_once __DIR__ . '/../utility/Origin.php';

// Each attempt that reaches the base transport is signed afresh, with a new
// nonce and timestamp, so a retry is never a replay; a response that never
// reaches the transport is never signed.
class ProjectNameHmacFeature extends ProjectNameBaseFeature
{
    private mixed $client = null;
    private array $options = [];
    private ?array $format = null;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'hmac';
        $this->active = true;
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;

        if (!$this->active) {
            return;
        }

        if (!isset($this->client->_hmac)) {
            $this->client->_hmac = ['signed' => 0, 'refused' => 0];
        }

        $this->format = self::signingFormat($ctx);
        if (null === $this->format) {
            return;
        }

        // The signature's header is masked by its name, as a credential header is.
        $header = $this->format['header'];
        if ($ctx->cleancfg instanceof \stdClass && !($ctx->utility->clean_secret)($ctx, $header, '')) {
            $ctx->cleancfg->keys[] = str_replace(['-', '_'], '', strtolower($header));
        }

        $utility = $ctx->utility;
        $inner = $utility->fetcher;

        $utility->fetcher = function (ProjectNameContext $fctx, string $url, array $fetchdef) use ($inner): array {
            [$signed, $err] = $this->sign($fctx, $url, $fetchdef);
            if (null !== $err) {
                return [null, $err];
            }
            return $inner($fctx, $url, $signed);
        };

        // The base transport asks it to sign each redirect hop it follows itself.
        $this->client->_signer = fn (ProjectNameContext $sctx, string $url, array $fetchdef): array =>
            $this->sign($sctx, $url, $fetchdef);
    }

    private function sign(ProjectNameContext $ctx, string $url, array $fetchdef): array
    {
        if (null !== ProjectNameOrigin::bareOf($ctx, $url, $fetchdef)) {
            return [$fetchdef, null];
        }
        $fmt = $this->format;
        $testmode = true === ProjectNameOption::option($ctx, ProjectNameOption::derived('testmode'));
        $scheme = self::signingScheme($ctx);
        $idpath = self::slotPath($scheme, 'id');
        $secretpath = self::slotPath($scheme, 'secret');

        // Each read as the secrets feature resolved it, where it is on.
        $secret = ProjectNameOption::heldOption($ctx, ProjectNameOption::slotId($scheme, 'secret'));
        $ident = ProjectNameOption::heldOption($ctx, ProjectNameOption::slotId($scheme, 'id'));
        if (!self::filled($ident) || !self::filled($secret)) {
            if ($testmode) {
                return [$fetchdef, null];
            }
            return [null, $this->refuse($ctx, 'hmac_credential',
                'the hmac scheme signs with the ' . $idpath . ' and ' . $secretpath . ' options, and ' .
                (self::filled($ident) ? $secretpath : $idpath) . ' is not set')];
        }

        $key = self::keyBytes($secret, $fmt['decode']);
        if (null === $key) {
            return [null, $this->refuse($ctx, 'hmac_secret',
                'the ' . $secretpath . ' option is not ' . $fmt['decode'])];
        }

        $hashed = in_array('bodyhash', $fmt['sign'], true) || in_array('bodyhash', $fmt['value'], true);
        $body = $hashed ? self::bodyBytes($ctx, $fetchdef) : '';
        if (is_array($body)) {
            return [null, $this->refuse($ctx, 'hmac_body',
                'the hmac scheme hashes the body it signs, and a ' . $body[0] .
                ' body cannot be hashed without buffering it')];
        }

        if (in_array('contenttype', $fmt['sign'], true) || in_array('contenttype', $fmt['value'], true)) {
            $fetchdef = self::withBodyType($fetchdef);
        }

        $seam = $testmode ? [
            'now' => ProjectNameOption::option($ctx, ProjectNameOption::entry('system.now')),
            'nonce' => ProjectNameOption::option($ctx, ProjectNameOption::entry('system.nonce')),
        ] : [];
        // Without a base, as in a test, the URL is a path alone.
        $at = parse_url($url);
        $at = is_array($at) ? $at : [];
        $query = (string)($at['query'] ?? '');
        $nonce = $seam['nonce'] ?? null;
        if (!is_string($nonce)) {
            $nonce = self::encode(random_bytes($fmt['nonce']['bytes']), $fmt['nonce']['output']);
        }
        $now = $seam['now'] ?? null;
        $ms = is_int($now) || is_float($now) ? $now * 1000 : microtime(true) * 1000;
        $headers = is_array($fetchdef['headers'] ?? null) ? $fetchdef['headers'] : [];
        $values = [
            'method' => strtoupper((string)($fetchdef['method'] ?? 'GET')),
            'path' => ($at['path'] ?? '') . ('path+query' === $fmt['path'] && '' !== $query ? '?' . $query : ''),
            'query' => $query,
            'host' => ($at['host'] ?? '') . (isset($at['port']) ? ':' . $at['port'] : ''),
            'contenttype' => ProjectNameMedia::headerValue($headers, 'content-type'),
            'nonce' => $nonce,
            'timestamp' => self::stamp($ms, $fmt['time']),
            'bodyhash' => $hashed
                ? self::encode(self::digest($fmt['body']['digest'], $body), $fmt['body']['output']) : '',
            'id' => (string)$ident,
        ];
        $values['signature'] = self::encode(
            self::hmac($fmt['digest'], $key, self::fill($fmt['sign'], $values)), $fmt['output']);

        $this->client->_hmac['signed']++;
        $fetchdef['headers'] = self::withHeader($headers, $fmt['header'], self::fill($fmt['value'], $values));
        return [$fetchdef, null];
    }

    private function refuse(ProjectNameContext $ctx, string $code, string $why): ProjectNameError
    {
        $this->client->_hmac['refused']++;
        return $ctx->make_error($code, $why);
    }

    // The scheme of the client's set that signs, and its format; null where the
    // client authenticates some other way.
    private static function signingScheme(ProjectNameContext $ctx): ?array
    {
        $schemes = ProjectNameOption::authSet($ctx)['scheme'] ?? null;
        foreach (is_array($schemes) ? $schemes : [] as $scheme) {
            if (is_array($scheme) && 'hmac' === ($scheme['kind'] ?? null)) {
                return $scheme;
            }
        }
        return null;
    }

    private static function signingFormat(ProjectNameContext $ctx): ?array
    {
        $scheme = self::signingScheme($ctx);
        return is_array($scheme['hmac'] ?? null) ? $scheme['hmac'] : null;
    }

    // Where a caller sets the option a slot of the scheme reads.
    private static function slotPath(?array $scheme, string $slot): string
    {
        return ProjectNameOption::path(ProjectNameOption::slotId($scheme, $slot) ?? $slot);
    }

    private static function filled(mixed $value): bool
    {
        return is_string($value) && '' !== $value;
    }

    // The bytes the transport sends, or the kind of a body it would have to buffer.
    private static function bodyBytes(ProjectNameContext $ctx, array $fetchdef): string|array
    {
        $body = $fetchdef['body'] ?? null;
        if (ProjectNameTransfer::isStreamBody($body)
            || ProjectNameBinaryUtility::isStream($ctx->spec?->body ?? null)) {
            return ['stream'];
        }
        if ('multipart' === \Voxgig\Struct\Struct::getpath($ctx->point, 'body.kind')
            || 1 === preg_match('#^multipart/#i',
                ProjectNameMedia::headerValue($fetchdef['headers'] ?? null, 'content-type'))) {
            return ['multipart'];
        }
        if (null === $body) {
            return '';
        }
        return is_string($body) ? $body : ProjectNameBinaryUtility::toBytes($body);
    }

    private static function keyBytes(string $secret, string $decode): ?string
    {
        if ('hex' === $decode) {
            return 1 === preg_match('/^(?:[0-9a-fA-F]{2})+$/D', $secret) ? hex2bin($secret) : null;
        }
        if ('base64' === $decode) {
            $out = base64_decode($secret, true);
            return false === $out ? null : $out;
        }
        return $secret;
    }

    private static function fill(array $parts, array $values): string
    {
        $out = '';
        foreach ($parts as $i => $part) {
            $out .= 0 === $i % 2 ? $part : $values[$part];
        }
        return $out;
    }

    private static function encode(string $data, string $output): string
    {
        if ('hex' === $output) {
            return bin2hex($data);
        }
        if ('base64url' === $output) {
            return rtrim(strtr(base64_encode($data), '+/', '-_'), '=');
        }
        return base64_encode($data);
    }

    private static function stamp(int|float $ms, string $fmt): string
    {
        $ms = (int)floor($ms);
        if ('unixms' === $fmt) {
            return (string)$ms;
        }
        if ('iso' === $fmt) {
            return gmdate('Y-m-d\TH:i:s', intdiv($ms, 1000)) . sprintf('.%03dZ', $ms % 1000);
        }
        return (string)intdiv($ms, 1000);
    }

    private static function algorithm(string $name): string
    {
        return 'sha512' === $name ? 'sha512' : 'sha256';
    }

    private static function digest(string $name, string $data): string
    {
        return hash(self::algorithm($name), $data, true);
    }

    public static function hmac(string $name, string $key, string $data): string
    {
        return hash_hmac(self::algorithm($name), $data, $key, true);
    }

    // The type the transport's client gives a body sent without one: cURL for
    // any string, the http stream wrapper for a non-empty one.
    private static function withBodyType(array $fetchdef): array
    {
        $body = $fetchdef['body'] ?? null;
        $headers = is_array($fetchdef['headers'] ?? null) ? $fetchdef['headers'] : [];
        if (!is_string($body) || ('' === $body && !function_exists('curl_init'))
            || '' !== ProjectNameMedia::headerValue($headers, 'content-type')) {
            return $fetchdef;
        }
        $fetchdef['headers'] = self::withHeader($headers, 'content-type', 'application/x-www-form-urlencoded');
        return $fetchdef;
    }

    // A copy, so the signature never lands in the spec a later attempt starts from.
    private static function withHeader(array $headers, string $name, string $value): array
    {
        $out = [];
        foreach ($headers as $k => $v) {
            if (strtolower((string)$k) !== strtolower($name)) {
                $out[$k] = $v;
            }
        }
        $out[$name] = $value;
        return $out;
    }
}
