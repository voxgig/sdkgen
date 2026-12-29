import { Content, camelify } from 'jostraca'
import { cmp } from '../helpers/component'

import { KIT, getModelPath } from '../types'
import { atTier } from '../helpers/codec'
import {
  carriedItems, carriedUses, entitySession, entitySlots, handlePoints, slotMedia,
} from '../helpers/opShape'
import type { BinarySlot, OpShapeItem } from '../helpers/opShape'
import { fileCallItems, isIfMatch, sessionMatchItems, slotMatchItems } from '../helpers/opExample'
import { featureDocs, codeList } from './FeatureDocs'
import { optionPath } from '../helpers/optionkey'


type FileMethod = 'bytes' | 'put' | 'info' | 'stream' | 'open' | 'pipe' | 'save' | 'saveInto'

type ResumeMethod = 'token'

type SessionMethod = 'send' | 'token' | 'resume'

type FileMethodDoc = {
  // The method as prose names it, such as `bytes()`.
  name: string
  sig: string
  returns: string
  desc: string
}

// What a target writes in its own idiom; everything else here is shared.
type FileLang = {
  fence: string
  data: string
  handle: (slot: string) => string
  methods: Record<FileMethod, FileMethodDoc> & Partial<Record<ResumeMethod, FileMethodDoc>>
  control?: string
  read?: string
  write?: string
  // The save() option that keeps a broken download's partial, where a failed
  // save's error holds a token, and what takes one: an option of save(), by
  // `resume`, or a call of its own, by `call`.
  resumeOption?: { keep: string, error: string, resume?: string, call?: string }
  resume?: string
  session?: Record<SessionMethod, FileMethodDoc>
  sessionExample?: string
}


const CORE_METHODS: FileMethod[] = ['bytes', 'put']

const PLUGIN_METHODS: Record<string, (FileMethod | ResumeMethod)[]> = {
  stream: ['stream', 'open', 'pipe'],
  fs: ['save', 'saveInto'],
  resume: ['token'],
}

// The plugin that speaks each session dialect, and how prose names it.
const SESSION_DIALECT: Record<string, { plugin: string, name: string }> = {
  tus: { plugin: 'session-tus', name: '`tus` 1.0.0' },
  ietf: { plugin: 'session-rufh', name: 'the IETF draft "Resumable Uploads for HTTP"' },
}


// The handle methods a target's SDK carries: the two of core, then what the
// binary feature and the plugins the project turned on add.
function fileMethods(model: any, target: any): {
  feature: boolean, plugins: string[], methods: (FileMethod | ResumeMethod)[]
} {
  const feature = featureDocs(model, target).some((f: any) => 'binary' === f.name)
  const plugins = !feature ? [] : Object.keys(getModelPath(model,
    `main.${KIT}.feature.binary.plugin`, { required: false }) || {}).sort()
  const methods: (FileMethod | ResumeMethod)[] = [...CORE_METHODS]
  if (feature) {
    methods.push('info')
    for (const plugin of plugins) {
      methods.push(...(PLUGIN_METHODS[plugin] || []))
    }
  }
  return { feature, plugins, methods }
}


// Names already in code spans, listed as prose.
function codeListOf(names: string[]): string {
  return names.length < 2 ? names.join('') :
    names.slice(0, -1).join(', ') + ' and ' + names[names.length - 1]
}


function slotName(name: string): string {
  return '' === name ? '(unnamed)' : '`' + name + '`'
}


function slotMediaCell(media: { read?: string, write?: string }): string {
  if (null != media.read && null != media.write && media.read !== media.write) {
    return '`' + media.read + '` (read), `' + media.write + '` (write)'
  }
  const one = media.read ?? media.write
  return null == one ? '' : '`' + one + '`'
}


