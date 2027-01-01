<?php
declare(strict_types=1);

// ProjectName SDK utility: make_request

require_once __DIR__ . '/../core/Response.php';
require_once __DIR__ . '/../core/Result.php';
require_once __DIR__ . '/Binary.php';
require_once __DIR__ . '/Fetcher.php';

class ProjectNameMakeRequest
{
    /**
     * @param ProjectNameContext $ctx
     * @return array{0: mixed, 1: ?ProjectNameError}
     */
    public static function call(ProjectNameContext $ctx): array
    {
        // A PreRequest hook refuses the operation by placing its error here.
        if (($ctx->out['request'] ?? null) instanceof ProjectNameError) {
            return [null, $ctx->out['request']];
        }
        if (isset($ctx->out['request'])) {
            return [$ctx->out['request'], null];
        }

        $spec = $ctx->spec;
        $utility = $ctx->utility;
        $response = new ProjectNameResponse([]);
        $result = new ProjectNameResult([]);
        $ctx->result = $result;

        if (!$spec) {
            return [null, $ctx->make_error('request_no_spec', 'Expected context spec property to be defined.')];
        }

        [$fetchdef, $err] = ($utility->make_fetch_def)($ctx);
        if ($err) {
            $response->err = $err;
            $ctx->response = $response;
            $spec->step = 'postrequest';
            return [$response, null];
        }

        if ($ctx->ctrl->explain) {
            // The transfer record can come to hold the bytes it read: never shown.
            $shown = $fetchdef;
            unset($shown['transfer'], $shown['reopen']);
            $ctx->ctrl->explain['fetchdef'] = $shown;
        }

        // What the transport is handed, for the hooks after this step.
        $ctx->out['fetchdef'] = $fetchdef;

        $spec->step = 'prerequest';
        $url = $fetchdef['url'] ?? '';
        $signal = $ctx->ctrl->signal;
        if (ProjectNameControl::cancelled($signal)) {
            [$fetched, $fetch_err] = [null, true];
        } else {
            $ask = fn (): array => ($utility->fetcher)($ctx, $url, $fetchdef);
            $ready = $ctx->ctrl->transfer['ready'] ?? null;
            [$fetched, $fetch_err] = is_callable($ready) ? $ready($ctx, $fetchdef['method'], $ask) : $ask();
        }

        // The transport runs to its end: a request whose signal cancelled
        // meanwhile is cancelled, whatever the transport returned for it.
        if (ProjectNameControl::cancelled($signal)) {
            ProjectNameTransfer::cancelBody($fetched);
            $response->err = $ctx->make_error('request_aborted', 'request aborted');
        } elseif ($fetch_err) {
            ProjectNameTransfer::cancelBody($fetched);
            $response->err = $fetch_err;
        } elseif ($fetched === null) {
            $response = new ProjectNameResponse(['err' => $ctx->make_error('request_no_response', 'response: undefined')]);
        } elseif (is_array($fetched)) {
            ProjectNameTransfer::registerLocation($ctx, $url, $fetched);
            $response = new ProjectNameResponse($fetched);
            $ctx->out['answerUrl'] = ($fetched['url'] ?? '') ?: $url;
        } else {
            $response->err = $ctx->make_error('request_invalid_response', 'response: invalid type');
        }

        // A source that failed while the transport read it says why; the
        // transport's own report names only itself.
        $failure = $spec->body instanceof ProjectNameBodyPlan ? $spec->body->failure : null;
        if ($spec->body instanceof ProjectNameBodyPlan) {
            $spec->body->release();
        }
        if (null !== $failure && null !== $response->err) {
            $response->err = $failure;
        }

        $spec->step = 'postrequest';
        $ctx->response = $response;
        return [$response, null];
    }
}
