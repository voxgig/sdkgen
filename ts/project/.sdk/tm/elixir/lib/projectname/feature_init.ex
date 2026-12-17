# ProjectName SDK utility: feature_init

defmodule ProjectName.FeatureInit do
  alias Voxgig.Struct, as: S
  alias ProjectName.Utility

  @spec feature_init_impl(Utility.vmap(), term()) :: term()
  def feature_init_impl(ctx, f) do
    fopts = ProjectName.Option.feature_options(ctx, S.getprop(f, "name"))

    if S.getprop(fopts, "active") == true do
      init_fn = S.getprop(f, "init")
      if S.isfunc(init_fn), do: init_fn.(ctx, fopts)
    end

    nil
  end
end
