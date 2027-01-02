import { formSuite } from './caseform'
import { LINK_CASES, LINK_SESSION_CASES } from './linkcases'


// What a link's fact in the model says stands somewhere in an answer.
const STATED = { url: null, expires: null, method: null, headers: null, fields: null, digest: null }

formSuite('linkcases', {
  sets: { link: LINK_CASES, session: LINK_SESSION_CASES },
  runners: {
    ts: ['test/feature/binary/CorpusSupport.ts', 'test/feature/binary/LinkCorpus.test.ts'],
    js: ['test/feature/binary/CorpusSupport.js', 'test/feature/binary/LinkCorpus.test.js'],
    go: ['corpus_case', 'corpus_support', 'link_corpus'].map((name) => 'test/feature/binary/' + name + '_test.go'),
    py: ['corpus_case', 'corpus_support', 'test_link_corpus'].map((name) => 'test/feature/binary/' + name + '.py'),
    php: ['CorpusCase', 'CorpusSupport', 'LinkCorpusTest'].map((name) => 'test/feature/binary/' + name + '.php'),
    rb: ['test/feature/binary/corpus_support.rb', 'test/feature/binary/link_corpus_test.rb'],
    perl: ['t/feature/binary/corpus_support.pm', 't/feature/binary/link_corpus_test.t'],
    lua: ['corpus_support', 'corpus_world', 'link_corpus_test'].map((name) => `test/feature/binary/${name}.lua`),
    java: ['CorpusCase', 'CorpusWire', 'CorpusSupport', 'LinkSupport', 'LinkCorpusTest']
      .map((name) => 'test/feature/binary/' + name + '.java'),
    kotlin: ['CorpusCase', 'CorpusWire', 'CorpusSupport', 'LinkSupport', 'LinkCorpusTest']
      .map((name) => 'test/feature/binary/' + name + '.kt'),
    scala: ['CorpusCase', 'CorpusWire', 'CorpusSupport', 'LinkSupport', 'LinkCorpusTest']
      .map((name) => 'sdktest/feature/binary/' + name + '.scala'),
  },
  form: {
    case: {
      name: null, slot: 'slot', fact: 'fact', plugin: null, feature: null, options: null, origin: 'origin',
      file: 'file', secret: null, control: ['bare', 'secret', 'wire'], steps: 'step',
    },
    slot: {
      way: ['read', 'write'], kind: ['action', 'load', 'record'], method: null,
      session: ['graph', 'google', 'ietf', 'tus'], direct: null, complete: null, form: null, apart: null,
    },
    fact: { ...STATED, dir: null, media: null, origins: null, session: null, send: null, complete: null },
    origin: { api: null, far: null },
    file: { size: null },
    step: {
      do: ['bytes', 'put', 'link', 'abort', 'call'], opts: null, ctrl: null, source: 'bytes', token: null, own: null,
      client: 'client', wire: 'wire', out: 'out',
    },
    client: { options: null, feature: null },
    wire: { req: 'req', res: 'res' },
    req: {
      to: ['api', 'far', 'other'], op: ['link', 'complete', 'direct', 'file'], url: null, bare: null, method: null,
      headers: null, body: 'bytes', has: null, lacks: null,
    },
    res: { link: 'link', record: null, status: null, headers: null, body: 'bytes', lost: null, delay: null },
    link: { ...STATED, part: null },
    // Bytes as a case writes them, wherever it does.
    bytes: { json: null, pad: null, from: null, size: null, type: null },
    out: { err: 'err', bytes: 'bytes', info: null, token: null, link: null, record: null, kept: null, took: null },
    err: { code: null, status: null, has: null, lacks: null },
  },
  facts: ['fact', 'link'],
  unwritten: ['point_op_allow', 'spec_method_allow'],
})
