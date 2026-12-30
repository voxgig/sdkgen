# ProjectName SDK utility: option

defmodule ProjectName.Option do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H

  @option ProjectName.Schema.option()

  @secrets ProjectName.Feature.Secrets

  # Each option in slot order, then what make_options derives, in the slots after.
  @entries @option |> Map.values() |> Enum.sort_by(& &1["slot"])
  @size length(@entries)

  @derived %{
    "featureorder" => %{"slot" => @size},
    "testmode" => %{"slot" => @size + 1},
    "set" => %{"slot" => @size + 2},
    "allowmethod" => %{"slot" => @size + 3, "derive" => "allow.method"},
    "allowop" => %{"slot" => @size + 4, "derive" => "allow.op"},
    # A base the caller gave wins over a point's servers; its variables fill theirs.
    "server" => %{"slot" => @size + 5, "derive" => "server.variable"}
  }

  # The slot of a scheme's kind that carries its credential. Basic's password
  # is its `pass` slot, and a signing key's secret its `secret` slot.
  @credential_slot %{
    "apikey" => "key",
    "bearer" => "token",
    "basic" => "user",
    "hmac" => "id",
    "client" => "token",
    "refresh" => "token"
  }

  # Each feature's options by the key its source reads.
  @feature Enum.reduce(@entries, %{}, fn
             %{"feature" => name, "key" => key} = entry, acc when is_binary(name) and is_binary(key) ->
               Map.update(acc, name, %{key => entry}, &Map.put(&1, key, entry))

             _entry, acc ->
               acc
           end)

  # The active options by the path a caller sets them at.
  @at for entry <- @entries, entry["active"] == true, into: %{}, do: {entry["path"], entry}

  def entries, do: @entries

  def entry(id), do: Map.get(@option, id)

  def derived(name), do: Map.get(@derived, name)

  # Where a caller sets an option, by its id.
  def path(id) do
    case entry(id) do
      %{"path" => path} -> path
      _ -> id
    end
  end

  # An option's value, from the table the client's context carries.
  def option(_ctx, nil), do: nil

  def option(ctx, entry) do
    case prop(ctx, "optable") do
      table when is_tuple(table) -> elem(table, entry["slot"])
      _ -> untabled(ctx, entry)
    end
  end

  # A context built by hand has no table: its options map is read as
  # make_options would read it, else its client's table, else its client's own.
  defp untabled(ctx, entry) do
    client = prop(ctx, "client")
    options = prop(ctx, "options")
    table = prop(prop(client, "_rootctx"), "optable")

    if options == nil and is_tuple(table) do
      elem(table, entry["slot"])
    else
      options = if options == nil, do: prop(client, "_options"), else: options

      cond do
        entry == derived("server") -> %{"base" => true, "variable" => texts(given(options, entry(entry["derive"])))}
        entry["derive"] != nil -> allow_set(given(options, entry(entry["derive"])))
        entry["active"] == false -> H.deep(entry["default"])
        true -> given(options, entry)
      end
    end
  end

  # The value at an option's path, else the default make_options fills there.
  defp given(options, entry) do
    case entry && entry["path"] do
      nil ->
        nil

      at ->
        val = walk(options, at)
        if val == nil and entry["active"] == true, do: H.deep(entry["default"]), else: val
    end
  end

  def config_option(_ctx, nil), do: nil

  def config_option(ctx, entry), do: walk(prop(prop(ctx, "config"), "options"), entry["path"])

  # The option a caller sets at a path, as the config's `needs` names it.
  def option_at(ctx, path), do: option(ctx, Map.get(@at, path))

  # A feature's option by the key its source reads. The feature need not be in
  # this SDK: one supplied by `extend` has only its place in the feature map.
  def feature_option(ctx, name, key) do
    case get_in(@feature, [name, key]) do
      nil -> prop(prop(option(ctx, entry("feature")), name), key)
      entry -> option(ctx, entry)
    end
  end

  def feature_path(name, key) do
    case get_in(@feature, [name, key]) do
      nil -> path("feature") <> "." <> name <> "." <> key
      entry -> entry["path"]
    end
  end

  # One predicate for the constructor's credential check and the mark a call carries.
  def secrets_active?(ctx) do
    feature_option(ctx, "secrets", "active") == true or
      feature_option(ctx, "station", "active") == true
  end

  # A feature's options by the keys its source reads, a dotted key as a map
  # member, wherever the records place them.
  def feature_options(ctx, name) do
    given = prop(option(ctx, entry("feature")), name)
    out = S.jm([])
    if S.ismap(given), do: Enum.each(H.entries(given), fn {k, v} -> S.setprop(out, k, v) end)
    own = Map.get(@feature, name, %{})
    prefix = path("feature") <> "." <> name <> "."

    # Every path a key replaces goes before any key is placed: a key may be another's path.
    out =
      Enum.reduce(own, out, fn {key, entry}, acc ->
        at = entry["path"]

        if String.starts_with?(at, prefix) and at != prefix <> key,
          do: without(acc, at |> String.replace_prefix(prefix, "") |> String.split(".")),
          else: acc
      end)

    Enum.reduce(own, out, fn {key, entry}, acc ->
      case option(ctx, entry) do
        nil -> acc
        val -> within(acc, String.split(key, "."), val)
      end
    end)
  end

  # A copy of a map without the value at a path, and without a map that held only it.
  defp without(map, [key | rest]) do
    if S.ismap(map) and key in S.keysof(map) do
      out = H.without(map, key)
      inner = if rest == [], do: nil, else: without(S.getprop(map, key), rest)
      if inner != nil and not (S.ismap(inner) and S.size(inner) == 0), do: S.setprop(out, key, inner)
      out
    else
      map
    end
  end

  # A copy of a map with a value at a path, making the maps on the way.
  defp within(map, [key | rest], val) do
    out = S.jm([])
    if S.ismap(map), do: Enum.each(H.entries(map), fn {k, v} -> S.setprop(out, k, v) end)
    S.setprop(out, key, if(rest == [], do: val, else: within(S.getprop(out, key), rest, val)))
    out
  end

  # Each option read once at its path, or its default where it is off, then the derived values.
  def make_option_table(opts, derived) do
    values =
      Enum.map(@entries, fn entry ->
        if entry["active"] == true, do: walk(opts, entry["path"]), else: H.deep(entry["default"])
      end)

    List.to_tuple(
      values ++
        Enum.map(["featureorder", "testmode", "set", "allowmethod", "allowop", "server"], &Map.get(derived, &1))
    )
  end

  # The refusal for the deepest path a caller set in a former form, at a former
  # path, at all where it is retired, or where no scheme reads it, the first in
  # slot order of paths as deep: its code, the path, and the words that follow.
  def refused_option(opts) do
    Enum.reduce(@entries, nil, fn entry, refused ->
      earlier = entry["earlier"]

      refused =
        if is_map(earlier) and deeper?(refused, earlier["at"]) and former?(opts, earlier),
          do: {earlier["code"], earlier["at"], earlier["text"]},
          else: refused

      refused =
        Enum.reduce(if(entry["active"] == true, do: entry["was"], else: []), refused, fn at, refused ->
          if deeper?(refused, at) and present?(opts, at),
            do: {"option_moved", at, "has moved: set " <> moved_to(at) <> " instead"},
            else: refused
        end)

      refused =
        if entry["retired"] != nil and deeper?(refused, entry["path"]) and present?(opts, entry["path"]) do
          retired = to_string(entry["retired"])
          {"option_retired", entry["path"], "is retired" <> if(retired == "", do: "", else: ": " <> retired)}
        else
          refused
        end

      # A former path an active option lists has moved instead.
      case entry["unused"] do
        nil ->
          refused

        reason ->
          Enum.reduce([entry["path"] | entry["was"]], refused, fn at, refused ->
            if deeper?(refused, at) and present?(opts, at) and moved_to(at) == "",
              do: {"option_unused", at, "is not used: " <> to_string(reason)},
              else: refused
          end)
      end
    end)
  end

  defp deeper?(nil, _at), do: true
  defp deeper?({_code, named, _text}, at), do: depth(named) < depth(at)

  defp depth(path), do: length(String.split(path, "."))

  # A value of the kind an option's former form took. A map where the options
  # now sit beneath the same path is the former form only with a key of its own.
  defp former?(opts, %{"at" => at, "from" => from}) do
    val = walk(opts, at)

    present?(opts, at) and kind_of(val) == from and
      (from != "map" or own_key?(at, val))
  end

  defp own_key?(at, val) do
    keys =
      for entry <- @entries, entry["active"] == true, String.starts_with?(entry["path"], at <> "."),
          do: entry["path"] |> String.replace_prefix(at <> ".", "") |> String.split(".") |> hd()

    keys == [] or Enum.any?(S.keysof(val), &(&1 not in keys))
  end

  # Where an option set at a former path is set now: each option that names it.
  defp moved_to(at) do
    @entries
    |> Enum.filter(&(&1["active"] == true and at in &1["was"]))
    |> Enum.map(& &1["path"])
    |> Enum.sort()
    |> Enum.join(" or ")
  end

  # A value's kind as the table's former forms name it.
  def kind_of(val) do
    cond do
      val == nil -> "null"
      S.islist(val) -> "list"
      S.ismap(val) -> "map"
      is_binary(val) -> "string"
      is_boolean(val) -> "boolean"
      is_number(val) -> "number"
      true -> "other"
    end
  end

  # The client's set of schemes, none where auth is off; `declared_set` either way.
  def auth_set(ctx) do
    if option(ctx, entry("auth.active")) == false, do: nil, else: declared_set(ctx)
  end

  def declared_set(ctx) do
    case option(ctx, derived("set")) do
      nil ->
        sets = prop(prop(ctx, "config"), "sets")
        if S.islist(sets) and S.size(sets) > 0, do: S.getelem(sets, 0)

      chosen ->
        chosen
    end
  end

  # A credential's value: what the secrets feature resolved, else the option's.
  # The feature is called by name: a trimmed SDK has no such module.
  def held_option(_ctx, nil), do: nil

  def held_option(ctx, id) do
    held =
      if Code.ensure_loaded?(@secrets) and function_exported?(@secrets, :credential, 2),
        do: apply(@secrets, :credential, [prop(ctx, "client"), id])

    if is_binary(held) and held != "", do: held, else: option(ctx, entry(id))
  end

  # Kept for a project's own code: the first scheme of the client's set.
  def scheme(ctx) do
    if option(ctx, entry("auth.active")) == false, do: nil, else: declared_scheme(ctx)
  end

  def declared_scheme(ctx) do
    first = schemes(declared_set(ctx)) |> List.first()
    config = prop(prop(ctx, "config"), "schemes")
    Enum.find(H.elements(config), &(prop(&1, "name") == prop(first, "name") and first != nil)) || first
  end

  # The schemes of a set, in order.
  def schemes(set), do: H.elements(prop(set, "scheme"))

  # The id of the option a slot of a scheme reads; the credential's slot by default.
  def slot_id(scheme, slot \\ nil) do
    name = slot || Map.get(@credential_slot, prop(scheme, "kind"))
    id = if is_binary(name), do: prop(prop(scheme, "slot"), name)
    if is_binary(id) and id != "", do: id
  end

  def slot_option(ctx, scheme, slot \\ nil) do
    case slot_id(scheme, slot) do
      nil -> nil
      id -> option(ctx, entry(id))
    end
  end

  # The names an allow option lists, upper-cased.
  def allow_set(list) do
    if S.islist(list) do
      list
      |> H.elements()
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.upcase(String.trim(&1)))
      |> Enum.reject(&(&1 == ""))
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  def allows?(%MapSet{} = set, item) when is_binary(item), do: MapSet.member?(set, String.upcase(item))
  def allows?(_set, _item), do: false

  # The names of a map that hold a text, outside the heap.
  def texts(map), do: for({name, value} <- H.entries(map), is_binary(value), into: %{}, do: {name, value})

  # A list option as a message prints it: its items joined by commas.
  def listed(list) do
    if S.islist(list),
      do: Enum.map_join(H.elements(list), ",", &if(is_binary(&1), do: &1, else: S.stringify(&1))),
      else: ""
  end

  def walk(node, path), do: Enum.reduce(String.split(path, "."), node, &prop(&2, &1))

  # Set at a path, even to nil.
  def present?(node, path) do
    {found, _} =
      Enum.reduce_while(String.split(path, "."), {true, node}, fn key, {_, at} ->
        if S.ismap(at) and key in S.keysof(at),
          do: {:cont, {true, S.getprop(at, key)}},
          else: {:halt, {false, nil}}
      end)

    found
  end

  defp prop(node, key), do: if(S.ismap(node), do: S.getprop(node, key), else: nil)
end
