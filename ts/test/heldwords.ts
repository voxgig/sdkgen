// What a shape lane holds a suite's `binary: `, `codec: ` and `clean: `
// lines to: a tally, the reference's words for a block left out, or a line
// its own target prints for a reason of its platform or runtime.


// What a suite prints for a block it leaves out, in the reference's words.
const LEFT_OUT_LINES = [
  'binary: skipped, this SDK declares no binary slot',
  'binary: skipped, this SDK declares no binary slot, only upload sessions',
  'binary: store skipped, this SDK declares no binary slot to read',
  'binary: arguments skipped, this SDK declares no binary slot that takes an argument outside its path',
  'binary: resume skipped, this SDK declares no binary slot to read',
  'binary: session skipped, this SDK declares no upload session',
  'binary: hardening skipped, this SDK declares no binary slot, only upload sessions',
  'binary: transport skipped, this SDK declares no binary slot, only upload sessions',
  'binary: indirect skipped, this SDK declares no slot that a link moves',
  'binary: indirect skipped, this SDK does not have the indirect plugin active',
  'binary: link skipped, this SDK does not have the indirect plugin active',
  'binary: linked sessions skipped, this SDK declares no slot that such a session writes',
  'binary: linked sessions skipped, this SDK does not have the indirect plugin active',
  'binary: uploads in parts skipped, this SDK declares no upload in parts',
  'binary: origins skipped, this SDK declares no binary slot',
  'binary: origins has no read slot to follow',
  'binary: origins has no write slot to refuse',
  'clean: capability skipped, this SDK declares no binary slot',
  'clean: link skipped, no answer of this SDK hands out a link to a file',
]

// The line for an endpoint that a call reaches only by giving a header of its transfer.
const LEFT_OUT_ENDPOINT = new RegExp('^(binary|codec): \\w+\\.\\w+(:\\S+)? left out, its endpoint requires ' +
  '(accept-encoding|content-length|if-match|if-none-match|if-range|range)$', 'i')

// The line for coded points of which the codec suite drives none.
const LEFT_OUT_UNDRIVEN = new RegExp('^codec: skipped, the suite sends what a write sends and reads what a ' +
  'load reads, so it drives none of \\w+\\.\\w+(:[^\\s,]+)?(, \\w+\\.\\w+(:[^\\s,]+)?)*$')

// The lines a suite prints that say how much it ran, and one per case.
const TALLY_LINES = [
  /^(binary|codec|clean): ([a-z]+ ){0,2}ran \d+ case\(s\), \d+ failed$/,
  /^binary: uploads in parts ran \d+ case\(s\), \d+ failed$/,
  /^clean: ((content|response|answer|link|capability) )?swept \d+ surface\(s\), \d+ leak\(s\)(: no transport follows a redirect here)?$/,
  /^clean: capability left \d+ value\(s\) with the client, hid plain words in \d+ call\(s\)$/,
  /^clean: \d+ other credential record\(s\) carried a canary(: \S.*)?$/,
  /^binary: origins refused \d+ redirect\(s\), followed \d+, leaked \d+ credential\(s\)$/,
  /^(binary|codec|clean): (ok|FAILED) \S.*$/,
  // The summary of c's test harness, named after the suite.
  /^(binary|codec|clean): \d+ checks, \d+ failed$/,
]

type PlatformLine = {
  target: string
  // The exact line, or its pattern where the line names what the run met.
  line: string | RegExp
  // A line the pattern stands for.
  sample?: string
  // The template that prints it, under tm/<target>, and text it holds.
  file: string
  text?: string
  // When the suite prints it.
  when: string
}

