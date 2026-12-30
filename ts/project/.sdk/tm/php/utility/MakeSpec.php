<?php
declare(strict_types=1);

// ProjectName SDK utility: make_spec

require_once __DIR__ . '/Graphql.php';
require_once __DIR__ . '/PrepareMethod.php';
require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/Media.php';
require_once __DIR__ . '/PrepareHeaders.php';
require_once __DIR__ . '/Origin.php';

require_once __DIR__ . '/../core/Spec.php';

class ProjectNameMakeSpec
{
    /**
     * @param ProjectNameContext $ctx
     * @return array{0: ?ProjectNameSpec, 1: ?ProjectNameError}
     */
    public static function call(ProjectNameContext $ctx): array
    {
        if (isset($ctx->out['spec'])) {
            // A PreSpec hook (validate) rejects the operation by placing its
            // error here; the pipeline raises it, and ctx->spec stays a spec.
            if ($ctx->out['spec'] instanceof \Throwable) {
                return [null, $ctx->out['spec']];
            }
            $ctx->spec = $ctx->out['spec'];
            return [$ctx->spec, null];
        }

        $point = $ctx->point;
        $utility = $ctx->utility;

        [$base, $err] = self::specBase($ctx);
        if (null !== $err) {
            return [null, $err];
        }
        $prefix = ProjectNameOption::option($ctx, ProjectNameOption::entry('path.prefix')) ?? '';
        $suffix = ProjectNameOption::option($ctx, ProjectNameOption::entry('path.suffix')) ?? '';

        $parts = [];
        if ($point) {
            $p = \Voxgig\Struct\Struct::getprop($point, 'parts');
            if (is_array($p)) {
                $parts = $p;
            }
        }

        $ctx->spec = new ProjectNameSpec([
            'base' => $base, 'prefix' => $prefix, 'parts' => $parts,
            'suffix' => $suffix, 'step' => 'start',
        ]);

        // prepare_method answers null for an op name outside the convention
        // (mirrors the ts reference, where methodMap[key] is undefined) -
        // which then fails the allow check below, never a TypeError and
        // never a silently-allowed empty method.
        $method = ($utility->prepare_method)($ctx);

        if (!ProjectNameOption::allows(
            ProjectNameOption::option($ctx, ProjectNameOption::derived('allowmethod')), $method)) {
            $shown = is_string($method) ? $method : '';
            $allow_method = ProjectNameOption::option($ctx, ProjectNameOption::entry('allow.method'));
            $list = ProjectNameOption::listed($allow_method);
            return [null, $ctx->make_error('spec_method_allow',
                "Method \"{$shown}\" not allowed by SDK option " .
                ProjectNameOption::path('allow.method') . " value: \"{$list}\"")];
        }
        $ctx->spec->method = $method;

        $ctx->spec->params = ($utility->prepare_params)($ctx);
        $ctx->spec->query = ($utility->prepare_query)($ctx);
        $ctx->spec->headers = ($utility->prepare_headers)($ctx);

        // A call's accept names one declared response type, and wins over the client's.
        $want = $ctx->ctrl->accept ?? null;
        if (null !== $want) {
            $accept = ProjectNameMedia::chosenMedia($point, $want);
            if (null === $accept) {
                $declared = implode(', ', ProjectNameMedia::declaredMedia($point));
                return [null, $ctx->make_error('spec_accept_undeclared',
                    "Accept \"{$want}\" is not a response type operation \"{$ctx->op->name}\" " .
                    'declares (declared: ' . ('' === $declared ? 'none' : $declared) . ').')];
            }
            $headers = is_array($ctx->spec->headers) ? $ctx->spec->headers : [];
            foreach (array_keys($headers) as $key) {
                if ('accept' === strtolower((string)$key)) {
                    unset($headers[$key]);
                }
            }
            $headers['accept'] = $accept;
            $ctx->spec->headers = $headers;
        }

        if ('graphql' === \Voxgig\Struct\Struct::getprop($point, 'kind')) {
            // GraphQL addresses one endpoint: no path parts, no query
            // string, and the body carries the operation. prepare_body is
            // skipped deliberately — it builds only a REST body,
            // whereas every GraphQL op posts one, including
            // load/list/remove.
            $ctx->spec->body = ($utility->graphql_body)($ctx);
            $ctx->spec->path = '';
            // prepare_query already copied the op's match arguments into
            // the query string. Those same values are bound as operation
            // variables, so leaving them would send /graphql?id=i1.
            $ctx->spec->query = [];
            $ctx->spec->headers['content-type'] = ProjectNameGraphql::CONTENT_TYPE;
        } else {
            $ctx->spec->body = ($utility->prepare_body)($ctx);
            if ($ctx->spec->body instanceof ProjectNameError) {
                return [null, $ctx->spec->body];
            }
            $ctx->spec->path = ($utility->prepare_path)($ctx);
        }

        if ($ctx->ctrl->explain) {
            $ctx->ctrl->explain['spec'] = $ctx->spec;
        }

        // Whatever prepare_auth sets in the query, under whichever name, is a
        // credential, and so is what the caller sends under a scheme's name.
        $query = $ctx->spec->query;

        [$spec, $err] = ($utility->prepare_auth)($ctx);
        if ($err) {
            return [null, $err];
        }

        $names = ProjectNamePrepareHeaders::credentialNames($ctx, ProjectNamePrepareHeaders::configSets($ctx));
        $spec->authquery = [];
        foreach ($spec->query as $key => $val) {
            if (!array_key_exists($key, $query) || $query[$key] !== $val
                || in_array(ProjectNamePrepareHeaders::placed('query', $key), $names, true)) {
                $spec->authquery[] = $key;
            }
        }

        $ctx->spec = $spec;
        return [$spec, null];
    }

    // An operation goes to the first server its point declares, unless the
    // caller gave a base.
    /**
     * @param ProjectNameContext $ctx
     * @return array{0: mixed, 1: ?ProjectNameError}
     */
    private static function specBase(ProjectNameContext $ctx): array
    {
        $servers = \Voxgig\Struct\Struct::getprop($ctx->point, 'servers');
        $server = is_array($servers) ? ($servers[0] ?? null) : null;
        $derived = ProjectNameOption::option($ctx, ProjectNameOption::derived('server'));
        if (null === $server || false !== (\Voxgig\Struct\Struct::getprop($derived, 'base') ?? true)) {
            return [ProjectNameOption::option($ctx, ProjectNameOption::entry('base')) ?? '', null];
        }
        $filled = ProjectNameOrigin::serverUrl($ctx, $server);
        if ([] !== $filled['missing']) {
            $declared = \Voxgig\Struct\Struct::getprop($server, 'template');
            $declared = is_string($declared) && '' !== $declared ? $declared
                : \Voxgig\Struct\Struct::getprop($server, 'url');
            return [null, $ctx->make_error('server_var_required', "The server variable '" . $filled['missing'][0] .
                "' is required: operation \"" . $ctx->op->name . '" is sent to ' . $declared .
                ', which has no default for it. Pass it in the SDK option ' .
                ProjectNameOption::path('server.variable') . '.')];
        }
        return [$filled['url'], null];
    }
}
