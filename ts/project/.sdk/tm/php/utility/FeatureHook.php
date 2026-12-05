<?php
declare(strict_types=1);

// ProjectName SDK utility: feature_hook

class ProjectNameFeatureHook
{
    /**
     * @param ProjectNameContext $ctx
     * @param string $name
     * @return void
     */
    public static function call(ProjectNameContext $ctx, string $name): void
    {
        if (!$ctx->client) {
            return;
        }
        $features = $ctx->client->features ?? null;
        if (!$features) {
            return;
        }
        foreach ($features as $f) {
            if (method_exists($f, $name)) {
                $f->$name($ctx);
            }
        }
    }
}
