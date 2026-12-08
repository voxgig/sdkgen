import { test as nodeTest } from 'node:test'


// With SDKGEN_TEST_PART=k/n, a file registers every nth of its tests from the
// kth, so n processes run the file between them; the CI shards set it.
const PART = process.env.SDKGEN_TEST_PART ?? '1/1'
const [K, N] = (/^\d+\/\d+$/.test(PART) ? PART.split('/') : []).map(Number)
if (!(K >= 1 && K <= N)) {
  throw new Error('SDKGEN_TEST_PART must be k/n with 1 <= k <= n, not ' + PART)
}

let seen = 0

const test = ((...args: any[]) =>
  K - 1 === seen++ % N ? (nodeTest as any)(...args) : undefined) as typeof nodeTest


export { test }
