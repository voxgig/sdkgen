
import { each, names } from 'jostraca'

import { KIT, nom } from '@voxgig/apidef'

import { surfaceName, surfaceOf } from './surface'
import { fact } from './facts'
import { kindCollection } from './kindCollection'
import { LANG_LABEL, langLabel } from './title'

const PUBLISHER = 'Voxgig'
const PUBLISHER_URL = 'https://voxgig.com'
const SECURITY_EMAIL = 'security@voxgig.com'
const GENERATOR_URL = 'https://github.com/voxgig/sdkgen'

function originName(model: any, target: string): string {
  const orig = model?.main?.[KIT]?.target?.[target]?.origname
  return (null != orig && '' !== orig) ? String(orig) : target
}

function sdkName(slug: string): string {
  return slug.endsWith('-sdk') ? slug : `${slug}-sdk`
}


function repoInfo(model: any, target?: string) {
  const slug = model.name
  const origin = model.origin || 'voxgig-sdk'

  const declared = (model && model.main && model.main[KIT] && model.main[KIT].repo) || {}
  const targetRepo = null == target ? '' : model?.main?.[KIT]?.target?.[target]?.output?.repo

  const host = '' === (declared.host || '') ? 'github.com' : (declared.host || 'github.com')
  const path = null != targetRepo && '' !== targetRepo ? String(targetRepo) :
    '' === (declared.path || '') ? `${origin}/${sdkName(slug)}` : String(declared.path)

  const seg = path.split('/')
  const repo = seg[seg.length - 1]

  const repoUrl = `https://${host}/${path}`
  const pages = repoPages(host, repoUrl, releaseBranch(model))

  return {
    slug,
    origin,
    host,
    path,
    repo,
    repoUrl,
    hostName: pages.name,
    issuesUrl: pages.issues,
    changelogUrl: pages.changelog,
    releasesUrl: pages.releases,
    tagsUrl: pages.tags,
  }
}


// GitLab keeps a project's pages under `/-/`, and Bitbucket lists its tags
// among its downloads; any other host is laid out as GitHub is.
function repoPages(host: string, repoUrl: string, branch: string) {
  if (host.includes('gitlab')) {
    return {
      name: 'GitLab',
      issues: `${repoUrl}/-/issues`,
      changelog: `${repoUrl}/-/blob/${branch}/CHANGELOG.md`,
      releases: `${repoUrl}/-/releases`,
      tags: `${repoUrl}/-/tags`,
    }
  }
  if ('bitbucket.org' === host) {
    return {
      name: 'Bitbucket',
      issues: `${repoUrl}/issues`,
      changelog: `${repoUrl}/src/${branch}/CHANGELOG.md`,
      releases: `${repoUrl}/downloads/?tab=tags`,
      tags: `${repoUrl}/downloads/?tab=tags`,
    }
  }
  return {
    name: host.includes('github') ? 'GitHub' : host,
    issues: `${repoUrl}/issues`,
    changelog: `${repoUrl}/blob/${branch}/CHANGELOG.md`,
    releases: `${repoUrl}/releases`,
    tags: `${repoUrl}/tags`,
  }
}


function releaseBranch(model: any): string {
  const branch = model?.main?.[KIT]?.doc?.ci?.branch
  return 'string' === typeof branch && '' !== branch ? branch : 'main'
}


function docsSiteUrl(model: any): string {
  const { host, path } = repoInfo(model)

  if ('github.com' !== host) {
    return ''
  }

  const editions = kindCollection(model, 'edition')
  // published, not active: serving is per-repository state, not generation.
  const pages: any = Object.values(editions || {})
    .find((e: any) => 'github-pages' === e?.kind && false !== e?.active && true === e?.published)

  if (null == pages) {
    return ''
  }

  const seg = path.split('/')
  const org = seg[0]
  const repo = seg[seg.length - 1]

  return org && repo ? `https://${org}.github.io/${repo}/` : ''
}


