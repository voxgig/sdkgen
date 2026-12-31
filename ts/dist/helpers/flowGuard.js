"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.fillFileSteps = fillFileSteps;
exports.guardFlowSteps = guardFlowSteps;
exports.leftWrites = leftWrites;
exports.warnLeftWrites = warnLeftWrites;
const apidef_1 = require("@voxgig/apidef");
const opExample_1 = require("./opExample");
const opShape_1 = require("./opShape");
const pointPath_1 = require("./pointPath");
const sentArg_1 = require("./sentArg");
// Ops whose generated call names the record it acts on.
const BY_ID = ['load', 'update', 'patch', 'remove'];
// Ops after which the entity instance holds a record for later steps to read.
const STORES = ['create', 'load', 'update', 'patch'];
// Ops a generated flow test can call; every TestEntity emits these alone.
const GENERATED = ['create', 'list', 'load', 'update', 'patch', 'remove'];
// A generated flow test calls each step's op with its own match and data,
// the record's id where the op acts on one, and what the entity instance
// holds. A step whose op is absent, or whose call reaches no route, is
// switched off and marked unreachable for the live harness to resolve.
function guardFlowSteps(model, log, dropped) {
    const kit = model?.main?.[apidef_1.KIT];
    const flows = kit?.flow;
    const entities = kit?.entity;
    if (null == flows || 'object' !== typeof flows || null == entities) {
        return [];
    }
    const out = [];
    const ungenerated = [];
    for (const name of Object.keys(flows).sort()) {
        const flow = flows[name];
        const ent = entities[flow?.entity];
        if (null == ent || null == flow?.step || 'object' !== typeof flow.step) {
            continue;
        }
        const fields = Object.values(ent.fields || {}).map((f) => f?.n).filter(Boolean);
        const held = [];
        let stored = false;
        const unremoved = new Set();
        Object.values(flow.step).forEach((step, index) => {
            if (null == step || false === step.a) {
                return;
            }
            // A check that a record is gone holds only if its remove was made.
            if ((step.v || []).some((v) => 'ItemNotExists' === v?.apply && unremoved.has(v.def?.ref))) {
                step.a = false;
                step.unreachable = true;
                out.push({ flow: name, step: index, op: step.o });
                return;
            }
            // A step no emitter has a call for would vanish from the test unseen.
            if ('string' === typeof step.o && !GENERATED.includes(step.o)) {
                step.a = false;
                step.ungenerated = true;
                ungenerated.push({ flow: name, step: index, op: step.o });
                return;
            }
            // A create sends the test's new record, which has no id yet.
            const own = [...Object.keys(step.m || {}), ...Object.keys(step.d || {})];
            const given = [
                ...own,
                ...(BY_ID.includes(step.o) ? ['id'] : []),
                ...(stored ? [...fields, ...held] : []),
                ...('create' === step.o ? fields.filter((f) => 'id' !== f) : []),
            ];
            const op = ent.op?.[step.o];
            const files = Array.isArray(step.f) ? step.f : [];
            const reached = null != op && (0 < files.length ?
                files.every((file) => (0, opShape_1.opReachableAt)(op, given, String(file?.action ?? '')) &&
                    fileReached(step, file, (0, opShape_1.filePointAt)(op, given, file))) :
                (0, opShape_1.opReachable)(op, given));
            if (!reached) {
                step.a = false;
                step.unreachable = true;
                if ('remove' === step.o && null != step.i?.ref)
                    unremoved.add(step.i.ref);
                out.push({ flow: name, step: index, op: step.o });
                return;
            }
            held.push(...own);
            stored = stored || STORES.includes(step.o);
        });
    }
    // A step on an operation the project switched off is no surprise.
    const off = (s) => true === dropped?.has(flows[s.flow].entity + '.' + s.op);
    const switchedOff = [...ungenerated, ...out].filter(off);
    const ungen = ungenerated.filter((s) => !off(s));
    const unreached = out.filter((s) => !off(s));
    if (0 < switchedOff.length && log?.info) {
        log.info({
            point: 'flow-step-dropped',
            steps: switchedOff.map((s) => s.flow + '.' + s.step + ':' + s.op),
            note: 'flow step(s) ' + switchedOff.map((s) => s.flow + '#' + s.step + ' (' + s.op + ')').join(', ') +
                ' switched off: the model switches their operation off.',
        });
    }
    if (0 < ungen.length && log?.warn) {
        log.warn({
            point: 'flow-step-ungenerated',
            steps: ungen.map((s) => s.flow + '.' + s.step + ':' + s.op),
            note: 'flow step(s) ' + ungen.map((s) => s.flow + '#' + s.step + ' (' + s.op + ')').join(', ') +
                ' switched off: a generated flow test calls ' + GENERATED.join(', ') + ' and no other operation.',
        });
    }
    if (0 < unreached.length && log?.warn) {
        log.warn({
            point: 'flow-step-unreachable',
            steps: unreached.map((s) => s.flow + '.' + s.step + ':' + s.op),
            note: 'flow step(s) ' + unreached.map((s) => s.flow + '#' + s.step + ' (' + s.op + ')').join(', ') +
                ' switched off: the entity has no such operation, the call they make reaches no route of it, ' +
                'or they check a removal such a step was to make. ' +
                'Every route needs an action, or a path parameter the step does not give, ' +
                'or answers a file, which its slot reads.',
        });
    }
    return out;
}
// A slot's step calls its handle, and any other the operation, as a create always does,
// which takes no endpoint that answers a file.
function fileReached(step, file, point) {
    return !(0, opShape_1.answersBytes)(point) || ('slot' === file.via && 'create' !== step.o);
}
// A file flow's step names its point by action, so it gives all that the point requires,
// where the definition reader wrote path parameters alone: an argument keeps the value a
// step before gave it, and a write takes a field from the record it made (`flow.asked`).
// If-Match takes `*`, which refuses the first write of a file: that step is left out, as is
// a write that finds its record by what no step stored. A flow that moves nothing is off.
function fillFileSteps(kit) {
    for (const flow of Object.values(kit?.flow ?? {}).filter((flow) => 'file' === flow?.kind)) {
        const ent = kit.entity?.[flow.entity];
        const steps = Object.values(flow.step ?? {}).filter((step) => null != step);
        const fields = Object.values(ent?.fields ?? {}).map((field) => field?.n)
            .filter((name) => 'id' !== name);
        const held = new Map();
        const values = {};
        const asked = {};
        let record = [];
        let made = [];
        for (const step of steps.filter((step) => false !== step.a)) {
            const creates = 'create' === step.o;
            const op = ent?.op?.[step.o];
            record = creates ? fields : record;
            const own = STORES.includes(step.o) && 'load' !== step.o ? record : [];
            const files = Array.isArray(step.f) ? step.f : [];
            const moved = (0 < files.length ? files : [{}]).map((file) => {
                const slot = String(file.field ?? file.action ?? '');
                const given = [...Object.keys(step.m ?? {}), ...own];
                const point = (0, opShape_1.filePointAt)(op, given, file);
                const asks = (0, sentArg_1.pointSelect)(point)?.exist ?? [];
                const lacking = asks.filter((name) => !given.includes(name));
                const value = (name) => values[name] ?? ('id' === name ? flow.entity : name) + '01';
                for (const name of asks.filter((name) => own.includes(name) && null == step.m?.[name])) {
                    asked[name] = value(name);
                }
                const tag = creates ? undefined :
                    (0, opShape_1.carriedItems)([point]).find((it) => (0, opExample_1.isIfMatch)(it) && lacking.includes(it.name))?.name;
                if (null != tag && 'put' === file.dir && 'field' !== file.via && !held.has(slot)) {
                    step.a = false;
                    step.untagged = true;
                }
                else if (0 < lacking.length) {
                    step.m = { ...step.m, ...Object.fromEntries(lacking.map((name) => [name, tag === name ? '*' : value(name)])) };
                }
                // A text body runs live only, so the mock looks for no record.
                const unheld = 'put' !== file.dir || 'slot' === file.via || 'text' === file.content || creates ? [] :
                    requiredQuery(op).filter((name) => null != step.m?.[name] && ![...record, ...made].includes(name));
                if (0 < unheld.length) {
                    step.a = false;
                    step.unheld = unheld;
                }
                if ('put' === file.dir && false !== step.a) {
                    held.set(slot, file.seed);
                }
                // The mock answers a read whose path names no record by the first one it holds.
                const first = 'get' === file.dir && 'slot' === file.via && null != point &&
                    !(0, pointPath_1.pointParts)(point).some((part) => /^\{[^{}\/]+\}$/.test(part));
                if ('get' !== file.dir || (!first && held.get(slot) === file.seed)) {
                    return file;
                }
                const { size: _size, seed: _seed, ...read } = file;
                return first ? { ...read, first } : read;
            });
            if (0 < files.length) {
                step.f = moved;
            }
            Object.assign(values, step.m);
            made = creates ? Object.keys(step.m ?? {}) : made;
        }
        if (0 < Object.keys(asked).length) {
            flow.asked = asked;
        }
        if (steps.every((step) => !Array.isArray(step.f) || false === step.a)) {
            flow.active = false;
        }
    }
}
// The query arguments by which the mock finds the record that an operation's call names.
function requiredQuery(op) {
    return ((0, opShape_1.activeArgs)((0, opShape_1.ownPoint)((0, opShape_1.selectablePoints)(op))?.g).query ?? [])
        .filter((arg) => true === arg.r && 'id' !== arg.n).map((arg) => arg.n);
}
// Why `fillFileSteps` left a write out, by the mark it gave the step.
const LEFT_OUT = {
    untagged: () => 'its endpoint requires If-Match, and no step before stores the file whose entity tag it would give',
    unheld: (step) => 'its endpoint finds the record by ' + step.unheld.join(' and ') + ', which no step before stores',
};
// The writes a file flow's test leaves out, as it prints them.
function leftWrites(flow) {
    return Object.values(flow?.step ?? {}).flatMap((step) => Object.keys(LEFT_OUT).filter((mark) => null != step?.[mark])
        .map((mark) => step.o + ' left out: ' + LEFT_OUT[mark](step)));
}
function warnLeftWrites(model, log) {
    const flows = model?.main?.[apidef_1.KIT]?.flow ?? {};
    return Object.keys(LEFT_OUT).flatMap((mark) => {
        const left = Object.keys(flows).sort().flatMap((name) => Object.values(flows[name]?.step ?? {})
            .flatMap((step, i) => null == step?.[mark] ? [] : [[name + '#' + i + ' (' + step.o + ')', LEFT_OUT[mark](step)]]));
        if (0 < left.length) {
            log?.warn?.({
                point: 'flow-step-' + mark, steps: left.map(([at]) => at),
                note: 'flow step(s) switched off, so no generated test writes that file: ' +
                    left.map((it) => it.join(': ')).join('; ') + '.',
            });
        }
        return left.map(([at]) => at);
    });
}
//# sourceMappingURL=flowGuard.js.map