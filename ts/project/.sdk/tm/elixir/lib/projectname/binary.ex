# ProjectName SDK binary sources
#
# A binary is the only carrier of bytes and of text here, so file content a
# caller hands the SDK is marked by its own struct. A string is content,
# sent as it is: nothing here reads a path.

defmodule ProjectName.BinarySource do
  # Every source answers its size when known, whether it can be read again
  # for another attempt, and a fresh reader of its content from an offset:
  # `open` is a function of the context and the offset giving an enumerable
  # of binaries, set by the plugin that built the source; a bytes source
  # holds its `data`. `spent` is a counter a source read once marks.
  defstruct kind: "bytes", data: "", name: nil, type: nil, size: nil, replayable: true,
            open: nil, spent: nil

  def size(%__MODULE__{kind: "bytes", data: data}), do: byte_size(data)
  def size(%__MODULE__{size: size}), do: size

  def spent?(%__MODULE__{spent: nil}), do: false
  def spent?(%__MODULE__{spent: ref}), do: :counters.get(ref, 1) > 0

  def in_memory?(%__MODULE__{kind: kind}), do: kind == "bytes"

  def open(%__MODULE__{} = src, ctx), do: open_at(src, ctx, 0)

  def open_at(%__MODULE__{kind: "bytes", data: data}, _ctx, offset),
    do: [binary_part(data, offset, byte_size(data) - offset)]

  def open_at(%__MODULE__{open: open}, ctx, offset), do: open.(ctx, offset)

  # A source read once is let go: one never read is marked spent, so nothing
  # reads it later.
  def release(%__MODULE__{spent: nil}), do: :ok
  def release(%__MODULE__{spent: ref}), do: :counters.put(ref, 1, 1)

  # A source serialised anywhere is described, never copied, and never names
  # a path.
  def to_data(%__MODULE__{} = src) do
    desc = Voxgig.Struct.jm(["binary$", src.kind])
    n = size(src)
    if n != nil, do: Voxgig.Struct.setprop(desc, "size", n)
    if src.type != nil, do: Voxgig.Struct.setprop(desc, "type", src.type)
    desc
  end
end

defimpl Inspect, for: ProjectName.BinarySource do
  def inspect(src, _opts) do
    "#ProjectName.BinarySource<" <> Voxgig.Struct.jsonify(ProjectName.BinarySource.to_data(src),
      Voxgig.Struct.jm(["indent", 0])) <> ">"
  end
end

defimpl String.Chars, for: ProjectName.BinarySource do
  def to_string(src), do: inspect(src)
end

# A body that streams from its sources, read part by part per attempt: the
# literal bytes and the sources in wire order. Only a source of the binary
# feature's plugins makes one.
defmodule ProjectName.BodyPlan do
  alias Voxgig.Struct, as: S
  alias ProjectName.BinarySource

  defstruct parts: [], type: nil, failure: nil

  def new(parts, type), do: %__MODULE__{parts: parts, type: type, failure: S.jm([])}

  def size(%__MODULE__{parts: parts}) do
    Enum.reduce_while(parts, 0, fn part, acc ->
      n = if is_struct(part, BinarySource), do: BinarySource.size(part), else: byte_size(part)
      if n == nil, do: {:halt, nil}, else: {:cont, acc + n}
    end)
  end

  def replayable?(%__MODULE__{parts: parts}),
    do: Enum.all?(parts, &(not is_struct(&1, BinarySource) or &1.replayable))

  def spent?(%__MODULE__{parts: parts}),
    do: Enum.any?(parts, &(is_struct(&1, BinarySource) and BinarySource.spent?(&1)))

  # What a source raised while the transport read the body, or nil.
  def failure(%__MODULE__{failure: f}), do: S.getprop(f, "err")

  # A request that declares no bytes is whole with its headers, so what its
  # sources give is seen before they go: nil, or what one of them raised.
  def check_empty(%__MODULE__{} = plan, fetchdef) do
    if size(plan) == 0 do
      body = S.getprop(fetchdef, "body")
      Stream.run(body)
      S.setprop(fetchdef, "body", %{body | inner: []})
    end

    nil
  rescue
    _ -> failure(plan)
  end

  def check_empty(_plan, _fetchdef), do: nil

  # One attempt's body, at constant memory: counted into the transfer, which
  # it ticks for progress.
  def open(%__MODULE__{} = plan, ctx) do
    transfer = S.getprop(ctx, "transfer")

    if S.ismap(transfer) do
      S.setprop(transfer, "attempt", (S.getprop(transfer, "attempt") || 0) + 1)
      S.setprop(transfer, "count", 0)
    end

    chunks =
      plan.parts
      |> Stream.flat_map(fn part ->
        if is_struct(part, BinarySource), do: BinarySource.open(part, ctx), else: [part]
      end)
      |> Stream.reject(&(&1 == ""))
      |> Stream.map(fn chunk ->
        if S.ismap(transfer) do
          S.setprop(transfer, "count", S.getprop(transfer, "count") + byte_size(chunk))
          tick = S.getprop(transfer, "tick")
          if is_function(tick, 1), do: tick.(false)
        end

        chunk
      end)

    struct(ProjectName.BodyStream, inner: chunks, failure: plan.failure, plan: plan, ctx: ctx)
  end

  def to_data(%__MODULE__{} = plan) do
    desc = S.jm(["binary$", "stream"])
    n = size(plan)
    if n != nil, do: S.setprop(desc, "size", n)
    if plan.type != nil, do: S.setprop(desc, "type", plan.type)
    desc
  end
