# ProjectName SDK utility: done

defmodule ProjectName.Done do
  alias Voxgig.Struct, as: S
  alias ProjectName.{Clean, Utility}

  @spec done_impl(Utility.vmap()) :: term()
  def done_impl(ctx) do
    Clean.clean_explain(ctx)
    result = S.getprop(ctx, "result")

    if result != nil and S.getprop(result, "ok") == true do
      S.getprop(result, "resdata")
    else
      Utility.make_error(ctx, nil)
    end
  end
end
