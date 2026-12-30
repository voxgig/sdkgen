<?php
declare(strict_types=1);

// ProjectName SDK

require_once __DIR__ . '/utility/struct/Struct.php';
require_once __DIR__ . '/core/UtilityType.php';
require_once __DIR__ . '/core/Spec.php';
require_once __DIR__ . '/core/Helpers.php';

// Load utility registration
require_once __DIR__ . '/utility/Register.php';
require_once __DIR__ . '/utility/Option.php';
require_once __DIR__ . '/utility/Binary.php';
require_once __DIR__ . '/utility/Origin.php';
require_once __DIR__ . '/utility/Plain.php';

// Load config and features
require_once __DIR__ . '/config.php';
require_once __DIR__ . '/feature/BaseFeature.php';
require_once __DIR__ . '/features.php';

use Voxgig\Struct\Struct;

// An earlier SDK declared its typed models at the top level, and its struct library in a
// namespace every SDK shared. Those names still answer where nothing else in the program does.
spl_autoload_register(static function (string $name): void {
    $bare = str_starts_with($name, 'Voxgig\\Struct\\') ? substr($name, 7) : $name;
    if ($bare === $name && str_contains($name, '\\')) {
        return;
    }
    if (class_exists('ProjectNameSDK\\' . $bare) && !class_exists($name, false)) {
        class_alias('ProjectNameSDK\\' . $bare, $name);
    }
});

// Features record diagnostic state on the client as dynamic properties
// (_retry, _cache, _metrics, ...); allow them explicitly (PHP 8.2+
// deprecates implicit dynamic properties).
#[\AllowDynamicProperties]
class ProjectNameSDK implements \JsonSerializable
{
    public string $mode;
    public array $features;

    // The options as construction validated them, read-only. The client reads
    // each one once, at construction, from a map of its own, so build another
    // client for other options.
    public readonly array $options;

    private $_utility;

    // The active binary feature, set by its init; null without it.
    public mixed $_binary = null;
    private ?ProjectNameBinaryMaker $_binaryMaker = null;
    private $_rootctx;
    private array $_options = [];

    public function __construct(array $options = [])
    {
        $this->mode = "live";
        $this->features = [];

        $utility = new ProjectNameUtility();
        $this->_utility = $utility;

        $config = ProjectNameConfig::shared_config();

        $this->_rootctx = ($utility->make_context)([
            "client" => $this,
            "utility" => $utility,
            "config" => $config,
            "options" => $options ?? [],
            "shared" => [],
        ], null);

        $this->_options = ($utility->make_options)($this->_rootctx);
        $this->options = $this->_options;
        $rootctx = $this->_rootctx;

        if (true === ProjectNameOption::featureOption($rootctx, "test", "active")) {
            $this->mode = "test";
        }

        $this->_rootctx->options = $this->_options;

        // Add features in the resolved order (make_options puts an explicit
        // list order first, else defaults to test-first). Ordering matters: the
        // `test` feature installs the base mock transport and the features
        // whose model declares `transport: 'wrap'` wrap whatever is
        // current, so `test` must be added before them to sit at the base.
        $extend = ProjectNameOption::option($rootctx, ProjectNameOption::entry("extend"));
        $extend_val = is_array($extend) ? $extend : [];

        $featureorder = ProjectNameOption::option($rootctx, ProjectNameOption::derived("featureorder"));
        $placed = [];
        foreach (is_array($featureorder) ? $featureorder : [] as $fname) {
            if (true === ProjectNameOption::featureOption($rootctx, (string)$fname, "active")) {
                // An active name with no generated feature class is legal when
                // an extend-supplied instance carries that name (station's
                // adopt path): the instance takes the slot the order gives it.
                if (!ProjectNameFeatures::has_feature($fname)) {
                    foreach ($extend_val as $ef) {
                        if (is_object($ef) && method_exists($ef, 'get_name')
                            && $fname === $ef->get_name()) {
                            $placed[] = $ef;
                            ($utility->feature_add)($this->_rootctx, $ef);
                            continue 2;
                        }
                    }
                }
                ($utility->feature_add)($this->_rootctx, ProjectNameFeatures::make_feature($fname));
            }
        }

        // An extend feature is active by its option, else by its own flag.
        foreach ($extend_val as $f) {
            if (!is_object($f) || !method_exists($f, 'get_name') || in_array($f, $placed, true)) {
                continue;
            }
            $fa = ProjectNameOption::featureOption($rootctx, $f->get_name(), "active");
            $own = method_exists($f, 'get_active') ? $f->get_active() : ($f->active ?? null);
            if (true === $fa || (null === $fa && true === $own)) {
                ($utility->feature_add)($this->_rootctx, $f);
            }
        }

        // Base features init first, then the check of a bare request wraps
        // their transport, then signers, wherever they sit in the order, then
        // the rest.
        $role = fn ($f) => method_exists($f, 'get_name')
            ? Struct::getpath($config, ['feature', $f->get_name(), 'transport']) : null;
        $signers = array_values(array_filter($this->features, fn ($f) => 'sign' === $role($f)));
        $rest = array_values(array_filter($this->features, fn ($f) => 'sign' !== $role($f)));
        $at = 0;
        foreach ($rest as $i => $f) {
            if ('base' === $role($f)) {
                $at = $i + 1;
            }
        }
        foreach (array_slice($rest, 0, $at) as $f) {
            ($utility->feature_init)($this->_rootctx, $f);
        }
        $utility->fetcher = ProjectNameOrigin::bareGuard($utility->fetcher);
        foreach (array_merge($signers, array_slice($rest, $at)) as $f) {
            ($utility->feature_init)($this->_rootctx, $f);
        }

        ($utility->feature_hook)($this->_rootctx, "PostConstruct");
    }

