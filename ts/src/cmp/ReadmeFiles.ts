import { Content, camelify } from 'jostraca'
import { cmp } from '../helpers/component'

import { KIT, getModelPath } from '../types'
import { atTier } from '../helpers/codec'
import { codeCell } from '../helpers/doctext'
import { wrapText } from '../helpers/text'
import {
  carriedItems, carriedUses, entityOps, entitySession, entitySlots, handlePoints, linkFact, sendsData, slotMedia,
} from '../helpers/opShape'
import type { BinarySlot, OpShapeItem, SlotOptions, SlotWay } from '../helpers/opShape'
import { fileCallItems, isIfMatch, sessionMatchItems, slotMatchItems } from '../helpers/opExample'
import { featureDocs, codeList } from './FeatureDocs'
import { optionPath } from '../helpers/optionkey'


type FileMethod = 'bytes' | 'put' | 'info' | 'stream' | 'open' | 'pipe' | 'save' | 'saveInto'

type ResumeMethod = 'token'

type LinkMethod = 'link'

type PluginMethod = ResumeMethod | LinkMethod

type SessionMethod = 'send' | 'token' | 'resume'

type FileMethodDoc = {
  // The method as prose names it, such as `bytes()`.
  name: string
  sig: string
  returns: string
  desc: string
}

