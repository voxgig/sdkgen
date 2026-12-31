# ProjectName SDK test feature
#
# In-memory mock transport for offline tests. Installs a fetcher that
# resolves ops against a per-entity data store (from options.entity) using
# the vendored struct select/transform engine — the same query shaping as
# the live SDK. An optional `net` block simulates latency/failures.

defmodule ProjectName.Feature.Test do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Feature, Context, Plain, Transfer, Utility}

  def new do
    f = Feature.base("test")
    Feature.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    f
  end

  def init(f, ctx, options) do
    Feature.init_common(f, ctx, options)
    opts = Feature.opts(f)

    entity = S.getprop(opts, "entity")
    entity = if S.ismap(entity), do: entity, else: S.jm([])

    S.setprop(S.getprop(ctx, "client"), "mode", "test")

    # Ensure entity records carry their id (the map key).
    config = S.getprop(ctx, "config")

    S.walk(entity,
      before: fn key, val, _parent, path ->
        if S.size(path) == 2 and S.ismap(val) and key != nil do
          S.setprop(val, "id", key)
          declared = declared_id_field(config, S.getelem(path, 0))

          for id_field <- own_id_fields(config, S.getelem(path, 0)),
              # A seed that says what its route's parameter holds keeps it.
              id_field == declared or S.getprop(val, id_field) == nil,
              do: S.setprop(val, id_field, key)
        end

        val
      end
    )

    S.setprop(f, "_bytes", seed_slots(S.getprop(opts, "binary")))
    Feature.install(f, "slots", fn -> slots(f) end)
    # More slots, in the shape of the `binary` option, for a test that reads
    # content it did not write.
    Feature.install(f, "seed_slots", fn seeds ->
      more = seed_slots(seeds)
      Feature.locked(f, fn -> S.setprop(f, "_bytes", Map.merge(S.getprop(f, "_bytes"), more)) end)
    end)

    # Requests at once read and write the records one at a time. A body is read
    # only for a record that is there, and outside the lock, as its source can
    # make a request of its own; the answer then looks the record up again.
    test_fetcher = fn fctx, _url, fetchdef ->
      case Feature.locked(f, fn -> respond_op(f, entity, fctx, fetchdef, nil) end) do
        nil ->
          body = body_bytes(S.getprop(fetchdef, "body"))
          Feature.locked(f, fn -> respond_op(f, entity, fctx, fetchdef, body) end)

        out ->
          out
      end
    end

    utility = S.getprop(ctx, "utility")
    net = S.getprop(opts, "net")

    if S.ismap(net) do
      S.setprop(utility, "fetcher", make_netsim(f, net, test_fetcher))
    else
      S.setprop(utility, "fetcher", test_fetcher)
    end

    nil
  end

  # The key a list's response transform
  # ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
  defp item_envelope_key(spec) do
    with true <- S.islist(spec),
         3 <- S.size(spec),
         "`$EACH`" <- S.getelem(spec, 0),
         "body" <- S.getelem(spec, 1),
         merge when is_binary(merge) <- S.getprop(S.getelem(spec, 2), "`$MERGE`"),
         [_, key] <- Regex.run(~r/^`\.([^.`$]+)`$/, merge) do
      key
    else
      _ -> nil
    end
  end

  # THE MOCK HAS TO AGREE WITH THE MODEL. A point carrying
  # `transform.res: `body.item`` describes an API that answers {"item": {...}}
  # and the response transform unwraps that key on the way back. Returning the
  # bare payload means the transform unwraps a property that is not there and
  # the caller gets nothing. Mirrors the go/ts/lua/php mocks.
  defp envelope(fctx, data) do
    spec = S.getprop(S.getprop(S.getprop(fctx, "point"), "transform"), "res")
    key = item_envelope_key(spec)

    if key != nil and S.islist(data) do
      S.jt(for item <- H.elements(data), do: S.jm([key, item]))
    else
      # Rebuild whatever nesting the transform unwraps. Multi-segment on purpose:
      # GraphQL ops unwrap `body.data.<field>`, not just one envelope property.
      case {data, spec} do
        {nil, _} ->
          data

        {_, s} when is_binary(s) ->
          case Regex.run(~r/^`body\.(.+)`$/, s) do
            [_, inner] ->
              inner
              |> String.split(".")
              |> Enum.reverse()
              |> Enum.reduce(data, fn seg, out -> S.jm([seg, out]) end)

            _ ->
              data
          end

        _ ->
          data
      end
    end
  end

  defp respond(fctx, status, data, extra \\ nil) do
    payload = envelope(fctx, data)

    out =
      S.jm([
        "status", status,
        "statusText", "OK",
        "json", fn -> payload end,
        # Chunks, not text: the mock offers no text.
        "body", ["not-used"]
      ])

    if S.ismap(extra) do
      Enum.each(H.entries(extra), fn {k, v} -> S.setprop(out, k, v) end)
    end

    {out, nil}
  end

  defp held?(src, key) do
    v = if src != nil, do: S.getprop(src, key), else: nil
    v != nil and v != "__UNDEFINED__"
  end

  # Answers nil where it needs the request's body and was not given it.
  defp respond_op(f, entity, fctx, fetchdef, body) do
    op = S.getprop(fctx, "op")
    opname = S.getprop(op, "name")
    entmap = S.getprop(entity, S.getprop(op, "entity"))

    # An entity no seed named keeps what is created for it.
    entmap =
      if S.ismap(entmap) do
        entmap
      else
        made = S.jm([])
        if is_binary(S.getprop(op, "entity")), do: S.setprop(entity, S.getprop(op, "entity"), made)
        made
      end

    case slot_kind(S.getprop(fctx, "point"), opname, S.getprop(fctx, "config"), S.getprop(op, "entity")) do
      way when way in ["read", "write"] ->
        slot_answer(f, fctx, op, entmap, fetchdef, way, body)

      "parts" ->
        with {res, err} <- respond_record(f, entity, entmap, fctx, op, opname, body == nil) do
          status = S.getprop(res, "status")
          rec = if S.ismap(res) and is_function(S.getprop(res, "json"), 0), do: S.getprop(res, "json").(), else: nil
          id = record_id(rec)
          if status == 200 and id != nil and store_parts(f, fctx, op, id, fetchdef, body) == :error,
            do: bytes_answer(400, "Bad Request", [], nil),
            else: {res, err}
        end

      _ ->
        respond_record(f, entity, entmap, fctx, op, opname, false)
    end
  end

  # The created or updated record's id, through any envelope the point
  # declares.
  defp record_id(rec) do
    cond do
      not S.ismap(rec) -> nil
      S.getprop(rec, "id") != nil -> S.getprop(rec, "id")
      true -> Enum.find_value(H.entries(rec), fn {_, v} -> record_id(v) end)
    end
  end

  defp respond_record(f, _entity, entmap, fctx, op, opname, unread) do
    case opname do
      "load" ->
        found = matching(f, fctx, op, entmap, S.getprop(fctx, "reqmatch"))
        ent = S.getelem(found, 0)

        if ent == nil do
          respond(fctx, 404, nil, S.jm(["statusText", "Not found"]))
        else
          S.delprop(ent, "$KEY")
          respond(fctx, 200, S.clone(ent))
        end

      "list" ->
        found = matching(f, fctx, op, entmap, S.getprop(fctx, "reqmatch"))

        Enum.each(H.elements(found), &S.delprop(&1, "$KEY"))

        respond(fctx, 200, S.clone(found))

      opn when opn in ["update", "patch"] ->
        reqdata = S.getprop(fctx, "reqdata")
        rec = if S.ismap(reqdata), do: kept_record(fctx), else: S.jm([])
        found = matching(f, fctx, op, entmap, rec)
        ent = S.getelem(found, 0)

        cond do
          # update miss: 404, never another record
          ent == nil ->
            respond(fctx, 404, nil, S.jm(["statusText", "Not found"]))

          unread ->
            nil

          true ->
            if S.ismap(ent) and S.ismap(reqdata) do
              take_over(ent, rec)
            end

            S.delprop(ent, "$KEY")
            respond(fctx, 200, S.clone(ent))
        end

      "remove" ->
        found = matching(f, fctx, op, entmap, S.getprop(fctx, "reqmatch"))
        ent = S.getelem(found, 0)

        # An action has an endpoint of its own, which leaves the record.
        if S.ismap(ent) and action_of(S.getprop(fctx, "point")) == nil do
          S.delprop(entmap, S.stringify(S.getprop(ent, "id")))
        end

        respond(fctx, 200, nil)

      "create" when unread ->
        nil

      "create" ->
        build_args(f, fctx, op, S.getprop(fctx, "reqdata"))
        eid = Utility.param_value(fctx, S.getprop(fctx, "point"), "id")
        eid = if eid == nil, do: gen_id(), else: eid
        made = kept_record(fctx)
        held = if action_of(S.getprop(fctx, "point")) != nil, do: S.getprop(entmap, S.stringify(eid))
        ent = if S.ismap(held), do: take_over(held, made), else: made

        if S.ismap(ent) do
          S.setprop(ent, "id", eid)

          for id_field <- own_id_fields(S.getprop(fctx, "config"), S.getprop(op, "entity")),
              S.getprop(ent, id_field) == nil,
              do: S.setprop(ent, id_field, eid)

          S.setprop(entmap, S.stringify(eid), ent)
          S.delprop(ent, "$KEY")
          respond(fctx, 200, S.clone(ent))
        else
          respond(fctx, 200, ent)
        end

      _ ->
        respond(fctx, 404, nil, S.jm(["statusText", "Unknown operation"]))
    end
  end

  # ---- the byte store ------------------------------------------------------
  #
  # Bytes per (entity, record id, slot), beside the record store and never in
  # it: a slot read or write, and each binary field of a multipart write.

  @slot_chunk 65536

  # What a point moves: bytes out of a slot, bytes into one, or a multipart
  # body whose binary fields each fill a slot. A raw body of bytes is a
  # slot's only when named, or beside the entity's own unnamed read; else it
  # is the operation's body, and the operation answers as for any record.
  defp slot_kind(point, opname, config, entname) do
    writes = opname in ["create", "update", "patch"]
    res = S.getprop(point, "response")
    body = S.getprop(point, "body")
    fields = S.getprop(body, "fields")
    raw? = fn side -> S.getprop(side, "kind") == "raw" and S.getprop(side, "binary") == true end

    cond do
      opname == "load" and raw?.(res) -> "read"
      writes and raw?.(body) and (action_of(point) != nil or unnamed_read?(config, entname)) -> "write"
      writes and S.getprop(body, "kind") == "multipart" and S.islist(fields) and
          Enum.any?(H.entries(fields), fn {_, fd} -> S.getprop(fd, "binary") == true end) -> "parts"
      true -> nil
    end
  end

  defp unnamed_read?(config, entname) do
    points = if is_binary(entname), do: S.getpath(config, S.jt(["entity", entname, "op", "load", "points"]))

    S.islist(points) and
      Enum.any?(H.entries(points), fn {_, p} ->
        rs = S.getprop(p, "response")
        S.getprop(rs, "kind") == "raw" and S.getprop(rs, "binary") == true and
          action_of(p) == nil
      end)
  end

  defp seed_bytes(v) do
    cond do
      is_binary(v) -> v
      S.islist(v) -> for({_, b} <- H.entries(v), into: <<>>, do: <<trunc(b)>>)
      is_list(v) -> for(b <- v, into: <<>>, do: <<trunc(b)>>)
      true -> ""
    end
  end

  # `binary: { <entity>: { <id>: { <slot>: content | { data, type, digest } } } }`,
  # content a string, bytes or a list of byte values; the unnamed slot is
  # seeded as `$body`. A seed with no type is answered as the type its
  # operation declares. A seeded digest is answered as given.
  defp seed_slots(seeds) do
    nodes = fn v -> if S.ismap(v), do: H.entries(v), else: [] end

    for {ent, ids} <- nodes.(seeds), {id, slots} <- nodes.(ids), {slot, seed} <- nodes.(slots),
        into: %{} do
      plain = S.ismap(seed)
      type = if plain, do: S.getprop(seed, "type")

      stored = %{
        data: seed_bytes(if(plain, do: S.getprop(seed, "data"), else: seed)),
        type: if(is_binary(type), do: type, else: "application/octet-stream"),
        untyped: not is_binary(type)
      }

      digest = if plain, do: S.getprop(seed, "digest")
      stored = if is_binary(digest), do: Map.put(stored, :digest, digest), else: stored
      {{to_string(ent), to_string(id), if(slot == "$body", do: "", else: to_string(slot))}, stored}
    end
  end

  # The unnamed slot is described under `$body`, as it is seeded: a struct
  # map holds no empty key.
  defp slots(f) do
    Enum.reduce(S.getprop(f, "_bytes"), S.jm([]), fn {{ent, id, slot}, stored}, out ->
      slot = if slot == "", do: "$body", else: slot
      e = S.getprop(out, ent) || S.jm([])
      S.setprop(out, ent, e)
      r = S.getprop(e, id) || S.jm([])
      S.setprop(e, id, r)
      S.setprop(r, slot, describe_slot(tagged(stored)))
      out
    end)
  end

  defp describe_slot(stored), do: S.jm(["size", byte_size(stored.data), "type", stored.type, "etag", stored.etag])

  # The strong etag (the first half of the SHA-256, hex) and the digest, made
  # when first needed.
  defp tagged(%{etag: _} = stored), do: stored

  defp tagged(stored) do
    sum = :crypto.hash(:sha256, stored.data)

    stored
    |> Map.put(:etag, "\"" <> Base.encode16(binary_part(sum, 0, 16), case: :lower) <> "\"")
    |> Map.put_new(:digest, "sha-256=:" <> Base.encode64(sum) <> ":")
  end

  defp put_slot(f, key, stored), do: S.setprop(f, "_bytes", Map.put(S.getprop(f, "_bytes"), key, stored))

  defp header(headers, name), do: to_string(Feature.header_get(headers, name) || "") |> String.trim()

  # The whole request body as bytes; a stream is read, as a server would.
  defp body_bytes(body) do
    cond do
      body == nil -> ""
      is_binary(body) -> body
      Enumerable.impl_for(body) != nil -> body |> Enum.map(&IO.iodata_to_binary/1) |> IO.iodata_to_binary()
      true -> to_string(body)
    end
  end

  defp tags(header), do: header |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  defp weak_eq(a, b), do: String.replace_prefix(a, "W/", "") == String.replace_prefix(b, "W/", "")

  # The 412 or 304 a request's conditions call for (RFC 9110 13.2.2), if any.
  defp precondition(stored, headers, read) do
    if_match = header(headers, "if-match")
    if_none = header(headers, "if-none-match")

    cond do
      if_match != "" and (stored == nil or (if_match != "*" and stored.etag not in tags(if_match))) -> 412
      if_none != "" and stored != nil and (if_none == "*" or Enum.any?(tags(if_none), &weak_eq(&1, stored.etag))) ->
        if read, do: 304, else: 412
      true -> nil
    end
  end

  # One range of `bytes=a-b`, `bytes=a-` or `bytes=-n`; anything else is
  # ignored, as a server may.
  defp range_of(header, size) do
    case Regex.run(~r/^\s*bytes\s*=\s*(\d*)\s*-\s*(\d*)\s*$/i, header) do
      [_, "", ""] -> nil
      [_, "", n] -> if String.to_integer(n) == 0 or size == 0, do: :none, else: {max(0, size - String.to_integer(n)), size - 1}
      [_, a, b] ->
        start = String.to_integer(a)
        stop = if b == "", do: size - 1, else: String.to_integer(b)
        cond do
          start >= size -> :none
          stop < start -> nil
          true -> {start, min(stop, size - 1)}
        end
      _ -> nil
    end
  end

  defp chunks(data) when byte_size(data) <= @slot_chunk, do: [data]

  defp chunks(data) do
    <<head::binary-size(@slot_chunk), rest::binary>> = data
    [head | chunks(rest)]
  end

  defp bytes_answer(status, text, headers, data) do
    {S.jm([
       "status", status,
       "statusText", text,
       "headers", S.jm(Enum.flat_map(headers, fn {k, v} -> [k, v] end)),
       "json", fn -> nil end,
       "stream", if(data == nil, do: nil, else: chunks(data))
     ]), nil}
  end

  # An upload's Repr-Digest in SHA-256 or SHA-512, where it sends one, must
  # match what arrived.
  defp digest_holds?(header, data) do
    Enum.all?([{"sha-256", :sha256}, {"sha-512", :sha512}], fn {label, alg} ->
      case Regex.run(~r/(?:,|^)\s*#{label}\s*=\s*:([^:]*):/i, header) do
        [_, v] -> v == Base.encode64(:crypto.hash(alg, data))
        _ -> true
      end
    end)
  end

  # The names of a route's path parameters, in order.
  defp path_params(point) do
    Enum.flat_map(H.elements(S.getprop(point, "parts")), &Utility.path_names/1)
  end

  # The parameter each part of a path starts with, where it starts with one.
  defp lead_params(point) do
    for part <- H.elements(S.getprop(point, "parts")),
        is_binary(part) and String.starts_with?(part, "{"),
        [name | _] <- [Utility.path_names(part)],
        do: name
  end

  # The record a slot point names by its path parameters. A point with none
  # names the entity's one record: the first by key, where more are held.
  defp slot_record(f, fctx, op, entmap) do
    names = path_params(S.getprop(fctx, "point"))

    if names == [] do
      case S.keysof(entmap) do
        [first | _] -> S.getprop(entmap, first)
        [] -> nil
      end
    else
      args = S.jm(Enum.flat_map(names, fn n -> [n, Utility.param_value(fctx, S.getprop(fctx, "point"), n)] end))
      ent = S.getelem(matching(f, fctx, op, entmap, args), 0)
      if ent != nil, do: S.delprop(ent, "$KEY")
      ent
    end
  end

  defp explain_slot(fctx, stored) do
    explain = S.getprop(S.getprop(fctx, "ctrl"), "explain")

    if explain != nil do
      t = S.getprop(explain, "test") || S.jm([])
      S.setprop(t, "slot", describe_slot(stored))
      S.setprop(explain, "test", t)
    end
  end

  defp slot_answer(f, fctx, op, entmap, fetchdef, way, data) do
    ent = slot_record(f, fctx, op, entmap)

    if ent == nil do
      respond(fctx, 404, nil, S.jm(["statusText", "Not found"]))
    else
      slot = to_string(action_of(S.getprop(fctx, "point")) || "")
      key = {to_string(S.getprop(op, "entity")), to_string(S.getprop(ent, "id")), slot}
      headers = S.getprop(fetchdef, "headers")
      stored = Map.get(S.getprop(f, "_bytes"), key)
      stored = if stored != nil, do: tagged(stored), else: nil

      if way == "write" do
        cond do
          data == nil ->
            nil

          precondition(stored, headers, false) != nil ->
            respond(fctx, 412, nil, S.jm(["statusText", "Precondition Failed"]))

          not digest_holds?(header(headers, "repr-digest"), data) ->
            respond(fctx, 400, nil, S.jm(["statusText", "Digest Mismatch"]))

          true ->
            ctype = header(headers, "content-type")
            stored = tagged(%{data: data, type: if(ctype == "", do: "application/octet-stream", else: ctype)})
            put_slot(f, key, stored)
            explain_slot(fctx, stored)
            respond(fctx, 200, S.clone(ent), S.jm(["headers", S.jm(["etag", stored.etag])]))
        end
      else
        read_slot(fctx, stored, headers)
      end
    end
  end

  defp read_slot(_fctx, nil, _headers), do: respond_404()

  defp read_slot(fctx, stored, headers) do
    explain_slot(fctx, stored)
    size = byte_size(stored.data)
    # A type that the read does not declare gives way to the one that it does.
    point = S.getprop(fctx, "point")
    media = S.getprop(S.getprop(point, "response"), "media")
    undeclared = Map.get(stored, :untyped) == true or not Transfer.declared_type?(point, Transfer.essence(stored.type))
    type = if undeclared and is_binary(media), do: media, else: stored.type
    tags = [{"etag", stored.etag}, {"accept-ranges", "bytes"}, {"repr-digest", stored.digest}]

    case precondition(stored, headers, true) do
      412 ->
        bytes_answer(412, "Precondition Failed", [], nil)

      304 ->
        bytes_answer(304, "Not Modified", [{"etag", stored.etag}], nil)

      nil ->
        if_range = header(headers, "if-range")
        range = if if_range == "" or if_range == stored.etag, do: range_of(header(headers, "range"), size)

        case range do
          :none ->
            bytes_answer(416, "Range Not Satisfiable", [{"content-range", "bytes */#{size}"}], nil)

          {a, b} ->
            bytes_answer(206, "Partial Content",
              tags ++ [{"content-type", type}, {"content-length", "#{b - a + 1}"},
                {"content-range", "bytes #{a}-#{b}/#{size}"}], binary_part(stored.data, a, b - a + 1))

          nil ->
            bytes_answer(200, "OK", tags ++ [{"content-type", type}, {"content-length", "#{size}"}], stored.data)
        end
    end
  end

  defp respond_404, do: bytes_answer(404, "Not found", [], nil)

  # A multipart write fills a slot per binary field, named for the field; a
  # list field keeps its last part.
  defp store_parts(f, fctx, op, id, fetchdef, body) do
    fields = S.getprop(S.getprop(S.getprop(fctx, "point"), "body"), "fields")
    binary = for {_, fd} <- H.entries(fields), S.getprop(fd, "binary") == true, do: S.getprop(fd, "name")
    ctype = header(S.getprop(fetchdef, "headers"), "content-type")

    case Regex.run(~r/boundary=(?:"([^"]+)"|([^;\s]+))/i, ctype) do
      [_ | groups] ->
        b = Enum.find(groups, &(&1 != ""))
        delim = "--" <> b

        body
        |> :binary.split(delim, [:global])
        |> Enum.drop(1)
        |> Enum.each(fn part ->
          with "\r\n" <> rest <- part,
               [head, data] <- :binary.split(rest, "\r\n\r\n"),
               [_, name] <- Regex.run(~r/^content-disposition:[^\r\n]*;\s*name="([^"]*)"/im, head),
               true <- name in binary do
            data = binary_part(data, 0, max(byte_size(data) - 2, 0))
            ptype = case Regex.run(~r/^content-type:\s*([^\r\n]*)$/im, head) do [_, t] -> t; _ -> "application/octet-stream" end
            put_slot(f, {to_string(S.getprop(op, "entity")), to_string(id), name}, tagged(%{data: data, type: ptype}))
          end
        end)

      _ ->
        :error
    end
  end

  defp gen_id do
    :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
  end

  defp point_terminal?(p) do
    parts = S.getprop(p, "parts")
    n = if S.islist(parts), do: S.size(parts), else: 0
    last = if n > 0, do: S.getelem(parts, n - 1), else: nil
    is_binary(last) and String.starts_with?(last, "{")
  end

  defp point_depth(p) do
    parts = S.getprop(p, "parts")
    if S.islist(parts), do: S.size(parts), else: 0
  end

  defp action_of(point), do: S.getprop(S.getprop(point, "select"), "$action")

  # The entity's own endpoint: one that no action names, then a terminal
  # `{param}`, which marks a record route, then the shallower path (the same
  # rule as make_point).
  defp pick_point(points) do
    all = H.elements(points)
    plain = Enum.filter(all, &(action_of(&1) == nil))

    case if(plain == [], do: all, else: plain) do
      [] ->
        nil

      [first | rest] ->
        Enum.reduce(rest, first, fn cand, point ->
          cond do
            point_terminal?(cand) != point_terminal?(point) -> if point_terminal?(cand), do: cand, else: point
            point_depth(cand) < point_depth(point) -> cand
            true -> point
          end
        end)
    end
  end

  defp reqd_names(point, kind) do
    for arg <- H.elements(S.getprop(S.getprop(point, "args"), kind)),
        S.getprop(arg, "reqd") == true,
        do: S.getprop(arg, "name")
  end

  # The record the mock keeps: the request data without `$body`, which only the
  # wire carries, and `$action`.
  defp kept_record(fctx) do
    rec = S.clone(S.getprop(fctx, "reqdata"))
    if S.ismap(rec), do: Enum.each(["$body", "$action"], &S.delprop(rec, &1))
    rec
  end

  # Merges what a call gives into a stored record. A list takes the stored one's
  # place, where struct's merge joins the two item by item.
  defp take_over(held, given) do
    clear_lists(held, given)
    S.merge(S.jt([held, given]))
  end

  defp clear_lists(held, given) do
    Enum.each(S.keysof(given), fn key ->
      {old, val} = {S.getprop(held, key), S.getprop(given, key)}

      cond do
        S.islist(old) and S.islist(val) -> S.setprop(held, key, S.jt([]))
        S.ismap(old) and S.ismap(val) -> clear_lists(old, val)
        true -> nil
      end
    end)
  end

  # The entity's declared identity field (`entity.id.field`), where it names
  # one other than the `id` every record already carries.
  def declared_id_field(config, entname) when is_binary(entname) do
    field = S.getpath(config, S.jt(["entity", entname, "id", "field"]))
    if is_binary(field) and field != "" and field != "id", do: field, else: nil
  end

  def declared_id_field(_config, _entname), do: nil

  # The keys besides `id` a record is found by: declared field, then route
  # parameter.
  defp own_id_fields(config, entname) do
    [declared_id_field(config, entname), route_id_field(config, entname)]
    |> Enum.reject(&(&1 in [nil, "id"]))
    |> Enum.uniq()
  end

  # The parameter the entity's own route ends in, else the one query parameter
  # it requires. A route that ends in a literal gives its last parameter, where
  # no operation has a better answer.
  defp route_id_field(config, entname) when is_binary(entname) do
    routes =
      for opname <- ["load", "remove", "update", "patch"],
          point = pick_point(S.getpath(config, S.jt(["entity", entname, "op", opname, "points"]))),
          do: point

    own =
      Enum.find_value(routes, fn point ->
        case {point_terminal?(point) and lead_params(point) != [], reqd_names(point, "query")} do
          {true, _} -> List.last(lead_params(point))
          {_, [name]} -> name
          _ -> nil
        end
      end)

    own || Enum.find_value(routes, &List.last(lead_params(&1))) || "id"
  end

  defp route_id_field(_config, _entname), do: "id"

  # The stored records a call means. The route it took may ask for more than the
  # one build_args reads, or take it from the entity. Most seeds name no parent,
  # so that rules out only a record that holds another value.
  defp matching(f, ctx, op, entmap, args) do
    found = S.select(entmap, build_args(f, ctx, op, args))
    point = S.getprop(ctx, "point")

    if point == nil or action_of(point) != nil do
      found
    else
      wants =
        for kind <- ["params", "query"],
            {_, arg} <- H.entries(S.getprop(S.getprop(point, "args"), kind)),
            name = S.getprop(arg, "name"),
            S.getprop(arg, "reqd") == true and name != "id",
            val <- [if(kind == "query", do: S.getprop(args, name), else: Utility.param_value(ctx, point, name))],
            val != nil,
            do: {name, Plain.wire_text(val)}

      idfrom = S.getpath(S.getprop(ctx, "config"), S.jt(["entity", S.getprop(op, "entity"), "id", "from"]))
      S.jt(for {_, ent} <- H.entries(found), Enum.all?(wants, &agrees?(ent, idfrom, &1)), do: ent)
    end
  end

  defp agrees?(ent, idfrom, {name, text}) do
    from = S.getprop(idfrom, name)
    nested = if is_binary(from), do: S.getpath(ent, from), else: nil
    held = for one <- [S.getprop(ent, name), nested], one != nil and not S.isnode(one), do: Plain.wire_text(one)
    held == [] or text in held
  end

  # An id is compared as text: the call or the record may hold it as a number.
  defp id_forms(val) do
    text = Plain.wire_text(val)

    cond do
      Regex.match?(~r/\A[0-9]+\z/, text) -> [S.jm(["`$LIKE`", "^" <> text <> "$"])]
      is_number(val) -> [val, text]
      true -> [val]
    end
  end

  # Build a struct select query ($AND of $OR alternatives) from the required
  # params + id, resolving each value through the pipeline param resolver.
  def build_args(_f, ctx, op, args) do
    opname = S.getprop(op, "name")
    config = S.getprop(ctx, "config")
    entname = Context.entity_name(S.getprop(ctx, "entity"))
    points = S.getpath(config, "entity." <> entname <> ".op." <> opname <> ".points")
    point = pick_point(points)
    # Path AND query: a path-only read misses a query-addressed record
    # (e.g. GET /result?trace_id=), which has no path param at all.
    compared = ["id"] ++ reqd_names(point, "params") ++ reqd_names(point, "query")

    qand = S.jt([])
    q = S.jm(["`$AND`", qand])

    idfrom = S.getpath(config, "entity." <> entname <> ".id.from")
    given = if args != nil, do: S.keysof(args), else: []

    # With no id in the call, the entity's held id (or composite parts) stands in.
    names =
      if held?(args, "id") do
        given
      else
        declared = S.getpath(config, "entity." <> entname <> ".id.parts")

        parts =
          cond do
            S.islist(declared) -> Enum.map(H.elements(declared), &to_string/1)
            opname == "list" -> []
            true -> ["id"]
          end

        Enum.reduce(parts, given, fn pname, acc ->
          if pname not in acc and (held?(S.getprop(ctx, "match"), pname) or held?(S.getprop(ctx, "data"), pname)),
            do: acc ++ [pname],
            else: acc
        end)
      end

    Enum.each(names, fn key ->
      if key in compared do
        v = Utility.param_value(ctx, S.getprop(ctx, "point"), key)
        ka = if S.getprop(op, "alias") != nil, do: S.getprop(S.getprop(op, "alias"), key), else: nil

        kf = if idfrom != nil, do: S.getprop(idfrom, key), else: nil

        qor = S.jt([])

        Enum.each(id_forms(v), fn form ->
          Feature.list_push(qor, S.jm([key, form]))
          if is_binary(ka), do: Feature.list_push(qor, S.jm([ka, form]))

          # An alternative, never a replacement: a seed keeping the parameter
          # flat is still found.
          if is_binary(kf) and kf != key do
            nest = kf |> String.split(".") |> Enum.reverse() |> Enum.reduce(form, fn seg, acc -> S.jm([seg, acc]) end)
            Feature.list_push(qor, nest)
          end
        end)

        Feature.list_push(qand, S.jm(["`$OR`", qor]))
      end
    end)

    ctrl = S.getprop(ctx, "ctrl")
    explain = if ctrl != nil, do: S.getprop(ctrl, "explain"), else: nil
    if explain != nil, do: S.setprop(explain, "test", S.jm(["query", q]))

    q
  end

  # Counter-driven network simulation over the mock transport.
  def make_netsim(f, net, inner) do
    S.setprop(f, "_netcalls", 0)
    faults = Transfer.body_faults(S.getprop(net, "body"), &ProjectName.Feature.wait(f, &1, nil, S.getprop(net, "sleep")))

    # Injectable sleep lives in the `net` block (net.sleep), not feature opts.
    fn fctx, url, fetchdef ->
      call =
        Feature.locked(f, fn ->
          call = S.getprop(f, "_netcalls") + 1
          S.setprop(f, "_netcalls", call)
          call
        end)

      netsleep = fn ms -> ProjectName.Feature.wait(f, ms, fetchdef, S.getprop(net, "sleep")) end

      out = cond do
        S.getprop(net, "offline") == true ->
          netsleep.(pick_latency(net))
          {nil, Context.make_error(fctx, "netsim_offline", "Simulated network offline (URL was: \"" <> url <> "\")")}

        call <= H.to_int(H.or_(S.getprop(net, "errorTimes"), 0)) ->
          netsleep.(pick_latency(net))
          {nil, Context.make_error(fctx, "netsim_conn", "Simulated connection error (call " <> Integer.to_string(call) <> ")")}

        call <= H.to_int(H.or_(S.getprop(net, "failTimes"), 0)) ->
          netsleep.(pick_latency(net))
          status = H.or_(S.getprop(net, "failStatus"), 503)

          respond(fctx, status, nil,
            S.jm(["statusText", "Simulated Failure", "headers", S.jm([])]))

        true ->
          if netsleep.(pick_latency(net)) do
            ProjectName.Feature.aborted(fctx)
          else
            {res, err} = inner.(fctx, url, fetchdef)
            {faults.(fctx, res, fetchdef), err}
          end
      end

      if ProjectName.Feature.aborted?(fetchdef) do
        Transfer.cancel_body(elem(out, 0))
        ProjectName.Feature.aborted(fctx)
      else
        out
      end
    end
  end

  defp pick_latency(net) do
    latency = S.getprop(net, "latency")

    cond do
      latency == nil -> 0
      is_number(latency) and not is_boolean(latency) -> if latency < 0, do: 0, else: latency
      not S.ismap(latency) -> 0
      true ->
        mn = H.to_int(H.or_(S.getprop(latency, "min"), 0))
        mxv = S.getprop(latency, "max")
        mx = if mxv == nil, do: mn, else: H.to_int(mxv)
        if mx <= mn, do: mn, else: mn + div(mx - mn, 2)
    end
  end
end
