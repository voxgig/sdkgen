# ProjectName SDK binary feature, fs plugin: path sources, save() and
# save_into(), atomic writes. The only code in this SDK that opens a file.

defmodule ProjectName.Feature.Binary.Plugin.Fs do
  alias ProjectName.{BinarySource, Context}

  @chunk 65536

  # Where a hard link cannot be made: the rename fallback.
  @no_link [:eperm, :enotsup, :eopnotsupp, :exdev, :enosys, :eacces]

  def plugin do
    %{
      name: "fs",
      source: &source/3,
      target: &target/3,
      directory: &directory/2,
      inside: &inside/3,
      sink: &sink/4,
      resume_part: &resume_part/3
    }
  end

  # A local file the caller named in their own code. The only reader of a
  # path in the SDK: a string anywhere else is content.
  def source(ctx, path, opts) do
    if not is_binary(path) or path == "" do
      raise Context.make_error(ctx, "binary_source_refused", "Binary.path() takes the path of a file.")
    end

    stat =
      case File.stat(path) do
        {:ok, %File.Stat{type: :regular} = st} ->
          st

        {:ok, _} ->
          raise Context.make_error(ctx, "binary_source_refused", "The path given to Binary.path() is not a file.")

        {:error, reason} ->
          raise failed(ctx, "binary_source_refused", "The file given to Binary.path() cannot be opened", reason)
      end

    name = ProjectName.Binary.opt(opts, :name)
    type = ProjectName.Binary.opt(opts, :type)

    %BinarySource{
      kind: "path",
      name: if(is_binary(name), do: name, else: Path.basename(path)),
      type: if(is_binary(type) and type != "", do: type, else: nil),
      size: stat.size,
      replayable: true,
      open: fn octx, offset -> read(octx, path, stat, offset) end
    }
  end

  # A filesystem failure as the SDK's error: a fixed message naming the
  # cause by its errno, never a path.
  defp failed(ctx, code, what, reason) do
    errno = if is_atom(reason), do: String.upcase(Atom.to_string(reason)), else: "Error"
    Context.make_error(ctx, code, what <> " (" <> errno <> ").")
  end

  # No inode on the platform (0) counts as the same file.
  defp same_file?(a, b), do: a.inode == 0 or b.inode == 0 or (a.inode == b.inode and a.major_device == b.major_device)

  # Exactly the file named at construction, in chunks, from an offset. Its
  # type is read again just before the open, which a FIFO would block, so the
  # remaining window is the platform's; the open handle is then checked.
  defp read(ctx, path, named, offset) do
    refuse = fn msg -> raise Context.make_error(ctx, "binary_source_refused", msg) end

    Stream.resource(
      fn ->
        case File.stat(path) do
          {:ok, %File.Stat{type: :regular}} -> :ok
          {:ok, _} -> refuse.("The path given to Binary.path() is no longer the file it named.")
          {:error, reason} -> raise failed(ctx, "binary_source_refused", "The file given to Binary.path() cannot be opened", reason)
        end

        io =
          case File.open(path, [:read, :binary]) do
            {:ok, io} -> io
            {:error, reason} -> raise failed(ctx, "binary_source_refused", "The file given to Binary.path() cannot be opened", reason)
          end

        case :file.read_file_info(io) do
          {:ok, info} ->
            st = File.Stat.from_record(info)

            cond do
              st.type != :regular or not same_file?(st, named) ->
                File.close(io)
                refuse.("The path given to Binary.path() is no longer the file it named.")

              st.size != named.size ->
                File.close(io)
                refuse.("The file given to Binary.path() changed size since it was named.")

              true ->
                at(ctx, io, offset)
                {io, named.size - offset}
            end

          {:error, reason} ->
            File.close(io)
            raise failed(ctx, "binary_source_refused", "The file given to Binary.path() cannot be read", reason)
        end
      end,
      fn
        {io, 0} ->
          {:halt, {io, 0}}

        {io, left} ->
          case :file.read(io, min(@chunk, left)) do
            {:ok, data} -> {[data], {io, left - byte_size(data)}}
            :eof -> refuse.("The file given to Binary.path() changed size since it was named.")
            {:error, reason} -> raise failed(ctx, "binary_source_refused", "The file given to Binary.path() cannot be read", reason)
          end
      end,
      fn {io, _} -> File.close(io) end
    )
  end

  defp at(_ctx, _io, 0), do: :ok

  defp at(ctx, io, offset) do
    case :file.position(io, offset) do
      {:ok, ^offset} ->
        :ok

      {:ok, _} ->
        File.close(io)
        raise Context.make_error(ctx, "binary_source_refused", "The file given to Binary.path() changed size since it was named.")

      {:error, reason} ->
        File.close(io)
        raise failed(ctx, "binary_source_refused", "The file given to Binary.path() cannot be read", reason)
    end
  end

  # The caller's destination, checked whole before any request: its
  # directory must be one, and a link, a directory or a special file there
  # is refused; an existing file is kept unless overwrite.
  def target(ctx, path, opts) do
    if not is_binary(path) or path == "" do
      raise Context.make_error(ctx, "binary_path_refused", "save() takes the path of the file to write.")
    end

    file = Path.expand(path)

    case File.stat(Path.dirname(file)) do
      {:ok, %File.Stat{type: :directory}} ->
        :ok

      {:ok, _} ->
        raise Context.make_error(ctx, "binary_path_refused", "The destination's directory is not a directory.")

      {:error, reason} ->
        raise failed(ctx, "binary_path_refused", "The destination's directory cannot be used", reason)
    end

    case File.lstat(file) do
      {:error, :enoent} ->
        if byte_size(Path.basename(file)) > 255,
          do: raise(failed(ctx, "binary_path_refused", "The destination cannot be inspected", :enametoolong)),
          else: file

      {:ok, %File.Stat{type: :regular}} ->
        if opts["overwrite"] == true,
          do: file,
          else: raise(exists(ctx))

      {:ok, %File.Stat{type: type}} ->
        raise Context.make_error(ctx, "binary_path_refused", "The destination is a " <>
          kind_name(type) <> ", which a download never writes through.")

      {:error, reason} ->
        raise failed(ctx, "binary_path_refused", "The destination cannot be inspected", reason)
    end
  end

  defp kind_name(:symlink), do: "link"
  defp kind_name(:directory), do: "directory"
  defp kind_name(_type), do: "special file"

  defp exists(ctx),
    do: Context.make_error(ctx, "binary_exists", "The destination exists; pass overwrite: true to replace it.")

  def directory(ctx, dir) do
    real = if is_binary(dir) and dir != "", do: realpath(dir), else: nil

    if real != nil and File.dir?(real),
      do: real,
      else: raise(Context.make_error(ctx, "binary_path_refused", "save_into() takes an existing directory."))
  end

  # The path with every link along it resolved.
  defp realpath(path), do: resolve(Path.split(Path.expand(path)), nil, 0)

  defp resolve([], acc, _n), do: acc

  defp resolve([part | rest], acc, n) do
    next = if acc == nil, do: part, else: Path.join(acc, part)

    case File.read_link(next) do
      {:ok, aim} when n < 40 -> resolve(Path.split(Path.expand(aim, acc || "/")) ++ rest, nil, n + 1)
      {:ok, _aim} -> nil
      _ -> resolve(rest, next, n)
    end
  end

  # A name joined to the directory, which the result must stay inside.
  def inside(ctx, dir, name) do
    file = Path.join(dir, name)

    if name in ["", ".", ".."] or Path.dirname(file) != dir or Path.basename(file) != name do
      raise Context.make_error(ctx, "binary_path_refused", "The file name does not stay inside the directory.")
    end

    file
  end

  # The start of every partial of a destination, so a token's partial
  # belongs to one destination.
  defp part_prefix(file), do: "." <> ProjectName.BinaryFeature.cut_utf8(Path.basename(file), 232) <> "."

  # The base inside the partial's name is cut so the whole fits a 255-byte name.
  defp part_name(file) do
    Path.join(Path.dirname(file), part_prefix(file) <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower) <> ".part")
  end

  # What follows a destination's prefix in the name of its partial.
  @part_tail ~r/^[0-9a-f]{16}\.part\z/

  defp info(target) do
    case :file.read_file_info(target) do
      {:ok, i} -> {:ok, File.Stat.from_record(i)}
      err -> err
    end
  end

  defp lstat(path) do
    case :file.read_link_info(path) do
      {:ok, i} -> {:ok, File.Stat.from_record(i)}
      err -> err
    end
  end

  defp close(io) do
    :file.close(io)
    :ok
  rescue
    _ -> :ok
  end

  # The partial a resume token names, checked on the open handle: this
  # destination's own, a regular file with one name, holding the bytes the
  # token binds. Erlang opens no file without following a link and has no
  # getuid: the name is read before and after the open and must be the same
  # file, and the owner is not compared.
  def resume_part(ctx, file, token) do
    refused = fn why -> Context.make_error(ctx, "binary_resume_invalid", "The resume token does not fit this download: " <> why <> ".") end
    alone = "its partial file is not a file of this download alone"
    name = token["part"]
    prefix = part_prefix(file)

    if not is_binary(name) or not String.starts_with?(name, prefix) or
         not Regex.match?(@part_tail, binary_part(name, byte_size(prefix), byte_size(name) - byte_size(prefix))) do
      raise refused.("it names no partial file of this destination")
    end

    part = Path.join(Path.dirname(file), name)

    case lstat(part) do
      {:ok, %File.Stat{type: :regular, links: 1}} -> :ok
      {:ok, _} -> raise refused.(alone)
      {:error, reason} -> raise refused.("its partial file cannot be opened (" <> errno(reason) <> ")")
    end

    io =
      case :file.open(part, [:read, :write, :raw, :binary]) do
        {:ok, io} -> io
        {:error, reason} -> raise refused.("its partial file cannot be opened (" <> errno(reason) <> ")")
      end

    try do
      stat =
        case info(io) do
          {:ok, st} -> st
          {:error, reason} -> raise refused.("its partial file cannot be opened (" <> errno(reason) <> ")")
        end

      if stat.type != :regular or stat.links != 1, do: raise(refused.(alone))

      case lstat(part) do
        {:ok, %File.Stat{type: :regular} = named} -> if not same_file?(named, stat), do: raise(refused.(alone))
        _ -> raise refused.(alone)
      end

      if stat.size != token["offset"] do
        raise refused.("its partial file holds #{stat.size} bytes, not #{token["offset"]}")
      end

      hash = hash_range(io, 0, stat.size, :crypto.hash_init(:sha256))

      if Base.encode64(:crypto.hash_final(hash)) != token["sha256"] do
        raise refused.("its partial file does not hold the bytes it was kept with")
      end

      %{part: part, io: io, id: stat, size: stat.size, hash: hash, close: fn -> close(io) end}
    rescue
      e ->
        close(io)
        reraise e, __STACKTRACE__
    end
  end

  defp errno(reason), do: if(is_atom(reason), do: String.upcase(Atom.to_string(reason)), else: "Error")

  defp hash_range(_io, at, size, hash) when at >= size, do: hash

  defp hash_range(io, at, size, hash) do
    case :file.pread(io, at, min(@chunk, size - at)) do
      {:ok, data} -> hash_range(io, at + byte_size(data), size, :crypto.hash_update(hash, data))
      _ -> hash
    end
  end

  # A partial beside the destination, fresh or kept, moved into place whole,
  # removed, or kept for a resume; a running SHA-256 of what it holds binds a
  # token. Only the file this sink wrote is ever moved into place or removed.
  def sink(ctx, file, opts, kept \\ nil) do
    {part, io, id} = if kept != nil, do: {kept.part, kept.io, kept.id}, else: fresh(ctx, file)
    writing = fn reason -> failed(ctx, "binary_path_refused", "The download cannot be written", reason) end
    # Replaced only by this SDK's own tests, to fail a write, a cut, a sync or
    # a close.
    write_at = Process.get({__MODULE__, :write}, &:file.pwrite/3)
    cut_at = Process.get({__MODULE__, :truncate}, &cut/2)
    sync_at = Process.get({__MODULE__, :sync}, &:file.sync/1)
    close_at = Process.get({__MODULE__, :close}, &:file.close/1)

    ours = fn path ->
      case lstat(path) do
        {:ok, %File.Stat{type: :regular} = now} -> same_file?(now, id)
        _ -> false
      end
    end

    replaced = fn ->
      Context.make_error(ctx, if(kept == nil, do: "binary_path_refused", else: "binary_resume_invalid"),
        "The partial file was replaced while it was written.")
    end

    abort = fn _st ->
      close(io)
      if ours.(part), do: File.rm(part)
      :ok
    end

    %{
      state: %{pos: if(kept == nil, do: 0, else: kept.size), hash: if(kept == nil, do: :crypto.hash_init(:sha256), else: kept.hash)},
      part: Path.basename(part),
      # What the file holds: a write that fails cannot hand back its state.
      size: fn _st ->
        case info(io) do
          {:ok, %File.Stat{size: size}} -> size
          _ -> nil
        end
      end,
      write: fn st, chunk ->
        case write_at.(io, st.pos, chunk) do
          :ok ->
            %{st | pos: st.pos + IO.iodata_length(chunk), hash: :crypto.hash_update(st.hash, chunk)}

          {:error, reason} ->
            # A chunk is kept whole or not at all. pwrite does not say how much
            # it wrote, so the partial is cut back whatever it holds.
            cut_at.(io, st.pos)
            raise writing.(reason)
        end
      end,
      truncate: fn st ->
        case cut_at.(io, 0) do
          :ok -> %{st | pos: 0, hash: :crypto.hash_init(:sha256)}
          {:error, reason} -> raise writing.(reason)
        end
      end,
      sha256: fn st -> Base.encode64(:crypto.hash_final(st.hash)) end,
      # The partial's bytes so far, for a digest carried over from a token.
      read: fn st ->
        Stream.unfold(0, fn at ->
          if at >= st.pos do
            nil
          else
            case :file.pread(io, at, min(@chunk, st.pos - at)) do
              {:ok, data} -> {data, at + byte_size(data)}
              _ -> nil
            end
          end
        end)
      end,
      keep: fn _st ->
        :file.sync(io)
        close(io)
      end,
      commit: fn _st ->
        try do
          # A close that fails has still let the handle go: the abort's own
          # close answers that it is closed.
          with :ok <- sync_at.(io), :ok <- close_at.(io) do
            :ok
          else
            {:error, reason} -> raise writing.(reason)
          end

          if not ours.(part), do: raise(replaced.())
          place(ctx, part, file, opts)

          if not ours.(file) do
            File.rm(file)
            raise replaced.()
          end

          :ok
        rescue
          e ->
            abort.(nil)
            reraise e, __STACKTRACE__
        end
      end,
      abort: abort
    }
  end

  defp cut(io, at) do
    with {:ok, _} <- :file.position(io, at), do: :file.truncate(io)
  end

  # Owner-only from its creation: made in a directory only the owner can
  # enter, and renamed beside the destination once narrowed. Where the
  # platform has no file mode (Windows) the modes change nothing.
  defp fresh(ctx, file) do
    part = part_name(file)
    private = Path.join(Path.dirname(file), "." <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower) <> ".tmp")
    made = fn r -> if r == :ok, do: :ok, else: raise(failed(ctx, "binary_path_refused", "The partial file cannot be created", elem(r, 1))) end

    try do
      made.(File.mkdir(private))
      made.(File.chmod(private, 0o700))
      inner = Path.join(private, "p")
      {r, io} = case :file.open(inner, [:read, :write, :exclusive, :binary, :raw]) do
        {:ok, io} -> {:ok, io}
        err -> {err, nil}
      end
      made.(r)

      try do
        made.(File.chmod(inner, 0o600))
        {:ok, id} = info(io)
        made.(File.rename(inner, part))
        {part, io, id}
      rescue
        e ->
          close(io)
          File.rm(inner)
          reraise e, __STACKTRACE__
      end
    after
      File.rmdir(private)
    end
  end

  defp place(ctx, part, file, opts) do
    moved = fn r -> if r == :ok, do: :ok, else: raise(failed(ctx, "binary_path_refused", "The download cannot be moved into place", elem(r, 1))) end

    if opts["overwrite"] == true do
      case File.lstat(file) do
        {:ok, %File.Stat{type: type}} when type != :regular ->
          raise Context.make_error(ctx, "binary_path_refused", "The destination became a link or a directory.")

        _ ->
          moved.(File.rename(part, file))
      end
    else
      case File.ln(part, file) do
        :ok ->
          File.rm(part)

        {:error, :eexist} ->
          raise exists(ctx)

        {:error, reason} ->
          # No hard links here: check, then rename.
          if reason not in @no_link, do: moved.({:error, reason})
          if match?({:ok, _}, File.lstat(file)), do: raise(exists(ctx))
          moved.(File.rename(part, file))
      end
    end
  end
end
