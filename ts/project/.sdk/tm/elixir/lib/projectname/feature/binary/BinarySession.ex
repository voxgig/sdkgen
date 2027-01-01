# ProjectName SDK binary feature: an upload session's driver. send/4 is a
# loop over the entity's own operations, reading the offset and appending
# from it in chunks, each one run of the pipeline; the dialect's plugin says
# what goes on the wire. Nothing here names a plugin or opens a file.

defmodule ProjectName.BinarySession do
  alias Voxgig.Struct, as: S
  alias ProjectName.{BinarySource, Context, EntityBase, Origin, Transfer}
  alias ProjectName.Helpers, as: H
  alias ProjectName.Feature.Binary, as: Feature

  @plugins %{"tus" => "session-tus", "ietf" => "session-rufh"}

  @chunk 8_388_608

  @attempts 5

  @progress_interval 100

  @token "session"

  # The least a server may hold an append to while more than that is left.
  @append_floor 1024

  @digest ~r/^[A-Za-z0-9+\/]{43}=\z/

  defp whole?(n, min \\ 0), do: is_integer(n) and n >= min and n <= Transfer.safe()

  defp entctx(ent), do: S.getprop(ent, "_entctx")

  # A session entity, by the mark its generated module carries.
  def entity?(ent) do
    mod = if S.ismap(ent), do: S.getprop(ent, "_module")
    is_atom(mod) and mod != nil and function_exported?(mod, :binary_session, 0)
  end

  # What the SDK knows of one session: where the create said it is, and how
  # far it has gone. Kept on the entity instance, as a slot's info and token
  # are, so it lives exactly as long as the entity does.
  def state(ent), do: S.getprop(ent, "_binary_session") || %{}

  defp put_state(ent, changes), do: S.setprop(ent, "_binary_session", Map.merge(state(ent), Map.new(changes)))

  def driver(f, ent, def) do
    %{
      send: fn source, opts, ctrl -> send_source(f, ent, def, source, opts, ctrl) end,
      token: fn -> token(ent, def) end,
      resume: fn token -> resume(ent, def, token) end
    }
  end

  # The answer's headers, plain, for the driver that sent the request.
  def answer(transfer, headers) do
    session = if S.ismap(transfer), do: S.getprop(transfer, "session")

    if S.ismap(session) do
      plain = S.jm([])

      if S.ismap(headers) do
        Enum.each(ProjectName.Helpers.entries(headers), fn {k, v} ->
          S.setprop(plain, String.downcase(to_string(k)), to_string(v))
        end)
      end

      S.setprop(session, "answer", plain)
    end

    :ok
  end

  # A create of a session entity says where the session is.
  def done(ctx) do
    ent = S.getprop(ctx, "entity")
    result = S.getprop(ctx, "result")

    if S.getprop(S.getprop(ctx, "op"), "name") == "create" and entity?(ent) and S.ismap(result) and
         S.getprop(result, "ok") != false do
      url = to_string(S.getprop(S.getprop(ctx, "spec"), "url") || "")
      location = Transfer.header(S.getprop(result, "headers"), "location")

      try do
        from = URI.parse(url)

        if is_binary(from.host) do
          put_state(ent, origin: Origin.origin_of(url))

          if location != "" do
            at = to_string(URI.merge(from, location))
            put_state(ent, location: at)
            # The session keeps this URL, so its mask outlives the call that met it.
            if not Transfer.same_origin?(url, at), do: capability(ctx, %{"url" => at})
          end
        end
      rescue
        _ -> :ok
      end
    end

    :ok
  end

  # The URL is on an origin the entity's operations go to: the client's base, or
  # a server that one of them declares.
  defp own_origin?(ctx, ent, url) do
    entity = S.getprop(S.getprop(S.getprop(ctx, "config"), "entity"), S.getprop(ent, "_name"))

    origins =
      for {_, op} <- H.entries(S.getprop(entity, "op")),
          point <- H.elements(S.getprop(op, "points")),
          server <- H.elements(S.getprop(point, "servers")),
          do: elem(Origin.server_url(ctx, server), 0)

    Origin.api_origin?(ctx, url, S.jm(["origins", S.jt(origins)]))
  end

  # The API's own origin, or a host the hosts option names.
  defp reachable?(ctx, own, %URI{} = uri) do
    hosts = Transfer.hosts(ctx)
    host = String.downcase(to_string(uri.host))
    port = if uri.port == URI.default_port(to_string(uri.scheme)), do: "", else: ":" <> to_string(uri.port)
    own or host in hosts or (host <> port) in hosts
  end

  defp nested?(value), do: is_map(value) or is_list(value)

  def token(ent, def) do
    st = state(ent)
    record = Transfer.plain(EntityBase.data_get(ent)) || %{}

    # resume() takes no list and no map in a token's match.
    match =
      if(record["id"] == nil, do: %{}, else: %{"id" => record["id"]})
      |> Map.merge(Transfer.plain(EntityBase.match_get(ent)) || %{})
      |> Map.reject(fn {_name, value} -> nested?(value) end)

    size =
      cond do
        whole?(st[:size]) -> st[:size]
        whole?(record["size"]) -> record["size"]
        true -> nil
      end

    token =
      %{"binary$" => @token, "entity" => to_string(S.getprop(ent, "_name")), "dialect" => def["dialect"],
        "match" => match, "offset" => if(whole?(st[:offset]), do: st[:offset], else: 0)}
      |> put_if("size", size)
      |> put_if("url", st[:location])
      |> put_if("sha256", if(whole?(st[:offset]), do: st[:sha256]))
      |> put_if("refused", st[:refused])

    capability(entctx(ent), token)
    token
  end

  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)

  def resume(ent, def, token) do
    ctx = entctx(ent)
    invalid = fn why -> Context.make_error(ctx, "binary_resume_invalid", "The resume token " <> why <> ".") end
    t = Transfer.plain(token)
    t = if is_map(t), do: t, else: %{}
    match = t["match"]

    cond do
      t["binary$"] != @token ->
        raise invalid.("is not an upload session's")

      t["entity"] != to_string(S.getprop(ent, "_name")) or t["dialect"] != def["dialect"] ->
        raise invalid.("is for another entity or dialect")

      not is_map(match) or Enum.any?(Map.values(match), &nested?/1) ->
        raise invalid.("names no record")

      not whole?(t["offset"]) or (t["size"] != nil and not whole?(t["size"])) ->
        raise invalid.("holds no whole offset and size")

      t["size"] != nil and t["size"] < t["offset"] ->
        raise invalid.("holds an offset past its size")

      t["sha256"] != nil and not (is_binary(t["sha256"]) and Regex.match?(@digest, t["sha256"])) ->
        raise invalid.("holds a digest that is not a SHA-256 value")

      t["refused"] != nil ->
        raise invalid.("is of an upload that was refused: open a new one")

      true ->
        :ok
    end

    url = if t["url"] != nil, do: token_url(ctx, ent, t["url"], invalid)
    capability(ctx, t)

    mod = S.getprop(ent, "_module")
    next = EntityBase.make(ent)
    mod.match_set(next, ProjectName.Helpers.deep(match))
    mod.data_set(next, ProjectName.Helpers.deep(match))

    put_state(next, offset: t["offset"], size: t["size"], sha256: t["sha256"], location: url,
      origin: Origin.origin_of(url), resumed: true)

    next
  end

  defp token_url(ctx, ent, url, invalid) do
    uri = if is_binary(url), do: URI.parse(url)

    cond do
      uri == nil or uri.scheme not in ["http", "https"] or not is_binary(uri.host) or uri.host == "" ->
        raise invalid.("holds a session URL that is not http or https")

      uri.userinfo != nil ->
        raise invalid.("holds a session URL with credentials in it")

      not reachable?(ctx, own_origin?(ctx, ent, url), uri) ->
        raise invalid.("holds a session URL on an origin this client does not reach")

      true ->
        to_string(uri)
    end
  end

  defp capability(ctx, token) do
    if token["url"] != nil,
      do: Enum.each(Transfer.capability_forms(ctx, token["url"]), &ProjectName.Utility.clean_add(ctx, &1))

    Enum.each(Map.values(token["match"] || %{}), fn v ->
      if is_binary(v), do: ProjectName.Utility.clean_add(ctx, v)
    end)
  end

  defp gone(ctx, status) do
    status!(Context.make_error(ctx, "binary_session_expired", "The upload session is gone (HTTP " <>
      Integer.to_string(status) <> "): it expired or was abandoned; open a new one."), status)
  end

  defp unfit(ctx) do
    status!(Context.make_error(ctx, "binary_session_conflict", "The session answered an offset " <>
      "or a length that does not fit a safe integer."), 409)
  end

  defp conflict(ctx, why), do: status!(Context.make_error(ctx, "binary_session_conflict", "The session " <> why <> "."), 409)

  # The status a session error stands for, where ProjectName.Error.status/1
  # reads it.
  defp status!(err, status), do: %{err | result: S.jm(["status", status])}

  defp spent(ctx) do
    Context.make_error(ctx, "binary_source_spent", "A stream source is read once: an append that " <>
      "failed after its bytes left cannot be sent again. Send a source that can be read again " <>
      "(bytes or a file) to resume.")
  end

  defp status_of(%ProjectName.Error{} = e), do: ProjectName.Error.status(e)
  defp status_of(_), do: -1

  defp code_of(%ProjectName.Error{code: code}), do: to_string(code)
  defp code_of(_), do: ""

  def send_source(f, ent, def, source, opts, ctrl) do
    ctx = entctx(ent)
    name = @plugins[def["dialect"]]
    dialect = if name != nil, do: (S.getprop(f, "plugins") || %{})[name]

    if dialect == nil do
      raise Context.make_error(ctx, "binary_feature_inactive", "send() needs the binary feature's " <>
        (name || "session") <> " plugin, which this SDK does not have active.")
    end

    if S.getprop(S.getprop(f, "options"), "write") == false, do: raise(Feature.denied(ctx, "write"))

    origins(ctx, state(ent))

    src =
      cond do
        is_struct(source, BinarySource) -> source
        is_binary(source) -> ProjectName.Binary.bytes(source)
        true -> nil
      end

    if src == nil do
      raise Context.make_error(ctx, "binary_source_refused", "send() takes bytes, a string or a " <>
        "source built by ProjectName.Binary.")
    end

    {:ok, cursor} = Agent.start(fn -> %{src: src, reader: nil, pending: "", at: 0, failed: false, prefix: nil} end)

    try do
      run(f, ent, def, dialect, cursor, Transfer.call_options(opts), ctrl)
    after
      release(cursor)
    end
  end

  # A session URL is a capability and no request follows it. One on another
  # origin refuses the session unless the hosts option names its host.
  defp origins(ctx, st) do
    if st[:location] != nil and
         not reachable?(ctx, Transfer.same_origin?(st[:origin], st[:location]), URI.parse(st[:location])) do
      raise Context.make_error(ctx, "binary_redirect_refused", "The upload session is on another origin, " <>
        "which no append reaches unless the binary feature's hosts option names it.")
    end
  end

  defp run(f, ent, def, dialect, cursor, opts, ctrl) do
    ctx = entctx(ent)
    sopts = S.getprop(S.getprop(f, "options"), "session")
    attempts = Transfer.numeric_option(S.getprop(sopts, "attempts"), @attempts, 1)
    chunk = Transfer.numeric_option(opts["chunk"], Transfer.numeric_option(S.getprop(sopts, "chunk"), @chunk, 1), 1)
    signals = Map.has_key?(dialect, :complete_of)
    src = Agent.get(cursor, & &1.src)
    st = state(ent)

    if st[:refused] != nil do
      raise conflict(ctx, "ended with HTTP #{st[:refused]} and takes no more bytes: open a new one")
    end

    s = %{ctx: ctx, ent: ent, def: def, dialect: dialect, cursor: cursor, ctrl: bare(ctrl), signals: signals,
      progress: Feature.ctrl_get(ctrl, "progress"), signal: Feature.ctrl_get(ctrl, "signal"), attempts: attempts,
      attempt: 1, last: nil, size: nil, offset: 0}

    first = read_offset(s)
    known = Enum.filter([opts["size"], BinarySource.size(src), st[:size], first.size], &whole?/1)

    if known == [] do
      raise Context.make_error(ctx, "binary_source_refused", "send() needs the size of what it sends: give " <>
        "a source that knows it, or the size option.")
    end

    size = hd(known)

    if Enum.any?(known, &(&1 != size)) do
      raise if(st[:resumed] == true,
        do: Context.make_error(ctx, "binary_resume_invalid", "The source is not the file the session holds: " <>
          "their sizes differ."),
        else: Context.make_error(ctx, "binary_source_refused", "The source's size, the size option and the " <>
          "session's size do not agree."))
    end

    if size < first.offset, do: raise(conflict(ctx, "answered an offset past the size of the upload"))

    chunk =
      cond do
        first.limit == nil ->
          chunk

        first.limit < @append_floor and first.limit < size - first.offset ->
          raise conflict(ctx, "limits an append to #{first.limit} bytes, below the least this SDK sends " <>
            "(#{@append_floor})")

        true ->
          min(chunk, first.limit)
      end

    put_state(ent, size: size)
    verify(s, first.offset)
    check_empty(s)

    s =
      Map.merge(s, %{size: size, chunk: chunk, offset: first.offset, acked: first.offset, sent: first.offset,
        failures: 0, rewinds: 0, complete: false})

    report(loop(judge(s, first.complete)), true)
    ent
  end

  # The caller's control for one run of an operation: what send/4 reports is
  # its own.
  defp bare(ctrl) do
    pairs =
      cond do
        S.ismap(ctrl) -> ProjectName.Helpers.entries(ctrl)
        is_list(ctrl) or (is_map(ctrl) and not is_struct(ctrl)) -> Enum.map(ctrl, fn {k, v} -> {to_string(k), v} end)
        true -> []
      end

    Map.new(Enum.reject(pairs, fn {k, _} -> k == "progress" end))
  end

  defp report(s, final \\ false) do
    now = System.monotonic_time(:millisecond)

    if is_function(s.progress, 1) and (final or s.last == nil or now - s.last >= @progress_interval) do
      # A report to the caller never changes the upload it reports on.
      try do
        s.progress.(%{"slot" => "", "direction" => "write", "count" => s.offset, "total" => s.size,
          "attempt" => s.attempt, "restarted" => s.attempt > 1})
      rescue
        _ -> :ok
      catch
        _, _ -> :ok
      end

      %{s | last: now}
    else
      s
    end
  end

  defp loop(%{complete: true} = s), do: s

  defp loop(s) do
    length = min(s.chunk, s.size - s.offset)
    final = s.offset + length == s.size
    s = %{s | sent: max(s.sent, s.offset + length)}
    t = transfer(s.dialect, "append", s.dialect.append_headers.(s.offset, length, final))
    err = append(s, t, length)
    answer = answer_of(t)
    confirms = if s.signals, do: s.dialect.complete_of.(answer)
    if err == nil, do: answered(s, answer, confirms, s.offset + length, final), else: failed(s, err, confirms)
  end

  # The server's word completes an upload at its last byte, and refuses one before it.
  defp judge(s, said) do
    if said == true and s.offset < s.size do
      raise conflict(s.ctx, "marked the upload complete before its last byte")
    end

    %{s | complete: s.offset == s.size and (not s.signals or said == true)}
  end

  defp failed(s, err, confirms) do
    status = status_of(err)

    cond do
      code_of(err) == "request_aborted" or ProjectName.Feature.cancelled?(s.signal) ->
        raise err

      # The upload is whole, and what it was for refused it: no append changes that.
      status >= 400 and confirms == true ->
        put_state(s.ent, refused: status)
        raise err

      status in [404, 410] ->
        raise gone(s.ctx, status)

      not Agent.get(s.cursor, & &1.src.replayable) ->
        Agent.update(s.cursor, &%{&1 | failed: true})
        raise if(code_of(err) == "binary_source_spent", do: err, else: spent(s.ctx))

      true ->
        s = %{s | failures: s.failures + 1, attempt: s.attempt + 1}
        if s.attempts <= s.failures, do: raise(err)
        loop(reread(s))
    end
  end

  defp answered(s, answer, confirms, until, final) do
    told = s.dialect.offset_of.(answer)
    # An answer that says only whether the upload is complete took the whole append.
    moved = if told == nil and not final and confirms != nil, do: until, else: told

    cond do
      moved == nil and not (s.signals and final) ->
        raise conflict(s.ctx, "answered an append without the offset it reached")

      moved == nil and confirms != true ->
        s = reread(s)
        if not s.complete, do: raise(conflict(s.ctx, "did not confirm the upload complete"))
        s

      true ->
        was = s.offset
        s = settle_at(stated(s, moved || s.size))
        s = if confirms == true, do: judge(s, true), else: s

        cond do
          final and s.offset == s.size ->
            if not s.signals or confirms != false do
              loop(report(%{s | complete: true}))
            else
              s = reread(s)
              if not s.complete, do: raise(conflict(s.ctx, "did not confirm the upload complete"))
              loop(report(s))
            end

          s.offset <= was ->
            s = %{s | failures: s.failures + 1, attempt: s.attempt + 1}

            if s.attempts <= s.failures do
              raise conflict(s.ctx, "took no bytes of an append, more often than the attempts option allows")
            end

            loop(s)

          true ->
            loop(report(%{s | failures: 0}))
        end
    end
  end

  # An offset the server states: whole, within what was sent and the size;
  # one behind what it acknowledged is a rewind, which no later success
  # forgives. The offset, with the state that judged it.
  defp stated(s, :unfit), do: raise(unfit(s.ctx))

  defp stated(s, told) do
    if not whole?(told) or s.size < told or max(s.sent, s.acked) < told do
      raise conflict(s.ctx, "answered an offset past the bytes sent or the size of the upload")
    end

    s = if told < s.acked, do: %{s | rewinds: s.rewinds + 1}, else: s

    if s.rewinds >= s.attempts and told < s.acked do
      raise conflict(s.ctx, "moved its offset back behind bytes it had acknowledged, more often than " <>
        "the attempts option allows")
    end

    {told, %{s | acked: max(s.acked, told)}}
  end

  defp settle_at({at, s}) do
    sha = if settle(s.ctx, s.cursor, at), do: digest(s.cursor)
    if sha == nil, do: Agent.update(s.cursor, &%{&1 | prefix: nil})
    put_state(s.ent, offset: at, sha256: sha)
    %{s | offset: at}
  end

  defp reread(s) do
    read = read_offset(s)
    judge(settle_at(stated(s, read.offset)), read.complete)
  end

  # A source that can be read from its start must begin with the bytes the
  # session already holds, as far as a digest of them was kept.
  defp verify(s, offset) do
    st = state(s.ent)
    Agent.update(s.cursor, &%{&1 | prefix: prefix(:crypto.hash_init(:sha256), 0)})

    if st[:sha256] != nil and whole?(st[:offset]) and Agent.get(s.cursor, & &1.src.replayable) do
      if not settle(s.ctx, s.cursor, st[:offset]) or st[:sha256] != digest(s.cursor) do
        raise Context.make_error(s.ctx, "binary_resume_invalid", "The source is not the file the session " <>
          "holds: its first #{st[:offset]} bytes differ.")
      end
    end

    settle_at({offset, s})
  end

  # No append reads a source that declares no bytes: what it gives is seen here.
  defp check_empty(s) do
    src = Agent.get(s.cursor, & &1.src)

    if BinarySource.size(src) == 0 do
      body = ProjectName.BodyPlan.open(ProjectName.BodyPlan.new([src], nil), s.ctx)
      failure = Transfer.read_out(s.ctx, body, s.signal, 0)
      if failure != nil, do: raise(failure)
      if not src.replayable, do: Agent.update(s.cursor, &%{&1 | reader: :done})
    end
  end

  # ---- the offset read and the append --------------------------------------

  defp transfer(dialect, phase, headers) do
    S.jm(["slot", "", "direction", "write", "count", 0, "attempt", 0, "owner", "binary",
      "session", S.jm(["dialect", dialect.dialect, "phase", phase, "headers", headers])])
  end

  defp answer_of(t), do: S.getprop(S.getprop(t, "session"), "answer") || S.jm([])

  # One run of the entity's operation; an error the caller asked to be given
  # rather than raised is raised here.
  defp call(s, op, arg, t) do
    out = Transfer.run_op(%{entity: s.ent, op: op}, arg, s.ctrl, t)
    if is_struct(out, ProjectName.Error), do: raise(out)
    out
  end

  defp read_offset(s) do
    t = transfer(s.dialect, "offset", s.dialect.offset_headers.())

    try do
      call(s, s.def["offset"], S.jm([]), t)
    rescue
      e in ProjectName.Error ->
        status = status_of(e)
        if status in [404, 410], do: raise(gone(s.ctx, status)), else: reraise(e, __STACKTRACE__)
    end

    answer = answer_of(t)
    record = Transfer.plain(EntityBase.data_get(s.ent)) || %{}
    told = s.dialect.offset_of.(answer)
    stated = s.dialect.size_of.(answer)
    if told == :unfit or stated == :unfit, do: raise(unfit(s.ctx))

    %{
      offset: told || if(whole?(record["offset"]), do: record["offset"], else: 0),
      size: stated || if(whole?(record["size"]), do: record["size"]),
      limit: if(Map.has_key?(s.dialect, :limit_of), do: s.dialect.limit_of.(answer)),
      complete: if(s.signals, do: s.dialect.complete_of.(answer))
    }
  end

  # The error the append ended with, or nil; what it was answered is on `t`.
  defp append(s, t, length) do
    src = Agent.get(s.cursor, & &1.src)
    S.setprop(t, "total", length)

    body = %BinarySource{kind: "slice", size: length, type: src.type, replayable: src.replayable,
      open: fn ctx, _from -> read(s.cursor, ctx, s.offset, length) end}

    try do
      call(s, s.def["append"], S.jm(["$body", body]), t)
      nil
    rescue
      e -> e
    end
  end

  # ---- the source, from an offset ------------------------------------------

  # One append's share of the source. One that can be read again opens there
  # afresh; a stream is read once, by every slice in turn, in the cursor's
  # own process, and is spent the moment a slice it fed fails.
  defp read(cursor, ctx, start, length) do
    src = Agent.get(cursor, & &1.src)

    if src.replayable do
      Stream.resource(
        fn -> {{:start, BinarySource.open_at(src, ctx, start)}, start, length} end,
        fn
          {cur, at, 0} ->
            {:halt, {cur, at, 0}}

          {cur, at, left} ->
            case pull(cur) do
              {:chunk, chunk, cur} ->
                part = cut(chunk, left)
                Agent.update(cursor, fn st -> %{st | prefix: feed(st.prefix, at, part)} end)
                {[part], {cur, at + byte_size(part), left - byte_size(part)}}

              {:failed, e} ->
                raise e

              :done ->
                raise ended(ctx, left)
            end
        end,
        fn {cur, _, _} -> let_go(cur) end
      )
    else
      Stream.resource(
        fn ->
          case Agent.get_and_update(cursor, &opened(&1, ctx, start), :infinity) do
            :ok -> length
            :spent -> raise spent(ctx)
          end
        end,
        fn
          0 ->
            {:halt, 0}

          left ->
            case Agent.get_and_update(cursor, &take(&1, left), :infinity) do
              {:chunk, part} -> {[part], left - byte_size(part)}
              {:failed, e} -> raise e
              :done -> raise ended(ctx, left)
            end
        end,
        fn _ -> :ok end
      )
    end
  end

  defp ended(ctx, left) do
    Context.make_error(ctx, "binary_source_refused", "The source ended #{left} bytes before the size the " <>
      "session was given.")
  end

  defp cut(chunk, left) when byte_size(chunk) > left, do: binary_part(chunk, 0, left)
  defp cut(chunk, _left), do: chunk

  defp opened(st, ctx, start) do
    st = if st.reader == nil, do: %{st | reader: {:start, BinarySource.open_at(st.src, ctx, start)}, at: start}, else: st
    if st.failed or start != st.at, do: {:spent, st}, else: {:ok, st}
  end

  defp take(%{pending: pending} = st, left) when pending != "" do
    part = cut(pending, left)
    rest = binary_part(pending, byte_size(part), byte_size(pending) - byte_size(part))
    {{:chunk, part}, %{st | pending: rest, at: st.at + byte_size(part), prefix: feed(st.prefix, st.at, part)}}
  end

  defp take(st, left) do
    case pull(st.reader) do
      {:chunk, chunk, cur} -> take(%{st | reader: cur, pending: chunk}, left)
      :done -> {:done, %{st | reader: :done}}
      {:failed, e} -> {{:failed, e}, %{st | reader: :done}}
    end
  end

  # One chunk of a reduction held by hand, so the rest stays for the next
  # slice.
  defp pull(:done), do: :done

  defp pull(cur) do
    step =
      case cur do
        {:start, enum} -> Enumerable.reduce(enum, {:cont, nil}, fn x, _ -> {:suspend, x} end)
        {:cont, k} -> k.({:cont, nil})
      end

    case step do
      {:suspended, chunk, k} -> {:chunk, IO.iodata_to_binary(chunk), {:cont, k}}
      _ -> :done
    end
  rescue
    e -> {:failed, e}
  catch
    kind, value -> {:failed, %RuntimeError{message: "source #{kind}: #{inspect(value)}"}}
  end

  defp let_go({:cont, k}) do
    k.({:halt, nil})
    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  defp let_go(_), do: :ok

  # The caller's source is let go on every exit: a stream's reduction halted
  # where it was read, one never read marked spent.
  defp release(cursor) do
    src =
      Agent.get_and_update(cursor, fn st ->
        let_go(st.reader)
        {st.src, %{st | reader: :done, failed: true}}
      end, :infinity)

    BinarySource.release(src)
    Agent.stop(cursor)
  catch
    :exit, _ -> :ok
  end

  # ---- a running SHA-256 of the source from its start -----------------------

  # `base` holds the bytes the server has acknowledged, to `at`; `run` those
  # read in order beyond them, to `run_at`. A hash state is immutable, so
  # each is one hash_final from its digest.
  defp prefix(hash, at), do: %{base: hash, run: hash, at: at, run_at: at}

  defp feed(nil, _at, _chunk), do: nil

  defp feed(p, at, chunk) do
    if at <= p.run_at and p.run_at < at + byte_size(chunk) do
      skip = p.run_at - at
      %{p | run: :crypto.hash_update(p.run, binary_part(chunk, skip, byte_size(chunk) - skip)), run_at: at + byte_size(chunk)}
    else
      p
    end
  end

  # The digest moves to a stated offset; false when the bytes up to it
  # cannot be read again.
  defp settle(ctx, cursor, offset) do
    %{prefix: p, src: src} = Agent.get(cursor, & &1)

    p =
      cond do
        p == nil -> nil
        offset == p.run_at -> p
        not src.replayable -> nil
        true -> reread_prefix(ctx, src, p, offset)
      end

    if p == nil or offset != p.run_at do
      false
    else
      Agent.update(cursor, &%{&1 | prefix: %{p | base: p.run, at: offset}})
      true
    end
  end

  defp reread_prefix(ctx, src, p, offset) do
    from = if offset < p.at, do: 0, else: p.at
    run = if from == 0, do: :crypto.hash_init(:sha256), else: p.base

    {run, run_at} =
      Enum.reduce_while(BinarySource.open_at(src, ctx, from), {run, from}, fn chunk, {h, at} ->
        part = cut(chunk, max(0, offset - at))
        at = at + byte_size(part)
        acc = {:crypto.hash_update(h, part), at}
        if at >= offset, do: {:halt, acc}, else: {:cont, acc}
      end)

    %{p | run: run, run_at: run_at}
  end

  defp digest(cursor) do
    case Agent.get(cursor, & &1.prefix) do
      nil -> nil
      p -> Base.encode64(:crypto.hash_final(p.base))
    end
  end
end
