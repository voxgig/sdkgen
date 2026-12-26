
import { test, describe } from 'node:test'
import { deepStrictEqual } from 'node:assert'

import { memfs } from 'memfs'
import { Jostraca, Project, Copy } from 'jostraca'

import { copiedFiles } from '../dist/sdkgen'
import { copyOpts } from '../dist/helpers/junk.js'


const FROM = '/pkg/tm/x'

const TREE: Record<string, string> = {
  '.hidden': 'kept\n',
  'Makefile': 'all:\n',
  'a.lua': 'return 1\n',
  'a.lua~': 'backup\n',
  'old.lua-jostraca-off': 'off\n',
  '.DS_Store': 'finder\n',
  'core/b.lua': 'return 2\n',
  'core/gone.lua': 'return 3\n',
  'core/__pycache__/b.pyc': 'compiled\n',
  'plugin/on/c.lua': 'return 4\n',
  'plugin/off/c.lua': 'return 5\n',
  'spec/one.lua': 'return 6\n',
  'spec/two.lua': 'return 7\n',
  'whole/d.lua': 'return 8\n',
}

const EXCLUDE = ['core/gone.lua', 'whole', /(^|\/)plugin\/off\//, /^spec\//g]


describe('copied files', () => {

  test('the list is what a Copy with the same excludes writes', async () => {
    const { fs, vol } = memfs(Object.fromEntries(
      Object.entries(TREE).map(([path, text]) => [FROM + '/' + path, text])))

    for (const exclude of [undefined, EXCLUDE]) {
      const res: any = await Jostraca().generate(
        { fs: () => fs, folder: '/out', model: {}, cmp: copyOpts() } as any,
        () => Project({ folder: 'p' }, () => Copy({ from: FROM, exclude })))
      deepStrictEqual(res.ok ?? true, true)

      const written = Object.keys(vol.toJSON())
        .filter((path) => path.startsWith('/out/p/') && !path.includes('/.jostraca/'))
        .map((path) => path.slice('/out/p/'.length)).sort()

      deepStrictEqual(copiedFiles({ fs: () => fs }, FROM, exclude).sort(), written)
      deepStrictEqual(written, null == exclude ?
        ['.hidden', 'Makefile', 'a.lua', 'core/b.lua', 'core/gone.lua', 'plugin/off/c.lua',
          'plugin/on/c.lua', 'spec/one.lua', 'spec/two.lua', 'whole/d.lua'] :
        ['.hidden', 'Makefile', 'a.lua', 'core/b.lua', 'plugin/on/c.lua'])
      fs.rmSync('/out', { recursive: true })
    }
  })
})