end

# A plan's body as the transport reads it: an enumerable of binaries that
# records what a source raised, so the transport's failure can say why.
defmodule ProjectName.BodyStream do
  defstruct [:inner, :failure, :plan, :ctx]

  def to_data(%__MODULE__{plan: plan}), do: ProjectName.BodyPlan.to_data(plan)
end

defimpl Enumerable, for: ProjectName.BodyStream do
  alias Voxgig.Struct, as: S

  def count(_s), do: {:error, __MODULE__}
  def member?(_s, _v), do: {:error, __MODULE__}
  def slice(_s), do: {:error, __MODULE__}

  def reduce(s, acc, fun), do: guarded(fn -> Enumerable.reduce(s.inner, acc, fun) end, s)

  defp guarded(run, s) do
    case run.() do
      {:suspended, acc, cont} -> {:suspended, acc, fn a -> guarded(fn -> cont.(a) end, s) end}
      other -> other
    end
  rescue
    e ->
      # A caller's source that fails is named by its class, never quoted.
      e =
        if match?(%ProjectName.Error{}, e),
          do: e,
          else: %{ProjectName.Context.make_error(s.ctx, "binary_source_refused",
                  "The stream source failed while it was sent (" <> inspect(e.__struct__) <> ").") | cause: e}

      if S.getprop(s.failure, "err") == nil, do: S.setprop(s.failure, "err", e)
      reraise e, __STACKTRACE__
  end
end

defimpl Inspect, for: [ProjectName.BodyPlan, ProjectName.BodyStream] do
  def inspect(v, _opts) do
    desc = if is_struct(v, ProjectName.BodyPlan), do: ProjectName.BodyPlan.to_data(v),
      else: ProjectName.BodyStream.to_data(v)
    "#ProjectName.BodyPlan<" <> Voxgig.Struct.jsonify(desc, Voxgig.Struct.jm(["indent", 0])) <> ">"
  end
end

