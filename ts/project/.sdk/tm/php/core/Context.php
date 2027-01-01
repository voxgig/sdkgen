<?php
declare(strict_types=1);

// ProjectName SDK context

require_once __DIR__ . '/Control.php';
require_once __DIR__ . '/Operation.php';
require_once __DIR__ . '/Spec.php';
require_once __DIR__ . '/Result.php';
require_once __DIR__ . '/Response.php';
require_once __DIR__ . '/Error.php';
require_once __DIR__ . '/Helpers.php';
require_once __DIR__ . '/../utility/Plain.php';

class ProjectNameContext implements \JsonSerializable
{
    public string $id;
    public array $out;
    public mixed $client;
    public ?ProjectNameUtility $utility;
    public ProjectNameControl $ctrl;
    public array $meta;
    public ?array $config;
    public ?array $entopts;
    // An array is a value, so a write here, or a map assigned here, changes
    // nothing a built client reads: its option table and its own map.
    public ?array $options;
    // Each option read once by make_options, by slot: the client's own, inherited.
    public ?array $optable = null;
    // The clean registry, beside the options rather than in them.
    public ?\stdClass $cleancfg = null;
    public mixed $entity;
    public ?array $shared;
    public array $opmap;
    public array $data;
    public array $reqdata;
    public array $match;
    public array $reqmatch;
    public ?array $point;
    public ?ProjectNameSpec $spec;
    public ?ProjectNameResult $result;
    public ?ProjectNameResponse $response;
    public ProjectNameOperation $op;
    // Set by make_error as it fires PreUnexpected, which fires once per
    // operation.
    public bool $unexpected_fired = false;
    // The values of the point's binary fields, lifted out of reqdata.
    public ?array $sources = null;
    // A binary handle's transfer: the control's own record, counted in place.
    public mixed $transfer = null;

    public function __construct(array $ctxmap = [], ?self $basectx = null)
    {
        $this->id = 'C' . random_int(10000000, 99999999);
        $this->out = [];

        $this->client = ProjectNameHelpers::get_ctx_prop($ctxmap, 'client') ?? ($basectx ? $basectx->client : null);
        $this->utility = ProjectNameHelpers::get_ctx_prop($ctxmap, 'utility') ?? ($basectx ? $basectx->utility : null);

        $this->ctrl = new ProjectNameControl();
        $ctrl_raw = ProjectNameHelpers::get_ctx_prop($ctxmap, 'ctrl');
        if (is_array($ctrl_raw)) {
            if (array_key_exists('throw', $ctrl_raw)) {
                $this->ctrl->throw_err = $ctrl_raw['throw'];
            }
            if (isset($ctrl_raw['explain']) && is_array($ctrl_raw['explain'])) {
                $this->ctrl->explain = $ctrl_raw['explain'];
            }
            if (array_key_exists('actor', $ctrl_raw)) {
                $this->ctrl->actor = $ctrl_raw['actor'];
            }
            if (isset($ctrl_raw['accept']) && is_string($ctrl_raw['accept'])) {
                $this->ctrl->accept = $ctrl_raw['accept'];
            }
            if (isset($ctrl_raw['paging']) && is_array($ctrl_raw['paging'])) {
                $this->ctrl->paging = $ctrl_raw['paging'];
            }
            if (isset($ctrl_raw['transfer']) &&
                (is_array($ctrl_raw['transfer']) || $ctrl_raw['transfer'] instanceof \ArrayAccess)) {
                $this->ctrl->transfer = $ctrl_raw['transfer'];
            }
            if (isset($ctrl_raw['progress']) && is_callable($ctrl_raw['progress'])) {
                $this->ctrl->progress = $ctrl_raw['progress'];
            }
            if (isset($ctrl_raw['signal'])) {
                $this->ctrl->signal = $ctrl_raw['signal'];
            }
            $this->ctrl->headers = ProjectNamePlain::headerMap($ctrl_raw['headers'] ?? null);
            $this->ctrl->hear($ctrl_raw[ProjectNameControl::HEARD] ?? null);
        } elseif ($basectx !== null && $basectx->ctrl !== null
            && ProjectNameHelpers::get_ctx_prop($ctxmap, "opname") === null) {
            $this->ctrl = $basectx->ctrl;
        }

        $m = ProjectNameHelpers::get_ctx_prop($ctxmap, 'meta');
        $this->meta = is_array($m) ? $m : ($basectx ? $basectx->meta ?? [] : []);

        $cfg = ProjectNameHelpers::get_ctx_prop($ctxmap, 'config');
        $this->config = is_array($cfg) ? $cfg : ($basectx ? $basectx->config : null);

        $eo = ProjectNameHelpers::get_ctx_prop($ctxmap, 'entopts');
        $this->entopts = is_array($eo) ? $eo : ($basectx ? $basectx->entopts : null);

        $o = ProjectNameHelpers::get_ctx_prop($ctxmap, 'options');
        $this->options = is_array($o) ? $o : ($basectx ? $basectx->options : null);
        $ot = ProjectNameHelpers::get_ctx_prop($ctxmap, 'optable');
        $this->optable = is_array($ot) ? $ot : ($basectx ? $basectx->optable : null);
        $cc = ProjectNameHelpers::get_ctx_prop($ctxmap, 'cleancfg');
        $this->cleancfg = $cc instanceof \stdClass ? $cc : ($basectx ? $basectx->cleancfg : null);

        $e = ProjectNameHelpers::get_ctx_prop($ctxmap, 'entity');
        $this->entity = $e ?? ($basectx ? $basectx->entity : null);

        $s = ProjectNameHelpers::get_ctx_prop($ctxmap, 'shared');
        $this->shared = is_array($s) ? $s : ($basectx ? $basectx->shared : null);

        $om = ProjectNameHelpers::get_ctx_prop($ctxmap, 'opmap');
        $this->opmap = is_array($om) ? $om : ($basectx ? $basectx->opmap ?? [] : []);

        $this->data = ProjectNamePlain::heldMap(ProjectNameHelpers::get_ctx_prop($ctxmap, 'data')) ?? [];
        $this->reqdata = ProjectNamePlain::record(ProjectNameHelpers::get_ctx_prop($ctxmap, 'reqdata')) ?? [];
        $this->match = ProjectNamePlain::heldMap(ProjectNameHelpers::get_ctx_prop($ctxmap, 'match')) ?? [];
        $this->reqmatch = ProjectNamePlain::plain(
            ProjectNamePlain::record(ProjectNameHelpers::get_ctx_prop($ctxmap, 'reqmatch'))) ?? [];

        $pt = ProjectNameHelpers::get_ctx_prop($ctxmap, 'point');
        $this->point = is_array($pt) ? $pt : ($basectx ? $basectx->point : null);

        $sp = ProjectNameHelpers::get_ctx_prop($ctxmap, 'spec');
        $this->spec = ($sp instanceof ProjectNameSpec) ? $sp : ($basectx ? $basectx->spec : null);

        $r = ProjectNameHelpers::get_ctx_prop($ctxmap, 'result');
        $this->result = ($r instanceof ProjectNameResult) ? $r : ($basectx ? $basectx->result : null);

        $rp = ProjectNameHelpers::get_ctx_prop($ctxmap, 'response');
        $this->response = ($rp instanceof ProjectNameResponse) ? $rp : ($basectx ? $basectx->response : null);

        $this->transfer = $this->ctrl->transfer;

        $opname = ProjectNameHelpers::get_ctx_prop($ctxmap, 'opname') ?? '';
        $this->op = $this->resolve_op($opname);
    }

