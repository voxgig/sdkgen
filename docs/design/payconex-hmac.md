# Design note: HMAC request signing (#567)

Status: **ruled** (2026-12-03). The maintainer ruled on the four questions in
section 5 before any target was written, as WP4 of
`docs/design/payconex-review-plan.md` (D18) requires. Nothing here is
implemented yet.

## 1. What has to be signed

PayConex v4 publishes two schemes: Basic, accepted only in its
certification environment, and HMAC, the scheme production requires. So
an SDK for it cannot reach production at all until it can sign.

Its HMAC, as published (developers.bluefin.com, PayConex v4, API
authentication):

- **Header.** `Authorization: Hmac id="<key id>", nonce="<nonce>",
  timestamp="<unix seconds>", response="<signature>"`.
- **String to sign.** `METHOD + " " + PATH + "\n" + nonce + "\n" +
  timestamp + "\n" + "\n" + hex(sha256(body))`. `PATH` is the request
  URI without scheme, host or port. An empty body hashes the empty string.
  The body hash covers the exact bytes sent.
- **Digest.** HMAC-SHA256 with the API secret, read as UTF-8 text, and
  the result in lowercase hex.
- **Freshness.** A timestamp older than fifteen minutes is refused, and a
  nonce may be used once. A 64-character nonce is recommended.

The published worked example was checked with Node's `crypto`: the
string above gives exactly the published signature,
`9c478d98a8...9f9460a`. It becomes the corpus test vector.

What the page leaves open, and the scheme must therefore make
configurable rather than assume: whether a query string is part of
`PATH`, and how a non-empty POST body is serialised before hashing.

## 2. Constraints from the repository

- **ADR-001, the model is the only input.** PayConex's OpenAPI document
  declares only `basicAuth`, and apidef reads no vendor extensions. The
  HMAC scheme is a fact about the API that the specification does not
  state, so it has to be written down somewhere in the model.
- **ADR-002, an SDK carries only what it uses.** Signing code and its
  digest primitives should not ship in an SDK whose API does not sign.
- **Per attempt, not per call.** A nonce is single-use and the timestamp
  must be fresh, so every transport attempt is signed afresh. A `retry`
  that resends a request signed once would be refused on its second try.
- **Last, on the wire's bytes.** The signature covers headers other
  features add and the body as serialised, so signing must happen after
  every other feature has shaped the request: innermost, next to the
  base transport.
- **Digest primitives exist in every target.** The standard library has
  HMAC-SHA256 in go, py, php, rb, perl, java, kotlin, scala, clojure,
  csharp, elixir, zig, and in ts and js through WebCrypto. rust, c, cpp,
  swift, ocaml and lua have none, but sekreto's vendored crypto modules
  carry a self-contained HMAC-SHA256 in each (`aws/crypto.rs`,
  `sha256.c`, `Crypto.hpp`, `Crypto.swift`, `crypto.ml`, `crypto.lua`),
  taken at the shared vendor tag. A second route in
  `ts/vendor/routes.json` can place the same upstream file beside the
  signer, so no target needs a new dependency or hand-written crypto.
  Those modules carry SHA-256 only, so `sha512` is refused there (H5).

## 3. Proposal

### 3.1 An `hmac` feature, not a core auth scheme

A bundled feature, `hmac`, off unless the project turns it on, with
`transport: 'sign'`: a new transport role meaning "wrap the base
transport, inside every `wrap` feature". Each target's feature install
places a `sign` feature innermost whatever its position in the feature
list. Each attempt that reaches the base transport is signed with a
fresh nonce and timestamp; a cached response is never signed, because it
never reaches the transport.

- Trimmed with the feature set when inactive, so no SDK that does not
  sign ships the signer or the second copy of the crypto module.
- Credentials are the existing pair: `apikey` is the key id and `secret`
  the signing secret, so `clean` already registers both, and #565's
  refusal at construction covers it as a static scheme. Since 2026-12-08
  that refusal applies only where the project asks for it,
  `main: kit: config: auth: required: true`, as PayConex's does (R28 of
  `docs/design/sdk-options-plan.md`).
- The `Authorization` header and the `signature` key are already in
  `clean.keys`; the nonce, timestamp and body hash are not secret and
  stay readable in diagnostics.

