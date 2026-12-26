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

import { luaPackage } from './utility_lua'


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
      Content(render({
        project: model.const.Name,
        own: luaPackage(model),
        suppressed: authFact.suppressed,
        wheres,
        basic,
      }))
    })
  })
})


function render(spec: {
  project: string, own: string, suppressed: boolean, wheres: string[], basic: boolean
}): string {
  const head = `-- ${spec.project} SDK utility: prepare_auth\n`

  if (spec.suppressed) {
    return head + `
-- This SDK is configured with authentication off, so there is no credential
-- to place. The function stays in the pipeline because make_spec calls it
-- unconditionally.
---@param ctx ${spec.project}Context
---@return ${spec.project}Spec?
---@return ${spec.project}Error?
local function prepare_auth_util(ctx)
  local spec = ctx.spec
  if spec == nil then
    return nil, ctx:make_error("auth_no_spec",
      "Expected context spec property to be defined.")
  end

  return spec, nil
end

return prepare_auth_util
`
  }

  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  return head + `
local helpers = require("${spec.own}.core.helpers")
local optionmod = require("${spec.own}.utility.option")

local option = optionmod.option
local OPTION = optionmod.OPTION
${cookie ? `
local HEADER_COOKIE = "cookie"
` : ''}

local function text(v)
  return type(v) == "string" and v ~= "" and v or nil
end


-- Where a scheme sends its credential, and under what name. A set of one
-- scheme takes the client's auth.name and auth.prefix options, beneath which
-- make_options sets the scheme's own.
local function placement(ctx, scheme, lone)
  local auth = type(scheme.auth) == "table" and scheme.auth or {}
  local where = text(auth["in"]) or "header"
  local function named(name)
    return where == "header" and helpers.fold(name) or name
  end
  local declared = named(text(auth.name) or "")
  local asked = lone and text(option(ctx, OPTION["auth.name"])) or nil
  local prefix = auth.prefix
  if lone then
    prefix = option(ctx, OPTION["auth.prefix"])
  end
  return {
    where = where,
    declared = declared,
    name = asked ~= nil and named(asked) or declared,
    prefix = type(prefix) == "string" and prefix or "",
  }
end
${cookie ? `

local function cookie_set(headers, name, value)
  local existing = headers[HEADER_COOKIE]
  local kept = type(existing) == "string" and helpers.cookie_keep(existing, { [name] = true }) or {}
  if value ~= nil then
    kept[#kept + 1] = name .. "=" .. value
  end
  headers[HEADER_COOKIE] = #kept > 0 and table.concat(kept, "; ") or nil
end
` : ''}

-- Sets the credential under a name, or with none removes it.
local function place(ctx, where, name, value)
  local spec = ctx.spec
${query ? `
  if where == "query" then
    if type(spec.query) ~= "table" then
      if value == nil then
        return
      end
      spec.query = {}
    end
    spec.query[name] = value
    return
  end
` : ''}
  if type(spec.headers) ~= "table" then
    if value == nil then
      return
    end
    spec.headers = {}
  end
${cookie ? `
  -- A cookie has no header of its own: its pair sits in the cookie header.
  if where == "cookie" then
    cookie_set(spec.headers, name, value)
    return
  end
` : ''}
  helpers.drop_headers(spec.headers, { name })
  spec.headers[name] = value
end
${spec.basic ? BASE64 : ''}

-- What a scheme sends: its option. The secrets feature resolves at the
-- transport, after this step, and places what it holds there; read here, a
-- value it held would outlive a revocation.
local function credential(ctx, scheme)${spec.basic ? `
  -- HTTP Basic joins the user and the password, base64-encoded. The password
  -- may be empty (RFC 7617): Lob, for one, documents the key as the user
  -- with a blank password ("curl -u key:").
  if scheme.kind == "basic" then
    local user = optionmod.slot_option(ctx, scheme, "user")
    if user == nil or user == false or user == "" then
      return nil
    end
    local pass = optionmod.slot_option(ctx, scheme, "pass")
    if pass == nil or pass == false then
      pass = ""
    end
    local joined = base64(tostring(user) .. ":" .. tostring(pass))
    -- The joined, encoded pair is a wire form neither credential's own
    -- registration covers.
    ctx.utility.clean_add(ctx, joined)
    return joined
  end
` : ''}
  return optionmod.slot_option(ctx, scheme)
end


-- Whether a call's or a caller's headers hold the one a scheme sends its credential in.
local function carries(ctx, scheme, lone, held)
  for _, name in ipairs(helpers.scheme_headers(ctx, { scheme }, lone)) do
    if held[name] then
      return true
    end
  end
  return false
end


-- Whether the set's credential went onto this request, kept on the call's
-- context for the error a 401 or 403 becomes, with the feature it needed and
-- lacked. A scheme this step did not place counts as sent where the caller's
-- own header carries it, and with every one so carried there is no mark. None
-- where the secrets or station feature places the credential, later and
-- perhaps on another thread.
local function credential_mark(ctx, set, lacking, carried, feature)
  if ctx.out == nil or optionmod.secrets_active(ctx) then
    return
  end
  local lone = #helpers.set_schemes(set) == 1
  local missing = {}
  for _, scheme in ipairs(lacking) do
    if not carries(ctx, scheme, lone, carried) then
      missing[#missing + 1] = scheme
    end
  end
  if #missing == 0 then
    if #lacking == 0 then
      ctx.out.credential = { sent = true }
    end
    return
  end
  local function path(id)
    return OPTION[id] ~= nil and OPTION[id].path or id
  end
  local needs = {}
  for _, id in ipairs(type(set) == "table" and type(set.option) == "table" and set.option or {}) do
    needs[#needs + 1] = path(id)
  end
  local theirs = {}
  for _, scheme in ipairs(missing) do
    for _, id in pairs(type(scheme.slot) == "table" and scheme.slot or {}) do
      theirs[path(id)] = true
    end
  end
  local unset = {}
  for _, need in ipairs(needs) do
    local value = optionmod.option_at(ctx, need)
    if theirs[need] and (type(value) ~= "string" or value == "") then
      unset[#unset + 1] = need
    end
  end
  ctx.out.credential = {
    sent = false,
    off = option(ctx, OPTION["auth.active"]) == false,
    needs = needs,
    unset = unset,
    feature = feature,
  }
end


---@param ctx ${spec.project}Context
---@return ${spec.project}Spec?
---@return ${spec.project}Error?
local function prepare_auth_util(ctx)
  local spec = ctx.spec
  if spec == nil then
    return nil, ctx:make_error("auth_no_spec",
      "Expected context spec property to be defined.")
  end

  local set = optionmod.declared_set(ctx)
  local schemes = helpers.set_schemes(set)
  local lone = #schemes == 1
  local off = option(ctx, OPTION["auth.active"]) == false
  local own = helpers.own_headers(ctx)
  helpers.register_headers(ctx)
${query || cookie ? `
  -- Every query parameter and cookie the API's first set and this set send
  -- under is this step's, and what it does not send there goes: a credential
  -- left under one would travel beside the set's.
  local first = helpers.set_schemes(helpers.config_sets(ctx)[1])
  for _, each in ipairs({ { first, false }, { schemes, lone } }) do
    for _, scheme in ipairs(each[1]) do
      local at = placement(ctx, scheme, each[2])
      if at.where ~= "header" then
        place(ctx, at.where, at.declared, nil)
        place(ctx, at.where, at.name, nil)
      end
    end
  end
` : ''}
  -- A client with auth switched off sends no credential, and is marked
  -- before its set is read.
  local marked = off
  local signed = false
  local sends = {}
  local lacking = {}
  local feature = nil
  for _, scheme in ipairs(schemes) do
    -- A call's own header under the scheme's name is its credential.
    local owned = carries(ctx, scheme, lone, own)
    local signs = scheme.kind == "hmac"
    if off then
      if not owned then
        lacking[#lacking + 1] = scheme
      end
    elseif signs and optionmod.feature_option(ctx, "hmac", "active") == true then
      -- The hmac feature writes the signature on each attempt, after this step.
      signed = true
    elseif owned then
      marked = true
    elseif signs then
      marked = true
      lacking[#lacking + 1] = scheme
      feature = feature or "hmac"
    else
      marked = true
      local cred = credential(ctx, scheme)
      if cred == nil or cred == false or cred == "" then
        lacking[#lacking + 1] = scheme
        -- A token is bought by the secrets feature where the caller holds none.
        if feature == nil and scheme.feature == "secrets" then
          feature = "secrets"
        end
      else
        local at = placement(ctx, scheme, lone)
        local value = type(cred) == "string" and cred or ""
        -- A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
        -- only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
        if at.where == "header" and at.prefix ~= "" then
          value = at.prefix .. " " .. value
        end
        sends[#sends + 1] = { where = at.where, name = at.name, value = value }
      end
    end
  end

  if signed or #sends > 0 then
    helpers.drop_caller_headers(ctx, spec.headers, own, lacking)
  end
  -- What the caller's own headers carry, read before the credentials go in.
  local carried = {}
  for name in pairs(type(spec.headers) == "table" and spec.headers or {}) do
    carried[helpers.fold(name)] = true
  end
  for _, send in ipairs(sends) do
    place(ctx, send.where, send.name, send.value)
  end

  if marked then
    credential_mark(ctx, set, lacking, carried, feature)
  end
  return spec, nil
end

return prepare_auth_util
`
}


// Lua 5.4 has no base64, and the vendored sekreto encoder lives inside the
// OPTIONAL secrets feature - an SDK that never asked for secrets does not
// ship it - so an HTTP Basic SDK carries its own. Emitted only in that
// branch, so nothing else pays for it.
const BASE64 = `

local B64_ALPHABET =
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"


local function base64(text)
  local out = {}
  local size = #text
  local index = 1

  while index <= size do
    local rest = size - index + 1
    local a = string.byte(text, index)
    local b = string.byte(text, index + 1) or 0
    local c = string.byte(text, index + 2) or 0
    local word = (a << 16) | (b << 8) | c

    local chunk = {}
    for shift = 18, 0, -6 do
      local at = (word >> shift) & 0x3f
      chunk[#chunk + 1] = string.sub(B64_ALPHABET, at + 1, at + 1)
    end

    -- One trailing source byte yields two characters and "==", two yield
    -- three and "=".
    if rest == 1 then
      chunk[3] = "="
      chunk[4] = "="
    elseif rest == 2 then
      chunk[4] = "="
    end

    out[#out + 1] = table.concat(chunk)
    index = index + 3
  end

  return table.concat(out)
end
`


export {
  PrepareAuth
}
