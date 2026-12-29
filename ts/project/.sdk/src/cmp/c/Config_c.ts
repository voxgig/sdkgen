
import {
  Content,
  File,
  Folder,
  cmp,
  configDefinition,
  configPlaced,
  configReprSetting,
  each,
  isConfigData,
  targetFeatures,
  templateSafe,
  JSON_LANG,
} from '@voxgig/sdkgen'


import {
  KIT,
  Model,
  getModelPath,
} from '@voxgig/apidef'


import {
  cStringLiteral,
  formatCValue,
} from './utility_c'

import { LANG } from './Language_c'


function pluginDefinitions(model: Model, target: any):
  Record<string, { syms: string[], groups: number }> {
  const out: Record<string, { syms: string[], groups: number }> = {}
  const feature = targetFeatures(model, target)

  each(feature, (f: any) => {
    const declared = getModelPath(model,
      `main.${KIT}.feature.${f.name}.plugin`,
      { required: false, only_active: false }) || {}
    if (0 === Object.keys(declared).length) return

    const syms = new Set<string>()
    let groups = 0
    each(declared, (plugin: any) => {
      // Filter on `active` HERE rather than trusting the feature object to
      // arrive filtered (Config_go's note): getting this wrong names a
      // constructor for a file the trim just deleted.
      if (true !== plugin.active) return
      const defs = Object.keys(plugin.def?.[target.name] || {})
      if (0 < defs.length) groups++
      for (const sym of defs) syms.add(sym)
    })

    out[f.name] = { syms: Array.from(syms).sort(), groups }
  })

  return out
}


// A feature whose plugins are its own C files: the build compiles the
// plugin folders that shipped, and the table names their objects.
function FeatureTable(fname: string, syms: string[]) {
  File({ name: 'kinds.mk' }, () => {
    Content(`# Generated beside kinds.c: what the \`${fname}\` feature needs from the
# build, read by the Makefile through \`-include $(wildcard feature/*/kinds.mk)\`.
# Do not hand-edit - change the model and regenerate.

FEATURE_SRCS += $(wildcard feature/${fname}/plugin/*/*.c)
FEATURE_TEST_SRCS += $(wildcard tests/feature/${fname}/*.c)
`)
  })

  File({ name: 'kinds.c' }, () => {
    Content(`// Generated: the plugin objects the model selected for the \`${fname}\`
// feature, read back by core/config.c's feature_plugins("${fname}", &n).
// Do not hand-edit - change the model's plugins and regenerate.

#include "sdk.h"

#include <stddef.h>

${syms.map((sym: string) => `void* ${sym}(void);
`).join('')}
${0 === syms.length ?
`void** ${fname}_plugins(size_t* n) {
  *n = 0;
  return NULL;
}
` :
`static void* ${fname.toUpperCase()}_PLUGINS[${syms.length}];

void** ${fname}_plugins(size_t* n) {
${syms.map((sym: string, i: number) => `  ${fname.toUpperCase()}_PLUGINS[${i}] = ${sym}();
`).join('')}  *n = ${syms.length};
  return ${fname.toUpperCase()}_PLUGINS;
}
`}`)
  })
}