    public function resolve_op(string $opname): ProjectNameOperation
    {
        // Cache key is `<entity>:<opname>` so two entities with the same op
        // (e.g. both have a "list") get distinct cached Operations. Keying
        // on opname alone caused the first-resolved entity's points to be
        // served to every subsequent entity's call.
        $entname = (is_object($this->entity) && method_exists($this->entity, 'get_name'))
            ? $this->entity->get_name()
            : '_';
        $cacheKey = $entname . ':' . $opname;

        if (isset($this->opmap[$cacheKey])) {
            return $this->opmap[$cacheKey];
        }
        if ($opname === '') {
            return new ProjectNameOperation([]);
        }

        $opcfg = \Voxgig\Struct\Struct::getpath($this->config, "entity.{$entname}.op.{$opname}");

        $input = ($opname === 'update' || $opname === 'create' || $opname === 'patch') ? 'data' : 'match';

        $points = [];
        if (is_array($opcfg)) {
            $t = \Voxgig\Struct\Struct::getprop($opcfg, 'points');
            if (is_array($t)) {
                $points = $t;
            }
        }

        $op = new ProjectNameOperation([
            'entity' => $entname,
            'name' => $opname,
            'input' => $input,
            'points' => $points,
        ]);
        $this->opmap[$cacheKey] = $op;
        return $op;
    }

    public function make_error(string $code, string $msg): ProjectNameError
    {
        return new ProjectNameError($code, $msg, $this);
    }

    // The serialised context leaves the pipeline (a logger, a dump), so it
    // is cleaned; the live fields stay raw for the pipeline's own use.
    public function jsonSerialize(): mixed
    {
        $record = [
            'id' => $this->id,
            'op' => $this->op,
            'spec' => $this->spec,
            'entity' => $this->entity,
            'result' => $this->result,
            'response' => $this->response,
            'meta' => $this->meta,
        ];
        $clean = null === $this->utility ? null : $this->utility->clean;
        return is_callable($clean) ? $clean($this, $record) : $record;
    }

    public function __debugInfo(): array
    {
        $record = $this->jsonSerialize();
        return is_array($record) ? $record : ['record' => $record];
    }
}
