<?php
declare(strict_types=1);

// ProjectName SDK secrets feature

require_once __DIR__ . '/BaseFeature.php';
require_once __DIR__ . '/../utility/Fetcher.php';
require_once __DIR__ . '/../utility/Media.php';
require_once __DIR__ . '/../utility/Option.php';
require_once __DIR__ . '/../utility/Origin.php';
require_once __DIR__ . '/../utility/PrepareHeaders.php';
require_once __DIR__ . '/../utility/PrepareAuth.php';
require_once __DIR__ . '/secrets/sekreto/src/Sekreto.php';

// A custom provider given as a MAP of callables, adapted to the object
// shape sekreto's chain reads.
//
// ts accepts `{ lookup() {...}, describe() {...} }` verbatim because a JS
// object literal survives the options clone with its functions intact.
// PHP's `Struct::clone` flattens a class INSTANCE to a stdClass (methods
// lost) while CLOSURES survive, so the array-of-callables IS the shape that
// reaches this feature - the exact parallel of the ts contract, and the
// same adaptation py's `_LiveProvider` makes for the same reason.
//
// php's Provider is a NOMINAL interface, unlike go's structural one, so a
// provider written as a real class must `implements \Voxgig\Sekreto\Provider`
// and be handed in a way the clone cannot flatten (sekreto's own
// ProviderSpec array is the portable route).
class ProjectNameSecretsMapProvider implements \Voxgig\Sekreto\Provider
{
    /** @var array<string,mixed> */
    private array $spec;

    /** @param array<string,mixed> $spec */
    public function __construct(array $spec)
    {
        $this->spec = $spec;
    }

    public function lookup(string $name): ?string
    {
        // MISS vs ERROR is the caller's to signal: anything but a string is
        // a miss, and a THROW propagates as the provider error it is.
        $found = ($this->spec['lookup'])($name);
        return is_string($found) ? $found : null;
    }

    public function describe(): string
    {
        $describe = $this->spec['describe'] ?? null;
        if (is_callable($describe)) {
            $out = $describe();
            return is_string($out) ? $out : 'custom';
        }
        return 'custom';
    }
}

// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The php port of
// tm/ts/src/feature/secrets/SecretsFeature.ts - same contract, php idiom,
// and structurally go's (tm/go/feature/secrets_feature.go), for the reason
// spelled out under RESOLUTION LIVES AT THE TRANSPORT below.
//
// The SDK's `apikey` option keeps exactly its old meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the apikey is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - a provider named 'options' - so an explicit value always
// wins, by sekreto's own first-hit rule rather than by special-case logic.
// When the option is unset, the remaining providers (env, dotenv, a vault)
// are asked in order, and moving a credential from code to a vault becomes
// a configuration change.
//
// RESOLUTION LIVES AT THE TRANSPORT, not in the PreSpec hook. `direct()`
// and `graphql()` reach the wire through ProjectNameSDK::raw_request, which
// runs NO feature hooks at all - its own comment says so - so a hook-only
// design would leave the raw paths silently unauthenticated, and would have
// no way to refuse them when the chain is broken. The transport is the ONE
// seam every wire path crosses (utility/MakeRequest.php and Main's
// raw_request both call `$utility->fetcher`), so the wrapper installed in
// init() resolves there, rewrites the credential prepare_auth placed,
// and refuses the request outright when a provider errors.
//
// MISS vs ERROR (sekreto's invariant): a provider MISS falls through - the
// op proceeds, unauthenticated if nothing else supplies a credential. A
// provider ERROR (unreachable vault, bad credentials) must FAIL the op: a
// broken vault never degrades into an unauthenticated request. The wrapper
// answers `[null, $ctx->make_error('secrets_provider', ...)]`, which the
// entity pipeline turns into a thrown ProjectNameError and the raw paths
// report as `['ok' => false, 'err' => ...]`.
//
// EXCHANGE: some APIs will not take a long-lived credential at all. What
// the chain resolves is then a REFRESH token, which refreshes a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when a
// response status in `exchange.statuses` (401) says it is spent the wrapper
// refreshes it and retries the same request once. Test mode refreshes nothing
// and answers with a deterministic fake token.
class ProjectNameSecretsFeature extends ProjectNameBaseFeature
{
    private const REDIRECT_MAX = 5;

    private const GRANT_CLIENT = 'client_credentials';

    // An env store holds these as CLIENT_ID and CLIENT_SECRET.
    private const CLIENT_ID = 'client.id';
    private const CLIENT_SECRET = 'client.secret';

    private mixed $client = null;

    /** @var array<string,mixed> */
    private array $options = [];

    // What prepare_auth places: the config declares auth only where it places
    // a credential, and the client's set gives each scheme's kind and placement.
    private bool $declared = false;
    private array $schemes = [];
    private ?array $target = null;
    private bool $lone = true;
    private bool $basic = false;
    private string $where = 'header';
    private string $credname = 'Authorization';
    private string $prefix = '';
    private ?string $tokenid = null;

    // The chain's name for each record the set sends, by the record's id, and
    // the records whose value a scheme sends as its credential.
    /** @var array<string,string> */
    private array $names = [];
    /** @var array<int,string> */
    private array $sends = [];
    /** @var array<string,?string> */
    private array $held = [];

    private string $secretname = '';
    private string $refreshname = '';
    private array $clientnames = [self::CLIENT_ID, self::CLIENT_SECRET];
    private bool $cache = true;
    private ?\Voxgig\Sekreto\Sekreto $sekreto = null;
    private ?\Throwable $initerr = null;

    // Exchange state: null config when off, so every later decision is a
    // null check; `$stored` is the refresh token the chain gave last,
    // `$refresh` the one the next refresh sends, and the client grant holds
    // the client's pair instead. `$renewat` is when a token that stated its
    // life is refreshed again, in epoch seconds.
    private ?array $exchange = null;
    private ?string $stored = null;
    private ?string $refresh = null;
    private ?string $clientid = null;
    private ?string $clientsecret = null;
    private ?float $renewat = null;

