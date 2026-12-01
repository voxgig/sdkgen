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
      sink: &sink/3
    }
  end

  # A local file the caller named in their own code. The only reader of a
  # path in the SDK: a string anywhere else is content.
  def source(ctx, path, opts) do
    if not is_binary(path) or path == "" do
      raise Context.make_error(ctx, "binary_source_refused", "Binary.path() takes the path of a file.")
    end

    size =
      case File.stat(path) do
        {:ok, %File.Stat{type: :regular, size: size}} ->
          size

        {:ok, _} ->
          raise Context.make_error(ctx, "binary_source_refused", "The path given to Binary.path() is not a file.")

        _ ->
          raise Context.make_error(ctx, "binary_source_refused", "The file given to Binary.path() cannot be read.")
      end

    name = ProjectName.Binary.opt(opts, :name)
    type = ProjectName.Binary.opt(opts, :type)

    %BinarySource{
      kind: "path",
      name: if(is_binary(name), do: name, else: Path.basename(path)),
      type: if(is_binary(type) and type != "", do: type, else: nil),
      size: size,
      replayable: true,
      open: fn octx -> read(octx, path, size) end
    }
  end

  # Exactly the size named at construction, in chunks; a file that changed
  # size since is refused.
  defp read(ctx, path, size) do
    changed = fn ->
      Context.make_error(ctx, "binary_source_refused", "The file given to Binary.path() changed size since it was named.")
    end

    Stream.resource(
      fn ->
        {:ok, io} = File.open(path, [:read, :binary, :raw])

        case :file.read_file_info(io) do
          {:ok, info} when elem(info, 1) == size -> {io, size}
          _ -> File.close(io) && raise(changed.())
        end
      end,
      fn
        {io, 0} ->
          {:halt, {io, 0}}

        {io, left} ->
          case :file.read(io, min(@chunk, left)) do
            {:ok, data} -> {[data], {io, left - byte_size(data)}}
            _ -> raise changed.()
          end
      end,
      fn {io, _} -> File.close(io) end
    )
  end

  # The caller's destination, checked before any request: a link or a
  # directory there is refused, and an existing file is kept unless overwrite.
  def target(ctx, path, opts) do
    if not is_binary(path) or path == "" do
      raise Context.make_error(ctx, "binary_path_refused", "save() takes the path of the file to write.")
    end

    file = Path.expand(path)

    case File.lstat(file) do
      {:error, :enoent} ->
        file

      {:ok, %File.Stat{type: :regular}} ->
        if opts["overwrite"] == true,
          do: file,
          else: raise(exists(ctx))

      {:ok, %File.Stat{type: type}} ->
        raise Context.make_error(ctx, "binary_path_refused", "The destination is a " <>
          kind_name(type) <> ", which a download never writes through.")

      {:error, reason} ->
        raise Context.make_error(ctx, "binary_path_refused", "The destination cannot be inspected (#{reason}).")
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

  # The base inside the partial's name is cut so the whole fits a 255-byte name.
  defp part_name(file) do
    Path.join(Path.dirname(file), "." <> cut_utf8(Path.basename(file), 232) <> "." <>
      Base.encode16(:crypto.strong_rand_bytes(8), case: :lower) <> ".part")
  end

  defp cut_utf8(text, max) do
    text
    |> String.codepoints()
    |> Enum.reduce_while({"", 0}, fn c, {out, n} ->
      n = n + byte_size(c)
      if n > max, do: {:halt, {out, n}}, else: {:cont, {out <> c, n}}
    end)
    |> elem(0)
  end

  # A temporary file beside the destination, created afresh and owner-only,
  # moved into place whole or removed. Where the platform has no file mode
  # (Windows) the chmod changes nothing and exclusive creation still holds.
  def sink(ctx, file, opts) do
    part = part_name(file)
    {:ok, io} = File.open(part, [:write, :exclusive, :binary, :raw])
    File.chmod(part, 0o600)

    %{
      state: io,
      write: fn io, chunk ->
        :ok = :file.write(io, chunk)
        io
      end,
      commit: fn io ->
        :ok = :file.sync(io)
        File.close(io)
        place(ctx, part, file, opts)
      end,
      abort: fn io ->
        File.close(io)
        File.rm(part)
        :ok
      end
    }
  end

  defp place(ctx, part, file, opts) do
    if opts["overwrite"] == true do
      case File.lstat(file) do
        {:ok, %File.Stat{type: type}} when type != :regular ->
          raise Context.make_error(ctx, "binary_path_refused", "The destination became a link or a directory.")

        _ ->
          :ok = File.rename(part, file)
      end
    else
      case File.ln(part, file) do
        :ok ->
          File.rm(part)

        {:error, :eexist} ->
          raise exists(ctx)

        {:error, reason} ->
          # No hard links here: check, then rename.
          if reason not in @no_link, do: raise(File.Error, reason: reason, action: "link", path: file)
          if match?({:ok, _}, File.lstat(file)), do: raise(exists(ctx))
          :ok = File.rename(part, file)
      end
    end
  end
end
