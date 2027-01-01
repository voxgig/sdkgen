
import { test, describe } from 'node:test'
import { strictEqual, deepStrictEqual, ok } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import {
  opRequestShape, opTypeName, OP_SUFFIX, entityClassName, pickExampleEntity,
  opReachable, opReadsRecord, opNeedsAction, opNeedsHandle, entityOps, introOps, guardFlowSteps, ungeneratedOps, warnUngeneratedOps,
  entityIdField, pointPlaceholders, requiredItems, matchArg, requestExampleItems, dataArg,
  entitySlots, modelCodecs, codecExcludes, codecSuite, fileContentDigest, activeArgs, opParams, routeDirectPath,
  opTypeShape, opTypeParams, entityOpSpec, canonToSpec, invalidRequest, listMatchArg, matchExampleItems,
  entityMatchItems, applyFacts, seededList, fileCallItems, slotArgsItems, slotMatchItems, sessionMatchItems, slotMedia,
  fileExampleText, entityPath, routeParams, routeCall, cleanSkips, mockExample,
} from '../dist/sdkgen.js'
import { fillFileSteps, leftWrites, warnLeftWrites } from '../dist/helpers/flowGuard.js'
import {
  SESSION_DIALECT, actionUses, carriedUses, entitySession, exampleReach, handlePoints, linkFact, linkedSlotOptions,
  ownRoute, slotCall, slotPoints, warnSessionsOff
} from '../dist/helpers/opShape.js'
import { targetOrigins, resolvesBundled, resolveSource, BUNDLED } from '../dist/action/resolve.js'

import { bundledLanguage, bundledModule, makeStampedModel } from './generateharness'

const { goConstructorName: entityConstructorName } = bundledModule('go')
const TS = bundledLanguage('ts')


// A model entity with a mix of required/optional fields, a per-op exclusion,
// and one op that declares explicit params. `each(...)` iterates object keys in
// sorted order, so assertions look items up by name rather than by position.
function makeEntity() {
  return {
    Name: 'Advice',
    name: 'advice',
    fields: {
      id:     { n: 'id', t: '`$STRING`', r: true },
      note:   { n: 'note', t: '`$STRING`', r: false },
      code:   { n: 'code', t: '`$INTEGER`' },              // req undefined -> required
      secret: { n: 'secret', t: '`$STRING`', op: { create: { active: false } } },
    },
    op: {
      load:   {},
      list:   {},
      create: {},
      update: {},
      remove: {},
      // params take precedence over the field fallback
      search: { points: [ { g: { params: {
        q:    { n: 'q', t: '`$STRING`', r: false },
        kind: { n: 'kind', t: '`$STRING`', r: true },
      } } } ] },
    },
  }
}

// name -> optional, for order-independent assertions.
function optionalByName(items: any[]): Record<string, boolean> {
  const out: Record<string, boolean> = {}
  items.forEach((it) => { out[it.name] = it.optional })
  return out
}


function requiredByName(items: any[]): Record<string, string[]> {
  return Object.fromEntries(items.filter((it: any) => null != it.requiredBy)
    .map((it: any) => [it.name, it.requiredBy]))
}


describe('opTypeName / OP_SUFFIX', () => {
  test('name scheme matches the documented convention', () => {
    strictEqual(opTypeName('Advice', 'load'), 'AdviceLoadMatch')
    strictEqual(opTypeName('Advice', 'list'), 'AdviceListMatch')
    strictEqual(opTypeName('Advice', 'remove'), 'AdviceRemoveMatch')
    strictEqual(opTypeName('Advice', 'create'), 'AdviceCreateData')
    strictEqual(opTypeName('Advice', 'update'), 'AdviceUpdateData')
    deepStrictEqual(
      { load: OP_SUFFIX.load, create: OP_SUFFIX.create },
      { load: 'Match', create: 'Data' },
    )
  })
})


describe('opRequestShape — partiality policy', () => {

  test('op-declared params take precedence and use reqd', () => {
    const { items, fromParams } = opRequestShape(makeEntity(), 'search')
    strictEqual(fromParams, true)
    const opt = optionalByName(items)
    deepStrictEqual(opt, { kind: false, q: true })
  })

  test('create: required fields required, optional optional, excludes create-inactive', () => {
    const { items, fromParams } = opRequestShape(makeEntity(), 'create')
    strictEqual(fromParams, false)
    const opt = optionalByName(items)
    // secret is op.create.active === false -> excluded
    ok(!('secret' in opt), 'create excludes the create-inactive field')
    strictEqual(opt.id, false, 'req:true -> required')
    strictEqual(opt.code, false, 'req undefined -> required')
    strictEqual(opt.note, true, 'req:false -> optional')
  })

  test('update: every participating field optional (patch), keeps non-create fields', () => {
    const { items } = opRequestShape(makeEntity(), 'update')
    const opt = optionalByName(items)
    ok('secret' in opt, 'secret participates in update (no update exclusion)')
    ok(Object.values(opt).every((v) => v === true), 'all update members optional')
  })

  test('load / remove: id required, the rest optional', () => {
    for (const opname of ['load', 'remove']) {
      const { items } = opRequestShape(makeEntity(), opname)
      const opt = optionalByName(items)
      strictEqual(opt.id, false, `${opname}: id required`)
      strictEqual(opt.note, true, `${opname}: note optional`)
      strictEqual(opt.code, true, `${opname}: code optional`)
    }
  })

  test('load / remove: a route that takes no id leaves id optional', () => {
    for (const opname of ['load', 'remove']) {
      const ent: any = makeEntity()
      ent.op[opname] = { points: [{ m: 'GET', o: '/workspace' }] }
      const opt = optionalByName(opRequestShape(ent, opname).items)
      strictEqual(opt.id, true, `${opname}: id optional`)
      strictEqual(opt.note, true, `${opname}: note optional`)
    }
  })

  test('list: every field optional (filter)', () => {
    const { items } = opRequestShape(makeEntity(), 'list')
    const opt = optionalByName(items)
    ok(Object.values(opt).every((v) => v === true), 'all list members optional')
  })

  test('missing op -> empty shape', () => {
    const { items, fromParams } = opRequestShape(makeEntity(), 'nope')
    deepStrictEqual(items, [])
    strictEqual(fromParams, false)
  })

  test('load with no id field degrades to fully-optional (never over-constrains)', () => {
    const ent = {
      Name: 'Tag', name: 'tag',
      fields: { label: { n: 'label', t: '`$STRING`', r: true } },
      op: { load: {} },
    }
    const { items } = opRequestShape(ent, 'load')
    const opt = optionalByName(items)
    strictEqual(opt.label, true, 'no id -> required-key convention does not fire')
  })
})


describe('opRequestShape — a body op takes its request, not the record', () => {

  // A response that requires server-assigned fields, and a request body that
  // declares a field the response never returns.
  function makeAsset(bf?: any) {
    return {
      Name: 'Asset', name: 'asset',
      fields: {
        created_at: { n: 'created_at', t: '`$STRING`', r: true, ro: true },
        id: { n: 'id', t: '`$STRING`', r: true, ro: true },
        inputs: { n: 'inputs', t: '`$ARRAY`', r: false },
        status: { n: 'status', t: '`$STRING`', r: true },
        title: { n: 'title', t: '`$STRING`', r: true },
      },
      op: {
        create: { points: [{ m: 'POST', ...(undefined === bf ? {} : { bf }) }] },
        update: { points: [{
          m: 'PUT', g: { params: [{ n: 'id', t: '`$STRING`', r: true }] },
          ...(undefined === bf ? {} : { bf }),
        }] },
      },
    }
  }

  test('create takes what bf declares, less a read-only field', () => {
    const { items } = opRequestShape(
      makeAsset(['created_at', 'id', 'inputs', 'mode', 'title']), 'create')
    deepStrictEqual(optionalByName(items), { inputs: true, title: false, mode: true })
    strictEqual(items.find((it: any) => 'mode' === it.name)!.type, '`$ANY`',
      'a name only the request declares has no record type to borrow')
  })

  test('without bf, create takes every field but a read-only one', () => {
    const { items } = opRequestShape(makeAsset(), 'create')
    deepStrictEqual(optionalByName(items), { inputs: true, status: false, title: false })
  })

  test('bf false sends no body fields', () => {
    deepStrictEqual(opRequestShape(makeAsset(false), 'create').items, [])
  })

  test('update keeps its route param beside the declared fields', () => {
    const { items } = opRequestShape(makeAsset(['inputs', 'title']), 'update')
    deepStrictEqual(optionalByName(items), { id: false, inputs: true, title: true })
  })

  test("create honours a field's own requirement for create", () => {
    const ent: any = makeAsset(['inputs', 'title'])
    ent.fields.title.op = { create: { req: false } }
    ent.fields.inputs.op = { create: { req: true } }
    deepStrictEqual(optionalByName(opRequestShape(ent, 'create').items),
      { inputs: false, title: true })
  })
})


describe('opRequestShape — multi-point param merging', () => {

  // An op serving several alternative routes: a param is required only if
  // every canonical point requires it, and $action points do not shape the
  // canonical payload at all.
  function makeNestedEntity() {
    return {
      Name: 'Component', name: 'component',
      fields: {},
      op: {
        // Alternative list routes: by page, by page+group, by page+user.
        list: { points: [
          { g: { params: {
            page_access_group_id: { n: 'page_access_group_id', t: '`$STRING`', r: true },
            page_id: { n: 'page_id', t: '`$STRING`', r: true },
          } } },
          { g: { params: {
            page_access_user_id: { n: 'page_access_user_id', t: '`$STRING`', r: true },
            page_id: { n: 'page_id', t: '`$STRING`', r: true },
          } } },
          { g: { params: {
            page_id: { n: 'page_id', t: '`$STRING`', r: true },
          } } },
        ] },
        // A real remove route plus folded-in sub-resource action routes.
        remove: { points: [
          { q: { '$action': 'page_access_group' }, g: { params: {
            id: { n: 'id', t: '`$STRING`', r: true },
            page_id: { n: 'page_id', t: '`$STRING`', r: true },
          } } },
          { g: { params: {
            page_id: { n: 'page_id', t: '`$STRING`', r: true },
          } } },
        ] },
        // Only action points: they are all that exists, so they are kept.
        invoke: { points: [
          { q: { '$action': 'resend' }, g: { params: {
            id: { n: 'id', t: '`$STRING`', r: true },
          } } },
        ] },
      },
    }
  }

  test('required is the intersection across alternative points', () => {
    const { items, fromParams } = opRequestShape(makeNestedEntity(), 'list')
    strictEqual(fromParams, true)
    const opt = optionalByName(items)
    deepStrictEqual(opt, {
      page_id: false,
      page_access_group_id: true,
      page_access_user_id: true,
    }, 'shared parent id required; per-route siblings optional')
  })

  // Genuinely unrelated cross-references (Trello's board load via
  // /boards/{id} vs /notifications/{id}/board) share no param at all —
  // fall back to the shortest, canonical path rather than nothing required.
  test('an empty intersection falls back to the shortest path', () => {
    const entity = {
      Name: 'Board', name: 'board',
      fields: {},
      op: {
        load: { points: [
          {
            s: [{ lit: 'notifications' }, { var: 'id' }, { lit: 'board' }],
            g: { params: {
              notification_id: { n: 'notification_id', t: '`$STRING`', r: true },
            } },
          },
          {
            s: [{ lit: 'boards' }, { var: 'id' }],
            g: { params: { id: { n: 'id', t: '`$STRING`', r: true } } },
          },
        ] },
      },
    }

    const { items } = opRequestShape(entity, 'load')
    const opt = optionalByName(items)
    deepStrictEqual(opt, { id: false },
      'did not fall back to the shortest, canonical path')
  })


  // Alternative selectors on ONE route — /users?email= and /users?name= —
  // legitimately require nothing, and are not cross-references. Collapsing
  // them to a single point would drop the other's field from the generated
  // type, leaving a caller unable to express that call at all.
  test('all-optional points on one path keep every field', () => {
    const entity = {
      Name: 'User', name: 'user',
      fields: {},
      op: {
        load: { points: [
          {
            s: [{ lit: 'users' }],
            g: { params: {
              email: { n: 'email', t: '`$STRING`', r: false },
            } },
          },
          {
            s: [{ lit: 'users' }],
            g: { params: {
              name: { n: 'name', t: '`$STRING`', r: false },
            } },
          },
        ] },
      },
    }

    const { items } = opRequestShape(entity, 'load')
    const opt = optionalByName(items)
    deepStrictEqual(opt, { email: true, name: true },
      'the all-optional fallback dropped a sibling route\'s field')
  })


  // The cross-reference fallback picks the entity's OWN route even when that
  // route is nested more deeply than the one pointing at it — depth alone
  // generated this op's required params from /posts/{id}/author.
  test('a deeply nested own route wins over a shallower cross-reference', () => {
    const entity = {
      Name: 'User', name: 'user',
      fields: {},
      op: {
        load: { points: [
          {
            s: [{ lit: 'posts' }, { var: 'id' }, { lit: 'author' }],
            g: { params: {
              post_id: { n: 'post_id', t: '`$STRING`', r: false },
            } },
          },
          {
            s: [{ lit: 'accounts' }, { var: 'account_id' }, { lit: 'users' }, { var: 'id' }],
            g: { params: {
              account_id: { n: 'account_id', t: '`$STRING`', r: true },
              id: { n: 'id', t: '`$STRING`', r: true },
            } },
          },
        ] },
      },
    }

    const { items } = opRequestShape(entity, 'load')
    const opt = optionalByName(items)
    deepStrictEqual(opt, { account_id: false, id: false },
      'took the required params from the cross-reference, not the own route')
  })


  test('$action points are excluded from the canonical shape', () => {
    const { items } = opRequestShape(makeNestedEntity(), 'remove')
    const opt = optionalByName(items)
    deepStrictEqual(opt, { page_id: false },
      'the action route neither adds params nor makes them required')
  })

  test('an op with only $action points keeps them', () => {
    const { items } = opRequestShape(makeNestedEntity(), 'invoke')
    const opt = optionalByName(items)
    deepStrictEqual(opt, { id: false })
  })


  // Maplestory's /api/wz/{region}/{version}/{path} also declares optional
  // query parameters named region and version; reading them last made the
  // route's own parameters optional, so neither the type nor the example
  // asked for values the URL cannot be built without.
  function shadowedRoute(nested: boolean) {
    const param = (n: string) => ({ k: 'param', n, t: '`$STRING`', r: true })
    const query = (n: string) => ({ k: 'query', n, t: '`$STRING`', r: false })
    const deep = {
      s: [{ lit: 'wz' }, { var: 'region' }, { var: 'version' }, { var: 'path' }],
      g: { params: [param('path'), param('region'), param('version')],
        query: [query('region'), query('version')] },
      q: { exist: ['path', 'region', 'version'] },
    }
    const root = {
      s: [{ lit: 'wz' }],
      g: { params: [param('region'), param('version')] },
      q: { exist: ['region', 'version'] },
    }
    return {
      Name: 'Wzn', name: 'wzn', fields: {},
      op: { load: { points: nested ? [deep, root] : [deep] } },
    }
  }

  test('a route parameter stays required beside an optional query parameter of its name', () => {
    deepStrictEqual(optionalByName(opRequestShape(shadowedRoute(false), 'load').items),
      { path: false, region: false, version: false })
    deepStrictEqual(optionalByName(opRequestShape(shadowedRoute(true), 'load').items),
      { path: true, region: false, version: false })
  })

  test('the load example then passes what its type requires, and reaches a route', () => {
    for (const nested of [false, true]) {
      const ent = shadowedRoute(nested)
      const required = opRequestShape(ent, 'load').items
        .filter((it: any) => !it.optional).map((it: any) => it.name)
      const given = requiredItems(ent, 'load').map((it: any) => it.name)
      deepStrictEqual(given, required, 'the example and the type disagree')
      ok(opReachable(ent.op.load, given), 'the example reaches no route: ' + given.join(', '))
    }
    strictEqual(matchArg(TS, shadowedRoute(false), 'load', null, ''),
      '{ path: "example", region: "example", version: "example" }')
  })


  // loppee's attachment URL: each create route has a parent of its own.
  function parentedCreate() {
    const param = (n: string) => ({ k: 'param', n, t: '`$STRING`', r: true })
    const point = (parent: string) => ({
      bf: false,
      s: [{ lit: parent }, { var: parent + '_id' }, { lit: 'attachment' }, { var: 'attachment_id' }],
      g: { params: [param('attachment_id'), param(parent + '_id')] },
    })
    return {
      Name: 'AttachmentUrl', name: 'attachment_url',
      fields: { id: { n: 'id', t: '`$STRING`', r: true } },
      op: { create: { points: [point('conversation'), point('message')] } },
    }
  }

  test('a create example takes one route\'s parent where no member both routes need reaches either', () => {
    const ent = parentedCreate()
    deepStrictEqual(optionalByName(opRequestShape(ent, 'create').items),
      { attachment_id: false, conversation_id: true, message_id: true }, 'the request type changed')
    deepStrictEqual(optionalByName(requestExampleItems(ent, 'create')),
      { attachment_id: false, conversation_id: false, message_id: true })
    strictEqual(dataArg(TS, ent, 'create', null),
      '{ attachment_id: "example", conversation_id: "example" }')
  })


  // GitLab's approval: each create route requires a body field the other omits.
  function splitCreate(third?: any) {
    const param = (n: string) => ({ k: 'param', n, t: '`$STRING`', r: true })
    const point = (parent: string, bf: string[]) => ({
      bf, m: 'post', o: '/projects/{project_id}/' + parent + '/{' + parent + '_id}/approval',
      s: [{ lit: 'projects' }, { var: 'project_id' }, { lit: parent }, { var: parent + '_id' }],
      g: { params: [param('project_id'), param(parent + '_id')] },
    })
    const req = { op: { create: { req: true } } }
    return {
      Name: 'Approval', name: 'approval',
      fields: {
        id: { n: 'id', t: '`$STRING`', r: false },
        status: { n: 'status', t: '`$STRING`', ...req },
        approvals_required: { n: 'approvals_required', t: '`$INTEGER`', ...req },
        comment: { n: 'comment', t: '`$STRING`', r: false },
        sha: { n: 'sha', t: '`$STRING`', ...req },
      },
      op: { create: { points: [
        point('deployment', ['comment', 'status', 'sha']),
        point('merge_request', ['approvals_required', 'sha']),
        ...(null == third ? [] : [third]),
      ] } },
    }
  }

  test('a create requires a body field only where every route sends and requires it', () => {
    const items = opRequestShape(splitCreate(), 'create').items
    deepStrictEqual(optionalByName(items), {
      project_id: false, deployment_id: true, merge_request_id: true,
      approvals_required: true, comment: true, sha: false, status: true,
    })
    const by = Object.fromEntries(items.filter((it: any) => it.requiredBy)
      .map((it: any) => [it.name, it.requiredBy]))
    deepStrictEqual(by, {
      approvals_required: ['POST /projects/{project_id}/merge_request/{merge_request_id}/approval'],
      status: ['POST /projects/{project_id}/deployment/{deployment_id}/approval'],
    })
  })

  test('a create example sends what the route it shows requires', () => {
    const ent = splitCreate()
    deepStrictEqual(requiredItems(ent, 'create').map((it: any) => it.name).sort(),
      ['deployment_id', 'project_id', 'sha', 'status'])
    strictEqual(dataArg(TS, ent, 'create', null),
      '{ project_id: "example", deployment_id: "example", sha: "example", status: "example" }')
  })

  test('a route with no recorded body fields sends every field', () => {
    const ent = splitCreate({
      m: 'post', o: '/projects/{project_id}/approval',
      s: [{ lit: 'projects' }, { var: 'project_id' }],
      g: { params: [{ k: 'param', n: 'project_id', t: '`$STRING`', r: true }] },
    })
    const items = opRequestShape(ent, 'create').items
    deepStrictEqual(optionalByName(items), {
      project_id: false, deployment_id: true, merge_request_id: true,
      approvals_required: true, comment: true, sha: false, status: true, id: true,
    })
    // The third route needs only the project, so the example reaches it, and
    // it requires every field it sends.
    deepStrictEqual(requiredItems(ent, 'create').map((it: any) => it.name).sort(),
      ['approvals_required', 'project_id', 'sha', 'status'])
  })

  test('a lone route requires what it sends and requires, as before', () => {
    const ent = splitCreate()
    ent.op.create.points = [ent.op.create.points[0]]
    deepStrictEqual(optionalByName(opRequestShape(ent, 'create').items), {
      project_id: false, deployment_id: false, comment: true, sha: false, status: false,
    })
  })
})


