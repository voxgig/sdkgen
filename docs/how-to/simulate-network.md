# How to simulate network conditions in offline tests

Generated SDKs test against an **in-memory mock transport** (the `test`
feature) — no live server required. Real networks are slow, flaky, and rate
limited, though, and you want to prove your integration copes. Two
mechanisms let offline unit tests reproduce those conditions
deterministically.

## 1. The `test` feature's `net` block (no extra feature)

`SDK.test(...)` accepts an optional `net` block that layers simulated
network behaviour over the mock transport. Nothing else to enable — the
`test` feature is always present in a generated SDK.

```ts
// Slow network: every request delayed 250ms
const slow = SDK.test({ net: { latency: { min: 250, max: 250 } } })

// Latency jitter: uniform sample between 50–400ms
const jittery = SDK.test({ net: { latency: { min: 50, max: 400 } } })

// Transient failures: the first 2 calls return HTTP 503, then succeed
const flaky = SDK.test({ net: { fail: { times: 2, status: 503 } } })

// Connection errors: the first call throws a connection-level error
const dropped = SDK.test({ net: { error: { times: 1 } } })

// Total outage: every call fails at the transport level
const down = SDK.test({ net: { offline: true } })
```

| `net` field | Meaning |
| --- | --- |
| `latency.min`, `latency.max` | Delay per request in ms, sampled uniformly between the two; the same for both is a fixed delay. |
| `fail.times` | The first N calls return `fail.status` (default 503). |
| `fail.status` | The status returned by `fail.times` failures. |
| `error.times` | The first N calls throw a connection-level error. |
| `offline` | Every call fails at the transport level. |
| `sleep` | Injectable delay function (tests can pass a virtual clock). |

Counters are per client instance, so simulations are reproducible without
mocking timers.

## 2. The `netsim` feature (composes with `retry`, `timeout`, …)

`netsim` is a standalone feature that wraps whatever transport is active
(the mock, or a live `fetch`) and injects the same conditions. Because it
composes with the other transport features, it is how you prove `retry`,
`timeout`, `ratelimit` and `cache` behave under adverse conditions.

```ts
// retry should recover from two transient failures
const sdk = new SDK({
  feature: {
    netsim: { active: true, fail: { times: 2, status: 503 } },
    retry:  { active: true, count: 3, delay: { min: 50 } },
  },
})
// A single logical call now makes three transport attempts and succeeds.
```

`netsim` options additionally include `fail.every`, `ratelimit.times` and
`ratelimit.after` (HTTP 429), `fail.rate` and `seed` (seeded random
failures), and `latency.min` and `latency.max`. See
`model/feature/netsim.aontu` for the full list.

> **Ordering:** transport features wrap `ctx.utility.fetcher` in `init()`,
> so a feature initialised later wraps one initialised earlier. To make
> `retry` re-issue through `netsim`, ensure `retry` initialises after
> `netsim`. In tests that need a specific order, activate them in that
> order or use the `__after__` / `__before__` feature-add controls.

## File content offline

The `test` feature also keeps the bytes of each entity's binary slots, apart
from its records: seed them under the test options' `binary` key, and a
slot's reads and writes answer from that store, honouring ranges and
conditions. [Move files with a generated SDK](./move-files.md#test-offline)
shows a seeded client, and the [`test` feature](../reference/features.md#test)
lists what the store honours. An API that hands out links to its files works
offline too, in the targets that
[move files by a link](../reference/features.md#files-behind-a-link): the mock
signs a link of its own for each and answers at it.

## Determinism

Timing-sensitive features (`retry` backoff, `ratelimit` refill, `timeout`,
`netsim`/`test` latency) accept injectable `now()` and `sleep()` functions.
Pass a virtual clock to assert on elapsed time without real waits:

```ts
let t = 0
const clock = { now: () => t, sleep: (ms: number) => { t += ms } }
const sdk = new SDK({ feature: {
  netsim: { active: true, ratelimit: { times: 1, after: 2 } },
  retry:  { active: true, count: 2, sleep: clock.sleep },
} })
// after a recovered call, t === 2000 (the honoured Retry-After)
```

## Where this is tested

`@voxgig/sdkgen` exercises the **real feature template source** against a
simulated pipeline and network entirely offline in
`ts/test/feature.test.ts` (driven by `ts/test/featureharness.ts`). That
harness transpiles each shipped `tm/ts/src/feature/**` template and runs it
through a faithful miniature of the generated operation pipeline, so a
regression in a template is caught without generating a full SDK.

## See also

- [The feature catalogue](../reference/features.md) — every `netsim` and
  `test` option, and the resilience features they exercise
- [Add a feature](./add-a-feature.md)
- [Operation pipeline and feature hooks](../reference/hooks.md)
