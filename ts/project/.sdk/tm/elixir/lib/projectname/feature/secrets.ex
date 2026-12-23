# ProjectName SDK secrets feature
#
# Secret access via a vendored @voxgig/sekreto provider chain, and the
# access-token exchange some APIs require on top of it. The elixir port of
# tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, elixir idiom,
# and the same structural choices go made (see tm/go/feature/secrets_feature.go).
#
# The credential option the scheme binds keeps its old meaning: an explicit
# credential given in code. This feature makes it ONE SOURCE among several
# rather than the only one: when active, the credential is resolved through a
# sekreto chain in which the explicit option (when set) is the FIRST
# provider - a `memory` store named `options` - so an explicit value always
# wins, by sekreto's own first-hit rule rather than by special-case logic.
# When the option is unset the remaining providers (env, dotenv, a vault)
# are asked in order, and moving a credential from code to a vault becomes
# a configuration change.
#
# WHERE THE CREDENTIAL LIVES: in FEATURE STATE, never in the options, as in
# every port. A request reads the options from the table make_options built
# when the client was made, so a write there would reach no request. The
# credential the wire sees is identical, because the transport wrapper below
# places it exactly as prepare_auth does.
#
# WHERE RESOLUTION HAPPENS: at the TRANSPORT SEAM, for the same reason go
# resolves there. `direct/2` and `graphql/4` run NO feature hooks at all -
# Main.fragment.ex's `raw_request/2` builds its own ctx and calls
# `Utility.fetcher/3` directly - so a lookup that lived only in a PreSpec
# hook would leave both raw paths sending unauthenticated requests and
# never notice. The fetcher slot on the shared utility node is the ONE
# place every wire path crosses (retry.ex uses the same seam), and it is
# late-bound through `Utility.fetcher/3`, so wrapping it at init is seen by
# every holder.
#
# MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
# op proceeds, unauthenticated if nothing else supplies a credential. A
# provider ERROR (unreachable vault, bad credentials) must FAIL the op: a
# broken vault never degrades into an unauthenticated request. sekreto
# signals an error by RAISING `Sekreto.Error` and a miss by answering nil,
# so every call into the chain is wrapped here and a raise becomes the
# seam's `{nil, err}` - which is how a wrapper refuses a request. Nothing
# from sekreto is ever allowed to escape as a raise: the pipeline's
# tolerance for those is uneven (retry.ex re-raises, the raw path rescues
# only around `prepare`), and a vault outage must be a clean SDK error
# rather than a crash.
#
# EXCHANGE: some APIs will not take a long-lived credential at all. What
# the chain resolves is then a REFRESH token, which buys a short-lived
# ACCESS token from a token endpoint (`exchange.path`, relative to
# options.base); the access token is what every request carries, and when a
# response status in `exchange.statuses` (401) says it is spent the wrapper
# buys another and retries the same request once. Test mode buys nothing
# and answers with a deterministic fake token.
#
# CONCURRENCY. A struct write rewrites the whole node, so each write of this
# feature's state takes the feature's lock, for that write alone. A purchase
# is a flight, as go's is: a request that needs a token while one is being
# bought, or that found it needed one before a purchase ended, takes that
# purchase's token or its error, and a request after it buys again. The chain
# is asked outside every lock, so two concurrent FIRST resolutions may each
# ask it; sekreto's own read cache absorbs that from the second hit onwards.
#
# THE DEAD CELL. `Sekreto.Cell.new/1` is `Agent.start_link`, so the chain's
# state process is LINKED to whichever process built the client. A client
# constructed in a process that later exits ABNORMALLY leaves a dead Agent,
# and every later lookup exits `{:noproc, {GenServer, :call, ...}}` rather
# than raising. That is the sekreto peer of the ETS-heap staleness the
# generated Config module already guards with `usable?/1`, and it is
# handled the same way: the exit is caught, the chain is rebuilt ONCE from
# the specs init kept, and the lookup is retried. A rebuild cannot swallow
# a genuine provider error, because a provider error RAISES and never
# exits. The real fix is `Agent.start` upstream.

