
// An entry of `relations.ancestors` that is not a list reads as a chain of one.
function ancestorChains(entity: any): any[][] {
  const ancestors = entity?.relations?.ancestors
  return Array.isArray(ancestors) ?
    ancestors.map((chain: any) => Array.isArray(chain) ? chain : [chain]) : []
}


// A string is a link by path parameter, the only kind an older model holds.
function paramLinkEntity(link: any): string | undefined {
  if ('string' === typeof link) {
    return link
  }
  return 'param' === link?.kind && 'string' === typeof link.entity ? link.entity : undefined
}


function paramAncestors(entity: any): string[][] {
  return ancestorChains(entity)
    .map((chain: any[]) => chain.map(paramLinkEntity)
      .filter((ref: string | undefined): ref is string => null != ref))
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


export {
  paramAncestors,
  hasParamAncestors,
  mapAncestorEntities,
}
