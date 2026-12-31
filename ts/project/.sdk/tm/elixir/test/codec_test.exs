# Every form, multipart and raw point this SDK has, driven through a real
# entity operation against a local listener that decodes what arrives. The
# cases come from the client's own config, so no case names an entity.

# What a slot is, by the table the generator writes on each entity module,
# and what a call on a point needs; every block below reads slots here.
defmodule ProjectName.CodecSlots do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H

  def entries(node), do: if(S.isnode(node), do: H.entries(node), else: [])

  def module(ename) do
    probe = ProjectName.new(ProjectName.Omni.at_path(S.jm(["base", "http://127.0.0.1:1", "auth", ProjectName.Omni.auth_off()])))
    mod = S.getprop(ProjectName.Omni.entity(probe, ename), "_module")
    if Code.ensure_loaded?(mod), do: mod
  end

  # An upload session's append is its driver's, not a slot.
  def session?(ename) do
    mod = module(ename)
    mod != nil and function_exported?(mod, :binary_session, 0)
  end

  # Whether a point of op moves the bytes of slot action, as a read or a write.
  def slot?(ename, way, opname, action), do: Map.get(Map.get(slots(ename), action || "", %{}), way) == opname

  # An entity's slots by name, the generator's own table.
  def slots(ename) do
    mod = module(ename)
    if mod != nil and function_exported?(mod, :binary_slots, 0), do: mod.binary_slots(), else: %{}
  end

  # Headers that state a transfer's length, coding, range or condition. A value of a
  # test's own there would spoil it, so a point that requires one goes without.
  @transfer_headers ["accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range", "transfer-encoding"]

  # The transfer header a call must give to reach an endpoint. The suite has no value
  # for one, so it leaves the endpoint out and says so. A call reaches its operation's
  # only endpoint, and the only one without an action, whatever it lacks.
  def transfer_header(ent, opname, point) do
    action = &S.getprop(S.getprop(&1, "select"), "$action")
    needed = Enum.map(entries(S.getprop(S.getprop(point, "select"), "exist")), &elem(&1, 1))

    rivals =
      Enum.filter(entries(S.getpath(ent, "op." <> opname <> ".points")), fn {_, one} ->
        action.(point) != nil or action.(one) == nil
      end)

    if length(rivals) > 1 do
      Enum.find_value(entries(S.getprop(S.getprop(point, "args"), "header")), fn {_, arg} ->
        wire = S.getprop(arg, "orig") || S.getprop(arg, "name")
        if S.getprop(arg, "name") in needed and String.downcase(wire) in @transfer_headers, do: wire
      end)
    end
  end

  # An operation's endpoints, less those left out.
  def reachable(ent, opname) do
    for {_, point} <- entries(S.getpath(ent, "op." <> opname <> ".points")),
        transfer_header(ent, opname, point) == nil,
        do: point
  end

  def label_of(ename, opname, point) do
    action = S.getprop(S.getprop(point, "select"), "$action")
    ename <> "." <> opname <> if(action == nil, do: "", else: ":" <> action)
  end

  def coded?(side), do: S.getprop(side, "kind") in ["form", "multipart", "raw"]

  # Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
  # sends the body of a write and reads the answer of a load.
  def coded do
    for {ename, ent} <- Enum.sort_by(entries(S.getprop(ProjectName.Config.make_config(), "entity")), &elem(&1, 0)),
        {opname, op} <- Enum.sort_by(entries(S.getprop(ent, "op")), &elem(&1, 0)),
        {_, point} <- entries(S.getprop(op, "points")),
        {sends, answers} <- [{coded?(S.getprop(point, "body")), coded?(S.getprop(point, "response"))}],
        sends or answers do
      {label_of(ename, opname, point),
       (sends and opname in ["create", "update", "patch"]) or (answers and opname == "load")}
    end
  end

  # The label of each endpoint left out with a line that names it.
  def left_out do
    for {ename, ent} <- Enum.sort_by(entries(S.getprop(ProjectName.Config.make_config(), "entity")), &elem(&1, 0)),
        {opname, op} <- Enum.sort_by(entries(S.getprop(ent, "op")), &elem(&1, 0)),
        {_, point} <- entries(S.getprop(op, "points")),
        wire = transfer_header(ent, opname, point),
        coded?(S.getprop(point, "body")) or coded?(S.getprop(point, "response")) do
      label = label_of(ename, opname, point)
      {label, "codec: " <> label <> " left out, its endpoint requires " <> wire}
    end
  end

  # A value for each path parameter a point names and each field its
  # selector requires.
  def args(point) do
    named = fn list -> for {_, p} <- entries(list), do: if(is_binary(p), do: p, else: S.getprop(p, "name")) end

    gone =
      for {_, arg} <- entries(S.getprop(S.getprop(point, "args"), "header")),
          String.downcase(S.getprop(arg, "orig") || S.getprop(arg, "name")) in @transfer_headers,
          do: S.getprop(arg, "name")

    (named.(S.getprop(S.getprop(point, "args"), "params")) ++ named.(S.getprop(S.getprop(point, "select"), "exist")))
    |> Enum.filter(&(is_binary(&1) and &1 not in gone))
    |> Enum.uniq()
    |> Enum.map(&{&1, "p1"})
  end
end