    // The RESOLVED credential, held in FEATURE STATE and injected into each
    // request at the transport seam - NEVER written into the client's
    // options map. That is go's construction (secrets_feature.go `cred`)
    // and the one this port follows.
    //
    // Publishing it to `$client->options` was tried and REMOVED. It cannot
    // deliver what it promises: resolution only ever happens when a request
    // crosses the transport, so a fresh client's `prepare(...)` is
    // unauthenticated anyway, and a BROKEN chain publishes nothing at all -
    // `prepare(...)` then hands back a request with no credential AND no
    // error, the silent authenticate-as-nobody shape this feature exists to
    // prevent. What it does deliver is the cost: the vault secret parked in
    // a map every consumer can read and `$client->options` hands out, even
    // when `auth: null` says no credential may be sent at all.
    //
    // So `prepare(...)` reflects the OPTIONS, as it always has: an explicit
    // `apikey` shows up there, a chain-resolved one does not. Everything
    // the SDK itself sends - entity ops, direct, graphql, exchange retries -
    // crosses the transport and carries the credential.
    private string $cred = '';
    private bool $resolved = false;

    // The root context, whose secret registry every value this feature
    // resolves or refreshes goes into.
    private ?ProjectNameContext $rootctx = null;

    public function __construct()
    {
        parent::__construct();
        $this->version = '0.1.0';
        $this->name = 'secrets';
        // Inactive until init (feature_init only fires init when active).
        $this->active = false;
    }