// Lines a target prints, beyond the reference's, for a reason of its
// platform or runtime. A line is accepted only from the target listed.
const PLATFORM_LINES: PlatformLine[] = [
  { target: 'c', line: 'binary: skipped, this platform has no POSIX sockets', file: 'tests/feature/binary/binary_test.c', when: 'where the platform has no POSIX sockets' },
  { target: 'c', line: 'codec: skipped, this platform has no POSIX sockets', file: 'tests/codec_test.c', when: 'where the platform has no POSIX sockets' },
  { target: 'c', line: /^binary: skip .+: this file system holds no 255-byte name$/, sample: 'binary: skip artwork: this file system holds no 255-byte name', file: 'tests/feature/binary/binary_test.c', text: 'this file system holds no 255-byte name', when: 'where the file system holds no 255-byte name' },
  { target: 'c', line: 'binary: H25\'s link case skipped, this platform made no symbolic link', file: 'tests/feature/binary/binary_test.c', when: 'where the platform makes no symbolic link' },
  { target: 'c', line: 'binary: H25\'s swap case skipped, this platform made no symbolic link', file: 'tests/feature/binary/binary_test.c', when: 'where the platform makes no symbolic link' },
  { target: 'clojure', line: 'binary: H9 has no FIFO on this platform', file: 'test/sdk/test/feature/binary/binary_test.clj', when: 'where the platform makes no FIFO' },
  { target: 'clojure', line: 'binary: H37 has no FIFO on this platform', file: 'test/sdk/test/feature/binary/binary_test.clj', when: 'where the platform makes no FIFO' },
  { target: 'clojure', line: 'binary: H25 makes no symbolic link on this platform', file: 'test/sdk/test/feature/binary/binary_test.clj', when: 'where the platform makes no symbolic link' },
  { target: 'clojure', line: 'binary: H25 has no hard link or link count here, so a second name is not checked', file: 'test/sdk/test/feature/binary/binary_test.clj', when: 'where the platform makes no hard link or reports no link count' },
  { target: 'clojure', line: /^binary: H10 names no multi-byte file here: the JVM's file names are \S+$/, sample: 'binary: H10 names no multi-byte file here: the JVM\'s file names are ANSI_X3.4-1968', file: 'test/sdk/test/feature/binary/binary_test.clj', text: 'binary: H10 names no multi-byte file here: the JVM\'s file names are', when: 'where the JVM names files in an encoding that cannot hold the name' },
  { target: 'cpp', line: 'binary: H25\'s link case skipped, this platform made no link', file: 'test/feature/binary/binary_test.cpp', when: 'where the platform makes no symbolic link' },
  { target: 'cpp', line: 'binary: H25\'s hard link case skipped, this platform made no hard link', file: 'test/feature/binary/binary_test.cpp', when: 'where the platform makes no hard link' },
  { target: 'cpp', line: 'binary: H25\'s swap case skipped, this platform made no link', file: 'test/feature/binary/binary_test.cpp', when: 'where the platform makes no symbolic link' },
  { target: 'cpp', line: 'binary: fs cases skipped, this platform has no POSIX files', file: 'test/feature/binary/binary_test.cpp', when: 'where the platform has no POSIX files' },
  { target: 'cpp', line: /^binary: skip .+: this file system holds no 255-byte name$/, sample: 'binary: skip artwork read: this file system holds no 255-byte name', file: 'test/feature/binary/binary_test.cpp', text: ': this file system holds no 255-byte name', when: 'where the file system holds no 255-byte name' },
  { target: 'cpp', line: 'binary: the listener is a supplied system.fetch, in memory', file: 'test/feature/binary/binary_test.cpp', when: 'always: the cpp SDK ships no transport' },
  { target: 'cpp', line: 'binary: this SDK ships no transport: the hop rule and the limits are applied around a supplied system.fetch', file: 'test/codec_test.cpp', text: 'binary: this SDK ships no transport: the hop rule and the limits are applied ', when: 'always: the cpp SDK ships no transport' },
  { target: 'csharp', line: 'binary: hardening: this platform makes no FIFO; the FIFO half is not run', file: 'test/feature/binary/BinaryHardening.cs', when: 'where the platform makes no FIFO' },
  { target: 'csharp', line: 'binary: hardening: this platform refuses to rename a partial the save holds open; the swap while written is not run', file: 'test/feature/binary/BinaryHardening.cs', when: 'where the platform refuses to rename a file held open' },
  { target: 'csharp', line: 'binary: hardening: this platform reports no file identity; the replaced-file case is not run', file: 'test/feature/binary/BinaryHardening.cs', when: 'where the platform reports no file identity' },
  { target: 'csharp', line: 'binary: hardening: this platform reports no file type; the special file case is not run', file: 'test/feature/binary/BinaryHardening.cs', when: 'where the platform reports no file type' },
  { target: 'csharp', line: 'binary: hardening: this platform reports no link count here; the second link row is not run', file: 'test/feature/binary/BinaryHardening.cs', when: 'where the platform reports no link count' },
  { target: 'csharp', line: /^binary: hardening: this file system holds no name of \d+ bytes here; that row is not run$/, sample: 'binary: hardening: this file system holds no name of 255 bytes here; that row is not run', file: 'test/feature/binary/BinaryHardening.cs', text: 'binary: hardening: this file system holds no name of ', when: 'where the file system holds no name that long' },
  { target: 'csharp', line: /^binary: hardening: this file system holds no name ".*"; that row is not run$/, sample: 'binary: hardening: this file system holds no name "\\u00e9.wav"; that row is not run', file: 'test/feature/binary/BinaryHardening.cs', text: '"; that row is not run"', when: 'where the file system cannot hold the name' },
  { target: 'elixir', line: 'binary: H9 has no FIFO on this platform', file: 'test/feature/binary/binary_test.exs', when: 'where the platform makes no FIFO' },
  { target: 'elixir', line: 'binary: H37 has no FIFO on this platform', file: 'test/feature/binary/binary_test.exs', when: 'where the platform makes no FIFO' },
  { target: 'elixir', line: 'binary: H25 has no symbolic link on this platform', file: 'test/feature/binary/binary_test.exs', when: 'where the platform makes no symbolic link' },
  { target: 'elixir', line: 'binary: H25 has no hard link on this platform', file: 'test/feature/binary/binary_test.exs', when: 'where the platform makes no hard link' },
  { target: 'go', line: 'binary: hardening: no FIFO can be made here; the destination half is not run', file: 'test/feature/binary/hardening_test.go', when: 'where the platform makes no FIFO' },
  { target: 'go', line: 'binary: hardening: no FIFO can be made here; the FIFO half is not run', file: 'test/feature/binary/hardening_test.go', when: 'where the platform makes no FIFO' },
  { target: 'go', line: 'binary: this platform made no symbolic link; the link case is left out', file: 'test/feature/binary/resume_test.go', when: 'where the platform makes no symbolic link' },
  { target: 'go', line: 'binary: this platform made no symbolic link; the swap case is left out', file: 'test/feature/binary/resume_test.go', when: 'where the platform makes no symbolic link' },
  { target: 'java', line: 'binary: hardening: no FIFO on this platform, the FIFO half skipped', file: 'test/feature/binary/BinaryHardening.java', text: 'binary: hardening: no FIFO on this platform, the FIFO half ', when: 'where the platform makes no FIFO' },
  { target: 'java', line: 'binary: hardening: no 255-byte or UTF-8 names here, a part of H10 skipped', file: 'test/feature/binary/BinaryHardening.java', when: 'where the file system holds no 255-byte or UTF-8 name' },
  { target: 'java', line: 'binary: hardening: this JVM cannot name a file in UTF-8, skipped', file: 'test/feature/binary/BinaryHardening.java', when: 'where the JVM names files in an encoding other than UTF-8' },
  { target: 'java', line: /^binary: H25 has no link here \(\w+\), so the link is not checked$/, sample: 'binary: H25 has no link here (UnsupportedOperationException), so the link is not checked', file: 'test/feature/binary/BinaryResume.java', text: 'binary: H25 has no link here (', when: 'where the platform makes no symbolic link' },
  { target: 'java', line: /^binary: H25 has no hard link or link count here \(\w+\), so a second name is not checked$/, sample: 'binary: H25 has no hard link or link count here (UnsupportedOperationException), so a second name is not checked', file: 'test/feature/binary/BinaryResume.java', text: 'binary: H25 has no hard link or link count here (', when: 'where the platform makes no hard link or reports no link count' },
  { target: 'java', line: 'binary: H25 has no link here, so a swap is not checked', file: 'test/feature/binary/BinaryResume.java', when: 'where the platform makes no symbolic link' },
  { target: 'kotlin', line: 'binary: hardening: no FIFO on this platform, the FIFO half skipped', file: 'test/feature/binary/BinaryHardening.kt', text: 'binary: hardening: no FIFO on this platform, the FIFO half ', when: 'where the platform makes no FIFO' },
  { target: 'kotlin', line: 'binary: hardening: no 255-byte or UTF-8 names here, a part of H10 skipped', file: 'test/feature/binary/BinaryHardening.kt', when: 'where the file system holds no 255-byte or UTF-8 name' },
  { target: 'kotlin', line: /^binary: H25 has no link here \(\w+\), so the link is not checked$/, sample: 'binary: H25 has no link here (UnsupportedOperationException), so the link is not checked', file: 'test/feature/binary/BinaryResume.kt', text: 'binary: H25 has no link here (', when: 'where the platform makes no symbolic link' },
  { target: 'kotlin', line: /^binary: H25 has no hard link or link count here \(\w+\), so a second name is not checked$/, sample: 'binary: H25 has no hard link or link count here (UnsupportedOperationException), so a second name is not checked', file: 'test/feature/binary/BinaryResume.kt', text: 'binary: H25 has no hard link or link count here (', when: 'where the platform makes no hard link or reports no link count' },
  { target: 'kotlin', line: 'binary: H25 has no link here, so a swap is not checked', file: 'test/feature/binary/BinaryResume.kt', when: 'where the platform makes no symbolic link' },
  { target: 'ocaml', line: 'binary: the listener is a system.fetch in memory: this SDK ships no transport, so redirects are the supplied fetch\'s to follow or refuse', file: 'test/feature/binary/binary_test.ml', text: 'binary: the listener is a system.fetch in memory: this SDK ships no transport, ', when: 'always: the ocaml SDK ships no transport' },
  { target: 'perl', line: 'binary: skipped, this perl forks threads (Windows)', file: 't/feature/binary/binary_test.t', when: 'where perl forks threads (Windows)' },
  { target: 'php', line: 'binary: hardening: no symbolic link on this platform; the link half is not run', file: 'test/feature/binary/BinaryTest.php', when: 'where the platform makes no symbolic link' },
  { target: 'php', line: 'binary: hardening: no symbolic link on this platform; the swap is not run', file: 'test/feature/binary/BinaryTest.php', when: 'where the platform makes no symbolic link' },
  { target: 'php', line: 'binary: hardening: no FIFO on this platform; the destination half is not run', file: 'test/feature/binary/BinaryTest.php', when: 'where the platform makes no FIFO' },
  { target: 'php', line: 'binary: hardening: no FIFO on this platform; the FIFO half is not run', file: 'test/feature/binary/BinaryTest.php', when: 'where the platform makes no FIFO' },
  { target: 'py', line: 'binary: hardening: no symbolic link can be made here; the link half is not run', file: 'test/feature/binary/test_binary.py', when: 'where the platform makes no symbolic link' },
  { target: 'py', line: 'binary: hardening: no hard link can be made here; the second-link half is not run', file: 'test/feature/binary/test_binary.py', when: 'where the platform makes no hard link' },
  { target: 'py', line: 'binary: hardening: no symbolic link can be made here; the swap case is not run', file: 'test/feature/binary/test_binary.py', when: 'where the platform makes no symbolic link' },
  { target: 'py', line: 'binary: hardening: no FIFO can be made here; the destination half is not run', file: 'test/feature/binary/test_binary.py', when: 'where the platform makes no FIFO' },
  { target: 'py', line: 'binary: hardening: no FIFO can be made here; the FIFO half is not run', file: 'test/feature/binary/test_binary.py', when: 'where the platform makes no FIFO' },
  { target: 'py', line: 'binary: hardening: this file system encoding cannot hold the wide name; it is refused', file: 'test/feature/binary/test_binary.py', text: 'binary: hardening: this file system encoding cannot hold the wide name; ', when: 'where the file system encoding cannot hold the name' },
  { target: 'rb', line: 'binary: hardening: no FIFO on this platform; the destination half is not run', file: 'test/feature/binary/binary_test.rb', when: 'where the platform makes no FIFO' },
  { target: 'rb', line: 'binary: hardening: no FIFO on this platform; the FIFO half is not run', file: 'test/feature/binary/binary_test.rb', when: 'where the platform makes no FIFO' },
  { target: 'rb', line: 'binary: hardening: a partial held open cannot be renamed on this platform; the swap half is not run', file: 'test/feature/binary/binary_test.rb', when: 'where the platform refuses to rename a file held open' },
  { target: 'rust', line: 'binary: H9: no mkfifo here, the FIFO half is not run', file: 'tests/feature/binary/test_binary.rs', when: 'where the platform makes no FIFO' },
  { target: 'rust', line: 'binary: H37: no inode here, another file of the same size is not told apart', file: 'tests/feature/binary/test_binary.rs', when: 'where the platform reports no inode' },
  { target: 'rust', line: 'binary: H25: no symbolic link here, the link half is not run', file: 'tests/feature/binary/test_binary.rs', when: 'where the platform makes no symbolic link' },
  { target: 'rust', line: 'binary: H25: no link count here, the second-name half is not run', file: 'tests/feature/binary/test_binary.rs', when: 'where the platform reports no link count' },
  { target: 'rust', line: 'binary: H25: no hard link here, the second-name half is not run', file: 'tests/feature/binary/test_binary.rs', when: 'where the platform makes no hard link' },
  { target: 'rust', line: /^binary: skip .+: the temporary directory holds no 255-byte name$/, sample: 'binary: skip artwork: the temporary directory holds no 255-byte name', file: 'tests/feature/binary/test_binary.rs', text: ': the temporary directory holds no 255-byte name', when: 'where the temporary directory holds no 255-byte name' },
  { target: 'swift', line: 'binary: hardening: no FIFO on this platform, the FIFO half skipped', file: 'Tests/ProjectNameSDKTests/feature/binary/BinaryTest.swift', when: 'where the platform makes no FIFO' },
  { target: 'swift', line: 'binary: hardening: no 255-byte or UTF-8 names here, a part of H10 skipped', file: 'Tests/ProjectNameSDKTests/feature/binary/BinaryTest.swift', when: 'where the file system holds no 255-byte or UTF-8 name' },
  { target: 'swift', line: 'binary: hardening: no symbolic link here, the link half of H25 skipped', file: 'Tests/ProjectNameSDKTests/feature/binary/BinaryTest.swift', when: 'where the platform makes no symbolic link' },
  { target: 'swift', line: 'binary: hardening: no hard link here, the second-link half of H25 skipped', file: 'Tests/ProjectNameSDKTests/feature/binary/BinaryTest.swift', when: 'where the platform makes no hard link' },
  { target: 'swift', line: 'binary: hardening: no symbolic link here, the swap half of H25 skipped', file: 'Tests/ProjectNameSDKTests/feature/binary/BinaryTest.swift', when: 'where the platform makes no symbolic link' },
  { target: 'swift', line: 'binary: transport: URLSession here cannot hold a download back, its H19 case left out', file: 'Tests/ProjectNameSDKTests/feature/binary/BinaryTest.swift', when: 'where URLSession is FoundationNetworking\'s, which cannot pause a transfer it has begun' },
  { target: 'zig', line: 'binary: H9: no FIFO is made here (std.Io makes none), its half is not run', file: 'test/feature/binary/test_binary.zig', when: 'always: zig\'s std.Io makes no FIFO' },
  { target: 'zig', line: 'binary: H37: no FIFO is made here (std.Io makes none), its half is not run', file: 'test/feature/binary/test_binary.zig', when: 'always: zig\'s std.Io makes no FIFO' },
  { target: 'zig', line: 'binary: H25: no link is made here, its link half is not run', file: 'test/feature/binary/test_binary.zig', when: 'where the platform makes no symbolic link' },
  { target: 'zig', line: 'binary: H25: no hard link is made here, its half is not run', file: 'test/feature/binary/test_binary.zig', when: 'where the platform makes no hard link' },
  { target: 'zig', line: 'binary: H25: no link is made here, the swap is not run', file: 'test/feature/binary/test_binary.zig', when: 'where the platform makes no symbolic link' },
  { target: 'zig', line: /^binary: skip .+: the temporary directory holds no 255-byte name$/, sample: 'binary: skip artwork: the temporary directory holds no 255-byte name', file: 'test/feature/binary/test_binary.zig', text: ': the temporary directory holds no 255-byte name', when: 'where the temporary directory holds no 255-byte name' },
]


