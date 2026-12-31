
import { test, describe } from 'node:test'
import { strictEqual, deepStrictEqual, ok, throws } from 'node:assert'

import {
  anyOf,
  byExampleSpec,
  canonToSpec,
  entityDataSpec,
  entityOpSpec,
  entitySpecs,
  oneUnionPaths,
  optionalSpec,
  sentinel,
  validateSeeds,
} from '../dist/helpers/canonSpec'

import { struct } from './featureharness'


// Run a spec the way the generated feature does: collecting, not throwing.
function check(data: any, spec: any): string[] {
  const errs: string[] = []
  try {
    struct.validate(data, spec, { errs })
  }
  catch (e: any) {
    errs.push(e && e.message ? e.message : String(e))
  }
  return errs
}

function accepts(data: any, spec: any): boolean {
  return 0 === check(data, spec).length
}

const S = (n: string) => sentinel(n)
const ONE = (members: any[]) => [S('ONE'), members]


describe('canonSpec: sentinel mapping', () => {

  test('the six shared scalar names map straight through', () => {
    ok(accepts({ a: 'x' }, { a: canonToSpec(S('STRING')) }))
    ok(accepts({ a: 3 }, { a: canonToSpec(S('INTEGER')) }))
    ok(accepts({ a: 3.5 }, { a: canonToSpec(S('NUMBER')) }))
    ok(accepts({ a: true }, { a: canonToSpec(S('BOOLEAN')) }))
    ok(accepts({ a: null }, { a: canonToSpec(S('NULL')) }))
    ok(accepts({ a: { z: 1 } }, { a: canonToSpec(S('ANY')) }))
  })

  test('a wrong type is rejected, so the spec is doing work', () => {
    ok(!accepts({ a: 1 }, { a: canonToSpec(S('STRING')) }))
    ok(!accepts({ a: 'x' }, { a: canonToSpec(S('INTEGER')) }))
    ok(!accepts({ a: 3.5 }, { a: canonToSpec(S('INTEGER')) }))
  })

  test('the containers are RENAMED: $ARRAY -> $LIST, $OBJECT -> $MAP', () => {
    ok(accepts({ a: [1, 2] }, { a: canonToSpec(S('ARRAY')) }))
    ok(accepts({ a: { b: 1 } }, { a: canonToSpec(S('OBJECT')) }))

    // The point of the rename: struct does not know apidef's names, so the
    // untranslated sentinel would be an unknown spec rather than a check.
    ok(!accepts({ a: { b: 1 } }, { a: canonToSpec(S('ARRAY')) }))
  })

  test('an empty string passes a $STRING field', () => {
    // struct's own `$STRING` rejects '' — right for an apikey, wrong for a
    // record whose server sends an empty label.
    ok(accepts({ a: '' }, { a: canonToSpec(S('STRING')) }))
    ok(!accepts({ a: '' }, { a: S('STRING') }), 'the bare sentinel still rejects it')
  })

  test('a union is FLATTENED into struct\'s form', () => {
    const spec = { a: canonToSpec(ONE([S('STRING'), S('INTEGER')])) }
    ok(accepts({ a: 'x' }, spec))
    ok(accepts({ a: 3 }, spec))
    ok(!accepts({ a: true }, spec))

    // apidef's own nested shape, passed to struct untranslated, names a
    // checker struct does not define, and is refused whatever the value.
    ok(!accepts({ a: 'x' }, { a: ONE([S('STRING'), S('INTEGER')]) }))
  })

  test('a nested union flattens too', () => {
    const spec = { a: canonToSpec(ONE([ONE([S('STRING'), S('NULL')]), S('INTEGER')])) }
    ok(accepts({ a: 'x' }, spec))
    ok(accepts({ a: null }, spec))
    ok(accepts({ a: 1 }, spec))
  })

  test('a NULLABLE field accepts null — the shape apidef actually emits', () => {
    // apidef writes `type: [a, b]` as ['`$ONE`', [<type>, '`$NULL`']], so
    // this is the common union, not an exotic one. The mapping adds `$NIL`
    // beside `$NULL`: a struct copy that predates `$NOF` reads a stored null
    // inside its union as "no value", which only `$NIL` admits.
    const spec = { a: canonToSpec(ONE([S('NUMBER'), S('NULL')])) }
    ok(accepts({ a: null }, spec), 'null is the value a nullable field exists for')
    ok(accepts({ a: 1.5 }, spec))
    ok(!accepts({ a: 'x' }, spec), 'still typed')
  })

  test('file content is checked as the string it was, which admits a source lifted out of the data', () => {
    deepStrictEqual(canonToSpec(S('BINARY')), canonToSpec(S('STRING')))
    deepStrictEqual(canonToSpec(ONE([S('STRING'), S('BINARY')])), canonToSpec(ONE([S('STRING')])))
  })

  test('an unknown or missing sentinel degrades to $ANY, never a throw', () => {
    for (const bad of [undefined, null, '', 'nonsense', S('WAT'), 42, [1, 2]]) {
      ok(accepts({ a: 'anything' }, { a: canonToSpec(bad) }), 'accepts: ' + String(bad))
      ok(accepts({}, { a: canonToSpec(bad) }), 'absent ok: ' + String(bad))
    }
  })
})