    // Sync by feature contract: build the chain, never look anything up
    // here.
    public function init(ProjectNameContext $ctx, array $options): void
    {
        $this->client = $ctx->client;
        $this->options = $options;
        $this->active = ($options['active'] ?? null) === true;
        $this->rootctx = $ctx;

        // With auth on or off. A refreshed token goes to the scheme that refreshes its token,
        // else to the set's first that sends a credential.
        $set = ProjectNameOption::declaredSet($ctx);
        $this->schemes = array_values(array_filter(is_array($set['scheme'] ?? null) ? $set['scheme'] : [],
            'is_array'));
        $this->target = null;
        foreach ($this->schemes as $s) {
            $this->target = $this->target ?? ($this->name === ($s['feature'] ?? null) ? $s : null);
        }
        foreach ($this->schemes as $s) {
            $this->target = $this->target ?? ('hmac' !== ($s['kind'] ?? null) ? $s : null);
        }
        $this->lone = 1 === count($this->schemes);
        $this->declared = is_array(ProjectNameOption::configOption($ctx, ProjectNameOption::entry('auth')));
        $this->basic = 'basic' === ($this->target['kind'] ?? null);
        $where = $this->target['auth']['in'] ?? null;
        $this->where = 'query' === $where || 'cookie' === $where ? $where : 'header';
        $this->credname = self::str($this->target['auth']['name'] ?? null, 'Authorization');
        $prefix = $this->target['auth']['prefix'] ?? null;
        $this->prefix = is_string($prefix) ? $prefix : '';
        $this->tokenid = ProjectNameOption::slotId($this->target);

        if (!$this->active) {
            return;
        }

        // The provider chain is asked for each credential by its option's id, or
        // for the one of a set of one scheme by the name the caller gives.
        $named = is_string($options['name'] ?? null) && '' !== $options['name'] ? $options['name'] : null;
        $nameOf = fn (array $scheme, string $id): string =>
            $this->lone && null !== $named && $id === ProjectNameOption::slotId($scheme) ? $named : $id;
        $this->secretname = null === $this->target || null === $this->tokenid ? ($named ?? '')
            : $nameOf($this->target, $this->tokenid);
        // A refresh token is asked for by its record's id, else the credential's name.
        $refreshid = $this->name === ($this->target['feature'] ?? null) ? ($this->target['slot']['refresh'] ?? null) : null;
        $this->refreshname = !is_string($refreshid) ? $this->secretname
            : ($this->lone && null !== $named ? $named : $refreshid);
        $this->cache = ($options['cache'] ?? null) !== false;

        $xopts = is_array($options['exchange'] ?? null) ? $options['exchange'] : [];

        // Exchange config, normalised once. A set with no scheme to place a
        // refreshed token refreshes none.
        if (null !== $this->target && ($xopts['active'] ?? null) === true) {
            $statuses = [];
            if (is_array($xopts['statuses'] ?? null)) {
                foreach ($xopts['statuses'] as $s) {
                    if (is_numeric($s)) {
                        $statuses[] = (int)$s;
                    }
                }
            }
            if (0 === count($statuses)) {
                $statuses = [401];
            }
            $this->exchange = [
                'grant' => self::GRANT_CLIENT === ($xopts['grant'] ?? null)
                    ? self::GRANT_CLIENT : 'refresh_token',
                'path' => self::str($xopts['path'] ?? null, 'auth/token'),
                'url' => self::str($xopts['url'] ?? null, ''),
                'method' => self::str($xopts['method'] ?? null, 'POST'),
                'request' => self::str($xopts['request'] ?? null, 'refresh_token'),
                'response' => self::str($xopts['response'] ?? null, 'access_token'),
                'scope' => is_string($xopts['scope'] ?? null) ? $xopts['scope'] : '',
                'statuses' => $statuses,
                'retries' => is_numeric($xopts['retries'] ?? null) ? (int)$xopts['retries'] : 1,
                'redirect' => 'same-origin' === ($xopts['redirect'] ?? null) ? 'same-origin' : 'refuse',
            ];
        }

        // The explicit credentials, where set, are the first store in the
        // chain.
        //
        // WHICH options those are depends on the exchange. Without one, each
        // record of the set is resolved as the transport sends it. With one,
        // the scheme that refreshes its token is asked for what refreshes it instead - a
        // REFRESH token, or the client grant's id and secret - and its
        // credential option is left alone to serve as the starting access
        // token (see hold).
        $values = [];
        $give = function (string $name, mixed $value) use (&$values): void {
            if (is_string($value) && '' !== $value) {
                $this->_register($value);
                if ('' !== $name) {
                    $values[$name] = $value;
                }
            }
        };
        $value = fn (mixed $id): mixed =>
            is_string($id) ? ProjectNameOption::option($ctx, ProjectNameOption::entry($id)) : null;

        foreach ($this->schemes as $scheme) {
            if (null !== $this->exchange && $scheme === $this->target) {
                continue;
            }
            $ids = $this->name === ($scheme['feature'] ?? null) ? [ProjectNameOption::slotId($scheme)]
                : array_values(is_array($scheme['slot'] ?? null) ? $scheme['slot'] : []);
            foreach ($ids as $id) {
                if (is_string($id) && !array_key_exists($id, $this->names)) {
                    $this->names[$id] = $nameOf($scheme, $id);
                    $give($nameOf($scheme, $id), $value($id));
                    if ($id === ProjectNameOption::slotId($scheme)) {
                        $this->sends[] = $id;
                    }
                }
            }
        }

        // The exchange reads the records of the scheme it refreshes for, where the
        // set has one, else the feature's own options.
        $slot = $this->slot();
        if (null !== $this->exchange && self::GRANT_CLIENT === $this->exchange['grant']) {
            $this->clientnames = [$slot['id'] ?? self::CLIENT_ID, $slot['secret'] ?? self::CLIENT_SECRET];
            $give($this->clientnames[0], isset($slot['id']) ? $value($slot['id']) : ($xopts['clientid'] ?? null));
            $give($this->clientnames[1],
                isset($slot['secret']) ? $value($slot['secret']) : ($xopts['clientsecret'] ?? null));
            if (isset($slot['scope'])) {
                $scope = $value($slot['scope']);
                $this->exchange['scope'] = null === $scope ? '' : (string)$scope;
            }
        } elseif (null !== $this->exchange) {
            $give($this->refreshname, isset($slot['refresh']) ? $value($slot['refresh']) : ($xopts['refresh'] ?? null));
        }

        try {
            $specs = [];

            if (0 < count($values)) {
                $specs[] = new ProjectNameSecretsMapProvider([
                    'lookup' => fn (string $name): ?string => $values[$name] ?? null,
                    'describe' => fn (): string => 'options',
                ]);
            }

            $providers = $options['providers'] ?? null;
            if (is_array($providers)) {
                foreach ($providers as $p) {
                    $specs[] = self::provider_entry($p);
                }
            }

            $this->sekreto = new \Voxgig\Sekreto\Sekreto([
                'providers' => $specs,
                'plugins' => $this->plugins(),
                'cache' => $this->cache,
                // A vault provider's own requests meet the GET-only guard too.
                'refuse' => static fn (string $method, string $url): ?ProjectNameError =>
                    ProjectNameFetcher::getOnlyRefusal($url, $method),
            ]);
        } catch (\Throwable $e) {
            // A misconfigured chain must not degrade into unauthenticated
            // requests: remember the failure and let the transport gate
            // below refuse every send. (init cannot throw - the constructor
            // would take the whole client down for a fault the caller can
            // only see at request time anyway.)
            $this->initerr = $e;
            $this->sekreto = null;
        }

        // What prepare_auth and the signer read through heldOption, and a seam
        // for callers wanting the live Sekreto without walking $sdk->features.
        $ctx->client->_secrets = $this;

        // Wrap the transport UNCONDITIONALLY while active - including after
        // an init failure, which is exactly when the gate matters most. The
        // exchange additionally needs to SEE responses (a spent token is
        // only ever discovered from one), and this is the one place a
        // response can be seen and the request tried again.
        $utility = $ctx->utility;
        $inner = $utility->fetcher;

        $utility->fetcher = function (ProjectNameContext $ctx2, string $url, array $fetchdef) use ($inner): array {
            return $this->transport($ctx2, $url, $fetchdef, $inner);
        };
    }

    // The LIVE Sekreto instance, for callers who want arbitrary secrets or
    // redaction:
    //
    //   $sdk->_secrets->sekreto()->get('db.password')
    //   $sdk->_secrets->sekreto()->redact($logline)
    //
    // Never a clone: sekreto holds provider state (caches, vault leases)
    // that has to stay live to be worth anything.
    public function sekreto(): ?\Voxgig\Sekreto\Sekreto
    {
        return $this->sekreto;
    }

    // What the chain resolved for a record, or the token the exchange holds
    // (empty when none) - the state the transport injects. Tests and callers
    // read it here rather than inferring it.
    public function credential(?string $id = null): string
    {
        return null === $id || $id === $this->tokenid ? $this->cred : ($this->held[$id] ?? '');
    }

    // Every value this feature resolves or refreshes is a secret the SDK handles,
    // and none arrives under an option key the intake registration saw.
    private function _register(mixed $value): void
    {
        $ctx = $this->rootctx;
        if (null !== $ctx && null !== $ctx->utility && is_callable($ctx->utility->clean_add)) {
            ($ctx->utility->clean_add)($ctx, $value);
        }
    }

