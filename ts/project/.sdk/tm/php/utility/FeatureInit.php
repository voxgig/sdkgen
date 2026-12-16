<?php
declare(strict_types=1);

// ProjectName SDK utility: feature_init

require_once __DIR__ . '/Option.php';

class ProjectNameFeatureInit
{
    /**
     * @param ProjectNameContext $ctx
     * @param ProjectNameBaseFeature $f
     * @return void
     */
    public static function call(ProjectNameContext $ctx, mixed $f): void
    {
        $fopts = ProjectNameOption::featureOptions($ctx, $f->get_name());
        if (($fopts['active'] ?? null) === true) {
            $f->init($ctx, $fopts);
        }
    }
}
