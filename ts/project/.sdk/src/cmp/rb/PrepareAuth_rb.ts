import {
  Content,
  File,
  Folder,
  cmp,
  fact,
} from '@voxgig/sdkgen'


import {
  KIT,
} from '@voxgig/apidef'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(render({ Name: model.const.Name, active: !authFact.suppressed, wheres, basic }))
    })
  })
})


type AuthSpec = { Name: string, active: boolean, wheres: string[], basic: boolean }


function render(spec: AuthSpec): string {
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  const head = `# ${spec.Name} SDK utility: prepare_auth
require_relative 'struct/voxgig_struct'
${spec.active ? "require_relative 'option'\nrequire_relative 'prepare_headers'\n" : ''}module ${spec.Name}Utilities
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

  const N = spec.Name

  // The helpers share the module every utility of this SDK defines in, so
  // each name carries `auth_`, where ts's are a file's own.
  return head + (cookie ? `  COOKIE_HEADER = "cookie"

` : '') + `  # Where a scheme sends its credential, and under what name. A set of one
  # scheme takes the client's auth.name and auth.prefix options, beneath which
  # make_options sets the scheme's own.
  def self.auth_placement(ctx, scheme, lone)
    auth = ${N}Struct.getprop(scheme, "auth")
    auth = {} unless auth.is_a?(Hash)
    where = auth["in"].nil? ? "header" : auth["in"]
    fold = ->(name) { "header" == where ? name.downcase : name }
    declared = fold.(auth["name"].nil? ? "" : auth["name"].to_s)
    asked = lone ? option(ctx, OPTION["auth.name"]) : nil
    prefix = lone ? option(ctx, OPTION["auth.prefix"]) : auth["prefix"]
    { "where" => where, "declared" => declared,
      "name" => asked.is_a?(String) && !asked.empty? ? fold.(asked) : declared,
      "prefix" => prefix.is_a?(String) ? prefix : "" }
  end

  # Sets the credential under a name, or with none removes it.
  def self.auth_place(ctx, where, name, value)
    spec = ctx.spec
` + (query ? `
    if "query" == where
      if value.nil?
        spec.query.delete(name)
      else
        spec.query[name] = value
      end
      return
    end
` : '') + (cookie ? `
    # A cookie has no header of its own: its pair sits in the cookie header.
    if "cookie" == where
      existing = spec.headers[COOKIE_HEADER]
      kept = existing.is_a?(String) ? cookie_keep(existing, [name]) : []
      kept << "#{name}=#{value}" unless value.nil?
      if kept.empty?
        spec.headers.delete(COOKIE_HEADER)
      else
        spec.headers[COOKIE_HEADER] = kept.join("; ")
      end
      return
    end
` : '') + `
    drop_headers(spec.headers, [name.downcase])
    spec.headers[name] = value unless value.nil?
  end

  # What a scheme sends: the secrets feature's value for its record, else the option's.
  def self.auth_credential(ctx, scheme)
` + (spec.basic ? `    # HTTP Basic joins the user and the password, base64-encoded. The password
    # may be empty (RFC 7617): Lob, for one, documents the key as the user with
    # a blank password (\`curl -u key:\`).
    if "basic" == ${N}Struct.getprop(scheme, "kind")
      slot = ${N}Struct.getprop(scheme, "slot")
      user = held_option(ctx, ${N}Struct.getprop(slot, "user"))
      return nil if user.nil? || user == ""
      pass = held_option(ctx, ${N}Struct.getprop(slot, "pass"))
      # \`pack("m0")\` rather than \`Base64.strict_encode64\`: base64 left
      # Ruby's default gems in 3.4, and pack is core.
      b64 = ["#{user}:#{pass.nil? ? "" : pass}"].pack("m0")
      # The joined, encoded pair is a wire form neither credential's own
      # registration covers.
      ctx.utility.clean_add.call(ctx, b64)
      return b64
    end
` : '') + `    held_option(ctx, slot_id(scheme))
  end

  # Whether the set's credential went onto this request, kept on the call's
  # context for the error a 401 or 403 becomes, with the feature it needed and
  # lacked. A scheme this step did not place counts as sent where the caller's
  # own header carries it, and with every one so carried there is no mark. None
  # where the secrets or station feature places the credential, later and
  # perhaps on another thread.
  def self.credential_mark(ctx, set, lacking, carried, feature = nil)
    return unless ctx.respond_to?(:out) && ctx.out.is_a?(Hash)
    return if secrets_active?(ctx)
    lone = 1 == set_schemes(set).length
    missing = lacking.reject { |scheme| (scheme_headers(ctx, [scheme], lone) & carried).any? }
    if missing.empty?
      ctx.out["credential"] = { "sent" => true } if lacking.empty?
      return
    end
    path = ->(id) { OPTION[id].nil? ? id : OPTION[id]["path"] }
    ids = ${N}Struct.getprop(set, "option")
    needs = ids.is_a?(Array) ? ids.map { |id| path.(id) } : []
    slots = missing.flat_map do |scheme|
      slot = ${N}Struct.getprop(scheme, "slot")
      slot.is_a?(Hash) ? slot.values.map { |id| path.(id) } : []
    end
    unset = needs.select do |need|
      slots.include?(need) && !(option_at(ctx, need).is_a?(String) && !option_at(ctx, need).empty?)
    end
    mark = { "sent" => false, "off" => option(ctx, OPTION["auth.active"]) == false,
             "needs" => needs, "unset" => unset }
    mark["feature"] = feature unless feature.nil?
    ctx.out["credential"] = mark
  end

` + guard + `
    set = declared_set(ctx)
    schemes = set_schemes(set)
    lone = 1 == schemes.length
    off = option(ctx, OPTION["auth.active"]) == false
    own = own_headers(ctx)
    register_headers(ctx)
${query || cookie ? `
    # Every query parameter and cookie the API's first set and this set send
    # under is this step's, and what it does not send there goes: a credential
    # left under one would travel beside the set's.
    (set_schemes(${N}Struct.getpath(ctx.config, "sets.0")) + schemes).each do |scheme|
      at = auth_placement(ctx, scheme, lone && schemes.any? { |s| s.equal?(scheme) })
      next if "header" == at["where"]
      auth_place(ctx, at["where"], at["declared"], nil)
      auth_place(ctx, at["where"], at["name"], nil)
    end
` : ''}
    # A call's own header under the scheme's name is its credential.
    own_carries = ->(scheme) { (scheme_headers(ctx, [scheme], lone) & own).any? }

    # A client with auth switched off sends no credential, and is marked
    # before its set is read.
    marked = off
    signed = false
    sends = []
    lacking = off ? schemes.reject { |scheme| own_carries.(scheme) } : []
    feature = nil
    (off ? [] : schemes).each do |scheme|
      # The hmac feature writes the signature on each attempt, after this step.
      if "hmac" == ${N}Struct.getprop(scheme, "kind") && feature_option(ctx, "hmac", "active") == true
        signed = true
        next
      end

      marked = true
      next if own_carries.(scheme)

      if "hmac" == ${N}Struct.getprop(scheme, "kind")
        lacking << scheme
        feature ||= "hmac"
        next
      end

      at = auth_placement(ctx, scheme, lone)
      cred = auth_credential(ctx, scheme)
      if cred.nil? || cred == ""
        lacking << scheme
        # A token is bought by the secrets feature where the caller holds none.
        feature ||= "secrets" == ${N}Struct.getprop(scheme, "feature") ? "secrets" : nil
      else
        # A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
        # only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
        sends << [at, "header" == at["where"] && !at["prefix"].empty? ? "#{at["prefix"]} #{cred}" : cred]
      end
    end

    drop_caller_headers(ctx, spec.headers, own, lacking) if signed || !sends.empty?
    # What the caller's own headers carry, read before the credentials go in.
    carried = spec.headers.is_a?(Hash) ? spec.headers.keys.map { |key| key.to_s.downcase } : []
    sends.each { |at, value| auth_place(ctx, at["where"], at["name"], value) }

    credential_mark(ctx, set, lacking, carried, feature) if marked
    return spec, nil
  }
end
`
}


export {
  PrepareAuth
}
