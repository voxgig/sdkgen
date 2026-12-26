import { test, describe, before } from 'node:test'
import { ok, strictEqual, deepStrictEqual } from 'node:assert'

import { memfs } from 'memfs'

import { SdkGen } from '../dist/sdkgen.js'
import { STAGE, SCAFFOLD, layeredFs, makeLog, makeModel, makeRoot } from './generateharness'
import { recipeLines } from './makerecipes'


const TARGETS = ['java', 'kotlin', 'scala', 'clojure', 'csharp']

// The secrets suites of java and kotlin start a child JVM, and ship only with
// the feature.
const SECRETS = 'main: kit: feature: secrets: { active: true plugin: vault: active: true }\n' +
  'main: kit: config: auth: active: true'

// The most heap, in MB, each JVM held in a solo make test of a 307-entity
// model before these ceilings were set. The Gradle daemon filled the
// 1,113 MB the JVM gave it by default there, and finished within it.
const USED_MB = {
  maven: 289,
  surefire: 134,
  gradle: 1113,
  gradleTest: 209,
  scala: 52,
  clojure: 350,
}

// How a test JVM starts the probe JVM, in each language, up to its class path.
const CHILD_JVM: Record<string, RegExp> = {
  java: /ProcessHandle\.current\(\)\.info\(\)\.command\(\)\.orElse\("java"\),([\s\S]*?)"-cp"/g,
  kotlin: /ProcessHandle\.current\(\)\.info\(\)\.command\(\)\.orElse\("java"\),([\s\S]*?)"-cp"/g,
  scala: /ProcessHandle\.current\(\)\.info\(\)\.command\(\)\.orElse\("java"\),([\s\S]*?)"-cp"/g,
  clojure: /\(\.orElse \(\.command \(\.info \(java\.lang\.ProcessHandle\/current\)\)\) "java"\)([\s\S]*?)"-cp"/g,
}


function heapMb(opts: string): number {
  const m = /-Xmx(\d+)([kmg])\b/i.exec(opts)
  ok(null != m, 'no -Xmx in: ' + opts)
  return Number(m[1]) * ({ k: 1 / 1024, m: 1, g: 1024 } as any)[m[2].toLowerCase()]
}

