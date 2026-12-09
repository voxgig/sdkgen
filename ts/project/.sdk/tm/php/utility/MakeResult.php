<?php
declare(strict_types=1);

// ProjectName SDK utility: make_result

class ProjectNameMakeResult
{
    /**
     * @param ProjectNameContext $ctx
     * @return array{0: ?ProjectNameResult, 1: ?ProjectNameError}
     */
    public static function call(ProjectNameContext $ctx): array
    {
        if (isset($ctx->out['result'])) {
            return [$ctx->out['result'], null];
        }
        $utility = $ctx->utility;
        $op = $ctx->op;
        $entity = $ctx->entity;
        $spec = $ctx->spec;
        $result = $ctx->result;

        if (!$spec) {
            return [null, $ctx->make_error('result_no_spec', 'Expected context spec property to be defined.')];
        }
        if (!$result) {
            return [null, $ctx->make_error('result_no_result', 'Expected context result property to be defined.')];
        }

        $spec->step = 'result';
        ($utility->transform_response)($ctx);

        if ($op->name === 'list') {
            $resdata = $result->resdata;
            $result->resdata = [];
            // A decoded JSON object is a PHP array too: only a list holds
            // records, as ts reads `resdata.length`, which an object lacks.
            if (is_array($resdata) && !empty($resdata) && array_is_list($resdata) && $entity) {
                $entities = [];
                foreach ($resdata as $entry) {
                    $ent = $entity->make();
                    if ($entry instanceof \stdClass) {
                        $entry = (array)$entry;
                    }
                    $ent->data_set($entry);
                    $entities[] = $ent;
                }
                $result->resdata = $entities;
            }
        }

        if ($ctx->ctrl->explain) {
            $ctx->ctrl->explain['result'] = $result;
        }
        return [$result, null];
    }
}
