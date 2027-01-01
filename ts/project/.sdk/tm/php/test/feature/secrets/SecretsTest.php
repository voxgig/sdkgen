<?php
declare(strict_types=1);

// Behavioural tests for the secrets feature (vendored @voxgig/sekreto) -
// the php port of tm/ts/test/feature/secrets/Secrets.test.ts.
//
// The contract under test: the credential OPTION keeps its exact old meaning
// and always wins, because the feature places it FIRST in the provider
// chain (a provider named 'options') - explicit-beats-lookup falls
// out of sekreto's first-hit rule rather than from special-case logic. With
// the feature inactive nothing changes at all. With it active and the
// option unset, the chain (env, a custom provider, a vault) supplies the
// credential instead.
//
// This file lives in the test `feature/` container on purpose: `target add`
// trims it, along with the feature source and the vendored library, for a
// project whose model does not select `secrets`.
//
// The credential is asserted ON THE WIRE: a live-mode client with a
// recording system.fetch, driven through real entity operations AND through
// `direct()` and `graphql()`. An options-level assertion would pass for a
// port that never consults the value, and the raw paths run NO feature
// hooks - which is exactly why resolution lives at the transport seam.

require_once __DIR__ . '/../../../projectname_sdk.php';
require_once __DIR__ . '/../../Runner.php';

use PHPUnit\Framework\TestCase;

// PLACEHOLDER-PREFIXED, all three classes in this file. A generated PHP SDK
// uses no namespaces and composer classmaps both `types/` and `test/`, so a
// bare `SecretsWire` here is a name an API entity could also claim - and PHP
// answers a redeclaration with a fatal, not a warning (helpers/naming.ts
// PHP_SDK_CLASSES, and test/php-sdk-classes.test.ts). `ProjectName`
// substitutes to this SDK's own name, which no bare entity type can equal.
//
// The recording transport: system.fetch for a LIVE client, scripting one
// status per API call (the last repeating) and a token endpoint for the
// exchange tests.
class ProjectNameSecretsWire
{
    private static ?string $credin = null;
    private static ?string $credname = null;
    private static ?array $scheme = null;
    private static bool $schemed = false;

    // The scheme these clients use.
    public static function scheme(): ?array
    {
        if (!self::$schemed) {
            $pinned = ProjectNameTestRunner::keyed([]);
            self::$scheme = null === $pinned ? null : ProjectNameTestRunner::schemeOf($pinned);
            self::$schemed = true;
        }
        return self::$scheme;
    }

    // Where the credential travels, as the scheme places it.
    public static function credin(): string
    {
        if (null === self::$credin) {
            $in = self::scheme()['auth']['in'] ?? null;
            self::$credin = is_string($in) && '' !== $in ? $in : 'header';
        }
        return self::$credin;
    }

    // The name the credential travels under: the DEFAULT client's auth.name,
    // a header's lower-cased as prepare_auth sends it. Read from a default
    // client because a test's auth switched off leaves no name to read.
    public static function credname(): string
    {
        if (null === self::$credname) {
            $client = ProjectNameSDK::test(null, ProjectNameTestRunner::keyed([]) ?? []);
            $name = ProjectNameTestRunner::atHome($client->options)['auth']['name'] ?? null;
            self::$credname = !is_string($name) || '' === $name ? 'authorization'
                : ('header' === self::credin() ? strtolower($name) : $name);
        }
        return self::$credname;
    }

    // The credential a request carries where the scheme places it, null where
    // it carries none. A second copy reads as both, joined, so a request
    // still holding the refused one fails.
    public static function placed(?string $url, array $headers): ?string
    {
        $found = [];
        if ('query' === self::credin()) {
            $at = strpos((string)$url, '?');
            foreach (false === $at ? [] : explode('&', substr((string)$url, $at + 1)) as $pair) {
                $kv = explode('=', $pair, 2);
                if (self::credname() === rawurldecode($kv[0])) {
                    $found[] = rawurldecode($kv[1] ?? '');
                }
            }
        } elseif ('cookie' === self::credin()) {
            foreach (explode(';', (string)($headers['cookie'] ?? '')) as $piece) {
                $kv = explode('=', trim($piece), 2);
                if (self::credname() === $kv[0]) {
                    $found[] = $kv[1] ?? '';
                }
            }
        } elseif (array_key_exists(self::credname(), $headers)) {
            $found[] = (string)$headers[self::credname()];
        }
        return [] === $found ? null : implode(', ', $found);
    }

    /** @var array<int,array<string,mixed>> */
    public array $calls = [];
    /** @var array<int,int> */
    public array $apistatus = [200];
    /** @var array<int,string> */
    public array $tokens = ['ACCESS01', 'ACCESS02', 'ACCESS03'];
    public string $tokenpath = 'auth/token';
    public string $respfield = 'access_token';
    // expires_in on each token, when set; past `tokenok` refreshes the token
    // endpoint answers 500.
    public ?int $expires = null;
    public ?int $tokenok = null;
    // What each of its answers holds beside the token.
    public array $answer = [];
    // The token endpoint answers by its text alone, after a byte-order mark.
    public bool $marked = false;

    private int $issued = 0;
    private int $apicalls = 0;

    // The callable the SDK options take as system.fetch.
    public function fetch(): callable
    {
        return function (string $fullurl, array $fetchdef): array {
            return $this->record($fullurl, $fetchdef);
        };
    }

    public function record(string $fullurl, array $fetchdef): array
    {
        $headers = is_array($fetchdef['headers'] ?? null) ? $fetchdef['headers'] : [];
        $auth = self::placed($fullurl, $headers);
        $this->calls[] = [
            'url' => $fullurl,
            'auth' => $auth,
            'has' => null !== $auth,
            'values' => implode("\n", array_map(fn($v) => is_scalar($v) ? (string)$v : '', $headers)),
            'headers' => $headers,
            'body' => $fetchdef['body'] ?? null,
            'redirect' => $fetchdef['redirect'] ?? null,
            'ctype' => $headers['content-type'] ?? null,
            'authz' => $headers['authorization'] ?? null,
        ];

        if ($this->istoken($fullurl)) {
            if (null !== $this->tokenok && $this->tokenok <= $this->issued) {
                return [[
                    'status' => 500, 'statusText' => 'X', 'headers' => [],
                    'json' => function () { return []; },
                ], null];
            }
            $token = $this->tokens[min($this->issued, count($this->tokens) - 1)];
            $this->issued++;
            $payload = [$this->respfield => $token] + $this->answer;
            if (null !== $this->expires) {
                $payload['expires_in'] = $this->expires;
            }
            if ($this->marked) {
                return [['status' => 200, 'headers' => [], 'body' => "\u{FEFF}" . json_encode($payload)], null];
            }
            return [[
                'status' => 200, 'statusText' => 'OK', 'headers' => [],
                'json' => function () use ($payload) { return $payload; },
            ], null];
        }

        $status = $this->apistatus[min($this->apicalls, count($this->apistatus) - 1)];
        $this->apicalls++;
        $payload = ['ok' => $status < 400];
        return [[
            'status' => $status, 'statusText' => 'X', 'headers' => [],
            'json' => function () use ($payload) { return $payload; },
        ], null];
    }

    /** The recorded calls that did NOT go to the token endpoint. */
    public function api(): array
    {
        return array_values(array_filter($this->calls,
            fn(array $c) => !$this->istoken((string)$c['url'])));
    }

    public function token(): array
    {
        return array_values(array_filter($this->calls,
            fn(array $c) => $this->istoken((string)$c['url'])));
    }

    private function istoken(string $url): bool
    {
        return str_ends_with($url, '/' . $this->tokenpath);
    }
}

class ProjectNameSecretsTest extends TestCase
{
    // The env-var base for this SDK, as every other generated env var
    // spells it.
    private const ENVPREFIX = 'PROJECTENV_TEST_SECRETS_';

    /** @var array<int,string> */
    private array $touched = [];

    // Read from the config, never from a probe: an SDK whose config declares no
    // auth places no credential, and these tests assert on the one it places.
    // The auth-off test asserts it places none.
    protected function setUp(): void
    {
        $test = method_exists($this, 'name') ? $this->name() : $this->getName();
        if ('testAuthOffPlacesNoCredentialAndRefreshesNoToken' === $test) {
            return;
        }
        if (!array_key_exists('auth',
            ProjectNameTestRunner::atHome(ProjectNameConfig::shared_config()['options'] ?? []))) {
            $this->markTestSkipped("this SDK's config declares no auth, so it places no credential");
        }
        if (null === ProjectNameTestRunner::keyed([])) {
            $this->markTestSkipped(ProjectNameTestRunner::UNKEYED);
        }
    }

    // Where the API's scheme signs, each client is pinned to one placing a
    // key. The options are where the generator sets them, as the clients take them.
    private static function keyed(array $opts): array
    {
        $found = ProjectNameTestRunner::keyed(ProjectNameTestRunner::atPath($opts));
        return null === $found ? $opts : ProjectNameTestRunner::atHome($found);
    }

    private const OFF = ['active' => false];

    // Options with the feature off, whatever the project's model says.
    private static function inactive(array $sdkopts = []): array
    {
        return ['feature' => ['secrets' => self::OFF]] + $sdkopts;
    }

    // The option the scheme reads its credential from, and the name an env
    // provider finds it under.
    private static function credid(): string
    {
        return ProjectNameTestRunner::slotIds(ProjectNameSecretsWire::scheme())[0] ?? 'apikey';
    }

    private static function credkey(): string
    {
        return strtoupper(str_replace('.', '_', self::credid()));
    }

    // The credential at its option, for the scheme these clients use.
    private static function cred(?string $value, ?string $second = null): array
    {
        return ProjectNameTestRunner::credential($value, $second, ProjectNameSecretsWire::scheme());
    }

    private static function unset_credential(ProjectNameSDK $client): bool
    {
        return in_array(ProjectNameTestRunner::walk($client->options,
            ProjectNameTestRunner::pathOf(self::credid())), [null, ''], true);
    }

    protected function tearDown(): void
    {
        foreach ($this->touched as $name) {
            putenv(self::ENVPREFIX . $name);
        }
        $this->touched = [];
    }

    private function setenv(string $name, string $value): void
    {
        $this->touched[] = $name;
        putenv(self::ENVPREFIX . $name . '=' . $value);
    }

    private function clearenv(string $name): void
    {
        $this->touched[] = $name;
        putenv(self::ENVPREFIX . $name);
    }

    // -----------------------------------------------------------------
    // Support.

    // The value prepare_auth places for a token, in the form the DEFAULT
    // client's auth gives: under Basic the token is the user half of the
    // encoded pair, and a prefix is space-joined. The query and the cookie
    // take the key as it is.
    private function credential(string $token, string $secret = ''): string
    {
        $auth = 'header' === ProjectNameSecretsWire::credin() ? (ProjectNameTestRunner::atHome(
            ProjectNameSDK::test(null, ProjectNameTestRunner::atPath(self::keyed([])))->options)['auth'] ?? []) : [];
        $prefix = is_string($auth['prefix'] ?? null) ? $auth['prefix'] : '';
        $value = 'basic' === (ProjectNameSecretsWire::scheme()['kind'] ?? null)
            ? base64_encode($token . ':' . $secret) : $token;
        return '' === $prefix ? $value : $prefix . ' ' . $value;
    }

    private function assertCredential(mixed $header, string $token, string $secret = ''): void
    {
        $this->assertSame($this->credential($token, $secret), $header,
            'expected the ' . ProjectNameSecretsWire::credin() . ' ' .
            ProjectNameSecretsWire::credname() . ' to carry ' . $token);
    }

    private function credentialOf(array $fetchdef): ?string
    {
        return ProjectNameSecretsWire::placed($fetchdef['url'] ?? null,
            is_array($fetchdef['headers'] ?? null) ? $fetchdef['headers'] : []);
    }

    private function secretsFeatureOf($client): ?ProjectNameSecretsFeature
    {
        foreach ($client->features as $f) {
            if ($f instanceof ProjectNameSecretsFeature) {
                return $f;
            }
        }
        return null;
    }

    // Construct the client and ADOPT the feature via `extend` ONLY when the
    // generated config did not already install it - when this SDK was
    // generated with `secrets` model-active, the ordinary factory path
    // builds the instance, and adding a second via extend would DOUBLE the
    // feature: two transport wraps, two resolutions, and a token refresh
    // the assertions cannot account for. (go's withSecrets, py's
    // _has_feature and rb's with_secrets guard the same way.)
    private function withSecrets(callable $build)
    {
        $client = $build(false);
        if ($this->secretsFeatureOf($client) === null) {
            $client = $build(true);
        }
        return $client;
    }

    /** @return array<string,mixed> */
    private function secretsOpts(array $extra = []): array
    {
        $fopts = array_merge([
            'active' => true,
            'providers' => [['kind' => 'env', 'prefix' => self::ENVPREFIX]],
        ], $extra);
        return ['secrets' => $fopts];
    }

    // A LIVE client carrying the secrets feature, wired to the recorder.
    private function secretsClient(ProjectNameSecretsWire $wire, array $sdkopts = [])
    {
        $opts = array_merge([
            'base' => 'http://secrets.test/api',
            'system' => ['fetch' => $wire->fetch()],
        ], $sdkopts);

        return $this->withSecrets(function (bool $adopt) use ($opts) {
            if ($adopt) {
                $opts['extend'] = [new ProjectNameSecretsFeature()];
            }
            return ProjectNameTestRunner::extendedClient(self::keyed($opts));
        });
    }

    // A custom provider, as php's option pipeline can carry one: an ARRAY
    // OF CALLABLES. `Struct::clone` flattens a class instance to a stdClass
    // (its methods lost) but leaves closures alone, so this is the shape a
    // provider written in code must take - the exact parallel of the ts
    // object literal, and py's `_LiveProvider` contract.
    private function customProvider(callable $lookup, ?callable $describe = null): array
    {
        $spec = ['lookup' => $lookup];
        if ($describe !== null) {
            $spec['describe'] = $describe;
        }
        return $spec;
    }

    // Perform real entity operations until `stop` reports the observable
    // state the test is waiting for. The calls are read off the SDK's config:
    // this file is a TEMPLATE and no project's entity names are known here.
    // Each op's own outcome is irrelevant (no seeded data, a scripted
    // response); an op may fail before it reaches the transport, which is why
    // several may need driving.
    private function driveUntil($client, string $what, callable $stop, ?callable $onError = null): void
    {
        $calls = ProjectNameTestRunner::calls($client);
        if ([] === $calls) {
            $this->markTestSkipped(ProjectNameTestRunner::UNCALLED);
        }
        foreach ($calls as $call) {
            try {
                $call();
            } catch (\Throwable $e) {
                // The op's own failure is not the assertion unless observed.
                if ($onError !== null) {
                    $onError($e);
                }
            }
            if ($stop()) {
                return;
            }
        }
        $this->fail('no entity operation ' . $what . ' - nothing to assert on');
    }

    // Capture a refusal from an operation this API actually defines.
    private function entityError($client): ProjectNameError
    {
        $caught = null;
        $this->driveUntil($client, 'returned an SDK error',
            function () use (&$caught) { return $caught !== null; },
            function (\Throwable $error) use (&$caught) {
                // A call whose route it cannot fill is refused before the
                // chain is consulted, so it is not the refusal under test.
                if ($error instanceof ProjectNameError &&
                    !in_array($error->sdk_code, ['url_param_missing', 'point_no_match', 'point_action_required'], true)) {
                    $caught = $error;
                }
            });
        return $caught;
    }

