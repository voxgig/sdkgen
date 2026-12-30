import { test, describe } from 'node:test'
import { ok, deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'


// A server answers a second request with a known idempotency key by the first
// one's answer, so a key that another client can draw loses a write. An
// ordinary generator repeats: in a program that seeds it, after a fork, or in
// processes restored from one snapshot.

const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')
const TM = Path.join(SDK, 'tm')

const CONSUMER_TARGETS = ['go-cli', 'go-mcp', 'py-data']

const FEATURES = ['idempotency', 'clienttrack'] as const


type Row = {
  target: string
  idempotency: string
  clienttrack: string
  // How either feature draws, and how many draws make a key and an id.
  draw: RegExp
  draws?: [number, number]
  // Where the drawing function is, how it starts, and the source it reads.
  // Absent where the call is the platform's own.
  helper?: { file: string, at: RegExp, source: RegExp }
}

const SIX_DIGITS: [number, number] = [4, 3]

const ROWS: Row[] = [
  { target: 'ts', idempotency: 'ts/src/feature/idempotency/IdempotencyFeature.ts',
    clienttrack: 'ts/src/feature/clienttrack/ClienttrackFeature.ts', draw: /\brandomHex\((?:12|9)\)/g,
    helper: { file: 'ts/src/utility/RandomUtility.ts', at: /^function randomHex\(/m, source: /\.getRandomValues\(buf\)/ } },
  { target: 'js', idempotency: 'js/src/feature/idempotency/IdempotencyFeature.js',
    clienttrack: 'js/src/feature/clienttrack/ClienttrackFeature.js', draw: /\brandomHex\((?:12|9)\)/g,
    helper: { file: 'js/src/utility/RandomUtility.js', at: /^function randomHex\(/m, source: /\.getRandomValues\(buf\)/ } },
  { target: 'go', idempotency: 'go/feature/idempotency_feature.go',
    clienttrack: 'go/feature/clienttrack_feature.go', draw: /\bfrandomHex\((?:12|9)\)/g,
    helper: { file: 'go/feature/feature_options.go', at: /"crypto\/rand"/, source: /\brand\.Read\(buf\)/ } },
  { target: 'py', idempotency: 'py/pkg/feature/idempotency_feature.py',
    clienttrack: 'py/pkg/feature/clienttrack_feature.py', draw: /\brandom_hex\((?:12|9)\)/g,
    helper: { file: 'py/pkg/core/helpers.py', at: /^def random_hex\(/m, source: /\bos\.urandom\(/ } },
  { target: 'rb', idempotency: 'rb/feature/idempotency_feature.rb',
    clienttrack: 'rb/feature/clienttrack_feature.rb', draw: /\bProjectNameHelpers\.random_hex\((?:12|9)\)/g,
    helper: { file: 'rb/core/helpers.rb', at: /def self\.random_hex\(/, source: /\bSecureRandom\.hex\(/ } },
  { target: 'php', idempotency: 'php/feature/IdempotencyFeature.php',
    clienttrack: 'php/feature/ClienttrackFeature.php', draw: /\brandom_bytes\((?:12|9)\)/g },
  { target: 'perl', idempotency: 'perl/feature/idempotency_feature.pm',
    clienttrack: 'perl/feature/clienttrack_feature.pm', draw: /\bProjectNameHelpers::random_hex\((?:12|9)\)/g,
    helper: { file: 'perl/core/helpers.pm', at: /^sub random_bytes /m, source: /'\/dev\/urandom'/ } },
  { target: 'lua', idempotency: 'lua/feature/idempotency_feature.lua',
    clienttrack: 'lua/feature/clienttrack_feature.lua', draw: /\bhelpers\.random_hex\((?:12|9)\)/g,
    helper: { file: 'lua/core/helpers.lua', at: /^function helpers\.random_bytes\(/m, source: /"\/dev\/urandom"/ } },
  { target: 'java', idempotency: 'java/feature/IdempotencyFeature.java',
    clienttrack: 'java/feature/ClienttrackFeature.java', draw: /\bFeatureOptions\.frandomHex\((?:12|9)\)/g,
    helper: { file: 'java/feature/FeatureOptions.java', at: /RANDOM = new SecureRandom\(\)/, source: /\bRANDOM\.nextBytes\(buf\)/ } },
  { target: 'kotlin', idempotency: 'kotlin/feature/IdempotencyFeature.kt',
    clienttrack: 'kotlin/feature/ClienttrackFeature.kt', draw: /\bFeatureOptions\.frandomHex\((?:12|9)\)/g,
    helper: { file: 'kotlin/feature/FeatureOptions.kt', at: /RANDOM = SecureRandom\(\)/, source: /\bRANDOM\.nextBytes\(buf\)/ } },
  { target: 'scala', idempotency: 'scala/feature/IdempotencyFeature.scala',
    clienttrack: 'scala/feature/ClienttrackFeature.scala', draw: /\bFeatureOptions\.frandomHex\((?:12|9)\)/g,
    helper: { file: 'scala/feature/FeatureOptions.scala', at: /RANDOM = new SecureRandom\(\)/, source: /\bRANDOM\.nextBytes\(buf\)/ } },
  { target: 'csharp', idempotency: 'csharp/feature/IdempotencyFeature.cs',
    clienttrack: 'csharp/feature/ClienttrackFeature.cs', draw: /\bFrandomHex\((?:12|9)\)/g,
    helper: { file: 'csharp/feature/FeatureOptions.cs', at: /static string FrandomHex\(/, source: /\bRandomNumberGenerator\.Fill\(buf\)/ } },
  { target: 'clojure', idempotency: 'clojure/src/sdk/features.clj',
    clienttrack: 'clojure/src/sdk/features.clj', draw: /\(random-hex (?:12|9)\)/g,
    helper: { file: 'clojure/src/sdk/features.clj', at: /^\(def \^:private secure-random \(java\.security\.SecureRandom\.\)\)/m, source: /\(\.nextBytes \S+ secure-random buf\)/ } },
  { target: 'elixir', idempotency: 'elixir/lib/projectname/feature/idempotency.ex',
    clienttrack: 'elixir/lib/projectname/feature/clienttrack.ex', draw: /:crypto\.strong_rand_bytes\((?:12|8)\)/g },
  { target: 'swift', idempotency: 'swift/Sources/ProjectNameSDK/feature/IdempotencyFeature.swift',
    clienttrack: 'swift/Sources/ProjectNameSDK/feature/ClienttrackFeature.swift',
    draw: /\bInt\.random\(in: 0\.\.<0x1000000\)/g, draws: SIX_DIGITS },
  { target: 'c', idempotency: 'c/feature/idempotency.c', clienttrack: 'c/feature/clienttrack.c',
    draw: /\brand_int\(0x1000000\)/g, draws: SIX_DIGITS,
    helper: { file: 'c/core/helpers.c', at: /^static uint64_t rand_bits\(void\)/m, source: /"\/dev\/urandom"/ } },
  { target: 'cpp', idempotency: 'cpp/feature/idempotency.hpp', clienttrack: 'cpp/feature/clienttrack.hpp',
    draw: /\bfopt::frandomHex\((?:12|9)\)/g,
    helper: { file: 'cpp/feature/options.hpp', at: /^inline std::string frandomHex\(/m, source: /\bstd::random_device rd;/ } },
  { target: 'rust', idempotency: 'rust/feature/idempotency.rs', clienttrack: 'rust/feature/clienttrack.rs',
    draw: /\brand_int\(0x1000000\)/g, draws: SIX_DIGITS,
    helper: { file: 'rust/core/helpers.rs', at: /^pub fn rand_int\(/m, source: /\bgetrandom::getrandom\(/ } },
  { target: 'zig', idempotency: 'zig/feature/idempotency.zig', clienttrack: 'zig/feature/clienttrack.zig',
    draw: /\bh\.rand_int\(0x1000000\)/g, draws: SIX_DIGITS,
    helper: { file: 'zig/core/helpers.zig', at: /^pub fn rand_int\(/m, source: /\.randomSecure\(bytes\)/ } },
  { target: 'ocaml', idempotency: 'ocaml/sdk_features.ml', clienttrack: 'ocaml/sdk_features.ml',
    draw: /\brandom_hex (?:12|9)\b/g,
    helper: { file: 'ocaml/sdk_helpers.ml', at: /^let random_state \(\)/m, source: /\bRandom\.State\.make_self_init \(\)/ } },
]


// The generators a program can seed, or that a process copies with its state.
const ORDINARY = new RegExp([
  /Math\.random|math\/rand|ThreadLocalRandom|\bnew Random\(|\bRandom\.Shared|\bkotlin\.random/,
  /\brandom\.(?:random|randint|randrange|choice|getrandbits)\(|\bimport random\b|\bmath\.random\(/,
  /\b(?:mt_rand|srand|drand48|lrand48)\b|(?<![\w.:$-])rand\(|\(rand(?:-int)?\b|:rand\./,
  /\bstd::(?:mt19937|minstd_rand|default_random_engine)|\bRandom\.(?:int|bits|full_int|self_init)\b|\butil\.Random\b/,
].map((re) => re.source).join('|'))


function read(file: string): string {
  const path = Path.join(TM, file)
  ok(Fs.existsSync(path), 'no file at ' + file)
  return Fs.readFileSync(path, 'utf8')
}


// A feature's own source: clojure and ocaml hold every feature in one file.
function featureSource(row: Row, feature: typeof FEATURES[number]): string {
  const src = read(row[feature])
  if (row.idempotency !== row.clienttrack) return src
  const start = src.search(new RegExp('^(\\(defn ' + feature + '-feature|let ' + feature + '_feature)\\b', 'm'))
  ok(0 <= start, row.target + ': no ' + feature + ' feature in ' + row[feature])
  const end = src.slice(start + 1).search(/^(\(defn |let )\S/m)
  return src.slice(start, end < 0 ? undefined : start + 1 + end)
}


describe('keys and ids come from the system\'s random source', () => {

  test('every SDK target has a row', () => {
    const targets = Fs.readdirSync(Path.join(SDK, 'model', 'target'))
      .filter((f) => f.endsWith('.aontu') && 'target-index.aontu' !== f)
      .map((f) => f.replace(/\.aontu$/, ''))
      .filter((t) => !CONSUMER_TARGETS.includes(t))
    deepStrictEqual(ROWS.map((r) => r.target).sort(), targets.sort())
  })


  for (const row of ROWS) {
    test(row.target + ': an idempotency key and a client id repeat in no other client', () => {
      FEATURES.forEach((feature, i) => {
        const src = featureSource(row, feature)
        deepStrictEqual((src.match(row.draw) || []).length, row.draws?.[i] ?? 1,
          row.target + ': ' + feature + ' does not draw as ' + row.draw)
        const ordinary = ORDINARY.exec(src)
        ok(null == ordinary, row.target + ': ' + feature + ' draws from ' + ordinary?.[0])
      })

      if (null == row.helper) return
      const src = read(row.helper.file)
      const at = src.search(row.helper.at)
      ok(0 <= at, row.target + ': ' + row.helper.file + ' has no ' + row.helper.at)
      ok(row.helper.source.test(src.slice(at)),
        row.target + ': ' + row.helper.file + ' does not read ' + row.helper.source)
    })
  }
})
