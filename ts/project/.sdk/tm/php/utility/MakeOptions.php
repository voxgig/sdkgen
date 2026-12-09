<?php
declare(strict_types=1);

// ProjectName SDK utility: make_options

require_once __DIR__ . '/../core/Helpers.php';

class ProjectNameMakeOptions
{
    // The secrets feature supplies the credential at the transport, after the
    // construction check and the auth step.
    public static function secrets_active(mixed $options): bool
    {
        return \Voxgig\Struct\Struct::getpath($options, 'feature.secrets.active') === true;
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
        array $config, array $given, bool $authsuppressed, string $sdkname): ?array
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
        $server = null;
        if (is_string($given['server'] ?? null)) {
            foreach ($servers as $s) {
                if ($given['server'] === ($s['name'] ?? null)) {
                    $server = $s;
                    break;
                }
            }
        } elseif (!is_string($given['base'] ?? null) || '' === $given['base']) {
            $server = $servers[0] ?? null;
        }
        $asked = \Voxgig\Struct\Struct::getpath($given, 'auth.scheme');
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

        // prepareAuth places a credential where the primary scheme does, and nowhere else.
        $where = function (mixed $auth): string {
            $in = is_array($auth) ? ($auth['in'] ?? null) : null;
            return is_string($in) && '' !== $in ? $in : 'header';
        };
        $cfgauth = self::to_array_deep(\Voxgig\Struct\Struct::getpath($config, 'options.auth'));
        if ('hmac' !== ($found['kind'] ?? null) && $where($found['auth'] ?? null) !== $where($cfgauth)) {
            throw ProjectNameClean::call($cleanctx, $ctx->make_error('scheme_placement',
                $sdkname . ": the auth scheme '" . $name . "' sends its credential in the " .
                $where($found['auth'] ?? null) . ', and this client places one in the ' .
                $where($cfgauth)));
        }

