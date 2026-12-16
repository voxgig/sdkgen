# ProjectName SDK utility: make_options

defmodule ProjectName.MakeOptions do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Clean, Utility}

  # The secrets feature supplies the credential at the transport, after the
  # construction check and the auth step.
  def secrets_active(options), do: true == S.getpath(options, "feature.secrets.active")

  # Public camelCase option key -> snake_case utility member name, or nil
  # when the key is not a public name (see make_options_impl).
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

    custom_utils = S.getprop(options, "utility")

    # Utility overrides from options.
    #
    # A key naming a real utility member REPLACES it; anything else is
    # attached as a custom extra. Shelving everything in `custom` - a map
    # nothing reads - made `utility: %{"fetcher" => ...}`, the documented
    # transport seam, a silent no-op here while ts honoured it.
    #
    # Only a PUBLIC name may replace. Option keys are camelCase, as ts spells
    # them, and members here are snake_case; public names carry no underscore,
    # so an underscore means the caller named something of their own -
    # possibly the internal spelling of a real member. `make_error` must stay
    # an extension, or a non-callable would break the error path on the next
    # request.
    if S.ismap(custom_utils) do
      utility = S.getprop(ctx, "utility")

      if utility != nil do
        custom = S.getprop(utility, "custom")

        Enum.each(S.keysof(custom_utils), fn k ->
          val = S.getprop(custom_utils, k)
          member = util_member(k)

          if member != nil and member != "custom" and
               S.getprop(utility, member) != nil do
            S.setprop(utility, member, val)
          else
            S.setprop(custom, k, val)
          end
        end)
      end
    end

    # `auth` nil is the documented way to disable auth outright, and
    # prepare_auth honours it before it ever reads the apikey. It cannot
    # survive validate: a stored null reads as "no value", so the optspec's
    # `auth` default fires and the suppression silently becomes "use default
    # auth" - transmitting the credential the caller withheld. Withhold the
    # key for validate, then put the nil back. Same fix as ts/js/go
    # makeOptions.
    #
    # keysof rather than S.haskey: haskey is `getprop(...) != nil`, which
    # collapses a stored null and so cannot tell an ABSENT auth from a
    # suppressed one. keysof lists the key either way.
    auth_suppressed =
      S.ismap(options) and "auth" in S.keysof(options) and
        S.getprop(options, "auth") == nil

    opts0 = S.clone(options)
    opts0 = if S.ismap(opts0), do: opts0, else: S.jm([])
    if auth_suppressed, do: S.delprop(opts0, "auth")

    # Feature add-order. options.feature may be given as an ordered LIST of
    # {name, active, ...opts} entries (list position = add order) or a
    # {name => {opts}} map. Normalize a list to a map (so merge/validate/init
    # are unchanged) and remember the explicit order; a map defaults to
    # test-first so the `test` mock transport is the base of the wrapper chain.
    feature_raw = S.getprop(opts0, "feature")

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

        S.setprop(opts0, "feature", fmap)
        order
      else
        nil
      end

    config = H.or_(S.getprop(ctx, "config"), S.jm([]))
    co = S.getprop(config, "options")
    cfgopts = if S.ismap(co), do: co, else: S.jm([])

    feature_defaults(opts0, S.getprop(config, "feature"))

    mn = S.getpath(config, "main.name")
    sdkname = if is_binary(mn) and mn != "", do: mn, else: "SDK"

    # THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
    #
    # `ProjectName.Schema.optspec/0` is built from the model:
    # `main.kit.optspec` for the standard options, plus one entry per
    # feature this target carries, taken from that feature's own
    # `config.options` / `config.optspec`. Editing this file to add an
    # option would put it back where it was — one of twenty hand-maintained
    # copies of a schema nothing cross-checked — so add it to the model
    # instead and every ported target validates it.
    optspec = ProjectName.Schema.optspec()

    # The secret registry exists BEFORE validation, fed from the raw input,
    # so the constructor's own rejection of a mistyped credential is clean
    # too. A shallow merge over the schema defaults: the clean block is flat.
    cleanraw = S.jm([])
    blocks = [S.getprop(optspec, "clean"), S.getprop(cfgopts, "clean"), S.getprop(opts0, "clean")]

    Enum.each(blocks, fn src ->
      if S.ismap(src), do: Enum.each(H.entries(src), fn {k, v} -> S.setprop(cleanraw, k, v) end)
    end)

    cleancfg = Clean.make_clean_config(cleanraw)
    cleanctx = S.jm(["cleancfg", cleancfg])

    Clean.clean_add_sensitive(cleanctx, secret_scan(opts0, ["clean"]))

    Enum.each([cfgopts, opts0], fn src ->
      Enum.each(Clean.splitvalues(S.getpath(src, "clean.values")), fn raw -> Clean.clean_add_impl(cleanctx, raw) end)
    end)

    # The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    scheme = auth_scheme(cleanctx, config, options, sdkname)
    scheme_auth = if scheme != nil, do: S.getprop(scheme, "auth"), else: nil

    cfgopts =
      if S.ismap(scheme_auth) do
        c = S.clone(cfgopts)
        S.setprop(c, "auth", scheme_auth)
        c
      else
        cfgopts
      end

    sys_fetch = S.getpath(opts0, "system.fetch")

    # CLONE the config side: `config` is a process-wide singleton
    # (ProjectName.Config.shared_config) and merge uses its nested nodes as
    # merge TARGETS, so without this one client's options (headers, server,
    # ...) are written into the shared config and inherited by every client
    # constructed afterwards.
    merged = S.merge(S.jt([S.jm([]), S.clone(cfgopts), opts0]))

    validated =
      try do
        S.validate(merged, given_optspec(optspec, merged))
      rescue
        e in Voxgig.Struct.Error ->
          reraise %Voxgig.Struct.Error{message: Clean.clean_impl(cleanctx, Exception.message(e))},
                  __STACKTRACE__
      end

    opts = if S.ismap(validated), do: validated, else: S.jm([])

    # Restore the suppression the optspec default would otherwise erase.
    if auth_suppressed, do: S.setprop(opts, "auth", nil)

    testmode =
      true == S.getpath(opts, "test.active") or
        true == S.getpath(opts, "feature.test.active")

    # A server named by the caller gives the base URL, unless the caller gave
    # one, and its own variables' defaults.
    wanted = S.getprop(options, "server")

    server =
      if is_binary(wanted) do
        servers = S.getprop(config, "servers")

        declared =
          if S.islist(servers) and S.size(servers) > 0 do
            0..(S.size(servers) - 1)
            |> Enum.map(fn i -> S.getelem(servers, i) end)
            |> Enum.filter(fn sv -> S.ismap(sv) and is_binary(S.getprop(sv, "name")) end)
          else
            []
          end

        named = Enum.find(declared, fn sv -> S.getprop(sv, "name") == wanted end)

        if named == nil do
          names = Enum.map(declared, fn sv -> S.getprop(sv, "name") end)

          raise ProjectName.Error,
            code: "server_unknown",
            sdk: "ProjectName",
            msg:
              Clean.clean_impl(
                cleanctx,
                "#{sdkname}: no server is named '#{wanted}': the API declares " <>
                  if(names == [], do: "none", else: Enum.join(names, ", "))
              )
        end

        givenbase = S.getprop(options, "base")

        if not (is_binary(givenbase) and givenbase != "") do
          S.setprop(opts, "base", S.getprop(named, "url"))
        end

        H.or_(S.getprop(named, "variables"), S.jm([]))
      else
        H.or_(S.getprop(opts, "server"), S.jm([]))
      end

    # Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
    # Every placeholder must resolve to a non-empty value: from the server
    # variables. A placeholder that resolves to "" is a construction ERROR in
    # live mode - the URL cannot work - but in test mode substitutes the
    # deterministic value "test-<name>" so offline tests need no configuration.
    # The SDK constructor has no error return, so a missing required variable
    # RAISES: construction-time misconfiguration.
    base = S.getprop(opts, "base")

    if is_binary(base) and String.contains?(base, "{") do
      resolved =
        Regex.replace(~r/\{([A-Za-z0-9_]+)\}/, base, fn _match, name ->
          val = S.getprop(server, name)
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
                    "base URL is '#{base}' - pass %{\"server\" => %{\"#{name}\" => " <>
                    "\"...\"}} in the SDK options"
          end
        end)

      S.setprop(opts, "base", resolved)
    end

    # An active feature is one this SDK generates, or one an extend instance
    # carries (station's adopt path): the constructor can add no other.
    cfgf = S.getprop(config, "feature")
    generated = if S.ismap(cfgf), do: Enum.sort(S.keysof(cfgf)), else: []
    ext = S.getprop(opts, "extend")

    extended =
      if S.islist(ext) and S.size(ext) > 0 do
        Enum.map(0..(S.size(ext) - 1), &S.getelem(ext, &1))
        |> Enum.filter(&S.ismap/1)
        |> Enum.map(&S.getprop(&1, "name"))
      else
        []
      end

    fopts = S.getprop(opts, "feature")
    fnames = if S.ismap(fopts), do: Enum.sort(S.keysof(fopts)), else: []

    unknown =
      Enum.find(fnames, fn fname ->
        fom = H.to_map(S.getprop(fopts, fname))

        fom != nil and S.getprop(fom, "active") == true and fname not in generated and
          fname not in extended
      end)

    if unknown != nil do
      raise ProjectName.Error,
        code: "feature_unknown",
        sdk: "ProjectName",
        msg:
          Clean.clean_impl(
            cleanctx,
            "#{sdkname}: no feature is named '#{unknown}': the SDK generates " <>
              if(generated == [], do: "none", else: Enum.join(generated, ", "))
          )
    end

    # Refused without the credential the scheme needs, unless auth is off,
    # the client is in test mode, or the secrets feature supplies it later.
    credential =
      H.or_(if(scheme != nil, do: S.getprop(scheme, "credential"), else: nil),
        S.getprop(config, "credential"))

    missing =
      if S.islist(credential) and S.size(credential) > 0 do
        0..(S.size(credential) - 1)
        |> Enum.map(fn i -> S.getelem(credential, i) end)
        |> Enum.filter(fn name ->
          val = if is_binary(name), do: S.getprop(opts, name), else: nil
          is_binary(name) and not (is_binary(val) and val != "")
        end)
      else
        []
      end

    if missing != [] and not auth_suppressed and not testmode and not secrets_active(opts) do
      raise ProjectName.Error,
        code: "auth_required",
        sdk: "ProjectName",
        msg:
          Clean.clean_impl(
            cleanctx,
            "#{sdkname}: the API requires a credential: set the #{Enum.join(missing, " and ")} " <>
              "option#{if length(missing) > 1, do: "s", else: ""}, or, for a client that calls " <>
              "only endpoints needing no credential, pass %{\"auth\" => nil}"
          )
    end

    if scheme != nil and not auth_suppressed do
      optauth = S.getprop(opts, "auth")
      if S.ismap(optauth), do: S.setprop(optauth, "scheme", S.getprop(scheme, "name"))

      if "hmac" == S.getprop(scheme, "kind") and not testmode and
           true != S.getpath(opts, "feature.hmac.active") do
        raise ProjectName.Error,
          code: "hmac_inactive",
          sdk: "ProjectName",
          msg:
            Clean.clean_impl(
              cleanctx,
              "#{sdkname}: the auth scheme '#{S.getprop(scheme, "name")}' signs every request, " <>
                "and the hmac feature that signs " <>
                if("hmac" in generated,
                  do: "is not active: set feature.hmac.active, or",
                  else: "is not in this SDK:"
                ) <> " choose another scheme with auth.scheme"
            )
      end
    end

    if sys_fetch != nil do
      sysnode = S.getprop(opts, "system")

      if S.ismap(sysnode) do
        S.setprop(sysnode, "fetch", sys_fetch)
      else
        S.setprop(opts, "system", S.jm(["fetch", sys_fetch]))
      end
    end

    # Resolve the feature add-order: an explicit list order (above) wins, and
    # the names it leaves out follow it test-first, then sorted, so the outcome
    # is deterministic and `test` is the base transport of a map.
    given = explicit_order || []
    fmap = S.getprop(opts, "feature")
    fmap = if S.ismap(fmap), do: fmap, else: S.jm([])
    names = Enum.reject(S.keysof(fmap), &(&1 in given))

    names =
      if Enum.member?(names, "test") do
        ["test" | Enum.reject(names, &(&1 == "test"))]
      else
        names
      end

    # Station special case, mirroring test's: its transport wrap must sit
    # immediately outside the base transport, inside every other transport
    # wrap, so map-form activation hoists it to just after test.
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

    derived = S.jm(["featureorder", S.jt(feature_order), "testmode", testmode])

    if scheme != nil and not auth_suppressed,
      do: S.setprop(derived, "scheme", S.clone(scheme))
    S.setprop(opts, "__derived__", derived)

    # Beside the options, not in them: options_map hands them to callers.
    S.setprop(ctx, "cleancfg", cleancfg)

    # Again over the merged result: the config's own defaults can carry one.
    Clean.clean_add_sensitive(cleanctx, secret_scan(opts, ["clean", "__derived__"]))

    opts
  end

  # The caller's scheme, else the named server's, else the default server's
  # where the caller gave no base, else the primary.
  defp auth_scheme(cleanctx, config, given, sdkname) do
    schemes = Enum.filter(elems(S.getprop(config, "schemes")), &S.ismap/1)
    suppressed = S.ismap(given) and "auth" in S.keysof(given) and S.getprop(given, "auth") == nil

    if suppressed or schemes == [] do
      nil
    else
      refuse = fn code, msg ->
        raise ProjectName.Error, code: code, sdk: "ProjectName", msg: Clean.clean_impl(cleanctx, "#{sdkname}: " <> msg)
      end

      servers = Enum.filter(elems(S.getprop(config, "servers")), &S.ismap/1)
      gs = S.getprop(given, "server")
      gb = S.getprop(given, "base")

      server =
        cond do
          is_binary(gs) -> Enum.find(servers, &(S.getprop(&1, "name") == gs))
          not (is_binary(gb) and gb != "") -> List.first(servers)
          true -> nil
        end

      ga = S.getprop(given, "auth")
      asked = if S.ismap(ga), do: S.getprop(ga, "scheme"), else: nil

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
          refuse.("scheme_ambiguous",
            "the API declares #{length(kinded)} '#{name}' schemes: name one of " <>
              Enum.map_join(kinded, ", ", &to_string(S.getprop(&1, "name"))))
        end

        if found == nil do
          refuse.("scheme_unknown",
            "no auth scheme is named '#{name}': the API declares " <>
              if(names == [], do: "none", else: Enum.join(names, ", ")))
        end

        # PrepareAuth places a credential where the primary scheme does, and nowhere else.
        where = fn auth ->
          w = if S.ismap(auth), do: S.getprop(auth, "in"), else: nil
          if is_binary(w) and w != "", do: w, else: "header"
        end

        primary = where.(S.getpath(config, "options.auth"))

        if "hmac" != S.getprop(found, "kind") and where.(S.getprop(found, "auth")) != primary do
          refuse.("scheme_placement",
            "the auth scheme '#{name}' sends its credential in the " <>
              "#{where.(S.getprop(found, "auth"))}, and this client places one in the #{primary}")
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

  # The options to scan for secrets. The feature map is keyed by feature
  # names, not field names, so it is scanned as a list: `secrets` must not
  # make every setting of that feature a secret. Entity blocks hold entity
  # settings and seeded records, never a credential, so they are skipped, and
  # so are rbac's rules, keyed by entity and operation names.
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

  defp secret_scan(opts, names) do
    out = S.jm([])

    Enum.each(H.entries(opts), fn {k, v} ->
      cond do
        k in names or k == "entity" ->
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

    out
  end

  defp plain(node, name) do
    if name == "rbac", do: H.without(H.without(node, "entity"), "rules"), else: H.without(node, "entity")
  end
end
