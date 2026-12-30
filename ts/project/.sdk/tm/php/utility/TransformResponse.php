<?php
declare(strict_types=1);

// ProjectName SDK utility: transform_response

require_once __DIR__ . '/../core/Helpers.php';
require_once __DIR__ . '/ResultBody.php';

class ProjectNameTransformResponse
{
    // The path of a transform that is one plain path: it reads a value and
    // shapes none, so its reader takes the value as it stands.
    /**
     * @param mixed $form
     * @return string|null
     */
    public static function form_path(mixed $form): ?string
    {
        return is_string($form) && 1 === preg_match('/^`([^`$.]+(?:\.[^`$.]+)*)`$/D', $form, $ref) ? $ref[1] : null;
    }

    // The value at a path, its maps arrays as transform() gives them: one that
    // holds no other is handed on as it is.
    /**
     * @param array<string, mixed> $source
     * @param string $path
     * @return mixed
     */
    public static function read(array $source, string $path): mixed
    {
        return self::arrays(\Voxgig\Struct\Struct::getpath($source, $path));
    }

    private static function arrays(mixed $val): mixed
    {
        if ($val instanceof \stdClass && \Voxgig\Struct\Struct::undef() !== $val) {
            $val = get_object_vars($val);
        }
        foreach (is_array($val) ? $val : [] as $key => $item) {
            if (is_array($item) || $item instanceof \stdClass) {
                $own = self::arrays($item);
                if ($own !== $item) {
                    $val[$key] = $own;
                }
            }
        }
        return $val;
    }

    /**
     * @param ProjectNameContext $ctx
     * @return mixed
     */
    public static function call(ProjectNameContext $ctx): mixed
    {
        $spec = $ctx->spec;
        $result = $ctx->result;
        $point = $ctx->point;
        if ($spec) {
            $spec->step = 'resform';
        }
        if ($result === null || !$result->ok) {
            return null;
        }
        if (ProjectNameResultBody::isEventRecord($ctx)) {
            return $result->resdata = $result->body;
        }
        $transform = ProjectNameHelpers::to_map(\Voxgig\Struct\Struct::getprop($point, 'transform'));
        if (!$transform) {
            return null;
        }
        $resform = \Voxgig\Struct\Struct::getprop($transform, 'res');
        if (!$resform) {
            return null;
        }
        $source = [
            'ok' => $result->ok,
            'status' => $result->status,
            'statusText' => $result->status_text,
            'headers' => $result->headers,
            'body' => $result->body,
            'err' => $result->err,
            'resdata' => $result->resdata,
            'resmatch' => $result->resmatch,
        ];
        $path = self::form_path($resform);
        $resdata = null === $path ?
            \Voxgig\Struct\Struct::transform($source, $resform) : self::read($source, $path);
        // A reference that resolves to nothing gives struct's no-value
        // sentinel, which is truthy: an update would take it for data.
        if (\Voxgig\Struct\Struct::undef() === $resdata) {
            $resdata = null;
        }
        $result->resdata = $resdata;
        return $resdata;
    }
}
