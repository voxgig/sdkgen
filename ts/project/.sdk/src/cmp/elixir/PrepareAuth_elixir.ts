
import {
  Content,
  File,
  Folder,
  cmp,
  fact,
} from '@voxgig/sdkgen'

import { elixirApp } from './app_elixir'


import {
  KIT,
} from '@voxgig/apidef'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const basic = (authFact.basic && 'header' === authFact.in) ||
    fact(model.main[KIT], 'schemes').some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: elixirApp(model, target) }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(render({
        Name: model.const.Name,
        active: !authFact.suppressed,
        basic,
      }))
    })
  })
})


type AuthSpec = {
  Name: string
  active: boolean
  basic: boolean
}


function render(spec: AuthSpec): string {
  const head = `# ${spec.Name} SDK utility: prepare_auth
#
# WHERE THE CREDENTIAL GOES IS A FACT ABOUT THE API, so this module is
# GENERATED from the model rather than copied from tm/. Do not edit by hand.
#
# Each scheme of the client's set is placed as its own entry says: a header,
# the query or the cookie, under its declared name. A set of one scheme takes
# the client's auth.name and auth.prefix options, beneath which make_options
# sets the scheme's own.
#
# Extracted from ${spec.Name}.Utility, which still owns the registration
# (\`{"prepare_auth", &PrepareAuth.prepare_auth_impl/1}\`) and the
# \`prepare_auth/1\` dispatch wrapper every caller goes through. A feature that
# overrides the utility slot overrides this, exactly as before.

defmodule ${spec.Name}.PrepareAuth do
  alias Voxgig.Struct, as: S
  alias ${spec.Name}.Context
`

  if (!spec.active) {
    return head + `
  # This SDK is configured with authentication off, so there is no
  # credential to place. The function stays in the pipeline because
  # make_spec calls it unconditionally and Utility registers it
  # unconditionally.
  @spec prepare_auth_impl(${spec.Name}.Utility.vmap()) :: ${spec.Name}.Utility.pair(${spec.Name}.Utility.vmap())
  def prepare_auth_impl(ctx) do
    spec = S.getprop(ctx, "spec")

    if spec == nil do
      {nil, Context.make_error(ctx, "auth_no_spec", "Expected context spec property to be defined.")}
    else
      {spec, nil}
    end
  end
end
`
  }

  return head + `  alias ${spec.Name}.Option, as: O
  alias ${spec.Name}.PrepareHeaders, as: P

  @cookie_header "cookie"

  @spec prepare_auth_impl(${spec.Name}.Utility.vmap()) :: ${spec.Name}.Utility.pair(${spec.Name}.Utility.vmap())
  def prepare_auth_impl(ctx) do
    spec = S.getprop(ctx, "spec")

    if spec == nil do
      {nil, Context.make_error(ctx, "auth_no_spec", "Expected context spec property to be defined.")}
    else
      set = O.declared_set(ctx)
      schemes = O.schemes(set)
      lone = length(schemes) == 1
      off = O.option(ctx, O.entry("auth.active")) == false
      own = P.own_headers(ctx)
      P.register_headers(ctx)

      # Every query parameter and cookie the API's first set and this set send
      # under is this step's, and what it does not send there goes: a credential
      # left under one would travel beside the set's.
      for {list, lone} <- [{P.first_schemes(ctx), false}, {schemes, lone}],
          scheme <- list,
          {where, declared, name, _prefix} = placement(ctx, scheme, lone),
          where != "header",
          at <- [declared, name],
          do: place(spec, where, at, nil)

      # A client with auth switched off sends no credential, and is marked
      # before its set is read.
      {marked, signed, sends, lacking, feature} =
        Enum.reduce(schemes, {off, false, [], [], nil}, fn scheme, {marked, signed, sends, lacking, feature} ->
          signs = S.getprop(scheme, "kind") == "hmac"
          # A call's own header under the scheme's name is its credential.
          owned = P.carries?(ctx, scheme, lone, own)

          cond do
            off ->
              {marked, signed, sends, if(owned, do: lacking, else: lacking ++ [scheme]), feature}

            # The hmac feature writes the signature on each attempt, after this step.
            signs and O.feature_option(ctx, "hmac", "active") == true ->
              {marked, true, sends, lacking, feature}

            owned ->
              {true, signed, sends, lacking, feature}

            signs ->
              {true, signed, sends, lacking ++ [scheme], feature || "hmac"}

            true ->
              {where, _declared, name, prefix} = placement(ctx, scheme, lone)

              case credential(ctx, scheme) do
                # A token is bought by the secrets feature where the caller holds none.
                "" ->
                  bought = if S.getprop(scheme, "feature") == "secrets", do: "secrets"
                  {true, signed, sends, lacking ++ [scheme], feature || bought}

                # A raw credential (empty prefix, e.g. an apiKey scheme) goes in
                # as-is; only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
                cred ->
                  value = if where == "header" and prefix != "", do: prefix <> " " <> cred, else: cred
                  {true, signed, sends ++ [{where, name, value}], lacking, feature}
              end
          end
        end)

      headers = S.getprop(spec, "headers")
      if signed or sends != [], do: P.drop_caller_headers(ctx, headers, own, lacking)
      # What the caller's own headers carry, read before the credentials go in.
      carried = Enum.map(S.keysof(headers), &String.downcase/1)
      Enum.each(sends, fn {where, name, value} -> place(spec, where, name, value) end)

      if marked, do: credential_mark(ctx, set, lacking, carried, feature)
      {spec, nil}
    end
  end

  # Where a scheme sends its credential, and under what name: {where,
  # declared, name, prefix}. A set of one scheme takes the client's auth.name
  # and auth.prefix options.
  defp placement(ctx, scheme, lone) do
    where = ${spec.Name}.Helpers.str_or(O.walk(scheme, "auth.in"), "header")
    declared = fold(where, text(O.walk(scheme, "auth.name")))
    asked = if lone, do: O.option(ctx, O.entry("auth.name"))
    prefix = if lone, do: O.option(ctx, O.entry("auth.prefix")), else: O.walk(scheme, "auth.prefix")
    name = if is_binary(asked) and asked != "", do: fold(where, asked), else: declared
    {where, declared, name, text(prefix)}
  end

  defp fold("header", name), do: String.downcase(name)
  defp fold(_where, name), do: name

  # Sets the credential under a name, or with none removes it.
  defp place(spec, "query", name, nil), do: S.delprop(S.getprop(spec, "query"), name)
  defp place(spec, "query", name, value), do: S.setprop(S.getprop(spec, "query"), name, value)

  # A cookie has no header of its own: its pair sits in the cookie header.
  defp place(spec, "cookie", name, value) do
    headers = S.getprop(spec, "headers")
    existing = S.getprop(headers, @cookie_header)

    kept =
      if is_binary(existing) and existing != "",
        do: ${spec.Name}.Utility.cookie_keep(existing, [name]),
        else: []

    kept = if value == nil, do: kept, else: kept ++ [name <> "=" <> value]

    if kept == [],
      do: S.delprop(headers, @cookie_header),
      else: S.setprop(headers, @cookie_header, Enum.join(kept, "; "))
  end

  defp place(spec, _where, name, value) do
    headers = S.getprop(spec, "headers")
    P.drop_headers(headers, [name])
    S.setprop(headers, name, value)
  end

  # What a scheme sends from its options. The secrets feature resolves at the
  # transport and places what it resolved there, so a value it held for an
  # earlier call is not read here.
  defp credential(ctx, scheme) do${spec.basic ? `
    # HTTP Basic joins the user and the password, base64-encoded. The password
    # may be empty (RFC 7617): Lob, for one, documents the key as the user with
    # a blank password (\`curl -u key:\`).
    if "basic" == S.getprop(scheme, "kind") do
      case text(O.slot_option(ctx, scheme, "user")) do
        "" ->
          ""

        user ->
          pass = text(O.slot_option(ctx, scheme, "pass"))
          b64 = Base.encode64(user <> ":" <> pass)
          # The joined, encoded pair is a wire form neither credential's own
          # registration covers.
          ${spec.Name}.Utility.clean_add(ctx, b64)
          b64
      end
    else
      text(O.slot_option(ctx, scheme))
    end` : `
    text(O.slot_option(ctx, scheme))`}
  end

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  # Whether the set's credential went onto this request, kept on the call's
  # context for the error a 401 or 403 becomes, with the feature it needed and
  # lacked. A scheme this step did not place counts as sent where the caller's
  # own header carries it, and with every one so carried there is no mark. None
  # where the secrets or station feature places the credential, later and
  # perhaps on another thread.
  defp credential_mark(ctx, set, lacking, carried, feature) do
    lone = length(O.schemes(set)) == 1
    missing = Enum.reject(lacking, &P.carries?(ctx, &1, lone, carried))

    cond do
      O.secrets_active?(ctx) ->
        nil

      missing == [] and lacking == [] ->
        S.setprop(S.getprop(ctx, "out"), "credential", S.jm(["sent", true]))

      missing == [] ->
        nil

      true ->
        ids = S.getprop(set, "option")
        ids = if S.islist(ids) and S.size(ids) > 0, do: Enum.map(0..(S.size(ids) - 1), &S.getelem(ids, &1)), else: []
        needs = Enum.map(ids, &O.path/1)

        theirs =
          for scheme <- missing,
              {_slot, id} <- ${spec.Name}.Helpers.entries(S.getprop(scheme, "slot")),
              do: O.path(id)

        unset = Enum.filter(needs, &(&1 in theirs and text(O.option_at(ctx, &1)) == ""))

        mark =
          S.jm([
            "sent", false,
            "off", O.option(ctx, O.entry("auth.active")) == false,
            "needs", S.jt(needs),
            "unset", S.jt(unset)
          ])

        if is_binary(feature), do: S.setprop(mark, "feature", feature)
        S.setprop(S.getprop(ctx, "out"), "credential", mark)
    end
  end
end
`
}


export {
  PrepareAuth
}
