<?php
declare(strict_types=1);

// ProjectName SDK utility: result_body

require_once __DIR__ . '/../schema.php';
require_once __DIR__ . '/Binary.php';
require_once __DIR__ . '/Media.php';
require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/Transfer.php';

class ProjectNameResultBody
{
    public const PREVIEW_LENGTH = 160;
    private const DEFAULT_MAX = 16777216;
    private const CHUNK = 65536;

    /**
     * @param ProjectNameContext $ctx
     * @return ?ProjectNameResult
     */
    public static function call(ProjectNameContext $ctx): ?ProjectNameResult
    {
        $response = $ctx->response;
        $result = $ctx->result;
        $raw = is_array($ctx->utility?->codec) ? ($ctx->utility->codec['raw'] ?? null) : null;
        if ($result && $response && is_callable($raw) &&
            'raw' === \Voxgig\Struct\Struct::getpath($ctx->point, 'response.kind') &&
            null === $result->err && null === $response->err && $result->status < 400) {
            $raw($ctx);
            return $result;
        }
        if ($result && $response && true === \Voxgig\Struct\Struct::getpath($ctx->point, 'response.binary') &&
            400 <= $result->status) {
            $text = self::boundedText($response, ProjectNameTransfer::ERROR_BODY_MAX);
            $parsed = '' === trim($text) ? null : json_decode(ProjectNameMedia::jsonText($text), true);
            $result->body = JSON_ERROR_NONE === json_last_error() ? $parsed : null;
            return $result;
        }
        if ($result && $response && null === $result->err && null !== ($response->stream ?? $response->body) &&
            self::isEventAnswer($ctx, $result->status, $response->headers)) {
            try {
                $result->err = self::readEvents($ctx, $response, $result);
            } catch (\Exception $e) {
                $result->err = self::readError($ctx, $result->status, $result->headers, $e);
            }
            return $result;
        }
        $sent = null !== $ctx->spec ? $ctx->spec->headers : null;
        $raised = null;
        if ($result && $response && $response->json_func && (null !== $response->body || $response->json_only)) {
            try {
                $result->body = ($response->json_func)();
            } catch (\Exception $e) {
                $raised = $e;
                $result->err = self::bodyError($ctx, $result->status, $result->headers, $sent, $result->err, $e);
            }
        } elseif ($result && $response && null !== $result->err) {
            ProjectNameTransfer::cancelBody($response);
        }
        if ($result && $response && is_string($response->body)) {
            $result->text = $response->body;
        }
        if ($result && $response && $response->unreadable && null === $raised) {
            $result->err = self::unreadable($ctx, $result->status, $result->headers,
                $response->body, $sent, $result->err);
        }
        return $result;
    }

    // An event stream where the model gives JSON. A list keeps its error: a
    // stream is no list of records.
    private static function isEventAnswer(ProjectNameContext $ctx, int $status, mixed $headers): bool
    {
        return 'list' !== $ctx->op?->name &&
            'raw' !== \Voxgig\Struct\Struct::getpath($ctx->point, 'response.kind') &&
            ProjectNameMedia::isEventStream($status, $headers);
    }

    // An event stream's text as the record. JSON sent under this type is read
    // as JSON. A stream is read once, so its text comes first. Answers the
    // refusal.
    private static function readEvents(ProjectNameContext $ctx, ProjectNameResponse $response,
        ProjectNameResult $result): ?ProjectNameError
    {
        if (null === $response->stream && $response->json_func) {
            try {
                $result->body = ($response->json_func)();
            } catch (\JsonException) {
                $result->body = null;
            }
        }
        if (null !== $result->body) {
            $result->text = is_string($response->body) ? $response->body : null;
            return null;
        }
        $text = self::readText($ctx, $response);
        if ($text instanceof ProjectNameError) {
            return $text;
        }
        $result->text = $text;
        $result->body = json_decode(ProjectNameMedia::jsonText($text), true) ?? [ProjectNameMedia::RAW_BODY => $text];
        return null;
    }

