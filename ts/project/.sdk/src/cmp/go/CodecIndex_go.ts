import {
  cmp, File, Folder, Content,
  codecsUsed, linkedSlotOptions,
} from '@voxgig/sdkgen'

import { goEntries } from './utility_go'
import type { GoEntry } from './utility_go'


// GENERATED, NOT COPIED: the codec sources are trimmed to what the model's
// points use, so the index naming them is written per model.
const CodecIndex = cmp(function CodecIndex(props: any) {
  const { model } = props.ctx$
  const { target, gomodule } = props

  const used = codecsUsed(model, linkedSlotOptions(model, target))

  const entries: GoEntry[] = []
  if (used.form) {
    entries.push(['Form', 'EncodeForm'])
  }
  if (used.multipart) {
    entries.push(['Multipart', 'EncodeMultipart'])
  }
  if (used.raw) {
    entries.push(['Raw', 'ReadRaw'])
  }

  const boundary = used.multipart ? ' = multipartBoundary' : ''

  Folder({ name: 'utility' }, () => {
    Folder({ name: 'codec' }, () => {
      File({ name: 'index.' + target.ext }, () => {
        Content(`// Package codec holds the body codecs this model's points use; this index
// is generated per model.
package codec

import "${gomodule}/core"

var CODEC = core.Codec{${0 < entries.length ? '\n' + goEntries(entries, '\t') : ''}}

var MultipartBoundary func(ctx *core.Context) string${boundary}
`)
      })
    })
  })
})


export {
  CodecIndex
}
