<?php
declare(strict_types=1);

// ProjectName SDK pipeline test
//
// Direct unit tests for the operation-pipeline utilities. The generated
// entity tests exercise the happy path; these drive the error and edge
// branches (missing spec/response/result, 4xx handling, transport
// failures, feature ordering, auth header shaping) that a normal
// success-path op never reaches. Mirrors tm/ts/test/pipeline.test.ts,
// adapted to the PHP utility APIs (tuple `[value, err]` returns instead of
// returned Error values).
//
// Inapplicable TS cases (noted rather than ported):
// - "a body-parse exception is captured on result.err": the PHP
//   result_body utility calls the response json closure without a guard,
//   so a throwing body surfaces as an exception, not on result->err.
// - makeFetchDef "inits a missing result": covered, but note the PHP
//   make_fetch_def builds the URL through make_url (spec parts/path), not
//   inline.

require_once __DIR__ . '/../projectname_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\Framework\TestCase;

// Fake client exposing exactly the options map a test wants, set where this
// SDK's model sets each option.
class PlClient
{
    public string $mode = 'test';
    public array $features = [];
    public array $options;

    public function __construct(array $options = [])
    {
        $this->options = Runner::atPath($options);
    }
}

// Fake entity for the make_result list wrap: make() yields an item that
// records the data it was given.
class PlEntityItem
{
    public mixed $data = [];

    public function data_set(mixed $d): void
    {
        $this->data = $d;
    }
}

class PlEntity
{
    public array $made = [];

    public function get_name(): string
    {
        return 'x';
    }

    public function make(): PlEntityItem
    {
        $item = new PlEntityItem();
        $this->made[] = $item;
        return $item;
    }
}

// The types a program holds its values in.
enum PlWord: string
{
    case Open = 'open';
    case Post = 'post';
}

enum PlLevel
{
    case Low;
}

class PipelineTest extends TestCase
{
    private static function utility(): ProjectNameUtility
    {
        return new ProjectNameUtility();
    }

    // Transport-shaped response array with a re-readable body.
    private static function resp(int $status, mixed $data = null, array $headers = []): array
    {
        $h = [];
        foreach ($headers as $k => $v) {
            $h[strtolower((string)$k)] = $v;
        }
        return [
            'status' => $status,
            'statusText' => $status < 400 ? 'OK' : 'ERR',
            'body' => 'body',
            'json' => function () use ($data) { return $data; },
            'headers' => $h,
        ];
    }

    private static function ctx(array $over = []): ProjectNameContext
    {
        $utility = $over['utility'] ?? self::utility();
        $client = $over['client'] ?? new PlClient(['base' => 'http://h']);
        $ctx = new ProjectNameContext([
            'client' => $client,
            'utility' => $utility,
        ], null);
        $ctx->op = new ProjectNameOperation(['name' => 'load', 'entity' => 'x']);
        foreach ($over as $k => $v) {
            if ($k === 'utility' || $k === 'client') {
                continue;
            }
            $ctx->$k = 'options' === $k ? Runner::atPath($v) : $v;
        }
        return $ctx;
    }

    private static function code(mixed $err): string
    {
        return ($err instanceof ProjectNameError) ? $err->sdk_code : '';
    }

    // A body that counts the times it is let go.
    private static function letGo(): object
    {
        return new class {
            public int $released = 0;

            public function close(): void
            {
                $this->released++;
            }
        };
    }

    // A response whose body counts the times it is let go.
    private static function counted(int $status, object $body): array
    {
        return array_merge(self::resp($status, ['ok' => $status < 400]), ['body' => $body]);
    }

    // An object is a map to the struct port, so it is a map to a cookie
    // argument: its properties go out as pairs, read through the port.
    public function test_prepare_headers_cookie_object(): void
    {
        $utility = self::utility();
        $ctx = self::ctx([
            'utility' => $utility,
            'point' => ['args' => ['cookie' => [['name' => 'prefs', 'orig' => 'prefs', 'kind' => 'cookie']]]],
            'reqmatch' => ['prefs' => (object) ['size' => 2, 'lang' => 'en gb']],
        ]);
        $headers = ($utility->prepare_headers)($ctx);
        $this->assertSame('lang=en%20gb; size=2', $headers['cookie'] ?? null);
    }


    // --- feature order ------------------------------------------------------
    // options['feature'] accepts an ordered LIST (developer add-order) or a map
    // (defaults test-first); make_options records the resolved order in the
    // featureorder slot of the client's option table.

    // The config declares each feature named here, and the server the options
    // name: make_options refuses any other.
    private static function made(mixed $feature): ProjectNameContext
    {
        $utility = self::utility();
        $client = new PlClient([]);
        $ctx = new ProjectNameContext([
            'client' => $client,
            'utility' => $utility,
        ], null);
        $ctx->options = Runner::atPath(['feature' => $feature]);
        $named = Runner::walk($ctx->options, Runner::pathOf('server.name'));
        $ctx->config = ['options' => [], 'servers' => [['name' => $named, 'url' => 'https://order.example.test']],
            'feature' => ['cache' => [], 'metrics' => [], 'retry' => [], 'station' => [], 'test' => []]];
        ($utility->make_options)($ctx);
        return $ctx;
    }

    // The order is of the active ones, as the constructor reads it: an option
    // filled in names its feature too.
    private static function resolve_order(mixed $feature): string
    {
        $ctx = self::made($feature);
        $order = ProjectNameOption::option($ctx, ProjectNameOption::derived('featureorder')) ?? [];
        return implode(',', array_filter($order, static fn(string $name): bool =>
            true === ProjectNameOption::featureOption($ctx, $name, 'active')));
    }

    public function test_feature_order_map_is_test_first(): void
    {
        $this->assertSame('test,metrics', self::resolve_order([
            'metrics' => ['active' => true],
            'test' => ['active' => true],
        ]));
    }

    public function test_feature_order_list_preserves_order(): void
    {
        $this->assertSame('metrics,test', self::resolve_order([
            ['name' => 'metrics', 'active' => true],
            ['name' => 'test', 'active' => true],
        ]));
    }

    // Station special case, mirroring test's: its transport wrap must sit
    // immediately outside the base transport, so map-form activation hoists
    // it to just after test - or first, when no test entry exists.
    public function test_feature_order_map_hoists_station_after_test(): void
    {
        $this->assertSame('test,station,metrics', self::resolve_order([
            'metrics' => ['active' => true],
            'station' => ['active' => true],
            'test' => ['active' => true],
        ]));
    }

    public function test_feature_order_map_hoists_station_first_without_test(): void
    {
        $this->assertSame('station,metrics', self::resolve_order([
            'metrics' => ['active' => true],
            'station' => ['active' => true],
        ]));
    }

    public function test_feature_order_no_test_deterministic(): void
    {
        $this->assertSame('cache,retry', self::resolve_order([
            'retry' => ['active' => true],
            'cache' => ['active' => true],
        ]));
    }


    // --- make_point + make_spec ---------------------------------------------

    public function test_make_point_rejects_a_disallowed_operation(): void
    {
        $ctx = self::ctx(['options' => ['allow' => ['op' => ['load']]]]);
        $ctx->op = new ProjectNameOperation(['name' => 'nope', 'entity' => 'x']);
        [$point, $err] = ProjectNameMakePoint::call($ctx);
        $this->assertNull($point);
        $this->assertSame('point_op_allow', self::code($err));
    }

    public function test_make_point_rejects_an_operation_with_no_endpoints(): void
    {
        $ctx = self::ctx(['options' => ['allow' => ['op' => ['load', 'list', 'create', 'update', 'remove']]]]);
        $ctx->op = new ProjectNameOperation(['name' => 'load', 'entity' => 'x', 'points' => []]);
        [$point, $err] = ProjectNameMakePoint::call($ctx);
        $this->assertNull($point);
        $this->assertSame('point_no_points', self::code($err));
    }

    public function test_make_point_returns_the_single_point(): void
    {
        $point = ['method' => 'GET', 'parts' => ['a']];
        $ctx = self::ctx(['options' => ['allow' => ['op' => ['load', 'list', 'create', 'update', 'remove']]]]);
        $ctx->op = new ProjectNameOperation(['name' => 'load', 'entity' => 'x', 'points' => [$point]]);
        [$got, $err] = ProjectNameMakePoint::call($ctx);
        $this->assertNull($err);
        $this->assertSame($point, $got);
    }

    public function test_make_point_short_circuits_a_feature_supplied_point(): void
    {
        $preset = ['method' => 'GET'];
        $ctx = self::ctx();
        $ctx->out['point'] = $preset;
        [$got, $err] = ProjectNameMakePoint::call($ctx);
        $this->assertNull($err);
        $this->assertSame($preset, $got);
    }

    public function test_make_point_surfaces_a_feature_supplied_error(): void
    {
        // The rbac feature places its denial in ctx.out.point (PrePoint);
        // make_point must surface it as the pipeline error before any
        // endpoint resolution or network activity.
        $ctx = self::ctx();
        $denial = $ctx->make_error('rbac_denied', 'Permission "admin" required for operation "load"');
        $ctx->out['point'] = $denial;
        [$got, $err] = ProjectNameMakePoint::call($ctx);
        $this->assertNull($got);
        $this->assertSame($denial, $err);
        $this->assertSame('rbac_denied', self::code($err));
    }

    public function test_make_point_an_allow_list_entry_may_name_an_action(): void
    {
        $plain = ['method' => 'GET', 'parts' => ['episode', '{id}'], 'select' => ['exist' => ['id']]];
        $audio = ['method' => 'GET', 'parts' => ['episode', '{id}', 'audio'],
            'select' => ['exist' => ['id'], '$action' => 'audio']];
        $point = function (string $allow, array $reqmatch) use ($plain, $audio) {
            $ctx = self::ctx(['options' => ['allow' => ['op' => [$allow]]], 'reqmatch' => $reqmatch, 'match' => []]);
            $ctx->op = new ProjectNameOperation([
                'name' => 'load', 'entity' => 'episode', 'input' => 'match', 'points' => [$plain, $audio]]);
            [$got, $err] = ProjectNameMakePoint::call($ctx);
            return null === $err ? $got : self::code($err);
        };
        $audioReq = ['$action' => 'audio', 'id' => 'e1'];
        $recordReq = ['id' => 'e1'];
        $this->assertSame($audio, $point('episode.load:audio', $audioReq));
        $this->assertSame('point_op_allow', $point('episode.load:audio', $recordReq));
        $this->assertSame($audio, $point('Episode.Load:AUDIO', $audioReq));
        $this->assertSame('point_op_allow', $point('episode.load:video', $audioReq));
        $this->assertSame($audio, $point('episode.load', $audioReq));
        $this->assertSame($audio, $point('load', $audioReq));
        $this->assertSame($plain, $point('load', $recordReq));
        $this->assertSame('point_op_allow', $point('list', $recordReq));
    }

    public function test_make_point_an_action_refusal_names_the_action(): void
    {
        $ctx = self::ctx(['options' => ['allow' => ['op' => ['list']]], 'reqmatch' => ['$action' => 'audio']]);
        $ctx->op = new ProjectNameOperation([
            'name' => 'load', 'entity' => 'episode', 'input' => 'match', 'points' => [['parts' => ['a']]]]);
        [, $err] = ProjectNameMakePoint::call($ctx);
        $this->assertStringContainsString('Operation "load:audio"', $err->getMessage());
    }

    public function test_make_spec_short_circuits_a_feature_supplied_spec(): void
    {
        $preset = new ProjectNameSpec(['method' => 'GET']);
        $ctx = self::ctx();
        $ctx->out['spec'] = $preset;
        [$got, $err] = ProjectNameMakeSpec::call($ctx);
        $this->assertNull($err);
        $this->assertSame($preset, $got);
    }


    // --- make_response ---------------------------------------------------------

    public function test_make_response_guards_missing_spec_response_result(): void
    {
        $ctx = self::ctx([
            'spec' => null,
            'response' => new ProjectNameResponse([]),
            'result' => new ProjectNameResult([]),
        ]);
        [, $err] = ProjectNameMakeResponse::call($ctx);
        $this->assertSame('response_no_spec', self::code($err));

        $ctx = self::ctx([
            'spec' => new ProjectNameSpec([]),
            'response' => null,
            'result' => new ProjectNameResult([]),
        ]);
        [, $err] = ProjectNameMakeResponse::call($ctx);
        $this->assertSame('response_no_response', self::code($err));

        $ctx = self::ctx([
            'spec' => new ProjectNameSpec([]),
            'response' => new ProjectNameResponse([]),
            'result' => null,
        ]);
        [, $err] = ProjectNameMakeResponse::call($ctx);
        $this->assertSame('response_no_result', self::code($err));
    }

    public function test_make_response_4xx_sets_result_err_and_copies_headers(): void
    {
        $ctx = self::ctx([
            'spec' => new ProjectNameSpec(['step' => 's']),
            'response' => new ProjectNameResponse(self::resp(404, null, ['x-a' => '1'])),
            'result' => new ProjectNameResult([]),
        ]);
        [, $err] = ProjectNameMakeResponse::call($ctx);
        $this->assertNull($err);
        $this->assertNotNull($ctx->result->err);
        $this->assertSame(404, $ctx->result->status);
        $this->assertSame('1', $ctx->result->headers['x-a']);
        $this->assertFalse($ctx->result->ok);
    }

    public function test_make_response_2xx_parses_the_body_and_marks_ok(): void
    {
        $ctx = self::ctx([
            'spec' => new ProjectNameSpec(['step' => 's']),
            'response' => new ProjectNameResponse(self::resp(200, ['v' => 1])),
            'result' => new ProjectNameResult([]),
        ]);
        [, $err] = ProjectNameMakeResponse::call($ctx);
        $this->assertNull($err);
        $this->assertTrue($ctx->result->ok);
        $this->assertSame(['v' => 1], $ctx->result->body);
    }

    public function test_make_response_records_to_ctrl_explain_when_explain_is_on(): void
    {
        $ctx = self::ctx([
            'spec' => new ProjectNameSpec(['step' => 's']),
            'response' => new ProjectNameResponse(self::resp(200, ['v' => 2])),
            'result' => new ProjectNameResult([]),
        ]);
        $ctx->ctrl->explain = ['on' => true];
        ProjectNameMakeResponse::call($ctx);
        $this->assertNotNull($ctx->ctrl->explain['result'] ?? null);
    }

    public function test_make_response_short_circuits_a_feature_supplied_response(): void
    {
        $preset = new ProjectNameResponse(self::resp(299));
        $ctx = self::ctx([
            'spec' => new ProjectNameSpec([]),
            'response' => new ProjectNameResponse([]),
            'result' => new ProjectNameResult([]),
        ]);
        $ctx->out['response'] = $preset;
        [$got, $err] = ProjectNameMakeResponse::call($ctx);
        $this->assertNull($err);
        $this->assertSame($preset, $got);
    }

    // A failed call's answer that offers no json(): no step reads its body.
    public function test_make_response_an_unread_answer_to_a_failed_call_is_let_go_once(): void
    {
        $shapes = [];
        foreach ([['its own error', 200, false], ['a failed status', 503, false], ['read by its json', 503, true]]
            as [$shape, $status, $reads]) {
            $body = self::letGo();
            $answer = self::counted($status, $body);
            if (!$reads) {
                unset($answer['json']);
            }
            if (200 === $status) {
                $answer['err'] = new ProjectNameError('own', 'own');
            }
            $ctx = self::ctx([
                'spec' => new ProjectNameSpec(['step' => 's']),
                'response' => new ProjectNameResponse($answer),
                'result' => new ProjectNameResult([]),
            ]);
            [, $err] = ProjectNameMakeResponse::call($ctx);
            $this->assertNull($err, $shape);
            $this->assertNotNull($ctx->result->err, $shape);
            $shapes[$shape] = $body->released;
        }
        $this->assertSame(['its own error' => 1, 'a failed status' => 1, 'read by its json' => 0], $shapes,
            'the answers were let go ' . json_encode($shapes) . ' time(s)');
    }


    // --- make_result -----------------------------------------------------------

    public function test_make_result_guards_missing_spec_and_result(): void
    {
        $ctx = self::ctx(['spec' => null, 'result' => new ProjectNameResult([])]);
        [, $err] = ProjectNameMakeResult::call($ctx);
        $this->assertSame('result_no_spec', self::code($err));

        $ctx = self::ctx(['spec' => new ProjectNameSpec([]), 'result' => null]);
        [, $err] = ProjectNameMakeResult::call($ctx);
        $this->assertSame('result_no_result', self::code($err));
    }

    public function test_make_result_list_op_wraps_resdata_into_entity_instances(): void
    {
        $entity = new PlEntity();
        $ctx = self::ctx([
            'entity' => $entity,
            'spec' => new ProjectNameSpec(['step' => 's']),
            'result' => new ProjectNameResult(['ok' => true, 'resdata' => [['a' => 1], 'b.md']]),
        ]);
        $ctx->op = new ProjectNameOperation(['name' => 'list', 'entity' => 'x']);
        [$result, $err] = ProjectNameMakeResult::call($ctx);
        $this->assertNull($err);
        $this->assertCount(2, $result->resdata);
        $this->assertCount(2, $entity->made);
        $this->assertSame(['a' => 1], $result->resdata[0]->data);
        $this->assertSame('b.md', $result->resdata[1]->data);
    }

    public function test_make_result_empty_list_yields_empty_resdata(): void
    {
        $entity = new PlEntity();
        $ctx = self::ctx([
            'entity' => $entity,
            'spec' => new ProjectNameSpec(['step' => 's']),
            'result' => new ProjectNameResult(['ok' => true, 'resdata' => []]),
        ]);
        $ctx->op = new ProjectNameOperation(['name' => 'list', 'entity' => 'x']);
        [$result, $err] = ProjectNameMakeResult::call($ctx);
        $this->assertNull($err);
        $this->assertSame([], $result->resdata);
        $this->assertCount(0, $entity->made);
    }

    public function test_make_result_short_circuits_on_a_preset_result(): void
    {
        $preset = new ProjectNameResult(['ok' => true]);
        $ctx = self::ctx([
            'spec' => new ProjectNameSpec([]),
            'result' => new ProjectNameResult([]),
        ]);
        $ctx->out['result'] = $preset;
        [$got, $err] = ProjectNameMakeResult::call($ctx);
        $this->assertNull($err);
        $this->assertSame($preset, $got);
    }

    private const ITEMS = [['id' => 'item0'], ['id' => 'item1'], ['id' => 'item2']];

    // The first entity the client makes that has an operation, whatever this
    // API names it.
    private function an_entity(object $client, string $op = 'make'): object
    {
        $methods = get_class_methods($client);
        sort($methods);
        foreach ($methods as $m) {
            if (!preg_match('/^[A-Z]/', $m)) {
                continue;
            }
            try {
                $ent = $client->$m();
            } catch (\Throwable $e) {
                continue;
            }
            if (is_object($ent) && method_exists($ent, $op)) {
                return $ent;
            }
        }
        $this->markTestSkipped('this SDK has no entity with a ' . $op);
    }

    // One holds what it loaded, which would choose the record a later write goes to.
    public function test_each_call_of_an_accessor_gives_an_entity_of_its_own(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $ent = $this->an_entity($client);
        $ent->match_set(['id' => 'a']);
        $next = $this->an_entity($client);
        $this->assertSame($ent::class, $next::class);
        $this->assertNotSame($ent, $next);
        $this->assertSame([], $next->match_get());
    }

    // A hook that records each name it fires, in front of the client's own.
    private static function recording(ProjectNameUtility $utility, array &$fired): void
    {
        $hook = $utility->feature_hook;
        $utility->feature_hook = function ($ctx, $name) use ($hook, &$fired) {
            $fired[] = $name;
            return $hook($ctx, $name);
        };
    }

    private static function held(object $ent, string $name): mixed
    {
        return (fn() => $this->$name)->call($ent);
    }

    public function test_make_result_each_listed_record_is_one_entity_on_the_client_utility(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $ent = $this->an_entity($client);
        $utility = $client->get_root_ctx()->utility;
        $fired = [];
        self::recording($utility, $fired);

        $ctx = ($utility->make_context)(['opname' => 'list'], self::held($ent, '_entctx'));
        $ctx->spec = new ProjectNameSpec(['step' => 's']);
        $ctx->result = new ProjectNameResult(['ok' => true, 'resdata' => self::ITEMS]);
        [$result, $err] = ($utility->make_result)($ctx);
        $this->assertNull($err);

        $counts = array_map(
            fn($name) => count(array_keys($fired, $name, true)),
            ['PostConstructEntity', 'SetData', 'GetData'],
        );
        $this->assertSame([3, 3, 0], $counts);
        foreach ($result->resdata as $listed) {
            $this->assertSame($utility, self::held($listed, '_utility'));
        }
        $this->assertSame(self::ITEMS, array_map(fn($listed) => $listed->data_get(), $result->resdata));
    }

    public function test_an_entity_sees_a_utility_member_the_client_sets_after_the_entity_was_made(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $ent = $this->an_entity($client);
        $seen = [];
        self::recording($client->get_root_ctx()->utility, $seen);
        $ent->data_set(['id' => 'item0']);
        $this->assertSame(['SetData'], $seen);
    }

