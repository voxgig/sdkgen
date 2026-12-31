# ProjectName SDK cost feature
#
# Cost tracking and spend budget. Uses BOTH seams, which is the point of the
# feature: money is spent per HTTP ATTEMPT (a retried call is charged again,
# because the upstream API charges it again), but it is owed by an OPERATION.
# So the transport wrap prices each attempt, and PreDone attributes the
# running total to `<entity>.<op>` (with `:<action>` for a custom action) and
# to the caller (`ctrl.actor`, the same
# actor the audit feature records).
#
# The price of an attempt comes from the first source that answers: a
# response header (`header` x `perUnit`), the rate table (`rates`, keyed
# `<entity>.<op>:<action>` / `<entity>.<op>` / `<op>` / `*`), then the flat
# `unit`. A body figure
# (`path` x `perUnit`, e.g. "usage.total_tokens") is read at PreDone instead,
# from the already-parsed result. A body figure describes the whole call, so
# it REPLACES the per-attempt estimate rather than adding to it.
#
# `budget` caps total spend. With `onBudget` = "deny" a further operation is
# refused at PrePoint, before an endpoint is resolved and before anything
# reaches the network.
#
# ORDER MATTERS. Cost must sit INSIDE the cache, or a response served from
# cache is charged for money that was never spent. Aggregates live on
# `client._cost`; the per-operation accumulator lives on the ctx, the same
# place metrics keeps its start marker.