// Where the root README's entity diagram leads: the repository's front page,
// which shows the README. GitHub follows only an absolute link out of a diagram;
// no other host is known to follow one. A model without a name, such as the one
// `package check` builds for a target alone, names no repository.
function diagramHref(model: any): string {
  if (null == model?.name) {
    return ''
  }
  const { host, repoUrl } = repoInfo(model)
  return 'github.com' === host ? repoUrl : ''
}


function goModule(model: any, target: string): string {
  const declared = model?.main?.[KIT]?.target?.[target]?.module?.path
  if (null != declared && '' !== declared) {
    return String(declared)
  }

  const { host, path } = repoInfo(model)
  return `${host}/${path}/${target}`
}


function packageVersion(model: any, target: string): string {
  const declared = model?.main?.[KIT]?.target?.[target]?.publish?.version
  return null != declared && '' !== declared ? String(declared) : '0.0.1'
}


function goVersion(model: any, target: string, fallback?: string): string {
  const declared = model?.main?.[KIT]?.target?.[target]?.module?.goversion
  if (null != declared && '' !== declared) {
    return String(declared)
  }
  return fallback || '1.21'
}


function goPackageIdent(model: any, target: string): string {
  const declared = model?.main?.[KIT]?.target?.[target]?.module?.package
  if (null != declared && '' !== declared) {
    return String(declared)
  }

  const ident = (s: string) => String(s || '').replace(/[^a-z0-9]/gi, '').toLowerCase()

  const org = ident((model.origin || 'voxgig-sdk').replace(/-sdk$/, ''))
  let slug = ident(model.name)

  if ('' !== org && slug.startsWith(org)) {
    slug = slug.slice(org.length)
  }

  return org + slug + 'sdk'
}


// A registry named `none` is no registry: c, cpp and zig declare it.
function registryState(model: any, target: string): 'tag' | 'pending' | 'active' | 'inactive' {
  const reg = model?.main?.[KIT]?.target?.[target]?.publish?.registry
  if (null == reg || '' === registryName(model, target) || goFamily(model, target)) return 'tag'
  if (true === reg.active) return 'active'
  const s = reg.state
  if ('active' === s || 'inactive' === s || 'pending' === s) return s
  return 'pending'
}

// Only a package live on its registry gets a registry install command; any
// other installs from the git tag.
function isPublished(model: any, target: string): boolean {
  return 'active' === registryState(model, target)
}

// Go installs from its git tag whatever the registry, as does a target built on it.
function goFamily(model: any, target: string): boolean {
  if ('go' === originName(model, target)) return true
  const wraps = fact(model.main[KIT].target[target], 'consumes')
  return '' !== wraps && 'go' === originName(model, wraps)
}

// The registry a target uploads to (npm | pypi | packagist | ...), or '' for a tag-only port.
function registryName(model: any, target: string): string {
  const reg = model?.main?.[KIT]?.target?.[target]?.publish?.registry
  const name = (reg && reg.name) ? String(reg.name) : ''
  return 'none' === name ? '' : name
}

const REGISTRY_LABEL: Record<string, string> = {
  npm: 'npm',
  pypi: 'PyPI',
  packagist: 'Packagist',
  rubygems: 'RubyGems',
  luarocks: 'LuaRocks',
  'crates.io': 'crates.io',
  nuget: 'NuGet',
  'maven-central': 'Maven Central',
  clojars: 'Clojars',
  hex: 'Hex',
  cpan: 'CPAN',
  opam: 'opam',
  swiftpm: 'Swift Package Manager',
}

function registryLabel(name: string): string {
  return REGISTRY_LABEL[name] || name
}


// What an install section says of the target's registry.
function registryNote(model: any, target: string): string {
  const state = registryState(model, target)
  const label = registryLabel(registryName(model, target))
  return 'tag' === state ? 'This package is not published to a package registry.' :
    'active' === state ? 'This package is published to ' + label + '.' :
      'This package is ' + ('inactive' === state ? 'not' : 'not yet') + ' published to ' + label + '.'
}

