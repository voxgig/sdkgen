import {
  Content,
  File,
  cmp,
  fact,
  entitySpecMap,
  optionSpec,
  optionTable,
} from '@voxgig/sdkgen'


import {
  Model,
} from '@voxgig/apidef'


import {
  javaPackage,
  jsonAppendLines,
} from './utility_java'


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model
  const javapackage = javaPackage(model)

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}
  const option = Object.fromEntries(optionTable(model, target.name)
    .map(({ id, ...entry }: any) => [id, entry]))

  // Beside Config.java, and for the same reason: core owns the generated
  // data, so nothing in utility or feature has to reach up for it.
  File({ name: 'Schema.' + target.ext }, () => {

    Content(`package ${javapackage}.core;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;

import ${javapackage}.utility.Json;

/**
 * ${model.const.Name} ${fact(target, 'title')} SDK: generated schemas. Do not edit.
 *
 * <p>Generated from the model: {@code main.kit.optspec} and each feature's
 * {@code config.options} for OPTSPEC; the option records for OPTION; entity
 * {@code fields{}.type} for ENTITYSPEC.
 */
@SuppressWarnings({"unchecked"})
public final class Schema {

  private Schema() {}

  // Parsed ONCE, on first use. The spec is read on every client construction
  // and never mutated, so a per-call parse would be pure waste — and a shared
  // map is safe for the same reason the spec is a constant: MakeOptions
  // validates AGAINST it and writes into the options, never into the spec.
  //
  // Initialization-on-demand holder, as Config.sharedConfig uses: the JLS
  // guarantees the class initializer runs once, lazily, and safely under
  // concurrency, with no locking on the read path.
  private static final class OptHolder {
    static final Map<String, Object> VALUE =
        (Map<String, Object>) Json.parseModel(optspecJson());
  }

  private static final class EntityHolder {
    static final Map<String, Object> VALUE =
        (Map<String, Object>) Json.parseModel(entityspecJson());
  }

  private static final class OptionHolder {
    static final Map<String, OptionEntry> VALUE = optionMap();
  }

  /** The option spec MakeOptions validates client options against. */
  public static Map<String, Object> optspec() {
    return OptHolder.VALUE;
  }

  /** Per-entity data and request specs, keyed by entity name. */
  public static Map<String, Object> entityspec() {
    return EntityHolder.VALUE;
  }

  /**
   * Each option by id: its slot in the table make-options builds, the path a
   * caller sets it at, the earlier paths a caller is refused at, and its flags.
   */
  public static Map<String, OptionEntry> option() {
    return OptionHolder.VALUE;
  }

  private static Map<String, OptionEntry> optionMap() {
    Map<String, OptionEntry> out = new LinkedHashMap<>();
    for (Map.Entry<String, Object> e : ((Map<String, Object>) Json.parseModel(optionJson())).entrySet()) {
      out.put(e.getKey(), OptionEntry.of(e.getValue()));
    }
    return Collections.unmodifiableMap(out);
  }

  private static String optspecJson() {
    StringBuilder b = new StringBuilder();
`)

    Content(jsonAppendLines(optspec, 'b'))

    Content(`    return b.toString();
  }

  private static String entityspecJson() {
    StringBuilder b = new StringBuilder();
`)

    Content(jsonAppendLines(entityspec, 'b'))

    Content(`    return b.toString();
  }

  private static String optionJson() {
    StringBuilder b = new StringBuilder();
`)

    Content(jsonAppendLines(option, 'b'))

    Content(`    return b.toString();
  }
}
`)
  })
})


export {
  Schema
}
