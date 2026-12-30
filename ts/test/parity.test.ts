
import { test, describe } from 'node:test'
import { ok, deepStrictEqual, strictEqual } from 'node:assert'

import { readFileSync, readdirSync, existsSync, statSync } from 'node:fs'
import Path from 'node:path'


const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')
const TM = Path.join(SDK, 'tm')


const CORPUS_SECTIONS = [
  'done', 'makeContext', 'makeError', 'makeOptions', 'makeRequest',
  'makeResponse', 'makeSpec', 'makeUrl', 'operator', 'param', 'prepareAuth',
  'prepareBody', 'prepareHeaders', 'prepareMethod', 'prepareParams',
  'preparePath', 'prepareQuery', 'resultBasic', 'resultBody', 'resultHeaders',
  'transformRequest', 'transformResponse',
]


const NON_SDK_TARGETS = ['go-cli', 'go-mcp', 'py-data']


// TIER 1 — drives the shared corpus for every section. This is the bar.
const FULL = [
  'cpp', 'csharp', 'go', 'java', 'js', 'kotlin', 'lua', 'ocaml',
  'perl', 'php', 'py', 'rb', 'rust', 'swift', 'ts', 'zig', 'clojure',
  'elixir', 'c', 'scala',
]

// TIER 2 — has a primary-utility suite, but it MIRRORS the corpus by hand
// instead of executing it, so the cases can drift from the reference. EMPTY:
// c and elixir were the last two and both now execute the corpus. A target
// here is checked only against cases it wrote for itself.
const MIRRORED: string[] = []

// TIER 3 — no primary-utility suite at all, leaving the request-shaping
// utilities unverified in every language-neutral sense. EMPTY: scala was the
// last one.
const UNCOVERED: string[] = []


// Targets exposing the raw-access escape hatch (direct/graphql). See the
// 'raw-access gate parity' suite below.
const RAW_ACCESS = [
  'c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java',
  'js', 'kotlin', 'lua', 'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala',
  'swift', 'ts', 'zig',
]


function sdkTargets(): string[] {
  return readdirSync(TM, { withFileTypes: true })
    .filter((d) => d.isDirectory())
    .map((d) => d.name)
    .filter((n) => !NON_SDK_TARGETS.includes(n))
    .sort()
}


// The target's primary-utility test file, whatever the language calls it.
function primaryTestFile(lang: string): string | undefined {
  const found: string[] = []
  const walk = (dir: string) => {
    for (const e of readdirSync(dir, { withFileTypes: true })) {
      const p = Path.join(dir, e.name)
      if (e.isDirectory()) {
        walk(p)
      }
      else if (/primary/i.test(e.name)) {
        // Search the WHOLE target tree, not just paths containing "test":
        // swift keeps its suite in Tests/ and perl in t/, so a path filter
        // silently classified both as having no primary-utility suite.
        found.push(p)
      }
    }
  }
  const root = Path.join(TM, lang)
  if (existsSync(root) && statSync(root).isDirectory()) {
    walk(root)
  }
  return found.sort()[0]
}


// The suite plus any corpus-harness file in the same target tree. A target may
// legitimately split "drive the sections" from "run the assertions".
function corpusSources(lang: string): string[] {
  const found: string[] = []
  const walk = (dir: string) => {
    for (const e of readdirSync(dir, { withFileTypes: true })) {
      const p = Path.join(dir, e.name)
      if (e.isDirectory()) {
        walk(p)
      }
      else if (/primary/i.test(e.name) || /corpus/i.test(e.name)) {
        found.push(p)
      }
    }
  }
  const root = Path.join(TM, lang)
  if (existsSync(root) && statSync(root).isDirectory()) {
    walk(root)
  }
  return found.sort()
}


// Does the suite load the shared corpus, rather than only naming its sections?
const CORPUS_LOADERS =
  /test\.json|test_json|testJson|TEST_JSON|loadTestSpec|load_test_spec|LoadTestSpec|makeRunner|getSpec|resolveSpec/

