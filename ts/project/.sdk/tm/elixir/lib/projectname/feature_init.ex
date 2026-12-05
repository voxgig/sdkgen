# ProjectName SDK utility: feature_init

defmodule ProjectName.FeatureInit do
  alias Voxgig.Struct, as: S
  alias ProjectName.Utility

  @spec feature_init_impl(Utility.vmap(), term()) :: term()
  def feature_init_impl(ctx, f) do
    fname = S.getprop(f, "name")
    options = S.getprop(ctx, "options")

    fopts =
      if options != nil do
        feature_opts = S.getprop(options, "feature")

        if S.ismap(feature_opts) do
          fo = S.getprop(feature_opts, fname)
          if S.ismap(fo), do: fo, else: S.jm([])
        else
          S.jm([])
        end
      else
        S.jm([])
      end

    if S.getprop(fopts, "active") == true do
      init_fn = S.getprop(f, "init")
      if S.isfunc(init_fn), do: init_fn.(ctx, fopts)
    end

    nil
  end
end