describe('canonSpec: optionality', () => {

  test('a required field must be present', () => {
    ok(!accepts({}, { a: canonToSpec(S('STRING')) }))
  })

  test('an optional field may be absent, present, or null', () => {
    const spec = { a: canonToSpec(S('STRING'), true) }
    ok(accepts({}, spec))
    ok(accepts({ a: 'x' }, spec))
    ok(accepts({ a: null }, spec))
    ok(!accepts({ a: 7 }, spec), 'still typed when supplied')
  })

  test('optionalSpec does not nest a union inside a union', () => {
    // A union nested in a union is read as one alternative, so the members
    // stop matching. The flattening is what keeps this true.
    const spec = { a: optionalSpec(canonToSpec(ONE([S('STRING'), S('INTEGER')]))) }
    ok(accepts({}, spec))
    ok(accepts({ a: 'x' }, spec))
    ok(accepts({ a: 2 }, spec))
  })

  test('$ANY is not widened — it already admits an absent value', () => {
    strictEqual(optionalSpec(S('ANY')), S('ANY'))
  })
})


describe('canonSpec: the union struct reads', () => {

  test('a union is `$NOF` with a count of at least one', () => {
    deepStrictEqual(anyOf([S('NUMBER')]), [S('NOF'), { min: 1 }, S('NUMBER')])
    deepStrictEqual(canonToSpec(ONE([S('STRING'), S('INTEGER')])),
      [S('NOF'), { min: 1 }, S('STRING'), [S('EXACT'), ''], S('INTEGER')])
    deepStrictEqual(optionalSpec(S('BOOLEAN')), [S('NOF'), { min: 1 }, S('BOOLEAN'), S('NIL')])
  })

  test('any other count stays one alternative, not a union to flatten', () => {
    const exactlyOne = [S('NOF'), 1, S('STRING'), S('NUMBER')]
    deepStrictEqual(optionalSpec(exactlyOne), [S('NOF'), { min: 1 }, exactlyOne, S('NIL')])
  })

  test('a leftover `$ONE` is found wherever it sits, and not in a literal', () => {
    deepStrictEqual(oneUnionPaths({
      a: [S('ONE'), S('STRING')],
      b: { c: [S('NOF'), { min: 1 }, S('NUMBER')] },
      d: [S('EXACT'), S('ONE')],
    }), ['a.0'])
  })
})


describe('canonSpec: by-example defaults', () => {

  test('a default is read for its KIND, not its exact type', () => {
    // The defect this exists for: cost declares `unit: 0` and documents
    // 0.002, so reading the default as "integer" made the feature reject
    // its own documented value.
    ok(accepts({ a: 0.002 }, { a: byExampleSpec(0) }))
    ok(accepts({ a: 5 }, { a: byExampleSpec(0) }))
    ok(!accepts({ a: 'x' }, { a: byExampleSpec(0) }))
  })

  test('an empty-string default does not forbid the empty string', () => {
    ok(accepts({ a: '' }, { a: byExampleSpec('') }))
    ok(accepts({ a: 'set' }, { a: byExampleSpec('') }))
  })

  test('lists, maps and booleans keep their kind', () => {
    ok(accepts({ a: ['POST'] }, { a: byExampleSpec(['GET']) }))
    ok(accepts({ a: { x: 1 } }, { a: byExampleSpec({}) }))
    ok(accepts({ a: true }, { a: byExampleSpec(false) }))
    ok(!accepts({ a: 'GET' }, { a: byExampleSpec(['GET']) }))
  })

  test('null and a function default admit anything', () => {
    ok(accepts({ a: 'x' }, { a: byExampleSpec(null) }))
    ok(accepts({ a: 1 }, { a: byExampleSpec(() => 1) }))
  })
})