    // Drive ops until one request reached the recorder.
    private function driveOp($client, ProjectNameSecretsWire $wire): void
    {
        $before = count($wire->api());
        $this->driveUntil($client, 'reached the transport',
            fn() => $before < count($wire->api()));
    }

    // -----------------------------------------------------------------
    // The feature-inactive baseline: bit-identical behaviour.

    public function testInactiveApikeyOptionBehavesExactlyAsBefore(): void
    {
        $client = ProjectNameSDK::test(null,
            ProjectNameTestRunner::atPath(self::keyed(self::inactive(self::cred('OPTKEY01')))));
        $fetchdef = $client->prepare(['path' => '/']);
        $this->assertCredential($this->credentialOf($fetchdef), 'OPTKEY01');

        $this->assertNull($this->secretsFeatureOf($client),
            'the feature is switched off: it must not be installed');
    }

    public function testInactiveNoApikeyMeansNoCredentialHeader(): void
    {
        $client = ProjectNameSDK::test(null, ProjectNameTestRunner::atPath(self::keyed(self::inactive())));
        $fetchdef = $client->prepare(['path' => '/']);
        $this->assertNull($this->credentialOf($fetchdef));
    }

    // -----------------------------------------------------------------
    // Active: the provider chain, driven through real entity operations.

    public function testApikeyOptionStillWinsOverTheChain(): void
    {
        $this->setenv(self::credkey(), 'ENVKEY01');
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, self::cred('OPTKEY01') + [
            'feature' => $this->secretsOpts(),
        ]);

        $this->driveOp($client, $wire);
        $this->assertCredential($wire->api()[0]['auth'], 'OPTKEY01');

