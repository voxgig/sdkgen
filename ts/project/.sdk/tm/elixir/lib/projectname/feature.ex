# ProjectName SDK feature base + shared helpers.
#
# A feature instance is a reference-stable struct map node carrying its
# name/version/active/options plus any per-instance state, and a member
# closure per hook it implements (keyed by hook name — PreRequest, PrePoint,
# ...). feature_hook dispatches by reading `getprop(f, name)` and calling it
# when it is a function, so a feature only installs the hooks it needs (a
# base feature installs none — the no-op equivalent of the donor base).

defmodule ProjectName.Feature do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H

  # Base node: name, version, active(true), empty options.
  def base(name, version \\ "0.0.1") do
    f = S.jm([])
    S.setprop(f, "name", name)
    S.setprop(f, "version", version)
    S.setprop(f, "active", true)
    S.setprop(f, "options", S.jm([]))
    f
  end

  def install(f, name, fun), do: S.setprop(f, name, fun)

  def get_name(f), do: S.getprop(f, "name")

  def new, do: base("base")

  # options accessor
  def opts(f), do: H.or_(S.getprop(f, "options"), S.jm([]))

  # Set active from options.active == true (the common init prologue).
  def init_common(f, ctx, options) do
    S.setprop(f, "client", S.getprop(ctx, "client"))
    o = if S.ismap(options), do: options, else: S.jm([])
    S.setprop(f, "options", o)
    active = S.getprop(o, "active") == true
    S.setprop(f, "active", active)
    active
  end

  def active?(f), do: S.getprop(f, "active") == true

  # The utility's clean, or the shipped one when a caller-built utility (the
  # test harness) carries no such member. What a feature emits, it cleans.
  def clean(ctx, v) do
    case util_member(ctx, "clean") do
      nil -> ProjectName.Utility.clean_impl(ctx, v)
      f -> f.(ctx, v)
    end
  end

  def clean_add(ctx, v) do
    case util_member(ctx, "clean_add") do
      nil -> ProjectName.Utility.clean_add_impl(ctx, v)
      f -> f.(ctx, v)
    end
  end

  defp util_member(ctx, name) do
    u = if S.ismap(ctx), do: S.getprop(ctx, "utility"), else: nil
    f = if S.ismap(u), do: S.getprop(u, name), else: nil
    if S.isfunc(f), do: f, else: nil
  end

  # Injectable clock (ms) — options.now() when a function, else wall clock.
  def now(f) do
    n = S.getprop(opts(f), "now")
    if S.isfunc(n), do: n.(), else: System.system_time(:millisecond)
  end

  # Injectable sleep — options.sleep(ms) when a function, else real sleep.
  def sleep(f, ms) do
    if ms != nil and ms > 0 do
      s = S.getprop(opts(f), "sleep")
      if S.isfunc(s), do: s.(ms), else: :timer.sleep(trunc(ms))
    end

    nil
  end

  # True once a signal (a function of no arguments) answers true.
  def cancelled?(signal), do: is_function(signal, 0) and signal.() == true

  # True once the fetch definition's signal, the caller's, is cancelled.
  def aborted?(fetchdef), do: S.ismap(fetchdef) and cancelled?(S.getprop(fetchdef, "signal"))

  def aborted(ctx), do: {nil, ProjectName.Context.make_error(ctx, "request_aborted", "request aborted")}

  # Sleeps as sleep/2 does, polling the fetch definition's signal; true once
  # it is cancelled.
  def wait(f, ms, fetchdef, s \\ nil) do
    s = if s == nil, do: S.getprop(opts(f), "sleep"), else: s

    cond do
      aborted?(fetchdef) -> true
      ms == nil or ms <= 0 -> false
      S.isfunc(s) ->
        s.(ms)
        aborted?(fetchdef)

      true -> poll(System.monotonic_time(:millisecond) + trunc(ms), fetchdef)
    end
  end

  defp poll(finish, fetchdef) do
    left = finish - System.monotonic_time(:millisecond)

    cond do
      aborted?(fetchdef) -> true
      left <= 0 -> false
      true ->
        :timer.sleep(min(left, 10))
        poll(finish, fetchdef)
    end
  end

  # Push onto a struct list node (append).
  def list_push(vlist, val), do: S.setprop(vlist, S.size(vlist), val)

  # Append to a list of records, which keeps the last `max` of them.
  def push_record(f, records, record) do
    list_push(records, record)
    mx = S.getprop(opts(f), "max")
    drop_first(records, S.size(records) - if(mx == nil, do: 1000, else: max(0, mx)))
  end

  defp drop_first(_records, n) when n <= 0, do: nil

  defp drop_first(records, n) do
    S.delprop(records, 0)
    drop_first(records, n - 1)
  end

  # Runs fun as the one process at a time that holds owner's lock: a struct
  # write rewrites the whole node, so requests in other processes writing at
  # once would drop each other's changes. A holder that asks again runs at
  # once.
  def locked(owner, fun) do
    key = {__MODULE__, owner}

    if Process.get(key) == true do
      fun.()
    else
      ProjectName.Feature.Lock.take(key)
      Process.put(key, true)

      try do
        fun.()
      after
        Process.delete(key)
        ProjectName.Feature.Lock.give(key)
      end
    end
  end

  # Runs fun once for every process that asks while it runs: each of them
  # takes its result, and the next to ask after it ends runs it again.
  def flight(owner, fun), do: ProjectName.Feature.Lock.flight({__MODULE__, :flight, owner}, fun)

  # Get-or-create a tracking node on the client under `key`. Each feature of
  # the client writes the client node, so a create takes the client's lock.
  def track_node(client, key, init_node) do
    case S.getprop(client, key) do
      nil ->
        locked(client, fn ->
          case S.getprop(client, key) do
            nil ->
              S.setprop(client, key, init_node)
              init_node

            t ->
              t
          end
        end)

      t ->
        t
    end
  end

  # Names headers a feature wrote anew for this call: the cache leaves them
  # out of its key.
  def add_percall(ctx, names) do
    S.setprop(S.getprop(ctx, "out"), "percall", percall(ctx) ++ names)
  end

  def percall(ctx), do: S.getprop(S.getprop(ctx, "out"), "percall", [])

  # Case-insensitive header lookup, nil when absent.
  def header_get(headers, name) do
    lower = String.downcase(name)

    Enum.find_value(H.entries(headers), fn {k, v} ->
      if String.downcase(to_string(k)) == lower, do: v
    end)
  end

  # Case-insensitive presence test.
  def header_has?(headers, name) do
    lower = String.downcase(name)
    Enum.any?(H.entries(headers), fn {k, _v} -> String.downcase(to_string(k)) == lower end)
  end