    // transport wraps whatever transport was current at init.
    public function transport(ProjectNameContext $ctx, string $url, array $fetchdef, mixed $inner): array
    {
        if (null !== ProjectNameOrigin::bareOf($ctx, $url, $fetchdef)) {
            return $inner($ctx, $url, $fetchdef);
        }

        // A call that passes the client's one credential itself needs nothing
        // resolved or refreshed for it.
        $own = ProjectNameTransfer::of($ctx, $fetchdef)['names'] ?? ProjectNamePrepareHeaders::ownNames($ctx);
        $owned = null !== $this->target && $this->owns($own, $this->target);
        if (null === $this->initerr && $this->lone && $owned) {
            ProjectNamePrepareHeaders::registerQuery($this->rootctx, $url);
            return $inner($ctx, $url, $fetchdef);
        }

        $before = array_filter($this->schemes, fn (array $scheme): bool => null !== $this->value($scheme));

        // Fail-closed, at the ONE seam every wire path crosses. Entity ops,
        // direct, graphql and the exchange retries all come through here,
        // so resolving HERE is what gives the raw paths - which run no
        // feature hooks at all - the same credential the entity pipeline
        // gets. A provider ERROR refuses the request with the provider's
        // own message; never an unauthenticated send.
        $err = $this->resolve();
        if ($err instanceof ProjectNameError) {
            return [null, $err];
        }
        if (null !== $err) {
            return [null, $ctx->make_error('secrets_provider', $err->getMessage())];
        }

        $this->renew();

        // Inject each resolved credential into THIS request, where
        // prepare_auth placed it, from the same options auth.prefix so the
        // two cannot drift. With the feature active the chain is the
        // authority: an uncached miss after an earlier hit (a revoked secret)
        // must stop transmitting the value the previous hit put there.
        $url = $this->place_all($ctx, $own, $before, $url, $fetchdef);
        ProjectNamePrepareHeaders::registerQuery($this->rootctx, $url);

        // A refusal of the call's own credential is not one of an expired token.
        if (null === $this->exchange || $owned) {
            return $inner($ctx, $url, $fetchdef);
        }

        return $this->with_refresh($ctx, $url, $fetchdef, $inner);
    }

    // One resolution, reused by every later request while caching is on
    // (`cache: false` means every request asks the chain again). A FAILURE
    // is never cached, so a transient vault outage does not poison the
    // client after the vault recovers.
    //
    // A MISS is not cached either, however caching is set. That rule is
    // sekreto's, not this feature's: `A miss is never cached: the next read
    // asks again`, in sekreto's own source. Caching a settled miss here
    // would override that from the layer above, and a secret provisioned
    // after startup - a mounted file, a policy granted a minute late -
    // would never be picked up for the life of the client. `cache` is about
    // caching a HIT; it was never a promise to keep saying no.
    //
    // Answers the error rather than throwing it: the caller is the
    // transport gate, whose contract is a [value, err] pair.
    public function resolve(): ?\Throwable
    {
        if (null !== $this->initerr) {
            return $this->initerr;
        }
        if ($this->resolved) {
            return null;
        }

        try {
            $hit = $this->resolve_once();
        } catch (\Throwable $e) {
            return $e;
        }

        if ($this->cache && $hit) {
            $this->resolved = true;
        }

        return null;
    }

    // Resolve once, answering whether a credential came out of it. That
    // bool is the whole of what resolve() needs to tell a cacheable HIT
    // from a miss it must not cache.
    private function resolve_once(): bool
    {
        if (null === $this->sekreto || !$this->authon()) {
            return false;
        }

        // Miss-vs-error: `try` answers null for "no store has it" and
        // THROWS for "a store could not answer" - only the miss falls
        // through. A credential each scheme sends decides the hit.
        $hit = true;
        foreach ($this->names as $id => $name) {
            $this->held[(string)$id] = $this->secret($name);
            if (in_array((string)$id, $this->sends, true) && null === $this->held[(string)$id]) {
                $hit = false;
            }
        }

        // The client-credentials grant asks the chain for the client's pair.
        if (null !== $this->exchange && self::GRANT_CLIENT === $this->exchange['grant']) {
            $this->clientid = $this->secret($this->clientnames[0]);
            $this->clientsecret = $this->secret($this->clientnames[1]);
            return $this->hold() && $hit;
        }

        if (null === $this->exchange) {
            // An UNCACHED miss after an earlier hit is a revocation: the
            // chain now says no provider has the secret, so the resolved
            // value must not keep going out on the wire. (An explicit
            // credential OPTION is never lost here - it seats FIRST in the
            // chain, so the chain HITS while one is set and the miss branch
            // is unreachable.)
            $this->setcred(null === $this->tokenid ? null : ($this->held[$this->tokenid] ?? null));
            return $hit;
        }

        $found = $this->secret($this->refreshname);
        if (null === $found && '' !== $this->secretname && $this->secretname !== $this->refreshname) {
            $found = $this->secret($this->secretname);
        }

        // Exchanging: the chain resolves the REFRESH token. A miss is not
        // fatal: an explicit `apikey` may hold a usable access token. A chain
        // that answers as before leaves the token an exchange gave in place
        // of it.
        if ($found !== $this->stored) {
            $this->stored = $found;
            $this->refresh = $found;
        }

        return $this->hold() && $hit;
    }

    private function secret(string $name): ?string
    {
        $found = $this->sekreto->try($name);
        if (!is_string($found)) {
            $found = null;
        }
        $this->_register($found);
        return $found;
    }

    private function hold(): bool
    {
        $cred = $this->cred;
        if ('' === $cred) {
            $starting = null === $this->tokenid ? null : $this->opt($this->tokenid);
            $cred = is_string($starting) ? $starting : '';
            if ('' !== $cred) {
                $this->setcred($cred);
            }
        }

        if ('' !== $cred) {
            // A starting access token was supplied. Spend it: if it is
            // stale the API answers with an expiry status and the wrapper
            // refreshes it, which is the same path expiry takes anyway.
            return true;
        }

        $this->refreshNow();

        return true;
    }

    // A token past the life its refresh stated is replaced before it is
    // sent. A failed refresh leaves it held for the API to judge, as a
    // failed refresh on a refusal does.
    private function renew(): void
    {
        if (null === $this->renewat || microtime(true) < $this->renewat) {
            return;
        }
        try {
            $this->refreshNow();
        } catch (\Throwable $e) {
        }
    }

