# Every binary slot this SDK has, moved through the binary feature against a
# local listener that honours ranges and validators, serves digests and a
# file name, and misbehaves when a case asks it to. The slots come from the
# client's own config, so no case names an entity.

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

            all =
              for {ename, ent} <- sorted.(S.getprop(ProjectName.Config.make_config(), "entity")),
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
                  read: opname == "load" and S.getprop(rs, "kind") == "raw" and S.getprop(rs, "binary") == true,
                  write: opname in writes and S.getprop(rb, "kind") == "raw" and S.getprop(rb, "binary") == true,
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

            %{read: Enum.filter(all, & &1.read), write: writes_once,
              multipart: Enum.filter(all, & &1.multipart), plugins: plugins}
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
                "past maxBuffer is refused in memory",
                "past maxBuffer with no declared length is refused as it arrives",
                "a digest that does not match fails closed",
                "a SHA-512 Content-Digest is verified",
                "requireDigest refuses a file with no digest",
                "read false refuses before any request",
                "progress reports the count, and once at the end",
                "a progress callback that raises, throws or exits is ignored"
              ] ++
                if("stream" in @plugins,
                  do: ["stream yields the file a chunk at a time", "stream fails on its last read when bytes are missing",
                    "pipe writes into a function and a Collectable"],
                  else: ["stream and pipe name the stream plugin"]) ++
                if("fs" in @plugins,
                  do: ["save writes the file whole, owner-only, and never over one", "save never writes through a link",
                    "a failed save leaves no partial file", "an undeclared length past maxBytes fails, and leaves no partial file",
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
                     "a file is sent again from its reopen"],
                   else: ["Binary.path names the fs plugin"]) ++
                 if("stream" in @plugins,
                   do: ["put streams a source once, and refuses it spent", "a stream reaches the transport as a write, with no reopen",
                     "a source that breaks mid-send fails the put with its own error", "a stream moves past maxBuffer"],
                   else: ["Binary.stream names the stream plugin"])

  @cases (for s <- @found.read, c <- @read_cases, do: {:read, c, s}) ++
           (for s <- @found.write, c <- @write_cases, do: {:write, c, s}) ++
           (for s <- @found.multipart, "fs" in @plugins or "stream" in @plugins,
              do: {:multipart, "a multipart body streams its file part", s})

  # An SDK built with every feature need not declare a binary slot: its tests
  # skip, and the binary lane, which requires the counted line, still fails.
  if @found.read == [] and @found.write == [] and @found.multipart == [] do
    @moduletag skip: "this SDK declares no binary slot"
    IO.puts("binary: skipped, this SDK declares no binary slot")
  end

  setup_all do
    {:ok, net} = Agent.start(fn -> %{fault: nil, name: "take.bin", arrivals: [], ran: 0, passed: 0} end)
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listen)
    spawn(fn -> accept(listen, net) end)

    on_exit(fn ->
      %{ran: ran, passed: passed} = Agent.get(net, & &1)
      IO.puts("binary: ran #{ran} case(s), #{ran - passed} failed")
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

  defp params(slot) do
    Enum.flat_map(slot.parts, fn part ->
      case Regex.run(~r/^\{(.+)\}$/, part) do
        [_, name] -> [{name, "p1"}]
        _ -> []
      end
    end)
  end

  defp select(slot), do: if(slot.action == nil, do: [], else: [{"$action", slot.action}])

  defp client(base, opts \\ [], sdkopts \\ []) do
    ProjectName.new(jmap([{"base", base} | sdkopts] ++ [{"feature", jmap([{"binary", jmap([{"active", true} | opts])}])}]))
  end

  defp handle(client, slot) do
    ent = apply(ProjectName, String.to_atom(slot.entity), [client, nil])
    mod = S.getprop(ent, "_module")
    mod.data_set(ent, jmap(params(slot)))
    mod.match_set(ent, jmap(params(slot)))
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

  defp tmpdir do
    dir = Path.join(System.tmp_dir!(), "binary-test-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower))
    File.mkdir_p!(dir)
    dir
  end

  defp file(url), do: for(i <- 0..(@size - 1), into: <<>>, do: <<rem(i * 7 + byte_size(url), 256)>>)

  defp arrivals(net), do: Agent.get(net, & &1.arrivals)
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

  defp run(:read, "past maxBuffer is refused in memory", slot, _net, base) do
    {_, _, h} = handle(client(base, [], [{"maxBuffer", 100}]), slot)
    assert refused(fn -> BinaryHandle.bytes(h) end).code == "binary_too_large"
  end

  defp run(:read, "past maxBuffer with no declared length is refused as it arrives", slot, net, base) do
    fault(net, "chunked")
    {_, _, h} = handle(client(base, [], [{"maxBuffer", 100}]), slot)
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

  defp run(:read, "requireDigest refuses a file with no digest", slot, net, base) do
    fault(net, "nodigest")
    {_, _, h} = handle(client(base, [{"requireDigest", true}]), slot)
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

  defp run(:read, "an undeclared length past maxBytes fails, and leaves no partial file", slot, net, base) do
    fault(net, "chunked")
    dir = tmpdir()
    {_, _, h} = handle(client(base, [{"maxBytes", 100}]), slot)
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
      # Listed by count: a runtime whose file names are latin1 lists the name re-encoded.
      assert length(File.ls!(dir)) == 1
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
      if has("fs") do
        path = Path.join(tmpdir(), "part.bin")
        File.write!(path, content)
        Binary.path(sdk, path, type: "application/octet-stream")
      else
        Binary.stream(sdk, [content], name: "part.bin")
      end

    ent = apply(ProjectName, String.to_atom(slot.entity), [sdk, nil])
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

  defp write("a source that breaks mid-send fails the put with its own error", slot, _net, base, _content) do
    sdk = client(base, [{"idle", 5000}, {"connect", 5000}])
    {_, _, h} = handle(sdk, slot)

    broken =
      Stream.map([1, 2], fn
        1 -> :binary.copy("x", 65536)
        2 -> raise "the source broke mid-send"
      end)

    err = refused(fn -> BinaryHandle.put(h, Binary.stream(sdk, broken)) end)
    assert err.msg =~ "the source broke mid-send", err.msg
  end

  defp write("a stream moves past maxBuffer", slot, net, base, _content) do
    sdk = client(base, [], [{"maxBuffer", 1024}])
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

    body =
      if headers["transfer-encoding"] == "chunked",
        do: read_chunked(rest, sock, ""),
        else: read_body(rest, sock, String.to_integer(Map.get(headers, "content-length", "0")))

    url = hd(String.split(path, "?"))

    state =
      Agent.get_and_update(net, fn st ->
        {st, %{st | arrivals: st.arrivals ++ [%{method: method, url: url, headers: headers, body: body}]}}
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
              for {ename, ent} <- sorted.(S.getprop(ProjectName.Config.make_config(), "entity")),
                  opname <- ["load", "update", "patch", "create"],
                  {_, point} <- ents.(S.getpath(ent, "op." <> opname <> ".points")),
                  way <- [cond do
                    opname == "load" and bin?.(S.getprop(point, "response")) -> :read
                    opname != "load" and bin?.(S.getprop(point, "body")) -> :write
                    true -> nil
                  end],
                  way != nil do
                action = S.getprop(S.getprop(point, "select"), "$action")

                %{entity: ename, way: way, action: action, slot: action || "",
                  params: for({_, p} <- ents.(S.getprop(point, "parts")), m <- [Regex.run(~r/^\{(.+)\}$/, to_string(p))],
                    m != nil, do: Enum.at(m, 1)),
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

            %{reads: reads, writes: writes, plugins: plugins}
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
                       if("stream" in @plugins, do: ["put of a stream is read back whole"], else: []),
                do: {c, s})

  if @found.reads == [] and @found.writes == [] do
    @moduletag skip: "this SDK declares no binary slot"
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

  for {name, slot} <- @cases do
    test "#{slot.entity}:#{slot.slot}: #{name}", %{tally: tally} do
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
    assert BinaryHandle.save(h, path) == ent
    assert File.read!(path) == seed(slot)
    File.rm_rf!(dir)
  end

  defp run("put is conditional, and read back", slot) do
    {_, _, _, h} = offline(slot.read)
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
    {_, _, _, h} = offline(slot.read)
    content = "digest " <> slot.slot
    BinaryHandle.put(h, Binary.bytes(content, type: slot.media), digest: "sha-256")
    assert BinaryHandle.bytes(h) == content
  end

  defp run("put of a stream is read back whole", slot) do
    {client, _, _, h} = offline(slot.read)
    BinaryHandle.put(h, Binary.stream(client, Stream.map(["two ", "chunks"], & &1), type: slot.media))
    assert BinaryHandle.bytes(h) == "two chunks"
  end

  # ---- helpers ----------------------------------------------------------------

  defp seed(slot), do: for(i <- 0..999, into: <<>>, do: <<rem(i * 13 + byte_size(slot.slot), 256)>>)

  # A test-mode client with the binary feature on, holding record p1 and the
  # slot's seed; another entity on the same client when one is given.
  defp offline(slot, client \\ nil, digest \\ nil, typed \\ true) do
    ids = Map.new(slot.params, &{&1, "p1"})
    content = if typed, do: %{"data" => seed(slot), "type" => slot.media}, else: %{"data" => seed(slot)}
    content = if digest, do: Map.put(content, "digest", digest), else: content
    key = if slot.slot == "", do: "$body", else: slot.slot

    client =
      client ||
        ProjectName.test(
          ProjectName.Helpers.deep(%{"entity" => %{slot.entity => %{"p1" => ids}},
            "binary" => %{slot.entity => %{"p1" => %{key => content}}}}),
          S.jm(["feature", S.jm(["binary", S.jm(["active", true])])]))

    ent = apply(ProjectName, String.to_atom(slot.entity), [client, nil])
    mod = S.getprop(ent, "_module")
    mod.data_set(ent, S.jm(Enum.flat_map(ids, fn {k, v} -> [k, v] end)))
    mod.match_set(ent, S.jm(Enum.flat_map(ids, fn {k, v} -> [k, v] end)))
    {client, ent, mod, if(slot.action == nil, do: mod.binary(ent), else: mod.binary(ent, slot.action))}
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