defmodule ProjectName.CodecTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S
  alias ProjectName.{Binary, BinaryHandle}

  # Each case: {label, kind, entity, opname, {action, at}}, read from the config as
  # this file compiles; the config's nodes do not outlive the compiler.
  @cases (fn ->
            alias ProjectName.Helpers, as: H
            ents = fn node -> if S.isnode(node), do: H.entries(node), else: [] end
            sorted = fn node -> Enum.sort_by(ents.(node), &elem(&1, 0)) end
            writes = ["create", "update", "patch"]

            session? = &ProjectName.CodecSlots.session?/1

            for {ename, ent} <- sorted.(S.getprop(ProjectName.Config.make_config(), "entity")),
                {opname, _} <- sorted.(S.getprop(ent, "op")),
                {point, at} <- Enum.with_index(ProjectName.CodecSlots.reachable(ent, opname)),
                {kind, side} <- [encoded: "body", rawsend: "body", bare: "body", rawread: "response"],
                code <- [S.getprop(S.getprop(point, side), "kind")],
                (kind == :encoded and code in ["form", "multipart"] and opname in writes) or
                  (kind == :rawsend and code == "raw" and opname in writes and not session?.(ename)) or
                  (kind == :bare and code == "raw" and opname in writes) or
                  (kind == :rawread and code == "raw" and opname == "load") do
              action = S.getprop(S.getprop(point, "select"), "$action")
              label = ProjectName.CodecSlots.label_of(ename, opname, point)

              # A raw body of bytes that is no slot's write is the operation's own.
              kind =
                if kind == :rawsend and S.getprop(S.getprop(point, side), "binary") == true and
                     not ProjectName.CodecSlots.slot?(ename, "write", opname, action),
                   do: :rawbody, else: kind

              {label, kind, ename, opname, {action, at}}
            end
          end).() ++
            (fn ->
               # The test feature's byte store, offline: each slot that answers
               # bytes, each write to such a slot, and each multipart field
               # that fills one.
               alias ProjectName.Helpers, as: H
               ents = fn node -> if S.isnode(node), do: H.entries(node), else: [] end
               sorted = fn node -> Enum.sort_by(ents.(node), &elem(&1, 0)) end
               points = &ProjectName.CodecSlots.reachable/2
               placed = &Enum.with_index(points.(&1, &2))
               bin? = fn node, kind -> S.getprop(node, "kind") == kind and S.getprop(node, "binary") == true end
               slot = fn point -> S.getprop(S.getprop(point, "select"), "$action") end

               Enum.flat_map(sorted.(S.getprop(ProjectName.Config.make_config(), "entity")), fn {ename, ent} ->
                 reads = for p <- points.(ent, "load"), bin?.(S.getprop(p, "response"), "raw"), do: slot.(p) || ""

                 writes =
                   for opname <- ["create", "update", "patch"], {p, at} <- placed.(ent, opname),
                       bin?.(S.getprop(p, "body"), "raw"), (slot.(p) || "") in reads,
                       ProjectName.CodecSlots.slot?(ename, "write", opname, slot.(p)),
                       do: {ename <> "." <> opname <> ": slot \"" <> (slot.(p) || "") <> "\" round-trips offline",
                         :store_write, ename, opname, {slot.(p), at}}

                 parts =
                   for {p, at} <- placed.(ent, "create"), S.getprop(S.getprop(p, "body"), "kind") == "multipart",
                       {_, field} <- ents.(S.getprop(S.getprop(p, "body"), "fields")),
                       S.getprop(field, "binary") == true, S.getprop(field, "name") in reads,
                       do: {ename <> ".create: multipart field \"" <> S.getprop(field, "name") <> "\" fills its slot offline",
                         :store_parts, ename, "create", {S.getprop(field, "name"), at}}

                 # A raw binary body that is no slot is the operation's own: in test
                 # mode it answers as declared, a record or text, and no bytes are kept.
                 plain =
                   for opname <- ["create", "update", "patch"], not ProjectName.CodecSlots.session?(ename),
                       {p, at} <- placed.(ent, opname), bin?.(S.getprop(p, "body"), "raw"),
                       not Map.has_key?(ProjectName.CodecSlots.slots(ename), slot.(p) || ""),
                       do: {ename <> "." <> opname <> ": a plain raw binary body answers a record offline",
                         :store_plain, ename, opname, {slot.(p), at}}

                 # A record created where nothing was seeded is read back by
                 # the entity's plain load, where it has one and the create
                 # answers a record.
                 plain_load? =
                   Enum.any?(points.(ent, "load"), &(slot.(&1) == nil and S.getprop(&1, "active") != false and
                     S.getprop(S.getprop(&1, "response"), "kind") != "raw"))

                 kept =
                   for p <- points.(ent, "create"), plain_load?,
                       S.getprop(S.getprop(p, "body"), "kind") == "multipart",
                       S.getprop(S.getprop(p, "response"), "kind") != "raw",
                       uniq: true,
                       do: {ename <> ".create" <> if(slot.(p) == nil, do: "", else: ":" <> slot.(p)) <>
                         ": a record created where nothing was seeded is kept", :store_kept, ename, "create", slot.(p)}

                 if(reads == [], do: [], else: [{ename <> ": data_set refuses a binary source", :refuse, ename, nil, nil}]) ++
                   Enum.map(Enum.uniq(reads), &{ename <> ": slot \"" <> &1 <> "\" answers 404 until seeded", :store_read,
                     ename, "load", if(&1 == "", do: nil, else: &1)}) ++ writes ++ parts ++ plain ++ kept
               end)
             end).()

  @left ProjectName.CodecSlots.left_out()
  @coded ProjectName.CodecSlots.coded()
  @missed (for {label, true} <- @coded,
               not Enum.any?(@cases, &(elem(&1, 0) == label)),
               not Enum.any?(@left, &(elem(&1, 0) == label)),
               do: label)

  Enum.each(@left, &IO.puts(elem(&1, 1)))

  setup_all do
    {:ok, net} = Agent.start(fn -> %{answer: %{}, arrivals: [], ran: 0, passed: 0} end)
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    spawn(fn -> serve(listen, net) end)

    on_exit(fn ->
      %{ran: ran, passed: passed} = Agent.get(net, & &1)
      IO.puts("codec: ran #{ran} case(s), #{ran - passed} failed")
      :gen_tcp.close(listen)
      Agent.stop(net)
    end)

    %{net: net, base: "http://127.0.0.1:#{port}"}
  end

  # ExUnit has no runtime skip, and a module whose tests all skip prints no tally.
  test "this SDK has a point to drive" do
    refute Enum.empty?(@coded), "no form, multipart or raw point was found"
    assert Enum.empty?(@missed), "no case drives " <> Enum.join(@missed, ", ")

    unless Enum.any?(@coded, &elem(&1, 1)) do
      IO.puts(
        "codec: skipped, the suite sends what a write sends and reads what a load reads, " <>
          "so it drives none of " <> Enum.map_join(@coded, ", ", &elem(&1, 0))
      )
    end
  end

  for {title, {label, kind, ename, opname, action}} <-
        ProjectName.Omni.titled(@cases, fn {label, kind, _, _, _} -> "#{label} #{kind}" end) do
    test title, %{net: net, base: base} do
      Agent.update(net, &%{&1 | answer: %{}, arrivals: [], ran: &1.ran + 1})

      run(unquote(kind), unquote(ename), unquote(opname), unquote(action), unquote(label), net, base)
      Agent.update(net, &%{&1 | passed: &1.passed + 1})
    end
  end

  # ---- the cases -----------------------------------------------------------

  defp entries(node), do: if(S.isnode(node), do: ProjectName.Helpers.entries(node), else: [])

  defp points_of(ename, opname) do
    S.getpath(ProjectName.Config.shared_config(), "entity." <> ename)
    |> ProjectName.CodecSlots.reachable(opname)
  end

  defp point_at(ename, opname, at), do: Enum.at(points_of(ename, opname), at)

  defp point_of(ename, opname, action),
    do: Enum.find(points_of(ename, opname), &(S.getprop(S.getprop(&1, "select"), "$action") == action))

  defp entity(base, ename) do
    client = ProjectName.new(ProjectName.Omni.at_path(S.jm(["base", base, "auth", ProjectName.Omni.auth_off()])))
    ent = ProjectName.Omni.entity(client, ename)
    assert ent != nil, "no accessor for " <> ename
    {ent, S.getprop(ent, "_module")}
  end

  defp params(point), do: ProjectName.CodecSlots.args(point)

  defp jmap(pairs), do: S.jm(Enum.flat_map(pairs, fn {k, v} -> [k, v] end))

  defp select(nil), do: []
  defp select(action), do: [{"$action", action}]

  defp content(name), do: "file:" <> name <> <<0, 0xFF>> <> "\r\n--"

  defp handle(mod, ent, nil), do: apply(mod, :binary, [ent])
  defp handle(mod, ent, slot), do: apply(mod, :binary, [ent, slot])

  # The data a form or multipart point is sent, and the parts it must arrive as.
  defp plan(body) do
    form = S.getprop(body, "kind") == "form"

    entries(S.getprop(body, "fields"))
    |> Enum.map(&elem(&1, 1))
    |> Enum.reduce({[], []}, fn field, {data, expect} ->
      name = S.getprop(field, "name")

      cond do
        S.getprop(field, "binary") == true ->
          type = if form, do: nil, else: S.getprop(field, "media") || "application/octet-stream"
          src = Binary.bytes(content(name), name: "/local/dir/" <> name <> ".bin", type: type)

          {data ++ [{name, src}],
           expect ++
             [if(form, do: {name, content(name)},
                else: {name, content(name), List.last(String.split(name, ["/", "\\"])) <> ".bin", type})]}

        S.getprop(field, "style") == "deepObject" and S.getprop(field, "list") == true ->
          {data ++ [{name, S.jt(["a", "b c"])}], expect ++ [{name <> "[]", "a"}, {name <> "[]", "b c"}]}

        S.getprop(field, "style") == "deepObject" ->
          {data ++ [{name, S.jm(["a", "b c", "d", S.jt([S.jm(["e", S.jt(["f"])])])])}],
           expect ++ [{name <> "[a]", "b c"}, {name <> "[d][0][e][]", "f"}]}

        S.getprop(field, "list") == true ->
          {data ++ [{name, S.jt(["a", "b c"])}], expect ++ [{name, "a"}, {name, "b c"}]}

        is_binary(S.getprop(field, "join")) ->
          {data ++ [{name, S.jt(["a", "b"])}], expect ++ [{name, "a" <> S.getprop(field, "join") <> "b"}]}

        true ->
          {data ++ [{name, "v\"" <> name <> "\r\n"}], expect ++ [{name, "v\"" <> name <> "\r\n"}]}
      end
    end)
  end

  defp run(:encoded, ename, opname, {action, at}, _label, net, base) do
    point = point_at(ename, opname, at)
    rb = S.getprop(point, "body")
    {data, expect} = plan(rb)
    answer(net, "application/json", ~s({"id":"p1"}))
    {ent, mod} = entity(base, ename)
    apply(mod, String.to_atom(opname), [ent, jmap(params(point) ++ select(action) ++ data)])
    arrived = arrived(net)
    names = Enum.map(expect, &elem(&1, 0))

    got =
      if S.getprop(rb, "kind") == "form" do
        assert header(arrived, "content-type") == S.getprop(rb, "media")
        URI.query_decoder(arrived.body) |> Enum.to_list()
      else
        multipart(arrived)
      end

    assert Enum.filter(got, &(elem(&1, 0) in names)) == expect
  end

  defp run(:rawsend, ename, opname, {action, at}, label, net, base) do
    point = point_at(ename, opname, at)
    rb = S.getprop(point, "body")
    answer(net, "application/json", ~s({"id":"p1"}))
    {ent, mod} = entity(base, ename)
    apply(mod, :data_set, [ent, jmap(params(point))])
    apply(mod, :match_set, [ent, jmap(params(point))])

    if S.getprop(rb, "binary") == true do
      got = BinaryHandle.put(handle(mod, ent, action), Binary.bytes(content(label), type: S.getprop(rb, "media")))
      assert got == ent
      assert arrived(net).body == content(label)
    else
      text = "text \"" <> label <> "\"\n"
      apply(mod, String.to_atom(opname), [ent, jmap(select(action) ++ [{"$body", text}])])
      assert arrived(net).body == text
    end

    assert header(arrived(net), "content-type") == S.getprop(rb, "media")
  end

  defp run(:rawbody, ename, opname, {action, at}, label, net, base) do
    point = point_at(ename, opname, at)
    media = S.getprop(S.getprop(point, "body"), "media")
    answer(net, "application/json", ~s({"id":"p1"}))
    {ent, mod} = entity(base, ename)
    source = Binary.bytes(content(label), type: media)
    got = apply(mod, String.to_atom(opname), [ent, jmap(params(point) ++ select(action) ++ [{"$body", source}])])
    assert got == ent
    assert arrived(net).body == content(label)
    assert header(arrived(net), "content-type") == media
  end

  defp run(:rawread, ename, opname, {action, at}, label, net, base) do
    point = point_at(ename, opname, at)
    rs = S.getprop(point, "response")
    {ent, mod} = entity(base, ename)
    apply(mod, :data_set, [ent, jmap(params(point))])
    apply(mod, :match_set, [ent, jmap(params(point))])
    reqmatch = jmap(params(point) ++ select(action))

    if S.getprop(rs, "binary") == true do
      answer(net, S.getprop(rs, "media"), content(label))
      assert BinaryHandle.bytes(handle(mod, ent, action)) == content(label)
      err = assert_raise ProjectName.Error, fn -> apply(mod, String.to_atom(opname), [ent, reqmatch]) end
      assert err.code == "binary_sink_required"
    else
      answer(net, S.getprop(rs, "media"), "café " <> label)
      explain = S.jm([])
      got = apply(mod, String.to_atom(opname), [ent, reqmatch, S.jm(["explain", explain])])
      assert got == ent
      assert S.getprop(apply(mod, :data_get, [ent]), "$body") == "café " <> label
      assert S.getprop(S.getprop(explain, "result"), "text") == "café " <> label
    end
  end

  defp run(:bare, ename, opname, {action, at}, _label, net, base) do
    point = point_at(ename, opname, at)
    small = ProjectName.new(ProjectName.Omni.at_path(S.jm(["base", base, "auth", ProjectName.Omni.auth_off(), "limit", S.jm(["buffer", 1024])])))
    {ent, mod} = entity_of(small, ename)
    mod.data_set(ent, jmap(params(point)))
    mod.match_set(ent, jmap(params(point)))
    pulled = :counters.new(1, [])
    stream = Stream.map(1..64, fn _ -> :counters.add(pulled, 1, 1) && :binary.copy(<<0>>, 512) end)
    call = fn body -> apply(mod, String.to_atom(opname), [ent, jmap(params(point) ++ select(action) ++ [{"$body", body}])]) end

    err = assert_raise ProjectName.Error, fn -> call.(stream) end
    assert err.code == "binary_too_large"
    assert err.msg =~ "Binary.stream(", err.msg
    assert :counters.get(pulled, 1) <= 4, "the stream was read on to chunk #{:counters.get(pulled, 1)}"
    assert Agent.get(net, & &1.arrivals) == [], "the body was sent"

    answer(net, "application/json", ~s({"id":"p1"}))
    call.(Stream.map([1], fn _ -> :binary.copy(<<0>>, 1024) end))
    assert byte_size(arrived(net).body) == 1024
  end

  defp run(:refuse, ename, _opname, _action, _label, _net, base) do
    {ent, mod} = entity(base, ename)
    mod.data_set(ent, S.jm(["title", "kept"]))
    lost = S.jm(["title", "lost", "meta", S.jm(["file", Binary.bytes("x")])])
    err = assert_raise ProjectName.Error, fn -> mod.data_set(ent, lost) end
    assert err.code == "binary_source_refused"
    assert err.msg =~ "meta.file", err.msg
    assert S.jsonify(mod.data_get(ent)) == S.jsonify(S.jm(["title", "kept"]))
  end

  defp run(:store_read, ename, _opname, action, _label, _net, _base) do
    point = point_of(ename, "load", action)
    slot = action || ""
    {_, ent, mod} = offline(ename, point)
    err = assert_raise ProjectName.Error, fn -> BinaryHandle.bytes(handle(mod, ent, action)) end
    assert err.msg =~ "404", err.msg

    seed = "seed" <> <<0>> <> slot
    media = S.getprop(S.getprop(point, "response"), "media")
    {_, ent, mod} = offline(ename, point, %{ename => %{"p1" => %{(if slot == "", do: "$body", else: slot) => %{"data" => seed, "type" => media}}}})
    assert BinaryHandle.bytes(handle(mod, ent, action)) == seed
  end

  defp run(:store_write, ename, opname, {action, at}, _label, _net, _base) do
    point = point_at(ename, opname, at)
    slot = action || ""
    {client, ent, mod} = offline(ename, point)
    mod.match_set(ent, jmap(params(point_of(ename, "load", action)) ++ params(point)))
    bytes = content("offline " <> slot)
    media = S.getprop(S.getprop(point, "body"), "media")
    assert BinaryHandle.put(handle(mod, ent, action), Binary.bytes(bytes, type: media)) == ent
    assert BinaryHandle.bytes(handle(mod, ent, action)) == bytes
    refute S.jsonify(mod.data_get(ent)) =~ "offline", "the bytes reached the record"
    store = S.getprop(test_feature(client), "slots").() |> S.getprop(ename) |> S.getprop("p1") |> S.getprop(if(slot == "", do: "$body", else: slot))
    assert S.keysof(store) == ["etag", "size", "type"]
    assert S.getprop(store, "size") == byte_size(bytes)
  end

  defp run(:store_plain, ename, opname, {action, at}, _label, _net, _base) do
    point = point_at(ename, opname, at)
    match = params(point)
    client = ProjectName.test(ProjectName.Helpers.deep(%{"entity" => %{ename => %{"p1" => Map.new(match)}}}))
    {ent, mod} = entity_of(client, ename)

    if opname != "create" do
      mod.data_set(ent, jmap(match))
      mod.match_set(ent, jmap(match))
    end

    source = Binary.bytes(content("plain " <> opname), type: S.getprop(S.getprop(point, "body"), "media"))
    assert apply(mod, String.to_atom(opname), [ent, jmap(match ++ select(action) ++ [{"$body", source}])]) == ent
    made = mod.data_get(ent)
    assert S.ismap(made), "no record was answered"

    if S.getprop(S.getprop(point, "response"), "kind") != "raw" do
      assert S.getprop(made, "id") != nil, "the record has no id: " <> S.jsonify(made)
    end

    refute S.jsonify(made) =~ "plain ", "the bytes reached the record"
    kept = S.getprop(S.getprop(test_feature(client), "slots").(), ename)
    assert kept == nil or S.size(kept) == 0, "the bytes were kept"
  end

  defp run(:store_parts, ename, opname, {field, at}, _label, _net, _base) do
    point = point_at(ename, opname, at)

    media =
      entries(S.getprop(S.getprop(point, "body"), "fields"))
      |> Enum.map(&elem(&1, 1))
      |> Enum.find_value(&if(S.getprop(&1, "name") == field, do: S.getprop(&1, "media")))

    client = ProjectName.test(ProjectName.Helpers.deep(%{"entity" => %{ename => %{}}}))
    {ent, mod} = entity_of(client, ename)
    bytes = content("part " <> field)
    action = S.getprop(S.getprop(point, "select"), "$action")
    mod.create(ent, jmap(params(point) ++ select(action) ++ [{field, Binary.bytes(bytes, type: media)}]))
    made = mod.data_get(ent)
    refute S.jsonify(made) =~ "part ", "the bytes reached the record"

    read = point_of(ename, "load", field)
    mod.match_set(ent, jmap(for {name, _} <- params(read), do: {name, S.getprop(made, name) || S.getprop(made, "id")}))
    assert BinaryHandle.bytes(handle(mod, ent, field)) == bytes
  end

  defp run(:store_kept, ename, _opname, action, _label, _net, _base) do
    points = &ProjectName.CodecSlots.reachable(S.getpath(ProjectName.Config.shared_config(), "entity." <> ename), &1)

    create =
      Enum.find(points.("create"), &(S.getprop(S.getprop(&1, "select"), "$action") == action and
        S.getprop(S.getprop(&1, "body"), "kind") == "multipart"))

    load =
      Enum.find(points.("load"), &(S.getprop(S.getprop(&1, "select"), "$action") == nil and
        S.getprop(&1, "active") != false and S.getprop(S.getprop(&1, "response"), "kind") != "raw"))

    client = ProjectName.test(ProjectName.Helpers.deep(%{"entity" => %{ename => %{}}}))
    {ent, mod} = entity_of(client, ename)
    select = if action == nil, do: [], else: [{"$action", action}]
    carried = Enum.reject(params(load), &(elem(&1, 0) == "id"))
    mod.create(ent, jmap(carried ++ params(create) ++ select ++ [{"title", "kept"}]))
    made = mod.data_get(ent)
    match = carried ++ [{"id", S.getprop(made, "id")}]
    assert S.getprop(mod.data_get(mod.load(ent, jmap(match))), "title") == "kept"
  end

  defp entity_of(client, ename) do
    ent = ProjectName.Omni.entity(client, ename)
    {ent, S.getprop(ent, "_module")}
  end

  # A test-mode client holding one record, p1, with the point's parameters.
  defp offline(ename, point, binary \\ nil) do
    id = Map.new(params(point))
    opts = %{"entity" => %{ename => %{"p1" => id}}}
    client = ProjectName.test(ProjectName.Helpers.deep(if binary, do: Map.put(opts, "binary", binary), else: opts))
    {ent, mod} = entity_of(client, ename)
    mod.data_set(ent, jmap(params(point)))
    mod.match_set(ent, jmap(params(point)))
    {client, ent, mod}
  end

  defp test_feature(client), do: Enum.find(S.getprop(client, "features"), &(S.getprop(&1, "name") == "test"))

  # ---- decoding --------------------------------------------------------------

  defp multipart(arrived) do
    type = header(arrived, "content-type")
    [_, boundary] = Regex.run(~r/boundary=([^;]+)/, type) || flunk("no boundary in " <> type)
    assert String.ends_with?(arrived.body, "--" <> boundary <> "--\r\n"), "the body does not close"

    arrived.body
    |> String.split("--" <> boundary)
    |> Enum.slice(1..-2)
    |> Enum.map(fn chunk ->
      [head, body] = :binary.split(chunk, "\r\n\r\n")
      head = binary_part(head, 2, byte_size(head) - 2)
      body = binary_part(body, 0, byte_size(body) - 2)

      disp =
        Regex.run(~r/^Content-Disposition: form-data; name="([^"]*)"(?:; filename="([^"]*)")?\r?$/m, head) ||
          flunk("a part without a disposition: " <> inspect(head))

      ctype = case Regex.run(~r/^Content-Type: ([^\r\n]*)/m, head), do: (nil -> nil; [_, t] -> t)

      case disp do
        [_, name] -> {name, body}
        [_, name, filename] -> {name, body, filename, ctype}
      end
    end)
  end

  defp header(arrived, name), do: Map.get(arrived.headers, name)

  # ---- the listener ----------------------------------------------------------

  defp answer(net, type, body), do: Agent.update(net, &%{&1 | answer: %{type: type, body: body}})

  defp arrived(net) do
    case Agent.get(net, & &1.arrivals) do
      [] -> flunk("nothing arrived")
      list -> List.last(list)
    end
  end

  defp serve(listen, net) do
    with {:ok, sock} <- :gen_tcp.accept(listen) do
      [head | rest] = :binary.split(read_head(sock, ""), "\r\n\r\n")
      [request | lines] = String.split(head, "\r\n")
      [method, path | _] = String.split(request, " ") ++ ["", ""]

      headers =
        for line <- lines, [k, v] <- [String.split(line, ":", parts: 2)], into: %{},
          do: {String.downcase(k), String.trim(v)}

      body = read_body(Enum.join(rest), sock, String.to_integer(Map.get(headers, "content-length", "0")))

      answer =
        Agent.get_and_update(net, fn st ->
          {st.answer, %{st | arrivals: st.arrivals ++ [%{method: method, path: path, headers: headers, body: body}]}}
        end)

      out = Map.get(answer, :body, "")

      :gen_tcp.send(sock, "HTTP/1.1 200 OK\r\nContent-Type: #{Map.get(answer, :type, "application/json")}\r\n" <>
        "Content-Length: #{byte_size(out)}\r\nConnection: close\r\n\r\n" <> out)

      :gen_tcp.close(sock)
      serve(listen, net)
    end
  end

  defp read_head(sock, acc) do
    if String.contains?(acc, "\r\n\r\n") do
      acc
    else
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, data} -> read_head(sock, acc <> data)
        _ -> acc
      end
    end
  end

  defp read_body(got, sock, length) do
    if byte_size(got) >= length do
      got
    else
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, data} -> read_body(got <> data, sock, length)
        _ -> got
      end
    end
  end