end


# Grants each lock to one process at a time, in the order they asked, and
# takes it back from a holder that dies, as the timeout feature's worker can.
# A flight whose runner fails or dies passes to the first process waiting.
defmodule ProjectName.Feature.Lock do
  @moduledoc false
  use GenServer

  def take(key), do: GenServer.call(server(), {:take, key}, :infinity)

  def give(key), do: GenServer.cast(server(), {:give, key, self()})

  def flight(key, fun) do
    case GenServer.call(server(), {:join, key}, :infinity) do
      {:landed, result} ->
        result

      :run ->
        try do
          fun.()
        catch
          kind, reason ->
            GenServer.cast(server(), {:land, key, self(), nil})
            :erlang.raise(kind, reason, __STACKTRACE__)
        else
          result ->
            GenServer.cast(server(), {:land, key, self(), {:landed, result}})
            result
        end
    end
  end

  defp server do
    case Process.whereis(__MODULE__) do
      nil ->
        case GenServer.start(__MODULE__, nil, name: __MODULE__) do
          {:ok, pid} -> pid
          {:error, {:already_started, pid}} -> pid
        end

      pid ->
        pid
    end
  end

  # held: key => {pid, ref}; waiting: key => queue of {from, ref}; keys: ref => key;
  # flights: key => {{pid, ref}, [{from, ref}]}, runner and waiters; flying: ref => key.
  # Led by init: an application stopping kills every process its master leads,
  # and this one would go with the application of the process that started it.
  @impl true
  def init(nil) do
    Process.group_leader(self(), Process.whereis(:init))
    {:ok, %{held: %{}, waiting: %{}, keys: %{}, flights: %{}, flying: %{}}}
  end

  @impl true
  def handle_call({:join, key}, {pid, _} = from, state) do
    ref = Process.monitor(pid)
    state = %{state | flying: Map.put(state.flying, ref, key)}

    case Map.get(state.flights, key) do
      nil ->
        {:reply, :run, %{state | flights: Map.put(state.flights, key, {{pid, ref}, []})}}

      {runner, waiters} ->
        {:noreply, %{state | flights: Map.put(state.flights, key, {runner, waiters ++ [{from, ref}]})}}
    end
  end

  def handle_call({:take, key}, {pid, _} = from, state) do
    ref = Process.monitor(pid)
    state = %{state | keys: Map.put(state.keys, ref, key)}

    if Map.has_key?(state.held, key) do
      queue = Map.get(state.waiting, key, :queue.new())
      {:noreply, %{state | waiting: Map.put(state.waiting, key, :queue.in({from, ref}, queue))}}
    else
      {:reply, :ok, %{state | held: Map.put(state.held, key, {pid, ref})}}
    end
  end

  @impl true
  def handle_cast({:land, key, pid, landed}, state) do
    case Map.get(state.flights, key) do
      {{^pid, ref}, waiters} ->
        Process.demonitor(ref, [:flush])
        state = %{state | flying: Map.delete(state.flying, ref)}

        if nil == landed do
          {:noreply, rerun(state, key, waiters)}
        else
          flying =
            Enum.reduce(waiters, state.flying, fn {from, wref}, flying ->
              Process.demonitor(wref, [:flush])
              GenServer.reply(from, landed)
              Map.delete(flying, wref)
            end)

          {:noreply, %{state | flying: flying, flights: Map.delete(state.flights, key)}}
        end

      _ ->
        {:noreply, state}
    end
  end

  def handle_cast({:give, key, pid}, state) do
    case Map.get(state.held, key) do
      {^pid, ref} ->
        Process.demonitor(ref, [:flush])
        {:noreply, pass(%{state | keys: Map.delete(state.keys, ref)}, key)}

      _ ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.fetch(state.keys, ref) do
      {:ok, key} ->
        state = %{state | keys: Map.delete(state.keys, ref)}

        case Map.get(state.held, key) do
          {_, ^ref} ->
            {:noreply, pass(state, key)}

          _ ->
            queue = Map.get(state.waiting, key, :queue.new())
            queue = :queue.filter(fn {_, r} -> r != ref end, queue)
            {:noreply, %{state | waiting: waiting(state.waiting, key, queue)}}
        end

      :error ->
        {:noreply, flown(state, ref)}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # A dead runner's flight passes on; a dead waiter is dropped.
  defp flown(state, ref) do
    case Map.pop(state.flying, ref) do
      {nil, _} ->
        state

      {key, flying} ->
        state = %{state | flying: flying}

        case Map.get(state.flights, key) do
          {{_, ^ref}, waiters} ->
            rerun(state, key, waiters)

          {runner, waiters} ->
            waiters = Enum.reject(waiters, fn {_, wref} -> wref == ref end)
            %{state | flights: Map.put(state.flights, key, {runner, waiters})}

          nil ->
            state
        end
    end
  end

  defp rerun(state, key, waiters) do
    case waiters do
      [{{pid, _} = from, ref} | rest] ->
        GenServer.reply(from, :run)
        %{state | flights: Map.put(state.flights, key, {{pid, ref}, rest})}

      [] ->
        %{state | flights: Map.delete(state.flights, key)}
    end
  end

  # The key goes to the first waiter, or is free when none waits.
  defp pass(state, key) do
    case :queue.out(Map.get(state.waiting, key, :queue.new())) do
      {{:value, {{pid, _} = from, ref}}, rest} ->
        GenServer.reply(from, :ok)
        held = Map.put(state.held, key, {pid, ref})
        %{state | held: held, waiting: waiting(state.waiting, key, rest)}

      {:empty, _} ->
        %{state | held: Map.delete(state.held, key), waiting: Map.delete(state.waiting, key)}
    end
  end

  defp waiting(waiting, key, queue) do
    if :queue.is_empty(queue), do: Map.delete(waiting, key), else: Map.put(waiting, key, queue)
  end
end
