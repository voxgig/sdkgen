


import {
  cmp, each,
  File, Content, Folder
} from '@voxgig/sdkgen'

import {
  canonToType, opTypeName, opTypeShape, warnEntityTypeCollisions, deriveEntityNames,
  entityClassName, entityCollection, entityMatchItems, entityMatchOpen, omittedMembers,
} from '@voxgig/sdkgen'
import type { OmittedMembers } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG, goMatchTypeName, goModule } from './Language_go'


function cap(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1)
}


function goField(name: string): string {
  const out = String(name)
    .replace(/[^A-Za-z0-9]+/g, ' ')
    .trim()
    .split(/\s+/)
    .filter(Boolean)
    .map((s) => s.charAt(0).toUpperCase() + s.slice(1))
    .join('')
  return /^[A-Za-z_]/.test(out) ? out : 'F' + out
}


const GO_TAG_PUNCT = '!#$%&()*+-./:;<=>?@[]^_{|}~ '

function goTaggable(name: string): boolean {
  const s = String(name)
  if ('' === s) {
    return false
  }
  for (const c of s) {
    if (GO_TAG_PUNCT.includes(c)) continue
    if (/[\p{L}\p{Nd}]/u.test(c)) continue
    return false
  }
  return true
}


function goTag(name: string, omitempty: boolean): string {
  const jsonName = String(name) + (omitempty ? ',omitempty' : '')
  return '`json:"' + jsonName + '"`'
}


// One Go struct field: its name, type and tag. `optional` -> pointer + ,omitempty
// (Go's closest analog to an optional/absent field). `ident` overrides the derived
// field identifier when goField() would collide with a sibling (see uniqueGoFields).
// `unsent` leaves a required member out while it is unset, behind a pointer where
// its zero value could be meant. A nil slice of bytes is no value already.
function fieldRow(name: string, sentinel: any, optional: boolean, ident?: string,
  unsent = false): string[] {
  const gt = canonToType(sentinel, LANG)
  const typ = '[]byte' !== gt && (optional || (unsent && 'string' !== gt)) ? ('*' + gt) : gt
  return [ident || goField(name), typ, goTag(name, optional || unsent)]
}


// The fields of a struct in columns, as gofmt writes them.
function fieldLines(rows: string[][]): string {
  const width = (at: number) => Math.max(0, ...rows.map((row) => row[at].length))
  const [name, type] = [width(0), width(1)]
  return rows.map((row) => `\t${row[0].padEnd(name)} ${row[1].padEnd(type)} ${row[2]}\n`).join('')
}


function uniqueGoFields(members: { name: string }[]): string[] {
  const taken: Record<string, boolean> = {}
  return members.map((m) => {
    const base = goField(m.name)
    let ident = base
    let n = 1
    while (taken[ident]) {
      n++
      ident = base + n
    }
    taken[ident] = true
    return ident
  })
}


// Keep a member only when its name survives into a Go json tag: encoding/json rejects any
// other tag, and Go would then marshal the member under the struct field's name.
function skipUntaggable(member: any, typeName: string, omitted: OmittedMembers): boolean {
  if (null == member || null == member.name) {
    return false
  }
  if (goTaggable(member.name)) {
    return true
  }
  omitted.skip(typeName, member.name)
  return false
}



