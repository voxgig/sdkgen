"use strict";
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.PUBLISH_OVERRIDES = exports.ANCHOR_RE = exports.ANCHOR = void 0;
exports.aontuKey = aontuKey;
exports.compileModel = compileModel;
exports.includeLine = includeLine;
exports.publishOverrideProbe = publishOverrideProbe;
exports.schemaHooks = schemaHooks;
exports.slashComments = slashComments;
exports.strictAontu = strictAontu;
exports.unquoted = unquoted;
exports.unsetOptions = unsetOptions;
const aontu_1 = require("aontu");
const node_module_1 = require("node:module");
const node_fs_1 = __importDefault(require("node:fs"));
const node_path_1 = __importDefault(require("node:path"));
const shipped_1 = require("./shipped");
// The provenance anchor. The literal line a shipped definition carries so the
// stamp has somewhere to hang (helpers/stdrep), and therefore the one thing
// a package's definition must not lose.
const ANCHOR = "base: 'BASE'";
exports.ANCHOR = ANCHOR;
const ANCHOR_RE = /^[ \t]*base: 'BASE'[ \t]*$/m;
exports.ANCHOR_RE = ANCHOR_RE;
// An aontu map key that is safe unquoted. Everything else — a hyphen
// (`a-b`), a dot (`a.v2`), a leading digit (`2a`) — has to be quoted or
// the file does not parse, and the ITEM name grammar admits all three.
const BARE_KEY_RE = /^[A-Za-z_$][A-Za-z0-9_$]*$/;
function aontuKey(name) {
    return BARE_KEY_RE.test(name) ? name : "'" + name + "'";
}
function unquoted(line) {
    return line.replace(/'[^']*'|"[^"]*"|`[^`]*`/g, '');
}
function code(line) {
    return unquoted(line).split('#')[0];
}
function slashComments(text) {
    const found = [];
    String(text).split('\n').forEach((line, i) => {
        if (/(^|\s)(\/\/|\/\*)/.test(code(line))) {
            found.push({ line: i + 1, text: line.trim() });
        }
    });
    return found;
}
function strictAontu(options) {
    const aontu = new aontu_1.Aontu(options);
    aontu.lang.jsonic.options({ comment: { def: { slash: null, multi: null } } });
    return aontu;
}
// An `@` include line for a path, quoted so a path containing a quote or a
// backslash — a Windows path, or the pathological ones the provenance tests
// exercise — cannot end the string early.
function includeLine(file) {
    return "@'" + String(file).replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'";
}
function tidy(msg) {
    const lines = String(msg)
        .replace(new RegExp(String.fromCharCode(27) + "\\[[0-9;]*m", 'g'), '')
        .split('\n');
    const cut = lines.findIndex((l) => l.trimStart().startsWith('-->'));
    return (cut < 0 ? lines : lines.slice(0, cut))
        .map((l) => l.trim())
        .filter((l) => '' !== l)
        .join(' ');
}
function compileModel(src, path, opts) {
    const errs = [];
    const text = true === opts?.schema ?
        includeLine((0, shipped_1.schemaFile)()) + '\n' + src : src;
    try {
        const localRequire = Object.assign((0, node_module_1.createRequire)(node_path_1.default.resolve(path)), { main: require.main });
        const options = { require: localRequire };
        const aontu = false === opts?.strict ? new aontu_1.Aontu(options) : strictAontu(options);
        const model = aontu.generate(text, { path, errs });
        return {
            model,
            errors: errs.map((e) => tidy((null == e.why ? '' : '[' + e.why + '] ') + (e.msg ?? String(e)))),
            why: whyOf(errs),
        };
    }
    catch (err) {
        return {
            errors: [tidy(err.message ?? String(err))],
            why: whyOf('function' === typeof err?.errs ? err.errs() : []),
        };
    }
}
function whyOf(errs) {
    return errs.map((e) => e?.why).filter((w) => 'string' === typeof w);
}
// aontu's codes for a value that unified but is not concrete.
const NO_VALUE_WHY = ['mapval_no_gen', 'mapval_spread_required', 'disjunct_no_gen', 'listval_no_gen'];
const SAMPLE_VALUES = ["''", '0', 'false', '{}', '[]'];
// Options declared with no default, and an overlay giving each a sample value
// so the rest of the battery reads the file as a project that sets them would.
function unsetOptions(src, path, feature) {
    const prefix = ['main', 'kit', 'feature', feature, 'config', 'options'];
    const options = new Set();
    const lines = [];
    for (let pass = 0; pass < 8; pass++) {
        const unset = noValuePaths(src + '\n' + lines.join('\n'), path);
        if (null == unset) {
            return 0 === pass ? undefined : { options: [...options].sort() };
        }
        if (0 === unset.length) {
            return 0 === options.size ? undefined : { options: [...options].sort(), overlay: lines.join('\n') };
        }
        for (const at of unset) {
            if (!prefix.every((k, i) => k === at[i]) || at.length <= prefix.length) {
                return 0 === options.size ? undefined : { options: [...options].sort() };
            }
            options.add(at[prefix.length]);
            const key = at.map(aontuKey).join(': ');
            const fill = SAMPLE_VALUES.map((v) => key + ': ' + v).find((line) => {
                const left = noValuePaths(src + '\n' + [...lines, line].join('\n'), path);
                return null != left && !left.some((p) => p.join('.') === at.join('.'));
            });
            if (null == fill) {
                return { options: [...options].sort() };
            }
            lines.push(fill);
        }
    }
    return { options: [...options].sort() };
}
// Undefined when the compile fails for any other reason.
function noValuePaths(src, path) {
    const errs = [];
    try {
        const localRequire = Object.assign((0, node_module_1.createRequire)(node_path_1.default.resolve(path)), { main: require.main });
        strictAontu({ require: localRequire }).generate(src, { path, errs });
    }
    catch (err) {
        errs.push(...('function' === typeof err?.errs ? err.errs() : [err]));
    }
    if (errs.some((e) => !NO_VALUE_WHY.includes(e?.why) || !Array.isArray(e?.path))) {
        return undefined;
    }
    return errs.map((e) => e.path.map(String));
}
const PUBLISH_OVERRIDES = [
    ['publish: version', "'9.9.9'", "'8.8.8'"],
    ['publish: tag: active', 'false', 'true'],
    ['publish: registry: state', "'active'", "'inactive'"],
    ['publish: registry: active', 'true', 'false'],
    ['publish: registry: package', "'@acme/pinned'", "'@acme/other'"],
];
exports.PUBLISH_OVERRIDES = PUBLISH_OVERRIDES;
// The probe: unify the target model with a project that sets each of them,
// once per sentinel set. EITHER conflicting means the key is pinned.
function publishOverrideProbe(src, path, tname) {
    const key = aontuKey(tname);
    const run = (pick) => compileModel([src, ...PUBLISH_OVERRIDES.map((o) => 'main: kit: target: ' + key + ': ' + o[0] + ': ' + pick(o))]
        .join('\n'), path);
    const first = run((o) => o[1]);
    const second = run((o) => o[2]);
    return {
        model: first.model ?? second.model,
        errors: [...first.errors, ...second.errors],
        why: [...first.why, ...second.why],
    };
}
// A feature hook the schema does not list still unifies, through `hook: &:`,
// so a misspelled one is caught only by comparing against this list.
let schemaHookNames = null;
function schemaHooks() {
    if (null == schemaHookNames) {
        const probe = compileModel(node_fs_1.default.readFileSync((0, shipped_1.schemaFile)(), 'utf8') +
            "\nmain: kit: feature: 'hook$': title: ''\n", (0, shipped_1.schemaFile)(), { strict: false });
        schemaHookNames = Object.keys(probe.model?.main?.kit?.feature?.['hook$']?.hook ?? {}).sort();
    }
    return schemaHookNames;
}
//# sourceMappingURL=modelcheck.js.map