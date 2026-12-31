import { test, describe } from 'node:test'
import { deepStrictEqual, strictEqual, ok } from 'node:assert'

import {
  pointSegments,
  pointParts,
  pointTerminalParam,
  pointPathKey,
  configDefinition,
} from '../dist/sdkgen'

import { pathNames, pointLeadParams, pointPlaceholders } from '../dist/helpers/pointPath'


describe('pointPath', () => {

  const point = {
    s: [{ lit: 'element' }, { var: 'id' }, { lit: 'ionize' }]
  }


  test('pointParts: the braced form the runtimes still read', () => {
    deepStrictEqual(pointParts(point), ['element', '{id}', 'ionize'])
  })


  // GraphQL points address the single endpoint and carry no path. A missing
  // or malformed vector is empty, never a crash — this helper runs inside
  // every component that touches a route.
  test('pointParts: no path is empty, not a fault', () => {
    deepStrictEqual(pointParts({ s: [] }), [])
    deepStrictEqual(pointParts({}), [])
    deepStrictEqual(pointParts(null), [])
    deepStrictEqual(pointParts({ s: 'nonsense' }), [])
    deepStrictEqual(pointSegments(undefined), [])
  })


  test('pointSegments: a stale `parts` model is refused, not read as pathless', () => {
    const stale = { o: '/element/{element_id}', parts: ['element', '{id}'] }

    let msg = ''
    try {
      pointSegments(stale)
    }
    catch (e: any) {
      msg = String(e.message)
    }

    ok(msg.includes('/element/{element_id}'), 'names the offending path: ' + msg)
    ok(msg.includes('segments'), 'names what is missing: ' + msg)
    ok(msg.includes('npm run generate'), 'says how to fix it: ' + msg)

    deepStrictEqual(pointSegments({ o: '', s: [] }), [])
    deepStrictEqual(pointSegments({}), [])
  })


  // A literal that CONTAINS braces is a literal. apidef leaves a compound
  // element like `{a}.{b}` literal because it names no single parameter, and
  // reconstruction must not promote it back into one.
  test('pointParts: a literal containing braces stays literal', () => {
    deepStrictEqual(
      pointParts({ s: [{ lit: 'x' }, { lit: '{a}.{b}' }] }),
      ['x', '{a}.{b}'])
  })


  test('pointTerminalParam: does the route end in a parameter?', () => {
    strictEqual(pointTerminalParam({ s: [{ lit: 'a' }, { var: 'id' }] }), true)
    strictEqual(pointTerminalParam({ s: [{ var: 'id' }, { lit: 'a' }] }), false)
    strictEqual(pointTerminalParam({ s: [] }), false)
    strictEqual(pointTerminalParam(null), false)
  })


  test('pointTerminalParam: agrees with the runtime rule, brace-for-brace', () => {
    const runtime = (point: any) => {
      const parts = pointParts(point)
      const last = 0 < parts.length ? parts[parts.length - 1] : ''
      return 'string' === typeof last && 0 === last.indexOf('{')
    }

    const points = [
      { s: [{ lit: 'a' }, { var: 'id' }] },
      { s: [{ var: 'id' }, { lit: 'a' }] },
      { s: [{ lit: 'reports' }, { lit: '{id}.json' }] },
      { s: [{ lit: 'v{version}' }] },
      { s: [] },
    ]

    for (const pt of points) {
      strictEqual(pointTerminalParam(pt), runtime(pt),
        'diverged from the runtime on ' + JSON.stringify(pt.s))
    }

    strictEqual(
      pointTerminalParam({ s: [{ lit: 'reports' }, { lit: '{id}.json' }] }), true)
  })


  test('pathNames: each name of a path, wherever in a part it stands', () => {
    deepStrictEqual(pathNames('/album/{album_id}/{disc}-{track}.{format}?as={as}'),
      ['album_id', 'disc', 'track', 'format', 'as'])
    deepStrictEqual(pathNames('/album/{}/{a/b}/plain'), [])
    deepStrictEqual(pathNames(undefined), [])
  })


  test('pointPlaceholders: a name inside a literal segment is one that a call fills', () => {
    deepStrictEqual(
      pointPlaceholders({ s: [{ lit: 'tile' }, { var: 'z' }, { lit: '{x}x{y}.png' }] }),
      ['z', 'x', 'y'])
  })


  // A record route names its record by the last of these: `{id}.{format}` by
  // `id`, and `v{version}` by no parameter at all.
  test('pointLeadParams: the parameter that each part starts with', () => {
    deepStrictEqual(
      pointLeadParams({ s: [{ lit: 'v{version}' }, { var: 'box' }, { lit: 'take' }, { lit: '{id}.{format}' }] }),
      ['box', 'id'])
    deepStrictEqual(pointLeadParams({ s: [{ lit: 'tile-{id}.png' }] }), [])
    deepStrictEqual(pointLeadParams(null), [])
  })


  // The route-identity test the braced form could not make safely: a LITERAL
  // spelled `{id}` is not the same route as a PARAMETER named `id`, but
  // joining the reconstructed strings makes them identical.
  test('pointPathKey: a literal never collides with a parameter', () => {
    const asParam = { s: [{ lit: 'a' }, { var: 'id' }] }
    const asLiteral = { s: [{ lit: 'a' }, { lit: '{id}' }] }

    deepStrictEqual(pointParts(asParam), pointParts(asLiteral))
    strictEqual(pointPathKey(asParam) === pointPathKey(asLiteral), false)
  })


  // configDefinition is the ONLY place a point reaches generated output, so
  // it is the only place `parts` has to be reconstructed. If this stops
  // happening the SDKs generate empty paths.
  test('configDefinition: the embedded config carries parts', () => {
    const model = {
      const: { Name: 'Element' },
      main: {
        kit: {
          entity: {
            element: {
              name: 'element',
              fields: {},
              op: {
                load: {
                  name: 'load',
                  points: [{ m: 'GET', o: '/element/{element_id}', s: point.s, co: { version: 2, id: 'loadElement', source: 'openapi' } }]
                }
              }
            }
          },
          config: { headers: {} },
          info: { servers: [{ url: 'http://x' }] },
        }
      }
    }

    const { def } = configDefinition(model as any)
    const emitted = def.entity.element.op.load.points[0]

    deepStrictEqual(emitted.parts, ['element', '{id}', 'ionize'])
    deepStrictEqual(emitted.segments, point.s)
    strictEqual(emitted.contract, undefined, 'test contracts must not inflate runtime configuration')
    strictEqual(model.main.kit.entity.element.op.load.points[0].co.id,
      'loadElement', 'source operation identity stays in the model')
  })

})