    // Refresh the token and try the request again when the API says the current
    // one is spent.
    //
    // The retry places the credential again, because the synchronous
    // prepare_auth placed it before this request left, and it carries the
    // token that just failed.
    private function with_refresh(ProjectNameContext $ctx, string $url, array $fetchdef, mixed $inner): array
    {
        // A refusal of an unauthenticated request is not an expired token,
        // and retrying would transmit the credential that auth off withholds.
        if (!$this->authon()) {
            return $inner($ctx, $url, $fetchdef);
        }

        $max = $this->exchange['retries'];
        $attempt = 0;

        while (true) {
            // The credential THIS attempt goes out with, captured before it
            // leaves: it is what tells a stale refusal apart from a fresh
            // one.
            $used = $this->cred;

            [$res, $err] = $inner($ctx, $url, $fetchdef);

            if (null !== $err || $attempt >= $max || !$this->spent($res)) {
                return [$res, $err];
            }

            // Another request may have refreshed a token while this one was in
            // flight. Use what is current before refreshing: a second
            // exchange for a token that is already fresh is wasted, and on
            // a provider that invalidates the previous credential on
            // issuance it breaks the first request's own retry.
            $current = $this->cred;

            if ('' !== $current && $current !== $used) {
                $token = $current;
            } else {
                try {
                    $token = $this->refreshNow();
                } catch (\Throwable $e) {
                    // The refresh failed: answer with the API's own
                    // refusal rather than this one. The caller asked for
                    // data, and the 401 is the more useful of the two - the
                    // exchange error is a symptom.
                    return [$res, $err];
                }
            }

            ProjectNameTransfer::cancelBody($res);
            // The token is renewed for the calls after this one even where its stream is spent.
            $resent = ProjectNameTransfer::resendBody($fetchdef);
            if ($resent['spent']) {
                return [null, ProjectNameTransfer::bodySpent($ctx, $res, null, 'repeated with the new token')];
            }
            if (null !== $resent['body']) {
                $fetchdef['body'] = $resent['body'];
            }
            $url = $this->inject($url, $fetchdef, $token);

            $attempt++;
        }
    }

    private function spent(mixed $res): bool
    {
        if (!is_array($res)) {
            return false;
        }
        $status = $res['status'] ?? null;
        if (!is_numeric($status)) {
            return false;
        }
        return in_array((int)$status, $this->exchange['statuses'], true);
    }

    // Refresh an access token by the exchange's grant.
    private function refreshNow(): string
    {
        // TEST MODE REFRESHES NOTHING.
        //
        // The test feature replaces the transport so that no request leaves
        // the process; an exchange here would be the one HTTP call it could
        // not stop, and it would need a live token endpoint for a suite
        // whose whole point is not needing one. A deterministic,
        // obviously-fake token instead - the same answer make_options gives
        // a required server variable, for the same reason.
        if ('live' !== $this->client->mode) {
            $token = 'test-' . $this->exchange['response'];
            $this->setcred($token);
            return $token;
        }

        $token = $this->refresh_once();
        $this->_register($token);
        $this->setcred($token);
        return $token;
    }

