import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { LINK_CASES, LINK_SESSION_CASES } from './linkcases'


const PKG = Path.resolve(__dirname, '..')

const SETS: Record<string, any[]> = { link: LINK_CASES, session: LINK_SESSION_CASES }

// What a target's runner is made of: what it has in common with others, and its own part.
const RUNNERS: Record<string, string[]> = {
  ts: ['test/feature/binary/CorpusSupport.ts', 'test/feature/binary/LinkCorpus.test.ts'],
  js: ['test/feature/binary/CorpusSupport.js', 'test/feature/binary/LinkCorpus.test.js'],
  go: ['corpus_case', 'corpus_support', 'link_corpus'].map((name) => 'test/feature/binary/' + name + '_test.go'),
}

// What a link's fact in the model says stands somewhere in an answer, and more.
const PARTS = ['url', 'expires', 'method', 'headers', 'fields', 'digest']

// Each key that a case may have, by the part of it that has the key.
const FORM: Record<string, string[]> = {
  case: ['name', 'slot', 'fact', 'plugin', 'feature', 'options', 'origin', 'file', 'secret', 'control', 'steps'],
  slot: ['way', 'kind', 'method', 'session', 'direct', 'complete', 'form', 'apart'],
  fact: [...PARTS, 'dir', 'media', 'origins', 'session', 'send', 'complete'],
  origin: ['api', 'far', 'other'],
  file: ['size'],
  step: ['do', 'opts', 'ctrl', 'source', 'token', 'own', 'client', 'wire', 'out'],
  client: ['options', 'feature'],
  wire: ['req', 'res'],
  req: ['to', 'op', 'url', 'bare', 'method', 'headers', 'body', 'has', 'lacks'],
  res: ['link', 'record', 'status', 'headers', 'body', 'lost', 'delay'],
  link: [...PARTS, 'part'],
  // Bytes as a case writes them, wherever it does.
  body: ['json', 'pad', 'from', 'size', 'type'],
  out: ['err', 'bytes', 'info', 'token', 'link', 'record', 'kept', 'took'],
  err: ['code', 'status', 'has', 'lacks'],
}

// What the parts of a case are, and the values that a key takes.
const VALUES: Record<string, any[]> = {
  way: ['read', 'write'],
  kind: ['action', 'load', 'record'],
  session: ['graph', 'google', 'ietf', 'tus'],
  do: ['bytes', 'put', 'link', 'abort', 'call'],
  to: ['api', 'far', 'other'],
  op: ['link', 'complete', 'direct', 'file'],
  control: ['bare', 'secret', 'wire'],
}


function unknown(kase: any): string[] {
  const out: string[] = []
  const held = (part: string, node: any) => {
    if (null == node || 'object' !== typeof node) return
    for (const [key, value] of Object.entries<any>(node)) {
      if (!FORM[part].includes(key)) out.push(part + '.' + key)
      const known = 'fact' === part ? undefined : VALUES[key]
      if (null != known && !known.includes(value)) out.push(part + '.' + key + ' ' + value)
    }
  }
  held('case', kase);
  ['slot', 'origin', 'file'].forEach((part) => held(part, kase[part]));
  [kase.fact].flat().forEach((fact) => held('fact', fact))
  for (const step of kase.steps) {
    held('step', step)
    held('client', step.client)
    held('out', step.out)
    held('err', step.out?.err);
    [step.source, step.out?.bytes].forEach((bytes) => held('body', bytes))
    for (const { req, res, ...more } of step.wire ?? []) {
      held('wire', more)
      held('req', req)
      held('res', res)
      held('link', res?.link);
      [req?.body, res?.body].forEach((bytes) => held('body', bytes))
    }
  }
  return out
}


describe('linkcases', () => {

  for (const [name, set] of Object.entries(SETS)) {

    test(name + ': the cases are data, each with a name of its own', () => {
      const text = JSON.stringify(set)
      deepStrictEqual(JSON.parse(text), set)
      ok(!text.includes('\\u0000'), 'a case holds a U+0000')
      const names = set.map((kase) => kase.name)
      deepStrictEqual(names.filter((one, i) => i !== names.indexOf(one)), [])
    })

    test(name + ': a case has no key and no value that the runner does not know', () => {
      deepStrictEqual(set.flatMap((kase) => unknown(kase).map((what) => kase.name + ': ' + what)), [])
    })
  }

  test('a page documents each error code that a case expects, but those of the allow options', () => {
    const pages = ['reference', 'how-to'].map((name) => Path.join(PKG, '..', 'docs', name)).flatMap((folder) =>
      Fs.readdirSync(folder).filter((file) => file.endsWith('.md'))
        .map((file) => Fs.readFileSync(Path.join(folder, file), 'utf8'))).join('\n')
    const codes = Object.values(SETS).flat().flatMap((kase) => kase.steps).map((step) => step.out?.err?.code)
    deepStrictEqual([...new Set(codes)].filter((code) => null != code && !pages.includes('`' + code + '`')).sort(),
      ['point_op_allow', 'spec_method_allow'])
  })

  for (const [target, files] of Object.entries(RUNNERS)) {
    test(target + ': the runner reads each key of the form, in less than 350 lines a file', () => {
      const sources = files.map((file) => Fs.readFileSync(
        Path.join(PKG, 'project', '.sdk', 'tm', target, ...file.split('/')), 'utf8'))
      const keys = Object.values(FORM).flat().filter((key) => !FORM.fact.includes(key))
      deepStrictEqual(keys.filter((key) => !new RegExp('\\b' + key + '\\b').test(sources.join('\n'))), [])
      deepStrictEqual(sources.map((source) => source.split('\n').length).filter((length) => 350 <= length), [])
    })
  }

  test('each kind of check has a case that it must find something in', () => {
    const controls = Object.values(SETS).flat().map((kase) => kase.control).filter((one) => null != one)
    deepStrictEqual([...new Set(controls)].sort(), [...VALUES.control].sort())
  })
})
