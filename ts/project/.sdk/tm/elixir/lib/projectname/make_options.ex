# ProjectName SDK utility: make_options

defmodule ProjectName.MakeOptions do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Clean, Plain, PrepareHeaders, Utility}
  alias ProjectName.Option, as: O

  @clean ["active", "keys", "values", "mask", "hint", "min"]

  # The auth options a scheme sets, by the key after `auth.` in each option's id.
  @scheme_auth ["prefix", "name"]

  # A credential is one by its record, wherever the model moves it.
  @secrets Enum.filter(O.entries(), &(&1["active"] == true and &1["secret"] == true))

  # The options whose type the spec cannot default: lists and integers.
  @typed Enum.filter(O.entries(), &(&1["active"] == true and Map.has_key?(&1, "default")))

  # The options that hold the caller's own names.
  @named ["headers", "params", "server.variable"]

  # The secrets and station features supply the credential at the transport,
  # after the construction check and the auth step.
  def secrets_active(options), do: O.secrets_active?(S.jm(["options", options]))

  # Whether the constructor turns a feature on, asked before there is a table.
  defp feature_active(options, name), do: true == O.feature_option(S.jm(["options", options]), name, "active")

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
    given = if S.ismap(options), do: options, else: S.jm([])

    opts = S.clone(options)
    opts = if S.ismap(opts), do: opts, else: S.jm([])

    for id <- @named, names = Plain.name_map(read(opts, id)), do: place(opts, O.path(id), names)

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
    # is clean too. A setting of another type than its default's is refused
    # below, and masks nothing meanwhile.
    cleandefaults = Clean.clean_defaults()
    cleanraw = S.jm([])
    Enum.each(@clean, &S.setprop(cleanraw, &1, S.getprop(cleandefaults, &1)))

    Enum.each([cfgopts, opts], fn src ->
      Enum.each(@clean, fn key ->
        val = read(src, "clean." <> key)

        if val != nil and O.kind_of(val) == O.kind_of(S.getprop(cleandefaults, key)),
          do: S.setprop(cleanraw, key, val)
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

    # Refused before validation: an option in a former form, at a former path,
    # retired, or a credential no scheme reads, naming why.
    case O.refused_option(opts) do
      nil -> nil
      {code, at, text} -> refuse(cleanctx, code, "#{sdkname}: the #{at} option #{text}")
    end

    # Either switch puts the client in test mode; the mock transport is on
    # unless the caller switched the feature off itself.
    testpath = O.feature_path("test", "active")

    if true == read(opts, "test.active") and S.getpath(config, "feature.test") != nil and
         not O.present?(opts, testpath),
       do: place(opts, testpath, true)

    # The chosen set's auth options and exchange sit beneath the caller's, as
    # the primary's do. A set of several schemes places each where the API
    # declares it.
    {set, by} = auth_set(cleanctx, config, given, opts, cfgopts, sdkname) || {nil, nil}

    {config, cfgopts} =
      if set != nil do
        setname = S.getprop(set, "name")
        lone =
          case O.schemes(set) do
            [one] -> one
            _ -> nil
          end

        placed =
          if lone == nil, do: Enum.find(@scheme_auth, &(read(given, "auth." <> &1) not in [nil, ""]))

        if placed != nil do
          refuse(cleanctx, "set_placement",
            "#{sdkname}: the auth set '#{setname}' places each of its schemes where the API " <>
              "declares it, so it takes no #{O.path("auth." <> placed)} option")
        end

        secretname = O.walk(opts, O.feature_path("secrets", "name"))

        if lone == nil and S.getpath(config, "feature.secrets") != nil and is_binary(secretname) and
             secretname != "" do
          refuse(cleanctx, "secrets_name",
            "#{sdkname}: the auth set '#{setname}' asks the secrets feature for each of its " <>
              "credentials by its option's id, so it takes no " <>
              "#{O.feature_path("secrets", "name")} option")
        end

        auth = if lone == nil, do: S.jm([]), else: S.getprop(lone, "auth")
        cfgopts = if auth != nil, do: scheme_auth(cfgopts, auth), else: cfgopts
        set_exchange(config, cfgopts, set)
      else
        {config, cfgopts}
      end

    feature_defaults(opts, cfgopts, S.getprop(config, "feature"))

    map_utility(ctx, read(opts, "utility"))

    sys_fetch = read(opts, "system.fetch")

    # CLONE the config side: `config` is a process-wide singleton
    # (ProjectName.Config.shared_config) and the overlay keeps the maps it does
    # not replace, so one client's options would reach every later client.
    beneath = S.clone(cfgopts)
    # A header of the caller's replaces the default of its name in any case.
    own = S.keysof(read(opts, "headers"))
    PrepareHeaders.drop_headers(read(beneath, "headers"), Enum.map(own, &String.downcase/1))
    merged = overlay(beneath, opts)

    Enum.each(@typed, fn entry ->
      if not O.present?(merged, entry["path"]), do: place(merged, entry["path"], H.deep(entry["default"]))
    end)

    add_secrets(cleanctx, merged)

    validated =
      try do
        S.validate(merged, given_optspec(optspec, merged))
      rescue
        e in Voxgig.Struct.Error -> refuse(cleanctx, "options_invalid", Exception.message(e))
      end

    opts = if S.ismap(validated), do: validated, else: S.jm([])

    # The caller's own transport, put back as given, at its path.
    if sys_fetch != nil, do: place(opts, O.path("system.fetch"), sys_fetch)

    authoff = false == read(opts, "auth.active")

    testmode = true == read(opts, "test.active") or true == read(opts, "feature.test.active")

    # A feature's option is required only where that feature is active.
    unset =
      if not testmode do
        Enum.find(O.entries(), fn entry ->
          entry["required"] == true and O.walk(opts, entry["path"]) in [nil, ""] and
            (entry["feature"] == nil or feature_active(opts, entry["feature"]))
        end)
      end

    if unset != nil do
      refuse(cleanctx, "option_required", "#{sdkname}: the #{unset["path"]} option is required")
    end

    # A server named by the caller gives the base URL, unless the caller gave
    # one, and its variables' defaults, beneath the caller's.
    named = read(given, "server.name")

    variables =
      if is_binary(named) do
        declared = Enum.filter(H.elements(S.getprop(config, "servers")), &(S.ismap(&1) and is_binary(S.getprop(&1, "name"))))
        found = Enum.find(declared, &(S.getprop(&1, "name") == named))

        if found == nil do
          names = Enum.map(declared, &S.getprop(&1, "name"))

          refuse(cleanctx, "server_unknown",
            "#{sdkname}: no server is named '#{named}': the API declares " <>
              if(names == [], do: "none", else: Enum.join(names, ", ")))
        end

        givenbase = read(given, "base")

        if not (is_binary(givenbase) and givenbase != "") do
          place(opts, O.path("base"), S.getprop(found, "url"))
        end

        own = S.getprop(found, "variables")
        vars = overlay(S.clone(if(S.ismap(own), do: own, else: S.jm([]))), Plain.name_map(read(given, "server.variable")))
        place(opts, O.path("server.variable"), vars)
        vars
      else
        read(opts, "server.variable")
      end

    # Resolve a templated base URL (https://{tenant}.example.com). An empty
    # variable cannot work: in test mode it reads "test-<name>", so offline
    # tests need no configuration, and otherwise construction raises.
    base = read(opts, "base")

    if is_binary(base) and String.contains?(base, "{") do
      vars = if S.ismap(variables), do: variables, else: S.jm([])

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
              refuse(cleanctx, "server_var_required",
                "#{sdkname}: the server variable '#{name}' is required: the API " <>
                  "base URL is '#{base}' — pass " <>
                  passed(O.path("server.variable"), "%{\"#{name}\" => \"...\"}") <>
                  " in the SDK options")
          end
        end)

      place(opts, O.path("base"), resolved)
    end

    # An active feature is one this SDK generates, or one an extend instance
    # carries (station's adopt path): the constructor can add no other.
    cfgf = S.getprop(config, "feature")
    generated = if S.ismap(cfgf), do: Enum.sort(S.keysof(cfgf)), else: []

    extended =
      H.elements(read(opts, "extend"))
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

    # Where the project requires its credential, a client is refused without
    # the chosen set's, unless auth is off, the client is in test mode, or the
    # secrets or station feature supplies it later. With none chosen, every set
    # is named.
    required =
      Enum.filter(H.elements(S.getprop(config, "sets")), &(S.ismap(&1) and ids(&1) != []))

    credential =
      if set != nil,
        do: Enum.map(ids(set), &O.path/1),
        else: Enum.filter(H.elements(S.getprop(config, "credential")), &is_binary/1)

    missing =
      Enum.filter(credential, fn path ->
        val = O.walk(opts, path)
        not (is_binary(val) and val != "")
      end)

    if missing != [] and not authoff and not testmode and not secrets_active(opts) do
      words =
        if by == "first" and length(required) > 1 do
          "set " <>
            Enum.map_join(required, ", or ", fn each ->
              Enum.map_join(ids(each), " and ", &("`" <> O.path(&1) <> "`"))
            end)
        else
          "set the #{Enum.join(missing, " and ")} option#{if length(missing) > 1, do: "s", else: ""}"
        end

      refuse(cleanctx, "auth_required",
        "#{sdkname}: the API requires a credential: #{words}, or, for a client that calls " <>
          "only endpoints needing no credential, set #{O.path("auth.active")} to false")
    end

    if set != nil and not authoff do
      place(opts, O.path("auth.scheme"), S.getprop(set, "name"))
      signs = Enum.find(O.schemes(set), &("hmac" == S.getprop(&1, "kind")))

      if ids(set) != [] and signs != nil and not testmode and
           true != read(opts, "feature.hmac.active") do
        refuse(cleanctx, "hmac_inactive",
          "#{sdkname}: the auth scheme '#{S.getprop(signs, "name")}' signs every request, " <>
            "and the hmac feature that signs " <>
            if("hmac" in generated,
              do: "is not active: set #{O.feature_path("hmac", "active")}, or",
              else: "is not in this SDK:"
            ) <> " choose another scheme with #{O.path("auth.scheme")}")
      end
    end

    # Names an explicit list order leaves out follow it test-first, then sorted,
    # so the outcome is deterministic and `test` is the base transport of a map.
    given_order = explicit_order || []
    fmap = if S.ismap(fopts), do: fopts, else: S.jm([])
    listed = S.keysof(fmap)

    # A feature this SDK generates is placed too where its switch sits outside the map.
    outside =
      Enum.filter(generated, &(&1 not in listed and true == read(opts, "feature." <> &1 <> ".active")))

    names = Enum.sort(Enum.reject(listed ++ outside, &(&1 in given_order)))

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

    feature_order = given_order ++ rest

    # Beside the options, not in them: options/1 hands them to callers.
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
        # Held in the table, outside the heap.
        "set" => if(set == nil or authoff, do: nil, else: S.keep(S.clone(set))),
        "allowmethod" => O.allow_set(read(opts, "allow.method")),
        "allowop" => O.allow_set(read(opts, "allow.op")),
        "server" => %{"base" => H.strv(read(given, "base")) != "", "variable" => O.texts(own_variables(given))}
      })
    )

    opts
  end

  # The caller's own variables, else the option's own default; never the base
  # URL's.
  defp own_variables(given) do
    entry = O.entry("server.variable")
    raw = read(given, "server.variable")
    if raw == nil and entry["active"] == true, do: H.deep(entry["default"]), else: Plain.name_map(raw)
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

  # Sets a value at a path, making the maps absent on the way; nil is stored as
  # a null. A value on the way that is not a map is left for validation to refuse.
  defp place(map, path, value) do
    {parents, [last]} = Enum.split(String.split(path, "."), -1)

    node =
      Enum.reduce_while(parents, map, fn key, node ->
        child = S.getprop(node, key)

        cond do
          S.ismap(child) ->
            {:cont, child}

          nil == child ->
            fresh = S.jm([])
            S.setprop(node, key, fresh)
            {:cont, fresh}

          true ->
            {:halt, nil}
        end
      end)

    if nil != node, do: S.setprop(node, last, value)
  end

  defp drop(map, path) do
    {parents, [last]} = Enum.split(String.split(path, "."), -1)
    node = Enum.reduce(parents, map, &O.walk(&2, &1))
    if S.ismap(node), do: S.delprop(node, last)
  end

  # The over values on base, which it changes: maps merge at every depth, and
  # anything else, a list among them, replaces what is beneath it.
  defp overlay(base, nil), do: base

  defp overlay(base, over) do
    if S.ismap(base) and S.ismap(over) do
      Enum.each(H.entries(over), fn {k, v} ->
        S.setprop(base, k, if(v == nil, do: nil, else: overlay(S.getprop(base, k), v)))
      end)

      base
    else
      over
    end
  end

  # A copy of the config's options with the primary's auth options replaced by
  # the scheme's, each at its option's path.
  defp scheme_auth(cfgopts, auth) do
    out = S.clone(cfgopts)

    Enum.each(@scheme_auth, fn key ->
      case S.getprop(auth, key) do
        nil -> drop(out, O.path("auth." <> key))
        val -> place(out, O.path("auth." <> key), val)
      end
    end)

    out
  end

  # The set the caller names, else the server in use's, else the first whose
  # every credential has a value, else the first.
  defp auth_set(cleanctx, config, given, opts, cfgopts, sdkname) do
    sets = Enum.filter(H.elements(S.getprop(config, "sets")), &S.ismap/1)

    if false == read(given, "auth.active") or sets == [] do
      nil
    else
      servers = Enum.filter(H.elements(S.getprop(config, "servers")), &S.ismap/1)
      gs = read(given, "server.name")
      gb = read(given, "base")

      server =
        cond do
          is_binary(gs) -> Enum.find(servers, &(S.getprop(&1, "name") == gs))
          not (is_binary(gb) and gb != "") -> List.first(servers)
          true -> nil
        end

      served =
        cond do
          server == nil -> nil
          S.getprop(server, "set") != nil -> S.getprop(server, "set")
          true -> S.getprop(server, "scheme")
        end

      asked = read(given, "auth.scheme")
      name = if is_binary(asked) and asked != "", do: asked, else: served

      if is_binary(name) and name != "" do
        {named_set(cleanctx, sets, name, sdkname), "name"}
      else
        value = fn id ->
          val = O.walk(opts, O.path(id))
          val = if val == nil, do: O.walk(cfgopts, O.path(id)), else: val
          is_binary(val) and val != ""
        end

        case Enum.find(sets, fn set -> Enum.all?(O.schemes(set), &scheme_met(&1, value)) end) do
          nil -> {hd(sets), "first"}
          met -> {met, "met"}
        end
      end
    end
  end

  # A scheme has what it sends with: every slot's credential, or for a kind
  # that refreshes its token, the token or what refreshes it.
  defp scheme_met(scheme, value) do
    slot = H.or_(S.getprop(scheme, "slot"), S.jm([]))
    has = fn key -> is_binary(S.getprop(slot, key)) and value.(S.getprop(slot, key)) end

    case S.getprop(scheme, "kind") do
      "client" -> has.("token") or (has.("id") and has.("secret"))
      "refresh" -> has.("token") or has.("refresh")
      _ -> Enum.all?(H.entries(slot), fn {_key, id} -> is_binary(id) and value.(id) end)
    end
  end

  # A set by its name, its schemes' names joined by + in any order, else the
  # set a declared scheme, or a kind only one scheme has, is sent alone in.
  defp named_set(cleanctx, sets, name, sdkname) do
    key = fn n -> n |> to_string() |> String.split("+") |> Enum.sort() |> Enum.join("+") end
    found = Enum.find(sets, &(key.(name) == key.(S.getprop(&1, "name"))))

    if found != nil do
      found
    else
      schemes = Enum.flat_map(sets, &O.schemes/1)

      kinded =
        schemes
        |> Enum.filter(&(S.getprop(&1, "kind") == name))
        |> Enum.map(&S.getprop(&1, "name"))
        |> Enum.uniq()

      scheme =
        cond do
          Enum.any?(schemes, &(S.getprop(&1, "name") == name)) -> name
          length(kinded) == 1 -> hd(kinded)
          true -> nil
        end

      holding = fn names ->
        sets
        |> Enum.filter(fn set -> Enum.any?(O.schemes(set), &(S.getprop(&1, "name") in names)) end)
        |> Enum.map(&S.getprop(&1, "name"))
      end

      alone =
        scheme != nil and
          Enum.find(sets, fn set ->
            match?([_], O.schemes(set)) and S.getprop(hd(O.schemes(set)), "name") == scheme
          end)

      cond do
        alone ->
          alone

        scheme != nil ->
          sending = holding.([scheme])

          refuse(cleanctx, "scheme_unknown",
            "#{sdkname}: no set sends the auth scheme '#{scheme}' alone: name " <>
              if(length(sending) == 1, do: "the set ", else: "one of the sets ") <>
              Enum.map_join(sending, ", ", &"'#{&1}'"))

        length(kinded) > 1 ->
          refuse(cleanctx, "scheme_ambiguous",
            "#{sdkname}: the API declares #{length(kinded)} '#{name}' schemes: name one of " <>
              Enum.join(holding.(kinded), ", "))

        true ->
          names = sets |> Enum.map(&S.getprop(&1, "name")) |> Enum.reject(&(&1 in [nil, ""]))

          refuse(cleanctx, "scheme_unknown",
            "#{sdkname}: no auth scheme is named '#{name}': the API declares " <>
              if(names == [], do: "none", else: Enum.join(names, ", ")))
      end
    end
  end

  # The chosen set's exchange in the feature's options, where the model's hold
  # the primary's. A key bound to an option of its own goes to that option.
  # The config is shared by every client, so what changes is a copy.
  defp set_exchange(config, cfgopts, set) do
    scheme = O.schemes(set) |> Enum.find(&S.ismap(S.getprop(&1, "exchange")))
    exchange = if scheme != nil, do: S.getprop(scheme, "exchange")
    secrets = S.getpath(config, "feature.secrets")
    fopts = S.getprop(secrets, "options")

    if exchange == nil or not S.ismap(fopts) do
      {config, cfgopts}
    else
      block = O.feature_path("secrets", "exchange")
      own = S.jm([])

      placed =
        Enum.reduce(H.entries(exchange), cfgopts, fn {key, val}, placed ->
          bound = if key == "scope", do: O.walk(scheme, "slot.scope")
          at = if is_binary(bound), do: O.path(bound), else: O.feature_path("secrets", "exchange." <> key)

          if block <> "." <> key == at do
            S.setprop(own, key, S.clone(val))
            placed
          else
            placed = if placed == cfgopts, do: S.clone(cfgopts), else: placed
            place(placed, at, S.clone(val))
            placed
          end
        end)

      beneath = S.getprop(fopts, "exchange")
      options = shallow(fopts)
      S.setprop(options, "exchange", overlay(S.clone(if(S.ismap(beneath), do: beneath, else: S.jm([]))), own))
      copy = shallow(secrets)
      S.setprop(copy, "options", options)
      feature = shallow(S.getprop(config, "feature"))
      S.setprop(feature, "secrets", copy)
      out = shallow(config)
      S.setprop(out, "feature", feature)
      {out, placed}
    end
  end

  defp shallow(node) do
    out = S.jm([])
    Enum.each(H.entries(node), fn {k, v} -> S.setprop(out, k, v) end)
    out
  end

  # The ids of the options a set's credential is read from.
  defp ids(set), do: Enum.filter(H.elements(S.getprop(set, "credential")), &is_binary/1)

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

  # Whether a feature starts: its switch may sit outside the feature map.
  defp starts(name, dflt, layers) do
    path = O.feature_path(name, "active")
    given = layers |> Enum.map(&O.walk(&1, path)) |> Enum.find(&(&1 != nil))
    if(given == nil, do: S.getprop(dflt, "active"), else: given) == true
  end

  # The model's options for a feature sit beneath the caller's.
  defp feature_defaults(opts, cfgopts, cfgfeature) do
    given = S.getprop(opts, "feature")

    if S.ismap(cfgfeature) and (given == nil or S.ismap(given)) do
      out = S.jm([])
      if S.ismap(given), do: Enum.each(H.entries(given), fn {k, v} -> S.setprop(out, k, v) end)

      Enum.each(S.keysof(cfgfeature), fn name ->
        dflt = S.getprop(S.getprop(cfgfeature, name), "options")
        fopts = S.getprop(out, name)
        wanted = if fopts == nil, do: starts(name, dflt, [opts, cfgopts]), else: S.ismap(fopts)

        if S.ismap(dflt) and wanted, do: S.setprop(out, name, overlay(S.clone(dflt), fopts))
      end)

      if given != nil or S.size(out) > 0, do: S.setprop(opts, "feature", out)
    end
  end

  # Registration skips rbac's rules, keyed by entity and op names, the test
  # feature's entity data, and the clean settings wherever the model places
  # them. The feature map is keyed by feature names, not field names, so it is
  # scanned as a list: `secrets` must not make every setting of that feature a
  # secret.
  defp settings(opts) do
    out = S.jm([])

    Enum.each(H.entries(opts), fn {k, v} ->
      if k == "feature" and (S.ismap(v) or S.islist(v)) do
        blocks =
          Enum.map(H.entries(v), fn {fk, f} ->
            plain(f, if(S.ismap(v), do: fk, else: S.getprop(f, "name")))
          end)

        S.setprop(out, k, S.jt(blocks))
      else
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
