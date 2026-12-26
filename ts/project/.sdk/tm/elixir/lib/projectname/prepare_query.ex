# ProjectName SDK utility: prepare_query

defmodule ProjectName.PrepareQuery do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Param, PreparePath, Utility}

  @spec prepare_query_impl(Utility.vmap()) :: Utility.vmap()
  def prepare_query_impl(ctx) do
    point = S.getprop(ctx, "point")
    reqmatch = H.or_(S.getprop(ctx, "reqmatch"), S.jm([]))

    params =
      if point != nil do
        p = S.getprop(point, "params")
        if S.islist(p), do: p, else: S.jt([])
      else
        S.jt([])
      end

    param_strs =
      if S.size(params) == 0 do
        []
      else
        Enum.map(0..(S.size(params) - 1), fn i -> S.getelem(params, i) end)
      end

    # A path parameter travels in the path. The generated config lists them
    # as args.params, which prepare_params reads; params is the older list.
    # A header or cookie parameter travels in the headers, which prepare_headers
    # fills, and a field the point's body declares travels in the body, which
    # prepare_body fills, unless a query parameter shares its name: then both
    # are sent.
    declared = PreparePath.arg_names(point, "args.query")

    elsewhere =
      PreparePath.arg_names(point, "args.header") ++ PreparePath.arg_names(point, "args.cookie") ++ PreparePath.point_names(point, "fields")

    param_strs =
      param_strs ++ PreparePath.arg_names(point, "args.params") ++ Enum.reject(elsewhere, &(&1 in declared))

    # A query parameter travels under the name the definition gives it, its
    # orig, which the model may have renamed for the caller.
    aquery = if point != nil, do: S.getpath(point, "args.query"), else: nil

    wire =
      if S.islist(aquery) and S.size(aquery) > 0 do
        Enum.reduce(0..(S.size(aquery) - 1), %{}, fn i, acc ->
          qd = S.getelem(aquery, i)
          name = S.getprop(qd, "name")
          orig = S.getprop(qd, "orig")

          if is_binary(name) and is_binary(orig) and orig != "",
            do: Map.put(acc, name, orig),
            else: acc
        end)
      else
        %{}
      end

    out = S.jm([])

    Enum.each(H.entries(reqmatch), fn {key, val} ->
      if val != nil and is_binary(key) and key != "$action" and
           not Enum.member?(param_strs, key) do
        S.setprop(out, Map.get(wire, key, key), val)
      end
    end)

    # A create or update passes its query arguments in its data, and the
    # client's params option gives one the call does not.
    Enum.each(Param.call_args(ctx, "query"), fn {name, orig, val, _held} ->
      if not Enum.member?(param_strs, name) do
        val =
          if val == nil and S.getprop(out, orig) == nil,
            do: Param.param_default(ctx, name, orig),
            else: val

        if val != nil, do: S.setprop(out, orig, val)
      end
    end)

    out
  end
end
