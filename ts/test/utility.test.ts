
import { test, describe, before, after } from 'node:test'
import { deepStrictEqual, strictEqual, throws, ok } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import {
  resolvePath,
  loadOptional,
  requirePath,
  isAuthActive,
  resolveAuthPrefix,
  resolveAuthExchange,
  configDefinition,
} from '../dist/utility.js'


describe('utility', () => {

  describe('isAuthActive', () => {

    test('defaults to active when nothing declared', () => {
      strictEqual(isAuthActive({}), true)
    })

    test('info.auth === false opts out', () => {
      strictEqual(isAuthActive({ main: { kit: { info: { auth: false } } } }), false)
    })

    test('config.auth.active === false opts out', () => {
      strictEqual(
        isAuthActive({ main: { kit: { config: { auth: { active: false } } } } }),
        false,
      )
    })

    test('config.auth.active === true stays active', () => {
      strictEqual(
        isAuthActive({ main: { kit: { config: { auth: { active: true } } } } }),
        true,
      )
    })

    // A spec that declares no securitySchemes (GitHub's official OpenAPI)
    // yields info.auth: false; the project's explicit config wins over it.
    test('config.auth.active === true overrides info.auth === false', () => {
      strictEqual(
        isAuthActive({ main: { kit: {
          info: { auth: false },
          config: { auth: { active: true, prefix: 'Bearer' } },
        } } }),
        true,
      )
    })

    test('config.auth without an explicit active leaves info.auth in charge', () => {
      strictEqual(
        isAuthActive({ main: { kit: {
          info: { auth: false },
          config: { auth: { prefix: 'Bearer' } },
        } } }),
        false,
      )
    })

    test('info present but auth not disabled stays active', () => {
      strictEqual(isAuthActive({ main: { kit: { info: { auth: true } } } }), true)
    })
  })


  describe('resolveAuthExchange', () => {

    test('null when the spec describes no exchange', () => {
      strictEqual(resolveAuthExchange({}), null)
      strictEqual(
        resolveAuthExchange({ main: { kit: { info: { security: {} } } } }), null)
    })

    test('returns the recorded exchange facts', () => {
      deepStrictEqual(
        resolveAuthExchange({
          main: {
            kit: {
              info: {
                security: {
                  prefix: 'Bearer',
                  exchange: {
                    path: 'auth/token', method: 'POST',
                    request: 'refresh_token', response: 'access_token',
                  },
                },
              },
            },
          },
        }),
        {
          path: 'auth/token', method: 'POST',
          request: 'refresh_token', response: 'access_token',
        },
      )
    })

    test('leaves out an activation the spec records', () => {
      deepStrictEqual(
        resolveAuthExchange({ main: { kit: { info: { security: {
          exchange: { active: true, grant: 'client_credentials', url: 'https://a.example/t' },
        } } } } }),
        { grant: 'client_credentials', url: 'https://a.example/t' },
      )
    })
  })


  // The overlay itself: a feature that declares the fact gets it merged over
  // its own declared defaults; one that does not is untouched.
  describe('configDefinition spec-fact overlay', () => {

    const modelWith = (featureExtra: any) => ({
      const: { Name: 'Demo' },
      name: 'demo',
      main: {
        kit: {
          entity: {},
          config: { headers: {} },
          info: {
            servers: [{ url: 'http://x/api' }],
            security: {
              exchange: {
                path: 'auth/token', method: 'POST',
                request: 'refresh_token', response: 'access_token',
              },
            },
          },
          feature: {
            secrets: {
              name: 'secrets',
              active: true,
              config: {
                options: {
                  active: false,
                  exchange: {
                    active: false,
                    path: 'oauth/token',
                    method: 'POST',
                    request: 'refresh_token',
                    response: 'access_token',
                  },
                },
              },
              ...featureExtra,
            },
          },
        },
      },
    })

    test('spec facts overlay the declared defaults', () => {
      const { def } = configDefinition(modelWith({ spec: { authexchange: 'exchange' } }))
      const ex = def.feature.secrets.options.exchange
      strictEqual(ex.path, 'auth/token')
      strictEqual(ex.method, 'POST')
      strictEqual(ex.request, 'refresh_token')
      strictEqual(ex.response, 'access_token')
    })

    test('an exchange the spec only implies leaves activation the project\'s call', () => {
      const { def } = configDefinition(modelWith({ spec: { authexchange: 'exchange' } }))
      strictEqual(def.feature.secrets.options.exchange.active, false)
    })

    test('a declared client-credentials flow overlays its url, grant and scope, never activation', () => {
      const model: any = modelWith({ spec: { authexchange: 'exchange' } })
      model.main.kit.info.security.exchange = {
        active: true, grant: 'client_credentials', method: 'POST', response: 'access_token',
        scope: 'read write', url: 'https://auth.example.com/oauth/token',
      }
      const ex = configDefinition(model).def.feature.secrets.options.exchange
      strictEqual(ex.url, 'https://auth.example.com/oauth/token')
      strictEqual(ex.grant, 'client_credentials')
      strictEqual(ex.scope, 'read write')
      strictEqual(ex.active, false)
      strictEqual(ex.path, 'oauth/token')
    })

    test('a project that switches the exchange on keeps it on under the spec\'s facts', () => {
      const model: any = modelWith({ spec: { authexchange: 'exchange' } })
      model.main.kit.feature.secrets.config.options.exchange.active = true
      model.main.kit.info.security.exchange = { active: false, grant: 'client_credentials' }
      const ex = configDefinition(model).def.feature.secrets.options.exchange
      strictEqual(ex.active, true)
      strictEqual(ex.grant, 'client_credentials')
    })

    test('a feature that does not declare the fact is untouched', () => {
      const { def } = configDefinition(modelWith({}))
      strictEqual(def.feature.secrets.options.exchange.path, 'oauth/token')
    })

    test('no exchange in the model leaves the defaults alone', () => {
      const model: any = modelWith({ spec: { authexchange: 'exchange' } })
      delete model.main.kit.info.security
      const { def } = configDefinition(model)
      strictEqual(def.feature.secrets.options.exchange.path, 'oauth/token')
    })
  })


  // PrepareAuth reads `basic` only with the key in the header, so only there
  // does the generated Config carry it.
  describe('configDefinition basic auth', () => {

    const modelIn = (where: string) => ({
      const: { Name: 'Demo' }, name: 'demo',
      main: { kit: {
        entity: {}, feature: {}, info: { servers: [{ url: 'http://x/api' }] },
        config: { headers: {}, auth: { active: true, prefix: 'Basic', basic: true, in: where, name: 'Authorization' } },
      } },
    })

    test('Basic in the header carries the flag', () => {
      deepStrictEqual(configDefinition(modelIn('header')).def.options.auth, { prefix: 'Basic', basic: true })
    })

    for (const where of ['query', 'cookie']) {
      test('Basic in the ' + where + ' carries no flag, and its placement', () => {
        deepStrictEqual(configDefinition(modelIn(where)).def.options.auth, { prefix: 'Basic', in: where })
      })
    }

    test('a renamed credential carries its name', () => {
      const model: any = modelIn('header')
      model.main.kit.config.auth = { active: true, prefix: '', in: 'HEADER', name: 'X-Api-Key' }
      deepStrictEqual(configDefinition(model).def.options.auth, { prefix: '', name: 'X-Api-Key' })
    })
  })


  // A record addressed by its slug, never an id, still fills the route of an
  // entity a list returned: the point names the field its `id` is read from.
  describe('configDefinition identity alias', () => {

    const point = (o: string, params: any[] = []) => ({
      m: 'GET', o, k: 'http', g: { params }, s: o.split('/').filter((s) => s)
        .map((s) => s.startsWith('{') ? { var: 'id' } : { lit: s }),
    })
    const modelWith = (id: any, fields: string[]) => ({
      const: { Name: 'Demo' }, name: 'demo',
      main: { kit: {
        config: { headers: {} }, info: { servers: [{ url: 'http://x/api' }] }, feature: {},
        entity: { device: {
          name: 'device', id,
          fields: Object.fromEntries(fields.map((n) => [n, { n, t: '`$STRING`' }])),
          op: {
            list: { name: 'list', points: [point('/devices')] },
            load: { name: 'load', points: [point('/devices/{slug}',
              [{ k: 'param', n: 'id', or: 'slug', r: true, t: '`$STRING`' }])] },
          },
        } },
      } },
    })

    test('every point of an entity keyed by another field names it', () => {
      const { def } = configDefinition(modelWith({ name: 'id', field: 'slug' }, ['name', 'slug']))
      const ops = def.entity.device.op
      deepStrictEqual(ops.load.points[0].alias, { id: 'slug' })
      deepStrictEqual(ops.list.points[0].alias, { id: 'slug' })
    })

    test('an entity keyed by its id names no alias', () => {
      const { def } = configDefinition(modelWith({ name: 'id', field: 'id' }, ['id', 'slug']))
      strictEqual(def.entity.device.op.load.points[0].alias, undefined)
    })

    test('a field the record lacks names no alias', () => {
      const { def } = configDefinition(modelWith({ name: 'id', field: 'slug' }, ['id', 'name']))
      strictEqual(def.entity.device.op.load.points[0].alias, undefined)
    })
  })


  describe('resolveAuthPrefix', () => {

    test('defaults to Bearer when nothing declared', () => {
      strictEqual(resolveAuthPrefix({}), 'Bearer')
    })

    test('spec-derived info.security.prefix wins over the default', () => {
      strictEqual(
        resolveAuthPrefix({ main: { kit: { info: { security: { prefix: 'OAuth' } } } } }),
        'OAuth',
      )
    })

    test('config.auth.prefix overrides the spec-derived value', () => {
      strictEqual(
        resolveAuthPrefix({
          main: {
            kit: {
              config: { auth: { prefix: 'Token' } },
              info: { security: { prefix: 'OAuth' } },
            },
          },
        }),
        'Token',
      )
    })

    test('empty string is a valid resolved prefix (raw credential)', () => {
      strictEqual(
        resolveAuthPrefix({ main: { kit: { info: { security: { prefix: '' } } } } }),
        '',
      )
    })

    test('security present without prefix falls back to Bearer', () => {
      strictEqual(
        resolveAuthPrefix({ main: { kit: { info: { security: { type: 'apiKey' } } } } }),
        'Bearer',
      )
    })
  })


  describe('resolvePath', () => {

    test('joins under <folder>/.sdk/dist', () => {
      strictEqual(
        resolvePath({ folder: '/x' }, 'a/b'),
        Path.join('/x', '.sdk', 'dist', 'a/b'),
      )
    })
  })


  describe('requirePath', () => {
    let dir: string
    let distdir: string

    before(() => {
      dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-req-'))
      distdir = Path.join(dir, '.sdk', 'dist')
      Fs.mkdirSync(distdir, { recursive: true })
      Fs.writeFileSync(Path.join(distdir, 'good.js'), 'module.exports = { hello: "world" }')
      Fs.writeFileSync(Path.join(distdir, 'boom.js'), 'throw new Error("load failure")')
    })

    after(() => {
      Fs.rmSync(dir, { recursive: true, force: true })
    })

    function makeCtx() {
      const warns: any[] = []
      return { ctx$: { folder: dir, log: { warn: (o: any) => warns.push(o) } }, warns }
    }

    test('loads an existing module', () => {
      const { ctx$ } = makeCtx()
      deepStrictEqual(requirePath(ctx$, 'good'), { hello: 'world' })
    })

    test('missing module + ignore returns undefined and warns', () => {
      const { ctx$, warns } = makeCtx()
      strictEqual(requirePath(ctx$, 'nope', { ignore: true }), undefined)
      strictEqual(warns.length, 1)
      strictEqual(warns[0].point, 'require-missing')
      strictEqual(warns[0].note, 'nope: not found at ' + resolvePath(ctx$, 'nope') +
        ', so generation continued without it')
    })

    test('loadOptional leaves reporting a missing module to its caller', () => {
      const { ctx$, warns } = makeCtx()
      strictEqual(loadOptional(ctx$, 'nope'), undefined)
      deepStrictEqual(loadOptional(ctx$, 'good'), { hello: 'world' })
      throws(() => loadOptional(ctx$, 'boom'), /load failure/)
      strictEqual(warns.length, 0)
    })

    test('missing module without ignore throws', () => {
      const { ctx$ } = makeCtx()
      throws(() => requirePath(ctx$, 'nope'))
    })

    test('a module that throws while loading propagates even with ignore', () => {
      // The core of the fix: `ignore` must NOT swallow load-time errors,
      // only genuine "module not found" resolution failures.
      const { ctx$, warns } = makeCtx()
      throws(() => requirePath(ctx$, 'boom', { ignore: true }), /load failure/)
      strictEqual(warns.length, 0)
      ok(true)
    })
  })

})
