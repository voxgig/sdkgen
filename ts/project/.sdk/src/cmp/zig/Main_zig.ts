
import * as Path from 'node:path'

import {
  cmp, each,
  codecExcludes, codecSuite,
  File, Content, Copy, Folder, Fragment,
  inactiveFeatureExcludes,
  pluginExcludes,
  targetFeatures,
  TargetLicense,
  TargetVersion,
  LICENSE_EXCLUDE,
  VERSION_EXCLUDE,
} from '@voxgig/sdkgen'


import type {
  ModelEntity
} from '@voxgig/apidef'


import {
  KIT,
  getModelPath
} from '@voxgig/apidef'


import { Config, FeaturePlugins, BUILTIN_FEATURES } from './Config_zig'
import { Schema } from './Schema_zig'
import { EntityBase } from './EntityBase_zig'
import { Gitignore } from './Gitignore_zig'
import { MainEntity } from './MainEntity_zig'
import { Package } from './Package_zig'
import { PrepareAuth } from './PrepareAuth_zig'
import { CodecIndex } from './CodecIndex_zig'


const FEATURE_TESTS: Record<string, string> = {
  hmac: 'test/feature/hmac/hmac_test.zig',
  secrets: 'test/feature/secrets/secrets_test.zig',
  binary: 'test/feature/binary/test_binary.zig',
}


// The suites that share test/sdk_test.zig. A suite whose memory grows with
// the model is an artifact of its own (model_files in build.zig).
const SDK_SUITES = [
  'test/pipeline_test.zig',
  'test/primary_utility_test.zig',
  'test/gotcha_test.zig',
  'test/server_variable_test.zig',
  'test/origin_test.zig',
]


const FEATURE_MODULES: Record<string, string> = {
  secrets: `// The secrets feature's vendored libraries (@voxgig/sekreto and
// voxgig/plugin at the shared vendor tag), as the three named modules
// upstream builds them as. Declared ONLY when the model activates the
// feature: feature/secrets.zig is the sole importer, and an inactive SDK
// never analyses it (zig compiles only what a module root reaches).
const plugin_mod = b.addModule("plugin", .{
    .root_source_file = b.path("feature/secrets/plugin/plugin.zig"),
    .target = target,
    .optimize = optimize,
});
const sekreto_mod = b.addModule("sekreto", .{
    .root_source_file = b.path("feature/secrets/sekreto/sekreto.zig"),
    .target = target,
    .optimize = optimize,
});
sekreto_mod.addImport("plugin", plugin_mod);
// Rooted at the GENERATED selection (feature/secrets/plugins.zig), never
// at upstream's full-set all.zig: the root decides which kinds compile.
const sekretoplugins_mod = b.addModule("sekretoplugins", .{
    .root_source_file = b.path("feature/secrets/plugins.zig"),
    .target = target,
    .optimize = optimize,
});
sekretoplugins_mod.addImport("sekreto", sekreto_mod);
sekretoplugins_mod.addImport("plugin", plugin_mod);
sdk_mod.addImport("sekreto", sekreto_mod);
sdk_mod.addImport("sekretoplugins", sekretoplugins_mod);
`,
}


