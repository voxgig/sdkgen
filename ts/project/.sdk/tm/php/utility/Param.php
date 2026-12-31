<?php
declare(strict_types=1);

// ProjectName SDK utility: param

require_once __DIR__ . '/../core/Helpers.php';
require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/Plain.php';

/**
 * @phpstan-type ParamDef array{name: string, orig: string, type: string, kind: string, reqd: bool, example?: mixed}
 */
class ProjectNameParam
{
    /**
     * @param ParamDef $paramdef one entry of the point's args.params
     * @return mixed
     */
    public static function call(ProjectNameContext $ctx, array $paramdef): mixed
    {
        $key = $paramdef['name'];

        $akey = self::alias($ctx->point, $key);
        if ($ctx->spec && $akey !== '' &&
            self::absent(\Voxgig\Struct\Struct::getprop($ctx->reqmatch, $key)) &&
            self::absent(\Voxgig\Struct\Struct::getprop($ctx->match, $key))) {
            $ctx->spec->alias_map[$akey] = $key;
        }

        return self::value($ctx, $ctx->point, $key);
    }

    // The name a point gives a parameter in the call, if it renames it.
    public static function alias(mixed $point, string $key): string
    {
        if ($point) {
            $alias_map = ProjectNameHelpers::to_map(\Voxgig\Struct\Struct::getprop($point, 'alias'));
            if ($alias_map) {
                $ak = \Voxgig\Struct\Struct::getprop($alias_map, $key);
                if (is_string($ak)) {
                    return $ak;
                }
            }
        }
        return '';
    }

    private static function absent(mixed $val): bool
    {
        return $val === null || $val === '__UNDEFINED__';
    }

    // The value the call or its entity gives a point's parameter, under its
    // name or the point's alias for it, else the client's default for a
    // declared one.
    /**
     * @param ProjectNameContext $ctx
     * @param array<string, mixed>|null $point
     * @param string $key
     * @return mixed
     */
    public static function value(ProjectNameContext $ctx, mixed $point, string $key): mixed
    {
        $akey = self::alias($point, $key);

        $val = \Voxgig\Struct\Struct::getprop($ctx->reqmatch, $key);
        if (self::absent($val)) {
            $val = \Voxgig\Struct\Struct::getprop($ctx->match, $key);
        }

        if (self::absent($val) && $akey !== '') {
            $val = \Voxgig\Struct\Struct::getprop($ctx->reqmatch, $akey);
        }

        if (self::absent($val)) {
            $val = \Voxgig\Struct\Struct::getprop($ctx->reqdata, $key);
        }
        if (self::absent($val)) {
            $val = \Voxgig\Struct\Struct::getprop($ctx->data, $key);
        }

        if (self::absent($val) && $akey !== '') {
            $val = \Voxgig\Struct\Struct::getprop($ctx->reqdata, $akey);
            if (self::absent($val)) {
                $val = \Voxgig\Struct\Struct::getprop($ctx->data, $akey);
            }
        }

        if (self::absent($val) && $point) {
            $pl = \Voxgig\Struct\Struct::getpath($point, 'args.params');
            foreach (is_array($pl) ? $pl : [] as $pd) {
                if ($key === \Voxgig\Struct\Struct::getprop($pd, 'name')) {
                    $orig = \Voxgig\Struct\Struct::getprop($pd, 'orig');
                    $val = self::paramDefault($ctx, $key, is_string($orig) ? $orig : null);
                    break;
                }
            }
        }

        return self::absent($val) ? null : ProjectNamePlain::plain($val);
    }

    // The name a call gives an argument: the model's, unless only the other is given.
    /**
     * @param ProjectNameContext $ctx
     * @param string $name
     * @param string $other
     * @return string
     */
    public static function givenName(ProjectNameContext $ctx, string $name, string $other): string
    {
        $gives = static fn (string $key): bool => [] !== array_filter(
            [$ctx->reqmatch, $ctx->reqdata, $ctx->match, $ctx->data],
            static fn (mixed $bag): bool => !self::absent(\Voxgig\Struct\Struct::getprop($bag, $key)));
        return '' === $other || $gives($name) || !$gives($other) ? $name : $other;
    }

