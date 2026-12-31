package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Feature
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.OptionEntry
import KOTLINPACKAGE.core.Schema
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Utility
import KOTLINPACKAGE.utility.struct.Struct

// A {name} placeholder in a templated server URL (an OpenAPI server variable).
private val SERVER_VAR = Regex("\\{([A-Za-z0-9_]+)\\}")

// The auth options a scheme sets, by the key after `auth.` in each option's id.
private val SCHEME_AUTH = listOf("prefix", "name")

// A credential is one by its record, wherever the model moves it.
private val SECRETS: List<OptionEntry> = Option.ENTRIES.filter { it.active && it.secret }

// The options that hold the caller's own names.
private val NAMED = listOf("headers", "params", "server.variable")

// The options whose type the spec cannot default: lists and integers.
private val TYPED: List<OptionEntry> = Option.ENTRIES.filter { it.active && it.default != null }

private val CLEAN_DEFAULTS: Map<String, Any?> = cleanDefaults()

// The clean settings, wherever the model places them.
private val CLEAN_PATHS: List<String> =
  listOf("clean") + CLEAN_DEFAULTS.keys.map { Option.path("clean.$it") }

// The secrets and station features supply the credential at the transport,
// after the construction check and the auth step.
internal fun secretsActive(options: Map<String, Any?>): Boolean =
  Option.secretsActive(Context(linkedMapOf<String, Any?>("options" to options), null))

// Whether the constructor turns a feature on, asked before there is a table.
private fun featureActive(options: Map<String, Any?>, name: String): Boolean =
  true == Option.featureOption(
    Context(linkedMapOf<String, Any?>("options" to options), null), name, "active")

private fun refuseCircular(ctx: Context, sdkname: String, opts: Any?) {
  ringAt(opts)?.let {
    throw SdkError("options_invalid", "$sdkname: the $it option is a circular reference", ctx)
  }
}

