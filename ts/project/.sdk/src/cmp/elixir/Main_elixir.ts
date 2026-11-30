
import * as Path from 'node:path'

import {
  cmp, each,
  File, Folder, Content, Copy, Fragment,
  inactiveFeatureExcludes,
  codecExcludes,
  pluginExcludes,
  targetFeatures,
  TargetLicense,
  TargetVersion,
  LICENSE_EXCLUDE,
  VERSION_EXCLUDE,
} from '@voxgig/sdkgen'

import { elixirApp } from './app_elixir'


import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'


import { Package } from './Package_elixir'
import { Config } from './Config_elixir'
import { Schema } from './Schema_elixir'
import { PrepareAuth } from './PrepareAuth_elixir'
import { Gitignore } from './Gitignore_elixir'
import { MainEntity } from './MainEntity_elixir'
import { EntityTypes } from './EntityTypes_elixir'
import { CodecIndex } from './CodecIndex_elixir'


const HOOK_KEY =
  '/(?<indent>[ \\t]*)#[ \\t]*#(?<name>[A-Za-z0-9]+)-Hook[ \\t]*\\n?/'


function cap(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1)
}


const Main = cmp(async function Main(props: any) {
  const { target } = props
  const { model, stdrep } = props.ctx$

  const Name = model.const.Name
  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Gated by the applicability tags, so this target never imports or
  // registers a feature it has no source for. One rule, one place:
  // helpers/applicability.
  const feature = targetFeatures(model, target)

  const ff = Path.normalize(__dirname + '/../../../src/cmp/elixir/fragment/')

  Package({ target })
  Gitignore({})
  TargetLicense({ target })
  TargetVersion({ target })

  // Generate the documented typespec module (lib/<app>_types.ex).
  EntityTypes({ target })

  Copy({
    from: 'tm/' + target.name,
    exclude: [LICENSE_EXCLUDE, VERSION_EXCLUDE, /src\//, /lib\/projectname\//, ...inactiveFeatureExcludes(props.ctx$, target),
      ...codecExcludes(model)],
    replace: {
      ...stdrep,
    }
  })

  Folder({ name: 'lib' }, () => {
    Copy({
      from: 'tm/' + target.name + '/lib/projectname',
      to: elixirApp(model, target),
      exclude: [
        ...inactiveFeatureExcludes(props.ctx$, target, 'tm/' + target.name + '/lib/projectname'),
        // Declared plugin paths are rooted at tm/elixir; this copy is
        // rooted at its lib/projectname.
        ...pluginExcludes(model).map((re: RegExp) => new RegExp(re.source
          .replace('lib\\/projectname\\/', '').replace('lib/projectname/', ''), re.flags)),
        ...codecExcludes(model),
      ],
      replace: {
        ...stdrep,
      }
    })
  })

  Folder({ name: 'lib' }, () => {

    // Main SDK module (entity factory fns injected at the slot).
    File({ name: elixirApp(model, target) + '.' + target.ext }, () => {
      Fragment(
        {
          from: ff + 'Main.fragment.ex',
          replace: {
            ...stdrep,
            ProjectName: Name,
          }
        },
        () => {
          each(entity, (ent: any) => {
            MainEntity({ target, entity: ent })
          })
        }
      )
    })

    File({ name: 'pipeline.' + target.ext }, () => {
      Fragment({
        from: ff + 'Pipeline.fragment.ex',
        replace: {
          ...stdrep,
          ProjectName: Name,
          [HOOK_KEY]: ({ name, indent }: any) =>
            `${indent}Utility.feature_hook(ctx, "${name}")\n`,
        }
      })
    })

    // Feature factory.
    File({ name: 'features.' + target.ext }, () => {
      Content(`# ${Name} SDK feature factory

defmodule ${Name}.Features do
  def make_feature(name) do
    case name do
`)

      each(feature, (f: any) => {
        if (f.name === 'base') {
          Content(`      "base" -> ${Name}.Feature.new()
`)
        }
        else {
          Content(`      ${JSON.stringify(f.name)} -> ${Name}.Feature.${cap(f.name)}.new()
`)
        }
      })

      Content(`      _ -> ${Name}.Feature.new()
    end
  end
end
`)
    })

    PrepareAuth({ target })

    CodecIndex({ target })
  })

  // Config module.
  Config({ target })
  Schema({ target })
})


export {
  Main
}