    // The options hold the credential, so the default print and json form
    // name the client and nothing more; $client->options is the way to read
    // them back.
    public function jsonSerialize(): array
    {
        return ['name' => 'ProjectName'];
    }

    public function __debugInfo(): array
    {
        return $this->jsonSerialize();
    }

    public function get_utility()
    {
        return ProjectNameUtility::copy($this->_utility);
    }

    public function get_root_ctx()
    {
        return $this->_rootctx;
    }

    // Builds the file sources a binary field or a raw body takes.
    public function binary(): ProjectNameBinaryMaker
    {
        return $this->_binaryMaker ??= new ProjectNameBinaryMaker($this);
    }

    public function prepare(array $fetchargs = []): mixed
    {
        return $this->_prepared(ProjectNamePlain::directArgs($fetchargs));
    }

    private function _prepared(array|\InvalidArgumentException $fetchargs): mixed
    {
        $utility = $this->_utility;
        $refused = is_array($fetchargs) ? null : $fetchargs->getMessage();
        $fetchargs = is_array($fetchargs) ? $fetchargs : [];

        $ctx = ($utility->make_context)([
            "opname" => "prepare",
            "ctrl" => ProjectNamePrepareHeaders::directCtrl($fetchargs),
        ], $this->_rootctx);
        if (null !== $refused) {
            return ($utility->make_error)($ctx, $ctx->make_error("request_args_invalid", $refused));
        }
        $path = $fetchargs["path"];
        $ctx->out["direct"] = ["query" => $fetchargs["query"], "path" => $path];

        $method_val = strtoupper($fetchargs["method"]);
        if (!ProjectNameOption::allows(
            ProjectNameOption::option($ctx, ProjectNameOption::derived("allowmethod")), $method_val)) {
            $allow_method = ProjectNameOption::option($ctx, ProjectNameOption::entry("allow.method"));
            return ($utility->make_error)($ctx, $ctx->make_error("spec_method_allow",
                "Method \"" . $method_val . "\" not allowed by SDK option " .
                ProjectNameOption::path("allow.method") . " value: \"" .
                ProjectNameOption::listed($allow_method) . "\""));
        }
        $params = ProjectNameParam::directParams($ctx, $path, $fetchargs["params"]);
        $query = $fetchargs["query"] ?? [];
        $headers = ($utility->prepare_headers)($ctx);

        $base = ProjectNameOption::option($ctx, ProjectNameOption::entry("base")) ?? "";
        $base = is_string($base) ? $base : "";
        $prefix = ProjectNameOption::option($ctx, ProjectNameOption::entry("path.prefix")) ?? "";
        $prefix = is_string($prefix) ? $prefix : "";
        $suffix = ProjectNameOption::option($ctx, ProjectNameOption::entry("path.suffix")) ?? "";
        $suffix = is_string($suffix) ? $suffix : "";

        $ctx->spec = new ProjectNameSpec([
            "base" => $base, "prefix" => $prefix, "suffix" => $suffix,
            "path" => $path, "method" => $method_val,
            "params" => $params, "query" => $query, "headers" => $headers,
            "body" => $fetchargs["body"] ?? null,
            "step" => "start",
        ]);

        // A raw request has no point to declare its response type, so it asks
        // for the JSON it reads: an API that negotiates on Accept otherwise
        // answers in its own default format. A caller's own accept wins.
        $has_accept = false;
        foreach (array_keys($ctx->spec->headers) as $k) {
            if (strtolower((string)$k) === 'accept') {
                $has_accept = true;
                break;
            }
        }
        if (!$has_accept) {
            $ctx->spec->headers['accept'] = 'application/json';
        }

        [$_, $err] = ($utility->prepare_auth)($ctx);
        if ($err) {
            return ($utility->make_error)($ctx, $err);
        }

        [$fetchdef, $fd_err] = ($utility->make_fetch_def)($ctx);
        if ($fd_err) {
            return ($utility->make_error)($ctx, $fd_err);
        }
        return $fetchdef;
    }