    public function test_get_utility_copies_every_member_the_client_utility_holds(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_root_ctx()->utility;
        $markers = [];
        foreach (array_keys(get_object_vars($utility)) as $name) {
            if ('custom' !== $name) {
                $markers[$name] = 'marker:' . $name;
                $utility->$name = $markers[$name];
            }
        }
        $utility->custom = ['extra' => 'marker:custom'];

        $copied = $client->get_utility();
        $held = [];
        foreach (array_keys($markers) as $name) {
            $held[$name] = $copied->$name;
        }
        $this->assertSame($markers, $held);
        $this->assertSame($utility->custom, $copied->custom);
    }


    // --- make_request -----------------------------------------------------------

    public function test_make_request_guards_a_missing_spec(): void
    {
        $ctx = self::ctx(['spec' => null]);
        [, $err] = ProjectNameMakeRequest::call($ctx);
        $this->assertSame('request_no_spec', self::code($err));
    }

    public function test_make_request_a_transport_error_is_carried_on_the_response(): void
    {
        $utility = self::utility();
        $boom = new ProjectNameError('boom', 'boom');
        $utility->fetcher = function (ProjectNameContext $_c, string $_u, array $_f) use ($boom): array {
            return [null, $boom];
        };
        $ctx = self::ctx([
            'utility' => $utility,
            'spec' => new ProjectNameSpec(['step' => 's', 'method' => 'GET', 'base' => 'http://h', 'parts' => ['a']]),
        ]);
        [$response, $err] = ProjectNameMakeRequest::call($ctx);
        $this->assertNull($err);
        $this->assertSame($boom, $response->err);
    }

    public function test_make_request_a_null_transport_result_becomes_a_response_error(): void
    {
        $utility = self::utility();
        $utility->fetcher = function (ProjectNameContext $_c, string $_u, array $_f): array {
            return [null, null];
        };
        $ctx = self::ctx([
            'utility' => $utility,
            'spec' => new ProjectNameSpec(['step' => 's', 'method' => 'GET', 'base' => 'http://h', 'parts' => ['a']]),
        ]);
        [$response, $err] = ProjectNameMakeRequest::call($ctx);
        $this->assertNull($err);
        $this->assertNotNull($response->err);
        $this->assertSame('request_no_response', self::code($response->err));
    }

    public function test_make_request_a_normal_transport_response_is_wrapped(): void
    {
        $utility = self::utility();
        $utility->fetcher = function (ProjectNameContext $_c, string $_u, array $_f): array {
            return [PipelineTest::resp_public(200, ['a' => 1]), null];
        };
        $ctx = self::ctx([
            'utility' => $utility,
            'spec' => new ProjectNameSpec(['step' => 's', 'method' => 'GET', 'base' => 'http://h', 'parts' => ['a']]),
        ]);
        [$response, $err] = ProjectNameMakeRequest::call($ctx);
        $this->assertNull($err);
        $this->assertInstanceOf(ProjectNameResponse::class, $response);
        $this->assertSame(200, $response->status);
    }

    public function test_make_request_records_the_fetchdef_to_ctrl_explain(): void
    {
        $utility = self::utility();
        $utility->fetcher = function (ProjectNameContext $_c, string $_u, array $_f): array {
            return [PipelineTest::resp_public(200, []), null];
        };
        $ctx = self::ctx([
            'utility' => $utility,
            'spec' => new ProjectNameSpec(['step' => 's', 'method' => 'GET', 'base' => 'http://h', 'parts' => ['a']]),
        ]);
        $ctx->ctrl->explain = ['on' => true];
        ProjectNameMakeRequest::call($ctx);
        $this->assertNotNull($ctx->ctrl->explain['fetchdef'] ?? null);
    }

    public function test_the_cleaned_explain_record_keeps_the_body_size_never_a_sensitive_field(): void
    {
        $field = 'CANARY-PW-j4k8m2n6p0';
        $sent = null;
        $utility = self::utility();
        $utility->fetcher = function (ProjectNameContext $_c, string $_u, array $fetchdef) use (&$sent): array {
            $sent = $fetchdef['body'] ?? null;
            return [PipelineTest::resp_public(200, []), null];
        };
        $ctx = self::ctx([
            'utility' => $utility,
            'spec' => new ProjectNameSpec(['step' => 's', 'method' => 'POST', 'base' => 'http://h',
                'parts' => ['a'], 'body' => ['password' => $field, 'title' => 't']]),
        ]);
        $ctx->ctrl->explain = ['on' => true];
        ProjectNameMakeRequest::call($ctx);
        $ctx->ctrl->explain['spec'] = $ctx->spec;
        $ctx->result->ok = true;
        ProjectNameDone::call($ctx);
        $this->assertIsString($sent);
        $this->assertStringContainsString($field, $sent);
        $this->assertStringNotContainsString($field, json_encode($ctx->ctrl->explain, JSON_THROW_ON_ERROR));
        $fetchdef = $ctx->ctrl->explain['fetchdef'];
        $this->assertArrayNotHasKey('body', $fetchdef);
        $this->assertSame(strlen($sent), $fetchdef['bodySize']);
        $this->assertSame('POST', $fetchdef['method']);
    }

    public function test_make_request_a_fetchdef_error_surfaces_as_a_response_error(): void
    {
        $utility = self::utility();
        $utility->make_fetch_def = function (ProjectNameContext $c): array {
            return [null, $c->make_error('fetchdef_boom', 'boom')];
        };
        $ctx = self::ctx([
            'utility' => $utility,
            'spec' => new ProjectNameSpec(['step' => 's', 'method' => 'GET']),
        ]);
        [$response, $err] = ProjectNameMakeRequest::call($ctx);
        $this->assertNull($err);
        $this->assertNotNull($response->err);
        $this->assertSame('fetchdef_boom', self::code($response->err));
        $this->assertSame('postrequest', $ctx->spec->step);
    }

    public function test_make_request_short_circuits_a_feature_supplied_request(): void
    {
        $preset = new ProjectNameResponse(self::resp(201));
        $ctx = self::ctx(['spec' => new ProjectNameSpec([])]);
        $ctx->out['request'] = $preset;
        [$got, $err] = ProjectNameMakeRequest::call($ctx);
        $this->assertNull($err);
        $this->assertSame($preset, $got);
    }

    public function test_make_request_an_answer_beside_an_error_held_as_stream_and_body_is_let_go_once(): void
    {
        $utility = self::utility();
        $body = self::letGo();
        $boom = new ProjectNameError('boom', 'boom');
        $answer = array_merge(self::counted(200, $body), ['stream' => $body]);
        $utility->fetcher = function (ProjectNameContext $_c, string $_u, array $_f) use ($answer, $boom): array {
            return [$answer, $boom];
        };
        $ctx = self::ctx([
            'utility' => $utility,
            'spec' => new ProjectNameSpec(['step' => 's', 'method' => 'GET', 'base' => 'http://h', 'parts' => ['a']]),
        ]);
        [$response, $err] = ProjectNameMakeRequest::call($ctx);
        $this->assertNull($err);
        $this->assertSame($boom, $response->err);
        $this->assertSame(1, $body->released, "the answer was let go {$body->released} time(s)");
    }

    public function test_make_request_an_answer_that_comes_as_the_signal_is_set_is_let_go_once(): void
    {
        $utility = self::utility();
        $body = self::letGo();
        $stopped = false;
        $answer = self::counted(200, $body);
        $utility->fetcher = function (ProjectNameContext $_c, string $_u, array $_f) use ($answer, &$stopped): array {
            $stopped = true;
            return [$answer, null];
        };
        $ctx = self::ctx([
            'utility' => $utility,
            'spec' => new ProjectNameSpec(['step' => 's', 'method' => 'GET', 'base' => 'http://h', 'parts' => ['a']]),
        ]);
        $ctx->ctrl->signal = function () use (&$stopped): bool {
            return $stopped;
        };
        [$response, $err] = ProjectNameMakeRequest::call($ctx);
        $this->assertNull($err);
        $this->assertSame('request_aborted', self::code($response->err));
        $this->assertSame(1, $body->released, "the answer was let go {$body->released} time(s)");
    }


    // --- direct -------------------------------------------------------------

    private static function direct(callable $fetch): array
    {
        // A cache would read the answer itself, and retry ask for another.
        $client = new ProjectNameSDK(Runner::atPath(['auth' => ['active' => false],
            'base' => 'http://direct.test/api', 'system' => ['fetch' => $fetch],
            'feature' => ['cache' => ['active' => false], 'retry' => ['active' => false]]]));
        return $client->direct(['path' => '/thing']);
    }

    public function test_direct_an_answer_returned_beside_an_error_is_let_go_once(): void
    {
        $body = self::letGo();
        $answer = self::counted(200, $body);
        $res = self::direct(fn (string $_u, array $_d): array => [$answer, 'read: connection reset by peer']);
        $this->assertFalse($res['ok']);
        $this->assertNotNull($res['err'] ?? null);
        $this->assertSame(1, $body->released,
            "the answer returned beside the error was let go {$body->released} time(s)");
    }

    public function test_direct_an_answer_whose_body_direct_does_not_read_is_let_go_once(): void
    {
        $shapes = [];
        foreach ([['no content', 204, true], ['no reader', 200, false], ['a null body', 200, true],
            ['read', 200, true]] as [$shape, $status, $reads]) {
            $body = self::letGo();
            $answer = self::counted($status, $body);
            if (!$reads) {
                unset($answer['json']);
            }
            if ('a null body' === $shape) {
                $answer = ['stream' => $body, 'body' => null] + $answer;
            }
            $res = self::direct(fn (string $_u, array $_d): array => [$answer, null]);
            $this->assertTrue($res['ok'], $shape);
            $shapes[$shape] = $body->released;
        }
        $this->assertSame(['no content' => 1, 'no reader' => 1, 'a null body' => 1, 'read' => 0], $shapes,
            'the answers were let go ' . json_encode($shapes) . ' time(s)');
    }

    // Public wrapper so closures above can build responses.
    public static function resp_public(int $status, mixed $data = null, array $headers = []): array
    {
        return self::resp($status, $data, $headers);
    }


    // A Django route answers its slashless form with a relative Location. The
    // transport follows each hop, and answers a "manual" fetch with the 3xx.
    // The server is a child process: PHP serves nothing while it waits.
    public function test_fetcher_follows_a_relative_redirect(): void
    {
        if (!function_exists('proc_open')) {
            $this->markTestSkipped('the server runs in a child process');
        }
        $server = <<<'SERVER'
            $srv = stream_socket_server('tcp://127.0.0.1:0');
            fwrite(STDOUT, explode(':', stream_socket_get_name($srv, false))[1] . "\n");
            fflush(STDOUT);
            $moved = ['/redirect/r1' => [301, '/redirect/r1/'], '/redirect/r1/' => [308, 'done']];
            for ($i = 0; $i < 4 && ($sock = @stream_socket_accept($srv, 20)); $i++) {
                $path = explode(' ', (string)fgets($sock))[1] ?? '';
                while (!in_array(fgets($sock), ["\r\n", "\n", false], true)) {
                }
                fwrite(STDOUT, $path . "\n");
                $hop = $moved[$path] ?? null;
                $body = '/redirect/r1/done' === $path ? '{"id":"r1"}' : '';
                fwrite($sock, 'HTTP/1.1 ' . ($hop[0] ?? ('' === $body ? 404 : 200)) . " X\r\n"
                    . (null === $hop ? '' : "Location: {$hop[1]}\r\n") . "Content-Type: application/json\r\n"
                    . 'Content-Length: ' . strlen($body) . "\r\nConnection: close\r\n\r\n" . $body);
                fclose($sock);
            }
            SERVER;
        $proc = proc_open([PHP_BINARY, '-r', $server], [1 => ['pipe', 'w']], $pipes);
        try {
            $base = 'http://127.0.0.1:' . trim((string)fgets($pipes[1]));
            // A project may start cache for every client, which would answer the second.
            $client = new ProjectNameSDK(Runner::atPath(['base' => $base, 'auth' => ['active' => false],
                'feature' => ['cache' => ['active' => false]]]));
            $utility = $client->get_utility();
            $ctx = ($utility->make_context)(['opname' => 'load', 'client' => $client,
                'utility' => $utility], null);

            [$res, $err] = ($utility->fetcher)($ctx, $base . '/redirect/r1', ['method' => 'GET', 'headers' => []]);
            $this->assertNull($err);
            $this->assertSame(200, $res['status']);
            $this->assertSame(['id' => 'r1'], ($res['json'])());

            [$manual, $merr] = ($utility->fetcher)($ctx, $base . '/redirect/r1',
                ['method' => 'GET', 'headers' => [], 'redirect' => 'manual']);
            $this->assertNull($merr);
            $this->assertSame(301, $manual['status']);
            $this->assertSame("/redirect/r1\n/redirect/r1/\n/redirect/r1/done\n/redirect/r1\n",
                stream_get_contents($pipes[1]));
        } finally {
            proc_terminate($proc);
            proc_close($proc);
        }
    }


    // The stream wrapper sends the request where PHP has no cURL.
    public function test_a_header_whose_value_is_an_empty_text_is_sent(): void
    {
        if (!function_exists('proc_open')) {
            $this->markTestSkipped('the server runs in a child process');
        }
        $server = <<<'SERVER'
            $srv = stream_socket_server('tcp://127.0.0.1:0');
            fwrite(STDOUT, explode(':', stream_socket_get_name($srv, false))[1] . "\n");
            fflush(STDOUT);
            for ($i = 0; $i < 3 && ($sock = @stream_socket_accept($srv, 20)); $i++) {
                $got = [];
                fgets($sock);
                while (!in_array($line = fgets($sock), ["\r\n", "\n", false], true)) {
                    [$name, $value] = explode(':', $line, 2);
                    $got[strtolower($name)] = trim($value);
                }
                $body = json_encode($got);
                fwrite($sock, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                    . 'Content-Length: ' . strlen($body) . "\r\nConnection: close\r\n\r\n" . $body);
                fclose($sock);
            }
            SERVER;
        $proc = proc_open([PHP_BINARY, '-r', $server], [1 => ['pipe', 'w']], $pipes);
        try {
            $base = 'http://127.0.0.1:' . trim((string)fgets($pipes[1]));
            $options = Runner::atPath(['base' => $base, 'auth' => ['active' => false],
                'feature' => ['cache' => ['active' => false]]]);
            $sent = ['x-empty' => '', 'x-blank' => ' ', 'x-text' => 'a'];
            $got = fn (array $headers): array => array_map(fn ($name) => $headers[$name] ?? null, array_keys($sent));
            $client = new ProjectNameSDK($options);
            $utility = $client->get_utility();
            $ctx = ($utility->make_context)(['opname' => 'load', 'client' => $client,
                'utility' => $utility], null);
            foreach (['a request' => [], 'a transfer' => ['transfer' => ['slot' => 'a', 'direction' => 'write']]]
                as $form => $more) {
                [$res, $err] = ($utility->fetcher)($ctx, $base . '/a', ['method' => 'GET', 'headers' => $sent] + $more);
                $this->assertNull($err, $form);
                $this->assertSame(['', '', 'a'], $got(($res['json'])()), $form);
            }

            $code = 'require ' . var_export(realpath(__DIR__ . '/../projectname_sdk.php'), true) . ';'
                . ' $client = new ProjectNameSDK(' . var_export($options, true) . ');'
                . ' $res = $client->direct(["path" => "a", "headers" => ' . var_export($sent, true) . ']);'
                . ' echo json_encode([function_exists("curl_init"), $res["data"] ?? []]);';
            $child = proc_open([PHP_BINARY, '-d', 'disable_functions=curl_init', '-r', $code], [1 => ['pipe', 'w']], $out);
            [$curl, $headers] = json_decode((string)stream_get_contents($out[1]), true) ?? [null, []];
            proc_close($child);
            $this->assertSame([false, ['', '', 'a']], [$curl, $got($headers)]);
        } finally {
            proc_terminate($proc);
            proc_close($proc);
        }
    }


    private const REDIRECT_SECRET = 'REDIRECT-SECRET-q7w3e9r1';
    private const REDIRECT_CREDENTIALS = ['authorization', 'cookie', 'x-api-key', 'private-token', 'x-acme-auth'];

    // x-acme-auth is not a sensitive name: a credential by the value it holds.
    private static function redirect_headers(): array
    {
        return [
            'authorization' => 'Bearer ' . self::REDIRECT_SECRET,
            'cookie' => 'sid=' . self::REDIRECT_SECRET,
            'x-api-key' => self::REDIRECT_SECRET,
            'private-token' => 'pt-12345',
            'x-acme-auth' => 'v1 ' . self::REDIRECT_SECRET,
            'x-tenant' => 'acme',
        ];
    }

    // The API's origin redirects; the other origin, another port, records what
    // reaches it. Both listen in one child process, which prints each request
    // before it answers. The secret is registered as a caller's is: as the
    // client's credential, or, where the client takes none, as a value to
    // clean. $run is handed a fetch answering [res, err, what arrived].
    private function with_redirect_origins(array $options, callable $run): void
    {
        if (!function_exists('proc_open')) {
            $this->markTestSkipped('the servers run in a child process');
        }
        $server = <<<'SERVER'
            $api = stream_socket_server('tcp://127.0.0.1:0');
            $other = stream_socket_server('tcp://127.0.0.1:0');
            $port = fn($srv) => explode(':', stream_socket_get_name($srv, false))[1];
            $otherbase = 'http://127.0.0.1:' . $port($other);
            fwrite(STDOUT, $port($api) . "\n");
            fflush(STDOUT);
            $routes = ['/out' => [302, $otherbase . '/landed'], '/out307' => [307, $otherbase . '/landed'],
                '/in' => [302, '/landed']];
            for (;;) {
                $ready = [$api, $other];
                $none = null;
                if (!stream_select($ready, $none, $none, 20)) {
                    break;
                }
                foreach ($ready as $srv) {
                    $sock = stream_socket_accept($srv, 5);
                    [$method, $path] = explode(' ', (string)fgets($sock)) + [1 => ''];
                    $headers = [];
                    while (!in_array($line = fgets($sock), ["\r\n", "\n", false], true)) {
                        [$name, $value] = explode(':', $line, 2) + [1 => ''];
                        $headers[strtolower($name)] = trim($value);
                    }
                    $length = (int)($headers['content-length'] ?? 0);
                    $sent = 0 < $length ? (string)stream_get_contents($sock, $length) : '';
                    fwrite(STDOUT, json_encode(['where' => $srv === $api ? 'api' : 'other', 'method' => $method,
                        'path' => $path, 'headers' => $headers, 'body' => $sent]) . "\n");
                    fflush(STDOUT);
                    $hop = $srv === $api ? ($routes[$path] ?? null) : null;
                    $body = null === $hop ? '{"id":"r1"}' : '';
                    fwrite($sock, 'HTTP/1.1 ' . ($hop[0] ?? 200) . " X\r\n"
                        . (null === $hop ? '' : "Location: {$hop[1]}\r\n") . "Content-Type: application/json\r\n"
                        . 'Content-Length: ' . strlen($body) . "\r\nConnection: close\r\n\r\n" . $body);
                    fclose($sock);
                }
            }
            SERVER;
        $proc = proc_open([PHP_BINARY, '-r', $server], [1 => ['pipe', 'w']], $pipes);
        try {
            $origin = '127.0.0.1:' . trim((string)fgets($pipes[1]));
            $base = 'http://' . $origin;
            $keys = Runner::credential(self::REDIRECT_SECRET);
            $clean = array_merge(is_array($options['clean'] ?? null) ? $options['clean'] : [],
                [] === $keys ? ['values' => [self::REDIRECT_SECRET]] : []);
            $client = new ProjectNameSDK(Runner::atPath(([] === $clean ? [] : ['clean' => $clean])
                + $options + $keys + ['base' => $base, 'auth' => ['active' => false]]));
            $utility = $client->get_utility();
            $ctx = ($utility->make_context)(['opname' => 'load'], $client->get_root_ctx());
            $run(function (string $path, array $fetchdef) use ($utility, $ctx, $origin, $base, $pipes): array {
                [$res, $err] = ($utility->fetcher)($ctx, $base . $path, $fetchdef);
                // On Windows a read of the pipe waits, so a last request ends the list.
                $last = stream_socket_client('tcp://' . $origin);
                fwrite($last, "GET /end HTTP/1.1\r\n\r\n");
                $arrived = [];
                while (is_array($seen = json_decode((string)fgets($pipes[1]), true)) && '/end' !== $seen['path']) {
                    $arrived[] = $seen;
                }
                fclose($last);
                return [$res, $err, $arrived];
            });
        } finally {
            proc_terminate($proc);
            proc_close($proc);
        }
    }

    private static function arrivals(array $arrived): array
    {
        return array_map(fn($a) => $a['where'] . ' ' . $a['path'], $arrived);
    }

    private function assert_redirect_to_another_origin(array $options): void
    {
        $this->with_redirect_origins($options, function (callable $fetch): void {
            [$res, $err, $arrived] = $fetch('/out', ['method' => 'GET', 'headers' => self::redirect_headers()]);
            $this->assertNull($err);
            $this->assertSame(200, $res['status']);
            $this->assertSame(['api /out', 'other /landed'], self::arrivals($arrived));
            foreach (self::REDIRECT_CREDENTIALS as $name) {
                $this->assertArrayHasKey($name, $arrived[0]['headers'], "the API itself was not sent {$name}");
                $this->assertArrayNotHasKey($name, $arrived[1]['headers'], "another origin was sent {$name}");
            }
            $this->assertSame('acme', $arrived[1]['headers']['x-tenant'] ?? null);
            $this->assertStringNotContainsString(self::REDIRECT_SECRET, json_encode($arrived[1]['headers']));
        });
    }

