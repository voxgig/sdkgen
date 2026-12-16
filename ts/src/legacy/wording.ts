/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import type { Wording } from '../helpers/wording'

import { INTRO } from './intro'
import { LANGS as ERRORS } from './readmeErrors'
import { LANGS as EXPLANATION } from './readmeExplanation'
import { legacyStation } from './station'


// The rows a target name had while the generator held every target's wording.
function legacyWording(name: string): Wording {
  const own = (table: Record<string, any>): any =>
    Object.prototype.hasOwnProperty.call(table, name) ? table[name] : undefined

  return {
    errors: own(ERRORS),
    explanation: own(EXPLANATION),
    station: legacyStation(name),
    intro: own(INTRO),
  }
}


export {
  legacyWording,
}
