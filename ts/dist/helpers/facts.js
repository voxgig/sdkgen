"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.applyFacts = applyFacts;
exports.fact = fact;
exports.refuseRootPlan = refuseRootPlan;
exports.unsignedDigests = unsignedDigests;
exports.warnRequiredCredentials = warnRequiredCredentials;
exports.warnUnreadRenames = warnUnreadRenames;
exports.warnServerSets = warnServerSets;
exports.warnUnsignedDigests = warnUnsignedDigests;
const node_fs_1 = require("node:fs");
const aontu_1 = require("aontu");
const jostraca_1 = require("jostraca");
const apidef_1 = require("@voxgig/apidef");
const doctext_1 = require("./doctext");
const shipped_1 = require("./shipped");
const opShape_1 = require("./opShape");
const packageMeta_1 = require("./packageMeta");
const utility_1 = require("../utility");
const resolve_1 = require("../action/resolve");
const applicability_1 = require("./applicability");
const title_1 = require("./title");
const graphqlPoint_1 = require("./graphqlPoint");
const optiondoc_1 = require("./optiondoc");
const option_1 = require("./option");
const quickstart_1 = require("./quickstart");
const security_1 = require("./security");
const diagram_1 = require("./diagram");
// No fact rule reads these, and they are most of a large model. A model's
// facts are left out too: the rules compute every one afresh.
const UNREAD = ['entity', 'flow', 'fact'];
// No rule reads these: `info.security` is derived from them.
const DERIVED_FROM = ['scheme', 'requirement'];
function isMap(v) {
    return null != v && 'object' === typeof v && !Array.isArray(v);
}
function copyFacts(from, to) {
    for (const [key, val] of Object.entries(from)) {
        if ('fact' === key) {
            if (isMap(val) && 0 < Object.keys(val).length) {
                to.fact = val;
            }
        }
        else if (isMap(val) && isMap(to[key])) {
            copyFacts(val, to[key]);
        }
    }
}
// Computes every fact once and writes it into the model beside what it
// describes, as `fact`. Templates read facts with `fact`; none computes one.
function applyFacts(model) {
    (0, security_1.deriveSecurity)(model);
    const kit = model?.main?.[apidef_1.KIT];
    if (!isMap(kit)) {
        return model;
    }
    const input = {};
    for (const [key, val] of Object.entries(kit)) {
        if (!UNREAD.includes(key)) {
            input[key] = val;
        }
    }
    if (isMap(kit.target)) {
        input.target = ruleTargets(kit.target);
    }
    if (isMap(kit.feature)) {
        input.feature = withoutFacts(kit.feature);
    }
    input.config = { ...(isMap(kit.config) ? kit.config : {}), auth: mapOr(kit.config?.auth) };
    input.info = { ...Object.fromEntries(Object.entries(mapOr(kit.info))
            .filter(([key]) => !DERIVED_FROM.includes(key))), security: mapOr(kit.info?.security) };
    const server = ruleServer(kit.info);
    const servers = declaredServers(kit.info);
    const schemes = declaredSchemes(kit.info);
    const entity = Object.fromEntries(Object.keys(mapOr(kit.entity)).map((name) => [name, {}]));
    const quick = (0, quickstart_1.quickCalls)(model);
    const options = (0, option_1.optionRecords)(model);
    input.option = Object.fromEntries(options.filter((rec) => rec.active && null == rec.feature)
        .map((rec) => [rec.name, { path: rec.path }]));
    // A sentence names a credential option by its path, or by its id where the
    // model has retired it.
    input.optname = Object.fromEntries(['apikey', 'password'].map((id) => [id, input.option[id]?.path ?? id]));
    const optdoc = (0, optiondoc_1.optionDocRows)(model, options);
    const texts = [...(0, doctext_1.docTexts)(model), ...(0, optiondoc_1.optionDocTexts)(kit, optdoc)];
    const escape = Object.fromEntries(texts.map((t, i) => ['t' + i, { raw: t.raw, vendor: t.vendor }]));
    const path = (0, shipped_1.factRulesFile)();
    const src = JSON.stringify({
        name: 'string' === typeof model.name ? model.name : '',
        main: { [apidef_1.KIT]: input }, server: server.rule, entity, escape,
        servers: Object.fromEntries(servers.map((s, i) => [String(i), s.rule])),
        schemes: Object.fromEntries(schemes.map((s, i) => [String(i), s])),
        quick: Object.fromEntries(QUICK_SCOPES.map((scope) => [scope, (0, quickstart_1.quickCounts)(quick[scope])])),
    }).slice(1, -1) + '\n' + quickTexts(kit) + (0, node_fs_1.readFileSync)(path, 'utf8');
    const errs = [];
    const out = new aontu_1.Aontu().generate(src, { path, errs });
    if (0 < errs.length || null == out?.main?.[apidef_1.KIT]) {
        throw new Error('sdkgen facts: the fact rules did not evaluate: ' +
            errs.map((e) => `[${e.why}] ${e.msg}`).join(' | '));
    }
    copyFacts(out.main[apidef_1.KIT], kit);
    linkConsumers(kit.target, out.main[apidef_1.KIT].target);
    kit.fact = isMap(kit.fact) ? kit.fact : {};
    kit.fact.active = activeNames(kit.target);
    serverFacts(kit.fact, server, out.server.variables);
    kit.fact.schemes = schemeFacts(schemes, mapOr(out.schemes));
    kit.fact.servers = serverNames(servers, mapOr(out.servers), kit.fact.schemes, securityNames(kit.info));
    kit.fact.env.entid = Object.fromEntries(Object.keys(entity).map((name) => [name, out.entity[name].fact.entid]));
    kit.fact.ops = entityOps(kit.entity);
    kit.fact.sharedOps = sharedOps(kit.entity, kit.fact.ops);
    kit.fact.diagram = (0, diagram_1.entityDiagram)(kit.entity, false !== kit.diagram?.active, (0, packageMeta_1.diagramHref)(model));
    kit.fact.package = projectPackages(model);
    kit.fact.option = Object.fromEntries(options.map((rec) => [rec.name, rec]));
    kit.fact.optspec = (0, option_1.assembleOptionSpec)(options, (0, applicability_1.targetFeatures)(model, undefined), undefined, (0, option_1.legacyRoot)(kit));
    (0, option_1.placeClientOptspec)(kit, kit.fact.optspec);
    kit.fact.optdoc = (0, optiondoc_1.optionDocFacts)(optdoc, schemeListings(kit.fact.optdoc, kit.fact.auth, kit.fact.schemes, input.option));
    releaseTags(model);
    texts.forEach((t, i) => place(t.at, t.path, out.escape['t' + i]));
    (0, optiondoc_1.chooseOptionDescs)(kit, optdoc);
    kit.fact.field = mapOr(kit.fact.field);
    kit.fact.quick = quickFacts(quick, out);
    (0, title_1.titleFacts)(kit.target);
    kit.fact.external = externalTargets(model);
    place(kit, ['definitionKind'], (0, graphqlPoint_1.definitionKind)(model));
    return model;
}
// A move takes effect only in a target that reads its options through the
// table. Any other generates as 4.66.0 did, and the next major refuses it.
function warnUnreadRenames(model, log) {
    const kit = model?.main?.[apidef_1.KIT];
    const moved = isMap(kit) ? (0, option_1.renamedRecords)((0, option_1.optionRecords)(model)) : [];
    const unread = 0 === moved.length ? [] : activeNames(kit.target)
        .filter((name) => !(0, applicability_1.providedBy)(kit.target[name]).includes('option'));
    if (0 === unread.length) {
        return;
    }
    const one = 1 === unread.length;
    log.warn({
        point: 'option-unread',
        moved: moved.map(({ rec, from }) => ({ option: rec.name, from, to: rec.path })),
        targets: unread,
        note: 'the model moves ' + moved.map(({ rec, from }) => 'option `' + rec.name + '` from `' + from + '` to `' + rec.path + '`').join(', ') +
            ', and ' + (one ? 'target ' : 'targets ') + unread.map((name) => '`' + name + '`').join(', ') +
            (one ? ' does' : ' do') + ' not read options through the table (`provides: { option: true }`). ' +
            (one ? 'Its client reads' : 'Their clients read') + ' each option at the generator\'s path, ' +
            'where construction no longer accepts it, so a caller cannot set it, and a default ' +
            'the config holds there stops every client from being built. Generate ' +
            (one ? 'it' : 'them') + ' without the move: the next major release refuses it.',
    });
}
// The mark goes unread on a credential: `main.kit.config.auth.required`
// decides, with its exemptions.
function warnRequiredCredentials(model, log) {
    const kit = model?.main?.[apidef_1.KIT];
    const bound = isMap(kit) ? (0, option_1.schemeBound)(kit) : new Set();
    const marked = 0 === bound.size ? [] : (0, option_1.optionRecords)(model)
        .filter((rec) => rec.active && rec.required && bound.has(rec.path));
    if (0 === marked.length) {
        return;
    }
    const one = 1 === marked.length;
    log.warn({
        point: 'option-required-credential',
        options: marked.map((rec) => rec.name),
        note: 'the model marks ' + (one ? 'option ' : 'options ') +
            marked.map((rec) => '`' + rec.name + '`').join(', ') + ' required, and a declared ' +
            'security scheme authenticates with ' + (one ? 'it' : 'them') + ', so construction ' +
            'does not check the mark. Set `main.kit.config.auth.required: true` to refuse a client ' +
            'made without its credential: test mode, an active `secrets` feature and `auth: null` ' +
            'stay exempt. The next major release refuses the mark.',
    });
}
const QUICK_SCOPES = ['top', 'readme', 'surface', 'data'];
const QUICK_NOTES = ['optional', 'unspecified'];
const QUICK_FORMS = ['option', 'env'];
// Each quick-start sentence in each form, escaped by the rules: the credential
// it names is spelled by the rules too. None where the model has no wording.
function quickTexts(kit) {
    const doc = mapOr(kit.quickdoc);
    const notes = QUICK_NOTES.filter((note) => 'string' === typeof doc[note]);
    return [`escape: quick_blank: { raw: '', vendor: false }`,
        ...notes.flatMap((note) => QUICK_FORMS.map((form) => `escape: quick_${note}_${form}: { raw: rep($.main.${apidef_1.KIT}.quickdoc.${note}, ` +
            `"[{]credential[}]", $.quickname.${form}), vendor: false }`)),
    ].join('\n') + '\n';
}
// What each quick start shows of the credential, the calls it was judged on,
// and its sentence in each form, blank where it says nothing.
function quickFacts(quick, out) {
    return Object.fromEntries(QUICK_SCOPES.map((scope) => {
        const decided = out.quick[scope].fact;
        const text = Object.fromEntries(QUICK_FORMS.map((form) => [form, out.escape['quick_' + decided.note + '_' + form] ?? out.escape.quick_blank]));
        return [scope, {
                calls: quick[scope].map(({ entity, op, credential }) => ({ entity, op, credential })),
                credential: decided.credential, key: decided.key, note: decided.note, text,
            }];
    }));
}
// The active targets placed in another repository, read here because the model
// the project's Root receives, which its documents read, leaves them out.
function externalTargets(model) {
    const target = mapOr(model.main[apidef_1.KIT].target);
    return model.main[apidef_1.KIT].fact.active
        .filter((name) => 'external' === target[name].fact?.place)
        .map((name) => ({
        name,
        title: target[name].fact.title,
        surface: target[name].fact.surface,
        dir: target[name].fact.dir,
        url: '' === String(target[name].output?.repo ?? '') ? '' : (0, packageMeta_1.repoInfo)(model, name).repoUrl,
    }));
}
function mapOr(value) {
    return isMap(value) ? value : {};
}
function withoutFacts(items) {
    return Object.fromEntries(Object.entries(items).map(([name, item]) => [name, isMap(item) ? { ...item, fact: undefined } : item]));
}
// The URL's variables in the order serverVariables gives them: as the URL names
// them, then the declared ones it does not. A variable the URL names but the
// spec omits is declared here, empty, so the rules decide it with the rest.
const SERVER_VAR_RE = /\{([A-Za-z0-9_]+)\}/g;
function ruleServer(info) {
    const { url, order, declared } = serverVariableOrder(info?.servers?.[0]);
    const variables = Object.fromEntries(order.map((name) => [name, { default: variableDefault(declared[name]) }]));
    return { rule: { url, variables }, order, declared };
}
function serverVariableOrder(server) {
    const url = 'string' === typeof server?.url ? server.url : '';
    const declared = mapOr(server?.variables);
    const order = [...new Set([...url.matchAll(SERVER_VAR_RE)].map((m) => m[1]))];
    order.push(...Object.keys(declared).filter((name) => !order.includes(name)));
    return { url, order, declared };
}
function variableDefault(decl) {
    return 'string' === typeof decl?.default ? decl.default : '';
}
const text = (v) => 'string' === typeof v ? v : '';
// Every server in the order the model lists them, with each variable's default.
function declaredServers(info) {
    return (Array.isArray(info?.servers) ? info.servers : []).map((server) => {
        const { url, order, declared } = serverVariableOrder(server);
        return {
            rule: { url, description: text(server?.description), name: text(server?.name) },
            variables: Object.fromEntries(order.map((name) => [name, variableDefault(declared[name])])),
            scheme: text(server?.scheme),
        };
    });
}
// aontu cannot compare the members of a map, so a name servers share is made
// unique here: the first keeps it, and each later one takes the lowest suffix
// `_<n>` no server holds, so no server loses a name of its own.
function serverNames(servers, decided, schemes, declared) {
    const own = servers.map((_s, i) => String(decided[String(i)]?.fact?.name ?? i));
    const taken = new Set();
    return servers.map((server, i) => {
        let name = own[i];
        for (let n = 2; taken.has(name) || (2 < n && own.includes(name)); n++) {
            name = own[i] + '_' + n;
        }
        taken.add(name);
        let scheme = server.scheme;
        if ('' !== scheme && !schemes.some((s) => scheme === s.scheme)) {
            if (null == schemeSet(scheme, declared)) {
                throw new utility_1.SdkGenError('Server "' + name + '" uses the security scheme "' + scheme +
                    '", which the API does not declare: it declares ' + schemeList(schemes) + '.');
            }
            scheme = '';
        }
        return { name, url: server.rule.url, description: server.rule.description,
            variables: server.variables, scheme };
    });
}
const SET_JOIN = '+';
// A server's scheme that names several declared schemes, joined, to send together.
function schemeSet(scheme, declared) {
    if (declared.includes(scheme) || !scheme.includes(SET_JOIN)) {
        return null;
    }
    const names = scheme.split(SET_JOIN);
    return names.every((n) => declared.includes(n)) ? names : null;
}
// Every scheme name `info.security` holds, in a set of one or of several.
function securityNames(info) {
    const security = info?.security;
    if (!isMap(security)) {
        return [];
    }
    const sets = Array.isArray(security.alternatives) ? security.alternatives : [];
    return [security, ...sets.flat()]
        .map((s) => text(s?.scheme)).filter((n) => '' !== n);
}
const HMAC_TOKENS = ['method', 'path', 'query', 'host', 'contenttype', 'nonce', 'timestamp',
    'bodyhash', 'id', 'signature'];
