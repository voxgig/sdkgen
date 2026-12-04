# ProjectName SDK utility
#
# The utility object is a struct map node whose members are closures — the
# exact registrar shape of the donor. Features wrap `utility.fetcher` (and
# may override any member) by setprop on this reference-stable node, so the
# whole pipeline observes the change. The module functions below dispatch
# through the node, preserving that override contract.

defmodule ProjectName.Utility do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Spec, Result, Response, Operation}
  # prepare_auth IS GENERATED, not templated: where the credential goes
  # (header | query | cookie, and under what name) is a fact about the API,
  # which apidef resolves into main.kit.info.security and a template cannot
  # express. It lives in ProjectName.PrepareAuth, emitted by
  # src/cmp/elixir/PrepareAuth_elixir.ts into lib/<app>/prepare_auth.ex.
  alias ProjectName.PrepareAuth

  @default_user_agent "PROJECTUSERAGENT"

  # Content type every GraphQL-over-HTTP request uses.
  @graphql_content_type "application/json"

  # ---- construction / registration ----------------------------------------

  def new do
    u = S.jm([])
    S.setprop(u, "struct", Voxgig.Struct)
    S.setprop(u, "custom", S.jm([]))

    reg = [
      {"clean", &clean_impl/2},
      {"clean_add", &clean_add_impl/2},
      {"clean_secret", &clean_secret_impl/3},
      {"done", &done_impl/1},
      {"make_error", &make_error_impl/2},
      {"feature_add", &feature_add_impl/2},
      {"feature_hook", &feature_hook_impl/2},
      {"feature_init", &feature_init_impl/2},
      {"fetcher", &fetcher_impl/3},
      {"make_fetch_def", &make_fetch_def_impl/1},
      {"make_context", &Context.new/2},
      {"make_options", &make_options_impl/1},
      {"make_request", &make_request_impl/1},
      {"make_response", &make_response_impl/1},
      {"make_result", &make_result_impl/1},
      {"make_point", &make_point_impl/1},
      {"make_spec", &make_spec_impl/1},
      {"make_url", &make_url_impl/1},
      {"param", &param_impl/2},
      {"prepare_auth", &PrepareAuth.prepare_auth_impl/1},
      {"prepare_body", &prepare_body_impl/1},
      {"prepare_headers", &prepare_headers_impl/1},
      {"prepare_method", &prepare_method_impl/1},
      {"prepare_params", &prepare_params_impl/1},
      {"prepare_path", &prepare_path_impl/1},
      {"prepare_query", &prepare_query_impl/1},
      {"graphql_body", &graphql_body_impl/1},
      {"graphql_errors", &graphql_errors_impl/1},
      {"result_basic", &result_basic_impl/1},
      {"result_body", &result_body_impl/1},
      {"result_headers", &result_headers_impl/1},
      {"transform_request", &transform_request_impl/1},
      {"transform_response", &transform_response_impl/1}
    ]

    Enum.each(reg, fn {k, f} -> S.setprop(u, k, f) end)

    # The body codecs this SDK was generated with; see codec/index.ex.
    codec = ProjectName.Codec.Index.codec()
    S.setprop(u, "codec", codec)
    S.setprop(u, "multipart_boundary", S.getprop(codec, "multipart_boundary"))
    u
  end

  defp u(ctx, name), do: S.getprop(S.getprop(ctx, "utility"), name)

  # ---- dispatch wrappers ---------------------------------------------------

  def feature_hook(ctx, name), do: u(ctx, "feature_hook").(ctx, name)
  def feature_add(ctx, f), do: u(ctx, "feature_add").(ctx, f)
  def feature_init(ctx, f), do: u(ctx, "feature_init").(ctx, f)
  def make_point(ctx), do: u(ctx, "make_point").(ctx)
  def make_spec(ctx), do: u(ctx, "make_spec").(ctx)
  def make_request(ctx), do: u(ctx, "make_request").(ctx)
  def make_response(ctx), do: u(ctx, "make_response").(ctx)
  def make_result(ctx), do: u(ctx, "make_result").(ctx)
  def make_error(ctx, err), do: u(ctx, "make_error").(ctx, err)
  def done(ctx), do: u(ctx, "done").(ctx)
  def make_fetch_def(ctx), do: u(ctx, "make_fetch_def").(ctx)
  def make_url(ctx), do: u(ctx, "make_url").(ctx)
  def make_options(ctx), do: u(ctx, "make_options").(ctx)
  def fetcher(ctx, url, fetchdef), do: u(ctx, "fetcher").(ctx, url, fetchdef)
  def param(ctx, pd), do: u(ctx, "param").(ctx, pd)
  def clean(ctx, v), do: u(ctx, "clean").(ctx, v)
  def clean_add(ctx, v), do: u(ctx, "clean_add").(ctx, v)

  # The shipped predicate where a caller-built utility carries none.
  def clean_secret(ctx, k, v) do
    f = u(ctx, "clean_secret")
    if S.isfunc(f), do: f.(ctx, k, v), else: clean_secret_impl(ctx, k, v)
  end

  def prepare_auth(ctx), do: u(ctx, "prepare_auth").(ctx)
  def prepare_body(ctx), do: u(ctx, "prepare_body").(ctx)
  def prepare_headers(ctx), do: u(ctx, "prepare_headers").(ctx)
  def prepare_method(ctx), do: u(ctx, "prepare_method").(ctx)
  def prepare_params(ctx), do: u(ctx, "prepare_params").(ctx)
  def prepare_path(ctx), do: u(ctx, "prepare_path").(ctx)
  def prepare_query(ctx), do: u(ctx, "prepare_query").(ctx)
  def graphql_body(ctx), do: u(ctx, "graphql_body").(ctx)
  def graphql_errors(ctx), do: u(ctx, "graphql_errors").(ctx)
  def result_basic(ctx), do: u(ctx, "result_basic").(ctx)
  def result_body(ctx), do: u(ctx, "result_body").(ctx)
  def result_headers(ctx), do: u(ctx, "result_headers").(ctx)
  def transform_request(ctx), do: u(ctx, "transform_request").(ctx)
  def transform_response(ctx), do: u(ctx, "transform_response").(ctx)

  # ---- helpers -------------------------------------------------------------

  defp opts_map(client) do
    o = S.clone(S.getprop(client, "options"))
    if S.ismap(o), do: o, else: S.jm([])
  end

  defp strv(v), do: if(is_binary(v), do: v, else: "")

  # ---- clean ---------------------------------------------------------------
  #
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

  defp splitkeys(keys) do
    strof(keys)
    |> String.split(~r/\s*,\s*/)
    |> Enum.map(&normkey/1)
    |> Enum.reject(&(&1 == ""))
  end

  def splitvalues(values) do
    cond do
      S.islist(values) -> list_values(values) |> Enum.filter(&is_binary/1)
      is_list(values) -> Enum.filter(values, &is_binary/1)
      true -> strof(values) |> String.split(~r/\s*,\s*/) |> Enum.reject(&(&1 == ""))
    end
  end

  defp list_values(node) do
    if S.islist(node), do: Enum.map(H.entries(node), &elem(&1, 1)), else: []
  end

  defp count_opt(v, dflt) do
    case Float.parse(strof(v)) do
      {n, ""} when n >= 0 -> trunc(Float.floor(n))
      _ -> dflt
    end
  end

  # The clean registry: a struct node held on the context as `cleancfg`, whose
  # `values` stays MUTABLE after make_options - features register
  # what they resolve later.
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
  # by the schema defaults.
  defp clean_config(ctx) do
    cfg = if S.ismap(ctx), do: S.getprop(ctx, "cleancfg"), else: nil

    if S.ismap(cfg) do
      cfg
    else
      make_clean_config(S.getprop(ProjectName.Schema.optspec(), "clean"))
    end
  end

  # The encoded forms a value travels in.
  defp clean_forms(value) do
    j = S.jsonify(value)

    [value, Base.encode64(value), S.escurl(value), String.slice(j, 1, String.length(j) - 2)]
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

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
  def clean_add_sensitive(ctx, val) do
    clean_add_sensitive_at(ctx, clean_config(ctx), val, false, 0, [])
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
    type = body_header(S.getprop(response, "headers"), "content-type")

    kind = S.getprop(body, "kind")
    spec = S.getprop(ctx, "spec")

    sent =
      if kind == "raw" and S.getprop(body, "binary") == true do
        raw = Map.get(S.getprop(ctx, "sources") || %{}, "$body") || raw_body(S.getprop(ctx, "reqdata"))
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
        ctype = body_header(S.getprop(spec, "headers"), "content-type")
        [%{live: live.([S.getprop(spec, "body")]), type: if(ctype == "", do: nil, else: ctype), sized: true}]
      else
        []
      end

    answered =
      if response != nil and binary_response?(point, type) do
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
  # from a copy.
  def clean_explain(ctx) do
    ctrl = S.getprop(ctx, "ctrl")
    explain = if ctrl != nil, do: S.getprop(ctrl, "explain"), else: nil

    if S.ismap(explain) do
      cleaned = clean(ctx, explain)

      if S.ismap(cleaned) and cleaned != explain do
        live = S.getprop(explain, "fetchdef")
        copied = S.getprop(cleaned, "fetchdef")

        if S.ismap(live) and S.ismap(copied),
          do: S.setprop(cleaned, "fetchdef", sent_fetchdef(copied, live))

        Enum.each(S.keysof(explain), fn k -> S.delprop(explain, k) end)
        Enum.each(H.entries(cleaned), fn {k, v} -> S.setprop(explain, k, v) end)
      end

      er = S.getprop(explain, "result")
      if S.ismap(er), do: S.setprop(explain, "result", without(er, "err"))
    end

    nil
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
  def clean_secret_impl(ctx, key, value) do
    cfg = clean_config(ctx)

    sensitive_key?(cfg, key) or
      (is_binary(value) and
         Enum.any?(list_values(S.getprop(cfg, "values")), &(is_binary(&1) and String.contains?(value, &1))))
  end

  # ---- features ------------------------------------------------------------

  def feature_hook_impl(ctx, name) do
    client = S.getprop(ctx, "client")

    if client != nil do
      features = S.getprop(client, "features")

      if is_list(features) do
        Enum.each(features, fn f ->
          method = S.getprop(f, name)
          if S.isfunc(method), do: method.(ctx)
        end)
      end
    end

    nil
  end

  def feature_add_impl(ctx, f) do
    client = S.getprop(ctx, "client")
    features = S.getprop(client, "features") || []

    fopts = S.getprop(f, "_options")
    fopts = if S.ismap(fopts), do: fopts, else: S.jm([])
    before = S.getprop(fopts, "__before__")
    after_ = S.getprop(fopts, "__after__")
    replace = S.getprop(fopts, "__replace__")

    final =
      if H.truthy(before) or H.truthy(after_) or H.truthy(replace) do
        idx =
          Enum.find_index(features, fn ef ->
            name = S.getprop(ef, "name")
            before == name or after_ == name or replace == name
          end)

        case idx do
          nil ->
            features ++ [f]

          i ->
            name = S.getprop(Enum.at(features, i), "name")

            cond do
              before == name -> List.insert_at(features, i, f)
              after_ == name -> List.insert_at(features, i + 1, f)
              true -> List.replace_at(features, i, f)
            end
        end
      else
        features ++ [f]
      end

    S.setprop(client, "features", final)
    nil
  end

  def feature_init_impl(ctx, f) do
    fname = S.getprop(f, "name")
    options = S.getprop(ctx, "options")

    fopts =
      if options != nil do
        feature_opts = S.getprop(options, "feature")

        if S.ismap(feature_opts) do
          fo = S.getprop(feature_opts, fname)
          if S.ismap(fo), do: fo, else: S.jm([])
        else
          S.jm([])
        end
      else
        S.jm([])
      end

    if S.getprop(fopts, "active") == true do
      init_fn = S.getprop(f, "init")
      if S.isfunc(init_fn), do: init_fn.(ctx, fopts)
    end

    nil
  end

  # ---- make_options --------------------------------------------------------

  # Public camelCase option key -> snake_case utility member name, or nil
  # when the key is not a public name (see make_options_impl).
  defp util_member(key) when is_binary(key) do
    if String.contains?(key, "_") do
      nil
    else
      String.replace(key, ~r/([A-Z])/, "_\\1") |> String.downcase()
    end
  end

  defp util_member(_key), do: nil

  def make_options_impl(ctx) do
    options = H.or_(S.getprop(ctx, "options"), S.jm([]))

    custom_utils = S.getprop(options, "utility")

    # Utility overrides from options.
    #
    # A key naming a real utility member REPLACES it; anything else is
    # attached as a custom extra. Shelving everything in `custom` - a map
    # nothing reads - made `utility: %{"fetcher" => ...}`, the documented
    # transport seam, a silent no-op here while ts honoured it.
    #
    # Only a PUBLIC name may replace. Option keys are camelCase, as ts spells
    # them, and members here are snake_case; public names carry no underscore,
    # so an underscore means the caller named something of their own -
    # possibly the internal spelling of a real member. `make_error` must stay
    # an extension, or a non-callable would break the error path on the next
    # request.
    if S.ismap(custom_utils) do
      utility = S.getprop(ctx, "utility")

      if utility != nil do
        custom = S.getprop(utility, "custom")

        Enum.each(S.keysof(custom_utils), fn k ->
          val = S.getprop(custom_utils, k)
          member = util_member(k)

          if member != nil and member != "custom" and
               S.getprop(utility, member) != nil do
            S.setprop(utility, member, val)
          else
            S.setprop(custom, k, val)
          end
        end)
      end
    end

    # `auth` nil is the documented way to disable auth outright, and
    # prepare_auth honours it before it ever reads the apikey. It cannot
    # survive validate: a stored null reads as "no value", so the optspec's
    # `auth` default fires and the suppression silently becomes "use default
    # auth" - transmitting the credential the caller withheld. Withhold the
    # key for validate, then put the nil back. Same fix as ts/js/go
    # makeOptions.
    #
    # keysof rather than S.haskey: haskey is `getprop(...) != nil`, which
    # collapses a stored null and so cannot tell an ABSENT auth from a
    # suppressed one. keysof lists the key either way.
    auth_suppressed =
      S.ismap(options) and "auth" in S.keysof(options) and
        S.getprop(options, "auth") == nil

    opts0 = S.clone(options)
    opts0 = if S.ismap(opts0), do: opts0, else: S.jm([])
    if auth_suppressed, do: S.delprop(opts0, "auth")

    # Feature add-order. options.feature may be given as an ordered LIST of
    # {name, active, ...opts} entries (list position = add order) or a
    # {name => {opts}} map. Normalize a list to a map (so merge/validate/init
    # are unchanged) and remember the explicit order; a map defaults to
    # test-first so the `test` mock transport is the base of the wrapper chain.
    feature_raw = S.getprop(opts0, "feature")

    explicit_order =
      if S.islist(feature_raw) and S.size(feature_raw) > 0 do
        fmap = S.jm([])

        order =
          Enum.reduce(0..(S.size(feature_raw) - 1), [], fn i, acc ->
            entry = S.getelem(feature_raw, i)
            nm = if S.ismap(entry), do: S.getprop(entry, "name"), else: nil

            if is_binary(nm) do
              fopts = S.clone(entry)
              S.delprop(fopts, "name")
              S.setprop(fmap, nm, fopts)
              acc ++ [nm]
            else
              acc
            end
          end)

        S.setprop(opts0, "feature", fmap)
        order
      else
        nil
      end

    config = H.or_(S.getprop(ctx, "config"), S.jm([]))
    co = S.getprop(config, "options")
    cfgopts = if S.ismap(co), do: co, else: S.jm([])

    feature_defaults(opts0, S.getprop(config, "feature"))

    mn = S.getpath(config, "main.name")
    sdkname = if is_binary(mn) and mn != "", do: mn, else: "SDK"

    # THE OPTION SPEC IS GENERATED, NOT WRITTEN HERE.
    #
    # `ProjectName.Schema.optspec/0` is built from the model:
    # `main.kit.optspec` for the standard options, plus one entry per
    # feature this target carries, taken from that feature's own
    # `config.options` / `config.optspec`. Editing this file to add an
    # option would put it back where it was — one of twenty hand-maintained
    # copies of a schema nothing cross-checked — so add it to the model
    # instead and every ported target validates it.
    optspec = ProjectName.Schema.optspec()

    # The secret registry exists BEFORE validation, fed from the raw input,
    # so the constructor's own rejection of a mistyped credential is clean
    # too. A shallow merge over the schema defaults: the clean block is flat.
    cleanraw = S.jm([])
    blocks = [S.getprop(optspec, "clean"), S.getprop(cfgopts, "clean"), S.getprop(opts0, "clean")]

    Enum.each(blocks, fn src ->
      if S.ismap(src), do: Enum.each(H.entries(src), fn {k, v} -> S.setprop(cleanraw, k, v) end)
    end)

    cleancfg = make_clean_config(cleanraw)
    cleanctx = S.jm(["cleancfg", cleancfg])

    clean_add_sensitive(cleanctx, secret_scan(opts0, ["clean"]))

    Enum.each([cfgopts, opts0], fn src ->
      Enum.each(splitvalues(S.getpath(src, "clean.values")), fn raw -> clean_add_impl(cleanctx, raw) end)
    end)

    # The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    scheme = auth_scheme(cleanctx, config, options, sdkname)
    scheme_auth = if scheme != nil, do: S.getprop(scheme, "auth"), else: nil

    cfgopts =
      if S.ismap(scheme_auth) do
        c = S.clone(cfgopts)
        S.setprop(c, "auth", scheme_auth)
        c
      else
        cfgopts
      end

    sys_fetch = S.getpath(opts0, "system.fetch")

    # CLONE the config side: `config` is a process-wide singleton
    # (ProjectName.Config.shared_config) and merge uses its nested nodes as
    # merge TARGETS, so without this one client's options (headers, server,
    # ...) are written into the shared config and inherited by every client
    # constructed afterwards.
    merged = S.merge(S.jt([S.jm([]), S.clone(cfgopts), opts0]))

    validated =
      try do
        S.validate(merged, given_optspec(optspec, merged))
      rescue
        e in Voxgig.Struct.Error ->
          reraise %Voxgig.Struct.Error{message: clean_impl(cleanctx, Exception.message(e))},
                  __STACKTRACE__
      end

    opts = if S.ismap(validated), do: validated, else: S.jm([])

    # Restore the suppression the optspec default would otherwise erase.
    if auth_suppressed, do: S.setprop(opts, "auth", nil)

    testmode =
      true == S.getpath(opts, "test.active") or
        true == S.getpath(opts, "feature.test.active")

    # A server named by the caller gives the base URL, unless the caller gave
    # one, and its own variables' defaults.
    wanted = S.getprop(options, "server")

    server =
      if is_binary(wanted) do
        servers = S.getprop(config, "servers")

        declared =
          if S.islist(servers) and S.size(servers) > 0 do
            0..(S.size(servers) - 1)
            |> Enum.map(fn i -> S.getelem(servers, i) end)
            |> Enum.filter(fn sv -> S.ismap(sv) and is_binary(S.getprop(sv, "name")) end)
          else
            []
          end

        named = Enum.find(declared, fn sv -> S.getprop(sv, "name") == wanted end)

        if named == nil do
          names = Enum.map(declared, fn sv -> S.getprop(sv, "name") end)

          raise ProjectName.Error,
            code: "server_unknown",
            sdk: "ProjectName",
            msg:
              clean_impl(
                cleanctx,
                "#{sdkname}: no server is named '#{wanted}': the API declares " <>
                  if(names == [], do: "none", else: Enum.join(names, ", "))
              )
        end

        givenbase = S.getprop(options, "base")

        if not (is_binary(givenbase) and givenbase != "") do
          S.setprop(opts, "base", S.getprop(named, "url"))
        end

        H.or_(S.getprop(named, "variables"), S.jm([]))
      else
        H.or_(S.getprop(opts, "server"), S.jm([]))
      end

    # Resolve a templated base URL (e.g. https://{tenant_id}.hanko.io).
    # Every placeholder must resolve to a non-empty value: from the server
    # variables. A placeholder that resolves to "" is a construction ERROR in
    # live mode - the URL cannot work - but in test mode substitutes the
    # deterministic value "test-<name>" so offline tests need no configuration.
    # The SDK constructor has no error return, so a missing required variable
    # RAISES: construction-time misconfiguration.
    base = S.getprop(opts, "base")

    if is_binary(base) and String.contains?(base, "{") do
      resolved =
        Regex.replace(~r/\{([A-Za-z0-9_]+)\}/, base, fn _match, name ->
          val = S.getprop(server, name)
          val = if is_binary(val), do: val, else: ""

          cond do
            val != "" ->
              val

            testmode ->
              "test-" <> name

            true ->
              raise ProjectName.Error,
                code: "server_var_required",
                sdk: "ProjectName",
                msg:
                  "#{sdkname}: the server variable '#{name}' is required: the API " <>
                    "base URL is '#{base}' - pass %{\"server\" => %{\"#{name}\" => " <>
                    "\"...\"}} in the SDK options"
          end
        end)

      S.setprop(opts, "base", resolved)
    end

    # An active feature is one this SDK generates, or one an extend instance
    # carries (station's adopt path): the constructor can add no other.
    cfgf = S.getprop(config, "feature")
    generated = if S.ismap(cfgf), do: Enum.sort(S.keysof(cfgf)), else: []
    ext = S.getprop(opts, "extend")

    extended =
      if S.islist(ext) and S.size(ext) > 0 do
        Enum.map(0..(S.size(ext) - 1), &S.getelem(ext, &1))
        |> Enum.filter(&S.ismap/1)
        |> Enum.map(&S.getprop(&1, "name"))
      else
        []
      end

    fopts = S.getprop(opts, "feature")
    fnames = if S.ismap(fopts), do: Enum.sort(S.keysof(fopts)), else: []

    unknown =
      Enum.find(fnames, fn fname ->
        fom = H.to_map(S.getprop(fopts, fname))

        fom != nil and S.getprop(fom, "active") == true and fname not in generated and
          fname not in extended
      end)

    if unknown != nil do
      raise ProjectName.Error,
        code: "feature_unknown",
        sdk: "ProjectName",
        msg:
          clean_impl(
            cleanctx,
            "#{sdkname}: no feature is named '#{unknown}': the SDK generates " <>
              if(generated == [], do: "none", else: Enum.join(generated, ", "))
          )
    end

    # Refused without the credential the scheme needs, unless auth is off,
    # the client is in test mode, or the secrets feature supplies it later.
    credential =
      H.or_(if(scheme != nil, do: S.getprop(scheme, "credential"), else: nil),
        S.getprop(config, "credential"))

    missing =
      if S.islist(credential) and S.size(credential) > 0 do
        0..(S.size(credential) - 1)
        |> Enum.map(fn i -> S.getelem(credential, i) end)
        |> Enum.filter(fn name ->
          val = if is_binary(name), do: S.getprop(opts, name), else: nil
          is_binary(name) and not (is_binary(val) and val != "")
        end)
      else
        []
      end

    if missing != [] and not auth_suppressed and not testmode and
         true != S.getpath(opts, "feature.secrets.active") do
      raise ProjectName.Error,
        code: "auth_required",
        sdk: "ProjectName",
        msg:
          clean_impl(
            cleanctx,
            "#{sdkname}: the API requires a credential: set the #{Enum.join(missing, " and ")} " <>
              "option#{if length(missing) > 1, do: "s", else: ""}, or, for a client that calls " <>
              "only endpoints needing no credential, pass %{\"auth\" => nil}"
          )
    end

    if scheme != nil and not auth_suppressed do
      optauth = S.getprop(opts, "auth")
      if S.ismap(optauth), do: S.setprop(optauth, "scheme", S.getprop(scheme, "name"))

      if "hmac" == S.getprop(scheme, "kind") and not testmode and
           true != S.getpath(opts, "feature.hmac.active") do
        raise ProjectName.Error,
          code: "hmac_inactive",
          sdk: "ProjectName",
          msg:
            clean_impl(
              cleanctx,
              "#{sdkname}: the auth scheme '#{S.getprop(scheme, "name")}' signs every request, " <>
                "and the hmac feature that signs " <>
                if("hmac" in generated,
                  do: "is not active: set feature.hmac.active, or",
                  else: "is not in this SDK:"
                ) <> " choose another scheme with auth.scheme"
            )
      end
    end

    if sys_fetch != nil do
      sysnode = S.getprop(opts, "system")

      if S.ismap(sysnode) do
        S.setprop(sysnode, "fetch", sys_fetch)
      else
        S.setprop(opts, "system", S.jm(["fetch", sys_fetch]))
      end
    end

    # Resolve the feature add-order: an explicit list order (above) wins, and
    # the names it leaves out follow it test-first, then sorted, so the outcome
    # is deterministic and `test` is the base transport of a map.
    given = explicit_order || []
    fmap = S.getprop(opts, "feature")
    fmap = if S.ismap(fmap), do: fmap, else: S.jm([])
    names = Enum.reject(S.keysof(fmap), &(&1 in given))

    names =
      if Enum.member?(names, "test") do
        ["test" | Enum.reject(names, &(&1 == "test"))]
      else
        names
      end

    # Station special case, mirroring test's: its transport wrap must sit
    # immediately outside the base transport, inside every other transport
    # wrap, so map-form activation hoists it to just after test.
    rest =
      if Enum.member?(names, "station") do
        others = Enum.reject(names, &(&1 == "station"))

        at =
          case Enum.find_index(others, &(&1 == "test")) do
            nil -> 0
            ti -> ti + 1
          end

        List.insert_at(others, at, "station")
      else
        names
      end

    feature_order = given ++ rest

    derived = S.jm(["featureorder", S.jt(feature_order), "testmode", testmode])

    if scheme != nil and not auth_suppressed,
      do: S.setprop(derived, "scheme", S.clone(scheme))
    S.setprop(opts, "__derived__", derived)

    # Beside the options, not in them: options_map hands them to callers.
    S.setprop(ctx, "cleancfg", cleancfg)

    # Again over the merged result: the config's own defaults can carry one.
    clean_add_sensitive(cleanctx, secret_scan(opts, ["clean", "__derived__"]))

    opts
  end

  # The caller's scheme, else the named server's, else the default server's
  # where the caller gave no base, else the primary.
  defp auth_scheme(cleanctx, config, given, sdkname) do
    schemes = Enum.filter(elems(S.getprop(config, "schemes")), &S.ismap/1)
    suppressed = S.ismap(given) and "auth" in S.keysof(given) and S.getprop(given, "auth") == nil

    if suppressed or schemes == [] do
      nil
    else
      refuse = fn code, msg ->
        raise ProjectName.Error, code: code, sdk: "ProjectName", msg: clean_impl(cleanctx, "#{sdkname}: " <> msg)
      end

      servers = Enum.filter(elems(S.getprop(config, "servers")), &S.ismap/1)
      gs = S.getprop(given, "server")
      gb = S.getprop(given, "base")

      server =
        cond do
          is_binary(gs) -> Enum.find(servers, &(S.getprop(&1, "name") == gs))
          not (is_binary(gb) and gb != "") -> List.first(servers)
          true -> nil
        end

      ga = S.getprop(given, "auth")
      asked = if S.ismap(ga), do: S.getprop(ga, "scheme"), else: nil

      name =
        if is_binary(asked) and asked != "",
          do: asked,
          else: if(server != nil, do: S.getprop(server, "scheme"), else: nil)

      if not (is_binary(name) and name != "") do
        List.first(schemes)
      else
        # A declared name, else a kind exactly one scheme has.
        kinded = Enum.filter(schemes, &(S.getprop(&1, "kind") == name))

        found =
          Enum.find(schemes, &(S.getprop(&1, "name") == name)) ||
            if(length(kinded) == 1, do: hd(kinded), else: nil)

        names = schemes |> Enum.map(&S.getprop(&1, "name")) |> Enum.filter(&(is_binary(&1) and &1 != ""))

        if found == nil and length(kinded) > 1 do
          refuse.("scheme_ambiguous",
            "the API declares #{length(kinded)} '#{name}' schemes: name one of " <>
              Enum.map_join(kinded, ", ", &to_string(S.getprop(&1, "name"))))
        end

        if found == nil do
          refuse.("scheme_unknown",
            "no auth scheme is named '#{name}': the API declares " <>
              if(names == [], do: "none", else: Enum.join(names, ", ")))
        end

        # PrepareAuth places a credential where the primary scheme does, and nowhere else.
        where = fn auth ->
          w = if S.ismap(auth), do: S.getprop(auth, "in"), else: nil
          if is_binary(w) and w != "", do: w, else: "header"
        end

        primary = where.(S.getpath(config, "options.auth"))

        if "hmac" != S.getprop(found, "kind") and where.(S.getprop(found, "auth")) != primary do
          refuse.("scheme_placement",
            "the auth scheme '#{name}' sends its credential in the " <>
              "#{where.(S.getprop(found, "auth"))}, and this client places one in the #{primary}")
        end

        found
      end
    end
  end

  defp elems(v) do
    if S.islist(v) and S.size(v) > 0,
      do: Enum.map(0..(S.size(v) - 1), &S.getelem(v, &1)),
      else: []
  end

  # The spec less the optional entries the options leave out, one per set:
  # validating their alternatives is the bulk of a client's construction.
  defp given_optspec(optspec, opts) do
    top = unused_optional(optspec, opts)
    named = unused_optional(S.getprop(optspec, "feature"), S.getprop(opts, "feature"))

    if top == [] and named == [] do
      optspec
    else
      key = {__MODULE__, :given_optspec, top, named}

      case :persistent_term.get(key, nil) do
        nil ->
          spec = S.clone(optspec)
          Enum.each(top, &S.delprop(spec, &1))
          Enum.each(named, &S.delprop(S.getprop(spec, "feature"), &1))
          :persistent_term.put(key, spec)
          spec

        spec ->
          spec
      end
    end
  end

  # An absent value gives no keys. A map spec left with no named key validates
  # as open, unless its `$CHILD` names every given key anyway.
  defp unused_optional(spec, given) do
    if S.ismap(spec) and (given == nil or S.ismap(given)) do
      names = if given == nil, do: [], else: S.keysof(given)
      keys = S.keysof(spec)

      drop =
        Enum.filter(keys, fn key ->
          not String.contains?(key, "$") and key not in names and
            optional_entry?(S.getprop(spec, key))
        end)

      named = Enum.any?(keys, &(not String.contains?(&1, "$") and &1 not in drop))
      if named or S.haskey(spec, "`$CHILD`"), do: drop, else: []
    else
      []
    end
  end

  # [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
  defp optional_entry?(spec) do
    count = S.getelem(spec, 1)

    S.islist(spec) and S.getelem(spec, 0) == "`$NOF`" and S.getelem(spec, -1) == "`$NIL`" and
      S.ismap(count) and length(S.keysof(count)) == 1 and S.getprop(count, "min") == 1
  end

  # The options to scan for secrets. The feature map is keyed by feature
  # names, not field names, so it is scanned as a list: `secrets` must not
  # make every setting of that feature a secret. Entity blocks hold entity
  # settings and seeded records, never a credential, so they are skipped, and
  # so are rbac's rules, keyed by entity and operation names.
  # The model's options for a feature sit beneath the caller's, key by key: a
  # key the caller sets replaces the default whole, so a list is never merged.
  defp feature_defaults(opts, cfgfeature) do
    given = S.getprop(opts, "feature")

    if S.ismap(cfgfeature) and (given == nil or S.ismap(given)) do
      out = S.jm([])
      if S.ismap(given), do: Enum.each(H.entries(given), fn {k, v} -> S.setprop(out, k, v) end)

      Enum.each(S.keysof(cfgfeature), fn name ->
        dflt = S.getprop(S.getprop(cfgfeature, name), "options")
        fopts = S.getprop(out, name)
        wanted = if fopts == nil, do: S.getprop(dflt, "active") == true, else: S.ismap(fopts)

        if S.ismap(dflt) and wanted do
          merged = S.clone(dflt)

          if S.ismap(fopts),
            do: Enum.each(H.entries(fopts), fn {k, v} -> S.setprop(merged, k, v) end)

          S.setprop(out, name, merged)
        end
      end)

      S.setprop(opts, "feature", out)
    end
  end

  defp secret_scan(opts, names) do
    out = S.jm([])

    Enum.each(H.entries(opts), fn {k, v} ->
      cond do
        k in names or k == "entity" ->
          nil

        k == "feature" and (S.ismap(v) or S.islist(v)) ->
          blocks =
            Enum.map(H.entries(v), fn {fk, f} ->
              plain(f, if(S.ismap(v), do: fk, else: S.getprop(f, "name")))
            end)

          S.setprop(out, k, S.jt(blocks))

        k == "test" ->
          S.setprop(out, k, plain(v, nil))

        true ->
          S.setprop(out, k, v)
      end
    end)

    out
  end

  defp plain(node, name) do
    if name == "rbac", do: without(without(node, "entity"), "rules"), else: without(node, "entity")
  end

  defp without(node, key) do
    if S.ismap(node) do
      out = S.jm([])
      Enum.each(H.entries(node), fn {k, v} -> if k != key, do: S.setprop(out, k, v) end)
      out
    else
      node
    end
  end

  # ---- make_point ----------------------------------------------------------

  # A terminal parameter marks a record route (/boards/{id}); a
  # cross-reference ends in the relationship's name (/posts/{id}/author), and
  # failing that the shallower path wins. The same rule runs at generation
  # time, in helpers/opShape.ts — both sides must move together.
  defp parts_len(p) do
    parts = S.getprop(p, "parts")
    if S.islist(parts), do: S.size(parts), else: 0
  end

  defp terminal_param?(p) do
    parts = S.getprop(p, "parts")

    if S.islist(parts) and S.size(parts) > 0 do
      last = S.getelem(parts, S.size(parts) - 1)
      is_binary(last) and String.starts_with?(last, "{")
    else
      false
    end
  end

  defp own_point(points) do
    Enum.reduce(points, hd(points), fn cand, best ->
      ct = terminal_param?(cand)
      bt = terminal_param?(best)

      cond do
        ct != bt -> if ct, do: cand, else: best
        parts_len(cand) < parts_len(best) -> cand
        true -> best
      end
    end)
  end

  # The path parameters of a point that neither the call nor the entity gives
  # a value for, looked up as param_impl looks them up.
  defp unfilled(ctx, point) do
    parts = S.getprop(point, "parts")

    if S.islist(parts) and S.size(parts) > 0 do
      Enum.flat_map(0..(S.size(parts) - 1), fn i ->
        part = S.getelem(parts, i)

        case is_binary(part) && Regex.run(~r/\A\{([^{}\/]+)\}\z/, part) do
          [_, name] ->
            if param_value(ctx, point, name) != nil, do: [], else: [name]

          _ ->
            []
        end
      end)
    else
      []
    end
  end

  # A lone point still needs the call's action to agree with its own; the
  # selection below refuses a mismatch either way.
  defp lone_point_agrees?(ctx, op, point) do
    reqselector =
      if S.getprop(op, "input") == "data",
        do: S.getprop(ctx, "reqdata"),
        else: S.getprop(ctx, "reqmatch")

    S.getprop(reqselector, "$action") ==
      S.getprop(H.to_map(S.getprop(point, "select")), "$action")
  end

  # Once the point is known, a body of bytes it answers is refused and the
  # sources its binary fields carry are lifted out of the data.
  def make_point_impl(ctx) do
    case select_point(ctx) do
      {nil, err} when err != nil ->
        {nil, err}

      {point, _} ->
        case ProjectName.Binary.bytes_refused(ctx) || ProjectName.Binary.lift_sources(ctx) do
          nil -> {point, nil}
          err -> {nil, err}
        end
    end
  end

  defp select_point(ctx) do
    out = S.getprop(ctx, "out")
    pre = S.getprop(out, "point")

    if pre != nil do
      # A feature hook (rbac) may short-circuit by placing an error here.
      if H.is_error(pre) do
        {nil, pre}
      else
        S.setprop(ctx, "point", pre)
        {pre, nil}
      end
    else
      op = S.getprop(ctx, "op")
      options = S.getprop(ctx, "options")
      opname = S.getprop(op, "name")
      allow_op = S.getpath(options, "allow.op")
      points = S.getprop(op, "points")
      npoints = S.size(points)

      cond do
        not Enum.any?(H.op_keys(ctx), &allowed?(allow_op, &1)) ->
          action = H.op_action(ctx)

          {nil,
           Context.make_error(ctx, "point_op_allow",
             "Operation \"" <> opname <> if(action == nil, do: "", else: ":" <> action) <>
               "\" not allowed by SDK option allow.op value: \"" <>
               H.str_or(allow_op, "") <> "\"")}

        npoints == 0 ->
          {nil,
           Context.make_error(ctx, "point_no_points",
             "Operation \"" <> opname <> "\" has no endpoint definitions.")}

        npoints == 1 and lone_point_agrees?(ctx, op, S.getelem(points, 0)) ->
          S.setprop(ctx, "point", S.getelem(points, 0))
          {S.getprop(ctx, "point"), nil}

        true ->
          input = S.getprop(op, "input")

          {reqselector, selector} =
            if input == "data" do
              {S.getprop(ctx, "reqdata"), S.getprop(ctx, "data")}
            else
              {S.getprop(ctx, "reqmatch"), S.getprop(ctx, "match")}
            end

          point =
            Enum.reduce(0..(npoints - 1), {:cont, S.getelem(points, 0)}, fn
              _i, {:halt, p} ->
                {:halt, p}

              i, {:cont, _acc} ->
                point = S.getelem(points, i)
                select_def = H.to_map(S.getprop(point, "select"))

                found1 =
                  if selector != nil and select_def != nil do
                    exist = S.getprop(select_def, "exist")

                    if S.islist(exist) do
                      Enum.reduce_while(0..max(S.size(exist) - 1, 0), true, fn ei, _ ->
                        if S.size(exist) == 0 do
                          {:halt, true}
                        else
                          ek = S.getelem(exist, ei)
                          existkey = if is_binary(ek), do: ek, else: S.stringify(ek)
                          rv = S.getprop(reqselector, existkey)
                          sv = S.getprop(selector, existkey)
                          if rv == nil and sv == nil, do: {:halt, false}, else: {:cont, true}
                        end
                      end)
                    else
                      true
                    end
                  else
                    true
                  end

                found =
                  if found1 do
                    S.getprop(reqselector, "$action") == S.getprop(select_def, "$action")
                  else
                    false
                  end

                if found, do: {:halt, point}, else: {:cont, point}
            end)

          matched? = match?({:halt, _}, point)

          # select.exist can list more than the params needed to pick a point,
          # so nothing matched. A call without an action falls back to a
          # point without one, as generation does, and only to a route the
          # call can fill.
          {point, plain} =
            if matched? do
              {elem(point, 1), nil}
            else
              all = Enum.map(0..(npoints - 1), &S.getelem(points, &1))
              plain = Enum.filter(all, &(S.getprop(H.to_map(S.getprop(&1, "select")), "$action") == nil))
              fillable = Enum.filter(plain, &(unfilled(ctx, &1) == []))
              {if(fillable == [], do: nil, else: own_point(fillable)), plain}
            end

          unmatched_action =
            if not matched? and reqselector != nil,
              do: S.getprop(reqselector, "$action"),
              else: nil

          acting =
            if unmatched_action != nil,
              do:
                Enum.filter(
                  Enum.map(0..(npoints - 1), &S.getelem(points, &1)),
                  &(S.getprop(H.to_map(S.getprop(&1, "select")), "$action") == unmatched_action)
                ),
              else: []

          missing =
            acting
            |> Enum.flat_map(fn cand ->
              exist = S.getprop(H.to_map(S.getprop(cand, "select")), "exist")
              n = if S.islist(exist), do: S.size(exist), else: 0
              if n == 0, do: [], else: Enum.map(0..(n - 1), &S.getelem(exist, &1))
            end)
            |> Enum.map(fn ek -> if is_binary(ek), do: ek, else: S.stringify(ek) end)
            |> Enum.filter(&(S.getprop(reqselector, &1) == nil and S.getprop(selector, &1) == nil))
            |> Enum.uniq()

          err =
            cond do
              acting != [] ->
                Context.make_error(ctx, "point_no_match",
                  "Operation \"" <> opname <> "\" action \"" <> S.stringify(unmatched_action) <>
                    "\" has no endpoint whose required fields are all given (missing: " <>
                    Enum.join(missing, ", ") <> ").")

              # A request naming an action reaches the fallback only because
              # that action's own point failed its exist test, so it is
              # unbuildable whatever we pick. Refuse it BEFORE the guard
              # below, which compares the chosen point's $action and would
              # wave the request through whenever the fallback lands on the
              # action point itself.
              unmatched_action != nil ->
                Context.make_error(ctx, "point_action_invalid",
                  "Operation \"" <> opname <> "\" action \"" <> S.stringify(unmatched_action) <> "\" is not valid.")

              plain == [] ->
                Context.make_error(ctx, "point_action_required",
                  "Operation \"" <> opname <> "\" has only action endpoints; pass $action to choose one.")

              point == nil and plain != nil ->
                Context.make_error(ctx, "point_no_match",
                  "Operation \"" <> opname <> "\" has no endpoint whose path parameters are all given (missing: " <>
                    Enum.join(unfilled(ctx, own_point(plain)), ", ") <> ").")

              reqselector != nil ->
                req_action = S.getprop(reqselector, "$action")

                if req_action != nil and point != nil do
                  point_select = H.to_map(S.getprop(point, "select"))
                  point_action = S.getprop(point_select, "$action")

                  if req_action != point_action do
                    Context.make_error(ctx, "point_action_invalid",
                      "Operation \"" <> opname <> "\" action \"" <> S.stringify(req_action) <> "\" is not valid.")
                  end
                end

              true ->
                nil
            end

          if err != nil do
            {nil, err}
          else
            S.setprop(ctx, "point", point)
            {point, nil}
          end
      end
    end
  end

  # ---- make_spec -----------------------------------------------------------

  def make_spec_impl(ctx) do
    out = S.getprop(ctx, "out")
    pre = S.getprop(out, "spec")

    if pre != nil do
      if H.is_error(pre) do
        {nil, pre}
      else
        S.setprop(ctx, "spec", pre)
        {pre, nil}
      end
    else
      point = S.getprop(ctx, "point")
      options = S.getprop(ctx, "options")
      base = strv(S.getprop(options, "base"))
      prefix = strv(S.getprop(options, "prefix"))
      suffix = strv(S.getprop(options, "suffix"))

      parts =
        if point != nil do
          pt = S.getprop(point, "parts")
          if S.islist(pt), do: pt, else: S.jt([])
        else
          S.jt([])
        end

      spec =
        Spec.new(S.jm(["base", base, "prefix", prefix, "parts", parts, "suffix", suffix, "step", "start"]))

      S.setprop(ctx, "spec", spec)
      S.setprop(spec, "method", prepare_method(ctx))

      allow_method = S.getpath(options, "allow.method")
      method = S.getprop(spec, "method")

      if not allowed?(allow_method, method) do
        {nil,
         Context.make_error(ctx, "spec_method_allow",
           "Method \"" <> H.str_or(method, "") <> "\" not allowed by SDK option allow.method value: \"" <>
             H.str_or(allow_method, "") <> "\"")}
      else
        S.setprop(spec, "params", prepare_params(ctx))
        S.setprop(spec, "query", prepare_query(ctx))
        S.setprop(spec, "headers", prepare_headers(ctx))
        accerr = choose_accept(ctx, point, spec)

        if S.getprop(point, "kind") == "graphql" do
          # GraphQL addresses one endpoint: no path parts, no query string,
          # and the body carries the operation. prepare_body is skipped
          # deliberately — it builds only a REST body, whereas
          # every GraphQL op posts one, including load/list/remove.
          S.setprop(spec, "body", graphql_body(ctx))
          S.setprop(spec, "path", "")
          # prepare_query already copied the op's match arguments into the
          # query string. Those same values are bound as operation
          # variables, so leaving them would send /graphql?id=i1.
          S.setprop(spec, "query", S.jm([]))
          S.setprop(S.getprop(spec, "headers"), "content-type", @graphql_content_type)
        else
          S.setprop(spec, "body", prepare_body(ctx))
          S.setprop(spec, "path", prepare_path(ctx))
        end

        body = S.getprop(spec, "body")

        cond do
          accerr != nil -> {nil, accerr}
          H.is_error(body) -> {nil, body}
          true -> finish_spec(ctx, spec)
        end
      end
    end
  end

  defp finish_spec(ctx, spec) do
    ctrl = S.getprop(ctx, "ctrl")
    explain = S.getprop(ctrl, "explain")
    if explain != nil, do: S.setprop(explain, "spec", spec)

    # Whatever prepare_auth sets in the query, under whichever name, is
    # the credential; a key it leaves as it was is the caller's.
    query = Map.new(H.entries(S.getprop(spec, "query")))

    {spec2, err} = prepare_auth(ctx)

    if err != nil do
      {nil, err}
    else
      authquery =
        for {key, val} <- H.entries(S.getprop(spec2, "query")),
            not Map.has_key?(query, key) or Map.get(query, key) != val,
            do: key

      S.setprop(spec2, "authquery", S.jt(authquery))
      S.setprop(ctx, "spec", spec2)
      {spec2, nil}
    end
  end

  # ---- make_request --------------------------------------------------------

  def make_request_impl(ctx) do
    out = S.getprop(ctx, "out")
    pre = S.getprop(out, "request")

    if pre != nil do
      if H.is_error(pre), do: {nil, pre}, else: {pre, nil}
    else
      spec = S.getprop(ctx, "spec")
      response = Response.new(S.jm([]))
      result = Result.new(S.jm([]))
      S.setprop(ctx, "result", result)

      if spec == nil do
        {nil, Context.make_error(ctx, "request_no_spec", "Expected context spec property to be defined.")}
      else
        {fetchdef, err} = make_fetch_def(ctx)

        if err != nil do
          S.setprop(response, "err", err)
          S.setprop(ctx, "response", response)
          S.setprop(spec, "step", "postrequest")
          {response, nil}
        else
          ctrl = S.getprop(ctx, "ctrl")
          explain = S.getprop(ctrl, "explain")

          # The transfer record later holds a download's bytes: never shown.
          if explain != nil do
            shown = S.jm([])
            Enum.each(H.entries(fetchdef), fn {k, v} -> if k not in ["transfer", "reopen"], do: S.setprop(shown, k, v) end)
            S.setprop(explain, "fetchdef", shown)
          end

          # What the transport is handed, for the hooks after this step.
          S.setprop(out, "fetchdef", fetchdef)

          S.setprop(spec, "step", "prerequest")
          url = H.or_(S.getprop(fetchdef, "url"), "")
          signal = S.getprop(ctrl, "signal")

          {fetched, fetch_err} =
            if ProjectName.Feature.cancelled?(signal),
              do: ProjectName.Feature.aborted(ctx),
              else: fetcher(ctx, url, fetchdef)

          # The transport runs to its end: a request whose signal cancelled
          # meanwhile is cancelled, whatever the transport returned for it.
          fetch_err =
            if ProjectName.Feature.cancelled?(signal),
              do: Context.make_error(ctx, "request_aborted", "request aborted"),
              else: fetch_err

          # A source that failed while the transport read it says why; the
          # transport's own report names only itself.
          plan = S.getprop(spec, "body")

          fetch_err =
            if fetch_err != nil and is_struct(plan, ProjectName.BodyPlan) and
                 ProjectName.BodyPlan.failure(plan) != nil and not ProjectName.Feature.cancelled?(signal),
               do: ProjectName.BodyPlan.failure(plan),
               else: fetch_err

          response2 =
            cond do
              fetch_err != nil ->
                S.setprop(response, "err", fetch_err)
                response

              fetched == nil ->
                Response.new(S.jm(["err", Context.make_error(ctx, "request_no_response", "response: undefined")]))

              S.ismap(fetched) ->
                ProjectName.Transfer.register_location(ctx, url, fetched)
                Response.new(fetched)

              true ->
                S.setprop(response, "err", Context.make_error(ctx, "request_invalid_response", "response: invalid type"))
                response
            end

          S.setprop(spec, "step", "postrequest")
          S.setprop(ctx, "response", response2)
          {response2, nil}
        end
      end
    end
  end

  # ---- make_response -------------------------------------------------------

  def make_response_impl(ctx) do
    out = S.getprop(ctx, "out")
    pre = S.getprop(out, "response")

    if pre != nil do
      if H.is_error(pre), do: {nil, pre}, else: {pre, nil}
    else
      spec = S.getprop(ctx, "spec")
      result = S.getprop(ctx, "result")
      response = S.getprop(ctx, "response")

      cond do
        spec == nil ->
          {nil, Context.make_error(ctx, "response_no_spec", "Expected context spec property to be defined.")}

        response == nil ->
          {nil, Context.make_error(ctx, "response_no_response", "Expected context response property to be defined.")}

        result == nil ->
          {nil, Context.make_error(ctx, "response_no_result", "Expected context result property to be defined.")}

        true ->
          S.setprop(spec, "step", "response")

          # A body reader that raises (a non-JSON body) fails the result, as
          # in ts; it must not escape the pipeline with the raw spec still on
          # the explain record.
          try do
            result_basic(ctx)
            result_headers(ctx)
            result_body(ctx)

            # GraphQL reports failures as a top-level `errors` array under
            # HTTP 200, so result_basic's status check never sees them. Lift
            # them here, before the response transform tries to unwrap data
            # that is not there.
            graphql_errors(ctx)

            transform_response(ctx)

            if S.getprop(result, "err") == nil, do: S.setprop(result, "ok", true)
          rescue
            e -> S.setprop(result, "err", e)
          end

          ctrl = S.getprop(ctx, "ctrl")
          explain = S.getprop(ctrl, "explain")
          if explain != nil, do: S.setprop(explain, "result", result)

          {response, nil}
      end
    end
  end

  # ---- make_result ---------------------------------------------------------

  def make_result_impl(ctx) do
    out = S.getprop(ctx, "out")
    pre = S.getprop(out, "result")

    if pre != nil do
      if H.is_error(pre), do: {nil, pre}, else: {pre, nil}
    else
      op = S.getprop(ctx, "op")
      entity = S.getprop(ctx, "entity")
      spec = S.getprop(ctx, "spec")
      result = S.getprop(ctx, "result")

      cond do
        spec == nil ->
          {nil, Context.make_error(ctx, "result_no_spec", "Expected context spec property to be defined.")}

        result == nil ->
          {nil, Context.make_error(ctx, "result_no_result", "Expected context result property to be defined.")}

        true ->
          S.setprop(spec, "step", "result")
          transform_response(ctx)

          if S.getprop(op, "name") == "list" do
            resdata = S.getprop(result, "resdata")
            S.setprop(result, "resdata", S.jt([]))

            if resdata != nil and S.islist(resdata) and entity != nil do
              mod = S.getprop(entity, "_module")
              n = S.size(resdata)

              entities =
                if n == 0 do
                  []
                else
                  Enum.map(0..(n - 1), fn i ->
                    entry = S.getelem(resdata, i)
                    ent = apply(mod, :make, [entity])
                    apply(mod, :data_set, [ent, entry])
                    ent
                  end)
                end

              S.setprop(result, "resdata", S.jt(entities))
            end
          end

          ctrl = S.getprop(ctx, "ctrl")
          explain = S.getprop(ctrl, "explain")
          if explain != nil, do: S.setprop(explain, "result", result)

          {result, nil}
      end
    end
  end

  # ---- done ----------------------------------------------------------------

  def done_impl(ctx) do
    clean_explain(ctx)
    result = S.getprop(ctx, "result")

    if result != nil and S.getprop(result, "ok") == true do
      S.getprop(result, "resdata")
    else
      make_error(ctx, nil)
    end
  end

  # ---- make_error ----------------------------------------------------------

  def make_error_impl(ctx, err) do
    ctx = if ctx == nil, do: Context.new(nil, nil), else: ctx
    op = S.getprop(ctx, "op") || Operation.new(nil)
    opname0 = S.getprop(op, "name")
    opname = if opname0 == "" or opname0 == "_" or opname0 == nil, do: "unknown operation", else: opname0

    result = S.getprop(ctx, "result") || Result.new(nil)
    S.setprop(result, "ok", false)

    err = if err == nil, do: S.getprop(result, "err"), else: err
    err = if err == nil, do: Context.make_error(ctx, "unknown", "unknown error"), else: err

    errmsg =
      cond do
        match?(%ProjectName.Error{}, err) -> err.msg
        is_exception(err) -> Exception.message(err)
        # S.ismap, not is_map: a struct value is a {:vmap, id} TUPLE, so
        # is_map/1 is false for every heap map and this branch could never
        # fire for one. And the neutral contract spells it "message" — "msg"
        # is this port's own internal name. Between them, an error map reached
        # the stringify fallback and the SDK reported
        # "foo: {message:zed}" where every other target reports "foo: zed".
        S.ismap(err) ->
          m = S.getprop(err, "message") || S.getprop(err, "msg")
          if is_binary(m) and m != "", do: m, else: "unknown error"

        is_map(err) and not is_struct(err) and S.getprop(err, "msg") != nil -> S.getprop(err, "msg")
        is_binary(err) -> err
        true -> S.stringify(err)
      end

    msg = "ProjectNameSDK: " <> opname <> ": " <> (errmsg || "")
    msg = clean(ctx, msg)

    S.setprop(result, "err", nil)
    spec = S.getprop(ctx, "spec")

    clean_explain(ctx)
    ctrl = S.getprop(ctx, "ctrl")
    explain = S.getprop(ctrl, "explain")
    if explain != nil, do: S.setprop(explain, "err", S.jm(["message", msg]))

    # Cleaned COPIES of the result and spec, never the live nodes; the ctx
    # stays on the struct for a debugger and out of its Inspect form.
    sdk_err = %ProjectName.Error{
      code: "",
      msg: msg,
      sdk: "ProjectName",
      ctx: ctx,
      result: clean(ctx, result),
      spec: clean(ctx, spec)
    }

    # A hook's own error supplies the code as well as the message.
    sdk_err =
      if match?(%ProjectName.Error{}, err) do
        %{sdk_err | code: if(is_binary(err.code), do: clean(ctx, err.code), else: err.code),
          timeout: err.timeout, cause: err.cause,
          resume: if(err.resume == nil, do: nil, else: ProjectName.Transfer.plain(clean(ctx, err.resume)))}
      else
        sdk_err
      end

    S.setprop(ctrl, "err", sdk_err)

    # Fire PreUnexpected so features hooked on it close/record error paths that
    # never reach PreDone (e.g. a PrePoint short-circuit). Fires after ctrl.err
    # is set so hooks can read the error; features guard against
    # double-recording when PreDone already fired.
    if S.getprop(ctx, "utility") != nil do
      S.setprop(ctx, "unexpected_fired", true)
      feature_hook(ctx, "PreUnexpected")
    end

    if S.getprop(ctrl, "throw_err") == false do
      S.getprop(result, "resdata")
    else
      raise sdk_err
    end
  end

  # ---- make_fetch_def / make_url -------------------------------------------

  def make_fetch_def_impl(ctx) do
    spec = S.getprop(ctx, "spec")

    if spec == nil do
      {nil, Context.make_error(ctx, "fetchdef_no_spec", "Expected context spec property to be defined.")}
    else
      if S.getprop(ctx, "result") == nil, do: S.setprop(ctx, "result", Result.new(nil))
      S.setprop(spec, "step", "prepare")

      {url, err} = make_url(ctx)

      if err != nil do
        {nil, err}
      else
        S.setprop(spec, "url", url)

        fetchdef =
          S.jm([
            "url", url,
            "method", S.getprop(spec, "method"),
            "headers", S.getprop(spec, "headers")
          ])

        signal = S.getprop(S.getprop(ctx, "ctrl"), "signal")
        if is_function(signal, 0), do: S.setprop(fetchdef, "signal", signal)

        body = S.getprop(spec, "body")
        scalar = is_binary(body) or is_number(body) or is_boolean(body)

        transfer = S.getprop(ctx, "transfer")
        if S.ismap(transfer), do: S.setprop(fetchdef, "transfer", transfer)

        # The core read of a file asks for the bytes as stored.
        if S.ismap(transfer) and S.getprop(transfer, "direction") == "read" and S.getprop(transfer, "receive") == nil do
          headers = S.jm([])

          Enum.each(H.entries(H.or_(S.getprop(fetchdef, "headers"), S.jm([]))), fn {k, v} ->
            if String.downcase(to_string(k)) != "accept-encoding", do: S.setprop(headers, k, v)
          end)

          S.setprop(headers, "accept-encoding", "identity")
          S.setprop(fetchdef, "headers", headers)
        end
        signal = S.getprop(S.getprop(ctx, "ctrl"), "signal")
        if is_function(signal, 0), do: S.setprop(fetchdef, "signal", signal)

        # A map or a list is JSON, and so is a scalar on a point that declares
        # a JSON body. Anything else goes as given.
        cond do
          body == nil ->
            {fetchdef, nil}

          is_struct(body, ProjectName.BodyPlan) and ProjectName.BodyPlan.spent?(body) ->
            {nil, Context.make_error(ctx, "binary_source_spent",
              "A stream source is read once, and this one has been: build a new one to send it again.")}

          is_struct(body, ProjectName.BodyPlan) ->
            plan_body(ctx, body, fetchdef)
            {fetchdef, nil}

          S.isnode(body) or (scalar and json_request?(S.getprop(ctx, "point"))) ->
            S.setprop(fetchdef, "body", S.jsonify(body))
            {fetchdef, nil}

          true ->
            S.setprop(fetchdef, "body", body)
            {fetchdef, nil}
        end
      end
    end
  end

  # A body streamed from its sources: sized where every part is, and opened
  # again for another attempt only where every source can be read again.
  defp plan_body(ctx, plan, fetchdef) do
    S.setprop(fetchdef, "body", ProjectName.BodyPlan.open(plan, ctx))
    headers = S.jm([])

    Enum.each(H.entries(H.or_(S.getprop(fetchdef, "headers"), S.jm([]))), fn {k, v} ->
      if String.downcase(to_string(k)) != "content-length", do: S.setprop(headers, k, v)
    end)

    size = ProjectName.BodyPlan.size(plan)
    if size != nil, do: S.setprop(headers, "content-length", Integer.to_string(size))
    S.setprop(fetchdef, "headers", headers)

    if ProjectName.BodyPlan.replayable?(plan),
      do: S.setprop(fetchdef, "reopen", fn -> ProjectName.BodyPlan.open(plan, ctx) end)
  end

  def make_url_impl(ctx) do
    spec = S.getprop(ctx, "spec")
    result = S.getprop(ctx, "result")

    cond do
      spec == nil ->
        {"", Context.make_error(ctx, "url_no_spec", "Expected context spec property to be defined.")}

      result == nil ->
        {"", Context.make_error(ctx, "url_no_result", "Expected context result property to be defined.")}

      true ->
        joined =
          S.join(
            S.jt([S.getprop(spec, "base"), S.getprop(spec, "prefix"), S.getprop(spec, "path"), S.getprop(spec, "suffix")]),
            "/",
            true
          )

        # A route ending in a slash keeps it, as defined or as passed to direct(), for
        # Django, and a host with no path takes /, or luasocket reads a query as the host.
        orig = S.getprop(S.getprop(ctx, "point"), "orig")
        path = S.getprop(spec, "path")
        suffix = S.getprop(spec, "suffix")

        slashed =
          (is_binary(orig) and String.ends_with?(orig, "/")) or
            (is_binary(path) and String.ends_with?(path, "/"))

        url0 =
          if slashed and (suffix == nil or suffix == "") and not String.ends_with?(joined, "/"),
            do: joined <> "/",
            else: joined
        url0 =
          case :binary.match(url0, "://") do
            {authority, 3} when 0 < authority ->
              rest = binary_part(url0, authority + 3, byte_size(url0) - authority - 3)
              if String.contains?(rest, ["/", "?", "#"]), do: url0, else: url0 <> "/"

            _ ->
              url0
          end

        resmatch = S.jm([])

        # Sent with the request, never recorded as the entity's match.
        authquery = for {_, name} <- H.entries(S.getprop(spec, "authquery")), do: name

        # A whole . or .. is a dot segment, which moves the request to another route.
        dot =
          Enum.find_value(H.entries(S.getprop(spec, "params")), fn {key, val} ->
            vstr = cond do
              val == nil -> nil
              is_binary(val) -> val
              true -> S.stringify(val)
            end

            if is_binary(key) and vstr in [".", ".."], do: {key, vstr}
          end)

        url1 =
          Enum.reduce(H.entries(S.getprop(spec, "params")), url0, fn {key, val}, acc ->
            if val != nil and is_binary(key) do
              vstr = if is_binary(val), do: val, else: S.stringify(val)
              S.setprop(resmatch, key, val)
              String.replace(acc, "{" <> key <> "}", S.escurl(vstr))
            else
              acc
            end
          end)

        # A placeholder left in the route would send the request to the wrong
        # route. The base's own placeholders are server variables, resolved
        # with the options.
        base = S.getprop(spec, "base")
        base = if is_binary(base), do: String.trim_trailing(base, "/"), else: ""
        route = String.replace_prefix(url1, base, "")
        unfilled = Regex.scan(~r/\{[^{}\/]+\}/, route) |> Enum.map(&hd/1)

        {url2, _qsep} =
          Enum.reduce(H.entries(S.getprop(spec, "query")), {url1, "?"}, fn {key, val}, {acc, qsep} ->
            if val != nil and is_binary(key) do
              vstr = if is_binary(val), do: val, else: S.stringify(val)
              if key not in authquery, do: S.setprop(resmatch, key, val)
              {acc <> qsep <> S.escurl(key) <> "=" <> S.escurl(vstr), "&"}
            else
              {acc, qsep}
            end
          end)

        cond do
          dot != nil ->
            {key, vstr} = dot
            {"", Context.make_error(ctx, "url_param_invalid",
              "URL path parameter " <> key <> " cannot be \"" <> vstr <> "\".")}

          unfilled != [] ->
            {"", Context.make_error(ctx, "url_param_missing",
              "URL path has no value for " <> Enum.join(unfilled, ", ") <> ".")}

          true ->
            S.setprop(result, "resmatch", resmatch)
            {url2, nil}
        end
    end
  end

  # ---- param ---------------------------------------------------------------

  def param_impl(ctx, paramdef) do
    point = S.getprop(ctx, "point")
    spec = S.getprop(ctx, "spec")

    key =
      if is_binary(paramdef) do
        paramdef
      else
        k = S.getprop(paramdef, "name")
        if is_binary(k), do: k, else: ""
      end

    akey = param_alias(point, key)

    if spec != nil and akey != "" and S.getprop(S.getprop(ctx, "reqmatch"), key) == nil and
         S.getprop(S.getprop(ctx, "match"), key) == nil do
      S.setprop(S.getprop(spec, "alias"), akey, key)
    end

    param_value(ctx, point, key)
  end

  # The name a point gives a parameter in the call, if it renames it.
  defp param_alias(point, key) do
    alias = if point != nil, do: H.to_map(S.getprop(point, "alias")), else: nil
    ak = if alias != nil, do: S.getprop(alias, key), else: nil
    if is_binary(ak), do: ak, else: ""
  end

  # The value the call or its entity gives a point's parameter, under its name
  # or the point's alias for it, else the client's default for a declared one.
  defp param_value(ctx, point, key) do
    akey = param_alias(point, key)
    reqmatch = S.getprop(ctx, "reqmatch")
    reqdata = S.getprop(ctx, "reqdata")
    data = S.getprop(ctx, "data")

    val = S.getprop(reqmatch, key)
    val = if val == nil, do: S.getprop(S.getprop(ctx, "match"), key), else: val
    val = if val == nil and akey != "", do: S.getprop(reqmatch, akey), else: val
    val = if val == nil, do: S.getprop(reqdata, key), else: val
    val = if val == nil, do: S.getprop(data, key), else: val

    val =
      if val == nil and akey != "" do
        v2 = S.getprop(reqdata, akey)
        if v2 == nil, do: S.getprop(data, akey), else: v2
      else
        val
      end

    pl = if val == nil and point != nil, do: S.getpath(point, "args.params"), else: nil

    if S.islist(pl) and S.size(pl) > 0 do
      pd = Enum.find_value(0..(S.size(pl) - 1), fn i ->
        pd = S.getelem(pl, i)
        if S.getprop(pd, "name") == key, do: pd
      end)

      if pd != nil, do: param_default(ctx, key, S.getprop(pd, "orig")), else: nil
    else
      val
    end
  end

  # The client's params option for a parameter, under the model's name for it,
  # else the API's.
  def param_default(ctx, name, orig \\ nil) do
    params = S.getprop(S.getprop(ctx, "options"), "params")
    val = S.getprop(params, name)

    if val == nil and is_binary(orig) and orig != "",
      do: S.getprop(params, orig),
      else: val
  end

  # A model-names table beside the config it came from.
  @model_names_key {__MODULE__, :model_names}

  # The model's names for each name the API gives a path parameter, sorted,
  # from every point the config declares. Derived once per config.
  defp model_names(config) do
    case :persistent_term.get(@model_names_key, nil) do
      {known, names} when known === config and config != nil ->
        names

      _ ->
        values = fn node -> if S.ismap(node), do: Enum.map(H.entries(node), &elem(&1, 1)), else: [] end
        elems = fn l -> if S.islist(l), do: Enum.map(0..(S.size(l) - 1)//1, &S.getelem(l, &1)), else: [] end

        pairs =
          for entity <- values.(S.getprop(config, "entity")),
              op <- values.(S.getprop(entity, "op")),
              point <- elems.(S.getprop(op, "points")),
              pd <- elems.(S.getpath(point, "args.params")),
              do: {S.getprop(pd, "name"), S.getprop(pd, "orig")}

        names =
          pairs
          |> Enum.filter(fn {name, orig} ->
            is_binary(name) and name != "" and is_binary(orig) and orig != ""
          end)
          |> Enum.group_by(fn {_, orig} -> orig end, fn {name, _} -> name end)
          |> Map.new(fn {orig, named} -> {orig, named |> Enum.uniq() |> Enum.sort()} end)

        if config != nil, do: :persistent_term.put(@model_names_key, {config, names})
        names
    end
  end

  # The client's params option for a placeholder of a direct call's path, which
  # has no point to name its parameter: under the first model name the API's
  # name stands for, in sorted order, that the option holds, else the API's.
  defp direct_default(ctx, name) do
    found =
      Enum.find_value(Map.get(model_names(S.getprop(ctx, "config")), name, []), fn model ->
        val = param_default(ctx, model)
        if val != nil, do: {val}
      end)

    case found do
      {val} -> val
      nil -> param_default(ctx, name)
    end
  end

  # A direct call's path parameters: the call's own, and the client's params
  # option for each other placeholder its path names.
  def direct_params(ctx, path, params) do
    out = S.jm([])
    Enum.each(H.entries(params), fn {key, val} -> S.setprop(out, key, val) end)

    Enum.each(Regex.scan(~r/\{([^{}\/]+)\}/, if(is_binary(path), do: path, else: "")), fn [_, name] ->
      if S.getprop(out, name) == nil do
        val = direct_default(ctx, name)
        if val != nil, do: S.setprop(out, name, val)
      end
    end)

    out
  end

  # The arguments a point declares in one location, query or header, each as
  # {name, wire, val}: the name it travels under and the value this call
  # passes in its match or else its data. Unlike a path parameter, the
  # entity's stored match and data never supply one.
  def call_args(ctx, kind) do
    point = S.getprop(ctx, "point")
    defs = if point != nil, do: S.getpath(point, "args." <> kind), else: nil

    if S.islist(defs) and S.size(defs) > 0 do
      Enum.flat_map(0..(S.size(defs) - 1), fn i ->
        ad = S.getelem(defs, i)
        name = S.getprop(ad, "name")

        if is_binary(name) and name != "" do
          orig = S.getprop(ad, "orig")
          wire = if is_binary(orig) and orig != "", do: orig, else: name
          val = S.getprop(S.getprop(ctx, "reqmatch"), name)
          val = if val == nil, do: S.getprop(S.getprop(ctx, "reqdata"), name), else: val
          [{name, wire, val}]
        else
          []
        end
      end)
    else
      []
    end
  end

  # ---- media ---------------------------------------------------------------

  # The media types a point declares: `response` (the model's `rs`) for the
  # Accept header, and `body` (the model's `rb`) for the request body.

  # The data key holding a raw request body. Like `$action`, it can never be
  # a declared argument name.
  @raw_body "$body"

  def json_media?(media) do
    m =
      if(is_binary(media), do: media, else: "")
      |> String.split(";", parts: 2)
      |> hd()
      |> String.trim()
      |> String.downcase()

    m == "application/json" or m == "text/json" or String.ends_with?(m, "+json")
  end

  @text_media ~w(json xml html javascript ecmascript yaml urlencoded graphql)

  # A type whose body is text: none declared, text/*, or a structured text
  # format. A body of any other type is bytes, which no message quotes.
  def text_media?(media) do
    m =
      if(is_binary(media), do: media, else: "")
      |> String.split(";", parts: 2)
      |> hd()
      |> String.trim()
      |> String.downcase()

    m == "" or String.starts_with?(m, "text/") or String.contains?(m, @text_media)
  end

  # A response whose body is bytes: by the model, or by the type it declares.
  def binary_response?(point, type) do
    S.getprop(S.getprop(point, "response"), "binary") == true or not text_media?(type)
  end

  # Every response type a point declares, in model order.
  def declared_media(point) do
    res = S.getprop(point, "response")
    alts = S.getprop(res, "alternatives")
    n = if S.islist(alts), do: S.size(alts), else: 0
    others = if n == 0, do: [], else: Enum.map(0..(n - 1), &S.getprop(S.getelem(alts, &1), "media"))
    Enum.filter([S.getprop(res, "media") | others], &(is_binary(&1) and &1 != ""))
  end

  # The declared type a call names with ctrl.accept, in its declared spelling.
  def chosen_media(point, accept) do
    want = String.downcase(String.trim(to_string(accept)))
    Enum.find(declared_media(point), &(String.downcase(&1) == want))
  end

  # A call's accept names one declared response type, and wins over the
  # client's; an undeclared one is the call's error.
  defp choose_accept(ctx, point, spec) do
    want = S.getprop(S.getprop(ctx, "ctrl"), "accept")
    accept = if want == nil, do: nil, else: chosen_media(point, want)

    cond do
      want == nil ->
        nil

      accept != nil ->
        headers = S.getprop(spec, "headers")

        for {key, _} <- H.entries(headers), String.downcase(to_string(key)) == "accept",
            do: S.delprop(headers, key)

        S.setprop(headers, "accept", accept)
        nil

      true ->
        declared = Enum.join(declared_media(point), ", ")

        Context.make_error(ctx, "spec_accept_undeclared",
          "Accept \"" <> to_string(want) <> "\" is not a response type operation \"" <>
            H.str_or(S.getprop(S.getprop(ctx, "op"), "name"), "") <> "\" declares (declared: " <>
            if(declared == "", do: "none", else: declared) <> ").")
    end
  end

  # The declared JSON type alone, else every declared type in the model's
  # order; nil when no success response declares a body.
  def accept_of(point) do
    res = S.getprop(point, "response")
    media = S.getprop(res, "media")

    cond do
      not is_binary(media) or media == "" ->
        nil

      S.getprop(res, "kind") == "json" ->
        media

      true ->
        alts = S.getprop(res, "alternatives")
        n = if S.islist(alts), do: S.size(alts), else: 0

        others =
          if n == 0 do
            []
          else
            Enum.flat_map(0..(n - 1), fn i ->
              m = S.getprop(S.getelem(alts, i), "media")
              if is_binary(m) and m != "", do: [m], else: []
            end)
          end

        Enum.join([media | others], ", ")
    end
  end

  def raw_request?(point), do: S.getprop(S.getprop(point, "body"), "kind") == "raw"
  def json_request?(point), do: S.getprop(S.getprop(point, "body"), "kind") == "json"

  defp media_header?(headers, name) do
    Enum.any?(H.entries(headers), fn {k, _} -> is_binary(k) and String.downcase(k) == name end)
  end

  # A caller's accept wins. A declared request type replaces each JSON
  # content-type, the SDK default, and leaves any other the caller set.
  def media_headers(point, headers) do
    accept = accept_of(point)

    if accept != nil and not media_header?(headers, "accept"),
      do: S.setprop(headers, "accept", accept)

    body = S.getprop(point, "body")
    media = S.getprop(body, "media")

    if S.getprop(body, "kind") in ["raw", "json"] and is_binary(media) and media != "" do
      Enum.each(H.entries(headers), fn {k, v} ->
        if is_binary(k) and String.downcase(k) == "content-type" and json_media?(v),
          do: S.delprop(headers, k)
      end)

      if not media_header?(headers, "content-type"),
        do: S.setprop(headers, "content-type", media)
    end

    headers
  end

  # A binary, of bytes or text, sent as it is.
  def raw_body(reqdata), do: if(S.ismap(reqdata), do: S.getprop(reqdata, @raw_body), else: nil)

  # ---- prepare_* -----------------------------------------------------------

  @method_map %{
    "create" => "POST",
    "update" => "PUT",
    "load" => "GET",
    "list" => "GET",
    "remove" => "DELETE",
    "patch" => "PATCH"
  }

  # Whether a comma-separated allow option names the item: whole names, any case.
  def allowed?(names, item) when is_binary(names) and is_binary(item) and item != "" do
    want = String.upcase(item)
    names |> String.split(",") |> Enum.any?(fn name -> String.upcase(String.trim(name)) == want end)
  end

  def allowed?(_names, _item), do: false

  def prepare_method_impl(ctx) do
    opname = S.getprop(S.getprop(ctx, "op"), "name")

    # The API definition is authoritative: a POST-only or PATCH-based API
    # exposes `update` as POST or PATCH, not the PUT the op name implies.
    # Only fall back to the op-name convention when the point has no method.
    case S.getprop(S.getprop(ctx, "point"), "method") do
      m when is_binary(m) and m != "" -> String.upcase(m)
      # No GET catch-all: an unrecognised op must fall through to the
      # allow.method gate, not be silently issued as a GET.
      _ -> Map.get(@method_map, opname)
    end
  end

  def prepare_headers_impl(ctx) do
    options = opts_map(S.getprop(ctx, "client"))
    headers = S.getprop(options, "headers")

    out =
      if headers == nil do
        S.jm([])
      else
        cloned = S.clone(headers)
        if S.ismap(cloned), do: cloned, else: S.jm([])
      end

    out = media_headers(S.getprop(ctx, "point"), out)

    # A header argument replaces a default of the same name, whatever its case.
    Enum.each(call_args(ctx, "header"), fn {_name, wire, val} ->
      if val != nil do
        key = String.downcase(wire)

        Enum.each(H.entries(out), fn {k, _} ->
          if is_binary(k) and String.downcase(k) == key, do: S.delprop(out, k)
        end)

        S.setprop(out, key, S.stringify(val))
      end
    end)

    # A cookie argument travels in the cookie header, form serialized and
    # percent-encoded, replacing a cookie of the same name among those the
    # caller's headers already send.
    sent = Enum.filter(call_args(ctx, "cookie"), fn {_name, _wire, val} -> val != nil end)

    if sent != [] do
      names =
        Enum.flat_map(sent, fn {_name, wire, val} ->
          if S.ismap(val), do: Enum.map(S.keysof(val), &S.escurl/1), else: [wire]
        end)

      given =
        Enum.filter(H.entries(out), fn {k, _} -> is_binary(k) and String.downcase(k) == "cookie" end)

      kept = Enum.flat_map(given, fn {_, v} -> if is_binary(v), do: cookie_keep(v, names), else: [] end)

      Enum.each(given, fn {k, _} -> S.delprop(out, k) end)

      pairs =
        Enum.flat_map(sent, fn {_name, wire, val} ->
          case cookie_pair(wire, val) do
            "" -> []
            pair -> [pair]
          end
        end)

      if kept ++ pairs != [], do: S.setprop(out, "cookie", Enum.join(kept ++ pairs, "; "))
    end

    out
  end

  # The caller's cookie pieces with the named cookies removed: a cookie is one
  # ;-delimited piece, whatever its value holds.
  def cookie_keep(header, names) do
    header
    |> String.split(";")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(fn cookie -> cookie == "" or cookie_name(cookie) in names end)
  end

  defp cookie_name(cookie), do: cookie |> String.split("=", parts: 2) |> hd() |> String.trim()

  # The form style of a cookie parameter: a list repeats the name, a map sends
  # its own keys, and every value is percent-encoded.
  defp cookie_pair(wire, val) do
    esc = fn v -> S.escurl(S.stringify(v)) end

    pairs =
      cond do
        S.islist(val) ->
          Enum.map(H.entries(val), fn {_i, item} -> wire <> "=" <> esc.(item) end)

        S.ismap(val) ->
          Enum.map(S.keysof(val), fn k -> S.escurl(k) <> "=" <> esc.(S.getprop(val, k)) end)

        true ->
          [wire <> "=" <> esc.(val)]
      end

    Enum.join(pairs, "; ")
  end

  def prepare_body_impl(ctx) do
    op = S.getprop(ctx, "op")

    if S.getprop(op, "input") != "data" do
      match_body(ctx)
    else
      refused = ProjectName.Binary.lift_sources(ctx)
      kind = S.getprop(S.getprop(S.getprop(ctx, "point"), "body"), "kind")

      cond do
        refused != nil ->
          refused

        kind == "raw" ->
          case Map.get(S.getprop(ctx, "sources") || %{}, @raw_body) do
            %ProjectName.BinarySource{kind: "bytes", data: data} -> data
            %ProjectName.BinarySource{} = src -> ProjectName.BodyPlan.new([src], src.type)
            raw -> if ProjectName.Transfer.streamed?(raw), do: read_within(ctx, raw), else: raw
          end

        kind in ["form", "multipart"] ->
          encode_body(ctx, kind, transform_request(ctx))

        true ->
          transform_request(ctx)
      end
    end
  end

  # A caller's bare stream as the body is read into memory before the first
  # attempt, so a retry sends the same bytes; past maxBuffer the read stops
  # there and the call fails before any request.
  defp read_within(ctx, stream) do
    max = ProjectName.Transfer.max_buffer(ctx)

    stream
    |> Enum.reduce_while({[], 0}, fn chunk, {acc, n} ->
      chunk = if is_binary(chunk), do: chunk, else: IO.iodata_to_binary(chunk)
      n = n + byte_size(chunk)
      if n > max, do: {:halt, :over}, else: {:cont, {[acc, chunk], n}}
    end)
    |> case do
      :over ->
        Context.make_error(ctx, "binary_too_large", "A stream given as the body is read into memory before " <>
          "it is sent, and this one is longer than maxBuffer (#{max} bytes): send it as " <>
          "ProjectName.Binary.stream(client, stream), which the binary feature streams.")

      {acc, _} ->
        IO.iodata_to_binary(acc)
    end
  end

  # The encoded body, with its content type replacing any the headers carry:
  # a multipart boundary is the encoder's alone to choose.
  defp encode_body(ctx, kind, data) do
    encode = S.getprop(S.getprop(S.getprop(ctx, "utility"), "codec"), kind)

    encoded =
      if is_function(encode, 3),
        do: encode.(ctx, data, S.getprop(ctx, "sources") || %{}),
        else: Context.make_error(ctx, "body_codec_missing", "This SDK was generated without a " <> kind <> " encoder.")

    headers = S.getprop(S.getprop(ctx, "spec"), "headers")

    cond do
      H.is_error(encoded) ->
        encoded

      true ->
        if S.ismap(headers) do
          Enum.each(H.entries(headers), fn {k, _} ->
            if is_binary(k) and String.downcase(k) == "content-type", do: S.delprop(headers, k)
          end)

          S.setprop(headers, "content-type", encoded["type"])
        end

        encoded["body"]
    end
  end

  # A list, load or remove routed to a method with a body sends the match
  # fields that body declares, never a path parameter, and never a header,
  # cookie or query argument the body does not also declare as a field.
  defp match_body(ctx) do
    point = S.getprop(ctx, "point")

    case point_names(point, "fields") do
      [] ->
        nil

      fields ->
        reqmatch = S.getprop(ctx, "reqmatch")

        routed =
          point_names(point, "params") ++
            arg_names(point, "args.params") ++
            Enum.flat_map(["header", "cookie", "query"], &unkept_arg_names(point, &1))

        body = S.jm([])

        Enum.each(fields, fn name ->
          val = S.getprop(reqmatch, name)
          if val != nil and name != "$action" and name not in routed, do: S.setprop(body, name, val)
        end)

        body
    end
  end

  defp unkept_arg_names(point, kind) do
    defs = S.getpath(point, "args." <> kind)

    if S.islist(defs) and S.size(defs) > 0 do
      0..(S.size(defs) - 1)
      |> Enum.map(&S.getelem(defs, &1))
      |> Enum.reject(&(true == S.getprop(&1, "field")))
      |> Enum.map(&S.getprop(&1, "name"))
    else
      []
    end
  end

  def prepare_params_impl(ctx) do
    point = S.getprop(ctx, "point")

    params =
      if point != nil do
        args = S.getprop(point, "args")

        if S.ismap(args) do
          p = S.getprop(args, "params")
          if S.islist(p), do: p, else: S.jt([])
        else
          S.jt([])
        end
      else
        S.jt([])
      end

    out = S.jm([])
    n = S.size(params)

    if n > 0 do
      Enum.each(0..(n - 1), fn i ->
        pd = S.getelem(params, i)
        val = param(ctx, pd)

        if val != nil and S.ismap(pd) do
          name = S.getprop(pd, "name")
          if is_binary(name) and name != "", do: S.setprop(out, name, val)
        end
      end)
    end

    out
  end

  def prepare_path_impl(ctx) do
    point = S.getprop(ctx, "point")

    parts =
      if point != nil do
        p = S.getprop(point, "parts")
        if S.islist(p), do: p, else: S.jt([])
      else
        S.jt([])
      end

    S.join(parts, "/", true)
  end

  # The names in one of a point's lists of names, as its params and fields are.
  defp point_names(nil, _key), do: []

  defp point_names(point, key) do
    names = S.getprop(point, key)

    if S.islist(names),
      do: H.entries(names) |> Enum.map(&elem(&1, 1)) |> Enum.filter(&is_binary/1),
      else: []
  end

  # The names in one of a point's lists of argument definitions.
  defp arg_names(nil, _path), do: []

  defp arg_names(point, path) do
    defs = S.getpath(point, path)

    if S.islist(defs) and S.size(defs) > 0 do
      Enum.map(0..(S.size(defs) - 1), fn i -> S.getprop(S.getelem(defs, i), "name") end)
    else
      []
    end
  end

  def prepare_query_impl(ctx) do
    point = S.getprop(ctx, "point")
    reqmatch = H.or_(S.getprop(ctx, "reqmatch"), S.jm([]))

    params =
      if point != nil do
        p = S.getprop(point, "params")
        if S.islist(p), do: p, else: S.jt([])
      else
        S.jt([])
      end

    param_strs =
      if S.size(params) == 0 do
        []
      else
        Enum.map(0..(S.size(params) - 1), fn i -> S.getelem(params, i) end)
      end

    # A path parameter travels in the path. The generated config lists them
    # as args.params, which prepare_params reads; params is the older list.
    # A header or cookie parameter travels in the headers, which prepare_headers
    # fills, and a field the point's body declares travels in the body, which
    # prepare_body fills, unless a query parameter shares its name: then both
    # are sent.
    declared = arg_names(point, "args.query")

    elsewhere =
      arg_names(point, "args.header") ++ arg_names(point, "args.cookie") ++ point_names(point, "fields")

    param_strs =
      param_strs ++ arg_names(point, "args.params") ++ Enum.reject(elsewhere, &(&1 in declared))

    # A query parameter travels under the name the definition gives it, its
    # orig, which the model may have renamed for the caller.
    aquery = if point != nil, do: S.getpath(point, "args.query"), else: nil

    wire =
      if S.islist(aquery) and S.size(aquery) > 0 do
        Enum.reduce(0..(S.size(aquery) - 1), %{}, fn i, acc ->
          qd = S.getelem(aquery, i)
          name = S.getprop(qd, "name")
          orig = S.getprop(qd, "orig")

          if is_binary(name) and is_binary(orig) and orig != "",
            do: Map.put(acc, name, orig),
            else: acc
        end)
      else
        %{}
      end

    out = S.jm([])

    Enum.each(H.entries(reqmatch), fn {key, val} ->
      if val != nil and is_binary(key) and key != "$action" and
           not Enum.member?(param_strs, key) do
        S.setprop(out, Map.get(wire, key, key), val)
      end
    end)

    # A create or update passes its query arguments in its data, and the
    # client's params option gives one the call does not.
    Enum.each(call_args(ctx, "query"), fn {name, orig, val} ->
      if not Enum.member?(param_strs, name) do
        val =
          if val == nil and S.getprop(out, orig) == nil,
            do: param_default(ctx, name, orig),
            else: val

        if val != nil, do: S.setprop(out, orig, val)
      end
    end)

    out
  end

  # ---- graphql -------------------------------------------------------------
  #
  # GraphQL transport. API-INDEPENDENT: every GraphQL SDK this generator
  # produces uses this code unchanged. The API-specific part — which
  # operations exist and what each one's document is — is model data,
  # computed once by apidef and emitted into Config.
  #
  # Two jobs:
  #
  #   graphql_body   — build %{query, variables} for a point, binding the
  #                    op's arguments to the document's declared variables.
  #
  #   graphql_errors — lift a GraphQL failure into an SDK error. GraphQL
  #                    reports failures as a top-level `errors` array under
  #                    HTTP 200, so the status-driven path in result_basic
  #                    never sees them.

  # Map a GraphQL error to the same error codes the HTTP path produces, so a
  # caller handles auth or rate limiting identically on both transports.
  # Servers put the machine-readable code in `extensions.code`; Linear-style
  # APIs use `extensions.type`.
  def graphql_error_code(gqlerr) do
    ext = S.getprop(gqlerr, "extensions")

    code = strv(S.getprop(ext, "code"))
    code = if code == "", do: strv(S.getprop(ext, "type")), else: code
    raw = String.upcase(code)

    cond do
      String.contains?(raw, "AUTH") or String.contains?(raw, "FORBIDDEN") or
          String.contains?(raw, "UNAUTHENTICATED") ->
        "request_auth"

      String.contains?(raw, "RATELIMIT") or String.contains?(raw, "RATE_LIMIT") or
          String.contains?(raw, "TOO_MANY") ->
        "request_ratelimit"

      String.contains?(raw, "BAD_USER_INPUT") or String.contains?(raw, "VALIDATION") or
          String.contains?(raw, "INVALID") ->
        "request_invalid"

      true ->
        "request_graphql"
    end
  end

  # Build the request body for a GraphQL point.
  #
  # Variables come from the op's own arguments: a named variable binds to the
  # like-named argument (`from`), and the input-object variable (empty
  # `from`) takes the request data as a whole — which is what makes a
  # generated create/update call look exactly like its REST equivalent.
  def graphql_body_impl(ctx) do
    gql = S.getprop(S.getprop(ctx, "point"), "graphql")

    if not S.ismap(gql) do
      nil
    else
      # reqmatch/reqdata hold the caller's arguments for THIS call; data/match
      # hold the entity's current state. Which pair depends on whether the op
      # takes match or data input. A named variable falls back to the current
      # state, so updating a loaded entity with just {title} still binds the
      # stored id the mutation requires.
      op = S.getprop(ctx, "op")
      datainput = S.getprop(op, "input") == "data"

      reqsrc =
        if datainput, do: S.getprop(ctx, "reqdata"), else: S.getprop(ctx, "reqmatch")

      datasrc =
        if datainput, do: S.getprop(ctx, "data"), else: S.getprop(ctx, "match")

      reqsrc = if S.ismap(reqsrc), do: reqsrc, else: S.jm([])
      datasrc = if S.ismap(datasrc), do: datasrc, else: S.jm([])

      variables = S.jm([])
      varlist = S.getprop(gql, "vars")
      n = if S.islist(varlist), do: S.size(varlist), else: 0

      if n > 0 do
        Enum.each(0..(n - 1), fn i ->
          spec = S.getelem(varlist, i)

          if S.ismap(spec) do
            name = strv(S.getprop(spec, "name"))
            from = strv(S.getprop(spec, "from"))

            cond do
              name == "" ->
                nil

              from == "" ->
                # The input object IS the request body. Strip the action
                # selector, which is an SDK-side point discriminator, not an
                # API field.
                body = S.jm([])

                Enum.each(H.entries(reqsrc), fn {key, val} ->
                  if key != "$action", do: S.setprop(body, key, val)
                end)

                S.setprop(variables, name, body)

              true ->
                # Only send variables the caller actually supplied: sending
                # an explicit null would clear a field on many APIs.
                # Explicit nil check, not `||`: a caller-supplied `false` is a
                # value, and `||` would treat it as absent and substitute the
                # current state — sending the opposite of what was asked.
                val = S.getprop(reqsrc, from)
                val = if val == nil, do: S.getprop(datasrc, from), else: val
                if val != nil, do: S.setprop(variables, name, val)
            end
          end
        end)
      end

      S.jm(["query", S.getprop(gql, "doc"), "variables", variables])
    end
  end

  # Inspect a decoded GraphQL response body and record a failure when the
  # server reported one. Returns true when an error was recorded.
  #
  # Partial data (`data` alongside `errors`) is treated as failure: the REST
  # surface has no partial-success concept, and silently returning half an
  # object would be worse than failing.
  def graphql_errors_impl(ctx) do
    result = S.getprop(ctx, "result")
    point = S.getprop(ctx, "point")

    errors = if result == nil, do: nil, else: S.getprop(S.getprop(result, "body"), "errors")

    count = if S.islist(errors), do: S.size(errors), else: 0

    if result == nil or S.getprop(point, "kind") != "graphql" or count == 0 do
      false
    else
      first = S.getelem(errors, 0)
      msg = strv(S.getprop(first, "message"))
      msg = if msg == "", do: "graphql error", else: msg
      msg = if 1 < count, do: msg <> " (+" <> Integer.to_string(count - 1) <> " more)", else: msg

      S.setprop(
        result,
        "err",
        Context.make_error(ctx, graphql_error_code(first), "graphql: " <> msg)
      )

      S.setprop(result, "ok", false)

      true
    end
  end

  # ---- result_* ------------------------------------------------------------

  def result_basic_impl(ctx) do
    response = S.getprop(ctx, "response")
    result = S.getprop(ctx, "result")

    if result != nil and response != nil do
      status = S.getprop(response, "status")
      S.setprop(result, "status", status)
      S.setprop(result, "status_text", S.getprop(response, "status_text"))

      cond do
        is_integer(status) and status >= 400 ->
          msg = "request: " <> Integer.to_string(status) <> ": " <> H.or_(S.getprop(result, "status_text"), "")
          re = S.getprop(result, "err")

          if re != nil do
            prevmsg = err_msg(re)
            S.setprop(result, "err", Context.make_error(ctx, "request_status", prevmsg <> ": " <> msg))
          else
            S.setprop(result, "err", Context.make_error(ctx, "request_status", msg))
          end

        S.getprop(response, "err") != nil ->
          S.setprop(result, "err", S.getprop(response, "err"))

        true ->
          :ok
      end
    end

    result
  end

  defp err_msg(e) do
    cond do
      match?(%ProjectName.Error{}, e) -> e.msg
      is_exception(e) -> Exception.message(e)
      is_binary(e) -> e
      true -> S.stringify(e)
    end
  end

  def result_body_impl(ctx) do
    response = S.getprop(ctx, "response")
    result = S.getprop(ctx, "result")
    raw = S.getprop(S.getprop(S.getprop(ctx, "utility"), "codec"), "raw")
    status = S.getprop(result, "status")

    if result != nil and response != nil and is_function(raw, 1) and
         S.getprop(S.getprop(S.getprop(ctx, "point"), "response"), "kind") == "raw" and
         S.getprop(result, "err") == nil and S.getprop(response, "err") == nil and
         is_integer(status) and status < 400 do
      raw.(ctx)
    else
      if is_integer(status) and status >= 400 and S.getprop(response, "stream") != nil and
           binary_response?(S.getprop(ctx, "point"), body_header(S.getprop(response, "headers"), "content-type")),
         do: error_preview(response)

      json_body(ctx, response, result)
    end

    result
  end

  @error_body_max 65536

  # An error answer to a file point, read to a small bound for its preview
  # and the rest let go. A body the transport read whole (:httpc gives any
  # status but a 200 or a 206 whole) is bounded by maxBuffer alone.
  defp error_preview(response) do
    taken =
      try do
        Enum.reduce_while(response |> S.getprop("stream") |> ProjectName.Transfer.guarded(& raise(&1)), {[], 0}, fn chunk, {acc, n} ->
          chunk = if is_binary(chunk), do: chunk, else: to_string(chunk)
          room = @error_body_max - n

          if byte_size(chunk) >= room,
            do: {:halt, {[acc, binary_part(chunk, 0, room)], @error_body_max}},
            else: {:cont, {[acc, chunk], n + byte_size(chunk)}}
        end)
        |> elem(0)
        |> IO.iodata_to_binary()
      rescue
        _ -> ""
      end

    ProjectName.Transfer.cancel_body(response)
    text = lossy_text(taken)
    S.setprop(response, "body", text)

    case safe_json(text) do
      {:ok, v} -> S.setprop(response, "json_func", fn -> v end)
      _ -> :ok
    end
  end

  defp json_body(ctx, response, result) do
    if result != nil and response != nil do
      jf = S.getprop(response, "json_func")
      body = S.getprop(response, "body")
      if jf != nil and body != nil and S.isfunc(jf), do: S.setprop(result, "body", jf.())
      if is_binary(body), do: S.setprop(result, "text", body)

      if S.getprop(response, "unreadable") == true do
        spec = S.getprop(ctx, "spec")
        sent = if spec != nil, do: S.getprop(spec, "headers")

        S.setprop(result, "err",
          unreadable_body(ctx, S.getprop(result, "status"), S.getprop(result, "headers"), body, sent,
            S.getprop(result, "err")))
      end
    end

    result
  end

  @body_preview_length 160

  # A body that is not JSON. An HTTP failure keeps its own error, with the
  # response described; otherwise the code tells a wrong content type from
  # malformed JSON.
  def unreadable_body(ctx, status, headers, text, sent, failed) do
    type = body_header(headers, "content-type")
    agent = to_string(clean(ctx, body_header(sent, "user-agent")))

    # Only text is quoted: bytes are a file's, by the model or by their type.
    quoted = text != nil and not binary_response?(S.getprop(ctx, "point"), type)

    detail =
      "HTTP " <> to_string(status) <> ", content-type " <> if(type == "", do: "none", else: type) <>
        ", user-agent " <> if(agent == "", do: "transport default", else: agent) <>
        if(quoted, do: ", body: " <> body_preview(ctx, text), else: "")

    cond do
      match?(%ProjectName.Error{}, failed) ->
        %{failed | msg: failed.msg <> " (" <> detail <> ")"}

      failed != nil ->
        %RuntimeError{message: err_msg(failed) <> " (" <> detail <> ")"}

      type == "" or String.contains?(String.downcase(type), "json") ->
        Context.make_error(ctx, "response_json_invalid", "response: body is not valid JSON (" <> detail <> ")")

      true ->
        Context.make_error(ctx, "response_content_type",
          "response: expected JSON, got " <> type <> " (" <> detail <> ")")
    end
  end

  defp body_header(headers, name) do
    if S.ismap(headers) do
      case Enum.find(H.entries(headers), fn {k, _v} -> String.downcase(to_string(k)) == name end) do
        {_k, v} -> to_string(v)
        nil -> ""
      end
    else
      ""
    end
  end

  # Cleaned whole: a secret the bound would split could leave its prefix.
  defp body_preview(ctx, text) do
    flat = to_string(clean(ctx, String.trim(Regex.replace(~r/\s+/, to_string(text), " "))))
    points = String.codepoints(flat)

    if length(points) > @body_preview_length,
      do: Enum.join(Enum.take(points, @body_preview_length)) <> "...",
      else: flat
  end

  def result_headers_impl(ctx) do
    response = S.getprop(ctx, "response")
    result = S.getprop(ctx, "result")

    if result != nil do
      h = if response != nil, do: S.getprop(response, "headers")

      cond do
        response != nil and h != nil and S.ismap(h) -> S.setprop(result, "headers", h)
        true -> S.setprop(result, "headers", S.jm([]))
      end
    end

    result
  end

  # ---- transform_* ---------------------------------------------------------

  # `$action` selects the point (see make_point_impl); it is never an API
  # field, so the body is a copy without it. The caller's map is left
  # untouched.
  defp strip_action(reqdata), do: omit_keys(reqdata, ["$action"])

  # A header, cookie or query argument travels where prepare_headers_impl or
  # prepare_query_impl sends it, so the body is built from the request data
  # without it, unless the point marks it as a field the body keeps.
  defp routed_arg_names(ctx) do
    (call_args(ctx, "header") ++ call_args(ctx, "cookie") ++ call_args(ctx, "query"))
    |> Enum.map(&elem(&1, 0))
    |> Enum.reject(&field_arg?(ctx, &1))
  end

  defp field_arg?(ctx, name) do
    point = S.getprop(ctx, "point")

    point != nil and
      Enum.any?(["header", "cookie", "query"], fn kind ->
        defs = S.getpath(point, "args." <> kind)

        S.islist(defs) and S.size(defs) > 0 and
          Enum.any?(0..(S.size(defs) - 1), fn i ->
            ad = S.getelem(defs, i)
            name == S.getprop(ad, "name") and true == S.getprop(ad, "field")
          end)
      end)
  end

  defp omit_keys(reqdata, names) do
    if S.ismap(reqdata) and Enum.any?(names, &S.haskey(reqdata, &1)) do
      body = S.jm([])

      Enum.each(H.entries(reqdata), fn {key, val} ->
        if key not in names, do: S.setprop(body, key, val)
      end)

      body
    else
      reqdata
    end
  end

  def transform_request_impl(ctx) do
    spec = S.getprop(ctx, "spec")
    point = S.getprop(ctx, "point")
    if spec != nil, do: S.setprop(spec, "step", "reqform")

    data = omit_keys(S.getprop(ctx, "reqdata"), routed_arg_names(ctx))
    transform = H.to_map(S.getprop(point, "transform"))

    reqdata =
      if transform == nil do
        data
      else
        reqform = S.getprop(transform, "req")

        if reqform == nil do
          data
        else
          fields = body_fields(reqform)
          body = S.transform(S.jm(["reqdata", canonical_data(data, fields)]), reqform)
          pass_through(point, data, body, fields)
        end
      end

    strip_action(reqdata)
  end

  # The request data read the way the transform reads it, as a copy holding
  # each field of a flat transform under its canonical name only.
  def canonical_request(point, data) do
    transform = if point != nil, do: H.to_map(S.getprop(point, "transform"))
    fields = if transform != nil, do: body_fields(S.getprop(transform, "req"))

    if fields == nil or not S.ismap(data) do
      data
    else
      out = S.jm([])
      Enum.each(H.entries(canonical_data(data, fields)), fn {key, val} -> S.setprop(out, key, val) end)
      canons = MapSet.new(fields, fn {_, canon} -> canon end)

      Enum.each(fields, fn {orig, _} ->
        if not MapSet.member?(canons, orig), do: S.delprop(out, orig)
      end)

      out
    end
  end

  # The {original, canonical} name pairs of a request transform that maps each
  # top-level body field to one request data field; nil for any other shape.
  defp body_fields(reqform) do
    pairs =
      if S.ismap(reqform) do
        Enum.map(H.entries(reqform), fn {key, val} ->
          case is_binary(val) && Regex.run(~r/\A`reqdata\.([A-Za-z_][A-Za-z0-9_]*)`\z/, val) do
            [_, canon] -> {key, canon}
            _ -> nil
          end
        end)
      else
        []
      end

    if pairs != [] and Enum.all?(pairs, &(&1 != nil)), do: pairs, else: nil
  end

  # The request data with each field given only under its original name copied
  # to its canonical name, which the transform reads.
  defp canonical_data(data, fields) do
    given =
      if fields != nil and S.ismap(data) do
        Enum.filter(fields, fn {orig, canon} ->
          orig != canon and S.getprop(data, canon) == nil and S.getprop(data, orig) != nil
        end)
      else
        []
      end

    if given == [] do
      data
    else
      out = S.jm([])
      Enum.each(H.entries(data), fn {key, val} -> S.setprop(out, key, val) end)
      Enum.each(given, fn {orig, canon} -> S.setprop(out, canon, S.getprop(data, orig)) end)
      out
    end
  end

  # Every name, in either spelling, of a point's arguments and its id alias.
  defp arg_alias_names(point) do
    args =
      Enum.flat_map(["params", "header", "cookie", "query"], fn kind ->
        defs = if point != nil, do: S.getpath(point, "args." <> kind)

        if S.islist(defs) and S.size(defs) > 0 do
          Enum.flat_map(0..(S.size(defs) - 1), fn i ->
            ad = S.getelem(defs, i)
            [S.getprop(ad, "name"), S.getprop(ad, "orig")]
          end)
        else
          []
        end
      end)

    alias_map = if point != nil, do: S.getprop(point, "alias")

    aliases =
      if S.ismap(alias_map),
        do: Enum.flat_map(H.entries(alias_map), fn {key, val} -> [key, val] end),
        else: []

    MapSet.new(Enum.filter(args ++ aliases, &is_binary/1))
  end

  # A field the point neither sends nor routes keeps the name the caller gave.
  defp pass_through(point, data, body, fields) do
    kind = if point != nil, do: S.getpath(point, "body.kind")

    if fields == nil or not S.ismap(data) or not S.ismap(body) or kind in ["form", "multipart"] do
      body
    else
      known =
        Enum.reduce(fields, arg_alias_names(point), fn {orig, canon}, acc ->
          acc |> MapSet.put(orig) |> MapSet.put(canon)
        end)

      Enum.each(H.entries(data), fn {key, val} ->
        if is_binary(key) and not String.starts_with?(key, "$") and
             not MapSet.member?(known, key) and not S.haskey(body, key) do
          S.setprop(body, key, val)
        end
      end)

      body
    end
  end

  def transform_response_impl(ctx) do
    spec = S.getprop(ctx, "spec")
    result = S.getprop(ctx, "result")
    point = S.getprop(ctx, "point")
    if spec != nil, do: S.setprop(spec, "step", "resform")

    if result == nil or S.getprop(result, "ok") != true do
      nil
    else
      transform = H.to_map(S.getprop(point, "transform"))

      if transform == nil do
        nil
      else
        resform = S.getprop(transform, "res")

        if resform == nil do
          nil
        else
          resdata =
            S.transform(
              S.jm([
                "ok", S.getprop(result, "ok"),
                "status", S.getprop(result, "status"),
                "statusText", S.getprop(result, "status_text"),
                "headers", S.getprop(result, "headers"),
                "body", S.getprop(result, "body"),
                "err", S.getprop(result, "err"),
                "resdata", S.getprop(result, "resdata"),
                "resmatch", S.getprop(result, "resmatch")
              ]),
              resform
            )

          S.setprop(result, "resdata", resdata)
          resdata
        end
      end
    end
  end

  # ---- fetcher -------------------------------------------------------------

  def fetcher_impl(ctx, fullurl, fetchdef) do
    client = S.getprop(ctx, "client")
    mode = S.getprop(client, "mode")

    if mode != "live" do
      {nil,
       Context.make_error(ctx, "fetch_mode_block",
         "Request blocked by mode: \"" <> to_string(mode) <> "\" (URL was: \"" <> fullurl <> "\")")}
    else
      options = opts_map(client)

      if S.getpath(options, "feature.test.active") == true do
        {nil,
         Context.make_error(ctx, "fetch_test_block",
           "Request blocked as test feature is active (URL was: \"" <> fullurl <> "\")")}
      else
        sys_fetch = S.getpath(options, "system.fetch")

        # A request that moves a file asks any fetch not to follow, and the
        # hop rule below decides each redirect, unless the caller set one.
        governed = governed?(ctx, fetchdef)
        follows = S.getprop(fetchdef, "redirect") in [nil, "follow"]
        if governed, do: S.setprop(fetchdef, "redirect", "manual")

        cond do
          sys_fetch == nil ->
            case tls_trust(options) do
              {:error, msg} ->
                {nil, Context.make_error(ctx, "fetch_tls", msg)}

              trust ->
                send = fn u, d -> default_http_fetch(ctx, u, d, trust) end
                getonly_refusal(ctx, fullurl, fetchdef) || follow_redirects(ctx, fullurl, fetchdef, 0, send, governed, follows)
            end

          S.isfunc(sys_fetch) ->
            send = fn u, d -> timed_supplied(ctx, sys_fetch, u, d) end
            if governed, do: follow_redirects(ctx, fullurl, fetchdef, 0, send, true, follows), else: send.(fullurl, fetchdef)

          true ->
            {nil, Context.make_error(ctx, "fetch_invalid", "system.fetch is not a valid function")}
        end
      end
    end
  end

  # A request that moves a file: a transfer's, or one whose body carries one.
  defp governed?(ctx, fetchdef),
    do: ProjectName.Transfer.of(ctx, fetchdef) != nil or map_size(S.getprop(ctx, "sources") || %{}) > 0

  # The guard's refusal of a request the secrets feature's providers send, or nil.
  def getonly_error(ctx, method, url) do
    case getonly_refusal(ctx, url, S.jm(["method", method])) do
      {nil, err} -> err
      nil -> nil
    end
  end

  # A supplied fetch on a file transfer, under the transfer's limits: connect
  # until it returns (the call is all of it this side can see), then idle
  # between the chunks of the response stream it answers.
  defp timed_supplied(ctx, sys_fetch, fullurl, fetchdef) do
    limits = ProjectName.Transfer.limits(ctx)

    if ProjectName.Transfer.of(ctx, fetchdef) == nil or (limits.connect <= 0 and limits.idle <= 0) do
      sys_fetch.(fullurl, fetchdef)
    else
      task =
        Task.async(fn ->
          try do
            {:ok, sys_fetch.(fullurl, fetchdef)}
          rescue
            e -> {:raised, e, __STACKTRACE__}
          end
        end)

      wait = if limits.connect > 0, do: limits.connect, else: :infinity

      case Task.yield(task, wait) || Task.shutdown(task, :brutal_kill) do
        {:ok, {:ok, {res, err}}} -> {idle_stream(ctx, res, limits.idle), err}
        {:ok, {:raised, e, st}} -> reraise e, st
        {:exit, reason} -> {nil, inspect(reason)}
        nil -> {nil, ProjectName.Transfer.timeout_error(ctx, "connect", limits.connect)}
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
              idle -> raise ProjectName.Transfer.timeout_error(ctx, "idle", idle)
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

  # A GET-only live run refuses any other method before it is sent. The error
  # names the path alone: the query can carry a credential.
  defp getonly_refusal(ctx, fullurl, fetchdef) do
    method = H.or_(S.getprop(fetchdef, "method"), "GET") |> to_string() |> String.upcase()

    if System.get_env("VOXGIG_GETONLY_GUARD") == "TRUE" and method not in ["", "GET"] do
      rest =
        case String.split(fullurl, "://", parts: 2) do
          [_, tail] -> Regex.replace(~r/^[^\/?#]*/, tail, "")
          [whole] -> whole
        end

      path = rest |> String.split(["?", "#"], parts: 2) |> hd()
      path = if path == "", do: "/", else: path
      {nil, Context.make_error(ctx, "fetch_getonly_block", "[GET-ONLY GUARD] blocked #{method} #{path}")}
    end
  end

  @redirect_status [300, 301, 302, 303, 307, 308]
  @redirect_max 5
  @credential_headers ~w(authorization cookie proxy-authorization)

  # :httpc follows a redirect with every header but authorization and cookie,
  # and sends a POST's body on to wherever a 307 points. Followed here
  # instead, where :httpc followed: each hop passes the GET-only guard; past
  # @redirect_max hops, or where a body would go to another origin, the 3xx
  # is the answer.
  defp follow_redirects(ctx, url, fetchdef, hops, send, governed, follows) do
    {res, err} = send.(url, fetchdef)

    hop =
      cond do
        not governed -> next_hop(ctx, url, fetchdef, res, err, hops)
        err == nil and S.ismap(res) and followed_itself?(url, res) ->
          ProjectName.Transfer.cancel_body(res)
          {:refused, ProjectName.Transfer.redirect_refused(ctx, S.getprop(res, "status"),
            "the transport followed a redirect itself")}
        follows -> transfer_hop(ctx, url, fetchdef, res, err, hops)
        true -> nil
      end

    case hop do
      nil -> {res, err}
      {:refused, refusal} -> {nil, refusal}
      {next, nextdef} ->
        getonly_refusal(ctx, next, nextdef) ||
          case resign(ctx, url, next, nextdef) do
            {nil, refused} -> {nil, refused}
            {signed, _} -> follow_redirects(ctx, next, signed, hops + 1, send, governed, follows)
          end
    end
  end

  # A signature covers one request, so a same-origin hop is signed afresh;
  # a cross-origin hop has already lost it with the credentials.
  defp resign(ctx, url, next, nextdef) do
    signer = S.getprop(S.getprop(ctx, "client"), "_signer")

    if origin_of(next) == origin_of(url) and S.isfunc(signer),
      do: signer.(ctx, next, nextdef),
      else: {nextdef, nil}
  end

  # An answer that shows its fetch followed a redirect: marked so, or from
  # another origin than the one asked.
  defp followed_itself?(url, res) do
    final = S.getprop(res, "url")
    S.getprop(res, "redirected") == true or (is_binary(final) and final != "" and origin_of(final) != origin_of(url))
  end

  # The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
  # the authority. Empty is unset: nil for neither.
  defp tls_trust(options) do
    text = fn key ->
      case S.getpath(options, "tls." <> key) do
        v when is_binary(v) -> String.trim(v)
        _ -> ""
      end
    end

    fingerprint = text.("fingerprint")
    ca = text.("ca")
    pin = fingerprint |> String.downcase() |> String.replace_prefix("sha256:", "") |> String.replace(":", "")

    cond do
      fingerprint == "" and ca == "" -> nil
      fingerprint != "" and not Regex.match?(~r/^[0-9a-f]{64}$/, pin) ->
        {:error, "tls.fingerprint is not a SHA-256 fingerprint of 64 hex digits"}
      true -> %{pin: if(fingerprint == "", do: nil, else: Base.decode16!(pin, case: :lower)), ca: ca}
    end
  end

  # A certificate's validity against the clock, read off its own fields:
  # public_key's path validation is not asked about a self-signed peer.
  defp cert_in_date?({:OTPCertificate, tbs, _, _}) do
    {:Validity, not_before, not_after} = elem(tbs, 5)
    now = :calendar.datetime_to_gregorian_seconds(:calendar.universal_time())
    asn1_seconds(not_before) <= now and now <= asn1_seconds(not_after)
  end

  defp asn1_seconds({kind, chars}) do
    text = List.to_string(chars)

    {year, rest} =
      case kind do
        :utcTime ->
          {yy, rest} = String.split_at(text, 2)
          yy = String.to_integer(yy)
          {if(yy < 50, do: 2000 + yy, else: 1900 + yy), rest}

        :generalTime ->
          {yyyy, rest} = String.split_at(text, 4)
          {String.to_integer(yyyy), rest}
      end

    <<mo::binary-2, d::binary-2, h::binary-2, mi::binary-2, tail::binary>> = rest
    sec = case tail do
      <<ss::binary-2, _::binary>> -> String.to_integer(ss)
      _ -> 0
    end

    :calendar.datetime_to_gregorian_seconds(
      {{year, String.to_integer(mo), String.to_integer(d)}, {String.to_integer(h), String.to_integer(mi), sec}}
    )
  end

  # :httpc takes no pin, so the certificate is read first by a handshake
  # that sends nothing (verified against the ca where one is given) and
  # compared with the pin; the request's own handshake then trusts exactly
  # that certificate, and verifies the chain, the name and the dates.
  defp tls_options(fullurl, trust, bound) do
    uri = URI.parse(fullurl)
    host = String.to_charlist(uri.host)
    address = :inet.parse_address(host)
    address? = match?({:ok, _}, address)

    match = [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]

    common = [
      server_name_indication: if(address?, do: :disable, else: host),
      customize_hostname_check: match
    ]

    # The name the certificate must carry: the address, where the host is one,
    # which Erlang's own check leaves out once SNI is off.
    reference = if address?, do: [ip: elem(address, 1)], else: [dns_id: host]

    authority =
      for {:Certificate, der, _} <- :public_key.pem_decode(trust.ca), do: der

    anchored = fn anchors ->
      fn chain ->
        case Enum.find(chain, &(&1 in anchors)) do
          nil -> :unknown_ca
          der -> {:trusted_ca, der}
        end
      end
    end

    # Erlang refuses a self-signed peer outright, anchor or not, and asks
    # nothing more about it: one that is an anchor itself is accepted once its
    # dates and its name pass, since the usual checks never reach it.
    trusted = fn anchors ->
      named = fn cert -> :public_key.pkix_verify_hostname(cert, reference, match) end

      {fn cert, event, state ->
         case event do
           {:bad_cert, :selfsigned_peer} ->
             cond do
               :public_key.pkix_encode(:OTPCertificate, cert, :otp) not in anchors -> {:fail, event}
               not cert_in_date?(cert) -> {:fail, {:bad_cert, :cert_expired}}
               not named.(cert) -> {:fail, {:bad_cert, :hostname_check_failed}}
               true -> {:valid, state}
             end

           {:bad_cert, _} -> {:fail, event}
           {:extension, _} -> {:unknown, state}
           :valid -> {:valid, state}
           :valid_peer -> if named.(cert), do: {:valid, state}, else: {:fail, {:bad_cert, :hostname_check_failed}}
         end
       end, []}
    end

    verified = fn anchors ->
      [verify: :verify_peer, cacerts: anchors, partial_chain: anchored.(anchors), verify_fun: trusted.(anchors)] ++
        common
    end

    cond do
      trust.ca != "" and authority == [] ->
        {:error, "tls.ca holds no PEM certificate"}

      trust.pin == nil ->
        {:ok, verified.(authority)}

      true ->
        seen =
          if authority == [], do: [verify: :verify_none] ++ common, else: verified.(authority)

        case :ssl.connect(host, uri.port || 443, seen, if(is_number(bound) and bound > 0, do: trunc(bound), else: 30_000)) do
          {:ok, socket} ->
            peer = :ssl.peercert(socket)
            :ssl.close(socket)

            case peer do
              {:ok, der} ->
                if :crypto.hash(:sha256, der) == trust.pin,
                  do: {:ok, verified.([der])},
                  else: {:error, "the server's certificate is not the one tls.fingerprint names"}

              _ ->
                {:error, "the server presented no certificate"}
            end

          {:error, reason} ->
            {:error, "TLS with #{uri.host} failed: #{inspect(reason)}"}
        end
    end
  end

  @transfer_redirects [301, 302, 303, 307, 308]

  # A file transfer's redirect, which this loop reads itself (no fetch
  # follows one): another origin's Location is a secret before anything
  # records it, an upload never leaves its origin unless the hosts option
  # names the host, a streamed body is sent again only from its reopen, and
  # a request that carries a file never loses it to a hop nor takes a 3xx as
  # its answer. A read's unfollowed 3xx is the answer, refused by its status.
  defp transfer_hop(ctx, url, fetchdef, res, err, hops) do
    status = if err == nil and S.ismap(res), do: S.getprop(res, "status")
    location = if status != nil, do: S.getprop(S.getprop(res, "headers"), "location")
    method = H.or_(S.getprop(fetchdef, "method"), "GET") |> to_string() |> String.upcase()
    transfer = ProjectName.Transfer.of(ctx, fetchdef) || S.jm(["direction", "write"])
    filed = ProjectName.Transfer.upload?(transfer, fetchdef) and method not in ["GET", "HEAD"]
    next = if is_binary(location) and location != "", do: resolve_location(url, location)
    toget = status == 303 or (method == "POST" and status in [301, 302])

    refuse = fn why ->
      ProjectName.Transfer.cancel_body(res)
      {:refused, ProjectName.Transfer.redirect_refused(ctx, status, why)}
    end

    cond do
      status not in @transfer_redirects -> nil
      not is_binary(location) or location == "" -> if filed, do: refuse.("it names no location"), else: nil
      next == nil -> if filed, do: refuse.("its location is not a URL"), else: nil
      hops >= @redirect_max -> if filed, do: refuse.("it is past the redirect limit"), else: nil
      filed and toget and status != 303 -> refuse.("it would send the request again without its file")

      true ->
        cross = origin_of(next) != origin_of(url)
        if cross, do: ProjectName.Transfer.register_capability(ctx, next)
        why = ProjectName.Transfer.hop_refusal(ctx, transfer, fetchdef, url, next)
        body = if toget, do: nil, else: S.getprop(fetchdef, "body")
        reopen = S.getprop(fetchdef, "reopen")
        stream = ProjectName.Transfer.streamed?(body)

        cond do
          why != nil ->
            refuse.(why)

          stream and not is_function(reopen, 0) ->
            refuse.("its body, a stream, cannot be sent again")

          true ->
            ProjectName.Transfer.cancel_body(res)
            headers = S.jm([])

            Enum.each(H.entries(H.or_(S.getprop(fetchdef, "headers"), S.jm([]))), fn {name, value} ->
              dropped =
                (toget and String.starts_with?(String.downcase(to_string(name)), "content-")) or
                  (cross and credential?(ctx, name, value))

              if not dropped, do: S.setprop(headers, name, value)
            end)

            nextdef = S.jm([])

            Enum.each(H.entries(fetchdef), fn {key, value} ->
              if key not in ["method", "headers", "body"], do: S.setprop(nextdef, key, value)
            end)

            S.setprop(nextdef, "method", if(toget, do: "GET", else: method))
            S.setprop(nextdef, "headers", headers)
            if body != nil, do: S.setprop(nextdef, "body", if(stream, do: reopen.(), else: body))
            {next, nextdef}
        end
    end
  end

  # The request a redirect leads to, or nil where the response is the answer.
  defp next_hop(ctx, url, fetchdef, res, err, hops) do
    status = if err == nil and S.ismap(res), do: S.getprop(res, "status")
    location = if status != nil, do: S.getprop(S.getprop(res, "headers"), "location")
    method = H.or_(S.getprop(fetchdef, "method"), "GET") |> to_string() |> String.upcase()

    # As :httpc: a 300 for any method, the others for these alone.
    followed =
      S.getprop(fetchdef, "redirect") != "manual" and status in @redirect_status and
        is_binary(location) and location != "" and hops < @redirect_max and
        (status == 300 or method in ["GET", "HEAD", "OPTIONS", "TRACE", "POST"])

    next = if followed, do: resolve_location(url, location)

    if next != nil do
      # A POST answered by a 301, 302 or 303 becomes a GET without its body.
      toget = method == "POST" and status in [301, 302, 303]
      cross = origin_of(next) != origin_of(url)
      body = if toget, do: nil, else: S.getprop(fetchdef, "body")
      reopen = S.getprop(fetchdef, "reopen")
      # A streamed body is sent again only from its reopen, never read twice.
      stream = body != nil and not is_binary(body)
      body = if stream and is_function(reopen, 0), do: reopen.(), else: body

      if (stream and not is_function(reopen, 0)) or
           (cross and body != nil and method in ["POST", "PUT", "PATCH", "DELETE"]) do
        nil
      else
        headers = S.jm([])

        Enum.each(H.entries(H.or_(S.getprop(fetchdef, "headers"), S.jm([]))), fn {name, value} ->
          dropped =
            (toget and String.starts_with?(String.downcase(to_string(name)), "content-")) or
              (cross and credential?(ctx, name, value))

          if not dropped, do: S.setprop(headers, name, value)
        end)

        nextdef = S.jm([])

        Enum.each(H.entries(fetchdef), fn {key, value} ->
          if key not in ["method", "headers", "body"], do: S.setprop(nextdef, key, value)
        end)

        S.setprop(nextdef, "method", if(toget, do: "GET", else: method))
        S.setprop(nextdef, "headers", headers)
        if body != nil, do: S.setprop(nextdef, "body", body)
        {next, nextdef}
      end
    end
  end

  defp resolve_location(url, location) do
    URI.to_string(URI.merge(url, location))
  rescue
    _ -> nil
  end

  defp origin_of(url) do
    uri = URI.parse(url)
    {String.downcase(to_string(uri.scheme)), String.downcase(to_string(uri.host)), uri.port}
  end

  # What another origin is not sent: the names every client drops, and
  # whatever the SDK holds as a secret, by its name or by its value.
  defp credential?(ctx, name, value) do
    String.downcase(to_string(name)) in @credential_headers or clean_secret(ctx, name, value) == true
  end

  # Verification is on whatever the runtime's default: OTP before 26 sent an
  # https request unverified unless told otherwise, so the system store is
  # named where the runtime can read it (OTP 25 and later).
  defp default_tls(fullurl) do
    host = String.to_charlist(URI.parse(fullurl).host)
    address? = match?({:ok, _}, :inet.parse_address(host))

    try do
      [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        depth: 3,
        server_name_indication: if(address?, do: :disable, else: host),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    rescue
      UndefinedFunctionError -> nil
    end
  end

  defp default_http_fetch(ctx, fullurl, fetchdef, trust) do
    Application.ensure_all_started(:inets)
    Application.ensure_all_started(:ssl)

    tls =
      cond do
        not String.starts_with?(String.downcase(fullurl), "https:") -> {:ok, nil}
        trust != nil -> tls_options(fullurl, trust, S.getprop(fetchdef, "timeout"))
        true -> {:ok, default_tls(fullurl)}
      end

    case tls do
      {:error, msg} -> {nil, msg}
      {:ok, ssl} -> send_once(ctx, fullurl, fetchdef, ssl, httpc_profile(trust))
    end
  end

  # httpc pools connections by host and port alone, so a trust of the
  # client's own gets a profile of its own: a connection another trust (or
  # none) opened is never reused under it, nor its under theirs.
  defp httpc_profile(nil), do: :default

  defp httpc_profile(trust) do
    name = String.to_atom("projectname_tls_" <> Integer.to_string(:erlang.phash2({trust.pin, trust.ca})))

    case :inets.start(:httpc, profile: name) do
      {:ok, _} -> name
      {:error, {:already_started, _}} -> name
      _ -> name
    end
  end

  defp send_once(ctx, fullurl, fetchdef, ssl, profile) do

    method =
      H.or_(S.getprop(fetchdef, "method"), "GET") |> to_string() |> String.downcase() |> String.to_atom()

    body = S.getprop(fetchdef, "body")
    headers_node = H.or_(S.getprop(fetchdef, "headers"), S.jm([]))

    has_ua =
      Enum.any?(H.entries(headers_node), fn {k, _v} -> String.downcase(to_string(k)) == "user-agent" end)

    streamed = body != nil and not is_binary(body) and Enumerable.impl_for(body) != nil
    with_body = method in [:post, :put, :patch, :delete] and (is_binary(body) or streamed)
    content_type? = fn {k, _v} -> String.downcase(to_string(k)) == "content-type" end

    # :httpc takes a body's content type beside the headers, not among them.
    ctype =
      case Enum.find(H.entries(headers_node), content_type?) do
        {_k, v} -> to_string(v)
        nil -> "application/json"
      end

    pairs =
      if with_body,
        do: Enum.reject(H.entries(headers_node), content_type?),
        else: H.entries(headers_node)

    hlist0 =
      Enum.map(pairs, fn {k, v} ->
        {String.to_charlist(to_string(k)), String.to_charlist(to_string(v))}
      end)

    hlist =
      if has_ua, do: hlist0, else: [{~c"User-Agent", String.to_charlist(@default_user_agent)} | hlist0]

    # The default User-Agent is recorded with the headers the request sent.
    if not has_ua, do: S.setprop(headers_node, "user-agent", @default_user_agent)

    url = String.to_charlist(fullurl)
    failure = if is_struct(body, ProjectName.BodyStream), do: body.failure, else: S.jm([])
    transferring = ProjectName.Transfer.of(ctx, fetchdef) != nil
    clock = if transferring, do: new_clock(ctx), else: nil
    sized = Enum.any?(pairs, fn {k, _} -> String.downcase(to_string(k)) == "content-length" end)

    {fed, feeder} = if with_body and streamed, do: body_feed(body, failure, sized, clock), else: {nil, nil}

    request =
      cond do
        not with_body -> {url, hlist}
        streamed -> {url, hlist, String.to_charlist(ctype), fed}
        true -> {url, hlist, String.to_charlist(ctype), body}
      end

    transfer = S.getprop(fetchdef, "transfer")
    reading = S.ismap(transfer) and S.getprop(transfer, "direction") == "read" and method == :get

    # A 3xx rides back as a normal response: follow_redirects decides the
    # next request, and a `redirect: "manual"` annotation (set by the station
    # feature when a hosts egress policy is active) makes the 3xx the answer.
    tlsopts = if ssl == nil, do: [], else: [ssl: ssl]

    if streamed or reading or transferring do
      try do
        exchange(ctx, method, request, fetchdef, failure, reading, tlsopts, profile, clock)
      after
        release_feed(feeder)
      end
    else
      # A bound in milliseconds, for a caller beneath the timeout feature.
      bound = S.getprop(fetchdef, "timeout")
      httpopts =
        [autoredirect: false] ++
          if(is_number(bound) and bound > 0, do: [timeout: trunc(bound)], else: []) ++ tlsopts

      case :httpc.request(method, request, httpopts, [body_format: :binary], profile) do
        {:ok, {{_v, status, _reason}, resp_headers, resp_body}} -> answered(status, resp_headers, resp_body)
        {:error, reason} -> {nil, inspect(reason)}
      end
    end
  end

  defp answered(status, resp_headers, resp_body) do
    rh = header_node(resp_headers)
    raw_body = if is_binary(resp_body), do: resp_body, else: to_string(resp_body)

    case decode_body(raw_body, S.getprop(rh, "content-encoding")) do
      {:ok, body_str} ->
        {json_body, unreadable} =
          if String.trim(body_str) != "" do
            case safe_json(body_str) do
              {:ok, v} -> {v, false}
              _ -> {nil, true}
            end
          else
            {nil, false}
          end

        status_text = if status < 400, do: "OK", else: "Error"

        {S.jm([
           "status", status,
           "statusText", status_text,
           "headers", rh,
           "json", fn -> json_body end,
           "body", lossy_text(body_str),
           "bytes", fn -> body_str end,
           "unreadable", unreadable
         ]), nil}

      {:error, message} ->
        {nil, message}
    end
  end

  defp header_node(resp_headers) do
    Enum.reduce(resp_headers, S.jm([]), fn {k, v}, acc ->
      S.setprop(acc, String.downcase(to_string(k)), to_string(v))
    end)
  end

  @poll_ms 50

  # A streamed body as :httpc reads it, one chunk per call, from a process
  # that holds its reduction: a sized body is sent as it is, an unsized one
  # chunked. What a source raises cannot stop :httpc from there, so it is
  # recorded for the exchange to cancel on; a body the request did not
  # finish is halted there when the exchange ends (release_feed), which
  # releases the source.
  defp body_feed(body, failure, sized, clock) do
    {:ok, feeder} = Agent.start(fn -> {:start, body} end)

    feed = fn
      :done ->
        :eof

      :go ->
        case Agent.get_and_update(feeder, &feed_pull/1, :infinity) do
          {:chunk, chunk} ->
            moved(clock)
            {:ok, chunk, :go}

          {:failed, e} ->
            if S.getprop(failure, "err") == nil, do: S.setprop(failure, "err", e)
            :eof

          :eof ->
            :eof
        end
    end

    {if(sized, do: {feed, :go}, else: {:chunkify, feed, :go}), feeder}
  end

  defp feed_pull(:done), do: {:eof, :done}

  defp feed_pull(state) do
    step =
      case state do
        {:start, enum} -> Enumerable.reduce(enum, {:cont, nil}, fn x, _ -> {:suspend, x} end)
        {:cont, k} -> k.({:cont, nil})
      end

    case step do
      {:suspended, chunk, k} -> {{:chunk, chunk}, {:cont, k}}
      _ -> {:eof, :done}
    end
  rescue
    e -> {{:failed, e}, :done}
  catch
    kind, value -> {{:failed, %RuntimeError{message: "source #{kind}: #{inspect(value)}"}}, :done}
  end

  defp release_feed(nil), do: :ok

  defp release_feed(feeder) do
    halt = fn
      {:cont, k} ->
        try do
          k.({:halt, nil})
        rescue
          _ -> :ok
        catch
          _, _ -> :ok
        end

        {:ok, :done}

      st ->
        {:ok, st}
    end

    try do
      Agent.get_and_update(feeder, halt, :infinity)
      Agent.stop(feeder)
    catch
      :exit, _ -> :ok
    end

    :ok
  end

  # An exchange that streams a request body or a file's response body:
  # asynchronous, so a failed source or a caller's signal can end it, and a
  # 200 or 206 body is read a chunk at a time as the caller takes it.
  defp exchange(ctx, method, request, fetchdef, failure, reading, tlsopts, profile, clock) do
    opts = [sync: false, body_format: :binary] ++ if(reading, do: [stream: {:self, :once}], else: [])

    case :httpc.request(method, request, [autoredirect: false] ++ tlsopts, opts, profile) do
      {:ok, ref} -> await(ctx, ref, fetchdef, failure, profile, clock)
      {:error, reason} -> {nil, inspect(reason)}
    end
  end

  # A file transfer's connect and idle limits: :httpc shows no connection, so
  # "connect" ends at the first request-body chunk pulled or the response
  # headers, whichever comes first; `idle` runs between bytes moved either
  # way. The last move is an atomic, since :httpc pulls the body in its own
  # process.
  defp new_clock(ctx) do
    limits = ProjectName.Transfer.limits(ctx)

    if limits.connect <= 0 and limits.idle <= 0 do
      nil
    else
      %{limits: limits, start: now_ms(), last: :atomics.new(1, [])}
    end
  end

  defp now_ms, do: System.monotonic_time(:millisecond)

  # Times are kept from the clock's start, plus one, so zero means "nothing
  # moved yet": monotonic time itself may be negative.
  defp moved(nil), do: :ok
  defp moved(clock), do: :atomics.put(clock.last, 1, now_ms() - clock.start + 1)

  defp expired(_ctx, nil), do: nil

  defp expired(ctx, clock) do
    last = :atomics.get(clock.last, 1)
    now = now_ms() - clock.start + 1

    cond do
      last == 0 and clock.limits.connect > 0 and now > clock.limits.connect ->
        ProjectName.Transfer.timeout_error(ctx, "connect", clock.limits.connect)

      last > 0 and clock.limits.idle > 0 and now - last > clock.limits.idle ->
        ProjectName.Transfer.timeout_error(ctx, "idle", clock.limits.idle)

      true ->
        nil
    end
  end

  # A source that failed while :httpc read it ends its body early, which a
  # server may still answer: the source's own error wins over that answer.
  defp await(ctx, ref, fetchdef, failure, profile, clock) do
    case await_answer(ctx, ref, fetchdef, failure, profile, clock) do
      {_res, _err} = out ->
        case S.getprop(failure, "err") do
          nil -> out
          err ->
            :httpc.cancel_request(ref, profile)
            {nil, err}
        end
    end
  end

  defp await_answer(ctx, ref, fetchdef, failure, profile, clock) do
    receive do
      {:http, {^ref, :stream_start, headers, pid}} ->
        moved(clock)
        rh = header_node(headers)
        # :httpc streams a 200 or a 206 and says not which: a 206 alone
        # carries a content-range.
        status = if S.getprop(rh, "content-range") != nil, do: 206, else: 200

        {S.jm([
           "status", status,
           "statusText", "OK",
           "headers", rh,
           "json", fn -> nil end,
           "stream", answer_stream(ctx, ref, pid, fetchdef, profile, clock),
           "cancel", fn -> :httpc.cancel_request(ref, profile) end
         ]), nil}

      {:http, {^ref, {:error, reason}}} ->
        {nil, S.getprop(failure, "err") || inspect(reason)}

      {:http, {^ref, {{_v, status, _reason}, resp_headers, resp_body}}} ->
        answered(status, resp_headers, resp_body)
    after
      @poll_ms ->
        late = expired(ctx, clock)

        cond do
          S.getprop(failure, "err") != nil ->
            :httpc.cancel_request(ref, profile)
            {nil, S.getprop(failure, "err")}

          signalled?(fetchdef) ->
            :httpc.cancel_request(ref, profile)
            {nil, aborted(ctx)}

          late != nil ->
            :httpc.cancel_request(ref, profile)
            {nil, late}

          true ->
            await_answer(ctx, ref, fetchdef, failure, profile, clock)
        end
    end
  end

  defp signalled?(fetchdef) do
    signal = S.getprop(fetchdef, "signal")
    is_function(signal, 0) and signal.() == true
  end

  def aborted(ctx), do: Context.make_error(ctx, "request_aborted", "request aborted by its signal")

  # The body's chunks as the caller takes them; halting early cancels the
  # request and releases the connection.
  defp answer_stream(ctx, ref, pid, fetchdef, profile, clock) do
    Stream.resource(
      fn -> :open end,
      fn
        :done ->
          {:halt, :done}

        :open ->
          # Idle runs while a read is pending, not while the caller holds off.
          moved(clock)
          :httpc.stream_next(pid)
          next_chunk(ctx, ref, fetchdef, profile, clock)
      end,
      fn
        :done -> :ok
        :open -> :httpc.cancel_request(ref, profile)
      end
    )
  end

  defp next_chunk(ctx, ref, fetchdef, profile, clock) do
    receive do
      {:http, {^ref, :stream, chunk}} ->
        moved(clock)
        {[chunk], :open}

      {:http, {^ref, :stream_end, _headers}} -> {:halt, :done}
      {:http, {^ref, {:error, reason}}} -> raise Context.make_error(ctx, "fetch_transport", inspect(reason))
    after
      @poll_ms ->
        late = expired(ctx, clock)

        cond do
          signalled?(fetchdef) ->
            :httpc.cancel_request(ref, profile)
            raise aborted(ctx)

          late != nil ->
            :httpc.cancel_request(ref, profile)
            raise late

          true ->
            next_chunk(ctx, ref, fetchdef, profile, clock)
        end
    end
  end

  # :httpc decodes no Content-Encoding, and a server may compress its answer
  # whatever the request asked for. Deflate is zlib-wrapped,
  # or raw as some servers send it.
  defp decode_body("", _encoding), do: {:ok, ""}

  defp decode_body(body, encoding) do
    enc = encoding |> to_string() |> String.trim() |> String.downcase()

    try do
      case enc do
        e when e in ["gzip", "x-gzip"] ->
          {:ok, :zlib.gunzip(body)}

        "deflate" ->
          {:ok,
           try do
             :zlib.uncompress(body)
           rescue
             _ -> :zlib.unzip(body)
           end}

        _ ->
          {:ok, body}
      end
    rescue
      e -> {:error, "response body is not valid " <> enc <> " data: " <> Exception.message(e)}
    end
  end

  # A body that is not valid UTF-8 is kept as text, with a replacement
  # character for each byte that does not decode: whatever reads the response
  # afterwards serialises it, and a serialiser raises on such a binary.
  def lossy_text(body) do
    if String.valid?(body), do: body, else: scrub(body, "")
  end

  defp scrub(<<char::utf8, rest::binary>>, text), do: scrub(rest, <<text::binary, char::utf8>>)
  defp scrub(<<_, rest::binary>>, text), do: scrub(rest, <<text::binary, 0xFFFD::utf8>>)
  defp scrub(<<>>, text), do: text

  # Parse a JSON string into struct nodes using the vendored struct's own
  # constructors (no third-party dep). Returns {:ok, node} | :error.
  defp safe_json(str) do
    try do
      {:ok, ProjectName.Json.parse(str)}
    rescue
      _ -> :error
    end
  end
end