    private function refresh_once(): string
    {
        $x = $this->exchange;
        $client = self::GRANT_CLIENT === $x['grant'];
        $refresh = $this->refresh;

        // Each named by the option the caller sets it with.
        $slot = $this->slot();
        $path = function (mixed $id, string $key): string {
            $entry = is_string($id) ? ProjectNameOption::entry($id) : null;
            return null === $entry ? ProjectNameOption::featurePath('secrets', $key) : $entry['path'];
        };
        if ($client) {
            foreach ([
                [$this->clientid, $this->clientnames[0], $path($slot['id'] ?? null, 'exchange.clientid')],
                [$this->clientsecret, $this->clientnames[1], $path($slot['secret'] ?? null, 'exchange.clientsecret')],
            ] as [$value, $name, $at]) {
                if (null === $value || '' === $value) {
                    throw new \Voxgig\Sekreto\SekretoError(
                        "secrets: no client credentials: the provider chain has no '" .
                        $name . "', and " . $at . ' is unset');
                }
            }
        } elseif (null === $refresh || '' === $refresh) {
            throw new \Voxgig\Sekreto\SekretoError(
                "secrets: no refresh token: the provider chain has no '" . $this->refreshname .
                ('' !== $this->secretname && $this->secretname !== $this->refreshname
                    ? "' or '" . $this->secretname : '') .
                "', and " . $path($slot['refresh'] ?? null, 'exchange.refresh') . ' is unset');
        }

        // Without exchange.url the token endpoint is RELATIVE to the base, which
        // already carries whatever account or tenant segment the server URL declares.
        $base = $this->opt('base');
        $base = is_string($base) ? rtrim($base, '/') : '';
        $url = '' !== $x['url'] ? $x['url'] : $base . '/' . ltrim($x['path'], '/');

        // The SDK's own transport, beneath every feature's wrapper: it holds
        // the test feature's block and the GET-only guard.
        $rootctx = $this->rootctx;
        $fetch = static fn (string $at, array $fd): array => ProjectNameFetcher::call($rootctx, $at, $fd);

        // The body is ENCODED, never concatenated: a refresh token (or a
        // configured request-field name) carrying a quote, backslash or
        // newline must arrive as that literal value, not as malformed JSON.
        $body = $client ? $this->grantbody() : json_encode([$x['request'] => $refresh]);
        if (false === $body) {
            throw new \Voxgig\Sekreto\SekretoError(
                'secrets: token exchange request could not be encoded');
        }

        // Deliberately NOT the wrapped transport: sending the token request
        // back through it would recurse on the first expiry - and would
        // route the exchange through the test mock, which knows nothing
        // about it.
        $fetchdef = [
            'method' => $x['method'],
            'headers' => $client ? [
                'content-type' => 'application/x-www-form-urlencoded',
                'authorization' => 'Basic ' . $this->clientpair(),
            ] : ['content-type' => 'application/json'],
            'body' => $body,
            // Never followed by the client: a redirect would carry the refresh token on.
            'redirect' => 'manual',
            // Its own bound, in milliseconds: the timeout feature's wrapper is above it.
            'timeout' => 30000,
        ];

        [$res, $err] = $fetch($url, $fetchdef);

        // By option alone, and only while the exchange stays on its own origin.
        $at = $url;
        for ($hops = 0; null === $err && 'same-origin' === $x['redirect'] && $hops < self::REDIRECT_MAX; $hops++) {
            $next = self::moved($url, $at, $res);
            if (null === $next) {
                break;
            }
            $at = $next;
            ProjectNameTransfer::cancelBody($res);
            [$res, $err] = $fetch($at, $fetchdef);
        }

        // The transport's own refusal, the GET-only guard's among them, is
        // the operation's error.
        if (null !== $err) {
            ProjectNameTransfer::cancelBody($res);
        }
        if ($err instanceof ProjectNameError) {
            throw $err;
        }
        if (null !== $err) {
            throw new \Voxgig\Sekreto\SekretoError(
                'secrets: token exchange failed: ' . self::errtext($err) . ' from ' . $url);
        }

        $status = is_array($res) && is_numeric($res['status'] ?? null) ? (int)$res['status'] : 0;

        if (200 > $status || 300 <= $status) {
            ProjectNameTransfer::cancelBody($res);
            throw new \Voxgig\Sekreto\SekretoError(
                'secrets: token exchange failed: ' . $status . ' from ' . $url);
        }

        $jf = is_array($res) ? ($res['json'] ?? null) : null;
        $payload = is_callable($jf) ? $jf() : (is_array($res) ? ($res['body'] ?? null) : null);

        if (is_string($payload)) {
            $decoded = json_decode(ProjectNameMedia::jsonText($payload), true);
            $payload = JSON_ERROR_NONE === json_last_error() ? $decoded : null;
        }
        if (is_object($payload)) {
            $payload = (array)$payload;
        }

        $token = is_array($payload) ? ($payload[$x['response']] ?? null) : null;

        if (!is_callable($jf)) {
            ProjectNameTransfer::cancelBody($res);
        }

        if (!is_string($token) || '' === $token) {
            throw new \Voxgig\Sekreto\SekretoError(
                "secrets: token exchange returned no '" . $x['response'] .
                "' field from " . $url);
        }

        // The endpoint may refuse the token sent from now on, or revoke both.
        $next = $client ? null : self::reissued($x, $payload);
        if (null !== $next) {
            $this->_register($next);
            if ($refresh === $this->refresh) {
                $this->refresh = $next;
            }
        }

        $this->renewat = self::expiry($payload['expires_in'] ?? null);

        return $token;
    }

    // RFC 6749 section 2.3.1: each half form-encoded before the pair is joined.
    private function clientpair(): string
    {
        $pair = base64_encode(self::formpart((string)$this->clientid) . ':' .
            self::formpart((string)$this->clientsecret));
        $this->_register($pair);
        return $pair;
    }

    private function grantbody(): string
    {
        $scope = $this->exchange['scope'];
        return 'grant_type=' . self::GRANT_CLIENT .
            ('' === $scope ? '' : '&scope=' . self::formpart($scope));
    }

    // Renewed a minute early, as sekreto renews its own tokens, and never
    // within a second of the refresh. No expires_in sets no expiry.
    private static function expiry(mixed $expires): ?float
    {
        if (!is_numeric($expires) || 0 >= (float)$expires) {
            return null;
        }
        return microtime(true) + max((float)$expires - 60, 1);
    }

    // The form codec's serialisation, repeated: that codec ships only with a
    // model whose points send a form body, and the grant is chosen at run time.
    private static function formpart(string $value): string
    {
        return str_replace('%2A', '*', urlencode($value));
    }

    // The resolved credential goes to FEATURE STATE and nowhere else - see
    // `$cred` above for why the client's options map is not a second home
    // for it. An empty value RETRACTS: the transport reads this on every
    // send, so a revoked secret stops going out on the next request.
    private function setcred(?string $value): void
    {
        $this->cred = is_string($value) ? $value : '';
    }

    // The records of the scheme this feature refreshes a token for; none otherwise.
    private function slot(): array
    {
        $slot = $this->name === ($this->target['feature'] ?? null) ? ($this->target['slot'] ?? null) : null;
        return is_array($slot) ? $slot : [];
    }

    // Whether a call passes a scheme's credential itself.
    private function owns(array $own, array $scheme): bool
    {
        return [] !== array_intersect(
            ProjectNamePrepareHeaders::schemeNames($this->rootctx, [$scheme], $this->lone), $own);
    }

    // What a scheme's credential is formed from: the token for the scheme that
    // refreshes its token, else the first that sends a credential, and each other scheme's
    // own record.
    private function value(array $scheme): ?string
    {
        if (!$this->authon() || 'hmac' === ($scheme['kind'] ?? null)) {
            return null;
        }
        $value = $scheme === $this->target ? $this->cred
            : ProjectNameOption::heldOption($this->rootctx, ProjectNameOption::slotId($scheme));
        return is_string($value) && '' !== $value ? $value : null;
    }

