
import { ancestorLinks } from './ancestors'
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

// A box set in a row: an entity's own, an area's, or the one counting the rest.
type DiagramCell = {
  kind: 'entity' | 'area' | 'rest'
  name: string
}

type EntityDiagram = {
  form: 'none' | 'all' | 'parents' | 'flat'
  boxes: DiagramBox[]
  links: DiagramLink[]
  areas: DiagramArea[]
  rest: number
  rows: DiagramCell[][]
  kinds: string[]
  href: string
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
  lone: 12,
  areas: 8,
  row: 4,
  flat: 3,
}


function rank(kind: string): number {
  const at = KIND_ORDER.indexOf(kind)
  return at < 0 ? KIND_ORDER.length : at
}


function byName(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0
}


function chainsOf(entity: any, name: string, active: Set<string>): Link[][] {
  return ancestorLinks(entity)
    .map((chain) => chain.map((link): Link => ({ kind: link.kind, entity: entityRelationName(link.entity) }))
      .filter((link: Link) => link.entity !== name && active.has(link.entity)))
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


// A row of one box needs no chain to hold it in place.
function rowsOf(cells: DiagramCell[], width: number): DiagramCell[][] {
  const rows: DiagramCell[][] = []
  for (let i = 0; i < cells.length; i += width) {
    const row = cells.slice(i, i + width)
    if (1 < row.length) {
      rows.push(row)
    }
  }
  return rows
}


// The most boxes on one path along the arrows. An arrow that closes a loop adds none.
function columnsOf(names: string[], links: DiagramLink[]): number {
  const out = new Map<string, string[]>()
  links.forEach((link) => out.set(link.from, [...(out.get(link.from) ?? []), link.to]))
  const depth = new Map<string, number>()
  const open = new Set<string>()
  const walk = (name: string): number => {
    if (depth.has(name) || open.has(name)) {
      return depth.get(name) ?? 0
    }
    open.add(name)
    const below = Math.max(0, ...(out.get(name) ?? []).map(walk))
    open.delete(name)
    depth.set(name, 1 + below)
    return 1 + below
  }
  return Math.max(0, ...names.map(walk))
}


// A small drawing's rows are no wider than its arrows, which keeps it narrow
// enough to leave GitHub's zoom buttons, over the bottom-right corner, clear of
// its boxes. A reduced drawing fills the width anyway.
function rowWidth(form: EntityDiagram['form'], columns: number): number {
  return 'flat' === form ? LIMIT.flat : 'parents' === form ? LIMIT.row :
    Math.min(LIMIT.row, Math.max(2, columns))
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
  { boxes: DiagramBox[], links: DiagramLink[], singles: string[] } {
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
    singles,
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


// The areas that hold more than one of these entities, the largest first, and
// none where only one qualifies: one area box alone says little.
function areasOf(map: Record<string, any>, names: string[]): DiagramArea[] {
  const count = new Map<string, number>()
  for (const name of names) {
    const area = areaName(map[name])
    if (null != area) {
      count.set(area, (count.get(area) ?? 0) + 1)
    }
  }
  const areas = [...count].filter(([, n]) => 2 <= n)
    .sort((a, b) => b[1] - a[1] || byName(a[0], b[0])).slice(0, LIMIT.areas)
    .map(([name, n]) => ({ name, title: areaTitle(name), count: n }))
  return 2 <= areas.length ? areas : []
}


// The anchor of an entity's row in the README's Entities table, where its box leads.
function diagramAnchor(name: string): string {
  return 'entity-' + name
}


// What the entity diagram of a root README draws, from the links and areas of
// the active entities: every one has a box of its own or is counted in one. A
// project that switches the diagram off draws nothing, nor does a model of one
// entity. `href` is the page the boxes lead to, where the host follows a link.
function entityDiagram(entity: any, draw = true, href = ''): EntityDiagram {
  const map: Record<string, any> = null != entity && 'object' === typeof entity ? entity : {}
  const names = Object.keys(map)
    .filter((name) => null != map[name] && 'object' === typeof map[name] && false !== map[name].active)
    .sort(byName)

  const diagram: EntityDiagram = {
    form: 'none', boxes: [], links: [], areas: [], rest: 0, rows: [], kinds: [], href: '', drawn: 0,
    total: names.length,
  }
  if (!draw || names.length < 2) {
    return diagram
  }

  const active = new Set(names)
  const chains = new Map(names.map((name) => [name, chainsOf(map[name], name, active)]))
  const links = directLinks(chains)
  const linked = new Set(links.flatMap((link) => [link.from, link.to]))
  const unlinked = names.filter((name) => !linked.has(name))

  let singles: string[] = []
  if (0 === linked.size) {
    diagram.form = 'flat'
  }
  else if (linked.size <= LIMIT.all) {
    Object.assign(diagram, drawAll(names, links), { form: 'all' })
  }
  else {
    const drawn = drawParents(names, chains, links)
    diagram.boxes = drawn.boxes
    diagram.links = drawn.links
    singles = drawn.singles
    diagram.form = 'parents'
  }
  const columns = columnsOf(diagram.boxes.map((box) => box.name), diagram.links)

  // A reduced drawing keeps its budget: what it leaves out is counted, not boxed.
  let lone: string[] = []
  if ('parents' !== diagram.form && unlinked.length <= LIMIT.lone) {
    lone = unlinked
  }
  else {
    diagram.areas = areasOf(map, unlinked)
    if (0 === diagram.boxes.length && 0 === diagram.areas.length) {
      lone = unlinked.slice(0, LIMIT.lone - 1)
    }
  }
  diagram.boxes = [...diagram.boxes, ...lone.map((name) => ({ name, more: 0 }))]
  diagram.drawn = diagram.boxes.length
  diagram.rest = diagram.total -
    diagram.boxes.reduce((sum, box) => sum + 1 + box.more, 0) -
    diagram.areas.reduce((sum, area) => sum + area.count, 0)

  const width = rowWidth(diagram.form, columns)
  const cell = (kind: DiagramCell['kind']) => (name: string): DiagramCell => ({ kind, name })
  diagram.rows = [
    ...rowsOf(singles.map(cell('entity')), width),
    ...rowsOf(lone.map(cell('entity')), width),
    ...rowsOf([...diagram.areas.map((area) => cell('area')(area.name)),
      ...(0 < diagram.rest ? [cell('rest')('rest')] : [])], width),
  ]
  diagram.kinds = [...new Set(diagram.links.map((link) => link.kind))]
  diagram.href = href
  return diagram
}


export type {
  EntityDiagram,
  DiagramBox,
  DiagramLink,
  DiagramArea,
  DiagramCell,
}

export {
  entityDiagram,
  diagramAnchor,
}
