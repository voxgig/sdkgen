# Handover appendix: briefs and drafted replies

Companion to `handover-cplusplus-0.md`. Section A and section B are the
briefs given to the agents that were stopped. They have been adapted for a new
session: each now says where to start, and has no details specific to the
machine the agents ran on. Section C holds the replies drafted for the SDK's
issues. Check every commit and branch named here against the repository
before relying on it.

## A. Brief: the dry-run fixes still open (#583, #587, #589)

The first agent finished part A for metrics (`db502fc9`) and was stopped part
way through the rest (`48ac691f`, unverified). Give the next agent this brief.

> You are fixing generator defects in voxgig/sdkgen, a multi-language SDK
> generator. A dry-run regeneration of a client SDK on the release candidate
> found them. Read `AGENTS.md` before anything else (`CLAUDE.md` is a symlink
> to it). Its rules apply throughout: every behaviour change is mirrored
> across all 20 bundled SDK targets (language parity is critical); the ts
> target is the archetype of structure (ADR-007) and ts/js are the reference
> behaviour; comments follow `COMMENT-POLICY.md` (run `make comments
> comments-test`); `ts/dist/` is committed with the source that produced it;
> vendored struct/omni/plugin/sekreto files are never edited.
>
> **Setup.** Continue on `claude/cplusplus-0-wip-fixes`, in a worktree of
> your own. The branch starts at `7a340bf8`. Its commit `db502fc9` finished
> part A for the metrics feature. Its commit `48ac691f` is work in progress on
> the rest, saved when the first agent was stopped and never verified: read
> its diff against this brief before going on, and trust nothing in it until
> it is tested.
>
> - Do not push, open pull requests, comment on GitHub or publish.
> - Do not touch the repository's main checkout or any other worktree.
> - Commit messages are plain descriptive English. They name no tool or
>   model, and no tracking or planning repository. End each one with the
>   attribution lines the session's instructions give.
>
> Two other changes will be merged with yours: R3
> (`claude/cplusplus-0-r3-cpp`) restructures the cpp target's utilities into
> a static library with one source per utility, and R4 adds an hmac feature.
> Keep your cpp edits small and local.
>
> - Run targeted tests, for example `node --enable-source-maps --test
>   --test-name-pattern="..." dist-test/<file>.test.js`.
> - Run the generatedcompile lanes only for what you touch, one batch at a
>   time. The whole suite runs once, at integration.
> - Check toolchains with `command -v` (AGENTS.md has the loop) before saying
>   a target cannot be verified. Where a toolchain is missing, say so
>   explicitly; a structural check does not stand in for a build.
>
> **A. The metrics sink loses any operation whose name contains a sensitive
> word.** Every target's metrics feature hands its whole counter table to the
> sink through clean. In ts (`ts/project/.sdk/tm/ts/src/feature/metrics/MetricsFeature.ts`)
> the call is `sink(ctx.utility.clean(ctx, m))`, where `m` is `{ total:
> {count, ok, err, totalMs, maxMs}, ops: { '<entity>.<op>': {...} } }`. clean
> masks every value under a key whose name CONTAINS a sensitive word; the
> default list includes key, secret and token.
>
> - What happened: an SDK with entity `api_key_scope` gave the sink
>   `{"ops":{"api_key_scope.list":"[redacted]", ...}}`.
> - Effect: the shared feature-corpus case "the sink is called once per
>   operation, with the counters so far" failed in all eight corpus lanes for
>   that SDK.
> - Repro in ts/js: `new SDK({apikey, secret, system:{fetch},
>   feature:{metrics:{active:true, sink}}})`, then `await
>   client.ApiKeyScope().list()`.
>
> Fix it in every target with a metrics feature: ts, js, go, py, rb, php,
> perl, java, csharp, kotlin, scala, swift, lua, rust, c, cpp, zig, clojure,
> elixir, ocaml. Locate each one.
>
> - Keep emitting a cleaned record (ADR-003). `ts/test/cleancoverage.test.ts`
>   scans for the call.
> - Operation names must not act as key names. For example, clean each
>   bucket, then assemble the record with the operation names as keys.
> - Fix the class, not the instance. Sweep the other features for the same
>   shape: a table keyed by an operation, entity, actor or other name, handed
>   to a sink, log or record through clean. The cost feature's `actors` and
>   `ops` tables are the first suspects; also check audit, telemetry,
>   clienttrack, ratelimit and debug. Fix each one the same way.
> - Pin it in sdkgen's own suite, with a test that would have failed: an
>   operation or actor name containing key, token or secret reaches the sink
>   with its counters. Pin it in each target's generated feature tests
>   wherever a metrics or cost test exists.
>
> **B. Activating a feature the SDK does not generate crashes construction.**
> The crash is `TypeError: fc is not a constructor`, from ts/js
> `Config.makeFeature` (`ts/project/.sdk/src/cmp/{ts,js}/fragment/Config.fragment.*`).
> One way to reach it: the construction-time credential exemption for
> `feature.secrets.active`, on an SDK generated without the secrets feature.
> Make construction fail with a clear SDK error instead, in the style of the
> existing `server_unknown` refusal (find how makeOptions raises it in each
> target).
>
> - Code `feature_unknown`. The message names the feature and the features
>   this SDK does generate.
> - Only an ACTIVE feature is refused. An inactive entry for a feature the
>   SDK lacks stays harmless.
> - First survey what all 20 targets do today, then bring every target to the
>   ts behaviour. Where a target genuinely cannot match, comment the
>   divergence.
> - Pin it in sdkgen's own tests, and in each target's generated construction
>   tests where they exist (look for the tests that pin `server_unknown` or
>   `auth_required`).
>
> **C. The scala typed model drops a field named `type`.**
> `ts/project/.sdk/src/cmp/scala/EntityTypes_scala.ts` (`scalaIdent`) treats
> a Scala keyword as "no legal Scala identifier". A keyword in backticks is
> legal.
>
> - Emit backticked keywords instead of dropping the field.
> - Check every other `EntityTypes_<lang>` emitter for the same drop.
> - Verify with a Scala compiler where one is present. If none is, say so.
>
> **D. Generated-test noise.**
>
> - rust: entity tests warn that `LIVE_STRICT` is never used (seven tests in
>   the dry-run SDK). Make the constant used, or scoped so the warning goes
>   away.
> - php: basic-flow tests are reported "risky" (no assertions) when every
>   step of the flow is switched off in the model. Make such a flow say so
>   the way the ts flow test does in the same situation; find what ts does
>   (most likely a skip with a reason) and mirror it.
> - Check the other targets for the same case.
>
> **Report at the end:** the branch name and its commit list; per defect,
> what changed in each target; what you verified, with which toolchain, and
> the exact pass lines; what you could not verify, and why; any decision a
> reviewer should look at.