const Main = cmp(async function Main(props: any) {

  const { target } = props
  const { model } = props.ctx$

  const entity: ModelEntity = getModelPath(model, `main.${KIT}.entity`)
  // Gated by the applicability tags, so this target never imports or
  // registers a feature it has no source for. One rule, one place:
  // helpers/applicability.
  const feature = targetFeatures(model, target)

  Package({ target })

  Gitignore({})
  TargetLicense({ target })
  TargetVersion({ target })

  Copy({
    from: 'tm/' + target.name,
    // pluginExcludes: the generate-time plugin trim, every group of a feature
    // that is off included (the model's `path` entries are relative to this
    // Copy's root).
    exclude: [
      LICENSE_EXCLUDE, VERSION_EXCLUDE,
      /src\//,
      /build\.zig\.zon$/,
      ...inactiveFeatureExcludes(props.ctx$, target),
      ...pluginExcludes(model),
      ...codecExcludes(model),
      // This target keeps every feature's source (feature.trim is false), but
      // the binary feature is gated and self-contained: off, none of it ships.
      ...(null == targetFeatures(model, target).binary ?
        [/(^|\/)feature\/binary(\/|\.zig$)/] : []),
    ],
    replace: {
      ...props.ctx$.stdrep,
    }
  })

  // The active features that root.zig does not export statically: the
  // BUILT-IN set is in the template, so this is the gated ones (`secrets`)
  // and any bespoke feature the model adds. Config_zig names the same
  // features in make_feature, from the same list, so the two cannot drift.
  const extraFeatures = each(feature)
    .filter((f: any) => 'base' !== f.name && !BUILTIN_FEATURES.includes(f.name))
    .map((f: any) => f.name)
    .sort()

  const fragdir = Path.normalize(__dirname + '/../../../src/cmp/zig/fragment/')

  File({ name: 'build.zig' }, () => {
    Fragment({
      from: fragdir + 'Build.fragment.zig',
      replace: {
        ...props.ctx$.stdrep,

        '#FeatureModules': ({ indent }: any) => {
          for (const fname of extraFeatures) {
            const block = FEATURE_MODULES[fname]
            if (null != block) Content({ indent }, block)
          }
        },

        '#FeatureTestSteps': ({ indent }: any) => {
          const suites = extraFeatures.filter((fname: string) => null != FEATURE_TESTS[fname])
          if (0 < suites.length) {
            Content({ indent }, `// A test module reaches only its own directory, so a feature suite reaches
// the shared harness, test/fh.zig, by module name.
const fh_mod = b.createModule(.{
    .root_source_file = b.path("test/fh.zig"),
    .target = target,
    .optimize = optimize,
});
fh_mod.addImport("sdk", sdk_mod);
`)
          }
          for (const fname of suites) {
            const suite = FEATURE_TESTS[fname]
            Content({ indent }, `// The ${fname} feature suite: part of \`zig build test\`, and alone as
// \`zig build test-${fname}\` (see FEATURE_TESTS in Main_zig).
{
    const ${fname}_mod = b.createModule(.{
        .root_source_file = b.path("${suite}"),
        .target = target,
        .optimize = optimize,
    });
    ${fname}_mod.addImport("voxgig-struct", struct_mod);
    ${fname}_mod.addImport("sdk", sdk_mod);
    ${fname}_mod.addImport("omni", omni_mod);
    ${fname}_mod.addImport("fh", fh_mod);
    const ${fname}_test = b.addTest(.{ .root_module = ${fname}_mod, .filters = test_filters });
    const run_${fname} = b.addRunArtifact(${fname}_test);
    run_${fname}.has_side_effects = true;
    test_step.dependOn(&run_${fname}.step);
    const ${fname}_step = b.step("test-${fname}", "Run the ${fname} feature suite alone");
    ${fname}_step.dependOn(&run_${fname}.step);
}
`)
          }
        },

        '#CodecTestStep': ({ indent }: any) => {
          if (!codecSuite(model)) return
          Content({ indent }, `// The codec suite: part of \`zig build test\`, and alone as
// \`zig build test-codec\`; the generator's codec lane reads its line.
{
    const codec_mod = b.createModule(.{
        .root_source_file = b.path("test/codec_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    codec_mod.addImport("voxgig-struct", struct_mod);
    codec_mod.addImport("sdk", sdk_mod);
    const codec_test = b.addTest(.{ .root_module = codec_mod, .filters = test_filters });
    const run_codec = b.addRunArtifact(codec_test);
    run_codec.has_side_effects = true;
    test_step.dependOn(&run_codec.step);
    const codec_step = b.step("test-codec", "Run the codec suite alone");
    codec_step.dependOn(&run_codec.step);
}
`)
        },
      }
    })
  })

  CodecIndex({ target })

  EntityBase({ target })

  Folder({ name: 'test' }, () => {
    File({ name: 'sdk_test.zig' }, () => {
      Content(`// ${model.const.Name} SDK: the root of the test artifact the suites that drive
// the SDK share, so \`zig build test\` compiles the SDK once for them all.
// GENERATED by Main_zig from SDK_SUITES. A comptime block, not a test, so the
// root adds no test of its own to the tally.

comptime {
${SDK_SUITES.map((suite: string) => '    _ = @import("' + suite.replace(/^test\//, '') + '");\n').join('')}}
`)
    })
  })

  File({ name: 'root.zig' }, () => {
    Fragment({
      from: fragdir + 'Root.fragment.zig',
      replace: {
        ...props.ctx$.stdrep,

        '#FeatureExports': ({ indent }: any) => {
          for (const fname of extraFeatures) {
            const tname = fname.charAt(0).toUpperCase() + fname.slice(1)
            Content({ indent },
              `pub const ${tname}Feature = @import("feature/${fname}.zig").${tname}Feature;\n`)
            // The binary suite reads the plugin table and the name rules.
            if ('binary' === fname) {
              Content({ indent }, `pub const binary_feature = @import("feature/binary.zig");\n`)
            }
          }
        },
      }
    })
  })

  // feature/<name>/plugins.zig: the selected plugin definitions, as the root
  // of the `sekretoplugins` module build.zig declares above (active only).
  FeaturePlugins({ target })

  // Generated core files: the client (sdk.zig) and the API config. The
  // branded error type (error.zig) is a plain template (copied above).
  Folder({ name: 'core' }, () => {

    PrepareAuth({ target })

    File({ name: 'sdk.' + target.ext }, () => {

      Fragment(
        {
          from: fragdir + 'Main.fragment.zig',
          replace: {
            ...props.ctx$.stdrep,
          }
        },

        () => {
          let first = true
          each(entity, (ent: ModelEntity) => {
            MainEntity({ target, entity: ent, first })
            first = false
          })
        })
    })

    Config({ target })

    Schema({ target })
  })

})


export {
  Main
}