### 3.2 The scheme is described in the model

```
hmac: {
  header: 'authorization'
  value:  'Hmac id="{id}", nonce="{nonce}", timestamp="{timestamp}", response="{signature}"'
  sign:   '{method} {path}\n{nonce}\n{timestamp}\n\n{bodyhash}'
  digest: 'sha256'          # sha256 | sha512
  key:    'utf8'            # utf8 | hex | base64: how the secret is read
  output: 'hex'             # hex | base64 | base64url
  body:   { digest: 'sha256', output: 'hex' }
  nonce:  { bytes: 32, output: 'hex' }
  time:   'unix'            # unix | unixms | iso
  path:   'path'            # path | path+query
}
```

The tokens are a closed set: `method`, `path`, `query`, `host`,
`contenttype`, `nonce`, `timestamp`, `bodyhash`, `id`, `signature`. The
generator compiles both templates into lists of literal and token parts,
once, as a fact, so no target parses a template at run time. PayConex's
values are the defaults.

### 3.3 Scheme choice per client

An API that declares Basic and HMAC (PayConex) needs both: Basic in
certification, HMAC in production. The client option `auth.scheme`
(`'basic'` or `'hmac'`) chooses, defaulting to the model's choice. With
#566, a named server can carry its own default scheme, so
`server: 'cert'` signs with Basic and `server: 'prod'` with HMAC unless
the caller says otherwise.

### 3.4 A seam that pins a signature

The corpus must assert an exact header, so time and nonce need fixing.
rust, c, cpp, zig and ocaml carry options in a closed value union and
cannot take a function, so the seam is plain data: `system.now` (unix
seconds) and `system.nonce` (a string), honoured only in test mode. The
dynamic targets may also take functions there.

### 3.5 Bodies the signer refuses

A body that is a stream or a multipart form cannot be hashed without
buffering it, and buffering defeats streaming. The signer fails the call
with an error naming the body kind, rather than send an unsigned or
wrongly signed request. JSON, form-urlencoded, text and byte bodies are
hashed as sent.

## 4. Tests

- The published PayConex example as a corpus case: fixed `system.now`
  and `system.nonce`, a `GET` of the published path, and the exact header
  expected.
- A POST case with a JSON body, its hash computed independently.
- A retry case: two attempts carry different nonces, each correctly
  signed.
- Order: with `idempotency` and `retry` active, the header the signer
  saw includes the idempotency key.
- Redaction: a canary secret never appears in any surface; the clean
  sweep's negative control still finds it.
- Unit vectors for HMAC-SHA256 in every target against RFC 4231 test
  case 2, so a wrong primitive fails before a wrong template does.

## 5. Rulings

Asked and answered on 2026-12-03.

| | Question | Ruling |
| --- | --- | --- |
| H1 | Feature or core auth scheme | A feature, `hmac`, with a `sign` transport role that always sits innermost, next to the base transport (3.1). |
| H2 | Where the scheme is declared | **The project's apidef guide.** The guide declares the scheme and apidef records it in the model, in both apidef ports, as ADR-001 describes for a fact the specification leaves out. 3.2's block is therefore the shape apidef writes into the model, not a block a project writes into its sdkgen model. |
| H3 | Choosing between Basic and HMAC | `auth.scheme`, defaulting to the model's choice, with a per-server default through #566's named servers (3.3). |
| H4 | The time and nonce seam | Plain-data `system.now` and `system.nonce`, honoured in test mode only (3.4). |
| H5 | `sha512` where the vendored crypto has only SHA-256 | In rust, c, cpp, swift, ocaml and lua, generation warns about a `sha512` scheme and the client refuses it at construction with a clear error. SHA-512 follows when sekreto adds it upstream and the vendor tag moves; no target writes the digest itself. |

H2 moves part of the work into apidef: a guide entry for a security scheme
the specification does not declare, the model field it writes, and the same
in apidef's Go port, released before sdkgen's half can be generated from a
real definition. sdkgen's tests can build the model by hand meanwhile.

## 6. The ports

Recorded on 2026-12-04, when the three porting groups were integrated.

