
import { entityRelationName } from './buildIdNames'


type DiagramBox = {
  name: string
  more: number
}

type DiagramLink = {
  from: string
  to: string
  kind: string
}

type DiagramArea = {
  name: string
  title: string
  count: number
}

type EntityDiagram = {
  form: 'none' | 'all' | 'parents' | 'areas'
  boxes: DiagramBox[]
  links: DiagramLink[]
  rows: string[][]
  areas: DiagramArea[]
  arearows: string[][]
  also: string[]
  drawn: number
  total: number
}

type Link = { kind: string, entity: string }

type Forest = {
  parent: Map<string, string>
  kids: Map<string, string[]>
  size: (name: string) => number
}


const AREA_REF = '$.main.kit.area.'

// A link's kind, strongest first; a kind not listed ranks last.
const KIND_ORDER = ['param', 'segment', 'query', 'body', 'field']

const LIMIT = {
  all: 16,
  boxes: 14,
  fan: 6,
  depth: 4,
  also: 12,
  areas: 8,
  row: 4,
}


function rank(kind: string): number {
  const at = KIND_ORDER.indexOf(kind)
  return at < 0 ? KIND_ORDER.length : at
}


function byName(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0
}


// A string is a link by path parameter, the only kind an older model holds.
function linkOf(entry: any): Link | undefined {
  if ('string' === typeof entry) {
    return { kind: 'param', entity: entityRelationName(entry) }
  }
  if (null != entry && 'string' === typeof entry.entity && 'string' === typeof entry.kind) {
    return { kind: entry.kind, entity: entityRelationName(entry.entity) }
  }
  return undefined
}


function chainsOf(entity: any, name: string, active: Set<string>): Link[][] {
  const ancestors = entity?.relations?.ancestors
  if (!Array.isArray(ancestors)) {
    return []
  }
  return ancestors
    .map((chain: any) => (Array.isArray(chain) ? chain : [chain]).map(linkOf)
      .filter((link: Link | undefined): link is Link =>
        null != link && link.entity !== name && active.has(link.entity)))
    .filter((chain: Link[]) => 0 < chain.length)
}


// One link per parent and child: the last of each chain, its strongest kind.
function directLinks(chains: Map<string, Link[][]>): DiagramLink[] {
  const links = new Map<string, DiagramLink>()
  for (const [name, own] of chains) {
    for (const chain of own) {
      const last = chain[chain.length - 1]
      const key = last.entity + '>' + name
      const had = links.get(key)
      if (null == had || rank(last.kind) < rank(had.kind)) {
        links.set(key, { from: last.entity, to: name, kind: last.kind })
      }
    }
  }
  return [...links.values()]
}


// One parent per entity, for the drawing alone: the model keeps every link.
function forestOf(names: string[], chains: Map<string, Link[][]>, links: DiagramLink[]): Forest {
  const fan = new Map<string, number>()
  links.forEach((link) => fan.set(link.from, (fan.get(link.from) ?? 0) + 1))
  const weight = (name: string) => fan.get(name) ?? 0
  const kind = new Map(links.map((link) => [link.from + '>' + link.to, link.kind]))
  const kindRank = (from: string, to: string) => rank(kind.get(from + '>' + to) ?? '')

  const parent = new Map<string, string>()
  const cost = new Map<string, number>()
  for (const name of names) {
    const own = chains.get(name) ?? []
    if (0 === own.length) {
      continue
    }
    const pathy = own.filter((chain) => chain.every((link) => rank(link.kind) <= 1))
    const use = 0 < pathy.length ? pathy : own
    const shortest = Math.min(...use.map((chain) => chain.length))
    const candidates = [...new Set(use.filter((chain) => chain.length === shortest)
      .map((chain) => chain[chain.length - 1].entity))]
      .sort((a, b) => kindRank(a, name) - kindRank(b, name) || weight(b) - weight(a) || byName(a, b))
    parent.set(name, candidates[0])
    cost.set(name, shortest * (KIND_ORDER.length + 1) + kindRank(candidates[0], name))
  }

  // A loop is cut at the member placed least well, which becomes a root.
  const loopFrom = (name: string): string[] | undefined => {
    const seen = [name]
    let at = parent.get(name)
    while (null != at && !seen.includes(at)) {
      seen.push(at)
      at = parent.get(at)
    }
    return null == at ? undefined : seen.slice(seen.indexOf(at))
  }
  for (const name of names) {
    for (let loop = loopFrom(name); null != loop; loop = loopFrom(name)) {
      loop.sort((a, b) => (cost.get(b) ?? 0) - (cost.get(a) ?? 0) || weight(b) - weight(a) || byName(a, b))
      parent.delete(loop[0])
    }
  }

  const kids = new Map<string, string[]>()
  for (const [child, above] of parent) {
    kids.set(above, [...(kids.get(above) ?? []), child])
  }
  const sizes = new Map<string, number>()
  const size = (name: string): number => {
    if (!sizes.has(name)) {
      sizes.set(name, (kids.get(name) ?? []).reduce((sum, kid) => sum + 1 + size(kid), 0))
    }
    return sizes.get(name) as number
  }
  return { parent, kids, size }
}


