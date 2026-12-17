<?php
declare(strict_types=1);

// ProjectName SDK utility: make_options

require_once __DIR__ . '/../core/Helpers.php';
require_once __DIR__ . '/Option.php';

class ProjectNameMakeOptions
{
    private const CLEAN = ['active', 'keys', 'values', 'mask', 'hint', 'min'];

    // The auth options a scheme sets, by the key after `auth.` in each option's id.
    private const SCHEME_AUTH = ['prefix', 'basic', 'in', 'name'];

    // The secrets feature supplies the credential at the transport, after the
    // construction check and the auth step.
    public static function secrets_active(mixed $options): bool
    {
        return ProjectNameOption::secretsActive((object)['options' => $options]);
    }

    private static function to_array_deep(mixed $val): mixed
    {
        if ($val instanceof \Closure) {
            return $val;
        }
        if (is_object($val)) {
            $val = (array)$val;
        }
        if (is_array($val)) {
            foreach ($val as $k => $v) {
                if (is_object($v) || is_array($v)) {
                    $val[$k] = self::to_array_deep($v);
                }
            }
        }
        return $val;
    }

    // The model's options for a feature sit beneath the caller's, key by key: a
    // key the caller sets replaces the default whole, so a list is never merged.
    private static function feature_defaults(mixed $cfgfeature, mixed $feature): ?array
    {
        if (null !== $feature && !is_array($feature)) {
            return null;
        }
        $out = $feature ?? [];
        foreach (is_array($cfgfeature) ? $cfgfeature : [] as $name => $fdef) {
            $dflt = is_array($fdef) ? ($fdef['options'] ?? null) : null;
            $given = $out[$name] ?? null;
            if (!is_array($dflt) || (null === $given && true !== ($dflt['active'] ?? null))
                || (null !== $given && !is_array($given))) {
                continue;
            }
            $out[$name] = array_merge(self::to_array_deep(\Voxgig\Struct\Struct::clone($dflt)), $given ?? []);
        }
        return $out;
    }

    // The caller's scheme, else the named server's, else the default server's
    // where the caller gave no base, else the primary.
    private static function auth_scheme(ProjectNameContext $ctx, ProjectNameContext $cleanctx,
        array $config, mixed $given, bool $authsuppressed, string $sdkname): ?array
    {
        $maps = function (mixed $list): array {
            $list = self::to_array_deep($list);
            return array_values(array_filter(is_array($list) ? $list : [], 'is_array'));
        };
        $schemes = $maps($config['schemes'] ?? null);
        if ($authsuppressed || empty($schemes)) {
            return null;
        }

        $servers = $maps($config['servers'] ?? null);
        $named = self::read($given, 'server.name');
        $givenbase = self::read($given, 'base');
        $server = null;
        if (is_string($named)) {
            foreach ($servers as $s) {
                if ($named === ($s['name'] ?? null)) {
                    $server = $s;
                    break;
                }
            }
        } elseif (!is_string($givenbase) || '' === $givenbase) {
            $server = $servers[0] ?? null;
        }
        $asked = self::read($given, 'auth.scheme');
        $name = is_string($asked) && '' !== $asked ? $asked : ($server['scheme'] ?? null);
        if (!is_string($name) || '' === $name) {
            return $schemes[0];
        }

        // A declared name, else a kind exactly one scheme has.
        $found = null;
        $kinded = [];
        $names = [];
        foreach ($schemes as $s) {
            if (null === $found && $name === ($s['name'] ?? null)) {
                $found = $s;
            }
            if ($name === ($s['kind'] ?? null)) {
                $kinded[] = $s;
            }
            if ('' !== (string)($s['name'] ?? '')) {
                $names[] = (string)$s['name'];
            }
        }
        if (null === $found && 1 === count($kinded)) {
            $found = $kinded[0];
        }
        if (null === $found && 1 < count($kinded)) {
            throw ProjectNameClean::call($cleanctx, $ctx->make_error('scheme_ambiguous',
                $sdkname . ': the API declares ' . count($kinded) . " '" . $name .
                "' schemes: name one of " . implode(', ', array_map(
                    fn ($s) => (string)($s['name'] ?? ''), $kinded))));
        }
        if (null === $found) {
            throw ProjectNameClean::call($cleanctx, $ctx->make_error('scheme_unknown',
                $sdkname . ": no auth scheme is named '" . $name . "': the API declares " .
                (empty($names) ? 'none' : implode(', ', $names))));
        }

        // prepare_auth places a credential where the primary scheme does, and nowhere else.
        $where = function (mixed $auth): string {
            $in = is_array($auth) ? ($auth['in'] ?? null) : null;
            return is_string($in) && '' !== $in ? $in : 'header';
        };
        $primary = self::read($config['options'] ?? null, 'auth.in');
        $primary = is_string($primary) && '' !== $primary ? $primary : 'header';
        if ('hmac' !== ($found['kind'] ?? null) && $where($found['auth'] ?? null) !== $primary) {
            throw ProjectNameClean::call($cleanctx, $ctx->make_error('scheme_placement',
                $sdkname . ": the auth scheme '" . $name . "' sends its credential in the " .
                $where($found['auth'] ?? null) . ', and this client places one in the ' . $primary));
        }

        return $found;
    }