const FeaturePlugins = cmp(async function FeaturePlugins(props: any) {
  const ctx$ = props.ctx$
  const target = props.target
  const model: Model = ctx$.model

  const defs = pluginDefinitions(model, target)
  if (0 === Object.keys(defs).length) return

  Folder({ name: 'feature' }, () => {
    for (const fname of Object.keys(defs).sort()) {
      const { syms, groups } = defs[fname]

      Folder({ name: fname }, () => {
        if ('secrets' !== fname) {
          FeatureTable(fname, syms)
          return
        }

        File({ name: 'kinds.mk' }, () => {
          Content(`# Generated beside kinds.c: what the \`${fname}\` feature needs from the
# build, read by the Makefile through \`-include $(wildcard feature/*/kinds.mk)\`.
# Without this file none of the feature's vendored payload is compiled or
# linked. Do not hand-edit - change the model and regenerate.

# The vendored cores every chain needs (sekreto and the voxgig/plugin host it
# is built on), and the feature's gated suite.
FEATURE_SRCS += $(wildcard feature/${fname}/sekreto/*.c feature/${fname}/plugin/*.c)
FEATURE_TEST_SRCS += $(wildcard tests/feature/${fname}/*.c)
`)
          if (0 === groups) {
            Content(`
# No plugin group is active: the plugin layer (the kinds, the socket HTTP
# client and its OpenSSL binding, the encoders, the clock and the
# child-process launcher) is on disk but NOT compiled, and this feature adds
# nothing to LDLIBS. A chain of built-ins needs none of it.
`)
          }
          else {
            Content(`
# A plugin group is active: the selected kinds and the five shared helpers
# they call (the socket HTTP client and its OpenSSL binding, the encoders,
# the clock and the child-process launcher), with the external library they
# bring - OpenSSL for the vault kinds' TLS. All of it needs the headers of a
# Unix system, so a build on Windows holds the four built-in kinds alone.
ifneq ($(OS),Windows_NT)
FEATURE_SRCS += $(wildcard feature/${fname}/plugins/*.c)
LDLIBS += -lssl -lcrypto
endif
`)
          }
        })

        File({ name: 'kinds.c' }, () => {
          Content(`// Generated: the plugin definitions the model selected for the \`${fname}\`
// feature's provider chain (the c peer of go's core.FeaturePlugins), read
// back by core/config.c's feature_plugins("${fname}", &n).
//
// GENERATED beside kinds.mk, the build wiring tm/c/Makefile includes. Do
// not hand-edit - change the model's plugin groups and regenerate.

#include "sdk.h"

#include "sekreto.h"

#include <stddef.h>
#include <stdlib.h>
#include <string.h>

// One prototype per selected kind: the \`Definition *(void)\` constructor
// its vendored file defines (plugins/sekretoplugins.h declares all ten;
// naming only these keeps the link line the boundary upstream intends).
${syms.map((sym: string) => `Definition* ${sym}(void);
`).join('')}
${0 === syms.length ?
`// No plugin group is active: the chain can name the four built-in kinds
// (env, memory, dotenv, file) and a custom provider, and nothing else.
void** ${fname}_plugins(size_t* n) {
  *n = 0;
  return NULL;
}
` :
`#if defined(_WIN32)
// Windows builds none of them (see kinds.mk): a chain there can name the four
// built-in kinds (env, memory, dotenv, file) and a custom provider.
void** ${fname}_plugins(size_t* n) {
  *n = 0;
  return NULL;
}
#else
static void* ${fname.toUpperCase()}_KINDS[${syms.length}];

void** ${fname}_plugins(size_t* n) {
${syms.map((sym: string, i: number) => `  ${fname.toUpperCase()}_KINDS[${i}] = ${sym}();
`).join('')}  *n = ${syms.length};
  return ${fname.toUpperCase()}_KINDS;
}
#endif
`}`)
        })
      })
    }
  })
})