const platformLine = (target: string, line: string) =>
  PLATFORM_LINES.some((p) => p.target === target &&
    ('string' === typeof p.line ? p.line === line : p.line.test(line)))


const TERMINAL_CODES = /\x1b(\[[0-9;]*m|\([0B])/g

// The suite lines of a run, and those of them that are neither a tally, the
// reference's words, nor a platform line of `target`.
function heldLines(target: string, out: string): { lines: string[], strange: string[] } {
  const lines: string[] = []
  const strange: string[] = []
  let pending = false
  for (const raw of out.split(/\r?\n/)) {
    const line = raw.replace(TERMINAL_CODES, '').trim().replace(/^#\s*/, '')
    // busted names a pending test on the line after its location.
    const named = pending
    pending = /^Pending (->|→) \S+ @ \d+$/.test(line)
    if (named || !/^(binary|codec|clean): /.test(line)) continue
    lines.push(line)
    if (TALLY_LINES.some((re) => re.test(line)) || LEFT_OUT_LINES.includes(line) ||
      LEFT_OUT_ENDPOINT.test(line) || LEFT_OUT_UNDRIVEN.test(line) || platformLine(target, line)) continue
    strange.push(line)
  }
  return { lines, strange }
}


export type { PlatformLine }

export {
  LEFT_OUT_LINES,
  LEFT_OUT_ENDPOINT,
  LEFT_OUT_UNDRIVEN,
  TALLY_LINES,
  PLATFORM_LINES,
  platformLine,
  heldLines,
}