        // The explicit option is a real store, not a special case: a
        // directed read names it like any other.
        $feature = $this->secretsFeatureOf($client);
        $this->assertNotNull($feature, 'the extend seam did not install the feature');
        $this->assertSame('OPTKEY01', $feature->sekreto()->getfrom('options', self::credid()));
    }

    public function testAnOmittedApikeyDefersToTheChainAtTheTransportSeam(): void
    {
        $this->setenv(self::credkey(), 'ENVKEY02');
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, ['feature' => $this->secretsOpts()]);

        // Before any op, nothing has been resolved.
        $this->assertTrue(self::unset_credential($client));

        $this->driveOp($client, $wire);

        // Resolution happens AT THE TRANSPORT - the one seam every wire path
        // crosses - so the credential is ON THE WIRE, not merely resolved.
        $this->assertCredential($wire->api()[0]['auth'], 'ENVKEY02');
        $this->assertSame('ENVKEY02', $this->secretsFeatureOf($client)->credential());

        // FEATURE STATE is the credential's only home. The options map -
        // which `$client->options` hands to any caller, which every concurrent
        // operation reads, and which a debug or audit feature may print -
        // must be exactly as the caller left it: a vault secret has no
        // business there. (go's `cred` field, secrets_feature.go, for the
        // same reason.) The consequence is deliberate and documented: a
        // chain-resolved credential is not visible to `prepare(...)`, which
        // reports the OPTIONS. Publication cannot fix that anyway - nothing
        // is resolved until a request crosses the transport, so the FIRST
        // prepare() is unauthenticated either way, and with a broken chain
        // publication yields a request carrying neither a credential nor an
        // error.
        $this->assertTrue(self::unset_credential($client),
            'the chain credential must never be written into the client options');
    }

    public function testAResolvedKeyIsPlacedAsPrepareAuthPlacesItTheSecretKept(): void
    {
        $this->setenv(self::credkey(), 'ENVKEY04');
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, self::cred(null, 'PASS01') + [
            'feature' => $this->secretsOpts(),
        ]);

        $this->driveOp($client, $wire);
        $this->assertCredential($wire->api()[0]['auth'], 'ENVKEY04', 'PASS01');
    }

    // The same pin where it matters most: auth switched off is the caller saying
    // NO credential may be sent. Nothing goes on the wire - and nothing is
    // parked in the options map either, where it would outlive the request
    // and reach every reader of $client->options.
    public function testTheChainCredentialIsNeverParkedInTheOptionsMap(): void
    {
        $this->setenv(self::credkey(), 'SHOULD_NOT_SEND');
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'auth' => self::OFF,
            'feature' => $this->secretsOpts(),
        ]);

        $this->driveOp($client, $wire);

        $this->assertFalse($wire->api()[0]['has'],
            'auth switched off must suppress the credential, got ' .
            var_export($wire->api()[0]['auth'], true));
        $this->assertTrue(self::unset_credential($client),
            'the suppressed secret was parked in the client options');

        // Nor may it surface through the fetchdef prepare() builds.
        $fetchdef = $client->prepare(['path' => '/']);
        $this->assertNull($this->credentialOf($fetchdef));
    }

    public function testCustomProvidersAreAcceptedVerbatim(): void
    {
        $asked = [];
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [$this->customProvider(
                    function (string $name) use (&$asked) {
                        $asked[] = $name;
                        return self::credid() === $name ? 'CUSTOM01' : null;
                    })],
            ]],
        ]);

        $this->driveOp($client, $wire);
        $this->assertCredential($wire->api()[0]['auth'], 'CUSTOM01');
        $this->assertSame(ProjectNameTestRunner::slotIds(ProjectNameSecretsWire::scheme()), $asked);
    }

    // php cannot carry a provider CLASS INSTANCE through the option
    // pipeline: `Struct::clone` flattens any object to a stdClass and its
    // methods are lost. That must be a loud, directive failure rather than
    // a chain that silently resolves nothing - and, being a failure, it
    // must fail CLOSED.
    public function testAProviderObjectIsRefusedWithAnActionableError(): void
    {
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [new \stdClass()],
            ]],
        ]);

        $res = $client->direct(['path' => '/probe']);
        $this->assertFalse($res['ok'], 'a broken chain must refuse the request');
        $this->assertStringContainsString(
            'A provider OBJECT cannot reach this feature', (string)$res['err']);
        $this->assertCount(0, $wire->calls);
    }

    public function testAMissEverywhereLeavesTheHeaderOff(): void
    {
        $this->clearenv(self::credkey());
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, ['feature' => $this->secretsOpts()]);

        $this->driveOp($client, $wire);
        $this->assertFalse($wire->api()[0]['has'],
            'a chain MISS must fall through to an unauthenticated request, got ' .
            var_export($wire->api()[0]['auth'], true));
    }

    public function testAProviderErrorFailsTheOpAndNothingReachesTheWire(): void
    {
        $asked = false;
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [$this->customProvider(
                    function (string $_name) use (&$asked) {
                        $asked = true;
                        throw new \Voxgig\Sekreto\SekretoError('vault unreachable');
                    })],
            ]],
        ]);

        // A full closure, not an arrow function: `fn()` captures by VALUE at
        // creation, so an arrow function here would keep reading the `false`
        // the flag held before any provider ran, and the drive would give up
        // without ever noticing the chain had been consulted.
        $this->driveUntil($client, 'consulted the chain',
            function () use (&$asked) { return $asked; });

        $this->assertCount(0, $wire->api(),
            'a broken vault must never yield a request');
    }

    // The entity pipeline turns the refusal into a thrown SDK error
    // carrying the feature's own code - never a silent unauthenticated
    // send.
    public function testAProviderErrorThrowsAnSdkErrorOnTheEntityPath(): void
    {
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [$this->customProvider(
                    function (string $_name) {
                        throw new \Voxgig\Sekreto\SekretoError('vault unreachable');
                    })],
            ]],
        ]);

        $caught = $this->entityError($client);

        $this->assertNotNull($caught, 'the entity path must fail closed');
        $this->assertStringContainsString('vault unreachable', $caught->msg);
        $this->assertCount(0, $wire->api());
    }

    // MISS vs ERROR, the invariant the whole feature is worth having for,
    // asserted as a PAIR on the same two-provider chain: a store that does
    // not hold the secret falls through to the next one...
    public function testAMissFallsThroughToTheNextProvider(): void
    {
        $this->setenv(self::credkey(), 'ENVKEY04');
        $asked = false;
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [
                    $this->customProvider(function (string $_name) use (&$asked) {
                        $asked = true;
                        return null;
                    }),
                    ['kind' => 'env', 'prefix' => self::ENVPREFIX],
                ],
            ]],
        ]);

        $this->driveOp($client, $wire);
        $this->assertTrue($asked, 'the first provider was never consulted');
        $this->assertCredential($wire->api()[0]['auth'], 'ENVKEY04');
    }

    // ...while a store that COULD NOT ANSWER fails the operation, even
    // though the very next provider in the chain holds the secret. A broken
    // vault never degrades into an unauthenticated - or a
    // differently-authenticated - request.
    public function testAnErrorFailsTheOpEvenThoughALaterProviderHasTheSecret(): void
    {
        $this->setenv(self::credkey(), 'ENVKEY05');
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [
                    $this->customProvider(function (string $_name) {
                        throw new \Voxgig\Sekreto\SekretoError('vault unreachable');
                    }),
                    ['kind' => 'env', 'prefix' => self::ENVPREFIX],
                ],
            ]],
        ]);

        $res = $client->direct(['path' => '/probe']);
        $this->assertFalse($res['ok'], 'an ERROR must not fall through to the next provider');
        $this->assertSame('secrets_provider', $res['err']->sdk_code);
        $this->assertCount(0, $wire->calls);
    }

    public function testAProviderRecoversAfterATransientFailure(): void
    {
        $calls = 0;
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [$this->customProvider(
                    function (string $name) use (&$calls) {
                        $calls++;
                        if (1 === $calls) {
                            throw new \Voxgig\Sekreto\SekretoError('vault unreachable');
                        }
                        return self::credid() === $name ? 'RECOVERED01' : null;
                    })],
            ]],
        ]);

        // The first op fails closed; a failed resolution is never cached, so
        // the next op asks the chain again and succeeds.
        $this->driveUntil($client, 'consulted the chain',
            function () use (&$calls) { return 0 < $calls; });
        $this->assertCount(0, $wire->api(), 'the first op must not reach the wire');

        $this->driveOp($client, $wire);
        $this->assertCredential($wire->api()[0]['auth'], 'RECOVERED01');
    }

    // With `cache: false`, a provider that answered once and then reports a
    // MISS (a revoked secret) must RETRACT the credential: nothing the
    // feature resolved may keep going out on the wire.
    public function testAnUncachedMissRetractsTheCredential(): void
    {
        $have = true;
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'cache' => false,
                'providers' => [$this->customProvider(
                    function (string $name) use (&$have) {
                        return $have && self::credid() === $name ? 'REVOCABLE01' : null;
                    })],
            ]],
        ]);

        $this->driveOp($client, $wire);
        $this->assertCredential($wire->api()[0]['auth'], 'REVOCABLE01');

        $have = false;

        $this->driveOp($client, $wire);
        $api = $wire->api();
        $last = $api[count($api) - 1];
        $this->assertFalse($last['has'] && '' !== (string)$last['auth'],
            'after the chain reports a miss the retracted credential must not go out; ' .
            'the wire saw ' . var_export($last['auth'], true));
    }

    // A MISS IS NOT A CACHEABLE ANSWER - sekreto's own rule, which this
    // feature used to override from the layer above.
    //
    // DEFAULT caching here, which is the whole point: `cache: true` is
    // about holding a HIT, and caching the settled resolution after a miss
    // meant the chain was never asked again for the life of the client. A
    // secret provisioned after startup (a mounted file, a vault policy
    // granted a minute late) was invisible forever, and the only workaround
    // was giving up hit caching entirely.
    public function testACachedMissIsReasked(): void
    {
        $present = false;
        $calls = 0;
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [$this->customProvider(
                    function (string $name) use (&$present, &$calls) {
                        if (self::credid() !== $name) {
                            return null;
                        }
                        $calls++;
                        return $present ? 'LATEKEY01' : null;
                    })],
            ]],
        ]);

        $this->driveOp($client, $wire);
        $first = $wire->api()[0];
        $this->assertFalse($first['has'] && '' !== (string)$first['auth'],
            'the chain has nothing yet, so no credential should go out');

        $asked = $calls;
        $this->assertGreaterThan(0, $asked);

        // The secret is provisioned while the client is live.
        $present = true;

        $this->driveOp($client, $wire);
        $api = $wire->api();
        $this->assertCredential($api[count($api) - 1]['auth'], 'LATEKEY01');

        $this->assertGreaterThan($asked, $calls,
            'the MISS was cached: a secret that appears later can never be picked up');
    }

    // The other half of the same rule: a HIT is still cached by default, so
    // the fix above must not turn every request into a chain walk.
    public function testACachedHitIsKept(): void
    {
        $calls = 0;
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [$this->customProvider(
                    function (string $name) use (&$calls) {
                        if (self::credid() !== $name) {
                            return null;
                        }
                        $calls++;
                        return 'STABLEKEY01';
                    })],
            ]],
        ]);

        $this->driveOp($client, $wire);
        $this->driveOp($client, $wire);

        $this->assertSame(1, $calls,
            'a hit must be cached under the default cache: true');
    }

    public function testAuthSwitchedOffSuppressesTheCredentialChainOrNoChain(): void
    {
        $this->setenv(self::credkey(), 'ENVKEY03');
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, self::cred('OPTKEY01') + [
            'auth' => self::OFF,
            'feature' => $this->secretsOpts(),
        ]);

        $this->driveOp($client, $wire);

        $this->assertFalse($wire->api()[0]['has'],
            'auth switched off must suppress the credential, got ' .
            var_export($wire->api()[0]['auth'], true));

        // The switch survives option validation.
        $this->assertFalse(ProjectNameTestRunner::walk($client->options,
            ProjectNameTestRunner::pathOf('auth.active')));
    }

    // -----------------------------------------------------------------
    // The RAW paths - direct and graphql - run no feature hooks at all, so
    // for them the transport seam is the ONLY place resolution can happen.

    public function testDirectCarriesTheChainCredentialAndFailsClosed(): void
    {
        $this->setenv(self::credkey(), 'DIRECTKEY01');
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, ['feature' => $this->secretsOpts()]);

        $res = $client->direct(['path' => '/direct-probe']);
        $this->assertTrue($res['ok'], 'direct refused');
        $this->assertCount(1, $wire->api());
        $this->assertCredential($wire->api()[0]['auth'], 'DIRECTKEY01');

        // And fail-closed holds for raw access too: a broken chain refuses
        // the direct call before anything reaches the wire.
        $brokenwire = new ProjectNameSecretsWire();
        $broken = $this->secretsClient($brokenwire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [$this->customProvider(function (string $_name) {
                    throw new \Voxgig\Sekreto\SekretoError('vault unreachable');
                })],
            ]],
        ]);

        $res = $broken->direct(['path' => '/direct-probe']);
        $this->assertFalse($res['ok'], 'a broken chain must refuse the raw path fail-closed');
        $this->assertSame('secrets_provider', $res['err']->sdk_code);
        $this->assertCount(0, $brokenwire->calls,
            'a broken vault must never yield a request on the raw path');
    }

    public function testGraphqlCarriesTheChainCredentialAndFailsClosed(): void
    {
        $this->setenv(self::credkey(), 'GQLKEY01');
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, ['feature' => $this->secretsOpts()]);

        $client->graphql('{ probe }');
        $this->assertCount(1, $wire->api());
        $this->assertCredential($wire->api()[0]['auth'], 'GQLKEY01');

        $brokenwire = new ProjectNameSecretsWire();
        $broken = $this->secretsClient($brokenwire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [$this->customProvider(function (string $_name) {
                    throw new \Voxgig\Sekreto\SekretoError('vault unreachable');
                })],
            ]],
        ]);

        $res = $broken->graphql('{ probe }');
        $this->assertFalse($res['ok'], 'a broken chain must refuse graphql fail-closed');
        $this->assertCount(0, $brokenwire->calls);
    }

    // -----------------------------------------------------------------
    // The access-token exchange.

    public function testAnExchangeAnsweredByItsTextAloneIsReadPastAByteOrderMark(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $wire = new ProjectNameSecretsWire();
        $wire->marked = true;
        $client = $this->secretsClient($wire, [
            'feature' => $this->secretsOpts(['name' => 'refresh_token', 'exchange' => ['active' => true]]),
        ]);

        $client->direct(['path' => '/thing']);

        $this->assertCount(1, $wire->api());
        $this->assertCredential($wire->api()[0]['auth'], 'ACCESS01');
    }

    public function testTheRefreshTokenRefreshesAnAccessTokenAndASpentOneIsRefreshedOnce(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $wire = new ProjectNameSecretsWire();
        // First API call is refused, the retry succeeds.
        $wire->apistatus = [401, 200];

        $client = $this->secretsClient($wire, [
            'feature' => $this->secretsOpts([
                'name' => 'refresh_token',
                'exchange' => ['active' => true],
            ]),
        ]);

        $this->driveOp($client, $wire);

        $this->assertCount(2, $wire->token(),
            'expected the first refresh plus one more');
        $this->assertStringContainsString('REFRESH01', (string)$wire->token()[0]['body']);
        $this->assertSame('manual', $wire->token()[0]['redirect'],
            'the exchange must ask system.fetch to follow no redirect');

        $api = $wire->api();
        $this->assertCount(2, $api, 'expected the request to be retried exactly once');
        $this->assertCredential($api[0]['auth'], 'ACCESS01');
        // The retry must carry the NEW token, not the spent one.
        $this->assertCredential($api[1]['auth'], 'ACCESS02');
    }

    public function testATokenRefreshedOnARefusalIsPlacedAsPrepareAuthPlacesIt(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401, 200];

        $client = $this->secretsClient($wire, self::cred(null, 'PASS01') + [
            'feature' => $this->secretsOpts([
                'name' => 'refresh_token',
                'exchange' => ['active' => true],
            ]),
        ]);

        $this->driveOp($client, $wire);

        $api = $wire->api();
        $this->assertCount(2, $api, 'expected the request to be retried exactly once');
        $this->assertCredential($api[0]['auth'], 'ACCESS01', 'PASS01');
        $this->assertCredential($api[1]['auth'], 'ACCESS02', 'PASS01');
    }

    // Whichever scheme the client chose, and whatever it says of Basic, the
    // re-placed token is what prepare_auth places with it as the credential.
    public function testATokenRefreshedOnARefusalIsRePlacedAsPrepareAuthPlacesItForTheSameOptions(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $where = fn ($s): string => (is_array($s) && is_array($s['auth'] ?? null)
            ? ($s['auth']['in'] ?? null) : null) ?? 'header';
        $schemes = ProjectNameConfig::shared_config()['schemes'] ?? [];
        $auths = [[]];
        foreach ($schemes as $s) {
            if ('' !== ($s['name'] ?? '') && ProjectNameSecretsWire::scheme() != $s
                && in_array($s['kind'] ?? null, ['apikey', 'bearer', 'basic'], true)
                && $where($s) === $where($schemes[0] ?? null)) {
                $auths[] = ['scheme' => $s['name']];
            }
        }
        foreach ($auths as $auth) {
            $chosen = ProjectNameSecretsWire::scheme();
            foreach ($schemes as $s) {
                if (($auth['scheme'] ?? null) === ($s['name'] ?? null)) {
                    $chosen = $s;
                    break;
                }
            }
            $sdkopts = ProjectNameTestRunner::credential(null, 'PASS01', $chosen)
                + ([] === $auth ? [] : ['auth' => $auth]);
            $wire = new ProjectNameSecretsWire();
            $wire->apistatus = [401, 200];
            $this->secretsClient($wire, $sdkopts + ['feature' => $this->secretsOpts([
                'name' => 'refresh_token',
                'exchange' => ['active' => true],
            ])])->direct(['path' => '/thing']);

            $fetchdef = ProjectNameSDK::test(null,
                ProjectNameTestRunner::atPath(self::keyed(
                    ProjectNameTestRunner::credential('ACCESS02', 'PASS01', $chosen) + $sdkopts)))
                ->prepare(['path' => '/']);

            $api = $wire->api();
            $this->assertCount(2, $api, 'expected the request to be retried');
            $this->assertSame($this->credentialOf($fetchdef),
                $api[1]['auth'], 'auth ' . json_encode($auth) . ': the re-placed token differs from prepare_auth\'s');
        }

        print("\nsecrets: re-placed " . count($auths) . ' refreshed token(s) in the ' .
            ProjectNameSecretsWire::credin() . " as prepareAuth places one\n");
    }

    // The refresh grant renews a token past its expires_in before it is sent,
    // as the client grant does, and keeps one still in its life.
    public function testATokenPastItsExpiresInIsRenewedBeforeItIsSent(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $exchange = fn(ProjectNameSecretsWire $wire) => $this->secretsClient($wire, [
            'feature' => $this->secretsOpts([
                'name' => 'refresh_token',
                'exchange' => ['active' => true],
            ]),
        ]);

        $wire = new ProjectNameSecretsWire();
        $wire->expires = 3600;
        $client = $exchange($wire);
        $client->direct(['path' => '/one']);
        $client->direct(['path' => '/two']);
        $this->assertCount(1, $wire->token(), 'a token still in its life was refreshed');

        $wire = new ProjectNameSecretsWire();
        $wire->expires = 1;
        $client = $exchange($wire);
        $client->direct(['path' => '/one']);
        $before = count($wire->token());
        usleep(1100000);
        $client->direct(['path' => '/two']);
        $renewed = count($wire->token()) - $before;
        $this->assertGreaterThan(0, $renewed, 'an expired token went out instead of a new one');
        foreach ($wire->token() as $call) {
            $this->assertStringContainsString('REFRESH01', (string)$call['body']);
        }
        $this->assertCount(2, $wire->api(), 'the renewal waited for a refusal');
        $this->assertCredential($wire->api()[1]['auth'], 'ACCESS0' . count($wire->token()));
        print("\nsecrets: refresh grant renewed " . $renewed . " token(s) on expiry\n");
    }

    // An endpoint that takes each refresh token once, and answers with the next.
    private static function rotating(): ProjectNameSecretsWire
    {
        return new class extends ProjectNameSecretsWire {
            public array $apistatus = [401, 200, 401, 200, 401, 200];
            public array $sent = [];
            public string $takes = 'REFRESH01';

            public function record(string $fullurl, array $fetchdef): array
            {
                if (str_ends_with($fullurl, '/' . $this->tokenpath)) {
                    $token = json_decode((string)$fetchdef['body'], true)['refresh_token'] ?? null;
                    $this->sent[] = $token;
                    if ($token !== $this->takes) {
                        return [['status' => 401, 'statusText' => 'X', 'headers' => [],
                            'json' => fn() => []], null];
                    }
                    $this->takes = 'ROTATED0' . count($this->sent);
                    $this->answer = ['refresh_token' => $this->takes];
                }
                return parent::record($fullurl, $fetchdef);
            }
        };
    }

    public function testANewRefreshTokenAnAnswerGivesIsTheOneSentNextUntilTheStoreChangesItsOwn(): void
    {
        $seen = ['held' => 0, 'uncached' => 0, 'changed' => 0, 'kept' => 0];
        $exchanging = fn(ProjectNameSecretsWire $wire, array $fopts, array $exchange = []) =>
            $this->secretsClient($wire, ['feature' => $this->secretsOpts($fopts + [
                'name' => 'refresh_token',
                'exchange' => ['active' => true] + $exchange,
            ])]);

        foreach ([true, false] as $cache) {
            $this->setenv('REFRESH_TOKEN', 'REFRESH01');
            $wire = self::rotating();
            $client = $exchanging($wire, ['cache' => $cache]);
            $label = 'cache ' . json_encode($cache);
            foreach (['/one', '/two'] as $path) {
                $res = $client->direct(['path' => $path]);
                $this->assertTrue($res['ok'], $label . ', ' . $path . ': sent ' . implode(' ', $wire->sent));
            }
            $this->assertSame(['REFRESH01', 'ROTATED01', 'ROTATED02'], $wire->sent, $label);
            $seen[$cache ? 'held' : 'uncached'] += 2;
            foreach (['ROTATED01', 'ROTATED02'] as $token) {
                $this->assertTrue(self::registered($client, $token), 'the clean registry lacks ' . $token);
            }

            if (!$cache) {
                $this->setenv('REFRESH_TOKEN', 'REFRESH02');
                $wire->takes = 'REFRESH02';
                $res = $client->direct(['path' => '/three']);
                $this->assertTrue($res['ok'], 'a changed store: sent ' . implode(' ', $wire->sent));
                $this->assertSame('REFRESH02', $wire->sent[3]);
                $seen['changed']++;
            }
        }

        // What each kind of request sends next, by what the answer holds.
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        foreach ([
            ['refresh', ['refresh' => 'NEXT01'], 'NEXT01'],
            ['refreshToken', ['refreshToken' => 'NEXT01', 'refresh_token' => 'OTHER01'], 'NEXT01'],
            ['refreshToken', ['refresh_token' => 'NEXT01'], 'NEXT01'],
            ['refresh_token', ['refresh_token' => ''], 'REFRESH01'],
            ['api_key', ['api_key' => 'OTHER01', 'refresh_token' => 'OTHER01'], 'REFRESH01'],
        ] as [$request, $answer, $next]) {
            $wire = new ProjectNameSecretsWire();
            $wire->apistatus = [401, 200];
            $wire->answer = $answer;
            $exchanging($wire, [], ['request' => $request])->direct(['path' => '/thing']);
            $this->assertSame([[$request => 'REFRESH01'], [$request => $next]],
                array_map(fn(array $c) => json_decode((string)$c['body'], true), $wire->token()),
                $request . ' answered ' . json_encode($answer));
            $seen['kept'] += 'REFRESH01' === $next ? 1 : 0;
        }

        print("\nsecrets: rotated refresh tokens: sent next " . $seen['held'] . ' of 2, with cache off ' .
            $seen['uncached'] . " of 2, a changed store's " . $seen['changed'] . " of 1, another kind's kept " .
            $seen['kept'] . " of 2\n");
    }

    public function testExchangeUrlIsTheTokenEndpointAndARelativeOneIsRefused(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $opts = fn(ProjectNameSecretsWire $wire, array $exchange) => [
            'base' => 'http://secrets.test/api',
            'system' => ['fetch' => $wire->fetch()],
            'feature' => $this->secretsOpts([
                'name' => 'refresh_token',
                'exchange' => array_merge(['active' => true], $exchange),
            ]),
        ];

        $url = 'https://auth.example.com/auth/token';
        $wire = new ProjectNameSecretsWire();
        $client = $this->withSecrets(function (bool $adopt) use ($opts, $wire, $url) {
            $o = $opts($wire, ['url' => $url, 'path' => 'not/here']);
            if ($adopt) {
                $o['extend'] = [new ProjectNameSecretsFeature()];
            }
            return ProjectNameTestRunner::extendedClient(self::keyed($o));
        });
        $client->direct(['path' => '/thing']);

        $this->assertSame([$url], array_map(fn(array $c) => $c['url'], $wire->token()));
        $this->assertCount(1, $wire->api());
        $this->assertStringStartsWith('http://secrets.test/api/', (string)$wire->api()[0]['url']);
        $this->assertCredential($wire->api()[0]['auth'], 'ACCESS01');

        $refused = 0;
        foreach (['auth/token', '/auth/token', 'ftp://auth.example.com/token', 'https://',
            'auth.example.com/token', 'http://?x'] as $bad) {
            $message = '';
            try {
                new ProjectNameSDK(ProjectNameTestRunner::atPath(
                    self::keyed($opts(new ProjectNameSecretsWire(), ['url' => $bad]))));
            } catch (\Throwable $err) {
                // The struct port's stringify escapes a slash, as json_encode does.
                $message = str_replace('\\/', '/', $err->getMessage());
            }
            $this->assertTrue(str_contains($message, 'feature.secrets') && str_contains($message, 'url:' . $bad),
                'exchange.url ' . json_encode($bad) . ' was not refused at construction: ' . $message);
            $refused++;
        }

        print("\nsecrets: exchange.url refreshed " . count($wire->token()) .
            " token(s) at its endpoint, and construction refused " . $refused . " url(s)\n");
    }

    // `auth: null` SUPPRESSES THE REFRESH, not just the retry.
    //
    // resolve() runs before with_refresh's suppression check, so the
    // refresh token used to go to the token endpoint in a request body even
    // here. Stopping the retry does not unsend it - this asserts on the
    // token endpoint, which is the half the API-header assertions cannot
    // see.
    public function testAuthSwitchedOffRefreshesNoTokenAtAll(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401];

        $client = $this->secretsClient($wire, [
            'auth' => self::OFF,
            'feature' => $this->secretsOpts([
                'name' => 'refresh_token',
                'exchange' => ['active' => true],
            ]),
        ]);

        $this->driveOp($client, $wire);

        $this->assertCount(0, $wire->token(),
            'auth off suppressed the credential but the refresh token was ' .
            'still POSTed to the exchange endpoint');
        $this->assertFalse($wire->api()[0]['has'],
            'no credential may be sent when auth is suppressed');
    }

    // A second refusal on a token refreshed moments ago is a real failure, not
    // a spin: exactly one refresh, and the refusal is returned as it stands.
    public function testASecondRefusalIsReturnedAsIs(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401];

        $client = $this->secretsClient($wire, [
            'feature' => $this->secretsOpts([
                'name' => 'refresh_token',
                'exchange' => ['active' => true],
            ]),
        ]);

        $this->driveOp($client, $wire);

        $this->assertCount(2, $wire->api(), 'one attempt plus one retry, no more');
        $this->assertCount(2, $wire->token());
    }

    // A body that is read once goes out again only from a fresh copy; the calls
    // after it carry the renewed token either way.
    public function testARefusedStreamGoesOutAgainFromAFreshCopyOrNotAtAll(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $stream = fn (): \Generator => (function () {
            yield 'FILE';
        })();
        $sent = function (array $given): array {
            $wire = new ProjectNameSecretsWire();
            $wire->apistatus = [401, 200];
            $bodies = new \ArrayObject();
            $fetch = function (string $url, array $fetchdef) use ($wire, $bodies): array {
                if (!str_ends_with($url, '/auth/token')) {
                    $body = array_key_exists('body', $fetchdef) ? $fetchdef['body'] : 'none';
                    $bodies[] = $body instanceof \Generator ? implode('', iterator_to_array($body, false)) : $body;
                }
                return $wire->record($url, $fetchdef);
            };
            $client = $this->secretsClient($wire, [
                'system' => ['fetch' => $fetch],
                'feature' => $this->secretsOpts(['name' => 'refresh_token', 'exchange' => ['active' => true]]),
            ]);
            $utility = $client->get_utility();
            $ctx = ($utility->make_context)(['opname' => 'direct'], $client->get_root_ctx());
            $fetchdef = array_merge($client->prepare(['path' => '/thing']), ['method' => 'PUT'], $given);
            [$res, $err] = ($utility->fetcher)($ctx, $fetchdef['url'], $fetchdef);
            return [$client, $wire, $bodies->getArrayCopy(), $res, $err];
        };

        [, $wire, $bodies, $res, $err] = $sent(['body' => $stream(), 'reopen' => $stream]);
        $this->assertNull($err);
        $this->assertSame([200, ['FILE', 'FILE'], 2], [$res['status'], $bodies, count($wire->token())]);
        $this->assertCredential($wire->api()[1]['auth'], 'ACCESS02');

        [$client, $wire, $bodies, , $err] = $sent(['body' => $stream()]);
        $this->assertSame(['binary_source_spent', ['FILE'], 2], [$err?->sdk_code, $bodies, count($wire->token())]);
        $this->assertStringContainsString('(status 401)', $err->getMessage());
        $client->direct(['path' => '/thing']);
        $this->assertCount(2, $wire->token());
        $this->assertCredential($wire->api()[1]['auth'], 'ACCESS02');

        [, , $bodies, $res] = $sent([]);
        $this->assertSame([200, ['none', 'none']], [$res['status'], $bodies]);
    }

    // Test mode refreshes nothing and needs no token endpoint, so an offline
    // suite never makes the one HTTP call the test mock cannot stop.
    public function testTestModeRefreshesNothingAndNeedsNoTokenEndpoint(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $wire = new ProjectNameSecretsWire();

        $client = $this->withSecrets(function (bool $adopt) use ($wire) {
            $opts = [
                'system' => ['fetch' => $wire->fetch()],
                'feature' => $this->secretsOpts([
                    'name' => 'refresh_token',
                    'exchange' => ['active' => true],
                ]),
            ];
            if ($adopt) {
                $opts['extend'] = [new ProjectNameSecretsFeature()];
            }
            return ProjectNameSDK::test(null, ProjectNameTestRunner::atPath(self::keyed($opts)));
        });

        $this->driveUntil($client, 'resolved the fake token',
            fn() => '' !== $this->secretsFeatureOf($client)->credential());

        $this->assertCount(0, $wire->calls, 'test mode must not do IO');
        // A deterministic placeholder, so offline suites need no
        // configuration.
        $this->assertSame('test-access_token',
            $this->secretsFeatureOf($client)->credential());
    }

    // A failed REFRESH answers with the API's own refusal, not the
    // exchange error: the caller asked for data, and the 401 is the more
    // useful of the two.
    public function testAFailedRefreshAnswersWithTheApisOwnRefusal(): void
    {
        $this->clearenv('REFRESH_TOKEN');
        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401];

        $client = $this->secretsClient($wire, self::cred('STALE01') + [
            'feature' => $this->secretsOpts([
                'name' => 'refresh_token',
                'exchange' => ['active' => true],
            ]),
        ]);

        $res = $client->direct(['path' => '/probe']);

        // 401 from the API, surfaced as the raw path's ok:false - not a
        // token exchange error.
        $this->assertFalse($res['ok']);
        $this->assertSame(401, $res['status']);
        $this->assertCount(1, $wire->api());
    }

    // An answer the exchange or its retry does not hand on is let go once: a
    // refusal retried, a refresh refused, a hop followed, an answer beside an
    // error. One handed on, or read for its token, is not.
    public function testAnAnswerTheExchangeOrItsRetryDoesNotHandOnIsLetGoOnce(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $held = function (callable $fetch, array $exchange): array {
            $seen = [];
            $counting = function (string $url, array $fetchdef) use ($fetch, &$seen): array {
                [$res, $err] = $fetch($url, $fetchdef);
                if (is_array($res)) {
                    $body = new class {
                        public int $released = 0;

                        public function close(): void
                        {
                            $this->released++;
                        }
                    };
                    $res['body'] = $body;
                    $path = explode('?', str_replace('http://exchange.test/api', '', $url))[0];
                    $seen[] = [$res['status'] . ' ' . $path, $body];
                }
                return [$res, $err];
            };
            $client = $this->withSecrets(function (bool $adopt) use ($counting, $exchange) {
                $opts = [
                    'base' => 'http://exchange.test/api',
                    // The project may give every client a prefix, which the paths below leave out.
                    'path' => ['prefix' => ''],
                    'system' => ['fetch' => $counting],
                    'feature' => $this->secretsOpts(['name' => 'refresh_token', 'exchange' => $exchange]),
                ];
                if ($adopt) {
                    $opts['extend'] = [new ProjectNameSecretsFeature()];
                }
                return ProjectNameTestRunner::extendedClient(self::keyed($opts));
            });
            $client->direct(['path' => '/thing']);
            return array_map(fn (array $s): string => $s[0] . ': ' . $s[1]->released, $seen);
        };

        $retried = new ProjectNameSecretsWire();
        $retried->apistatus = [401, 200];
        $refused = new ProjectNameSecretsWire();
        $refused->apistatus = [401];
        $refused->tokenok = 1;
        $moved = new ProjectNameSecretsWire();
        $beside = new ProjectNameSecretsWire();

        $got = [
            'retried' => $held($retried->fetch(), ['active' => true]),
            'refused' => $held($refused->fetch(), ['active' => true]),
            'moved' => $held(function (string $url, array $fetchdef) use ($moved): array {
                if (str_ends_with($url, '/auth/token')) {
                    return [['status' => 307, 'statusText' => 'Temporary Redirect',
                        'headers' => ['location' => '/api/moved/token']], null];
                }
                return $moved->record(str_replace('/moved/token', '/auth/token', $url), $fetchdef);
            }, ['active' => true, 'redirect' => 'same-origin']),
            'beside' => $held(function (string $url, array $fetchdef) use ($beside): array {
                [$res, $err] = $beside->record($url, $fetchdef);
                return str_ends_with($url, '/auth/token') ? [$res, 'read: connection reset by peer'] : [$res, $err];
            }, ['active' => true]),
        ];
        $this->assertSame([
            'retried' => ['200 /auth/token: 0', '401 /thing: 1', '200 /auth/token: 0', '200 /thing: 0'],
            'refused' => ['200 /auth/token: 0', '401 /thing: 0', '500 /auth/token: 1'],
            'moved' => ['307 /auth/token: 1', '200 /moved/token: 0', '200 /thing: 0'],
            'beside' => ['200 /auth/token: 1'],
        ], $got, 'the answers were let go ' . json_encode($got) . ' time(s)');
    }

    // An exchange answer json() does not read is let go once, its token taken
    // or not, and a body that is data is let go to no harm.
    public function testAnExchangeAnswerJsonDoesNotReadIsLetGoOnce(): void
    {
        $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        $answering = function (object $body, bool $withJson = false): ProjectNameSecretsWire {
            $wire = new ProjectNameSecretsWire();
            $fetch = function (string $url, array $fetchdef) use ($wire, $body, $withJson): array {
                [$res, $err] = $wire->record($url, $fetchdef);
                if (str_ends_with($url, '/auth/token')) {
                    if (!$withJson) {
                        unset($res['json']);
                    }
                    $res['body'] = $body;
                }
                return [$res, $err];
            };
            $client = $this->withSecrets(function (bool $adopt) use ($fetch) {
                $opts = [
                    'base' => 'http://exchange.test/api',
                    'system' => ['fetch' => $fetch],
                    'feature' => $this->secretsOpts(['name' => 'refresh_token', 'exchange' => ['active' => true]]),
                ];
                if ($adopt) {
                    $opts['extend'] = [new ProjectNameSecretsFeature()];
                }
                return ProjectNameTestRunner::extendedClient(self::keyed($opts));
            });
            $client->direct(['path' => '/thing']);
            return $wire;
        };
        $reader = fn (): object => new class {
            public int $released = 0;

            public function close(): void
            {
                $this->released++;
            }
        };
        $data = new class {
            public int $released = 0;
            public string $access_token = 'ACCESS01';

            public function close(): void
            {
                $this->released++;
            }
        };

        $shapes = ['a reader' => $reader(), 'data' => $data, 'read by its json' => $reader()];
        $wires = [];
        foreach ($shapes as $shape => $body) {
            $wires[$shape] = $answering($body, 'read by its json' === $shape);
        }

        $this->assertCredential($wires['data']->api()[0]['auth'] ?? null, 'ACCESS01');
        $got = array_map(fn (object $b): int => $b->released, $shapes);
        $this->assertSame(['a reader' => 1, 'data' => 1, 'read by its json' => 0], $got,
            'the answers were let go ' . json_encode($got) . ' time(s)');
    }

    // The client-credentials grant: a form body, the client's own Basic
    // credentials, and the token renewed on a refusal or once its life is spent.
    public function testTheClientCredentialsGrant(): void
    {
        $clientid = 'CLIENT01';
        // Each half is form-encoded before the pair is joined: the colon,
        // the slash and the space must not reach the Basic value as they are.
        $clientsecret = 'S3CR:ET/01 x';
        $pair = base64_encode('CLIENT01:S3CR%3AET%2F01+x');
        $grant = 'grant_type=client_credentials';
        $this->setenv('CLIENT_ID', $clientid);
        $this->setenv('CLIENT_SECRET', $clientsecret);
        $seen = ['refreshed' => 0, 'refusal' => 0, 'expiry' => 0, 'getonly' => 0, 'leaks' => 0];

        $grantClient = function (?ProjectNameSecretsWire $wire, array $exchange = [],
            string $base = 'http://grant.test/api', array $sdkopts = []) {
            $opts = $sdkopts + [
                'base' => $base,
                'feature' => $this->secretsOpts([
                    'exchange' => array_merge(
                        ['active' => true, 'grant' => 'client_credentials'], $exchange),
                ]),
            ];
            if (null !== $wire) {
                $opts['system'] = ['fetch' => $wire->fetch()];
            }
            return $this->withSecrets(function (bool $adopt) use ($opts) {
                if ($adopt) {
                    $opts['extend'] = [new ProjectNameSecretsFeature()];
                }
                return ProjectNameTestRunner::extendedClient(self::keyed($opts));
            });
        };

        // Every refresh was the grant: this form body, and the client's own
        // Basic credentials.
        $granted = function (ProjectNameSecretsWire $wire, string $body, ?string $basic = null)
            use ($pair, &$seen) {
            foreach ($wire->token() as $call) {
                $this->assertSame('application/x-www-form-urlencoded', $call['ctype']);
                $this->assertSame('Basic ' . ($basic ?? $pair), $call['authz']);
                $this->assertSame($body, $call['body']);
                $this->assertSame('manual', $call['redirect']);
            }
            $seen['refreshed'] += count($wire->token());
        };

        // The grant posts a form body with Basic client authentication, and
        // the request carries the token.
        $wire = new ProjectNameSecretsWire();
        $grantClient($wire, [], 'http://grant.test/api', ['client' => ['scope' => 'payments:read accounts']])
            ->direct(['path' => '/thing']);
        $this->assertCount(1, $wire->token());
        $granted($wire, $grant . '&scope=payments%3Aread+accounts');
        $this->assertCount(1, $wire->api());
        $this->assertCredential($wire->api()[0]['auth'], 'ACCESS01');

        // Without a scope the body is the grant alone, and a token with a
        // life serves the next request.
        $wire = new ProjectNameSecretsWire();
        $wire->expires = 3600;
        $client = $grantClient($wire);
        $client->direct(['path' => '/one']);
        $client->direct(['path' => '/two']);
        $this->assertCount(1, $wire->token(), 'a token still in its life was refreshed');
        $granted($wire, $grant);
        $this->assertCredential($wire->api()[1]['auth'], 'ACCESS01');

        // An explicit client.id and client.secret win over the chain. The pair
        // can meet a set whose scheme declares its own exchange: the refresh
        // goes there.
        $explicit = ['client' => ['id' => 'EXPLICITID01', 'secret' => 'EXPLICITSECRET01']];
        $base = 'http://grant.test/api';
        $found = ProjectNameTestRunner::setOf(ProjectNameTestRunner::atPath($explicit + ['base' => $base]));
        $exchange = [];
        foreach ($found['scheme'] ?? [] as $s) {
            if (isset($s['exchange'])) {
                $exchange = $s['exchange'];
                break;
            }
        }
        $wire = new ProjectNameSecretsWire();
        $wire->tokenpath = self::exchangePath($exchange);
        $client = $grantClient($wire, [], $base, $explicit);
        $res = $client->direct(['path' => '/thing']);
        $this->assertTrue($res['ok'] ?? false, (string)json_encode($res));
        $this->assertCount(1, $wire->token(), 'expected one refresh');
        if (isset($exchange['url'])) {
            $this->assertSame($exchange['url'], $wire->token()[0]['url']);
        }
        $scope = isset($exchange['scope']) ? '&' . http_build_query(['scope' => $exchange['scope']]) : '';
        $granted($wire, $grant . $scope, base64_encode('EXPLICITID01:EXPLICITSECRET01'));
        $this->assertSame('EXPLICITID01',
            $this->secretsFeatureOf($client)->sekreto()->getfrom('options', 'client.id'));

        // A 401 refreshes the token with the grant and retries the request.
        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401, 200];
        $res = $grantClient($wire)->direct(['path' => '/thing']);
        $this->assertCount(2, $wire->token(), 'expected a second refresh');
        $granted($wire, $grant);
        $this->assertCount(2, $wire->api(), 'expected the request to be retried');
        $this->assertCredential($wire->api()[1]['auth'], 'ACCESS02');
        $this->assertTrue($res['ok']);
        $seen['refusal']++;

        // A token past its expires_in is renewed before it is sent.
        $wire = new ProjectNameSecretsWire();
        $wire->expires = 1;
        $client = $grantClient($wire);
        $client->direct(['path' => '/one']);
        $before = count($wire->token());
        usleep(1100000);
        $client->direct(['path' => '/two']);
        $this->assertGreaterThan($before, count($wire->token()),
            'an expired token went out instead of a new one');
        $granted($wire, $grant);
        $this->assertCount(2, $wire->api(), 'the renewal waited for a refusal');
        $this->assertCredential($wire->api()[1]['auth'], 'ACCESS0' . count($wire->token()));
        $seen['expiry']++;

        // No client credentials anywhere is an error, not an unauthenticated call.
        $this->clearenv('CLIENT_SECRET');
        $wire = new ProjectNameSecretsWire();
        $res = $grantClient($wire)->direct(['path' => '/thing']);
        $this->assertFalse($res['ok']);
        $this->assertStringContainsString(
            "no client credentials: the provider chain has no 'client.secret'",
            $res['err']->getMessage());
        $this->assertCount(0, $wire->calls, 'a request went out without the client credentials');
        $this->setenv('CLIENT_SECRET', $clientsecret);

        // A GET-only run refuses the refresh before anything is sent. No
        // system.fetch: a supplied one is the caller's, and is not guarded.
        // Nothing listens on port 9, so a refresh the guard let through
        // fails there. The guard writes to STDERR, so it runs in a child.
        if (function_exists('proc_open')) {
            $childopts = self::keyed(['base' => 'http://127.0.0.1:9/api', 'feature' => ['secrets' => [
                'active' => true, 'providers' => [['kind' => 'env', 'prefix' => self::ENVPREFIX]],
                'exchange' => ['active' => true, 'grant' => 'client_credentials']]]]);
            $code = 'require ' . var_export(realpath(__DIR__ . '/../../../projectname_sdk.php'), true) . ';'
                . ' require ' . var_export(realpath(__DIR__ . '/../../Runner.php'), true) . ';'
                . ' $opts = ' . var_export($childopts, true) . ';'
                . ' $client = ProjectNameTestRunner::extendedClient($opts);'
                . ' $has = false; foreach ($client->features as $f) {'
                . ' $has = $has || $f instanceof ProjectNameSecretsFeature; }'
                . ' if (!$has) { $opts["extend"] = [new ProjectNameSecretsFeature()];'
                . ' $client = ProjectNameTestRunner::extendedClient($opts); }'
                . ' $res = $client->direct(["path" => "/thing"]);'
                . ' echo $res["err"] instanceof ProjectNameError'
                . ' ? $res["err"]->sdk_code . " " . $res["err"]->msg : "sent";';
            $env = array_merge(getenv(), [
                'VOXGIG_GETONLY_GUARD' => 'TRUE',
                self::ENVPREFIX . 'CLIENT_ID' => $clientid,
                self::ENVPREFIX . 'CLIENT_SECRET' => $clientsecret,
            ]);
            $proc = proc_open([PHP_BINARY, '-r', $code],
                [1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, null, $env);
            $out = stream_get_contents($pipes[1]);
            fclose($pipes[1]);
            fclose($pipes[2]);
            proc_close($proc);
            $this->assertStringStartsWith(
                'fetch_getonly_block [GET-ONLY GUARD] blocked POST /api/auth/token', (string)$out);
            $seen['getonly']++;
        }

        // The client credentials stay in the feature: the options and an
        // error hold none of them. Refreshed, refused, and the second refresh
        // fails: the refusal is the answer. Then the first refresh fails.
        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401];
        $wire->tokenok = 1;
        $client = $grantClient($wire);
        $failed = $client->direct(['path' => '/thing']);
        $this->assertCount(2, $wire->token());
        $this->assertFalse($failed['ok']);

        $brokenwire = new ProjectNameSecretsWire();
        $brokenwire->tokenok = 0;
        $broken = $grantClient($brokenwire)->direct(['path' => '/thing']);
        $this->assertFalse($broken['ok']);
        $this->assertStringContainsString('token exchange failed: 500', $broken['err']->getMessage());

        // Unescaped, or a slash in a leaked value would hide it from the search.
        $json = fn(mixed $v): string => (string)json_encode($v,
            JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE | JSON_PARTIAL_OUTPUT_ON_ERROR);
        $rootctx = $client->get_root_ctx();
        $surfaces = [
            $json($client->options),
            $json($failed),
            $json($broken),
            $broken['err']->getMessage(),
            (string)($rootctx->utility->clean)($rootctx,
                'id ' . $clientid . ', secret ' . $clientsecret . ', basic ' . $pair),
        ];
        $leaked = array_values(array_filter($surfaces, function (string $surface) use ($clientid, $clientsecret, $pair) {
            foreach ([$clientid, $clientsecret, $pair] as $held) {
                if (str_contains($surface, $held)) {
                    return true;
                }
            }
            return false;
        }));
        $seen['leaks'] += count($leaked);
        $this->assertSame([], $leaked, 'a client credential was carried out');

        print("\nsecrets: client credentials grant refreshed " . $seen['refreshed'] . ' token(s), renewed ' .
            $seen['refusal'] . ' on a refusal and ' . $seen['expiry'] . ' on expiry, refused ' .
            $seen['getonly'] . ' under GET-only, ' . $seen['leaks'] . " leak(s)\n");
    }

    // The exchange with NO system.fetch: the raw fallback transport carries
    // the refresh end to end over REAL HTTP, and the body is ENCODED - a
    // refresh token full of JSON-hostile characters must arrive as that
    // literal value.
    // IN ITS OWN PROCESS, and this is the one lane that needs it. It is the
    // only test in the suite that reaches the SDK's DEFAULT transport (no
    // system.fetch anywhere - that is the point), and Fetcher::call decides
    // "no fetcher was supplied" by asking whether `system.fetch` is an empty
    // stdClass. The struct corpus suite that runs earlier in the same
    // process writes a property onto Struct's shared UNDEF sentinel - the
    // very object a missing path resolves to - so that check then answers
    // "not a valid function" for every default-transport request in the
    // process. A fresh process has a clean sentinel. See the followups: the
    // fix belongs in Struct::setprop, which must refuse to write to its own
    // sentinel, not here.
    #[\PHPUnit\Framework\Attributes\RunInSeparateProcess]
    #[\PHPUnit\Framework\Attributes\PreserveGlobalState(false)]
    public function testTheExchangeWorksWithOrdinaryOptionsAndEncodesItsBody(): void
    {
        $tricky = "re\"fresh\\to\nken";

        $stub = new ProjectNameSecretsHttpStub();
        $port = $stub->start();
        if (0 === $port) {
            $this->markTestSkipped('could not start the local HTTP stub');
        }

        try {
            $client = $this->withSecrets(function (bool $adopt) use ($port, $tricky) {
                $base = 'http://127.0.0.1:' . $port . '/api';
                $opts = [
                    'base' => $base,
                    'refresh' => $tricky,
                    'feature' => ['secrets' => [
                        'active' => true,
                        'name' => 'refresh_token',
                        // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
                        'exchange' => ['active' => true, 'url' => $base . '/auth/token'],
                    ],
                    // PHPUnit fails a test in a process of its own for a line on STDERR.
                    'log' => ['active' => false]],
                ];
                // The scheme the stub reads, which a refresh value alone would not
                // choose where a scheme of its own holds it.
                $scheme = ProjectNameSecretsWire::scheme();
                if ('' !== ($scheme['name'] ?? '')) {
                    $opts['auth'] = ['scheme' => $scheme['name']];
                }
                if ($adopt) {
                    $opts['extend'] = [new ProjectNameSecretsFeature()];
                }
                return ProjectNameTestRunner::extendedClient(self::keyed($opts));
            });

            // No system.fetch anywhere: the API call takes the SDK's default
            // transport and the token refresh takes the feature's raw
            // fallback.
            $res = $client->direct(['path' => '/probe']);
            $this->assertTrue($res['ok'], 'the raw fallback exchange failed');
        } finally {
            $stub->stop();
        }

        $this->assertSame($tricky, $stub->refresh(),
            'the refresh token must arrive as its literal value (encoded, not concatenated)');
        $this->assertCredential($stub->auth(), 'RAWTOK01');

        // stop() must leave NOTHING behind. This is asserted, not assumed:
        // a child spawned through a shell survives proc_terminate as an
        // orphan that holds the port for the rest of the machine's life -
        // and, because it inherits the run's own descriptors, holds a
        // captured pipe open so that `make test | tee` (or any CI log
        // capture) never returns. The temp directory is the second trace,
        // one per run.
        $leak = $stub->leak();
        $this->assertNull($leak, 'the stub outlived stop(): ' . (string)$leak);
    }

    // Real listeners and the SDK's raw HTTP function: a stub follows
    // nothing. The origin answers the exchange as its `answer.txt` says and
    // records what else it gets; `exchanged.txt` counts the exchanges.
    private function withOrigins(callable $run): void
    {
        $record = <<<'ROUTER'
<?php
// The request target, query included: only the bare token path is the exchange.
$path = (string)($_SERVER['REQUEST_URI'] ?? '/');
$answer = @file_get_contents(__DIR__ . '/answer.txt');
if (false !== $answer && '/api/auth/token' === $path) {
    file_put_contents(__DIR__ . '/exchanged.txt', 'x', FILE_APPEND);
    [$status, $location] = explode(' ', $answer, 2);
    header('location: ' . $location, true, (int)$status);
    return;
}
file_put_contents(__DIR__ . '/seen.txt', json_encode([
    'method' => $_SERVER['REQUEST_METHOD'] ?? '', 'path' => $path,
    'body' => (string)file_get_contents('php://input'),
]) . "\n", FILE_APPEND);
header('content-type: application/json');
echo false === $answer ? '{"access_token":"ELSEWHERE01"}' : '{"access_token":"MOVED01"}';
ROUTER;

        $origin = new ProjectNameSecretsHttpStub($record);
        $other = new ProjectNameSecretsHttpStub($record);
        $oport = $origin->start();
        $aport = $other->start();

        try {
            if (0 === $oport || 0 === $aport) {
                $this->markTestSkipped('could not start the local HTTP stubs');
            }
            $run((object)[
                'origin' => $origin,
                'other' => $other,
                'at' => 'http://127.0.0.1:' . $oport,
                'base' => 'http://127.0.0.1:' . $oport . '/api',
                'away' => 'http://127.0.0.1:' . $aport . '/api/auth/token',
            ]);
        } finally {
            $origin->stop();
            $other->stop();
        }
    }

    private function redirectClient(string $base, array $exchange = [])
    {
        return $this->withSecrets(function (bool $adopt) use ($base, $exchange) {
            $opts = [
                'base' => $base,
                'refresh' => 'REFRESH01',
                'feature' => ['secrets' => [
                    'active' => true,
                    'name' => 'refresh_token',
                    // Pinned, since a scheme holding `refresh` is exchanged where its definition says.
                    'exchange' => array_merge(['active' => true, 'url' => $base . '/auth/token'], $exchange),
                ],
                // PHPUnit fails a test in a process of its own for a line on STDERR.
                'log' => ['active' => false]],
            ];
            if ($adopt) {
                $opts['extend'] = [new ProjectNameSecretsFeature()];
            }
            return ProjectNameTestRunner::extendedClient(self::keyed($opts));
        });
    }

    private function redirectProbe($client): array
    {
        try {
            $res = $client->direct(['path' => '/probe']);
            $message = is_array($res) && null !== ($res['err'] ?? null)
                ? (string)(($res['err'] instanceof \Throwable) ? $res['err']->getMessage() : $res['err'])
                : json_encode($res);
            return [$res, $message];
        } catch (\Throwable $e) {
            return [null, $e->getMessage()];
        }
    }

    private static function lines(?string $text): array
    {
        return array_values(array_filter(explode("\n", (string)$text)));
    }

    // Its own process, for the reason the test above gives.
    #[\PHPUnit\Framework\Attributes\RunInSeparateProcess]
    #[\PHPUnit\Framework\Attributes\PreserveGlobalState(false)]
    public function testARedirectAnsweringTheExchangeIsAFailureAndNothingFollowsIt(): void
    {
        $this->withOrigins(function (object $o) {
            $base = $o->base;
            $away = $o->away;
            $answers = [[307, $away], [308, $away], [302, $away], [307, '/api/moved/token']];

            $allowed = [];
            $refused = 0;

            foreach ($answers as [$status, $location]) {
                $o->origin->put('answer.txt', $status . ' ' . $location);
                [, $message] = $this->redirectProbe($this->redirectClient($base));

                if (str_contains($message,
                    'token exchange failed: ' . $status . ' from ' . $base . '/auth/token')) {
                    $refused++;
                } else {
                    $allowed[] = $status . ' to ' . $location . ': ' . $message;
                }
            }

            $elsewhere = self::lines($o->other->read('seen.txt'));
            $followed = self::lines($o->origin->read('seen.txt'));

            print("\nsecrets: exchange refused " . $refused . ' redirect(s), ' .
                (count($elsewhere) + count($followed)) . " followed\n");

            $this->assertSame([], $elsewhere, 'the exchange reached another origin');
            $this->assertSame([], $followed, 'a request followed a refused exchange');
            $this->assertSame([], $allowed, 'a redirect was not a failed exchange');
            $this->assertSame(count($answers), $refused);
        });
    }

    #[\PHPUnit\Framework\Attributes\RunInSeparateProcess]
    #[\PHPUnit\Framework\Attributes\PreserveGlobalState(false)]
    public function testWithTheOptionARedirectOnTheExchangesOwnOriginIsFollowedAndNoOther(): void
    {
        $this->withOrigins(function (object $o) {
            $sent = ' {"refresh_token":"REFRESH01"}';
            // Each case: the status, the Location, and the path the exchange
            // is asked again at, or null where the redirect is refused.
            $cases = [
                [307, '/api/moved/token', '/api/moved/token'],
                [308, $o->at . '/api/moved/token', '/api/moved/token'],
                // A Location of a query alone keeps the path that answered.
                [307, '?step=2', '/api/auth/token?step=2'],
                [307, $o->away, null],
                [302, '/api/moved/token', null],
                [307, '/api/auth/token', null],
            ];

            $wrong = [];
            $followed = 0;
            $refused = 0;
            $looped = 0;

            foreach ($cases as [$status, $location, $path]) {
                $o->origin->put('answer.txt', $status . ' ' . $location);
                $o->origin->put('seen.txt', '');
                $o->origin->put('exchanged.txt', '');

                [$res, $message] = $this->redirectProbe(
                    $this->redirectClient($o->base, ['redirect' => 'same-origin']));
                $seen = array_map(function (string $line) {
                    $r = json_decode($line, true);
                    return trim($r['method'] . ' ' . $r['path'] . ' ' . $r['body']);
                }, self::lines($o->origin->read('seen.txt')));
                $shown = $status . ' to ' . $location . ': ' . $message . ' ' . json_encode($seen);

                if (null !== $path) {
                    if (is_array($res) && true === ($res['ok'] ?? null) &&
                        2 === count($seen) && 'POST ' . $path . $sent === $seen[0]) {
                        $followed++;
                    } else {
                        $wrong[] = $shown;
                    }
                } elseif (0 === count($seen) && str_contains($message,
                    'token exchange failed: ' . $status . ' from ' . $o->base . '/auth/token')) {
                    $refused++;
                } else {
                    $wrong[] = $shown;
                }

                if ('/api/auth/token' === $location) {
                    $looped = strlen((string)$o->origin->read('exchanged.txt'));
                }
            }

            $elsewhere = self::lines($o->other->read('seen.txt'));

            print("\nsecrets: exchange opt-in followed " . $followed .
                ' redirect(s) on its own origin, refused ' . $refused . ', ' .
                count($elsewhere) . " elsewhere\n");

            $this->assertSame([], $elsewhere, 'the exchange reached another origin');
            $this->assertSame([], $wrong);
            $this->assertSame(3, $followed);
            $this->assertSame(3, $refused);
            // A redirect to itself is followed up to the hop limit and no more.
            $this->assertSame(6, $looped);
        });
    }

    // -----------------------------------------------------------------
    // The refusal is NOT retried. The gate lives at the transport, so a
    // provider ERROR must fail the operation once - never spin the chain,
    // and never let a later attempt through unauthenticated.
    public function testAProviderErrorIsRefusedOnceAndNotRetried(): void
    {
        $calls = 0;
        $wire = new ProjectNameSecretsWire();
        $client = $this->secretsClient($wire, [
            'feature' => ['secrets' => [
                'active' => true,
                'providers' => [$this->customProvider(
                    function (string $_name) use (&$calls) {
                        $calls++;
                        throw new \Voxgig\Sekreto\SekretoError('vault unreachable');
                    })],
            ]],
        ]);

        $caught = $this->entityError($client);
        $this->assertStringContainsString('vault unreachable', $caught->msg);

        $this->assertSame(1, $calls, 'the refusal must not be retried');
        $this->assertCount(0, $wire->calls);
    }

    // -----------------------------------------------------------------
    // Off by the config where it declares no auth, else by auth.active:
    // either way the feature places no credential, refreshes no token and
    // retries nothing.

    public function testAuthOffPlacesNoCredentialAndRefreshesNoToken(): void
    {
        $declared = array_key_exists('auth',
            ProjectNameTestRunner::atHome(ProjectNameConfig::shared_config()['options'] ?? []));
        $by = $declared ? 'option' : 'config';
        $off = $declared ? ['auth' => self::OFF] : [];
        $secrets = ['OFFKEY01', 'OFFKEY02', 'OFFREFRESH01', 'ACCESS01'];
        $carries = function (array $call) use ($secrets): bool {
            if ($call['has']) {
                return true;
            }
            foreach ($secrets as $secret) {
                if (str_contains($call['url'] . "\n" . $call['values'], $secret)) {
                    return true;
                }
            }
            return false;
        };
        $sent = [];
        $refreshed = 0;
        $unnamed = 0;

        // An unnamed exchange names its secret as with auth on, by the scheme's
        // credential option, or not at all where the API declares no scheme.
        $scenarios = [
            ['a key the chain resolves', [self::credkey() => 'OFFKEY01'], [], [], [200]],
            ['an explicit credential', [], ProjectNameTestRunner::credential('OFFKEY02'), [], [200]],
            ['a refusal', ['REFRESH_TOKEN' => 'OFFREFRESH01'], [],
                ['name' => 'refresh_token', 'exchange' => ['active' => true]], [401]],
            ['an unnamed refresh exchange', [], ['refresh' => 'OFFREFRESH01'],
                ['exchange' => ['active' => true]], [401]],
            ['an unnamed client credentials exchange', [],
                ['client' => ['id' => 'OFFKEY01', 'secret' => 'OFFKEY02']],
                ['exchange' => ['active' => true, 'grant' => 'client_credentials']], [401]],
        ];

        foreach ($scenarios as [$what, $env, $sdkopts, $fopts, $statuses]) {
            foreach ($env as $name => $value) {
                $this->setenv($name, $value);
            }
            $wire = new ProjectNameSecretsWire();
            $wire->apistatus = $statuses;
            $client = $this->secretsClient($wire,
                array_merge($sdkopts, $off, ['feature' => $this->secretsOpts($fopts)]));

            $this->driveOp($client, $wire);

            $this->assertCount(1, $wire->api(), $what . ': a request was retried with auth off');
            $this->assertCount(0, $wire->token(), $what . ': a token was refreshed with auth off');
            $this->assertFalse($carries($wire->api()[0]), $what . ': a credential was sent with auth off');
            $this->assertSame('', $this->secretsFeatureOf($client)->credential(),
                $what . ': the feature resolved a credential with auth off');

            $sent = array_merge($sent, $wire->api());
            $refreshed += count($wire->token());
            $unnamed += str_starts_with($what, 'an unnamed') ? 1 : 0;
            foreach ($env as $name => $value) {
                $this->clearenv($name);
            }
        }

        print("\nsecrets: auth off by " . $by . ': ' . count($sent) . ' request(s), ' .
            count(array_filter($sent, $carries)) . ' credential(s), ' . $refreshed . " token(s)\n");
        print('secrets: auth off with an unnamed exchange: ' . $unnamed . " client(s) built\n");
    }

    // With the feature active the auth step leaves no mark, since the
    // credential is placed later, at the transport: a refusal reads as the
    // server sent it.
    public function testWithTheFeatureActiveARefusalReadsBare(): void
    {
        $refused = function (ProjectNameSecretsWire $wire, array $fopts): void {
            $client = $this->secretsClient($wire, ['feature' => $this->secretsOpts($fopts)]);
            $before = count($wire->api());
            $caught = null;
            $this->driveUntil($client, 'reached the transport',
                fn() => $before < count($wire->api()),
                function (\Throwable $e) use (&$caught) { $caught = $e; });
            $this->assertNotNull($caught, 'a 401 did not fail the operation');
            $this->assertSame(1, preg_match('/request: 401: [^:]*$/', $caught->getMessage()),
                $caught->getMessage());
        };
        $seen = ['resolved' => 0, 'refreshed' => 0, 'none' => 0];

        $this->setenv(self::credkey(), 'BAREKEY01');
        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401];
        $refused($wire, []);
        $this->assertCredential($wire->api()[0]['auth'], 'BAREKEY01');
        $seen['resolved']++;
        $this->clearenv(self::credkey());

        $this->setenv('REFRESH_TOKEN', 'BAREREFRESH01');
        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401, 401];
        $refused($wire, ['name' => 'refresh_token', 'exchange' => ['active' => true]]);
        $this->assertCount(2, $wire->api(), 'the refusal was not retried with a refreshed token');
        $this->assertCredential($wire->api()[1]['auth'], 'ACCESS02');
        $seen['refreshed']++;
        $this->clearenv('REFRESH_TOKEN');

        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401];
        $refused($wire, []);
        $this->assertFalse($wire->api()[0]['has'], 'nothing resolved, yet a credential went out');
        $seen['none']++;

        print("\nsecrets: 401 bare with a resolved credential: " . $seen['resolved'] .
            ', after a refresh: ' . $seen['refreshed'] . ', with none: ' . $seen['none'] . "\n");
    }

    // -----------------------------------------------------------------
    // What the caller sets under the credential's name.

    // A header name in lower case, and with its first letter upper case.
    private static function spellings(string $name): array
    {
        return [strtolower($name), ucfirst(strtolower($name))];
    }

    // The values a request carries under a header name, however it is spelled.
    private static function valuesOf(array $call, string $name): array
    {
        return array_values(array_filter($call['headers'],
            fn ($key): bool => 0 === strcasecmp((string)$key, $name), ARRAY_FILTER_USE_KEY));
    }

    private static function whereOf(array $scheme): string
    {
        return (string)($scheme['auth']['in'] ?? 'header');
    }

    private static function nameOf(array $scheme): string
    {
        return (string)($scheme['auth']['name'] ?? 'Authorization');
    }

    // The options that set a value under a scheme's name for every call: a header
    // or a cookie, in each spelling of the header, or a parameter's default.
    private static function ways(array $scheme, string $value): array
    {
        [$where, $name] = [self::whereOf($scheme), self::nameOf($scheme)];
        if ('query' === $where) {
            return [['params' => [$name => $value]]];
        }
        if ('cookie' === $where) {
            [$name, $value] = ['cookie', 'theme=dark; ' . $name . '=' . $value];
        }
        return array_map(fn (string $own): array => ['headers' => [$own => $value]], self::spellings($name));
    }

    // The scheme these clients send.
    private static function owned(): array
    {
        return ['auth' => ['in' => ProjectNameSecretsWire::credin(), 'name' => ProjectNameSecretsWire::credname()]];
    }

    // A refused client: the key as its option with the feature off, or the feature
    // on with a chain that resolves nothing, the key, or a refresh token that gets
    // one.
    private function chained(string $state, array $sdkopts = []): array
    {
        $this->clearenv(self::credkey());
        $this->clearenv('REFRESH_TOKEN');
        if ('key' === $state) {
            $this->setenv(self::credkey(), 'HELDKEY01');
        } elseif ('token' === $state) {
            $this->setenv('REFRESH_TOKEN', 'REFRESH01');
        }
        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401];
        $held = 'option' === $state ? self::cred('HELDKEY01', 'PASS01') : [];
        $feature = 'option' === $state ? ['secrets' => self::OFF]
            : $this->secretsOpts('token' === $state
                ? ['name' => 'refresh_token', 'exchange' => ['active' => true]] : []);
        return [$wire, $this->secretsClient($wire, array_merge($sdkopts, $held, ['feature' => $feature]))];
    }

    // Whether a value that went out as a credential is one the cleaned copies mask.
    private static function registered($client, string $value): bool
    {
        $cleaned = ($client->get_utility()->clean)($client->get_root_ctx(), ['probe' => $value]);
        return !str_contains((string)json_encode($cleaned), $value);
    }

    // An operation that declares the scheme's name as an argument, which its match
    // gives or not, through the steps it takes to its response.
    private function operate($client, array $scheme, array $match = []): void
    {
        $utility = $client->get_utility();
        [$where, $name] = [self::whereOf($scheme), self::nameOf($scheme)];
        $args = ['params' => [], $where => [['name' => $name, 'orig' => $name, 'kind' => $where]]];
        $ctx = ($utility->make_context)([
            'opname' => 'load',
            'point' => ['parts' => ['thing'], 'args' => $args, 'params' => [], 'alias' => [], 'transform' => []],
            'reqmatch' => $match,
        ], $client->get_root_ctx());
        foreach ([$utility->make_spec, $utility->make_request] as $step) {
            [, $err] = $step($ctx);
            $this->assertNull($err);
        }
    }

    public function testWhatACallPassesItselfGoesOutAsPassedAndItsRefusalRefreshesNothing(): void
    {
        $own = $kept = 0;
        [$where, $name] = [self::whereOf(self::owned()), self::nameOf(self::owned())];
        foreach (['option', 'empty', 'key', 'token'] as $state) {
            foreach (self::ways(self::owned(), 'OWN01') as $way) {
                [$wire, $client] = $this->chained($state);
                $calls = 'query' !== $where ? [['ctrl' => $way], $way]
                    : [['query' => [$name => 'OWN01']], ['path' => '/thing?' . $name . '=OWN01']];
                foreach ($calls as $call) {
                    $client->direct($call + ['path' => '/thing']);
                }
                // A query argument is not the call's own.
                if ('query' !== $where) {
                    $this->operate($client, self::owned(), [$name => 'OWN01']);
                }

                $this->assertSame([], $wire->token(), $state . ': a token was refreshed');
                $this->assertCount('query' === $where ? 2 : 3, $wire->api(), $state . ': a refusal was retried');
                $own += count($wire->api());
                foreach ($wire->api() as $call) {
                    $this->assertSame('OWN01', self::carried($call, self::owned()), $state . ': ' . json_encode($way));
                    $kept++;
                }
            }
        }
        $this->assertSame($own, $kept);
        print("\nsecrets: the call's own " . $where . ' kept on ' . $kept . ' of ' . $own . " request(s)\n");
    }

    public function testWhatTheClientSetsGivesWayToACredentialTheClientHoldsAndToNothingElse(): void
    {
        $sent = $replaced = 0;
        $ways = array_map(fn ($way) => [$way, []], self::ways(self::owned(), 'OWN01'));
        // A query argument does as the client's own parameter.
        if ('query' === self::whereOf(self::owned())) {
            $ways[] = [[], [self::nameOf(self::owned()) => 'OWN01']];
        }
        foreach ([[], ['auth' => self::OFF]] as $auth) {
            foreach (['option', 'empty', 'key', 'token'] as $state) {
                foreach ($ways as [$way, $match]) {
                    [$wire, $client] = $this->chained($state, array_merge($auth, $way));
                    $this->operate($client, self::owned(), $match);

                    $held = [] === $auth && 'empty' !== $state;
                    $refused = $held && 'token' === $state;
                    $which = json_encode([$auth, $state, $way, $match]);
                    $this->assertCount($refused ? 2 : 0, $wire->token(), $which);
                    $this->assertCount($refused ? 2 : 1, $wire->api(), $which);
                    $pass = 'option' === $state ? 'PASS01' : '';
                    foreach ($wire->api() as $i => $call) {
                        $token = $refused ? 'ACCESS0' . (1 + $i) : 'HELDKEY01';
                        $value = $held ? $this->credential($token, $pass) : 'OWN01';
                        $this->assertSame($value, self::carried($call, self::owned()), $which);
                        $held ? $replaced++ : $sent++;
                    }
                    $this->assertTrue([] === $match || $held !== self::registered($client, 'OWN01'), $which);
                }
            }
        }
        $this->assertSame(9 * count($ways), $sent + $replaced);
        print("\nsecrets: the client's " . self::whereOf(self::owned()) . ' sent on ' . $sent
            . ' request(s), replaced on ' . $replaced . "\n");
    }

    // An uncached chain that no longer has the value: what gave way to it goes
    // out again. A project may start cache for every client, which would answer
    // the repeat.
    public function testWhatTheClientSetsGoesOutAgainWhereAnUncachedChainStopsAnswering(): void
    {
        foreach (self::ways(self::owned(), 'OWN01') as $way) {
            $value = 'REVOCABLE01';
            $wire = new ProjectNameSecretsWire();
            $client = $this->secretsClient($wire, $way + ['feature' => ['cache' => self::OFF, 'secrets' => [
                'active' => true,
                'cache' => false,
                'providers' => [$this->customProvider(function (string $id) use (&$value) {
                    return self::credid() === $id ? $value : null;
                })],
            ]]]);
            $this->operate($client, self::owned());
            $value = null;
            $this->operate($client, self::owned());
            $this->operate($client, self::owned());

            $this->assertSame([$this->credential('REVOCABLE01'), 'OWN01', 'OWN01'],
                array_map(fn ($call) => self::carried($call, self::owned()), $wire->api()), json_encode($way));
            $this->assertTrue(self::registered($client, 'OWN01'), json_encode($way));
            foreach ('cookie' === self::whereOf(self::owned()) ? $wire->api() : [] as $call) {
                $this->assertStringContainsString('theme=dark', implode('', self::valuesOf($call, 'cookie')));
            }
        }
    }

    // -----------------------------------------------------------------
    // The sets of schemes this SDK chooses between. Requests go through
    // `direct`, since resolution lives at the transport.

    private static array $seen = ['records' => 0, 'several' => 0, 'basic' => 0, 'signing' => 0,
        'first' => 0, 'refresh' => 0, 'credname' => 0, 'given' => 0, 'scope' => 0, 'again' => 0,
        'beside' => 0, 'gave' => 0, 'alone' => 0];

    // The kinds of scheme that send a key as given, and those that refresh a token.
    private const RAWKINDS = ['apikey', 'bearer'];
    private const REFRESHING = ['client', 'refresh'];

    // Printed only where a set test ran: a test run in a process of its own
    // tears its class down there too.
    private static bool $sets = false;

    public static function tearDownAfterClass(): void
    {
        if (!self::$sets) {
            return;
        }
        $seen = self::$seen;
        print("\nsecrets: sets asked the chain for " . $seen['records'] . ' record(s) of ' . $seen['several']
            . ' set(s) of several schemes, ' . $seen['basic'] . ' Basic set(s) and ' . $seen['signing']
            . " signing set(s), and spent the caller's token first in " . $seen['first'] . " client set(s)\n");
        print('secrets: refresh sets asked the chain for the refresh token by its own id in ' . $seen['refresh']
            . " set(s), and by the credential's name where that held none in " . $seen['credname'] . "\n");
        print('secrets: ' . $seen['given'] . ' value(s) given in code reached their own scheme, ' . $seen['scope']
            . " token request(s) carried their scheme's scope, and " . $seen['again']
            . " set(s) resolved in part were asked again\n");
        print("secrets: the caller's credential went out beside " . $seen['beside'] . ' set(s) resolved in part, gave way to '
            . $seen['gave'] . ' other set(s), and went out for ' . $seen['alone'] . " that resolved none\n");
    }

    private static function sets(): array
    {
        self::$sets = true;
        return array_values(array_filter(ProjectNameConfig::shared_config()['sets'] ?? [], 'is_array'));
    }

    private static function alone(string $kind): ?array
    {
        foreach (self::sets() as $set) {
            if (1 === count($set['scheme'] ?? []) && $kind === ($set['scheme'][0]['kind'] ?? null)) {
                return $set;
            }
        }
        return null;
    }

    // What a request carries under one scheme of a set, where that scheme places it.
    private static function carried(array $call, array $scheme): ?string
    {
        [$where, $name] = [self::whereOf($scheme), self::nameOf($scheme)];
        $found = 'header' === $where ? self::valuesOf($call, $name) : [];
        if ('query' === $where) {
            $at = strpos((string)$call['url'], '?');
            foreach (false === $at ? [] : explode('&', substr((string)$call['url'], $at + 1)) as $pair) {
                $kv = explode('=', $pair, 2);
                if ($name === rawurldecode($kv[0])) {
                    $found[] = rawurldecode($kv[1] ?? '');
                }
            }
        } elseif ('cookie' === $where) {
            foreach (explode(';', implode(', ', self::valuesOf($call, 'cookie'))) as $piece) {
                $kv = explode('=', trim($piece), 2);
                if ($name === $kv[0]) {
                    $found[] = $kv[1] ?? '';
                }
            }
        }
        return [] === $found ? null : implode(', ', $found);
    }

    private static function formed(array $scheme, string $value): string
    {
        $auth = is_array($scheme['auth'] ?? null) ? $scheme['auth'] : [];
        $prefix = 'header' === ($auth['in'] ?? 'header') && is_string($auth['prefix'] ?? null) ? $auth['prefix'] : '';
        return '' === $prefix ? $value : $prefix . ' ' . $value;
    }

    // The env name of a record, beneath ENVPREFIX.
    private static function envOf(string $id): string
    {
        return strtoupper(str_replace('.', '_', $id));
    }

    private static function holding(array $entries): array
    {
        $opts = [];
        foreach ($entries as [$id, $value]) {
            ProjectNameTestRunner::place($opts, ProjectNameSchema::option()[$id]['path'], $value);
        }
        return $opts;
    }

    // A set of several schemes, each of which sends a key as given.
    private static function keysOnly(array $set): bool
    {
        return 1 < count($set['scheme'] ?? []) && [] === array_filter($set['scheme'],
            fn ($x) => !in_array($x['kind'] ?? null, self::RAWKINDS, true));
    }

    private static function meetAsEnv(array $set): bool
    {
        $ids = ProjectNameTestRunner::setIds($set);
        return count(array_unique(array_map(fn ($id) => self::envOf($id), $ids))) < count($ids);
    }

    private static function exchangePath(array $exchange): string
    {
        $url = $exchange['url'] ?? null;
        return is_string($url) ? ltrim((string)parse_url($url, PHP_URL_PATH), '/') : 'auth/token';
    }

    // A live client of the set named, its transport the recorder. Not pinned:
    // the set is the subject.
    private function setClient(ProjectNameSecretsWire $wire, array $set, array $opts)
    {
        return $this->withSecrets(function (bool $adopt) use ($wire, $set, $opts) {
            $o = array_merge([
                'base' => 'http://sets.test/api',
                'system' => ['fetch' => $wire->fetch()],
                'auth' => ['scheme' => $set['name']],
            ], $opts);
            if ($adopt) {
                $o['extend'] = [new ProjectNameSecretsFeature()];
            }
            return ProjectNameTestRunner::extendedClient(ProjectNameTestRunner::atPath($o));
        });
    }

    public function testEachRecordOfASetOfSeveralSchemesIsAskedOfTheChainByItsOwnId(): void
    {
        // Records that meet as environment names are one variable there.
        $set = null;
        foreach (self::sets() as $s) {
            if (null === $set && self::keysOnly($s) && !self::meetAsEnv($s)) {
                $set = $s;
            }
        }
        if (null === $set) {
            $this->markTestSkipped('no set of this SDK sends several schemes that each place a key');
        }
        $ids = ProjectNameTestRunner::setIds($set);
        foreach ($ids as $i => $id) {
            $this->setenv(self::envOf($id), 'CHAINED0' . $i);
        }
        $wire = new ProjectNameSecretsWire();
        $res = $this->setClient($wire, $set, ['feature' => $this->secretsOpts()])->direct(['path' => '/thing']);
        $this->assertTrue(true === ($res['ok'] ?? null), 'direct refused: ' . (string)($res['err'] ?? ''));
        foreach ($set['scheme'] as $scheme) {
            $id = ProjectNameTestRunner::slotIds($scheme)[0];
            $this->assertSame(self::formed($scheme, 'CHAINED0' . array_search($id, $ids, true)),
                self::carried($wire->api()[0], $scheme), (string)$scheme['name']);
        }
        self::$seen['records'] += count($ids);
        self::$seen['several']++;
    }

    public function testFeatureSecretsNameIsRefusedWhereTheChosenSetAsksForSeveralRecords(): void
    {
        $set = null;
        foreach (self::sets() as $s) {
            if (null === $set && 1 < count($s['scheme'] ?? [])) {
                $set = $s;
            }
        }
        if (null === $set) {
            $this->markTestSkipped('every set of this SDK holds one scheme');
        }
        try {
            ProjectNameSDK::test(null, ProjectNameTestRunner::atPath([
                'auth' => ['scheme' => $set['name']],
                'feature' => $this->secretsOpts(['name' => 'zzname']),
            ]));
        } catch (ProjectNameError $err) {
            $this->assertSame('secrets_name', $err->sdk_code, $err->getMessage());
            $this->assertStringContainsString("'" . $set['name'] . "'", $err->getMessage());
            return;
        }
        $this->fail('a client naming its secret for a set of several schemes was built');
    }

    public function testABasicSetAsksTheChainForItsUserAndItsPasswordByTheirIds(): void
    {
        $set = self::alone('basic');
        if (null === $set) {
            $this->markTestSkipped('no set of this SDK sends HTTP Basic alone');
        }
        $scheme = $set['scheme'][0];
        [$user, $pass] = ProjectNameTestRunner::slotIds($scheme);
        $this->setenv(self::envOf($user), 'CHAINUSER01');
        $this->setenv(self::envOf($pass), 'CHAINPASS01');
        $wire = new ProjectNameSecretsWire();
        $res = $this->setClient($wire, $set, ['feature' => $this->secretsOpts()])->direct(['path' => '/thing']);
        $this->assertTrue(true === ($res['ok'] ?? null), 'direct refused: ' . (string)($res['err'] ?? ''));
        $this->assertSame(self::formed($scheme, base64_encode('CHAINUSER01:CHAINPASS01')),
            self::carried($wire->api()[0], $scheme));
        self::$seen['records'] += 2;
        self::$seen['basic']++;
    }

    public function testTheSignerAsksTheChainForItsKeyByEachRecordsId(): void
    {
        $set = self::alone('hmac');
        $features = ProjectNameConfig::shared_config()['feature'] ?? [];
        if (null === $set || !array_key_exists('hmac', $features)) {
            $this->markTestSkipped('no set of this SDK signs alone with the hmac feature generated');
        }
        $scheme = $set['scheme'][0];
        [$id, $secret] = ProjectNameTestRunner::slotIds($scheme);
        $header = strtolower((string)($scheme['hmac']['header'] ?? 'authorization'));
        $signed = [];
        $signedBy = function (array $opts) use ($set, $header, $features, &$signed): ?string {
            $sent = new \ArrayObject();
            $fetch = function (string $url, array $fetchdef) use ($sent, &$signed): array {
                $sent[] = array_change_key_case(is_array($fetchdef['headers'] ?? null) ? $fetchdef['headers'] : []);
                $signed[] = $fetchdef['headers'] ?? [];
                return [['status' => 200, 'statusText' => 'OK', 'headers' => ['content-type' => 'application/json'],
                    'json' => fn () => [], 'body' => '{}'], null];
            };
            $feature = array_merge($opts['feature'] ?? [], ['hmac' => ['active' => true]]);
            if (array_key_exists('test', $features)) {
                $feature['test'] = ['active' => false];
            }
            $client = $this->withSecrets(function (bool $adopt) use ($opts, $set, $fetch, $feature) {
                $o = array_merge($opts, [
                    'test' => ['active' => true],
                    'base' => 'http://sign.test', 'path' => ['prefix' => '', 'suffix' => ''],
                    'auth' => ['scheme' => $set['name']],
                    'system' => ['fetch' => $fetch, 'now' => 1664932648, 'nonce' => 'n0'],
                    'feature' => $feature,
                ]);
                if ($adopt && true === ($feature['secrets']['active'] ?? null)) {
                    $o['extend'] = [new ProjectNameSecretsFeature()];
                }
                return ProjectNameTestRunner::extendedClient(ProjectNameTestRunner::atPath($o));
            });
            $client->direct(['method' => 'GET', 'path' => '/thing']);
            $value = $sent[0][$header] ?? null;
            return is_string($value) ? $value : null;
        };

        $given = $signedBy(self::holding([[$id, 'SIGNID01'], [$secret, 'SIGNSECRET01']]));
        $this->setenv(self::envOf($id), 'SIGNID01');
        $this->setenv(self::envOf($secret), 'SIGNSECRET01');
        $chained = $signedBy(['feature' => $this->secretsOpts()]);
        // With the exchange on, the set has no scheme to place a refreshed token:
        // it refreshes none, and its request goes out signed as before.
        $exchanged = $signedBy(array_merge(self::holding([[$id, 'SIGNID01'], [$secret, 'SIGNSECRET01']]), [
            'refresh' => 'REFRESH01',
            'feature' => ['secrets' => ['active' => true, 'exchange' => ['active' => true]]],
        ]));
        $this->assertTrue(is_string($given) && '' !== $given, 'the signer signed nothing with its key given');
        $this->assertSame($given, $chained);
        $this->assertSame($given, $exchanged, 'with the exchange on, the signing set did not sign as without it');
        $beside = [];
        foreach ($signed as $headers) {
            foreach ($headers as $name => $value) {
                if ($header !== strtolower((string)$name) && ('authorization' === strtolower((string)$name)
                    || 1 === preg_match('/SIGNID01|SIGNSECRET01|ACCESS/', (string)$value))) {
                    $beside[] = $name;
                }
            }
        }
        $this->assertCount(3, $signed, 'expected one request of each client');
        $this->assertSame([], $beside, 'a header beside the signature carried a credential');
        print("\nsecrets: signed " . count($signed) . ' request(s) in ' . $header . ', ' . count($beside)
            . " credential header(s) beside it\n");
        self::$seen['records'] += 2;
        self::$seen['signing']++;
    }

    // As the auth step has it for the options' own credentials: what the caller
    // sets stands in for the scheme it names, and under the first set's name
    // gives way to another set the chain resolves.
    public function testWhatTheCallerSetsGoesOutBesideASetTheChainResolvesInPartAndNotBesideAnother(): void
    {
        // Where each scheme sends, and under what name, whatever a header's case.
        $names = fn (array $schemes): array => array_map(fn (array $x): string => self::whereOf($x) . ':'
            . ('header' === self::whereOf($x) ? strtolower(self::nameOf($x)) : self::nameOf($x)), $schemes);
        $raw = array_values(array_filter(self::sets(), fn ($s) => !self::meetAsEnv($s)
            && [] === array_diff(array_column($s['scheme'], 'kind'), self::RAWKINDS)));
        $several = array_filter($raw, fn ($s) => 1 < count($s['scheme']));
        $first = array_filter(self::sets()[0]['scheme'] ?? [], fn (array $x): bool => 'hmac' !== ($x['kind'] ?? null));
        $others = [] === $first ? [] : array_filter($raw,
            fn ($s) => $s !== self::sets()[0] && [] === array_intersect($names($first), $names($s['scheme'])));
        if ([] === $several && [] === $others) {
            $this->markTestSkipped('no set of this SDK leaves a name for the caller to set');
        }
        $send = function (array $set, array $scheme, array $way, array $ids): array {
            foreach ($ids as $id) {
                $this->setenv(self::envOf($id), 'CHAINED01');
            }
            $wire = new ProjectNameSecretsWire();
            $this->operate($this->setClient($wire, $set, $way + ['feature' => $this->secretsOpts()]), $scheme);
            foreach ($ids as $id) {
                $this->clearenv(self::envOf($id));
            }
            $this->assertCount(1, $wire->api(), (string)$set['name']);
            return $wire->api()[0];
        };

        foreach ($several as $set) {
            foreach ($set['scheme'] as $scheme) {
                $rest = array_filter($set['scheme'], fn ($x) => $x !== $scheme);
                $ids = array_merge(...array_map(fn ($x) => ProjectNameTestRunner::slotIds($x), array_values($rest)));
                foreach (self::ways($scheme, 'CALLER01') as $way) {
                    $call = $send($set, $scheme, $way, $ids);
                    $this->assertSame('CALLER01', self::carried($call, $scheme), $set['name'] . ': ' . json_encode($call));
                    foreach ($rest as $x) {
                        $this->assertSame(self::formed($x, 'CHAINED01'), self::carried($call, $x), (string)$x['name']);
                    }
                    self::$seen['beside']++;
                }
            }
        }
        foreach ($others as $set) {
            foreach ($first as $scheme) {
                foreach (self::ways($scheme, 'CALLER01') as $way) {
                    $which = $set['name'] . ': ' . json_encode($way);
                    $call = $send($set, $scheme, $way, ProjectNameTestRunner::setIds($set));
                    $this->assertNull(self::carried($call, $scheme), $which);
                    self::$seen['gave']++;
                    $this->assertSame('CALLER01', self::carried($send($set, $scheme, $way, []), $scheme), $which);
                    self::$seen['alone']++;
                }
            }
        }
    }

    public function testAClientSchemeSpendsTheCallersTokenFirstThenRefreshesWithItsDeclaredExchange(): void
    {
        $set = self::alone('client');
        if (null === $set || !isset($set['scheme'][0]['exchange'])) {
            $this->markTestSkipped('no set of this SDK sends a client credentials scheme with a declared exchange');
        }
        $scheme = $set['scheme'][0];
        $exchange = $scheme['exchange'];
        $wire = new ProjectNameSecretsWire();
        $wire->apistatus = [401, 200];
        $wire->tokenpath = self::exchangePath($exchange);
        $client = $this->setClient($wire, $set, array_merge(
            ['base' => 'http://grant.test/api'],
            self::holding([[$scheme['slot']['token'], 'CALLER01'], [$scheme['slot']['id'], 'CLIENT01'],
                [$scheme['slot']['secret'], 'SECRET01']]),
            ['feature' => ['secrets' => ['active' => true, 'providers' => [], 'exchange' => ['active' => true]]]]));

        $res = $client->direct(['path' => '/thing']);

        $this->assertTrue(true === ($res['ok'] ?? null), 'direct refused: ' . (string)($res['err'] ?? ''));
        $api = $wire->api();
        $this->assertCount(2, $api, 'expected the refused request and its retry');
        $this->assertSame(self::formed($scheme, 'CALLER01'), self::carried($api[0], $scheme));
        $this->assertSame(self::formed($scheme, 'ACCESS01'), self::carried($api[1], $scheme));
        $refreshed = $wire->token();
        $this->assertCount(1, $refreshed, 'expected one refresh, on the refusal');
        if (isset($exchange['url'])) {
            $this->assertSame($exchange['url'], $refreshed[0]['url']);
        }
        $this->assertStringStartsWith('grant_type=client_credentials', (string)$refreshed[0]['body']);
        $this->assertSame('Basic ' . base64_encode('CLIENT01:SECRET01'), $refreshed[0]['authz']);
        self::$seen['first']++;
    }

    public function testARefreshSchemeAsksTheChainForItsRefreshTokenByItsOwnIdThenByTheCredentialsName(): void
    {
        $set = self::alone('refresh');
        if (null === $set || !isset($set['scheme'][0]['exchange'])
            || !is_string($set['scheme'][0]['slot']['refresh'] ?? null)) {
            $this->markTestSkipped('no set of this SDK sends a refresh scheme with a declared exchange');
        }
        $scheme = $set['scheme'][0];
        $exchange = $scheme['exchange'];
        $field = is_string($exchange['request'] ?? null) ? $exchange['request'] : 'refresh_token';
        $refreshed = function (string $refresh) use ($set, $scheme, $exchange, $field): void {
            $wire = new ProjectNameSecretsWire();
            $wire->apistatus = [401, 200];
            $wire->tokenpath = self::exchangePath($exchange);
            $client = $this->setClient($wire, $set, array_merge(
                ['base' => 'http://grant.test/api'],
                self::holding([[$scheme['slot']['token'], 'CALLER01']]),
                ['feature' => $this->secretsOpts(['exchange' => ['active' => true]])]));

            $res = $client->direct(['path' => '/thing']);

            $this->assertTrue(true === ($res['ok'] ?? null), 'direct refused: ' . (string)($res['err'] ?? ''));
            $api = $wire->api();
            $this->assertCount(2, $api, 'expected the refused request and its retry');
            $this->assertSame(self::formed($scheme, 'CALLER01'), self::carried($api[0], $scheme));
            $this->assertSame(self::formed($scheme, 'ACCESS01'), self::carried($api[1], $scheme));
            $token = $wire->token();
            $this->assertCount(1, $token, 'expected one refresh, on the refusal');
            $this->assertSame($refresh, json_decode((string)$token[0]['body'], true)[$field] ?? null,
                (string)$token[0]['body']);
        };

        $this->setenv(self::envOf($scheme['slot']['refresh']), 'CHAINREFRESH01');
        $this->setenv(self::envOf($scheme['slot']['token']), 'WRONGREFRESH01');
        $refreshed('CHAINREFRESH01');
        self::$seen['refresh']++;

        // Where the chain holds it under the credential's name alone, as 5.1.0
        // asked for it, the exchange still finds it.
        $this->clearenv(self::envOf($scheme['slot']['refresh']));
        $this->setenv(self::envOf($scheme['slot']['token']), 'OLDREFRESH01');
        $refreshed('OLDREFRESH01');
        self::$seen['credname']++;
    }

    public function testEachValueGivenInCodeReachesItsOwnSchemeWhereTwoRecordsMeetAsEnvironmentNames(): void
    {
        $set = null;
        foreach (self::sets() as $s) {
            if (null === $set && self::keysOnly($s) && self::meetAsEnv($s)) {
                $set = $s;
            }
        }
        if (null === $set) {
            $this->markTestSkipped('no set of this SDK sends two keys whose records meet as environment names');
        }
        $ids = ProjectNameTestRunner::setIds($set);
        $wire = new ProjectNameSecretsWire();
        $res = $this->setClient($wire, $set, array_merge(
            self::holding(array_map(fn ($id, $i) => [$id, 'GIVEN0' . $i], $ids, array_keys($ids))),
            ['feature' => ['secrets' => ['active' => true, 'providers' => []]]]))->direct(['path' => '/thing']);
        $this->assertTrue(true === ($res['ok'] ?? null), 'direct refused: ' . (string)($res['err'] ?? ''));
        foreach ($set['scheme'] as $scheme) {
            $id = ProjectNameTestRunner::slotIds($scheme)[0];
            $this->assertSame(self::formed($scheme, 'GIVEN0' . array_search($id, $ids, true)),
                self::carried($wire->api()[0], $scheme), (string)$scheme['name']);
        }
        self::$seen['given'] += count($ids);
    }

    public function testEachClientSchemeAsksForItsTokenWithTheScopeItsOwnExchangeDeclares(): void
    {
        $sets = array_values(array_filter(self::sets(), fn ($s) => 1 === count($s['scheme'] ?? [])
            && 'client' === ($s['scheme'][0]['kind'] ?? null)
            && is_string($s['scheme'][0]['exchange']['scope'] ?? null)
            && '' !== $s['scheme'][0]['exchange']['scope']));
        if ([] === $sets) {
            $this->markTestSkipped('no set of this SDK sends a client scheme whose exchange declares a scope');
        }
        foreach ($sets as $set) {
            $scheme = $set['scheme'][0];
            $wire = new ProjectNameSecretsWire();
            $wire->tokenpath = self::exchangePath($scheme['exchange']);
            $client = $this->setClient($wire, $set, array_merge(
                ['base' => 'http://grant.test/api'],
                self::holding([[$scheme['slot']['id'], 'CLIENT01'], [$scheme['slot']['secret'], 'SECRET01']]),
                ['feature' => ['secrets' => ['active' => true, 'providers' => [], 'exchange' => ['active' => true]]]]));

            $res = $client->direct(['path' => '/thing']);

            $this->assertTrue(true === ($res['ok'] ?? null),
                $set['name'] . ': direct refused: ' . (string)($res['err'] ?? ''));
            $refreshed = $wire->token();
            $this->assertCount(1, $refreshed, $set['name'] . ': expected one refresh');
            parse_str((string)$refreshed[0]['body'], $form);
            $this->assertSame($scheme['exchange']['scope'], $form['scope'] ?? null,
                $set['name'] . ': ' . (string)$refreshed[0]['body']);
            self::$seen['scope']++;
        }
    }

    public function testASetTheChainResolvesInPartIsAskedAgainOnTheNextRequest(): void
    {
        $sets = array_values(array_filter(self::sets(), fn ($s) => 2 === count($s['scheme'] ?? [])
            && [] !== array_filter($s['scheme'], fn ($x) => in_array($x['kind'] ?? null, self::REFRESHING, true)
                && isset($x['exchange']))
            && [] !== array_filter($s['scheme'], fn ($x) => in_array($x['kind'] ?? null, self::RAWKINDS, true))));
        if ([] === $sets) {
            $this->markTestSkipped('no set of this SDK sends a key beside a scheme that refreshes its token');
        }
        foreach ($sets as $set) {
            $refresher = array_values(array_filter($set['scheme'],
                fn ($x) => in_array($x['kind'] ?? null, self::REFRESHING, true)))[0];
            $key = array_values(array_filter($set['scheme'],
                fn ($x) => in_array($x['kind'] ?? null, self::RAWKINDS, true)))[0];
            $keyenv = self::envOf(ProjectNameTestRunner::slotIds($key)[0]);
            $given = 'client' === $refresher['kind']
                ? [[$refresher['slot']['id'], 'CLIENT01'], [$refresher['slot']['secret'], 'SECRET01']]
                : [[$refresher['slot']['refresh'], 'REFRESH01']];
            $wire = new ProjectNameSecretsWire();
            $wire->tokenpath = self::exchangePath($refresher['exchange']);
            $this->clearenv($keyenv);
            $client = $this->setClient($wire, $set, array_merge(
                ['base' => 'http://grant.test/api'],
                self::holding($given),
                ['feature' => $this->secretsOpts(['exchange' => ['active' => true]])]));

            $first = $client->direct(['path' => '/one']);
            $this->setenv($keyenv, 'LATEKEY01');
            $second = $client->direct(['path' => '/two']);

            $this->assertTrue(true === ($first['ok'] ?? null),
                $set['name'] . ': direct refused: ' . (string)($first['err'] ?? ''));
            $this->assertTrue(true === ($second['ok'] ?? null),
                $set['name'] . ': direct refused: ' . (string)($second['err'] ?? ''));
            $api = $wire->api();
            $this->assertCount(2, $api, $set['name'] . ': expected two requests');
            $this->assertNull(self::carried($api[0], $key), (string)$set['name']);
            $this->assertSame(self::formed($key, 'LATEKEY01'), self::carried($api[1], $key),
                $set['name'] . ': the second request');
            $this->assertSame(self::formed($refresher, 'ACCESS01'), self::carried($api[1], $refresher),
                (string)$set['name']);
            self::$seen['again']++;
        }
    }
}

