import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'


const PKG = Path.resolve(__dirname, '..')

// What a key of a case takes: a part of the form by its name, one of these values, or,
// as null, whatever the case says.
type Takes = string | any[] | null

// A family of shared cases, which one runner of each target reads.
type Family = {
  sets: Record<string, any[]>,
  // The files that a target's runner is made of.
  runners: Record<string, string[]>,
  // The keys that each part of a case may have, from the part `case` on.
  form: Record<string, Record<string, Takes>>,
  // The parts that state facts of the model, which a runner lays over its own unread.
  facts: string[],
  // The error codes that no page documents.
  unwritten: string[],
}


// Each key of a case, and each value that the form does not have for its key.
function walked(form: Family['form'], part: string, node: any): { keys: string[], unknown: string[] } {
  const keys: string[] = []
  const unknown: string[] = []
  for (const one of [node].flat().filter((each) => null != each && 'object' === typeof each)) {
    for (const [key, value] of Object.entries<any>(one)) {
      const at = part + '.' + key
      const takes = form[part][key]
      keys.push(at)
      if (undefined === takes) unknown.push(at)
      else if (Array.isArray(takes)) unknown.push(...[value].flat().filter((each) => !takes.includes(each)).map((each) => at + ' ' + each))
      else if (null != takes) {
        const inner = walked(form, takes, value)
        keys.push(...inner.keys)
        unknown.push(...inner.unknown)
      }
    }
  }
  return { keys, unknown }
}


// Holds the cases of a family to its form, and each target's runner to that.
function formSuite(suite: string, { sets, runners, form, facts, unwritten }: Family): void {
  const all = Object.values(sets).flat()

  describe(suite, () => {

    for (const [name, set] of Object.entries(sets)) {

      test(name + ': the cases are data, each with a name of its own', () => {
        const text = JSON.stringify(set)
        deepStrictEqual(JSON.parse(text), set)
        ok(!text.includes('\\u0000'), 'a case holds a U+0000')
        const names = set.map((kase) => kase.name)
        deepStrictEqual(names.filter((one, i) => i !== names.indexOf(one)), [])
      })

      test(name + ': a case has no key and no value that the runner does not know', () => {
        deepStrictEqual(set.flatMap((kase) => walked(form, 'case', kase).unknown.map((what) => kase.name + ': ' + what)), [])
      })
    }

    test('each key of the form has a case that uses it', () => {
      const used = walked(form, 'case', all).keys
      deepStrictEqual(Object.entries(form).flatMap(([part, keys]) => Object.keys(keys).map((key) => part + '.' + key))
        .filter((key) => !used.includes(key)), [])
    })

    test('a page documents each error code that a case expects, but those that none does', () => {
      const pages = ['reference', 'how-to'].map((name) => Path.join(PKG, '..', 'docs', name)).flatMap((folder) =>
        Fs.readdirSync(folder).filter((file) => file.endsWith('.md'))
          .map((file) => Fs.readFileSync(Path.join(folder, file), 'utf8'))).join('\n')
      const codes = all.flatMap((kase) => kase.steps).map((step) => step.out?.err?.code)
      deepStrictEqual([...new Set(codes)].filter((code) => null != code && !pages.includes('`' + code + '`')).sort(), unwritten)
    })

    for (const [target, files] of Object.entries(runners)) {
      test(target + ': the runner reads each key of the form, in less than 350 lines a file', () => {
        const sources = files.map((file) => Fs.readFileSync(
          Path.join(PKG, 'project', '.sdk', 'tm', target, ...file.split('/')), 'utf8'))
        const keys = Object.entries(form).filter(([part]) => !facts.includes(part)).flatMap(([, held]) => Object.keys(held))
        deepStrictEqual(keys.filter((key) => !new RegExp('\\b' + key + '\\b').test(sources.join('\n'))), [])
        deepStrictEqual(sources.map((source) => source.split('\n').length).filter((length) => 350 <= length), [])
      })
    }

    test('each kind of check has a case that it must find something in', () => {
      const controls = all.map((kase) => kase.control).filter((one) => null != one)
      deepStrictEqual([...new Set(controls)].sort(), [...form.case.control as string[]].sort())
    })
  })
}


export {
  formSuite,
}
