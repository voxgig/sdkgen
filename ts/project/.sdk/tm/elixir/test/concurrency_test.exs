# ProjectName SDK concurrency test
#
# Requests in flight at once on one client, each in its own process, register
# and clean secrets through the one registry the client holds, and update the
# one record each of the client's features keeps. Those that need an access token
# share one refresh of it.

defmodule ProjectName.ConcurrencyTest do
  use ExUnit.Case

  alias ProjectName.{Feature, Utility}
  alias Voxgig.Struct, as: S

  @rounds 3
  @feature_rounds 20
  @abandoned_rounds 10
  @signing_rounds 20
  @refresh_ms 300
  @token_ms 20
  @stagger_ms 5
  @width 8
  @added 16
  @masked "a [redacted] b [redacted] c"

  # Runs body in @width processes, released once every one is waiting, and
  # returns what they raised.
  defp at_once(body) do
    parent = self()
    waiting = :counters.new(1, [:atomics])

    tasks =
      for n <- 0..(@width - 1) do
        Task.async(fn ->
          :counters.add(waiting, 1, 1)
          send(parent, {:ready, self()})

          receive do
            :go -> :ok
          end

          seen = :counters.get(waiting, 1)

          try do
            body.(n)
            {seen, nil}
          rescue
            err -> {seen, err}
          end
        end)
      end

    ready =
      for _ <- tasks do
        receive do
          {:ready, pid} -> pid
        end
      end

    Enum.each(ready, &send(&1, :go))
    outcomes = Task.await_many(tasks, :infinity)

    for {seen, _} <- outcomes do
      assert @width == seen, "a process was released with #{seen} of #{@width} waiting"
    end

    for {_, err} <- outcomes, nil != err, do: err
  end

  # A project may start these for every client: a cache would answer some of
  # these requests, and a rate limit would hold them.
  defp bare(more \\ []) do
    S.jm(["cache", S.jm(["active", false]), "ratelimit", S.jm(["active", false])] ++ more)
  end

  # A live client whose transport answers at once.
  defp live_client do
    fetch = fn _url, _fetchdef ->
      {S.jm([
         "status", 200,
         "statusText", "OK",
         "headers", S.jm([]),
         "json", fn -> S.jm(["ok", true]) end
       ]), nil}
    end

    ProjectName.new(
      ProjectName.Omni.at_path(
        S.jm([
          "auth", ProjectName.Omni.auth_off(),
          "base", "http://concurrency.test/api",
          "allow", S.jm(["op", S.jt(["direct"])]),
          "feature", bare(),
          "system", S.jm(["fetch", fetch])
        ])
      )
    )
  end

  defp register_secrets(root, round, n, registering) do
    try do
      for k <- 1..@added, do: Utility.clean_add(root, "ADDED-SECRET-#{round}-#{n}-#{k}")
    after
      :counters.sub(registering, 1, 1)
    end
  end

  defp assert_every_secret_masked(root, round) do
    for n <- 0..(div(@width, 2) - 1), k <- 1..@added do
      added = "ADDED-SECRET-#{round}-#{n}-#{k}"

      assert "[redacted]" == Utility.clean(root, added),
             "round #{round}: #{added} was registered but not masked"
    end
  end

  # A cleaner pauses between passes, so the registrars contend with each other.
  defp clean_while(root, text, registering) do
    if 0 < :counters.get(registering, 1) do
      got = Utility.clean(root, text)

      if @masked != got do
        raise "cleaned to: " <> inspect(got)
      end

      Process.sleep(1)
      clean_while(root, text, registering)
    end
  end

  # Secrets registered in some processes while others clean: every clean masks
  # what was registered before it, the longer secret whole, and no
  # registration is lost.
  test "concurrent registration keeps every secret masked" do
    for round <- 1..@rounds do
      client = ProjectName.test()
      root = ProjectName.get_root_ctx(client)
      inner = "INNER-SECRET-#{round}"
      Utility.clean_add(root, inner)
      Utility.clean_add(root, "OUTER-#{inner}-TAIL")
      text = "a #{inner} b OUTER-#{inner}-TAIL c"
      assert @masked == Utility.clean(root, text)

      registering = :counters.new(1, [:atomics])
      :counters.put(registering, 1, div(@width, 2))

      raised =
        at_once(fn n ->
          if n < div(@width, 2) do
            register_secrets(root, round, n, registering)
          else
            clean_while(root, text, registering)
          end
        end)

      assert [] == raised, "round #{round} raised: #{inspect(raised)}"
      assert_every_secret_masked(root, round)
    end
  end

  defp request_while(client, n, registering) do
    if 0 < :counters.get(registering, 1) do
      res = ProjectName.direct(client, S.jm(["path", "p#{n}"]))

      if true != S.getprop(res, "ok") do
        raise "a request failed: " <> inspect(S.getprop(res, "err"))
      end

      request_while(client, n, registering)
    end
  end

  # Requests on one client while secrets register on it: each request reads
  # the registry its client's context holds.
  test "concurrent requests survive registration" do
    for round <- 1..@rounds do
      client = live_client()
      root = ProjectName.get_root_ctx(client)
      registering = :counters.new(1, [:atomics])
      :counters.put(registering, 1, div(@width, 2))

      raised =
        at_once(fn n ->
          if n < div(@width, 2) do
            register_secrets(root, round, n, registering)
          else
            request_while(client, n, registering)
          end
        end)

      assert [] == raised, "round #{round} raised: #{inspect(raised)}"
      assert_every_secret_masked(root, round)
    end
  end

  # What a feature's requests need beside active: its options, the transport's
  # answer (:fail with a 503, :slow after the deadline), the figure in its
  # record that counts each request once, and the option a record is sunk to.
  defp feature_run(name) do
    case name do
      "audit" -> %{count: ["_audit", "records"], sink: "sink"}
      "clienttrack" -> %{count: ["_clienttrack", "requests"]}
      "cost" -> %{count: ["_cost", "total", "calls"], sink: "sink"}
      "idempotency" -> %{options: ["methods", S.jt(["GET", "POST"])], count: ["_idempotency", "issued"]}
      "log" -> %{options: ["logger", fn _record -> nil end]}
      "metrics" -> %{count: ["_metrics", "total", "count"]}
      "netsim" -> %{count: ["_netsim", "calls"]}
      "proxy" -> %{options: ["url", "http://proxy.concurrency.test:3128"], count: ["_proxy", "routed"]}
      "ratelimit" -> %{options: ["rate", 1_000_000]}
      "rbac" -> %{options: ["rules", S.jm(["*", "read"]), "permissions", S.jt(["read"])], count: ["_rbac", "allowed"]}
      "retry" -> %{options: ["count", 1, "delay", S.jm(["min", 0, "max", 0])], answer: :fail, count: ["_retry", "attempts"]}
      "streaming" -> %{count: ["_streaming", "opened"]}
      "telemetry" -> %{count: ["_telemetry", "spans"]}
      "timeout" -> %{options: ["ms", 1], answer: :slow, count: ["_timeout", "count"]}
      _ -> %{}
    end
  end

  # A list of one record, or as answer says.
  defp feature_fetch(answer) do
    fn _url, _fetchdef ->
      if :slow == answer, do: Process.sleep(50)
      {status, text} = if :fail == answer, do: {503, "Service Unavailable"}, else: {200, "OK"}

      {S.jm([
         "status", status,
         "statusText", text,
         "headers", S.jm(["content-type", "application/json"]),
         "json", fn -> S.jt([S.jm(["id", "c1"])]) end
       ]), nil}
    end
  end

  # A live client with the named feature active under options, or with none.
  defp feature_client(name, options, answer) do
    ProjectName.new(
      ProjectName.Omni.at_path(
        S.jm([
          "auth", ProjectName.Omni.auth_off(),
          "base", "http://concurrency.test/api",
          "system", S.jm(["fetch", feature_fetch(answer)]),
          "feature", bare(if(nil == name, do: [], else: [name, options]))
        ])
      )
    )
  end

  # A list of the named entity on a client: nil, or what failed.
  defp list_on(client, entname) do
    ent = ProjectName.Omni.entity(client, entname)
    res = S.getprop(ent, "_module").list(ent, nil, nil)
    if S.islist(res), do: nil, else: res
  rescue
    err -> err
  end

  # The first of the SDK's entities whose list succeeds, or nil.
  defp first_lister, do: first_lister(feature_client(nil, nil, nil))

  # The first of the SDK's entities whose list succeeds on probe, or nil.
  defp first_lister(probe) do
    S.keysof(S.getprop(ProjectName.Config.shared_config(), "entity"))
    |> Enum.find(&(ProjectName.Omni.entity(probe, &1) != nil and nil == list_on(probe, &1)))
  end

  # The figure at path in the client's record of a feature: a count, or the
  # length of a list.
  defp recorded(client, path) do
    v = Enum.reduce(path, client, &S.getprop(&2, &1))
    if S.islist(v), do: S.size(v), else: v
  end

  # Rounds of lists at once on one client with the feature active; false where
  # the client refuses the feature's options.
  defp feature_requests(name, run) do
    {:ok, sunk} = Agent.start_link(fn -> [] end)
    options = S.jm(["active", true] ++ Map.get(run, :options, []))

    if nil != run[:sink],
      do: S.setprop(options, run.sink, fn record -> Agent.update(sunk, &[S.getprop(record, "seq") | &1]) end)

    client =
      try do
        feature_client(name, options, run[:answer])
      rescue
        err ->
          IO.puts("features: the client refuses #{name}: #{Exception.message(err)}")
          nil
      end

    # A feature can refuse a request by its shape, as validate refuses a list
    # missing a required parameter: list an entity it accepts. The limit of a
    # slow run is left out, as a busy machine passes it.
    probed = if :slow == run[:answer], do: [], else: Map.get(run, :options, [])

    accepted =
      if nil != client,
        do: first_lister(feature_client(name, S.jm(["active", true] ++ probed), nil))

    if nil != client and nil == accepted,
      do: IO.puts("features: no entity lists with #{name} active")

    if nil != accepted do
      total = @feature_rounds * @width

      raised =
        Enum.flat_map(1..@feature_rounds, fn _ ->
          at_once(fn _n ->
            failed = list_on(client, accepted)
            if nil != failed, do: raise("a list failed: " <> inspect(failed))
          end)
        end)

      if nil == run[:answer] do
        assert [] == raised, "#{length(raised)} of #{total} requests failed: #{inspect(hd(raised ++ [nil]))}"
      else
        assert total == length(raised),
               "#{total - length(raised)} of #{total} requests succeeded against a #{run.answer} transport"
      end

      if nil != run[:count] do
        got = recorded(client, run.count)
        assert total == got, "#{Enum.join(tl(run.count), ".")} is #{got} after #{total} requests"
      end

      if nil != run[:sink] do
        seqs = Agent.get(sunk, & &1)
        distinct = length(Enum.uniq(seqs))
        assert total == distinct, "#{length(seqs)} records carry #{distinct} distinct sequence numbers"
      end
    end

    Agent.stop(sunk)
    nil != accepted
  end

  # Requests at once on one client with each of the SDK's features active: what
  # a feature keeps for the client is shared by every request, and counts each
  # request once.
  @tag timeout: 600_000
  test "concurrent requests count once in each feature's record" do
    case first_lister() do
      nil ->
        IO.puts("features: skipped, no entity of this SDK lists")

      _ ->
        names =
          S.keysof(S.getprop(ProjectName.Config.shared_config(), "feature"))
          |> Enum.reject(&("test" == &1))

        outcomes =
          for name <- names do
            try do
              if feature_requests(name, feature_run(name)), do: :ran, else: :skipped
            rescue
              err in ExUnit.AssertionError -> {:failed, name <> ": " <> err.message}
            end
          end

        IO.puts("features: ran #{Enum.count(outcomes, &(:ran == &1))} of #{length(names)}")
        failed = for {:failed, message} <- outcomes, do: message
        assert [] == failed, Enum.join(failed, "; ")
    end
  end

  # What a transport writes on a call.
  defp written(ctx), do: [S.getprop(ctx, "out"), S.getprop(S.getprop(ctx, "ctrl"), "explain")]

  # A feature between timeout and cost. An attempt writes on its call through
  # it, as a wrapper does; its caller, which comes to PreResponse once it has an
  # answer or has given up, reports how much of that its call holds.
  defp held_feature(test) do
    held = Feature.base("held")

    Feature.install(held, "init", fn ctx, _options ->
      utility = S.getprop(ctx, "utility")
      inner = S.getprop(utility, "fetcher")

      S.setprop(utility, "fetcher", fn ctx, url, fetchdef ->
        answer = inner.(ctx, url, fetchdef)
        for live <- written(ctx), do: S.setprop(live, "x-held", true)
        answer
      end)
    end)

    Feature.install(held, "PreResponse", fn ctx ->
      send(test, {:marks, Enum.count(written(ctx), &(true == S.getprop(&1, "x-held")))})
    end)

    held
  end

  # An entity that lists, on an SDK that takes a feature of the test's own and
  # these options; nil, saying why, where there is none.
  defp held_lister(name, options) do
    table = ProjectName.Schema.option()
    lacking = Enum.find(["extend" | options], &(nil == table[&1] or nil != table[&1]["retired"]))
    entname = if nil == lacking, do: first_lister()

    if nil == entname do
      why = if nil == lacking, do: "no entity of this SDK lists", else: "this SDK takes no #{lacking} option"
      IO.puts("#{name}: skipped, #{why}")
    end

    entname
  end

  # Lists once on a new client whose transport reports each attempt it is sent
  # and, where hold, answers none. Returns the client, the marks its caller
  # reported, and the attempt's process: nil where none was sent. A project may
  # start retry, which would send another.
  defp held_list(entname, ms, hold, cost) do
    test = self()

    fetch = fn url, fetchdef ->
      send(test, {:sent, self()})
      if hold, do: Process.sleep(:infinity)
      feature_fetch(nil).(url, fetchdef)
    end

    features =
      if(cost, do: [S.jm(["name", "cost", "active", true, "unit", 1])], else: []) ++
        [
          S.jm(["name", "held", "active", true]),
          S.jm(["name", "timeout", "active", true, "ms", ms]),
          S.jm(["name", "retry", "active", false])
        ]

    client =
      ProjectName.new(
        ProjectName.Omni.at_path(
          S.jm([
            "auth", ProjectName.Omni.auth_off(),
            "base", "http://concurrency.test/api",
            "system", S.jm(["fetch", fetch]),
            "feature", S.jt(features),
            "extend", S.jt([held_feature(test)])
          ])
        )
      )

    ent = ProjectName.Omni.entity(client, entname)
    S.getprop(ent, "_module").list(ent, nil, S.jm(["explain", S.jm([]), "throw", false]))
    assert_received {:marks, marks}

    receive do
      {:sent, attempt} -> {client, marks, attempt}
    after
      0 -> {client, marks, nil}
    end
  end

  # Lists with a deadline that ends an attempt already sent: one too short for
  # that is doubled.
  defp abandon(entname, cost, ms \\ 5) do
    {client, marks, attempt} = held_list(entname, ms, true, cost)

    if nil == attempt do
      abandon(entname, cost, 2 * ms)
    else
      refute Process.alive?(attempt), "an attempt past its deadline runs on"
      assert 1 == recorded(client, ["_timeout", "count"])
      {client, marks}
    end
  end

  # An attempt runs in a process of its own, which has ended when the caller of
  # one past its deadline goes on, so nothing it writes reaches that caller.
  # What an attempt taken in time wrote does.
  test "concurrent: an abandoned attempt leaves its call alone" do
    entname = held_lister("timeout", ["feature.timeout.ms"])

    if nil != entname do
      seen = Enum.sum(for _ <- 1..@abandoned_rounds, do: elem(abandon(entname, false), 1))
      IO.puts("timeout: #{@abandoned_rounds} abandoned attempt(s), #{seen} write(s) seen by the caller")
      assert 0 == seen

      {_client, marks, _attempt} = held_list(entname, 60_000, false, false)
      assert 2 == marks, "the caller sees #{marks} of the 2 writes of an attempt taken in time"
    end
  end

  # The attempts the client's cost feature charged, at a price of 1 each: those
  # filed under an operation, and those under _.direct.
  defp charged_attempts(client) do
    ops = S.getprop(S.getprop(client, "_cost"), "ops")
    {direct, own} = Enum.split_with(S.keysof(ops), &("_.direct" == &1))
    amount = fn keys -> Enum.sum(for key <- keys, do: S.getprop(S.getprop(ops, key), "amount")) end
    {amount.(own), amount.(direct)}
  end

  # cost files an attempt the deadline gave up on once, under the operation
  # that sent it.
  test "concurrent: an abandoned attempt is charged to its operation" do
    entname = held_lister("cost", ["feature.timeout.ms", "feature.cost.unit"])

    if nil != entname do
      filed =
        for _ <- 1..@abandoned_rounds do
          {client, _marks} = abandon(entname, true)
          assert 1 == recorded(client, ["_cost", "total", "calls"])
          charged_attempts(client)
        end

      charged = Enum.sum(Enum.map(filed, &elem(&1, 0)))
      direct = Enum.sum(Enum.map(filed, &elem(&1, 1)))

      IO.puts("cost: #{@abandoned_rounds} timed out request(s) charged #{charged} attempt(s) " <>
                "to their operation, #{direct} to _.direct")

      assert {@abandoned_rounds, 0} == {charged, direct}
    end
  end

  # The name of the SDK's hmac scheme, or nil.
  defp hmac_scheme do
    schemes = S.getprop(ProjectName.Config.shared_config(), "schemes")
    n = if S.islist(schemes), do: S.size(schemes), else: 0

    Enum.find_value(0..(n - 1)//1, fn i ->
      scheme = S.getelem(schemes, i)
      if "hmac" == S.getprop(scheme, "kind"), do: S.getprop(scheme, "name")
    end)
  end

  # Answers a token request with a new access token and an API request with a
  # list of one record, counting each. While failing is set, a token request
  # takes the moment a token endpoint takes and is answered 503.
  defp signing_fetch(refreshed, sent, failing \\ nil) do
    fn url, _fetchdef ->
      {status, body} =
        cond do
          not String.ends_with?(url, "/auth/token") ->
            :atomics.add(sent, 1, 1)
            {200, S.jt([S.jm(["id", "c1"])])}

          nil != failing and 1 == :atomics.get(failing, 1) ->
            :atomics.add(refreshed, 1, 1)
            Process.sleep(@refresh_ms)
            {503, nil}

          true ->
            {200, S.jm(["access_token", "ACCESS#{:atomics.add_get(refreshed, 1, 1)}"])}
        end

      {S.jm([
         "status", status,
         "statusText", if(200 == status, do: "OK", else: "Service Unavailable"),
         "headers", S.jm(["content-type", "application/json"]),
         "json", fn -> body end
       ]), nil}
    end
  end

  # The name of the first set without a signing scheme, which the secrets
  # feature can refresh a token for, or nil.
  defp refreshing_set do
    sets = S.getprop(ProjectName.Config.shared_config(), "sets")
    n = if S.islist(sets), do: S.size(sets), else: 0

    Enum.find_value(0..(n - 1)//1, fn i ->
      set = S.getelem(sets, i)
      schemes = S.getprop(set, "scheme")
      m = if S.islist(schemes), do: S.size(schemes), else: 0
      signs = Enum.any?(0..(m - 1)//1, &("hmac" == S.getprop(S.getelem(schemes, &1), "kind")))
      if m > 0 and not signs, do: S.getprop(set, "name")
    end)
  end

  # A live client that signs each request with the key and the secret its
  # secrets feature resolves from its options. Its exchange is on, and its
  # set has no scheme to place a refreshed token, so it refreshes none.
  defp signing_client(scheme, fetch) do
    exchange = S.jm(["active", true])

    ProjectName.new(
      ProjectName.Omni.at_path(
        ProjectName.Omni.bound(
          S.jm([
            "refresh", "CONCURRENCY-REFRESH",
            "auth", S.jm(["scheme", scheme]),
            "base", "http://concurrency.test/api",
            "system", S.jm(["fetch", fetch]),
            "feature",
            bare([
              "hmac", S.jm(["active", true]),
              "secrets", S.jm(["active", true, "exchange", exchange])
            ])
          ]),
          key: "concurrency-signing-id",
          pass: "concurrency-signing-key"
        )
      )
    )
  end

  # A live client whose secrets feature refreshes the credential its set sends,
  # with the refresh token it is given. The set of a lone scheme can have no
  # name.
  defp refreshing_client(set, fetch, more \\ []) do
    named = if "" == set, do: [], else: ["auth", S.jm(["scheme", set])]

    ProjectName.new(
      ProjectName.Omni.at_path(
        S.jm(
          named ++
            [
              "refresh", "CONCURRENCY-REFRESH",
              "base", "http://concurrency.test/api",
              "system", S.jm(["fetch", fetch]),
              "feature", bare(["secrets", S.jm(["active", true, "exchange", S.jm(["active", true])]) | more])
            ]
        )
      )
    )
  end

  defp listed(client, entname) do
    failed = list_on(client, entname)
    if nil != failed, do: raise("a list failed: " <> inspect(failed))
  end

  # Rounds of first requests at once, each round on two new clients: the
  # requests of one are each signed once and refresh nothing, and those of the
  # other refresh one token between them. A refreshed token goes to a scheme that
  # sends a credential and never to one that signs, so no one client does
  # both.
  @tag timeout: 600_000
  test "concurrent first requests refresh one token and are each signed once" do
    features = S.getprop(ProjectName.Config.shared_config(), "feature")
    entname = first_lister()
    scheme = hmac_scheme()
    set = refreshing_set()

    cond do
      nil == S.getprop(features, "hmac") or nil == S.getprop(features, "secrets") ->
        IO.puts("signing: skipped, this SDK lacks the hmac or the secrets feature")

      nil == scheme ->
        IO.puts("signing: skipped, this SDK declares no hmac scheme")

      nil == set ->
        IO.puts("signing: skipped, this SDK declares no set a refreshed token goes to")

      nil == entname ->
        IO.puts("signing: skipped, no entity of this SDK lists")

      true ->
        refreshed = :atomics.new(1, [])
        unrefreshed = :atomics.new(1, [])
        sent = :atomics.new(1, [])

        rounds =
          for _ <- 1..@signing_rounds do
            signer = signing_client(scheme, signing_fetch(unrefreshed, sent))
            refresher = refreshing_client(set, signing_fetch(refreshed, sent))
            raised = at_once(fn _n -> listed(signer, entname) end)
            raised = raised ++ at_once(fn _n -> listed(refresher, entname) end)
            hmac = Enum.find(S.getprop(signer, "features"), &("hmac" == S.getprop(&1, "name")))
            {length(raised), S.getprop(hmac, "signed")}
          end

        total = @signing_rounds * @width
        failed = rounds |> Enum.map(&elem(&1, 0)) |> Enum.sum()
        signed = rounds |> Enum.map(&elem(&1, 1)) |> Enum.sum()
        tokens = :atomics.get(refreshed, 1)

        IO.puts("signing: #{@signing_rounds} signing clients signed #{signed} of #{total} requests " <>
                  "and refreshed #{:atomics.get(unrefreshed, 1)} token(s); " <>
                  "#{@signing_rounds} refreshing clients refreshed #{tokens} token(s)")

        assert 0 == failed, "#{failed} of #{2 * total} requests failed"
        assert 2 * total == :atomics.get(sent, 1)
        assert total == signed, "hmac.signed is #{signed} after #{total} requests"
        assert 0 == :atomics.get(unrefreshed, 1), "the signing clients refreshed #{:atomics.get(unrefreshed, 1)} tokens"
        assert @signing_rounds == tokens, "#{@signing_rounds} clients refreshed #{tokens} tokens"
    end
  end

  # The set and the entity a test of refreshes lists with, or nil, saying why.
  defp refreshing_lister(name) do
    config = ProjectName.Config.shared_config()
    set = refreshing_set()

    why =
      cond do
        nil == S.getprop(S.getprop(config, "feature"), "secrets") -> "this SDK lacks the secrets feature"
        nil == S.getprop(ProjectName.Omni.at_home(S.getprop(config, "options")), "auth") ->
          "this SDK's config declares no auth"
        nil == set -> "this SDK declares no set a refreshed token goes to"
        true -> nil
      end

    entname = if nil == why, do: first_lister()
    if nil == entname, do: IO.puts("#{name}: skipped, " <> (why || "no entity of this SDK lists"))
    if nil != entname, do: {set, entname}
  end

  # First requests at once on one client while its token endpoint fails: they
  # make one refresh between them and each fails with its error, and the
  # first request after it refreshes again.
  @tag timeout: 120_000
  test "concurrent first requests share one failed refresh" do
    with {set, entname} <- refreshing_lister("refresh") do
      made = :atomics.new(1, [])
      sent = :atomics.new(1, [])
      failing = :atomics.new(1, [])
      :atomics.put(failing, 1, 1)
      client = refreshing_client(set, signing_fetch(made, sent, failing))
      raised = at_once(fn _n -> listed(client, entname) end)

      shared =
        Enum.count(raised, &String.contains?(Exception.message(&1), "token exchange failed: 503"))

      first = :atomics.get(made, 1)
      :atomics.put(failing, 1, 0)
      after_failure = list_on(client, entname)

      IO.puts("refresh: #{shared} of #{@width} first requests shared #{first} failed refresh(s)")

      assert 1 == first, "#{@width} first requests made #{first} refreshes"
      assert @width == shared, "#{shared} of #{@width} first requests failed with the refresh's error"
      assert nil == after_failure, "the request after the failure failed: " <> inspect(after_failure)
      assert 2 == :atomics.get(made, 1)
    end
  end

  # Whether a request carries token where a credential goes: its URL or a
  # header, a Basic pair decoded.
  defp carries?(url, fetchdef, token) do
    headers = S.getprop(fetchdef, "headers")
    values = if S.ismap(headers), do: Enum.map(S.keysof(headers), &to_string(S.getprop(headers, &1))), else: []

    Enum.any?([url | values], fn text ->
      text =
        with "Basic " <> pair <- text, {:ok, raw} <- Base.decode64(pair) do
          raw
        else
          _ -> text
        end

      String.contains?(text, token)
    end)
  end

  # A client that holds FIRST-ACCESS, good for `life` seconds and refused by the
  # API from now on, with what its endpoint and its API count. Under `gap` the
  # refusals wait for every request to arrive, then come that many ms apart.
  defp spent_client({set, entname}, opts \\ []) do
    counts = Map.new([:refreshed, :refused, :spent, :failing], &{&1, :atomics.new(1, [])})
    count = fn name -> :atomics.get(counts[name], 1) end
    gap = opts[:gap]

    refresh = fn ->
      n = :atomics.add_get(counts.refreshed, 1, 1)
      Process.sleep(@token_ms)

      cond do
        1 == count.(:failing) -> {503, nil}
        1 == count.(:spent) -> {200, S.jm(["access_token", "NEXT-ACCESS-#{n}"])}
        true -> {200, S.jm(["access_token", "FIRST-ACCESS", "expires_in", opts[:life] || 3600])}
      end
    end

    refuse = fn ->
      n = :atomics.add_get(counts.refused, 1, 1)

      if nil != gap do
        arrived(counts.refused)
        Process.sleep((n - 1) * gap)
      end

      {401, nil}
    end

    fetch = fn url, fetchdef ->
      {status, body} =
        cond do
          String.ends_with?(url, "/auth/token") -> refresh.()
          1 == count.(:spent) and carries?(url, fetchdef, "FIRST-ACCESS") -> refuse.()
          true -> {200, S.jt([S.jm(["id", "c1"])])}
        end

      {S.jm([
         "status", status,
         "statusText", if(200 == status, do: "OK", else: "Refused"),
         "headers", S.jm(["content-type", "application/json"]),
         "json", fn -> body end
       ]), nil}
    end

    client = refreshing_client(set, fetch)
    listed(client, entname)
    :atomics.put(counts.refreshed, 1, 0)
    :atomics.put(counts.spent, 1, 1)
    {client, counts}
  end

  defp arrived(counter) do
    if @width > :atomics.get(counter, 1) do
      Process.sleep(1)
      arrived(counter)
    end
  end

  # Requests at once whose token the API refuses, each refusal later than the one
  # before: they make one refresh between them. Where it fails, each is answered
  # with the API's refusal, and the next request refreshes again.
  test "concurrent refused requests share one refresh" do
    with {_set, entname} = lister <- refreshing_lister("refusal") do
      {client, counts} = spent_client(lister, gap: @stagger_ms)
      raised = at_once(fn _n -> listed(client, entname) end)
      refused = :atomics.get(counts.refused, 1)
      refreshed = :atomics.get(counts.refreshed, 1)

      IO.puts("refusal: #{@width - length(raised)} of #{refused} refused requests shared " <>
                "#{refreshed} refresh(s)")

      assert [] == raised
      assert {@width, 1} == {refused, refreshed}

      {client, counts} = spent_client(lister, gap: @stagger_ms)
      :atomics.put(counts.failing, 1, 1)
      raised = at_once(fn _n -> listed(client, entname) end)
      answered = Enum.count(raised, &String.contains?(Exception.message(&1), "401"))
      refreshed = :atomics.get(counts.refreshed, 1)
      IO.puts("refusal: #{answered} of #{@width} refused requests shared #{refreshed} failed refresh(s)")
      assert {@width, 1} == {answered, refreshed}

      :atomics.put(counts.failing, 1, 0)
      assert nil == list_on(client, entname)
      assert 2 == :atomics.get(counts.refreshed, 1)
    end
  end

  # Requests begun one after another while a token is refreshed, each with the
  # token held when it began: one refused for its token takes the one refreshed
  # since, rather than refreshing again.
  test "concurrent requests made while a token is refreshed share that refresh" do
    with {_set, entname} = lister <- refreshing_lister("placement") do
      {client, counts} = spent_client(lister)
      raised = one_by_one(client, entname)
      refreshed = :atomics.get(counts.refreshed, 1)

      IO.puts("placement: #{@width - length(raised)} of #{@width} requests made while a token was " <>
                "refreshed shared #{refreshed} refresh(s)")

      assert [] == raised
      assert 1 == refreshed
    end
  end

  # Requests begun one after another once the token is past its life: they make
  # one renewal between them, and none sends the spent token.
  test "concurrent requests past their token's life share one renewal" do
    with {_set, entname} = lister <- refreshing_lister("renewal") do
      {client, counts} = spent_client(lister, life: 1)
      Process.sleep(1100)
      raised = one_by_one(client, entname)
      refreshed = :atomics.get(counts.refreshed, 1)

      IO.puts("renewal: #{@width - length(raised)} of #{@width} requests past their token's life " <>
                "shared #{refreshed} refresh(s)")

      assert [] == raised
      assert {1, 0} == {refreshed, :atomics.get(counts.refused, 1)}
    end
  end

  # As refreshing_lister, for a test of calls the timeout feature limits.
  defp limited_lister(name) do
    lister = refreshing_lister(name)

    if nil == lister or nil != S.getprop(S.getprop(ProjectName.Config.shared_config(), "feature"), "timeout") do
      lister
    else
      IO.puts("#{name}: skipped, this SDK lacks the timeout feature")
    end
  end

  # A client that holds no token, whose calls end after ms, and the refresh
  # tokens its endpoint was sent. It takes each once, answering with the next
  # once during has run for its number, and the API refuses ACCESS-1.
  defp limited_client({set, _entname}, ms, during) do
    sent = :ets.new(:sent, [:public, :ordered_set])

    refresh = fn token ->
      nth = :ets.update_counter(sent, 0, 1, {0, 0})
      :ets.insert(sent, {nth, token})
      takes = if 1 == nth, do: "CONCURRENCY-REFRESH", else: "ROTATED-#{nth - 1}"

      if token == takes do
        during.(nth)
        {200, S.jm(["access_token", "ACCESS-#{nth}", "refresh_token", "ROTATED-#{nth}"])}
      else
        {401, nil}
      end
    end

    fetch = fn url, fetchdef ->
      {status, body} =
        cond do
          String.ends_with?(url, "/auth/token") ->
            refresh.(S.getprop(ProjectName.Json.parse(S.getprop(fetchdef, "body")), "refresh_token"))

          carries?(url, fetchdef, "ACCESS-1") ->
            {401, nil}

          true ->
            {200, S.jt([S.jm(["id", "c1"])])}
        end

      {S.jm([
         "status", status,
         "statusText", if(200 == status, do: "OK", else: "Refused"),
         "headers", S.jm(["content-type", "application/json"]),
         "json", fn -> body end
       ]), nil}
    end

    {refreshing_client(set, fetch, ["timeout", S.jm(["active", true, "ms", ms])]), sent}
  end

  # A call its time limit stops while it refreshes: the refresh goes on, and the
  # refresh token its answer gives is the one sent next.
  test "a refresh outlives the call that started it" do
    with {_set, entname} = lister <- limited_lister("stopped") do
      ended = :atomics.new(1, [])
      {client, sent} = limited_client(lister, 500, fn nth -> if 1 == nth, do: until_set(ended) end)
      stopped = list_on(client, entname)
      :atomics.put(ended, 1, 1)
      raised = at_once(fn _n -> listed(client, entname) end)
      tokens = for {nth, token} <- :ets.tab2list(sent), 0 < nth, do: token

      IO.puts("stopped: #{@width - length(raised)} of #{@width} requests answered after a call's " <>
                "limit stopped it refreshing, #{length(tokens)} refresh token(s) sent once each")

      assert inspect(stopped) =~ "timeout of 500ms"
      assert [] == raised
      assert ["CONCURRENCY-REFRESH", "ROTATED-1"] == tokens
    end
  end

  # A refresh its endpoint never answers ends at a limit of its own, and the
  # next request refreshes again.
  test "a refresh without an answer ends" do
    with {_set, entname} = lister <- limited_lister("unanswered") do
      {client, sent} = limited_client(lister, 5000, fn _nth -> Process.sleep(:infinity) end)
      S.setprop(secrets_of(client), "_refreshlimit", 200)
      raised = at_once(fn _n -> listed(client, entname) end)
      ended = Enum.count(raised, &String.contains?(Exception.message(&1), "no answer in 200ms"))

      IO.puts("unanswered: #{ended} of #{@width} requests ended with a refresh that got no answer")

      assert @width == ended
      assert [{0, 1}, {1, "CONCURRENCY-REFRESH"}] == :ets.tab2list(sent)
      list_on(client, entname)
      assert [{0, 2} | _] = :ets.tab2list(sent)
    end
  end

  # A refresh has no less time than the calls that wait for it, and no limit
  # where they have none.
  test "a refresh has the time of its calls" do
    with {set, _entname} <- limited_lister("limit") do
      limits =
        for timeout <- [["active", true, "ms", 500], ["active", true, "ms", 45_500],
                        ["active", true, "ms", 0], ["active", false, "ms", 45_500]] do
          client = refreshing_client(set, fn _url, _fetchdef -> nil end, ["timeout", S.jm(timeout)])
          S.getprop(secrets_of(client), "_refreshlimit")
        end

      assert [30_000, 45_500, nil, nil] == limits
    end
  end

  defp secrets_of(client),
    do: Enum.find(S.getprop(client, "features"), &("secrets" == S.getprop(&1, "name")))

  defp until_set(flag) do
    if 0 == :atomics.get(flag, 1) do
      Process.sleep(1)
      until_set(flag)
    end
  end

  defp one_by_one(client, entname) do
    at_once(fn n ->
      Process.sleep(n * @stagger_ms)
      listed(client, entname)
    end)
  end

  # An application stops by killing each process its group leader leads, and
  # the lock server must not be one of them.
  test "the lock server outlives the application of the process that started it" do
    leader = spawn(fn -> receive do: (:stop -> :ok) end)
    parent = self()

    spawn(fn ->
      Process.group_leader(self(), leader)
      send(parent, {:started, GenServer.start(ProjectName.Feature.Lock, nil)})
      receive do: (:stop -> :ok)
    end)

    server =
      receive do
        {:started, {:ok, pid}} -> pid
      end

    for pid <- Process.list(), {:group_leader, leader} == Process.info(pid, :group_leader) do
      Process.exit(pid, :kill)
    end

    alive = Process.alive?(server)
    IO.puts("lock: the server #{if alive, do: "outlived", else: "died with"} its starter's application")
    if alive, do: GenServer.stop(server)
    send(leader, :stop)
    assert alive
  end
end
