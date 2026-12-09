import Fs from 'node:fs'
import { createHash } from 'node:crypto'
import { test as nodeTest, describe as nodeDescribe } from 'node:test'


// With SDKGEN_LANE_PLAN set by build/lanes.js, the lane file registers only
// one target's units in one shard: a test or suite named `<target>: ...`,
// whole. A weighed unit goes to the shard build/lanes.json assigns it, any
// other by a hash of its name, so a new test moves no other.
type Plan = { target: string, k: number, n: number, known: string[], mine: string[], record: string }

const PLANFILE = process.env.SDKGEN_LANE_PLAN
const plan: Plan | null = null == PLANFILE ? null : JSON.parse(Fs.readFileSync(PLANFILE, 'utf8'))
const known = new Set(plan?.known ?? [])
const mine = new Set(plan?.mine ?? [])


function hashShard(name: string, n: number): number {
  return createHash('sha256').update(name).digest().readUInt32BE(0) % n
}


function keeps(shard: { k: number, n: number }, weighed: Set<string>, ours: Set<string>, name: string) {
  return weighed.has(name) ? ours.has(name) : shard.k - 1 === hashShard(name, shard.n)
}


let inside = 0

function lane(register: (...args: any[]) => any, suite: boolean) {
  return (...args: any[]) => {
    if (null == plan || 0 < inside) return register(...args)
    const name = 'string' === typeof args[0] ? args[0] : ''
    if (!name.startsWith(plan.target + ': ')) return suite ? register(...args) : undefined
    if (!keeps(plan, known, mine, name)) return undefined
    Fs.appendFileSync(plan.record, JSON.stringify(name) + '\n')
    let at = args.length - 1
    while (0 <= at && 'function' !== typeof args[at]) at--
    if (suite && 0 <= at) {
      const fn = args[at]
      args[at] = function(this: any, ...inner: any[]) {
        inside++
        try {
          const built = fn.apply(this, inner)
          if ('function' === typeof built?.then) {
            throw new Error(name + ': a lane suite must register its tests synchronously')
          }
          return built
        }
        finally { inside-- }
      }
    }
    return register(...args)
  }
}


const test = lane(nodeTest, false) as typeof nodeTest
const describe = lane(nodeDescribe, true) as typeof nodeDescribe


export { test, describe, hashShard, keeps }