const HMAC_CHOICES = {
    digest: ['sha256', 'sha512'],
    decode: ['utf8', 'hex', 'base64'],
    output: ['hex', 'base64', 'base64url'],
    time: ['unix', 'unixms', 'iso'],
    path: ['path', 'path+query'],
};
// The primary, then each alternative a credential alone can meet, the first of
// a name kept: a set that sends several together is not one a client chooses.
function declaredSchemes(info) {
    const security = info?.security;
    if (!isMap(security)) {
        return [];
    }
    const alone = (Array.isArray(security.alternatives) ? security.alternatives : [])
        .filter((set) => Array.isArray(set) && 1 === set.length && isMap(set[0]));
    const seen = new Set();
    return [{ ...security, primary: true }, ...alone.map((set) => set[0])]
        .filter((s) => {
        const name = text(s.scheme);
        const keep = true === s.primary || ('' !== name && !seen.has(name));
        seen.add(name);
        return keep;
    })
        .map((s) => {
        const rule = { scheme: text(s.scheme), type: text(s.type), primary: true === s.primary };
        for (const key of ['in', 'name', 'prefix']) {
            if ('string' === typeof s[key]) {
                rule[key] = s[key];
            }
        }
        if (isMap(s.hmac)) {
            rule.hmac = s.hmac;
        }
        return rule;
    });
}
function schemeFacts(schemes, decided) {
    return schemes.map((s, i) => {
        const f = decided[String(i)]?.fact ?? {};
        const out = {
            scheme: s.scheme, primary: s.primary, kind: f.kind, in: f.in, name: f.name,
            prefix: f.prefix, needs: f.needs, credential: f.credential,
        };
        if ('hmac' === f.kind) {
            out.hmac = signingFormat(s.scheme, f.hmac);
        }
        return out;
    });
}
// The rules split the templates; what no target could sign with fails here.
function signingFormat(scheme, format) {
    const refuse = (why) => {
        throw new utility_1.SdkGenError('The hmac security scheme "' + scheme + '" ' + why + '.');
    };
    if (!isMap(format) || 'string' !== typeof format.header || '' === format.header) {
        refuse('declares no `header` to send its signature in');
    }
    for (const part of ['value', 'sign']) {
        const parts = format[part];
        if (!Array.isArray(parts) || 0 === parts.length % 2) {
            refuse('declares no `' + part + '` template, or one whose braces do not pair');
        }
        const unknown = parts.filter((p, j) => 1 === j % 2 && !HMAC_TOKENS.includes(p));
        if (0 < unknown.length) {
            refuse('names ' + unknown.map((t) => '{' + t + '}').join(', ') + ' in its `' + part +
                '` template; the tokens are ' + HMAC_TOKENS.map((t) => '{' + t + '}').join(', '));
        }
    }
    if (!format.value.includes('signature') || format.sign.includes('signature')) {
        refuse('must send {signature} in its `value` template and cannot sign it');
    }
    const choices = [['digest', format.digest], ['decode', format.decode],
        ['output', format.output], ['time', format.time], ['path', format.path],
        ['digest', format.body?.digest], ['output', format.body?.output],
        ['output', format.nonce?.output]];
    for (const [kind, value] of choices) {
        if (!HMAC_CHOICES[kind].includes(value)) {
            refuse('declares ' + JSON.stringify(value) + ' where it takes one of ' +
                HMAC_CHOICES[kind].join(', '));
        }
    }
    if (!Number.isInteger(format.nonce?.bytes) || format.nonce.bytes < 1) {
        refuse('declares a nonce of ' + JSON.stringify(format.nonce?.bytes) + ' bytes');
    }
    return format;
}
function schemeList(schemes) {
    const names = schemes.map((s) => s.scheme).filter((name) => '' !== name);
    return 0 === names.length ? 'none' : names.join(', ');
}
// Rows that depend on every scheme, which aontu cannot iterate, keyed by option
// id. A scheme is worth naming only where there is another to choose.
function schemeListings(decided, auth, schemes, option) {
    const listed = (yes) => ({ listed: true === auth.apikey && yes });
    const signed = schemes.some((s) => 'hmac' === s.kind);
    const password = option.password?.path;
    return {
        ...mapOr(decided),
        password: listed(true === auth.secret ||
            schemes.some((s) => !s.primary && undefined !== password && s.needs.includes(password))),
        'auth.scheme': listed(1 < schemes.filter((s) => '' !== s.scheme).length),
        'system.now': listed(signed),
        'system.nonce': listed(signed),
    };
}
// aontu lists no map's keys, so the variables the rules decided are listed here.
function serverFacts(facts, server, decided) {
    facts.server = server.order.map((name) => {
        const decl = mapOr(server.declared[name]);
        return {
            name,
            dflt: server.rule.variables[name].default,
            required: decided[name].fact.required,
            description: 'string' === typeof decl.description ? decl.description : '',
        };
    });
    facts.env.server = Object.fromEntries(server.order.map((name) => [name, decided[name].fact.env]));
}
// Each entity's canonical operations, in canonical order: the list aontu
// cannot build from a map. An action-only operation counts. They sit outside
// the entities, which some tests print whole into generated source.
function entityOps(entity) {
    return Object.fromEntries(Object.entries(mapOr(entity))
        .filter(([, ent]) => isMap(ent))
        .map(([name, ent]) => [name, opShape_1.CANON_OP_ORDER.filter((op) => isMap(ent.op?.[op]) && false !== ent.op[op].active)]));
}
// Every active entity has the same operations: one interface describes all.
function sharedOps(entity, ops) {
    const active = Object.keys(ops).filter((name) => false !== entity[name].active);
    return 0 < active.length && active.every((name) => ops[name].join() === ops[active[0]].join());
}
// The JVM package of java, kotlin and scala, and the Python package py and
// py-data import. py's is jostraca's Name for the project, lower-cased, as the
// Root names it; aontu's nom splits words differently.
function projectPackages(model) {
    const word = (s) => String(s ?? '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase();
    const project = {};
    (0, jostraca_1.names)(project, String(model.name ?? ''));
    return {
        jvm: word(String(model.origin || 'voxgig-sdk').replace(/-sdk$/, '')) + '.' + word(model.name) + 'sdk',
        py: String(project.Name ?? '').toLowerCase() + '_sdk',
    };
}
// The tag before a version: `<prefix>/v`, else `v` for the tree's one npm
// package or the ts SDK's, else `<target>/v`, and empty when switched off.
// Only code compares package names, so this is the pass's, not a rule's.
function releaseTags(model) {
    const kit = model.main[apidef_1.KIT];
    const target = mapOr(kit.target);
    const npm = kit.fact.active.filter((name) => isMap(target[name]?.fact) &&
        'external' !== target[name].fact.place &&
        'npm' === (target[name].publish?.registry?.name || '') && (0, packageMeta_1.hasPackageName)(model, name) &&
        'inactive' !== (0, packageMeta_1.registryState)(model, name));
    // A model with no name, built by hand, has no package names to compare.
    const primary = (name) => npm.includes(name) && (1 === npm.length ||
        (null != model.name && (0, packageMeta_1.packageName)(model, name) === (0, packageMeta_1.packageName)(model, 'npm')));
    for (const name of Object.keys(target)) {
        if (isMap(target[name]?.fact)) {
            const tag = mapOr(target[name].publish?.tag);
            const prefix = 'string' === typeof tag.prefix ? tag.prefix : '';
            target[name].fact.tag = false === tag.active ? '' :
                '' !== prefix ? prefix + '/v' : primary(name) ? 'v' : name + '/v';
        }
    }
}
// aontu lists no map's keys, so the active targets are named here.
function activeNames(target) {
    return !isMap(target) ? [] : Object.keys(target).sort()
        .filter((name) => isMap(target[name]) && false !== target[name].active);
}
// A hand-built model may lack the slots the rules read, and only code can say
// whether a target's provenance leads to the bundled scaffold.
function ruleTargets(target) {
    const out = {};
    for (const [name, decl] of Object.entries(withoutFacts(target))) {
        out[name] = !isMap(decl) ? decl : {
            ...decl,
            name: null == decl.name ? name : decl.name,
            origname: null == decl.origname ? '' : decl.origname,
            surface: null == decl.surface ? '' : decl.surface,
            consumes: null == decl.consumes ? '' : decl.consumes,
            scaffold: (0, resolve_1.resolvesBundled)(decl, name),
        };
    }
    return out;
}
// The rules name the origin a target builds on; only the installed keys can
// say which target that is, and which targets build on each one.
function linkConsumers(target, derived) {
    if (!isMap(target) || !isMap(derived)) {
        return;
    }
    const names = Object.keys(target).sort().filter((name) => isMap(target[name]?.fact));
    for (const name of names) {
        const wraps = derived[name]?.derive?.wraps;
        target[name].fact.wraps = 'string' === typeof wraps ? wraps : '';
        target[name].fact.consumes = consumed(target, name, wraps);
    }
    for (const name of names) {
        target[name].fact.consumers = names.filter((other) => false !== target[other].active && name === target[other].fact.consumes);
    }
}
function consumed(target, name, wraps) {
    if ('string' !== typeof wraps || '' === wraps) {
        return '';
    }
    if (isMap(target[wraps])) {
        return wraps;
    }
    const found = Object.keys(target).sort().filter((other) => other !== name && wraps === target[other]?.fact?.origin);
    if (1 < found.length) {
        throw new utility_1.SdkGenError('Target "' + name + '" builds on ' + wraps + ', and ' +
            found.length + ' installed targets come from it: ' + found.join(', ') +
            '. Name one in its own model, as `consumes: \'<target>\'`.');
    }
    return found[0] ?? '';
}
// Written only when made: writing back a node read through a wrapping proxy nests it.
function place(at, path, forms) {
    if (!isMap(at.fact)) {
        at.fact = {};
    }
    let node = at.fact;
    for (const key of path.slice(0, -1)) {
        if (!isMap(node[key])) {
            node[key] = {};
        }
        node = node[key];
    }
    node[path[path.length - 1]] = forms;
}
function fact(node, name) {
    const facts = node?.fact;
    if (!isMap(facts) || !(name in facts)) {
        throw new Error(`sdkgen facts: '${node?.name ?? '?'}' has no fact '${name}': ` +
            'the model did not pass through applyFacts, or lacks what the fact reads');
    }
    return facts[name];
}
// A plan no Root can write: several targets claiming the project root, or a
// target there beside the root documents, which would overwrite its own.
// `external` names the targets this run writes elsewhere; a target with no
// `output` claims no place at all.
function refuseRootPlan(model, external = []) {
    const kit = model.main[apidef_1.KIT];
    const target = kit.target || {};
    const atRoot = Object.keys(target).sort().filter((name) => !external.includes(name) && false !== target[name].active &&
        null != target[name].output && 'root' === fact(target[name], 'place'));
    if (1 < atRoot.length) {
        throw new utility_1.SdkGenError('Only one target can be generated at the project root, and ' +
            atRoot.length + ' declare `output: root: true`: ' + atRoot.join(', ') + '.');
    }
    if (1 === atRoot.length && fact(kit, 'top')) {
        throw new utility_1.SdkGenError('Target "' + atRoot[0] + '" is generated at the project root, where the ' +
            'SDK repository files (README, LICENSE, Makefile, workflows) would ' +
            'overwrite its own. Declare `main: kit: phase: top: active: false` in ' +
            'model/project.aontu.');
    }
}
// Each digest a declared hmac scheme needs that an active signing target's
// signer lacks; that target's client refuses the scheme at construction.
function unsignedDigests(model) {
    const kit = model?.main?.[apidef_1.KIT];
    const schemes = Array.isArray(kit?.fact?.schemes) ? kit.fact.schemes : [];
    const targets = isMap(kit?.target) ? kit.target : {};
    const out = [];
    for (const name of activeNames(targets)) {
        const target = targets[name];
        const carried = target.sign?.digest;
        if (!Array.isArray(carried) || !(0, applicability_1.providedBy)(target).includes('sign')) {
            continue;
        }
        for (const s of schemes.filter((s) => 'hmac' === s.kind)) {
            const needed = [...new Set([s.hmac?.digest, s.hmac?.body?.digest])];
            for (const digest of needed.filter((d) => 'string' === typeof d && !carried.includes(d))) {
                out.push({ target: name, scheme: s.scheme, digest });
            }
        }
    }
    return out;
}
function warnUnsignedDigests(model, log) {
    const unsigned = unsignedDigests(model);
    if (0 < unsigned.length) {
        log?.warn?.({
            point: 'hmac-digest-unsigned', unsigned,
            note: 'a target\'s request signer does not carry the digest a security scheme needs: ' +
                unsigned.map((u) => `${u.target} lacks ${u.digest}, which "${u.scheme}" signs with`)
                    .join('; ') +
                '. Its client refuses that scheme at construction: choose another scheme with ' +
                (model.main[apidef_1.KIT].fact.option['auth.scheme']?.path ?? 'auth.scheme') +
                ', or generate a target whose signer carries the digest',
        });
    }
    return unsigned;
}
// A client sends one scheme per server, so a server that names a set has none
// of its own.
function warnServerSets(model, log) {
    const kit = model?.main?.[apidef_1.KIT];
    const servers = Array.isArray(kit?.info?.servers) ? kit.info.servers : [];
    const decided = Array.isArray(kit?.fact?.servers) ? kit.fact.servers : [];
    const sets = servers.map((server, i) => '' !== text(server?.scheme) && '' === decided[i]?.scheme ?
        `server "${decided[i].name}" names the set "${server.scheme}"` : '')
        .filter((said) => '' !== said);
    if (0 < sets.length) {
        log?.warn?.({
            point: 'server-scheme-set', sets,
            note: sets.join('; ') + '. This release sends one scheme per server, so such a server' +
                ' uses the scheme the client is given, else the API\'s own',
        });
    }
    return sets;
}
//# sourceMappingURL=facts.js.map