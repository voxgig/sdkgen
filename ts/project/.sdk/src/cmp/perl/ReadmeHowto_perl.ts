
import { cmp, Content, isAuthActive, canonScalarKey, entityIdField, pickExampleEntity, requiredItems, matchExampleItems, requestExampleItems, envLocalAt, cdTarget, fact, directRoute, stringLiteral, credentialIds, optionPairs, optionPath } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { perlObject, perlStringLiteral } from './utility_perl'

import { LANG } from './Language_perl'

const lit = (text: any): string => stringLiteral(LANG, String(text))



// A type-correct Perl literal for a field's canonical type.
function perlLit(type: any): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'undef'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return '1'
  if ('ARRAY' === k) return '[]'
  if ('OBJECT' === k) return '{}'
  return "'example'"
}


const ReadmeHowto = cmp(function ReadmeHowto(props: any) {
  const { target, ctx$: { model } } = props
  const dx = directRoute(model)

  const ENVVAR = fact(model.main[KIT], 'env')
  // The options a required credential needs, read as the quick start reads them.
  const required: string[] = fact(model.main[KIT], 'auth').credential
  const [credId, secretId] = credentialIds(model)
  const credential: [string, any][] = [[credId, ENVVAR.apikey], [secretId, ENVVAR.secret]]
    .filter(([id]) => null != id && required.includes(optionPath(model, id) as string))
    .map(([id, env]) => [id, `$ENV{'${env}'}`])
  // One option per line, a nested block on its key's line.
  const fetchClient = `${model.const.Name}SDK->new({` + optionPairs(model, [...credential,
    ['base', "'http://localhost:8080'"], ['system.fetch', '$mock_fetch']])
    .map(([k, v]) => '\n    ' + perlStringLiteral(k) + ' => ' + (Array.isArray(v) ? perlObject(v) : v) + ',')
    .join('') + '\n})'

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op). primaryOp is null only
  // when NO entity exposes any op (a direct()-only SDK).
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const eName = exampleEntity ? nom(exampleEntity, 'Name') : 'Entity'
  const eVar = eName.toLowerCase()
  // Model-driven id key: null when the entity has no id-like field, so a
  // match op takes no argument.
  const idF = exampleEntity ? entityIdField(exampleEntity) : null
  const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp
  let testArg = ''
  if (exampleEntity && isMatchOp) {
    const items = matchExampleItems(exampleEntity, primaryOp, idF)
      .sort((a: any, b: any) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
    testArg = 0 < items.length
      ? `{ ${items.map((it: any) => `${perlStringLiteral(it.name)} => ${it.name === idF ? "'test01'" : perlLit(it.type)}`).join(', ')} }`
      : ''
  } else if (exampleEntity && 'list' === primaryOp && 0 < requiredItems(exampleEntity, 'list').length) {
    const chosen = requiredItems(exampleEntity, 'list')
    testArg = `{ ${chosen.map((it: any) => `${perlStringLiteral(it.name)} => ${perlLit(it.type)}`).join(', ')} }`
  } else if (exampleEntity && ('create' === primaryOp || 'update' === primaryOp || 'patch' === primaryOp)) {
    const items = requestExampleItems(exampleEntity, primaryOp)
      .filter((it: any) => it.name !== idF && it.name !== 'id')
    const required = items.filter((it: any) => !it.optional)
    const chosen = required.length ? required : items.slice(0, 3)
    testArg = 0 === chosen.length ? '{}' :
      `{ ${chosen.map((it: any) => `${perlStringLiteral(it.name)} => ${perlLit(it.type)}`).join(', ')} }`
  }

  // The op-driven test-mode line, shown only when the SDK has an entity op.
  // A direct()-only SDK (no ops anywhere) shows a direct() call instead.
  const testModeExample = primaryOp
    ? `# Entity ops return the entity${'list' === primaryOp ? ', and list one per record' : ''}; they die on error.
my $${eVar} = $client->${eName}->${primaryOp}(${testArg});
# data_get on an entity reads its mock response record`
    : `my $result = $client->direct({ 'path' => '/api/resource', 'method' => 'GET' });
print $result->{ok}, "\\n";`

  const apikeyEnvLine = isAuthActive(model)
    ? `\n${ENVVAR.apikey}=<your-key>${fact(model.main[KIT], 'auth').secret ? `\n${ENVVAR.secret}=<your-secret>` : ''}`
    : ''
  const serverEnvLine = fact(model.main[KIT], 'server').filter((v: any) => v.required)
    .map((v: any) => `\n${ENVVAR.server[v.name]}=<${v.name}>`).join('')
  const defaulted = fact(model.main[KIT], 'server').filter((v: any) => !v.required)
  const liveEnvNote = (0 === defaulted.length ? '' :
    defaulted.map((v: any) => '`' + ENVVAR.server[v.name] + '`').join(', ') +
    (1 === defaulted.length ? ', when set, replaces its server variable\'s default.\n'
      : ', when set, replace their server variables\' defaults.\n')) +
    'Each entity\'s tests also read `' + ENVVAR.prefix + '_TEST_<ENTITY>_ENTID`, with the\n' +
    'entity\'s name in capitals: a JSON object of the ids of existing records, for\n' +
    'the tests that do not create their own.\n\n'

  Content(`### Make a direct HTTP request

For endpoints not covered by entity methods:

\`\`\`perl
my $result = $client->direct({
    'path' => ${lit(dx.path)},
    'method' => '${dx.method}',
    'params' => { ${lit(dx.param)} => 'example' },
});

if ($result->{ok}) {
    print $result->{status}, "\\n";  # 200
    print $result->{data}, "\\n";    # response body
}
else {
    # A non-2xx response carries status + data (the error body); a
    # transport-level failure carries err instead. Only one is present, so
    # read whichever is defined.
    print $result->{status}, ' ', ($result->{err} // ''), "\\n";
}
\`\`\`

### Prepare a request without sending it

\`\`\`perl
# prepare() returns the fetch definition and dies on error.
my $fetchdef = $client->prepare({
    'path' => ${lit(dx.path)},
    'method' => '${dx.method}',
    'params' => { ${lit(dx.param)} => 'example' },
});

print $fetchdef->{url}, "\\n";
print $fetchdef->{method}, "\\n";
print $fetchdef->{headers}, "\\n";
\`\`\`

### Use test mode

Create a mock client for unit testing — no server required:

\`\`\`perl
my $client = ${model.const.Name}SDK->test(undef, undef);

${testModeExample}
\`\`\`

### Use a custom fetch function

Replace the HTTP transport with your own coderef:

\`\`\`perl
my $mock_fetch = sub {
    my ($url, $init) = @_;
    return ({
        'status' => 200,
        'statusText' => 'OK',
        'headers' => {},
        'json' => sub { { 'id' => 'mock01' } },
    }, undef);
};

my $client = ${fetchClient};
\`\`\`

### Run live tests

Create a \`.env.local\` file ${envLocalAt(props.ctx$, target)}:

\`\`\`
${ENVVAR.live}=TRUE${apikeyEnvLine}${serverEnvLine}
\`\`\`

${liveEnvNote}Then run:

\`\`\`bash
${cdTarget(target)}prove -Ilib t/
\`\`\`

`)

})


export {
  ReadmeHowto
}
