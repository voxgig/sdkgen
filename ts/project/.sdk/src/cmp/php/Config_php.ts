
import * as Path from 'node:path'


import {
  Content,
  File,
  Fragment,
  Line,
  cmp,
  configDefinition,
  configPlaced,
  configReprSetting,
  each,
  isConfigData,
  rawStringLiteral,
  targetFeatures,
  templateSafe,
  JSON_LANG,
} from '@voxgig/sdkgen'


import {
  KIT,
  Model,
  getModelPath,
  nom,
} from '@voxgig/apidef'


import {
  formatPhpArray,
} from './utility_php'

import { LANG } from './Language_php'


// A sekreto provider is a function of its plugins namespace; a plugin of the
// SDK's own is a `Class::method`, named for the project as its templates are.
function phpPluginCall(sym: string, Name: string): string {
  return sym.includes('::') ? '\\' + sym.replace(/^ProjectName/, Name) + '()' :
    '\\Voxgig\\Sekreto\\Plugins\\' + sym + '()'
}


function phpPlugins(model: any, feature: any) {
  const defs: Record<string, { paths: string[], syms: string[] }> = {}
  let declared = false

  each(feature, (f: any) => {
    const all = getModelPath(model, `main.${KIT}.feature.${f.name}.plugin`,
      { required: false, only_active: false }) || {}

    if (0 < Object.keys(all).length) {
      declared = true
    }

    const paths: Record<string, true> = {}
    const syms: string[] = []

    each(f.plugin, (plugin: any) => {
      if (false === plugin.active || null == plugin.active) return

      for (const [sym, one] of Object.entries(plugin.def?.php || {})) {
        paths[String(one)] = true
        syms.push(sym)
      }
    })

    if (0 < syms.length) {
      defs[f.name] = { paths: Object.keys(paths).sort(), syms: syms.sort() }
    }
  })

  return { defs, declared }
}


