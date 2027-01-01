<?php
declare(strict_types=1);

// ProjectName SDK utility: make_fetch_def

require_once __DIR__ . '/../core/Result.php';
require_once __DIR__ . '/Media.php';
require_once __DIR__ . '/Binary.php';
require_once __DIR__ . '/Param.php';
require_once __DIR__ . '/Plain.php';
require_once __DIR__ . '/PrepareHeaders.php';
require_once __DIR__ . '/Transfer.php';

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

        // A hook may have set these.
        $spec->params = ProjectNamePlain::plain($spec->params);
        $spec->query = ProjectNamePlain::queryForm($spec->query ?? [], $ctx->point);

        $refused = self::refusedText($ctx, $spec);
        if (null !== $refused) {
            return [null, $refused];
        }

        [$url, $err] = ($ctx->utility->make_url)($ctx);
        if ($err) {
            return [null, $err];
        }

        $spec->url = $url;
        self::dropUnusedType($ctx, $spec);

        $fetchdef = ['url' => $url, 'method' => $spec->method, 'headers' => $spec->headers];
        $transfer = ProjectNameTransfer::of($ctx);
        if (null !== $transfer) {
            $fetchdef['transfer'] = $transfer;
        }

        // The core read of a file asks for its bytes as stored.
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
            $body = ProjectNameMedia::requestBody($ctx->point, $spec->body);
            if ($body instanceof \InvalidArgumentException) {
                // The error holds a copy of the body, which one that holds itself would never end.
                $spec->body = ProjectNamePlain::bodyForm($spec->body);
                return [null, $ctx->make_error('request_body_encode', $body->getMessage())];
            }
            $fetchdef['body'] = $body;
        }

        return [$fetchdef, null];
    }

    // The refusal of a value that the URL or a header has no text for, by the
    // name its call gives it. A GraphQL operation's parameters travel in its body.
    private static function refusedText(ProjectNameContext $ctx, ProjectNameSpec $spec): ?ProjectNameError
    {
        $given = [];
        $params = 'graphql' === \Voxgig\Struct\Struct::getprop($ctx->point, 'kind') ? [] : $spec->params ?? [];
        foreach ($params as $name => $val) {
            $name = (string)$name;
            $given[] = [ProjectNameParam::givenName($ctx, $name, ProjectNameParam::alias($ctx->point, $name)), $val];
        }
        foreach ($spec->query as $wire => $val) {
            $wire = (string)$wire;
            $arg = ProjectNameParam::queryArg($ctx->point, $wire);
            $given[] = [ProjectNameParam::givenName($ctx, \Voxgig\Struct\Struct::getprop($arg, 'name') ?? $wire, $wire),
                $val, 'deepObject' === \Voxgig\Struct\Struct::getprop($arg, 'style')];
        }
        foreach (['header', 'cookie'] as $kind) {
            foreach (ProjectNamePrepareHeaders::carriedArgs($ctx, $kind) as [$name, , $val]) {
                $given[] = [$name, $val];
            }
        }
        foreach ([$ctx->ctrl->headers ?? null, $spec->headers] as $headers) {
            foreach (ProjectNamePlain::nameMap($headers) ?? [] as $name => $val) {
                $given[] = [$name, $val];
            }
        }

        foreach ($given as $entry) {
            $found = ProjectNamePlain::textless($entry[1], [$entry[0]], true, $entry[2] ?? false);
            if (null !== $found) {
                // The error holds a copy of the headers, which one that holds itself would never end.
                $spec->headers = ProjectNamePlain::plain($spec->headers);
                return $ctx->make_error('request_param_encode', 'the value of "' .
                    ProjectNamePlain::placeText($found[0]) . "\" has no text ({$found[1]})");
            }
        }
        return null;
    }

    // A server may refuse a content type without a body. None does for a GET or a
    // HEAD, which keep the client's, and a call that passes a type itself keeps it.
    private static function dropUnusedType(ProjectNameContext $ctx, ProjectNameSpec $spec): void
    {
        $bare = null === $spec->body && !in_array($spec->method, ['GET', 'HEAD'], true);
        $type = ProjectNamePrepareHeaders::placed('header', 'content-type');
        if ($bare && !in_array($type, ProjectNamePrepareHeaders::ownNames($ctx), true)) {
            ProjectNamePrepareHeaders::dropHeaders($spec->headers, ['content-type']);
        }
    }

    // A body streamed from its sources: sized where every part is, and opened
    // again for another attempt only where every source can be read again.
    /**
     * @param ProjectNameContext $ctx
     * @param ProjectNameBodyPlan $plan
     * @param array<string, mixed> $fetchdef
     * @return void
     */
    public static function planBody(ProjectNameContext $ctx, ProjectNameBodyPlan $plan, array &$fetchdef): void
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
