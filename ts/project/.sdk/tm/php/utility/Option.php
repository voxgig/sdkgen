<?php
declare(strict_types=1);

// ProjectName SDK utility: option

require_once __DIR__ . '/../schema.php';

class ProjectNameOption
{
    // What make_options derives, in the slots after the options, in this order.
    private const DERIVED = [
        'featureorder' => [],
        'testmode' => [],
        'scheme' => [],
        'allowmethod' => ['derive' => 'allow.method'],
        'allowop' => ['derive' => 'allow.op'],
    ];

    private static ?array $entries = null;
    private static array $derived = [];
    private static array $feature = [];
    private static array $at = [];

    // Each option in slot order.
    private static function entries(): array
    {
        if (null === self::$entries) {
            $entries = array_values(ProjectNameSchema::option());
            usort($entries, fn (array $a, array $b): int => $a['slot'] <=> $b['slot']);
            foreach ($entries as $entry) {
                if (isset($entry['feature'], $entry['key'])) {
                    self::$feature[$entry['feature']][$entry['key']] = $entry;
                }
                if (true === $entry['active']) {
                    self::$at[$entry['path']] = $entry;
                }
            }
            $slot = count($entries);
            foreach (self::DERIVED as $name => $derived) {
                self::$derived[$name] = ['slot' => $slot++] + $derived;
            }
            self::$entries = $entries;
        }
        return self::$entries;
    }

    public static function entry(string $id): ?array
    {
        return ProjectNameSchema::option()[$id] ?? null;
    }

    public static function derived(string $name): ?array
    {
        self::entries();
        return self::$derived[$name] ?? null;
    }

    // Where a caller sets an option, by its id.
    public static function path(string $id): string
    {
        return self::entry($id)['path'] ?? $id;
    }

    // An option's value, from the table the client's context carries.
    public static function option(mixed $ctx, ?array $entry): mixed
    {
        if (null === $entry) {
            return null;
        }
        $table = is_object($ctx) ? ($ctx->optable ?? null) : null;
        return null !== $table ? ($table[$entry['slot']] ?? null) : self::untabled($ctx, $entry);
    }

    // A context built by hand has no table: its options map is read as
    // make_options would read it, else its client's table, else its client's options.
    private static function untabled(mixed $ctx, array $entry): mixed
    {
        $client = is_object($ctx) ? ($ctx->client ?? null) : null;
        $options = is_object($ctx) ? ($ctx->options ?? null) : null;
        if (null === $options && is_object($client) && method_exists($client, 'get_root_ctx')) {
            $table = $client->get_root_ctx()?->optable ?? null;
            if (null !== $table) {
                return $table[$entry['slot']] ?? null;
            }
        }
        if (null === $options && is_object($client) && method_exists($client, 'options_map')) {
            $options = $client->options_map();
        }
        if (isset($entry['derive'])) {
            return self::allowSet(self::walk($options, self::path($entry['derive'])));
        }
        if (false === ($entry['active'] ?? null)) {
            return $entry['default'] ?? null;
        }
        return isset($entry['path']) ? self::walk($options, $entry['path']) : null;
    }

    public static function configOption(mixed $ctx, ?array $entry): mixed
    {
        $config = is_object($ctx) ? ($ctx->config ?? null) : null;
        return null === $entry ? null : self::walk(self::prop($config, 'options'), $entry['path']);
    }

    // The option a caller sets at a path, as the config's `needs` names it.
    public static function optionAt(mixed $ctx, string $path): mixed
    {
        self::entries();
        return self::option($ctx, self::$at[$path] ?? null);
    }

    // A feature's option by the key its source reads. The feature need not be in
    // this SDK: one supplied by `extend` has only its place in the feature map.
    public static function featureOption(mixed $ctx, string $name, string $key): mixed
    {
        self::entries();
        $entry = self::$feature[$name][$key] ?? null;
        return null !== $entry ? self::option($ctx, $entry)
            : self::prop(self::prop(self::option($ctx, self::entry('feature')), $name), $key);
    }

    public static function featurePath(string $name, string $key): string
    {
        self::entries();
        return self::$feature[$name][$key]['path'] ?? self::path('feature') . '.' . $name . '.' . $key;
    }

    // One predicate for the constructor's credential check and the mark a call carries.
    public static function secretsActive(mixed $ctx): bool
    {
        return true === self::featureOption($ctx, 'secrets', 'active');
    }

    // A feature's options in the shape its own model declares, wherever a project sets them.
    public static function featureOptions(mixed $ctx, string $name): array
    {
        $given = self::prop(self::option($ctx, self::entry('feature')), $name);
        $out = is_array($given) ? $given
            : (is_object($given) && !($given instanceof \Closure) ? get_object_vars($given) : []);
        self::entries();
        $own = self::$feature[$name] ?? null;
        if (null !== $own) {
            $prefix = self::path('feature') . '.' . $name . '.';
            // Every moved key goes before any is restored, since options may swap paths.
            foreach ($own as $key => $entry) {
                $path = $entry['path'];
                if (str_starts_with($path, $prefix) && $path !== $prefix . $key) {
                    unset($out[explode('.', substr($path, strlen($prefix)))[0]]);
                }
            }
            foreach ($own as $key => $entry) {
                $val = self::option($ctx, $entry);
                if (null !== $val) {
                    $out[$key] = $val;
                }
            }
        }
        return $out;
    }

    // Each option read once at its path, or its default where it is off, then the derived values.
    public static function makeOptionTable(array $opts, array $derived): array
    {
        $table = [];
        foreach (self::entries() as $entry) {
            $table[] = true === $entry['active'] ? self::walk($opts, $entry['path'])
                : ($entry['default'] ?? null);
        }
        foreach (array_keys(self::DERIVED) as $name) {
            $table[] = $derived[$name] ?? null;
        }
        return $table;
    }

    // Where a caller set a moved or retired option: the first, by id.
    public static function refusedOption(mixed $opts): ?array
    {
        foreach (self::entries() as $entry) {
            foreach ($entry['was'] as $at) {
                if (self::present($opts, $at)) {
                    return ['entry' => $entry, 'at' => $at, 'moved' => true];
                }
            }
            if (array_key_exists('retired', $entry) && self::present($opts, $entry['path'])) {
                return ['entry' => $entry, 'at' => $entry['path'], 'moved' => false];
            }
        }
        return null;
    }

    // The names a comma-separated allow option lists, upper-cased, as keys.
    public static function allowSet(mixed $list): array
    {
        $set = [];
        foreach (is_string($list) ? explode(',', $list) : [] as $name) {
            $name = strtoupper(trim($name));
            if ('' !== $name) {
                $set[$name] = true;
            }
        }
        return $set;
    }

    public static function allows(?array $set, mixed $item): bool
    {
        return is_string($item) && null !== $set && isset($set[strtoupper($item)]);
    }

    public static function walk(mixed $node, string $path): mixed
    {
        foreach (explode('.', $path) as $key) {
            $node = self::prop($node, $key);
        }
        return $node;
    }

    // Set at a path, even to null.
    public static function present(mixed $node, string $path): bool
    {
        foreach (explode('.', $path) as $key) {
            if (is_array($node) && array_key_exists($key, $node)) {
                $node = $node[$key];
            } elseif ($node instanceof \stdClass && property_exists($node, $key)) {
                $node = $node->$key;
            } else {
                return false;
            }
        }
        return true;
    }

    private static function prop(mixed $node, string $key): mixed
    {
        if (is_array($node)) {
            return $node[$key] ?? null;
        }
        return $node instanceof \stdClass ? ($node->$key ?? null) : null;
    }
}