describe('opTypeShape — every route\'s parameters; opRequestShape unchanged', () => {

  // A point on `path`, its placeholders required path parameters and each of
  // `query` a required query parameter.
  function route(m: string, path: string, query: string[] = [], action?: string) {
    const parts = path.split('/').filter(Boolean)
    const param = (n: string, k: string) => ({ k, n, t: '`$STRING`', r: true })
    return {
      m, o: path,
      s: parts.map((x) => /^\{.*\}$/.test(x) ? { var: x.slice(1, -1) } : { lit: x }),
      g: {
        params: parts.filter((x) => /^\{.*\}$/.test(x)).map((x) => param(x.slice(1, -1), 'param')),
        query: query.map((n) => param(n, 'query')),
      },
      q: null == action ? {} : { '$action': action },
    }
  }

  function entity(op: Record<string, any[]>) {
    return {
      Name: 'Thing', name: 'thing',
      fields: { id: { n: 'id', t: '`$STRING`', r: true }, name: { n: 'name', t: '`$STRING`', r: false } },
      op: Object.fromEntries(Object.entries(op).map(([k, points]) => [k, { name: k, points }])),
    }
  }

  const items = (shape: { items: any[] }) =>
    shape.items.map((it: any) => [it.name, it.optional, it.requiredBy ?? null])
  const params = (ps: any[]) => ps.map((p: any) => [p.n, p.r, p.requiredBy ?? null])

  // Petstore's pet list.
  const shapeA = () => entity({ list: [
    route('GET', '/pet/findByStatus', ['status']), route('GET', '/pet/findByTags', ['tags'])] })

  // Trello's board, with a create and a remove of the same shape.
  const shapeB = () => entity({
    load: [route('GET', '/boards/{id}'), route('GET', '/cards/{card_id}/board'),
      route('GET', '/notifications/{notification_id}/board')],
    create: [route('POST', '/boards'), route('POST', '/cards/{card_id}/board')],
    remove: [route('DELETE', '/boards/{id}'), route('DELETE', '/cards/{card_id}/board')],
  })

  // GitHub's issues.
  const shapeC = () => entity({ list: [route('GET', '/issues'), route('GET', '/orgs/{org}/issues'),
    route('GET', '/repos/{owner}/{repo}/issues')] })

  const shapeE = () => entity({ list: [route('GET', '/pet/findByStatus', ['status'], 'bystatus'),
    route('GET', '/pet/findByTags', ['tags'], 'bytags')] })

  const shapeF1 = () => entity({ list: [route('GET', '/cards', ['colour']), route('GET', '/cards', ['size'])] })
  const shapeF2 = () => entity({ load: [route('GET', '/cards/{id}'), route('GET', '/decks/{deck_id}/cards/{id}')] })

  test('opRequestShape and opParams keep their meaning for every shape', () => {
    deepStrictEqual(items(opRequestShape(shapeA(), 'list')), [['status', false, null]])
    deepStrictEqual(params(opParams(shapeA().op.list)), [['status', true, null]])
    deepStrictEqual(items(opRequestShape(shapeB(), 'load')), [['id', false, null]])
    deepStrictEqual(params(opParams(shapeB().op.load)), [['id', true, null]])
    deepStrictEqual(items(opRequestShape(shapeB(), 'create')), [['id', false, null], ['name', true, null]])
    deepStrictEqual(params(opParams(shapeB().op.create)), [])
    deepStrictEqual(items(opRequestShape(shapeB(), 'remove')), [['id', false, null]])
    deepStrictEqual(items(opRequestShape(shapeC(), 'list')), [['id', true, null], ['name', true, null]])
    deepStrictEqual(params(opParams(shapeC().op.list)), [])
    deepStrictEqual(items(opRequestShape(shapeE(), 'list')), [['status', false, null]])
    deepStrictEqual(items(opRequestShape(shapeF1(), 'list')), [['colour', true, null], ['size', true, null]])
    deepStrictEqual(params(opParams(shapeF1().op.list)), [['colour', false, null], ['size', false, null]])
    deepStrictEqual(items(opRequestShape(shapeF2(), 'load')), [['id', false, null], ['deck_id', true, null]])
    deepStrictEqual(params(opParams(shapeF2().op.load)), [['id', true, null], ['deck_id', false, null]])
  })

  test('(a) two routes that share no parameter: both parameters, optional', () => {
    deepStrictEqual(items(opTypeShape(shapeA(), 'list')),
      [['status', true, ['GET /pet/findByStatus']], ['tags', true, ['GET /pet/findByTags']]])
    deepStrictEqual(params(opTypeParams(shapeA().op.list)),
      [['status', false, ['GET /pet/findByStatus']], ['tags', false, ['GET /pet/findByTags']]])
    strictEqual(listMatchArg(TS, shapeA()), '{ status: "example" }')
  })

  test('(b) an own route and two cross-references: every parameter, the example the own route\'s', () => {
    const ent = shapeB()
    deepStrictEqual(items(opTypeShape(ent, 'load')), [
      ['id', true, ['GET /boards/{id}']], ['card_id', true, ['GET /cards/{card_id}/board']],
      ['notification_id', true, ['GET /notifications/{notification_id}/board']]])
    strictEqual(matchArg(TS, ent, 'load', 'id', '"b01"'), '{ id: "b01" }')
    deepStrictEqual(matchExampleItems(ent, 'load', 'id').map((it: any) => [it.name, it.optional]),
      [['id', false]])
    strictEqual(entityIdField(ent), 'id')
  })

  test('(c) one route requires nothing: the fields stay, the parents join them optional', () => {
    deepStrictEqual(items(opTypeShape(shapeC(), 'list')), [
      ['id', true, null], ['name', true, null],
      ['org', true, ['GET /orgs/{org}/issues']],
      ['owner', true, ['GET /repos/{owner}/{repo}/issues']],
      ['repo', true, ['GET /repos/{owner}/{repo}/issues']]])
    strictEqual(opTypeShape(shapeC(), 'list').fromParams, false)
    deepStrictEqual(requiredItems(shapeC(), 'list'), [])
    const spec: any = entityOpSpec(shapeC(), 'list')
    deepStrictEqual(['id', 'name', 'org', 'owner', 'repo'].map((k) => spec[k]),
      Array(5).fill(canonToSpec('`$STRING`', true)))
  })

  test('(d) a create and a remove take every route\'s parameters, the example the own route\'s', () => {
    const ent = shapeB()
    deepStrictEqual(items(opTypeShape(ent, 'create')),
      [['id', false, null], ['name', true, null], ['card_id', true, ['POST /cards/{card_id}/board']]])
    strictEqual(dataArg(TS, ent, 'create', 'id'), '{ id: "example" }')
    deepStrictEqual(items(opTypeShape(ent, 'remove')),
      [['id', true, ['DELETE /boards/{id}']], ['card_id', true, ['DELETE /cards/{card_id}/board']]])
    deepStrictEqual(requiredItems(ent, 'remove').map((it: any) => it.name), ['id'])
  })

  test('(e) routes that are all actions: every action\'s parameters, optional', () => {
    deepStrictEqual(items(opTypeShape(shapeE(), 'list')),
      [['status', true, ['GET /pet/findByStatus']], ['tags', true, ['GET /pet/findByTags']]])
    deepStrictEqual(requiredItems(shapeE(), 'list').map((it: any) => it.name), ['status'])
  })

  test('(f) one path chosen by query, or a parameter every route requires: the same members', () => {
    deepStrictEqual(items(opTypeShape(shapeF1(), 'list')),
      [['colour', true, ['GET /cards']], ['size', true, ['GET /cards']]])
    deepStrictEqual(items(opTypeShape(shapeF2(), 'load')),
      [['id', false, null], ['deck_id', true, ['GET /decks/{deck_id}/cards/{id}']]])
  })

  test('a member opRequestShape gives keeps its position, and the added ones follow', () => {
    // The load's own route is listed last, and the create's own route has a
    // parent: merged in route order, card_id would lead the load and org
    // would sit between the create's card_id and its fields.
    const ent = entity({
      load: [route('GET', '/cards/{card_id}/board'), route('GET', '/boards/{id}')],
      create: [route('POST', '/cards/{card_id}/board'), route('POST', '/orgs/{org}/boards')],
    })
    const names = (shape: { items: any[] }) => shape.items.map((it: any) => it.name)
    deepStrictEqual(names(opRequestShape(ent, 'load')), ['id'])
    deepStrictEqual(names(opTypeShape(ent, 'load')), ['id', 'card_id'])
    strictEqual(opTypeShape(ent, 'load').fromParams, true)
    deepStrictEqual(names(opRequestShape(ent, 'create')), ['card_id', 'id', 'name'])
    deepStrictEqual(names(opTypeShape(ent, 'create')), ['card_id', 'id', 'name', 'org'])
    strictEqual(opTypeShape(ent, 'create').fromParams, false)
  })

  test('a parameter declared optional on every route has no requiredBy', () => {
    const ent = entity({ list: [route('GET', '/a'), route('GET', '/b')] })
    ent.op.list.points[0].g.query = [{ k: 'query', n: 'q', t: '`$STRING`', r: false }]
    deepStrictEqual(requiredByName(opTypeShape(ent, 'list').items), {})
  })

  test('the validate spec takes every route\'s parameters, each optional', () => {
    const spec: any = entityOpSpec(shapeA(), 'list')
    deepStrictEqual([spec.status, spec.tags], [canonToSpec('`$STRING`', true), canonToSpec('`$STRING`', true)],
      'the spec left out a route\'s parameter, or required one')
    deepStrictEqual(invalidRequest(shapeA()), { op: 'list', field: 'status', args: { status: 1 } })
  })

  test('routes that type a parameter differently take either type in the type alone', () => {
    // GitHub's reactions: the org route types team_id a string, the team
    // route a number.
    const ent = entity({ list: [
      route('GET', '/orgs/{org}/teams/{team_id}/discussions/{discussion_number}/reactions'),
      route('GET', '/repos/{owner}/{repo}/issues/{issue_number}/reactions'),
      route('GET', '/teams/{team_id}/discussions/{discussion_number}/reactions')] })
    const number = (pt: any, n: string) => { pt.g.params.find((p: any) => n === p.n).t = '`$INTEGER`' }
    number(ent.op.list.points[0], 'discussion_number')
    number(ent.op.list.points[2], 'discussion_number')
    number(ent.op.list.points[2], 'team_id')
    const typeOf = (its: any[]) => Object.fromEntries(its.map((it: any) => [it.name, it.type]))
    const either = ['`$ONE`', ['`$STRING`', '`$INTEGER`']]
    deepStrictEqual(typeOf(opTypeShape(ent, 'list').items).team_id, either)
    strictEqual(typeOf(opRequestShape(ent, 'list').items).team_id, '`$INTEGER`')
    deepStrictEqual((entityOpSpec(ent, 'list') as any).team_id, canonToSpec(either, true))
    strictEqual(listMatchArg(TS, ent), '{ team_id: 1, discussion_number: 1 }')
    // No value fails both of team_id's types, so the mistyped one is another.
    deepStrictEqual(invalidRequest(ent),
      { op: 'list', field: 'discussion_number', args: { team_id: 1, discussion_number: 'x' } })
  })
})


describe('entityClassName — collision-free class names', () => {

  // GitLab's shape: `project` (class ProjectEntity) vs `project_entity`
  // (data type ProjectEntity). Keys iterate in sorted order.
  const coll = {
    project: { name: 'project', Name: 'Project', op: { load: {}, list: {} } },
    project_entity: { name: 'project_entity', Name: 'ProjectEntity', op: { create: {} } },
    user: { name: 'user', Name: 'User', op: { load: {} } },
  }

  test('the colliding class yields to the canonical data type', () => {
    // project's natural class ProjectEntity == project_entity's data type,
    // so project's class becomes ProjectEntityClient.
    strictEqual(entityClassName(coll.project, coll), 'ProjectEntityClient')
    // project_entity's own class (ProjectEntityEntity) is free — unchanged.
    strictEqual(entityClassName(coll.project_entity, coll), 'ProjectEntityEntity')
    // a non-colliding entity keeps the natural <Name>Entity.
    strictEqual(entityClassName(coll.user, coll), 'UserEntity')
  })

  test('assignment is stable/idempotent (memoised) across calls', () => {
    strictEqual(entityClassName(coll.project, coll), 'ProjectEntityClient')
    strictEqual(entityClassName(coll.project, coll), 'ProjectEntityClient')
  })

  test('no collision -> plain <Name>Entity for every entity', () => {
    const plain = {
      a: { name: 'a', Name: 'Alpha', op: { load: {} } },
      b: { name: 'b', Name: 'Beta', op: { list: {} } },
    }
    strictEqual(entityClassName(plain.a, plain), 'AlphaEntity')
    strictEqual(entityClassName(plain.b, plain), 'BetaEntity')
  })
})


describe('entityConstructorName — go constructors meet no type', () => {

  // operator-licence's shape: `new_licence`'s class is `licence`'s
  // natural constructor name.
  const pair = {
    licence: { name: 'licence', Name: 'Licence', op: { load: {} } },
    new_licence: { name: 'new_licence', Name: 'NewLicence', op: { load: {} } },
    user: { name: 'user', Name: 'User', op: { load: {} } },
  }

  test('a constructor that names another class takes the next number', () => {
    strictEqual(entityClassName(pair.new_licence, pair), 'NewLicenceEntity')
    strictEqual(entityConstructorName(pair.licence, pair), 'NewLicenceEntity2')
    strictEqual(entityConstructorName(pair.new_licence, pair), 'NewNewLicenceEntity')
    strictEqual(entityConstructorName(pair.user, pair), 'NewUserEntity')
  })

  test('the number skips a name a data type holds', () => {
    const coll = {
      ...structuredClone(pair),
      new_licence_entity2: { name: 'new_licence_entity2', Name: 'NewLicenceEntity2', op: {} },
    }
    strictEqual(entityConstructorName(coll.licence, coll), 'NewLicenceEntity3')
  })

  test('a constructor follows its renamed class', () => {
    const coll = {
      project: { name: 'project', Name: 'Project', op: { load: {} } },
      project_entity: { name: 'project_entity', Name: 'ProjectEntity', op: { create: {} } },
    }
    strictEqual(entityConstructorName(coll.project, coll), 'NewProjectEntityClient')
    strictEqual(entityConstructorName(coll.project_entity, coll), 'NewProjectEntityEntity')
  })

  test('no constructor meets a type or another constructor', () => {
    const coll: any = {}
    for (const name of ['a', 'new_a', 'new_new_a', 'new_a_entity', 'a_entity', 'new_a_entity2']) {
      const Name = name.split('_').map((s) => s.charAt(0).toUpperCase() + s.slice(1)).join('')
      coll[name] = { name, Name, op: { load: {} } }
    }
    const ents = Object.values(coll)
    const types = ents.flatMap((e: any) =>
      [e.Name, opTypeName(e.Name, 'load'), entityClassName(e, coll)])
    const ctors = ents.map((e: any) => entityConstructorName(e, coll))
    deepStrictEqual(ctors.filter((c) => types.includes(c)), [])
    strictEqual(new Set(ctors).size, ctors.length)
  })
})


describe('pickExampleEntity', () => {

  test('prefers an entity with a read (list/load) op', () => {
    const coll = {
      abort: { name: 'abort', Name: 'Abort', active: true, op: {} },
      cargo: { name: 'cargo', Name: 'Cargo', active: true, op: { list: {} } },
    }
    const { entity, primaryOp } = pickExampleEntity(coll)
    strictEqual(entity.name, 'cargo')
    strictEqual(primaryOp, 'list')
  })

  test('falls back to any op, never fabricating one', () => {
    const coll = {
      abort: { name: 'abort', Name: 'Abort', active: true, op: {} },
      make: { name: 'make', Name: 'Make', active: true, op: { create: {} } },
    }
    const { entity, primaryOp } = pickExampleEntity(coll)
    strictEqual(entity.name, 'make')
    strictEqual(primaryOp, 'create')
  })

  test('an all-op-less model yields a null primaryOp (caller skips the call)', () => {
    const coll = { abort: { name: 'abort', Name: 'Abort', active: true, op: {} } }
    const { entity, primaryOp } = pickExampleEntity(coll)
    strictEqual(entity.name, 'abort')
    strictEqual(primaryOp, null)
  })
})


describe('opRequestShape — body ops take fields, not path params', () => {

  function makeItemEntity() {
    return {
      Name: 'Todoitem', name: 'todoitem',
      fields: {
        done: { n: 'done', t: '`$BOOLEAN`', r: false },
        id: { n: 'id', t: '`$STRING`', r: false },
        title: { n: 'title', t: '`$STRING`', r: true },
      },
      op: {
        update: { points: [
          { g: { params: { id: { n: 'id', t: '`$STRING`', r: true } } } },
        ] },
        // POST /v1/proj/{project_id}/item — sub-resource create: the parent
        // id is a path param too, so the same rule has to hold.
        create: { points: [
          { g: { params: {
            project_id: { n: 'project_id', t: '`$STRING`', r: true },
          } } },
        ] },
        load: { points: [
          { g: { params: { id: { n: 'id', t: '`$STRING`', r: true } } } },
        ] },
      },
    }
  }

  test('update takes the path param AND the entity fields', () => {
    const { items, fromParams } = opRequestShape(makeItemEntity(), 'update')
    strictEqual(fromParams, false, 'must not be shaped by params alone')
    // `id` is the path param (required, and not duplicated by the field of
    // the same name); the rest are the partial-update fields.
    deepStrictEqual(optionalByName(items),
      { id: false, done: true, title: true })
  })

  test('create takes the parent path param AND the entity fields', () => {
    const { items, fromParams } = opRequestShape(makeItemEntity(), 'create')
    strictEqual(fromParams, false)
    const opt = optionalByName(items)
    strictEqual(opt.project_id, false, 'the sub-resource path param is required')
    strictEqual(opt.title, false, 'req:true field stays required')
    strictEqual(opt.done, true)
  })

  test('load still takes its params — only body ops changed', () => {
    const { items, fromParams } = opRequestShape(makeItemEntity(), 'load')
    strictEqual(fromParams, true)
    deepStrictEqual(optionalByName(items), { id: false })
  })
})


// The record is what the create answers with, as apidef merges the two: a form
// body names its own fields (`rb`), and a described point names none otherwise.
describe('a body op whose JSON body the model does not name', () => {

  const field = (n: string, r: boolean, t = '`$STRING`', more: any = {}) => ({ n, t, r, ...more })

  function uploads(...points: any[]): any {
    return {
      Name: 'Item', name: 'item',
      fields: {
        count: field('count', true, '`$INTEGER`'),
        files: field('files', false, '`$ARRAY`', { op: { create: { req: true, type: '`$ARRAY`' } } }),
        id: field('id', true),
        note: field('note', false),
        photofile: field('photofile', true),
      },
      op: { create: { name: 'create', points } },
    }
  }

  const form = (names: string[], more: any = {}) => ({
    m: 'POST', o: '/item', co: { id: 'x' }, t: { req: '`reqdata`' },
    rb: { kind: 'multipart', media: 'multipart/form-data', fields: names.map((name) => ({ name })) },
    ...more,
  })

  const shape = (ent: any) => Object.fromEntries(opRequestShape(ent, 'create').items
    .map((it: any) => [it.name, (it.optional ? 'optional ' : 'required ') + it.type]))

  test('a multipart create takes the names of its own body, each required as the request says', () => {
    deepStrictEqual(shape(uploads(form(['files', 'note', 'extraTag']))),
      { files: 'required `$ARRAY`', note: 'optional `$STRING`', extraTag: 'optional `$ANY`' })
    strictEqual(dataArg(TS, uploads(form(['files', 'note'])), 'create', 'id'), '{ files: [] }')
  })

  test('a name that is not an identifier takes the type of the field it stands for', () => {
    deepStrictEqual(shape(uploads(form(['photo-file', 'files[]']))),
      { 'files[]': 'required `$ARRAY`', 'photo-file': 'required `$STRING`' })
  })

  test('a name that could stand for two fields, or a field two names could be, stands for none', () => {
    deepStrictEqual(shape(uploads(form(['photo-file', 'photo_file']))),
      { 'photo-file': 'optional `$ANY`', photo_file: 'optional `$ANY`' })
    const ent = uploads(form(['no-te']))
    ent.fields.no_te = field('no_te', true)
    deepStrictEqual(shape(ent), { 'no-te': 'optional `$ANY`' })
  })

  test('a body no definition names requires nothing, and no example shows a member of it', () => {
    for (const pt of [{ m: 'POST', o: '/item', co: { id: 'x' } },
      form([], { rb: { kind: 'raw', media: 'image/png', binary: true } }),
      form([], { rb: { kind: 'form', media: 'application/x-www-form-urlencoded' } }),
      form(['files'], { t: { req: { upload: '`reqdata`' } } })]) {
      const ent = uploads({ ...pt, g: { params: { box: { n: 'box', t: '`$STRING`', r: true } } } })
      deepStrictEqual(shape(ent), {
        box: 'required `$STRING`', count: 'optional `$INTEGER`', files: 'optional `$ARRAY`',
        id: 'optional `$STRING`', note: 'optional `$STRING`', photofile: 'optional `$STRING`',
      })
      strictEqual(dataArg(TS, ent, 'create', 'id'), '{ box: "example" }')
      strictEqual(dataArg(TS, uploads(pt), 'create', 'id'), '{}')
    }
  })

  test('a point no definition describes takes the record as the model states it', () => {
    deepStrictEqual(shape(uploads({ m: 'POST', o: '/item' })), {
      count: 'required `$INTEGER`', files: 'required `$ARRAY`', id: 'required `$STRING`',
      note: 'optional `$STRING`', photofile: 'required `$STRING`',
    })
  })

  test('an action requires none of its body, and a member two routes share is required by neither alone', () => {
    const act = (action: string, names: string[]) =>
      form([], { bf: names, rb: undefined, q: { $action: action } })
    deepStrictEqual(shape(uploads(act('launch', ['note', 'files']))),
      { files: 'optional `$ARRAY`', note: 'optional `$STRING`' })
    const items = opRequestShape(uploads(form(['files']), { m: 'POST', o: '/note', co: {}, bf: ['note'] }), 'create').items
    deepStrictEqual(items, [
      { name: 'files', type: '`$ARRAY`', optional: true, requiredBy: ['POST /item'] },
      { name: 'note', type: '`$STRING`', optional: true },
    ])
  })
})