    // A copy of the config's options with the primary's auth options replaced by
    // the scheme's, each at its option's path.
    private static function scheme_auth(array $cfgopts, array $auth): array
    {
        self::place($cfgopts, ProjectNameOption::path('auth'), []);
        foreach (self::SCHEME_AUTH as $key) {
            $path = ProjectNameOption::path('auth.' . $key);
            if (array_key_exists($key, $auth)) {
                self::place($cfgopts, $path, $auth[$key]);
            } else {
                $cfgopts = self::without($cfgopts, $path);
            }
        }
        return $cfgopts;
    }

    // The spec less the optional entries the options leave out, one per set:
    // validating their alternatives is the bulk of a client's construction.
    private static array $given_optspec = [];

    private static function given_optspec(mixed $optspec, mixed $opts): mixed
    {
        $fpath = ProjectNameOption::path('feature');
        $top = self::unused_optional($optspec, $opts);
        $named = self::unused_optional(self::walk($optspec, $fpath), self::walk($opts, $fpath));
        if ([] === $top && [] === $named) {
            return $optspec;
        }
        $key = implode("\0", $top) . "\1" . implode("\0", $named);
        if (!isset(self::$given_optspec[$key])) {
            $spec = \Voxgig\Struct\Struct::clone($optspec);
            foreach ($top as $name) {
                $spec = \Voxgig\Struct\Struct::delprop($spec, $name);
            }
            if ([] !== $named) {
                $feature = self::walk($spec, $fpath);
                foreach ($named as $name) {
                    $feature = \Voxgig\Struct\Struct::delprop($feature, $name);
                }
                // Not Struct::setprop: on an array it calls ctype_digit, which
                // `php -n` lacks where ctype is a shared extension.
                self::place($spec, $fpath, $feature);
            }
            self::$given_optspec[$key] = $spec;
        }
        return self::$given_optspec[$key];
    }

    // An absent value gives no keys. A map spec left with no named key validates
    // as open, unless its `$CHILD` names every given key anyway.
    private static function unused_optional(mixed $spec, mixed $given): array
    {
        $given = $given ?? new \stdClass();
        if (!\Voxgig\Struct\Struct::ismap($spec) || !\Voxgig\Struct\Struct::ismap($given)) {
            return [];
        }
        $names = \Voxgig\Struct\Struct::keysof($given);
        $keys = \Voxgig\Struct\Struct::keysof($spec);
        $drop = array_values(array_filter($keys, fn ($key) => !str_contains((string)$key, '$')
            && !in_array($key, $names, true)
            && self::optional_entry(\Voxgig\Struct\Struct::getprop($spec, $key))));
        $named = [] !== array_filter($keys, fn ($key) => !str_contains((string)$key, '$')
            && !in_array($key, $drop, true));
        return $named || \Voxgig\Struct\Struct::haskey($spec, '`$CHILD`') ? $drop : [];
    }

    // [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
    private static function optional_entry(mixed $spec): bool
    {
        $count = \Voxgig\Struct\Struct::getelem($spec, 1);
        $least = \Voxgig\Struct\Struct::getprop($count, 'min');
        return \Voxgig\Struct\Struct::islist($spec)
            && '`$NOF`' === \Voxgig\Struct\Struct::getelem($spec, 0)
            && '`$NIL`' === \Voxgig\Struct\Struct::getelem($spec, -1)
            && \Voxgig\Struct\Struct::ismap($count)
            && 1 === count(\Voxgig\Struct\Struct::keysof($count))
            && (1 === $least || 1.0 === $least);
    }

