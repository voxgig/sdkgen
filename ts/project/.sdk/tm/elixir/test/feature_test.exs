# ProjectName SDK feature test
#
# Behavioural tests for the enterprise features shipped with this SDK. Each
# block runs only when its feature is present (has_feature?), driving the real
# generated feature module through the offline mini-pipeline in
# ProjectName.FeatureHarness — the same hook order and short-circuit rules as
# the generated entity operations — against a configurable mock transport.
# All timing goes through the harness's injectable virtual clock, so the suite
# is deterministic.

defmodule ProjectName.FeatureTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.FeatureHarness, as: FH
  alias ProjectName.{Context, Fetcher, Origin}

  # ---- helpers -------------------------------------------------------------

  # A feature spec node: %{"name" => .., "options" => <node>}.
  defp fspec(name, options \\ %{}) do
    S.jm(["name", name, "options", H.deep(options)])
  end

  defp harness(specs, opts \\ %{}), do: FH.new(specs, opts)

  defp has?(name) do
    FH.has_feature(name) or
      (IO.puts(:stderr, "skip: feature not present in this SDK: " <> name) && false)
  end

  # Named at run time, as the feature names it, so this file compiles without station.
  defp station_loaded? do
    Code.ensure_loaded?(Module.concat(["Voxgig", "Station", "Adapter"])) or
      (IO.puts(:stderr, "skip: station is not loaded") && false)
  end

  defp track(h, key), do: S.getprop(h.client, key)

  defp call(calls, i), do: S.getelem(calls, i)
  defp call_url(calls, i), do: S.getprop(call(calls, i), "url")
  defp fetchdef(calls, i), do: S.getprop(call(calls, i), "fetchdef")
  defp fd_headers(calls, i), do: S.getprop(fetchdef(calls, i), "headers")
  defp fd_header(calls, i, name), do: S.getprop(fd_headers(calls, i), name)
  defp fd_prop(calls, i, name), do: S.getprop(fetchdef(calls, i), name)

  # A counter-backed injectable clock returning `step` more each call.
  defp step_now(step) do
    c = S.jm(["t", 0])

    fn ->
      t = S.getprop(c, "t") + step
      S.setprop(c, "t", t)
      t
    end
  end

  # What a feature that lists its records on the client keeps of them: the
  # records made, those kept, and its options. The default keeps a thousand.
  @max_cases [{3, 2, %{"max" => 2}}, {3, 0, %{"max" => 0}}, {1001, 1000, %{}}]

  # What the oldest record the feature still has says under a key.
  defp oldest(records, key), do: S.getprop(S.getelem(records, 0), key)

  test "at least the test feature is present" do
    assert has?("test")
  end

  # === station ===

  # The feature's init calls station's adapter, which the application installs.
  test "station adapter with no open station is an inert no-op" do
    if has?("station") and station_loaded?() do
      h = harness([fspec("station")])
      res = FH.op(h, %{})
      assert res.ok == true

      # Inert: the transport is neither wrapped nor marked.
      assert S.getprop(h.utility, "__station_wrap__") == nil
    end
  end

  # === netsim ===

  test "netsim keeps the last max records" do
    if has?("netsim") do
      for {records, kept, opts} <- @max_cases do
        h = harness([fspec("netsim", Map.merge(%{"errorTimes" => 1, "failTimes" => 2}, opts))])
        for _ <- 1..records, do: FH.op(h, %{})
        netsim = track(h, "_netsim")
        assert S.getprop(netsim, "calls") == records
        assert S.size(S.getprop(netsim, "applied")) == kept
        assert oldest(S.getprop(netsim, "applied"), "failStatus") == if(kept > 0, do: 503)
      end
    end
  end

  test "netsim fixed latency then delegate" do
    if has?("netsim") do
      clock = FH.make_clock()
      h = harness([fspec("netsim", %{"latency" => 250, "sleep" => FH.clock_sleep(clock)})])
      res = FH.op(h, %{ctrl: S.jm(["explain", S.jm([])])})
      assert res.ok == true
      assert FH.clock_time(clock) == 250
      assert S.getprop(track(h, "_netsim"), "calls") == 1
    end
  end

  test "netsim ranged latency samples within range" do
    if has?("netsim") do
      clock = FH.make_clock()

      h =
        harness([
          fspec("netsim", %{"latency" => %{"min" => 100, "max" => 300}, "seed" => 7, "sleep" => FH.clock_sleep(clock)})
        ])

      FH.op(h, %{})
      t = FH.clock_time(clock)
      assert t >= 100 and t < 300
    end
  end

  test "netsim equal min max latency is exact" do
    if has?("netsim") do
      clock = FH.make_clock()

      h =
        harness([
          fspec("netsim", %{"latency" => %{"min" => 50, "max" => 50}, "sleep" => FH.clock_sleep(clock)})
        ])

      FH.op(h, %{})
      assert FH.clock_time(clock) == 50
    end
  end

  test "netsim fail times returns a retryable status" do
    if has?("netsim") do
      h = harness([fspec("netsim", %{"failTimes" => 2, "failStatus" => 503})])
      assert S.getprop(FH.op(h, %{}).result, "status") == 503
      assert S.getprop(FH.op(h, %{}).result, "status") == 503
      assert FH.op(h, %{}).ok == true
    end
  end

  test "netsim fail every fails every nth call" do
    if has?("netsim") do
      h = harness([fspec("netsim", %{"failEvery" => 2})])
      assert FH.op(h, %{}).ok == true
      assert FH.op(h, %{}).ok == false
      assert FH.op(h, %{}).ok == true
    end
  end

  test "netsim fail rate with a seed is deterministic" do
    if has?("netsim") do
      h = harness([fspec("netsim", %{"failRate" => 1, "seed" => 5})])
      assert FH.op(h, %{}).ok == false
    end
  end

  test "netsim error times yields a connection error" do
    if has?("netsim") do
      h = harness([fspec("netsim", %{"errorTimes" => 1})])
      assert FH.op(h, %{}).error.code == "netsim_conn"
    end
  end

  test "netsim offline fails every call" do
    if has?("netsim") do
      h = harness([fspec("netsim", %{"offline" => true})])
      assert FH.op(h, %{}).error.code == "netsim_offline"
    end
  end

  test "netsim rate limit times returns 429 and retry-after" do
    if has?("netsim") do
      h = harness([fspec("netsim", %{"rateLimitTimes" => 1, "retryAfter" => 3})])
      res = FH.op(h, %{})
      assert S.getprop(res.result, "status") == 429
      assert S.getprop(S.getprop(res.result, "headers"), "retry-after") == "3"
    end
  end

  test "netsim inactive does not wrap" do
    if has?("netsim") do
      h = harness([fspec("netsim", %{"active" => false})])
      assert FH.op(h, %{}).ok == true
      assert track(h, "_netsim") == nil
    end
  end

  # The body faults of netsim and of the test feature's net block, one
  # implementation behind both: each fetcher is driven on its own answers.
  defp body_fault_fetchers(net, status \\ 200, body \\ :split) do
    inner = fn _c, _u, _d ->
      stream = if body == :split, do: ["abcde", "fghij"], else: body
      base = ["status", status, "statusText", "OK", "headers", S.jm([]), "json", fn -> nil end]
      {S.jm(base ++ if(stream == nil, do: [], else: ["stream", stream])), nil}
    end

    netsim =
      if FH.has_feature("netsim") do
        h = harness([fspec("netsim", net)], %{server: inner})
        [{"netsim", h.rootctx, S.getprop(h.utility, "fetcher")}]
      else
        []
      end

    testf = ProjectName.Feature.Test.new()
    netsim ++ [{"test", harness([]).rootctx, ProjectName.Feature.Test.make_netsim(testf, H.deep(net), inner)}]
  end

  defp moving, do: S.jm(["transfer", S.jm(["slot", "", "direction", "read"])])

  # What a body yields before it fails, and the failure's code.
  defp drained({res, _}) do
    {:ok, got} = Agent.start_link(fn -> "" end)

    try do
      Enum.each(S.getprop(res, "stream"), fn chunk -> Agent.update(got, &(&1 <> chunk)) end)
      {Agent.get(got, & &1), nil}
    rescue
      e in ProjectName.Error -> {Agent.get(got, & &1), e.code}
    end
  end

  test "netsim body cut fails the body once after its bytes" do
    for {name, ctx, f} <- body_fault_fetchers(%{"body" => %{"cut" => %{"after" => 4, "times" => 1}}}) do
      {res, _} = out = f.(ctx, "u", moving())
      assert S.getprop(res, "status") == 200, name
      assert drained(out) == {"abcd", "netsim_cut"}, name
      assert drained(f.(ctx, "u", moving())) == {"abcdefghij", nil}, name
    end
  end

  test "netsim body corrupt flips its byte for times answers" do
    flipped = "abcdef" <> <<Bitwise.bxor(?g, 0xFF)>> <> "hij"

    for {name, ctx, f} <- body_fault_fetchers(%{"body" => %{"corrupt" => %{"at" => 6, "times" => 2}}}) do
      for _ <- 1..2, do: assert(drained(f.(ctx, "u", moving())) == {flipped, nil}, name)
      assert drained(f.(ctx, "u", moving())) == {"abcdefghij", nil}, name
    end
  end

  test "netsim body stall waits through the injected sleep" do
    {:ok, slept} = Agent.start_link(fn -> [] end)
    net = %{"sleep" => fn ms -> Agent.update(slept, &(&1 ++ [ms])) end, "body" => %{"stall" => %{"after" => 3, "ms" => 250}}}

    for {name, ctx, f} <- body_fault_fetchers(net) do
      Agent.update(slept, fn _ -> [] end)
      assert drained(f.(ctx, "u", moving())) == {"abcdefghij", nil}, name
      assert Agent.get(slept, & &1) == [250], name
    end
  end

  test "netsim body fault leaves an error and an empty answer untouched" do
    net = %{"body" => %{"cut" => %{"after" => 1}}}

    for {name, ctx, f} <- body_fault_fetchers(net, 404) do
      assert drained(f.(ctx, "u", moving())) == {"abcdefghij", nil}, name
    end

    for {name, ctx, f} <- body_fault_fetchers(net, 200, nil) do
      {res, _} = f.(ctx, "u", moving())
      assert S.getprop(res, "stream") == nil, name
    end
  end

  test "netsim body fault touches only a transfer, counted fail closed" do
    for {name, ctx, f} <- body_fault_fetchers(%{"body" => %{"cut" => %{"after" => 2, "times" => -1}}}) do
      assert drained(f.(ctx, "u", S.jm([]))) == {"abcdefghij", nil}, name
      assert drained(f.(ctx, "u", moving())) == {"ab", "netsim_cut"}, name
      assert drained(f.(ctx, "u", moving())) == {"abcdefghij", nil}, name
    end
  end

  # === retry ===

  test "retry keeps the last max records" do
    if has?("retry") do
      for {records, kept, opts} <- @max_cases do
        clock = FH.make_clock()

        {server, _calls} =
          FH.recording_server(fn n, _fd ->
            {FH.make_response(if(n <= records, do: 503, else: 200), S.jm([])), nil}
          end)

        options =
          Map.merge(%{"retries" => records, "minDelay" => 1, "factor" => 1, "jitter" => false,
                      "sleep" => FH.clock_sleep(clock)}, opts)

        h = harness([fspec("retry", options)], %{server: server})
        assert FH.op(h, %{}).ok == true
        retry = track(h, "_retry")
        assert S.getprop(retry, "attempts") == records
        assert S.size(S.getprop(retry, "retries")) == kept
        assert oldest(S.getprop(retry, "retries"), "attempt") == if(kept > 0, do: 2)
      end
    end
  end

  test "retry retries transient failures then succeeds" do
    if has?("retry") and has?("netsim") do
      clock = FH.make_clock()

      h =
        harness([
          fspec("netsim", %{"failTimes" => 2, "failStatus" => 503}),
          fspec("retry", %{"retries" => 3, "minDelay" => 10, "jitter" => false, "sleep" => FH.clock_sleep(clock)})
        ])

      assert FH.op(h, %{}).ok == true
      assert S.getprop(track(h, "_retry"), "attempts") == 2
    end
  end

  test "retry gives up after the budget" do
    if has?("retry") and has?("netsim") do
      clock = FH.make_clock()

      h =
        harness([
          fspec("netsim", %{"failTimes" => 9, "failStatus" => 500}),
          fspec("retry", %{"retries" => 2, "minDelay" => 1, "jitter" => false, "sleep" => FH.clock_sleep(clock)})
        ])

      assert S.getprop(FH.op(h, %{}).result, "status") == 500
    end
  end

  test "retry does not retry a non-retryable status" do
    if has?("retry") do
      {server, calls} = FH.recording_server(fn _n, _fd -> {FH.make_response(404), nil} end)
      h = harness([fspec("retry", %{"retries" => 3, "minDelay" => 0, "jitter" => false})], %{server: server})
      FH.op(h, %{})
      assert S.size(calls) == 1
    end
  end

  test "retry retries a transport error tuple" do
    if has?("retry") do
      clock = FH.make_clock()

      {server, calls} =
        FH.recording_server(fn n, _fd ->
          if n < 3,
            do: {nil, ProjectName.Error.new("boom", "boom")},
            else: {FH.make_response(200, H.deep(%{"ok" => true})), nil}
        end)

      h =
        harness([fspec("retry", %{"retries" => 2, "minDelay" => 1, "jitter" => false, "sleep" => FH.clock_sleep(clock)})],
          %{server: server})

      res = FH.op(h, %{})
      assert res.ok == true
      assert S.size(calls) == 3
    end
  end

  test "retry exhausted transport error surfaces" do
    if has?("retry") do
      clock = FH.make_clock()
      {server, calls} = FH.recording_server(fn _n, _fd -> {nil, ProjectName.Error.new("boom", "boom")} end)

      h =
        harness([fspec("retry", %{"retries" => 2, "minDelay" => 1, "jitter" => false, "sleep" => FH.clock_sleep(clock)})],
          %{server: server})

      res = FH.op(h, %{})
      assert res.ok == false
      assert S.size(calls) == 3
    end
  end

  test "retry does not repeat a refusal of the SDK's own, but a failure" do
    if has?("retry") do
      once = [1, 0, 0]
      thrice = [3, 2, 3]

      for raised <- [true, false],
          {code, want} <- %{
            "fetch_getonly_block" => once,
            "fetch_tls" => once,
            "hmac_secret" => once,
            "request_aborted" => once,
            "timeout" => thrice,
            "netsim_conn" => thrice,
            "" => thrice
          } do
        clock = FH.make_clock()

        {server, calls} =
          FH.recording_server(fn _n, _fd ->
            failed = ProjectName.Error.new(code, "no answer")
            if raised, do: raise(failed), else: {nil, failed}
          end)

        h =
          harness([fspec("retry", %{"retries" => 2, "minDelay" => 1, "jitter" => false, "sleep" => FH.clock_sleep(clock)})],
            %{server: server})

        assert FH.op(h, %{}).ok == false
        records = S.size(S.getprop(track(h, "_retry"), "retries"))
        assert {code, [S.size(calls), records, FH.clock_time(clock)]} == {code, want}
      end
    end
  end

  test "retry refuses a fingerprint that is none once" do
    if has?("retry") do
      clock = FH.make_clock()

      client =
        ProjectName.new(ProjectName.Omni.at_path(
          S.jm(["base", "https://127.0.0.1:1", "auth", ProjectName.Omni.auth_off(), "tls", S.jm(["fingerprint", "none"]),
            "feature", S.jm(["retry", S.jm(["active", true, "sleep", FH.clock_sleep(clock)])])])))

      res = ProjectName.direct(client, S.jm(["path", "/w"]))
      assert {S.getprop(res, "err").code, FH.clock_time(clock)} == {"fetch_tls", 0}
    end
  end

  test "retry honours a server retry-after" do
    if has?("retry") and has?("netsim") do
      clock = FH.make_clock()

      h =
        harness([
          fspec("netsim", %{"rateLimitTimes" => 1, "retryAfter" => 2}),
          fspec("retry", %{
            "retries" => 2,
            "minDelay" => 10,
            "maxDelay" => 60000,
            "jitter" => false,
            "sleep" => FH.clock_sleep(clock)
          })
        ])

      assert FH.op(h, %{}).ok == true
      assert FH.clock_time(clock) == 2000
    end
  end

  test "retry inactive does not wrap" do
    if has?("retry") do
      {server, calls} = FH.recording_server(fn _n, _fd -> {FH.make_response(503), nil} end)
      h = harness([fspec("retry", %{"active" => false})], %{server: server})
      FH.op(h, %{})
      assert S.size(calls) == 1
    end
  end

  # Each answer retry does not hand on is let go once, before it waits; the
  # one it hands on is not. One count per answer, in the order they came.
  defp let_go_retry(reply, fd, sleep \\ nil) do
    released = :counters.new(8, [])
    made = :counters.new(1, [])

    server = fn _fctx, _u, _fd ->
      :counters.add(made, 1, 1)
      n = :counters.get(made, 1)
      {status, err} = reply.(n)
      res = FH.make_response(status, S.jm(["n", n]))
      S.setprop(res, "cancel", fn -> :counters.add(released, n, 1) end)
      {res, err}
    end

    sleep = sleep || FH.clock_sleep(FH.make_clock())
    h = harness([fspec("retry", %{"retries" => 3, "minDelay" => 10, "jitter" => false, "sleep" => sleep})],
      %{server: server})

    S.getprop(h.utility, "fetcher").(h.rootctx, "http://api.test/x", fd)
    Enum.map_join(1..:counters.get(made, 1), " ", &Integer.to_string(:counters.get(released, &1)))
  end

  test "retry lets go of an answer it does not hand on, once" do
    if has?("retry") do
      get = fn -> S.jm(["method", "GET", "headers", S.jm([])]) end
      retried = let_go_retry(fn n -> {if(n < 3, do: 503, else: 200), nil} end, get.())

      spent =
        let_go_retry(fn _ -> {503, nil} end,
          S.jm(["method", "PUT", "headers", S.jm([]), "body", Stream.map(["str", "eam"], & &1)]))

      cancelled = :counters.new(1, [])

      aborted =
        let_go_retry(fn _ -> {503, nil} end,
          S.jm(["method", "GET", "headers", S.jm([]), "signal", fn -> :counters.get(cancelled, 1) == 1 end]),
          fn _ -> :counters.put(cancelled, 1, 1) end)

      beside =
        let_go_retry(fn n -> if(n == 1, do: {500, ProjectName.Error.new("boom", "boom")}, else: {200, nil}) end,
          get.())

      assert "retried #{retried}, spent #{spent}, aborted #{aborted}, beside an error #{beside}" ==
               "retried 1 1 0, spent 1, aborted 1, beside an error 1 0"
    end
  end

  # === cancel ===

  # A signal that answers true soon after the call starts ends each wait at
  # once, and the call fails as request_aborted.
  defp cancelling do
    finish = System.monotonic_time(:millisecond) + 50
    S.jm(["signal", fn -> System.monotonic_time(:millisecond) >= finish end])
  end

  defp assert_aborted(res, started) do
    assert res.ok == false
    assert res.error.code == "request_aborted"
    assert System.monotonic_time(:millisecond) - started < 5000
  end

  test "cancel ends the retry backoff" do
    if has?("retry") do
      {server, calls} = FH.recording_server(fn _n, _fd -> {FH.make_response(503), nil} end)

      h =
        harness([fspec("retry", %{"retries" => 3, "minDelay" => 20000, "maxDelay" => 20000, "jitter" => false})],
          %{server: server})

      started = System.monotonic_time(:millisecond)
      assert_aborted(FH.op(h, %{ctrl: cancelling()}), started)
      assert S.size(calls) == 1
    end
  end

  test "cancel ends the netsim latency" do
    if has?("netsim") do
      h = harness([fspec("netsim", %{"latency" => 20000})])
      started = System.monotonic_time(:millisecond)
      assert_aborted(FH.op(h, %{ctrl: cancelling()}), started)
    end
  end

  test "cancel ends the ratelimit wait" do
    if has?("ratelimit") do
      h = harness([fspec("ratelimit", %{"rate" => 0.05, "burst" => 1})])
      assert FH.op(h, %{}).ok == true
      started = System.monotonic_time(:millisecond)
      assert_aborted(FH.op(h, %{ctrl: cancelling()}), started)
    end
  end

  # === timeout ===

  test "timeout expires a slow request" do
    if has?("timeout") do
      clock = FH.make_clock()
      sleeper = FH.clock_sleep(clock)

      server = fn _fctx, _u, _fd ->
        sleeper.(80)
        {FH.make_response(200, H.deep(%{"ok" => true})), nil}
      end

      h = harness([fspec("timeout", %{"ms" => 10, "now" => FH.clock_now(clock)})], %{server: server})
      res = FH.op(h, %{})
      assert res.error.code == "timeout"
      assert S.getprop(track(h, "_timeout"), "count") == 1
    end
  end

  test "timeout leaves a file transfer to its connect and idle limits" do
    if has?("timeout") do
      server = fn _fctx, _u, _fd ->
        Process.sleep(120)
        {FH.make_response(200, H.deep(%{"ok" => true})), nil}
      end

      h = harness([fspec("timeout", %{"ms" => 50})], %{server: server})
      fetch = S.getprop(h.utility, "fetcher")
      transfer = S.jm(["method", "GET", "headers", S.jm([]), "transfer", S.jm(["slot", "file", "direction", "read"])])
      {res, nil} = fetch.(h.rootctx, "http://api.test/x", transfer)
      assert S.getprop(res, "status") == 200

      {nil, err} = fetch.(h.rootctx, "http://api.test/x", S.jm(["method", "GET", "headers", S.jm([])]))
      assert err.code == "timeout"
      assert err.timeout == nil
    end
  end

  test "timeout passes a fast request through, and tells its transport the limit in ms" do
    if has?("timeout") do
      clock = FH.make_clock()
      parent = self()

      server = fn _fctx, _u, fd ->
        send(parent, {:told, S.getprop(fd, "timeout")})
        {FH.make_response(200, H.deep(%{"ok" => true})), nil}
      end

      h = harness([fspec("timeout", %{"ms" => 1000, "now" => FH.clock_now(clock)})], %{server: server})
      assert FH.op(h, %{}).ok == true
      assert_received {:told, 1000}
    end
  end

  test "timeout ms zero disables the timeout" do
    if has?("timeout") do
      h = harness([fspec("timeout", %{"ms" => 0})])
      assert FH.op(h, %{}).ok == true
    end
  end

  test "timeout interrupts a hanging transport" do
    if has?("timeout") do
      server = fn _fctx, _u, _fd ->
        :timer.sleep(50)
        {FH.make_response(200, H.deep(%{"ok" => true})), nil}
      end

      h = harness([fspec("timeout", %{"ms" => 10})], %{server: server})
      assert FH.op(h, %{}).error.code == "timeout"
    end
  end

  # The attempt the deadline ended is priced with no answer to read.
  test "timeout: cost names the source of an answered attempt" do
    if has?("timeout") and has?("cost") and has?("retry") do
      sent = :counters.new(1, [])

      server = fn _fctx, _u, _fd ->
        :counters.add(sent, 1, 1)
        if :counters.get(sent, 1) == 1, do: :timer.sleep(5000)
        {FH.make_response(200, H.deep(%{"ok" => true}), H.deep(%{"x-cost" => "2"})), nil}
      end

      h =
        harness(
          [
            fspec("cost", %{"header" => "x-cost", "perUnit" => 1, "unit" => 5}),
            fspec("timeout", %{"ms" => 250}),
            fspec("retry", %{"retries" => 1, "minDelay" => 0})
          ],
          %{server: server}
        )

      assert FH.op(h, %{}).ok == true
      last = S.getprop(track(h, "_cost"), "last")
      assert {S.getprop(last, "source"), S.getprop(last, "amount"), S.getprop(last, "attempts")} == {"header", 7, 2}
    end
  end

  test "timeout inactive does not wrap" do
    if has?("timeout") do
      h = harness([fspec("timeout", %{"active" => false})])
      assert FH.op(h, %{}).ok == true
    end
  end

  # The transport answers at once, so the answer is late by the clock alone.
  test "timeout lets go of an answer it gives up on, once" do
    if has?("timeout") do
      let_go = fn err ->
        clock = FH.make_clock()
        released = :counters.new(1, [])

        server = fn _fctx, _u, _fd ->
          FH.clock_advance(clock, 5000)
          res = FH.make_response(200, H.deep(%{"ok" => true}))
          S.setprop(res, "cancel", fn -> :counters.add(released, 1, 1) end)
          {res, err}
        end

        h = harness([fspec("timeout", %{"ms" => 2000, "now" => FH.clock_now(clock)})], %{server: server})
        assert FH.op(h, %{}).error.code == "timeout"
        :counters.get(released, 1)
      end

      late = let_go.(nil)
      beside = let_go.(ProjectName.Error.new("boom", "boom"))
      assert "late #{late}, beside an error #{beside}" == "late 1, beside an error 1"
    end
  end

  # === ratelimit ===

  test "ratelimit throttles once the burst is spent" do
    if has?("ratelimit") do
      clock = FH.make_clock()

      h =
        harness([
          fspec("ratelimit", %{"rate" => 1, "burst" => 2, "now" => FH.clock_now(clock), "sleep" => FH.clock_sleep(clock)})
        ])

      FH.op(h, %{})
      FH.op(h, %{})
      FH.op(h, %{})
      assert S.getprop(track(h, "_ratelimit"), "throttled") == 1
      assert FH.clock_time(clock) > 0
    end
  end

  test "ratelimit burst defaults to rate and refills over time" do
    if has?("ratelimit") do
      clock = FH.make_clock()

      h =
        harness([fspec("ratelimit", %{"rate" => 2, "now" => FH.clock_now(clock), "sleep" => FH.clock_sleep(clock)})])

      FH.op(h, %{})
      FH.op(h, %{})
      FH.clock_advance(clock, 1000)
      FH.op(h, %{})
      t = track(h, "_ratelimit")
      throttled = if t == nil, do: 0, else: S.getprop(t, "throttled")
      assert throttled == 0
    end
  end

  test "ratelimit inactive does not wrap" do
    if has?("ratelimit") do
      h = harness([fspec("ratelimit", %{"active" => false})])
      assert FH.op(h, %{}).ok == true
      assert track(h, "_ratelimit") == nil
    end
  end

  # === cache ===

  test "cache serves a repeated read from cache" do
    if has?("cache") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})
      a = FH.op(h, %{path: "/w/1"})
      b = FH.op(h, %{path: "/w/1"})
      assert S.size(calls) == 1
      assert S.getprop(track(h, "_cache"), "hit") == 1
      assert a.data != nil and b.data != nil
    end
  end

  test "cache does not cache non-get" do
    if has?("cache") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("cache")], %{server: server})
      FH.op(h, %{op: "create", path: "/w"})
      FH.op(h, %{op: "create", path: "/w"})
      assert S.size(calls) == 2
    end
  end

  test "cache an empty methods list caches nothing" do
    if has?("cache") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("cache", %{"methods" => []})], %{server: server})
      FH.op(h, %{path: "/w"})
      FH.op(h, %{path: "/w"})
      assert S.size(calls) == 2
    end
  end

  test "cache does not cache a non-2xx" do
    if has?("cache") do
      {server, calls} = FH.recording_server(fn _n, _fd -> {FH.make_response(500), nil} end)
      h = harness([fspec("cache")], %{server: server})
      FH.op(h, %{path: "/w"})
      FH.op(h, %{path: "/w"})
      assert S.size(calls) == 2
      assert S.getprop(track(h, "_cache"), "bypass") == 2
    end
  end

  test "cache passes a body that declares another type than JSON by, unread" do
    if has?("cache") do
      {server, calls} =
        FH.recording_server(fn n, _fd ->
          res = FH.make_response(200, nil, S.jm(["content-type", "audio/wav"]))
          S.setprop(res, "sent", n)
          {res, nil}
        end)

      h = harness([fspec("cache")], %{server: server})
      a = FH.op(h, %{path: "/w/1/audio"})
      b = FH.op(h, %{path: "/w/1/audio"})
      assert S.size(calls) == 2, "the body was stored"
      assert S.getprop(S.getprop(a.ctx, "response"), "sent") == 1,
             "the cache handed on a copy it had read"
      assert S.getprop(S.getprop(b.ctx, "response"), "sent") == 2
      assert S.getprop(track(h, "_cache"), "bypass") == 2
    end
  end

  test "cache lets go of the answer a replay stands in for, its body unread, once" do
    if has?("cache") do
      let_go = fn shape ->
        released = :counters.new(1, [])

        server = fn _fctx, _u, _fd ->
          headers =
            if shape == "another type than JSON", do: S.jm(["content-type", "audio/wav"]), else: S.jm([])

          res =
            if shape in ["a null body", "read by its json"],
              do: FH.make_response(200, H.deep(%{"id" => "w1"}), headers),
              else: S.jm(["status", 200, "statusText", "OK", "headers", headers])

          if shape == "a null body", do: S.setprop(res, "body", nil)
          S.setprop(res, "cancel", fn -> :counters.add(released, 1, 1) end)
          {res, nil}
        end

        h = harness([fspec("cache")], %{server: server})
        FH.op(h, %{path: "/w/1"})
        :counters.get(released, 1)
      end

      unread = let_go.("no reader")
      null_body = let_go.("a null body")
      read = let_go.("read by its json")
      other = let_go.("another type than JSON")

      assert "no reader #{unread}, a null body #{null_body}, read by its json #{read}, " <>
               "another type than JSON #{other}" ==
               "no reader 1, a null body 1, read by its json 0, another type than JSON 0"
    end
  end

  test "cache refetches after the ttl" do
    if has?("cache") do
      clock = FH.make_clock()
      {server, calls} = FH.recording_server()
      h = harness([fspec("cache", %{"ttl" => 1000, "now" => FH.clock_now(clock)})], %{server: server})
      FH.op(h, %{path: "/w"})
      FH.clock_advance(clock, 1500)
      FH.op(h, %{path: "/w"})
      assert S.size(calls) == 2
    end
  end

  test "cache evicts the oldest entry past max" do
    if has?("cache") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("cache", %{"ttl" => 10000, "max" => 1})], %{server: server})
      FH.op(h, %{path: "/a"})
      FH.op(h, %{path: "/b"})
      FH.op(h, %{path: "/a"})
      assert S.size(calls) == 3
    end
  end

  test "cache inactive does not wrap" do
    if has?("cache") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("cache", %{"active" => false})], %{server: server})
      FH.op(h, %{path: "/x"})
      FH.op(h, %{path: "/x"})
      assert S.size(calls) == 2
    end
  end

  defp shown(data), do: S.jsonify(data, S.jm(["indent", 0]))

  # Changes an answer where a later one would show it: at its top and below it.
  defp change(data) do
    S.setprop(S.getelem(S.getprop(data, "list"), 1), "deep", "changed")
    S.setprop(data, "id", "changed")
  end

  test "cache each answer has a body of its own" do
    if has?("cache") do
      text = ~s({"id":"w1","list":[1,{"deep":true}],"whole":3,"part":1.5,"none":null,"empty":[],"bare":{}})
      {server, calls} = FH.recording_server(fn _n, _fd -> {FH.make_texted(text), nil} end)
      h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})
      miss = FH.op(h, %{path: "/w/1"})
      hit = FH.op(h, %{path: "/w/1"})

      for answer <- [miss, hit] do
        assert shown(answer.data) == text
        change(answer.data)

        assert shown(FH.op(h, %{path: "/w/1"}).data) == text,
               "a change to one answer reached a later one"
      end

      assert S.size(calls) == 1
      assert S.getprop(S.getprop(hit.ctx, "response"), "body") == text
      # An entry counts the values it holds beside its text.
      assert S.getprop(FH.feature(h, "cache"), "size") == byte_size(text)
    end
  end

  test "cache a byte-order mark stays in the text alone" do
    if has?("cache") do
      text = "\uFEFF" <> ~s({"id":"w1"})

      reply = fn _n, _fd ->
        res = FH.make_texted(~s({"id":"w1"}))
        S.setprop(res, "body", text)
        {res, nil}
      end

      {server, calls} = FH.recording_server(reply)
      h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})

      for _ <- 1..2 do
        answer = FH.op(h, %{path: "/w/1"})
        assert shown(answer.data) == ~s({"id":"w1"})
        assert S.getprop(S.getprop(answer.ctx, "response"), "body") == text
      end

      assert S.size(calls) == 1
      assert S.getprop(FH.feature(h, "cache"), "size") == byte_size(text)
    end
  end

  # Read from its text, the float would be an integer.
  test "cache values come back as the transport gave them" do
    if has?("cache") do
      for text <- ["not-used", ~s({"id":"w1","moons":3,"list":[1,{"deep":true}]})] do
        seed = S.jm(["id", "w1", "moons", 3.0, "list", S.jt([1, S.jm(["deep", true])])])
        want = shown(seed)

        {server, calls} =
          FH.recording_server(fn _n, _fd ->
            {S.setprop(FH.make_response(200, seed), "body", text), nil}
          end)

        h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})

        for _ <- 1..2 do
          seen = FH.op(h, %{path: "/w/1"}).data
          assert shown(seen) == want
          assert is_float(S.getprop(seen, "moons"))
          change(seen)
          assert shown(seed) == want, "a change reached the transport's own value"
        end

        S.setprop(seed, "id", "theirs")
        assert shown(FH.op(h, %{path: "/w/1"}).data) == want
        assert S.size(calls) == 1
      end
    end
  end

  test "cache keeps each element of a long list" do
    if has?("cache") do
      floats = Enum.map(1..100, &(&1 / 1))
      seed = S.jt(floats)
      {server, calls} = FH.recording_server(fn _n, _fd -> {FH.make_response(200, seed), nil} end)
      h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})

      for _ <- 1..2 do
        seen = FH.op(h, %{path: "/w/1"}).data
        assert Enum.map(0..99, &S.getelem(seen, &1)) === floats
      end

      assert S.size(calls) == 1
    end
  end

  test "cache keeps what a wrapper beneath it changed" do
    if has?("cache") do
      wraps = %{
        "in place" => fn res -> S.setprop(S.getprop(res, "json").(), "name", "ours") end,
        "its own json" => fn res ->
          S.setprop(res, "json", fn -> S.jm(["id", "w1", "name", "ours"]) end)
        end,
        "in place, once read" => fn res ->
          given = S.getprop(res, "json")
          S.setprop(res, "json", fn -> S.setprop(given.(), "name", "ours") end)
        end
      }

      for {how, wrap} <- wraps do
        {server, calls} =
          FH.recording_server(fn _n, _fd ->
            res = FH.make_texted(~s({"id":"w1","name":"theirs"}))
            wrap.(res)
            {res, nil}
          end)

        h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})

        for _ <- 1..2 do
          assert shown(FH.op(h, %{path: "/w/1"}).data) == ~s({"id":"w1","name":"ours"}), how
        end

        assert S.size(calls) == 1, how
      end
    end
  end

  # The text is no JSON, so that a reading of it shows.
  test "cache a miss takes the value the transport read, and reads no text" do
    if has?("cache") do
      value = S.jm(["id", "w1"])
      server = fn _ctx, _url, _fd -> {ProjectName.Media.set_text(FH.make_response(200), "unread", value), nil} end
      h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})
      assert FH.op(h, %{path: "/w/1"}).data == value, "the value was copied"
      assert S.getprop(FH.feature(h, "cache"), "size") == byte_size("unread")
    end
  end

  test "cache hands on unread what it will not store" do
    if has?("cache") do
      long = String.duplicate("x", 99)

      for {what, res, reads} <- [
            {"a text over the bound", FH.make_texted("\"" <> long <> "\""), 0},
            {"no lifetime", FH.make_texted("\"x\"", S.jm(["cache-control", "no-store"])), 0},
            # How long values are shows only once they are read.
            {"values over the bound", FH.make_response(200, long), 1}
          ] do
        want = S.getprop(res, "json").()
        seen = S.jm(["n", 0])

        S.setprop(res, "json", fn ->
          S.setprop(seen, "n", S.getprop(seen, "n") + 1)
          want
        end)

        server = fn _ctx, _url, _fd -> {res, nil} end
        h = harness([fspec("cache", %{"ttl" => 10000, "size" => %{"max" => 100}})], %{server: server})
        fetcher = S.getprop(h.utility, "fetcher")
        {out, err} = fetcher.(h.rootctx, "http://api.test/w/1", S.jm(["method", "GET"]))
        assert err == nil, what
        assert S.getprop(seen, "n") == reads, what
        assert S.getprop(out, "json").() == want, what
        assert S.getprop(track(h, "_cache"), "bypass") == 1, what
        assert S.getprop(FH.feature(h, "cache"), "size") == 0, what
      end
    end
  end

  test "cache asks each time for an answer that hands out a link" do
    if has?("cache") do
      link = &"https://files.example.test/e1?sig=#{&1}"
      {server, calls} = FH.recording_server(fn n, _fd -> {FH.make_texted(~s({"url":"#{link.(n)}"})), nil} end)
      h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})
      load = fn point -> S.getprop(FH.op(h, %{path: "/episode/e1/audio-link", point: point}).data, "url") end
      linked = S.jm(["links", S.jt([S.jm(["url", "url", "slot", "audio", "dir", "read"])])])

      assert load.(linked) == link.(1)
      assert load.(linked) == link.(2), "a stored link was handed out"
      assert S.getprop(track(h, "_cache"), "bypass") == 2
      assert S.getprop(FH.feature(h, "cache"), "size") == 0

      # Another point's answer is stored as before.
      stored = load.(S.jm([]))
      assert load.(S.jm([])) == stored
      assert S.size(calls) == 3
    end
  end

  test "cache stores nothing at a max of zero or below" do
    if has?("cache") do
      for max <- [0, -1] do
        {server, _calls} = FH.recording_server(fn n, _fd -> {FH.make_texted("\"#{n}\""), nil} end)
        h = harness([fspec("cache", %{"max" => max})], %{server: server})
        assert {FH.op(h, %{}).data, FH.op(h, %{}).data} == {"1", "2"}, "max #{max}"
        counts = track(h, "_cache")

        assert Enum.map(["hit", "miss", "bypass"], &S.getprop(counts, &1)) == [0, 0, 2],
               "max #{max}"

        assert S.getprop(FH.feature(h, "cache"), "size") == 0
      end
    end
  end

  test "cache bounds the text of the store" do
    if has?("cache") do
      sizes = %{"/a" => 40, "/b" => 40, "/c" => 40, "/large" => 90, "/over" => 101}

      {server, calls} =
        FH.recording_server(fn _n, fd ->
          long = sizes[String.replace(S.getprop(fd, "url"), "http://api.test", "")]
          {FH.make_texted("\"" <> String.duplicate("x", long - 2) <> "\""), nil}
        end)

      h = harness([fspec("cache", %{"ttl" => 10000, "size" => %{"max" => 100}})], %{server: server})
      cache = FH.feature(h, "cache")

      for {path, wanted, total} <- [
            {"/a", 1, 40},
            {"/b", 2, 80},
            # The oldest goes, and the two newest stay.
            {"/c", 3, 80},
            {"/b", 3, 80},
            {"/c", 3, 80},
            # Longer than the bound by itself: handed on whole, and nothing goes.
            {"/over", 4, 80},
            {"/b", 4, 80},
            {"/large", 5, 90},
            {"/large", 5, 90},
            {"/b", 6, 40}
          ] do
        assert String.length(FH.op(h, %{path: path}).data) == sizes[path] - 2, path
        assert {S.size(calls), S.getprop(cache, "size")} == {wanted, total}, path
      end

      assert S.getprop(track(h, "_cache"), "bypass") == 1
    end
  end

  test "cache an entry gives its text back" do
    if has?("cache") do
      clock = FH.make_clock()

      {server, _calls} =
        FH.recording_server(fn
          9, _fd -> {FH.make_response(500), nil}
          n, _fd -> {FH.make_texted("\"" <> Integer.to_string(n) <> "\""), nil}
        end)

      options = %{"ttl" => 10000, "max" => 2, "now" => FH.clock_now(clock)}
      h = harness([fspec("cache", options)], %{server: server})

      for {op, path, wait, total} <- [
            {"load", "/a", 0, 3},
            # Replaces the expired one.
            {"load", "/a", 20000, 3},
            {"load", "/b", 0, 6},
            # Evicts /a.
            {"load", "/c", 0, 6},
            {"update", "/b", 0, 3},
            {"update", "/c", 0, 0},
            {"load", "/d", 0, 3},
            {"load", "/e", 20000, 6},
            # Expired, and the read then failed.
            {"load", "/d", 0, 3}
          ] do
        FH.clock_advance(clock, wait)
        FH.op(h, %{op: op, path: path})
        assert S.getprop(FH.feature(h, "cache"), "size") == total, op <> " " <> path
      end
    end
  end

  test "cache keys on the request headers" do
    if has?("cache") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})
      FH.op(h, %{path: "/w/1", headers: S.jm(["x-tenant", "tenant-a"])})
      FH.op(h, %{path: "/w/1", headers: S.jm(["X-Tenant", "tenant-b"])})
      assert S.size(calls) == 2
      FH.op(h, %{path: "/w/1", headers: S.jm(["x-tenant", "tenant-b"])})
      assert S.size(calls) == 2

      for last <- ["b", "c", "c"] do
        FH.op(h, %{path: "/w/1", headers: S.jm(["x-tenant", S.jt(["a", last])])})
      end

      assert S.size(calls) == 4
    end
  end

  # Each writer, under names of its own as well, and a header of the caller's.
  for {writer, names, own} <- [
        {"clienttrack", %{}, "X-Client-Id"},
        {"clienttrack", %{"request" => "X-Call"}, "X-Request-Id"},
        {"telemetry", %{}, "X-Mine"},
        {"telemetry", %{"trace" => "X-A", "span" => "X-B", "parent" => "X-C"}, "traceparent"}
      ] do
    test "cache leaves out a header #{writer} writes anew for each call, not #{own}" do
      writer = unquote(writer)
      own = unquote(own)

      if has?("cache") and has?(writer) do
        {server, calls} = FH.recording_server()
        specs = [fspec("cache", %{"ttl" => 10000}), fspec(writer, %{"headers" => unquote(Macro.escape(names))})]
        h = harness(specs, %{server: server})

        sent =
          for mine <- [nil, nil, "a", "b", "b"] do
            FH.op(h, %{path: "/w/1", headers: S.jm(if(mine == nil, do: [], else: [own, mine]))})
            S.size(calls)
          end

        assert sent == [1, 1, 2, 3, 3]
      end
    end
  end

  test "cache keeps two equal writes apart by their idempotency keys" do
    if has?("cache") and has?("idempotency") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("cache", %{"methods" => ["GET", "POST"]}), fspec("idempotency")], %{server: server})
      FH.op(h, %{op: "create", path: "/w"})
      FH.op(h, %{op: "create", path: "/w"})
      assert S.size(calls) == 2
    end
  end

  test "cache drops a write's collection" do
    if has?("cache") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})
      paths = ["/w/1", "/w", "/w/1/part", "/other/1", "/w/2"]
      Enum.each(paths, fn p -> FH.op(h, %{path: p}) end)
      FH.op(h, %{op: "update", method: "PUT", path: "/w/1"})
      Enum.each(paths, fn p -> FH.op(h, %{path: p}) end)
      assert S.size(calls) == 9
      assert S.getprop(track(h, "_cache"), "hit") == 2
    end
  end

  test "cache does not store what Cache-Control forbids" do
    if has?("cache") do
      for control <- ["no-store", "private", "No-Cache", "max-age=60, private"] do
        {server, calls} =
          FH.recording_server(fn _n, _fd ->
            {FH.make_response(200, S.jm(["ok", true]), S.jm(["Cache-Control", control])), nil}
          end)

        h = harness([fspec("cache", %{"ttl" => 10000})], %{server: server})
        FH.op(h, %{path: "/w"})
        FH.op(h, %{path: "/w"})
        assert S.size(calls) == 2, control
      end
    end
  end

  test "cache caps the ttl by max-age" do
    if has?("cache") do
      clock = FH.make_clock()

      {server, calls} =
        FH.recording_server(fn _n, _fd ->
          {FH.make_response(200, S.jm(["ok", true]), S.jm(["cache-control", "max-age=1"])), nil}
        end)

      h = harness([fspec("cache", %{"ttl" => 10000, "now" => FH.clock_now(clock)})], %{server: server})
      FH.op(h, %{path: "/w"})
      FH.clock_advance(clock, 500)
      FH.op(h, %{path: "/w"})
      assert S.size(calls) == 1
      FH.clock_advance(clock, 600)
      FH.op(h, %{path: "/w"})
      assert S.size(calls) == 2
    end
  end

  # === idempotency ===

  test "idempotency adds a key to mutating ops" do
    if has?("idempotency") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("idempotency")], %{server: server})
      FH.op(h, %{op: "create", path: "/w"})
      assert fd_header(calls, 0, "Idempotency-Key") != nil
      assert S.getprop(track(h, "_idempotency"), "issued") == 1
    end
  end

  test "idempotency adds a key based on http method" do
    if has?("idempotency") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("idempotency")], %{server: server})
      FH.op(h, %{op: "act", method: "PUT", path: "/w"})
      assert fd_header(calls, 0, "Idempotency-Key") != nil
    end
  end

  test "idempotency leaves reads untouched" do
    if has?("idempotency") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("idempotency")], %{server: server})
      FH.op(h, %{path: "/w/1"})
      assert fd_header(calls, 0, "Idempotency-Key") == nil
    end
  end

  test "idempotency an empty methods or ops list names none" do
    if has?("idempotency") do
      for {options, keyed} <- [
            {%{"methods" => [], "ops" => []}, false},
            {%{"methods" => []}, true},
            {%{"ops" => []}, true}
          ] do
        {server, calls} = FH.recording_server()
        h = harness([fspec("idempotency", options)], %{server: server})
        FH.op(h, %{op: "create", path: "/w"})
        assert {options, fd_header(calls, 0, "Idempotency-Key") != nil} == {options, keyed}
      end
    end
  end

  test "idempotency preserves a caller key and custom header" do
    if has?("idempotency") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("idempotency", %{"header" => "X-Idem"})], %{server: server})
      FH.op(h, %{op: "create", path: "/w", headers: S.jm(["X-Idem", "caller-1"])})
      assert fd_header(calls, 0, "X-Idem") == "caller-1"
    end
  end

  test "idempotency injected keygen" do
    if has?("idempotency") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("idempotency", %{"keygen" => fn -> "K1" end})], %{server: server})
      FH.op(h, %{op: "create", path: "/w"})
      assert fd_header(calls, 0, "Idempotency-Key") == "K1"
    end
  end

  # === rbac ===

  test "rbac denies before any network call" do
    if has?("rbac") do
      {server, calls} = FH.recording_server()

      h =
        harness([fspec("rbac", %{"rules" => %{"widget.remove" => "admin"}, "permissions" => []})], %{server: server})

      res = FH.op(h, %{op: "remove", path: "/w/1"})
      assert res.error.code == "rbac_denied"
      assert S.size(calls) == 0
      assert S.getprop(track(h, "_rbac"), "denied") == 1
    end
  end

  test "rbac allows a held permission" do
    if has?("rbac") do
      h = harness([fspec("rbac", %{"rules" => %{"widget.remove" => "admin"}, "permissions" => ["admin"]})])
      assert FH.op(h, %{op: "remove", path: "/w/1"}).ok == true
      assert S.getprop(track(h, "_rbac"), "allowed") == 1
    end
  end

  test "rbac rule by op name and wildcard grant" do
    if has?("rbac") do
      h = harness([fspec("rbac", %{"rules" => %{"load" => "read"}, "permissions" => ["*"]})])
      assert FH.op(h, %{}).ok == true
    end
  end

  test "rbac no rule allows by default and deny blocks" do
    if has?("rbac") do
      allow = harness([fspec("rbac", %{"permissions" => []})])
      assert FH.op(allow, %{}).ok == true
      deny = harness([fspec("rbac", %{"deny" => true, "permissions" => []})])
      assert FH.op(deny, %{}).error.code == "rbac_denied"
    end
  end

  # === metrics ===

  test "metrics counts ok and err per op" do
    if has?("metrics") and has?("netsim") do
      h =
        harness([
          fspec("netsim", %{"failTimes" => 1, "failStatus" => 500}),
          fspec("metrics")
        ])

      FH.op(h, %{})
      FH.op(h, %{})
      FH.op(h, %{op: "list"})
      m = track(h, "_metrics")
      assert S.getprop(S.getprop(m, "total"), "count") == 3
      assert S.getprop(S.getprop(m, "total"), "ok") == 2
      assert S.getprop(S.getprop(m, "total"), "err") == 1
      assert S.getprop(S.getprop(S.getprop(m, "ops"), "widget.load"), "count") == 2
    end
  end

  test "metrics injected clock" do
    if has?("metrics") do
      h = harness([fspec("metrics", %{"now" => step_now(10)})])
      FH.op(h, %{})
      m = track(h, "_metrics")
      assert S.getprop(S.getprop(m, "total"), "count") == 1
      assert S.getprop(S.getprop(m, "total"), "totalMs") == 10
      assert S.getprop(S.getprop(m, "total"), "maxMs") == 10
    end
  end

  # === sensitive names ===
  # clean masks a value by the name of its field, and an operation or an actor
  # is no field: a name holding a sensitive word reaches the sink in full.

  test "sensitive names metrics: the sink gets the counters of each such operation" do
    if has?("metrics") do
      seen = S.jt([])
      sink_fn = fn m -> S.setprop(seen, S.size(seen), m) end
      h = harness([fspec("metrics", %{"sink" => sink_fn})])
      FH.op(h, %{entity: "api_key_scope", op: "list"})
      FH.op(h, %{entity: "token"})
      assert S.size(seen) == 2
      ops = S.getprop(S.getelem(seen, 1), "ops")
      assert S.getprop(S.getprop(ops, "api_key_scope.list"), "count") == 1
      assert S.getprop(S.getprop(ops, "token.load"), "count") == 1
      assert S.getprop(S.getprop(S.getelem(seen, 1), "total"), "count") == 2
    end
  end

  test "sensitive names cost: the sink gets each such actor and operation" do
    if has?("cost") do
      sink = S.jt([])
      sink_fn = fn r -> S.setprop(sink, S.size(sink), r) end
      h = harness([fspec("cost", %{"unit" => 1, "sink" => sink_fn})])
      FH.op(h, %{entity: "api_key_scope", op: "list", ctrl: S.jm(["actor", "token-bot"])})
      assert S.getprop(S.getelem(sink, 0), "entity") == "api_key_scope"
      assert S.getprop(S.getelem(sink, 0), "actor") == "token-bot"
      cost = track(h, "_cost")
      op = S.getprop(S.getprop(cost, "ops"), "api_key_scope.list")
      assert S.getprop(op, "calls") == 1
      assert S.getprop(op, "amount") == 1
      actor = S.getprop(S.getprop(cost, "actors"), "token-bot")
      assert S.getprop(actor, "calls") == 1
      assert S.getprop(actor, "amount") == 1
    end
  end

  # === telemetry ===

  test "telemetry keeps the last max spans" do
    if has?("telemetry") do
      for {records, kept, opts} <- @max_cases do
        exported = S.jm(["n", 0])
        exporter = fn _span -> S.setprop(exported, "n", S.getprop(exported, "n") + 1) end
        h = harness([fspec("telemetry", Map.merge(%{"exporter" => exporter}, opts))])
        for n <- 1..records, do: FH.op(h, %{entity: "w" <> Integer.to_string(n)})
        t = track(h, "_telemetry")
        assert S.getprop(exported, "n") == records
        assert S.size(S.getprop(t, "spans")) == kept
        assert S.getprop(t, "active") == 0
        assert oldest(S.getprop(t, "spans"), "name") == if(kept > 0, do: "w2.load")
      end
    end
  end

  test "telemetry opens spans and propagates trace headers" do
    if has?("telemetry") do
      {server, calls} = FH.recording_server()
      spans = S.jt([])
      exporter = fn s -> S.setprop(spans, S.size(spans), s) end
      h = harness([fspec("telemetry", %{"exporter" => exporter})], %{server: server})
      res = FH.op(h, %{})
      assert res.ok == true
      t = track(h, "_telemetry")
      assert S.size(S.getprop(t, "spans")) == 1
      assert S.size(spans) == 1
      sent = fd_headers(calls, 0)
      span0 = S.getelem(S.getprop(t, "spans"), 0)
      assert S.getprop(span0, "traceId") == S.getprop(sent, "X-Trace-Id")
      assert String.match?(S.getprop(sent, "traceparent"), ~r/^00-.+-.+-01$/)
    end
  end

  test "telemetry records a failed span on error" do
    if has?("telemetry") and has?("netsim") do
      h =
        harness([
          fspec("netsim", %{"failTimes" => 1, "failStatus" => 500}),
          fspec("telemetry")
        ])

      FH.op(h, %{})
      t = track(h, "_telemetry")
      assert S.getprop(S.getelem(S.getprop(t, "spans"), 0), "ok") == false
      assert S.getprop(t, "active") == 0
    end
  end

  test "telemetry injected idgen and clock" do
    if has?("telemetry") do
      h = harness([fspec("telemetry", %{"idgen" => fn k -> "#{k}-X" end, "now" => fn -> 5 end})])
      FH.op(h, %{})
      span = S.getelem(S.getprop(track(h, "_telemetry"), "spans"), 0)
      assert S.getprop(span, "traceId") == "trace-X"
      assert S.getprop(span, "durationMs") == 0
    end
  end

  # === debug ===

  test "debug keeps nothing at a max of zero or below" do
    if has?("debug") do
      for max <- [0, -1] do
        me = self()
        h = harness([fspec("debug", %{"max" => max, "onEntry" => fn _ -> send(me, :entry) end})])
        FH.op(h, %{})
        FH.op(h, %{op: "list"})
        assert S.size(S.getprop(track(h, "_debug"), "entries")) == 0, "max #{max}"
        assert_received :entry
        assert_received :entry
      end
    end
  end

  test "debug captures a redacted trace and honours onEntry and max" do
    if has?("debug") do
      seen = S.jt([])
      on_entry = fn e -> S.setprop(seen, S.size(seen), e) end
      h = harness([fspec("debug", %{"max" => 1, "onEntry" => on_entry})])
      FH.op(h, %{headers: S.jm(["authorization", "Bearer secret"])})
      FH.op(h, %{op: "list"})
      entries = S.getprop(track(h, "_debug"), "entries")
      assert S.size(entries) == 1
      assert S.size(seen) == 2
      # Masked by the core clean rule (clean.keys), not a feature list of its own.
      assert S.getprop(S.getprop(S.getelem(seen, 0), "headers"), "authorization") == "[redacted]"
    end
  end

  test "debug captures failures" do
    if has?("debug") and has?("netsim") do
      h =
        harness([
          fspec("netsim", %{"failTimes" => 1, "failStatus" => 500}),
          fspec("debug")
        ])

      FH.op(h, %{})
      entry = S.getelem(S.getprop(track(h, "_debug"), "entries"), 0)
      assert S.getprop(entry, "ok") == false
      assert S.getprop(entry, "status") == 500
    end
  end

  test "debug injected clock and custom redact" do
    if has?("debug") do
      h = harness([fspec("debug", %{"now" => fn -> 7 end, "redact" => ["x-secret"]})])
      FH.op(h, %{headers: S.jm(["x-secret", "hide", "x-ok", "show"])})
      entry = S.getelem(S.getprop(track(h, "_debug"), "entries"), 0)
      hdrs = S.getprop(entry, "headers")
      assert S.getprop(hdrs, "x-secret") == "[redacted]"
      assert S.getprop(hdrs, "x-ok") == "show"
    end
  end

  test "debug trace is off by default, and on records the context, spec and fetch definition" do
    if has?("debug") do
      off = harness([fspec("debug")])
      FH.op(off)
      assert S.getprop(S.getelem(S.getprop(track(off, "_debug"), "entries"), 0), "trace") == nil

      h = harness([fspec("debug", %{"trace" => true})])

      FH.op(h, %{
        op: "create",
        reqdata: S.jm(["name", "w1"]),
        query: S.jm(["q", "x"]),
        body: S.jm(["name", "w1"]),
        headers: S.jm(["authorization", "Bearer secret", "x-plain", "kept"])
      })

      trace = S.getprop(S.getelem(S.getprop(track(h, "_debug"), "entries"), 0), "trace")
      context = S.getprop(trace, "context")
      spec = S.getprop(trace, "spec")
      fetchdef = S.getprop(trace, "fetchdef")
      assert S.getprop(context, "op") == "create"
      assert S.getelem(S.getprop(context, "reqdata"), 0) == "name"
      assert S.size(S.getprop(context, "reqdata")) == 1
      assert S.getprop(spec, "method") == "POST"
      assert S.getprop(S.getprop(spec, "query"), "q") == "x"
      assert S.getprop(S.getprop(spec, "body"), "name") == "w1"
      assert S.getprop(S.getprop(spec, "headers"), "authorization") == "[redacted]"
      assert S.getprop(fetchdef, "method") == "POST"
      assert String.contains?(to_string(S.getprop(fetchdef, "url")), "q=x")
      assert S.getprop(S.getprop(fetchdef, "headers"), "x-plain") == "kept"
    end
  end

  test "debug trace keeps the size of the body sent, never a field under a sensitive name" do
    if has?("debug") do
      field = "CANARY-PW-j4k8m2n6p0"
      seen = S.jt([])
      on_entry = fn e -> S.setprop(seen, S.size(seen), e) end
      {server, calls} = FH.recording_server()
      h = harness([fspec("debug", %{"trace" => true, "onEntry" => on_entry})], %{server: server})
      data = S.jm(["name", "w1", "password", field])
      FH.op(h, %{op: "create", reqdata: data, body: data})
      sent = S.getprop(S.getprop(S.getelem(calls, 0), "fetchdef"), "body")
      assert is_binary(sent) and String.contains?(sent, field)
      entries = S.getprop(track(h, "_debug"), "entries")

      for out <- [entries, seen] do
        text = S.jsonify(out)
        assert String.contains?(text, "fetchdef")
        refute String.contains?(text, field)
      end

      fetchdef = S.getprop(S.getprop(S.getelem(entries, 0), "trace"), "fetchdef")
      assert S.getprop(fetchdef, "bodySize") == byte_size(sent)
      assert S.getprop(fetchdef, "body") == nil
    end
  end

  # === audit ===

  test "audit one record per op with sink and actor" do
    if has?("audit") and has?("netsim") do
      sink = S.jt([])
      sink_fn = fn r -> S.setprop(sink, S.size(sink), r) end

      h =
        harness([
          fspec("netsim", %{"failTimes" => 1, "failStatus" => 500}),
          fspec("audit", %{"actor" => "svc", "sink" => sink_fn, "max" => 5})
        ])

      FH.op(h, %{op: "remove", path: "/w/1"})
      FH.op(h, %{ctrl: S.jm(["actor", "per-call"])})
      recs = S.getprop(track(h, "_audit"), "records")
      assert S.size(recs) == 2
      assert S.getprop(S.getelem(recs, 0), "outcome") == "error"
      assert S.getprop(S.getelem(recs, 0), "actor") == "svc"
      assert S.getprop(S.getelem(recs, 1), "actor") == "per-call"
      assert S.getprop(S.getelem(recs, 1), "outcome") == "ok"
      assert S.size(sink) == 2
    end
  end

  test "audit default actor and injected clock" do
    if has?("audit") do
      h = harness([fspec("audit", %{"now" => fn -> 42 end})])
      FH.op(h, %{})
      rec = S.getelem(S.getprop(track(h, "_audit"), "records"), 0)
      assert S.getprop(rec, "actor") == "anonymous"
      assert S.getprop(rec, "ts") == 42
    end
  end

  test "audit keeps nothing at a max of zero or below" do
    if has?("audit") do
      for max <- [0, -1] do
        me = self()
        h = harness([fspec("audit", %{"max" => max, "sink" => fn _ -> send(me, :record) end})])
        FH.op(h, %{})
        FH.op(h, %{op: "list"})
        assert S.size(S.getprop(track(h, "_audit"), "records")) == 0, "max #{max}"
        assert_received :record
        assert_received :record
      end
    end
  end

  test "audit bounds the record list" do
    if has?("audit") do
      h = harness([fspec("audit", %{"max" => 2})])
      FH.op(h, %{})
      FH.op(h, %{})
      FH.op(h, %{})
      recs = S.getprop(track(h, "_audit"), "records")
      assert S.size(recs) == 2
      seqs = Enum.map(0..(S.size(recs) - 1), fn i -> S.getprop(S.getelem(recs, i), "seq") end)
      assert seqs == [2, 3]
    end
  end

  # === action keys ===
  # A custom action is `$action` in the request argument, and its keys name
  # it: `<entity>.<op>:<action>`, most specific first.

  defp audio, do: S.jm(["$action", "audio", "id", "e1"])
  defp record, do: S.jm(["id", "e1"])
  defp episode(h, req), do: FH.op(h, %{entity: "episode", op: "load", reqmatch: req})

  test "action-keys rbac: the record is granted and the action refused" do
    if has?("rbac") do
      {server, calls} = FH.recording_server()

      h =
        harness([fspec("rbac", %{
          "rules" => %{"episode.load" => "read", "episode.load:audio" => "audio"},
          "permissions" => ["read"]})], %{server: server})

      assert episode(h, record()).ok == true
      res = episode(h, audio())
      assert res.error.code == "rbac_denied"
      assert String.contains?(res.error.msg, "operation \"load:audio\"")
      assert S.size(calls) == 1
      assert S.getprop(S.getprop(track(h, "_rbac"), "last"), "action") == "audio"
    end
  end

  test "action-keys rbac: the action is granted and the record refused" do
    if has?("rbac") do
      h =
        harness([fspec("rbac", %{
          "rules" => %{"episode.load" => "read", "episode.load:audio" => "audio"},
          "permissions" => ["audio"]})])

      assert episode(h, record()).error.code == "rbac_denied"
      assert episode(h, audio()).ok == true
    end
  end

  test "action-keys rbac: with no action rule an action falls back to its operation" do
    if has?("rbac") do
      h = harness([fspec("rbac", %{"rules" => %{"episode.load" => "read"}, "permissions" => []})])
      assert episode(h, audio()).error.code == "rbac_denied"
    end
  end

  test "action-keys metrics: an action is counted apart from its operation" do
    if has?("metrics") do
      h = harness([fspec("metrics")])
      episode(h, record())
      episode(h, audio())
      episode(h, audio())
      m = track(h, "_metrics")
      assert S.getpath(m, "total.count") == 3
      assert S.getprop(S.getprop(S.getprop(m, "ops"), "episode.load"), "count") == 1
      assert S.getprop(S.getprop(S.getprop(m, "ops"), "episode.load:audio"), "count") == 2
    end
  end

  test "action-keys audit: a record names its action, and a plain one has none" do
    if has?("audit") do
      h = harness([fspec("audit")])
      episode(h, record())
      episode(h, audio())
      recs = S.getprop(track(h, "_audit"), "records")
      assert "action" not in S.keysof(S.getelem(recs, 0))
      assert S.getprop(S.getelem(recs, 0), "op") == "load"
      assert S.getprop(S.getelem(recs, 1), "action") == "audio"
      assert S.getprop(S.getelem(recs, 1), "op") == "load"
    end
  end

  test "action-keys cost: an action is priced and attributed apart from its operation" do
    if has?("cost") do
      sink = S.jt([])
      sink_fn = fn r -> S.setprop(sink, S.size(sink), r) end

      h =
        harness([fspec("cost", %{
          "rates" => %{"episode.load" => 1, "episode.load:audio" => 5},
          "sink" => sink_fn})])

      episode(h, record())
      episode(h, audio())
      cost = track(h, "_cost")
      ops = S.getprop(cost, "ops")
      assert S.getpath(cost, "total.amount") == 6
      assert S.getprop(S.getprop(ops, "episode.load"), "calls") == 1
      assert S.getprop(S.getprop(ops, "episode.load"), "amount") == 1
      assert S.getprop(S.getprop(ops, "episode.load:audio"), "calls") == 1
      assert S.getprop(S.getprop(ops, "episode.load:audio"), "amount") == 5
      assert "action" not in S.keysof(S.getelem(sink, 0))
      assert S.getprop(S.getelem(sink, 1), "action") == "audio"
      assert S.getprop(S.getprop(cost, "last"), "action") == "audio"
    end
  end

  # An action holding a registered secret is cleaned wherever a consumer reads
  # it; a rule still matches the raw action.
  @action_secret "ACTSECRET77"

  defp secret_options(clean \\ true, keys \\ nil) do
    ctx = ProjectName.Context.new(S.jm(["opname", "load", "ctrl", S.jm([])]),
      ProjectName.get_root_ctx(ProjectName.test()))
    cleanopts = S.jm(["active", clean, "values", H.deep([@action_secret])])
    if keys != nil, do: S.setprop(cleanopts, "keys", H.deep(keys))
    S.setprop(ctx, "options", ProjectName.Omni.at_path(S.jm(["clean", cleanopts])))
    S.setprop(ctx, "config", S.jm(["options", S.jm([])]))
    opts = ProjectName.Utility.make_options(ctx)
    %{options: opts, cleancfg: S.getprop(ctx, "cleancfg")}
  end

  defp secret_action, do: S.jm(["$action", @action_secret, "id", "e1"])

  defp keys_hold_secret(ops), do: Enum.any?(S.keysof(ops), &String.contains?(&1, @action_secret))

  test "action-keys rbac: an action holding a secret is cleaned in the record" do
    if has?("rbac") do
      opts = secret_options()

      h =
        harness([fspec("rbac", %{
          "rules" => %{("episode.load:" <> @action_secret) => "audio"},
          "permissions" => ["audio"]})], opts)

      assert episode(h, secret_action()).ok == true
      last = S.getprop(track(h, "_rbac"), "last")
      assert S.getprop(last, "action") == S.getprop(opts.cleancfg, "mask")
      assert S.getprop(last, "required") == "audio"
      assert S.getprop(track(h, "_rbac"), "allowed") == 1

      plain = harness([fspec("rbac", %{"rules" => %{"episode.load:audio" => "audio"},
        "permissions" => ["audio"]})], secret_options(false))
      assert episode(plain, audio()).ok == true
      assert S.getprop(S.getprop(track(plain, "_rbac"), "last"), "action") == "audio"
    end
  end

  test "action-keys metrics: an action holding a secret is cleaned in the bucket name" do
    if has?("metrics") do
      h = harness([fspec("metrics")], secret_options())
      episode(h, secret_action())
      episode(h, audio())
      ops = S.getprop(track(h, "_metrics"), "ops")
      assert not keys_hold_secret(ops)
      assert S.getprop(S.getprop(ops, "episode.load:audio"), "count") == 1

      off = harness([fspec("metrics")], secret_options(false))
      episode(off, secret_action())
      assert keys_hold_secret(S.getprop(track(off, "_metrics"), "ops"))
    end
  end

  test "action-keys: an action under a sensitive key name is masked in the record and bucket names" do
    if has?("rbac") and has?("metrics") and has?("cost") do
      opts = secret_options(true, ["action"])
      mask = S.getprop(opts.cleancfg, "mask")

      h =
        harness([
          fspec("rbac", %{"rules" => %{"episode.load:audio" => "audio"}, "permissions" => ["audio"]}),
          fspec("metrics"),
          fspec("cost", %{"rates" => %{"episode.load:audio" => 5}})
        ], opts)

      assert episode(h, audio()).ok == true
      assert S.getprop(S.getprop(track(h, "_rbac"), "last"), "action") == mask
      assert S.keysof(S.getprop(track(h, "_metrics"), "ops")) == ["episode.load:" <> mask]
      assert S.keysof(S.getprop(track(h, "_cost"), "ops")) == ["episode.load:" <> mask]
      assert S.getpath(track(h, "_cost"), "total.amount") == 5
    end
  end

  test "action-keys cost: an action holding a secret is cleaned in the bucket name" do
    if has?("cost") do
      rates = %{("episode.load:" <> @action_secret) => 7, "episode.load:audio" => 5}
      h = harness([fspec("cost", %{"rates" => rates})], secret_options())
      episode(h, secret_action())
      episode(h, audio())
      cost = track(h, "_cost")
      ops = S.getprop(cost, "ops")
      assert not keys_hold_secret(ops)
      assert S.getpath(cost, "total.amount") == 12
      assert S.getprop(S.getprop(ops, "episode.load:audio"), "amount") == 5
    end
  end

  # === one call, one id ===

  test "telemetry, debug and audit carry one call's context id" do
    if has?("telemetry") and has?("debug") and has?("audit") do
      h = harness([fspec("telemetry"), fspec("debug"), fspec("audit")])
      FH.op(h, %{op: "load"})
      FH.op(h, %{op: "list"})

      ids = fn recs ->
        Enum.map(0..(S.size(recs) - 1)//1, fn i ->
          S.getprop(S.getelem(recs, i), "correlationId")
        end)
      end

      calls = ids.(S.getprop(track(h, "_audit"), "records"))
      assert length(calls) == 2
      assert Enum.all?(calls, fn id -> is_binary(id) and id != "" end), inspect(calls)
      assert Enum.at(calls, 0) != Enum.at(calls, 1)
      assert ids.(S.getprop(track(h, "_telemetry"), "spans")) == calls
      assert ids.(S.getprop(track(h, "_debug"), "entries")) == calls
    end
  end

  # === clienttrack ===

  test "clienttrack stable client id unique request ids and ua" do
    if has?("clienttrack") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("clienttrack", %{"clientName" => "Acme", "clientVersion" => "2.0.0"})], %{server: server})
      FH.op(h, %{})
      FH.op(h, %{})
      assert fd_header(calls, 0, "User-Agent") == "Acme/2.0.0"
      assert fd_header(calls, 0, "X-Client-Id") == fd_header(calls, 1, "X-Client-Id")
      assert fd_header(calls, 0, "X-Request-Id") != fd_header(calls, 1, "X-Request-Id")
      assert S.getprop(track(h, "_clienttrack"), "requests") == 2
    end
  end

  test "clienttrack does not clobber a caller user agent" do
    if has?("clienttrack") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("clienttrack")], %{server: server})
      FH.op(h, %{headers: S.jm(["User-Agent", "mine"])})
      assert fd_header(calls, 0, "User-Agent") == "mine"
    end
  end

  test "clienttrack injected idgen and fixed session" do
    if has?("clienttrack") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("clienttrack", %{"sessionId" => "S1", "idgen" => fn k -> "#{k}-1" end})], %{server: server})
      FH.op(h, %{})
      assert fd_header(calls, 0, "X-Client-Id") == "S1"
      assert fd_header(calls, 0, "X-Request-Id") == "request-1"
    end
  end

  test "clienttrack lazily creates the session id" do
    if has?("clienttrack") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("clienttrack")], %{server: server})
      FH.op(h, %{})
      assert fd_header(calls, 0, "X-Client-Id") != nil
    end
  end

  # === paging ===

  # What the config says of a list's paging, the answer the list gets, the
  # requests it sends and the record it leaves. One with `answers` gets them in
  # turn, and its record is that of the last one.
  @paging_cases ~S"""
  [
    {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
      "res": {"cursor": "c1", "meta": {"after": "c2"}},
      "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
    {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
      "res": {"cursor": "c1", "meta": {"after": ""}},
      "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
      "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
      "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
      "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
    {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
      "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
      "bodies": [{"page": 1}, {"page": 2}]},
    {"name": "a more flag that wins over a cursor",
      "page": {"cursor": "body.page.end", "more": "body.page.more"},
      "res": {"has_more": true, "page": {"end": "c9", "more": false}},
      "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
    {"name": "a total", "page": {"total": "body.meta.count"},
      "res": {"meta": {"count": 240}},
      "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
    {"name": "a total the header states", "page": {"total": "body.meta.count"},
      "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
      "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
    {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
      "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
      "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
    {"name": "a route that takes a cursor", "query": ["cursor"],
      "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
    {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
      "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
    {"name": "a blank cursor",
      "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
      "urls": ["/w", "/w?cursor=c2"],
      "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
    {"name": "a blank header",
      "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
        {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
      "urls": ["/w", "/w?page=2"],
      "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
    {"name": "a cursor of 0", "query": ["cursor"],
      "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
      "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "a next page of 0",
      "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
        {"res": {}, "headers": {"x-next-page": "0"}}],
      "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
    {"name": "a next page of false",
      "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
      "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
    {"name": "more pages by their number", "query": ["page"],
      "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
        {"res": {"has_more": false}}],
      "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
      "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "more pages by their number in the body", "fields": ["page"],
      "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
      "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
      "bodies": [{"page": 1}, {"page": 2}]},
    {"name": "more pages and nothing to ask with",
      "answers": [{"res": {"has_more": true}}],
      "urls": ["/w"],
      "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
    {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
      "answers": [{"res": {"next": "/w?page=1"}}],
      "urls": ["/w?limit=5&page=1"],
      "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
    {"name": "the page number just asked for", "query": ["page"],
      "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
      "urls": ["/w?page=1", "/w?page=2"],
      "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
    {"name": "a cursor that comes back",
      "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
      "urls": ["/w", "/w?cursor=c2"],
      "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
    {"name": "a scroll until a page is empty", "query": ["cursor"],
      "page": {"cursor": "headers.x-cursor"},
      "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
        {"res": [2], "headers": {"x-cursor": "s1"}},
        {"res": [], "headers": {"x-cursor": "s1"}}],
      "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
      "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
    {"name": "an empty page with a new cursor", "query": ["cursor"],
      "page": {"cursor": "headers.x-cursor"},
      "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
      "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "a link beside the cursor just asked for", "query": ["cursor"],
      "answers": [{"res": {"next_cursor": "c2"}},
        {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
      "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
      "paging": {"cursor": null, "hasMore": false}},
    {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
      "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
      "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
    {"name": "a cursor beside an empty next cursor",
      "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
      "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "a link to another origin",
      "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
      "urls": ["/w"],
      "paging": {"next": null, "foreign": "https://other.test/w?page=2",
        "hasMore": false, "unreachable": true}},
    {"name": "a URL for the next page",
      "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
      "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
    {"name": "a path for the next page",
      "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
      "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
    {"name": "a page number where a next is a link", "options": {"next": "url"},
      "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
      "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
    {"name": "a next that is a page number", "query": ["page"],
      "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
      "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
      "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
    {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
      "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
      "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
      "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
      "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
      "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
      "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "a link inside a next",
      "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
        {"res": {"next": {"page": 4}}}],
      "urls": ["/w", "/w?after=2", "/w?after=3"],
      "paging": {"next": null, "cursor": null, "hasMore": false}},
    {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
      "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
      "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
    {"name": "a next that is a flag", "query": ["page"],
      "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
      "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
    {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
      "answers": [{"res": {"meta": {"after": true}}}],
      "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "an object where a cursor goes in the query", "query": ["cursor"],
      "answers": [{"res": {"next_cursor": {"id": 5}}}],
      "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
      "body": {"about": "x"},
      "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
        {"res": {"next_cursor": {}}}],
      "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
      "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
    {"name": "a page count", "query": ["page"],
      "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
      "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
      "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
      "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
      "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
      "bodies": [{"page": 1}, {"page": 2}]},
    {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
      "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
        {"res": {"pages": [3], "limit": 2, "total": 4}}],
      "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
    {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
      "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
        {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
      "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
    {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
      "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
      "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
    {"name": "a page size of 0", "query": ["page"],
      "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
      "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
    {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
      "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
      "urls": ["/w?page=1", "/w?page=2"],
      "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a next link whose URL holds a comma", "query": ["page"],
      "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
      "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a next page given as an object", "query": ["page"],
      "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
        {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
      "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
      "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
      "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
      "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a page count beside a link that is not next", "query": ["page"],
      "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
      "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a page count beside an empty header", "query": ["page"],
      "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
      "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a page count beside a next of null", "query": ["page"],
      "answers": [{"res": {"totalPages": 3, "next": null}}],
      "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
      "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
      "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a page count on a route that takes no page",
      "answers": [{"res": {"totalPages": 3}}],
      "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
      "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
        {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
      "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
      "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
      "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
        {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
      "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
    {"name": "a cursor under the name the model records", "query": ["marker"],
      "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
      "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
      "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
      "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
      "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
      "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
      "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
      "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
      "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
      "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "a first page an option sets over the one the model records", "query": ["page"],
      "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
      "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
    {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
      "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
      "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
    {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
      "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
      "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
      "answers": [{"res": {"next_page": 2}}, {"res": {}}],
      "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
    {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
      "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
    {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
      "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
        {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
      "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
      "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
    {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
      "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
      "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
    {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
      "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
      "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
  ]
  """

  # A point as the generated config writes it.
  defp paging_point(c) do
    if S.getprop(c, "vars") == nil do
      http_point(c)
    else
      vars = for name <- elems(S.getprop(c, "vars")), do: S.jm(["name", name])
      page = S.jm(["connpath", "data.w", "cursor", "pageInfo.endCursor", "more", "pageInfo.hasNextPage"])
      S.jm(["kind", "graphql", "method", "POST", "graphql", S.jm(["vars", S.jt(vars), "page", page])])
    end
  end

  defp http_point(c) do
    transform = S.jm(["res", "`body.items`"])
    page = S.getprop(c, "page")

    if S.ismap(page) do
      parts =
        Enum.flat_map(H.entries(page), fn {part, held} ->
          [part, if(is_binary(held), do: "`" <> held <> "`", else: held)]
        end)

      S.setprop(transform, "page", S.jm(parts))
    end

    query =
      for name <- elems(S.getprop(c, "query")), do: S.jm(["name", name, "orig", name, "kind", "query"])

    point =
      S.jm(["kind", "http", "method", "GET", "args", S.jm(["query", S.jt(query)]), "transform", transform])

    if S.getprop(c, "fields") != nil do
      S.setprop(point, "method", "POST")
      S.setprop(point, "fields", S.getprop(c, "fields"))
    end

    point
  end

  # A route that declares the number of a page.
  defp numbered, do: http_point(S.jm(["query", S.jt(["page"])]))

  defp elems(list) do
    if S.islist(list) and S.size(list) > 0,
      do: for(i <- 0..(S.size(list) - 1), do: S.getelem(list, i)),
      else: []
  end

  test "paging follows what the config says" do
    if has?("paging") do
      for c <- elems(ProjectName.Json.parse(@paging_cases)) do
        answers = if S.getprop(c, "answers") == nil, do: [c], else: elems(S.getprop(c, "answers"))
        pages = length(answers)

        {server, calls} =
          FH.recording_server(fn n, _fd ->
            answer = Enum.at(answers, min(n, pages) - 1)
            {FH.make_response(200, S.getprop(answer, "res"), S.getprop(answer, "headers")), nil}
          end)

        h = harness([fspec("paging", S.getprop(c, "options") || %{})], %{server: server})
        paging = S.jm([])

        for {path, n} <- Enum.with_index(elems(S.getprop(c, "urls"))) do
          point = paging_point(c)

          FH.op(h, %{
            op: "list",
            method: S.getprop(point, "method"),
            path: "/w",
            point: point,
            body: S.clone(S.getprop(c, "body")),
            ctrl: S.jm(["paging", paging])
          })

          assert {S.getprop(c, "name"), call_url(calls, n)} == {S.getprop(c, "name"), "http://api.test" <> path}

          if S.getprop(c, "bodies") != nil do
            sent = ProjectName.Json.parse(fd_prop(calls, n, "body"))
            assert S.stringify(sent) == S.stringify(S.getelem(S.getprop(c, "bodies"), n))
          end

          if n + 1 < pages do
            assert {S.getprop(c, "name"), n, S.getprop(paging, "hasMore")} == {S.getprop(c, "name"), n, true}
          end

          if n + 1 == pages do
            for key <- S.keysof(S.getprop(c, "paging")) do
              assert {S.getprop(c, "name"), key, S.getprop(paging, key)} ==
                       {S.getprop(c, "name"), key, S.getprop(S.getprop(c, "paging"), key)}
            end
          end
        end
      end
    end
  end

  test "paging stamps page limit and reads header signals" do
    if has?("paging") do
      {server, calls} =
        FH.recording_server(fn _n, _fd ->
          {FH.make_response(
             200,
             H.deep(%{"items" => [1, 2]}),
             H.deep(%{"x-next-page" => "2", "x-total-count" => "5", "link" => "</w?page=2>; rel=\"next\""})
           ), nil}
        end)

      h = harness([fspec("paging", %{"limit" => 2})], %{server: server})
      res = FH.op(h, %{op: "list", path: "/w", point: numbered()})
      assert String.match?(call_url(calls, 0), ~r/[?&]page=1(&|$)/)
      assert String.match?(call_url(calls, 0), ~r/[?&]limit=2(&|$)/)
      paging = S.getprop(res.result, "paging")
      assert S.getprop(paging, "nextPage") == 2
      assert S.getprop(paging, "totalCount") == 5
      assert S.getprop(paging, "next") == "/w?page=2"
      assert S.getprop(paging, "hasMore") == true
    end
  end

  test "paging body cursor and explicit cursor request" do
    if has?("paging") do
      {server, calls} =
        FH.recording_server(fn _n, _fd ->
          {FH.make_response(200, H.deep(%{"nextCursor" => "abc", "hasMore" => true})), nil}
        end)

      h = harness([fspec("paging")], %{server: server})
      res = FH.op(h, %{op: "list", path: "/w", ctrl: S.jm(["paging", S.jm(["cursor", "xyz"])])})
      assert String.match?(call_url(calls, 0), ~r/[?&]cursor=xyz(&|$)/)
      assert S.getprop(S.getprop(res.result, "paging"), "cursor") == "abc"
      assert S.getprop(S.getprop(res.result, "paging"), "hasMore") == true
    end
  end

  # The documented hasMore loop, one request per page, of an operation that takes
  # a page number and declares the servers of the point given.
  defp paging_walk(reply, options \\ %{}, point \\ nil) do
    {server, calls} = FH.recording_server(fn n, _fd -> {reply.(n), nil} end)
    h = harness([fspec("paging", options)], %{server: server})
    paging = S.jm([])
    ctrl = S.jm(["paging", paging])
    asked = numbered()
    if point, do: S.setprop(asked, "servers", S.getprop(point, "servers"))
    ask = fn -> FH.op(h, %{op: "list", path: "/w", point: asked, ctrl: ctrl}) end
    ask.()

    Enum.reduce_while(1..3, nil, fn _, _ ->
      if S.getprop(paging, "hasMore") == true and S.size(calls) < 4 do
        ask.()
        {:cont, nil}
      else
        {:halt, nil}
      end
    end)

    {for(i <- 0..(S.size(calls) - 1), do: call_url(calls, i)), paging}
  end

  test "paging body next that is not a URL is sent back as the cursor" do
    if has?("paging") do
      pages = ["c3", "c6", nil]
      {urls, paging} = paging_walk(fn n -> FH.make_response(200, H.deep(%{"next" => Enum.at(pages, n - 1)})) end)
      assert urls == ["http://api.test/w?page=1", "http://api.test/w?cursor=c3", "http://api.test/w?cursor=c6"]
      assert S.getprop(paging, "hasMore") == false
    end
  end

  test "paging body next URL is the next request" do
    if has?("paging") do
      pages = ["http://api.test/v2/w?cursor=c%2F3&limit=3", "/v2/w?cursor=c6", nil]
      {urls, paging} = paging_walk(fn n -> FH.make_response(200, H.deep(%{"next" => Enum.at(pages, n - 1)})) end)

      assert urls == [
               "http://api.test/w?page=1",
               "http://api.test/v2/w?cursor=c%2F3&limit=3",
               "http://api.test/v2/w?cursor=c6"
             ]

      assert S.getprop(paging, "hasMore") == false
    end
  end

  test "paging a query-only Link keeps the path" do
    if has?("paging") do
      links = ["</v1/items?page=2>; rel=\"next\"", "<?page=3>; rel=\"next\""]

      {urls, _paging} =
        paging_walk(fn n ->
          case Enum.at(links, n - 1) do
            nil -> FH.make_response(200, H.deep([]))
            link -> FH.make_response(200, H.deep([]), H.deep(%{"link" => link}))
          end
        end)

      assert urls == ["http://api.test/w?page=1", "http://api.test/v1/items?page=2", "http://api.test/v1/items?page=3"]
    end
  end

  test "paging a path-relative Link resolves against the request" do
    if has?("paging") do
      links = ["</v1/items?page=2>; rel=\"next\"", "<more?page=3>; rel=\"next\""]

      {urls, _paging} =
        paging_walk(fn n ->
          case Enum.at(links, n - 1) do
            nil -> FH.make_response(200, H.deep([]))
            link -> FH.make_response(200, H.deep([]), H.deep(%{"link" => link}))
          end
        end)

      assert urls == ["http://api.test/w?page=1", "http://api.test/v1/items?page=2", "http://api.test/v1/more?page=3"]
    end
  end

  test "paging Link next URL is the next request" do
    if has?("paging") do
      links = ["<http://api.test/w?after=b3>; rel=\"next\"", "</w?after=b6>; rel=\"next\""]

      {urls, paging} =
        paging_walk(fn n ->
          case Enum.at(links, n - 1) do
            nil -> FH.make_response(200, H.deep([]))
            link -> FH.make_response(200, H.deep([]), H.deep(%{"link" => link}))
          end
        end)

      assert urls == ["http://api.test/w?page=1", "http://api.test/w?after=b3", "http://api.test/w?after=b6"]
      assert S.getprop(paging, "hasMore") == false
    end
  end

  test "paging a link to another origin ends the walk" do
    if has?("paging") do
      {urls, paging} =
        paging_walk(fn _n ->
          FH.make_response(200, H.deep([]), H.deep(%{"link" => "<https://elsewhere.test/w?after=b3>; rel=\"next\""}))
        end)

      assert urls == ["http://api.test/w?page=1"]
      assert S.getprop(paging, "hasMore") == false
      assert S.getprop(paging, "foreign") == "https://elsewhere.test/w?after=b3"
    end
  end

  # A walk whose pages link to each of these in turn, then to nothing.
  defp link_walk(links, point) do
    paging_walk(fn n ->
      link = Enum.at(links, n - 1)
      FH.make_response(200, H.deep([]), link && H.deep(%{"link" => "<#{link}>; rel=\"next\""}))
    end, %{}, point)
  end

  # A point whose operation declares this server.
  defp declaring(url), do: H.deep(%{"servers" => [%{"url" => url}]})

  test "paging a link to a server the operation declares is followed there" do
    if has?("paging") do
      link = "https://files.api.test/v1/w?after=b3"
      {urls, paging} = link_walk([link], declaring("https://files.api.test/v1"))
      assert urls == ["http://api.test/w?page=1", link]
      assert S.getprop(paging, "hasMore") == false
      assert S.getprop(paging, "foreign") == nil

      {urls, paging} = link_walk([link], nil)
      assert urls == ["http://api.test/w?page=1"]
      assert S.getprop(paging, "hasMore") == false
      assert S.getprop(paging, "foreign") == link
    end
  end

  test "paging one path on two of the servers is two requests" do
    if has?("paging") do
      again = "https://files.api.test/w?page=1"
      {urls, paging} = link_walk([again, again, again], declaring("https://files.api.test"))
      assert urls == ["http://api.test/w?page=1", again]
      assert S.getprop(paging, "hasMore") == false
      assert S.getprop(paging, "unreachable") == true
    end
  end

  test "paging a path in a link from a declared server it followed stays on that server" do
    if has?("paging") do
      links = ["https://files.api.test/v1/w?after=b3", "/v1/w?after=c4"]
      {urls, paging} = link_walk(links, declaring("https://files.api.test/v1"))
      assert urls == ["http://api.test/w?page=1", hd(links), "https://files.api.test/v1/w?after=c4"]
      assert S.getprop(paging, "hasMore") == false
    end
  end

  test "paging next cursor sends a value starting with a slash as the cursor" do
    if has?("paging") do
      pages = ["/c3", nil]

      {urls, paging} =
        paging_walk(fn n -> FH.make_response(200, H.deep(%{"next" => Enum.at(pages, n - 1)})) end, %{"next" => "cursor"})

      assert urls == ["http://api.test/w?page=1", "http://api.test/w?cursor=%2Fc3"]
      assert S.getprop(paging, "hasMore") == false
    end
  end

  test "paging an empty ops list pages nothing" do
    if has?("paging") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("paging", %{"ops" => []})], %{server: server})
      FH.op(h, %{op: "list", path: "/w", point: numbered()})
      assert not String.match?(call_url(calls, 0), ~r/[?&]page=/)
    end
  end

  test "paging non-list op is not paged" do
    if has?("paging") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("paging")], %{server: server})
      res = FH.op(h, %{path: "/w/1", point: numbered()})
      assert not String.match?(call_url(calls, 0), ~r/[?&]page=/)
      assert S.getprop(res.result, "paging") == nil
    end
  end

  # === streaming ===

  test "streaming streams list items" do
    if has?("streaming") do
      clock = FH.make_clock()
      {server, _calls} = FH.recording_server(fn _n, _fd -> {FH.make_response(200, H.deep(["a", "b", "c"])), nil} end)
      h = harness([fspec("streaming", %{"chunkDelay" => 5, "sleep" => FH.clock_sleep(clock)})], %{server: server})
      res = FH.op(h, %{op: "list", path: "/w"})
      assert S.getprop(res.result, "streaming") == true
      seen = S.getprop(res.result, "stream").()
      assert seen == ["a", "b", "c"]
      assert FH.clock_time(clock) == 15
      assert S.getprop(track(h, "_streaming"), "opened") == 1
    end
  end

  test "streaming batches with chunk size" do
    if has?("streaming") do
      {server, _calls} =
        FH.recording_server(fn _n, _fd -> {FH.make_response(200, H.deep([1, 2, 3, 4, 5])), nil} end)

      h = harness([fspec("streaming", %{"chunkSize" => 2})], %{server: server})
      res = FH.op(h, %{op: "list", path: "/w"})
      assert S.getprop(res.result, "stream").() == [[1, 2], [3, 4], [5]]
    end
  end

  test "streaming keeps no stream on a failed result" do
    if has?("streaming") do
      {server, _calls} = FH.recording_server(fn _n, _fd -> {FH.make_response(503, H.deep([])), nil} end)
      h = harness([fspec("streaming")], %{server: server})
      res = FH.op(h, %{op: "list", path: "/w"})
      assert S.getprop(res.result, "stream") == nil
      assert S.getprop(res.result, "streaming") == nil
    end
  end

  test "streaming an empty list streams nothing" do
    if has?("streaming") do
      {server, _calls} = FH.recording_server(fn _n, _fd -> {FH.make_response(200, H.deep([])), nil} end)
      h = harness([fspec("streaming")], %{server: server})
      res = FH.op(h, %{op: "list", path: "/w"})
      assert S.getprop(res.result, "stream").() == []
    end
  end

  test "streaming an empty ops list streams nothing" do
    if has?("streaming") do
      h = harness([fspec("streaming", %{"ops" => []})])
      res = FH.op(h, %{op: "list", path: "/w"})
      assert S.getprop(res.result, "streaming") == nil
    end
  end

  test "streaming non-list op is not streamed" do
    if has?("streaming") do
      h = harness([fspec("streaming")])
      res = FH.op(h, %{})
      assert S.getprop(res.result, "streaming") == nil
    end
  end

  # === proxy ===

  test "proxy routes and invokes an agent factory" do
    if has?("proxy") do
      {server, calls} = FH.recording_server()
      holder = S.jm([])
      agent = fn u, _target -> S.setprop(holder, "url", u); S.jm(["a", 1]) end
      h = harness([fspec("proxy", %{"url" => "http://proxy:8080", "agent" => agent})], %{server: server})
      FH.op(h, %{})
      assert fd_prop(calls, 0, "proxy") == "http://proxy:8080"
      assert S.getprop(fd_prop(calls, 0, "dispatcher"), "a") == 1
      assert S.getprop(holder, "url") == "http://proxy:8080"
      assert S.getprop(track(h, "_proxy"), "routed") == 1
    end
  end

  test "proxy bypasses no-proxy hosts" do
    if has?("proxy") do
      {server, calls} = FH.recording_server()

      h =
        harness([fspec("proxy", %{"url" => "http://proxy:8080", "noProxy" => ["api.test"]})],
          %{server: server, base: "http://api.test"})

      FH.op(h, %{})
      assert fd_prop(calls, 0, "proxy") == nil
    end
  end

  test "proxy from env reads https proxy" do
    if has?("proxy") do
      prev = System.get_env("HTTPS_PROXY")
      System.put_env("HTTPS_PROXY", "http://env-proxy:8080")

      try do
        {server, calls} = FH.recording_server()
        h = harness([fspec("proxy", %{"fromEnv" => true})], %{server: server})
        FH.op(h, %{})
        assert fd_prop(calls, 0, "proxy") == "http://env-proxy:8080"
      after
        if prev == nil, do: System.delete_env("HTTPS_PROXY"), else: System.put_env("HTTPS_PROXY", prev)
      end
    end
  end

  test "proxy from env fills an empty option" do
    if has?("proxy") do
      vars = %{"HTTPS_PROXY" => "http://env-proxy:8080", "NO_PROXY" => "api.test"}
      prev = Map.new(vars, fn {k, _} -> {k, System.get_env(k)} end)
      System.put_env(vars)

      try do
        for {no_proxy, expected} <- [{[], nil}, {["other.test"], "http://env-proxy:8080"}] do
          {server, calls} = FH.recording_server()
          options = %{"fromEnv" => true, "url" => "", "noProxy" => no_proxy}
          h = harness([fspec("proxy", options)], %{server: server, base: "http://api.test"})
          FH.op(h, %{})
          assert fd_prop(calls, 0, "proxy") == expected
        end
      after
        System.put_env(prev)
      end
    end
  end

  test "proxy inactive or without url is a no-op" do
    if has?("proxy") do
      {server, calls} = FH.recording_server()
      h = harness([fspec("proxy", %{"active" => false})], %{server: server})
      FH.op(h, %{})
      assert fd_prop(calls, 0, "proxy") == nil

      {server2, calls2} = FH.recording_server()
      h2 = harness([fspec("proxy")], %{server: server2})
      FH.op(h2, %{})
      assert fd_prop(calls2, 0, "proxy") == nil

      {server3, calls3} = FH.recording_server()
      h3 = harness([fspec("proxy", %{"url" => "", "noProxy" => []})], %{server: server3})
      FH.op(h3, %{})
      assert fd_prop(calls3, 0, "proxy") == nil
    end
  end

  # === composition ===

  test "cache plus netsim a hit skips the simulated failure" do
    if has?("cache") and has?("netsim") do
      h =
        harness([
          fspec("netsim", %{"failEvery" => 2}),
          fspec("cache", %{"ttl" => 10000})
        ])

      assert FH.op(h, %{path: "/w"}).ok == true
      assert FH.op(h, %{path: "/w"}).ok == true
      assert S.getprop(track(h, "_netsim"), "calls") == 1
    end
  end

  # === file transfers: retry, metrics, audit, validate ===

  # A body read once: each call to `fresh` makes a new one, counted.
  defp counted_stream(counter) do
    fn ->
      :counters.add(counter, 1, 1)
      Stream.map(["str", "eam"], & &1)
    end
  end

  defp retry_run(method, fresh, reopen?, statuses, headers \\ []) do
    sent = :counters.new(1, [])

    {server, calls} =
      FH.recording_server(fn n, fd ->
        body = S.getprop(fd, "body")
        if body != nil and not is_binary(body), do: Enum.to_list(body)
        :counters.add(sent, 1, 1)
        {FH.make_response(Enum.at(statuses, n - 1, 200), S.jm(["n", n])), nil}
      end)

    h = harness([fspec("retry", %{"retries" => 3, "minDelay" => 0, "maxDelay" => 0, "jitter" => false})],
      %{server: server})

    fd = S.jm(["method", method, "headers", S.jm(headers), "body", fresh.()])
    if reopen?, do: S.setprop(fd, "reopen", fresh)
    out = S.getprop(h.utility, "fetcher").(h.rootctx, "http://api.test/x", fd)
    {out, S.size(calls)}
  end

  test "retry sends a stream again only from its reopen, on a repeatable method" do
    if has?("retry") do
      opened = :counters.new(1, [])
      {{res, nil}, n} = retry_run("PUT", counted_stream(opened), true, [503, 503, 200])
      assert S.getprop(res, "status") == 200
      assert n == 3
      assert :counters.get(opened, 1) == 3

      {{nil, err}, n} = retry_run("PUT", counted_stream(:counters.new(1, [])), false, [503])
      assert n == 1
      assert err.code == "binary_source_spent"
      assert err.msg =~ "status 503" and err.msg =~ "cannot be sent again"
      assert S.getprop(err.cause, "status") == 503

      {{res, nil}, n} = retry_run("POST", counted_stream(:counters.new(1, [])), true, [503])
      assert n == 1 and S.getprop(res, "status") == 503

      {{res, nil}, n} =
        retry_run("POST", counted_stream(:counters.new(1, [])), true, [503, 200], ["Idempotency-Key", "k1"])

      assert n == 2 and S.getprop(res, "status") == 200

      {{res, nil}, n} = retry_run("POST", fn -> "bytes" end, false, [503, 503, 200])
      assert n == 3 and S.getprop(res, "status") == 200
    end
  end

  test "retry never asks again for a download that fails inside its body" do
    if has?("retry") do
      {server, calls} =
        FH.recording_server(fn _n, _fd ->
          resp = FH.make_response(200)
          S.setprop(resp, "stream", Stream.map([1, 2], fn i -> if i == 2, do: raise("half"), else: "ab" end))
          {resp, nil}
        end)

      h = harness([fspec("retry", %{"minDelay" => 0, "jitter" => false})], %{server: server})
      fd = S.jm(["method", "GET", "headers", S.jm([]), "transfer", S.jm(["direction", "read"])])
      {res, nil} = S.getprop(h.utility, "fetcher").(h.rootctx, "http://api.test/x", fd)
      assert S.size(calls) == 1
      assert_raise RuntimeError, fn -> Enum.to_list(S.getprop(res, "stream")) end
    end
  end

  test "metrics and audit count the bytes a transfer moved, never the bytes" do
    if has?("metrics") and has?("audit") do
      h = harness([fspec("metrics"), fspec("audit")])
      tr = fn kv -> S.jm(kv) end
      audio = fn -> S.jm(["$action", "audio"]) end
      FH.op(h, %{entity: "episode", reqmatch: audio.(), ctrl: S.jm(["transfer", tr.(["slot", "audio", "direction", "read", "count", 5])])})
      FH.op(h, %{entity: "episode", reqmatch: audio.(), ctrl: S.jm(["transfer", tr.(["slot", "audio", "direction", "read", "bytes", "XYZ"])])})
      FH.op(h, %{entity: "episode", op: "update", reqdata: audio.(), body: "WXYZ",
        ctrl: S.jm(["transfer", tr.(["slot", "audio", "direction", "write"])])})
      FH.op(h, %{entity: "episode", op: "list"})

      m = track(h, "_metrics")
      assert S.getpath(m, "total.bytes.read") == 8
      assert S.getpath(m, "total.bytes.written") == 4
      ops = S.getprop(m, "ops")
      assert S.getpath(S.getprop(ops, "episode.load:audio"), "bytes.read") == 8
      assert S.getpath(S.getprop(ops, "episode.load:audio"), "bytes.written") == 0
      assert S.getprop(S.getprop(ops, "episode.list"), "bytes") == nil

      recs = S.getprop(track(h, "_audit"), "records")
      got =
        Enum.map(0..(S.size(recs) - 1), fn i ->
          r = S.getelem(recs, i)
          [S.getprop(r, "op"), S.getprop(r, "slot"), S.getprop(r, "bytes")]
        end)

      assert got == [["load", "audio", 5], ["load", "audio", 3], ["update", "audio", 4], ["list", nil, nil]]
      refute S.jsonify(m) =~ "XYZ"
      refute S.jsonify(recs) =~ "XYZ"
    end
  end

  # The validate feature's PreSpec, given what the lift left: a spec where
  # `audio` is a string, as the model types a binary field.
  defp validate_lifted(sources, opts \\ %{}, reqdata \\ ["title", "t"]) do
    seen = :counters.new(1, [])
    invalid = fn rec -> if S.jsonify(rec) =~ "SECRETAUDIO", do: :counters.add(seen, 1, 1) end
    h = harness([fspec("validate", Map.merge(%{"onInvalid" => invalid}, opts))])
    f = FH.feature(h, "validate")
    open = <<96>> <> "$OPEN" <> <<96>>
    str = <<96>> <> "$STRING" <> <<96>>
    S.setprop(f, "spec", S.jm(["episode", S.jm(["op", S.jm(["create", S.jm([open, true, "title", str, "audio", str])])])]))

    ctx = S.jm(["op", S.jm(["name", "create", "entity", "episode"]), "entity", S.jm(["_name", "episode"]),
      "reqdata", S.jm(reqdata), "data", S.jm([]), "sources", sources,
      "utility", h.utility, "out", S.jm([])])

    S.getprop(f, "PreSpec").(ctx)
    {S.getprop(S.getprop(ctx, "out"), "spec"), :counters.get(seen, 1)}
  end

  test "validate checks a lifted binary field as file content, and describes it" do
    if has?("validate") do
      src = ProjectName.Binary.bytes("SECRETAUDIO")
      assert {nil, 0} == validate_lifted(%{"audio" => src})
      assert {nil, 0} == validate_lifted(%{"audio" => src}, %{"strict" => true})
      assert {nil, 0} == validate_lifted(%{"audio" => [src, "SECRETAUDIO", "text"]})

      {err, leaked} = validate_lifted(%{"audio" => 7})
      assert err.code == "validate_failed"
      assert err.msg =~ "audio to be file content"
      assert leaked == 0

      {err, _} = validate_lifted(%{})
      assert err.code == "validate_failed"
      assert err.msg =~ "audio"
    end
  end

  test "validate tells its callback of a wrong file, once and masked" do
    if has?("validate") do
      for mode <- ["throw", "report"], {title, count} <- [{"t", 1}, {5, 2}] do
        me = self()
        told = fn rec -> send(me, {:told, S.jsonify(rec), S.size(S.getprop(rec, "errs")),
          S.getelem(S.getprop(rec, "errs"), 0), S.getprop(S.getprop(rec, "data"), "password")}) end
        {err, _} = validate_lifted(%{"audio" => 7}, %{"mode" => mode, "onInvalid" => told},
          ["title", title, "password", "hunter22"])
        assert (mode == "report") == (err == nil)
        assert_received {:told, text, ^count, first, "[redacted]"}
        assert first =~ "audio to be file content"
        refute text =~ "hunter22"
        refute_received {:told, _, _, _, _}
      end
    end
  end

  test "validate holds an action to what its own route takes" do
    if has?("validate") do
      h = harness([fspec("validate", %{})])
      f = FH.feature(h, "validate")
      plain = S.jm(["`$OPEN`", true, "title", "`$STRING`"])
      publish = S.jm(["title", "`$ANY`", "shelf", "`$STRING`"])

      S.setprop(f, "spec", S.jm(["episode", S.jm(["op", S.jm(["create", plain]),
        "action", S.jm(["create", S.jm(["publish", publish])])])]))

      for {action, given, lacks} <- [{"publish", "shelf", nil}, {"publish", "title", "shelf"},
                                     {nil, "shelf", "title"}, {"copy", "title", nil}] do
        point = if action, do: S.jm(["select", S.jm(["$action", action])]), else: S.jm([])

        ctx = S.jm(["op", S.jm(["name", "create", "entity", "episode"]), "entity", S.jm(["_name", "episode"]),
          "reqdata", S.jm([given, "a"]), "data", S.jm([]), "point", point,
          "utility", h.utility, "out", S.jm([])])

        S.getprop(f, "PreSpec").(ctx)
        err = S.getprop(S.getprop(ctx, "out"), "spec")
        assert (lacks == nil) == (err == nil)
        assert lacks == nil or err.msg =~ "field #{lacks}"
      end
    end
  end

  test "the lift refuses a source in a field the operation does not declare binary" do
    point = S.jm(["body", S.jm(["kind", "multipart", "fields",
      S.jt([S.jm(["name", "audio", "binary", true]), S.jm(["name", "title"])])])])

    ctx = S.jm(["point", point, "reqdata", S.jm(["title", ProjectName.Binary.bytes("x"), "audio", "a"]),
      "reqmatch", S.jm([]), "out", S.jm([])])

    err = ProjectName.Binary.lift_sources(ctx)
    assert err.code == "binary_source_refused"
    assert err.msg =~ "title"
  end

  # === test feature: the byte store ===

  @doc_point %{"parts" => ["doc", "{id}", "file"], "select" => %{"$action" => "file"}}

  defp store do
    h =
      harness([
        fspec("test", %{
          "entity" => %{"doc" => %{"d1" => %{"title" => "t"}}},
          "binary" => %{"doc" => %{"d1" => %{"file" => %{"data" => "0123456789", "type" => "text/plain"}}}}
        })
      ])

    {h, FH.feature(h, "test")}
  end

  # One request to the mock transport, as an operation on a slot point sends it.
  defp slot_call(h, way, headers, opts \\ []) do
    {opname, side} = if way == "read", do: {"load", "response"}, else: {"update", "body"}
    point =
      H.deep(Map.merge(@doc_point, %{side => %{"kind" => "raw", "binary" => true},
        "select" => %{"$action" => Keyword.get(opts, :slot, "file")}}))
    explain = Keyword.get(opts, :explain)

    ctx =
      S.jm(["client", h.client, "utility", h.utility, "out", S.jm([]), "point", point,
        "op", S.jm(["name", opname, "entity", "doc", "alias", nil]), "entity", S.jm(["_name", "doc"]),
        "spec", S.jm(["params", S.jm(["id", Keyword.get(opts, :id, "d1")])]),
        "reqmatch", S.jm(["id", Keyword.get(opts, :id, "d1")]),
        "ctrl", S.jm(["explain", explain])])

    fd = S.jm(["method", if(way == "read", do: "GET", else: "PUT"), "headers", H.deep(headers),
      "body", Keyword.get(opts, :body)])

    {res, nil} = S.getprop(h.utility, "fetcher").(ctx, "http://api.test/doc/d1/file", fd)
    stream = S.getprop(res, "stream")
    {S.getprop(res, "status"), S.getprop(res, "headers"), if(stream, do: IO.iodata_to_binary(Enum.to_list(stream)))}
  end

  defp etag_of(data), do: "\"" <> Base.encode16(binary_part(:crypto.hash(:sha256, data), 0, 16), case: :lower) <> "\""

  test "test mock keeps a slot's bytes apart and answers ranges and conditions" do
    if has?("test") do
      {h, f} = store()
      etag = etag_of("0123456789")
      get = fn headers -> slot_call(h, "read", headers) end

      {200, hs, "0123456789"} = get.(%{})
      assert S.getprop(hs, "content-length") == "10"
      assert S.getprop(hs, "accept-ranges") == "bytes"
      assert S.getprop(hs, "etag") == etag and byte_size(etag) == 34
      assert S.getprop(hs, "repr-digest") == "sha-256=:" <> Base.encode64(:crypto.hash(:sha256, "0123456789")) <> ":"

      for {range, body, cr} <- [{"bytes=2-4", "234", "bytes 2-4/10"}, {"bytes=7-", "789", "bytes 7-9/10"},
            {"bytes=-3", "789", "bytes 7-9/10"}, {"bytes=8-20", "89", "bytes 8-9/10"},
            {"bytes=-20", "0123456789", "bytes 0-9/10"}] do
        {206, hs, ^body} = get.(%{"range" => range})
        assert S.getprop(hs, "content-range") == cr
        assert S.getprop(hs, "content-length") == Integer.to_string(byte_size(body))
      end

      for range <- ["bytes=10-", "bytes=-0"] do
        {416, hs, nil} = get.(%{"range" => range})
        assert S.getprop(hs, "content-range") == "bytes */10"
      end

      for range <- ["bytes=4-2", "bytes=0-1,4-5"], do: {200, _, "0123456789"} = get.(%{"range" => range})

      for inm <- [etag, "\"other\", W/" <> etag] do
        {304, hs, nil} = get.(%{"if-none-match" => inm})
        assert S.keysof(hs) == ["etag"]
      end

      {200, _, _} = get.(%{"if-none-match" => "\"other\""})
      {412, _, _} = get.(%{"if-match" => "\"other\""})
      {200, _, _} = get.(%{"if-match" => etag})
      {412, _, _} = get.(%{"if-match" => "W/" <> etag})
      {200, _, "0123456789"} = get.(%{"range" => "bytes=0-0", "if-range" => "\"other\""})
      {206, _, "0"} = get.(%{"range" => "bytes=0-0", "if-range" => etag})

      put = fn headers, body -> slot_call(h, "write", headers, body: body) end
      {412, _, _} = put.(%{"if-match" => "\"other\""}, "x")
      {412, _, _} = put.(%{"if-none-match" => "*"}, "x")
      {400, _, _} = put.(%{"repr-digest" => "sha-256=:AAAA:"}, "x")

      {200, hs, nil} = put.(%{"content-type" => "image/png", "if-match" => etag}, <<0, 255, 1>>)
      assert S.getprop(hs, "etag") == etag_of(<<0, 255, 1>>)
      {200, hs, <<0, 255, 1>>} = get.(%{})
      assert S.getprop(hs, "content-type") == "image/png"
      assert S.getprop(hs, "etag") != etag

      dg = "sha-256=:" <> Base.encode64(:crypto.hash(:sha256, "abc")) <> ":"
      {200, _, _} = put.(%{"repr-digest" => dg}, Stream.map(["a", "bc"], & &1))
      {200, _, "abc"} = get.(%{})

      {404, _, nil} = slot_call(h, "read", %{}, slot: "never")
      {404, _, nil} = slot_call(h, "read", %{"if-match" => "*"}, slot: "never")
      {404, _, _} = slot_call(h, "write", %{}, id: "d2", body: "x")

      explain = S.jm([])
      slot_call(h, "read", %{}, explain: explain)
      assert S.keysof(S.getpath(explain, "test.slot")) == ["etag", "size", "type"]
      assert S.keysof(S.getpath(S.getprop(f, "slots").(), "doc.d1.file")) == ["etag", "size", "type"]
      refute S.jsonify(S.getprop(f, "slots").()) =~ "abc"
      refute S.jsonify(explain) =~ "abc"
    end
  end

  # === the origins of the API ===

  test "origin cost, ratelimit and cache leave a bare request out of what they count" do
    if has?("cost") and has?("ratelimit") and has?("cache") do
      # Prices itself, and notes each request as bare or the API's.
      test = self()

      server = fn _ctx, _url, fd ->
        send(test, {:sent, if(Origin.bare?(fd), do: "bare", else: "api")})
        {FH.make_response(200, S.jm([]), S.jm(["x-cost", "5"])), nil}
      end

      clock = FH.make_clock()
      bucket = %{"rate" => 1, "burst" => 3, "now" => FH.clock_now(clock), "sleep" => FH.clock_sleep(clock)}

      h =
        harness([fspec("cost", %{"header" => "x-cost"}), fspec("ratelimit", bucket), fspec("cache", %{"ttl" => 10_000})],
          %{server: server})

      for _ <- 1..2 do
        ctx = Context.new(S.jm(["opname", "load"]), h.rootctx)
        {res, nil} = Fetcher.bare_request(ctx, "https://files.test/file", S.jm(["method", "GET"]))
        assert S.getprop(res, "status") == 200
        assert_received {:sent, "bare"}
      end

      cost = track(h, "_cost")
      assert S.getpath(cost, "total.attempts") == 0
      assert S.getprop(cost, "last") == nil
      assert track(h, "_cache") == nil

      FH.op(h, %{path: "/w/1"})
      assert S.getpath(cost, "last.source") == "header"
      FH.op(h, %{path: "/w/1"})
      assert_received {:sent, "api"}
      refute_received {:sent, _}
      assert S.getpath(cost, "total.attempts") == 1
      assert {S.getprop(track(h, "_cache"), "miss"), S.getprop(track(h, "_cache"), "hit")} == {1, 1}

      # The bucket holds three, so what is left of it shows what was taken.
      for n <- 2..3, do: FH.op(h, %{path: "/w/#{n}"})
      assert track(h, "_ratelimit") == nil
      FH.op(h, %{path: "/w/4"})
      assert S.getprop(track(h, "_ratelimit"), "throttled") == 1
    end
  end

  # Prices itself, and names the URL that gave it, as this SDK's transport does,
  # where the case has one.
  defp priced(answered) do
    fn _ctx, _url, _fd ->
      res = FH.make_response(200, S.jm([]), S.jm(["x-cost", "5"]))
      if answered, do: S.setprop(res, "url", answered)
      {res, nil}
    end
  end

  defp pricing, do: fspec("cost", %{"header" => "x-cost", "unit" => 1})

  # The source of the price of a load on this point.
  defp priced_by(h, point) do
    assert FH.op(h, %{path: "/planet/p01", point: point}).ok
    S.getpath(track(h, "_cost"), "last.source")
  end

  test "origin cost reads a price only from an answer on the API's origins" do
    if has?("cost") do
      for {answered, point, source} <- [
            {"https://files.test/landed", declaring("https://files.test/v1"), "header"},
            {"https://elsewhere.test/landed", declaring("https://files.test/v1"), "unit"},
            {"https://files.test/landed", nil, "unit"}
          ],
          do: assert(priced_by(harness([pricing()], %{server: priced(answered)}), point) == source, answered)
    end
  end

  test "origin cost reads a price from an answer that names no origin" do
    if has?("cost") do
      # A transport given a relative URL, which its answer does not name either.
      for base <- ["", "http://api.test"],
          do: assert(priced_by(%{harness([pricing()], %{server: priced(nil), base: base}) | base: ""}, nil) == "header")
    end
  end

  test "origin cost behind the cache reads no price from another origin's answer" do
    if has?("cache") and has?("cost") do
      server = priced("https://elsewhere.test/landed")
      h = harness([fspec("cache", %{"ttl" => 10_000}), pricing()], %{server: server})
      for round <- ["stored", "replayed"], do: assert(priced_by(h, declaring("https://files.test/v1")) == "unit", round)
      assert {S.getprop(track(h, "_cache"), "miss"), S.getprop(track(h, "_cache"), "hit")} == {1, 1}
    end
  end
end