@Suppress("UNCHECKED_CAST")
fun makeOptions(ctx: Context): MutableMap<String, Any?> {
  val options: MutableMap<String, Any?> = ctx.options ?: linkedMapOf()

  var config: Map<String, Any?> = ctx.config ?: linkedMapOf()
  var cfgopts: MutableMap<String, Any?> = Helpers.toMapAny(config["options"]) ?: linkedMapOf()

  val mainName = Struct.getpath(config, listOf("main", "name"))
  val sdkname = if (mainName is String && "" != mainName) mainName else "SDK"

  refuseCircular(ctx, sdkname, options)
  var opts = Struct.clone(options) as MutableMap<String, Any?>
  for (id in NAMED) {
    nameMap(read(opts, id))?.let { place(opts, Option.path(id), sentForm(it)) }
  }
  refuseCircular(ctx, sdkname, opts)

  // The registry exists BEFORE validation, so rejecting a mistyped credential
  // is clean too. A setting of another type than its default's is refused
  // below, and masks nothing meanwhile.
  val cleanopts = LinkedHashMap(CLEAN_DEFAULTS)
  for (layer in listOf(cfgopts, opts)) {
    for ((key, dflt) in CLEAN_DEFAULTS) {
      val value = read(layer, "clean.$key")
      if (value != null && Option.kindOf(value) == Option.kindOf(dflt)) {
        cleanopts[key] = value
      }
    }
  }
  val cleancfg = makeCleanConfig(cleanopts)
  registerSensitive(cleancfg, settings(opts))
  for (raw in cleanValues(read(cfgopts, "clean.values")) + cleanValues(read(opts, "clean.values"))) {
    registerValue(cleancfg, raw)
  }

  // Feature add-order. options.feature may be given as an ordered LIST of
  // { name, active, ...opts } entries (the list position IS the order in which
  // features are added), or as a { name: {opts} } map. Normalize a list to a
  // map (so merge/validate/init are unchanged) and remember the explicit
  // order; a map defaults to test-first so the `test` mock transport is
  // installed as the base of the transport wrapper chain.
  val featureorder = mutableListOf<String>()
  val frawInit = opts["feature"]
  if (frawInit is List<*>) {
    val fmap = linkedMapOf<String, Any?>()
    for (entry in frawInit) {
      val em = Helpers.toMapAny(entry)
      val fname = em?.get("name") as? String
      if (em != null && fname != null && "" != fname) {
        val fopts = linkedMapOf<String, Any?>()
        fopts.putAll(em)
        fopts.remove("name")
        fmap[fname] = fopts
        featureorder.add(fname)
      }
    }
    opts["feature"] = fmap
  }
  addSecrets(cleancfg, opts)

  // Refused before validation: an option in a former form, at a former path,
  // retired, or one no scheme of the SDK reads, naming what to set now.
  val refused = Option.refusedOption(opts)
  if (refused != null) {
    throw cleanWith(cleancfg, SdkError(refused.code,
      "$sdkname: the ${refused.at} option ${refused.text}", ctx)) as SdkError
  }

  // Either switch puts the client in test mode; the mock transport is on
  // unless the caller switched the feature off itself.
  if (true == read(opts, "test.active") && null != Helpers.toMapAny(config["feature"])?.get("test") &&
    !Option.has(opts, Option.featurePath("test", "active"))) {
    place(opts, Option.featurePath("test", "active"), true)
  }

  // The chosen set's auth options and exchange sit beneath the caller's, as
  // the primary's do. A set of several schemes places each where the API
  // declares it.
  val chosen = authSet(ctx, cleancfg, config, options, opts, cfgopts, sdkname)
  val set = chosen?.first
  if (set != null) {
    val lone = Option.setSchemes(set).singleOrNull()
    val placed = if (lone != null) null else SCHEME_AUTH.firstOrNull { key ->
      read(options, "auth.$key").let { it != null && "" != it }
    }
    if (placed != null) {
      throw cleanWith(cleancfg, SdkError("set_placement",
        "$sdkname: the auth set '${set["name"]}' places each of its schemes where the API declares " +
          "it, so it takes no " + Option.path("auth.$placed") + " option", ctx)) as SdkError
    }
    val secretname = Option.walk(opts, Option.featurePath("secrets", "name"))
    if (lone == null && null != Helpers.toMapAny(config["feature"])?.get("secrets") &&
      secretname is String && "" != secretname) {
      throw cleanWith(cleancfg, SdkError("secrets_name",
        "$sdkname: the auth set '${set["name"]}' asks the secrets feature for each of its " +
          "credentials by its option's id, so it takes no " + Option.featurePath("secrets", "name") +
          " option", ctx)) as SdkError
    }
    val loneauth = Helpers.toMapAny(lone?.get("auth"))
    if (lone == null || loneauth != null) {
      cfgopts = schemeAuth(cfgopts, loneauth ?: linkedMapOf())
    }
    val exchanged = setExchange(config, cfgopts, set)
    config = exchanged.first
    cfgopts = exchanged.second
  }

  featureDefaults(config["feature"], opts, cfgopts)?.let { opts["feature"] = it }

  // A key naming a real utility member REPLACES it; anything else is attached
  // as a custom extra. Shelving everything in `custom` - a map nothing reads -
  // made `utility = mapOf("fetcher" to ...)`, the documented transport seam, a
  // silent no-op here while ts honoured it.
  val customUtils = Helpers.toMapAny(read(opts, "utility"))
  if (customUtils != null && ctx.utility != null) {
    for ((key, value) in customUtils) {
      if (!overrideUtil(ctx.utility!!, key, value)) {
        ctx.utility!!.custom[key] = value
      }
    }
  }

  // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE: add an option to the
  // model, and every ported target validates it. Already parsed, and shared:
  // makeOptions validates AGAINST the spec and writes into the options, never
  // into the spec.
  val optspec = Schema.optspec

  // Preserve system.fetch before validate.
  val sysFetch = read(opts, "system.fetch")

  // CLONE the config side: `config` is a process-wide singleton
  // (Config.sharedConfig), and the overlay keeps a map it does not replace,
  // so without this one client's options (headers, server, ...) are written
  // into the shared config and inherited by every client constructed afterwards.
  val beneath = Struct.clone(cfgopts)
  // A header of the caller's replaces the default of its name in any case.
  val own = (read(opts, "headers") as? Map<*, *>).orEmpty()
  Helpers.toMapAny(read(beneath, "headers"))?.let { dropHeaders(it, own.keys.map { name -> name.toString() }) }
  opts = overlay(beneath, opts) as MutableMap<String, Any?>
  for (entry in TYPED) {
    if (!Option.has(opts, entry.path)) {
      place(opts, entry.path, Struct.clone(entry.default))
    }
  }
  addSecrets(cleancfg, opts)

  val validated = try {
    Struct.validate(opts, givenOptspec(optspec, opts))
  } catch (err: RuntimeException) {
    // A rejection quotes the value it rejected.
    throw SdkError("options_invalid",
      cleanWith(cleancfg, err.message ?: err.toString()) as String, ctx)
  }
  opts = validated as MutableMap<String, Any?>

  if (sysFetch != null) {
    place(opts, Option.path("system.fetch"), sysFetch)
  }

  val authoff = false == read(opts, "auth.active")

  val testmode = true == read(opts, "test.active") || true == read(opts, "feature.test.active")

  // A feature's option is required only where that feature is active.
  val unset = if (testmode) null else Option.ENTRIES.firstOrNull { entry ->
    entry.required && Option.walk(opts, entry.path).let { it == null || "" == it } &&
      (entry.feature == null || featureActive(opts, entry.feature))
  }
  if (unset != null) {
    throw cleanWith(cleancfg, SdkError("option_required",
      "$sdkname: the ${unset.path} option is required", ctx)) as SdkError
  }

  // A server named by the caller gives the base URL, unless the caller gave
  // one, and its variables' defaults, beneath the caller's.
  val named = read(options, "server.name")
  var variables: Any? = read(opts, "server.variable")
  if (named is String) {
    val servers = (config["servers"] as? List<*>)?.mapNotNull { Helpers.toMapAny(it) } ?: listOf()
    val found = servers.firstOrNull { named == it["name"] }
    if (found == null) {
      val names = servers.mapNotNull { it["name"] as? String }
      throw cleanWith(cleancfg, SdkError("server_unknown",
        "$sdkname: no server is named '$named': the API declares " +
          (if (names.isEmpty()) "none" else names.joinToString(", ")), ctx)) as SdkError
    }
    val givenBase = read(options, "base")
    if (givenBase !is String || "" == givenBase) {
      place(opts, Option.path("base"), found["url"])
    }
    variables = overlay(Struct.clone(found["variables"] ?: linkedMapOf<String, Any?>()),
      sentForm(nameMap(read(options, "server.variable"))))
    place(opts, Option.path("server.variable"), variables)
  }

  // A templated base URL takes each {name} from the server variables. An empty
  // value cannot make a working URL, so it fails construction, except in test
  // mode, where it becomes test-<name>.
  val base = read(opts, "base")
  if (base is String && base.contains('{')) {
    val vars = variables as? Map<*, *>
    place(opts, Option.path("base"), SERVER_VAR.replace(base) { m ->
      val name = m.groupValues[1]
      val value = vars?.get(name) as? String ?: ""
      when {
        "" != value -> value
        testmode -> "test-$name"
        else -> throw cleanWith(cleancfg, SdkError("server_var_required",
          "$sdkname: the server variable '$name' is required: the API base URL is " +
            "'$base' — pass " + passed(Option.path("server.variable"), "{ $name: '...' }") +
            " in the SDK options", ctx)) as SdkError
      }
    })
  }

  // An active feature is one this SDK generates, or one an extend instance
  // carries (station's adopt path): the constructor can add no other.
  val generated = (Helpers.toMapAny(config["feature"])?.keys ?: setOf()).sorted()
  val extended = (read(opts, "extend") as? List<*>)?.filterIsInstance<Feature>()?.map { it.name }
    ?: listOf()
  val fmap = Helpers.toMapAny(opts["feature"]) ?: linkedMapOf()
  val unknown = fmap.keys.sorted().firstOrNull { fname ->
    true == Helpers.toMapAny(fmap[fname])?.get("active") &&
      fname !in generated && fname !in extended
  }
  if (unknown != null) {
    throw cleanWith(cleancfg, SdkError("feature_unknown",
      "$sdkname: no feature is named '$unknown': the SDK generates " +
        (if (generated.isEmpty()) "none" else generated.joinToString(", ")), ctx)) as SdkError
  }

  // Where the project requires its credential, a client is refused without
  // the chosen set's, unless auth is off, the client is in test mode, or the
  // secrets or station feature supplies it later. With none chosen, every set
  // is named.
  val required = configMaps(config, "sets").filter { ids(it["credential"]).isNotEmpty() }
  val credential = if (set != null) ids(set["credential"]).map { Option.path(it) }
    else ids(config["credential"])
  val missing = credential.filter { val v = Option.walk(opts, it); v !is String || "" == v }
  if (missing.isNotEmpty() && !authoff && !testmode && !secretsActive(opts)) {
    throw cleanWith(cleancfg, SdkError("auth_required",
      "$sdkname: the API requires a credential: " +
        (if ("first" == chosen?.second && 1 < required.size) "set " + required.joinToString(", or ") { s ->
          ids(s["credential"]).joinToString(" and ") { "`" + Option.path(it) + "`" }
        } else "set the ${missing.joinToString(" and ")} option" + (if (1 < missing.size) "s" else "")) +
        ", or, for a client that calls only endpoints needing no credential, set " +
        Option.path("auth.active") + " to false", ctx)) as SdkError
  }

  if (set != null && !authoff) {
    place(opts, Option.path("auth.scheme"), set["name"])
    val signs = Option.setSchemes(set).firstOrNull { "hmac" == it["kind"] }
    if (ids(set["credential"]).isNotEmpty() && signs != null && !testmode &&
      true != read(opts, "feature.hmac.active")) {
      throw cleanWith(cleancfg, SdkError("hmac_inactive",
        "$sdkname: the auth scheme '${signs["name"]}' signs every request, and the hmac feature " +
          "that signs " + (if ("hmac" in generated) "is not active: set " +
            Option.featurePath("hmac", "active") + ", or" else "is not in this SDK:") +
          " choose another scheme with " + Option.path("auth.scheme"), ctx)) as SdkError
    }
  }

  // Resolve the feature add-order: an explicit list order (above) wins, and
  // the names it leaves out follow it test-first, then sorted, so the outcome
  // is deterministic and `test` is the base transport of a map. A feature
  // this SDK generates is placed too where its switch sits outside the map.
  run {
    val listed = Helpers.toMapAny(opts["feature"])?.keys?.toList() ?: listOf()
    val names = (listed + generated.filter { n ->
      n !in listed && true == read(opts, "feature.$n.active")
    }).filter { it !in featureorder }.sorted()
    val rest = mutableListOf<String>()
    if (names.contains("test")) {
      rest.add("test")
      rest.addAll(names.filter { "test" != it })
    } else {
      rest.addAll(names)
    }
    // Station special case, mirroring test's: its transport wrap must
    // sit immediately outside the base transport (inside every other
    // transport wrap), so map-form activation hoists it to just after
    // test - or first, when no test entry exists. Without this the
    // sorted default would init station last and wrap OUTSIDE the
    // recording features, turning its wire-truth events into fiction.
    val si = rest.indexOf("station")
    if (0 <= si) {
      rest.removeAt(si)
      rest.add(rest.indexOf("test") + 1, "station")
    }
    featureorder.addAll(rest)
  }

  // Beside the options, not in them: options() hands them to callers.
  ctx.cleancfg = cleancfg

  // Again over the merged result: the config's own defaults can carry one.
  registerSensitive(cleancfg, settings(opts))

  // Last, once the options are final: each is read here, once, by its path.
  val server = linkedMapOf<String, Any?>(
    "base" to read(options, "base").let { it is String && it.isNotEmpty() },
    "variable" to Struct.clone(ownVariables(options)))
  ctx.optable = Option.makeOptionTable(opts, featureorder, testmode,
    if (set == null || authoff) null else Struct.clone(set) as Map<String, Any?>,
    Option.allowSet(read(opts, "allow.method")), Option.allowSet(read(opts, "allow.op")),
    server)

  return opts
}


