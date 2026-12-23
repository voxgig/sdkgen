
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

  const active = !authFact.suppressed
  const where = authFact.in
  const prefix = authFact.prefix
  // A scheme the caller may choose instead of the primary needs its branch too.
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)

  const cred = authFact.name
  const name = 'header' === where ? cred.toLowerCase() : cred

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(render({
        project: model.const.Name,
        active,
        where,
        name,
        prefix,
        basic,
        signed,
      }))
    })
  })
})


function render(spec: {
  project: string, active: boolean, where: string,
  name: string, prefix: string, basic: boolean, signed: boolean
}): string {
  const head = `-- ${spec.project} SDK utility: prepare_auth\n`

  if (!spec.active) {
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

  const where = spec.where

  // HTTP Basic is header-only by definition: the scheme is
  // "Authorization: Basic base64(user:pass)". It cannot be expressed as a
  // query parameter or a cookie, so the branch is emitted only where it
  // can mean something.
  const basic = spec.basic && 'header' === where

  const CRED = credConst(where)

  const consts =
    `local ${CRED} = "${luastr(spec.name)}"\n` +
    ('cookie' === where ? `local HEADER_COOKIE = "cookie"\n` : '')

  return head + `
local vs = require("utility.struct.struct")
local helpers = require("core.helpers")
local optionmod = require("utility.option")

local option = optionmod.option
local OPTION = optionmod.OPTION

` + consts + `

-- The client's auth.name option, when set, replaces the name the API declares.
local function auth_name(ctx)
  local name = option(ctx, OPTION["auth.name"])
  if type(name) == "string" and name ~= "" then${'header' === where ? `
    -- ASCII rules, as a field name is ASCII: lower-casing in the string library follows the C locale.` : ''}
    return ${'header' === where ? FOLD : 'name'}
  end
  return ${CRED}
end
` + mark(where) + (basic ? BASE64 : '') + ('cookie' === where ? COOKIE_SET : '') + `
---@param ctx ${spec.project}Context
---@return ${spec.project}Spec?
---@return ${spec.project}Error?
local function prepare_auth_util(ctx)
  local spec = ctx.spec
  if spec == nil then
    return nil, ctx:make_error("auth_no_spec",
      "Expected context spec property to be defined.")
  end

${bag(where)}${'header' !== where ? '' : `
  -- A call passing the credential header as an argument its operation
  -- declares sends that value, under the declared or the run-time name.
  local declared = auth_name(ctx)
  local own = {}
  for _, arg in ipairs(helpers.call_args(ctx, "header")) do
    local wire = (arg.wire:gsub("[A-Z]", function(c) return string.char(c:byte() + 32) end))
    if arg.val ~= nil and (wire == ${CRED} or wire == declared) then
      own[#own + 1] = arg.val
    end
  end
  -- A call's own header of that name is the caller's credential too.
  local call = type(ctx.ctrl) == "table" and ctx.ctrl.headers or nil
  if type(call) == "table" then
    for key, val in pairs(call) do
      local lower = (tostring(key):gsub("[A-Z]", function(c) return string.char(c:byte() + 32) end))
      if val ~= false and (lower == ${CRED} or lower == declared) then
        own[#own + 1] = val
      end
    end
  end
  if #own > 0 then
    -- A redirect to another origin drops what the registry knows.
    for _, val in ipairs(own) do
      ctx.utility.clean_add(ctx, vs.stringify(val))
    end
    credential_mark(ctx, true)
    return spec, nil
  end
`}
  -- A client with auth switched off sends no credential.
  if option(ctx, OPTION["auth.active"]) == false then
${clear(where, CRED, 4)}    credential_mark(ctx, false)
    return spec, nil
  end

  local scheme = optionmod.auth_scheme(ctx)
${!spec.signed ? '' : `
  -- A signing scheme places no credential: the hmac feature signs each attempt.
  if type(scheme) == "table" and scheme.kind == "hmac" then
${clear(where, CRED, 4)}    return spec, nil
  end
`}
  local name = auth_name(ctx)
${'header' === where ? '' : `
  -- A credential left under the declared name would travel beside the renamed one.
  if name ~= ${CRED} then
${clear(where, CRED, 4)}  end
`}
  local cred = optionmod.slot_option(ctx, scheme)
` + (basic ? BASIC : '') + `
  local sent = not (cred == nil or (type(cred) == "string" and cred == ""))
  if sent then
${place(where)}
${'header' === where ? '' : `  else
${clear(where, 'name', 4)}`}  end

  credential_mark(ctx, sent)
  return spec, nil
end

return prepare_auth_util
`
}


const FOLD = '(string.gsub(name, "[A-Z]", function(c) return string.char(c:byte() + 32) end))'


function credConst(where: string): string {
  return 'query' === where ? 'QUERY_AUTH' :
    'cookie' === where ? 'COOKIE_AUTH' : 'HEADER_AUTH'
}


// The bag the credential lands in, per placement. A cookie rides the
// header bag, because a cookie IS a header.
function bag(where: string): string {
  return 'query' === where ?
    '  local query = spec.query\n' :
    '  local headers = spec.headers\n'
}


// A cookie has no header of its own: place() writes it into `cookie` as
// `name=value`, so clear() frees that pair, not a header of that name.
function clear(where: string, name: string, indent: number): string {
  const pad = ' '.repeat(indent)

  if ('query' === where) {
    return pad + `query[${name}] = nil\n`
  }

  if ('cookie' === where) {
    return pad + `cookie_set(headers, ${name}, nil)\n`
  }

  return 'header' === where ? '' : pad + `headers[${name}] = nil\n`
}


// The credential replaces the caller's header under either name, in any case.
function unspell(indent: number): string {
  const pad = ' '.repeat(indent)
  return `${pad}for key in pairs(headers) do
${pad}  local lower = (tostring(key):gsub("[A-Z]", function(c) return string.char(c:byte() + 32) end))
${pad}  if key ~= name and (lower == HEADER_AUTH or lower == declared) then
${pad}    headers[key] = nil
${pad}  end
${pad}end
`
}


function place(where: string): string {
  if ('query' === where) {
    return `    -- NO PREFIX IN A QUERY STRING: "?token=Bearer%20abc" is not a thing
    -- any API reads, so the auth.prefix a header placement space-joins is
    -- dropped here deliberately rather than concatenated.
    local cred_val = ""
    if type(cred) == "string" then
      cred_val = cred
    end
    query[name] = cred_val`
  }

  if ('cookie' === where) {
    return `    local cred_val = ""
    if type(cred) == "string" then
      cred_val = cred
    end
    -- The prefix is a header-value convention and has no meaning in a
    -- cookie pair, so it is dropped the way a query placement drops it.
    cookie_set(headers, name, cred_val)`
  }

  return `    local auth_prefix = ""
    local ap = option(ctx, OPTION["auth.prefix"])
    if type(ap) == "string" then
      auth_prefix = ap
    end
    local cred_val = ""
    if type(cred) == "string" then
      cred_val = cred
    end
` + ('header' === where ? unspell(4) : '') + `    -- Empty prefix (raw apiKey credential) must not add a leading space.
    if auth_prefix == "" then
      headers[name] = cred_val
    else
      headers[name] = auth_prefix .. " " .. cred_val
    end`
}


const BASIC = `
  -- HTTP Basic joins the user and the password, base64-encoded. The password
  -- may be empty (RFC 7617): Lob, for one, documents the key as the user
  -- with a blank password ("curl -u key:").
  if type(scheme) == "table" and scheme.kind == "basic" then
    local pass = optionmod.slot_option(ctx, scheme, "pass")
    if pass == nil then
      pass = ""
    end

    local sent = not (cred == nil or (type(cred) == "string" and cred == ""))
    if sent then
      local auth_prefix = ""
      local ap = option(ctx, OPTION["auth.prefix"])
      if type(ap) == "string" then
        auth_prefix = ap
      end
      local joined = base64(tostring(cred) .. ":" .. tostring(pass))
      -- The joined, encoded pair is a wire form neither credential's own
      -- registration covers.
      ctx.utility.clean_add(ctx, joined)
` + unspell(6) + `      if auth_prefix == "" then
        headers[name] = joined
      else
        headers[name] = auth_prefix .. " " .. joined
      end
    end

    credential_mark(ctx, sent)
    return spec, nil
  end
`


// Whether a credential went onto this request, kept on the call's context: none under secrets.
function mark(where: string): string {
  const header = 'header' === where
  return (!header ? '' : `
-- A header the caller set under the scheme's name, in any case, goes out
-- where no credential is placed, and is replaced where one is.
local function own_spelled(ctx, headers)
  if type(headers) ~= "table" then
    return false
  end
  local declared = auth_name(ctx)
  for key in pairs(headers) do
    local lower = (tostring(key):gsub("[A-Z]", function(c) return string.char(c:byte() + 32) end))
    if lower == HEADER_AUTH or lower == declared then
      return true
    end
  end
  return false
end
`) + `
local function credential_mark(ctx, sent)
  if ctx.out == nil or optionmod.secrets_active(ctx) then
    return
  end
` + (!header ? '' : `  if not sent and own_spelled(ctx, ctx.spec and ctx.spec.headers) then
    return
  end
`) + `  if sent then
    ctx.out.credential = { sent = true }
    return
  end
  local scheme = optionmod.auth_scheme(ctx)
  local needs = type(scheme) == "table" and scheme.needs or nil
  if not vs.islist(needs) then
    needs = vs.getprop(ctx.config, "needs")
  end
  local copy = {}
  local unset = {}
  if vs.islist(needs) then
    for i, need in ipairs(needs) do
      copy[i] = need
      local value = optionmod.option_at(ctx, need)
      if type(value) ~= "string" or value == "" then
        unset[#unset + 1] = need
      end
    end
  end
  ctx.out.credential = { sent = false, off = option(ctx, OPTION["auth.active"]) == false, needs = copy, unset = unset }
end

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


const COOKIE_SET = `
local function cookie_set(headers, name, value)
  local kept = {}
  local existing = headers[HEADER_COOKIE]

  if type(existing) == "string" then
    kept = helpers.cookie_keep(existing, { [name] = true })
  end

  if value ~= nil then
    kept[#kept + 1] = name .. "=" .. value
  end

  if #kept == 0 then
    headers[HEADER_COOKIE] = nil
  else
    headers[HEADER_COOKIE] = table.concat(kept, "; ")
  end
end

`


function luastr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


export {
  PrepareAuth
}
