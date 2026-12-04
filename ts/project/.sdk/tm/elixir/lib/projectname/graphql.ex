# ProjectName SDK utility: graphql

defmodule ProjectName.Graphql do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Utility}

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
  @spec graphql_error_code(term()) :: binary()
  def graphql_error_code(gqlerr) do
    ext = S.getprop(gqlerr, "extensions")

    code = H.strv(S.getprop(ext, "code"))
    code = if code == "", do: H.strv(S.getprop(ext, "type")), else: code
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
  @spec graphql_body_impl(Utility.vmap()) :: Utility.vmap() | nil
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
            name = H.strv(S.getprop(spec, "name"))
            from = H.strv(S.getprop(spec, "from"))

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
  @spec graphql_errors_impl(Utility.vmap()) :: boolean()
  def graphql_errors_impl(ctx) do
    result = S.getprop(ctx, "result")
    point = S.getprop(ctx, "point")

    errors = if result == nil, do: nil, else: S.getprop(S.getprop(result, "body"), "errors")

    count = if S.islist(errors), do: S.size(errors), else: 0

    if result == nil or S.getprop(point, "kind") != "graphql" or count == 0 do
      false
    else
      first = S.getelem(errors, 0)
      msg = H.strv(S.getprop(first, "message"))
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
end