    // Each credential of the set where prepare_auth places it, over what the
    // caller set under a scheme's name and beside what the call passes. The hmac
    // feature writes a signature after this.
    private function place_all(ProjectNameContext $ctx, array $own, array $before, string $url,
        array &$fetchdef): string
    {
        $signing = true === ProjectNameOption::featureOption($this->rootctx, 'hmac', 'active');
        $schemes = array_filter($this->schemes, fn (array $scheme): bool =>
            !('hmac' === ($scheme['kind'] ?? null) && $signing) && !$this->owns($own, $scheme));
        $lacking = array_filter($schemes, fn (array $scheme): bool => null === $this->value($scheme));

        if (is_array($fetchdef['headers'] ?? null)) {
            $url = $this->retract($ctx, $url, $fetchdef['headers'], array_intersect_key($lacking, $before));
            if (count($lacking) < count($schemes)) {
                foreach (ProjectNamePrepareHeaders::dropCaller($this->rootctx, $fetchdef['headers'], $own, $lacking)
                    as $name) {
                    $url = self::requery($url, $name, null);
                }
            }
        }
        foreach (array_diff_key($schemes, $lacking) as $scheme) {
            $url = $scheme === $this->target ? $this->inject($url, $fetchdef, $this->cred)
                : $this->inject_scheme($url, $fetchdef, $scheme);
        }
        return $url;
    }

    // Takes back what prepare_auth placed from a value the chain no longer has,
    // and what the caller set that gave way to it goes out again.
    private function retract(ProjectNameContext $ctx, string $url, array &$headers, array $schemes): string
    {
        if ([] === $schemes) {
            return $url;
        }
        $taken = ProjectNamePrepareHeaders::schemeNames($this->rootctx, $schemes, $this->lone);
        foreach (ProjectNamePrepareHeaders::takeOut($headers, $taken) as $name) {
            $url = self::requery($url, $name, null);
        }

        $first = array_slice(ProjectNamePrepareHeaders::configSets($this->rootctx), 0, 1);
        $back = array_diff(ProjectNamePrepareHeaders::credentialNames($this->rootctx, $first),
            ProjectNamePrepareHeaders::namesIn($headers, [], $url));
        $given = ($ctx->utility->prepare_headers)($ctx);
        foreach ($given as $name => $val) {
            if (in_array(ProjectNamePrepareHeaders::placed('header', $name), $back, true)) {
                $headers[$name] = $val;
            }
        }
        $cookies = array_filter(ProjectNamePrepareHeaders::sentCookies($given, []), fn (string $cookie): bool =>
            in_array(ProjectNamePrepareHeaders::cookieNames([$cookie])[0], $back, true));
        if ([] !== $cookies) {
            ProjectNamePrepareHeaders::setCookies($headers,
                [...ProjectNamePrepareHeaders::sentCookies($headers, []), ...$cookies]);
        }
        foreach (($ctx->utility->prepare_query)($ctx) as $name => $val) {
            if (in_array(ProjectNamePrepareHeaders::placed('query', $name), $back, true)) {
                $url = self::requery($url, (string)$name, \Voxgig\Struct\Struct::stringify($val));
            }
        }
        return $url;
    }

    // Rebuild the credential from the token where prepare_auth places it,
    // and exactly as it builds it: a header, the query of the URL it
    // returns, or the cookie. A set of one scheme takes the client's
    // auth.name and auth.prefix, another its scheme's own.
    private function inject(string $url, array &$fetchdef, string $token): string
    {
        $value = $this->basic ? $this->pair($token) : $token;
        $name = self::str($this->lone ? $this->opt('auth.name') : null, $this->credname);
        $prefix = $this->lone ? $this->opt('auth.prefix') : $this->prefix;
        return $this->put($url, $fetchdef, $this->where, $name, $prefix, $value);
    }

    // Another scheme of a set of several, from its own records.
    private function inject_scheme(string $url, array &$fetchdef, array $scheme): string
    {
        $auth = is_array($scheme['auth'] ?? null) ? $scheme['auth'] : [];
        $in = $auth['in'] ?? null;
        $where = 'query' === $in || 'cookie' === $in ? $in : 'header';
        $value = (string)$this->value($scheme);
        if ('basic' === ($scheme['kind'] ?? null)) {
            $value = $this->basic_pair($value,
                ProjectNameOption::heldOption($this->rootctx, $scheme['slot']['pass'] ?? null));
        }
        return $this->put($url, $fetchdef, $where, self::str($auth['name'] ?? null, 'Authorization'),
            $auth['prefix'] ?? null, $value);
    }

    // Sets a credential under a name.
    private function put(string $url, array &$fetchdef, string $where, string $name, mixed $prefix,
        string $value): string
    {
        if ('query' === $where) {
            return self::requery($url, $name, $value);
        }
        if (!is_array($fetchdef['headers'] ?? null)) {
            return $url;
        }

        if ('cookie' === $where) {
            $kept = ProjectNamePrepareHeaders::sentCookies($fetchdef['headers'], [$name]);
            ProjectNamePrepareHeaders::setCookies($fetchdef['headers'], [...$kept, $name . '=' . $value]);
            return $url;
        }

        $prefix = is_string($prefix) ? $prefix : '';

        // The header prepare_auth writes: its name lower-cased. An empty prefix
        // (raw apiKey credential) must not add a leading space.
        ProjectNamePrepareHeaders::dropHeaders($fetchdef['headers'], [strtolower($name)]);
        $fetchdef['headers'][strtolower($name)] = '' === $prefix ? $value : $prefix . ' ' . $value;
        return $url;
    }

    // prepare_auth's decision: auth the config declares, not switched off by the caller.
    private function authon(): bool
    {
        return $this->declared && false !== $this->opt('auth.active');
    }

    // A client option as make_options read it, by id.
    private function opt(string $id): mixed
    {
        return ProjectNameOption::option($this->rootctx, ProjectNameOption::entry($id));
    }

    // Under Basic the token is the user half: prepare_auth's pair.
    private function pair(string $token): string
    {
        return $this->basic_pair($token,
            ProjectNameOption::heldOption($this->rootctx, $this->target['slot']['pass'] ?? null));
    }

