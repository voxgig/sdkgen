# Handover appendix: delivery file-handling-0

The companion to `handover-file-handling-0.md`, written on 2026-12-17. It
holds what the open work follows and what each worker found, so that none of
it depends on a machine that no longer exists. Line numbers are as committed
on the branch named; read them again after a merge.

## 1. The origin rule, as the maintainer ruled it

These are quoted from the Phase 4 design, which the maintainer ruled on 16
December, with their citations left out. The design itself was not
committed to this repository.

**Q5**, ruled (a). Besides the client's base origin, the API's credential
goes "to the origins the model declares, each for its own point or link: an
operation's servers, which apidef records with each variable at its default
(A9), and a link's `bn.link.origins`, which the guide declares. A URL at any
other origin is sent bare, whatever field it came from, so a remote Slack
file's `url_private` gets nothing."

**S23. A request to any origin but the API's is built bare and sent bare.**

> The API's origins are the client's base origin and, as Q5 is ruled, a
> point's declared servers, for that point, and the origins the model
> declares for a link (`bn.link.origins`), for that link; the URL's exact
> origin decides, never the field it came from. A bare request carries the
> link's method, headers and fields, and what the transfer needs
> (`Content-Type`, `Content-Length`, `Range`, `If-Range`,
> `Accept-Encoding: identity`), and nothing else: not the client's `headers`
> option, nothing `prepareAuth` places, no `secrets` credential, no `hmac`
> signature, no cookie; in a browser it is sent with `credentials: 'omit'`.
> A wrapper that places or refreshes a credential passes it through, and a
> 401 or 403 from that origin is never answered with a credential or a token
> exchange. The base transport sends a bare leg with exactly the headers the
> feature built, and refuses one that gained or changed a header
> (`binary_link_refused`), so a wrapper that misses the rule fails a test
> rather than leaking. Headers the link itself states are sent as stated, a
> credential among them, whether the answer states them as headers or as a
> field the model maps to a header name, and registered with `clean`.

Its test: the second origin records every request, with canaries for an API
key, a bearer, a token `secrets` refreshed, an `hmac` signature, a `headers`
option value and a cookie. With `secrets` exchanging on 403, a 403 from the
second origin causes no exchange. A test-only wrapper that adds a header to
every request makes every bare leg fail. A link field whose URL is at an
origin the guide declares for that link carries the API's credential, and
the same field naming another host carries none.

**S24. The other origin's answer moves bytes and decides nothing else.**

> Its body is bytes, or a bounded and cleaned preview for an error; it is
> read as a record only where the model says a part's or a session's answer
> is one. Its headers give the transfer a length, a range, a validator and a
> digest, and never a credential, a cookie or a server for the API. A
> redirect from it follows the hop rule from the link's origin (S7, S8). Its
> length is the one the link or session agreed (S10); a download's type is
> the slot's (S15).

How the earlier rules read with it:

- **S5.** One predicate decides what is the API's, `apiOrigin(ctx, url)`, by
  the URL's exact origin (scheme, host and port), in core, in every target.
  The redirect loop and the wrappers ask the same one.
- **S7.** Unchanged for redirects. A redirect that would carry an upload to
  storage stays refused unless `hosts` lists the host.
- **S8.** A link is https, or http where the API and the link are both
  loopback, as for a hop. A URL with userinfo is refused.
- **Signing.** A hop is signed only while the chain is on its first origin
  (`left = left || cross`). A bare request is never signed.

## 2. The reference: ts and js on #865

- `902c3a02c`, the change, and `146787c12`, the fix for a review's two
  findings, are the commits to read. The pull request's head has main
  merged in since.
- **The point's servers.** `pointServers` (`ts/src/utility.ts`) turns
  apidef's `sv` on a point into `servers`, each variable at its default, in
  every target's generated config. Routing does not change: every operation
  still goes to the client's base. apidef writes `sv` from 10.2.0, which is
  not published, so nothing changes for a model built by 10.1.0.
- **`OriginUtility`** (`tm/ts/src/utility/OriginUtility.ts`, and the js
  twin) holds `apiOrigin(ctx, url, link?)`, `originOf`, `linkOrigins`,
  `markBare`, `isBare`, `headerRecord` and `bareRefusal`.
- **The mark** is a `bare` key on the fetch definition holding the headers
  as the transport will send them: names lower-cased, a repeated name
  joined with `, `, read through `new Headers()` in ts and js. A wrapper
  passes it on by spreading the definition, as the `transfer` key travels.
