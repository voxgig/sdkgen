import { test, describe } from 'node:test'
import { ok, deepStrictEqual } from 'node:assert'

import Fs from 'node:fs'
import Path from 'node:path'

import { Aontu } from 'aontu'

import { portableLine, unixRecipes, recipeLines } from './makerecipes'


const SDK = Path.join(__dirname, '..', 'project', '.sdk')

// The targets whose recipes other than publish delegate to their toolchain.
const TOOLCHAIN_ONLY = ['csharp', 'go', 'java', 'js', 'kotlin', 'rust', 'swift', 'ts']


function makefileTargets(): string[] {
  return Fs.readdirSync(Path.join(SDK, 'tm'))
    .filter((t) => Fs.existsSync(Path.join(SDK, 'tm', t, 'Makefile')))
    .filter((t) => Fs.existsSync(Path.join(SDK, 'model', 'target', t + '.aontu')))
    .sort()
}

function declared(target: string): string[] {
  const path = Path.join(SDK, 'model', 'target', target + '.aontu')
  const errs: any[] = []
  const model = new Aontu().generate(Fs.readFileSync(path, 'utf8'), { path, errs } as any)
  deepStrictEqual(errs, [], target + ': the model file does not compile')
  return [...Object.values(model?.main?.kit?.target?.[target]?.make?.unix ?? {})] as string[]
}

function makefile(target: string): string {
  return Fs.readFileSync(Path.join(SDK, 'tm', target, 'Makefile'), 'utf8')
}


describe('windows shell', () => {

  test('a recipe line is portable only when cmd.exe and sh read it alike', () => {
    for (const line of [
      'npm test', 'cargo test', 'go test ./... -v', '@echo "No build step"',
      'dotnet test test/XTest.csproj', '-swift package reset', '$(GRADLE) test',
      'node -e "for (const p of [\'dist\']) require(\'fs\').rmSync(p, { force: true })"',
    ]) ok(portableLine(line), line)
    for (const line of [
      'rm -rf node_modules', 'swift package clean 2>/dev/null || true',
      './vendor/bin/phpunit test', 'ruby -e \'Dir.glob("x")\'', 'echo $$HOME',
      'find . -name x -delete', 'if [ -n "$(X)" ]; then x; fi', 'a; \\',
    ]) ok(!portableLine(line), line)
  })


  test('an OS branch is read for the platform asked about', () => {
    const text = '.PHONY: clean\nclean:\nifeq ($(OS),Windows_NT)\n\tdotnet clean\nelse\n\trm -rf bin\nendif\n'
    deepStrictEqual(unixRecipes(text, true), [])
    deepStrictEqual(unixRecipes(text, false), ['clean'])
    deepStrictEqual(recipeLines(text, 'clean', true), ['dotnet clean'])
  })


  test('a global SHELL makes every recipe a Unix one, a target-specific one only its own', () => {
    deepStrictEqual(unixRecipes('.PHONY: a b\nSHELL := /bin/bash\na:\n\tnpm test\nb:\n\tnpm test\n'),
      ['a', 'b'])
    deepStrictEqual(unixRecipes('.PHONY: a b\nb: SHELL := /bin/bash\na:\n\tnpm test\nb:\n\tx=$$(y)\n'),
      ['b'])
  })


  for (const target of makefileTargets()) {
    test(target + ': the model names the recipes that need a Unix shell on Windows', () => {
      deepStrictEqual(declared(target), unixRecipes(makefile(target)),
        target + ': main.kit.target.' + target + '.make.unix differs from its Makefile')
    })
  }


  test('the toolchain targets need a Unix shell only to publish', () => {
    for (const target of TOOLCHAIN_ONLY) {
      deepStrictEqual(unixRecipes(makefile(target)), ['publish'], target)
    }
  })
})