describe('a file of a body is typed as its content, and shown as the text its record holds', () => {

  const STRING = '`$STRING`'
  const BINARY = '`$BINARY`'
  const pt = (o: string, more: any) => ({ m: 'POST', o, co: {}, t: { req: '`reqdata`' }, ...more })
  const parts = (kind: string, ...fields: any[]) => ({ rb: { kind, media: 'multipart/form-data', fields } })
  const FILE = { name: 'file', binary: true }

  function upload(points: any[], t: any = STRING): any {
    return {
      Name: 'Doc', name: 'doc',
      fields: { file: { n: 'file', t, r: false, fo: 'binary' }, size: { n: 'size', t: '`$INTEGER`', r: false } },
      op: { create: { name: 'create', points } },
    }
  }

  const type = (ent: any, name = 'file') =>
    opTypeShape(ent, 'create').items.find((it: any) => name === it.name)?.type
  const shown = (ent: any) => opRequestShape(ent, 'create').items.map((it: any) => it.type)

  test('only as a lone part of a multipart body, whose field is a string', () => {
    const file = upload([pt('/doc', parts('multipart', FILE))])
    strictEqual(type(file), BINARY)
    deepStrictEqual(shown(file), [STRING])
    for (const more of [parts('multipart', { name: 'file' }), parts('multipart', { ...FILE, list: true }),
      parts('form', FILE), { bf: ['file'] }, {}]) {
      strictEqual(type(upload([pt('/doc', more)])), STRING, JSON.stringify(more))
    }
    strictEqual(type(upload([pt('/doc', parts('multipart', FILE))], '`$ARRAY`')), '`$ARRAY`')
  })

  test('beside its text where another route, or the field\'s own type, takes one', () => {
    const file = pt('/doc', parts('multipart', FILE))
    deepStrictEqual(type(upload([file, pt('/box/doc', { bf: ['file'] })])), ['`$ONE`', [STRING, BINARY]])
    strictEqual(type(upload([file, pt('/box/doc', { bf: ['size'] })])), BINARY)
    const nullable = ['`$ONE`', [STRING, '`$NULL`']]
    deepStrictEqual(type(upload([file], nullable)), ['`$ONE`', [STRING, '`$NULL`', BINARY]])
  })

  test('a raw body is a member of its own, last, which no example shows and validate leaves out', () => {
    for (const [binary, want] of [[true, BINARY], [undefined, STRING]]) {
      const ent = upload([pt('/doc', { rb: { kind: 'raw', media: 'image/png', binary } })])
      deepStrictEqual(opTypeShape(ent, 'create').items.slice(-1)[0], { name: '$body', type: want, optional: true })
      deepStrictEqual(shown(ent), [STRING, '`$INTEGER`'])
      deepStrictEqual(Object.keys(entityOpSpec(ent, 'create')!), ['`$OPEN`', 'file', 'size'])
    }
    strictEqual(type(upload([pt('/doc', parts('multipart', FILE))]), '$body'), undefined)
  })
})


describe('a list, load or remove whose point sends a body', () => {

  const field = (n: string, t: string, more: any = {}) => ({ n, t, r: true, ...more })

  function trace(opname: string, ...points: any[]): any {
    return {
      Name: 'Trace', name: 'trace',
      fields: {
        id: field('id', '`$STRING`', { ro: true }),
        limit: field('limit', '`$INTEGER`'),
        old: field('old', '`$STRING`', { a: false }),
        tags: field('tags', '`$OBJECT`', { op: { list: { req: false, type: '`$ARRAY`' } } }),
      },
      op: { [opname]: { name: opname, points } },
    }
  }

  const param = (n: string) => ({ n, t: '`$STRING`', r: true, k: 'param' })
  const query = (names: string[], more: any = {}) => ({ m: 'POST', o: '/traces/query', co: {}, bf: names, ...more })
  const types = (ent: any, opname: string) => Object.fromEntries(opTypeShape(ent, opname).items
    .map((it: any) => [it.name, (it.optional ? 'optional ' : 'required ') + JSON.stringify(it.type)]))

  test('takes the body\'s names beside its parameters, none of them required', () => {
    for (const m of ['POST', 'put', 'PATCH', 'DELETE']) {
      deepStrictEqual(types(trace('list', query(['id', 'cursor', 'limit', 'tags'],
        { m, g: { params: { project_id: param('project_id') } } })), 'list'), {
        project_id: 'required "`$STRING`"', id: 'optional "`$ANY`"', cursor: 'optional "`$ANY`"',
        limit: 'optional "`$ANY`"', tags: 'optional "`$ARRAY`"',
      }, m)
    }
  })

  test('with no parameters, a record field the body names takes either type', () => {
    deepStrictEqual(types(trace('list', query(['cursor', 'limit', 'tags'])), 'list'), {
      id: 'optional "`$STRING`"', limit: 'optional "`$ANY`"',
      tags: 'optional ["`$ONE`",["`$OBJECT`","`$ARRAY`"]]', cursor: 'optional "`$ANY`"',
    })
  })

  test('a load or remove types a name as the record does, which holds its body', () => {
    for (const opname of ['load', 'remove']) {
      deepStrictEqual(types(trace(opname, query(['limit', 'fields', 'trace_id'],
        { g: { params: { trace_id: param('trace_id') } } })), opname), {
        trace_id: 'required "`$STRING`"', limit: 'optional "`$INTEGER`"', fields: 'optional "`$ANY`"',
      }, opname)
    }
  })

  test('a point that sends no body, or names none, adds no member', () => {
    const g = { params: { trace_id: param('trace_id') } }
    for (const more of [{ m: 'GET' }, { m: 'QUERY' }, { bf: [] }, { bf: false }, { bf: undefined }]) {
      deepStrictEqual(Object.keys(types(trace('load', query(['limit'], { g, ...more })), 'load')), ['trace_id'],
        JSON.stringify(more))
    }
    deepStrictEqual(Object.keys(types(trace('list', query(['old'], { g })), 'list')), ['trace_id'])
  })

  test('each route adds the names of its own body, and an action beside a plain route none', () => {
    const g = { params: { trace_id: param('trace_id') } }
    deepStrictEqual(Object.keys(types(trace('list', query(['cursor'], { g }), query(['until'], { g }),
      query(['since'], { g, q: { $action: 'facets' } })), 'list')), ['trace_id', 'cursor', 'until'])
  })

  test('an example passes those its endpoint requires, and a type names the endpoint', () => {
    const g = { params: { trace_id: param('trace_id') } }
    const plain = query(['limit', 'reason'], { m: 'DELETE', o: '/traces/{trace_id}', g, br: ['reason'] })
    const action = query(['limit', 'until'], { o: '/traces/{trace_id}/prune', g, br: ['until'], q: { $action: 'prune' } })
    const ent = trace('remove', plain, action)
    deepStrictEqual(requiredItems(ent, 'remove').map((it: any) => [it.name, it.in]),
      [['trace_id', undefined], ['reason', 'body']])
    strictEqual(matchArg(TS, ent, 'remove', 'trace_id', '"t1"'), '{ trace_id: "t1", reason: "example" }')
    deepStrictEqual(requiredByName(opTypeShape(ent, 'remove').items), { reason: ['DELETE /traces/{trace_id}'] })
    deepStrictEqual(types(ent, 'remove').reason, 'optional "`$ANY`"')
    deepStrictEqual(requiredByName(opTypeShape(ent, 'remove').actions[0].items),
      { until: ['POST /traces/{trace_id}/prune'] })
  })

  test('an example passes none of them where the model does not say, and validate leaves each unchecked', () => {
    const ent = trace('load', query(['limit'], { g: { params: { trace_id: param('trace_id') } } }))
    deepStrictEqual(opRequestShape(ent, 'load').items.map((it: any) => it.name), ['trace_id'])
    const spec = entityOpSpec(ent, 'load')!
    deepStrictEqual(Object.keys(spec), ['`$OPEN`', 'trace_id', 'limit'])
    strictEqual(spec.limit, '`$ANY`')
  })
})


// Points as apidef writes them: typed segments, and $action in the selector.
function pt(path: string, action?: string): any {
  return {
    s: path.split('/').filter((x) => '' !== x)
      .map((x) => /^\{[^{}]+\}$/.test(x) ? { var: x.slice(1, -1) } : { lit: x }),
    q: null == action ? { exist: [] } : { exist: [], $action: action },
  }
}


describe('opReachable — the route makePoint would take', () => {

  test('a lone point is taken if the call fills it, and never if it is an action', () => {
    strictEqual(opReachable({ points: [pt('/planet/{id}')] }, ['id']), true)
    strictEqual(opReachable({ points: [pt('/planet/{id}')] }, []), false)
    strictEqual(opReachable({ points: [pt('/signal/strong', 'strong')] }, []), false)
  })

  test('only a route that answers a record gives one to read', () => {
    const at = (rs: any, action?: string) => ({ points: [{ ...pt('/page/{id}', action), rs }] })
    strictEqual(opReadsRecord(at({ kind: 'json', media: 'application/json' }), ['id']), true)
    strictEqual(opReadsRecord(at(undefined), ['id']), true)
    strictEqual(opReadsRecord(at({ kind: 'raw', media: 'text/html' }), ['id']), false)
    strictEqual(opReadsRecord(at({ kind: 'raw', media: 'image/png', binary: true }), ['id']), false)
    strictEqual(opReadsRecord(at({ kind: 'json' }, 'scan'), ['id']), false)
    strictEqual(opReadsRecord(at({ kind: 'json' }), []), false)
  })

  test('otherwise only a point without an action, and one the call fills', () => {
    const op = { points: [pt('/planet/{id}/terraform', 'terraform'), pt('/planet/{planet_id}/moon')] }
    strictEqual(opReachable(op, ['planet_id']), true)
    strictEqual(opReachable(op, ['id']), false)
    strictEqual(opReachable({ points: [pt('/a', 'x'), pt('/b', 'y')] }, ['id']), false)
  })

  test('a placeholder inside a literal segment needs a value too', () => {
    const op = { points: [{ s: [{ var: 'board' }, { lit: 'thread' }, { lit: '{threadId}.json' }] }] }
    strictEqual(opReachable(op, ['board', 'thread_id']), false)
    strictEqual(opReachable(op, ['board', 'threadId']), true)
  })

  test('an op with no points, or no op, is not reachable', () => {
    strictEqual(opReachable({ points: [] }, []), false)
    strictEqual(opReachable(undefined, []), false)
  })

  test('a point that answers bytes is not reachable by a plain call', () => {
    const bytes = { ...pt('/artwork/{id}'), rs: { kind: 'raw', media: 'image/png', binary: true } }
    const text = { ...pt('/feed/{id}'), rs: { kind: 'raw', media: 'application/rss+xml' } }
    strictEqual(opReachable({ points: [bytes] }, ['id']), false)
    strictEqual(opReachable({ points: [text] }, ['id']), true)
    strictEqual(opReachable({ points: [bytes, pt('/artwork/{id}/meta')] }, ['id']), true)
  })
})


describe('opNeedsAction and entityOps', () => {

  test('every route an action, a lone one included', () => {
    strictEqual(opNeedsAction({ points: [pt('/a', 'x'), pt('/b', 'y')] }), true)
    strictEqual(opNeedsAction({ points: [pt('/a', 'x')] }), true)
    strictEqual(opNeedsAction({ points: [pt('/a')] }), false)
    strictEqual(opNeedsAction({ points: [pt('/a', 'x'), pt('/b')] }), false)
    strictEqual(opNeedsAction({}), false)
  })

  test('an op that needs an action gets no plain example', () => {
    const ent = {
      name: 'signal',
      op: {
        list: { points: [pt('/signal/strong', 'strong'), pt('/signal/weak', 'weak')] },
        load: { points: [pt('/signal/{id}')] },
      },
    }
    deepStrictEqual(entityOps(ent), ['load'])
    deepStrictEqual(entityOps({ ...ent, op: { ...ent.op, list: { points: [pt('/signal/strong', 'strong')] } } }),
      ['load'])
  })

  test('an op whose every plain route answers bytes gets no plain example', () => {
    const bytes = { ...pt('/artwork/{id}'), rs: { kind: 'raw', media: 'image/png', binary: true } }
    const audio = { ...pt('/episode/{id}/audio', 'audio'), rs: { kind: 'raw', media: 'audio/wav', binary: true } }
    strictEqual(opNeedsHandle({ points: [bytes] }), true)
    strictEqual(opNeedsHandle({ points: [bytes, pt('/artwork/{id}/meta')] }), false)
    strictEqual(opNeedsHandle({ points: [audio, pt('/episode/{id}')] }), false)
    strictEqual(opNeedsHandle({ points: [] }), false)
    strictEqual(opNeedsHandle({}), false)
    const ent = {
      name: 'artwork',
      op: { load: { points: [bytes] }, list: { points: [pt('/artwork')] } },
    }
    deepStrictEqual(entityOps(ent), ['list'])
  })

  test('an operation outside the six the targets generate is in neither list', () => {
    const ent = {
      name: 'report', active: true,
      op: { generate: { points: [pt('/report/generate')] }, load: { points: [pt('/report/{id}')] } },
    }
    deepStrictEqual(entityOps(ent), ['load'])
    deepStrictEqual(introOps({ main: { kit: { entity: { report: ent } } } }), ['load'])
  })
})


test('entityPath gives an entity\'s own endpoint, and an action\'s only where it has no other', () => {
  const found = { o: '/pet/findByStatus', q: { $action: 'find_by_status' } }
  const own = { o: '/pet/{petId}', q: { exist: ['id'] } }
  const op = (...points: any[]) => ({ points })
  strictEqual(entityPath({ op: { list: op(found), load: op(own) } }), '/pet/{petId}')
  strictEqual(entityPath({ op: { list: op(found, { o: '/pet' }), load: op(own) } }), '/pet')
  strictEqual(entityPath({ op: { list: op({ ...own, a: false }), create: op(found) } }), '/pet/findByStatus')
  strictEqual(entityPath({}), '')
})


// Once the first one listed, so that a league's was that of a team's leagues.
test('entityPath and ownRoute give the endpoint that a plain call takes, wherever it is listed', () => {
  const at = (o: string) => ({ o, s: o.split('/').slice(1).map((part) =>
    part.startsWith('{') ? { var: part.slice(1, -1) } : { lit: part }) })
  const op = (...paths: string[]) => ({ points: paths.map(at) })
  const list = op('/teams/{team_id}/leagues', '/leagues')
  strictEqual(entityPath({ op: { list, load: op('/leagues/{id}') } }), '/leagues')
  strictEqual(ownRoute(list, 'list').o, '/leagues')
  strictEqual(ownRoute(op('/pets/{id}', '/pets'), 'create').o, '/pets')
  strictEqual(ownRoute(op('/pets', '/pets/{id}'), 'update').o, '/pets/{id}')
  strictEqual(ownRoute({ points: [{ ...at('/pets/find'), q: { $action: 'find' } }] }, 'list').o, '/pets/find')
  strictEqual(ownRoute(undefined, 'list'), undefined)
})


describe('pickExampleEntity — a call the runtime takes', () => {

  // Same name length and field count, so only reachability separates them.
  const moon = {
    name: 'moon', Name: 'Moon', active: true, fields: { id: { n: 'id' } },
    op: { list: { points: [pt('/planet/{planet_id}/moon')] } },
  }
  const star = {
    name: 'star', Name: 'Star', active: true, fields: { id: { n: 'id' } },
    op: { list: { points: [pt('/star')] } },
  }

  test('a nested list, which a bare example cannot fill, is passed over', () => {
    strictEqual(pickExampleEntity({ moon, star }).entity.name, 'star')
    strictEqual(pickExampleEntity({ star, moon }).entity.name, 'star')
  })

  test('with nothing reachable the median pick still stands', () => {
    strictEqual(pickExampleEntity({ moon }).entity.name, 'moon')
  })
})


describe('guardFlowSteps — a generated flow test makes only calls the runtime takes', () => {

  function model(op: any, step: any[]): any {
    return {
      main: {
        kit: {
          entity: { moon: { name: 'moon', fields: { id: { n: 'id' }, title: { n: 'title' } }, op } },
          flow: { BasicMoonFlow: { entity: 'moon', step } },
        },
      },
    }
  }

  test('a step whose routes all need an action is switched off', () => {
    const m = model({
      list: { points: [pt('/moon/new', 'new'), pt('/moon/old', 'old')] },
      load: { points: [pt('/moon/{id}')] },
    }, [{ o: 'list' }, { o: 'load' }])

    const sink: any[] = []
    const log = { warn: (e: any) => sink.push(e) }
    deepStrictEqual(guardFlowSteps(m, log), [{ flow: 'BasicMoonFlow', step: 0, op: 'list' }])
    deepStrictEqual(m.main.kit.flow.BasicMoonFlow.step.map((s: any) => s.a), [false, undefined])
    strictEqual(sink.length, 1)
    strictEqual(sink[0].point, 'flow-step-unreachable')
  })

  // A file step calls the point its content names, which an action may name.
  test('a file step is reached through the action of its content', () => {
    const op = {
      create: { points: [pt('/moon')] },
      load: { points: [pt('/moon/{id}/art', 'art')] },
      update: { points: [pt('/moon/{id}/art', 'art')] },
    }
    const file = (dir: string) => [{ via: 'slot', action: 'art', dir, content: 'bytes' }]
    const m = model(op, [{ o: 'create' }, { o: 'update', f: file('put') },
      { o: 'load', f: file('get') }, { o: 'load', f: [{ via: 'slot', action: 'other', dir: 'get' }] }])
    m.main.kit.flow = { FileMoonFlow: m.main.kit.flow.BasicMoonFlow }
    deepStrictEqual(guardFlowSteps(m), [{ flow: 'FileMoonFlow', step: 3, op: 'load' }])
    deepStrictEqual(m.main.kit.flow.FileMoonFlow.step.map((s: any) => s.a),
      [undefined, undefined, undefined, false])
  })

  test('a step that fills no route is switched off; one that does is kept', () => {
    const op = { list: { points: [pt('/planet/{planet_id}/moon')] } }
    const m = model(op, [{ o: 'list' }, { o: 'list', m: { planet_id: 'planet01' } }])
    guardFlowSteps(m)
    deepStrictEqual(m.main.kit.flow.BasicMoonFlow.step.map((s: any) => s.a), [false, undefined])
  })

  test('a record an earlier create stored fills a later step', () => {
    const op = {
      create: { points: [pt('/moon')] },
      load: { points: [pt('/moon/{title}/{id}')] },
    }
    const created = model(op, [{ o: 'create' }, { o: 'load' }])
    deepStrictEqual(guardFlowSteps(created), [])

    const bare = model(op, [{ o: 'load' }])
    deepStrictEqual(guardFlowSteps(bare), [{ flow: 'BasicMoonFlow', step: 0, op: 'load' }])

    // A create's record has no id yet, so an {id} route is out of reach.
    const upsert = model({ create: { points: [pt('/moon/{id}')] } }, [{ o: 'create' }])
    deepStrictEqual(guardFlowSteps(upsert), [{ flow: 'BasicMoonFlow', step: 0, op: 'create' }])
  })

  test('a step whose op no generated test calls is switched off and reported', () => {
    const m = model({ command: { points: [pt('/moon')] }, list: { points: [pt('/moon')] } },
      [{ o: 'command' }, { o: 'list' }])
    const sink: any[] = []
    const log = { warn: (e: any) => sink.push(e) }
    deepStrictEqual(guardFlowSteps(m, log), [])
    deepStrictEqual(m.main.kit.flow.BasicMoonFlow.step.map((s: any) => s.a), [false, undefined])
    strictEqual(m.main.kit.flow.BasicMoonFlow.step[0].ungenerated, true)
    strictEqual(sink.length, 1)
    strictEqual(sink[0].point, 'flow-step-ungenerated')
    deepStrictEqual(sink[0].steps, ['BasicMoonFlow.0:command'])
    ok(sink[0].note.includes('create, list, load, update, patch, remove'), sink[0].note)
  })

  test('a patch step is called as an update step is', () => {
    const m = model({ create: { points: [pt('/moon')] }, patch: { points: [pt('/moon/{id}')] } },
      [{ o: 'create' }, { o: 'patch' }])
    const sink: any[] = []
    deepStrictEqual(guardFlowSteps(m, { warn: (e: any) => sink.push(e) }), [])
    deepStrictEqual(m.main.kit.flow.BasicMoonFlow.step.map((s: any) => s.a), [undefined, undefined])
    deepStrictEqual(sink, [])
  })

  test('a check that a record is gone is switched off with the remove it follows', () => {
    const steps = () => [
      { o: 'create', i: { ref: 'moon_ref01' } },
      { o: 'list', v: [{ apply: 'ItemExists', def: { ref: 'moon_ref01' } }] },
      { o: 'remove', i: { ref: 'moon_ref01', suffix: '_rm0' } },
      { o: 'list', v: [{ apply: 'ItemNotExists', def: { ref: 'moon_ref01' } }] },
    ]
    const op = (remove: string) => ({
      create: { points: [pt('/moon')] },
      list: { points: [pt('/moon')] },
      remove: { points: [pt(remove)] },
    })

    // The remove needs a crater the created record does not name.
    const nested = model(op('/moon/{id}/crater/{uid}'), steps())
    deepStrictEqual(guardFlowSteps(nested), [
      { flow: 'BasicMoonFlow', step: 2, op: 'remove' },
      { flow: 'BasicMoonFlow', step: 3, op: 'list' },
    ])
    const step = nested.main.kit.flow.BasicMoonFlow.step
    deepStrictEqual(step.map((s: any) => s.a), [undefined, undefined, false, false])
    // The live harness still runs both, where it can resolve the crater.
    deepStrictEqual(step.map((s: any) => s.unreachable), [undefined, undefined, true, true])

    const own = model(op('/moon/{id}'), steps())
    deepStrictEqual(guardFlowSteps(own), [])
  })

  test('a step already off is left alone', () => {
    const m = model({ list: { points: [pt('/a', 'x'), pt('/b', 'y')] } }, [{ o: 'list', a: false }])
    deepStrictEqual(guardFlowSteps(m), [])
    deepStrictEqual(guardFlowSteps({}), [])
  })

  test('a step on an op the entity lacks is switched off, for the live harness to report', () => {
    const m = model({ remove: { points: [pt('/moon')] } },
      [{ o: 'create', i: { ref: 'moon_ref01' } }, { o: 'remove', i: { ref: 'moon_ref01' } }])
    deepStrictEqual(guardFlowSteps(m), [{ flow: 'BasicMoonFlow', step: 0, op: 'create' }])
    const step = m.main.kit.flow.BasicMoonFlow.step
    deepStrictEqual(step.map((s: any) => [s.a, s.unreachable]), [[false, true], [undefined, undefined]])
  })
})