end

# A slot's transfer and other origins, through the client's own handle and
# its fetcher: the API redirects, a second origin records what reaches it. A
# download follows bare of every credential, an upload is refused, and the
# Location's query never reaches a diagnostic.
defmodule ProjectName.CodecOriginsTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S
  alias ProjectName.{Binary, BinaryHandle, Transfer}

  @secret "ORIGIN-SECRET-w2e3r4t5"
  @capability "CAPSIG-q1w2e3r4t5"

  @slots (fn ->
            alias ProjectName.Helpers, as: H
            ents = fn node -> if S.isnode(node), do: H.entries(node), else: [] end
            sorted = fn node -> Enum.sort_by(ents.(node), &elem(&1, 0)) end

            for {ename, ent} <- sorted.(S.getprop(ProjectName.Config.make_config(), "entity")),
                not ProjectName.CodecSlots.session?(ename),
                opname <- ["load", "update", "patch", "create"],
                point <- ProjectName.CodecSlots.reachable(ent, opname),
                rs <- [S.getprop(point, "response")],
                rb <- [S.getprop(point, "body")],
                way <- [(cond do
                  opname == "load" and S.getprop(rs, "kind") == "raw" and S.getprop(rs, "binary") == true -> :read
                  opname != "load" and S.getprop(rb, "kind") == "raw" and S.getprop(rb, "binary") == true -> :write
                  true -> nil
                end)],
                way != nil,
                action <- [S.getprop(S.getprop(point, "select"), "$action")],
                ProjectName.CodecSlots.slot?(ename, to_string(way), opname, action) do
              %{entity: ename, way: way, action: action,
                params: Enum.map(ProjectName.CodecSlots.args(point), &elem(&1, 0)),
                media: S.getprop(if(way == :read, do: rs, else: rb), "media")}
            end
          end).()

  @lack (if(Enum.any?(@slots, &(&1.way == :read)), do: [], else: ["no read slot to follow"]) ++
           if(Enum.any?(@slots, &(&1.way == :write)), do: [], else: ["no write slot to refuse"]))

  cond do
    @slots == [] ->
      @moduletag skip: "this SDK declares no binary slot"
      IO.puts("binary: origins skipped, this SDK declares no binary slot")
      IO.puts("binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)")

    @lack != [] ->
      IO.puts("binary: origins has " <> Enum.join(@lack, " and "))

    true ->
      :ok
  end

  # A signer that hashes the body cannot read a stream, so a stream goes out
  # on the scheme keyed pins. Decided as this file compiles, so ExUnit can
  # skip the stream cases where the API declares none, and say so.
  @keyless if(nil == ProjectName.Omni.keyed(nil), do: ProjectName.Omni.unkeyed())
  if @keyless, do: IO.puts("SKIP binary: origins, a stream: " <> @keyless)

  setup_all do
    {:ok, net} = Agent.start(fn -> %{arrivals: [], refused: 0, followed: 0, leaked: 0, other: nil} end)
    {api, apiport} = listen()
    {other, otherport} = listen()
    otherbase = "http://localhost:#{otherport}"
    Agent.update(net, &%{&1 | other: otherbase})
    spawn(fn -> accept(api, net, "api") end)
    spawn(fn -> accept(other, net, "other") end)

    on_exit(fn ->
      st = Agent.get(net, & &1)
      IO.puts("binary: origins refused #{st.refused} redirect(s), followed #{st.followed}, " <>
        "leaked #{st.leaked} credential(s)")
      :gen_tcp.close(api)
      :gen_tcp.close(other)
      Agent.stop(net)
    end)

    %{net: net, api: "http://127.0.0.1:#{apiport}", other: otherbase}
  end

  setup %{net: net} do
    Agent.update(net, &%{&1 | arrivals: []})
    :ok
  end

  test "this SDK has a slot to send to another origin" do
    assert @slots != [], "no binary slot was found"
  end

  for {title, slot} <-
        ProjectName.Omni.titled(@slots, fn slot ->
          "#{slot.entity} slot \"#{slot.action || ""}\": " <>
            if(slot.way == :read, do: "a download follows to another origin, bare",
              else: "an upload never follows to another origin")
        end) do
    test title, %{net: net, api: api} do
      slot = unquote(Macro.escape(slot))
      want = if slot.way == :read, do: slot.media, else: "application/json"
      client = client(api, [{"x-want", want}])
      ent = ProjectName.Omni.entity(client, slot.entity)
      mod = S.getprop(ent, "_module")
      ids = S.jm(Enum.flat_map(slot.params, &[&1, "p1"]))
      mod.data_set(ent, ids)
      mod.match_set(ent, ids)
      h = if slot.action == nil, do: mod.binary(ent), else: mod.binary(ent, slot.action)
      explain = S.jm([])

      if slot.way == :read do
        assert BinaryHandle.bytes(h, nil, S.jm(["explain", explain])) == "FAR-BYTES"
        assert wheres(net) == ["api", "other"]
        bare(net)
        refute S.jsonify(explain) =~ @capability
        Agent.update(net, &%{&1 | followed: &1.followed + 1})
      else
        err = assert_raise ProjectName.Error, fn ->
          BinaryHandle.put(h, Binary.bytes("UP", type: slot.media), nil, S.jm(["explain", explain]))
        end

        assert err.code == "binary_redirect_refused"
        assert wheres(net) == ["api"]
        assert S.size(explain) > 0, "the explain record is empty"
        refute (err.msg <> S.jsonify(explain)) =~ @capability, "the Location reached a diagnostic"
        Agent.update(net, &%{&1 | refused: &1.refused + 1})
      end
    end
  end

  test "a request that is not a transfer follows as before, and registers nothing", %{net: net, api: api} do
    {ctx, fetch} = fetcher(client(api))
    {res, nil} = fetch.(ctx, api <> "/dl-out", S.jm(["method", "GET", "headers", headers()]))
    assert S.getprop(res, "status") == 200
    assert wheres(net) == ["api", "other"]
    assert ProjectName.Utility.clean(ctx, @capability) == @capability

    {res, nil} = fetch.(ctx, api <> "/up-out", S.jm(["method", "PUT", "headers", headers(), "body", "UP"]))
    assert S.getprop(res, "status") == 307
  end

  test "a download takes another origin's Location as a secret", %{net: net, api: api} do
    {ctx, fetch} = fetcher(client(api))
    {res, nil} = fetch.(ctx, api <> "/dl-out", transfer("GET", "read"))
    assert S.getprop(res, "status") == 200
    assert wheres(net) == ["api", "other"]
    bare(net)
    refute ProjectName.Utility.clean(ctx, "at " <> Agent.get(net, & &1.other) <> "/file?sig=" <> @capability) =~ @capability
  end

  test "an upload to another origin is refused, whatever its direction", %{net: net, api: api} do
    {ctx, fetch} = fetcher(client(api))

    for fd <- [transfer("PUT", "write", "UP"), transfer("PUT", "read", "UP")] do
      Agent.update(net, &%{&1 | arrivals: []})
      {nil, err} = fetch.(ctx, api <> "/up-out", fd)
      assert err.code == "binary_redirect_refused"
      assert err.msg =~ "an upload never follows a redirect to another origin"
      assert wheres(net) == ["api"]
      Agent.update(net, &%{&1 | refused: &1.refused + 1})
    end
  end

  if @keyless, do: @tag(skip: @keyless)

  test "an upload of a stream to another origin is refused", %{net: net, api: api} do
    {ctx, fetch} = fetcher(streamer(api))
    {nil, err} = fetch.(ctx, api <> "/up-out", transfer("PUT", "write", Stream.map(["U", "P"], & &1)))
    assert err.code == "binary_redirect_refused"
    assert err.msg =~ "an upload never follows a redirect to another origin"
    assert wheres(net) == ["api"]
    Agent.update(net, &%{&1 | refused: &1.refused + 1})
  end

  test "an upload follows to a host the hosts option names, bare", %{net: net, api: api} do
    {ctx, fetch} = fetcher(client(api, [], ["localhost"]))
    {res, nil} = fetch.(ctx, api <> "/up-out", transfer("PUT", "write", "UP"))
    assert S.getprop(res, "status") == 200
    assert wheres(net) == ["api", "other"]
    assert List.last(Agent.get(net, & &1.arrivals)).body == "UP"
    bare(net)
  end

  if @keyless, do: @tag(skip: @keyless)

  test "a stream is sent again on a same-origin hop only from its reopen", %{net: net, api: api} do
    {ctx, fetch} = fetcher(streamer(api))
    body = fn -> Stream.map(["str", "eam"], & &1) end
    {nil, err} = fetch.(ctx, api <> "/up-in", transfer("PUT", "write", body.()))
    assert err.code == "binary_redirect_refused"
    assert err.msg =~ "cannot be sent again"
    assert wheres(net) == ["api"]

    Agent.update(net, &%{&1 | arrivals: []})
    opened = :counters.new(1, [])
    fd = transfer("PUT", "write", body.())
    S.setprop(fd, "reopen", fn -> :counters.add(opened, 1, 1) && body.() end)
    {res, nil} = fetch.(ctx, api <> "/up-in", fd)
    assert S.getprop(res, "status") == 200
    assert :counters.get(opened, 1) == 1
    arrivals = Agent.get(net, & &1.arrivals)
    assert Enum.map(arrivals, & &1.path) == ["/up-in", "/up-landed"]
    assert Enum.all?(arrivals, &(&1.body == "stream"))
    assert Enum.all?(arrivals, &(&1.headers["authorization"] == "Bearer " <> @secret))
  end

  test "a download to a host the hosts option does not name is refused", %{net: net, api: api} do
    {ctx, fetch} = fetcher(client(api, [], ["cdn.example.com"]))
    {nil, err} = fetch.(ctx, api <> "/dl-out", transfer("GET", "read"))
    assert err.code == "binary_redirect_refused"
    refute err.msg =~ @capability
    assert wheres(net) == ["api"]
    Agent.update(net, &%{&1 | refused: &1.refused + 1})
  end

  test "the hop rule", %{api: api} do
    {ctx, _} = fetcher(client(api))
    {listed, _} = fetcher(client(api, [], ["plain.example"]))
    read = S.jm(["direction", "read"])
    write = S.jm(["direction", "write"])
    hop = fn t, from, to -> Transfer.hop_refusal(if(to =~ "plain", do: listed, else: ctx), t, S.jm([]), from, to) end

    assert hop.(read, "https://a.example/x", "https://b.example/y") == nil
    assert hop.(read, "https://a.example/x", "http://b.example/y") =~ "https for http"
    assert hop.(read, "https://a.example/x", "http://a.example/y") =~ "https for http"
    assert hop.(read, "https://127.0.0.1/x", "http://localhost/y") =~ "https for http"
    assert hop.(read, "http://a.example/x", "http://b.example/y") =~ "only over https"
    assert hop.(read, "http://a.example/x", "ftp://b.example/y") =~ "leaves http"
    assert hop.(read, "http://127.0.0.1:1/x", "http://localhost:2/y") == nil
    assert hop.(read, "http://a.example/x", "http://plain.example/y") == nil
    assert hop.(read, "https://a.example/x", "http://plain.example/y") =~ "https for http"
    assert hop.(write, "https://a.example/x", "https://b.example/y") =~ "an upload never follows"
  end

  # ---- helpers ----------------------------------------------------------------

  defp headers, do: S.jm(["authorization", "Bearer " <> @secret])

  defp client(api, extra \\ [], hosts \\ nil), do: ProjectName.new(ProjectName.Omni.at_path(client_opts(api, extra, hosts)))

  defp streamer(api) do
    opts = client_opts(api, [], nil)
    ProjectName.new(ProjectName.Omni.at_path(ProjectName.Omni.keyed(opts) || opts))
  end

  defp client_opts(api, extra, hosts) do
    # Where this SDK carries it, retry is on: it repeats no refusal.
    carried = nil != S.getpath(ProjectName.Config.shared_config(), "feature.retry")
    retry = if carried, do: ["retry", S.jm(["active", true, "delay", S.jm(["min", 1])])], else: []
    binary = if hosts, do: ["binary", S.jm(["hosts", S.jt(hosts)])], else: []

    opts =
      S.jm(["base", api, "clean", S.jm(["values", S.jt([@secret])]),
        "headers", S.jm(Enum.flat_map([{"authorization", "Bearer " <> @secret} | extra], fn {k, v} -> [k, v] end)),
        "feature", S.jm(retry ++ binary)])

    ProjectName.Omni.signed(ProjectName.Omni.bound(opts, key: @secret, pass: @secret))
  end

  # The client's own fetcher, and a context under it.
  defp fetcher(client) do
    ctx = ProjectName.Context.new(S.jm([]), S.getprop(client, "_rootctx"))
    {ctx, &ProjectName.Utility.fetcher/3}
  end

  defp transfer(method, direction, body \\ nil) do
    fd = S.jm(["method", method, "headers", headers(), "transfer", S.jm(["slot", "file", "direction", direction])])
    if body != nil, do: S.setprop(fd, "body", body)
    fd
  end

  defp wheres(net), do: Enum.map(Agent.get(net, & &1.arrivals), & &1.where)

  defp bare(net) do
    arrivals = Agent.get(net, & &1.arrivals)
    assert Enum.any?(arrivals, &(&1.where == "api" and carries?(&1))),
           "the API itself was not sent the credential"

    leaked = Enum.count(arrivals, &(&1.where == "other" and carries?(&1)))
    Agent.update(net, &%{&1 | leaked: &1.leaked + leaked})
    assert leaked == 0, "a credential reached another origin"
  end

  # The credential where a listener may see it: where this API's own auth
  # puts it (a header, a Basic pair, a cookie, the query), or in the header
  # these cases set, which is all an API declaring no auth carries.
  defp carries?(arrival) do
    basic =
      case Regex.run(~r/^basic\s+(\S+)/i, to_string(arrival.headers["authorization"])) do
        [_, pair] -> with({:ok, plain} <- Base.decode64(pair), do: plain, else: (_ -> ""))
        _ -> ""
      end

    Enum.any?(Map.values(arrival.headers), &(&1 =~ @secret)) or arrival.url =~ @secret or basic =~ @secret
  end

  # ---- the listeners ------------------------------------------------------------

  defp listen do
    {:ok, l} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(l)
    {l, port}
  end

  defp accept(listen, net, where) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        pid = spawn(fn -> receive(do: (:go -> serve(sock, net, where))) end)
        :gen_tcp.controlling_process(sock, pid)
        send(pid, :go)
        accept(listen, net, where)

      _ ->
        :ok
    end
  end

  defp serve(sock, net, where) do
    [head, rest] = :binary.split(read_head(sock, ""), "\r\n\r\n")
    [request | lines] = String.split(head, "\r\n")
    [method, url | _] = String.split(request, " ") ++ ["", ""]

    headers =
      for line <- lines, [k, v] <- [String.split(line, ":", parts: 2)], into: %{},
        do: {String.downcase(k), String.trim(v)}

    body =
      if headers["transfer-encoding"] == "chunked",
        do: read_chunked(rest, sock, ""),
        else: read_body(rest, sock, String.to_integer(Map.get(headers, "content-length", "0")))

    path = hd(String.split(url, "?"))

    other =
      Agent.get_and_update(net, fn st ->
        {st.other, %{st | arrivals: st.arrivals ++ [%{where: where, method: method, path: path, url: url, headers: headers, body: body}]}}
      end)

    cond do
      where == "other" ->
        type = Map.get(headers, "x-want", "application/octet-stream")
        reply(sock, 200, [{"content-type", type}], if(method == "GET", do: "FAR-BYTES", else: "{}"))

      path == "/up-landed" ->
        reply(sock, 200, [{"content-type", "application/json"}], "{}")

      path == "/up-in" ->
        reply(sock, 307, [{"location", "/up-landed"}], "")

      path == "/dl-out" ->
        reply(sock, 302, [{"location", other <> "/file?sig=" <> @capability <> "&x=1"}], "")

      path == "/up-out" ->
        reply(sock, 307, [{"location", other <> "/up"}], "")

      true ->
        reply(sock, if(method == "GET", do: 302, else: 307), [{"location", other <> "/far?sig=" <> @capability}], "")
    end
  end

  defp reply(sock, status, headers, body) do
    :gen_tcp.send(sock, "HTTP/1.1 #{status} X\r\nConnection: close\r\n" <>
      Enum.map_join(headers ++ [{"content-length", "#{byte_size(body)}"}], "", fn {k, v} -> k <> ": " <> v <> "\r\n" end) <>
      "\r\n" <> body)

    :gen_tcp.close(sock)
  end

  defp read_head(sock, acc) do
    if String.contains?(acc, "\r\n\r\n") do
      acc
    else
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, data} -> read_head(sock, acc <> data)
        _ -> acc <> "\r\n\r\n"
      end
    end
  end

  defp read_body(got, sock, length) do
    if byte_size(got) >= length do
      got
    else
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, data} -> read_body(got <> data, sock, length)
        _ -> got
      end
    end
  end

  defp read_chunked(buf, sock, out) do
    case :binary.split(buf, "\r\n") do
      [size, rest] ->
        n = String.to_integer(String.trim(hd(String.split(size, ";"))), 16)

        if n == 0 do
          out
        else
          rest = read_body(rest, sock, n + 2)
          read_chunked(binary_part(rest, n + 2, byte_size(rest) - n - 2), sock, out <> binary_part(rest, 0, n))
        end

      _ ->
        case :gen_tcp.recv(sock, 0, 5000) do
          {:ok, data} -> read_chunked(buf <> data, sock, out)
          _ -> out
        end
    end
  end
