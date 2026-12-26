
import * as Path from 'node:path'

import {
  Content,
  File,
  cmp,
  collectDeps,
  pkgDescription,
  keywords,
  repoInfo, packageName,
  fact,
  packageVersion,
  readerDir,
} from '@voxgig/sdkgen'


import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import type {
  Model,
} from '@voxgig/apidef'

import { luaString } from './Language_lua'

import { MODULE_FOLDER, luaPackage } from './utility_lua'


// The modules the components write, beside the ones copied from the template tree.
function generatedModules(model: any, target: any): string[] {
  const entity: any = fact(target, 'phase').entity
    ? getModelPath(model, `main.${KIT}.entity`, { required: false }) || {} : {}

  return [
    model.name + '_sdk',
    model.name + '_types',
    ...[
      'config',
      'config_plugins',
      'config_shared',
      'features',
      'schema',
      'utility/codec/index',
      'utility/prepare_auth',
      ...Object.values(entity).map((one: any) => 'entity/' + one.name + '_entity'),
    ].map((path) => luaPackage(model) + '/' + path),
  ].map((path) => path + '.lua')
}


const Package = cmp(async function Package(props: any) {
  const ctx$ = props.ctx$
  const { target, copied } = props

  const model: Model = ctx$.model

  // LuaRocks has no namespaces, so a hyphen joins the origin and the name. The
  // module `require` takes is `${model.name}_sdk` all the same.
  const rockName = packageName(model, target.name)
  const { repo, repoUrl, issuesUrl } = repoInfo(model)
  const labels = keywords(model).map((k) => `"${k}"`).join(', ')

  // One version for the rockspec and for the tag `make publish` pushes. With no
  // release tag the source is the default branch.
  const rockVersion = packageVersion(model, target.name)
  const tag = fact(target, 'tag')

  // LuaRocks reads a rockspec only under the rock's name and version.
  File({ name: `${rockName.toLowerCase()}-${rockVersion}-1.rockspec` }, () => {
    // Without this line LuaRocks reads format 1.0, which refuses `labels` and `issues_url`.
    Content(`rockspec_format = "3.0"
package = "${rockName}"
version = "${rockVersion}-1"
source = {
  -- git+https (GitHub dropped git:// in 2022), at the release tag
  -- \`make publish\` pushes when there is one, in the package's subdir.
  url = "git+${repoUrl}.git",${'' === tag ? '' : `
  tag = "${tag}${rockVersion}",`}
  dir = "${Path.posix.join(repo, readerDir(target))}"
}
description = {
  summary = ${luaString(pkgDescription(model, target.name))},
  homepage = "${repoUrl}",
  issues_url = "${issuesUrl}",
  license = "MIT",
  labels = { ${labels} }
}
dependencies = {
  "lua >= 5.3",
  "dkjson >= 2.5",
`)

    const seen = new Set<string>(['lua', 'dkjson'])
    for (const d of collectDeps(model, target.name, target.deps, ctx$.log)) {
      if (seen.has(d.name)) continue
      seen.add(d.name)
      const v = d.source === 'target' ? (d.version || '0.0') : d.version
      Content(`  "${d.name} >= ${v}",
`)
    }

    // luarocks installs the modules listed here and no other file.
    const modules = Array.from(new Set<string>([
      ...copied.filter((path: string) => /\.lua$/.test(path) && !/^test\//.test(path))
        .map((path: string) => MODULE_FOLDER.test(path) ? luaPackage(model) + '/' + path : path),
      ...generatedModules(model, target),
    ])).sort()

    Content(`}
build = {
  type = "builtin",
  modules = {
${modules.map((path) =>
      `    ["${path.replace(/\.lua$/, '').replace(/\//g, '.')}"] = "${path}",\n`).join('')}  }
}
`)
  })
})


export {
  Package
}