    // Raw endpoint access is operator-controllable, like every entity op.
    // Blocking it means denying BOTH the 'direct' and 'graphql' tokens,
    // since either one reaches the same endpoint.
    public function direct(array $fetchargs = []): mixed
    {
        if (!$this->op_allowed("direct")) {
            return $this->op_denied("direct");
        }

        return $this->raw_request($fetchargs);
    }

    // Is this raw-access op permitted by the SDK's allow.op option?
    private function op_allowed(string $op): bool
    {
        return ProjectNameOption::allows(
            ProjectNameOption::option($this->_rootctx, ProjectNameOption::derived("allowop")), $op);
    }

    private function op_denied(string $op): array
    {
        $allow_op = ProjectNameOption::option($this->_rootctx, ProjectNameOption::entry("allow.op"));
        return [
            "ok" => false,
            "err" => new ProjectNameError($op . "_allow",
                "ProjectNameSDK: " . $op . ": operation not allowed by" .
                " SDK option " . ProjectNameOption::path("allow.op") . " value: \"" .
                ProjectNameOption::listed($allow_op) . "\""),
        ];
    }

    // Ungated request path shared by direct and graphql, each of which
    // checks its own allow.op token first. Private, rather than a flag on
    // fetchargs: a caller-supplied marker would let anyone opt straight back
    // out of the gate by passing it.
    private function raw_request(array $fetchargs = []): mixed
    {
        $utility = $this->_utility;

        // direct() is the raw-HTTP escape hatch: it never throws, it returns
        // an {ok, err, ...} dict. prepare() raises on error, whatever the
        // control says of throwing, so catch it and surface the failure through
        // the dict instead. It reads the arguments again, and a generator among
        // them can be read once.
        try {
            $args = ProjectNamePlain::directArgs($fetchargs);
            if (is_array($args)) {
                $ctrl = ProjectNameHelpers::to_map($args["ctrl"] ?? null) ?? [];
                $fetchdef = $this->prepare(["ctrl" => ["throw" => true] + $ctrl] + $args);
            } else {
                $fetchdef = $this->_prepared($args);
            }
        } catch (\Throwable $err) {
            return ["ok" => false, "err" => $err];
        }

        $ctx = ($utility->make_context)([
            "opname" => "direct",
            "ctrl" => ProjectNamePrepareHeaders::directCtrl($args),
        ], $this->_rootctx);
        $ctx->out["direct"] = ["query" => $args["query"], "path" => $args["path"]];

        $url = $fetchdef["url"] ?? "";
        [$fetched, $fetch_err] = ($utility->fetcher)($ctx, $url, $fetchdef);

        if ($fetch_err) {
            ProjectNameTransfer::cancelBody($fetched);
            return ["ok" => false, "err" => ($utility->clean)($ctx, $fetch_err)];
        }

        if ($fetched === null) {
            return [
                "ok" => false,
                "err" => $ctx->make_error("direct_no_response", "response: undefined"),
            ];
        }

        if (is_array($fetched)) {
            $status = ProjectNameHelpers::to_int(Struct::getprop($fetched, "status"));
            $headers = Struct::getprop($fetched, "headers") ?? [];

            // No-body responses (204, 304) and explicit zero content-length
            // must skip JSON parsing — calling json() on an empty body errors.
            $content_length = is_array($headers) ? ($headers["content-length"] ?? null) : null;
            $no_body = $status === 204 || $status === 304 || (string)$content_length === "0";
            $events = ProjectNameMedia::isEventStream($status, $headers);

            $json_data = null;
            $raised = null;
            $body_err = null;
            $jf = Struct::getprop($fetched, "json");
            $reads = !$no_body && is_callable($jf) && ProjectNameMedia::hasBody($fetched);
            if (!$no_body) {
                if ($reads) {
                    try {
                        $json_data = $jf();
                    } catch (\Exception $e) {
                        $raised = $e;
                    }
                }
                $body = Struct::getprop($fetched, "body");
                if ((null !== $raised || true === Struct::getprop($fetched, "unreadable")) &&
                    !($events && is_string($body))) {
                    $failed = ($status >= 200 && $status < 300) ? null : $ctx->make_error(
                        "request_status",
                        "request: {$status}: " . (string)Struct::getprop($fetched, "statusText"));
                    $sent = $fetchdef["headers"] ?? [];
                    if (ProjectNameFetcher::usesDefault($ctx)) {
                        $sent = ProjectNameFetcher::sentHeaders($sent);
                    }
                    $body_err = null === $raised
                        ? ProjectNameResultBody::unreadable($ctx, $status, $headers, $body, $sent, $failed)
                        : ProjectNameResultBody::bodyError($ctx, $status, $headers, $sent, $failed, $raised);
                }
            }
            // An answer whose body direct() does not read is let go.
            if (!$reads) {
                ProjectNameTransfer::cancelBody($fetched);
            }

            $out = [
                "ok" => null === $body_err && $status >= 200 && $status < 300,
                "status" => $status,
                "headers" => Struct::getprop($fetched, "headers"),
                "data" => $json_data,
            ];
            // Bytes are not text: decoding them would invent characters.
            $text = $no_body ? "" : Struct::getprop($fetched, "body");
            if (is_string($text) && !ProjectNameMedia::isBinaryResponse(null,
                ProjectNameMedia::headerValue($headers, "content-type"))) {
                $out["text"] = $text;
                if ($events && null === $json_data) {
                    $out["data"] = ProjectNameResultBody::bodyText($text);
                }
            }
            if (null !== $body_err) {
                $body_err->status = $status;
                $out["err"] = ($utility->clean)($ctx, $body_err);
            }
            return $out;
        }

        return [
            "ok" => false,
            "err" => $ctx->make_error("direct_invalid", "invalid response type"),
        ];
    }

