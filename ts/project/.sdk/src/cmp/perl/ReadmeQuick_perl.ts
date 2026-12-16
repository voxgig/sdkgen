
import { cmp, Content, envName, canonKey, canonScalarKey, opRequestShape, entityIdField, entityDataIdField, entityOps, matchExampleItems, requiredItems, requestExampleItems, sendsId, fact, seriesList, entityListVar, hasParamAncestors } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { perlListArgs, perlStringLiteral } from './utility_perl'

import { LANG } from './Language_perl'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { target, ctx$: { model } } = props
  let step = 0

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  // Find a nested entity if available: one with a parent chain
  // (relations.ancestors), an active load op, and a required non-id load
  // param to demonstrate (the parent key, e.g. page_id).
  const nestedEntity = Object.values(entity).find((e: any) =>
    e.active !== false &&
    hasParamAncestors(e) &&
    entityOps(e).includes('load') &&
    opRequestShape(e, 'load').items.some((it: any) =>
      !it.optional && it.name !== entityIdField(e))
  ) as any

  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  // The constructor refuses a templated URL it has no value for, so the quick
  // start passes each variable the URL uses with no default.
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`'apikey' => $ENV{'${envName(model)}_APIKEY'},`] : []),
    ...(showSecret ? [`'secret' => $ENV{'${envName(model)}_SECRET'},`] : []),
    ...(0 === svars.length ? [] : [`'server' => {` +
      svars.map((v: any) => `\n        '${v.name}' => '<${v.name}>',`).join('') + `\n    },`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `${model.const.Name}SDK->new`
    : `${model.const.Name}SDK->new({${ctorFields.map((f: string) => '\n    ' + f).join('')}\n})`

  Content(`### ${++step}. Create a client

\`\`\`perl
use lib 'lib';
use ${model.const.Name}SDK;

my $client = ${ctor};
\`\`\`

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const article = /^[aeiou]/i.test(eName) ? 'an' : 'a'
    const eVar = eName.toLowerCase()
    const opnames = entityOps(exampleEntity)
    // `idF` is the id-like MATCH field name (or null). `dataIdF` is the id on
    // the RETURNED record's data type — an entity can key its match on an id it
    // does not carry as data.
    const idF = entityIdField(exampleEntity)
    const dataIdF = entityDataIdField(exampleEntity)

    // A type-correct, executable Perl literal for a param.
    const perlLit = (type: any, placeholder: string = 'example'): string => {
      const k = canonScalarKey(type)
      if ('NULL' === k) return 'undef'
      if ('INTEGER' === k || 'NUMBER' === k) return '1'
      if ('BOOLEAN' === k) return '1'
      if ('ARRAY' === k) return '[]'
      if ('OBJECT' === k) return '{}'
      return perlStringLiteral(placeholder)
    }

    if (opnames.includes('list')) {
      Content(`### ${++step}. List ${eName.toLowerCase()} records

\`list()\` returns an \`arrayref\` of entities, one per record, and dies on
error; \`data_get\` reads each record.

\`\`\`perl
my $${entityListVar(eVar, LANG)} = eval { $client->${eName}->list${perlListArgs(exampleEntity)} };
if (my $err = $@) {
    print "list failed: $err\\n";
}
else {
    for my $${eVar} (@$${entityListVar(eVar, LANG)}) {
        print $${eVar}->data_get->{id}, "\\n";
    }
}
\`\`\`

`)
    }

    if (nestedEntity) {
      const neName = nom(nestedEntity, 'Name')
      const neArticle = /^[aeiou]/i.test(neName) ? 'an' : 'a'
      const neVar = neName.toLowerCase()

      // Model-driven match: every REQUIRED load-match key. Parent keys (e.g.
      // page_id) first, the entity's own id last.
      const neIdF = entityIdField(nestedEntity)
      const neRequired = requiredItems(nestedEntity, 'load')
        .sort((a: any, b: any) =>
          (a.name === neIdF ? 1 : 0) - (b.name === neIdF ? 1 : 0))
      const parentItem = neRequired.find((it: any) => it.name !== neIdF) as any
      const parentParam = parentItem && parentItem.name
      const parentName = parentParam ? parentParam.replace(/_id$/, '') : 'its parent'
      const neMatch = neRequired.map((it: any) =>
        `${perlStringLiteral(it.name)} => ${perlLit(it.type,
          it.name === neIdF ? 'example_id' : 'example_' + it.name)}`)

      Content(`### ${++step}. Load ${neArticle} ${neName.toLowerCase()}

${neName} is nested under ${parentName}, so provide the \`${parentParam}\`.
\`load()\` returns the ENTITY — call data_get for the record — and dies on error.

\`\`\`perl
my $${neVar} = eval { $client->${neName}->load({ ${neMatch.join(', ')} }) };
if (my $err = $@) {
    print "load failed: $err\\n";
}
else {
    print $${neVar}->data_get->{id}, "\\n";
}
\`\`\`

`)
    }
    else if (opnames.includes('load')) {
      const loadRequired = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadRequired.length
        ? `{ ${loadRequired.map((it: any) =>
          `${perlStringLiteral(it.name)} => ${perlLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')} }`
        : ''

      Content(`### ${++step}. Load ${article} ${eName.toLowerCase()}

\`load()\` returns the ENTITY — call data_get for the record — and dies on error.

\`\`\`perl
my $${eVar} = eval { $client->${eName}->load(${loadArg}) };
if (my $err = $@) {
    print "load failed: $err\\n";
}
else {
    print $${eVar}->data_get->{id}, "\\n";
}
\`\`\`

`)
    }

    // Model-driven example fields: derive the create/update body from the op
    // shape so the docs reference REAL writable fields. ids are rendered
    // separately as the match key for update/remove; a REQUIRED create id
    // stays (the call is invalid without it).
    const examplePairs = (opname: string): string[] => {
      const items = requestExampleItems(exampleEntity, opname)
        .filter((it: any) => (it.name !== idF && (it.name !== 'id' || !it.optional)) ||
          ('create' === opname && !it.optional))
      const required = items.filter((it: any) => !it.optional)
      const optional = items.filter((it: any) => it.optional)
      const chosen = 'create' === opname
        ? (required.length ? required : items.slice(0, 2))
        : required.concat(optional).slice(0, Math.max(2, required.length))
      return chosen.map((it: any) => `${perlStringLiteral(it.name)} => ${perlLit(it.type, 'example_' + it.name)}`)
    }

    const idParamType = (opname: string): any => {
      const it = opRequestShape(exampleEntity, opname).items.find((x: any) => x.name === idF)
      return it && it.type
    }
    const idValueFor = (opname: string): string => (null != dataIdF && opnames.includes('create'))
      ? `$created->data_get->{${/^[A-Za-z_]\w*$/.test(dataIdF) ? dataIdF : perlStringLiteral(dataIdF)}}`
      : perlLit(idParamType(opname), 'example_id')

    if (opnames.includes('create') || opnames.includes('update') || opnames.includes('patch') ||
      opnames.includes('remove')) {
      Content(`### ${++step}. ${seriesList(['create', 'update', 'patch', 'remove']
        .filter((o: string) => opnames.includes(o))).replace(/^./, (c: string) => c.toUpperCase())}

\`\`\`perl
`)
      if (opnames.includes('create')) {
        Content(`# Create — returns the ENTITY (call data_get for the record)
my $created = $client->${eName}->create({ ${examplePairs('create').join(', ')} });

`)
      }
      if (opnames.includes('update')) {
        const updatePairs = (sendsId(exampleEntity, 'update', idF) ? [`${perlStringLiteral(idF)} => ${idValueFor('update')}`] : []).concat(examplePairs('update'))
        const fromCreated = null != dataIdF && opnames.includes('create')
        Content(`# Update${fromCreated ? " — the created entity's record holds its id" : ''}
$client->${eName}->update({ ${updatePairs.join(', ')} });

`)
      }
      if (opnames.includes('patch')) {
        const patchPairs = (sendsId(exampleEntity, 'patch', idF) ? [`${perlStringLiteral(idF)} => ${idValueFor('patch')}`] : []).concat(examplePairs('patch'))
        Content(`# Patch — sends only the fields given
$client->${eName}->patch({ ${patchPairs.join(', ')} });

`)
      }
      if (opnames.includes('remove')) {
        const removePairs = matchExampleItems(exampleEntity, 'remove', idF)
          .sort((a: any, b: any) =>
            (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
          .map((it: any) => it.name === idF
            ? `${perlStringLiteral(it.name)} => ${idValueFor('remove')}`
            : `${perlStringLiteral(it.name)} => ${perlLit(it.type, 'example_' + it.name)}`)
        Content(`# Remove
$client->${eName}->remove(${removePairs.length ? `{ ${removePairs.join(', ')} }` : ''});
`)
      }
      Content(`\`\`\`

`)
    }
  }
})


export {
  ReadmeQuick
}