const Config = cmp(async function Config(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const feature = targetFeatures(model, target)

  const headers = getModelPath(model, `main.${KIT}.config.headers`) || {}

  const { def: configDef, json } = configDefinition(model, target.name)
  const configJson = templateSafe(JSON_LANG, json)
  const asData = isConfigData(configJson, configReprSetting(model)) ||
    configPlaced(model, target.name)

  const auth = configDef.options.auth
  const server = configDef.options.server
  const baseUrl = configDef.options.base

  const phps = (s: string) => JSON.stringify(s).replace(/\$/g, '\\$')
  const serverBlock = null == server ? '' :
    '                "server" => [\n' +
    Object.entries(server).map(([name, dflt]: [string, any]) => `                    ${phps(name)} => ${phps(dflt)},\n`).join('') +
    '                ],\n'

  const authBlock = null != auth
    ? `                "auth" => [
                    "prefix" => "${auth.prefix}",${auth.basic ? `
                    "basic" => true,` : ''}${null == auth.in ? '' : `
                    "in" => ${phps(auth.in)},`}${null == auth.name ? '' : `
                    "name" => ${phps(auth.name)},`}
                ],\n`
    : ''

  const { defs: pluginDefs, declared: pluginDeclared } = phpPlugins(model, feature)
  const pluginFeatures = Object.keys(pluginDefs).sort()

  const featurePluginsBlock = !pluginDeclared ? '' : `
    /**
     * The sekreto plugin DEFINITIONS the model selected per feature, from
     * the files the catalogue's active \`plugin.def\` entries declare.
     * Handed to each feature (secrets builds its Sekreto with them): a
     * provider kind not listed here is unknown to this SDK.
     *
     * A method rather than a constant: a definition holds closures, and PHP
     * has no constant that can. The requires are INSIDE it, so a plugin
     * file is read only when a feature asks for its definitions.
     */
    public static function feature_plugins(string $name): array
    {
` + (0 === pluginFeatures.length ? '' : `        switch ($name) {
` + pluginFeatures.map((fname: string) => `            case "${fname}":
` + pluginDefs[fname].paths.map(
    (one: string) => `                require_once __DIR__ . '/${one}';\n`).join('') +
`                return [
` + pluginDefs[fname].syms.map(
    (sym: string) => `                    ${phpPluginCall(sym, model.const.Name)},\n`).join('') +
`                ];
`).join('') + `        }

`) + `        return [];
    }
`

  File({ name: 'config.' + target.ext }, () => {

    Content(`<?php
declare(strict_types=1);

// ${model.const.Name} SDK configuration

class ${model.const.Name}Config
{
    /** @var array<string,mixed>|null */
    private static ?array $shared_config = null;

    /**
     * Return the process-wide config, built once on first use. The SDK reads
     * the config on every request and never writes to it, so one instance is
     * shared by every client rather than rebuilt per client.
     *
     * PHP arrays are copy-on-write, so callers that do mutate the result get
     * their own copy and cannot disturb the shared one.
     */
    public static function shared_config(): array
    {
        if (self::$shared_config === null) {
            self::$shared_config = self::make_config();
        }
        return self::$shared_config;
    }

`)

    if (asData) {
      Content(`    /**
     * THE API MODEL, EMBEDDED AS DATA (sdkgen rung L1).
     *
     * Emitted only above a size threshold, or when \`main.kit.config.repr\`
     * pins it: for a small model the array literal is smaller and far easier
     * to read when debugging.
     */
    private const CONFIG_DATA = ${rawStringLiteral(configJson)};

    /**
     * Decoded JSON in the shape the literal branch produces: every map
     * becomes an array, including an empty one.
     */
    private static function config_decode(mixed $v): mixed
    {
        if ($v instanceof \\stdClass) {
            $out = [];
            foreach (get_object_vars($v) as $k => $c) {
                $out[$k] = self::config_decode($c);
            }
            return $out;
        }
        if (is_array($v)) {
            return array_map([self::class, 'config_decode'], $v);
        }
        return $v;
    }

    /**
     * Parse a fresh, fully materialised config array. Every call re-parses,
     * so prefer shared_config unless you need a private copy.
     */
    public static function make_config(): array
    {
        /** @var array<string,mixed> $out */
        $out = self::config_decode(json_decode(self::CONFIG_DATA));

        // The two map-shape exceptions the literal branch makes by hand.
        if (count($out["entity"]) === 0) {
            $out["entity"] = (object)[];
        }
        if (count($out["options"]["entity"]) === 0) {
            $out["options"]["entity"] = (object)[];
        }
        return $out;
    }
`)
    }
    else {

    // Identity beyond the camel Name: values from configDefinition's def, not
    // re-derived here, so the literal rep and the data rep cannot disagree on
    // identity (the slug is CARRIED, never derived from the camel name -
    // station's descriptor reads all three; mirrors cmp/ts's #MainMeta).
    Content(`    /**
     * Build a fresh, fully materialised config array. Every call rebuilds the
     * whole structure, so prefer shared_config unless you need a private copy.
     */
    public static function make_config(): array
    {
        return [
            "main" => [
                "name" => "${model.const.Name}",
                "slug" => ${phps(configDef.main.slug)},
                "version" => ${phps(configDef.main.version)},
                "target" => ${phps(configDef.main.target)},
            ],
            "feature" => [
`)

    each(feature, (f: any) => {
      // From configDefinition's def, not f.config, so the literal carries
      // the feature's `transport` role (station design §8.4) beside its
      // options and cannot drift from the data rep.
      const fconfig = configDef.feature[f.name] || {}
      Content(`                "${f.name}" => ${formatPhpArray(fconfig, 4)},
`)
    })

    const entityIsEmpty = Object.keys(entity || {}).length === 0
    if (entityIsEmpty) {
      Content(`            ],
            "options" => [
                "base" => "${baseUrl}",
${serverBlock}${authBlock}                "headers" => ${formatPhpArray(headers, 4)},
                "entity" => (object)[],
            ],
            "entity" => (object)[],
${constructEntries(configDef)}        ];
`)
    } else {
    Content(`            ],
            "options" => [
                "base" => "${baseUrl}",
${serverBlock}${authBlock}                "headers" => ${formatPhpArray(headers, 4)},
                "entity" => [
`)

    each(entity, (entity: any) => {
      Content(`                    "${entity.name}" => (object)[],
`)
    })

    Content(`                ],
            ],
            "entity" => ${formatPhpArray(
configDef.entity, 3).replace(/\${2,}/g, (run: string) => `' . "${templateSafe(LANG, run)}" . '`)},
${constructEntries(configDef)}        ];
`)
    }

    Content(`    }
`)
    }

    Content(`
${featurePluginsBlock}
    public static function make_feature(string $name)
    {
        require_once __DIR__ . '/features.php';
        return ${model.const.Name}Features::make_feature($name);
    }
}
`)
  })
})



// The servers a caller names, the options a client is refused without, the
// options that set its credential, and the security schemes it can choose
// between.
function constructEntries(configDef: any): string {
  return (null == configDef.servers ? '' :
    `            "servers" => ${templateSafe(LANG, formatPhpArray(configDef.servers, 3))},\n`) +
    (null == configDef.credential ? '' :
      `            "credential" => ${formatPhpArray(configDef.credential, 3)},\n`) +
    (null == configDef.needs ? '' :
      `            "needs" => ${formatPhpArray(configDef.needs, 3)},\n`) +
    (null == configDef.schemes ? '' :
      `            "schemes" => ${templateSafe(LANG, formatPhpArray(configDef.schemes, 3))},\n`)
}


export {
  Config
}