function properties(text: string): Record<string, string> {
  const props: Record<string, string> = {}
  for (const line of text.split('\n')) {
    const m = /^([^#=\s][^=]*)=(.*)$/.exec(line)
    if (null != m) props[m[1].trim()] = m[2].trim()
  }
  return props
}


describe('build settings of the JVM and .NET targets', () => {

  let out: Record<string, string> = {}

  before(async () => {
    const { fs, vol } = memfs({})
    const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog() })
    const cwd = process.cwd()
    process.chdir(SCAFFOLD)
    try {
      const res = await sdkgen.generate({
        model: makeModel(TARGETS, undefined, SECRETS, ['test', 'log', 'secrets']), root: makeRoot(),
      })
      strictEqual(res.ok, true, 'generation did not report ok')
    }
    finally {
      process.chdir(cwd)
    }
    const stage = STAGE.split('\\').join('/').replace(/^[A-Za-z]:/, '') + '/'
    for (const [path, content] of Object.entries(vol.toJSON() as Record<string, string>)) {
      const key = path.split('\\').join('/').replace(/^[A-Za-z]:/, '')
      if (key.startsWith(stage)) out[key.slice(stage.length)] = content
    }
  })


  test('java: Maven and the test JVM each have a heap ceiling', () => {
    const config = out['java/.mvn/jvm.config']
    ok(null != config, 'no java/.mvn/jvm.config')
    ok(heapMb(config) >= 2 * USED_MB.maven, 'Maven\'s heap ceiling is below twice its use: ' + config)
    ok(config.includes('-XX:+UseSerialGC'), config)

    const pom = out['java/pom.xml']
    const props = /<properties>([\s\S]*?)<\/properties>/.exec(pom)![1]
    const argLine = /<argLine>([^<]*)<\/argLine>/.exec(props)
    ok(null != argLine, 'the test JVM\'s options are not the argLine property, which -DargLine overrides')
    ok(heapMb(argLine[1]) >= 2 * USED_MB.surefire, 'the test JVM\'s ceiling is below twice its use')
    const surefire = /<artifactId>maven-surefire-plugin<\/artifactId>[\s\S]*?<\/configuration>/.exec(pom)![0]
    ok(surefire.includes('<forkCount>1</forkCount>'), surefire)
    ok(!surefire.includes('<argLine>'), 'an argLine in the plugin configuration hides -DargLine')
  })


  test('kotlin: one Gradle daemon compiles Kotlin, and stops when idle', () => {
    const text = out['kotlin/gradle.properties']
    ok(null != text, 'no kotlin/gradle.properties')
    const props = properties(text)
    strictEqual(props['kotlin.compiler.execution.strategy'], 'in-process')
    ok(Number(props['org.gradle.daemon.idletimeout']) <= 10 * 60 * 1000,
      'the daemon idles for longer than ten minutes: ' + props['org.gradle.daemon.idletimeout'])
    strictEqual(props['org.gradle.workers.max'], '2')
    ok(heapMb(props['org.gradle.jvmargs']) >= 2 * USED_MB.gradle,
      'the daemon\'s heap ceiling is below twice its use: ' + props['org.gradle.jvmargs'])
    ok(props['org.gradle.jvmargs'].includes('-XX:MaxMetaspaceSize='), props['org.gradle.jvmargs'])

    const testTask = /^tasks\.test \{[\s\S]*?^\}/m.exec(out['kotlin/build.gradle.kts'])![0]
    ok(testTask.includes('maxParallelForks = 1'), testTask)
    const testHeap = /maxHeapSize = providers\.gradleProperty\("testMaxHeap"\)\.getOrElse\("(\w+)"\)/.exec(testTask)
    ok(null != testHeap, 'the test JVM\'s heap is not the testMaxHeap property: ' + testTask)
    ok(heapMb('-Xmx' + testHeap[1]) >= 2 * USED_MB.gradleTest, 'the test JVM\'s ceiling is below twice its use')
  })


  test('scala: make test compiles once with no server, then runs each main with a heap ceiling', () => {
    const make = out['scala/Makefile']
    const calls = make.split('\n').filter((line) => /\bscala-cli\b/.test(line) && !/^\s*#/.test(line))
    ok(0 < calls.length)
    for (const call of calls) {
      ok(!/\bscala-cli run\b/.test(call), 'a recipe runs a main through scala-cli: ' + call)
      ok(call.includes('--server=false'), 'a recipe starts the compile server: ' + call)
    }
    const lines = recipeLines(make, 'test', false)
    strictEqual(lines[0], '$(classpath)')
    const mains = lines.slice(1)
    ok(8 < mains.length, lines.join('\n'))
    for (const line of mains) ok(line.startsWith('$(main) '), line)

    const javaSources = /^JAVA_SOURCES = (.*)$/m.exec(make)![1].split(/\s+/).sort()
    deepStrictEqual(javaSources, Object.keys(out).filter((path) => /^scala\/.*\.java$/.test(path))
      .map((path) => path.slice('scala/'.length)).sort(),
    'scala-cli compiles no Java source without its server, so javac compiles each one')

    const jvm = /^SCALA_TEST_JVM \?= (.*)$/m.exec(make)![1]
    ok(heapMb(jvm) >= 2 * USED_MB.scala, 'the run JVM\'s ceiling is below twice its use: ' + jvm)
    const opt = /^\/\/> using javaOpt (.*)$/m.exec(out['scala/project.scala'])
    ok(null != opt, 'project.scala gives scala-cli run no JVM options')
    deepStrictEqual(opt[1].split(/\s+/).map((o: string) => JSON.parse(o)), jvm.split(/\s+/),
      'scala-cli run and make test start their JVMs with different options')
  })


  test('clojure: both test aliases start their JVM with a heap ceiling', () => {
    const deps = out['clojure/deps.edn'].slice(out['clojure/deps.edn'].indexOf(':aliases'))
    for (const alias of ['test', 'test-compile']) {
      const body = new RegExp(':' + alias + '\\n\\s*\\{([^}]*)\\}').exec(deps)
      ok(null != body, alias + ': no alias in deps.edn')
      const opts = /:jvm-opts \[([^\]]*)\]/.exec(body[1])
      ok(null != opts, alias + ': the alias sets no :jvm-opts')
      ok(heapMb(opts[1]) >= 2 * USED_MB.clojure, alias + ': the ceiling is below twice the use')
    }
  })


  test('csharp: no build server outlives make test or make build', () => {
    const make = out['csharp/Makefile']
    for (const recipe of ['test', 'build']) {
      const lines = recipeLines(make, recipe, false).filter((line) => line.startsWith('dotnet '))
      ok(0 < lines.length, recipe)
      for (const line of lines) ok(line.includes('--disable-build-servers'), recipe + ': ' + line)
    }
    const projects = Object.keys(out).filter((path) => /^csharp\/.*\.csproj$/.test(path))
    strictEqual(projects.length, 2, projects.join(', '))
    for (const path of projects) {
      ok(out[path].includes('<UseSharedCompilation>false</UseSharedCompilation>'),
        path + ': a direct build starts the compiler server')
    }
  })


  for (const target of Object.keys(CHILD_JVM)) {
    test(target + ': a probe JVM a test starts has a heap ceiling', () => {
      let children = 0
      for (const [path, content] of Object.entries(out)) {
        if (!path.startsWith(target + '/')) continue
        for (const m of content.matchAll(CHILD_JVM[target])) {
          children++
          ok(/-Xmx/.test(m[1]) && /maxMemory/.test(m[1]),
            path + ': a child JVM starts without its parent\'s heap ceiling:' + m[1])
          ok(m[1].includes('-XX:+UseSerialGC'), path + ':' + m[1])
        }
      }
      strictEqual(children, 3, target + ': the probe JVMs found')
    })
  }
})