describe('fillFileSteps — a file step gives what its endpoint requires', () => {
  const header = (n: string, or: string) => ({ k: 'header', n, or, r: true, t: '`$STRING`' })
  const at = (action?: string, ...args: any[]) => {
    const point = pt('/moon/{id}' + (null == action ? '' : '/' + action), action)
    return { ...point, g: { header: args }, q: { ...point.q, exist: ['id', ...args.map((it) => it.n)] } }
  }
  const tag = header('if_match', 'If-Match')
  const put = (seed: number, more: any = {}) =>
    ({ via: 'slot', action: 'art', dir: 'put', content: 'bytes', size: 8, seed, ...more })
  const get = (seed: number) => ({ via: 'slot', action: 'art', dir: 'get', content: 'bytes', size: 8, seed })
  const { size: _size, seed: _seed, ...UNCOMPARED } = get(0)

  const untagged = (kit: any, mark = 'untagged') => {
    const said: any[] = []
    const left = warnLeftWrites({ main: { kit } }, { warn: (entry: any) => said.push(entry) })
    deepStrictEqual(said.map((entry) => [entry.point, entry.steps]), 0 < left.length ? [['flow-step-' + mark, left]] : [])
    return left
  }

  const filled = (update: any, step: any[], active = true, left: string[] = []): any[] => {
    const basic = { entity: 'moon', kind: 'basic', active: true, step: [{ o: 'create' }] }
    const kit = {
      entity: { moon: { name: 'moon', op: { load: { points: [at('art')] }, update: { points: [update] } } } },
      flow: { BasicMoonFlow: basic, FileMoonFlow: { entity: 'moon', kind: 'file', active: true, step } },
    }
    fillFileSteps(kit)
    const once = JSON.stringify(kit)
    fillFileSteps(kit)
    strictEqual(JSON.stringify(kit), once, 'a second pass')
    deepStrictEqual([kit.flow.BasicMoonFlow.active, kit.flow.FileMoonFlow.active], [true, active])
    deepStrictEqual(untagged(kit), left)
    return kit.flow.FileMoonFlow.step
  }
  const own = (o: string, ...f: any[]) => ({ o, m: { id: 'moon01' }, f })

  test('If-Match takes `*` where the flow stored the file before, any other argument a name', () => {
    const steps = filled(at('art', tag, header('trace', 'X-Trace')), [
      { o: 'create', f: [put(1, { via: 'field', action: '', field: 'art' })] },
      own('load', get(1)), own('update', put(2)), own('load', get(2)),
    ])
    deepStrictEqual(steps.map((step) => step.a), [undefined, undefined, undefined, undefined])
    deepStrictEqual(steps[2].m, { id: 'moon01', if_match: '*', trace: 'trace01' })
    deepStrictEqual([steps[1].f, steps[3].f], [[get(1)], [get(2)]])
  })

  test('the first write of a file is left out, and the read after it compares nothing', () => {
    const steps = filled(at('art', tag), [{ o: 'create' }, own('update', put(1)), own('load', get(1))], true,
      ['FileMoonFlow#1 (update)'])
    deepStrictEqual(steps.map((step) => step.a), [undefined, false, undefined])
    deepStrictEqual(steps[2].f, [UNCOMPARED])

    const plain = filled(at('art'), [{ o: 'create' }, own('update', put(1)), own('load', get(1))])
    deepStrictEqual(plain, [{ o: 'create' }, own('update', put(1)), own('load', get(1))])
  })

  test('a flow left with nothing to move is off', () => {
    filled(at('art', tag), [{ o: 'create' }, own('update', put(1)), { o: 'remove' }], false,
      ['FileMoonFlow#1 (update)'])
    filled(at('art'), [{ ...own('update', put(1)), a: false }], false)
    filled(at('art'), [{ o: 'create' }, own('update', put(1)), { o: 'remove' }])
  })

  test('a file sent in a field goes to the record, which is there', () => {
    const field = put(1, { via: 'field', action: '', field: 'art' })
    const steps = filled(at(undefined, tag), [{ o: 'create' }, own('update', field), own('load', get(1))])
    deepStrictEqual(steps[1], { ...own('update', field), m: { id: 'moon01', if_match: '*' } })
    deepStrictEqual(steps[2].f, [get(1)])
  })

  const query = (n: string) => ({ k: 'query', n, r: true, t: '`$STRING`' })
  const whole = (path: string, exist: string[], ...args: any[]) => ({
    ...pt(path), g: { query: args.filter((it) => 'query' === it.k), header: args.filter((it) => 'header' === it.k) },
    q: { exist },
  })
  const flowOf = (op: any, step: any[], fields: string[] = []) => {
    const kit = {
      entity: { moon: { name: 'moon', op, fields: Object.fromEntries(fields.map((n) => [n, { n }])) } },
      flow: { FileMoonFlow: { entity: 'moon', kind: 'file', active: true, step } },
    }
    fillFileSteps(kit)
    const once = JSON.stringify(kit)
    fillFileSteps(kit)
    strictEqual(JSON.stringify(kit), once, 'a second pass')
    return kit
  }
  const body = (seed: number) => put(seed, { via: 'body', action: '' })

  test('the create and the remove give what their endpoints require too', () => {
    const key = header('api_key', 'X-Api-Key')
    const kit = flowOf({
      create: { points: [whole('/moon', ['api_key', 'part', 'kind'], key, query('part'), query('kind')),
        { ...whole('/moon/import', ['size'], query('size')), q: { $action: 'import', exist: ['size'] } }] },
      update: { points: [whole('/moon', ['part', 'kind'], query('part'), query('kind'))] },
      remove: { points: [whole('/moon', ['api_key', 'id'], key, query('id'))] },
    }, [
      { o: 'create', f: [body(1)] },
      { o: 'create', m: {}, f: [put(2, { via: 'field', action: 'import', field: 'art' })] },
      { o: 'create', m: { part: 'mine01' }, f: [body(3)] },
      { o: 'update', f: [body(4)] }, { o: 'remove', m: {} },
    ], ['kind'])
    deepStrictEqual(kit.flow.FileMoonFlow.step.map((step) => [step.o, step.a, step.m]), [
      ['create', undefined, { api_key: 'api_key01', part: 'part01' }],
      ['create', undefined, { size: 'size01' }],
      ['create', undefined, { api_key: 'api_key01', part: 'mine01' }],
      ['update', undefined, { part: 'mine01' }],
      ['remove', undefined, { api_key: 'api_key01', id: 'moon01' }],
    ])
    deepStrictEqual(untagged(kit), [])
  })

  test('a write that finds its record by what no step stored is left out by name', () => {
    const op = {
      create: { points: [whole('/moon', [])] },
      update: { points: [whole('/moon', ['part', 'kind'], query('part'), query('kind'))] },
    }
    const kit = flowOf(op, [{ o: 'create', f: [body(1)] }, { o: 'update', f: [body(2)] }], ['kind'])
    deepStrictEqual(kit.flow.FileMoonFlow.step.map((step) => step.a), [undefined, false])
    strictEqual(kit.flow.FileMoonFlow.active, true)
    deepStrictEqual(untagged(kit, 'unheld'), ['FileMoonFlow#1 (update)'])
    deepStrictEqual(leftWrites(kit.flow.FileMoonFlow),
      ['update left out: its endpoint finds the record by part, which no step before stores'])

    const text = flowOf(op, [{ o: 'create', f: [body(1)] }, { o: 'update', f: [{ ...body(2), content: 'text' }] }])
    deepStrictEqual(leftWrites(text.flow.FileMoonFlow), [])
  })

  test('a field that a write asks for is in the record the flow made', () => {
    const op = {
      create: { points: [whole('/moon', []),
        { ...whole('/moon/import', ['size', 'title'], query('size'), query('title')),
          q: { $action: 'import', exist: ['size', 'title'] } }] },
      update: { points: [whole('/moon', ['kind'], query('kind'))] },
    }
    const file = put(1, { via: 'field', action: 'import', field: 'art' })
    const made = flowOf(op, [{ o: 'create', f: [file] }, { o: 'update', f: [body(2)] }], ['id', 'kind', 'title'])
    deepStrictEqual((made.flow.FileMoonFlow as any).asked, { title: 'title01', kind: 'kind01' })
    deepStrictEqual(made.flow.FileMoonFlow.step.map((step) => [step.a, step.m]),
      [[undefined, { size: 'size01' }], [undefined, undefined]])

    // No step made the record, so it has the fixture's value and not the call's.
    const found = flowOf(op, [{ o: 'update', f: [body(1)] }, { o: 'load', f: [get(0)] }], ['id', 'kind', 'title'])
    strictEqual((found.flow.FileMoonFlow as any).asked, undefined)
    deepStrictEqual(untagged(found, 'unheld'), ['FileMoonFlow#0 (update)'])
    deepStrictEqual(found.flow.FileMoonFlow.step[0].m, { kind: 'kind01' })
  })

  test('a step is completed from the endpoint that moves its file, beside the record\'s own', () => {
    const record = whole('/moon/{id}', ['id'])
    const chart = whole('/moon/{id}/chart/{format}', ['format', 'id'])
    const raw = { kind: 'raw', media: 'image/png', binary: true }
    const json = { kind: 'json', media: 'application/json' }
    const form = { kind: 'multipart', fields: [{ name: 'art', binary: true }] }
    const plain = { via: 'slot', action: '', dir: 'get', content: 'bytes', size: 8, seed: 1 }
    const kit = flowOf({
      create: { points: [whole('/moon', [])] },
      load: { points: [{ ...chart, rs: raw }, { ...record, rs: json }] },
      update: { points: [{ ...record, rb: json }, { ...chart, rb: raw }] },
      patch: { points: [{ ...record, rb: json }, { ...chart, rb: form }] },
    }, [{ o: 'create' },
      ...[['update', { ...plain, dir: 'put' }], ['load', plain], ['patch', put(2, { via: 'field', action: '', field: 'art' })]]
        .map(([o, file]) => ({ o, m: { id: 'moon01' }, f: [file] })),
    ])
    deepStrictEqual(kit.flow.FileMoonFlow.step.slice(1).map((step) => [step.o, step.a, step.m]),
      ['update', 'load', 'patch'].map((o) => [o, undefined, { id: 'moon01', format: 'format01' }]))
  })

  test('a read whose path names no record compares nothing', () => {
    const read = { via: 'slot', action: 'art', dir: 'get', content: 'bytes', size: 8, seed: 1 }
    const steps = (path: string) => flowOf({
      create: { points: [whole('/moon', [])] },
      load: { points: [{ ...whole(path, []), q: { $action: 'art', exist: [] } }] },
    }, [{ o: 'create', f: [put(1, { via: 'field', action: '', field: 'art' })] },
      { o: 'load', m: { id: 'moon01', planet: 'planet01' }, f: [read] }]).flow.FileMoonFlow.step
    deepStrictEqual(steps('/moon/art')[1].f, [{ via: 'slot', action: 'art', dir: 'get', content: 'bytes', first: true }])
    for (const path of ['/moon/{id}/art', '/planet/{planet}/art']) {
      deepStrictEqual(steps(path)[1].f, [read], path)
    }
  })
})


describe('pointPlaceholders — every parameter a point\'s URL needs', () => {

  test('a whole segment and a placeholder inside a literal one', () => {
    const point = {
      s: [{ lit: 'projects' }, { var: 'project_id' }, { lit: '@v' }, { lit: '{module_version}.mod' },
        { lit: '(*path/){file_name}' }, { lit: '*module_name' }],
    }
    deepStrictEqual(pointPlaceholders(point), ['project_id', 'module_version', 'file_name'])
    deepStrictEqual(pointPlaceholders({ s: [{ lit: 'a' }] }), [])
  })

  test('opReachable needs a placeholder inside a literal segment too', () => {
    const op = { points: [{ s: [{ lit: 'go' }, { lit: '{version}.mod' }], q: { exist: [] } }] }
    strictEqual(opReachable(op, []), false)
    strictEqual(opReachable(op, ['version']), true)
  })
})


// An op no bundled target generates, on routes of its own.
function extraOpModel(): any {
  return {
    main: {
      kit: {
        entity: {
          workflow: {
            name: 'workflow',
            op: {
              update: { name: 'update', points: [{ m: 'PUT', o: '/v2/workflows/{workflowId}' }] },
              copy: { name: 'copy', points: [{ m: 'POST', o: '/v2/workflows/{workflowId}/copy' }] },
            },
          },
          project: {
            name: 'project',
            op: {
              load: { name: 'load', points: [{ m: 'GET', o: '/projects/{id}' }] },
              copy: {
                name: 'copy', points: [
                  { m: 'POST', o: '/projects/{project_id}/copy' },
                  { m: 'POST', o: '/projects/{project_id}/off', a: false },
                ],
              },
            },
          },
          archived: {
            name: 'archived', active: false,
            op: { copy: { name: 'copy', points: [{ m: 'POST', o: '/archived/{id}/copy' }] } },
          },
          planet: {
            name: 'planet',
            op: {
              list: { name: 'list', points: [{ m: 'GET', o: '/planet' }] },
              copy: { name: 'copy', active: false, points: [{ m: 'POST', o: '/planet/{id}/copy' }] },
            },
          },
          ambient: { name: 'ambient' },
        },
      },
    },
  }
}


describe('ungeneratedOps — operations the bundled targets do not generate', () => {

  test('names each active op outside the six, with its active points', () => {
    deepStrictEqual(ungeneratedOps(extraOpModel()), [
      { entity: 'project', op: 'copy', points: ['POST /projects/{project_id}/copy'] },
      { entity: 'workflow', op: 'copy', points: ['POST /v2/workflows/{workflowId}/copy'] },
    ])
  })

  // Novu keeps its PUT as update and its PATCH as patch: both are generated.
  test('a patch beside an update is generated, so it is not reported', () => {
    const model = extraOpModel()
    model.main.kit.entity.workflow.op.patch =
      { name: 'patch', points: [{ m: 'PATCH', o: '/v2/workflows/{workflowId}' }] }
    deepStrictEqual(ungeneratedOps(model).map((d: any) => d.entity + '.' + d.op),
      ['project.copy', 'workflow.copy'])
  })

  test('an inactive entity or op is switched off, not dropped', () => {
    const found = ungeneratedOps(extraOpModel()).map((d: any) => d.entity)
    ok(!found.includes('archived'), 'inactive entity reported')
    ok(!found.includes('planet'), 'inactive op reported')
  })

  test('a model without entities reports nothing', () => {
    deepStrictEqual(ungeneratedOps({}), [])
    deepStrictEqual(ungeneratedOps({ main: { kit: { entity: {} } } }), [])
  })

  test('warns once, listing every entity and op', () => {
    const warns: any[] = []
    const dropped = warnUngeneratedOps(extraOpModel(),
      { warn: (e: any) => warns.push(e) }, BUNDLED_ONLY)

    strictEqual(dropped.length, 2)
    strictEqual(warns.length, 1)
    strictEqual(warns[0].point, 'entity-op-ungenerated')
    for (const part of [
      'the bundled targets do not generate',
      'project.copy (POST /projects/{project_id}/copy)',
      'workflow.copy (POST /v2/workflows/{workflowId}/copy)',
      'list, load, create, update, patch and remove',
      '.sdk/model/guide/guide.aontu',
      'op: <name>: active: false',
    ]) {
      ok(warns[0].note.includes(part), 'note names ' + part + ': ' + warns[0].note)
    }
    ok(!warns[0].note.includes('no target'), warns[0].note)
  })

  test('stays quiet when every op is generated', () => {
    const warns: any[] = []
    const model = extraOpModel()
    delete model.main.kit.entity.workflow.op.copy
    delete model.main.kit.entity.project.op.copy
    deepStrictEqual(warnUngeneratedOps(model,
      { warn: (e: any) => warns.push(e) }, BUNDLED_ONLY), [])
    strictEqual(warns.length, 0)
  })

  // A target from another package may generate the op, so the warning must
  // not say the op is out of reach, nor advise switching it off for all.
  test('a target from another package is named outside the claim', () => {
    const warns: any[] = []
    const dropped = warnUngeneratedOps(extraOpModel(),
      { warn: (e: any) => warns.push(e) }, MIXED)

    strictEqual(dropped.length, 2)
    strictEqual(warns.length, 1)
    deepStrictEqual(warns[0].bundled, ['go', 'ts'])
    deepStrictEqual(warns[0].external, MIXED.external)
    const note = warns[0].note
    for (const part of [
      'the bundled targets (go, ts) do not generate',
      'so their SDKs have no method for them',
      'workflow.copy (POST /v2/workflows/{workflowId}/copy)',
      'dart from node_modules/@voxgig/sdkgen-langpack/.sdk',
    ]) {
      ok(note.includes(part), 'note names ' + part + ': ' + note)
    }
    for (const claim of ['no target', 'the SDK has no method', 'active: false']) {
      ok(!note.includes(claim), 'note claims ' + claim + ': ' + note)
    }
  })

  test('says nothing when no bundled target is generated', () => {
    const warns: any[] = []
    const external = { bundled: [], external: MIXED.external, owned: [] }
    deepStrictEqual(warnUngeneratedOps(extraOpModel(),
      { warn: (e: any) => warns.push(e) }, external), [])
    deepStrictEqual(warnUngeneratedOps(extraOpModel(),
      { warn: (e: any) => warns.push(e) }, { bundled: [], external: [], owned: [] }), [])
    strictEqual(warns.length, 0)
  })
})


const BUNDLED_ONLY = { bundled: ['go', 'ts'], external: [], owned: [] }

const MIXED = {
  bundled: ['go', 'ts'],
  external: [{ name: 'dart', from: 'node_modules/@voxgig/sdkgen-langpack/.sdk' }],
  owned: [],
}


// Every form of provenance a target's model file can carry: stamped by an add
// from the bundled scaffold (plain and aliased), the raw scaffold placeholder,
// none at all (a copy predating provenance), another package, a project-local
// package, and a checkout named by an absolute path.
function provenanceModel(checkout: string): any {
  const scaffold = { base: BUNDLED, package: '@voxgig/sdkgen' }
  return {
    main: {
      kit: {
        target: {
          go: { ...scaffold, origname: 'go' },
          go2: { ...scaffold, origname: 'go' },
          ts: { base: 'BASE' },
          js: {},
          rb: { ...scaffold, origname: 'rb', active: false },
          dart: {
            base: 'node_modules/@voxgig/sdkgen-langpack/.sdk', origname: 'dart',
            package: '@voxgig/sdkgen-langpack',
          },
          bash: { base: '../acme/.sdk', origname: 'bash' },
          py: { base: checkout, origname: 'py', package: '@voxgig/sdkgen' },
        },
      },
    },
  }
}


