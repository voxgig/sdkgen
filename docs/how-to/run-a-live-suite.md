# How to run a generated SDK's live suite

Every generated target ships two suites in one: the same tests run against an
in-process mock by default, and against the real API when
`<PROJ>_TEST_LIVE=TRUE`. This is what a live run needs to be told, and where
each piece belongs.

## The three inputs

| Input | Where it comes from | Why not somewhere else |
| --- | --- | --- |
| **Credential** | `<PROJ>_APIKEY` (and `<PROJ>_SECRET` for an HTTP Basic API that takes a password, sent as empty when unset) | A secret. It belongs in the environment, never in the repo. |
| **Server variables** | `<PROJ>_SERVER_<NAME>` | Not a secret, but per-run: a tenant or account id identifies *which* deployment this run points at. |
| **Everything else** | `test/sdk-test-control.json`, under `test.client.options` | Configuration: it describes the API, is the same on every run, and belongs in the repo next to the API it describes. |

```bash
ELEMENTDEMO_TEST_LIVE=TRUE \
ELEMENTDEMO_SERVER_ACCOUNT_ID=acc01 \
npm test
```

## Server variables

An OpenAPI spec may template its server URL:

```yaml
servers:
  - url: http://localhost:8902/api/{account_id}
    variables:
      account_id: { default: '' }
```

A variable with no usable default is REQUIRED: the SDK refuses to construct
rather than issue requests to a URL with a literal `{account_id}` in it. Every
target reports that refusal as an error from the constructor, so a live suite
for such an API cannot run at all until it is given the values, which is what
`<PROJ>_SERVER_<NAME>` is for.
`account_id` becomes `<PROJ>_SERVER_ACCOUNT_ID`.

In MOCK mode nothing needs supplying: a required variable resolves to the
deterministic `test-<name>`, so the offline suite needs no configuration.

## Extra client options: `test.client.options`

The generated live client knows two things — the base URL, from the spec, and
the credential, from the environment. Everything else about how a particular
API wants to be talked to is a property of THAT API, known to the project and
to nothing in the toolchain.