    // Whether the record is an event stream's text, which no response
    // transform reads.
    /**
     * @param ProjectNameContext $ctx
     * @return bool
     */
    public static function isEventRecord(ProjectNameContext $ctx): bool
    {
        $body = $ctx->result?->body;
        return is_array($body) && is_string($body[ProjectNameMedia::RAW_BODY] ?? null) && null !== $ctx->response &&
            self::isEventAnswer($ctx, $ctx->result->status, $ctx->response->headers);
    }

    // The whole body as text, within the bound; or the refusal.
    /**
     * @param ProjectNameContext $ctx
     * @param ?ProjectNameResponse $response
     * @return string|ProjectNameError
     */
    public static function readText(ProjectNameContext $ctx, ?ProjectNameResponse $response): string|ProjectNameError
    {
        try {
            $bytes = self::readBounded($ctx, $response, self::maxBuffer($ctx), 'response_too_large');
        } catch (\Exception $err) {
            $bytes = self::readError($ctx, $response->status, $response->headers, $err);
        }
        return $bytes instanceof ProjectNameError ? $bytes : self::bodyText($bytes);
    }

    /**
     * @param string $bytes
     * @return string
     */
    public static function bodyText(string $bytes): string
    {
        return function_exists('mb_scrub') ? mb_scrub($bytes, 'UTF-8') : $bytes;
    }

    /**
     * @param ProjectNameContext $ctx
     * @return int
     */
    public static function maxBuffer(ProjectNameContext $ctx): int
    {
        $spec = ProjectNameOption::walk(ProjectNameSchema::optspec(), ProjectNameOption::path('limit.buffer'));
        return ProjectNameTransfer::numericOption(
            ProjectNameOption::option($ctx, ProjectNameOption::entry('limit.buffer')),
            ProjectNameTransfer::numericOption($spec, self::DEFAULT_MAX));
    }

    // The most bytes a transport reads of an answer that is text: one past the
    // bound, by which it is refused, and none where it states a length past
    // it. Null for an answer that is read whole, as each to a raw request is.
    /**
     * @param ProjectNameContext $ctx
     * @param int $status
     * @param array<string, string> $headers
     * @return ?int
     */
    public static function textBound(ProjectNameContext $ctx, int $status, array $headers): ?int
    {
        $text = 'raw' === \Voxgig\Struct\Struct::getpath($ctx->point, 'response.kind') ?
            $status < 400 && true !== \Voxgig\Struct\Struct::getpath($ctx->point, 'response.binary') :
            !isset($ctx->out['direct']) && self::isEventAnswer($ctx, $status, $headers);
        if (!$text) {
            return null;
        }
        $stated = ProjectNameTransfer::headerInteger($headers, 'content-length');
        $max = self::maxBuffer($ctx);
        return ProjectNameTransfer::UNFIT === $stated || (null !== $stated && $max < $stated) ? 0 : $max + 1;
    }

    /**
     * @param mixed $body
     * @return void
     */
    public static function cancel(mixed $body): void
    {
        if (is_resource($body)) {
            @fclose($body);
        } elseif (is_object($body) && method_exists($body, 'close')) {
            $body->close();
        }
    }

    private static function tooLarge(ProjectNameContext $ctx, string $code, int $max, ?int $declared = null): ProjectNameError
    {
        return $ctx->make_error($code, 'response: body ' . (null === $declared ? 'is longer than' :
            "of {$declared} bytes exceeds") . ' ' . ProjectNameOption::path('limit.buffer') . " ({$max} bytes)");
    }

    // Each chunk of a body as it arrives: a string is one chunk, a stream is
    // read in pieces, and a list of strings is its items.
    private static function chunks(mixed $body): iterable
    {
        if (is_string($body)) {
            yield $body;
        } elseif (is_resource($body)) {
            while (!feof($body)) {
                $piece = fread($body, self::CHUNK);
                if (false === $piece || '' === $piece) {
                    break;
                }
                yield $piece;
            }
        } elseif (is_array($body) && array_is_list($body)) {
            foreach ($body as $chunk) {
                yield ProjectNameBinaryUtility::toBytes($chunk);
            }
        } elseif (is_iterable($body)) {
            foreach ($body as $chunk) {
                yield ProjectNameBinaryUtility::toBytes($chunk);
            }
        } else {
            yield ProjectNameBinaryUtility::toBytes($body);
        }
    }

