"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeStation = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const packageMeta_1 = require("../helpers/packageMeta");
const applicability_1 = require("../helpers/applicability");
const facts_1 = require("../helpers/facts");
const station_1 = require("../helpers/station");
const collectDeps_1 = require("../helpers/collectDeps");
const types_1 = require("../types");
// Targets where station.connect(SDK) is the idiomatic binding; everything
// else uses inverted binding through the SDK's own constructor.
const CONNECT_TARGETS = ['ts', 'js', 'py', 'rb', 'php', 'lua', 'perl'];
// The targets whose Main emits the load-time registration (a MainStation fragment).
const SELF_REGISTER_TARGETS = ['ts', 'js', 'go', 'py', 'rb', 'php', 'perl'];
// What each target's station port offers, read from the port. The front door
// is sdk(), provide() and check(); a tagged instance is an api$tag ref.
const NO_PORT_TARGETS = ['clojure', 'scala', 'zig', 'ocaml', 'haskell', 'lean'];
const NO_FRONT_DOOR_TARGETS = ['csharp', 'swift', 'dart', 'elixir', 'lua'];
const UNTAGGED_TARGETS = ['dart', 'elixir', 'lua'];
const ENV_SECRET_TARGETS = ['c', 'cpp', 'swift', 'dart', 'elixir', 'lua'];
// The c payload looks up no station.json: the application passes its text.
const NO_FILE_TARGETS = ['c'];
// The station feature's own source carries the library in these targets.
const VENDORED_TARGETS = ['perl', 'lua', 'c', 'cpp'];
// Ports no registry carries yet, by their directory in a station checkout.
const CHECKOUT_PORTS = {
    py: 'python', rb: 'ruby', php: 'php', elixir: 'elixir',
};
const NPM_TARGETS = ['ts', 'js'];
const ERROR_CATALOG_URL = 'https://github.com/voxgig/sdkgen/blob/main/docs/reference/station-errors.md';
// The module station's loader imports for `package`: none in go, which links
// what it imports, or in php, whose Composer autoloader loads the SDK first.
function loaderModule(model, origin, target) {
    switch (origin) {
        case 'go':
        case 'php': return undefined;
        case 'py': return model.const.Name.toLowerCase() + '_sdk';
        case 'rb': return model.const.Name + '_sdk';
        default: return (0, packageMeta_1.packageName)(model, target.name);
    }
}
function bootstrap(model, origin, target, slug) {
    if (!SELF_REGISTER_TARGETS.includes(origin)) {
        return `Loading this package does not register it with the station
library, so register the factory once at startup —
\`Station.provide('${slug}', ...)\`, one line — and every other line of
configuration stays in \`station.json\`.`;
    }
    if ('go' === origin) {
        return `Importing this package is the whole bootstrap: its \`init()\` registers
its own factory (constructor plus embedded config) with the station
library. Go cannot import a package by name at run time, so the station
library ignores a \`package\` key, with a warning. The import that names
this SDK's types is the bootstrap, and an application that reaches the
SDK only through station imports it blank:
\`import _ "${(0, packageMeta_1.packageName)(model, target.name)}"\`.`;
    }
    if ('php' === origin) {
        return `Loading this package is the whole bootstrap: Composer's autoloader
loads its entry file, which registers its own factory (constructor plus
embedded config) with the station library, whether that file runs before
the library's own or after it. So \`station.sdk()\` needs no SDK import
in application code, and \`station.json\` needs no \`package\` key.`;
    }
    return `Loading this package is the whole bootstrap: it registers its own
factory (constructor plus embedded config) with the station library at
module init, so \`station.sdk()\` needs no SDK import in application
code. That is what the \`package\` key above is for — it names the module
for station to load, since nothing else in this example would execute
it. An application that imports this SDK anyway can drop the key: that
import is itself the bootstrap.`;
}
function install(model, origin, target) {
    if (VENDORED_TARGETS.includes(origin)) {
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
    if (NPM_TARGETS.includes(origin)) {
        return `Installing this SDK does not install the station library: it is an
optional peer dependency, so an application that binds the SDK installs
it too, with \`npm install ${lib}\`.

`;
    }
    const dir = CHECKOUT_PORTS[origin];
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
function declarative(model, origin, target, slug) {
    // The untagged ports name an instance through connect(); csharp and swift
    // have no connect(), and name it through options().
    if (NO_FRONT_DOOR_TARGETS.includes(origin) && UNTAGGED_TARGETS.includes(origin)) {
        return `### \`station.json\`

This SDK's station library has no declarative front door: it has no
\`station.sdk()\`, \`Station.provide()\` or \`station.check()\`, and no
tagged instances, so \`station.json\` builds no instance here and one
client binds per API. Bind the SDK as below. \`Station.open()\` still
reads the file for the profile, and \`connect\` applies the instance's
declared options when its own options name the instance,
\`{ instance: '${slug}' }\`.`;
    }
    if (NO_FRONT_DOOR_TARGETS.includes(origin)) {
        return `### \`station.json\`

This SDK's station library has no declarative front door: it has no
\`station.sdk()\`, \`Station.provide()\` or \`station.check()\`, so
\`station.json\` builds no instance here. Bind the SDK as below.
\`Station.open()\` still reads the file for the profile, and
\`station.options('${slug}')\` applies the instance's declared options;
\`station.options('${slug}$test')\` binds a second, tagged instance.`;
    }
    const loader = SELF_REGISTER_TARGETS.includes(origin) ?
        loaderModule(model, origin, target) : undefined;
    const open = NO_FILE_TARGETS.includes(origin) ?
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

${bootstrap(model, origin, target, slug)}

A second instance of the same API is one more key — \`"${slug}$test"\`
beside \`"${slug}"\` — and \`station.sdk('${slug}$test')\` returns it.
SDK features are configured in the same file too: fleet-wide, per api,
or per instance. \`station.check()\` resolves and constructs every
active instance without sending a request — run it in CI.`;
}
function secretName(origin, slug, env) {
    const secretbase = env.toLowerCase();
    const secretname = secretbase + '.apikey';
    if (ENV_SECRET_TARGETS.includes(origin) && UNTAGGED_TARGETS.includes(origin)) {
        return `### The secret comes from the environment

The credential comes from the environment, under a name derived from the
API's slug, \`${slug}\`: \`${secretname}\`, read as the \`${env}_APIKEY\`
environment variable this README already documents. To pin a name
instead, set \`secret\` on the instance block. This SDK's station library
does not use [sekreto](https://github.com/voxgig/sekreto): it reads the
environment alone, and a profile that names any other store gets a
warning event at \`open()\`. The key stays out of \`options()\` and
\`prepare()\` output; \`station.tap(...)\` shows live traffic.

`;
    }
    if (ENV_SECRET_TARGETS.includes(origin)) {
        return `### The secret name derives from the instance

The credential comes from the environment under a name derived from the
**instance** name — the instance token lowercased, plus \`.apikey\`. The
untagged instance \`${slug}\` derives \`${secretname}\`, read as the
\`${env}_APIKEY\` environment variable this README already documents,
unchanged. A tagged instance derives its own: \`${slug}$test\` →
\`${secretbase}_test.apikey\` → \`${env}_TEST_APIKEY\` — each instance is
a separate credentialed use of the API, and its env var is derivable from
the name you chose. To pin a name instead, set \`secret\` on the instance
block, or at the api level for several instances sharing one key. This
SDK's station library does not use
[sekreto](https://github.com/voxgig/sekreto): it reads the environment
alone, and a profile that names any other store gets a warning event at
\`open()\`. The key stays out of \`options()\` and \`prepare()\` output;
\`station.tap(...)\` shows live traffic.

`;
    }
    return `### The secret name derives from the instance

The credential comes from [sekreto](https://github.com/voxgig/sekreto)
under a name derived from the **instance** name — the instance token
lowercased, plus \`.apikey\`. The untagged instance \`${slug}\` derives
\`${secretname}\` — by default the \`${env}_APIKEY\` environment
variable this README already documents, unchanged. A tagged instance
derives its own: \`${slug}$test\` → \`${secretbase}_test.apikey\` →
\`${env}_TEST_APIKEY\` — each instance is a separate credentialed use
of the API, and its env var is derivable from the name you chose. To
pin a name instead, set \`secret\` on the instance block, or at the
api level for several instances sharing one key. Point a profile at a
vault later and application code does not change; sekreto's own
documentation covers the stores. The key stays out of \`options()\` and
\`prepare()\` output; \`station.tap(...)\` shows live traffic.

`;
}
const ReadmeStation = (0, component_1.cmp)(function ReadmeStation(props) {
    const { target } = props;
    const { model } = props.ctx$;
    const station = Object.values((0, applicability_1.targetFeatures)(model, target))
        .find((f) => 'station' === f?.name);
    const origin = (0, packageMeta_1.originName)(model, target.name);
    if (null == station || NO_PORT_TARGETS.includes(origin)) {
        return;
    }
    // The descriptor slug is the model's hyphenated name (carried as
    // main.slug in the embedded config); an untagged instance ref IS the
    // slug, so this is also the default instance name.
    const slug = model.name;
    const env = (0, facts_1.fact)(model.main[types_1.KIT], 'env').prefix;
    const connect = CONNECT_TARGETS.includes(origin);
    const frontdoor = !NO_FRONT_DOOR_TARGETS.includes(origin);
    const tagged = !UNTAGGED_TARGETS.includes(origin);
    const secret = (0, facts_1.fact)(model.main[types_1.KIT], 'auth').apikey ? secretName(origin, slug, env) : '';
    (0, jostraca_1.Content)(`
## Use with Station

This SDK ships as a [voxgig/station](https://github.com/voxgig/station)
plugin: bind it to a local \`Station\` and outbound configuration,
credentials, and observability move to one place. The feature is
present ${(0, facts_1.fact)(station, 'on') ? 'and **on by default**.' :
        'but **off by default** — nothing changes until you bind.'}

${install(model, origin, target)}${declarative(model, origin, target, slug)}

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