<?php
declare(strict_types=1);

// ProjectName SDK utility: make_point

require_once __DIR__ . '/../core/Helpers.php';
require_once __DIR__ . '/Param.php';
require_once __DIR__ . '/PrepareMethod.php';
require_once __DIR__ . '/Option.php';
require_once __DIR__ . '/OpKey.php';
require_once __DIR__ . '/Binary.php';
require_once __DIR__ . '/Transfer.php';

class ProjectNameMakePoint
{
    // The path parameters of a point that neither the call nor the entity
    // gives a value for, looked up as prepareParams looks them up.
    private static function unfilled(ProjectNameContext $ctx, mixed $point): array
    {
        $parts = \Voxgig\Struct\Struct::getprop($point, 'parts');
        $missing = [];
        foreach (is_array($parts) ? $parts : [] as $part) {
            if (is_string($part) && preg_match('/^\{([^{}\/]+)\}$/D', $part, $found) &&
                null === ProjectNameParam::value($ctx, $point, $found[1])) {
                $missing[] = $found[1];
            }
        }
        return $missing;
    }

    /** @return list<string> */
    private static function pathParams(mixed $point): array
    {
        $pl = \Voxgig\Struct\Struct::getpath($point, 'args.params');
        $names = [];
        foreach (is_array($pl) ? $pl : [] as $pd) {
            $name = \Voxgig\Struct\Struct::getprop($pd, 'name');
            if (is_string($name)) {
                $names[] = $name;
            }
        }
        return $names;
    }

    // Whether the call or its entity holds a select.exist key of a point: one
    // of the point's path parameters wherever param() would find it, any other
    // key in the call's argument, the entity's selector or what a handle's call
    // takes.
    private static function present(ProjectNameContext $ctx, mixed $reqselector, mixed $selector,
        mixed $point, string $key): bool
    {
        if (in_array($key, self::pathParams($point), true)) {
            return null !== ProjectNameParam::value($ctx, $point, $key);
        }
        if (null !== \Voxgig\Struct\Struct::getprop($reqselector, $key) ||
            null !== \Voxgig\Struct\Struct::getprop($selector, $key)) {
            return true;
        }
        foreach (['query', 'header', 'cookie'] as $kind) {
            foreach (ProjectNameParam::declaredArgs($point, $kind) as $arg) {
                if ($key === \Voxgig\Struct\Struct::getprop($arg, 'name') &&
                    null !== ProjectNameParam::handleArg($ctx, $point, $kind, $arg)) {
                    return true;
                }
            }
        }
        return false;
    }

    // Whether the call gives what another point asks for beyond all this one does.
    private static function outdone(ProjectNameContext $ctx, mixed $reqselector, mixed $point): bool
    {
        foreach ((array)\Voxgig\Struct\Struct::getpath($point, 'select.unless') as $names) {
            $given = array_filter($names, fn($name) => self::present($ctx, $reqselector, null, $point, $name));
            if (count($names) === count($given)) {
                return true;
            }
        }
        return false;
    }

    // How many of a point's path parameters the call's own argument names,
    // under the parameter's name or the point's alias for it.
    private static function named(mixed $reqselector, mixed $point): int
    {
        $count = 0;
        foreach (self::pathParams($point) as $name) {
            $akey = ProjectNameParam::alias($point, $name);
            if (null !== \Voxgig\Struct\Struct::getprop($reqselector, $name) ||
                ('' !== $akey && null !== \Voxgig\Struct\Struct::getprop($reqselector, $akey))) {
                $count++;
            }
        }
        return $count;
    }

    // Once the point is known, a body of bytes it answers is refused and the
    // sources its binary fields carry are lifted out of the data.
    /**
     * @param ProjectNameContext $ctx
     * @return array{0: array<string, mixed>|null, 1: ?ProjectNameError}
     */
    public static function call(ProjectNameContext $ctx): array
    {
        [$point, $err] = self::select($ctx);
        if (null !== $err) {
            return [null, $err];
        }
        $err = ProjectNameBinaryUtility::bytesRefused($ctx) ?? ProjectNameBinaryUtility::liftSources($ctx);
        return null === $err ? [$point, null] : [null, $err];
    }

