# ProjectName SDK utility: media

defmodule ProjectName.Media do
  alias Voxgig.Struct, as: S
  alias ProjectName.Helpers, as: H
  alias ProjectName.{Context, Transfer, Utility}

  # The media types a point declares: `response` (the model's `rs`) for the
  # Accept header, and `body` (the model's `rb`) for the request body.

  # The data key holding a raw request body. Like `$action`, it can never be
  # a declared argument name.
  @raw_body "$body"

  # A body's text as the JSON parser takes it, without a byte-order mark at its
  # start.
  @spec json_text(binary()) :: binary()
  def json_text(<<0xFEFF::utf8, text::binary>>), do: text
  def json_text(text), do: text

  # Gives an answer the text its transport has read, and the value of it.
  @spec set_text(Utility.vmap(), binary(), term()) :: Utility.vmap()
  def set_text(res, text, value) do
    taken = :atomics.new(1, [])

    json = fn ->
      :atomics.put(taken, 1, 1)
      value
    end

    S.setprop(res, "json", json)
    S.setprop(res, "body", text)
    S.setprop(res, "read$", {text, json, taken})
  end

  # Whether a reading of the answer's text would give what its json is to give.
  # One who took that value may have changed it, so not once it is taken.
  @spec unread_text?(term()) :: boolean()
  def unread_text?(res) do
    case S.getprop(res, "read$") do
      {text, json, taken} ->
        S.getprop(res, "body") == text and S.getprop(res, "json") == json and
          :atomics.get(taken, 1) == 0

      _ ->
        false
    end
  end

  @spec json_media?(term()) :: boolean()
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
  @spec text_media?(term()) :: boolean()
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
  @spec binary_response?(Utility.vmap() | nil, term()) :: boolean()
  def binary_response?(point, type) do
    S.getprop(S.getprop(point, "response"), "binary") == true or not text_media?(type)
  end

  # A server's event stream: text, and no record. A 204 or a 304 has no body.
  @spec event_stream?(term(), term()) :: boolean()
  def event_stream?(status, headers) do
    is_integer(status) and status < 400 and status not in [204, 304] and
      Transfer.essence(Transfer.header(headers, "content-type")) == "text/event-stream"
  end

  # Every response type a point declares, in model order.
  @spec declared_media(Utility.vmap() | nil) :: [binary()]
  def declared_media(point) do
    res = S.getprop(point, "response")
    alts = S.getprop(res, "alternatives")
    n = if S.islist(alts), do: S.size(alts), else: 0
    others = if n == 0, do: [], else: Enum.map(0..(n - 1), &S.getprop(S.getelem(alts, &1), "media"))
    Enum.filter([S.getprop(res, "media") | others], &(is_binary(&1) and &1 != ""))
  end

  # The declared type a call names with ctrl.accept, in its declared spelling.
  @spec chosen_media(Utility.vmap() | nil, binary()) :: binary() | nil
  def chosen_media(point, accept) do
    want = String.downcase(String.trim(to_string(accept)))
    Enum.find(declared_media(point), &(String.downcase(&1) == want))
  end

  # A call's accept names one declared response type, and wins over the
  # client's; an undeclared one is the call's error.
  def choose_accept(ctx, point, spec) do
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
  @spec accept_of(Utility.vmap() | nil) :: binary() | nil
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

  @spec raw_request?(Utility.vmap() | nil) :: boolean()
  def raw_request?(point), do: S.getprop(S.getprop(point, "body"), "kind") == "raw"
  @spec json_request?(Utility.vmap() | nil) :: boolean()
  def json_request?(point), do: S.getprop(S.getprop(point, "body"), "kind") == "json"

  defp media_header?(headers, name) do
    Enum.any?(H.entries(headers), fn {k, _} -> is_binary(k) and String.downcase(k) == name end)
  end

  # A caller's accept wins. A declared request type replaces each JSON
  # content-type, the SDK default, and leaves any other the caller set.
  @spec media_headers(Utility.vmap() | nil, Utility.vmap()) :: Utility.vmap()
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
  @spec raw_body(term()) :: term()
  def raw_body(reqdata), do: if(S.ismap(reqdata), do: S.getprop(reqdata, @raw_body), else: nil)

  @spec raw_body_key() :: binary()
  def raw_body_key, do: @raw_body
end
