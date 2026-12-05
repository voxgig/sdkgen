# ProjectName SDK utility: prepare_path

defmodule ProjectName.PreparePath do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.Utility

  @spec prepare_path_impl(Utility.vmap()) :: binary()
  def prepare_path_impl(ctx) do
    point = S.getprop(ctx, "point")

    parts =
      if point != nil do
        p = S.getprop(point, "parts")
        if S.islist(p), do: p, else: S.jt([])
      else
        S.jt([])
      end

    S.join(parts, "/", true)
  end

  # The names in one of a point's lists of names, as its params and fields are.
  def point_names(nil, _key), do: []

  def point_names(point, key) do
    names = S.getprop(point, key)

    if S.islist(names),
      do: H.entries(names) |> Enum.map(&elem(&1, 1)) |> Enum.filter(&is_binary/1),
      else: []
  end

  # The names in one of a point's lists of argument definitions.
  def arg_names(nil, _path), do: []

  def arg_names(point, path) do
    defs = S.getpath(point, path)

    if S.islist(defs) and S.size(defs) > 0 do
      Enum.map(0..(S.size(defs) - 1), fn i -> S.getprop(S.getelem(defs, i), "name") end)
    else
      []
    end
  end
end