    /**
     * @param ProjectNameContext $ctx
     * @return array<string, mixed>
     */
    public static function call(ProjectNameContext $ctx): array
    {
        // Required here, not left to a classmap: the generated SDK also runs
        // without a dumped composer autoload.
        require_once __DIR__ . '/../schema.php';
        require_once __DIR__ . '/../core/Context.php';
        require_once __DIR__ . '/Fetcher.php';

        // The option spec is generated from the option records and each
        // feature's own options: an option is added to the model, never here.
        $optspec = ProjectNameSchema::optspec();

        $options = $ctx->options ?? [];
        $config = $ctx->config ?? [];
        $cfgopts = is_array($config['options'] ?? null) ? $config['options'] : [];

        $sdkname = \Voxgig\Struct\Struct::getpath($config, 'main.name');
        if (!is_string($sdkname) || $sdkname === '') {
            $sdkname = 'SDK';
        }

        // Feature INSTANCES supplied at construction (the station adopt path)
        // go to the table as given: Struct::clone flattens arbitrary objects.
        // A retired extend stays, to be refused below.
        $xentry = ProjectNameOption::entry('extend');
        $extend = null;
        if (null !== $xentry && true === $xentry['active']) {
            $extend = self::walk($options, $xentry['path']);
            if (null !== $extend) {
                $options = self::without($options, $xentry['path']);
            }
        }
        $extended = [];
        foreach (is_array($extend) ? $extend : [] as $ef) {
            if (is_object($ef) && method_exists($ef, 'get_name')) {
                $extended[] = $ef->get_name();
            }
        }

        // The station feature's binding handle and caller opts are live values,
        // held aside from the clone and validation, then put back.
        $held = [];
        foreach (['station', 'calleropts'] as $key) {
            $path = ProjectNameOption::featurePath('station', $key);
            if (self::present($options, $path)
                && ('calleropts' === $key || is_object(self::walk($options, $path)))) {
                $held[$path] = self::walk($options, $path);
                $options = self::without($options, $path);
            }
        }

        // `auth: null` switches auth off. A stored null does not survive
        // validation, which replaces or rejects it, so it is withheld there
        // and put back after: only a present null is a suppression.
        $authpath = ProjectNameOption::path('auth');
        $authsuppressed = self::present($options, $authpath) && null === self::walk($options, $authpath);

        $given = $options;
        $opts = self::to_array_deep(\Voxgig\Struct\Struct::clone($options));
        if (!is_array($opts)) {
            $opts = [];
        }

        // The secret registry exists BEFORE validation, fed from the raw
        // input, so the constructor's own rejection of a mistyped credential
        // is clean too. An absent setting is left out of each layer.
        $layer = function (mixed $node): array {
            $out = [];
            foreach (self::CLEAN as $key) {
                $val = self::read($node, 'clean.' . $key);
                if (null !== $val) {
                    $out[$key] = $val;
                }
            }
            return $out;
        };
        $cleancfg = ProjectNameClean::config(array_merge($layer($optspec), $layer($cfgopts), $layer($opts)));
        $cleanctx = new ProjectNameContext(['cleancfg' => $cleancfg], null);
        self::add_settings($cleanctx, $opts);
        foreach ([self::read($cfgopts, 'clean.values'), self::read($opts, 'clean.values')] as $values) {
            foreach (ProjectNameClean::splitvalues($values) as $raw) {
                ProjectNameClean::add($cleanctx, $raw);
            }
        }

        if ($authsuppressed) {
            $opts = self::without($opts, $authpath);
        }

        // The feature option may be an ordered LIST of entries, whose position
        // is the add-order, or a map. A list becomes a map and its order is kept.
        $fpath = ProjectNameOption::path('feature');
        $featureorder = [];
        $flist = self::walk($opts, $fpath);
        if (is_array($flist) && array_is_list($flist)) {
            $fmap = [];
            foreach ($flist as $entry) {
                if (!is_array($entry)) {
                    continue;
                }
                $name = $entry['name'] ?? null;
                if ($name === null) {
                    continue;
                }
                $fopts = $entry;
                unset($fopts['name']);
                $fmap[$name] = $fopts;
                $featureorder[] = $name;
            }
            self::place($opts, $fpath, $fmap);
        }
        self::add_secrets($cleanctx, $opts);

        // Refused before validation: a moved or retired option, naming where it is set now.
        $refused = ProjectNameOption::refusedOption($opts);
        if (null !== $refused) {
            $rentry = $refused['entry'];
            throw ProjectNameClean::call($cleanctx, $refused['moved']
                ? $ctx->make_error('option_moved', $sdkname . ': the ' . $refused['at'] .
                    ' option has moved: set ' . $rentry['path'] . ' instead')
                : $ctx->make_error('option_retired', $sdkname . ': the ' . $refused['at'] .
                    ' option is retired' . ('' === $rentry['retired'] ? '' : ': ' . $rentry['retired'])));
        }

        $fdefaults = self::feature_defaults($config['feature'] ?? null, self::walk($opts, $fpath));
        if (null !== $fdefaults) {
            self::place($opts, $fpath, $fdefaults);
        }

        // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
        $scheme = self::auth_scheme($ctx, $cleanctx, is_array($config) ? $config : [],
            $given, $authsuppressed, $sdkname);
        if (is_array($scheme['auth'] ?? null)) {
            $cfgopts = self::scheme_auth($cfgopts, $scheme['auth']);
        }

        // A key naming a real utility member REPLACES it; anything else is
        // attached as a custom extra. Option keys are camelCase, as ts spells
        // them, and members snake_case; a key with an underscore is the
        // caller's own name, so `make_error` stays an extension in `custom`.
        $custom_utils = self::read($given, 'utility');
        if ((is_array($custom_utils) || is_object($custom_utils)) && $ctx->utility) {
            $utility = $ctx->utility;
            foreach ((array)$custom_utils as $k => $v) {
                $public_name = false === strpos((string)$k, '_');
                $member = strtolower(preg_replace('/([A-Z])/', '_$1', (string)$k));
                if ($public_name && 'custom' !== $member
                    && property_exists($utility, $member)) {
                    $utility->$member = $v;
                } else {
                    $utility->custom[$k] = $v;
                }
            }
        }

        $sys_fetch = self::read($given, 'system.fetch');

        // An empty [] reads as a list and would clobber a map under merge.
        $cfgopts = ProjectNameHelpers::empty_maps($cfgopts, $optspec);
        $opts = ProjectNameHelpers::empty_maps($opts, $optspec);
        $cfgopts_merge = empty($cfgopts) ? new \stdClass() : $cfgopts;
        $opts_merge = empty($opts) ? new \stdClass() : $opts;
        $merged = \Voxgig\Struct\Struct::merge([(object)[], $cfgopts_merge, $opts_merge]);
        self::add_secrets($cleanctx, $merged);
        try {
            $validated = \Voxgig\Struct\Struct::validate($merged, self::given_optspec($optspec, $merged));
        } catch (\Throwable $err) {
            // The message quotes the offending value.
            throw ProjectNameClean::call($cleanctx, $ctx->make_error('options_invalid', $err->getMessage()));
        }
        $opts = self::to_array_deep($validated);
        if (!is_array($opts)) {
            $opts = [];
        }

        if ($sys_fetch) {
            self::place($opts, ProjectNameOption::path('system.fetch'), $sys_fetch);
        }

        // Restore the suppression the optspec default would otherwise erase.
        if ($authsuppressed) {
            self::place($opts, $authpath, null);
        }

        foreach ($held as $path => $val) {
            self::place($opts, $path, $val);
        }

        $testmode = true === self::read($opts, 'test.active')
            || true === self::read($opts, 'feature.test.active');

        foreach ($testmode ? [] : ProjectNameSchema::option() as $entry) {
            $val = self::walk($opts, $entry['path']);
            if (true === $entry['required'] && (null === $val || '' === $val)) {
                throw ProjectNameClean::call($cleanctx, $ctx->make_error('option_required',
                    $sdkname . ': the ' . $entry['path'] . ' option is required'));
            }
        }

        // A server named by the caller gives the base URL, unless the caller
        // gave one, and its own variables' defaults.
        $named = self::read($given, 'server.name');
        $givenbase = self::read($given, 'base');
        $server = self::read($opts, 'server.name');
        if (is_string($named)) {
            $found = null;
            $names = [];
            $servers = \Voxgig\Struct\Struct::getprop($config, 'servers');
            foreach (is_array($servers) ? $servers : [] as $s) {
                $s = is_object($s) ? get_object_vars($s) : $s;
                if (is_array($s) && is_string($s['name'] ?? null)) {
                    $names[] = $s['name'];
                    if (null === $found && $named === $s['name']) {
                        $found = $s;
                    }
                }
            }
            if (null === $found) {
                throw ProjectNameClean::call($cleanctx, $ctx->make_error('server_unknown',
                    $sdkname . ": no server is named '" . $named . "': the API declares " .
                    (empty($names) ? 'none' : implode(', ', $names))));
            }
            if (!is_string($givenbase) || $givenbase === '') {
                self::place($opts, ProjectNameOption::path('base'), $found['url'] ?? null);
            }
            $server = $found['variables'] ?? null;
        }
        $server = is_object($server) ? get_object_vars($server) : (is_array($server) ? $server : []);

        // Each placeholder of a templated base URL takes its server variable;
        // one left empty is refused, unless the client is in test mode, where
        // it reads "test-<name>".
        $base = self::read($opts, 'base');
        if (is_string($base) && strpos($base, '{') !== false) {
            $vpath = ProjectNameOption::path('server.name');
            self::place($opts, ProjectNameOption::path('base'), preg_replace_callback(
                '/\{([A-Za-z0-9_]+)\}/',
                function ($m) use ($ctx, $server, $testmode, $sdkname, $base, $cleanctx, $vpath) {
                    $name = $m[1];
                    $val = $server[$name] ?? '';
                    if (!is_string($val)) {
                        $val = '';
                    }
                    if ($val === '') {
                        if ($testmode) {
                            return 'test-' . $name;
                        }
                        // Its trace holds the raw options.
                        throw ProjectNameClean::call($cleanctx, $ctx->make_error('server_var_required',
                            $sdkname . ": the server variable '" . $name . "' is required: " .
                            "the API base URL is '" . $base . "' — pass " .
                            self::passed($vpath, "['" . $name . "' => '...']") . ' in the SDK options'));
                    }
                    return $val;
                },
                $base
            ));
        }

        // An active feature is one this SDK generates, or one an extend
        // instance carries (station's adopt path): the constructor can add no
        // other.
        $generated = array_map('strval', array_keys(is_array($config['feature'] ?? null)
            ? $config['feature'] : []));
        sort($generated, SORT_STRING);
        $fmap = self::walk($opts, $fpath);
        $fmap = is_array($fmap) ? $fmap : [];
        $fnames = array_map('strval', array_keys($fmap));
        sort($fnames, SORT_STRING);
        foreach ($fnames as $fname) {
            if (true === \Voxgig\Struct\Struct::getprop($fmap[$fname] ?? null, 'active')
                && !in_array($fname, $generated, true) && !in_array($fname, $extended, true)) {
                throw ProjectNameClean::call($cleanctx, $ctx->make_error('feature_unknown',
                    $sdkname . ": no feature is named '" . $fname . "': the SDK generates " .
                    (empty($generated) ? 'none' : implode(', ', $generated))));
            }
        }

        // Refused without the credential the scheme needs, unless auth is off,
        // the client is in test mode, or the secrets feature supplies it later.
        $missing = [];
        $credential = is_array($scheme['credential'] ?? null) ? $scheme['credential']
            : \Voxgig\Struct\Struct::getprop($config, 'credential');
        foreach (is_array($credential) ? $credential : [] as $path) {
            $val = self::walk($opts, (string)$path);
            if (!is_string($val) || $val === '') {
                $missing[] = $path;
            }
        }
        if (!empty($missing) && !$authsuppressed && !$testmode && !self::secrets_active($opts)) {
            throw ProjectNameClean::call($cleanctx, $ctx->make_error('auth_required',
                $sdkname . ': the API requires a credential: set the ' . implode(' and ', $missing) .
                ' option' . (1 < count($missing) ? 's' : '') . ', or, for a client that calls ' .
                'only endpoints needing no credential, pass ' . self::pair($authpath, 'null')));
        }

        if (null !== $scheme && !$authsuppressed) {
            self::place($opts, ProjectNameOption::path('auth.scheme'), $scheme['name'] ?? null);
            if ('hmac' === ($scheme['kind'] ?? null) && !$testmode
                && true !== self::read($opts, 'feature.hmac.active')) {
                $which = in_array('hmac', $generated, true)
                    ? 'is not active: set ' . ProjectNameOption::featurePath('hmac', 'active') . ', or'
                    : 'is not in this SDK:';
                throw ProjectNameClean::call($cleanctx, $ctx->make_error('hmac_inactive',
                    $sdkname . ": the auth scheme '" . ($scheme['name'] ?? '') . "' signs every " .
                    'request, and the hmac feature that signs ' . $which .
                    ' choose another scheme with ' . ProjectNameOption::path('auth.scheme')));
            }
        }

        // Names an explicit list order leaves out follow it test-first, then
        // sorted, so the outcome is deterministic and `test` is the base
        // transport of a map. A feature this SDK generates is placed too where
        // its switch sits outside the map.
        $listed = array_map('strval', array_keys($fmap));
        foreach ($generated as $gname) {
            if (!in_array($gname, $listed, true)
                && true === self::read($opts, 'feature.' . $gname . '.active')) {
                $listed[] = $gname;
            }
        }
        $names = array_values(array_filter($listed, fn ($n) => !in_array($n, $featureorder, true)));
        sort($names, SORT_STRING);
        if (in_array('test', $names, true)) {
            $names = array_merge(['test'], array_values(array_filter($names, fn ($n) => $n !== 'test')));
        }
        // Station's transport wrap sits just outside the base transport, as test's is the base.
        $si = array_search('station', $names, true);
        if (false !== $si) {
            array_splice($names, $si, 1);
            $ti = array_search('test', $names, true);
            array_splice($names, false === $ti ? 0 : $ti + 1, 0, ['station']);
        }
        $featureorder = array_merge($featureorder, $names);

        // Beside the options, not in them: options_map hands them to callers.
        $ctx->cleancfg = $cleancfg;

        // Again over the merged result: the config's own defaults can carry one.
        self::add_settings($cleanctx, $opts);

        // Last, once the options are final: each is read here, once, by its path.
        $ctx->optable = ProjectNameOption::makeOptionTable($opts, [
            'featureorder' => $featureorder,
            'testmode' => $testmode,
            'scheme' => null === $scheme || $authsuppressed ? null : $scheme,
            'allowmethod' => ProjectNameOption::allowSet(self::read($opts, 'allow.method')),
            'allowop' => ProjectNameOption::allowSet(self::read($opts, 'allow.op')),
        ]);
        if (null !== $xentry && true === $xentry['active']) {
            $ctx->optable[$xentry['slot']] = $extend;
        }

        return $opts;
    }

