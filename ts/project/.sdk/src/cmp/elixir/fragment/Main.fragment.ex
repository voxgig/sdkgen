# ProjectName SDK
#
# The client is a reference-stable struct map node (mode/features/options
# plus the root ctx and utility). Functional API: build one with new/1 or
# test/2, then call entity factories or direct/2. The options a request reads
# are fixed at construction: the root context's and options/1's are copies.

defmodule ProjectName do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Utility, Context, Plain, Spec}
  alias ProjectName.Option, as: O

  def new(options \\ nil) do
    options = native_(options)
    client = S.jm([])
    S.setprop(client, "mode", "live")
    S.setprop(client, "features", [])

    utility = Utility.new()
    S.setprop(client, "_utility", utility)

    # The process-wide config (sdkgen rung L2): read-only on the request path,
    # so every client shares one rather than rebuilding it.
    config = ProjectName.Config.shared_config()

    rootctx =
      Context.new(
        S.jm([
          "client", client,
          "utility", utility,
          "config", config,
          "options", if(options != nil, do: options, else: S.jm([])),
          "shared", S.jm([])
        ]),
        nil
      )

    S.setprop(client, "_rootctx", rootctx)

    # The validated options, the client's own, whose maps the option table
    # shares: options/1 copies them. A struct map node takes any write,
    # so nothing stops one here or in the root context's copy.
    opts = Utility.make_options(rootctx)
    S.setprop(client, "_options", opts)

    if O.feature_option(rootctx, "test", "active") == true, do: S.setprop(client, "mode", "test")
    S.setprop(rootctx, "options", S.clone(opts))

    # Add features in the resolved order (make_options records an explicit
    # array order, else defaults to test-first). Ordering matters: the `test`
    # feature installs the base mock transport and the features whose model
    # declares `transport: 'wrap'` wrap whatever is current, so `test`
    # must be added before them to sit at the base of the wrapper chain.
    feature_order = H.or_(O.option(rootctx, O.derived("featureorder")), [])
    active = fn fname -> O.feature_option(rootctx, fname, "active") == true end
    given = O.option(rootctx, O.entry("extend"))

    extend =
      if S.islist(given) and S.size(given) > 0,
        do: Enum.filter(Enum.map(0..(S.size(given) - 1), &S.getelem(given, &1)), &S.ismap/1),
        else: []

    placed =
      Enum.flat_map(feature_order, fn fname ->
        if active.(fname) do
          gen = ProjectName.Features.make_feature(fname)

          # An active name with no generated class is legal when an
          # extend-supplied instance carries that name (station's adopt
          # path): the instance takes the slot the order gives its name.
          carried =
            if S.getprop(gen, "name") != fname,
              do: Enum.find(extend, fn fx -> S.getprop(fx, "name") == fname end)

          if carried != nil do
            Utility.feature_add(rootctx, carried)
            [carried]
          else
            Utility.feature_add(rootctx, gen)
            []
          end
        else
          []
        end
      end)

    # An extend feature is active by its option, else by its own flag.
    ext_active = fn fx ->
      fa = O.feature_option(rootctx, S.getprop(fx, "name"), "active")
      if is_boolean(fa), do: fa, else: S.getprop(fx, "active") == true
    end

    Enum.each(extend, fn fx ->
      unless Enum.any?(placed, &(&1 === fx)) or not ext_active.(fx) do
        Utility.feature_add(rootctx, fx)
      end
    end)

    # A signer wraps the base transport wherever it sits in the order: it
    # inits after the last base feature and before every wrapping one.
    role = fn fe -> S.getpath(config, "feature.#{S.getprop(fe, "name")}.transport") end
    {signers, others} = Enum.split_with(Enum.to_list(S.getprop(client, "features")), &(role.(&1) == "sign"))

    at =
      case others |> Enum.with_index() |> Enum.filter(fn {fe, _} -> role.(fe) == "base" end) |> List.last() do
        nil -> 0
        {_, i} -> i + 1
      end

    # Base features init first, then the check of a bare request wraps their
    # transport, then signers, wherever they sit in the order, then the rest.
    {inner, outer} = Enum.split(others, at)
    Enum.each(inner, fn fe -> Utility.feature_init(rootctx, fe) end)
    S.setprop(utility, "fetcher", ProjectName.Origin.bare_guard(S.getprop(utility, "fetcher")))
    Enum.each(signers ++ outer, fn fe -> Utility.feature_init(rootctx, fe) end)
    Utility.feature_hook(rootctx, "PostConstruct")

    client
  end

  # A map as a caller gives it, as a map node: itself where it is one, nil where
  # it holds no names.
  defp native_(given), do: Plain.named(H.deep(given))

  def options(client) do
    out = S.clone(S.getprop(client, "_options"))
    if S.ismap(out), do: out, else: S.jm([])
  end

  def get_utility(client), do: S.getprop(client, "_utility")
  def get_root_ctx(client), do: S.getprop(client, "_rootctx")
  def mode(client), do: S.getprop(client, "mode")

  def test(testopts \\ nil, sdkopts \\ nil) do
    sdkopts = S.clone(native_(sdkopts) || S.jm([]))
    testopts = S.clone(native_(testopts) || S.jm([]))
    S.setprop(testopts, "active", true)

    # Each test option goes where the model puts it.
    S.setpath(sdkopts, O.path("feature") <> ".test", S.jm([]))
    Enum.each(H.entries(testopts), fn {key, val} -> S.setpath(sdkopts, O.feature_path("test", key), val) end)

    client = new(sdkopts)
    S.setprop(client, "mode", "test")
    client
  end

  def prepare(client, fetchargs \\ nil),
    do: ProjectName.Pipeline.scoped(fn -> prepare_(client, read_args_(client, fetchargs)) end)

  defp read_args_(client, given) do
    Plain.direct_args(given)
  rescue
    err in ArgumentError ->
      ctx = Context.new(S.jm(["opname", "prepare"]), get_root_ctx(client))
      raise Context.make_error(ctx, "request_args_invalid", Exception.message(err))
  end

  defp prepare_(client, fetchargs) do
    ctrl = ProjectName.PrepareHeaders.direct_ctrl(fetchargs)
    ctx = Context.new(S.jm(["opname", "prepare", "ctrl", ctrl]), get_root_ctx(client))
    S.setprop(S.getprop(ctx, "out"), "direct", fetchargs)

    path = S.getprop(fetchargs, "path")
    method = String.upcase(H.str_or(S.getprop(fetchargs, "method"), "GET"))

    if not O.allows?(O.option(ctx, O.derived("allowmethod")), method) do
      allow_method = O.entry("allow.method")

      raise Context.make_error(ctx, "spec_method_allow",
              "Method \"" <> method <> "\" not allowed by SDK option " <> allow_method["path"] <>
                " value: \"" <> O.listed(O.option(ctx, allow_method)) <> "\"")
    end

    params = Utility.direct_params(ctx, path, H.to_map(S.getprop(fetchargs, "params")))
    query = H.or_(H.to_map(S.clone(S.getprop(fetchargs, "query"))), S.jm([]))

    headers = Utility.prepare_headers(ctx)

    base = strp(O.option(ctx, O.entry("base")))
    prefix = strp(O.option(ctx, O.entry("path.prefix")))
    suffix = strp(O.option(ctx, O.entry("path.suffix")))

    spec =
      Spec.new(
        S.jm([
          "base", base,
          "prefix", prefix,
          "suffix", suffix,
          "path", path,
          "method", method,
          "params", params,
          "query", query,
          "headers", headers,
          "body", S.getprop(fetchargs, "body"),
          "step", "start"
        ])
      )

    S.setprop(ctx, "spec", spec)

    spec_headers = S.getprop(spec, "headers")

    # A raw request has no point to declare its response type, so it asks
    # for the JSON it reads: an API that negotiates on Accept otherwise
    # answers in its own default format. A caller's own accept wins.
    if S.ismap(spec_headers) and
         not Enum.any?(H.entries(spec_headers), fn {k, _} -> String.downcase(to_string(k)) == "accept" end) do
      S.setprop(spec_headers, "accept", "application/json")
    end

    {_spec, err} = Utility.prepare_auth(ctx)
    if err != nil, do: raise(err)

    {fetchdef, err2} = Utility.make_fetch_def(ctx)
    if err2 != nil, do: raise(err2)

    fetchdef
  end

  # Raw endpoint access is operator-controllable, like every entity op.
  # Blocking it means denying BOTH the 'direct' and 'graphql' tokens, since
  # either one reaches the same endpoint.
  def direct(client, fetchargs \\ nil) do
    if op_allowed?(client, "direct") do
      raw_request(client, fetchargs)
    else
      op_denied(client, "direct")
    end
  end

  # Is this raw-access op permitted by the SDK's allow.op option?
  defp op_allowed?(client, op) do
    O.allows?(O.option(get_root_ctx(client), O.derived("allowop")), op)
  end

  defp op_denied(client, op) do
    allow_op = O.entry("allow.op")
    allow = O.listed(O.option(get_root_ctx(client), allow_op))

    S.jm([
      "ok",
      false,
      "err",
      "ProjectNameSDK: " <> op <> ": operation not allowed by" <>
        " SDK option " <> allow_op["path"] <> " value: \"" <> allow <> "\""
    ])
  end

  # Ungated request path shared by direct and graphql, each of which checks
  # its own allow.op token first. Private, rather than a flag on fetchargs: a
  # caller-supplied marker would let anyone opt straight back out of the gate
  # by passing it.
  defp raw_request(client, fetchargs),
    do: ProjectName.Pipeline.scoped(fn -> raw_request_(client, fetchargs) end)

  defp raw_request_(client, given) do
    prepared =
      try do
        read = read_args_(client, given)
        {read, prepare_(client, read)}
      rescue
        err -> {:direct_err, err}
      end

    case prepared do
      {:direct_err, err} ->
        S.jm(["ok", false, "err", err])

      {fetchargs, fetchdef} ->
        ctrl = ProjectName.PrepareHeaders.direct_ctrl(fetchargs)
        ctx = Context.new(S.jm(["opname", "direct", "ctrl", ctrl]), get_root_ctx(client))
        S.setprop(S.getprop(ctx, "out"), "direct", fetchargs)

        url = H.or_(S.getprop(fetchdef, "url"), "")
        {fetched, fetch_err} = Utility.fetcher(ctx, url, fetchdef)

        cond do
          fetch_err != nil ->
            ProjectName.Transfer.cancel_body(fetched)
            S.jm(["ok", false, "err", Utility.clean(ctx, fetch_err)])

          fetched == nil ->
            S.jm(["ok", false, "err", Context.make_error(ctx, "direct_no_response", "response: undefined")])

          S.ismap(fetched) ->
            status = H.to_int(S.getprop(fetched, "status"))
            headers = H.or_(S.getprop(fetched, "headers"), S.jm([]))

            content_length =
              if S.ismap(headers), do: ProjectName.Feature.header_get(headers, "content-length"), else: nil

            no_body = status in [204, 304] or to_string(content_length) == "0"
            events = Utility.event_stream?(status, headers)

            full = not no_body and ProjectName.Response.has_body?(fetched)
            jf = if full, do: S.getprop(fetched, "json")

            {json_data, raised} =
              if S.isfunc(jf) do
                try do
                  {jf.(), nil}
                rescue
                  err -> {nil, err}
                end
              else
                ProjectName.Transfer.cancel_body(fetched)
                {nil, nil}
              end

            body = S.getprop(fetched, "body")

            body_err =
              if not no_body and not (events and is_binary(body)) and
                   (raised != nil or S.getprop(fetched, "unreadable") == true) do
                failed =
                  if status >= 200 and status < 300,
                    do: nil,
                    else:
                      Context.make_error(ctx, "request_status",
                        "request: " <> to_string(status) <> ": " <> to_string(H.or_(S.getprop(fetched, "statusText"), "")))

                sent = S.getprop(fetchdef, "headers")

                if raised == nil,
                  do: Utility.unreadable_body(ctx, status, headers, body, sent, failed),
                  else: Utility.body_error(ctx, status, headers, sent, failed, raised)
              end

            # Bytes are not text: decoding them would invent characters.
            text = if no_body, do: "", else: body
            ctype = ProjectName.Feature.header_get(headers, "content-type")
            text = if is_binary(text) and not Utility.binary_response?(nil, ctype), do: text

            out =
              S.jm(["ok", body_err == nil and status >= 200 and status < 300,
                    "status", status, "headers", headers,
                    "data", if(events and json_data == nil, do: text, else: json_data)])

            if text != nil, do: S.setprop(out, "text", text)

            if body_err != nil, do: S.setprop(out, "err", raw_error(ctx, body_err, status))
            out

          true ->
            S.jm(["ok", false, "err", Context.make_error(ctx, "direct_invalid", "invalid response type")])
        end
    end
  end

  # Raw GraphQL access: the pressure valve that makes the generated surface's
  # deliberate omissions (per-call selection sets, typed filter builders,
  # batching, subscriptions) livable — the whole schema stays reachable.
  #
  # Thin wrapper over the same prepare/fetch path direct uses, with the one
  # thing raw direct cannot do for GraphQL: a GraphQL failure rides HTTP 200
  # as a top-level `errors` array, so status alone would report a failed
  # query as ok.
  #
  # NOTE: like direct, this bypasses the feature pipeline: no feature
  # hook runs on this path.
  def graphql(client, query, variables \\ nil, ctrl \\ nil) do
    if not op_allowed?(client, "graphql") do
      op_denied(client, "graphql")
    else
      res =
        raw_request(client, S.jm([
          "method", "POST",
          "headers", S.jm(["content-type", "application/json"]),
          "body", S.jm([
            "query", query,
            "variables", Plain.named(variables) || S.jm([])
          ]),
          "ctrl", Plain.named(ctrl) || S.jm([])
        ]))

      # Errors are read BEFORE any status check: a GraphQL parse or
      # validation failure comes back as HTTP 400 carrying the standard
      # { errors: [...] } body, and the raw path represents a non-2xx as
      # ok:false with no err — so returning early on status would discard the
      # server's own diagnostics, which are the only useful part of that
      # response.
      errors = S.getpath(res, "data.errors")
      count = if S.islist(errors), do: S.size(errors), else: 0

      if count == 0 do
        res
      else
        first = S.getelem(errors, 0)
        msg = strp(S.getprop(first, "message"))
        msg = if msg == "", do: "graphql error", else: msg

        root = S.getprop(client, "_rootctx")
        failed = Context.make_error(root, Utility.graphql_error_code(first), "ProjectNameSDK: graphql: " <> msg)
        S.setprop(res, "ok", false)
        S.setprop(res, "err", raw_error(root, failed, S.getprop(res, "status")))
        S.setprop(res, "graphql", errors)
        res
      end
    end
  end

  defp strp(v), do: if(is_binary(v), do: v, else: "")

  # A raw request's error, whose status is the answer's.
  defp raw_error(ctx, err, status),
    do: ProjectName.Pipeline.scoped(fn -> Utility.clean(ctx, %{err | result: S.jm(["status", status])}) end)

  # <[SLOT]>
end