function rowsOf(names: string[]): string[][] {
  const rows: string[][] = []
  for (let i = 0; i < names.length; i += LIMIT.row) {
    const row = names.slice(i, i + LIMIT.row)
    if (1 < row.length) {
      rows.push(row)
    }
  }
  return rows
}


function drawAll(names: string[], links: DiagramLink[]): { boxes: DiagramBox[], links: DiagramLink[] } {
  const linked = new Set(links.flatMap((link) => [link.from, link.to]))
  const into = new Set(links.map((link) => link.to))
  const out = new Map<string, string[]>()
  links.forEach((link) => out.set(link.from, [...(out.get(link.from) ?? []), link.to]))

  const order: string[] = []
  const seen = new Set<string>()
  const walk = (name: string) => {
    if (seen.has(name)) {
      return
    }
    seen.add(name)
    order.push(name)
    ;(out.get(name) ?? []).slice().sort(byName).forEach(walk)
  }
  names.filter((name) => linked.has(name) && !into.has(name)).forEach(walk)
  names.filter((name) => linked.has(name)).forEach(walk)

  const at = new Map(order.map((name, i) => [name, i]))
  const pos = (name: string) => at.get(name) as number
  return {
    boxes: order.map((name) => ({ name, more: 0 })),
    links: links.slice().sort((a, b) => pos(a.from) - pos(b.from) || pos(a.to) - pos(b.to)),
  }
}


function drawParents(names: string[], chains: Map<string, Link[][]>, links: DiagramLink[]):
  { boxes: DiagramBox[], links: DiagramLink[], rows: string[][] } {
  const forest = forestOf(names, chains, links)
  const { parent, kids, size } = forest
  const bySize = (a: string, b: string) => size(b) - size(a) || byName(a, b)
  const depth = (name: string): number => {
    const above = parent.get(name)
    return null == above ? 1 : 1 + depth(above)
  }

  const keep = new Set<string>()
  const drawnKids = (name: string) => (kids.get(name) ?? []).filter((kid) => keep.has(kid))

  for (const name of [...kids.keys()].sort(bySize)) {
    const up: string[] = []
    for (let at: string | undefined = name; null != at && !keep.has(at); at = parent.get(at)) {
      up.push(at)
    }
    const above = parent.get(up[up.length - 1])
    const full = null != above && LIMIT.fan <= drawnKids(above).length
    if (LIMIT.depth < depth(name) || LIMIT.boxes < keep.size + up.length || full) {
      continue
    }
    up.forEach((at) => keep.add(at))
  }

  // Boxes left in the budget go to children of the drawn parents, one each in turn.
  for (let added = true; added && keep.size < LIMIT.boxes;) {
    added = false
    for (const name of [...keep].sort(bySize)) {
      const next = (kids.get(name) ?? []).filter((kid) => !keep.has(kid)).sort(bySize)[0]
      if (keep.size < LIMIT.boxes && null != next && drawnKids(name).length < LIMIT.fan &&
        depth(next) <= LIMIT.depth) {
        keep.add(next)
        added = true
      }
    }
  }

  const hidden = (name: string) => (kids.get(name) ?? [])
    .reduce((sum, kid) => sum + (keep.has(kid) ? 0 : 1 + size(kid)), 0)
  const roots = [...keep].filter((name) => !keep.has(parent.get(name) ?? '')).sort(bySize)
  const singles = roots.filter((name) => 0 === drawnKids(name).length)

  const order: string[] = []
  const walk = (name: string) => {
    order.push(name)
    drawnKids(name).sort(bySize).forEach(walk)
  }
  roots.filter((name) => 0 < drawnKids(name).length).forEach(walk)
  order.push(...singles)

  const kind = new Map(links.map((link) => [link.from + '>' + link.to, link.kind]))
  return {
    boxes: order.map((name) => ({ name, more: hidden(name) })),
    links: order.filter((name) => keep.has(parent.get(name) ?? '')).map((name) => {
      const from = parent.get(name) as string
      return { from, to: name, kind: kind.get(from + '>' + name) as string }
    }),
    rows: rowsOf(singles),
  }
}


