"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.goModule = goModule;
exports.goVersion = goVersion;
exports.goPackageIdent = goPackageIdent;
exports.projectName = projectName;
exports.zigName = zigName;
exports.mavenGroup = mavenGroup;
exports.formedName = formedName;
exports.ecoPackageName = ecoPackageName;
exports.legacyPackage = legacyPackage;
exports.legacyProjectPackages = legacyProjectPackages;
const apidef_1 = require("@voxgig/apidef");
const jostraca_1 = require("jostraca");
const packageMeta_1 = require("../helpers/packageMeta");
function goModule(model, target) {
    const declared = model?.main?.[apidef_1.KIT]?.target?.[target]?.module?.path;
    if (null != declared && '' !== declared) {
        return String(declared);
    }
    const { host, path } = (0, packageMeta_1.repoInfo)(model);
    return `${host}/${path}/${target}`;
}
function goVersion(model, target, fallback) {
    const declared = model?.main?.[apidef_1.KIT]?.target?.[target]?.module?.goversion;
    if (null != declared && '' !== declared) {
        return String(declared);
    }
    return fallback || '1.21';
}
function goPackageIdent(model, target) {
    const declared = model?.main?.[apidef_1.KIT]?.target?.[target]?.module?.package;
    if (null != declared && '' !== declared) {
        return String(declared);
    }
    const ident = (s) => String(s || '').replace(/[^a-z0-9]/gi, '').toLowerCase();
    const org = ident((model.origin || 'voxgig-sdk').replace(/-sdk$/, ''));
    let slug = ident(model.name);
    if ('' !== org && slug.startsWith(org)) {
        slug = slug.slice(org.length);
    }
    return org + slug + 'sdk';
}
// The command that installs from the release tag: the Go proxy resolves a
// module from its tag, and `go install` builds a module whose root is `main`.
const VENDOR = {
    go: (name) => `go get ${name}@latest`,
    'go-cli': (name) => `go install ${name}@latest`,
    'go-mcp': (name) => `go install ${name}@latest`,
};
// The ecosystems a caller could name in place of a target, each with the
// target whose declared package it read.
const ECO_TARGET = {
    npm: 'ts', pypi: 'py', gem: 'rb', luarocks: 'lua', composer: 'php',
};
// The name a language forms for the project's package, by the language's
// name or its ecosystem's.
function formedName(lang, x) {
    const { slug, origin, base } = x;
    const npmScoped = `@${origin}/${base}`;
    switch (lang) {
        case 'npm':
        case 'ts':
            return npmScoped;
        case 'js':
            return `${npmScoped}-js`;
        case 'pypi':
        case 'py':
        case 'gem':
        case 'rb':
        case 'luarocks':
        case 'lua':
            return `${origin}-${base}`;
        case 'composer':
        case 'php':
            return `${origin}/${base}`;
        case 'go':
        case 'go-cli':
        case 'go-mcp':
            return goModule(x.model, x.target);
        case 'py-data':
            return `${origin}-${base}-data`;
        case 'java':
        case 'kotlin':
        case 'scala':
            return mavenGroup(origin) + ':' + base;
        case 'rust':
        case 'ocaml':
            return `${origin.replace(/-sdk$/, '')}-${base}`.toLowerCase().replace(/[^a-z0-9-]/g, '-');
        case 'zig':
            return zigName(`${slug}_sdk`);
        case 'elixir':
            return String(slug).toLowerCase().replace(/[^a-z0-9_]+/g, '_');
        case 'csharp':
            return projectName(slug) + '.Sdk';
        case 'perl':
            return projectName(slug) + 'SDK';
        case 'swift':
            return projectName(slug) + 'Sdk';
        case 'clojure':
            return `org.clojars.${origin}/${base}`;
        default:
            return `${origin}-${base}`;
    }
}
// The package an ecosystem's name asked for, or undefined for any other name.
function ecoPackageName(model, eco) {
    const target = ECO_TARGET[eco];
    if (null == target) {
        return undefined;
    }
    const declared = model?.main?.[apidef_1.KIT]?.target?.[target]?.publish?.registry?.package;
    return null != declared && '' !== declared ? String(declared) : formedName(eco, (0, packageMeta_1.packageInput)(model, eco));
}
// The project's Name as the Root names its classes and modules.
function projectName(slug) {
    const named = {};
    (0, jostraca_1.names)(named, String(slug));
    return named.Name;
}
// A zig package name is an identifier zig holds to ZIG_NAME_MAX; a longer one
// keeps its head and gains a hash of the whole.
const ZIG_NAME_MAX = 32;
function zigName(raw) {
    const snake = raw.toLowerCase().replace(/[^a-z0-9_]/g, '_');
    const name = /^[0-9]/.test(snake) ? '_' + snake : snake;
    return name.length <= ZIG_NAME_MAX ? name :
        name.slice(0, ZIG_NAME_MAX - 9) + '_' + crc32(name).toString(16).padStart(8, '0');
}
// CRC-32 (IEEE 802.3, reflected), the one zig's std.hash.Crc32 computes.
function crc32(text) {
    let crc = 0xffffffff;
    for (let i = 0; i < text.length; i++) {
        crc ^= text.charCodeAt(i) & 0xff;
        for (let b = 0; b < 8; b++) {
            crc = (crc >>> 1) ^ (0xedb88320 & -(crc & 1));
        }
    }
    return (crc ^ 0xffffffff) >>> 0;
}
// A JVM package is published as `<group>:<artifact>`; a declared name without
// a group is the artifact.
const JVM_ORIGINS = ['java', 'kotlin', 'scala'];
function mavenGroup(origin) {
    return 'com.' + origin.replace(/-sdk$/, '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase();
}
// For any other consumer packageName would answer the SDK's own name.
const NAMED_CONSUMERS = ['go-cli', 'go-mcp', 'py-data'];
const INSTALL = {
    ts: (name) => `npm install ${name}`,
    js: (name) => `npm install ${name}`,
    py: (name) => `pip install ${name}`,
    'py-data': (name) => `pip install ${name}`,
    php: (name) => `composer require ${name}`,
    rb: (name) => `gem install ${name}`,
    lua: (name) => `luarocks install ${name}`,
    go: (name) => `go get ${name}`,
    rust: (name) => `cargo add ${name}`,
    csharp: (name) => `dotnet add package ${name}`,
    perl: (name) => `cpanm ${name}`,
    ocaml: (name) => `opam install ${name}`,
    // No package manager installs these: the release tag is the route.
    c: (_name, x) => `install from the git tag: ${x.tagsUrl}`,
    zig: (_name, x) => `install from the git tag: ${x.tagsUrl}`,
};
const GO_CONSUMERS = ['go-cli', 'go-mcp'];
// A registry read the same under every target.
const REGISTRY_LABEL = {
    npm: 'npm',
    pypi: 'PyPI',
    packagist: 'Packagist',
    rubygems: 'RubyGems',
    luarocks: 'LuaRocks',
    'crates.io': 'crates.io',
    nuget: 'NuGet',
    'maven-central': 'Maven Central',
    clojars: 'Clojars',
    hex: 'Hex',
    cpan: 'CPAN',
    opam: 'opam',
    swiftpm: 'Swift Package Manager',
};
// How a target name's package was named and installed while the generator
// held every target's rules.
function legacyPackage(name) {
    const own = (table) => Object.prototype.hasOwnProperty.call(table, name) ? table[name] : undefined;
    const vendor = own(VENDOR);
    return {
        name: (x) => formedName(name, x),
        ...(JVM_ORIGINS.includes(name) ? {
            declared: (declared, x) => declared.includes(':') ? declared : mavenGroup(x.origin) + ':' + declared,
        } : {}),
        ...(null == own(INSTALL) ? {} : { install: own(INSTALL) }),
        ...(null == vendor ? {} : { vendor: (pkg) => vendor(pkg) }),
        registries: REGISTRY_LABEL,
        ...('go' === name ? { tagged: true, home: 'the Go module' } : {}),
        ...(NAMED_CONSUMERS.includes(name) ? { named: true } : {}),
        ...(GO_CONSUMERS.includes(name) ? { requiresTag: 'go.mod' } : {}),
        ...('ts' === name ? { main: true } : {}),
    };
}
// The JVM package of java, kotlin and scala, and the Python package py and
// py-data import. py's is jostraca's Name for the project, lower-cased, as the
// Root names it; aontu's nom splits words differently.
function legacyProjectPackages(model) {
    const word = (s) => String(s ?? '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase();
    const project = {};
    (0, jostraca_1.names)(project, String(model.name ?? ''));
    return {
        jvm: word(String(model.origin || 'voxgig-sdk').replace(/-sdk$/, '')) + '.' + word(model.name) + 'sdk',
        py: String(project.Name ?? '').toLowerCase() + '_sdk',
    };
}
//# sourceMappingURL=package.js.map