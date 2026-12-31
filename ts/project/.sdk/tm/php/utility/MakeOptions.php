<?php
declare(strict_types=1);

// ProjectName SDK utility: make_options

require_once __DIR__ . '/../core/Helpers.php';
require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/Plain.php';
require_once __DIR__ . '/Ring.php';

class ProjectNameMakeOptions
{
    // The options whose names the caller chooses.
    private const NAMED = ['headers', 'params', 'server.variable'];

    private const CLEAN = ['active', 'keys', 'values', 'mask', 'hint', 'min'];

    // The auth options a scheme sets, by the key after `auth.` in each option's id.
    private const SCHEME_AUTH = ['prefix', 'name'];

    // The secrets and station features supply the credential at the transport,
    // after the construction check and the auth step.
    public static function secrets_active(mixed $options): bool
    {
        return ProjectNameOption::secretsActive((object)['options' => $options]);
    }

    // Whether the constructor turns a feature on, asked before there is a table.
    private static function feature_active(array $options, string $name): bool
    {
        return true === ProjectNameOption::featureOption((object)['options' => $options], $name, 'active');
    }

    // A caller's options with those names from any form that holds them, and the
    // records that seed the mock as JSON has them: Struct::clone empties a date.
    private static function named(array $options): array
    {
        foreach (self::NAMED as $id) {
            $names = ProjectNamePlain::sentForm(ProjectNamePlain::nameMap(self::read($options, $id)));
            if (null !== $names) {
                $options = self::with($options, ProjectNameOption::path($id), $names);
            }
        }
        $seeds = ProjectNameOption::featurePath('test', 'entity');
        if (self::present($options, $seeds)) {
            $options = self::with($options, $seeds, ProjectNamePlain::bodyForm(self::walk($options, $seeds)));
        }
        $list = self::read($options, 'feature');
        if (!is_array($list) || !array_is_list($list)) {
            return $options;
        }
        return self::with($options, ProjectNameOption::path('feature'), array_map(static fn (mixed $entry): mixed =>
            is_array($entry) && 'test' === ($entry['name'] ?? null) && isset($entry['entity'])
                ? self::with($entry, 'entity', ProjectNamePlain::bodyForm($entry['entity'])) : $entry, $list));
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

    // Whether a feature starts: its switch may sit outside the feature map.
    private static function starts(string $name, array $dflt, array $layers): bool
    {
        $path = ProjectNameOption::featurePath($name, 'active');
        foreach ($layers as $layer) {
            $given = self::walk($layer, $path);
            if (null !== $given) {
                return true === $given;
            }
        }
        return true === ($dflt['active'] ?? null);
    }

    // The model's options for a feature sit beneath the caller's, key by key: a
    // key the caller sets replaces the default whole, so a list is never merged.
    private static function feature_defaults(mixed $cfgfeature, mixed $feature, array $layers): ?array
    {
        if (null !== $feature && !is_array($feature)) {
            return null;
        }
        $out = $feature ?? [];
        foreach (is_array($cfgfeature) ? $cfgfeature : [] as $name => $fdef) {
            $dflt = is_array($fdef) ? ($fdef['options'] ?? null) : null;
            $given = $out[$name] ?? null;
            if (!is_array($dflt) || (null === $given && !self::starts((string)$name, $dflt, $layers))
                || (null !== $given && !is_array($given))) {
                continue;
            }
            $out[$name] = self::overlay(self::to_array_deep(\Voxgig\Struct\Struct::clone($dflt)), $given ?? []);
        }
        return $out;
    }

    // The over values on base: maps merge at every depth, and anything else, a
    // list among them, replaces what is beneath it.
    private static function overlay(mixed $base, mixed $over): mixed
    {
        // An empty map adds nothing to a map, which has to stay one: an empty array
        // reads as a list below.
        if (self::is_map($base) && (is_array($over) || $over instanceof \stdClass) && [] === (array)$over) {
            return $base;
        }
        if (!self::is_map($base) || !self::is_map($over)) {
            return $over;
        }
        $base = $base instanceof \stdClass ? get_object_vars($base) : $base;
        foreach ($over instanceof \stdClass ? get_object_vars($over) : $over as $key => $val) {
            $base[$key] = self::overlay($base[$key] ?? null, $val);
        }
        return $base;
    }

    // An empty array is taken for a list, and lays nothing over a map.
    private static function is_map(mixed $val): bool
    {
        return $val instanceof \stdClass || (is_array($val) && [] !== $val && !array_is_list($val));
    }

    // The set the caller names, else the server in use's, else the first whose
    // every credential has a value, else the first; and which of those it was.
    private static function auth_set(ProjectNameContext $ctx, ProjectNameContext $cleanctx,
        array $config, mixed $given, array $opts, array $cfgopts, string $sdkname): ?array
    {
        $maps = function (mixed $list): array {
            $list = self::to_array_deep($list);
            return array_values(array_filter(is_array($list) ? $list : [], 'is_array'));
        };
        $sets = $maps($config['sets'] ?? null);
        if (false === self::read($given, 'auth.active') || empty($sets)) {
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
        $name = is_string($asked) && '' !== $asked ? $asked : ($server['set'] ?? $server['scheme'] ?? null);
        if (is_string($name) && '' !== $name) {
            return [self::named_set($ctx, $cleanctx, $sets, $name, $sdkname), 'name'];
        }

        $value = function (mixed $id) use ($opts, $cfgopts): bool {
            if (!is_string($id)) {
                return false;
            }
            $path = ProjectNameOption::path($id);
            $val = self::walk($opts, $path) ?? self::walk($cfgopts, $path);
            return is_string($val) && '' !== $val;
        };
        foreach ($sets as $set) {
            $met = true;
            foreach ($set['scheme'] ?? [] as $scheme) {
                $met = $met && self::scheme_met(is_array($scheme) ? $scheme : [], $value);
            }
            if ($met) {
                return [$set, 'met'];
            }
        }
        return [$sets[0], 'first'];
    }

    // A scheme has what it sends with: every slot's credential, or for a kind
    // that refreshes its token, the token or what refreshes it.
    private static function scheme_met(array $scheme, \Closure $value): bool
    {
        $slot = is_array($scheme['slot'] ?? null) ? $scheme['slot'] : [];
        $kind = $scheme['kind'] ?? null;
        if ('client' === $kind) {
            return $value($slot['token'] ?? null)
                || ($value($slot['id'] ?? null) && $value($slot['secret'] ?? null));
        }
        if ('refresh' === $kind) {
            return $value($slot['token'] ?? null) || $value($slot['refresh'] ?? null);
        }
        foreach ($slot as $id) {
            if (!$value($id)) {
                return false;
            }
        }
        return true;
    }

    // A set by its name, its schemes' names joined by + in any order, else the
    // set a declared scheme, or a kind only one scheme has, is sent alone in.
    private static function named_set(ProjectNameContext $ctx, ProjectNameContext $cleanctx,
        array $sets, string $name, string $sdkname): array
    {
        $key = function (mixed $n): string {
            $parts = explode('+', (string)$n);
            sort($parts, SORT_STRING);
            return implode('+', $parts);
        };
        foreach ($sets as $set) {
            if ($key($name) === $key($set['name'] ?? '')) {
                return $set;
            }
        }

        $kinded = [];
        $declared = false;
        foreach ($sets as $set) {
            foreach ($set['scheme'] ?? [] as $s) {
                if ($name === ($s['kind'] ?? null) && !in_array((string)($s['name'] ?? ''), $kinded, true)) {
                    $kinded[] = (string)($s['name'] ?? '');
                }
                $declared = $declared || $name === ($s['name'] ?? null);
            }
        }
        $scheme = $declared ? $name : (1 === count($kinded) ? $kinded[0] : null);
        $holding = function (array $names) use ($sets): array {
            $out = [];
            foreach ($sets as $set) {
                foreach ($set['scheme'] ?? [] as $s) {
                    if (in_array($s['name'] ?? null, $names, true)) {
                        $out[] = (string)($set['name'] ?? '');
                        break;
                    }
                }
            }
            return $out;
        };

        if (null !== $scheme) {
            foreach ($sets as $set) {
                $only = $set['scheme'] ?? [];
                if (1 === count($only) && $scheme === ($only[0]['name'] ?? null)) {
                    return $set;
                }
            }
            $sending = $holding([$scheme]);
            throw ProjectNameClean::call($cleanctx, $ctx->make_error('scheme_unknown',
                $sdkname . ": no set sends the auth scheme '" . $scheme . "' alone: name " .
                (1 === count($sending) ? 'the set ' : 'one of the sets ') .
                implode(', ', array_map(fn ($n) => "'" . $n . "'", $sending))));
        }

        if (1 < count($kinded)) {
            throw ProjectNameClean::call($cleanctx, $ctx->make_error('scheme_ambiguous',
                $sdkname . ': the API declares ' . count($kinded) . " '" . $name .
                "' schemes: name one of " . implode(', ', $holding($kinded))));
        }

        $names = array_values(array_filter(array_map(fn ($set) => (string)($set['name'] ?? ''), $sets),
            fn ($n) => '' !== $n));
        throw ProjectNameClean::call($cleanctx, $ctx->make_error('scheme_unknown',
            $sdkname . ": no auth scheme is named '" . $name . "': the API declares " .
            (empty($names) ? 'none' : implode(', ', $names))));
    }

    // The chosen set's exchange in the feature's options, where the model's hold
    // the primary's. A key bound to an option of its own goes to that option.
    private static function set_exchange(array $config, array $cfgopts, array $set): array
    {
        $scheme = null;
        $exchange = null;
        foreach ($set['scheme'] ?? [] as $s) {
            if (self::is_map($s['exchange'] ?? null)) {
                $scheme = self::to_array_deep($s);
                $exchange = $scheme['exchange'];
                break;
            }
        }
        $fopts = self::to_array_deep($config['feature']['secrets']['options'] ?? null);
        if (null === $exchange || !self::is_map($fopts)) {
            return [$config, $cfgopts];
        }
        $block = ProjectNameOption::featurePath('secrets', 'exchange');
        $own = [];
        $slot = is_array($scheme['slot'] ?? null) ? $scheme['slot'] : [];
        foreach ($exchange as $key => $val) {
            $bound = 'scope' === $key ? ($slot['scope'] ?? null) : null;
            $at = is_string($bound) ? ProjectNameOption::path($bound)
                : ProjectNameOption::featurePath('secrets', 'exchange.' . $key);
            if ($block . '.' . $key === $at) {
                $own[$key] = $val;
            } else {
                self::place($cfgopts, $at, $val);
            }
        }
        $given = $fopts['exchange'] ?? [];
        $fopts['exchange'] = self::overlay(is_array($given) ? $given : [], $own);
        $config['feature']['secrets']['options'] = $fopts;
        return [$config, $cfgopts];
    }

    // A copy of the config's options with the primary's auth options replaced by
    // the scheme's, each at its option's path.
    private static function scheme_auth(array $cfgopts, array $auth): array
    {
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

    private static function refuse_circular(ProjectNameContext $ctx, string $sdkname, ?string $at): void
    {
        if (null !== $at) {
            throw $ctx->make_error('options_invalid',
                "{$sdkname}: the {$at} option is " . ProjectNameLoop::TEXT);
        }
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

        self::refuse_circular($ctx, $sdkname, ProjectNameRing::at($options, false));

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

        $options = self::named($options);
        self::refuse_circular($ctx, $sdkname, ProjectNameRing::at($options));
        $given = $options;
        $opts = self::to_array_deep(\Voxgig\Struct\Struct::clone($options));
        if (!is_array($opts)) {
            $opts = [];
        }

        // Registered BEFORE validation, so refusing a mistyped credential is
        // clean too. A setting of another type than its default's is left to
        // validation to refuse.
        $cleandefaults = ProjectNameClean::defaults();
        $cleanopts = $cleandefaults;
        foreach ([$cfgopts, $opts] as $layer) {
            foreach ($cleandefaults as $key => $dflt) {
                $val = self::read($layer, 'clean.' . $key);
                if (null !== $val && ProjectNameOption::kindOf($val) === ProjectNameOption::kindOf($dflt)) {
                    $cleanopts[$key] = $val;
                }
            }
        }
        $cleancfg = ProjectNameClean::config($cleanopts);
        $cleanctx = new ProjectNameContext(['cleancfg' => $cleancfg], null);
        self::add_settings($cleanctx, $opts);
        foreach ([self::read($cfgopts, 'clean.values'), self::read($opts, 'clean.values')] as $values) {
            foreach (ProjectNameClean::clean_values($values) as $raw) {
                ProjectNameClean::add($cleanctx, $raw);
            }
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

        // Refused before validation: an option in a former form, at a former
        // path, retired, or a credential no scheme reads, saying why.
        $refused = ProjectNameOption::refusedOption($opts);
        if (null !== $refused) {
            throw ProjectNameClean::call($cleanctx, $ctx->make_error($refused['code'],
                $sdkname . ': the ' . $refused['at'] . ' option ' . $refused['text']));
        }

        // Either switch puts the client in test mode; the mock transport is on
        // unless the caller switched the feature off itself.
        $testpath = ProjectNameOption::featurePath('test', 'active');
        if (true === self::read($opts, 'test.active') && isset($config['feature']['test'])
            && !self::present($opts, $testpath)) {
            self::place($opts, $testpath, true);
        }

        // The chosen set's auth options and exchange sit beneath the caller's, as
        // the primary's do. A set of several schemes places each where the API
        // declares it.
        $config = is_array($config) ? $config : [];
        $chosen = self::auth_set($ctx, $cleanctx, $config, $given, $opts, $cfgopts, $sdkname);
        $set = $chosen[0] ?? null;
        if (null !== $set) {
            $schemes = is_array($set['scheme'] ?? null) ? $set['scheme'] : [];
            $lone = 1 === count($schemes) ? $schemes[0] : null;
            $placed = null;
            foreach (null === $lone ? self::SCHEME_AUTH : [] as $key) {
                $val = self::read($given, 'auth.' . $key);
                if (null === $placed && null !== $val && '' !== $val) {
                    $placed = $key;
                }
            }
            if (null !== $placed) {
                throw ProjectNameClean::call($cleanctx, $ctx->make_error('set_placement',
                    $sdkname . ": the auth set '" . ($set['name'] ?? '') . "' places each of its " .
                    'schemes where the API declares it, so it takes no ' .
                    ProjectNameOption::path('auth.' . $placed) . ' option'));
            }
            $secretname = self::walk($opts, ProjectNameOption::featurePath('secrets', 'name'));
            if (null === $lone && isset($config['feature']['secrets']) && is_string($secretname)
                && '' !== $secretname) {
                throw ProjectNameClean::call($cleanctx, $ctx->make_error('secrets_name',
                    $sdkname . ": the auth set '" . ($set['name'] ?? '') . "' asks the secrets feature " .
                    "for each of its credentials by its option's id, so it takes no " .
                    ProjectNameOption::featurePath('secrets', 'name') . ' option'));
            }
            if (null === $lone || is_array($lone['auth'] ?? null)) {
                $cfgopts = self::scheme_auth($cfgopts, is_array($lone['auth'] ?? null) ? $lone['auth'] : []);
            }
            [$config, $cfgopts] = self::set_exchange($config, $cfgopts, $set);
        }

        $fdefaults = self::feature_defaults($config['feature'] ?? null, self::walk($opts, $fpath),
            [$opts, $cfgopts]);
        if (null !== $fdefaults) {
            self::place($opts, $fpath, $fdefaults);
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

        // A header of the caller's replaces the default of its name in any case.
        $defaults = self::read($cfgopts, 'headers');
        $own = self::read($opts, 'headers');
        if (is_array($defaults) && is_array($own)) {
            ProjectNamePrepareHeaders::dropHeaders($defaults,
                array_map(static fn($name) => strtolower((string)$name), array_keys($own)));
            self::place($cfgopts, ProjectNameOption::path('headers'), $defaults);
        }

        $merged = self::overlay($cfgopts, $opts);
        $merged = is_array($merged) ? $merged : [];
        foreach (self::typed() as $entry) {
            if (!self::present($merged, $entry['path'])) {
                self::place($merged, $entry['path'], $entry['default']);
            }
        }
        self::add_secrets($cleanctx, $merged);
        // The config, the defaults and the caller write an empty map as [].
        $merged = ProjectNameHelpers::empty_maps($merged, $optspec);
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

        foreach ($held as $path => $val) {
            self::place($opts, $path, $val);
        }

        $authoff = false === self::read($opts, 'auth.active');

        $testmode = true === self::read($opts, 'test.active')
            || true === self::read($opts, 'feature.test.active');

        foreach ($testmode ? [] : ProjectNameSchema::option() as $entry) {
            $val = self::walk($opts, $entry['path']);
            // A feature's option is required only where that feature is active.
            if (true === $entry['required'] && (null === $val || '' === $val)
                && (!isset($entry['feature']) || self::feature_active($opts, $entry['feature']))) {
                throw ProjectNameClean::call($cleanctx, $ctx->make_error('option_required',
                    $sdkname . ': the ' . $entry['path'] . ' option is required'));
            }
        }

        // A server named by the caller gives the base URL, unless the caller
        // gave one, and its variables' defaults, beneath the caller's.
        $named = self::read($given, 'server.name');
        $givenbase = self::read($given, 'base');
        $variables = self::read($opts, 'server.variable');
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
            $own = self::to_array_deep($found['variables'] ?? null);
            $caller = self::read($given, 'server.variable');
            $variables = self::overlay(is_array($own) ? $own : [],
                self::to_array_deep(null === $caller ? [] : $caller));
            self::place($opts, ProjectNameOption::path('server.variable'), $variables);
        }
        $variables = is_object($variables) ? get_object_vars($variables)
            : (is_array($variables) ? $variables : []);

        // Each placeholder of a templated base URL takes its server variable;
        // one left empty is refused, unless the client is in test mode, where
        // it reads "test-<name>".
        $base = self::read($opts, 'base');
        if (is_string($base) && strpos($base, '{') !== false) {
            $vpath = ProjectNameOption::path('server.variable');
            self::place($opts, ProjectNameOption::path('base'), preg_replace_callback(
                '/\{([A-Za-z0-9_]+)\}/',
                function ($m) use ($ctx, $variables, $testmode, $sdkname, $base, $cleanctx, $vpath) {
                    $name = $m[1];
                    $val = $variables[$name] ?? '';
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
                            self::passed($vpath, '{ ' . $name . ": '...' }") . ' in the SDK options'));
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

        // Where the project requires its credential, a client is refused without
        // the chosen set's, unless auth is off, the client is in test mode, or the
        // secrets or station feature supplies it later. With none chosen, every set
        // is named.
        $required = array_values(array_filter(is_array($config['sets'] ?? null) ? $config['sets'] : [],
            fn ($s) => is_array($s) && is_array($s['credential'] ?? null) && [] !== $s['credential']));
        $credential = null !== $set
            ? array_map(fn ($id) => ProjectNameOption::path((string)$id),
                is_array($set['credential'] ?? null) ? $set['credential'] : [])
            : \Voxgig\Struct\Struct::getprop($config, 'credential');
        $missing = [];
        foreach (is_array($credential) ? $credential : [] as $path) {
            $val = self::walk($opts, (string)$path);
            if (!is_string($val) || $val === '') {
                $missing[] = $path;
            }
        }
        if (!empty($missing) && !$authoff && !$testmode && !self::secrets_active($opts)) {
            $words = 'first' === ($chosen[1] ?? null) && 1 < count($required)
                ? 'set ' . implode(', or ', array_map(fn ($s) => implode(' and ', array_map(
                    fn ($id) => '`' . ProjectNameOption::path((string)$id) . '`', $s['credential'])), $required))
                : 'set the ' . implode(' and ', $missing) . ' option' . (1 < count($missing) ? 's' : '');
            throw ProjectNameClean::call($cleanctx, $ctx->make_error('auth_required',
                $sdkname . ': the API requires a credential: ' . $words . ', or, for a client that ' .
                'calls only endpoints needing no credential, set ' . ProjectNameOption::path('auth.active') .
                ' to false'));
        }

        if (null !== $set && !$authoff) {
            self::place($opts, ProjectNameOption::path('auth.scheme'), $set['name'] ?? null);
            $signs = null;
            foreach (is_array($set['scheme'] ?? null) ? $set['scheme'] : [] as $s) {
                $signs = $signs ?? ('hmac' === ($s['kind'] ?? null) ? $s : null);
            }
            if ([] !== ($set['credential'] ?? []) && null !== $signs && !$testmode
                && true !== self::read($opts, 'feature.hmac.active')) {
                $which = in_array('hmac', $generated, true)
                    ? 'is not active: set ' . ProjectNameOption::featurePath('hmac', 'active') . ', or'
                    : 'is not in this SDK:';
                throw ProjectNameClean::call($cleanctx, $ctx->make_error('hmac_inactive',
                    $sdkname . ": the auth scheme '" . ($signs['name'] ?? '') . "' signs every " .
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

        // Beside the options, not in them: $client->options hands them to callers.
        $ctx->cleancfg = $cleancfg;

        // Again over the merged result: the config's own defaults can carry one.
        self::add_settings($cleanctx, $opts);

        // Last, once the options are final: each is read here, once, by its path.
        $ctx->optable = ProjectNameOption::makeOptionTable($opts, [
            'featureorder' => $featureorder,
            'testmode' => $testmode,
            'set' => null === $set || $authoff ? null : $set,
            'allowmethod' => ProjectNameOption::allowSet(self::read($opts, 'allow.method')),
            'allowop' => ProjectNameOption::allowSet(self::read($opts, 'allow.op')),
            'server' => ['base' => is_string($givenbase) && '' !== $givenbase,
                'variable' => self::to_array_deep(self::ownVariables($given))],
        ]);
        if (null !== $xentry && true === $xentry['active']) {
            $ctx->optable[$xentry['slot']] = $extend;
        }

        return $opts;
    }

    // The caller's own variables, else the option's own default; never the base URL's.
    private static function ownVariables(mixed $given): mixed
    {
        $own = self::read($given, 'server.variable');
        $entry = ProjectNameOption::entry('server.variable');
        return null === $own && true === ($entry['active'] ?? null) ? ($entry['default'] ?? null) : $own;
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

    // Sets a value at a path, making the maps absent on the way. A value on the
    // way that is not a map is left for validation to refuse.
    private static function place(mixed &$node, string $path, mixed $value): void
    {
        $keys = explode('.', $path);
        $last = array_pop($keys);
        $at = &$node;
        foreach ($keys as $key) {
            if (!is_array($at)) {
                $at = [];
            }
            $next = $at[$key] ?? null;
            if (null === $next || $next instanceof \stdClass) {
                $at[$key] = (array)($next ?? []);
            } elseif (!is_array($next) || ([] !== $next && array_is_list($next))) {
                return;
            }
            $at = &$at[$key];
        }
        if (!is_array($at)) {
            $at = [];
        }
        $at[$last] = $value;
    }

    // A copy of the map with another value at a path it holds; the given map is
    // untouched, a member the caller holds by reference too.
    private static function with(mixed $node, string $path, mixed $value): array
    {
        $keys = explode('.', $path, 2);
        $node = is_object($node) ? get_object_vars($node) : $node;
        return array_replace($node, [$keys[0] => isset($keys[1])
            ? self::with($node[$keys[0]], $keys[1], $value) : $value]);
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

    // A credential is one by its record, wherever the model moves it.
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

    // A value as a caller passes it at a path: `{ a: { b: value } }`.
    private static function passed(string $path, string $value): string
    {
        foreach (array_reverse(explode('.', $path)) as $key) {
            $value = '{ ' . $key . ': ' . $value . ' }';
        }
        return $value;
    }

    // The options whose type the spec cannot default: lists and integers.
    private static function typed(): array
    {
        return array_values(array_filter(ProjectNameSchema::option(),
            fn (array $entry): bool => true === $entry['active'] && array_key_exists('default', $entry)));
    }
}
