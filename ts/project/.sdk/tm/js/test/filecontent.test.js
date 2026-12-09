const { test, describe } = require('node:test')
const assert = require('node:assert')

const { fileContent } = require('./utility')


// The content rule a file flow's steps share with apidef, which pins the same
// rows in its own content fixture: bytes as hex, text as a JSON string.
const ROWS = [
  ['bytes', 8, 0, '000007070e0e1515'],
  ['bytes', 6, 250, 'fafa01010808'],
  ['bytes', 1, 9, '09'],
  ['bytes', 0, 3, ''],
  ['text', 6, 0, '"  \'\'.."'],
  ['text', 4, 94, '"~~%%"'],
  ['text', 3, 95, '"\\n\\n&"'],
]


describe('fileContent', () => {
  for (const [content, size, seed, expected] of ROWS) {
    test(content + ' ' + size + ' ' + seed, () => {
      const got = fileContent(content, size, seed)
      assert.strictEqual('bytes' === content ? Buffer.from(got).toString('hex') :
        JSON.stringify(got), expected)
    })
  }

  test('a full write holds each pair the rule promises', () => {
    const bytes = Buffer.from(fileContent('bytes', 512, 1))
    for (const pair of ['0000', 'ffff', '0d0d', '0a0a', '2222', '2d2d']) {
      assert(bytes.toString('hex').match(/../g).join(' ').includes(pair.slice(0, 2) + ' ' + pair.slice(2)), pair)
    }
    const text = fileContent('text', 192, 1)
    for (const pair of ['\n\n', '""', '--']) {
      assert(text.includes(pair), JSON.stringify(pair))
    }
  })
})
