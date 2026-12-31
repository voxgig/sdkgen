import { test, describe } from 'node:test'
import { deepStrictEqual } from 'node:assert'

import { configDefinition } from '../dist/sdkgen'


// A list whose query arguments are declared as given, beside a header that
// declares a style of its own.
function listQuery(query: any[]): any[] {
  const model = {
    const: { Name: 'Styled' },
    main: {
      kit: {
        config: { headers: {} },
        info: { servers: [{ url: 'https://api.test' }] },
        entity: {
          thing: {
            name: 'thing',
            fields: { id: { n: 'id' } },
            op: {
              list: {
                name: 'list', points: [{
                  m: 'GET', o: '/things', s: [{ lit: 'things' }],
                  g: {
                    query,
                    header: [{ k: 'header', n: 'trace', or: 'X-Trace', t: '`$STRING`',
                      style: 'simple', explode: false }],
                  },
                  t: { req: '`reqdata`', res: '`body`' },
                }],
              },
            },
          },
        },
      },
    },
  }
  const point = configDefinition(model as any).def.entity.thing.op.list.points[0]
  deepStrictEqual(point.args.header.map((arg: any) => [arg.style, arg.explode]),
    [[undefined, undefined]], 'a header argument carries no style or explode')
  return point.args.query.map((arg: any) => [arg.name, arg.style, arg.explode])
}


const arg = (n: string, sent: any = {}) => ({ k: 'query', n, or: n, t: '`$ARRAY`', ...sent })


describe('the config carries how a query argument sends a list or a map', () => {

  test('form and exploded, OpenAPI\'s default, is left out', () => {
    deepStrictEqual(listQuery([
      arg('plain'),
      arg('tags', { style: 'form', explode: true }),
    ]), [
      ['plain', undefined, undefined],
      ['tags', undefined, undefined],
    ])
  })

  test('a style other than form is kept, and explode where it differs from that style\'s default', () => {
    deepStrictEqual(listQuery([
      arg('filter', { style: 'deepObject', explode: true }),
      arg('ids', { style: 'form', explode: false }),
      arg('pipes', { style: 'pipeDelimited', explode: false }),
      arg('words', { style: 'spaceDelimited', explode: false }),
    ]), [
      ['filter', 'deepObject', true],
      ['ids', undefined, false],
      ['pipes', 'pipeDelimited', undefined],
      ['words', 'spaceDelimited', undefined],
    ])
  })
})


test('the config carries the style of a body\'s field', () => {
  const fields = [{ name: 'items', style: 'deepObject', required: true }, { name: 'note' }]
  const model = {
    const: { Name: 'Styled' },
    main: { kit: { config: { headers: {} }, info: { servers: [{ url: 'https://api.test' }] }, entity: { thing: {
      name: 'thing', fields: { id: { n: 'id' } }, op: { create: { name: 'create', points: ['form', 'multipart'].map((kind) => ({
        m: 'POST', o: '/things', s: [{ lit: 'things' }], g: {}, rb: { kind, fields }, t: { req: '`reqdata`', res: '`body`' },
      })) } },
    } } } },
  }
  const points = configDefinition(model as any).def.entity.thing.op.create.points
  deepStrictEqual(points.map((point: any) => [point.body.kind, point.body.fields]),
    ['form', 'multipart'].map((kind) => [kind, [{ name: 'items', style: 'deepObject' }, { name: 'note' }]]))
})
