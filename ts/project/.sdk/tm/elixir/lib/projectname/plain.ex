# ProjectName SDK utility: plain
#
# The values of a call's own types as the ones JSON has, in struct nodes, and
# names with their values from any form that holds them.

defmodule ProjectName.Plain.Loop do
  # Stands where a value holds itself, so that no later walk runs on and on.
  defstruct []
end

defmodule ProjectName.Plain do
  alias Voxgig.Struct, as: S
  alias ProjectName.{Binary, EntityBase, MakeUrl, Media, Transfer}
  alias ProjectName.Helpers, as: H
  alias ProjectName.Plain.Loop

  @collections [MapSet, Range, Date.Range]

  # A value as the one JSON has for it: an atom or a date as its text, a native
  # map or a keyword list as a map under text names, a tuple or a MapSet as a
  # list. The same value where nothing in it changes, and one that JSON has no
  # form for stays.
  @spec plain(term()) :: term()
  def plain(value), do: value |> plain_in(%{call: value, loops: 0}) |> elem(0)

  # Answers the forms beside the value's own: that of each node the walk has
  # reached, a loop until it is known, and from then on where it holds a loop,
  # so what a walk gives never outgrows what it was given.
  defp plain_in(value, forms) do
    cond do
      value == nil or is_boolean(value) or is_number(value) or is_binary(value) -> {value, forms}
      value == %Loop{} -> {value, %{forms | loops: forms.loops + 1}}
      S.isnode(value) -> plain_node(value, forms)
      is_atom(value) -> {Atom.to_string(value), forms}
      is_struct(value) -> plain_struct(value, forms)
      is_map(value) -> plain_map(sorted(value), forms)
      keyword?(value) -> plain_map(grouped(Enum.map(value, &named_pair/1)), forms)
      is_list(value) -> plain_list(value, forms)
      is_tuple(value) -> plain_list(Tuple.to_list(value), forms)
      true -> {value, forms}
    end
  end

  defp plain_node(node, forms) when is_map_key(forms, node) do
    form = forms[node]
    {form, if(form == %Loop{}, do: %{forms | loops: forms.loops + 1}, else: forms)}
  end

  defp plain_node(node, %{loops: before} = forms) do
    {form, forms} = form_of(node, Map.put(forms, node, %Loop{}))
    {form, if(forms.loops == before, do: Map.put(forms, node, form), else: forms)}
  end

  # A call's own raw body in pieces is no list of values, nor is a tagged one.
  defp form_of(node, forms) do
    held = if S.islist(node), do: H.elements(node), else: H.entries(node)

    cond do
      S.islist(node) ->
        {found, forms} = Enum.map_reduce(held, forms, &plain_in/2)
        {if(found === held, do: node, else: S.jt(found)), forms}

      entity?(held) ->
        plain_in(EntityBase.data_get(node), forms)

      true ->
        {found, forms} =
          Enum.map_reduce(held, forms, fn {key, value} = pair, forms ->
            if node == forms.call and key == Media.raw_body_key() and as_given?(value) do
              {pair, forms}
            else
              {form, forms} = plain_in(value, forms)
              {{key, form}, forms}
            end
          end)

        {if(found === held, do: node, else: node_of(found)), forms}
    end
  end

  defp plain_map(pairs, forms) do
    {pairs, forms} =
      Enum.map_reduce(pairs, forms, fn {name, value}, forms ->
        {form, forms} = plain_in(value, forms)
        {{name, form}, forms}
      end)

    {node_of(pairs), forms}
  end

  defp plain_list(items, forms) do
    {found, forms} = Enum.map_reduce(items, forms, &plain_in/2)
    {S.jt(found), forms}
  end

  defp plain_struct(%type{} = value, forms) do
    if type in @collections,
      do: plain_list(Enum.to_list(value), forms),
      else: {text_of(value) || value, forms}
  end

  # Nil where the struct has no text form of its own.
  defp text_of(%type{} = value) do
    cond do
      Binary.source?(value) -> nil
      Code.ensure_loaded?(type) and function_exported?(type, :to_iso8601, 1) -> type.to_iso8601(value)
      String.Chars.impl_for(value) != nil -> to_string(value)
      true -> nil
    end
  end

  # The text of a value that has one of its own. Any other stays.
  defp textual(value) do
    cond do
      value == nil or is_boolean(value) -> value
      is_atom(value) -> Atom.to_string(value)
      is_struct(value) -> text_of(value) || value
      true -> value
    end
  end

  # A body its caller gives in pieces, which goes out as they come: a stream, or
  # iodata, a list that holds a binary beside binaries and lists alone.
  @spec chunks?(term()) :: boolean()
  def chunks?(value) do
    cond do
      is_list(value) -> Enum.any?(value, &is_binary/1) and Enum.all?(value, &(is_binary(&1) or is_list(&1)))
      is_function(value) -> is_function(value, 2)
      is_struct(value) -> value.__struct__ not in @collections and Transfer.streamed?(value)
      true -> false
    end
  end

  # A whole raw body that is a transport's to read as it is: one in pieces, or a
  # tagged tuple, as HTTP clients take one for a form or a file.
  @spec as_given?(term()) :: boolean()
  def as_given?(value),
    do: chunks?(value) or (is_tuple(value) and value != {} and is_atom(elem(value, 0)) and not S.isnode(value))

  # Names with their values, each as given, from a map, a keyword list or a list
  # of pairs, in which a name may come more than once: the same node where it is
  # a map node. Nil for anything else.
  @spec named(term()) :: term()
  def named(value) do
    cond do
      S.ismap(value) ->
        value

      is_map(value) and not is_struct(value) ->
        node_of(sorted(value))

      is_list(value) or S.islist(value) ->
        pairs = Enum.map(items(value), &pair_of/1)
        if nil not in pairs, do: node_of(grouped(pairs))

      true ->
        nil
    end
  end

  # The same with the values as JSON has them.
  @spec name_map(term()) :: term()
  def name_map(value), do: plain(named(value))

  # What an entity holds as its match: the names as given, or their plain form
  # where a value holds itself, since that has no copy. Its call refuses it.
  @spec match_form(term()) :: term()
  def match_form(value) do
    names = named(value)
    {form, forms} = plain_in(names, %{call: nil, loops: 0})
    if forms.loops == 0, do: names, else: form
  end

  defp pair_of(item) do
    case if(S.islist(item), do: items(item), else: item) do
      {tag, _} when tag in [:vmap, :vlist] -> nil
      {_, _} = pair -> named_pair(pair)
      [name, value] -> named_pair({name, value})
      _ -> nil
    end
  end

  # Erlang's HTTP client gives a header as two charlists.
  defp named_pair({name, value}) when is_binary(name), do: {name, value}
  defp named_pair({nil, value}), do: {"null", value}

  defp named_pair({name, value}) do
    text = fn it -> if is_list(it) and List.ascii_printable?(it), do: List.to_string(it), else: it end
    {S.stringify(plain(text.(name))), if(is_list(name), do: text.(value), else: value)}
  end

  # A native map has no order of its own.
  defp sorted(map), do: map |> Enum.map(&named_pair/1) |> Enum.sort_by(&elem(&1, 0))

  # One pair for each name: one that repeats holds a list of its values.
  defp grouped(pairs) do
    held = Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1))

    for name <- Enum.uniq(Enum.map(pairs, &elem(&1, 0))) do
      case held[name] do
        [one] -> {name, one}
        many -> {name, S.jt(many)}
      end
    end
  end

  # A list of nodes reads as a keyword list, since a node is a tagged tuple.
  @spec keyword?(term()) :: boolean()
  def keyword?(value),
    do: is_list(value) and value != [] and Enum.all?(value, &(match?({key, _} when is_atom(key), &1) and not S.isnode(&1)))

  defp node_of(pairs), do: S.jm(Enum.flat_map(pairs, &Tuple.to_list/1))

  defp items(value), do: if(is_list(value), do: value, else: H.elements(value))

  defp entity?(entries) do
    {_, module} = List.keyfind(entries, "_module", 0, {"_module", nil})
    is_atom(module) and module not in [nil, true, false]
  end

  # What the simple style of a path or a header sends of a value: a list's
  # items, or a map's names and values in turn, without the nil ones.
  @spec simple_items(term()) :: [term()]
  def simple_items(value) do
    value = plain(value)

    found =
      cond do
        S.islist(value) -> items(value)
        S.ismap(value) -> value |> S.keysof() |> Enum.flat_map(&pair(&1, S.getprop(value, &1)))
        true -> [value]
      end

    Enum.reject(found, &is_nil/1)
  end

  defp pair(_name, nil), do: []
  defp pair(name, value), do: [name, value]

  @spec header_text(binary(), term()) :: binary()
  def header_text(name, value) do
    join = if String.downcase(to_string(name)) == "cookie", do: "; ", else: ","
    Enum.map_join(simple_items(value), join, &wire_text/1)
  end

  # The text that goes out: a value's own, or the JSON text of a list or a map,
  # empty where JSON has no form for all of it, which the call refuses.
  @spec wire_text(term()) :: binary()
  def wire_text(value) do
    cond do
      is_float(value) ->
        float_text(value)

      S.isnode(value) ->
        form = plain(value)
        if formless(form, "", []) == nil, do: S.jsonify(form, S.jm(["indent", 0])), else: ""

      true ->
        S.stringify(value)
    end
  end

  # Whether a value is a list that holds no list or map.
  @spec flat?(term()) :: boolean()
  def flat?(value), do: S.islist(value) and not Enum.any?(items(value), &S.isnode/1)

  # What of an argument a path, a query, a header or a cookie has no text for, in
  # the words of the call's refusal, or nil. at: the argument's name. A binary
  # that is not UTF-8 goes out as its bytes, unless it is inside JSON text, as
  # nothing is that goes out in brackets (deep).
  @spec textless(term(), binary(), boolean()) :: binary() | nil
  def textless(value, at, deep \\ false) do
    form = plain(value)

    if S.isnode(form) do
      Enum.find_value(H.entries(form), fn {key, item} ->
        place = at <> "." <> key
        if deep, do: textless(item, place, true), else: textless_item(item, place, [form])
      end)
    else
      textless_item(form, at, [])
    end
  end

  defp textless_item(item, _at, _within) when is_binary(item), do: nil

  defp textless_item(item, at, within) do
    with {place, type} <- formless(item, at, within), do: "the value of \"#{place}\" has no text (#{type})"
  end

  # A float as JavaScript writes it: an exponent only below 0.000001 and from
  # 1.0e21 on.
  @spec float_text(float()) :: binary()
  def float_text(value) when value == 0, do: "0"
  def float_text(value) when value < 0, do: "-" <> float_text(-value)

  def float_text(value) do
    {held, power} =
      case String.split(:erlang.float_to_binary(value, [:short]), "e") do
        [held, power] -> {held, String.to_integer(power)}
        [held] -> {held, 0}
      end

    [whole, part] = String.split(held, ".")
    digits = String.trim_leading(whole <> part, "0")
    point = byte_size(digits) - byte_size(part) + power
    digits = String.trim_trailing(digits, "0")
    size = byte_size(digits)

    cond do
      size <= point and point <= 21 -> digits <> String.duplicate("0", point - size)
      0 < point and point <= 21 -> pointed(digits, point)
      -6 < point and point <= 0 -> "0." <> String.duplicate("0", -point) <> digits
      true -> pointed(digits, 1) <> if(point < 1, do: "e-", else: "e+") <> Integer.to_string(abs(point - 1))
    end
  end

  defp pointed(digits, at) do
    case String.split_at(digits, at) do
      {whole, ""} -> whole
      {whole, part} -> whole <> "." <> part
    end
  end

  # The names and values of a call's own headers, each value as the text that
  # goes out. A nil stays, since it drops the client's header of its name, and so
  # does a value without a text, for the call to refuse.
  @spec header_map(term()) :: term()
  def header_map(value) do
    names = name_map(value)

    if names != nil do
      node_of(
        for name <- S.keysof(names) do
          val = S.getprop(names, name)
          {name, if(val == nil or textless(val, name) != nil, do: val, else: header_text(name, val))}
        end
      )
    end
  end

  # A raw request's arguments as the pipeline reads them: its headers, query and
  # params as maps, its path and method as text, and a body that holds values as
  # a node. The path takes a query given as text. Raises an ArgumentError that
  # names an argument holding no names.
  @spec direct_args(term()) :: term()
  def direct_args(given) do
    given = named(given)
    out = node_of(for key <- S.keysof(given), do: {key, S.getprop(given, key)})
    path = textual(S.getprop(out, "path"))
    path = if path == nil, do: "", else: S.stringify(path)
    query = textual(S.getprop(out, "query"))
    method = textual(S.getprop(out, "method"))

    S.setprop(out, "path", if(is_binary(query), do: with_query(path, Regex.replace(~r/\A[?&]/, query, "")), else: path))
    if is_binary(query), do: S.delprop(out, "query")
    if method != nil, do: S.setprop(out, "method", S.stringify(method))

    Enum.each(["headers", "query", "params"], fn name ->
      held = S.getprop(out, name)
      names = name_map(held)

      if held != nil and names == nil,
        do: raise(ArgumentError, "raw request: \"#{name}\" takes names with their values, got #{type_of(held)}")

      if names != nil, do: S.setprop(out, name, names)
    end)

    given = S.getprop(out, "body")
    body = if as_given?(given), do: given, else: plain(given)
    if S.isnode(body), do: S.setprop(out, "body", body)
    out
  end

  defp with_query(path, ""), do: path

  defp with_query(path, text) do
    {route, query, fragment} = MakeUrl.part_url(path)

    join =
      cond do
        query == "" -> "?"
        String.ends_with?(query, ["?", "&"]) -> ""
        true -> "&"
      end

    route <> query <> join <> text <> fragment
  end

  # A body's JSON text. Raises an ArgumentError that names the first value JSON
  # has no form for.
  @spec json_body(term()) :: binary()
  def json_body(body) do
    {body, refused} =
      if formless(body, "", []) == nil do
        {body, nil}
      else
        value = plain(body)
        {value, formless(value, "", [])}
      end

    refuse(refused)
    S.jsonify(body, S.jm(["indent", 0]))
  end

  # Raises an ArgumentError that names the first value JSON has no form for. at:
  # the name that leads to the value.
  @spec refuse_formless(term(), binary()) :: nil
  def refuse_formless(value, at), do: refuse(formless(value, at, []))

  defp refuse(nil), do: nil
  defp refuse(refused), do: raise(ArgumentError, refusal(refused))

  # Whether a whole body is one JSON has no form for, but not a file source.
  @spec formless?(term()) :: boolean()
  def formless?(body) do
    value = if S.isnode(body) or as_given?(body), do: body, else: plain(body)
    not (value == nil or is_boolean(value) or is_number(value) or is_binary(value) or S.isnode(value) or Binary.source?(value))
  end

  # What the refusal of a whole body says.
  @spec refusal_of(term()) :: binary()
  def refusal_of(body), do: refusal({"", type_of(body)})

  defp refusal({at, type}) do
    where = if at == "", do: "", else: " of \"#{at}\""
    "request body: the value#{where} has no JSON form (#{type})"
  end

  # The place of the first value JSON has no form for, with its type, or nil.
  defp formless(value, at, within) do
    cond do
      value == nil or is_boolean(value) or is_number(value) ->
        nil

      is_binary(value) ->
        if not String.valid?(value), do: {at, "a binary that is not UTF-8 text"}

      not S.isnode(value) ->
        {at, type_of(value)}

      value in within ->
        {at, "a circular reference"}

      true ->
        Enum.find_value(H.entries(value), fn {key, item} ->
          formless(item, if(at == "", do: key, else: at <> "." <> key), [value | within])
        end)
    end
  end

  defp type_of(%Loop{}), do: "a circular reference"

  defp type_of(value) do
    cond do
      is_struct(value) -> inspect(value.__struct__)
      is_list(value) or S.islist(value) -> "list"
      is_binary(value) -> "binary"
      is_boolean(value) -> "boolean"
      is_number(value) -> "number"
      is_atom(value) -> "atom"
      is_function(value) -> "function"
      is_tuple(value) -> "tuple"
      is_pid(value) -> "pid"
      true -> "term"
    end
  end
end
