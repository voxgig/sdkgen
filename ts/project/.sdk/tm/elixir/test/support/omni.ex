# ProjectName SDK corpus test runner: the vendored @voxgig/omni engine driven
# through its NATIVE API (`Voxgig.Omni.Runner.make_runner/2`), presented to the
# corpus suites in the runner shape they already use (`:spec`, `:runset`,
# `:runsetflags`, `:client`). No compatibility shim is vendored: the adapter
# below IS the whole bridge, per language, per the vendor-tag rollout
# (docs/design/vendor-tag-rollout.md, Decision 4). It is the Elixir peer of
# tm/lua/test/omni.lua, tm/rb/test/omni.rb, tm/clojure/test/sdk/test/omni.clj
# and tm/swift/Tests/ProjectNameSDKTests/OmniResolver.swift.
#
# Five local decisions, each load-bearing:
#
# 1. TWO VALUE MODELS, converted at the subject boundary. omni's Elixir port
#    speaks IMMUTABLE native data - `ismap` is `is_map/1` minus structs,
#    `islist` is `is_list/1`, absence is the `:"$omni_absent"` atom. The SDK
#    and its vendored struct speak a MUTABLE ETS HEAP, because struct's
#    contract is that a utility MUTATES the node it is given: a node there is
#    a tagged handle - `{:vmap, id}` / `{:vlist, id}` - which is a TUPLE, so
#    omni's own predicates read every SDK node as an opaque leaf and its
#    walkers never descend into one. Neither model recognises the other, so
#    `wrapsubject` converts every argument on the way in (`tostruct`) and the
#    result on the way out (`toomni`).
#
# 2. ARGUMENT WRITEBACK VIA `runsetflags_args`. 13 struct entries assert an
#    IN-PLACE rewrite of the argument - `minor/setpath` in all 7 and
#    `merge/integrity` in all 6. The subject mutates the HEAP COPY that
#    decision 1 built, which the immutable list omni holds can never see. The
#    port carries a second entry point for exactly this (`runsetflags_args`:
#    the subject returns `{args, result}` and `checkresult` builds the `args`
#    base from what came back), so every subject goes through it and hands its
#    post-call arguments back. omni-rust, omni-cpp, omni-ocaml and omni-swift
#    use the same channel for the same reason.
#
# 3. `match: {ctx: ...}` IS RETARGETED ONTO `match: {args: {"0": ...}}`.
#    Nine primary entries assert on context state the utility WROTE, and
#    `checkresult` reads that base from `entry.ctx` - which `resolveargs`
#    froze BEFORE the subject ran. In a mutable-object port the frozen
#    reference and the live context are the same thing; on the BEAM they are
#    two values, so every such assertion would read the pre-call state. omni's
#    own args channel (decision 2) is the post-call view, and args[0] IS the
#    ctx of a ctx entry - omni itself sets `args = [entry.ctx]` - so moving
#    the assertion from `ctx` to `args.0` reads the SAME map, post-call, and
#    preserves every leaf. `retargetctx/1` does that rewrite on the spec
#    handed to the engine; nothing is dropped, weakened or skipped. This is
#    the Swift port's decision 3, for the identical value-semantics reason;
#    the upstream fix is for `run_entry` to re-point `entry["ctx"]` at the
#    returned `callargs` head, filed as a follow-up rather than worked around
#    by editing a vendored file.
#
# 4. NO-VALUE ARITY. An entry carrying none of `in`/`args`/`ctx` must reach
#    the subject as NO value, not as one null: the corpus has both
#    `{in: null, out: <T_null>}` and `{out: <T_noval>}`, and a port that
#    collapses them silently passes one of the two. omni models the absence
#    as its ABSENT sentinel; `trimabsent/1` drops trailing absents so the
#    subject receives an EMPTY argument list, which is what the corpus
#    subjects already branch on (`typify()` answers T_noval where
#    `typify(nil)` answers T_null, and `stringify/0` and `pathify/0` carry the
#    same no-arg arity).
#
# 5. NIL ON THE WAY OUT IS ABSENT. Elixir has one `nil` where the canonical
#    port has `undefined` and `null`, so a subject that returns NOTHING and
#    one that returns JSON null are indistinguishable here (the struct port
#    says so in its own header: "the canonical `undefined` and JSON `null` are
#    both `nil`"). Only the `{null: false}` groups can tell, and there the
#    corpus is lopsided: reading a top-level `nil` as ABSENT costs 5 entries
#    (named and guarded in struct_corpus_test.exs), reading it as null costs
#    43. So a TOP-LEVEL nil result becomes ABSENT; a nil stored INSIDE a
#    returned node stays a JSON null, because struct's `setprop` genuinely
#    stores it and `keysof` genuinely reports the key.
#
# The live SDK crosses both converters BY REFERENCE: a struct heap handle is a
# tuple and the provider carries `@livekey`, so neither is ever rebuilt as
# corpus data and no cyclic SDK object is ever walked.