describe('targetOrigins — which targets the ungenerated-op warning speaks for', () => {

  test('splits the active targets by where their provenance leads', () => {
    deepStrictEqual(targetOrigins(provenanceModel('/elsewhere/sdkgen/ts/project/.sdk')), {
      bundled: ['go', 'go2', 'js', 'ts'],
      external: [
        { name: 'bash', from: '../acme/.sdk' },
        { name: 'dart', from: 'node_modules/@voxgig/sdkgen-langpack/.sdk' },
        { name: 'py', from: '/elsewhere/sdkgen/ts/project/.sdk' },
      ],
      owned: [],
    })
    deepStrictEqual(targetOrigins({}), { bundled: [], external: [], owned: [] })
  })

  // The same answer resolveSource gives when the next add re-resolves each
  // bare name from its recorded provenance, so the two cannot drift apart.
  test('agrees with resolveSource on every recorded form', () => {
    const tmp = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-origins-'))
    try {
      const root = Path.join(tmp, 'project')
      const checkout = Path.join(tmp, 'checkout', 'ts', 'project', '.sdk')
      for (const dir of [
        BUNDLED, 'node_modules/@voxgig/sdkgen-langpack/.sdk', '../acme/.sdk',
      ]) {
        Fs.mkdirSync(Path.join(root, dir), { recursive: true })
      }
      Fs.mkdirSync(checkout, { recursive: true })

      const model = provenanceModel(checkout)
      const ctx$ = { model, folder: root, fs: () => Fs, log: makeQuietLog() }
      const bundled = Path.normalize(Path.join(root, BUNDLED))
      const targets = model.main.kit.target

      let seen = 0
      for (const name of Object.keys(targets)) {
        const resolved = resolveSource(name, 'target', ctx$).folder === bundled
        strictEqual(resolvesBundled(targets[name], name), resolved, name)
        seen += resolved ? 1 : 0
      }
      strictEqual(seen, 5, 'every bundled form resolves to the scaffold')
    }
    finally {
      Fs.rmSync(tmp, { recursive: true, force: true })
    }
  })

  test('classes the generation fixture by the provenance target add records', () => {
    const model = makeStampedModel(['go', 'ts'])
    const go = model.main.kit.target.go
    deepStrictEqual([go.base, go.package], [BUNDLED, '@voxgig/sdkgen'])
    strictEqual(model.main.kit.target.bash.base, '')

    const { bundled } = targetOrigins(model)
    ok(bundled.includes('go') && bundled.includes('ts'), JSON.stringify(bundled))
  })

  test('names a project-owned target apart from the bundled ones', () => {
    deepStrictEqual(targetOrigins(makeStampedModel(['go'])), { bundled: ['go'], external: [], owned: ['bash'] })

    const warns: any[] = []
    warnUngeneratedOps(extraOpModel(), { warn: (e: any) => warns.push(e) },
      { bundled: ['go'], external: [], owned: ['bash'] })
    deepStrictEqual([warns[0].bundled, warns[0].owned], [['go'], ['bash']])
    ok(warns[0].note.includes('the bundled targets (go) do not generate'), warns[0].note)
    ok(warns[0].note.includes("not judged here: bash (the project's own)"), warns[0].note)
    ok(!/the SDK has no method|active: false/.test(warns[0].note), warns[0].note)
  })
})


describe('entityIdField', () => {

  function child(op: any) {
    return {
      name: 'permission',
      id: { field: 'id', name: 'id' },
      fields: { id: { n: 'id', t: '`$STRING`', r: false } },
      op,
    }
  }

  const removePoint = {
    points: [{ g: { params: [
      { k: 'param', n: 'database_id', t: '`$STRING`', r: true },
      { k: 'param', n: 'id', t: '`$STRING`', r: true },
    ] } }],
  }

  test('an entity with no load takes its id from its remove route', () => {
    strictEqual(entityIdField(child({ remove: removePoint })), 'id')
  })

  test('a load whose match has no id still has none', () => {
    const load = { points: [{ g: { query: [{ k: 'query', n: 'country', t: '`$STRING`', r: true }] } }] }
    strictEqual(entityIdField(child({ load, remove: removePoint })), null)
  })

  test('an entity with neither load nor remove has none', () => {
    strictEqual(entityIdField(child({ create: {} })), null)
  })
})

function makeQuietLog(): any {
  const noop = () => { }
  return { info: noop, warn: noop, debug: noop, error: noop }
}


describe('entitySlots: the bytes of an entity, by action', () => {
  const BIN = (media: string) => ({ kind: 'raw', media, binary: true })
  const pt = (extra: any, action?: string) => ({
    ...(null == action ? {} : { q: { $action: action } }), ...extra })

  test('a binary read and write share the slot of their action; text is not a slot', () => {
    deepStrictEqual(entitySlots({
      op: {
        load: { name: 'load', points: [pt({}), pt({ rs: BIN('audio/wav') }, 'audio'),
          pt({ rs: { kind: 'raw', media: 'text/vtt' } }, 'transcript')] },
        update: { name: 'update', points: [pt({ rb: BIN('audio/wav') }, 'audio'),
          pt({ rb: { kind: 'raw', media: 'text/vtt' } }, 'transcript')] },
        create: { name: 'create', points: [pt({ rb: BIN('image/png') }, 'cover')] },
      },
    }), [
      { name: 'audio', action: 'audio', read: 'load', write: 'update' },
      { name: 'cover', action: 'cover', write: 'create' },
    ])
  })

  test('an entity whose plain load answers bytes owns the unnamed slot', () => {
    deepStrictEqual(entitySlots({
      op: {
        load: { name: 'load', points: [pt({ rs: BIN('image/png') })] },
        update: { name: 'update', points: [pt({ rb: BIN('image/png') })] },
        create: { name: 'create', points: [pt({ rb: BIN('image/png') })] },
      },
    }), [{ name: '', action: '', read: 'load', write: 'update' }])
  })

  test('a plain binary write alone is no slot, and an inactive point counts for nothing', () => {
    deepStrictEqual(entitySlots({
      op: {
        update: { name: 'update', points: [pt({ rb: BIN('application/offset+octet-stream') })] },
        load: { name: 'load', points: [pt({ rs: BIN('audio/wav'), a: false }, 'audio')] },
      },
    }), [])
    deepStrictEqual(entitySlots({}), [])
  })
})


describe('entitySlots: the files of an entity that an answer hands out links to', () => {
  const BIN = { kind: 'raw', media: 'audio/wav', binary: true }
  const link = (slot: string, dir: string, more: any = {}) => ({ url: 'url', slot, dir, ...more })
  const pt = (action: string | null, links: any, extra: any = {}) => ({
    ...(null == action ? {} : { q: { $action: action } }), bn: { link: links }, ...extra })
  const entity = (op: Record<string, any[]>): any =>
    ({ op: Object.fromEntries(Object.entries(op).map(([name, points]) => [name, { name, points }])) })
  const both = { links: ['read', 'write'] } as const
  const slot = (ent: any, name: string) => entitySlots(ent, both).find((one: any) => name === one.name)!

  test('they are slots only for a target that asks for them, in the ways it asks for', () => {
    const ent = entity({ load: [pt(null, [link('cover', 'read')])], create: [pt('send', [link('audio', 'write')])] })
    deepStrictEqual(entitySlots(ent), [])
    deepStrictEqual(entitySlots(ent, { links: ['read'] }),
      [{ name: 'cover', action: 'cover', link: { read: { op: 'load', action: '' } } }])
    deepStrictEqual(entitySlots(ent, both), [
      { name: 'audio', action: 'audio', link: { write: { op: 'create', action: 'send' } } },
      { name: 'cover', action: 'cover', link: { read: { op: 'load', action: '' } } },
    ])
  })

  test('any operation hands one out: an action before a load, a load before a create, a create before the rest', () => {
    const one = (action: string | null) => [pt(action, [link('take', 'read')])]
    const from = (op: Record<string, any[]>) => slot(entity(op), 'take').link!.read
    const op = { list: one(null), update: one(null), load: one(null), create: [...one(null), ...one('ask')] }
    deepStrictEqual(from(op), { op: 'create', action: 'ask' })
    deepStrictEqual(from({ ...op, create: one(null) }), { op: 'load', action: '' })
    deepStrictEqual(from({ ...op, load: [], create: one(null) }), { op: 'create', action: '' })
    deepStrictEqual(from({ update: op.update, list: op.list }), { op: 'list', action: '' })
  })

  test('the unnamed slot takes one, and a slot that an operation moves keeps it, with the bound on its write', () => {
    const ent = entity({
      load: [pt(null, [link('', 'read')]), pt('audio', undefined, { rs: BIN })],
      update: [pt('audio', undefined, { rb: BIN, bn: { max: 900 } }), pt('audio', undefined, { rb: BIN, bn: { max: 500 } })],
      create: [pt('audio_link', [link('audio', 'write'), link('audio', 'read')])],
    })
    deepStrictEqual(entitySlots(ent, both), [
      { name: '', action: '', link: { read: { op: 'load', action: '' } } },
      { name: 'audio', action: 'audio', read: 'load', write: 'update', max: 500, link: {
        write: { op: 'create', action: 'audio_link' }, read: { op: 'create', action: 'audio_link' } } },
    ])
    const [point] = ent.op.create.points
    deepStrictEqual(slotCall(ent, slot(ent, 'audio'), 'write'), { op: 'update', points: ent.op.update.points })
    deepStrictEqual(slotCall(ent, slot(ent, ''), 'read'), { op: 'load', points: [ent.op.load.points[0]] })
    deepStrictEqual(handlePoints(ent, both),
      [ent.op.load.points[0], ent.op.load.points[1], point, ...ent.op.update.points, point])
  })

  test('a link that takes a file in appends, one with no place or way, and one switched off are none', () => {
    const ent = entity({ load: [
      pt('a', [link('a', 'read')], { a: false }), pt('b', [link('b', 'write', { session: 'tus' })]),
      pt('c', [{ slot: 'c', dir: 'read' }, link('c', 'both'), { url: 'url', dir: 'read' }]), pt('d', 'url'),
    ], update: [pt('e', [link('e', 'read')])] })
    ent.op.update.active = false
    deepStrictEqual(entitySlots(ent, both), [])
  })

  test('a write link that opens an upload session is one where its dialect is asked for, behind one to the file', () => {
    const opens = (session: string, more: any = {}) => link('take', 'write', { session, ...more })
    const asks = { ...both, sessions: ['graph', 'tus'] }
    const slots = (links: any[], opts: any = asks) => entitySlots(entity({ create: [pt('ask', links)] }), opts)
    const found = (session: string[]) =>
      [{ name: 'take', action: 'take', link: { write: { op: 'create', action: 'ask', session } } }]
    deepStrictEqual(slots([opens('graph')]), found(['graph']))
    deepStrictEqual(slots([opens('graph'), opens('other'), opens('tus'), opens('graph')]), found(['graph', 'tus']))
    for (const [links, opts] of [
      [[opens('google')]], [[opens('other')]], [[opens('')]], [[link('take', 'read', { session: 'graph' })]],
      [[opens('graph')], both], [[opens('graph')], { sessions: ['graph'] }],
      [[opens('graph')], { links: ['read'], sessions: ['graph'] }],
    ] as [any[], any?][]) {
      deepStrictEqual(slots(links, opts), [], JSON.stringify([links, opts]))
    }

    const file = link('take', 'write', { url: 'file_url' })
    deepStrictEqual(slots([opens('tus'), file]), found(['tus']))
    const fact = (ent: any) => linkFact(ent, entitySlots(ent, asks)[0], 'write')
    strictEqual(fact(entity({ create: [pt('ask', [opens('tus'), file])] })), file)
    strictEqual(fact(entity({ create: [pt('ask', [opens('tus')]), pt('ask', [file])] })), file)
    // Whatever operation answers with it: this one writes in no session.
    const far = entity({ create: [pt('ask', [opens('tus')])], list: [pt(null, [file])] })
    deepStrictEqual(entitySlots(far, asks), entitySlots(far, both))
    deepStrictEqual([entitySlots(far, asks)[0].link, fact(far)], [{ write: { op: 'list', action: '' } }, file])
  })

  test('the write that a session goes beside keeps its bound, and the operation that opens one its arguments', () => {
    const arg = (n: string) => ({ k: 'param', n, or: n, r: true, t: '`$STRING`' })
    const opens = pt('ask', [link('take', 'write', { session: 'graph' })], { g: { params: [arg('id')] } })
    const ent = entity({ create: [opens], update: [pt('take', undefined, { rb: BIN, bn: { max: 900 } })] })
    const [one] = entitySlots(ent, { ...both, sessions: ['graph'] })
    deepStrictEqual(one, { name: 'take', action: 'take', write: 'update', max: 900,
      link: { write: { op: 'create', action: 'ask', session: ['graph'] } } })
    deepStrictEqual(slotCall(ent, one, 'write'), { op: 'update', points: ent.op.update.points })
    deepStrictEqual(slotCall(ent, { ...one, write: undefined }, 'write'), { op: 'create', points: [opens] })
    deepStrictEqual(slotMatchItems(ent, { ...one, write: undefined }, 'write').map((it: any) => it.name), ['id'])
  })

  test('a target speaks each dialect that the model has a plugin with a source for there, on or off', () => {
    const plugin = {
      'session-graph': { active: false, def: { go: {}, py: {} } }, 'session-google': { def: { py: {} } },
      'session-tus': { active: true, def: { go: {} } }, other: { def: { go: {} } },
    }
    const spoken = (target: any, model: any = { main: { kit: { feature: { binary: { name: 'binary', plugin } } } } }) =>
      linkedSlotOptions(model, target)
    deepStrictEqual(spoken({ name: 'go' }), { links: ['read', 'write'], sessions: ['tus', 'graph'] })
    deepStrictEqual(spoken({ name: 'go2', origname: 'go' }).sessions, ['tus', 'graph'])
    deepStrictEqual(spoken({ name: 'rb' }).sessions, [])
    deepStrictEqual(spoken({ name: 'go' }, { main: { kit: {} } }).sessions, [])
    // Of these, an entity's own operations can be two.
    deepStrictEqual([...SESSION_DIALECT].filter(([, one]) => one.entity).map(([name]) => name), ['tus', 'ietf'])
    for (const dialect of ['graph', 'google']) {
      strictEqual(entitySession({ session: { dialect, append: 'update' }, op: { update: {} } }), undefined)
    }
  })

  test('its media type is the link\'s, and its codec ships only where it is asked for', () => {
    const ent = entity({ load: [pt('cover_link', [link('cover', 'read', { media: 'image/*' })])] })
    deepStrictEqual(slotMedia(ent, slot(ent, 'cover')), { read: 'image/*' })
    const model = { main: { kit: { entity: { e: { name: 'e', active: true, ...ent } } } } }
    const kept = (opts?: any) => !codecExcludes(model, opts)
      .some((re: RegExp) => re.test('src/utility/codec/HandleCodec.ts'))
    deepStrictEqual([modelCodecs(model).slots, modelCodecs(model, both).slots], [false, true])
    deepStrictEqual([kept(), kept(both)], [false, true])
  })

  test('a link that takes its file in a form needs the encoder of one, where such links are asked for', () => {
    const form = (links: any[], extra: any = {}, opts: any = both) => modelCodecs({ main: { kit: { entity: {
      e: { name: 'e', active: true, ...entity({ update: [pt('send', links, extra)] }) } } } } }, opts).multipart
    const fields = link('take', 'write', { fields: 'fields' })
    const named = link('take', 'write', { send: { file: 'content' } })
    deepStrictEqual([form([fields]), form([named]), form([link('other', 'read'), named])], [true, true, true])
    for (const [links, extra, opts] of [
      [[link('take', 'write', { send: { method: 'POST' } })]], [[link('take', 'read', { fields: 'fields' })]],
      [[link('take', 'write', { fields: 'fields', session: 'tus' })]], [[fields], { a: false }],
      [[link('take', 'write', { fields: 'fields', session: 'tus' })], {}, { ...both, sessions: ['tus'] }],
      [[fields], {}, {}], [[fields], {}, { links: ['read'] }],
    ] as [any[], any?, any?][]) {
      strictEqual(form(links, extra, opts), false, JSON.stringify([links, extra, opts]))
    }
    const model = { main: { kit: { entity: { e: { name: 'e', active: true, ...entity({ update: [pt('send', [fields])] }) } } } } }
    const kept = (opts?: any) => !codecExcludes(model, opts)
      .some((re: RegExp) => re.test('src/utility/codec/MultipartCodec.ts'))
    deepStrictEqual([kept(), kept(both)], [false, true])
  })

  test('its operation takes its own arguments from the match, and what goes in its body as args', () => {
    const arg = (k: string, n: string, r = true) => ({ k, n, or: n, r, t: '`$STRING`' })
    const ent: any = { Name: 'Clip', name: 'clip', id: { field: 'id', name: 'id' },
      fields: { id: { n: 'id', t: '`$STRING`' }, title: { n: 'title', t: '`$STRING`' } },
      ...entity({ update: [pt('export_link', [link('export', 'read')], {
        m: 'POST', o: '/clip/{id}/export', s: [{ lit: 'clip' }, { var: 'id' }, { lit: 'export' }],
        g: { params: [arg('param', 'id')], query: [arg('query', 'size')], header: [arg('header', 'x_region')] },
        q: { $action: 'export_link', exist: ['id', 'size', 'x_region'] }, bf: ['title', 'note'], br: ['title'] })] }) }
    const names = (items: any[]) => items.map((it: any) => it.name)
    const one = slot(ent, 'export')
    deepStrictEqual(names(slotMatchItems(ent, one, 'read')), ['id', 'size', 'x_region'])
    deepStrictEqual(names(slotArgsItems(ent, one, 'read')), ['title'])
    deepStrictEqual(slotArgsItems(ent, { name: 'export', action: 'export', read: 'load' }, 'read'), [])
    deepStrictEqual(names(entityMatchItems(ent, both)), ['id', 'title', 'size', 'x_region'])
    deepStrictEqual(names(entityMatchItems(ent)), ['id', 'title'])
  })
})


