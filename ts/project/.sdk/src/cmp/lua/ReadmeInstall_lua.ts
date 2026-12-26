
import {
  cmp, Content, collectDeps, installCommand, isPublished, repoInfo, registryNote, fact, seriesList,
} from '@voxgig/sdkgen'

import { helperGroups } from './utility_lua'


// The provider kinds that need a compile step, which a rock cannot do for them.
function helperNote(groups: { name: string, kinds: string[] }[]): string {
  if (0 === groups.length) return ''

  const kinds = groups.flatMap((group) => group.kinds).sort().map((kind) => '`' + kind + '`')
  const one = 1 === kinds.length
  const headers = groups.some((group) => 'minivault' === group.name) ? 'OpenSSL and Lua' : 'OpenSSL'

  return `The ${seriesList(kinds)} ${one ? 'provider' : 'providers'} of the \`secrets\`
feature ${one ? 'runs' : 'run'} a small helper written in C, which a rock does not carry. To use
${one ? 'it' : 'them'}, put the source directory on your \`LUA_PATH\` and build the helper there,
which takes a C compiler and the headers of ${headers}:

\`\`\`bash
make build
\`\`\`

`
}


const ReadmeInstall = cmp(function ReadmeInstall(props: any) {
  const { target, ctx$ } = props
  const { model } = ctx$

  if (isPublished(model, target.name)) {
    Content(`\`\`\`bash
${installCommand(model, target.name)}
\`\`\`

If the module is not yet published, add the source directory to
your \`LUA_PATH\`:

`)
  }
  else {
    const { hostName, tagsUrl } = repoInfo(model)
    const tag = fact(target, 'tag')
    Content(`${registryNote(model, target.name)} Install it from a checkout${'' === tag ? '' : ` of the
${hostName} release tag (\`${tag}X.Y.Z\`, see [Tags](${tagsUrl}))`},
with \`luarocks make\` in this directory, or add the source directory to your \`LUA_PATH\`:

`)
  }

  const deps = collectDeps(model, target.name, target.deps, ctx$.log).map((dep) => dep.name)
  Content(`\`\`\`bash
export LUA_PATH="path/to/lua/?.lua;path/to/lua/?/init.lua;;"
\`\`\`

LuaRocks installs ${seriesList(deps.map((name) => '`' + name + '`'))} along with the SDK; on a \`LUA_PATH\` you install it
yourself. Sending a request also takes LuaSocket, and LuaSec for \`https://\`:

\`\`\`bash
${[...deps, 'luasocket', 'luasec'].map((name) => 'luarocks install ' + name).join('\n')}
\`\`\`

${helperNote(helperGroups(model, target))}`)
})


export {
  ReadmeInstall
}
