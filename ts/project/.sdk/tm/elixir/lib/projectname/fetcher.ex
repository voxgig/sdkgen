# ProjectName SDK utility: fetcher

defmodule ProjectName.Fetcher do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Media, Origin, Plain, ResultBody, Transfer, Utility}
  alias ProjectName.Option, as: O

  @default_user_agent "PROJECTUSERAGENT"

  @spec fetcher_impl(Utility.vmap(), binary(), Utility.vmap()) :: Utility.pair(term())
  def fetcher_impl(ctx, fullurl, fetchdef) do
    case Origin.bare_checked(ctx, fullurl, fetchdef) do
      {nil, refused} -> {nil, refused}
      {checked, _} -> fetch(ctx, fullurl, checked)
    end
  end

  defp fetch(ctx, fullurl, fetchdef) do
    client = S.getprop(ctx, "client")
    mode = S.getprop(client, "mode")

    if mode != "live" do
      {nil,
       Context.make_error(ctx, "fetch_mode_block",
         "Request blocked by mode: \"" <> to_string(mode) <> "\" (URL was: \"" <> fullurl <> "\")")}
    else
      if O.feature_option(ctx, "test", "active") == true do
        {nil,
         Context.make_error(ctx, "fetch_test_block",
           "Request blocked as test feature is active (URL was: \"" <> fullurl <> "\")")}
      else
        sys_fetch = O.option(ctx, O.entry("system.fetch"))

        # A request that moves a file asks any fetch not to follow, and the
        # hop rule below decides each redirect, unless the caller set one.
        # Asked in a copy: a retry sends the same definition again.
        governed = governed?(ctx, fetchdef)
        follows = S.getprop(fetchdef, "redirect") in [nil, "follow"]
        fetchdef = if governed, do: unfollowed(fetchdef), else: fetchdef

        cond do
          sys_fetch == nil ->
            case tls_trust(ctx) do
              {:error, msg} ->
                {nil, Context.make_error(ctx, "fetch_tls", msg)}

              trust ->
                send = fn u, d ->
                  held = if trust != nil and Origin.trust_holds?(ctx, u, fullurl, d), do: trust
                  checked(ctx, d, fn -> default_http_fetch(ctx, u, d, held) end)
                end

                getonly_refusal(ctx, fullurl, fetchdef) || method_refusal(ctx, fetchdef) || body_refusal(ctx, fetchdef) ||
                  follow_redirects(ctx, fullurl, fetchdef, 0, send, governed, follows, false)
            end

          S.isfunc(sys_fetch) ->
            send = fn u, d -> checked(ctx, d, fn -> Transfer.timed_supplied(ctx, sys_fetch, u, d) end) end
            if governed, do: follow_redirects(ctx, fullurl, fetchdef, 0, send, true, follows, false), else: send.(fullurl, fetchdef)

          true ->
            {nil, Context.make_error(ctx, "fetch_invalid", O.path("system.fetch") <> " is not a valid function")}
        end
      end
    end
  end

  # Every attempt and every hop: a file can have grown since the last one.
  defp checked(ctx, fetchdef, send) do
    case Transfer.check_empty(ctx, fetchdef) do
      nil -> send.()
      failure -> {nil, failure}
    end
  end

  # A request that moves a file: a transfer's, or one whose body carries one.
  defp governed?(ctx, fetchdef),
    do: ProjectName.Transfer.of(ctx, fetchdef) != nil or map_size(S.getprop(ctx, "sources") || %{}) > 0

  defp unfollowed(fetchdef) do
    asked = S.jm([])
    Enum.each(H.entries(fetchdef), fn {key, value} -> S.setprop(asked, key, value) end)
    S.setprop(asked, "redirect", "manual")
    asked
  end

  # The methods :httpc sends. It fails on any other without naming it.
  @methods ~w(GET HEAD POST PUT PATCH DELETE OPTIONS TRACE)

  defp method_refusal(ctx, fetchdef) do
    method = String.upcase(to_string(S.getprop(fetchdef, "method") || "GET"))

    if method not in @methods do
      {nil,
       Context.make_error(ctx, "fetch_invalid",
         "Erlang's HTTP client cannot send " <> method <> ": set " <> O.path("system.fetch") <> " to one that can")}
    end
  end

  # The guard's refusal of a request the secrets feature's providers send, or nil.
  @spec getonly_error(Utility.vmap(), binary(), binary()) :: Utility.sdk_error() | nil
  def getonly_error(ctx, method, url) do
    case getonly_refusal(ctx, url, S.jm(["method", method])) do
      {nil, err} -> err
      nil -> nil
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

  # The body goes out as text or in pieces; anything else is a supplied
  # transport's to send.
  defp body_refusal(ctx, fetchdef) do
    body = S.getprop(fetchdef, "body")

    if body != nil and not is_binary(body) and not is_list(body) and not Plain.chunks?(body),
      do: {nil, Context.make_error(ctx, "request_body_encode", Plain.refusal_of(body))}
  end

  @redirect_status [300, 301, 302, 303, 307, 308]
  @redirect_max 5
  @credential_headers ~w(authorization cookie proxy-authorization)

  # :httpc follows a redirect with every header but authorization and cookie,
  # and sends a POST's body on to wherever a 307 points. Followed here
  # instead, where :httpc followed: each hop passes the GET-only guard; past
  # @redirect_max hops, or where a body would go to another origin, the 3xx
  # is the answer.
  defp follow_redirects(ctx, url, fetchdef, hops, send, governed, follows, left) do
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
      nil -> {if(hops > 0, do: answered_by(res, url), else: res), err}
      {:refused, refusal} -> {nil, refusal}
      {next, nextdef} ->
        left = left or leaves_api?(ctx, url, next)

        getonly_refusal(ctx, next, nextdef) ||
          case resign(ctx, left, next, nextdef) do
            {nil, refused} -> {nil, refused}
            {signed, _} -> follow_redirects(ctx, next, signed, hops + 1, send, governed, follows, left)
          end
    end
  end

  # An answer after a hop names the URL that gave it, where the fetch did not.
  defp answered_by(res, url) do
    if S.ismap(res) and H.strv(S.getprop(res, "url")) == "",
      do: S.setprop(H.without(res, "url"), "url", url),
      else: res
  end

  # A credential crosses origins only between two of the API's own.
  defp leaves_api?(ctx, url, next) do
    not Transfer.same_origin?(url, next) and
      not (Origin.api_origin?(ctx, url) and Origin.api_origin?(ctx, next))
  end

  # A signature covers one request, so a hop is signed afresh while the chain
  # stays on the API's origins; once it has left them, no hop is signed, and a
  # bare request never is.
  defp resign(ctx, left, next, nextdef) do
    signer = S.getprop(S.getprop(ctx, "client"), "_signer")

    if not left and not Origin.bare?(nextdef) and S.isfunc(signer),
      do: signer.(ctx, next, nextdef),
      else: {nextdef, nil}
  end

  # An answer that shows its fetch followed a redirect: marked so, or from
  # another origin than the one asked.
  defp followed_itself?(url, res) do
    final = H.strv(S.getprop(res, "url"))
    S.getprop(res, "redirected") == true or (final not in ["", url] and not Transfer.same_origin?(final, url))
  end

  # The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted as
  # the authority. Empty is unset: nil for neither.
  defp tls_trust(ctx) do
    text = fn key ->
      case O.option(ctx, O.entry("tls." <> key)) do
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
        {:error, O.path("tls.fingerprint") <> " is not a SHA-256 fingerprint of 64 hex digits"}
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
        {:error, O.path("tls.ca") <> " holds no PEM certificate"}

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
                  else: {:error, "the server's certificate is not the one " <> O.path("tls.fingerprint") <> " names"}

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
        if not Transfer.same_origin?(url, next), do: ProjectName.Transfer.register_capability(ctx, next)
        leaves = leaves_api?(ctx, url, next)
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
                  (leaves and credential?(ctx, name, value))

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
      cross = not Transfer.same_origin?(url, next)
      leaves = leaves_api?(ctx, url, next)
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
              (leaves and credential?(ctx, name, value))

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

  # What another origin is not sent: the names every client drops, and
  # whatever the SDK holds as a secret, by its name or by its value.
  defp credential?(ctx, name, value) do
    String.downcase(to_string(name)) in @credential_headers or
      Utility.clean_secret(ctx, name, Plain.header_text(name, value)) == true
  end

  # The one way to send a request to another origin: bare, with the headers
  # given and nothing of the client's. A credential among them is the link's
  # own, sent as stated and masked for its call.
  @spec bare_request(Utility.vmap(), binary(), Utility.vmap() | nil) :: Utility.pair(term())
  def bare_request(ctx, url, given \\ nil) do
    headers = S.jm([])

    Enum.each(H.entries(Plain.named(H.get_ctx_prop(given, "headers"))), fn {name, value} ->
      text = if value == nil, do: "null", else: Plain.header_text(name, value)
      if credential?(ctx, name, text), do: add_stated(ctx, text)
      S.setprop(headers, String.downcase(name, :ascii), text)
    end)

    method = given |> H.get_ctx_prop("method") |> to_string() |> H.str_or("GET") |> String.upcase(:ascii)
    fetchdef = S.jm(["method", method, "headers", headers, "credentials", "omit"])

    for key <- ["body", "reopen", "signal", "transfer"], (value = H.get_ctx_prop(given, key)) != nil,
        do: S.setprop(fetchdef, key, value)

    # A wrapper that rebuilds the definition finds the record on the call.
    record = S.getprop(Origin.mark_bare(url, fetchdef), "bare")
    out = S.getprop(ctx, "out")
    S.setprop(out, "bare", Origin.bare_calls(ctx) ++ [record])

    try do
      Utility.fetcher(ctx, url, fetchdef)
    after
      S.setprop(out, "bare", List.delete(Origin.bare_calls(ctx), record))
    end
  end

  # The whole value, and the token after a scheme word.
  defp add_stated(ctx, value) do
    Utility.clean_add_call(ctx, value)

    case Regex.run(~r/\A[A-Za-z][\w.+-]*\s+(\S+)\z/, String.trim(value)) do
      [_, token] -> Utility.clean_add_call(ctx, token)
      nil -> :ok
    end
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
      {:error, msg} ->
        {nil, msg}

      {:ok, ssl} ->
        {res, err} = send_once(ctx, fullurl, fetchdef, ssl, httpc_profile(trust))
        {answered_by(res, fullurl), err}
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

    # :httpc refuses a POST or a PATCH without a body, so a write's is then empty.
    body =
      case S.getprop(fetchdef, "body") do
        nil when method in [:post, :put, :patch] -> ""
        given -> given
      end

    headers_node = H.or_(S.getprop(fetchdef, "headers"), S.jm([]))

    bare = Origin.bare?(fetchdef)

    has_ua =
      Enum.any?(H.entries(headers_node), fn {k, _v} -> String.downcase(to_string(k)) == "user-agent" end)

    streamed = body != nil and not is_binary(body) and Enumerable.impl_for(body) != nil
    with_body = method in [:post, :put, :patch, :delete] and (is_binary(body) or streamed)
    content_type? = fn {k, _v} -> String.downcase(to_string(k)) == "content-type" end

    # :httpc takes a body's content type beside the headers, not among them, and
    # leaves an empty one out where the body is empty too. Any other body needs
    # one: a bare request's, which states none, is bytes.
    ctype =
      case Enum.find(H.entries(headers_node), content_type?) do
        {k, v} -> Plain.header_text(k, v)
        nil when body == "" -> ""
        nil -> if bare, do: "application/octet-stream", else: "application/json"
      end

    pairs =
      if with_body,
        do: Enum.reject(H.entries(headers_node), content_type?),
        else: H.entries(headers_node)

    hlist0 =
      for {k, v} <- pairs, v != nil do
        {String.to_charlist(to_string(k)), String.to_charlist(Plain.header_text(k, v))}
      end

    hlist =
      if has_ua or bare, do: hlist0, else: [{~c"User-Agent", String.to_charlist(@default_user_agent)} | hlist0]

    # The default User-Agent is recorded with the headers the request sent.
    if not has_ua and not bare, do: S.setprop(headers_node, "user-agent", @default_user_agent)

    url = String.to_charlist(fullurl)
    # Why this exchange cannot end well: another attempt has its own.
    failure = S.jm([])
    transferring = ProjectName.Transfer.of(ctx, fetchdef) != nil
    clock = if transferring, do: new_clock(ctx), else: nil
    sized = Enum.any?(pairs, fn {k, _} -> String.downcase(to_string(k)) == "content-length" end)

    {fed, feeder} = if with_body and streamed, do: body_feed(body, failure, sized, clock), else: {nil, nil}

    request =
      cond do
        not with_body -> {url, hlist}
        streamed -> {url, if(sized, do: hlist, else: chunked(hlist)), String.to_charlist(ctype), fed}
        true -> {url, hlist, String.to_charlist(ctype), body}
      end

    transfer = S.getprop(fetchdef, "transfer")
    reading = S.ismap(transfer) and S.getprop(transfer, "direction") == "read" and method == :get

    # A bound in milliseconds, for a caller beneath the timeout feature.
    bound = S.getprop(fetchdef, "timeout")

    # A 3xx rides back as a normal response: follow_redirects decides the
    # next request, and a `redirect: "manual"` annotation (set by the station
    # feature when a hosts egress policy is active) makes the 3xx the answer.
    httpopts =
      [autoredirect: false] ++
        if(is_number(bound) and bound > 0, do: [timeout: trunc(bound)], else: []) ++
        if(ssl == nil, do: [], else: [ssl: ssl])

    # A caller's signal ends a file's exchange in flight, and no other.
    signalled = if streamed or reading or transferring, do: fetchdef, else: S.jm([])

    try do
      exchange(ctx, method, request, signalled, failure, reading, httpopts, profile, clock)
    after
      release_feed(feeder)
    end
  end

  # An answer that :httpc gave whole, as it does any but a 200 or a 206.
  defp answered(status, resp_headers, resp_body) do
    rh = header_node(resp_headers)
    raw_body = if is_binary(resp_body), do: resp_body, else: to_string(resp_body)

    case decode_body(raw_body, S.getprop(rh, "content-encoding")) do
      {:ok, body} -> {answer(status, rh, body, false), nil}
      {:error, message} -> {nil, message}
    end
  end

  # A 200 or a 206 that hands no body over: read whole, or, where it is text,
  # no further than its bound.
  defp read_answer(ctx, status, rh, body, cancel) do
    encoding = S.getprop(rh, "content-encoding")
    most = ResultBody.text_bound(ctx, status, rh)
    if most == 0, do: cancel.()

    read =
      case most do
        0 -> {:ok, ""}
        nil -> body |> Enum.to_list() |> IO.iodata_to_binary() |> decode_body(encoding)
        _ -> body_start(body, encoding, most)
      end

    case read do
      {:ok, bytes} -> {answer(status, rh, bytes, most != nil and byte_size(bytes) >= most), nil}
      {:error, message} -> {nil, message}
    end
  rescue
    # As one that failed before its headers came: the reason alone.
    e in ProjectName.Error -> {nil, if(e.code == "fetch_transport", do: e.msg, else: e)}
  end

  # A text cut short is refused by its length, and never JSON.
  defp answer(status, rh, body, cut) do
    text = Media.json_text(body)

    {json_body, unreadable} =
      if not cut and String.trim(text) != "" do
        case safe_json(text) do
          {:ok, v} -> {v, false}
          _ -> {nil, true}
        end
      else
        {nil, false}
      end

    shown = lossy_text(body)

    res =
      S.jm([
        "status", status,
        "statusText", if(status < 400, do: "OK", else: "Error"),
        "headers", rh,
        "json", fn -> json_body end,
        "body", shown,
        "bytes", fn -> body end,
        "unreadable", unreadable
      ])

    # Bytes that are no text were read as they came, not as they are shown.
    if cut or unreadable or shown != body, do: res, else: Media.set_text(res, shown, json_body)
  end

  defp header_node(resp_headers) do
    Enum.reduce(resp_headers, S.jm([]), fn {k, v}, acc ->
      S.setprop(acc, String.downcase(to_string(k)), to_string(v))
    end)
  end

  @poll_ms 50

  # How long an exchange waits for its body to be let go: a read that blocks
  # for longer holds the process that reads, and no call.
  @release_ms 500

  # A streamed body as :httpc reads it, one piece per call, from a process
  # that holds its reduction. What a source raises cannot stop :httpc from
  # there, so it is recorded for the exchange to cancel on; a body the
  # request did not finish is halted there when the exchange ends
  # (release_feed), which releases the source. An unsized body is chunked
  # here: :httpc's own way ends one that broke off as it ends a whole one,
  # and the far end would keep the part it has.
  #
  # :httpc starts a request again by itself where the connection it kept has
  # gone. A body that is part read would go on from there, so it goes once.
  defp body_feed(body, failure, sized, clock) do
    {:ok, feeder} = Agent.start(fn -> {:start, body} end)
    given = :atomics.new(1, [])

    pull = fn ->
      case fed(feeder) do
        {:chunk, chunk} ->
          moved(clock)
          :atomics.put(given, 1, 1)
          {:ok, if(sized, do: chunk, else: chunk_of(chunk)), :go}

        {:failed, e} ->
          S.setprop(failure, "err", e)
          :eof

        :eof when not sized ->
          {:ok, "0\r\n\r\n", :done}

        _ ->
          :eof
      end
    end

    feed = fn
      :done ->
        :eof

      :go ->
        pull.()

      :start ->
        if :atomics.get(given, 1) == 0 do
          pull.()
        else
          S.setprop(failure, "err", "the connection closed with the body part sent")
          :eof
        end
    end

    {{feed, :start}, feeder}
  end

  defp chunked(hlist) do
    stated? = fn {k, _v} -> String.downcase(to_string(k)) == "transfer-encoding" end
    [{~c"transfer-encoding", ~c"chunked"} | Enum.reject(hlist, stated?)]
  end

  # A chunk of no bytes would end the body.
  defp chunk_of(chunk) do
    case IO.iodata_length(chunk) do
      0 -> ""
      size -> [Integer.to_string(size, 16), "\r\n", chunk, "\r\n"]
    end
  end

  # The feeder goes with its exchange, which :httpc may still be sending for.
  defp fed(feeder) do
    Agent.get_and_update(feeder, &feed_pull/1, :infinity)
  catch
    :exit, _ -> :halted
  end

  defp feed_pull(:done), do: {:eof, :done}
  defp feed_pull(:halted), do: {:halted, :halted}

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

        {:ok, :halted}

      _ ->
        {:ok, :halted}
    end

    try do
      Agent.get_and_update(feeder, halt, @release_ms)
      Agent.stop(feeder)
    catch
      # Its read blocks: what halts it waits there for the read to end.
      :exit, _ -> Agent.cast(feeder, fn _ -> exit(:normal) end)
    end

    :ok
  end

  # Asynchronous, so a failed source or a caller's signal can end it, and the
  # body of a 200 or a 206 is taken a chunk at a time.
  defp exchange(ctx, method, request, fetchdef, failure, reading, httpopts, profile, clock) do
    opts = [sync: false, body_format: :binary, stream: {:self, :once}]

    case :httpc.request(method, request, httpopts, opts, profile) do
      {:ok, ref} ->
        asked = {ref, profile, watch(ref, profile)}
        {res, _err} = out = await(ctx, asked, fetchdef, failure, reading, clock)
        if S.getprop(res, "stream") == nil, do: settled(asked)
        out

      {:error, reason} ->
        {nil, inspect(reason)}
    end
  end

  # Ends the request of a caller that dies on it: its handler would wait, the
  # connection open, for a next chunk that nobody asks for.
  defp watch(ref, profile) do
    caller = self()

    spawn(fn ->
      down = Process.monitor(caller)

      receive do
        {:DOWN, ^down, :process, _pid, _reason} -> :httpc.cancel_request(ref, profile)
        :settled -> :ok
      end
    end)
  end

  defp settled({_ref, _profile, watcher}), do: send(watcher, :settled)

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
  defp await(ctx, {ref, profile, _watcher} = asked, fetchdef, failure, reading, clock) do
    case await_answer(ctx, asked, fetchdef, failure, reading, clock) do
      {_res, _err} = out ->
        case S.getprop(failure, "err") do
          nil -> out
          err ->
            :httpc.cancel_request(ref, profile)
            {nil, err}
        end
    end
  end

  defp await_answer(ctx, {ref, profile, _watcher} = asked, fetchdef, failure, reading, clock) do
    receive do
      {:http, {^ref, :stream_start, headers, pid}} ->
        moved(clock)
        rh = header_node(headers)
        # :httpc streams a 200 or a 206 and says not which: a 206 alone
        # carries a content-range.
        status = if S.getprop(rh, "content-range") != nil, do: 206, else: 200
        body = answer_stream(ctx, asked, pid, fetchdef, clock)
        cancel = fn -> drop_request(asked, pid) end

        if reading do
          {S.jm([
             "status", status,
             "statusText", "OK",
             "headers", rh,
             "json", fn -> nil end,
             "stream", body,
             "cancel", cancel
           ]), nil}
        else
          read_answer(ctx, status, rh, body, cancel)
        end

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
            await_answer(ctx, asked, fetchdef, failure, reading, clock)
        end
    end
  end

  defp signalled?(fetchdef) do
    signal = S.getprop(fetchdef, "signal")
    is_function(signal, 0) and signal.() == true
  end

  @spec aborted(Utility.vmap()) :: Utility.sdk_error()
  def aborted(ctx), do: Context.make_error(ctx, "request_aborted", "request aborted by its signal")

  # The body's chunks as the caller takes them; halting early cancels the
  # request and releases the connection.
  defp answer_stream(ctx, asked, pid, fetchdef, clock) do
    Stream.resource(
      fn -> :open end,
      fn
        :done ->
          {:halt, :done}

        :open ->
          # Idle runs while a read is pending, not while the caller holds off.
          moved(clock)
          :httpc.stream_next(pid)
          next_chunk(ctx, asked, fetchdef, clock)
      end,
      fn
        :done -> settled(asked)
        :open -> drop_request(asked, pid)
      end
    )
  end

  # Ends a request that is not read on, and takes what its handler had sent
  # out of the caller's mailbox, where a server process would meet it.
  defp drop_request({ref, profile, _watcher} = asked, pid) do
    settled(asked)
    down = Process.monitor(pid)
    :httpc.cancel_request(ref, profile)

    receive do
      {:DOWN, ^down, :process, _pid, _reason} -> :ok
      {:http, {^ref, :stream_end, _headers}} -> :ok
    after
      1000 -> :ok
    end

    Process.demonitor(down, [:flush])
    drop_messages(ref)
  end

  defp drop_messages(ref) do
    receive do
      {:http, message} when elem(message, 0) == ref -> drop_messages(ref)
    after
      0 -> :ok
    end
  end

  defp next_chunk(ctx, {ref, profile, _watcher} = asked, fetchdef, clock) do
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
            next_chunk(ctx, asked, fetchdef, clock)
        end
    end
  end

  # :httpc decodes no Content-Encoding, and a server may compress its answer
  # whatever the request asked for. Deflate is zlib-wrapped,
  # or raw as some servers send it.
  defp decode_body("", _encoding), do: {:ok, ""}

  defp decode_body(body, encoding) do
    enc = coding(encoding)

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
      e -> not_valid(enc, e)
    end
  end

  defp coding(encoding), do: encoding |> to_string() |> String.trim() |> String.downcase()

  defp not_valid(enc, e), do: {:error, "response body is not valid " <> enc <> " data: " <> Exception.message(e)}

  # The start of a body, decoded as it arrives, to `most` bytes or just past.
  defp body_start(body, encoding, most) do
    enc = coding(encoding)

    if enc in ["gzip", "x-gzip", "deflate"] do
      inflated_start(body, enc, most)
    else
      {start, _size} =
        Enum.reduce_while(body, {[], 0}, fn chunk, {start, size} ->
          size = size + byte_size(chunk)
          {if(size < most, do: :cont, else: :halt), {[start, chunk], size}}
        end)

      {:ok, IO.iodata_to_binary(start)}
    end
  end

  # Two bytes tell the forms of deflate apart: what comes before is held.
  defp inflated_start(body, enc, most) do
    z = :zlib.open()

    try do
      {held, {start, size}} =
        Enum.reduce_while(body, {"", {[], 0}}, fn chunk, {held, got} ->
          data = if held == nil, do: chunk, else: held <> chunk

          if held != nil and byte_size(data) < 2 do
            {:cont, {data, got}}
          else
            if held != nil, do: inflate_init(z, enc, data)
            {_start, size} = got = inflate_on(z, data, got, most)
            {if(size < most, do: :cont, else: :halt), {nil, got}}
          end
        end)

      if held not in [nil, ""], do: :erlang.error(:data_error)
      if held == nil and size < most, do: :zlib.inflateEnd(z)
      {:ok, IO.iodata_to_binary(start)}
    rescue
      e in [ErlangError, MatchError] -> not_valid(enc, e)
    after
      :zlib.close(z)
    end
  end

  # :zlib gives out a little at a time, however much a piece holds.
  defp inflate_on(z, data, {start, size}, most) do
    {state, out} = :zlib.safeInflate(z, data)
    got = {[start, out], size + IO.iodata_length(out)}
    if state == :continue and elem(got, 1) < most, do: inflate_on(z, [], got, most), else: got
  end

  defp inflate_init(z, "deflate", <<cmf, flg, _::binary>>) do
    wrapped = rem(cmf, 16) == 8 and rem(cmf * 256 + flg, 31) == 0
    :zlib.inflateInit(z, if(wrapped, do: 15, else: -15), :cut)
  end

  defp inflate_init(z, _gzip, _data), do: :zlib.inflateInit(z, 31, :reset)

  # A body that is not valid UTF-8 is kept as text, with a replacement
  # character for each byte that does not decode: whatever reads the response
  # afterwards serialises it, and a serialiser raises on such a binary.
  @spec lossy_text(binary()) :: binary()
  def lossy_text(body) do
    if String.valid?(body), do: body, else: scrub(body, "")
  end

  defp scrub(<<char::utf8, rest::binary>>, text), do: scrub(rest, <<text::binary, char::utf8>>)
  defp scrub(<<_, rest::binary>>, text), do: scrub(rest, <<text::binary, 0xFFFD::utf8>>)
  defp scrub(<<>>, text), do: text

  # Parse a JSON string into struct nodes using the vendored struct's own
  # constructors (no third-party dep). Returns {:ok, node} | :error.
  def safe_json(str) do
    try do
      {:ok, ProjectName.Json.parse(str)}
    rescue
      _ -> :error
    end
  end
end
