"use strict";
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.CONFIG_REPR_VALUES = exports.CONFIG_DATA_THRESHOLD = exports.SdkGenError = void 0;
exports.resolvePath = resolvePath;
exports.loadOptional = loadOptional;
exports.requirePath = requirePath;
exports.isAuthActive = isAuthActive;
exports.resolveAuthPrefix = resolveAuthPrefix;
exports.resolveAuthIn = resolveAuthIn;
exports.resolveAuthName = resolveAuthName;
exports.resolveAuthScheme = resolveAuthScheme;
exports.credentialPlacement = credentialPlacement;
exports.quickCredential = quickCredential;
exports.isAuthSuppressed = isAuthSuppressed;
exports.resolveAuthExchange = resolveAuthExchange;
exports.isHttpBasicAuth = isHttpBasicAuth;
exports.isConfigData = isConfigData;
exports.configRepr = configRepr;
exports.configReprSetting = configReprSetting;
exports.configDefinition = configDefinition;
exports.configFeatures = configFeatures;
exports.configOff = configOff;
exports.configOptions = configOptions;
exports.configPlaced = configPlaced;
exports.clean = clean;
exports.rawStringLiteral = rawStringLiteral;
const node_path_1 = __importDefault(require("node:path"));
const jostraca_1 = require("jostraca");
const apidef_1 = require("@voxgig/apidef");
const applicability_1 = require("./helpers/applicability");
const serverVars_1 = require("./helpers/serverVars");
const pointPath_1 = require("./helpers/pointPath");
const opShape_1 = require("./helpers/opShape");
const media_1 = require("./helpers/media");
const graphqlPoint_1 = require("./helpers/graphqlPoint");
const quickstart_1 = require("./helpers/quickstart");
const sentArg_1 = require("./helpers/sentArg");
const packageMeta_1 = require("./helpers/packageMeta");
const facts_1 = require("./helpers/facts");
const credential_1 = require("./helpers/credential");
const option_1 = require("./helpers/option");
function resolvePath(ctx$, path) {
    const base = null == ctx$.cmpfolder ? ctx$.folder : ctx$.cmpfolder;
    const fullpath = node_path_1.default.join(base, '.sdk', 'dist', path);
    return fullpath;
}
function isAuthActive(model) {
    const auth = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.config.auth`, { only_active: false, required: false });
    if (null != auth && 'boolean' === typeof auth.active)
        return auth.active;
    const info = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.info`, { only_active: false, required: false });
    return !(info && false === info.auth);
}
function resolveAuthPrefix(model) {
    const auth = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.config.auth`, { only_active: false, required: false });
    if (null != auth && null != auth.prefix)
        return String(auth.prefix);
    const security = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.info.security`, { only_active: false, required: false });
    if (null != security && null != security.prefix)
        return String(security.prefix);
    return 'Bearer';
}
// No credential code where the documents say auth is off.
function isAuthSuppressed(model) {
    return !isAuthActive(model);
}
function resolveAuthIn(model) {
    const auth = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.config.auth`, { only_active: false, required: false });
    if (null != auth && null != auth.in && '' !== auth.in) {
        return String(auth.in).toLowerCase();
    }
    const security = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.info.security`, { only_active: false, required: false });
    if (null != security && null != security.in && '' !== security.in) {
        return String(security.in).toLowerCase();
    }
    return 'header';
}
function resolveAuthName(model) {
    const auth = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.config.auth`, { only_active: false, required: false });
    if (null != auth && null != auth.name && '' !== auth.name) {
        return String(auth.name);
    }
    const security = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.info.security`, { only_active: false, required: false });
    if (null != security && null != security.name && '' !== security.name) {
        return String(security.name);
    }
    return 'Authorization';
}
// The definition's scheme the client's credential placement meets: the primary,
// else the first lone alternative, preferring one whose prefix also matches.
function resolveAuthScheme(model) {
    const security = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.info.security`, { only_active: false, required: false });
    if (null == security)
        return undefined;
    const where = resolveAuthIn(model);
    const name = resolveAuthName(model);
    const prefix = resolveAuthPrefix(model).toLowerCase();
    const same = (a, b) => 'header' === where ?
        a.toLowerCase() === b.toLowerCase() : a === b;
    const candidates = [security, ...(Array.isArray(security.alternatives) ?
            security.alternatives.filter((set) => Array.isArray(set) && 1 === set.length)
                .map((set) => set[0]) : [])]
        .filter((c) => null != c && 'string' === typeof c.scheme);
    const met = candidates.filter((c) => String(c.in || 'header').toLowerCase() === where && same(String(c.name || 'Authorization'), name));
    const chosen = met.find((c) => String(c.prefix || '').toLowerCase() === prefix) ?? met[0];
    return (chosen ?? security).scheme;
}
// Where the client sends the API key, when that is not the Authorization header.
function credentialPlacement(model) {
    if (!isAuthActive(model))
        return '';
    const where = resolveAuthIn(model);
    const name = resolveAuthName(model);
    if ('query' === where)
        return `The client sends the API key as the \`${name}\` query parameter.`;
    if ('cookie' === where)
        return `The client sends the API key as the \`${name}\` cookie.`;
    return 'authorization' === name.toLowerCase() ? '' :
        `The client sends the API key in the \`${name}\` header.`;
}
// What a quick start says about the credential: where the client sends it,
// where the example sets it, and the quick-start sentence the facts chose.
function quickCredential(model, scope) {
    const quick = (0, facts_1.fact)(model.main[apidef_1.KIT], 'quick')[scope];
    return [quick.key ? credentialPlacement(model) : '', quick.text.option.text]
        .filter((said) => '' !== said).join(' ');
}
function isHttpBasicAuth(model) {
    const auth = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.config.auth`, { only_active: false, required: false });
    if (null != auth && null != auth.basic)
        return Boolean(auth.basic);
    const security = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.info.security`, { only_active: false, required: false });
    return null != security && 'http' === security.type &&
        'basic' === String(security.prefix || '').toLowerCase();
}
function resolveAuthExchange(model) {
    const security = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.info.security`, { only_active: false, required: false });
    const exchange = security?.exchange;
    if (null == exchange || 'object' !== typeof exchange) {
        return null;
    }
    // Whether the exchange runs is the project's call, so a regeneration never starts one.
    return Object.fromEntries(Object.entries(exchange).filter(([key]) => 'active' !== key));
}
// Only a failure to RESOLVE counts as absent. A module that resolves and then
// throws, from a syntax error, a bug or a missing nested dependency, must
// propagate, or a broken optional component renders nothing unseen.
function loadOptional(ctx$, path) {
    const fullpath = resolvePath(ctx$, path);
    try {
        require.resolve(fullpath);
    }
    catch (err) {
        return undefined;
    }
    return require(fullpath);
}
function requirePath(ctx$, path, flags) {
    if (!flags?.ignore) {
        return require(resolvePath(ctx$, path));
    }
    const found = loadOptional(ctx$, path);
    if (undefined === found) {
        ctx$.log.warn({
            point: 'require-missing', path,
            note: path + ': not found at ' + resolvePath(ctx$, path) +
                ', so generation continued without it',
        });
    }
    return found;
}
class SdkGenError extends Error {
    constructor(...args) {
        super(...args);
        this.name = 'SdkGenError';
    }
}
exports.SdkGenError = SdkGenError;
const CONFIG_DATA_THRESHOLD = 256 * 1024;
exports.CONFIG_DATA_THRESHOLD = CONFIG_DATA_THRESHOLD;
const CONFIG_REPR_VALUES = ['auto', 'data', 'literal'];
exports.CONFIG_REPR_VALUES = CONFIG_REPR_VALUES;
// A target whose compiler pays more for a literal passes a lower threshold.
function isConfigData(configJson, repr, threshold = CONFIG_DATA_THRESHOLD) {
    // An unknown value is REJECTED, not ignored. The aontu declaration
    // documents the closed set but does not enforce it here, and silently
    // treating `repr: 'date'` as `auto` would quietly restore the compile cost
    // this exists to remove - the failure mode being a slow build nobody
    // connects to a typo.
    if (null != repr && '' !== repr && !CONFIG_REPR_VALUES.includes(repr)) {
        throw new SdkGenError('sdkgen: main.kit.config.repr must be one of ' +
            CONFIG_REPR_VALUES.join(', ') + ' (got: ' + repr + ')', {});
    }
    if ('data' === repr) {
        return true;
    }
    if ('literal' === repr) {
        return false;
    }
    return threshold < Buffer.byteLength(configJson, 'utf8');
}
// The chosen representation, as a word - for generation logs and for the
// per-SDK reporting the fleet regen needs, so a model crossing the threshold
// is visible rather than showing up as an unexplained whole-file diff.
function configRepr(configJson, repr, threshold) {
    return isConfigData(configJson, repr, threshold) ? 'data' : 'literal';
}
// The per-SDK override, or 'auto'. `main.kit.config.repr` is optional, and
// getModelPath throws rather than returning undefined for an absent path.
function configReprSetting(model) {
    try {
        return (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.config.repr`) || 'auto';
    }
    catch (_e) {
        return 'auto';
    }
}
const CONFIG_DEFAULT = {
    active: true,
    req: false,
    reqd: false,
};
const PAYLOAD_KEYS = ['default', 'example', 'examples'];
function clean(o, dropDefaults) {
    // Rebuild rather than delete in place: the caller's model is shared with
    // every other component, and mutating it here would strip metadata a later
    // target still needs.
    const prune = (node, defaults) => {
        if (Array.isArray(node))
            return node.map((n) => prune(n, defaults));
        if (null != node && 'object' === typeof node) {
            const out = {};
            for (const k of Object.keys(node)) {
                if (opShape_1.MODEL_META.includes(k))
                    continue;
                if (undefined === node[k])
                    continue;
                if (defaults && k in CONFIG_DEFAULT && CONFIG_DEFAULT[k] === node[k])
                    continue;
                out[k] = prune(node[k], defaults && !PAYLOAD_KEYS.includes(k));
            }
            return out;
        }
        return node;
    };
    return prune(o, true === dropDefaults);
}
function rawStringLiteral(s) {
    return "'" + s.replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'";
}
// The closed vocabulary of spec-derived facts a feature may ask for by
// declaring `spec: { <fact>: <options-key> }`. Closed, and resolved through
// one function each, so a feature cannot reach arbitrarily into the model
// and a fact's shape is defined in exactly one place.
const SPEC_FACTS = {
    authexchange: resolveAuthExchange,
};
// The argument kinds a call routes outside the body.
const ROUTED_KINDS = ['header', 'cookie', 'query'];
const MATCH_OPS = ['list', 'load', 'remove'];
// The data fields that fill the path, less those the body declares or transforms.
function pathFields(opname, pt, kept, alias) {
    if (MATCH_OPS.includes(opname) || 'graphql' === pt.k) {
        return [];
    }
    const reqform = JSON.stringify(pt.t?.req) ?? '';
    const names = (0, jostraca_1.each)(pt.g?.params).filter((arg) => false !== arg.a)
        .flatMap((arg) => [arg.n, alias?.[arg.n]]);
    return [...new Set(names)]
        .filter((name) => null != name && !kept.includes(name) && !reqform.includes('`reqdata.' + name + '`'))
        .map((name) => ({ name }));
}
// A point's own servers (apidef's `sv`), shaped as the config gives the
// client's, with the URL as declared where its variables were filled.
function pointServers(pt) {
    const servers = (Array.isArray(pt.sv) ? pt.sv : [])
        .filter((server) => 'string' === typeof server?.url && '' !== server.url)
        .map((server) => {
        const declared = server.variables ?? {};
        const names = Object.keys(declared).filter((name) => !opShape_1.MODEL_META.includes(name));
        return {
            url: server.url,
            ...('string' === typeof server.template && '' !== server.template ?
                { template: server.template } : {}),
            ...(0 === names.length ? {} :
                { variables: Object.fromEntries(names.map((name) => [name, (0, facts_1.variableDefault)(declared[name])])) }),
        };
    });
    return 0 === servers.length ? undefined : servers;
}
// The links to a file that this point's answer hands out (apidef's `bn.link`).
function pointLinks(pt) {
    const links = (Array.isArray(pt.bn?.link) ? pt.bn.link : [])
        .filter((link) => 'string' === typeof link?.url && '' !== link.url);
    return 0 === links.length ? undefined : links;
}
// Where a record of an entity may hold a link, whichever operation answers with it.
function linkPaths(ops) {
    const paths = Object.values(ops ?? {}).flatMap((op) => op?.points ?? [])
        .flatMap((point) => point?.links ?? []).map((link) => link.url);
    return 0 === paths.length ? undefined : [...new Set(paths)].sort();
}
// A query argument's style and explode, where not OpenAPI's form and exploded.
function querySerialization(arg) {
    const style = 'string' === typeof arg.style && '' !== arg.style ? arg.style : 'form';
    return {
        ...('form' === style ? {} : { style }),
        ...('boolean' === typeof arg.explode && arg.explode !== ('form' === style) ? { explode: arg.explode } : {}),
    };
}
// `alias` names the record field an entity keeps its identity in, where that is
// not the parameter's own name, so an entity a list returned can address itself.
function withPointParts(op, fields = [], entityName = '', ident) {
    if (null == op) {
        return op;
    }
    const alias = null == ident || ident.name === ident.field ? undefined : { [ident.name]: ident.field };
    const out = {};
    (0, jostraca_1.each)(op, (o, opname) => {
        out[opname] = null == o || null == o.points ? o : {
            ...o,
            points: (0, graphqlPoint_1.ownPointFirst)((0, jostraca_1.each)(o.points).filter((pt) => false !== pt?.a), entityName, opname).map((pt) => {
                if (null == pt)
                    return pt;
                const kept = (0, opShape_1.bodyFieldNames)(pt, fields);
                const args = Object.fromEntries(Object.entries(pt.g || {}).map(([kind, values]) => [kind, (0, jostraca_1.each)(values).filter((arg) => false !== arg.a).map((arg) => ({
                        name: arg.n, orig: arg.or, type: arg.t, kind: arg.k,
                        reqd: arg.r && !(0, sentArg_1.isCredentialArg)(arg), example: arg.ex,
                        ...(ROUTED_KINDS.includes(kind) && kept.includes(arg.n) ? { field: true } : {}),
                        ...('query' === kind ? querySerialization(arg) : {}),
                    }))]));
                const path = pathFields(opname, pt, kept, alias);
                if (0 < path.length) {
                    args.path = path;
                }
                // Runtime hooks expose descriptive names independently of the model schema.
                return {
                    active: pt.a, kind: pt.k, method: pt.m, orig: pt.o,
                    segments: pt.s, parts: (0, pointPath_1.pointParts)(pt), rename: pt.r,
                    transform: pt.t, args, select: (0, sentArg_1.pointSelect)(pt), live: pt.li, credential: (0, quickstart_1.pointCredential)(pt),
                    graphql: (0, graphqlPoint_1.pointGraphql)(pt),
                    body: (0, media_1.declaresNoBody)(pt) || (0, opShape_1.bodyIfGiven)(opname, pt) ? { kind: 'none' } : (0, media_1.configBody)(pt.rb),
                    response: (0, media_1.configBody)(pt.rs), alias,
                    fields: (0, opShape_1.matchBodyFields)(opname, pt),
                    servers: pointServers(pt),
                    links: pointLinks(pt),
                };
            }),
        };
    });
    return out;
}
// The options a generated config holds, which every client starts from beneath
// the caller's own.
function configOptions(model) {
    const headers = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.config.headers`, { required: false }) || {};
    const authName = resolveAuthName(model);
    let baseUrl = '';
    try {
        baseUrl = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.info.servers.0.url`);
    }
    catch (_e) { }
    const svars = (0, serverVars_1.serverVariables)(model);
    const options = { base: baseUrl };
    if (0 < svars.length) {
        options.server = { variable: svars.reduce((a, v) => (a[v.name] = v.dflt, a), {}) };
    }
    // The name only where it is not the default, as every Config literal writes it.
    if (isAuthActive(model)) {
        options.auth = {
            prefix: resolveAuthPrefix(model),
            ...('Authorization' === authName ? {} : { name: authName }),
        };
    }
    options.headers = headers;
    return options;
}
// A scheme a client that reads no sets can choose: its kind, the record each of
// its slots reads, the credentials it is refused without, the options that set
// one, and its placement. The primary's prefix and name are the config's own
// options. An exchange kind is the bearer scheme such a client sends.
function configScheme(scheme, primary) {
    const legacy = credential_1.EXCHANGE_KINDS.includes(scheme.kind);
    const out = {
        name: scheme.scheme, kind: legacy ? 'bearer' : scheme.kind,
        slot: legacy ? { token: scheme.slot.token } : { ...scheme.slot },
        credential: [...scheme.credential], needs: [...scheme.needs],
    };
    if ('hmac' === scheme.kind) {
        out.hmac = scheme.hmac;
    }
    else {
        out.auth = scheme.primary && null != primary ?
            { ...primary, ...('header' === scheme.in ? {} : { in: scheme.in }) } :
            { prefix: scheme.prefix, in: scheme.in, name: scheme.name };
    }
    return out;
}
// A set a client can choose, with each of its schemes: its kind, the record
// each slot reads, its placement or signing format, its exchange, and the
// feature it needs where the caller holds no token.
function configSet(set, schemes) {
    return {
        name: set.name,
        scheme: set.scheme.map((name) => {
            const s = schemes.find((each) => name === each.scheme);
            return {
                name, kind: s.kind, slot: { ...s.slot },
                ...('hmac' === s.kind ? { hmac: s.hmac } :
                    { auth: { prefix: s.prefix, in: s.in, name: s.name } }),
                ...(null == s.exchange ? {} : { exchange: s.exchange }),
                ...('' === (0, credential_1.kindFeature)(s.kind) ? {} : { feature: (0, credential_1.kindFeature)(s.kind) }),
            };
        }),
        option: [...set.option],
        credential: [...set.credential],
    };
}
// The schemes a client that reads no sets chooses among: the primary, and each
// scheme a set holds alone.
function aloneSchemes(schemes, sets) {
    const alone = new Set(sets.filter((set) => 1 === set.scheme.length)
        .map((set) => set.scheme[0]));
    return schemes.filter((s) => s.primary || alone.has(s.scheme));
}
// The upload in parts that an entity is, which a client drives by these facts alone.
function configSession(entity, opts) {
    const session = (0, opShape_1.entitySession)(entity, opts);
    return null != session && (0, opShape_1.isParts)(session) ? session : undefined;
}
function configDefinition(model, targetname) {
    const entity = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.entity`);
    const target = null == targetname ? undefined : model.main?.[apidef_1.KIT]?.target?.[targetname];
    const sends = null == target ? {} : (0, opShape_1.linkedSlotOptions)(model, target);
    const entityDefs = {};
    (0, jostraca_1.each)(entity, (e) => {
        const fields = (0, jostraca_1.each)(e.fields || {}).filter((f) => false !== f.a);
        const op = withPointParts(e.op, (0, jostraca_1.each)(e.fields || {}), e.name, null == e.id ? undefined :
            { name: e.id.name || 'id', field: (0, opShape_1.entityRecordIdField)(e) });
        entityDefs[e.name] = clean({
            fields: fields.map((f) => ({
                name: f.n, title: f.h, type: f.t, req: f.r, op: f.op,
                short: f.sh, readOnly: f.ro, writeOnly: f.wo, deprecated: f.de, format: f.fo,
            })),
            id: e.id,
            name: e.name,
            op,
            relations: e.relations,
            links: linkPaths(op),
            session: configSession(e, sends),
        }, true);
    });
    const featureDefs = configFeatures(model, targetname);
    const options = configOptions(model);
    const main = { name: model.const.Name };
    if (null != targetname) {
        main.slug = model.name;
        main.version = (0, packageMeta_1.packageVersion)(model, targetname);
        main.target = targetname;
    }
    const def = {
        main,
        feature: featureDefs,
        options,
        entity: entityDefs,
    };
    // A model built by hand for a test carries no facts.
    const kit = model.main?.[apidef_1.KIT];
    if (null != kit?.fact) {
        const servers = (0, facts_1.fact)(kit, 'servers');
        if (0 < servers.length) {
            def.servers = servers.map((s) => ({
                name: s.name, url: s.url,
                ...(0 < Object.keys(s.variables).length ? { variables: s.variables } : {}),
                ...('' === s.scheme ? {} : { scheme: s.scheme }),
                ...('' === s.set ? {} : { set: s.set }),
            }));
        }
        const auth = (0, facts_1.fact)(kit, 'auth');
        if (0 < auth.credential.length) {
            def.credential = [...auth.credential];
        }
        if (0 < auth.needs.length) {
            def.needs = [...auth.needs];
        }
        const schemes = (0, facts_1.fact)(kit, 'schemes');
        const sets = (0, facts_1.fact)(kit, 'sets');
        if (!auth.suppressed) {
            def.schemes = (0 < schemes.length ? aloneSchemes(schemes, sets) : [{
                    scheme: '', primary: true, kind: auth.kind, slot: auth.slot, in: auth.in,
                    credential: auth.credential, needs: auth.needs,
                }]).map((s) => configScheme(s, options.auth));
            def.sets = 0 < sets.length ? sets.map((set) => configSet(set, schemes)) : [{
                    name: '',
                    scheme: [{ name: '', kind: auth.kind, slot: { ...auth.slot },
                            auth: { prefix: auth.prefix, in: auth.in, name: auth.name } }],
                    option: Object.values(auth.slot).filter((id) => auth.needs.includes(kit.fact.option?.[id]?.path ?? id)),
                    credential: Object.values(auth.slot).filter((id) => auth.credential.includes(kit.fact.option?.[id]?.path ?? id)),
                }];
        }
        placedDefaults(model, targetname, options, featureDefs);
    }
    return { def, json: JSON.stringify(def) };
}
// What each feature's config holds: its model's `config`, its transport role,
// and the facts its `spec` names, among its options.
function configFeatures(model, targetname) {
    const feature = (0, applicability_1.targetFeatures)(model, targetname);
    const featureDefs = {};
    (0, jostraca_1.each)(feature, (f) => {
        const fdef = { ...(f.config || {}) };
        if (null != f.transport && '' !== f.transport) {
            fdef.transport = String(f.transport);
        }
        for (const factname of Object.keys(f.spec || {}).sort()) {
            const optkey = f.spec[factname];
            const fact = SPEC_FACTS[factname]?.(model);
            if (null == fact || null == optkey || '' === optkey) {
                continue;
            }
            fdef.options = { ...(fdef.options || {}) };
            fdef.options[optkey] = { ...(fdef.options[optkey] || {}), ...fact };
        }
        featureDefs[f.name] = fdef;
    });
    return featureDefs;
}
// In a target that reads its options through the table, each default sits
// where the project sets its option, and the default of an option the project
// switched off is returned by id, for the table to hold in its place.
function placedDefaults(model, targetname, options, feature) {
    const kit = model.main?.[apidef_1.KIT];
    const target = null == targetname ? undefined : kit?.target?.[targetname];
    if (null == target || null == kit?.fact || !(0, applicability_1.providedBy)(target).includes('option')) {
        return new Map();
    }
    // Moved in copies: the maps hold the model's own nodes.
    for (const key of Object.keys(options)) {
        options[key] = copyJson(options[key]);
    }
    for (const name of Object.keys(feature)) {
        if (null != feature[name]?.options) {
            feature[name] = { ...feature[name], options: copyJson(feature[name].options) };
        }
    }
    return (0, option_1.placeDefaults)(Object.values((0, facts_1.fact)(kit, 'option')), options, feature, targetname);
}
function copyJson(val) {
    return undefined === val ? val : JSON.parse(JSON.stringify(val));
}
// The defaults a target's config leaves out, by option id.
function configOff(model, targetname) {
    return placedDefaults(model, targetname, configOptions(model), configFeatures(model, targetname));
}
// Whether the records move a default the config holds, or switch one off: the
// literal config writes each at its id, so only the data config can hold it.
function configPlaced(model, targetname) {
    const options = configOptions(model);
    const feature = configFeatures(model, targetname);
    const before = JSON.stringify([options, feature]);
    return 0 < placedDefaults(model, targetname, options, feature).size ||
        before !== JSON.stringify([options, feature]);
}
//# sourceMappingURL=utility.js.map