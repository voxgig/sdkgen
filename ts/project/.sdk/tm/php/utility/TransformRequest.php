<?php
declare(strict_types=1);

// ProjectName SDK utility: transform_request

require_once __DIR__ . '/../core/Helpers.php';
require_once __DIR__ . '/Param.php';
require_once __DIR__ . '/Plain.php';
require_once __DIR__ . '/TransformResponse.php';

class ProjectNameTransformRequest
{
    /**
     * @param ProjectNameContext $ctx
     * @return mixed
     */
    public static function call(ProjectNameContext $ctx): mixed
    {
        $spec = $ctx->spec;
        $point = $ctx->point;
        if ($spec) {
            $spec->step = 'reqform';
        }
        // A copy, which holds none of the caller's references: a step or a
        // hook may write into the body.
        $data = ProjectNamePlain::copied(self::omit($ctx->reqdata, self::routed_arg_names($ctx)));
        $transform = ProjectNameHelpers::to_map(\Voxgig\Struct\Struct::getprop($point, 'transform'));
        if (!$transform) {
            return self::strip_action($data);
        }
        $reqform = \Voxgig\Struct\Struct::getprop($transform, 'req');
        if (!$reqform) {
            return self::strip_action($data);
        }
        $path = ProjectNameTransformResponse::form_path($reqform);
        if (null !== $path) {
            return self::strip_action(\Voxgig\Struct\Struct::getpath(['reqdata' => $data], $path));
        }
        $fields = self::body_fields($reqform);
        $body = \Voxgig\Struct\Struct::transform(['reqdata' => self::canonical($data, $fields)], $reqform);
        return self::strip_action(self::pass_through($ctx, $data, $body, $fields));
    }

    // The [original, canonical] name pairs of a request transform that maps
    // each top-level body field to one request data field; null otherwise.
    private static function body_fields(mixed $reqform): ?array
    {
        if (!is_array($reqform) || 0 === count($reqform) || array_is_list($reqform)) {
            return null;
        }
        $fields = [];
        foreach ($reqform as $key => $val) {
            if (!is_string($val) || !preg_match('/^`reqdata\.([A-Za-z_][A-Za-z0-9_]*)`$/', $val, $m)) {
                return null;
            }
            $fields[] = [(string)$key, $m[1]];
        }
        return $fields;
    }

    // The request data with each field given only under its original name
    // copied to its canonical name, which the transform reads.
    private static function canonical(mixed $data, ?array $fields): mixed
    {
        if (null === $fields || !is_array($data)) {
            return $data;
        }
        foreach ($fields as [$orig, $canon]) {
            if ($orig !== $canon && null === ($data[$canon] ?? null) && null !== ($data[$orig] ?? null)) {
                $data[$canon] = $data[$orig];
            }
        }
        return $data;
    }

    // The request data read the way the transform reads it, holding each field
    // of a flat transform under its canonical name only.
    /**
     * @param array<string, mixed>|null $point
     * @param array<string, mixed> $data
     * @return array<string, mixed>
     */
    public static function canonical_request(mixed $point, array $data): array
    {
        $transform = ProjectNameHelpers::to_map(\Voxgig\Struct\Struct::getprop($point, 'transform'));
        $fields = $transform ? self::body_fields(\Voxgig\Struct\Struct::getprop($transform, 'req')) : null;
        if (null === $fields) {
            return $data;
        }
        $out = self::canonical($data, $fields);
        $canons = array_fill_keys(array_column($fields, 1), true);
        foreach ($fields as [$orig]) {
            if (!isset($canons[$orig])) {
                unset($out[$orig]);
            }
        }
        return $out;
    }

    // A field the point neither sends nor routes keeps the name the caller gave.
    private static function pass_through(ProjectNameContext $ctx, mixed $data, mixed $body, ?array $fields): mixed
    {
        $kind = $ctx->point ? \Voxgig\Struct\Struct::getpath($ctx->point, 'body.kind') : null;
        if (null === $fields || !is_array($data) || !is_array($body) ||
            ([] !== $body && array_is_list($body)) || 'form' === $kind || 'multipart' === $kind) {
            return $body;
        }
        $known = self::point_names($ctx->point);
        foreach ($fields as [$orig, $canon]) {
            $known[$orig] = true;
            $known[$canon] = true;
        }
        foreach ($data as $key => $val) {
            $key = (string)$key;
            if (!array_key_exists($key, $body) && !isset($known[$key]) && !str_starts_with($key, '$')) {
                $body[$key] = $val;
            }
        }
        return $body;
    }

    // Every name, in either spelling, of a point's arguments and its id alias.
    private static function point_names(mixed $point): array
    {
        $names = [];
        foreach (['params', 'header', 'cookie', 'query'] as $kind) {
            $defs = $point ? \Voxgig\Struct\Struct::getpath($point, 'args.' . $kind) : null;
            foreach (is_array($defs) ? $defs : [] as $ad) {
                foreach (['name', 'orig'] as $key) {
                    $val = \Voxgig\Struct\Struct::getprop($ad, $key);
                    if (is_string($val)) {
                        $names[$val] = true;
                    }
                }
            }
        }
        $alias = $point ? \Voxgig\Struct\Struct::getprop($point, 'alias') : null;
        foreach (is_array($alias) ? $alias : [] as $key => $val) {
            $names[(string)$key] = true;
            if (is_string($val)) {
                $names[$val] = true;
            }
        }
        return $names;
    }

    // `$action` selects the point (see MakePoint); it is never an API field,
    // so the body is a copy without it. Arrays are values, so the unset
    // never reaches the caller's copy.
    private static function strip_action(mixed $reqdata): mixed
    {
        return self::omit($reqdata, ['$action']);
    }

    // A header, cookie or query argument travels where PrepareHeaders or
    // PrepareQuery sends it, and a `path` one in the URL, so the body is built
    // from the request data without it, unless the point marks it as a field
    // the body keeps.
    private static function routed_arg_names(ProjectNameContext $ctx): array
    {
        $args = array_merge(...array_map(fn($kind) => ProjectNameParam::callArgs($ctx, $kind),
            ['header', 'cookie', 'query', 'path']));
        return array_values(array_filter(array_map(fn($arg) => $arg[0], $args),
            fn($name) => !self::field_arg($ctx, $name)));
    }

    private static function field_arg(ProjectNameContext $ctx, string $name): bool
    {
        foreach (['header', 'cookie', 'query'] as $kind) {
            $defs = $ctx->point ? \Voxgig\Struct\Struct::getpath($ctx->point, 'args.' . $kind) : null;
            foreach (is_array($defs) ? $defs : [] as $ad) {
                if ($name === \Voxgig\Struct\Struct::getprop($ad, 'name') &&
                    true === \Voxgig\Struct\Struct::getprop($ad, 'field')) {
                    return true;
                }
            }
        }
        return false;
    }

    private static function omit(mixed $reqdata, array $names): mixed
    {
        if (!is_array($reqdata)) {
            return $reqdata;
        }
        foreach ($names as $name) {
            unset($reqdata[$name]);
        }
        return $reqdata;
    }
}