// The over values on base, which it changes: maps merge at every depth, and
// anything else, a list among them, replaces what is beneath it.
@Suppress("UNCHECKED_CAST")
internal fun overlay(base: Any?, over: Any?): Any? {
  if (over == null) {
    return base
  }
  if (base !is Map<*, *> || over !is Map<*, *>) {
    return over
  }
  val out = base as? MutableMap<String, Any?> ?: LinkedHashMap(base as Map<String, Any?>)
  for ((key, value) in over) {
    out[key as String] = if (value == null) null else overlay(out[key], value)
  }
  return out
}


// The maps a config lists under a key.
private fun configMaps(config: Map<String, Any?>, key: String): List<Map<String, Any?>> =
  (config[key] as? List<*>)?.mapNotNull { Helpers.toMapAny(it) } ?: listOf()

// The option ids, or paths, a list holds.
private fun ids(list: Any?): List<String> = (list as? List<*>)?.filterIsInstance<String>() ?: listOf()

// The caller's set, else the named server's, else the default server's where
// the caller gave no base; else the first set whose every scheme has what it
// sends with; else the first. With how it was chosen: by name, by the values
// its records hold, or as the first.
internal fun authSet(ctx: Context, cleancfg: CleanConfig, config: Map<String, Any?>,
  given: Map<String, Any?>, opts: Map<String, Any?>, cfgopts: Map<String, Any?>,
  sdkname: String): Pair<Map<String, Any?>, String>? {
  val sets = configMaps(config, "sets")
  if (false == read(given, "auth.active") || sets.isEmpty()) {
    return null
  }

  val servers = configMaps(config, "servers")
  val named = read(given, "server.name")
  val givenBase = read(given, "base")
  val server = when {
    named is String -> servers.firstOrNull { named == it["name"] }
    givenBase !is String || "" == givenBase -> servers.firstOrNull()
    else -> null
  }
  val asked = read(given, "auth.scheme")
  val name = if (asked is String && "" != asked) asked else
    (server?.get("set") as? String) ?: (server?.get("scheme") as? String)
  if (name != null && "" != name) {
    return namedSet(ctx, cleancfg, sets, name, sdkname) to "name"
  }

  fun value(id: Any?): Boolean {
    if (id !is String) {
      return false
    }
    val v = read(opts, id) ?: read(cfgopts, id)
    return v is String && "" != v
  }
  val met = sets.firstOrNull { set -> Option.setSchemes(set).all { schemeMet(it, ::value) } }
  return if (met != null) met to "met" else sets[0] to "first"
}


