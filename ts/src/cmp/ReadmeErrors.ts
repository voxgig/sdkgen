
import { Content } from 'jostraca'
import { cmp } from '../helpers/component'

import {
  KIT,
  getModelPath
} from '../types'

import { directRoute, entityIdField, pickExampleEntity } from '../helpers/opShape'
import { primaryOpCall } from '../helpers/opExample'
import { exampleVarName } from '../helpers/naming'
import { entityName } from '../helpers/exampleCall'
import { optionalComponent } from '../helpers/optional'
import { targetLanguage, targetWording } from '../helpers/targetLanguage'
import type { ErrorsWording } from '../helpers/wording'
import { hasDirect } from './ReadmeAgentSetup'
import { fact } from '../helpers/facts'
import { targetFeatures } from '../helpers/applicability'


// The direct() paragraph every row shares, with its own name for the call and for not failing.
function errorsDirectLead(call: string, fails: string, returns: string): string {
  return `\`${call}\` does **not** ${fails} — it
returns ${returns}. Branch on \`ok\`; on failure \`status\` holds the HTTP
status (for error responses) and \`err\` holds a transport error:

`
}


// A target that supplies none writes neutral prose and no code.
const NEUTRAL: ErrorsWording = {
  direct: `The low-level \`direct\` method does not fail on an error response — it
returns the result envelope. Branch on \`ok\`; on failure \`status\` holds the
HTTP status (for error responses) and \`err\` holds the error.

`,
}

// The features that place the credential after the auth step, so it leaves no mark.
const PLACERS = ['secrets', 'station']


// The paragraph on a 401 or 403 to a request sent without a credential. None
// for a scheme that takes none from the caller.
function unauthenticated(kit: any, placers: string[]): string {
  const auth = fact(kit, 'auth')
  const needs: string[] = auth.needs
  if (0 === needs.length) {
    return ''
  }
  const schemes: any[] = fact(kit, 'schemes')
  const named = needs.map((need) => '`' + need + '`').join(' and ')
  const all = 'the ' + needs.join(' and ') + (1 < needs.length ? ' options are' : ' option is') + ' not set'
  const signs = schemes.some((s) => 'hmac' === s.kind)
  const signed = schemes.some((s) => s.primary && 'hmac' === s.kind)
  const required = 0 < (auth.credential as string[]).length
  const features = placers.map((name) => '`' + name + '`').join(' or ')
  // Station places nothing under a primary scheme that signs: the hmac feature does.
  const unplaced = signed && placers.includes('station')
  const placed = 0 === placers.length ? '' : unplaced ? `
Nor does a client whose ${features} feature is active.` : 1 === placers.length ? `
Nor does a client whose ${features} feature is active, since the feature
places its credential after the step that decides the ending.` : `
Nor does a client whose ${features} feature is active,
since either feature places its credential after the step that decides
the ending.`

  // The one ending a client of the primary scheme can get: construction refuses
  // one without a required credential, outside test mode and the features that
  // place it, and the auth step leaves no mark under a scheme that signs.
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
A request under a scheme that signs gets no ending.` : ''}${placed}

`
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
A request under a scheme that signs gets neither ending.` : ''}${placed}

`
}


const ReadmeErrors = cmp(function ReadmeErrors(props: any) {
  const { target, ctx$ } = props
  const { model } = ctx$

  const language = targetLanguage(ctx$, target)
  const lang = targetWording(ctx$, target).errors ?? NEUTRAL

  // An entity with a real op, a read op where it has one. Where no entity
  // has an op, only the direct() handling is written.
  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  const { entity: ex, primaryOp } = pickExampleEntity(entity || {})

  Content(`
## Error handling

`)

  // A target's own section, which a target from a package supplies.
  const own = optionalComponent(ctx$, target, 'ReadmeErrors')
  if (own) {
    own['ReadmeErrors']({
      target, entity: ex && primaryOp ? ex : null, op: primaryOp,
      idF: ex && primaryOp ? entityIdField(ex) : null, route: directRoute(model),
    })
    return
  }

  if (ex && primaryOp && lang.entity) {
    const eName = entityName(ex)
    const eLower = exampleVarName(eName.toLowerCase(), language)
    const idF = entityIdField(ex)
    const call = primaryOpCall(language, eName, eLower, primaryOp, idF, ex)
    Content(lang.entity({ model, ent: ex, op: primaryOp, idF, call }))
    const features = Object.values(targetFeatures(model, target))
      .filter((f: any) => false !== f?.active).map((f: any) => f.name)
    Content(unauthenticated(model.main[KIT], PLACERS.filter((name) => features.includes(name))))
  }

  if (!hasDirect(model, target.name)) {
    Content(`This SDK has no low-level \`direct\` method, so every failure comes from
an entity operation.

`)
    return
  }

  Content('function' === typeof lang.direct ? lang.direct(directRoute(model), model) : lang.direct)
})


export {
  ReadmeErrors
}

export {
  errorsDirectLead,
}
