# ProjectName SDK utility: clean

defmodule ProjectName.Clean do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Media, ResultBody, Utility}

  # Everything that leaves the pipeline passes through clean; inside it data
  # stays raw, so a hook can still read the header it must add to. See
  # docs/explanation/secret-redaction.md.

  @clean_maxdepth 32
  @clean_circular "[circular]"

  defp strof(v) do
    cond do
      is_binary(v) -> v
      is_number(v) -> to_string(v)
      is_atom(v) and v != nil -> to_string(v)
      true -> ""
    end
  end

  defp numof(v, _d) when is_number(v), do: trunc(v)
  defp numof(_v, d), do: d

  defp normkey(k), do: k |> strof() |> String.downcase() |> String.replace(~r/[-_]/, "")

  # The names a list of keys gives, each as a key is compared.
  defp splitkeys(keys), do: keys |> splitvalues() |> Enum.map(&normkey/1) |> Enum.reject(&(&1 == ""))

  # The strings a list option holds.
  @spec splitvalues(term()) :: [binary()]
  def splitvalues(values) do
    cond do
      S.islist(values) -> list_values(values) |> Enum.filter(&is_binary/1)
      is_list(values) -> Enum.filter(values, &is_binary/1)
      true -> []
    end
  end

  defp list_values(node) do
    if S.islist(node), do: Enum.map(H.entries(node), &elem(&1, 1)), else: []
  end

  defp count_opt(v, _dflt) when is_integer(v) and v >= 0, do: v
  defp count_opt(v, dflt) when is_float(v) and v >= 0, do: if(v == Float.floor(v), do: trunc(v), else: dflt)
  defp count_opt(_v, dflt), do: dflt

  # Each clean setting's default: the table's where the spec holds a type,
  # else the spec's.
  @spec clean_defaults() :: map()
  def clean_defaults do
    spec = ProjectName.Schema.optspec()

    S.jm(
      Enum.flat_map(["active", "keys", "values", "mask", "hint", "min"], fn key ->
        entry = ProjectName.Option.entry("clean." <> key)

        [key,
         if(is_map(entry) and Map.has_key?(entry, "default"),
           do: H.deep(entry["default"]),
           else: ProjectName.Option.walk(spec, ProjectName.Option.path("clean." <> key)))]
      end)
    )
  end

  # The clean registry: a struct node held on the context as `cleancfg`, whose
  # `values` stays MUTABLE after make_options - features register
  # what they resolve later.
  @spec make_clean_config(term()) :: map()
  def make_clean_config(cleanopts) do
    o = fn k -> if S.ismap(cleanopts), do: S.getprop(cleanopts, k), else: nil end
    mask = o.("mask")

    S.jm([
      "active", o.("active") != false,
      "keys", S.jt(splitkeys(o.("keys"))),
      "values", S.jt([]),
      "mask", if(is_binary(mask), do: mask, else: "[redacted]"),
      "hint", count_opt(o.("hint"), 0),
      "min", max(1, count_opt(o.("min"), 4))
    ])
  end

  # A context without a registry (make_error accepts a bare one) still masks
  # by the defaults.
  defp clean_config(ctx) do
    cfg = if S.ismap(ctx), do: S.getprop(ctx, "cleancfg"), else: nil
    if S.ismap(cfg), do: cfg, else: make_clean_config(clean_defaults())
  end

  # The encoded forms a value travels in.
  defp clean_forms(value) do
    j = S.jsonify(value)

    [value, Base.encode64(value), S.escurl(value), String.slice(j, 1, String.length(j) - 2)]
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  @spec clean_add_impl(Utility.vmap() | nil, term()) :: term()
  def clean_add_impl(ctx, value) do
    cfg = clean_config(ctx)
    minlen = numof(S.getprop(cfg, "min"), 4)

    if is_binary(value) and String.length(value) >= minlen and S.islist(S.getprop(cfg, "values")) do
      forms = Enum.filter(clean_forms(value), &(String.length(&1) >= minlen))

      # A registration reads the registry and writes a new one, so a request
      # in another process registering at once would drop it; they take turns.
      have = list_values(S.getprop(cfg, "values"))

      if Enum.any?(forms, &(&1 not in have)) do
        registering(fn -> publish(cfg, forms) end)
      end
    end

    nil
  end

  # Retried after a millisecond rather than after global's back-off sleep,
  # which grows to seconds; the lock is released if its holder dies.
  defp registering(fun) do
    case :global.trans({{__MODULE__, :clean_registry}, self()}, fun, [node()], 0) do
      :aborted ->
        Process.sleep(1)
        registering(fun)

      done ->
        done
    end
  end

  defp publish(cfg, forms) do
    have = list_values(S.getprop(cfg, "values"))
    add = Enum.reject(forms, &(&1 in have))

    # Longest first, so a value is never masked by a substring of itself.
    if add != [] do
      S.setprop(cfg, "values", S.jt(Enum.sort_by(have ++ add, &(-String.length(&1)))))
    end
  end

  defp mask_value(cfg, value) do
    hint = numof(S.getprop(cfg, "hint"), 0)
    mask = strof(S.getprop(cfg, "mask"))

    if hint > 0 and String.length(value) > 2 * hint do
      mask <> String.slice(value, -hint, hint)
    else
      mask
    end
  end

  defp clean_string(cfg, text) do
    Enum.reduce(list_values(S.getprop(cfg, "values")), text, fn value, out ->
      if is_binary(value) and String.contains?(out, value) do
        String.replace(out, value, mask_value(cfg, value))
      else
        out
      end
    end)
  end

  defp sensitive_key?(cfg, key) do
    if key == nil or is_number(key) do
      false
    else
      nk = normkey(key)
      Enum.any?(list_values(S.getprop(cfg, "keys")), fn k -> is_binary(k) and String.contains?(nk, k) end)
    end
  end

  # Every scalar under a sensitive name, at any depth and of any shape: a
  # credential mistyped as a map or a number is still a credential, and the
  # validation error that rejects it quotes it.
  @spec clean_add_sensitive(Utility.vmap() | nil, term(), boolean()) :: term()
  def clean_add_sensitive(ctx, val, under \\ false) do
    clean_add_sensitive_at(ctx, clean_config(ctx), val, under, 0, [])
  end

  defp clean_add_sensitive_at(ctx, cfg, val, under, depth, seen) do
    cond do
      val == nil or depth >= @clean_maxdepth ->
        nil

      is_binary(val) ->
        if under, do: clean_add_impl(ctx, val)

      is_number(val) ->
        if under, do: clean_add_impl(ctx, number_text(val))

      val in seen ->
        nil

      S.ismap(val) or S.islist(val) ->
        Enum.each(H.entries(val), fn {k, v} ->
          clean_add_sensitive_at(ctx, cfg, v, under or sensitive_key?(cfg, k), depth + 1, [val | seen])
        end)

      is_map(val) and not is_struct(val) ->
        Enum.each(val, fn {k, v} ->
          clean_add_sensitive_at(ctx, cfg, v, under or sensitive_key?(cfg, k), depth + 1, [val | seen])
        end)

      is_list(val) ->
        Enum.each(val, fn v -> clean_add_sensitive_at(ctx, cfg, v, under, depth + 1, [val | seen]) end)

      true ->
        nil
    end

    nil
  end

  defp number_text(n) when is_float(n) and abs(n) < 9.0e15 and n == trunc(n),
    do: Integer.to_string(trunc(n))

  defp number_text(n), do: to_string(n)

  # A registered value used as a property name is masked like any other
  # string; names that mask alike take a counter, so none is lost.
  defp clean_name(cfg, out, key) do
    key = strof(key)
    name = clean_string(cfg, key)
    taken = S.keysof(out)

    if name == key or name not in taken do
      name
    else
      i = Enum.find(Stream.iterate(1, &(&1 + 1)), fn i -> (name <> "#" <> Integer.to_string(i)) not in taken end)
      name <> "#" <> Integer.to_string(i)
    end
  end

  # The live bodies of this call that are bytes, each with its type: the
  # request body of a point the model marks binary, and a response body that
  # is bytes, unsized, since text read from it does not say how many bytes it
  # was. Text shorter than the registry accepts is not told from ordinary
  # text; it is measured in bytes, which does not walk an upload.
  defp binary_bodies(ctx, cfg) do
    ctx = if S.ismap(ctx), do: ctx, else: nil
    point = S.getprop(ctx, "point")
    minlen = numof(S.getprop(cfg, "min"), 4)
    live = fn values ->
      Enum.reject(values, &(is_nil(&1) or (is_binary(&1) and byte_size(&1) < minlen and String.valid?(&1))))
    end

    body = S.getprop(point, "body")
    media = S.getprop(body, "media")
    response = S.getprop(ctx, "response")
    type = ResultBody.body_header(S.getprop(response, "headers"), "content-type")

    kind = S.getprop(body, "kind")
    spec = S.getprop(ctx, "spec")

    sent =
      if kind == "raw" and S.getprop(body, "binary") == true do
        raw = Map.get(S.getprop(ctx, "sources") || %{}, "$body") || Media.raw_body(S.getprop(ctx, "reqdata"))
        data = if is_struct(raw, ProjectName.BinarySource), do: raw.data, else: nil
        bodies = [S.getprop(spec, "body"), raw, data]
        [%{live: live.(bodies), type: if(is_binary(media), do: media, else: nil), sized: true}]
      else
        []
      end

    # An encoded multipart body, and a form body that carries a file: the
    # body is a binary here whatever it holds, so the point's kind decides.
    fields = S.getprop(body, "fields")
    files = S.islist(fields) and Enum.any?(H.entries(fields), fn {_, f} -> S.getprop(f, "binary") == true end)

    encoded =
      if kind == "multipart" or (kind == "form" and files) do
        ctype = ResultBody.body_header(S.getprop(spec, "headers"), "content-type")
        [%{live: live.([S.getprop(spec, "body")]), type: if(ctype == "", do: nil, else: ctype), sized: true}]
      else
        []
      end

    answered =
      if response != nil and Media.binary_response?(point, type) do
        text = S.getprop(S.getprop(ctx, "result"), "text")
        [%{live: live.([S.getprop(response, "body"), text]), type: if(type == "", do: nil, else: type), sized: false}]
      else
        []
      end

    Enum.reject(sent ++ encoded ++ answered, &(&1.live == []))
  end

  # Bytes are described, never copied (ADR-006): the kind, the size where it
  # is known, and the media type. A binary is the only carrier here, and it
  # is bytes only as a live body.
  defp describe_binary(val, bins) do
    case Enum.find(bins, &(val in &1.live)) do
      nil ->
        nil

      bin ->
        desc = S.jm(["binary$", "bytes"])
        if bin.sized, do: S.setprop(desc, "size", byte_size(val))
        if bin.type != nil, do: S.setprop(desc, "type", bin.type)
        desc
    end
  end

  # A masked plain-data COPY: functions dropped, cycles cut, an SDK error as
  # its code and message, and nothing shared with the live value, whose spec
  # must stay raw.
  defp clean_snapshot(cfg, bin, val, key, depth, seen) do
    cond do
      val == nil ->
        nil

      is_binary(val) ->
        if sensitive_key?(cfg, key),
          do: mask_value(cfg, val),
          else: describe_binary(val, bin) || clean_string(cfg, val)

      is_function(val) ->
        :__drop__

      is_number(val) or is_boolean(val) or is_atom(val) ->
        if sensitive_key?(cfg, key), do: S.getprop(cfg, "mask"), else: val

      depth >= @clean_maxdepth or val in seen ->
        @clean_circular

      sensitive_key?(cfg, key) ->
        S.getprop(cfg, "mask")

      S.ismap(val) ->
        out = S.jm([])

        Enum.each(H.entries(val), fn {k, v} ->
          c = clean_snapshot(cfg, bin, v, k, depth + 1, [val | seen])
          if c != :__drop__, do: S.setprop(out, clean_name(cfg, out, k), c)
        end)

        out

      S.islist(val) ->
        out = S.jt([])

        Enum.each(H.entries(val), fn {i, v} ->
          c = clean_snapshot(cfg, bin, v, i, depth + 1, [val | seen])
          S.setprop(out, S.size(out), if(c == :__drop__, do: nil, else: c))
        end)

        out

      match?(%ProjectName.Error{}, val) ->
        S.jm(["code", clean_code(cfg, val.code), "message", clean_string(cfg, strof(val.msg))])

      is_struct(val, ProjectName.BinarySource) ->
        ProjectName.BinarySource.to_data(val)

      is_struct(val, ProjectName.BodyPlan) ->
        ProjectName.BodyPlan.to_data(val)

      is_struct(val, ProjectName.BodyStream) ->
        ProjectName.BodyStream.to_data(val)

      is_struct(val, Stream) ->
        S.jm(["binary$", "stream"])

      is_exception(val) ->
        S.jm(["message", clean_string(cfg, Exception.message(val))])

      is_struct(val) ->
        clean_snapshot(cfg, bin, Map.from_struct(val), key, depth, seen)

      is_map(val) ->
        out = S.jm([])

        # Sorted, so colliding masked names number the same way every run.
        Enum.each(Enum.sort_by(val, fn {k, _} -> strof(k) end), fn {k, v} ->
          c = clean_snapshot(cfg, bin, v, k, depth + 1, [val | seen])
          if c != :__drop__, do: S.setprop(out, clean_name(cfg, out, k), c)
        end)

        out

      is_list(val) or is_tuple(val) ->
        items = if is_tuple(val), do: Tuple.to_list(val), else: val
        out = S.jt([])

        Enum.each(items, fn v ->
          c = clean_snapshot(cfg, bin, v, nil, depth + 1, [val | seen])
          S.setprop(out, S.size(out), if(c == :__drop__, do: nil, else: c))
        end)

        out

      true ->
        clean_string(cfg, inspect(val))
    end
  end

  defp clean_field(cfg, bin, v, key) do
    case clean_snapshot(cfg, bin, v, key, 1, []) do
      :__drop__ -> nil
      c -> c
    end
  end

  defp clean_code(cfg, code), do: if(is_binary(code), do: clean_string(cfg, code), else: code)

  # The error is a struct, so "in place" is a copy carrying the same ctx.
  defp clean_error(cfg, bin, err) do
    %{
      err
      | code: clean_code(cfg, err.code),
        msg: clean_string(cfg, strof(err.msg)),
        result: clean_field(cfg, bin, err.result, "result"),
        spec: clean_field(cfg, bin, err.spec, "spec"),
        resume: if(err.resume == nil, do: nil, else: ProjectName.Transfer.plain(clean_field(cfg, bin, err.resume, "resume")))
    }
  end

  @spec clean_impl(Utility.vmap() | nil, term()) :: term()
  def clean_impl(ctx, val) do
    cfg = clean_config(ctx)

    cond do
      S.getprop(cfg, "active") == false -> val
      is_binary(val) -> clean_string(cfg, val)
      match?(%ProjectName.Error{}, val) -> clean_error(cfg, binary_bodies(ctx, cfg), val)
      true -> clean_field(cfg, binary_bodies(ctx, cfg), val, nil)
    end
  end

  # An exception is immutable, so one that never passed through make_error (a
  # hook's, a fetcher's) leaves as a copy with its string fields cleaned; one
  # whose message still quotes a secret, from a field of another type, leaves
  # as a RuntimeError carrying the cleaned message.
  @spec clean_exception(Utility.vmap() | nil, Exception.t()) :: Exception.t()
  def clean_exception(ctx, e) do
    cfg = clean_config(ctx)

    cond do
      S.getprop(cfg, "active") == false -> e
      match?(%ProjectName.Error{}, e) -> clean_error(cfg, binary_bodies(ctx, cfg), e)
      true -> clean_foreign_exception(cfg, e)
    end
  end

  defp clean_foreign_exception(cfg, e) do
    copy =
      Enum.reduce(Map.from_struct(e), e, fn
        {k, v}, acc when is_binary(v) ->
          Map.put(acc, k, if(sensitive_key?(cfg, k), do: mask_value(cfg, v), else: clean_string(cfg, v)))

        _, acc ->
          acc
      end)

    text = Exception.message(copy)
    cleaned = clean_string(cfg, text)
    if cleaned == text, do: copy, else: RuntimeError.exception(cleaned)
  end

  # The explain map is the CALLER's node, so it is cleaned in place: what
  # they hold after the call is the cleaned record. With clean off,
  # explain.result is the live result make_error reads, so err is pruned
  # from a copy, with data of its own, since the entity holds the result's.
  @spec clean_explain(Utility.vmap()) :: term()
  def clean_explain(ctx) do
    ctrl = S.getprop(ctx, "ctrl")
    explain = if ctrl != nil, do: S.getprop(ctrl, "explain"), else: nil

    if S.ismap(explain) do
      cleaned = Utility.clean(ctx, explain)

      if S.ismap(cleaned) and cleaned != explain do
        live = S.getprop(explain, "fetchdef")
        copied = S.getprop(cleaned, "fetchdef")

        if S.ismap(live) and S.ismap(copied),
          do: S.setprop(cleaned, "fetchdef", sent_fetchdef(copied, live))

        Enum.each(S.keysof(explain), fn k -> S.delprop(explain, k) end)
        Enum.each(H.entries(cleaned), fn {k, v} -> S.setprop(explain, k, v) end)
      end

      er = S.getprop(explain, "result")

      if S.ismap(er) do
        kept = H.without(er, "err")
        if cleaned == explain, do: detach(kept)
        S.setprop(explain, "result", kept)
      end
    end

    nil
  end

  # A list result holds entities, whose data is their own.
  defp detach(result) do
    body = S.getprop(result, "body")
    if S.isnode(body), do: S.setprop(result, "body", S.clone(body))
    resdata = S.getprop(result, "resdata")
    if S.ismap(resdata), do: S.setprop(result, "resdata", S.clone(resdata))
  end

  # The body is serialised here, where clean cannot mask a field by its name,
  # so only its size is kept; explain.spec.body holds the payload. A record
  # cleaned before has no body left, and keeps the size it was given.
  defp sent_fetchdef(cleaned, live) do
    fetchdef = S.jm([])

    Enum.each(["url", "method", "headers"], fn key ->
      val = S.getprop(cleaned, key)
      if val != nil, do: S.setprop(fetchdef, key, val)
    end)

    body = S.getprop(live, "body")
    size = if is_binary(body), do: byte_size(body), else: S.getprop(live, "bodySize")
    if size != nil, do: S.setprop(fetchdef, "bodySize", size)
    fetchdef
  end

  # Whether a named value is a secret: by its name, or by a registered value
  # it holds. Answered with clean off too: a redirect asks, not a diagnostic.
  @spec clean_secret_impl(Utility.vmap() | nil, term(), term()) :: boolean()
  def clean_secret_impl(ctx, key, value) do
    cfg = clean_config(ctx)

    sensitive_key?(cfg, key) or
      (is_binary(value) and
         Enum.any?(list_values(S.getprop(cfg, "values")), &(is_binary(&1) and String.contains?(value, &1))))
  end
end
