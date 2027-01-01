<?php
declare(strict_types=1);

// ProjectName SDK utility: op_key

class ProjectNameOpKey
{
    // The custom action a call names: `$action` in its own request argument,
    // never in a response.
    /**
     * @param ProjectNameContext $ctx
     * @return ?string
     */
    public static function action(ProjectNameContext $ctx): ?string
    {
        $req = 'data' === $ctx->op->input ? $ctx->reqdata : $ctx->reqmatch;
        $action = is_array($req) ? ($req['$action'] ?? null) : null;
        return is_string($action) && '' !== $action ? $action : null;
    }

    /**
     * @param ProjectNameContext $ctx
     * @return array{0: string, 1: ?string}
     */
    public static function called(ProjectNameContext $ctx): array
    {
        return ['' !== $ctx->op->name ? $ctx->op->name : '_', self::action($ctx)];
    }

    // A file that a link moves is filed as its slot's own operation.
    /**
     * @param ProjectNameContext $ctx
     * @return array{0: string, 1: ?string}
     */
    public static function filed(ProjectNameContext $ctx): array
    {
        $filed = $ctx->transfer['filed'] ?? null;
        return !isset($filed['op']) ? self::called($ctx) : [$filed['op'], ($filed['action'] ?? null) ?: null];
    }

    /**
     * @param ProjectNameContext $ctx
     * @return list<array{0: string, 1: ?string}>
     */
    public static function held(ProjectNameContext $ctx): array
    {
        return [self::called($ctx), self::filed($ctx)];
    }

    // The keys an operation is looked up and filed by, most specific first:
    // `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
    /**
     * @param ProjectNameContext $ctx
     * @param array{0: string, 1: ?string}|null $held
     * @return list<string>
     */
    public static function keys(ProjectNameContext $ctx, ?array $held = null): array
    {
        [$name, $action] = $held ?? self::called($ctx);
        $entity = $ctx->op->entity;
        if ('' === $entity) {
            $e = $ctx->entity;
            $entity = is_object($e) && method_exists($e, 'get_name') ? (string)$e->get_name() : '';
        }
        $base = ('' !== $entity ? $entity : '_') . '.' . $name;
        return null === $action ? [$base, $name, '*'] : [$base . ':' . $action, $base, $name, '*'];
    }

    // The key a call is filed under where a consumer reads it: the first key,
    // with the action cleaned as the `action` field of a record, so a
    // sensitive key name masks it as well as a registered value.
    /**
     * @param ProjectNameContext $ctx
     * @return string
     */
    public static function fileKey(ProjectNameContext $ctx): string
    {
        $filed = self::filed($ctx);
        [, $action] = $filed;
        $keys = self::keys($ctx, $filed);
        if (null === $action) {
            return $keys[0];
        }
        $clean = $ctx->utility->clean ?? null;
        $out = is_callable($clean) ? $clean($ctx, ['action' => $action]) : null;
        $cleaned = is_array($out) ? ($out['action'] ?? null) : null;
        return $keys[1] . ':' . (is_string($cleaned) ? $cleaned : $action);
    }
}
