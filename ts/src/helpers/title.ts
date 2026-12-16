import { legacyTitle } from './targetLanguage'


function given(value: any): boolean {
  return null != value && '' !== value
}


// The title fact: the declared title, else the label an origin had before
// its definition declared one, else the key. Code, not a rule: aontu has no
// fallback for a member's absent field (aontu-lang/aontu#849).
function titleFacts(target: any): void {
  for (const [name, t] of Object.entries(target || {})) {
    const decl: any = t
    if (null != decl?.fact && 'object' === typeof decl.fact) {
      decl.fact.title = given(decl.title) ? String(decl.title) :
        (legacyTitle(decl.fact.origin) ?? name)
    }
  }
}


export {
  titleFacts,
}