// What the handle does while the binary feature is inactive, or, in an SDK
// without it, all it does.
function coreSentence(lang: FileLang, feature: boolean, token: boolean,
  buffer: string | null): string {
  const m = lang.methods
  const quiet = [m.info.name, ...(token && null != m.token ? [m.token.name] : [])]
  return feature ?
    'While the `binary` feature is inactive, ' + m.bytes.name + ' reads the whole content ' +
    'and refuses a range, ' + m.put.name + ' sends its source without conditions, ' +
    codeListOf(quiet) + (1 === quiet.length ? ' answers' : ' answer') + ' nothing, and every ' +
    'other method fails with `binary_feature_inactive`.' :
    m.bytes.name + ' reads the whole content into memory' + (null == buffer ? '' :
      ', within the client\'s `' + buffer + '` option') + ', and ' + m.put.name +
    ' sends content held in memory.'
}


const HANDLE_ARGS = `The entity's match
gives the endpoint's arguments: path parameters, which the record can give
too, and any in the query, a header or a cookie.`


// Follows an example that gives If-Match `*`.
function tagNote(items: OpShapeItem[]): string {
  const tag = items.find(isIfMatch)
  return null == tag ? '' : `With \`*\` for \`${tag.name}\`, the request succeeds only where a file is there
already; with that file's ETag, only while the file is unchanged.

`
}


// The same for the slot an example takes, the first that is read or written.
function slotNote(entity: any, slots: BinarySlot[], way: 'read' | 'write'): string {
  const slot = slots.find((s) => null != s[way])
  return null == slot ? '' : tagNote(slotMatchItems(entity, slot, way))
}


// The sections of an entity's REFERENCE entry on its files: its slots, or
// the upload session it is. Called from inside a target's own reference.
const ReadmeRefFiles = cmp(function ReadmeRefFiles(props: any) {
  ReadmeRefCarried(props)
  ReadmeRefSlots(props)
  ReadmeRefSession(props)
})


// The arguments of an entity's operations that go out as a header or a cookie.
const ReadmeRefCarried = cmp(function ReadmeRefCarried(props: any) {
  const carried = carriedUses(props.entity)
  if (0 === carried.length) {
    return
  }

  const code = (text: string) => '`' + text.replace(/\|/g, '\\|') + '`'

  Content(`### Headers and cookies

Pass each of these beside the operation's other arguments, under the name in
the first column. The request sends it as the header or cookie named.${
  0 === carriedItems(handlePoints(props.entity)).length ? '' : `
A slot's handle, or an upload session, takes it from the entity's match.`}

| Argument | Sent as | Operations | Required |
| --- | --- | --- | --- |
`)

  for (const it of carried) {
    const uses = it.uses.map((use) => code(use.op) +
      (null == use.action ? '' : ' (action ' + code(use.action) + ')')).join(', ')
    const required = !it.optional ? 'Yes' :
      null == it.requiredBy ? 'No' : 'On ' + it.requiredBy.map(code).join(', ')
    Content(`| ${code(it.name)} | ${it.in} ${code(it.wire!)} | ${uses} | ${required} |
`)
  }

  Content(`
`)
})


