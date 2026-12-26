import {
  Content,
  File,
  cmp,
  entitySpecMap,
  optionSpec,
  optionTable,
} from '@voxgig/sdkgen'


import {
  Model,
} from '@voxgig/apidef'


import {
  formatCsMap,
  formatCsString,
  formatCsValue,
} from './utility_csharp'


// One option of the table as an initializer, naming only what it sets.
function csOptionEntry(entry: any): string {
  const parts = [
    'Slot = ' + entry.slot,
    'Path = ' + formatCsString(entry.path),
    ...(null == entry.home ? [] : ['Home = ' + formatCsString(entry.home)]),
    ...(0 === entry.was.length ? [] :
      ['Was = new[] { ' + entry.was.map((path: string) => formatCsString(path)).join(', ') + ' }']),
    'Active = ' + entry.active,
    ...(entry.required ? ['Required = true'] : []),
    ...(entry.secret ? ['Secret = true'] : []),
    ...(null == entry.retired ? [] : ['Retired = ' + formatCsString(entry.retired)]),
    ...(null == entry.earlier ? [] : ['Earlier = new OptionEarlier { ' +
      ['At', 'From', 'Code', 'Text'].map((name) =>
        name + ' = ' + formatCsString(entry.earlier[name.toLowerCase()])).join(', ') + ' }']),
    ...(undefined === entry.default ? [] : ['Default = ' + formatCsValue(entry.default, 3)]),
    ...(undefined === entry.example ? [] : ['Example = ' + formatCsValue(entry.example, 3)]),
    ...(null == entry.feature ? [] : ['Feature = ' + formatCsString(entry.feature)]),
    ...(null == entry.key ? [] : ['Key = ' + formatCsString(entry.key)]),
    ...(null == entry.unused ? [] : ['Unused = ' + formatCsString(entry.unused)]),
  ]
  return 'new OptionEntry { ' + parts.join(', ') + ' }'
}


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}
  const option = optionTable(model, target.name)

  // Beside Config.cs, and for the same reason: core owns the generated data,
  // so nothing in the copied runtime has to reach up for it.
  File({ name: 'Schema.' + target.ext }, () => {

    Content(`// ${model.const.Name} SDK - generated schemas. GENERATED from the API model -
// do not edit by hand.
//
// Built from the model: \`main.kit.optspec\` and each feature's
// \`config.options\` for Optspec; the option records for Option; entity
// \`fields{}.type\` for Entityspec.

namespace ${model.const.Name}Sdk;

public static class SdkSchema
{
    // Built ONCE, on first use. The spec is read on every client construction
    // and never mutated, so rebuilding it per call would be pure waste — and
    // a shared dictionary is safe for the same reason the spec is a constant:
    // MakeOptions validates AGAINST it and writes into the options, never
    // into the spec.
    //
    // A static field initializer, so the CLR's type initializer gives the
    // once-only, thread-safe guarantee with no locking on the read path.

    /// <summary>The option spec MakeOptions validates client options against.</summary>
    public static readonly Dictionary<string, object?> Optspec =
        ${formatCsMap(optspec, 2)};

    /// <summary>
    /// Each option by id: its slot in the table make-options builds, the path
    /// a caller sets it at, the earlier paths and form a caller is refused at, and its flags.
    /// </summary>
    public static readonly Dictionary<string, OptionEntry> Option = new()
    {
${option.map((entry: any) => '        [' + formatCsString(entry.id) + '] = ' + csOptionEntry(entry) + ',\n').join('')}    };

    /// <summary>Per-entity data and request specs, keyed by entity name.</summary>
    public static readonly Dictionary<string, object?> Entityspec =
        ${formatCsMap(entityspec, 2)};
}
`)
  })
})


export {
  Schema
}