// core/config.c: make_config() builds the embedded API model as a Value;
// make_feature(name) is the N-feature-safe factory the client uses to
// instantiate features named in the options (mirrors Config_rust).
const Config = cmp(async function Config(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  // Gated by the applicability tags, so this target never imports or
  // registers a feature it has no source for. One rule, one place:
  // helpers/applicability.
  const feature = targetFeatures(model, target)

  const headers = getModelPath(model, `main.${KIT}.config.headers`) || {}

  const { def: configDef, json } = configDefinition(model, target.name)
  const configJson = templateSafe(JSON_LANG, json)
  const asData = isConfigData(configJson, configReprSetting(model)) ||
    configPlaced(model, target.name)

  // The feature block comes from configDefinition's def, not from f.config,
  // so the literal carries each feature's `transport` role (station design
  // §8.4) beside its options and cannot drift from the data rep.
  const featureConfig: any = {}
  each(feature, (f: any) => {
    featureConfig[f.name] = configDef.feature[f.name] || {}
  })

  const options: any = {
    base: configDef.options.base,
    headers,
  }
  // The declared defaults make_options fills a templated base URL from, as
  // the data rep carries them.
  if (null != configDef.options.server) {
    options.server = configDef.options.server
  }
  if (null != configDef.options.auth) {
    options.auth = configDef.options.auth
  }

  const entityConfig = configDef.entity

  const config = {
    // main from configDefinition's def, not re-derived here, so the literal
    // rep and the data rep cannot disagree on identity (the Config_ts
    // #MainMeta discipline): name plus slug/version/target.
    main: configDef.main,
    feature: featureConfig,
    options,
    entity: entityConfig,
    // The servers a caller names, the options a client is refused without,
    // the options that set its credential, the schemes it may choose among,
    // and the sets of schemes it sends together.
    ...(null == configDef.servers ? {} : { servers: configDef.servers }),
    ...(null == configDef.credential ? {} : { credential: configDef.credential }),
    ...(null == configDef.needs ? {} : { needs: configDef.needs }),
    ...(null == configDef.schemes ? {} : { schemes: configDef.schemes }),
    ...(null == configDef.sets ? {} : { sets: configDef.sets }),
  }

  File({ name: 'config.c' }, () => {

    if (asData) {
      Content(`// Generated API configuration (mirrors core/config.go).

#include "scope.h"
#include "api.h"

#include <string.h>

// THE API MODEL, EMBEDDED AS DATA (sdkgen rung L1).
//
// Emitted only above a size threshold, or when \`main.kit.config.repr\` pins
// it: for a small model the cmap() literal is smaller and far easier to read
// when debugging.
static const char CONFIG_DATA[] =
${cStringLiteral(configJson)};

voxgig_value* make_config(void) {
  v_scope step;
  scope_step(&step);
  return scope_out(&step, json_parse(CONFIG_DATA), NULL);
}

// SHARED CONFIG (sdkgen rung L2).
//
// The SDK reads the config on every request and never writes to it, so one
// instance is shared by every client rather than rebuilt per client. Above the
// size threshold make_config re-parses the whole embedded JSON, so this is the
// difference between parsing the model once and once per client.
//
// Pinned, so no client frees it: it lives for the life of the process, like
// any other program-lifetime singleton.
static voxgig_value* _Atomic shared_config_val = NULL;

// The process-wide config, built once on first use.
//
// The returned value is SHARED: treat it as read-only. Callers that need to
// mutate should use make_config, which always returns a fresh copy.
voxgig_value* shared_config(void) {
  if (NULL == shared_config_val) {
    shared_config_val = v_pin(make_config());
  }
  return shared_config_val;
}
`)
    }
    else {

    Content(`// Generated API configuration (mirrors core/config.go).

#include "scope.h"
#include "api.h"

#include <string.h>

voxgig_value* make_config(void) {
  v_scope step;
  scope_step(&step);
  voxgig_value* config = ${templateSafe(LANG, formatCValue(config, 1))};
  return scope_out(&step, config, NULL);
}

// SHARED CONFIG (sdkgen rung L2).
//
// The SDK reads the config on every request and never writes to it, so one
// instance is shared by every client rather than rebuilt per client. Above the
// size threshold make_config re-parses the whole embedded JSON, so this is the
// difference between parsing the model once and once per client.
//
// Pinned, so no client frees it: it lives for the life of the process, like
// any other program-lifetime singleton.
static voxgig_value* _Atomic shared_config_val = NULL;

// The process-wide config, built once on first use.
//
// The returned value is SHARED: treat it as read-only. Callers that need to
// mutate should use make_config, which always returns a fresh copy.
voxgig_value* shared_config(void) {
  if (NULL == shared_config_val) {
    shared_config_val = v_pin(make_config());
  }
  return shared_config_val;
}
`)
    }

    const featureNames = new Set<string>()
    each(feature, (f: any) => {
      if (f.name && f.name !== 'base') featureNames.add(f.name)
    })
    const sortedNames = Array.from(featureNames).sort()

    Content(`
`)
    for (const fname of sortedNames) {
      Content(`Feature* feature_${fname}_new(void);
`)
    }

    Content(`
Feature* make_feature(const char* name) {
`)
    for (const fname of sortedNames) {
      Content(`  if (strcmp(name, "${fname}") == 0) return feature_${fname}_new();
`)
    }

    Content(`  return feature_base_new();
}
`)

    const plugged = Object.keys(pluginDefinitions(model, target)).sort()

    Content(`
`)
    for (const fname of plugged) {
      Content(`void** ${fname}_plugins(size_t* n);
`)
    }

    Content(`
void** feature_plugins(const char* name, size_t* n) {
`)
    for (const fname of plugged) {
      Content(`  if (strcmp(name, "${fname}") == 0) return ${fname}_plugins(n);
`)
    }
    Content(`  (void)name;
  *n = 0;
  return NULL;
}
`)
  })
})


export {
  Config,
  FeaturePlugins,
  pluginDefinitions,
}
