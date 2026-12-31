alias Voxgig.Struct, as: S

text = fn n ->
  "[" <> Enum.map_join(1..n, ",", fn i -> ~s({"id":"p#{i}","name":"name #{i}","note":"some words #{i}"}) end) <> "]"
end

run = fn n ->
  body = text.(n)
  fetch = fn _url, _fetchdef ->
    {:ok, v} = Demo.Fetcher.safe_json(body)
    {S.jm(["status", 200, "statusText", "OK", "headers", S.jm(["content-type", "application/json"]),
           "body", body, "json", fn -> v end]), nil}
  end
  sdk = Demo.new(S.jm(["apikey", "KEY-abcdef-01", "base", "http://cost.test/api", "system", S.jm(["fetch", fetch])]))
  {parse, _} = :timer.tc(fn -> Demo.Json.read(body) end)
  {direct, _} = :timer.tc(fn -> Demo.direct(sdk, S.jm(["path", "/planet"])) end)
  {list, out} = :timer.tc(fn -> Demo.Entity.Planet.list(Demo.planet(sdk), S.jm([])) end)
  IO.puts("LISTLEN n=#{n} parse=#{Float.round(parse / 1000, 1)}ms direct=#{Float.round(direct / 1000, 1)}ms " <>
    "list=#{Float.round(list / 1000, 1)}ms per-record=#{Float.round(list / n, 1)}us got=#{S.size(out)}")
end

run.(500)
for n <- [1000, 2000, 4000, 8000, 16000], do: run.(n)