The commonest case is an API that issues short-lived access tokens. The
credential in `<PROJ>_APIKEY` then expires mid-run, and the suite needs the
[`secrets`](../reference/features.md#secrets) feature's exchange turned on and
pointed at the token endpoint:

```json
{
  "version": 1,
  "test": {
    "client": {
      "options": {
        "feature": {
          "secrets": {
            "active": true,
            "name": "refresh_token",
            "providers": [{ "kind": "dotenv", "file": ".env" }, { "kind": "env" }],
            "exchange": { "active": true, "path": "auth/token" }
          }
        }
      }
    }
  }
}
```

These options are merged UNDER the generated fields, so the suite's own
credential and `server.variable` values still win: this block ADDS to the live
client, it does not redirect it. The credential itself is NOT in the file — the providers
it names read that from the environment or a gitignored `.env`.

## Target coverage

Thirteen targets carry the full live wiring — credential, server variables and
`test.client.options`:

`ts`, `js`, `go`, `py`, `java`, `kotlin`, `php`, `rb`, `lua`, `rust`, `csharp`, `perl`, `cpp`

In `cpp` only the entity tests build a live client, and the SDK has no
transport of its own, so that client sends nothing without a `system.fetch`:
a live run fails at its first request with `fetch_no_transport`.

The rest generate the mock suite only: they have no live client to configure,
so those environment variables do nothing there. `ts/test/generate.test.ts`
pins that list, so a target gaining a live client without the wiring fails the
suite rather than shipping a live suite that cannot run.

## Outcomes and continued execution

`main.kit.test.live.strict` decides what happens to a live test that does not
succeed: a request that fails, a test missing an input it needs, or an entity
flow step that failed or was blocked. The default, `true`, fails the test.
`false` skips it and names the reason, so a lenient run still reports what it
did not cover. Every target with a live suite reads the setting, and each
generated live test states in a comment the value it was generated with. Set
it for one target with `main.kit.target.<t>.test.live.strict`.

A test that needs a record the account does not hold skips under either value:
a direct load whose list came back empty, or an entity flow with no create step
whose list found nothing to load. An empty list is a valid answer, and no live
test asserts how many records an account holds.

An entity flow with no create step reads its record from its own list, so it
runs without `<PROJ>_TEST_<ENTITY>_ENTID`. A flow with neither a create nor a
list loads the record that variable names, else the record its load route's
example names. A flow that binds an identifier it can neither create, list nor
take from an example still needs that variable; without it, the test names the
identifier it is missing.

Such a flow reads the record's identifier from the field the model names for
it, `entity.id.field`, which need not be `id`: a record keyed by its `slug`
holds the identifier there, and so does the record that the variable or the
example names. A listed record that holds no value in that field, such as a
list of `{ name, url }` summaries, takes the value the variable gives, else the
example of the load route's identifier, as a flow with no list does. With
neither, the test is blocked and names the field it could not fill.

A live load or update checks that the record it returns carries the identifier
it asked for, comparing the two as strings: a path value is a string where the
record may hold a number. When the record's schema has no field for the
identifier, as for an API that addresses records by position, the live check is
only that a record came back. A field that the model adds for the identifier
and that no schema declares, marked `syn: true`, is not the record's own and
does not count. A load by a route that takes the parts of an identifier, such
as a currency and an indicator, rather than the identifier itself sends none,
so it compares one only for a record that the flow created or listed. Offline,
every target still compares the fixture's identifier.

A flow loads the record it listed or created by the route that record fills:
the first route that takes the record's identifier and whose other path
parameters the record holds as a scalar field or the step binds. A parameter
the record holds comes from the record, offline and live, in every target, and
the step's binding fills it only when the record holds no scalar value for it.
An entity the model gives no identifier keeps the route its step binds. Offline,
each parameter the step binds takes the value the fixture record holds, which
is the value the mock matches; live, where no fixture record exists,
`<PROJ>_TEST_<ENTITY>_ENTID` supplies it, else the parameter's example.

A direct test calls an operation's primary route when examples fill every
required parameter it has, else the first route that examples fill, as an
entity flow does. With none, it calls the primary route, and that route's path
parameters come from `<PROJ>_TEST_<ENTITY>_ENTID` or the list, so a list whose
primary route takes a name with no example and whose other route takes no
parameter calls the other route offline and live alike.

A required parameter that the model gives an example for needs no variable
either. A live direct test takes each path parameter's example as the id that
`<PROJ>_TEST_<ENTITY>_ENTID` would otherwise supply, under the same key, so the
variable still overrides it. It also sends each required query parameter's
example, under the name the API definition gives the parameter rather than
the model's name for it: `direct()` sends its query as given. An entity flow
fills each required parameter its step leaves unbound from its example, on the
first route whose required parameters are all bound or have an example, which
is the route the TS and JS runners take. A parameter the step binds takes the
value `<PROJ>_TEST_<ENTITY>_ENTID` gives it, else its example. A parameter the
step binds that this route does not take needs no variable, and the step sends
it only when the variable gives it. An operation
whose every route is an `$action` route takes the examples of its first such
route whose required parameters are all bound or have an example. A
parameter's example is the one its definition gives, or the schema default.
For a required parameter with neither, a live test sends the first value the
parameter's `enum` allows. A required parameter with no example and no `enum`
still blocks the test.

A live direct load lists records only to find a path parameter that its
list route does not take, preferring `id`, and only when examples do not
give every path parameter. It fills `id` from the first listed record's
identifier field, any other parameter from the record's field of the same
name, and blocks when the record has no value for it. Every other path
parameter comes from `<PROJ>_TEST_<ENTITY>_ENTID` or its example. A load
route with no path parameter is called directly, with its required query
examples, even when the entity has a list. Every target with a live suite
follows the same rule.

The TS and JS entity flow runners also continue independent operations within
a flow. A failed create blocks dependent writes, while independent reads still
run. A failed update does not prevent a later load or cleanup of the resource
created by that flow. An unavailable prerequisite is reported as blocked. An
operation reached only through `$action` routes is attempted through the first
action whose inputs are available; when none is, the blocked step names each
action and the inputs it needed. An operation that also has a route without an
action is attempted only through such a route, unless the step names an action.

Entity flows print `LIVE STEP` outcomes and a `LIVE SUMMARY` containing planned,
attempted, passed, failed, blocked, empty, and excluded counts. Request records
contain methods, paths without their query strings, HTTP statuses, response
content types, and the user agent sent; response bodies and credentials are
omitted, and a failure is reported by its SDK error code rather than by any
value. The runner raises its final failure after the remaining operations and
cleanup have run. A flow that attempted no requests cannot report live
success.

These execution changes do not supply valid API inputs automatically. The model,
fixtures, and configured identifiers still determine which requests can succeed.
Live assertions remain separate from the mock transport's synthetic identities.
`ts/test/livegenerated.test.ts` executes generated TS and JS suites against a
local HTTP server to check continuation, cleanup, and failure outcomes.

## Pacing

`test.live.delayMs` in `sdk-test-control.json` spaces live requests, by 500 ms
unless set. Every target with a live suite waits that long before each step of
a live entity flow, before the list that finds its record, and before each live
direct test. The TS and JS suites wait after each step and
after each test instead, which spaces the requests the same way. An API with a
low rate limit needs a larger value:

```json
{ "version": 1, "test": { "live": { "delayMs": 2000 } } }
```

The TS and JS live transport waits 30 seconds for a response to begin, and
then up to 300 seconds for its body, so a large list whose headers arrive at
once but whose body streams for longer than 30 seconds is still read whole.

## A GET-only live run

A live run against an API you must not change can be limited to GET
requests. Set `VOXGIG_GETONLY_GUARD=TRUE` beside `<PROJ>_TEST_LIVE=TRUE`. With
the variable set, the generated tests send nothing but GET requests, and every
target's own transport, and the TS and JS live transport, refuse any other
method with `fetch_getonly_block` before anything is sent. The `secrets`
feature's token purchase, a POST, is refused the same way, and so is a vault
provider's own request to its vault when it is not a GET, such as a login. A
transport you supply through `system.fetch` is not guarded, so pair the
variable with a guard at the HTTP layer when you use one.

Every target with a live suite then leaves out two kinds of entity flow step:

- A step whose operation has no GET route, such as a create, update or remove.
- A step that reads the record only such a step gives: a load whose record
  only a create or list it left out could supply, an update or remove of the
  record a create would have made, and a list checking that record's removal.

Any live run, GET-only or not, also leaves out a step on an operation the
entity does not have, such as a create in a flow of an entity whose only
operation is a remove, and the update or remove of the record that create would
have made.

Each step left out is reported as `excluded`, in the same `LIVE STEP` line the
TS and JS runners print for a step the control file switches off. A step left
out is neither a failure nor a pass: the steps that remain decide the test, and
a flow left with no step to run skips, under either value of
`main.kit.test.live.strict`. So does a flow that has no step at all. The TS and
JS runners skip any flow whose every step is excluded, by the control file or
by the run. A direct test of a GraphQL operation, whose request is a POST,
skips too.

A live direct test is excluded the same way when it needs an id that only a
write could give: an id with no example, of a record that only a create with
no GET route makes, and that no GET list finds. Such a test reports itself
`excluded` and skips. An id that `<PROJ>_TEST_<ENTITY>_ENTID` supplies still
runs the test.

## Responses that are not JSON

A service can answer a client it does not recognise with an HTML page, often a
bot challenge, instead of the JSON its API returns. Every SDK reports such a
body as an error giving the HTTP status, the content type, the user agent
sent, and the start of the body, with credentials masked:

| `err.code` | Meaning |
| --- | --- |
| `response_content_type` | A body that is not JSON and is not labelled as JSON. |
| `response_json_invalid` | A body labelled as JSON, or not labelled at all, that does not parse. |
| `response_body_read` | A body that could not be read to its end. |
| `request_status` | An HTTP failure; its message also describes a body that is not JSON, and, unless the client's `secrets` or `station` feature is active, says when a `401` or `403` answered a request that carried no credential. |
| `response_too_large` | A raw text body, which an operation that declares one returns as `$body`, or an event stream, longer than the `limit.buffer` client option. |

`direct()` returns the same error as `err`, with `ok` set to `false`. The
Rust, C and Zig SDKs return a plain value from `direct()`, so there `err`
holds the error's message alone. The C++ and OCaml SDKs also return a plain
value, but its `err` is a map of the error's `code`, `message`, and `status`. In
Go and Lua the error that stands beside the result is always `nil`: a failure is
in the result, as in the other languages.

An event stream, a body of the type `text/event-stream`, is an error for a
`list` alone. For any other operation, an answer below 400 with such a body is
a success: the entity's data holds the text of the whole stream under `$body`.
`direct()` and `graphql()` give that text as their `data`. The call returns when
the server has ended the stream: see
[Event streams](../reference/model.md#event-streams) for what ends a call to a
server that goes on sending.

The C++, Zig and OCaml SDKs have no transport of their own. There and in C, the
function given as `system.fetch` reports a body it could not read as JSON by
setting `unreadable: true` on the response it returns. The SDK then raises the
same errors, or takes the text of an event stream from the response's `body`.

Unless the client configures one, the SDKs of most targets send a
browser-shaped `User-Agent`; the TS and JS SDKs do so under Node and leave the
header to the browser elsewhere. To send a different one, set it in the
client's `headers` option. For the live suite, put it under
`test.client.options`:

```json
{
  "version": 1,
  "test": {
    "client": {
      "options": {
        "headers": { "user-agent": "curl/8.5.0" }
      }
    }
  }
}
```

## Errors a GraphQL server reports

A GraphQL server answers most failures with the status `200` and a list of
`errors`. An operation then fails with the message of the first one, and with a
code for its kind:

| `err.code` | What the server names |
| --- | --- |
| `request_notfound` | `NOT_FOUND` |
| `request_auth` | `UNAUTHENTICATED`, `AUTHENTICATION_ERROR`, `FORBIDDEN`, `ACCESS_DENIED`, `INSUFFICIENT_SCOPES` |
| `request_ratelimit` | `RATE_LIMITED`, `THROTTLED`, `TOO_MANY_REQUESTS` |
| `request_invalid` | `BAD_USER_INPUT`, `GRAPHQL_VALIDATION_FAILED`, `INVALID_INPUT` |
| `request_graphql` | another kind, or none |

An SDK looks for the kind in `extensions.code`, in `extensions.type`, and in
`type` beside the message, in this order. The case of the word and the signs
between its parts make no difference. The `status` of the error stays the HTTP
status, so for a missing record it can be `200`; `err.notFound`, or what the
language calls it, is true for `request_notfound` as it is for a `404`.

`graphql()` gives the same error as `err`, with `ok` set to `false`, and the
whole list as `graphql`.

## `sdk-test-control.json` is write-once

Edit the copy under `<lang>/test/` — the one the test runner actually loads.
It is emitted **only when absent**, so `npm run generate` leaves an existing
file alone and your edits survive regeneration.

Do **not** edit the template master at `.sdk/tm/<lang>/test/sdk-test-control.json`.
That was the old workaround, from when `generate` overwrote the generated copy;
it is no longer needed and was never safe — `voxgig-sdkgen target add <lang>`
refreshes the master from the toolchain, and `voxgig-sdkgen doctor` reports the
edit as drift. If a project still carries that workaround, move the content to
`<lang>/test/sdk-test-control.json` and revert the master.

The trade-off of write-once is the usual one: a project that already has the
file will not pick up later changes to the toolchain's default. To take a fresh
default, delete `<lang>/test/sdk-test-control.json` and regenerate.

## See also

- [`features.md#secrets`](../reference/features.md#secrets) — the credential chain and the token exchange
- [`simulate-network.md`](./simulate-network.md) — offline failure injection

## Declarative operation scenarios

TS and JS also consume versioned point contracts produced by apidef. Add a
`live` entry under a guide path's operation to activate a consolidated
scenario suite. It includes every modelled point, records missing inputs as
blocked, and replaces duplicate live entity invocations while retaining the
offline tests. `npm run test:live` runs this same scenario suite separately.
Contracts are emitted into test inputs, not runtime client configuration, so
large request and response schemas do not inflate entity clones or debug output.

A live entry has an `id`, an `input` recipe, an authentication role
(`public`, `account`, or `issued`), and optional assertions. A recipe such as
`{ from: 'embedding', path: 'embeddings' }` binds a previous step's output.
A discovery recipe can select a row with `where` and require a matching row
with `related: { from, local, foreign, where }`. An issued credential uses
`credential: { from: 'key', path: 'key' }`; it is never included in reports.
An `account` or `issued` step whose request carries no credential is blocked,
and a `public` step whose request carries one fails. The suite looks for it in
the header, the cookie, or the query parameter that the operation's security
scheme names, and where the client puts its key.
Literal nested input objects and arrays are retained. Response contracts,
field equality, nonempty outputs, and vector count/dimension checks validate
the result. Unknown required inputs and unsupported constraints block work.

Declare `cleanup: true` for a modelled cleanup step and bind only resources
created by the run. Cleanup may use a published identity after an assertion
failure; ordinary dependants require their producer to pass. A `retention`
note records resources for which the API provides no deletion operation.
Requests have timeouts, retries are disabled for scenarios, and input
payloads are bounded. Control-file exclusions and pacing still apply.

Each target receives `live-coverage.json` when these recipes are present.
It declares whether the target executes them. The new scenario interpreter
supports TS and JS. Other targets, including the language pack, retain their
existing tests and report these scenarios as unsupported; those tests do
not establish equivalent operation coverage.

The Univec regression model exercises eight routes with public, account,
and issued credentials. Its conversion requests consume actual embedding
output and catalogue-selected dimensions. Generated TS and JS clients run
against loopback HTTP servers covering authentication errors, invalid
payloads and responses, rate limiting, disconnection, discovery failures,
and continued independent work. Existing CRUD and cleanup regressions run
alongside these scenarios.
