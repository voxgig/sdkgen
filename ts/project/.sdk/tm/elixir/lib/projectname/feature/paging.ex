# ProjectName SDK paging feature
#
# Pagination support for list operations. On the way out (PreRequest) it
# stamps page/limit (or a cursor) into the request query; on the way back
# (PreResult) it reads the server's pagination signals — a `Link: rel="next"`
# header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
# `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case forms
# too) — and records them on `ctx.result.paging` and the caller's ctrl paging. A per-call cursor/page supplied via ctrl paging
# takes priority (used by auto-iteration). Parameter names
# (`pageParam`/`limitParam`/`cursorParam`), `startPage` and page size
# (`limit`) are configurable.

defmodule ProjectName.Feature.Paging do
  alias Voxgig.Struct, as: S
  alias ProjectName.Feature, as: F

  @next_re ~r/<([^>]+)>\s*;\s*rel="?next"?/i

  @origin_re ~r/^[a-z][a-z0-9+.-]*:\/\/[^\/?#]*/i

  def new do
    f = F.base("paging")
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    F.install(f, "PreRequest", fn ctx -> pre_request(f, ctx) end)
    F.install(f, "PreResult", fn ctx -> pre_result(f, ctx) end)
    f
  end

  def init(f, ctx, options) do
    F.init_common(f, ctx, options)
    nil
  end

  defp pre_request(f, ctx) do
    if F.active?(f) and is_list_op(f, ctx) do
      spec = S.getprop(ctx, "spec")

      if spec != nil do
        if S.getprop(spec, "query") == nil, do: S.setprop(spec, "query", S.jm([]))

        opts = F.opts(f)
        page_param = por(S.getprop(opts, "pageParam"), "page")
        limit_param = por(S.getprop(opts, "limitParam"), "limit")
        cursor_param = por(S.getprop(opts, "cursorParam"), "cursor")

        # A per-call cursor/page from ctrl takes priority (auto-iteration).
        ctrl = S.getprop(ctx, "ctrl")
        paging = if ctrl != nil, do: S.getprop(ctrl, "paging"), else: nil
        paging = if S.ismap(paging), do: paging, else: S.jm([])

        # GraphQL paginates through operation VARIABLES, not the query
        # string. This hook runs after make_spec, so spec.body already holds
        # the { query, variables } envelope, and before make_fetch_def
        # serialises it.
        if "graphql" == S.getprop(S.getprop(ctx, "point"), "kind") do
          graphql_pre_request(f, ctx, paging)
        else
          cond do
            S.getprop(paging, "cursor") != nil ->
              S.setprop(place(ctx, cursor_param), cursor_param, S.getprop(paging, "cursor"))

            is_binary(S.getprop(paging, "next")) and
                not foreign?(S.getprop(paging, "next"), S.getprop(spec, "base")) ->
              follow(spec, S.getprop(paging, "next"))

            true ->
              # A record written back by pre_result holds the page just fetched
              # as "page" and the one to fetch as "nextPage", so nextPage wins.
              page = S.getprop(paging, "nextPage")
              page = if page == nil, do: S.getprop(paging, "page"), else: page

              page =
                if page == nil and not by_cursor?(S.getprop(ctx, "point"), cursor_param, page_param),
                  do: por(S.getprop(opts, "startPage"), 1),
                  else: page

              fill(ctx, page_param, page)
          end

          fill(ctx, limit_param, S.getprop(opts, "limit"))
        end
      end
    end

    nil
  end

  # Relay pagination: the cursor is the `after` variable (or whatever the model
  # named it), and the page size is `first`.
  defp graphql_pre_request(f, ctx, paging) do
    opts = F.opts(f)
    point = S.getprop(ctx, "point")
    body = S.getprop(S.getprop(ctx, "spec"), "body")

    if S.ismap(body) do
      variables =
        case S.getprop(body, "variables") do
          v when not is_nil(v) ->
            if S.ismap(v) do
              v
            else
              nv = S.jm([])
              S.setprop(body, "variables", nv)
              nv
            end

          _ ->
            nv = S.jm([])
            S.setprop(body, "variables", nv)
            nv
        end

      after_var = por(S.getprop(opts, "afterVar"), "after")
      first_var = por(S.getprop(opts, "firstVar"), "first")

      # Only bind variables the operation actually declares, or the server
      # rejects the document.
      varlist = S.getpath(point, "graphql.vars")

      declared =
        if S.islist(varlist) and S.size(varlist) > 0 do
          Enum.reduce(0..(S.size(varlist) - 1), MapSet.new(), fn i, acc ->
            case S.getprop(S.getelem(varlist, i), "name") do
              nil -> acc
              name -> MapSet.put(acc, name)
            end
          end)
        else
          MapSet.new()
        end

      cursor = S.getprop(paging, "cursor")

      if cursor != nil and MapSet.member?(declared, after_var) do
        S.setprop(variables, after_var, cursor)
      end

      limit = S.getprop(opts, "limit")

      if limit != nil and S.getprop(variables, first_var) == nil and
           MapSet.member?(declared, first_var) do
        S.setprop(variables, first_var, limit)
      end
    end

    nil
  end

  defp pre_result(f, ctx) do
    if F.active?(f) and is_list_op(f, ctx) do
      result = S.getprop(ctx, "result")

      if result != nil do
        headers = S.getprop(result, "headers")
        headers = if headers == nil, do: S.jm([]), else: headers
        body = S.getprop(result, "body")

        # The parts of a page the model finds in the answer. Each is read at
        # its path alone, and the others under their usual names in the body.
        parts = form(S.getprop(ctx, "point"))
        own_next = S.getprop(parts, "next") != nil
        own_cursor = S.getprop(parts, "cursor") != nil
        own_more = S.getprop(parts, "more") != nil

        page = num(F.header_get(headers, "x-page"))
        total_count = num(F.header_get(headers, "x-total-count"))
        total_count = if total_count == nil, do: num(mark(at(result, S.getprop(parts, "total")))), else: total_count
        next_page = num(F.header_get(headers, "x-next-page"))

        # Link: <...>; rel="next"
        link = F.header_get(headers, "link")

        next_from_link =
          if link != nil do
            case Regex.run(@next_re, to_string(link)) do
              [_, url] -> url
              _ -> nil
            end
          else
            nil
          end

        mode = por(S.getprop(F.opts(f), "next"), "auto")

        # `explicit_more` is set when the server states hasMore outright,
        # rather than leaving it to be inferred from the presence of a cursor.
        {has_more, explicit_more} = if own_more, do: {false, false}, else: body_more(body)

        {next_val, cursor_val} =
          if S.ismap(body) do
            bnext = if own_next, do: nil, else: S.getprop(body, "next")
            n = if link?(bnext, mode), do: por(next_from_link, bnext), else: next_from_link

            # snake_case forms rank below the camelCase ones.
            c =
              cond do
                own_cursor -> nil
                S.getprop(body, "nextCursor") != nil -> S.getprop(body, "nextCursor")
                S.getprop(body, "cursor") != nil -> S.getprop(body, "cursor")
                S.getprop(body, "next_cursor") != nil -> S.getprop(body, "next_cursor")
                bnext != nil and not link?(bnext, mode) -> bnext
                true -> nil
              end

            {n, c}
          else
            {next_from_link, nil}
          end

        # Relay connections carry the cursor in pageInfo, at the path the
        # model recorded for this op.
        gqlpage = S.getpath(S.getprop(ctx, "point"), "graphql.page")

        {cursor_val, has_more, explicit_more} =
          if S.ismap(gqlpage) and S.ismap(body) do
            # `connpath` locates the connection object inside the response
            # envelope (data.<field>); the cursor/more paths are relative
            # to it.
            connpath = S.getprop(gqlpage, "connpath")

            conn =
              if is_binary(connpath) and connpath != "" do
                por(S.getpath(body, connpath), body)
              else
                body
              end

            cursorpath = S.getprop(gqlpage, "cursor")

            c =
              if is_binary(cursorpath) and cursorpath != "" do
                por(S.getpath(conn, cursorpath), cursor_val)
              else
                cursor_val
              end

            morepath = S.getprop(gqlpage, "more")

            case (is_binary(morepath) and morepath != "" and S.getpath(conn, morepath)) do
              v when is_boolean(v) ->
                {c, v, true}

              _ ->
                {c, has_more, explicit_more}
            end
          else
            {cursor_val, has_more, explicit_more}
          end

        onward = mark(at(result, S.getprop(parts, "next")))

        {next_val, cursor_val} =
          cond do
            onward == nil -> {next_val, cursor_val}
            link?(onward, mode) -> {onward, cursor_val}
            cursor_val == nil -> {next_val, onward}
            true -> {next_val, cursor_val}
          end

        cursor_val = if own_cursor, do: mark(at(result, S.getprop(parts, "cursor"))), else: cursor_val
        more = at(result, S.getprop(parts, "more"))
        {has_more, explicit_more} = if is_boolean(more), do: {more, true}, else: {has_more, explicit_more}

        next_page =
          if next_page == nil and S.ismap(body) do
            np = S.getprop(body, "nextPage")
            np = if np == nil, do: S.getprop(body, "next_page"), else: np
            if is_number(np) or is_binary(np), do: np, else: nil
          else
            next_page
          end

        # A link to another origin is recorded, never followed, and ends the walk.
        spec = S.getprop(ctx, "spec")
        base = if spec != nil, do: S.getprop(spec, "base"), else: ProjectName.Option.option(ctx, ProjectName.Option.entry("base"))

        next_val =
          if is_binary(next_val) and spec != nil,
            do: resolve(next_val, S.getprop(spec, "url")),
            else: next_val

        {next_val, foreign_val} =
          if is_binary(next_val) and foreign?(next_val, base),
            do: {nil, next_val},
            else: {next_val, nil}

        # Cursor presence only INFERS another page. When the server stated the
        # answer outright — relay's `hasNextPage: false`, or a body `hasMore`
        # — that wins: a final page normally carries both an end cursor and
        # hasNextPage false, and inferring from the cursor there would send
        # the caller back for a page that does not exist, forever.
        has_more =
          if explicit_more do
            has_more
          else
            has_more or next_val != nil or cursor_val != nil or next_page != nil
          end

        has_more = if foreign_val != nil and cursor_val == nil and next_page == nil, do: false, else: has_more

        paging =
          S.jm([
            "page", page,
            "totalCount", total_count,
            "nextPage", next_page,
            "next", next_val,
            "cursor", cursor_val,
            "foreign", foreign_val,
            "hasMore", has_more
          ])

        S.setprop(result, "paging", paging)
        write_back(S.getprop(ctx, "ctrl"), paging)
        client = S.getprop(f, "client")
        last = S.jm(["last", paging])
        # Each feature of the client writes the client node.
        F.locked(client, fn -> S.setprop(client, "_paging", last) end)
      end
    end

    nil
  end

  # Where the model says a list on this point puts the parts of a page.
  defp form(point), do: S.getpath(point, "transform.page")

  # What the answer holds at a path the model writes between backticks.
  defp at(result, path) when is_binary(path), do: S.getpath(result, String.replace(path, "`", ""))
  defp at(_, _), do: nil

  # A cursor, a link or a count is text or a number. An empty text is none, as
  # a last page's cursor often is.
  defp mark(val) when is_number(val) or (is_binary(val) and val != ""), do: val
  defp mark(_), do: nil

  # Where a name travels: in the body where the route's body declares it, else
  # in the query.
  defp place(ctx, name) do
    spec = S.getprop(ctx, "spec")

    if in_body?(S.getprop(ctx, "point"), name) do
      if S.getprop(spec, "body") == nil, do: S.setprop(spec, "body", S.jm([]))
      body = S.getprop(spec, "body")
      if S.ismap(body), do: body, else: S.getprop(spec, "query")
    else
      S.getprop(spec, "query")
    end
  end

  defp fill(ctx, name, val) do
    to = place(ctx, name)
    if val != nil and S.getprop(to, name) == nil, do: S.setprop(to, name, val)
    nil
  end

  defp in_body?(point, name), do: name in opt_list(S.getprop(point, "fields"), [])

  defp declares?(point, name) do
    in_body?(point, name) or
      Enum.any?(opt_list(S.getpath(point, "args.query"), []), fn arg ->
        name in [S.getprop(arg, "name"), S.getprop(arg, "orig")]
      end)
  end

  # A route that takes or answers a cursor and declares no page number starts
  # without one, since its server may refuse a parameter it does not declare.
  defp by_cursor?(point, cursor_param, page_param) do
    not declares?(point, page_param) and
      (S.getprop(form(point), "cursor") != nil or declares?(point, cursor_param))
  end

  # The Context shares the caller's paging map by reference, so refill it in
  # place; a fresh map on ctrl never reaches the caller.
  defp write_back(ctrl, paging) do
    shared = if ctrl == nil, do: nil, else: S.getprop(ctrl, "paging")

    cond do
      ctrl == nil ->
        nil

      S.ismap(shared) ->
        Enum.each(S.keysof(shared), fn k -> S.delprop(shared, k) end)
        Enum.each(S.keysof(paging), fn k -> S.setprop(shared, k, S.getprop(paging, k)) end)

      true ->
        S.setprop(ctrl, "paging", paging)
    end

    nil
  end

  # Body `hasMore`, or `has_more` when the camelCase form is absent: {value,
  # stated outright}.
  defp body_more(body) do
    cond do
      not S.ismap(body) -> {false, false}
      is_boolean(S.getprop(body, "hasMore")) -> {S.getprop(body, "hasMore"), true}
      is_boolean(S.getprop(body, "has_more")) -> {S.getprop(body, "has_more"), true}
      true -> {false, false}
    end
  end

  # Under the `next` option's default, a URL or an absolute path is a link and
  # anything else a cursor; `cursor` and `url` pin the reading.
  defp link?(next, "url") when is_binary(next), do: true
  defp link?(next, "cursor") when is_binary(next), do: false

  defp link?(next, _) when is_binary(next),
    do: Regex.match?(@origin_re, next) or String.starts_with?(next, "/")

  defp link?(_, _), do: false

  defp foreign?(link, base) do
    origin = String.downcase(origin_of(link))
    origin != "" and origin != String.downcase(origin_of(base))
  end

  defp origin_of(text) when is_binary(text) do
    case Regex.run(@origin_re, text) do
      [origin] -> origin
      _ -> ""
    end
  end

  defp origin_of(_), do: ""

  @holder "http://placeholder.invalid"

  # RFC 3986 reference resolution against the URL of the request that
  # returned the link. A link on that URL's origin comes back as its path and
  # query; an absolute link is left as the server wrote it.
  defp resolve(link, url) when is_binary(url) and url != "" do
    if Regex.match?(~r/^[a-z][a-z0-9+.-]*:/i, link) do
      link
    else
      from = if origin_of(url) == "", do: @holder <> if(String.starts_with?(url, "/"), do: "", else: "/") <> url, else: url
      base = URI.parse(from)
      out = %{URI.merge(base, link) | fragment: nil}

      if {out.scheme, out.host, out.port} == {base.scheme, base.host, base.port},
        do: (out.path || "/") <> if(out.query == nil, do: "", else: "?" <> out.query),
        else: URI.to_string(out)
    end
  rescue
    _ -> link
  end

  defp resolve(link, _), do: link

  # The request goes to the link's path and query, on the SDK's own origin.
  defp follow(spec, next) do
    origin = origin_of(next)
    link = next |> String.slice(String.length(origin)..-1//1) |> String.split("#", parts: 2) |> hd()
    [path | rest] = String.split(link, "?", parts: 2)
    rawquery = List.first(rest) || ""

    query = S.jm([])

    for pair <- String.split(rawquery, "&"), pair != "" do
      [key | val] = String.split(pair, "=", parts: 2)
      S.setprop(query, unescape(key), unescape(List.first(val) || ""))
    end

    old = S.getprop(spec, "query")

    for {_, key} <- ProjectName.Helpers.entries(S.getprop(spec, "authquery")) do
      S.setprop(query, key, S.getprop(old, key))
    end

    S.setprop(spec, "base", origin_of(S.getprop(spec, "base")))
    S.setprop(spec, "prefix", "")
    S.setprop(spec, "path", path)
    S.setprop(spec, "suffix", "")
    S.setprop(spec, "followed", true)
    S.setprop(spec, "query", query)
    nil
  end

  defp unescape(text) do
    URI.decode_www_form(text)
  rescue
    ArgumentError -> text
  end

  defp is_list_op(f, ctx) do
    ops = opt_list(S.getprop(F.opts(f), "ops"), ["list"])
    op = S.getprop(ctx, "op")
    opname = if op != nil, do: S.getprop(op, "name"), else: nil
    opname in ops
  end

  # Parse a numeric header value: int when integral, float otherwise, nil when
  # not a full number (mirrors Python float()/int() with ValueError -> None).
  defp num(val) do
    if val == nil do
      nil
    else
      s = String.trim(to_string(val))

      case Float.parse(s) do
        {n, ""} -> if n == trunc(n), do: trunc(n), else: n
        _ -> nil
      end
    end
  end

  # Python `v or default`: falsy = nil, false, 0, 0.0, "".
  defp por(v, d) do
    if v == nil or v == false or v == 0 or v == "", do: d, else: v
  end

  # Struct list node -> plain Elixir list; anything else -> default.
  defp opt_list(v, default) do
    cond do
      S.islist(v) and S.isempty(v) -> []
      S.islist(v) -> Enum.map(0..(S.size(v) - 1), fn i -> S.getelem(v, i) end)
      true -> default
    end
  end
end
