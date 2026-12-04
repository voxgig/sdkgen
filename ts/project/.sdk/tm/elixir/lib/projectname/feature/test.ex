# ProjectName SDK test feature
#
# In-memory mock transport for offline tests. Installs a fetcher that
# resolves ops against a per-entity data store (from options.entity) using
# the vendored struct select/transform engine — the same query shaping as
# the live SDK. An optional `net` block simulates latency/failures.

defmodule ProjectName.Feature.Test do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Feature, Context, Utility}

  def new do
    f = Feature.base("test")
    Feature.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    f
  end

  def init(f, ctx, options) do
    Feature.init_common(f, ctx, options)
    opts = Feature.opts(f)

    entity = S.getprop(opts, "entity")
    entity = if S.ismap(entity), do: entity, else: S.jm([])

    S.setprop(S.getprop(ctx, "client"), "mode", "test")

    # Ensure entity records carry their id (the map key).
    config = S.getprop(ctx, "config")

    S.walk(entity,
      before: fn key, val, _parent, path ->
        if S.size(path) == 2 and S.ismap(val) and key != nil do
          S.setprop(val, "id", key)
          id_field = declared_id_field(config, S.getelem(path, 0))
          if id_field != nil, do: S.setprop(val, id_field, key)
        end

        val
      end
    )

    test_fetcher = fn fctx, _url, _fetchdef -> respond_op(f, entity, fctx) end

    utility = S.getprop(ctx, "utility")
    net = S.getprop(opts, "net")

    if S.ismap(net) do
      S.setprop(utility, "fetcher", make_netsim(f, net, test_fetcher))
    else
      S.setprop(utility, "fetcher", test_fetcher)
    end

    nil
  end

  # The key a list's response transform
  # ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
  defp item_envelope_key(spec) do
    with true <- S.islist(spec),
         3 <- S.size(spec),
         "`$EACH`" <- S.getelem(spec, 0),
         "body" <- S.getelem(spec, 1),
         merge when is_binary(merge) <- S.getprop(S.getelem(spec, 2), "`$MERGE`"),
         [_, key] <- Regex.run(~r/^`\.([^.`$]+)`$/, merge) do
      key
    else
      _ -> nil
    end
  end

  # THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
  # `transform.res: `body.item`` describes an API that answers {"item": {...}}
  # and the response transform unwraps that key on the way back. Returning the
  # bare payload means the transform unwraps a property that is not there and
  # the caller gets nothing. Mirrors the go/ts/lua/php mocks.
  defp envelope(fctx, data) do
    spec = S.getprop(S.getprop(S.getprop(fctx, "point"), "transform"), "res")
    key = item_envelope_key(spec)

    if key != nil and S.islist(data) do
      S.jt(for i <- 0..(S.size(data) - 1)//1, do: S.jm([key, S.getelem(data, i)]))
    else
      # Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
      # GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
      case {data, spec} do
        {nil, _} ->
          data

        {_, s} when is_binary(s) ->
          case Regex.run(~r/^`body\.(.+)`$/, s) do
            [_, inner] ->
              inner
              |> String.split(".")
              |> Enum.reverse()
              |> Enum.reduce(data, fn seg, out -> S.jm([seg, out]) end)

            _ ->
              data
          end

        _ ->
          data
      end
    end
  end

  defp respond(fctx, status, data, extra \\ nil) do
    payload = envelope(fctx, data)

    out =
      S.jm([
        "status", status,
        "statusText", "OK",
        "json", fn -> payload end,
        # Chunks, not text: the mock offers no text.
        "body", ["not-used"]
      ])

    if S.ismap(extra) do
      Enum.each(H.entries(extra), fn {k, v} -> S.setprop(out, k, v) end)
    end

    {out, nil}
  end

  defp held?(src, key) do
    v = if src != nil, do: S.getprop(src, key), else: nil
    v != nil and v != "__UNDEFINED__"
  end

  defp respond_op(f, entity, fctx) do
    op = S.getprop(fctx, "op")
    opname = S.getprop(op, "name")
    entmap = S.getprop(entity, S.getprop(op, "entity"))
    entmap = if S.ismap(entmap), do: entmap, else: S.jm([])

    case opname do
      "load" ->
        args = build_args(f, fctx, op, S.getprop(fctx, "reqmatch"))
        found = S.select(entmap, args)
        ent = S.getelem(found, 0)

        if ent == nil do
          respond(fctx, 404, nil, S.jm(["statusText", "Not found"]))
        else
          S.delprop(ent, "$KEY")
          respond(fctx, 200, S.clone(ent))
        end

      "list" ->
        args = build_args(f, fctx, op, S.getprop(fctx, "reqmatch"))
        found = S.select(entmap, args)

        if found == nil do
          respond(fctx, 404, nil, S.jm(["statusText", "Not found"]))
        else
          if S.islist(found) and S.size(found) > 0 do
            Enum.each(0..(S.size(found) - 1), fn i -> S.delprop(S.getelem(found, i), "$KEY") end)
          end

          respond(fctx, 200, S.clone(found))
        end

      opn when opn in ["update", "patch"] ->
        reqdata = S.getprop(fctx, "reqdata")
        # `$body` travels on the wire alone; the record is the rest.
        rec = if S.ismap(reqdata), do: S.clone(reqdata), else: S.jm([])
        S.delprop(rec, "$body")
        args = build_args(f, fctx, op, rec)
        found = S.select(entmap, args)
        ent = S.getelem(found, 0)

        if ent == nil do
          # update miss: 404, never another record
          respond(fctx, 404, nil, S.jm(["statusText", "Not found"]))
        else
          if S.ismap(ent) and S.ismap(reqdata) do
            S.merge(S.jt([ent, rec]))
          end

          S.delprop(ent, "$KEY")
          respond(fctx, 200, S.clone(ent))
        end

      "remove" ->
        args = build_args(f, fctx, op, S.getprop(fctx, "reqmatch"))
        found = S.select(entmap, args)
        ent = S.getelem(found, 0)

        if S.ismap(ent) do
          eid = S.getprop(ent, "id")
          S.delprop(entmap, eid)
        end

        respond(fctx, 200, nil)

      "create" ->
        build_args(f, fctx, op, S.getprop(fctx, "reqdata"))
        eid = Utility.param_value(fctx, S.getprop(fctx, "point"), "id")
        eid = if eid == nil, do: gen_id(), else: eid
        ent = S.clone(S.getprop(fctx, "reqdata"))

        if S.ismap(ent) do
          S.delprop(ent, "$body")
          S.setprop(ent, "id", eid)
          id_field = declared_id_field(S.getprop(fctx, "config"), S.getprop(op, "entity"))
          if id_field != nil and S.getprop(ent, id_field) == nil, do: S.setprop(ent, id_field, eid)
          if is_binary(eid), do: S.setprop(entmap, eid, ent)
          S.delprop(ent, "$KEY")
          respond(fctx, 200, S.clone(ent))
        else
          respond(fctx, 200, ent)
        end

      _ ->
        respond(fctx, 404, nil, S.jm(["statusText", "Unknown operation"]))
    end
  end

  defp gen_id do
    :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
  end

  defp point_terminal?(p) do
    parts = S.getprop(p, "parts")
    n = if S.islist(parts), do: S.size(parts), else: 0
    last = if n > 0, do: S.getelem(parts, n - 1), else: nil
    is_binary(last) and String.starts_with?(last, "{")
  end

  defp point_depth(p) do
    parts = S.getprop(p, "parts")
    if S.islist(parts), do: S.size(parts), else: 0
  end

  # The entity's own endpoint: a terminal `{param}` marks a record route,
  # and among equals the shallower path wins (the same rule as make_point).
  defp pick_point(points) do
    n = if S.islist(points), do: S.size(points), else: 0

    if n == 0 do
      nil
    else
      rest = if n > 1, do: Enum.to_list(1..(n - 1)), else: []

      Enum.reduce(rest, S.getelem(points, 0), fn i, point ->
        cand = S.getelem(points, i)

        cond do
          point_terminal?(cand) != point_terminal?(point) -> if point_terminal?(cand), do: cand, else: point
          point_depth(cand) < point_depth(point) -> cand
          true -> point
        end
      end)
    end
  end

  defp reqd_names(point, kind) do
    reqd_args = S.select(S.getpath(point, "args." <> kind), S.jm(["reqd", true]))
    S.transform(reqd_args, S.jt(["`$EACH`", "", "`$KEY.name`"]))
  end

  # The entity's declared identity field (`entity.id.field`), where it names
  # one other than the `id` every record already carries.
  def declared_id_field(config, entname) when is_binary(entname) do
    field = S.getpath(config, S.jt(["entity", entname, "id", "field"]))
    if is_binary(field) and field != "" and field != "id", do: field, else: nil
  end

  def declared_id_field(_config, _entname), do: nil

  # Build a struct select query ($AND of $OR alternatives) from the required
  # params + id, resolving each value through the pipeline param resolver.
  def build_args(_f, ctx, op, args) do
    opname = S.getprop(op, "name")
    config = S.getprop(ctx, "config")
    entname = Context.entity_name(S.getprop(ctx, "entity"))
    points = S.getpath(config, "entity." <> entname <> ".op." <> opname <> ".points")
    point = pick_point(points)
    # Path AND query: a path-only read misses a query-addressed record
    # (e.g. GET /result?trace_id=), which has no path param at all.
    reqd_params = reqd_names(point, "params")
    reqd_query = reqd_names(point, "query")

    qand = S.jt([])
    q = S.jm(["`$AND`", qand])

    idfrom = S.getpath(config, "entity." <> entname <> ".id.from")
    given = if args != nil, do: S.keysof(args), else: []

    # With no id in the call, the entity's held id (or composite parts) stands in.
    names =
      if held?(args, "id") do
        given
      else
        declared = S.getpath(config, "entity." <> entname <> ".id.parts")

        parts =
          cond do
            S.islist(declared) -> Enum.map(0..(S.size(declared) - 1)//1, &to_string(S.getelem(declared, &1)))
            opname == "list" -> []
            true -> ["id"]
          end

        Enum.reduce(parts, given, fn pname, acc ->
          if pname not in acc and (held?(S.getprop(ctx, "match"), pname) or held?(S.getprop(ctx, "data"), pname)),
            do: acc ++ [pname],
            else: acc
        end)
      end

    Enum.each(names, fn key ->
      is_id = key == "id"
      is_reqd = not S.isempty(S.select(reqd_params, key)) or not S.isempty(S.select(reqd_query, key))

      if is_id or is_reqd do
        v = Utility.param_value(ctx, S.getprop(ctx, "point"), key)
        ka = if S.getprop(op, "alias") != nil, do: S.getprop(S.getprop(op, "alias"), key), else: nil

        qor = S.jt([S.jm([key, v])])
        if is_binary(ka), do: Feature.list_push(qor, S.jm([ka, v]))

        # An alternative, never a replacement: a seed keeping the parameter
        # flat is still found.
        kf = if idfrom != nil, do: S.getprop(idfrom, key), else: nil

        if is_binary(kf) and kf != key do
          nest = kf |> String.split(".") |> Enum.reverse() |> Enum.reduce(v, fn seg, acc -> S.jm([seg, acc]) end)
          Feature.list_push(qor, nest)
        end

        Feature.list_push(qand, S.jm(["`$OR`", qor]))
      end
    end)

    ctrl = S.getprop(ctx, "ctrl")
    explain = if ctrl != nil, do: S.getprop(ctrl, "explain"), else: nil
    if explain != nil, do: S.setprop(explain, "test", S.jm(["query", q]))

    q
  end

  # Counter-driven network simulation over the mock transport.
  defp make_netsim(f, net, inner) do
    S.setprop(f, "_netcalls", 0)

    # Injectable sleep lives in the `net` block (net.sleep), not feature opts.
    fn fctx, url, fetchdef ->
      call = S.getprop(f, "_netcalls") + 1
      S.setprop(f, "_netcalls", call)
      netsleep = fn ms -> ProjectName.Feature.wait(f, ms, fetchdef, S.getprop(net, "sleep")) end

      out = cond do
        S.getprop(net, "offline") == true ->
          netsleep.(pick_latency(net))
          {nil, Context.make_error(fctx, "netsim_offline", "Simulated network offline (URL was: \"" <> url <> "\")")}

        call <= H.to_int(H.or_(S.getprop(net, "errorTimes"), 0)) ->
          netsleep.(pick_latency(net))
          {nil, Context.make_error(fctx, "netsim_conn", "Simulated connection error (call " <> Integer.to_string(call) <> ")")}

        call <= H.to_int(H.or_(S.getprop(net, "failTimes"), 0)) ->
          netsleep.(pick_latency(net))
          status = H.or_(S.getprop(net, "failStatus"), 503)

          respond(fctx, status, nil,
            S.jm(["statusText", "Simulated Failure", "headers", S.jm([])]))

        true ->
          if netsleep.(pick_latency(net)),
            do: ProjectName.Feature.aborted(fctx),
            else: inner.(fctx, url, fetchdef)
      end

      if ProjectName.Feature.aborted?(fetchdef), do: ProjectName.Feature.aborted(fctx), else: out
    end
  end

  defp pick_latency(net) do
    latency = S.getprop(net, "latency")

    cond do
      latency == nil -> 0
      is_number(latency) and not is_boolean(latency) -> if latency < 0, do: 0, else: latency
      not S.ismap(latency) -> 0
      true ->
        mn = H.to_int(H.or_(S.getprop(latency, "min"), 0))
        mxv = S.getprop(latency, "max")
        mx = if mxv == nil, do: mn, else: H.to_int(mxv)
        if mx <= mn, do: mn, else: mn + div(mx - mn, 2)
    end
  end
end