## B. Brief: porting HMAC to the other 18 targets (#567)

Give one agent the common part followed by one group section. Groups 1 and 2
can run together. Group 3 waits for R3, because R3 splits cpp's utilities.

### Common part

> You are porting HMAC request signing from sdkgen's ts and js targets to
> more targets. This is part of delivery `cplusplus-0`, task `r4-hmac`.
>
> **Where and what.**
>
> - Work only in your own git worktree, made from
>   `claude/cplusplus-0-r4-base` once the finished fix round has been merged
>   into it, on the branch named under "Your group" below. Commit there;
>   never push, and never touch another branch or another worktree. Use
>   Node 24 or later; `node --version` says which one you have.
> - Read `AGENTS.md` (`CLAUDE.md` is the same file) in full before you
>   change anything, then `ADR.md`. ADR-007 matters most here: the ts target
>   is the archetype, so files, function names, flow and data structures
>   follow ts as closely as each language naturally allows. Read
>   `COMMENT-POLICY.md` too: comments are sparse and terse.
> - The reference implementation is the ts and js work in commits
>   `2bc8d91f`, `5c241d78`, `3f8b69b3` and `7c7b7c64`. Read `git show` of
>   each in full. The base branch already has them merged over the
>   release's other fixes, so start from it as it is. Also read the design
>   note `docs/design/payconex-hmac.md`, and its rulings table (H1 to H5)
>   especially.
>
> **What to port, per target.** Mirror, in each of your targets, everything
> the ts/js commits do for their own target:
>
> 1. **Scheme choice in makeOptions** (ts `authScheme` in
>    `tm/ts/src/utility/MakeOptionsUtility.ts`): the caller's `auth.scheme`
>    names a declared scheme, or a kind (`basic`, `key`, `hmac`) exactly one
>    scheme has. Otherwise the named server's scheme applies, then the
>    default server's when no `base` is given, then the primary scheme. The
>    errors are `scheme_unknown` (listing the names), `scheme_ambiguous`
>    (naming the schemes that share the kind) and `scheme_placement`, plus
>    `hmac_inactive` for a signing scheme whose feature is off, outside test
>    mode. Each error is cleaned like every other error. The chosen scheme's
>    credential list drives the existing `auth_required` refusal.
> 2. **The config's `schemes` list** where the target's `Config_<lang>`
>    component emits config (ts: `Config_ts.ts`, from `configScheme` in
>    `ts/src/utility.ts`), and **PrepareAuth** choosing by the resolved
>    scheme (ts: `PrepareAuth_ts.ts`).
> 3. **The `hmac` feature** (ts: `tm/ts/src/feature/hmac/HmacFeature.ts`)
>    in the target's own feature location (`helpers/featureSource.ts`
>    explains where that is per language). It runs in the `sign` transport
>    role, innermost, next to the base transport. It builds the header from
>    the compiled `value`/`sign` part lists (literal and token parts:
>    `method`, `path`, `query`, `host`, `contenttype`, `nonce`, `timestamp`,
>    `bodyhash`, `id`, `signature`). It reads the key as `utf8`, `hex` or
>    `base64`, outputs `hex`, `base64` or `base64url`, and signs the time as
>    `unix`, `unixms` or `iso`, over `path` or `path+query`. The nonce takes
>    `bytes` and an `output`, and the body digest has its own digest and
>    output. It refuses a stream or multipart body before sending, naming
>    it. The test-mode seam takes plain-data `system.now` and `system.nonce`,
>    read in test mode only. Each attempt is signed afresh, on a copy of the
>    request that no diagnostic reads. The secret is registered with
>    `clean`, and the signature never reaches a log, error or debug record.
> 4. **The target model**: add `sign: true` to `provides` in
>    `ts/project/.sdk/model/target/<t>.aontu`, as ts and js do, so the
>    feature applies.
> 5. **Tests**: the feature's own suite, mirroring
>    `tm/ts/test/feature/hmac/Hmac.test.ts` test for test (the vendor example
>    GET and POST, the RFC 4231 test case 2 vector, a fresh signature per
>    retry, the idempotency key kept, a cache hit unsigned, the stream
>    refused, the seam read only in test mode, a test client without
>    credentials sent unsigned, the live refusal without the feature, and no
>    credential or signature in any diagnostic). Also whatever the target's
>    `TestClean_<lang>` sweep needs, as `TestClean_ts.ts` gained.
>    `ts/test/hmacvectors.ts` holds the shared vectors.
> 6. **The generator's own guards**: `ts/test/featuremodel.test.ts`,
>    `feature.test.ts`, `generatedcompile.test.ts` (the hmac lanes),
>    `cleancoverage.test.ts`, the naming guards in `ts/src/helpers/naming.ts`
>    (a new top-level declaration must be registered where a guard asks), and
>    `ts/test/golden/add-output.txt`. Extend each that the ts/js commits
>    extended, for your targets.
>
> **Digest primitives (design note section 2, ruling H5).** Use the standard
> library where it has HMAC-SHA256 and SHA-512. In rust, c, cpp, swift,
> ocaml and lua, use sekreto's vendored crypto module (`aws/crypto.rs`,
> `sha256.c`, `Crypto.hpp`, `Crypto.swift`, `crypto.ml`, `crypto.lua`),
> placed beside the signer by a second route in `ts/vendor/routes.json` and
> `make vendor` at the existing shared tag. Never edit a vendored file, and
> never write a digest by hand. Those six modules have SHA-256 only, so
> ruling H5 applies to them: generation warns about a `sha512` scheme, and
> the client refuses such a scheme at construction with a clear, cleaned
> error that names the digest and says this SDK's language does not carry it
> yet.
>
> **Verify on the real toolchain.** Run the `command -v` loop in AGENTS.md
> ("Verify on the real toolchain") first. Never assume a compiler is present
> or absent. For every target whose toolchain is present, generate an SDK
> with the feature, build it and run its suites. The generatedcompile lanes
> for your targets do exactly that, and must print their `ran N of M` / pass
> lines. For a target whose toolchain is absent, say so plainly in your
> report rather than letting a structural check stand in. Do not install
> toolchains. `cd ts && npm run build && npm test` must pass, or show only
> failures you prove happen on the base too. Run `make comments` and
> `python3 tools/check_prose.py` if you touch documentation. Where the
> machine's cores are shared with other agents, run the lanes for your
> targets rather than the whole matrix at once, and keep `npm test` to one
> run at the end.
>
> **Rules.**
>
> - Never mention or link the delivery's progress records anywhere in the
>   repository: no tracker, planning repository or tool name in code,
>   comments, commit messages or anything else. Commit messages describe the
>   change plainly and end with the attribution lines the session's
>   instructions give.
> - No model identifiers anywhere in the repository.
> - Report status at least every few minutes while long work runs, with a
>   percentage where one can be computed (targets done of targets total).
> - Stop and ask through your final report only if a ruling is genuinely
>   needed. Otherwise decide by ADR-007 and the design note, and list the
>   decisions in your report.
>
> **Your report.** Give the branch name and its commits, and per target:
> what was ported, the toolchain version used, and the lane and suite
> results, with counts. List the decisions you made and anything left
> undone. Keep it under 600 words.