    private static function select(ProjectNameContext $ctx): array
    {
        if (isset($ctx->out['point'])) {
            // A PrePoint feature hook (e.g. rbac) can short-circuit endpoint
            // resolution by placing an error in ctx.out.point; surface it as
            // the pipeline error so the network is never touched (the PHP
            // analogue of the TS `ctx.out.point instanceof Error` check).
            if ($ctx->out['point'] instanceof ProjectNameError) {
                return [null, $ctx->out['point']];
            }
            $ctx->point = $ctx->out['point'];
            return [$ctx->point, null];
        }

        $op = $ctx->op;

        $allowop = ProjectNameOption::option($ctx, ProjectNameOption::derived('allowop'));
        foreach (ProjectNameOpKey::held($ctx) as $held) {
            $admitted = false;
            foreach (ProjectNameOpKey::keys($ctx, $held) as $key) {
                $admitted = $admitted || ProjectNameOption::allows($allowop, $key);
            }
            if (!$admitted) {
                $allow_op = ProjectNameOption::option($ctx, ProjectNameOption::entry('allow.op'));
                $shown = ProjectNameOption::listed($allow_op);
                $named = null === $held[1] ? $held[0] : $held[0] . ':' . $held[1];
                return [null, $ctx->make_error('point_op_allow',
                    "Operation \"{$named}\" not allowed by SDK option " .
                    ProjectNameOption::path('allow.op') . " value: \"{$shown}\"")];
            }
        }

        if (empty($op->points)) {
            return [null, $ctx->make_error('point_no_points',
                "Operation \"{$op->name}\" has no endpoint definitions.")];
        }

        $transfer = ProjectNameTransfer::callTransfer($ctx);
        $linking = $transfer['linking'] ?? null;
        $points = null === $linking ? $op->points : array_values(array_filter($op->points, $linking));

        $reqselector = $op->input === 'data' ? $ctx->reqdata : $ctx->reqmatch;
        $selector = $op->input === 'data' ? $ctx->data : $ctx->match;

        // A lone point still needs the call's action to agree with its own;
        // the selection below refuses a mismatch either way.
        if (count($points) === 1 &&
            \Voxgig\Struct\Struct::getprop($reqselector, '$action') ===
            \Voxgig\Struct\Struct::getprop(
                \Voxgig\Struct\Struct::getprop($points[0], 'select'), '$action')) {
            $ctx->point = $points[0];
        } else {
            // Of the points the call satisfies, the one whose path it names
            // most closely; the first of equals.
            $point = null;
            $best = -1;
            foreach ($points as $p) {
                $select_def = ProjectNameHelpers::to_map(\Voxgig\Struct\Struct::getprop($p, 'select'));
                $found = true;

                // An empty stored match is falsy in PHP; the point's exist
                // list is tested regardless.
                if (null !== $selector && $select_def) {
                    $exist = \Voxgig\Struct\Struct::getprop($select_def, 'exist');
                    if (is_array($exist)) {
                        foreach ($exist as $ek) {
                            if (!self::present($ctx, $reqselector, $selector, $p, (string)$ek)) {
                                $found = false;
                                break;
                            }
                        }
                    }
                }

                if ($found) {
                    $req_action = \Voxgig\Struct\Struct::getprop($reqselector, '$action');
                    $select_action = \Voxgig\Struct\Struct::getprop($select_def, '$action');
                    if ($req_action !== $select_action) {
                        $found = false;
                    }
                }

                if ($found && !self::outdone($ctx, $reqselector, $p)) {
                    $score = self::named($reqselector, $p);
                    if ($best < $score) {
                        $point = $p;
                        $best = $score;
                    }
                }
            }
            $matched = -1 < $best;

            // select.exist can list more than the params needed to pick a
            // point, so nothing matches — fall back to the entity's own
            // route rather than the last point.
            if (!$matched) {
                // A link that a record or a token holds needs no request, so no route.
                $held = true === ($transfer['held'] ?? null);

                // A request naming an action reaches here only because that
                // action's own point failed its exist test, so it is
                // unbuildable whatever we pick. Refuse it BEFORE choosing a
                // fallback: the guard below compares the chosen point's
                // $action and would wave the request through whenever the
                // fallback lands on the action point itself.
                $unmatched_action = $reqselector
                    ? \Voxgig\Struct\Struct::getprop($reqselector, '$action') : null;
                $acting = null === $unmatched_action ? [] : array_values(array_filter($points,
                    fn($cand) => $unmatched_action === \Voxgig\Struct\Struct::getprop(
                        \Voxgig\Struct\Struct::getprop($cand, 'select'), '$action')));
                if (0 < count($acting) && !$held) {
                    $missing = [];
                    foreach ($acting as $cand) {
                        $exist = \Voxgig\Struct\Struct::getprop(
                            \Voxgig\Struct\Struct::getprop($cand, 'select'), 'exist');
                        foreach (is_array($exist) ? $exist : [] as $ek) {
                            $key = (string)$ek;
                            if (!self::present($ctx, $reqselector, $selector, $cand, $key) &&
                                !in_array($key, $missing, true)) {
                                $missing[] = $key;
                            }
                        }
                    }
                    return [null, $ctx->make_error('point_no_match',
                        "Operation \"{$op->name}\" action \"" .
                        \Voxgig\Struct\Struct::stringify($unmatched_action) .
                        '" has no endpoint whose required fields are all given (missing: ' .
                        implode(', ', $missing) . ').')];
                }
                if (null !== $unmatched_action && 0 === count($acting)) {
                    return [null, $ctx->make_error('point_action_invalid',
                        "Operation \"{$op->name}\" action \"" .
                        \Voxgig\Struct\Struct::stringify($unmatched_action) .
                        "\" is not valid.")];
                }

                // A terminal parameter marks a record route (/boards/{id});
                // a cross-reference ends in the relationship's name
                // (/posts/{id}/author). Failing that, the shallower wins.
                $parts_len = function ($p) {
                    $parts = \Voxgig\Struct\Struct::getprop($p, 'parts');
                    return is_array($parts) ? count($parts) : 0;
                };
                $terminal_param = function ($p) {
                    $parts = \Voxgig\Struct\Struct::getprop($p, 'parts');
                    if (!is_array($parts) || 0 === count($parts)) {
                        return false;
                    }
                    $last = $parts[count($parts) - 1];
                    return is_string($last) && 0 === strpos($last, '{');
                };
                $own_point = function (array $cands) use ($parts_len, $terminal_param) {
                    $best = $cands[0];
                    foreach ($cands as $p) {
                        if ($terminal_param($p) !== $terminal_param($best)) {
                            if ($terminal_param($p)) {
                                $best = $p;
                            }
                        } elseif ($parts_len($p) < $parts_len($best)) {
                            $best = $p;
                        }
                    }
                    return $best;
                };

                if (0 < count($acting)) {
                    $point = $acting[0];
                } else {
                    // A call without an action falls back to a point without one,
                    // as generation does, and only to a route the call can fill.
                    $plain = array_values(array_filter($points, fn($p) => null ===
                        \Voxgig\Struct\Struct::getprop(
                            ProjectNameHelpers::to_map(\Voxgig\Struct\Struct::getprop($p, 'select')), '$action')));
                    if (0 === count($plain)) {
                        return [null, $ctx->make_error('point_action_required',
                            "Operation \"{$op->name}\" has only action endpoints; pass \$action to choose one.")];
                    }

                    $fillable = array_values(array_filter($plain,
                        fn($p) => $held || 0 === count(self::unfilled($ctx, $p))));

                    if (0 === count($fillable)) {
                        return [null, $ctx->make_error('point_no_match',
                            "Operation \"{$op->name}\" has no endpoint whose path parameters are all given (missing: " .
                            implode(', ', self::unfilled($ctx, $own_point($plain))) . ").")];
                    }

                    $point = $own_point($fillable);
                }
            }

            if ($reqselector) {
                $req_action = \Voxgig\Struct\Struct::getprop($reqselector, '$action');
                if ($req_action && $point) {
                    $point_select = ProjectNameHelpers::to_map(\Voxgig\Struct\Struct::getprop($point, 'select'));
                    $point_action = \Voxgig\Struct\Struct::getprop($point_select, '$action');
                    if ($req_action !== $point_action) {
                        return [null, $ctx->make_error('point_action_invalid',
                            "Operation \"{$op->name}\" action \"" . \Voxgig\Struct\Struct::stringify($req_action) . "\" is not valid.")];
                    }
                }
            }

            $ctx->point = $point;
        }

        return [$ctx->point, null];
    }
}
