<?php
declare(strict_types=1);

// ProjectName SDK utility type

class ProjectNameUtility
{
    public mixed $clean = null;
    public mixed $clean_add = null;
    public mixed $clean_add_call = null;
    public mixed $clean_secret = null;
    public mixed $clean_explain = null;
    public mixed $done = null;
    public mixed $make_error = null;
    public mixed $feature_add = null;
    public mixed $feature_hook = null;
    public mixed $feature_init = null;
    public mixed $fetcher = null;
    public mixed $make_fetch_def = null;
    public mixed $make_context = null;
    public mixed $make_options = null;
    public mixed $make_request = null;
    public mixed $make_response = null;
    public mixed $make_result = null;
    public mixed $make_point = null;
    public mixed $make_spec = null;
    public mixed $make_url = null;
    public mixed $param = null;
    public mixed $prepare_auth = null;
    public mixed $prepare_body = null;
    public mixed $prepare_headers = null;
    public mixed $prepare_method = null;
    public mixed $prepare_params = null;
    public mixed $prepare_path = null;
    public mixed $prepare_query = null;
    public mixed $graphql_body = null;
    public mixed $graphql_errors = null;
    public mixed $result_basic = null;
    public mixed $result_body = null;
    public mixed $result_headers = null;
    public mixed $transform_request = null;
    public mixed $transform_response = null;
    // The body codecs this SDK was generated with; see codec/Index.php.
    public mixed $codec = null;
    public mixed $multipart_boundary = null;
    public array $custom = [];

    private static mixed $registrar = null;

    public static function setRegistrar(callable $r): void
    {
        self::$registrar = $r;
    }

    public function __construct()
    {
        $this->custom = [];
        if (self::$registrar !== null) {
            (self::$registrar)($this);
        }
    }

    public static function copy(ProjectNameUtility $src): ProjectNameUtility
    {
        return clone $src;
    }
}
