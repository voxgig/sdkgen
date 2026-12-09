# ProjectName SDK utility: prepare_params

defmodule ProjectName.PrepareParams do
  alias Voxgig.Struct, as: S
  alias ProjectName.Utility

  @spec prepare_params_impl(Utility.vmap()) :: Utility.vmap()
  def prepare_params_impl(ctx) do
    point = S.getprop(ctx, "point")

    params =
      if point != nil do
        args = S.getprop(point, "args")

        if S.ismap(args) do
          p = S.getprop(args, "params")
          if S.islist(p), do: p, else: S.jt([])
        else
          S.jt([])
        end
      else
        S.jt([])
      end

    out = S.jm([])
    n = S.size(params)

    if n > 0 do
      Enum.each(0..(n - 1), fn i ->
        pd = S.getelem(params, i)
        name = if S.ismap(pd), do: S.getprop(pd, "name")

        if is_binary(name) and name != "" do
          val = Utility.param(ctx, pd)
          if val != nil, do: S.setprop(out, name, val)
        end
      end)
    end

    out
  end
end
