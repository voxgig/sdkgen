# ProjectName SDK paging feature
#
# Pagination support for list operations. On the way out (PreRequest) it
# stamps page/limit (or a cursor) into the request query; on the way back
# (PreResult) it reads the server's pagination signals — a `Link: rel="next"`
# header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
# `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case forms
# too) — and records them on `ctx.result.paging` and the caller's ctrl paging. A per-call cursor/page supplied via ctrl paging
# takes priority (used by auto-iteration). Parameter names (`pageParam`,
# `limitParam`, `cursorParam`) and the start page (`startPage`) are the model's
# where no option sets them.

defmodule ProjectName.Feature.Paging do
  alias Voxgig.Struct, as: S
  alias ProjectName.Feature, as: F
  alias ProjectName.Helpers, as: H
  alias ProjectName.Origin
  alias ProjectName.Plain

  @next_re ~r/<([^>]+)>\s*;\s*rel="?next"?/i

  @origin_re ~r/^[a-z][a-z0-9+.-]*:\/\/[^\/?#]*/i

  # What the next page can be asked for with, best first.
  @parts ["cursor", "next", "nextPage"]

  # The places of a next page in a body. A body with one of them, even an empty
  # one, says there whether a page follows, and its counts are not read.
  @places ~w(next cursor nextCursor next_cursor nextPage next_page hasMore has_more)

  @pages ~w(totalPages total_pages pageCount page_count lastPage last_page numPages num_pages pages)

  @sizes ~w(pageSize page_size perPage per_page itemsPerPage items_per_page limit)

  def new do
    f = F.base("paging")
    F.install(f, "init", fn ctx, opts -> init(f, ctx, opts) end)
    F.install(f, "PreRequest", fn ctx -> pre_request(f, ctx) end)
    F.install(f, "PreResult", fn ctx -> read(f, ctx, false) end)
    F.install(f, "PreDone", fn ctx -> pre_done(f, ctx) end)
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

        # A per-call cursor/page from ctrl takes priority (auto-iteration).
        ctrl = S.getprop(ctx, "ctrl")
        paging = if ctrl != nil, do: S.getprop(ctrl, "paging"), else: nil
        paging = if S.ismap(paging), do: paging, else: S.jm([])

        # GraphQL paginates through operation VARIABLES, not the query
        # string. This hook runs after make_spec, so spec.body already holds
        # the { query, variables } envelope, and before make_fetch_def
        # serialises it.
        point = S.getprop(ctx, "point")

        if graphql?(point) do
          graphql_pre_request(f, ctx, paging)
        else
          next = S.getprop(paging, "next")
          linked = is_binary(next) and not foreign?(ctx, next)

          case Enum.find(order(f, point), &if(&1 == "next", do: linked, else: S.getprop(paging, &1) != nil)) do
            "cursor" ->
              name = param(f, point, "cursor")
              S.setprop(place(ctx, name), name, S.getprop(paging, "cursor"))

            "next" ->
              origin = Origin.origin_of(S.getprop(spec, "base"))
              S.setprop(S.getprop(ctx, "out"), "paging", S.jm(["origin", origin]))
              follow(spec, next)

            _ ->
              # A record written back by pre_result holds the page just fetched
              # as "page" and the one to fetch as "nextPage", so nextPage wins.
              page_param = param(f, point, "nextPage")
              page = S.getprop(paging, "nextPage")
              page = if page == nil, do: S.getprop(paging, "page"), else: page
              page = if page == nil, do: first(f, point), else: page
              fill(ctx, page_param, page)
          end

          fill(ctx, param(f, point, "limit"), S.getprop(F.opts(f), "limit"))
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
        for spec <- H.elements(varlist), name = S.getprop(spec, "name"), into: MapSet.new(), do: name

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

  # Only now are the records of a page unwrapped. One without any ends a scroll.
  defp pre_done(f, ctx) do
    result = S.getprop(ctx, "result")
    records = S.getprop(result, "resdata")

    if S.getprop(result, "paging") != nil and S.islist(records) and S.isempty(records),
      do: read(f, ctx, true)

    nil
  end

  defp read(f, ctx, empty) do
    if F.active?(f) and is_list_op(f, ctx) do
      result = S.getprop(ctx, "result")

      if result != nil do
        headers = S.getprop(result, "headers")
        headers = if headers == nil, do: S.jm([]), else: headers
        body = S.getprop(result, "body")

        # The parts of a page the model finds in the answer. Each is read at
        # its path alone, and the others under their usual names in the body.
        point = S.getprop(ctx, "point")
        parts = form(point)
        own_next = S.getprop(parts, "next") != nil
        own_cursor = S.getprop(parts, "cursor") != nil
        own_more = S.getprop(parts, "more") != nil

        page = num(F.header_get(headers, "x-page"))
        total_count = num(F.header_get(headers, "x-total-count"))
        total_count = if total_count == nil, do: num(mark(at(result, S.getprop(parts, "total")))), else: total_count
        next_page = onward(num(F.header_get(headers, "x-next-page")))

        # Link: <...>; rel="next"
        link = F.header_get(headers, "link")

        next_val =
          if link != nil do
            case Regex.run(@next_re, to_string(link)) do
              [_, url] -> mark(url)
              _ -> nil
            end
          else
            nil
          end

        # Relay connections carry the cursor in pageInfo, at the path the
        # model recorded for this op. `explicit_more` is whether another page
        # follows, where the answer states it.
        gqlpage = S.getpath(point, "graphql.page")

        {cursor_val, explicit_more} =
          if S.ismap(gqlpage) and S.ismap(body) do
            # `connpath` locates the connection object inside the response
            # envelope (data.<field>); the cursor/more paths are relative
            # to it.
            conn = at(body, S.getprop(gqlpage, "connpath")) || body
            {mark(at(conn, S.getprop(gqlpage, "cursor"))), flag(at(conn, S.getprop(gqlpage, "more")), nil)}
          else
            {nil, nil}
          end

        # A `next` is a link, the number of a page, a cursor, or whether one
        # follows.
        mode = por(S.getprop(F.opts(f), "next"), "auto")
        held = if own_next, do: at(result, S.getprop(parts, "next")), else: S.getprop(body, "next")
        onto = cursor(f, point, held)
        href = link_of(held, mode)

        {next_val, next_page, cursor_val} =
          cond do
            href != nil -> {if(own_next, do: href, else: next_val || href), next_page, cursor_val}
            whole(onto) != nil and by_number?(f, point) -> {next_val, next_page || whole(onto), cursor_val}
            true -> {next_val, next_page, if(onto == nil, do: cursor_val, else: onto)}
          end

        cursor_val = if own_cursor, do: cursor(f, point, at(result, S.getprop(parts, "cursor"))), else: cursor_val
        explicit_more = flag(if(own_more, do: at(result, S.getprop(parts, "more")), else: held), explicit_more)

        # Body-level signals; camelCase forms win over snake_case ones. Beside a
        # next cursor, even an empty one, `cursor` names the page at hand.
        beside = has?(body, "nextCursor") or has?(body, "next_cursor")
        names = if beside, do: ["nextCursor", "next_cursor"], else: ["cursor"]
        named = if own_cursor, do: nil, else: Enum.find_value(names, &cursor(f, point, S.getprop(body, &1)))
        cursor_val = if named == nil, do: cursor_val, else: named

        number = onward(S.getprop(body, "nextPage")) || onward(S.getprop(body, "next_page"))
        onward_link = &link_of(S.getprop(body, &1), mode)
        along = if whole(number) == nil, do: Enum.find_value(["nextPage", "next_page"], onward_link), else: nil
        next_page = if along == nil, do: next_page || number, else: next_page
        next_val = if own_next, do: next_val, else: next_val || along

        explicit_more =
          if own_more,
            do: explicit_more,
            else: Enum.reduce(["has_more", "hasMore"], explicit_more, &flag(S.getprop(body, &1), &2))

        # A link to an origin that is not the API's is recorded, never followed,
        # and ends the walk.
        spec = S.getprop(ctx, "spec")

        next_val =
          if is_binary(next_val) and spec != nil,
            do: resolve(next_val, S.getprop(spec, "url"), followed_from(ctx)),
            else: next_val

        {next_val, foreign_val} =
          if is_binary(next_val) and foreign?(ctx, next_val),
            do: {nil, next_val},
            else: {next_val, nil}

        # An unchanged cursor is no next one where no record came with it, or
        # where the link that was followed held it.
        spent = (empty or S.getprop(spec, "followed") == true) and same?(f, ctx, "cursor", cursor_val)
        cursor_val = if spent, do: nil, else: cursor_val

        # What the server states wins over what a cursor implies: a last page
        # normally carries both an end cursor and `hasNextPage: false`.
        given = Enum.any?([cursor_val, next_val, next_page, foreign_val], &(&1 != nil))

        has_more =
          if explicit_more == nil,
            do: given or (not empty and counts?(f, ctx, total_count)),
            else: explicit_more

        next_page = if has_more and not given, do: page_after(f, ctx), else: next_page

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

        if has_more, do: advance(f, ctx, paging)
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

  # What the answer holds at a path the model writes between backticks. The last
  # name can hold dots, as `@odata.nextLink` does.
  defp at(result, path) when is_binary(path) and path != "", do: beneath(result, String.replace(path, "`", ""))
  defp at(_, _), do: nil

  defp beneath(held, path) do
    val = S.getprop(held, path)

    case String.split(path, ".", parts: 2) do
      [name, rest] when val == nil -> beneath(S.getprop(held, name), rest)
      _ -> val
    end
  end

  # A link, a page number or a count is text or a number. A last page often holds
  # blank text where the others hold a cursor.
  defp mark(val) when is_number(val), do: val
  defp mark(val) when is_binary(val), do: if(String.trim(val) == "", do: nil, else: val)
  defp mark(_), do: nil

  # What stands for a next page. A scan that is over holds 0 there.
  defp onward(val) do
    one = mark(val)
    if Plain.wire_text(one) == "0", do: nil, else: one
  end

  # A whole number, or text of digits alone, else nil.
  defp whole(val) do
    text = Plain.wire_text(mark(val))
    if Regex.match?(~r/\A[0-9]{1,18}\z/, text), do: String.to_integer(text), else: nil
  end

  # What an answer says of a page after this one, else what was said before.
  defp flag(val, before), do: if(is_boolean(val), do: val, else: before)

  defp has?(node, name), do: S.ismap(node) and name in S.keysof(node)

  defp graphql?(point), do: "graphql" == S.getprop(point, "kind")

  # The link a value holds. HAL writes one as an object.
  defp link_of(val, mode) do
    if S.ismap(val) do
      ["href", "url", "uri"]
      |> Enum.map(&S.getprop(val, &1))
      |> Enum.find(&(is_binary(&1) and mark(&1) != nil))
    else
      next = onward(val)
      if link?(next, mode), do: next, else: nil
    end
  end

  # Text or a number, and an object or a list too where the body carries it.
  defp cursor(f, point, val) do
    node = S.isnode(val) and not S.isempty(val)
    if node and in_body?(point, param(f, point, "cursor")), do: val, else: onward(val)
  end

  # Whether a number in `next` is that of a page: the route takes one, and no
  # cursor.
  defp by_number?(f, point) do
    S.getprop(F.opts(f), "next") != "cursor" and declares?(point, param(f, point, "nextPage")) and
      not declares?(point, param(f, point, "cursor"))
  end

  # What a route calls a part: an option's name for it, else the model's.
  defp param(f, point, part) do
    opts = F.opts(f)

    if part == "cursor" and graphql?(point) do
      por(S.getprop(opts, "afterVar"), "after")
    else
      kind = if part == "nextPage", do: "page", else: part
      named = S.getprop(S.getprop(form(point), "param"), kind)
      por(S.getprop(opts, kind <> "Param"), por(named, kind))
    end
  end

  defp start_page(f, point) do
    start = S.getprop(F.opts(f), "startPage")
    start = if start == nil, do: S.getprop(form(point), "start"), else: start
    if start == nil, do: 1, else: start
  end

  # The number that asks for the first page, where the route declares one or an
  # option does. Else none, as a server may refuse what it does not declare.
  defp first(f, point) do
    declares = &declares?(point, param(f, point, &1))
    cursor = S.getprop(form(point), "cursor") != nil or declares.("cursor")
    set = Enum.any?(["pageParam", "startPage"], &(S.getprop(F.opts(f), &1) != nil))
    if declares.("nextPage") or (set and not cursor), do: start_page(f, point), else: nil
  end

  # The parts a route can be asked with, best first. A link holds its own
  # request, and a server may ignore a name that its route does not declare.
  defp order(f, point) do
    known = &(&1 == "next" or declares?(point, param(f, point, &1)))

    if graphql?(point),
      do: Enum.filter(["cursor"], known),
      else: Enum.filter(@parts, known) ++ Enum.reject(@parts, known)
  end

  # The walk goes on with the first part that asks for something new, else with
  # the cursor of a scroll. A part that comes before it leaves the record.
  defp advance(f, ctx, paging) do
    point = S.getprop(ctx, "point")
    order = order(f, point)
    given = Enum.filter(order, &(S.getprop(paging, &1) != nil))

    part =
      Enum.find(given, &(not same?(f, ctx, &1, S.getprop(paging, &1)))) ||
        Enum.find(given, &(&1 == "cursor" and declares?(point, param(f, point, &1))))

    S.setprop(paging, "hasMore", part != nil)

    if part == nil,
      do: S.setprop(paging, "unreachable", true),
      else: order |> Enum.take_while(&(&1 != part)) |> Enum.each(&S.setprop(paging, &1, nil))
  end

  # Whether a part holds what the request just answered was asked for with.
  defp same?(f, ctx, "next", val) when is_binary(val), do: repeats?(f, ctx, val)

  defp same?(f, ctx, part, val) do
    was = asked(f, ctx, part)
    was != nil and val != nil and cursor_text(was) == cursor_text(val)
  end

  # A cursor's text, whatever the order of the names in one that is a map.
  defp cursor_text(val), do: if(S.isnode(val), do: S.stringify(val), else: Plain.wire_text(val))

  defp asked(f, ctx, part) do
    spec = S.getprop(ctx, "spec")
    point = S.getprop(ctx, "point")
    name = param(f, point, part)
    body = S.getprop(spec, "body")

    cond do
      graphql?(point) -> S.getprop(S.getprop(body, "variables"), name)
      S.ismap(body) and in_body?(point, name) -> S.getprop(body, name)
      true -> S.getprop(S.getprop(spec, "query"), name)
    end
  end

  # The page after the one asked for, on a route that takes a page number.
  defp page_after(f, ctx) do
    point = S.getprop(ctx, "point")
    takes = not graphql?(point) and declares?(point, param(f, point, "nextPage"))
    page = if takes, do: num(asked(f, ctx, "nextPage")), else: nil
    if page == nil, do: nil, else: page + 1
  end

  # Whether the counts in an answer leave a page after this one: the number of
  # pages, else a page's size and the total.
  defp counts?(f, ctx, total) do
    result = S.getprop(ctx, "result")
    body = S.getprop(result, "body")
    point = S.getprop(ctx, "point")
    parts = form(point)
    page = page_after(f, ctx)

    said =
      Enum.any?(["cursor", "next", "more"], &(S.getprop(parts, &1) != nil)) or
        Enum.any?(["link", "x-next-page"], &(F.header_get(S.getprop(result, "headers"), &1) != nil)) or
        Enum.any?(@places, &has?(body, &1))

    if page == nil or said do
      false
    else
      count = fn part, names ->
        path = S.getprop(parts, part)
        vals = if path == nil, do: Enum.map(names, &S.getprop(body, &1)), else: [at(result, path)]
        Enum.find_value(vals, &whole/1)
      end

      asked = page - start_page(f, point)
      pages = count.("pages", @pages)
      size = count.("size", @sizes) || 0
      if pages == nil, do: 0 < size and asked * size < (total || 0), else: asked < pages
    end
  end

  # The origin of the operation's own base, on a request that followed a link.
  defp followed_from(ctx), do: S.getpath(S.getprop(ctx, "out"), "paging.origin")

  # Whether following a link would send the request just answered once more.
  # One that names no origin is on the base's own.
  defp repeats?(f, ctx, link) do
    spec = S.getprop(ctx, "spec")
    point = S.getprop(ctx, "point")
    url = S.getprop(spec, "url")
    home = H.str_or(followed_from(ctx), Origin.origin_of(url))
    is_binary(url) and url != "" and own(f, spec, point, url, home) == own(f, spec, point, link, home)
  end

  # A URL's origin, else `home`, its path and the pairs of its query in order,
  # without the credential and with the page size a followed link is given.
  defp own(f, spec, point, text, home) do
    {path, query} = split(text)
    name = param(f, point, "limit")
    limit = S.getprop(F.opts(f), "limit")
    sized = limit == nil or List.keymember?(query, name, 0)
    query = if sized, do: query, else: [{name, Plain.wire_text(limit)} | query]
    auth = opt_list(S.getprop(spec, "authquery"), [])
    pairs = query |> Enum.reject(fn {key, _} -> key in auth end) |> Enum.sort()
    {H.str_or(Origin.origin_of(text), home), String.trim_leading(path, "/"), pairs}
  end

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
      Enum.any?(["args.query", "graphql.vars"], fn at ->
        Enum.any?(opt_list(S.getpath(point, at), []), fn arg ->
          name in [S.getprop(arg, "name"), S.getprop(arg, "orig")]
        end)
      end)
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

  # Under the `next` option's default, a URL or an absolute path is a link and
  # anything else a cursor; `cursor` and `url` pin the reading.
  defp link?(next, "url") when is_binary(next), do: true
  defp link?(next, "cursor") when is_binary(next), do: false

  defp link?(next, _) when is_binary(next),
    do: Regex.match?(@origin_re, next) or String.starts_with?(next, "/")

  defp link?(_, _), do: false

  defp foreign?(ctx, link), do: origin_of(link) != "" and not Origin.api_origin?(ctx, link)

  defp origin_of(text) when is_binary(text) do
    case Regex.run(@origin_re, text) do
      [origin] -> origin
      _ -> ""
    end
  end

  defp origin_of(_), do: ""

  @holder "http://placeholder.invalid"

  # RFC 3986 reference resolution against the URL of the request that
  # returned the link. A link on the operation's own origin, which a followed
  # request passes as `home`, comes back as its path and query, any other
  # whole; an absolute link is left as the server wrote it.
  defp resolve(link, url, home) when is_binary(url) and url != "" do
    if Regex.match?(~r/^[a-z][a-z0-9+.-]*:/i, link) do
      link
    else
      bare = origin_of(url) == ""
      from = if bare, do: @holder <> if(String.starts_with?(url, "/"), do: "", else: "/") <> url, else: url
      base = URI.parse(from)
      out = %{URI.merge(base, link) | fragment: nil}

      own =
        if bare or home in [nil, ""],
          do: {out.scheme, out.host, out.port} == {base.scheme, base.host, base.port},
          else: Origin.origin_of(URI.to_string(out)) == home

      if own,
        do: (out.path || "/") <> if(out.query == nil, do: "", else: "?" <> out.query),
        else: URI.to_string(out)
    end
  rescue
    _ -> link
  end

  defp resolve(link, _, _), do: link

  # A URL's path as it is written, and the pairs of its query decoded.
  defp split(url) do
    link = url |> String.slice(String.length(origin_of(url))..-1//1) |> String.split("#", parts: 2) |> hd()
    [path | rest] = String.split(link, "?", parts: 2)

    pairs =
      for pair <- String.split(List.first(rest) || "", "&"), pair != "" do
        [key | val] = String.split(pair, "=", parts: 2)
        {unescape(key), unescape(List.first(val) || "")}
      end

    {path, pairs}
  end

  # The request goes to the link's path and query, on its base's origin unless
  # the link names another of the API's. A name that the link repeats holds a
  # list.
  defp follow(spec, next) do
    {path, pairs} = split(next)
    query = S.jm([])

    for {key, named} <- Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1)) do
      S.setprop(query, key, if(match?([_], named), do: hd(named), else: S.jt(named)))
    end

    old = S.getprop(spec, "query")

    for {_, key} <- H.entries(S.getprop(spec, "authquery")) do
      S.setprop(query, key, S.getprop(old, key))
    end

    base = S.getprop(spec, "base")
    other = Origin.origin_of(next)
    S.setprop(spec, "base", if(other in ["", Origin.origin_of(base)], do: origin_of(base), else: other))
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
    if S.islist(v), do: H.elements(v), else: default
  end
end
