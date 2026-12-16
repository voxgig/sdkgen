<?php
declare(strict_types=1);

// ProjectName SDK utility: raw codec

require_once __DIR__ . '/../../schema.php';
require_once __DIR__ . '/../Binary.php';
require_once __DIR__ . '/../Media.php';
require_once __DIR__ . '/../Transfer.php';
require_once __DIR__ . '/../Option.php';

class ProjectNameRawCodec
{
    public const DEFAULT_MAX = 16777216;
    private const CHUNK = 65536;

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

    private static function cancel(mixed $body): void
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

    // A raw success body: text into the record under `$body`, and as the
    // result's text; bytes only into a binary handle's read, never into the
    // record. A refusal is the result's error.
    /**
     * @param ProjectNameContext $ctx
     * @return void
     */
    public static function read(ProjectNameContext $ctx): void
    {
        $response = $ctx->response;
        $result = $ctx->result;
        $max = self::maxBuffer($ctx);

        if (true === \Voxgig\Struct\Struct::getpath($ctx->point, 'response.binary')) {
            $result->body = null;
            $transfer = $ctx->ctrl->transfer;
            $receive = null === $transfer ? null : ($transfer['receive'] ?? null);
            if (is_callable($receive)) {
                try {
                    $receive($ctx, $response);
                } catch (ProjectNameError $err) {
                    $result->err = $err;
                }
            } elseif (null !== $transfer && 'read' === ($transfer['direction'] ?? null)) {
                $body = $response?->stream ?? $response?->body;
                // A file is a 200's body; any other answer is its status's error.
                if (200 !== $response?->status) {
                    self::cancel($body);
                    $result->err = $ctx->make_error('request_status', 'request: ' . $response?->status . ': ' .
                        ($response?->status_text ?? ''));
                    return;
                }
                try {
                    ProjectNameTransfer::answeredFile($ctx, $response->headers, true);
                } catch (ProjectNameError $err) {
                    self::cancel($body);
                    $result->err = $err;
                    return;
                }
                $bytes = self::readBounded($ctx, $response, $max, 'binary_too_large', true);
                if ($bytes instanceof ProjectNameError) {
                    $result->err = $bytes;
                    return;
                }
                $ctx->ctrl->transfer['bytes'] = $bytes;
            } else {
                self::cancel($response?->stream ?? $response?->body);
            }
            return;
        }

        $bytes = self::readBounded($ctx, $response, $max, 'response_too_large');
        if ($bytes instanceof ProjectNameError) {
            $result->err = $bytes;
            return;
        }
        $text = function_exists('mb_scrub') ? mb_scrub($bytes, 'UTF-8') : $bytes;
        $result->body = [ProjectNameMedia::RAW_BODY => $text];
        $result->text = $text;
    }
}
