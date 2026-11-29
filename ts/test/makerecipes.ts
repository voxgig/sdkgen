// What a generated Makefile asks of the shell that runs it. GNU make on
// Windows runs a recipe through cmd.exe unless a Unix shell is installed.

type Rule = { names: string[], prereqs: string[], recipe: string[] }

type Makefile = { rules: Rule[], phony: string[], shell: boolean }


const POSIX_TOOLS = new Set([
  'rm', 'find', 'cp', 'mv', 'mkdir', 'cat', 'sed', 'grep', 'test', 'printf',
  'tr', 'head', 'tail', 'true', 'false', 'sh', 'bash', 'export', 'touch',
  'ln', 'chmod', 'env', 'xargs', 'awk', 'diff', 'for', 'if', 'while', 'case',
])


function parseMakefile(text: string, windows: boolean): Makefile {
  const rules: Rule[] = []
  const phony: string[] = []
  let shell = false
  let cur: Rule | null = null
  const stack: { os: boolean | null, then: boolean }[] = []
  const live = () => stack.every((c) => null == c.os || c.os === c.then)

  for (const line of text.split(/\r?\n/)) {
    const cond = /^(ifeq|ifneq|ifdef|ifndef)\s+(.*)$/.exec(line)
    if (cond) {
      const os = /^\(\$\(OS\),\s*Windows_NT\)$/.test(cond[2].trim())
        ? ('ifeq' === cond[1]) === windows : null
      stack.push({ os, then: true })
      continue
    }
    if (/^else\b/.test(line)) {
      if (stack.length) stack[stack.length - 1].then = false
      continue
    }
    if (/^endif\b/.test(line)) {
      stack.pop()
      continue
    }
    if (!live()) continue

    if (line.startsWith('\t')) {
      if (cur) cur.recipe.push(line.slice(1))
      continue
    }
    if ('' === line.trim() || line.startsWith('#')) continue

    if (/^SHELL\s*:?=/.test(line)) {
      shell = true
      cur = null
      continue
    }
    const rule = /^([^:=#]+?)\s*:(?![=:])(.*)$/.exec(line)
    if (null == rule || /^[^=]*[:?+]?=/.test(rule[2])) {
      cur = null
      continue
    }
    const names = rule[1].trim().split(/\s+/)
    const prereqs = rule[2].replace(/#.*$/, '').trim().split(/\s+/).filter((p) => '' !== p)
    if ('.PHONY' === names[0]) {
      phony.push(...prereqs.filter((p) => '\\' !== p))
      cur = null
      continue
    }
    cur = { names, prereqs, recipe: [] }
    rules.push(cur)
  }
  return { rules, phony, shell }
}


// A recipe line cmd.exe and sh both run the same way: one command, its
// arguments and double-quoted strings, nothing that only a Unix shell reads.
function portableLine(line: string): boolean {
  const cmd = line.replace(/^[@+-]+/, '').trim()
  if (/\$\$|\\$/.test(cmd)) return false
  const bare = cmd.replace(/"[^"]*"/g, '""')
  if (/['`|;<>]|\[ /.test(bare)) return false
  const first = bare.split(/\s+/)[0]
  return !POSIX_TOOLS.has(first) && !first.startsWith('./')
}


// The phony recipes that need a Unix shell, through their own lines or a
// prerequisite rule's.
function unixRecipes(text: string, windows: boolean = true): string[] {
  const mk = parseMakefile(text, windows)
  const byName = new Map<string, Rule>()
  for (const rule of mk.rules) for (const name of rule.names) byName.set(name, rule)

  const memo = new Map<string, boolean>()
  const needs = (name: string): boolean => {
    if (memo.has(name)) return memo.get(name)!
    memo.set(name, false)
    const rule = byName.get(name)
    const res = null != rule &&
      (rule.recipe.some((l) => !portableLine(l)) || rule.prereqs.some(needs))
    memo.set(name, res)
    return res
  }
  return [...new Set(mk.phony)].filter((name) => byName.has(name) && (mk.shell || needs(name))).sort()
}


// One recipe's command lines for this platform, `@echo` lines dropped.
function recipeLines(text: string, name: string, windows: boolean): string[] {
  const rule = parseMakefile(text, windows).rules.find((r) => r.names.includes(name))
  return null == rule ? [] : rule.recipe
    .filter((l) => !/^[@+-]*echo\b/.test(l.replace(/^[@+-]+/, '')) && !/^@echo\b/.test(l))
}


// A portable line as the argv make would hand the shell.
function recipeArgv(line: string): string[] {
  const cmd = line.replace(/^[@+-]+/, '').trim()
  const argv: string[] = []
  const re = /"([^"]*)"|(\S+)/g
  let m: RegExpExecArray | null
  while (null != (m = re.exec(cmd))) argv.push(null != m[1] ? m[1] : m[2])
  return argv
}


export {
  parseMakefile,
  portableLine,
  unixRecipes,
  recipeLines,
  recipeArgv,
}