// A one-request-at-a-time HTTP stand-in, run as a child `php -S` process:
// the raw-fallback exchange has to be exercised over REAL HTTP (that is the
// whole point of the lane), and PHP has no threads to serve it in-process.
// Answers the token endpoint with an access token and every other path with
// an empty JSON body, recording what each request carried.
class ProjectNameSecretsHttpStub
{
    private mixed $proc = null;
    private string $dir = '';
    private int $port = 0;

    // What the server recorded, READ OFF DISK BY stop() before the temp
    // directory goes: the assertions run after the `finally`, and a stub
    // that cleans up after itself has no files left to answer from.
    private ?string $refresh = null;
    private ?string $auth = null;

    public function __construct(private ?string $router = null)
    {
    }

    public function start(): int
    {
        $this->dir = sys_get_temp_dir() . '/secrets-stub-' . bin2hex(random_bytes(6));
        if (!@mkdir($this->dir, 0700, true)) {
            $this->dir = '';
            return 0;
        }

        $router = $this->router ?? <<<'ROUTER'
<?php
$dir = __DIR__;
$path = parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH) ?? '/';
if (str_ends_with($path, '/auth/token')) {
    $raw = file_get_contents('php://input');
    $parsed = json_decode((string)$raw, true);
    file_put_contents($dir . '/refresh.txt',
        is_array($parsed) ? (string)($parsed['refresh_token'] ?? '') : '');
    header('content-type: application/json');
    echo '{"access_token": "RAWTOK01"}';
    return;
}
$seen = ['uri' => (string)($_SERVER['REQUEST_URI'] ?? '/')];
foreach ($_SERVER as $k => $v) {
    if ('CREDKEY' === $k) { $seen['header'] = (string)$v; }
    if ('HTTP_COOKIE' === $k) { $seen['cookie'] = (string)$v; }
}
file_put_contents($dir . '/auth.txt', json_encode($seen));
header('content-type: application/json');
echo '{}';
ROUTER;
        // The server sees the credential header under its CGI name.
        $router = str_replace('CREDKEY', 'HTTP_' . strtoupper(
            str_replace('-', '_', ProjectNameSecretsWire::credname())), $router);
        file_put_contents($this->dir . '/router.php', $router);

