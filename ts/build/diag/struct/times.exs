# elixir times.exs <voxgig_struct.ex>: milliseconds for lists and maps of three sizes.
Code.require_file(hd(System.argv()))
alias Voxgig.Struct, as: S
ms = fn fun -> {t, _} = :timer.tc(fun); div(t, 1000) end
for n <- [1_000, 4_000, 16_000] do
  numbers = Enum.to_list(1..n)
  list = S.jt(numbers)
  map = S.jm(Enum.flat_map(numbers, fn i -> ["k" <> Integer.to_string(i), i] end))
  records = S.jt(Enum.map(numbers, fn i -> S.jm(["id", i, "name", "n" <> Integer.to_string(i)]) end))
  row = [
    items: ms.(fn -> S.items(list) end),
    items_map: ms.(fn -> S.items(map) end),
    filter: ms.(fn -> S.filter(list, fn {_, x} -> x > 1 end) end),
    flatten: ms.(fn -> S.flatten(S.jt([list, list])) end),
    walk_same: ms.(fn -> S.walk(records, before: fn _, v, _, _ -> v end) end),
    walk_changed: ms.(fn -> S.walk(records, after: fn k, v, _, _ -> if k == "id", do: v + 1, else: v end) end),
    walk_each_new: ms.(fn -> S.walk(S.jt(numbers), after: fn _, v, _, _ -> if is_number(v), do: v + 1, else: v end) end),
    clone: ms.(fn -> S.clone(records) end),
    getelem_loop: ms.(fn -> Enum.each(0..(n - 1), fn i -> S.getelem(list, i) end) end)
  ]
  IO.puts("#{n} " <> inspect(row))
end

small = S.jm(["a", 1, "b", 2])
IO.puts("200000 setprop on a small map: #{ms.(fn -> Enum.each(1..200_000, fn i -> S.setprop(small, "a", i) end) end)}")
IO.puts("200000 setprop in a scope: #{ms.(fn -> S.scope(fn -> Enum.each(1..200_000, fn i -> S.setprop(small, "a", i) end) end) end)}")
IO.puts("200000 small maps: #{ms.(fn -> S.scope(fn -> Enum.each(1..200_000, fn i -> S.jm(["a", i]) end) end) end)}")