// What a target writes in its own idiom; everything else here is shared. `read` is a read of
// a slot by a load, and `made` by an operation that takes the entity's match as its data.
type FileLang = {
  fence: string
  data: string
  handle: (slot: string) => string
  methods: Record<FileMethod, FileMethodDoc> & Partial<Record<PluginMethod, FileMethodDoc>>
  control?: string
  // What gives a file at a URL that the caller holds, and the options it takes.
  far?: string
  farOptions?: string
  read?: string
  made?: string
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

const PLUGIN_METHODS: Record<string, (FileMethod | PluginMethod)[]> = {
  stream: ['stream', 'open', 'pipe'],
  fs: ['save', 'saveInto'],
  resume: ['token'],
  indirect: ['link'],
}

// The ways in which a handle moves a slot's bytes by a link.
const LINK_WAYS: SlotWay[] = ['read', 'write']

// The plugin that speaks each session dialect, and how prose names it.
const SESSION_DIALECT: Record<string, { plugin: string, name: string }> = {
  tus: { plugin: 'session-tus', name: '`tus` 1.0.0' },
  ietf: { plugin: 'session-rufh', name: 'the IETF draft "Resumable Uploads for HTTP"' },
}


// Whether a target's SDK ships a plugin, which names its source there by target.
function shipsPlugin(plugin: any, target: any): boolean {
  const def = plugin?.def ?? {}
  return 0 === Object.keys(def).length || null != def[target?.origname || target?.name]
}


// The handle methods a target's SDK carries: the two of core, then what the
// binary feature and the plugins the project turned on add. `links` holds the
// ways in which its handles move bytes by a link, where they do.
function fileMethods(model: any, target: any): {
  feature: boolean, plugins: string[], methods: (FileMethod | PluginMethod)[], links?: SlotWay[]
} {
  const feature = featureDocs(model, target).some((f: any) => 'binary' === f.name)
  const active: any = !feature ? {} : getModelPath(model,
    `main.${KIT}.feature.binary.plugin`, { required: false }) || {}
  const plugins = Object.keys(active).filter((name) => shipsPlugin(active[name], target)).sort()
  const methods: (FileMethod | PluginMethod)[] = [...CORE_METHODS]
  if (feature) {
    methods.push('info')
    for (const plugin of plugins) {
      methods.push(...(PLUGIN_METHODS[plugin] || []))
    }
  }
  return { feature, plugins, methods, ...(plugins.includes('indirect') ? { links: LINK_WAYS } : {}) }
}


// Whether a slot's bytes move one way by a link: all of them, or, beside a
// direct write with a bound, those above it.
function byLink(slot: BinarySlot, way: SlotWay): boolean {
  return null != slot.link?.[way] && (null == slot[way] || ('write' === way && null != slot.max))
}


function callCell(call: { op: string, action?: string }): string {
  return codeCell(call.op) + (null == call.action || '' === call.action ? '' :
    ' (action ' + codeCell(call.action) + ')')
}


function movesBy(slot: BinarySlot, way: SlotWay): string {
  const link = byLink(slot, way) ? callCell(slot.link![way]!) + ', by a link' : ''
  return null == slot[way] ? link :
    '`' + slot[way] + '`' + ('' === link ? '' : '; above the size bound, ' + link)
}


// The slots a handle moves one way, by an operation that takes the bytes or by a link.
function slotsMoved(slots: BinarySlot[], way: SlotWay): BinarySlot[] {
  return slots.filter((slot) => '' !== movesBy(slot, way))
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
function coreSentence(lang: FileLang, feature: boolean, token: boolean, ranged: boolean, linked: boolean,
  buffer: string | null): string {
  const m = lang.methods
  const quiet = [m.info.name, ...(token && null != m.token ? [m.token.name] : [])]
  return feature ?
    'While the `binary` feature is inactive, ' + m.bytes.name + ' reads the whole content' +
    (ranged ? ' and refuses a range, ' : ', ') + m.put.name + ' sends its source without conditions, ' +
    codeListOf(quiet) + (1 === quiet.length ? ' answers' : ' answer') + ' nothing, and every ' +
    'other method fails with `binary_feature_inactive`' +
    (linked ? ', as ' + m.bytes.name + ' and ' + m.put.name + ' do for a slot moved by a link' : '') + '.' :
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


// The target's examples of these slots, the read of one that a load answers first.
function fileExamples(lang: FileLang, entity: any, slots: BinarySlot[], one: 'a' | 'the'): string[] {
  const made = slots.find(sendsData)
  const examples: [string, string | undefined, BinarySlot | undefined, SlotWay][] = [
    [`Read ${one} slot`, lang.read, slotsMoved(slots.filter((s) => !sendsData(s)), 'read')[0], 'read'],
    [`Read the file that \`${made?.read}\` answers`, lang.made, made, 'read'],
    [`Write ${one} slot`, lang.write, slotsMoved(slots, 'write')[0], 'write'],
  ]
  return examples.flatMap(([intro, code, slot, way]) => null == code || null == slot ? [] :
    [`${intro}:

\`\`\`${lang.fence}
${code}
\`\`\`

${tagNote(slotMatchItems(entity, slot, way))}`])
}


// The entities whose files a README shows: the first that has a slot, and each that has no
// other call than its slots' handles.
function fileEntities(entities: any[], opts: SlotOptions = {}): any[] {
  const first = entities.find((e: any) => 0 < entitySlots(e, opts).length)
  return entities.filter((e: any) => e === first ||
    (0 === entityOps(e).length && entitySlots(e).some(sendsData)))
}


// Whether a slot's link can be asked for again. One that a create, an update or a list
// answered with is only in that record.
function askable(link: { op: string, action: string }): boolean {
  return '' !== link.action || 'load' === link.op
}


function slotNames(slots: BinarySlot[]): string {
  return codeListOf(slots.map((slot) => slotName(slot.name)))
}


function slotsAre(slots: BinarySlot[]): string {
  return (1 === slots.length ? 'The slot ' : 'The slots ') + slotNames(slots) +
    (1 === slots.length ? ' is' : ' are')
}


// What a handle does where an operation answers with a link to the bytes.
function linkNote(entity: any, slots: BinarySlot[], lang: FileLang): string {
  const read = slots.filter((slot) => byLink(slot, 'read'))
  const written = slots.filter((slot) => byLink(slot, 'write'))
  const ways = [...read.map((slot) => ({ slot, way: 'read' as SlotWay })),
    ...written.map((slot) => ({ slot, way: 'write' as SlotWay }))]
  if (0 === ways.length) {
    return ''
  }
  const held = ways.filter(({ slot, way }) => !askable(slot.link![way]!))
  const over = written.filter((slot) => null != slot.write)
  const told = written.map((slot) => ({ slot, call: linkFact(entity, slot, 'write')?.complete }))
    .filter(({ call }) => null != call?.op)

  return `${0 === read.length ? '' : `${slotsAre(read)} read by a link: an operation answers with the URL of
the file, often at another host, and the handle downloads the file from there
in the same call.

`}${0 === written.length ? '' : `${slotsAre(written)} written by a link${0 === over.length ? '' :
    over.length === written.length ? ' where the file is above the size bound' :
      ` (${slotNames(over)} where the file is above the size bound)`}: an operation
answers with a URL that takes the file, and the handle uploads the file there in the
same call, with the method, the headers and the form fields that the link states.
${told.map(({ slot, call }) => `After it uploads ${slotName(slot.name)}, the handle calls ${callCell(call)},
which ends the upload. A program that uploads the file itself makes both calls itself:
the one that answers with the link, and this one.
`).join('')}
`}A host that is not one of the API's gets neither the client's headers nor its
credential, and nothing it answers becomes a record.
${held.length === ways.length ? '' : `The handle asks for another link where one is refused, or where one from an earlier
answer is about to expire. The entity's match gives the operation its path, query and
header arguments; what else the operation takes goes in the call's \`args\` option, a
plain object.
`}${0 === held.length ? '' : `The link of ${codeListOf([...new Set(held.map(({ slot }) => slotName(slot.name)))])} is only in the record that its operation answered with,
so the handle asks for no other.
`}${null == lang.far ? '' : `For a file at a URL that you hold, ${lang.far} has these methods
too, except \`link()\`.${null == lang.farOptions ? '' : ' ' + lang.farOptions}
`}
`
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
  const { links } = fileMethods(props.ctx$.model, props.target)

  Content(`### Headers and cookies

Pass each of these beside the operation's other arguments, under the name in
the first column. The request sends it as the header or cookie named.${
  0 === carriedItems(handlePoints(props.entity, { links })).length ? '' : `
A slot's handle, or an upload session, takes it from the entity's match.`}

| Argument | Sent as | Operations | Required |
| --- | --- | --- | --- |
`)

  for (const it of carried) {
    const uses = it.uses.map((use) => codeCell(use.op) +
      (null == use.action ? '' : ' (action ' + codeCell(use.action) + ')')).join(', ')
    const required = !it.optional ? 'Yes' :
      null == it.requiredBy ? 'No' : 'On ' + it.requiredBy.map(codeCell).join(', ')
    Content(`| ${codeCell(it.name)} | ${it.in} ${codeCell(it.wire!)} | ${uses} | ${required} |
`)
  }

  Content(`
`)
})


// An entity's slots, the handle's methods, and a read and a write.
const ReadmeRefSlots = cmp(function ReadmeRefSlots(props: any) {
  const { target, entity, ctx$ } = props
  const lang: FileLang = props.lang
  const { feature, plugins, methods, links } = fileMethods(ctx$.model, target)
  const slots = entitySlots(entity, { links })

  if (0 === slots.length || !atTier(target, 'encoded')) {
    return
  }

  const rows = slots.map((slot: any) => ({ slot, media: slotMedia(entity, slot) }))
  const bounded = rows.some((r: any) => null != r.media.max)
  const kept = slots.filter((slot) => !sendsData(slot))
  const made = slots.filter(sendsData)

  Content(`### Files

${0 < kept.length ?
      `This entity keeps file content in ${1 === slots.length ? 'a binary slot' : 'binary slots'} beside its record.` :
      1 === slots.length ? 'An operation of this entity answers a file, which a binary slot reads.' :
        'Operations of this entity answer files, which binary slots read.'} A slot's
bytes never enter ${lang.data}: they move through the slot's handle,
\`${lang.handle((kept[0] ?? slots[0]).name)}\`, and each call of the handle is one run
of the entity's own operation on the slot's endpoint, so every pipeline
hook and every active feature applies to it. ${HANDLE_ARGS}

| Slot | Read by | Written by | Media type |${bounded ? ' Size bound (bytes) |' : ''}
| --- | --- | --- | --- |${bounded ? ' --- |' : ''}
`)

  for (const r of rows) {
    Content(`| ${slotName(r.slot.name)} | ${movesBy(r.slot, 'read')} | ${
      movesBy(r.slot, 'write')} | ${slotMediaCell(r.media)} |${
      bounded ? ' ' + (r.media.max ?? '') + ' |' : ''}
`)
  }

  if (0 < made.length) {
    const resumes = plugins.includes('resume')
    Content('\n' + wrapText('A slot read by ' + readersOf(made) + ' sends the entity\'s match as the data of ' +
      'that operation: each name that is no argument of the endpoint goes out in the request\'s body, ' +
      'where the endpoint takes one. The call\'s `args` option holds values for that call alone, over those ' +
      'of the match.' + (!feature ? '' : ' The file comes back in one piece. ' + (resumes ?
        'A range, a resume token and a partial file to keep are' : 'A range is') +
        ' refused before anything is sent, with `binary_range_invalid`' +
        (resumes ? ' or `binary_resume_invalid`' : '') + '.')) + '\n')
  }

  const note = linkNote(entity, slots, lang)
  Content(`
${note}#### Handle methods

| Method | Resolves to | Description |
| --- | --- | --- |
`)

  const reads = 0 < slotsMoved(kept, 'read').length
  const ranged = 0 === made.length || reads
  const shown = methods.filter((key) => null != lang.methods[key] && ('link' !== key || '' !== note) &&
    ('token' !== key || ranged))
  for (const key of shown) {
    methodRow(lang.methods[key] as FileMethodDoc)
  }

  const linked = slots.some((slot) => LINK_WAYS.some((way) => null == slot[way] && byLink(slot, way)))
  const core = coreSentence(lang, feature, shown.includes('token'), ranged, linked,
    optionPath(ctx$.model, 'limit.buffer'))
  Content(`
${core}${feature && 0 < plugins.length ? ' This SDK carries the ' +
    codeList(plugins) + ' plugin' + (1 === plugins.length ? '' : 's') + ' of the feature.' : ''}${
    null == lang.control ? '' : '\n' + lang.control}
A slot the entity does not have fails with \`binary_slot_unknown\`, and a
read or a write the slot does not offer with \`binary_slot_direction\`.

`)

  Content(fileExamples(lang, entity, slots, 'a').join(''))

  if (shown.includes('save') && shown.includes('token') && null != lang.resumeOption && reads) {
    ReadmeRefResume({ lang })
  }
})


