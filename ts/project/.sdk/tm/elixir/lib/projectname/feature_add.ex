# ProjectName SDK utility: feature_add

defmodule ProjectName.FeatureAdd do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.Utility

  @spec feature_add_impl(Utility.vmap(), term()) :: term()
  def feature_add_impl(ctx, f) do
    client = S.getprop(ctx, "client")
    features = S.getprop(client, "features") || []

    fopts = S.getprop(f, "_options")
    fopts = if S.ismap(fopts), do: fopts, else: S.jm([])
    before = S.getprop(fopts, "__before__")
    after_ = S.getprop(fopts, "__after__")
    replace = S.getprop(fopts, "__replace__")

    final =
      if H.truthy(before) or H.truthy(after_) or H.truthy(replace) do
        idx =
          Enum.find_index(features, fn ef ->
            name = S.getprop(ef, "name")
            before == name or after_ == name or replace == name
          end)

        case idx do
          nil ->
            features ++ [f]

          i ->
            name = S.getprop(Enum.at(features, i), "name")

            cond do
              before == name -> List.insert_at(features, i, f)
              after_ == name -> List.insert_at(features, i + 1, f)
              true -> List.replace_at(features, i, f)
            end
        end
      else
        features ++ [f]
      end

    S.setprop(client, "features", final)
    nil
  end
end
