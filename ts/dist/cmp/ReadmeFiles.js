"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeFeatureFiles = exports.ReadmeEntityFiles = exports.ReadmeRefSession = exports.ReadmeRefFiles = void 0;
exports.byLink = byLink;
exports.fileMethods = fileMethods;
exports.slotsInSession = slotsInSession;
exports.toFile = toFile;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const codec_1 = require("../helpers/codec");
const doctext_1 = require("../helpers/doctext");
const opShape_1 = require("../helpers/opShape");
const opExample_1 = require("../helpers/opExample");
const FeatureDocs_1 = require("./FeatureDocs");
const optionkey_1 = require("../helpers/optionkey");
const CORE_METHODS = ['bytes', 'put'];
const PLUGIN_METHODS = {
    stream: ['stream', 'open', 'pipe'],
    fs: ['save', 'saveInto'],
    resume: ['token'],
    indirect: ['link'],
};
// The ways in which a handle moves a slot's bytes by a link.
const LINK_WAYS = ['read', 'write'];
// The handle methods a target's SDK carries: the two of core, then what the
// binary feature and the plugins the project turned on add. `links` holds the
// ways in which its handles move bytes by a link, where they do, and `sessions`
// the dialects in which a link can open an upload session for them. `parts` holds
// the entities, where one of them can send a file in parts.
function fileMethods(model, target) {
    const feature = (0, FeatureDocs_1.featureDocs)(model, target).some((f) => 'binary' === f.name);
    const active = !feature ? {} : (0, types_1.getModelPath)(model, `main.${types_1.KIT}.feature.binary.plugin`, { required: false }) || {};
    const plugins = Object.keys(active).filter((name) => (0, opShape_1.shipsPlugin)(active[name], target)).sort();
    const methods = [...CORE_METHODS];
    if (feature) {
        methods.push('info');
        for (const plugin of plugins) {
            methods.push(...(PLUGIN_METHODS[plugin] || []));
        }
    }
    return {
        feature, plugins, methods, ...(!plugins.includes('indirect') ? {} : {
            links: LINK_WAYS,
            sessions: [...opShape_1.SESSION_DIALECT].filter(([, { plugin }]) => plugins.includes(plugin)).map(([dialect]) => dialect),
        }),
        ...(!plugins.includes(opShape_1.PARTS_PLUGIN) ? {} : { parts: (0, opShape_1.entityCollection)(model) }),
    };
}
// Whether a slot's bytes move one way by a link: all of them, or, beside a
// direct write with a bound, those above it.
function byLink(slot, way) {
    return null != slot.link?.[way] && (null == slot[way] || ('write' === way && null != slot.max));
}
function callCell(call) {
    return (0, doctext_1.codeCell)(call.op) + (null == call.action || '' === call.action ? '' :
        ' (action ' + (0, doctext_1.codeCell)(call.action) + ')');
}
// Whether the link that moves a slot's bytes takes or gives the file itself: one that
// opens an upload session comes after it.
function toFile(entity, slot, way) {
    return byLink(slot, way) && null == (0, opShape_1.linkFact)(entity, slot, way)?.session;
}
function movesBy(entity, slot, way) {
    const how = [...(toFile(entity, slot, way) ? ['by a link'] : []),
        ...(0 < slotsInSession([slot]).length && 'write' === way ? ['in an upload session'] : [])];
    const link = byLink(slot, way) ? callCell(slot.link[way]) + ', ' + how.join(' or ') : '';
    return null == slot[way] ? link :
        '`' + slot[way] + '`' + ('' === link ? '' : '; above the size bound, ' + link);
}
// The slots a handle moves one way, by an operation that takes the bytes or by a link.
function slotsMoved(slots, way) {
    return slots.filter((slot) => null != slot[way] || byLink(slot, way));
}
// Names already in code spans, listed as prose.
function codeListOf(names) {
    return joinedBy('and', names);
}
function orListOf(names) {
    return joinedBy('or', names);
}
function joinedBy(word, names) {
    return names.length < 2 ? names.join('') :
        names.slice(0, -1).join(', ') + ' ' + word + ' ' + names[names.length - 1];
}
function slotName(name) {
    return '' === name ? '(unnamed)' : '`' + name + '`';
}
function slotMediaCell(media) {
    if (null != media.read && null != media.write && media.read !== media.write) {
        return '`' + media.read + '` (read), `' + media.write + '` (write)';
    }
    const one = media.read ?? media.write;
    return null == one ? '' : '`' + one + '`';
}
// What the handle does while the binary feature is inactive, or, in an SDK
// without it, all it does.
function coreSentence(lang, feature, token, linked, buffer) {
    const m = lang.methods;
    const quiet = [m.info.name, ...(token && null != m.token ? [m.token.name] : [])];
    return feature ?
        'While the `binary` feature is inactive, ' + m.bytes.name + ' reads the whole content ' +
            'and refuses a range, ' + m.put.name + ' sends its source without conditions, ' +
            codeListOf(quiet) + (1 === quiet.length ? ' answers' : ' answer') + ' nothing, and every ' +
            'other method fails with `binary_feature_inactive`' +
            (linked ? ', as ' + m.bytes.name + ' and ' + m.put.name + ' do for a slot moved by a link' : '') + '.' :
        m.bytes.name + ' reads the whole content into memory' + (null == buffer ? '' :
            ', within the client\'s `' + buffer + '` option') + ', and ' + m.put.name +
            ' sends content held in memory.';
}
const HANDLE_ARGS = `The entity's match
gives the endpoint's arguments: path parameters, which the record can give
too, and any in the query, a header or a cookie.`;
const PARTS_ARGS = `Each
takes its arguments from the entity's record, from what the entity was created
or loaded with, and from its match.`;
// Follows an example that gives If-Match `*`.
function tagNote(items) {
    const tag = items.find(opExample_1.isIfMatch);
    return null == tag ? '' : `With \`*\` for \`${tag.name}\`, the request succeeds only where a file is there
already; with that file's ETag, only while the file is unchanged.

`;
}
// The same for the slot an example takes, the first that is read or written.
function slotNote(entity, slots, way) {
    const slot = slotsMoved(slots, way)[0];
    return null == slot ? '' : tagNote((0, opExample_1.slotMatchItems)(entity, slot, way));
}
// Whether a slot's link can be asked for again. One that a create, an update or a list
// answered with is only in that record.
function askable(link) {
    return '' !== link.action || 'load' === link.op;
}
function slotNames(slots) {
    return codeListOf(slots.map((slot) => slotName(slot.name)));
}
function slotsAre(slots) {
    return (1 === slots.length ? 'The slot ' : 'The slots ') + slotNames(slots) +
        (1 === slots.length ? ' is' : ' are');
}
// Of the slots that a link writes, those with a direct write as well.
function overBound(written) {
    const over = written.filter((slot) => null != slot.write);
    return 0 === over.length ? '' :
        over.length === written.length ? ' where the file is above the size bound' :
            ` (${slotNames(over)} where the file is above the size bound)`;
}
// The links that no call of a handle takes by itself, since the slot moves directly.
function besideNote(entity, slots, lang) {
    const beside = (way) => slots.filter((slot) => null != slot.link?.[way] && !byLink(slot, way));
    const links = LINK_WAYS.filter((way) => 0 < beside(way).length)
        .map((way) => `a link to ${way} ${slotNames(beside(way))}`);
    if (0 === links.length || null == lang.methods.link) {
        return '';
    }
    const ends = endCalls(entity, beside('write'))
        .map(({ slot, call }) => `Once ${slotName(slot.name)} is uploaded by its link, call ${callCell(call)} with what
the \`complete\` of the link holds, which ends the upload.
`);
    return `Operations also answer with ${codeListOf(links)}. The handle moves
those bytes directly, and ${lang.methods.link.name} resolves to the link, for a program that hands the
transfer to a browser or to another process.
${ends.join('')}`;
}
// What a handle does where an operation answers with a link to the bytes.
function linkNote(entity, slots, lang, sessions = []) {
    const read = slots.filter((slot) => byLink(slot, 'read'));
    const written = slots.filter((slot) => byLink(slot, 'write'));
    const ways = [...read.map((slot) => ({ slot, way: 'read' })),
        ...written.map((slot) => ({ slot, way: 'write' }))];
    const beside = besideNote(entity, slots, lang);
    if (0 === ways.length && '' === beside) {
        return '';
    }
    const whole = written.filter((slot) => toFile(entity, slot, 'write'));
    const opened = slotsInSession(slots);
    const ended = endNote(entity, opened.filter((slot) => !whole.includes(slot)));
    const asked = ways.filter(({ slot, way }) => askable(slot.link[way]));
    const held = ways.filter((it) => !asked.includes(it));
    const renewed = asked.filter(({ slot, way }) => toFile(entity, slot, way));
    const spoken = null == lang.upload ? [] : sessions
        .map((dialect) => (0, doctext_1.codeCell)(dialect) + ' (' + opShape_1.SESSION_DIALECT.get(dialect).name + ')');
    return `${0 === read.length ? '' : `${slotsAre(read)} read by a link: an operation answers with the URL of
the file, often at another host, and the handle downloads the file from there
in the same call.

`}${0 === whole.length ? '' : `${slotsAre(whole)} written by a link${overBound(whole)}: an operation
answers with a URL that takes the file, and the handle uploads the file there in the
same call, with the method, the headers and the form fields that the link states.
${endNote(entity, whole)}
`}${sessionNote(entity, opened, lang)}${'' === ended ? '' : ended + '\n'}${0 === ways.length ? '' :
        `A host that is not one of the API's gets neither the client's headers nor its
credential, and nothing it answers becomes a record.
`}${0 === asked.length ? '' : `${0 === renewed.length ? '' : `The handle asks for another link${renewed.length === asked.length ? '' : ' to a file'} where one is refused, or where one from an earlier
answer is about to expire. `}The entity's match gives the operation its path, query and
header arguments; what else the operation takes goes in the call's \`args\` option, by
name.
`}${0 === held.length ? '' : `The link of ${codeListOf([...new Set(held.map(({ slot }) => slotName(slot.name)))])} is only in the record that its operation answered with,
so the handle asks for no other.
`}${beside}${null == lang.far ? '' : `For a file at a URL that you hold, ${lang.far} has these methods
too, except ${lang.methods.link.name}.${null == lang.farOptions ? '' : ' ' + lang.farOptions}${0 === spoken.length ? '' : ` Where the URL is an upload session's, ${lang.upload.far}
names the protocol: ${orListOf(spoken)}.`}
`}
`;
}
// The slots that a handle writes in an upload session at a link.
function slotsInSession(slots) {
    return slots.filter((slot) => byLink(slot, 'write') && null != slot.link.write.session);
}
// The operation that ends the upload of each slot by its link, where the model names one.
function endCalls(entity, written) {
    return written.map((slot) => ({ slot, call: (0, opShape_1.linkFact)(entity, slot, 'write')?.complete }))
        .filter(({ call }) => null != call?.op);
}
// The operation that the handle calls once a slot's file is uploaded.
function endNote(entity, written) {
    return endCalls(entity, written)
        .map(({ slot, call }) => `After it uploads ${slotName(slot.name)}, the handle calls ${callCell(call)},
which ends the upload. A program that uploads the file itself makes that call, with
what the \`complete\` of the link holds.
`).join('');
}
// Whose protocol each session is in, and how an upload that failed goes on.
function sessionNote(entity, opened, lang) {
    if (0 === opened.length || null == lang.upload) {
        return '';
    }
    const put = lang.methods.put.name;
    const { resume, abort } = lang.upload;
    const either = opened.filter((slot) => toFile(entity, slot, 'write'));
    const spoken = {};
    for (const slot of opened) {
        const name = orListOf(slot.link.write.session.map((dialect) => opShape_1.SESSION_DIALECT.get(dialect).name));
        spoken[name] = [...(spoken[name] ?? []), slot];
    }
    return `${slotsAre(opened)} written in an upload session${overBound(opened)}: an operation
answers with the URL of the session, and the handle sends the file there in appends, in
the same call.
${Object.entries(spoken).map(([name, by]) => `The session${by.length === opened.length ? '' : ' of ' + slotNames(by)} is in the protocol of ${name}.
`).join('')}${0 === either.length ? '' : `For ${slotNames(either)}, a URL in the answer that takes the whole file comes first.
`}After a failed append the handle asks the session how much it holds and goes on from
there, as often as the feature's \`session.attempts\` option allows.

Where the upload fails for good, ${lang.methods.token.name} answers what takes it up again: ${put} with
it as the ${resume} option, from this client or another, sends the rest of the same
file to the same session. ${abort} ends the session instead. The
token holds the URL of the session, which is a secret.
Without that option ${put} writes only to a session that holds nothing yet: one with
bytes in it is refused with \`binary_session_conflict\`.

`;
}
// The sections of an entity's REFERENCE entry on its files: its slots, or
// the upload session it is. Called from inside a target's own reference.
const ReadmeRefFiles = (0, component_1.cmp)(function ReadmeRefFiles(props) {
    ReadmeRefCarried(props);
    ReadmeRefSlots(props);
    ReadmeRefSession(props);
});
exports.ReadmeRefFiles = ReadmeRefFiles;
// The arguments of an entity's operations that go out as a header or a cookie.
const ReadmeRefCarried = (0, component_1.cmp)(function ReadmeRefCarried(props) {
    const carried = (0, opShape_1.carriedUses)(props.entity);
    if (0 === carried.length) {
        return;
    }
    const { links, sessions } = fileMethods(props.ctx$.model, props.target);
    (0, jostraca_1.Content)(`### Headers and cookies

Pass each of these beside the operation's other arguments, under the name in
the first column. The request sends it as the header or cookie named.${0 === (0, opShape_1.carriedItems)((0, opShape_1.handlePoints)(props.entity, { links, sessions })).length ? '' : `
A slot's handle, or an upload session, takes it from the entity's match.`}

| Argument | Sent as | Operations | Required |
| --- | --- | --- | --- |
`);
    for (const it of carried) {
        const uses = it.uses.map((use) => (0, doctext_1.codeCell)(use.op) +
            (null == use.action ? '' : ' (action ' + (0, doctext_1.codeCell)(use.action) + ')')).join(', ');
        const required = !it.optional ? 'Yes' :
            null == it.requiredBy ? 'No' : 'On ' + it.requiredBy.map(doctext_1.codeCell).join(', ');
        (0, jostraca_1.Content)(`| ${(0, doctext_1.codeCell)(it.name)} | ${it.in} ${(0, doctext_1.codeCell)(it.wire)} | ${uses} | ${required} |
`);
    }
    (0, jostraca_1.Content)(`
`);
});
// An entity's slots, the handle's methods, and a read and a write.
const ReadmeRefSlots = (0, component_1.cmp)(function ReadmeRefSlots(props) {
    const { target, entity, ctx$ } = props;
    const lang = props.lang;
    const { feature, plugins, methods, links, sessions } = fileMethods(ctx$.model, target);
    const slots = (0, opShape_1.entitySlots)(entity, { links, sessions });
    if (0 === slots.length || !(0, codec_1.atTier)(target, 'encoded')) {
        return;
    }
    const rows = slots.map((slot) => ({ slot, media: (0, opShape_1.slotMedia)(entity, slot) }));
    const bounded = rows.some((r) => null != r.media.max);
    (0, jostraca_1.Content)(`### Files

This entity keeps file content in ${1 === slots.length ? 'a binary slot' : 'binary slots'} beside its record. A slot's
bytes never enter ${lang.data}: they move through the slot's handle,
\`${lang.handle(slots[0].name)}\`, and each call of the handle is one run
of the entity's own operation on the slot's endpoint, so every pipeline
hook and every active feature applies to it. ${HANDLE_ARGS}

| Slot | Read by | Written by | Media type |${bounded ? ' Size bound (bytes) |' : ''}
| --- | --- | --- | --- |${bounded ? ' --- |' : ''}
`);
    for (const r of rows) {
        (0, jostraca_1.Content)(`| ${slotName(r.slot.name)} | ${movesBy(entity, r.slot, 'read')} | ${movesBy(entity, r.slot, 'write')} | ${slotMediaCell(r.media)} |${bounded ? ' ' + (r.media.max ?? '') + ' |' : ''}
`);
    }
    const note = linkNote(entity, slots, lang, sessions);
    (0, jostraca_1.Content)(`
${note}#### Handle methods

| Method | Resolves to | Description |
| --- | --- | --- |
`);
    const opened = null == lang.upload ? [] : slotsInSession(slots);
    const kept = 0 === opened.length || methods.includes('token') ? methods : [...methods, 'token'];
    const shown = kept.filter((key) => null != lang.methods[key] && ('link' !== key || '' !== note));
    for (const key of shown) {
        methodRow(lang.methods[key]);
    }
    const linked = slots.some((slot) => LINK_WAYS.some((way) => null == slot[way] && byLink(slot, way)));
    const core = coreSentence(lang, feature, shown.includes('token'), linked, (0, optionkey_1.optionPath)(ctx$.model, 'limit.buffer'));
    (0, jostraca_1.Content)(`
${core}${feature && 0 < plugins.length ? ' This SDK carries the ' +
        (0, FeatureDocs_1.codeList)(plugins) + ' plugin' + (1 === plugins.length ? '' : 's') + ' of the feature.' : ''}${null == lang.control ? '' : '\n' + lang.control}
A slot the entity does not have fails with \`binary_slot_unknown\`, and a
read or a write the slot does not offer with \`binary_slot_direction\`.

`);
    const reads = 0 < slotsMoved(slots, 'read').length;
    if (null != lang.read && reads) {
        (0, jostraca_1.Content)(`Read a slot:

\`\`\`${lang.fence}
${lang.read}
\`\`\`

${slotNote(entity, slots, 'read')}`);
    }
    if (null != lang.write && 0 < slotsMoved(slots, 'write').length) {
        (0, jostraca_1.Content)(`Write a slot:

\`\`\`${lang.fence}
${lang.write}
\`\`\`

${slotNote(entity, slots, 'write')}`);
    }
    uploadExample(opened, lang, lang.write);
    if (shown.includes('save') && plugins.includes('resume') && shown.includes('token') &&
        null != lang.resumeOption && reads) {
        ReadmeRefResume({ lang });
    }
});
// Not where the section has shown the same example already.
function uploadExample(opened, lang, before) {
    if (0 < opened.length && null != lang.upload?.example && before !== lang.upload.example) {
        (0, jostraca_1.Content)(`Write a slot in an upload session:

\`\`\`${lang.fence}
${lang.upload.example}
\`\`\`

`);
    }
}
function methodRow(m) {
    (0, jostraca_1.Content)(`| ${(0, doctext_1.codeCell)(m.sig)} | ${(0, doctext_1.codeCell)(m.returns)} | ${m.desc} |
`);
}
// How a broken download is continued, where the resume plugin is active.
const ReadmeRefResume = (0, component_1.cmp)(function ReadmeRefResume(props) {
    const lang = props.lang;
    const m = lang.methods;
    const opt = lang.resumeOption;
    const save = m.save.name;
    const token = m.token.name;
    const taken = null == opt.call ? `Passed to ${save} as its ${opt.resume} option` : `Passed to ${opt.call}`;
    (0, jostraca_1.Content)(`With the \`resume\` plugin, a ${save} whose download breaks asks again for
the rest, from the offset written so far, up to the feature's \`attempts\`
option in all; a file that changed meanwhile restarts from zero, or fails
with \`binary_changed\` where the \`restart\` option is off.
With ${opt.keep}, a ${save} that fails for good leaves its partial
file and a resume token, which ${token} returns and ${opt.error} carries.
${taken}, from this client or another,
the token continues the download once the server answers the same
version and the partial holds the bytes the token binds.

`);
    if (null != lang.resume) {
        (0, jostraca_1.Content)(`Resume a download:

\`\`\`${lang.fence}
${lang.resume}
\`\`\`

`);
    }
});
// A session entity's upload that survives a broken connection, driven by its
// own methods.
const ReadmeRefSession = (0, component_1.cmp)(function ReadmeRefSession(props) {
    const { target, entity, ctx$ } = props;
    const lang = props.lang;
    const { plugins, parts: entities } = fileMethods(ctx$.model, target);
    const session = (0, opShape_1.entitySession)(entity, { parts: entities });
    const parts = null != session && (0, opShape_1.isParts)(session) ? session : undefined;
    const dialect = null == session ? undefined : opShape_1.SESSION_DIALECT.get(session.dialect);
    const needs = null != parts ? (0, opShape_1.partsPlugins)(parts) : null == dialect ? undefined : [dialect.plugin];
    if (null == lang.session || null == needs || !(0, codec_1.atTier)(target, 'encoded') ||
        !needs.every((plugin) => plugins.includes(plugin))) {
        return;
    }
    const m = lang.session;
    const words = null == parts ? {
        form: dialect.name, runs: 'the entity\'s own operations', of: 'request. ' + HANDLE_ARGS, one: 'append',
        note: `${m.send.name} finishes only when the server confirms the whole upload, and
after a failed append it reads the offset the server holds and carries on
from there; the feature's \`session.attempts\` option bounds a whole
${m.send.name}, counting both the failures in a row and each offset the server
moves back. `, end: '',
    } : {
        form: 'numbered parts', runs: 'the API\'s operations', of: 'call. ' + PARTS_ARGS, one: 'part',
        note: partsNote(parts, m), end: null == parts.abort ? '' : ` To give the upload up instead,
call ${callOf(parts.abort)}.`,
    };
    (0, jostraca_1.Content)(`### Upload session

This entity is an upload session: an upload that survives a broken
connection, in ${words.form}.
Beside its operations it has three methods, which drive the upload through ${words.runs}, so
every pipeline hook and every active feature applies to each ${words.of}

| Method | Resolves to | Description |
| --- | --- | --- |
`);
    for (const key of ['send', 'token', 'resume']) {
        methodRow(m[key]);
    }
    (0, jostraca_1.Content)(`
${words.note}A resumed session refuses, with \`binary_resume_invalid\`
before any ${words.one}, content whose size differs from the session's, or whose
bytes up to the token's offset, where they can be read again, differ from
those the token binds.${words.end}

`);
    if (null != lang.sessionExample && (null == parts || (0, opShape_1.opensUpload)(entity))) {
        (0, jostraca_1.Content)(`Send content, and resume the upload from its token:

\`\`\`${lang.fence}
${lang.sessionExample}
\`\`\`

${tagNote([...(0, opExample_1.fileCallItems)(entity, 'create'), ...(0, opExample_1.sessionMatchItems)(entity, { parts: entities })])}`);
    }
});
exports.ReadmeRefSession = ReadmeRefSession;
function callOf(call) {
    return callCell(call) + (null == call.accessor ? '' : ' of ' + (0, doctext_1.codeCell)(call.accessor));
}
// What an upload in parts calls, how large its parts are, and what goes again.
function partsNote({ part, complete, held, size }, m) {
    const { part: fixed, min, max, multiple, count } = size ?? {};
    const limited = [min, max, multiple, count].some((limit) => null != limit);
    return [
        `${m.send.name} cuts the content into parts and calls ${callOf(part)} for each` +
            ('link' === part.bytes.kind ? ', and uploads the part to the link that it answers with.' : '.'),
        null == complete ? 'The last part completes the upload.' :
            `Once every part is there, it calls ${callOf(complete)}, which completes the upload.`,
        'number' === typeof fixed ? `Each part but the last has ${fixed} bytes.` :
            'Each part but the last is as large as ' + (null != fixed ? `the record's ${(0, doctext_1.codeCell)(fixed)} says.` :
                'the feature\'s `session.chunk` option says' + (limited ? ', within the limits of the API.' : '.')),
        'A part that fails goes again, until as many attempts in a row have failed as the',
        'feature\'s `session.attempts` option allows.',
        ...(null == complete || null == held ? [] : [
            `Where the API refuses to complete the upload, each part that ${callOf(held)} does not name goes again, once.`
        ]),
        '',
        `Where the upload fails for good, pass what ${m.token.name} answers to ${m.resume.name}, in this client`,
        `or another: its ${m.send.name} with the same content sends the rest. `,
    ].join('\n');
}
// The README's look at one entity's files: what its slots are, and one call.
const ReadmeEntityFiles = (0, component_1.cmp)(function ReadmeEntityFiles(props) {
    const { target, entity, ctx$ } = props;
    const lang = props.lang;
    const { links, sessions } = fileMethods(ctx$.model, target);
    const slots = (0, opShape_1.entitySlots)(entity, { links, sessions });
    if (0 === slots.length || !(0, codec_1.atTier)(target, 'encoded')) {
        return;
    }
    const named = slots.filter((s) => '' !== s.name).map((s) => slotName(s.name));
    const unnamed = slots.some((s) => '' === s.name);
    const where = 0 === named.length ? 'its unnamed binary slot' :
        'its binary slot' + (1 === named.length && !unnamed ? ' ' + named[0] :
            's ' + (unnamed ? named.join(', ') + ' and its unnamed one' : codeListOf(named)));
    const reads = null != lang.read && 0 < slotsMoved(slots, 'read').length;
    const example = reads ? lang.read : lang.write;
    const linked = slots.some((slot) => null != slot.link);
    const does = !linked ? ['reads', 'writes'] : [['reads', 'read'], ['writes', 'write']]
        .filter(([, way]) => 0 < slotsMoved(slots, way).length).map(([verb]) => verb);
    (0, jostraca_1.Content)(`#### Files

\`${entity.Name}\` keeps file content beside its record, in ${where}.
The bytes never enter ${lang.data}; the slot's handle,
\`${lang.handle(slots[0].name)}\`, ${does.join(' and ')} them.
`);
    if (null != example) {
        (0, jostraca_1.Content)(`
${reads ? 'Read' : 'Write'} the slot:

\`\`\`${lang.fence}
${example}
\`\`\`
`);
    }
    const note = null == example ? '' : slotNote(entity, slots, reads ? 'read' : 'write');
    const opened = slotsInSession(slots);
    (0, jostraca_1.Content)(`
${note}${sessionNote(entity, opened, lang)}`);
    uploadExample(opened, lang, example);
    (0, jostraca_1.Content)(`[REFERENCE.md](REFERENCE.md) lists every method of the handle.

`);
});
exports.ReadmeEntityFiles = ReadmeEntityFiles;
// One line in the features section: which entities the binary feature serves.
const ReadmeFeatureFiles = (0, component_1.cmp)(function ReadmeFeatureFiles(props) {
    const { ctx$, target } = props;
    const entities = (0, types_1.getModelPath)(ctx$.model, `main.${types_1.KIT}.entity`, { required: false }) || {};
    const { links, sessions } = fileMethods(ctx$.model, target);
    const holders = Object.keys(entities).sort()
        .map((key) => entities[key])
        .filter((e) => null != e && false !== e.active && 0 < (0, opShape_1.entitySlots)(e, { links, sessions }).length)
        .map((e) => e.Name || (0, jostraca_1.camelify)(e.name));
    if (0 === holders.length) {
        return;
    }
    (0, jostraca_1.Content)(`In this SDK, ${(0, FeatureDocs_1.codeList)(holders)} ${1 === holders.length ? 'keeps' : 'keep'} file content in
binary slots, which this feature moves with ranges, conditional requests,
progress, cancellation and verified downloads.

`);
});
exports.ReadmeFeatureFiles = ReadmeFeatureFiles;
//# sourceMappingURL=ReadmeFiles.js.map