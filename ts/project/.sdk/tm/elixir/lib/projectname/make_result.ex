# ProjectName SDK utility: make_result

defmodule ProjectName.MakeResult do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Utility}

  @spec make_result_impl(Utility.vmap()) :: Utility.pair(Utility.vmap())
  def make_result_impl(ctx) do
    out = S.getprop(ctx, "out")
    pre = S.getprop(out, "result")

    if pre != nil do
      if H.is_error(pre), do: {nil, pre}, else: {pre, nil}
    else
      op = S.getprop(ctx, "op")
      entity = S.getprop(ctx, "entity")
      spec = S.getprop(ctx, "spec")
      result = S.getprop(ctx, "result")

      cond do
        spec == nil ->
          {nil, Context.make_error(ctx, "result_no_spec", "Expected context spec property to be defined.")}

        result == nil ->
          {nil, Context.make_error(ctx, "result_no_result", "Expected context result property to be defined.")}

        true ->
          S.setprop(spec, "step", "result")
          Utility.transform_response(ctx)

          if S.getprop(op, "name") == "list" do
            resdata = S.getprop(result, "resdata")
            S.setprop(result, "resdata", S.jt([]))

            if resdata != nil and S.islist(resdata) and entity != nil do
              mod = S.getprop(entity, "_module")
              n = S.size(resdata)

              entities =
                if n == 0 do
                  []
                else
                  Enum.map(0..(n - 1), fn i ->
                    entry = S.getelem(resdata, i)
                    ent = apply(mod, :make, [entity])
                    apply(mod, :data_set, [ent, entry])
                    ent
                  end)
                end

              S.setprop(result, "resdata", S.jt(entities))
            end
          end

          ctrl = S.getprop(ctx, "ctrl")
          explain = S.getprop(ctrl, "explain")
          if explain != nil, do: S.setprop(explain, "result", result)

          {result, nil}
      end
    end
  end
end
