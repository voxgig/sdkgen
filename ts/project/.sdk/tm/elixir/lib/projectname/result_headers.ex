# ProjectName SDK utility: result_headers

defmodule ProjectName.ResultHeaders do
  alias Voxgig.Struct, as: S
  alias ProjectName.Utility

  @spec result_headers_impl(Utility.vmap()) :: Utility.vmap() | nil
  def result_headers_impl(ctx) do
    response = S.getprop(ctx, "response")
    result = S.getprop(ctx, "result")

    if result != nil do
      h = if response != nil, do: S.getprop(response, "headers")

      cond do
        response != nil and h != nil and S.ismap(h) -> S.setprop(result, "headers", h)
        true -> S.setprop(result, "headers", S.jm([]))
      end
    end

    result
  end
end
