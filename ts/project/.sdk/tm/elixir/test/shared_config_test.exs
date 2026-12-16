# ProjectName SDK: the shared config after test-mode operations.
#
# Every client reads one config, so an operation that writes into it changes
# what each client after it reads. This file calls each operation at each
# endpoint, with every path and query parameter given, then compares.

defmodule ProjectName.SharedConfigTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S

  @ops ["load", "list", "create", "update", "patch", "remove"]

  defp elems(v), do: Enum.map(S.keysof(v), fn k -> S.getprop(v, k) end)

  defp endpoint_args(point) do
    S.jm(
      for kind <- ["params", "query"],
          arg <- elems(S.getpath(point, "args." <> kind)),
          name = S.getprop(arg, "name"),
          is_binary(name),
          item <- [name, "p1"],
          do: item
    )
  end

  test "test-mode operations leave the shared config as built" do
    entities = S.getprop(ProjectName.Config.make_config(), "entity")
    names = if S.ismap(entities), do: S.keysof(entities), else: []
    Code.ensure_loaded(ProjectName)

    if names == [] do
      IO.puts("shared config: skipped, this SDK has no entity")
    else
      sdk = ProjectName.test()

      calls =
        for name <- names,
            fun = String.to_atom(name),
            function_exported?(ProjectName, fun, 2),
            ops = S.getprop(S.getprop(entities, name), "op"),
            opname <- S.keysof(ops),
            opname in @ops,
            point <- elems(S.getprop(S.getprop(ops, opname), "points")) do
          ent = apply(ProjectName, fun, [sdk, nil])

          try do
            apply(S.getprop(ent, "_module"), String.to_atom(opname), [ent, endpoint_args(point)])
          rescue
            _ -> nil
          catch
            _, _ -> nil
          end

          1
        end

      assert 0 < Enum.sum(calls), "no operation was called"

      assert S.jsonify(ProjectName.Config.shared_config()) == S.jsonify(ProjectName.Config.make_config()),
             "a test-mode operation changed the config every client shares"
    end
  end
end
