# Behavioural tests for the secrets feature (vendored @voxgig/sekreto).
#
# The contract under test: the credential OPTION the scheme binds keeps its
# exact old meaning and always wins, because ProjectName.Feature.Secrets
# places it FIRST in the provider chain (a store named `options`) -
# explicit-beats-lookup falls out of sekreto's first-hit rule rather than
# from special-case logic.
# With the feature inactive nothing changes at all. With it active and the
# option unset, the chain (env, dotenv, a custom provider, a vault) supplies
# the credential instead.
#
# EVERY CASE BUILDS A LIVE CLIENT WITH A RECORDING `system.fetch`, and asserts
# on what that recorder saw. That is not incidental - it is the whole point.
# This feature resolves at the TRANSPORT SEAM (see the header of
# feature/secrets.ex), so `prepare/2` returns before any lookup has happened
# and a header assertion taken there would pass for an SDK with no secrets
# feature at all. And ProjectName.test/2 REPLACES the fetcher with the test
# feature's in-memory mock, so a counter hung off `system.fetch` is never
# reached under it: "no request was sent" and "the request failed" would both
# hold for a healthy SDK, and the pair would assert nothing. An assertion that
# cannot fail pins no rule.
#
# So each fail-closed case proves its own counter FIRST, with the same
# construction and a WORKING provider: one request must reach `system.fetch`
# carrying the resolved credential. Only then does a zero from the broken
# provider mean REFUSED rather than UNWIRED. And the failure is matched on the
# PROVIDER'S OWN message, so an unrelated failure (a missing route, a blocked
# op) cannot stand in for fail-closed.
#
# This file lives in the `feature/` container on purpose: `target add` trims
# it, along with the feature source and the vendored library, for a project
# whose model does not select `secrets`.

