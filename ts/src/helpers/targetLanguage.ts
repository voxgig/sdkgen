/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { KIT } from '../types'
import { loadOptional } from '../utility'
import { legacyLanguage } from '../legacy/language'

import type { Language } from './language'


// A target that supplies no language module reads as the language its
// origin had before targets owned theirs.
function targetLanguage(ctx$: any, target: any): Language {
  const name = target?.name
  const own = loadOptional(ctx$, `./cmp/${name}/Language_${name}`)?.LANG

  if (null != own) {
    return own
  }

  const orig = ctx$?.model?.main?.[KIT]?.target?.[name]?.origname
  return legacyLanguage((null != orig && '' !== orig) ? String(orig) : String(name))
}


export {
  targetLanguage,
}
