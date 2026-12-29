/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */


import { KIT } from '@voxgig/apidef'

import { isIfMatch } from './opExample'
import { carriedItems, opPointAt, opReachable, opReachableAt } from './opShape'
import { pointSelect } from './sentArg'


type Unreachable = { flow: string, step: number, op: string }

// Ops whose generated call names the record it acts on.
const BY_ID = ['load', 'update', 'patch', 'remove']

// Ops after which the entity instance holds a record for later steps to read.
const STORES = ['create', 'load', 'update', 'patch']

// Ops a generated flow test can call; every TestEntity emits these alone.
const GENERATED = ['create', 'list', 'load', 'update', 'patch', 'remove']


// A generated flow test calls each step's op with its own match and data,
// the record's id where the op acts on one, and what the entity instance
// holds. A step whose op is absent, or whose call reaches no route, is
// switched off and marked unreachable for the live harness to resolve.
function guardFlowSteps(model: any, log?: any, dropped?: Set<string>): Unreachable[] {
  const kit = model?.main?.[KIT]
  const flows = kit?.flow
  const entities = kit?.entity
  if (null == flows || 'object' !== typeof flows || null == entities) {
    return []
  }

  const out: Unreachable[] = []
  const ungenerated: Unreachable[] = []

  for (const name of Object.keys(flows).sort()) {
    const flow = flows[name]
    const ent = entities[flow?.entity]
    if (null == ent || null == flow?.step || 'object' !== typeof flow.step) {
      continue
    }

    const fields = Object.values(ent.fields || {}).map((f: any) => f?.n).filter(Boolean)
    const held: string[] = []
    let stored = false
    const unremoved = new Set<string>()

    Object.values(flow.step).forEach((step: any, index: number) => {
      if (null == step || false === step.a) {
        return
      }

      // A check that a record is gone holds only if its remove was made.
      if ((step.v || []).some((v: any) => 'ItemNotExists' === v?.apply && unremoved.has(v.def?.ref))) {
        step.a = false
        step.unreachable = true
        out.push({ flow: name, step: index, op: step.o })
        return
      }

      // A step no emitter has a call for would vanish from the test unseen.
      if ('string' === typeof step.o && !GENERATED.includes(step.o)) {
        step.a = false
        step.ungenerated = true
        ungenerated.push({ flow: name, step: index, op: step.o })
        return
      }

      // A create sends the test's new record, which has no id yet.
      const own = [...Object.keys(step.m || {}), ...Object.keys(step.d || {})]
      const given = [
        ...own,
        ...(BY_ID.includes(step.o) ? ['id'] : []),
        ...(stored ? [...fields, ...held] : []),
        ...('create' === step.o ? fields.filter((f: string) => 'id' !== f) : []),
      ]

      const op = ent.op?.[step.o]
      const files: any[] = Array.isArray(step.f) ? step.f : []
      const reached = null != op && (0 < files.length ?
        files.every((file: any) => opReachableAt(op, given, String(file?.action ?? ''))) :
        opReachable(op, given))
      if (!reached) {
        step.a = false
        step.unreachable = true
        if ('remove' === step.o && null != step.i?.ref) unremoved.add(step.i.ref)
        out.push({ flow: name, step: index, op: step.o })
        return
      }

      held.push(...own)
      stored = stored || STORES.includes(step.o)
    })
  }

  // A step on an operation the project switched off is no surprise.
  const off = (s: Unreachable) => true === dropped?.has(flows[s.flow].entity + '.' + s.op)
  const switchedOff = [...ungenerated, ...out].filter(off)
  const ungen = ungenerated.filter((s) => !off(s))
  const unreached = out.filter((s) => !off(s))

  if (0 < switchedOff.length && log?.info) {
    log.info({
      point: 'flow-step-dropped',
      steps: switchedOff.map((s) => s.flow + '.' + s.step + ':' + s.op),
      note: 'flow step(s) ' + switchedOff.map((s) => s.flow + '#' + s.step + ' (' + s.op + ')').join(', ') +
        ' switched off: the model switches their operation off.',
    })
  }

  if (0 < ungen.length && log?.warn) {
    log.warn({
      point: 'flow-step-ungenerated',
      steps: ungen.map((s) => s.flow + '.' + s.step + ':' + s.op),
      note: 'flow step(s) ' + ungen.map((s) => s.flow + '#' + s.step + ' (' + s.op + ')').join(', ') +
        ' switched off: a generated flow test calls ' + GENERATED.join(', ') + ' and no other operation.',
    })
  }

  if (0 < unreached.length && log?.warn) {
    log.warn({
      point: 'flow-step-unreachable',
      steps: unreached.map((s) => s.flow + '.' + s.step + ':' + s.op),
      note: 'flow step(s) ' + unreached.map((s) => s.flow + '#' + s.step + ' (' + s.op + ')').join(', ') +
        ' switched off: the entity has no such operation, the call they make reaches no route of it, ' +
        'or they check a removal such a step was to make. ' +
        'Every route needs an action, or a path parameter the step does not give.',
    })
  }

  return out
}


