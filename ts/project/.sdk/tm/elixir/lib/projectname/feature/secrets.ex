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
# provider - a store named `options` - so an explicit value always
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
# the chain resolves is then a REFRESH token, which refreshes a short-lived
# ACCESS token from a token endpoint (`exchange.path`, relative to
# options.base); the access token is what every request carries, and when a
# response status in `exchange.statuses` (401) says it is spent the wrapper
# refreshes it and retries the same request once. Test mode refreshes nothing
# and answers with a deterministic fake token.
#
# CONCURRENCY. A struct write rewrites the whole node, so what this feature
# writes of its state, and what it reads of it together, takes the feature's
# lock, for that alone. A refresh is a flight, as go's is: a request that needs
# a token while one is being refreshed, or whose own token was read before a
# refresh ended, takes that refresh's token or its error, and a request after it
# refreshes again. The chain is asked and the token endpoint answers outside
# every lock, so two concurrent FIRST resolutions may each ask the chain;
# sekreto's own read cache absorbs that from the second hit onwards.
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
  alias ProjectName.Origin
  alias ProjectName.PrepareHeaders, as: P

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

  # A scheme's slots in the order the generator declares them, which is the
  # order the chain is asked for their records.
  @slot_order ["key", "token", "user", "id", "pass", "secret", "refresh", "scope"]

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
      # places a credential, and the client's set gives each scheme's kind and
      # placement, with auth on or off. A refreshed token goes to the scheme that
      # refreshes its token, else to the set's first that sends a credential.
      declared = O.config_option(ctx, O.entry("auth"))
      S.setprop(f, "_declared", S.ismap(declared))
      set = O.declared_set(ctx)
      schemes = O.schemes(set)

      target =
        Enum.find(schemes, &(S.getprop(&1, "feature") == "secrets")) ||
          Enum.find(schemes, &(S.getprop(&1, "kind") != "hmac"))

      lone = length(schemes) == 1
      tokenid = O.slot_id(target)
      S.setprop(f, "_set", set)
      S.setprop(f, "_target", target)
      S.setprop(f, "_lone", lone)
      S.setprop(f, "_tokenid", tokenid)
      S.setprop(f, "_credname", H.str_or(O.walk(target, "auth.name"), "Authorization"))

      # The provider chain is asked for each credential by its option's id, or
      # for the one of a set of one scheme by the name the caller gives.
      named = H.str_or(S.getprop(options, "name"), "")
      name = if tokenid == nil, do: named, else: name_of(lone, named, target, tokenid)
      S.setprop(f, "_secretname", name)

      # A refresh token is asked for by its record's id, else the credential's name.
      refreshid =
        if S.getprop(target, "feature") == "secrets", do: O.walk(target, "slot.refresh")

      S.setprop(
        f,
        "_refreshname",
        cond do
          not is_binary(refreshid) -> name
          lone and named != "" -> named
          true -> refreshid
        end
      )

      S.setprop(f, "_cache", S.getprop(options, "cache") != false)
      S.setprop(f, "_held", %{})
      S.setprop(f, "_cred", "")
      S.setprop(f, "_stored", "")
      S.setprop(f, "_refresh", "")
      S.setprop(f, "_clientid", "")
      S.setprop(f, "_clientsecret", "")
      S.setprop(f, "_resolved", false)
      S.setprop(f, "_refreshed", 0)

      # The milliseconds a refresh has, nil where the timeout feature limits no call.
      ms = O.feature_option(ctx, "timeout", "ms") || 30_000

      if O.feature_option(ctx, "timeout", "active") == true and ms > 0,
        do: S.setprop(f, "_refreshlimit", max(30_000, trunc(ms)))

      # Exchange config, normalised once. nil when off, so every later
      # decision is a nil check rather than a repeated active test. A set
      # with no scheme to place a refreshed token refreshes none.
      xopts = H.to_map(S.getprop(options, "exchange"))

      exchange =
        if target != nil and xopts != nil and S.getprop(xopts, "active") == true do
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

      # The client grant reads the scope of the scheme it refreshes for, where it has one.
      scope = O.walk(refresher_slot(f), "scope")

      exchange =
        if exchange != nil and exchange.grant == @grant_client and is_binary(scope),
          do: %{exchange | scope: tostr(O.option(ctx, O.entry(scope)))},
          else: exchange

      S.setprop(f, "_exchange", exchange)

      # Construction can refuse the chain outright (an unknown kind, a bad
      # store name, a plugin group the model left off). init cannot fail
      # the client the way ts's throwing constructor does, so the failure
      # is kept and the transport gate below refuses to send - which keeps
      # a misconfigured chain fail-closed rather than silently
      # unauthenticated.
      try do
        specs = chain(f, options, xopts, exchange, named)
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

  # What the chain resolved for a record, or the token held for the target's
  # credential; nil when none.
  def credential(client_or_feature, id) do
    f = feature(client_or_feature)
    if f != nil, do: value_of(f, id, getcred(f))
  end

  defp value_of(f, id, token) do
    if id == nil or id == S.getprop(f, "_tokenid"), do: token, else: Map.get(held_map(f), id)
  end

  defp held_map(f) do
    case S.getprop(f, "_held") do
      held when is_map(held) -> held
      _ -> %{}
    end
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

  # The name the chain is asked for a record by: the caller's, for the
  # credential of a set of one scheme, else the record's id.
  defp name_of(lone, named, scheme, id) do
    if lone and named != "" and id == O.slot_id(scheme), do: named, else: id
  end

  # The slots of the scheme the exchange refreshes for, where the set has one.
  defp refresher_slot(f) do
    target = S.getprop(f, "_target")
    if S.getprop(target, "feature") == "secrets", do: S.getprop(target, "slot")
  end

  # ---- the chain -----------------------------------------------------------

  defp chain(f, options, xopts, exchange, named) do
    # What the caller set, when set, is the first store in the chain. A
    # scheme that refreshes its token is asked for that token alone, and with the
    # exchange on, the chain holds what refreshes it instead: the client's own id
    # and secret, or a refresh token. The token option then means an access
    # token the caller already holds, spent first (see hold/2).
    rootctx = S.getprop(f, "_rootctx")
    target = S.getprop(f, "_target")
    lone = S.getprop(f, "_lone") == true
    value = fn id -> if is_binary(id), do: O.option(rootctx, O.entry(id)) end

    records =
      O.schemes(S.getprop(f, "_set"))
      |> Enum.reject(&(exchange != nil and &1 == target))
      |> Enum.flat_map(fn scheme ->
        own = O.slot_id(scheme)

        ids =
          if S.getprop(scheme, "feature") == "secrets",
            do: List.wrap(own),
            else:
              H.entries(H.or_(S.getprop(scheme, "slot"), S.jm([])))
              |> Enum.sort_by(&(Enum.find_index(@slot_order, fn name -> name == elem(&1, 0) end) || length(@slot_order)))
              |> Enum.map(&elem(&1, 1))

        for id <- ids, is_binary(id),
            do: %{id: id, name: name_of(lone, named, scheme, id), sends: id == own}
      end)
      |> Enum.uniq_by(& &1.id)

    S.setprop(f, "_records", records)

    # The exchange reads the records of the scheme it refreshes for, where the set
    # has one, else the feature's own options.
    slot = refresher_slot(f)
    clientnames = {H.str_or(O.walk(slot, "id"), @client_id), H.str_or(O.walk(slot, "secret"), @client_secret)}
    S.setprop(f, "_clientnames", clientnames)

    refreshed =
      cond do
        exchange == nil ->
          []

        exchange.grant == @grant_client ->
          [{elem(clientnames, 0), if(is_binary(O.walk(slot, "id")), do: value.(O.walk(slot, "id")), else: S.getprop(xopts, "clientid"))},
           {elem(clientnames, 1), if(is_binary(O.walk(slot, "secret")), do: value.(O.walk(slot, "secret")), else: S.getprop(xopts, "clientsecret"))}]

        true ->
          [{S.getprop(f, "_refreshname"),
            if(is_binary(O.walk(slot, "refresh")), do: value.(O.walk(slot, "refresh")), else: S.getprop(xopts, "refresh"))}]
      end

    given = Enum.map(records, &{&1.name, value.(&1.id)}) ++ refreshed

    # A value is a secret the SDK handles whatever its name, and an empty name seats nothing.
    filled = for {key, value} <- given, is_binary(value) and value != "", do: {key, value}
    Enum.each(filled, fn {_key, value} -> register(f, value) end)

    # Each value under the name its record is asked by: a `memory` store keys
    # it as an environment variable, where records can meet.
    seated = for {key, value} <- filled, key != "", into: %{}, do: {Sekreto.checkname(key), value}

    first =
      if seated != %{} do
        [%{lookup: &Map.get(seated, &1), describe: fn -> "options" end}]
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
        Enum.map(H.elements(providers), &entry/1)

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

    if sek == nil do
      :ok
    else
      case records(f) do
        {:error, err} ->
          {:error, err}

        {:ok, hit} ->
          cond do
            x != nil and x.grant == @grant_client ->
              {idname, secretname} = S.getprop(f, "_clientnames")

              with {:ok, id} <- tryget(f, S.getprop(f, "_sekreto"), idname),
                   {:ok, secret} <- tryget(f, S.getprop(f, "_sekreto"), secretname) do
                register(f, id)
                register(f, secret)

                F.locked(f, fn ->
                  S.setprop(f, "_clientid", tostr(id))
                  S.setprop(f, "_clientsecret", tostr(secret))
                end)

                hold(f, x, hit)
              end

            x == nil ->
              settle(f, Map.get(held_map(f), S.getprop(f, "_tokenid")), hit)

            true ->
              refreshname = S.getprop(f, "_refreshname")
              secretname = S.getprop(f, "_secretname")

              with {:ok, found} <- tryget(f, S.getprop(f, "_sekreto"), refreshname),
                   {:ok, found} <-
                     (if found == nil and secretname != "" and secretname != refreshname,
                        do: tryget(f, S.getprop(f, "_sekreto"), secretname),
                        else: {:ok, found}) do
                settle(f, found, hit)
              end
          end
      end
    end
  end

  # Each record asked of the chain by its name, kept by its id. A credential
  # each scheme sends decides the hit.
  defp records(f) do
    Enum.reduce_while(H.or_(S.getprop(f, "_records"), []), {:ok, %{}, true}, fn record, {:ok, held, hit} ->
      case tryget(f, S.getprop(f, "_sekreto"), record.name) do
        {:error, err} ->
          {:halt, {:error, err}}

        {:ok, found} ->
          register(f, found)
          value = if is_binary(found), do: found
          {:cont, {:ok, Map.put(held, record.id, value), hit and not (record.sends and value == nil)}}
      end
    end)
    |> case do
      {:error, err} ->
        {:error, err}

      {:ok, held, hit} ->
        F.locked(f, fn -> S.setprop(f, "_held", held) end)
        {:ok, hit}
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

  # Every value the chain resolves and every token refreshed can leave through
  # the SDK's diagnostics, so each is registered with the clean utility the
  # moment this feature sees it.
  defp register(f, v) do
    client = S.getprop(f, "client")
    ctx = if client != nil, do: S.getprop(client, "_rootctx"), else: nil
    if is_binary(v) and ctx != nil, do: F.clean_add(ctx, v)
    nil
  end

  defp settle(f, found, hit) do
    register(f, found)
    x = S.getprop(f, "_exchange")

    if x == nil do
      # An UNCACHED miss after an earlier hit is a revocation: the chain now
      # says no provider has the secret, so the resolved value must not keep
      # going out on the wire. (An explicit credential OPTION is never lost
      # here - it seats FIRST in the chain, so the chain HITS while one is set
      # and the miss branch is unreachable.)
      F.locked(f, fn -> S.setprop(f, "_cred", tostr(found)) end)
      # Only a HIT is kept: see resolve/1.
      if hit, do: keep(f)
      :ok
    else
      # Exchanging: the chain resolves the REFRESH token. A miss is not fatal:
      # the credential the caller set may be a usable access token. A chain that
      # answers as before leaves the token an exchange gave in place of it.
      stored = tostr(found)

      F.locked(f, fn ->
        if S.getprop(f, "_stored") != stored do
          S.setprop(f, "_stored", stored)
          S.setprop(f, "_refresh", stored)
        end
      end)

      hold(f, x, hit)
    end
  end

  # Only a HIT is kept: a record of the set the chain missed is asked again.
  defp hold(f, x, hit) do
    {cred, seen} = held(f)

    if cred != "" do
      # A starting access token was supplied. Spend it: if it is stale the
      # API answers with an expiry status and the wrapper refreshes it,
      # which is the same path expiry takes anyway.
      if hit, do: keep(f)
      :ok
    else
      # No suppression check here: transport/5 returns before resolve/1
      # when auth is off, so a suppressed request never reaches this
      # refresh at all.
      case refresh_now(f, x, seen) do
        {:ok, _token} ->
          if hit, do: keep(f)
          :ok

        {:error, err} ->
          {:error, err}
      end
    end
  end

  # The access token this client already holds: the resolved one, else the
  # credential option the scheme binds; and the refreshes ended when it looked.
  defp held(f) do
    F.locked(f, fn ->
      tokenid = S.getprop(f, "_tokenid")
      if getcred(f) == "" and tokenid != nil, do: S.setprop(f, "_cred", tostr(opt(f, tokenid)))
      taken(f)
    end)
  end

  # The token held, and the refreshes that had ended when it was read.
  defp taken(f), do: F.locked(f, fn -> {getcred(f), S.getprop(f, "_refreshed")} end)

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
  # refresh on a refusal does.
  defp renew(f, x) do
    seen = F.locked(f, fn -> if expired?(f), do: S.getprop(f, "_refreshed") end)
    if seen != nil, do: refresh_now(f, x, seen)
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
    own = P.own_names(ctx)
    owned = owns?(f, S.getprop(f, "_target"), own)

    cond do
      # Nothing is resolved, placed or refreshed for a bare request.
      Origin.bare_of(ctx, url, fetchdef) != nil ->
        inner.(ctx, url, fetchdef)

      # Auth off places NO credential, as prepare_auth places none. There is
      # then nothing to resolve and nothing to refresh: asking the chain could
      # only fail a request that needs nothing from it.
      suppressed?(f) ->
        P.register_query(S.getprop(f, "_rootctx"), url)
        inner.(ctx, url, fetchdef)

      # A call that passes the client's one credential itself needs nothing
      # resolved or refreshed for it.
      S.getprop(f, "_initerr") == nil and S.getprop(f, "_lone") == true and owned ->
        P.register_query(S.getprop(f, "_rootctx"), url)
        inner.(ctx, url, fetchdef)

      true ->
        case resolve(f) do
          {:error, err} ->
            {nil, err}

          :ok ->
            if x != nil, do: renew(f, x)
            {token, seen} = taken(f)
            url = place(f, own, url, fetchdef, token)
            P.register_query(S.getprop(f, "_rootctx"), url)

            # A refusal of the call's own credential is not one of an expired token.
            if x == nil or owned,
              do: inner.(ctx, url, fetchdef),
              else: exchange_loop(f, ctx, url, fetchdef, inner, x, token, seen, 0)
        end
    end
  end

  # Inject each resolved credential of the set into THIS request, where
  # prepare_auth placed the options', over what the caller set under a scheme's
  # name and beside what the call passes; the chain-resolved values live in
  # feature state instead, so the wrapper places them here - same
  # construction, same suppression rules - and the shared options node stays
  # untouched. A MISS leaves what prepare_auth built. `carried` is the token the
  # request takes for the target.
  defp place(f, own, url, fetchdef, carried) do
    root = S.getprop(f, "_rootctx")
    signing = O.feature_option(root, "hmac", "active") == true

    {tokens, lacking} =
      Enum.reduce(O.schemes(S.getprop(f, "_set")), {[], []}, fn scheme, {tokens, lacking} ->
        signs = S.getprop(scheme, "kind") == "hmac"

        if (signs and signing) or owns?(f, scheme, own) do
          {tokens, lacking}
        else
          case if(signs, do: "", else: tostr(value_of(f, O.slot_id(scheme), carried))) do
            "" -> {tokens, lacking ++ [scheme]}
            token -> {tokens ++ [{scheme, token}], lacking}
          end
        end
      end)

    gone =
      if tokens == [], do: [], else: P.drop_caller(root, S.getprop(fetchdef, "headers"), own, lacking)

    url = Enum.reduce(gone, url, &requery(&2, &1, ""))
    Enum.reduce(tokens, url, fn {scheme, token}, url -> reauth(f, scheme, url, fetchdef, token) end)
  end

  # Whether a call passes a scheme's credential itself.
  defp owns?(f, scheme, own) do
    S.ismap(scheme) and
      P.carries?(S.getprop(f, "_rootctx"), scheme, S.getprop(f, "_lone") == true, own)
  end

  # prepare_auth's decision: suppressed where the config declares no auth,
  # and where the caller switched auth off.
  defp suppressed?(f),
    do: S.getprop(f, "_declared") != true or opt(f, "auth.active") == false

  # Refresh the token and try the request again when the API says the current one
  # is spent.
  #
  # The retry places the credential again, because the synchronous
  # prepare_auth placed it before this request left and it carries the token
  # that just failed. Placed the way prepare_auth places it, from the same
  # options auth, so the two cannot drift. `used` is the token this attempt
  # carries, which tells a stale refusal apart from a fresh one, and `seen` the
  # refreshes that had ended when it was taken.
  defp exchange_loop(f, ctx, url, fetchdef, inner, x, used, seen, attempt) do
    {res, err} = inner.(ctx, url, fetchdef)

    if err != nil or attempt >= x.retries or not spent?(x, res) do
      {res, err}
    else
      # Another request may have refreshed a token while this one was in
      # flight. Use what is current before refreshing: a second exchange for a
      # token that is already fresh is wasted, and on a provider that
      # invalidates the previous credential on issuance it breaks the first
      # request's own retry.
      {current, _} = taken(f)
      refreshed = if current != "" and current != used, do: {:ok, current}, else: refresh_now(f, x, seen)

      case refreshed do
        {:ok, _token} ->
          ProjectName.Transfer.cancel_body(res)
          {token, seen} = taken(f)
          url = reauth(f, S.getprop(f, "_target"), url, fetchdef, token)

          # The token is renewed for the calls after this one even where its stream is spent.
          case ProjectName.Transfer.resend(fetchdef) do
            nil -> {nil, ProjectName.Transfer.body_spent(ctx, res, nil, "repeated with the new token")}
            again -> exchange_loop(f, ctx, url, again, inner, x, token, seen, attempt + 1)
          end

        {:error, _err} ->
          # The refresh failed: answer with the API's own refusal rather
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

  # A scheme's credential, written where prepare_auth places it and the way it
  # writes it: a header, the query of the URL it returns, or the cookie. The
  # caller's auth.name and auth.prefix apply to a set of one scheme alone.
  defp reauth(f, scheme, url, fetchdef, token) do
    headers = if S.ismap(fetchdef), do: S.getprop(fetchdef, "headers"), else: nil
    lone = S.getprop(f, "_lone") == true
    where = O.walk(scheme, "auth.in")
    declared = H.str_or(O.walk(scheme, "auth.name"), S.getprop(f, "_credname"))
    name = if lone, do: H.str_or(opt(f, "auth.name"), declared), else: declared

    cond do
      where == "query" ->
        requery(url, name, token)

      not S.ismap(headers) ->
        url

      where == "cookie" ->
        P.set_cookies(headers, P.sent_cookies(headers, [name]) ++ [name <> "=" <> token])
        url

      true ->
        # The header prepare_auth writes, lower-cased.
        name = String.downcase(name)
        value = if S.getprop(scheme, "kind") == "basic", do: pair(f, scheme, token), else: token

        prefix = if lone, do: opt(f, "auth.prefix"), else: O.walk(scheme, "auth.prefix")
        prefix = if is_binary(prefix), do: prefix, else: ""
        P.drop_headers(headers, [name])
        S.setprop(headers, name, if(prefix != "", do: prefix <> " " <> value, else: value))
        url
    end
  end

  # The URL with the credential's pair in its query, as make_url writes one,
  # holding the token in place of the one the API refused; with no token the
  # pair is taken out.
  defp requery(url, name, token) do
    key = S.escurl(name)
    {base, query, fragment} = ProjectName.MakeUrl.part_url(url)
    pairs = if query in ["", "?"], do: [], else: String.split(String.replace_prefix(query, "?", ""), "&")
    ours? = &(hd(String.split(&1, "=", parts: 2)) == key)
    kept = Enum.reject(pairs, ours?)

    kept =
      if token == "",
        do: kept,
        else: List.insert_at(kept, Enum.find_index(pairs, ours?) || length(kept), key <> "=" <> S.escurl(token))

    base <> if(kept == [], do: "", else: "?" <> Enum.join(kept, "&")) <> fragment
  end

  # Under Basic the token is the user half: prepare_auth's pair, with the
  # password as the chain resolved it, else as the caller set it.
  defp pair(f, scheme, token) do
    passid = O.slot_id(scheme, "pass")
    resolved = tostr(if passid != nil, do: Map.get(held_map(f), passid))
    pass = if resolved != "" or passid == nil, do: resolved, else: tostr(opt(f, passid))
    joined = Base.encode64(token <> ":" <> pass)
    register(f, joined)
    joined
  end

  # ---- the exchange --------------------------------------------------------

  # Refresh an access token with the refresh token, one refresh at a time. `seen`
  # counts the refreshes that had ended when the request read the token it needs
  # another for: the result of any that ended since is its result too.
  defp refresh_now(f, x, seen) do
    client = S.getprop(f, "client")

    # TEST MODE REFRESHES NOTHING. The test feature replaces the transport so no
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
      # The timeout feature kills a call's process, and an endpoint that has
      # taken a refresh token gives the next one only in the answer that call
      # would not read: there the refresh has a process of its own.
      {ended, result} =
        if S.getprop(f, "_refreshlimit") != nil,
          do: apart(fn -> fly(f, x, seen, &refresh_limited/2) end),
          else: fly(f, x, seen, &refresh_once/2)

      if ended > seen, do: result, else: refresh_now(f, x, seen)
    end
  end

  defp fly(f, x, seen, refresh) do
    F.flight(f, fn ->
      case F.locked(f, fn -> {S.getprop(f, "_refreshed"), S.getprop(f, "_last")} end) do
        {^seen, _} -> publish(f, seen + 1, refresh.(f, x))
        last -> last
      end
    end)
  end

  # Ends as fun does, which runs in a process and a struct scope that outlive
  # this one's.
  defp apart(fun) do
    caller = self()
    ref = make_ref()
    {:ok, pid} = Task.start(fn -> send(caller, {ref, S.scope(fn -> attempt(fun) end)}) end)
    monitor = Process.monitor(pid)

    receive do
      {^ref, got} ->
        Process.demonitor(monitor, [:flush])
        outcome(got)

      {:DOWN, ^monitor, :process, _, reason} ->
        exit(reason)
    end
  end

  # A supplied fetch may never answer, and every later call waits for this one.
  defp refresh_limited(f, x) do
    limit = S.getprop(f, "_refreshlimit")
    token = S.scope_token()
    task = Task.async(fn -> attempt(fn -> S.scope_join(token, fn -> refresh_once(f, x) end) end) end)

    case Task.yield(task, limit) || Task.shutdown(task, :brutal_kill) do
      {:ok, got} ->
        outcome(got)

      _ ->
        {:error, err("secrets_exchange_failed",
           "secrets: token exchange failed: no answer in " <> Integer.to_string(limit) <> "ms")}
    end
  end

  defp attempt(fun) do
    {:ok, fun.()}
  catch
    kind, reason -> {kind, reason, __STACKTRACE__}
  end

  defp outcome({:ok, got}), do: got
  defp outcome({kind, reason, trace}), do: :erlang.raise(kind, reason, trace)

  # The end of a refresh, written at once. A new refresh token is the one sent
  # next, unless the chain gave another since.
  defp publish(f, ended, got) do
    F.locked(f, fn ->
      result =
        with {:ok, token, renewat, {sent, next}} <- got do
          if next != nil and S.getprop(f, "_refresh") == sent, do: S.setprop(f, "_refresh", next)
          S.setprop(f, "_cred", token)
          S.setprop(f, "_renewat", renewat)
          {:ok, token}
        end

      S.setprop(f, "_last", result)
      S.setprop(f, "_refreshed", ended)
      {ended, result}
    end)
  end

  defp refresh_once(f, x) do
    {refresh, id, secret} =
      F.locked(f, fn ->
        {S.getprop(f, "_refresh"), S.getprop(f, "_clientid"), S.getprop(f, "_clientsecret")}
      end)

    clientgrant = x.grant == @grant_client
    lacking = if clientgrant, do: lacking_client(f, id, secret), else: lacking_refresh(f, refresh)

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
              "authorization", "Basic " <> clientpair(f, id, secret)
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
          ProjectName.Transfer.cancel_body(res)
          {:error, aserr(ferr, "secrets_exchange_failed")}

        not S.ismap(res) ->
          {:error, err("secrets_exchange_failed", "secrets: token exchange returned no response from " <> url)}

        true ->
          status = H.to_int(S.getprop(res, "status"))

          if status < 200 or status >= 300 do
            ProjectName.Transfer.cancel_body(res)

            {:error,
             err("secrets_exchange_failed",
               "secrets: token exchange failed: " <> Integer.to_string(status) <> " from " <> url)}
          else
            body = answer(res)
            token = tostr(S.getprop(body, x.response))

            if not S.isfunc(S.getprop(res, "json")), do: ProjectName.Transfer.cancel_body(res)

            if token == "" do
              {:error,
               err("secrets_exchange_failed",
                 "secrets: token exchange returned no '" <> x.response <> "' field from " <> url)}
            else
              # The endpoint may refuse the token sent from now on, or revoke both.
              next = if not clientgrant, do: reissued(x, body)
              register(f, token)
              register(f, next)
              {:ok, token, expiry(S.getprop(body, "expires_in")), {refresh, next}}
            end
          end
      end
    end
  end

  # The error naming what a refresh lacks, or nil. Each is named by the
  # option the caller sets it with.
  defp lacking_client(f, id, secret) do
    slot = refresher_slot(f)
    {idname, secretname} = S.getprop(f, "_clientnames")

    Enum.find_value(
      [{id, idname, record_path(O.walk(slot, "id"), "exchange.clientid")},
       {secret, secretname, record_path(O.walk(slot, "secret"), "exchange.clientsecret")}],
      fn {held, name, at} ->
        if held == "",
          do: err("secrets_no_client",
                "secrets: no client credentials: the provider chain has no '" <> name <>
                  "', and " <> at <> " is unset")
      end
    )
  end

  defp lacking_refresh(f, "") do
    refreshname = tostr(S.getprop(f, "_refreshname"))
    secretname = tostr(S.getprop(f, "_secretname"))
    also = if secretname != "" and secretname != refreshname, do: "' or '" <> secretname, else: ""

    err("secrets_no_refresh",
      "secrets: no refresh token: the provider chain has no '" <> refreshname <> also <>
        "', and " <> record_path(O.walk(refresher_slot(f), "refresh"), "exchange.refresh") <> " is unset")
  end

  defp lacking_refresh(_f, _refresh), do: nil

  # Where the caller sets a record: its option's path, else the feature's own.
  defp record_path(id, key) do
    case is_binary(id) and O.entry(id) do
      %{"path" => path} -> path
      _ -> O.feature_path("secrets", key)
    end
  end

  # RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
  defp clientpair(f, id, secret) do
    pair = Base.encode64(form_part(id) <> ":" <> form_part(secret))
    register(f, pair)
    pair
  end

  defp grantbody(x) do
    "grant_type=" <> @grant_client <> if(x.scope == "", do: "", else: "&scope=" <> form_part(x.scope))
  end

  # Renewed a minute early, as sekreto renews its own tokens, and never within
  # a second of the refresh. A response without expires_in sets no expiry.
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
      nil ->
        got

      next ->
        ProjectName.Transfer.cancel_body(res)
        follow(url, next, ask.(next), ask, hops - 1)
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

  # The refresh token an answer gives in place of the one sent, by the name that
  # one had, else `refresh_token`. An exchange can also send a key or a password,
  # which it is asked with again whatever the answer holds.
  defp reissued(x, body) do
    if String.contains?(String.downcase(x.request, :ascii), "refresh") do
      Enum.find_value([x.request, "refresh_token"], fn name ->
        value = if name != x.response, do: S.getprop(body, name)
        if is_binary(value) and value != "", do: value
      end)
    end
  end

  defp answer(res) do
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

    if S.ismap(body), do: body
  end

  # ---- small helpers -------------------------------------------------------

  defp statuses(v) do
    cond do
      S.islist(v) ->
        got = for status <- H.elements(v), is_number(status), do: trunc(status)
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