    // The whole body, refused past the bound: by its declared length before
    // a byte is read, else by the count as it arrives. A file is held to its
    // declared length as well, and a failed read of it is the SDK's. Answers
    // bytes or the refusal.
    /**
     * @param ProjectNameContext $ctx
     * @param ?ProjectNameResponse $response
     * @param int $max
     * @param string $code
     * @param bool $file
     * @return string|ProjectNameError
     */
    public static function readBounded(ProjectNameContext $ctx, ?ProjectNameResponse $response, int $max,
        string $code, bool $file = false): string|ProjectNameError
    {
        $body = $response?->stream ?? $response?->body;
        $stated = ProjectNameTransfer::headerInteger($response?->headers, 'content-length');

        if (ProjectNameTransfer::UNFIT === $stated || (null !== $stated && $max < $stated)) {
            self::cancel($body);
            return self::tooLarge($ctx, $code, $max, ProjectNameTransfer::UNFIT === $stated ? null : $stated);
        }

        $out = '';
        if (null === $body && !$file) {
            return $out;
        }
        $chunks = null === $body ? [] : self::chunks($body);
        try {
            foreach ($chunks as $chunk) {
                if ($max < strlen($out) + strlen($chunk)) {
                    self::cancel($body);
                    return self::tooLarge($ctx, $code, $max);
                }
                $out .= $chunk;
                $over = $file ? ProjectNameTransfer::lengthFailure($ctx, strlen($out), $stated, false) : null;
                if (null !== $over) {
                    self::cancel($body);
                    return $over;
                }
            }
        } catch (\Throwable $err) {
            if (!$file) {
                throw $err;
            }
            self::cancel($body);
            return ProjectNameTransfer::bodyFailure($ctx, $err, strlen($out), $stated);
        }
        $short = $file ? ProjectNameTransfer::lengthFailure($ctx, strlen($out), $stated, true) : null;
        return $short ?? $out;
    }

    // A body's first `max` bytes as text; the rest is never read.
    /**
     * @param ProjectNameResponse $response
     * @param int $max
     * @return string
     */
    public static function boundedText(ProjectNameResponse $response, int $max): string
    {
        $source = $response->stream ?? $response->body;
        if (is_string($source)) {
            return substr($source, 0, $max);
        }
        $out = '';
        if (is_resource($source)) {
            $out = (string)fread($source, $max);
            @fclose($source);
        } elseif (is_iterable($source)) {
            try {
                foreach ($source as $chunk) {
                    $out .= ProjectNameBinaryUtility::toBytes($chunk);
                    if ($max <= strlen($out)) {
                        break;
                    }
                }
            } catch (\Throwable) {
                // What has arrived is enough: the status says the rest.
            }
            if (is_object($source) && method_exists($source, 'close')) {
                $source->close();
            }
        }
        return substr($out, 0, $max);
    }

    // What an answer that carries no file says of it: the start of a text body,
    // and none of any other.
    /**
     * @param ProjectNameContext $ctx
     * @param ProjectNameResponse $response
     * @return string
     */
    public static function answerDetail(ProjectNameContext $ctx, ProjectNameResponse $response): string
    {
        $type = ProjectNameMedia::headerValue($response->headers, 'content-type');
        $text = '';
        if (ProjectNameMedia::isBinaryResponse(null, $type)) {
            self::cancel($response->stream ?? $response->body);
        } else {
            $text = self::boundedText($response, ProjectNameTransfer::ERROR_BODY_MAX);
        }
        return "HTTP {$response->status}, content-type " . ('' === $type ? 'none' : $type) .
            ('' === trim($text) ? '' : ', body: ' . self::preview($ctx, $text));
    }

