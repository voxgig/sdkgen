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
      open: fn octx -> read(octx, path, stat) end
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

  # Exactly the file named at construction, in chunks. Its type is read
  # again just before the open, which a FIFO would block, so the remaining
  # window is the platform's; the open handle is then checked.
  defp read(ctx, path, named) do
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
                {io, named.size}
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

  # The base inside the partial's name is cut so the whole fits a 255-byte name.
  defp part_name(file) do
    Path.join(Path.dirname(file), "." <> ProjectName.BinaryFeature.cut_utf8(Path.basename(file), 232) <> "." <>
      Base.encode16(:crypto.strong_rand_bytes(8), case: :lower) <> ".part")
  end

  # A temporary file beside the destination, owner-only from its creation:
  # it is made in a directory of its own that only the owner can enter, and
  # renamed beside the destination once narrowed, so no other user can ever
  # open it. It is moved into place whole or removed. Where the platform has
  # no file mode (Windows) the modes change nothing.
  def sink(ctx, file, opts) do
    part = part_name(file)
    private = Path.join(Path.dirname(file), "." <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower) <> ".tmp")
    made = fn r -> if r == :ok, do: :ok, else: raise(failed(ctx, "binary_path_refused", "The partial file cannot be created", elem(r, 1))) end

    io =
      try do
        made.(File.mkdir(private))
        made.(File.chmod(private, 0o700))
        inner = Path.join(private, "p")
        {r, io} = case File.open(inner, [:write, :exclusive, :binary, :raw]) do
          {:ok, io} -> {:ok, io}
          err -> {err, nil}
        end
        made.(r)

        try do
          made.(File.chmod(inner, 0o600))
          made.(File.rename(inner, part))
          io
        rescue
          e ->
            File.close(io)
            File.rm(inner)
            reraise e, __STACKTRACE__
        end
      after
        File.rmdir(private)
      end

    %{
      state: io,
      write: fn io, chunk ->
        case :file.write(io, chunk) do
          :ok -> io
          {:error, reason} -> raise failed(ctx, "binary_path_refused", "The download cannot be written", reason)
        end
      end,
      commit: fn io ->
        try do
          case :file.sync(io) do
            :ok -> :ok
            {:error, reason} -> raise failed(ctx, "binary_path_refused", "The download cannot be written", reason)
          end

          File.close(io)
          place(ctx, part, file, opts)
        rescue
          e ->
            File.close(io)
            File.rm(part)
            reraise e, __STACKTRACE__
        end
      end,
      abort: fn io ->
        File.close(io)
        File.rm(part)
        :ok
      end
    }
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
