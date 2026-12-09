# Auth shapes — four real API definitions

Four OpenAPI definitions, one per way an API can treat its credential, used by
`test/authshape.test.ts` and nothing else. Each is the public definition the
SDK fleet is built from, as published in the matching `voxgig-sdk/<slug>-sdk`
repository on GitHub, unchanged except that `no-scheme.random-fox.json` leaves
out the name in its `info.contact`:

| File | Repository | What the definition says about the credential |
| --- | --- | --- |
| `no-scheme.random-fox.json` | `voxgig-sdk/random-fox-sdk` | It declares no security scheme. |
| `optional-key.agifyio.json` | `voxgig-sdk/agifyio-sdk` | An API key in the query, which no operation requires. |
| `mixed.ip-intelligence.json` | `voxgig-sdk/ip-intelligence-sdk` | An API key: one operation is open, one requires it. |
| `all-required.hq-live-sports.json` | `voxgig-sdk/hq-live-sports-sdk` | A bearer token, required globally. |

They must stay real definitions. Do not trim, edit or hand-write one to suit
a test: the point of the suite is that a definition as an API publishes it
goes through apidef, the facts and generation, and the client it yields is
created without a credential and sends none, unless the project requires
one. A shape these four do not cover gets another real definition beside
them, with a row here naming where it came from.
