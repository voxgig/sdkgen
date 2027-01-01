# Every binary slot this SDK has, moved through the binary feature against a
# local listener that honours ranges and validators, serves digests and a
# file name, and misbehaves when a case asks it to. The slots come from the
# client's own config, so no case names an entity.

# What a slot is, by the table the generator writes on each entity module,
# and what a call on a point needs; every block below reads slots here.
defmodule ProjectName.BinaryTestSlots do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H

  def entries(node), do: if(S.isnode(node), do: H.entries(node), else: [])

  # Whether a point of op moves the bytes of slot action, as a read or a write.
  def slot?(ename, way, opname, action) do
    mod = module(ename)
    table = if mod != nil and function_exported?(mod, :binary_slots, 0), do: mod.binary_slots(), else: %{}
    Map.get(Map.get(table, action || "", %{}), way) == opname
  end

  def named(list), do: for({_, p} <- entries(list), do: if(is_binary(p), do: p, else: S.getprop(p, "name")))

  # The name of each path parameter a point names and each field its
  # selector requires.
  def args(point) do
    (named(S.getprop(S.getprop(point, "args"), "params")) ++ named(S.getprop(S.getprop(point, "select"), "exist")))
    |> Enum.filter(&is_binary/1)
    |> Enum.uniq()
  end

  def points(ename, opname) do
    ent = S.getprop(S.getprop(ProjectName.Config.shared_config(), "entity"), ename)
    Enum.map(entries(S.getprop(S.getprop(S.getprop(ent, "op"), opname), "points")), &elem(&1, 1))
  end

  def action(point), do: S.getprop(S.getprop(point, "select"), "$action") || ""

  @kinds ["query", "header", "cookie"]

  # Headers that state a transfer's length, range or condition.
  @transfer_headers ["accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range"]

  # Headers that a transfer, or a feature that is on, sends by itself; the
  # client sends its config's own.
  @set_headers @transfer_headers ++ ["accept", "content-digest", "content-type", "cookie", "idempotency-key",
                                     "repr-digest", "traceparent", "user-agent", "x-client-id", "x-request-id",
                                     "x-span-id", "x-trace-id"]

  def kinds, do: @kinds

  defp set_header?(name) do
    own = S.getprop(S.getprop(ProjectName.Config.shared_config(), "options"), "headers")
    String.downcase(name) in (@set_headers ++ for({key, _} <- entries(own), do: String.downcase(key)))
  end

  defp cased("header", name), do: String.downcase(name)
  defp cased(_kind, name), do: name

  defp declared(point, kind), do: Enum.map(entries(S.getprop(S.getprop(point, "args"), kind)), &elem(&1, 1))

  def every_arg(point), do: Enum.flat_map(["params" | @kinds], &declared(point, &1))

  defp wire(arg) do
    orig = S.getprop(arg, "orig")
    if is_binary(orig) and orig != "", do: orig, else: S.getprop(arg, "name")
  end

  # The transfer header a call must give to reach a slot's endpoint, for which the suite
  # has no value: the slot is left out, by name. A call reaches its operation's only
  # endpoint, and the only one without an action, whatever it lacks.
  def transfer_header(ename, opname, point) do
    exist = named(S.getprop(S.getprop(point, "select"), "exist"))
    rivals = Enum.filter(points(ename, opname), &(action(point) != "" or action(&1) == ""))

    if length(rivals) > 1 do
      Enum.find_value(declared(point, "header"), fn arg ->
        if S.getprop(arg, "name") in exist and String.downcase(wire(arg)) in @transfer_headers, do: wire(arg)
      end)
    end
  end

  # What a slot's entity holds: what the endpoint requires, less each transfer header, and
  # less any other header sent by itself where the endpoint is its operation's only one.
  def held(ename, opname, point) do
    lone = length(points(ename, opname)) == 1
    sent? = &(String.downcase(&1) in @transfer_headers or (lone and set_header?(&1)))
    args(point) -- for(arg <- declared(point, "header"), sent?.(wire(arg)), do: S.getprop(arg, "name"))
  end

  # A value of its own for the nth argument, where its type is a plain one.
  def plain_value(arg, n) do
    type = S.getprop(arg, "type")

    case if(is_binary(type), do: String.replace(type, ~r/[^A-Z]/, "")) do
      word when word in ["STRING", "ANY"] -> "a#{n}"
      word when word in ["INTEGER", "NUMBER"] -> 10 + n
      "BOOLEAN" -> true
      _ -> nil
    end
  end

  # The arguments a point takes outside its path that hold one plain value,
  # each by a name no other one has.
  def slot_args(point) do
    exist = named(S.getprop(S.getprop(point, "select"), "exist"))
    times = Enum.frequencies(Enum.map(every_arg(point), &S.getprop(&1, "name")))

    for(kind <- @kinds, arg <- declared(point, kind), do: {kind, arg})
    |> Enum.reduce([], fn {kind, arg}, out ->
      name = S.getprop(arg, "name")
      value = plain_value(arg, length(out))

      if value == nil or times[name] != 1 or (kind == "header" and set_header?(wire(arg))),
        do: out,
        else: out ++ [%{kind: kind, name: name, wire: wire(arg), value: value, needed: name in exist}]
    end)
  end

  # The arguments outside their path that both endpoints send/4 calls declare.
  def session_args(ename) do
    append =
      Enum.find(Enum.flat_map(["update", "patch", "create"], &points(ename, &1)), fn point ->
        body = S.getprop(point, "body")
        S.getprop(body, "kind") == "raw" and S.getprop(body, "binary") == true
      end)

    same = &{&1.kind, &1.name, &1.wire}
    others = Enum.map(slot_args(append), same)
    Enum.filter(slot_args(List.first(points(ename, "load"))), &(same.(&1) in others))
  end

  # What a request carries under any name of these arguments, and what it is to.
  def carried(url, fetchdef, args) do
    headers = S.getprop(fetchdef, "headers")

    pairs = %{
      "query" => sent(Enum.at(String.split(url, "?", parts: 2), 1, ""), "&"),
      "header" => for({name, value} <- entries(headers), do: {name, to_string(value)}),
      "cookie" => sent(ProjectName.Transfer.header(headers, "cookie"), ";")
    }

    Enum.sort(
      for kind <- @kinds,
          {name, value} <- pairs[kind],
          at = cased(kind, name),
          Enum.any?(args, &(at in [cased(kind, &1.name), cased(kind, &1.wire)])),
          not (kind == "header" and set_header?(at)),
          do: "#{kind} #{at}=#{value}"
    )
  end

  defp sent(text, between) do
    for pair <- String.split(text, between), [name, value] <- [String.split(String.trim(pair), "=", parts: 2)],
        do: {URI.decode_www_form(name), URI.decode_www_form(value)}
  end

  def expected(args), do: Enum.sort(for arg <- args, do: "#{arg.kind} #{cased(arg.kind, arg.wire)}=#{arg.value}")

  # Every slot this SDK has, and each file part, as plain data, less those left out.
  def slots, do: Enum.filter(every_slot(), &(&1.needs == nil))

  # A line for each slot left out.
  def left_out do
    for s <- every_slot(), s.needs != nil, s.read or s.write or s.multipart do
      label = s.entity <> "." <> s.op <> if(s.slot == "", do: "", else: ":" <> s.slot)
      "binary: " <> label <> " left out, its endpoint requires " <> s.needs
    end
  end

  defp every_slot do
    ents = &entries/1
    sorted = fn node -> Enum.sort_by(ents.(node), &elem(&1, 0)) end
    bin? = fn node -> S.getprop(node, "kind") == "raw" and S.getprop(node, "binary") == true end

    for {ename, ent} <- sorted.(S.getprop(ProjectName.Config.shared_config(), "entity")),
        not session?(ename),
        {opname, op} <- sorted.(S.getprop(ent, "op")),
        {_, point} <- ents.(S.getprop(op, "points")) do
      action = S.getprop(S.getprop(point, "select"), "$action")
      rb = S.getprop(point, "body")
      file = Enum.find(Enum.map(ents.(S.getprop(rb, "fields")), &elem(&1, 1)), &(S.getprop(&1, "binary") == true))

      %{
        entity: ename,
        op: opname,
        slot: action || "",
        action: action,
        params: args(point),
        needs: transfer_header(ename, opname, point),
        held: held(ename, opname, point),
        read: opname == "load" and bin?.(S.getprop(point, "response")) and slot?(ename, "read", opname, action),
        write: opname in ["update", "patch", "create"] and bin?.(rb) and slot?(ename, "write", opname, action),
        multipart: opname in ["create", "update", "patch"] and S.getprop(rb, "kind") == "multipart" and file != nil,
        field: if(file, do: S.getprop(file, "name")),
        fieldmedia: if(file, do: S.getprop(file, "media")),
        media: S.getprop(S.getprop(point, "response"), "media"),
        bodymedia: S.getprop(rb, "media")
      }
    end
  end

  # The slots the hardening and transport blocks drive, read as they compile.
  def found do
    all = slots()

    plugins =
      if function_exported?(ProjectName.Config, :feature_plugins, 1),
        do: ProjectName.Config.feature_plugins("binary") |> Enum.map(& &1.name),
        else: []

    # A feature the SDK has, made as the client makes it; a name it lacks
    # makes the base feature.
    featured = fn name -> S.getprop(ProjectName.Features.make_feature(name), "name") == name end

    %{
      read: Enum.find(all, & &1.read),
      write: Enum.find(all, & &1.write),
      multipart: Enum.find(all, & &1.multipart),
      plugins: plugins,
      recorders: Enum.filter(["audit", "metrics"], featured),
      netsim: S.getprop(S.getprop(ProjectName.Config.shared_config(), "feature"), "netsim") != nil,
      validate: S.getprop(S.getprop(ProjectName.Config.shared_config(), "feature"), "validate") != nil
    }
  end

  # An SDK with no slot and no upload session has nothing to drive: every
  # block skips, and the main block says why once.
  def no_slot? do
    f = found()

    f.read == nil and f.write == nil and f.multipart == nil and
      not Enum.any?(entries(S.getprop(ProjectName.Config.shared_config(), "entity")), fn {e, _} -> session?(e) end)
  end

  # A block that needs what this SDK lacks is left out, and says so once,
  # with its counted line at zero.
  def lacking(block, why) do
    at = "binary: " <> if(block == "", do: "", else: block <> " ")
    IO.puts(at <> "skipped, " <> why)
    IO.puts(at <> "ran 0 case(s), 0 failed")
  end

  # An upload session entity, by the mark its module carries: its append is
  # its driver's, not a slot.
  def session?(ename) do
    mod = module(ename)
    mod != nil and function_exported?(mod, :binary_session, 0)
  end

  # One client names the module of every entity, and its nodes are then freed.
  defp module(ename) do
    key = {__MODULE__, :modules}

    if :persistent_term.get(key, nil) == nil do
      :persistent_term.put(key, S.scope(fn ->
        probe = ProjectName.new(ProjectName.Omni.at_path(S.jm(["base", "http://127.0.0.1:1", "auth", ProjectName.Omni.auth_off()])))

        for {name, _} <- entries(S.getprop(ProjectName.Config.shared_config(), "entity")), into: %{} do
          {name, S.getprop(ProjectName.Omni.entity(probe, name), "_module")}
        end
      end))
    end

    mod = :persistent_term.get(key)[ename]
    if Code.ensure_loaded?(mod), do: mod
  end
end

