import { resolvesBundled } from '../action/resolve'
import { legacyTerm } from './targetLanguage'


// The surfaces the generator words itself; a target words another with `term`.
const SURFACE_TERM = new Map<string, { since: string, word: string, noun: string }>([
  ['sdk', { since: '4.47.0', word: 'SDK', noun: 'SDK' }],
  ['cli', { since: '4.47.0', word: 'CLI', noun: 'CLI' }],
  ['mcp', { since: '4.47.0', word: 'MCP', noun: 'MCP server' }],
])

const TERM_SINCE = '4.80.0'


function given(value: any): value is string {
  return 'string' === typeof value && '' !== value
}


function ownTerm(decl: any): { word: string, noun: string } | null {
  return given(decl?.term?.word) && given(decl?.term?.noun) ?
    { word: decl.term.word, noun: decl.term.noun } : null
}


// The generator's words, else the target's own, else those an older copy of a
// bundled consumer had; with none, a document names the target by its title.
function termFacts(target: any): void {
  for (const [name, decl] of Object.entries<any>(target || {})) {
    if (null == decl?.fact || 'object' !== typeof decl.fact) {
      continue
    }
    const known = SURFACE_TERM.get(decl.fact.surface)
    const before = resolvesBundled(decl, name) ?
      legacyTerm(decl.fact.origin, decl.fact.surface) : undefined
    decl.fact.term = null != known ? { word: known.word, noun: known.noun } :
      ownTerm(decl) ?? before ?? { word: '', noun: '' }
  }
}


export {
  SURFACE_TERM,
  TERM_SINCE,
  ownTerm,
  termFacts,
}
