# ProjectName SDK generic entity behaviour
#
# Shared construction and data/match operations for every entity. The
# per-entity modules add the op functions (load/list/...) and pass their own
# module in so `make/1` can spawn a fresh instance. Construction and data
# hooks are fired directly (no jostraca marker needed — these are fixed).

defmodule ProjectName.EntityBase do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Plain, Utility, Pipeline}

  # `active` is the one entity option; any other member of the accessor's
  # argument starts the match, so `S.jm(["planet_id", ...])` names the parent.
  def construct(module, client, name, entarg \\ nil) do
    entopts = S.jm([])
    start = S.jm([])

    if entarg != nil do
      Pipeline.scoped(fn ->
        Enum.each(H.entries(native(entarg)), fn {k, v} ->
          S.setprop(if("active" == k, do: entopts, else: start), k, v)
        end)
      end)
    end

    if S.getprop(entopts, "active") == false do
      :ok
    else
      S.setprop(entopts, "active", true)
    end

    ent = S.jm([])
    S.setprop(ent, "_module", module)
    S.setprop(ent, "_name", name)
    S.setprop(ent, "_client", client)
    S.setprop(ent, "_utility", ProjectName.get_utility(client))
    S.setprop(ent, "_entopts", entopts)
    S.setprop(ent, "_data", S.jm([]))
    S.setprop(ent, "_match", H.or_(H.to_map(S.clone(start)), S.jm([])))

    entctx =
      Context.new(S.jm(["entity", ent, "entopts", entopts]), ProjectName.get_root_ctx(client))

    S.setprop(ent, "_entctx", entctx)

    Utility.feature_hook(entctx, "PostConstructEntity")
    ent
  end

  # A map as a caller gives it, as a map node: itself where it is one, nil where
  # it holds no names.
  defp native(given), do: Plain.named(H.deep(given))

  def get_name(ent), do: S.getprop(ent, "_name")

  # Every operation resolves to the ENTITY, not the raw data — the record is
  # reached through data_get/1. `run_op` returns the terminal result value, so
  # the op hands that value back only when the pipeline FAILED (the error
  # shape is utility-configurable); on success it hands back the entity.
  def op_return(ent, ctx, out) do
    result = S.getprop(ctx, "result")

    if result != nil and S.getprop(result, "ok") == true do
      ent
    else
      out
    end
  end

  # A remove resolves to the entity, marked deleted. The instance KEEPS the
  # data it held — a caller can still read what was deleted — but it is no
  # longer a live record.
  def mark_deleted(ent) do
    S.setprop(ent, "_deleted", true)
    ent
  end

  def deleted(ent), do: S.getprop(ent, "_deleted") == true


  def make(ent) do
    module = S.getprop(ent, "_module")
    client = S.getprop(ent, "_client")
    entopts0 = S.getprop(ent, "_entopts")
    opts = S.jm([])
    Enum.each(H.entries(entopts0), fn {k, v} -> S.setprop(opts, k, v) end)
    apply(module, :new, [client, opts])
  end

  # A record never holds a binary source: refused, and the record kept.
  def data_set(ent, args) do
    stray = ProjectName.Binary.source_in(args)

    if stray != nil do
      raise ProjectName.Context.make_error(S.getprop(ent, "_entctx"), "binary_source_refused",
        "A binary source was passed to data_set() in \"" <> stray <> "\": a record never holds one. " <>
          "Send it with the operation that declares the field, or with binary(entity, slot) |> put().")
    end

    if args != nil do
      S.setprop(ent, "_data", Pipeline.scoped(fn -> S.clone(native(args) || args) end))
      Utility.feature_hook(S.getprop(ent, "_entctx"), "SetData")
    end

    ent
  end

  def data_get(ent) do
    Utility.feature_hook(S.getprop(ent, "_entctx"), "GetData")
    S.clone(S.getprop(ent, "_data"))
  end

  def match_set(ent, args) do
    if args != nil do
      S.setprop(ent, "_match", Pipeline.scoped(fn -> S.clone(native(args)) || S.jm([]) end))
      Utility.feature_hook(S.getprop(ent, "_entctx"), "SetMatch")
    end

    ent
  end

  def match_get(ent) do
    Utility.feature_hook(S.getprop(ent, "_entctx"), "GetMatch")
    S.clone(S.getprop(ent, "_match"))
  end

  # Streaming operation. Runs `action` (an op name, e.g. "list") through the
  # full pipeline and returns a lazy Elixir Stream of result items, so
  # incremental output is reachable (a normal op call materialises the whole
  # result). When the streaming feature is active the result carries a
  # `stream` closure and this yields from it (honouring chunkSize); otherwise
  # it falls back to the materialised items, so stream always yields. An
  # entity is yielded as its record, the struct map its data_get/1 returns.
  # `callopts` parameterises the call:
  #   - ctrl:   per-call pipeline control (threaded onto the op ctx);
  #   - signal: an optional 0-arity fn; when it returns true iteration stops.
  def stream(ent, action, args \\ nil, callopts \\ nil),
    do: Pipeline.scoped(fn -> stream_(ent, action, args, callopts) end)

  defp stream_(ent, action, args, callopts) do
    callopts = native(callopts) || S.jm([])
    # A copy: the caller's ctrl gains no key, and explain stays its own record.
    ctrl = S.jm([])
    Enum.each(H.entries(native(S.getprop(callopts, "ctrl"))), fn {k, v} -> S.setprop(ctrl, k, v) end)
    S.setprop(ctrl, "stream", callopts)

    ctxmap =
      S.jm([
        "opname", action,
        "ctrl", ctrl,
        "match", S.getprop(ent, "_match"),
        "data", S.getprop(ent, "_data")
      ])

    Enum.each(H.entries(Plain.named(args)), fn {k, v} -> S.setprop(ctxmap, k, v) end)

    ctx = Context.new(ctxmap, S.getprop(ent, "_entctx"))

    Pipeline.run_op(ctx, fn -> nil end)

    result = S.getprop(ctx, "result")
    signal = S.getprop(callopts, "signal")
    stream_fn = if result != nil, do: S.getprop(result, "stream"), else: nil

    # Inbound: prefer the streaming feature's iterator; else fall back to the
    # materialised items so stream always yields.
    items =
      if S.isfunc(stream_fn) do
        source(ctx, stream_fn)
      else
        rd = if result != nil, do: S.getprop(result, "resdata"), else: nil

        cond do
          S.islist(rd) -> Enum.map(0..(S.size(rd) - 1)//1, fn i -> S.getelem(rd, i) end)
          rd == nil -> []
          true -> [rd]
        end
      end

    items
    |> Stream.take_while(fn _ -> not (S.isfunc(signal) and signal.() == true) end)
    |> Stream.map(&stream_unwrap/1)
    |> guarded(ctx)
  end

  # The streaming feature's items. What its function raises leaves through
  # run_op's catch path; under throw: false the stream is empty.
  defp source(ctx, stream_fn) do
    stream_fn.()
  rescue
    e -> Pipeline.unexpected(ctx, e, __STACKTRACE__) || []
  end

  # A reducer's own exception, told apart from the stream's.
  defmodule CallerRaised do
    defexception [:error, :stack]

    @impl true
    def message(%{error: e}), do: Exception.message(e)
  end

  # The caller iterates after run_op has returned, so what the stream raises
  # leaves as an operation's failure would: PreUnexpected fires, and under
  # throw: false the stream ends. The caller's own reducer runs inside the
  # same reduce; what it raises is only cleaned, as run_op's rescue would.
  defp guarded(enum, ctx) do
    fn acc, fun -> reduce_step(ctx, acc, fn -> Enumerable.reduce(enum, acc, callers(fun)) end) end
  end

  defp callers(fun) do
    fn item, acc ->
      try do
        fun.(item, acc)
      rescue
        e -> reraise(%CallerRaised{error: e, stack: __STACKTRACE__}, __STACKTRACE__)
      end
    end
  end

  defp reduce_step(ctx, acc, step) do
    case stream_step(ctx, acc, step) do
      {:suspended, acc2, cont} -> {:suspended, acc2, fn a -> reduce_step(ctx, a, fn -> cont.(a) end) end}
      done -> done
    end
  end

  defp stream_step(ctx, {_, value}, step) do
    step.()
  rescue
    e in CallerRaised -> reraise(Utility.clean_exception(ctx, e.error), e.stack)
    e -> Pipeline.unexpected(ctx, e, __STACKTRACE__) || {:done, value}
  end

  # Unwrap an entity node to its bare record; recurse into chunk lists.
  defp stream_unwrap(item) do
    cond do
      S.ismap(item) and S.getprop(item, "_module") != nil -> data_get(item)
      is_list(item) -> Enum.map(item, &stream_unwrap/1)
      S.islist(item) -> Enum.map(0..(S.size(item) - 1), fn i -> stream_unwrap(S.getelem(item, i)) end)
      true -> item
    end
  end
end
