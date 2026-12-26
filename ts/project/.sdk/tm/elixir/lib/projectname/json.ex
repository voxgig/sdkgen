# ProjectName SDK JSON parser
#
# A tiny dependency-free JSON reader: parse/1 gives the vendored struct's heap
# nodes (built with jm/jt), the representation the SDK operates on. Mirrors
# the parser shipped with the struct test runner.

defmodule ProjectName.Json do
  alias Voxgig.Struct, as: S

  def parse(str), do: str |> read() |> build()

  # A text as plain terms, none of which is a row of the struct heap: a map is
  # its pairs, in order.
  def read(str) do
    {v, _rest} = parse_value(str)
    v
  end

  # The nodes of what read/1 gives.
  def build({:map, pairs}), do: S.jm(Enum.flat_map(pairs, fn {k, v} -> [k, build(v)] end))
  def build({:list, items}), do: S.jt(Enum.map(items, &build/1))
  def build(v), do: v

  defp skip_ws(<<c, rest::binary>>) when c in [?\s, ?\t, ?\n, ?\r], do: skip_ws(rest)
  defp skip_ws(s), do: s

  defp parse_value(s) do
    s = skip_ws(s)

    case s do
      "{" <> rest -> parse_object(rest, [])
      "[" <> rest -> parse_array(rest, [])
      "\"" <> rest -> parse_string_raw(rest, [])
      "true" <> rest -> {true, rest}
      "false" <> rest -> {false, rest}
      "null" <> rest -> {nil, rest}
      _ -> parse_number(s)
    end
  end

  defp parse_object(s, acc) do
    s = skip_ws(s)

    case s do
      "}" <> rest ->
        {{:map, Enum.reverse(acc)}, rest}

      _ ->
        "\"" <> s1 = s
        {key, s2} = parse_string_raw(s1, [])
        s3 = skip_ws(s2)
        ":" <> s4 = s3
        {val, s5} = parse_value(s4)
        s6 = skip_ws(s5)

        case s6 do
          "," <> r -> parse_object(r, [{key, val} | acc])
          "}" <> r -> parse_object("}" <> r, [{key, val} | acc])
        end
    end
  end

  defp parse_array(s, acc) do
    s = skip_ws(s)

    case s do
      "]" <> rest ->
        {{:list, Enum.reverse(acc)}, rest}

      _ ->
        {val, s1} = parse_value(s)
        s2 = skip_ws(s1)

        case s2 do
          "," <> r -> parse_array(r, [val | acc])
          "]" <> r -> parse_array("]" <> r, [val | acc])
        end
    end
  end

  defp parse_string_raw("\"" <> rest, acc), do: {IO.iodata_to_binary(Enum.reverse(acc)), rest}

  defp parse_string_raw("\\" <> <<c, rest::binary>>, acc) do
    case c do
      ?" -> parse_string_raw(rest, ["\"" | acc])
      ?\\ -> parse_string_raw(rest, ["\\" | acc])
      ?/ -> parse_string_raw(rest, ["/" | acc])
      ?n -> parse_string_raw(rest, ["\n" | acc])
      ?r -> parse_string_raw(rest, ["\r" | acc])
      ?t -> parse_string_raw(rest, ["\t" | acc])
      ?b -> parse_string_raw(rest, [<<8>> | acc])
      ?f -> parse_string_raw(rest, [<<12>> | acc])
      ?u ->
        {code, rest2} = parse_unicode(rest)
        parse_string_raw(rest2, [<<code::utf8>> | acc])
    end
  end

  defp parse_string_raw(<<c::utf8, rest::binary>>, acc),
    do: parse_string_raw(rest, [<<c::utf8>> | acc])

  # A high surrogate joins the low one escaped after it; a lone half is U+FFFD.
  defp parse_unicode(s) do
    {hi, rest} = parse_hex(s)

    with true <- hi in 0xD800..0xDBFF,
         "\\u" <> next <- rest,
         {lo, rest2} when lo in 0xDC00..0xDFFF <- parse_hex(next) do
      {0x10000 + (hi - 0xD800) * 0x400 + (lo - 0xDC00), rest2}
    else
      _ -> {if(hi in 0xD800..0xDFFF, do: 0xFFFD, else: hi), rest}
    end
  end

  defp parse_hex(<<hex::binary-size(4), rest::binary>>), do: {String.to_integer(hex, 16), rest}

  defp parse_number(s) do
    {numstr, rest} = take_number(s, [])
    n = IO.iodata_to_binary(Enum.reverse(numstr))

    val =
      if String.contains?(n, ".") or String.contains?(n, "e") or String.contains?(n, "E") do
        {f, ""} = Float.parse(n)
        f
      else
        String.to_integer(n)
      end

    {val, rest}
  end

  defp take_number(<<c, rest::binary>>, acc)
       when c in ?0..?9 or c in [?-, ?+, ?., ?e, ?E],
       do: take_number(rest, [<<c>> | acc])

  defp take_number(s, acc), do: {acc, s}
end