    public function test_fetcher_redirect_to_another_origin_carries_no_credential(): void
    {
        $this->assert_redirect_to_another_origin([]);
    }

    public function test_fetcher_redirect_to_another_origin_with_clean_off(): void
    {
        $this->assert_redirect_to_another_origin(['clean' => ['active' => false]]);
    }

    public function test_fetcher_redirect_on_the_same_origin_keeps_headers(): void
    {
        $this->with_redirect_origins([], function (callable $fetch): void {
            [$res, $err, $arrived] = $fetch('/in', ['method' => 'GET', 'headers' => self::redirect_headers()]);
            $this->assertNull($err);
            $this->assertSame(200, $res['status']);
            $this->assertSame(['api /in', 'api /landed'], self::arrivals($arrived));
            foreach ([...self::REDIRECT_CREDENTIALS, 'x-tenant'] as $name) {
                $this->assertArrayHasKey($name, $arrived[1]['headers'], "the same origin lost {$name}");
            }
        });
    }

    // A PUT follows nothing. A GET follows, and the transport sends the body
    // it is given.
    public function test_fetcher_redirect_keeps_a_body_on_its_origin(): void
    {
        $this->with_redirect_origins([], function (callable $fetch): void {
            $body = 'BODY-' . self::REDIRECT_SECRET;
            foreach (['PUT', 'GET'] as $method) {
                [$res, $err, $arrived] = $fetch('/out307',
                    ['method' => $method, 'headers' => self::redirect_headers(), 'body' => $body]);
                $this->assertNull($err);
                $this->assertSame(307, $res['status'], $method);
                $this->assertSame(['api /out307'], self::arrivals($arrived), $method);
                $this->assertSame($body, $arrived[0]['body']);
            }
        });
    }


