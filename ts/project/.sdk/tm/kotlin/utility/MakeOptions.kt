package KOTLINPACKAGE.utility

import KOTLINPACKAGE.core.Context
import KOTLINPACKAGE.core.Feature
import KOTLINPACKAGE.core.Helpers
import KOTLINPACKAGE.core.Schema
import KOTLINPACKAGE.core.SdkError
import KOTLINPACKAGE.core.Utility
import KOTLINPACKAGE.utility.struct.Struct

// A {name} placeholder in a templated server URL (an OpenAPI server variable).
private val SERVER_VAR = Regex("\\{([A-Za-z0-9_]+)\\}")

// The secrets feature supplies the credential at the transport, after the
// construction check and the auth step.
internal fun secretsActive(options: Map<String, Any?>): Boolean =
  true == Struct.getpath(options, listOf("feature", "secrets", "active"))

@Suppress("UNCHECKED_CAST")
fun makeOptions(ctx: Context): MutableMap<String, Any?> {
  var options = ctx.options
  if (options == null) {
    options = linkedMapOf()
  }

  // Merge utility overrides from options onto the utility object.
  // Read from original options before clone for parity with the donors.
  //
  // A key naming a real utility member REPLACES it; anything else is attached
  // as a custom extra. Shelving everything in `custom` - a map nothing reads -
  // made `utility = mapOf("fetcher" to ...)`, the documented transport seam, a
  // silent no-op here while ts honoured it.
  val customUtils = Helpers.toMapAny(options["utility"])
  if (customUtils != null && ctx.utility != null) {
    for ((key, value) in customUtils) {
      if (!overrideUtil(ctx.utility!!, key, value)) {
        ctx.utility!!.custom[key] = value
      }
    }
  }

  // `auth: null` is the documented way to disable auth outright, and
  // PrepareAuth honours it before it ever reads the apikey. It cannot survive
  // validate: depending on the struct port a stored null is either REPLACED
  // by the optspec default - transmitting the credential the caller withheld
  // - or REJECTED outright. Withhold the key for validate, then put the null
  // back. Same fix as ts/js/go makeOptions.
  //
  // Suppliedness cannot be recovered after validate, hence here, and it must
  // tell an ABSENT auth from a present null: containsKey rather than a null
  // check on the value, which cannot distinguish them.
  val authSuppressed = options.containsKey("auth") && null == options["auth"]

  var config = ctx.config
  if (config == null) {
    config = linkedMapOf()
  }
  var cfgopts = Helpers.toMapAny(config["options"])
  if (cfgopts == null) {
    cfgopts = linkedMapOf()
  }

  // The secret registry exists BEFORE validation, fed from the raw input, so
  // the constructor's own rejection of a mistyped credential is clean too.
  // Both clean blocks are cloned for the reason the options merge below is,
  // and an absent one is left out: merge lets a null replace everything.
  val cleanblocks = listOf(Helpers.toMapAny(cfgopts["clean"]), Helpers.toMapAny(options["clean"]))
  val cleanmerge = mutableListOf<Any?>(linkedMapOf<String, Any?>(), Struct.clone(Schema.optspec["clean"]))
  for (block in cleanblocks.filterNotNull()) {
    cleanmerge.add(Struct.clone(block))
  }
  val cleancfg = makeCleanConfig(Struct.merge(cleanmerge))
  registerSensitive(cleancfg, options - "clean")
  for (block in cleanblocks) {
    for (raw in splitvalues(block?.get("values"))) {
      registerValue(cleancfg, raw)
    }
  }

  val mainName = Struct.getpath(config, listOf("main", "name"))
  val sdkname = if (mainName is String && "" != mainName) mainName else "SDK"

  // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
  val scheme = authScheme(ctx, cleancfg, config, options, sdkname)
  val schemeAuth = Helpers.toMapAny(scheme?.get("auth"))
  if (schemeAuth != null) {
    cfgopts = LinkedHashMap(cfgopts).also { it["auth"] = schemeAuth }
  }

  var opts = Struct.clone(options) as MutableMap<String, Any?>

  if (authSuppressed) {
    opts.remove("auth")
  }

  // Feature add-order. options.feature may be given as an ordered LIST of
  // { name, active, ...opts } entries (the list position IS the order in which
  // features are added), or as a { name: {opts} } map. Normalize a list to a
  // map (so merge/validate/init are unchanged) and remember the explicit
  // order; a map defaults to test-first so the `test` mock transport is
  // installed as the base of the transport wrapper chain.
  val featureorder = mutableListOf<Any?>()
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

  featureDefaults(config["feature"], opts["feature"])?.let { opts["feature"] = it }

  // THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
  //
  // Built from the model: `main.kit.optspec` for the standard options, plus
  // one entry per feature this target carries, from that feature's own
  // `config.options` / `config.optspec`. Editing this file to add an option
  // would put it back where it was — one of twenty hand-maintained copies of
  // a schema nothing cross-checked — so add it to the model instead and every
  // ported target validates it.
  //
  // Already parsed, and shared: makeOptions validates AGAINST the spec and
  // writes into the options, never into the spec.
  val optspec = Schema.optspec

  // Preserve system.fetch before merge/validate.
  var sysFetch = Struct.getpath(opts, listOf("system", "fetch"))
  if (sysFetch === Struct.UNDEF) {
    sysFetch = null
  }

  val mergeList = mutableListOf<Any?>()
  mergeList.add(linkedMapOf<String, Any?>())
  // CLONE the config side: `config` is a process-wide singleton
  // (Config.sharedConfig) and merge uses its nested maps as merge TARGETS, so
  // without this one client's options (headers, server, ...) are written into
  // the shared config and inherited by every client constructed afterwards.
  mergeList.add(Struct.clone(cfgopts))
  mergeList.add(opts)
  val merged = Struct.merge(mergeList)

  val validated = try {
    Struct.validate(merged, givenOptspec(optspec, merged))
  } catch (err: RuntimeException) {
    // A rejection quotes the value it rejected.
    throw SdkError("options_invalid",
      cleanWith(cleancfg, err.message ?: err.toString()) as String, ctx)
  }
  opts = validated as MutableMap<String, Any?>

  // Restore the suppression the optspec default would otherwise erase.
  if (authSuppressed) {
    opts["auth"] = null
  }

  // Restore system.fetch.
  if (sysFetch != null) {
    val sys = Helpers.toMapAny(opts["system"])
    if (sys != null) {
      sys["fetch"] = sysFetch
    } else {
      val sm = linkedMapOf<String, Any?>()
      sm["fetch"] = sysFetch
      opts["system"] = sm
    }
  }

  val testmode = true == Struct.getpath(opts, listOf("test", "active")) ||
    true == Struct.getpath(opts, listOf("feature", "test", "active"))

  // A server named by the caller gives the base URL, unless the caller gave
  // one, and its own variables' defaults.
  var server = Helpers.toMapAny(opts["server"])
  val given = options["server"]
  if (given is String) {
    val servers = (config["servers"] as? List<*>)?.mapNotNull { Helpers.toMapAny(it) } ?: listOf()
    val named = servers.firstOrNull { given == it["name"] }
    if (named == null) {
      val names = servers.mapNotNull { it["name"] as? String }
      throw cleanWith(cleancfg, SdkError("server_unknown",
        "$sdkname: no server is named '$given': the API declares " +
          (if (names.isEmpty()) "none" else names.joinToString(", ")), ctx)) as SdkError
    }
    val givenBase = options["base"]
    if (givenBase !is String || "" == givenBase) {
      opts["base"] = named["url"]
    }
    server = Helpers.toMapAny(named["variables"])
  }

  // A templated base URL takes each {name} from the server variables. An empty
  // value cannot make a working URL, so it fails construction, except in test
  // mode, where it becomes test-<name>.
  val base = opts["base"]
  if (base is String && base.contains('{')) {
    opts["base"] = SERVER_VAR.replace(base) { m ->
      val name = m.groupValues[1]
      val value = server?.get(name) as? String ?: ""
      when {
        "" != value -> value
        testmode -> "test-$name"
        else -> throw SdkError("server_var_required",
          "$sdkname: the server variable '$name' is required: the API base URL is " +
            "'$base' - pass \"server\" to mapOf(\"$name\" to \"...\") in the SDK options", ctx)
      }
    }
  }

  // An active feature is one this SDK generates, or one an extend instance
  // carries (station's adopt path): the constructor can add no other.
  val generated = (Helpers.toMapAny(config["feature"])?.keys ?: setOf()).sorted()
  val extended = (opts["extend"] as? List<*>)?.filterIsInstance<Feature>()?.map { it.name } ?: listOf()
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

  // Refused without the credential the scheme needs, unless auth is off,
  // the client is in test mode, or the secrets feature supplies it later.
  val missing = ((scheme?.get("credential") as? List<*>) ?: (config["credential"] as? List<*>)
    ?: listOf<Any?>())
    .filterIsInstance<String>()
    .filter { val v = opts[it]; v !is String || "" == v }
  if (missing.isNotEmpty() && !authSuppressed && !testmode && !secretsActive(opts)) {
    throw cleanWith(cleancfg, SdkError("auth_required",
      "$sdkname: the API requires a credential: set the ${missing.joinToString(" and ")} option" +
        (if (1 < missing.size) "s" else "") + ", or, for a client that calls only endpoints " +
        "needing no credential, pass \"auth\" to null", ctx)) as SdkError
  }

  if (scheme != null && !authSuppressed) {
    Helpers.toMapAny(opts["auth"])?.put("scheme", scheme["name"])
    if ("hmac" == scheme["kind"] && !testmode &&
      true != Struct.getpath(opts, listOf("feature", "hmac", "active"))) {
      throw cleanWith(cleancfg, SdkError("hmac_inactive",
        "$sdkname: the auth scheme '${scheme["name"]}' signs every request, and the hmac feature " +
          "that signs " + (if ("hmac" in generated) "is not active: set feature.hmac.active, or"
          else "is not in this SDK:") + " choose another scheme with auth.scheme", ctx)) as SdkError
    }
  }

  // Resolve the feature add-order: an explicit list order (above) wins, and
  // the names it leaves out follow it test-first, then sorted, so the outcome
  // is deterministic and `test` is the base transport of a map.
  run {
    val fmap = Helpers.toMapAny(opts["feature"])
    val names = (fmap?.keys?.filter { !featureorder.contains(it) }?.toMutableList()
      ?: mutableListOf()).also { it.sort() }
    val rest = mutableListOf<Any?>()
    if (names.contains("test")) {
      rest.add("test")
      for (n in names) {
        if ("test" != n) {
          rest.add(n)
        }
      }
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

  val derived = linkedMapOf<String, Any?>()
  derived["featureorder"] = featureorder
  derived["testmode"] = testmode
  if (scheme != null && !authSuppressed) {
    derived["scheme"] = Struct.clone(scheme)
  }
  opts["__derived__"] = derived

  // Beside the options, not in them: optionsMap hands them to callers.
  ctx.cleancfg = cleancfg

  // Again over the merged result: the config's own defaults can carry one.
  registerSensitive(cleancfg, opts - "clean" - "__derived__")

  return opts
}


// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
internal fun authScheme(ctx: Context, cleancfg: CleanConfig, config: Map<String, Any?>,
  given: Map<String, Any?>, sdkname: String): Map<String, Any?>? {
  val schemes = (config["schemes"] as? List<*>)?.mapNotNull { Helpers.toMapAny(it) } ?: listOf()
  if ((given.containsKey("auth") && null == given["auth"]) || schemes.isEmpty()) {
    return null
  }

  val servers = (config["servers"] as? List<*>)?.mapNotNull { Helpers.toMapAny(it) } ?: listOf()
  val givenServer = given["server"]
  val givenBase = given["base"]
  val server = when {
    givenServer is String -> servers.firstOrNull { givenServer == it["name"] }
    givenBase !is String || "" == givenBase -> servers.firstOrNull()
    else -> null
  }
  val asked = (given["auth"] as? Map<*, *>)?.get("scheme")
  val name = if (asked is String && "" != asked) asked else server?.get("scheme") as? String
  if (name == null || "" == name) {
    return schemes[0]
  }

  // A declared name, else a kind exactly one scheme has.
  val kinded = schemes.filter { name == it["kind"] }
  val found = schemes.firstOrNull { name == it["name"] } ?: (if (1 == kinded.size) kinded[0] else null)
  val names = schemes.mapNotNull { it["name"] as? String }.filter { "" != it }
  if (found == null && 1 < kinded.size) {
    throw cleanWith(cleancfg, SdkError("scheme_ambiguous",
      "$sdkname: the API declares ${kinded.size} '$name' schemes: name one of " +
        kinded.joinToString(", ") { it["name"].toString() }, ctx)) as SdkError
  }
  if (found == null) {
    throw cleanWith(cleancfg, SdkError("scheme_unknown",
      "$sdkname: no auth scheme is named '$name': the API declares " +
        (if (names.isEmpty()) "none" else names.joinToString(", ")), ctx)) as SdkError
  }

  // PrepareAuth places a credential where the primary scheme does, and nowhere else.
  fun where(auth: Any?): String =
    (Struct.getprop(auth, "in", null) as? String)?.takeIf { "" != it } ?: "header"
  val primary = where(Struct.getpath(config, listOf("options", "auth")))
  if ("hmac" != found["kind"] && where(found["auth"]) != primary) {
    throw cleanWith(cleancfg, SdkError("scheme_placement",
      "$sdkname: the auth scheme '$name' sends its credential in the ${where(found["auth"])}, " +
        "and this client places one in the $primary", ctx)) as SdkError
  }

  return found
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

// The model's options for a feature sit beneath the caller's, key by key: a
// key the caller sets replaces the default whole, so a list is never merged.
@Suppress("UNCHECKED_CAST")
internal fun featureDefaults(cfgfeature: Any?, feature: Any?): MutableMap<String, Any?>? {
  if (feature != null && feature !is Map<*, *>) {
    return null
  }
  val out = linkedMapOf<String, Any?>()
  (feature as? Map<String, Any?>)?.let { out.putAll(it) }
  for ((name, fdef) in Helpers.toMapAny(cfgfeature) ?: emptyMap<String, Any?>()) {
    val dflt = Helpers.toMapAny(Helpers.toMapAny(fdef)?.get("options")) ?: continue
    val given = out[name]
    if ((given == null && true != dflt["active"]) || (given != null && given !is Map<*, *>)) {
      continue
    }
    val merged = linkedMapOf<String, Any?>()
    merged.putAll(Struct.clone(dflt) as Map<String, Any?>)
    (given as? Map<String, Any?>)?.let { merged.putAll(it) }
    out[name] = merged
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