const SECTION_LOOKUP =
  /getSpec|get_spec|GetSpec|getspec|spec\.|spec\[|primary|runsection|runset|runSet|_runset|_g\(|_sec\(/


describe('cross-language corpus coverage', () => {

  test('the tier manifest covers every SDK target exactly once', () => {
    const declared = [...FULL, ...MIRRORED, ...UNCOVERED].sort()
    deepStrictEqual(declared, sdkTargets(),
      'a target was added or removed without deciding its parity tier — ' +
      'add it to FULL (drives the shared corpus), MIRRORED (hand-written ' +
      'mirror) or UNCOVERED in test/parity.test.ts')
    deepStrictEqual(declared, Array.from(new Set(declared)),
      'a target appears in more than one tier')
  })

  for (const lang of FULL) {
    test(`${lang}: drives every shared corpus section`, () => {
      const p = primaryTestFile(lang)
      ok(p, `${lang}: no primary-utility test file found under tm/${lang}`)

      const src = corpusSources(lang).map((f) => readFileSync(f, 'utf8')).join('\n')

      ok(CORPUS_LOADERS.test(src),
        `${lang}: primary suite does not load the shared corpus (${p})`)

      const lines = src.split('\n')
      const missing = CORPUS_SECTIONS.filter((section) =>
        !lines.some((l) => l.includes(section) && SECTION_LOOKUP.test(l)))

      deepStrictEqual(missing, [],
        `${lang}: these sections are NAMED but never passed to the corpus ` +
        `lookup — the target runs its own hand-written cases for them, so ` +
        `nothing compares that behaviour against the reference`)
    })
  }

  for (const lang of MIRRORED) {
    test(`${lang}: still has a primary-utility suite (mirrored tier)`, () => {
      ok(primaryTestFile(lang),
        `${lang}: primary-utility suite disappeared — it was the only check ` +
        `on this target's request-shaping utilities`)
    })
  }

  test('UNCOVERED targets are genuinely uncovered (else promote them)', () => {
    const nowCovered = UNCOVERED.filter((l) => primaryTestFile(l))
    deepStrictEqual(nowCovered, [],
      'these targets gained a primary-utility suite — move them out of ' +
      'UNCOVERED in test/parity.test.ts (to FULL if it drives the corpus)')
  })
})


describe('graphql transport parity', () => {

  // Comment lines are stripped before matching, so a target cannot satisfy
  // the guard with the doc-comment every port copies from the reference.
  const COMMENT = /^\s*(\/\/|#|--|\*|;|\/\*|\(\*|"""|''')/

  function codeLines(lang: string): { file: string, lines: string[], src: string }[] {
    const out: { file: string, lines: string[], src: string }[] = []
    const walk = (dir: string) => {
      for (const e of readdirSync(dir, { withFileTypes: true })) {
        const p = Path.join(dir, e.name)
        if (e.isDirectory()) {
          if ('node_modules' !== e.name) {
            walk(p)
          }
        }
        else {
          const src = readFileSync(p, 'utf8')
          out.push({
            file: p,
            src,
            lines: src.split('\n').filter((l) => !COMMENT.test(l)),
          })
        }
      }
    }
    walk(Path.join(TM, lang))
    return out
  }

  for (const lang of sdkTargets()) {
    test(`${lang}: carries the graphql transport`, () => {
      const files = codeLines(lang)
      const anyLine = (re: RegExp) =>
        files.some((f) => f.lines.some((l) => re.test(l)))

      // The document/variables builder, wired into the makeSpec kind branch.
      ok(anyLine(/graphql[_.:-]?body/i),
        `${lang}: no graphql body builder — makeSpec cannot post a document`)

      // The failure lift, wired into makeResponse before transformResponse.
      ok(anyLine(/graphql[_.:-]?errors/i),
        `${lang}: no graphql error lift — a GraphQL failure under HTTP 200 ` +
        `would be reported to the caller as success`)

      // The transport's own error code, produced by the extensions mapping.
      const mapping = files.filter((f) => /request_graphql/.test(f.src))
      ok(0 < mapping.length,
        `${lang}: no request_graphql code — GraphQL failures cannot be told ` +
        `apart from HTTP ones by a caller switching on err.code`)

      // Variable binding, and the SDK-side `$action` discriminator stripped
      // before the input object is sent as a variable.
      ok(files.some((f) => /graphql[_.:-]?body/i.test(f.src) && /variables/.test(f.src) && /\$action/.test(f.src)),
        `${lang}: the graphql body builder does not bind variables and strip ` +
        `$action — command mutations would send the point discriminator`)

      // The kind branch overrides the content type on the same line it names
      // the transport, which is only true when the branch exists.
      ok(anyLine(/(?=.*content.?type)(?=.*graphql)/i),
        `${lang}: makeSpec does not set the graphql content type — the kind ` +
        `branch is missing`)
    })
  }

  const NO_CURSOR_PAGING: string[] = []

  for (const lang of sdkTargets()) {
    if (NO_CURSOR_PAGING.includes(lang)) {
      continue
    }

    test(`${lang}: paginates graphql through operation variables`, () => {
      const files = codeLines(lang)
      const anyLine = (re: RegExp) =>
        files.some((f) => f.lines.some((l) => re.test(l)))

      ok(anyLine(/after[_-]?var/i) && anyLine(/first[_-]?var/i),
        `${lang}: the paging hook does not bind the after/first operation ` +
        `variables — the cursor goes into a query string the graphql kind ` +
        `branch has already cleared, so auto-pagination never advances`)

      ok(anyLine(/connpath/i),
        `${lang}: the paging hook does not read the model's relay page ` +
        `descriptor, so pageInfo.endCursor is never found and a connection ` +
        `stops after the first page`)

      ok(anyLine(/explicit[_-]?more/i),
        `${lang}: hasMore is inferred from cursor presence alone — a final ` +
        `relay page carries both an end cursor and hasNextPage false, so ` +
        `the caller is sent back for a page that does not exist, forever`)
    })
  }

  test('the cursor-paging exemption list is still accurate', () => {
    const stillExempt = NO_CURSOR_PAGING.filter((lang) =>
      !codeLines(lang).some((f) => f.lines.some((l) => /hasMore/.test(l))))
    deepStrictEqual(stillExempt, NO_CURSOR_PAGING,
      'a target listed as having no cursor paging gained a hasMore signal — ' +
      'give it the graphql paging branches and drop it from NO_CURSOR_PAGING')
  })
})


const NO_RAW_ACCESS: string[] = []

describe('raw-access gate parity', () => {

  const COMMENT = /^\s*(\/\/|#|--|\*|;|\/\*|\(\*|"""|''')/

  // The gate spans both layers: the client method is a component fragment,
  // but clojure and ocaml keep the implementation in the template tree and
  // re-export it, so search the pair.
  function clientLines(lang: string): string[] {
    const out: string[] = []
    const walk = (dir: string) => {
      if (!existsSync(dir)) {
        return
      }
      for (const e of readdirSync(dir, { withFileTypes: true })) {
        const p = Path.join(dir, e.name)
        if (e.isDirectory()) {
          if ('node_modules' !== e.name) {
            walk(p)
          }
        }
        else {
          for (const l of readFileSync(p, 'utf8').split('\n')) {
            if (!COMMENT.test(l)) {
              out.push(l)
            }
          }
        }
      }
    }
    walk(Path.join(SDK, 'src', 'cmp', lang))
    walk(Path.join(TM, lang))
    return out
  }

  test('every SDK target declares whether it has raw access', () => {
    const declared = [...RAW_ACCESS, ...NO_RAW_ACCESS].sort()
    deepStrictEqual(declared, sdkTargets(),
      'a target was added or removed without deciding whether it exposes ' +
      'raw access — add it to RAW_ACCESS (and gate it) or NO_RAW_ACCESS')
  })

  test('targets without raw access really have none', () => {
    const nowRaw = NO_RAW_ACCESS.filter((lang) => {
      const dir = Path.join(TM, lang)
      const hits: string[] = []
      const walk = (d: string) => {
        if (!existsSync(d)) {
          return
        }
        for (const e of readdirSync(d, { withFileTypes: true })) {
          const p = Path.join(d, e.name)
          if (e.isDirectory()) {
            walk(p)
          }
          else {
            for (const l of readFileSync(p, 'utf8').split('\n')) {
              if (!COMMENT.test(l) && /(^|[^A-Za-z0-9_])(sdk_)?[Dd]irect\s*(\(|::)/.test(l)) {
                hits.push(l)
              }
            }
          }
        }
      }
      walk(dir)
      return 0 < hits.length
    })
    deepStrictEqual(nowRaw, [],
      'these targets gained a direct surface — move them to RAW_ACCESS ' +
      'and gate it on allow.op, or the SDK option becomes advisory')
  })

  for (const lang of RAW_ACCESS) {
    test(`${lang}: gates raw access on allow.op`, () => {
      const lines = clientLines(lang)
      const anyLine = (re: RegExp) => lines.some((l) => re.test(l))

      ok(anyLine(/operation not allowed by/),
        `${lang}: no allow.op denial — raw access cannot be turned off`)

      ok(anyLine(/(?=.*direct)(?=.*(allow|denied))/i),
        `${lang}: direct() is not gated on allow.op, so a caller denied an ` +
        `entity op can still reach the same endpoint through it`)

      ok(anyLine(/(?=.*graphql)(?=.*(allow|denied))/i),
        `${lang}: graphql() is not gated on allow.op`)

      // Both entry points must share one ungated inner path. A flag on
      // fetchargs instead would let a caller opt straight back out of the
      // gate by passing it.
      ok(anyLine(/raw[_-]?request/i),
        `${lang}: no shared raw-request path — direct() and graphql() have ` +
        `diverged, or one of them re-implements the gate`)
    })
  }
})


// The reference pair carries the behavioural feature suite and the typed-model
// assertions; everything else is checked against it. Guard the invariants that
// make "ts/js are the reference" true rather than aspirational.
describe('reference-target invariants', () => {

  test('ts and js are both FULL tier', () => {
    for (const lang of ['ts', 'js']) {
      ok(FULL.includes(lang), `${lang} must drive the shared corpus`)
    }
  })

  test('preparePath is a corpus section, not a per-language special case', () => {
    // It shipped as an empty `set: []` while go/py kept private hand-written
    // cases — the exact drift this suite exists to prevent.
    ok(CORPUS_SECTIONS.includes('preparePath'))
    const src = readFileSync(primaryTestFile('go')!, 'utf8')
    ok(/runsection\(t, "preparePath"/.test(src),
      'go must drive preparePath from the corpus, not hand-written cases')
  })

  test('the go runner fails loudly on an empty or missing corpus section', () => {
    const runner = readFileSync(Path.join(TM, 'go', 'test', 'primary_utility_test.go'), 'utf8')
    ok(/t\.Fatalf\(/.test(runner), 'runset must fail, not return')
    ok(/is EMPTY/.test(runner), 'runset must reject a zero-case section')
    ok(/pendingSections/.test(runner),
      'deliberately-empty sections must be declared, not inferred')
  })

  test('the ts primary suite guards zero-case sections too', () => {
    const src = readFileSync(primaryTestFile('ts')!, 'utf8')
    ok(/runsection\(/.test(src), 'sections must run through the guard wrapper')
    ok(/is EMPTY/.test(src), 'a zero-case section must fail')
  })
})


describe('scaffold components are type-checked', () => {

  test('the scaffold typecheck is wired into the build', () => {
    const pkg = JSON.parse(
      readFileSync(Path.resolve(__dirname, '..', 'package.json'), 'utf8'))
    ok(/check-scaffold/.test(pkg.scripts.build),
      'npm run build must type-check project/.sdk/src/cmp/**')
    ok(/tsconfig\.scaffold\.json/.test(pkg.scripts['check-scaffold'] || ''),
      'check-scaffold must run the scaffold tsconfig')
  })

  test('the scaffold tsconfig covers the components and skips fragments', () => {
    const cfg = JSON.parse(
      readFileSync(Path.resolve(__dirname, '..', 'tsconfig.scaffold.json'), 'utf8'))
    deepStrictEqual(cfg.include, ['project/.sdk/src/cmp/**/*.ts'])
    ok((cfg.exclude || []).some((e: string) => /fragment/.test(e)),
      'fragments are template source, not standalone modules')
    ok(cfg.compilerOptions?.paths?.['@voxgig/sdkgen'],
      'components must resolve @voxgig/sdkgen to this package source')
  })
})


const CLONES_CFGOPTS = [
  'c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua',
  'ocaml', 'perl', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig',
]

// php needs no clone: its arrays are copy-on-write value types, so merge
// cannot reach the shared config through them.
const CFGOPTS_VALUE_SEMANTICS = ['php']


// The target's make_options template, whatever the language calls it.
function makeOptionsFile(lang: string): string | undefined {
  const found: string[] = []
  const byContent: string[] = []
  const walk = (dir: string) => {
    if (!existsSync(dir)) {
      return
    }
    for (const e of readdirSync(dir, { withFileTypes: true })) {
      const p = Path.join(dir, e.name)
      if (e.isDirectory()) {
        walk(p)
      }
      else if (/make_?options/i.test(e.name)) {
        found.push(p)
      }
      // Not every target names the file for the function: scala keeps
      // make_options in utility/Make.scala. A name match alone silently
      // reported "no make_options template" and skipped the clone check
      // entirely, so fall back to whichever file actually mentions cfgopts.
      else if (/\.(scala|ex|zig|rs|ml|hs|clj)$/.test(e.name) &&
        /cfgopts/.test(readFileSync(p, 'utf8'))) {
        byContent.push(p)
      }
    }
  }
  walk(Path.join(TM, lang))
  return found.sort()[0] ?? byContent.sort()[0]
}


function sharesConfig(lang: string): boolean {
  const cmp = Path.join(TM, '..', 'src', 'cmp', lang)
  if (!existsSync(cmp)) {
    return false
  }
  for (const e of readdirSync(cmp)) {
    if (!/^Config_/.test(e)) {
      continue
    }
    const src = readFileSync(Path.join(cmp, e), 'utf8')
    if (/shared_config|shared-config|SharedConfig|sharedConfig|config_shared/.test(src)) {
      return true
    }
  }
  // ts/js hold the singleton in a fragment, not the Config component.
  const frag = Path.join(cmp, 'fragment', 'Config.fragment.' + ('ts' === lang ? 'ts' : 'js'))
  return existsSync(frag) && /const config = new Config\(\)/.test(readFileSync(frag, 'utf8'))
}


describe('shared config cannot leak across clients', () => {

  test('every target that shares its config has declared how it stays safe', () => {
    const declared = [...CLONES_CFGOPTS, ...CFGOPTS_VALUE_SEMANTICS].sort()
    const sharing = sdkTargets().filter(sharesConfig).sort()
    deepStrictEqual(sharing, declared,
      'a target started (or stopped) sharing its config without deciding how ' +
      'client options stay isolated — add it to CLONES_CFGOPTS (and clone ' +
      'cfgopts before the merge) or to CFGOPTS_VALUE_SEMANTICS')
  })

  test('targets that share a config clone cfgopts before merging', () => {
    for (const lang of CLONES_CFGOPTS) {
      const file = makeOptionsFile(lang)
      ok(undefined !== file, `${lang}: no make_options template found`)
      const src = readFileSync(file as string, 'utf8')

      ok(/clone[^\n]{0,24}cfgopts/i.test(src),
        `${lang}: make_options merges the SHARED config without cloning it. ` +
        'One client\'s options will contaminate every client built after it.')

      // ...and no single-line merge may pass it bare, which is the shape the
      // original guard caught and must keep catching.
      const bare = src.split('\n').find(
        (l) => /merge/i.test(l) && /cfgopts/i.test(l) && !/clone/i.test(l))
      ok(undefined === bare,
        `${lang}: this line merges the SHARED config without cloning it:\n` +
        `  ${(bare as string || '').trim()}`)
    }
  })
})


describe('clean() removes what it claims to remove', () => {

  const subject = () => ({
    keep: 'yes',
    'index$': 0,
    'key$': 'k',
    'val$': 'v',
    active: true,
    req: false,
    reqd: false,
    inactive: { active: false, reqd: true, req: '`reqdata`' },
    list: [{ name: 'a', 'index$': 0, active: true }, { name: 'b', 'index$': 1 }],
  })

  test('$-suffixed keys are gone, not nulled', () => {
    const { clean } = loadGoUtility()
    const out = clean(subject())

    for (const k of ['index$', 'key$', 'val$']) {
      ok(!(k in out), `${k} survived clean()`)
    }
    ok(!('index$' in out.list[0]), 'index$ survived inside a list element')
    // The failure mode that looks like success: key present, value undefined.
    // JSON.stringify hides it, so assert on the keys themselves.
    for (const k of Object.keys(out)) {
      ok(undefined !== out[k], `${k} was left undefined rather than removed`)
    }
    strictEqual(out.keep, 'yes')
  })

  test('defaults are dropped only when asked, and only on their own value', () => {
    const { clean } = loadGoUtility()

    const asis = clean(subject())
    strictEqual(asis.active, true, 'active:true must survive without dropDefaults')
    strictEqual(asis.req, false, 'req:false must survive without dropDefaults')

    const dropped = clean(subject(), true)
    ok(!('active' in dropped), 'active:true should be dropped')
    ok(!('req' in dropped), 'req:false should be dropped')
    ok(!('reqd' in dropped), 'reqd:false should be dropped')

    // Only the DEFAULT value goes. The opposite value is meaningful and stays.
    strictEqual(dropped.inactive.active, false, 'active:false is meaningful')
    strictEqual(dropped.inactive.reqd, true, 'reqd:true is load-bearing (Select)')
    strictEqual(dropped.inactive.req, '`reqdata`', 'req as a string must survive')
  })

  test('every target asks for default-dropping on its entity subtree', () => {
    const CMP = Path.join(TM, '..', 'src', 'cmp')
    const missing: string[] = []
    for (const lang of sdkTargets()) {
      const file = Path.join(CMP, lang, `Config_${lang}.ts`)
      if (!existsSync(file)) continue
      const src = readFileSync(file, 'utf8')
      if (!/relations:\s*\w+\.relations/.test(src)) continue
      if (!/relations:\s*\w+\.relations,\s*\n\s*\},\s*true\)/.test(src)) {
        missing.push(lang)
      }
    }
    deepStrictEqual(missing, [],
      'these emit the entity subtree without dropping default-valued keys')
  })

  test('no typed Point reader defaults active to false', () => {
    const wrong: string[] = []
    for (const lang of sdkTargets()) {
      const root = Path.join(TM, lang)
      if (!existsSync(root)) continue
      const walk = (d: string) => {
        for (const e of readdirSync(d, { withFileTypes: true })) {
          const p = Path.join(d, e.name)
          if (e.isDirectory()) {
            walk(p)
          }
          else if (/point/i.test(e.name)) {
            const src = readFileSync(p, 'utf8')
            // `active` given an explicit false default, in any of the shapes
            // the ports use: a field initialiser or a getprop fallback.
            if (/active[^A-Za-z0-9_\n]{0,24}=\s*false/i.test(src) ||
              /["']active["']\s*,\s*false/i.test(src) ||
              /get_bool\([^)]*"active"[^)]*\)[\s\S]{0,40}=\s*false/i.test(src)) {
              wrong.push(`${lang}/${e.name}`)
            }
          }
        }
      }
      walk(root)
    }
    deepStrictEqual(wrong, [],
      'these read a missing `active` as INACTIVE, but emission drops active:true')
  })

  test('metadata removal is by known key, not by $ suffix', () => {
    // A trailing `$` is not exclusive to jostraca — Seneca uses `entity$` as
    // real data — so a blanket suffix match would silently drop a legitimate
    // API field from the emitted config.
    const { clean } = loadGoUtility()
    const out = clean({ 'index$': 1, 'key$': 'k', 'val$': 'v', 'entity$': 'zed', keep: 1 })
    ok(!('index$' in out) && !('key$' in out) && !('val$' in out))
    strictEqual(out['entity$'], 'zed', 'a real $-suffixed API field must survive')
  })

  test('default pruning stops at payload subtrees', () => {
    const { clean } = loadGoUtility()
    const out = clean({
      active: true,
      example: { active: true, req: false, nested: { reqd: false } },
      fields: [{ active: true, example: { active: true } }],
    }, true)
    ok(!('active' in out), 'the schema flag is still pruned')
    strictEqual(out.example.active, true, 'payload active must survive')
    strictEqual(out.example.req, false, 'payload req must survive')
    strictEqual(out.example.nested.reqd, false, 'payload reqd must survive at depth')
    ok(!('active' in out.fields[0]), 'flags inside fields are still pruned')
    strictEqual(out.fields[0].example.active, true, 'payload under a field survives')
  })

  test('every target strips $-keys, so no config ships jostraca metadata', () => {
    const CMP = Path.join(TM, '..', 'src', 'cmp')
    const stale: string[] = []
    for (const lang of sdkTargets()) {
      const dir = Path.join(CMP, lang)
      if (!existsSync(dir)) continue
      for (const e of readdirSync(dir)) {
        if (!/^utility_|^Main_/.test(e)) continue
        const src = readFileSync(Path.join(dir, e), 'utf8')
        if (/function (clean|cleanModel)\b/.test(src) && /delete p\[k\]\s*$/m.test(src)) {
          stale.push(`${lang}/${e}`)
        }
      }
    }
    deepStrictEqual(stale, [], 'these still delete-during-walk, which does nothing')
  })
})


describe('go feature identifiers are derived once', () => {

  const GO = Path.join(TM, '..', 'src', 'cmp', 'go')

  test('Main_go and Config_go share goFeatureName', () => {
    for (const file of ['Main_go.ts', 'Config_go.ts']) {
      const src = readFileSync(Path.join(GO, file), 'utf8')
      ok(/goFeatureName\(/.test(src),
        `${file} must derive the feature identifier via goFeatureName`)
      ok(!/\bf?e?a?t?\.?name\.charAt\(0\)\.toUpperCase\(\)/.test(src) ||
        !/Feature(Func)?/.test(src.split('charAt(0).toUpperCase()')[0].slice(-200)),
        `${file} still hand-rolls a feature identifier`)
    }
  })

  test('goFeatureName normalises a multi-word feature name', () => {
    const { goFeatureName } = loadGoUtility()
    strictEqual(goFeatureName({ name: 'ratelimit' }), 'Ratelimit')
    strictEqual(goFeatureName({ name: 'rate_limit' }), 'RateLimit')
    strictEqual(goFeatureName({ name: 'rate-limit' }), 'RateLimit')
  })
})


// utility_go.ts is scaffold source (only compiled in a consumer project), so
// load it the way entitytypes.test.ts loads emitters: transpile + shim.
// The value a generated Clojure literal builds: strings, numbers, nil and
// booleans, the struct builders, and the private functions in `parts`.
function cljValue(body: string, parts: string[]): any {
  const read = (text: string): any => {
    const toks = text.match(/"(?:[^"\\]|\\.)*"|[()]|[^\s()]+/g) ?? []
    let at = 0
    const form = (): any => {
      const tok = toks[at++]
      if ('(' !== tok) return tok
      const list: any[] = []
      while (')' !== toks[at]) list.push(form())
      at++
      return list
    }
    return form()
  }
  const defs: Record<string, any> = {}
  for (const part of parts) {
    const [, name, , body] = read(part)
    defs[name] = body
  }
  const run = (op: string, args: any[]): any =>
    'vs/jm' === op ? Object.fromEntries(args.flatMap((_, i) => 0 === i % 2 ? [[args[i], args[i + 1]]] : [])) :
      'vs/jt' === op || 'list' === op ? args :
        'concat' === op ? args.flat() : null
  const evaluate = (form: any): any => {
    if (Array.isArray(form)) {
      const [op, ...args] = form
      if ('apply' === op) return run(args[0], evaluate(args[1]))
      if (null != defs[op]) return evaluate(defs[op])
      return run(op, args.map(evaluate))
    }
    return 'nil' === form ? null : 'true' === form ? true : 'false' === form ? false :
      form.startsWith('"') ? JSON.parse(form) : Number(form)
  }
  return evaluate(read(body))
}


function loadGoUtility(): any {
  return loadScaffold(Path.resolve(
    __dirname, '..', 'project', '.sdk', 'src', 'cmp', 'go', 'utility_go.ts'))
}


function loadScaffold(file: string): any {
  const { transform } = require('sucrase')
  const sdkgen = require('../dist/sdkgen.js')
  const js = transform(readFileSync(file, 'utf8'),
    { transforms: ['typescript', 'imports'], filePath: file }).code
  const mod: any = { exports: {} }
  const req = (p: string) =>
    '@voxgig/sdkgen' === p ? sdkgen :
      '@voxgig/apidef' === p ? require('../dist/types.js') :
        p.startsWith('.') ? loadScaffold(Path.resolve(Path.dirname(file), p + '.ts')) : require(p)
  // eslint-disable-next-line no-new-func
  new Function('exports', 'require', 'module', '__dirname', '__filename', js)(
    mod.exports, req, mod, Path.dirname(file), file)
  return mod.exports
}


// The config representation is chosen by size (design rung L1, threshold from
// design Q7). Both branches must exist and the choice must be by the MODEL,
// not by the emitted source - which varies per language while the model does
// not. A target whose compiler pays more for a literal passes a threshold of
// its own, in bytes of the same JSON.
describe('config representation is chosen by size', () => {

  test('the threshold is the decided 256 KB', () => {
    const { CONFIG_DATA_THRESHOLD, isConfigData, configRepr } =
      require('../dist/sdkgen.js')
    strictEqual(CONFIG_DATA_THRESHOLD, 256 * 1024)
    // Boundary: at the threshold it is still a literal; one byte over is data.
    strictEqual(isConfigData('x'.repeat(CONFIG_DATA_THRESHOLD)), false)
    strictEqual(isConfigData('x'.repeat(CONFIG_DATA_THRESHOLD + 1)), true)
    strictEqual(configRepr('x'), 'literal')
    strictEqual(configRepr('x'.repeat(CONFIG_DATA_THRESHOLD + 1)), 'data')
  })

  test('a target may pass a threshold of its own, which a set repr overrides', () => {
    const { isConfigData, configRepr } = require('../dist/sdkgen.js')
    deepStrictEqual(['auto', 'data', 'literal'].map((repr) =>
      [isConfigData('xx', repr, 2), isConfigData('xxx', repr, 2), configRepr('xxx', repr, 2)]),
    [[false, true, 'data'], [true, true, 'data'], [false, false, 'literal']])
  })

  test('the threshold counts UTF-8 bytes, not UTF-16 code units', () => {
    const { CONFIG_DATA_THRESHOLD, isConfigData } = require('../dist/sdkgen.js')
    const cjk = '\u4e16'.repeat(Math.ceil((CONFIG_DATA_THRESHOLD + 3) / 3))
    strictEqual(cjk.length < CONFIG_DATA_THRESHOLD, true, 'fixture proves nothing')
    strictEqual(isConfigData(cjk), true, 'threshold measured in code units')
  })

  test('clean drops an absent optional member rather than carrying undefined', () => {
    const { clean } = require('../dist/sdkgen.js')
    const out = clean({ fields: [{ name: 'a' }], name: 'x', op: undefined }, true)
    deepStrictEqual(Object.keys(out), ['fields', 'name'],
      'an undefined-valued key survived clean, so the literal and the data ' +
      'representations disagree about whether it exists')
    strictEqual(Object.prototype.hasOwnProperty.call(out, 'op'), false)

    const kept = clean({ name: 'x', note: null }, true)
    strictEqual(Object.prototype.hasOwnProperty.call(kept, 'note'), true)
    strictEqual(kept.note, null)
  })


  test('an unknown repr is rejected, not silently treated as auto', () => {
    const { isConfigData, CONFIG_REPR_VALUES } = require('../dist/sdkgen.js')
    deepStrictEqual(CONFIG_REPR_VALUES, ['auto', 'data', 'literal'])
    for (const good of CONFIG_REPR_VALUES) {
      isConfigData('x', good)
    }
    let threw = false
    try {
      isConfigData('x', 'date')
    }
    catch (e: any) {
      threw = /must be one of/.test(String(e.message))
    }
    strictEqual(threw, true,
      'a typo falls through to auto, quietly restoring the compile cost')
  })

  // Targets that have been through rung L1, and the marker of each branch in
  // their Config component. Adding a target here is how L1 rollout is tracked:
  // the remaining Config-emitting targets are literal-only and are NOT listed.
  const L1_TARGETS: [string, string, string, string][] = [
    ['go', 'Config_go.ts', 'const configJSON = ', 'goMap\\(\\['],
    ['ts', 'Config_ts.ts', 'Config\\.data\\.fragment\\.ts', 'Config\\.fragment\\.ts'],
    ['js', 'Config_js.ts', 'Config\\.data\\.fragment\\.js', 'Config\\.fragment\\.js'],
    ['py', 'Config_py.ts', 'json\\.loads\\(_CONFIG_DATA\\)', 'formatPyDict'],
    ['rb', 'Config_rb.ts', 'JSON\\.parse\\(CONFIG_DATA\\)', 'formatRubyHash'],
    ['php', 'Config_php.ts', 'json_decode\\(self::CONFIG_DATA\\)', 'formatPhpArray'],
    ['lua', 'Config_lua.ts', 'json\\.decode\\(CONFIG_DATA\\)', 'formatLuaTable'],
    ['c', 'Config_c.ts', 'cStringLiteral\\(configJson\\)', 'formatCValue'],
    ['zig', 'Config_zig.ts', 'CONFIG_DATA: \\[\\]const u8', 'formatZigValue'],
    ['elixir', 'Config_elixir.ts', '@config_data', 'Helpers\\.deep'],
    ['clojure', 'Config_clojure.ts', 'core/json-parse', 'formatCljValue'],
    ['ocaml', 'Config_ocaml.ts', 'Sdk_json\\.json_read', 'formatOcamlValue'],
    ['csharp', 'Config_csharp.ts', 'JsonSerializer\\.Deserialize', 'formatCsMap'],
  ]

  test('clojure: the data constant is chunked under the JVM 64KB limit', () => {
    const { cljStringChunks } = require(
      Path.join(SDK, '..', '..', 'dist-test-scaffold', '.sdk', 'dist',
        'cmp', 'clojure', 'utility_clojure.js'))

    const big = 'y'.repeat(200000)
    const chunks = cljStringChunks(big)
    ok(1 < chunks.length, 'a 200 KB payload was not chunked at all')
    for (const c of chunks) {
      ok(Buffer.byteLength(c, 'utf8') < 65535,
        'a chunk exceeds the JVM constant-pool limit')
    }
    strictEqual(chunks.join(''), big, 'chunking lost or reordered content')

    // Multi-byte characters are measured in BYTES, and a surrogate pair is
    // never cut in half - a lone surrogate would be invalid UTF-8.
    const astral = '\u{1F600}'.repeat(20000)
    const acs = cljStringChunks(astral)
    strictEqual(acs.join(''), astral, 'chunking corrupted astral characters')
    for (const c of acs) {
      ok(Buffer.byteLength(c, 'utf8') < 65535, 'an astral chunk is over the limit')
      ok(!/[\uD800-\uDBFF]$/.test(c), 'a chunk ends on a lone high surrogate')
    }
  })


  test('clojure: a literal too large for one method is built by functions of its own', () => {
    const { formatCljValue } = require(
      Path.join(SDK, '..', '..', 'dist-test-scaffold', '.sdk', 'dist',
        'cmp', 'clojure', 'utility_clojure.js'))

    const small = { entity: { box: { name: 'box', fields: [{ name: 'id', req: true }] } } }
    const none: string[] = []
    strictEqual(formatCljValue(small, 1, none), formatCljValue(small, 1))
    deepStrictEqual(none, [])

    const large = {
      entity: Object.fromEntries(Array.from({ length: 200 }, (_, e) => ['box' + e, {
        name: 'box' + e,
        fields: Array.from({ length: 30 }, (_, f) => ({ name: 'f' + f, req: 0 === f % 2, size: f })),
      }])),
      main: { name: 'Demo', note: null },
    }
    const whole = formatCljValue(large, 1)
    const parts: string[] = []
    const body = formatCljValue(large, 1, parts)
    ok(2 < parts.length, 'the literal was split into ' + parts.length + ' functions')
    for (const fn of [body, ...parts]) {
      ok(fn.length < whole.length / 2, 'one function holds ' + fn.length + ' of ' + whole.length)
    }
    deepStrictEqual(cljValue(body, parts), large)

    const deep: string[] = []
    const narrow = formatCljValue(large, 1, deep, 400)
    ok([narrow, ...deep].some((fn) => fn.includes('(apply concat')),
      'a small budget did not split the concatenation as well')
    deepStrictEqual(cljValue(narrow, deep), large)
  })


  test('csharp: the literal number ladder matches the JSON parser', () => {
    const { formatCsMap } = require(
      Path.join(SDK, '..', '..', 'dist-test-scaffold', '.sdk', 'dist',
        'cmp', 'csharp', 'utility_csharp.js'))

    // [value, expected C# literal] - the ladder ConfigValue mirrors with
    // TryGetInt32 / TryGetInt64 / GetDouble.
    const cases: [number, string][] = [
      [0, '0'],
      [5, '5'],
      [-5, '-5'],
      [2147483647, '2147483647'],
      [-2147483648, 'int.MinValue'],
      [2147483648, '2147483648L'],
      [3000000000, '3000000000L'],
      [5000000000, '5000000000L'],
      [1e20, '100000000000000000000D'],
      [1e21, '1e+21D'],
      [1.5, '1.5D'],
      [-0.25, '-0.25D'],
      [-9223372036854775808, '-9223372036854776000D'],
    ]
    for (const [val, expected] of cases) {
      strictEqual(formatCsMap({ n: val }, 0).replace(/[\s\S]*\["n"\] = /, '')
        .replace(/,[\s\S]*/, ''), expected, 'csharp literal for ' + val)
    }

    // long.MaxValue is not representable as a JS number - it rounds up to
    // 2^63, which the C# compiler rejects as a long and TryGetInt64 also
    // refuses - so both sides must fall to double there. (JS renders that
    // value as 9223372036854776000; the point is the D, not the digits.)
    strictEqual(formatCsMap({ n: 9223372036854775808 }, 0)
      .replace(/[\s\S]*\["n"\] = /, '').replace(/,[\s\S]*/, ''),
      '9223372036854776000D',
      'a value at 2^63 must be a double, not an out-of-range long literal')
  })


  test('csharp: C# line terminators are escaped in both branches', () => {
    const { csStringLiteral, formatCsString, formatCsMap } = require(
      Path.join(SDK, '..', '..', 'dist-test-scaffold', '.sdk', 'dist',
        'cmp', 'csharp', 'utility_csharp.js'))

    // Built from char codes rather than written literally: U+2028/U+2029 end
    // a line in JavaScript too, so having them verbatim in this source is the
    // very hazard under test.
    const raw = String.fromCharCode(0x85, 0x2028, 0x2029)
    for (const [what, out] of [
      ['csStringLiteral', csStringLiteral(JSON.stringify({ d: raw }))],
      ['formatCsString', formatCsString(raw)],
      ['formatCsMap', formatCsMap({ d: raw }, 0)],
    ] as [string, string][]) {
      for (const ch of raw) {
        ok(!out.includes(ch),
          what + ' emitted a raw U+' +
          (ch.codePointAt(0) as number).toString(16).toUpperCase().padStart(4, '0') +
          ', which ends a C# string literal')
      }
      ok(/\\u0085/.test(out) && /\\u2028/.test(out) && /\\u2029/.test(out),
        what + ' did not escape all three C# line terminators')
    }
  })



  const SERVER_OPTSPEC: [string, string][] = [
    ['ts', 'src/utility/MakeOptionsUtility.ts'],
    ['js', 'src/utility/MakeOptionsUtility.js'],
    ['lua', 'utility/make_options.lua'],
    ['go', 'utility/make_options.go'],
    ['py', 'pkg/utility/make_options.py'],
    ['rb', 'utility/make_options.rb'],
    ['rust', 'utility/make_options.rs'],
    ['zig', 'utility/make_options.zig'],
    ['elixir', 'lib/projectname/make_options.ex'],
    ['clojure', 'src/sdk/make_options.clj'],
    ['ocaml', 'sdk_make_options.ml'],
    ['csharp', 'utility/MakeOptions.cs'],
  ]

  for (const [target, file] of SERVER_OPTSPEC) {
    test(target + ': make_options RESOLVES {name} into base', () => {
      const path = Path.join(TM, target, file)
      ok(existsSync(path), target + ': no ' + file)
      const src = readFileSync(path, 'utf8')
      ok(/["']test-["'{#]/.test(src),
        target + ': make_options accepts `server` but never substitutes it ' +
        'into `base`, so a templated server URL reaches the wire with the ' +
        'placeholder still in it')
    })
  }

  test('no template carries a hand-written option spec', () => {
    const METHODS = 'GET,PUT,POST,PATCH,DELETE,OPTIONS'

    const found: string[] = []

    const walk = (dir: string) => {
      for (const ent of readdirSync(dir, { withFileTypes: true })) {
        const full = Path.join(dir, ent.name)
        if (ent.isDirectory()) {
          walk(full)
        }
        else if (ent.isFile() && readFileSync(full, 'utf8').includes(METHODS)) {
          found.push(Path.relative(TM, full))
        }
      }
    }

    walk(TM)

    deepStrictEqual(found, [],
      'these templates hold the method allow-list, so they are carrying an ' +
      'option spec of their own — add the option as a record under `main: kit: option` in ' +
      'ts/model/sdkgen.aontu instead, and read it from the generated Schema ' +
      'module (ts/src/helpers/optspec.ts)')
  })


  // Targets whose config has ALWAYS been emitted as data, at every size, from
  // before rung L1 existed. They are past L1 rather than exempt from it: there
  // is no literal branch to keep, so the pair guard above does not apply.
  // Listed rather than ignored, so a target that quietly LOSES its data
  // emission is still a test failure.
  const L1_DATA_ONLY: [string, string, string][] = [
    ['cpp', 'Config_cpp.ts', 'parse_json'],
    ['java', 'Config_java.ts', 'Json\\.parse'],
    ['kotlin', 'Config_kotlin.ts', 'Json\\.parse'],
    ['perl', 'Config_perl.ts', 'parse_json'],
    ['rust', 'Config_rust.ts', 'rustRawString\\(configJson\\)'],
    ['scala', 'Config_scala.ts', 'Json\\.parse'],
    ['swift', 'Config_swift.ts', 'configJson'],
  ]

  for (const [target, file, dataMark] of L1_DATA_ONLY) {
    test(target + ': config is emitted as data at every size', () => {
      const src = readFileSync(
        Path.join(TM, '..', 'src', 'cmp', target, file), 'utf8')
      ok(new RegExp(dataMark).test(src), target + ': no data emission')
    })
  }

  for (const [target, file, dataMark, litMark] of L1_TARGETS) {
    test(target + ': emitting data still emits the literal branch', () => {
      // Both paths have to stay in the component: a target that lost its
      // literal branch would silently switch every small SDK to data, and a
      // target that lost its data branch would silently keep the compile cost.
      const src = readFileSync(
        Path.join(TM, '..', 'src', 'cmp', target, file), 'utf8')
      ok(/isConfigData\(/.test(src), target + ': no threshold check')
      ok(new RegExp(dataMark).test(src), target + ': no data branch')
      ok(new RegExp(litMark).test(src), target + ': no literal branch')
    })
  }
})



// Targets running the vendored omni corpus runner instead of the
// hand-vendored per-target one.
const OMNI_RUNNER: Record<string, {
  resolver: string,
  vendor: string,
  vendorfiles: string[],
  smoke: string,
  // Most targets retire MORE than one file (a generic runner AND a struct
  // runner), so this is a list — every entry must be gone.
  superseded: string[],
}> = {
  ts: {
    resolver: 'ts/test/omni.ts',
    vendor: 'ts/test/vendor/omni',
    // No compat shim: the resolver drives omni's NATIVE makeRunner and
    // carries the SDK-provider adapter itself (vendor-tag rollout,
    // Decision 4).
    vendorfiles: ['Runner.ts', 'Util.ts', 'index.ts'],
    smoke: 'ts/test/omni.test.ts',
    superseded: ['ts/test/runner.ts'],
  },
  js: {
    resolver: 'js/test/omni.js',
    vendor: 'js/test/vendor/omni',
    vendorfiles: ['runner.js', 'util.js', 'index.js'],
    smoke: 'js/test/omni.test.js',
    superseded: ['js/test/runner.js'],
  },
  go: {
    // _test.go suffix: the resolver is test-only code and must not ship
    // in the module a consumer imports.
    resolver: 'go/test/omniresolver_test.go',
    vendor: 'go/test/omni',
    vendorfiles: ['omni.go', 'util.go'],
    smoke: 'go/test/omnismoke_test.go',
    // go's support half was split into the retained testsupport_test.go
    // FIRST (same package, zero call-site churn), then both fused files
    // were retired.
    superseded: ['go/test/runner_test.go', 'go/test/struct_runner_test.go'],
  },
  py: {
    resolver: 'py/test/omni.py',
    vendor: 'py/test/voxgig_omni',
    vendorfiles: ['__init__.py', 'runner.py', 'util.py'],
    smoke: 'py/test/test_omni_smoke.py',
    // py's file NAMED runner.py is support-ONLY and is RETAINED; the
    // generic engine it superseded was inlined in the primary-utility
    // template, so the only whole-file retirement is the struct runner.
    superseded: ['py/test/struct_runner.py'],
  },
  rb: {
    resolver: 'rb/test/omni.rb',
    vendor: 'rb/test/vendor/omni',
    vendorfiles: ['voxgig_omni.rb', 'runner.rb', 'util.rb'],
    smoke: 'rb/test/omni_smoke_test.rb',
    // rb's runner.rb is support-ONLY and RETAINED (py shape); the inlined
    // engine left with the primary-utility rewrite.
    superseded: ['rb/test/struct_runner.rb'],
  },
  php: {
    resolver: 'php/test/Omni.php',
    vendor: 'php/test/vendor/omni',
    vendorfiles: ['Runner.php', 'Util.php'],
    smoke: 'php/test/OmniSmokeTest.php',
    // php's Runner.php is support-ONLY and RETAINED (py shape); the
    // engine was inlined in the primary-utility template.
    superseded: ['php/test/StructRunner.php'],
  },
  lua: {
    resolver: 'lua/test/omni.lua',
    vendor: 'lua/test/vendor/omni',
    vendorfiles: ['json.lua', 'regex.lua', 'runner.lua', 'util.lua'],
    smoke: 'lua/test/omni_smoke_test.lua',
    superseded: ['lua/test/struct_runner.lua'],
  },
  java: {
    resolver: 'java/test/OmniResolver.java',
    vendor: 'java/test/vendor/omni',
    vendorfiles: ['Json.java', 'Runner.java', 'Util.java'],
    smoke: 'java/test/OmniSmokeTest.java',
    // RunnerSupport.java KEEPS ITS NAME with the engine stripped out -
    // emitted call sites reference the class, so support survives in
    // place (the go split's zero-churn rule, class-scoped).
    superseded: ['java/test/StructRunner.java'],
  },
  perl: {
    resolver: 'perl/t/omni.pm',
    vendor: 'perl/t/vendor/omni',
    vendorfiles: ['Voxgig/Omni.pm', 'Voxgig/Omni/Runner.pm', 'Voxgig/Omni/Util.pm'],
    smoke: 'perl/t/omni_smoke.t',
    superseded: ['perl/t/struct_runner.pm'],
  },
  kotlin: {
    resolver: 'kotlin/test/OmniResolver.kt',
    vendor: 'kotlin/test/vendor/omni',
    vendorfiles: ['Json.kt', 'Runner.kt', 'Util.kt'],
    smoke: 'kotlin/test/OmniSmokeTest.kt',
    superseded: ['kotlin/test/StructRunner.kt'],
  },
  csharp: {
    resolver: 'csharp/test/OmniResolver.cs',
    vendor: 'csharp/test/vendor/omni',
    vendorfiles: ['Runner.cs', 'Util.cs'],
    smoke: 'csharp/test/OmniSmokeTest.cs',
    // Runner.cs keeps the TestRunner class name with the engine stripped
    // (support + the StructRunner support members live on inside it), so
    // the emitted call sites need zero churn.
    superseded: ['csharp/test/StructRunner.cs'],
  },
  c: {
    // c has no modules: the resolver is a header the corpus drivers
    // include, and the vendored .c files build into their own archive so
    // they never reach the shipped libsdk.a.
    resolver: 'c/tests/omni_resolver.h',
    vendor: 'c/tests/vendor/omni',
    vendorfiles: ['omni.h', 'json.c', 'runner.c', 'util.c'],
    smoke: 'c/tests/omni_smoke_test.c',
    superseded: ['c/tests/runner.h'],
  },
  cpp: {
    resolver: 'cpp/test/omni_resolver.hpp',
    vendor: 'cpp/test/vendor/omni',
    vendorfiles: ['omni.hpp', 'json.hpp', 'util.hpp'],
    smoke: 'cpp/test/omni_smoke_test.cpp',
    superseded: ['cpp/test/struct_runner.hpp'],
  },
  swift: {
    resolver: 'swift/Tests/ProjectNameSDKTests/OmniResolver.swift',
    vendor: 'swift/Tests/vendor/omni',
    vendorfiles: ['Json.swift', 'Runner.swift', 'Util.swift'],
    smoke: 'swift/Tests/ProjectNameSDKTests/OmniSmokeTest.swift',
    // Runner.swift is support-ONLY (py shape) and is RETAINED; the corpus
    // files keep their names and were rewritten in place.
    superseded: [],
  },
  rust: {
    resolver: 'rust/tests/omni_resolver/mod.rs',
    vendor: 'rust/tests/vendor/omni',
    vendorfiles: ['mod.rs', 'json.rs', 'regex.rs', 'runner.rs', 'util.rs'],
    smoke: 'rust/tests/omni_smoke_test.rs',
    superseded: ['rust/tests/struct_runner/mod.rs'],
  },
  scala: {
    resolver: 'scala/sdktest/OmniResolver.scala',
    vendor: 'scala/sdktest/vendor/omni',
    vendorfiles: ['Json.scala', 'Runner.scala', 'Util.scala'],
    smoke: 'scala/sdktest/OmniSmoke.scala',
    // StructCorpus.scala keeps its name: the build binds a main class to
    // it, so a rename would be pure call-site churn.
    superseded: [],
  },
  clojure: {
    resolver: 'clojure/test/sdk/test/omni.clj',
    // A clojure namespace is derived from its PATH, so the vendored files
    // keep their voxgig/omni/ prefix underneath the vendor root.
    vendor: 'clojure/test/vendor/omni',
    vendorfiles: [
      'voxgig/omni/json.clj', 'voxgig/omni/runner.clj', 'voxgig/omni/util.clj',
    ],
    smoke: 'clojure/test/sdk/test/omni_smoke.clj',
    superseded: [],
  },
  elixir: {
    resolver: 'elixir/test/support/omni.ex',
    vendor: 'elixir/test/vendor/omni',
    vendorfiles: ['json.ex', 'runner.ex', 'util.ex'],
    smoke: 'elixir/test/omni_smoke_test.exs',
    superseded: ['elixir/test/support/struct_corpus.ex'],
  },
  ocaml: {
    resolver: 'ocaml/test/omni_resolver.ml',
    // The whole ocaml port is ONE file — the only single-file omni port
    // besides lean.
    vendor: 'ocaml/test/vendor/omni',
    vendorfiles: ['omni.ml'],
    smoke: 'ocaml/test/omni_smoke_test.ml',
    superseded: ['ocaml/test/corpus_runner.ml'],
  },
  zig: {
    // The LAST target, and the one that needed a toolchain move to get
    // here: omni's zig port is written for Zig 0.16, so vendoring it was
    // impossible while this target was pinned to 0.13.
    resolver: 'zig/test/omniresolver.zig',
    vendor: 'zig/test/vendor/omni',
    vendorfiles: ['omni.zig', 'regex.zig'],
    smoke: 'zig/test/omnismoke_test.zig',
    superseded: ['zig/test/struct_runner.zig'],
  },
}


// Targets shipping the secrets feature, which is a thin layer over a
// vendored sekreto port and is worthless without it.
const SECRETS: Record<string, {
  feature: string,
  vendor: string,
  vendorfiles: string[],
  plugindir?: string,
  pluginfiles?: string[],
  tests: string,
}> = {
  js: {
    feature: 'js/src/feature/secrets/SecretsFeature.js',
    vendor: 'js/src/feature/secrets/sekreto',
    vendorfiles: [
      'Sekreto.js', 'index.js',
      'provider/support.js', 'provider/builtin.js', 'provider/addr.js',
      'provider/env.js', 'provider/memory.js',
      'provider/dotenv.js', 'provider/file.js',
      'plugins/aws.js', 'plugins/sigv4.js', 'plugins/httpjson.js',
      'plugins/hashicorp.js', 'plugins/secretspec.js',
    ],
    plugindir: 'js/src/feature/secrets/plugin',
    pluginfiles: ['index.js', 'catalog.js', 'host.js', 'types.js'],
    tests: 'js/test/feature/secrets',
  },
  rb: {
    // rb's container is the top-level feature/ dir (srcfeature: false), and
    // its vendored trees carry the voxgig_ prefix a ruby require path needs.
    feature: 'rb/feature/secrets_feature.rb',
    vendor: 'rb/feature/secrets/voxgig_sekreto',
    vendorfiles: [
      'sekreto.rb', 'addr.rb', 'providers.rb',
      'plugins/aws.rb', 'plugins/sigv4.rb', 'plugins/httpjson.rb',
      'plugins/hashicorp.rb', 'plugins/secretspec.rb',
    ],
    plugindir: 'rb/feature/secrets/voxgig_plugin',
    pluginfiles: ['catalog.rb', 'host.rb', 'types.rb'],
    tests: 'rb/test/feature/secrets',
  },
  php: {
    feature: 'php/feature/SecretsFeature.php',
    vendor: 'php/feature/secrets/sekreto',
    vendorfiles: [
      'src/Sekreto.php', 'src/Providers.php', 'src/Addr.php',
      'plugins/aws.php', 'plugins/sigv4.php', 'plugins/httpjson.php',
      'plugins/hashicorp.php', 'plugins/secretspec.php',
    ],
    plugindir: 'php/feature/secrets/plugin',
    pluginfiles: ['Catalog.php', 'Host.php', 'Types.php'],
    tests: 'php/test/feature/secrets',
  },
  ts: {
    feature: 'ts/src/feature/secrets/SecretsFeature.ts',
    vendor: 'ts/src/feature/secrets/sekreto',
    vendorfiles: [
      'Sekreto.ts', 'index.ts',
      'provider/support.ts', 'provider/builtin.ts', 'provider/addr.ts',
      'provider/env.ts', 'provider/memory.ts',
      'provider/dotenv.ts', 'provider/file.ts',
      'plugins/aws.ts', 'plugins/sigv4.ts', 'plugins/httpjson.ts',
      'plugins/hashicorp.ts', 'plugins/secretspec.ts',
    ],
    // The vendored voxgig/plugin runtime sekreto's reshape depends on,
    // INSIDE the feature container so the feature trim removes both
    // together.
    plugindir: 'ts/src/feature/secrets/plugin',
    pluginfiles: ['index.ts', 'Catalog.ts', 'Host.ts', 'Types.ts'],
    tests: 'ts/test/feature/secrets',
  },
  go: {
    // go's feature container is the top-level feature/ dir (srcfeature:
    // false), so the vendored trees live beside the feature file and the
    // add-time featureExcludes gates the whole folder.
    feature: 'go/feature/secrets_feature.go',
    vendor: 'go/feature/secrets',
    vendorfiles: [
      'sekreto/sekreto.go', 'sekreto/providers.go', 'sekreto/addr.go',
      'plugins/httpjson/httpjson.go',
      'plugins/hashicorp/hashicorp.go', 'plugins/boru/boru.go',
      'plugins/gcpsecrets/gcpsecrets.go', 'plugins/azuresecrets/azuresecrets.go',
      'plugins/onepassword/onepassword.go', 'plugins/doppler/doppler.go',
      'plugins/infisical/infisical.go', 'plugins/secretspec/secretspec.go',
      'plugins/aws/aws.go', 'plugins/aws/sigv4.go',
    ],
    plugindir: 'go/feature/secrets/plugin',
    pluginfiles: [
      'capability.go', 'catalog.go', 'config.go', 'depend.go', 'env.go',
      'export.go', 'graph.go', 'host.go', 'order.go', 'point.go',
      'ref.go', 'resolve.go', 'types.go', 'util.go', 'version.go',
    ],
    tests: 'go/test/feature/secrets',
  },
  py: {
    // py's feature container is pkg/feature/ (srcfeature: false); the
    // vendored trees live under the gated secrets/ folder beside the
    // feature file.
    feature: 'py/pkg/feature/secrets_feature.py',
    vendor: 'py/pkg/feature/secrets/voxgig_sekreto',
    vendorfiles: [
      '__init__.py', 'sekreto.py', 'providers.py', 'addr.py',
      'plugins/aws.py', 'plugins/sigv4.py', 'plugins/httpjson.py',
      'plugins/hashicorp.py', 'plugins/secretspec.py',
    ],
    plugindir: 'py/pkg/feature/secrets/voxgig_plugin',
    pluginfiles: ['__init__.py', 'catalog.py', 'host.py', 'types.py'],
    tests: 'py/test/feature/secrets',
  },
  java: {
    feature: 'java/feature/SecretsFeature.java',
    vendor: 'java/feature/secrets/sekreto',
    vendorfiles: [
      'Addr.java', 'Builtins.java', 'Json.java', 'Provider.java',
      'Sekreto.java', 'Support.java', 'plugins/Aws.java',
      'plugins/Azuresecrets.java', 'plugins/Boru.java',
      'plugins/Doppler.java', 'plugins/Gcpsecrets.java',
      'plugins/Hashicorp.java', 'plugins/Httpjson.java',
      'plugins/Infisical.java', 'plugins/Onepassword.java',
      'plugins/Proc.java', 'plugins/Secretspec.java', 'plugins/Sigv4.java',
    ],
    plugindir: 'java/feature/secrets/plugin',
    pluginfiles: [
      'Capability.java', 'Catalog.java', 'Config.java', 'Definition.java',
      'Depend.java', 'Entry.java', 'Env.java', 'Export.java', 'Graph.java',
      'Host.java', 'Inst.java', 'Json.java', 'Order.java', 'Plugin.java',
      'PluginException.java', 'Point.java', 'Refs.java', 'Resolve.java',
      'Types.java', 'Version.java',
    ],
    tests: 'java/test/feature/secrets',
  },
  csharp: {
    // csharp keeps the sekreto core and its gated kinds as SIBLINGS -
    // sekreto/ beside plugins/ - rather than nesting plugins/ inside.
    feature: 'csharp/feature/SecretsFeature.cs',
    vendor: 'csharp/feature/secrets',
    vendorfiles: [
      'sekreto/Json.cs', 'sekreto/Providers.cs', 'sekreto/Sekreto.cs',
      'plugins/Aws.cs', 'plugins/AzureSecrets.cs', 'plugins/Boru.cs',
      'plugins/Child.cs', 'plugins/Doppler.cs', 'plugins/GcpSecrets.cs',
      'plugins/Hashicorp.cs', 'plugins/HttpJson.cs', 'plugins/Infisical.cs',
      'plugins/OnePassword.cs', 'plugins/SecretSpec.cs', 'plugins/Sigv4.cs',
    ],
    plugindir: 'csharp/feature/secrets/plugin',
    pluginfiles: [
      'Capability.cs', 'Catalog.cs', 'Config.cs', 'Definition.cs',
      'Depend.cs', 'Entry.cs', 'Env.cs', 'Export.cs', 'Graph.cs', 'Host.cs',
      'Inst.cs', 'Json.cs', 'Order.cs', 'Plugin.cs', 'Point.cs', 'Refs.cs',
      'Resolve.cs', 'Types.cs', 'Version.cs',
    ],
    tests: 'csharp/test/feature/secrets',
  },
  kotlin: {
    // kotlin mirrors java's shape, with Spec.kt split out of the core.
    feature: 'kotlin/feature/SecretsFeature.kt',
    vendor: 'kotlin/feature/secrets/sekreto',
    vendorfiles: [
      'Json.kt', 'Provider.kt', 'Providers.kt', 'Sekreto.kt', 'Spec.kt',
      'Support.kt', 'plugins/Aws.kt', 'plugins/Azuresecrets.kt',
      'plugins/Boru.kt', 'plugins/Doppler.kt', 'plugins/Gcpsecrets.kt',
      'plugins/Hashicorp.kt', 'plugins/Httpjson.kt', 'plugins/Infisical.kt',
      'plugins/Onepassword.kt', 'plugins/Secretspec.kt', 'plugins/Sigv4.kt',
    ],
    plugindir: 'kotlin/feature/secrets/plugin',
    pluginfiles: [
      'Capability.kt', 'Catalog.kt', 'Config.kt', 'Depend.kt', 'Env.kt',
      'Export.kt', 'Graph.kt', 'Host.kt', 'Json.kt', 'Order.kt', 'Plugin.kt',
      'Point.kt', 'Refs.kt', 'Resolve.kt', 'Types.kt', 'Version.kt',
    ],
    tests: 'kotlin/test/feature/secrets',
  },
  scala: {
    feature: 'scala/feature/SecretsFeature.scala',
    vendor: 'scala/feature/secrets/sekreto',
    vendorfiles: [
      'Json.scala', 'Provider.scala', 'Providers.scala', 'Sekreto.scala',
      'Spec.scala', 'Support.scala', 'plugins/Aws.scala',
      'plugins/Azuresecrets.scala', 'plugins/Boru.scala',
      'plugins/Doppler.scala', 'plugins/Gcpsecrets.scala',
      'plugins/Hashicorp.scala', 'plugins/Httpjson.scala',
      'plugins/Infisical.scala', 'plugins/Onepassword.scala',
      'plugins/Secretspec.scala', 'plugins/Sigv4.scala',
    ],
    plugindir: 'scala/feature/secrets/plugin',
    pluginfiles: [
      'Capability.scala', 'Config.scala', 'Depend.scala', 'Env.scala',
      'Export.scala', 'Graph.scala', 'Host.scala', 'Json.scala',
      'Order.scala', 'Plugin.scala', 'Point.scala', 'Refs.scala',
      'Resolve.scala', 'Types.scala', 'Value.scala', 'Version.scala',
    ],
    tests: 'scala/sdktest/feature/secrets',
  },
  perl: {
    // perl nests the package path under each vendored root:
    // sekreto/Voxgig/Sekreto.pm, plugins/Voxgig/Sekreto/Plugins/*.pm,
    // plugin/Voxgig/Plugin/*.pm. The suite lives in t/, not test/.
    feature: 'perl/feature/secrets_feature.pm',
    vendor: 'perl/feature/secrets',
    vendorfiles: [
      'sekreto/Voxgig/Sekreto.pm', 'sekreto/Voxgig/Sekreto/Addr.pm',
      'sekreto/Voxgig/Sekreto/Providers.pm',
      'plugins/Voxgig/Sekreto/Plugins/Aws.pm',
      'plugins/Voxgig/Sekreto/Plugins/Azuresecrets.pm',
      'plugins/Voxgig/Sekreto/Plugins/Boru.pm',
      'plugins/Voxgig/Sekreto/Plugins/Doppler.pm',
      'plugins/Voxgig/Sekreto/Plugins/Gcpsecrets.pm',
      'plugins/Voxgig/Sekreto/Plugins/Hashicorp.pm',
      'plugins/Voxgig/Sekreto/Plugins/Httpjson.pm',
      'plugins/Voxgig/Sekreto/Plugins/Infisical.pm',
      'plugins/Voxgig/Sekreto/Plugins/Onepassword.pm',
      'plugins/Voxgig/Sekreto/Plugins/Proc.pm',
      'plugins/Voxgig/Sekreto/Plugins/Secretspec.pm',
      'plugins/Voxgig/Sekreto/Plugins/Sigv4.pm',
    ],
    plugindir: 'perl/feature/secrets/plugin',
    pluginfiles: [
      'Voxgig/Plugin.pm', 'Voxgig/Plugin/Capability.pm',
      'Voxgig/Plugin/Catalog.pm', 'Voxgig/Plugin/Config.pm',
      'Voxgig/Plugin/Depend.pm', 'Voxgig/Plugin/Env.pm',
      'Voxgig/Plugin/Export.pm', 'Voxgig/Plugin/Graph.pm',
      'Voxgig/Plugin/Host.pm', 'Voxgig/Plugin/Order.pm',
      'Voxgig/Plugin/Point.pm', 'Voxgig/Plugin/Ref.pm',
      'Voxgig/Plugin/Resolve.pm', 'Voxgig/Plugin/Types.pm',
      'Voxgig/Plugin/Version.pm',
    ],
    tests: 'perl/t/feature/secrets',
  },
  rust: {
    // rust's feature is a single secrets.rs beside the secrets/ tree; aws
    // and httpjson are each a module file plus a submodule directory.
    feature: 'rust/feature/secrets.rs',
    vendor: 'rust/feature/secrets',
    vendorfiles: [
      'sekreto/addr.rs', 'sekreto/mod.rs', 'sekreto/providers.rs',
      'sekreto/sekreto.rs', 'plugins/aws.rs', 'plugins/aws/crypto.rs',
      'plugins/aws/sigv4.rs', 'plugins/azuresecrets.rs', 'plugins/boru.rs',
      'plugins/doppler.rs', 'plugins/gcpsecrets.rs', 'plugins/hashicorp.rs',
      'plugins/httpjson.rs', 'plugins/httpjson/http.rs',
      'plugins/httpjson/json.rs', 'plugins/infisical.rs',
      'plugins/onepassword.rs', 'plugins/secretspec.rs',
    ],
    plugindir: 'rust/feature/secrets/plugin',
    pluginfiles: [
      'capability.rs', 'catalog.rs', 'config.rs', 'depend.rs', 'env.rs',
      'export.rs', 'graph.rs', 'host.rs', 'mod.rs', 'order.rs', 'point.rs',
      'refs.rs', 'resolve.rs', 'types.rs', 'value.rs', 'version.rs',
    ],
    tests: 'rust/tests/feature/secrets',
  },
  clojure: {
    // clojure's namespaces are path-derived, so both vendored libraries
    // sit under one voxgig/ root: sekreto.clj + sekreto/, plugin.clj +
    // plugin/. The feature namespace is sdk.feature.secrets, and the
    // suite is one file under test/sdk/test/feature/.
    feature: 'clojure/feature/secrets/sdk/feature/secrets.clj',
    vendor: 'clojure/feature/secrets/voxgig',
    vendorfiles: [
      'sekreto.clj', 'sekreto/addr.clj', 'sekreto/chain.clj',
      'sekreto/core.clj', 'sekreto/json.clj', 'sekreto/plugins/aws.clj',
      'sekreto/plugins/azuresecrets.clj', 'sekreto/plugins/boru.clj',
      'sekreto/plugins/doppler.clj', 'sekreto/plugins/gcpsecrets.clj',
      'sekreto/plugins/hashicorp.clj', 'sekreto/plugins/httpjson.clj',
      'sekreto/plugins/infisical.clj', 'sekreto/plugins/onepassword.clj',
      'sekreto/plugins/proc.clj', 'sekreto/plugins/secretspec.clj',
      'sekreto/plugins/sigv4.clj', 'sekreto/provider.clj',
      'sekreto/providers.clj',
    ],
    plugindir: 'clojure/feature/secrets/voxgig',
    pluginfiles: [
      'plugin.clj', 'plugin/capability.clj', 'plugin/catalog.clj',
      'plugin/config.clj', 'plugin/depend.clj', 'plugin/env.clj',
      'plugin/export.clj', 'plugin/graph.clj', 'plugin/host.clj',
      'plugin/json.clj', 'plugin/order.clj', 'plugin/point.clj',
      'plugin/ref.clj', 'plugin/resolve.clj', 'plugin/types.clj',
      'plugin/version.clj',
    ],
    tests: 'clojure/test/sdk/test/feature/secrets.clj',
  },
  elixir: {
    // elixir's container is lib/projectname/feature/secrets/ - the
    // ProjectName placeholder is the module root a mix project needs.
    // Its port carries http.ex and proc.ex as shared plugin helpers.
    feature: 'elixir/lib/projectname/feature/secrets.ex',
    vendor: 'elixir/lib/projectname/feature/secrets/sekreto',
    vendorfiles: [
      'json.ex', 'plugins/aws.ex', 'plugins/azuresecrets.ex',
      'plugins/boru.ex', 'plugins/doppler.ex', 'plugins/gcpsecrets.ex',
      'plugins/hashicorp.ex', 'plugins/http.ex', 'plugins/httpjson.ex',
      'plugins/infisical.ex', 'plugins/onepassword.ex', 'plugins/proc.ex',
      'plugins/secretspec.ex', 'plugins/sigv4.ex', 'provider.ex',
      'providers.ex', 'sekreto.ex',
    ],
    plugindir: 'elixir/lib/projectname/feature/secrets/plugin',
    pluginfiles: [
      'capability.ex', 'catalog.ex', 'config.ex', 'depend.ex', 'env.ex',
      'error.ex', 'export.ex', 'graph.ex', 'host.ex', 'inst.ex', 'json.ex',
      'order.ex', 'point.ex', 'ref.ex', 'resolve.ex', 'types.ex',
      'version.ex', 'voxgig_plugin.ex',
    ],
    tests: 'elixir/test/feature/secrets',
  },
  swift: {
    feature: 'swift/Sources/ProjectNameSDK/feature/SecretsFeature.swift',
    vendor: 'swift/Sources/ProjectNameSDK/feature/secrets',
    vendorfiles: [
      'sekreto/Addr.swift', 'sekreto/Json.swift', 'sekreto/Provider.swift',
      'sekreto/Providers.swift', 'sekreto/Sekreto.swift',
      'plugins/Aws.swift', 'plugins/Azuresecrets.swift',
      'plugins/Boru.swift', 'plugins/Crypto.swift', 'plugins/Doppler.swift',
      'plugins/Gcpsecrets.swift', 'plugins/Hashicorp.swift',
      'plugins/Httpjson.swift', 'plugins/Infisical.swift',
      'plugins/Onepassword.swift', 'plugins/Proc.swift',
      'plugins/Secretspec.swift', 'plugins/Sigv4.swift',
    ],
    plugindir: 'swift/Sources/ProjectNameSDK/feature/secrets/plugin',
    pluginfiles: [
      'Capability.swift', 'Catalog.swift', 'Config.swift', 'Depend.swift',
      'Env.swift', 'Export.swift', 'Graph.swift', 'Host.swift', 'Json.swift',
      'Order.swift', 'Point.swift', 'Refs.swift', 'Resolve.swift',
      'Types.swift', 'Value.swift', 'Version.swift',
    ],
    tests: 'swift/Tests/ProjectNameSDKTests/feature/secrets',
  },
  c: {
    feature: 'c/feature/secrets.c',
    vendor: 'c/feature/secrets',
    vendorfiles: [
      'sekreto/internal.h', 'sekreto/json.c', 'sekreto/providers.c',
      'sekreto/sekreto.c', 'sekreto/sekreto.h', 'sekreto/util.c',
      'plugins/aws.c', 'plugins/azuresecrets.c', 'plugins/boru.c',
      'plugins/clock.c', 'plugins/doppler.c', 'plugins/encode.c',
      'plugins/gcpsecrets.c', 'plugins/hashicorp.c', 'plugins/httpjson.c',
      'plugins/infisical.c', 'plugins/onepassword.c', 'plugins/proc.c',
      'plugins/secretspec.c', 'plugins/sekretoplugins.h', 'plugins/sha256.c',
      'plugins/sigv4.c', 'plugins/support.h', 'plugins/tls.c',
    ],
    plugindir: 'c/feature/secrets/plugin',
    pluginfiles: [
      'capability.c', 'capability.h', 'catalog.c', 'catalog.h', 'config.c',
      'config.h', 'depend.c', 'depend.h', 'env.c', 'env.h', 'export.c',
      'export.h', 'graph.c', 'graph.h', 'host.c', 'host.h', 'order.c',
      'order.h', 'point.c', 'point.h', 'ref.c', 'ref.h', 'resolve.c',
      'resolve.h', 'types.c', 'types.h', 'value.c', 'value.h', 'version.c',
      'version.h',
    ],
    tests: 'c/tests/feature/secrets',
  },
  lua: {
    feature: 'lua/feature/secrets_feature.lua',
    vendor: 'lua/feature/secrets',
    vendorfiles: [
      'plugin.lua', 'sekreto.lua', 'sekreto/addr.lua', 'sekreto/err.lua',
      'sekreto/name.lua', 'sekreto/plugins/aws.lua',
      'sekreto/plugins/azuresecrets.lua', 'sekreto/plugins/boru.lua',
      'sekreto/plugins/crypto.lua', 'sekreto/plugins/doppler.lua',
      'sekreto/plugins/gcpsecrets.lua', 'sekreto/plugins/hashicorp.lua',
      'sekreto/plugins/httpjson.lua', 'sekreto/plugins/infisical.lua',
      'sekreto/plugins/json.lua', 'sekreto/plugins/net.lua',
      'sekreto/plugins/onepassword.lua', 'sekreto/plugins/secretspec.lua',
      'sekreto/plugins/sigv4.lua', 'sekreto/plugins/support.lua',
      'sekreto/providers.lua', 'native/sekretonet.c',
    ],
    plugindir: 'lua/feature/secrets/plugin',
    pluginfiles: [
      'capability.lua', 'catalog.lua', 'config.lua', 'depend.lua', 'env.lua',
      'export.lua', 'graph.lua', 'host.lua', 'json.lua', 'order.lua',
      'point.lua', 'ref.lua', 'resolve.lua', 'types.lua', 'version.lua',
    ],
    tests: 'lua/test/feature/secrets',
  },
  zig: {
    feature: 'zig/feature/secrets.zig',
    vendor: 'zig/feature/secrets',
    vendorfiles: [
      'sekreto/addr.zig', 'sekreto/builtins.zig', 'sekreto/provider.zig',
      'sekreto/sekreto.zig', 'plugins/aws.zig', 'plugins/azuresecrets.zig',
      'plugins/boru.zig', 'plugins/doppler.zig', 'plugins/gcpsecrets.zig',
      'plugins/hashicorp.zig', 'plugins/httpjson.zig',
      'plugins/infisical.zig', 'plugins/onepassword.zig',
      'plugins/secretspec.zig', 'plugins/sigv4.zig',
    ],
    plugindir: 'zig/feature/secrets/plugin',
    pluginfiles: [
      'capability.zig', 'catalog.zig', 'config.zig', 'depend.zig', 'env.zig',
      'export.zig', 'graph.zig', 'host.zig', 'inst.zig', 'order.zig',
      'plugin.zig', 'point.zig', 'ref.zig', 'resolve.zig', 'types.zig',
      'value.zig', 'version.zig',
    ],
    tests: 'zig/test/feature/secrets',
  },
  ocaml: {
    feature: 'ocaml/feature/secrets_feature.ml',
    vendor: 'ocaml/feature/secrets',
    vendorfiles: [
      'sekreto/json.ml', 'sekreto/provider.ml', 'sekreto/secret.ml',
      'sekreto/sekreto.ml', 'plugins/aws.ml', 'plugins/azuresecrets.ml',
      'plugins/boru.ml', 'plugins/crypto.ml', 'plugins/doppler.ml',
      'plugins/gcpsecrets.ml', 'plugins/hashicorp.ml', 'plugins/http.ml',
      'plugins/httpjson.ml', 'plugins/infisical.ml',
      'plugins/onepassword.ml', 'plugins/runcmd.ml', 'plugins/secretspec.ml',
      'plugins/sigv4.ml', 'plugins/tls.ml', 'plugins/tls_stubs.c',
    ],
    plugindir: 'ocaml/feature/secrets/plugin',
    pluginfiles: [
      'capability.ml', 'catalog.ml', 'config.ml', 'defs.ml', 'depend.ml',
      'env.ml', 'export.ml', 'graph.ml', 'host.ml', 'order.ml', 'point.ml',
      'ref.ml', 'resolve.ml', 'types.ml', 'value.ml', 'version.ml',
    ],
    tests: 'ocaml/test/feature/secrets',
  },
  cpp: {
    feature: 'cpp/feature/secrets.hpp',
    vendor: 'cpp/feature/secrets',
    vendorfiles: [
      'sekreto/Json.cpp', 'sekreto/Json.hpp', 'sekreto/Provider.cpp',
      'sekreto/Provider.hpp', 'sekreto/Providers.cpp',
      'sekreto/Providers.hpp', 'sekreto/Sekreto.cpp', 'sekreto/Sekreto.hpp',
      'plugins/Aws.cpp', 'plugins/Aws.hpp', 'plugins/Azuresecrets.cpp',
      'plugins/Azuresecrets.hpp', 'plugins/Boru.cpp', 'plugins/Boru.hpp',
      'plugins/Crypto.cpp', 'plugins/Crypto.hpp', 'plugins/Doppler.cpp',
      'plugins/Doppler.hpp', 'plugins/Gcpsecrets.cpp',
      'plugins/Gcpsecrets.hpp', 'plugins/Hashicorp.cpp',
      'plugins/Hashicorp.hpp', 'plugins/Httpjson.cpp',
      'plugins/Httpjson.hpp', 'plugins/Infisical.cpp',
      'plugins/Infisical.hpp', 'plugins/Onepassword.cpp',
      'plugins/Onepassword.hpp', 'plugins/Proc.cpp', 'plugins/Proc.hpp',
      'plugins/Secretspec.cpp', 'plugins/Secretspec.hpp',
      'plugins/Sigv4.cpp', 'plugins/Sigv4.hpp', 'plugins/Tls.cpp',
      'plugins/Tls.hpp',
    ],
    plugindir: 'cpp/feature/secrets/plugin',
    pluginfiles: [
      'capability.cpp', 'capability.hpp', 'catalog.cpp', 'catalog.hpp',
      'config.cpp', 'config.hpp', 'depend.cpp', 'depend.hpp', 'env.cpp',
      'env.hpp', 'export.cpp', 'export.hpp', 'graph.cpp', 'graph.hpp',
      'host.cpp', 'host.hpp', 'order.cpp', 'order.hpp', 'point.cpp',
      'point.hpp', 'ref.cpp', 'ref.hpp', 'resolve.cpp', 'resolve.hpp',
      'types.cpp', 'types.hpp', 'value.cpp', 'value.hpp', 'version.cpp',
      'version.hpp',
    ],
    tests: 'cpp/test/feature/secrets',
  },
}


describe('vendored-library rollout parity', () => {

  test('every target on the omni runner carries the whole runner', () => {
    for (const [target, spec] of Object.entries(OMNI_RUNNER)) {
      ok(existsSync(Path.join(TM, spec.resolver)),
        target + ': missing the omni resolver ' + spec.resolver)

      for (const f of spec.vendorfiles) {
        ok(existsSync(Path.join(TM, spec.vendor, f)),
          target + ': missing vendored omni file ' + spec.vendor + '/' + f)
      }

      // Without this the generated suite can go vacuously green: a broken
      // runner that reports nothing looks exactly like a passing one.
      ok(existsSync(Path.join(TM, spec.smoke)),
        target + ': missing the runner-must-fail smoke test ' + spec.smoke)

      for (const gone of spec.superseded) {
        ok(!existsSync(Path.join(TM, gone)),
          target + ': the superseded runner ' + gone + ' is still ' +
          'present alongside vendored omni — two copies of the same runner, ' +
          'one of them stale')
      }
    }
  })


  test('no target is half-migrated to omni without being listed', () => {
    // The vendored-omni location is per-language (ts/js keep a vendor/
    // dir, go vendors a package at test/omni, py a package at
    // test/voxgig_omni) — one hard-coded path here read a third of the
    // tree as unmigrated. Any candidate existing without a row is the
    // half-migrated state this exists to catch.
    const CANDIDATES = [
      ['test', 'vendor', 'omni'],
      ['test', 'omni'],
      ['test', 'voxgig_omni'],
      // perl keeps its tests in t/, not test/ — a candidate list that
      // only knew test/ would let a rowless perl vendor pass unseen.
      ['t', 'vendor', 'omni'],
      ['tests', 'vendor', 'omni'],
      ['sdktest', 'vendor', 'omni'],
      ['Tests', 'vendor', 'omni'],
    ]

    const unlisted = sdkTargets()
      .filter((t) => null == OMNI_RUNNER[t])
      .filter((t) => CANDIDATES.some((c) => existsSync(Path.join(TM, t, ...c))))

    deepStrictEqual(unlisted, [],
      'these targets have a vendored omni tree but are not in OMNI_RUNNER — ' +
      'add them so the rest of the runner is checked too')
  })


  test('every target shipping secrets ships the vendored sekreto with it', () => {
    for (const [target, spec] of Object.entries(SECRETS)) {
      ok(existsSync(Path.join(TM, spec.feature)),
        target + ': missing ' + spec.feature)

      for (const f of spec.vendorfiles) {
        ok(existsSync(Path.join(TM, spec.vendor, f)),
          target + ': missing vendored sekreto file ' + spec.vendor + '/' + f)
      }

      for (const f of spec.pluginfiles || []) {
        ok(existsSync(Path.join(TM, spec.plugindir as string, f)),
          target + ': missing vendored plugin file ' + spec.plugindir + '/' + f)
      }

      // In the feature container, so the trim removes it with the feature.
      ok(existsSync(Path.join(TM, spec.tests)),
        target + ': missing the trimmable feature tests ' + spec.tests)
    }
  })


  // The scala suite compares this table with sekreto's kinds only where
  // scala runs.
  test('the scala secrets suite tables every kind its sekreto ships', () => {
    const quoted = (src: string) => Array.from(src.matchAll(/"([a-z0-9]+)"/g), (m) => m[1])
    const sekreto = Path.join(TM, 'scala', 'feature', 'secrets', 'sekreto')

    const kinds = /val plugin: List\[String\] = List\(([^)]*)\)/
      .exec(readFileSync(Path.join(sekreto, 'Providers.scala'), 'utf8'))
    ok(null != kinds, 'no plugin kind list in Providers.scala')

    const table = /PLUGINMODULES: List\[\(String, List\[String\]\)\] = List\(([\s\S]*?)\n {2}\)/
      .exec(readFileSync(Path.join(TM, 'scala', 'sdktest', 'feature', 'secrets',
        'SecretsTestMain.scala'), 'utf8'))
    ok(null != table, 'no PLUGINMODULES table in SecretsTestMain.scala')

    const rows = Array.from(table![1].matchAll(/"(\w+)" -> List\(([^)]*)\)/g))
    deepStrictEqual(rows.flatMap((r) => quoted(r[2])).sort(), quoted(kinds![1]).sort())
    for (const [, file] of rows) {
      ok(existsSync(Path.join(sekreto, 'plugins', file + '.scala')), 'no module ' + file)
    }
  })


  test('no target ships secrets source without being listed', () => {
    // Feature containers are per-language too: ts/js use src/feature/,
    // go a top-level feature/ dir, py pkg/feature/.
    const CONTAINERS = [
      ['src', 'feature', 'secrets'],
      ['feature', 'secrets'],
      ['pkg', 'feature', 'secrets'],
      // dart keeps its feature under lib/, elixir under the mix module root.
      ['lib', 'feature', 'secrets'],
      ['lib', 'projectname', 'feature', 'secrets'],
      ['Sources', 'ProjectNameSDK', 'feature', 'secrets'],
    ]

    const unlisted = sdkTargets()
      .filter((t) => null == SECRETS[t])
      .filter((t) => CONTAINERS.some((c) => {
        const dir = Path.join(TM, t, ...c)
        if (!existsSync(dir)) return false
        // A bare copy-target dir (.gitkeep only) is what `feature add`
        // needs and is not an implementation.
        return readdirSync(dir).some((f) => !f.startsWith('.'))
      }))

    deepStrictEqual(unlisted, [],
      'these targets carry secrets source but are not in SECRETS — add them ' +
      'so the vendored library and the tests are checked too')
  })
})


describe('zig test templates reach modules by name', () => {

  test('no zig template path-imports a file the struct module owns', () => {
    const dir = Path.join(TM, 'zig', 'test')
    const offenders: string[] = []

    for (const name of readdirSync(dir).filter((f) => f.endsWith('.zig'))) {
      const src = readFileSync(Path.join(dir, name), 'utf8')
      for (const line of src.split('\n')) {
        if (/@import\("[^"]*utility\/voxgigstruct\//.test(line)) {
          offenders.push(name + ': ' + line.trim())
        }
      }
    }

    deepStrictEqual(offenders, [],
      'import the module by name — @import("voxgig-struct") — rather than ' +
      'reaching into utility/voxgigstruct/ by path')
  })


  test('the runner still has a regex path', () => {
    const src = readFileSync(
      Path.join(TM, 'zig', 'test', 'vendor', 'omni', 'omni.zig'), 'utf8')

    ok(/regex\.(find|match|test)/.test(src),
      'the vendored omni zig port lost its regex match — /pattern/ checks ' +
      'would degrade to a substring comparison and still look green')
  })
})
