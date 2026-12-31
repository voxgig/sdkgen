# ProjectName SDK utility: make_url

defmodule ProjectName.MakeUrl do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Binary, Context, Param, Plain, Utility}

  @spec make_url_impl(Utility.vmap()) :: {binary() | nil, Utility.sdk_error() | nil}
  def make_url_impl(ctx) do
    spec = S.getprop(ctx, "spec")
    result = S.getprop(ctx, "result")

    cond do
      spec == nil ->
        {"", Context.make_error(ctx, "url_no_spec", "Expected context spec property to be defined.")}

      result == nil ->
        {"", Context.make_error(ctx, "url_no_result", "Expected context result property to be defined.")}

      true ->
        followed = S.getprop(spec, "followed") == true
        base = S.getprop(spec, "base")
        path = S.getprop(spec, "path")
        path = if is_binary(path), do: path, else: ""
        suffix = S.getprop(spec, "suffix")

        # join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
        {route, _, _} = part_url(path)
        tail0 = String.replace_prefix(path, route, "")

        joined =
          cond do
            not followed -> S.join(S.jt([base, S.getprop(spec, "prefix"), route, suffix]), "/", true)
            base == "" -> "/" <> String.trim_leading(route, "/")
            true -> base <> "/" <> String.replace_prefix(route, "/", "")
          end

        # A route ending in a slash keeps it, as defined or as passed to direct(), for
        # Django, and a host with no path takes /, or luasocket reads a query as the host.
        # A followed link keeps its own ending, whatever the route's.
        orig = S.getprop(S.getprop(ctx, "point"), "orig")

        slashed =
          (not followed and is_binary(orig) and String.ends_with?(elem(part_url(orig), 0), "/")) or
            String.ends_with?(route, "/")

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

        handled = Param.through_handle?(ctx)
        resmatch = S.jm([])
        if handled, do: Enum.each(H.entries(S.getprop(ctx, "match")), fn {key, val} -> S.setprop(resmatch, key, val) end)

        # Sent with the request, never recorded as the entity's match.
        authquery = for {_, name} <- H.entries(S.getprop(spec, "authquery")), do: name

        # A list or a map goes out in the simple style, and an empty one fills nothing.
        given =
          for {key, val} <- H.entries(S.getprop(spec, "params")), is_binary(key),
              texts = Enum.map(Plain.simple_items(val), &Plain.wire_text/1), texts != [],
              do: {key, val, texts}

        # A whole . or .. in the route is a dot segment, which moves the request to another one.
        dot =
          Enum.find_value(given, fn {key, _val, texts} ->
            text = Enum.join(texts, ",")
            if text in [".", ".."] and String.contains?(url0, "{" <> key <> "}"), do: {key, text}
          end)

        {url1, tail} =
          Enum.reduce(given, {url0, tail0}, fn {key, val, texts}, {acc, rest} ->
            S.setprop(resmatch, key, val)
            fill = &String.replace(&1, "{" <> key <> "}", Enum.map_join(texts, ",", fn text -> S.escurl(text) end))
            {fill.(acc), fill.(rest)}
          end)

        # A placeholder left in the route would send the request to the wrong
        # route. The base's own placeholders are server variables, resolved
        # with the options.
        base = S.getprop(spec, "base")
        base = if is_binary(base), do: String.trim_trailing(base, "/"), else: ""
        filled = String.replace_prefix(url1, base, "") <> tail
        unfilled = Regex.scan(~r/\{[^{}\/]+\}/, filled) |> Enum.map(&hd/1)

        point = S.getprop(ctx, "point")

        {_, own, fragment} = part_url(tail)

        first =
          cond do
            own == "" -> "?"
            String.ends_with?(own, ["?", "&"]) -> ""
            true -> "&"
          end

        {url2, _qsep} =
          Enum.reduce(H.entries(S.getprop(spec, "query")), {url1 <> own, first}, fn {key, val}, {acc, qsep} ->
            if val != nil and is_binary(key) do
              if not handled and key not in authquery, do: S.setprop(resmatch, key, val)

              # A name that a followed link repeats goes out as the link has it.
              declared = if followed, do: nil, else: point

              Enum.reduce(query_pairs(declared, key, val), {acc, qsep}, fn pair, {sofar, sep} ->
                {sofar <> sep <> pair, "&"}
              end)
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
            {url2 <> fragment, nil}
        end
    end
  end

  # A URL's or a path's route, its query with the ?, and its fragment with the #.
  @spec part_url(binary()) :: {binary(), binary(), binary()}
  def part_url(url) do
    [bare | _] = String.split(url, "#", parts: 2)
    [route | _] = String.split(bare, "?", parts: 2)
    {route, String.replace_prefix(bare, route, ""), String.replace_prefix(url, bare, "")}
  end

  @query_delimiter %{"spaceDelimited" => "%20", "pipeDelimited" => "%7C", "tabDelimited" => "%09"}

  defp esc(nil), do: ""
  defp esc(val), do: S.escurl(if is_binary(val), do: val, else: Plain.wire_text(val))

  # What a name of a deepObject's map holds: a list of plain values is one text,
  # with commas, and a nil an empty one.
  defp deep_held(nil), do: ""

  defp deep_held(val) do
    texts = if Plain.flat?(val), do: Enum.map(Plain.simple_items(val), &Plain.wire_text/1)

    case texts do
      nil -> val
      [] -> nil
      _ -> Enum.join(texts, ",")
    end
  end

  defp bracketed(name, val), do: for({at, item} <- Binary.deep_pairs(name, val), do: S.escurl(at) <> "=" <> esc(item))

  # A query value as its parameter's style and explode send it, where OpenAPI's
  # default is form and exploded. An empty list or map sends nothing.
  defp query_pairs(point, key, val) do
    list? = S.islist(val)
    map? = S.ismap(val)

    if not list? and not map? do
      [S.escurl(key) <> "=" <> esc(val)]
    else
      arg = Param.query_arg(point, key)
      style = S.getprop(arg, "style")
      style = if is_binary(style), do: style, else: "form"
      explode = S.getprop(arg, "explode")
      explode = if is_boolean(explode), do: explode, else: style == "form"
      entries = H.entries(val)

      cond do
        list? and style == "deepObject" ->
          bracketed(key, val)

        style == "deepObject" ->
          Enum.flat_map(entries, fn {k, v} -> bracketed(key <> "[" <> k <> "]", deep_held(v)) end)

        explode ->
          Enum.map(entries, fn {k, v} -> S.escurl(if list?, do: key, else: k) <> "=" <> esc(v) end)

        true ->
          parts =
            Enum.flat_map(entries, fn {k, v} ->
              if list?, do: [esc(v)], else: [S.escurl(k), esc(v)]
            end)

          if parts == [],
            do: [],
            else: [S.escurl(key) <> "=" <> Enum.join(parts, Map.get(@query_delimiter, style, ","))]
      end
    end
  end
end