// The install route for a target not on a registry: `go get <module>@latest`
// for go, resolved by the proxy from the `go/vX.Y.Z` tag, and `go install` for
// go-cli and go-mcp, whose main package is the module root. A port with no
// registry gets '', and its README's build steps are the route. A declared
// registry gets a "not yet on <registry>" pointer to the git tag.
function vendorCommand(model: any, target: string): string {
  const { tagsUrl } = repoInfo(model)
  switch (originName(model, target)) {
    // `target`, not the literal — the case says WHICH command, the argument
    // says whose module. Writing the literal here reintroduces the same bug
    // the switch above exists to fix, one level down, which is exactly what
    // the first cut of this change did.
    case 'go':
      return `go get ${packageName(model, target)}@latest`
    case 'go-cli':
    case 'go-mcp':
      return `go install ${packageName(model, target)}@latest`
    default: {
      const reg = registryName(model, target)
      return '' === reg ? '' : `not yet on ${reg} — install from the git tag: ${tagsUrl}`
    }
  }
}

// The API's name fact without a trailing "API", for "the <name> public API".
function apiName(model: any): string {
  const stripped = String(fact(model.main[KIT], 'apiName').raw).trim()
    .replace(/\s*API\s*$/i, '').trim()
  return stripped || nom(model, 'Name') || model.name
}

function packageName(model: any, eco: string): string {
  const slug = model.name
  const origin = model.origin || 'voxgig-sdk'
  const base = sdkName(slug)
  const npmScoped = `@${origin}/${base}`

  const ECO_TARGET: Record<string, string> = {
    npm: 'ts', pypi: 'py', gem: 'rb', luarocks: 'lua', composer: 'php',
  }
  const declared = model?.main?.[KIT]?.target?.[ECO_TARGET[eco] || eco]
    ?.publish?.registry?.package
  const jvm = JVM_ORIGINS.includes(originName(model, eco))
  if (null != declared && '' !== declared) {
    return jvm && !String(declared).includes(':') ? mavenGroup(origin) + ':' + declared : String(declared)
  }

  // The lookup above is keyed by the target's OWN name, so an alias reads its
  // own declared package. The switch below is about FORM — npm scoping,
  // slash-separated composer names — which belongs to the language, so it
  // follows the origin. Passing `ts2` here without this would miss every case
  // and fall to `default`, silently publishing under a non-npm name.
  switch (originName(model, eco)) {
    case 'npm':
    case 'ts':
      return npmScoped
    case 'js':
      return `${npmScoped}-js`
    case 'pypi':
    case 'py':
    case 'gem':
    case 'rb':
    case 'luarocks':
    case 'lua':
      return `${origin}-${base}`
    case 'composer':
    case 'php':
      return `${origin}/${base}`
    // `eco`, not the literal: the case is chosen by the LANGUAGE but the
    // module belongs to the target that asked. `packageName(model, 'go2')`
    // returning go's module was the same conflation one level down.
    case 'go':
    case 'go-cli':
    case 'go-mcp':
      return goModule(model, eco)
    case 'py-data':
      return `${origin}-${base}-data`
    case 'java':
    case 'kotlin':
    case 'scala':
      return mavenGroup(origin) + ':' + base
    case 'rust':
    case 'ocaml':
      return `${origin.replace(/-sdk$/, '')}-${base}`.toLowerCase().replace(/[^a-z0-9-]/g, '-')
    case 'zig':
      return zigName(`${slug}_sdk`)
    case 'elixir':
      return String(slug).toLowerCase().replace(/[^a-z0-9_]+/g, '_')
    case 'csharp':
      return projectName(slug) + '.Sdk'
    case 'perl':
      return projectName(slug) + 'SDK'
    case 'swift':
      return projectName(slug) + 'Sdk'
    case 'clojure':
      return `org.clojars.${origin}/${base}`
    default:
      return `${origin}-${base}`
  }
}