function methodRow(m: FileMethodDoc): void {
  Content(`| ${codeCell(m.sig)} | ${codeCell(m.returns)} | ${m.desc} |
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


// The README's look at an entity's files: what its slots are, and one call.
const ReadmeEntityFiles = cmp(function ReadmeEntityFiles(props: any) {
  const { target, entity, ctx$ } = props
  const lang: FileLang = props.lang
  const slots = entitySlots(entity, { links: fileMethods(ctx$.model, target).links })

  if (0 === slots.length || !atTier(target, 'encoded')) {
    return
  }

  const kept = slots.filter((slot) => !sendsData(slot))
  const made = slots.filter(sendsData)
  const linked = kept.some((slot) => null != slot.link)
  const does = !linked ? ['reads', 'writes'] : [['reads', 'read'], ['writes', 'write']]
    .filter(([, way]) => 0 < slotsMoved(kept, way as SlotWay).length).map(([verb]) => verb)

  const handle = lang.handle((kept[0] ?? slots[0]).name)
  const example = fileExamples(lang, entity, slots, 'the')[0] ?? ''

  Content(0 < kept.length ? `#### Files

\`${entity.Name}\` keeps file content beside its record, in ${slotsOf(kept)}.
The bytes never enter ${lang.data}; the slot's handle,
\`${handle}\`, ${does.join(' and ')} them.
` : `#### Files

${1 === made.length ? `An operation of \`${entity.Name}\` answers a file` :
      `Operations of \`${entity.Name}\` answer files`}, which ${slotsOf(made)} ${1 === made.length ? 'reads' : 'read'}.
The bytes never enter ${lang.data}; the slot's handle,
\`${handle}\`, sends the entity's match as the data of
\`${made[0].read}\`, and reads them.
`)

  if (0 < kept.length && 0 < made.length) {
    Content('\n' + wrapText('What ' + readersOf(made) + ' answers is a file too, which ' + slotsOf(made) +
      (1 === made.length ? ' reads' : ' read') + '. The handle sends the entity\'s match as the data of ' +
      'that operation.') + '\n')
  }

  Content(`
${example}[REFERENCE.md](REFERENCE.md) lists every method of the handle.

`)
})