defmodule ProjectName.Binary do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{BinarySource, Context, Plain}

  @maxdepth 32

  @raw_body "$body"

  # The one source core builds: `data` is bytes or a string, `opts` a keyword
  # list or map with `name` and `type`; an empty type is no type.
  def bytes(data, opts \\ []) do
    name = opt(opts, :name)
    type = opt(opts, :type)

    data = content(data)

    %BinarySource{
      data: data,
      size: byte_size(data),
      name: if(is_binary(name), do: name, else: nil),
      type: if(is_binary(type) and type != "", do: type, else: nil)
    }
  end

  # A client's source constructors beyond bytes belong to a plugin of the
  # binary feature, reached through the client while it is active.
  def stream(client, stream, opts \\ []), do: plugin_source(client, "stream", "stream plugin", [stream, opts])

  def path(client, path, opts \\ []), do: plugin_source(client, "path", "fs plugin", [path, opts])

  defp plugin_source(client, kind, plugin, args) do
    feature = S.getprop(client, "_binary")
    source = if S.ismap(feature), do: S.getprop(feature, "source").(kind), else: nil
    rootctx = S.getprop(client, "_rootctx")

    if is_function(source, 3) do
      apply(source, [rootctx | args])
    else
      raise Context.make_error(rootctx, "binary_feature_inactive",
        "Binary." <> kind <> "() needs the binary feature's " <> plugin <>
          ", which this SDK does not have active.")
    end
  end

  def opt(opts, key) when is_list(opts), do: Keyword.get(opts, key)

  def opt(opts, key) do
    cond do
      S.ismap(opts) -> S.getprop(opts, Atom.to_string(key))
      is_map(opts) -> Map.get(opts, key, Map.get(opts, Atom.to_string(key)))
      true -> nil
    end
  end

  defp content(data) when is_binary(data), do: data
  defp content(data) when is_list(data), do: IO.iodata_to_binary(data)
  defp content(data), do: item_text(data)

  def source?(v), do: is_struct(v, BinarySource)

  # What a whole body is read from piece by piece. Streams move only through the
  # binary feature.
  def stream?(v), do: not is_list(v) and Plain.chunks?(v)

  # The dotted path of the first source in a value, or nil.
  def source_in(value), do: source_at(value, "", 0, [])

  # The path of the first source in a value, or nil.
  defp source_at(value, path, depth, seen) do
    cond do
      source?(value) ->
        path

      depth >= @maxdepth or value in seen ->
        nil

      S.ismap(value) or S.islist(value) ->
        walk(H.entries(value), path, depth, [value | seen])

      is_list(value) ->
        walk(Enum.with_index(value, fn v, i -> {i, v} end), path, depth, [value | seen])

      is_map(value) and not is_struct(value) ->
        walk(Enum.sort_by(value, fn {k, _} -> to_string(k) end), path, depth, [value | seen])

      true ->
        nil
    end
  end

  defp walk(pairs, path, depth, seen) do
    Enum.find_value(pairs, fn {k, v} ->
      key = to_string(k)
      source_at(v, if(path == "", do: key, else: path <> "." <> key), depth + 1, seen)
    end)
  end

  # The data keys whose values are file content: a multipart or form body's
  # binary fields, and the whole of a raw body.
  def binary_names(point) do
    body = S.getprop(point, "body")

    case S.getprop(body, "kind") do
      "raw" ->
        [@raw_body]

      kind when kind in ["multipart", "form"] ->
        for f <- H.elements(S.getprop(body, "fields")),
            S.getprop(f, "binary") == true and is_binary(S.getprop(f, "name")),
            do: S.getprop(f, "name")

      _ ->
        []
    end
  end

  # Moves the values of binary fields out of the request data, before a hook,
  # a transform, validation or clean reads it. A source anywhere else is
  # refused. Nil, or the error.
  def lift_sources(ctx) do
    if S.getprop(ctx, "sources") != nil do
      nil
    else
      names = binary_names(S.getprop(ctx, "point"))
      reqdata = S.getprop(ctx, "reqdata")
      present = if S.ismap(reqdata), do: Enum.filter(names, &S.haskey(reqdata, &1)), else: []

      reqdata =
        if present == [] do
          reqdata
        else
          copy = S.jm([])

          Enum.each(H.entries(reqdata), fn {k, v} ->
            if k not in present, do: S.setprop(copy, k, v)
          end)

          copy
        end

      lifted = Map.new(present, &{&1, S.getprop(S.getprop(ctx, "reqdata"), &1)})
      stray = source_at(reqdata, "", 0, []) || source_at(S.getprop(ctx, "reqmatch"), "", 0, [])

      if stray != nil do
        Context.make_error(ctx, "binary_source_refused",
          "A binary source was passed in \"" <> stray <>
            "\", which is not a field the operation declares binary.")
      else
        S.setprop(ctx, "reqdata", reqdata)
        S.setprop(ctx, "sources", lifted)
        nil
      end
    end
  end

  # A response the model declares to be bytes is read only through the
  # entity's binary handle, never into its data.
  def bytes_refused(ctx) do
    point = S.getprop(ctx, "point")
    response = S.getprop(point, "response")
    transfer = S.getprop(S.getprop(ctx, "ctrl"), "transfer")

    if S.getprop(response, "kind") != "raw" or S.getprop(response, "binary") != true or
         transfer != nil do
      nil
    else
      op = S.getprop(ctx, "op")
      action = S.getprop(H.to_map(S.getprop(point, "select")), "$action")
      mod = S.getprop(S.getprop(ctx, "entity"), "_module")
      slot = if action == nil, do: "", else: ", \"" <> to_string(action) <> "\""
      owner = if mod == nil, do: "Entity", else: inspect(mod)

      Context.make_error(ctx, "binary_sink_required",
        "Operation \"" <> to_string(S.getprop(op, "name")) <> "\" on entity \"" <>
          to_string(S.getprop(op, "entity")) <>
          "\" answers bytes, which never enter the entity's data: read them with " <>
          owner <> ".binary(entity" <> slot <> ") |> ProjectName.BinaryHandle.bytes().")
    end
  end

  # A plain value as the text of a form pair or a multipart part.
  def item_text(v) when is_binary(v), do: v
  def item_text(v) when is_boolean(v), do: to_string(v)
  def item_text(v) when is_integer(v), do: Integer.to_string(v)

  def item_text(v) when is_float(v), do: Plain.float_text(v)
  def item_text(v) when is_atom(v), do: Atom.to_string(v)

  def item_text(v) do
    if S.isnode(v), do: S.jsonify(v, S.jm(["indent", 0])), else: S.jsonify(H.deep(v), S.jm(["indent", 0]))
  end

  defp list_of(v) do
    cond do
      S.islist(v) -> Enum.map(H.entries(v), &elem(&1, 1))
      is_list(v) -> v
      true -> nil
    end
  end

  defp pairs_of(data) do
    cond do
      S.ismap(data) -> H.entries(data)
      is_map(data) and not is_struct(data) -> Enum.map(data, fn {k, v} -> {to_string(k), v} end)
      true -> []
    end
  end

  # Raises an ArgumentError that names the first value JSON has no form for in a
  # form's fields, or in its files. A file may be a stream, which is its encoder's
  # to refuse or to send.
  @spec check_fields(term(), boolean()) :: :ok
  def check_fields(given, files) do
    passed? = &(is_binary(&1) or source?(&1) or (files and stream?(&1)))

    Enum.each(pairs_of(given), fn {name, value} ->
      value = Plain.plain(value)
      items = if S.islist(value), do: Enum.map(H.entries(value), fn {i, item} -> {name <> "." <> i, item} end)

      Enum.each(items || [{name, value}], fn {at, item} ->
        if not passed?.(item), do: Plain.refuse_formless(item, at)
      end)
    end)
  end

  # A plain value as the pairs that brackets send: a map's under each name, a
  # list's under [] where every item is plain, else under its position. A nil
  # sends nothing.
  @spec deep_pairs(binary(), term()) :: [{binary(), term()}]
  def deep_pairs(_name, nil), do: []

  def deep_pairs(name, value) do
    if S.isnode(value) do
      flat = Plain.flat?(value)

      Enum.flat_map(H.entries(value), fn {at, item} ->
        deep_pairs(name <> "[" <> if(flat, do: "", else: at) <> "]", item)
      end)
    else
      [{name, value}]
    end
  end

  # The values a form or multipart body carries, in wire order: the fields
  # the model declares, in its order, then any other key of the data, in code
  # point order. A list repeats its field per item, or is one value joined by
  # the field's `join`; an absent or nil value sends nothing.
  def body_items(body, data, lifted) do
    fields = Enum.filter(H.elements(S.getprop(body, "fields")), &is_binary(S.getprop(&1, "name")))
    declared = Enum.map(fields, &S.getprop(&1, "name"))
    plain = Map.new(pairs_of(data))

    names =
      Enum.filter(declared, &(Map.has_key?(plain, &1) or Map.has_key?(lifted, &1))) ++
        Enum.sort(Enum.reject(Map.keys(plain), &(&1 in declared)))

    Enum.flat_map(names, fn name ->
      field = Enum.find(fields, &(S.getprop(&1, "name") == name))
      value = if Map.has_key?(lifted, name), do: Map.get(lifted, name), else: Map.get(plain, name)
      file = S.getprop(field, "binary") == true
      join = S.getprop(field, "join")
      deep = S.getprop(field, "style") == "deepObject"
      item = fn at, v -> %{name: at, field: field, value: v, binary: file} end

      case list_of(value) do
        _ when value == nil ->
          []

        _ when deep ->
          for {at, held} <- deep_pairs(name, Plain.plain(value)), do: item.(at, held)

        nil ->
          [item.(name, value)]

        list ->
          present = Enum.reject(list, &is_nil/1)

          if not file and is_binary(join),
            do: [item.(name, Enum.map_join(present, join, &item_text/1))],
            else: Enum.map(present, &item.(name, &1))
      end
    end)
  end
end
