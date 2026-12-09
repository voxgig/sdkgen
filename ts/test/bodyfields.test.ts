import { test, describe } from 'node:test'
import { deepStrictEqual, strictEqual, ok } from 'node:assert'

import { readFileSync } from 'node:fs'
import Path from 'node:path'

import { transform } from 'sucrase'

import * as struct from '@voxgig/struct'

import { configDefinition } from '../dist/sdkgen'

import { jsSchema, schema } from './featureharness'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')


function loadTs(rel: string): any {
  const file = Path.join(TM, rel)
  const js = transform(readFileSync(file, 'utf8'), {
    transforms: ['typescript', 'imports'],
    filePath: file,
  }).code

  const req = (p: string) => '../types' === p ? {} : p.endsWith('/Schema') ? schema() : p.startsWith('.') ?
    loadTs(Path.relative(TM, Path.resolve(Path.dirname(file), p)) + '.ts') : require(p)

  const mod: any = { exports: {} }
  const fn = new Function('exports', 'require', 'module', '__dirname', '__filename', js)
  fn(mod.exports, req, mod, Path.dirname(file), file)
  return mod.exports
}


const TSMOD = loadTs('ts/src/utility/TransformRequestUtility.ts')
jsSchema()
const JSMOD = require(Path.join(TM, 'js', 'src', 'utility', 'TransformRequestUtility.js'))

const IMPL: [string, any][] = [
  ['ts', TSMOD.transformRequest],
  ['js', JSMOD.transformRequest],
]

const CANON: [string, any][] = [
  ['ts', TSMOD.canonicalRequest],
  ['js', JSMOD.canonicalRequest],
]


const arg = (k: string, n: string, or: string) => ({ k, n, or, t: '`$STRING`' })


// A body that sends its fields under the API's own names, routed to an
// account by a path parameter whose API name differs, with a header argument
// beside it: the runtime point every generated config holds.
const CARD_REQ = {
  cardSettings: '`reqdata.card_setting`',
  allowedPaymentMethods: '`reqdata.allowed_payment_method`',
  label: '`reqdata.label`',
}

function cardPoint(req: any = CARD_REQ, rb?: any): any {
  const model = {
    const: { Name: 'Card' },
    main: {
      kit: {
        config: { headers: {} },
        info: { servers: [{ url: 'https://api.test' }] },
        entity: {
          card: {
            name: 'card',
            id: { name: 'id', field: 'card_ref' },
            fields: {
              card_ref: { n: 'card_ref' }, label: { n: 'label' }, card_setting: { n: 'card_setting' },
              allowed_payment_method: { n: 'allowed_payment_method' }, created_at: { n: 'created_at', ro: true },
            },
            op: {
              update: {
                name: 'update', points: [{
                  m: 'PUT', o: '/account/{accountId}/card/{resourceId}',
                  s: [{ lit: 'account' }, { var: 'account_id' }, { lit: 'card' }, { var: 'id' }],
                  g: {
                    params: [arg('param', 'account_id', 'accountId'), arg('param', 'id', 'resourceId')],
                    header: [arg('header', 'trace', 'X-Trace')],
                    query: [arg('query', 'lang', 'lang')],
                  },
                  t: { req, res: '`body`' },
                  ...(null == rb ? {} : { rb }),
                }],
              },
            },
          },
        },
      },
    },
  }
  return configDefinition(model as any).def.entity.card.op.update.points[0]
}


const utility = { struct, makeError: (_ctx: any, err: any) => { throw err } }

function bodyOf(transformRequest: any, reqdata: any, point: any = cardPoint()): any {
  return transformRequest({ utility, spec: {}, point, reqdata })
}


const SETTINGS = { theme: 'dark', fields: { cvv: true } }
const METHODS = ['visa', 'amex']