describe('the arguments of a call through a binary handle', () => {
  const BIN = { kind: 'raw', media: 'application/zip', binary: true }
  const arg = (k: string, n: string, r: boolean, or: string = n) => ({ k, n, or, r, t: '`$STRING`' })
  const id = arg('param', 'id', true)
  const exist = (...names: string[]) => ({ $action: 'content', exist: names })

  // A slot whose read and whose write each take arguments in every place,
  // beside a plain load and a slot of no argument.
  const ledger = () => ({
    Name: 'Ledger', name: 'ledger', id: { field: 'id', name: 'id' },
    fields: { id: { n: 'id', t: '`$STRING`' }, label: { n: 'label', t: '`$STRING`' } },
    op: {
      load: { name: 'load', points: [
        { g: { params: [id], query: [arg('query', 'fields', false)] }, q: { exist: ['id'] } },
        { g: { params: [id], query: [arg('query', 'page_size', false, 'pageSize'), arg('query', 'path', true)],
          header: [arg('header', 'x_region', true, 'X-Region')], cookie: [arg('cookie', 'theme', false)] },
        q: exist('id', 'path', 'x_region'), rs: BIN },
        { g: { params: [id] }, q: { $action: 'cover', exist: ['id'] }, rs: { ...BIN, media: 'image/png' } },
        { a: false, g: { query: [arg('query', 'old', true)] }, q: exist('old'), rs: BIN },
      ] },
      update: { name: 'update', points: [
        { g: { params: [id], query: [arg('query', 'summary', false)],
          header: [arg('header', 'x_trace', true, 'X-Trace')] }, q: exist('id', 'x_trace'), rb: BIN },
      ] },
    },
  })
  const content = (ent: any) => entitySlots(ent).find((slot: any) => 'content' === slot.name)!
  const names = (items: any[]) => items.map((it: any) => it.name + (it.optional ? '?' : ''))

  test('a slot\'s endpoints are those of its action that move bytes its way', () => {
    const ent = ledger()
    deepStrictEqual(slotPoints(ent, content(ent), 'read'), [ent.op.load.points[1]])
    deepStrictEqual(slotPoints(ent, content(ent), 'write'), [ent.op.update.points[0]])
    deepStrictEqual(slotPoints(ent, { name: 'cover', action: 'cover', read: 'load' }, 'write'), [])
    deepStrictEqual(slotMedia(ent, content(ent)), { read: 'application/zip', write: 'application/zip' })
    deepStrictEqual(handlePoints(ent),
      [ent.op.load.points[1], ent.op.update.points[0], ent.op.load.points[2]])
  })

  test('the match holds each, after the record and the path, by the model\'s name', () => {
    deepStrictEqual(names(entityMatchItems(ledger())),
      ['id', 'label', 'page_size', 'path', 'x_region', 'theme', 'summary', 'x_trace'])
  })

  test('an example gives the match what the slot\'s own endpoint requires', () => {
    const ent = ledger()
    deepStrictEqual(names(slotMatchItems(ent, content(ent), 'read')), ['id', 'path', 'x_region'])
    deepStrictEqual(names(slotMatchItems(ent, content(ent), 'write')), ['id', 'x_trace'])
    deepStrictEqual(names(slotMatchItems(ent, { name: 'cover', action: 'cover', read: 'load' }, 'read')), ['id'])
    deepStrictEqual(names(fileCallItems(ent, 'load')), ['id'])
  })

  test('an example gives If-Match `*`, whatever the model calls it, and any other its own name', () => {
    const ent = ledger()
    const args = [arg('header', 'IF-MATCH', true), arg('header', 'if_range', true, 'If-Range'),
      arg('cookie', 'if_match', true, 'If-Match')]
    ent.op.update.points[0] = { g: { params: [id], header: args.slice(0, 2), cookie: args.slice(2) },
      q: exist('id', ...args.map((it) => it.n)), rb: BIN } as any
    deepStrictEqual(slotMatchItems(ent, content(ent), 'write').map((it: any) => [it.name, fileExampleText(ent, it)]),
      [['id', 'ledger_id'], ['IF-MATCH', '*'], ['if_range', 'if_range'], ['if_match', 'if_match']])
  })

  test('an upload session\'s send takes them too, and its example leaves the path to the record', () => {
    const send = (kind: string, ...args: any[]) =>
      ({ points: [{ g: { params: [id], [kind]: args }, q: { exist: ['id'] } }] })
    const upload: any = {
      Name: 'Upload', name: 'upload', id: { field: 'id', name: 'id' },
      fields: { id: { n: 'id', t: '`$STRING`' } },
      session: { active: true, dialect: 'tus', append: 'update', offset: 'load' },
      op: {
        create: { name: 'create', points: [{ g: { query: [arg('query', 'folder', true)] }, q: {} }] },
        load: { name: 'load', ...send('query', arg('query', 'path', true), arg('query', 'trace', false)) },
        update: { name: 'update', ...send('header', arg('header', 'x_region', true, 'X-Region')) },
      },
    }
    deepStrictEqual(names(entityMatchItems(upload)), ['id', 'path', 'trace', 'x_region'])
    deepStrictEqual(names(sessionMatchItems(upload)), ['path', 'x_region'])
    deepStrictEqual(sessionMatchItems(ledger()), [])

    upload.session.active = false
    deepStrictEqual(names(entityMatchItems(upload)), ['id'])
  })

  test('the example of an upload in parts gives what its operations leave open and its create does not take', () => {
    const entity = (name: string, op: any, more: any = {}): any => ({ Name: name[0].toUpperCase() + name.slice(1), name,
      id: { field: 'id', name: 'id' }, fields: { id: { n: 'id', t: '`$STRING`' } }, ...more,
      op: Object.fromEntries(Object.entries<any>(op).map(([key, point]) => [key, { name: key, points: [point] }])) })
    const upload_id = arg('param', 'upload_id', true)
    const region = arg('header', 'x_region', true)
    const parts: any = {
      upload: entity('upload', {
        create: { g: { query: [arg('query', 'folder', true)] }, q: { exist: ['folder'] }, bf: ['title'] },
        update: { g: { params: [id], query: [arg('query', 'folder', true)], header: [region] },
          q: { exist: ['id', 'folder', 'x_region'] }, bf: ['parts', 'note', 'lang'], br: ['parts', 'note'] },
        remove: { g: { params: [id], header: [arg('header', 'x_reason', true)] }, q: { exist: ['id', 'x_reason'] } },
      }, { session: { active: true, dialect: 'parts',
        part: { entity: 'part', op: 'create', fields: { upload_id: 'id', no: '{number}' } },
        complete: { op: 'update', list: 'parts' }, abort: { op: 'remove' },
        held: { entity: 'part', op: 'list', fields: { upload_id: 'id' } } } }),
      part: entity('part', {
        create: { g: { params: [upload_id, arg('param', 'no', true)], query: [arg('query', 'dry', false)],
          header: [arg('header', 'x_trace', true)] }, q: { exist: ['upload_id', 'no', 'x_trace'] }, rb: BIN },
        list: { g: { params: [upload_id], query: [arg('query', 'view', true)], header: [region] },
          q: { exist: ['upload_id', 'view', 'x_region'] } },
      }),
    }
    deepStrictEqual(names(sessionMatchItems(parts.upload, { parts })), ['x_trace', 'note', 'x_region', 'view'])
    deepStrictEqual(sessionMatchItems(parts.upload), [], 'the entity of a target that sends none')
    parts.part.op.list.active = false
    deepStrictEqual(names(sessionMatchItems(parts.upload, { parts })), ['x_trace', 'note', 'x_region'])
  })
})


describe('an upload in parts, for a target that ships its plugin', () => {
  const arg = (k: string, n: string, r = true, t = '`$STRING`') => ({ k, n, or: n, r, t })
  const pt = (g: any = {}, more: any = {}) => ({ m: 'POST', g, bf: [], ...more })
  const id = arg('param', 'id')
  const RAW = { kind: 'raw', media: 'application/octet-stream', binary: true }
  const link = (dir: string, more: any = {}) => ({ url: 'url', slot: 'chunk', dir, ...more })
  const op = (...points: any[]) => ({ points })
  const field = (n: string, more: any = {}) => ({ n, t: '`$STRING`', ...more })

  // A session that names its own operations, and one that names other entities'.
  const entities = (): any => ({
    folder: { name: 'folder', active: true, id: { name: 'id', field: 'id' },
      fields: { id: field('id'), size: field('size') },
      session: { dialect: 'parts',
        part: { op: 'update', fields: { 'content-range': '{range}', length: '{size}', digest: 'sha={sha1}' } },
        complete: { op: 'create', action: 'commit', fields: { digest: 'sha={sha1}' }, list: 'parts' },
        abort: { op: 'remove' } },
      op: {
        create: op(pt({}, { bf: ['name'] }),
          pt({ params: [id], header: [arg('header', 'digest'), arg('header', 'if_match', false)] },
            { q: { $action: 'commit' }, bf: ['parts'] })),
        load: op(pt({ params: [id] })), remove: op(pt({ params: [id] })),
        update: op(pt({ params: [id], header: [arg('header', 'content-range'), arg('header', 'digest'),
          arg('header', 'length'), arg('header', 'x_off', true), arg('header', 'x_region', false)] },
          { rb: RAW, bn: { max: 900 } })),
      } },
    batch: { name: 'batch', active: true, id: { name: 'id', field: 'id' }, fields: { id: field('id') },
      session: { dialect: 'parts',
        part: { entity: 'chunk', op: 'create', fields: { batch_id: 'id', id: '{number}', at: '{offset}' }, first: 0 },
        complete: { entity: 'film', op: 'create', fields: { batch_id: 'id' }, list: 'parts',
          item: { id: '{number}', tag: 'header:etag' } },
        held: { entity: 'chunk', op: 'list', fields: { batch_id: 'id' } },
        size: { part: 'chunk_size', max: 500 }, slot: { entity: 'film', action: 'reel' } },
      op: { create: op(pt()) } },
    chunk: { name: 'chunk', active: true, fields: { id: field('id', { t: '`$INTEGER`' }), at: field('at') }, op: {
      create: op(pt({ params: [id, arg('param', 'batch_id'), arg('param', 'zone')] },
        { bf: ['at'], bn: { link: [link('read'), link('write')] } })),
      list: op(pt({ params: [arg('param', 'batch_id')], query: [arg('query', 'page', false, '`$INTEGER`')] })),
    } },
    film: { name: 'film', active: true, op: {
      create: op(pt({ params: [arg('param', 'show_id')] }, { bf: ['title'] }),
        pt({ params: [arg('param', 'batch_id')] }, { bf: ['parts'] })),
    } },
  })
  const PLUGIN = { 'session-parts': { active: false, def: { zz: {} } } }
  const model = (entity: any = entities(), plugin: any = PLUGIN, target: any = { zz: { name: 'zz', active: true } }) =>
    ({ main: { kit: { entity, target, feature: { binary: { name: 'binary', plugin } } } } })
  const session = (name: string, of: any = model(), target: any = { name: 'zz' }): any =>
    entitySession(of.main.kit.entity[name], linkedSlotOptions(of, target))

  test('each operation is resolved: its entity, its arguments, and where the bytes go', () => {
    const own = entities()
    own.folder.op.update.points[0].g.header[3].a = false
    deepStrictEqual(session('folder', model(own)), {
      dialect: 'parts',
      part: { op: 'update', args: ['id', 'x_region'],
        fields: { 'content-range': '{range}', length: '{size}', digest: 'sha={sha1}' }, text: ['length'],
        bytes: { kind: 'raw' } },
      complete: { op: 'create', action: 'commit', args: ['id', 'if_match'], fields: { digest: 'sha={sha1}' },
        list: 'parts' },
      abort: { op: 'remove', args: ['id'] },
      size: { max: 900 }, loads: true,
    })
    deepStrictEqual(session('batch'), {
      dialect: 'parts',
      part: { entity: 'chunk', accessor: 'Chunk', op: 'create', args: ['zone'],
        fields: { batch_id: 'id', id: '{number}', at: '{offset}' }, text: ['id', 'at'], first: 0,
        bytes: { kind: 'link', slot: 'chunk' } },
      complete: { entity: 'film', accessor: 'Film', op: 'create', fields: { batch_id: 'id' }, list: 'parts',
        item: { id: '{number}', tag: 'header:etag' } },
      held: { entity: 'chunk', accessor: 'Chunk', op: 'list', args: ['page'], fields: { batch_id: 'id' } },
      size: { part: 'chunk_size', max: 500 }, slot: { entity: 'film', action: 'reel' },
    })
  })

  // apidef gives no value to a name that opening the session requires as well.
  test('what a body requires and nothing gives is the caller\'s, but for its list and its file', () => {
    const args = (name: string, more: any, given: any = {}) => {
      const own = entities()
      const at = 'part' === name ? own.chunk.op.create : own.film.op.create
      Object.assign(at.points.at(-1), more)
      Object.assign(own.batch.session[name].fields, given)
      return session('batch', model(own))[name].args
    }
    deepStrictEqual(args('complete', { br: ['parts', 'title', 'batch_id'] }), ['title'])
    deepStrictEqual(args('complete', { br: ['parts', 'title'] }, { title: 'name' }), undefined)
    for (const br of [undefined, false, []]) {
      deepStrictEqual(args('complete', { br }), undefined)
    }
    deepStrictEqual(args('part', { br: ['at', 'zone', 'kind'] }), ['zone', 'kind'])
    deepStrictEqual(args('part', { rb: { kind: 'multipart', media: 'multipart/form-data', fields: [
      { name: 'data', binary: true, required: true }, { name: 'kind', required: true }, { name: 'note' }] } }),
    ['zone', 'kind'])
  })

  test('a number stays one but for an argument or a field that the model types as text', () => {
    const typed = (t: any, name = 'id') => {
      const own = entities()
      const [point] = own.chunk.op.create.points
      Object.assign('id' === name ? point.g.params[0] : own.chunk.fields.at, { t })
      return session('batch', model(own)).part.text
    }
    deepStrictEqual(typed('`$INTEGER`'), ['at'])
    deepStrictEqual(typed(['`$ONE`', ['`$NULL`', '`$STRING`']]), ['id', 'at'])
    deepStrictEqual(typed('`$NUMBER`', 'at'), ['id'])
    const own = entities()
    own.chunk.fields.at.op = { create: { type: '`$INTEGER`' } }
    deepStrictEqual(session('batch', model(own)).part.text, ['id'])
  })

  test('a part goes in the one file field of a form, and nowhere where nothing takes it', () => {
    const takes = (more: any) => {
      const own = entities()
      own.chunk.op.create = op(pt({ params: [id, arg('param', 'batch_id')] }, { bf: ['at'], ...more }))
      return session('batch', model(own))?.part.bytes
    }
    const form = (...names: string[]) => ({ rb: { kind: 'multipart', media: 'multipart/form-data',
      fields: [{ name: 'note' }, ...names.map((name) => ({ name, binary: true }))] } })
    deepStrictEqual(takes(form('data')), { kind: 'form', field: 'data' })
    for (const more of [{}, form(), form('one', 'two'), { bn: { link: [link('read')] } }, { rb: { ...RAW, binary: false } },
      { bn: { link: [link('write', { session: 'tus' })] } }]) {
      strictEqual(takes(more), undefined, JSON.stringify(more))
    }
  })

  test('one only where a target ships the plugin: elsewhere the entity is an ordinary one', () => {
    const own = model()
    strictEqual(entitySession(own.main.kit.entity.batch), undefined)
    strictEqual(session('batch', own, { name: 'yy' }), undefined)
    strictEqual(session('batch', own, { name: 'z2', origname: 'zz' })?.dialect, 'parts')
    strictEqual(session('batch', model(entities(), {})), undefined)
    deepStrictEqual(linkedSlotOptions(own, { name: 'zz' }).sessions, [])
    ok(!('parts' in linkedSlotOptions(own, { name: 'yy' })))
    own.main.kit.entity.batch.session.active = false
    strictEqual(session('batch', own), undefined)
  })

  test('the match takes what the session leaves to the caller, for each of its operations', () => {
    const own = model()
    const names = (name: string, target: string) =>
      entityMatchItems(own.main.kit.entity[name], linkedSlotOptions(own, { name: target })).map((it: any) => it.name)
    deepStrictEqual(names('batch', 'yy'), ['id'])
    deepStrictEqual(names('batch', 'zz'), ['id', 'zone', 'page'])
    deepStrictEqual(names('folder', 'zz'), ['id', 'size', 'x_off', 'x_region', 'if_match'])
  })

  test('a read takes a part by the link it hands out alone, and never by a body', () => {
    const takes = (more: any) => {
      const own = entities()
      own.chunk.op.load = op(pt({ params: [id, arg('param', 'batch_id')] }, { m: 'GET', ...more }))
      own.batch.session.part = { entity: 'chunk', op: 'load', fields: { batch_id: 'id', id: '{number}' } }
      return session('batch', model(own))?.part
    }
    deepStrictEqual(takes({ bn: { link: [link('read'), link('write')] } }), { entity: 'chunk', accessor: 'Chunk',
      op: 'load', fields: { batch_id: 'id', id: '{number}' }, text: ['id'], bytes: { kind: 'link', slot: 'chunk' } })
    deepStrictEqual(takes({ rb: RAW, bn: { link: [link('write')] } }).bytes, { kind: 'link', slot: 'chunk' })
    for (const more of [{}, { rb: RAW }, { bn: { link: [link('read')] } }]) {
      strictEqual(takes(more), undefined, JSON.stringify(more))
    }
  })

  // One operation takes the file whole at one path, and a part of it at another.
  test('a part goes to the endpoint that takes the most of what the session gives', () => {
    const takes = (fields: any, more: any = {}) => {
      const own = entities()
      const form = { kind: 'multipart', media: 'multipart/form-data', fields: [{ name: 'data', binary: true }] }
      own.folder.session.part = { op: 'update', fields }
      own.folder.op.update = op(pt({ params: [id] }, { rb: RAW, bn: { max: 5 } }),
        pt({ params: [id, arg('param', 'part_number')] }, { rb: form, bn: { max: 7 }, ...more }))
      const { part, size } = session('folder', model(own))
      return [part.bytes, size.max]
    }
    deepStrictEqual(takes({ part_number: '{number}' }), [{ kind: 'form', field: 'data' }, 7])
    deepStrictEqual(takes({ part_number: '{number}', 'x-other': 'size' }), [{ kind: 'form', field: 'data' }, 7])
    deepStrictEqual(takes({ part_number: '{number}' }, { a: false }), [{ kind: 'raw' }, 5])
    deepStrictEqual(takes({}), [{ kind: 'raw' }, 5])
  })

  describe('what the model has switched off', () => {
    const off = (adjust: (own: any) => void, target?: any) => {
      const own = entities()
      own.folder.session.held = { entity: 'chunk', op: 'list', fields: { batch_id: 'id' } }
      adjust(own)
      const of = model(own, PLUGIN, target)
      const said: any[] = []
      warnSessionsOff(of, { warn: (entry: any) => said.push(entry) })
      ok(said.length < 2)
      const ops = (name: string) => ['part', 'complete', 'abort', 'held'].filter((one) => null != session(name, of)?.[one])
      return { folder: ops('folder').join(' '), batch: ops('batch').join(' '), said: said[0]?.sessions, note: said[0]?.note }
    }
    const WHOLE = { folder: 'part complete abort held', batch: 'part complete held', said: undefined, note: undefined }

    test('a part or a completion makes the entity none, which one warning names', () => {
      deepStrictEqual(off(() => { }), WHOLE)
      const part = off((own) => { own.folder.op.update.active = false })
      deepStrictEqual([part.folder, part.batch, part.said],
        ['', WHOLE.batch, [{ entity: 'folder', off: ['folder.update'] }]])
      const complete = off((own) => { own.folder.op.create.points[1].a = false })
      deepStrictEqual([complete.folder, complete.batch, complete.said],
        ['', WHOLE.batch, [{ entity: 'folder', off: ['folder.create:commit'] }]])
      const both = off((own) => { delete own.film; own.folder.op.update.active = false })
      deepStrictEqual([both.folder, both.batch, both.said],
        ['', '', [{ entity: 'batch', off: ['film.create'] }, { entity: 'folder', off: ['folder.update'] }]])
      ok(both.note.includes('batch (film.create); folder (folder.update)'), both.note)
    })

    test('what gives the upload up, or lists its parts, is left out alone and with no warning', () => {
      deepStrictEqual(off((own) => { own.folder.op.remove.active = false }), { ...WHOLE, folder: 'part complete held' })
      deepStrictEqual(off((own) => { delete own.folder.op.remove }), { ...WHOLE, folder: 'part complete held' })
      deepStrictEqual(off((own) => { own.chunk.op.list.active = false }),
        { ...WHOLE, folder: 'part complete abort', batch: 'part complete' })
      deepStrictEqual(off((own) => {
        own.batch.session.held = { entity: 'film', op: 'list' }
        own.film.op.list = op(pt())
        own.chunk.op.list.active = false
      }), { ...WHOLE, folder: 'part complete abort', batch: 'part complete held' })
    })

    test('the entity that lists the parts can be off, and the one that takes them cannot', () => {
      const chunk = off((own) => { own.chunk.active = false })
      deepStrictEqual([chunk.folder, chunk.batch, chunk.said],
        ['part complete abort', '', [{ entity: 'batch', off: ['chunk.create'] }]])
    })

    test('an entity that is off itself, one the guide switched off, and no target that sends parts: no warning', () => {
      deepStrictEqual(off((own) => { own.folder.active = false; delete own.folder.op }), { ...WHOLE, folder: '' })
      deepStrictEqual(off((own) => { own.batch.session.active = false }), { ...WHOLE, batch: '' })
      strictEqual(off((own) => { own.chunk.active = false }, { yy: { name: 'yy', active: true } }).said, undefined)
    })
  })

  // The endpoint that completes a batch requires no more of a path than another of a film's.
  describe('an example of the operation that completes an upload', () => {
    const at = (o: string, br: string[]) => {
      const s = o.slice(1).split('/').map((part) => part.startsWith('{') ? { var: part.slice(1, -1) } : { lit: part })
      return pt({ params: s.flatMap((part) => null == part.var ? [] : [arg('param', part.var)]) }, { o, s, bf: br, br })
    }
    const ENDS = at('/batch/{batch_id}/complete', ['parts'])
    const MAKES = at('/show/{show_id}/film', ['kind', 'title'])
    const PLAIN = at('/film', ['kind', 'title', 'tone', 'year'])
    const COPIES = at('/show/{show_id}/film/{id}/copy', ['kind', 'title'])

    const filmed = (points: any[], adjust: (own: any) => void = () => { }) => {
      const own = entities()
      own.film.fields = Object.fromEntries(['id', 'kind', 'title', 'tone', 'year'].map((n) => [n, field(n)]))
      own.film.op.create = { name: 'create', points: points.map((point) => ({ ...point })) }
      adjust(own)
      return applyFacts(model(own))
    }
    const film = (of: any) => of.main.kit.entity.film
    const shown = (of: any) => [exampleReach(film(of), 'create').pt.o, requiredItems(film(of), 'create').map((it: any) => it.name)]
    const off = (own: any) => { own.batch.session.active = false }

    test('shows another endpoint of it, wherever the model lists that', () => {
      for (const points of [[ENDS, MAKES], [MAKES, ENDS]]) {
        deepStrictEqual(shown(filmed(points)), ['/show/{show_id}/film', ['show_id', 'kind', 'title']])
        strictEqual(dataArg(TS, film(filmed(points)), 'create', null), "{ show_id: \"example\", kind: \"example\", title: \"example\" }")
        deepStrictEqual(requestExampleItems(film(filmed(points)), 'create').map((it: any) => it.name + (it.optional ? '?' : '')),
          ['show_id', 'kind', 'title'])
        deepStrictEqual(mockExample(film(filmed(points)), 'create', (it: any) => it.text).call!.map(([name]) => name),
          ['show_id', 'kind', 'title'])
        strictEqual(shown(filmed(points, off))[0], points[0].o, 'without a session, the first of the two')
      }
    })

    test('chooses among several others as if the operation had those alone', () => {
      for (const [others, o] of [[[MAKES, COPIES], MAKES.o], [[COPIES, MAKES], MAKES.o], [[COPIES, PLAIN], PLAIN.o]] as const) {
        for (const points of [[ENDS, ...others], [...others, ENDS]]) {
          deepStrictEqual(shown(filmed(points)), shown(filmed([...others])))
          strictEqual(shown(filmed(points))[0], o)
        }
      }
    })

    test('shows its endpoint where the operation has no other', () => {
      deepStrictEqual(shown(filmed([ENDS])), ['/batch/{batch_id}/complete', ['batch_id', 'parts']])
      deepStrictEqual(shown(filmed([ENDS])), shown(filmed([ENDS], off)))
      deepStrictEqual(shown(filmed([ENDS, { ...COPIES, q: { $action: 'copy' } }])),
        ['/batch/{batch_id}/complete', ['batch_id', 'parts']])
    })

    test('is no page\'s first where a plain call reaches that endpoint alone', () => {
      const page = (adjust: (own: any) => void) => {
        const of = filmed([ENDS, { ...MAKES, rs: { kind: 'raw', media: 'video/mp4', binary: true } }], (own) => {
          own.gate = { ...own.film, name: 'gate', op: { create: { name: 'create', points: [PLAIN] } } }
          adjust(own)
        })
        return pickExampleEntity({ film: film(of), gate: of.main.kit.entity.gate }).entity.name
      }
      deepStrictEqual([page(() => { }), page(off)], ['gate', 'film'])
    })

    test('leaves the types as they are, and no mark outlives the session', () => {
      const [on, without] = [filmed([ENDS, MAKES]), filmed([ENDS, MAKES], off)]
      deepStrictEqual(opTypeShape(film(on), 'create'), opTypeShape(film(without), 'create'))
      deepStrictEqual(opRequestShape(film(on), 'create'), opRequestShape(film(without), 'create'))
      const marks = (of: any) => film(of).op.create.points.map((point: any) => point.fact?.completes)
      deepStrictEqual([marks(on), marks(without)], [[true, undefined], [undefined, undefined]])
      off(on.main.kit.entity)
      deepStrictEqual(marks(applyFacts(on)), [undefined, undefined])
    })
  })
})


