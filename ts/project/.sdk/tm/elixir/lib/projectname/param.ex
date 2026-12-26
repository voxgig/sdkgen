# ProjectName SDK utility: param

defmodule ProjectName.Param do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.Utility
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
  def param_value(ctx, point, key) do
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
      pd = Enum.find_value(0..(S.size(pl) - 1), fn i ->
        pd = S.getelem(pl, i)
        if S.getprop(pd, "name") == key, do: pd
      end)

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

    if val == nil and is_binary(orig) and orig != "",
      do: S.getprop(params, orig),
      else: val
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
        elems = fn l -> if S.islist(l), do: Enum.map(0..(S.size(l) - 1)//1, &S.getelem(l, &1)), else: [] end

        pairs =
          for entity <- values.(S.getprop(config, "entity")),
              op <- values.(S.getprop(entity, "op")),
              point <- elems.(S.getprop(op, "points")),
              pd <- elems.(S.getpath(point, "args.params")),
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

  # A direct call's path parameters: the call's own, and the client's params
  # option for each other placeholder its path names.
  @spec direct_params(Utility.vmap(), binary(), Utility.vmap() | nil) :: Utility.vmap()
  def direct_params(ctx, path, params) do
    out = S.jm([])
    Enum.each(H.entries(params), fn {key, val} -> S.setprop(out, key, val) end)

    Enum.each(Regex.scan(~r/\{([^{}\/]+)\}/, if(is_binary(path), do: path, else: "")), fn [_, name] ->
      if S.getprop(out, name) == nil do
        val = direct_default(ctx, name)
        if val != nil, do: S.setprop(out, name, val)
      end
    end)

    out
  end

  # The arguments a point declares in one location, query or header, each as
  # {name, wire, val}: the name it travels under and the value this call
  # passes in its match or else its data. Unlike a path parameter, the
  # entity's stored match and data never supply one.
  @spec call_args(Utility.vmap(), binary()) :: [{binary(), binary(), term()}]
  def call_args(ctx, kind) do
    point = S.getprop(ctx, "point")
    defs = if point != nil, do: S.getpath(point, "args." <> kind), else: nil

    if S.islist(defs) and S.size(defs) > 0 do
      Enum.flat_map(0..(S.size(defs) - 1), fn i ->
        ad = S.getelem(defs, i)
        name = S.getprop(ad, "name")

        if is_binary(name) and name != "" do
          orig = S.getprop(ad, "orig")
          wire = if is_binary(orig) and orig != "", do: orig, else: name
          val = S.getprop(S.getprop(ctx, "reqmatch"), name)
          val = if val == nil, do: S.getprop(S.getprop(ctx, "reqdata"), name), else: val
          [{name, wire, val}]
        else
          []
        end
      end)
    else
      []
    end
  end
end