// An entity's slots, as prose names them.
function slotsOf(slots: BinarySlot[]): string {
  const named = slots.filter((s) => '' !== s.name).map((s) => slotName(s.name))
  const unnamed = slots.some((s) => '' === s.name)
  return 0 === named.length ? 'its unnamed binary slot' :
    'its binary slot' + (1 === named.length && !unnamed ? ' ' + named[0] :
      's ' + (unnamed ? named.join(', ') + ' and its unnamed one' : codeListOf(named)))
}


// The operations that read these slots, one of which a sentence means.
function readersOf(slots: BinarySlot[]): string {
  const ops = [...new Set(slots.map((s) => '`' + s.read + '`'))]
  return ops.length < 2 ? ops.join('') : ops.slice(0, -1).join(', ') + ' or ' + ops[ops.length - 1]
}


// One line in the features section: which entities the binary feature serves.
const ReadmeFeatureFiles = cmp(function ReadmeFeatureFiles(props: any) {
  const { ctx$, target } = props
  const entities: any = getModelPath(ctx$.model, `main.${KIT}.entity`, { required: false }) || {}
  const { links } = fileMethods(ctx$.model, target)
  const holders = Object.keys(entities).sort()
    .map((key: string) => entities[key])
    .filter((e: any) => null != e && false !== e.active && 0 < entitySlots(e, { links }).length)
  const keeps = holders.filter((e: any) => !entitySlots(e, { links }).every(sendsData))
  const answers = holders.filter((e: any) => entitySlots(e).some(sendsData))
  const names = (ents: any[]) => codeList(ents.map((e: any) => e.Name || camelify(e.name)))

  if (0 < keeps.length) {
    Content(`In this SDK, ${names(keeps)} ${1 === keeps.length ? 'keeps' : 'keep'} file content in
binary slots, which this feature moves with ranges, conditional requests,
progress, cancellation and verified downloads.

`)
  }
  if (0 < answers.length) {
    const one = 1 === answers.flatMap((e: any) => entitySlots(e)).filter(sendsData).length
    const lead = one ? 'an operation of ' + names(answers) + ' answers a file. This feature reads it' :
      'operations of ' + names(answers) + ' answer files. This feature reads each'
    Content(wrapText((0 < keeps.length ? lead[0].toUpperCase() + lead.slice(1) : 'In this SDK, ' + lead) +
      ' in one piece, with conditional requests, progress, cancellation and verified downloads.') + '\n\n')
  }
})


export type {
  FileLang,
  FileMethod,
  FileMethodDoc,
  LinkMethod,
  ResumeMethod,
  SessionMethod,
}

export {
  ReadmeRefFiles,
  ReadmeRefSession,
  ReadmeEntityFiles,
  ReadmeFeatureFiles,
  byLink,
  fileEntities,
  fileMethods,
}