describe('modelCodecs and codecExcludes: only what the points of a model use ships', () => {
  const model = (points: any[]) => ({
    main: { kit: { entity: { e: { name: 'e', active: true, op: { create: { name: 'create', points } } } } } },
  })
  const kept = (m: any, path: string) => !codecExcludes(m).some((re: RegExp) => re.test(path))

  test('none, and every codec and the suite are trimmed', () => {
    const m = model([{}])
    deepStrictEqual(modelCodecs(m), { form: false, multipart: false, raw: false, slots: false })
    for (const path of ['src/utility/codec/FormCodec.ts', 'src/utility/codec/MultipartCodec.ts',
      'src/utility/codec/RawCodec.ts', 'src/utility/codec/HandleCodec.ts', 'test/codec.test.ts',
      'feature/codec_test.go', 'src/test/java/CodecTest.java', 'tests/test_codec.py']) {
      ok(!kept(m, path), path)
    }
    ok(kept(m, 'src/utility/codec/index.ts'))
  })

  test('a multipart point keeps its encoder and the suite, and nothing else', () => {
    const m = model([{ rb: { kind: 'multipart', media: 'multipart/form-data' } }])
    deepStrictEqual(modelCodecs(m), { form: false, multipart: true, raw: false, slots: false })
    ok(kept(m, 'src/utility/codec/MultipartCodec.ts'))
    ok(kept(m, 'pkg/codec/multipart_codec.go'))
    ok(kept(m, 'test/codec.test.ts'))
    ok(!kept(m, 'src/utility/codec/FormCodec.ts'))
    ok(!kept(m, 'src/utility/codec/RawCodec.ts'))
    ok(kept(m, 'src/utility/MultipartHelper.ts'), 'a file outside a codec folder')
  })

  const SOURCES = ['src/utility/codec/FormCodec.ts', 'src/utility/codec/MultipartCodec.ts',
    'src/utility/codec/RawCodec.ts', 'src/utility/codec/HandleCodec.ts']
  const SUITES = ['test/codec.test.ts', 'feature/codec_test.go', 'src/test/java/CodecTest.java',
    'tests/test_codec.py']

  test('a raw request body keeps the suite, and needs no codec source', () => {
    for (const rb of [{ kind: 'raw', media: 'application/pdf', binary: true },
      { kind: 'raw', media: 'text/plain' }]) {
      const m = model([{ rb }])
      deepStrictEqual(modelCodecs(m), { form: false, multipart: false, raw: false, slots: false })
      strictEqual(codecSuite(m), true)
      for (const path of SUITES) ok(kept(m, path), path)
      for (const path of SOURCES) ok(!kept(m, path), path)
    }
  })

  // Every codec suite leaves a session's appends to its driver, so a suite
  // shipped for them alone would find no point to drive.
  test('an upload session\'s raw append keeps no suite', () => {
    const rb = { kind: 'raw', media: 'application/offset+octet-stream', binary: true }
    const session = (active: boolean) => ({
      main: { kit: { entity: { e: { name: 'e', active: true,
        session: { dialect: 'tus', append: 'update', offset: 'load', active },
        op: { update: { name: 'update', points: [{ rb }] }, load: { name: 'load', points: [{}] } } } } } },
    })
    strictEqual(codecSuite(session(true)), false)
    for (const path of SUITES) ok(!kept(session(true), path), path)
    strictEqual(codecSuite(session(false)), true)
    const answered = session(true)
    answered.main.kit.entity.e.op.load.points = [{ rs: { kind: 'raw', media: 'text/csv' } } as any]
    strictEqual(codecSuite(answered), true)
  })

  test('nor does the raw body of an upload in parts, where the target sends it', () => {
    const rb = { kind: 'raw', media: 'application/octet-stream', binary: true }
    const m: any = { main: { kit: { entity: { e: { name: 'e', active: true,
      session: { dialect: 'parts', part: { op: 'update' } },
      op: { update: { name: 'update', points: [{ rb }] } } } } } } }
    const sent = (opts?: any) => [codecSuite(m, opts),
      ...SUITES.map((path) => !codecExcludes(m, opts).some((re: RegExp) => re.test(path)))]
    deepStrictEqual(sent(), [true, ...SUITES.map(() => true)])
    deepStrictEqual(sent({ parts: m.main.kit.entity }), [false, ...SUITES.map(() => false)])
  })

  test('a raw body on a point switched off keeps nothing', () => {
    const m = model([{ rb: { kind: 'raw', media: 'application/pdf', binary: true }, a: false }])
    strictEqual(codecSuite(m), false)
    for (const path of [...SUITES, ...SOURCES]) ok(!kept(m, path), path)
  })

  test('a raw response keeps the suite and its reader', () => {
    const m = model([{ rs: { kind: 'raw', media: 'text/csv' } }])
    strictEqual(codecSuite(m), true)
    ok(kept(m, 'test/codec.test.ts'))
    ok(kept(m, 'src/utility/codec/RawCodec.ts'))
    ok(!kept(m, 'src/utility/codec/HandleCodec.ts'))
  })

  test('no body codec and no raw body drops the suite', () => {
    const m = model([{ rb: { kind: 'json', media: 'application/json' }, rs: { kind: 'json', media: 'application/json' } }])
    strictEqual(codecSuite(m), false)
    for (const path of [...SUITES, ...SOURCES]) ok(!kept(m, path), path)
  })
})


// The oracle a generated file flow compares its reads with, on apidef's rows.
describe('fileContentDigest', () => {
  const sha = (data: Buffer) => require('node:crypto').createHash('sha256').update(data).digest('hex')
  test('the digest of the content apidef pins', () => {
    strictEqual(fileContentDigest('bytes', 8, 0), sha(Buffer.from('000007070e0e1515', 'hex')))
    strictEqual(fileContentDigest('bytes', 6, 250), sha(Buffer.from('fafa01010808', 'hex')))
    strictEqual(fileContentDigest('bytes', 0, 3), sha(Buffer.alloc(0)))
    strictEqual(fileContentDigest('text', 3, 95), sha(Buffer.from('\n\n&', 'latin1')))
    strictEqual(fileContentDigest('text', 4, 94), sha(Buffer.from('~~%%', 'latin1')))
  })
})


// A session dialect's own headers are switched off in the model: they are no
// argument of the operation anywhere the generator reads one.
describe('an argument switched off is no argument', () => {
  const g = {
    params: [{ n: 'id', k: 'param', r: true }],
    query: [{ n: 'trace', k: 'query', r: true, a: false }, { n: 'page', k: 'query', r: false }],
    header: [{ n: 'upload_offset', or: 'Upload-Offset', k: 'header', r: true, a: false },
      { n: 'x_trace', or: 'X-Trace', k: 'header', r: false }],
  }

  test('activeArgs drops it from every kind', () => {
    deepStrictEqual(activeArgs(g), {
      params: [{ n: 'id', k: 'param', r: true }],
      query: [{ n: 'page', k: 'query', r: false }],
      header: [{ n: 'x_trace', or: 'X-Trace', k: 'header', r: false }],
    })
  })

  test('a typed signature leaves it out', () => {
    const names = opParams({ points: [{ g, q: { exist: ['id'] } }] }).map((p: any) => p.n).sort()
    deepStrictEqual(names, ['id', 'page'])
  })
})


describe('routeDirectPath: a route a direct() call fills from the params option', () => {
  const point = (o: string, vars: string[], params: any[]) =>
    ({ o, s: vars.flatMap((v) => [{ lit: 'x' }, { var: v }]), g: { params } })
  const iframe = point('/x/{accountId}', ['account_id'], [{ n: 'account_id', or: 'accountId' }])
  const account = point('/x/{accountId}', ['id'], [{ n: 'id', or: 'accountId' }])
  const model = (...points: any[]) => ({
    main: { kit: { entity: Object.fromEntries(points.map((pt, i) =>
      ['e' + i, { name: 'e' + i, active: true, op: { load: { name: 'load', points: [pt] } } }])) } },
  })
  const op = (pt: any) => ({ name: 'create', points: [pt] })

  test('the path as the API writes it, when the model names a placeholder another way', () => {
    strictEqual(routeDirectPath(model(iframe, account), op(iframe)), '/x/{accountId}')
    const own = point('/x/{id}', ['id'], [{ n: 'id' }])
    strictEqual(routeDirectPath(model(own), op(own)), '/x/{id}')
  })

  test('none when another parameter of the route stands for the same placeholder', () => {
    const both = point('/x/{a}/x/{b}', ['p', 'q'], [{ n: 'p', or: 'a' }, { n: 'q', or: 'b' }])
    const other = point('/x/{a}', ['q'], [{ n: 'q', or: 'a' }])
    strictEqual(routeDirectPath(model(both), op(both)), '/x/{a}/x/{b}')
    strictEqual(routeDirectPath(model(both, other), op(both)), '')
  })

  test('none for a route with no parameter, or a placeholder no parameter names', () => {
    strictEqual(routeDirectPath(model(), op({ o: '/x', s: [{ lit: 'x' }], g: { params: [] } })), '')
    const stray = point('/x/{other}', ['account_id'], [{ n: 'account_id', or: 'accountId' }])
    strictEqual(routeDirectPath(model(stray), op(stray)), '')
  })

  test('none for a GraphQL field, whose arguments go out in the body', () => {
    const rest = { ...point('/label', [], [{ n: 'name', or: 'name', r: true, t: '`$STRING`' }]), m: 'POST' }
    const field = {
      ...rest, k: 'graphql', o: 'labelCreate',
      gq: { field: 'labelCreate', optype: 'mutation', vars: [{ name: 'name', from: 'name', gqltype: 'String!' }] },
    }
    deepStrictEqual(routeParams(op(rest)).map((p) => [p.name, p.value]), [['name', 'route101']])
    deepStrictEqual(routeParams(op(field)), [])
    strictEqual(routeDirectPath(model(field), op(field)), '')
  })
})


describe('routeCall: what a call gives beside a route\'s own parameters to reach it', () => {
  const point = (vars: string[], exist: string[], more: any = {}) => ({
    o: '/' + vars.map((v) => 'x/{' + v + '}').join('/'), m: 'POST', s: vars.flatMap((v) => [{ lit: 'x' }, { var: v }]),
    g: { params: vars.map((n) => ({ n, or: n, r: true, t: '`$STRING`' })), ...(more.g ?? {}) },
    q: { exist, ...(more.q ?? {}) },
  })
  const call = (...points: any[]) => routeCall({ name: 'create', points })

  test('nothing where the operation has the one route', () => {
    deepStrictEqual(call(point(['a_id'], ['a_id', 'title'])), { rest: [], rivals: [] })
    deepStrictEqual(call(point(['a_id'], ['a_id', 'title']), point([], [], { q: { $action: 'scan' } })),
      { rest: [], rivals: [] })
    deepStrictEqual(routeCall(undefined), { rest: [], rivals: [] })
  })

  test('the other names its selector asks for, each with a value of its type', () => {
    const header = { header: [{ n: 'X-Customer', t: '`$STRING`' }, { n: 'depth', t: '`$INTEGER`' }] }
    deepStrictEqual(call(point(['a_id'], ['X-Customer', 'a_id', 'depth'], { g: header }), point([], [])),
      { rest: [{ name: 'X-Customer', value: 'x01' }, { name: 'depth', value: 1 }], rivals: [] })
  })

  test('and which of them name a parameter of another route', () => {
    deepStrictEqual(call(point(['project_id'], ['project_id', 'user_id']), point(['user_id'], ['user_id'])),
      { rest: [{ name: 'user_id', value: 'x01' }], rivals: ['user_id'] })
  })
})


describe('cleanSkips: what a clean suite leaves out, and why', () => {
  const FILE = { kind: 'raw', media: 'application/zip', binary: true }
  const PAGE = { kind: 'raw', media: 'text/html' }
  const model = (entity: Record<string, Record<string, any>>) => ({ main: { kit: { entity:
    Object.fromEntries(Object.entries(entity).map(([name, op]) => [name, { name, active: true, op:
      Object.fromEntries(Object.entries(op).map(([opname, points]) =>
        [opname, { name: opname, points: [points].flat() }])) }])) } } })
  const NONE = 'no operation of this SDK that answers JSON completes against a plain 200'

  test('nothing is left out where a write sends bytes and each operation answers JSON', () => {
    deepStrictEqual(cleanSkips(model({ asset: { load: {}, update: { rb: FILE } } })),
      { body: '', raw: [], answer: NONE + '; nothing to sweep' })
  })

  test('a body of bytes beside a read is named, and is no write\'s', () => {
    strictEqual(cleanSkips(model({ asset: { load: {} } })).body,
      'no operation of this SDK sends a binary body; nothing to sweep')
    strictEqual(cleanSkips(model({ asset: { load: { rb: FILE } } })).body,
      'no write of this SDK sends a binary body, which asset.load declares; nothing to sweep')
    strictEqual(cleanSkips(model({ asset: { create: { rb: PAGE }, load: { rb: FILE }, remove: { rb: FILE } } })).body,
      'no write of this SDK sends a binary body, which asset.load and asset.remove declare; nothing to sweep')
  })

  test('an operation is named where a plain call of it is answered by text or bytes', () => {
    const action = { q: { $action: 'scan' } }
    const out = cleanSkips(model({
      asset: { create: { ...action, rs: PAGE }, load: [{}, { rs: FILE }], remove: { a: false, rs: PAGE } },
      note: { list: { rs: { kind: 'json' } }, load: { rs: PAGE } },
    }))
    deepStrictEqual(out.raw, ['asset.load', 'note.load'])
    strictEqual(out.answer, NONE + ', and asset.load and note.load answer text or bytes; nothing to sweep')
  })
})


describe('entityMatchItems: what an entity\'s match holds', () => {
  const arg = (k: string, n: string, t: string, a?: boolean) =>
    ({ k, n, or: n, r: true, t: '`$' + t + '`', ...(null == a ? {} : { a }) })
  const ent = (points: any[]) => ({
    name: 'project',
    fields: {
      id: { n: 'id', t: '`$INTEGER`' },
      title: { n: 'title', t: '`$STRING`' },
      hidden: { n: 'hidden', t: '`$STRING`', a: false },
    },
    op: { load: { points } },
  })
  const types = (items: any[]) => Object.fromEntries(items.map((it) => [it.name, it.types]))

  test('a path parameter that shares a field\'s name takes either type', () => {
    const items = entityMatchItems(ent([{ g: { params: [arg('param', 'id', 'STRING'),
      arg('param', 'group_id', 'STRING')] } }]))
    deepStrictEqual(types(items), {
      id: ['`$INTEGER`', '`$STRING`'],
      title: ['`$STRING`'],
      group_id: ['`$STRING`'],
    })
  })

  test('a query, header or cookie argument of a plain operation is not held', () => {
    const items = entityMatchItems(ent([{ g: { params: [arg('param', 'id', 'STRING')],
      query: [arg('query', 'ref', 'STRING'), arg('query', 'title', 'INTEGER')],
      header: [arg('header', 'x_region', 'STRING')], cookie: [arg('cookie', 'theme', 'STRING')] } }]))
    deepStrictEqual(types(items), { id: ['`$INTEGER`', '`$STRING`'], title: ['`$STRING`'] })
  })

  test('an inactive point or parameter adds nothing', () => {
    const items = entityMatchItems(ent([
      { a: false, g: { params: [arg('param', 'org_id', 'STRING')] } },
      { g: { params: [arg('param', 'id', 'STRING'), arg('param', 'user_id', 'STRING', false)] } },
    ]))
    deepStrictEqual(types(items), { id: ['`$INTEGER`', '`$STRING`'], title: ['`$STRING`'] })
  })
})


