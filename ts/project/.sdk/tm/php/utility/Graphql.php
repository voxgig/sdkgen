<?php
declare(strict_types=1);

// ProjectName SDK utility: graphql
//
// GraphQL transport. API-INDEPENDENT: every GraphQL SDK this generator
// produces uses this file unchanged. The API-specific part — which
// operations exist and what each one's document is — is model data,
// computed once by apidef and emitted into Config.
//
// Two jobs:
//
//   graphql_body   — build { query, variables } for a point, binding the
//                    op's arguments to the document's declared variables.
//
//   graphql_errors — lift a GraphQL failure into an SDK error. GraphQL
//                    reports failures as a top-level `errors` array under
//                    HTTP 200, so the status-driven path in result_basic
//                    never sees them.

class ProjectNameGraphql
{
    // Content type every GraphQL-over-HTTP request uses.
    public const CONTENT_TYPE = 'application/json';

    // What a server calls an error's kind, less its separators, by the SDK's code.
    private const KINDS = [
        'request_notfound' => ['NOTFOUND'],
        'request_auth' => ['AUTH', 'FORBIDDEN', 'ACCESSDENIED', 'INSUFFICIENTSCOPES'],
        'request_ratelimit' => ['RATELIMIT', 'TOOMANY', 'THROTTLED'],
        'request_invalid' => ['BADUSERINPUT', 'VALIDATION', 'INVALID'],
    ];

    // The SDK's code for a GraphQL error. A server names its kind in
    // `extensions.code`, in `extensions.type` or beside the message in `type`;
    // the first of them that says one listed above decides.
    /**
     * @param mixed $gqlerr
     * @return string
     */
    public static function errorCode(mixed $gqlerr): string
    {
        $ext = \Voxgig\Struct\Struct::getprop($gqlerr, 'extensions');
        foreach ([[$ext, 'code'], [$ext, 'type'], [$gqlerr, 'type']] as [$from, $key]) {
            $kind = \Voxgig\Struct\Struct::getprop($from, $key);
            $said = is_string($kind) ? (string)preg_replace('/[^A-Z0-9]/', '', strtoupper($kind)) : '';
            foreach (self::KINDS as $code => $words) {
                foreach ($words as $word) {
                    if (str_contains($said, $word)) {
                        return $code;
                    }
                }
            }
        }

        return 'request_graphql';
    }

    // Build the request body for a GraphQL point.
    //
    // Variables come from the op's own arguments: a named variable binds
    // to the like-named argument (`from`), and the input-object variable
    // (empty `from`) takes the rest of the request data — which is what
    // makes a generated create/update call look exactly like its REST
    // equivalent.
    /**
     * @param ProjectNameContext $ctx
     * @return mixed
     */
    public static function body(ProjectNameContext $ctx): mixed
    {
        $gql = \Voxgig\Struct\Struct::getprop($ctx->point, 'graphql');
        if (!is_array($gql)) {
            return null;
        }

        // reqmatch/reqdata hold the caller's arguments for THIS call;
        // data/match hold the entity's current state. Which pair depends on
        // whether the op takes match or data input. A named variable falls
        // back to the current state, so updating a loaded entity with just
        // {title} still binds the stored id the mutation requires.
        $reqsrc = $ctx->reqmatch;
        $datasrc = $ctx->match;
        if (null !== $ctx->op && 'data' === $ctx->op->input) {
            $reqsrc = $ctx->reqdata;
            $datasrc = $ctx->data;
        }
        if (!is_array($reqsrc)) {
            $reqsrc = [];
        }
        if (!is_array($datasrc)) {
            $datasrc = [];
        }

        $variables = [];

        $varlist = \Voxgig\Struct\Struct::getprop($gql, 'vars');
        if (!is_array($varlist)) {
            $varlist = [];
        }
        $args = array_column(ProjectNameParam::declaredArgs($ctx->point, 'params'), 'name');
        $taken = ['$action'];
        foreach ($varlist as $spec) {
            $taken[] = \Voxgig\Struct\Struct::getprop($spec, 'from');
        }

        foreach ($varlist as $spec) {
            if (!is_array($spec)) {
                continue;
            }

            $name = \Voxgig\Struct\Struct::getprop($spec, 'name');
            $from = \Voxgig\Struct\Struct::getprop($spec, 'from');

            if (null === $from || '' === $from) {
                // The input object IS the request body, less the action
                // selector, an SDK-side point discriminator, and each name
                // another variable takes.
                $body = [];
                foreach ($reqsrc as $k => $v) {
                    if (!in_array($k, $taken, true)) {
                        $body[$k] = $v;
                    }
                }
                $variables[$name] = $body;
                continue;
            }

            // Only send variables the caller actually supplied: sending an
            // explicit null would clear a field on many APIs.
            $val = \Voxgig\Struct\Struct::getprop($reqsrc, $from);
            if (null === $val) {
                $val = \Voxgig\Struct\Struct::getprop($datasrc, $from);
            }
            if (null !== $val) {
                // An argument is its text, as in a URL; an input object keeps its JSON form.
                $text = in_array($from, $args, true) && true !== \Voxgig\Struct\Struct::getprop($spec, 'json');
                $variables[$name] = $text ? ProjectNamePlain::sentForm($val) : $val;
            }
        }

        return [
            'query' => \Voxgig\Struct\Struct::getprop($gql, 'doc'),
            'variables' => $variables,
        ];
    }

    // The body with an object for each empty map in it: an empty array goes
    // out as a JSON list, which a server refuses for variables and for an input.
    /**
     * @param mixed $point
     * @param mixed $body
     * @return mixed
     */
    public static function objects(mixed $point, mixed $body): mixed
    {
        if (!is_array($body) || !is_array($body['variables'] ?? null)) {
            return $body;
        }
        $varlist = \Voxgig\Struct\Struct::getpath($point, 'graphql.vars');
        foreach (is_array($varlist) ? $varlist : [] as $spec) {
            $name = \Voxgig\Struct\Struct::getprop($spec, 'name');
            if ('' === (string)\Voxgig\Struct\Struct::getprop($spec, 'from')
                && [] === ($body['variables'][$name] ?? null)) {
                $body['variables'][$name] = new \stdClass();
            }
        }
        if ([] === $body['variables']) {
            $body['variables'] = new \stdClass();
        }
        return $body;
    }

    // Inspect a decoded GraphQL response body and record a failure when
    // the server reported one. Returns true when an error was recorded.
    //
    // Partial data (`data` alongside `errors`) is treated as failure: the
    // REST surface has no partial-success concept, and silently returning
    // half an object would be worse than failing. The raw envelope stays
    // available on the result for callers that need it.
    /**
     * @param ProjectNameContext $ctx
     * @return bool
     */
    public static function errors(ProjectNameContext $ctx): bool
    {
        $result = $ctx->result;
        $point = $ctx->point;

        if (null === $result || null === $point) {
            return false;
        }

        if ('graphql' !== \Voxgig\Struct\Struct::getprop($point, 'kind')) {
            return false;
        }

        $errors = \Voxgig\Struct\Struct::getprop($result->body, 'errors');
        if (!is_array($errors) || 0 === count($errors)) {
            return false;
        }

        $first = $errors[0];
        $msg = \Voxgig\Struct\Struct::getprop($first, 'message');
        if (!is_string($msg) || '' === $msg) {
            $msg = 'graphql error';
        }
        if (1 < count($errors)) {
            $msg = $msg . ' (+' . (count($errors) - 1) . ' more)';
        }

        $result->err = $ctx->make_error(self::errorCode($first), 'graphql: ' . $msg);
        $result->ok = false;

        return true;
    }
}
