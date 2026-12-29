# ProjectName SDK helpers
#
# Shared value helpers built on the vendored struct value type. Every SDK
# runtime object (context, spec, result, response, control, operation,
# utility, features, the client itself) is a reference-stable struct map
# node ({:vmap, id}, ETS-backed) so that a feature hook mutating the node
# is observed by every later pipeline stage that holds the same reference
# — the immutable-Elixir way to honour the shared-mutable hook contract.

defmodule ProjectName.Helpers do
  alias Voxgig.Struct, as: S

  # Return v when it is a struct map node, else nil (mirrors py to_map).
  def to_map(v), do: if(S.ismap(v), do: v, else: nil)

  def to_int(v) when is_integer(v), do: v
  def to_int(v) when is_float(v), do: trunc(v)
  def to_int(_), do: -1

  # Read a key from a struct map node, nil when the map/key is absent.
  def get_ctx_prop(m, key), do: if(S.ismap(m), do: S.getprop(m, key), else: nil)

  # The {k, v} pairs of a node as a plain Elixir list, its keys sorted.
  @spec entries(term()) :: [{binary(), term()}]
  def entries(node) do
    if S.islist(node),
      do: Enum.with_index(elements(node), &{Integer.to_string(&2), &1}),
      else: Enum.map(S.keysof(node), &{&1, S.getprop(node, &1)})
  end

  # The elements of a list node as a plain Elixir list, none for any other
  # value. Each read copies the whole node, so a long one is taken apart first.
  @spec elements(term()) :: [term()]
  def elements(node) do
    size = if S.islist(node), do: S.size(node), else: 0

    if size <= 32 do
      for i <- 0..(size - 1)//1, do: S.getelem(node, i)
    else
      part = max(32, div(size, 8))
      Enum.flat_map(0..(size - 1)//part, &elements(S.slice(node, &1, &1 + part)))
    end
  end

  # Deep-convert a native Elixir term (maps/keyword lists/lists/scalars, incl.
  # function values) into struct nodes. Used by generated config and option specs.
  def deep(v) do
    cond do
      (is_map(v) and not is_struct(v)) or ProjectName.Plain.keyword?(v) ->
        S.jm(Enum.flat_map(v, fn {k, val} -> [to_string(k), deep(val)] end))

      is_list(v) ->
        S.jt(Enum.map(v, &deep/1))

      true ->
        v
    end
  end

  # Truthy in the JS/py sense: nil and false are falsey, everything else
  # (including 0 and "") is truthy — matches the donors' `or`/`if` idioms.
  def truthy(nil), do: false
  def truthy(false), do: false
  def truthy(_), do: true

  # First truthy value (JS `a || b`).
  def or_(a, b), do: if(truthy(a), do: a, else: b)

  def is_error(v), do: is_exception(v)

  def str_or(v, d) when is_binary(v), do: if(v == "", do: d, else: v)
  def str_or(_, d), do: d

  def strv(v), do: if(is_binary(v), do: v, else: "")

  def without(node, key) do
    if S.ismap(node) do
      out = S.jm([])
      Enum.each(entries(node), fn {k, v} -> if k != key, do: S.setprop(out, k, v) end)
      out
    else
      node
    end
  end

  defdelegate op_action(ctx), to: ProjectName.OpKey
  defdelegate op_keys(ctx), to: ProjectName.OpKey
  defdelegate op_file_key(ctx), to: ProjectName.OpKey
end
