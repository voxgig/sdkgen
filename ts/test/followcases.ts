// A followed next URL on an API whose routes end in a slash, as a Django
// API's do: the link alone decides whether its path ends in one. The media
// probes run the cases, over a client whose model has paging on.
import { MEDIA_CASES, MEDIA_MODEL } from './mediaprobes'

const FOLLOW_FEATURES = ['test', 'paging']

const FOLLOW_MODEL = MEDIA_MODEL.replace('m: "GET", o: "/cat"', 'm: "GET", o: "/cat/"') +
  '\nmain: kit: feature: paging: config: options: active: true\n'

const followed = (name: string, next: string | undefined, path: string, cursor?: string) => ({
  name,
  entity: 'cat', op: 'list', input: {},
  ...(null == next ? {} : { ctrl: { paging: { next } } }),
  expect: {
    method: 'GET', path, accept: 'application/json',
    ...(null == cursor ? {} : { query: { cursor } }),
  },
})

// A followed link replaces the base's own path, so each names its case there.
const FOLLOW_CASES: typeof MEDIA_CASES = [
  followed('a route ending in a slash keeps it', undefined, '/cat/'),
  followed('a followed link that ends in no slash gains none', '/c1/page?cursor=n2', '/page', 'n2'),
  followed('a followed link that ends in a slash keeps it', '/c2/page/?cursor=n3', '/page/', 'n3'),
  followed('a followed link keeps a double slash in its path', '/c3//page?cursor=n4', '//page', 'n4'),
]


export {
  FOLLOW_CASES,
  FOLLOW_FEATURES,
  FOLLOW_MODEL,
}