describe('a header or a cookie argument', () => {

  const arg = (kind: string, or: string, more: any = {}) =>
    ({ n: or.toLowerCase().replace(/-/g, '_'), or, k: kind, t: '`$STRING`', r: false, ...more })
  const key = arg('header', 'Idempotency-Key', { r: true })
  const id = { n: 'id', t: '`$STRING`', r: true, k: 'param' }

  function order(opname: string, ...args: any[]): any {
    return {
      Name: 'Order', name: 'order',
      fields: {
        id: { n: 'id', t: '`$STRING`', r: true },
        note: { n: 'note', t: '`$STRING`', r: false },
      },
      op: {
        [opname]: {
          name: opname,
          points: args.map((g: any, i: number) =>
            ({ m: 'POST', o: '/orders/' + i, co: {}, ...('list' === opname ? {} : { bf: ['note'] }), g })),
        },
      },
    }
  }

  const shape = (ent: any, opname: string) => opTypeShape(ent, opname).items.map((it: any) =>
    [it.name, it.optional ? 'optional' : 'required', it.in, it.wire, ...(it.requiredBy ? [it.requiredBy] : [])])
  const names = (items: any[]) => items.map((it: any) => it.name + (it.optional ? '?' : ''))

  test('is typed after the rest, as the model says it is required', () => {
    deepStrictEqual(shape(order('create', {
      header: [key, arg('header', 'X-Trace', { t: '`$INTEGER`', a: false })], cookie: [arg('cookie', 'tenant')],
      params: [{ ...id, n: 'shop' }],
    }), 'create'), [
      ['shop', 'required', undefined, undefined],
      ['note', 'optional', undefined, undefined],
      ['idempotency_key', 'required', 'header', 'Idempotency-Key'],
      ['tenant', 'optional', 'cookie', 'tenant'],
    ])
  })

  test('is required only where every endpoint requires it', () => {
    deepStrictEqual(shape(order('create', { header: [key] }, {}), 'create'), [
      ['note', 'optional', undefined, undefined],
      ['idempotency_key', 'optional', 'header', 'Idempotency-Key', ['POST /orders/0']],
    ])
  })

  test('adds no second member where another has its name', () => {
    deepStrictEqual(shape(order('create', { header: [arg('header', 'Note', { r: true })] }), 'create'),
      [['note', 'optional', undefined, undefined]])
    const ent = order('create', { header: [arg('header', 'Note', { r: true })] })
    deepStrictEqual(names(requestExampleItems(ent, 'create')), ['note'])
  })

  test('an example passes the one its endpoint requires, and no other', () => {
    const optional = arg('cookie', 'tenant')
    const g = { params: [id], header: [key], cookie: [optional] }
    strictEqual(matchArg(TS, order('load', g), 'load', 'id', "'o1'"), "{ id: 'o1', idempotency_key: \"example\" }")
    deepStrictEqual(names(matchExampleItems(order('remove', g), 'remove', 'id')), ['id', 'idempotency_key'])
    deepStrictEqual(names(requestExampleItems(order('create', g), 'create')), ['id', 'note?', 'idempotency_key'])
    strictEqual(listMatchArg(TS, order('list', { header: [optional] })), '')

    // The one that leaves it out needs the fewest, so it is the one shown.
    deepStrictEqual(names(requestExampleItems(order('create', {}, { header: [key] }), 'create')), ['note?'])
  })

  // Petstore's: one endpoint adds a pet, and one changes the pet of an id by a form.
  test('an example creates by the list, not by the endpoint of one record', () => {
    const item = { m: 'POST', o: '/pet/{petId}', s: [{ lit: 'pet' }, { var: 'id' }],
      g: { params: [{ ...id, or: 'petId' }] }, q: { exist: ['id'] } }
    const list = { m: 'POST', o: '/pet', s: [{ lit: 'pet' }], bf: ['name'] }
    const pet = (opname: string) => ({
      name: 'pet',
      fields: { id: { n: 'id', t: '`$INTEGER`', r: false }, name: { n: 'name', t: '`$STRING`', r: true } },
      op: { [opname]: { name: opname, points: [item, list] } },
    })
    const example = (opname: string) => [exampleReach(pet(opname), opname).pt.o,
      names(requestExampleItems(pet(opname), opname).filter((it: any) => !it.optional))]
    deepStrictEqual(example('create'), ['/pet', ['name']])
    deepStrictEqual(example('update'), ['/pet/{petId}', ['id']])
  })

  test('an example shows what its endpoint requires, and a type names the endpoint', () => {
    const TEXT = { t: '`$STRING`', r: false }
    const item = { m: 'POST', o: '/pet/{petId}', s: [{ lit: 'pet' }, { var: 'id' }],
      g: { params: [{ ...id, or: 'petId' }] }, q: { exist: ['id'] },
      rb: { kind: 'form', media: 'application/x-www-form-urlencoded', fields: [
        { name: 'name' }, { name: 'state', required: true }] } }
    const list = { m: 'POST', o: '/pet', s: [{ lit: 'pet' }], bf: ['name', 'state', 'tag'], br: ['name', 'tag'] }
    const pet = (...points: any[]) => ({
      name: 'pet',
      fields: { id: { ...id, r: false }, name: { n: 'name', ...TEXT }, state: { n: 'state', ...TEXT },
        tag: { n: 'tag', ...TEXT } },
      op: { create: { name: 'create', points } },
    })
    const example = (ent: any) => names(requestExampleItems(ent, 'create').filter((it: any) => !it.optional))
    const typed = (ent: any) => opTypeShape(ent, 'create').items
      .map((it: any) => [it.name, it.optional, it.requiredBy ?? null])

    deepStrictEqual(example(pet(item, list)), ['name', 'tag'])
    deepStrictEqual(typed(pet(item, list)), [['name', true, ['POST /pet']], ['state', true, ['POST /pet/{petId}']],
      ['tag', true, ['POST /pet']], ['id', true, ['POST /pet/{petId}']]])
    deepStrictEqual(example(pet(item)), ['id', 'state'])
    deepStrictEqual(example(pet({ ...list, br: false })), [])
    deepStrictEqual(example(pet({ ...list, br: undefined })), [])

    const act = { ...list, q: { $action: 'wash' } }
    deepStrictEqual(typed(pet(act)).slice(0, 2), [['name', true, ['POST /pet']], ['state', true, null]])
    deepStrictEqual(example(pet(act)), ['name', 'tag'])
  })

  test('an example shows a field ahead of an argument no call need give', () => {
    const update = (...query: any[]) =>
      names(requestExampleItems(order('update', { params: [id], query }), 'update'))
    deepStrictEqual(update(arg('query', 'expand'), arg('query', 'mode', { r: true })),
      ['id', 'mode', 'note?', 'expand?'])
    deepStrictEqual(update(arg('query', 'expand'), arg('query', 'note')), ['id', 'note?', 'expand?'])
  })

  test('an example still sends the data it did beside one', () => {
    strictEqual(dataArg(TS, order('create', { header: [key] }), 'create', 'id'),
      '{ note: "example", idempotency_key: "example" }')
    strictEqual(dataArg(TS, order('update', { params: [id], header: [key] }), 'update', 'id'),
      '{ id: "example", note: "example", idempotency_key: "example" }')
  })

  test('a seeded record does not hold it', () => {
    deepStrictEqual(seededList(TS, order('list', { query: [{ ...id, n: 'shop' }], header: [key] }), 'id', 'test01'), {
      call: ['shop: "example"', 'idempotency_key: "example"'], record: ['id: "test01"', 'shop: "example"'],
    })
  })

  test('the reference lists it once for each need, a read of bytes included', () => {
    const uses = (ent: any) => carriedUses(ent).map((it: any) => [it.name, it.optional, it.uses])
    const ent = order('load', { header: [arg('header', 'Range'), key] })
    ent.op.create = order('create', { header: [key], cookie: [arg('cookie', 'tenant')] }).op.create
    ent.op.create.points.push({ ...ent.op.create.points[0], q: { $action: 'send' }, g: { header: [key] } })
    const write = [{ op: 'create' }, { op: 'create', action: 'send' }]
    const listed = [
      ['idempotency_key', false, [{ op: 'load' }, ...write]],
      ['range', true, [{ op: 'load' }]],
      ['tenant', true, [{ op: 'create' }]],
    ]
    deepStrictEqual(uses(ent), listed)

    ent.op.load.points[0].rs = { kind: 'raw', media: 'application/pdf', binary: true }
    deepStrictEqual(uses(ent), listed)
  })

  test('validate names it, and leaves it unchecked', () => {
    const spec = entityOpSpec(order('create', { header: [key] }), 'create')!
    deepStrictEqual(spec, { '`$OPEN`': true, note: canonToSpec('`$STRING`', true), idempotency_key: '`$ANY`' })
  })


  // The members of a create that takes these, in an API that declares these.
  function declared(args: any, info: any = {}, config: any = {}): any {
    return applyFacts({ name: 'shop', main: { kit: { info, config, entity: { order: order('create', args) } } } })
  }
  const taken = (model: any) => names(opTypeShape(model.main.kit.entity.order, 'create').items).slice(1)
  const apikey = (place: string, name: string) => ({ type: 'apiKey', in: place, name })

  test('that carries the client\'s own credential is no argument', () => {
    const header = [arg('header', 'X-API-Key', { r: true }), key]
    const cookie = [arg('cookie', 'session', { r: true }), arg('cookie', 'Session')]
    const all = ['x_api_key', 'idempotency_key', 'session', 'Session?']

    const info = (...schemes: any[]) => ({
      auth: true, scheme: Object.fromEntries(schemes.map((s, i) => ['s' + i, s])),
      requirement: schemes.map((_s, i) => ['s' + i]),
    })
    cookie[1].n = 'Session'

    deepStrictEqual(taken(declared({ header, cookie })), all)
    deepStrictEqual(taken(declared({ header, cookie }, info(apikey('header', 'x-api-key')))), all.slice(1))
    deepStrictEqual(taken(declared({ header, cookie }, info(apikey('cookie', 'session')))),
      ['x_api_key', 'idempotency_key', 'Session?'])
    deepStrictEqual(taken(declared({ header, cookie },
      info({ type: 'http', prefix: 'Bearer' }, apikey('header', 'X-Api-Key')))), all.slice(1))
    deepStrictEqual(taken(declared({ header, cookie }, info({ type: 'hmac', hmac: {
      header: 'X-API-Key', value: '{signature}', sign: '{method}',
    } }))), all.slice(1))

    // A client the project gives no credential sends none.
    deepStrictEqual(taken(declared({ header, cookie }, info(apikey('header', 'x-api-key')),
      { auth: { active: false } })), all)
  })

  test('that the client sends by default may be left out', () => {
    const header = [arg('header', 'X-Client', { r: true }), key]
    const model = declared({ header }, {}, { headers: { 'x-client': 'c1' } })
    deepStrictEqual(taken(model), ['x_client?', 'idempotency_key'])

    model.main.kit.config.headers = {}
    deepStrictEqual(taken(applyFacts(model)), ['x_client', 'idempotency_key'])
  })
})


describe('an action beside a plain route', () => {

  const param = (n: string, r = true) => ({ n, t: '`$STRING`', r, k: 'param' })
  const act = (action: string, args: any = {}, more: any = {}) =>
    ({ m: 'POST', o: '/boxes/{box_id}/jobs/' + action, co: {}, q: { $action: action }, g: args, ...more })

  function job(opname: string, ...points: any[]): any {
    return {
      Name: 'Job', name: 'job',
      fields: {
        name: { n: 'name', t: '`$STRING`', r: true },
        note: { n: 'note', t: '`$STRING`', r: false },
        kept: { n: 'kept', t: '`$STRING`', r: false, op: { create: { active: false } } },
      },
      op: { [opname]: { name: opname, points } },
    }
  }
  const box = param('box_id')
  const plain = { m: 'POST', o: '/boxes/{box_id}/jobs', co: {}, g: { params: [box] }, bf: ['name', 'note'] }
  const members = (shape: any) => [shape.action, ...shape.items.map((it: any) => it.name + (it.optional ? '?' : ''))]

  test('takes what its own route does, and nothing the plain one requires', () => {
    const { items, actions } = opTypeShape(job('create', plain,
      act('schedule', { params: [box], header: [{ n: 'idempotency_key', or: 'Idempotency-Key', t: '`$STRING`', r: true }] },
        { bf: ['note', 'when', 'kept'] }),
      act('launch', { params: [box] })), 'create')
    deepStrictEqual(items.map((it: any) => it.name), ['box_id', 'name', 'note'])
    deepStrictEqual(actions.map(members),
      [['launch', 'box_id'], ['schedule', 'box_id', 'note?', 'when?', 'idempotency_key']])
    // The record's type of a name an action's body has is the record's alone.
    deepStrictEqual(actions[1].items.filter((it: any) => 'note' === it.name).map((it: any) => it.type), ['`$ANY`'])
  })

  test('with several routes requires what each of them does', () => {
    const { actions } = opTypeShape(job('create', plain,
      act('launch', { params: [box] }), act('launch', { params: [box, param('zone')] })), 'create')
    deepStrictEqual(actions.map(members), [['launch', 'box_id', 'zone?']])
  })

  test('takes the parts and the raw bytes its body does', () => {
    const { actions } = opTypeShape(job('create', plain,
      act('attach', { params: [box] }, { rb: { kind: 'multipart', media: 'multipart/form-data', fields: [{ name: 'photo-file', binary: true }] } }),
      act('import', {}, { rb: { kind: 'raw', media: 'application/octet-stream', binary: true } })), 'create')
    deepStrictEqual(actions.map((shape: any) => [...members(shape), shape.raw]),
      [['attach', 'box_id', 'photo-file?', false], ['import', true]])
  })

  test('of a read takes its own parameters and the body it sends', () => {
    const { actions } = opTypeShape(job('load',
      { m: 'GET', o: '/boxes/{box_id}/jobs/{id}', co: {}, g: { params: [box, param('id')] } },
      act('schema', { params: [box], query: [{ ...param('verbose', false), k: 'query' }] }, { m: 'GET' }),
      act('search', { params: [box] }, { bf: ['name', 'since'] })), 'load')
    deepStrictEqual(actions.map(members),
      [['schema', 'box_id', 'verbose?'], ['search', 'box_id', 'name?', 'since?']])
  })

  test('has no shape of its own in an op of actions alone, which one type fits already', () => {
    deepStrictEqual(opTypeShape(job('create', act('launch', { params: [box] })), 'create').actions, [])
    deepStrictEqual(opTypeShape(job('create', plain), 'create').actions, [])
    deepStrictEqual(opTypeShape(job('create'), 'load').actions, [])
  })


  const uses = (ent: any) => actionUses(ent).map((use: any) =>
    [use.op, use.action, use.route, use.needs.map((it: any) => it.name).join(' ')])

  test('is listed by operation and name, a row for each route, with what the route requires', () => {
    const ent = job('create', plain, act('launch', { params: [box, param('zone', false)] }),
      act('attach', { params: [box], header: [{ n: 'reason', or: 'X-Reason', t: '`$STRING`', r: true }] }),
      act('launch', { params: [box, param('id')] }))
    ent.op.load = job('load', act('schema', {}, { m: 'GET' })).op.load
    deepStrictEqual(uses(ent), [
      ['load', 'schema', 'GET /boxes/{box_id}/jobs/schema', ''],
      ['create', 'attach', 'POST /boxes/{box_id}/jobs/attach', 'box_id reason'],
      ['create', 'launch', 'POST /boxes/{box_id}/jobs/launch', 'box_id'],
      ['create', 'launch', 'POST /boxes/{box_id}/jobs/launch', 'box_id id'],
    ])
    deepStrictEqual(uses(job('create', plain)), [])
    deepStrictEqual(uses({ name: 'job' }), [])
  })

  test('is not listed where it, or its operation, is switched off', () => {
    const ent = job('create', plain, act('launch', {}, { a: false }), act('attach'))
    deepStrictEqual(uses(ent).map((use) => use[1]), ['attach'])
    ent.op.create.active = false
    deepStrictEqual(uses(ent), [])
  })

  test('needs a name that chooses it, typed as an array where that name is the whole body', () => {
    const needs = (more: any) => actionUses(job('create', act('import', {}, more)))[0].needs
      .map((it: any) => [it.name, it.type])
    deepStrictEqual(needs({ q: { $action: 'import', exist: ['jobs'] }, bf: ['jobs'], t: { req: '`reqdata.jobs`' } }),
      [['jobs', '`$ARRAY`']])
    deepStrictEqual(needs({ q: { $action: 'import', exist: ['jobs'] }, bf: ['jobs'], t: { req: '`reqdata`' } }),
      [['jobs', '`$ANY`']])
    deepStrictEqual(needs({ rb: { kind: 'raw', media: 'text/plain' } }), [['$body', '`$STRING`']])
  })

  test('says how it moves a file', () => {
    const image = { kind: 'raw', media: 'image/png', binary: true }
    const parts = (binary: boolean) => ({ rb: { kind: 'multipart', fields: [{ name: 'note' }, { name: 'file', binary }] } })
    deepStrictEqual(actionUses(job('create', act('a', {}, { rb: image }), act('b', {}, { rs: image }),
      act('c', {}, parts(true)), act('d', {}, parts(false)), act('e'))).map((use: any) => use.file),
    ['whole', 'whole', 'part', undefined, undefined])
  })

  test('needs what its body requires, where the model says it', () => {
    const use = (more: any, op = 'create') => {
      const ent = job(op, act('a', { params: [box] }, more))
      ent.fields = { size: { n: 'size', t: '`$INTEGER`', r: false } }
      const { needs, body } = actionUses(ent)[0]
      return [needs.map((it: any) => it.name + ' ' + it.type).join(', '), body]
    }
    const path = 'box_id `$STRING`'
    for (const op of ['create', 'update', 'remove']) {
      deepStrictEqual(use({ bf: ['note', 'size'], br: ['note'] }, op), [path + ', note `$ANY`', undefined], op)
      deepStrictEqual(use({ bf: ['note', 'size'], br: false }, op), [path, undefined], op)
    }
    deepStrictEqual(use({ bf: ['note', 'size'], br: ['note', 'size'] }), [path + ', size `$INTEGER`, note `$ANY`', undefined])
    const parts = (...fields: any[]) => ({ rb: { kind: 'form', fields } })
    deepStrictEqual(use(parts({ name: 'note', required: true }, { name: 'size' })), [path + ', note `$ANY`', undefined])
    deepStrictEqual(use(parts({ name: 'note' }, { name: 'size' })), [path, ''])
  })

  test('names a body with a field that it does not say it needs', () => {
    const body = (more: any) => actionUses(job('create', act('a', { params: [box] }, more)))[0].body
    const form = (name: string) => ({ rb: { kind: 'form', fields: [{ name }] } })
    deepStrictEqual([{ bf: ['note'] }, { bf: ['box_id', 'note'] }, { bf: false }, form('note')].map(body), ['', '', '', ''])
    deepStrictEqual([{}, { nb: true }, { bf: ['box_id'] }, form('box_id'), { rb: { kind: 'raw', media: 'text/plain' } }].map(body),
      [undefined, undefined, undefined, undefined, undefined])

    const input = (gqltype: string, from = '') => body({ k: 'graphql', gq: { vars: [{ name: 'input', from, gqltype }] } })
    deepStrictEqual([input('NoteInput!'), input('[LineInput!]!')], ['NoteInput', 'LineInput'])
    deepStrictEqual([input('NoteInput'), input('[LineInput!]'), input('ID!', 'id')], [undefined, undefined, undefined])
  })

  test('needs nothing that the client sends by itself', () => {
    const ent = job('create', plain, act('launch', { params: [box], header: [
      { n: 'x_api_key', or: 'X-API-Key', t: '`$STRING`', r: true }, { n: 'x_client', or: 'X-Client', t: '`$STRING`', r: true },
    ] }, { q: { $action: 'launch', exist: ['box_id', 'x_api_key', 'x_client'] } }))
    const model = (info: any, headers: any) => applyFacts({
      name: 'shop', main: { kit: { info, config: { headers }, entity: { job: JSON.parse(JSON.stringify(ent)) } } },
    }).main.kit.entity.job
    deepStrictEqual(uses(model({}, {}))[0][3], 'box_id x_api_key x_client')
    deepStrictEqual(uses(model({
      auth: true, scheme: { key: { type: 'apiKey', in: 'header', name: 'X-API-Key' } }, requirement: [['key']],
    }, { 'x-client': 'c1' }))[0][3], 'box_id')
  })

  test('of a GraphQL operation is named by its field, and needs what fills its variables', () => {
    const vars = [{ name: 'jobId', from: 'job_id', gqltype: 'ID!' }, { name: 'note', from: 'note', gqltype: 'String' }]
    const point = {
      k: 'graphql', m: 'POST', o: 'jobLaunch', gq: { field: 'jobLaunch', vars }, q: { $action: 'launch', exist: ['job_id'] },
    }
    deepStrictEqual(uses(job('update', point)), [['update', 'launch', 'jobLaunch', 'job_id']])
  })
})


describe('a body whose definition names no field', () => {
  const open = (opname: string, ...points: any[]) => opTypeShape(
    { name: 'box', fields: {}, op: { [opname]: { name: opname, points } } }, opname).open
  const body = (bf: any, more: any = {}) => ({ m: 'PUT', o: '/box/{id}', g: {}, bf, ...more })

  test('opens the type of a write', () => {
    for (const op of ['create', 'update', 'patch']) {
      deepStrictEqual([body(false), body(['title']), body(undefined), body(undefined, { nb: true })]
        .map((pt) => open(op, pt)), [true, false, false, false], op)
      strictEqual(open(op, body(['title']), body(false)), true, op)
    }
  })

  test('opens no other type, and none by an action or a GraphQL document', () => {
    deepStrictEqual(['load', 'list', 'remove'].map((op) => open(op, body(false))), [false, false, false])
    strictEqual(open('update', body(['title']), body(false, { q: { $action: 'close' } })), false)
    strictEqual(open('update', body(false, { k: 'graphql', gq: { vars: [] } })), false)
    strictEqual(opTypeShape({ name: 'box' }, 'update').open, false)
  })
})


describe('the type of a GraphQL call', () => {
  const arg = { k: 'param', n: 'book_id', or: 'bookId', r: true, t: '`$STRING`' }
  const input = { name: 'input', from: '', gqltype: 'BookInput!' }
  const gql = (vars: any[], more: any = {}) =>
    ({ k: 'graphql', m: 'POST', o: 'book', gq: { field: 'book', vars }, g: { params: [] }, ...more })
  const names = (opname: string, ...points: any[]) => opTypeShape({
    name: 'book', fields: { id: { n: 'id', t: '`$STRING`' }, title: { n: 'title', t: '`$STRING`' } },
    op: { [opname]: { name: opname, points } },
  }, opname).items.map((it: any) => it.name)

  const every = ['load', 'list', 'remove', 'create', 'update', 'patch']

  test('names no field of the record where no input object takes one', () => {
    for (const op of every) {
      deepStrictEqual(names(op, gql([])), [], op)
      deepStrictEqual(names(op, gql([{ name: 'bookId', from: 'book_id', gqltype: 'String!' }],
        { g: { params: [arg] } })), ['book_id'], op)
      deepStrictEqual(names(op, { k: 'http', m: 'GET', o: '/book', g: {} }), ['id', 'title'], op)
    }
  })

  test('names the fields of its input object, or, where the model gives none, those of the record', () => {
    for (const op of every) {
      deepStrictEqual(names(op, gql([input], { bf: ['title'] })), ['title'], op)
      deepStrictEqual(names(op, gql([input])), ['id', 'title'], op)
    }
    deepStrictEqual(names('update', gql([]), gql([input], { bf: ['title'] })), ['title'])
  })

  test('is closed where the operation takes no argument', () => {
    const closed = (opname: string, ...points: any[]) => opTypeShape(
      { name: 'book', fields: {}, op: { [opname]: { name: opname, points } } }, opname).closed
    const http = { k: 'http', m: 'GET', o: '/book', g: {} }
    const mine = { q: { $action: 'mine' } }
    for (const op of every) {
      deepStrictEqual([
        [gql([])], [gql([]), gql([])], [gql([], mine)], [gql([]), gql([], mine)],
        [gql([input], { bf: ['title'] })], [gql([]), http], [http], [],
      ].map((points) => closed(op, ...points)), [true, true, false, false, false, false, false, false], op)
    }
    strictEqual(opTypeShape({ name: 'book' }, 'load').closed, false)
  })
})
