
import { cmp, Content, entityIdField, entityOps, listMatchArg, matchExampleItems, litString, requestExampleItems, sendsId, fact, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { exampleValue, goVarName, quickClient } from './utility_go'

import { LANG, goModule, goAccessor } from './Language_go'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const gomodule = goModule(model, target.name)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const ctor = quickClient(model, target, showKey, showSecret, '    ')

  const body: string[] = []
  let usesFmt = false

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eLower = goVarName(exampleEntity.name)
    const article = /^[aeiou]/i.test(eLower) ? 'an' : 'a'
    const opnames = entityOps(exampleEntity)

    // Model-driven id key: null when the entity has no id-like field (a
    // response-wrapped spec). When null, load/remove pass a nil match and
    // update omits the id member.
    const idF = entityIdField(exampleEntity)

    const exampleFields = (opname: string): string[] => {
      const items = requestExampleItems(exampleEntity, opname)
        .filter((it: any) => (it.name !== idF && (it.name !== 'id' || !it.optional)) ||
          ('create' === opname && !it.optional))
      const required = items.filter((it: any) => !it.optional)
      const optional = items.filter((it: any) => it.optional)
      // Required members must all appear or the payload is incomplete; pad
      // update (a patch) with a sample optional field or two.
      const chosen = 'create' === opname
        ? (required.length ? required : items.slice(0, 2))
        : required.concat(optional).slice(0, Math.max(2, required.length))
      return chosen.map((it: any) =>
        `${litString(LANG, it.name)}: ${exampleValue(exampleEntity, exampleEntity.op[opname], it.name, 'example_' + it.name)}`)
    }

    // The full REQUIRED match for load/remove (id first, then parent path
    // params like page_id) — the same shape that generates the op's request
    // match, so the example always carries the keys the route needs.
    const matchArg = (opname: string): string => {
      const matchItems = matchExampleItems(exampleEntity, opname, idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      return 0 < matchItems.length
        ? `map[string]any{${matchItems.map((it: any) =>
          `${litString(LANG, it.name)}: ${exampleValue(exampleEntity, exampleEntity.op[opname], it.name,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(', ')}}`
        : 'nil'
    }

    if (opnames.includes('list')) {
      body.push(`    // List ${eLower} records — the value is a []any of entities, one per record.`)
      body.push(`    ${entityListVar(eLower, LANG)}, err := client.${goAccessor(eName)}(nil).List(${listMatchArg(LANG, exampleEntity)}, nil)`)
      body.push(`    if err != nil {`)
      body.push(`        panic(err)`)
      body.push(`    }`)
      body.push(`    for _, item := range ${entityListVar(eLower, LANG)}.([]any) {`)
      body.push(`        fmt.Println(item.(sdk.Entity).Data())`)
      body.push(`    }`)
      body.push(``)
      usesFmt = true
    }

    if (opnames.includes('load')) {
      body.push(`    // Load a single ${eLower} — the value is the entity; Data() reads its record.`)
      body.push(`    ${eLower}, err := client.${goAccessor(eName)}(nil).Load(${matchArg('load')}, nil)`)
      body.push(`    if err != nil {`)
      body.push(`        panic(err)`)
      body.push(`    }`)
      body.push(`    fmt.Println(${eLower}.(sdk.Entity).Data())`)
      body.push(``)
      usesFmt = true
    }

    if (opnames.includes('create')) {
      body.push(`    // Create ${article} ${eLower}.`)
      body.push(`    created, err := client.${goAccessor(eName)}(nil).Create(map[string]any{${exampleFields('create').join(', ')}}, nil)`)
      body.push(`    if err != nil {`)
      body.push(`        panic(err)`)
      body.push(`    }`)
      body.push(`    fmt.Println(created.(sdk.Entity).Data())`)
      body.push(``)
      usesFmt = true
    }

    if (opnames.includes('update')) {
      // The id member (when the entity has an id-like key) plus example
      // patch fields — the same shape that generates the op's request data.
      const updateMembers = (sendsId(exampleEntity, 'update', idF)
        ? [`${litString(LANG, idF)}: ${exampleValue(exampleEntity, exampleEntity.op.update, idF, 'example_id')}`]
        : []).concat(exampleFields('update'))
      body.push(`    // Update ${article} ${eLower}.`)
      body.push(`    updated, err := client.${goAccessor(eName)}(nil).Update(map[string]any{${updateMembers.join(', ')}}, nil)`)
      body.push(`    if err != nil {`)
      body.push(`        panic(err)`)
      body.push(`    }`)
      body.push(`    fmt.Println(updated.(sdk.Entity).Data())`)
      body.push(``)
      usesFmt = true
    }

    if (opnames.includes('patch')) {
      const patchMembers = (sendsId(exampleEntity, 'patch', idF)
        ? [`${litString(LANG, idF)}: ${exampleValue(exampleEntity, exampleEntity.op.patch, idF, 'example_id')}`]
        : []).concat(exampleFields('patch'))
      body.push(`    // Patch ${article} ${eLower}: only the fields given are sent.`)
      body.push(`    patched, err := client.${goAccessor(eName)}(nil).Patch(map[string]any{${patchMembers.join(', ')}}, nil)`)
      body.push(`    if err != nil {`)
      body.push(`        panic(err)`)
      body.push(`    }`)
      body.push(`    fmt.Println(patched.(sdk.Entity).Data())`)
      body.push(``)
      usesFmt = true
    }

    if (opnames.includes('remove')) {
      body.push(`    // Remove ${article} ${eLower}.`)
      body.push(`    removed, err := client.${goAccessor(eName)}(nil).Remove(${matchArg('remove')}, nil)`)
      body.push(`    if err != nil {`)
      body.push(`        panic(err)`)
      body.push(`    }`)
      body.push(`    fmt.Println(removed.(sdk.Entity).Data())`)
      body.push(``)
      usesFmt = true
    }
  }

  while (body.length > 0 && body[body.length - 1] === '') {
    body.pop()
  }

  const imports: string[] = []
  if (usesFmt) imports.push(`    "fmt"`)
  if (ctor.includes('os.Getenv(')) imports.push(`    "os"`)
  imports.push(`    sdk "${gomodule}"`)

  let program = `package main

import (
${imports.join('\n')}
)

func main() {
    client, err := ${ctor}
    if err != nil {
        panic(err)
    }

`
  if (body.length > 0) {
    program += body.join('\n') + '\n'
  } else {
    program += `    _ = client\n`
  }
  program += `}`

  Content(`### Quickstart

${0 === body.length ? 'A complete program that creates a client.' : `A complete program: create a client, then call the entity operations.
Each operation returns \`(value, error)\` — the value is the entity${
  null != exampleEntity && entityOps(exampleEntity).includes('list') ? `, and for
\`List\` a \`[]any\` of entities, one per record` : ''} (there is no \`{ok, data}\`
wrapper), so check \`err\` and read a record through the entity's
\`Data()\`.`}

\`\`\`go
${program}
\`\`\`

`)

})


export {
  ReadmeQuick
}
