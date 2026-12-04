# ProjectName SDK binary feature
#
# Moves an entity's bytes through its binary handle: ranges, conditional
# requests, verified downloads into memory or a plugin's sink, uploads from
# any source, progress and cancellation. Each call is one run of the
# entity's own operation. The plugins (stream, fs, digest) are read from the
# config's feature-plugins table; nothing here names one.

defmodule ProjectName.Feature.Binary do
  alias Voxgig.Struct, as: S
  alias ProjectName.Feature, as: F
  alias ProjectName.{BinaryFeature, BinarySource, Context}

  @progress_interval 100

  @digests ["sha-512", "sha-256"]

  def new do
    f = F.base("binary", "0.1.0")
    S.setprop(f, "plugins", %{})
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    F.install(f, "PreRequest", fn ctx -> pre_request(f, ctx) end)
    F.install(f, "PreDone", fn ctx -> pre_done(f, ctx) end)
    F.install(f, "source", fn kind -> source(f, kind) end)
    F.install(f, "info", fn ent, slot -> Map.get(S.getprop(ent, "_binary_info") || %{}, slot) end)
    F.install(f, "token", fn ent, slot -> Map.get(S.getprop(ent, "_binary_token") || %{}, slot) end)
    F.install(f, "bytes", fn c, opts, ctrl -> bytes(f, c, opts, ctrl) end)
    F.install(f, "stream", fn c, opts, ctrl -> stream(f, c, opts, ctrl) end)
    F.install(f, "pipe", fn c, sink, opts, ctrl -> pipe(f, c, sink, opts, ctrl) end)
    F.install(f, "save", fn c, path, opts, ctrl -> save(f, c, path, opts, ctrl) end)
    F.install(f, "save_into", fn c, dir, opts, ctrl -> save_into(f, c, dir, opts, ctrl) end)
    F.install(f, "put", fn c, src, opts, ctrl -> put(f, c, src, opts, ctrl) end)
    F.install(f, "session", fn ent, def -> ProjectName.BinarySession.driver(f, ent, def) end)
    f
  end

  def init(f, ctx, options) do
    active = F.init_common(f, ctx, options)
    Code.ensure_loaded(ProjectName.Config)

    defs =
      if function_exported?(ProjectName.Config, :feature_plugins, 1),
        do: apply(ProjectName.Config, :feature_plugins, ["binary"]),
        else: []

    S.setprop(f, "plugins", Map.new(defs, &{&1.name, &1}))
    if active, do: S.setprop(S.getprop(ctx, "client"), "_binary", f)
    nil
  end

  # A source constructor of an active plugin, for the client's Binary.
  defp source(f, kind) do
    plugins = S.getprop(f, "plugins")

    case kind do
      "stream" -> plugins["stream"] && plugins["stream"].source
      "path" -> plugins["fs"] && plugins["fs"].source
      _ -> nil
    end
  end

  defp option(f, name), do: S.getprop(S.getprop(f, "options"), name)

  # A plain operation that moves bytes is held to the switches too; a
  # transfer of this feature's also gets its headers.
  defp pre_request(f, ctx) do
    transfer = S.getprop(ctx, "transfer")
    way = moves(ctx)

    cond do
      way != nil and option(f, way) == false ->
        S.setprop(S.getprop(ctx, "out"), "request", denied(ctx, way))

      not S.ismap(transfer) or S.getprop(transfer, "owner") != "binary" or S.getprop(ctx, "spec") == nil ->
        nil

      true ->
        headers = S.getprop(S.getprop(ctx, "spec"), "headers")
        set = fn name, value -> set_header(headers, name, value) end

        session = S.getprop(transfer, "session")
        if S.ismap(session), do: Enum.each(ProjectName.Transfer.plain(S.getprop(session, "headers")) || %{}, fn {k, v} -> set.(k, v) end)

        if S.getprop(transfer, "direction") == "read" do
          range = S.getprop(transfer, "range")
          if range != nil, do: set.("range", BinaryFeature.range_header(range))
          if S.getprop(transfer, "ifRange") != nil, do: set.("if-range", S.getprop(transfer, "ifRange"))
          if option(f, "identity") != false, do: set.("accept-encoding", "identity")
        else
          digest = S.getprop(transfer, "reprDigest")
          if digest != nil, do: set.("repr-digest", digest)
        end

        if S.getprop(transfer, "ifMatch") != nil, do: set.("if-match", S.getprop(transfer, "ifMatch"))
        if S.getprop(transfer, "ifNoneMatch") != nil, do: set.("if-none-match", S.getprop(transfer, "ifNoneMatch"))
        nil
    end
  end

  defp set_header(headers, name, value) do
    Enum.each(ProjectName.Helpers.entries(headers), fn {k, _} ->
      if String.downcase(to_string(k)) == name, do: S.delprop(headers, k)
    end)

    S.setprop(headers, name, to_string(value))
  end

  # What an upload's answer says of the stored version.
  defp pre_done(_f, ctx) do
    transfer = S.getprop(ctx, "transfer")
    ProjectName.BinarySession.answer(transfer, S.getprop(S.getprop(ctx, "result"), "headers"))
    ProjectName.BinarySession.done(ctx)

    if S.ismap(transfer) and S.getprop(transfer, "owner") == "binary" and
         S.getprop(transfer, "direction") == "write" do
      sent(transfer)
      result = S.getprop(ctx, "result")
      status = S.getprop(result, "status")
      etag = BinaryFeature.header(S.getprop(result, "headers"), "etag")
      info = %{"status" => status, "size" => S.getprop(transfer, "count")}
      info = if etag != "", do: Map.put(info, "etag", etag), else: info
      S.setprop(transfer, "status", status)
      S.setprop(transfer, "info", info)
    end

    nil
  end

  # A body from memory moved whole in one attempt.
  defp sent(t) do
    if S.getprop(t, "attempt") == 0 do
      S.setprop(t, "attempt", 1)
      S.setprop(t, "count", S.getprop(t, "total") || 0)
    end
  end

  defp moves(ctx) do
    point = S.getprop(ctx, "point")
    res = S.getprop(point, "response")
    body = S.getprop(point, "body")

    cond do
      S.getprop(res, "kind") == "raw" and S.getprop(res, "binary") == true and
          S.ismap(S.getprop(ctx, "transfer")) ->
        "read"

      (S.getprop(body, "kind") == "raw" and S.getprop(body, "binary") == true) or
          map_size(S.getprop(ctx, "sources") || %{}) > 0 ->
        "write"

      true ->
        nil
    end
  end

  def denied(ctx, way) do
    Context.make_error(ctx, "binary_denied", "This SDK's binary feature is set not to " <>
      if(way == "read", do: "download", else: "upload") <> " bytes (option " <> way <> ": false).")
  end

  defp entctx(c), do: S.getprop(c.entity, "_entctx")

  defp allowed(f, c) do
    if option(f, c.direction) == false, do: raise(denied(entctx(c), c.direction))
  end

  defp plugin(f, c, name, what) do
    case (S.getprop(f, "plugins") || %{})[name] do
      nil ->
        raise Context.make_error(entctx(c), "binary_feature_inactive", what <> " needs the binary " <>
          "feature's " <> name <> " plugin, which this SDK does not have active.")

      p ->
        p
    end
  end

  def ctrl_get(ctrl, key) do
    cond do
      S.ismap(ctrl) -> S.getprop(ctrl, key)
      is_list(ctrl) -> Keyword.get(ctrl, String.to_atom(key))
      is_map(ctrl) -> Map.get(ctrl, key, Map.get(ctrl, String.to_atom(key)))
      true -> nil
    end
  end

  defp transfer(c, opts, ctrl) do
    t = S.jm(["slot", c.slot, "direction", c.direction, "count", 0, "attempt", 0, "owner", "binary"])
    if is_binary(opts["ifMatch"]), do: S.setprop(t, "ifMatch", opts["ifMatch"])
    if is_binary(opts["ifNoneMatch"]), do: S.setprop(t, "ifNoneMatch", opts["ifNoneMatch"])
    progress = ctrl_get(ctrl, "progress")

    S.setprop(t, "tick", fn final ->
      now = System.monotonic_time(:millisecond)
      last = S.getprop(t, "last")

      if is_function(progress, 1) and (final or last == nil or now - last >= @progress_interval) do
        S.setprop(t, "last", now)
        attempt = S.getprop(t, "attempt")

        # A report to the caller never changes the transfer it reports on.
        try do
          progress.(%{
            "slot" => S.getprop(t, "slot"),
            "direction" => S.getprop(t, "direction"),
            "count" => S.getprop(t, "count"),
            "total" => S.getprop(t, "total"),
            "attempt" => attempt,
            "restarted" => if(is_boolean(S.getprop(t, "restarted")), do: S.getprop(t, "restarted"), else: attempt > 1)
          })
        rescue
          _ -> :ok
        catch
          _, _ -> :ok
        end
      end

      :ok
    end)

    t
  end

  defp read(f, c, opts, ctrl, sink, mode, resuming \\ nil) do
    allowed(f, c)
    range = opts["range"]

    if range != nil and not BinaryFeature.valid_range?(range) do
      raise Context.make_error(entctx(c), "binary_range_invalid", "A range is [start: s, length: n] " <>
        "or [last: n], in whole bytes, with length and last at least 1.")
    end

    t = transfer(c, opts, ctrl)
    if mode == "defer", do: S.setprop(t, "streamed", true)
    if range != nil, do: S.setprop(t, "range", range)
    S.setprop(t, "acceptWhole", opts["acceptWhole"] == true)
    S.setprop(t, "keepPartial", opts["keepPartial"] == true)

    if resuming != nil do
      S.setprop(t, "ifRange", resuming["etag"])
      S.setprop(t, "resumeFrom", resuming)
    end

    call = %{entity: c.entity, name: to_string(S.getprop(c.entity, "_name")), match: match(c), slot: c.slot}

    S.setprop(t, "receive", fn ctx, response ->
      BinaryFeature.receive_body(f, ctx, response, t, sink, mode, call)
    end)

    ProjectName.Transfer.run_op(c, c.select, ctrl, t)
    if mode != "defer", do: finish(f, c, t)
    t
  end

  # The record is written before the last report, which then sees it.
  defp finish(f, c, t) do
    record(f, c, t)
    S.getprop(t, "tick").(true)
  end

  # A slot's last info is kept on the entity, so it lives exactly as long as
  # the entity does; a transfer record is known by its owner mark, and kept
  # by nothing once the call returns.
  defp record(_f, c, t) do
    info = S.getprop(t, "info")
    if info != nil, do: S.setprop(c.entity, "_binary_info", Map.put(S.getprop(c.entity, "_binary_info") || %{}, c.slot, info))
  end

  defp memory_sink(_ctx, t) do
    %{
      state: [],
      write: fn acc, chunk -> [acc, chunk] end,
      commit: fn acc -> S.setprop(t, "bytes", IO.iodata_to_binary(acc)) end,
      abort: fn _ -> :ok end
    }
  end

  defp bytes(f, c, opts, ctrl) do
    t = read(f, c, opts, ctrl, &memory_sink/2, "memory")
    S.getprop(t, "bytes") || ""
  end

  defp stream(f, c, opts, ctrl) do
    p = plugin(f, c, "stream", "stream()")
    t = read(f, c, opts, ctrl, nil, "defer")
    record(f, c, t)
    p.readable.(S.getprop(t, "chunks"), t, fn err -> prefixed(c, err) end)
  end

  # A failure while the caller reads a stream, given the SDK's prefix once.
  defp prefixed(c, %ProjectName.Error{} = err) do
    prefix = "ProjectNameSDK: " <> c.op <> ": "
    if String.starts_with?(to_string(err.msg), "ProjectNameSDK: "), do: err, else: %{err | msg: prefix <> to_string(err.msg)}
  end

  defp prefixed(_c, err), do: err

  defp pipe(f, c, sink, opts, ctrl) do
    p = plugin(f, c, "stream", "pipe()")
    target = p.sink.(entctx(c), sink)
    read(f, c, opts, ctrl, fn _ctx, _t -> target end, "sink")
    c.entity
  end

  defp save(f, c, path, opts, ctrl) do
    p = plugin(f, c, "fs", "save()")
    allowed(f, c)
    token = resume_from(f, c, opts)
    file = p.target.(entctx(c), path, opts)
    kept = if token != nil, do: p.resume_part.(entctx(c), file, token)

    try do
      if token == nil do
        read(f, c, opts, ctrl, fn ctx, _t -> p.sink.(ctx, file, opts, nil) end, "sink")
      else
        # The rest of the file from the token's offset, taken whole only to restart.
        ranged = Map.merge(opts, %{"range" => %{"start" => token["offset"], "length" => token["size"] - token["offset"]},
          "acceptWhole" => true})
        read(f, c, ranged, ctrl, fn ctx, _t -> p.sink.(ctx, file, opts, kept) end, "sink", token)
      end
    after
      if kept != nil, do: kept.close.()
    end

    c.entity
  end

  # A save asked to continue a kept partial: its token checked against this
  # call before anything else.
  defp resume_from(f, c, opts) do
    if opts["resume"] != nil do
      p = plugin(f, c, "resume", "save() with a resume token")
      p.check.(entctx(c), opts["resume"], %{entity: to_string(S.getprop(c.entity, "_name")), match: match(c), slot: c.slot})
    end
  end

  defp match(c), do: ProjectName.Transfer.plain(S.getprop(c.entity, "_match") || S.jm([]))

  # A slot's resume token is kept on the entity, as its info is, and a call
  # forgets it only when it is that call's own partial.
  def keep_token(entity, slot, token),
    do: S.setprop(entity, "_binary_token", Map.put(S.getprop(entity, "_binary_token") || %{}, slot, token))

  def drop_token(entity, slot, part) do
    tokens = S.getprop(entity, "_binary_token") || %{}
    if Map.get(tokens, slot)["part"] == part, do: S.setprop(entity, "_binary_token", Map.delete(tokens, slot))
    :ok
  end

  defp save_into(f, c, dir, opts, ctrl) do
    p = plugin(f, c, "fs", "save_into()")
    allowed(f, c)

    if opts["resume"] != nil do
      raise Context.make_error(entctx(c), "binary_resume_invalid", "save_into() takes no resume " <>
        "token: resume with save() and the path the partial belongs to.")
    end

    into = p.directory.(entctx(c), dir)

    read(f, c, opts, ctrl, fn ctx, t ->
      given = S.getprop(t, "info")["name"]
      name = given || BinaryFeature.safe_name(opts["name"])

      if name == nil do
        raise Context.make_error(ctx, "binary_path_refused", "The server gave no usable file name, " <>
          "and save_into() was given none in its name option.")
      end

      # A name the server gives never replaces a file.
      opts = if given != nil, do: Map.put(opts, "overwrite", false), else: opts

      file =
        try do
          p.target.(ctx, p.inside.(ctx, into, name), opts)
        rescue
          e in ProjectName.Error ->
            if given != nil and e.code == "binary_exists" do
              reraise Context.make_error(ctx, "binary_exists", "The server named the file \"" <> name <>
                "\", and a file of that name exists: a name the server gives never replaces a file."), __STACKTRACE__
            else
              reraise e, __STACKTRACE__
            end
        end

      p.sink.(ctx, file, opts, nil)
    end, "sink")

    c.entity
  end

  defp put(f, c, source, opts, ctrl) do
    allowed(f, c)
    t = transfer(c, opts, ctrl)

    S.setprop(t, "total", cond do
      is_struct(source, BinarySource) -> BinarySource.size(source)
      is_binary(source) -> byte_size(source)
      true -> nil
    end)

    if opts["digest"] != nil, do: S.setprop(t, "reprDigest", upload_digest(f, c, source, opts["digest"]))

    reqdata = S.clone(c.select)
    S.setprop(reqdata, "$body", source)
    ProjectName.Transfer.run_op(c, reqdata, ctrl, t)
    sent(t)
    finish(f, c, t)
    c.entity
  end

  defp upload_digest(f, c, source, algorithm) do
    p = plugin(f, c, "digest", "put() with a digest")
    ctx = entctx(c)

    if algorithm not in @digests do
      raise Context.make_error(ctx, "binary_source_refused", "A digest is sha-256 or sha-512.")
    end

    src =
      cond do
        is_struct(source, BinarySource) -> source
        is_binary(source) -> ProjectName.Binary.bytes(source)
        true -> nil
      end

    if src == nil or not src.replayable do
      raise Context.make_error(ctx, "binary_source_refused", "A digest is sent only for a source that " <>
        "can be read twice: bytes or a file.")
    end

    h = Enum.reduce(BinarySource.open(src, ctx), p.hasher.(algorithm), fn chunk, h -> h.update.(h, chunk) end)
    algorithm <> "=:" <> h.final.(h) <> ":"
  end
end
