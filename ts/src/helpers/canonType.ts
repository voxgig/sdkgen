import type { Language } from './language'


// Normalize a raw sentinel value to its bare upper-case key:
// '`$STRING`' / '$STRING' / 'string' -> 'STRING'.
function canonKey(sentinel: unknown): string {
  if (null == sentinel) {
    return ''
  }
  return String(sentinel).replace(/[`$]/g, '').trim().toUpperCase()
}


function canonScalarKey(sentinel: unknown): string {
  if (Array.isArray(sentinel)) {
    if ('ONE' !== canonKey(sentinel[0]) || !Array.isArray(sentinel[1])) {
      return ''
    }
    let sawNull = false
    for (const member of sentinel[1]) {
      const key = canonScalarKey(member)
      if ('NULL' === key) {
        sawNull = true
        continue
      }
      if ('' !== key) {
        return key
      }
    }
    return sawNull ? 'NULL' : ''
  }
  return canonKey(sentinel)
}


function canonToType(sentinel: unknown, language: Language): string {
  const type = language.type ?? {}
  const fallback = type.any ?? 'any'

  if (Array.isArray(sentinel)) {
    if ('ONE' === canonKey(sentinel[0]) && Array.isArray(sentinel[1])) {
      const union = type.union
      if (null == union) {
        return fallback
      }
      const members = sentinel[1].flatMap((m: unknown) => canonToType(m, language).split(union))
      const uniq = members.filter((m: string, i: number) => members.indexOf(m) === i)
      return 0 === uniq.length ? fallback : uniq.join(union)
    }
    return fallback
  }

  // A language that names no type for file content holds it in its string.
  const key = canonKey(sentinel)
  return type.canon?.[key] ?? ('BINARY' === key ? type.canon?.STRING : undefined) ?? fallback
}


export {
  canonToType,
  canonKey,
  canonScalarKey,
}
