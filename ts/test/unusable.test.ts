/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { test, describe } from 'node:test'
import { deepStrictEqual, strictEqual } from 'node:assert'

import { UNUSABLE, unusable } from './unusable'


const OCAML_SECRETS = [
  'secrets: hashicorp kind -> sekreto: cannot reach http://127.0.0.1:1/v1/secret/data/apikey: Connection refused',
  'secrets: exchange without system.fetch -> sekreto: cannot reach http://127.0.0.1:1/auth/token: Connection refused',
  'FAIL omni: resultBasic[16]: match failed at out.err.message',
  'PRIMARY CORPUS: PASS 80  FAIL 1',
].join('\n')

// Each pattern: output a toolchain step writes, and output a suite writes
// about its own subject that holds the same phrase.
const CASES: { source: string, tool: string, suite?: string }[] = [
  {
    source: 'pytest',
    tool: '/usr/bin/python3: No module named pytest',
    suite: "E   ModuleNotFoundError: No module named pytest_asyncio",
  },
  {
    source: 'minitest',
    tool: "<internal:/usr/lib/ruby/3.3.0/rubygems/core_ext/kernel_require.rb>:136:in 'require': " +
      'cannot load such file -- minitest/autorun (LoadError)',
    suite: 'expected the message "cannot load such file -- minitest" to be cleaned',
  },
  {
    source: 'Could not resolve dependencies',
    tool: '[ERROR] Failed to execute goal on project demo-sdk: Could not resolve dependencies for project ' +
      'com.example:demo-sdk:jar:0.0.1: Failed to collect dependencies',
    suite: 'secrets: Could not resolve dependencies of the provider chain',
  },
  {
    source: 'Non-resolvable',
    tool: '[FATAL] Non-resolvable parent POM for com.example:demo-sdk:0.0.1: Could not find artifact',
    suite: 'paging: Non-resolvable next link refused',
  },
  {
    source: 'Cannot access central',
    tool: '[ERROR] Failed to execute goal on project demo: Cannot access central ' +
      '(https://repo.maven.apache.org/maven2) in offline mode',
    suite: 'Cannot access central store: the mock vault is locked',
  },
  {
    source: 'Could not find artifact',
    tool: 'Error building classpath. Could not find artifact org.clojure:data.json:jar:9.9.9 in central ' +
      '(https://repo1.maven.org/maven2/)',
    suite: '[ERROR]   PlanetTest.load:42 Could not find artifact planet in the mock',
  },
  {
    source: 'Could not transfer artifact',
    tool: '[ERROR] Failed to execute goal on project demo: Could not transfer artifact org.x:y:pom:1.0 ' +
      'from/to central (https://repo.maven.apache.org/maven2): transfer failed',
    suite: 'cache: Could not transfer artifact body to the store',
  },
  {
    source: 'Network',
    tool: '[ERROR] Connect to repo.maven.apache.org:443 [repo.maven.apache.org/151.101.0.215] failed: ' +
      'Network is unreachable',
    suite: 'java.net.SocketException: Network is unreachable (connect failed)',
  },
  {
    source: 'Connection',
    tool: '            > Connect to repo.maven.apache.org:443 failed: Connection refused',
    suite: OCAML_SECRETS,
  },
  {
    source: 'Connection',
    tool: 'download error: Caught java.net.ConnectException (Connection timed out) while downloading ' +
      'https://repo1.maven.org/maven2/org/scala-lang/scala3-library_3/3.3.1/scala3-library_3-3.3.1.pom',
    suite: '[ERROR]   PlanetTest.load:12 » Connect Connection timed out: http://localhost:9/redirected',
  },
  {
    source: 'Read timed out',
    tool: '   > Could not GET \'https://repo.maven.apache.org/maven2/x.pom\'. Read timed out',
    suite: 'timeout: java.net.SocketTimeoutException: Read timed out at http://[::1]:4123/planet',
  },
  {
    source: 'Test\\/More',
    tool: "t/feature/secrets/secrets.t .. Can't locate Test/More.pm in @INC (you may need to install " +
      'the Test::More module)',
    suite: "not ok 3 - the message names Test/More.pm",
  },
  {
    source: 'builtin',
    tool: "Can't locate builtin.pm in @INC (you may need to install the builtin module) at lib/X.pm line 3.",
    suite: 'ok 1 - builtin.pm is not needed by the client',
  },
  {
    source: 'perl 5',
    tool: 'Voxgig::Plugin::Types requires perl 5.36 or later (this is 5.030000): at lib/Voxgig/Plugin/Types.pm',
    suite: 'ok 4 - the README says the SDK requires perl 5.36 or later',
  },
]


describe('unusable', () => {

  test('a failed run whose suite reports refused loopback connections is a failure', () => {
    strictEqual(unusable(OCAML_SECRETS), undefined)
  })

  test('every pattern has a case', () => {
    deepStrictEqual(UNUSABLE.filter((re) =>
      !CASES.some((c) => re.source.includes(c.source))).map((re) => re.source), [])
  })

  for (const c of CASES) {
    test('toolchain output is unusable: ' + c.source, () => {
      const gap = unusable('BUILD FAILURE\n' + c.tool + '\nmore output\n')
      strictEqual(gap?.source.includes(c.source), true, c.tool + ' -> ' + gap?.source)
    })
    const suite = c.suite
    if (null != suite) {
      test('suite output is not unusable: ' + c.source, () => {
        strictEqual(unusable(suite + '\n'), undefined, suite)
      })
    }
  }

  test('colour codes and CRLF do not hide a Maven line', () => {
    const out = '\x1b[1;31m[ERROR]\x1b[m Failed to execute goal on project demo: Could not resolve ' +
      'dependencies for project x\r\n'
    strictEqual(unusable(out)?.source.includes('Could not resolve dependencies'), true)
  })

  test('a lane pattern reads the whole output', () => {
    const tsan = /cannot find [^\n]*tsan/
    strictEqual(unusable('ld: cannot find\n -ltsan', tsan), undefined)
    strictEqual(unusable('ld: cannot find -ltsan', tsan), tsan)
    strictEqual(unusable('ok\n'), undefined)
  })
})
