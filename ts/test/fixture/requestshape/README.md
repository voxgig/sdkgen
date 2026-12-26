# Request shapes: one reduced API definition

`requests.json` is a hand-reduced OpenAPI definition holding the requests whose
types the record alone cannot give, and `guide.aontu` the lines a project's own
guide adds to it. `test/requestshape.test.ts` and the request lanes of
`test/generatedcompile.test.ts` take the two through apidef, the facts and
generation, as a project's build does.

| Operation | What its request holds |
| --- | --- |
| `Item` create | A multipart body, answered by another shape |
| `Item` list | Arguments whose declared names are no identifiers, a word a language reserves, or one word in two spellings |
| `Transcript` create | Multipart parts whose names are not identifiers, two of them files |
| `Order` create | A form body beside an answer that requires more |
| `Snapshot` create, `Session` create | A raw body, and no body: neither has a name to type |
| `Poster` create, `Poster` update | A multipart part that takes a file, under a name that another create's JSON takes a text under |
| `Photo` load, `Photo` update | A file, read and written through its handle, whose two routes require a header |
| `Trace` list, `SpanQuery` load, `ThreadIssueSummary` list | A JSON body sent by a read |
| `Thing` | A header, a cookie, a header parameter that is the credential, and an action beside a plain route that requires a header |
| `Job` create, `Job` load | Actions beside a plain route that requires more than they take |

Reduce a new shape to the operation that has it, and add its row.