// An entity's slots, the handle's methods, and a read and a write.
const ReadmeRefSlots = cmp(function ReadmeRefSlots(props: any) {
  const { target, entity, ctx$ } = props
  const lang: FileLang = props.lang
  const slots = entitySlots(entity)

  if (0 === slots.length || !atTier(target, 'encoded')) {
    return
  }

  const { feature, plugins, methods } = fileMethods(ctx$.model, target)
  const rows = slots.map((slot: any) => ({ slot, media: slotMedia(entity, slot) }))
  const bounded = rows.some((r: any) => null != r.media.max)

  Content(`### Files

This entity keeps file content in ${1 === slots.length ? 'a binary slot' : 'binary slots'} beside its record. A slot's
bytes never enter ${lang.data}: they move through the slot's handle,
\`${lang.handle(slots[0].name)}\`, and each call of the handle is one run
of the entity's own operation on the slot's endpoint, so every pipeline
hook and every active feature applies to it. ${HANDLE_ARGS}

| Slot | Read by | Written by | Media type |${bounded ? ' Size bound (bytes) |' : ''}
| --- | --- | --- | --- |${bounded ? ' --- |' : ''}
`)

  for (const r of rows) {
    Content(`| ${slotName(r.slot.name)} | ${null == r.slot.read ? '' : '`' + r.slot.read + '`'} | ${
      null == r.slot.write ? '' : '`' + r.slot.write + '`'} | ${slotMediaCell(r.media)} |${
      bounded ? ' ' + (r.media.max ?? '') + ' |' : ''}
`)
  }

  Content(`
#### Handle methods

| Method | Resolves to | Description |
| --- | --- | --- |
`)

  const shown = methods.filter((key) => null != lang.methods[key])
  for (const key of shown) {
    methodRow(lang.methods[key] as FileMethodDoc)
  }

  const core = coreSentence(lang, feature, shown.includes('token'), optionPath(ctx$.model, 'limit.buffer'))
  Content(`
${core}${feature && 0 < plugins.length ? ' This SDK carries the ' +
    codeList(plugins) + ' plugin' + (1 === plugins.length ? '' : 's') + ' of the feature.' : ''}${
    null == lang.control ? '' : '\n' + lang.control}
A slot the entity does not have fails with \`binary_slot_unknown\`, and a
read or a write the slot does not offer with \`binary_slot_direction\`.

`)

  if (null != lang.read && slots.some((s: any) => null != s.read)) {
    Content(`Read a slot:

\`\`\`${lang.fence}
${lang.read}
\`\`\`

${slotNote(entity, slots, 'read')}`)
  }

  if (null != lang.write && slots.some((s: any) => null != s.write)) {
    Content(`Write a slot:

\`\`\`${lang.fence}
${lang.write}
\`\`\`

${slotNote(entity, slots, 'write')}`)
  }

  if (shown.includes('save') && shown.includes('token') && null != lang.resumeOption &&
    slots.some((s: any) => null != s.read)) {
    ReadmeRefResume({ lang })
  }
})


function methodRow(m: FileMethodDoc): void {
  Content(`| \`${m.sig}\` | \`${m.returns.replace(/\|/g, '\\|')}\` | ${m.desc} |
`)
}


// How a broken download is continued, where the resume plugin is active.
const ReadmeRefResume = cmp(function ReadmeRefResume(props: any) {
  const lang: FileLang = props.lang
  const m = lang.methods
  const opt = lang.resumeOption as { keep: string, error: string, resume?: string, call?: string }
  const save = m.save.name
  const token = (m.token as FileMethodDoc).name
  const taken = null == opt.call ? `Passed to ${save} as its ${opt.resume} option` : `Passed to ${opt.call}`

  Content(`With the \`resume\` plugin, a ${save} whose download breaks asks again for
the rest, from the offset written so far, up to the feature's \`attempts\`
option in all; a file that changed meanwhile restarts from zero, or fails
with \`binary_changed\` where the \`restart\` option is off.
With ${opt.keep}, a ${save} that fails for good leaves its partial
file and a resume token, which ${token} returns and ${opt.error} carries.
${taken}, from this client or another,
the token continues the download once the server answers the same
version and the partial holds the bytes the token binds.

`)

  if (null != lang.resume) {
    Content(`Resume a download:

\`\`\`${lang.fence}
${lang.resume}
\`\`\`

`)
  }
})