defmodule ProjectName.Feature.Secrets do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.Feature, as: F
  alias ProjectName.Option, as: O

  # The elixir sekreto port has no `SpecOf` (go and py both do), so a spec
  # given as SDK option data is built here. The field lists come from the
  # structs themselves, so a field upstream adds is picked up without an
  # edit; `values` and `auth` are the two that are not scalars and are
  # handled by name below.
  @specfields Map.keys(Map.from_struct(%Sekreto.ProviderSpec{}))
  @authfields Map.keys(Map.from_struct(%Sekreto.AuthSpec{}))

  @redirect_max 5

  @grant_client "client_credentials"

  # An env store holds these as CLIENT_ID and CLIENT_SECRET.
  @client_id "client.id"
  @client_secret "client.secret"

  def new do
    f = F.base("secrets", "0.1.0")
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    f
  end

  # Sync by feature contract: build the chain, never look anything up here.
  def init(f, ctx, options) do
    active = F.init_common(f, ctx, options)

    if active do
      # The client's root context: whether auth is on and the starting
      # credential are read through it on every request.
      S.setprop(f, "_rootctx", ctx)

      # What prepare_auth places: the config declares auth only where it
      # places a credential, and the client's scheme gives its kind and
      # placement.
      scheme = O.scheme(ctx)
      declared = O.config_option(ctx, O.entry("auth"))
      S.setprop(f, "_declared", S.ismap(declared))
      S.setprop(f, "_basic", "basic" == S.getprop(scheme, "kind"))

      where = O.walk(scheme, "auth.in")
      S.setprop(f, "_where", if(where in ["query", "cookie"], do: where, else: "header"))
      S.setprop(f, "_credname", H.str_or(O.config_option(ctx, O.entry("auth.name")), "Authorization"))

      # The provider chain is asked for the credential by its option's id.
      name = H.str_or(S.getprop(options, "name"), O.slot_id(scheme) || "")
      S.setprop(f, "_secretname", name)
      S.setprop(f, "_cache", S.getprop(options, "cache") != false)
      S.setprop(f, "_cred", "")
      S.setprop(f, "_refresh", "")
      S.setprop(f, "_clientid", "")
      S.setprop(f, "_clientsecret", "")
      S.setprop(f, "_resolved", false)
      S.setprop(f, "_bought", 0)

      # Exchange config, normalised once. nil when off, so every later
      # decision is a nil check rather than a repeated active test.
      xopts = H.to_map(S.getprop(options, "exchange"))

      exchange =
        if xopts != nil and S.getprop(xopts, "active") == true do
          %{
            grant:
              if(S.getprop(xopts, "grant") == @grant_client, do: @grant_client, else: "refresh_token"),
            path: H.str_or(S.getprop(xopts, "path"), "auth/token"),
            url: H.str_or(S.getprop(xopts, "url"), ""),
            method: H.str_or(S.getprop(xopts, "method"), "POST"),
            request: H.str_or(S.getprop(xopts, "request"), "refresh_token"),
            response: H.str_or(S.getprop(xopts, "response"), "access_token"),
            scope: H.str_or(S.getprop(xopts, "scope"), ""),
            statuses: statuses(S.getprop(xopts, "statuses")),
            retries: intor(S.getprop(xopts, "retries"), 1),
            redirect:
              if(S.getprop(xopts, "redirect") == "same-origin", do: "same-origin", else: "refuse")
          }
        end

      S.setprop(f, "_exchange", exchange)

      # Construction can refuse the chain outright (an unknown kind, a bad
      # store name, a plugin group the model left off). init cannot fail
      # the client the way ts's throwing constructor does, so the failure
      # is kept and the transport gate below refuses to send - which keeps
      # a misconfigured chain fail-closed rather than silently
      # unauthenticated.
      try do
        specs = chain(f, options, xopts, exchange, name)
        plugs = plugins()
        # Kept, because the dead-cell rebuild below needs to construct the
        # SAME chain again without re-reading the options node.
        S.setprop(f, "_specs", specs)
        S.setprop(f, "_plugins", plugs)
        S.setprop(f, "_sekreto", build(f, specs, plugs, S.getprop(f, "_cache")))
      rescue
        err -> S.setprop(f, "_initerr", fail(err))
      catch
        :exit, reason -> S.setprop(f, "_initerr", exitfail(reason))
      end

      # Wrap the transport. The fail-closed gate needs the seam WHENEVER
      # the feature is active - not only when exchanging, as the js
      # reference does - because this port has no awaited PreSpec that can
      # reject an operation, and because the raw paths run no hooks at all.
      utility = S.getprop(ctx, "utility")
      inner = S.getprop(utility, "fetcher")
      S.setprop(utility, "fetcher", fn fctx, url, fd -> transport(f, fctx, url, fd, inner) end)
    end

    nil
  end

  # ---- public accessors ----------------------------------------------------

  # The LIVE Sekreto instance, for callers who want arbitrary secrets or
  # redaction:
  #
  #     Sekreto.get(ProjectName.Feature.Secrets.sekreto(client), "db.password")
  #     Sekreto.redactall(ProjectName.Feature.Secrets.sekreto(client), logline)
  #
  # Never a clone: sekreto holds provider state (caches, vault leases) that
  # has to stay live to be worth anything. nil when this SDK has no secrets
  # feature, or when the feature is inactive.
  def sekreto(client_or_feature) do
    f = feature(client_or_feature)
    if f == nil, do: nil, else: S.getprop(f, "_sekreto")
  end

  # The resolved credential ("" when none) - the state the transport
  # injects. Read here rather than from the options map, which this feature
  # never mutates.
  def credential(client_or_feature) do
    f = feature(client_or_feature)
    if f == nil, do: "", else: getcred(f)
  end

  # The feature node on a client, or nil. Accepts a feature node directly so
  # the accessors above work either way.
  def feature(client) do
    cond do
      client == nil ->
        nil

      S.ismap(client) and S.getprop(client, "name") == "secrets" ->
        client

      S.ismap(client) ->
        features = S.getprop(client, "features")

        if is_list(features) do
          Enum.find(features, fn fe -> S.getprop(fe, "name") == "secrets" end)
        end

      true ->
        nil
    end
  end

  # ---- the chain -----------------------------------------------------------

  defp chain(f, options, xopts, exchange, name) do
    # The explicit credential, when set, is the first store in the chain.
    #
    # WHICH option that is depends on the exchange. Without one, the secret
    # being resolved IS the credential the transport sends, so the option the
    # scheme binds is it. With one, the secret is a REFRESH token, or the
    # client's own id and secret, and that option means the opposite thing -
    # an access token the caller already holds - so the explicit seats belong
    # to the exchange's options, and it is left alone to serve as the starting
    # access token (see hold/1).
    given =
      cond do
        exchange == nil ->
          rootctx = S.getprop(f, "_rootctx")
          [{name, O.slot_option(rootctx, O.scheme(rootctx))}]

        exchange.grant == @grant_client ->
          [{@client_id, S.getprop(xopts, "clientid")},
           {@client_secret, S.getprop(xopts, "clientsecret")}]

        true ->
          [{name, S.getprop(xopts, "refresh")}]
      end

    seated =
      for {key, value} <- given, is_binary(value) and value != "" do
        register(f, value)
        {Sekreto.envkey(key), value}
      end

    first =
      if seated != [] do
        [%Sekreto.ProviderSpec{kind: "memory", name: "options", values: seated}]
      else
        []
      end

    first ++ entries(S.getprop(options, "providers"))
  end

  # Chain entries as the SDK options carry them: a live provider map handed
  # in verbatim, a ProviderSpec struct built by the caller, or spec DATA (a
  # struct node) that this port has to turn into a ProviderSpec itself.
  #
  # NEVER DROPPED. An entry that is none of those - the bare string
  # "hashicorp" where a spec map was meant - used to answer nil and be
  # rejected from the list, so the chain was quietly SHORTER than the
  # options said and the operation went out unauthenticated: fail-open,
  # from a typo. go refuses the same entry at the arm because its slice is
  # typed, and kotlin passes it through so the vendored constructor raises.
  # This port raises here instead, because passing a non-struct through to
  # this Sekreto's `declare/2` names the wrong thing ("unknown provider
  # kind: nil"); the wording is sekreto's own, and the raise lands in
  # init's rescue as `_initerr`, which the transport gate refuses on.
  defp entries(providers) do
    cond do
      S.islist(providers) ->
        n = S.size(providers)

        if n == 0 do
          []
        else
          Enum.map(0..(n - 1), fn i -> entry(S.getelem(providers, i)) end)
        end

      is_list(providers) ->
        Enum.map(providers, &entry/1)

      true ->
        []
    end
  end

  defp entry(value) do
    cond do
      is_struct(value, Sekreto.ProviderSpec) ->
        value

      # Duck-typed, exactly as Sekreto.Provider.provider?/1 is: anything
      # with a one-argument `lookup` joins the chain as it is.
      Sekreto.Provider.provider?(value) ->
        value

      S.ismap(value) ->
        providerspec(value)

      true ->
        raise Sekreto.Error,
          message: "sekreto: not a provider or a provider spec: " <> inspect(value)
    end
  end

  defp providerspec(node) do
    Enum.reduce(H.entries(node), %Sekreto.ProviderSpec{}, fn {k, v}, acc ->
      case field(k, @specfields) do
        nil -> acc
        :values -> %{acc | values: pairs(v)}
        :auth -> %{acc | auth: authspec(v)}
        :kv -> %{acc | kv: v}
        key -> Map.put(acc, key, v)
      end
    end)
  end

  defp authspec(node) do
    if not S.ismap(node) do
      nil
    else
      Enum.reduce(H.entries(node), %Sekreto.AuthSpec{}, fn {k, v}, acc ->
        case field(k, @authfields) do
          nil -> acc
          key -> Map.put(acc, key, v)
        end
      end)
    end
  end

  # A spec key as the struct's own field atom, or nil for a key the struct
  # does not have. `to_existing_atom` never creates one, so unknown option
  # keys cannot grow the atom table.
  defp field(key, allowed) do
    atom =
      try do
        String.to_existing_atom(to_string(key))
      rescue
        ArgumentError -> nil
      end

    if atom != nil and Enum.member?(allowed, atom), do: atom, else: nil
  end

  # `values` is an ORDERED list of {key, value} pairs, not a map: the port
  # is explicit that map order is meaningless on the BEAM, and the memory
  # provider answers in declaration order.
  defp pairs(node) do
    cond do
      S.ismap(node) -> Enum.map(H.entries(node), fn {k, v} -> {to_string(k), tostr(v)} end)
      is_list(node) -> node
      true -> []
    end
  end

  # The plugin DEFINITIONS the model selected for this feature, emitted by
  # Config generically from the catalogue's active `plugin.def` entries.
  # Upstream sekreto's contract since the registry was retired: a kind not
  # passed in `plugins` is unknown to this Sekreto, so the model's choice of
  # plugin groups IS the SDK's provider vocabulary.
  # Config defines feature_plugins/1 only when a plugin group is declared, so
  # the call is by name: a direct one would not compile without it.
  defp plugins do
    config = ProjectName.Config
    defs =
      if Code.ensure_loaded?(config) and function_exported?(config, :feature_plugins, 1),
        do: apply(config, :feature_plugins, ["secrets"]),
        else: []
    if is_list(defs), do: defs, else: []
  end

  # A vault provider's own requests meet the GET-only guard too.
  # The specs may carry option nodes into the chain's Agent, outside the heap.
  defp build(f, specs, plugs, cache) do
    Sekreto.new(S.keep(specs),
      plugins: plugs,
      cache: cache,
      refuse: fn method, url -> refusal(f, method, url) end
    )
  end

  defp refusal(f, method, url) do
    client = S.getprop(f, "client")
    ctx = if client != nil, do: S.getprop(client, "_rootctx"), else: nil
    ProjectName.Utility.getonly_error(ctx, method, url)
  end

  # ---- resolution ----------------------------------------------------------

  # One resolution. A settled HIT is kept only when caching is on
  # (`cache: false` means every resolve asks the chain again); a FAILURE is
  # never kept, so a transient vault outage cannot poison the client
  # permanently - the next operation asks the chain again.
  #
  # A MISS is not kept either, however caching is set. That rule is
  # sekreto's, not this feature's: `A miss is never cached: the next read
  # asks again`, in sekreto's own source. Keeping a settled miss here would
  # override that from the layer above, and a secret provisioned after
  # startup - a mounted file, a policy granted a minute late - would never
  # be picked up for the life of the client. `cache` is about caching a
  # HIT; it was never a promise to keep saying no.
  def resolve(f) do
    initerr = S.getprop(f, "_initerr")

    cond do
      initerr != nil -> {:error, initerr}
      S.getprop(f, "_resolved") == true -> :ok
      true -> resolve_once(f)
    end
  end

  defp resolve_once(f) do
    sek = S.getprop(f, "_sekreto")
    x = S.getprop(f, "_exchange")

    cond do
      sek == nil ->
        :ok

      x != nil and x.grant == @grant_client ->
        with {:ok, id} <- tryget(f, sek, @client_id),
             {:ok, secret} <- tryget(f, S.getprop(f, "_sekreto"), @client_secret) do
          register(f, id)
          register(f, secret)

          F.locked(f, fn ->
            S.setprop(f, "_clientid", tostr(id))
            S.setprop(f, "_clientsecret", tostr(secret))
          end)

          hold(f, x)
        end

      true ->
        case tryget(f, sek, S.getprop(f, "_secretname")) do
          {:error, err} -> {:error, err}
          {:ok, found} -> settle(f, found)
        end
    end
  end

  # The one call into the chain, and the only place a sekreto raise is
  # turned into a value. A dead state Agent EXITS rather than raising, so
  # that case rebuilds the chain once and asks again; a provider error
  # raises, and is returned as an error without a rebuild.
  defp tryget(f, sek, name) do
    try do
      {:ok, Sekreto.tryget(sek, name)}
    rescue
      err -> {:error, chainerr(err)}
    catch
      :exit, {:noproc, _} = reason -> revive(f, name, reason)
      :exit, {:normal, _} = reason -> revive(f, name, reason)
      :exit, reason -> {:error, exitfail(reason)}
    end
  end

  defp revive(f, name, reason) do
    try do
      sek = build(f, S.getprop(f, "_specs"), S.getprop(f, "_plugins"), S.getprop(f, "_cache"))
      F.locked(f, fn -> S.setprop(f, "_sekreto", sek) end)

      try do
        {:ok, Sekreto.tryget(sek, name)}
      rescue
        err -> {:error, chainerr(err)}
      catch
        :exit, _ -> {:error, exitfail(reason)}
      end
    rescue
      err -> {:error, fail(err)}
    catch
      :exit, _ -> {:error, exitfail(reason)}
    end
  end

  # Every value the chain resolves and every token bought can leave through
  # the SDK's diagnostics, so each is registered with the clean utility the
  # moment this feature sees it.
  defp register(f, v) do
    client = S.getprop(f, "client")
    ctx = if client != nil, do: S.getprop(client, "_rootctx"), else: nil
    if is_binary(v) and ctx != nil, do: F.clean_add(ctx, v)
    nil
  end

  defp settle(f, found) do
    register(f, found)
    x = S.getprop(f, "_exchange")

    if x == nil do
      # An UNCACHED miss after an earlier hit is a revocation: the chain now
      # says no provider has the secret, so the resolved value must not keep
      # going out on the wire. (An explicit credential OPTION is never lost
      # here - it seats FIRST in the chain as a memory provider, so the chain
      # HITS while one is set and the miss branch is unreachable.)
      F.locked(f, fn -> S.setprop(f, "_cred", tostr(found)) end)
      # Only a HIT is kept: see resolve/1.
      if found != nil, do: keep(f)
      :ok
    else
      # Exchanging: what the chain resolved is the REFRESH token, kept for
      # every later purchase. A miss is not fatal here - the credential the
      # caller set may already be a usable access token, and the API is what
      # gets to say whether it does.
      F.locked(f, fn -> S.setprop(f, "_refresh", tostr(found)) end)
      hold(f, x)
    end
  end

  defp hold(f, x) do
    {cred, seen} = held(f)

    if cred != "" do
      # A starting access token was supplied. Spend it: if it is stale the
      # API answers with an expiry status and the wrapper buys another,
      # which is the same path expiry takes anyway.
      keep(f)
      :ok
    else
      # No suppression check here: transport/5 returns before resolve/1
      # when auth is off, so a suppressed request never reaches this
      # purchase at all.
      case buy(f, x, seen) do
        {:ok, _token} ->
          keep(f)
          :ok

        {:error, err} ->
          {:error, err}
      end
    end
  end

  # The access token this client already holds: the resolved one, else the
  # credential option the scheme binds; and the purchases ended when it looked.
  defp held(f) do
    F.locked(f, fn ->
      cred = getcred(f)

      if cred != "" do
        {cred, S.getprop(f, "_bought")}
      else
        rootctx = S.getprop(f, "_rootctx")
        k = tostr(O.slot_option(rootctx, O.scheme(rootctx)))
        S.setprop(f, "_cred", k)
        {k, S.getprop(f, "_bought")}
      end
    end)
  end

  defp keep(f) do
    if S.getprop(f, "_cache") == true, do: F.locked(f, fn -> S.setprop(f, "_resolved", true) end)
    nil
  end

  defp getcred(f), do: tostr(S.getprop(f, "_cred"))

  defp expired?(f) do
    at = S.getprop(f, "_renewat")
    is_integer(at) and System.monotonic_time(:millisecond) >= at
  end

  # A failed renewal leaves the token held for the API to judge, as a failed
  # purchase on a refusal does.
  defp renew(f, x) do
    seen = S.getprop(f, "_bought")
    if x != nil and expired?(f), do: buy(f, x, seen)
    nil
  end

  # ---- the transport seam --------------------------------------------------

  # Fail-closed at the ONE seam every wire path crosses. Entity ops,
  # direct/2, graphql/4 and the exchange retries all come through here, so
  # resolving HERE is what gives the raw paths - which run no feature hooks
  # at all - the same credential the entity pipeline gets. A provider ERROR
  # refuses the request with the provider's own error; never an
  # unauthenticated send.
  defp transport(f, ctx, url, fetchdef, inner) do
    x = S.getprop(f, "_exchange")

    if suppressed?(f) do
      # Auth off sends NO credential, as prepare_auth places none. There is
      # then nothing to resolve and nothing to buy: asking the chain could
      # only fail a request that was never going to carry a credential.
      url = reauth(f, url, fetchdef, "")
      inner.(ctx, url, fetchdef)
    else
      case resolve(f) do
        {:error, err} ->
          {nil, err}

        :ok ->
          renew(f, x)

          # Inject the resolved credential into THIS request, where
          # prepare_auth placed the option's; the chain-resolved value
          # lives in feature state instead, so the wrapper places it here -
          # same construction, same suppression rules - and the shared
          # options node stays untouched. A call that passes its own
          # credential header sends that, as prepare_auth leaves it, and buys
          # nothing on its refusal.
          token = getcred(f)
          own = own?(f, ctx)
          url = if token != "" and not own, do: reauth(f, url, fetchdef, token), else: url

          if x == nil or own do
            inner.(ctx, url, fetchdef)
          else
            exchange_loop(f, ctx, url, fetchdef, inner, x, 0)
          end
      end
    end
  end

  # prepare_auth's decision: suppressed where the config declares no auth,
  # and where the caller switched auth off.
  defp suppressed?(f),
    do: S.getprop(f, "_declared") != true or opt(f, "auth.active") == false

  # prepare_auth's first exit: the call passes the credential header itself,
  # under the declared or the run-time name, in any case.
  defp own?(f, ctx) do
    call = S.getpath(ctx, "ctrl.headers")

    S.getprop(f, "_where") == "header" and
      (Enum.any?(ProjectName.Utility.call_args(ctx, "header"), fn {_name, wire, val} ->
         val != nil and cred_header?(f, wire)
       end) or
         (S.ismap(call) and
            Enum.any?(H.entries(call), fn {key, val} -> val != nil and cred_header?(f, key) end)))
  end

  # prepare_auth's other exit: a signing scheme's credential is the signature
  # the hmac feature writes on each attempt.
  defp signs?(f), do: "hmac" == S.getprop(O.scheme(S.getprop(f, "_rootctx")), "kind")

  # The header prepare_auth writes: auth.name, or the declared name, lower-cased.
  defp header_name(f),
    do: String.downcase(H.str_or(opt(f, "auth.name"), S.getprop(f, "_credname")))

  # Whether a header name is the declared one or the run-time one, in any case.
  defp cred_header?(f, key),
    do: String.downcase(to_string(key)) in [String.downcase(S.getprop(f, "_credname")), header_name(f)]

  # Buy a token and try the request again when the API says the current one
  # is spent.
  #
  # The retry places the credential again, because the synchronous
  # prepare_auth placed it before this request left and it carries the token
  # that just failed. Placed the way prepare_auth places it, from the same
  # options auth, so the two cannot drift.
  defp exchange_loop(f, ctx, url, fetchdef, inner, x, attempt) do
    # The credential THIS attempt goes out with, captured before it leaves:
    # it is what tells a stale refusal apart from a fresh one.
    used = getcred(f)

    {res, err} = inner.(ctx, url, fetchdef)

    if err != nil or attempt >= x.retries or not spent?(x, res) do
      {res, err}
    else
      # Another request may have bought a token while this one was in
      # flight. Spend what is current before buying: a second exchange for a
      # token that is already fresh is wasted, and on a provider that
      # invalidates the previous credential on issuance it breaks the first
      # request's own retry.
      seen = S.getprop(f, "_bought")
      current = getcred(f)
      bought = if current != "" and current != used, do: {:ok, current}, else: buy(f, x, seen)

      case bought do
        {:ok, token} ->
          url = reauth(f, url, fetchdef, token)
          exchange_loop(f, ctx, url, fetchdef, inner, x, attempt + 1)

        {:error, _err} ->
          # The purchase failed: answer with the API's own refusal rather
          # than this one. The caller asked for data, and the refusal is the
          # more useful of the two - the exchange error is a symptom.
          {res, err}
      end
    end
  end

  defp spent?(x, res) do
    if not S.ismap(res) do
      false
    else
      status = S.getprop(res, "status")
      is_integer(status) and Enum.member?(x.statuses, status)
    end
  end

  # The credential, written where prepare_auth places it and the way it
  # writes it: a header, the query of the URL it returns, or the cookie. A
  # signing scheme's is its signature, so nothing is written under one.
  defp reauth(f, url, fetchdef, token),
    do: if(signs?(f), do: url, else: place(f, url, fetchdef, token))

  defp place(f, url, fetchdef, token) do
    headers = if S.ismap(fetchdef), do: S.getprop(fetchdef, "headers"), else: nil
    where = S.getprop(f, "_where")

    if where == "query" or where == "cookie" do
      name = H.str_or(opt(f, "auth.name"), S.getprop(f, "_credname"))
      # As prepare_auth: removed with auth off.
      token = if suppressed?(f), do: "", else: token

      cond do
        where == "query" ->
          requery(url, name, token)

        S.ismap(headers) ->
          recookie(headers, name, token)
          url

        true ->
          url
      end
    else
      # As prepare_auth: with auth off the headers go as they are.
      if S.ismap(headers) and not suppressed?(f) and token != "" do
        name = header_name(f)

        # The credential replaces a header of either name, whatever its case,
        # as prepare_auth's does.
        for key <- S.keysof(headers), key != name and cred_header?(f, key) do
          S.delprop(headers, key)
        end

        value = if S.getprop(f, "_basic") == true, do: pair(f, token), else: token

        prefix = opt(f, "auth.prefix")
        prefix = if is_binary(prefix), do: prefix, else: ""
        S.setprop(headers, name, if(prefix != "", do: prefix <> " " <> value, else: value))
      end

      url
    end
  end

  # The URL with the credential's pair in its query, as make_url writes one,
  # holding the token in place of the one the API refused; with no token the
  # pair is taken out.
  defp requery(url, name, token) do
    key = S.escurl(name)
    [base | query] = String.split(url, "?", parts: 2)
    pairs = if query == [], do: [], else: String.split(hd(query), "&")
    ours? = &(hd(String.split(&1, "=", parts: 2)) == key)
    kept = Enum.reject(pairs, ours?)

    kept =
      if token == "",
        do: kept,
        else: List.insert_at(kept, Enum.find_index(pairs, ours?) || length(kept), key <> "=" <> S.escurl(token))

    if kept == [], do: base, else: base <> "?" <> Enum.join(kept, "&")
  end

  # The cookie header as prepare_auth's apply_cookie writes it: the caller's
  # other cookies kept, the credential's replaced, or taken out with no token.
  defp recookie(headers, name, token) do
    existing = S.getprop(headers, "cookie")

    kept =
      if is_binary(existing) and existing != "",
        do: ProjectName.Utility.cookie_keep(existing, [name]),
        else: []

    kept = if token == "", do: kept, else: kept ++ [name <> "=" <> token]

    if kept == [],
      do: S.delprop(headers, "cookie"),
      else: S.setprop(headers, "cookie", Enum.join(kept, "; "))
  end

  # Under Basic the token is the user half: prepare_auth's pair.
  defp pair(f, token) do
    rootctx = S.getprop(f, "_rootctx")
    pass = O.slot_option(rootctx, O.scheme(rootctx), "pass")
    joined = Base.encode64(token <> ":" <> tostr(pass))
    register(f, joined)
    joined
  end

  # ---- the exchange --------------------------------------------------------

  # Buy an access token with the refresh token, one purchase at a time. `seen`
  # counts the purchases that had ended when the request found it needed one:
  # the result of any that ended since is its result too.
  defp buy(f, x, seen) do
    client = S.getprop(f, "client")

    # TEST MODE BUYS NOTHING. The test feature replaces the transport so no
    # request leaves the process; an exchange here would be the one HTTP
    # call it could not stop, and it would need a live token endpoint for a
    # suite whose whole point is not needing one. A deterministic,
    # obviously-fake token instead - the same answer make_options gives a
    # required server variable, for the same reason.
    if S.getprop(client, "mode") != "live" do
      token = "test-" <> x.response
      register(f, token)
      F.locked(f, fn -> S.setprop(f, "_cred", token) end)
      {:ok, token}
    else
      {ended, result} =
        F.flight(f, fn ->
          ended = S.getprop(f, "_bought")

          if ended != seen do
            {ended, S.getprop(f, "_last")}
          else
            result = buy_once(f, x)

            with {:ok, token} <- result, do: register(f, token)

            F.locked(f, fn ->
              with {:ok, token} <- result, do: S.setprop(f, "_cred", token)
              S.setprop(f, "_last", result)
              S.setprop(f, "_bought", ended + 1)
            end)

            {ended + 1, result}
          end
        end)

      if ended > seen, do: result, else: buy(f, x, seen)
    end
  end

  defp buy_once(f, x) do
    refresh = tostr(S.getprop(f, "_refresh"))
    clientgrant = x.grant == @grant_client
    lacking = lacking(f, clientgrant, refresh)

    if lacking != nil do
      {:error, lacking}
    else
      # Without exchange.url the token endpoint is RELATIVE to the base, which
      # already carries whatever account or tenant segment the server URL declares.
      base = String.replace(tostr(opt(f, "base")), ~r{/+$}, "")
      url = if x.url == "", do: base <> "/" <> String.replace(x.path, ~r{^/+}, ""), else: x.url

      # The body is MARSHALLED, never concatenated: a refresh token (or a
      # configured request-field name) carrying a quote, backslash or
      # newline must arrive as that literal value, not as malformed JSON.
      fetchdef =
        S.jm([
          "method", x.method,
          "headers",
          if(clientgrant,
            do: S.jm([
              "content-type", "application/x-www-form-urlencoded",
              "authorization", "Basic " <> clientpair(f)
            ]),
            else: S.jm(["content-type", "application/json"])),
          "body",
          if(clientgrant,
            do: grantbody(x),
            else: S.jsonify(S.jm([x.request, refresh]), S.jm(["indent", 0]))),
          # Never followed by the client: a redirect would carry the refresh token on.
          "redirect", "manual",
          # Its own bound, in milliseconds: the timeout feature's wrapper is above it.
          "timeout", 30000
        ])

      # The SDK's own transport, beneath every feature's wrapper: it holds
      # the test feature's block and the GET-only guard, and the wrapped one
      # would recurse on the first expiry.
      client = S.getprop(f, "client")
      rootctx = if client != nil, do: S.getprop(client, "_rootctx"), else: nil

      ask = fn at ->
        try do
          ProjectName.Utility.fetcher_impl(rootctx, at, fetchdef)
        rescue
          e -> {nil, fail(e)}
        end
      end

      # By option alone, and only while the exchange stays on its own origin.
      {res, ferr} =
        if x.redirect == "same-origin",
          do: follow(url, url, ask.(url), ask, @redirect_max),
          else: ask.(url)

      cond do
        ferr != nil ->
          {:error, aserr(ferr, "secrets_exchange_failed")}

        not S.ismap(res) ->
          {:error, err("secrets_exchange_failed", "secrets: token exchange returned no response from " <> url)}

        true ->
          status = H.to_int(S.getprop(res, "status"))

          if status < 200 or status >= 300 do
            {:error,
             err("secrets_exchange_failed",
               "secrets: token exchange failed: " <> Integer.to_string(status) <> " from " <> url)}
          else
            token = tostr(bodyfield(res, x.response))

            if token == "" do
              {:error,
               err("secrets_exchange_failed",
                 "secrets: token exchange returned no '" <> x.response <> "' field from " <> url)}
            else
              renewat = expiry(bodyfield(res, "expires_in"))
              F.locked(f, fn -> S.setprop(f, "_renewat", renewat) end)
              {:ok, token}
            end
          end
      end
    end
  end

  # The error naming what a purchase lacks, or nil.
  defp lacking(f, true, _refresh) do
    Enum.find_value(
      [{"_clientid", @client_id, "exchange.clientid"},
       {"_clientsecret", @client_secret, "exchange.clientsecret"}],
      fn {held, name, key} ->
        if tostr(S.getprop(f, held)) == "",
          do: err("secrets_no_client",
                "secrets: no client credentials: the provider chain has no '" <> name <>
                  "', and " <> O.feature_path("secrets", key) <> " is unset")
      end
    )
  end

  defp lacking(f, false, "") do
    err("secrets_no_refresh",
      "secrets: no refresh token: the provider chain has no '" <>
        tostr(S.getprop(f, "_secretname")) <>
        "', and " <> O.feature_path("secrets", "exchange.refresh") <> " is unset")
  end

  defp lacking(_f, false, _refresh), do: nil

  # RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
  defp clientpair(f) do
    pair =
      Base.encode64(
        form_part(tostr(S.getprop(f, "_clientid"))) <> ":" <>
          form_part(tostr(S.getprop(f, "_clientsecret"))))

    register(f, pair)
    pair
  end

  defp grantbody(x) do
    "grant_type=" <> @grant_client <> if(x.scope == "", do: "", else: "&scope=" <> form_part(x.scope))
  end

  # Renewed a minute early, as sekreto renews its own tokens, and never within
  # a second of the purchase. A response without expires_in sets no expiry.
  defp expiry(expires) do
    seconds =
      cond do
        is_number(expires) ->
          expires

        is_binary(expires) ->
          case Float.parse(String.trim(expires)) do
            {parsed, ""} -> parsed
            _ -> 0
          end

        true ->
          0
      end

    if seconds > 0, do: System.monotonic_time(:millisecond) + trunc(max(seconds - 60, 1) * 1000)
  end

  # The form codec ships only with a model whose points send a form body, and
  # the grant is chosen at run time, so its serialisation is repeated here.
  defp form_part(value) do
    value
    |> URI.encode(&(&1 in ?0..?9 or &1 in ?A..?Z or &1 in ?a..?z or &1 in ~c"*-._"))
    |> String.replace("%20", "+")
  end

  defp follow(url, at, {res, nil} = got, ask, hops) when hops > 0 do
    case moved(url, at, res) do
      nil -> got
      next -> follow(url, next, ask.(next), ask, hops - 1)
    end
  end

  defp follow(_url, _at, got, _ask, _hops), do: got

  # Where a redirect keeping method and body (307 or 308) points, on the
  # exchange's own origin. Any other would drop the body or leave the origin.
  defp moved(url, at, res) do
    location = if S.ismap(res), do: S.getprop(S.getprop(res, "headers"), "location")

    if S.ismap(res) and H.to_int(S.getprop(res, "status")) in [307, 308] and
         is_binary(location) and location != "" do
      try do
        next = URI.merge(URI.parse(at), location)
        if origin(next) == origin(URI.parse(url)), do: URI.to_string(next)
      rescue
        _ -> nil
      end
    end
  end

  defp origin(uri), do: {uri.scheme, uri.host, uri.port}

  defp bodyfield(res, name) do
    jf = S.getprop(res, "json")

    body =
      if S.isfunc(jf) do
        try do
          jf.()
        rescue
          _ -> nil
        end
      else
        S.getprop(res, "body")
      end

    if S.ismap(body), do: S.getprop(body, name), else: nil
  end

  # ---- small helpers -------------------------------------------------------

  defp statuses(v) do
    cond do
      S.islist(v) ->
        n = S.size(v)
        list = if n == 0, do: [], else: Enum.map(0..(n - 1), fn i -> S.getelem(v, i) end)
        got = list |> Enum.filter(&is_number/1) |> Enum.map(&trunc/1)
        if got == [], do: [401], else: got

      is_list(v) and v != [] ->
        v

      true ->
        [401]
    end
  end

  defp intor(v, d), do: if(is_number(v) and not is_boolean(v), do: trunc(v), else: d)

  defp tostr(v), do: if(is_binary(v), do: v, else: "")

  # The client's options as make_options left them; this feature never writes them.
  defp opt(f, id), do: O.option(S.getprop(f, "_rootctx"), O.entry(id))

  defp err(code, msg), do: ProjectName.Error.new(code, msg, nil)

  # A sekreto raise, as the SDK error the transport seam returns. The
  # PROVIDER'S OWN message is carried through verbatim: a fail-closed
  # refusal has to say which store broke, or it is indistinguishable from
  # any other failure.
  # The guard's refusal is raised by sekreto as it was returned, and is the
  # operation's error as it is; any other raise is a provider error.
  defp chainerr(%ProjectName.Error{code: "fetch_getonly_block"} = err), do: err
  defp chainerr(err), do: fail(err)

  defp fail(e) do
    msg =
      cond do
        match?(%ProjectName.Error{}, e) -> e.msg || ""
        is_exception(e) -> Exception.message(e)
        is_binary(e) -> e
        true -> inspect(e)
      end

    err("secrets_provider", msg)
  end

  defp exitfail(reason) do
    err("secrets_provider",
      "secrets: the provider chain is no longer running: " <> inspect(reason))
  end

  # The seam's error slot carries whatever the inner transport put there -
  # an exception, or a plain string from the default HTTP path.
  defp aserr(e, code) do
    cond do
      match?(%ProjectName.Error{}, e) -> e
      is_exception(e) -> fail(e)
      is_binary(e) -> err(code, e)
      true -> err(code, inspect(e))
    end
  end
end