// A scheme has what it sends with: every slot's credential, or for a kind
// that refreshes its token, the token or what refreshes it.
private fun schemeMet(scheme: Map<String, Any?>, value: (Any?) -> Boolean): Boolean {
  val slot = Helpers.toMapAny(scheme["slot"]) ?: linkedMapOf()
  return when (scheme["kind"]) {
    "client" -> value(slot["token"]) || (value(slot["id"]) && value(slot["secret"]))
    "refresh" -> value(slot["token"]) || value(slot["refresh"])
    else -> slot.values.all(value)
  }
}


// A set by its name, its schemes' names joined by + in any order, else the
// set a declared scheme, or a kind only one scheme has, is sent alone in.
private fun namedSet(ctx: Context, cleancfg: CleanConfig, sets: List<Map<String, Any?>>,
  name: String, sdkname: String): Map<String, Any?> {
  fun nameOf(node: Map<String, Any?>?): String = node?.get("name") as? String ?: ""
  fun key(n: String): String = n.split("+").sorted().joinToString("+")
  val found = sets.firstOrNull { key(name) == key(nameOf(it)) }
  if (found != null) {
    return found
  }

  val schemes = sets.flatMap { Option.setSchemes(it) }
  val kinded = schemes.filter { name == it["kind"] }.map { nameOf(it) }.distinct()
  val scheme = if (schemes.any { name == nameOf(it) }) name else kinded.singleOrNull()
  fun holding(names: List<String>): List<String> =
    sets.filter { set -> Option.setSchemes(set).any { nameOf(it) in names } }.map { nameOf(it) }

  if (scheme != null) {
    val alone = sets.firstOrNull { set ->
      Option.setSchemes(set).let { 1 == it.size && scheme == nameOf(it[0]) }
    }
    if (alone != null) {
      return alone
    }
    val sending = holding(listOf(scheme))
    throw cleanWith(cleancfg, SdkError("scheme_unknown",
      "$sdkname: no set sends the auth scheme '$scheme' alone: name " +
        (if (1 == sending.size) "the set " else "one of the sets ") +
        sending.joinToString(", ") { "'$it'" }, ctx)) as SdkError
  }

  if (1 < kinded.size) {
    throw cleanWith(cleancfg, SdkError("scheme_ambiguous",
      "$sdkname: the API declares ${kinded.size} '$name' schemes: name one of " +
        holding(kinded).joinToString(", "), ctx)) as SdkError
  }

  val names = sets.map { nameOf(it) }.filter { "" != it }
  throw cleanWith(cleancfg, SdkError("scheme_unknown",
    "$sdkname: no auth scheme is named '$name': the API declares " +
      (if (names.isEmpty()) "none" else names.joinToString(", ")), ctx)) as SdkError
}


