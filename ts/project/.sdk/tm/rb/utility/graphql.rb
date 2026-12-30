# ProjectName SDK utility: graphql
#
# GraphQL transport. API-INDEPENDENT: every GraphQL SDK this generator
# produces uses this file unchanged. The API-specific part — which
# operations exist and what each one's document is — is model data,
# computed once by apidef and emitted into Config.
#
# Two jobs:
#
#   GraphqlBody   — build { query, variables } for a point, binding the
#                   op's arguments to the document's declared variables.
#
#   GraphqlErrors — lift a GraphQL failure into an SDK error. GraphQL
#                   reports failures as a top-level `errors` array under
#                   HTTP 200, so the status-driven path in result_basic
#                   never sees them.

require_relative 'struct/voxgig_struct'
require_relative 'param'
require_relative 'plain'

module ProjectNameUtilities
  # Content type every GraphQL-over-HTTP request uses.
  GRAPHQL_CONTENT_TYPE = 'application/json'

  # What a server calls an error's kind, less its separators, by the SDK's code.
  GRAPHQL_KINDS = {
    'request_notfound' => %w[NOTFOUND],
    'request_auth' => %w[AUTH FORBIDDEN ACCESSDENIED INSUFFICIENTSCOPES],
    'request_ratelimit' => %w[RATELIMIT TOOMANY THROTTLED],
    'request_invalid' => %w[BADUSERINPUT VALIDATION INVALID],
  }.freeze

  # The SDK's code for a GraphQL error. A server names its kind in
  # `extensions.code`, in `extensions.type` or beside the message in `type`;
  # the first of them that says one listed above decides.
  # @param gqlerr [Hash]
  # @return [String]
  GraphqlErrorCode = ->(gqlerr) {
    ext = ProjectNameStruct.getprop(gqlerr, 'extensions')
    [[ext, 'code'], [ext, 'type'], [gqlerr, 'type']].each do |from, key|
      kind = ProjectNameStruct.getprop(from, key)
      said = kind.is_a?(String) ? kind.upcase.gsub(/[^A-Z0-9]/, '') : ''
      code, = GRAPHQL_KINDS.find { |_, words| words.any? { |word| said.include?(word) } }
      return code unless code.nil?
    end
    'request_graphql'
  }

  # Build the request body for a GraphQL point.
  #
  # Variables come from the op's own arguments: a named variable binds to
  # the like-named argument (`from`), and the input-object variable (empty
  # `from`) takes the rest of the request data — which is what makes a
  # generated create/update call look exactly like its REST equivalent.
  # @param ctx [ProjectNameContext]
  # @return [Hash, nil]
  GraphqlBody = ->(ctx) {
    gql = ProjectNameStruct.getprop(ctx.point, 'graphql')
    next nil unless gql.is_a?(Hash)

    # reqmatch/reqdata hold the caller's arguments for THIS call; data/match
    # hold the entity's current state. Which pair depends on whether the op
    # takes match or data input. A named variable falls back to the current
    # state, so updating a loaded entity with just {title} still binds the
    # stored id the mutation requires.
    datainput = ctx.op && 'data' == ctx.op.input
    reqsrc = datainput ? ctx.reqdata : ctx.reqmatch
    datasrc = datainput ? ctx.data : ctx.match
    reqsrc = {} unless reqsrc.is_a?(Hash)
    datasrc = {} unless datasrc.is_a?(Hash)

    variables = {}

    varlist = ProjectNameStruct.getprop(gql, 'vars')
    varlist = [] unless varlist.is_a?(Array)
    taken = ['$action', *varlist.map { |spec| ProjectNameStruct.getprop(spec, 'from') }]
    args = ProjectNameUtilities.declared_args(ctx.point, 'params').map { |arg| ProjectNameStruct.getprop(arg, 'name') }

    varlist.each do |spec|
      next unless spec.is_a?(Hash)

      name = ProjectNameStruct.getprop(spec, 'name')
      from = ProjectNameStruct.getprop(spec, 'from')

      if from.nil? || '' == from
        # The input object IS the request body, less the action selector, an
        # SDK-side point discriminator, and each name another variable takes.
        variables[name] = reqsrc.reject { |k, _| taken.include?(k) }
        next
      end

      # Only send variables the caller actually supplied: sending an
      # explicit null would clear a field on many APIs.
      val = ProjectNameStruct.getprop(reqsrc, from)
      val = ProjectNameStruct.getprop(datasrc, from) if val.nil?
      # An argument is its text, as in a URL; an input object keeps its JSON form.
      text = args.include?(from) && !ProjectNameStruct.getprop(spec, 'json')
      variables[name] = text ? ProjectNameUtilities.sent_form(val) : val unless val.nil?
    end

    {
      'query' => ProjectNameStruct.getprop(gql, 'doc'),
      'variables' => variables
    }
  }

  # Inspect a decoded GraphQL response body and record a failure when the
  # server reported one. Returns true when an error was recorded.
  #
  # Partial data (`data` alongside `errors`) is treated as failure: the
  # REST surface has no partial-success concept, and silently returning
  # half an object would be worse than failing. The raw envelope stays
  # available on the result for callers that need it.
  # @param ctx [ProjectNameContext]
  # @return [Boolean]
  GraphqlErrors = ->(ctx) {
    result = ctx.result
    point = ctx.point

    next false if result.nil? || point.nil?
    next false unless 'graphql' == ProjectNameStruct.getprop(point, 'kind')

    errors = ProjectNameStruct.getprop(result.body, 'errors')
    next false unless errors.is_a?(Array) && !errors.empty?

    first = errors[0]
    msg = ProjectNameStruct.getprop(first, 'message') || 'graphql error'
    msg = msg + ' (+' + (errors.length - 1).to_s + ' more)' if 1 < errors.length

    result.err = ctx.make_error(GraphqlErrorCode.call(first), 'graphql: ' + msg)
    result.ok = false

    true
  }
end