defmodule ProjectName.SecretsTest do
  use ExUnit.Case

  alias Voxgig.Struct, as: S
  alias ProjectName.Feature.Secrets

  # Read from the config, never from a probe: an SDK whose config declares no
  # auth places no credential, and the tests that assert on the one it
  # places skip. Decided as this file compiles, which `mix test` does after
  # the SDK, so ExUnit can skip them and say so.
  @noauth if(nil == S.getprop(ProjectName.Omni.at_home(S.getprop(ProjectName.Config.shared_config(), "options")), "auth"),
            do: "this SDK's config declares no auth, so it places no credential")
  if @noauth, do: IO.puts("SKIP secrets: " <> @noauth)

  # Where the API's scheme signs, each client is pinned to one placing a key.
  @keyless if(nil == ProjectName.Omni.keyed(nil), do: ProjectName.Omni.unkeyed())
  if @keyless, do: IO.puts("SKIP secrets: " <> @keyless)

  @uncalled if(ProjectName.Omni.askable() == [], do: ProjectName.Omni.uncalled())
  if @uncalled, do: IO.puts("SKIP secrets entity path: " <> @uncalled)

  @envprefix "PROJECTENV_TEST_SECRETS_"
  @base "http://raw.test/api"

  # The scheme these clients use: its kind, where it places the credential,
  # and the options its slots bind, the credential's first.
  @scheme (if @keyless do
             %{name: nil, kind: nil, in: "header", ids: []}
           else
             scheme = ProjectName.Omni.scheme_of(ProjectName.Omni.keyed(nil))
             where = if scheme, do: S.getpath(scheme, "auth.in")

             %{
               name: if(scheme, do: S.getprop(scheme, "name")),
               kind: if(scheme, do: S.getprop(scheme, "kind")),
               in: if(is_binary(where) and where != "", do: where, else: "header"),
               ids: ProjectName.Omni.slot_ids(scheme)
             }
           end)

  # Where the credential travels, the option it is read from, and the
  # variable an env provider finds it in.
  @credin @scheme.in
  @credid List.first(@scheme.ids) || "apikey"
  @credkey @credid |> String.replace(".", "_") |> String.upcase()
  @credenv @envprefix <> @credkey

  # The DEFAULT client's auth, read once: a test's auth switched off leaves
  # nothing to read, and building a client validates the whole option spec, which
  # takes seconds on a slow runner in an SDK carrying every feature. The
  # query and the cookie take the key as it is, under the name as it is.
  defp default_auth do
    case :persistent_term.get({__MODULE__, :default_auth}, nil) do
      nil ->
        auth = S.getprop(ProjectName.Omni.at_home(ProjectName.options(ProjectName.test(nil, keyed(nil)))), "auth")
        name = S.getprop(auth, "name")
        prefix = S.getprop(auth, "prefix")

        found =
          case @credin do
            "header" ->
              %{
                name: if(is_binary(name) and name != "", do: String.downcase(name), else: "authorization"),
                prefix: if(is_binary(prefix), do: prefix, else: ""),
                basic: @scheme.kind == "basic"
              }

            _ ->
              %{name: if(is_binary(name) and name != "", do: name, else: "authorization"), prefix: "", basic: false}
          end

        :persistent_term.put({__MODULE__, :default_auth}, found)
        found

      found ->
        found
    end
  end

  # The name the credential travels under, a header's lower-cased as
  # prepare_auth sends it.
  defp credname, do: default_auth().name

  defp owned, do: ProjectName.Omni.scheme_at(@credin, credname())

  # The credential a request carries where the scheme places it, or nil.
  defp placed(url, headers) do
    pairs = for key <- S.keysof(headers), do: {key, S.getprop(headers, key)}
    ProjectName.Omni.found_at(url, pairs, owned())
  end

  # ---- the recorder --------------------------------------------------------

  # A transport that records every call it is handed, so "sent" is a fact
  # about the wire rather than about a mock. ETS rather than an Agent: this
  # is the thing the fail-closed assertions count, and it must outlive
  # anything the SDK does to its own processes.
  defp recorder(opts \\ %{}) do
    t = :ets.new(:secrets_recorder, [:public, :set])
    :ets.insert(t, {:calls, []})
    :ets.insert(t, {:issued, 0})
    :ets.insert(t, {:apicall, -1})

    path = Map.get(opts, :path, "auth/token")
    tokens = Map.get(opts, :tokens, ["ACCESS01", "ACCESS02", "ACCESS03"])
    apistatus = Map.get(opts, :api, [200])
    resfield = Map.get(opts, :response, "access_token")
    tokenfail = Map.get(opts, :tokenfail, nil)
    expires = Map.get(opts, :expires, nil)
    # What a token answer holds beside the token, by the body sent and the
    # refreshes before it, or nil where it is refused.
    beside = Map.get(opts, :beside, fn _body, _i -> [] end)
    # Read here, so no request builds the default client.
    credname()

    fetch = fn url, fetchdef ->
      headers = S.getprop(fetchdef, "headers")
      auth = placed(url, headers)

      [{:calls, cs}] = :ets.lookup(t, :calls)

      values =
        if S.ismap(headers),
          do: S.keysof(headers) |> Enum.map_join("\n", &to_string(S.getprop(headers, &1))),
          else: ""

      :ets.insert(t,
        {:calls,
         cs ++
           [%{url: url, auth: auth, values: values, body: S.getprop(fetchdef, "body"),
              headers: Enum.map(S.keysof(headers), &{&1, S.getprop(headers, &1)}),
              redirect: S.getprop(fetchdef, "redirect"),
              ctype: if(S.ismap(headers), do: S.getprop(headers, "content-type")),
              authz: if(S.ismap(headers), do: S.getprop(headers, "authorization"))}]})

      if String.ends_with?(url, "/" <> path) do
        [{:issued, i}] = :ets.lookup(t, :issued)
        :ets.insert(t, {:issued, i + 1})
        beside = beside.(S.getprop(fetchdef, "body"), i)

        if beside == nil or (tokenfail != nil and i + 1 >= tokenfail) do
          {S.jm(["status", 500, "json", fn -> S.jm([]) end, "headers", S.jm([])]), nil}
        else
          token = Enum.at(tokens, min(i, length(tokens) - 1))
          body = [resfield, token] ++ if(expires, do: ["expires_in", expires], else: []) ++ beside
          {S.jm(["status", 200, "json", fn -> S.jm(body) end, "headers", S.jm([])]), nil}
        end
      else
        [{:apicall, a}] = :ets.lookup(t, :apicall)
        a = a + 1
        :ets.insert(t, {:apicall, a})
        status = Enum.at(apistatus, min(a, length(apistatus) - 1))

        {S.jm([
           "status", status,
           "statusText", if(status < 400, do: "OK", else: "ERR"),
           "json", fn -> S.jm(["ok", status < 400]) end,
           "headers", S.jm([])
         ]), nil}
      end
    end

    %{table: t, fetch: fetch, path: path}
  end

  defp calls(r), do: :ets.lookup(r.table, :calls) |> hd() |> elem(1)

  # Only the calls that went to the API, in order - a token refresh is not
  # an API call and must never be counted as one.
  defp api(r), do: calls(r) |> Enum.reject(&String.ends_with?(&1.url, "/" <> r.path))
  defp token(r), do: calls(r) |> Enum.filter(&String.ends_with?(&1.url, "/" <> r.path))

  # What a request carried under a scheme, where that scheme places it.
  defp carried(call, scheme), do: ProjectName.Omni.found_at(call.url, call.headers, scheme)

  # What went out, for a failure message that names the leak rather than just
  # its count.
  defp wire(r) do
    calls(r) |> Enum.map_join(", ", fn c -> c.url <> " auth=" <> inspect(c.auth) end)
  end

  # ---- construction --------------------------------------------------------

  # `allow.op` is named explicitly: a project that narrows the default set
  # would otherwise turn the raw-path cases into a false RED (the control leg
  # refused before it reached the transport), and the rule under test lives
  # at the transport, downstream of the allow gate either way.
  defp sdk(r, extra) do
    opts =
      S.jm([
        "base", @base,
        "allow", S.jm(["op", allowed()]),
        "system", S.jm(["fetch", r.fetch])
      ])

    Enum.each(extra, fn {k, v} -> S.setpath(opts, k, v) end)
    ProjectName.new(keyed(opts))
  end

  defp allowed, do: S.jt(["direct", "graphql", "list", "load", "create", "update", "patch", "remove"])

  # The feature switched off, whatever the project's model says.
  defp inactive, do: S.jm(["secrets", S.jm(["active", false])])

  # Options at this SDK's model paths, pinned to a scheme placing a key.
  defp keyed(opts), do: ProjectName.Omni.at_path(ProjectName.Omni.keyed(opts) || opts)

  # The credential at its options, for the scheme these clients use.
  defp cred(value, second \\ nil) do
    [value, second]
    |> Enum.zip(@scheme.ids ++ [nil, nil])
    |> Enum.flat_map(fn
      {v, id} when v != nil and id != nil -> [{ProjectName.Omni.id_home(id), v}]
      _ -> []
    end)
  end

  defp held(client, id),
    do: S.getpath(ProjectName.Omni.at_home(ProjectName.options(client)), ProjectName.Omni.id_home(id))

  defp secrets(fopts) do
    node = S.jm(["active", true])
    Enum.each(fopts, fn {k, v} -> S.setprop(node, k, v) end)
    S.jm(["secrets", node])
  end

  defp providers(list), do: S.jt(list)

  defp envchain(extra \\ []) do
    secrets([{"providers", providers([S.jm(["kind", "env", "prefix", @envprefix])])} | extra])
  end

  defp spec(pairs), do: S.jm(pairs)

  # ---- providers -----------------------------------------------------------

  # Live provider maps, duck-typed on `lookup/1` exactly as
  # Sekreto.Provider.provider?/1 is.
  defp working(value \\ "RAWKEY01", name \\ @credid) do
    %{
      lookup: fn n -> if n == name, do: value, else: nil end,
      describe: fn -> "working:test" end
    }
  end

  defp broken do
    %{
      lookup: fn _n -> raise Sekreto.Error, message: "vault unreachable" end,
      describe: fn -> "broken:test" end
    }
  end

  # ---- assertions ----------------------------------------------------------

  # The value prepare_auth writes for a token, in the form the DEFAULT
  # client's auth gives: under Basic the token is the key half of the encoded
  # pair, and a prefix is space-joined.
  defp credential(token, secret) do
    %{prefix: prefix, basic: basic} = default_auth()
    value = if basic, do: Base.encode64(token <> ":" <> secret), else: token
    if prefix != "", do: prefix <> " " <> value, else: value
  end

  defp credential_is(header, token, secret \\ "") do
    assert header == credential(token, secret),
           "expected the " <> @credin <> " " <> credname() <> " to carry " <> token <> ", got: " <>
             inspect(header)
  end

  defp auth_is(call, token, secret \\ ""),
    do: credential_is(if(call == nil, do: nil, else: call.auth), token, secret)

  # Does this options value CARRY the token - bare, or under the spec's
  # prefix? The negative half of credential_is, for the assertions that pin
  # where a credential must NOT be.
  defp credential?(value, token) do
    is_binary(value) and (value == token or String.ends_with?(value, " " <> token))
  end

  defp err_message(res) do
    e = S.getprop(res, "err")

    cond do
      is_exception(e) -> Exception.message(e)
      is_binary(e) -> e
      true -> inspect(e)
    end
  end

  setup do
    System.delete_env(@credenv)
    System.delete_env(@envprefix <> "REFRESH_TOKEN")
    System.delete_env(@envprefix <> "API_TOKEN")

    on_exit(fn ->
      System.delete_env(@credenv)
      System.delete_env(@envprefix <> "REFRESH_TOKEN")
      System.delete_env(@envprefix <> "API_TOKEN")
    end)

    :ok
  end

  # What the set tests asked of the chain, printed once every case has run.
  setup_all do
    seen = :counters.new(13, [])
    :persistent_term.put({__MODULE__, :seen}, seen)

    on_exit(fn ->
      unless @noauth || @keyless do
        c = &:counters.get(seen, &1)

        IO.puts(
          "\nsecrets: sets asked the chain for #{c.(1)} record(s) of #{c.(2)} set(s) of several schemes, " <>
            "#{c.(3)} Basic set(s) and #{c.(4)} signing set(s), and spent the caller's token first in #{c.(5)} client set(s)"
        )

        IO.puts(
          "secrets: refresh sets asked the chain for the refresh token by its own id in #{c.(6)} set(s), " <>
            "and by the credential's name where that held none in #{c.(7)}"
        )

        IO.puts(
          "secrets: #{c.(8)} value(s) given in code reached their own scheme, " <>
            "#{c.(9)} token request(s) carried their scheme's scope, " <>
            "and #{c.(10)} set(s) resolved in part were asked again"
        )

        IO.puts(
          "secrets: the caller's credential went out beside #{c.(11)} set(s) resolved in part, " <>
            "gave way to #{c.(12)} other set(s), and went out for #{c.(13)} that resolved none"
        )
      end
    end)

    :ok
  end

  defp seen(at, n), do: :counters.add(:persistent_term.get({__MODULE__, :seen}), at, n)

  describe "secrets" do
    if @noauth, do: @describetag(skip: @noauth)
    if @keyless, do: @describetag(skip: @keyless)

    test "active: a resolved key is placed as prepare_auth places it, the secret kept" do
      System.put_env(@credenv, "ENVKEY05")
      r = recorder()
      ProjectName.direct(sdk(r, cred(nil, "PASS01") ++ [{"feature", envchain()}]), S.jm(["path", "/thing"]))
      auth_is(hd(api(r)), "ENVKEY05", "PASS01")
    end

    test "inactive: the credential option behaves exactly as before" do
      r = recorder()
      client = sdk(r, cred("OPTKEY01", "PASS01") ++ [{"feature", inactive()}])

      assert S.getprop(ProjectName.direct(client, S.jm(["path", "/thing"])), "ok") == true
      assert length(api(r)) == 1
      auth_is(hd(api(r)), "OPTKEY01", "PASS01")

      # No feature, no instance: the accessor is the only way in.
      assert Secrets.feature(client) == nil
      assert Secrets.sekreto(client) == nil
    end

    # prepare/2 returns the fetchdef the transport would receive, in test
    # mode, which a project requiring its credential exempts.
    test "inactive: no credential option means no credential header" do
      client = ProjectName.test(nil, keyed(S.jm(["feature", inactive()])))
      fetchdef = ProjectName.prepare(client, S.jm(["path", "/"]))
      assert placed(S.getprop(fetchdef, "url"), S.getprop(fetchdef, "headers")) == nil
    end

    test "active: the credential option still wins over the chain" do
      System.put_env(@credenv, "ENVKEY01")

      r = recorder()
      client = sdk(r, cred("OPTKEY01") ++ [{"feature", envchain()}])
      ProjectName.direct(client, S.jm(["path", "/thing"]))

      auth_is(hd(api(r)), "OPTKEY01")

      # The explicit option is a real store, not a special case: a directed
      # read names it like any other.
      assert Sekreto.getfrom(Secrets.sekreto(client), "options", @credid) == "OPTKEY01"
    end

    # The three ways a credential can be "not given", pinned together because
    # they are easy to conflate and only one of them is a suppression.
    #
    # Omitted and explicitly empty both leave the options store without it,
    # so both defer to the chain, deliberately.

    test "active: an OMITTED credential defers to the chain" do
      System.put_env(@credenv, "ENVKEY01")

      r = recorder()
      ProjectName.direct(sdk(r, [{"feature", envchain()}]), S.jm(["path", "/thing"]))

      auth_is(hd(api(r)), "ENVKEY01")
    end

    test "active: an explicitly EMPTY credential also defers to the chain" do
      System.put_env(@credenv, "ENVKEY01")

      r = recorder()
      ProjectName.direct(sdk(r, cred("") ++ [{"feature", envchain()}]), S.jm(["path", "/thing"]))

      auth_is(hd(api(r)), "ENVKEY01")
    end

    # `auth.active: false` - the way to switch auth off outright, which
    # prepare_auth honours before it ever reads the credential.
    test "active: auth switched off suppresses the credential, chain or no chain" do
      System.put_env(@credenv, "ENVKEY01")

      r = recorder()
      client = sdk(r, [{"auth", ProjectName.Omni.auth_off()}, {"feature", envchain()}])
      ProjectName.direct(client, S.jm(["path", "/thing"]))

      # Nothing on the wire, even though the chain would have resolved.
      assert length(api(r)) == 1
      assert hd(api(r)).auth == nil

      # The switch survives option validation.
      assert held(client, "auth.active") == false
    end

    test "active: auth switched off suppresses an EXPLICIT credential too" do
      r = recorder()

      client =
        sdk(r, cred("OPTKEY01") ++ [{"auth", ProjectName.Omni.auth_off()}, {"feature", envchain()}])

      ProjectName.direct(client, S.jm(["path", "/thing"]))

      assert hd(api(r)).auth == nil
    end

    test "active: custom provider maps are accepted verbatim" do
      asked = :ets.new(:asked, [:public, :set])
      :ets.insert(asked, {:names, []})

      custom = %{
        lookup: fn n ->
          [{:names, ns}] = :ets.lookup(asked, :names)
          :ets.insert(asked, {:names, ns ++ [n]})
          if n == @credid, do: "CUSTOM01"
        end,
        describe: fn -> "custom:test" end
      }

      r = recorder()

      ProjectName.direct(
        sdk(r, [{"feature", secrets([{"providers", providers([custom])}])}]),
        S.jm(["path", "/thing"])
      )

      auth_is(hd(api(r)), "CUSTOM01")
      assert (:ets.lookup(asked, :names) |> hd() |> elem(1)) == @scheme.ids
    end

    test "active: a miss everywhere leaves the header off and the request still goes" do
      r = recorder()
      client = sdk(r, [{"feature", envchain()}])

      assert S.getprop(ProjectName.direct(client, S.jm(["path", "/thing"])), "ok") == true
      assert length(api(r)) == 1
      assert hd(api(r)).auth == nil
      assert Secrets.credential(client) == ""
    end

    # WHERE THE CREDENTIAL LIVES: in feature state, NEVER in the options
    # map. That is the structural choice the header of feature/secrets.ex
    # states, and nothing else here would notice it being undone: publish
    # the resolved token into the client's options before `reauth` and every
    # case above stays green, because the wire sees the same header either way.
    #
    # So this pins the map itself, on BOTH sides of a resolution, and the
    # control leg comes first: the request must reach the transport exactly
    # once carrying the credential, or an unchanged map proves nothing (an
    # unwired feature leaves it unchanged too).
    test "active: a resolved credential lives in feature state, never in the options map" do
      r = recorder()
      client = sdk(r, [{"feature", secrets([{"providers", providers([working()])}])}])

      # What the map holds BEFORE anything is resolved, which must survive.
      before = held(client, @credid)
      refute credential?(before, "RAWKEY01")

      assert S.getprop(ProjectName.direct(client, S.jm(["path", "/thing"])), "ok") == true

      # CONTROL: resolved, injected, sent - exactly once.
      assert length(api(r)) == 1,
             "the control request never reached system.fetch, so this test cannot" <>
               " observe whether the credential was resolved at all"

      auth_is(hd(api(r)), "RAWKEY01")
      assert Secrets.credential(client) == "RAWKEY01", "the feature state holds the credential"

      # THE RULE. The public copy, and the map behind it that the client
      # reads, both unchanged, and neither carrying the token.
      after_ = held(client, @credid)

      assert after_ == before,
             "resolving the credential changed options." <> @credid <> " from " <>
               inspect(before) <> " to " <> inspect(after_) <>
               " - the credential must live in feature state, not in the shared options map"

      refute credential?(after_, "RAWKEY01"),
             "the resolved credential was published into the options map"

      live = S.getpath(S.getprop(client, "_options"), ProjectName.Omni.path_of(@credid))

      assert live == before,
             "the LIVE options node was written: " <> inspect(live)

      # And a second request, which must be answered from feature state
      # rather than from a map the first one populated.
      ProjectName.direct(client, S.jm(["path", "/again"]))
      assert length(api(r)) == 2
      auth_is(Enum.at(api(r), 1), "RAWKEY01")
      assert held(client, @credid) == before
    end

    # sekreto's miss-vs-error invariant: a MISS falls through to the next
    # provider, an ERROR does not. A broken vault must never degrade into an
    # unauthenticated request.
    #
    # THE RAW PATHS RUN NO FEATURE HOOKS AT ALL. If resolution lived only in
    # a hook these would send unauthenticated and never notice; they are
    # covered because the wrapper sits on the fetcher slot, which
    # raw_request/2 reaches through the same late-bound Utility.fetcher/3.

    test "active: a provider ERROR fails direct() rather than sending" do
      # THE RULE, asserted first so a regression reports the leak itself.
      r = recorder()
      res = ProjectName.direct(
        sdk(r, [{"feature", secrets([{"providers", providers([broken()])}])}]),
        S.jm(["path", "/thing"]))

      assert api(r) == [],
             "a request must not go out unauthenticated because a provider broke," <>
               " but one reached the transport: " <> wire(r)

      assert S.getprop(res, "ok") == false
      assert err_message(res) =~ "vault unreachable"

      # CONTROL, which makes that empty list mean REFUSED rather than
      # UNWIRED: the same construction with a WORKING provider must reach the
      # same transport, once, carrying the credential.
      c = recorder()
      ok = ProjectName.direct(
        sdk(c, [{"feature", secrets([{"providers", providers([working()])}])}]),
        S.jm(["path", "/thing"]))

      assert S.getprop(ok, "ok") == true, "the control request failed: " <> inspect(ok)

      assert length(api(c)) == 1,
             "the control request never reached system.fetch, so this test cannot" <>
               " observe a request going out at all"

      auth_is(hd(api(c)), "RAWKEY01")
    end

    test "active: a provider ERROR fails graphql() rather than sending" do
      r = recorder()
      res = ProjectName.graphql(
        sdk(r, [{"feature", secrets([{"providers", providers([broken()])}])}]),
        "{ thing }", S.jm([]))

      assert api(r) == [],
             "a graphql request must not go out unauthenticated," <>
               " but one reached the transport: " <> wire(r)

      assert S.getprop(res, "ok") == false
      assert err_message(res) =~ "vault unreachable"

      c = recorder()
      ok = ProjectName.graphql(
        sdk(c, [{"feature", secrets([{"providers", providers([working()])}])}]),
        "{ thing }", S.jm([]))

      assert S.getprop(ok, "ok") == true, "the control request failed: " <> inspect(ok)

      assert length(api(c)) == 1,
             "the control request never reached system.fetch, so this test cannot" <>
               " observe a request going out at all"

      auth_is(hd(api(c)), "RAWKEY01")
    end

    # THE ENTITY PATH, which DOES run the hook pipeline - the other half of
    # the seam. Resolution is at the transport for both, so one rule covers
    # them; this proves it rather than assuming it.
    #
    # The op is read off the SDK's own config rather than named, because this
    # file is a TEMPLATE: it ships to every project, and no project's entity
    # names are known here.
    if @uncalled, do: @tag(skip: @uncalled)

    test "active: a provider ERROR fails an ENTITY op rather than sending" do
      r = recorder()
      client = sdk(r, [{"feature", secrets([{"providers", providers([broken()])}])}])

      # The op FAILS - that is the point - and by default an entity op
      # raises rather than returning its error, so the refusal is caught
      # here and matched on the PROVIDER'S OWN message. An unrelated
      # failure (a blocked op, a missing route) must not stand in for
      # fail-closed.
      message = drive(client, &(api(r) != [] or &1 =~ "vault unreachable"))

      assert api(r) == [],
             "an entity op must not go out unauthenticated because a provider" <>
               " broke, but one reached the transport: " <> wire(r)

      assert message =~ "vault unreachable",
             "the entity op did not fail with the provider's own error: " <> message

      c = recorder()
      control = sdk(c, [{"feature", secrets([{"providers", providers([working()])}])}])

      # The control op itself may fail on the stub's response shape -
      # irrelevant here. What matters is that the request reached the
      # transport carrying the resolved credential.
      drive(control, fn _ -> api(c) != [] end)

      assert length(api(c)) == 1,
             "the control entity op never reached system.fetch, so this test" <>
               " cannot observe a request going out at all"

      auth_is(hd(api(c)), "RAWKEY01")
    end

    # A MALFORMED chain entry is a refusal, not a shorter chain. `providers:
    # ["hashicorp"]` - the bare kind where a spec map was meant - is neither
    # a provider nor a spec, and the feature used to DROP it silently: the
    # chain was then empty, every provider "missed", and the request went
    # out unauthenticated. Fail-open from a typo. Now the entry raises with
    # sekreto's own wording at init, that error is held as the init failure,
    # and the transport gate refuses every path on it - entity, direct AND
    # graphql - because the gate sits on the fetcher slot the raw paths
    # (which run no feature hooks at all) reach through Utility.fetcher/3.
    #
    # The control leg comes FIRST, with the same construction and a WORKING
    # provider, so that an empty recorder means REFUSED rather than UNWIRED.
    test "active: a malformed providers entry refuses every path rather than being dropped" do
      # CONTROL: a well-formed chain reaches the transport once, credentialed.
      c = recorder()
      control = sdk(c, [{"feature", secrets([{"providers", providers([working()])}])}])
      assert S.getprop(ProjectName.direct(control, S.jm(["path", "/thing"])), "ok") == true

      assert length(api(c)) == 1,
             "the control request never reached system.fetch, so this test cannot" <>
               " observe a request going out at all"

      auth_is(hd(api(c)), "RAWKEY01")

      # THE RULE, on all three wire paths, with NO credential so a dropped entry
      # would leave nothing to send and the leak would be an unauthenticated
      # request rather than a wrong credential.
      r = recorder()
      client = sdk(r, [{"feature", secrets([{"providers", providers(["hashicorp"])}])}])

      direct = ProjectName.direct(client, S.jm(["path", "/thing"]))
      assert S.getprop(direct, "ok") == false, "direct() went out on a malformed chain"

      assert err_message(direct) =~ "not a provider or a provider spec",
             "direct() did not fail with sekreto's own refusal: " <> err_message(direct)

      assert err_message(direct) =~ "hashicorp",
             "the refusal does not name the offending entry: " <> err_message(direct)

      gql = ProjectName.graphql(client, "{ thing }", S.jm([]))
      assert S.getprop(gql, "ok") == false, "graphql() went out on a malformed chain"
      assert err_message(gql) =~ "not a provider or a provider spec"

      # Without an operation the two raw paths above still hold the rule.
      if ProjectName.Omni.askable() != [] do
        message = drive(client, &(api(r) != [] or &1 =~ "not a provider or a provider spec"))

        assert message =~ "not a provider or a provider spec",
               "the entity op did not fail with sekreto's own refusal: " <> message
      end

      assert api(r) == [],
             "a request must not go out because a malformed entry was dropped from" <>
               " the chain, but one reached the transport: " <> wire(r)

      assert token(r) == []
    end

    # A settled failure must not be held. Holding one meant a transient vault
    # outage poisoned the client permanently: every later operation kept
    # failing with the original error long after the vault recovered.
    test "active: a provider recovers after a transient failure" do
      n = :counters.new(1, [])

      flaky = %{
        lookup: fn name ->
          :counters.add(n, 1, 1)

          if :counters.get(n, 1) == 1 do
            raise Sekreto.Error, message: "vault unreachable"
          else
            if name == @credid, do: "RECOVERED01"
          end
        end,
        describe: fn -> "flaky:test" end
      }

      r = recorder()
      client = sdk(r, [{"feature", secrets([{"providers", providers([flaky])}])}])

      first = ProjectName.direct(client, S.jm(["path", "/one"]))
      assert S.getprop(first, "ok") == false, "the first attempt should surface the outage"
      assert api(r) == []

      second = ProjectName.direct(client, S.jm(["path", "/two"]))
      assert S.getprop(second, "ok") == true, "the second attempt should recover"
      assert length(api(r)) == 1
      auth_is(hd(api(r)), "RECOVERED01")
    end

    # `cache: false` is documented as "every resolve asks the chain again".
    # Keeping the settled result made that a lie.
    test "active: cache false asks the chain on every request" do
      n = :counters.new(1, [])

      counting = %{
        lookup: fn name ->
          if name == @credid do
            :counters.add(n, 1, 1)
            "KEY" <> Integer.to_string(:counters.get(n, 1))
          end
        end,
        describe: fn -> "counting:test" end
      }

      r = recorder()

      client =
        sdk(r, [{"feature", secrets([{"cache", false}, {"providers", providers([counting])}])}])

      ProjectName.direct(client, S.jm(["path", "/one"]))
      ProjectName.direct(client, S.jm(["path", "/two"]))

      assert :counters.get(n, 1) > 1,
             "the chain was asked once and cached, despite cache: false"

      auth_is(Enum.at(api(r), 0), "KEY1")
      auth_is(Enum.at(api(r), 1), "KEY2")
    end

    # A MISS IS NOT A CACHEABLE ANSWER - sekreto's own rule, which this
    # feature used to override from the layer above.
    #
    # DEFAULT caching here, which is the whole point: `cache: true` is about
    # holding a HIT (the test below pins that half), and keeping the settled
    # resolution after a miss meant the chain was never asked again for the
    # life of the client. A secret provisioned after startup (a mounted
    # file, a vault policy granted a minute late) was invisible forever.
    test "active: a cached MISS is re-asked, so a late secret is picked up" do
      n = :counters.new(1, [])
      present = :counters.new(1, [])

      late = %{
        lookup: fn name ->
          if name == @credid do
            :counters.add(n, 1, 1)
            if :counters.get(present, 1) > 0, do: "LATEKEY01", else: nil
          end
        end,
        describe: fn -> "late:test" end
      }

      r = recorder()
      client = sdk(r, [{"feature", secrets([{"providers", providers([late])}])}])

      ProjectName.direct(client, S.jm(["path", "/one"]))
      assert Enum.at(api(r), 0).auth == nil,
             "the chain has nothing yet, so no credential should go out"

      asked = :counters.get(n, 1)
      assert asked > 0

      # The secret is provisioned while the client is live.
      :counters.add(present, 1, 1)

      ProjectName.direct(client, S.jm(["path", "/two"]))

      assert :counters.get(n, 1) > asked,
             "the MISS was cached: a secret that appears later can never be picked up"

      auth_is(Enum.at(api(r), 1), "LATEKEY01")
    end

    test "active: caching on asks the chain once" do
      n = :counters.new(1, [])
      counting = %{
        lookup: fn name -> if name == @credid, do: (:counters.add(n, 1, 1); "CACHED01") end,
        describe: fn -> "counting:test" end
      }

      r = recorder()
      client = sdk(r, [{"feature", secrets([{"providers", providers([counting])}])}])

      ProjectName.direct(client, S.jm(["path", "/one"]))
      ProjectName.direct(client, S.jm(["path", "/two"]))

      assert :counters.get(n, 1) == 1
      assert length(api(r)) == 2
      auth_is(Enum.at(api(r), 1), "CACHED01")
    end

    # An uncached miss after a hit is a revocation: the value must not keep going out.
    test "active: an uncached miss after a hit retracts the credential" do
      n = :counters.new(1, [])

      revocable = %{
        lookup: fn name ->
          if name == @credid do
            :counters.add(n, 1, 1)
            if :counters.get(n, 1) == 1, do: "REVOCABLE01"
          end
        end,
        describe: fn -> "revocable:test" end
      }

      r = recorder()
      client = sdk(r, [{"feature", secrets([{"cache", false}, {"providers", providers([revocable])}])}])

      ProjectName.direct(client, S.jm(["path", "/one"]))
      ProjectName.direct(client, S.jm(["path", "/two"]))

      assert length(api(r)) == 2
      auth_is(Enum.at(api(r), 0), "REVOCABLE01")
      assert Enum.at(api(r), 1).auth == nil, "the revoked credential kept going out"
    end

    test "active: the secret name is configurable" do
      System.put_env(@envprefix <> "API_TOKEN", "TOKKEY01")

      r = recorder()
      ProjectName.direct(sdk(r, [{"feature", envchain([{"name", "api.token"}])}]),
        S.jm(["path", "/thing"]))

      auth_is(hd(api(r)), "TOKKEY01")
    end

    test "active: sekreto is live for arbitrary secrets and redaction" do
      r = recorder()

      client =
        sdk(r, [{"feature",
          secrets([{"providers",
            providers([spec(["kind", "memory", "values", S.jm(["DB_PASSWORD", "dbpass01"])])])}])}])

      sek = Secrets.sekreto(client)
      assert Sekreto.get(sek, "db.password") == "dbpass01"

      assert Sekreto.redactall(sek, "the password is dbpass01, keep it safe") ==
               "the password is [redacted], keep it safe"
    end

    # THE PROVIDER VOCABULARY IS NON-EMPTY.
    #
    # Upstream sekreto retired its self-registration registry: a kind that
    # was not passed in `plugins:` is unknown to that Sekreto. The generated
    # Config.feature_plugins/1 is what passes them, so an SDK whose model
    # selects a plugin group but whose config emitted no definitions would
    # carry the plugin MODULES and refuse every one of their kinds at
    # runtime - while every test that used only built-in kinds stayed green.
    #
    # Conditional on the module being present, because this file ships to
    # projects that select the feature without the `vault` plugin group.
    test "active: a selected plugin kind is in the SDK vocabulary" do
      if Code.ensure_loaded?(Sekreto.Plugins.Hashicorp) do
        # Construction is where an unknown kind is refused, so the chain
        # building at all IS the regression check. The memory store comes
        # FIRST and holds every record the set asks for, so sekreto's
        # first-hit rule answers from it and the vault is never contacted -
        # the kind has to be declarable, not reachable.
        r = recorder()
        ids = [@credid | Enum.drop(@scheme.ids, 1)]

        held =
          ids
          |> Enum.with_index(1)
          |> Enum.flat_map(fn {id, i} -> [id |> String.replace(".", "_") |> String.upcase(), "VOCAB0#{i}"] end)

        client =
          sdk(r, [{"feature",
            secrets([{"providers", providers([
              spec(["kind", "memory", "values", S.jm(held)]),
              spec(["kind", "hashicorp", "addr", "https://vault.test", "token", "x"])
            ])}])}])

        assert S.getprop(ProjectName.direct(client, S.jm(["path", "/thing"])), "ok") == true
        auth_is(hd(api(r)), "VOCAB01", if(length(ids) > 1, do: "VOCAB02", else: ""))
      end
    end

    # ELIXIR-ONLY. sekreto keeps per-chain state in an Agent started with
    # `Agent.start_link`, so it is LINKED to whichever process built the
    # client. A client constructed in a process that later exits ABNORMALLY
    # leaves a dead Agent, and the next lookup EXITS with `:noproc` rather
    # than raising - which is neither a miss nor a provider error, and would
    # crash the calling process instead of failing the operation. The feature
    # catches that exit and rebuilds the chain once.
    test "active: a dead provider cell is rebuilt rather than crashing the op" do
      r = recorder()
      parent = self()

      {builder, ref} =
        spawn_monitor(fn ->
          client =
            sdk(r, [{"feature",
              secrets([{"providers",
                providers([spec(["kind", "memory", "values", S.jm([@credkey, "CELLKEY01"])])])}])}])

          send(parent, {:client, self(), client})
          Process.sleep(20)
          exit(:boom)
        end)

      # A builder that crashes says why; one still building after a minute is
      # a slow runner's construction, which took over ten seconds on a loaded
      # macOS runner.
      client =
        receive do
          {:client, ^builder, c} ->
            c

          {:DOWN, ^ref, :process, ^builder, reason} ->
            flunk("the builder process exited before handing the client back: " <> inspect(reason))
        after
          60_000 -> flunk("the builder process never handed the client back")
        end

      Process.demonitor(ref, [:flush])

      # Wait for the owner's exit to take the Agent with it, and prove it
      # did: without a dead cell this test asserts nothing.
      cell = S.getprop(Secrets.feature(client), "_sekreto").state
      wait_dead(cell, 100)
      refute Process.alive?(cell), "the provider cell did not die, so this test is inert"

      res = ProjectName.direct(client, S.jm(["path", "/thing"]))

      assert S.getprop(res, "ok") == true,
             "a dead provider cell must not fail the operation: " <> inspect(res)

      assert length(api(r)) == 1
      auth_is(hd(api(r)), "CELLKEY01")
    end
  end

  # ACCESS-TOKEN EXCHANGE.
  #
  # The shape these tests pin: what the chain resolves is a REFRESH token,
  # which is POSTed to a token endpoint for a short-lived ACCESS token; the
  # access token is what the credential header carries; and when the API
  # answers 401 the client refreshes it and tries the same request again,
  # once.
  #
  # A LIVE client throughout. Test mode is deliberately excluded here - it
  # refreshes nothing, which is the subject of its own test at the end.
  describe "secrets exchange" do
    if @noauth, do: @describetag(skip: @noauth)
    if @keyless, do: @describetag(skip: @keyless)

    @refresh "REFRESH01"

    defp exchange_sdk(r, xextra \\ [], extra \\ []) do
      x = S.jm(["active", true])
      Enum.each(xextra, fn {k, v} -> S.setprop(x, k, v) end)

      fopts =
        secrets([
          {"name", "refresh_token"},
          {"providers", providers([S.jm(["kind", "env", "prefix", @envprefix])])},
          {"exchange", x}
        ])

      sdk(r, [{"feature", fopts} | extra])
    end

    test "the refresh token refreshes an access token, and the request carries it" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder()
      ProjectName.direct(exchange_sdk(r), S.jm(["path", "/thing"]))

      assert length(token(r)) == 1, "expected exactly one token refresh"

      assert S.getprop(ProjectName.Json.parse(hd(token(r)).body), "refresh_token") == @refresh,
             "the refresh token is sent in the request field"

      assert hd(token(r)).redirect == "manual", "the exchange must follow no redirect"

      assert length(api(r)) == 1
      auth_is(hd(api(r)), "ACCESS01")
    end

    test "an explicit refresh option wins over the chain" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", "FROMCHAIN")

      r = recorder()

      # Pinned, since a scheme holding `refresh` is exchanged where its definition says.
      ProjectName.direct(exchange_sdk(r, [{"url", @base <> "/auth/token"}], [{"refresh", "EXPLICIT01"}]),
        S.jm(["path", "/thing"]))

      assert S.getprop(ProjectName.Json.parse(hd(token(r)).body), "refresh_token") == "EXPLICIT01"
    end

    # The exchange side of the same invariant: the ACCESS token the refresh
    # refreshes is held in feature state too. `refresh/2` is a second writer of the
    # credential, so the rule is pinned at this seam as well as at the plain
    # resolution above.
    test "a refreshed access token lives in feature state, never in the options map" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder()
      client = exchange_sdk(r)
      before = held(client, @credid)

      ProjectName.direct(client, S.jm(["path", "/thing"]))

      # CONTROL: refreshed once, sent once, carrying what was refreshed.
      assert length(token(r)) == 1, "expected exactly one token refresh"
      assert length(api(r)) == 1
      auth_is(hd(api(r)), "ACCESS01")
      assert Secrets.credential(client) == "ACCESS01"

      after_ = held(client, @credid)

      assert after_ == before,
             "the token refresh changed options." <> @credid <> " from " <> inspect(before) <>
               " to " <> inspect(after_)

      refute credential?(after_, "ACCESS01"),
             "the refreshed access token was published into the options map"

      refute credential?(after_, @refresh),
             "the refresh token was published into the options map"
    end

    test "one refresh serves many requests" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder()
      client = exchange_sdk(r)
      ProjectName.direct(client, S.jm(["path", "/one"]))
      ProjectName.direct(client, S.jm(["path", "/two"]))
      ProjectName.direct(client, S.jm(["path", "/three"]))

      assert length(token(r)) == 1, "a token still working must not be refreshed"
      assert length(api(r)) == 3
    end

    test "a 401 refreshes the token and retries the SAME request" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder(%{api: [401, 200]})
      res = ProjectName.direct(exchange_sdk(r), S.jm(["path", "/thing"]))

      assert length(token(r)) == 2, "expected a second token refresh"
      assert length(api(r)) == 2, "expected the request to be retried"

      auth_is(Enum.at(api(r), 0), "ACCESS01")
      # The retry must carry the NEW token, not the spent one.
      auth_is(Enum.at(api(r), 1), "ACCESS02")

      assert S.getprop(res, "ok") == true, "the caller sees the successful retry"
    end

    test "a token refreshed on a refusal is placed as prepare_auth places it" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder(%{api: [401, 200]})
      ProjectName.direct(exchange_sdk(r, [], cred(nil, "PASS01")), S.jm(["path", "/thing"]))

      assert length(api(r)) == 2, "expected the request to be retried"
      auth_is(Enum.at(api(r), 0), "ACCESS01", "PASS01")
      auth_is(Enum.at(api(r), 1), "ACCESS02", "PASS01")
    end

    # Whichever scheme the client chose, the re-placed token is what
    # prepare_auth places with it as the credential.
    test "a token refreshed on a refusal is re-placed as prepare_auth places it for the same options" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)
      found = S.getprop(ProjectName.Config.shared_config(), "schemes")
      schemes = if S.islist(found), do: for(i <- 0..(S.size(found) - 1)//1, do: S.getelem(found, i)), else: []

      # The client's own scheme, then each other one placing a credential
      # where the primary does, chosen by name.
      auths =
        [{S.jm([]), @scheme.ids}] ++
          for s <- schemes,
              S.getprop(s, "name") not in ["", nil, @scheme.name],
              S.getprop(s, "kind") in ["apikey", "bearer", "basic"],
              ProjectName.Omni.where_of(s) == @credin,
              do: {S.jm(["scheme", S.getprop(s, "name")]), ProjectName.Omni.slot_ids(s)}

      at = fn ids, values ->
        values
        |> Enum.zip(ids ++ [nil, nil])
        |> Enum.flat_map(fn
          {v, id} when v != nil and id != nil -> [{ProjectName.Omni.id_home(id), v}]
          _ -> []
        end)
      end

      Enum.each(auths, fn {auth, ids} ->
        r = recorder(%{api: [401, 200]})
        sdkopts = at.(ids, [nil, "PASS01"]) ++ [{"auth", S.clone(auth)}]
        ProjectName.direct(exchange_sdk(r, [], sdkopts), S.jm(["path", "/thing"]))

        prepared = S.jm([])
        Enum.each(sdkopts ++ at.(ids, ["ACCESS02", "PASS01"]), fn {k, v} -> S.setpath(prepared, k, S.clone(v)) end)
        fetchdef = ProjectName.prepare(ProjectName.test(nil, keyed(prepared)), S.jm(["path", "/"]))
        expected = placed(S.getprop(fetchdef, "url"), S.getprop(fetchdef, "headers"))

        assert Enum.at(api(r), 1).auth == expected,
               "auth " <> S.jsonify(auth) <> ": the re-placed token differs from prepare_auth's"
      end)

      IO.puts("\nsecrets: re-placed #{length(auths)} refreshed token(s) in the #{@credin} " <>
                "as prepareAuth places one")
    end

    # The refresh grant renews a token past its expires_in before it is sent,
    # as the client grant does, and keeps one still in its life.
    test "a token past its expires_in is renewed before it is sent, and one in its life is not" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder(%{expires: 3600})
      client = exchange_sdk(r)
      ProjectName.direct(client, S.jm(["path", "/one"]))
      ProjectName.direct(client, S.jm(["path", "/two"]))
      assert length(token(r)) == 1, "a token still in its life was refreshed"

      r = recorder(%{expires: 1})
      client = exchange_sdk(r)
      ProjectName.direct(client, S.jm(["path", "/one"]))
      before = length(token(r))
      Process.sleep(1100)
      ProjectName.direct(client, S.jm(["path", "/two"]))
      renewed = length(token(r)) - before
      assert renewed > 0, "an expired token went out instead of a new one"

      Enum.each(token(r), fn call ->
        assert S.getprop(ProjectName.Json.parse(call.body), "refresh_token") == @refresh,
               "the renewal sends the refresh token"
      end)

      assert length(api(r)) == 2, "the renewal waited for a refusal"
      auth_is(Enum.at(api(r), 1), "ACCESS0" <> Integer.to_string(length(token(r))))
      IO.puts("\nsecrets: refresh grant renewed #{renewed} token(s) on expiry")
    end

    test "a new refresh token an answer gives is the one sent next, until the store changes its own" do
      sent_as = fn request, token -> S.jsonify(S.jm([request, token]), S.jm(["indent", 0])) end

      [held, uncached] =
        for cache <- [true, false] do
          System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

          # An endpoint that takes each refresh token once, and answers with the next.
          takes = for token <- [@refresh, "ROTATED01", "ROTATED02", "REFRESH02"], do: sent_as.("refresh_token", token)
          beside = fn body, i -> if body == Enum.at(takes, i), do: ["refresh_token", "ROTATED0#{i + 1}"] end

          r = recorder(%{api: [401, 200, 401, 200, 401, 200], beside: beside})
          client = exchange_sdk(r, [], [{"feature.secrets.cache", cache}])
          got = for path <- ["/one", "/two"], do: ProjectName.direct(client, S.jm(["path", path]))
          assert Enum.all?(got, &(S.getprop(&1, "ok") == true)), "a request failed: " <> wire(r)
          assert Enum.map(token(r), & &1.body) == Enum.take(takes, 3)

          said = ProjectName.Utility.clean(ProjectName.get_root_ctx(client), "sent ROTATED01, then ROTATED02")
          refute String.contains?(said, "ROTATED0"), "the diagnostics leaked a refresh token: " <> said

          if not cache do
            System.put_env(@envprefix <> "REFRESH_TOKEN", "REFRESH02")
            assert S.getprop(ProjectName.direct(client, S.jm(["path", "/three"])), "ok") == true
            assert Enum.map(token(r), & &1.body) == takes, "the store's new token was not sent"
          end

          length(got)
        end

      # What each kind of request sends next, by what the answer holds.
      kinds = [
        {"refresh", ["refresh", "NEXT01"], "NEXT01"},
        {"refreshToken", ["refreshToken", "NEXT01", "refresh_token", "OTHER01"], "NEXT01"},
        {"refreshToken", ["refresh_token", "NEXT01"], "NEXT01"},
        {"refresh_token", ["refresh_token", ""], @refresh},
        {"api_key", ["api_key", "OTHER01", "refresh_token", "OTHER01"], @refresh}
      ]

      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      for {request, answer, next} <- kinds do
        r = recorder(%{api: [401, 200], beside: fn _body, _i -> answer end})
        ProjectName.direct(exchange_sdk(r, [{"request", request}]), S.jm(["path", "/thing"]))
        assert Enum.map(token(r), & &1.body) == [sent_as.(request, @refresh), sent_as.(request, next)]
      end

      IO.puts("\nsecrets: rotated refresh tokens: sent next #{held} of 2, with cache off #{uncached} of 2, " <>
                "a changed store's 1 of 1, another kind's kept #{Enum.count(kinds, &(elem(&1, 2) == @refresh))} of 2")
    end

    # exchange.url is the token endpoint and path is not read, and a client
    # cannot be built with a url that is not absolute http(s).
    test "exchange.url is the token endpoint, and one not absolute http(s) is refused" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      url = "https://auth.example.com/auth/token"
      r = recorder()
      client = exchange_sdk(r, [{"url", url}, {"path", "not/here"}])
      ProjectName.direct(client, S.jm(["path", "/thing"]))

      assert Enum.map(token(r), & &1.url) == [url], "the refresh did not go to exchange.url: " <> wire(r)
      assert length(api(r)) == 1, "expected one API call: " <> wire(r)
      assert String.starts_with?(hd(api(r)).url, @base <> "/"), "the API left the base: " <> wire(r)
      auth_is(hd(api(r)), "ACCESS01")

      spare = recorder()

      bad = ["auth/token", "/auth/token", "ftp://auth.example.com/token", "https://",
             "auth.example.com/token", "http://?x"]

      Enum.each(bad, fn b ->
        message =
          try do
            exchange_sdk(spare, [{"url", b}])
            ""
          rescue
            e -> Exception.message(e)
          end

        assert String.contains?(message, "feature.secrets") and String.contains?(message, "url:" <> b),
               "exchange.url #{b} was not refused at construction: " <> message
      end)

      IO.puts("\nsecrets: exchange.url refreshed #{length(token(r))} token(s) at its endpoint, " <>
                "and construction refused #{length(bad)} url(s)")
    end

    test "the retry happens once, not in a loop" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      # Every API call is refused: a second 401 on a token refreshed moments ago
      # is a real failure, and spinning on it would hang instead of failing.
      r = recorder(%{api: [401]})
      ProjectName.direct(exchange_sdk(r), S.jm(["path", "/thing"]))

      assert length(api(r)) == 2, "exactly one retry"
      assert length(token(r)) == 2
    end

    # A body that is read once goes out again only from a fresh copy; the calls
    # after it carry the renewed token either way.
    test "a refused stream goes out again from a fresh copy, or not at all" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      stream = fn ->
        {:ok, left} = Agent.start_link(fn -> ["FILE"] end)

        once =
          Stream.resource(fn -> nil end, fn _ ->
            case Agent.get_and_update(left, &{&1, []}) do
              [] -> {:halt, nil}
              given -> {given, nil}
            end
          end, fn _ -> nil end)

        fn acc, fun -> Enumerable.reduce(once, acc, fun) end
      end

      sent = fn given ->
        r = recorder(%{api: [401, 200]})
        {:ok, bodies} = Agent.start_link(fn -> [] end)

        fetch = fn url, fetchdef ->
          if not String.ends_with?(url, "/" <> r.path) do
            body = S.getprop(fetchdef, "body")
            Agent.update(bodies, &(&1 ++ [if(body == nil, do: "none", else: Enum.join(body))]))
          end

          r.fetch.(url, fetchdef)
        end

        client = exchange_sdk(%{r | fetch: fetch})
        ctx = ProjectName.Context.new(S.jm(["opname", "direct"]), S.getprop(client, "_rootctx"))
        fetchdef = ProjectName.prepare(client, S.jm(["path", "/thing"]))
        Enum.each([{"method", "PUT"} | given], fn {k, v} -> S.setprop(fetchdef, k, v) end)
        {res, err} = ProjectName.Utility.fetcher(ctx, S.getprop(fetchdef, "url"), fetchdef)
        {client, r, Agent.get(bodies, & &1), res, err}
      end

      {_, r, bodies, res, nil} = sent.([{"body", stream.()}, {"reopen", stream}])
      assert {S.getprop(res, "status"), bodies, length(token(r))} == {200, ["FILE", "FILE"], 2}
      assert auth_is(Enum.at(api(r), 1), "ACCESS02")

      {client, r, bodies, _, err} = sent.([{"body", stream.()}])
      assert {err && err.code, bodies, length(token(r))} == {"binary_source_spent", ["FILE"], 2}
      assert String.contains?(err.msg, "(status 401)"), err.msg
      ProjectName.direct(client, S.jm(["path", "/thing"]))
      assert length(token(r)) == 2
      assert auth_is(Enum.at(api(r), 1), "ACCESS02")

      {_, _, bodies, res, nil} = sent.([])
      assert {S.getprop(res, "status"), bodies} == {200, ["none", "none"]}
    end

    test "a status outside exchange.statuses is not an expiry" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder(%{api: [403]})
      ProjectName.direct(exchange_sdk(r), S.jm(["path", "/thing"]))

      assert length(api(r)) == 1, "403 is not in the default statuses"
      assert length(token(r)) == 1
    end

    test "exchange.statuses is configurable" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder(%{api: [403, 200]})
      ProjectName.direct(exchange_sdk(r, [{"statuses", S.jt([403])}]), S.jm(["path", "/thing"]))

      assert length(api(r)) == 2, "403 was declared an expiry"
    end

    test "the endpoint and the request and response field names are configurable" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder(%{response: "token", path: "oauth/grant"})

      client =
        exchange_sdk(r, [
          {"path", "oauth/grant"},
          {"request", "grant"},
          {"response", "token"}
        ])

      ProjectName.direct(client, S.jm(["path", "/thing"]))

      assert length(token(r)) == 1

      assert String.ends_with?(hd(token(r)).url, "/oauth/grant"),
             "the token endpoint is relative to base: " <> hd(token(r)).url

      assert S.getprop(ProjectName.Json.parse(hd(token(r)).body), "grant") == @refresh
      auth_is(hd(api(r)), "ACCESS01")
    end

    test "an explicit credential is used before anything is refreshed" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      # A caller who already holds an access token should use it; expiry is
      # what moves them onto the exchange, and the API is what says so.
      r = recorder()
      ProjectName.direct(exchange_sdk(r, [], cred("HELDTOKEN01")), S.jm(["path", "/thing"]))

      assert token(r) == [], "nothing needed refreshing"
      auth_is(hd(api(r)), "HELDTOKEN01")
    end

    test "a held credential that has expired falls through to the exchange" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder(%{api: [401, 200]})
      ProjectName.direct(exchange_sdk(r, [], cred("STALETOKEN01")), S.jm(["path", "/thing"]))

      auth_is(Enum.at(api(r), 0), "STALETOKEN01")
      auth_is(Enum.at(api(r), 1), "ACCESS01")
    end

    test "no refresh token anywhere is an error, not an unauthenticated call" do
      r = recorder()
      res = ProjectName.direct(exchange_sdk(r), S.jm(["path", "/thing"]))

      assert S.getprop(res, "ok") == false, "expected a failure, got: " <> inspect(res)
      assert err_message(res) =~ "no refresh token"

      assert api(r) == [],
             "a request must not go out unauthenticated because the chain was empty: " <> wire(r)
    end

    test "a failing token endpoint surfaces the API refusal, not a spin" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      # The first refresh succeeds; the second (after the 401) does not.
      r = recorder(%{api: [401], tokenfail: 2})
      res = ProjectName.direct(exchange_sdk(r), S.jm(["path", "/thing"]))

      assert res != nil, "the caller got an answer rather than a hang"
      assert length(api(r)) == 1, "no retry after a failed refresh"
    end

    # Real listeners and the feature's own transport: a stub follows nothing.
    test "a redirect answering the exchange is a failure, and nothing follows it" do
      other =
        listener(:other, fn _path -> {200, nil, ~s({"access_token":"ELSEWHERE01"})} end)

      away = "http://127.0.0.1:#{elem(other, 1)}/api/auth/token"
      answers = [{307, away}, {308, away}, {302, away}, {307, "/api/moved/token"}]

      try do
        results =
          Enum.map(answers, fn {status, location} ->
            origin =
              listener(:origin, fn
                "/api/auth/token" -> {status, location, ""}
                _ -> {200, nil, ~s({"access_token":"MOVED01"})}
              end)

            base = "http://127.0.0.1:#{elem(origin, 1)}/api"

            client =
              ProjectName.new(keyed(S.jm([
                "base", base,
                "allow", S.jm(["op", allowed()]),
                "refresh", @refresh,
                "feature",
                secrets([
                  {"name", "refresh_token"},
                  # Pinned, since a scheme holding `refresh` is exchanged where its definition says.
                  {"exchange", S.jm(["active", true, "url", base <> "/auth/token"])}
                ])
              ])))

            res = ProjectName.direct(client, S.jm(["path", "/thing"]))
            :gen_tcp.close(elem(origin, 0))

            seen = received([])
            elsewhere = Enum.filter(seen, &(elem(&1, 0) == :other))

            followed =
              Enum.filter(seen, &(elem(&1, 0) == :origin and elem(&1, 2) != "/api/auth/token"))

            message = err_message(res)
            want = "token exchange failed: #{status} from #{base}/auth/token"
            {status, location, String.contains?(message, want), message, elsewhere ++ followed}
          end)

        refused = Enum.count(results, &elem(&1, 2))
        leaked = Enum.flat_map(results, &elem(&1, 4))
        IO.puts("\nsecrets: exchange refused #{refused} redirect(s), #{length(leaked)} followed")

        for {status, location, ok, message, sent} <- results do
          assert sent == [], "#{status} to #{location}: followed by #{inspect(sent)}"
          assert ok, "#{status} to #{location}: not a failed exchange: #{message}"
        end

        assert refused == length(answers)
      after
        :gen_tcp.close(elem(other, 0))
      end
    end

    test "with the option, a redirect on the exchange's own origin is followed, and no other" do
      other =
        listener(:other, fn _path -> {200, nil, ~s({"access_token":"ELSEWHERE01"})} end)

      {:ok, answer} = Agent.start_link(fn -> {307, ""} end)

      origin =
        listener(:origin, fn
          "/api/auth/token" -> Tuple.append(Agent.get(answer, & &1), "")
          _ -> {200, nil, ~s({"access_token":"MOVED01"})}
        end)

      at = "http://127.0.0.1:#{elem(origin, 1)}"
      base = at <> "/api"
      away = "http://127.0.0.1:#{elem(other, 1)}/api/auth/token"
      sent = ~s({"refresh_token":"#{@refresh}"})

      # Each case: the status, the Location, and the target the exchange is
      # asked again at, or nil where the redirect is refused.
      cases = [
        {307, "/api/moved/token", "/api/moved/token"},
        {308, at <> "/api/moved/token", "/api/moved/token"},
        # A Location of a query alone keeps the path that answered.
        {307, "?step=2", "/api/auth/token?step=2"},
        {307, away, nil},
        {302, "/api/moved/token", nil},
        {307, "/api/auth/token", nil}
      ]

      try do
        results =
          Enum.map(cases, fn {status, location, path} ->
            Agent.update(answer, fn _ -> {status, location} end)

            client =
              ProjectName.new(keyed(S.jm([
                "base", base,
                "allow", S.jm(["op", allowed()]),
                "refresh", @refresh,
                "feature",
                secrets([
                  {"name", "refresh_token"},
                  # Pinned, since a scheme holding `refresh` is exchanged where its definition says.
                  {"exchange", S.jm(["active", true, "redirect", "same-origin", "url", base <> "/auth/token"])}
                ])
              ])))

            res = ProjectName.direct(client, S.jm(["path", "/thing"]))
            seen = received([])
            mine = for {:origin, m, p, b} <- seen, do: {m, p, b}
            exchanged = Enum.count(mine, &(elem(&1, 1) == "/api/auth/token"))
            followed = Enum.reject(mine, &(elem(&1, 1) == "/api/auth/token"))
            elsewhere = Enum.count(seen, &(elem(&1, 0) == :other))
            message = err_message(res)
            want = "token exchange failed: #{status} from #{base}/auth/token"

            verdict =
              cond do
                path != nil and S.getprop(res, "ok") == true and length(followed) == 2 and
                    hd(followed) == {"POST", path, sent} ->
                  :followed

                path == nil and followed == [] and String.contains?(message, want) ->
                  :refused

                true ->
                  {:wrong, status, location, message, followed}
              end

            {verdict, location, exchanged, elsewhere}
          end)

        followed = Enum.count(results, &(elem(&1, 0) == :followed))
        refused = Enum.count(results, &(elem(&1, 0) == :refused))
        elsewhere = results |> Enum.map(&elem(&1, 3)) |> Enum.sum()
        wrong = for {{:wrong, _, _, _, _} = w, _, _, _} <- results, do: w
        {_, _, looped, _} = List.keyfind(results, "/api/auth/token", 1)

        IO.puts("\nsecrets: exchange opt-in followed #{followed} redirect(s) " <>
          "on its own origin, refused #{refused}, #{elsewhere} elsewhere")

        assert elsewhere == 0, "the exchange reached another origin"
        assert wrong == []
        assert followed == 3
        assert refused == 3
        # A redirect to itself stops at the hop limit.
        assert looped == 6
      after
        :gen_tcp.close(elem(origin, 0))
        :gen_tcp.close(elem(other, 0))
        Agent.stop(answer)
      end
    end

    # An answer read for its token or handed on is kept; each other one is let
    # go once.
    test "an answer the feature does not hand on is let go, once" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      run = fn xextra, reply ->
        t = :ets.new(:secrets_let_go, [:public, :ordered_set])
        released = :counters.new(16, [])

        fetch = fn url, _fetchdef ->
          path = url |> String.replace_prefix(@base, "") |> String.split("?") |> hd()
          seen = :ets.tab2list(t)
          n = length(seen) + 1
          {status, location, err} = reply.(path, Enum.count(seen, &(elem(&1, 1) == path)) + 1)
          :ets.insert(t, {n, path, status})

          {S.jm([
             "status", status,
             "statusText", "X",
             "headers", if(location, do: S.jm(["location", location]), else: S.jm([])),
             "json", fn -> S.jm(["access_token", "ACCESS0#{n}", "ok", status < 400]) end,
             "cancel", fn -> :counters.add(released, n, 1) end
           ]), err}
        end

        x = S.jm(["active", true])
        Enum.each(xextra, fn {k, v} -> S.setprop(x, k, v) end)

        fopts =
          secrets([
            {"name", "refresh_token"},
            {"providers", providers([S.jm(["kind", "env", "prefix", @envprefix])])},
            {"exchange", x}
          ])

        # The project may give every client a prefix, which the paths below leave out.
        opts = [{"feature", fopts}, {"path", S.jm(["prefix", ""])}]
        ProjectName.direct(sdk(%{fetch: fetch}, opts), S.jm(["path", "/thing"]))

        t
        |> :ets.tab2list()
        |> Enum.map_join(", ", fn {n, path, status} -> "#{status} #{path}: #{:counters.get(released, n)}" end)
      end

      retried = run.([], fn path, k -> {if(path == "/thing" and k == 1, do: 401, else: 200), nil, nil} end)

      refused =
        run.([], fn
          "/thing", _ -> {401, nil, nil}
          _, 1 -> {200, nil, nil}
          _, _ -> {500, nil, nil}
        end)

      moved =
        run.([{"redirect", "same-origin"}], fn
          "/auth/token", _ -> {307, "/api/moved/token", nil}
          _, _ -> {200, nil, nil}
        end)

      beside =
        run.([], fn
          "/auth/token", _ -> {200, nil, ProjectName.Error.new("boom", "boom")}
          _, _ -> {200, nil, nil}
        end)

      assert Enum.join(["retried: " <> retried, "refused: " <> refused, "moved: " <> moved,
                        "beside: " <> beside], "\n") ==
               Enum.join([
                 "retried: 200 /auth/token: 0, 401 /thing: 1, 200 /auth/token: 0, 200 /thing: 0",
                 "refused: 200 /auth/token: 0, 401 /thing: 0, 500 /auth/token: 1",
                 "moved: 307 /auth/token: 1, 200 /moved/token: 0, 200 /thing: 0",
                 "beside: 200 /auth/token: 1"
               ], "\n")
    end

    test "an exchange answer json does not read is let go, once" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      run = fn shape ->
        released = :counters.new(1, [])

        fetch = fn url, _fetchdef ->
          if String.contains?(url, "/auth/token") do
            token = S.jm(["access_token", "ACCESS01"])

            a = S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]),
                      "cancel", fn -> :counters.add(released, 1, 1) end])

            case shape do
              "data" ->
                S.setprop(a, "body", token)

              "read by its json" ->
                S.setprop(a, "body", "not-used")
                S.setprop(a, "json", fn -> token end)

              _ ->
                S.setprop(a, "stream", Stream.map([""], & &1))
            end

            {a, nil}
          else
            {S.jm(["status", 200, "statusText", "OK", "headers", S.jm([]), "body", "not-used",
                   "json", fn -> S.jm(["ok", true]) end]), nil}
          end
        end

        fopts =
          secrets([
            {"name", "refresh_token"},
            {"providers", providers([S.jm(["kind", "env", "prefix", @envprefix])])},
            {"exchange", S.jm(["active", true])}
          ])

        res = ProjectName.direct(sdk(%{fetch: fetch}, [{"feature", fopts}]), S.jm(["path", "/thing"]))
        {S.getprop(res, "ok") == true, :counters.get(released, 1)}
      end

      {reader_ok, reader} = run.("a reader")
      {data_ok, data} = run.("data")
      {json_ok, json} = run.("read by its json")

      assert not reader_ok and data_ok and json_ok,
             "the token is taken from data or json, not a reader"

      assert "a reader #{reader}, data #{data}, read by its json #{json}" ==
               "a reader 1, data 1, read by its json 0"
    end

    test "auth switched off suppresses the credential, refusal or not" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      # `auth.active: false` is the way to send no credential at all. A
      # refusal of a deliberately unauthenticated request is not an expired
      # token: refreshing it and retrying would transmit exactly the credential
      # the caller suppressed.
      r = recorder(%{api: [401]})
      ProjectName.direct(exchange_sdk(r, [], [{"auth", ProjectName.Omni.auth_off()}]), S.jm(["path", "/thing"]))

      assert length(api(r)) == 1, "a suppressed request must not be retried"
      assert hd(api(r)).auth == nil, "no credential may be sent when auth is suppressed"
      assert token(r) == [], "a suppressed request must not refresh a token either"
    end

    test "exchange off leaves the feature exactly as it was" do
      System.put_env(@credenv, "PLAINKEY01")

      r = recorder()
      ProjectName.direct(sdk(r, [{"feature", envchain()}]), S.jm(["path", "/thing"]))

      assert token(r) == []
      auth_is(hd(api(r)), "PLAINKEY01")
    end

    test "test mode refreshes nothing and needs no token endpoint" do
      System.put_env(@envprefix <> "REFRESH_TOKEN", @refresh)

      r = recorder()

      client =
        ProjectName.test(S.jm([]), keyed(S.jm([
          "base", @base,
          "allow", S.jm(["op", allowed()]),
          "system", S.jm(["fetch", r.fetch]),
          "feature",
          secrets([
            {"name", "refresh_token"},
            {"providers", providers([S.jm(["kind", "env", "prefix", @envprefix])])},
            {"exchange", S.jm(["active", true])}
          ])
        ])))

      ProjectName.direct(client, S.jm(["path", "/thing"]))

      assert calls(r) == [], "test mode must not do IO"

      # A deterministic placeholder, so offline suites need no configuration.
      assert Secrets.credential(client) == "test-access_token"
    end
  end

  # The client-credentials grant: a form body, the client's own Basic
  # credentials, and the token renewed on a refusal or once its life is spent.
  describe "secrets client credentials" do
    if @noauth, do: @describetag(skip: @noauth)
    if @keyless, do: @describetag(skip: @keyless)

    @clientid "CLIENT01"
    # Each half is form-encoded before the pair is joined: the colon, the
    # slash and the space must not reach the Basic value as they are.
    @clientsecret "S3CR:ET/01 x"
    @clientpair "CLIENT01:S3CR%3AET%2F01+x"
    @grantform "grant_type=client_credentials"

    # A store of its own, so the options the caller set do not carry the pair.
    defp client_store do
      %{
        lookup: fn
          "client.id" -> @clientid
          "client.secret" -> @clientsecret
          _ -> nil
        end,
        describe: fn -> "client:test" end
      }
    end

    defp grant_feature(xextra, chain \\ nil) do
      x = S.jm(["active", true, "grant", "client_credentials"])
      Enum.each(xextra, fn {k, v} -> S.setprop(x, k, v) end)
      secrets([{"providers", providers(chain || [client_store()])}, {"exchange", x}])
    end

    defp grant_sdk(r, xextra \\ [], extra \\ []), do: sdk(r, extra ++ [{"feature", grant_feature(xextra)}])

    # Every refresh was the grant: this form body, and the client's own Basic
    # credentials. Answers how many there were.
    defp granted(r, body, basic, what) do
      for c <- token(r) do
        assert c.ctype == "application/x-www-form-urlencoded", what <> ": form-encoded"
        assert c.authz == "Basic " <> Base.encode64(basic), what <> ": the client's Basic credentials"
        assert c.body == body, what <> ": the form body, got " <> inspect(c.body)
        assert c.redirect == "manual", what <> ": no redirect followed"
      end

      length(token(r))
    end

    # The exchange the set these options meet declares, from the first of its
    # schemes that declares one; nil where none does.
    defp declared_exchange(extra) do
      meets = S.jm(["base", @base])
      Enum.each(extra, fn {k, v} -> S.setpath(meets, k, v) end)

      ProjectName.Omni.set_of(meets)
      |> ProjectName.Omni.schemes_of()
      |> Enum.map(&S.getprop(&1, "exchange"))
      |> Enum.find(&S.ismap/1)
    end

    # A value as a form body writes it, by the rules URLSearchParams follows.
    defp form(value) do
      value
      |> URI.encode(&(&1 in ?0..?9 or &1 in ?A..?Z or &1 in ?a..?z or &1 in ~c"*-._"))
      |> String.replace("%20", "+")
    end

    test "the grant refreshes a token with the client's own credentials, renewed on a refusal and on expiry" do
      path = S.jm(["path", "/thing"])

      r = recorder()
      res = ProjectName.direct(grant_sdk(r, [], [{"client.scope", "payments:read accounts"}]), path)
      assert S.getprop(res, "ok") == true, "grant: " <> err_message(res)
      assert length(token(r)) == 1, "grant: one refresh"
      refreshed = granted(r, @grantform <> "&scope=payments%3Aread+accounts", @clientpair, "with a scope")
      assert length(api(r)) == 1
      auth_is(hd(api(r)), "ACCESS01")

      r = recorder(%{expires: 3600})
      client = grant_sdk(r)
      ProjectName.direct(client, path)
      ProjectName.direct(client, S.jm(["path", "/next"]))
      assert length(token(r)) == 1, "a token still in its life is not refreshed"
      refreshed = refreshed + granted(r, @grantform, @clientpair, "without a scope")
      auth_is(Enum.at(api(r), 1), "ACCESS01")

      explicit = [{"client.id", "EXPLICITID01"}, {"client.secret", "EXPLICITSECRET01"}]
      # The pair can meet a set whose scheme declares its own exchange: the refresh goes there.
      exchange = declared_exchange(explicit)
      url = if exchange, do: S.getprop(exchange, "url")
      r = recorder(%{path: token_path(url)})
      client = grant_sdk(r, [], explicit)
      res = ProjectName.direct(client, path)
      assert S.getprop(res, "ok") == true, "explicit options: " <> err_message(res)
      assert length(token(r)) == 1, "explicit options: one refresh"
      if url != nil, do: assert(hd(token(r)).url == url)
      scope = if exchange, do: S.getprop(exchange, "scope")
      body = if is_binary(scope), do: @grantform <> "&scope=" <> form(scope), else: @grantform
      refreshed = refreshed + granted(r, body, "EXPLICITID01:EXPLICITSECRET01", "explicit options")
      assert Sekreto.getfrom(Secrets.sekreto(client), "options", "client.id") == "EXPLICITID01"

      r = recorder(%{api: [401, 200]})
      res = ProjectName.direct(grant_sdk(r), path)
      assert S.getprop(res, "ok") == true, "the retried request succeeds"
      assert length(token(r)) == 2, "a refusal refreshes the token"
      assert length(api(r)) == 2, "the request is retried"
      auth_is(Enum.at(api(r), 1), "ACCESS02")
      refreshed = refreshed + granted(r, @grantform, @clientpair, "on a refusal")
      refusal = length(token(r)) - 1

      r = recorder(%{expires: 1})
      client = grant_sdk(r)
      ProjectName.direct(client, path)
      Process.sleep(1100)
      ProjectName.direct(client, path)
      assert length(token(r)) == 2, "an expired token is renewed before it is sent"
      assert length(api(r)) == 2, "the renewal waits for no refusal"
      auth_is(Enum.at(api(r), 1), "ACCESS02")
      refreshed = refreshed + granted(r, @grantform, @clientpair, "on expiry")
      expiry = length(token(r)) - 1

      r = recorder()
      res = ProjectName.direct(sdk(r, [{"feature", grant_feature([], [])}]), path)
      assert S.getprop(res, "ok") == false, "no client credentials fails the request"

      assert err_message(res) =~
               "no client credentials: the provider chain has no 'client.id', " <>
                 "and " <> ProjectName.Option.feature_path("secrets", "exchange.clientid") <> " is unset"

      assert calls(r) == [], "nothing went out: " <> wire(r)

      # No system.fetch: a supplied one is the caller's, and is not guarded.
      # Nothing listens on port 9, so a refresh the guard let through fails
      # there.
      prior = System.get_env("VOXGIG_GETONLY_GUARD")
      System.put_env("VOXGIG_GETONLY_GUARD", "TRUE")

      res =
        try do
          ProjectName.direct(
            ProjectName.new(keyed(S.jm([
              "base", "http://127.0.0.1:9/api",
              "allow", S.jm(["op", allowed()]),
              "feature", grant_feature([])
            ]))),
            path
          )
        after
          if prior,
            do: System.put_env("VOXGIG_GETONLY_GUARD", prior),
            else: System.delete_env("VOXGIG_GETONLY_GUARD")
        end

      assert S.getprop(res, "ok") == false
      assert err_message(res) =~ "[GET-ONLY GUARD] blocked POST /api/auth/token"
      getonly = 1

      # Refreshed, refused, and the second refresh fails: the refusal is the
      # answer. Then the first refresh fails.
      r = recorder(%{api: [401], tokenfail: 2})
      client = grant_sdk(r)
      failed = ProjectName.direct(client, path)
      assert length(token(r)) == 2
      assert S.getprop(failed, "ok") == false
      rb = recorder(%{tokenfail: 1})
      broken = ProjectName.direct(grant_sdk(rb), path)
      assert err_message(broken) =~ "token exchange failed: 500"

      basic = Base.encode64(@clientpair)
      rootctx = S.getprop(client, "_rootctx")
      cleaned = ProjectName.Feature.clean(rootctx, "id #{@clientid}, secret #{@clientsecret}, basic #{basic}")

      surfaces = [
        S.jsonify(ProjectName.options(client)),
        err_message(failed),
        err_message(broken),
        to_string(cleaned)
      ]

      leaks =
        Enum.count(surfaces, fn text ->
          Enum.any?([@clientid, @clientsecret, basic], &String.contains?(text, &1))
        end)

      assert leaks == 0, "a client credential was carried out: " <> inspect(surfaces)

      IO.puts(
        "\nsecrets: client credentials grant refreshed #{refreshed} token(s), renewed #{refusal} on a " <>
          "refusal and #{expiry} on expiry, refused #{getonly} under GET-only, #{leaks} leak(s)"
      )
    end
  end

  # What the caller set under the scheme's name: one that a call passes is kept,
  # and one of the client's options gives way to a credential the client holds.
  describe "secrets beside a credential the caller set" do
    if @noauth, do: @describetag(skip: @noauth)
    if @keyless, do: @describetag(skip: @keyless)

    @states [:option, :empty, :key, :token]

    # A client: the key as its option with the feature off, or the feature on
    # with a chain that resolves nothing, the key, or a refresh token that gets
    # one.
    defp client_in(r, :option, extra), do: sdk(r, cred("HELDKEY01", "PASS01") ++ extra)
    defp client_in(r, state, extra), do: sdk(r, [{"feature", secrets(chained(state))} | extra])

    defp chained(:empty), do: [{"providers", providers([])}]
    defp chained(:key), do: [{"providers", providers([working("HELDKEY01")])}]

    defp chained(:token) do
      [{"name", "refresh_token"}, {"providers", providers([working("REFRESH01", "refresh_token")])},
       {"exchange", S.jm(["active", true])}]
    end

    # A value that went out as a credential is one the cleaned copies mask.
    defp registered?(client, value) do
      cleaned = ProjectName.Utility.clean(ProjectName.get_root_ctx(client), value)
      not String.contains?(cleaned, value)
    end

    test "what a call passes itself goes out as passed, and its refusal refreshes nothing" do
      kept =
        for state <- @states, {at, value} = way <- ProjectName.Omni.ways(owned(), "OWN01") do
          r = recorder(%{api: [401]})
          client = client_in(r, state, [])

          calls =
            if @credin == "query",
              do: [{"query", S.jm([credname(), "OWN01"])}, {"path", "/thing?" <> credname() <> "=OWN01"}],
              else: [{"ctrl", S.jm([at, value])}, {at, value}]

          for {key, part} <- calls do
            args = S.jm(["path", "/thing"])
            S.setprop(args, key, part)
            ProjectName.direct(client, args)
          end

          # A query argument is not the call's own.
          argued = @credin != "query"
          if argued, do: operate(client, owned(), [credname(), "OWN01"])

          assert token(r) == [], "#{state}: a token was refreshed"
          assert length(api(r)) == if(argued, do: 3, else: 2), "#{state}: a refusal was retried"

          for call <- api(r) do
            assert carried(call, owned()) == "OWN01",
                   "#{state}: #{ProjectName.Omni.shown_way(way)}: #{call.url} #{inspect(call.headers)}"
          end
        end

      own = if(@credin == "query", do: 2, else: 3) * length(kept)
      IO.puts("secrets: the call's own #{@credin} kept on #{length(List.flatten(kept))} of #{own} request(s)")
    end

    test "what the client sets gives way to a credential the client holds, and to nothing else" do
      # A query argument does as the client's own parameter.
      argued = if @credin == "query", do: [{[], [credname(), "OWN01"]}], else: []
      cases = Enum.map(ProjectName.Omni.ways(owned(), "OWN01"), &{[&1], []}) ++ argued

      placed =
        for on <- [true, false], state <- @states, {set, match} <- cases do
          r = recorder(%{api: [401]})
          off = if on, do: [], else: [{"auth", ProjectName.Omni.auth_off()}]
          client = client_in(r, state, set ++ off)
          operate(client, owned(), match)

          shown = Enum.map_join(set, ", ", &ProjectName.Omni.shown_way/1)
          which = "auth #{if(on, do: "on", else: "off")}, #{state}: #{shown}"
          refreshed = on and state == :token
          held = on and state != :empty
          assert length(token(r)) == if(refreshed, do: 2, else: 0), which
          assert length(api(r)) == if(refreshed, do: 2, else: 1), which
          assert match == [] or held != registered?(client, "OWN01"), which <> ": registered"

          for {call, i} <- Enum.with_index(api(r)) do
            pass = if state == :option, do: "PASS01", else: ""

            if held,
              do: credential_is(carried(call, owned()), if(refreshed, do: "ACCESS0#{i + 1}", else: "HELDKEY01"), pass),
              else: assert(carried(call, owned()) == "OWN01", which <> ": #{call.url} #{inspect(call.headers)}")

            held
          end
        end

      placed = List.flatten(placed)
      replaced = Enum.count(placed, & &1)
      IO.puts("secrets: the client's #{@credin} sent on #{length(placed) - replaced} request(s), replaced on #{replaced}")
    end
  end

  # With the feature active the auth step leaves no mark, since the
  # credential is placed later, at the transport: a refusal reads as the
  # server sent it.
  describe "secrets refusal" do
    if @noauth, do: @describetag(skip: @noauth)
    if @keyless, do: @describetag(skip: @keyless)

    if @uncalled, do: @tag(skip: @uncalled)

    test "reads bare with the feature active" do
      refused = fn env, fextra, statuses ->
        Enum.each(env, fn {k, v} -> System.put_env(@envprefix <> k, v) end)
        r = recorder(%{api: statuses})
        client = sdk(r, [{"feature", envchain(fextra)}])
        msg = drive(client, fn _ -> api(r) != [] end)
        Enum.each(env, fn {k, _v} -> System.delete_env(@envprefix <> k) end)

        assert msg =~ ~r/request: 401: [^:]*$/, "expected a bare message, got: " <> msg
        r
      end

      r = refused.([{@credkey, "BAREKEY01"}], [], [401])
      auth_is(hd(api(r)), "BAREKEY01")
      resolved = 1

      r =
        refused.([{"REFRESH_TOKEN", "BAREREFRESH01"}],
          [{"name", "refresh_token"}, {"exchange", S.jm(["active", true])}], [401, 401])

      assert length(token(r)) == 2, "expected the first refresh and one on the refusal"
      assert length(api(r)) == 2, "expected the request to be retried once"
      auth_is(Enum.at(api(r), 1), "ACCESS02")
      refreshed = 1

      r = refused.([], [], [401])
      assert hd(api(r)).auth == nil, "nothing resolved, yet a credential went out"
      none = 1

      IO.puts(
        "\nsecrets: 401 bare with a resolved credential: #{resolved}, " <>
          "after a refresh: #{refreshed}, with none: #{none}"
      )
    end
  end

  # ---- listeners -----------------------------------------------------------

  # A listener on 127.0.0.1 that answers by `route` and sends the test
  # {:req, tag, method, path, body} for each request. {socket, port}.
  # Off by the config where it declares no auth, else by the auth.active
  # option: either way the feature places no credential, refreshes no token and
  # retries nothing.
  describe "secrets with auth off" do
    test "places no credential and refreshes no token" do
      off = if @noauth, do: [], else: [{"auth", ProjectName.Omni.auth_off()}]
      secrets = ["OFFKEY01", "OFFKEY02", "OFFREFRESH01", "ACCESS01"]
      # The credential prepare_auth places, or a header or the URL holding a secret.
      carries = fn c ->
        c.auth != nil or Enum.any?(secrets, &String.contains?(c.url <> "\n" <> c.values, &1))
      end

      # The credential at the option the API's first scheme binds.
      bound =
        case ProjectName.Omni.credential_id() do
          nil -> []
          id -> [{ProjectName.Omni.id_home(id), "OFFKEY02"}]
        end

      home = &ProjectName.Omni.id_home/1

      # An unnamed exchange names its secret as with auth on, by the scheme's
      # credential option, or not at all where the API declares no scheme.
      scenarios = [
        {"a key the chain resolves", [{@credkey, "OFFKEY01"}], [], [], [200]},
        {"an explicit credential", [], bound, [], [200]},
        {"a refusal", [{"REFRESH_TOKEN", "OFFREFRESH01"}], [],
         [{"name", "refresh_token"}, {"exchange", S.jm(["active", true])}], [401]},
        {"an unnamed refresh exchange", [], [{home.("refresh"), "OFFREFRESH01"}],
         [{"exchange", S.jm(["active", true])}], [401]},
        {"an unnamed client credentials exchange", [],
         [{home.("client.id"), "OFFKEY01"}, {home.("client.secret"), "OFFKEY02"}],
         [{"exchange", S.jm(["active", true, "grant", "client_credentials"])}], [401]}
      ]

      {sent, refreshed} =
        Enum.reduce(scenarios, {[], 0}, fn {what, env, extra, fextra, statuses}, {sent, refreshed} ->
          Enum.each(env, fn {k, v} -> System.put_env(@envprefix <> k, v) end)
          r = recorder(%{api: statuses})
          client = sdk(r, [{"feature", envchain(fextra)} | extra ++ off])
          ProjectName.direct(client, S.jm(["path", "/thing"]))
          Enum.each(env, fn {k, _v} -> System.delete_env(@envprefix <> k) end)

          assert length(api(r)) == 1, what <> ": a request was retried with auth off"
          assert token(r) == [], what <> ": a token was refreshed with auth off"
          refute Enum.any?(api(r), carries), what <> ": a credential was sent with auth off: " <> wire(r)
          assert Secrets.credential(client) == "", what <> ": the feature resolved a credential with auth off"

          {sent ++ api(r), refreshed + length(token(r))}
        end)

      IO.puts(
        "\nsecrets: auth off by " <> if(@noauth, do: "config", else: "option") <> ": " <>
          "#{length(sent)} request(s), #{Enum.count(sent, carries)} credential(s), #{refreshed} token(s)"
      )

      unnamed = Enum.count(scenarios, fn {what, _, _, _, _} -> String.starts_with?(what, "an unnamed") end)
      IO.puts("secrets: auth off with an unnamed exchange: #{unnamed} client(s) built")
    end
  end

  # ---- sets of schemes -----------------------------------------------------


  @rawkinds ["apikey", "bearer"]
  @refreshing ["client", "refresh"]

  # A set test whose set this SDK lacks says so by name, and passes.
  defp set_skip(why), do: IO.puts("SKIP secrets: " <> why)

  defp schemes_of(set), do: ProjectName.Omni.schemes_of(set)

  defp several_keys?(set) do
    members = schemes_of(set)
    length(members) > 1 and Enum.all?(members, &(S.getprop(&1, "kind") in @rawkinds))
  end

  # Whether each record of a set has an environment name of its own.
  defp apart?(set) do
    ids = ProjectName.Omni.set_ids(set)
    length(Enum.uniq(Enum.map(ids, &env_of/1))) == length(ids)
  end

  defp alone?(set, kind) do
    case schemes_of(set) do
      [one] -> S.getprop(one, "kind") == kind
      _ -> false
    end
  end

  defp exchanging?(set, kind),
    do: alone?(set, kind) and S.ismap(S.getprop(hd(schemes_of(set)), "exchange"))

  defp formed(scheme, value) do
    prefix = S.getpath(scheme, "auth.prefix")
    where = ProjectName.Omni.where_of(scheme)
    if where == "header" and is_binary(prefix) and prefix != "", do: prefix <> " " <> value, else: value
  end

  defp env_of(id), do: @envprefix <> (id |> String.replace(".", "_") |> String.upcase())

  # Options naming the set, with each value at its option.
  defp named(set, entries \\ []) do
    opts = S.jm(["auth", S.jm(["scheme", S.getprop(set, "name")])])
    Enum.each(entries, fn {id, value} -> S.setpath(opts, ProjectName.Omni.id_home(id), value) end)
    opts
  end

  # An operation that declares the scheme's name as an argument, which its match
  # gives or not, through the steps it takes to its response.
  defp operate(client, scheme, match \\ []) do
    utility = ProjectName.get_utility(client)
    {where, name} = {ProjectName.Omni.where_of(scheme), ProjectName.Omni.sent_as(scheme)}
    arg = S.jm(["name", name, "orig", name, "kind", where])

    point =
      S.jm(["parts", S.jt(["thing"]), "args", S.jm(["params", S.jt([]), where, S.jt([arg])]),
            "params", S.jt([]), "alias", S.jm([]), "transform", S.jm([])])

    given = S.jm(["opname", "load", "point", point, "reqmatch", S.jm(match)])
    ctx = S.getprop(utility, "make_context").(given, ProjectName.get_root_ctx(client))

    for step <- ["make_spec", "make_request"] do
      {_, err} = S.getprop(utility, step).(ctx)
      if err != nil, do: raise(err)
    end
  end

  # A live client of these options as written, sending through the recorder.
  defp set_client(r, base, opts) do
    S.setprop(opts, "base", base)
    S.setprop(opts, "allow", S.jm(["op", allowed()]))
    S.setprop(opts, "system", S.jm(["fetch", r.fetch]))
    ProjectName.new(ProjectName.Omni.at_path(opts))
  end

  # The path of an exchange URL, as the recorder matches it.
  defp token_path(nil), do: "auth/token"
  defp token_path(url), do: String.trim_leading(URI.parse(url).path || "", "/")

  describe "secrets sets" do
    if @noauth, do: @describetag(skip: @noauth)
    if @keyless, do: @describetag(skip: @keyless)

    # Records that meet as environment names share a variable there.
    test "each record of a set of several schemes is asked of the chain by its own id" do
      set = Enum.find(ProjectName.Omni.sets(), &(several_keys?(&1) and apart?(&1)))

      if set == nil do
        set_skip("no set of this SDK sends several schemes that each place a key")
      else
        ids = ProjectName.Omni.set_ids(set)
        ids |> Enum.with_index() |> Enum.each(fn {id, i} -> System.put_env(env_of(id), "CHAINED0#{i}") end)

        try do
          r = recorder()
          opts = named(set)
          S.setprop(opts, "feature", envchain())
          res = ProjectName.direct(set_client(r, @base, opts), S.jm(["path", "/thing"]))
          assert S.getprop(res, "ok") == true, err_message(res)

          for scheme <- schemes_of(set) do
            id = hd(ProjectName.Omni.slot_ids(scheme))
            want = formed(scheme, "CHAINED0#{Enum.find_index(ids, &(&1 == id))}")
            assert carried(hd(api(r)), scheme) == want, S.getprop(scheme, "name")
          end

          seen(1, length(ids))
          seen(2, 1)
        after
          Enum.each(ids, &System.delete_env(env_of(&1)))
        end
      end
    end

    test "feature.secrets.name is refused where the chosen set asks for several records" do
      case Enum.find(ProjectName.Omni.sets(), &(length(schemes_of(&1)) > 1)) do
        nil ->
          set_skip("every set of this SDK holds one scheme")

        set ->
          opts = named(set)
          S.setprop(opts, "feature", envchain([{"name", "zzname"}]))
          err = assert_raise ProjectName.Error, fn -> ProjectName.test(nil, ProjectName.Omni.at_path(opts)) end
          assert err.code == "secrets_name", Exception.message(err)
          assert String.contains?(Exception.message(err), "'" <> S.getprop(set, "name") <> "'")
      end
    end

    test "a Basic set asks the chain for its user and its password by their ids" do
      case Enum.find(ProjectName.Omni.sets(), &alone?(&1, "basic")) do
        nil ->
          set_skip("no set of this SDK sends HTTP Basic alone")

        set ->
          [scheme] = schemes_of(set)
          [user, pass | _] = ProjectName.Omni.slot_ids(scheme)
          System.put_env(env_of(user), "CHAINUSER01")
          System.put_env(env_of(pass), "CHAINPASS01")

          try do
            r = recorder()
            opts = named(set)
            S.setprop(opts, "feature", envchain())
            res = ProjectName.direct(set_client(r, @base, opts), S.jm(["path", "/thing"]))
            assert S.getprop(res, "ok") == true, err_message(res)
            assert carried(hd(api(r)), scheme) == formed(scheme, Base.encode64("CHAINUSER01:CHAINPASS01"))
            seen(1, 2)
            seen(3, 1)
          after
            System.delete_env(env_of(user))
            System.delete_env(env_of(pass))
          end
      end
    end

    test "the signer asks the chain for its key by each record's id" do
      set = Enum.find(ProjectName.Omni.sets(), &alone?(&1, "hmac"))
      hmac = S.getprop(S.getprop(ProjectName.Config.shared_config(), "feature"), "hmac")

      if set == nil or hmac == nil do
        set_skip("no set of this SDK signs alone with the hmac feature generated")
      else
        [scheme] = schemes_of(set)
        [id, secret | _] = ProjectName.Omni.slot_ids(scheme)
        header = String.downcase(to_string(S.getpath(scheme, "hmac.header") || "authorization"))
        {given, sent} = signed_by(set, header, named(set, [{id, "SIGNID01"}, {secret, "SIGNSECRET01"}]))
        System.put_env(env_of(id), "SIGNID01")
        System.put_env(env_of(secret), "SIGNSECRET01")

        try do
          withchain = named(set)
          S.setprop(withchain, "feature", envchain())
          {chained, withchain} = signed_by(set, header, withchain)
          # With the exchange on, the set has no scheme to place a refreshed token:
          # it refreshes none, and its request goes out signed as before.
          exchanging = named(set, [{id, "SIGNID01"}, {secret, "SIGNSECRET01"}])
          S.setprop(exchanging, "refresh", "REFRESH01")
          S.setprop(exchanging, "feature", secrets([{"exchange", S.jm(["active", true])}]))
          {exchanged, exchanging} = signed_by(set, header, exchanging)

          assert is_binary(given) and given != "", "the signer signed nothing with its key given"
          assert chained == given
          assert exchanged == given, "with the exchange on, the signing set did not sign as without it"

          sent = sent ++ withchain ++ exchanging
          secret? = fn value -> Enum.any?(["SIGNID01", "SIGNSECRET01", "ACCESS"], &String.contains?(to_string(value), &1)) end

          beside =
            for headers <- sent, {name, value} <- headers, name != header, name == "authorization" or secret?.(value),
                do: name

          assert length(sent) == 3, "expected one request of each client"
          assert beside == [], "a header beside the signature carried a credential: " <> Enum.join(beside, ", ")

          IO.puts("secrets: signed #{length(sent)} request(s) in #{header}, " <>
                    "#{length(beside)} credential header(s) beside it")
          seen(1, 2)
          seen(4, 1)
        after
          System.delete_env(env_of(id))
          System.delete_env(env_of(secret))
        end
      end
    end

    test "a client scheme spends the caller's token first, then refreshes with its declared exchange" do
      case Enum.find(ProjectName.Omni.sets(), &exchanging?(&1, "client")) do
        nil ->
          set_skip("no set of this SDK sends a client credentials scheme with a declared exchange")

        set ->
          [scheme] = schemes_of(set)
          exchange = S.getprop(scheme, "exchange")
          url = S.getprop(exchange, "url")
          r = recorder(%{api: [401, 200], path: token_path(url), response: S.getprop(exchange, "response") || "access_token"})

          opts =
            named(set, [
              {S.getpath(scheme, "slot.token"), "CALLER01"},
              {S.getpath(scheme, "slot.id"), "CLIENT01"},
              {S.getpath(scheme, "slot.secret"), "SECRET01"}
            ])

          S.setprop(opts, "feature", secrets([{"providers", providers([])}, {"exchange", S.jm(["active", true])}]))
          res = ProjectName.direct(set_client(r, "http://grant.test/api", opts), S.jm(["path", "/thing"]))
          assert S.getprop(res, "ok") == true, err_message(res)
          sent = api(r)
          assert length(sent) == 2, "expected the refused request and its retry: " <> wire(r)
          assert carried(Enum.at(sent, 0), scheme) == formed(scheme, "CALLER01")
          assert carried(Enum.at(sent, 1), scheme) == formed(scheme, "ACCESS01")
          refreshed = token(r)
          assert length(refreshed) == 1, "expected one refresh, on the refusal: " <> wire(r)
          if url != nil, do: assert(hd(refreshed).url == url)
          assert String.starts_with?(to_string(hd(refreshed).body), "grant_type=client_credentials"), inspect(hd(refreshed).body)
          assert hd(refreshed).authz == "Basic " <> Base.encode64("CLIENT01:SECRET01")
          seen(5, 1)
      end
    end

    test "a refresh scheme asks the chain for its refresh token by that record's id" do
      set =
        Enum.find(ProjectName.Omni.sets(), fn set ->
          exchanging?(set, "refresh") and is_binary(S.getpath(hd(schemes_of(set)), "slot.refresh"))
        end)

      if set == nil do
        set_skip("no set of this SDK sends a refresh scheme with a declared exchange")
      else
        [scheme] = schemes_of(set)
        exchange = S.getprop(scheme, "exchange")
        path = token_path(S.getprop(exchange, "url"))
        response = S.getprop(exchange, "response") || "access_token"
        tok = S.getpath(scheme, "slot.token")
        refresh = S.getpath(scheme, "slot.refresh")
        field = S.getprop(exchange, "request") || "refresh_token"

        refreshed = fn ->
          r = recorder(%{api: [401, 200], path: path, response: response})
          opts = named(set, [{tok, "CALLER01"}])
          S.setprop(opts, "feature", envchain([{"exchange", S.jm(["active", true])}]))
          res = ProjectName.direct(set_client(r, "http://grant.test/api", opts), S.jm(["path", "/thing"]))
          assert S.getprop(res, "ok") == true, err_message(res)
          sent = api(r)
          assert length(sent) == 2, "expected the refused request and its retry: " <> wire(r)
          assert carried(Enum.at(sent, 0), scheme) == formed(scheme, "CALLER01")
          assert carried(Enum.at(sent, 1), scheme) == formed(scheme, "ACCESS01")
          assert length(token(r)) == 1, "expected one refresh, on the refusal: " <> wire(r)
          S.getprop(ProjectName.Json.parse(hd(token(r)).body), field)
        end

        System.put_env(env_of(refresh), "CHAINREFRESH01")
        System.put_env(env_of(tok), "WRONGREFRESH01")

        try do
          assert refreshed.() == "CHAINREFRESH01"
          seen(6, 1)

          # Where the chain holds it under the credential's name alone, as 5.1.0
          # asked for it, the exchange still finds it.
          System.delete_env(env_of(refresh))
          System.put_env(env_of(tok), "OLDREFRESH01")
          assert refreshed.() == "OLDREFRESH01"
          seen(7, 1)
        after
          System.delete_env(env_of(refresh))
          System.delete_env(env_of(tok))
        end
      end
    end

    # The feature places what it resolved at the transport, so the wire is read.
    test "each value given in code reaches its own scheme where two records meet as environment names" do
      set = Enum.find(ProjectName.Omni.sets(), &(several_keys?(&1) and not apart?(&1)))

      if set == nil do
        set_skip("no set of this SDK sends two keys whose records meet as environment names")
      else
        ids = ProjectName.Omni.set_ids(set)
        r = recorder()
        opts = named(set, ids |> Enum.with_index() |> Enum.map(fn {id, i} -> {id, "GIVEN0#{i}"} end))
        S.setprop(opts, "feature", secrets([{"providers", providers([])}]))
        res = ProjectName.direct(set_client(r, @base, opts), S.jm(["path", "/thing"]))
        assert S.getprop(res, "ok") == true, err_message(res)

        for scheme <- schemes_of(set) do
          id = hd(ProjectName.Omni.slot_ids(scheme))
          want = formed(scheme, "GIVEN0#{Enum.find_index(ids, &(&1 == id))}")
          assert carried(hd(api(r)), scheme) == want, S.getprop(scheme, "name")
        end

        seen(8, length(ids))
      end
    end

    test "each client scheme asks for its token with the scope its own exchange declares" do
      sets =
        Enum.filter(ProjectName.Omni.sets(), fn set ->
          scope = if alone?(set, "client"), do: S.getpath(hd(schemes_of(set)), "exchange.scope")
          is_binary(scope) and scope != ""
        end)

      if sets == [] do
        set_skip("no set of this SDK sends a client scheme whose exchange declares a scope")
      else
        for set <- sets do
          [scheme] = schemes_of(set)
          exchange = S.getprop(scheme, "exchange")
          r = recorder(%{path: token_path(S.getprop(exchange, "url")), response: S.getprop(exchange, "response") || "access_token"})
          opts = named(set, [{S.getpath(scheme, "slot.id"), "CLIENT01"}, {S.getpath(scheme, "slot.secret"), "SECRET01"}])
          S.setprop(opts, "feature", secrets([{"providers", providers([])}, {"exchange", S.jm(["active", true])}]))
          res = ProjectName.direct(set_client(r, "http://grant.test/api", opts), S.jm(["path", "/thing"]))
          assert S.getprop(res, "ok") == true, err_message(res)
          refreshed = token(r)
          assert length(refreshed) == 1, S.getprop(set, "name") <> ": " <> wire(r)
          body = to_string(hd(refreshed).body)
          assert URI.decode_query(body)["scope"] == S.getprop(exchange, "scope"), S.getprop(set, "name") <> ": " <> body
          seen(9, 1)
        end
      end
    end

    test "a set the chain resolves in part is asked again on the next request" do
      sets =
        Enum.filter(ProjectName.Omni.sets(), fn set ->
          members = schemes_of(set)

          length(members) == 2 and
            Enum.any?(members, &(S.getprop(&1, "kind") in @refreshing and S.ismap(S.getprop(&1, "exchange")))) and
            Enum.any?(members, &(S.getprop(&1, "kind") in @rawkinds))
        end)

      if sets == [] do
        set_skip("no set of this SDK sends a key beside a scheme that refreshes its token")
      else
        for set <- sets do
          members = schemes_of(set)
          refresher = Enum.find(members, &(S.getprop(&1, "kind") in @refreshing))
          key = Enum.find(members, &(S.getprop(&1, "kind") in @rawkinds))
          keyenv = env_of(hd(ProjectName.Omni.slot_ids(key)))
          exchange = S.getprop(refresher, "exchange")
          name = S.getprop(set, "name")

          given =
            if S.getprop(refresher, "kind") == "client",
              do: [{S.getpath(refresher, "slot.id"), "CLIENT01"}, {S.getpath(refresher, "slot.secret"), "SECRET01"}],
              else: [{S.getpath(refresher, "slot.refresh"), "REFRESH01"}]

          r = recorder(%{path: token_path(S.getprop(exchange, "url")), response: S.getprop(exchange, "response") || "access_token"})
          System.delete_env(keyenv)

          try do
            opts = named(set, given)
            S.setprop(opts, "feature", envchain([{"exchange", S.jm(["active", true])}]))
            client = set_client(r, "http://grant.test/api", opts)
            first = ProjectName.direct(client, S.jm(["path", "/one"]))
            System.put_env(keyenv, "LATEKEY01")
            second = ProjectName.direct(client, S.jm(["path", "/two"]))

            assert S.getprop(first, "ok") == true, name <> ": " <> err_message(first)
            assert S.getprop(second, "ok") == true, name <> ": " <> err_message(second)
            sent = api(r)
            assert length(sent) == 2, name <> ": expected two requests: " <> wire(r)
            assert carried(Enum.at(sent, 0), key) == nil, name
            assert carried(Enum.at(sent, 1), key) == formed(key, "LATEKEY01"), name <> ": the second request"
            assert carried(Enum.at(sent, 1), refresher) == formed(refresher, "ACCESS01"), name
            seen(10, 1)
          after
            System.delete_env(keyenv)
          end
        end
      end
    end

    # As prepare_auth has it for the options' own credentials: what the caller
    # sets stands in for the scheme it names, and under the first set's name
    # gives way to another set the chain resolves.
    test "what the caller sets goes out beside a set the chain resolves in part, and not beside another" do
      sets = ProjectName.Omni.sets()
      first = Enum.flat_map(Enum.take(sets, 1), &ProjectName.Omni.placers/1)
      raw = Enum.filter(sets, &(apart?(&1) and Enum.all?(schemes_of(&1), fn s -> S.getprop(s, "kind") in @rawkinds end)))
      several = Enum.filter(raw, &(length(schemes_of(&1)) > 1))
      others = Enum.reject(raw, &(first == [] or ProjectName.Omni.shares_name?(first, schemes_of(&1))))

      # The one request of a client of a set, with what the caller set and a
      # chain that holds these options.
      called = fn set, scheme, {at, value}, ids ->
        r = recorder()
        chain = %{lookup: fn id -> if id in ids, do: "CHAINED01" end, describe: fn -> "holding:test" end}
        opts = named(set)
        S.setpath(opts, at, value)
        S.setprop(opts, "feature", secrets([{"providers", providers([chain])}]))
        operate(set_client(r, @base, opts), scheme)
        assert [call] = api(r)
        call
      end

      if several ++ others == [], do: set_skip("no set of this SDK leaves a name for the caller to set")

      for set <- several,
          {scheme, at} <- Enum.with_index(schemes_of(set)),
          way <- ProjectName.Omni.ways(scheme, "CALLER01") do
        rest = List.delete_at(schemes_of(set), at)
        call = called.(set, scheme, way, Enum.flat_map(rest, &ProjectName.Omni.slot_ids/1))
        label = "#{ProjectName.Omni.shown_way(way)}: #{call.url} #{inspect(call.headers)}"
        assert carried(call, scheme) == "CALLER01", label
        for other <- rest, do: assert(carried(call, other) == formed(other, "CHAINED01"), label)
        seen(11, 1)
      end

      for set <- others, scheme <- first, way <- ProjectName.Omni.ways(scheme, "CALLER01") do
        shown = ProjectName.Omni.shown_way(way)
        call = called.(set, scheme, way, ProjectName.Omni.set_ids(set))
        assert carried(call, scheme) == nil, "#{shown} beside the set: #{call.url} #{inspect(call.headers)}"
        seen(12, 1)
        call = called.(set, scheme, way, [])
        assert carried(call, scheme) == "CALLER01", "#{shown}: #{call.url} #{inspect(call.headers)}"
        seen(13, 1)
      end
    end
  end

  # The signature a client of the set sends, signing in test mode with the
  # seams fixed, and the headers of each request, by lower-cased name.
  defp signed_by(set, header, opts) do
    sent = :ets.new(:signed_by, [:public, :duplicate_bag])

    fetch = fn _url, fetchdef ->
      headers = S.getprop(fetchdef, "headers")
      :ets.insert(sent, {:request, Enum.map(S.keysof(headers), &{String.downcase(&1), S.getprop(headers, &1)})})

      {S.jm(["status", 200, "statusText", "OK", "headers", S.jm(["content-type", "application/json"]),
             "json", fn -> S.jm([]) end]), nil}
    end

    feature = S.getprop(opts, "feature") || S.jm([])
    S.setprop(feature, "hmac", S.jm(["active", true]))

    if S.getprop(S.getprop(ProjectName.Config.shared_config(), "feature"), "test") != nil,
      do: S.setprop(feature, "test", S.jm(["active", false]))

    S.setprop(opts, "feature", feature)
    S.setprop(opts, "test", S.jm(["active", true]))
    S.setprop(opts, "base", "http://sign.test")
    S.setprop(opts, "path", S.jm(["prefix", "", "suffix", ""]))
    S.setpath(opts, "auth.scheme", S.getprop(set, "name"))
    S.setprop(opts, "system", S.jm(["fetch", fetch, "now", 1_664_932_648, "nonce", "n0"]))
    client = ProjectName.new(ProjectName.Omni.at_path(opts))
    ProjectName.direct(client, S.jm(["method", "GET", "path", "/thing"]))

    requests = for {:request, headers} <- :ets.lookup(sent, :request), do: headers
    {_name, signature} = requests |> Enum.concat() |> List.keyfind(header, 0, {header, nil})
    {signature, requests}
  end


  defp listener(tag, route) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)
    parent = self()
    spawn(fn -> listener_loop(listen, tag, route, parent) end)
    {listen, port}
  end

  defp listener_loop(listen, tag, route, parent) do
    with {:ok, sock} <- :gen_tcp.accept(listen) do
      [head | rest] = String.split(listener_read(sock, ""), "\r\n\r\n", parts: 2)
      [request | lines] = String.split(head, "\r\n")
      [method, path | _] = String.split(request, " ") ++ ["", ""]

      length =
        Enum.find_value(lines, "0", fn line ->
          case String.split(line, ":", parts: 2) do
            [name, value] -> if String.downcase(name) == "content-length", do: String.trim(value)
            _ -> nil
          end
        end)

      body = listener_body(Enum.join(rest), sock, String.to_integer(length))
      send(parent, {:req, tag, method, path, body})

      {status, location, answer} = route.(path)
      moved = if location == nil, do: "", else: "Location: #{location}\r\n"

      :gen_tcp.send(sock, "HTTP/1.1 #{status} X\r\n#{moved}Content-Type: application/json\r\n" <>
        "Content-Length: #{byte_size(answer)}\r\nConnection: close\r\n\r\n#{answer}")
      :gen_tcp.close(sock)
      listener_loop(listen, tag, route, parent)
    end
  end

  defp listener_read(sock, acc) do
    if String.contains?(acc, "\r\n\r\n") do
      acc
    else
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, data} -> listener_read(sock, acc <> data)
        _ -> acc
      end
    end
  end

  defp listener_body(got, sock, length) do
    if byte_size(got) >= length do
      got
    else
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, data} -> listener_body(got <> data, sock, length)
        _ -> got
      end
    end
  end

  # Every request the listeners reported, as {tag, method, path, body}.
  defp received(acc) do
    receive do
      {:req, tag, method, path, body} -> received(acc ++ [{tag, method, path, body}])
    after
      200 -> acc
    end
  end

  # ---- template helpers ----------------------------------------------------

  # Run the SDK's own calls until `stop` holds of the last one's failure
  # message, and answer with that message. A call may fail before the
  # transport, which is why several may need running.
  defp drive(client, stop) do
    Enum.find_value(ProjectName.Omni.calls(client), fn call ->
      message = opfail(call)
      if stop.(message), do: message
    end) || flunk("no entity operation reached the transport or the refusal - nothing to assert on")
  end

  # Run an entity op and answer with its failure MESSAGE ("" when it
  # succeeded). An entity op raises by default rather than returning its
  # error, so a fail-closed assertion has to reach the message through the
  # raise.
  defp opfail(op) do
    out = op.()
    if is_exception(out), do: Exception.message(out), else: ""
  rescue
    e -> Exception.message(e)
  end

  defp wait_dead(_pid, 0), do: :ok

  defp wait_dead(pid, n) do
    if Process.alive?(pid) do
      Process.sleep(10)
      wait_dead(pid, n - 1)
    else
      :ok
    end
  end
end
