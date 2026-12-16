
import { cmp, Content, installCommand, isPublished, repoInfo, cdTarget, collectDeps, registryNote, fact } from '@voxgig/sdkgen'


// The runtime's default clock is Unix.gettimeofday.
const UNIX_LINK = `A program that uses the SDK also links OCaml's own \`unix\` library:
\`-I +unix unix.cma\` on its \`ocamlc\` line, before the SDK's modules.
`


const ReadmeInstall = cmp(function ReadmeInstall(props: any) {
  const { target, ctx$ } = props
  const { model } = ctx$
  const free = 0 === collectDeps(model, target.name, target.deps).length

  if (isPublished(model, target.name)) {
    Content(`\`\`\`bash
${installCommand(model, target.name)}
\`\`\`

Or build from a source checkout${free ? ` — the SDK is dependency-free and compiles
with the stock \`ocamlc\` (no opam packages, no dune)` : ''}:

\`\`\`bash
${cdTarget(target)}make build
\`\`\`

${UNIX_LINK}
`)
    return
  }

  // Publish pending: not yet on the opam registry. Build from the git release
  // tag or from a local source checkout.
  const { hostName, tagsUrl } = repoInfo(model)
  const tag = fact(target, 'tag')
  Content(`${registryNote(model, target.name)} Install it from ${'' === tag ? '' : `the
${hostName} release tag (\`${tag}X.Y.Z\`, see [Tags](${tagsUrl}))
or from `}a source checkout${free ? `. The SDK is dependency-free and compiles with the
stock \`ocamlc\` — no opam packages, no dune` : ''}:

\`\`\`bash
${cdTarget(target)}make build
\`\`\`

${UNIX_LINK}
`)
})


export {
  ReadmeInstall
}
