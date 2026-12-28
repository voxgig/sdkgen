<?php
declare(strict_types=1);

// ProjectName SDK utility: raw codec

require_once __DIR__ . '/../Media.php';
require_once __DIR__ . '/../ResultBody.php';
require_once __DIR__ . '/../Transfer.php';

class ProjectNameRawCodec
{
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
                    ProjectNameResultBody::cancel($body);
                    $result->err = $ctx->make_error('request_status', 'request: ' . $response?->status . ': ' .
                        ($response?->status_text ?? ''));
                    return;
                }
                try {
                    ProjectNameTransfer::answeredFile($ctx, $response->headers, true);
                } catch (ProjectNameError $err) {
                    ProjectNameResultBody::cancel($body);
                    $result->err = $err;
                    return;
                }
                $bytes = ProjectNameResultBody::readBounded($ctx, $response,
                    ProjectNameResultBody::maxBuffer($ctx), 'binary_too_large', true);
                if ($bytes instanceof ProjectNameError) {
                    $result->err = $bytes;
                    return;
                }
                $ctx->ctrl->transfer['bytes'] = $bytes;
            } else {
                ProjectNameResultBody::cancel($response?->stream ?? $response?->body);
            }
            return;
        }

        $text = ProjectNameResultBody::readText($ctx, $response);
        if ($text instanceof ProjectNameError) {
            $result->err = $text;
            return;
        }
        $result->body = [ProjectNameMedia::RAW_BODY => $text];
        $result->text = $text;
    }
}
