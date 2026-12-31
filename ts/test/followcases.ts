// A followed next URL goes out as the server wrote it, on an API whose routes
// end in a slash, as a Django API's do: the link alone decides whether its path
// ends in one. The media probes run the cases, over a client whose model has
// paging on.
import { MEDIA_CASES, MEDIA_MODEL } from './mediaprobes'

const FOLLOW_FEATURES = ['test', 'paging']

const FOLLOW_MODEL = MEDIA_MODEL.replace('m: "GET", o: "/cat"', 'm: "GET", o: "/cat/"') +
  '\nmain: kit: feature: paging: config: options: active: true\n'

const followed = (name: string, path: string, next?: string) => ({
  name,
  entity: 'cat', op: 'list', input: {},
  ...(null == next ? {} : { ctrl: { paging: { next } } }),
  expect: {
    method: 'GET', path, accept: 'application/json',
    ...(null == next ? {} : { search: next.slice(1 + next.indexOf('?')) }),
  },
})

// A followed link replaces the base's own path, so each names its case there.
// The list declares `range` as an argument in brackets.
const FOLLOW_CASES: typeof MEDIA_CASES = [
  followed('a route ending in a slash keeps it', '/cat/'),
  followed('a followed link that ends in no slash gains none', '/page', '/c1/page?cursor=n2'),
  followed('a followed link that ends in a slash keeps it', '/page/', '/c2/page/?cursor=n3'),
  followed('a followed link keeps a double slash in its path', '//page', '/c3//page?cursor=n4'),
  followed('a followed link keeps each value of a name it repeats', '/page',
    '/c4/page?cursor=n5&tag=a&tag=b%20c&tag=d'),
  followed('a followed link repeats an argument as it stands there', '/page',
    '/c5/page?cursor=n6&range=a&range=b'),
]


export {
  FOLLOW_CASES,
  FOLLOW_FEATURES,
  FOLLOW_MODEL,
}
