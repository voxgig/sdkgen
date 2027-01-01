<?php
declare(strict_types=1);

// ProjectName SDK utility: prepare_body

require_once __DIR__ . '/Media.php';
require_once __DIR__ . '/Binary.php';
require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/Plain.php';

class ProjectNamePrepareBody
{
    // A refusal is answered as the body; make_spec raises it.
    /**
     * @param ProjectNameContext $ctx
     * @return mixed
     */
    public static function call(ProjectNameContext $ctx): mixed
    {
        $kind = \Voxgig\Struct\Struct::getpath($ctx->point, 'body.kind');
        $body = null;
        if ($ctx->op->input === 'data') {
            $refused = ProjectNameBinaryUtility::liftSources($ctx);
            if (null !== $refused) {
                return $refused;
            }
            if (ProjectNameMedia::isRawRequest($ctx->point)) {
                return self::rawSource($ctx);
            }
            $body = ($ctx->utility->transform_request)($ctx);
            if ('form' === $kind || 'multipart' === $kind) {
                return self::encode($ctx, $kind,
                    \Voxgig\Struct\Struct::undef() === $body ? null : ProjectNamePlain::bodyForm($body));
            }
            // A reference that resolves to nothing transforms to struct's
            // no-value sentinel, and an empty array is no body either: php
            // cannot tell an empty map from an empty list. The shared corpus
            // pins the missing-reference case to null.
            if (\Voxgig\Struct\Struct::undef() === $body || (is_array($body) && 0 === count($body))) {
                $body = null;
            }
        } else {
            $fields = \Voxgig\Struct\Struct::getprop($ctx->point, 'fields');
            if (is_array($fields) && 0 < count($fields)) {
                $body = self::matchBody($ctx, $fields);
            }
        }
        return 'none' === $kind ? self::undeclaredBody($body) : $body;
    }

    // The definition declares no body, so one goes out only where the call
    // gives more than the operation's arguments.
    private static function undeclaredBody(mixed $body): mixed
    {
        return \Voxgig\Struct\Struct::isempty($body) ? null : $body;
    }

    // A source is sent as its bytes.
    private static function rawSource(ProjectNameContext $ctx): mixed
    {
        $raw = ($ctx->sources ?? [])[ProjectNameMedia::RAW_BODY] ?? null;
        if ($raw instanceof ProjectNameBinarySource) {
            return $raw->data;
        }
        if (ProjectNameBinaryUtility::isSource($raw)) {
            return new ProjectNameBodyPlan([$raw], $raw->type);
        }
        if (is_resource($raw) || $raw instanceof \Traversable) {
            return self::streamBytes($ctx, $raw, $ctx->ctrl->signal);
        }
        return $raw;
    }

    private const MAX_BUFFER = 16777216;

    // A caller's bare stream can be read once; read into memory, within
    // maxBuffer, so that a retry sends the same bytes. A source's stream is never
    // buffered. A signal is looked at between two reads.
    /**
     * @param ProjectNameContext $ctx
     * @param mixed $raw
     * @param mixed $signal
     * @return string|ProjectNameError
     */
    public static function streamBytes(ProjectNameContext $ctx, mixed $raw,
        mixed $signal = null): string|ProjectNameError
    {
        $val = ProjectNameOption::option($ctx, ProjectNameOption::entry('limit.buffer'));
        $max = is_numeric($val) && 0 <= (float)$val ? (int)floor((float)$val) : self::MAX_BUFFER;
        $out = '';
        $over = false;
        $stopped = false;
        if (is_resource($raw)) {
            while (!$over && !($stopped = ProjectNameControl::cancelled($signal)) && !feof($raw)) {
                $piece = fread($raw, 65536);
                if (false === $piece || '' === $piece) {
                    break;
                }
                $out .= $piece;
                $over = $max < strlen($out);
            }
            if ($over || $stopped) {
                @fclose($raw);
            }
        } else {
            foreach ($raw as $chunk) {
                $out .= ProjectNameBinaryUtility::toBytes($chunk);
                $over = $max < strlen($out);
                $stopped = ProjectNameControl::cancelled($signal);
                if ($over || $stopped) {
                    break;
                }
            }
        }
        if ($stopped) {
            return $ctx->make_error('request_aborted', 'request aborted');
        }
        if ($over) {
            return $ctx->make_error('binary_too_large', 'A stream given as the body is read into memory ' .
                'before it is sent, and this one is longer than ' . ProjectNameOption::path('limit.buffer') .
                " ({$max} bytes): send it as " .
                '$client->binary()->stream(...), which the binary feature streams.');
        }
        return $out;
    }

    // The encoded body, with its content type replacing any the headers
    // carry: a multipart boundary is the encoder's alone to choose.
    private static function encode(ProjectNameContext $ctx, string $kind, mixed $data): mixed
    {
        $codec = is_array($ctx->utility->codec) ? $ctx->utility->codec : [];
        $encode = $codec[$kind] ?? null;
        if (!is_callable($encode)) {
            return $ctx->make_error('body_codec_missing', "This SDK was generated without a {$kind} encoder.");
        }

        $deep = ProjectNameBinaryUtility::deepNames($ctx->point);
        $fields = ProjectNamePlain::formData($data, $deep);
        $files = is_array($fields) ? ProjectNamePlain::formData($ctx->sources, $deep, true) : $fields;
        if (!is_array($files)) {
            return $ctx->make_error('request_body_encode', $files->getMessage());
        }

        $encoded = $encode($ctx, $fields, $files);
        if ($encoded instanceof ProjectNameError) {
            return $encoded;
        }

        if (null !== $ctx->spec) {
            foreach (array_keys($ctx->spec->headers) as $key) {
                if ('content-type' === strtolower((string)$key)) {
                    unset($ctx->spec->headers[$key]);
                }
            }
            $ctx->spec->headers['content-type'] = $encoded['type'];
        }
        return $encoded['body'];
    }

    // A list, load or remove routed to a method with a body sends the match
    // fields that body declares, never a path parameter, and never a header,
    // cookie or query argument the body does not also declare as a field.
    // With none given it is still a JSON object, which an empty array is not.
    private static function matchBody(ProjectNameContext $ctx, array $fields): array|\stdClass
    {
        $point = $ctx->point;
        $params = \Voxgig\Struct\Struct::getprop($point, 'params');
        $routed = is_array($params) ? $params : [];
        foreach (['params', 'header', 'cookie', 'query'] as $kind) {
            $defs = \Voxgig\Struct\Struct::getpath($point, 'args.' . $kind);
            foreach (is_array($defs) ? $defs : [] as $ad) {
                if ('params' === $kind || true !== \Voxgig\Struct\Struct::getprop($ad, 'field')) {
                    $routed[] = \Voxgig\Struct\Struct::getprop($ad, 'name');
                }
            }
        }
        $body = [];
        foreach ($fields as $name) {
            $val = \Voxgig\Struct\Struct::getprop($ctx->reqmatch ?? [], $name);
            if (null !== $val && '$action' !== $name && !in_array($name, $routed, true)) {
                $body[$name] = $val;
            }
        }
        return 0 === count($body) ? new \stdClass() : $body;
    }
}
