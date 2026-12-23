import { ok } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { SCAFFOLD, apiKit, kitSource } from './generateharness'


const SHAPE = { dir: 'requestshape', file: 'requests.json', slug: 'requests' }

// The targets with entity classes, which are the SDKs and not their consumers.
const SDKS = Fs.readdirSync(Path.join(SCAFFOLD, 'src', 'cmp')).filter((target) =>
  Fs.existsSync(Path.join(SCAFFOLD, 'src', 'cmp', target, `Entity_${target}.ts`))).sort()

let source: Promise<string> | null = null


// The source makeModel takes as `api`, for the definition in
// test/fixture/requestshape: apidef reads it once a process.
function requestSource(): Promise<string> {
  return source = source ?? (async () => {
    const guide = Path.resolve(__dirname, '..', 'test', 'fixture', SHAPE.dir, 'guide.aontu')
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-requestshape-'))
    try {
      return kitSource(SHAPE.slug, await apiKit(dir, SHAPE, Fs.readFileSync(guide, 'utf8')))
    }
    finally {
      Fs.rmSync(dir, { recursive: true, force: true })
    }
  })()
}


type Member = { name: string, optional: boolean }


// The text between `open` and the first `close` after it.
function after(text: string, open: string, close: string): string {
  const at = text.indexOf(open)
  ok(0 <= at, 'no declaration opens with ' + JSON.stringify(open))
  return text.slice(at + open.length).split(close)[0]
}


// The text between `close` and the last `open` before it, for a declaration
// that names its type last.
function before(text: string, open: string, close: string): string {
  const at = text.indexOf(close)
  ok(0 <= at, 'no declaration closes with ' + JSON.stringify(close))
  return text.slice(0, at).split(open).pop()!
}


// A member per line that `name` matches, by its first group that did.
function members(text: string, name: RegExp, optional: RegExp): Member[] {
  return text.split('\n').flatMap((line) => {
    const m = name.exec(line)
    return null == m ? [] : [{ name: m[1] ?? m[2], optional: optional.test(line) }]
  })
}


// The names a language cannot spell, which it writes in a comment on the type.
function noted(text: string, decl: string): Member[] {
  const lead = text.slice(0, text.indexOf(decl)).split('\n\n').pop()!
  const names = /names are not identifiers: (.*)\.\n/.exec(lead)?.[1].split(', ') ?? []
  return names.map((n) => ({ name: JSON.parse(n.replace(' (required)', '')), optional: !n.endsWith(')') }))
}


const NEVER = /$^/
const snake = (type: string) => type.replace(/([a-z])([A-Z])/g, '$1_$2').toLowerCase()

type Typed = {
  file: RegExp
  read: (text: string, type: string) => Member[]
  // Its types mark no member optional, or write each name in a case of their own.
  unmarked?: boolean
  recased?: boolean
}