    // A body that is not JSON. An HTTP failure keeps its own error, with the
    // response described; otherwise the code tells a wrong content type from
    // malformed JSON.
    /**
     * @param ProjectNameContext $ctx
     * @param int $status
     * @param mixed $headers
     * @param mixed $text
     * @param mixed $sent
     * @param mixed $failed
     * @return mixed the error to raise
     */
    public static function unreadable(ProjectNameContext $ctx, int $status, mixed $headers,
        mixed $text, mixed $sent, mixed $failed): mixed
    {
        $type = ProjectNameMedia::headerValue($headers, 'content-type');
        $agent = (string)($ctx->utility->clean)($ctx, ProjectNameMedia::headerValue($sent, 'user-agent'));
        if ('' === $agent) {
            $agent = 'transport default';
        }
        $detail = "HTTP {$status}, content-type " . ('' === $type ? 'none' : $type) .
            ", user-agent {$agent}";
        // Only text is quoted: bytes are a file's, by the model or by their type.
        if (null !== $text && !ProjectNameMedia::isBinaryResponse($ctx->point, $type)) {
            $detail .= ', body: ' . self::preview($ctx, $text);
        }

        if (null !== $failed) {
            if (is_string($failed)) {
                return "{$failed} ({$detail})";
            }
            if ($failed instanceof ProjectNameError) {
                return $ctx->make_error($failed->sdk_code, "{$failed->msg} ({$detail})");
            }
            if ($failed instanceof \Throwable) {
                return new \RuntimeException("{$failed->getMessage()} ({$detail})", 0, $failed);
            }
            return $failed;
        }

        if ('' === $type || false !== stripos($type, 'json')) {
            return $ctx->make_error('response_json_invalid',
                "response: body is not valid JSON ({$detail})");
        }
        return $ctx->make_error('response_content_type',
            "response: expected JSON, got {$type} ({$detail})");
    }

    // What a transport's json raised, as a call reports it.
    /**
     * @param ProjectNameContext $ctx
     * @param int $status
     * @param mixed $headers
     * @param mixed $sent
     * @param mixed $failed
     * @param \Exception $err
     * @return mixed the error to raise
     */
    public static function bodyError(ProjectNameContext $ctx, int $status, mixed $headers,
        mixed $sent, mixed $failed, \Exception $err): mixed
    {
        return $err instanceof \JsonException
            ? self::unreadable($ctx, $status, $headers, null, $sent, $failed)
            : $failed ?? self::readError($ctx, $status, $headers, $err);
    }

    // A body that stopped before its end, named by the failure's kind alone:
    // its message can carry a value.
    private static function readError(ProjectNameContext $ctx, int $status, mixed $headers,
        \Exception $err): ProjectNameError
    {
        if ($err instanceof ProjectNameError) {
            return $err;
        }
        if (ProjectNameControl::cancelled($ctx->ctrl?->signal)) {
            return $ctx->make_error('request_aborted', "request: aborted by the caller's signal");
        }
        $type = ProjectNameMedia::headerValue($headers, 'content-type');
        $out = $ctx->make_error('response_body_read', 'response: body could not be read (' .
            get_class($err) . ") (HTTP {$status}, content-type " . ('' === $type ? 'none' : $type) . ')');
        $out->cause = $err;
        return $out;
    }

    // Cleaned whole: a secret the bound would split could leave its prefix.
    private static function preview(ProjectNameContext $ctx, mixed $text): string
    {
        $flat = trim((string)preg_replace('/\s+/', ' ', (string)$text));
        $flat = (string)($ctx->utility->clean)($ctx, $flat);
        $chars = preg_split('//u', $flat, -1, PREG_SPLIT_NO_EMPTY);
        if (false === $chars) {
            $chars = str_split($flat);
        }
        return count($chars) > self::PREVIEW_LENGTH
            ? implode('', array_slice($chars, 0, self::PREVIEW_LENGTH)) . '...' : $flat;
    }
}
