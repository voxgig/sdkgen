# ProjectName SDK utility: feature_hook

defmodule ProjectName.FeatureHook do
  alias Voxgig.Struct, as: S
  alias ProjectName.Utility

  @spec feature_hook_impl(Utility.vmap(), binary()) :: term()
  def feature_hook_impl(ctx, name) do
    client = S.getprop(ctx, "client")

    if client != nil do
      features = S.getprop(client, "features")

      if is_list(features) do
        Enum.each(features, fn f ->
          method = S.getprop(f, name)
          if S.isfunc(method), do: method.(ctx)
        end)
      end
    end

    nil
  end
end
