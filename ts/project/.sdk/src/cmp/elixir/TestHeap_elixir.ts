import {
  cmp,
  each,
  File,
  Content,
  entityCollection,
  opReachable,
} from '@voxgig/sdkgen'


import {
  elixirString,
} from './utility_elixir'

import { elixirAccessor } from './Language_elixir'

import {
  pointParams,
} from './TestClean_elixir'


const WRITES = ['create', 'update', 'patch', 'remove']


// A list and a load that name no parent, and the most writes that name no
// path parameter but the id: a create's action point may name one.
function pick(entity: any[]): { e: any, ops: string[] } | undefined {
  let best: { e: any, ops: string[] } | undefined
  each(entity, (e: any) => {
    const op = e.op || {}
    const free = (name: string, allowed: string[]) =>
      opReachable(op[name], allowed) && pointParams(op[name]).every((p) => allowed.includes(p))
    if (!free('list', []) || !free('load', ['id'])) return
    const ops = ['list', 'load', ...WRITES.filter((w) => free(w, ['id']))]
    if (null == best || ops.length > best.ops.length) best = { e, ops }
  })
  return best
}


const TestHeap = cmp(function TestHeap(props: any) {
  const { model } = props.ctx$
  const { entity } = props
  const Name = model.const.Name
  const chosen = pick(entity)

  File({ name: 'heap_test.exs' }, () => Content(
    null == chosen ? none(Name) : render(Name, chosen, entityCollection(model))))
})


function none(Name: string): string {
  return `# The struct heap test needs an entity whose list and load name no parent.

defmodule ${Name}.HeapTest do
  use ExUnit.Case

  test "heap" do
    IO.puts("heap: no entity with a list and a load that name no parent")
  end
end
`
}


