alias Voxgig.Struct, as: S

text = fn n ->
  "[" <> Enum.map_join(1..n, ",", fn i -> ~s({"id":"p#{i}","name":"name #{i}","note":"some words #{i}"}) end) <> "]"
end

ms = fn f -> {t, _} = :timer.tc(f); Float.round(t / 1000, 1) end

for n <- [1000, 2000, 4000, 8000, 16000] do
  {:ok, v} = Demo.Fetcher.safe_json(text.(n))
  wide = S.jm(Enum.flat_map(1..n, fn i -> ["k#{i}", i] end))
  IO.puts("PARTS n=#{n} getelem-loop=#{ms.(fn -> Enum.each(0..(n - 1), &S.getelem(v, &1)) end)} " <>
    "items=#{ms.(fn -> S.items(v) end)} clone=#{ms.(fn -> S.clone(v) end)} walk=#{ms.(fn -> S.walk(v, before: fn _k, x, _p, _t -> x end) end)} size=#{ms.(fn -> S.size(v) end)} " <>
    "jsonify=#{ms.(fn -> S.jsonify(v) end)} transform=#{ms.(fn -> S.transform(S.jm(["body", v]), "`body`") end)} " <>
    "wide-items=#{ms.(fn -> S.items(wide) end)} wide-clone=#{ms.(fn -> S.clone(wide) end)}")
end