// The chosen set's exchange in the feature's options, where the model's hold
// the primary's. A key bound to an option of its own goes to that option.
// Copies: the config is the one every client starts from.
@Suppress("UNCHECKED_CAST")
private fun setExchange(config: Map<String, Any?>, cfgopts: MutableMap<String, Any?>,
  set: Map<String, Any?>): Pair<Map<String, Any?>, MutableMap<String, Any?>> {
  val scheme = Option.setSchemes(set).firstOrNull { Helpers.toMapAny(it["exchange"]) != null }
  val exchange = Helpers.toMapAny(scheme?.get("exchange"))
  val feature = Helpers.toMapAny(config["feature"])
  val secrets = Helpers.toMapAny(feature?.get("secrets"))
  val fopts = Helpers.toMapAny(secrets?.get("options"))
  if (exchange == null || feature == null || secrets == null || fopts == null) {
    return config to cfgopts
  }
  val block = Option.featurePath("secrets", "exchange")
  val own = linkedMapOf<String, Any?>()
  var placed = cfgopts
  for ((key, value) in exchange) {
    val bound = if ("scope" == key) Helpers.toMapAny(scheme?.get("slot"))?.get("scope") as? String else null
    val at = if (bound != null) Option.path(bound) else Option.featurePath("secrets", "exchange.$key")
    if ("$block.$key" == at) {
      own[key] = Struct.clone(value)
    } else {
      if (placed === cfgopts) {
        placed = Struct.clone(cfgopts) as MutableMap<String, Any?>
      }
      place(placed, at, Struct.clone(value))
    }
  }
  val options = LinkedHashMap(fopts)
  options["exchange"] = overlay(Struct.clone(fopts["exchange"] ?: linkedMapOf<String, Any?>()), own)
  val withsecrets = LinkedHashMap(secrets).also { it["options"] = options }
  val withfeature = LinkedHashMap(feature).also { it["secrets"] = withsecrets }
  return LinkedHashMap(config).also { it["feature"] = withfeature } to placed
}