// The project's Name as the Root names its classes and modules.
function projectName(slug: string): string {
  const named: any = {}
  names(named, String(slug))
  return named.Name
}


// A zig package name is an identifier zig holds to ZIG_NAME_MAX; a longer one
// keeps its head and gains a hash of the whole.
const ZIG_NAME_MAX = 32

function zigName(raw: string): string {
  const snake = raw.toLowerCase().replace(/[^a-z0-9_]/g, '_')
  const name = /^[0-9]/.test(snake) ? '_' + snake : snake
  return name.length <= ZIG_NAME_MAX ? name :
    name.slice(0, ZIG_NAME_MAX - 9) + '_' + crc32(name).toString(16).padStart(8, '0')
}


// CRC-32 (IEEE 802.3, reflected), the one zig's std.hash.Crc32 computes.
function crc32(text: string): number {
  let crc = 0xffffffff
  for (let i = 0; i < text.length; i++) {
    crc ^= text.charCodeAt(i) & 0xff
    for (let b = 0; b < 8; b++) {
      crc = (crc >>> 1) ^ (0xedb88320 & -(crc & 1))
    }
  }
  return (crc ^ 0xffffffff) >>> 0
}


// A JVM package is published as `<group>:<artifact>`; a declared name without
// a group is the artifact.
const JVM_ORIGINS = ['java', 'kotlin', 'scala']

