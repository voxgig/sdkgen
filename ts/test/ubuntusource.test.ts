/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { test, describe } from 'node:test'
import { ok, strictEqual, deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'
import { spawnSync } from 'node:child_process'


const SCRIPT = Path.join(__dirname, '..', '..', '.github', 'actions', 'toolchains', 'ubuntu-source.sh')
const PACKAGES = ['libcurl4-openssl-dev', 'libssl-dev']

// apt as the runner has it: an update reads the Ubuntu source when it holds
// one, and only then has a candidate, unless the archive itself lacks one.
// FAKE_REFUSED is a source that refuses: the update reads the others, then fails.
const FAKES: Record<string, string> = {
  sudo: '#!/bin/bash\nexec "$@"\n',
  'apt-get': `#!/bin/bash
echo "apt-get $*" >> "$FAKE/calls"
if [ "$1" = update ]; then
  if [ -s "$UBUNTU_SOURCE" ] && [ -z "$FAKE_NO_ARCHIVE" ]; then touch "$FAKE/lists"; else rm -f "$FAKE/lists"; fi
  if [ -n "$FAKE_REFUSED" ]; then echo "E: Failed to fetch https://packages.example.com/InRelease  403  Forbidden" >&2; exit 100; fi
fi
`,
  'apt-cache': `#!/bin/bash
echo "apt-cache $*" >> "$FAKE/calls"
echo "$2:"
if [ -e "$FAKE/lists" ]; then echo "  Candidate: 1.0-1"; else echo "  Candidate: (none)"; fi
`,
  dpkg: '#!/bin/bash\necho amd64\n',
}

function runner(source: string | null, mirrors: string | null, env: Record<string, string> = {}) {
  const root = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-ubuntusource-'))
  const bin = Path.join(root, 'bin')
  Fs.mkdirSync(bin)
  for (const [name, body] of Object.entries(FAKES)) {
    Fs.writeFileSync(Path.join(bin, name), body, { mode: 0o755 })
  }
  const paths = {
    UBUNTU_SOURCE: Path.join(root, 'ubuntu.sources'),
    UBUNTU_MIRRORS: Path.join(root, 'apt-mirrors.txt'),
    UBUNTU_OS_RELEASE: Path.join(root, 'os-release'),
    UBUNTU_KEYRING: '/usr/share/keyrings/ubuntu-archive-keyring.gpg',
  }
  if (null != source) Fs.writeFileSync(paths.UBUNTU_SOURCE, source)
  if (null != mirrors) Fs.writeFileSync(paths.UBUNTU_MIRRORS, mirrors)
  Fs.writeFileSync(paths.UBUNTU_OS_RELEASE, 'NAME="Ubuntu"\nVERSION_CODENAME=resolute\nUBUNTU_CODENAME=resolute\n')
  const ran = spawnSync('bash', [SCRIPT, ...PACKAGES], {
    encoding: 'utf8',
    env: {
      PATH: bin + Path.delimiter + process.env.PATH,
      FAKE: root,
      ImageOS: 'ubuntu26',
      ImageVersion: '20261207.23.1',
      ...paths,
      ...env,
    },
  })
  const read = (p: string) => Fs.existsSync(p) ? Fs.readFileSync(p, 'utf8') : null
  const result = {
    status: ran.status,
    out: ran.stdout + ran.stderr,
    calls: (read(Path.join(root, 'calls')) ?? '').trim().split('\n').filter((l) => l.startsWith('apt-get')),
    source: read(paths.UBUNTU_SOURCE),
    mirrors: paths.UBUNTU_MIRRORS,
  }
  Fs.rmSync(root, { recursive: true, force: true })
  return result
}

const HEALTHY = 'Types: deb\nURIs: mirror+file:/etc/apt/apt-mirrors.txt\nSuites: resolute\n'

function repaired(uris: string) {
  return 'Types: deb\nURIs: ' + uris + '\n' +
    'Suites: resolute resolute-updates resolute-backports resolute-security\n' +
    'Components: main universe restricted multiverse\n' +
    'Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg\n'
}


describe('the toolchains action\'s Ubuntu package source', { skip: 'win32' === process.platform }, () => {

  test('a healthy runner updates once and changes nothing', () => {
    const ran = runner(HEALTHY, 'http://azure.archive.ubuntu.com/ubuntu/\n')
    strictEqual(ran.status, 0, ran.out)
    deepStrictEqual(ran.calls, ['apt-get update'])
    strictEqual(ran.source, HEALTHY)
    strictEqual(ran.out, '')
  })

  test('an empty source is written again from the mirror list', () => {
    const ran = runner('', 'http://azure.archive.ubuntu.com/ubuntu/\n')
    strictEqual(ran.status, 0, ran.out)
    deepStrictEqual(ran.calls, ['apt-get update', 'apt-get update'])
    strictEqual(ran.source, repaired('mirror+file:' + ran.mirrors))
    ok(/^apt has no candidate for libcurl4-openssl-dev libssl-dev and .*ubuntu\.sources is empty or missing: writing the Ubuntu source for resolute from mirror\+file:/m.test(ran.out), ran.out)
  })

  test('an empty source with no mirror list is written from the archive', () => {
    const ran = runner('', null)
    strictEqual(ran.status, 0, ran.out)
    deepStrictEqual(ran.calls, ['apt-get update', 'apt-get update'])
    strictEqual(ran.source, repaired('http://archive.ubuntu.com/ubuntu/'))
  })

  test('a missing source that the repair does not mend fails, naming the image', () => {
    const ran = runner(null, '', { FAKE_NO_ARCHIVE: '1' })
    strictEqual(ran.status, 1, ran.out)
    deepStrictEqual(ran.calls, ['apt-get update', 'apt-get update'])
    ok(ran.out.includes('::error::the runner (image ubuntu26 version 20261207.23.1) has no Ubuntu ' +
      'package source: apt has no candidate for libcurl4-openssl-dev libssl-dev'), ran.out)
  })

  test('an update another source refuses goes on when apt has the packages', () => {
    const ran = runner(HEALTHY, 'http://azure.archive.ubuntu.com/ubuntu/\n', { FAKE_REFUSED: '1' })
    strictEqual(ran.status, 0, ran.out)
    deepStrictEqual(ran.calls, ['apt-get update'])
    strictEqual(ran.source, HEALTHY)
    ok(ran.out.includes('::warning::apt-get update failed with status 100: going on if apt has a ' +
      'candidate for libcurl4-openssl-dev libssl-dev'), ran.out)
  })

  test('a refused update that leaves a package without a candidate still fails', () => {
    const ran = runner(HEALTHY, null, { FAKE_REFUSED: '1', FAKE_NO_ARCHIVE: '1' })
    strictEqual(ran.status, 1, ran.out)
    deepStrictEqual(ran.calls, ['apt-get update'])
    strictEqual(ran.source, HEALTHY)
    ok(ran.out.includes('::warning::apt-get update failed with status 100'), ran.out)
    ok(ran.out.includes('version 20261207.23.1) has no Ubuntu package source'), ran.out)
  })

  test('a refused update of a repaired source goes on when apt has the packages', () => {
    const ran = runner('', null, { FAKE_REFUSED: '1' })
    strictEqual(ran.status, 0, ran.out)
    deepStrictEqual(ran.calls, ['apt-get update', 'apt-get update'])
    strictEqual(ran.source, repaired('http://archive.ubuntu.com/ubuntu/'))
  })

  test('a source that holds something is never rewritten', () => {
    const ran = runner(HEALTHY, null, { FAKE_NO_ARCHIVE: '1' })
    strictEqual(ran.status, 1, ran.out)
    deepStrictEqual(ran.calls, ['apt-get update'])
    strictEqual(ran.source, HEALTHY)
    ok(ran.out.includes('version 20261207.23.1) has no Ubuntu package source'), ran.out)
  })
})