defmodule ProjectName.Omni do
  alias Voxgig.Omni.Runner
  alias Voxgig.Omni.Util, as: U
  alias Voxgig.Struct, as: S

  # Marks the provider map as a LIVE object rather than corpus data, so
  # `tostruct` hands it across by reference instead of rebuilding it as a
  # struct node (which would leave every `ctx.client` reader with a heap map
  # that answers nothing).
  @livekey :__omni_live__
  @counter :__omni_cases__

  # --- omni's own vocabulary, re-exported ----------------------------------
  #
  # The corpus suites and the smoke test never reach into the vendored
  # namespaces themselves.

  def nullmark, do: U.nullmark()
  def undefmark, do: U.undefmark()
  def existsmark, do: U.existsmark()
  def absent, do: U.absent()

  def omnierror?(%Voxgig.Omni.OmniError{}), do: true
  def omnierror?(_), do: false

  def stringify(val), do: U.stringify(val)
  def deepequal(a, b), do: U.deepequal(a, b)

  # --- executed-case tally -------------------------------------------------
  #
  # omni raises on the first failure rather than tallying, so a suite that
  # passes proves nothing about HOW MUCH ran. Every subject invocation is
  # counted here and the suites assert a floor, which is what catches a
  # renamed corpus section or a spec that compiled to an empty set.

  def reset_cases, do: Process.put(@counter, 0)
  def cases, do: Process.get(@counter, 0)
  defp tally, do: Process.put(@counter, Process.get(@counter, 0) + 1)

  # --- test names -----------------------------------------------------------
  #
  # Each case with its test's name. ExUnit refuses a name it holds already, and
  # two endpoints of one operation give one, so the second gets a number.
  def titled(cases, name) do
    {out, _} =
      Enum.map_reduce(cases, %{}, fn kase, seen ->
        text = name.(kase)
        n = Map.get(seen, text, 0) + 1
        {{if(n == 1, do: text, else: "#{text} (#{n})"), kase}, Map.put(seen, text, n)}
      end)

    out
  end

  # --- a client that places a key ------------------------------------------
  #
  # Whether a client of these options would sign: its set holds a scheme the
  # hmac feature signs with.

  def signs?(opts \\ nil) do
    Enum.any?(schemes_of(set_of(opts)), &(S.getprop(&1, "kind") == "hmac"))
  end

  # The kinds of scheme that place a credential, and those that send it as given.
  @placing ["apikey", "bearer", "basic"]
  @raw ["apikey", "bearer"]

  def raw, do: @raw

  # Why a test of where the credential goes skips: no scheme places one alone where
  # the client signs or sends several, or each encodes the key a raw case sends as given.
  def unkeyed,
    do:
      "a client of these options signs or sends several credentials, and this SDK declares no scheme " <>
        "placing one alone where its primary does"

  def unraw,
    do: "this SDK declares no scheme sending a key as given where its primary places one"

  @doc """
  A test of where the credential goes needs a scheme of one of `kinds`, sent
  alone. Where the options give no credential of the client's set, the first
  scheme of one of `kinds` whose credential they do give is the one they mean.
  Options whose client would use another scheme are pinned to the first such
  scheme placing it where the primary does, each credential at the option of
  the same slot; nil where none.
  """
  def keyed(opts \\ nil, kinds \\ @placing) do
    given = if S.ismap(opts), do: S.clone(opts), else: S.jm([])
    set = if false == S.getpath(given, id_home("auth.active")), do: nil, else: set_of(given)

    if set == nil do
      given
    else
      chosen = scheme_of(given)
      own = if chosen != nil, do: slot_ids(chosen), else: set_ids(set)

      meant =
        if not holds_any?(given, own) do
          sets()
          |> Enum.flat_map(&schemes_of/1)
          |> Enum.find(&(S.getprop(&1, "kind") in kinds and holds_any?(given, slot_ids(&1))))
        end

      if chosen != nil and S.getprop(chosen, "kind") in kinds and meant == nil do
        given
      else
        pin(given, kinds, if(meant != nil, do: slot_ids(meant), else: own))
      end
    end
  end

  # Whether one of these options holds a value.
  defp holds_any?(opts, ids), do: Enum.any?(ids, &(ProjectName.Option.walk(opts, id_home(&1)) != nil))

  # These options pinned to the first lone scheme of one of `kinds` placing
  # where the primary does, the values at `from` moved to its slots in order.
  defp pin(given, kinds, from) do
    schemes = schemes()
    alone = for set <- sets(), [one] <- [schemes_of(set)], do: S.getprop(one, "name")

    found =
      Enum.find(schemes, fn scheme ->
        S.getprop(scheme, "kind") in kinds and S.getprop(scheme, "name") in alone and
          where_of(scheme) == where_of(List.first(schemes))
      end)

    if found == nil do
      nil
    else
      values = Enum.map(from, &take(given, String.split(id_home(&1), ".")))
      put(given, String.split(id_home("auth.scheme"), "."), S.getprop(found, "name"))

      values
      |> Enum.zip(slot_ids(found) ++ List.duplicate(nil, length(values)))
      |> Enum.each(fn
        {{:ok, value}, id} when id != nil -> put(given, String.split(id_home(id), "."), value)
        _ -> nil
      end)

      given
    end
  end

  defp schemes, do: items(S.getprop(ProjectName.Config.shared_config(), "schemes"))

  # --- where a scheme sends its credential ---------------------------------

  def where_of(scheme) do
    where = S.getpath(scheme, "auth.in")
    if is_binary(where) and where != "", do: where, else: "header"
  end

  @doc "The name a scheme sends under, which the config omits where it is the default."
  def sent_as(scheme) do
    name = S.getpath(scheme, "auth.name")
    if is_binary(name) and name != "", do: name, else: "Authorization"
  end

  defp sent_at(scheme) do
    where = where_of(scheme)
    {where, if(where == "header", do: String.downcase(sent_as(scheme)), else: sent_as(scheme))}
  end

  def scheme_at(where, name), do: S.jm(["auth", S.jm(["in", where, "name", name])])

  @doc "The schemes of a set that place a credential, where a signer signs."
  def placers(set), do: Enum.reject(schemes_of(set), &(S.getprop(&1, "kind") == "hmac"))

  @doc "Whether a scheme of each of these lists sends its credential under one name."
  def shares_name?(ours, theirs) do
    names = Enum.map(theirs, &sent_at/1)
    Enum.any?(ours, &(sent_at(&1) in names))
  end

  @doc "A header name in lower case, and with its first letter upper case."
  def spellings(name) do
    {first, rest} = String.split_at(String.downcase(name), 1)
    [first <> rest, String.upcase(first) <> rest]
  end

  @doc """
  The options that set a value under a scheme's name for every call: a header
  or a cookie, in each spelling of the header, or a parameter's default.
  """
  def ways(scheme, value) do
    name = sent_as(scheme)
    spelled = fn header, text -> for own <- spellings(header), do: {"headers", S.jm([own, text])} end

    case where_of(scheme) do
      "query" -> [{"params", S.jm([name, value])}]
      "cookie" -> spelled.("cookie", "theme=dark; " <> name <> "=" <> value)
      _ -> spelled.(name, value)
    end
  end

  def shown_way({at, value}), do: at <> " " <> S.stringify(value)

  @doc """
  What a request carries under a scheme's name where the scheme sends it, every
  copy joined, so one still holding a refused credential fails; nil for none.
  """
  def found_at(url, headers, scheme) do
    {where, name} = sent_at(scheme)
    parted = fn text, sep -> String.split(text, sep, parts: 2) ++ [""] end
    held = fn header -> for {key, value} <- headers, String.downcase(key) == header, do: to_string(value) end

    found =
      case where do
        "query" ->
          for pair <- url |> to_string() |> parted.("?") |> Enum.at(1) |> String.split("&"),
              [key, value | _] = parted.(pair, "="),
              URI.decode(key) == name,
              do: URI.decode(value)

        "cookie" ->
          for piece <- held.("cookie") |> Enum.join(";") |> String.split(";"),
              [key, value | _] = parted.(String.trim(piece), "="),
              key == name,
              do: value

        _ ->
          held.(name)
      end

    if found != [], do: Enum.join(found, ", ")
  end

  # A client that would sign is refused while the signer is off, so where
  # this SDK carries the signer these options switch it on, as a caller would.
  def signed(opts \\ nil) do
    given = if S.ismap(opts), do: S.clone(opts), else: S.jm([])

    if nil == S.getpath(ProjectName.Config.shared_config(), "feature.hmac") or not signs?(given) do
      given
    else
      feature = if S.ismap(S.getprop(given, "feature")), do: S.getprop(given, "feature"), else: S.jm([])
      hmac = if S.ismap(S.getprop(feature, "hmac")), do: S.getprop(feature, "hmac"), else: S.jm([])
      S.setprop(hmac, "active", true)
      S.setprop(feature, "hmac", hmac)
      S.setprop(given, "feature", feature)
      given
    end
  end

  # --- the credential through the scheme's binding --------------------------

  @doc "The auth option of a client that sends no credential."
  def auth_off, do: S.jm(["active", false])

  @doc "The entity of that name on a client, by the accessor the client has for it, or nil."
  def entity(client, name) do
    Code.ensure_loaded(ProjectName)

    # An accessor whose name Elixir or the client holds ends in `_entity`,
    # numbered where another entity has that name. The bare name comes last:
    # it may be the client's own function, such as `test/2`.
    (Enum.map(["", "2", "3"], &(name <> "_entity" <> &1)) ++ [name])
    |> Enum.map(&String.to_atom/1)
    |> Enum.filter(&function_exported?(ProjectName, &1, 2))
    |> Enum.find_value(fn accessor ->
      ent = apply(ProjectName, accessor, [client, nil])
      if name == S.getprop(ent, "_name"), do: ent
    end)
  end

  @doc "Why a test that calls an operation skips."
  def uncalled, do: "this SDK declares no operation to call"

  @doc """
  What this SDK can be asked, each as {entity, op, point}: its lists and
  loads, or its writes where it declares neither.
  """
  def askable do
    case endpoints(["list", "load"]) do
      [] -> endpoints(["remove", "update", "patch", "create"])
      reads -> reads
    end
  end

  # Every endpoint of these operations, entity by entity.
  defp endpoints(ops) do
    entities = S.getprop(ProjectName.Config.shared_config(), "entity")

    for name <- S.keysof(entities),
        op <- ops,
        point <- items(S.getpath(entities, name <> ".op." <> op <> ".points")) do
      {name, op, point}
    end
  end

  @doc """
  What a call has to give an endpoint: each argument it requires, by its type,
  any other name that chooses the endpoint but one the client sends, and its
  action.
  """
  def needed_args(point) do
    routed = Enum.flat_map(["query", "header", "cookie"], &items(S.getpath(point, "args." <> &1)))
    named = Enum.map(routed, &S.getprop(&1, "name"))
    chosen = for name <- items(S.getpath(point, "select.exist")), name not in named, do: [name, "x01"]

    required =
      for arg <- items(S.getpath(point, "args.params")) ++ routed, S.getprop(arg, "reqd") == true do
        [S.getprop(arg, "name"), sample(S.getprop(arg, "type"))]
      end

    action = S.getprop(S.getprop(point, "select"), "$action")
    S.jm(Enum.concat(chosen ++ required ++ if(action == nil, do: [], else: [["$action", action]])))
  end

  defp sample(type) do
    case String.replace(to_string(type), ~r/[^A-Z]/, "") do
      name when name in ["INTEGER", "NUMBER"] -> 1
      "BOOLEAN" -> true
      _ -> "x01"
    end
  end

  @doc """
  The calls of a client that can reach the API, each to be run with what its
  endpoint needs. An operation the config declares and no accessor answers is
  an error.
  """
  def calls(client) do
    for {name, opname, point} <- askable() do
      ent = entity(client, name)
      mod = S.getprop(ent, "_module")
      op = String.to_atom(opname)

      unless mod != nil and Code.ensure_loaded?(mod) and function_exported?(mod, op, 3) do
        raise "no accessor of this client answers " <> name <> "." <> opname
      end

      fn -> apply(mod, op, [ent, needed_args(point), nil]) end
    end
  end

  @doc "Where a test sets the option of an id: the generator's path for it."
  def id_home(id), do: home_of(ProjectName.Option.path(id))

  @doc "The API's sets of schemes, none where it declares no auth."
  def sets, do: items(S.getprop(ProjectName.Config.shared_config(), "sets"))

  @doc "The schemes of a set, in order."
  def schemes_of(set), do: items(if(S.ismap(set), do: S.getprop(set, "scheme")))

  # Each option a slot of a scheme of the API binds, once.
  defp every_slot do
    (schemes() ++ Enum.flat_map(sets(), &schemes_of/1))
    |> Enum.flat_map(fn scheme ->
      slot = S.getprop(scheme, "slot")
      if S.ismap(slot), do: Enum.filter(Enum.map(S.keysof(slot), &S.getprop(slot, &1)), &is_binary/1), else: []
    end)
    |> Enum.uniq()
  end

  @doc """
  The set a client of these options sends, were its auth on: the one they
  name, else their server's, else the first whose every credential they set,
  else the first; nil where the API declares none.
  """
  def set_of(opts \\ nil) do
    scope = S.jm([])

    for id <- ["auth.scheme", "server.name", "base" | every_slot()],
        at = id_home(id),
        S.ismap(opts) and ProjectName.Option.present?(opts, at),
        do: put(scope, String.split(at, "."), S.clone(ProjectName.Option.walk(opts, at)))

    chosen = ProjectName.Option.declared_set(ProjectName.get_root_ctx(ProjectName.test(nil, as_given(scope))))
    Enum.find(sets(), &(chosen != nil and S.getprop(&1, "name") == S.getprop(chosen, "name")))
  end

  @doc """
  The scheme of the set a client of these options sends, where that set holds
  one, as the config's schemes list it; nil otherwise.
  """
  def scheme_of(opts \\ nil) do
    case schemes_of(set_of(opts)) do
      [one] -> Enum.find(schemes(), &(S.getprop(&1, "name") == S.getprop(one, "name"))) || one
      _ -> nil
    end
  end

  @doc """
  These options with `key` at the first option of the set they send and
  `pass` at the second: a Basic password, a signing secret, or a second key.
  """
  def bound(opts, given \\ []) do
    out = if S.ismap(opts), do: S.clone(opts), else: S.jm([])
    ids = set_ids(set_of(out))
    key = Keyword.get(given, :key)
    pass = Keyword.get(given, :pass)
    if key != nil and ids != [], do: put(out, String.split(id_home(hd(ids)), "."), key)
    if pass != nil and length(ids) > 1, do: put(out, String.split(id_home(Enum.at(ids, 1)), "."), pass)
    out
  end

  @doc "The first option the client's set binds; nil where none."
  def credential_id, do: List.first(set_ids(set_of(S.jm([]))))

  @doc "A set's options, scheme by scheme; of a scheme that refreshes its token, the token."
  def set_ids(set) do
    set
    |> schemes_of()
    |> Enum.flat_map(fn scheme ->
      if S.getprop(scheme, "kind") in ["client", "refresh"],
        do: Enum.filter([S.getpath(scheme, "slot.token")], &is_binary/1),
        else: slot_ids(scheme)
    end)
    |> Enum.uniq()
  end

  @slots ["key", "token", "user", "id", "pass", "secret"]

  @doc "The options a scheme's slots bind, a key or user slot before a secret."
  def slot_ids(scheme) do
    slot = if S.ismap(scheme), do: S.getprop(scheme, "slot")

    if S.ismap(slot) do
      slot
      |> S.keysof()
      |> Enum.filter(&is_binary(S.getprop(slot, &1)))
      |> Enum.sort_by(&(Enum.find_index(@slots, fn name -> name == &1 end) || length(@slots)))
      |> Enum.map(&S.getprop(slot, &1))
    else
      []
    end
  end

  @doc "Whether options where the generator sets them set a credential any scheme of the API binds."
  def credentialed?(opts) do
    Enum.any?(every_slot(), fn id ->
      value = ProjectName.Option.walk(opts, id_home(id))
      is_binary(value) and value != ""
    end)
  end

  # --- options where this SDK's model sets them ----------------------------
  #
  # Each option the model sets elsewhere than the generator: from where, to
  # where, deepest first.

  @moved ProjectName.Schema.option()
         |> Map.values()
         |> Enum.filter(&is_binary(&1["home"]))
         |> Enum.sort_by(& &1["slot"])

  @to_path @moved
           |> Enum.map(&{&1["home"], &1["path"]})
           |> Enum.sort_by(fn {from, _} -> -length(String.split(from, ".")) end)

  @to_home @moved
           |> Enum.map(&{&1["path"], &1["home"]})
           |> Enum.sort_by(fn {from, _} -> -length(String.split(from, ".")) end)

  @doc """
  Options a test writes at the generator's paths, at this SDK's model paths,
  with each one this SDK requires that the test leaves out.
  """
  def at_path(opts), do: filled(cleared(as_given(opts)))

  @doc "The same with nothing added: for a test whose subject is an option left out."
  def as_given(opts), do: moved(opts, @to_path)

  # Options less each retired one they only clear, which this SDK refuses in any form.
  defp cleared(opts) do
    retired = Enum.filter(names().entries, &(&1["retired"] != nil))

    if retired == [] or not S.ismap(opts),
      do: opts,
      else:
        changed(opts, fn out ->
          for %{"path" => path} <- retired, ProjectName.Option.walk(out, path) in [false, ""] do
            take(out, String.split(path, "."))
          end
        end)
  end

  @doc "Options this SDK hands back, where the generator sets them."
  def at_home(opts), do: moved(opts, @to_home)

  @doc """
  Where this SDK sets an option a test names by its id or by a path it was
  set at. A name no option has, beneath one that has, follows it.
  """
  def path_of(name), do: path_of(names(), name)

  defp path_of(table, name) do
    head =
      table.names
      |> Enum.filter(&(name == &1 or String.starts_with?(name, &1 <> ".")))
      |> Enum.max_by(&byte_size/1, &>=/2, fn -> nil end)

    if head == nil,
      do: renamed(name, @to_path),
      else: table.byname[head]["path"] <> binary_part(name, byte_size(head), byte_size(name) - byte_size(head))
  end

  @doc "Where the generator sets what this SDK's model sets at a path."
  def home_of(path), do: renamed(path, @to_home)

  defp renamed(path, moves) do
    moves
    |> Enum.filter(fn {from, _} -> path == from or String.starts_with?(path, from <> ".") end)
    |> Enum.max_by(fn {from, _} -> byte_size(from) end, &>=/2, fn -> nil end)
    |> case do
      nil -> path
      {from, to} -> to <> binary_part(path, byte_size(from), byte_size(path) - byte_size(from))
    end
  end

  # Deepest first, each value leaves the maps it emptied and merges into a map
  # already at its new path.
  defp moved(opts, moves) do
    if moves == [] or not S.ismap(opts) do
      opts
    else
      changed(opts, fn out ->
        Enum.each(moves, fn {from, to} ->
          case take(out, String.split(from, ".")) do
            {:ok, val} -> put(out, String.split(to, "."), val)
            :none -> nil
          end
        end)
      end)
    end
  end

  @doc """
  Options at their paths, with the example of each required one a live client
  lacks: a feature's only where they, or the model, turn the feature on, and
  for the scheme the set their own credential chooses.
  """
  def filled(opts) do
    case names().asked do
      [] ->
        opts

      asked ->
        changed(opts || S.jm([]), fn out ->
          mocked = Enum.any?(["test.active", "feature.test.active"], &(true == ProjectName.Option.walk(out, path_of(&1))))
          unless mocked, do: Enum.each(asked, &fill(out, &1))
        end)
    end
  end

  defp fill(out, entry) do
    path = entry["path"]

    if vacant?(out, String.split(path, ".")) and
         (entry["feature"] == nil or turned_on?(out, entry["feature"])) do
      name = if entry["id"] == "auth.scheme", do: S.getprop(set_of(at_home(out)), "name")
      example = if is_binary(name) and name != "", do: name, else: ProjectName.Helpers.deep(entry["example"])
      put(out, String.split(path, "."), example)
    end
  end

  # Whether a value put at these keys would replace none.
  defp vacant?(node, [key | keys]) do
    S.ismap(node) and (key not in S.keysof(node) or (keys != [] and vacant?(S.getprop(node, key), keys)))
  end

  defp turned_on?(opts, name) do
    path = path_of("feature." <> name <> ".active")

    case ProjectName.Option.walk(opts, path) do
      nil -> started?(path)
      own -> true == own
    end
  end

  # Whether a client that sets no option has the feature on, asked once.
  defp started?(path) do
    case :persistent_term.get({__MODULE__, :started, path}, nil) do
      nil ->
        on = true == ProjectName.Option.walk(ProjectName.options(ProjectName.test()), path)
        :persistent_term.put({__MODULE__, :started, path}, on)
        on

      on ->
        on
    end
  end

  # A copy of options, changed while a feature list is the map it names.
  defp changed(opts, change) do
    out = S.clone(opts)
    list = if S.islist(S.getprop(out, "feature")), do: elements(S.getprop(out, "feature"))

    if list != nil do
      fmap = S.jm([])
      for item <- list, named?(item), do: S.setprop(fmap, S.getprop(item, "name"), unnamed(item))
      S.setprop(out, "feature", fmap)
    end

    change.(out)

    if list != nil do
      fmap = if S.ismap(S.getprop(out, "feature")), do: S.getprop(out, "feature"), else: S.jm([])
      names = for item <- list, named?(item), do: S.getprop(item, "name")

      given =
        Enum.map(list, fn item ->
          if named?(item), do: renamed_feature(S.getprop(item, "name"), S.getprop(fmap, S.getprop(item, "name"))), else: item
        end)

      added = for name <- S.keysof(fmap), name not in names, do: renamed_feature(name, S.getprop(fmap, name))
      S.setprop(out, "feature", S.jt(given ++ added))
    end

    out
  end

  defp named?(item), do: S.ismap(item) and is_binary(S.getprop(item, "name"))

  defp unnamed(item) do
    out = S.jm([])
    for key <- S.keysof(item), key != "name", do: S.setprop(out, key, S.getprop(item, key))
    out
  end

  defp renamed_feature(name, val) do
    out = S.jm(["name", name])
    if S.ismap(val), do: for(key <- S.keysof(val), do: S.setprop(out, key, S.getprop(val, key)))
    out
  end

  defp elements(list), do: for(i <- 0..(S.size(list) - 1)//1, do: S.getelem(list, i))
  defp items(found), do: if(S.islist(found), do: elements(found), else: [])

  # Whether the value was there, even as nil, and the value.
  defp take(node, keys) do
    {parents, [last]} = Enum.split(keys, -1)

    chain =
      Enum.reduce_while(parents, [node], fn key, [at | _] = chain ->
        next = S.getprop(at, key)
        if S.ismap(next), do: {:cont, [next | chain]}, else: {:halt, nil}
      end)

    if chain == nil or last not in S.keysof(hd(chain)) do
      :none
    else
      val = S.getprop(hd(chain), last)
      S.delprop(hd(chain), last)

      # The maps the value leaves empty go with it.
      chain
      |> Enum.zip(Enum.reverse(parents))
      |> Enum.zip(tl(chain))
      |> Enum.reduce_while(nil, fn {{child, key}, parent}, _ ->
        if S.size(child) == 0, do: {:cont, S.delprop(parent, key)}, else: {:halt, nil}
      end)

      {:ok, val}
    end
  end

  defp put(node, keys, val) do
    {parents, [last]} = Enum.split(keys, -1)

    holder =
      Enum.reduce(parents, node, fn key, at ->
        if not S.ismap(S.getprop(at, key)), do: S.setprop(at, key, S.jm([]))
        S.getprop(at, key)
      end)

    have = S.getprop(holder, last)

    if S.ismap(have) and S.ismap(val) do
      merged = S.jm([])
      for key <- S.keysof(val), do: S.setprop(merged, key, S.getprop(val, key))
      for key <- S.keysof(have), do: S.setprop(merged, key, S.getprop(have, key))
      S.setprop(holder, last, merged)
    else
      S.setprop(holder, last, val)
    end
  end

  # --- a corpus case's options, where this SDK sets them --------------------
  #
  # Each option by its id and by each path it was set at. A former path
  # several options list names the one the first scheme binds, else the first.

  defp names do
    key = {__MODULE__, :names}

    case :persistent_term.get(key, nil) do
      nil ->
        table = names_table()
        :persistent_term.put(key, table)
        table

      table ->
        table
    end
  end

  defp names_table do
    entries =
      ProjectName.Schema.option()
      |> Enum.map(fn {id, entry} -> Map.put(entry, "id", id) end)
      |> Enum.sort_by(& &1["slot"])

    found = S.getprop(ProjectName.Config.shared_config(), "schemes")

    bound =
      case sets() do
        [first | _] -> set_ids(first)
        [] -> slot_ids(if S.islist(found) and S.size(found) > 0, do: S.getelem(found, 0))
      end
    claims = fn entry -> if entry["id"] in bound, do: 0, else: 1 end

    byname =
      entries
      |> Enum.sort_by(&{claims.(&1), &1["slot"]})
      |> Enum.reduce(Map.new(entries, &{&1["id"], &1}), fn entry, byname ->
        Enum.reduce(entry["was"] || [], byname, fn was, byname ->
          if get_in(byname, [was, "active"]), do: byname, else: Map.put(byname, was, entry)
        end)
      end)

    # The earlier names a message can quote: camel-cased or dotted, never a word.
    quoted =
      for({name, entry} <- byname, name != entry["id"] and String.match?(name, ~r/[A-Z.]/), do: name)
      |> Enum.sort_by(&(-byte_size(&1)))

    # A feature's option by the key its source reads, where no id or former path names it.
    bykey =
      for entry <- entries,
          entry["active"] == true and is_binary(entry["feature"]) and is_binary(entry["key"]),
          key = "feature." <> entry["feature"] <> "." <> entry["key"],
          not Map.has_key?(byname, key),
          into: %{},
          do: {key, entry["id"]}

    # The options the model requires, each with the value a test that leaves it out gives.
    asked = Enum.filter(entries, &Map.has_key?(&1, "example"))

    %{entries: entries, asked: asked, byname: byname, names: Map.keys(byname), quoted: quoted, bykey: bykey}
  end

  defp kind_of(nil), do: "null"
  defp kind_of(val) when is_boolean(val), do: "boolean"
  defp kind_of(val) when is_list(val), do: "list"
  defp kind_of(val) when is_map(val), do: "map"
  defp kind_of(val) when is_binary(val), do: "string"
  defp kind_of(val) when is_number(val), do: "number"
  defp kind_of(_), do: "function"

  defp plain?(val), do: is_map(val) and not is_struct(val)

  # A corpus value in a former form, given to `into` in today's. A map holding
  # keys no option has replaced a scalar: a number sets each leaf; a string
  # sets a list of its comma-separated parts, or a number; null switches it off.
  defp former(table, name, value, acc, into) do
    kind = kind_of(value)

    map =
      kind != "map" or
        Enum.any?(Map.keys(value), fn key ->
          inner = name <> "." <> key
          not Enum.any?(table.names, &(&1 == inner or String.starts_with?(&1, inner <> ".")))
        end)

    at = [name, path_of(table, name)]

    entry =
      Enum.find(table.entries, fn entry ->
        earlier = entry["earlier"]
        is_map(earlier) and earlier["at"] in at and kind == earlier["from"] and map
      end)

    cond do
      entry == nil ->
        :none

      entry["earlier"]["code"] == "option_moved" ->
        {:ok, into.(acc, entry["id"], value)}

      kind == "null" ->
        {:ok, into.(acc, name <> ".active", false)}

      entry["id"] != name ->
        {:ok,
         table.entries
         |> Enum.filter(&(&1["active"] == true and String.starts_with?(&1["id"], name <> ".")))
         |> Enum.reduce(acc, &into.(&2, &1["id"], value))}

      is_list(entry["default"]) ->
        parts = value |> to_string() |> String.split(",") |> Enum.map(&String.trim/1)
        {:ok, into.(acc, entry["id"], Enum.reject(parts, &(&1 == "")))}

      true ->
        {:ok, into.(acc, entry["id"], number(value))}
    end
  end

  defp number(val) when is_binary(val) do
    text = String.trim(val)

    case Integer.parse(text) do
      {int, ""} ->
        int

      _ ->
        case Float.parse(text) do
          {float, ""} -> float
          _ -> val
        end
    end
  end

  defp number(val), do: val

  defp visit(table, node, prefix, acc, into) do
    Enum.reduce(node, acc, fn {key, value}, acc ->
      name = if prefix == "", do: key, else: prefix <> "." <> key

      case if(U.isabsent(value), do: {:ok, acc}, else: former(table, name, value, acc, into)) do
        {:ok, acc} ->
          acc

        :none ->
          cond do
            plain?(value) and map_size(value) > 0 and
                Enum.any?(table.names, &String.starts_with?(&1, name <> ".")) ->
              visit(table, value, name, acc, into)

            get_in(table.byname, [name, "active"]) != false ->
              into.(acc, name, value)

            true ->
              acc
          end
      end
    end)
  end

  @doc """
  The options a corpus case writes, where this SDK sets them: by id or former
  path, in today's form, less any it does not take, a retired one among them.
  A feature's options in the array form of `feature` stay in its entry.
  """
  def translated(opts), do: translated(names(), opts)

  defp translated(table, opts) do
    at = fn name -> path_of(table, Map.get(table.bykey, name, name)) end
    into = fn out, name, value -> place(out, at.(name), value) end
    given = if plain?(opts), do: opts, else: %{}

    case given["feature"] do
      list when is_list(list) ->
        out = visit(table, Map.delete(given, "feature"), "", %{}, into)
        block = path_of(table, "feature") <> "."

        {items, out} =
          Enum.map_reduce(list, out, fn item, out ->
            if plain?(item) and is_binary(item["name"]) do
              own = block <> item["name"] <> "."

              visit(table, Map.delete(item, "name"), "feature." <> item["name"], {%{"name" => item["name"]}, out},
                fn {entry, out}, key, value ->
                  path = at.(key)

                  if String.starts_with?(path, own),
                    do: {place(entry, binary_part(path, byte_size(own), byte_size(path) - byte_size(own)), value), out},
                    else: {entry, place(out, path, value)}
                end)
            else
              {item, out}
            end
          end)

        place(out, path_of(table, "feature"), items, true)

      _ ->
        visit(table, given, "", %{}, into)
    end
  end

  # A value at a dotted path, merged with a map already there unless it replaces it.
  defp place(node, path, value, replace \\ false), do: placed(node, String.split(path, "."), value, replace)

  defp placed(node, [last], value, replace) do
    here = Map.get(node, last)
    Map.put(node, last, if(not replace and plain?(here) and plain?(value), do: Map.merge(here, value), else: value))
  end

  defp placed(node, [key | keys], value, replace) do
    inner = Map.get(node, key)
    Map.put(node, key, placed(if(plain?(inner), do: inner, else: %{}), keys, value, replace))
  end

  @doc "A message naming an option by a former name, renamed as this SDK sets it."
  def renamed_text(text), do: renamed_text(names(), text)

  defp renamed_text(table, text) do
    Enum.reduce(table.quoted, text, fn name, out ->
      pattern = Regex.compile!("(?<![\\w.$])" <> Regex.escape(name) <> "(?![\\w$])")
      Regex.replace(pattern, out, table.byname[name]["path"], global: true)
    end)
  end

  @doc """
  A corpus section map with the options each case gives, by id or by a former
  path, where this SDK sets them, with what makeOptions returns; an error
  naming an option by a former name names it by today's.
  """
  def translated_corpus(spec) do
    table = names()
    Map.new(spec, fn {name, section} -> {name, translated_section(table, name, section)} end)
  end

  defp translated_section(table, name, section) when is_map(section) do
    section =
      case dig(section, ["DEF", "setup"]) do
        setup when is_map(setup) ->
          put_in(section, ["DEF", "setup"], Map.new(setup, fn {key, opts} -> {key, translated(table, opts)} end))

        _ ->
          section
      end

    Map.new(section, fn
      {key, %{"set" => set} = group} when is_list(set) ->
        {key, Map.put(group, "set", Enum.map(set, &translated_case(table, name, &1)))}

      other ->
        other
    end)
  end

  defp translated_section(_table, _name, section), do: section

  # What a case that gives no option expects: this SDK's own defaults, which
  # its project may set.
  defp own_defaults(out, spec) do
    Map.new(out, fn {key, value} ->
      own = S.getprop(spec, key)
      {key, if(is_map(value), do: own_defaults(value, own), else: own)}
    end)
  end

  defp translated_case(table, name, kase) when is_map(kase) do
    kase =
      Enum.reduce([["ctx"], ["in"], ["in", "config"]], kase, fn keys, kase ->
        case dig(kase, keys ++ ["options"]) do
          opts when is_map(opts) -> put_in(kase, keys ++ ["options"], translated(table, opts))
          _ -> kase
        end
      end)

    kase =
      case dig(kase, ["match", "out"]) do
        out when name == "makeOptions" and out != nil ->
          given = Enum.any?([["in", "options"], ["in", "config", "options"]], &(dig(kase, &1) not in [nil, %{}]))
          out = translated(table, out)
          put_in(kase, ["match", "out"], if(given, do: out, else: own_defaults(out, ProjectName.Schema.optspec())))

        _ ->
          kase
      end

    if is_binary(kase["err"]), do: Map.put(kase, "err", renamed_text(table, kase["err"])), else: kase
  end

  defp translated_case(_table, _name, kase), do: kase

  defp dig(node, []), do: node
  defp dig(node, [key | keys]) when is_map(node), do: dig(Map.get(node, key), keys)
  defp dig(_node, _keys), do: nil

  # A client with features of a test's own, given as `extend`. Where this SDK
  # retires that option, each active one joins the client after construction,
  # at the end of its features, as the constructor would have added it.
  def extended_client(opts) do
    placed = at_path(opts)
    extend = if S.ismap(placed), do: S.getprop(placed, "extend")

    if nil == get_in(ProjectName.Schema.option(), ["extend", "retired"]) or not S.islist(extend) do
      ProjectName.new(placed)
    else
      S.delprop(placed, "extend")
      client = ProjectName.new(placed)
      rootctx = ProjectName.get_root_ctx(client)

      for f <- elements(extend), S.getprop(f, "active") == true do
        ProjectName.Utility.feature_add(rootctx, f)
      end

      client
    end
  end

  # --- decision 1: omni's model -> the SDK's -------------------------------

  @doc "Convert one omni value into the SDK's struct model."
  def tostruct(val) do
    cond do
      U.isabsent(val) ->
        nil

      live?(val) ->
        val

      is_map(val) and not is_struct(val) ->
        S.jm(Enum.flat_map(val, fn {key, sub} -> [to_string(key), tostruct(sub)] end))

      is_list(val) ->
        S.jt(Enum.map(val, &tostruct/1))

      true ->
        val
    end
  end

  defp live?(val), do: is_map(val) and not is_struct(val) and Map.has_key?(val, @livekey)

  # --- decision 1/5: the SDK's model -> omni's -----------------------------

  @doc """
  Convert one SDK value into omni's model.

  `top` distinguishes the RESULT position from a position inside a returned
  node: only a top-level nil becomes ABSENT (decision 5).
  """
  def toomni(val), do: toomni(val, [], true)
  def toomni(val, top) when is_boolean(top), do: toomni(val, [], top)

  defp toomni(val, seen, top) do
    cond do
      val == S.noarg() ->
        U.absent()

      is_nil(val) ->
        if top, do: U.absent(), else: nil

      S.ismap(val) ->
        if seen?(seen, val) do
          nil
        else
          inner = [val | seen]

          Enum.reduce(S.keysof(val), %{}, fn key, acc ->
            Map.put(acc, to_string(key), toomni(S.getprop(val, key), inner, false))
          end)
        end

      S.islist(val) ->
        if seen?(seen, val) do
          nil
        else
          inner = [val | seen]
          n = S.size(val)

          if n == 0 do
            []
          else
            Enum.map(0..(n - 1), fn i -> toomni(S.getelem(val, i), inner, false) end)
          end
        end

      true ->
        val
    end
  end

  # A heap handle is reference-stable, so identity is the cycle test. Cyclic
  # reaches are SDK bookkeeping (client -> root ctx -> client), never corpus
  # data; a repeat becomes nil rather than looping forever.
  defp seen?(seen, val), do: Enum.any?(seen, fn s -> s === val end)

  # --- decision 4: no-value arity ------------------------------------------

  defp trimabsent(args) do
    args |> Enum.reverse() |> Enum.drop_while(&U.isabsent/1) |> Enum.reverse()
  end

  # --- decision 2: the subject boundary ------------------------------------

  # Anything that is not a one-argument function is NOT a subject: the SDK's
  # utility map carries plain values too (`struct` answers the module itself),
  # and omni asks the provider for a subject named after the SECTION.
  defp wrapsubject(subject) when not is_function(subject, 1), do: nil

  defp wrapsubject(subject) do
    fn args ->
      tally()
      sargs = args |> trimabsent() |> Enum.map(&tostruct/1)
      res = subject.(sargs)
      # The arguments go back in NON-top position: an argument that was a
      # JSON null is still a JSON null, it is only the RESULT slot that
      # decision 5 reads as absence.
      {Enum.map(sargs, fn a -> toomni(a, false) end), toomni(res)}
    end
  end

  # --- decision 3: retarget a ctx assertion onto the args channel ----------

  defp retargetctx(testspec) do
    set = U.get(testspec, "set")

    if U.ismap(testspec) and U.islist(set) do
      Map.put(testspec, "set", Enum.map(set, &retargetentry/1))
    else
      testspec
    end
  end

  defp retargetentry(entry) do
    check = U.get(entry, "match")

    retarget? =
      U.ismap(entry) and U.ismap(check) and Map.has_key?(check, "ctx") and
        not Map.has_key?(check, "args") and
        (Map.has_key?(entry, "ctx") or Map.has_key?(entry, "args"))

    if retarget? do
      moved =
        check
        |> Map.delete("ctx")
        |> Map.put("args", %{"0" => Map.get(check, "ctx")})

      Map.put(entry, "match", moved)
    else
      entry
    end
  end

  # --- flags ---------------------------------------------------------------
  #
  # The vendored runner reads `:null` and `:name` as ATOMS; a suite may spell
  # either. Translate rather than make every call site remember.

  defp normflags(nil), do: %{}

  defp normflags(flags) when is_map(flags) do
    Map.new(flags, fn
      {key, val} when is_binary(key) -> {String.to_atom(key), val}
      {key, val} -> {key, val}
    end)
  end

  defp normflags(_), do: %{}

  # --- the provider --------------------------------------------------------
  #
  # omni reads a provider as a map of hooks; the SDK it wraps rides along
  # under `:sdk`, which is where a corpus subject reaches the live client
  # (omni stamps the provider onto every ctx/args map entry as "client").

  defp sdkprovider(client) do
    utility = ProjectName.get_utility(client)

    %{
      @livekey => true,
      sdk: client,
      utility: utility,
      # Subjects are handed in per-set by the corpus suites; a by-name lookup
      # is answered from the utility for anything that asks.
      subject: fn name -> wrapsubject(lookup(utility, name)) end,
      # A DEF.client entry becomes another SDK instance, rewrapped with the
      # same shape rather than a bare hook map.
      client: fn options -> sdkprovider(ProjectName.test(nil, tostruct(options))) end,
      # Client options may reference the runner store.
      inject: fn options, store ->
        toomni(S.inject(tostruct(options), tostruct(store)), false)
      end,
      errify: &errify/1
    }
  end

  # Read `name` off the SDK's utility: the corpus spells subjects in
  # camelCase, the Elixir utility registers them in snake_case.
  defp lookup(utility, name) when is_binary(name) do
    found = S.getprop(utility, name)
    if found == nil, do: S.getprop(utility, snake(name)), else: found
  end

  defp lookup(_utility, _name), do: nil

  defp snake(name) do
    name
    |> String.replace(~r/([A-Z])/, "_\\1")
    |> String.downcase()
  end

  # The JSON form of an error, with the SDK error's `code` carried along -
  # the stock {name,message} shape drops it, and `match: {err: {code}}` is
  # how a refusal is asserted by kind rather than by message text. The ctx
  # an SDK error carries is NOT mirrored: it reaches the client, which
  # reaches the root ctx, which reaches the client again.
  def errify(%ProjectName.Error{} = err) do
    %{"name" => "Error", "message" => Exception.message(err), "code" => err.code || ""}
  end

  def errify(err) when is_exception(err) do
    %{"name" => err.__struct__ |> Module.split() |> List.last(), "message" => Exception.message(err)}
  end

  def errify(err), do: %{"name" => "Error", "message" => to_string(err)}

  # --- the runner ----------------------------------------------------------

  @doc """
  The corpus runner, in the shape the suites use.

  `specref` is a path to the shared corpus JSON (relative paths resolve
  against the current working directory, as the suites' `SDKREL/.sdk/...`
  constant assumes) or an already-parsed spec in omni's value model, which
  keeps the smoke test free of fixture files.

  Returns a function of the section name producing a map with `:spec`,
  `:runset`, `:runsetflags`, `:client` and `:sdk`.
  """
  def make_runner(specref, client) do
    specref =
      if is_binary(specref) and not String.starts_with?(specref, "/") do
        Path.expand(specref, File.cwd!())
      else
        specref
      end

    provider = sdkprovider(client)
    runner = Runner.make_runner(specref, provider)

    fn name ->
      runpack = runner.(name, %{})
      omniargs = runpack.runsetflags_args

      runsetflags = fn testspec, flags, subject ->
        omniargs.(retargetctx(testspec), normflags(flags), wrapsubject(subject))
      end

      %{
        spec: runpack.spec,
        client: provider,
        sdk: client,
        runsetflags: runsetflags,
        runset: fn testspec, subject -> runsetflags.(testspec, %{}, subject) end
      }
    end
  end

  @doc """
  Convert NULLMARK sentinels back into real nulls.

  NOT a delegation to omni's `nullmodifier/1`, deliberately: omni's RETURNS
  the replacement, while struct's `inject` passes this as its `modify` hook
  and expects it to WRITE `parent[key]` in place.
  """
  def null_modifier(val, key, parent, _inj) do
    cond do
      val == U.nullmark() -> S.setprop(parent, key, nil)
      is_binary(val) -> S.setprop(parent, key, String.replace(val, U.nullmark(), "null"))
      true -> :ok
    end
  end
end
