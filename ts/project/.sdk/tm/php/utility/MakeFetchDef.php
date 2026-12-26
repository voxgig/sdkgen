<?php
declare(strict_types=1);

// ProjectName SDK utility: make_fetch_def

require_once __DIR__ . '/../core/Result.php';
require_once __DIR__ . '/Media.php';
require_once __DIR__ . '/Binary.php';
require_once __DIR__ . '/PrepareHeaders.php';

class ProjectNameMakeFetchDef
{
    /**
     * @param ProjectNameContext $ctx
     * @return array{0: ?array<string, mixed>, 1: ?ProjectNameError}
     */
    public static function call(ProjectNameContext $ctx): array
    {
        $spec = $ctx->spec;
        if (!$spec) {
            return [null, $ctx->make_error('fetchdef_no_spec', 'Expected context spec property to be defined.')];
        }

        if (!$ctx->result) {
            $ctx->result = new ProjectNameResult([]);
        }
        $spec->step = 'prepare';

        [$url, $err] = ($ctx->utility->make_url)($ctx);
        if ($err) {
            return [null, $err];
        }

        $spec->url = $url;
        self::dropUnusedType($ctx, $spec);

        $fetchdef = ['url' => $url, 'method' => $spec->method, 'headers' => $spec->headers];
        if (null !== $ctx->transfer) {
            $fetchdef['transfer'] = $ctx->transfer;
        }

        // The core read of a file asks for its bytes as stored.
        $transfer = $ctx->transfer;
        if (null !== $transfer && 'read' === ($transfer['direction'] ?? null) &&
            !is_callable($transfer['receive'] ?? null)) {
            $headers = [];
            foreach ($spec->headers ?? [] as $name => $value) {
                if ('accept-encoding' !== strtolower((string)$name)) {
                    $headers[$name] = $value;
                }
            }
            $headers['accept-encoding'] = 'identity';
            $spec->headers = $headers;
            $fetchdef['headers'] = $headers;
        }
        if (null !== $ctx->ctrl->signal) {
            $fetchdef['signal'] = $ctx->ctrl->signal;
        }

        if ($spec->body instanceof ProjectNameBodyPlan) {
            if ($spec->body->spent()) {
                return [null, $ctx->make_error('binary_source_spent', 'A stream source is read once, and ' .
                    'this one has been: build a new one to send it again.')];
            }
            self::planBody($ctx, $spec->body, $fetchdef);
        } elseif ($spec->body !== null) {
            $fetchdef['body'] = ProjectNameMedia::requestBody($ctx->point, $spec->body);
        }

        return [$fetchdef, null];
    }

    // A server may refuse a content type without a body. A GET, where none does,
    // keeps the client's, and a call that passes a type itself keeps its own.
    private static function dropUnusedType(ProjectNameContext $ctx, ProjectNameSpec $spec): void
    {
        $bare = null === $spec->body && ('DELETE' === $spec->method ||
            'none' === \Voxgig\Struct\Struct::getpath($ctx->point, 'body.kind'));
        $type = ProjectNamePrepareHeaders::placed('header', 'content-type');
        if ($bare && !in_array($type, ProjectNamePrepareHeaders::ownNames($ctx), true)) {
            ProjectNamePrepareHeaders::dropHeaders($spec->headers, ['content-type']);
        }
    }

    // A body streamed from its sources: sized where every part is, and opened
    // again for another attempt only where every source can be read again.
    private static function planBody(ProjectNameContext $ctx, ProjectNameBodyPlan $plan, array &$fetchdef): void
    {
        $fetchdef['body'] = $plan->open($ctx);
        $headers = [];
        foreach ($fetchdef['headers'] ?? [] as $k => $v) {
            if ('content-length' !== strtolower((string)$k)) {
                $headers[$k] = $v;
            }
        }
        $size = $plan->size();
        if (null !== $size) {
            $headers['content-length'] = (string)$size;
        }
        $fetchdef['headers'] = $headers;
        if ($plan->replayable()) {
            $fetchdef['reopen'] = fn () => $plan->open($ctx);
        }
    }
}