// A copy of the config's options with the primary's auth options replaced by
// the scheme's, each at its option's path.
@Suppress("UNCHECKED_CAST")
private fun schemeAuth(cfgopts: Map<String, Any?>, auth: Map<String, Any?>): MutableMap<String, Any?> {
  val out = Struct.clone(cfgopts) as MutableMap<String, Any?>
  for (key in SCHEME_AUTH) {
    val value = auth[key]
    if (value == null) {
      remove(out, Option.path("auth.$key"))
    } else {
      place(out, Option.path("auth.$key"), value)
    }
  }
  return out
}


// An option's value at its path in a map, by its id.
private fun read(map: Any?, id: String): Any? = Option.walk(map, Option.path(id))

// The caller's own variables, else the option's own default; never the base URL's.
private fun ownVariables(given: Map<String, Any?>): Any? {
  val own = read(given, "server.variable")
  val entry = Option.OPTION["server.variable"]
  return if (null == own && null != entry && entry.active) entry.default else own
}

private fun addSecrets(cleancfg: CleanConfig, opts: Map<String, Any?>) {
  for (entry in SECRETS) {
    addSecret(cleancfg, Option.walk(opts, entry.path))
  }
}

// A value as a caller passes it at a path: `{ a: { b: value } }`.
private fun passed(path: String, value: String): String =
  path.split(".").foldRight(value) { key, inner -> "{ $key: $inner }" }

