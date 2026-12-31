# ProjectName SDK utility: param

defmodule ProjectName.Param do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Plain, Utility}
  alias ProjectName.Option, as: O

  @spec param_impl(Utility.vmap(), Utility.param_def()) :: term()
  def param_impl(ctx, paramdef) do
    point = S.getprop(ctx, "point")
    spec = S.getprop(ctx, "spec")

    key = S.getprop(paramdef, "name")

    akey = param_alias(point, key)

    if spec != nil and akey != "" and S.getprop(S.getprop(ctx, "reqmatch"), key) == nil and
         S.getprop(S.getprop(ctx, "match"), key) == nil do
      S.setprop(S.getprop(spec, "alias"), akey, key)
    end

    param_value(ctx, point, key)
  end

  # The name a point gives a parameter in the call, if it renames it.
  @spec param_alias(Utility.vmap() | nil, binary()) :: binary()
  def param_alias(point, key) do
    alias = if point != nil, do: H.to_map(S.getprop(point, "alias")), else: nil
    ak = if alias != nil, do: S.getprop(alias, key), else: nil
    if is_binary(ak), do: ak, else: ""
  end

  # The value the call or its entity gives a point's parameter, under its name
  # or the point's alias for it, else the client's default for a declared one.
  @spec param_value(Utility.vmap(), Utility.vmap() | nil, binary()) :: term()
  def param_value(ctx, point, key), do: Plain.plain(given_value(ctx, point, key))

  defp given_value(ctx, point, key) do
    akey = param_alias(point, key)
    reqmatch = S.getprop(ctx, "reqmatch")
    reqdata = S.getprop(ctx, "reqdata")
    data = S.getprop(ctx, "data")

    val = S.getprop(reqmatch, key)
    val = if val == nil, do: S.getprop(S.getprop(ctx, "match"), key), else: val
    val = if val == nil and akey != "", do: S.getprop(reqmatch, akey), else: val
    val = if val == nil, do: S.getprop(reqdata, key), else: val
    val = if val == nil, do: S.getprop(data, key), else: val

    val =
      if val == nil and akey != "" do
        v2 = S.getprop(reqdata, akey)
        if v2 == nil, do: S.getprop(data, akey), else: v2
      else
        val
      end

    pl = if val == nil and point != nil, do: S.getpath(point, "args.params"), else: nil

    if S.islist(pl) and S.size(pl) > 0 do
      pd = Enum.find(H.elements(pl), &(S.getprop(&1, "name") == key))

      if pd != nil, do: param_default(ctx, key, S.getprop(pd, "orig")), else: nil
    else
      val
    end
  end

  # The client's params option for a parameter, under the model's name for it,
  # else the API's.
  @spec param_default(Utility.vmap(), binary(), binary() | nil) :: term()
  def param_default(ctx, name, orig \\ nil) do
    params = O.option(ctx, O.entry("params"))
    val = S.getprop(params, name)

    Plain.plain(if val == nil and is_binary(orig) and orig != "", do: S.getprop(params, orig), else: val)
  end

  # Whether a binary handle makes this call.
  @spec through_handle?(Utility.vmap()) :: boolean()
  def through_handle?(ctx), do: S.getprop(S.getprop(ctx, "ctrl"), "transfer") != nil

  # The arguments a point declares in one location.
  @spec declared_args(Utility.vmap() | nil, binary()) :: [term()]
  def declared_args(point, kind) do
    defs = if point != nil, do: S.getpath(point, "args." <> kind), else: nil
    if S.islist(defs), do: Enum.map(H.entries(defs), &elem(&1, 1)), else: []
  end

  # The query parameter of a name: the one sent under it, else the one the model
  # calls so.
  @spec query_arg(Utility.vmap() | nil, binary()) :: term()
  def query_arg(point, name) do
    args = declared_args(point, "query")
    Enum.find(args, &(S.getprop(&1, "orig") == name)) || Enum.find(args, &(S.getprop(&1, "name") == name))
  end

  # The name a call gives an argument: the model's, unless only the other is given.
  @spec given_name(Utility.vmap(), binary(), binary()) :: binary()
  def given_name(ctx, name, other) do
    gives? = fn key ->
      Enum.any?(["reqmatch", "reqdata", "match", "data"], &(S.getprop(S.getprop(ctx, &1), key) != nil))
    end

    if other != "" and not gives?.(name) and gives?.(other), do: other, else: name
  end

  # What the entity's match holds for an argument of a call through a handle,
  # by its name or the name it is sent by, unless that is another argument's
  # name.
  defp held_arg(ctx, point, arg) do
    if through_handle?(ctx) do
      match = S.getprop(ctx, "match")
      orig = S.getprop(arg, "orig")
      val = S.getprop(match, S.getprop(arg, "name"))
      declared = Enum.flat_map(["params", "query", "header", "cookie"], &declared_args(point, &1))

      own = val != nil or Enum.any?(declared, &(S.getprop(&1, "name") == orig))
      Plain.plain(if own, do: val, else: S.getprop(match, orig))
    end
  end

  # That or, for a query argument, what the client's params option gives.
  @spec handle_arg(Utility.vmap(), Utility.vmap() | nil, binary(), term()) :: term()
  def handle_arg(ctx, point, kind, arg) do
    held = held_arg(ctx, point, arg)

    if held == nil and kind == "query" and through_handle?(ctx),
      do: param_default(ctx, S.getprop(arg, "name"), S.getprop(arg, "orig")),
      else: held
  end

  # A model-names table beside the config it came from.
  @model_names_key {__MODULE__, :model_names}

  # The model's names for each name the API gives a path parameter, sorted,
  # from every point the config declares. Derived once per config.
  defp model_names(config) do
    case :persistent_term.get(@model_names_key, nil) do
      {known, names} when known === config and config != nil ->
        names

      _ ->
        values = fn node -> if S.ismap(node), do: Enum.map(H.entries(node), &elem(&1, 1)), else: [] end

        pairs =
          for entity <- values.(S.getprop(config, "entity")),
              op <- values.(S.getprop(entity, "op")),
              point <- H.elements(S.getprop(op, "points")),
              pd <- H.elements(S.getpath(point, "args.params")),
              do: {S.getprop(pd, "name"), S.getprop(pd, "orig")}

        names =
          pairs
          |> Enum.filter(fn {name, orig} ->
            is_binary(name) and name != "" and is_binary(orig) and orig != ""
          end)
          |> Enum.group_by(fn {_, orig} -> orig end, fn {name, _} -> name end)
          |> Map.new(fn {orig, named} -> {orig, named |> Enum.uniq() |> Enum.sort()} end)

        if config != nil, do: :persistent_term.put(@model_names_key, {config, names})
        names
    end
  end

  # The client's params option for a placeholder of a direct call's path, which
  # has no point to name its parameter: under the first model name the API's
  # name stands for, in sorted order, that the option holds, else the API's.
  defp direct_default(ctx, name) do
    found =
      Enum.find_value(Map.get(model_names(S.getprop(ctx, "config")), name, []), fn model ->
        val = param_default(ctx, model)
        if val != nil, do: {val}
      end)

    case found do
      {val} -> val
      nil -> param_default(ctx, name)
    end
  end

  # The names of the {name} placeholders in a text, in order.
  @spec path_names(term()) :: [binary()]
  def path_names(text) when is_binary(text) do
    for [_, name] <- Regex.scan(~r/\{([^{}\/]+)\}/, text), do: name
  end

  def path_names(_text), do: []

  # A direct call's path parameters: the call's own, and the client's params
  # option for each other placeholder its path names.
  @spec direct_params(Utility.vmap(), binary(), Utility.vmap() | nil) :: Utility.vmap()
  def direct_params(ctx, path, params) do
    out = S.jm([])
    Enum.each(H.entries(params), fn {key, val} -> S.setprop(out, key, val) end)

    Enum.each(path_names(path), fn name ->
      if S.getprop(out, name) == nil do
        val = direct_default(ctx, name)
        if val != nil, do: S.setprop(out, name, val)
      end
    end)

    out
  end

  # The arguments a point declares in one location, query or header, each as
  # {name, wire, val, held}: the name it travels under, the value this call
  # passes in its match or else its data, and whether the entity's stored
  # match gave it. That match gives one only to a call through a binary
  # handle, which takes none of its own; no stored data gives one.
  @spec call_args(Utility.vmap(), binary()) :: [{binary(), binary(), term(), boolean()}]
  def call_args(ctx, kind) do
    point = S.getprop(ctx, "point")

    Enum.flat_map(declared_args(point, kind), fn ad ->
      name = S.getprop(ad, "name")

      if is_binary(name) and name != "" do
        orig = S.getprop(ad, "orig")
        wire = if is_binary(orig) and orig != "", do: orig, else: name
        own = S.getprop(S.getprop(ctx, "reqmatch"), name)
        own = if own == nil, do: S.getprop(S.getprop(ctx, "reqdata"), name), else: own
        val = if own == nil, do: held_arg(ctx, point, ad), else: own
        [{name, wire, val, own == nil and val != nil}]
      else
        []
      end
    end)
  end
end