// Every target that generates request types, and how to read one back.
const TYPED: Record<string, Typed> = {
  c: {
    file: /^entity\/types\.h$/, recased: true,
    read: (text, type) => members(before(text, 'typedef struct {', `} ${type};`), /(\w+);/, /\/\/ optional/),
  },
  cpp: {
    file: /_types\.hpp$/,
    read: (text, type) => [...members(after(text, `struct ${type} {`, '\n};'), /(\w+);/, /\/\/ optional/),
      ...noted(text, `struct ${type} {`)],
  },
  csharp: {
    file: /^core\/\w+Types\.cs$/,
    read: (text, type) => [...members(after(text, `record ${type}\n{`, '\n}'), /(\w+) \{ get/, /\? \w+ \{ get/),
      ...noted(text, `public record ${type}\n`)],
  },
  elixir: {
    file: /_types\.ex$/,
    read: (text, type) => members(before(text, '@typedoc', `@type ${snake(type)} ::`), /\* `"(.+)"`/, /\(optional/),
  },
  go: {
    file: /^entity\/types\.go$/,
    read: (text, type) => members(after(text, `type ${type} struct {`, '\n}'), /json:"([^",]+)/, /,omitempty"/),
  },
  java: {
    file: /^core\/\w+Types\.java$/, unmarked: true,
    read: (text, type) => [...members(after(text, `record ${type}(`, ') {}').replace(/ (\w+)(?=, |$)/g, ' $1;\n'),
      / (\w+);$/, NEVER), ...noted(text, `  public record ${type}(`)],
  },
  js: {
    file: /^src\/\w+Types\.js$/,
    read: (text, type) => text.includes(`{Object} ${type}\n`) ?
      members(after(text, `{Object} ${type}\n`, '*/'), /\} \[?(\w+)/, /\} \[/) :
      members(after(text, `@typedef ${type}\n * @type {{\n`, '}}'), /^ +(?:"(.+)"|(\w+))\??: /, /^ +\S+\?: /),
  },
  kotlin: {
    file: /^core\/\w+Types\.kt$/, unmarked: true,
    read: (text, type) => [...members(after(text, `class ${type}(`, '\n').replace(/, val /g, '\nval '),
      /val `?(\w+)/, NEVER), ...noted(text, `  data class ${type}(`)],
  },
  lua: {
    file: /_types\.lua$/,
    read: (text, type) => members(after(text, `---@class ${type}\n`, '\n\n'), /@field (?:\["(.+)"\]|(\w+))/,
      /@field \S+\? /),
  },
  php: {
    file: /^types\/\w+Types\.php$/,
    read: (text, type) => [...members(after(text, `class ${type}\n{`, '\n}'), /\$(\w+)/, / = null;/),
      ...noted(text, `class ${type}\n`)],
  },
  py: {
    file: /_types\.py$/,
    read: (text, type) => ['Required', 'Optional', ''].flatMap((part) => {
      const decl = new RegExp(`^(?:class ${type + part}\\(.*|${type + part} = TypedDict\\(.*)\\n(?: {4}.*\\n)*.*`, 'm')
        .exec(text)?.[0]
      return null == decl ? [] :
        members(decl, /^ {4}(?:"(.+)"|(\w+)): /, /total=False/.test(decl) ? /./ : NEVER)
    }),
  },
  rb: {
    file: /_types\.rb$/,
    read: (text, type) => members(before(text, '\n\n', `  ${type} = Struct.new(`).replace(/\n.*@return/g, ' @return'),
      /@!attribute \[rw\] (\S+)/, /, nil\]/),
  },
  rust: {
    file: /^entity\/types\.rs$/, recased: true,
    read: (text, type) => members(after(text, `struct ${type} {`, '\n}'), /pub (?:r#)?(\w+):/, /: Option</),
  },
  scala: {
    file: /^core\/\w+Types\.scala$/, unmarked: true,
    read: (text, type) => [...members(after(text, `class ${type}(`, '\n').replace(/, (?=`?\w+`?: )/g, '\n'),
      /^`?(\w+)`?: /, NEVER), ...noted(text, `  final case class ${type}(`)],
  },
  swift: {
    file: /\/\w+Types\.swift$/, recased: true,
    read: (text, type) => members(after(text, `struct ${type} {`, '\n}'), /var `?(\w+)/, /\?(?: {2}\/\/.*)?$/),
  },
  ts: {
    file: /^src\/\w+Types\.ts$/,
    read: (text, type) => members(after(text, `interface ${type} {`, '\n}'), /^ {2}(?:"(.+)"|(\w+))\??: /, /^ {2}\S+\?: /),
  },
}


// What `type` takes in the target's generated types, as `asDeclared` writes it.
function typeMembers(target: string, files: Record<string, string>, type: string): string[] {
  const found = Object.entries(files).find(([name]) =>
    name.startsWith(target + '/') && TYPED[target].file.test(name.slice(target.length + 1)))
  ok(null != found, target + ' generated no types file')
  return asDeclared(target, TYPED[target].read(found![1], type)
    .map((m) => m.name + (m.optional ? '?' : '')))
}


// The names on the wire, `?` after an optional one, as far as the target's
// types hold them.
function asDeclared(target: string, names: string[]): string[] {
  const { unmarked, recased } = TYPED[target]
  return names.map((name) => unmarked ? name.replace(/\?$/, '') : name)
    .map((name) => recased ? name.toLowerCase().replace(/[^a-z0-9?]/g, '') : name).sort()
}


export {
  SDKS,
  TYPED,
  asDeclared,
  requestSource,
  typeMembers,
}