### Group 1: go, py, rb, php, perl, java

> **Your group: go, py, rb, php, perl, java.** A worktree and branch of your
> own, for example `r4b-g1`.
>
> These six have feature corpus runners (`test/feature/Corpus.test.*` or the
> language's equivalent; `CORPUS_LANES` in `ts/test/generatedcompile.test.ts`
> lists them). Port the corpus grammar the ts runner gained in `2bc8d91f`:
>
> - a case's `options`: client options set beside its features;
> - a `direct` step: a raw `client.direct()` request that fails unless it
>   answers 2xx;
> - expected requests naming `headers` (matched in any case, `null` where a
>   header must be absent) and `body` (the text sent);
> - `#HMAC`: the name of a declared scheme that signs or, with the case's
>   `format`, one that signs with exactly that compiled format. A case using
>   it skips, by name, on an SDK with none.
>
> Each lane must then print the `feature.hmac: ran N of M case(s)` line, as
> ts and js do. The base also carries the fix round's inert line, for a
> section whose every case needs a feature the SDK lacks, and its
> `feature_unknown` refusal in `makeOptions`; keep both working.
>
> All six have HMAC-SHA256 and SHA-512 in the standard library: go
> `crypto/hmac`, py `hmac` and `hashlib`, rb `OpenSSL::HMAC`, php
> `hash_hmac`, perl `Digest::SHA`, java `javax.crypto.Mac`. Use them.

