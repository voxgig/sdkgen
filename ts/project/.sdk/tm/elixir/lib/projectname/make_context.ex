# ProjectName SDK utility: make_context

defmodule ProjectName.MakeContext do
  alias ProjectName.{Context, Utility}

  @spec make_context_impl(Utility.vmap() | nil, Utility.vmap() | nil) :: Utility.vmap()
  def make_context_impl(ctxmap, basectx), do: Context.new(ctxmap, basectx)
end