defmodule ProjectName.Feature.Cost do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Feature, Context, Origin}

  # The per-operation accumulator; `open` counts the attempts sent and not yet
  # charged. It is one value on the ctx, replaced whole: an attempt the
  # deadline kills part way through a change leaves it as it was.
  @pending %{attempts: 0, amount: 0, reported: 0, estimated: 0, source: "none", open: 0}

  def new do
    f = Feature.base("cost")
    Feature.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    Feature.install(f, "PrePoint", fn ctx -> pre_point(f, ctx) end)
    Feature.install(f, "PreDone", fn ctx -> finish(f, ctx, true) end)
    Feature.install(f, "PreUnexpected", fn ctx -> finish(f, ctx, false) end)
    f
  end

  def init(f, ctx, options) do
    active = Feature.init_common(f, ctx, options)

    client = S.getprop(f, "client")
    opts = Feature.opts(f)
    lim = limit(opts)

    Feature.track_node(
      client,
      "_cost",
      S.jm([
        "currency", H.or_(S.getprop(opts, "currency"), "USD"),
        "total", S.jm(["calls", 0, "attempts", 0, "amount", 0, "reported", 0, "estimated", 0]),
        "ops", S.jm([]),
        "actors", S.jm([]),
        "budget", S.jm(["limit", lim, "spent", 0, "remaining", lim, "exceeded", false]),
        "last", nil
      ])
    )

    S.setprop(f, "seq", 0)

    if active do
      utility = S.getprop(ctx, "utility")
      inner = S.getprop(utility, "fetcher")

      # A request to another origin is not the API's to charge.
      S.setprop(utility, "fetcher", fn fctx, url, fd ->
        if Origin.bare_of(fctx, url, fd) != nil,
          do: inner.(fctx, url, fd),
          else: charge(f, fctx, url, fd, inner)
      end)
    end

    nil
  end

  # Budget gate. Runs before endpoint resolution, so a refused call costs
  # nothing at all.
  defp pre_point(f, ctx) do
    if not Feature.active?(f) do
      nil
    else
      # Mark the context as running through the pipeline, so charge knows a
      # PreDone is coming and does not commit the spend itself.
      if pending_of(ctx) == nil, do: put_pending(ctx, @pending)

      opts = Feature.opts(f)
      lim = limit(opts)
      cost = S.getprop(S.getprop(f, "client"), "_cost")
      total = S.getprop(cost, "total")

      spent =
        Feature.locked(f, fn ->
          spent = S.getprop(total, "amount")
          if lim > 0 and spent >= lim, do: S.setprop(S.getprop(cost, "budget"), "exceeded", true)
          spent
        end)

      cond do
        lim <= 0 ->
          nil

        spent < lim ->
          nil

        true ->
          if S.getprop(opts, "onBudget") != "deny" do
            nil
          else
            currency = S.getprop(cost, "currency")

            err =
              Context.make_error(
                ctx,
                "cost_budget",
                "Cost budget of " <>
                  to_string(lim) <>
                  " " <>
                  to_string(currency) <>
                  " is spent (" <>
                  to_string(spent) <>
                  " " <> to_string(currency) <> " used)"
              )

            # Short-circuit endpoint resolution; the pipeline surfaces this error.
            S.setprop(S.getprop(ctx, "out"), "point", err)
            err
          end
      end
    end
  end

  # A failing transport still costs an attempt. Without this, a run of
  # connection-level failures under `retry` (which retries on an error) would
  # be charged nothing at all, and an onBudget = "deny" ceiling could never
  # stop it.
  defp charge(f, ctx, url, fetchdef, inner) do
    # PrePoint's record. direct() and graphql() reach the transport without
    # dispatching any pipeline hook, so none will file theirs: such an attempt
    # is committed below, or it would never be counted and could run past an
    # onBudget = "deny" ceiling indefinitely.
    pending = pending_of(ctx)
    if pending != nil, do: put_pending(ctx, %{pending | open: pending.open + 1})

    {res, err, raised} =
      try do
        {r, e} = inner.(ctx, url, fetchdef)
        {r, e, nil}
      rescue
        e -> {nil, nil, e}
      end

    if pending != nil do
      put_pending(ctx, tally(f, ctx, pending, res, url))
    else
      call = %{key: "_.direct", entity: "_", op: "direct", action: nil}
      commit(f, ctx, tally(f, ctx, @pending, res, url), call, Feature.opts(f))
    end

    if raised != nil, do: raise(raised), else: {res, err}
  end

  # The record with one attempt more, priced by its answer where one was read.
  defp tally(f, ctx, pending, res, url) do
    {amount, source} = price(f, ctx, res, url)

    cost = S.getprop(S.getprop(f, "client"), "_cost")
    total = S.getprop(cost, "total")

    # Accumulated here, committed once at PreDone. Adding each attempt to the
    # running total and then subtracting it again when a body figure
    # supersedes it loses precision to catastrophic cancellation
    # (5 + (0.01 - 5) is not 0.01 in binary floating point).
    #
    # Reported and estimated are kept apart per ATTEMPT, not per operation: a
    # 503 priced from the rate table followed by a 200 carrying the cost
    # header is part estimate, part reported, and collapsing both into the
    # final attempt's category would corrupt the split.
    Feature.locked(f, fn -> S.setprop(total, "attempts", S.getprop(total, "attempts") + 1) end)

    bucket = if source == "header" or source == "body", do: :reported, else: :estimated

    %{pending | attempts: pending.attempts + 1, amount: pending.amount + amount, source: source}
    |> Map.update!(bucket, &(&1 + amount))
  end

  defp pending_of(ctx), do: S.getprop(ctx, "_cost_pending")

  defp put_pending(ctx, pending), do: S.setprop(ctx, "_cost_pending", pending)

  # PreDone attributes the operation's spend; PreUnexpected commits a FAILED
  # operation's, since PreDone never runs when the pipeline raises. Whichever
  # fires first consumes the pending entry, so it commits exactly once.
  defp finish(f, ctx, done) do
    if not Feature.active?(f) do
      nil
    else
      pending = uncharged(f, ctx, pending_of(ctx))

      cond do
        pending == nil ->
          nil

        # A FAILED operation that made no attempt never reached the network:
        # PrePoint creates the pending entry to mark the context as piped, and
        # then the budget gate refuses the call (rbac, or an unresolvable
        # endpoint, short-circuits just as early). Committing it would count a
        # call that never happened and file a zero-amount record as `last`.
        #
        # A SUCCEEDED operation that made no attempt is the opposite case: it
        # was served from the cache. That is a real call, and the fact that it
        # cost nothing is the whole point of ordering cost inside the cache.
        not done and pending.attempts == 0 ->
          S.delprop(ctx, "_cost_pending")
          nil

        true ->
          S.delprop(ctx, "_cost_pending")
          call = %{
            key: H.op_file_key(ctx),
            entity: entity_of(ctx),
            op: opname_of(ctx),
            action: H.op_action(ctx)
          }

          commit(f, ctx, pending, call, Feature.opts(f))
      end
    end
  end

  # An attempt the deadline killed was sent all the same: charged at the end of
  # its operation, as one that got no answer. It names the source only where no
  # other did.
  defp uncharged(f, ctx, %{open: open} = pending) when open > 0 do
    charged = tally(f, ctx, pending, nil, "")
    source = if pending.source == "none", do: charged.source, else: pending.source
    uncharged(f, ctx, %{charged | open: open - 1, source: source})
  end

  defp uncharged(_f, _ctx, pending), do: pending

  # Commit one operation's spend: totals, budget, per-op and per-actor
  # attribution, and the record. Shared by finish and the raw-request path in
  # charge, which has no PreDone to reach.
  # `call` names what the spend is filed under: its key, entity, op and action.
  defp commit(f, ctx, pending, call, opts) do
    cost = S.getprop(S.getprop(f, "client"), "_cost")
    total = S.getprop(cost, "total")

    # A body figure prices the whole call, so it replaces the per-attempt
    # estimate rather than adding to it - and, being server-stated, the whole
    # amount counts as reported.
    body = body_amount(ctx, opts)

    {amount, reported, estimated, source} =
      if body == nil do
        {pending.amount, pending.reported, pending.estimated, pending.source}
      else
        {body, body, 0, "body"}
      end

    ctrl = S.getprop(ctx, "ctrl")
    actor = if ctrl != nil, do: S.getprop(ctrl, "actor"), else: nil
    actor = if actor == nil, do: S.getprop(opts, "actor"), else: actor
    actor = if actor == nil, do: "anonymous", else: actor

    # The spend, its sequence number and the last record change together.
    record =
      Feature.locked(f, fn ->
        spend(cost, amount, reported, estimated)
        S.setprop(total, "calls", S.getprop(total, "calls") + 1)
        bump(S.getprop(cost, "ops"), call.key, amount)
        bump(S.getprop(cost, "actors"), to_string(actor), amount)

        seq = H.or_(S.getprop(f, "seq"), 0) + 1
        S.setprop(f, "seq", seq)

        record =
          Feature.clean(ctx, S.jm([
            "seq", seq,
            "entity", call.entity,
            "op", call.op,
            "actor", actor,
            "amount", amount,
            "currency", S.getprop(cost, "currency"),
            "source", source,
            "attempts", pending.attempts
          ] ++ if(call.action == nil, do: [], else: ["action", call.action])))

        S.setprop(cost, "last", record)
        record
      end)

    sink = S.getprop(opts, "sink")

    if S.isfunc(sink) do
      # A sink must never break the call it is reporting on.
      try do
        sink.(record)
      rescue
        _ -> nil
      end
    end

    nil
  end

  # Price one attempt: a header figure the API reported, else the rate table,
  # else the flat unit. A redirect can leave the answer with another origin;
  # one with no origin, which a transport given relative URLs reports, is the
  # API's.
  defp price(f, ctx, res, url) do
    opts = Feature.opts(f)
    header = S.getprop(opts, "header")
    answered = H.str_or(H.get_ctx_prop(res, "url"), url)
    foreign = Origin.origin_of(answered) != "" and not Origin.api_origin?(ctx, answered)

    hv =
      if is_binary(header) and header != "" and not foreign do
        header_num(res, header)
      else
        nil
      end

    cond do
      hv != nil ->
        {hv * per_unit(opts), "header"}

      true ->
        rate = rate_for(ctx, opts)
        unit = S.getprop(opts, "unit")

        cond do
          rate != nil -> {rate, "table"}
          is_number(unit) and unit != 0 -> {unit, "unit"}
          true -> {0, "none"}
        end
    end
  end

  # The rate table is keyed as rbac's rules are.
  defp rate_for(ctx, opts) do
    rates = S.getprop(opts, "rates")
    rates = if S.ismap(rates), do: rates, else: S.jm([])

    Enum.find_value(H.op_keys(ctx), fn key ->
      v = S.getprop(rates, key)
      if is_number(v) and not is_boolean(v), do: v
    end)
  end

  # A usage figure from the parsed result body, priced by perUnit. Read here,
  # not at the transport seam, because the body is consumed once.
  defp body_amount(ctx, opts) do
    path = S.getprop(opts, "path")
    result = S.getprop(ctx, "result")
    body = if result != nil, do: S.getprop(result, "body"), else: nil

    if not is_binary(path) or path == "" or not S.ismap(body) do
      nil
    else
      v = S.getpath(body, path)
      if is_number(v) and not is_boolean(v), do: v * per_unit(opts), else: nil
    end
  end

  defp spend(cost, amount, reported, estimated) do
    total = S.getprop(cost, "total")
    S.setprop(total, "amount", S.getprop(total, "amount") + amount)
    S.setprop(total, "reported", S.getprop(total, "reported") + reported)
    S.setprop(total, "estimated", S.getprop(total, "estimated") + estimated)

    budget = S.getprop(cost, "budget")
    lim = S.getprop(budget, "limit")
    spent = S.getprop(total, "amount")
    S.setprop(budget, "spent", spent)

    if lim > 0 do
      S.setprop(budget, "remaining", max(0, lim - spent))
      if spent >= lim, do: S.setprop(budget, "exceeded", true)
    else
      S.setprop(budget, "remaining", 0)
    end

    nil
  end

  defp bump(bucket, key, amount) do
    b = S.getprop(bucket, key)

    b =
      if b == nil do
        nb = S.jm(["calls", 0, "amount", 0])
        S.setprop(bucket, key, nb)
        nb
      else
        b
      end

    S.setprop(b, "calls", S.getprop(b, "calls") + 1)
    S.setprop(b, "amount", S.getprop(b, "amount") + amount)
    nil
  end

  # HTTP header names are case-insensitive and a custom transport keeps
  # conventional casing ("X-Request-Cost"), so header_get scans rather than
  # indexes.
  defp header_num(res, name) do
    headers = if S.ismap(res), do: S.getprop(res, "headers"), else: nil

    if not S.ismap(headers) do
      nil
    else
      v = Feature.header_get(headers, name)

      cond do
        is_number(v) and not is_boolean(v) -> v
        is_binary(v) -> parse_num(v)
        true -> nil
      end
    end
  end

  defp parse_num(s) do
    case Float.parse(String.trim(s)) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp entity_of(ctx) do
    name = Context.entity_name(S.getprop(ctx, "entity"))
    name = if name == "_", do: "", else: name

    if name == "" do
      op = S.getprop(ctx, "op")
      oe = if op != nil, do: S.getprop(op, "entity"), else: nil
      if is_binary(oe) and oe != "", do: oe, else: "_"
    else
      name
    end
  end

  defp opname_of(ctx) do
    op = S.getprop(ctx, "op")
    nm = if op != nil, do: S.getprop(op, "name"), else: nil
    if is_binary(nm) and nm != "", do: nm, else: "_"
  end

  defp per_unit(opts) do
    p = S.getprop(opts, "perUnit")
    if is_number(p) and not is_boolean(p), do: p, else: 0
  end

  defp limit(opts) do
    b = S.getprop(opts, "budget")
    if is_number(b) and not is_boolean(b), do: b, else: 0
  end
end