// Sets a value at a path, making the maps absent on the way. A value on the
// way that is not a map is left for validation to refuse.
@Suppress("UNCHECKED_CAST")
private fun place(map: MutableMap<String, Any?>, path: String, value: Any?) {
  val keys = path.split(".")
  var node = map
  for (key in keys.dropLast(1)) {
    val next = node[key]
    node = when (next) {
      is MutableMap<*, *> -> next as MutableMap<String, Any?>
      is Map<*, *> -> LinkedHashMap(next as Map<String, Any?>).also { node[key] = it }
      null -> linkedMapOf<String, Any?>().also { node[key] = it }
      else -> return
    }
  }
  node[keys.last()] = value
}

@Suppress("UNCHECKED_CAST")
private fun remove(map: MutableMap<String, Any?>, path: String) {
  val dot = path.lastIndexOf('.')
  val parent = if (dot < 0) map else Option.walk(map, path.substring(0, dot))
  (parent as? MutableMap<String, Any?>)?.remove(path.substring(dot + 1))
}

// The options registration reads: without the clean settings, wherever the
// model places them.
private fun settings(map: Map<String, Any?>): Map<String, Any?> =
  CLEAN_PATHS.fold(map) { out, path -> withoutPath(out, path) }

// A copy without the value at a path, copying each map on the way.
@Suppress("UNCHECKED_CAST")
private fun withoutPath(map: Map<String, Any?>, path: String): Map<String, Any?> {
  val dot = path.indexOf('.')
  val key = if (dot < 0) path else path.substring(0, dot)
  val value = map[key]
  if (!map.containsKey(key) || (dot >= 0 && value !is Map<*, *>)) {
    return map
  }
  val out = LinkedHashMap(map)
  if (dot < 0) {
    out.remove(key)
  } else {
    out[key] = withoutPath(value as Map<String, Any?>, path.substring(dot + 1))
  }
  return out
}


// The spec less the optional entries the options leave out, one per set:
// validating their alternatives is the bulk of a client's construction.
private val GIVEN_OPTSPEC =
  java.util.concurrent.ConcurrentHashMap<List<List<String>>, MutableMap<String, Any?>>()

@Suppress("UNCHECKED_CAST")
private fun givenOptspec(optspec: MutableMap<String, Any?>, opts: Any?): MutableMap<String, Any?> {
  val top = unusedOptional(optspec, opts)
  val named = unusedOptional(optspec["feature"], Struct.getprop(opts, "feature", null))
  if (top.isEmpty() && named.isEmpty()) {
    return optspec
  }
  return GIVEN_OPTSPEC.computeIfAbsent(listOf(top, named)) {
    val spec = Struct.clone(optspec) as MutableMap<String, Any?>
    top.forEach { spec.remove(it) }
    (spec["feature"] as? MutableMap<String, Any?>)?.let { feature -> named.forEach { feature.remove(it) } }
    spec
  }
}

// An absent value gives no keys. A map spec left with no named key validates
// as open, unless its `$CHILD` names every given key anyway.
private fun unusedOptional(spec: Any?, given: Any?): List<String> {
  val gmap = (given ?: linkedMapOf<String, Any?>()) as? Map<*, *>
  if (spec !is Map<*, *> || gmap == null) {
    return listOf()
  }
  val drop = mutableListOf<String>()
  var named = false
  for (key in Struct.keysof(spec)) {
    if (key.contains('$')) {
      continue
    }
    if (!gmap.containsKey(key) && optionalEntry(spec[key])) {
      drop.add(key)
    } else {
      named = true
    }
  }
  return if (named || Struct.haskey(spec, "`\$CHILD`")) drop else listOf()
}

// [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
private fun optionalEntry(spec: Any?): Boolean {
  val count = Struct.getelem(spec, 1, null)
  val least = Struct.getprop(count, "min", null)
  return Struct.islist(spec) && "`\$NOF`" == Struct.getelem(spec, 0, null) &&
    "`\$NIL`" == Struct.getelem(spec, -1, null) && count is Map<*, *> && 1 == count.size &&
    least is Number && 1.0 == least.toDouble()
}

