
import * as Path from 'node:path'

import {
  cmp, each, names, cmap, camelify,
  List, File, Content, Copy, Folder, Fragment, Line, FeatureHook,
  inactiveFeatureExcludes,
  pluginExcludes,
  codecExcludes,
  linkedSlotOptions,
  stationLibrary,
  targetFeatures,
  TEST_CONTROL_EXCLUDE,
  TargetLicense,
  LICENSE_EXCLUDE,
} from '@voxgig/sdkgen'


import type {
  ModelEntity
} from '@voxgig/apidef'


import {
  KIT,
  getModelPath
} from '@voxgig/apidef'


import { Package } from './Package_rb'
import { Config } from './Config_rb'
import { Schema } from './Schema_rb'
import { PrepareAuth } from './PrepareAuth_rb'
import { Gitignore } from './Gitignore_rb'
import { MainEntity } from './MainEntity_rb'
import { EntityTypes } from './EntityTypes_rb'
import { CodecIndex } from './CodecIndex_rb'
import { ownLibraries } from './utility_rb'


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

  // Copy tm/rb files with replacements
  Copy({
    from: 'tm/' + target.name,
    // The generate-time trim: a declared feature that is off, and an inactive
    // plugin group, whose `path` entries are relative to this Copy's root.
    exclude: [LICENSE_EXCLUDE, /src\//, TEST_CONTROL_EXCLUDE,
      ...inactiveFeatureExcludes(props.ctx$, target), ...pluginExcludes(model),
      ...codecExcludes(model, linkedSlotOptions(model, target))],
    replace: {
      ...props.ctx$.stdrep,
      ...ownLibraries(model),
    }
  })

  File({ name: model.const.Name + '_sdk.' + target.ext }, () => {

    Fragment(
      {
        from: Path.normalize(__dirname + '/../../../src/cmp/rb/fragment/Main.fragment.rb'),
        replace: {
          ...props.ctx$.stdrep,

          '#Feature-Hook': ({ name, indent }: any) => Content({ indent }, `
utility.feature_hook.call(@_rootctx, "${name}")
`),

        }
      },

      () => {
        each(entity, (entity: ModelEntity) => {
          const entitySDK = getModelPath(model, `main.${KIT}.entity.${entity.name}`)
          const entprops = { target, entity, entitySDK }
          MainEntity(entprops)
        })
      })

    const stationPkg = stationLibrary(model, target.name)
    if (null != stationPkg) {
      Fragment({
        from: Path.normalize(__dirname + '/../../../src/cmp/rb/fragment/MainStation.fragment.rb'),
        replace: {
          ...props.ctx$.stdrep,
          "'STATIONPKG'": JSON.stringify(stationPkg),
          // The gem's module, by Ruby's naming convention for a gem name.
          STATIONMOD: camelify(stationPkg),
        }
      })
    }
  })

  Folder({ name: '.' }, () => {
    Config({ target })
    Schema({ target })
  })

  PrepareAuth({ target })

  CodecIndex({ target })

  // Generate typed models (<Sdk>_types.rb) — required by the main SDK file.
  EntityTypes({ target })

  // Generate feature factory module
  File({ name: 'features.' + target.ext }, () => {
    Content(`# ${model.const.Name} SDK feature factory

require_relative 'feature/base_feature'
`)

    each(feature, (feat: any) => {
      if (feat.name !== 'base') {
        const fname = feat.name.charAt(0).toUpperCase() + feat.name.slice(1)
        Content(`require_relative 'feature/${feat.name}_feature'
`)
      }
    })

    Content(`

module ${model.const.Name}Features
  def self.make_feature(name)
    case name
    when "base"
      ${model.const.Name}BaseFeature.new
`)

    each(feature, (feat: any) => {
      if (feat.name !== 'base') {
        const fname = feat.name.charAt(0).toUpperCase() + feat.name.slice(1)
        Content(`    when "${feat.name}"
      ${model.const.Name}${fname}Feature.new
`)
      }
    })

    Content(`    else
      ${model.const.Name}BaseFeature.new
    end
  end
end
`)
  })

})


export {
  Main
}