- **The base transport** refuses a bare definition whose headers no longer
  match the mark, with `binary_link_refused` naming the headers and never
  their values. It sends the recorded headers, with
  `credentials: 'omit'` and no SDK user agent.
- **`bareRequest(ctx, url, { method, headers, body, signal, transfer })`**
  in `FetcherUtility` is the one way to send to another origin. It
  registers a credential the link states with `clean`, sets `duplex: 'half'`
  for a stream body, and sends through `ctx.utility.fetcher`, so
  `system.fetch`, the `test` mock, `netsim`, `retry`, `timeout` and `proxy`
  still apply. Nothing in the SDK calls it yet: the first link that does
  cannot leak.
- **`hmac`** returns a bare definition unsigned; **`secrets`** passes one
  through, so a 401 or 403 to it refreshes nothing.
- **The redirect loop**: `leaves = cross && !(apiOrigin(ctx, url) &&
  apiOrigin(ctx, next))`. A hop between two of the API's origins keeps the
  credential; any other cross-origin hop drops it as before; a header once
  dropped stays dropped.
- **Tests**: `ts/test/otherorigin.test.ts`, 44 cases over two listeners, ts
  and js. With 146787c12's templates reverted, the eight cases it added
  fail and the rest pass.

## 3. Porting the rule to a target

Each step follows ts (ADR-007): the same names in the language's casing,
the same flow, a file for the origin utility where the target keeps one per
utility.

1. Confirm the generated config carries a point's `servers`, and give the
   target's point type the field where it has typed fields.
2. Write `apiOrigin`, `originOf` and `linkOrigins`. Take `Origin` out of the
   target's pending entry in `ts/test/utilitytree.test.ts`.
3. Write the mark, `bareRequest`, the base transport's refusal, and the
   `hmac` and `secrets` pass-through. Read the headers as that target's
   transport will send them, in every carrier and spelling it accepts.
   Where no transport is bundled, the check goes at the top of the fetcher,
   before the supplied fetch.
4. Change the redirect loop to ask the same predicate.
5. Write the target's own cases, beside its secrets, hmac, pipeline or
   binary tests: `apiOrigin` (the base, this point's server and a link's
   origin are the API's; another point's server, `127.0.0.1` against
   `localhost`, an unparseable URL and a server still naming a variable are
   not); the six canaries through `bareRequest`; no exchange on the second
   origin's 403; a header-adding wrapper refused, for each carrier; a
   redirect to the point's server keeping the credential and the same path
   at another host getting none; a stream body sending. Where the target
   has no `options.utility` seam, the wrapper is a feature or the supplied
   `system.fetch`. See each case fail with the change reverted.
6. One commit per target, subject `<target>: keep the API's credentials on
   the API's origins; send other origins bare`.
7. At the end: `npm run golden` and `characterize` (commit the golden
   alone), `utilitytree` and `generate`, `make comments comments-test deps`,
   then every lane of every target changed.

Every open question in section 5 is answered in ts and js by keeping
today's behaviour. A port mirrors that, and says so where it cannot.

## 4. The closed-union targets: where each part goes

rust, c, cpp, zig and ocaml carry the fetch definition as a map in their
value union, so the mark needs no new variant: a `bare` entry holding a map
of lower-cased header name to string, repeats joined, set by a
`bare_request` beside the fetcher. The check goes at the top of the fetcher,
and none has the `options.utility` seam. Locations as on #865's head:

| Target | Fetch definition built | Fetcher, hop loop and signer |
| --- | --- | --- |
| rust | `tm/rust/utility/make_fetch_def.rs:27-30` | `fetcher_util`, `tm/rust/utility/fetcher.rs:656`; hop loop `left` 755 and 808, credential drop 788, signer 809-811; the supplied-fetch loop `left` 368, 434, 476, drop 429, 468, `sign_hop` 280-305. The bundled ureq transport (`:25-45`) sets its proxy on the agent, not as a header |
| c | `tm/c/utility/make_fetch_def.c:73-78` | `hop_loop`, `tm/c/utility/fetcher.c:283-321`; signer 294-296; drop 185; its own transport `own_send` (`:274`) |
| cpp | `tm/cpp/utility/make_fetch_def.cpp:62` | `fetcher`, `tm/cpp/utility/fetcher.cpp:93-127`; `supplyHops` 38-85, signer at 85; no transport is bundled (`fetch_no_transport`, 127) |
| zig | `make_fetch_def_util`, `tm/zig/core/utility.zig:1908-1921` | `fetcher_util` 3442; `suppliedHops` 3484; `client.hopSigner` 3539-3540; `default_http_fetch` (3566) is no live transport |
| ocaml | a `Map` value | `fetcher_util`, `tm/ocaml/sdk_fetcher.ml:148-181`; the hop loop's `left` and `cl_signer` 134-137; no transport is bundled (`fetch_no_transport`, 181) |

