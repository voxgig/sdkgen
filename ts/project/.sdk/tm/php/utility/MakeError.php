<?php
declare(strict_types=1);

// ProjectName SDK utility: make_error

require_once __DIR__ . '/../core/Operation.php';
require_once __DIR__ . '/../core/Result.php';
require_once __DIR__ . '/../core/Error.php';

class ProjectNameMakeError
{
    /**
     * @param ?ProjectNameContext $ctx
     * @param mixed $err
     * @return ProjectNameError|mixed
     */
    public static function call(?ProjectNameContext $ctx, mixed $err): mixed
    {
        if ($ctx === null) {
            require_once __DIR__ . '/../core/Context.php';
            $ctx = new ProjectNameContext([], null);
        }
        $op = $ctx->op ?? new ProjectNameOperation([]);
        $opname = $op->name;
        if ($opname === '' || $opname === '_') {
            $opname = 'unknown operation';
        }

        $result = $ctx->result ?? new ProjectNameResult([]);
        $result->ok = false;

        if ($err === null) {
            $err = $result->err;
        }
        if ($err === null) {
            $err = $ctx->make_error('unknown', 'unknown error');
        }

        $errmsg = ($err instanceof ProjectNameError) ? $err->msg
            : (($err instanceof \Throwable) ? $err->getMessage() : (string)$err);
        $msg = "ProjectNameSDK: {$opname}: {$errmsg}";

        $result->err = null;
        $spec = $ctx->spec;

        $sdk_err = new ProjectNameError(
            ($err instanceof ProjectNameError) ? $err->sdk_code : '', $msg, $ctx);
        if ($err instanceof ProjectNameError && null !== $err->timeout) {
            $sdk_err->timeout = $err->timeout;
        }
        // The token travels to the error the caller sees.
        if ($err instanceof ProjectNameError && null !== $err->resume) {
            $sdk_err->resume = ($ctx->utility->clean)($ctx, $err->resume);
        }
        ($ctx->utility->clean)($ctx, $sdk_err);

        if ($ctx->ctrl->explain) {
            $ctx->ctrl->explain['err'] = ['message' => $sdk_err->msg];
            // A failure before done() leaves the record holding the live spec.
            ($ctx->utility->clean_explain)($ctx);
        }

        $sdk_err->result = ($ctx->utility->clean)($ctx, $result);
        $sdk_err->spec = ($ctx->utility->clean)($ctx, $spec);

        // Promote the HTTP status to the top level, so a consumer can branch
        // on `err->status` / `err->notFound()` rather than reaching into
        // `err->result`.
        $sdk_err->status = null === $result->status ? -1 : (int)$result->status;

        $ctx->ctrl->err = $sdk_err;

        // Fire PreUnexpected so features hooked on it close/record error paths
        // that never reach PreDone (e.g. a PrePoint short-circuit). Fires after
        // ctx.ctrl.err is set so hooks can read the error; features guard
        // against double-recording when PreDone already fired.
        if (isset($ctx->utility) && isset($ctx->utility->feature_hook)) {
            $ctx->unexpected_fired = true;
            ($ctx->utility->feature_hook)($ctx, "PreUnexpected");
        }

        if ($ctx->ctrl->throw_err === false) {
            return $result->resdata;
        }
        throw $sdk_err;
    }
}