// A file flow's step names its point by action, so it gives all that the point
// requires, where the definition reader wrote its path parameters alone. If-Match
// takes `*`, which refuses the first write of a file: that step is left out, and
// a read is compared only with what the flow wrote. A flow that moves nothing is off.
function fillFileSteps(kit: any): void {
  for (const flow of (Object.values(kit?.flow ?? {}) as any[]).filter((flow) => 'file' === flow?.kind)) {
    const steps = (Object.values(flow.step ?? {}) as any[]).filter((step) => Array.isArray(step?.f))
    const held = new Map<string, any>()
    for (const step of steps) {
      const op = 'create' === step.o ? undefined : kit.entity?.[flow.entity]?.op?.[step.o]
      step.f = step.f.map((file: any) => {
        const slot = String(file?.field ?? file?.action ?? '')
        const given = step.m ?? {}
        const point = opPointAt(op, Object.keys(given), String(file?.action ?? ''))
        const lacking: string[] = (pointSelect(point)?.exist ?? []).filter((name: string) => null == given[name])
        const tag = carriedItems([point]).find((it) => isIfMatch(it) && lacking.includes(it.name))?.name

        if (null != tag && 'put' === file?.dir && 'field' !== file.via && !held.has(slot)) {
          step.a = false
          step.untagged = true
        }
        else if (0 < lacking.length) {
          step.m = { ...given, ...Object.fromEntries(lacking.map((name) => [name, tag === name ? '*' : name + '01'])) }
        }

        if ('put' === file?.dir && false !== step.a) {
          held.set(slot, file.seed)
        }
        if ('get' !== file?.dir || held.get(slot) === file.seed) {
          return file
        }
        const { size: _size, seed: _seed, ...read } = file
        return read
      })
    }
    if (steps.every((step) => false === step.a)) {
      flow.active = false
    }
  }
}


// The writes that `fillFileSteps` left out: no generated test makes them.
function warnUntaggedWrites(model: any, log: any): string[] {
  const flows = model?.main?.[KIT]?.flow ?? {}
  const left = Object.keys(flows).sort().flatMap((name) =>
    (Object.values(flows[name]?.step ?? {}) as any[]).flatMap((step, i) =>
      true === step?.untagged ? [name + '#' + i + ' (' + step.o + ')'] : []))

  if (0 < left.length) {
    log?.warn?.({
      point: 'flow-step-untagged', steps: left,
      note: 'flow step(s) ' + left.join(', ') + ' switched off: the endpoint requires If-Match, ' +
        'and no step before stores the file whose entity tag it would give. No generated test writes that file.',
    })
  }
  return left
}


export type {
  Unreachable,
}

export {
  fillFileSteps,
  guardFlowSteps,
  warnUntaggedWrites,
}
