"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.clientOptions = clientOptions;
const apidef_1 = require("@voxgig/apidef");
const facts_1 = require("./facts");
const option_1 = require("./option");
// The options a caller sets, in the order a table lists them, by path. Each is
// listed only where an active option record is set at or under it.
const DOCUMENTED = [
    ['apikey', 'string', 'API key for authentication.'],
    ['secret', 'string', 'API secret for authentication.'],
    ['base', 'string', 'Base URL of the API server.'],
    ['prefix', 'string', 'URL path prefix prepended to all requests.'],
    ['suffix', 'string', 'URL path suffix appended to all requests.'],
    ['headers', 'map', 'Headers sent with every request.'],
    ['params', 'map', 'Defaults for the path and query parameters an operation declares, keyed by the model\'s name or the API\'s: used where the call and the entity give none, and for the placeholders of a direct request\'s path. A parameter no operation declares is never sent.'],
    ['feature', 'map', 'Feature activation flags.'],
    ['extend', 'list', 'Additional feature instances to load.'],
    ['system', 'map', 'System overrides, such as a custom fetch function.'],
    ['tls', 'map', 'Trust for the transport\'s TLS: `fingerprint`, the server certificate\'s SHA-256, bare or colon-paired, or `ca`, a PEM trusted as the authority. Verification stays on.'],
];
// The rows of a client options table: the server variables first where the
// URL is a template, the credential where the auth fact names it, then the rest.
// Kept as 4.66.0 gave them, for components that read `kind`; the bundled
// components read optionDocs, which follows the records.
function clientOptions(model) {
    const kit = model.main[apidef_1.KIT];
    const auth = (0, facts_1.fact)(kit, 'auth');
    const declared = new Set(Object.values((0, facts_1.fact)(kit, 'option'))
        .filter((rec) => rec.active && null == rec.feature)
        .map((rec) => (0, option_1.pathKeys)(rec)[0]));
    const svars = (0, facts_1.fact)(kit, 'server');
    const required = svars.filter((v) => v.required);
    const rows = 0 === svars.length ? [] : [{
            name: 'server', kind: 'map',
            desc: (0 === required.length ? '' : '**Required.** ') +
                'Values for the server-URL variables: ' +
                [...required.map((v) => '`' + v.name + '`'),
                    ...svars.filter((v) => !v.required)
                        .map((v) => '`' + v.name + '` (default `' + v.dflt + '`)')].join(', ') +
                '. The API base URL is a template over them.',
        }];
    for (const [name, kind, desc] of DOCUMENTED) {
        if (declared.has(name) && ('apikey' !== name || auth.apikey) &&
            ('secret' !== name || auth.secret)) {
            rows.push({ name, kind, desc });
        }
    }
    return rows;
}
//# sourceMappingURL=clientOptions.js.map