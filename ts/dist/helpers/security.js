"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.deriveSecurity = deriveSecurity;
exports.infoSecurity = infoSecurity;
exports.withSecurity = withSecurity;
const apidef_1 = require("@voxgig/apidef");
// The one place that knows both model shapes; every reader takes `info.security`.
function isMap(v) {
    return null != v && 'object' === typeof v && !Array.isArray(v);
}
const DESCRIBED = ['type', 'in', 'name', 'prefix'];
function describeScheme(name, scheme) {
    const out = { scheme: name };
    if ('hmac' === scheme.type) {
        out.type = 'hmac';
        if (isMap(scheme.hmac)) {
            out.hmac = structuredClone(scheme.hmac);
        }
        return out;
    }
    for (const key of DESCRIBED) {
        if (undefined !== scheme[key]) {
            out[key] = scheme[key];
        }
    }
    return out;
}
// The scheme the first set names first is the one a client sends alone; every
// other set is an alternative, as is the first where it pairs schemes.
function infoSecurity(info) {
    const schemes = info?.scheme;
    const requirement = info?.requirement;
    if (!isMap(schemes) || !Array.isArray(requirement) || 0 === requirement.length) {
        return undefined;
    }
    const known = (name) => 'string' === typeof name &&
        Object.prototype.hasOwnProperty.call(schemes, name) && isMap(schemes[name]);
    const sets = requirement.filter((set) => Array.isArray(set) && 0 < set.length && set.every(known));
    if (0 === sets.length) {
        return undefined;
    }
    const name = sets[0][0];
    const out = describeScheme(name, schemes[name]);
    const alternatives = sets.filter((set) => !(1 === set.length && name === set[0]))
        .map((set) => set.map((other) => describeScheme(other, schemes[other])));
    if (0 < alternatives.length) {
        out.alternatives = alternatives;
    }
    if (isMap(schemes[name].exchange)) {
        out.exchange = structuredClone(schemes[name].exchange);
    }
    return out;
}
// Keys already under `info.security` win over derived ones.
function withSecurity(info) {
    const derived = infoSecurity(info);
    if (null != derived) {
        info.security = { ...derived, ...(isMap(info.security) ? info.security : {}) };
    }
    return info;
}
function deriveSecurity(model) {
    withSecurity(model?.main?.[apidef_1.KIT]?.info);
    return model;
}
//# sourceMappingURL=security.js.map