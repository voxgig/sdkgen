<?php
declare(strict_types=1);

// ProjectName SDK utility: make_response

class ProjectNameMakeResponse
{
    /**
     * @param ProjectNameContext $ctx
     * @return array{0: ?ProjectNameResponse, 1: ?ProjectNameError}
     */
    public static function call(ProjectNameContext $ctx): array
    {
        if (isset($ctx->out['response'])) {
            return [$ctx->out['response'], null];
        }
        $utility = $ctx->utility;
        $spec = $ctx->spec;
        $result = $ctx->result;
        $response = $ctx->response;

        if (!$spec) {
            return [null, $ctx->make_error('response_no_spec', 'Expected context spec property to be defined.')];
        }
        if (!$response) {
            return [null, $ctx->make_error('response_no_response', 'Expected context response property to be defined.')];
        }
        if (!$result) {
            return [null, $ctx->make_error('response_no_result', 'Expected context result property to be defined.')];
        }

        $spec->step = 'response';
        ($utility->result_basic)($ctx);
        ($utility->result_headers)($ctx);
        ($utility->result_body)($ctx);

        // GraphQL reports failures as a top-level `errors` array under
        // HTTP 200, so result_basic's status check never sees them. Lift
        // them here, before the response transform tries to unwrap data
        // that is not there.
        ($utility->graphql_errors)($ctx);

        ($utility->transform_response)($ctx);

        // A transfer that goes on from what this answer holds, such as a link.
        $answered = $ctx->ctrl->transfer['answered'] ?? null;
        if (null === $result->err && is_callable($answered)) {
            try {
                $answered($ctx);
            } catch (ProjectNameError $err) {
                $result->err = $err;
            }
        }

        if ($result->err === null) {
            $result->ok = true;
        }
        if ($ctx->ctrl->explain) {
            $ctx->ctrl->explain['result'] = $result;
        }

        return [$response, null];
    }
}