- **Every bundled target carries the feature.** Each is a mirror of the ts
  feature and its suite (eleven tests at first; fourteen after the review's
  fixes, thirteen where the target cannot follow a redirect itself): the scheme choice (`auth.scheme`, else
  the named server's default, else the default server's, else the first),
  the `scheme_unknown`, `scheme_ambiguous` and `scheme_placement` refusals,
  `hmac_inactive` outside test mode, a `prepareAuth` branch that places no
  credential for a scheme that signs, the signer initialised after the last
  base transport feature, every attempt signed afresh, the `system.now` and
  `system.nonce` seams honoured in test mode only, the signature header
  masked by name, and signed and refused requests counted. Where `secrets`
  is active the signing id is that feature's credential, else `apikey`.
- **Digest primitives.** go, py, rb, php, perl, java, kotlin, scala,
  clojure, csharp, elixir and zig take the standard library's HMAC and
  hashes, selecting SHA-256 or SHA-512 by the scheme's digest name. rust,
  c, cpp, swift, ocaml and lua take sekreto's crypto by a second route in
  `ts/vendor/routes.json`, placed in each target's `feature/hmac` container
  at the shared tag. cpp's copy is named `HmacCrypto.hpp` and
  `HmacCrypto.cpp` (namespace `hmaccrypto`), because the static archive
  keys its members by file name and the secrets feature already vendors a
  `Crypto.cpp`.
- **Each target declares the digests its signer carries**, `sign: digest:
  [...]` beside `provides: sign` in its model: `['sha256', 'sha512']` for
  the twelve above and for ts and js, `['sha256']` for the six vendored
  ports. The slot has no default, because an aontu default list is extended
  by a target's shorter list rather than replaced, so every target states
  its own. `unsignedDigests` in `ts/src/helpers/facts.ts` reads it: a
  target that declares none is left alone, generation warns once per run,
  beside `warnUngeneratedOps`, for each active target that lacks a digest a
  declared scheme needs, and that target's client refuses the scheme at
  construction with a cleaned `hmac_digest` error naming the digest, as H5
  rules.
- **Departures from the ts structure, each for a language reason.** rust,
  c, cpp and ocaml, whose pipeline carries a closed value union with no
  stream type, refuse a multipart body only. swift's construction refusal
  is a `fatalError`. ocaml's hmac `feature.mk` is written by `Main_ocaml`,
  because a file of that name in the feature container trips the vendored
  directory guard, and the secrets `feature.mk` appends with `+=` so the
  two compose.
- **One lane per target** in `ts/test/generatedcompile.test.ts`: the eight
  with a node-style tally in the hmac suite table, and twelve in the port
  table, which asserts the suite file was generated before it looks for a
  toolchain and skips, by name, without one. At integration, ts, js, go,
  py, rb, php, perl, java, kotlin, rust, c, cpp, ocaml, lua and elixir
  built and ran the eleven tests where their toolchains were present;
  scala, clojure, csharp, zig and swift were read against ts by eye and
  wait for the nightly, whose runners carry every toolchain. The first run
  of the last three lanes found two defects a reading had missed: ocaml's
  signer named the standard library's `result` type where the SDK's own
  `result` record shadows it, and elixir's suite found its entity
  accessors by calling every one-argument function of the client module,
  `new/1` among them, which handed the client as its own options and built
  without end until the kernel killed it at twelve gigabytes. The
  accessors now come from the entity names the generated config declares.
- The hmac corpus cases belong in create-sdkgen's corpus, outside this
  repository, and the language pack's targets gain the feature when the
  pack is updated.

## 7. The review's findings

Recorded on 2026-12-04, from the automated review of the pull request,
before the ports that answer them.

- **A redirect hop is signed afresh.** The base transport follows a
  redirect itself in every target that can read a Location, and each hop
  went out with the headers of the request before it, the signature among
  them: a hop to another path carried the signature of the first path and
  a nonce already spent, which a verifying server refuses. The transport
  now asks the client's signer, where the hmac feature installed one, to
  sign each same-origin hop before it is sent, with a fresh nonce and
  timestamp over the hop's own method, path and body. A cross-origin hop
  goes without credentials, as it already did, and so unsigned. The signer
  is a slot on the client that the feature fills at init, `client._signer`
  in ts, so the transport never names the feature; a target whose request
  definition is a closed value union carries it the same way, on the
  client, which is the SDK's own type. Where a platform follows redirects
  for the SDK and shows it no hop, as a browser's fetch does, nothing can
  re-sign and the behaviour is unchanged.