    // An option's value at its path in a map, by its id.
    private static function read(mixed $node, string $id): mixed
    {
        return self::walk($node, ProjectNameOption::path($id));
    }

    private static function walk(mixed $node, string $path): mixed
    {
        return ProjectNameOption::walk($node, $path);
    }

    private static function present(mixed $node, string $path): bool
    {
        return ProjectNameOption::present($node, $path);
    }

    // Sets a value at a path, making the maps on the way.
    private static function place(mixed &$node, string $path, mixed $value): void
    {
        $keys = explode('.', $path);
        $last = array_pop($keys);
        $at = &$node;
        foreach ($keys as $key) {
            if (!is_array($at)) {
                $at = [];
            }
            if (!is_array($at[$key] ?? null)) {
                $at[$key] = [];
            }
            $at = &$at[$key];
        }
        if (!is_array($at)) {
            $at = [];
        }
        $at[$last] = $value;
    }

    // A copy of the map without the value at the path; the given map is untouched.
    private static function without(mixed $node, string $path): mixed
    {
        $keys = explode('.', $path);
        $key = array_shift($keys);
        if (is_array($node) && array_key_exists($key, $node)) {
            if ([] === $keys) {
                unset($node[$key]);
            } else {
                $node[$key] = self::without($node[$key], implode('.', $keys));
            }
        } elseif ($node instanceof \stdClass && property_exists($node, $key)) {
            $node = clone $node;
            if ([] === $keys) {
                unset($node->$key);
            } else {
                $node->$key = self::without($node->$key, implode('.', $keys));
            }
        }
        return $node;
    }

    private static function add_secrets(ProjectNameContext $cleanctx, mixed $opts): void
    {
        foreach (ProjectNameSchema::option() as $entry) {
            if (true === $entry['active'] && true === $entry['secret']) {
                ProjectNameClean::add_sensitive($cleanctx, self::walk($opts, $entry['path']), true);
            }
        }
    }

    // Registration skips the clean settings wherever the model places them.
    private static function add_settings(ProjectNameContext $cleanctx, array $opts): void
    {
        $opts = self::without($opts, 'clean');
        foreach (self::CLEAN as $key) {
            $opts = self::without($opts, ProjectNameOption::path('clean.' . $key));
        }
        ProjectNameClean::add_options($cleanctx, $opts);
    }

    // A value as a caller passes it at a path: `['a' => ['b' => value]]`.
    private static function passed(string $path, string $value): string
    {
        return '[' . self::pair($path, $value) . ']';
    }

    private static function pair(string $path, string $value): string
    {
        $keys = explode('.', $path);
        $out = "'" . array_pop($keys) . "' => " . $value;
        foreach (array_reverse($keys) as $key) {
            $out = "'" . $key . "' => [" . $out . ']';
        }
        return $out;
    }
}
