<?php
declare(strict_types=1);

// ProjectName SDK utility: done

class ProjectNameDone
{
    /**
     * @param ProjectNameContext $ctx
     * @return mixed the result data, or the error made from a failure
     */
    public static function call(ProjectNameContext $ctx): mixed
    {
        self::clean_explain($ctx);
        if ($ctx->result && $ctx->result->ok) {
            $resdata = $ctx->result->resdata;
            if (is_object($resdata)) {
                $resdata = (array)$resdata;
            }
            return $resdata;
        }
        return ($ctx->utility->make_error)($ctx, null);
    }

    // The record is an array the context owns (the caller's copy is its
    // own), so the cleaned copy is assigned back; err is pruned from it.
    /**
     * @param ProjectNameContext $ctx
     * @return void
     */
    public static function clean_explain(ProjectNameContext $ctx): void
    {
        if (!$ctx->ctrl->explain) {
            return;
        }
        $live = $ctx->ctrl->explain['fetchdef'] ?? null;
        $ctx->ctrl->explain = ($ctx->utility->clean)($ctx, $ctx->ctrl->explain);
        if (is_array($live) && is_array($ctx->ctrl->explain['fetchdef'] ?? null)
            && ProjectNameClean::active($ctx)) {
            $ctx->ctrl->explain['fetchdef'] = self::sent_fetchdef($ctx->ctrl->explain['fetchdef'], $live);
        }
        if (is_array($ctx->ctrl->explain['result'] ?? null)) {
            unset($ctx->ctrl->explain['result']['err']);
        }
    }

    // The body is serialised here, where clean cannot mask a field by its
    // name, so only its size is kept; explain.spec.body holds the payload. A
    // record cleaned before has no body left, and keeps the size it was given.
    private static function sent_fetchdef(array $cleaned, array $live): array
    {
        $fetchdef = [];
        foreach (['url', 'method', 'headers'] as $key) {
            if (array_key_exists($key, $cleaned)) {
                $fetchdef[$key] = $cleaned[$key];
            }
        }
        $body = $live['body'] ?? null;
        if (is_string($body)) {
            $fetchdef['bodySize'] = strlen($body);
        } elseif (isset($live['bodySize'])) {
            $fetchdef['bodySize'] = $live['bodySize'];
        }
        return $fetchdef;
    }
}
