-- ProjectName SDK utility: graphql
--
-- GraphQL transport. API-INDEPENDENT: every GraphQL SDK this generator
-- produces uses this file unchanged. The API-specific part — which
-- operations exist and what each one's document is — is model data,
-- computed once by apidef and emitted into Config.
--
-- Two jobs:
--
--   graphql_body   — build { query, variables } for a point, binding the
--                    op's arguments to the document's declared variables.
--
--   graphql_errors — lift a GraphQL failure into an SDK error. GraphQL
--                    reports failures as a top-level `errors` array under
--                    HTTP 200, so the status-driven path in result_basic
--                    never sees them.

local vs = require("utility.struct.struct")
local ascii = require("utility.ascii")
local plainmod = require("utility.plain")

local M = {}

-- Content type every GraphQL-over-HTTP request uses.
M.CONTENT_TYPE = "application/json"

-- What a server calls an error's kind, less its separators, by the SDK's code.
local KINDS = {
  { "request_notfound", { "NOTFOUND" } },
  { "request_auth", { "AUTH", "FORBIDDEN", "ACCESSDENIED", "INSUFFICIENTSCOPES" } },
  { "request_ratelimit", { "RATELIMIT", "TOOMANY", "THROTTLED" } },
  { "request_invalid", { "BADUSERINPUT", "VALIDATION", "INVALID" } },
}

local function known_kind(kind)
  local said = type(kind) == "string" and ascii.upper(kind):gsub("[^A-Z0-9]", "") or ""
  for _, known in ipairs(KINDS) do
    for _, word in ipairs(known[2]) do
      if said:find(word, 1, true) then
        return known[1]
      end
    end
  end
  return nil
end

-- The SDK's code for a GraphQL error. A server names its kind in
-- `extensions.code`, in `extensions.type` or beside the message in `type`; the
-- first of them that says one listed above decides.
---@param gqlerr any
---@return string
function M.error_code(gqlerr)
  local ext = vs.getprop(gqlerr, "extensions")
  return known_kind(vs.getprop(ext, "code")) or known_kind(vs.getprop(ext, "type"))
    or known_kind(vs.getprop(gqlerr, "type")) or "request_graphql"
end

-- Build the request body for a GraphQL point.
--
-- Variables come from the op's own arguments: a named variable binds to the
-- like-named argument (`from`), and the input-object variable (empty
-- `from`) takes the rest of the request data — which is what makes a
-- generated create/update call look exactly like its REST equivalent.
---@param ctx ProjectNameContext
---@return table?
function M.body(ctx)
  local gql = vs.getprop(ctx.point, "graphql")
  if type(gql) ~= "table" then
    return nil
  end

  -- reqmatch/reqdata hold the caller's arguments for THIS call; data/match
  -- hold the entity's current state. Which pair depends on whether the op
  -- takes match or data input. A named variable falls back to the current
  -- state, so updating a loaded entity with just {title} still binds the
  -- stored id the mutation requires.
  local reqsrc = ctx.reqmatch
  local datasrc = ctx.match
  if ctx.op ~= nil and ctx.op.input == "data" then
    reqsrc = ctx.reqdata
    datasrc = ctx.data
  end
  if type(reqsrc) ~= "table" then
    reqsrc = {}
  end
  if type(datasrc) ~= "table" then
    datasrc = {}
  end

  local variables = {}

  local varlist = vs.getprop(gql, "vars")
  if type(varlist) == "table" then
    local taken = { ["$action"] = true }
    for _, spec in ipairs(varlist) do
      taken[vs.getprop(spec, "from") or ""] = true
    end
    local args = {}
    for _, arg in ipairs(vs.getpath(ctx.point, "args.params") or {}) do
      args[arg.name] = true
    end
    for _, spec in ipairs(varlist) do
      if type(spec) == "table" then
        local name = vs.getprop(spec, "name")
        local from = vs.getprop(spec, "from")

        if name ~= nil then
          if from == nil or from == "" then
            -- The input object IS the request body, less the action
            -- selector, an SDK-side point discriminator, and each name
            -- another variable takes.
            local body = {}
            for k, v in pairs(reqsrc) do
              if not taken[k] then
                body[k] = v
              end
            end
            variables[name] = body
          else
            -- Only send variables the caller actually supplied: sending an
            -- explicit null would clear a field on many APIs.
            local val = vs.getprop(reqsrc, from)
            if val == nil then
              val = vs.getprop(datasrc, from)
            end
            if val ~= nil then
              -- An argument is its text, as in a URL; an input object keeps its JSON form.
              local text = args[from] and not vs.getprop(spec, "json")
              variables[name] = text and plainmod.sent_form(val) or val
            end
          end
        end
      end
    end
  end

  return {
    query = vs.getprop(gql, "doc"),
    variables = variables,
  }
end

-- Inspect a decoded GraphQL response body and record a failure when the
-- server reported one. Returns true when an error was recorded.
--
-- Partial data (`data` alongside `errors`) is treated as failure: the REST
-- surface has no partial-success concept, and silently returning half an
-- object would be worse than failing.
---@param ctx ProjectNameContext
---@return boolean
function M.errors(ctx)
  local result = ctx.result
  if result == nil or ctx.point == nil then
    return false
  end

  if vs.getprop(ctx.point, "kind") ~= "graphql" then
    return false
  end

  local errors = vs.getprop(result.body, "errors")
  if type(errors) ~= "table" or #errors == 0 then
    return false
  end

  local first = errors[1]
  local msg = vs.getprop(first, "message")
  if type(msg) ~= "string" or msg == "" then
    msg = "graphql error"
  end
  if 1 < #errors then
    msg = msg .. " (+" .. tostring(#errors - 1) .. " more)"
  end

  result.err = ctx:make_error(M.error_code(first), "graphql: " .. msg)
  result.ok = false

  return true
end

return M
