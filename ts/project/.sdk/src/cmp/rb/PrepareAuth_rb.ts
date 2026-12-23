
import {
  Content,
  File,
  Folder,
  cmp,
  fact,
  targetFeatures,
} from '@voxgig/sdkgen'


import {
  KIT,
} from '@voxgig/apidef'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  const active = !authFact.suppressed
  const where = authFact.in
  const name = authFact.name
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)
  const secrets = null != targetFeatures(model, target).secrets

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(render({ Name: model.const.Name, active, where, name, basic, signed, secrets }))
    })
  })
})


function render(spec: {
  Name: string, active: boolean, where: string, name: string, basic: boolean,
  signed: boolean, secrets: boolean,
}): string {
  const head = `# ${spec.Name} SDK utility: prepare_auth
require_relative 'struct/voxgig_struct'
${spec.active ? "require_relative 'option'\n" : ''}${'cookie' === spec.where ? "require_relative 'prepare_headers'\n" : ''}${'header' === spec.where && spec.active ? "require_relative 'param'\n" : ''}module ${spec.Name}Utilities
`

  const guard = `  # @param ctx [${spec.Name}Context]
  # @return [Array(${spec.Name}Spec, nil), Array(nil, ${spec.Name}Error)]
  PrepareAuth = ->(ctx) {
    spec = ctx.spec
    return nil, ctx.make_error("auth_no_spec", "Expected context spec property to be defined.") unless spec
`

  // NO AUTH AT ALL. A public API's SDK gets a prepare_auth that is honest
  // about it rather than one that deletes a header nobody set.
  if (!spec.active) {
    return head + `  # This SDK is configured with authentication off, so there is no
  # credential to place. The utility stays in the pipeline because make_spec
  # calls it unconditionally, and register.rb binds it unconditionally.
${guard}
    return spec, nil
  }
end
`
  }

  const cookie = 'cookie' === spec.where
  const query = 'query' === spec.where

  // HTTP Basic is header-only by definition: the scheme is
  // `Authorization: Basic base64(user:pass)`. It cannot be expressed as a
  // query parameter or a cookie, so the branch is emitted only where it can
  // mean something.
  const basicHere = spec.basic && 'header' === spec.where

  const CRED = query ? 'QUERY_AUTH' : cookie ? 'COOKIE_AUTH' : 'HEADER_AUTH'

  const credName = query || cookie ? spec.name : spec.name.toLowerCase()

  const consts =
    `  ${CRED} = ${rbstr(credName)}
` +
    (cookie ? `  HEADER_COOKIE = "cookie"
` : '') + `
`

  // The bag the credential lands in. A cookie rides the header bag, because
  // a cookie IS a header.
  const bag = query
    ? `    query = spec.query
`
    : `    headers = spec.headers
`

  const setCookie = !cookie ? '' : `
    # The named pair, and only that one: another cookie the caller set survives.
    set_cookie = ->(hs, cname, value) {
      cookie = hs[HEADER_COOKIE]
      rest = cookie.is_a?(String) ? ${spec.Name}Utilities.cookie_keep(cookie, [cname]) : []
      rest << "#{cname}=#{value}" unless value.nil?
      if rest.empty?
        hs.delete(HEADER_COOKIE)
      else
        hs[HEADER_COOKIE] = rest.join("; ")
      end
    }
`

  const clear = (name: string) => cookie ? `      set_cookie.call(headers, ${name}, nil)\n`
    : query ? `      query.delete(${name})\n`
      : ''

  const preamble = guard + `
` + bag + setCookie + (query || cookie ? '' : `
    # A call passing the credential header as an argument its operation
    # declares sends that value, under the declared or the run-time name.
    named = ${spec.Name}Utilities.auth_names(ctx)
    own = ${spec.Name}Utilities.call_args(ctx, "header")
      .select { |a| !a[2].nil? && named.include?(a[1].downcase) }.map { |a| a[2] }
    # A call's own header of that name is the caller's credential too.
    call = ctx.respond_to?(:ctrl) && ctx.ctrl.respond_to?(:headers) ? ctx.ctrl.headers : nil
    own += call.select { |key, val| !val.nil? && named.include?(key.to_s.downcase) }.values if call.is_a?(Hash)
    unless own.empty?
      # A redirect to another origin drops what the registry knows.
      own.each { |val| ctx.utility.clean_add.call(ctx, ${spec.Name}Struct.stringify(val)) }
      ${spec.Name}Utilities.credential_mark(ctx, true)
      return spec, nil
    end
`) + `
    # A client with auth switched off sends no credential.
    if ${spec.Name}Utilities.option(ctx, OPTION["auth.active"]) == false
${clear(CRED)}      ${spec.Name}Utilities.credential_mark(ctx, false)
      return spec, nil
    end

    scheme = ${spec.Name}Utilities.auth_scheme_of(ctx)
${signedBlock(spec, clear(CRED))}
    # The client's auth.name option, when set, replaces the name the API declares.
    auth_name = ${spec.Name}Utilities.option(ctx, OPTION["auth.name"])
    name = auth_name.is_a?(String) && !auth_name.empty? ? auth_name${query || cookie ? '' : '.downcase'} : ${CRED}
${query || cookie ? `
    # A credential left under the declared name would travel beside the renamed one.
    ${clear(CRED).trim()} unless name == ${CRED}
` : ''}
${credential(spec.Name, spec.secrets)}`

  const basicBlock = !basicHere ? '' : `
    # HTTP Basic joins the user and the password, base64-encoded. The password
    # may be empty (RFC 7617): Lob, for one, documents the key as the user with
    # a blank password (\`curl -u key:\`).
    if ${spec.Name}Struct.getprop(scheme, "kind") == "basic"
      secret = ${spec.Name}Utilities.slot_option(ctx, scheme, "pass")
      no_cred = cred.nil? || !cred.is_a?(String) || cred == ""
      no_secret = secret.nil? || !secret.is_a?(String) || secret == ""

      unless no_cred
        auth_prefix = ${spec.Name}Utilities.option(ctx, OPTION["auth.prefix"]) || ""
        # \`pack("m0")\` rather than \`Base64.strict_encode64\`: base64 left
        # Ruby's default gems in 3.4, and pack is core.
        b64 = ["#{cred}:#{no_secret ? "" : secret}"].pack("m0")
        # The joined, encoded pair is a wire form neither credential's own
        # registration covers.
        ctx.utility.clean_add.call(ctx, b64)
` + unspell(8) + `        headers[name] =
          auth_prefix.empty? ? b64 : "#{auth_prefix} #{b64}"
      end

      ${spec.Name}Utilities.credential_mark(ctx, !no_cred)
      return spec, nil
    end
`

  return head + consts + mark(spec.Name, !(query || cookie)) + preamble + basicBlock + place(spec.where, clear('name'), spec.Name) + `
    ${spec.Name}Utilities.credential_mark(ctx, sent)
    return spec, nil
  }
end
`
}



