# ProjectName SDK binary feature, stream plugin: stream sources, stream()
# readers, and pipe() into a function or a Collectable.

defmodule ProjectName.Feature.Binary.Plugin.Stream do
  alias ProjectName.{BinarySource, Context}

  def plugin, do: %{name: "stream", source: &source/3, readable: &readable/3, sink: &sink/2}

  # Content read as it is sent, once: an Enumerable of binaries. It is never
  # buffered to be sent again.
  def source(ctx, stream, opts) do
    size = ProjectName.Binary.opt(opts, :size)
    name = ProjectName.Binary.opt(opts, :name)
    type = ProjectName.Binary.opt(opts, :type)

    if is_binary(stream) or Enumerable.impl_for(stream) == nil do
      raise Context.make_error(ctx, "binary_source_refused", "Binary.stream() takes an Enumerable of binaries.")
    end

    if size != nil and not (is_integer(size) and size >= 0) do
      raise Context.make_error(ctx, "binary_source_refused",
        "The size given to Binary.stream() is not a whole number of bytes.")
    end

    spent = :counters.new(1, [])

    %BinarySource{
      kind: "stream",
      name: if(is_binary(name), do: name, else: nil),
      type: if(is_binary(type) and type != "", do: type, else: nil),
      size: size,
      replayable: false,
      spent: spent,
      open: fn octx, offset -> open(octx, stream, size, spent, offset) end
    }
  end

  # From an offset, the bytes before it are read and dropped: a stream
  # cannot seek, and is read once either way.
  defp open(ctx, stream, size, spent, offset) do
    if :counters.get(spent, 1) > 0 do
      raise Context.make_error(ctx, "binary_source_spent",
        "A stream source is read once, and this one has been: build a new one to send it again.")
    end

    :counters.put(spent, 1, 1)

    Stream.transform(
      stream,
      fn -> {0, []} end,
      fn chunk, {count, last} ->
        chunk = if is_binary(chunk), do: chunk, else: IO.iodata_to_binary(chunk)
        count = count + byte_size(chunk)

        if size != nil and count > size do
          raise Context.make_error(ctx, "binary_source_refused",
            "A stream source gave more than the #{size} bytes it declared.")
        end

        skip = max(0, offset - (count - byte_size(chunk)))

        rest =
          cond do
            skip == 0 -> [chunk]
            skip < byte_size(chunk) -> [binary_part(chunk, skip, byte_size(chunk) - skip)]
            true -> []
          end

        # A request is whole with the bytes declared, so the last go once the
        # source has ended.
        if count == size, do: {[], {count, last ++ rest}}, else: {rest, {count, last}}
      end,
      fn {count, last} ->
        if size != nil and count != size do
          raise Context.make_error(ctx, "binary_source_refused",
            "A stream source gave #{count} of the #{size} bytes it declared.")
        end

        {last, {count, last}}
      end,
      fn _ -> :ok end
    )
  end

  defmodule Reader do
    # A download as it arrives, one chunk in memory. Its last read verifies
    # the length and the digest; it does not resume.
    defstruct [:chunks, :transfer, :failed]

    def info(%__MODULE__{transfer: t}), do: Voxgig.Struct.getprop(t, "info")

    # Halting the reader releases the connection unread.
    def cancel(%__MODULE__{transfer: t}) do
      cancel = Voxgig.Struct.getprop(t, "cancel")
      if is_function(cancel, 0), do: cancel.()
      :ok
    end
  end

  def readable(chunks, transfer, failed) do
    tick = Voxgig.Struct.getprop(transfer, "tick")
    %Reader{chunks: Stream.concat(chunks, Stream.flat_map([:end], fn _ -> tick.(true) && [] end)), transfer: transfer,
      failed: failed}
  end

  # Where pipe() writes: a function called per chunk, or a Collectable. A
  # Collectable is taken at the first chunk or at the commit, so a pipe that
  # fails before then leaves it untouched, and is let go however pipe() ends.
  def sink(ctx, target) do
    cond do
      is_function(target, 1) ->
        %{state: nil, write: fn st, chunk -> target.(chunk); st end, commit: fn _ -> :ok end, abort: fn _ -> :ok end}

      target != nil and not is_function(target) and Collectable.impl_for(target) != nil ->
        taken = fn st -> st || Collectable.into(target) end

        %{
          state: nil,
          write: fn st, chunk -> {acc, collect} = taken.(st); {collect.(acc, {:cont, chunk}), collect} end,
          commit: fn st -> {acc, collect} = taken.(st); collect.(acc, :done) end,
          abort: fn
            nil -> :ok
            {acc, collect} -> collect.(acc, :halt)
          end
        }

      true ->
        raise Context.make_error(ctx, "binary_sink_required", "pipe() takes a function of one chunk or a Collectable.")
    end
  end
end

defimpl Enumerable, for: ProjectName.Feature.Binary.Plugin.Stream.Reader do
  def count(_r), do: {:error, __MODULE__}
  def member?(_r, _v), do: {:error, __MODULE__}
  def slice(_r), do: {:error, __MODULE__}
  def reduce(r, acc, fun), do: told(fn -> Enumerable.reduce(r.chunks, acc, fun) end, r.failed)

  defp told(run, failed) do
    case run.() do
      {:suspended, acc, cont} -> {:suspended, acc, fn a -> told(fn -> cont.(a) end, failed) end}
      other -> other
    end
  rescue
    e in ProjectName.Error -> reraise failed.(e), __STACKTRACE__
  end
end
