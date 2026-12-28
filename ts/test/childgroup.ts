import Fs from 'node:fs'
import Os from 'node:os'
import { spawn } from 'node:child_process'


// node childgroup.js <timeout ms> <sweep 0|1> <command> [args...]
// Runs the command as the leader of its own process group, which a timeout, a
// forwarded signal or the parent's end stops whole, as does its own end where a
// program it left holds the output; a sweep stops the rest as well. A timeout
// or a launch failure is reported on descriptor 3, which the caller opens.

const REPORT_FD = 3
const GRACE_MS = 2000
const LINGER_MS = 5000
const POLL_MS = 100
const PARENT_POLL_MS = 1000
const FORWARDED: NodeJS.Signals[] = ['SIGINT', 'SIGTERM', 'SIGHUP']


function signalGroup(pid: number, signal: NodeJS.Signals | 0): boolean {
  try {
    process.kill(-pid, signal)
    return true
  }
  catch {
    return false
  }
}


// TERM the group, then KILL whatever is still in it after the grace period.
function stopGroup(pid: number, done: () => void, signal: NodeJS.Signals = 'SIGTERM'): void {
  if (!signalGroup(pid, signal)) return done()
  const until = Date.now() + GRACE_MS
  const poll = setInterval(() => {
    if (signalGroup(pid, 0) && Date.now() < until) return
    clearInterval(poll)
    signalGroup(pid, 'SIGKILL')
    done()
  }, POLL_MS)
}


function report(fields: object): void {
  try {
    Fs.writeSync(REPORT_FD, JSON.stringify(fields))
  }
  catch {
  }
}


// Ends as the command did: by its signal where node lets a process raise one
// on itself, else by the shell's code for it.
function endBy(signal: NodeJS.Signals): void {
  process.stdout.write('', () => process.stderr.write('', () => {
    process.removeAllListeners(signal)
    process.kill(process.pid, signal)
    setTimeout(() => process.exit(128 + (Os.constants.signals[signal] ?? 0)), POLL_MS)
  }))
}


function main([ms, sweep, cmd, ...args]: string[]): void {
  const parent = process.ppid
  let timedOut = false
  let caught: NodeJS.Signals | null = null
  let failed = false

  const child = spawn(cmd, args, { detached: true, stdio: ['inherit', 'pipe', 'pipe'] })
  child.stdout!.pipe(process.stdout)
  child.stderr!.pipe(process.stderr)

  // A process outside the group can hold the pipes, so they close here too.
  const kill = () => {
    if (null != child.pid) signalGroup(child.pid, 'SIGKILL')
    child.stdout!.destroy()
    child.stderr!.destroy()
  }
  const timer = setTimeout(() => {
    timedOut = true
    kill()
  }, Number(ms))
  const orphaned = setInterval(() => {
    if (process.ppid !== parent) kill()
  }, PARENT_POLL_MS)
  let lingering: NodeJS.Timeout | undefined
  child.on('exit', () => { lingering = setTimeout(kill, LINGER_MS) })

  for (const signal of FORWARDED) {
    process.on(signal, () => {
      caught = signal
      if (null != child.pid) stopGroup(child.pid, kill, signal)
    })
  }

  child.on('error', (err: Error) => {
    if (null != child.pid) return
    failed = true
    clearTimeout(timer)
    clearInterval(orphaned)
    report({ unlaunchable: err.message })
    process.exitCode = 127
  })

  child.on('close', (code: number | null, signal: NodeJS.Signals | null) => {
    clearTimeout(timer)
    clearTimeout(lingering)
    clearInterval(orphaned)
    if (failed) return
    const end = () => {
      if (timedOut) {
        report({ timedOut: true })
        process.exitCode = 1
      }
      else if (null != caught || null != signal) {
        endBy((caught ?? signal)!)
      }
      else {
        process.exitCode = code ?? 1
      }
    }
    if ('1' === sweep || null != caught) stopGroup(child.pid!, end)
    else end()
  })
}


main(process.argv.slice(2))
