import { Content } from 'jostraca'
import { KIT } from '@voxgig/apidef'

import { cmp } from '../helpers/component'
import { fact } from '../helpers/facts'
import { heldOff } from '../helpers/optspec'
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


// The server variables of a templated URL, on the row a caller passes them in,
// and a mark on each row a live client is refused without.
function withRequired(model: any, rows: OptionDoc[]): void {
  const svars = fact(model.main[KIT], 'server')
  const id = serverVariableOption(model)
  const row = 0 === svars.length ? undefined : rows.find((o: OptionDoc) => id === o.id)
  if (null != row) {
    const named = [...svars.filter((v: any) => v.required).map((v: any) => '`' + v.name + '`'),
      ...svars.filter((v: any) => !v.required).map((v: any) => '`' + v.name + '` (default `' + v.dflt + '`)')]
    row.desc = ('' === row.desc ? '' : row.desc + ' ') + 'The base URL\'s variables: ' + named.join(', ') + '.'
  }
  const required = [...fact(model.main[KIT], 'required'), ...(svars.some((v: any) => v.required) ? [id] : [])]
  rows.filter((o: OptionDoc) => required.includes(o.id))
    .forEach((o: OptionDoc) => { o.desc = ('**Required.** ' + o.desc).trim() })
}


// The client options a target's REFERENCE lists, by group and then by name:
// every listed row of the option table but those whose record is named in
// `omit`, by id, where a block's name leaves out each of its members, and
// those the target holds off.
function optionDocs(model: any, omit: string[] = [], target?: any): OptionDoc[] {
  const rows: Record<string, any> = fact(model.main[KIT], 'optdoc')
  const off = heldOff(model, target)
  const docs = Object.values(rows)
    .filter((row: any) => {
      const id = row.id ?? row.name
      return true === row.listed && !off.has(id) &&
        !omit.some((name: string) => name === id || id.startsWith(name + '.'))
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
  withRequired(model, docs)
  return docs
}


const ReadmeRefOptions = cmp(function ReadmeRefOptions(props: any) {
  const { ctx$, omit, target } = props
  const options = optionDocs(ctx$.model, omit, target)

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
  optionDocs,
}

export type { OptionDoc }
