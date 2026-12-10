import { Content } from 'jostraca'
import { KIT } from '@voxgig/apidef'

import { cmp } from '../helpers/component'
import { fact } from '../helpers/facts'
import { serverVariableOption } from '../helpers/optionkey'


type OptionDoc = {
  name: string
  // The id of the record set at the row's path, else the row's name, and the
  // record's group.
  id: string
  group: string
  type: string
  typeCell: string
  // A code span escaped for a table cell, '' where the option has no default.
  value: string
  desc: string
  credential: boolean
}


// The server variables of a templated URL, on the row a caller passes them in.
function withServerVariables(model: any, rows: OptionDoc[]): void {
  const svars = fact(model.main[KIT], 'server')
  const id = serverVariableOption(model)
  const row = rows.find((o: OptionDoc) => id === o.id)
  if (0 === svars.length || null == row) {
    return
  }
  const named = [...svars.filter((v: any) => v.required).map((v: any) => '`' + v.name + '`'),
    ...svars.filter((v: any) => !v.required).map((v: any) => '`' + v.name + '` (default `' + v.dflt + '`)')]
  row.desc = (svars.some((v: any) => v.required) ? '**Required.** ' : '') +
    ('' === row.desc ? '' : row.desc + ' ') + 'The base URL\'s variables: ' + named.join(', ') + '.'
}


// The client options a target's REFERENCE lists, by group and then by name:
// every listed row of the option table but those whose record is named in
// `omit`, by id, where a block's name leaves out each of its members.
function optionDocs(model: any, omit: string[] = []): OptionDoc[] {
  const rows: Record<string, any> = fact(model.main[KIT], 'optdoc')
  const docs = Object.values(rows)
    .filter((row: any) => {
      const id = row.id ?? row.name
      return true === row.listed && !omit.some((name: string) => name === id || id.startsWith(name + '.'))
    })
    .map((row: any) => ({
      name: row.name,
      id: row.id ?? row.name,
      group: row.group ?? '',
      type: row.type.raw,
      typeCell: row.type.cell,
      value: row.value?.codecell ?? '',
      desc: row.desc?.cell ?? '',
      credential: true === row.credential,
    }))
  withServerVariables(model, docs)
  return docs
}


type ClientOption = {
  name: string
  id: string
  // Struct's word for the option's type, escaped for a table cell.
  type: string
  desc: string
}


// The rows of a client options table without its defaults: those optionDocs
// gives, in its order and under the same names.
function clientOptions(model: any, omit: string[] = []): ClientOption[] {
  return optionDocs(model, omit).map((o: OptionDoc) =>
    ({ name: o.name, id: o.id, type: o.typeCell, desc: o.desc }))
}


const ReadmeRefOptions = cmp(function ReadmeRefOptions(props: any) {
  const { ctx$, omit } = props
  const options = optionDocs(ctx$.model, omit)

  if (0 === options.length) {
    return
  }

  const dotted = options.find((o: OptionDoc) => o.name.includes('.'))?.name
  const block = null == dotted ? '' : `
A dotted name is a key inside a block, so \`${dotted}\` is the
\`${dotted.slice(dotted.lastIndexOf('.') + 1)}\` key of \`${dotted.slice(0, dotted.lastIndexOf('.'))}\`.`
  const credential = !options.some((o: OptionDoc) => o.credential) ? '' : `
A credential's default is never printed.`

  Content(`
---

## Client options

A client takes these options when it is created. Where you leave one out, it
starts from the default shown: the SDK's own configuration where it sets one,
else the option schema's. The rows run by concern, from the credential to the
code a caller supplies, and by name within each.${block}${credential}

| Option | Type | Default | Description |
| --- | --- | --- | --- |
`)

  for (const o of options) {
    Content(`| \`${o.name}\` | ${o.typeCell} | ${'' === o.value ? 'none' : o.value} | ${o.desc} |
`)
  }

  Content(`
`)
})


export {
  ReadmeRefOptions,
  clientOptions,
  optionDocs,
}

export type { ClientOption, OptionDoc }
