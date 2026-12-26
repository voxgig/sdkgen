import { KIT, getModelPath } from '../types'
import { fact } from './facts'
import { languageFor } from './targetLanguage'


// A surface the generator branches on or the target words itself; '' for any
// other, which a document names by the target's title alone.
function surfaceOf(target: any): string {
  return '' === fact(target, 'term').word ? '' : fact(target, 'surface')
}


function surfaceName(target: any): string {
  return titledSurface(String(fact(target, 'title')), fact(target, 'term').noun)
}


// The title and the noun for what the target is, with the noun's words the
// title already ends with said once: "<title> CLI", not "<title> CLI CLI".
function titledSurface(titleText: string, nounText: string): string {
  const title = titleText.split(' ')
  const noun = ('' === nounText ? 'package' : nounText).split(' ')
  for (let k = Math.min(title.length, noun.length); 0 < k; k--) {
    if (title.slice(-k).join(' ').toLowerCase() === noun.slice(0, k).join(' ').toLowerCase()) {
      return [...title, ...noun.slice(k)].join(' ')
    }
  }
  return [...title, ...noun].join(' ')
}


// A target the `external` fact lists, as this repository's documents name it:
// linked to its own repository when the model names one.
function externalName(target: { title: string, term: { noun: string }, url: string }): string {
  const name = titledSurface(target.title, target.term.noun)
  return '' === target.url ? name : `[${name}](${target.url})`
}


// The languages in the project's order, by origin, or by their own ranks
// where it gives none; then the rest, then the CLI and MCP server.
function documentOrder(model: any, targets: any[]): any[] {
  const order: string[] = (getModelPath(model, `main.${KIT}.config.docs_order`,
    { only_active: false, required: false }) as any) || []

  const place = (t: any): [number, number] => {
    const at = 0 < order.length ? order.indexOf(fact(t, 'origin')) :
      (languageFor(model, t.name).rank ?? -1)
    if (-1 !== at) return [0, at]
    const surface = surfaceOf(t)
    return ['cli' === surface ? 2 : 'mcp' === surface ? 3 : 1, 0]
  }

  return targets.slice().sort((a: any, b: any) => {
    const x = place(a)
    const y = place(b)
    return x[0] - y[0] || x[1] - y[1]
  })
}


export {
  documentOrder,
  externalName,
  surfaceName,
  surfaceOf,
}