    // The guard writes to STDERR, so it is read from a child process. Nothing
    // listens on port 9: a request the guard let through fails there.
    public function test_get_only_guard_prints_no_query_credential(): void
    {
        if (!function_exists('proc_open')) {
            $this->markTestSkipped('the guard is read from a child process');
        }
        $sdk = realpath(__DIR__ . '/../projectname_sdk.php');
        $code = 'require ' . var_export($sdk, true) . ';'
            . ' $client = new ProjectNameSDK('
            . var_export(Runner::atPath(['base' => 'http://127.0.0.1:9', 'auth' => ['active' => false]]), true) . ');'
            . ' $utility = $client->get_utility();'
            . ' $ctx = ($utility->make_context)(["opname" => "create", "client" => $client,'
            . ' "utility" => $utility], null);'
            . ' $url = "http://127.0.0.1:9/planet/p1?apikey=GUARDKEY01&x=1";'
            . ' [, $err] = ($utility->fetcher)($ctx, $url, ["method" => "POST"]);'
            . ' echo $err->sdk_code, " ", $err->msg, "\n";'
            . ' [, $geterr] = ($utility->fetcher)($ctx, $url, ["method" => "GET"]);'
            . ' echo $geterr instanceof ProjectNameError ? $geterr->sdk_code : "sent";';
        $env = array_merge(getenv(), ['VOXGIG_GETONLY_GUARD' => 'TRUE']);
        $proc = proc_open([PHP_BINARY, '-r', $code],
            [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, null, $env);
        $out = stream_get_contents($pipes[1]);
        $errout = stream_get_contents($pipes[2]);
        fclose($pipes[1]);
        fclose($pipes[2]);
        proc_close($proc);

        $this->assertStringContainsString('[GET-ONLY GUARD] blocked POST /planet/p1', $errout);
        $this->assertStringStartsWith('fetch_getonly_block [GET-ONLY GUARD] blocked POST /planet/p1', $out);
        $this->assertStringEndsWith("\nsent", $out);
        $this->assertStringNotContainsString('GUARDKEY01', $errout);
        $this->assertStringNotContainsString('GUARDKEY01', $out);
    }

    // The struct port's UNDEF sentinel is one object per process, and the
    // struct corpus writes into it: no client may take it for a fetcher.
    public function test_fetcher_without_system_fetch_uses_the_default_transport(): void
    {
        $sentinel = \Voxgig\Struct\Struct::undef();
        $sentinel->pipelinetest = true;
        try {
            $client = new ProjectNameSDK(Runner::atPath(['base' => 'http://localhost:8080', 'auth' => ['active' => false]]));
            $this->assertArrayNotHasKey('fetch', Runner::atHome($client->options)['system'] ?? []);
            $this->assertNull(ProjectNameFetcher::systemFetch($client->options));
            $this->assertTrue(ProjectNameFetcher::usesDefault(self::ctx(['client' => $client])));
        } finally {
            unset($sentinel->pipelinetest);
        }
    }

    // --- what a call passes ------------------------------------------------------
    // The values of a program's own types, and what goes out for them.

    private const DAY_TEXT = '2026-01-02T03:04:05+09:00';

    private static function day(): \DateTimeImmutable
    {
        return new \DateTimeImmutable(self::DAY_TEXT);
    }

    // Each of these once.
    private static function given(array $items): \Generator
    {
        yield from $items;
    }

    // Objects that hold members, a text, what JSON makes of them, and a state of
    // their own alone.
    private static function home(mixed $since): object
    {
        return new class ($since) {
            public string $street = 's';

            public function __construct(public mixed $since, private int $own = 1)
            {
            }
        };
    }

    private static function label(string $text): object
    {
        return new class ($text) {
            public function __construct(private string $text)
            {
            }

            public function __toString(): string
            {
                return $this->text;
            }
        };
    }

    private static function shown(): object
    {
        return new class implements \JsonSerializable {
            public function jsonSerialize(): mixed
            {
                return ['shown' => PlWord::Open];
            }
        };
    }

    // As the UUID or the text of a library, which has a JSON form as well.
    private static function uuid(): object
    {
        return new class implements \JsonSerializable {
            public function jsonSerialize(): string
            {
                return 'a-b';
            }

            public function __toString(): string
            {
                return 'a-b';
            }
        };
    }

    // As the ids and numbers of other libraries, whose JSON may be hex or a map.
    private static function id(int $own): object
    {
        return new class ($own) {
            public function __construct(public int $low)
            {
            }

            public function __toString(): string
            {
                return (string)$this->low;
            }
        };
    }

    private static function jsonId(int $own, mixed $json): object
    {
        return new class ($own, $json) implements \JsonSerializable {
            public function __construct(private int $own, private mixed $json)
            {
            }

            public function jsonSerialize(): mixed
            {
                return $this->json;
            }

            public function __toString(): string
            {
                return (string)$this->own;
            }
        };
    }

    private static function hidden(): object
    {
        return new class {
            private int $own = 1;
        };
    }

    // Whether this SDK's model settles one of the options that hold names.
    private static function settled(): bool
    {
        return true !== (ProjectNameOption::entry('headers')['active'] ?? null) ||
            true !== (ProjectNameOption::entry('params')['active'] ?? null);
    }

    public function test_passed_a_value_is_read_as_the_one_json_has_for_it(): void
    {
        $heap = new \SplMinHeap();
        $heap->insert(2);
        $heap->insert(1);
        $set = new \SplObjectStorage();
        $set->attach(PlWord::Open);
        foreach ([
            [PlWord::Open, 'open'], [PlLevel::Low, 'Low'], [self::day(), self::DAY_TEXT],
            [new \DateTime('2026-01-02T00:00:00.25Z'), '2026-01-02T00:00:00.250+00:00'],
            [new \DateTimeZone('Asia/Tokyo'), 'Asia/Tokyo'], [self::label('5 EUR'), '5 EUR'],
            [self::shown(), ['shown' => 'open']], [$heap, [1, 2]], [$set, ['open']],
            [new \ArrayObject([3, PlWord::Open]), [3, 'open']], [new \ArrayObject(['a' => [1]]), ['a' => [1]]],
            [new \ArrayObject(), new \stdClass()], [self::given([1, self::day()]), [1, self::DAY_TEXT]],
            [self::given(['a' => PlLevel::Low, 2 => 'x']), ['a' => 'Low', 2 => 'x']], [self::given([]), []],
            [self::home([self::day()]), ['since' => [self::DAY_TEXT], 'street' => 's']],
        ] as $at => [$given, $want]) {
            $this->assertEquals(json_decode((string)json_encode(['deep' => [$want, null]])),
                json_decode((string)json_encode(ProjectNamePlain::plain(['deep' => [$given, null]]))), "value {$at}");
        }
        $this->assertCount(2, $heap, 'the heap was emptied');
    }

    public function test_passed_a_value_that_needs_no_change_a_function_a_stream_and_a_file_stay_the_same_object(): void
    {
        $given = ['a' => 1, 'b' => [(object)['c' => null]], 'bytes' => "\xff", 'call' => fn (): int => 1,
            'stream' => fopen('php://memory', 'r'), 'path' => new \SplFileInfo('/a'),
            'file' => ProjectNameBinary::bytes('hi'), 'empty' => new \stdClass()];
        $this->assertSame($given, ProjectNamePlain::plain($given));
        $day = self::day();
        $given['at'] = &$day;
        $changed = ProjectNamePlain::plain($given);
        $this->assertSame(self::DAY_TEXT, $changed['at']);
        $this->assertSame(array_diff_key($given, ['at' => 1]), array_diff_key($changed, ['at' => 1]));
        $this->assertInstanceOf(\DateTimeInterface::class, $day, 'a member the caller holds by reference changed');
    }

    public function test_passed_an_operation_reads_its_match_and_its_data_so(): void
    {
        $read = function (mixed $reqdata, mixed $reqmatch): array {
            $ctx = new ProjectNameContext(['client' => new PlClient([]), 'utility' => self::utility(),
                'opname' => 'update', 'reqdata' => $reqdata, 'reqmatch' => $reqmatch], null);
            return [$ctx->reqdata, $ctx->reqmatch];
        };
        $want = [['due' => self::DAY_TEXT], ['id' => [1, 2]]];
        $this->assertSame($want, $read(['due' => self::day()], ['id' => new \ArrayObject([1, 2])]));
        $this->assertSame($want, $read((object)['due' => self::day()], self::given(['id' => self::given([1, 2])])));
        $pieces = self::given(['a', 'b']);
        $this->assertSame($pieces, $read(['$body' => $pieces], null)[0]['$body']);
    }

    // The body a request goes out with, or the code and the text of its error.
    private static function passedBody(mixed $body): mixed
    {
        $ctx = self::ctx(['spec' => new ProjectNameSpec([
            'base' => 'http://h', 'path' => 'a', 'method' => 'POST', 'body' => $body,
        ])]);
        [$fetchdef, $err] = ProjectNameMakeFetchDef::call($ctx);
        return null === $err ? ($fetchdef['body'] ?? null) : [$err->sdk_code, $err->getMessage()];
    }

    private function assertUnsendable(string $said, mixed $sent): void
    {
        $this->assertSame('request_body_encode', $sent[0] ?? null, $said);
        $this->assertStringContainsString("request body: the value {$said}", $sent[1]);
    }

    public function test_passed_a_body_of_them_is_written_as_json_and_a_text_goes_as_it_is(): void
    {
        foreach ([
            [['at' => self::day(), 'kind' => PlWord::Open, 'days' => self::given([1, 2, 3])],
                '{"at":"' . self::DAY_TEXT . '","kind":"open","days":[1,2,3]}'],
            [self::home(null), '{"street":"s","since":null}'], [new \ArrayObject([5]), '[5]'],
            [new \ArrayObject(), '{}'], [new \stdClass(), '{}'], [[], '[]'], [self::given([1, 2]), '[1,2]'],
            [PlWord::Open, '"open"'], [self::label('a=1'), 'a=1'], [self::uuid(), '"a-b"'], [5, '5'], [2.5, '2.5'],
            [true, 'true'], [0, '0'], [false, 'false'], ['a=1', 'a=1'], ["\xff", "\xff"], ['', ''], [null, null],
        ] as $at => [$body, $want]) {
            $this->assertSame($want, self::passedBody($body), "body {$at}");
        }
    }

    public function test_passed_a_body_in_pieces_goes_on_unread_and_an_operation_reads_it_whole(): void
    {
        $read = 0;
        $pieces = (function () use (&$read): \Generator {
            foreach (['a', 'b'] as $text) {
                yield $text;
                $read++;
            }
        })();
        $this->assertSame($pieces, self::passedBody($pieces));
        $this->assertSame(0, $read);
        $this->assertSame('ab', self::passedRecord(['$body' => $pieces], 'raw'));
        $this->assertSame('ab', implode('', iterator_to_array(self::passedBody(self::given(['a', 'b'])), false)));
    }

    public function test_passed_a_body_with_a_value_json_has_no_form_for_is_refused_and_the_error_names_the_place(): void
    {
        $around = new \stdClass();
        $around->self = $around;
        $file = ProjectNameBinary::bytes('hi');
        $deep = array_reduce(range(1, 2000), fn (mixed $held): \stdClass => (object)['v' => $held]);
        // Where Xdebug is loaded, it stops a program at 512 calls inside each other.
        ini_set('xdebug.max_nesting_level', '100000');
        foreach ([
            [['items' => [['v' => self::hidden()]]], 'of "items.0.v" has no JSON form (class@anonymous)'],
            [['path' => new \SplFileInfo('/a')], 'of "path" has no JSON form (SplFileInfo)'],
            [['call' => fn (): int => 1], 'of "call" has no JSON form (Closure)'],
            [['part' => [1, INF]], 'of "part.1" has no JSON form (float INF)'],
            [['text' => "\xff"], 'of "text" has no JSON form (binary string)'],
            [$around, 'of "self" has no JSON form (a circular reference)'],
            [$deep, 'has no JSON form (Maximum stack depth exceeded)'],
            [['list' => [$file]], 'of "list.0" has no JSON form (BinarySource)'],
            [['file' => fopen('php://memory', 'r')], 'of "file" has no JSON form (resource (stream))'],
            [$file, 'has no JSON form (BinarySource)'],
        ] as [$body, $said]) {
            $this->assertUnsendable($said, self::passedBody($body));
        }
        ini_restore('xdebug.max_nesting_level');
    }

    // The first of forty maps that each hold them all. Read once for each way to
    // them, these would take days.
    private static function linked(): \stdClass
    {
        $maps = array_map(fn (int $at): \stdClass => (object)['id' => $at], range(0, 39));
        foreach ($maps as $one) {
            $one->near = $maps;
        }
        return $maps[0];
    }

    // The same as arrays, which hold each other by reference alone.
    /** @return array<string, mixed> */
    private static function linkedArrays(): array
    {
        $maps = array_map(fn (int $at): array => ['id' => $at], range(0, 39));
        foreach (array_keys($maps) as $at) {
            foreach (array_keys($maps) as $to) {
                $maps[$at]['near'][] = &$maps[$to];
            }
        }
        return $maps[0];
    }

    public function test_passed_values_that_hold_each_other_are_each_read_once(): void
    {
        foreach (['near.0' => self::linked(), 'near.0.near.0' => self::linkedArrays()] as $place => $linked) {
            $began = microtime(true);
            $this->assertUnsendable("of \"{$place}\" has no JSON form (a circular reference)", self::passedBody($linked));
            $this->assertNull(ProjectNameBinaryUtility::sourceIn($linked));
            $this->assertLessThan(5, microtime(true) - $began);
        }
        $around = new \ArrayObject([1]);
        $around[] = $around;
        $this->assertSame(self::noText('x.1', 'a circular reference'), self::asked(['path' => 'x', 'headers' => ['x' => $around]], [], true));
    }

    // A refusal of a value that has no text, and what an error says from there on.
    /** @return list<string> */
    private static function noText(string $at, string $kind): array
    {
        return ['request_param_encode', "the value of \"{$at}\" has no text ({$kind})"];
    }

    /** @return list<?string> */
    private static function refusal(?\Throwable $err): array
    {
        return [self::code($err), strstr((string)$err?->getMessage(), 'the value') ?: null];
    }

    /** @dataProvider singles */
    #[\PHPUnit\Framework\Attributes\DataProvider('singles')]
    public function test_passed_values_that_hold_each_other_are_read_at_once_by_an_operation(string $op): void
    {
        foreach ([[self::linked(), true], [self::linkedArrays(), true],
            [(array)self::linked(), false], [self::linkedArrays(), false]] as [$linked, $hooked]) {
            $sdk = self::driven(self::ONE_PATH);
            $ent = $this->an_entity($sdk->client, $op);
            $place = is_array($linked) ? 'near.0.near.0' : 'near.0';
            if ($hooked) {
                $sdk->hooks['PreRequest'] = fn ($ctx) => $ctx->spec->body = $linked;
            }
            $began = microtime(true);
            $err = null;
            try {
                $ent->$op($hooked ? [] : $linked);
            } catch (ProjectNameError $e) {
                $err = $e;
            }
            $this->assertLessThan(5, microtime(true) - $began);
            $this->assertSame([], $sdk->sent);
            $match = !$hooked && in_array($op, ['load', 'remove'], true);
            $this->assertSame($match ? self::noText($place, 'a circular reference') : ['request_body_encode',
                "the value of \"{$place}\" has no JSON form (a circular reference)"], self::refusal($err));
        }
    }

    public function test_passed_what_a_hook_sets_is_read_as_what_a_call_passes(): void
    {
        $asked = '?v=2026-01-02T03%3A04%3A00%2B00%3A00&w=1&w=2';
        foreach ([
            ['create', 'PreSpec', fn ($ctx, array $val) => $ctx->reqdata = $val, '{"v":"2026-01-02T03:04:00+00:00","w":[1,2]}'],
            ['load', 'PreSpec', fn ($ctx, array $val) => $ctx->reqmatch = $val, $asked],
            ['load', 'PreRequest', fn ($ctx, array $val) => $ctx->spec->query = $val, $asked],
            ['load', 'PreRequest', function ($ctx, array $val): void {
                $ctx->spec->params = $val;
                $ctx->spec->path .= '/{v}/{w}';
            }, '/2026-01-02T03%3A04%3A00%2B00%3A00/1,2'],
            ['load', 'PreSpec', fn ($ctx, array $val) => $ctx->ctrl->headers = $val, ' 2026-01-02T03:04:00+00:00 1,2'],
            // The SDK's own transport writes the text of these.
            ['load', 'PreRequest', fn ($ctx, array $val) => $ctx->spec->headers = $val, null],
        ] as [$op, $stage, $put, $sent]) {
            $sdk = self::driven(self::ONE_PATH);
            $ent = $this->an_entity($sdk->client, $op);
            $held = ['v' => new \DateTimeImmutable('2026-01-02T03:04Z'), 'w' => new \ArrayObject([1, 2])];
            $sdk->hooks[$stage] = function ($ctx) use ($put, &$held): void {
                $put($ctx, $held);
            };
            $ent->$op([]);
            [$url, $init] = $sdk->asked;
            if (null !== $sent) {
                $this->assertStringContainsString($sent, implode(' ', [
                    $url, $init['body'] ?? '', $init['headers']['v'] ?? '', $init['headers']['w'] ?? '',
                ]));
            }

            foreach (['v.near.0' => self::linked(), 'v.near.0.near.0' => self::linkedArrays()] as $place => $linked) {
                $held = ['v' => $linked, 'w' => 1];
                $said = null;
                $began = microtime(true);
                try {
                    $ent->$op([], ['explain' => ['on' => true]]);
                } catch (ProjectNameError $e) {
                    $said = self::refusal($e);
                }
                $this->assertLessThan(5, microtime(true) - $began);
                $this->assertSame('create' !== $op ? self::noText($place, 'a circular reference') : ['request_body_encode',
                    "the value of \"{$place}\" has no JSON form (a circular reference)"], $said);
            }
        }
    }

    public function test_passed_a_whole_body_json_has_no_form_for_goes_on_and_the_sdks_own_transport_refuses_it(): void
    {
        foreach ([self::hidden(), fn (): int => 1, new \SplFileInfo('/a')] as $body) {
            $this->assertSame($body, self::passedRecord(['$body' => $body], 'raw'));
            $args = ['path' => 'x', 'method' => 'PUT', 'body' => $body];
            $given = null;
            $client = self::askable(['system' => ['fetch' => function (string $_url, array $init) use (&$given): array {
                $given = $init['body'];
                return [self::resp(200, []), null];
            }]]);
            $this->assertSame($body, $client->prepare($args)['body']);
            $client->direct($args);
            $this->assertSame($body, $given);
            $err = self::askable(['base' => 'http://127.0.0.1:1'])->direct($args)['err'];
            $this->assertUnsendable('has no JSON form (' . get_debug_type($body) . ')',
                [self::code($err), $err->getMessage()]);
        }
        $refused = ProjectNameMedia::requestBody(['body' => ['kind' => 'json']], self::hidden());
        $this->assertSame('request body: the value has no JSON form (class@anonymous)', $refused->getMessage());
    }

    // What an operation sends for a record: the body, or the code and the text of its error.
    private static function passedRecord(
        mixed $data, string $kind = 'json', mixed $req = '`reqdata`', array $field = []
    ): mixed {
        $ctx = self::ctx([
            'op' => new ProjectNameOperation(['name' => 'create', 'entity' => 'x', 'input' => 'data']),
            'point' => ['method' => 'POST', 'parts' => ['x'],
                'body' => ['kind' => $kind, 'field' => [],
                    'fields' => [['name' => 'file', 'binary' => true] + $field, ['name' => 'q'] + $field]],
                'transform' => ['req' => $req, 'res' => '`body`']],
            'reqdata' => ProjectNamePlain::record($data),
            'spec' => new ProjectNameSpec(['base' => 'http://h', 'path' => 'x', 'method' => 'POST']),
        ]);
        $body = ProjectNamePrepareBody::call($ctx);
        if ($body instanceof ProjectNameError) {
            return [$body->sdk_code, $body->getMessage()];
        }
        $ctx->spec->body = $body;
        [$fetchdef, $err] = ProjectNameMakeFetchDef::call($ctx);
        return null === $err ? ($fetchdef['body'] ?? null) : [$err->sdk_code, $err->getMessage()];
    }

    public function test_passed_a_record_sends_what_an_object_holds_and_refuses_what_has_no_json_form(): void
    {
        $form = ['home' => '`reqdata.home`', 'none' => '`reqdata.none`', 'list' => '`reqdata.list`'];
        foreach (['`reqdata`', $form] as $req) {
            $this->assertSame('{"home":{"street":"s","since":"' . self::DAY_TEXT . '"},"none":{},"list":[]}',
                self::passedRecord(['home' => self::home(self::day()), 'none' => new \stdClass(), 'list' => []],
                    'json', $req));
            $this->assertUnsendable('of "list.0.v" has no JSON form (class@anonymous)',
                self::passedRecord(['list' => [['v' => self::hidden()]]], 'json', $req));
        }
    }

    public function test_passed_a_form_field_keeps_a_values_text_and_refuses_what_has_none(): void
    {
        if (!isset(self::utility()->codec['form'])) {
            $this->markTestSkipped('this SDK sends no form');
        }
        $sent = self::passedRecord(['at' => self::day(), 'cost' => self::label('5 EUR')], 'form');
        $this->assertSame('at=2026-01-02T03%3A04%3A05%2B09%3A00&cost=5%20EUR', str_replace('+', '%20', $sent));
        $around = new \stdClass();
        $around->self = $around;
        foreach (['v', 'file'] as $name) {
            $texts = array_map('urlencode', ['{"a":{"low":2}}', '["a",2]', 'b', '5']);
            $this->assertSame("{$name}=" . implode("&{$name}=", $texts),
                self::passedRecord([$name => [['a' => self::id(2)], ['a', 2], 'b', 5]], 'form'));
            foreach ([[[1, self::hidden()], '.1', 'class@anonymous'], [self::hidden(), '', 'class@anonymous'],
                [$around, '.self', 'a circular reference'], [[[$around]], '.0.0.self', 'a circular reference'],
                [['call' => fn (): int => 1], '.call', 'Closure']] as [$val, $at, $kind]) {
                $this->assertUnsendable("of \"{$name}{$at}\" has no JSON form ({$kind})",
                    self::passedRecord([$name => $val], 'form'));
            }
        }
    }

    public function test_passed_a_file_in_a_multipart_is_taken_or_refused_as_a_whole_body_is(): void
    {
        if (!isset(self::utility()->codec['multipart'])) {
            $this->markTestSkipped('this SDK sends no multipart');
        }
        $parts = static function (mixed $val): array {
            $sent = self::passedRecord(['file' => $val], 'multipart');
            return is_array($sent) ? $sent : array_map(static fn (string $part): string => explode("\r\n\r\n", $part, 2)[1],
                array_slice(explode("\r\n--", $sent), 0, -1));
        };
        foreach ([['hi', 'hi'], ["\xff", "\xff"], [ProjectNameBinary::bytes('hi'), 'hi'], [7, '7'], [2.5, '2.5'],
            [true, 'true'], [PlWord::Open, 'open'], [['a' => [1]], '{"a":[1]}'], [self::id(5), '{"low":5}'],
            [self::label('hi'), 'hi'], [self::shown(), '{"shown":"open"}'], [['a', null, 2], 'a', '2']] as $case) {
            $this->assertSame(array_slice($case, 1), $parts($case[0]));
        }
        foreach ([fopen('php://memory', 'r'), new \SplFileObject(__FILE__), self::given(['h', 'i']), self::given([]),
            ['a', new \SplFileObject(__FILE__)]] as $at => $val) {
            [$code, $said] = $parts($val);
            $this->assertSame('binary_feature_inactive', $code, "stream {$at}");
            $this->assertStringEndsWith('"file" holds a stream, which needs the binary feature: pass bytes or a source.', $said);
        }
        foreach ([[self::hidden(), '', 'class@anonymous'], [new \SplFileInfo(__FILE__), '', 'SplFileInfo'],
            [fn (): int => 1, '', 'Closure'], [['a', new \SplFileInfo(__FILE__)], '.1', 'SplFileInfo'], [NAN, '', 'float NAN'],
            [['of' => fopen('php://memory', 'r')], '.of', 'resource (stream)']] as [$val, $at, $kind]) {
            $this->assertUnsendable("of \"file{$at}\" has no JSON form ({$kind})", $parts($val));
        }
    }

    public function test_passed_a_value_in_pieces_is_a_list_in_any_other_field(): void
    {
        if (!isset(self::utility()->codec['form'])) {
            $this->markTestSkipped('this SDK sends no form');
        }
        $this->assertSame('v=a&v=b', self::passedRecord(['v' => self::given(['a', 'b'])], 'form'));
        $this->assertSame('binary_source_refused', self::passedRecord(['file' => self::given(['a'])], 'form')[0]);
    }

    public function test_passed_test_mode_keeps_a_record_as_a_server_reads_it(): void
    {
        $ran = function (object $ent, string $op, array $given): mixed {
            $client = $ent->get_client();
            $ctx = self::ctx(['client' => $client, 'utility' => $client->get_utility(), 'entity' => $ent] + $given);
            $ctx->op = new ProjectNameOperation(['name' => $op, 'entity' => $ent->get_name(), 'input' => 'data']);
            $ctx->point = ['parts' => ['{id}'], 'args' => ['params' => [['name' => 'id', 'reqd' => true]]]];
            [$res, $err] = ($ctx->utility->fetcher)($ctx, '', []);
            $this->assertNull($err);
            $record = ($res['json'])();
            // The mock answers the key under the API's own name for it as well.
            return null === $record ? null : array_filter((array)$record,
                fn ($val, $field) => 'id' === $field || $val !== ((array)$record)['id'], ARRAY_FILTER_USE_BOTH);
        };
        $name = $this->an_entity(ProjectNameSDK::test())->get_name();
        $seed = ['e1' => ['at' => self::day(), 'home' => self::home(PlWord::Open), 'tags' => self::given([1])]];
        $want = ['at' => self::DAY_TEXT, 'home' => ['since' => 'open', 'street' => 's'], 'tags' => [1]];
        $ent = $this->an_entity(ProjectNameSDK::test(['entity' => [$name => $seed]]));
        $read = json_decode((string)json_encode($ran($ent, 'load', ['reqmatch' => ['id' => 'e1']])), true);
        ksort($read['home']);
        $this->assertEquals(['id' => 'e1'] + $want, $read);
        $kept = $ran($ent, 'create', ['reqdata' => ProjectNamePlain::record(['id' => 'e2', 'at' => self::day()])]);
        $this->assertEquals(['id' => 'e2', 'at' => self::DAY_TEXT], (array)$kept);

        $ran($ent, 'create', ['reqdata' => ['id' => self::jsonId(3, 'c')]]);
        $this->assertEquals(['id' => '3', 'n' => 1], (array)$ran($ent, 'update', ['reqdata' => ['id' => self::jsonId(3, 'c'), 'n' => 1]]));
        $this->assertEquals(['id' => '3', 'n' => 1], (array)$ran($ent, 'load', ['reqmatch' => ['id' => '3']]));
        $ran($ent, 'remove', ['reqmatch' => ['id' => self::jsonId(3, 'c')]]);
        $this->assertNull($ran($ent, 'load', ['reqmatch' => ['id' => '3']]));

        $seeded = self::made([['name' => 'test', 'active' => true, 'entity' => ['x' => ['e1' => ['at' => self::day()]]]]]);
        $this->assertSame(self::DAY_TEXT, ProjectNameOption::featureOption($seeded, 'test', 'entity')['x']['e1']['at']);
    }

    public function test_passed_an_entity_in_a_record_goes_out_as_its_data(): void
    {
        $ent = $this->an_entity(ProjectNameSDK::test());
        $ent->data_set(['id' => 'e1', 'at' => self::day()]);
        $text = '{"id":"e1","at":"' . self::DAY_TEXT . '"}';
        $this->assertSame($text, self::passedBody($ent));
        $this->assertSame('{"held":' . $text . ',"list":[' . $text . ']}',
            self::passedRecord(['held' => $ent, 'list' => [$ent]]));
    }

    private static function askable(array $options): ProjectNameSDK
    {
        return new ProjectNameSDK(Runner::atPath($options + ['base' => 'http://direct.test',
            'auth' => ['active' => false], 'feature' => ['cache' => ['active' => false]]]));
    }

    // What a direct call sends: its method, URL and x-a header, or its error's code, or all of it.
    private static function asked(array $args, array $options = [], bool $said = false): mixed
    {
        $sent = null;
        $fetch = function (string $url, array $init) use (&$sent): array {
            $sent = [$init['method'], $url, array_change_key_case($init['headers'])['x-a'] ?? null];
            return [self::resp(200, []), null];
        };
        $res = self::askable($options + ['system' => ['fetch' => $fetch]])->direct($args);
        return null === ($res['err'] ?? null) ? $sent : ($said ? self::refusal($res['err']) : self::code($res['err']));
    }

    public function test_passed_a_direct_call_takes_its_arguments_in_any_form_that_holds_names(): void
    {
        $wanted = self::asked(['path' => 'x/{id}', 'method' => 'POST', 'headers' => ['x-a' => 'one'],
            'query' => ['q' => [1, 2]], 'params' => ['id' => 7]]);
        $this->assertSame('POST', $wanted[0]);
        $this->assertStringEndsWith('x/7?q=1&q=2', $wanted[1]);
        $this->assertSame('one', $wanted[2]);
        foreach ([
            fn (): array => [new \ArrayObject(['x-a' => 'one']), [['q', 1], ['q', 2]], (object)['id' => 7]],
            fn (): array => [(object)['x-a' => 'one'], 'q=1&q=2', [['id', 7]]],
            fn (): array => [[['x-a', 'one']], '?q=1&q=2', self::given(['id' => '7'])],
            fn (): array => [self::given(['x-a' => self::label('one')]), ['q' => new \ArrayObject([1, 2])], ['id' => 7]],
        ] as $at => $form) {
            foreach (['given', 'in the control'] as $where) {
                [$headers, $query, $params] = $form();
                $held = 'given' === $where ? ['headers' => $headers] : ['ctrl' => ['headers' => $headers]];
                $this->assertSame($wanted, self::asked($held + ['path' => self::label('x/{id}'),
                    'method' => PlWord::Post, 'query' => $query, 'params' => $params]), "form {$at}, {$where}");
            }
        }
    }

    public function test_passed_a_direct_call_reads_a_generator_once_and_keeps_what_it_gave(): void
    {
        $seen = [];
        $client = self::askable(['utility' => ['fetcher' =>
            function (ProjectNameContext $ctx, string $url, array $init) use (&$seen): array {
                $seen[] = [$ctx->ctrl->headers, $ctx->out['direct']['query'], $init['headers']['x-a'] ?? null, $url];
                return [self::resp(200, []), null];
            }]]);
        foreach ([fn (mixed $one): array => ['headers' => $one], fn (mixed $one): array => ['ctrl' => ['headers' => $one]]]
            as $held) {
            $client->direct($held(self::given(['x-a' => 'one'])) + ['path' => 'x/{id}',
                'query' => self::given(['q' => 1]), 'params' => self::given(['id' => 7])]);
            [$headers, $query, $sent, $url] = array_pop($seen);
            $this->assertSame([['x-a' => 'one'], ['q' => 1], 'one'], [$headers, $query, $sent]);
            $this->assertStringEndsWith('x/7?q=1', $url);
        }
    }

    public function test_passed_a_direct_call_reads_a_null_argument_as_one_not_given(): void
    {
        $given = array_fill_keys(['path', 'method', 'headers', 'query', 'params', 'body', 'ctrl'], null);
        $this->assertIsArray(self::asked([]));
        $this->assertSame(self::asked([]), self::asked($given));
    }

    public function test_passed_a_query_given_as_text_follows_the_one_in_the_path(): void
    {
        $url = self::asked(['path' => 'x?z=0#end', 'query' => 'q=1'])[1];
        $this->assertSame('?z=0&q=1#end', strstr($url, '?'));
    }

    public function test_passed_a_name_that_is_a_number_goes_out_as_any_other(): void
    {
        $url = self::asked(['path' => 'x/{0}', 'params' => ['0' => 'a', 'b' => 1], 'query' => ['8' => 'c', 'd' => 2]])[1];
        $this->assertStringEndsWith('x/a?8=c&d=2', $url);
    }

    public function test_passed_a_null_in_a_list_or_a_map_of_the_query_goes_out_empty_and_a_null_alone_is_not_sent(): void
    {
        $query = ['m' => ['a' => 1, 'b' => null], 'q' => ['a', null, 'b'], 'z' => null];
        $this->assertStringEndsWith('x?a=1&b=&q=a&q=&q=b', self::asked(['path' => 'x', 'query' => $query])[1]);
    }

    // A double holds 2**53 and the number after it as one.
    public function test_passed_a_number_goes_out_as_javascript_writes_it(): void
    {
        $utility = self::utility();
        foreach ([[12345678.9, '12345678.9'], [0.0005, '0.0005'], [0.00005, '0.00005'], [0.000001, '0.000001'],
            [0.0000005, '5e-7'], [-0.0000000015, '-1.5e-9'], [1767225600.123456, '1767225600.123456'],
            [0.1 + 0.2, '0.30000000000000004'], [2.0, '2'], [-0.0, '0'], [1e20, '100000000000000000000'],
            [123456789012345683968.0, '123456789012345680000'], [1e21, '1e+21'], [1.5e300, '1.5e+300'],
            [9007199254740993, '9007199254740993']] as [$given, $text]) {
            $sent = rawurlencode($text);
            [, $url, $header] = self::asked(['path' => 'x/{id}', 'params' => ['id' => $given],
                'query' => ['q' => [$given, 1]], 'headers' => ['x-a' => $given]]);
            $this->assertStringEndsWith("x/{$sent}?q={$sent}&q=1", $url);
            $ctx = new ProjectNameContext(['client' => new PlClient([]), 'utility' => $utility, 'opname' => 'load',
                'point' => ['args' => ['cookie' => [['name' => 'sid', 'orig' => 'sid', 'kind' => 'cookie']]]]], null);
            $ctx->reqmatch = ['sid' => $given];
            $this->assertSame([$text, "sid={$sent}", $text], [$header, ($utility->prepare_headers)($ctx)['cookie'] ?? null,
                ProjectNameBinaryUtility::itemText($given)]);
        }
    }

    public function test_passed_a_number_that_is_a_credential_is_a_secret_in_each_of_its_texts(): void
    {
        $ctx = self::ctx();
        $ctx->cleancfg = ProjectNameClean::config(['keys' => ['apikey']]);
        ProjectNameClean::add_sensitive($ctx, ['apikey' => 0.00005]);
        foreach ([(string)0.00005, \Voxgig\Struct\Struct::stringify(0.00005), '0.00005'] as $text) {
            $this->assertSame('q=[redacted]', ProjectNameClean::call($ctx, "q={$text}"));
        }
    }

    public function test_passed_a_list_or_a_map_in_a_path_goes_out_in_the_simple_style_and_an_empty_one_fills_nothing(): void
    {
        $asked = fn (mixed $id): mixed => self::asked(['path' => 'x/{id}', 'params' => ['id' => $id]]);
        foreach ([[['a', 'b c'], 'a,b%20c'], [self::given([true, null, 2.5]), 'true,2.5'], ['a,b', 'a%2Cb'],
            [['r' => 1, 'g' => true, 'n' => null], 'g,true,r,1'], [9007199254740993, '9007199254740993'],
            [PlWord::Open, 'open'], [new \SplFileInfo('/a'), '%2Fa']] as [$id, $route]) {
            $this->assertStringEndsWith("x/{$route}", $asked($id)[1]);
        }
        foreach ([[], [null], new \stdClass(), null] as $id) {
            $this->assertSame('url_param_missing', $asked($id));
        }
    }

    public function test_passed_a_header_goes_out_as_text_whatever_the_call_gives(): void
    {
        foreach ([[5, '5'], [2.5, '2.5'], [1767225600.123456, '1767225600.123456'], [false, 'false'],
            [['a', 1], 'a,1'], [['b' => 2, 'a' => 1], 'a,1,b,2'], [self::day(), self::DAY_TEXT],
            [PlLevel::Low, 'Low'], [self::label('5 EUR'), '5 EUR']] as [$given, $text]) {
            $this->assertSame($text, self::asked(['path' => 'x', 'headers' => ['x-a' => $given]])[2]);
        }
        $utility = self::utility();
        $ctx = new ProjectNameContext(['client' => new PlClient([]), 'utility' => $utility, 'opname' => 'load',
            'ctrl' => ['headers' => new \ArrayObject(['Cookie' => ['a=1', 'b=2']])],
            'reqmatch' => ['tags' => ['a', 'b']],
            'point' => ['args' => ['header' => [['name' => 'tags', 'orig' => 'X-Tags', 'kind' => 'header']]]]], null);
        $headers = ($utility->prepare_headers)($ctx);
        $this->assertSame(['a=1; b=2', 'a,b'], [$headers['Cookie'] ?? null, $headers['x-tags'] ?? null]);
    }

    public function test_passed_an_object_with_a_text_of_its_own_is_that_text_in_a_path_and_a_header_not_in_a_body(): void
    {
        foreach ([[self::id(123), 'low=123', '{"low":123}'], [self::jsonId(123, '7b'), 'q=123', '"7b"'],
            [self::jsonId(123, ['$oid' => '7b']), '%24oid=7b', '{"$oid":"7b"}'],
            [self::jsonId(123, [1, 2]), 'q=1&q=2', '[1,2]']] as [$given, $query, $body]) {
            [, $url, $header] = self::asked(['path' => 'x/{id}', 'params' => ['id' => $given],
                'query' => ['q' => $given], 'headers' => ['x-a' => [$given, 1]]]);
            $this->assertStringEndsWith("x/123?{$query}", $url);
            $this->assertSame(['123,1', "{\"v\":{$body}}"], [$header, self::passedBody(['v' => $given])]);
        }
        if (true === ProjectNameOption::entry('params')['active']) {
            $this->assertStringEndsWith('x/9', self::asked(['path' => 'x/{id}'], ['params' => ['id' => self::id(9)]])[1]);
        }
    }

    public function test_passed_an_operation_puts_that_text_in_its_path_and_what_such_an_object_holds_in_its_body(): void
    {
        $point = ['parts' => ['a', '{id}'], 'args' => ['params' => [['name' => 'id', 'orig' => 'id', 'reqd' => true]]]];
        foreach (array_keys(self::SINGLE) as $op) {
            $sdk = self::driven(['req' => '`reqdata`']);
            $sdk->hooks['PrePoint'] = function ($ctx) use ($point) {
                $ctx->out['point'] = $point + $ctx->out['point'];
            };
            $ent = $this->an_entity($sdk->client, $op);
            $ent->$op(['id' => self::jsonId(123, '7b'), 'n' => self::jsonId(10, 'a')]);
            $writes = in_array($op, ['create', 'update', 'patch'], true);
            $this->assertSame($writes ? ['http://h/a/123', '{"id":"7b","n":"a"}'] : ['http://h/a/123?n=10', null],
                [$sdk->asked[0], $sdk->asked[1]['body'] ?? null], $op);
            $ent->match_set(['id' => self::jsonId(5, ['$oid' => '5'])]);
            $ent->$op([]);
            $this->assertSame('http://h/a/5', $sdk->asked[0], "{$op} with an entity's own match");
        }
    }

    // Two objects of a typed model, one with nothing set and one with one member,
    // and what the second holds. Null where no model has a member it may leave out.
    private static function typedModels(): ?array
    {
        foreach (glob(__DIR__ . '/../types/*.php') ?: [] as $file) {
            require_once $file;
        }
        $values = ['string' => 't', 'int' => 1, 'float' => 1.5, 'bool' => true, 'array' => ['t'], 'mixed' => 't'];
        foreach (get_declared_classes() as $cls) {
            if (str_starts_with($cls, 'ProjectNameSDK\\') && [] === get_class_methods($cls) &&
                [] !== ($unset = get_class_vars($cls))) {
                $name = array_key_first($unset);
                $kind = ltrim((string)(new \ReflectionProperty($cls, $name))->getType(), '?');
                $model = new $cls();
                $model->$name = $values[$kind];
                return [new $cls(), $model, [$name => $values[$kind]]];
            }
        }
        return null;
    }

    /** @dataProvider singles */
    #[\PHPUnit\Framework\Attributes\DataProvider('singles')]
    public function test_passed_an_operation_takes_a_typed_model_without_its_unset_members(string $op): void
    {
        [$bare, $model, $held] = self::typedModels() ??
            $this->markTestSkipped('this SDK has no typed model with an optional member');
        foreach ([[$bare, []], [$model, $held], [(object)$held, $held]] as [$given, $want]) {
            $sdk = self::driven(['req' => '`reqdata`']);
            $this->an_entity($sdk->client, $op)->$op($given);
            $this->assertSame($want, $sdk->ctx->reqdata + $sdk->ctx->reqmatch);
        }
        $this->assertSame(json_encode(['held' => $held]), self::passedRecord(['held' => $model]));
    }

    public function test_passed_a_cookie_argument_goes_out_as_text_whatever_the_call_or_a_hook_gives(): void
    {
        $utility = self::utility();
        foreach ([['a b', 'sid=a%20b'], [self::day(), 'sid=' . rawurlencode(self::DAY_TEXT)],
            [self::given([1, null, PlWord::Open]), 'sid=1; sid=null; sid=open'],
            [new \ArrayObject(['b' => 2.5, 'a' => true]), 'a=true; b=2.5'], [self::id(7), 'sid=7'],
            [new \SplFileInfo('/a'), 'sid=%2Fa'], [[], null], [null, null]] as [$given, $text]) {
            $this->assertSame($text, $this->cookieOf($utility, 'sid', $given));
        }
    }

    // The cookie header of a call that gives one cookie argument.
    private function cookieOf(ProjectNameUtility $utility, string $name, mixed $given): ?string
    {
        $ctx = new ProjectNameContext(['client' => new PlClient([]), 'utility' => $utility, 'opname' => 'load',
            'point' => ['args' => ['cookie' => [['name' => $name, 'orig' => $name, 'kind' => 'cookie']]]]], null);
        $ctx->reqmatch = [$name => $given];
        return ($utility->prepare_headers)($ctx)['cookie'] ?? null;
    }

    // What has no text, with where in it that is and what the error calls it.
    /** @return list<array{0: mixed, 1: string, 2: string}> */
    private static function withoutText(): array
    {
        $ring = new \stdClass();
        $ring->self = $ring;
        $listed = [1];
        $listed[] = &$listed;
        $source = ProjectNameBinary::bytes('hi');
        return [
            [fn (): int => 1, '', 'Closure'], [self::hidden(), '', 'class@anonymous'],
            [new \RuntimeException('x'), '', 'RuntimeException'], [fopen('php://memory', 'r'), '', 'resource (stream)'],
            [NAN, '', 'float NAN'], [-INF, '', 'float -INF'], [$ring, '.self', 'a circular reference'],
            [$listed, '.1.1', 'a circular reference'], [[1, fn (): int => 1], '.1', 'Closure'],
            [['a' => self::hidden()], '.a', 'class@anonymous'], [[$ring], '.0.self', 'a circular reference'],
            [['a' => [['b' => self::hidden()]]], '.a.0.b', 'class@anonymous'],
            [['a' => ['b' => "\xff"]], '.a.b', 'binary string'], [[[new \SplFileInfo('/a')]], '.0.0', 'SplFileInfo'],
            [$source, '', 'BinarySource'], [[new \ArrayObject(['k' => $source])], '.0.k', 'BinarySource'],
        ];
    }

    public function test_passed_a_raw_request_refuses_a_value_that_has_no_text_and_names_its_place(): void
    {
        $calls = 0;
        $client = self::askable(['system' => ['fetch' => function () use (&$calls): array {
            $calls++;
            return [self::resp(200, []), null];
        }]]);
        foreach (self::withoutText() as [$val, $at, $kind]) {
            foreach ([['path' => 'x/{v}', 'params' => ['v' => $val]], ['path' => 'x', 'query' => ['q' => 1, 'v' => $val]],
                ['path' => 'x', 'headers' => ['v' => $val]], ['path' => 'x', 'ctrl' => ['headers' => ['v' => $val]]]] as $args) {
                $res = $client->direct($args);
                $this->assertSame([false, self::noText("v{$at}", $kind)], [$res['ok'], self::refusal($res['err'])]);
                $said = null;
                try {
                    $client->prepare($args);
                } catch (ProjectNameError $err) {
                    $said = self::refusal($err);
                }
                $this->assertSame(self::noText("v{$at}", $kind), $said);
            }
        }
        $this->assertSame(0, $calls);
    }

    /** @dataProvider singles */
    #[\PHPUnit\Framework\Attributes\DataProvider('singles')]
    public function test_passed_so_does_an_operation_under_the_name_the_call_gives_the_argument(string $op): void
    {
        $sdk = self::driven(self::ONE_PATH);
        $declared = static fn (string $name): array => [['name' => $name, 'orig' => "X-{$name}"]];
        $sdk->hooks['PrePoint'] = static function ($ctx) use ($declared): void {
            $ctx->out['point'] = ['parts' => ['a', '{id}'], 'args' => ['params' => [['name' => 'id', 'orig' => 'id']],
                'query' => $declared('filter'), 'header' => $declared('trace'), 'cookie' => $declared('sid')]] + $ctx->out['point'];
        };
        $ent = $this->an_entity($sdk->client, $op);
        $raised = static function (object $ent, array $args, array $ctrl = []) use ($op): ?ProjectNameError {
            try {
                $ent->$op($args, $ctrl);
            } catch (ProjectNameError $err) {
                return $err;
            }
            return null;
        };
        foreach (self::withoutText() as [$val, $at, $kind]) {
            foreach (['id', 'filter', 'trace', 'sid'] as $name) {
                $err = $raised($ent, [$name => $val] + ['id' => 'i1']);
                // A source given as an argument is refused earlier, as one in any field that is not binary.
                if ('BinarySource' !== $kind || 'binary_source_refused' !== self::code($err)) {
                    $this->assertSame(self::noText($name . $at, $kind), self::refusal($err));
                }
            }
            $err = $raised($ent, ['id' => 'i1'], ['headers' => ['x-a' => $val]]);
            $this->assertSame(self::noText("x-a{$at}", $kind), self::refusal($err));
            foreach (['params', 'query', 'headers'] as $place) {
                $sdk->hooks['PreRequest'] = static function ($ctx) use ($place, $val): void {
                    $ctx->spec->$place = ['v' => $val] + $ctx->spec->$place;
                };
                $this->assertSame(self::noText("v{$at}", $kind), self::refusal($raised($ent, ['id' => 'i1'])), $place);
            }
            unset($sdk->hooks['PreRequest']);
            $held = $this->an_entity($sdk->client, $op);
            $held->match_set(['id' => $val]);
            $this->assertIsArray($held->match_get());
            $this->assertSame(self::noText("id{$at}", $kind), self::refusal($raised($held, [])));
        }
        $this->assertSame([], $sdk->sent);
    }

    public function test_passed_test_mode_refuses_it_too_and_retry_does_not_repeat_it(): void
    {
        $waits = [];
        $known = ProjectNameConfig::shared_config()['feature'];
        $sdk = self::driven(self::ONE_PATH, ['feature' => [
            'test' => ['active' => true], 'cache' => ['active' => isset($known['cache'])],
            'retry' => ['active' => isset($known['retry']), 'sleep' => function (mixed $ms) use (&$waits): void {
                $waits[] = $ms;
            }]]]);
        foreach (['load', 'remove'] as $op) {
            $said = null;
            try {
                $this->an_entity($sdk->client, $op)->$op(['q' => fn (): int => 1]);
            } catch (ProjectNameError $err) {
                $said = self::refusal($err);
            }
            $this->assertSame([self::noText('q', 'Closure'), []], [$said, $waits], $op);
        }
    }

    public function test_passed_a_list_or_a_map_inside_another_goes_out_as_its_json_text(): void
    {
        $held = '{"t":"a\\"b, c","n":null,"d":"' . self::DAY_TEXT . '"}';
        $esc = [\Voxgig\Struct\Struct::class, 'escurl'];
        foreach ([
            [['a' => ['b' => 1]], ['a', '{"b":1}'], [['a', '{"b":1}']]],
            [[['a' => 1], 2], ['{"a":1}', '2'], [['q', '{"a":1}'], ['q', '2']]],
            [[[1, 2], self::given([3])], ['[1,2]', '[3]'], [['q', '[1,2]'], ['q', '[3]']]],
            [['a' => [1, 2.5]], ['a', '[1,2.5]'], [['a', '[1,2.5]']]],
            [[[], new \stdClass()], ['[]', '{}'], [['q', '[]'], ['q', '{}']]],
            [[['t' => 'a"b, c', 'n' => null, 'd' => self::day()]], [$held], [['q', $held]]],
            [new \ArrayObject(['a' => [['n' => self::id(5)]]]), ['a', '[{"n":{"low":5}}]'], [['a', '[{"n":{"low":5}}]']]],
            [[self::id(5), 2], ['5', '2'], [['q', '5'], ['q', '2']]],
            [['a' => self::jsonId(5, ['b' => 1])], ['a', '5'], [['a', '5']]],
        ] as $at => [$given, $items, $query]) {
            $given = ProjectNamePlain::plain($given);
            $pairs = array_map(static fn (array $pair): string => "{$pair[0]}=" . $esc($pair[1]), $query);
            [, $url, $header] = self::asked(['path' => 'x/{id}', 'params' => ['id' => $given], 'query' => ['q' => $given],
                'headers' => ['x-a' => $given]]);
            $this->assertStringEndsWith('x/' . implode(',', array_map($esc, $items)) . '?' . implode('&', $pairs), $url);
            $this->assertSame([implode(',', $items), implode('; ', $pairs)],
                [$header, $this->cookieOf(self::utility(), 'q', $given)], "case {$at}");
        }
    }

    // The query of a request whose one argument is declared so, or the error's message.
    private static function queryOf(mixed $val, array $arg = []): ?string
    {
        $ctx = self::ctx(['spec' => new ProjectNameSpec(['base' => 'http://h', 'path' => 'a', 'query' => ['q' => $val]]),
            'point' => ['args' => ['query' => [['name' => 'q', 'orig' => 'q'] + $arg]]]]);
        [$fetchdef, $err] = ProjectNameMakeFetchDef::call($ctx);
        return null === $err ? substr((string)strstr($fetchdef['url'], '?'), 1) : self::refusal($err)[1];
    }

    public function test_passed_it_does_so_under_every_style_of_a_query(): void
    {
        [$one, $two] = array_map([\Voxgig\Struct\Struct::class, 'escurl'], ['{"b":1}', '[1,2]']);
        $given = ['a' => ['b' => 1], 'c' => [1, 2]];
        $this->assertSame("q=a,{$one},c,{$two}", self::queryOf($given, ['style' => 'form', 'explode' => false]));
        $this->assertSame("a={$one}&c={$two}", self::queryOf($given));
        foreach (['form' => ',', 'spaceDelimited' => '%20', 'pipeDelimited' => '%7C', 'tabDelimited' => '%09'] as $style => $sep) {
            $this->assertSame('q=' . implode($sep, [$one, $two, '3']),
                self::queryOf([['b' => 1], [1, 2], 3], ['style' => $style, 'explode' => false]));
        }
    }

    public function test_passed_under_deep_object_a_list_of_plain_values_in_a_map_is_its_items(): void
    {
        $deep = ['style' => 'deepObject'];
        foreach ([[[500, 1000], '500,1000'], [self::given(['Brand', 'a, b']), 'Brand,a, b'], [[1, null, true], '1,true'],
            [[self::id(5), self::day()], '5,' . self::DAY_TEXT], [null, '']] as [$val, $text]) {
            $this->assertSame('q%5Ba%5D=' . \Voxgig\Struct\Struct::escurl($text) . '&q%5Bz%5D=1',
                self::queryOf(['a' => $val, 'z' => 1], $deep));
        }
        foreach ([[], [null]] as $none) {
            $this->assertSame('q%5Bz%5D=1', self::queryOf(['a' => $none, 'z' => 1], $deep));
        }
        $this->assertSame('the value of "q.a.1" has no text (Closure)', self::queryOf(['a' => [1, fn (): int => 1]], $deep));
    }

    // A value, the pairs that a form and a multipart body send for it, and a query's where they differ.
    private static function brackets(): array
    {
        $none = new \stdClass();
        return [
            ['x y', 'q=x y'], [['b' => 1, 'c d' => 'x y'], 'q[b]=1&q[c d]=x y'],
            [['b' => ['d' => ['e' => true], 'c' => 2]], 'q[b][d][e]=true&q[b][c]=2'], [['x y', 2, true], 'q[]=x y&q[]=2&q[]=true'],
            [[['b' => 'p', 'c' => 2], ['b' => 'r']], 'q[0][b]=p&q[0][c]=2&q[1][b]=r'],
            [[1, ['b' => 2], 'c'], 'q[0]=1&q[1][b]=2&q[2]=c'], [[[1, 2], [3]], 'q[0][]=1&q[0][]=2&q[1][]=3'],
            [['b' => [1, 'x y']], 'q[b][]=1&q[b][]=x y', 'q[b]=1,x y'],
            [['b' => ['c' => [1, 2]]], 'q[b][c][]=1&q[b][c][]=2'],
            [['b' => [['c' => 1, 'd' => [2, 3]], 4]], 'q[b][0][c]=1&q[b][0][d][]=2&q[b][0][d][]=3&q[b][1]=4'],
            [['b' => [[1], 2]], 'q[b][0][]=1&q[b][1]=2'], [[null, 1], 'q[]=1'],
            [[null, ['b' => 1, 'c' => null]], 'q[1][b]=1'],
            [['b' => null, 'c' => ['d' => null], 'e' => [null]], '', 'q[b]='], [$none, ''], [[], ''],
            [['b' => $none, 'c' => [], 'd' => [$none]], ''], [['b' => '', 'c' => ['']], 'q[b]=&q[c][]=', 'q[b]=&q[c]='],
            [['b' => self::day(), 'c' => [['d' => 2 ** 53]]], 'q[b]=' . self::DAY_TEXT . '&q[c][0][d]=9007199254740992'],
            [['b' => self::id(5), 'c' => [['d' => self::id(6)]]], 'q[b][low]=5&q[c][0][d][low]=6', 'q[b]=5&q[c][0][d]=6'],
        ];
    }

    public function test_passed_under_deep_object_a_list_or_a_map_goes_out_in_brackets(): void
    {
        $deep = ['style' => 'deepObject'];
        $text = static fn (callable $esc, string $pairs): string =>
            preg_replace_callback('/[^=&]+/', static fn (array $part): string => $esc($part[0]), $pairs);
        foreach (self::brackets() as $at => $case) {
            [$val, $sent] = $case;
            foreach ([$deep, $deep + ['explode' => false]] as $arg) {
                $this->assertSame($text('rawurlencode', $case[2] ?? $sent), self::queryOf($val, $arg), "case {$at}");
            }
            if (isset(self::utility()->codec['form'])) {
                $this->assertSame($text('urlencode', $sent), self::passedRecord(['q' => $val], 'form', '`reqdata`', $deep),
                    "case {$at}");
            }
            if (isset(self::utility()->codec['multipart'])) {
                $body = self::passedRecord(['q' => $val], 'multipart', '`reqdata`', $deep);
                $edge = preg_replace('/--\z/', '', strstr($body, "\r\n", true));
                $parts = array_map(static fn (string $pair): string => "{$edge}\r\nContent-Disposition: form-data; name=\"" .
                    str_replace('=', "\"\r\n\r\n", $pair) . "\r\n", '' === $sent ? [] : explode('&', $sent));
                $this->assertSame(implode('', $parts) . "{$edge}--\r\n", $body, "case {$at}");
            }
        }
    }

    public function test_passed_in_brackets_a_value_without_a_text_is_refused_with_its_place(): void
    {
        $deep = ['style' => 'deepObject'];
        $this->assertSame('the value of "q.a.0.b" has no text (Closure)',
            self::queryOf(['a' => [['b' => fn (): int => 1]]], $deep));
        foreach (array_intersect(['form', 'multipart'], array_keys(self::utility()->codec)) as $kind) {
            $this->assertUnsendable('of "q.0.b" has no JSON form (class@anonymous)',
                self::passedRecord(['q' => [['b' => self::hidden()]]], $kind, '`reqdata`', $deep));
            $this->assertUnsendable('of "file.b" has no JSON form (BinarySource)',
                self::passedRecord(['file' => ['b' => ProjectNameBinary::bytes('x')]], $kind, '`reqdata`', $deep));
        }
    }

    // What a hook left is still in the types it chose.
    public function test_passed_the_sdks_own_transport_writes_a_header_as_text_and_a_body_in_pieces_whole(): void
    {
        $this->with_redirect_origins([], function (callable $fetch): void {
            foreach ([[self::given(['a', "\u{e9}"]), "a\u{e9}"], [self::given([1, PlWord::Open]), '[1,"open"]'],
                [self::given([]), '']] as [$body, $want]) {
                [, $err, $arrived] = $fetch('/x', ['method' => 'POST', 'body' => $body,
                    'headers' => ['x-a' => ['a', 1], 'x-b' => true, 'x-c' => null]]);
                $this->assertNull($err);
                $this->assertSame([$want], array_column($arrived, 'body'));
                $this->assertSame(['x-a' => 'a,1', 'x-b' => 'true'],
                    array_intersect_key($arrived[0]['headers'], ['x-a' => 1, 'x-b' => 1, 'x-c' => 1]));
            }
        });
    }

    public function test_passed_a_direct_call_refuses_an_argument_that_holds_no_names(): void
    {
        foreach ([[1], ['path' => 'x', 'headers' => 'X-A: 1'], ['path' => 'x', 'query' => 5],
            ['path' => 'x', 'params' => ['id']], ['path' => 'x', 'headers' => self::hidden()]] as $args) {
            $this->assertSame('request_args_invalid', self::asked($args), (string)json_encode($args));
        }
    }

    public function test_passed_a_direct_call_answers_a_refusal_whatever_its_control_says_of_throwing(): void
    {
        foreach (['request_args_invalid' => ['query' => 5], 'url_param_missing' => ['path' => 'x/{id}'],
            'spec_method_allow' => ['method' => 'NOPE']] as $code => $args) {
            $this->assertSame($code, self::asked($args + ['ctrl' => ['throw' => false]]));
        }
    }

    public function test_passed_the_headers_and_params_options_take_the_same_forms(): void
    {
        if (self::settled()) {
            $this->markTestSkipped('this SDK settles one of the options itself');
        }
        $wanted = self::asked(['path' => 'x/{id}'], ['headers' => ['x-a' => 'one'], 'params' => ['id' => 7]]);
        $this->assertSame('one', $wanted[2]);
        $this->assertStringEndsWith('x/7', $wanted[1]);
        foreach ([[new \ArrayObject(['x-a' => 'one']), [['id', 7]]], [[['x-a', 'one']], new \ArrayObject(['id' => 7])],
            [self::given(['x-a' => self::label('one')]), (object)['id' => 7]]] as [$headers, $params]) {
            $this->assertSame($wanted, self::asked(['path' => 'x/{id}'], ['headers' => $headers, 'params' => $params]));
        }
    }


    // --- prepare_body ------------------------------------------------------------

    // The point is what the generated config holds for an update whose
    // definition declares no body.
    private static function undeclaredBodySpec(array $data, ?array $call = null): ProjectNameSpec
    {
        $ctx = self::ctx([
            'op' => new ProjectNameOperation(['name' => 'update', 'entity' => 'x', 'input' => 'data']),
            'point' => [
                'method' => 'PUT', 'parts' => ['thing', '{id}', 'seen'], 'params' => ['id'],
                'args' => [
                    'params' => [['name' => 'id', 'orig' => 'id', 'kind' => 'param']],
                    'header' => [['name' => 'trace', 'orig' => 'X-Trace', 'kind' => 'header']],
                    'query' => [['name' => 'full', 'orig' => 'full', 'kind' => 'query']],
                    'path' => [['name' => 'id']],
                ],
                'transform' => ['req' => '`reqdata`', 'res' => '`body`'],
                'body' => ['kind' => 'none'],
            ],
            'reqdata' => $data,
            'spec' => new ProjectNameSpec([
                'base' => 'http://h', 'path' => 'a', 'method' => 'PUT',
                'headers' => $call ?? ['content-type' => 'application/json'],
            ]),
        ]);
        $ctx->ctrl->headers = $call;
        $ctx->spec->params = ProjectNamePrepareParams::call($ctx);
        $ctx->spec->body = ProjectNamePrepareBody::call($ctx);
        [, $err] = ProjectNameMakeFetchDef::call($ctx);
        self::assertNull($err);
        return $ctx->spec;
    }

    public function test_an_operation_that_declares_no_body_sends_its_arguments_without_one(): void
    {
        $spec = self::undeclaredBodySpec(['id' => 't1', 'trace' => 'a1', 'full' => true]);
        $this->assertNull($spec->body);
        $this->assertSame([], $spec->headers);
        $this->assertSame(['id' => 't1'], $spec->params);
    }

    public function test_without_a_body_the_content_type_a_call_passes_itself_stays(): void
    {
        $spec = self::undeclaredBodySpec(['id' => 't1'], ['Content-Type' => 'text/plain']);
        $this->assertNull($spec->body);
        $this->assertSame(['Content-Type' => 'text/plain'], $spec->headers);
    }

    public function test_a_name_beyond_the_arguments_is_sent_as_the_body(): void
    {
        $spec = self::undeclaredBodySpec(['id' => 't1', 'trace' => 'a1', 'note' => 'n']);
        $this->assertEquals(['note' => 'n'], (array)$spec->body);
        $this->assertSame(['content-type' => 'application/json'], $spec->headers);
    }


    // --- make_fetch_def ----------------------------------------------------------

    public function test_make_fetch_def_guards_a_missing_spec(): void
    {
        $ctx = self::ctx(['spec' => null]);
        [, $err] = ProjectNameMakeFetchDef::call($ctx);
        $this->assertSame('fetchdef_no_spec', self::code($err));
    }

    // The headers a request goes out with: the call's own, or else the client's.
    private static function sentHeaders(string $method, mixed $body = null, ?array $call = null): array
    {
        $ctx = self::ctx(['spec' => new ProjectNameSpec([
            'base' => 'http://h', 'path' => 'a', 'method' => $method, 'body' => $body,
            'headers' => $call ?? ['content-type' => 'application/json'],
        ])]);
        $ctx->ctrl->headers = $call;
        [$fetchdef, $err] = ProjectNameMakeFetchDef::call($ctx);
        self::assertNull($err);
        return $fetchdef['headers'];
    }

    public function test_a_write_or_a_delete_without_a_body_states_no_content_type(): void
    {
        foreach (['POST', 'PUT', 'PATCH', 'DELETE'] as $method) {
            $this->assertSame([], self::sentHeaders($method), $method);
        }
    }

    public function test_a_delete_without_a_body_keeps_the_content_type_its_call_passes(): void
    {
        $own = ['Content-Type' => 'text/plain'];
        $this->assertSame($own, self::sentHeaders('DELETE', null, $own));
    }

    public function test_a_delete_with_a_body_keeps_that_of_the_client_as_a_get_or_a_head_does_without_one(): void
    {
        $client = ['content-type' => 'application/json'];
        $this->assertSame($client, self::sentHeaders('DELETE', ['x' => 1]));
        $this->assertSame($client, self::sentHeaders('GET'));
        $this->assertSame($client, self::sentHeaders('HEAD'));
    }

    public function test_make_fetch_def_serialises_body_and_inits_missing_result(): void
    {
        $ctx = self::ctx([
            'spec' => new ProjectNameSpec([
                'step' => 's', 'method' => 'POST', 'base' => 'http://h',
                'prefix' => '', 'suffix' => '', 'path' => 'a', 'body' => ['x' => 1],
            ]),
            'result' => null,
        ]);
        [$fetchdef, $err] = ProjectNameMakeFetchDef::call($ctx);
        $this->assertNull($err);
        $this->assertIsString($fetchdef['body']);
        $this->assertStringContainsString('http://h', $fetchdef['url']);
        $this->assertNotNull($ctx->result); // result was lazily created
    }


    // --- make_url ------------------------------------------------------------------

    // With no origin in the base, a path that starts with // names a host.
    public function test_make_url_followed_link_is_sent_as_written_and_names_no_host(): void
    {
        foreach ([
            ['http://h', '/v1//a', 'http://h/v1//a'],
            ['http://h', '//other.test/a', 'http://h//other.test/a'],
            ['', '//other.test/a', '/other.test/a'],
        ] as [$base, $path, $url]) {
            $ctx = self::ctx([
                'spec' => new ProjectNameSpec(['base' => $base, 'path' => $path, 'followed' => true]),
                'result' => new ProjectNameResult([]),
            ]);
            $this->assertSame([$url, null], ProjectNameMakeUrl::call($ctx));
        }
    }

    public function test_make_url_the_parameters_follow_the_query_a_path_holds(): void
    {
        $asked = function (string $path, array $query = []): string {
            $ctx = self::ctx([
                'spec' => new ProjectNameSpec(['base' => 'http://h', 'path' => $path, 'params' => ['id' => 'u1'],
                    'query' => $query, 'authquery' => ['api_key']]),
                'result' => new ProjectNameResult([]),
            ]);
            [$url, $err] = ProjectNameMakeUrl::call($ctx);
            $this->assertArrayNotHasKey('api_key', $ctx->result->resmatch ?? []);
            return null === $err ? $url : $err->sdk_code;
        };
        $this->assertSame('http://h/x?page=2', $asked('/x?page=2'));
        $this->assertSame('http://h/x?page=2&size=5', $asked('/x?page=2', ['size' => 5]));
        $this->assertSame('http://h/x?page=2&api_key=KEY01', $asked('/x?page=2', ['api_key' => 'KEY01']));
        $this->assertSame('http://h/x?page=2&size=5#top', $asked('/x?page=2#top', ['size' => 5]));
        $this->assertSame('http://h/x?size=5', $asked('/x?', ['size' => 5]));
        $this->assertSame('http://h/x/?next=https://a/b', $asked('/x/?next=https://a/b'));
        $this->assertSame('http://h/x/u1?user=u1', $asked('/x/{id}?user={id}'));
        $this->assertSame('url_param_missing', $asked('/x?user={name}'));
    }

    public function test_make_url_a_boolean_goes_out_as_true_or_false(): void
    {
        foreach ([[true, 'true'], [false, 'false']] as [$on, $word]) {
            $ctx = self::ctx([
                'spec' => new ProjectNameSpec(['base' => 'http://h', 'path' => '/lamp/{on}']),
                'result' => new ProjectNameResult([]),
            ]);
            $ctx->point = [
                'method' => 'GET', 'parts' => ['lamp', '{on}'],
                'args' => ['params' => [['name' => 'on', 'orig' => 'on', 'kind' => 'param']]],
            ];
            $ctx->reqmatch = ['on' => $on, 'archived' => $on, 'flags' => [true, false]];
            $ctx->spec->params = ProjectNamePrepareParams::call($ctx);
            $ctx->spec->query = ProjectNamePrepareQuery::call($ctx);
            $this->assertSame(["http://h/lamp/$word?archived=$word&flags=true&flags=false", null],
                ProjectNameMakeUrl::call($ctx));
        }
    }


    // --- make_error + done ---------------------------------------------------------

    public function test_done_returns_resdata_on_success(): void
    {
        $ctx = self::ctx(['result' => new ProjectNameResult(['ok' => true, 'resdata' => 42])]);
        $this->assertSame(42, ProjectNameDone::call($ctx));
    }

    public function test_done_raises_the_error_when_not_ok(): void
    {
        $ctx = self::ctx(['result' => new ProjectNameResult(['ok' => false])]);
        $this->expectException(ProjectNameError::class);
        ProjectNameDone::call($ctx);
    }

    public function test_make_error_returns_resdata_when_ctrl_throw_is_false(): void
    {
        $ctx = self::ctx(['result' => new ProjectNameResult(['ok' => false, 'resdata' => 'fallback'])]);
        $ctx->ctrl->throw_err = false;
        $this->assertSame('fallback', ProjectNameMakeError::call($ctx, null));
    }

    public function test_make_error_records_to_ctrl_explain(): void
    {
        $ctx = self::ctx(['result' => new ProjectNameResult(['ok' => false])]);
        $ctx->ctrl->throw_err = false;
        $ctx->ctrl->explain = ['on' => true];
        ProjectNameMakeError::call($ctx, null);
        $this->assertNotNull($ctx->ctrl->explain['err'] ?? null);
    }


    // --- feature_add ordering ---------------------------------------------------

    public function test_feature_add_appends_in_call_order(): void
    {
        $client = new PlClient([]);
        $ctx = self::ctx(['client' => $client]);
        $a = new ProjectNameBaseFeature();
        $b = new ProjectNameBaseFeature();
        ProjectNameFeatureAdd::call($ctx, $a);
        ProjectNameFeatureAdd::call($ctx, $b);
        $this->assertSame([$a, $b], $client->features);
    }

    private static function named_feature(string $name): ProjectNameBaseFeature
    {
        $f = new ProjectNameBaseFeature();
        $f->name = $name;
        return $f;
    }

    public function test_feature_add_ordering_before_after_replace(): void
    {
        // `_options` on an extend-feature instance positions it relative to
        // an already-added feature (mirrors the TS featureAdd).
        $client = new PlClient([]);
        $ctx = self::ctx(['client' => $client]);
        $names = fn() => array_map(fn($f) => $f->name, $client->features);

        ProjectNameFeatureAdd::call($ctx, self::named_feature('a'));
        ProjectNameFeatureAdd::call($ctx, self::named_feature('b'));
        $this->assertSame(['a', 'b'], $names());

        $before = self::named_feature('z1');
        $before->_options = ['__before__' => 'b'];
        ProjectNameFeatureAdd::call($ctx, $before);
        $this->assertSame(['a', 'z1', 'b'], $names());

        $after = self::named_feature('z2');
        $after->_options = ['__after__' => 'a'];
        ProjectNameFeatureAdd::call($ctx, $after);
        $this->assertSame(['a', 'z2', 'z1', 'b'], $names());

        $replace = self::named_feature('z3');
        $replace->_options = ['__replace__' => 'z1'];
        ProjectNameFeatureAdd::call($ctx, $replace);
        $this->assertSame(['a', 'z2', 'z3', 'b'], $names());

        // An ordering option naming no existing feature falls back to append.
        $miss = self::named_feature('z4');
        $miss->_options = ['__before__' => 'missing'];
        ProjectNameFeatureAdd::call($ctx, $miss);
        $this->assertSame(['a', 'z2', 'z3', 'b', 'z4'], $names());
    }


    // --- prepare_auth ------------------------------------------------------------

    /**
     * A cookie credential as prepare_auth writes it: `<scheme>=K` for the
     * probe key, with no scheme prefix and nothing else in the bag.
     */
    private const COOKIE_PAIR = '/^[^=;]+=K$/';

    /**
     * A first set of several schemes places each where the API declares it,
     * and takes no auth.prefix. A group skips only per test, so each does.
     */
    private function several(): void
    {
        if (1 < count(((ProjectNameConfig::shared_config()['sets'] ?? [])[0] ?? [])['scheme'] ?? [])) {
            $this->markTestSkipped('the first set of this SDK sends several schemes, '
                . 'each placed where the API declares it');
        }
    }

    private static function basic(): bool
    {
        return 'basic' === ((ProjectNameConfig::shared_config()['schemes'] ?? [])[0]['kind'] ?? null);
    }

    // A key, a token or a Basic pair: a static scheme that does not sign, so
    // prepare_auth places it.
    private static function staticScheme(): bool
    {
        return in_array((ProjectNameConfig::shared_config()['schemes'] ?? [])[0]['kind'] ?? null,
            ['apikey', 'bearer', 'basic'], true);
    }

    private static function auth_sent(string $key, string $password = ''): string
    {
        return self::basic() ? base64_encode($key . ':' . $password) : $key;
    }

    // A client of these exact options: the context reads its client's, and the
    // primary scheme from the config, as a client's root context does.
    private static function auth_ctx(array $options, ?ProjectNameSpec $spec): ProjectNameContext
    {
        $client = new PlClient($options);
        return self::ctx([
            'client' => $client,
            'config' => ProjectNameConfig::shared_config(),
            'spec' => $spec,
        ]);
    }

    private static function auth_bags(): ProjectNameSpec
    {
        return new ProjectNameSpec(['headers' => [], 'query' => []]);
    }

    private static function cred(string $value, ?string $second = null): array
    {
        return Runner::credential($value, $second);
    }

    /**
     * Run prepare_auth with both containers present and see which one the
     * generated utility writes to, and under what name. Null means this SDK
     * places no credential at all - a public API - which is a legitimate
     * shape, and the tests below assert exactly that instead. `pair` is the
     * `<scheme>=` lead-in of a COOKIE credential, which rides the header bag
     * under the key `cookie` instead of taking a header of its own.
     *
     * @return array{where:string,name:string,value:mixed,pair:string}|null
     */
    private static function auth_probe(array $options): ?array
    {
        $ctx = self::auth_ctx($options, self::auth_bags());
        ProjectNamePrepareAuth::call($ctx);
        foreach (['headers', 'query'] as $where) {
            // A cookie credential rides the header bag, because a cookie IS
            // a header.
            $bag = 'query' === $where ? $ctx->spec->query : $ctx->spec->headers;
            foreach ($bag as $name => $value) {
                $pair = '';
                if ('headers' === $where && 'cookie' === $name && is_string($value)
                    && 1 === preg_match(self::COOKIE_PAIR, $value)) {
                    $pair = substr($value, 0, -1);
                }
                return ['where' => $where, 'name' => $name, 'value' => $value, 'pair' => $pair];
            }
        }
        return null;
    }

    /** @return array{where:string,name:string,value:mixed,pair:string}|null */
    private static function auth_credential(): ?array
    {
        return self::auth_probe(self::cred('K') + ['auth' => ['prefix' => 'Bearer']]);
    }

    /**
     * Every credential this SDK could place: each slot its scheme binds set,
     * so something lands unless the API is public.
     *
     * @return array{where:string,name:string,value:mixed,pair:string}|null
     */
    private static function auth_any_credential(): ?array
    {
        return self::auth_probe(self::cred('K', 'S') + ['auth' => ['prefix' => 'Bearer']]);
    }

    /** @return array{0:mixed,1:bool} the value left in the credential slot, and whether it is there */
    private static function auth_placed(array $options, $seed = null): array
    {
        $cred = self::auth_credential();
        $spec = self::auth_bags();
        if (null !== $cred && null !== $seed) {
            // Seed what prepare_auth would have written: pair is the
            // "<scheme>=" lead-in for a cookie and '' for a header or query,
            // so a clearing case removes a credential this SDK owns rather
            // than a cookie the caller put there.
            $seeded = $cred['pair'] . $seed;
            if ('query' === $cred['where']) {
                $spec->query[$cred['name']] = $seeded;
            } else {
                $spec->headers[$cred['name']] = $seeded;
            }
        }
        $ctx = self::auth_ctx($options, $spec);
        ProjectNamePrepareAuth::call($ctx);
        if (null === $cred) {
            return [null, false];
        }
        $bag = 'query' === $cred['where'] ? $ctx->spec->query : $ctx->spec->headers;
        return [$bag[$cred['name']] ?? null, array_key_exists($cred['name'], $bag)];
    }

    public function test_prepare_auth_guards_a_missing_spec(): void
    {
        $this->several();
        $ctx = self::auth_ctx(['auth' => ['prefix' => '']] + self::cred('K'), null);
        [, $err] = ProjectNamePrepareAuth::call($ctx);
        $this->assertSame('auth_no_spec', self::code($err));
    }

    /**
     * Without this the cases below cannot fail for an SDK whose credential the
     * probe misses: every one of them takes the public-API path instead.
     */
    public function test_prepare_auth_probe_finds_the_credential_this_sdk_places(): void
    {
        $this->several();
        $cred = self::auth_credential();
        $this->assertSame(null === $cred, null === self::auth_any_credential());
        $this->assertTrue(null !== $cred || !self::staticScheme(),
            'the probe found nothing where the primary scheme places a credential');
    }

    public function test_prepare_auth_places_the_credential_where_this_api_puts_it(): void
    {
        $this->several();
        $cred = self::auth_credential();
        if (null === $cred) {
            // A public API places nothing, and that is the whole assertion.
            [, $has] = self::auth_placed(self::cred('K') + ['auth' => ['prefix' => 'Bearer']]);
            $this->assertFalse($has);
            return;
        }
        $this->assertContains($cred['where'], ['headers', 'query']);
        if ('' !== $cred['pair']) {
            // A cookie credential is a `<scheme>=<key>` pair, and the scheme
            // name leaves no room for the option's prefix.
            // preg_match rather than assertMatchesRegularExpression, which
            // PHPUnit 8 does not have.
            $this->assertSame(1, preg_match(self::COOKIE_PAIR, (string) $cred['value']),
                (string) $cred['value']);
            return;
        }
        // A header credential is prefix-joined; a query credential is the raw
        // key, because a query parameter has nowhere to put a scheme name.
        $this->assertSame('query' === $cred['where'] ? 'K' : 'Bearer ' . self::auth_sent('K'),
            $cred['value']);
    }

    public function test_prepare_auth_a_raw_credential_goes_in_as_is(): void
    {
        $this->several();
        [$value, $has] = self::auth_placed(self::cred('K') + ['auth' => ['prefix' => '']]);
        $cred = self::auth_credential();
        if (null === $cred) {
            $this->assertFalse($has);
            return;
        }
        $this->assertSame($cred['pair'] . self::auth_sent('K'), $value);
    }

    // Where no credential is placed, what holds the scheme's name is the caller's and goes out.
    private function assertNonePlaced(array $options): void
    {
        $cred = self::auth_credential();
        $this->assertSame(null === $cred ? [null, false] : [$cred['pair'] . 'stale', true],
            self::auth_placed($options, 'stale'));
    }

    public function test_prepare_auth_an_empty_credential_places_none(): void
    {
        $this->several();
        $this->assertNonePlaced(self::cred('') + ['auth' => ['prefix' => 'Bearer']]);
    }

    public function test_prepare_auth_auth_switched_off_places_no_credential(): void
    {
        $this->several();
        $this->assertNonePlaced(self::cred('K') + ['auth' => ['active' => false]]);
    }

    public function test_prepare_auth_a_missing_credential_option_places_no_credential(): void
    {
        $this->several();
        $this->assertNonePlaced(['auth' => ['prefix' => 'Bearer']]);
    }

    // A header's name has no case, the header that holds the cookies included; a
    // cookie's and a query parameter's name has one. A query argument gives way.
    public function test_prepare_auth_a_credential_replaces_the_callers_under_its_name_and_what_a_call_passes_stays(): void
    {
        $this->several();
        $cred = self::auth_credential();
        if (null === $cred) {
            $this->assertTrue(true);
            return;
        }
        $kind = '' !== $cred['pair'] ? 'cookie' : ('query' === $cred['where'] ? 'query' : 'header');
        $name = 'cookie' === $kind ? substr($cred['pair'], 0, -1) : $cred['name'];
        $upper = strtoupper($name) === $name ? strtolower($name) : strtoupper($name);
        $seeded = [
            'header' => ['x-other' => '1', $upper => 'stale'],
            'cookie' => ['Cookie' => 'other=1; ' . $upper . '=2; ' . $name . '=stale'],
            'query' => ['other' => '1', $upper => '2', $name => 'stale'],
        ][$kind];
        $wanted = [
            'header' => ['x-other' => '1', $name => self::auth_sent('K')],
            'cookie' => ['cookie' => 'other=1; ' . $upper . '=2; ' . $name . '=K'],
            'query' => ['other' => '1', $upper => '2', $name => 'K'],
        ][$kind];
        foreach ([[[], $wanted], [['own' => 'stale'], 'query' === $kind ? $wanted : $seeded]] as [$given, $want]) {
            $bags = ['headers' => [], 'query' => [], $cred['where'] => $seeded];
            $ctx = self::auth_ctx(self::cred('K') + ['auth' => ['prefix' => '']], new ProjectNameSpec($bags));
            $ctx->point = ['args' => [$kind => [['name' => 'own', 'orig' => $name]]]];
            $ctx->reqmatch = $given;
            ProjectNamePrepareAuth::call($ctx);
            $this->assertSame($want, 'query' === $kind ? $ctx->spec->query : $ctx->spec->headers, json_encode($given));
        }
    }

    /**
     * HTTP Basic joins the user with a password, which may be empty (RFC
     * 7617): Lob documents its key as the user with a blank password.
     */
    public function test_prepare_auth_http_basic_sends_the_user_with_a_blank_password(): void
    {
        $this->several();
        if (!self::basic()) {
            $this->assertTrue(true);
            return;
        }
        $cred = self::auth_credential();
        $this->assertTrue(null !== $cred && 'headers' === $cred['where'] && '' === $cred['pair'],
            'the probe did not find the Basic credential in the headers: ' . json_encode($cred));
        $basic = ['auth' => ['prefix' => 'Basic']];
        $this->assertSame('Basic ' . base64_encode('K:S'), self::auth_placed(self::cred('K', 'S') + $basic)[0]);
        $this->assertSame('Basic ' . base64_encode('K:'), self::auth_placed(self::cred('K') + $basic)[0]);
        $this->assertSame('Basic ' . base64_encode('K:'), self::auth_placed(self::cred('K', '') + $basic)[0]);
        $this->assertSame('stale', self::auth_placed(self::cred('', 'S') + $basic, 'stale')[0]);
    }


    // --- result helpers ------------------------------------------------------------

    public function test_result_headers_with_non_array_headers_yields_empty_map(): void
    {
        $ctx = self::ctx([
            'response' => new ProjectNameResponse(['headers' => null]),
            'result' => new ProjectNameResult([]),
        ]);
        ProjectNameResultHeaders::call($ctx);
        $this->assertSame([], $ctx->result->headers);
    }

    public function test_result_body_skips_parsing_when_the_body_is_null(): void
    {
        $ctx = self::ctx([
            'response' => new ProjectNameResponse([
                'json' => function () { return ['a' => 1]; },
                'body' => null,
            ]),
            'result' => new ProjectNameResult([]),
        ]);
        ProjectNameResultBody::call($ctx);
        $this->assertNull($ctx->result->body);
    }

    public function test_result_body_reads_a_file_points_json_error_past_a_byte_order_mark(): void
    {
        $ctx = self::ctx([
            'point' => ['response' => ['kind' => 'raw', 'binary' => true]],
            'response' => new ProjectNameResponse(['status' => 422, 'body' => "\u{FEFF}" . '{"id":"e1"}']),
            'result' => new ProjectNameResult(['status' => 422]),
        ]);
        ProjectNameResultBody::call($ctx);
        $this->assertSame(['id' => 'e1'], $ctx->result->body);
    }

    public function test_result_body_parses_a_body_php_reads_as_false(): void
    {
        $ctx = self::ctx([
            'response' => new ProjectNameResponse([
                'json' => function () { return 0; },
                'body' => '0',
            ]),
            'result' => new ProjectNameResult([]),
        ]);
        ProjectNameResultBody::call($ctx);
        $this->assertSame(0, $ctx->result->body);
        $this->assertSame('0', $ctx->result->text);
    }


    // --- an answer and its body ----------------------------------------------------
    // A transport may answer with its json alone, as the README's does.

    // An answer, its json, what an operation and a raw request make of it, and the
    // calls of json in two of each, without the cache and with it.
    private static function answers(): array
    {
        $record = ['id' => 'mock01'];
        $item = fn () => $record;
        $nojson = fn () => json_decode('no json', true, 512, JSON_THROW_ON_ERROR);
        $cut = fn () => throw new \RuntimeException('cut off');
        return [
            'one that names no body' => [[], $item, [true, $record, null], [true, $record, null], 4, 2],
            'a null body' => [['body' => null], $item, [true, null, null], [true, null, null], 0, 0],
            'a 204' => [['status' => 204], $item, [true, null, null], [true, null, null], 0, 0],
            'no length' => [['headers' => ['Content-Length' => ['0']]], $item,
                [true, null, null], [true, null, null], 0, 0],
            'a json that fails' => [[], $nojson, [false, null, 'response_json_invalid'],
                [false, null, 'response_json_invalid'], 4, 4],
            'a body that is cut off' => [[], $cut, [false, null, 'response_body_read'],
                [false, null, 'response_body_read'], 4, 4],
            'an HTTP failure' => [['status' => 500], $nojson, [false, null, 'request_status'],
                [false, null, 'request_status'], 4, 4],
            'an HTTP failure that is cut off' => [['status' => 500], $cut, [false, null, 'request_status'],
                [false, null, 'request_status'], 4, 4],
            'an HTTP failure that names a body' => [['status' => 500, 'body' => 'x'], $nojson,
                [false, null, 'request_status'], [false, null, 'request_status'], 4, 4],
        ];
    }

    private function readAnswer(array $more, callable $json, array $feature): array
    {
        $calls = 0;
        $read = function () use (&$calls, $json) {
            $calls++;
            return $json();
        };
        // A project may start retry or the cache for every client.
        $feature += ['retry' => ['active' => false], 'cache' => ['active' => false]];
        $client = new ProjectNameSDK(Runner::atPath(['base' => 'http://h', 'auth' => ['active' => false],
            'feature' => $feature, 'system' => ['fetch' =>
            fn ($url, $init) => [$more + ['status' => 200, 'statusText' => 'OK', 'headers' => [], 'json' => $read], null],
        ]]));
        $utility = $client->get_utility();
        $operated = $asked = [];
        for ($i = 0; $i < 2; $i++) {
            $ctx = self::ctx(['client' => $client, 'utility' => $utility, 'spec' => new ProjectNameSpec([
                'base' => 'http://h', 'prefix' => '', 'suffix' => '', 'path' => 'a',
                'method' => 'GET', 'headers' => [], 'step' => 's',
            ])]);
            ($utility->make_request)($ctx);
            ($utility->make_response)($ctx);
            $code = fn ($err) => null === $err ? null : self::code($err);
            $operated[] = [$ctx->result->ok, $ctx->result->body, $code($ctx->result->err)];
            $res = $client->direct(['path' => 'b']);
            $this->assertSame($more['status'] ?? 200, $res['status']);
            $asked[] = [$res['ok'], $res['data'], $code($res['err'] ?? null)];
        }
        return [$operated, $asked, $calls];
    }

    public function test_graphql_variables_go_out_as_a_map_an_empty_one_too(): void
    {
        $sent = [];
        $client = new ProjectNameSDK(Runner::atPath(['base' => 'http://h', 'auth' => ['active' => false],
            'feature' => ['retry' => ['active' => false], 'cache' => ['active' => false]],
            'system' => ['fetch' => function ($url, $init) use (&$sent) {
                $sent[] = $init['body'];
                return [['status' => 200, 'statusText' => 'OK', 'headers' => [], 'json' => fn () => ['data' => []]], null];
            }],
        ]));
        $client->graphql('q');
        $client->graphql('q', ['ids' => []]);

        $point = ['kind' => 'graphql', 'graphql' => ['doc' => 'q', 'vars' => [
            ['name' => 'id', 'from' => 'id'], ['name' => 'input', 'from' => '']]]];
        foreach ([[], ['input' => []], ['id' => 'a', 'input' => ['title' => 't']]] as $variables) {
            $sent[] = ProjectNameMedia::requestBody($point, ['query' => 'q', 'variables' => $variables]);
        }
        $this->assertSame([
            '{"query":"q","variables":{}}',
            '{"query":"q","variables":{"ids":[]}}',
            '{"query":"q","variables":{}}',
            '{"query":"q","variables":{"input":{}}}',
            '{"query":"q","variables":{"id":"a","input":{"title":"t"}}}',
        ], $sent);
    }

    public function test_a_graphql_argument_is_its_text_and_an_input_object_is_not(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = ($utility->make_context)(['opname' => 'update'], $client->get_root_ctx());
        $ctx->op = new ProjectNameOperation(['name' => 'update', 'entity' => 'x', 'input' => 'data']);
        $ctx->point = ['args' => ['params' => [['name' => 'id'], ['name' => 'line']]], 'graphql' => ['doc' => 'doc', 'vars' => [
            ['name' => 'noteId', 'from' => 'id'], ['name' => 'line', 'from' => 'line', 'json' => true],
            ['name' => 'input', 'from' => '']]]];
        $own = self::label('a 1');
        $ctx->reqdata = ['id' => $own, 'line' => $own, 'n' => $own];
        $this->assertSame(['query' => 'doc', 'variables' => ['noteId' => 'a 1', 'line' => $own, 'input' => ['n' => $own]]],
            ($utility->graphql_body)($ctx));
    }

    public function test_a_graphql_variable_is_the_calls_else_the_entitys_and_else_left_out(): void
    {
        $client = ProjectNameSDK::test(null, null);
        $utility = $client->get_utility();
        $ctx = ($utility->make_context)(['opname' => 'update'], $client->get_root_ctx());
        $ctx->op = new ProjectNameOperation(['name' => 'update', 'entity' => 'x', 'input' => 'data']);
        $ctx->point = ['args' => ['params' => [['name' => 'id'], ['name' => 'after']]], 'graphql' => ['doc' => 'doc', 'vars' => [
            ['name' => 'id', 'from' => 'id'], ['name' => 'after', 'from' => 'after'], ['name' => 'input', 'from' => '']]]];
        $ctx->reqdata = ['title' => 'T'];
        $ctx->data = ['id' => 'i1', 'title' => 'S'];
        $this->assertSame(['query' => 'doc', 'variables' => ['id' => 'i1', 'input' => ['title' => 'T']]],
            ($utility->graphql_body)($ctx));
    }

    public function test_an_answer_is_read_by_its_json_unless_it_says_it_has_no_body(): void
    {
        foreach (self::answers() as $name => [$more, $json, $operation, $direct, $calls]) {
            $this->assertSame([[$operation, $operation], [$direct, $direct], $calls],
                $this->readAnswer($more, $json, []), $name);
        }
    }

    public function test_an_answer_reads_the_same_through_the_cache(): void
    {
        if (!isset(ProjectNameConfig::shared_config()['feature']['cache'])) {
            $this->markTestSkipped('no cache in this SDK');
        }
        foreach (self::answers() as $name => [$more, $json, $operation, $direct, , $calls]) {
            $this->assertSame([[$operation, $operation], [$direct, $direct], $calls],
                $this->readAnswer($more, $json, ['cache' => ['active' => true, 'ttl' => 10000]]), $name);
        }
    }


    // --- a transform that is one path ------------------------------------------------

    private const RECORD_TEXT = '{"items":{"id":"item0","b":[1,{"x":null}],"a":2.5}}';
    private const ONE_PATH = ['req' => '`reqdata`', 'res' => '`body.items`'];
    private const SINGLE = ['load' => 'GET', 'create' => 'POST', 'update' => 'PUT', 'patch' => 'PATCH',
        'remove' => 'DELETE'];

    public static function singles(): array
    {
        return array_map(fn (string $op): array => [$op], array_keys(self::SINGLE));
    }

    // A client whose every operation takes the test's transform and answer. Its
    // hooks are the test's alone, so that no feature of the project takes a part.
    private static function driven(array $transform, array $options = [], string $path = 'a'): object
    {
        $sdk = (object)['sent' => [], 'asked' => null, 'hooks' => [], 'ctx' => null,
            'body' => json_decode(self::RECORD_TEXT, true)];
        $options['feature'] = ($options['feature'] ?? []) +
            ['retry' => ['active' => false], 'cache' => ['active' => false]];
        $answer = function (string $url, array $init) use ($sdk): array {
            $sdk->sent[] = $init['body'] ?? null;
            $sdk->asked = [$url, $init];
            return [['status' => 200, 'statusText' => 'OK', 'headers' => [], 'body' => self::RECORD_TEXT,
                'json' => fn () => $sdk->body], null];
        };
        $options += ['base' => 'http://h', 'auth' => ['active' => false], 'system' => ['fetch' => $answer]];
        $sdk->client = new ProjectNameSDK(Runner::atPath(array_filter($options, fn ($val): bool => null !== $val)));
        $sdk->client->get_root_ctx()->utility->feature_hook = function ($ctx, $name) use ($sdk, $transform, $path) {
            if ('PrePoint' === $name) {
                $sdk->ctx = $ctx;
                $ctx->out['point'] = ['method' => self::SINGLE[$ctx->op->name], 'parts' => [$path], 'params' => [],
                    'args' => [], 'transform' => $transform];
            }
            if (isset($sdk->hooks[$name])) {
                $sdk->hooks[$name]($ctx);
            }
        };
        return $sdk;
    }

    /** @dataProvider singles */
    #[\PHPUnit\Framework\Attributes\DataProvider('singles')]
    public function test_one_path_an_entity_holds_the_value_itself_and_hands_out_copies(string $op): void
    {
        $sdk = self::driven(self::ONE_PATH);
        $ent = $this->an_entity($sdk->client, $op);
        $ent->$op([]);
        $want = json_decode(self::RECORD_TEXT, true)['items'];
        $this->assertSame($want, $sdk->ctx->result->resdata);
        $given = $ent->data_get();
        $given['id'] = $given['b'][1]['x'] = 'changed';
        $this->assertSame($want, $ent->data_get(), 'a change to what data_get gave reached the entity');

        // An array has no identity, so what the call takes tells that none was copied.
        $sdk->body['items']['many'] = array_map(fn (int $n): array => ['id' => "m{$n}"], range(1, 5000));
        $copy = self::taken(fn () => \Voxgig\Struct\Struct::clone($sdk->body['items']));
        $this->assertLessThan($copy / 2, self::taken(fn () => $ent->$op([])), 'the record was copied');
        $this->assertSame($sdk->body['items'], self::held($ent, '_data'));
    }

    // The most memory a call takes beyond what is held before it.
    private static function taken(callable $call): int
    {
        gc_collect_cycles();
        memory_reset_peak_usage();
        $from = memory_get_usage();
        $call();
        return memory_get_peak_usage() - $from;
    }

    public function test_one_path_that_leads_nowhere_gives_nothing_and_a_map_is_shaped(): void
    {
        foreach ([['`body.nope`', null], ['`body.items.b.1.x`', null], ['`body.items.id`', 'item0'],
            [['id' => '`body.items.id`', 'none' => '`body.nope`'], ['id' => 'item0']]] as [$res, $want]) {
            $sdk = self::driven(['req' => '`reqdata`', 'res' => $res]);
            $this->an_entity($sdk->client, 'load')->load();
            $this->assertSame($want, $sdk->ctx->result->resdata, (string)json_encode($res));
        }
    }

    // As transform() gives them, whatever a transport or a hook of the caller made.
    public function test_one_path_gives_every_map_as_an_array(): void
    {
        $sdk = self::driven(self::ONE_PATH);
        $made = json_decode(self::RECORD_TEXT);
        foreach ([$made, ['items' => $made->items], ['items' => (array)$made->items]] as $body) {
            $sdk->body = $body;
            $ent = $this->an_entity($sdk->client, 'load')->load();
            $this->assertSame(json_decode(self::RECORD_TEXT, true)['items'], self::held($ent, '_data'));
        }
        $this->assertEquals(json_decode(self::RECORD_TEXT), $made, "the transport's own value changed");
    }

    public function test_one_path_a_body_is_a_copy_of_the_callers_data_which_a_hook_may_write_into(): void
    {
        foreach (['create', 'update', 'patch'] as $op) {
            $sdk = self::driven(self::ONE_PATH);
            $ent = $this->an_entity($sdk->client, $op);
            $name = 'n';
            $item = (object)['n' => 1.5];
            $data = ['name' => &$name, 'list' => [$item], 'none' => null];
            $ent->$op($data);
            $sdk->hooks['PreRequest'] = function ($ctx) {
                $ctx->spec->body['name'] = $ctx->spec->body['list'][0]['n'] = 'hook';
            };
            $ent->$op($data);
            $this->assertSame(['{"name":"n","list":[{"n":1.5}],"none":null}',
                '{"name":"hook","list":[{"n":"hook"}],"none":null}'], $sdk->sent, $op);
            $this->assertSame(['n', 1.5], [$name, $item->n], 'a hook changed the data of the caller');
        }
    }

    public function test_one_path_an_explain_record_holds_data_of_its_own_with_clean_off_too(): void
    {
        $want = json_decode(self::RECORD_TEXT, true)['items'];
        foreach ([true, false] as $active) {
            $sdk = self::driven(self::ONE_PATH, ['clean' => ['active' => $active]]);
            $ent = $this->an_entity($sdk->client, 'load')->load(null, ['explain' => ['on' => true]]);
            $held = $sdk->ctx->ctrl->explain['result'];
            $held = is_array($held) ? (object)$held : $held;
            $this->assertSame([$want, $want], [$held->resdata, $held->body['items']]);
            $held->resdata['id'] = $held->resdata['b'][1]['x'] = $held->body['items']['id'] = 'changed';
            $this->assertSame($want, $ent->data_get(), 'a change to the record reached the entity');
        }
    }

    // With a list of what it saw, searched for each part, this takes many seconds.
    public function test_a_record_of_many_parts_is_searched_for_a_file_source_in_one_pass(): void
    {
        $parts = [];
        for ($at = 0; $at < 100000; $at++) {
            $parts[] = new \stdClass();
        }
        $began = hrtime(true);
        $this->assertNull(ProjectNameBinaryUtility::sourceIn(['items' => $parts]));
        $this->assertLessThan(2e9, hrtime(true) - $began);
        $parts[] = (object)['file' => ProjectNameBinary::bytes('x')];
        $this->assertSame('items.100000.file', ProjectNameBinaryUtility::sourceIn(['items' => $parts]));
    }

    public function test_the_sdks_own_transport_reads_a_text_once_for_a_miss_too(): void
    {
        $known = ProjectNameConfig::shared_config()['feature'];
        foreach (array_intersect(['', 'cache', 'timeout'], ['', ...array_keys($known)]) as $wrapped) {
            [$served, $path] = $this->events_client([], 200, 'application/json', self::RECORD_TEXT);
            $sdk = self::driven(self::ONE_PATH, ['base' => self::$events_base, 'system' => null,
                'feature' => ['cache' => ['active' => '' !== $wrapped && isset($known['cache']), 'ttl' => 10000],
                    'timeout' => ['active' => 'timeout' === $wrapped]]], $path);
            $want = json_decode(self::RECORD_TEXT, true)['items'];
            for ($n = 0; $n < 3; $n++) {
                $record = $this->an_entity($sdk->client, 'load')->load();
                $this->assertSame($want, self::held($record, '_data'), $wrapped);
                $record->data_set(['id' => 'changed']);
            }
            [$res] = ($served->get_utility()->fetcher)($served->get_root_ctx(), self::$events_base . '/' . $path,
                ['method' => 'GET', 'headers' => []]);
            $this->assertTrue(ProjectNameMedia::givesText($res['json'], $res['body']));
            $this->assertFalse(ProjectNameMedia::givesText($res['json'], ' ' . $res['body']));
            $this->assertFalse(ProjectNameMedia::givesText(fn () => $res['json'](), $res['body']));
        }
    }


    // --- a value that holds itself ---------------------------------------------------

    private static function ring(): \stdClass
    {
        $one = (object)['list' => [1]];
        $one->self = $one;
        return $one;
    }

    // The same as an array, which holds itself by reference alone.
    /** @return array<string, mixed> */
    private static function arrayRing(): array
    {
        $one = ['list' => [1]];
        $one['self'] = &$one;
        return $one;
    }

    // Each of the two, by the place where it is first met again.
    /** @return array<string, mixed> */
    private static function rings(): array
    {
        return ['self' => self::ring(), 'self.self' => self::arrayRing()];
    }

    // A value a number of levels deep, and how deep one is.
    private static function nested(int $levels): mixed
    {
        return 0 === $levels ? 'end' : ['in' => self::nested($levels - 1)];
    }

    private static function levels(mixed $val): int
    {
        return is_array($val) ? 1 + self::levels($val['in']) : 0;
    }

    /** @return list<string> */
    private static function noForm(string $at): array
    {
        return ['request_body_encode', "the value of \"{$at}\" has no JSON form (a circular reference)"];
    }

    /** @return list<string> */
    private static function ringText(string $at): array
    {
        return self::noText($at, 'a circular reference');
    }

    private static function raised(callable $call): ?ProjectNameError
    {
        try {
            $call();
        } catch (ProjectNameError $err) {
            return $err;
        }
        return null;
    }

    // What a client says of an option it refuses.
    /** @return ?list<string> */
    private static function refusedOption(callable $make): ?array
    {
        $err = self::raised($make);
        return null === $err ? null : [$err->sdk_code, $err->getMessage()];
    }

    /** @return ?list<string> */
    private static function seeded(mixed $record): ?array
    {
        return self::refusedOption(fn () => ProjectNameSDK::test(['entity' => ['thing' => ['a' => $record]]]));
    }

    /** @return list<string> */
    private static function circular(string $at): array
    {
        $name = ProjectNameConfig::shared_config()['main']['name'];
        return ['options_invalid', "{$name}: the {$at} option is a circular reference"];
    }

    // Every entity the client makes of one argument.
    /** @return list<object> */
    private static function entities(ProjectNameSDK $client, array $arg): array
    {
        return array_map(static fn (string $name): object => $client->$name($arg),
            array_values(preg_grep('/^[A-Z]/', get_class_methods($client))));
    }

    // A client whose calls each take an id in their path.
    private static function byId(): object
    {
        $sdk = self::driven(self::ONE_PATH);
        $sdk->hooks['PrePoint'] = static function ($ctx): void {
            $ctx->out['point'] = ['parts' => ['a', '{id}'],
                'args' => ['params' => [['name' => 'id', 'orig' => 'id']]]] + $ctx->out['point'];
        };
        return $sdk;
    }

    public function test_a_value_that_holds_itself_an_entity_keeps_it(): void
    {
        $client = ProjectNameSDK::test();
        $ent = $this->an_entity($client);
        foreach (['data', 'match'] as $name) {
            [$set, $get] = [$name . '_set', $name . '_get'];
            $given = self::ring();
            $ent->$set($given);
            $given->late = $ent->$get()['self']->mine = true;
            $held = $ent->$get();
            $this->assertTrue($held['self'] === $held['self']->self, $name);
            $this->assertSame([['list', 'self'], ['list', 'self']],
                [array_keys($held), array_keys(get_object_vars($held['self']))], $name);

            $given = self::arrayRing();
            $ent->$set($given);
            $given['self']['late'] = true;
            $handed = $ent->$get();
            $handed['self']['mine'] = true;
            $this->assertSame(['list', 'self'], array_keys($ent->$get()['self']['self']['self']['self']), $name);
        }
        foreach (self::entities($client, ['more' => self::ring()] + self::arrayRing()) as $made) {
            $held = $made->match_get();
            $this->assertTrue($held['more'] === $held['more']->self, $made->get_name());
            $this->assertSame(['list', 'self'], array_keys($held['self']['self']['self']), $made->get_name());
        }
    }

    /** @dataProvider singles */
    #[\PHPUnit\Framework\Attributes\DataProvider('singles')]
    public function test_a_value_that_holds_itself_a_call_that_would_send_it_is_refused_by_name(string $op): void
    {
        foreach (self::rings() as $at => $ring) {
            $given = in_array($op, ['load', 'remove'], true) ? self::ringText("more.{$at}") : self::noForm("more.{$at}");
            foreach ([
                'the call' => [$given, ['id' => 'i1', 'more' => $ring], null, null],
                'the path' => [self::ringText("id.{$at}"), ['id' => $ring], null, null],
                'ctrl' => [self::ringText("x-a.{$at}"), ['id' => 'i1'], ['headers' => ['x-a' => $ring]], null],
                "the entity's data" => [self::ringText("id.{$at}"), [], null, 'data_set'],
                "the entity's match" => [self::ringText("id.{$at}"), [], null, 'match_set'],
            ] as $name => [$want, $args, $ctrl, $set]) {
                $sdk = self::byId();
                $ent = $this->an_entity($sdk->client, $op);
                if (null !== $set) {
                    $ent->$set(['id' => $ring]);
                }
                $said = self::refusal(self::raised(fn () => $ent->$op($args, $ctrl)));
                $this->assertSame([$want, []], [$said, $sdk->sent], "{$name}: {$at}");
            }
        }
    }

    /** @dataProvider singles */
    #[\PHPUnit\Framework\Attributes\DataProvider('singles')]
    public function test_a_value_that_holds_itself_a_call_that_does_not_send_it_succeeds(string $op): void
    {
        foreach (self::rings() as $at => $ring) {
            $sdk = self::byId();
            $ent = $this->an_entity($sdk->client, $op);
            $ent->data_set($ring);
            $ent->match_set($ring);
            $ent->$op(['id' => 'i1']);
            $this->assertCount(1, $sdk->sent, $at);
        }
    }

    /** @dataProvider singles */
    #[\PHPUnit\Framework\Attributes\DataProvider('singles')]
    public function test_a_value_that_holds_itself_what_is_written_of_it_ends(string $op): void
    {
        foreach ([[self::ring(), self::linked()], [self::arrayRing(), self::linkedArrays()]] as [$ring, $linked]) {
            $sdk = self::byId();
            $ent = $this->an_entity($sdk->client, $op);
            $explain = ['mine' => $ring, 'all' => $linked];
            $failed = self::raised(fn () => $ent->$op(['id' => 'i1', 'more' => $linked], ['explain' => $explain]));
            $ent->data_set($ring);
            foreach (['failed' => $failed, 'explain' => $sdk->ctx->ctrl->explain, 'ctx' => $sdk->ctx] as $name => $written) {
                $this->assertStringContainsString('circular', (string)json_encode($written), $name);
            }
            $this->assertStringContainsString('[circular]', print_r($ent, true));
        }
    }

    public function test_a_value_that_holds_itself_a_raw_request_that_would_send_it_is_refused_by_name(): void
    {
        $sdk = self::driven(self::ONE_PATH);
        foreach (self::rings() as $at => $ring) {
            foreach ([
                [self::noForm($at), ['path' => 'x', 'method' => 'POST', 'body' => $ring]],
                [self::ringText("q.{$at}"), ['path' => 'x', 'query' => ['q' => $ring]]],
                [self::ringText("v.{$at}"), ['path' => 'x/{v}', 'params' => ['v' => $ring]]],
                [self::ringText("h.{$at}"), ['path' => 'x', 'headers' => ['h' => $ring]]],
                [self::ringText("h.{$at}"), ['path' => 'x', 'ctrl' => ['headers' => ['h' => $ring]]]],
            ] as [$want, $args]) {
                $this->assertSame($want, self::refusal($sdk->client->direct($args)['err']));
                $this->assertSame($want, self::refusal(self::raised(fn () => $sdk->client->prepare($args))));
            }
            $res = $sdk->client->graphql('query($v: V) { a(v: $v) }', ['v' => $ring]);
            $this->assertSame(self::noForm("variables.v.{$at}"), self::refusal($res['err']));
        }
        $this->assertSame([], $sdk->sent);
    }

    public function test_a_value_that_holds_itself_an_option_is_refused_by_name(): void
    {
        $feature = ProjectNameOption::path('feature');
        foreach (self::rings() as $at => $ring) {
            $cases = [["{$feature}.mine.held", $feature, ['mine' => ['held' => $ring]]],
                ["{$feature}.0.held", $feature, [['name' => 'mine', 'held' => $ring]]]];
            foreach (ProjectNameSchema::option() as $entry) {
                $cases[] = [$entry['path'], $entry['path'], $ring];
            }
            foreach ($cases as [$option, $path, $val]) {
                $opts = [];
                Runner::place($opts, $path, $val);
                $this->assertSame(self::circular("{$option}.{$at}"),
                    self::refusedOption(fn () => new ProjectNameSDK($opts)));
            }
        }
    }

    public function test_a_value_that_holds_itself_a_seed_is_refused_by_name(): void
    {
        $entity = ProjectNameOption::featurePath('test', 'entity');
        foreach (self::rings() as $at => $ring) {
            $this->assertSame(self::circular("{$entity}.thing.a.{$at}"), self::seeded($ring));
        }
    }

    public function test_200_levels_work_everywhere(): void
    {
        // Where Xdebug is loaded, it stops a program at 512 calls inside each other.
        ini_set('xdebug.max_nesting_level', '100000');
        $given = ['id' => 'i1', 'deep' => self::nested(200)];
        $this->assertNull(self::seeded($given));
        $sdk = self::driven(self::ONE_PATH);
        foreach (self::entities($sdk->client, $given) as $ent) {
            $made = $ent->match_get();
            $ent->match_set($given);
            $ent->data_set($given);
            $this->assertSame([200, 200, 200], array_map(fn (array $held): int => self::levels($held['deep']),
                [$made, $ent->match_get(), $ent->data_get()]), $ent->get_name());
        }
        $this->an_entity($sdk->client, 'create')->create($given);
        $this->assertSame(200, substr_count($sdk->sent[0], '{"in":'));
        ini_restore('xdebug.max_nesting_level');
    }


    // --- event stream --------------------------------------------------------------

    // A server that answers with an event stream where the model gives JSON: its
    // text is the record. One child process answers each request as its path asks.

    private const EVENTS = 'text/event-stream';
    private const EVENTS_TEXT = "event: ping\ndata: {\"id\": \"\u{e9}1\"}\n\ndata: [DONE]\n\n";
    private const EVENTS_SERVER = <<<'SERVER'
        $srv = stream_socket_server('tcp://127.0.0.1:0');
        fwrite(STDOUT, explode(':', stream_socket_get_name($srv, false))[1] . "\n");
        fflush(STDOUT);
        while ($sock = @stream_socket_accept($srv, 60)) {
            [$method, $path] = explode(' ', (string)fgets($sock)) + ['', ''];
            $length = 0;
            while (!in_array($line = fgets($sock), ["\r\n", "\n", false], true)) {
                if (1 === preg_match('/^content-length:\s*(\d+)/i', $line, $m)) {
                    $length = (int)$m[1];
                }
            }
            if (0 < $length) {
                stream_get_contents($sock, $length);
            }
            [$status, $type, $text, $more] = json_decode((string)hex2bin(basename($path)), true);
            fwrite($sock, "HTTP/1.1 {$status} X\r\nX-Asked: {$method}\r\nContent-Type: {$type}\r\n" .
                ($more ?? "Connection: close\r\n") . "\r\n" . (null === $more ? $text : base64_decode($text)));
            // One with more to come waits for the client to go.
            if (null !== $more && !str_starts_with($more, 'Connection: close')) {
                stream_set_timeout($sock, 5);
                fgetc($sock);
            }
            fclose($sock);
        }
        SERVER;
    private static mixed $events_proc = null;
    private static array $events_pipes = [];
    private static string $events_base = '';

    public static function tearDownAfterClass(): void
    {
        if (null !== self::$events_proc) {
            proc_terminate(self::$events_proc);
            proc_close(self::$events_proc);
            self::$events_proc = null;
        }
    }

    // A client of the server, and the path that asks for an answer.
    private function events_client(array $options, int $status, string $type, string $text,
        ?string $more = null): array
    {
        if (!function_exists('proc_open')) {
            $this->markTestSkipped('the server runs in a child process');
        }
        if (null === self::$events_proc) {
            self::$events_proc = proc_open([PHP_BINARY, '-r', self::EVENTS_SERVER], [1 => ['pipe', 'w']],
                self::$events_pipes);
            self::$events_base = 'http://127.0.0.1:' . trim((string)fgets(self::$events_pipes[1]));
        }
        return [new ProjectNameSDK(Runner::atPath($options + ['base' => self::$events_base,
            'auth' => ['active' => false]])), bin2hex((string)json_encode([$status, $type, $text, $more]))];
    }

    private function events_ran(string $opname, int $status, string $type, string $text,
        array $options = [], ?string $more = null): ProjectNameContext
    {
        [$client, $path] = $this->events_client($options, $status, $type, $text, $more);
        $utility = $client->get_utility();
        $ctx = ($utility->make_context)(['opname' => $opname, 'client' => $client, 'utility' => $utility],
            $client->get_root_ctx());
        $ctx->point = ['response' => ['kind' => 'json', 'media' => 'application/json'],
            'transform' => ['res' => '`body.item`']];
        $ctx->spec = new ProjectNameSpec(['base' => self::$events_base, 'path' => $path, 'method' => 'POST',
            'headers' => [], 'step' => 's']);
        foreach (['make_request', 'make_response', 'make_result'] as $step) {
            $this->assertNull(($utility->$step)($ctx)[1]);
        }
        return $ctx;
    }

    public function test_an_event_stream_is_its_text_which_no_response_transform_reads(): void
    {
        foreach (['load', 'create', 'update', 'patch', 'remove'] as $opname) {
            $result = $this->events_ran($opname, 200, self::EVENTS, self::EVENTS_TEXT)->result;
            $this->assertNull($result->err);
            $this->assertSame([true, self::EVENTS_TEXT, ['$body' => self::EVENTS_TEXT]],
                [$result->ok, $result->text, $result->resdata]);
        }
    }

    public function test_an_event_streams_type_counts_in_any_case_and_with_parameters(): void
    {
        foreach ([self::EVENTS . '; charset=utf-8', 'TEXT/Event-Stream', self::EVENTS . ';x=y'] as $type) {
            $this->assertSame(['$body' => self::EVENTS_TEXT],
                $this->events_ran('create', 200, $type, self::EVENTS_TEXT)->result->resdata);
        }
    }

    public function test_an_empty_event_stream_is_an_empty_text_and_a_204_has_none(): void
    {
        $result = $this->events_ran('load', 200, self::EVENTS, '')->result;
        $this->assertSame([true, ['$body' => '']], [$result->ok, $result->resdata]);
        $result = $this->events_ran('load', 204, self::EVENTS, '')->result;
        $this->assertSame([true, null], [$result->ok, $result->resdata]);
    }

    // A server may send plain JSON under this type, which has always given its record.
    public function test_an_event_stream_that_is_one_json_value_is_its_record_not_a_text(): void
    {
        $this->assertSame(['id' => 'e1'],
            $this->events_ran('load', 200, self::EVENTS, '{"item": {"id": "e1"}}')->result->resdata);
    }

    public function test_an_event_stream_for_a_list_another_type_and_a_failed_status_keep_their_errors(): void
    {
        foreach ([['list', 200, self::EVENTS, 'response_content_type'],
            ['load', 200, 'text/html', 'response_content_type'], ['load', 200, 'text/plain', 'response_content_type'],
            ['load', 401, self::EVENTS, 'request_status']] as [$opname, $status, $type, $code]) {
            $result = $this->events_ran($opname, $status, $type, self::EVENTS_TEXT)->result;
            $this->assertSame([false, $code], [$result->ok, self::code($result->err)]);
            $this->assertStringContainsString('body: event: ping', $result->err->getMessage());
        }
    }

    public function test_an_event_stream_is_held_to_limit_buffer(): void
    {
        $options = ['limit' => ['buffer' => 64]];
        $kept = $this->events_ran('load', 200, self::EVENTS, str_repeat('x', 64), $options)->result;
        $this->assertSame(['$body' => str_repeat('x', 64)], $kept->resdata);
        $refused = $this->events_ran('load', 200, self::EVENTS, str_repeat('x', 65), $options)->result;
        $this->assertSame('response_too_large', self::code($refused->err));
    }

    // The server sends one byte past the bound, or a longer length alone, and
    // holds the connection for seconds.
    public function test_an_event_stream_past_limit_buffer_is_refused_before_it_ends(): void
    {
        $long = str_repeat('x', 65);
        $packed = (string)gzencode($long);
        foreach ([
            [$long, ''],
            ["41\r\n{$long}\r\n", "Transfer-Encoding: chunked\r\n"],
            ['', "Content-Length: 65\r\n"],
            [$packed, "Content-Encoding: gzip\r\nContent-Length: " . (1 + strlen($packed)) . "\r\n"],
        ] as [$sent, $more]) {
            $began = hrtime(true);
            $result = $this->events_ran('load', 200, self::EVENTS, base64_encode($sent),
                ['limit' => ['buffer' => 64]], $more)->result;
            $this->assertSame('response_too_large', self::code($result->err), $more);
            $this->assertLessThan(3e9, hrtime(true) - $began, 'it was read to its end: ' . $more);
        }
    }

    // Each form of an answer's end: its headers, what is sent of its body, and
    // whether that is all of it.
    private static function ends(string $data): array
    {
        $length = strlen($data);
        $packed = (string)gzencode($data);
        $half = substr($data, 0, intdiv($length, 2));
        $chunk = dechex($length) . "\r\n{$data}\r\n";
        $chunked = "Transfer-Encoding: chunked\r\n";
        $gzip = "Content-Encoding: gzip\r\n";
        return [
            'at its length' => ["Content-Length: {$length}\r\n", $data, true],
            'at its last chunk' => [$chunked, "{$chunk}0\r\n\r\n", true],
            'with its gzip data' => [$gzip, $packed, true],
            'short of its length' => ["Content-Length: {$length}\r\n", $half, false],
            'between two chunks' => [$chunked, $chunk, false],
            'inside a chunk' => [$chunked, substr($chunk, 0, intdiv($length, 2)), false],
            'inside gzip data of a stated length' => [$gzip . 'Content-Length: ' . strlen($packed) . "\r\n",
                substr($packed, 0, 30), false],
        ];
    }

    // A connection that ends in the middle of an answer.
    public function test_an_answer_that_breaks_off_is_an_error(): void
    {
        $lines = str_repeat("data: one\n\n", 40);
        $record = ['id' => 'mock01', 'title' => implode(' ', range(1, 200))];
        $kinds = [
            'a JSON answer' => ['application/json', (string)json_encode($record), ['kind' => 'json'], $record],
            'an event stream' => [self::EVENTS, $lines, ['kind' => 'json'], ['$body' => $lines]],
            'a declared text' => ['text/csv', $lines, ['kind' => 'raw', 'media' => 'text/csv'], ['$body' => $lines]],
        ];
        $still = ['feature' => ['retry' => ['active' => false], 'cache' => ['active' => false]]];
        foreach ($kinds as $kind => [$type, $text, $response, $body]) {
            foreach (self::ends($text) as $form => [$more, $sent, $whole]) {
                [$client, $path] = $this->events_client($still, 200, $type, base64_encode($sent),
                    "Connection: close\r\n{$more}");
                $utility = $client->get_utility();
                // Only an SDK with an operation that answers a text carries its reader.
                if ('raw' === $response['kind'] && !isset($utility->codec['raw'])) {
                    continue;
                }
                $ctx = ($utility->make_context)(['opname' => 'load', 'client' => $client, 'utility' => $utility],
                    $client->get_root_ctx());
                $ctx->point = ['response' => $response];
                $ctx->spec = new ProjectNameSpec(['base' => self::$events_base, 'path' => $path, 'method' => 'GET',
                    'headers' => [], 'step' => 's']);
                ($utility->make_request)($ctx);
                ($utility->make_response)($ctx);
                $result = $ctx->result;
                $said = "{$kind} that ends {$form}";
                $this->assertSame([$whole, $whole], [$result->ok, null === $result->err], $said);
                if ($whole) {
                    $this->assertSame($body, $result->body, $said);
                    continue;
                }
                $res = $client->direct(['path' => $path]);
                $this->assertSame([false, false], [$res['ok'], null === $res['err']], $said);
            }
        }
    }

    // A server hears the method a call asks for, and a HEAD's answer states a length but has no body.
    public function test_a_direct_request_goes_out_under_its_own_method(): void
    {
        $methods = ['HEAD', 'OPTIONS', 'PURGE'];
        $options = ['allow' => ['method' => $methods],
            'feature' => ['retry' => ['active' => false], 'cache' => ['active' => false]]];
        foreach ($methods as $method) {
            [$client, $path] = $this->events_client($options, 200, 'application/json',
                base64_encode('HEAD' === $method ? '' : '{"id":"e1"}'), "Connection: close\r\nContent-Length: 11\r\n");
            $res = $client->direct(['path' => $path, 'method' => $method]);
            $this->assertSame([true, 200, $method, 'HEAD' === $method ? null : ['id' => 'e1']],
                [$res['ok'], $res['status'] ?? null, $res['headers']['x-asked'] ?? null, $res['data'] ?? null]);
        }
        $res = $client->direct(['path' => 'a', 'method' => 'TRACE']);
        $this->assertSame([false, 'spec_method_allow'], [$res['ok'], $res['err']->sdk_code]);
        $this->assertStringContainsString('"HEAD,OPTIONS,PURGE"', $res['err']->getMessage());
    }

    // A text whose body throws in the middle, as a supplied transport's may.
    public function test_a_text_whose_read_fails_is_a_failed_read_or_a_cancelled_call(): void
    {
        foreach (['response_body_read' => false, 'request_aborted' => true] as $code => $cancel) {
            $cancelled = false;
            $cut = new \RuntimeException('the connection is gone');
            $body = (function () use ($cut, $cancel, &$cancelled) {
                yield 'data: ';
                $cancelled = $cancel;
                throw $cut;
            })();
            $ctx = self::ctx(['ctrl' => new ProjectNameControl(['signal' => function () use (&$cancelled) {
                return $cancelled;
            }])]);
            $err = ProjectNameResultBody::readText($ctx,
                new ProjectNameResponse(['status' => 200, 'headers' => [], 'body' => $body]));
            $this->assertSame([$code, $cancel ? null : $cut], [self::code($err), $err->cause]);
        }
    }

    // The stream wrapper, which sends a request where PHP has no cURL, does not
    // say that a body was cut short: the transport finds out by itself.
    public function test_an_answer_that_breaks_off_is_an_error_without_curl(): void
    {
        $asked = $wanted = [];
        $text = (string)json_encode(['id' => implode(' ', range(1, 200))]);
        $ends = self::ends($text) +
            ['inside gzip data' => ["Content-Encoding: gzip\r\n", substr((string)gzencode($text), 0, 90), false]];
        foreach ($ends as $form => [$more, $sent, $whole]) {
            [, $asked[$form]] = $this->events_client([], 200, 'application/json', base64_encode($sent),
                "Connection: close\r\n{$more}");
            $wanted[$form] = $whole ? true : ('inside gzip data' === $form ? 'response body is not valid gzip data' :
                'response body ended before it was complete');
        }
        $code = 'require ' . var_export(realpath(__DIR__ . '/../projectname_sdk.php'), true) . ';'
            . ' $client = new ProjectNameSDK(' . var_export(Runner::atPath(['base' => self::$events_base,
                'auth' => ['active' => false], 'feature' => ['retry' => ['active' => false]]]), true) . ');'
            . ' foreach (' . var_export($asked, true) . ' as $form => $path) {'
            . ' $res = $client->direct(["path" => $path]);'
            . ' $ran[$form] = $res["ok"] ? isset($res["data"]["id"]) : (string)$res["err"]; }'
            . ' echo json_encode(["curl" => function_exists("curl_init"), "ran" => $ran]);';
        $proc = proc_open([PHP_BINARY, '-d', 'disable_functions=curl_init', '-r', $code], [1 => ['pipe', 'w']], $pipes);
        $told = json_decode((string)stream_get_contents($pipes[1]), true);
        proc_close($proc);
        $this->assertFalse($told['curl'] ?? null);
        $this->assertSame($wanted, $told['ran'] ?? null);
    }

    public function test_a_cleaned_copy_masks_a_secret_in_an_event_stream_and_calls_it_no_file(): void
    {
        $secret = 'PIPELINE-STREAM-a1b2c3d4e5f6';
        $ctx = $this->events_ran('load', 200, self::EVENTS, "data: {$secret}\n\n",
            ['clean' => ['values' => [$secret], 'mask' => '[redacted]']]);
        $this->assertSame(['$body' => "data: [redacted]\n\n"], ($ctx->utility->clean)($ctx, $ctx->result->body));
    }

    public function test_direct_answers_an_event_streams_text_as_the_data(): void
    {
        $direct = function (int $status, string $type, string $text): array {
            [$client, $path] = $this->events_client([], $status, $type, $text);
            return $client->direct(['method' => 'POST', 'path' => $path, 'body' => ['stream' => true]]);
        };
        foreach ([self::EVENTS_TEXT, ''] as $text) {
            $res = $direct(200, self::EVENTS . '; charset=utf-8', $text);
            $this->assertSame([true, $text, $text, null], [$res['ok'], $res['data'], $res['text'], $res['err'] ?? null]);
        }
        $this->assertSame(['id' => 'e1'], $direct(200, self::EVENTS, '{"id": "e1"}')['data']);
        foreach ([[200, 'text/html', 'response_content_type'], [401, self::EVENTS, 'request_status']]
            as [$status, $type, $code]) {
            $res = $direct($status, $type, self::EVENTS_TEXT);
            $this->assertSame([false, $code, $status], [$res['ok'], self::code($res['err']), $res['err']->status]);
        }
    }

    public function test_a_failed_graphql_request_gives_the_code_of_the_kind_its_server_names(): void
    {
        foreach ([
            [['type' => 'NOT_FOUND', 'message' => 'No such thing'], 'request_notfound', true],
            [['extensions' => ['code' => 'THROTTLED'], 'message' => 'Too fast'], 'request_ratelimit', false],
            [['message' => 'No kind'], 'request_graphql', false],
        ] as [$first, $code, $missing]) {
            $answer = ['data' => null, 'errors' => [$first]];
            $client = new ProjectNameSDK(Runner::atPath(['base' => 'http://h', 'auth' => ['active' => false],
                'system' => ['fetch' => fn (string $_url, array $_init): array => [['status' => 200,
                    'statusText' => 'OK', 'headers' => ['content-type' => 'application/json'],
                    'body' => (string)json_encode($answer), 'json' => fn (): array => $answer], null]]]));
            $res = $client->graphql('query { a }');
            $err = $res['err'];
            $this->assertSame([false, $code, 200, $missing, 'ProjectNameSDK: graphql: ' . $first['message']],
                [$res['ok'], self::code($err), $err->status, $err->notFound(), $err->getMessage()]);
        }
    }
}
