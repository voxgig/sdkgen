import { test, describe } from 'node:test'
import { ok, deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { PLATFORM_LINES, heldLines } from './heldwords'


const TM = Path.join(__dirname, '..', 'project', '.sdk', 'tm')

// The targets whose shape lanes read their suites, and the reference.
const TARGETS = ['c', 'clojure', 'cpp', 'csharp', 'elixir', 'go', 'java', 'js', 'kotlin', 'lua',
  'ocaml', 'perl', 'php', 'py', 'rb', 'rust', 'scala', 'swift', 'ts', 'zig']

const held = (target: string, line: string) => 0 === heldLines(target, line + '\n').strange.length

const shown = (p: typeof PLATFORM_LINES[number]) =>
  p.sample ?? ('string' === typeof p.line ? p.line : '')

const matches = (p: typeof PLATFORM_LINES[number], line: string) =>
  'string' === typeof p.line ? p.line === line : p.line.test(line)


describe('heldwords: a suite\'s platform lines are accepted by name', () => {

  test('every pattern names a line it stands for', () => {
    for (const p of PLATFORM_LINES) {
      ok('' !== shown(p) && matches(p, shown(p)), p.target + ': ' + String(p.line))
    }
  })

  test('every line is still printed by the template it names', () => {
    for (const p of PLATFORM_LINES) {
      const file = Path.join(TM, p.target, p.file)
      ok(Fs.existsSync(file), p.target + ': no ' + p.file)
      const text = p.text ?? (p.line as string)
      ok(Fs.readFileSync(file, 'utf8').includes(text),
        p.target + ': ' + p.file + ' no longer prints ' + JSON.stringify(text))
    }
  })

  for (const p of PLATFORM_LINES) {
    const line = shown(p)

    test(p.target + ': accepted: ' + line, () => {
      ok(held(p.target, line), 'refused for its own target')
      // As a perl note prints it, too.
      ok(held(p.target, '# ' + line))
    })

    test(p.target + ': refused elsewhere: ' + line, () => {
      const others = TARGETS.filter((t) =>
        !PLATFORM_LINES.some((q) => q.target === t && matches(q, line)))
      ok(others.includes('ts'))
      for (const t of others) ok(!held(t, line), 'accepted for ' + t)
    })
  }

  test('a line no table lists is refused', () => {
    const lines = [
      'binary: hardening: no FIFO on this platform; the destination half is not ran',
      'binary: hardening: this SDK has no named slot; the unknown-slot case is not run',
      'codec: core read skipped, this SDK has no binary read',
      'binary: H25 has no link here (), so the link is not checked',
      'binary: skip : this file system holds no 255-byte name',
    ]
    for (const t of TARGETS) {
      for (const line of lines) ok(!held(t, line), t + ' accepted ' + line)
    }
  })

  test('c\'s harness summary is a tally', () => {
    for (const t of TARGETS) ok(held(t, 'codec: 4 checks, 0 failed'), t)
    ok(!held('c', 'codec: 4 checks'))
  })

  // The clean sweep's count of the other credential records it filled, which a
  // target whose binary and codec lanes run the clean suite too prints there.
  test('the count of other credential records is a tally', () => {
    for (const t of TARGETS) {
      ok(held(t, 'clean: 0 other credential record(s) carried a canary'), t)
      ok(held(t, 'clean: 2 other credential record(s) carried a canary: client.id, client.secret'), t)
    }
    ok(!held('ts', 'clean: other credential record(s) carried a canary'))
    ok(!held('ts', 'clean: 2 other credential record(s) carried a canary: '))
  })

  test('an endpoint left out is named with the transfer header it requires', () => {
    const lines = [
      'codec: annex.load:scan left out, its endpoint requires Range',
      'binary: annex.update left out, its endpoint requires if-match',
    ]
    const strange = [
      'codec: annex.load:scan left out',
      'binary: annex.load:scan left out, its endpoint requires X-Request-Id',
      'clean: annex.load:scan left out, its endpoint requires Range',
    ]
    for (const t of TARGETS) {
      for (const line of lines) ok(held(t, line), t + ' refused ' + line)
      for (const line of strange) ok(!held(t, line), t + ' accepted ' + line)
    }
  })

  test('the codec and binary suites of every target print that line', () => {
    for (const t of TARGETS) {
      const files = Fs.readdirSync(Path.join(TM, t), { recursive: true, withFileTypes: true })
      for (const suite of ['codec', 'binary']) {
        ok(files.some((f) => f.isFile() && f.name.toLowerCase().includes(suite) &&
          Fs.readFileSync(Path.join(f.parentPath, f.name), 'utf8').includes(' left out, its endpoint requires ')),
        t + ': no ' + suite + ' suite names an endpoint it leaves out')
      }
    }
  })

  test('a codec suite that drives none of the coded points names them', () => {
    const none = 'the suite sends what a write sends and reads what a load or a slot reads, so it drives none of'
    for (const t of TARGETS) {
      ok(held(t, 'codec: skipped, ' + none + ' quote.create:verify, quote.load'), t)
      ok(!held(t, 'codec: skipped, ' + none), t + ' accepted a line that names no point')
      ok(!held(t, 'binary: skipped, ' + none + ' quote.load'), t)
    }
  })

  test('busted\'s report of a pending test is the runner\'s, not the suite\'s', () => {
    const name = 'binary: origins this SDK declares no binary slot'
    deepStrictEqual(heldLines('lua', 'Pending -> test/codec_test.lua @ 1033\n' + name + '\n').strange, [])
    deepStrictEqual(heldLines('lua', 'Pending → test/codec_test.lua @ 1033\n' + name + '\n').strange, [])
    deepStrictEqual(heldLines('lua', name + '\n').strange, [name])
    deepStrictEqual(heldLines('lua', 'Pending -> test/codec_test.lua @ 1033\n\n' + name + '\n').strange, [name])
  })

  test('a line is held past the colour codes a runner puts before it', () => {
    // How zig's build runner heads a step's output when CLICOLOR_FORCE is set.
    const out = '\x1b[2mtest-binary\n\x1b(0mq\x1b(B run test\x1b[31m w\n' +
      '\x1b[0mbinary: scan.load left out, its endpoint requires Range\nbinary: ran 3 case(s), 0 failed\n'
    deepStrictEqual(heldLines('zig', out).lines, [
      'binary: scan.load left out, its endpoint requires Range',
      'binary: ran 3 case(s), 0 failed',
    ])
  })

  test('a run keeps the lines it held and names the strange ones', () => {
    const out = [
      'binary: ran 3 case(s), 0 failed',
      'binary: hardening: no FIFO on this platform; the FIFO half is not run',
      'binary: store skipped, this SDK declares no binary slot to read',
      'not a suite line',
      'codec: core read skipped, this SDK has no binary read',
    ].join('\n')
    deepStrictEqual(heldLines('rb', out).strange, ['codec: core read skipped, this SDK has no binary read'])
    deepStrictEqual(heldLines('ts', out).strange, [
      'binary: hardening: no FIFO on this platform; the FIFO half is not run',
      'codec: core read skipped, this SDK has no binary read',
    ])
    deepStrictEqual(heldLines('rb', out).lines.length, 4)
  })
})