### Group 2: kotlin, scala, clojure, csharp, elixir, zig

> **Your group: kotlin, scala, clojure, csharp, elixir, zig.** A worktree and
> branch of your own, for example `r4b-g2`.
>
> None of these has a feature corpus runner yet. The feature's own suite in
> each, and the generated-compile lanes that build and run it, are the
> proof. Each has HMAC-SHA256 and SHA-512 in its standard library: the JVM's
> `javax.crypto.Mac` for kotlin, scala and clojure;
> `System.Security.Cryptography` for csharp; `:crypto.mac/4` for elixir;
> `std.crypto.auth.hmac` for zig. Use them.
>
> Several of these toolchains may be absent where you run, so check. For a
> target without one, write each file to the pattern of the closest sibling
> you can compile, and say in your report exactly what was never compiled:
> only the nightly will compile it. zig, scala and clojure cannot trim
> features (`feature: { trim: false }` in their target models), so the
> feature must compile in every SDK of theirs, whether or not a project
> activates it. The base carries the fix round's `feature_unknown` refusal in
> `makeOptions`; keep it working beside the scheme logic.

### Group 3: rust, c, cpp, swift, ocaml, lua

> **Your group: rust, c, cpp, swift, ocaml, lua.** A worktree and branch of
> your own, for example `r4b-g3`. Start only once R3
> (`claude/cplusplus-0-r3-cpp`) is merged into the base: cpp's utilities are
> split there, one source per utility, and the signer follows that layout.
>
> None of these has HMAC in its standard library. Use sekreto's vendored
> crypto module in each, as the design note's section 2 names them, placed
> beside the signer by a second route in `ts/vendor/routes.json` and `make
> vendor` at the existing shared tag. Never edit a vendored file, and never
> write a digest by hand.
>
> Ruling H5 applies to all six, whose modules have SHA-256 only. Declare in
> each target's model which digests its signer has. Have the generator warn
> once per run for each active target that lacks a digest a declared scheme
> needs, beside `warnUngeneratedOps`. Have the client refuse such a scheme
> at construction with a clear, cleaned error that names the digest and says
> this SDK's language does not carry it yet. Pin both in sdkgen's own suite.
>
> rust, c, cpp and ocaml carry options in a closed value union, so their
> seam is the plain-data `system.now` and `system.nonce` of ruling H4, not a
> function.