    private function basic_pair(string $user, mixed $pass): string
    {
        $pair = base64_encode($user . ':' . (is_string($pass) ? $pass : ''));
        $this->_register($pair);
        return $pair;
    }

    // One chain entry as sekreto will take it: a ProviderSpec array (it has
    // a `kind`) passes straight through, and an array carrying a `lookup`
    // CLOSURE becomes a live provider (see ProjectNameSecretsMapProvider).
    //
    // `instanceof \Closure` rather than is_callable, deliberately. A closure
    // is the only callable form that survives `Struct::clone` intact - an
    // array callable's object half is flattened to a stdClass - so anything
    // else here is a value that could not work, and is_callable would ALSO
    // say yes to the plain string 'strlen', turning a ProviderSpec field
    // that happened to name a function into a bogus live provider. Every
    // useful spelling (`function () {}`, `fn () =>`, `$obj->m(...)`,
    // `Cls::m(...)`) is a Closure.
    private static function provider_entry(mixed $p): mixed
    {
        if (is_array($p)) {
            if (($p['lookup'] ?? null) instanceof \Closure) {
                return new ProjectNameSecretsMapProvider($p);
            }

            // An array with no `kind` is what a provider CLASS INSTANCE
            // becomes by the time it gets here: make_options clones the
            // options and then flattens every object to its public
            // properties, so the methods are already gone. sekreto would
            // call that "unknown provider kind: " - the symptom, not the
            // cause. Say what actually happened and what to pass instead.
            //
            // The throw lands in init's catch, which leaves the chain
            // broken, so every request fails CLOSED rather than going out
            // unauthenticated on a chain the caller thinks is live.
            if (!isset($p['kind'])) {
                throw new \Voxgig\Sekreto\SekretoError(
                    "secrets: a provider entry has no 'kind'. A provider " .
                    'OBJECT cannot reach this feature - the client option ' .
                    'clone flattens any class instance to its public ' .
                    'properties and its methods are lost. Pass a ' .
                    "ProviderSpec array (['kind' => 'env', ...]) or an " .
                    "array of closures (['lookup' => fn (string \$name) " .
                    "=> ..., 'describe' => fn () => ...]).");
            }
        }

        return $p;
    }

    // The plugin DEFINITIONS the model selected for this feature, emitted
    // by Config generically from the catalogue's active `plugin.def`
    // entries. Upstream sekreto's contract since the registry was retired:
    // a kind not passed in `plugins` is unknown to this Sekreto, so the
    // model's choice of plugin groups IS the SDK's provider vocabulary.
    //
    // Read through method_exists: the accessor is emitted only when the
    // model declares a plugin catalogue, so an SDK whose chain is all
    // built-ins carries no plugin code at all.
    private function plugins(): array
    {
        if (!method_exists('ProjectNameConfig', 'feature_plugins')) {
            return [];
        }
        $plugs = ProjectNameConfig::feature_plugins($this->name);
        return is_array($plugs) ? $plugs : [];
    }

    // Where a method-keeping redirect points, when that is on the exchange's
    // own origin. Any other redirect would drop the body or leave the origin.
    private static function moved(string $url, string $at, mixed $res): ?string
    {
        $status = is_array($res) && is_numeric($res['status'] ?? null) ? (int)$res['status'] : 0;
        if (307 !== $status && 308 !== $status) {
            return null;
        }
        $location = $res['headers']['location'] ?? null;
        if (!is_string($location) || '' === $location) {
            return null;
        }
        $next = ProjectNameFetcher::resolveLocation($at, $location);
        $origin = function (?string $u): ?string {
            $p = null === $u ? false : parse_url(strtolower($u));
            if (!is_array($p) || !isset($p['scheme'], $p['host'])) {
                return null;
            }
            return $p['scheme'] . '://' . $p['host'] . ':' .
                ($p['port'] ?? ('https' === $p['scheme'] ? 443 : 80));
        };
        $here = $origin($url);
        return null !== $here && $here === $origin($next) ? $next : null;
    }

    // The refresh token an answer gives in place of the one sent, by the name
    // that one had, else `refresh_token`. An exchange can also send a key or a
    // password, which it is asked with again whatever the answer holds.
    private static function reissued(array $x, array $payload): ?string
    {
        if (false === stripos($x['request'], 'refresh')) {
            return null;
        }
        foreach (array_diff([$x['request'], 'refresh_token'], [$x['response']]) as $name) {
            $value = $payload[$name] ?? null;
            if (is_string($value) && '' !== $value) {
                return $value;
            }
        }
        return null;
    }

    // The URL with the credential's pair in its query, as MakeUrl writes one,
    // holding the token in place of the one the API refused; with no token
    // the pair is taken out.
    private static function requery(string $url, string $name, ?string $token): string
    {
        $key = \Voxgig\Struct\Struct::escurl($name);
        [$base, $query, $fragment] = ProjectNameMakeUrl::partUrl($url);
        $first = null;
        $kept = [];
        foreach (strlen($query) < 2 ? [] : explode('&', substr($query, 1)) as $pair) {
            if ($key === explode('=', $pair, 2)[0]) {
                $first ??= count($kept);
            } else {
                $kept[] = $pair;
            }
        }
        if (null !== $token) {
            array_splice($kept, $first ?? count($kept), 0, [$key . '=' . \Voxgig\Struct\Struct::escurl($token)]);
        }
        return $base . ([] === $kept ? '' : '?' . implode('&', $kept)) . $fragment;
    }

    private static function str(mixed $value, string $dflt): string
    {
        return (is_string($value) && '' !== $value) ? $value : $dflt;
    }

    private static function errtext(mixed $err): string
    {
        if ($err instanceof \Throwable) {
            return $err->getMessage();
        }
        return is_string($err) ? $err : gettype($err);
    }
}
