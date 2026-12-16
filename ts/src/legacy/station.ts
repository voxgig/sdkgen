/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import type { StationWording } from '../helpers/wording'


// Targets where station.connect(SDK) binds; the rest bind through the SDK's own constructor.
const CONNECT_TARGETS = ['ts', 'js', 'py', 'rb', 'php', 'lua', 'perl']

// The targets whose Main emits the load-time registration (a MainStation fragment).
const SELF_REGISTER_TARGETS = ['ts', 'js', 'go', 'py', 'rb', 'php', 'perl']

// What each target's station port offers, read from the port.
const NO_PORT_TARGETS = ['clojure', 'scala', 'zig', 'ocaml', 'haskell', 'lean']
const NO_FRONT_DOOR_TARGETS = ['csharp', 'swift', 'dart', 'elixir', 'lua']
const UNTAGGED_TARGETS = ['dart', 'elixir', 'lua']
const ENV_SECRET_TARGETS = ['c', 'cpp', 'swift', 'dart', 'elixir', 'lua']
// The c payload looks up no station.json: the application passes its text.
const NO_FILE_TARGETS = ['c']
// The station feature's own source carries the library in these targets.
const VENDORED_TARGETS = ['perl', 'lua', 'c', 'cpp']
// Ports no registry carries yet, by their directory in a station checkout.
const CHECKOUT_PORTS: Record<string, string> = {
  py: 'python', rb: 'ruby', php: 'php', elixir: 'elixir',
}
const NPM_TARGETS = ['ts', 'js']


const LOADER: Record<string, null | ((Name: string) => string)> = {
  // go links what it imports, and Composer's autoloader loads the SDK first.
  go: null,
  php: null,
  py: (Name) => Name.toLowerCase() + '_sdk',
  rb: (Name) => Name + '_sdk',
}


const BOOTSTRAP: Record<string, (pkg: string) => string> = {
  go: (pkg) => `Importing this package is the whole bootstrap: its \`init()\` registers
its own factory (constructor plus embedded config) with the station
library. Go cannot import a package by name at run time, so the station
library ignores a \`package\` key, with a warning. The import that names
this SDK's types is the bootstrap, and an application that reaches the
SDK only through station imports it blank:
\`import _ "${pkg}"\`.`,

  php: () => `Loading this package is the whole bootstrap: Composer's autoloader
loads its entry file, which registers its own factory (constructor plus
embedded config) with the station library, whether that file runs before
the library's own or after it. So \`station.sdk()\` needs no SDK import
in application code, and \`station.json\` needs no \`package\` key.`,
}


// What a target name's station port offered while the generator held every target's.
function legacyStation(name: string): StationWording {
  const own = <T>(table: Record<string, T>): T | undefined =>
    Object.prototype.hasOwnProperty.call(table, name) ? table[name] : undefined

  return {
    ...(NO_PORT_TARGETS.includes(name) ? { port: false } : {}),
    ...(CONNECT_TARGETS.includes(name) ? { connect: true } : {}),
    ...(SELF_REGISTER_TARGETS.includes(name) ? { registers: true } : {}),
    ...(NO_FRONT_DOOR_TARGETS.includes(name) ? { frontDoor: false } : {}),
    ...(UNTAGGED_TARGETS.includes(name) ? { tagged: false } : {}),
    ...(ENV_SECRET_TARGETS.includes(name) ? { envSecret: true } : {}),
    ...(NO_FILE_TARGETS.includes(name) ? { file: false } : {}),
    ...(VENDORED_TARGETS.includes(name) ? { vendored: true } : {}),
    ...(NPM_TARGETS.includes(name) ? { peerInstall: (lib: string) => `npm install ${lib}` } : {}),
    ...(null == own(CHECKOUT_PORTS) ? {} : { checkout: own(CHECKOUT_PORTS) }),
    ...(undefined === own(LOADER) ? {} : { loader: own(LOADER) }),
    ...(null == own(BOOTSTRAP) ? {} : { bootstrap: own(BOOTSTRAP) }),
  }
}


export {
  legacyStation,
}
