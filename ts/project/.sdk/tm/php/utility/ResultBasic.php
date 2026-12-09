<?php
declare(strict_types=1);

// ProjectName SDK utility: result_basic

class ProjectNameResultBasic
{
    /**
     * @param ProjectNameContext $ctx
     * @return ?ProjectNameResult
     */
    public static function call(ProjectNameContext $ctx): ?ProjectNameResult
    {
        $response = $ctx->response;
        $result = $ctx->result;
        if ($result && $response) {
            $result->status = $response->status;
            $result->status_text = $response->status_text;
            if ($result->status >= 400) {
                $msg = "request: {$result->status}: {$result->status_text}"
                    . self::credentialHint($ctx, $result->status);
                if ($result->err) {
                    $prev = ($result->err instanceof ProjectNameError) ? $result->err->msg : (string)$result->err;
                    $result->err = $ctx->make_error('request_status', "{$prev}: {$msg}");
                } else {
                    $result->err = $ctx->make_error('request_status', $msg);
                }
            } elseif ($response->err) {
                $result->err = $response->err;
            }
        }
        return $result;
    }

    // A 401 or 403 to a request the auth step marked as sent without a
    // credential says so, and names the options that set one. No mark, no hint.
    private static function credentialHint(ProjectNameContext $ctx, int $status): string
    {
        $mark = $ctx->out['credential'] ?? null;
        $mark = is_array($mark) ? $mark : [];
        $needs = \Voxgig\Struct\Struct::islist($mark['needs'] ?? null) ? iterator_to_array($mark['needs'], false) : [];
        if ((401 !== $status && 403 !== $status) || false !== ($mark['sent'] ?? null) || [] === $needs) {
            return '';
        }
        return ': no credential was sent: ' . (true === ($mark['off'] ?? null) ? 'auth is switched off for this client' :
            'set the ' . implode(' and ', $needs) . ' option' . (1 < count($needs) ? 's' : '') . ' to send one');
    }
}
