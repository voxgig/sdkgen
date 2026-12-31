// ownIdField is a TEMPLATE: it ships to users verbatim, outside sdkgen's own
// tsconfig, so nothing here compiled or ran it before. This suite transpiles
// the real shipped file and drives it directly.

import { test, describe } from 'node:test'
import { strictEqual, deepStrictEqual } from 'node:assert'

import { readFileSync } from 'node:fs'
import Path from 'node:path'

import { transform } from 'sucrase'

import { optionUtility } from './featureharness'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')


function loadTemplate(rel: string, shims: Record<string, any> = {}): any {
  const file = Path.join(TM, rel)
  const js = transform(readFileSync(file, 'utf8'), {
    transforms: ['typescript', 'imports'],
    filePath: file,
  }).code

  const req = (p: string) => {
    for (const key of Object.keys(shims)) {
      if (p === key || p.endsWith(key)) {
        return shims[key]
      }
    }
    return require(p)
  }

  const mod: any = { exports: {} }
  const fn = new Function('exports', 'require', 'module', '__dirname', '__filename', js)
  fn(mod.exports, req, mod, Path.dirname(file), file)
  return mod.exports
}


const paramUtility = loadTemplate('ts/src/utility/ParamUtility.ts',
  { '../types': {}, './OptionUtility': optionUtility('ts'), './PlainUtility': { plain: (val: any) => val } })

const { ownIdField, ownIdFields } = loadTemplate('ts/src/feature/test/TestFeature.ts', {
  '../../types': {},
  '../../ProjectNameSDK': {},
  '../base/BaseFeature': { BaseFeature: class { } },
  '../../utility/MediaUtility': {},
  '../../utility/TransferUtility': {},
  '../../utility/ParamUtility': paramUtility,
  '../../utility/PlainUtility': {},
})


// A getpath stand-in that reads the same nested-object shape the real
// struct utility does: config.entity.<name>.op.<opname>.points.
function getpath(config: any, path: string[]): any {
  return path.reduce((o, k) => (null == o ? o : o[k]), config)
}


describe('ownIdField', () => {

  test('a 3-param route picks the terminal path param, not the alphabetically last one', () => {
    const config = {
      entity: {
        record: {
          op: {
            load: {
              points: [{
                parts: ['{base_id}', '{table_id}', '{record_id}'],
              }],
            },
          },
        },
      },
    }

    strictEqual(ownIdField(config, getpath, 'record'), 'record_id')
  })


  // The common case: a single path param, already named plainly.
  test('a single-param route picks that param', () => {
    const config = {
      entity: {
        board: {
          op: {
            load: {
              points: [{ parts: ['boards', '{id}'] }],
            },
          },
        },
      },
    }

    strictEqual(ownIdField(config, getpath, 'board'), 'id')
  })


  test('a part that goes on after its parameter names the record by that parameter', () => {
    const own = (parts: string[]) => ownIdField(
      { entity: { track: { op: { load: { points: [{ parts }] } } } } }, getpath, 'track')

    strictEqual(own(['track', '{id}.json']), 'id')
    strictEqual(own(['album', '{album_id}', 'track', '{code}.json']), 'code')
    strictEqual(own(['page', '{name}{extension}']), 'name')
    strictEqual(own(['blob', '{digest}#mode=chunk']), 'digest')
    strictEqual(own(['{code}.json', 'cover']), 'code')
  })


  // GET /result?trace_id= addresses one record by its query parameter.
  test('a route with no path param picks its single required query param', () => {
    const config = {
      entity: {
        result: {
          op: { load: { points: [{ parts: ['result'],
            args: { query: [{ name: 'trace_id', reqd: true }] } }] } },
        },
      },
    }

    strictEqual(ownIdField(config, getpath, 'result'), 'trace_id')
  })


  // The config drops `reqd: false`: an optional query param has no `reqd`.
  test('a route with no path param and only an optional query param falls back to id', () => {
    const config = {
      entity: {
        active: {
          op: { load: { points: [{ parts: ['active'],
            args: { query: [{ name: 'permanent' }] } }] } },
        },
      },
    }

    strictEqual(ownIdField(config, getpath, 'active'), 'id')
  })


  // A record keyed by `_id` whose route parameter is renamed `id`.
  test('a declared identity field wins over the route parameter', () => {
    const config = {
      entity: {
        box: {
          id: { field: '_id', name: 'id' },
          op: { load: { points: [{ parts: ['boxes', '{id}'] }] } },
        },
      },
    }

    strictEqual(ownIdField(config, getpath, 'box'), '_id')
    deepStrictEqual(ownIdFields(config, getpath, 'box'), ['_id'])
  })


  // `id` is what every record carries already, so it says nothing more.
  test('a declared identity of id leaves the route parameter in charge', () => {
    const config = {
      entity: {
        record: {
          id: { field: 'id', name: 'id' },
          op: { load: { points: [{ parts: ['{base_id}', '{record_id}'] }] } },
        },
      },
    }

    strictEqual(ownIdField(config, getpath, 'record'), 'record_id')
  })


  // A route that is not renamed still finds the record by its parameter.
  test('both the declared field and an unrenamed route parameter key the record', () => {
    const config = {
      entity: {
        box: {
          id: { field: '_id', name: 'id' },
          op: { load: { points: [{ parts: ['boxes', '{boxId}'] }] } },
        },
      },
    }

    deepStrictEqual(ownIdFields(config, getpath, 'box'), ['_id', 'boxId'])
  })


  // No load points at all (list-only entity, or a fresh model) — fall back
  // to the conventional 'id' rather than throwing.
  test('an entity with no points falls back to id', () => {
    const config = { entity: { history: { op: {} } } }
    strictEqual(ownIdField(config, getpath, 'history'), 'id')
  })

})