// A small entity in the shape apidef produces: canon sentinels on `type`,
// a `req` flag, `op` with points carrying params.
const ENT = {
  name: 'widget',
  fields: {
    id: { n: 'id', t: S('STRING'), r: true },
    size: { n: 'size', t: S('INTEGER'), r: false },
    label: { n: 'label', t: S('STRING'), r: false },
    retired: { n: 'retired', t: S('BOOLEAN'), r: false, a: false },
  },
  op: {
    create: { name: 'create' },
    load: { name: 'load' },
  },
}


describe('canonSpec: entity specs', () => {

  test('a record spec types the declared fields', () => {
    const spec = entityDataSpec(ENT)
    ok(accepts({ id: 'w1', size: 2, label: 'a' }, spec))
    ok(!accepts({ id: 'w1', size: 'two' }, spec), 'size is an integer')
    ok(!accepts({ size: 2 }, spec), 'id is required')
  })

  test('an optional field may be omitted', () => {
    ok(accepts({ id: 'w1' }, entityDataSpec(ENT)))
  })

  test('a record spec is OPEN: an undeclared key passes', () => {
    // A server that adds a field is not breaking its clients, and the model
    // is a snapshot of what the spec declared, not a closed-world promise.
    ok(accepts({ id: 'w1', brandNew: 'from the server' }, entityDataSpec(ENT)))
  })

  test('an inactive field is left out of the spec', () => {
    const spec: any = entityDataSpec(ENT)
    strictEqual(spec.retired, undefined)
  })

  test('an op spec follows opRequestShape, not the raw field list', () => {
    const create = entityOpSpec(ENT, 'create')
    ok(null != create)
    ok(accepts({ id: 'w1' }, create))
    ok(!accepts({ label: 'a' }, create), 'a required field is still required')
  })

  test('a create spec requires no field one of its routes does not send', () => {
    const req = { op: { create: { req: true } } }
    const route = (parent: string, bf: string[]) => ({
      bf, g: { params: [{ k: 'param', n: parent + '_id', t: '`$STRING`', r: true }] },
    })
    const create = entityOpSpec({
      name: 'approval',
      fields: {
        status: { n: 'status', t: '`$STRING`', ...req },
        approvals_required: { n: 'approvals_required', t: '`$INTEGER`', ...req },
      },
      op: { create: { points: [route('deployment', ['status']), route('merge', ['approvals_required'])] } },
    }, 'create')
    ok(accepts({ deployment_id: 'd', status: 'approved' }, create), 'the deployment call is refused')
    ok(accepts({ merge_id: 'm', approvals_required: 2 }, create), 'the merge call is refused')
  })

  test('an op the entity does not declare yields no spec', () => {
    strictEqual(entityOpSpec(ENT, 'remove'), null)
  })

  test('entitySpecs bundles the record and one spec per declared op', () => {
    const specs = entitySpecs(ENT)
    deepStrictEqual(Object.keys(specs).sort(), ['data', 'op'])
    deepStrictEqual(Object.keys(specs.op).sort(), ['create', 'load'])
  })

  describe('an op with actions beside its plain route', () => {

    const param = (n: string, t = 'STRING') => ({ k: 'param', n, t: S(t), r: true })
    const CLIP = {
      name: 'clip',
      fields: {
        id: { n: 'id', t: S('STRING') },
        title: { n: 'title', t: S('STRING'), op: { create: { req: true } } },
        size: { n: 'size', t: S('INTEGER'), r: false },
      },
      op: {
        create: {
          points: {
            1: { bf: ['title', 'size'], g: { params: [param('shelf_id')] } },
            2: { bf: ['reason', 'title'], g: { params: [param('id')] }, q: { $action: 'publish' } },
          },
        },
        load: {
          points: {
            1: { g: { params: [param('id')] } },
            2: { g: { params: [param('id')], header: [{ k: 'header', n: 'accept_as', or: 'Accept-As', t: S('STRING') }] },
              q: { $action: 'audio' } },
            3: { g: { params: [param('id')] }, q: { $action: 'raw' } },
          },
        },
      },
    }
    const held = (specs: any, opname: string, action?: string): any =>
      ({ ...specs.op[opname], ...(null == action ? {} : specs.action?.[opname]?.[action]) })

    test('each action states only where it differs from the plain call', () => {
      const { action } = entitySpecs(CLIP)
      deepStrictEqual(Object.keys(action!), ['create', 'load'])
      deepStrictEqual(Object.keys(action!.create.publish).sort(), ['id', 'reason', 'shelf_id', 'title'])
      deepStrictEqual(action!.load, { audio: { accept_as: S('ANY') } }, 'raw takes what the plain load does')
    })

    test('an action needs what its own route needs', () => {
      const specs = entitySpecs(CLIP)
      ok(!accepts({ id: 'c1' }, held(specs, 'create')), 'the plain create needs its shelf and a title')
      ok(accepts({ shelf_id: 's1', title: 'a' }, held(specs, 'create')))
      ok(accepts({ id: 'c1' }, held(specs, 'create', 'publish')))
      ok(!accepts({ shelf_id: 's1', title: 'a' }, held(specs, 'create', 'publish')), 'the action needs an id')
    })

    test('a field of the record keeps its type, and the action\'s own field takes any', () => {
      const publish = held(entitySpecs(CLIP), 'create', 'publish')
      ok(!accepts({ id: 'c1', title: 1 }, publish))
      ok(!accepts({ id: 'c1', size: 'two' }, publish))
      ok(accepts({ id: 'c1', reason: 1 }, publish))
      ok(accepts({ id: 'c1', reason: { why: 'ready' } }, publish))
    })

    test('an op made of actions alone has the one spec', () => {
      const { 1: _plain, ...points } = CLIP.op.create.points
      const specs = entitySpecs({ ...CLIP, op: { create: { points } } })
      strictEqual(specs.action, undefined)
      ok(accepts({ id: 'c1' }, specs.op.create))
    })
  })

  test('an entity with nothing declared validates everything', () => {
    const specs = entitySpecs({ name: 'empty' })
    ok(accepts({ anything: 1 }, specs.data))
    deepStrictEqual(specs.op, {})
  })
})