elixir is not a closed-union target and has the seam; its port follows the
dynamic targets.

## 5. The rule's ten open questions

Each is the maintainer's. ts and js keep today's behaviour on every one.

1. `direct()` with an absolute URL and no base sends every credential there
   today. S23 would make it bare. Keep, change, or refuse an absolute URL
   when there is no base?
2. A hop between two of the API's origins carries the first origin's `hmac`
   signature, unrefreshed, and the cookie. Re-sign it, drop the signature,
   or keep "signed only while on the first origin"?
3. `cost` and `ratelimit` would count a bare leg (the design proposes not);
   `cost` already takes a redirect's price from another origin's header.
   `cache` would store a bare GET's answer.
4. The `test` mock and a caller's `options.utility.fetcher` replace the base
   transport, so the refusal does not run there.
5. A wrapper that builds a fresh definition instead of spreading drops the
   `bare` key, and the base transport then no longer checks it. Every
   bundled wrapper spreads.
6. A bare request gets no SDK user agent; the platform's own is sent.
7. A credential the link states is dropped on a redirect to another origin,
   even to the API's base, because the loop knows no link. Should a hop
   carry the link to `apiOrigin`?
8. The caller's `server` option does not reach a point's servers, which keep
   their defaults.
9. `paging` keeps its own base-only, text-based origin test, so a next link
   at a point's declared server is recorded as foreign.
10. The mark covers headers alone. A wrapper that changes a bare request's
    URL, method or body passes the check. No bundled wrapper changes the
    URL; no test checks it.

## 6. The origin-rule ports written so far

**`claude/file-handling-bare-jvm`** merges #865 at `d5d0b7aff` into the jvm
dropped-answers branch at `7247930ea` (`e6f5dc6c9`), then one commit per
target: `c924f8a2c` java, `d44b77188` kotlin, `2737ecbea` scala,
`76a6e8e92` csharp, `5707fe72b` swift, `26c5ec212` clojure. Each was tested
by its worker in generated SDKs, with the change and reverted (java: origin
10 of 10, secrets 39 of 39, 6 of 10 origin cases failing reverted; kotlin:
origin 10 of 10, secrets 52 of 52; csharp: origin 10 of 10, secrets 47 of
47; scala: origin 265 of 265, secrets 215 of 215; clojure: 320 passing in
the signing build). The worker stopped before `utilitytree`, `generate`, the
golden and the lanes, and wrote no report.

**`claude/file-handling-bare-dyn`** merges #865 at `d5d0b7aff` into the dyn
dropped-answers branch at `0754d3423` (`9d4a2bc5d`), then `be041879b` go
(19 origin tests; 13 fail reverted), `833238c85` py (45; 22 fail reverted;
mypy strict clean), `6c75ca8e9` a go test fix, `3fc8a7639` php (42; 23 fail
reverted), `94704d831` rb (45; 26 fail reverted), `c1773ae69` lua (49; 29
fail reverted). `bbb8f309e` is perl as its worker left it, written and
never generated, built or run: its `t/origin.t` and `utility/origin.pm` are
new, and `binary_session.pm`, `hmac_feature.pm`, `secrets_feature.pm` and
`utility/fetcher.pm` changed. The golden and the lanes were not run.

Neither branch holds #865's head or its own dropped-answers branch's head:
merge both in, or main once they have merged, before the lanes.

## 7. Dropped answers, per family

The rule: every answer the SDK receives and does not hand on is let go
exactly once, through the target's own helper; one it hands on is never let
go by it. Every case counts let-go per answer, wants 1, read 0 with the fix
reverted, and passed with it. No family needs an upgrade-guide section.

