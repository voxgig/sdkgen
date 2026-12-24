"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeErrors = void 0;
exports.errorsDirectLead = errorsDirectLead;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const opShape_1 = require("../helpers/opShape");
const opExample_1 = require("../helpers/opExample");
const naming_1 = require("../helpers/naming");
const exampleCall_1 = require("../helpers/exampleCall");
const optional_1 = require("../helpers/optional");
const targetLanguage_1 = require("../helpers/targetLanguage");
const ReadmeAgentSetup_1 = require("./ReadmeAgentSetup");
const facts_1 = require("../helpers/facts");
const applicability_1 = require("../helpers/applicability");
// The direct() paragraph every row shares, with its own name for the call and for not failing.
function errorsDirectLead(call, fails, returns) {
    return `\`${call}\` does **not** ${fails} — it
returns ${returns}. Branch on \`ok\`; on failure \`status\` holds the HTTP
status (for error responses) and \`err\` holds a transport error:

`;
}
// A target that supplies none writes neutral prose and no code.
const NEUTRAL = {
    direct: `The low-level \`direct\` method does not fail on an error response — it
returns the result envelope. Branch on \`ok\`; on failure \`status\` holds the
HTTP status (for error responses) and \`err\` holds the error.

`,
};
// The features that place the credential after the auth step, so it leaves no mark.
const PLACERS = ['secrets', 'station'];
function noneActive(names) {
    const quoted = names.map((name) => '`' + name + '`');
    return 1 === quoted.length ? 'the ' + quoted[0] + ' feature is not active' :
        2 === quoted.length ? 'neither the ' + quoted[0] + ' nor the ' + quoted[1] + ' feature is active' :
            'none of the ' + quoted.slice(0, -1).join(', ') + ' and ' + quoted[quoted.length - 1] +
                ' features is active';
}
// The endings of a request whose set needs a feature the client has off, where
// the target builds such a client and the feature is the SDK's.
function featureEndings(kit, carried, lang) {
    const need = new Set((0, facts_1.fact)(kit, 'sets').flatMap((s) => s.feature ?? []));
    const needed = (name) => true === lang.feature && carried(name) && need.has(name);
    const placers = PLACERS.filter(carried);
    return (needed('hmac') ? `
Where ${noneActive(['hmac', ...placers])}, a request of a set that signs goes
unsigned, and the message ends
\`request: 401: Unauthorized: the hmac feature is not active\`.` : '') +
        (needed('secrets') ? `
Where ${noneActive(placers)} and the client holds no token, a
request of a set that buys its token goes without one, and the message ends
by naming the option and the feature.` : '');
}
// The paragraph on a 401 or 403 to a request sent without a credential. None
// for a scheme that takes none from the caller.
function unauthenticated(kit, carried, lang) {
    const placers = PLACERS.filter(carried);
    const auth = (0, facts_1.fact)(kit, 'auth');
    const needs = auth.needs;
    if (0 === needs.length) {
        return '';
    }
    const schemes = (0, facts_1.fact)(kit, 'schemes');
    const named = needs.map((need) => '`' + need + '`').join(' and ');
    const all = 'the ' + needs.join(' and ') + (1 < needs.length ? ' options are' : ' option is') + ' not set';
    const signs = schemes.some((s) => 'hmac' === s.kind);
    const signed = schemes.some((s) => s.primary && 'hmac' === s.kind);
    const required = 0 < auth.credential.length;
    const endings = required ? '' : featureEndings(kit, carried, lang);
    const features = placers.map((name) => '`' + name + '`').join(' or ');
    // Station places nothing under a primary scheme that signs: the hmac feature does.
    const unplaced = signed && placers.includes('station');
    const placed = 0 === placers.length ? '' : unplaced ? `
Nor does a client whose ${features} feature is active.` : 1 === placers.length ? `
Nor does a client whose ${features} feature is active, since the feature
places its credential after the step that decides the ending.` : `
Nor does a client whose ${features} feature is active,
since either feature places its credential after the step that decides
the ending.`;
    // The one ending a client of the primary scheme can get: construction refuses
    // one without a required credential, outside test mode and the features that
    // place it, and the auth step leaves no mark on a signed request.
    if (required || signed) {
        return `An operation answered \`401\` or \`403\` fails with the code
\`request_status\` and that status. ${required ? `A client made with its
${needs.map((need) => '`' + need + '`').join(' or ')} option unset is refused${0 < placers.length
            ? ' unless its ' + features + ' feature\nis active' : ''}, so outside test mode the one ending the message can gain
is for a client with auth switched off:` : `Where the client has auth
switched off, the message ends by saying so:`}
\`request: 401: Unauthorized: auth is switched off for this client\`.
The ending states a fact about the client's options, not about what
reached the server, so a credential added another way, such as another
header, a cookie, a hook or the caller's own transport, does not change
it. A request gets no ending where ${signed ? `the caller set the
\`${auth.name}\` header in the \`headers\` option` : `it carries a header the caller set in
the \`headers\` option under the scheme's own header name`}.${signs ? `
A signed request gets no ending.` : ''}${placed}${endings}

`;
    }
    return `An operation answered \`401\` or \`403\` fails with the code
\`request_status\` and that status. Where the client put no credential on
the request${1 < needs.length
        ? `, the message ends by naming whichever of its ${named} options
are not set. With ${2 === needs.length ? 'neither' : 'none of them'} set, it reads:`
        : ` and its ${named} option is not set, the message ends by saying
so:`}
\`request: 401: Unauthorized: ${all}\`.
With auth switched off, it ends \`auth is switched off for this client\`
instead. The ending states a fact about the client's options, not about
what reached the server, so a credential added another way, such as
another header, a cookie, a hook or the caller's own transport, does not
change it. A request gets neither ending where the client put a credential
on it, from its options or from a header the call passed, or where it
carries a header the caller set in the \`headers\` option under the
scheme's own header name.${signs ? `
A signed request gets neither ending.` : ''}${placed}${endings}

`;
}
const ReadmeErrors = (0, component_1.cmp)(function ReadmeErrors(props) {
    const { target, ctx$ } = props;
    const { model } = ctx$;
    const language = (0, targetLanguage_1.targetLanguage)(ctx$, target);
    const lang = (0, targetLanguage_1.targetWording)(ctx$, target).errors ?? NEUTRAL;
    // An entity with a real op, a read op where it has one. Where no entity
    // has an op, only the direct() handling is written.
    const entity = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.entity`, { only_active: false, required: false });
    const { entity: ex, primaryOp } = (0, opShape_1.pickExampleEntity)(entity || {});
    (0, jostraca_1.Content)(`
## Error handling

`);
    // A target's own section, which a target from a package supplies.
    const own = (0, optional_1.optionalComponent)(ctx$, target, 'ReadmeErrors');
    if (own) {
        own['ReadmeErrors']({
            target, entity: ex && primaryOp ? ex : null, op: primaryOp,
            idF: ex && primaryOp ? (0, opShape_1.entityIdField)(ex) : null, route: (0, opShape_1.directRoute)(model),
        });
        return;
    }
    if (ex && primaryOp && lang.entity) {
        const eName = (0, exampleCall_1.entityName)(ex);
        const eLower = (0, naming_1.exampleVarName)(eName.toLowerCase(), language);
        const idF = (0, opShape_1.entityIdField)(ex);
        const call = (0, opExample_1.primaryOpCall)(language, eName, eLower, primaryOp, idF, ex);
        (0, jostraca_1.Content)(lang.entity({ model, ent: ex, op: primaryOp, idF, call }));
        const features = Object.values((0, applicability_1.targetFeatures)(model, target));
        const carried = (name) => features.some((f) => name === f?.name && false !== f.active);
        (0, jostraca_1.Content)(unauthenticated(model.main[types_1.KIT], carried, lang));
    }
    if (!(0, ReadmeAgentSetup_1.hasDirect)(model, target.name)) {
        (0, jostraca_1.Content)(`This SDK has no low-level \`direct\` method, so every failure comes from
an entity operation.

`);
        return;
    }
    (0, jostraca_1.Content)('function' === typeof lang.direct ? lang.direct((0, opShape_1.directRoute)(model), model) : lang.direct);
});
exports.ReadmeErrors = ReadmeErrors;
//# sourceMappingURL=ReadmeErrors.js.map