- **The body's own type is signed.** Where a scheme names `{contenttype}`
  and the request sets no Content-Type header, the signer sets the header
  the transport would add for the body before it signs: a Blob's type in
  ts and js, `text/plain;charset=UTF-8` for a string,
  `application/x-www-form-urlencoded;charset=UTF-8` for URLSearchParams.
  What is signed is then what is sent. A target whose HTTP client adds no
  type of its own changes nothing, and says so in its port. A multipart
  body is refused before this, as before.
- **A decoded key is allocated, not copied from nothing.** c's `copied`
  helper, asked for room with NULL for a hex or base64 secret, passed the
  NULL to memcpy and crashed before any request was sent; it now copies
  only from data it was given. Every target's suite gains a twelfth test:
  a secret given as hex under `key: 'hex'` signs as the same bytes given
  as text, with RFC 4231's case 2 key `Jefe` as `4a656665`, so a decoder
  that crashes or misreads fails before a wrong template does.
- **The ports of the review fixes.** Recorded on 2026-12-04, when the three
  porting groups were integrated. Every target that follows a redirect
  itself asks the client's signer for each same-origin hop, after its
  GET-only refusal: `_signer` on the client in py, rb, php, perl, lua and
  elixir (elixir re-signs through `resign/4`); a `signer` slot in go, java,
  kotlin, scala, csharp, clojure (an atom in the client map), rust
  (`RefCell<Option<FetcherFn>>`), c (`Fetcher* signer` on the SDK struct)
  and swift (an optional closure). go signs a hop only while the chain stays
  on its first origin, which is its rule for every credential. cpp, ocaml
  and zig have no transport of their own: the supplied `system.fetch` sends
  every request and follows redirects unseen, so there is no slot and no
  hop to sign, and their suites carry thirteen tests rather than fourteen.
  The type each client adds for an untyped body, and so the type the signer
  signs: csharp `application/json; charset=utf-8` for a string; rb and php
  `application/x-www-form-urlencoded` for a string (php: not an empty one on
  the stream wrapper without curl); perl `application/octet-stream` for a
  non-empty body; elixir `application/json` for a body on POST, PUT, PATCH or
  DELETE; swift `application/json` for a non-empty string and
  `application/x-www-form-urlencoded` for non-empty bytes on a POST. go,
  java, kotlin, scala, clojure, py, lua, rust, c, cpp, ocaml and zig add
  none. At integration, ts, js, go, py, rb, php, perl, java, kotlin, lua,
  elixir, rust, c, cpp and ocaml built and ran their suites on their
  toolchains; scala, csharp, clojure, zig and swift were read against ts by
  eye and wait for the nightly.
- **What the runners found after the ports.** The digest declarations
  exported `unsignedDigests` and `warnUnsignedDigests` without listing them
  in `test/exports.json` or documenting them in the API reference, which
  the exports suite refuses. On Windows, c's `random_bytes` called `rand_s`
  without `_CRT_RAND_S` defined before the first `<stdlib.h>`, so the hmac
  feature failed to compile and took every c build on that platform with
  it; the multipart codec was the pattern to follow. swift's `hmacBodyBytes`
  named `Result<[UInt8], HmacUnhashable>`, which the SDK's own `Result`
  class shadows, so it names `Swift.Result`: the same shadowing ocaml's
  `result` had.
- **A hop is signed only while the chain stays on its first origin.**
  Recorded on 2026-12-09. Every target but go decided each hop alone, and
  signed a hop that stayed on the origin of the URL it came from. So when
  the API redirected to another origin, and that origin redirected to
  another of its own paths, the second hop was signed afresh: the key's id
  and a fresh, valid signature went to an origin the API had redirected to
  and the caller never chose, which could replay or study it. Every target
  now signs a hop only while every request of the chain is on the first
  request's origin, as go did; once a hop has left it, no later hop is
  signed, not even one that comes back. Each hmac suite gains a case for
  that chain, home to away, within away and back home, in which only the
  first request carries a signature.