    // The client's params option for a parameter, under the model's name for
    // it, else the API's.
    /**
     * @param ProjectNameContext $ctx
     * @param string $name
     * @param ?string $orig
     * @return mixed
     */
    public static function paramDefault(ProjectNameContext $ctx, string $name, ?string $orig = null): mixed
    {
        $params = ProjectNameOption::option($ctx, ProjectNameOption::entry('params'));

        $val = \Voxgig\Struct\Struct::getprop($params, $name);

        if (self::absent($val) && null !== $orig && '' !== $orig) {
            $val = \Voxgig\Struct\Struct::getprop($params, $orig);
        }

        return self::absent($val) ? null : $val;
    }

    private static ?\WeakMap $modelNames = null;

    // The model's names for each name the API gives a path parameter, sorted,
    // from every point the config declares. Derived once per client.
    private static function modelNames(ProjectNameContext $ctx): array
    {
        $client = $ctx->client;
        if (is_object($client)) {
            self::$modelNames ??= new \WeakMap();
            if (isset(self::$modelNames[$client])) {
                return self::$modelNames[$client];
            }
        }

        $found = [];
        $entities = \Voxgig\Struct\Struct::getprop($ctx->config, 'entity');
        foreach (is_array($entities) ? $entities : [] as $entity) {
            $ops = \Voxgig\Struct\Struct::getprop($entity, 'op');
            foreach (is_array($ops) ? $ops : [] as $op) {
                $points = \Voxgig\Struct\Struct::getprop($op, 'points');
                foreach (is_array($points) ? $points : [] as $point) {
                    $pl = \Voxgig\Struct\Struct::getpath($point, 'args.params');
                    foreach (is_array($pl) ? $pl : [] as $pd) {
                        $name = \Voxgig\Struct\Struct::getprop($pd, 'name');
                        $orig = \Voxgig\Struct\Struct::getprop($pd, 'orig');
                        if (is_string($name) && '' !== $name && is_string($orig) && '' !== $orig) {
                            $found[$orig][$name] = true;
                        }
                    }
                }
            }
        }

        $names = [];
        foreach ($found as $orig => $named) {
            $list = array_map('strval', array_keys($named));
            sort($list, SORT_STRING);
            $names[$orig] = $list;
        }

        if (is_object($client)) {
            self::$modelNames[$client] = $names;
        }
        return $names;
    }

    // The client's params option for a placeholder of a direct call's path,
    // which has no point to name its parameter: under the first model name the
    // API's name stands for, in sorted order, that the option holds, else the
    // API's.
    private static function directDefault(ProjectNameContext $ctx, string $name): mixed
    {
        foreach (self::modelNames($ctx)[$name] ?? [] as $model) {
            $val = self::paramDefault($ctx, $model);
            if (null !== $val) {
                return $val;
            }
        }
        return self::paramDefault($ctx, $name);
    }

    // A direct call's path parameters: the call's own, and the client's params
    // option for each other placeholder its path names.
    /**
     * @param ProjectNameContext $ctx
     * @param string $path
     * @param ?array<string, mixed> $params
     * @return array<string, mixed>
     */
    public static function directParams(ProjectNameContext $ctx, string $path, ?array $params): array
    {
        $out = $params ?? [];

        preg_match_all('/\{([^{}\/]+)\}/', $path, $found);
        foreach ($found[1] as $name) {
            if (self::absent($out[$name] ?? null)) {
                $val = self::directDefault($ctx, $name);
                if (null !== $val) {
                    $out[$name] = $val;
                }
            }
        }

        return $out;
    }