describe('canonSpec: validate seeds', () => {

  const field = (n: string, t: any, r = true) => ({ n, t, r })
  const ent = (...fields: any[]) =>
    ({ name: 'w', fields: Object.fromEntries(fields.map((f) => [f.n, f])) })

  test('the valid seed passes the record spec once the mock adds its id', () => {
    const e = ent(field('id', S('STRING')), field('name', S('STRING')),
      field('size', S('INTEGER')), field('note', S('STRING'), false),
      field('mix', ONE([S('STRING'), S('INTEGER')])))
    const seeds = validateSeeds(e)!
    deepStrictEqual(seeds.valid, { name: 'x', size: 1, mix: 'x' })
    ok(accepts({ ...seeds.valid, id: 'v1' }, entityDataSpec(e)))
    deepStrictEqual(seeds.invalid, { name: 1, size: 1, mix: 'x' })
    ok(!accepts({ ...seeds.invalid, id: 'v1' }, entityDataSpec(e)))
  })

  test('an optional field can carry the mistyped value', () => {
    const e = ent(field('label', S('STRING'), false))
    const seeds = validateSeeds(e)!
    deepStrictEqual(seeds.valid, {})
    ok(!accepts({ ...seeds.invalid, id: 'v1' }, entityDataSpec(e)))
  })

  test('the identity the entity declares is the mock\'s to write, as the id is', () => {
    const own = (t: any) => ({ ...ent(field('code', t), field('name', S('STRING'))), id: { field: 'code', name: 'id' } })
    const seeds = validateSeeds(own(S('STRING')))!
    deepStrictEqual(seeds, { valid: { name: 'x' }, invalid: { name: 1 } })
    ok(accepts({ ...seeds.valid, id: 'v1', code: 'v1' }, entityDataSpec(own(S('STRING')))))
    strictEqual(validateSeeds(own(S('INTEGER'))), null)
  })

  test('no field to mistype leaves only the valid seed', () => {
    deepStrictEqual(validateSeeds(ent(field('any', S('ANY')))), { valid: { any: 'x' }, invalid: null })
  })

  test('a non-string id, or a required field neither string nor number, has no seed', () => {
    strictEqual(validateSeeds(ent(field('id', S('INTEGER')))), null)
    strictEqual(validateSeeds(ent(field('flag', S('BOOLEAN')))), null)
  })
})
