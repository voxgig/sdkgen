<?php
declare(strict_types=1);

// ProjectName SDK utility: prepare_path

class ProjectNamePreparePath
{
    /**
     * @param ProjectNameContext $ctx
     * @return string
     */
    public static function call(ProjectNameContext $ctx): string
    {
        $point = $ctx->point;
        $parts = [];
        if ($point) {
            $p = \Voxgig\Struct\Struct::getprop($point, 'parts');
            if (is_array($p)) {
                $parts = $p;
            }
        }
        return \Voxgig\Struct\Struct::join($parts, '/', true);
    }
}
