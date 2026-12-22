# Option keys that 5.0.0 moves, retypes and retires

This page lists each client and feature option whose key or type 5.0.0
changes, and each option it retires. From 5.0.0 an option sits at its id
unless a project moves it, and the constructor of a generated SDK refuses
an option set where an earlier release took it, before it validates
anything, naming the key to set now. The page is generated from the
option records of the base model and the bundled features, which are
what a constructor refuses by.

A generated SDK raises each refusal as an error of its own, which carries
the code. `ts/test/generatedcompile.test.ts` tries each key on this page
against a client of every SDK target it has a migration probe for, and
requires the refusal the page names. `ts/test/migration.test.ts` fails
while this page differs from the records, and `npm run migration-update`,
run in `ts/`, rewrites it.

## How a refusal reads

| Code | Raised for | Message, after the SDK's name |
| --- | --- | --- |
| `option_moved` | an option set at a key it has left | `the <key> option has moved: set <new key> instead` |
| `option_retyped` | a value of the type an option had | `the <key> option is <kind> now: pass <new form> in place of <old form>` |
| `option_retired` | a retired option | `the <key> option is retired: <reason>` |
| `option_unused` | a credential option no scheme of the SDK reads | `the <key> option is not used: <reason>` |

Where several options take over one key, the message names each of them,
joined by `or`. An SDK refuses a key only where none of its own options
uses it, so an SDK whose API declares an API key scheme keeps `apikey` as
its credential. Given several such keys, a constructor refuses the deepest,
and of keys as deep, the first in its option table.

## Credential options an SDK does not use

An SDK takes the credential options its API's schemes read. Any other
credential key, of 4.x or of 5.0.0, is refused with `option_unused`,
whose reason says why:

| The SDK | Reason |
| --- | --- |
| Its API declares no scheme, and its project configures none | `this API declares no credential` |
| Its project switches auth off | `this SDK sends no credential` |
| Its API's schemes read other options | `this API's credential is set with the apikey option`, naming each option they read |

A key that one of the SDK's own options took over is refused as moved
instead: under an HTTP Basic scheme, `apikey` is refused with
`option_moved`, naming `username`.

## Client options

| Key before 5.0.0 | Key in 5.0.0 | Where |
| --- | --- | --- |
| `apikey` | `key.id` | an SDK with an HMAC scheme |
| `apikey` | `token` | an SDK with a bearer scheme |
| `apikey` | `username` | an SDK with an HTTP Basic scheme |
| `feature.secrets.exchange.clientid` | `client.id` | an SDK with the `secrets` feature |
| `feature.secrets.exchange.clientsecret` | `client.secret` | an SDK with the `secrets` feature |
| `feature.secrets.exchange.refresh` | `refresh` | an SDK with the `secrets` feature |
| `feature.secrets.exchange.scope` | `client.scope` | an SDK with the `secrets` feature |
| `maxBuffer` | `limit.buffer` | every SDK |
| `prefix` | `path.prefix` | every SDK |
| `secret` | `key.secret` | an SDK with an HMAC scheme |
| `secret` | `password` | an SDK with an HTTP Basic scheme |
| `server`, a map | `server.variable` | every SDK |
| `server`, a string | `server.name` | every SDK |
| `suffix` | `path.suffix` | every SDK |

An API that declares more than one scheme of a kind gives each scheme an
option of its own, named for the scheme: its name, or its name and the
slot where the kind takes a pair, such as `<scheme>.user`. The keys
`apikey` and `secret` move to those.

## Feature options

A feature's source reads the keys it always read. The key a caller sets
is what moves.

| Key before 5.0.0 | Key in 5.0.0 |
| --- | --- |
| `feature.binary.maxBytes` | `feature.binary.size.max` |
| `feature.binary.requireDigest` | `feature.binary.digest.required` |
| `feature.clienttrack.clientName` | `feature.clienttrack.name` |
| `feature.clienttrack.clientVersion` | `feature.clienttrack.version` |
| `feature.clienttrack.sessionId` | `feature.clienttrack.session` |
| `feature.cost.onBudget` | `feature.cost.overrun` |
| `feature.cost.perUnit` | `feature.cost.price` |
| `feature.debug.onEntry` | `feature.debug.sink` |
| `feature.netsim.errorTimes` | `feature.netsim.error.times` |
| `feature.netsim.failEvery` | `feature.netsim.fail.every` |
| `feature.netsim.failRate` | `feature.netsim.fail.rate` |
| `feature.netsim.failStatus` | `feature.netsim.fail.status` |
| `feature.netsim.failTimes` | `feature.netsim.fail.times` |
| `feature.netsim.rateLimitTimes` | `feature.netsim.ratelimit.times` |
| `feature.netsim.retryAfter` | `feature.netsim.ratelimit.after` |
| `feature.paging.afterVar` | `feature.paging.variable.after` |
| `feature.paging.cursorParam` | `feature.paging.param.cursor` |
| `feature.paging.firstVar` | `feature.paging.variable.first` |
| `feature.paging.limitParam` | `feature.paging.param.limit` |
| `feature.paging.pageParam` | `feature.paging.param.page` |
| `feature.paging.startPage` | `feature.paging.start` |
| `feature.proxy.fromEnv` | `feature.proxy.env` |
| `feature.proxy.noProxy` | `feature.proxy.bypass` |
| `feature.retry.maxDelay` | `feature.retry.delay.max` |
| `feature.retry.minDelay` | `feature.retry.delay.min` |
| `feature.retry.retries` | `feature.retry.count` |
| `feature.streaming.chunkDelay` | `feature.streaming.chunk.delay` |
| `feature.streaming.chunkSize` | `feature.streaming.chunk.size` |
| `feature.test.net.errorTimes` | `feature.test.net.error.times` |
| `feature.test.net.failStatus` | `feature.test.net.fail.status` |
| `feature.test.net.failTimes` | `feature.test.net.fail.times` |
| `feature.timeout.clearTimer` | `feature.timeout.timer.clear` |
| `feature.timeout.setTimer` | `feature.timeout.timer.set` |
| `feature.validate.onInvalid` | `feature.validate.sink` |

## Options with a new type

| Option | Value before 5.0.0 | Value in 5.0.0 |
| --- | --- | --- |
| `allow.method` | `'GET,POST'` | `['GET', 'POST']` |
| `allow.op` | `'load,list'` | `['load', 'list']` |
| `auth` | `null` | `{ active: false }` |
| `clean.hint` | `'2'` | `2` |
| `clean.keys` | `'key,secret'` | `['key', 'secret']` |
| `clean.min` | `'4'` | `4` |
| `clean.values` | `'one,two'` | `['one', 'two']` |
| `feature.netsim.latency` | `20` | `{ min: 20, max: 20 }` |
| `feature.proxy.bypass` | `'localhost,.internal'` | `['localhost', '.internal']` |
| `feature.test.net.latency` | `20` | `{ min: 20, max: 20 }` |

## Retired options

| Option | Why it is retired |
| --- | --- |
| `auth.basic` | the API definition decides whether a scheme is HTTP Basic |
| `auth.in` | the API definition decides where the credential is sent |
| `entity` | no client reads it |
| `test.entity` | no client reads it, and the test feature reads its own entity option |

## Related

- [Upgrade the generator in a project](../how-to/upgrade-the-generator.md#upgrade-to-500)
- [Model schema](./model.md)
- [The feature catalogue](./features.md)
