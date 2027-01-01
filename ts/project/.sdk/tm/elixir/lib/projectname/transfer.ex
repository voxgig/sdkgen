# ProjectName SDK file transfers: what a request that moves a slot's bytes
# is held to beyond a record request: the redirect rule for other origins,
# connect and idle limits, a resend only from a reopen, and the bytes moved.

defmodule ProjectName.Transfer do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Origin}
  alias ProjectName.Option, as: O

  @connect 10000
  @idle 30000
  @loopback ["127.0.0.1", "[::1]", "::1", "localhost"]
  @idempotent ["GET", "HEAD", "OPTIONS", "PUT", "DELETE", "TRACE"]

  # The shortest text in a URL's query that is taken for a secret by its length.
  @secret_length 16

  # The transfer record a request carries: the fetch definition's mark, else
  # the call's own.
  def of(ctx, fetchdef \\ nil) do
    [S.getprop(fetchdef, "transfer"), S.getprop(ctx, "transfer"), S.getprop(S.getprop(ctx, "ctrl"), "transfer")]
    |> Enum.find(&S.ismap/1)
  end

  defp feature_options(ctx), do: O.feature_options(ctx, "binary")

  @safe 9_007_199_254_740_991

  def safe, do: @safe

  # Every numeric option: a whole number from `min` to 2^53 - 1, else the
  # fallback, never "no limit".
  def numeric_option(v, fallback, min \\ 0)
  def numeric_option(v, _fallback, min) when is_integer(v) and v >= min and v <= @safe, do: v

  def numeric_option(v, fallback, min) when is_float(v) do
    if v == Float.round(v) and v >= min and v <= @safe, do: trunc(v), else: fallback
  end

  def numeric_option(_v, fallback, _min), do: fallback

  # Zero switches a limit off.
  def limits(ctx) do
    o = feature_options(ctx)
    %{connect: numeric_option(S.getprop(o, "connect"), @connect), idle: numeric_option(S.getprop(o, "idle"), @idle)}
  end

  def header(headers, name) do
    if S.ismap(headers) do
      Enum.find_value(H.entries(headers), "", fn {k, v} ->
        if String.downcase(to_string(k)) == name, do: to_string(v)
      end)
    else
      ""
    end
  end

  # A numeric header: nil where it is not all digits, :unfit where it does
  # not fit a safe integer.
  def header_integer(headers, name), do: integer_text(header(headers, name))

  def integer_text(text) do
    v = String.trim(text)

    cond do
      not Regex.match?(~r/^[0-9]+\z/, v) -> nil
      String.to_integer(v) > @safe -> :unfit
      true -> String.to_integer(v)
    end
  end

  def content_range(header) do
    case Regex.run(~r/^bytes ([0-9]+)-([0-9]+)\/([0-9]+|\*)\z/, to_string(header)) do
      [_, a, b, t] ->
        first = String.to_integer(a)
        last = String.to_integer(b)
        total = if t == "*", do: nil, else: String.to_integer(t)

        cond do
          first > @safe or last > @safe or (total != nil and total > @safe) -> nil
          first > last -> nil
          total != nil and last >= total -> nil
          true -> %{first: first, last: last, total: total}
        end

      _ ->
        nil
    end
  end

  def range_answered?(nil, _answered), do: false
  def range_answered?(_asked, nil), do: false

  def range_answered?(%{"last" => n}, %{first: first, last: last, total: total}) when n != nil,
    do: total != nil and last == total - 1 and first == max(0, total - n)

  def range_answered?(%{"start" => start, "length" => length}, %{first: first, last: last, total: total}),
    do: first == start and last == if(total == nil, do: start + length - 1, else: min(start + length - 1, total - 1))

  def range_answered?(_asked, _answered), do: false

  # The codings an answer lists, "" where it lists none but identity.
  def content_coding(headers) do
    header(headers, "content-encoding")
    |> String.split(",")
    |> Enum.map(&String.downcase(String.trim(&1)))
    |> Enum.reject(&(&1 in ["", "identity"]))
    |> Enum.join(", ")
  end

  def essence(type), do: (type || "") |> to_string() |> String.split(";") |> hd() |> String.trim() |> String.downcase()

  # A declared type, or a `type/*` or `*/*` pattern, that the answered one is.
  def declared_type?(point, answered) do
    res = S.getprop(point, "response")
    alts = S.getprop(res, "alternatives")
    others = if S.islist(alts), do: Enum.map(H.entries(alts), fn {_, a} -> S.getprop(a, "media") end), else: []
    declared = [S.getprop(res, "media") | others] |> Enum.map(&essence/1) |> Enum.reject(&(&1 == ""))

    answered != "" and
      Enum.any?(declared, fn media ->
        media == answered or media == "*/*" or
          (String.ends_with?(media, "/*") and String.starts_with?(answered, String.slice(media, 0..-2//1)))
      end)
  end

  # Only a 200, or a 206, carries a file; anything else is its status error.
  def answered_status(ctx, response) do
    status = S.getprop(response, "status")

    if status not in [200, 206] do
      text = S.getprop(response, "status_text") || S.getprop(response, "statusText") || ""
      raise Context.make_error(ctx, "request_status", "request: " <> to_string(status) <> ": " <> to_string(text))
    end

    status
  end

  # The coding, then the type, of an answer that carries a file: its type's
  # essence, or a refusal.
  def answered_file(ctx, headers, identity) do
    coded = content_coding(headers)

    if identity and coded != "" do
      raise Context.make_error(ctx, "binary_type_unexpected", "The server answered a file compressed (content-encoding " <>
        coded <> "), which a file transfer never decodes.")
    end

    type = essence(header(headers, "content-type"))
    point = S.getprop(ctx, "point")

    if not declared_type?(point, type) do
      raise Context.make_error(ctx, "binary_type_unexpected", "The server answered " <>
        if(type == "", do: "no media type", else: type) <> " where the operation declares " <>
        essence(S.getprop(S.getprop(point, "response"), "media")) <> ".")
    end

    type
  end

  # More than declared as it arrives; short of it at the end.
  def length_failure(_ctx, _count, nil, _ended), do: nil

  def length_failure(ctx, count, length, false) when count > length,
    do: Context.make_error(ctx, "binary_truncated", "The server sent more than the #{length} bytes it declared.")

  def length_failure(ctx, count, length, true) when count != length,
    do: Context.make_error(ctx, "binary_truncated", "The server sent #{count} of the #{length} bytes it declared.")

  def length_failure(_ctx, _count, _length, _ended), do: nil

  # A body read that failed: the SDK's own refusal as it is, anything else
  # a truncated transfer whose cause is kept and never printed.
  def body_failure(ctx, err, count, total) do
    code = if match?(%ProjectName.Error{}, err), do: to_string(err.code), else: ""

    if String.starts_with?(code, "binary_") or code in ["timeout", "request_aborted"] do
      err
    else
      e = Context.make_error(ctx, "binary_truncated", "The transfer stopped after #{count}" <>
        if(total == nil, do: "", else: " of #{total}") <> " bytes.")

      %{e | cause: err}
    end
  end

  # A body's chunks, each pull's failure handed to `failed` to raise; a
  # body left unfinished is halted, which releases what holds it.
  def guarded(enum, failed) do
    Stream.resource(
      fn -> {:start, enum} end,
      fn
        :done ->
          {:halt, :done}

        {:raise, e} ->
          failed.(e)

        state ->
          step =
            try do
              case state do
                {:start, e} -> Enumerable.reduce(e, {:cont, nil}, fn x, _ -> {:suspend, x} end)
                {:cont, k} -> k.({:cont, nil})
              end
            rescue
              e -> {:failed, e}
            end

          case step do
            {:suspended, chunk, k} -> {[chunk], {:cont, k}}
            {:failed, e} -> {[], {:raise, e}}
            _ -> {:halt, :done}
          end
      end,
      fn
        {:cont, k} ->
          try do
            k.({:halt, nil})
          rescue
            _ -> :ok
          end

        _ ->
          :ok
      end
    )
  end

  # Lets an unread or abandoned body go.
  def cancel_body(response) do
    cancel = if S.ismap(response), do: S.getprop(response, "cancel")

    if is_function(cancel, 0) do
      try do
        cancel.()
      rescue
        _ -> :ok
      end
    end

    :ok
  end

  def hosts(ctx) do
    list = S.getprop(feature_options(ctx), "hosts")

    if S.islist(list) do
      for {_, h} <- H.entries(list), is_binary(h) and h != "", do: String.downcase(String.trim(h))
    else
      []
    end
  end

  def streamed?(body), do: body != nil and not is_binary(body) and Enumerable.impl_for(body) != nil

  # The fetch definition of another attempt: a stream's body only from its
  # reopen, never one buffered to make it so, and nil where it has none.
  def resend(fetchdef) do
    reopen = S.getprop(fetchdef, "reopen")

    cond do
      not streamed?(S.getprop(fetchdef, "body")) ->
        fetchdef

      is_function(reopen, 0) ->
        again = S.jm([])
        Enum.each(H.entries(fetchdef), fn {key, value} -> S.setprop(again, key, value) end)
        S.setprop(again, "body", reopen.())
        again

      true ->
        nil
    end
  end

  # A request that failed and cannot go again, with its failure as the cause.
  def body_spent(ctx, res, failure, again) do
    failed =
      cond do
        failure == nil -> "status #{S.getprop(res, "status")}"
        match?(%ProjectName.Error{}, failure) -> failure.msg
        is_exception(failure) -> Exception.message(failure)
        is_binary(failure) -> failure
        true -> S.stringify(failure)
      end

    err =
      Context.make_error(ctx, "binary_source_spent", "The request failed (" <> to_string(failed) <>
        ") and is not " <> again <> ": its body is a stream, which cannot be sent again.")

    %{err | cause: failure || res}
  end

  # A request that states no bytes is whole with its headers, so what its body
  # gives is read before they go: nil, or why the request cannot go.
  def check_empty(ctx, fetchdef) do
    body = S.getprop(fetchdef, "body")

    if is_struct(body, ProjectName.BodyStream) and
         header_integer(S.getprop(fetchdef, "headers"), "content-length") == 0 do
      S.setprop(fetchdef, "body", %{body | inner: []})
      read_out(ctx, body, S.getprop(fetchdef, "signal"), if(of(ctx, fetchdef) == nil, do: 0, else: limits(ctx).connect))
    end
  end

  # Reads a stream to its end in a process of its own, which the caller's
  # signal or `limit` milliseconds end: nil, or why it ended.
  def read_out(ctx, stream, signal, limit) do
    token = S.scope_token()

    task =
      Task.async(fn ->
        try do
          S.scope_join(token, fn -> Stream.run(stream) end)
          nil
        rescue
          e -> e
        catch
          kind, value -> %RuntimeError{message: "source #{kind}: #{inspect(value)}"}
        end
      end)

    read_until(ctx, task, signal, limit, 0)
  end

  defp read_until(ctx, task, signal, limit, waited) do
    case Task.yield(task, 50) do
      {:ok, failure} ->
        failure

      {:exit, reason} ->
        %RuntimeError{message: "source exit: #{inspect(reason)}"}

      nil ->
        cond do
          ProjectName.Feature.cancelled?(signal) ->
            Task.shutdown(task, :brutal_kill)
            Context.make_error(ctx, "request_aborted", "request aborted")

          limit > 0 and waited >= limit ->
            Task.shutdown(task, :brutal_kill)
            timeout_error(ctx, "connect", limit)

          true ->
            read_until(ctx, task, signal, limit, waited + 50)
        end
    end
  end

  def upload?(transfer, fetchdef),
    do: S.getprop(transfer, "direction") == "write" or S.getprop(fetchdef, "body") != nil

  # A method whose request may be sent again with the same effect, or one the
  # idempotency feature keyed.
  def idempotent?(ctx, fetchdef) do
    method = fetchdef |> S.getprop("method") |> H.or_("GET") |> to_string() |> String.upcase()
    key = O.feature_option(ctx, "idempotency", "header")
    key = String.downcase(if is_binary(key) and key != "", do: key, else: "idempotency-key")

    method in @idempotent or
      Enum.any?(H.entries(S.getprop(fetchdef, "headers")), fn {k, _} -> String.downcase(to_string(k)) == key end)
  end

  # The bytes a transfer moved, for a record of it; never the bytes
  # themselves. A stream is handed over, with no count.
  def moved(ctx) do
    t = of(ctx)

    cond do
      t == nil ->
        nil

      S.getprop(t, "streamed") == true ->
        %{slot: to_string(S.getprop(t, "slot") || ""), direction: to_string(S.getprop(t, "direction") || ""), streamed: true}

      true ->
        count = S.getprop(t, "count")
        body = if S.getprop(t, "direction") == "read", do: S.getprop(t, "bytes"), else: S.getprop(S.getprop(ctx, "spec"), "body")

        bytes =
          cond do
            is_number(count) -> count
            is_binary(body) -> byte_size(body)
            is_struct(body, ProjectName.BodyPlan) -> ProjectName.BodyPlan.size(body) || 0
            true -> 0
          end

        %{slot: to_string(S.getprop(t, "slot") || ""), direction: to_string(S.getprop(t, "direction") || ""), bytes: bytes}
    end
  end

  # What a capability URL holds that is a secret: the whole of it, its query,
  # and each value there that may be one.
  def capability_forms(ctx, url) do
    uri = URI.parse(url)
    query = uri.query || ""
    place = to_string(uri.host) <> port_part(uri) <> to_string(uri.path)
    pairs = for pair <- String.split(query, "&"), do: pair |> String.split("=", parts: 2) |> Enum.map(&decoded/1)
    values = for [name, value] <- pairs, secret_value?(ctx, name, value), do: value
    if query == "", do: [url, place], else: [url, place <> "?" <> query, query | values]
  end

  # As a form gives it: a plus sign is a space.
  defp decoded(text) do
    URI.decode_www_form(text)
  rescue
    ArgumentError -> text
  end

  # By its name, or as text too long for a word. A signed URL states plain
  # values too, such as `host` and `3600`, which a mask would hide wherever they
  # occur.
  defp secret_value?(ctx, name, value) do
    ProjectName.Utility.clean_secret(ctx, name, "") or
      (String.length(value) >= @secret_length and not String.match?(value, ~r/\s/) and
         not String.match?(value, ~r/\A(application|audio|font|image|message|model|multipart|text|video)\//))
  end

  # A capability URL on another origin is a secret of this call from the moment
  # it is seen.
  def register_capability(ctx, url),
    do: Enum.each(capability_forms(ctx, url), &ProjectName.Utility.clean_add_call(ctx, &1))

  # A Location an answer gives on another origin than the request's names a
  # resource there, such as an upload session: a capability from the moment
  # the answer arrives.
  def register_location(ctx, requested, response) do
    location = header(S.getprop(response, "headers"), "location")

    if location != "" do
      try do
        from = URI.parse(to_string(requested))
        to = URI.merge(from, location)
        if is_binary(from.host) and not same_origin?(to_string(from), to_string(to)),
          do: register_capability(ctx, to_string(to))
      rescue
        _ -> :ok
      end
    end

    :ok
  end

  defp port_part(%URI{port: port, scheme: scheme}) do
    if port == nil or URI.default_port(to_string(scheme)) == port, do: "", else: ":" <> Integer.to_string(port)
  end

  defp loopback?(uri), do: String.downcase(to_string(uri.host)) in @loopback

  # One origin, where each names one.
  def same_origin?(url, other), do: Origin.origin_of(url) == Origin.origin_of(other) and Origin.origin_of(url) != ""

  # Why a file transfer may not take a redirect hop, or nil.
  def hop_refusal(ctx, transfer, fetchdef, from_url, to_url) do
    from = URI.parse(from_url)
    to = URI.parse(to_url)
    hosts = hosts(ctx)
    host = String.downcase(to_string(to.host))
    listed = host in hosts or (host <> port_part(to)) in hosts or "#{host}:#{to.port}" in hosts

    cond do
      to.scheme not in ["http", "https"] -> "it leaves http and https"
      from.scheme == "https" and to.scheme == "http" -> "it leaves https for http"
      same_origin?(from_url, to_url) -> nil
      upload?(transfer, fetchdef) and not listed -> "an upload never follows a redirect to another origin"
      hosts != [] and not listed -> "its host is not one the binary feature's hosts option names"
      to.scheme == "http" and not listed and not (loopback?(from) and loopback?(to)) ->
        "another origin is reached only over https"
      true -> nil
    end
  end

  def redirect_refused(ctx, status, why) do
    Context.make_error(ctx, "binary_redirect_refused", "The file transfer was answered by a redirect (" <>
      to_string(status) <> ") that it does not follow: " <> why <> ".")
  end

  # A struct node as plain data: maps with string keys, and lists.
  def plain(v) do
    cond do
      S.ismap(v) -> Map.new(H.entries(v), fn {k, x} -> {to_string(k), plain(x)} end)
      S.islist(v) -> Enum.map(H.entries(v), fn {_, x} -> plain(x) end)
      is_map(v) and not is_struct(v) -> Map.new(v, fn {k, x} -> {to_string(k), plain(x)} end)
      is_list(v) -> Enum.map(v, &plain/1)
      true -> v
    end
  end

  @faults ["cut", "stall", "corrupt"]

  # Faults inside an answer's body, for a simulated network: the body fails
  # after N bytes, waits T ms after N bytes, or has byte N flipped. Each kind
  # applies to the next `times` answers (default 1) to a file transfer that
  # have a 2xx status and a body stream; any other answer passes untouched
  # and leaves the count as it was.
  def body_faults(spec, sleep) do
    left = S.jm([])

    Enum.each(@faults, fn kind ->
      fault = if S.ismap(spec), do: S.getprop(spec, kind)
      S.setprop(left, kind, if(S.ismap(fault), do: numeric_option(S.getprop(fault, "times"), 1), else: 0))
    end)

    fn ctx, res, fetchdef ->
      stream = if S.ismap(res), do: S.getprop(res, "stream")
      status = if S.ismap(res), do: S.getprop(res, "status")

      if not S.ismap(spec) or of(ctx, fetchdef) == nil or stream == nil or is_binary(stream) or
           not (is_integer(status) and status >= 200 and status < 300) do
        res
      else
        apply =
          for kind <- @faults, (n = S.getprop(left, kind)) > 0, into: %{} do
            S.setprop(left, kind, n - 1)
            {kind, S.getprop(spec, kind)}
          end

        if apply != %{}, do: S.setprop(res, "stream", faulty(ctx, stream, apply, sleep))
        res
      end
    end
  end

  # Each chunk split at the marks, so a cut or a stall falls on its byte;
  # the actions run as the body is read.
  defp faulty(ctx, stream, apply, sleep) do
    num = fn kind, key -> if apply[kind] == nil, do: nil, else: numeric_option(S.getprop(apply[kind], key), 0) end
    f = %{cut: num.("cut", "after"), stall: num.("stall", "after"), corrupt: num.("corrupt", "at"),
      ms: num.("stall", "ms") || 0}
    marks = Enum.reject([f.cut, f.stall], &is_nil/1)

    actions =
      Stream.transform(stream, fn -> {0, false} end,
        fn chunk, {at, stalled} ->
          {acts, at, stalled} = split(IO.iodata_to_binary(chunk), at, stalled, f, marks, [])
          {acts, {at, stalled}}
        end,
        fn {at, _} = st -> {if(f.cut != nil and f.cut <= at, do: [:cut], else: []), st} end,
        fn _ -> :ok end)

    out =
      Stream.flat_map(actions, fn
        {:piece, piece} -> [piece]
        {:sleep, ms} ->
          sleep.(ms)
          []

        :cut -> raise Context.make_error(ctx, "netsim_cut", "Simulated connection cut after #{f.cut} bytes")
      end)

    # A reducing function, so a struct node holds it as a value.
    fn acc, fun -> Enumerable.reduce(out, acc, fun) end
  end

  defp split("", at, stalled, _f, _marks, acts), do: {Enum.reverse(acts), at, stalled}

  defp split(chunk, at, stalled, f, marks, acts) do
    size = byte_size(chunk)

    if f.cut != nil and f.cut <= at do
      {Enum.reverse([:cut | acts]), at, stalled}
    else
      mark = marks |> Enum.filter(&(at < &1 and &1 < at + size)) |> Enum.min(fn -> nil end)
      n = if mark == nil, do: size, else: mark - at
      <<piece::binary-size(n), rest::binary>> = chunk

      piece =
        if f.corrupt != nil and at <= f.corrupt and f.corrupt < at + n do
          i = f.corrupt - at
          <<a::binary-size(i), b, c::binary>> = piece
          <<a::binary, Bitwise.bxor(b, 0xFF), c::binary>>
        else
          piece
        end

      {acts, stalled} =
        if f.stall != nil and not stalled and f.stall <= at, do: {[{:sleep, f.ms} | acts], true}, else: {acts, stalled}

      split(rest, at + n, stalled, f, marks, [{:piece, piece} | acts])
    end
  end

  def timeout_error(ctx, kind, ms) do
    err =
      Context.make_error(ctx, "timeout", "File transfer " <>
        if(kind == "connect", do: "did not start within its connect timeout", else: "moved no byte within its idle timeout") <>
        " of " <> Integer.to_string(trunc(ms)) <> "ms")

    %{err | timeout: %{"kind" => kind, "ms" => trunc(ms)}}
  end

  # A supplied fetch on a file transfer, under the transfer's limits: connect
  # until it returns (the call is all of it this side can see), then idle
  # between the chunks of the response stream it answers.
  def timed_supplied(ctx, sys_fetch, fullurl, fetchdef) do
    limits = limits(ctx)

    if of(ctx, fetchdef) == nil or (limits.connect <= 0 and limits.idle <= 0) do
      sys_fetch.(fullurl, fetchdef)
    else
      # Joins the call's struct scope, as the timeout feature's exchange does.
      token = S.scope_token()

      task =
        Task.async(fn ->
          try do
            {:ok, S.scope_join(token, fn -> sys_fetch.(fullurl, fetchdef) end)}
          rescue
            e -> {:raised, e, __STACKTRACE__}
          end
        end)

      wait = if limits.connect > 0, do: limits.connect, else: :infinity

      case Task.yield(task, wait) || Task.shutdown(task, :brutal_kill) do
        {:ok, {:ok, {res, err}}} -> {idle_stream(ctx, res, limits.idle), err}
        {:ok, {:raised, e, st}} -> reraise e, st
        {:exit, reason} -> {nil, inspect(reason)}
        nil -> {nil, timeout_error(ctx, "connect", limits.connect)}
      end
    end
  end

  # A response stream read in a process of its own, so a chunk that does not
  # come within `idle` fails the read waiting on it. A reader that stops
  # early stops the producer, which halts the stream and so releases it.
  defp idle_stream(_ctx, res, idle) when idle <= 0, do: res

  defp idle_stream(ctx, res, idle) do
    stream = if S.ismap(res), do: S.getprop(res, "stream")

    if stream == nil or is_binary(stream) do
      res
    else
      timed =
        Stream.resource(
          fn ->
            me = self()
            ref = make_ref()

            pid =
              spawn(fn ->
                try do
                  Enumerable.reduce(stream, {:cont, nil}, fn chunk, _ ->
                    send(me, {ref, :chunk, chunk})

                    receive do
                      {^ref, :more} -> {:cont, nil}
                      {^ref, :stop} -> {:halt, nil}
                    end
                  end)

                  send(me, {ref, :end})
                rescue
                  e -> send(me, {ref, :raised, e})
                end
              end)

            {ref, pid}
          end,
          fn {ref, pid} = st ->
            receive do
              {^ref, :chunk, chunk} ->
                send(pid, {ref, :more})
                {[chunk], st}

              {^ref, :end} ->
                {:halt, st}

              {^ref, :raised, e} ->
                raise e
            after
              idle -> raise timeout_error(ctx, "idle", idle)
            end
          end,
          fn {ref, pid} ->
            watch = Process.monitor(pid)
            send(pid, {ref, :stop})

            receive do
              {:DOWN, ^watch, _, _, _} -> :ok
            after
              1000 -> Process.exit(pid, :kill)
            end
          end
        )

      S.setprop(res, "stream", timed)
      res
    end
  end

  # Options as a map with string keys.
  def call_options(nil), do: %{}
  def call_options(opts) when is_list(opts), do: Map.new(opts, fn {k, v} -> {to_string(k), norm(v)} end)

  def call_options(opts) do
    cond do
      S.ismap(opts) -> Map.new(ProjectName.Helpers.entries(opts), fn {k, v} -> {to_string(k), norm(v)} end)
      is_map(opts) and not is_struct(opts) -> Map.new(opts, fn {k, v} -> {to_string(k), norm(v)} end)
      true -> %{}
    end
  end

  defp norm(v) when is_list(v) and v != [] do
    if Keyword.keyword?(v), do: call_options(v), else: v
  end

  defp norm(v) do
    if (is_map(v) and not is_struct(v)) or S.ismap(v), do: call_options(v), else: v
  end

  # One run of the entity's operation: the caller's control, with the
  # transfer beside its own keys.
  def run_op(c, arg, ctrl, transfer) do
    out = S.jm([])

    cond do
      S.ismap(ctrl) -> Enum.each(ProjectName.Helpers.entries(ctrl), fn {k, v} -> S.setprop(out, k, v) end)
      is_list(ctrl) or (is_map(ctrl) and not is_struct(ctrl)) ->
        Enum.each(ctrl, fn {k, v} -> S.setprop(out, to_string(k), v) end)
      true -> :ok
    end

    S.setprop(out, "transfer", transfer)
    mod = S.getprop(c.entity, "_module")
    apply(mod, String.to_existing_atom(c.op), [c.entity, arg, out])
  end

  @default_max 16_777_216

  # The bound on a body read into memory, a request's as well as an answer's.
  def max_buffer(ctx) do
    dflt = numeric_option(O.walk(ProjectName.Schema.optspec(), O.path("limit.buffer")), @default_max)
    numeric_option(O.option(ctx, O.entry("limit.buffer")), dflt)
  end
end