## C. Drafted replies to the SDK's issues

Post each on voxgig-sdk/bluefin-payconex-sdk once 4.58.0 is on npm. Each
ends with the footer the session's instructions give. The note on the
language pack follows the maintainer's ruling; SDK#12 has none because
pino concerned only ts and js.

### SDK#6

````markdown
The generator fix for this is released in `@voxgig/sdkgen` 4.58.0 (voxgig/sdkgen#562). A create or update body now accepts each field under its API name (`cardSettings`) or its canonical name (`card_setting`), and passes through fields the model does not declare instead of dropping them. Validation, when the `validate` feature is on, reads the body the same way.

`googlePaySettings` and `savePaymentOption` are not in this API's own definition, so they are passed through as undeclared fields rather than mapped.

This SDK receives the fix when it is regenerated on 4.58.0 or later. That regeneration is planned once the remaining fixes are released, and this issue will be updated then.

The dart, haskell and lean SDKs come from a separate package, `@voxgig/sdkgen-langpack` 0.3.0, which does not carry this fix yet. The regeneration keeps that version, so those three will not have it until the package is updated.

---
_Generated by [Claude Code](https://claude.ai/code)_
````

### SDK#7

The merge of #579 closes voxgig/sdkgen#365. Before posting, check
voxgig/sdkgen-langpack#45 for the state of the dart and haskell READMEs, and
add the language pack's note if they still show TypeScript.

````markdown
voxgig/sdkgen#365 is closed by `@voxgig/sdkgen` 4.58.0. The generator already writes the Error handling and Entity state sections in each target's own language; this SDK was generated with 4.34 and still shows the older text. The generator's text guard now also flags TypeScript code under another language's tag, so the mix-up cannot return unnoticed.

This SDK receives the change when it is regenerated on 4.58.0 or later. That regeneration is planned once the remaining fixes are released, and this issue will be updated then.

---
_Generated by [Claude Code](https://claude.ai/code)_
````

### SDK#8

````markdown
Released in `@voxgig/sdkgen` 4.58.0 (voxgig/sdkgen#565). When the API's scheme needs a static credential, the constructor now throws an error with the code `auth_required`, naming the missing options, before any request is sent. For this API's HTTP Basic scheme those are `apikey` and `secret`.

`auth: null` still constructs a client without a credential, for one that calls only endpoints needing none. A client in test mode also constructs. So does one with the `secrets` feature active, in an SDK generated with that feature; this SDK is not.

This SDK receives the change when it is regenerated on 4.58.0 or later. That regeneration is planned once the remaining fixes are released, and this issue will be updated then.

The dart, haskell and lean SDKs come from a separate package, `@voxgig/sdkgen-langpack` 0.3.0, which does not carry this change yet. The regeneration keeps that version, so those three will not have it until the package is updated.

---
_Generated by [Claude Code](https://claude.ai/code)_
````

*Note, 2026-12-08.* This draft names 4.58.0, and states the refusal for
any API whose scheme needs a static credential. It shipped in 4.61.0, and
from 4.63.0 it is opt-in per project (R28 of
`docs/design/sdk-options-plan.md`): this SDK keeps it because its project
model sets `main: kit: config: auth: required: true`. A reply posted from
here on says both.

### SDK#9

````markdown
Two of the three items are released in `@voxgig/sdkgen` 4.58.0:

- voxgig/sdkgen#566: `server: 'cert'` chooses a server by name, and an unknown name fails with the code `server_unknown`, listing the names. A `base` given beside it still wins. The names come from the project's model. This API's definition declares only the production server, so the regeneration will name `prod` and `cert` in the SDK project's apidef guide, which `@voxgig/apidef` 8.37.0 reads.
- voxgig/sdkgen#568: each generated `REFERENCE.md` has a Client options table, listing every option with its type, default and meaning.

HMAC request signing (voxgig/sdkgen#567) is under way for a later release.

This SDK receives the changes when it is regenerated on 4.58.0 or later. That regeneration is planned once the remaining fixes are released, and this issue will be updated then.

The dart, haskell and lean SDKs come from a separate package, `@voxgig/sdkgen-langpack` 0.3.0, which does not carry these changes yet. The regeneration keeps that version, so those three will not have them until the package is updated.

---
_Generated by [Claude Code](https://claude.ai/code)_
````

### SDK#10

If the fix round has been released by the time this is posted, replace the
last sentence of the third paragraph with the release that carries #586.

````markdown
Released in `@voxgig/sdkgen` 4.58.0 (voxgig/sdkgen#564). The `params` client option holds default path and query parameters, keyed by the parameter's name in the model (`account_id`) or in the API definition (`accountId`):

```javascript
const client = new BluefinPayconexSDK({
  apikey: API_KEY_ID,
  secret: API_KEY_SECRET,
  params: { account_id: ACCOUNT_ID },
})

const result = await client.TransactionDetail().load({ transaction_id: '000000101726' })
```

A value given on the call, or held in the entity's match or data, takes precedence. A default is used only for a parameter the operation declares, and is never put in a request body. `client.direct()` fills a path placeholder from it; its query string is still the call's own. In 4.58.0, `direct()` finds the default only under the placeholder's own name, so `{accountId}` needs `params: { accountId }`; reading either name there follows in voxgig/sdkgen#586.

This SDK receives the change when it is regenerated on 4.58.0 or later. That regeneration is planned once the remaining fixes are released, and this issue will be updated then.

The dart, haskell and lean SDKs come from a separate package, `@voxgig/sdkgen-langpack` 0.3.0, which does not carry this change yet. The regeneration keeps that version, so those three will not have it until the package is updated.

---
_Generated by [Claude Code](https://claude.ai/code)_
````

### SDK#11

````markdown
The generator fix for this is released in `@voxgig/sdkgen` 4.58.0 (voxgig/sdkgen#563). A create on a nested route now takes its path parameter from the entity's match as well as from the request data, so `client.Iframe({ account_id }).create(data)` and `create({ account_id, ...data })` both work. The parameter is kept out of the body either way. The cause was the same in every target: the entity accessor's argument never reached the entity's match. Each target's generated reference now says that the accessor's argument starts the entity's match, such as a parent path parameter.

This SDK receives the fix when it is regenerated on 4.58.0 or later. That regeneration is planned once the remaining fixes are released, and this issue will be updated then.

The dart, haskell and lean SDKs come from a separate package, `@voxgig/sdkgen-langpack` 0.3.0, which does not carry this fix yet. The regeneration keeps that version, so those three will not have it until the package is updated.

---
_Generated by [Claude Code](https://claude.ai/code)_
````

### SDK#12

````markdown
The generator fix for this is released in `@voxgig/sdkgen` 4.58.0 (voxgig/sdkgen#561). The ts and js SDKs no longer use `pino` or `pino-pretty`. The `log` feature writes structured records with no external dependency, and an SDK installed alone now loads and passes its own tests. A guard in the generator's suite fails if a generated ts or js SDK names `pino` again.

This SDK receives the fix when it is regenerated on 4.58.0 or later. That regeneration is planned once the remaining fixes are released, and this issue will be updated then.

---
_Generated by [Claude Code](https://claude.ai/code)_
````

### SDK#13

````markdown
Released in `@voxgig/sdkgen` 4.58.0 (voxgig/sdkgen#570). The `debug` feature has a `trace` option, off by default:

```javascript
const client = new BluefinPayconexSDK({
  apikey: API_KEY_ID,
  secret: API_KEY_SECRET,
  feature: { debug: { active: true, trace: true } },
})
```

With it on, each debug entry records a summary of the call's context at `PrePoint`, the spec at `PreRequest` and the fetch definition at `PreResponse`. Each is cleaned like the rest of the entry, so credentials are masked. The fetch definition carries the URL, method, headers and the body's size, but not the serialised body, in which a field cannot be masked by name. As ruled on earlier, this is a runtime switch rather than a compile-time flag.

This SDK receives the change when it is regenerated on 4.58.0 or later. That regeneration is planned once the remaining fixes are released, and this issue will be updated then.

The dart, haskell and lean SDKs come from a separate package, `@voxgig/sdkgen-langpack` 0.3.0, which does not carry this change yet. The regeneration keeps that version, so those three will not have it until the package is updated.

---
_Generated by [Claude Code](https://claude.ai/code)_
````
