"use strict";
var __createBinding = (this && this.__createBinding) || (Object.create ? (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    var desc = Object.getOwnPropertyDescriptor(m, k);
    if (!desc || ("get" in desc ? !m.__esModule : desc.writable || desc.configurable)) {
      desc = { enumerable: true, get: function() { return m[k]; } };
    }
    Object.defineProperty(o, k2, desc);
}) : (function(o, m, k, k2) {
    if (k2 === undefined) k2 = k;
    o[k2] = m[k];
}));
var __setModuleDefault = (this && this.__setModuleDefault) || (Object.create ? (function(o, v) {
    Object.defineProperty(o, "default", { enumerable: true, value: v });
}) : function(o, v) {
    o["default"] = v;
});
var __importStar = (this && this.__importStar) || (function () {
    var ownKeys = function(o) {
        ownKeys = Object.getOwnPropertyNames || function (o) {
            var ar = [];
            for (var k in o) if (Object.prototype.hasOwnProperty.call(o, k)) ar[ar.length] = k;
            return ar;
        };
        return ownKeys(o);
    };
    return function (mod) {
        if (mod && mod.__esModule) return mod;
        var result = {};
        if (mod != null) for (var k = ownKeys(mod), i = 0; i < k.length; i++) if (k[i] !== "default") __createBinding(result, mod, k[i]);
        __setModuleDefault(result, mod);
        return result;
    };
})();
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.generateByTarget = generateByTarget;
exports.ownerTarget = ownerTarget;
const node_path_1 = __importDefault(require("node:path"));
const JostracaModule = __importStar(require("jostraca"));
const generated_1 = require("./generated");
const doccheck_1 = require("./doccheck");
const META = ['.jostraca', 'jostraca.meta.log'];
// The target a child of the Root's Project belongs to: its folder, or the
// `target` prop of a component placed at the project root.
function ownerTarget(spec, targets) {
    const props = spec?.props;
    if ('Folder' === spec?.component?.name && targets.has(props?.name)) {
        return props.name;
    }
    const name = props?.target?.name;
    return 'string' === typeof name && targets.has(name) ? name : undefined;
}
// jostraca consults the filter of a node's parent before it defines a child,
// so every node gets a gate that only a project node applies.
const Steer = JostracaModule.cmp(function Steer(props) {
    const { ctx$, gate } = props;
    if (!gate.callsites) {
        ctx$.debug = undefined;
    }
    let current = ctx$.node;
    Object.defineProperty(ctx$, 'node', {
        configurable: true,
        enumerable: true,
        get: () => current,
        set: (node) => {
            if (null != node && 'object' === typeof node &&
                !Object.prototype.hasOwnProperty.call(node, 'filter')) {
                node.filter = (spec) => 'project' !== node.kind || admit(gate, spec);
            }
            current = node;
        },
    });
});
function admit(gate, spec) {
    gate.seen = true;
    const owner = ownerTarget(spec, gate.targets);
    if ('' === gate.pass && null != owner) {
        gate.deferred.add(owner);
    }
    return (null == owner ? '' : owner) === gate.pass;
}
const Keep = JostracaModule.cmp(function Keep(props) {
    props.holder.root = props.ctx$.root;
});
// Generates the Root one target at a time, so each target's tree is written
// and released before the next is defined: peak memory is the largest
// target's, not the sum. The output, the claims and the jostraca meta log are
// those of a single pass.
async function generateByTarget(spec) {
    const { jostraca, jopts, fs, dryrun } = spec;
    const targets = new Set(spec.targets);
    const metapath = node_path_1.default.join(spec.folder, ...META);
    const prior = !dryrun && fs.existsSync(metapath) ? String(fs.readFileSync(metapath, 'utf8')) : null;
    const files = {};
    const audit = [];
    const claims = { files: {}, once: [], injected: [], copies: [], scopes: [] };
    const docs = { written: new Set(), copied: [], docs: new Map() };
    let meta = undefined;
    let when = undefined;
    const queue = [''];
    let passes = 0;
    while (0 < queue.length) {
        const pass = queue.shift();
        if (0 < passes && !dryrun) {
            restore(fs, metapath, prior);
        }
        const gate = { pass, callsites: spec.callsites, targets, seen: false, deferred: new Set() };
        await runPass(spec, gate, (jres, root) => {
            spec.each(jres);
            when = when ?? jres?.when;
            for (const [list, paths] of Object.entries(jres?.files ?? {})) {
                if (Array.isArray(paths)) {
                    (files[list] = files[list] ?? []).push(...paths);
                }
            }
            audit.push(...savedEntries(jres));
            mergeClaims(claims, (0, generated_1.claimedFiles)(root, spec.folder));
            (0, doccheck_1.docInputs)(root, spec.folder, docs);
        });
        passes++;
        meta = mergeMeta(meta, dryrun ? undefined : readMeta(fs, metapath));
        if ('' === pass && gate.seen) {
            queue.push(...spec.targets.filter((name) => gate.deferred.has(name)));
        }
    }
    if (1 < passes && null != meta) {
        fs.writeFileSync(metapath, JSON.stringify(meta, null, 2));
    }
    return { jres: { files, when, audit: () => audit }, claims, docs, passes };
}
// Its own frame, so nothing of the pass's tree outlives it on the caller's.
async function runPass(spec, gate, take) {
    const holder = {};
    const jres = await spec.jostraca.generate(spec.jopts, async () => {
        Steer({ gate });
        await spec.define();
        Keep({ holder });
    });
    take(jres, holder.root);
}
function savedEntries(jres) {
    const audit = 'function' === typeof jres?.audit ? jres.audit() : [];
    return (Array.isArray(audit) ? audit : [])
        .filter((entry) => 'string' === typeof entry?.[1]?.action &&
        'string' === typeof entry?.[1]?.path)
        .map((entry) => [entry[0], { action: entry[1].action, path: entry[1].path }]);
}
function mergeClaims(into, from) {
    Object.assign(into.files, from.files);
    into.once.push(...from.once);
    into.injected.push(...from.injected);
    into.copies.push(...from.copies);
    into.scopes.push(...from.scopes);
}
function restore(fs, path, text) {
    if (null != text) {
        fs.writeFileSync(path, text);
    }
    else if (fs.existsSync(path)) {
        fs.unlinkSync(path);
    }
}
function readMeta(fs, path) {
    try {
        return fs.existsSync(path) ? JSON.parse(String(fs.readFileSync(path, 'utf8'))) : undefined;
    }
    catch {
        return undefined;
    }
}
function mergeMeta(into, next) {
    if (null == next) {
        return into;
    }
    return null == into ? next : { ...next, files: { ...into.files, ...next.files } };
}
//# sourceMappingURL=targetrun.js.map