function areaName(entity: any): string | undefined {
  const area = entity?.relations?.area
  if ('string' !== typeof area || '' === area) {
    return undefined
  }
  return area.startsWith(AREA_REF) ? area.slice(AREA_REF.length) : area
}


function areaTitle(name: string): string {
  const words = name.replace(/[^A-Za-z0-9]+/g, ' ').trim()
  return words.charAt(0).toUpperCase() + words.slice(1)
}


// What the entity diagram of a root README draws, from the links and areas of
// the active entities. A project that switches the diagram off draws nothing.
function entityDiagram(entity: any, draw = true): EntityDiagram {
  const map: Record<string, any> = null != entity && 'object' === typeof entity ? entity : {}
  const names = Object.keys(map)
    .filter((name) => null != map[name] && 'object' === typeof map[name] && false !== map[name].active)
    .sort(byName)

  const diagram: EntityDiagram = {
    form: 'none', boxes: [], links: [], rows: [], areas: [], arearows: [], also: [], drawn: 0,
    total: names.length,
  }
  if (!draw) {
    return diagram
  }

  const active = new Set(names)
  const chains = new Map(names.map((name) => [name, chainsOf(map[name], name, active)]))
  const links = directLinks(chains)
  const linked = new Set(links.flatMap((link) => [link.from, link.to]))
  const unlinked = names.filter((name) => !linked.has(name))

  if (0 < linked.size && linked.size <= LIMIT.all) {
    Object.assign(diagram, drawAll(names, links), { form: 'all' })
  }
  else if (0 < linked.size) {
    Object.assign(diagram, drawParents(names, chains, links), { form: 'parents' })
  }
  diagram.drawn = diagram.boxes.length

  if ('all' === diagram.form && unlinked.length <= LIMIT.also) {
    diagram.also = unlinked
    return diagram
  }

  const count = new Map<string, number>()
  for (const name of unlinked) {
    const area = areaName(map[name])
    if (null != area) {
      count.set(area, (count.get(area) ?? 0) + 1)
    }
  }
  const areas = [...count].filter(([, n]) => 2 <= n)
    .sort((a, b) => b[1] - a[1] || byName(a[0], b[0])).slice(0, LIMIT.areas)
    .map(([name, n]) => ({ name, title: areaTitle(name), count: n }))

  // One area box alone says little.
  if (2 <= areas.length) {
    diagram.areas = areas
    diagram.arearows = rowsOf(areas.map((area) => area.name))
    if ('none' === diagram.form && LIMIT.also < unlinked.length) {
      diagram.form = 'areas'
    }
  }
  if ('none' === diagram.form) {
    diagram.areas = []
    diagram.arearows = []
  }
  return diagram
}


export type {
  EntityDiagram,
  DiagramBox,
  DiagramLink,
  DiagramArea,
}

export {
  entityDiagram,
}