describe('bodyfields: a body field is read under its canonical or its original name', () => {

  test('the point under test is what configDefinition writes', () => {
    const point = cardPoint()
    deepStrictEqual(point.transform.req, CARD_REQ)
    deepStrictEqual(point.args.params.map((a: any) => [a.name, a.orig]),
      [['account_id', 'accountId'], ['id', 'resourceId']])
    deepStrictEqual(point.alias, { id: 'card_ref' })
  })

  for (const [lang, transformRequest] of IMPL) {

    test(lang + ': original names are sent under the original names', () => {
      const reqdata = { label: 'L', cardSettings: SETTINGS, allowedPaymentMethods: METHODS }
      const before = JSON.stringify(reqdata)
      deepStrictEqual(bodyOf(transformRequest, reqdata),
        { label: 'L', cardSettings: SETTINGS, allowedPaymentMethods: METHODS })
      strictEqual(JSON.stringify(reqdata), before, 'reqdata was mutated')
    })

    test(lang + ': canonical names are sent under the original names', () => {
      deepStrictEqual(bodyOf(transformRequest,
        { label: 'L', card_setting: SETTINGS, allowed_payment_method: METHODS }),
        { label: 'L', cardSettings: SETTINGS, allowedPaymentMethods: METHODS })
    })

    test(lang + ': with both spellings the canonical one wins, and is sent once', () => {
      deepStrictEqual(bodyOf(transformRequest, {
        card_setting: { theme: 'canonical' }, cardSettings: { theme: 'original' },
        allowedPaymentMethods: ['mc'], allowed_payment_method: null,
      }), { cardSettings: { theme: 'canonical' }, allowedPaymentMethods: ['mc'] })
    })

    test(lang + ': a field the model does not know goes through under the name given', () => {
      deepStrictEqual(bodyOf(transformRequest, {
        label: 'L', google_pay_setting: { a: 1 }, googlePaySettings: { b: 2 }, savePaymentOption: false,
      }), { label: 'L', google_pay_setting: { a: 1 }, googlePaySettings: { b: 2 }, savePaymentOption: false })
    })

    test(lang + ': an entity field the body does not declare goes through too', () => {
      deepStrictEqual(bodyOf(transformRequest, { label: 'L', created_at: 't0' }),
        { label: 'L', created_at: 't0' })
    })

    test(lang + ': a path parameter in the data stays out of the body, in any spelling', () => {
      deepStrictEqual(bodyOf(transformRequest, {
        label: 'L', account_id: 'a1', accountId: 'a1', id: 'k1', resourceId: 'k1', card_ref: 'k1',
      }), { label: 'L' })
    })

    test(lang + ': routed arguments and SDK directives stay out of the body', () => {
      deepStrictEqual(bodyOf(transformRequest, {
        label: 'L', trace: 't1', lang: 'fr', 'X-Trace': 't2', $action: 'merge', $body: 'x', mystery: 'm',
      }), { label: 'L', mystery: 'm' })
    })

    test(lang + ': a __proto__ field is copied as a field, not as a prototype', () => {
      const reqdata = JSON.parse('{"label":"L","__proto__":{"polluted":true}}')
      const body = bodyOf(transformRequest, reqdata)
      ok(Object.prototype.hasOwnProperty.call(body, '__proto__'), 'the field was lost')
      strictEqual(Object.getPrototypeOf(body), Object.prototype)
      strictEqual(JSON.stringify(body), '{"label":"L","__proto__":{"polluted":true}}')
      strictEqual(({} as any).polluted, undefined)
    })

    test(lang + ': a function transform is left alone', () => {
      const reqform = (ctx: any) => ({ only: ctx.reqdata.cardSettings })
      deepStrictEqual(bodyOf(transformRequest, { cardSettings: 1, extra: 2 }, cardPoint(reqform)),
        { only: 1 })
    })

    test(lang + ': a transform that is not a flat field map is left alone', () => {
      const wrapped = cardPoint({ card: '`reqdata`' })
      deepStrictEqual(bodyOf(transformRequest, { label: 'L', extra: 1 }, wrapped),
        { card: { label: 'L', extra: 1 } })
      const nested = cardPoint({ card: { label: '`reqdata.label`' }, kind: 'fixed' })
      deepStrictEqual(bodyOf(transformRequest, { label: 'L', extra: 1 }, nested),
        { card: { label: 'L' }, kind: 'fixed' })
      const one = cardPoint('`reqdata.label`')
      deepStrictEqual(bodyOf(transformRequest, { label: ['a'], extra: 1 }, one), ['a'])
      const whole = cardPoint('`reqdata`')
      deepStrictEqual(bodyOf(transformRequest, { label: 'L', accountId: 'a1' }, whole),
        { label: 'L', accountId: 'a1' })
    })

    test(lang + ': a form or multipart body reads either name and passes nothing through', () => {
      for (const kind of ['form', 'multipart']) {
        const point = cardPoint(CARD_REQ, { kind, media: 'multipart/form-data' })
        deepStrictEqual(bodyOf(transformRequest, { card_setting: 's', allowedPaymentMethods: 'm', extra: 1 }, point),
          { cardSettings: 's', allowedPaymentMethods: 'm' }, kind)
      }
    })

    test(lang + ': nested fields are not renamed', () => {
      deepStrictEqual(bodyOf(transformRequest, { cardSettings: { fraud_check: true } }),
        { cardSettings: { fraud_check: true } })
    })
  }
})


// The validate feature checks a body by the same reading, so a payload is
// valid or not whichever spelling the caller chose.
describe('bodyfields: the data validate checks is read by the same rule', () => {

  for (const [lang, canonicalRequest] of CANON) {

    test(lang + ': an original name is read as the canonical one, on a copy', () => {
      const data = { label: 'L', cardSettings: SETTINGS, extra: 1 }
      const before = JSON.stringify(data)
      deepStrictEqual(canonicalRequest(cardPoint(), data),
        { label: 'L', card_setting: SETTINGS, extra: 1 })
      strictEqual(JSON.stringify(data), before, 'the data was mutated')
    })

    test(lang + ': with both spellings the canonical one is kept', () => {
      deepStrictEqual(canonicalRequest(cardPoint(),
        { card_setting: 'canonical', cardSettings: 'original', allowedPaymentMethods: null }),
        { card_setting: 'canonical' })
    })

    test(lang + ': a transform of another shape leaves the data as given', () => {
      const data = { cardSettings: 1 }
      for (const req of [() => ({}), { card: '`reqdata`' }, '`reqdata`']) {
        strictEqual(canonicalRequest(cardPoint(req), data), data)
      }
      strictEqual(canonicalRequest(undefined, data), data)
    })
  }
})
