<?php
declare(strict_types=1);

// ProjectName SDK utility: prepare_query

require_once __DIR__ . '/Param.php';

class ProjectNamePrepareQuery
{
    /**
     * @param ProjectNameContext $ctx
     * @return array<string, mixed>
     */
    public static function call(ProjectNameContext $ctx): array
    {
        $point = $ctx->point;
        $reqmatch = $ctx->reqmatch ?? [];
        $params = [];
        if ($point) {
            $p = \Voxgig\Struct\Struct::getprop($point, 'params');
            if (is_array($p)) {
                $params = $p;
            }
            // A path parameter travels in the path. The generated config lists
            // them as args.params, which prepareParams reads; params is the
            // older list of names.
            $pl = \Voxgig\Struct\Struct::getpath($point, 'args.params');
            if (is_array($pl)) {
                foreach ($pl as $pd) {
                    $name = \Voxgig\Struct\Struct::getprop($pd, 'name');
                    if (is_string($name)) {
                        $params[] = $name;
                    }
                }
            }
            // A header or cookie parameter travels in the headers, which
            // prepareHeaders fills, and a field the point's body declares
            // travels in the body, which prepareBody fills, unless a query
            // parameter shares its name: then both are sent.
            $ql = \Voxgig\Struct\Struct::getpath($point, 'args.query');
            $declared = is_array($ql)
                ? array_map(fn($qd) => \Voxgig\Struct\Struct::getprop($qd, 'name'), $ql) : [];
            foreach ([\Voxgig\Struct\Struct::getpath($point, 'args.header'),
                \Voxgig\Struct\Struct::getpath($point, 'args.cookie')] as $hl) {
                if (is_array($hl)) {
                    foreach ($hl as $hd) {
                        $name = \Voxgig\Struct\Struct::getprop($hd, 'name');
                        if (is_string($name) && !in_array($name, $declared, true)) {
                            $params[] = $name;
                        }
                    }
                }
            }
            $fields = \Voxgig\Struct\Struct::getprop($point, 'fields');
            foreach (is_array($fields) ? $fields : [] as $name) {
                if (is_string($name) && !in_array($name, $declared, true)) {
                    $params[] = $name;
                }
            }
        }
        // A query parameter travels under the name the definition gives it,
        // its orig, which the model may have renamed for the caller.
        $wire = [];
        if ($point) {
            $ql = \Voxgig\Struct\Struct::getpath($point, 'args.query');
            if (is_array($ql)) {
                foreach ($ql as $qd) {
                    $name = \Voxgig\Struct\Struct::getprop($qd, 'name');
                    $orig = \Voxgig\Struct\Struct::getprop($qd, 'orig');
                    if (is_string($name) && is_string($orig) && '' !== $orig) {
                        $wire[$name] = $orig;
                    }
                }
            }
        }
        $out = [];
        $items = \Voxgig\Struct\Struct::items($reqmatch);
        if ($items) {
            foreach ($items as $item) {
                $key = $item[0];
                $val = $item[1];
                if ($val !== null && is_string($key) && '$action' !== $key && !in_array($key, $params, true)) {
                    $out[$wire[$key] ?? $key] = $val;
                }
            }
        }
        // A create or update passes its query arguments in its data, and the
        // client's params option gives one the call does not.
        foreach (ProjectNameParam::callArgs($ctx, 'query') as [$name, $orig, $val]) {
            if (in_array($name, $params, true)) {
                continue;
            }
            if (null === $val && null === ($out[$orig] ?? null)) {
                $val = ProjectNameParam::paramDefault($ctx, $name, $orig);
            }
            if (null !== $val) {
                $out[$orig] = $val;
            }
        }
        return $out;
    }
}
