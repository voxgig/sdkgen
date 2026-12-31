/* Copyright (c) 2024-2025 Voxgig, MIT License */



import { SdkGenError } from '../utility'


type PathSegment = {
  lit?: string
  var?: string
}


function pointSegments(point: any): PathSegment[] {
  const segments = point && point.s

  if (!Array.isArray(segments) && (Array.isArray(point?.parts) || Array.isArray(point?.segments))) {
    throw new SdkGenError(
      'model: the point for `' + (point?.o || point?.orig || '(unknown path)') +
      '` uses an obsolete path shape. Typed segments belong in `s`. ' +
      'Run `npm run generate` in the project\'s `.sdk` to regenerate the API model.')
  }

  return Array.isArray(segments) ? segments : []
}


function pointParts(point: any): string[] {
  return pointSegments(point).map((seg: PathSegment) =>
    null == seg.var ? String(seg.lit ?? '') : '{' + seg.var + '}')
}


// The trailing slash a route declares, which its segments do not hold.
function pointSlash(point: any): string {
  const orig = point?.o ?? point?.orig
  return 'string' === typeof orig && orig.endsWith('/') ? '/' : ''
}


// The names of the {name} placeholders in a text, in order.
function pathNames(text: any): string[] {
  return [...String(text ?? '').matchAll(/\{([^{}/]+)\}/g)].map((found) => found[1])
}


// The path parameters a point's URL needs, including a placeholder inside a
// literal segment such as `{version}.mod`.
function pointPlaceholders(point: any): string[] {
  return pointSegments(point).flatMap((seg: PathSegment) =>
    null == seg.var ? pathNames(seg.lit) : [String(seg.var)])
}


// The parameter each part of a point's path starts with, where it starts with
// one: `id` for `{id}.{format}`. The last names a record route's own record.
function pointLeadParams(point: any): string[] {
  return pointParts(point).filter((part) => part.startsWith('{'))
    .flatMap((part) => pathNames(part).slice(0, 1))
}


function pointTerminalParam(point: any): boolean {
  const parts = pointParts(point)
  const last = 0 < parts.length ? parts[parts.length - 1] : ''
  return 0 === last.indexOf('{')
}


function pointPathKey(point: any): string {
  return pointSegments(point)
    .map((seg: PathSegment) =>
      null == seg.var ? 'l:' + String(seg.lit ?? '') : 'v:' + seg.var)
    .join('/')
}


export type {
  PathSegment,
}

export {
  pathNames,
  pointSegments,
  pointParts,
  pointSlash,
  pointPlaceholders,
  pointLeadParams,
  pointTerminalParam,
  pointPathKey,
}
