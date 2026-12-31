"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.SPEC_STRING = void 0;
exports.alternatives = alternatives;
exports.anyOf = anyOf;
exports.byExampleSpec = byExampleSpec;
exports.canonToSpec = canonToSpec;
exports.isAnyOf = isAnyOf;
exports.oneUnionPaths = oneUnionPaths;
exports.optionalSpec = optionalSpec;
exports.plainValue = plainValue;
exports.entityDataSpec = entityDataSpec;
exports.entityOpSpec = entityOpSpec;
exports.entitySpecs = entitySpecs;
exports.sentinel = sentinel;
exports.validateSeeds = validateSeeds;
const jostraca_1 = require("jostraca");
const canonType_1 = require("./canonType");
const opShape_1 = require("./opShape");
const media_1 = require("./media");
// Backtick-wrapped, as the model and struct write an injection. Built per
// call, not written literally: no editor can lose the backticks, and a module
// reaching this one through an import cycle calls it before any constant exists.
function sentinel(name) {
    const bt = String.fromCharCode(96);
    return bt + '$' + name + bt;
}
const S_NOF = sentinel('NOF');
const S_ONE = sentinel('ONE');
const S_EXACT = sentinel('EXACT');
const S_NIL = sentinel('NIL');
const S_ANY = sentinel('ANY');
const S_STRING = sentinel('STRING');
const S_NULL = sentinel('NULL');
const S_OPEN = sentinel('OPEN');
const CANON_STRUCT = {
    INTEGER: sentinel('INTEGER'),
    NUMBER: sentinel('NUMBER'),
    BOOLEAN: sentinel('BOOLEAN'),
    NULL: sentinel('NULL'),
    ARRAY: sentinel('LIST'),
    OBJECT: sentinel('MAP'),
    ANY: S_ANY,
};
// A union: with this count, `$NOF` admits a value when at least one of the
// alternatives does.
function anyOf(alts) {
    return [S_NOF, { min: 1 }, ...alts];
}
function isAnyOf(spec) {
    if (!Array.isArray(spec) || S_NOF !== spec[0]) {
        return false;
    }
    const count = spec[1];
    return null != count && 'object' === typeof count && !Array.isArray(count) &&
        1 === Object.keys(count).length && 1 === count.min;
}
const SPEC_STRING = anyOf([S_STRING, [S_EXACT, '']]);
exports.SPEC_STRING = SPEC_STRING;
// Flatten a spec into the alternatives of a union, so that widening a value
// that is ALREADY a union does not nest one union inside another. Any other
// count is a constraint of its own, and stays one alternative.
function alternatives(spec) {
    return isAnyOf(spec) ? spec.slice(2) : [spec];
}
function optionalSpec(spec) {
    if (S_ANY === spec) {
        return spec;
    }
    return anyOf([...alternatives(spec), S_NIL]);
}
// The plainest value of each kind a sentinel names. One it lists no value for
// takes none that JSON can write, as a function does.
const PLAIN = {
    [S_STRING]: (name) => '<' + name + '>',
    [S_ANY]: (name) => '<' + name + '>',
    [sentinel('INTEGER')]: () => 1,
    [sentinel('NUMBER')]: () => 1,
    [sentinel('DECIMAL')]: () => 1,
    [sentinel('BOOLEAN')]: () => false,
    [sentinel('LIST')]: () => [],
    [sentinel('MAP')]: () => ({}),
};
// The plainest value a spec takes, text as `<name>`; undefined for none.
function plainValue(spec, name) {
    if ('string' === typeof spec) {
        return '' === spec ? '<' + name + '>' : /^`\$/.test(spec) ? PLAIN[spec]?.(name) : spec;
    }
    if (Array.isArray(spec)) {
        const [op, ...rest] = spec;
        if (S_NOF === op || S_EXACT === op) {
            return (S_NOF === op ? rest.slice(1).map((alt) => plainValue(alt, name)) : rest)
                .find((val) => null != val && '' !== val);
        }
        return sentinel('CHILD') === op ? [] :
            spec.map((item, i) => plainValue(item, specPath(name, i)));
    }
    if (null != spec && 'object' === typeof spec) {
        return Object.fromEntries(Object.entries(spec).filter(([key]) => !key.startsWith('`$'))
            .map(([key, val]) => [key, plainValue(val, specPath(name, key))])
            .filter(([, val]) => null != val));
    }
    return spec;
}
function specPath(path, step) {
    return '' === path ? String(step) : path + '.' + step;
}
// Where a spec names `$ONE`, which struct's `validate` refuses the spec over.
function oneUnionPaths(spec, path = '') {
    if (S_ONE === spec) {
        return [path || '(top)'];
    }
    if (Array.isArray(spec)) {
        return S_EXACT === spec[0] ? [] :
            spec.flatMap((item, i) => oneUnionPaths(item, specPath(path, i)));
    }
    if (null != spec && 'object' === typeof spec) {
        return Object.entries(spec).flatMap(([key, val]) => oneUnionPaths(val, specPath(path, key)));
    }
    return [];
}
function canonToSpec(type, optional) {
    let spec;
    if (Array.isArray(type)) {
        // The model's union, apidef's `['`$ONE`', [members]]` rather than struct's.
        // Its members are spliced in flat, since one may itself be a union.
        if ('ONE' === (0, canonType_1.canonKey)(type[0]) && Array.isArray(type[1])) {
            const members = [];
            for (const member of type[1].filter((m) => 'BINARY' !== (0, canonType_1.canonKey)(m))) {
                for (const alt of alternatives(canonToSpec(member))) {
                    if (members.indexOf(alt) < 0 || 'string' !== typeof alt) {
                        members.push(alt);
                    }
                }
            }
            if (0 <= members.indexOf(S_NULL) && members.indexOf(S_NIL) < 0) {
                members.push(S_NIL);
            }
            spec = 0 === members.length ? S_ANY : anyOf(members);
        }
        else {
            // An array-shaped sentinel that is not a union is a shape this mapper
            // has not met. `$ANY` over a guess.
            spec = S_ANY;
        }
    }
    else {
        const key = (0, canonType_1.canonKey)(type);
        spec = ['STRING', 'BINARY'].includes(key) ? SPEC_STRING : (CANON_STRUCT[key] ?? S_ANY);
    }
    return optional ? optionalSpec(spec) : spec;
}
function entityDataSpec(ent) {
    const spec = { [S_OPEN]: true };
    const fields = (ent && ent.fields) ? (0, jostraca_1.each)(ent.fields) : [];
    for (const f of fields) {
        if (null == f || null == f.n || false === f.a) {
            continue;
        }
        spec[f.n] = canonToSpec(f.t, false === f.r);
    }
    return spec;
}
function itemSpec(it) {
    return null == it.in ? canonToSpec(it.type, it.optional) : S_ANY;
}
function entityOpSpec(ent, opname) {
    // The content of a raw body never reaches validation.
    const items = (0, opShape_1.opTypeShape)(ent, opname).items.filter((it) => media_1.RAW_BODY !== it.name);
    if (0 === items.length) {
        return null;
    }
    return Object.fromEntries([[S_OPEN, true], ...items.map((it) => [it.name, itemSpec(it)])]);
}
// What each action of an op takes otherwise than the plain call does: the
// runtime lays it over the op's spec.
function entityActionSpecs(ent, opname, opspec) {
    const { items, actions } = (0, opShape_1.opTypeShape)(ent, opname);
    const plain = new Map(items.filter((it) => media_1.RAW_BODY !== it.name).map((it) => [it.name, it]));
    const specs = actions.map(({ action, items: own }) => {
        // An action's own body names its fields, and leaves their types to the record's.
        const takes = [...[...plain.values()].map((it) => ({ ...it, optional: true })),
            ...own.filter((it) => 'body' !== it.in || !plain.has(it.name))];
        const spec = Object.fromEntries(takes.map((it) => [it.name, itemSpec(it)]));
        return [action, Object.fromEntries(Object.entries(spec)
                .filter(([name, val]) => JSON.stringify(val) !== JSON.stringify(opspec[name])))];
    });
    return Object.fromEntries(specs.filter(([_action, spec]) => 0 < Object.keys(spec).length));
}
// Every spec one entity needs at runtime. An entity with no fields and no ops
// yields `{ data: {$OPEN} }`, which validates everything — the honest answer
// for a model that says nothing, and cheaper for the runtime than a branch.
function entitySpecs(ent) {
    const op = {};
    const action = {};
    const ops = (ent && ent.op) || {};
    for (const opname of Object.keys(ops).sort()) {
        const opspec = entityOpSpec(ent, opname);
        if (null != opspec) {
            op[opname] = opspec;
            const own = entityActionSpecs(ent, opname, opspec);
            if (0 < Object.keys(own).length) {
                action[opname] = own;
            }
        }
    }
    return { data: entityDataSpec(ent), op, ...(0 < Object.keys(action).length ? { action } : {}) };
}
// Records a test can seed for the validate feature to check on a list
// response: one the entity's record spec admits, and one with a declared
// field mistyped. Only strings and numbers, which every target writes the
// same way. The test mock gives a seeded record its key as `id` and as the
// identity field the entity declares.
function validateSeeds(ent) {
    const S_NUMBERS = [sentinel('NUMBER'), sentinel('INTEGER')];
    const stringy = (alt) => S_STRING === alt || (Array.isArray(alt) && S_EXACT === alt[0] && 'string' === typeof alt[1]);
    const valid = {};
    let mistyped = null;
    for (const [name, node] of Object.entries(entityDataSpec(ent))) {
        if (S_OPEN === name) {
            continue;
        }
        const alts = alternatives(node);
        const str = alts.some((a) => S_ANY === a || S_STRING === a);
        const num = alts.some((a) => S_ANY === a || S_NUMBERS.includes(a));
        if ('id' === name || ent.id?.field === name) {
            if (!str) {
                return null;
            }
            continue;
        }
        if (!alts.includes(S_NIL)) {
            if (str) {
                valid[name] = 'x';
            }
            else if (num) {
                valid[name] = 1;
            }
            else {
                return null;
            }
        }
        const scalar = alts.every((a) => S_NIL === a || stringy(a) || S_NUMBERS.includes(a));
        if (null == mistyped && scalar && str !== num) {
            mistyped = [name, str ? 1 : 'x'];
        }
    }
    return {
        valid,
        invalid: null == mistyped ? null : { ...valid, [mistyped[0]]: mistyped[1] },
    };
}
function byExampleSpec(val) {
    if (null == val) {
        return S_ANY;
    }
    if (Array.isArray(val)) {
        return sentinel('LIST');
    }
    const t = typeof val;
    if ('string' === t) {
        return SPEC_STRING;
    }
    if ('number' === t) {
        // `$NUMBER` admits integer and decimal alike; `$INTEGER` would re-impose
        // exactly the trap this function exists to remove.
        return sentinel('NUMBER');
    }
    if ('boolean' === t) {
        return sentinel('BOOLEAN');
    }
    if ('function' === t) {
        return S_ANY;
    }
    return sentinel('MAP');
}
//# sourceMappingURL=canonSpec.js.map