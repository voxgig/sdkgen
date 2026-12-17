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

  # Runs fun as the one process at a time that holds owner's lock: a struct
  # write rewrites the whole node, so requests in other processes writing at
  # once would drop each other's changes. Retried after a millisecond, as a
  # clean registration is; the lock is released if its holder dies, and a
  # holder that asks again runs at once.
  def locked(owner, fun) do
    key = {__MODULE__, owner}

    if Process.get(key) == true do
      fun.()
    else
      held = fn ->
        Process.put(key, true)

        try do
          fun.()
        after
          Process.delete(key)
        end
      end

      case :global.trans({key, self()}, held, [node()], 0) do
        :aborted ->
          Process.sleep(1)
          locked(owner, fun)

        done ->
          done
      end
    end
  end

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
