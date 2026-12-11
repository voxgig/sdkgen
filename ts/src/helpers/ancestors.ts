
// An entry of `relations.ancestors` that is not a list reads as a chain of one.
function ancestorChains(entity: any): any[][] {
  const ancestors = entity?.relations?.ancestors
  return Array.isArray(ancestors) ?
    ancestors.map((chain: any) => Array.isArray(chain) ? chain : [chain]) : []
}


type AncestorLink = { kind: string, via?: string, entity: string }


// A string is a link by path parameter, the only kind an older model holds.
function ancestorLink(link: any): AncestorLink | undefined {
  if ('string' === typeof link) {
    return { kind: 'param', entity: link }
  }
  if (null == link || 'string' !== typeof link.kind || 'string' !== typeof link.entity) {
    return undefined
  }
  return null == link.via ?
    { kind: link.kind, entity: link.entity } :
    { kind: link.kind, via: String(link.via), entity: link.entity }
}


function ancestorLinks(entity: any): AncestorLink[][] {
  return ancestorChains(entity)
    .map((chain: any[]) => chain.map(ancestorLink)
      .filter((link: AncestorLink | undefined): link is AncestorLink => null != link))
    .filter((chain: AncestorLink[]) => 0 < chain.length)
}


function paramAncestors(entity: any): string[][] {
  return ancestorLinks(entity)
    .map((chain: AncestorLink[]) => chain.filter((link) => 'param' === link.kind)
      .map((link) => link.entity))
    .filter((chain: string[]) => 0 < chain.length)
}


function hasParamAncestors(entity: any): boolean {
  return 0 < paramAncestors(entity).length
}


// Every link's entity reference, whatever the link's kind.
function mapAncestorEntities(entity: any, rename: (ref: string) => string): void {
  const ancestors = entity?.relations?.ancestors
  if (!Array.isArray(ancestors)) {
    return
  }

  const renamed = (link: any) => {
    if ('string' === typeof link) {
      return rename(link)
    }
    if (null == link || 'object' !== typeof link || 'string' !== typeof link.entity) {
      return link
    }
    const to = rename(link.entity)
    return to === link.entity ? link : { ...link, entity: to }
  }

  entity.relations.ancestors = ancestors.map((chain: any) =>
    Array.isArray(chain) ? chain.map(renamed) : renamed(chain))
}


export type { AncestorLink }

export {
  ancestorLinks,
  paramAncestors,
  hasParamAncestors,
  mapAncestorEntities,
}
