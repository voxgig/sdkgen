
import { each } from 'jostraca'

import { KIT, nom } from '@voxgig/apidef'

import { surfaceName, surfaceOf } from './surface'
import { fact } from './facts'
import { kindCollection } from './kindCollection'
import { trimChar } from './text'
import { languageFor } from './targetLanguage'
import type { LanguagePackage, PackageInput } from './language'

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


function packageVersion(model: any, target: string): string {
  const declared = model?.main?.[KIT]?.target?.[target]?.publish?.version
  return null != declared && '' !== declared ? String(declared) : '0.0.1'
}


function packageOf(model: any, target: string): LanguagePackage {
  return languageFor(model, target).package ?? {}
}


// `tagsUrl` is read only by the language that asks, so a model that names no
// repository still has a package name.
function packageInput(model: any, target: string): PackageInput {
  const slug = model.name
  return {
    model,
    target,
    slug,
    origin: model.origin || 'voxgig-sdk',
    base: sdkName(slug),
    get tagsUrl() { return repoInfo(model).tagsUrl },
  }
}


// A package released by its tag alone, as its language says or the language
// of the target it wraps does.
function tagOnly(model: any, target: string): boolean {
  if (true === packageOf(model, target).tagged) return true
  const wraps = fact(model.main[KIT].target[target], 'consumes')
  return '' !== wraps && true === packageOf(model, wraps).tagged
}


// A registry named `none` is no registry.
function registryState(model: any, target: string): 'tag' | 'pending' | 'active' | 'inactive' {
  const reg = model?.main?.[KIT]?.target?.[target]?.publish?.registry
  if (null == reg || '' === registryName(model, target) || tagOnly(model, target)) return 'tag'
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

// The registry a target uploads to, or '' for a target released by tag alone.
function registryName(model: any, target: string): string {
  const reg = model?.main?.[KIT]?.target?.[target]?.publish?.registry
  const name = (reg && reg.name) ? String(reg.name) : ''
  return 'none' === name ? '' : name
}

// The target's registry as prose names it: its language's spelling, else the
// name its model gives.
function registryLabel(model: any, target: string): string {
  const name = registryName(model, target)
  return packageOf(model, target).registries?.[name] || name
}


// What an install section says of the target's registry.
function registryNote(model: any, target: string): string {
  const state = registryState(model, target)
  const label = registryLabel(model, target)
  return 'tag' === state ? 'This package is not published to a package registry.' :
    'active' === state ? 'This package is published to ' + label + '.' :
      'This package is ' + ('inactive' === state ? 'not' : 'not yet') + ' published to ' + label + '.'
}

// The install route for a target not on a registry: its language's command
// from the release tag, else a pointer to the tags for a declared registry.
function vendorCommand(model: any, target: string): string {
  const vendor = packageOf(model, target).vendor
  if (null != vendor) {
    return vendor(packageName(model, target), packageInput(model, target))
  }
  const reg = registryName(model, target)
  return '' === reg ? '' : `not yet on ${reg} — install from the git tag: ${repoInfo(model).tagsUrl}`
}

// The API's name fact without a trailing "API", for "the <name> public API".
function apiName(model: any): string {
  const raw = String(fact(model.main[KIT], 'apiName').raw).trim()
  const stripped = (/api$/i.test(raw) ? raw.slice(0, -3) : raw).trim()
  return stripped || nom(model, 'Name') || model.name
}

// The name a target publishes under: the one its model declares under the
// target's own name, else the one its language forms, else `<origin>-<base>`.
function packageName(model: any, target: string): string {
  const x = packageInput(model, target)
  const pkg = packageOf(model, target)
  const declared = model?.main?.[KIT]?.target?.[target]?.publish?.registry?.package
  if (null != declared && '' !== declared) {
    return null == pkg.declared ? String(declared) : pkg.declared(String(declared), x)
  }
  return null == pkg.name ? `${x.origin}-${x.base}` : pkg.name(x)
}


// The project's own name on a registry that scopes names by owner.
function scopedName(model: any): string {
  return `@${model.origin || 'voxgig-sdk'}/${sdkName(model.name)}`
}


// The name of the project's main package: what the target whose language
// claims it declares, else the project's scoped name. An alias is not it.
function mainPackage(model: any): string {
  const targets = model?.main?.[KIT]?.target ?? {}
  const main = Object.keys(targets).find((name: string) => {
    const language = languageFor(model, name)
    return true === language.package?.main && name === language.name
  })
  const declared = null == main ? undefined : targets[main]?.publish?.registry?.package
  return null != declared && '' !== declared ? String(declared) : scopedName(model)
}


// A consumer has a package name where it declares one or its language names it.
function hasPackageName(model: any, target: string): boolean {
  const declared = model?.main?.[KIT]?.target?.[target]
  if ('sdk' === surfaceOf(declared)) {
    return true
  }
  const pkg = declared?.publish?.registry?.package
  return (null != pkg && '' !== pkg) || true === packageOf(model, target).named
}

// The install command for a target. Only a package live on its registry
// gets the registry's command; any other gets the route from the release tag.
function installCommand(model: any, target: string): string {
  if (!isPublished(model, target)) {
    return vendorCommand(model, target)
  }
  const install = packageOf(model, target).install
  return null == install ? '' : install(packageName(model, target), packageInput(model, target))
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
  return trimChar(String(name || '').toUpperCase().replace(/[^A-Z0-9]+/g, '_'), '_')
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
  originName,
  repoInfo,
  diagramHref,
  releaseBranch,
  apiName,
  packageName,
  packageInput,
  mainPackage,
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
  packageVersion,
  docsSiteUrl,
}