defmodule ProjectName.BinaryFeatureTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S
  alias ProjectName.{Binary, BinaryHandle}

  @etag "\"v1\""
  @size 70000

  # The slots and the plugins, read as this file compiles; the config's
  # nodes do not outlive the compiler.
  @found (fn ->
            alias ProjectName.Helpers, as: H
            ents = fn node -> if S.isnode(node), do: H.entries(node), else: [] end
            sorted = fn node -> Enum.sort_by(ents.(node), &elem(&1, 0)) end
            writes = ["update", "patch", "create"]

            session? = &ProjectName.BinaryTestSlots.session?/1
            slot? = &ProjectName.BinaryTestSlots.slot?/4

            all =
              for {ename, ent} <- sorted.(S.getprop(ProjectName.Config.shared_config(), "entity")),
                  not session?.(ename),
                  {opname, op} <- sorted.(S.getprop(ent, "op")),
                  {_, point} <- ents.(S.getprop(op, "points")) do
                action = S.getprop(S.getprop(point, "select"), "$action")
                rs = S.getprop(point, "response")
                rb = S.getprop(point, "body")
                parts = Enum.map(ents.(S.getprop(point, "parts")), &to_string(elem(&1, 1)))
                fields = Enum.map(ents.(S.getprop(rb, "fields")), &elem(&1, 1))
                file = Enum.find(fields, &(S.getprop(&1, "binary") == true))

                %{
                  entity: ename,
                  op: opname,
                  slot: action || "",
                  action: action,
                  parts: parts,
                  url: "/" <> Enum.map_join(parts, "/", &if(String.starts_with?(&1, "{"), do: "p1", else: &1)),
                  args: ProjectName.BinaryTestSlots.args(point),
                  held: ProjectName.BinaryTestSlots.held(ename, opname, point),
                  needs: ProjectName.BinaryTestSlots.transfer_header(ename, opname, point),
                  read: opname == "load" and S.getprop(rs, "kind") == "raw" and S.getprop(rs, "binary") == true and
                    slot?.(ename, "read", opname, action),
                  write: opname in writes and S.getprop(rb, "kind") == "raw" and S.getprop(rb, "binary") == true and
                    slot?.(ename, "write", opname, action),
                  multipart: opname in ["create", "update", "patch"] and S.getprop(rb, "kind") == "multipart" and file != nil,
                  field: if(file, do: S.getprop(file, "name")),
                  media: S.getprop(rs, "media")
                }
              end

            writes_once =
              Enum.reduce(Enum.filter(all, & &1.write), [], fn s, acc ->
                if Enum.any?(acc, &(&1.entity == s.entity and &1.slot == s.slot)), do: acc, else: acc ++ [s]
              end)

            plugins =
              if function_exported?(ProjectName.Config, :feature_plugins, 1),
                do: ProjectName.Config.feature_plugins("binary") |> Enum.map(& &1.name) |> Enum.sort(),
                else: []

            reached = fn some -> Enum.filter(some, &(&1.needs == nil)) end

            %{read: reached.(Enum.filter(all, & &1.read)), write: reached.(writes_once),
              multipart: reached.(Enum.filter(all, & &1.multipart)), plugins: plugins}
          end).()

  @plugins @found.plugins

  # Whether the temporary directory holds a 255-byte name at all.
  @long_names (fn ->
                 dir = Path.join(System.tmp_dir!(), "binary-names-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower))
                 File.mkdir_p!(dir)
                 held = File.write(Path.join(dir, String.duplicate("n", 255)), "") == :ok
                 File.rm_rf!(dir)
                 held
               end).()

  @read_cases [
                "bytes reads the whole file, verified",
                "bytes reads a range start length",
                "bytes reads a range last",
                "a range the server ignores is refused, unless taken whole",
                "a 206 for another range is refused",
                "an invalid range is refused before any request",
                "an undeclared media type is refused",
                "a compressed answer is refused",
                "fewer bytes than declared is a failed transfer",
                "past limit.buffer is refused in memory",
                "past limit.buffer with no declared length is refused as it arrives",
                "a digest that does not match fails closed",
                "a SHA-512 Content-Digest is verified",
                "digest.required refuses a file with no digest",
                "read false refuses before any request",
                "progress reports the count, and once at the end",
                "a progress callback that raises, throws or exits is ignored"
              ] ++
                if("stream" in @plugins,
                  do: ["stream yields the file a chunk at a time", "stream fails on its last read when bytes are missing",
                    "pipe writes into a function and a Collectable",
                    "pipe() lets go of a Collectable however it ends"],
                  else: ["stream and pipe name the stream plugin"]) ++
                if("fs" in @plugins,
                  do: ["save writes the file whole, owner-only, and never over one", "save never writes through a link",
                    "a failed save leaves no partial file", "an undeclared length past size.max fails, and leaves no partial file",
                    "a cancelled save leaves no partial file"] ++
                    if(@long_names, do: ["a destination name of 255 bytes is saved, and leaves no partial"], else: []) ++
                    Enum.map(["../../etc/passwd", "/abs/x.wav", "C:\\dir\\y.wav", "CON.wav", "a\x01b\r\n.wav", ".."],
                      &("save_into makes the name " <> inspect(&1) <> " safe")),
                  else: ["save and save_into name the fs plugin"])

  @write_cases [
                 "put sends bytes and resolves to the entity",
                 "a string is content, never a path",
                 "put is conditional",
                 "write false refuses before any request, by handle and by operation"
               ] ++
                 if("digest" in @plugins, do: ["put sends a digest of the content"], else: []) ++
                 if("fs" in @plugins,
                   do: ["put streams a file named in code", "a failed upload of a file carries neither its bytes nor its path",
                     "a file that holds no bytes arrives with a length of zero", "a file is sent again from its reopen"],
                   else: ["Binary.path names the fs plugin"]) ++
                 if("stream" in @plugins,
                   do: ["put streams a source once, and refuses it spent", "a stream reaches the transport as a write, with no reopen",
                     "a stream that holds no bytes arrives with a length of zero",
                     "a source that breaks mid-send fails the put, naming its class",
                     "a signal in the middle of an upload gives its request no end",
                     "a stream moves past limit.buffer"],
                   else: ["Binary.stream names the stream plugin"])

  @cases (for s <- @found.read, c <- @read_cases, do: {:read, c, s}) ++
           (for s <- @found.write, c <- @write_cases, do: {:write, c, s}) ++
           (for s <- @found.multipart, do: {:multipart, "a multipart body carries its file part", s})

  for line <- ProjectName.BinaryTestSlots.left_out(), do: IO.puts(line)

  # An SDK built with every feature need not declare a binary slot: its tests
  # skip, and the binary lane, which requires the counted line, still fails.
  cond do
    ProjectName.BinaryTestSlots.no_slot?() ->
      @moduletag skip: "this SDK declares no binary slot"
      IO.puts("binary: skipped, this SDK declares no binary slot")

      for block <- ["", "store ", "arguments ", "resume ", "session ", "hardening ", "transport "],
          do: IO.puts("binary: " <> block <> "ran 0 case(s), 0 failed")

    @found.read == [] and @found.write == [] and @found.multipart == [] ->
      @moduletag skip: "this SDK declares no binary slot, only upload sessions"
      ProjectName.BinaryTestSlots.lacking("", "this SDK declares no binary slot, only upload sessions")

    true ->
      :ok
  end

  setup_all do
    {:ok, net} = Agent.start(fn -> %{fault: nil, name: "take.bin", arrivals: [], ran: 0, passed: 0} end)
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    spawn(fn -> accept(listen, net) end)
    root = Path.join(System.tmp_dir!(), "binary-test-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower))
    :persistent_term.put({__MODULE__, :root}, root)

    on_exit(fn ->
      %{ran: ran, passed: passed} = Agent.get(net, & &1)
      IO.puts("binary: ran #{ran} case(s), #{ran - passed} failed")
      File.rm_rf(root)
      :gen_tcp.close(listen)
      Agent.stop(net)
    end)

    %{net: net, base: "http://127.0.0.1:#{port}"}
  end

  test "this SDK has a binary slot to drive" do
    assert @cases != [], "no binary slot was found"
  end

  if "fs" in @plugins and not @long_names do
    @tag skip: "the temporary directory holds no 255-byte name"
    test "a destination name of 255 bytes is saved, and leaves no partial", do: :ok
  end

  for {kind, name, slot} <- @cases do
    @tag timeout: 60_000
    test "#{slot.entity}.#{slot.op}#{if slot.slot == "", do: "", else: ":" <> slot.slot}: #{name}",
         %{net: net, base: base} do
      Agent.update(net, &%{&1 | fault: nil, name: "take.bin", arrivals: [], ran: &1.ran + 1})
      run(unquote(kind), unquote(name), unquote(Macro.escape(slot)), net, base)
      Agent.update(net, &%{&1 | passed: &1.passed + 1})
    end
  end

  # ---- helpers ----------------------------------------------------------------

  defp has(plugin), do: plugin in @plugins

  defp jmap(pairs), do: S.jm(Enum.flat_map(pairs, fn {k, v} -> [k, v] end))

  defp params(slot), do: Enum.map(slot.args, &{&1, "p1"})

  defp select(slot), do: if(slot.action == nil, do: [], else: [{"$action", slot.action}])

  # The listener finds a file by its route, to which a project may add a prefix.
  defp client(base, opts \\ [], sdkopts \\ []) do
    ProjectName.new(ProjectName.Omni.at_path(
      jmap([{"base", base}, {"auth", ProjectName.Omni.auth_off()}, {"path", jmap([{"prefix", ""}, {"suffix", ""}])} | sdkopts] ++ [{"feature", jmap([{"binary", jmap([{"active", true} | opts])}])}])))
  end

  defp handle(client, slot) do
    ent = ProjectName.Omni.entity(client, slot.entity)
    mod = S.getprop(ent, "_module")
    mod.data_set(ent, jmap(Enum.map(slot.held, &{&1, "p1"})))
    mod.match_set(ent, jmap(Enum.map(slot.held, &{&1, "p1"})))
    h = if slot.slot == "", do: mod.binary(ent), else: mod.binary(ent, slot.slot)
    {ent, mod, h}
  end

  defp refused(fun) do
    try do
      fun.()
      flunk("expected a refusal")
    rescue
      e in ProjectName.Error -> e
    end
  end

  defp sha(alg, body) do
    alg <> "=:" <> Base.encode64(:crypto.hash(if(alg == "sha-256", do: :sha256, else: :sha512), body)) <> ":"
  end

  # A directory under the block's own, removed when the block ends.
  defp tmpdir do
    dir = Path.join(:persistent_term.get({__MODULE__, :root}), Base.encode16(:crypto.strong_rand_bytes(6), case: :lower))
    File.mkdir_p!(dir)
    dir
  end

  defp file(url), do: for(i <- 0..(@size - 1), into: <<>>, do: <<rem(i * 7 + byte_size(url), 256)>>)

  defp arrivals(net), do: Agent.get(net, & &1.arrivals)

  # The listener records a request once it has ended.
  defp arrived(net) do
    Enum.find_value(1..100, fn _ -> List.first(arrivals(net)) || (Process.sleep(20) && nil) end)
  end

  # Whether this OS process holds the file open, where /proc can say.
  defp held?(path) do
    fds = "/proc/self/fd"
    File.dir?(fds) and Enum.any?(File.ls!(fds), &(File.read_link(Path.join(fds, &1)) == {:ok, Path.expand(path)}))
  end
  defp fault(net, f, name \\ "take.bin"), do: Agent.update(net, &%{&1 | fault: f, name: name})

  # A transport that answers with the listener's headers and one byte fewer
  # than they declare, as a reader: the response `stream` of the contract.
  defp short_fetch do
    fn url, fetchdef ->
      hs = for {k, v} <- ProjectName.Helpers.entries(S.getprop(fetchdef, "headers")), do: {to_charlist(k), to_charlist(to_string(v))}
      {:ok, {{_, status, _}, rh, body}} = :httpc.request(:get, {to_charlist(url), hs}, [], body_format: :binary)
      headers = Enum.reduce(rh, S.jm([]), fn {k, v}, acc -> S.setprop(acc, String.downcase(to_string(k)), to_string(v)) end)

      {S.jm(["status", status, "statusText", "OK", "headers", headers, "json", fn -> nil end,
         "stream", [binary_part(body, 0, byte_size(body) - 1)]]), nil}
    end
  end

  defp label(slot), do: slot.entity <> "." <> slot.op <> if(slot.slot == "", do: "", else: ":" <> slot.slot)

  # ---- read cases -------------------------------------------------------------

  defp run(:read, "bytes reads the whole file, verified", slot, net, base) do
    {_, _, h} = handle(client(base), slot)
    assert BinaryHandle.bytes(h) == file(slot.url)
    info = BinaryHandle.info(h)
    assert info["size"] == @size
    assert info["etag"] == @etag
    assert info["name"] == "take.bin"
    assert info["digest"]["verified"] == has("digest")
    assert hd(arrivals(net)).headers["accept-encoding"] == "identity"
  end

  defp run(:read, "bytes reads a range start length", slot, net, base) do
    {_, _, h} = handle(client(base), slot)
    assert BinaryHandle.bytes(h, range: [start: 10, length: 5]) == binary_part(file(slot.url), 10, 5)
    assert hd(arrivals(net)).headers["range"] == "bytes=10-14"
    assert BinaryHandle.info(h)["range"] == %{"start" => 10, "end" => 14, "total" => @size}
  end

  defp run(:read, "bytes reads a range last", slot, _net, base) do
    {_, _, h} = handle(client(base), slot)
    assert BinaryHandle.bytes(h, range: [last: 4]) == binary_part(file(slot.url), @size - 4, 4)
  end

  defp run(:read, "a range the server ignores is refused, unless taken whole", slot, net, base) do
    fault(net, "norange")
    {_, _, h} = handle(client(base), slot)
    assert refused(fn -> BinaryHandle.bytes(h, range: [start: 0, length: 4]) end).code == "binary_range_ignored"
    assert byte_size(BinaryHandle.bytes(h, range: [start: 0, length: 4], acceptWhole: true)) == @size
  end

  defp run(:read, "a 206 for another range is refused", slot, net, base) do
    fault(net, "badrange")
    {_, _, h} = handle(client(base), slot)
    assert refused(fn -> BinaryHandle.bytes(h, range: [start: 0, length: 4]) end).code == "binary_truncated"
  end

  defp run(:read, "an invalid range is refused before any request", slot, net, base) do
    {_, _, h} = handle(client(base), slot)
    assert refused(fn -> BinaryHandle.bytes(h, range: [start: -1, length: 4]) end).code == "binary_range_invalid"
    assert arrivals(net) == []
  end

  defp run(:read, "an undeclared media type is refused", slot, net, base) do
    fault(net, "wrongtype")
    {_, _, h} = handle(client(base), slot)
    assert refused(fn -> BinaryHandle.bytes(h) end).code == "binary_type_unexpected"
  end

  defp run(:read, "a compressed answer is refused", slot, net, base) do
    fault(net, "gzip")
    {_, _, h} = handle(client(base), slot)
    assert refused(fn -> BinaryHandle.bytes(h) end).code == "binary_type_unexpected"
  end

  defp run(:read, "fewer bytes than declared is a failed transfer", slot, _net, base) do
    {_, _, h} = handle(client(base, [], [{"system", jmap([{"fetch", short_fetch()}])}]), slot)
    assert refused(fn -> BinaryHandle.bytes(h) end).code == "binary_truncated"
  end

  defp run(:read, "past limit.buffer is refused in memory", slot, _net, base) do
    {_, _, h} = handle(client(base, [], [{"limit", jmap([{"buffer", 100}])}]), slot)
    assert refused(fn -> BinaryHandle.bytes(h) end).code == "binary_too_large"
  end

  defp run(:read, "past limit.buffer with no declared length is refused as it arrives", slot, net, base) do
    fault(net, "chunked")
    {_, _, h} = handle(client(base, [], [{"limit", jmap([{"buffer", 100}])}]), slot)
    assert refused(fn -> BinaryHandle.bytes(h) end).code == "binary_too_large"
  end

  defp run(:read, "a digest that does not match fails closed", slot, net, base) do
    fault(net, "corrupt")
    {_, _, h} = handle(client(base), slot)

    if has("digest") do
      assert refused(fn -> BinaryHandle.bytes(h) end).code == "binary_digest_mismatch"
    else
      BinaryHandle.bytes(h)
      assert BinaryHandle.info(h)["digest"]["verified"] == false
    end
  end

  defp run(:read, "a SHA-512 Content-Digest is verified", slot, net, base) do
    fault(net, "sha512")
    {_, _, h} = handle(client(base), slot)
    BinaryHandle.bytes(h)
    assert BinaryHandle.info(h)["digest"] == %{"algorithm" => "sha-512", "verified" => has("digest")}
  end

  defp run(:read, "digest.required refuses a file with no digest", slot, net, base) do
    fault(net, "nodigest")
    {_, _, h} = handle(client(base, [{"digest", jmap([{"required", true}])}]), slot)
    assert refused(fn -> BinaryHandle.bytes(h) end).code == "binary_digest_required"
  end

  defp run(:read, "read false refuses before any request", slot, net, base) do
    {_, _, h} = handle(client(base, [{"read", false}]), slot)
    assert refused(fn -> BinaryHandle.bytes(h) end).code == "binary_denied"

    if has("fs") do
      dir = tmpdir()
      File.write!(Path.join(dir, "kept.bin"), "mine")
      assert refused(fn -> BinaryHandle.save(h, Path.join(dir, "kept.bin")) end).code == "binary_denied"
    end

    assert arrivals(net) == []
  end

  defp run(:read, "progress reports the count, and once at the end", slot, _net, base) do
    {:ok, seen} = Agent.start_link(fn -> [] end)
    {_, _, h} = handle(client(base), slot)
    BinaryHandle.bytes(h, nil, progress: fn p -> Agent.update(seen, &(&1 ++ [p])) end)
    all = Agent.get(seen, & &1)
    assert all != []
    assert List.last(all) == %{"slot" => slot.slot, "direction" => "read", "count" => @size,
             "total" => @size, "attempt" => 1, "restarted" => false}
  end

  defp run(:read, "a progress callback that raises, throws or exits is ignored", slot, _net, base) do
    {_, _, h} = handle(client(base), slot)

    for fail <- [fn _ -> raise "the callback broke" end, fn _ -> throw(:the_callback) end, fn _ -> exit(:the_callback) end] do
      assert BinaryHandle.bytes(h, nil, progress: fail) == file(slot.url)

      if has("fs") do
        dir = tmpdir()
        path = Path.join(dir, "x.bin")
        BinaryHandle.save(h, path, nil, progress: fail)
        assert File.read!(path) == file(slot.url)
        assert File.ls!(dir) == ["x.bin"]
      end
    end
  end

  defp run(:read, "stream yields the file a chunk at a time", slot, _net, base) do
    {_, _, h} = handle(client(base), slot)
    reader = BinaryHandle.stream(h)
    assert IO.iodata_to_binary(Enum.to_list(reader)) == file(slot.url)
    assert reader.__struct__.info(reader)["size"] == @size
  end

  defp run(:read, "stream fails on its last read when bytes are missing", slot, _net, base) do
    {_, _, h} = handle(client(base, [], [{"system", jmap([{"fetch", short_fetch()}])}]), slot)
    reader = BinaryHandle.stream(h)
    assert refused(fn -> Enum.to_list(reader) end).code == "binary_truncated"
  end

  defp run(:read, "pipe writes into a function and a Collectable", slot, _net, base) do
    {ent, _, h} = handle(client(base), slot)
    {:ok, got} = Agent.start_link(fn -> [] end)
    assert BinaryHandle.pipe(h, fn chunk -> Agent.update(got, &[&1, chunk]) end) == ent
    assert IO.iodata_to_binary(Agent.get(got, & &1)) == file(slot.url)
    path = Path.join(tmpdir(), "piped.bin")
    BinaryHandle.pipe(h, File.stream!(path))
    assert File.read!(path) == file(slot.url)
  end

  defp run(:read, "pipe() lets go of a Collectable however it ends", slot, net, base) do
    path = Path.join(tmpdir(), "kept.bin")
    File.write!(path, "PRIOR")
    {_, _, denied} = handle(client(base, [{"read", false}]), slot)
    assert refused(fn -> BinaryHandle.pipe(denied, File.stream!(path)) end).code == "binary_denied"
    {_, _, h} = handle(client(base), slot)

    assert refused(fn -> BinaryHandle.pipe(h, File.stream!(path), range: [start: -1, length: 4]) end).code ==
             "binary_range_invalid"

    fault(net, "wrongtype")
    assert refused(fn -> BinaryHandle.pipe(h, File.stream!(path)) end).code == "binary_type_unexpected"
    assert File.read!(path) == "PRIOR"
    refute held?(path)

    if has("digest") do
      fault(net, "corrupt")
      assert refused(fn -> BinaryHandle.pipe(h, File.stream!(path)) end).code == "binary_digest_mismatch"
      refute held?(path)
    end

    fault(net, nil)
    BinaryHandle.pipe(h, File.stream!(path))
    assert File.read!(path) == file(slot.url)
    refute held?(path)
  end

  defp run(:read, "stream and pipe name the stream plugin", slot, _net, base) do
    {_, _, h} = handle(client(base), slot)

    for err <- [refused(fn -> BinaryHandle.stream(h) end), refused(fn -> BinaryHandle.pipe(h, fn _ -> :ok end) end)] do
      assert err.code == "binary_feature_inactive"
      assert String.contains?(err.msg, "stream plugin"), err.msg
    end
  end

  defp run(:read, "save writes the file whole, owner-only, and never over one", slot, net, base) do
    dir = tmpdir()
    path = Path.join(dir, "out.bin")
    {ent, _, h} = handle(client(base), slot)
    assert BinaryHandle.save(h, path) == ent
    assert File.read!(path) == file(slot.url)
    if not match?({:win32, _}, :os.type()), do: assert(Bitwise.band(File.stat!(path).mode, 0o777) == 0o600)
    File.write!(path, "mine")
    Agent.update(net, &%{&1 | arrivals: []})
    assert refused(fn -> BinaryHandle.save(h, path) end).code == "binary_exists"
    assert File.read!(path) == "mine"
    assert arrivals(net) == [], "an existing file is refused before any request"
    BinaryHandle.save(h, path, overwrite: true)
    assert File.read!(path) == file(slot.url)
    assert Enum.filter(File.ls!(dir), &String.ends_with?(&1, ".part")) == []
  end

  defp run(:read, "save never writes through a link", slot, net, base) do
    dir = tmpdir()
    aim = Path.join(dir, "aim.txt")
    File.write!(aim, "kept")
    link = Path.join(dir, "link.bin")

    if File.ln_s(aim, link) == :ok do
      {_, _, h} = handle(client(base), slot)
      assert refused(fn -> BinaryHandle.save(h, link, overwrite: true) end).code == "binary_path_refused"
      assert File.read!(aim) == "kept"
      assert arrivals(net) == [], "a link is refused before any request"
    end
  end

  defp run(:read, "a failed save leaves no partial file", slot, _net, base) do
    dir = tmpdir()
    {_, _, h} = handle(client(base, [], [{"system", jmap([{"fetch", short_fetch()}])}]), slot)
    assert refused(fn -> BinaryHandle.save(h, Path.join(dir, "x.bin")) end).code == "binary_truncated"
    assert File.ls!(dir) == []
  end

  defp run(:read, "an undeclared length past size.max fails, and leaves no partial file", slot, net, base) do
    fault(net, "chunked")
    dir = tmpdir()
    {_, _, h} = handle(client(base, [{"size", jmap([{"max", 100}])}]), slot)
    assert refused(fn -> BinaryHandle.save(h, Path.join(dir, "x.bin")) end).code == "binary_too_large"
    assert File.ls!(dir) == []
  end

  defp run(:read, "a destination name of 255 bytes is saved, and leaves no partial", slot, _net, base) do
    {_, _, h} = handle(client(base), slot)

    for name <- [String.duplicate("a", 251) <> ".bin", String.duplicate("\u20ac", 85)] do
      dir = tmpdir()
      assert byte_size(name) == 255
      BinaryHandle.save(h, Path.join(dir, name))
      assert File.read!(Path.join(dir, name)) == file(slot.url)
      # Listed by count: a runtime whose file names are latin1 lists the name
      # re-encoded, and could not remove it by that name.
      assert length(File.ls!(dir)) == 1
      File.rm!(Path.join(dir, name))
    end
  end

  defp run(:read, "a cancelled save leaves no partial file", slot, net, base) do
    fault(net, "stall")
    dir = tmpdir()
    flag = :atomics.new(1, [])
    {_, _, h} = handle(client(base), slot)

    err =
      refused(fn ->
        BinaryHandle.save(h, Path.join(dir, "x.bin"), nil,
          signal: fn -> :atomics.get(flag, 1) == 1 end,
          progress: fn _ -> :atomics.put(flag, 1, 1) end)
      end)

    assert err.code == "request_aborted", err.msg
    assert File.ls!(dir) == []
  end

  defp run(:read, "save_into makes the name " <> given, slot, net, base) do
    {given, _} = Code.eval_string(String.replace_suffix(given, " safe", ""))

    expected =
      %{"../../etc/passwd" => "passwd", "/abs/x.wav" => "x.wav", "C:\\dir\\y.wav" => "y.wav",
        "CON.wav" => "_CON.wav", "a\x01b\r\n.wav" => "ab.wav"}[given]

    fault(net, nil, given)
    dir = tmpdir()
    {_, _, h} = handle(client(base), slot)

    if expected == nil do
      assert refused(fn -> BinaryHandle.save_into(h, dir) end).code == "binary_path_refused"
      BinaryHandle.save_into(h, dir, name: "mine.bin")
      assert File.ls!(dir) == ["mine.bin"]
    else
      BinaryHandle.save_into(h, dir)
      assert File.ls!(dir) == [expected]
      assert File.read!(Path.join(dir, expected)) == file(slot.url)
    end
  end

  defp run(:read, "save and save_into name the fs plugin", slot, _net, base) do
    {_, _, h} = handle(client(base), slot)

    for err <- [refused(fn -> BinaryHandle.save(h, "x") end), refused(fn -> BinaryHandle.save_into(h, ".") end)] do
      assert err.code == "binary_feature_inactive"
      assert String.contains?(err.msg, "fs plugin"), err.msg
    end
  end

  # ---- write cases ------------------------------------------------------------

  defp run(:write, name, slot, net, base), do: write(name, slot, net, base, "RIFF" <> <<0, 0xFF>> <> label(slot) <> "\r\n--")

  # ---- multipart case ---------------------------------------------------------

  defp run(:multipart, _name, slot, net, base) do
    content = "part" <> <<0, 0xFF>> <> label(slot)
    sdk = client(base)

    src =
      cond do
        has("fs") ->
          path = Path.join(tmpdir(), "part.bin")
          File.write!(path, content)
          Binary.path(sdk, path, type: "application/octet-stream")

        has("stream") ->
          Binary.stream(sdk, [content], name: "part.bin")

        true ->
          Binary.bytes(content, name: "part.bin")
      end

    ent = ProjectName.Omni.entity(sdk, slot.entity)
    mod = S.getprop(ent, "_module")
    apply(mod, String.to_atom(slot.op), [ent, jmap(params(slot) ++ select(slot) ++ [{slot.field, src}])])
    body = hd(arrivals(net)).body
    assert String.contains?(body, "filename=\"part.bin\""), inspect(body)
    assert String.contains?(body, content)
  end

  defp write("put sends bytes and resolves to the entity", slot, net, base, content) do
    {ent, _, h} = handle(client(base), slot)
    assert BinaryHandle.put(h, Binary.bytes(content)) == ent
    assert hd(arrivals(net)).body == content
    assert BinaryHandle.info(h)["etag"] == "\"v2\""
  end

  defp write("a string is content, never a path", slot, net, base, _content) do
    {_, _, h} = handle(client(base), slot)
    BinaryHandle.put(h, "/etc/passwd")
    assert hd(arrivals(net)).body == "/etc/passwd"
  end

  defp write("put is conditional", slot, net, base, content) do
    {_, _, h} = handle(client(base), slot)
    assert ProjectName.Error.status(refused(fn -> BinaryHandle.put(h, Binary.bytes(content), ifMatch: "\"other\"") end)) == 412
    BinaryHandle.put(h, Binary.bytes(content), ifMatch: @etag)
    assert Enum.at(arrivals(net), 1).headers["if-match"] == @etag
    assert ProjectName.Error.status(refused(fn -> BinaryHandle.put(h, Binary.bytes(content), ifNoneMatch: "*") end)) == 412
  end

  defp write("write false refuses before any request, by handle and by operation", slot, net, base, content) do
    {ent, mod, h} = handle(client(base, [{"write", false}]), slot)
    assert refused(fn -> BinaryHandle.put(h, Binary.bytes(content)) end).code == "binary_denied"

    assert refused(fn ->
             apply(mod, String.to_atom(slot.op), [ent, jmap(params(slot) ++ select(slot) ++ [{"$body", Binary.bytes(content)}])])
           end).code == "binary_denied"

    assert arrivals(net) == []
  end

  defp write("put sends a digest of the content", slot, net, base, content) do
    {_, _, h} = handle(client(base), slot)
    BinaryHandle.put(h, Binary.bytes(content), digest: "sha-256")
    assert hd(arrivals(net)).headers["repr-digest"] == sha("sha-256", content)
  end

  defp write("put streams a file named in code", slot, net, base, content) do
    path = Path.join(tmpdir(), "up.bin")
    File.write!(path, content)
    sdk = client(base)
    {_, _, h} = handle(sdk, slot)
    {:ok, seen} = Agent.start_link(fn -> [] end)
    BinaryHandle.put(h, Binary.path(sdk, path), nil, progress: fn p -> Agent.update(seen, &(&1 ++ [p])) end)
    assert hd(arrivals(net)).body == content
    assert hd(arrivals(net)).headers["content-length"] == Integer.to_string(byte_size(content))
    assert List.last(Agent.get(seen, & &1))["count"] == byte_size(content)
  end

  defp write("a failed upload of a file carries neither its bytes nor its path", slot, _net, base, content) do
    path = Path.join(tmpdir(), "secret-name.bin")
    File.write!(path, content)
    sdk = client(base)
    {_, _, h} = handle(sdk, slot)
    err = refused(fn -> BinaryHandle.put(h, Binary.path(sdk, path), ifMatch: "\"other\"") end)
    text = inspect(err) <> Exception.message(err)
    refute String.contains?(text, label(slot)), text
    refute String.contains?(text, "secret-name"), text
  end

  defp write("a file that holds no bytes arrives with a length of zero", slot, net, base, _content) do
    path = Path.join(tmpdir(), "empty.bin")
    File.write!(path, "")
    sdk = client(base)
    {_, _, h} = handle(sdk, slot)
    BinaryHandle.put(h, Binary.path(sdk, path))
    sent = hd(arrivals(net))
    assert {sent.body, sent.headers["content-length"]} == {"", "0"}
  end

  defp write("Binary.path names the fs plugin", _slot, _net, base, _content) do
    err = refused(fn -> Binary.path(client(base), "x") end)
    assert err.code == "binary_feature_inactive"
    assert String.contains?(err.msg, "fs plugin"), err.msg
  end

  defp write("put streams a source once, and refuses it spent", slot, net, base, content) do
    sdk = client(base)
    {_, _, h} = handle(sdk, slot)
    src = Binary.stream(sdk, Stream.map([binary_part(content, 0, 3), binary_part(content, 3, byte_size(content) - 3)], & &1))
    BinaryHandle.put(h, src)
    assert hd(arrivals(net)).body == content
    assert refused(fn -> BinaryHandle.put(h, src) end).code == "binary_source_spent"
  end

  defp write("a stream reaches the transport as a write, with no reopen", slot, _net, base, content) do
    {:ok, seen} = Agent.start_link(fn -> nil end)

    fetch = fn _url, fetchdef ->
      Agent.update(seen, fn _ -> {S.getprop(fetchdef, "transfer"), S.getprop(fetchdef, "reopen")} end)
      Enum.to_list(S.getprop(fetchdef, "body"))
      {S.jm(["status", 200, "statusText", "OK", "headers", S.jm(["content-type", "application/json"]),
         "json", fn -> S.jm(["id", "p1"]) end]), nil}
    end

    sdk = client(base, [], [{"system", jmap([{"fetch", fetch}])}])
    {_, _, h} = handle(sdk, slot)
    BinaryHandle.put(h, Binary.stream(sdk, [content]))
    {transfer, reopen} = Agent.get(seen, & &1)
    assert S.getprop(transfer, "direction") == "write"
    assert S.getprop(transfer, "slot") == slot.slot
    assert reopen == nil
  end

  defp write("a file is sent again from its reopen", slot, _net, base, content) do
    path = Path.join(tmpdir(), "again.bin")
    File.write!(path, content)
    {:ok, seen} = Agent.start_link(fn -> nil end)

    fetch = fn _url, fetchdef ->
      Enum.to_list(S.getprop(fetchdef, "body"))
      reopen = S.getprop(fetchdef, "reopen")
      Agent.update(seen, fn _ -> if is_function(reopen, 0), do: IO.iodata_to_binary(Enum.to_list(reopen.())) end)
      {S.jm(["status", 200, "statusText", "OK", "headers", S.jm(["content-type", "application/json"]),
         "json", fn -> S.jm(["id", "p1"]) end]), nil}
    end

    sdk = client(base, [], [{"system", jmap([{"fetch", fetch}])}])
    {_, _, h} = handle(sdk, slot)
    BinaryHandle.put(h, Binary.path(sdk, path))
    assert Agent.get(seen, & &1) == content
  end

  defp write("a stream that holds no bytes arrives with a length of zero", slot, net, base, _content) do
    sdk = client(base)
    {_, _, h} = handle(sdk, slot)
    BinaryHandle.put(h, Binary.stream(sdk, [], size: 0))
    sent = hd(arrivals(net))
    assert {sent.body, sent.headers["content-length"]} == {"", "0"}
  end

  defp write("a source that breaks mid-send fails the put, naming its class", slot, net, base, _content) do
    sdk = client(base, [{"idle", 5000}, {"connect", 5000}])
    {_, _, h} = handle(sdk, slot)

    broken =
      Stream.map([1, 2], fn
        1 -> :binary.copy("x", 65536)
        2 -> raise "the source broke mid-send"
      end)

    err = refused(fn -> BinaryHandle.put(h, Binary.stream(sdk, broken)) end)
    assert err.code == "binary_source_refused", err.msg
    assert err.msg =~ "(RuntimeError)", err.msg
    refute err.msg =~ "the source broke mid-send", err.msg
    assert arrived(net).cut, "the broken request came whole"
  end

  defp write("a signal in the middle of an upload gives its request no end", slot, net, base, _content) do
    flag = :atomics.new(1, [])
    sdk = client(base, [{"idle", 5000}, {"connect", 5000}])
    {_, _, h} = handle(sdk, slot)

    pieces =
      Stream.map(1..3, fn n ->
        if n == 2 do
          :atomics.put(flag, 1, 1)
          Process.sleep(200)
        end

        :binary.copy("x", 65536)
      end)

    stop = fn -> :atomics.get(flag, 1) == 1 end
    err = refused(fn -> BinaryHandle.put(h, Binary.stream(sdk, pieces), nil, signal: stop) end)
    assert err.code == "request_aborted", err.msg
    got = arrived(net)
    assert got.cut or byte_size(got.body) == 3 * 65536, "#{byte_size(got.body)} bytes came as the whole"
  end

  defp write("a stream moves past limit.buffer", slot, net, base, _content) do
    sdk = client(base, [], [{"limit", jmap([{"buffer", 1024}])}])
    {_, _, h} = handle(sdk, slot)
    BinaryHandle.put(h, Binary.stream(sdk, Stream.map(1..64, fn _ -> :binary.copy(<<7>>, 512) end)))
    assert byte_size(hd(arrivals(net)).body) == 32768
  end

  defp write("Binary.stream names the stream plugin", _slot, _net, base, _content) do
    err = refused(fn -> Binary.stream(client(base), ["x"]) end)
    assert err.code == "binary_feature_inactive"
    assert String.contains?(err.msg, "stream plugin"), err.msg
  end

  # ---- the listener -----------------------------------------------------------

  defp accept(listen, net) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        pid = spawn(fn -> receive(do: (:go -> serve(sock, net))) end)
        :gen_tcp.controlling_process(sock, pid)
        send(pid, :go)
        accept(listen, net)

      _ ->
        :ok
    end
  end

  defp serve(sock, net) do
    [head, rest] = :binary.split(read_head(sock, ""), "\r\n\r\n")
    [request | lines] = String.split(head, "\r\n")
    [method, path | _] = String.split(request, " ") ++ ["", ""]

    headers =
      for line <- lines, [k, v] <- [String.split(line, ":", parts: 2)], into: %{},
        do: {String.downcase(k), String.trim(v)}

    {body, cut} =
      try do
        if headers["transfer-encoding"] == "chunked",
          do: {read_chunked(rest, sock, ""), false},
          else: {read_body(rest, sock, String.to_integer(Map.get(headers, "content-length", "0"))), false}
      catch
        :cut -> {"", true}
      end

    url = hd(String.split(path, "?"))

    state =
      Agent.get_and_update(net, fn st ->
        {st, %{st | arrivals: st.arrivals ++ [%{method: method, url: url, headers: headers, body: body, cut: cut}]}}
      end)

    answer(sock, method, url, headers, state)
  end

  defp answer(sock, "GET", url, headers, state) do
    fault = state.fault
    name = state.name
    body = file(url)
    media = Enum.find_value(@found.read, "application/octet-stream", &if(&1.url == url, do: &1.media))

    disposition =
      if Regex.match?(~r/^[\x20-\x7e]*$/, name),
        do: "attachment; filename=\"" <> Regex.replace(~r/["\\]/, name, "\\\\\\0") <> "\"",
        else: "attachment; filename*=UTF-8''" <> URI.encode(name, &URI.char_unreserved?/1)

    base = [
      {"content-type", if(fault == "wrongtype", do: "text/html", else: media)},
      {"etag", @etag},
      {"accept-ranges", "bytes"},
      {"content-disposition", disposition}
    ]

    base =
      cond do
        fault == "sha512" -> base ++ [{"content-digest", sha("sha-512", body)}]
        fault == "nodigest" -> base
        fault == "corrupt" -> base ++ [{"repr-digest", sha("sha-256", "x")}]
        true -> base ++ [{"repr-digest", sha("sha-256", body)}]
      end

    range = Regex.run(~r/^bytes=(\d*)-(\d*)$/, Map.get(headers, "range", ""))

    cond do
      range != nil and fault != "norange" ->
        [_, a, b] = range
        {start, stop} = if a == "", do: {@size - String.to_integer(b), @size - 1}, else: {String.to_integer(a), min(String.to_integer(b), @size - 1)}
        {start, stop} = if fault == "badrange", do: {start + 1, stop + 1}, else: {start, stop}
        part = binary_part(body, start, min(stop - start + 1, @size - start))
        send_answer(sock, 206, base ++ [{"content-range", "bytes #{start}-#{stop}/#{@size}"}], part)

      fault == "gzip" ->
        send_answer(sock, 200, base ++ [{"content-encoding", "gzip"}], :zlib.gzip(body))

      fault == "chunked" ->
        :gen_tcp.send(sock, status_line(200) <> headers_text(base ++ [{"transfer-encoding", "chunked"}]) <> "\r\n")
        for piece <- [binary_part(body, 0, 1000), binary_part(body, 1000, @size - 1000)] do
          :gen_tcp.send(sock, Integer.to_string(byte_size(piece), 16) <> "\r\n" <> piece <> "\r\n")
        end

        :gen_tcp.send(sock, "0\r\n\r\n")
        :gen_tcp.close(sock)

      fault == "stall" ->
        # :httpc holds body bytes that arrive with the headers until more
        # follow, so the first bytes are sent apart.
        :gen_tcp.send(sock, status_line(200) <> headers_text(base ++ [{"content-length", "#{@size}"}]) <> "\r\n")
        Process.sleep(100)
        :gen_tcp.send(sock, binary_part(body, 0, 1000))
        Process.sleep(30_000)
        :gen_tcp.close(sock)

      true ->
        send_answer(sock, 200, base, body)
    end
  end

  defp answer(sock, _method, _url, headers, _state) do
    if (headers["if-match"] != nil and headers["if-match"] != @etag) or headers["if-none-match"] == "*" do
      send_answer(sock, 412, [{"content-type", "application/json"}], ~s({"error":"precondition"}))
    else
      send_answer(sock, 200, [{"content-type", "application/json"}, {"etag", "\"v2\""}], ~s({"id":"p1"}))
    end
  end

  defp status_line(status), do: "HTTP/1.1 #{status} X\r\nConnection: close\r\n"

  defp headers_text(headers), do: Enum.map_join(headers, "", fn {k, v} -> k <> ": " <> v <> "\r\n" end)

  defp send_answer(sock, status, headers, body) do
    :gen_tcp.send(sock, status_line(status) <> headers_text(headers ++ [{"content-length", "#{byte_size(body)}"}]) <>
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
        _ -> throw(:cut)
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
          _ -> throw(:cut)
        end
    end
  end
end

# The binary feature against the test feature's byte store, offline: each
# slot that answers bytes is seeded, and each write to such a slot is read
# back. No listener.
defmodule ProjectName.BinaryStoreTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S
  alias ProjectName.{Binary, BinaryHandle}

  @found (fn ->
            alias ProjectName.Helpers, as: H
            ents = fn node -> if S.isnode(node), do: H.entries(node), else: [] end
            sorted = fn node -> Enum.sort_by(ents.(node), &elem(&1, 0)) end
            bin? = fn node -> S.getprop(node, "kind") == "raw" and S.getprop(node, "binary") == true end

            slots =
              for {ename, ent} <- sorted.(S.getprop(ProjectName.Config.shared_config(), "entity")),
                  opname <- ["load", "update", "patch", "create"],
                  {_, point} <- ents.(S.getpath(ent, "op." <> opname <> ".points")),
                  action <- [S.getprop(S.getprop(point, "select"), "$action")],
                  way <- [cond do
                    opname == "load" and bin?.(S.getprop(point, "response")) -> :read
                    opname != "load" and bin?.(S.getprop(point, "body")) -> :write
                    true -> nil
                  end],
                  way != nil,
                  ProjectName.BinaryTestSlots.slot?(ename, to_string(way), opname, action),
                  ProjectName.BinaryTestSlots.transfer_header(ename, opname, point) == nil do
                %{entity: ename, way: way, action: action, slot: action || "",
                  held: ProjectName.BinaryTestSlots.held(ename, opname, point),
                  media: S.getprop(S.getprop(point, if(way == :read, do: "response", else: "body")), "media")}
              end

            reads = Enum.filter(slots, &(&1.way == :read))
            readable = fn s -> Enum.find(reads, &(&1.entity == s.entity and &1.slot == s.slot)) end

            writes =
              slots
              |> Enum.filter(&(&1.way == :write and readable.(&1) != nil))
              |> Enum.uniq_by(&{&1.entity, &1.slot})
              |> Enum.map(&Map.put(&1, :read, readable.(&1)))

            plugins =
              if function_exported?(ProjectName.Config, :feature_plugins, 1),
                do: ProjectName.Config.feature_plugins("binary") |> Enum.map(& &1.name),
                else: []

            %{reads: reads, writes: writes, plugins: plugins,
              multipart: Enum.filter(ProjectName.BinaryTestSlots.slots(), & &1.multipart)}
          end).()

  @plugins @found.plugins

  @cases (for s <- @found.reads,
              c <- ["bytes reads the seed", "bytes reads a range", "bytes is conditional",
                    "a seeded digest that does not match", "a seed with no type is answered as the declared type"] ++
                     if("stream" in @plugins, do: ["stream and pipe read the seed"], else: []) ++
                     if("fs" in @plugins, do: ["save writes the seed"], else: []),
              do: {c, s}) ++
           (for s <- @found.writes,
                c <- ["put is conditional, and read back"] ++
                       if("digest" in @plugins, do: ["put with a digest is accepted"], else: []) ++
                       if("stream" in @plugins,
                         do: ["put of a stream is read back whole",
                              "put of a source that reads from the same client is read back whole"], else: []),
                do: {c, s}) ++
           (for s <- @found.multipart, "stream" in @plugins,
                do: {"a file part whose source writes with the same client is stored whole", s})

  if @found.reads == [] do
    @moduletag skip: "this SDK declares no binary slot to read"
    unless ProjectName.BinaryTestSlots.no_slot?(),
      do: ProjectName.BinaryTestSlots.lacking("store", "this SDK declares no binary slot to read")
  end

  setup_all do
    {:ok, tally} = Agent.start(fn -> %{ran: 0, passed: 0} end)

    on_exit(fn ->
      %{ran: ran, passed: passed} = Agent.get(tally, & &1)
      IO.puts("binary: store ran #{ran} case(s), #{ran - passed} failed")
      Agent.stop(tally)
    end)

    %{tally: tally}
  end

  test "this SDK has a slot to seed" do
    assert @found.reads != [], "no slot answers bytes"
  end

  for {title, {name, slot}} <-
        ProjectName.Omni.titled(@cases, fn {name, slot} -> "#{slot.entity}:#{slot.slot}: #{name}" end) do
    test title, %{tally: tally} do
      Agent.update(tally, &%{&1 | ran: &1.ran + 1})
      run(unquote(name), unquote(Macro.escape(slot)))
      Agent.update(tally, &%{&1 | passed: &1.passed + 1})
    end
  end

  test "a slot's info lives on its entity, and the feature keeps nothing per transfer" do
    if (slot = List.first(@found.reads)) != nil do
      {client, ent, _, h} = offline(slot)
      f = S.getprop(client, "_binary")
      before = S.keysof(f)
      BinaryHandle.bytes(h)
      {_, ent2, _, h2} = offline(slot, client)
      BinaryHandle.bytes(h2)
      :erlang.garbage_collect()
      assert BinaryHandle.info(h)["size"] == 1000
      assert BinaryHandle.info(h2)["size"] == 1000
      assert S.keysof(f) == before
      assert S.getprop(ent, "_binary_info") != nil and S.getprop(ent2, "_binary_info") != nil
    end
  end

  # ---- cases ------------------------------------------------------------------

  defp run("bytes reads the seed", slot) do
    {_, _, _, h} = offline(slot)
    assert BinaryHandle.bytes(h) == seed(slot)
    info = BinaryHandle.info(h)
    assert info["size"] == 1000
    assert byte_size(info["etag"]) == 34
    assert info["digest"]["verified"] == ("digest" in @plugins)
  end

  defp run("bytes reads a range", slot) do
    {_, _, _, h} = offline(slot)
    assert BinaryHandle.bytes(h, range: [start: 10, length: 5]) == binary_part(seed(slot), 10, 5)
    assert BinaryHandle.info(h)["range"] == %{"start" => 10, "end" => 14, "total" => 1000}
    assert BinaryHandle.bytes(h, range: [last: 4]) == binary_part(seed(slot), 996, 4)
  end

  defp run("bytes is conditional", slot) do
    {_, _, _, h} = offline(slot)
    BinaryHandle.bytes(h)
    etag = BinaryHandle.info(h)["etag"]
    assert BinaryHandle.bytes(h, ifMatch: etag) == seed(slot)
    assert ProjectName.Error.status(refused(fn -> BinaryHandle.bytes(h, ifMatch: "\"other\"") end)) == 412
  end

  defp run("a seeded digest that does not match", slot) do
    wrong = "sha-256=:" <> Base.encode64(:crypto.hash(:sha256, "not the content")) <> ":"
    {_, _, _, h} = offline(slot, nil, wrong)

    if "digest" in @plugins do
      assert refused(fn -> BinaryHandle.bytes(h) end).code == "binary_digest_mismatch"
    else
      assert BinaryHandle.bytes(h) == seed(slot)
      assert BinaryHandle.info(h)["digest"]["verified"] == false
    end
  end

  defp run("a seed with no type is answered as the declared type", slot) do
    {_, _, _, h} = offline(slot, nil, nil, false)
    assert BinaryHandle.bytes(h) == seed(slot)
    assert BinaryHandle.info(h)["type"] == slot.media
  end

  defp run("stream and pipe read the seed", slot) do
    {_, _, _, h} = offline(slot)
    assert IO.iodata_to_binary(Enum.to_list(BinaryHandle.stream(h))) == seed(slot)
    {:ok, got} = Agent.start_link(fn -> [] end)
    BinaryHandle.pipe(h, fn chunk -> Agent.update(got, &[&1, chunk]) end)
    assert IO.iodata_to_binary(Agent.get(got, & &1)) == seed(slot)
  end

  defp run("save writes the seed", slot) do
    {_, ent, _, h} = offline(slot)
    dir = Path.join(System.tmp_dir!(), "binary-store-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower))
    File.mkdir_p!(dir)
    path = Path.join(dir, "seed.bin")

    try do
      assert BinaryHandle.save(h, path) == ent
      assert File.read!(path) == seed(slot)
    after
      File.rm_rf!(dir)
    end
  end

  defp run("put is conditional, and read back", slot) do
    {_, h} = storing(slot)
    BinaryHandle.bytes(h)
    etag = BinaryHandle.info(h)["etag"]
    content = "put " <> slot.slot <> <<0, 255>>
    assert ProjectName.Error.status(refused(fn -> BinaryHandle.put(h, Binary.bytes(content), ifMatch: "\"other\"") end)) == 412
    assert ProjectName.Error.status(refused(fn -> BinaryHandle.put(h, Binary.bytes(content), ifNoneMatch: "*") end)) == 412
    BinaryHandle.put(h, Binary.bytes(content, type: slot.media), ifMatch: etag)
    assert BinaryHandle.bytes(h) == content
    assert BinaryHandle.info(h)["etag"] != etag
  end

  defp run("put with a digest is accepted", slot) do
    {_, h} = storing(slot)
    content = "digest " <> slot.slot
    BinaryHandle.put(h, Binary.bytes(content, type: slot.media), digest: "sha-256")
    assert BinaryHandle.bytes(h) == content
  end

  defp run("put of a stream is read back whole", slot) do
    {client, h} = storing(slot)
    BinaryHandle.put(h, Binary.stream(client, Stream.map(["two ", "chunks"], & &1), type: slot.media))
    assert BinaryHandle.bytes(h) == "two chunks"
  end

  defp run("put of a source that reads from the same client is read back whole", slot) do
    {client, h} = storing(slot)
    {_, _, _, other} = offline(slot.read, client)
    copied = Stream.map([:held, " more"], &if(&1 == :held, do: apart(fn -> BinaryHandle.bytes(other) end), else: &1))
    apart(fn -> BinaryHandle.put(h, Binary.stream(client, copied, type: slot.media)) end)
    assert BinaryHandle.bytes(h) == seed(slot.read) <> " more"
  end

  defp run("a file part whose source writes with the same client is stored whole", slot) do
    client =
      ProjectName.test(
        ProjectName.Helpers.deep(%{"entity" => %{slot.entity => %{"p1" => Map.new(slot.params, &{&1, "p1"})}}}),
        ProjectName.Omni.at_path(S.jm(["feature", S.jm(["binary", S.jm(["active", true])])])))

    write = fn chunks ->
      ent = ProjectName.Omni.entity(client, slot.entity)
      args = Enum.flat_map(slot.params, &[&1, "p1"]) ++ if(slot.action, do: ["$action", slot.action], else: [])
      part = Binary.stream(client, chunks, name: "part.bin")
      apply(S.getprop(ent, "_module"), String.to_atom(slot.op), [ent, S.jm(args ++ [slot.field, part])])
    end

    copied =
      Stream.map(["whole ", "part"], fn chunk ->
        if chunk == "part", do: apart(fn -> write.(["other"]) end)
        chunk
      end)

    made = apart(fn -> write.(copied) end)
    id = S.getprop(S.getprop(made, "_module").data_get(made), "id")
    test = Enum.find(S.getprop(client, "features"), &(S.getprop(&1, "name") == "test"))
    assert S.getpath(S.getprop(test, "slots").(), S.jt([slot.entity, id, slot.field, "size"])) == 10
  end

  # ---- helpers ----------------------------------------------------------------

  defp seed(slot), do: for(i <- 0..999, into: <<>>, do: <<rem(i * 13 + byte_size(slot.slot), 256)>>)

  # What a call answers in a process of its own, within 20 seconds. A source's
  # request goes there as a pipe's writer makes it: the lock a request holds
  # admits its own process again.
  defp apart(fun), do: Task.await(Task.async(fun), 20_000)

  # A test-mode client with the binary feature on, holding record p1 and the
  # slot's seed; another entity on the same client when one is given.
  defp offline(slot, client \\ nil, digest \\ nil, typed \\ true) do
    ids = Map.new(slot.held, &{&1, "p1"})
    content = if typed, do: %{"data" => seed(slot), "type" => slot.media}, else: %{"data" => seed(slot)}
    content = if digest, do: Map.put(content, "digest", digest), else: content
    key = if slot.slot == "", do: "$body", else: slot.slot

    client =
      client ||
        ProjectName.test(
          ProjectName.Helpers.deep(%{"entity" => %{slot.entity => %{"p1" => ids}},
            "binary" => %{slot.entity => %{"p1" => %{key => content}}}}),
          ProjectName.Omni.at_path(S.jm(["feature", S.jm(["binary", S.jm(["active", true])])])))

    ent = ProjectName.Omni.entity(client, slot.entity)
    mod = S.getprop(ent, "_module")
    mod.data_set(ent, S.jm(Enum.flat_map(ids, fn {k, v} -> [k, v] end)))
    mod.match_set(ent, S.jm(Enum.flat_map(ids, fn {k, v} -> [k, v] end)))
    {client, ent, mod, if(slot.action == nil, do: mod.binary(ent), else: mod.binary(ent, slot.action))}
  end

  # The handle that writes a slot, on an entity whose match serves its read too.
  defp storing(slot) do
    {client, ent, mod, h} = offline(slot.read)
    mod.match_set(ent, S.jm(Enum.flat_map(slot.read.held ++ slot.held, &[&1, "p1"])))
    {client, h}
  end

  defp refused(fun) do
    try do
      fun.()
      flunk("expected a refusal")
    rescue
      e in ProjectName.Error -> e
    end
  end
end

# The arguments of a handle's call: each call through a slot's handle takes
# the query, header and cookie arguments of its endpoint from the entity's
# match. The fetch is scripted, and each request is read for the arguments it
# carries.
defmodule ProjectName.BinaryArgumentsTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S
  alias ProjectName.{Binary, BinaryHandle, BinaryTestSlots}

  @kinds BinaryTestSlots.kinds()
  @found BinaryTestSlots.found()
  @plugins @found.plugins
  @file_ "FILE-" <> String.duplicate("z", 995)

  @slots (for s <- Enum.filter(BinaryTestSlots.slots(), &(&1.read or &1.write)) |> Enum.sort_by(&(not &1.read)),
              points = BinaryTestSlots.points(s.entity, s.op),
              [point] <- [Enum.filter(points, &(BinaryTestSlots.action(&1) == s.slot))],
              args = BinaryTestSlots.slot_args(point),
              args != [] do
            declared = fn point, kind -> S.getprop(S.getprop(point, "args"), kind) end
            every = BinaryTestSlots.every_arg(point)

            own =
              Enum.find(BinaryTestSlots.points(s.entity, "load"), fn p ->
                BinaryTestSlots.action(p) == "" and S.getprop(S.getprop(p, "response"), "binary") != true
              end)

            needed = BinaryTestSlots.named(S.getprop(S.getprop(own, "select"), "exist"))

            %{
              entity: s.entity,
              op: s.op,
              slot: s.slot,
              read: s.read,
              media: s.media,
              args: args,
              # Whether the match chooses the endpoint: an operation's only
              # one is taken whatever the match lacks.
              chosen: s.slot != "" and length(points) > 1,
              held: Enum.map(s.held, &{&1, "p1"}),
              # What every call gives, each a value of its type where that is a
              # plain one.
              typed:
                for(arg <- every, S.getprop(arg, "name") in s.held,
                  do: {S.getprop(arg, "name"), BinaryTestSlots.plain_value(arg, 0)}),
              names: Enum.map(every, &S.getprop(&1, "name")),
              own: Enum.map(BinaryTestSlots.args(own), &{&1, "p1"}),
              shared: Enum.filter(args, &(&1.name not in needed and &1.name in BinaryTestSlots.named(declared.(own, &1.kind))))
            }
          end)

  @cases (for s <- @slots,
              has = fn kind -> Enum.any?(s.args, &(&1.kind == kind)) end,
              {name, true} <- [
                {"each argument the match holds is sent once, by its own name", true},
                {"an argument the match leaves out is not sent", true},
                {"the match may hold an argument by the name it is sent under", Enum.any?(s.args, &(&1.wire not in s.names))},
                {"a call leaves the match as it was, and the next one sends what it then holds", true},
                {"a header the call passes itself is sent instead", has.("header")},
                {"the match comes before the client's params, which give what it lacks",
                 Enum.any?(s.args, &(&1.kind == "query" and &1.value != true))},
                {"a required argument the match lacks stops the call before a request",
                 s.chosen and Enum.any?(s.args, & &1.needed)},
                {"the entity's own load takes them from its call alone", s.shared != []},
                {"validate passes what the match holds, strict or not",
                 @found.validate and Enum.all?(s.typed, fn {_, value} -> value != nil end)},
                {"a save that is resumed sends them on each request, from a kept token too",
                 s.read and "fs" in @plugins and "resume" in @plugins}
              ],
              do: {name, s})

  if @cases == [] do
    @moduletag skip: "this SDK declares no binary slot that takes an argument outside its path"
    unless BinaryTestSlots.no_slot?(),
      do: BinaryTestSlots.lacking("arguments", "this SDK declares no binary slot that takes an argument outside its path")
  end

  setup_all do
    {:ok, tally} = Agent.start(fn -> %{ran: 0, passed: 0} end)
    root = Path.join(System.tmp_dir!(), "binary-arguments-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower))
    File.mkdir_p!(root)

    on_exit(fn ->
      %{ran: ran, passed: passed} = Agent.get(tally, & &1)
      IO.puts("binary: arguments ran #{ran} case(s), #{ran - passed} failed")
      File.rm_rf(root)
      Agent.stop(tally)
    end)

    %{tally: tally, root: root}
  end

  test "this SDK has a slot whose endpoint takes an argument" do
    assert @cases != [], "no slot takes an argument outside its path"
  end

  for {name, slot} <- @cases do
    test "#{slot.entity}.#{slot.op}:#{if slot.slot == "", do: "(unnamed)", else: slot.slot}: #{name}",
         %{tally: tally, root: root} do
      Agent.update(tally, &%{&1 | ran: &1.ran + 1})
      run(unquote(name), unquote(Macro.escape(slot)), root)
      Agent.update(tally, &%{&1 | passed: &1.passed + 1})
    end
  end

  # ---- cases ------------------------------------------------------------------

  defp run("each argument the match holds is sent once, by its own name", slot, _root) do
    at = argued(slot, matching(slot, slot.args))
    call(slot, at)

    if slot.read do
      BinaryHandle.bytes(at.handle, range: [start: 0, length: 5])
      if "stream" in @plugins, do: Enum.to_list(BinaryHandle.stream(at.handle))
    end

    times = if slot.read, do: if("stream" in @plugins, do: 3, else: 2), else: 1
    carried(at, List.duplicate(slot.args, times))
  end

  defp run("an argument the match leaves out is not sent", slot, _root) do
    needed = Enum.filter(slot.args, & &1.needed)
    at = argued(slot, matching(slot, needed))
    call(slot, at)
    carried(at, [needed])
  end

  defp run("the match may hold an argument by the name it is sent under", slot, _root) do
    renamed = Enum.reject(slot.args, &(&1.wire in slot.names))
    at = argued(slot, without(slot, renamed) ++ Enum.map(renamed, &{&1.wire, &1.value}))
    call(slot, at)
    carried(at, [slot.args])
  end

  defp run("a call leaves the match as it was, and the next one sends what it then holds", slot, _root) do
    others = changed(slot.args, @kinds)
    at = argued(slot, matching(slot, slot.args))
    call(slot, at)
    call(slot, at)
    assert ProjectName.Transfer.plain(at.mod.match_get(at.ent)) == Map.new(matching(slot, slot.args))
    at.mod.match_set(at.ent, jmap(matching(slot, others)))
    call(slot, at)
    carried(at, [slot.args, slot.args, others])
  end

  defp run("a header the call passes itself is sent instead", slot, _root) do
    header = Enum.find(slot.args, &(&1.kind == "header"))
    at = argued(slot, matching(slot, slot.args))
    call(slot, at, S.jm(["headers", S.jm([header.wire, "own"])]))
    carried(at, [Enum.map(slot.args, &if(&1 == header, do: %{&1 | value: "own"}, else: &1))])
  end

  defp run("the match comes before the client's params, which give what it lacks", slot, _root) do
    # The client's params are strings and numbers.
    query = Enum.filter(slot.args, &(&1.kind == "query" and &1.value != true))
    at = argued(slot, matching(slot, slot.args), params: pairs(changed(query, @kinds)))
    call(slot, at)
    at.mod.match_set(at.ent, jmap(without(slot, query)))
    call(slot, at)
    carried(at, [slot.args, changed(slot.args, ["query"])])
  end

  defp run("a required argument the match lacks stops the call before a request", slot, _root) do
    last = List.last(Enum.filter(slot.args, & &1.needed))
    at = argued(slot, without(slot, [last]))
    assert refused(fn -> call(slot, at) end).code == "point_no_match"
    carried(at, [])
  end

  defp run("the entity's own load takes them from its call alone", slot, _root) do
    at = argued(%{slot | args: slot.shared}, matching(slot, slot.args), record: true)
    for given <- [[], slot.shared], do: at.mod.load(at.ent, jmap(slot.own ++ pairs(given)))
    carried(at, [[], slot.shared])
  end

  defp run("validate passes what the match holds, strict or not", slot, _root) do
    for strict <- [false, true] do
      validate = {"validate", jmap([{"active", true}, {"strict", strict}])}
      at = argued(slot, slot.held ++ slot.typed ++ pairs(slot.args), features: [validate])
      call(slot, at)
      carried(at, [slot.args])
    end
  end

  defp run("a save that is resumed sends them on each request, from a kept token too", slot, root) do
    path = Path.join(root, "args.bin")

    saved = fn at, opts ->
      BinaryHandle.save(at.handle, path, opts)
      assert File.read!(path) == @file_
      File.rm!(path)
      :ok
    end

    whole = argued(slot, matching(slot, slot.args), cuts: [400])
    saved.(whole, nil)
    carried(whole, [slot.args, slot.args])

    broken = argued(slot, matching(slot, slot.args), cuts: [400], binary: [{"attempts", 1}])
    token = refused(fn -> BinaryHandle.save(broken.handle, path, keepPartial: true) end).resume
    assert token != nil, "no token on the error"
    next = argued(slot, matching(slot, slot.args))
    saved.(next, [resume: token])
    carried(next, [slot.args])
  end

  # ---- helpers ----------------------------------------------------------------

  defp jmap(pairs), do: S.jm(Enum.flat_map(pairs, fn {k, v} -> [k, v] end))

  defp pairs(args), do: Enum.map(args, &{&1.name, &1.value})

  defp matching(slot, args), do: slot.held ++ pairs(args)

  # A match that holds all the slot's arguments but these.
  defp without(slot, gone) do
    names = Enum.map(gone, & &1.name)
    Enum.reject(matching(slot, slot.args), fn {name, _} -> name in names end)
  end

  # The arguments, those of these kinds each with another value.
  defp changed(args, kinds) do
    for arg <- args do
      cond do
        arg.kind not in kinds or is_boolean(arg.value) -> arg
        is_integer(arg.value) -> %{arg | value: arg.value + 100}
        true -> %{arg | value: arg.value <> "x"}
      end
    end
  end

  # A slot's handle on an entity whose match is `held` alone, by a client
  # that reads each request for the slot's arguments. A read is cut short at
  # each of `cuts` in turn, or answered by a `record`.
  defp argued(slot, held, opts \\ []) do
    {:ok, calls} = Agent.start_link(fn -> %{seen: [], cuts: opts[:cuts] || []} end)

    fetch = fn url, fetchdef ->
      sent = BinaryTestSlots.carried(url, fetchdef, slot.args)

      cut =
        Agent.get_and_update(calls, fn st ->
          {List.first(st.cuts), %{seen: st.seen ++ [sent], cuts: Enum.drop(st.cuts, 1)}}
        end)

      {if(slot.read and opts[:record] != true, do: file(slot, fetchdef, cut), else: record()), nil}
    end

    binary = {"binary", jmap([{"active", true} | opts[:binary] || []])}
    params = if opts[:params], do: [{"params", jmap(opts[:params])}], else: []

    sdk =
      ProjectName.new(ProjectName.Omni.at_path(
        jmap([{"base", "http://api.test"}, {"auth", ProjectName.Omni.auth_off()}, {"system", jmap([{"fetch", fetch}])}] ++
          params ++ [{"feature", jmap([binary | opts[:features] || []])}])))

    ent = ProjectName.Omni.entity(sdk, slot.entity)
    mod = S.getprop(ent, "_module")
    mod.match_set(ent, jmap(held))
    handle = if slot.slot == "", do: mod.binary(ent), else: mod.binary(ent, slot.slot)
    %{ent: ent, mod: mod, handle: handle, calls: calls}
  end

  defp call(slot, at, ctrl \\ nil) do
    if slot.read,
      do: BinaryHandle.bytes(at.handle, nil, ctrl),
      else: BinaryHandle.put(at.handle, Binary.bytes(@file_), nil, ctrl)
  end

  # What each request carried, in order.
  defp carried(at, want), do: assert(Agent.get(at.calls, & &1.seen) == Enum.map(want, &BinaryTestSlots.expected/1))

  # A slot's file, whole or the range asked for.
  defp file(slot, fetchdef, cut) do
    size = byte_size(@file_)

    {status, first, last, more} =
      case Regex.run(~r/^bytes=(\d+)-(\d*)$/, ProjectName.Transfer.header(S.getprop(fetchdef, "headers"), "range")) do
        [_, a, b] ->
          last = if b == "", do: size - 1, else: String.to_integer(b)
          {206, String.to_integer(a), last, [{"content-range", "bytes #{a}-#{last}/#{size}"}]}

        nil ->
          {200, 0, size - 1, []}
      end

    body = binary_part(@file_, first, last - first + 1)

    headers =
      [{"content-type", slot.media || "application/octet-stream"}, {"etag", "\"v1\""},
        {"content-length", "#{byte_size(body)}"}] ++ more

    S.jm(["status", status, "statusText", "X", "headers", jmap(headers), "json", fn -> nil end,
      "stream", [if(cut == nil, do: body, else: binary_part(body, 0, cut))]])
  end

  defp record do
    text = ~s({"id":"p1"})

    S.jm(["status", 200, "statusText", "X", "headers", jmap([{"content-type", "application/json"}]),
      "json", fn -> ProjectName.Json.parse(text) end, "body", text])
  end

  defp refused(fun) do
    try do
      fun.()
      flunk("expected a refusal")
    rescue
      e in ProjectName.Error -> e
    end
  end
end

# What the two security reviews found, at the streamed tier: each case a
# rule a server, the caller's own code or the local filesystem must not
# break. Every case scripts system.fetch unless it says otherwise.
defmodule ProjectName.BinaryHardeningTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S
  alias ProjectName.{Binary, BinaryHandle}

  @found ProjectName.BinaryTestSlots.found()
  @plugins @found.plugins
  @r @found.read
  @w @found.write
  @m @found.multipart
  @file_ "FILE-" <> String.duplicate("x", 995)

  @cases (if(@r != nil,
            do: [
              "H1: a 204, a 300 and a redirect past the hop limit are their status errors",
              "H2: a Content-Range other than the range asked, or unparsable, is refused",
              "H3: a Content-Length not all digits is undeclared; one that does not fit is too large",
              "H4: a body that ends before its declared length is binary_truncated, its cause unseen",
              "H5: a numeric option out of range takes its default; a range past 2^53 is invalid",
              "H6: a digest that does not parse fails closed; of two, the last counts",
              "H7: an error answer to a file point is read to 64 KiB, the rest let go",
              "H13: the explain record never holds the transfer record",
              "H16: a refused or abandoned download releases its body",
              "H17: the feature keeps nothing per transfer; a slot's info lives on its entity",
              "H20: a supplied fetch is asked not to follow, and its own redirect is refused",
              "H22: a progress callback that raises, throws or exits never changes a read",
              "H29: a coded answer is never digest-verified; identity listed twice is identity",
              "A11: a slot name is a name, never a key that changes a table; nor is a digest name",
              "A11: an unread body is released"
            ] ++
              if("stream" in @plugins,
                do: ["H19: a slow reader holds the download back", "H42: a stream() that was never read is let go by cancel()"] ++
                  if("digest" in @plugins, do: ["A6: a stream() that fails while it is read is the SDK's error, with its prefix"], else: []) ++
                  if(@found.recorders != [], do: ["A6: a stream() is recorded as handed over, with no byte count"], else: []),
                else: []) ++
              if("fs" in @plugins,
                do: [
                  "H1: a 304 to a conditional save leaves the file and creates nothing",
                  "H8 H9: a missing directory and a long name are refused before any request, naming no path",
                  "H9: a special file is never a destination, nor a source",
                  "H10: a server name of 250 bytes saves whole; of 300, cut at a character",
                  "H11: dotfiles, controls and bidi controls never reach a saved name",
                  "A11: format characters never reach a saved name; the header is read parameter by parameter",
                  "H12: a progress callback that throws is ignored; a body that breaks leaves no partial",
                  "H12: the partial is owner-only from its creation",
                  "H14: a cancel from another process interrupts a stalled save, and leaves nothing",
                  "H22: a progress callback that raises never changes a save, nor makes it ask again",
                  "H27: a name the server gives never replaces a file, whatever overwrite says"
                ] ++
                  if("resume" in @plugins,
                    do: ["H22: a progress callback that throws is not a broken body to the resume loop",
                      "H24: a token resume takes a 206 only as its continuation; the partial is left as it was",
                      "H24: a continuation that sends more than it declared, or starts elsewhere, is final",
                      "H40: a continuation is checked as the first answer is: its media type and its coding"] ++
                      if("digest" in @plugins, do: ["H41: a digest on a resumed download is verified, or it does not count"], else: []) ++
                      ["H25: a kept partial that is a link, has another name, or other content is refused",
                       "H25: a partial swapped for a link while it is written is never moved into place",
                       "H26: a failed save's token is on its error, and a later save of the slot keeps it",
                       "H44: a write that fails partway through a chunk keeps the partial its token resumes",
                       "H44: a partial that cannot be rolled back is not kept",
                       "H44: a restart whose truncation fails lets its answer go",
                       "H45: a save whose final sync or close fails places nothing",
                       "every answer the loop leaves is let go once, a broken one before the rest is asked for",
                       "H46: an answer returned beside an error is let go",
                       "H46: an answer returned beside an error to a save's first request is let go",
                       "a link that a token's match holds is masked on the error, and the token still resumes"],
                    else: []),
                else: []),
            else: []) ++
            if(@w != nil,
              do: ["H22 B10: a progress callback that raises never changes a put; info() has the bytes sent"] ++
                if("fs" in @plugins,
                  do: ["H8: a path source removed after it was made fails naming no path",
                    "H37: a path source replaced by a FIFO or another file is refused, without blocking",
                    "an empty file that has grown when it is sent again is refused"],
                  else: []) ++
                if("stream" in @plugins,
                  do: ["a stream source declaring more bytes than it yields, or fewer, is refused",
                    "a stream that declares no bytes and gives some sends nothing",
                    "a call given up on as its stream stalls ends at once",
                    "a stream longer than it declares gives no request the whole of that length",
                    "H8: a stream source that fails mid-send is named by its class, never quoted",
                    "H15: an upload answered early releases its stream source",
                    "H19: a slow transport holds the upload back"],
                  else: []),
              else: []) ++
            if(@m != nil, do: ["H21: a multipart create answered 302 is refused; a 303 is followed"], else: []))

  if @cases == [] do
    @moduletag skip: "this SDK declares no binary slot"

    if @found.read == nil and @found.write == nil and @found.multipart == nil and not ProjectName.BinaryTestSlots.no_slot?(),
      do: ProjectName.BinaryTestSlots.lacking("hardening", "this SDK declares no binary slot, only upload sessions")
  end

  setup_all do
    {:ok, tally} = Agent.start(fn -> %{ran: 0, passed: 0, dirs: []} end)
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    spawn(fn -> accept(listen) end)

    on_exit(fn ->
      %{ran: ran, passed: passed, dirs: dirs} = Agent.get(tally, & &1)
      IO.puts("binary: hardening ran #{ran} case(s), #{ran - passed} failed")
      Enum.each(dirs, &File.rm_rf/1)
      :gen_tcp.close(listen)
      Agent.stop(tally)
    end)

    %{tally: tally, base: "http://127.0.0.1:#{port}"}
  end

  test "this SDK has a slot to harden" do
    assert @cases != [], "no binary slot was found"
  end

  for name <- @cases do
    @tag timeout: 60_000
    test name, %{tally: tally, base: base} do
      Agent.update(tally, &%{&1 | ran: &1.ran + 1})
      Process.put(:tally, tally)
      run(unquote(name), base)
      Agent.update(tally, &%{&1 | passed: &1.passed + 1})
    end
  end

  # ---- helpers ----------------------------------------------------------------

  defp has(p), do: p in @plugins
  defp jmap(pairs), do: S.jm(Enum.flat_map(pairs, fn {k, v} -> [k, v] end))

  # A system.fetch that answers each request from a script, and counts them.
  defp scripted(reply) do
    {:ok, calls} = Agent.start_link(fn -> [] end)

    fetch = fn url, fetchdef ->
      n = Agent.get_and_update(calls, fn c -> {length(c) + 1, c ++ [%{url: url, def: S.keep(fetchdef)}]} end)
      {reply.(url, fetchdef, n), nil}
    end

    {fetch, calls}
  end

  defp calls(agent), do: Agent.get(agent, & &1)

  # A lazy body as a reducing function: a Stream struct inside a node would
  # be read as a map.
  defp lazy(enum), do: fn acc, fun -> Enumerable.reduce(enum, acc, fun) end

  defp answer(status, headers, body \\ nil, extra \\ []) do
    hs = jmap(Enum.map(headers, fn {k, v} -> {k, v} end))
    base = ["status", status, "statusText", "X", "headers", hs, "json", fn -> nil end]

    body =
      cond do
        body == nil -> []
        is_binary(body) -> ["stream", [body]]
        true -> ["stream", body]
      end

    S.jm(base ++ body ++ Enum.flat_map(extra, fn {k, v} -> [k, v] end))
  end

  defp json(status, text) do
    S.jm(["status", status, "statusText", "X", "headers", jmap([{"content-type", "application/json"}]),
      "json", fn -> ProjectName.Json.parse(text) end, "body", text])
  end

  defp typed(extra \\ []), do: [{"content-type", @r.media} | extra]

  defp client(base, opts \\ [], sdkopts \\ []) do
    ProjectName.new(ProjectName.Omni.at_path(
      jmap([{"base", base}, {"auth", ProjectName.Omni.auth_off()} | sdkopts] ++ [{"feature", jmap([{"binary", jmap([{"active", true} | opts])}])}])))
  end

  defp via(fetch, opts \\ [], sdkopts \\ []), do: client("http://api.test", opts, [{"system", jmap([{"fetch", fetch}])} | sdkopts])

  defp handle(sdk, slot, name \\ nil) do
    ent = ProjectName.Omni.entity(sdk, slot.entity)
    mod = S.getprop(ent, "_module")
    mod.data_set(ent, jmap(Enum.map(slot.held, &{&1, "p1"})))
    mod.match_set(ent, jmap(Enum.map(slot.held, &{&1, "p1"})))
    name = name || slot.slot
    {ent, mod, if(name == "", do: mod.binary(ent), else: mod.binary(ent, name))}
  end

  defp h(sdk, slot \\ @r), do: elem(handle(sdk, slot), 2)

  defp refused(fun) do
    try do
      fun.()
      flunk("expected a refusal")
    rescue
      e in ProjectName.Error -> e
    end
  end

  defp sha(alg, body) do
    alg <> "=:" <> Base.encode64(:crypto.hash(if(alg == "sha-256", do: :sha256, else: :sha512), body)) <> ":"
  end

  # A directory removed when the block ends, whatever happens.
  defp tmpdir do
    dir = Path.join(System.tmp_dir!(), "binary-test-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower))
    File.mkdir_p!(dir)
    Agent.update(Process.get(:tally), &%{&1 | dirs: [dir | &1.dirs]})
    dir
  end

  defp partials(dir), do: Enum.filter(File.ls!(dir), &(String.ends_with?(&1, ".part") or String.ends_with?(&1, ".tmp")))

  # A body that counts its pulls and records its release.
  defp counted(chunks, size) do
    {:ok, seen} = Agent.start_link(fn -> %{pulls: 0, released: false} end)

    stream =
      Stream.resource(
        fn -> 0 end,
        fn n ->
          Agent.update(seen, &%{&1 | pulls: &1.pulls + 1})
          if n >= chunks, do: {:halt, n}, else: {[:binary.copy(<<rem(n, 256)>>, size)], n + 1}
        end,
        fn _ -> Agent.update(seen, &%{&1 | released: true}) end
      )

    {stream, seen}
  end

  defp flag do
    {:ok, f} = Agent.start_link(fn -> false end)
    {f, fn -> Agent.update(f, fn _ -> true end) end}
  end

  defp up?(f), do: Agent.get(f, & &1)

  defp ok_json(_url, def, _n) do
    body = S.getprop(def, "body")
    if body != nil and not is_binary(body), do: Enum.to_list(body)
    json(200, ~s({"id":"p1"}))
  end

  defp unix?, do: match?({:unix, _}, :os.type())

  @rsize 20000
  @full for(i <- 0..(@rsize - 1), into: <<>>, do: <<Bitwise.band(i * 11 + 17, 255)>>)

  # The first `at` bytes of the file, and then a broken connection.
  defp cut(at, headers \\ []) do
    body = lazy(Stream.concat([binary_part(@full, 0, at)], Stream.map([1], fn _ -> raise "connection cut" end)))
    answer(200, typed([{"etag", "\"k1\""}, {"content-length", "#{@rsize}"} | headers]), body)
  end

  # A 206 for the rest of the file from `first`, each header overridable, or
  # left out when given as nil.
  defp rest(first, over \\ %{}, body \\ nil) do
    base = %{"content-type" => @r.media, "etag" => "\"k1\"", "content-range" => "bytes #{first}-#{@rsize - 1}/#{@rsize}",
      "content-length" => "#{@rsize - first}"}
    headers = Enum.reject(Map.merge(base, over), fn {_, v} -> v == nil end)
    answer(206, Enum.sort(headers), body || binary_part(@full, first, @rsize - first))
  end

  # A save broken at `at` bytes that kept its partial.
  defp kept(at \\ 5000) do
    dir = tmpdir()
    file = Path.join(dir, "k.bin")
    {f, _} = scripted(fn _, _, _ -> cut(at) end)
    hh = h(via(f, [{"attempts", 1}]))
    err = refused(fn -> BinaryHandle.save(hh, file, keepPartial: true) end)
    token = BinaryHandle.token(hh)
    part = Path.join(dir, to_string(token["part"]))
    %{dir: dir, file: file, err: err, token: token, part: part}
  end

  defp held(k), do: File.read!(k.part)

  # A disk that fills, through the calls the sink writes with: the first
  # write passes, the second writes half of what it is given before it
  # fails, as the platform's own does, and every one after writes nothing.
  defp filling do
    calls = :counters.new(1, [])

    fn io, at, data ->
      :counters.add(calls, 1, 1)

      case :counters.get(calls, 1) do
        1 ->
          :file.pwrite(io, at, data)

        2 ->
          :file.pwrite(io, at, binary_part(data, 0, div(byte_size(data), 2)))
          {:error, :enospc}

        _ ->
          {:error, :enospc}
      end
    end
  end

  defp stuck do
    calls = :counters.new(1, [])

    cut = fn _io, _at ->
      :counters.add(calls, 1, 1)
      {:error, :eio}
    end

    {cut, fn -> :counters.get(calls, 1) end}
  end

  defp faulted(faults, fun) do
    Enum.each(faults, fn {call, f} -> Process.put({ProjectName.Feature.Binary.Plugin.Fs, call}, f) end)

    try do
      fun.()
    after
      Enum.each(faults, fn {call, _} -> Process.delete({ProjectName.Feature.Binary.Plugin.Fs, call}) end)
    end
  end

  # The whole file, with a strong validator, a quarter at a time.
  defp quarters, do: for(i <- 0..3, do: binary_part(@full, i * div(@rsize, 4), div(@rsize, 4)))

  defp whole(etag, body), do: answer(200, typed([{"etag", etag}, {"content-length", "#{@rsize}"}]), body)

  # A transport of the caller's may return an answer and an error at once.
  defp reset, do: %RuntimeError{message: "read: connection reset by peer"}

  defp beside(res) do
    {:ok, n} = Agent.start_link(fn -> 0 end)
    {S.setprop(res, "cancel", fn -> Agent.update(n, &(&1 + 1)) end), fn -> Agent.get(n, & &1) end}
  end

  # ---- read cases -----------------------------------------------------------

  defp run("H1: a 204, a 300 and a redirect past the hop limit are their status errors", _base) do
    for {status, body} <- [{204, nil}, {300, "CHOICES"}] do
      {f, _} = scripted(fn _, _, _ -> answer(status, typed(), body) end)
      err = refused(fn -> BinaryHandle.bytes(h(via(f))) end)
      assert err.code == "request_status", inspect(err)
      assert ProjectName.Error.status(err) == status
    end

    {f, c} = scripted(fn url, _, _ -> answer(302, typed([{"location", url}]), "NOT-THE-FILE") end)
    err = refused(fn -> BinaryHandle.bytes(h(via(f))) end)
    assert err.code == "request_status"
    assert ProjectName.Error.status(err) == 302
    assert length(calls(c)) == 6
  end

  defp run("H2: a Content-Range other than the range asked, or unparsable, is refused", _base) do
    table = [
      {[last: 10], "bytes 0-9/*"},
      {[start: 0, length: 10], "bytes 0-9/5"},
      {[start: 5, length: 3], "bytes 7-5/*"},
      {[start: 0, length: 10], "bytes 0-9/99999999999999999999"},
      {[start: 0, length: 10], "bytes +0-9/10"},
      {[start: 0, length: 10], "bytes 0x0-9/10"},
      {[start: 0, length: 10], "Bytes 0-9/10"},
      {[start: 0, length: 10], "bytes  0-9/10"}
    ]

    for {range, header} <- table do
      {f, _} = scripted(fn _, _, _ -> answer(206, typed([{"content-range", header}, {"content-length", "10"}]), binary_part(@file_, 0, 10)) end)
      assert refused(fn -> BinaryHandle.bytes(h(via(f)), range: range) end).code == "binary_truncated", header
    end

    {f, _} = scripted(fn _, _, _ -> answer(206, typed([{"content-range", "bytes 0-9/1000"}, {"content-length", "10"}]), binary_part(@file_, 0, 10)) end)
    assert BinaryHandle.bytes(h(via(f)), range: [start: 0, length: 10]) == binary_part(@file_, 0, 10)
  end

  defp run("H3: a Content-Length not all digits is undeclared; one that does not fit is too large", _base) do
    {hex, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-length", "0x10"}]), @file_) end)
    assert BinaryHandle.bytes(h(via(hex))) == @file_
    {big, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-length", "99999999999999999999"}]), @file_) end)
    assert refused(fn -> BinaryHandle.bytes(h(via(big))) end).code == "binary_too_large"

    # Outside memory no limit.buffer stands in for the rule.
    if has("stream") do
      {far, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-length", "99999999999999999999"}]), @file_) end)
      assert refused(fn -> Enum.to_list(BinaryHandle.stream(h(via(far)))) end).code == "binary_too_large"
    end
  end

  defp run("H4: a body that ends before its declared length is binary_truncated, its cause unseen", _base) do
    body = lazy(Stream.map([1, 2], fn
      1 -> <<0, 0, 0, 0, 0>>
      2 -> raise "terminated at /local/x"
    end))

    {f, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-length", "10"}]), body) end)
    err = refused(fn -> BinaryHandle.bytes(h(via(f))) end)
    assert err.code == "binary_truncated"
    assert err.msg =~ "The transfer stopped after 5 of 10 bytes."
    refute String.contains?(inspect(err) <> Exception.message(err), "/local/x")
  end

  defp run("H5: a numeric option out of range takes its default; a range past 2^53 is invalid", _base) do
    for bad <- [-1, 1.5, 9_007_199_254_740_992] do
      {f, _} = scripted(fn _, _, _ -> answer(200, typed(), [@file_]) end)
      assert BinaryHandle.bytes(h(via(f, [{"size", jmap([{"max", bad}])}, {"idle", bad}, {"connect", bad}]))) == @file_,
             inspect(bad)
    end

    {f, c} = scripted(fn _, _, _ -> answer(200, typed(), @file_) end)
    assert refused(fn -> BinaryHandle.bytes(h(via(f)), range: [start: 9_007_199_254_740_991, length: 2]) end).code ==
             "binary_range_invalid"
    assert calls(c) == []
  end

  defp run("H6: a digest that does not parse fails closed; of two, the last counts", _base) do
    {bad, _} = scripted(fn _, _, _ -> answer(200, typed([{"repr-digest", "sha-256=:not base64!:"}]), @file_) end)
    assert refused(fn -> BinaryHandle.bytes(h(via(bad))) end).code == "binary_digest_mismatch"
    two = sha("sha-256", "x") <> ", " <> sha("sha-256", @file_)
    {f, _} = scripted(fn _, _, _ -> answer(200, typed([{"repr-digest", two}]), @file_) end)
    hh = h(via(f))
    assert BinaryHandle.bytes(hh) == @file_
    assert BinaryHandle.info(hh)["digest"]["verified"] == has("digest")
  end

  defp run("H7: an error answer to a file point is read to 64 KiB, the rest let go", _base) do
    {body, seen} = counted(1024, 1024)
    {f, _} = scripted(fn _, _, _ -> answer(500, [{"content-type", "application/octet-stream"}], body) end)
    err = refused(fn -> BinaryHandle.bytes(h(via(f))) end)
    assert ProjectName.Error.status(err) == 500
    s = Agent.get(seen, & &1)
    assert s.pulls <= 64 + 3, "pulled #{s.pulls} chunks of the error body"
    assert s.released
  end

  defp run("H13: the explain record never holds the transfer record", _base) do
    canary = "H13-CANARY-" <> String.duplicate("z", 40)
    {f, _} = scripted(fn _, _, _ -> answer(200, typed(), canary) end)
    explain = S.jm([])
    assert BinaryHandle.bytes(h(via(f)), nil, explain: explain) == canary
    shown = S.getprop(explain, "fetchdef")
    assert shown != nil, "no explain record"
    refute S.haskey(shown, "transfer") or S.haskey(shown, "reopen")
    refute String.contains?(S.jsonify(explain), canary)
  end

  defp run("H16: a refused or abandoned download releases its body", _base) do
    {cancelled, cancel} = flag()
    {f, _} = scripted(fn _, _, _ -> answer(200, [{"content-type", "text/html"}], ["x"], [{"cancel", cancel}]) end)
    assert refused(fn -> BinaryHandle.bytes(h(via(f))) end).code == "binary_type_unexpected"
    assert up?(cancelled), "the refused body was not let go"

    if has("stream") do
      {body, seen} = counted(10, 100)
      {gone, cancel} = flag()
      {g, _} = scripted(fn _, _, _ -> answer(200, typed(), body, [{"cancel", cancel}]) end)
      assert length(Enum.take(BinaryHandle.stream(h(via(g))), 1)) == 1
      assert up?(gone), "an abandoned stream() did not let its response go"
      assert Agent.get(seen, & &1).released
    end
  end

  defp run("H17: the feature keeps nothing per transfer; a slot's info lives on its entity", _base) do
    {f, _} = scripted(fn _, _, _ -> answer(200, typed(), @file_) end)
    sdk = via(f)
    feature = S.getprop(sdk, "_binary")
    before = S.keysof(feature)
    {ent, _, hh} = handle(sdk, @r)
    BinaryHandle.bytes(hh)
    {ent2, _, hh2} = handle(sdk, @r)
    BinaryHandle.bytes(hh2)
    assert S.keysof(feature) == before
    assert S.getprop(ent, "_binary_info") != nil and S.getprop(ent2, "_binary_info") != nil
  end

  defp run("H20: a supplied fetch is asked not to follow, and its own redirect is refused", _base) do
    {hop, c} = scripted(fn _, _, _ -> answer(302, typed([{"location", "http://elsewhere.test/f"}]), "") end)
    assert refused(fn -> BinaryHandle.bytes(h(via(hop))) end).code == "binary_redirect_refused"
    assert S.getprop(hd(calls(c)).def, "redirect") == "manual"

    for extra <- [[{"redirected", true}], [{"url", "http://elsewhere.test/f"}]] do
      {f, _} = scripted(fn _, _, _ -> answer(200, typed(), @file_, extra) end)
      assert refused(fn -> BinaryHandle.bytes(h(via(f))) end).code == "binary_redirect_refused"
    end
  end

  defp run("H22: a progress callback that raises, throws or exits never changes a read", _base) do
    for p <- [fn _ -> raise "CALLER-CALLBACK" end, fn _ -> throw(:caller) end, fn _ -> exit(:caller) end] do
      {f, c} = scripted(fn _, _, _ -> answer(200, typed(), [@file_]) end)
      assert BinaryHandle.bytes(h(via(f)), nil, progress: p) == @file_
      assert length(calls(c)) == 1

      if has("stream") do
        {g, _} = scripted(fn _, _, _ -> answer(200, typed(), [@file_]) end)
        assert IO.iodata_to_binary(Enum.to_list(BinaryHandle.stream(h(via(g)), nil, progress: p))) == @file_
      end
    end
  end

  defp run("H29: a coded answer is never digest-verified; identity listed twice is identity", _base) do
    coded = :zlib.gzip(@file_)
    digests = [{"content-digest", sha("sha-256", coded)}, {"repr-digest", sha("sha-256", coded)}]
    {f, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-encoding", "gzip"} | digests]), @file_) end)
    hh = h(via(f, [{"identity", false}]))
    assert BinaryHandle.bytes(hh) == @file_
    assert BinaryHandle.info(hh)["digest"] == %{"algorithm" => "sha-256", "verified" => false, "reason" => "coded"}
    {g, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-encoding", "gzip"} | digests]), @file_) end)
    assert refused(fn -> BinaryHandle.bytes(h(via(g, [{"identity", false}, {"digest", jmap([{"required", true}])}]))) end).code ==
             "binary_digest_required"

    for listed <- ["identity, identity", " IDENTITY ,identity"] do
      {t, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-encoding", listed}, {"repr-digest", sha("sha-256", @file_)}]), @file_) end)
      one = h(via(t))
      assert BinaryHandle.bytes(one) == @file_, listed
      assert BinaryHandle.info(one)["digest"]["verified"] == has("digest"), listed
    end
  end

  defp run("A11: a slot name is a name, never a key that changes a table; nor is a digest name", _base) do
    header = "__proto__=:AAAA:, constructor=x, " <> sha("sha-256", @file_)
    {f, _} = scripted(fn _, _, _ -> answer(200, typed([{"repr-digest", header}]), @file_) end)
    sdk = via(f)
    hh = h(sdk)
    BinaryHandle.bytes(hh)
    assert BinaryHandle.info(hh)["digest"]["verified"] == has("digest")

    {ent, _, _} = handle(sdk, @r)

    for name <- ["toString", "__proto__", "constructor", "nope"] do
      other = BinaryHandle.new(ent, %{}, name)
      assert refused(fn -> BinaryHandle.info(other) end).code == "binary_slot_unknown", name
    end
  end

  defp run("A11: an unread body is released", _base) do
    for {status, type} <- [{304, @r.media}, {200, "text/html"}, {500, "text/html"}] do
      {released, cancel} = flag()
      {body, seen} = counted(3, 10)
      {f, _} = scripted(fn _, _, _ -> answer(status, [{"content-type", type}], body, [{"cancel", cancel}]) end)
      refused(fn -> BinaryHandle.bytes(h(via(f))) end)
      assert up?(released) or Agent.get(seen, & &1).released, "the body of a #{status} was kept"
    end
  end

  defp run("H19: a slow reader holds the download back", _base) do
    {body, seen} = counted(64, 1024)
    {f, _} = scripted(fn _, _, _ -> answer(200, typed(), body) end)
    taken = BinaryHandle.stream(h(via(f))) |> Stream.each(fn _ -> Process.sleep(1) end) |> Enum.take(3)
    assert length(taken) == 3
    assert Agent.get(seen, & &1).pulls <= 3 + 3
  end

  defp run("H42: a stream() that was never read is let go by cancel()", _base) do
    for times <- [1, 2] do
      {cancelled, cancel} = flag()
      {f, _} = scripted(fn _, _, _ -> answer(200, typed(), [@file_], [{"cancel", cancel}]) end)
      reader = BinaryHandle.stream(h(via(f)))
      for _ <- 1..times, do: reader.__struct__.cancel(reader)
      assert up?(cancelled), "#{times}: the response of an unread stream was kept"
    end
  end

  defp run("A6: a stream() that fails while it is read is the SDK's error, with its prefix", _base) do
    {f, _} = scripted(fn _, _, _ -> answer(200, typed([{"repr-digest", sha("sha-256", "other")}]), @file_) end)
    reader = BinaryHandle.stream(h(via(f)))
    err = refused(fn -> Enum.to_list(reader) end)
    assert err.code == "binary_digest_mismatch"
    assert Regex.match?(~r/^\w+SDK: \w+: The file does not match/, err.msg), err.msg
  end

  defp run("A6: a stream() is recorded as handed over, with no byte count", _base) do
    {f, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-length", "#{byte_size(@file_)}"}]), @file_) end)

    # Each recording feature this SDK has, checked on its own.
    on = @found.recorders

    sdk =
      ProjectName.new(ProjectName.Omni.at_path(jmap([{"base", "http://api.test"}, {"auth", ProjectName.Omni.auth_off()}, {"system", jmap([{"fetch", f}])},
        {"feature", jmap([{"binary", jmap([{"active", true}])} | Enum.map(on, &{&1, jmap([{"active", true}])})])}])))

    hh = h(sdk)
    assert IO.iodata_to_binary(Enum.to_list(BinaryHandle.stream(hh))) == @file_
    total = S.getprop(S.getprop(sdk, "_metrics"), "total")
    records = S.getprop(S.getprop(sdk, "_audit"), "records")
    last = fn -> S.getelem(records, S.size(records) - 1) end

    if "metrics" in on, do: assert(S.getprop(total, "bytes") == nil)

    if "audit" in on do
      assert S.getprop(last.(), "streamed") == true
      refute S.haskey(last.(), "bytes")
    end

    assert BinaryHandle.bytes(hh) == @file_
    if "metrics" in on, do: assert(S.getprop(S.getprop(total, "bytes"), "read") == byte_size(@file_))

    if "audit" in on do
      assert S.getprop(last.(), "bytes") == byte_size(@file_)
      refute S.haskey(last.(), "streamed")
    end
  end

  defp run("H1: a 304 to a conditional save leaves the file and creates nothing", _base) do
    dir = tmpdir()
    file = Path.join(dir, "keep.wav")
    File.write!(file, "PRECIOUS-LOCAL-COPY")
    {f, _} = scripted(fn _, _, _ -> answer(304, typed([{"etag", "\"v1\""}])) end)
    err = refused(fn -> BinaryHandle.save(h(via(f)), file, overwrite: true, ifNoneMatch: "\"v1\"") end)
    assert err.code == "request_status"
    assert ProjectName.Error.status(err) == 304
    assert File.read!(file) == "PRECIOUS-LOCAL-COPY"
    assert partials(dir) == []
  end

  defp run("H8 H9: a missing directory and a long name are refused before any request, naming no path", _base) do
    dir = tmpdir()

    for {file, secret} <- [{Path.join([dir, "no-such-sub", "x.wav"]), "no-such-sub"},
                           {Path.join(dir, String.duplicate("n", 300) <> ".wav"), "nnnnnnnnnn"},
                           {Path.join([dir, "keep.txt", "x.wav"]), "keep.txt"}] do
      File.write!(Path.join(dir, "keep.txt"), "x")
      {f, c} = scripted(fn _, _, _ -> answer(200, typed(), @file_) end)
      explain = S.jm([])
      err = refused(fn -> BinaryHandle.save(h(via(f)), file, nil, explain: explain) end)
      assert err.code == "binary_path_refused", err.msg
      assert calls(c) == []
      text = err.msg <> inspect(err) <> S.jsonify(explain)
      refute String.contains?(text, dir) or String.contains?(text, secret), text
    end
  end

  defp run("H9: a special file is never a destination, nor a source", _base) do
    dir = tmpdir()
    fifo = Path.join(dir, "pipe")

    if System.find_executable("mkfifo") != nil and match?({_, 0}, System.cmd("mkfifo", [fifo])) do
      {f, c} = scripted(fn _, _, _ -> answer(200, typed(), @file_) end)
      assert refused(fn -> BinaryHandle.save(h(via(f)), fifo, overwrite: true) end).code == "binary_path_refused"
      assert calls(c) == []
      assert refused(fn -> Binary.path(via(f), fifo) end).code == "binary_source_refused"
    else
      IO.puts("binary: H9 has no FIFO on this platform")
    end

    if File.exists?("/dev/zero") do
      assert refused(fn -> Binary.path(client("http://api.test"), "/dev/zero") end).code == "binary_source_refused"
    end
  end

  defp run("H10: a server name of 250 bytes saves whole; of 300, cut at a character", _base) do
    for name <- [String.duplicate("a", 246) <> ".wav", String.duplicate(<<0xE9::utf8>>, 150) <> ".wav"] do
      dir = tmpdir()
      header = "attachment; filename*=UTF-8''" <> URI.encode(name, &URI.char_unreserved?/1)
      {f, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-disposition", header}]), @file_) end)
      BinaryHandle.save_into(h(via(f)), dir)
      # Listed by count where the runtime reads file names as latin1.
      [saved] = File.ls!(dir)
      if String.valid?(name) and byte_size(name) <= 255, do: assert(saved == name)
      expected = ProjectName.BinaryFeature.safe_name(name)
      assert byte_size(expected) <= 255 and String.valid?(expected)
      assert File.read!(Path.join(dir, expected)) == @file_
      File.rm!(Path.join(dir, expected))
    end
  end

  defp run("H11: dotfiles, controls and bidi controls never reach a saved name", _base) do
    names([
      {"attachment; filename=\".bashrc\"", "bashrc"},
      {"attachment; filename*=UTF-8''" <> URI.encode("invoice" <> <<0x202E::utf8>> <> "txt.exe", &URI.char_unreserved?/1), "invoicetxt.exe"},
      {"attachment; filename*=UTF-8''" <> URI.encode("a" <> <<0x85::utf8>> <> "b" <> <<0x2028::utf8>> <> "c.wav", &URI.char_unreserved?/1), "abc.wav"},
      {"attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav", "plain.wav"},
      {"attachment; filename*=UTF-8''%E3%80%80", nil}
    ])
  end

  defp run("A11: format characters never reach a saved name; the header is read parameter by parameter", _base) do
    names([
      {"attachment; filename*=UTF-8''invoice%D8%9Ctxt.exe", "invoicetxt.exe"},
      {"attachment; filename*=UTF-8''pay%E2%80%8Bpal.exe", "paypal.exe"},
      {"attachment; filename*=UTF-8''%EF%BB%BFreport.pdf", "report.pdf"},
      {"attachment; filename*=UTF-8''%E2%80%8B", nil},
      {"attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"", "safe.txt; filename=UTF-8''evil.exe"},
      {"attachment; xfilename=\"chosen.exe\"", nil},
      {"attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav", "a.wav"}
    ])
  end

  defp run("H12: a progress callback that throws is ignored; a body that breaks leaves no partial", _base) do
    dir = tmpdir()
    {f, _} = scripted(fn _, _, _ -> answer(200, typed(), @file_) end)
    BinaryHandle.save(h(via(f)), Path.join(dir, "p.wav"), nil, progress: fn _ -> throw(:caller) end)
    assert File.ls!(dir) == ["p.wav"]
    broken = tmpdir()
    body = lazy(Stream.map([1, 2], fn 1 -> binary_part(@file_, 0, 100); 2 -> raise "cut" end))
    {g, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-length", "#{byte_size(@file_)}"}]), body) end)
    refused(fn -> BinaryHandle.save(h(via(g)), Path.join(broken, "p.wav")) end)
    assert File.ls!(broken) == []
  end

  defp run("H12: the partial is owner-only from its creation", _base) do
    dir = tmpdir()
    {:ok, seen} = Agent.start_link(fn -> [] end)
    {f, _} = scripted(fn _, _, _ -> answer(200, typed(), [@file_, @file_]) end)

    BinaryHandle.save(h(via(f)), Path.join(dir, "o.wav"), nil, progress: fn _ ->
      modes = for n <- File.ls!(dir), String.ends_with?(n, ".part"), do: Bitwise.band(File.stat!(Path.join(dir, n)).mode, 0o777)
      Agent.update(seen, &(&1 ++ modes))
    end)

    modes = Agent.get(seen, & &1)
    assert modes != [], "no partial was seen"
    if unix?(), do: assert(Enum.all?(modes, &(&1 == 0o600)), inspect(modes, base: :octal))
    assert File.ls!(dir) == ["o.wav"]
  end

  defp run("H14: a cancel from another process interrupts a stalled save, and leaves nothing", base) do
    dir = tmpdir()
    flagged = :atomics.new(1, [])
    began = System.monotonic_time(:millisecond)

    err =
      refused(fn ->
        BinaryHandle.save(h(client(base)), Path.join(dir, "s.wav"), nil,
          signal: fn -> :atomics.get(flagged, 1) == 1 end,
          progress: fn _ -> spawn(fn -> Process.sleep(50); :atomics.put(flagged, 1, 1) end) end)
      end)

    assert err.code == "request_aborted", err.msg
    assert System.monotonic_time(:millisecond) - began < 10_000
    assert File.ls!(dir) == []
  end

  defp run("H22: a progress callback that raises never changes a save, nor makes it ask again", _base) do
    dir = tmpdir()
    file = Path.join(dir, "g.bin")
    {f, c} = scripted(fn _, _, _ -> answer(200, typed([{"etag", "\"k1\""}]), [@file_, @file_]) end)
    hh = h(via(f))
    {:ok, seen} = Agent.start_link(fn -> [] end)

    BinaryHandle.save(hh, file, nil, progress: fn _ ->
      Agent.update(seen, &(&1 ++ [(BinaryHandle.info(hh) || %{})["status"]]))
      raise "CALLER-CALLBACK"
    end)

    assert File.read!(file) == @file_ <> @file_
    assert length(calls(c)) == 1
    assert List.last(Agent.get(seen, & &1)) == 200, "the final report came before the record"
    assert File.ls!(dir) == ["g.bin"]
  end

  defp run("H27: a name the server gives never replaces a file, whatever overwrite says", _base) do
    dir = tmpdir()
    File.write!(Path.join(dir, "keep-me.cfg"), "LOCAL")
    {f, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-disposition", "attachment; filename=\"keep-me.cfg\""}]), @file_) end)
    err = refused(fn -> BinaryHandle.save_into(h(via(f)), dir, overwrite: true, name: "mine.bin") end)
    assert err.code == "binary_exists"
    assert err.msg =~ "keep-me.cfg" and err.msg =~ "server"
    refute String.contains?(err.msg, dir)
    assert File.read!(Path.join(dir, "keep-me.cfg")) == "LOCAL"
    assert File.ls!(dir) == ["keep-me.cfg"]
    File.write!(Path.join(dir, "mine.bin"), "OLD")
    {g, _} = scripted(fn _, _, _ -> answer(200, typed(), @file_) end)
    BinaryHandle.save_into(h(via(g)), dir, overwrite: true, name: "mine.bin")
    assert File.read!(Path.join(dir, "mine.bin")) == @file_
  end

  # ---- write cases ----------------------------------------------------------

  defp run("H22: a progress callback that throws is not a broken body to the resume loop", _base) do
    file = Path.join(tmpdir(), "g.bin")
    {f, c} = scripted(fn _, _, n -> if n == 1, do: cut(5000), else: rest(5000) end)
    BinaryHandle.save(h(via(f)), file, nil, progress: fn _ -> throw(:caller) end)
    assert File.read!(file) == @full
    assert length(calls(c)) == 2
  end

  defp run("H24: a token resume takes a 206 only as its continuation; the partial is left as it was", _base) do
    k = kept()
    assert k.err.code == "binary_truncated"
    before = held(k)

    others = [
      {"no etag", fn -> rest(5000, %{"etag" => nil}) end},
      {"a weak etag", fn -> rest(5000, %{"etag" => "W/\"k1\""}) end},
      {"another etag", fn -> rest(5000, %{"etag" => "\"k2\""}) end},
      {"another first byte", fn -> rest(4000) end},
      {"another total", fn -> rest(5000, %{"content-range" => "bytes 5000-19999/30000"}) end},
      {"no total", fn -> rest(5000, %{"content-range" => "bytes 5000-19999/*"}) end}
    ]

    for {name, reply} <- others do
      {f, _} = scripted(fn _, _, _ -> reply.() end)
      err = refused(fn -> BinaryHandle.save(h(via(f)), k.file, resume: k.token) end)
      assert err.code == "binary_resume_invalid", name <> ": " <> err.msg
      assert held(k) == before, name
      refute File.exists?(k.file), name
    end

    {whole, _} = scripted(fn _, _, _ -> answer(200, typed([{"etag", "\"k2\""}, {"content-length", "#{@rsize}"}]), @full) end)
    assert refused(fn -> BinaryHandle.save(h(via(whole, [{"restart", false}])), k.file, resume: k.token) end).code ==
             "binary_changed"
    assert held(k) == before

    elsewhere = Map.put(k.token, "match", Map.put(k.token["match"], "other", "p2"))
    {f, c} = scripted(fn _, _, _ -> rest(5000) end)
    assert refused(fn -> BinaryHandle.save(h(via(f)), k.file, resume: elsewhere) end).code == "binary_resume_invalid"
    assert calls(c) == []

    {t, _} = scripted(fn _, _, _ -> rest(5000, %{"content-digest" => sha("sha-256", binary_part(@full, 5000, @rsize - 5000))}) end)
    hh = h(via(t))
    BinaryHandle.save(hh, k.file, resume: k.token)
    assert File.read!(k.file) == @full
    assert BinaryHandle.info(hh)["digest"]["verified"] != true, "a digest of the part verified the file"
    assert partials(k.dir) == []
  end

  defp run("H24: a continuation that sends more than it declared, or starts elsewhere, is final", _base) do
    k = kept()
    {more, mc} = scripted(fn _, _, _ -> rest(5000, %{}, binary_part(@full, 5000, @rsize - 5000) <> :binary.copy(<<0>>, 100)) end)
    assert refused(fn -> BinaryHandle.save(h(via(more)), k.file, resume: k.token) end).code == "binary_truncated"
    assert length(calls(mc)) == 1
    refute File.exists?(k.file)
    dir = tmpdir()
    {f, c} = scripted(fn _, _, n -> if n == 1, do: cut(5000), else: rest(6000) end)
    assert refused(fn -> BinaryHandle.save(h(via(f)), Path.join(dir, "g.bin")) end).code == "binary_truncated"
    assert length(calls(c)) == 2
    assert File.ls!(dir) == []
  end

  defp run("H40: a continuation is checked as the first answer is: its media type and its coding", _base) do
    for {name, over} <- [{"another media type", %{"content-type" => "text/html"}}, {"a coded answer", %{"content-encoding" => "gzip"}}] do
      dir = tmpdir()
      file = Path.join(dir, "g.bin")
      {f, c} = scripted(fn _, _, n -> if n == 1, do: cut(5000), else: rest(5000, over) end)
      err = refused(fn -> BinaryHandle.save(h(via(f)), file, keepPartial: true) end)
      assert err.code == "binary_type_unexpected", name
      assert length(calls(c)) == 2, name
      refute File.exists?(file), name
      assert File.read!(Path.join(dir, to_string(err.resume["part"]))) == binary_part(@full, 0, 5000),
             name <> ": the continuation was written"

      bare = tmpdir()
      {g, _} = scripted(fn _, _, n -> if n == 1, do: cut(5000), else: rest(5000, over) end)
      assert refused(fn -> BinaryHandle.save(h(via(g)), Path.join(bare, "g.bin")) end).code == "binary_type_unexpected", name
      assert File.ls!(bare) == [], name

      k = kept()
      before = held(k)
      {u, _} = scripted(fn _, _, _ -> rest(5000, over) end)
      assert refused(fn -> BinaryHandle.save(h(via(u)), k.file, resume: k.token) end).code == "binary_type_unexpected", name
      assert held(k) == before, name
      refute File.exists?(k.file), name
    end
  end

  defp run("H41: a digest on a resumed download is verified, or it does not count", _base) do
    part = fn alg -> sha(alg, binary_part(@full, 5000, @rsize - 5000)) end
    wrong = sha("sha-256", "another file")

    resumed = fn over, opts ->
      k = kept()
      before = held(k)
      {f, _} = scripted(fn _, _, _ -> rest(5000, over) end)
      hh = h(via(f, opts))

      err =
        try do
          BinaryHandle.save(hh, k.file, resume: k.token)
          nil
        rescue
          e in ProjectName.Error -> e
        end

      %{k: k, h: hh, err: err, before: before}
    end

    r = resumed.(%{"content-digest" => wrong}, [])
    assert r.err.code == "binary_digest_mismatch", "a wrong digest of the part passed"
    refute File.exists?(r.k.file)

    r = resumed.(%{"content-digest" => part.("sha-256")}, [{"digest", jmap([{"required", true}])}])
    assert r.err.code == "binary_digest_required", "a digest of the part stood for the file"
    refute File.exists?(r.k.file)
    assert held(r.k) == r.before

    r = resumed.(%{"content-digest" => part.("sha-256")}, [])
    assert r.err == nil
    assert BinaryHandle.info(r.h)["digest"]["verified"] != true, "a digest of the part verified the file"

    for alg <- ["sha-256", "sha-512"] do
      r = resumed.(%{"repr-digest" => sha(alg, @full)}, [{"digest", jmap([{"required", true}])}])
      assert r.err == nil, alg
      assert File.read!(r.k.file) == @full, alg
      assert BinaryHandle.info(r.h)["digest"] == %{"algorithm" => alg, "verified" => true}, alg
    end

    r = resumed.(%{"repr-digest" => wrong}, [])
    assert r.err.code == "binary_digest_mismatch"
    refute File.exists?(r.k.file)

    dir = tmpdir()
    {f, _} = scripted(fn _, _, n -> if n == 1, do: cut(5000), else: rest(5000, %{"content-digest" => wrong}) end)
    assert refused(fn -> BinaryHandle.save(h(via(f)), Path.join(dir, "g.bin")) end).code == "binary_digest_mismatch",
           "a continuation's wrong digest passed"
    assert File.ls!(dir) == []

    {t, _} =
      scripted(fn _, _, n ->
        if n == 1, do: cut(5000, [{"repr-digest", sha("sha-256", @full)}]), else: rest(5000, %{"content-digest" => part.("sha-256")})
      end)

    hh = h(via(t))
    BinaryHandle.save(hh, Path.join(dir, "g.bin"))
    assert File.read!(Path.join(dir, "g.bin")) == @full
    assert BinaryHandle.info(hh)["digest"]["verified"] == true
  end

  defp run("H25: a kept partial that is a link, has another name, or other content is refused", _base) do
    k = kept()
    assert is_binary(k.token["sha256"]), "the token binds no content"
    before = held(k)
    victim = Path.join(tmpdir(), "victim.bin")

    resume = fn file, token ->
      {f, c} = scripted(fn _, _, _ -> rest(5000) end)
      err = refused(fn -> BinaryHandle.save(h(via(f)), file, resume: token) end)
      assert calls(c) == []
      err.code
    end

    File.write!(victim, before)
    File.rename!(k.part, k.part <> ".away")

    if File.ln_s(victim, k.part) == :ok do
      assert resume.(k.file, k.token) == "binary_resume_invalid", "a link"
      assert File.read!(victim) == before
      File.rm!(k.part)
    else
      IO.puts("binary: H25 has no symbolic link on this platform")
    end

    File.rename!(k.part <> ".away", k.part)

    if File.ln(k.part, victim <> ".hard") == :ok do
      assert resume.(k.file, k.token) == "binary_resume_invalid", "a second link"
      File.rm!(victim <> ".hard")
    else
      IO.puts("binary: H25 has no hard link on this platform")
    end

    <<a::binary-size(100), b, c::binary>> = before
    other = <<a::binary, Bitwise.bxor(b, 0xFF), c::binary>>
    File.write!(k.part, other)
    assert resume.(k.file, k.token) == "binary_resume_invalid", "other content"
    assert held(k) == other
    File.write!(k.part, before)

    assert resume.(Path.join(k.dir, "z.bin"), k.token) == "binary_resume_invalid", "another destination"
    assert resume.(Path.join(k.dir, Path.basename(k.file, Path.extname(k.file))), k.token) == "binary_resume_invalid",
           "a destination it prefixes"
    assert resume.(k.file, Map.delete(k.token, "sha256")) == "binary_resume_invalid", "no hash"
    assert held(k) == before
    refute File.exists?(k.file)
  end

  defp run("H25: a partial swapped for a link while it is written is never moved into place", _base) do
    k = kept()
    victim = Path.join(tmpdir(), "victim.bin")
    File.write!(victim, "VICTIM")
    {swapped, swap} = flag()
    {f, _} = scripted(fn _, _, _ -> rest(5000) end)

    err =
      refused(fn ->
        BinaryHandle.save(h(via(f)), k.file, [resume: k.token], progress: fn _ ->
          if not up?(swapped) do
            swap.()
            File.rename!(k.part, k.part <> ".away")
            File.ln_s!(victim, k.part)
          end
        end)
      end)

    assert up?(swapped), "no progress was reported"
    assert err.code == "binary_resume_invalid", err.msg
    assert File.read!(victim) == "VICTIM"
    refute File.exists?(k.file), "the destination was written"
  end

  defp run("H26: a failed save's token is on its error, and a later save of the slot keeps it", _base) do
    dir = tmpdir()

    {f, _} =
      scripted(fn _, d, n ->
        ranged = Enum.any?(ProjectName.Helpers.entries(S.getprop(d, "headers")), fn {k, _} -> String.downcase(to_string(k)) == "range" end)

        cond do
          n == 1 -> cut(7000)
          ranged -> rest(7000)
          true -> answer(200, typed([{"etag", "\"k1\""}]), @full)
        end
      end)

    hh = h(via(f, [{"attempts", 1}]))
    err = refused(fn -> BinaryHandle.save(hh, Path.join(dir, "a.bin"), keepPartial: true) end)
    assert err.resume["offset"] == 7000
    refute String.contains?(inspect(err) <> inspect(err.resume), dir), "the error names a path"
    token = BinaryHandle.token(hh)
    # The error masks a credential that the token's match holds.
    assert Map.put(err.resume, "match", token["match"]) == token
    BinaryHandle.save(hh, Path.join(dir, "b.bin"))
    assert BinaryHandle.token(hh) == token
    BinaryHandle.save(hh, Path.join(dir, "a.bin"), resume: err.resume)
    assert File.read!(Path.join(dir, "a.bin")) == @full
    assert BinaryHandle.token(hh) == nil
    assert Enum.sort(File.ls!(dir)) == ["a.bin", "b.bin"]
  end

  defp run("H44: a write that fails partway through a chunk keeps the partial its token resumes", _base) do
    dir = tmpdir()
    file = Path.join(dir, "w.bin")
    {f, _} = scripted(fn _, _, _ -> whole("\"k1\"", quarters()) end)
    hh = h(via(f))
    err = faulted([write: filling()], fn -> refused(fn -> BinaryHandle.save(hh, file, keepPartial: true) end) end)
    assert err.code == "binary_path_refused", inspect(err)
    offset = (err.resume || %{})["offset"]
    assert is_integer(offset) and offset > 0, "the error carries no token"
    part = Path.join(dir, to_string(err.resume["part"]))
    assert File.exists?(part), "the token's partial is gone"
    held = File.stat!(part).size
    assert held == offset, "the partial holds #{held} bytes, its token #{offset}"
    {t, _} = scripted(fn _, _, _ -> rest(offset) end)
    BinaryHandle.save(h(via(t)), file, resume: err.resume)
    assert File.read!(file) == @full
    assert partials(dir) == [], "left #{inspect(partials(dir))}"
  end

  defp run("H44: a partial that cannot be rolled back is not kept", _base) do
    dir = tmpdir()
    file = Path.join(dir, "w.bin")
    {f, _} = scripted(fn _, _, _ -> whole("\"k1\"", quarters()) end)
    hh = h(via(f))
    {cut_fails, cuts} = stuck()

    err =
      faulted([write: filling(), truncate: cut_fails], fn ->
        refused(fn -> BinaryHandle.save(hh, file, keepPartial: true) end)
      end)

    assert err.code == "binary_path_refused", inspect(err)
    assert err.resume == nil, "the error carries a token from #{inspect(err.resume["offset"])}"
    assert BinaryHandle.token(hh) == nil, "the client holds a token for the slot"
    assert partials(dir) == [], "a partial is left beside the destination: #{inspect(partials(dir))}"
    refute File.exists?(file)
    assert cuts.() > 0, "the partial was never cut back"
  end

  defp run("H44: a restart whose truncation fails lets its answer go", _base) do
    dir = tmpdir()
    {:ok, n} = Agent.start_link(fn -> 0 end)
    restarted = S.setprop(whole("\"k2\"", quarters()), "cancel", fn -> Agent.update(n, &(&1 + 1)) end)
    {f, c} = scripted(fn _, _, i -> if i == 1, do: cut(5000), else: restarted end)
    hh = h(via(f))
    {cut_fails, _} = stuck()

    err =
      faulted([truncate: cut_fails], fn ->
        refused(fn -> BinaryHandle.save(hh, Path.join(dir, "g.bin"), keepPartial: true) end)
      end)

    assert err.code == "binary_path_refused", inspect(err)
    assert length(calls(c)) == 2, "#{length(calls(c))} request(s)"
    released = Agent.get(n, & &1)
    assert released == 1, "the restart's answer was let go #{released} time(s)"
    assert partials(dir) == [], "a partial is left beside the destination: #{inspect(partials(dir))}"
    assert BinaryHandle.token(hh) == nil, "the client holds a token for the slot"
  end

  defp run("H45: a save whose final sync or close fails places nothing", _base) do
    # A close that fails has still let its handle go.
    faults = [sync: fn _io -> {:error, :eio} end, close: fn io -> :file.close(io) && {:error, :eio} end]

    for {call, fault} <- faults do
      dir = tmpdir()
      file = Path.join(dir, "c.bin")
      {f, _} = scripted(fn _, _, _ -> whole("\"k1\"", quarters()) end)
      hh = h(via(f))
      err = faulted([{call, fault}], fn -> refused(fn -> BinaryHandle.save(hh, file) end) end)
      assert err.code == "binary_path_refused", "#{call}: #{inspect(err)}"
      refute File.exists?(file), "#{call}: the destination was written"
      assert partials(dir) == [], "#{call}: a partial is left beside the destination: #{inspect(partials(dir))}"
    end

    k = kept()
    {f, _} = scripted(fn _, _, _ -> rest(5000) end)
    err = faulted([close: faults[:close]], fn -> refused(fn -> BinaryHandle.save(h(via(f)), k.file, resume: k.token) end) end)
    assert err.code == "binary_path_refused", "resumed: #{inspect(err)}"
    refute File.exists?(k.file), "resumed: the destination was written"
    assert partials(k.dir) == [], "resumed: a partial is left beside the destination: #{inspect(partials(k.dir))}"
  end

  # Each answer counts the times it is let go; the rest is asked for in the
  # script, which reads the count of the answer before.
  defp run("every answer the loop leaves is let go once, a broken one before the rest is asked for", _base) do
    head = 5000
    {:ok, problems} = Agent.start_link(fn -> [] end)
    expect = fn good, what -> if !good, do: Agent.update(problems, &(&1 ++ [what])) end
    counter = fn -> elem(Agent.start_link(fn -> 0 end), 1) end
    released = fn n -> Agent.get(n, & &1) end
    held = fn res, n -> S.setprop(res, "cancel", fn -> Agent.update(n, &(&1 + 1)) end) end
    seen = fn agent -> Agent.get(agent, & &1) end
    saw = fn agent, n -> Agent.update(agent, &(&1 ++ [released.(n)])) end

    broken = fn from, to ->
      lazy(Stream.concat([binary_part(@full, from, to - from)], Stream.map([1], fn _ -> raise "connection cut" end)))
    end

    opening = fn body -> answer(200, typed([{"etag", "\"k1\""}, {"content-length", "#{@rsize}"}]), body) end

    {a, b, c} = {counter.(), counter.(), counter.()}
    {:ok, at_ask} = Agent.start_link(fn -> [] end)

    {f, _} =
      scripted(fn _, _, n ->
        case n do
          1 ->
            held.(opening.(broken.(0, head)), a)

          2 ->
            saw.(at_ask, a)
            held.(rest(head, %{}, broken.(head, 2 * head)), b)

          _ ->
            saw.(at_ask, b)
            held.(rest(2 * head), c)
        end
      end)

    file = Path.join(tmpdir(), "r.bin")
    BinaryHandle.save(h(via(f)), file)
    expect.(File.read!(file) == @full, "cut: the file is not whole")
    expect.(seen.(at_ask) == [1, 1], "cut: released before each ask #{inspect(seen.(at_ask))}")
    expect.(released.(a) == 1 and released.(b) == 1 and released.(c) == 1,
      "cut: released #{released.(a)}, #{released.(b)}, #{released.(c)}")

    {d, e} = {counter.(), counter.()}
    {g, _} = scripted(fn _, _, n -> if n == 1, do: held.(opening.(broken.(0, head)), d), else: held.(rest(head + 1), e) end)
    err = refused(fn -> BinaryHandle.save(h(via(g)), Path.join(tmpdir(), "r.bin")) end)
    expect.(err.code == "binary_truncated", "refused: #{err.code}")
    expect.(released.(d) == 1 and released.(e) == 1, "refused: released #{released.(d)}, #{released.(e)}")

    f1 = counter.()
    flagged = :atomics.new(1, [])
    whole = [binary_part(@full, 0, head), binary_part(@full, head, @rsize - head)]
    {fa, _} = scripted(fn _, _, _ -> held.(opening.(whole), f1) end)

    err =
      refused(fn ->
        BinaryHandle.save(h(via(fa)), Path.join(tmpdir(), "r.bin"), nil,
          signal: fn -> :atomics.get(flagged, 1) == 1 end,
          progress: fn _ -> :atomics.put(flagged, 1, 1) end)
      end)

    expect.(err.code == "request_aborted", "aborted: #{err.code}")
    expect.(released.(f1) == 1, "aborted: released #{released.(f1)}")

    {g1, h2} = {counter.(), counter.()}
    {:ok, stall_seen} = Agent.start_link(fn -> [] end)

    stalled =
      lazy(Stream.concat([binary_part(@full, 0, head)],
        Stream.map([1], fn _ -> Process.sleep(800); binary_part(@full, head, @rsize - head) end)))

    {fs, _} =
      scripted(fn _, _, n ->
        if n == 1 do
          held.(opening.(stalled), g1)
        else
          saw.(stall_seen, g1)
          held.(rest(head), h2)
        end
      end)

    file = Path.join(tmpdir(), "r.bin")
    BinaryHandle.save(h(via(fs, [{"idle", 200}])), file)
    expect.(File.read!(file) == @full, "stall: the file is not whole")
    expect.(seen.(stall_seen) == [1] and released.(g1) == 1 and released.(h2) == 1,
      "stall: at ask #{inspect(seen.(stall_seen))}, released #{released.(g1)}, #{released.(h2)}")

    {s1, s2} = {counter.(), counter.()}
    {:ok, short_seen} = Agent.start_link(fn -> [] end)

    {fsh, _} =
      scripted(fn _, _, n ->
        if n == 1 do
          held.(opening.([binary_part(@full, 0, head)]), s1)
        else
          saw.(short_seen, s1)
          held.(rest(head), s2)
        end
      end)

    file = Path.join(tmpdir(), "r.bin")
    BinaryHandle.save(h(via(fsh)), file)
    expect.(File.read!(file) == @full, "short: the file is not whole")
    expect.(seen.(short_seen) == [1] and released.(s1) == 1 and released.(s2) == 1,
      "short: at ask #{inspect(seen.(short_seen))}, released #{released.(s1)}, #{released.(s2)}")

    assert Agent.get(problems, & &1) == [], Enum.join(Agent.get(problems, & &1), "; ")
  end

  defp run("H46: an answer returned beside an error is let go", _base) do
    saved = fn res ->
      {:ok, c} = Agent.start_link(fn -> 0 end)

      f = fn _, _ ->
        if Agent.get_and_update(c, &{&1 + 1, &1 + 1}) == 1, do: {cut(5000), nil}, else: {res, reset()}
      end

      err = refused(fn -> BinaryHandle.save(h(via(f, [{"attempts", 2}])), Path.join(tmpdir(), "e.bin")) end)
      {err, Agent.get(c, & &1)}
    end

    {alone, _} = saved.(nil)
    {res, released} = beside(rest(5000))
    {err, asked} = saved.(res)
    assert err.code == "binary_truncated", inspect(err)
    assert asked == 2, "#{asked} request(s)"
    assert {err.code, err.msg} == {alone.code, alone.msg}, "the save failed with #{inspect(err)}, the error alone with #{inspect(alone)}"
    assert released.() == 1, "the answer returned beside the error was let go #{released.()} time(s)"
  end

  defp run("H46: an answer returned beside an error to a save's first request is let go", _base) do
    saved = fn res -> refused(fn -> BinaryHandle.save(h(via(fn _, _ -> {res, reset()} end)), Path.join(tmpdir(), "e.bin")) end) end
    alone = saved.(nil)
    {res, released} = beside(whole("\"k1\"", quarters()))
    err = saved.(res)
    assert {err.code, err.msg} == {alone.code, alone.msg}, "the save failed with #{inspect(err)}, the error alone with #{inspect(alone)}"
    assert released.() == 1, "the answer returned beside the error was let go #{released.()} time(s)"
  end

  defp run("a link that a token's match holds is masked on the error, and the token still resumes", _base) do
    file = Path.join(tmpdir(), "a.bin")
    {f, _} = scripted(fn _, _, n -> if n == 1, do: cut(7000), else: rest(7000) end)
    sdk = via(f, [{"attempts", 1}])
    root = S.getprop(sdk, "_rootctx")
    links = fn _ -> S.jt(["at"]) end
    config = ProjectName.OriginHarness.changed(S.getprop(root, "config"), ["entity", @r.entity, "links"], links)
    S.setprop(root, "config", config)
    {ent, mod, hh} = handle(sdk, @r)
    match = S.setprop(mod.match_get(ent), "at", "https://files.test/a?sig=1")
    mod.data_set(ent, match)
    mod.match_set(ent, match)
    err = refused(fn -> BinaryHandle.save(hh, file, keepPartial: true) end)
    assert err.resume["match"]["at"] == "[redacted]"
    BinaryHandle.save(hh, file, resume: err.resume)
    assert File.read!(file) == @full
  end

  defp run("H22 B10: a progress callback that raises never changes a put; info() has the bytes sent", _base) do
    for p <- [fn _ -> raise "CALLER-CALLBACK" end, fn _ -> throw(:caller) end] do
      {f, _} = scripted(&ok_json/3)
      sdk = via(f)
      hh = h(sdk, @w)
      BinaryHandle.put(hh, :binary.copy(<<0>>, 300), nil, progress: p)
      assert BinaryHandle.info(hh)["size"] == 300

      if has("stream") do
        BinaryHandle.put(hh, Binary.stream(sdk, [:binary.copy(<<0>>, 400)], size: 400), nil, progress: p)
        assert BinaryHandle.info(hh)["size"] == 400
      end
    end
  end

  defp run("H8: a path source removed after it was made fails naming no path", _base) do
    dir = tmpdir()
    src = Path.join(dir, "secret-source-name.wav")
    File.write!(src, @file_)
    {f, _} = scripted(&ok_json/3)
    sdk = via(f)
    source = Binary.path(sdk, src)
    File.rm!(src)
    err = refused(fn -> BinaryHandle.put(h(sdk, @w), source) end)
    assert err.code == "binary_source_refused", err.msg
    text = err.msg <> inspect(err)
    refute String.contains?(text, dir) or String.contains?(text, "secret-source-name"), text
  end

  defp run("H37: a path source replaced by a FIFO or another file is refused, without blocking", _base) do
    dir = tmpdir()
    src = Path.join(dir, "src.bin")
    {f, _} = scripted(&ok_json/3)
    sdk = via(f)
    File.write!(src, @file_)
    same = Binary.path(sdk, src)
    File.write!(src <> ".new", :binary.copy(<<1>>, byte_size(@file_)))
    File.rename!(src <> ".new", src)
    assert refused(fn -> BinaryHandle.put(h(sdk, @w), same) end).code == "binary_source_refused"
    fifo = Binary.path(sdk, src)
    File.rm!(src)

    if System.find_executable("mkfifo") != nil and match?({_, 0}, System.cmd("mkfifo", [src])) do
      began = System.monotonic_time(:millisecond)
      assert refused(fn -> BinaryHandle.put(h(sdk, @w), fifo) end).code == "binary_source_refused"
      assert System.monotonic_time(:millisecond) - began < 5000, "the open blocked"
    else
      IO.puts("binary: H37 has no FIFO on this platform")
    end
  end

  defp run("an empty file that has grown when it is sent again is refused", _base) do
    src = Path.join(tmpdir(), "late.bin")
    File.write!(src, "")
    {:ok, asked} = Agent.start_link(fn -> 0 end)

    sdk =
      via(fn _url, _fetchdef ->
        Agent.update(asked, &(&1 + 1))
        File.write!(src, "late")
        {answer(307, [{"location", "/moved"}]), nil}
      end)

    err = refused(fn -> BinaryHandle.put(h(sdk, @w), Binary.path(sdk, src)) end)
    assert err.code == "binary_source_refused", err.msg
    assert Agent.get(asked, & &1) == 1
  end

  defp run("a stream source declaring more bytes than it yields, or fewer, is refused", _base) do
    for size <- [10, 3] do
      {f, _} = scripted(&ok_json/3)
      sdk = via(f)
      err = refused(fn -> BinaryHandle.put(h(sdk, @w), Binary.stream(sdk, [<<0, 0, 0, 0, 0>>], size: size)) end)
      assert err.code == "binary_source_refused", "size #{size}"
    end
  end

  defp run("a stream that declares no bytes and gives some sends nothing", _base) do
    {f, seen} = scripted(&ok_json/3)
    sdk = via(f)
    err = refused(fn -> BinaryHandle.put(h(sdk, @w), Binary.stream(sdk, ["abc"], size: 0)) end)
    assert err.code == "binary_source_refused", err.msg
    assert calls(seen) == []
  end

  defp run("a call given up on as its stream stalls ends at once", _base) do
    {f, seen} = scripted(&ok_json/3)
    sdk = via(f)
    {on, stop} = flag()
    stalled = Stream.map([1], fn _ -> Process.sleep(30_000) end)
    spawn(fn -> Process.sleep(30); stop.() end)
    began = System.monotonic_time(:millisecond)

    err =
      refused(fn ->
        BinaryHandle.put(h(sdk, @w), Binary.stream(sdk, stalled, size: 0), nil, signal: fn -> up?(on) end)
      end)

    assert err.code == "request_aborted", err.msg
    assert System.monotonic_time(:millisecond) - began < 5000, "the call waited for its stream"
    assert calls(seen) == []
  end

  defp run("a stream longer than it declares gives no request the whole of that length", _base) do
    {:ok, got} = Agent.start_link(fn -> 0 end)

    sdk =
      via(fn url, fetchdef ->
        Enum.each(S.getprop(fetchdef, "body"), fn piece -> Agent.update(got, &(&1 + byte_size(piece))) end)
        {ok_json(url, fetchdef, 1), nil}
      end)

    err = refused(fn -> BinaryHandle.put(h(sdk, @w), Binary.stream(sdk, ["abc", "de"], size: 3)) end)
    assert err.code == "binary_source_refused", err.msg
    assert Agent.get(got, & &1) < 3
  end

  defp run("H8: a stream source that fails mid-send is named by its class, never quoted", _base) do
    {f, _} = scripted(&ok_json/3)
    sdk = via(f)
    broken = Stream.map([1, 2], fn 1 -> "x"; 2 -> raise "the caller's /secret/path" end)
    err = refused(fn -> BinaryHandle.put(h(sdk, @w), Binary.stream(sdk, broken)) end)
    assert err.code == "binary_source_refused", err.msg
    assert err.msg =~ "The stream source failed while it was sent (RuntimeError)."
    refute String.contains?(err.msg <> inspect(err), "/secret/path")
  end

  defp run("H15: an upload answered early releases its stream source", base) do
    {:ok, gone} = Agent.start_link(fn -> false end)
    sdk = client(base)

    source =
      Stream.resource(fn -> 0 end, fn n -> {[:binary.copy("u", 65536)], n + 1} end,
        fn _ -> Agent.update(gone, fn _ -> true end) end)

    # :httpc sends a body whole before it reads an answer, so the early 413
    # reaches it as a closed connection: the call fails either way.
    refused(fn -> BinaryHandle.put(h(sdk, @w), Binary.stream(sdk, source)) end)
    assert Agent.get(gone, & &1), "the caller's stream was not let go"
  end

  defp run("H19: a slow transport holds the upload back", _base) do
    {:ok, made} = Agent.start_link(fn -> 0 end)

    {f, _} =
      scripted(fn _, def, _ ->
        Enum.take(S.getprop(def, "body"), 2)
        json(413, "{}")
      end)

    sdk = via(f)
    source = Stream.repeatedly(fn -> Agent.update(made, &(&1 + 1)); :binary.copy(<<0>>, 1024) end)
    refused(fn -> BinaryHandle.put(h(sdk, @w), Binary.stream(sdk, source)) end)
    assert Agent.get(made, & &1) <= 2 + 3
  end

  defp run("H21: a multipart create answered 302 is refused; a 303 is followed", _base) do
    send = fn f ->
      sdk = via(f)
      ent = ProjectName.Omni.entity(sdk, @m.entity)
      mod = S.getprop(ent, "_module")
      sel = if @m.action == nil, do: [], else: [{"$action", @m.action}]
      apply(mod, String.to_atom(@m.op), [ent, jmap(Enum.map(@m.params, &{&1, "p1"}) ++ sel ++ [{@m.field, Binary.bytes(@file_)}])])
    end

    for status <- [302, 301] do
      {f, _} = scripted(fn _, def, _ ->
        ok_json(nil, def, nil)
        if S.getprop(def, "method") == "POST", do: answer(status, [{"location", "/elsewhere"}], ""), else: json(200, ~s({"id":"p1"}))
      end)

      assert refused(fn -> send.(f) end).code == "binary_redirect_refused", "#{status}"
    end

    {see, c} = scripted(fn _, def, _ ->
      ok_json(nil, def, nil)
      if S.getprop(def, "method") == "POST", do: answer(303, [{"location", "/done"}], ""), else: json(200, ~s({"id":"p1"}))
    end)

    send.(see)
    assert Enum.map(calls(c), &S.getprop(&1.def, "method")) == ["POST", "GET"]
  end

  # ---- shared ---------------------------------------------------------------

  defp names(table) do
    for {header, want} <- table do
      dir = tmpdir()
      {f, _} = scripted(fn _, _, _ -> answer(200, typed([{"content-disposition", header}]), @file_) end)

      if want == nil do
        assert refused(fn -> BinaryHandle.save_into(h(via(f)), dir) end).code == "binary_path_refused", header
      else
        BinaryHandle.save_into(h(via(f)), dir)
        assert length(File.ls!(dir)) == 1, header
        assert File.read!(Path.join(dir, want)) == @file_, header
      end
    end
  end

  # A listener that stalls a download after its first bytes, and answers an
  # upload 413 without reading it.
  defp accept(listen) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        pid = spawn(fn -> receive(do: (:go -> serve(sock))) end)
        :gen_tcp.controlling_process(sock, pid)
        send(pid, :go)
        accept(listen)

      _ ->
        :ok
    end
  end

  defp serve(sock) do
    head = read_head(sock, "")

    if String.starts_with?(head, "GET") do
      media = if @r != nil, do: @r.media, else: "application/octet-stream"
      :gen_tcp.send(sock, "HTTP/1.1 200 OK\r\nContent-Type: #{media}\r\nContent-Length: 70000\r\n\r\n")
      Process.sleep(100)
      :gen_tcp.send(sock, :binary.copy(<<0>>, 1000))
      Process.sleep(30_000)
    else
      :gen_tcp.send(sock, "HTTP/1.1 413 X\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
      Process.sleep(200)
    end

    :gen_tcp.close(sock)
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
end

# What the wire may do to a transfer: a server that closes early, a slow
# reader, a suffix range, a redirect to a request that carries a file. None
# of it may end a process or resolve a call wrongly.
defmodule ProjectName.BinaryTransportTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S
  alias ProjectName.{Binary, BinaryHandle}

  @found ProjectName.BinaryTestSlots.found()
  @plugins @found.plugins
  @r @found.read
  @w @found.write
  @m @found.multipart
  @file_ "FILE-" <> String.duplicate("y", 995)
  @big 1_048_576
  @cut 200_000

  @cases (if(@r != nil,
            do:
              if("stream" in @plugins, do: ["H23: a body closed early under a slow reader fails the call, not the process",
                "H30: the idle limit times the network, not a reader that waits"], else: []) ++
                if("fs" in @plugins, do: ["H23: a body closed early fails a save and leaves nothing behind"], else: []) ++
                if("fs" in @plugins and "resume" in @plugins,
                  do: ["H23: a body closed early is asked again from where it stopped, and completes"], else: []) ++
                ["H28: a suffix range is answered whole, or refused",
                 "A11: a redirect's body is released, followed or refused"] ++
                if(@found.netsim, do: ["H38: a simulated body fault touches a transfer and nothing else"], else: []),
            else: []) ++
            if(@m != nil, do: ["H34: a multipart create answered 307 or 308 follows by the upload rule, or fails"], else: []) ++
            if(@w != nil, do: ["H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails"], else: []) ++
            if(@w != nil and "stream" in @plugins, do: ["an upload whose kept connection drops is never finished on another"], else: []))

  if @cases == [] do
    @moduletag skip: "this SDK declares no binary slot"

    if @found.read == nil and @found.write == nil and @found.multipart == nil and not ProjectName.BinaryTestSlots.no_slot?(),
      do: ProjectName.BinaryTestSlots.lacking("transport", "this SDK declares no binary slot, only upload sessions")
  end

  setup_all do
    whole()
    {:ok, tally} = Agent.start(fn -> %{ran: 0, passed: 0, dirs: []} end)
    {:ok, asked} = Agent.start(fn -> [] end)
    :persistent_term.put({__MODULE__, :asked}, asked)
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    spawn(fn -> accept(listen) end)

    on_exit(fn ->
      %{ran: ran, passed: passed, dirs: dirs} = Agent.get(tally, & &1)
      IO.puts("binary: transport ran #{ran} case(s), #{ran - passed} failed")
      Enum.each(dirs, &File.rm_rf/1)
      :gen_tcp.close(listen)
      Agent.stop(tally)
    end)

    %{tally: tally, base: "http://127.0.0.1:#{port}"}
  end

  test "this SDK has a slot to send over the wire" do
    assert @cases != [], "no binary slot was found"
  end

  for name <- @cases do
    @tag timeout: 120_000
    test name, %{tally: tally, base: base} do
      Agent.update(tally, &%{&1 | ran: &1.ran + 1})
      Process.put(:tally, tally)
      contained(fn -> run(unquote(name), base) end)
      Agent.update(tally, &%{&1 | passed: &1.passed + 1})
    end
  end

  # ---- helpers ----------------------------------------------------------------

  defp has(p), do: p in @plugins
  defp jmap(pairs), do: S.jm(Enum.flat_map(pairs, fn {k, v} -> [k, v] end))
  defp whole do
    case :persistent_term.get({__MODULE__, :whole}, nil) do
      nil ->
        bytes = for(i <- 0..(@big - 1), into: <<>>, do: <<rem(i * 13 + 5, 256)>>)
        :persistent_term.put({__MODULE__, :whole}, bytes)
        bytes

      bytes ->
        bytes
    end
  end

  # Runs a case with the exits of the processes linked to it trapped: one
  # that crashed anywhere but in the call's own result fails the case.
  defp contained(run) do
    trapping = Process.flag(:trap_exit, true)

    try do
      run.()
      Process.sleep(50)
      crashed = for {:EXIT, _pid, reason} <- drain([]), reason not in [:normal, :shutdown], do: reason
      assert crashed == [], "a process crashed: " <> inspect(crashed)
    after
      Process.flag(:trap_exit, trapping)
    end
  end

  defp drain(acc) do
    receive do
      {:EXIT, _, _} = e -> drain([e | acc])
    after
      0 -> acc
    end
  end

  defp scripted(reply) do
    {:ok, calls} = Agent.start_link(fn -> [] end)

    fetch = fn url, fetchdef ->
      body = S.getprop(fetchdef, "body")
      size = if body == nil, do: 0, else: byte_size(IO.iodata_to_binary(if(is_binary(body), do: body, else: Enum.to_list(body))))
      n = Agent.get_and_update(calls, fn c -> {length(c) + 1, c ++ [%{url: url, def: S.keep(fetchdef), size: size}]} end)
      {reply.(url, fetchdef, n), nil}
    end

    {fetch, calls}
  end

  defp calls(agent), do: Agent.get(agent, & &1)

  defp answer(status, headers, body \\ nil, extra \\ []) do
    body = cond do
      body == nil -> []
      is_binary(body) -> ["stream", [body]]
      true -> ["stream", body]
    end

    S.jm(["status", status, "statusText", "X", "headers", jmap(headers), "json", fn -> nil end] ++ body ++
      Enum.flat_map(extra, fn {k, v} -> [k, v] end))
  end

  defp json(text) do
    S.jm(["status", 200, "statusText", "OK", "headers", jmap([{"content-type", "application/json"}]),
      "json", fn -> ProjectName.Json.parse(text) end, "body", text])
  end

  defp typed(extra \\ []), do: [{"content-type", @r.media} | extra]

  defp client(base, opts \\ [], sdkopts \\ []) do
    ProjectName.new(ProjectName.Omni.at_path(
      jmap([{"base", base}, {"auth", ProjectName.Omni.auth_off()} | sdkopts] ++ [{"feature", jmap([{"binary", jmap([{"active", true} | opts])}])}])))
  end

  defp via(fetch), do: client("http://api.test", [], [{"system", jmap([{"fetch", fetch}])}])

  defp h(sdk, slot \\ @r) do
    ent = ProjectName.Omni.entity(sdk, slot.entity)
    mod = S.getprop(ent, "_module")
    mod.data_set(ent, jmap(Enum.map(slot.held, &{&1, "p1"})))
    mod.match_set(ent, jmap(Enum.map(slot.held, &{&1, "p1"})))
    if slot.slot == "", do: mod.binary(ent), else: mod.binary(ent, slot.slot)
  end

  defp refused(fun) do
    try do
      fun.()
      flunk("expected a refusal")
    rescue
      e in ProjectName.Error -> e
    end
  end

  defp tmpdir do
    dir = Path.join(System.tmp_dir!(), "binary-test-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower))
    File.mkdir_p!(dir)
    Agent.update(Process.get(:tally), &%{&1 | dirs: [dir | &1.dirs]})
    dir
  end

  # ---- cases ------------------------------------------------------------------

  defp run("H23: a body closed early under a slow reader fails the call, not the process", base) do
    {:ok, took} = Agent.start_link(fn -> 0 end)

    err =
      refused(fn ->
        BinaryHandle.pipe(h(client(base <> "/early")), fn chunk ->
          Agent.update(took, &(&1 + byte_size(chunk)))
          Process.sleep(15)
        end)
      end)

    assert err.code == "binary_truncated", err.msg
    assert Agent.get(took, & &1) < @big
  end

  defp run("H23: a body closed early fails a save and leaves nothing behind", base) do
    dir = tmpdir()
    err = refused(fn -> BinaryHandle.save(h(client(base <> "/early", [{"attempts", 1}])), Path.join(dir, "early.bin")) end)
    assert err.code == "binary_truncated", err.msg
    assert File.ls!(dir) == []
  end

  defp run("H23: a body closed early is asked again from where it stopped, and completes", base) do
    asked = :persistent_term.get({__MODULE__, :asked})
    Agent.update(asked, fn _ -> [] end)
    file = Path.join(tmpdir(), "resumed.bin")
    BinaryHandle.save(h(client(base <> "/early")), file)
    got = Agent.get(asked, & &1)
    assert length(got) == 2, inspect(got)
    assert hd(got) == ""
    n = String.to_integer(Enum.at(got, 1))
    assert n > 0 and n <= @cut, inspect(got)
    assert :crypto.hash(:sha256, File.read!(file)) == :crypto.hash(:sha256, whole())
  end

  defp run("H38: a simulated body fault touches a transfer and nothing else", _base) do
    {f, _} = scripted(fn url, _, _ ->
      if String.contains?(url, "/plain"),
        do: json(~s({"id":"p1","pad":") <> String.duplicate("z", 40) <> ~s("})),
        else: answer(200, typed(), @file_)
    end)

    sdk =
      ProjectName.new(ProjectName.Omni.at_path(jmap([{"base", "http://api.test"}, {"auth", ProjectName.Omni.auth_off()}, {"system", jmap([{"fetch", f}])},
        {"feature", jmap([{"binary", jmap([{"active", true}])},
          {"netsim", ProjectName.Helpers.deep(%{"active" => true, "body" => %{"cut" => %{"after" => 10}, "corrupt" => %{"at" => 2}}})}])}])))

    plain = ProjectName.direct(sdk, ProjectName.Helpers.deep(%{"path" => "/plain"}))
    assert S.getprop(plain, "ok") == true
    assert S.getprop(S.getprop(plain, "data"), "pad") == String.duplicate("z", 40)
    assert refused(fn -> BinaryHandle.bytes(h(sdk)) end).code == "binary_truncated"
    assert BinaryHandle.bytes(h(sdk)) == @file_
  end

  defp run("H28: a suffix range is answered whole, or refused", _base) do
    {short, _} = scripted(fn _, _, _ -> answer(206, typed([{"content-range", "bytes 998-999/1000"}, {"content-length", "2"}]), "ab") end)
    assert refused(fn -> BinaryHandle.bytes(h(via(short)), range: [last: 100]) end).code == "binary_truncated"
    part = binary_part(@file_, 0, 70)
    {all, _} = scripted(fn _, _, _ -> answer(206, typed([{"content-range", "bytes 0-69/70"}, {"content-length", "70"}]), part) end)
    assert BinaryHandle.bytes(h(via(all)), range: [last: 100]) == part
  end

  # Each reader waits once, half as long again as the limit; the three run
  # side by side.
  defp run("H30: the idle limit times the network, not a reader that waits", base) do
    opts = [{"idle", 1000}]
    wait = 1500

    streamed = fn ->
      BinaryHandle.stream(h(client(base <> "/flood", opts)))
      |> Stream.with_index()
      |> Enum.reduce(0, fn {c, i}, n -> if i == 0, do: Process.sleep(wait); n + byte_size(c) end)
    end

    piped = fn ->
      {:ok, took} = Agent.start_link(fn -> 0 end)

      BinaryHandle.pipe(h(client(base <> "/flood", opts)), fn chunk ->
        if Agent.get_and_update(took, &{&1, &1 + byte_size(chunk)}) == 0, do: Process.sleep(wait)
      end)

      Agent.get(took, & &1)
    end

    unread = fn ->
      reader = BinaryHandle.stream(h(client(base <> "/flood", opts)))
      Process.sleep(wait)
      Enum.reduce(reader, 0, &(byte_size(&1) + &2))
    end

    assert [streamed, piped, unread] |> Enum.map(&Task.async/1) |> Task.await_many(30_000) == [@cut, @cut, @cut]
  end

  defp run("A11: a redirect's body is released, followed or refused", _base) do
    {:ok, released} = Agent.start_link(fn -> [] end)
    gone = fn name -> fn -> Agent.update(released, &(&1 ++ [name])) end end

    {hop, _} = scripted(fn url, _, _ ->
      if String.ends_with?(url, "/g"),
        do: answer(200, typed(), @file_),
        else: answer(302, [{"location", "/g"}], "x", [{"cancel", gone.("hop")}])
    end)

    assert BinaryHandle.bytes(h(via(hop))) == @file_
    {away, _} = scripted(fn _, _, _ -> answer(302, [{"location", "http://elsewhere.test/f"}], "x", [{"cancel", gone.("away")}]) end)
    assert refused(fn -> BinaryHandle.bytes(h(via(away))) end).code == "binary_redirect_refused"
    assert Agent.get(released, & &1) == ["hop", "away"]
  end

  defp run("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails", _base) do
    redirected(fn sdk, source ->
      ent = ProjectName.Omni.entity(sdk, @m.entity)
      mod = S.getprop(ent, "_module")
      sel = if @m.action == nil, do: [], else: [{"$action", @m.action}]
      apply(mod, String.to_atom(@m.op), [ent, jmap(Enum.map(@m.params, &{&1, "p1"}) ++ sel ++ [{@m.field, source.(sdk)}])])
    end, @m.fieldmedia || "application/octet-stream")
  end

  defp run("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails", _base) do
    redirected(fn sdk, source ->
      ent = ProjectName.Omni.entity(sdk, @w.entity)
      mod = S.getprop(ent, "_module")
      sel = if @w.action == nil, do: [], else: [{"$action", @w.action}]
      apply(mod, String.to_atom(@w.op), [ent, jmap(Enum.map(@w.params, &{&1, "p1"}) ++ sel ++ [{"$body", source.(sdk)}])])
    end, @w.bodymedia || "application/octet-stream")
  end

  defp redirected(send, type) do
    for status <- [307, 308] do
      {near, c} = scripted(fn url, _, _ ->
        if String.ends_with?(url, "/moved"), do: json(~s({"id":"p1"})), else: answer(status, [{"location", "/moved"}], "")
      end)

      source = fn sdk ->
        if has("fs") do
          path = Path.join(tmpdir(), "up.bin")
          File.write!(path, @file_)
          Binary.path(sdk, path, type: type)
        else
          Binary.bytes(@file_, type: type)
        end
      end

      send.(via(near), source)
      [first, second] = calls(c)
      assert second.url == "http://api.test/moved", "#{status}"
      assert second.size == first.size and second.size >= byte_size(@file_), "#{status}"

      for location <- ["https://elsewhere.test/moved", nil] do
        {far, fc} = scripted(fn _, _, _ -> answer(status, if(location == nil, do: [], else: [{"location", location}]), "") end)
        err = refused(fn -> send.(via(far), fn _ -> Binary.bytes(@file_, type: type) end) end)
        assert err.code == "binary_redirect_refused", "#{status} #{inspect(location)}"
        assert length(calls(fc)) == 1
      end
    end
  end

  # httpc starts a request again by itself where a kept connection is gone.
  defp run("an upload whose kept connection drops is never finished on another", _base) do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    {:ok, took} = Agent.start(fn -> [] end)
    spawn(fn -> drops(listen, took) end)

    for given <- [[], [size: 48 * 65536]] do
      sdk = client("http://127.0.0.1:#{port}")
      BinaryHandle.put(h(sdk, @w), Binary.bytes("warm"))
      pieces = Stream.map(1..48, fn n -> Process.sleep(2); :binary.copy(<<n>>, 65536) end)
      refused(fn -> BinaryHandle.put(h(sdk, @w), Binary.stream(sdk, pieces, given)) end)
    end

    :gen_tcp.close(listen)
    whole = Agent.get(took, & &1) |> Enum.reject(&(&1 == :cut))
    Agent.stop(took)
    assert whole == [4, :dropped, 4, :dropped]
  end

  # Answers a connection's first request and keeps it, then drops the second
  # partway. `took` has the size of each request that came whole.
  defp drops(listen, took) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        pid = spawn(fn -> receive(do: (:go -> dropping(sock, took))) end)
        :gen_tcp.controlling_process(sock, pid)
        send(pid, :go)
        drops(listen, took)

      _ ->
        :ok
    end
  end

  defp dropping(sock, took) do
    [head, rest] = :binary.split(read_head(sock, "") <> "\r\n\r\n", "\r\n\r\n")

    size =
      case Regex.run(~r/\r\ncontent-length: *(\d+)/i, head) do
        [_, n] -> String.to_integer(n)
        _ -> nil
      end

    came = read_while(sock, rest, &if(size, do: byte_size(&1) < size, else: not String.ends_with?(&1, "\r\n0\r\n\r\n")))
    Agent.update(took, &(&1 ++ [if(came == :cut, do: :cut, else: size || byte_size(rest))]))

    if came != :cut do
      :gen_tcp.send(sock, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}")

      if read_while(sock, "", &(byte_size(&1) < 5000)) != :cut do
        Agent.update(took, &(&1 ++ [:dropped]))
        :inet.setopts(sock, linger: {true, 0})
      end
    end

    :gen_tcp.close(sock)
  end

  defp read_while(sock, got, more) do
    if more.(got) do
      case :gen_tcp.recv(sock, 0, 5000) do
        {:ok, data} -> read_while(sock, got <> data, more)
        _ -> :cut
      end
    else
      got
    end
  end

  # ---- the listener -----------------------------------------------------------

  defp accept(listen) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        pid = spawn(fn -> receive(do: (:go -> serve(sock))) end)
        :gen_tcp.controlling_process(sock, pid)
        send(pid, :go)
        accept(listen)

      _ ->
        :ok
    end
  end

  # /early declares a mebibyte and closes after the first part of it, and
  # answers a range with the rest of it whole; /flood sends its whole body at
  # once.
  defp serve(sock) do
    head = read_head(sock, "")
    media = if @r != nil, do: @r.media, else: "application/octet-stream"
    early = String.contains?(hd(String.split(head, "\r\n")), "/early")
    range = Regex.run(~r/\r\nrange: *bytes=(\d+)-/i, head)
    if early, do: Agent.update(:persistent_term.get({__MODULE__, :asked}), &(&1 ++ [if(range == nil, do: "", else: Enum.at(range, 1))]))

    if early and range != nil do
      start = String.to_integer(Enum.at(range, 1))
      :gen_tcp.send(sock, "HTTP/1.1 206 Partial Content\r\nContent-Type: #{media}\r\nContent-Length: #{@big - start}\r\n" <>
        "ETag: \"t1\"\r\nContent-Range: bytes #{start}-#{@big - 1}/#{@big}\r\nConnection: close\r\n\r\n")
      :gen_tcp.send(sock, binary_part(whole(), start, @big - start))
    else
      size = if early, do: @big, else: @cut
      :gen_tcp.send(sock, "HTTP/1.1 200 OK\r\nContent-Type: #{media}\r\nContent-Length: #{size}\r\nETag: \"t1\"\r\n" <>
        "Connection: close\r\n\r\n")
      :gen_tcp.send(sock, binary_part(whole(), 0, @cut))
    end

    :gen_tcp.close(sock)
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
end

# A save() whose body breaks, resumed against a listener that honours Range
# and If-Range, cuts an answer short where a case asks, changes its file
# between requests, or lies about the version it answers; then the same
# loop against the test feature's store and its simulated body faults.
defmodule ProjectName.BinaryResumeTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S
  alias ProjectName.BinaryHandle

  @found ProjectName.BinaryTestSlots.found()
  @plugins @found.plugins
  @r @found.read
  @size 70000

  @resuming @r != nil and "fs" in @plugins and "resume" in @plugins

  @cases (cond do
            @resuming ->
              ["a cut body is asked again from where it stopped, If-Range on its validator",
               "three cuts at different offsets still make one whole file",
               "a server that ignores the range restarts the file from zero, and says so",
               "a file that changes between attempts is never joined: it restarts whole",
               "with restart: false a changed file fails binary_changed, and leaves nothing",
               "a server that answers a resume with another version is refused",
               "a weak validator means no resume: one request, and the failure is final",
               "the attempts option bounds the loop"] ++
                if("digest" in @plugins, do: ["the digest is verified over the whole resumed file"], else: []) ++
                ["a cut body of no declared length takes its length from the resume",
                 "a resume of no declared length that stops short of the file is refused",
                 "a resume of unknown total is held to its own range, and asked again",
                 "a kept partial resumes in another client from its token"] ++
                if("stream" in @plugins, do: ["stream() is not resumed: a cut stream fails once"], else: []) ++
                ["offline: a cut in the store's answer is resumed to the whole file"] ++
                if("digest" in @plugins, do: ["offline: a corrupt byte fails the digest, and nothing is kept"], else: []) ++
                ["offline: a stall shorter than the idle limit is waited through"]

            @r != nil and "fs" in @plugins ->
              ["without the resume plugin a cut save fails once, and a token is refused"]

            true ->
              []
          end)

  if @r == nil do
    @moduletag skip: "this SDK declares no binary slot to read"
    unless ProjectName.BinaryTestSlots.no_slot?(),
      do: ProjectName.BinaryTestSlots.lacking("resume", "this SDK declares no binary slot to read")
  end

  setup_all do
    {:ok, plan} = Agent.start(fn -> %{plan: fresh(), gets: [], ran: 0, failed: 0, dirs: []} end)
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    spawn(fn -> accept(listen, plan) end)

    on_exit(fn ->
      %{ran: ran, failed: failed, dirs: dirs} = Agent.get(plan, & &1)
      if @r != nil, do: IO.puts("binary: resume ran #{ran} case(s), #{failed} failed")
      Enum.each(dirs, &File.rm_rf/1)
      :gen_tcp.close(listen)
      Agent.stop(plan)
    end)

    %{plan: plan, base: "http://127.0.0.1:#{port}"}
  end

  test "this SDK has a save() to resume, or says why not" do
    assert @cases != [] or @r == nil or "fs" not in @plugins, "no resume case was built"
  end

  for name <- @cases do
    @tag timeout: 120_000
    test name, %{plan: plan, base: base} do
      Agent.update(plan, &%{&1 | plan: fresh(), gets: [], ran: &1.ran + 1})
      Process.put(:plan, plan)

      try do
        run(unquote(name), base)
      rescue
        e ->
          Agent.update(plan, &%{&1 | failed: &1.failed + 1})
          reraise e, __STACKTRACE__
      end
    end
  end

  # ---- helpers ----------------------------------------------------------------

  defp fresh,
    do: %{cuts: [], version: 1, weak: false, norange: false, lie: false, retag_after: nil, unsized: false,
      short_range: 0, star_short: nil, nodigest: false}

  defp plan(over), do: Agent.update(Process.get(:plan), &%{&1 | plan: Map.merge(&1.plan, over)})
  defp gets, do: Agent.get(Process.get(:plan), & &1.gets)

  defp jmap(pairs), do: S.jm(Enum.flat_map(pairs, fn {k, v} -> [k, v] end))

  defp version(v) do
    case :persistent_term.get({__MODULE__, v}, nil) do
      nil ->
        bytes = for(i <- 0..(@size - 1), into: <<>>, do: <<Bitwise.band(i * 7 + v * 31, 255)>>)
        :persistent_term.put({__MODULE__, v}, bytes)
        bytes

      bytes ->
        bytes
    end
  end

  defp client(base, opts \\ []) do
    ProjectName.new(ProjectName.Omni.at_path(jmap([{"base", base}, {"auth", ProjectName.Omni.auth_off()}, {"feature", jmap([{"binary", jmap([{"active", true} | opts])}])}])))
  end

  defp h(sdk) do
    ent = ProjectName.Omni.entity(sdk, @r.entity)
    mod = S.getprop(ent, "_module")
    mod.data_set(ent, jmap(Enum.map(@r.held, &{&1, "p1"})))
    mod.match_set(ent, jmap(Enum.map(@r.held, &{&1, "p1"})))
    if @r.slot == "", do: mod.binary(ent), else: mod.binary(ent, @r.slot)
  end

  defp refused(fun) do
    try do
      fun.()
      flunk("expected a refusal")
    rescue
      e in ProjectName.Error -> e
    end
  end

  defp tmpdir do
    dir = Path.join(System.tmp_dir!(), "binary-resume-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower))
    File.mkdir_p!(dir)
    Agent.update(Process.get(:plan), &%{&1 | dirs: [dir | &1.dirs]})
    dir
  end

  defp partials(dir), do: Enum.filter(File.ls!(dir), &(String.ends_with?(&1, ".part") or String.ends_with?(&1, ".tmp")))

  defp recorder do
    {:ok, seen} = Agent.start_link(fn -> [] end)
    {seen, fn p -> Agent.update(seen, &(&1 ++ [p])) end}
  end

  # ---- cases ------------------------------------------------------------------

  defp run("a cut body is asked again from where it stopped, If-Range on its validator", base) do
    plan(%{cuts: [1000]})
    file = Path.join(tmpdir(), "r.bin")
    {seen, progress} = recorder()
    BinaryHandle.save(h(client(base)), file, nil, progress: progress)
    assert File.read!(file) == version(1)
    assert length(gets()) == 2
    assert Enum.at(gets(), 1)["range"] == "bytes=1000-#{@size - 1}"
    assert Enum.at(gets(), 1)["if-range"] == "\"r1\""
    last = List.last(Agent.get(seen, & &1))
    assert {last["count"], last["attempt"], last["restarted"]} == {@size, 2, false}
    assert partials(Path.dirname(file)) == []
  end

  defp run("three cuts at different offsets still make one whole file", base) do
    plan(%{cuts: [500, 20000, 9000]})
    file = Path.join(tmpdir(), "r.bin")
    BinaryHandle.save(h(client(base)), file)
    assert File.read!(file) == version(1)
    assert length(gets()) == 4
    assert Enum.map(tl(gets()), & &1["range"]) == ["bytes=500-69999", "bytes=20500-69999", "bytes=29500-69999"]
  end

  defp run("a server that ignores the range restarts the file from zero, and says so", base) do
    plan(%{cuts: [4000], norange: true})
    file = Path.join(tmpdir(), "r.bin")
    {seen, progress} = recorder()
    BinaryHandle.save(h(client(base)), file, nil, progress: progress)
    assert File.read!(file) == version(1)
    assert List.last(Agent.get(seen, & &1))["restarted"] == true
  end

  defp run("a file that changes between attempts is never joined: it restarts whole", base) do
    plan(%{cuts: [30000], retag_after: 1})
    file = Path.join(tmpdir(), "r.bin")
    BinaryHandle.save(h(client(base)), file)
    assert File.read!(file) == version(2)
    assert Enum.at(gets(), 1)["if-range"] == "\"r1\""
  end

  defp run("with restart: false a changed file fails binary_changed, and leaves nothing", base) do
    plan(%{cuts: [30000], retag_after: 1})
    dir = tmpdir()
    assert refused(fn -> BinaryHandle.save(h(client(base, [{"restart", false}])), Path.join(dir, "r.bin")) end).code ==
             "binary_changed"
    assert File.ls!(dir) == []
  end

  defp run("a server that answers a resume with another version is refused", base) do
    plan(%{cuts: [30000], retag_after: 1, lie: true})
    dir = tmpdir()
    assert refused(fn -> BinaryHandle.save(h(client(base)), Path.join(dir, "r.bin")) end).code == "binary_truncated"
    assert File.ls!(dir) == []
  end

  defp run("a cut body of no declared length takes its length from the resume", base) do
    plan(%{cuts: [1000], unsized: true})
    file = Path.join(tmpdir(), "r.bin")
    {seen, progress} = recorder()
    BinaryHandle.save(h(client(base)), file, nil, progress: progress)
    assert File.read!(file) == version(1)
    assert Enum.at(gets(), 1)["range"] == "bytes=1000-"
    assert List.last(Agent.get(seen, & &1))["total"] == @size
  end

  defp run("a resume of no declared length that stops short of the file is refused", base) do
    plan(%{cuts: [1000], unsized: true, short_range: 100, nodigest: true})
    dir = tmpdir()
    assert refused(fn -> BinaryHandle.save(h(client(base)), Path.join(dir, "r.bin")) end).code == "binary_truncated"
    assert File.ls!(dir) == []
  end

  defp run("a resume of unknown total is held to its own range, and asked again", base) do
    plan(%{cuts: [1000], unsized: true, star_short: 2000, nodigest: true})
    file = Path.join(tmpdir(), "r.bin")
    BinaryHandle.save(h(client(base)), file)
    assert File.read!(file) == version(1)
    assert Enum.map(tl(gets()), & &1["range"]) == ["bytes=1000-", "bytes=#{@size - 2000}-#{@size - 1}"]
  end

  defp run("a weak validator means no resume: one request, and the failure is final", base) do
    plan(%{cuts: [1000], weak: true})
    hh = h(client(base))
    dir = tmpdir()
    refused(fn -> BinaryHandle.save(hh, Path.join(dir, "r.bin"), keepPartial: true) end)
    assert length(gets()) == 1
    assert File.ls!(dir) == []
    assert BinaryHandle.token(hh) == nil
  end

  defp run("the attempts option bounds the loop", base) do
    plan(%{cuts: [100, 100, 100, 100]})
    dir = tmpdir()
    refused(fn -> BinaryHandle.save(h(client(base, [{"attempts", 3}])), Path.join(dir, "r.bin")) end)
    assert length(gets()) == 3
    assert File.ls!(dir) == []
  end

  defp run("the digest is verified over the whole resumed file", base) do
    plan(%{cuts: [33333]})
    hh = h(client(base))
    BinaryHandle.save(hh, Path.join(tmpdir(), "r.bin"))
    assert BinaryHandle.info(hh)["digest"] == %{"algorithm" => "sha-256", "verified" => true}
  end

  defp run("a kept partial resumes in another client from its token", base) do
    plan(%{cuts: [5000]})
    dir = tmpdir()
    file = Path.join(dir, "r.bin")
    first = h(client(base, [{"attempts", 1}]))
    refused(fn -> BinaryHandle.save(first, file, keepPartial: true) end)
    token = BinaryHandle.token(first)
    assert {token["offset"], token["size"], token["etag"]} == {5000, @size, "\"r1\""}
    refute String.contains?(inspect(token), dir), "the token names a path"
    assert length(partials(dir)) == 1

    other = h(client(base))

    for bad <- [Map.put(token, "slot", "other"), Map.put(token, "offset", 4000), Map.put(token, "etag", "W/\"r1\""),
                Map.put(token, "part", "../x.part")] do
      assert refused(fn -> BinaryHandle.save(other, file, resume: bad) end).code == "binary_resume_invalid", inspect(bad)
    end

    assert length(gets()) == 1
    BinaryHandle.save(other, file, resume: token)
    assert File.read!(file) == version(1)
    assert Enum.at(gets(), 1)["range"] == "bytes=5000-69999"
    assert Enum.at(gets(), 1)["if-range"] == "\"r1\""
    assert partials(dir) == []
  end

  defp run("stream() is not resumed: a cut stream fails once", base) do
    plan(%{cuts: [1000]})
    reader = BinaryHandle.stream(h(client(base)))
    refused(fn -> Enum.to_list(reader) end)
    assert length(gets()) == 1
  end

  defp run("without the resume plugin a cut save fails once, and a token is refused", base) do
    plan(%{cuts: [1000]})
    hh = h(client(base))
    dir = tmpdir()
    refused(fn -> BinaryHandle.save(hh, Path.join(dir, "r.bin"), keepPartial: true) end)
    assert length(gets()) == 1
    assert File.ls!(dir) == []
    err = refused(fn -> BinaryHandle.save(hh, Path.join(dir, "r.bin"), resume: %{"binary$" => "resume"}) end)
    assert err.code == "binary_feature_inactive"
    assert String.contains?(err.msg, "resume plugin"), err.msg
  end

  defp run("offline: a cut in the store's answer is resumed to the whole file", _base) do
    hh = offline(%{"body" => %{"cut" => %{"after" => 12345, "times" => 2}}})
    file = Path.join(tmpdir(), "r.bin")
    BinaryHandle.save(hh, file)
    assert File.read!(file) == version(3)
    if "digest" in @plugins, do: assert(BinaryHandle.info(hh)["digest"]["verified"] == true)
  end

  defp run("offline: a corrupt byte fails the digest, and nothing is kept", _base) do
    hh = offline(%{"body" => %{"corrupt" => %{"at" => 777}}})
    dir = tmpdir()
    assert refused(fn -> BinaryHandle.save(hh, Path.join(dir, "r.bin"), keepPartial: true) end).code ==
             "binary_digest_mismatch"
    assert File.ls!(dir) == []
  end

  defp run("offline: a stall shorter than the idle limit is waited through", _base) do
    {:ok, slept} = Agent.start_link(fn -> [] end)
    hh = offline(%{"sleep" => fn ms -> Agent.update(slept, &(&1 ++ [ms])) end, "body" => %{"stall" => %{"after" => 100, "ms" => 5}}})
    file = Path.join(tmpdir(), "r.bin")
    BinaryHandle.save(hh, file)
    assert File.read!(file) == version(3)
    assert Agent.get(slept, & &1) == [5]
  end

  # The store seeded with version 3, as text: an options merge walks a list
  # element by element.
  defp offline(net) do
    ids = Map.new(@r.params, &{&1, "p1"})
    key = if @r.slot == "", do: "$body", else: @r.slot

    sdk =
      ProjectName.test(
        ProjectName.Helpers.deep(%{"entity" => %{@r.entity => %{"p1" => ids}},
          "binary" => %{@r.entity => %{"p1" => %{key => %{"data" => version(3), "type" => @r.media}}}},
          "net" => net}),
        ProjectName.Omni.at_path(S.jm(["feature", S.jm(["binary", S.jm(["active", true])])])))

    h(sdk)
  end

  # ---- the listener -----------------------------------------------------------

  defp accept(listen, plan) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        pid = spawn(fn -> receive(do: (:go -> serve(sock, plan))) end)
        :gen_tcp.controlling_process(sock, pid)
        send(pid, :go)
        accept(listen, plan)

      _ ->
        :ok
    end
  end

  # What a case planned for a request is read when it arrives, in one step,
  # before a byte of the answer.
  defp serve(sock, plan) do
    [head | _] = String.split(read_head(sock, ""), "\r\n\r\n")
    [_ | lines] = String.split(head, "\r\n")

    headers =
      for line <- lines, [k, v] <- [String.split(line, ":", parts: 2)], into: %{},
        do: {String.downcase(k), String.trim(v)}

    p =
      Agent.get_and_update(plan, fn st ->
        gets = st.gets ++ [headers]
        p = st.plan
        p = if p.retag_after != nil and p.retag_after < length(gets), do: %{p | version: 2}, else: p
        {cut, rest} = if p.cuts == [], do: {nil, []}, else: {hd(p.cuts), tl(p.cuts)}
        # A star answer is sent once, to the first request that asks a range.
        star = if Map.has_key?(headers, "range"), do: p.star_short
        kept = %{p | cuts: rest, star_short: if(star == nil, do: p.star_short)}
        {p |> Map.put(:cut, cut) |> Map.put(:star, star), %{st | gets: gets, plan: kept}}
      end)

    body = version(p.version)
    tag = if(p.weak, do: "W/", else: "") <> "\"r#{p.version}\""
    media = if @r != nil, do: @r.media, else: "application/octet-stream"
    range = Regex.run(~r/^bytes=(\d+)-(\d*)$/, Map.get(headers, "range", ""))
    if_range = headers["if-range"]
    honour = range != nil and not p.norange and (if_range == nil or if_range == tag)

    {status, part, extra} =
      if honour or (p.lie and range != nil) do
        [_, a, b] = range
        start = String.to_integer(a)
        stop = if(b == "", do: @size - 1, else: String.to_integer(b)) - p.short_range
        part = binary_part(body, start, stop - start + 1)

        if p.star == nil,
          do: {206, part, [{"content-range", "bytes #{start}-#{stop}/#{@size}"}]},
          else: {206, binary_part(part, 0, byte_size(part) - p.star), [{"content-range", "bytes #{start}-#{stop}/*"}]}
      else
        {200, body, []}
      end

    digest = if p.nodigest, do: [], else: [{"repr-digest", "sha-256=:" <> Base.encode64(:crypto.hash(:sha256, body)) <> ":"}]
    # An answer of no declared length is chunked, as a reset inside a body
    # that only the close would end reads to :httpc as its end.
    sized = p.star == nil and not (p.unsized and status == 200)
    {framing, open, close} =
      if sized,
        do: {[{"content-length", "#{byte_size(part)}"}], "", ""},
        else: {[{"transfer-encoding", "chunked"}], Integer.to_string(byte_size(part), 16) <> "\r\n", "\r\n0\r\n\r\n"}

    lines =
      [{"content-type", media}, {"etag", tag}, {"accept-ranges", "bytes"}] ++ digest ++ framing ++
        [{"connection", "close"}] ++ extra

    :gen_tcp.send(sock, "HTTP/1.1 #{status} X\r\n" <> Enum.map_join(lines, "", fn {k, v} -> k <> ": " <> v <> "\r\n" end) <> "\r\n")

    if p.cut == nil do
      :gen_tcp.send(sock, open <> part <> close)
      :gen_tcp.close(sock)
    else
      # :httpc holds body bytes that arrive with the headers until more
      # follow, so the bytes go apart, and the connection is then reset.
      Process.sleep(20)
      :gen_tcp.send(sock, open <> binary_part(part, 0, p.cut))
      Process.sleep(50)
      :inet.setopts(sock, linger: {true, 0})
      :gen_tcp.close(sock)
    end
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
end

# Every upload session entity this SDK has, sent against a local listener
# that serves both dialects by path and misbehaves when a case asks it to,
# and against a session scripted on system.fetch. The entities are found by
# the mark their modules carry, never by a function named send.
defmodule ProjectName.BinarySessionTest do
  use ExUnit.Case, async: false

  alias Voxgig.Struct, as: S
  alias ProjectName.{Binary, BinaryHandle, BinaryTestSlots}

  @size 5000
  @signed "q8Zt4LmW2xYb"

  @found (fn ->
            alias ProjectName.Helpers, as: H
            ents = fn node -> if S.isnode(node), do: H.entries(node), else: [] end
            probe = ProjectName.new(ProjectName.Omni.at_path(S.jm(["base", "http://127.0.0.1:1", "auth", ProjectName.Omni.auth_off()])))

            for {ename, ent} <- Enum.sort_by(ents.(S.getprop(ProjectName.Config.shared_config(), "entity")), &elem(&1, 0)),
                mod = S.getprop(ProjectName.Omni.entity(probe, ename), "_module"),
                Code.ensure_loaded?(mod) and function_exported?(mod, :binary_session, 0),
                {_, create} <- Enum.take(ents.(S.getpath(ent, "op.create.points")), 1) do
              parts = Enum.map(ents.(S.getprop(create, "parts")), &to_string(elem(&1, 1)))
              %{entity: ename, path: "/" <> Enum.join(parts, "/"), dialect: mod.binary_session()["dialect"],
                args: BinaryTestSlots.session_args(ename)}
            end
          end).()

  @plugins ProjectName.BinaryTestSlots.found().plugins
  @w ProjectName.BinaryTestSlots.found().write

  @cases [
    "send() takes the arguments its entity's match holds",
    "send() moves the whole source in chunks, with the dialect's own headers",
    "a dropped append resumes from the offset the server holds",
    "a stream source that failed after bytes left is spent, never buffered",
    "a 409 moves the append to the offset read after it",
    "an expired session is final, with its status",
    "a token resumes the session in another client",
    "a token on the server its operations declare resumes there",
    "a token for another entity, or none, is refused",
    "a session on another origin is refused, and its URL is a secret",
    "write: false refuses before any request",
    "a server's max-append-size bounds each append",
    "send() names the dialect's plugin when the SDK lacks it",
    "H32: an append answered with an offset past what it sent is refused for good",
    "H32: an offset read past the size is refused before any append",
    "H32: an offset that does not fit a safe integer is refused, read or answered",
    "H32: a 409 is judged by the offset read after it, never by its own header",
    "H32: an append answered without the offset it reached is refused",
    "H32: an offset short of what was sent is continued from",
    "H32: an append the server takes no bytes of is a failure",
    "H32: an empty source completes the session the dialect's way",
    "a stream that declares no bytes and gives some is refused by send()",
    "a send given up on as its stream stalls ends at once",
    "H32: the IETF upload ends only when the server says it is complete",
    "H32: an IETF append answered with Upload-Complete alone took all it was sent",
    "H32: an IETF upload whose target refuses it is over",
    "H32: an IETF upload that is complete before its last byte is refused",
    "H32: a parameter on a header of the IETF dialect changes nothing",
    "H33: a server that rewinds after every success fails within attempts",
    "H22: a progress callback that throws, or rejects, changes nothing in send()",
    "H22: a progress callback that throws does not cut a put()'s body",
    "H35: send() lets the caller's stream go, whatever the end",
    "H36: a resumed session refuses a source of another size",
    "H36: a resumed session refuses a source of other content, and takes its own",
    "H39: a token naming credentials, another scheme or an unlisted origin is refused",
    "H39: a session whose Location is a query alone keeps the path of its create",
    "H39: resume() makes the token's URL and record a secret of the client",
    "H39: an append limit below the floor is refused; a limit of zero is none",
    "a chunk option of 0 takes the default chunk",
    "a source in a field the operation does not declare binary is refused, unsent",
    "a source that changes, says more than it has, or is spent is refused"
  ]

  defp plugin(ref), do: if(ref.dialect == "tus", do: "session-tus", else: "session-rufh")

  # A case that is one dialect's only still runs, and returns at once on the
  # other's entity; the named case runs only where the plugin is absent.
  @runs (for ref <- @found, name <- @cases,
             @w != nil or name not in ["H22: a progress callback that throws does not cut a put()'s body",
                                       "a source that changes, says more than it has, or is spent is refused"],
             ref.args != [] or name != "send() takes the arguments its entity's match holds",
             String.starts_with?(name, "send() names") !=
               (if(ref.dialect == "tus", do: "session-tus", else: "session-rufh") in @plugins),
             do: {ref, name})

  if @found == [] do
    @moduletag skip: "this SDK declares no upload session"
    unless ProjectName.BinaryTestSlots.no_slot?(),
      do: ProjectName.BinaryTestSlots.lacking("session", "this SDK declares no upload session")
  end

  setup_all do
    {:ok, st} = Agent.start(fn -> %{kept: %{}, fault: nil, patches: [], reads: [], ran: 0, failed: 0, dirs: []} end)
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    {:ok, other} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, oport} = :inet.port(other)
    base = "http://127.0.0.1:#{port}"
    elsewhere = "http://localhost:#{oport}"
    spawn(fn -> accept(listen, &serve(&1, st, elsewhere)) end)
    spawn(fn -> accept(other, &refuse/1) end)

    on_exit(fn ->
      %{ran: ran, failed: failed, dirs: dirs} = Agent.get(st, & &1)
      if @found != [], do: IO.puts("binary: session ran #{ran} case(s), #{failed} failed")
      Enum.each(dirs, &File.rm_rf/1)
      :gen_tcp.close(listen)
      :gen_tcp.close(other)
      Agent.stop(st)
    end)

    %{st: st, base: base, other: elsewhere}
  end

  for {ref, name} <- @runs do
    @tag timeout: 120_000
    test ref.entity <> " (" <> ref.dialect <> "): " <> name, %{st: st} = env do
      Agent.update(st, &%{&1 | fault: nil, patches: [], reads: [], ran: &1.ran + 1})
      Process.put(:st, st)

      try do
        run(unquote(name), unquote(Macro.escape(ref)), env)
      rescue
        e ->
          Agent.update(st, &%{&1 | failed: &1.failed + 1})
          reraise e, __STACKTRACE__
      end
    end
  end

  # ---- helpers ----------------------------------------------------------------

  defp jmap(pairs), do: S.jm(Enum.flat_map(pairs, fn {k, v} -> [k, v] end))

  defp has(p), do: p in @plugins

  defp content(seed), do: for(i <- 0..(@size - 1), into: <<>>, do: <<Bitwise.band(i * 13 + seed, 255)>>)

  defp client(base, opts \\ [], sdkopts \\ []) do
    ProjectName.new(ProjectName.Omni.at_path(
      jmap([{"base", base}, {"auth", ProjectName.Omni.auth_off()} | sdkopts] ++ [{"feature", jmap([{"binary", jmap([{"active", true} | opts])}])}])))
  end

  defp session(chunk, more \\ []), do: [{"session", jmap([{"chunk", chunk} | more])}]

  defp entity(sdk, ref) do
    ent = ProjectName.Omni.entity(sdk, ref.entity)
    {ent, S.getprop(ent, "_module")}
  end

  defp opened(sdk, ref, size \\ @size) do
    {ent, mod} = entity(sdk, ref)
    mod.create(ent, jmap([{"size", size}]))
    {ent, mod}
  end

  # A client without a base, on a config of its own whose every operation of
  # this entity declares the server.
  defp unbased(ref, server) do
    sdk = client("", session(2000, [{"attempts", 1}]))
    root = S.getprop(sdk, "_rootctx")

    declare = fn ops ->
      ops = S.clone(ops)

      for {_, op} <- ProjectName.Helpers.entries(ops), point <- ProjectName.Helpers.elements(S.getprop(op, "points")),
          do: S.setprop(point, "servers", S.jt([S.jm(["url", server])]))

      ops
    end

    config = ProjectName.OriginHarness.changed(S.getprop(root, "config"), ["entity", ref.entity, "op"], declare)
    S.setprop(root, "config", config)
    sdk
  end

  defp id(ent, mod), do: S.getprop(mod.data_get(ent), "id")

  defp fault(f), do: Agent.update(Process.get(:st), &%{&1 | fault: f})
  defp patches, do: Agent.get(Process.get(:st), & &1.patches)
  defp reads, do: Agent.get(Process.get(:st), & &1.reads)
  defp kept(id), do: Agent.get(Process.get(:st), & &1.kept[id])
  defp stored(ent, mod), do: (kept(id(ent, mod)) || %{bytes: nil}).bytes

  defp refused(fun) do
    try do
      fun.()
      flunk("expected a refusal")
    rescue
      e in ProjectName.Error -> e
    end
  end

  defp status(err), do: ProjectName.Error.status(err)

  defp conflicted(fun, why) do
    err = refused(fun)
    assert err.code == "binary_session_conflict", why <> ": " <> err.msg
    assert status(err) == 409, why
    err
  end

  defp tmpdir do
    dir = Path.join(System.tmp_dir!(), "binary-session-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower))
    File.mkdir_p!(dir)
    Agent.update(Process.get(:st), &%{&1 | dirs: [dir | &1.dirs]})
    dir
  end

  defp chunks(bytes, n), do: for(i <- 0..(div(byte_size(bytes) - 1, n))//1, do: binary_part(bytes, i * n, min(n, byte_size(bytes) - i * n)))

  defp clean(sdk, v), do: ProjectName.Utility.clean(S.getprop(sdk, "_rootctx"), v)

  # A client of a session masks its URL in every form that says where it is.
  defp masks_session(sdk, url) do
    for form <- [url, String.replace_prefix(url, "http://", ""), "signature=" <> @signed, @signed],
        do: assert(clean(sdk, form) == "[redacted]", "a client shows " <> form)
  end

  # A token through JSON, as another process would hold it.
  defp through_json(token), do: ProjectName.Json.parse(S.jsonify(ProjectName.Helpers.deep(token), S.jm(["indent", 0])))

  # ---- a session scripted on system.fetch -------------------------------------

  defp ietf_done(ref, done), do: if(ref.dialect == "ietf", do: %{"upload-complete" => if(done, do: "?1", else: "?0")}, else: %{})

  defp said(ref, status, headers, body) do
    text = if body == nil, do: "", else: S.jsonify(ProjectName.Helpers.deep(body), S.jm(["indent", 0]))
    own = if ref.dialect == "tus", do: %{"tus-resumable" => "1.0.0"}, else: %{}
    hs = Map.merge(Map.merge(%{"content-type" => "application/json"}, own), headers || %{})

    S.jm(["status", status, "statusText", "X", "headers", jmap(Enum.to_list(hs)),
      "json", fn -> if(body == nil, do: nil, else: ProjectName.Json.parse(text)) end, "body", text])
  end

  defp body_of(nil), do: ""
  defp body_of(b) when is_binary(b), do: b
  defp body_of(b), do: IO.iodata_to_binary(Enum.to_list(b))

  # A session server that keeps one upload and answers as its dialect does,
  # unless the case's script answers first: read.(s) gives an answer or nil;
  # append.(s, offset, body, last) gives {answer, s} or nil.
  defp scripted(ref, script \\ %{}) do
    {:ok, agent} = Agent.start(fn -> %{size: 0, bytes: "", patches: 0, reads: 0, puts: [], complete: false, asked: ""} end)

    fetch = fn url, fetchdef ->
      method = String.upcase(to_string(S.getprop(fetchdef, "method") || "GET"))
      headers = S.getprop(fetchdef, "headers")
      body = body_of(S.getprop(fetchdef, "body"))

      res =
        Agent.get_and_update(agent, fn s ->
          case method do
            "POST" ->
              size = ProjectName.Transfer.plain(ProjectName.Json.parse(body))["size"]
              s = %{s | size: size, complete: ref.dialect == "tus" and size == 0, asked: url}
              location = script[:location] || URI.parse(url).path <> "/s1"
              {{201, %{"location" => location}, %{"id" => "s1", "size" => size, "offset" => 0}}, s}

            "GET" ->
              s = %{s | reads: s.reads + 1}
              given = if script[:read], do: script[:read].(s)

              {given || {200, Map.merge(%{"upload-offset" => "#{byte_size(s.bytes)}"}, ietf_done(ref, s.complete)),
                %{"id" => "s1", "size" => s.size, "offset" => byte_size(s.bytes)}}, s}

            _ ->
              h = &ProjectName.Transfer.header(headers, &1)
              offset = String.to_integer(h.("upload-offset"))
              last = h.("upload-complete") == "?1"
              s = %{s | patches: s.patches + 1, puts: s.puts ++ [h.("upload-complete")]}

              case if(script[:append], do: script[:append].(s, offset, body, last)) do
                {given, s} ->
                  {given, s}

                nil when offset != byte_size(s.bytes) ->
                  {{409, %{"upload-offset" => "#{byte_size(s.bytes)}"}, nil}, s}

                nil ->
                  bytes = s.bytes <> body
                  complete = byte_size(bytes) == s.size and (ref.dialect == "tus" or last)
                  {{204, Map.merge(%{"upload-offset" => "#{byte_size(bytes)}"}, ietf_done(ref, complete)), nil},
                    %{s | bytes: bytes, complete: complete}}
              end
          end
        end)

      {status, hs, b} = res
      {said(ref, status, hs, b), nil}
    end

    {fetch, agent}
  end

  defp seen(agent), do: Agent.get(agent, & &1)

  defp scripted_open(ref, fetch, opts \\ [], size \\ @size) do
    sdk = client("http://api.test", opts, [{"system", jmap([{"fetch", fetch}])}])
    {ent, mod} = opened(sdk, ref, size)
    {sdk, ent, mod}
  end

  # A caller's stream that says whether it was started and let go.
  defp caller_stream(total) do
    {:ok, seen} = Agent.start(fn -> %{started: false, released: false} end)

    stream =
      Stream.resource(
        fn -> Agent.update(seen, &%{&1 | started: true}); 0 end,
        fn given -> if given >= total, do: {:halt, given}, else: {[:binary.copy(<<rem(given, 256)>>, 500)], given + 500} end,
        fn _ -> Agent.update(seen, &%{&1 | released: true}) end
      )

    {seen, stream}
  end

  defp let_go?(seen) do
    s = Agent.get(seen, & &1)
    not s.started or s.released
  end

  # A session the server dropped after its first append, and its token.
  defp dropped(ref, bytes) do
    {fetch, agent} = scripted(ref, %{append: fn s, _o, _b, _l -> if s.patches == 2, do: {{500, %{}, %{}}, s} end})
    {_sdk, ent, mod} = scripted_open(ref, fetch, session(1000, [{"attempts", 1}]))
    refused(fn -> mod.send(ent, bytes) end)
    {fetch, agent, through_json(mod.token(ent))}
  end

  defp sha256(bytes), do: Base.encode64(:crypto.hash(:sha256, bytes))

  defp put_handle(sdk) do
    ent = ProjectName.Omni.entity(sdk, @w.entity)
    mod = S.getprop(ent, "_module")
    mod.data_set(ent, jmap(Enum.map(@w.held, &{&1, "p1"})))
    mod.match_set(ent, jmap(Enum.map(@w.held, &{&1, "p1"})))
    {ent, if(@w.slot == "", do: mod.binary(ent), else: mod.binary(ent, @w.slot))}
  end

  defp put_fetch do
    {:ok, arrived} = Agent.start(fn -> [] end)

    fetch = fn _url, fetchdef ->
      n = byte_size(body_of(S.getprop(fetchdef, "body")))
      Agent.update(arrived, &(&1 ++ [n]))
      {S.jm(["status", 200, "statusText", "OK", "headers", jmap([{"content-type", "application/json"}]),
        "json", fn -> ProjectName.Json.parse("{}") end, "body", "{}"]), nil}
    end

    {fetch, arrived}
  end

  # ---- cases: the match's arguments -------------------------------------------

  defp run("send() takes the arguments its entity's match holds", ref, _env) do
    {:ok, carried} = Agent.start(fn -> [] end)
    {answered, agent} = scripted(ref)

    fetch = fn url, fetchdef ->
      sent = BinaryTestSlots.carried(url, fetchdef, ref.args)
      if S.getprop(fetchdef, "method") != "POST", do: Agent.update(carried, &(&1 ++ [sent]))
      answered.(url, fetchdef)
    end

    {_, ent, mod} = scripted_open(ref, fetch, session(2000))
    held = ProjectName.Helpers.entries(mod.match_get(ent)) ++ Enum.map(ref.args, &{&1.name, &1.value})
    mod.match_set(ent, jmap(held))
    mod.send(ent, content(16))
    s = seen(agent)
    assert s.bytes == content(16)
    assert s.reads > 0 and s.patches > 0
    assert Agent.get(carried, & &1) == List.duplicate(BinaryTestSlots.expected(ref.args), s.reads + s.patches)
  end

  # ---- cases: the listener ----------------------------------------------------

  defp run("send() moves the whole source in chunks, with the dialect's own headers", ref, %{base: base}) do
    {:ok, got} = Agent.start(fn -> [] end)
    {ent, mod} = opened(client(base, session(1000)), ref)
    assert mod.send(ent, content(1), nil, progress: fn p -> Agent.update(got, &(&1 ++ [p])) end) == ent
    assert stored(ent, mod) == content(1)
    ps = patches()
    assert length(ps) == 5
    last = List.last(ps).headers

    if ref.dialect == "tus" do
      assert last["tus-resumable"] == "1.0.0"
    else
      assert last["upload-complete"] == "?1"
      assert hd(ps).headers["upload-complete"] == "?0"
    end

    assert List.last(Agent.get(got, & &1))["count"] == @size
  end

  defp run("a dropped append resumes from the offset the server holds", ref, %{base: base}) do
    if has("fs") do
      file = Path.join(tmpdir(), "up.bin")
      File.write!(file, content(2))
      sdk = client(base, session(2000))
      {ent, mod} = opened(sdk, ref)
      fault(:drop)
      mod.send(ent, Binary.path(sdk, file))
      assert stored(ent, mod) == content(2)
    end
  end

  defp run("a stream source that failed after bytes left is spent, never buffered", ref, %{base: base}) do
    if has("stream") do
      sdk = client(base, session(2000))
      {ent, mod} = opened(sdk, ref)
      fault(:drop)
      src = Binary.stream(sdk, chunks(content(3), 500), size: @size)
      assert refused(fn -> mod.send(ent, src) end).code == "binary_source_spent"
      assert length(reads()) == 1
    end
  end

  defp run("a 409 moves the append to the offset read after it", ref, %{base: base}) do
    {ent, mod} = opened(client(base, session(1000)), ref)
    fault(:advance)
    mod.send(ent, content(4))
    assert stored(ent, mod) == content(4)
    assert length(reads()) == 2
  end

  defp run("an expired session is final, with its status", ref, %{base: base}) do
    for lapse <- [:expire, :lapse] do
      {ent, mod} = opened(client(base), ref)
      fault(lapse)
      err = refused(fn -> mod.send(ent, content(5)) end)
      assert err.code == "binary_session_expired", inspect(lapse)
      assert status(err) == 404, inspect(lapse)
    end
  end

  defp run("a token resumes the session in another client", ref, %{base: base}) do
    {ent, mod} = opened(client(base, session(2000, [{"attempts", 1}])), ref)
    fault(:drop)
    refused(fn -> mod.send(ent, content(6)) end)
    token = through_json(mod.token(ent))
    plain = ProjectName.Transfer.plain(token)
    assert plain["binary$"] == "session"
    assert plain["entity"] == ref.entity
    {other, omod} = entity(client(base, session(2000)), ref)
    again = omod.resume(other, token)
    omod.send(again, content(6))
    assert kept(plain["match"]["id"]).bytes == content(6)
  end

  defp run("a token on the server its operations declare resumes there", ref, %{base: base, other: other}) do
    {ent, mod} = opened(unbased(ref, base), ref)
    fault(:drop)
    refused(fn -> mod.send(ent, content(27)) end)
    token = mod.token(ent)
    assert String.starts_with?(token["url"], base <> "/"), token["url"]
    {again, _} = entity(unbased(ref, base), ref)
    mod.send(mod.resume(again, through_json(token)), content(27))
    assert stored(ent, mod) == content(27)
    moved = Map.put(token, "url", other <> "/x")
    assert refused(fn -> mod.resume(again, moved) end).code == "binary_resume_invalid"
  end

  defp run("a token for another entity, or none, is refused", ref, %{base: base}) do
    {ent, mod} = entity(client(base), ref)
    t = %{"binary$" => "session", "entity" => ref.entity, "dialect" => ref.dialect, "match" => %{}, "offset" => 0}

    for token <- [nil, %{t | "entity" => "other"}, %{t | "match" => %{"id" => %{}}}, %{t | "offset" => -1}] do
      assert refused(fn -> mod.resume(ent, token) end).code == "binary_resume_invalid", inspect(token)
    end
  end

  defp run("a session on another origin is refused, and its URL is a secret", ref, %{base: base, other: other}) do
    sdk = client(base)
    fault(:elsewhere)
    {ent, mod} = opened(sdk, ref)
    fault(nil)
    told = kept(id(ent, mod)).location
    refute clean(sdk, told) =~ told
    masks_session(sdk, told)
    assert refused(fn -> mod.send(ent, content(7)) end).code == "binary_redirect_refused"
    token = mod.token(ent)
    url = token["url"]
    assert String.starts_with?(url, other), url
    refute clean(sdk, url) =~ url
    assert url == told
    later = client(base, [{"hosts", S.jt(["localhost"])}])
    {again, _} = entity(later, ref)
    mod.resume(again, token)
    masks_session(later, told)
  end

  defp run("write: false refuses before any request", ref, %{base: base}) do
    {ent, mod} = opened(client(base, [{"write", false}]), ref)
    Agent.update(Process.get(:st), &%{&1 | patches: []})
    assert refused(fn -> mod.send(ent, content(8)) end).code == "binary_denied"
    assert patches() == []
  end

  defp run("a server's max-append-size bounds each append", ref, %{base: base}) do
    if ref.dialect == "ietf" do
      {ent, mod} = opened(client(base, session(4000)), ref)
      fault(:limit)
      mod.send(ent, content(9))
      assert Enum.all?(patches(), &(&1.length <= 1024)), inspect(Enum.map(patches(), & &1.length))
      assert stored(ent, mod) == content(9)
    end
  end

  defp run("send() names the dialect's plugin when the SDK lacks it", ref, %{base: base}) do
    {ent, mod} = opened(client(base), ref)
    err = refused(fn -> mod.send(ent, content(10)) end)
    assert err.code == "binary_feature_inactive"
    assert String.contains?(err.msg, plugin(ref) <> " plugin"), err.msg
  end

  # ---- cases: what a session server, a token or the caller may not do ---------

  defp run("H32: an append answered with an offset past what it sent is refused for good", ref, _env) do
    {fetch, agent} =
      scripted(ref, %{append: fn s, _o, body, _l -> {{204, %{"upload-offset" => "#{@size}"}, nil}, %{s | bytes: s.bytes <> body}} end})

    {_, ent, mod} = scripted_open(ref, fetch, session(1000))
    conflicted(fn -> mod.send(ent, content(11)) end, "offset past the bytes sent")
    assert seen(agent).patches == 1
    assert byte_size(seen(agent).bytes) == 1000
  end

  defp run("H32: an offset read past the size is refused before any append", ref, _env) do
    {fetch, agent} =
      scripted(ref, %{read: fn s -> {200, %{"upload-offset" => "999999"}, %{"id" => "s1", "size" => s.size, "offset" => 999_999}} end})

    {_, ent, mod} = scripted_open(ref, fetch, session(1000))
    conflicted(fn -> mod.send(ent, content(12)) end, "read past the size")
    assert seen(agent).patches == 0
  end

  defp run("H32: an offset that does not fit a safe integer is refused, read or answered", ref, _env) do
    huge = "99999999999999999999"
    {fetch, agent} = scripted(ref, %{read: fn s -> {200, %{"upload-offset" => huge}, %{"id" => "s1", "size" => s.size}} end})
    {_, ent, mod} = scripted_open(ref, fetch)
    conflicted(fn -> mod.send(ent, content(13)) end, "read")
    assert seen(agent).patches == 0

    {fetch, agent} = scripted(ref, %{append: fn s, _o, _b, _l -> {{204, %{"upload-offset" => huge}, nil}, s} end})
    {_, ent, mod} = scripted_open(ref, fetch, session(1000))
    assert conflicted(fn -> mod.send(ent, content(13)) end, "answered").msg =~ "safe integer"
    assert seen(agent).patches == 1
  end

  defp run("H32: a 409 is judged by the offset read after it, never by its own header", ref, _env) do
    {fetch, agent} = scripted(ref, %{append: fn s, _o, _b, _l -> {{409, %{"upload-offset" => "#{@size}"}, nil}, s} end})
    {_, ent, mod} = scripted_open(ref, fetch, session(1000, [{"attempts", 3}]))
    refused(fn -> mod.send(ent, content(14)) end)
    s = seen(agent)
    assert {s.bytes, s.patches, s.reads} == {"", 3, 3}
  end

  defp run("H32: an append answered without the offset it reached is refused", ref, _env) do
    {fetch, agent} = scripted(ref, %{append: fn s, _o, body, _l -> {{204, %{}, nil}, %{s | bytes: s.bytes <> body}} end})
    {_, ent, mod} = scripted_open(ref, fetch, session(1000))
    assert conflicted(fn -> mod.send(ent, content(15)) end, "no offset").msg =~ "without the offset"
    assert seen(agent).patches == 1
  end

  defp run("H32: an offset short of what was sent is continued from", ref, _env) do
    {fetch, agent} =
      scripted(ref, %{append: fn s, offset, body, last ->
        if offset == byte_size(s.bytes) do
          taken = if byte_size(body) <= 100, do: body, else: binary_part(body, 0, byte_size(body) - 100)
          bytes = s.bytes <> taken
          complete = byte_size(bytes) == s.size and (ref.dialect == "tus" or last)
          {{204, Map.merge(%{"upload-offset" => "#{byte_size(bytes)}"}, ietf_done(ref, complete)), nil},
            %{s | bytes: bytes, complete: complete}}
        end
      end})

    {_, ent, mod} = scripted_open(ref, fetch, session(1000))
    mod.send(ent, content(16))
    assert seen(agent).bytes == content(16)
  end

  defp run("H32: an append the server takes no bytes of is a failure", ref, _env) do
    {fetch, agent} =
      scripted(ref, %{append: fn s, _o, _b, _l ->
        if s.patches > 20,
          do: {{410, %{}, %{}}, s},
          else: {{204, Map.merge(%{"upload-offset" => "#{byte_size(s.bytes)}"}, ietf_done(ref, false)), nil}, s}
      end})

    {_, ent, mod} = scripted_open(ref, fetch, session(1000, [{"attempts", 3}]))
    conflicted(fn -> mod.send(ent, content(17)) end, "no advance")
    assert seen(agent).patches == 3
  end

  defp run("H32: an empty source completes the session the dialect's way", ref, _env) do
    for streamed <- if(has("stream"), do: [false, true], else: [false]) do
      {fetch, agent} = scripted(ref)
      {sdk, ent, mod} = scripted_open(ref, fetch, [], 0)
      assert mod.send(ent, if(streamed, do: Binary.stream(sdk, [], size: 0), else: "")) == ent
      assert seen(agent).puts == if(ref.dialect == "ietf", do: ["?1"], else: [])
      assert seen(agent).complete, "the server does not hold the upload complete"
    end
  end

  defp run("a stream that declares no bytes and gives some is refused by send()", ref, _env) do
    if has("stream") do
      {fetch, agent} = scripted(ref)
      {sdk, ent, mod} = scripted_open(ref, fetch, [], 0)
      err = refused(fn -> mod.send(ent, Binary.stream(sdk, ["abc"], size: 0)) end)
      assert err.code == "binary_source_refused", err.msg
      assert seen(agent).patches == 0
    end
  end

  defp run("a send given up on as its stream stalls ends at once", ref, _env) do
    if has("stream") do
      {fetch, agent} = scripted(ref)
      {sdk, ent, mod} = scripted_open(ref, fetch, [], 0)
      on = :atomics.new(1, [])
      stalled = Stream.map([1], fn _ -> Process.sleep(30_000) end)
      spawn(fn -> Process.sleep(30); :atomics.put(on, 1, 1) end)
      began = System.monotonic_time(:millisecond)

      err =
        refused(fn ->
          mod.send(ent, Binary.stream(sdk, stalled, size: 0), nil, signal: fn -> :atomics.get(on, 1) == 1 end)
        end)

      assert err.code == "request_aborted", err.msg
      assert System.monotonic_time(:millisecond) - began < 5000, "the call waited for its stream"
      assert seen(agent).patches == 0
    end
  end

  defp run("H32: the IETF upload ends only when the server says it is complete", ref, _env) do
    if ref.dialect == "ietf" do
      {fetch, agent} =
        scripted(ref, %{append: fn s, offset, body, last ->
          if offset == byte_size(s.bytes) do
            bytes = s.bytes <> body
            {{204, Map.merge(%{"upload-offset" => "#{byte_size(bytes)}"}, if(last, do: %{"upload-complete" => "?0"}, else: %{})), nil},
              %{s | bytes: bytes}}
          end
        end})

      {_, ent, mod} = scripted_open(ref, fetch, session(1000))
      conflicted(fn -> mod.send(ent, content(18)) end, "unconfirmed")
      assert seen(agent).reads == 2

      {fetch, agent} =
        scripted(ref, %{append: fn s, offset, body, last ->
          if offset == byte_size(s.bytes) do
            s = %{s | bytes: s.bytes <> body, complete: last}

            if last,
              do: {{200, %{"upload-complete" => "?1"}, %{"id" => "s1"}}, s},
              else: {{204, %{"upload-offset" => "#{byte_size(s.bytes)}"}, nil}, s}
          end
        end})

      {_, ent, mod} = scripted_open(ref, fetch, session(1000))
      assert mod.send(ent, content(18)) == ent
      assert seen(agent).bytes == content(18)
    end
  end

  defp run("H32: an IETF append answered with Upload-Complete alone took all it was sent", ref, _env) do
    if ref.dialect == "ietf" do
      {fetch, agent} =
        scripted(ref, %{append: fn s, offset, body, last ->
          if offset == byte_size(s.bytes),
            do: {{204, ietf_done(ref, last), nil}, %{s | bytes: s.bytes <> body, complete: last}}
        end})

      {_, ent, mod} = scripted_open(ref, fetch, session(1000))
      assert mod.send(ent, content(18)) == ent
      s = seen(agent)
      assert {s.bytes, s.patches, s.reads} == {content(18), 5, 1}
    end
  end

  defp run("H32: an IETF upload whose target refuses it is over", ref, _env) do
    if ref.dialect == "ietf" do
      for {status, at} <- [{403, 1}, {422, 5}] do
        {fetch, agent} =
          scripted(ref, %{append: fn s, _o, body, _l ->
            if s.patches == at,
              do: {{status, ietf_done(ref, true), %{"message" => "refused"}}, %{s | bytes: s.bytes <> body, complete: true}}
          end})

        {sdk, ent, mod} = scripted_open(ref, fetch, session(1000))
        err = refused(fn -> mod.send(ent, content(18)) end)
        assert status(err) == status, err.msg
        again = conflicted(fn -> mod.send(ent, content(18)) end, "sent again")
        assert again.msg =~ "ended with HTTP #{status}"
        s = seen(agent)
        assert {s.patches, s.reads} == {at, 1}
        token = through_json(mod.token(ent))
        assert ProjectName.Transfer.plain(token)["refused"] == status
        {other, omod} = entity(sdk, ref)
        assert refused(fn -> omod.resume(other, token) end).code == "binary_resume_invalid"
      end
    end
  end

  defp run("H32: an IETF upload that is complete before its last byte is refused", ref, _env) do
    if ref.dialect == "ietf" do
      stated = Map.put(ietf_done(ref, true), "upload-offset", "1000")

      for {script, patches} <- [
            {%{append: fn s, _o, _b, _l -> {{204, stated, nil}, s} end}, 1},
            {%{append: fn s, _o, _b, _l -> {{204, ietf_done(ref, true), nil}, s} end}, 1},
            {%{read: fn s -> {200, stated, %{"id" => "s1", "size" => s.size, "offset" => 1000}} end}, 0}
          ] do
        {fetch, agent} = scripted(ref, script)
        {_, ent, mod} = scripted_open(ref, fetch, session(1000))
        err = conflicted(fn -> mod.send(ent, content(18)) end, "complete early")
        assert err.msg =~ "before its last byte"
        s = seen(agent)
        assert {s.patches, s.reads} == {patches, 1}
      end
    end
  end

  defp run("H32: a parameter on a header of the IETF dialect changes nothing", ref, _env) do
    if ref.dialect == "ietf" do
      told = fn s ->
        %{"upload-offset" => "#{byte_size(s.bytes)};a=1", "upload-length" => "#{s.size};a",
          "upload-complete" => if(s.complete, do: "?1", else: "?0") <> ~s(;a="b;c"),
          "upload-limit" => ~s(max-size=9000;a, max-append-size=2000;a="b")}
      end

      {fetch, agent} =
        scripted(ref, %{
          read: fn s -> {200, told.(s), %{"id" => "s1"}} end,
          append: fn s, offset, body, last ->
            if offset == byte_size(s.bytes) do
              s = %{s | bytes: s.bytes <> body, complete: last}
              {{204, told.(s), nil}, s}
            end
          end
        })

      {_, ent, mod} = scripted_open(ref, fetch)
      assert mod.send(ent, content(18)) == ent
      s = seen(agent)
      assert {s.bytes, s.patches, s.reads} == {content(18), 3, 1}
    end
  end

  defp run("H33: a server that rewinds after every success fails within attempts", ref, _env) do
    {fetch, agent} =
      scripted(ref, %{append: fn s, offset, body, _l ->
        cond do
          s.patches > 50 -> nil
          offset != 0 -> {{409, %{"upload-offset" => "0"}, nil}, %{s | bytes: ""}}
          true -> {{204, Map.merge(%{"upload-offset" => "#{byte_size(body)}"}, ietf_done(ref, false)), nil}, %{s | bytes: body}}
        end
      end})

    {_, ent, mod} = scripted_open(ref, fetch, session(1000, [{"attempts", 3}]))
    conflicted(fn -> mod.send(ent, content(19)) end, "rewinds")
    assert seen(agent).patches <= 6, "appends sent: #{seen(agent).patches}"
  end

  defp run("H22: a progress callback that throws, or rejects, changes nothing in send()", ref, _env) do
    sources =
      [{"bytes", fn _sdk -> content(20) end}] ++
        if(has("stream"), do: [{"stream", fn sdk -> Binary.stream(sdk, chunks(content(20), 500), size: @size) end}], else: [])

    for {kind, make} <- sources, fail <- [fn -> raise "caller bug" end, fn -> throw(:caller_bug) end, fn -> exit(:caller_bug) end] do
      {fetch, agent} = scripted(ref)
      {sdk, ent, mod} = scripted_open(ref, fetch, session(1000))
      {:ok, calls} = Agent.start(fn -> 0 end)
      progress = fn _ -> Agent.update(calls, &(&1 + 1)) && fail.() end
      assert mod.send(ent, make.(sdk), nil, progress: progress) == ent, kind
      assert seen(agent).bytes == content(20), kind
      assert seen(agent).reads == 1, kind
      assert Agent.get(calls, & &1) > 0, kind
    end
  end

  defp run("H22: a progress callback that throws does not cut a put()'s body", ref, _env) do
    if ref == hd(@found) and @w != nil do
      bytes = :binary.copy(<<7>>, 70000)
      file = Path.join(tmpdir(), "up.bin")
      File.write!(file, bytes)

      sources =
        if(has("stream"), do: [{"stream", fn sdk -> Binary.stream(sdk, chunks(bytes, 7000), size: 70000) end}], else: []) ++
          if(has("fs"), do: [{"path", fn sdk -> Binary.path(sdk, file) end}], else: [])

      for {kind, make} <- sources do
        {fetch, arrived} = put_fetch()
        sdk = client("http://api.test", [], [{"system", jmap([{"fetch", fetch}])}])
        {ent, h} = put_handle(sdk)
        assert BinaryHandle.put(h, make.(sdk), nil, progress: fn _ -> raise "caller bug" end) == ent, kind
        assert Agent.get(arrived, & &1) == [70000], kind
      end
    end
  end

  defp run("H35: send() lets the caller's stream go, whatever the end", ref, _env) do
    if has("stream") do
      for status <- [410, 413] do
        {fetch, _} = scripted(ref, %{append: fn s, _o, _b, _l -> {{status, %{}, %{}}, s} end})
        {sdk, ent, mod} = scripted_open(ref, fetch, session(1000))
        {seen, stream} = caller_stream(@size)
        src = Binary.stream(sdk, stream, size: @size)
        refused(fn -> mod.send(ent, src) end)
        assert Agent.get(seen, & &1.started) and let_go?(seen), "#{status}: the caller's stream was kept"
      end

      {fetch, _} = scripted(ref, %{read: fn _s -> {410, %{}, %{}} end})
      {sdk, ent, mod} = scripted_open(ref, fetch)
      {seen, stream} = caller_stream(@size)
      src = Binary.stream(sdk, stream, size: @size)
      assert refused(fn -> mod.send(ent, src) end).code == "binary_session_expired"
      assert let_go?(seen) and ProjectName.BinarySource.spent?(src), "the unread stream was kept"

      {fetch, agent} = scripted(ref)
      {sdk, ent, mod} = scripted_open(ref, fetch, session(1000), 3000)
      {seen, stream} = caller_stream(@size)
      assert mod.send(ent, Binary.stream(sdk, stream), size: 3000) == ent
      assert byte_size(seen(agent).bytes) == 3000
      assert let_go?(seen), "the longer stream was kept after the send"
    end
  end

  defp run("H36: a resumed session refuses a source of another size", ref, _env) do
    {fetch, agent, token} = dropped(ref, content(21))
    assert ProjectName.Transfer.plain(token)["offset"] == 1000
    {again, mod} = entity(client("http://api.test", [], [{"system", jmap([{"fetch", fetch}])}]), ref)
    sent = seen(agent).patches
    assert refused(fn -> mod.send(mod.resume(again, token), content(21) <> content(21)) end).code == "binary_resume_invalid"
    assert refused(fn -> mod.send(mod.resume(again, token), content(21), size: 6000) end).code == "binary_resume_invalid"
    assert seen(agent).patches == sent

    {fetch, fresh} = scripted(ref)
    {_, ent, mod} = scripted_open(ref, fetch)
    assert refused(fn -> mod.send(ent, content(21), size: 6000) end).code == "binary_source_refused"

    {fetch, told} =
      scripted(ref, %{read: fn s -> {200, %{"upload-offset" => "0", "upload-length" => "6000"}, %{"id" => "s1", "size" => s.size, "offset" => 0}} end})

    {_, ent, mod} = scripted_open(ref, fetch)
    assert refused(fn -> mod.send(ent, content(21)) end).code == "binary_source_refused"
    assert seen(fresh).patches + seen(told).patches == 0
  end

  defp run("H36: a resumed session refuses a source of other content, and takes its own", ref, _env) do
    {fetch, agent, token} = dropped(ref, content(22))
    assert ProjectName.Transfer.plain(token)["sha256"] == sha256(binary_part(content(22), 0, 1000))
    {again, mod} = entity(client("http://api.test", session(1000), [{"system", jmap([{"fetch", fetch}])}]), ref)
    sent = seen(agent).patches
    assert refused(fn -> mod.send(mod.resume(again, token), content(23)) end).code == "binary_resume_invalid"
    assert seen(agent).patches == sent
    resumed = mod.resume(again, token)
    assert mod.send(resumed, content(22)) == resumed
    assert seen(agent).bytes == content(22)
    assert mod.token(resumed)["sha256"] == sha256(content(22))
  end

  defp run("H39: a token naming credentials, another scheme or an unlisted origin is refused", ref, _env) do
    token = fn extra -> Map.merge(%{"binary$" => "session", "entity" => ref.entity, "dialect" => ref.dialect,
      "match" => %{"id" => "s1"}, "offset" => 0, "size" => 10}, extra) end

    {ent, mod} = entity(client("http://api.test", [{"hosts", S.jt(["cdn.test"])}]), ref)

    for extra <- [%{"url" => "http://user:pw@api.test/upload/s1"}, %{"url" => "ftp://api.test/upload/s1"},
                  %{"url" => "ftp://cdn.test/upload/s1"}, %{"url" => "javascript:alert(1)"},
                  %{"url" => "http://elsewhere.test/upload/s1"}, %{"offset" => 11}, %{"sha256" => "not a digest"}] do
      assert refused(fn -> mod.resume(ent, token.(extra)) end).code == "binary_resume_invalid", inspect(extra)
    end

    for url <- ["http://api.test/upload/s1", "https://cdn.test/upload/s1"] do
      assert mod.token(mod.resume(ent, token.(%{"url" => url})))["url"] == url
    end
  end

  defp run("H39: a session whose Location is a query alone keeps the path of its create", ref, _env) do
    {fetch, agent} = scripted(ref, %{location: "?upload_id=s1"})
    {_, ent, mod} = scripted_open(ref, fetch)
    assert mod.token(ent)["url"] == hd(String.split(seen(agent).asked, "?")) <> "?upload_id=s1"
  end

  defp run("H39: resume() makes the token's URL and record a secret of the client", ref, _env) do
    sdk = client("http://api.test")
    url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9"
    cap = "CAPID-o9i8u7y6t5"
    {ent, mod} = entity(sdk, ref)
    mod.resume(ent, %{"binary$" => "session", "entity" => ref.entity, "dialect" => ref.dialect,
      "match" => %{"id" => cap}, "offset" => 0, "url" => url})

    shown = clean(sdk, url <> " " <> cap)
    refute shown =~ "CAPSIG" or shown =~ cap, shown
  end

  defp run("H39: an append limit below the floor is refused; a limit of zero is none", ref, _env) do
    if ref.dialect == "ietf" do
      for {limit, count} <- [{"500", 0}, {"0", 5}] do
        {fetch, agent} =
          scripted(ref, %{read: fn s ->
            {200, Map.merge(%{"upload-offset" => "#{byte_size(s.bytes)}", "upload-limit" => "max-append-size=" <> limit},
              ietf_done(ref, s.complete)), %{"id" => "s1", "size" => s.size, "offset" => byte_size(s.bytes)}}
          end})

        {_, ent, mod} = scripted_open(ref, fetch, session(1000))

        if limit == "500",
          do: assert(conflicted(fn -> mod.send(ent, content(24)) end, "limit").msg =~ "500"),
          else: mod.send(ent, content(24))

        assert seen(agent).patches == count, "max-append-size=" <> limit
      end
    end
  end

  defp run("a chunk option of 0 takes the default chunk", ref, _env) do
    {fetch, agent} = scripted(ref)
    {_, ent, mod} = scripted_open(ref, fetch, session(0))
    mod.send(ent, content(25))
    assert seen(agent).patches == 1
    assert seen(agent).bytes == content(25)
  end

  defp run("a source in a field the operation does not declare binary is refused, unsent", ref, _env) do
    {fetch, agent} = scripted(ref)
    {ent, mod} = entity(client("http://api.test", [], [{"system", jmap([{"fetch", fetch}])}]), ref)
    err = refused(fn -> mod.create(ent, jmap([{"size", 5}, {"note", Binary.bytes("x")}])) end)
    assert err.code == "binary_source_refused"
    assert seen(agent).size == 0
  end

  defp run("a source that changes, says more than it has, or is spent is refused", ref, _env) do
    if ref == hd(@found) and @w != nil do
      {fetch, arrived} = put_fetch()
      sdk = client("http://api.test", [], [{"system", jmap([{"fetch", fetch}])}])

      if has("stream") do
        more = Binary.stream(sdk, [:binary.copy(<<0>>, 4000)], size: 3000)
        err = refused(fn -> BinaryHandle.put(elem(put_handle(sdk), 1), more) end)
        assert err.code == "binary_source_refused"
        assert err.msg =~ "more than the 3000 bytes", err.msg

        Agent.update(arrived, fn _ -> [] end)
        once = Binary.stream(sdk, [:binary.copy(<<0>>, 100)], size: 100)
        BinaryHandle.put(elem(put_handle(sdk), 1), once)
        assert refused(fn -> BinaryHandle.put(elem(put_handle(sdk), 1), once) end).code == "binary_source_spent"
        assert Agent.get(arrived, & &1) == [100]
      end

      if has("fs") do
        file = Path.join(tmpdir(), "grows.bin")
        File.write!(file, :binary.copy(<<1>>, 3000))
        named = Binary.path(sdk, file)
        File.write!(file, :binary.copy(<<2>>, 10), [:append])
        err = refused(fn -> BinaryHandle.put(elem(put_handle(sdk), 1), named) end)
        assert err.code == "binary_source_refused"
        assert err.msg =~ "changed size", err.msg
      end
    end
  end

  # ---- the listener -----------------------------------------------------------

  defp accept(listen, serve) do
    case :gen_tcp.accept(listen) do
      {:ok, sock} ->
        pid = spawn(fn -> receive(do: (:go -> serve.(sock))) end)
        :gen_tcp.controlling_process(sock, pid)
        Kernel.send(pid, :go)
        accept(listen, serve)

      _ ->
        :ok
    end
  end

  defp refuse(sock) do
    read_head(sock, "")
    :gen_tcp.send(sock, "HTTP/1.1 500 X\r\ncontent-length: 0\r\nconnection: close\r\n\r\n")
    :gen_tcp.close(sock)
  end

  defp dialect_of(url), do: Enum.find_value(@found, fn f -> if String.starts_with?(url, f.path), do: f.dialect end)

  # What a case planned for a request (its fault) is read when it arrives, in
  # one step, before a byte of the answer.
  defp serve(sock, st, elsewhere) do
    [head | rest] = String.split(read_head(sock, ""), "\r\n\r\n", parts: 2)
    [line | lines] = String.split(head, "\r\n")
    [method, target | _] = String.split(line, " ")
    url = hd(String.split(target, "?"))
    headers = for l <- lines, [k, v] <- [String.split(l, ":", parts: 2)], into: %{}, do: {String.downcase(k), String.trim(v)}

    fault =
      Agent.get_and_update(st, fn s ->
        taken = method == "PATCH" and s.fault in [:drop, :advance]
        {s.fault, if(taken, do: %{s | fault: nil}, else: s)}
      end)

    size = String.to_integer(Map.get(headers, "content-length", "0"))
    id = List.last(String.split(url, "/"))

    if fault == :drop and method == "PATCH" do
      got = read_at_least(sock, Enum.join(rest), min(1000, size))
      Agent.update(st, fn s ->
        if s.kept[id], do: put_in(s.kept[id].bytes, s.kept[id].bytes <> binary_part(got, 0, min(600, byte_size(got)))), else: s
      end)

      :inet.setopts(sock, linger: {true, 0})
      :gen_tcp.close(sock)
    else
      body = read_at_least(sock, Enum.join(rest), size)
      {status, hs, out} = Agent.get_and_update(st, &answer(&1, method, url, id, headers, body, fault, elsewhere))
      text = if out == nil, do: "", else: S.jsonify(ProjectName.Helpers.deep(out), S.jm(["indent", 0]))
      length = if status == 204, do: [], else: [{"content-length", "#{byte_size(text)}"}]

      :gen_tcp.send(sock, "HTTP/1.1 #{status} X\r\n" <>
        Enum.map_join(hs ++ length ++ [{"connection", "close"}], "", fn {k, v} -> k <> ": " <> v <> "\r\n" end) <>
        "\r\n" <> text)

      :gen_tcp.close(sock)
    end
  end

  defp json, do: [{"content-type", "application/json"}]

  defp answer(s, method, url, id, headers, body, fault, elsewhere) do
    dialect = dialect_of(url)
    own = if dialect == "tus", do: [{"tus-resumable", "1.0.0"}], else: []
    k = s.kept[id]

    cond do
      method == "POST" ->
        sid = "s#{map_size(s.kept)}"
        at = url <> "/" <> sid
        location = if fault == :elsewhere, do: elsewhere <> at <> "?signature=" <> @signed, else: at
        size = ProjectName.Transfer.plain(ProjectName.Json.parse(body))["size"]
        k = %{size: size, bytes: "", dialect: dialect, location: location}
        {{201, json() ++ [{"location", location} | own], %{"id" => sid, "size" => size, "offset" => 0}}, put_in(s.kept[sid], k)}

      k == nil or fault == :expire or (fault == :lapse and method == "PATCH") ->
        {{404, json(), %{"error" => "gone"}}, s}

      method == "GET" ->
        hs = json() ++ own ++ if(k.dialect == "ietf", do: [{"upload-offset", "#{byte_size(k.bytes)}"}], else: []) ++
          if(fault == :limit, do: [{"upload-limit", "max-append-size=1024"}], else: [])
        {{200, hs, %{"id" => id, "size" => k.size, "offset" => byte_size(k.bytes)}}, %{s | reads: s.reads ++ [id]}}

      method == "DELETE" ->
        {{204, own, nil}, %{s | kept: Map.delete(s.kept, id)}}

      true ->
        s = %{s | patches: s.patches ++ [%{headers: headers, length: byte_size(body)}]}
        type = headers["content-type"]
        offset = String.to_integer(headers["upload-offset"] || "-1")
        k = if fault == :advance, do: %{k | bytes: k.bytes <> binary_part(body, 0, min(100, byte_size(body)))}, else: k
        s = put_in(s.kept[id], k)
        ietf_done = fn done -> if k.dialect == "ietf", do: [{"upload-complete", if(done, do: "?1", else: "?0")}], else: [] end

        cond do
          k.dialect == "tus" and (headers["tus-resumable"] != "1.0.0" or type != "application/offset+octet-stream") ->
            {{412, own, nil}, s}

          k.dialect == "ietf" and (headers["upload-draft-interop-version"] != "11" or type != "application/partial-upload") ->
            {{400, [], nil}, s}

          offset != byte_size(k.bytes) ->
            {{409, own ++ [{"upload-offset", "#{byte_size(k.bytes)}"}] ++ ietf_done.(false), nil}, s}

          true ->
            bytes = k.bytes <> body
            complete = byte_size(bytes) == k.size

            if k.dialect == "ietf" and complete != (headers["upload-complete"] == "?1") do
              {{400, [], nil}, s}
            else
              {{204, own ++ [{"upload-offset", "#{byte_size(bytes)}"}] ++ ietf_done.(complete), nil},
                put_in(s.kept[id].bytes, bytes)}
            end
        end
    end
  end

  defp read_at_least(_sock, got, n) when byte_size(got) >= n, do: got

  defp read_at_least(sock, got, n) do
    case :gen_tcp.recv(sock, 0, 5000) do
      {:ok, data} -> read_at_least(sock, got <> data, n)
      _ -> got
    end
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
end
