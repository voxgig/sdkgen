"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ROLE_IDS = exports.KIND_SLOTS = exports.EXCHANGE_IDS = exports.EXCHANGE_FEATURE = void 0;
exports.applyBinding = applyBinding;
exports.bindCredentials = bindCredentials;
exports.everyScheme = everyScheme;
exports.optionRead = optionRead;
exports.primaryBasic = primaryBasic;
exports.primaryBinding = primaryBinding;
exports.refuseRequiredCredentials = refuseRequiredCredentials;
exports.schemeKind = schemeKind;
exports.slotPaths = slotPaths;
const utility_1 = require("../utility");
// Each kind's slots, and the record a slot reads where the API declares one
// scheme of the kind.
const KIND_SLOTS = {
    apikey: [['key', 'apikey']],
    bearer: [['token', 'token']],
    basic: [['user', 'username'], ['pass', 'password']],
    hmac: [['id', 'key.id'], ['secret', 'key.secret']],
};
exports.KIND_SLOTS = KIND_SLOTS;
// Where a caller set a scheme's first and second slot in sdkgen 4.
const SLOT_WAS = ['apikey', 'secret'];
const ROLE_IDS = Object.values(KIND_SLOTS).flatMap((slots) => slots.map(([, id]) => id));
exports.ROLE_IDS = ROLE_IDS;
// The credentials the secrets feature's exchange reads.
const EXCHANGE_IDS = ['client.id', 'client.secret', 'client.scope', 'refresh'];
exports.EXCHANGE_IDS = EXCHANGE_IDS;
const EXCHANGE_FEATURE = 'secrets';
exports.EXCHANGE_FEATURE = EXCHANGE_FEATURE;
const SLOT_DESC = {
    key: 'The API key the `{scheme}` security scheme sends.',
    token: 'The bearer token the `{scheme}` security scheme sends.',
    user: 'The user name the `{scheme}` security scheme sends as an HTTP Basic credential.',
    pass: 'The password the `{scheme}` security scheme sends with the user name.',
    id: 'The id of the key the `{scheme}` security scheme signs with.',
    secret: 'The secret the `{scheme}` security scheme signs with.',
};
const BEARER_TYPES = ['http', 'oauth2', 'openidconnect'];
function isMap(v) {
    return null != v && 'object' === typeof v && !Array.isArray(v);
}
function lower(v) {
    return 'string' === typeof v ? v.toLowerCase() : '';
}
function text(v) {
    return 'string' === typeof v ? v : '';
}
function declaresBasic(s) {
    const type = lower(s?.type);
    return 'basic' === type || ('http' === type && 'basic' === lower(s?.prefix));
}
// The project's `main.kit.config.auth.basic` corrects the primary.
function primaryBasic(kit) {
    const own = kit?.config?.auth?.basic;
    return true === own ? true : false === own ? false : declaresBasic(kit?.info?.security);
}
// Where the primary is placed, the project's `main.kit.config.auth.in` first,
// as the rule `main.kit.fact.auth.in` reads it.
function primaryIn(kit) {
    const own = lower(kit?.config?.auth?.in);
    const declared = lower(kit?.info?.security?.in);
    return '' !== own ? own : '' !== declared ? declared : 'header';
}
// Basic joins user and password in the Authorization header, so a Basic
// scheme placed anywhere else sends one credential, as a key.
function schemeKind(s, basic) {
    const type = lower(s?.type);
    if ('hmac' === type) {
        return 'hmac';
    }
    if (true === s?.primary ? basic : declaresBasic(s) && 'header' === (lower(s?.in) || 'header')) {
        return 'basic';
    }
    return BEARER_TYPES.includes(type) && !declaresBasic(s) ? 'bearer' : 'apikey';
}
// Every scheme the security alternatives name, the primary first, each once:
// whether a kind is shared counts them all, sent or not.
function everyScheme(info) {
    const security = info?.security;
    if (!isMap(security)) {
        return [];
    }
    const sets = Array.isArray(security.alternatives) ? security.alternatives : [];
    const seen = new Set();
    return [{ ...security, primary: true }, ...sets.flat()].filter((s) => {
        const name = text(s?.scheme);
        const keep = isMap(s) && (true === s.primary || ('' !== name && !seen.has(name)));
        seen.add(name);
        return keep;
    });
}
// A scheme's declared name as an option id: lower case, letters and digits.
function wordName(name) {
    const word = name.toLowerCase().replace(/[^a-z0-9]/g, '');
    return /^[0-9]/.test(word) ? 'n' + word : word;
}
function refuse(msg) {
    throw new utility_1.SdkGenError('sdkgen options: ' + msg);
}
function isStringRecord(rec) {
    return '`$STRING`' === rec.type || (undefined === rec.type && 'string' === typeof rec.default);
}
// `main.kit.config.auth.bind`: under a declared scheme, each slot and the id
// of the active string option it reads.
function projectBind(kit, every, kinds, records) {
    const bind = kit?.config?.auth?.bind;
    if (undefined === bind || null === bind) {
        return {};
    }
    const at = 'main.kit.config.auth.bind';
    if (!isMap(bind)) {
        refuse(at + ' is not a map of scheme names.');
    }
    const declared = every.map((s) => text(s.scheme)).filter((n) => '' !== n);
    for (const scheme of Object.keys(bind)) {
        if (!kinds.has(scheme)) {
            refuse(at + ' names the security scheme `' + scheme + '`, which the API does not ' +
                'declare: it declares ' + (0 === declared.length ? 'none' : declared.join(', ')) + '.');
        }
        const slots = KIND_SLOTS[kinds.get(scheme)].map(([slot]) => slot);
        if (!isMap(bind[scheme])) {
            refuse(at + '.' + scheme + ' is not a map of slots: its slots are ' + slots.join(', ') + '.');
        }
        for (const slot of Object.keys(bind[scheme])) {
            if (!slots.includes(slot)) {
                refuse(at + '.' + scheme + ' names the slot `' + slot + '`, which a ' +
                    kinds.get(scheme) + ' scheme does not have: its slots are ' + slots.join(', ') + '.');
            }
            const id = bind[scheme][slot];
            const rec = records.find((r) => id === r.name);
            if ('string' !== typeof id || null == rec || !rec.active || !isStringRecord(rec)) {
                refuse(at + '.' + scheme + '.' + slot + ' names ' + JSON.stringify(id) + ', which is ' +
                    'not an active string option: bind it to the id of a credential record, or declare ' +
                    'one under main.kit.option.');
            }
        }
    }
    return bind;
}
// The records each listed scheme reads, by the default binding and the
// project's own; a derived id another holds takes the next free number.
function bindCredentials(kit, listed, records) {
    const basic = primaryBasic(kit) && 'header' === primaryIn(kit);
    const every = everyScheme(kit?.info);
    const kinds = new Map(every.map((s) => [text(s.scheme), schemeKind(s, basic)]));
    const count = new Map();
    for (const kind of kinds.values()) {
        count.set(kind, (count.get(kind) ?? 0) + 1);
    }
    const bind = projectBind(kit, every, kinds, records);
    const kind = listed.map((s) => schemeKind(s, basic));
    const slot = listed.map(() => ({}));
    const assigned = new Set();
    const derive = [];
    listed.forEach((s, i) => {
        const name = text(s.scheme);
        const own = isMap(bind[name]) ? bind[name] : {};
        const shared = 1 < (count.get(kind[i]) ?? 0);
        const free = [];
        KIND_SLOTS[kind[i]].forEach(([slotname, role], at) => {
            if ('string' === typeof own[slotname]) {
                slot[i][slotname] = own[slotname];
            }
            else if (!shared) {
                slot[i][slotname] = role;
            }
            else {
                free.push([slotname, at]);
                return;
            }
            assigned.add(slot[i][slotname]);
        });
        if (0 < free.length) {
            derive.push({ at: i, base: wordName(name), slots: free });
        }
    });
    // An id of any record but the kind's own is taken, and so is its first key.
    const taken = new Set(records.flatMap((rec) => [rec.name, rec.path.split('.')[0]]));
    const renamed = [];
    for (const { at, base, slots } of derive) {
        const two = 1 < KIND_SLOTS[kind[at]].length;
        const roles = KIND_SLOTS[kind[at]].map(([, role]) => role);
        const ids = (b) => slots.map(([slotname]) => two ? b + '.' + slotname : b);
        const clash = (b) => '' === b || ids(b).some((id) => assigned.has(id) ||
            (!roles.includes(id) && (taken.has(id) || taken.has(id.split('.')[0]))));
        let chosen = base;
        for (let n = 2; clash(chosen); n++) {
            chosen = ('' === base ? kind[at] : base) + n;
        }
        if (chosen !== base) {
            renamed.push({ scheme: text(listed[at].scheme), from: '' === base ? '' : ids(base)[0],
                to: ids(chosen)[0] });
        }
        slots.forEach(([slotname]) => {
            const id = two ? chosen + '.' + slotname : chosen;
            slot[at][slotname] = id;
            assigned.add(id);
        });
    }
    const implicit = 0 === listed.length && true === kit?.config?.auth?.active ?
        implicitKind(kit, basic) : '';
    return { kind, slot, implicit, renamed };
}
// With no scheme declared, the project's configuration is sent as the kind
// whose shape it has: Basic, `Authorization: Bearer`, else a key.
function implicitKind(kit, basic) {
    const name = lower(kit?.config?.auth?.name);
    return basic ? 'basic' : 'bearer' === lower(kit?.config?.auth?.prefix) &&
        'header' === primaryIn(kit) && ('' === name || 'authorization' === name) ? 'bearer' : 'apikey';
}
// The primary's kind and the records its slots read.
function primaryBinding(binding) {
    return 0 < binding.kind.length ? { kind: binding.kind[0], slot: binding.slot[0] } :
        '' === binding.implicit ? { kind: '', slot: {} } : {
            kind: binding.implicit,
            slot: Object.fromEntries(KIND_SLOTS[binding.implicit]),
        };
}
// The records the binding adds, and every credential nothing reads switched
// off, so an SDK carries only those its schemes and features use. A scheme's
// record nothing reads carries what a caller who sets it is told.
function applyBinding(records, listed, binding, features, suppressed = false) {
    const byId = new Map(records.map((rec) => [rec.name, rec]));
    const added = [];
    binding.slot.forEach((slots, i) => {
        KIND_SLOTS[binding.kind[i]].forEach(([slotname], at) => {
            const id = slots[slotname];
            if (byId.has(id)) {
                return;
            }
            const rec = {
                name: id, active: true, path: id,
                was: SLOT_WAS[at] === id ? [] : [SLOT_WAS[at]],
                default: '', required: false, secret: true, group: 'credential',
                desc: SLOT_DESC[slotname].replace('{scheme}', text(listed[i].scheme)),
                reason: '', target: [],
            };
            byId.set(id, rec);
            added.push(rec);
        });
    });
    const bound = new Set([...binding.slot.flatMap((slots) => Object.values(slots)),
        ...Object.values(primaryBinding(binding).slot)]);
    const secrets = true === features?.[EXCHANGE_FEATURE]?.active;
    const unused = [];
    for (const rec of records) {
        if (!optionRead(rec.name, secrets, bound) && rec.active) {
            rec.active = false;
            rec.unused = '';
            unused.push(rec);
        }
    }
    const reason = unusedReason([...records, ...added], bound, 0 < listed.length, suppressed);
    for (const rec of unused.filter((r) => ROLE_IDS.includes(r.name))) {
        rec.unused = reason;
    }
    return added;
}
// That the API declares no credential, that the SDK sends none, or the
// options it is set with.
function unusedReason(records, bound, declared, suppressed) {
    const paths = records.filter((rec) => rec.active && bound.has(rec.name))
        .map((rec) => rec.path).sort();
    if (!declared && 0 === paths.length) {
        return 'this API declares no credential';
    }
    if (suppressed || 0 === paths.length) {
        return 'this SDK sends no credential';
    }
    return 'this API\'s credential is set with the ' + wordList(paths) + ' option' +
        (1 < paths.length ? 's' : '');
}
function wordList(words) {
    return 1 === words.length ? words[0] :
        words.slice(0, -1).join(', ') + ' and ' + words[words.length - 1];
}
// A record a scheme reads is required through main.kit.config.auth.required, not by its own flag.
function refuseRequiredCredentials(records, binding, listed) {
    const reads = new Map();
    binding.slot.forEach((slots, i) => {
        for (const id of Object.values(slots)) {
            reads.set(id, reads.get(id) ?? text(listed[i].scheme));
        }
    });
    if ('' !== binding.implicit) {
        for (const id of Object.values(primaryBinding(binding).slot)) {
            reads.set(id, '');
        }
    }
    const marked = records.filter((rec) => rec.active && rec.required && reads.has(rec.name));
    if (0 < marked.length) {
        refuse(marked.map((rec) => 'option `' + rec.name + '` is marked required, and ' +
            ('' === reads.get(rec.name) ? 'the client authenticates with it' :
                'the security scheme `' + reads.get(rec.name) + '` reads it') + '.').join(' ') +
            ' A credential is required by one switch, main.kit.config.auth.required: true, which ' +
            'refuses a client made without the credential its scheme needs, outside test mode, ' +
            'an active secrets or station feature and auth.active false. Remove the mark and set ' +
            'the switch.');
    }
}
// The paths of the records a scheme sends, its first `takes` slots; `sent`
// leaves out a record the project switches off, which sends its default.
function slotPaths(records, kind, slots, takes, sent = false) {
    return (KIND_SLOTS[kind] ?? []).slice(0, takes).flatMap(([slotname]) => {
        const id = slots[slotname];
        const rec = records.find((r) => id === r.name);
        return sent && false === rec?.active ? [] : [rec?.path ?? id];
    });
}
// Whether anything reads an option: a scheme's where a binding names it, an
// exchange's where the exchange runs or a binding names it, any other always.
function optionRead(id, exchange, bound) {
    return ROLE_IDS.includes(id) ? bound.has(id) :
        EXCHANGE_IDS.includes(id) ? exchange || bound.has(id) : true;
}
//# sourceMappingURL=credential.js.map