end

# A file transfer's connect and idle limits, at the client's own fetcher
# against a listener that stalls each way. A record request keeps its own
# behaviour.
defmodule ProjectName.TransferLimitsTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S

  setup_all do
    {:ok, socks} = Agent.start(fn -> [] end)
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    spawn(fn -> accept(listen, socks) end)

    on_exit(fn ->
      :gen_tcp.close(listen)
      Enum.each(Agent.get(socks, & &1), &:gen_tcp.close/1)
      Agent.stop(socks)
    end)

    %{base: "http://127.0.0.1:#{port}"}
  end

  test "a download that never starts fails its connect limit", %{base: base} do
    assert_timeout(get(base, "/silent", %{"connect" => 60}), "connect", 60)
  end

  test "a download whose body stalls fails its idle limit as the body is read", %{base: base} do
    for path <- ["/stall-headers", "/stall-body"] do
      {res, nil} = get(base, path, %{"idle" => 1000})
      assert S.getprop(res, "status") == 200
      err = assert_raise ProjectName.Error, fn -> Enum.to_list(S.getprop(res, "stream")) end
      assert_timeout({nil, err}, "idle", 1000)
    end
  end

  test "an upload the server never reads fails its idle limit, and is not drained", %{base: base} do
    endless = Stream.repeatedly(fn -> :binary.copy("x", 65536) end)
    {ctx, fd} = call(base, %{"idle" => 100}, "PUT", "write")
    S.setprop(fd, "body", endless)
    started = System.monotonic_time(:millisecond)
    assert_timeout(ProjectName.Utility.fetcher(ctx, base <> "/stall-upload", fd), "idle", 100)
    assert System.monotonic_time(:millisecond) - started < 5000
  end

  # Well above the trickle's gaps, so a loaded machine cannot stall it.
  test "a download that trickles within its idle limit arrives whole", %{base: base} do
    {res, nil} = get(base, "/trickle", %{"idle" => 1500})
    assert IO.iodata_to_binary(Enum.to_list(S.getprop(res, "stream"))) == "xxxxxxxx"
  end

  # The reader holds off half as long again as the limit, then waits on the
  # network for a fraction of it: a clock that ran while it held off fires.
  test "a reader slower than the idle limit is not an idle network", %{base: base} do
    {res, nil} = get(base, "/late", %{"idle" => 1000})

    got =
      S.getprop(res, "stream")
      |> Stream.with_index()
      |> Enum.map(fn {chunk, i} -> if i == 0, do: Process.sleep(1500); chunk end)

    assert IO.iodata_to_binary(got) == "xx"
  end

  test "a record request is not held to a transfer's limits", %{base: base} do
    client = client(base, %{"connect" => 1, "idle" => 1})
    ctx = ProjectName.Context.new(S.jm([]), S.getprop(client, "_rootctx"))
    {res, nil} = ProjectName.Utility.fetcher(ctx, base <> "/trickle", S.jm(["method", "GET", "headers", S.jm([])]))
    assert S.getprop(res, "bytes").() == "xxxxxxxx"
  end

  # ---- helpers ----------------------------------------------------------------

  # With retry off: another attempt would find an upload's stream spent.
  defp client(base, limits) do
    binary = S.jm(Enum.flat_map(limits, fn {k, v} -> [k, v] end))

    ProjectName.new(ProjectName.Omni.at_path(
      S.jm(["base", base, "auth", ProjectName.Omni.auth_off(),
            "feature", S.jm(["binary", binary, "retry", S.jm(["active", false])])])))
  end

  defp call(base, limits, method, direction) do
    ctx = ProjectName.Context.new(S.jm([]), S.getprop(client(base, limits), "_rootctx"))
    {ctx, S.jm(["method", method, "headers", S.jm([]), "transfer", S.jm(["slot", "file", "direction", direction])])}
  end

  defp get(base, path, limits) do
    {ctx, fd} = call(base, limits, "GET", "read")
    ProjectName.Utility.fetcher(ctx, base <> path, fd)
  end

  defp assert_timeout({nil, err}, kind, ms) do
    assert %ProjectName.Error{code: "timeout"} = err
    assert err.timeout == %{"kind" => kind, "ms" => ms}

    assert err.msg ==
             if(kind == "connect",
               do: "File transfer did not start within its connect timeout of #{ms}ms",
               else: "File transfer moved no byte within its idle timeout of #{ms}ms")
  end

  # ---- the listener -------------------------------------------------------------

  defp accept(listen, socks) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        Agent.update(socks, &[sock | &1])
        pid = spawn(fn -> receive(do: (:go -> serve(sock))) end)
        :gen_tcp.controlling_process(sock, pid)
        send(pid, :go)
        accept(listen, socks)

      _ ->
        :ok
    end
  end

  defp serve(sock) do
    {:ok, head} = read_head(sock, "")
    [request | _] = String.split(head, "\r\n")
    [_, path | _] = String.split(request, " ") ++ ["", ""]
    ok = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"

    case path do
      "/silent" ->
        stall(sock)

      "/stall-headers" ->
        :gen_tcp.send(sock, ok <> "Content-Length: 10\r\n\r\n")
        stall(sock)

      "/stall-body" ->
        :gen_tcp.send(sock, ok <> "Content-Length: 10\r\n\r\n")
        Process.sleep(100)
        :gen_tcp.send(sock, "abc")
        stall(sock)

      "/stall-upload" ->
        # Reading would drain the upload, so this stall cannot see the client go.
        Process.sleep(10_000)
        :gen_tcp.close(sock)

      "/trickle" ->
        :gen_tcp.send(sock, ok <> "Content-Length: 8\r\nConnection: close\r\n\r\n")

        for _ <- 1..8 do
          Process.sleep(80)
          :gen_tcp.send(sock, "x")
        end

        :gen_tcp.close(sock)

      "/late" ->
        :gen_tcp.send(sock, ok <> "Content-Length: 2\r\nConnection: close\r\n\r\n")
        Process.sleep(100)
        :gen_tcp.send(sock, "x")
        Process.sleep(1600)
        :gen_tcp.send(sock, "x")
        :gen_tcp.close(sock)
    end
  end

  # A stall holds its connection until the client goes, or far past every
  # limit a case sets: a limit that does not fire fails the case rather than
  # hanging it.
  defp stall(sock) do
    :gen_tcp.recv(sock, 0, 10_000)
    :gen_tcp.close(sock)
  end

  defp read_head(sock, acc) do
    if String.contains?(acc, "\r\n\r\n") do
      {:ok, acc}
    else
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, data} -> read_head(sock, acc <> data)
        _ -> {:ok, acc}
      end
    end
  end
