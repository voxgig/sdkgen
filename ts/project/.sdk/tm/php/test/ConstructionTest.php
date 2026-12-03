<?php
declare(strict_types=1);

// ProjectName SDK construction test
//
// make_options over a config that declares a credential, its servers and its
// features: a client without the credential is refused unless exempt, a server
// is chosen by name, and only a generated feature can be switched on.

require_once __DIR__ . '/../projectname_sdk.php';

use PHPUnit\Framework\TestCase;

class ConstructionTest extends TestCase
{
    private const CONFIG = [
        'main' => ['name' => 'Probe'],
        'feature' => ['secrets' => [], 'test' => []],
        'options' => [
            'base' => 'https://{region}.api.example.test',
            'server' => ['region' => 'eu'],
        ],
        'servers' => [
            ['name' => 'production', 'url' => 'https://{region}.api.example.test',
                'variables' => ['region' => 'eu']],
            ['name' => 'sandbox', 'url' => 'https://sandbox.example.test'],
        ],
        'credential' => ['apikey', 'secret'],
    ];

    private static function construct(array $options): array
    {
        $client = ProjectNameSDK::test();
        $utility = $client->get_utility();
        $ctx = ($utility->make_context)(['options' => $options, 'config' => self::CONFIG], null);
        $ctx->client = $client;
        $ctx->utility = $utility;
        return ($utility->make_options)($ctx);
    }

    private function refused(array $options, string $code, string ...$words): void
    {
        try {
            self::construct($options);
        } catch (ProjectNameError $err) {
            $this->assertSame($code, $err->sdk_code, $err->getMessage());
            foreach ($words as $word) {
                $this->assertStringContainsString($word, $err->getMessage());
            }
            return;
        }
        $this->fail('expected a ' . $code . ' error for ' . json_encode($options));
    }

    public function test_construction_refuses_a_client_with_no_credential(): void
    {
        $this->refused([], 'auth_required', 'apikey and secret options', "'auth' => null");
        $this->refused(['apikey' => 'k1'], 'auth_required', 'the secret option');
        $this->refused(['apikey' => 'k1', 'secret' => ''], 'auth_required', 'the secret option');
        $this->refused(['feature' => ['secrets' => ['active' => false]]], 'auth_required');
    }

    public function test_construction_exemptions(): void
    {
        foreach ([
            ['apikey' => 'k1', 'secret' => 's1'],
            ['auth' => null],
            ['test' => ['active' => true]],
            ['feature' => ['test' => ['active' => true]]],
            ['feature' => ['secrets' => ['active' => true]]],
        ] as $options) {
            $this->assertIsArray(self::construct($options));
        }
    }

    public function test_construction_names_a_server(): void
    {
        foreach ([
            [['server' => 'sandbox'], 'https://sandbox.example.test'],
            [['server' => 'production'], 'https://eu.api.example.test'],
            [['server' => 'sandbox', 'base' => 'http://localhost:9000'], 'http://localhost:9000'],
            [[], 'https://eu.api.example.test'],
            [['server' => ['region' => 'us']], 'https://us.api.example.test'],
        ] as [$options, $base]) {
            $options['auth'] = null;
            $this->assertSame($base, self::construct($options)['base'], json_encode($options));
        }
        $this->refused(['auth' => null, 'server' => 'prod'], 'server_unknown',
            "'prod'", 'production, sandbox');
        $this->refused(['auth' => null, 'server' => 'prod', 'test' => ['active' => true]],
            'server_unknown');
    }

    public function test_construction_refuses_a_feature_the_sdk_does_not_generate(): void
    {
        $on = ['active' => true];
        $this->refused(['auth' => null, 'feature' => ['nosuch' => $on]], 'feature_unknown',
            "no feature is named 'nosuch'", 'the SDK generates secrets, test');
        $this->refused(['auth' => null, 'feature' => [['name' => 'nosuch', 'active' => true]]],
            'feature_unknown', "'nosuch'");
        $this->refused(['feature' => ['nosuch' => $on, 'secrets' => $on]], 'feature_unknown', "'nosuch'");
        $this->refused(['auth' => null, 'clean' => ['values' => 'nosuch'], 'feature' => ['nosuch' => $on]],
            'feature_unknown', "no feature is named '[redacted]'");
        $this->assertIsArray(self::construct(['auth' => null, 'feature' => ['nosuch' => ['active' => false]]]));
        $this->assertIsArray(self::construct(['auth' => null, 'feature' => ['nosuch' => []]]));
        $carrier = new class {
            public function get_name(): string
            {
                return 'nosuch';
            }
        };
        $this->assertIsArray(self::construct(['auth' => null, 'feature' => ['nosuch' => $on],
            'extend' => [$carrier]]));
    }
}
