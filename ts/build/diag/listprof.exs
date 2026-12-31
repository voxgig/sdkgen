alias Voxgig.Struct, as: S
n = 4000
body = "[" <> Enum.map_join(1..n, ",", fn i -> ~s({"id":"p#{i}","name":"name #{i}","note":"some words #{i}"}) end) <> "]"
{:ok, v} = Demo.Fetcher.safe_json(body)
fetch = fn _url, _fetchdef ->
  {S.jm(["status", 200, "statusText", "OK", "headers", S.jm(["content-type", "application/json"]),
         "body", body, "json", fn -> v end]), nil}
end
sdk = Demo.new(S.jm(["apikey", "KEY-abcdef-01", "base", "http://cost.test/api", "system", S.jm(["fetch", fetch])]))
Demo.Entity.Planet.list(Demo.planet(sdk), S.jm([]))