const EntityTypes = cmp(function EntityTypes(props: any) {
  const { target } = props
  const { model, log } = props.ctx$

  // This file is GENERATED, not templated, so the GOMODULE placeholder is
  // never substituted for it — the module path has to be interpolated.
  const gomodule = goModule(model, target.name)

  // only_active:false — a Root scaffolded before create-sdkgen filtered on
  // `active` still generates entity code for inactive entities, and a project
  // keeps its Root until it re-scaffolds; that code needs these typed names.
  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  const entityList = deriveEntityNames(entity)
  const entityColl = entityCollection(model)

  warnEntityTypeCollisions(entity, log, LANG)
  const omitted = omittedMembers(log, LANG.name, 'their names fit no json tag')

  Folder({ name: 'entity' }, () => {

    File({ name: 'types.' + target.ext }, () => {

      Content(`// Typed models for the ${model.const.Name} SDK.
//
// GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
// params (op.<name>.points[].g.params[]). Field/param types come from the
// canonical type sentinels via @voxgig/sdkgen canonToType (source of truth:
// @voxgig/apidef VALID_CANON). Do not edit by hand.
package entity

import (
	"encoding/json"
	"reflect"
	"strings"

	"${gomodule}/core"
)

`)

      entityList.forEach((ent: any) => {
        const Name = ent.Name
        const fields = (ent.fields ? each(ent.fields) : [])
          .filter((f: any) => f.a !== false)
          .map((f: any) => ({ name: f.n, type: f.t, optional: false === f.r }))

        Content(`// ${Name} is the typed data model for the ${ent.name} entity.
type ${Name} struct {
`)
        const taggable = fields.filter(
          (f: any) => skipUntaggable(f, Name, omitted))
        const fieldIdents = uniqueGoFields(taggable)
        Content(fieldLines(taggable.map((f: any, i: number) =>
          fieldRow(f.name, f.type, f.optional, fieldIdents[i]))))
        Content(`}

`)

        // An inactive entity has types, but no entity class to carry a Typed method.
        const owner = false === ent.active ? null : entityClassName(ent, entityColl)

        const matchName = goMatchTypeName(ent, entityColl)
        const matchOf = null == owner ? 'the ' + ent.name + ' entity\'s match' : owner + '.MatchTyped'
        Content(`// ${matchName} is what ${matchOf} holds: a field of the record, a path
// parameter of a route, or another argument of a route that a binary handle
// calls. A name given more than one type is any.
${!entityMatchOpen(ent) ? '' : `// The API's definition names no field of a body that a handle sends: Match takes a map with any.
`}type ${matchName} struct {
`)
        const matchItems = entityMatchItems(ent).filter(
          (it: any) => skipUntaggable(it, matchName, omitted))
        const matchIdents = uniqueGoFields(matchItems)
        Content(fieldLines(matchItems.map((it: any, i: number) => {
          const types = [...new Set(it.types.map((t: any) => canonToType(t, LANG)))]
          return 1 === types.length ? fieldRow(it.name, it.types[0], true, matchIdents[i]) :
            [matchIdents[i], 'any', goTag(it.name, true)]
        })))
        Content(`}

`)
        const ops = ent.op || {}
        ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
          if (null == ops[opname]) {
            return
          }

          const typeName = opTypeName(Name, opname)
          const { items, open } = opTypeShape(ent, opname)
          const payloadOf = null == owner ? 'the ' + opname + ' operation' : owner + '.' + cap(opname) + 'Typed'

          Content(`// ${typeName} is the typed request payload for ${payloadOf}.
${open ? `// The API's definition names no field of the body: ${cap(opname)} takes a map with any.
` : ''}type ${typeName} struct {
`)
          const taggableItems = items.filter(
            (it: any) => skipUntaggable(it, typeName, omitted))
          const itemIdents = uniqueGoFields(taggableItems)
          Content(fieldLines(taggableItems.map((it: any, i: number) =>
            fieldRow(it.name, it.type, it.optional, itemIdents[i], null != it.wire))))
          Content(`}

`)
        })
      })

      // Conversion helpers shared by the generated typed accessors/methods.
      // Kept unexported and package-local so the typed boundary stays a pure
      // wrapper over the untyped runtime.
      Content(`// asMap turns a typed request/data struct into the map[string]any the
// runtime op pipeline consumes, honouring the json tags above. File content
// stays as it was given: JSON would write it as text.
func asMap(v any) map[string]any {
	out := map[string]any{}
	data := reflect.ValueOf(v)
	for i := 0; i < data.NumField(); i++ {
		field := data.Field(i)
		name, opts, _ := strings.Cut(data.Type().Field(i).Tag.Get("json"), ",")
		if "omitempty" == opts && field.IsZero() {
			continue
		}
		out[name] = nil
		if held := reflect.Indirect(field); held.IsValid() {
			out[name] = held.Interface()
			if !holdsFile(out[name]) {
				out[name] = core.JSONForm(out[name])
			}
		}
	}
	return out
}

// holdsFile reports whether a value is the content of a file, or a list of them.
func holdsFile(v any) bool {
	if content, ok := v.([]byte); ok {
		return nil != content
	}
	if list, ok := v.([]any); ok {
		for _, item := range list {
			if holdsFile(item) {
				return true
			}
		}
	}
	_, source := core.AsAnySource(v)
	return source || core.IsStream(v)
}

// entityData unwraps an entity to its data map.
//
// Operations resolve to the ENTITY, not the raw data, and an
// entity's fields are UNEXPORTED — marshalling one directly yields \`{}\`, so
// every typed accessor would silently hand back a zero-valued struct. The
// typed boundary therefore takes the data hop first.
func entityData(v any) any {
	if ent, ok := v.(core.Entity); ok {
		return ent.Data()
	}
	return v
}

// typedFrom decodes a runtime value (an entity, or the map[string]any the op
// pipeline produced) into a typed model T via a JSON round-trip. On any error
// it returns the zero value of T; the op's own (value, error) tuple carries
// the real error.
func typedFrom[T any](v any) T {
	var out T
	v = entityData(v)
	if v == nil {
		return out
	}
	b, err := json.Marshal(v)
	if err != nil {
		return out
	}
	_ = json.Unmarshal(b, &out)
	return out
}

// typedSliceFrom decodes a runtime list value into a typed slice []T via a
// JSON round-trip, for list ops. \`list\` resolves to a slice of ENTITY
// instances, so each element takes the data hop.
func typedSliceFrom[T any](v any) []T {
	var out []T
	if v == nil {
		return out
	}
	if list, ok := v.([]any); ok {
		unwrapped := make([]any, 0, len(list))
		for _, item := range list {
			unwrapped = append(unwrapped, entityData(item))
		}
		v = unwrapped
	}
	b, err := json.Marshal(v)
	if err != nil {
		return out
	}
	_ = json.Unmarshal(b, &out)
	return out
}
`)

    })
  })

  omitted.report()
})


export {
  EntityTypes,
}
