
import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import { generateFiles, makeModel, makeRoot, namedEntity } from './generateharness'


type Client = {
  // The generated files that declare the client's members.
  files: RegExp
  // The files where an entity's own functions meet them.
  beside?: RegExp
  // The part of such a file that does, where it declares others too.
  scope?: RegExp
  // What declares a member: its name, then its parameters where the language overloads.
  names: RegExp[]
  // The member as the language tells two of them apart, where that is not its name.
  key?: (name: string, params?: string) => string
  // The entities one of whose generated functions would be `name`.
  entities?: (name: string, planet: string[]) => string[]
}


const JVM = /\/(?:SdkClient|DemoSDK)\.\w+$/

const CLIENTS: Record<string, Client> = {
  c: {
    files: /\/core\/\w+\.h$|\/utility\/struct\/\w+\.h$/,
    beside: /\/entity\/\w+\.c$/,
    names: [/^(?:(?:static|extern|const) )*\w+[ *]+(\w+)(?=\()/gm],
    entities: (name, planet) => planet.map((p) => p.split('planet'))
      .filter(([pre, post]) => pre.length + post.length < name.length && name.startsWith(pre) && name.endsWith(post))
      .map(([pre, post]) => name.slice(pre.length, name.length - post.length)),
  },
  clojure: { files: /\/api\.clj$/, names: [/^\(defn? ([\w-]+)/gm] },
  cpp: {
    files: /\/core\/(?:client|types)\.hpp$/,
    scope: /^class (?:SdkClient|DemoSDK) [^]*?^\};/gm,
    names: [/^ {2}(?!return )(?:[\w:<>*&]+ )+(\w+)(?= *[({=;])/gm],
  },
  csharp: { files: JVM, names: [/^ {4}(?:public|internal|private) [^=;(\n]*?\b(\w+)(?= *[({=;])/gm] },
  elixir: { files: /\/lib\/demo\.ex$/, names: [/^ {2}def (\w+)/gm] },
  go: { files: /_sdk\.go$/, names: [/^func \(sdk \*?\w+\) (\w+)/gm, /^\t([A-Z]\w*) /gm] },
  java: {
    files: JVM,
    names: [/^ {2}(?:public|protected) (?!static)[^=;(\n]*?\b(\w+)\(([^)]*)\)/gm],
    key: (name, params) => name + '(' + params!.replace(/ \w+(?=,|$)/g, '') + ')',
  },
  js: { files: /\/src\/DemoSDK\.js$/, names: [/^ {2}(?:async |static |get )?(\w+)(?=\()/gm, /this\.(_\w+) =/g] },
  kotlin: {
    files: JVM,
    names: [/^ {2}(?:open |override )*fun (\w+)\(([^)]*)\)/gm],
    key: (name, params) => name + '(' + params!.replace(/\w+: /g, '') + ')',
  },
  lua: { files: /_sdk\.lua$/, names: [/^function \w+[.:](\w+)/gm, /self\.(_\w+) =/g] },
  ocaml: { files: /\/sdk_client\.ml$/, names: [/^let (?:rec )?(\w+)/gm] },
  perl: { files: /\/DemoSDK\.pm$/, names: [/^sub (\w+)/gm, /(\{_\w+\}) =/g] },
  php: {
    files: /\/demo_sdk\.php$/,
    names: [/^ {4}[a-z ]+ function &?(\w+)/gm, /^ {4}(?:public|private|protected) [?\w ]*(\$\w+)/gm],
    key: (name) => name.startsWith('$') ? name : name.toLowerCase(),
  },
  py: { files: /\/demo_sdk\/__init__\.py$/, names: [/^ {4}def (\w+)/gm, /self\.(_\w+) =/g] },
  rb: { files: /\/Demo_sdk\.rb$/, names: [/^ {2}def (?:self\.)?(\w+)/gm, /(@_\w+) =/g] },
  rust: { files: /\/core\/sdk\.rs$/, scope: /^impl DemoSDK [^]*?^\}/gm, names: [/\bfn (\w+)/g] },
  scala: {
    files: JVM,
    names: [/^ {2}(?:override )?def (\w+)\(([^)]*)\)/gm],
    key: (name, params) => name + '(' + params!.replace(/\w+: /g, '').replace(/JMap/g, 'java.util.Map') + ')',
  },
  // A bare name the class calls resolves to an accessor of that name.
  swift: { files: JVM, names: [/^ {2}(?:[a-z]+ )*(?:func|let|var) (\w+)/gm, /(?<![.\w]|func |\/\/.*)(?!Demo)([A-Z]\w*)(?=[(.])/g] },
  ts: { files: /\/src\/DemoSDK\.ts$/, names: [/^ {2}(?:async |static |get )?(\w+)(?=\()/gm, /this\.(_\w+) =/g] },
  zig: {
    files: /\/core\/sdk\.zig$/,
    scope: /^pub const DemoSDK = struct \{[^]*?^\};/gm,
    names: [/\bfn (\w+)/g, /^ {4}(\w+): /gm],
  },
}


type Members = Map<string, { name: string, count: number }>


async function members(target: string, model: any, files: RegExp[]): Promise<Members> {
  const { scope, names, key } = CLIENTS[target]
  const generated = await generateFiles(model, makeRoot())
  const found: Members = new Map()
  for (const [path, content] of Object.entries(generated)) {
    const text = !files.some((re) => re.test('/' + path)) ? '' : null == scope ? content : (content.match(scope) ?? []).join('\n')
    for (const m of names.flatMap((re) => [...text.matchAll(re)])) {
      const id = null == key ? m[1] : key(m[1], m[2])
      found.set(id, { name: m[1], count: 1 + (found.get(id)?.count ?? 0) })
    }
  }
  return found
}


const snake = (name: string) => name.replace(/[^\w-]/g, '').replace(/^_+/, '')
  .replace(/([a-z0-9])([A-Z])/g, '$1_$2').replace(/-/g, '_').toLowerCase()


describe('an entity named like a member of the client declares no second one', () => {

  for (const [target, { files, beside, entities }] of Object.entries(CLIENTS)) {
    test(target, async () => {
      const model = makeModel([target])
      const declared = await members(target, model, [files])
      const all = null == beside ? declared : await members(target, model, [files, beside])
      const planet = [...all.keys()].filter((name) => name.includes('planet'))
      const tried = new Set([...declared.values()]
        .flatMap(({ name }) => null == entities ? [snake(name)] : entities(name, planet))
        .filter((name) => /^[a-z](?:[a-z0-9_]*[a-z0-9])?$/.test(name) && null == model.main.kit.entity[name]))
      ok(5 < tried.size, target + ' names ' + declared.size + ' members, which give: ' + [...tried].join(', '))

      const named = await members(target, makeModel([target], undefined, [...tried].map(namedEntity).join('')),
        [files, ...(null == beside ? [] : [beside])])
      deepStrictEqual([...declared.keys()].filter((id) => all.get(id)?.count !== named.get(id)?.count), [])
    })
  }
})