// Whether a credential went onto this request under the scheme's name, kept on
// the call's context for the error of a 401 or 403. None where the secrets
// feature places the credential, later and perhaps on another thread.
function mark(Name: string, header: boolean): string {
  return (!header ? '' : `  # The scheme's header name, and the client's auth.name option where it is set.
  def self.auth_names(ctx)
    own_name = option(ctx, OPTION["auth.name"])
    named = [HEADER_AUTH]
    named << own_name.downcase if own_name.is_a?(String) && !own_name.empty?
    named
  end

  # A header the caller set under the scheme's name, in any case, goes out
  # where no credential is placed, and is replaced where one is.
  def self.own_spelled?(ctx, headers)
    named = auth_names(ctx)
    headers.is_a?(Hash) && headers.keys.any? { |key| named.include?(key.to_s.downcase) }
  end

`) + `  def self.credential_mark(ctx, sent)
    return unless ctx.respond_to?(:out) && ctx.out.is_a?(Hash)
    return if secrets_active?(ctx)
` + (!header ? '' : `    return if !sent && own_spelled?(ctx, ctx.spec&.headers)
`) + `    if sent
      ctx.out["credential"] = { "sent" => true }
      return
    end
    needs = ${Name}Struct.getprop(auth_scheme_of(ctx), "needs")
    needs = ${Name}Struct.getprop(ctx.config, "needs") unless needs.is_a?(Array)
    needs = needs.is_a?(Array) ? needs.dup : []
    unset = needs.reject { |need| option_at(ctx, need).is_a?(String) && !option_at(ctx, need).empty? }
    ctx.out["credential"] = { "sent" => false, "off" => option(ctx, OPTION["auth.active"]) == false,
                              "needs" => needs, "unset" => unset }
  end

`
}


// The hmac feature writes a signing scheme's credential on each attempt.
function signedBlock(spec: { Name: string, signed: boolean }, clear: string): string {
  return !spec.signed ? '' : `
    if ${spec.Name}Struct.getprop(scheme, "kind") == "hmac"
${clear}      return spec, nil
    end
`
}


// The credential replaces the caller's header under either name, in any case.
function unspell(indent: number): string {
  const i = ' '.repeat(indent)
  return `${i}headers.delete_if { |key, _| key != name && named.include?(key.to_s.downcase) }
`
}


function credential(Name: string, secrets: boolean): string {
  return secrets ? `    # The secrets feature holds what it resolved or bought; the options hold what the caller set.
    features = ctx.client.respond_to?(:features) ? Array(ctx.client.features) : []
    secrets = features.find { |f| f.respond_to?(:credential) && f.get_name == "secrets" }
    held = secrets&.credential
    cred = held.is_a?(String) && !held.empty? ? held : ${Name}Utilities.slot_option(ctx, scheme)
` : `    cred = ${Name}Utilities.slot_option(ctx, scheme)
`
}


// The one thing that actually differs between placements: where the
// credential is written, and whether the prefix travels with it.
function place(where: string, clear: string, Name: string): string {
  if ('query' === where) {
    return `
    sent = !(cred.nil? || cred == "")
    if sent
      cred_val = cred.is_a?(String) ? cred : ""
      # NO PREFIX IN A QUERY STRING: \`?token=Bearer%20abc\` is not a thing
      # any API reads, so options.auth.prefix is dropped rather than joined.
      query[name] = cred_val
    else
${clear}    end
`
  }

  if ('cookie' === where) {
    return `
    sent = !(cred.nil? || cred == "")
    if sent
      cred_val = cred.is_a?(String) ? cred : ""
      # Spliced in, replacing an earlier pair of the same name, so a retry
      # cannot accumulate it. No prefix: \`token=Bearer abc\` is not a cookie
      # value any API reads.
      set_cookie.call(headers, name, cred_val)
    else
${clear}    end
`
  }

  return `
    sent = !(cred.nil? || cred == "")
    if sent
      auth_prefix = ${Name}Utilities.option(ctx, OPTION["auth.prefix"]) || ""
      cred_val = cred.is_a?(String) ? cred : ""
` + ('header' === where ? unspell(6) : '') + `      # Empty prefix (raw apiKey credential) must not add a leading space.
      headers[name] =
        auth_prefix.empty? ? cred_val : "#{auth_prefix} #{cred_val}"
    end
`
}


function rbstr(s: string): string {
  return '"' + String(s)
    .replace(/\\/g, '\\\\')
    .replace(/"/g, '\\"')
    .replace(/#(?=[{$@])/g, '\\#') + '"'
}


export {
  PrepareAuth
}