end

# A slot's bytes() with the binary feature off: the core read holds the
# type, identity and length rules by the functions the feature uses.
defmodule ProjectName.CodecCoreReadTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S
  alias ProjectName.BinaryHandle

  @slot (fn ->
           alias ProjectName.Helpers, as: H
           ents = fn node -> if S.isnode(node), do: H.entries(node), else: [] end
           # An upload session's offset read is its driver's, not a slot.
           session? = &ProjectName.CodecSlots.session?/1

           Enum.find_value(Enum.sort_by(ents.(S.getprop(ProjectName.Config.make_config(), "entity")), &elem(&1, 0)), fn {ename, ent} ->
             Enum.find_value(if(session?.(ename), do: [], else: ProjectName.CodecSlots.reachable(ent, "load")), fn p ->
               rs = S.getprop(p, "response")

               action = S.getprop(S.getprop(p, "select"), "$action")

               if S.getprop(rs, "kind") == "raw" and S.getprop(rs, "binary") == true and
                    ProjectName.CodecSlots.slot?(ename, "read", "load", action) do
                 %{entity: ename, action: action, media: S.getprop(rs, "media"),
                   params: Enum.map(ProjectName.CodecSlots.args(p), &elem(&1, 0))}
               end
             end)
           end)
         end).()

  @cases ["an answer whose coding is identity, listed twice, is read; identity is asked for",
          "a coded answer is refused", "an answer of another type is refused",
          "a body short of its declared length is truncated", "a read that fails is truncated, its cause unseen"]

  if @slot == nil do
    @moduletag skip: "this SDK declares no binary slot"
  end

  setup_all do
    {:ok, tally} = Agent.start(fn -> %{ran: 0, passed: 0} end)

    on_exit(fn ->
      %{ran: ran, passed: passed} = Agent.get(tally, & &1)
      IO.puts("codec: core read ran #{ran} case(s), #{ran - passed} failed")
      Agent.stop(tally)
    end)

    %{tally: tally}
  end

  for name <- @cases do
    test name, %{tally: tally} do
      Agent.update(tally, &%{&1 | ran: &1.ran + 1})
      run(unquote(name))
      Agent.update(tally, &%{&1 | passed: &1.passed + 1})
    end
  end

  defp jmap(pairs), do: S.jm(Enum.flat_map(pairs, fn {k, v} -> [k, v] end))

  # The bytes() of a client with no binary feature, over a scripted fetch;
  # {result or error, the request's headers}.
  defp read(headers, body) do
    {:ok, seen} = Agent.start_link(fn -> nil end)

    fetch = fn _url, fd ->
      Agent.update(seen, fn _ -> S.keep(S.getprop(fd, "headers")) end)
      {S.jm(["status", 200, "statusText", "OK", "headers", jmap(headers), "json", fn -> nil end, "stream", body]), nil}
    end

    sdk = ProjectName.new(ProjectName.Omni.at_path(jmap([{"base", "http://api.test"}, {"auth", ProjectName.Omni.auth_off()}, {"system", jmap([{"fetch", fetch}])}])))
    ent = ProjectName.Omni.entity(sdk, @slot.entity)
    mod = S.getprop(ent, "_module")
    ids = jmap(Enum.map(@slot.params, &{&1, "p1"}))
    mod.data_set(ent, ids)
    mod.match_set(ent, jmap(Enum.map(@slot.params, &{&1, "p1"})))
    h = if @slot.action == nil, do: mod.binary(ent), else: mod.binary(ent, @slot.action)

    out =
      try do
        BinaryHandle.bytes(h)
      rescue
        e in ProjectName.Error -> e
      end

    {out, Agent.get(seen, & &1)}
  end

  defp typed(extra), do: [{"content-type", @slot.media} | extra]

  defp run("an answer whose coding is identity, listed twice, is read; identity is asked for") do
    {got, sent} = read(typed([{"content-encoding", "identity, IDENTITY"}]), ["FILE"])
    assert got == "FILE"
    assert S.getprop(sent, "accept-encoding") == "identity"
  end

  defp run("a coded answer is refused") do
    {err, _} = read(typed([{"content-encoding", "gzip"}]), [:zlib.gzip("FILE")])
    assert err.code == "binary_type_unexpected"
    assert err.msg =~ "content-encoding gzip"
  end

  defp run("an answer of another type is refused") do
    {err, _} = read([{"content-type", "text/html"}], ["<html>"])
    assert err.code == "binary_type_unexpected"
  end

  defp run("a body short of its declared length is truncated") do
    {err, _} = read(typed([{"content-length", "200"}]), [:binary.copy("x", 100)])
    assert err.code == "binary_truncated"
    assert err.msg =~ "100 of the 200 bytes"
  end

  defp run("a read that fails is truncated, its cause unseen") do
    body = fn acc, fun -> Enumerable.reduce(Stream.map([1, 2], fn 1 -> :binary.copy("x", 40); 2 -> raise "socket gone at /local/y" end), acc, fun) end
    {err, _} = read(typed([{"content-length", "100"}]), body)
    assert err.code == "binary_truncated"
    refute (err.msg <> inspect(err)) =~ "/local/y"
  end
end