    // The arguments a point declares in one location, query or header, each
    // with the name it travels under, the value this call passes in its match
    // or else its data, and whether the entity's match holds that. It gives one
    // only to a call through a binary handle, which takes none of its own; no
    // stored data gives one.
    /**
     * @param ProjectNameContext $ctx
     * @param string $kind
     * @return list<array{0: string, 1: string, 2: mixed, 3: bool}>
     */
    public static function callArgs(ProjectNameContext $ctx, string $kind): array
    {
        $out = [];
        foreach (self::declaredArgs($ctx->point, $kind) as $ad) {
            $name = \Voxgig\Struct\Struct::getprop($ad, 'name');
            if (!is_string($name) || '' === $name) {
                continue;
            }
            $wire = \Voxgig\Struct\Struct::getprop($ad, 'orig');
            if (!is_string($wire) || '' === $wire) {
                $wire = $name;
            }
            $val = \Voxgig\Struct\Struct::getprop($ctx->reqmatch ?? [], $name);
            if (null === $val) {
                $val = \Voxgig\Struct\Struct::getprop($ctx->reqdata ?? [], $name);
            }
            $val = ProjectNamePlain::plain($val);
            $held = null === $val ? self::heldArg($ctx, $ctx->point, $ad) : null;
            $out[] = [$name, $wire, $val ?? $held, null !== $held];
        }
        return $out;
    }

    /** @return array<mixed> */
    public static function declaredArgs(mixed $point, string $kind): array
    {
        $defs = $point ? \Voxgig\Struct\Struct::getpath($point, 'args.' . $kind) : null;
        return is_array($defs) ? $defs : [];
    }

    // The query parameter of a name: the one sent under it, else the one the model calls so.
    public static function queryArg(mixed $point, string $name): mixed
    {
        foreach (['orig', 'name'] as $field) {
            foreach (self::declaredArgs($point, 'query') as $arg) {
                if ($name === \Voxgig\Struct\Struct::getprop($arg, $field)) {
                    return $arg;
                }
            }
        }
        return null;
    }

    // Whether a binary handle, or an upload session, makes the call.
    public static function throughHandle(ProjectNameContext $ctx): bool
    {
        return null !== ($ctx->ctrl->transfer ?? null);
    }

    // Whether a handle's read sends the entity's match as its data: any but a load.
    public static function sendsMatch(ProjectNameContext $ctx): bool
    {
        return 'read' === ($ctx->ctrl->transfer['direction'] ?? null) && 'load' !== $ctx->op->name;
    }

    // What the entity's match holds for an argument of a call through a handle,
    // by its name or the name it is sent by, unless that is another argument's
    // name.
    private static function heldArg(ProjectNameContext $ctx, mixed $point, mixed $arg): mixed
    {
        if (!self::throughHandle($ctx)) {
            return null;
        }
        $orig = \Voxgig\Struct\Struct::getprop($arg, 'orig');
        $val = \Voxgig\Struct\Struct::getprop($ctx->match, \Voxgig\Struct\Struct::getprop($arg, 'name'));
        if (null !== $val || !is_string($orig)) {
            return ProjectNamePlain::plain($val);
        }
        foreach (['params', 'query', 'header', 'cookie'] as $kind) {
            foreach (self::declaredArgs($point, $kind) as $one) {
                if ($orig === \Voxgig\Struct\Struct::getprop($one, 'name')) {
                    return null;
                }
            }
        }
        return ProjectNamePlain::plain(\Voxgig\Struct\Struct::getprop($ctx->match, $orig));
    }

    // That or, for a query argument, what the client's params option gives.
    public static function handleArg(ProjectNameContext $ctx, mixed $point, string $kind, mixed $arg): mixed
    {
        $held = self::heldArg($ctx, $point, $arg);
        if (null !== $held || 'query' !== $kind || !self::throughHandle($ctx)) {
            return $held;
        }
        $orig = \Voxgig\Struct\Struct::getprop($arg, 'orig');
        return self::paramDefault($ctx, (string)\Voxgig\Struct\Struct::getprop($arg, 'name'),
            is_string($orig) ? $orig : null);
    }
}
