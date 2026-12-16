# ProjectName SDK utility: option

defmodule ProjectName.Option do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H

  @option ProjectName.Schema.option()

  # Each option in slot order, then what make_options derives, in the slots after.
  @entries @option |> Map.values() |> Enum.sort_by(& &1["slot"])
  @size length(@entries)

  @derived %{
    "featureorder" => %{"slot" => @size},
    "testmode" => %{"slot" => @size + 1},
    "scheme" => %{"slot" => @size + 2},
    "allowmethod" => %{"slot" => @size + 3, "derive" => "allow.method"},
    "allowop" => %{"slot" => @size + 4, "derive" => "allow.op"}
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
  # make_options would read it, else its client's table, else its client's options.
  defp untabled(ctx, entry) do
    client = prop(ctx, "client")
    options = prop(ctx, "options")
    table = prop(prop(client, "_rootctx"), "optable")

    if options == nil and is_tuple(table) do
      elem(table, entry["slot"])
    else
      options = if options == nil, do: client_options(client), else: options

      cond do
        entry["derive"] != nil -> allow_set(walk(options, path(entry["derive"])))
        entry["active"] == false -> H.deep(entry["default"])
        entry["path"] != nil -> walk(options, entry["path"])
        true -> nil
      end
    end
  end

  # A client built by hand holds its options in the field a caller reads.
  defp client_options(client) do
    own = prop(client, "_options")
    if S.ismap(own), do: own, else: prop(client, "options")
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
  def secrets_active?(ctx), do: feature_option(ctx, "secrets", "active") == true

  # A feature's options in the shape its own model declares, wherever a project sets them.
  def feature_options(ctx, name) do
    given = prop(option(ctx, entry("feature")), name)
    out = S.jm([])
    if S.ismap(given), do: Enum.each(H.entries(given), fn {k, v} -> S.setprop(out, k, v) end)
    own = Map.get(@feature, name, %{})
    prefix = path("feature") <> "." <> name <> "."

    # Every moved key goes before any is restored, since options may swap paths.
    Enum.each(own, fn {key, entry} ->
      at = entry["path"]

      if String.starts_with?(at, prefix) and at != prefix <> key do
        S.delprop(out, at |> String.replace_prefix(prefix, "") |> String.split(".") |> hd())
      end
    end)

    Enum.each(own, fn {key, entry} ->
      val = option(ctx, entry)
      if val != nil, do: S.setprop(out, key, val)
    end)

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
        Enum.map(["featureorder", "testmode", "scheme", "allowmethod", "allowop"], &Map.get(derived, &1))
    )
  end

  # Where a caller set a moved or retired option: the first, by id.
  def refused_option(opts) do
    Enum.find_value(@entries, fn entry ->
      case Enum.find(entry["was"], &present?(opts, &1)) do
        nil ->
          if entry["retired"] != nil and present?(opts, entry["path"]),
            do: {entry, entry["path"], false}

        at ->
          {entry, at, true}
      end
    end)
  end

  # The names a comma-separated allow option lists, upper-cased.
  def allow_set(list) when is_binary(list) do
    list
    |> String.split(",")
    |> Enum.map(&String.upcase(String.trim(&1)))
    |> Enum.reject(&(&1 == ""))
    |> MapSet.new()
  end

  def allow_set(_list), do: MapSet.new()

  def allows?(%MapSet{} = set, item) when is_binary(item), do: MapSet.member?(set, String.upcase(item))
  def allows?(_set, _item), do: false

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