        // A free port: bind, read it, release it. The window between release
        // and the server's own bind is the usual small race, and a failure
        // to come up skips the test rather than failing it.
        $probe = @stream_socket_server('tcp://127.0.0.1:0', $errno, $errstr);
        if (false === $probe) {
            $this->stop();
            return 0;
        }
        $name = stream_socket_get_name($probe, false);
        fclose($probe);
        $port = (int)substr((string)$name, (int)strrpos((string)$name, ':') + 1);
        if (0 === $port) {
            $this->stop();
            return 0;
        }

        // An ARRAY command, never a string. proc_open runs a STRING through
        // `/bin/sh -c`, and the process it then hands back is the SHELL:
        // proc_terminate would signal that, leaving `php -S` alive as an
        // orphan holding the port - and, under `make test | tee` or any CI
        // log capture, holding the pipe open so the run never ends. The
        // array form execs the binary directly, so the child this object
        // holds IS the server.
        $cmd = [PHP_BINARY, '-S', '127.0.0.1:' . $port, $this->dir . '/router.php'];
        // Every child descriptor is a FILE, never a pipe: a pipe end the
        // parent never drains is a stall waiting to happen, and a test
        // harness that captures output must not end up waiting on the
        // server's.
        $pipes = [];
        // Windows names its null device NUL, and has no /dev/null to open.
        $null = '\\' === DIRECTORY_SEPARATOR ? 'NUL' : '/dev/null';
        $this->proc = @proc_open($cmd, [
            0 => ['file', $null, 'r'],
            1 => ['file', $this->dir . '/out.log', 'a'],
            2 => ['file', $this->dir . '/err.log', 'a'],
        ], $pipes, $this->dir);

