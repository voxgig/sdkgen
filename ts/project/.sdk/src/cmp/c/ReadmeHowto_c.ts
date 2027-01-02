
import {
  cmp, Content, envName, pickExampleEntity, targetFeatures, cdTarget, directRoute,
  entityListVar, fact, stringLiteral, clientPairs, optionPath, credentialIds,
  ReadmeHowtoGraphql, graphqlApi,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cIdent, cOptions, testExample } from './utility_c'

import { LANG, cEntityName } from './Language_c'

const lit = (text: any): string => stringLiteral(LANG, String(text))



// What the SDK's own transport does, which is what a reader needs before
// deciding to replace it.
function transportText(model: any, target: any): string {
  const env = envName(model)
  const { proxy, binary } = targetFeatures(model, target)
  // Each option named where the model sets it.
  const fetch = optionPath(model, 'system.fetch')
  const pin = optionPath(model, 'tls.fingerprint')
  const ca = optionPath(model, 'tls.ca')
  const parent = (path: string | null): string => null == path ? '' : path.replace(/\.?[^.]*$/, '')
  const group = '' !== parent(pin) && parent(pin) === parent(ca) ? parent(pin) : ''
  const trust = null == pin && null == ca ? '' : ` ${'' === group ? 'Client options change'
    : 'The \`' + group + '\` client option changes'} what is
trusted, for a local service with a self-signed certificate:
${null == pin ? '' : `
- \`${pin}\` is the SHA-256 fingerprint of the one certificate to
  trust in place of any store, bare or colon-paired.
  \`openssl x509 -noout -fingerprint -sha256 -in cert.pem\` prints it, and the
  host name is still checked against that certificate.`}${null == ca ? '' : `
- \`${ca}\` is PEM text, the only authority trusted; with a fingerprint
  beside it, both must hold.`}

That holds at the API's own origins. The system's trust store verifies any
other, such as a file store that a redirect leads to.

Where ${'' === group ? 'these options set' : 'the option sets'} neither, two environment variables do:`
  return `On a POSIX system the SDK sends each request itself: HTTP/1.1 on a
socket, one request per connection. It reads a response framed by
\`Content-Length\`, by chunks or by the connection closing, gives up on an
exchange 30 seconds after it starts to connect, refuses a response larger
than 32 MiB, and follows no redirect. Looking up the host comes before those
30 seconds, and is bounded by the system resolver alone.${binary ? `
A file that moves through a handle has the limits of the \`binary\` feature in
place of both bounds.` : ''} A failure to
connect, send or read is a \`fetch_transport\` error. On Windows there is no
default transport, and a request fails with \`fetch_no_transport\`${null == fetch ? '.' : `:
supply \`options.${fetch}\`, described next.`}

\`https://\` binds the platform's OpenSSL: \`make\` uses it wherever its headers
are installed (\`make TLS=openssl\` insists on it), and a program linking
\`libsdk.a\` links what \`make -s ldlibs\` prints. The server's certificate is
verified against the system's trust store and its name against the host, and
nothing turns that off. A build made with \`TLS=none\` links no TLS library and
refuses every \`https://\` request with \`fetch_no_transport\`.${'' === trust ? `

Two environment variables change what is trusted:` : trust}
\`${env}_CA_BUNDLE\` names a PEM file of roots added to the system's, and
\`${env}_TLS_PIN\` is a fingerprint${null == pin ? '' : `, as \`${pin}\` is`}.
${proxy ? `
With the \`proxy\` feature, a request goes through its \`http://\` proxy, and an
\`https://\` request through a \`CONNECT\` tunnel to it.
` : ''}`
}


const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)

  // The options a required credential needs, read as the quick start reads them.
  const ENVVAR = fact(model.main[KIT], 'env')
  const required: string[] = fact(model.main[KIT], 'auth').credential
  const [credId, secretId] = credentialIds(model)
  const credential: [string, any][] = [[credId, ENVVAR.apikey], [secretId, ENVVAR.secret]]
    .filter(([id]) => null != id && required.includes(optionPath(model, id) as string))
    .map(([id, env]) => [id, `v_str(getenv("${env}"))`])
  const fetchClient = cOptions(clientPairs(model, target, LANG, [...credential,
    ['base', 'v_str("http://localhost:8080")'], ['system.fetch', 'vfn(mock_fetch, NULL)']]))
  const baseClient = cOptions(clientPairs(model, target, LANG, [...credential,
    ['base', 'v_str("http://localhost:8080")']]))

  const ident = cIdent(model)
  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const evar = exampleEntity ? cEntityName(exampleEntity.name) : 'entity'
  const acc = `${ident}_${evar}`
  const test = testExample(model, exampleEntity, primaryOp)

  // The op-driven test-mode line. A direct()-only SDK shows a direct() call.
  const testModeExample = 'list' === primaryOp
    ? `// list returns one entity per mock record, and sets *err on failure.