    // Raw GraphQL access: the pressure valve that makes the generated
    // surface's deliberate omissions (per-call selection sets, typed filter
    // builders, batching, subscriptions) livable — the whole schema stays
    // reachable.
    //
    // Thin wrapper over the same prepare/fetch path direct uses, with the
    // one thing raw direct cannot do for GraphQL: a GraphQL failure rides
    // HTTP 200 as a top-level `errors` array, so status alone would report
    // a failed query as ok.
    //
    // NOTE: like direct, this bypasses the feature pipeline: no feature
    // hook runs on this path.
    public function graphql(string $query, ?array $variables = null, ?array $ctrl = null): mixed
    {
        if (!$this->op_allowed("graphql")) {
            return $this->op_denied("graphql");
        }

        $res = $this->raw_request([
            "method" => "POST",
            "headers" => ["content-type" => "application/json"],
            "body" => ProjectNameGraphql::objects(null, ["query" => $query, "variables" => $variables ?? []]),
            "ctrl" => $ctrl ?? [],
        ]);

        if (!is_array($res)) {
            return $res;
        }

        // Errors are read BEFORE any status check: a GraphQL parse or
        // validation failure comes back as HTTP 400 carrying the standard
        // { errors: [...] } body, and the raw path represents a non-2xx as
        // ok:false with no err — so returning early on status would discard
        // the server's own diagnostics, which are the only useful part of
        // that response.
        $errors = Struct::getpath($res, "data.errors");

        if (is_array($errors) && 0 < count($errors)) {
            $first = Struct::getprop($errors, 0);
            $msg = Struct::getprop($first, "message");
            if (!is_string($msg) || "" === $msg) {
                $msg = "graphql error";
            }
            $err = $this->_rootctx->make_error(ProjectNameGraphql::errorCode($first),
                "ProjectNameSDK: graphql: " . $msg);
            $err->status = $res["status"];
            $res["ok"] = false;
            $res["err"] = ($this->_utility->clean)($this->_rootctx, $err);
            $res["graphql"] = $errors;
        }

        return $res;
    }

    // <[SLOT]>

    public static function test(?array $testopts = null, ?array $sdkopts = null): self
    {
        $sdkopts = self::_copy($sdkopts ?? []);
        $sdkopts = is_array($sdkopts) ? $sdkopts : [];

        $testopts = self::_copy($testopts ?? []);
        $testopts = is_array($testopts) ? $testopts : [];
        $testopts["active"] = true;

        self::_place($sdkopts, ProjectNameOption::path("feature") . ".test", []);
        foreach ($testopts as $key => $val) {
            self::_place($sdkopts, ProjectNameOption::featurePath("test", (string)$key), $val);
        }

        $sdk = new ProjectNameSDK($sdkopts);
        $sdk->mode = "test";
        return $sdk;
    }

    // Copies maps and lists and keeps any other object, as ts's struct clone
    // does: php's Struct::clone makes a map of an object, so a feature given
    // in extend would be lost.
    private static function _copy(mixed $val): mixed
    {
        if (is_array($val)) {
            return array_map([self::class, '_copy'], $val);
        }
        if ($val instanceof \stdClass) {
            return (object)array_map([self::class, '_copy'], get_object_vars($val));
        }
        return $val;
    }

    // Sets a value at a path, making the maps on the way.
    private static function _place(array &$node, string $path, mixed $value): void
    {
        $keys = explode(".", $path);
        $last = array_pop($keys);
        $at = &$node;
        foreach ($keys as $key) {
            if (!is_array($at[$key] ?? null)) {
                $at[$key] = [];
            }
            $at = &$at[$key];
        }
        $at[$last] = $value;
    }
}