**dyn**, `claude/file-handling-dropped-answers-dyn`. ts and js: a failed
call's unread answer, and `direct()`'s 204, 304, empty or reader-less
answer. go: `Direct` lets go of an answer whose JSON it does not read. py,
php, rb, lua and perl cover retry (tried again, spent stream, aborted
wait), timeout's late answer, the transfer timer, secrets (401 retried,
hop, refused, beside an error), the request beside an error, an unread
failed answer, a resume continuation, `direct()` and a double close, each
where its code reaches: py 13 cases, php 12 (a php call cannot be
interrupted, so no transfer timer), rb 12, lua 12, perl 13. Each target's
secrets merge keeps main's `url = reauth(url, ...)` with the let-go before
it. Seen and not changed, all older than this work: py and php `cache` may
replay a 2xx with no JSON without reading a reader body; the exchange's 2xx
reader body with no JSON is read by no one in go, py, php and rb; a py
supplied fetch giving stream and body closes the reader twice; perl's
default fetch returns a released 3xx for a cross-origin request with a
body. The worker asks whether those follow under the same rule, starting
with the exchange's unread 2xx body.

**jvm**, `claude/file-handling-dropped-answers-jvm`: `78ddcef9e` java,
`af921e1cc` csharp, `6afd9d158` kotlin, `af705e93f` swift, `45d1cccd7`
clojure, `b6c9f12e9` scala, then `a10f09abe`, which names an answer by its
path in the secrets let-go case so the query-placement suites pass. Sites:
retry, timeout (late by the clock, after the deadline, after the caller's
cancel), the transfer timer, secrets (the 401, each followed hop, the
refused exchange), `direct()`'s success path, and a reader held as both
stream and body closed once. swift lets go through `releaseBody`; clojure
also through its pair returns. The worker asks: `direct()` here hands on no
reader, so it lets go of the answer it ends with, and each secrets case
counts it 1 where the ts and go cases count it kept. Is that difference
wanted?

**native**, `claude/file-handling-dropped-answers-native`: `6fdea08c2` c,
`a42295a40` cpp, `6e71478c8` zig, `d80071d2f` rust, `70bf4668e` ocaml,
`8fab56231` elixir. Helpers: c `answer_body_cancel`, cpp `util::cancelBody`,
zig `transfer.cancelBody`, rust by ownership (`ctx.stream_in` emptied before
the wait, when spent or aborted, and before the secrets 401 asks again),
ocaml `Sdk_binary.cancel_answer`, elixir `Transfer.cancel_body`, whose
let-go runs inside the call's struct scope. Rows needing no case: c's
exchange never meets an answer beside an error; in cpp and zig an error
replaces an answer; rust drops the rest by ownership; ocaml's exchange error
carries no answer; elixir's transfer timer hands on any answer. Main's
voxgig/sdkgen#858 now sends the credential where the API's scheme carries
it and rebuilds the secrets retry's URL, and #860 reads options through
the table; between them they conflict with this branch in five `secrets`
features and zig's Main fragment. Resolve each by keeping both sides, the
let-go and then main's rebuilt URL, as `7247930ea` did for the jvm family. The worker asks whether
the result-body class (a failed call's answer no step reads) is the next
stage for these six.

## 8. The lean `-q` fix

lean's SDK sends requests through curl, which reads the user's `~/.curlrc`
unless `-q` is its first argument. A `~/.curlrc` holding `location` makes
curl follow redirects, and lean then sends `x-api-key` to the other origin.
The fix puts `-q` first in lean's curl arguments, which also keeps every
other `~/.curlrc` setting out of the SDK's requests. It is not written as a
pull request yet; the maintainer has been asked whether to open it in
voxgig/sdkgen-langpack with no release.

## 9. The packaged targets' plan

dart, haskell and lean in voxgig/sdkgen-langpack, and seneca-provider in
voxgig/sdkgen-infrapack. The maintainer accepted the plan's recommended
answers on 16 December.

| # | Repository | Work | State |
| --- | --- | --- | --- |
| 1 | langpack | Phase 0: dart's redirect loop, `binary$` and the canaries in all three, lean's clean sweep | Done: #117, with #115 and #116 for dart's credential; released in 0.11.0 |
| 2 | infrapack | Green against the current sdkgen | Done: #35 |
| 3 | sdkgen | `binary.aontu` definition maps for the three, the testkit exports, then a release | Not started |
| 4 | langpack | The harness, tier test and floor raise, with dart `encoded` | Needs 3 |
| 5-6 | langpack | dart `streamed`, then `resumable` | Needs 4 |
| 7-9 | langpack | haskell `encoded`, `streamed`, `resumable` | Needs 4 |
| 10-12 | langpack | lean's transport and `encoded`, `streamed`, `resumable` | Needs 4 |
| 13 | infrapack | seneca-provider files | Needs 2 |
| 14 | infrapack | postman file placeholders, optional | Needs 2 |

A pack is released by its own workflow dispatch, never from a workstation,
and only on the maintainer's word.
