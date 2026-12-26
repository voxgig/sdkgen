"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeStation = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const packageMeta_1 = require("../helpers/packageMeta");
const applicability_1 = require("../helpers/applicability");
const facts_1 = require("../helpers/facts");
const station_1 = require("../helpers/station");
const targetLanguage_1 = require("../helpers/targetLanguage");
const collectDeps_1 = require("../helpers/collectDeps");
const types_1 = require("../types");
const ERROR_CATALOG_URL = 'https://github.com/voxgig/sdkgen/blob/main/docs/reference/station-errors.md';
// The module station's loader imports for `package`: the package's own name
// unless the target's port names another, or none.
function loaderModule(model, port, target) {
    return undefined === port.loader ? (0, packageMeta_1.packageName)(model, target.name) :
        null === port.loader ? undefined : port.loader(model.const.Name);
}
function bootstrap(model, port, target, slug) {
    if (true !== port.registers) {
        return `Loading this package does not register it with the station
library, so register the factory once at startup —
\`Station.provide('${slug}', ...)\`, one line — and every other line of
configuration stays in \`station.json\`.`;
    }
    if (null != port.bootstrap) {
        return port.bootstrap((0, packageMeta_1.packageName)(model, target.name));
    }
    return `Loading this package is the whole bootstrap: it registers its own
factory (constructor plus embedded config) with the station library at
module init, so \`station.sdk()\` needs no SDK import in application
code. That is what the \`package\` key above is for — it names the module
for station to load, since nothing else in this example would execute
it. An application that imports this SDK anyway can drop the key: that
import is itself the bootstrap.`;
}
function install(model, port, target) {
    if (true === port.vendored) {
        return `This SDK carries its own copy of the station library, so there is
nothing more to install.

`;
    }
    const lib = (0, station_1.stationLibrary)(model, target.name);
    if (null == lib) {
        return '';
    }
    if (!(0, collectDeps_1.optionalDeps)(model, target.name, target.deps).some((dep) => lib === dep.name)) {
        return `The station library is a dependency of this SDK: \`${lib}\`.

`;
    }
    if (null != port.peerInstall) {
        return `Installing this SDK does not install the station library: it is an
optional peer dependency, so an application that binds the SDK installs
it too, with \`${port.peerInstall(lib)}\`.

`;
    }
    const dir = port.checkout;
    if (null != dir) {
        return `Installing this SDK does not install the station library, and no
registry carries it for this language yet: an application that binds the
SDK installs it from a checkout of
[voxgig/station](https://github.com/voxgig/station), whose \`${dir}/\`
directory holds the port.

`;
    }
    return `Installing this SDK does not install the station library,
\`${lib}\`: an application that binds the SDK installs it too.

`;
}
function declarative(model, port, target, slug) {
    // The untagged ports name an instance through connect(); one with no
    // connect() names it through options().
    if (false === port.frontDoor && false === port.tagged) {
        return `### \`station.json\`

This SDK's station library has no declarative front door: it has no
\`station.sdk()\`, \`Station.provide()\` or \`station.check()\`, and no
tagged instances, so \`station.json\` builds no instance here and one
client binds per API. Bind the SDK as below. \`Station.open()\` still
reads the file for the profile, and \`connect\` applies the instance's
declared options when its own options name the instance,
\`{ instance: '${slug}' }\`.`;
    }
    if (false === port.frontDoor) {
        return `### \`station.json\`

This SDK's station library has no declarative front door: it has no
\`station.sdk()\`, \`Station.provide()\` or \`station.check()\`, so
\`station.json\` builds no instance here. Bind the SDK as below.
\`Station.open()\` still reads the file for the profile, and
\`station.options('${slug}')\` applies the instance's declared options;
\`station.options('${slug}$test')\` binds a second, tagged instance.`;
    }
    const loader = true === port.registers ? loaderModule(model, port, target) : undefined;
    const open = false === port.file ?
        `1. \`station = Station.open(...)\` — validates the \`station.json\` text
   the application passes in, since this SDK's station library looks up
   no file; constructs nothing.` :
        `1. \`station = Station.open()\` — reads and validates \`station.json\`;
   constructs nothing.`;
    return `### Declarative: \`station.json\` + \`station.sdk()\`

Declare an instance in \`station.json\` at the repo root (committable —
names and stores, never values):

\`\`\`json
{ "station": 1,
  "profiles": { "default": {
    "sdk": { "${slug}": {${null != loader ?
        `\n      "package": "${loader}"` : ''} } } } } }
\`\`\`

Then get the client where you need it:

${open}
2. \`client = station.sdk('${slug}')\` — built on first ask and cached,
   so the same name returns the same client.

${bootstrap(model, port, target, slug)}

A second instance of the same API is one more key — \`"${slug}$test"\`
beside \`"${slug}"\` — and \`station.sdk('${slug}$test')\` returns it.
SDK features are configured in the same file too: fleet-wide, per api,
or per instance. \`station.check()\` resolves and constructs every
active instance without sending a request — run it in CI.`;
}
// The option names any sdkgen SDK has used for a credential: station takes
// them out of every set of options it builds, named or not.
const CREDENTIAL_OPTIONS = ['apikey', 'token', 'username', 'password', 'secret'];
function codeList(names) {
    const quoted = names.map((name) => '`' + name + '`');
    return 1 < quoted.length ? quoted.slice(0, -1).join(', ') + ' and ' + quoted[quoted.length - 1] :
        quoted[0];
}
// The secret each credential option resolves from: a second, Basic's
// password, takes `.secret` in place of `.apikey`.
function secretNames(needs, base, env) {
    if (2 !== needs.length) {
        return { names: '`' + base + '.apikey`', vars: 'the `' + env + '_APIKEY` environment variable' };
    }
    return {
        names: '`' + base + '.apikey` for the `' + needs[0] + '` option and `' + base +
            '.secret` for `' + needs[1] + '`',
        vars: 'the `' + env + '_APIKEY` and `' + env + '_SECRET` environment variables',
    };
}
// What becomes of a key the application holds, by the calls this README
// binds with, each of which builds the client's options.
function keyOut(port, needs, slug, methods) {
    const builds = [
        ...(false !== port.frontDoor ? ['`station.sdk()`'] : []),
        true === port.connect ? '`station.connect()`' : '`station.options()`',
    ].join(' and ');
    const other = needs.filter((need) => !CREDENTIAL_OPTIONS.includes(need));
    const named = false !== port.frontDoor ?
        `\`station.sdk('${slug}')\`, or options that name it, \`{ instance: '${slug}' }\`` :
        false !== port.tagged ? `\`station.options('${slug}')\`` :
            `options that name it, \`{ instance: '${slug}' }\``;
    const unnamed = 0 === other.length ? '' : `
${codeList(other)} ${1 < other.length ? 'come' : 'comes'} out only where station knows the
instance before construction: ${named}. Otherwise ${1 < other.length ? 'they stay' : 'it stays'} in
the client, and station warns.`;
    return `Station takes the key out of the options it builds, through ${builds},
before the constructor runs, so \`${methods.options}\` and \`${methods.prepare}\` output never
carry it: they hold station's inert placeholder, or no credential. A key
passed to the constructor in options station did not build, or added to
them afterwards, stays in them.${unnamed} \`station.tap(...)\` shows live traffic.

`;
}
// A signing scheme's key is the SDK's: station resolves and places none.
function signingKey(needs, slug, options) {
    const known = needs.some((need) => CREDENTIAL_OPTIONS.includes(need)) ?
        ` once station knows the instance, \`{ instance: '${slug}' }\`` : '';
    return `### The signing key stays with the SDK

This SDK signs each request with its own \`hmac\` feature, after
station's transport wrap, so station holds no key for it and places
none: construction leaves the signing key in the options${known}, where the
SDK reads it, and \`${options}\` shows it. Station warns that it does not
hold an hmac key, and its scrub still keeps the key's values out of
what it records. \`station.tap(...)\` shows live traffic.

`;
}
function secretName(port, kit, slug, env) {
    const needs = (0, facts_1.fact)(kit, 'auth').needs;
    const methods = { options: port.options ?? 'options()', prepare: port.prepare ?? 'prepare()' };
    if ((0, facts_1.fact)(kit, 'schemes').some((s) => s.primary && 'hmac' === s.kind)) {
        return signingKey(needs, slug, methods.options);
    }
    const secretbase = env.toLowerCase();
    const two = 2 === needs.length;
    const { names, vars } = secretNames(needs, secretbase, env);
    const second = two ? ', and `.secret` for the second of its two values' : '';
    const tagged = two ?
        `\`${slug}$test\` → \`${secretbase}_test.apikey\` and \`${secretbase}_test.secret\` →
\`${env}_TEST_APIKEY\` and \`${env}_TEST_SECRET\`` :
        `\`${slug}$test\` →
\`${secretbase}_test.apikey\` → \`${env}_TEST_APIKEY\``;
    const pin = two ? '; it names the first, and the second keeps its derived name' : '';
    const out = keyOut(port, needs, slug, methods);
    if (true === port.envSecret && false === port.tagged) {
        return `### The secret comes from the environment

The credential comes from the environment, under a name derived from the
API's slug, \`${slug}\`: ${names}, read as ${vars}
this README already documents. To pin a name instead, set \`secret\` on
the instance block${pin}. This SDK's station library does not use
[sekreto](https://github.com/voxgig/sekreto): it reads the environment
alone, and a profile that names any other store gets a warning event at
\`open()\`.

${out}`;
    }
    if (true === port.envSecret) {
        return `### The secret name derives from the instance

The credential comes from the environment under a name derived from the
**instance** name — the instance token lowercased, plus \`.apikey\`${second}.
The untagged instance \`${slug}\` derives ${names}, read as
${vars} this README already documents, unchanged. A
tagged instance derives its own: ${tagged} — each instance is
a separate credentialed use of the API, and its env var is derivable from
the name you chose. To pin a name instead, set \`secret\` on the instance
block, or at the api level for several instances sharing one key${pin}.
This SDK's station library does not use
[sekreto](https://github.com/voxgig/sekreto): it reads the environment
alone, and a profile that names any other store gets a warning event at
\`open()\`.

${out}`;
    }
    return `### The secret name derives from the instance

The credential comes from [sekreto](https://github.com/voxgig/sekreto)
under a name derived from the **instance** name — the instance token
lowercased, plus \`.apikey\`${second}. The untagged instance \`${slug}\`
derives ${names} — by default ${vars} this README
already documents, unchanged. A tagged instance derives its own:
${tagged} — each instance is a separate credentialed use
of the API, and its env var is derivable from the name you chose. To
pin a name instead, set \`secret\` on the instance block, or at the
api level for several instances sharing one key${pin}. Point a profile at
a vault later and application code does not change; sekreto's own
documentation covers the stores.

${out}`;
}
const ReadmeStation = (0, component_1.cmp)(function ReadmeStation(props) {
    const { target } = props;
    const { model } = props.ctx$;
    const station = Object.values((0, applicability_1.targetFeatures)(model, target))
        .find((f) => 'station' === f?.name);
    const port = (0, targetLanguage_1.targetWording)(props.ctx$, target).station ?? {};
    if (null == station || false === port.port) {
        return;
    }
    // The descriptor slug is the model's hyphenated name (carried as
    // main.slug in the embedded config); an untagged instance ref IS the
    // slug, so this is also the default instance name.
    const slug = model.name;
    const env = (0, facts_1.fact)(model.main[types_1.KIT], 'env').prefix;
    const connect = true === port.connect;
    const frontdoor = false !== port.frontDoor;
    const tagged = false !== port.tagged;
    const secret = (0, facts_1.fact)(model.main[types_1.KIT], 'auth').apikey ? secretName(port, model.main[types_1.KIT], slug, env) : '';
    (0, jostraca_1.Content)(`
## Use with Station

This SDK ships as a [voxgig/station](https://github.com/voxgig/station)
plugin: bind it to a local \`Station\` and outbound configuration,
credentials, and observability move to one place. The feature is
present ${(0, facts_1.fact)(station, 'on') ? 'and **on by default**.' :
        'but **off by default** — nothing changes until you bind.'}

${install(model, port, target)}${declarative(model, port, target, slug)}

${secret}### Imperative: ${connect ? '`connect()`' : 'inverted binding'}${frontdoor ? ' — the retrofit path' : ''}

${connect
        ? `Bind by passing the SDK class to the station:

1. \`station = Station.open()\` — profile, env, and proxy all defaulted.
2. \`client = station.connect(${model.const.Name}SDK)\` — replaces direct
   construction${tagged ? `; \`connect(${model.const.Name}SDK, { as: 'test' })\` binds
   a second, tagged instance.` : '.'}`
        : `Bind through the constructor this SDK already has (inverted
binding): open a station, then construct with station-built options —
\`station.options()\` merges the handle, the activation entry, and the
correct feature order into the plain options the constructor accepts.`}

With no \`station.json\` at all this runs solo with everything
defaulted — the two-line form is how an existing application starts.

Station failures surface through this SDK's own error path
(\`err.code\`, \`station_*\`); the codes are catalogued in
[station error codes](${ERROR_CATALOG_URL}).
`);
});
exports.ReadmeStation = ReadmeStation;
//# sourceMappingURL=ReadmeStation.js.map