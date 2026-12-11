/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

// Output that means the toolchain cannot run here, read line by line in the
// shape the toolchain or its dependency tool writes, so that what a suite
// prints about its own subject cannot turn its failure into a skip.

// Surefire's summary names each failed test as `Class.method:line`, with its
// message after: that message is the suite's.
const MAVEN = '^\\[(?:ERROR|FATAL|WARNING)\\](?!\\s+[\\w$]+(?:[.>][\\w$]+)+(?::\\d+)?\\s) .*'
const CLASSPATH = '(?:' + MAVEN + '|^Error building classpath\\. )'

const LINE_UNUSABLE = [
  /python[\w.]*(?:\.exe)?: No module named pytest$/,
  /cannot load such file -- minitest\S* \(LoadError\)$/,
  new RegExp(MAVEN + 'Could not resolve dependencies'),
  new RegExp(MAVEN + 'Non-resolvable'),
  new RegExp(MAVEN + 'Cannot access central'),
  new RegExp(CLASSPATH + 'Could not find artifact'),
  new RegExp(CLASSPATH + 'Could not transfer artifact'),
  /Can't locate Test\/More\.pm in @INC/,
  /Can't locate builtin\.pm in @INC/,
  /requires perl 5\.36 or later \(this is [\d.]+\)/,
]

// A suite's own probes reach loopback listeners; a dependency fetch names a
// host off this machine, or is one of Gradle's `> ` cause lines.
const NETWORK = /Network is unreachable|Connection (?:refused|timed out)|Read timed out/
const GRADLE_CAUSE = /^\s*> /
const HOST = /(?:https?:\/\/|\bConnect to )(\[[^\]]*\]|[^\s/:'"()\]]+)/g
const LOOPBACK = /^(?:127\.\d+\.\d+\.\d+|localhost|\[::1\]|::1|0\.0\.0\.0)$/i

const UNUSABLE = [...LINE_UNUSABLE, NETWORK]

function remote(line: string): boolean {
  return [...line.matchAll(HOST)].some((m) => !LOOPBACK.test(m[1]))
}

function fetchFailed(line: string): boolean {
  return NETWORK.test(line) && (GRADLE_CAUSE.test(line) || remote(line))
}

// `extra` is a lane's own pattern, read over the whole output.
function unusable(out: string, extra?: RegExp): RegExp | undefined {
  const lines = out.replace(/\x1b\[[0-9;]*m/g, '').split(/\r?\n/)
  for (const line of lines) {
    const gap = LINE_UNUSABLE.find((re) => re.test(line))
    if (null != gap) return gap
    if (fetchFailed(line)) return NETWORK
  }
  return null != extra && extra.test(out) ? extra : undefined
}

export { UNUSABLE, unusable }