function mavenGroup(origin: string): string {
  return 'com.' + origin.replace(/-sdk$/, '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase()
}


// For any other consumer packageName would answer the SDK's own name.
const NAMED_CONSUMERS = ['go-cli', 'go-mcp', 'py-data']

function hasPackageName(model: any, target: string): boolean {
  const declared = model?.main?.[KIT]?.target?.[target]
  if ('sdk' === surfaceOf(declared)) {
    return true
  }
  const pkg = declared?.publish?.registry?.package
  return (null != pkg && '' !== pkg) || NAMED_CONSUMERS.includes(originName(model, target))
}

// Copy-paste install command for a target, using the REAL package name.
// Only a package that is actually live on its registry (isPublished) gets a
// registry install command; everything else (pending / inactive / tag-only,
// including the whole go family) returns the git-tag vendor command instead,
// so a README never prints a `npm install ...` that 404s.
function installCommand(model: any, target: string): string {
  if (!isPublished(model, target)) {
    return vendorCommand(model, target)
  }
  switch (originName(model, target)) {
    case 'ts':
    case 'js':
      return `npm install ${packageName(model, target)}`
    case 'py':
    case 'py-data':
      return `pip install ${packageName(model, target)}`
    case 'php':
      return `composer require ${packageName(model, target)}`
    case 'rb':
      return `gem install ${packageName(model, target)}`
    case 'lua':
      return `luarocks install ${packageName(model, target)}`
    case 'go':
      return `go get ${packageName(model, target)}`
    case 'rust':
      return `cargo add ${packageName(model, target)}`
    case 'csharp':
      return `dotnet add package ${packageName(model, target)}`
    case 'perl':
      return `cpanm ${packageName(model, target)}`
    case 'ocaml':
      return `opam install ${packageName(model, target)}`
    // No package manager installs these: the release tag is the route.
    case 'c':
    case 'zig':
      return `install from the git tag: ${repoInfo(model).tagsUrl}`
    default:
      return ''
  }
}

function pkgDescription(model: any, target: string): string {
  const what = surfaceName(model.main[KIT].target[target])
  return publisherInfo(model).official ?
    `Generated ${what} for the ${apiName(model)} API.` :
    `Unofficial generated ${what}` +
    ` for the ${apiName(model)} public API.` +
    ` Not affiliated with or endorsed by the upstream API provider.`
}

// JSON's string escapes are all TOML's; TOML also refuses a raw DEL.
function tomlString(s: string): string {
  return JSON.stringify(String(s)).replace(/\x7f/g, '\\u007F')
}


// Longer non-affiliation / generated-code disclosure for READMEs, LICENSE and
// SECURITY.md. Generic on the upstream owner (owner names are only ~45%
// reliably known across the fleet).
function nonAffiliation(model: any): string {
  const { name, official } = publisherInfo(model)
  return official ?
    `This SDK for the ${apiName(model)} API is generated by ${name} with ` +
    `[\`@voxgig/sdkgen\`](${GENERATOR_URL}).` :
    `This is an unofficial SDK for the ${apiName(model)} public API, generated by ` +
    `${name} with [\`@voxgig/sdkgen\`](${GENERATOR_URL}). ` +
    `It is not affiliated with, endorsed by, or sponsored by the upstream API provider.`
}

function keywords(model: any): string[] {
  return [...(isDefaultPublisher(model) ? ['voxgig'] : []),
    'sdk', 'generated-sdk', 'openapi', 'api-client', model.name]
}


function declaredText(value: any): string {
  return null != value && '' !== value ? String(value) : ''
}


// Voxgig's url and security contact apply only while Voxgig is the publisher.
function publisherInfo(model: any): { name: string, url: string, security: string, official: boolean } {
  const declared = model?.main?.[KIT]?.publisher || {}

  const name = declaredText(declared.name) || PUBLISHER
  const own = PUBLISHER === name

  return {
    name,
    url: declaredText(declared.url) || (own ? PUBLISHER_URL : ''),
    security: declaredText(declared.security) || (own ? SECURITY_EMAIL : ''),
    official: true === declared.official,
  }
}


function isDefaultPublisher(model: any): boolean {
  return PUBLISHER === publisherInfo(model).name
}


// Completes "Please report security issues ...".
function securityContact(model: any): string {
  const { name, url, security } = publisherInfo(model)
  return '' !== security ? `to ${security}` :
    `privately to ${name}` + ('' !== url ? ` (${url})` : '')
}


function authorInfo(model: any, target?: string): { name: string, url: string } {
  const perTarget = null == target ? null :
    model?.main?.[KIT]?.target?.[target]?.author

  const declared = (null != perTarget && '' !== (perTarget.name || '')) ?
    perTarget : (model?.main?.[KIT]?.author || {})

  const publisher = publisherInfo(model)

  const name = declaredText(declared.name) || publisher.name

  const url = declaredText(declared.url) ||
    (publisher.name === name ? publisher.url : '')

  return { name, url }
}


function contributorList(model: any): { name: string, url: string }[] {
  return each(model?.main?.[KIT]?.contributor || {})
    .filter((c: any) => null != c && null != c.name && '' !== c.name)
    .map((c: any) => ({
      name: String(c.name),
      url: null != c.url && '' !== c.url ? String(c.url) : '',
    }))
}

function envToken(name: any): string {
  return String(name || '').toUpperCase().replace(/[^A-Z0-9]+/g, '_').replace(/^_+|_+$/g, '')
}


function envName(model: any): string {
  return envToken(model.name)
}

export {
  sdkName,
  PUBLISHER,
  PUBLISHER_URL,
  SECURITY_EMAIL,
  GENERATOR_URL,
  LANG_LABEL,
  langLabel,
  originName,
  repoInfo,
  diagramHref,
  releaseBranch,
  apiName,
  packageName,
  hasPackageName,
  installCommand,
  registryState,
  isPublished,
  registryName,
  registryLabel,
  registryNote,
  vendorCommand,
  pkgDescription,
  tomlString,
  nonAffiliation,
  keywords,
  publisherInfo,
  isDefaultPublisher,
  securityContact,
  authorInfo,
  contributorList,
  envName,
  envToken,
  goModule,
  goVersion,
  goPackageIdent,
  packageVersion,
  docsSiteUrl,
}
