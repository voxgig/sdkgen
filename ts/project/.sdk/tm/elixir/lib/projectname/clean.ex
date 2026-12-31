# ProjectName SDK utility: clean

defmodule ProjectName.Clean do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Media, Plain, ResultBody, Utility}

  # Everything that leaves the pipeline passes through clean; inside it data
  # stays raw, so a hook can still read the header it must add to. See
  # docs/explanation/secret-redaction.md.

  @clean_maxdepth 32
  # How deep JSON is followed inside JSON strings. Each level is written back
  # with its escapes escaped, so one more level can double the text.
  @clean_maxnest 8
  @clean_circular "[circular]"

  # The search of a text for held links stays linear while no link holds more
  # URLs than this.
  @most_urls 8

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
      S.islist(values) -> Enum.filter(H.elements(values), &is_binary/1)
      is_list(values) -> Enum.filter(values, &is_binary/1)
      true -> []
    end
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
  # what they resolve later. It is a plain list in the registry's own row: a
  # node of its own would stay on the heap each time a value is added.
  @spec make_clean_config(term()) :: map()
  def make_clean_config(cleanopts) do
    o = fn k -> if S.ismap(cleanopts), do: S.getprop(cleanopts, k), else: nil end
    mask = o.("mask")

    S.jm([
      "active", o.("active") != false,
      "keys", S.jt(splitkeys(o.("keys"))),
      "values", [],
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

  defp held(cfg), do: splitvalues(S.getprop(cfg, "values"))

  # What one clean reads, taken once: each read of the registry copies its row.
  defp registry(ctx) do
    cfg = clean_config(ctx)

    %{
      active: S.getprop(cfg, "active") != false,
      keys: splitvalues(S.getprop(cfg, "keys")),
      values: held(cfg),
      mask: strof(S.getprop(cfg, "mask")),
      hint: numof(S.getprop(cfg, "hint"), 0),
      min: least(cfg),
      links: nil
    }
  end

  # The shortest text that the registry takes for a secret.
  defp least(cfg), do: numof(S.getprop(cfg, "min"), 4)

  # The client's registry, and what this call alone masks beside it.
  defp call_config(ctx, cfg) do
    values = longest_first(cfg.values ++ call_values(ctx))
    %{cfg | values: values, links: call_links(ctx, cfg.min)}
  end

  defp call_values(ctx), do: ctx |> S.getprop("out") |> S.getprop("clean") |> splitvalues()

  # The model says where a link may stand: its name need not tell a capability.
  # None is registered, for a list holds many, and an entity keeps its own.
  defp call_links(ctx, min) do
    entity = S.getprop(ctx, "entity")
    named = ctx |> S.getprop("config") |> S.getprop("entity") |> S.getprop(Context.entity_name(entity))
    {headers, fields} = Enum.split_with(splitvalues(S.getprop(named, "links")), &String.starts_with?(&1, "header:"))
    fields = Enum.map(fields, &String.split(&1, "."))

    links =
      (header_links(ctx, headers) ++ held_links(call_records(ctx), fields, MapSet.new(), []) ++ text_links(ctx, fields))
      |> Enum.uniq()
      |> Enum.filter(&(is_binary(&1) and long?(&1, min) and String.contains?(&1, ["/", "?"])))

    if links != [], do: sort_links(links)
  end

  defp header_links(_ctx, []), do: []

  defp header_links(ctx, paths) do
    given = H.entries(S.getprop(S.getprop(ctx, "response"), "headers"))
    for "header:" <> name <- paths, {key, value} <- given, String.downcase(key) == String.downcase(name), do: value
  end

  # The records of a call: a list result holds entities.
  defp call_records(ctx) do
    result = S.getprop(ctx, "result")
    resdata = S.getprop(result, "resdata")
    records = if S.islist(resdata), do: H.elements(resdata), else: [resdata]

    [S.getprop(S.getprop(ctx, "entity"), "_data"), S.getprop(ctx, "reqdata"), S.getprop(result, "body")] ++
      Enum.map(records, &(S.getprop(&1, "_data") || &1))
  end

  # What each map holds under each path. Records can hold each other, so each
  # node is met once.
  defp held_links(nodes, fields, _met, found) when nodes == [] or fields == [], do: found

  defp held_links([node | rest], fields, met, found) do
    if S.isnode(node) and node not in met and not entity?(node) do
      found = if S.ismap(node), do: Enum.map(fields, &under(node, &1)) ++ found, else: found
      held_links(Enum.map(H.entries(node), &elem(&1, 1)) ++ rest, fields, MapSet.put(met, node), found)
    else
      held_links(rest, fields, met, found)
    end
  end

  defp under(node, path), do: Enum.reduce(path, node, &S.getprop(&2, &1))

  # No name an answer gives is an atom, as an entity's module is.
  defp entity?(node) do
    module = if S.ismap(node), do: S.getprop(node, "_module")
    is_atom(module) and module not in [nil, true, false]
  end

  # An event stream, or an answer that did not parse, has its fields there alone.
  defp text_links(_ctx, []), do: []

  defp text_links(ctx, fields) do
    result = S.getprop(ctx, "result")
    body = S.getprop(result, "body")
    text = S.getprop(result, "text") || read_text(ctx)

    if is_binary(text) and (body == nil or Media.raw_body(body) != nil),
      do: field_texts(text, Enum.map(fields, &List.last/1)),
      else: []
  end

  # An answer already read has its text on the response before a result is made.
  defp read_text(ctx) do
    response = S.getprop(ctx, "response")
    type = ResultBody.body_header(S.getprop(response, "headers"), "content-type")
    if not Media.binary_response?(S.getprop(ctx, "point"), type), do: S.getprop(response, "body")
  end

  # Links in every form each travels in: the URLs sorted, each with the place
  # of the longest other that it begins with, and the ones that name no host,
  # which are told by standing alone.
  defp sort_links(links) do
    {held, alone} = links |> Enum.flat_map(&clean_forms/1) |> Enum.split_with(&url?/1)
    urls = held |> Enum.sort() |> Enum.dedup()

    # In order, what a URL begins with stands before it. `before` holds the last
    # one and what it begins with, each with its place, the longest first.
    {inner, _before} =
      Enum.map_reduce(Enum.with_index(urls), [], fn {url, _} = last, before ->
        before = Enum.drop_while(before, fn {other, _} -> not String.starts_with?(url, other) end)
        {before |> List.first({nil, nil}) |> elem(1), [last | before]}
      end)

    %{urls: List.to_tuple(urls), inner: List.to_tuple(inner), alone: MapSet.new(alone)}
  end

  # The longest URL held that a text begins with. Each one that it does begins
  # the last of them sorted before the text as well.
  defp link_at(links, text) do
    case last_before(links.urls, text, 0, tuple_size(links.urls)) do
      0 -> nil
      count -> begun(links, count - 1, :binary.longest_common_prefix([elem(links.urls, count - 1), text]))
    end
  end

  # How many of the URLs sorted are no later than a text.
  defp last_before(_urls, _text, from, from), do: from

  defp last_before(urls, text, from, to) do
    middle = div(from + to, 2)

    if elem(urls, middle) <= text,
      do: last_before(urls, text, middle + 1, to),
      else: last_before(urls, text, from, middle)
  end

  defp begun(_links, nil, _same), do: nil

  defp begun(links, at, same) do
    url = elem(links.urls, at)
    if byte_size(url) <= same, do: url, else: begun(links, elem(links.inner, at), same)
  end

  # Where each URL begins in a text, its scheme in any case: as it stands,
  # percent-encoded or in base64.
  defp url_starts(text) do
    ~r/https?(?::\/\/|%3A%2F%2F)|[as][hf]r[0u][cu](?:[hf]m6ly|dovl)/i
    |> Regex.scan(text, return: :index)
    |> Enum.map(fn [{at, _size}] -> at end)
  end

  # Whether a link is a URL that a text can be searched for.
  defp url?(link) do
    starts = url_starts(link)
    List.first(starts) == 0 and length(starts) <= @most_urls
  end

  # The encoded forms a value travels in.
  defp clean_forms(value) do
    [value, Base.encode64(value), URI.encode(value, &unreserved?/1), between(quoted(value))]
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  # What encodeURIComponent leaves as it is.
  defp unreserved?(c), do: URI.char_unreserved?(c) or c in ~c"!*'()"

  # Longest first, so a prefix of one value cannot break another.
  defp longest_first(values), do: Enum.sort_by(values, &(-byte_size(&1)))

  # Whether a text holds so many characters, which does not walk all of it.
  defp long?(text, min), do: String.at(text, min - 1) != nil

  # The values with each form of one more that they lack.
  defp register(values, min, value) do
    forms = if is_binary(value) and long?(value, min), do: clean_forms(value), else: []

    case Enum.filter(forms, &long?(&1, min)) -- values do
      [] -> values
      add -> longest_first(values ++ add)
    end
  end

  @spec clean_add_impl(Utility.vmap() | nil, term()) :: term()
  def clean_add_impl(ctx, value) do
    cfg = clean_config(ctx)
    have = held(cfg)

    # A registration reads the registry and writes a new one, so a request
    # in another process registering at once would drop it; they take turns.
    if is_list(S.getprop(cfg, "values")) and register(have, least(cfg), value) != have do
      registering(fn -> S.setprop(cfg, "values", register(held(cfg), least(cfg), value)) end)
    end

    nil
  end

  # For a value that is a secret of this call alone, which ends with it: a
  # client that kept each would hold and search more with every download.
  @spec clean_add_call_impl(Utility.vmap() | nil, term()) :: term()
  def clean_add_call_impl(ctx, value) do
    out = S.getprop(ctx, "out")

    if S.ismap(out),
      do: S.setprop(out, "clean", register(call_values(ctx), least(clean_config(ctx)), value)),
      else: clean_add_impl(ctx, value)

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

  defp mask_value(%{hint: hint, mask: mask}, value) do
    if hint > 0 and characters(value) > 2 * hint,
      do: mask <> tail(value, last_characters(value, hint, byte_size(value))),
      else: mask
  end

  # How many characters a text holds, by the bytes that begin one.
  defp characters(text), do: for(<<top::2, _::6 <- text>>, top != 2, reduce: 0, do: (count -> count + 1))

  # Where so many characters begin that end at `at`.
  defp last_characters(_text, 0, at), do: at

  defp last_characters(text, count, at) do
    count = if :binary.at(text, at - 1) in 0x80..0xBF, do: count, else: count - 1
    last_characters(text, count, at - 1)
  end

  defp tail(text, at), do: binary_part(text, at, byte_size(text) - at)

  defp clean_string(cfg, text, nest \\ 0) do
    if cfg.links != nil and text in cfg.links.alone do
      mask_value(cfg, text)
    else
      out = mask_spans(cfg, text, field_spans(cfg, text, nest) ++ link_spans(cfg, text))

      Enum.reduce(cfg.values, out, fn value, out ->
        if String.contains?(out, value), do: String.replace(out, value, mask_value(cfg, value)), else: out
      end)
    end
  end

  # The secrets of a text are masked at once: a mask could hide a name or a
  # link from the next search. A registered value that holds a field, as a key
  # file does, is masked whole. A span is {from, to, what to write there}.
  defp mask_spans(_cfg, text, []), do: text

  defp mask_spans(cfg, text, spans) do
    values =
      for value <- cfg.values, {from, size} <- :binary.matches(text, value), do: {from, from + size, mask_value(cfg, value)}

    {out, {_, to, clear}} =
      (spans ++ values)
      |> Enum.sort_by(fn {from, to, _} -> {from, -to} end)
      |> Enum.reduce({[], {0, 0, ""}}, fn {from, to, _} = span, {out, {last_from, last_to, clear} = last} ->
        cond do
          last_to <= from -> {[out, clear, binary_part(text, last_to, from - last_to)], span}
          last_to < to -> {out, {last_from, to, cfg.mask}}
          true -> {out, last}
        end
      end)

    IO.iodata_to_binary([out, clear, tail(text, to)])
  end

  defp link_spans(%{links: nil}, _text), do: []

  defp link_spans(%{links: links} = cfg, text) do
    for from <- url_starts(text), link = link_at(links, tail(text, from)),
        do: {from, from + byte_size(link), mask_value(cfg, link)}
  end

  # JSON inside a text: what stands under a sensitive name, and each string
  # that holds JSON or a link in turn. A text need not begin where a string
  # does, so each quote may open one: every second quote belongs to the same
  # reading, which masks a value within another once. `masked` is how far each
  # reading has.
  defp field_spans(cfg, text, nest), do: field_spans(cfg, text, nest, next_quote(text, 0), %{}, {0, 0}, [])

  defp field_spans(_cfg, _text, _nest, nil, _named, _masked, spans), do: Enum.reverse(spans)

  defp field_spans(cfg, text, nest, at, named, {masked, other}, spans) do
    next = string_end(text, at)
    token = binary_part(text, at, next - at)
    from = field_value(text, next)

    named =
      if from == nil or from < masked or Map.has_key?(named, token),
        do: named,
        else: Map.put(named, token, sensitive_key?(cfg, unquoted(token)))

    {masked, spans} =
      if from != nil and masked <= from and named[token] do
        to = value_end(text, from)
        {to, value_span(cfg, text, from, to, spans)}
      else
        {masked, spans}
      end

    spans = string_spans(cfg, token, nest, at, next, spans)
    field_spans(cfg, text, nest, next_quote(text, max(at + 1, next - 1)), named, {other, masked}, spans)
  end

  defp value_span(cfg, text, from, to, spans) do
    value = binary_part(text, from, to - from)
    held = unquoted(value)

    if value in ["", "null"],
      do: spans,
      else: [{from, to, quoted(if(held == nil, do: cfg.mask, else: mask_value(cfg, held)))} | spans]
  end

  # An escape can hide what a string says from a search of the text.
  defp string_spans(cfg, token, nest, at, next, spans) do
    held = if escaped?(token), do: unquoted_cut(token)

    clear =
      cond do
        held == nil -> nil
        nest < @clean_maxnest -> clean_string(cfg, held, nest + 1)
        true -> cfg.mask
      end

    spans = if held != clear, do: [{at, next, quoted(clear)} | spans], else: spans
    link = between(token)

    if cfg.links != nil and link in cfg.links.alone,
      do: [{at + 1, at + 1 + byte_size(link), mask_value(cfg, link)} | spans],
      else: spans
  end

  defp escaped?(<<?\\, c, _::binary>>) when c in ~c"\"/u\\", do: true
  defp escaped?(<<_, rest::binary>>), do: escaped?(rest)
  defp escaped?(<<>>), do: false

  # Where the value of a JSON field begins, for a name that ends at `at`.
  defp field_value(text, at) do
    colon = past_space(tail(text, at), at)
    if match?(<<?:, _::binary>>, tail(text, colon)), do: past_space(tail(text, colon + 1), colon + 1)
  end

  # What a text states, as JSON does, for each field of these names, however it
  # spells them.
  defp field_texts(text, names), do: field_texts(text, names, next_quote(text, 0), [])

  defp field_texts(_text, _names, nil, found), do: found

  defp field_texts(text, names, at, found) do
    next = string_end(text, at)
    from = field_value(text, next)

    found =
      if from != nil and match?(<<?", _::binary>>, tail(text, from)) and
           unquoted(binary_part(text, at, next - at)) in names,
         do: [unquoted_cut(binary_part(text, from, string_end(text, from) - from)) | found],
         else: found

    field_texts(text, names, next_quote(text, max(at + 1, next - 1)), found)
  end

  defp next_quote(text, from) do
    case :binary.match(text, "\"", scope: {from, byte_size(text) - from}) do
      {at, _} -> at
      :nomatch -> nil
    end
  end

  # Each scan below takes the rest of a text and where that begins.
  defp past_space(<<c, rest::binary>>, at) when c <= ?\s, do: past_space(rest, at + 1)
  defp past_space(_rest, at), do: at

  # Past the JSON string that begins at `at`.
  defp string_end(text, at), do: past_string(tail(text, at + 1), at + 1)

  defp past_string(<<?\\, _, rest::binary>>, at), do: past_string(rest, at + 2)
  defp past_string(<<?", _::binary>>, at), do: at + 1
  defp past_string(<<_, rest::binary>>, at), do: past_string(rest, at + 1)
  defp past_string(<<>>, at), do: at

  # Past the JSON value that begins at `at`, a list or a map whole.
  defp value_end(text, at), do: past_value(text, tail(text, at), at, 0)

  defp past_value(text, <<?", _::binary>>, at, depth) do
    to = string_end(text, at)
    if depth == 0, do: to, else: past_value(text, tail(text, to), to, depth)
  end

  defp past_value(text, <<c, rest::binary>>, at, depth) when c in ~c"{[", do: past_value(text, rest, at + 1, depth + 1)
  defp past_value(_text, <<c, _::binary>>, at, 0) when c in ~c"}]," or c <= ?\s, do: at
  defp past_value(_text, <<c, _::binary>>, at, 1) when c in ~c"}]", do: at + 1
  defp past_value(text, <<c, rest::binary>>, at, depth) when c in ~c"}]", do: past_value(text, rest, at + 1, depth - 1)
  defp past_value(text, <<_, rest::binary>>, at, depth), do: past_value(text, rest, at + 1, depth)
  defp past_value(_text, <<>>, at, _depth), do: at

  # What a JSON string says; nil where the text is no whole one.
  defp unquoted(<<?", rest::binary>>) do
    size = byte_size(rest) - 1

    case rest do
      <<body::binary-size(size), ?">> -> if String.contains?(body, "\\"), do: unescaped(body, ""), else: body
      _ -> nil
    end
  end

  defp unquoted(_token), do: nil

  # Half of a surrogate pair stays, as the bytes UTF-8 would give it, so that
  # quoted/1 can write it back.
  defp unescaped(<<?\\, ?u, hex::binary-size(4), rest::binary>>, out) do
    case {escaped_code(hex), rest} do
      {nil, _} ->
        nil

      {<<0b110110::6, high::10>> = code, <<?\\, ?u, next::binary-size(4), later::binary>>} ->
        case escaped_code(next) do
          <<0b110111::6, low::10>> -> unescaped(later, <<out::binary, 0x10000 + high * 0x400 + low::utf8>>)
          _ -> unescaped(rest, <<out::binary, half(code)::binary>>)
        end

      {<<0b11011::5, _::11>> = code, _} ->
        unescaped(rest, <<out::binary, half(code)::binary>>)

      {<<code::16>>, _} ->
        unescaped(rest, <<out::binary, code::utf8>>)
    end
  end

  defp unescaped(<<?\\, c, rest::binary>>, out) do
    case c do
      ?b -> unescaped(rest, <<out::binary, ?\b>>)
      ?f -> unescaped(rest, <<out::binary, ?\f>>)
      ?n -> unescaped(rest, <<out::binary, ?\n>>)
      ?r -> unescaped(rest, <<out::binary, ?\r>>)
      ?t -> unescaped(rest, <<out::binary, ?\t>>)
      c when c in ~c"\"\\/" -> unescaped(rest, <<out::binary, c>>)
      _ -> nil
    end
  end

  defp unescaped(<<c, rest::binary>>, out) when c >= ?\s and c not in ~c"\"\\", do: unescaped(rest, <<out::binary, c>>)
  defp unescaped(<<>>, out), do: out
  defp unescaped(_body, _out), do: nil

  defp escaped_code(hex) do
    case Base.decode16(hex, case: :mixed) do
      {:ok, code} -> code
      :error -> nil
    end
  end

  defp half(<<a::4, b::6, c::6>>), do: <<0b1110::4, a::4, 0b10::2, b::6, 0b10::2, c::6>>

  # A JSON string as JSON.stringify writes it.
  defp quoted(text), do: quoted(text, "\"")

  defp quoted(<<c, rest::binary>>, out) when c in ~c"\"\\\b\f\n\r\t" do
    letter = %{?\b => ?b, ?\f => ?f, ?\n => ?n, ?\r => ?r, ?\t => ?t}
    quoted(rest, <<out::binary, ?\\, Map.get(letter, c, c)>>)
  end

  defp quoted(<<c, rest::binary>>, out) when c < ?\s, do: quoted(rest, <<out::binary, code_text(<<c::16>>)::binary>>)

  defp quoted(<<0b1110::4, 13::4, 0b10::2, b::6, 0b10::2, c::6, rest::binary>>, out) when b >= 32,
    do: quoted(rest, <<out::binary, code_text(<<13::4, b::6, c::6>>)::binary>>)

  defp quoted(<<c, rest::binary>>, out), do: quoted(rest, <<out::binary, c>>)
  defp quoted(<<>>, out), do: out <> "\""

  defp code_text(code), do: "\\u" <> Base.encode16(code, case: :lower)

  # What stands between a string's quotes, the last of which a cut text lacks.
  defp between(<<_, rest::binary>>) do
    size = byte_size(rest) - 1

    case rest do
      <<body::binary-size(size), ?">> -> body
      _ -> rest
    end
  end

  # As unquoted, for a string that may run past the end of its text.
  defp unquoted_cut(token) do
    unquoted(token) || unquoted(token <> "\"") ||
      unquoted(Regex.replace(~r/\\(u[0-9a-f]{0,3})?\z/i, token, "") <> "\"")
  end

  defp sensitive_key?(cfg, key) do
    if key == nil or is_number(key) do
      false
    else
      nk = normkey(key)
      Enum.any?(cfg.keys, &String.contains?(nk, &1))
    end
  end

  # Every scalar under a sensitive name, at any depth and of any shape: a
  # credential mistyped as a map or a number is still a credential, and the
  # validation error that rejects it quotes it.
  @spec clean_add_sensitive(Utility.vmap() | nil, term(), boolean()) :: term()
  def clean_add_sensitive(ctx, val, under \\ false) do
    clean_add_sensitive_at(ctx, registry(ctx), val, under, 0, [])
  end

  defp clean_add_sensitive_at(ctx, cfg, val, under, depth, seen) do
    cond do
      val == nil or depth >= @clean_maxdepth ->
        nil

      is_binary(val) ->
        if under, do: clean_add_impl(ctx, val)

      is_number(val) ->
        if under, do: Enum.each([to_string(val), S.stringify(val), Plain.wire_text(val)], &clean_add_impl(ctx, &1))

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
    live = fn values ->
      Enum.reject(values, &(is_nil(&1) or (is_binary(&1) and byte_size(&1) < cfg.min and String.valid?(&1))))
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
        if sensitive_key?(cfg, key), do: cfg.mask, else: val

      depth >= @clean_maxdepth or val in seen ->
        @clean_circular

      sensitive_key?(cfg, key) ->
        cfg.mask

      S.ismap(val) ->
        out = S.jm([])

        Enum.each(H.entries(val), fn {k, v} ->
          c = clean_snapshot(cfg, bin, v, k, depth + 1, [val | seen])
          if c != :__drop__, do: S.setprop(out, clean_name(cfg, out, k), c)
        end)

        out

      S.islist(val) ->
        clean_items(cfg, bin, H.entries(val), depth, [val | seen])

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
        clean_items(cfg, bin, Enum.map(items, &{nil, &1}), depth, [val | seen])

      true ->
        clean_string(cfg, inspect(val))
    end
  end

  defp clean_items(cfg, bin, items, depth, seen) do
    S.jt(
      Enum.map(items, fn {key, item} ->
        copy = clean_snapshot(cfg, bin, item, key, depth + 1, seen)
        if copy != :__drop__, do: copy
      end)
    )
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
    cfg = registry(ctx)

    if cfg.active do
      cfg = call_config(ctx, cfg)

      cond do
        is_binary(val) -> clean_string(cfg, val)
        match?(%ProjectName.Error{}, val) -> clean_error(cfg, binary_bodies(ctx, cfg), val)
        true -> clean_field(cfg, binary_bodies(ctx, cfg), val, nil)
      end
    else
      val
    end
  end

  # An exception is immutable, so one that never passed through make_error (a
  # hook's, a fetcher's) leaves as a copy with its string fields cleaned; one
  # whose message still quotes a secret, from a field of another type, leaves
  # as a RuntimeError carrying the cleaned message.
  @spec clean_exception(Utility.vmap() | nil, Exception.t()) :: Exception.t()
  def clean_exception(ctx, e) do
    cfg = registry(ctx)

    cond do
      not cfg.active -> e
      match?(%ProjectName.Error{}, e) -> clean_impl(ctx, e)
      true -> clean_foreign_exception(call_config(ctx, cfg), e)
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

  # Whether a named value is a secret: by its name, or since clean would mask
  # what it holds. Answered with clean off too: a redirect asks, not a diagnostic.
  @spec clean_secret_impl(Utility.vmap() | nil, term(), term()) :: boolean()
  def clean_secret_impl(ctx, key, value) do
    cfg = registry(ctx)

    sensitive_key?(cfg, key) or
      (is_binary(value) and clean_string(call_config(ctx, cfg), value) != value)
  end
end
