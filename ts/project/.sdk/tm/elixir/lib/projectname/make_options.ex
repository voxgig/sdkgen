# ProjectName SDK utility: make_options

defmodule ProjectName.MakeOptions do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Clean, Utility}
  alias ProjectName.Option, as: O

  @clean ["active", "keys", "values", "mask", "hint", "min"]

  # The auth options a scheme sets, by the key after `auth.` in each option's id.
  @scheme_auth ["prefix", "basic", "in", "name"]

  # A credential is one by its record, wherever the model moves it.
  @secrets Enum.filter(O.entries(), &(&1["active"] == true and &1["secret"] == true))

  # The secrets feature supplies the credential at the transport, after the
  # construction check and the auth step.
  def secrets_active(options), do: O.secrets_active?(S.jm(["options", options]))

  # Public camelCase option key -> snake_case utility member name, or nil
  # when the key is not a public name (see map_utility).
  defp util_member(key) when is_binary(key) do
    if String.contains?(key, "_") do
      nil
    else
      String.replace(key, ~r/([A-Z])/, "_\\1") |> String.downcase()
    end
  end

  defp util_member(_key), do: nil

  @spec make_options_impl(Utility.vmap()) :: Utility.vmap()
  def make_options_impl(ctx) do
    options = H.or_(S.getprop(ctx, "options"), S.jm([]))

    # `auth` nil is the documented way to disable auth outright. A stored null
    # reads as "no value" to validate, so the optspec's `auth` default would
    # fire and send the credential the caller withheld: the key is withheld
    # from validate and the nil put back after it. keysof, since haskey
    # cannot tell an absent key from a stored null.
    auth_path = O.path("auth")
    auth_suppressed = O.present?(options, auth_path) and O.walk(options, auth_path) == nil

    opts = S.clone(options)
    opts = if S.ismap(opts), do: opts, else: S.jm([])
    if auth_suppressed, do: drop(opts, auth_path)

    config = H.or_(S.getprop(ctx, "config"), S.jm([]))
    co = S.getprop(config, "options")
    cfgopts = if S.ismap(co), do: co, else: S.jm([])

    mn = S.getpath(config, "main.name")
    sdkname = if is_binary(mn) and mn != "", do: mn, else: "SDK"

    # THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE: `ProjectName.Schema.optspec/0`
    # comes from the option records and each feature's own options. Add an
    # option to the model, never to this file.
    optspec = ProjectName.Schema.optspec()

    # The registry exists BEFORE validation, so rejecting a mistyped credential
    # is clean too. An absent setting is left out, or it would erase the defaults.
    cleanraw = S.jm([])

    Enum.each([optspec, cfgopts, opts], fn src ->
      Enum.each(@clean, fn key ->
        val = read(src, "clean." <> key)
        if val != nil, do: S.setprop(cleanraw, key, val)
      end)
    end)

    cleancfg = Clean.make_clean_config(cleanraw)
    cleanctx = S.jm(["cleancfg", cleancfg])
    Clean.clean_add_sensitive(cleanctx, settings(opts))

    Enum.each([cfgopts, opts], fn src ->
      Enum.each(Clean.splitvalues(read(src, "clean.values")), &Clean.clean_add_impl(cleanctx, &1))
    end)

    # Feature add-order. options.feature may be given as an ordered LIST of
    # {name, active, ...opts} entries (list position = add order) or a
    # {name => {opts}} map. A list becomes a map, and its order is kept.
    feature_raw = S.getprop(opts, "feature")

    explicit_order =
      if S.islist(feature_raw) and S.size(feature_raw) > 0 do
        fmap = S.jm([])

        order =
          Enum.reduce(0..(S.size(feature_raw) - 1), [], fn i, acc ->
            entry = S.getelem(feature_raw, i)
            nm = if S.ismap(entry), do: S.getprop(entry, "name"), else: nil

            if is_binary(nm) do
              fopts = S.clone(entry)
              S.delprop(fopts, "name")
              S.setprop(fmap, nm, fopts)
              acc ++ [nm]
            else
              acc
            end
          end)

        S.setprop(opts, "feature", fmap)
        order
      else
        nil
      end

    add_secrets(cleanctx, opts)

    # Refused before validation: a moved or retired option, naming where it is set now.
    case O.refused_option(opts) do
      nil ->
        nil

      {entry, at, true} ->
        refuse(cleanctx, "option_moved",
          "#{sdkname}: the #{at} option has moved: set #{entry["path"]} instead")

      {entry, at, false} ->
        retired = to_string(entry["retired"])

        refuse(cleanctx, "option_retired",
          "#{sdkname}: the #{at} option is retired" <> if(retired == "", do: "", else: ": " <> retired))
    end

    feature_defaults(opts, S.getprop(config, "feature"))

    # The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    scheme = auth_scheme(cleanctx, config, options, sdkname)
    scheme_auth = if scheme != nil, do: S.getprop(scheme, "auth"), else: nil
    cfgopts = if S.ismap(scheme_auth), do: scheme_auth(cfgopts, scheme_auth), else: cfgopts

    map_utility(ctx, read(opts, "utility"))

    sys_fetch = read(opts, "system.fetch")

    # CLONE the config side: `config` is a process-wide singleton
    # (ProjectName.Config.shared_config) and merge uses its nested nodes as
    # merge TARGETS, so one client's options would reach every later client.
    merged = S.merge(S.jt([S.jm([]), S.clone(cfgopts), opts]))
    add_secrets(cleanctx, merged)

    validated =
      try do
        S.validate(merged, given_optspec(optspec, merged))
      rescue
        e in Voxgig.Struct.Error ->
          reraise %Voxgig.Struct.Error{message: Clean.clean_impl(cleanctx, Exception.message(e))},
                  __STACKTRACE__
      end

    opts = if S.ismap(validated), do: validated, else: S.jm([])

    # The caller's own transport, put back as given, at its path.
    if sys_fetch != nil, do: place(opts, O.path("system.fetch"), sys_fetch)

    # Restore the suppression the optspec default would otherwise erase.
    if auth_suppressed, do: place(opts, auth_path, nil)

    testmode = true == read(opts, "test.active") or true == read(opts, "feature.test.active")

    unset =
      if not testmode do
        Enum.find(O.entries(), &(&1["required"] == true and O.walk(opts, &1["path"]) in [nil, ""]))
      end

    if unset != nil do
      refuse(cleanctx, "option_required", "#{sdkname}: the #{unset["path"]} option is required")
    end

    # A server named by the caller gives the base URL, unless the caller gave
    # one, and its own variables' defaults.
    named = read(options, "server.name")

    server =
      if is_binary(named) do
        declared = Enum.filter(elems(S.getprop(config, "servers")), &(S.ismap(&1) and is_binary(S.getprop(&1, "name"))))
        found = Enum.find(declared, &(S.getprop(&1, "name") == named))

        if found == nil do
          names = Enum.map(declared, &S.getprop(&1, "name"))

          refuse(cleanctx, "server_unknown",
            "#{sdkname}: no server is named '#{named}': the API declares " <>
              if(names == [], do: "none", else: Enum.join(names, ", ")))
        end

        givenbase = read(options, "base")

        if not (is_binary(givenbase) and givenbase != "") do
          place(opts, O.path("base"), S.getprop(found, "url"))
        end

        S.getprop(found, "variables")
      else
        read(opts, "server.name")
      end

    # Resolve a templated base URL (https://{tenant}.example.com). An empty
    # variable cannot work: in test mode it reads "test-<name>", so offline
    # tests need no configuration, and otherwise construction raises.
    base = read(opts, "base")

    if is_binary(base) and String.contains?(base, "{") do
      vars = if S.ismap(server), do: server, else: S.jm([])

      resolved =
        Regex.replace(~r/\{([A-Za-z0-9_]+)\}/, base, fn _match, name ->
          val = S.getprop(vars, name)
          val = if is_binary(val), do: val, else: ""

          cond do
            val != "" ->
              val

            testmode ->
              "test-" <> name

            true ->
              raise ProjectName.Error,
                code: "server_var_required",
                sdk: "ProjectName",
                msg:
                  "#{sdkname}: the server variable '#{name}' is required: the API " <>
                    "base URL is '#{base}' - pass " <>
                    passed(O.path("server.name"), "%{\"#{name}\" => \"...\"}") <>
                    " in the SDK options"
          end
        end)

      place(opts, O.path("base"), resolved)
    end

    # An active feature is one this SDK generates, or one an extend instance
    # carries (station's adopt path): the constructor can add no other.
    cfgf = S.getprop(config, "feature")
    generated = if S.ismap(cfgf), do: Enum.sort(S.keysof(cfgf)), else: []

    extended =
      elems(read(opts, "extend"))
      |> Enum.filter(&S.ismap/1)
      |> Enum.map(&S.getprop(&1, "name"))

    fopts = S.getprop(opts, "feature")
    fnames = if S.ismap(fopts), do: Enum.sort(S.keysof(fopts)), else: []

    unknown =
      Enum.find(fnames, fn fname ->
        fom = H.to_map(S.getprop(fopts, fname))

        fom != nil and S.getprop(fom, "active") == true and fname not in generated and
          fname not in extended
      end)

    if unknown != nil do
      refuse(cleanctx, "feature_unknown",
        "#{sdkname}: no feature is named '#{unknown}': the SDK generates " <>
          if(generated == [], do: "none", else: Enum.join(generated, ", ")))
    end

    # Refused without the credential the scheme needs, unless auth is off,
    # the client is in test mode, or the secrets feature supplies it later.
    credential =
      H.or_(if(scheme != nil, do: S.getprop(scheme, "credential"), else: nil),
        S.getprop(config, "credential"))

    missing =
      Enum.filter(elems(credential), fn path ->
        val = if is_binary(path), do: O.walk(opts, path), else: nil
        is_binary(path) and not (is_binary(val) and val != "")
      end)

    if missing != [] and not auth_suppressed and not testmode and not secrets_active(opts) do
      refuse(cleanctx, "auth_required",
        "#{sdkname}: the API requires a credential: set the #{Enum.join(missing, " and ")} " <>
          "option#{if length(missing) > 1, do: "s", else: ""}, or, for a client that calls " <>
          "only endpoints needing no credential, pass " <> passed(auth_path, "nil"))
    end

    if scheme != nil and not auth_suppressed do
      place(opts, O.path("auth.scheme"), S.getprop(scheme, "name"))

      if "hmac" == S.getprop(scheme, "kind") and not testmode and
           true != read(opts, "feature.hmac.active") do
        refuse(cleanctx, "hmac_inactive",
          "#{sdkname}: the auth scheme '#{S.getprop(scheme, "name")}' signs every request, " <>
            "and the hmac feature that signs " <>
            if("hmac" in generated,
              do: "is not active: set #{O.feature_path("hmac", "active")}, or",
              else: "is not in this SDK:"
            ) <> " choose another scheme with #{O.path("auth.scheme")}")
      end
    end

    # Names an explicit list order leaves out follow it test-first, then sorted,
    # so the outcome is deterministic and `test` is the base transport of a map.
    given = explicit_order || []
    fmap = if S.ismap(fopts), do: fopts, else: S.jm([])
    listed = S.keysof(fmap)

    # A feature this SDK generates is placed too where its switch sits outside the map.
    outside =
      Enum.filter(generated, &(&1 not in listed and true == read(opts, "feature." <> &1 <> ".active")))

    names = Enum.sort(Enum.reject(listed ++ outside, &(&1 in given)))

    names =
      if Enum.member?(names, "test") do
        ["test" | Enum.reject(names, &(&1 == "test"))]
      else
        names
      end

    # Station's transport wrap sits just outside the base transport, inside
    # every other wrap, so map-form activation hoists it to just after test.
    rest =
      if Enum.member?(names, "station") do
        others = Enum.reject(names, &(&1 == "station"))

        at =
          case Enum.find_index(others, &(&1 == "test")) do
            nil -> 0
            ti -> ti + 1
          end

        List.insert_at(others, at, "station")
      else
        names
      end

    feature_order = given ++ rest

    # Beside the options, not in them: options_map hands them to callers.
    S.setprop(ctx, "cleancfg", cleancfg)

    # Again over the merged result: the config's own defaults can carry one.
    Clean.clean_add_sensitive(cleanctx, settings(opts))

    # Last, once the options are final: each is read here, once, by its path.
    S.setprop(
      ctx,
      "optable",
      O.make_option_table(opts, %{
        "featureorder" => feature_order,
        "testmode" => testmode,
        "scheme" => if(scheme == nil or auth_suppressed, do: nil, else: S.clone(scheme)),
        "allowmethod" => O.allow_set(read(opts, "allow.method")),
        "allowop" => O.allow_set(read(opts, "allow.op"))
      })
    )

    opts
  end

  # A key naming a real utility member REPLACES it; anything else is attached
  # as a custom extra, so `utility: %{"fetcher" => ...}` is the transport seam
  # it is in ts. Only a PUBLIC name may replace: option keys are camelCase,
  # members snake_case, so an underscore names something of the caller's own,
  # and `make_error` stays an extension, or a non-callable would break the
  # error path on the next request.
  defp map_utility(ctx, custom_utils) do
    utility = S.getprop(ctx, "utility")

    if S.ismap(custom_utils) and utility != nil do
      custom = S.getprop(utility, "custom")

      Enum.each(S.keysof(custom_utils), fn k ->
        val = S.getprop(custom_utils, k)
        member = util_member(k)

        if member != nil and member != "custom" and S.getprop(utility, member) != nil do
          S.setprop(utility, member, val)
        else
          S.setprop(custom, k, val)
        end
      end)
    end
  end

  defp refuse(cleanctx, code, msg) do
    raise ProjectName.Error, code: code, sdk: "ProjectName", msg: Clean.clean_impl(cleanctx, msg)
  end

  # An option's value at its path in a map, by its id.
  defp read(map, id), do: O.walk(map, O.path(id))

  defp add_secrets(cleanctx, opts) do
    Enum.each(@secrets, &Clean.clean_add_sensitive(cleanctx, O.walk(opts, &1["path"]), true))
  end

  # A value as a caller passes it at a path: `%{"a" => %{"b" => value}}`.
  defp passed(path, value) do
    path |> String.split(".") |> Enum.reverse() |> Enum.reduce(value, &"%{\"#{&1}\" => #{&2}}")
  end

  # Sets a value at a path, making the maps on the way; nil is stored as a null.
  defp place(map, path, value) do
    {parents, [last]} = Enum.split(String.split(path, "."), -1)

    node =
      Enum.reduce(parents, map, fn key, node ->
        child = S.getprop(node, key)

        if S.ismap(child) do
          child
        else
          fresh = S.jm([])
          S.setprop(node, key, fresh)
          fresh
        end
      end)

    S.setprop(node, last, value)
  end

  defp drop(map, path) do
    {parents, [last]} = Enum.split(String.split(path, "."), -1)
    node = Enum.reduce(parents, map, &O.walk(&2, &1))
    if S.ismap(node), do: S.delprop(node, last)
  end

  # A copy of the config's options with the primary's auth options replaced by
  # the scheme's, each at its option's path.
  defp scheme_auth(cfgopts, auth) do
    out = S.clone(cfgopts)
    place(out, O.path("auth"), S.jm([]))

    Enum.each(@scheme_auth, fn key ->
      case S.getprop(auth, key) do
        nil -> drop(out, O.path("auth." <> key))
        val -> place(out, O.path("auth." <> key), val)
      end
    end)

    out
  end

  # The caller's scheme, else the named server's, else the default server's
  # where the caller gave no base, else the primary.
  defp auth_scheme(cleanctx, config, given, sdkname) do
    schemes = Enum.filter(elems(S.getprop(config, "schemes")), &S.ismap/1)
    auth_path = O.path("auth")
    suppressed = O.present?(given, auth_path) and O.walk(given, auth_path) == nil

    if suppressed or schemes == [] do
      nil
    else
      servers = Enum.filter(elems(S.getprop(config, "servers")), &S.ismap/1)
      gs = read(given, "server.name")
      gb = read(given, "base")

      server =
        cond do
          is_binary(gs) -> Enum.find(servers, &(S.getprop(&1, "name") == gs))
          not (is_binary(gb) and gb != "") -> List.first(servers)
          true -> nil
        end

      asked = read(given, "auth.scheme")

      name =
        if is_binary(asked) and asked != "",
          do: asked,
          else: if(server != nil, do: S.getprop(server, "scheme"), else: nil)

      if not (is_binary(name) and name != "") do
        List.first(schemes)
      else
        # A declared name, else a kind exactly one scheme has.
        kinded = Enum.filter(schemes, &(S.getprop(&1, "kind") == name))

        found =
          Enum.find(schemes, &(S.getprop(&1, "name") == name)) ||
            if(length(kinded) == 1, do: hd(kinded), else: nil)

        names = schemes |> Enum.map(&S.getprop(&1, "name")) |> Enum.filter(&(is_binary(&1) and &1 != ""))

        if found == nil and length(kinded) > 1 do
          refuse(cleanctx, "scheme_ambiguous",
            "#{sdkname}: the API declares #{length(kinded)} '#{name}' schemes: name one of " <>
              Enum.map_join(kinded, ", ", &to_string(S.getprop(&1, "name"))))
        end

        if found == nil do
          refuse(cleanctx, "scheme_unknown",
            "#{sdkname}: no auth scheme is named '#{name}': the API declares " <>
              if(names == [], do: "none", else: Enum.join(names, ", ")))
        end

        # PrepareAuth places a credential where the primary scheme does, and nowhere else.
        where = fn w -> if is_binary(w) and w != "", do: w, else: "header" end
        placed = where.(O.walk(found, "auth.in"))
        primary = where.(read(S.getprop(config, "options"), "auth.in"))

        if "hmac" != S.getprop(found, "kind") and placed != primary do
          refuse(cleanctx, "scheme_placement",
            "#{sdkname}: the auth scheme '#{name}' sends its credential in the " <>
              "#{placed}, and this client places one in the #{primary}")
        end

        found
      end
    end
  end

  defp elems(v) do
    if S.islist(v) and S.size(v) > 0,
      do: Enum.map(0..(S.size(v) - 1), &S.getelem(v, &1)),
      else: []
  end

  # The spec less the optional entries the options leave out, one per set:
  # validating their alternatives is the bulk of a client's construction.
  defp given_optspec(optspec, opts) do
    top = unused_optional(optspec, opts)
    named = unused_optional(S.getprop(optspec, "feature"), S.getprop(opts, "feature"))

    if top == [] and named == [] do
      optspec
    else
      key = {__MODULE__, :given_optspec, top, named}

      case :persistent_term.get(key, nil) do
        nil ->
          spec = S.clone(optspec)
          Enum.each(top, &S.delprop(spec, &1))
          Enum.each(named, &S.delprop(S.getprop(spec, "feature"), &1))
          :persistent_term.put(key, S.keep(spec))
          spec

        spec ->
          spec
      end
    end
  end

  # An absent value gives no keys. A map spec left with no named key validates
  # as open, unless its `$CHILD` names every given key anyway.
  defp unused_optional(spec, given) do
    if S.ismap(spec) and (given == nil or S.ismap(given)) do
      names = if given == nil, do: [], else: S.keysof(given)
      keys = S.keysof(spec)

      drop =
        Enum.filter(keys, fn key ->
          not String.contains?(key, "$") and key not in names and
            optional_entry?(S.getprop(spec, key))
        end)

      named = Enum.any?(keys, &(not String.contains?(&1, "$") and &1 not in drop))
      if named or S.haskey(spec, "`$CHILD`"), do: drop, else: []
    else
      []
    end
  end

  # [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
  defp optional_entry?(spec) do
    count = S.getelem(spec, 1)

    S.islist(spec) and S.getelem(spec, 0) == "`$NOF`" and S.getelem(spec, -1) == "`$NIL`" and
      S.ismap(count) and length(S.keysof(count)) == 1 and S.getprop(count, "min") == 1
  end

  # The model's options for a feature sit beneath the caller's, key by key: a
  # key the caller sets replaces the default whole, so a list is never merged.
  defp feature_defaults(opts, cfgfeature) do
    given = S.getprop(opts, "feature")

    if S.ismap(cfgfeature) and (given == nil or S.ismap(given)) do
      out = S.jm([])
      if S.ismap(given), do: Enum.each(H.entries(given), fn {k, v} -> S.setprop(out, k, v) end)

      Enum.each(S.keysof(cfgfeature), fn name ->
        dflt = S.getprop(S.getprop(cfgfeature, name), "options")
        fopts = S.getprop(out, name)
        wanted = if fopts == nil, do: S.getprop(dflt, "active") == true, else: S.ismap(fopts)

        if S.ismap(dflt) and wanted do
          merged = S.clone(dflt)

          if S.ismap(fopts),
            do: Enum.each(H.entries(fopts), fn {k, v} -> S.setprop(merged, k, v) end)

          S.setprop(out, name, merged)
        end
      end)

      S.setprop(opts, "feature", out)
    end
  end

  # Registration skips entity blocks, rbac's rules, keyed by entity and op
  # names, and the clean settings wherever the model places them. The feature
  # map is keyed by feature names, not field names, so it is scanned as a
  # list: `secrets` must not make every setting of that feature a secret.
  defp settings(opts) do
    out = S.jm([])

    Enum.each(H.entries(opts), fn {k, v} ->
      cond do
        k == "entity" ->
          nil

        k == "feature" and (S.ismap(v) or S.islist(v)) ->
          blocks =
            Enum.map(H.entries(v), fn {fk, f} ->
              plain(f, if(S.ismap(v), do: fk, else: S.getprop(f, "name")))
            end)

          S.setprop(out, k, S.jt(blocks))

        k == "test" ->
          S.setprop(out, k, plain(v, nil))

        true ->
          S.setprop(out, k, v)
      end
    end)

    Enum.reduce(["clean" | Enum.map(@clean, &O.path("clean." <> &1))], out, &without_path(&2, &1))
  end

  defp without_path(map, path) do
    case String.split(path, ".", parts: 2) do
      [key] ->
        H.without(map, key)

      [key, rest] ->
        if S.ismap(map) and S.ismap(S.getprop(map, key)) do
          out = H.without(map, key)
          S.setprop(out, key, without_path(S.getprop(map, key), rest))
          out
        else
          map
        end
    end
  end

  defp plain(node, name) do
    if name == "rbac", do: H.without(H.without(node, "entity"), "rules"), else: H.without(node, "entity")
  end
end