function render(Name: string, chosen: { e: any, ops: string[] }, all: any[]): string {
  const { e, ops } = chosen
  const has = (op: string) => ops.includes(op)
  const calls = [
    `fn e, a -> ${Name}.Entity.${e.Name}.list(e, a.list) end`,
    `fn e, a -> ${Name}.Entity.${e.Name}.load(e, a.load) end`,
    ...WRITES.filter(has).map((op) =>
      `fn e, a -> ${Name}.Entity.${e.Name}.${op}(e, a.${op}) end`),
  ]

  return `# The struct heap after many calls. Every operation runs in a struct scope
# (Voxgig.Struct.scope/1), which frees what the call allocated and nothing
# keeps. A row an operation leaves is reached by its result, by the client
# (the mock's store, a feature's records), or by a cache; any other is a leak.

defmodule ${Name}.HeapTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  # make test passes no --trace, so ExUnit's 60 s default would apply.
  @moduletag timeout: 300_000

  @n 20
  @control_rounds 3
  @entity ${elixirString(e.name)}
  @unscoped {${Name}.Pipeline, :unscoped}
  @recorders ["audit", "cache", "clienttrack", "cost", "debug", "idempotency", "log", "metrics",
              "ratelimit", "telemetry"]
  # Rows a call leaves per record-keeping feature. A bounded buffer evicts an
  # entry from the buffer, not from the heap: the caller may still hold it.
  @keeps %{"audit" => 1, "cost" => 1, "debug" => 2, "telemetry" => 1}
  @bounded ["audit", "debug", "telemetry"]

  defp ent(client), do: ${Name}.${elixirAccessor(e, all)}(client)

  # One call of each operation ${e.Name} has: ${ops.join(', ')}.
  defp ops do
    [
      ${calls.join(',\n      ')}
    ]
  end

  defp load(e, a), do: ${Name}.Entity.${e.Name}.load(e, a.load)

  defp failing(e, arg) do
    ${Name}.Entity.${e.Name}.load(e, arg)
    flunk("a load of a record the mock does not hold answered")
  rescue
    err in ${Name}.Error -> err
  end

  defp record(id), do: S.jm(["id", id, "name", "n"])

  defp client(features \\\\ [], net \\\\ nil) do
    held = S.jm(["h0", record("h0")])
    Enum.each(1..@n, fn i -> S.setprop(held, "r" <> Integer.to_string(i), record("r" <> Integer.to_string(i))) end)
    testopts = S.jm(["entity", S.jm([@entity, held])])
    if net != nil, do: S.setprop(testopts, "net", net)
    feature = S.jm(Enum.flat_map(features, fn {name, opts} -> [name, S.jm(["active", true | opts])] end))
    ${Name}.test(testopts, ${Name}.Omni.at_path(S.jm(["feature", feature])))
  end

  defp args(i) do
    %{
      list: S.jm([]),
      load: S.jm(["id", "h0"]),
      create: S.jm(["name", "c"]),
      update: S.jm(["id", "h0", "name", "u"]),
      patch: S.jm(["id", "h0", "name", "p"]),
      remove: S.jm(["id", "r" <> Integer.to_string(i)]),
      miss: S.jm(["id", "missing"])
    }
  end

  defp has(name), do: ${Name}.FeatureHarness.has_feature(name)

  # The SDK's own caches outside the heap, which the rows they hold hang from.
  defp ours?(key) do
    is_tuple(key) and tuple_size(key) > 0 and is_atom(elem(key, 0)) and
      String.starts_with?(Atom.to_string(elem(key, 0)), "Elixir.${Name}.")
  end

  defp caches, do: for({k, v} <- :persistent_term.get(), ours?(k), do: v)

  defp reach({tag, id}, seen) when tag in [:vmap, :vlist, :vinj] and is_integer(id) do
    if MapSet.member?(seen, id) do
      seen
    else
      case :ets.lookup(:vox_struct_heap, id) do
        [row] -> reach(elem(row, 1), MapSet.put(seen, id))
        _ -> seen
      end
    end
  end

  defp reach([h | t], seen), do: reach(t, reach(h, seen))
  defp reach(t, seen) when is_tuple(t), do: reach(Tuple.to_list(t), seen)
  defp reach(m, seen) when is_map(m), do: reach(Map.to_list(m), seen)

  defp reach(f, seen) when is_function(f) do
    {:env, env} = :erlang.fun_info(f, :env)
    reach(env, seen)
  end

  defp reach(_, seen), do: seen

  # A row starts with its id and its contents, whatever the library puts after them.
  defp rows_since(mark) do
    any = fn size -> put_elem(Tuple.duplicate(:_, size), 0, :"$1") end
    MapSet.new(:ets.select(:vox_struct_heap, for(n <- 3..4, do: {any.(n), [{:>, :"$1", mark}], [:"$1"]})))
  end

  defp mark, do: :erlang.unique_integer([:positive, :monotonic])

  # Whatever the held values and a call's result reach after each call. A row
  # reached once and gone later was dropped by a node that outlives the call
  # (an entity's old match, an evicted record): kept, never freed.
  defp watch(held), do: Process.put(:heap_seen, {held, MapSet.new()})

  defp seen(result) do
    {held, ids} = Process.get(:heap_seen)
    Process.put(:heap_seen, {held, MapSet.union(ids, reach([held, caches(), result], MapSet.new()))})
    result
  end

  # The rows made since mark: those the held values reach, those the results
  # reach besides, those dropped after a call, and those nothing ever reached.
  defp tally(mark, results) do
    {held, ever} = Process.get(:heap_seen)
    made = rows_since(mark)
    kept = MapSet.intersection(made, reach([held, caches()], MapSet.new()))
    owned = MapSet.difference(MapSet.intersection(made, reach(results, MapSet.new())), kept)
    dropped = made |> MapSet.intersection(ever) |> MapSet.difference(kept) |> MapSet.difference(owned)
    lost = made |> MapSet.difference(kept) |> MapSet.difference(owned) |> MapSet.difference(dropped)
    %{kept: MapSet.size(kept), owned: MapSet.size(owned), dropped: MapSet.size(dropped), lost: MapSet.size(lost)}
  end

  # The clients of part one: the six operations and a failing call, a cache
  # hit, a retried call and a timed-out one, where those features exist.
  defp setup_calls do
    base = client()
    cache = if has("cache"), do: client([{"cache", []}])
    timeout = if has("timeout"), do: client([{"timeout", ["ms", 20]}], S.jm(["latency", S.jm(["min", 200, "max", 200])]))

    retried =
      if has("retry") do
        for _ <- 1..@n, do: client([{"retry", ["delay", S.jm(["min", 1, "max", 1])]}], S.jm(["fail", S.jm(["times", 1])]))
      end

    ents = %{base: ent(base), cache: cache && ent(cache), timeout: timeout && ent(timeout),
             retried: retried && Enum.map(retried, &ent/1)}

    # The first calls fill what each client fills once.
    load(ents.base, args(0))
    failing(ents.base, args(0).miss)
    state = %{clients: [base, cache, timeout, retried], ents: ents, args: Enum.map(1..@n, &args/1)}
    watch([state.clients, state.ents, state.args])
    state
  end

  defp run_calls(%{ents: ents, args: all}) do
    for {a, i} <- Enum.with_index(all) do
      [
        Enum.map(ops(), &seen(&1.(ents.base, a))),
        seen(failing(ents.base, a.miss)),
        ents.cache && [seen(load(ents.cache, a)), seen(load(ents.cache, a))],
        ents.retried && seen(load(Enum.at(ents.retried, i), a)),
        ents.timeout && seen(failing(ents.timeout, a.load))
      ]
    end
  end

  defp calls_per_round(state),
    do: length(ops()) + 1 + if(state.ents.cache, do: 2, else: 0) +
          if(state.ents.retried, do: 1, else: 0) + if(state.ents.timeout, do: 1, else: 0)

  test "heap: operations leave only what their results and the clients hold" do
    state = setup_calls()
    m = mark()
    t = tally(m, run_calls(state))

    control = setup_calls()
    Process.put(@unscoped, true)
    cm = mark()

    cresults =
      try do
        run_calls(%{control | args: Enum.take(control.args, @control_rounds)})
      after
        Process.delete(@unscoped)
      end

    c = tally(cm, cresults)

    IO.puts("heap: results: #{@n} rounds of #{calls_per_round(state)} calls: #{t.owned} row(s) held by " <>
              "results, #{t.kept} by the clients, #{t.dropped} dropped by them, #{t.lost} by nothing; " <>
              "unscoped control, #{@control_rounds} rounds: #{c.lost} by nothing")

    assert t.lost == 0
    assert c.lost > 10 * @control_rounds
  end

  test "heap: each call in a scope of its own leaves only what the clients hold" do
    %{clients: clients, args: all} = state = setup_calls()
    [base | _] = clients
    unit = fn c, f -> seen(S.scope(fn -> f.(ent(c)) && :ok end)) end

    reads = fn a ->
      unit.(base, &${Name}.Entity.${e.Name}.list(&1, a.list))
      unit.(base, &load(&1, a))
      unit.(base, &failing(&1, a.miss))
    end

    reads.(args(0))
    m = mark()
    Enum.each(all, reads)
    r = tally(m, [])
    read = r.kept + r.owned + r.dropped + r.lost

    m = mark()

    for {a, i} <- Enum.with_index(all) do
      Enum.each(ops(), fn op -> unit.(base, &op.(&1, a)) end)
      if state.ents.cache, do: unit.(Enum.at(clients, 1), &load(&1, a))
      if state.ents.timeout, do: unit.(Enum.at(clients, 2), &failing(&1, a.load))
      if state.ents.retried, do: unit.(Enum.at(Enum.at(clients, 3), i), &load(&1, a))
    end

    t = tally(m, [])

    IO.puts("heap: own scopes: #{@n} rounds of reads left #{read} row(s); with writes, " <>
              "#{t.kept} row(s) the clients hold, #{t.dropped} dropped by them, #{t.owned + t.lost} by nothing")

    assert read == 0
    assert t.owned + t.lost == 0
  end

  test "heap: features that keep records grow by what they keep" do
    runs =
      for(name <- @recorders, has(name), do: {name, name, []}) ++
        for name <- @bounded, has(name), do: {name, name <> " max 5", ["max", 5]}

    found =
      for {name, label, opts} <- runs do
        c = client([{name, opts}])
        a = args(1)
        S.scope(fn -> load(ent(c), a) && :ok end)
        watch([c, a])
        m = mark()
        Enum.each(1..@n, fn _ -> seen(S.scope(fn -> load(ent(c), a) && :ok end)) end)
        {name, label, tally(m, [])}
      end

    per = fn k -> :erlang.float_to_binary(k / @n, decimals: 1) end

    shown =
      Enum.map_join(found, ", ", fn {_, label, t} -> "#{label} #{per.(t.kept)}+#{per.(t.dropped)}" end)

    IO.puts("heap: records: rows per call (kept+dropped): " <>
              if(shown == "", do: "no recording feature", else: shown))

    for {name, label, t} <- found do
      assert t.owned + t.lost == 0, label <> " left rows nothing holds"
      assert div(t.kept + t.dropped, @n) == Map.get(@keeps, name, 0), label <> " kept other than it records"
    end
  end

  # The secrets feature registers each token a refresh brings, as long as the
  # client lives.
  test "heap: a value registered to be masked leaves no row" do
    root = ${Name}.get_root_ctx(client())
    texts = Enum.map(1..@n, &"ADDED-SECRET-#{&1}")
    m = mark()
    Enum.each(texts, &${Name}.Utility.clean_add(root, &1))
    rows = MapSet.size(rows_since(m))
    masked = Enum.count(texts, &(${Name}.Utility.clean(root, &1) == "[redacted]"))
    IO.puts("heap: values registered to be masked: #{masked} of #{@n} masked, #{rows} row(s) left")
    assert masked == @n
    assert rows == 0
  end

  # What the call allocated is freed when it ends, fetchdef included.
  test "heap: a callback that stores what it is handed reads it later only once kept" do
    {:ok, stored} = Agent.start_link(fn -> nil end)

    fetch = fn hold ->
      fn _url, fd ->
        Agent.update(stored, fn _ -> {hold.(fd), S.getprop(fd, "method")} end)
        {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]),
               "json", fn -> record("h0") end]), nil}
      end
    end

    later = fn hold ->
      c = ${Name}.new(${Name}.Omni.at_path(S.jm(["auth", ${Name}.Omni.auth_off(), "base", "http://heap.test", "system", S.jm(["fetch", fetch.(hold)])])))
      load(ent(c), args(1))
      {fd, method} = Agent.get(stored, & &1)

      try do
        {:ok, S.getprop(fd, "method"), method}
      rescue
        err in ArgumentError -> {:error, Exception.message(err), method}
      end
    end

    without = later.(& &1)
    with = later.(&S.keep/1)
    Agent.stop(stored)

    shown = fn
      {:ok, m, _} -> "reads #{m}"
      {:error, msg, _} -> "raises ArgumentError (#{msg |> String.split("* ") |> List.last() |> String.trim()})"
    end

    IO.puts("heap: a callback that stores what it is handed: without keep/1 the read after the call " <>
              "#{shown.(without)}; with keep/1 it #{shown.(with)}")

    assert {:error, msg, _} = without
    assert msg =~ "3rd argument: not a list"
    assert {:ok, m, m} = with
  end

  defp works(c) do
    e = ent(c)
    a = args(1)
    Enum.count(ops(), fn op -> op.(e, a) != nil end)
  end

  test "heap: a client returned from a scope works after it" do
    c = S.scope(fn -> client() end)
    n = works(c)
    IO.puts("heap: a client returned from a scope: #{n} of ${ops.length} operations")
    assert n == ${ops.length}
  end

  defp cold do
    for {k, _} <- :persistent_term.get(), ours?(k), do: :persistent_term.erase(k)
  end

  test "heap: cold caches filled inside a scope stay filled" do
    cold()
    S.scope(fn -> client() && :ok end)
    n = works(client())
    IO.puts("heap: cold caches filled in a scope, then a second client: #{n} of ${ops.length} operations")
    assert n == ${ops.length}
  end

  test "heap: what an operation fills lazily survives its scope" do
    c = client()
    a = args(1)
    cold()
    n = Enum.count(1..2, fn _ -> S.scope(fn -> load(ent(c), a) != nil end) end)
    IO.puts("heap: lazy fills: #{n} of 2 operations, each in a scope of its own")
    assert n == 2
  end
end
`
}


export {
  TestHeap
}
