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
        'set' => [],
        'allowmethod' => ['derive' => 'allow.method'],
        'allowop' => ['derive' => 'allow.op'],
        // A base the caller gave wins over a point's servers; its variables fill theirs.
        'server' => ['variable' => 'server.variable'],
    ];

    // The slot carrying a kind's credential: Basic's `user`, a signing key's `id`.
    private const CREDENTIAL_SLOT = [
        'apikey' => 'key', 'bearer' => 'token', 'basic' => 'user', 'hmac' => 'id',
        'client' => 'token', 'refresh' => 'token',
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
        if (null === $options && is_object($client) && property_exists($client, 'options')) {
            $options = $client->options;
        }
        if (isset($entry['derive'])) {
            return self::allowSet(self::given($options, self::entry($entry['derive'])));
        }
        if (isset($entry['variable'])) {
            return ['base' => true, 'variable' => self::given($options, self::entry($entry['variable']))];
        }
        if (false === ($entry['active'] ?? null)) {
            return $entry['default'] ?? null;
        }
        return self::given($options, $entry);
    }

    // The value at an option's path, else the default make_options fills there.
    private static function given(mixed $options, ?array $entry): mixed
    {
        if (null === $entry || !isset($entry['path'])) {
            return null;
        }
        if (!self::present($options, $entry['path']) && true === $entry['active']
            && array_key_exists('default', $entry)) {
            return $entry['default'];
        }
        return self::walk($options, $entry['path']);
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
        return true === self::featureOption($ctx, 'secrets', 'active')
            || true === self::featureOption($ctx, 'station', 'active');
    }

    // A feature's options by the keys its source reads, a dotted key as a member.
    public static function featureOptions(mixed $ctx, string $name): array
    {
        $fopts = self::prop(self::option($ctx, self::entry('feature')), $name);
        $out = is_array($fopts) ? $fopts
            : (is_object($fopts) && !($fopts instanceof \Closure) ? get_object_vars($fopts) : []);
        self::entries();
        $own = self::$feature[$name] ?? null;
        if (null !== $own) {
            $prefix = self::path('feature') . '.' . $name . '.';
            // Every path a key replaces goes before any key is placed: a key may be another's path.
            foreach ($own as $key => $entry) {
                $path = $entry['path'];
                if (str_starts_with($path, $prefix) && $path !== $prefix . $key) {
                    $out = self::without($out, explode('.', substr($path, strlen($prefix))));
                }
            }
            foreach ($own as $key => $entry) {
                $val = self::option($ctx, $entry);
                if (null !== $val) {
                    $out = self::within($out, explode('.', (string)$key), $val);
                }
            }
        }
        return $out;
    }

    // A copy of a map without the value at a path, and without a map that held only it.
    private static function without(mixed $node, array $keys): mixed
    {
        $node = $node instanceof \stdClass ? get_object_vars($node) : $node;
        if (!is_array($node) || !array_key_exists($keys[0], $node)) {
            return $node;
        }
        $inner = 1 === count($keys) ? null : self::without($node[$keys[0]], array_slice($keys, 1));
        if (null === $inner || [] === $inner) {
            unset($node[$keys[0]]);
        } else {
            $node[$keys[0]] = $inner;
        }
        return $node;
    }

    // A copy of a map with a value at a path, making the maps on the way.
    private static function within(mixed $node, array $keys, mixed $val): array
    {
        $node = $node instanceof \stdClass ? get_object_vars($node) : $node;
        $out = is_array($node) ? $node : [];
        $out[$keys[0]] = 1 === count($keys) ? $val
            : self::within($out[$keys[0]] ?? null, array_slice($keys, 1), $val);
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

    // The refusal for the deepest path a caller set in a former form or path,
    // at all where retired, or as a credential no scheme reads, the first by id
    // of paths as deep. A path an active option took over is refused as moved.
    public static function refusedOption(mixed $opts): ?array
    {
        $refused = null;
        $deeper = function (string $at) use (&$refused): bool {
            return null === $refused || self::depth($refused['at']) < self::depth($at);
        };
        foreach (self::entries() as $entry) {
            $earlier = $entry['earlier'] ?? null;
            if (is_array($earlier) && $deeper($earlier['at'])
                && self::former($opts, $earlier['at'], $earlier['from'])) {
                $refused = ['code' => $earlier['code'], 'at' => $earlier['at'], 'text' => $earlier['text']];
            }
            foreach (true === $entry['active'] ? $entry['was'] ?? [] : [] as $at) {
                if ($deeper($at) && self::present($opts, $at)) {
                    $refused = ['code' => 'option_moved', 'at' => $at,
                        'text' => 'has moved: set ' . self::movedTo($at) . ' instead'];
                }
            }
            if (is_string($entry['retired'] ?? null) && $deeper($entry['path'])
                && self::present($opts, $entry['path'])) {
                $refused = ['code' => 'option_retired', 'at' => $entry['path'],
                    'text' => 'is retired: ' . $entry['retired']];
            }
            $unused = $entry['unused'] ?? null;
            foreach (is_string($unused) ? [$entry['path'], ...($entry['was'] ?? [])] : [] as $at) {
                if ($deeper($at) && self::present($opts, $at) && '' === self::movedTo($at)) {
                    $refused = ['code' => 'option_unused', 'at' => $at, 'text' => 'is not used: ' . $unused];
                }
            }
        }
        return $refused;
    }

    private static function depth(string $path): int
    {
        return count(explode('.', $path));
    }

    // A value of the kind an option's former form took. A map where the options
    // now sit beneath the same path is the former form only with a key of its own.
    private static function former(mixed $opts, string $at, string $kind): bool
    {
        if (!self::present($opts, $at)) {
            return false;
        }
        $val = self::walk($opts, $at);
        if (self::kindOf($val) !== $kind) {
            return false;
        }
        if ('map' !== $kind) {
            return true;
        }
        $keys = [];
        foreach (self::entries() as $entry) {
            if (true === $entry['active'] && str_starts_with($entry['path'], $at . '.')) {
                $keys[] = explode('.', substr($entry['path'], strlen($at) + 1))[0];
            }
        }
        $own = array_keys($val instanceof \stdClass ? get_object_vars($val) : $val);
        return [] === $keys || [] !== array_diff(array_map('strval', $own), $keys);
    }

    // Where an option set at a former path is set now: each option that names it.
    private static function movedTo(string $at): string
    {
        $paths = [];
        foreach (self::entries() as $entry) {
            if (true === $entry['active'] && in_array($at, $entry['was'] ?? [], true)) {
                $paths[] = $entry['path'];
            }
        }
        sort($paths, SORT_STRING);
        return implode(' or ', $paths);
    }

    // A value's kind as the table's former forms name it.
    public static function kindOf(mixed $val): string
    {
        return match (true) {
            null === $val => 'null',
            is_array($val) => [] === $val || array_is_list($val) ? 'list' : 'map',
            $val instanceof \stdClass => 'map',
            is_string($val) => 'string',
            is_bool($val) => 'boolean',
            is_int($val) || is_float($val) => 'number',
            default => 'other',
        };
    }

    // The client's set of schemes, none where auth is off; `declaredSet` either way.
    public static function authSet(mixed $ctx): ?array
    {
        if (false === self::option($ctx, self::entry('auth.active'))) {
            return null;
        }
        return self::declaredSet($ctx);
    }

    public static function declaredSet(mixed $ctx): ?array
    {
        $set = self::option($ctx, self::derived('set'));
        if (is_array($set)) {
            return $set;
        }
        $sets = self::prop(is_object($ctx) ? ($ctx->config ?? null) : null, 'sets');
        return is_array($sets) && is_array($sets[0] ?? null) ? $sets[0] : null;
    }

    // A credential's value: what the secrets feature resolved, else the option's.
    public static function heldOption(mixed $ctx, ?string $id): mixed
    {
        if (null === $id) {
            return null;
        }
        $client = is_object($ctx) ? ($ctx->client ?? null) : null;
        $secrets = is_object($client) ? ($client->_secrets ?? null) : null;
        $held = is_object($secrets) && method_exists($secrets, 'credential') ? $secrets->credential($id) : null;
        return is_string($held) && '' !== $held ? $held : self::option($ctx, self::entry($id));
    }

    // Unused here, kept for a project's own code: the set's first scheme, a slot's option.
    public static function authSchemeOf(mixed $ctx): ?array
    {
        if (false === self::option($ctx, self::entry('auth.active'))) {
            return null;
        }
        return self::declaredSchemeOf($ctx);
    }

    public static function declaredSchemeOf(mixed $ctx): ?array
    {
        $first = self::declaredSet($ctx)['scheme'][0] ?? null;
        $schemes = self::prop(is_object($ctx) ? ($ctx->config ?? null) : null, 'schemes');
        foreach (is_array($schemes) ? $schemes : [] as $scheme) {
            if (is_array($scheme) && is_array($first) && ($first['name'] ?? null) === ($scheme['name'] ?? null)) {
                return $scheme;
            }
        }
        return is_array($first) ? $first : null;
    }

    // The id of the option a slot of a scheme reads; the credential's slot by default.
    public static function slotId(?array $scheme, ?string $slot = null): ?string
    {
        $slots = $scheme['slot'] ?? null;
        $name = $slot ?? (self::CREDENTIAL_SLOT[(string)($scheme['kind'] ?? '')] ?? null);
        $id = is_array($slots) && null !== $name ? ($slots[$name] ?? null) : null;
        return is_string($id) ? $id : null;
    }

    public static function slotOption(mixed $ctx, ?array $scheme, ?string $slot = null): mixed
    {
        $id = self::slotId($scheme, $slot);
        return null === $id ? null : self::option($ctx, self::entry($id));
    }

    // The names an allow option lists, upper-cased, as keys.
    public static function allowSet(mixed $list): array
    {
        $set = [];
        foreach (is_array($list) ? $list : [] as $name) {
            $name = is_string($name) ? strtoupper(trim($name)) : '';
            if ('' !== $name) {
                $set[$name] = true;
            }
        }
        return $set;
    }

    // An allow option as a message quotes it: its names joined by commas.
    public static function listed(mixed $value): string
    {
        return is_array($value) ? implode(',', array_map([self::class, 'listed'], $value))
            : (is_scalar($value) ? (string)$value : '');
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