        if (!is_resource($this->proc)) {
            $this->stop();
            return 0;
        }

        for ($i = 0; $i < 100; $i++) {
            $sock = @stream_socket_client('tcp://127.0.0.1:' . $port, $e1, $e2, 0.2);
            if (false !== $sock) {
                fclose($sock);
                $this->port = $port;
                return $port;
            }
            usleep(50000);
        }

        $this->stop();
        return 0;
    }

    // Stop the server and leave NOTHING behind - no process, no directory.
    // Called from the test's `finally` and from every failure path in
    // start(), which markTestSkipped() unwinds past before any `finally`
    // exists.
    public function stop(): void
    {
        // Read the recording out first: the files are about to go.
        $this->refresh = $this->slurp('refresh.txt') ?? $this->refresh;
        $this->auth = $this->slurp('auth.txt') ?? $this->auth;

        if (is_resource($this->proc)) {
            proc_terminate($this->proc);
            // proc_close REAPS the child, so the process is gone (not a
            // zombie) by the time this returns.
            proc_close($this->proc);
            $this->proc = null;
        }

        if ('' !== $this->dir) {
            foreach ((array)@scandir($this->dir) as $f) {
                if ('.' !== $f && '..' !== $f) {
                    @unlink($this->dir . '/' . $f);
                }
            }
            @rmdir($this->dir);
        }
    }

    // Did stop() actually stop it? The two observable traces a leak leaves:
    // the port still answering (an orphaned server), and the temp directory
    // still on disk. Asserted by the test, so a stub that goes back to
    // leaking fails the suite instead of quietly filling /tmp and hanging
    // every piped run.
    public function leak(): ?string
    {
        if ('' !== $this->dir && is_dir($this->dir)) {
            return 'temp directory still on disk: ' . $this->dir;
        }

        if (0 === $this->port) {
            return null;
        }

        // The listener can take a moment to go after SIGTERM; a still-open
        // port after that is an orphan, not a race.
        for ($i = 0; $i < 40; $i++) {
            $sock = @stream_socket_client('tcp://127.0.0.1:' . $this->port, $e1, $e2, 0.2);
            if (false === $sock) {
                return null;
            }
            fclose($sock);
            usleep(50000);
        }

        return 'a server is still listening on 127.0.0.1:' . $this->port;
    }

    // A file beside the router, which a custom router reads or writes.
    public function put(string $file, string $text): void
    {
        file_put_contents($this->dir . '/' . $file, $text);
    }

    public function read(string $file): ?string
    {
        return $this->slurp($file);
    }

    public function refresh(): ?string
    {
        return $this->slurp('refresh.txt') ?? $this->refresh;
    }

    // The credential the request carried where the scheme places it.
    public function auth(): ?string
    {
        $seen = json_decode((string)($this->slurp('auth.txt') ?? $this->auth), true);
        if (!is_array($seen)) {
            return null;
        }
        $headers = array_key_exists('header', $seen)
            ? [ProjectNameSecretsWire::credname() => $seen['header']] : [];
        if (array_key_exists('cookie', $seen)) {
            $headers['cookie'] = $seen['cookie'];
        }
        return ProjectNameSecretsWire::placed($seen['uri'] ?? null, $headers);
    }

    private function slurp(string $file): ?string
    {
        if ('' === $this->dir) {
            return null;
        }
        $out = @file_get_contents($this->dir . '/' . $file);
        return false === $out ? null : $out;
    }
}