// Whether a feature starts: its switch may sit outside the feature map.
private fun starts(name: String, dflt: Map<String, Any?>, opts: Map<String, Any?>,
    cfgopts: Map<String, Any?>): Boolean {
  val path = Option.featurePath(name, "active")
  return true == (Option.walk(opts, path) ?: Option.walk(cfgopts, path) ?: dflt["active"])
}

// The model's options for a feature sit beneath the caller's: maps merge at
// every depth, and a list or a scalar the caller sets replaces the default whole.
@Suppress("UNCHECKED_CAST")
internal fun featureDefaults(cfgfeature: Any?, opts: Map<String, Any?>,
    cfgopts: Map<String, Any?>): MutableMap<String, Any?>? {
  val feature = opts["feature"]
  if (feature != null && feature !is Map<*, *>) {
    return null
  }
  val out = linkedMapOf<String, Any?>()
  (feature as? Map<String, Any?>)?.let { out.putAll(it) }
  for ((name, fdef) in Helpers.toMapAny(cfgfeature) ?: emptyMap<String, Any?>()) {
    val dflt = Helpers.toMapAny(Helpers.toMapAny(fdef)?.get("options")) ?: continue
    val given = out[name]
    if ((given == null && !starts(name, dflt, opts, cfgopts)) || (given != null && given !is Map<*, *>)) {
      continue
    }
    out[name] = overlay(Struct.clone(dflt), given)
  }
  return out
}


/**
 * Replaces one utility member from `options.utility`, matching the ts
 * reference: a key naming a real member REPLACES it, and any other key is
 * attached as a custom extra. Returns false when the key names no member or
 * the value is not that member's type, so the caller keeps it in `custom`.
 *
 * REFLECTION, NOT A KEYED SWITCH. The go and java ports list every member by
 * hand and carry a "keep this in step with registerAll" warning, because a
 * utility added to one list and not the other is overridable there and not
 * here. The field set is readable off the class, so the list cannot drift.
 *
 * Kotlin function types erase to FunctionN, so `isInstance` checks arity and
 * not the full signature - the same limit java's port documents. A wrongly
 * shaped value of the right arity is accepted, exactly as the dynamic donors
 * accept whatever they are given.
 *
 * Only a PUBLIC name may replace a member: public utility names are camelCase
 * and carry no underscore, so an underscore means the caller named something
 * of their own rather than a member.
 */
internal fun overrideUtil(utility: Utility, key: String, value: Any?): Boolean {
  if (key.isEmpty() || key.contains('_') || "custom" == key) {
    return false
  }
  if (null == value) {
    return false
  }

  val field = try {
    Utility::class.java.getDeclaredField(key)
  } catch (e: NoSuchFieldException) {
    return false
  }

  if (!field.type.isInstance(value)) {
    return false
  }

  field.isAccessible = true
  @Suppress("UNCHECKED_CAST")
  field.set(utility, if ("fetcher" == key) callerFetcher(value as KOTLINPACKAGE.core.FetcherFn) else value)
  return true
}


// An exception the caller's own fetcher threw, which the SDK error keeps as
// its cause: the caller wrote that code, so it is not cleaned.
internal class CallerFetchError(err: RuntimeException) :
  RuntimeException(err.message, err, false, false)

internal fun callerFetcher(fn: KOTLINPACKAGE.core.FetcherFn): KOTLINPACKAGE.core.FetcherFn =
  { ctx, fullurl, fetchdef ->
    try {
      fn(ctx, fullurl, fetchdef)
    } catch (err: KOTLINPACKAGE.core.SdkError) {
      throw err
    } catch (err: RuntimeException) {
      throw CallerFetchError(err)
    }
  }

// The caller's exception, wherever the chain holds it, kept only when its
// printed trace holds nothing clean would mask: a cause reaches every log.
internal fun callerCause(ctx: KOTLINPACKAGE.core.Context, err: Throwable?): Throwable? =
  generateSequence(err) { at -> at.cause?.takeIf { it !== at } }
    .firstOrNull { it is CallerFetchError }?.cause
    ?.takeIf { val text = it.stackTraceToString(); text == clean(ctx, text) }
