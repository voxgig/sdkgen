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

// The methods of `TestCase` that only PHPUnit 8.5 or only 11.5 has. A test
// class that declares one stops the run on the release that has it.
const TESTCASE_ONE_END = `
  addWarning at attribute attributeEqualTo classHasAttribute classHasStaticAttribute contains
  createResult dataDescription doubledTypes expectDeprecation expectDeprecationMessage
  expectDeprecationMessageMatches expectError expectErrorMessage expectErrorMessageMatches
  expectExceptionMessageRegExp expectNotice expectNoticeMessage expectNoticeMessageMatches
  expectWarning expectWarningMessage expectWarningMessageMatches getActualOutput getAnnotations
  getDataSetAsString getDependencies getDependencyInput getExpectedException
  getExpectedExceptionCode getExpectedExceptionMessage getExpectedExceptionMessageRegExp
  getGroups getMockClass getName getNumAssertions getObjectAttribute getProvidedData getResult
  getSize getStaticAttribute getStatus getStatusMessage getTestResultObject hasDependencies
  hasExpectationOnOutput hasFailed hasOutput hasSize isInIsolation isLarge isMedium isSmall
  markAsRisky objectHasAttribute prophesize readAttribute runTest setBackupStaticAttributes
  setBeStrictAboutChangesToGlobalState setName setOutputCallback
  setRegisterMockObjectsFromTestArgumentsRecursively setTestResultObject setUseErrorHandler
  containsOnlyArray containsOnlyBool containsOnlyCallable containsOnlyClosedResource
  containsOnlyFloat containsOnlyInt containsOnlyIterable containsOnlyNull containsOnlyNumeric
  containsOnlyObject containsOnlyResource containsOnlyScalar containsOnlyString
  createConfiguredStub createMockForIntersectionOfInterfaces
  createStubForIntersectionOfInterfaces dataSetAsString dataSetAsStringWithData dependencyInput
  equalToCanonicalizing equalToIgnoringCase equalToWithDelta expectUserDeprecationMessage
  expectUserDeprecationMessageMatches expectsOutput groups hasDependencyInput hasUnexpectedOutput
  isArray isBool isCallable isClosedResource isFloat isInt isIterable isList isNumeric isObject
  isResource isScalar isString name nameWithDataSet numberOfAssertionsPerformed objectEquals
  output providedData provides registerFailureType requires result setBackupGlobalsExcludeList
  setBackupStaticProperties setBackupStaticPropertiesExcludeList setData size sortId status
  stringEqualsStringIgnoringLineEndings transformException valueObjectForEvents wasPrepared
`.trim().split(/\s+/)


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

  test('no test class declares a method that `TestCase` has at one end of the span', () => {
    const names = new Set(TESTCASE_ONE_END)
    const found: string[] = []
    for (const file of files) {
      const text = readFileSync(file, 'utf8')
      if (!/\bextends\s+[\w\\]*TestCase\b/.test(text)) {
        continue
      }
      text.split('\n').forEach((line, i) => {
        const m = /\bfunction\s+&?(\w+)\s*\(/.exec(line)
        if (null != m && names.has(m[1])) {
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
