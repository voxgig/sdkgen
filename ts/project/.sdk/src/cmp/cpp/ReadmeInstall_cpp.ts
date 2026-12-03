
import * as Path from 'node:path'

import { cmp, Content, repoInfo, sdkName, readerDir, registryNote, registryState, fact } from '@voxgig/sdkgen'


const ReadmeInstall = cmp(function ReadmeInstall(props: any) {
  const { target, ctx$ } = props
  const { model } = ctx$

  // No package registry to install from: consumers vendor the source tree
  // (or add it as a submodule), build its static library and link it. The
  // git release tag is the unit of distribution.
  const { tagsUrl } = repoInfo(model)
  const dir = readerDir(target)
  const tag = fact(target, 'tag')
  const vendored = '.' === dir ? 'repository' : '\`' + dir + '/\` directory'
  const sdk = Path.posix.join('third_party', sdkName(model.const.Name.toLowerCase()), dir)

  Content(`The ${target.title} SDK builds from source into a static library, \`libsdk.a\`${'tag' === registryState(model, target.name) ?
    ' — there is no\npackage to install from a registry.' : '. ' + registryNote(model, target.name)}
Vendor the ${vendored} into your project (or add the repository as a git
submodule) and build it with \`make lib\`.${'' === tag ? '' : `
Releases are cut as the git tag \`${tag}X.Y.Z\` (see
[Tags](${tagsUrl})).`}

\`\`\`bash
# Add the SDK as a submodule (or copy ${'.' === dir ? 'it' : 'the ' + dir + '/ directory'} into your tree).
git submodule add ${repoInfo(model).repoUrl} third_party/${sdkName(model.const.Name.toLowerCase())}
make -C ${sdk} lib     # builds libsdk.a
\`\`\`

Then include the umbrella header:

\`\`\`cpp
#include "core/sdk.hpp"
\`\`\`

Compile with C++17 and link \`libsdk.a\`, then the libraries \`make -s ldlibs\`
prints:

\`\`\`bash
g++ -std=c++17 -pthread -iquote ${sdk} your_app.cpp \\
  ${sdk}/libsdk.a $(make -s -C ${sdk} ldlibs) -o your_app
\`\`\`

`)
})


export {
  ReadmeInstall
}
