# ProjectName SDK utility: prepare_method

defmodule ProjectName.PrepareMethod do
  alias Voxgig.Struct, as: S
  alias ProjectName.Utility

  @method_map %{
    "create" => "POST",
    "update" => "PUT",
    "load" => "GET",
    "list" => "GET",
    "remove" => "DELETE",
    "patch" => "PATCH"
  }

  @spec prepare_method_impl(Utility.vmap()) :: binary() | nil
  def prepare_method_impl(ctx) do
    opname = S.getprop(S.getprop(ctx, "op"), "name")

    # The API definition is authoritative: a POST-only or PATCH-based API
    # exposes `update` as POST or PATCH, not the PUT the op name implies.
    # Only fall back to the op-name convention when the point has no method.
    case S.getprop(S.getprop(ctx, "point"), "method") do
      m when is_binary(m) and m != "" -> String.upcase(m)
      # No GET catch-all: an unrecognised op must fall through to the
      # allow.method gate, not be silently issued as a GET.
      _ -> Map.get(@method_map, opname)
    end
  end
end
