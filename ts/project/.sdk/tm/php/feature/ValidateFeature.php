<?php
declare(strict_types=1);

// ProjectName SDK validate feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../core/Helpers.php';
require_once __DIR__ . '/../schema.php';
require_once __DIR__ . '/../utility/Binary.php';
require_once __DIR__ . '/../utility/Param.php';
require_once __DIR__ . '/../utility/TransformRequest.php';

// Payload validation against the model's own field types. The php port of
// tm/ts/src/feature/validate/ValidateFeature.ts.
//
// The specs are NOT written here and not written in the model either: every
// entity field already carries a canonical type sentinel ($STRING, $INTEGER,
// a union for an OpenAPI multi-type). The generator maps them once
// (helpers/canonSpec) into the vocabulary Struct::validate speaks and emits
// ProjectNameSchema::entityspec(), so a field whose type changes in the API
// spec changes what this feature enforces with no edit anywhere.
//
// WHAT IS CHECKED
//   outbound (PreSpec)  the payload the caller asked to send, against
//                       spec['op'][opname] - the operation's request shape.
//   inbound  (PreDone)  each record the operation returned, against
//                       spec['data'] - the entity's own field types.
//
// WHAT IS NOT. The model carries no array element types, no nested object
// schemas, no enums, formats or bounds, so this checks the shape the model
// knows and nothing more.
class ProjectNameValidateFeature extends ProjectNameBaseFeature
{
    private mixed $client;
    private array $options;
    private mixed $spec;
    private bool $request;
    private bool $response;
    private string $mode;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.0.1';
        $this->name = 'validate';
        $this->active = true;
        $this->client = null;
        $this->options = [];
        $this->spec = null;
        $this->request = true;
        $this->response = false;
        $this->mode = 'throw';
    }

    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;

        // DEFAULTS ARE APPLIED HERE, not by the option spec. The model's
        // config.options documents them and types them; it does not inject
        // them, because each feature entry in the spec is optional and struct
        // fills in nothing through an optional union.
        $this->request = ($options['request'] ?? null) !== false;
        $this->response = ($options['response'] ?? null) === true;

        // FAIL CLOSED. Only the exact string 'report' selects report mode, so
        // a typo (mode: 'thow') still rejects rather than silently turning
        // enforcement off. The option spec rejects the typo outright; this is
        // what happens if it ever does not.
        $this->mode = ($options['mode'] ?? null) === 'report' ? 'report' : 'throw';

        // `strict` is applied ONCE, here, by rebuilding the spec tree without
        // the $OPEN markers - rather than per call, which would clone a spec
        // for every request an SDK ever makes.
        $entityspec = ProjectNameSchema::entityspec();
        $this->spec = ($options['strict'] ?? null) === true
            ? self::_close($entityspec) : $entityspec;
    }

    // Outbound. make_spec short-circuits on a $ctx->out['spec'] that is
    // already set, so assigning the error here rejects the operation before
    // the request is built - the same seam rbac uses one stage earlier.
    public function PreSpec(ProjectNameContext $ctx): void
    {
        // A link that the entity's record holds is used with no request of its own.
        if (!$this->active || !$this->request || true === ($ctx->transfer['held'] ?? null)) {
            return;
        }

        $opname = $this->_opname($ctx);
        $opspec = $this->_op_spec($ctx, $opname);

        if ($opspec === null) {
            return;
        }

        $payload = $this->_payload($ctx, $opname, $opspec);
        [$checked, $contenterrs] = $this->_lifted_content($ctx, $opspec, $payload);
        $errs = $this->_check($ctx, $payload, $checked, 'request', $contenterrs);
        if (count($errs) === 0 || $this->mode === 'report') {
            return;
        }

        $entname = $this->_entname($ctx);
        $err = $ctx->make_error('validate_failed',
            "Invalid {$opname} request for entity \"{$entname}\": " . implode('; ', $errs));
        $ctx->out['spec'] = $err;
        return;
    }

    // Inbound. PreDone rather than PreResult: the records are extracted from
    // the response body by make_result, which runs between the two, so at
    // PreResult there is nothing to check but the envelope.
    //
    // HOOK ORDER MATTERS HERE, and the default order is not the one you want.
    // PreDone hooks fire in feature ADD order, which defaults to `test` first
    // and then names sorted - and `validate` sorts last, after audit, cost,
    // debug, metrics and telemetry. Those observers therefore record the
    // operation as a success before this hook has looked at it. Activating
    // features as an ORDERED LIST fixes it.
    public function PreDone(ProjectNameContext $ctx): void
    {
        if (!$this->active || !$this->response) {
            return;
        }

        $espec = $this->_entity_spec($ctx);
        if (!is_array($espec)) {
            return;
        }

        $dataspec = $espec['data'] ?? null;
        if ($dataspec === null) {
            return;
        }

        $result = $ctx->result ?? null;
        if ($result === null || $result->resdata === null) {
            return;
        }

        // A list op returns many records and a load returns one; both are
        // checked against the same record spec, because they are the same
        // entity. A php list is an array with sequential integer keys; a
        // record decodes to a map, so array_is_list tells them apart.
        $resdata = $result->resdata;
        $records = (is_array($resdata) && array_is_list($resdata)) ? $resdata : [$resdata];

        $errs = [];
        foreach ($records as $record) {
            if ($record === null) {
                continue;
            }

            // A NON-OBJECT IS A FAILURE, not something to skip. A load that
            // answered 42 where the entity's spec wants a record must not pass
            // this feature silently - struct rejects it with the field it
            // could not find.
            foreach ($this->_check($ctx, self::_unwrap($record), $dataspec, 'response') as $e) {
                $errs[] = $e;
            }
        }

        if (count($errs) === 0 || $this->mode === 'report') {
            return;
        }

        $entname = $this->_entname($ctx);
        $err = $ctx->make_error('validate_failed',
            "Invalid response for entity \"{$entname}\": " . implode('; ', $errs));

        // BOTH, and `ok` is the load-bearing half: done returns resdata
        // whenever result->ok is true and never looks at err, so setting the
        // error alone would hand the caller the very records that failed the
        // spec.
        $result->ok = false;
        $result->err = $err;

        // AND THE DATA GOES. The load/update paths copy result->resdata into
        // the entity's own state on any non-null value, BEFORE done raises -
        // so rejecting the operation while leaving the records in place would
        // leave the caller holding an entity populated from a payload this
        // feature had just declared invalid.
        $result->resdata = null;

        return;
    }

    // The payload an operation is about to send.
    //
    // TWO SLOTS, AND THE OP PICKS. A body op (create/update/patch) carries the
    // caller's argument in reqdata over the entity's data; a match op
    // (load/list/remove) carries it in reqmatch over match. That is what the
    // entity operations pass to make_context and what make_point reads - so
    // reading reqdata for every op would check a load(['id' => ...]) against
    // the entity's STALE stored match and reject it for the id the caller had
    // just supplied.
    private function _payload(ProjectNameContext $ctx, string $opname, mixed $opspec): array
    {
        $body = in_array($opname, ['create', 'update', 'patch'], true);

        $base = $body ? ($ctx->data ?? null) : ($ctx->match ?? null);
        $req = $body ? ($ctx->reqdata ?? null) : ($ctx->reqmatch ?? null);

        $out = [];
        if (is_array($base)) {
            $out = array_merge($out, $base);
        }
        if (is_array($req)) {
            $out = array_merge($out, $req);
        }
        if (ProjectNameParam::throughHandle($ctx)) {
            $out = self::_handle_payload($ctx, $opspec, $out);
        }

        // `$action` SELECTS A CUSTOM ENDPOINT; it is not a field of the
        // record. make_point reads it off this same argument and the request
        // transformer drops it before the body is built, so a spec built from
        // the API's own fields will never name it - and under `strict` every
        // custom-action call would be rejected for the one key that made it
        // reachable.
        unset($out['$action']);
        // Nor is `$body`, the raw request body.
        unset($out['$body']);

        if ($body) {
            return ProjectNameTransformRequest::canonical_request($ctx->point ?? null, ProjectNamePlain::bodyForm($out));
        }

        // An object with a text of its own is that text, but in a query what it holds.
        $sent = ProjectNamePlain::queryForm($out, $ctx->point ?? null);
        foreach (['params', 'header', 'cookie'] as $kind) {
            foreach ($ctx->point['args'][$kind] ?? [] as ['name' => $name]) {
                if (isset($out[$name])) {
                    $sent[$name] = ProjectNamePlain::sentForm($out[$name]);
                }
            }
        }
        return $sent;
    }

    // A call through a handle takes its arguments from the entity's match,
    // which may hold one under the name it is sent by. One the spec does not
    // name is the slot's own: it is left out, for strict to find no unknown key.
    private static function _handle_payload(ProjectNameContext $ctx, mixed $opspec, array $out): array
    {
        foreach (['query', 'header', 'cookie'] as $kind) {
            foreach (ProjectNameParam::declaredArgs($ctx->point, $kind) as $arg) {
                $val = ProjectNameParam::handleArg($ctx, $ctx->point, $kind, $arg);
                if (null !== $val) {
                    unset($out[$arg['orig'] ?? $arg['name']], $out[$arg['name']]);
                    if (is_array($opspec) && array_key_exists($arg['name'], $opspec)) {
                        $out[$arg['name']] = $val;
                    }
                }
            }
        }
        foreach (ProjectNameParam::declaredArgs($ctx->point, 'params') as $arg) {
            $val = ProjectNameParam::value($ctx, $ctx->point, $arg['name']);
            if (null !== $val) {
                $out[$arg['name']] = $val;
            }
        }
        return $out;
    }

    // A binary field's value was lifted out of the data before this hook: it
    // is checked as file content and described in the payload, never typed
    // as text.
    private function _lifted_content(ProjectNameContext $ctx, mixed $opspec, array &$payload): array
    {
        $names = array_values(array_filter(array_keys($ctx->sources ?? []),
            fn ($name) => '$body' !== $name));
        if (0 === count($names) || !(is_array($opspec) || $opspec instanceof \stdClass)) {
            return [$opspec, []];
        }
        $spec = is_array($opspec) ? $opspec : clone $opspec;
        $errs = [];
        foreach ($names as $name) {
            $value = $ctx->sources[$name];
            $desc = self::_describe_content($value);
            if (null === $desc) {
                $found = is_array($value) ? 'a list holding other values' : get_debug_type($value);
                $errs[] = "Expected field {$name} to be file content (a binary source, bytes or a string), " .
                    "but found {$found}.";
            }
            if (is_array($spec)) {
                $spec[$name] = '`$ANY`';
            } else {
                $spec->{$name} = '`$ANY`';
            }
            $payload[$name] = $desc;
        }
        return [$spec, $errs];
    }

    private static function _describe_content(mixed $value): mixed
    {
        if (is_array($value)) {
            $items = [];
            foreach ($value as $item) {
                if (null === $item) {
                    continue;
                }
                $desc = self::_describe_content($item);
                if (null === $desc) {
                    return null;
                }
                $items[] = $desc;
            }
            return $items;
        }
        if (ProjectNameBinaryUtility::isSource($value)) {
            return $value->jsonSerialize();
        }
        if (is_string($value)) {
            return ['binary$' => 'bytes', 'size' => strlen($value)];
        }
        if (ProjectNameBinaryUtility::isStream($value) || $value instanceof \Traversable) {
            return ['binary$' => 'stream'];
        }
        return null;
    }

    private function _entity_spec(ProjectNameContext $ctx): mixed
    {
        $entname = $this->_entname($ctx);

        // The spec decodes WITHOUT the assoc flag so an empty map survives as
        // a map (schema.php's note), so the top level may be a stdClass.
        if (is_array($this->spec)) {
            return $this->spec[$entname] ?? null;
        }
        if ($this->spec instanceof \stdClass) {
            return $this->spec->{$entname} ?? null;
        }
        return null;
    }

    // An operation's spec, and for a call that selects an action what that
    // action's own route takes laid over it.
    private function _op_spec(ProjectNameContext $ctx, string $opname): mixed
    {
        // Each of these maps is an object where it is empty.
        $espec = (array)$this->_entity_spec($ctx);
        $plain = ((array)($espec['op'] ?? []))[$opname] ?? null;
        $actions = (array)(((array)($espec['action'] ?? []))[$opname] ?? []);
        $own = $actions[$ctx->point['select']['$action'] ?? ''] ?? null;
        return null === $plain || null === $own ? $plain : array_replace((array)$plain, (array)$own);
    }

    private function _opname(ProjectNameContext $ctx): string
    {
        $op = $ctx->op ?? null;
        $name = $op === null ? null : ($op->name ?? null);
        return is_string($name) ? $name : '';
    }

    private function _entname(ProjectNameContext $ctx): string
    {
        $entity = $ctx->entity ?? null;
        $name = $entity === null ? null : ($entity->name ?? null);
        if (is_string($name) && $name !== '') {
            return $name;
        }

        $op = $ctx->op ?? null;
        $entname = $op === null ? null : ($op->entity ?? null);
        return is_string($entname) ? $entname : '';
    }

    // One validate call. Errors are COLLECTED, never thrown: struct throws on
    // the first failure unless given an errs list, and a caller fixing a
    // payload wants every problem with it, not the first one.
    private function _check(
        ProjectNameContext $ctx, mixed $data, mixed $spec, string $direction, array $prior = []
    ): array {
        $errs = [];
        $injdef = (object)['errs' => $errs];

        try {
            \Voxgig\Struct\Struct::validate(ProjectNameHelpers::empty_maps($data, $spec), $spec, $injdef);
        } catch (\Throwable $e) {
            // A spec this port cannot run at all (rather than a payload that
            // fails it) must not take the operation down with it: report it
            // like any other failure and let `mode` decide.
            $errs[] = $e->getMessage();
        }

        // The collector is read back off the injdef, not off the local: php
        // passes the array BY VALUE into the object literal above, so validate
        // fills the wrapper's copy and never touches $errs.
        foreach ((array)($injdef->errs ?? []) as $e) {
            $errs[] = is_string($e) ? $e : (string)$e;
        }

        $errs = array_merge($prior, array_values(array_unique($errs)));

        if (count($errs) > 0) {
            $on_invalid = $this->options['onInvalid'] ?? null;
            if (is_callable($on_invalid)) {
                try {
                    $on_invalid(($ctx->utility->clean)($ctx, [
                        'entity' => $this->_entname($ctx),
                        'op' => $this->_opname($ctx),
                        'direction' => $direction,
                        'errs' => $errs,
                        'data' => $data,
                    ]));
                } catch (\Throwable $e) {
                    // A reporting callback must not fail the operation.
                }
            }
        }

        return $errs;
    }

    // A RESULT RECORD AS DATA.
    //
    // make_result turns every record of a LIST into an entity instance, so
    // what reaches PreDone for a list is wrappers, not records - and a wrapper
    // checked against a field spec fails on every required field while its
    // actual data goes unchecked. A load returns the record itself, so this
    // handles both.
    private static function _unwrap(mixed $record): mixed
    {
        if (is_object($record) && method_exists($record, 'data_get')) {
            try {
                $data = $record->data_get();
            } catch (\Throwable $e) {
                return $record;
            }
            if ($data !== null) {
                return $data;
            }
        }
        return $record;
    }

    // The spec tree with every $OPEN marker removed, so an undeclared key is
    // an error rather than a pass. Rebuilt rather than mutated: the entity
    // spec is shared by every client in the process.
    private static function _close(mixed $node): mixed
    {
        // Built rather than written, so the backticks cannot be lost in an
        // edit.
        $open = chr(96) . '$OPEN' . chr(96);

        if (is_array($node)) {
            if (array_is_list($node)) {
                return array_map(static fn($n) => self::_close($n), $node);
            }
            $out = [];
            foreach ($node as $k => $v) {
                if ($k !== $open) {
                    $out[$k] = self::_close($v);
                }
            }
            return $out;
        }

        if ($node instanceof \stdClass) {
            $out = [];
            foreach (get_object_vars($node) as $k => $v) {
                if ($k !== $open) {
                    $out[$k] = self::_close($v);
                }
            }
            // An empty map must STAY a map: struct tells a map from a list,
            // and php renders both as [].
            return count($out) === 0 ? (object)[] : $out;
        }

        return $node;
    }
}
