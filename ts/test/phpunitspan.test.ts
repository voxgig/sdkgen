/* Copyright (c) 2026 Voxgig Ltd, MIT License */

// The generated php suites run on whatever PHPUnit a machine has: the SDK
// asks for a recent one, and a CI image may hold a much older one. An
// assertion only one end of that span has passes at one desk and is an
// undefined method on the other, so the suites keep to what both ends have.

import { test, describe } from 'node:test'
import { deepStrictEqual, ok } from 'node:assert'
import { readFileSync, readdirSync } from 'node:fs'
import * as Path from 'node:path'


const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')

// Added after PHPUnit 8.
const ADDED_LATER = [
  'assertFileDoesNotExist', 'assertDirectoryDoesNotExist', 'assertIsNotReadable',
  'assertIsNotWritable', 'assertFileIsNotReadable', 'assertFileIsNotWritable',
  'assertDirectoryIsNotReadable', 'assertDirectoryIsNotWritable',
  'assertMatchesRegularExpression', 'assertDoesNotMatchRegularExpression',
  'assertObjectEquals', 'assertObjectHasProperty', 'assertObjectNotHasProperty',
  'assertIsList', 'assertStringEqualsStringIgnoringLineEndings',
  'assertStringContainsStringIgnoringLineEndings', 'assertFileMatchesFormat',
  'assertStringMatchesFormatFile',
]

// In PHPUnit 8 and gone since.
const REMOVED_SINCE = [
  'assertFileNotExists', 'assertDirectoryNotExists', 'assertNotIsReadable',
  'assertNotIsWritable', 'assertFileNotIsReadable', 'assertFileNotIsWritable',
  'assertDirectoryNotIsReadable', 'assertDirectoryNotIsWritable',
  'assertRegExp', 'assertNotRegExp', 'expectExceptionMessageRegExp',
  'assertEqualXMLStructure', 'assertAttributeEquals', 'assertInternalType',
  'assertArraySubset', 'setExpectedException',
]


function walk(dir: string): string[] {
  const out: string[] = []
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = Path.join(dir, entry.name)
    if (entry.isDirectory()) {
      out.push(...walk(full))
    }
    else {
      out.push(full)
    }
  }
  return out
}


describe('php suites keep to what every PHPUnit they meet has', () => {

  const files = [
    ...walk(Path.join(SDK, 'tm', 'php')).filter((f) => f.endsWith('.php')),
    ...walk(Path.join(SDK, 'src', 'cmp', 'php')).filter((f) => f.endsWith('.ts')),
  ]

  test('the php trees hold sources to scan', () => {
    ok(20 < files.length, 'only ' + files.length + ' php sources found')
  })

  test('no assertion that only one end of the span has', () => {
    const names = [...ADDED_LATER, ...REMOVED_SINCE]
    const word = new RegExp('\\b(' + names.join('|') + ')\\s*\\(')
    const found: string[] = []
    for (const file of files) {
      const lines = readFileSync(file, 'utf8').split('\n')
      lines.forEach((line, i) => {
        const m = word.exec(line)
        if (null != m) {
          found.push(Path.relative(SDK, file) + ':' + (i + 1) + ' ' + m[1])
        }
      })
    }
    deepStrictEqual(found, [])
  })

  // An older PHPUnit reads the annotation and a newer one the attribute.
  test('a data provider named by an attribute is named by an annotation too', () => {
    const found: string[] = []
    for (const file of files) {
      const lines = readFileSync(file, 'utf8').split('\n')
      lines.forEach((line, i) => {
        const m = /#\[\s*\\?(?:PHPUnit\\Framework\\Attributes\\)?DataProvider\('(\w+)'\)/.exec(line)
        if (null != m && !lines.slice(Math.max(0, i - 4), i).join('\n').includes('@dataProvider ' + m[1])) {
          found.push(Path.relative(SDK, file) + ':' + (i + 1) + ' ' + m[1])
        }
      })
    }
    deepStrictEqual(found, [])
  })
})