Entity* ${evar} = ${acc}(client, NULL);
Entity** ${entityListVar(evar, LANG)} = ${evar}->vt->list(${evar}, ${test.arg}, NULL, &err);
// ${entityListVar(evar, LANG)}[i]->vt->data(${entityListVar(evar, LANG)}[i], NULL) is a mock record`
    : primaryOp
    ? `// Entity ops return the entity and set *err on failure.
Entity* ${evar} = ${acc}(client, NULL);
Entity* result = ${evar}->vt->${primaryOp}(${evar}, ${test.arg}, NULL, &err);
// result->vt->data(result, NULL) is the mock response record`
    : `voxgig_value* result = sdk_direct(client, cmap(2,
    "path", v_str("/api/resource"),
    "method", v_str("GET")), &err);
printf("%s\\n", voxgig_to_json(result));`

  if (graphqlApi(model)) {
    ReadmeHowtoGraphql({ target })
  }
  else {
    Content(`### Make a direct HTTP request

For endpoints not covered by entity operations:

\`\`\`c
PNError* err = NULL;
voxgig_value* result = sdk_direct(client, cmap(3,
    "path", v_str(${lit(dx.path)}),
    "method", v_str("${dx.method}"),
    "params", cmap(1, ${lit(dx.param)}, v_str("example"))), &err);

if (voxgig_as_bool(getp(result, "ok"))) {
    printf("%lld\\n", (long long)to_int(getp(result, "status")));  // 200
    printf("%s\\n", voxgig_to_json(getp(result, "data")));         // response body
} else {
    // A non-2xx response carries its status and its data, the error body. A
    // request that got no answer carries err.
    printf("%lld %s\\n", (long long)to_int(getp(result, "status")),
        voxgig_to_json(getp(result, "err")));
}
\`\`\`

\`sdk_direct()\` never sets \`*err\` for a non-2xx response — it always returns
a result map you branch on via \`getp(result, "ok")\`.

### Prepare a request without sending it

\`\`\`c
PNError* err = NULL;
voxgig_value* fetchdef = sdk_prepare(client, cmap(3,
    "path", v_str(${lit(dx.path)}),
    "method", v_str("${dx.method}"),
    "params", cmap(1, ${lit(dx.param)}, v_str("example"))), &err);

printf("%s\\n", get_str(fetchdef, "url"));
printf("%s\\n", get_str(fetchdef, "method"));
printf("%s\\n", voxgig_to_json(getp(fetchdef, "headers")));
\`\`\`

`)
  }

  Content(`### Use test mode

Create a mock client for unit testing — no server required${test.seeded ? `. Seed fixture
data via the \`entity\` option so offline calls resolve without a live server` : ''}:

\`\`\`c
${model.const.Name}SDK* client = ${test.client};
PNError* err = NULL;

${testModeExample}
\`\`\`

### Send requests over HTTP and HTTPS

${transportText(model, target)}

${null == optionPath(model, 'system.fetch') ? '' : `### Use a custom fetch function

Replace the HTTP transport with your own function (the same shape the test
transport uses):

\`\`\`c
static voxgig_value* mock_fetch(void* ud, voxgig_value* args) {
    (void)ud; (void)args;
    return cmap(4,
        "status", v_num(200),
        "statusText", v_str("OK"),
        "headers", v_map(),
        "json", json_thunk(cmap(1, "id", v_str("mock01"))));
}

PNError* err = NULL;
${model.const.Name}SDK* client = ${ident}_sdk_new(${fetchClient}, &err);
if (NULL == client) fprintf(stderr, "%s\\n", err->msg);
\`\`\`

`}### Point at a different server

Override the base URL to reach a local or staging server:

\`\`\`c
PNError* err = NULL;
${model.const.Name}SDK* client = ${ident}_sdk_new(${baseClient}, &err);
if (NULL == client) fprintf(stderr, "%s\\n", err->msg);
\`\`\`

### Run the test suite

The generated suite runs offline, against the mock transport. This SDK
has no live tests.

\`\`\`bash
${cdTarget(target)}make test
\`\`\`

`)

})


export {
  ReadmeHowto
}
