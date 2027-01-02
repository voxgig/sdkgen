import { formSuite } from './caseform'
import { PARTS_CASES } from './partscases'


// What a case can ask of an upload, or state of an operation: whether it has one such.
const EITHER = [true, false]

const SUITE = 'test/feature/binary/'

formSuite('partscases', {
  sets: { parts: PARTS_CASES },
  runners: {
    ts: [SUITE + 'CorpusSupport.ts', SUITE + 'PartsUploads.ts', SUITE + 'PartsCorpus.test.ts'],
    js: [SUITE + 'CorpusSupport.js', SUITE + 'PartsUploads.js', SUITE + 'PartsCorpus.test.js'],
    go: ['corpus_case', 'corpus_support', 'parts_uploads', 'parts_api', 'parts_corpus'].map((name) => SUITE + name + '_test.go'),
    py: ['corpus_case', 'corpus_support', 'parts_uploads', 'test_parts_corpus'].map((name) => SUITE + name + '.py'),
    php: ['CorpusCase', 'CorpusSupport', 'PartsUploads', 'PartsApi', 'PartsCorpusTest'].map((name) => SUITE + name + '.php'),
    rb: [SUITE + 'corpus_support.rb', SUITE + 'parts_uploads.rb', SUITE + 'parts_corpus_test.rb'],
    perl: ['corpus_support.pm', 'parts_uploads.pm', 'parts_corpus_test.t'].map((name) => 't/feature/binary/' + name),
    lua: ['corpus_support.lua', 'corpus_world.lua', 'parts_uploads.lua', 'parts_corpus_test.lua'].map((name) => SUITE + name),
    java: ['CorpusCase', 'CorpusWire', 'CorpusSupport', 'PartsUploads', 'PartsApi', 'PartsCorpusTest']
      .map((name) => SUITE + name + '.java'),
    kotlin: ['CorpusCase', 'CorpusWire', 'CorpusSupport', 'PartsUploads', 'PartsApi', 'PartsCorpusTest']
      .map((name) => SUITE + name + '.kt'),
    scala: ['CorpusCase', 'CorpusWire', 'CorpusSupport', 'PartsUploads', 'PartsApi', 'PartsCorpusTest']
      .map((name) => 'sdk' + SUITE + name + '.scala'),
  },
  form: {
    case: {
      name: null, upload: 'upload', session: 'session', size: 'size', key: null, args: null, file: 'file', plugin: null,
      feature: null, options: null, control: ['bare', 'secret', 'wire'], steps: 'step',
    },
    upload: {
      bytes: ['raw', 'form', 'link'], reads: EITHER, loads: EITHER, complete: EITHER, made: EITHER, list: EITHER,
      held: EITHER, abort: EITHER, ranged: EITHER, apart: EITHER,
    },
    session: { part: 'operation', complete: 'operation', abort: [null], slot: [null] },
    operation: { fields: null, first: null, list: [null], item: null },
    size: { part: null, total: null, min: null, max: null, multiple: null, count: null },
    file: { size: null, parts: null, part: null, hash: null },
    step: {
      do: ['open', 'load', 'send', 'give up', 'abort'], opts: null, ctrl: null, source: 'source', token: null,
      client: 'client', give: null, match: null, data: null, parts: null, wire: 'wire', out: 'out',
    },
    source: { from: null, size: null, name: null, type: null },
    client: { feature: null },
    wire: { req: 'req', res: 'res' },
    req: {
      op: ['open', 'load', 'part', 'ask', 'leg', 'complete', 'held', 'abort'], part: null, headers: null, has: null,
      lacks: null,
    },
    res: { status: null, headers: null, body: null, record: null, parts: null, lost: null },
    out: { err: 'err', token: null, kept: null, took: null, slot: null, made: null },
    err: { code: null, status: null, has: null, lacks: null },
  },
  facts: ['size'],
  unwritten: ['point_op_allow'],
})
