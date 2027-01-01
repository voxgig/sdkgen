<?php
declare(strict_types=1);

// ProjectName SDK rbac feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/OpKey.php';

// Client-side role/permission enforcement. Before an operation resolves its
// endpoint, the required permission for that entity+operation is checked
// against the permissions the client holds; a disallowed call is
// short-circuited with an `rbac_denied` error and never touches the
// network. Required permissions come from `rules` (keyed by
// `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, or `*`, most specific
// first); the default when no rule matches is
// controlled by `deny` (default: allow when unspecified). Held permissions
// are the `permissions` list (a `*` grants everything).
//
// The short-circuit places the error in `$ctx->out['point']`; the
// `make_point` utility surfaces it as the pipeline error before any
// endpoint resolution (the PHP analogue of the TS `ctx.out.point` Error
// check). Mirrors ts/src/feature/rbac/RbacFeature.ts.
class ProjectNameRbacFeature extends ProjectNameBaseFeature
{
    private mixed $client;
    private ?array $options;
    private array $granted;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'rbac';
        $this->active = true;
        $this->client = null;
        $this->options = null;
        $this->granted = [];
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;

        $this->granted = [];
        $perms = $options['permissions'] ?? [];
        if (is_array($perms)) {
            foreach ($perms as $p) {
                if (is_string($p)) {
                    $this->granted[$p] = true;
                }
            }
        }
    }

    public function PrePoint(ProjectNameContext $ctx): void
    {
        if (!$this->active) {
            return;
        }

        $asked = $this->_required($ctx);
        // No rule: honour the default policy.
        if (($this->options['deny'] ?? null) === true && in_array(null, $asked, true)) {
            $this->_reject($ctx, '<default-deny>');
            return;
        }
        $required = array_values(array_filter($asked, fn (?string $permission): bool => null !== $permission));
        if ([] === $required) {
            return;
        }

        foreach (($this->granted['*'] ?? false) ? [] : $required as $permission) {
            if (!($this->granted[$permission] ?? false)) {
                $this->_reject($ctx, $permission);
                return;
            }
        }
        $this->_track($ctx, $required[0], true);
    }

    // What the rules ask of each operation, null for one that has no rule.
    private function _required(ProjectNameContext $ctx): array
    {
        $rules = $this->options['rules'] ?? [];
        if (!is_array($rules)) {
            $rules = [];
        }

        return array_map(function (array $held) use ($ctx, $rules): ?string {
            foreach (ProjectNameOpKey::keys($ctx, $held) as $key) {
                if (isset($rules[$key])) {
                    return (string)$rules[$key];
                }
            }
            return null;
        }, ProjectNameOpKey::held($ctx));
    }

    private function _reject(ProjectNameContext $ctx, string $required): void
    {
        $this->_track($ctx, $required, false);
        $opname = $ctx->op->name !== '' ? $ctx->op->name : '?';
        $action = ProjectNameOpKey::action($ctx);
        if (null !== $action) {
            $opname .= ':' . $action;
        }
        $err = $ctx->make_error('rbac_denied',
            "Permission \"{$required}\" required for operation \"{$opname}\"");
        // Short-circuit endpoint resolution; make_point surfaces this error
        // to the pipeline before any network activity.
        $ctx->out['point'] = $err;
    }

    private function _track(ProjectNameContext $ctx, string $required, bool $allowed): void
    {
        $client = $this->client;
        if (!isset($client->_rbac)) {
            $client->_rbac = ['allowed' => 0, 'denied' => 0, 'last' => null];
        }
        $client->_rbac[$allowed ? 'allowed' : 'denied']++;
        $last = [
            'required' => $required,
            'allowed' => $allowed,
            'op' => $ctx->op->name,
        ];
        $action = ProjectNameOpKey::action($ctx);
        if (null !== $action) {
            $last['action'] = $action;
        }
        $client->_rbac['last'] = ($ctx->utility->clean)($ctx, $last);
    }
}
