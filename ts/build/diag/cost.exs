alias Voxgig.Struct, as: S

time = fn name, n, f ->
  {us, _} = :timer.tc(fn -> for _ <- 1..n, do: f.() end)
  IO.puts("COST #{name}: #{Float.round(us / n / 1000, 1)} ms each of #{n}")
end

opts = fn -> S.jm(["apikey", "KEY-abcdef-01", "base", "http://cost.test/api"]) end
time.("options alone", 30, fn -> opts.() end)
time.("as_given", 30, fn -> Demo.Omni.as_given(opts.()) end)
time.("set_of", 30, fn -> Demo.Omni.set_of(opts.()) end)
time.("at_path", 30, fn -> Demo.Omni.at_path(opts.()) end)
time.("a test client", 30, fn -> Demo.test(nil, Demo.Omni.as_given(S.jm([]))) end)
given = Demo.Omni.at_path(opts.())
time.("a client of ready options", 30, fn -> Demo.new(given) end)
time.("a client with at_path", 30, fn -> Demo.new(Demo.Omni.at_path(opts.())) end)
IO.puts("COST rows left in the struct heap: #{inspect(:ets.all() |> Enum.map(&:ets.info(&1, :size)) |> Enum.sort(:desc) |> Enum.take(3))}")