// A session entity's upload that survives a broken connection, driven by its
// own methods.
const ReadmeRefSession = cmp(function ReadmeRefSession(props: any) {
  const { target, entity, ctx$ } = props
  const lang: FileLang = props.lang
  const session = entitySession(entity)
  const dialect = null == session ? undefined : SESSION_DIALECT[session.dialect]

  if (null == lang.session || null == dialect || !atTier(target, 'encoded') ||
    !fileMethods(ctx$.model, target).plugins.includes(dialect.plugin)) {
    return
  }

  const m = lang.session

  Content(`### Upload session

This entity is an upload session: an upload that survives a broken
connection, in ${dialect.name}.
Beside its operations it has three methods, which drive the upload through the entity's own operations, so
every pipeline hook and every active feature applies to each request. ${HANDLE_ARGS}

| Method | Resolves to | Description |
| --- | --- | --- |
`)

  for (const key of ['send', 'token', 'resume'] as SessionMethod[]) {
    methodRow(m[key])
  }

  Content(`
${m.send.name} finishes only when the server confirms the whole upload, and
after a failed append it reads the offset the server holds and carries on
from there; the feature's \`session.attempts\` option bounds a whole
${m.send.name}, counting both the failures in a row and each offset the server
moves back. A resumed session refuses, with \`binary_resume_invalid\`
before any append, content whose size differs from the session's, or whose
bytes up to the token's offset, where they can be read again, differ from
those the token binds.

`)

  if (null != lang.sessionExample) {
    Content(`Send content, and resume the upload from its token:

\`\`\`${lang.fence}
${lang.sessionExample}
\`\`\`

${tagNote([...fileCallItems(entity, 'create'), ...sessionMatchItems(entity)])}`)
  }
})


// The README's look at one entity's files: what its slots are, and one call.
const ReadmeEntityFiles = cmp(function ReadmeEntityFiles(props: any) {
  const { target, entity } = props
  const lang: FileLang = props.lang
  const slots = entitySlots(entity)

  if (0 === slots.length || !atTier(target, 'encoded')) {
    return
  }

  const named = slots.filter((s: any) => '' !== s.name).map((s: any) => slotName(s.name))
  const unnamed = slots.some((s: any) => '' === s.name)
  const where = 0 === named.length ? 'its unnamed binary slot' :
    'its binary slot' + (1 === named.length && !unnamed ? ' ' + named[0] :
      's ' + (unnamed ? named.join(', ') + ' and its unnamed one' : codeListOf(named)))
  const reads = null != lang.read && slots.some((s: any) => null != s.read)
  const example = reads ? lang.read : lang.write

  Content(`#### Files

\`${entity.Name}\` keeps file content beside its record, in ${where}.
The bytes never enter ${lang.data}; the slot's handle,
\`${lang.handle(slots[0].name)}\`, reads and writes them.
`)

  if (null != example) {
    Content(`
${reads ? 'Read' : 'Write'} the slot:

\`\`\`${lang.fence}
${example}
\`\`\`
`)
  }

  const note = null == example ? '' : slotNote(entity, slots, reads ? 'read' : 'write')
  Content(`
${note}[REFERENCE.md](REFERENCE.md) lists every method of the handle.

`)
})


// One line in the features section: which entities the binary feature serves.
const ReadmeFeatureFiles = cmp(function ReadmeFeatureFiles(props: any) {
  const { ctx$ } = props
  const entities: any = getModelPath(ctx$.model, `main.${KIT}.entity`, { required: false }) || {}
  const holders = Object.keys(entities).sort()
    .map((key: string) => entities[key])
    .filter((e: any) => null != e && false !== e.active && 0 < entitySlots(e).length)
    .map((e: any) => e.Name || camelify(e.name))

  if (0 === holders.length) {
    return
  }

  Content(`In this SDK, ${codeList(holders)} ${1 === holders.length ? 'keeps' : 'keep'} file content in
binary slots, which this feature moves with ranges, conditional requests,
progress, cancellation and verified downloads.

`)
})


export type {
  FileLang,
  FileMethod,
  FileMethodDoc,
  ResumeMethod,
  SessionMethod,
}

export {
  ReadmeRefFiles,
  ReadmeRefSession,
  ReadmeEntityFiles,
  ReadmeFeatureFiles,
  fileMethods,
}