        return $found;
    }

    // The spec less the optional entries the options leave out, one per set:
    // validating their alternatives is the bulk of a client's construction.
    private static array $given_optspec = [];

    private static function given_optspec(mixed $optspec, mixed $opts): mixed
    {
        $top = self::unused_optional($optspec, $opts);
        $named = self::unused_optional(
            \Voxgig\Struct\Struct::getprop($optspec, 'feature'),
            \Voxgig\Struct\Struct::getprop($opts, 'feature')
        );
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
                $feature = \Voxgig\Struct\Struct::getprop($spec, 'feature');
                foreach ($named as $name) {
                    $feature = \Voxgig\Struct\Struct::delprop($feature, $name);
                }
                // Not Struct::setprop: on an array it calls ctype_digit, which
                // `php -n` lacks where ctype is a shared extension.
                $spec['feature'] = $feature;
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
        $options = $ctx->options ?? [];

        // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
        //
        // `ProjectNameSchema::optspec()` is built from the model:
        // `main.kit.optspec` for the standard options, plus one entry per
        // feature this target carries, taken from that feature's own
        // `config.options` / `config.optspec`. Editing this file to add an
        // option would put it back where it was — one of twenty
        // hand-maintained copies of a schema nothing cross-checked — so add
        // it to the model instead and every ported target validates it.
        //
        // Required explicitly rather than left to the classmap: the generated
        // SDK is exercised (README examples, the compile checks) without a
        // dumped composer autoload.
        require_once __DIR__ . '/../schema.php';
        require_once __DIR__ . '/../core/Context.php';
        require_once __DIR__ . '/Fetcher.php';
        $optspec = ProjectNameSchema::optspec();

        $config = $ctx->config ?? [];
        $cfgopts = isset($config['options']) && is_array($config['options']) ? $config['options'] : [];

        // The secret registry exists BEFORE validation, fed from the raw
        // input, so the constructor's own rejection of a mistyped credential
        // is clean too.
        $block = function (mixed $clean): array {
            return is_object($clean) ? get_object_vars($clean) : (is_array($clean) ? $clean : []);
        };
        $rawclean = $block($options['clean'] ?? null);
        $cfgclean = $block($cfgopts['clean'] ?? null);
        $specclean = $block(\Voxgig\Struct\Struct::getprop($optspec, 'clean'));
        $cleancfg = ProjectNameClean::config(array_merge($specclean, $cfgclean, $rawclean));
        $cleanctx = new ProjectNameContext(['cleancfg' => $cleancfg], null);
        $rawopts = is_object($options) ? get_object_vars($options)
            : (is_array($options) ? $options : []);
        unset($rawopts['clean']);
        ProjectNameClean::add_options($cleanctx, $rawopts);
        foreach ([$cfgclean, $rawclean] as $source) {
            foreach (ProjectNameClean::splitvalues($source['values'] ?? null) as $raw) {
                ProjectNameClean::add($cleanctx, $raw);
            }
        }

        // Merge custom utility overrides.
        //
        // A key naming a real utility member REPLACES it; anything else is
        // attached as a custom extra. This mirrors ts, where the utility is an
        // open object and one setprop does both.
        //
        // Without the replace half this was a no-op: every entry went to
        // `utility->custom`, which nothing reads, so a caller passing
        // `'utility' => ['fetcher' => $myTransport]` - the documented way to
        // script the transport, and the seam the shared feature corpus runs
        // on - was silently ignored while ts and js honoured it.
        //
        // Option keys are camelCase, as ts spells them; members here are
        // snake_case. Converting rather than listing keeps the mapping to one
        // rule, so a utility added later is overridable without touching this.
        $custom_utils = \Voxgig\Struct\Struct::getprop($options, 'utility');
        if ((is_array($custom_utils) || is_object($custom_utils)) && $ctx->utility) {
            $utility = $ctx->utility;
            foreach ((array)$custom_utils as $k => $v) {
                // Public utility names are camelCase and carry no underscore,
                // so an underscore means the caller named something of their
                // own - possibly the INTERNAL spelling of a real member.
                // `make_error` must stay an extension in `custom`; replacing
                // the pipeline function with it (ts, js and go all keep it)
                // would break the error path on the next request, silently.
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

        // Preserve system.fetch before merge/validate.
        $sys_fetch = ProjectNameFetcher::systemFetch($options);

        // Feature INSTANCES supplied at construction (the station adopt path)
        // are consumed by the constructor's feature-add loop straight from the
        // RAW construction options - extend is consumed exactly once, at
        // construction. Strip it here so it never enters the cloned option
        // map: Struct::clone flattens arbitrary objects, and options_map()
        // re-clones $this->options on every request.
        $extended = [];
        foreach (is_array($options['extend'] ?? null) ? $options['extend'] : [] as $ef) {
            if (is_object($ef) && method_exists($ef, 'get_name')) {
                $extended[] = $ef->get_name();
            }
        }
        if (isset($options['extend'])) {
            unset($options['extend']);
        }

        // The station feature's binding handle and caller opts are live
        // values (connect/adopt/st->options() plant them): hold them aside so
        // the clone below cannot flatten them, and reattach after validate.
        $station_handle = null;
        $station_caller = null;
        $station_has_caller = false;
        if (is_array($options['feature']['station'] ?? null)) {
            if (is_object($options['feature']['station']['station'] ?? null)) {
                $station_handle = $options['feature']['station']['station'];
                unset($options['feature']['station']['station']);
            }
            if (array_key_exists('calleropts', $options['feature']['station'])) {
                $station_caller = $options['feature']['station']['calleropts'];
                $station_has_caller = true;
                unset($options['feature']['station']['calleropts']);
            }
        }

        // `auth: null` is the documented way to disable auth outright, and
        // prepareAuth honours it before it ever reads the apikey. It cannot
        // survive validate: depending on the struct port a stored null is
        // either REPLACED by the optspec default - transmitting the
        // credential the caller withheld - or REJECTED outright. Withhold the
        // key for validate, then put the null back. Same fix as ts/js/go
        // makeOptions.
        //
        // Suppliedness cannot be recovered after validate, hence here, and it
        // must tell an ABSENT auth from a present null: array_key_exists
        // rather than isset, which is false for both.
        $authsuppressed = is_array($options)
            && array_key_exists('auth', $options)
            && null === $options['auth'];

        $opts = \Voxgig\Struct\Struct::clone($options);
        $opts = self::to_array_deep($opts);
        if (!is_array($opts)) {
            $opts = [];
        }

        if ($authsuppressed) {
            unset($opts['auth']);
        }

        // Feature add-order. options['feature'] may be given as an ordered LIST
        // of ['name'=>..., 'active'=>..., ...] entries (the list position IS the
        // order in which features are added), or as a ['name'=>[opts]] map.
        // Normalize a list to a map (so merge/validate/init are unchanged) and
        // remember the explicit order; a map defaults to test-first so the
        // `test` mock transport is installed as the base of the wrapper chain.
        $featureorder = [];
        if (isset($opts['feature']) && is_array($opts['feature']) && array_is_list($opts['feature'])) {
            $fmap = [];
            foreach ($opts['feature'] as $entry) {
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
            $opts['feature'] = $fmap;
        }

        $fdefaults = self::feature_defaults($config['feature'] ?? null, $opts['feature'] ?? null);
        if (null !== $fdefaults) {
            $opts['feature'] = $fdefaults;
        }

        $sdkname = \Voxgig\Struct\Struct::getpath($config, 'main.name');
        if (!is_string($sdkname) || $sdkname === '') {
            $sdkname = 'SDK';
        }

        // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
        $scheme = self::auth_scheme($ctx, $cleanctx, is_array($config) ? $config : [],
            $rawopts, $authsuppressed, $sdkname);
        if (is_array($scheme['auth'] ?? null)) {
            $cfgopts['auth'] = $scheme['auth'];
        }

        // Empty [] would be treated as a list and clobber the map under merge;
        // substitute an empty stdClass to preserve map semantics.
        $cfgopts = ProjectNameHelpers::empty_maps($cfgopts, $optspec);
        $opts = ProjectNameHelpers::empty_maps($opts, $optspec);
        $cfgopts_merge = empty($cfgopts) ? new \stdClass() : $cfgopts;
        $opts_merge = empty($opts) ? new \stdClass() : $opts;
        $merged = \Voxgig\Struct\Struct::merge([(object)[], $cfgopts_merge, $opts_merge]);
        try {
            $validated = \Voxgig\Struct\Struct::validate($merged, self::given_optspec($optspec, $merged));
        } catch (\Throwable $err) {
            ProjectNameClean::call($cleanctx, $err);
            throw $err;
        }
        $opts = self::to_array_deep($validated);
        if (!is_array($opts)) {
            $opts = [];
        }

        // Restore the suppression the optspec default would otherwise erase.
        if ($authsuppressed) {
            $opts['auth'] = null;
        }

        // Reattach the station binding handle held aside above (the feature
        // optspec is `$OPEN`, so the extra keys are legal; they were only
        // kept out of the clone/validate round-trip).
        if (null !== $station_handle || $station_has_caller) {
            if (!is_array($opts['feature'] ?? null)) {
                $opts['feature'] = [];
            }
            if (!is_array($opts['feature']['station'] ?? null)) {
                $opts['feature']['station'] = [];
            }
            if (null !== $station_handle) {
                $opts['feature']['station']['station'] = $station_handle;
            }
            if ($station_has_caller) {
                $opts['feature']['station']['calleropts'] = $station_caller;
            }
        }

        // Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
        // Every placeholder must resolve to a non-empty value: from
        // $options['server'] (user), else the config default. A placeholder
        // that resolves to '' is a construction ERROR in live mode — the URL
        // cannot work — but in test mode substitutes the deterministic value
        // "test-<name>" so offline tests need no configuration.
        $testmode =
            \Voxgig\Struct\Struct::getpath($opts, 'test.active') === true
            || \Voxgig\Struct\Struct::getpath($opts, 'feature.test.active') === true;

        // A server named by the caller gives the base URL, unless the caller
        // gave one, and its own variables' defaults.
        $server = $opts['server'] ?? null;
        $given = $rawopts['server'] ?? null;
        if (is_string($given)) {
            $named = null;
            $names = [];
            $servers = \Voxgig\Struct\Struct::getprop($config, 'servers');
            foreach (is_array($servers) ? $servers : [] as $s) {
                $s = is_object($s) ? get_object_vars($s) : $s;
                if (is_array($s) && is_string($s['name'] ?? null)) {
                    $names[] = $s['name'];
                    if (null === $named && $given === $s['name']) {
                        $named = $s;
                    }
                }
            }
            if (null === $named) {
                throw ProjectNameClean::call($cleanctx, $ctx->make_error('server_unknown',
                    $sdkname . ": no server is named '" . $given . "': the API declares " .
                    (empty($names) ? 'none' : implode(', ', $names))));
            }
            $givenbase = $rawopts['base'] ?? null;
            if (!is_string($givenbase) || $givenbase === '') {
                $opts['base'] = $named['url'] ?? null;
            }
            $server = $named['variables'] ?? null;
        }
        $server = is_object($server) ? get_object_vars($server) : (is_array($server) ? $server : []);

        $base = $opts['base'] ?? null;
        if (is_string($base) && strpos($base, '{') !== false) {
            $opts['base'] = preg_replace_callback(
                '/\{([A-Za-z0-9_]+)\}/',
                function ($m) use ($server, $testmode, $sdkname, $base, $cleanctx) {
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
                        throw ProjectNameClean::call($cleanctx, new \InvalidArgumentException(
                            $sdkname . ": the server variable '" . $name . "' is required: " .
                            "the API base URL is '" . $base . "' — pass " .
                            "['server' => ['" . $name . "' => '...']] in the SDK options"));
                    }
                    return $val;
                },
                $base
            );
        }

        // An active feature is one this SDK generates, or one an extend
        // instance carries (station's adopt path): the constructor can add no
        // other.
        $generated = array_map('strval', array_keys(is_array($config['feature'] ?? null)
            ? $config['feature'] : []));
        sort($generated, SORT_STRING);
        $fmap = is_array($opts['feature'] ?? null) ? $opts['feature'] : [];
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
        foreach (is_array($credential) ? $credential : [] as $name) {
            $val = $opts[$name] ?? null;
            if (!is_string($val) || $val === '') {
                $missing[] = $name;
            }
        }
        if (!empty($missing) && !$authsuppressed && !$testmode && !self::secrets_active($opts)) {
            throw ProjectNameClean::call($cleanctx, $ctx->make_error('auth_required',
                $sdkname . ': the API requires a credential: set the ' . implode(' and ', $missing) .
                ' option' . (1 < count($missing) ? 's' : '') . ', or, for a client that calls ' .
                "only endpoints needing no credential, pass 'auth' => null"));
        }

        if (null !== $scheme) {
            if (is_array($opts['auth'] ?? null)) {
                $opts['auth']['scheme'] = $scheme['name'] ?? null;
            }
            if ('hmac' === ($scheme['kind'] ?? null) && !$testmode
                && \Voxgig\Struct\Struct::getpath($opts, 'feature.hmac.active') !== true) {
                $which = in_array('hmac', $generated, true)
                    ? 'is not active: set feature.hmac.active, or' : 'is not in this SDK:';
                throw ProjectNameClean::call($cleanctx, $ctx->make_error('hmac_inactive',
                    $sdkname . ": the auth scheme '" . ($scheme['name'] ?? '') . "' signs every " .
                    'request, and the hmac feature that signs ' . $which .
                    ' choose another scheme with auth.scheme'));
            }
        }

        if ($sys_fetch) {
            if (!is_array($opts['system'] ?? null)) {
                $opts['system'] = [];
            }
            $opts['system']['fetch'] = $sys_fetch;
        }

        // Resolve the feature add-order: an explicit list order (above) wins, and
        // the names it leaves out follow it test-first, then sorted, so the
        // outcome is deterministic and `test` is the base transport of a map.
        {
            $fmap = $opts['feature'] ?? null;
            $names = is_array($fmap)
                ? array_values(array_filter(array_keys($fmap), function ($n) use ($featureorder) {
                    return is_string($n) && !in_array($n, $featureorder, true);
                }))
                : [];
            sort($names, SORT_STRING);
            if (in_array('test', $names, true)) {
                $rest = array_merge(['test'], array_values(array_filter($names, function ($n) {
                    return $n !== 'test';
                })));
            } else {
                $rest = $names;
            }
            // Station special case, mirroring test's: its transport wrap must
            // sit immediately outside the base transport (inside every other
            // transport wrap), so map-form activation hoists it to just after
            // test - or first, when no test entry exists. Without this the
            // sorted default would init station last and wrap OUTSIDE the
            // recording features, turning its wire-truth events into fiction.
            $si = array_search('station', $rest, true);
            if (false !== $si) {
                array_splice($rest, $si, 1);
                $ti = array_search('test', $rest, true);
                array_splice($rest, false === $ti ? 0 : $ti + 1, 0, ['station']);
            }
            $featureorder = array_merge($featureorder, $rest);
        }

        // Again over the merged result: the config's own defaults can carry one.
        $merged = $opts;
        unset($merged['clean']);
        ProjectNameClean::add_options($cleanctx, $merged);

        $opts['__derived__'] = [
            'featureorder' => $featureorder, 'testmode' => $testmode, 'scheme' => $scheme,
        ];

        // Beside the options, not in them: options_map hands them to callers.
        $ctx->cleancfg = $cleancfg;

        return $opts;
    }
}
