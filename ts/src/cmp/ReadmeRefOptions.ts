import { Content } from 'jostraca'
import { KIT } from '@voxgig/apidef'

import { cmp } from '../helpers/component'
import { fact } from '../helpers/facts'


type OptionDoc = {
  name: string
  type: string
  typeCell: string
  // A code span escaped for a table cell, '' where the option has no default.
  value: string
  desc: string
  credential: boolean
}


// The client options a target's REFERENCE lists, in name order: every listed
// row of the option table but those under a name in `omit`.
function optionDocs(model: any, omit: string[] = []): OptionDoc[] {
  const rows: Record<string, any> = fact(model.main[KIT], 'optdoc')
  return Object.values(rows)
    .filter((row: any) => true === row.listed &&
      !omit.some((name: string) => name === row.name || row.name.startsWith(name + '.')))
    .map((row: any) => ({
      name: row.name,
      type: row.type.raw,
      typeCell: row.type.cell,
      value: row.value?.codecell ?? '',
      desc: row.desc?.cell ?? '',
      credential: true === row.credential,
    }))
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
else the option schema's.${block}${credential}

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
