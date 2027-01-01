<?php
declare(strict_types=1);

// ProjectName SDK binary feature: an upload session at the URL of a link

require_once __DIR__ . '/../../BinarySession.php';
require_once __DIR__ . '/LinkRequest.php';
require_once __DIR__ . '/../../../../core/Operation.php';
require_once __DIR__ . '/../../../../utility/Binary.php';
require_once __DIR__ . '/../../../../utility/MakeFetchDef.php';
require_once __DIR__ . '/../../../../utility/OpKey.php';

class ProjectNameBinaryLinkSession
{
    private const OCTET_MEDIA = 'application/octet-stream';
    // The most that is read of the JSON in a far end's answer.
    private const ANSWER_MAX = 65536;
    // What a session that is no more answers a request to end it. A 499 is the
    // answer of one that has just been cancelled.
    private const ENDED = [404, 410, 499];

    private static function invalid(ProjectNameContext $ctx, string $why): ProjectNameError
    {
        return $ctx->make_error('binary_resume_invalid', "The resume token does not fit this upload: {$why}.");
    }

    // A slot's own session token; `$rather` is what to do with an entity's.
    private static function slotToken(ProjectNameContext $ctx, mixed $token, string $rather): array
    {
        // What json_decode gives of one that was kept as JSON.
        $token = $token instanceof \stdClass ? json_decode((string)json_encode($token), true) : $token;
        if (!is_array($token) || ProjectNameBinarySessions::TOKEN !== ($token['binary$'] ?? null)) {
            throw self::invalid($ctx, "it is not an upload session's");
        }
        if (!is_string($token['slot'] ?? null)) {
            throw self::invalid($ctx, 'it is of an entity that is itself a session: ' . $rather);
        }
        return $token;
    }

    private static function tokenUrl(ProjectNameContext $ctx, array $token): string
    {
        $url = is_string($token['url'] ?? null) ? ProjectNameBinaryLinkRequest::parsed($token['url']) : null;
        if (null === $url || 1 !== preg_match('~^https?://([^/?]*)~', $url, $part)) {
            throw self::invalid($ctx, 'its URL is not one of http or https');
        }
        if (str_contains($part[1], '@')) {
            throw self::invalid($ctx, 'its URL holds a user name or a password');
        }
        return $url;
    }

    // A token the caller kept, checked against the call that would use it.
    public static function resumed(ProjectNameContext $ctx, mixed $given, array $call): array
    {
        $token = self::slotToken($ctx, $given, "give it to that entity's resume()");
        $whole = ProjectNameBinarySessions::whole(...);
        $entity = $call['entity'];
        if ($entity->get_name() !== ($token['entity'] ?? null) || $call['slot'] !== $token['slot']) {
            throw self::invalid($ctx, 'it is for another entity or slot');
        }
        if (!in_array($token['dialect'] ?? null, $call['dialects'], true)) {
            throw self::invalid($ctx, [] === $call['dialects'] ?
                'what it is given to is not written in an upload session' : 'it is for another kind of upload session');
        }
        if (!ProjectNameTransfer::sameMatch($ctx, $token['match'] ?? null, $entity->match_get())) {
            throw self::invalid($ctx, 'it is for another record');
        }
        if (!$whole($token['offset'] ?? null) || !$whole($token['size'] ?? null) ||
            $token['size'] < $token['offset']) {
            throw self::invalid($ctx, 'it holds no whole offset within a whole size');
        }
        $sha = $token['sha256'] ?? null;
        if (null !== $sha && !(is_string($sha) && 1 === preg_match(ProjectNameBinarySessions::DIGEST, $sha))) {
            throw self::invalid($ctx, 'it holds a digest that is no SHA-256');
        }
        $url = self::tokenUrl($ctx, $token);
        if (!in_array($call['url'] ?? null, [null, $url], true)) {
            throw self::invalid($ctx, 'it is of a session at another link');
        }
        $end = ProjectNameBinaryLinkRequest::endOf($token['expires'] ?? null);
        if (null !== $end && $end['at'] <= 1000 * microtime(true)) {
            $ctx->client->_binary->dropSession($url);
            throw $ctx->make_error('binary_session_expired', 'The upload session ended at ' .
                ProjectNameBinaryLinkRequest::isoTime($end['at']) . ': open a new one.');
        }
        return ['url' => $url] + $token;
    }

    // The link that a token stands for, with the headers that the model states:
    // what an answer stated is no part of a token.
    public static function tokenLink(array $token, array $fact, ?string $base): array
    {
        return [
            'url' => $token['url'], 'from' => $base, 'fact' => $fact,
            'headers' => ProjectNameBinaryLinkRequest::headerTexts($fact['send']['headers'] ?? null),
            'completes' => is_array($token['completes'] ?? null) ? $token['completes'] : null,
        ];
    }

    // What an upload session's dialect puts on the wire at a URL, by its plugin.
    // It is asked for before any request, so that a file which it cannot take
    // opens no session. The source is null where the call was given up on.
    public static function sessionDialect(object $feature, array $call, array $fact,
        ?ProjectNameBinarySourceBase $source, ?int $size = null): array
    {
        $plugin = $feature->pluginOf($call, ProjectNameBinarySessions::plugin($fact['session']), 'This upload session');
        $link = $plugin['link'];
        $why = match (true) {
            null === $source => null,
            null === $size && ($link['sized'] ?? false) => 'put() needs the size of what it sends to this upload ' .
                'session: give a source that knows it, or the size option.',
            0 === $size && false === ($link['empty'] ?? true) => 'This upload session takes no empty file.',
            default => null,
        };
        if (null !== $why) {
            throw $feature->root($call)->make_error('binary_source_refused', $why);
        }
        return $link;
    }

    // One request at a session's URL, with a transfer record of its own: the
    // call's is the whole upload's, and `retry` reads here which request is an
    // append.
    public static function request(ProjectNameContext $ctx, array $link, array $asked,
        ?ProjectNameBinarySourceBase $source = null, ?int $size = null): array
    {
        ProjectNameBinaryLinkRequest::admit($ctx, $link, $asked['method']);
        $append = null !== $source;
        $transfer = new \ArrayObject([
            'slot' => $ctx->transfer['slot'] ?? '', 'direction' => 'write', 'via' => 'link', 'link' => $link['fact'],
            'leg' => true, 'append' => $append, 'size' => $size, 'count' => 0, 'attempt' => 0,
        ]);
        $headers = array_replace($append ? ['content-type' => self::OCTET_MEDIA] : [], $link['headers']);
        unset($headers['content-length']);
        $given = ['method' => $asked['method'], 'signal' => $ctx->ctrl->signal, 'transfer' => $transfer,
            'headers' => array_replace($headers, $asked['headers'])];

        $plan = $append ? new ProjectNameBodyPlan([$source], $given['headers']['content-type']) : null;
        try {
            if (null !== $plan) {
                $counted = clone $ctx;
                $counted->transfer = $transfer;
                ProjectNameMakeFetchDef::planBody($counted, $plan, $given);
            }
            $answer = ProjectNameBinaryLinkRequest::answered($ctx,
                ProjectNameBinaryLinkRequest::ask($ctx, $link, $given));
        } catch (\Exception $err) {
            throw $plan?->failure ?? $err;
        } finally {
            $plan?->release();
        }
        ProjectNameBinaryLinkRequest::noted($ctx, $link, $answer);
        return $answer;
    }

    // The JSON of an answer as data, or null where it holds none, or more than is
    // read of one.
    public static function jsonOf(array $answer): mixed
    {
        $type = ProjectNameMedia::headerValue($answer['headers'] ?? null, 'content-type');
        if ('' !== $type && !ProjectNameMedia::isJsonMedia($type)) {
            return null;
        }
        $text = ProjectNameResultBody::boundedText(new ProjectNameResponse($answer), self::ANSWER_MAX);
        return json_decode(ProjectNameMedia::jsonText($text), true);
    }

    // The link that a token's session was handed out by, and the point that
    // states it. A session has no operation of its own to end it: one that hands
    // it out says whether it may be.
    /** @return array{0: array, 1: ?array} */
    private static function handedBy(ProjectNameContext $ctx, array $token): array
    {
        $entity = is_string($token['entity'] ?? null) ? $token['entity'] : '';
        $dialect = ProjectNameBinarySessions::plugin($token['dialect'] ?? null);
        $ways = [];
        foreach (ProjectNameBinarySessions::entityFact($ctx, $entity)['op'] ?? [] as $op => $made) {
            foreach ($made['points'] ?? [] as $point) {
                foreach ($point['links'] ?? [] as $fact) {
                    if ('write' === $fact['dir'] && $token['slot'] === $fact['slot'] && null !== $dialect &&
                        $token['dialect'] === ($fact['session'] ?? null)) {
                        $ways[] = [[$op, $point['select']['$action'] ?? null], $fact, $point];
                    }
                }
            }
        }
        if ([] === $ways) {
            if ('link' !== $entity || '' !== $token['slot'] || null === $dialect) {
                throw self::invalid($ctx, 'it is of no slot that this SDK writes in an upload session');
            }
            ProjectNameBinaryLinkRequest::directAllowed($ctx);
            return [['url' => '', 'slot' => '', 'dir' => 'write', 'session' => $token['dialect']], null];
        }
        $named = clone $ctx;
        $named->op = new ProjectNameOperation(['entity' => $entity]);
        $allowed = ProjectNameOption::option($ctx, ProjectNameOption::derived('allowop'));
        foreach ($ways as [$call, $fact, $point]) {
            foreach (ProjectNameOpKey::keys($named, $call) as $key) {
                if (ProjectNameOption::allows($allowed, $key)) {
                    return [$fact, $point];
                }
            }
        }
        $shown = ProjectNameOption::option($ctx, ProjectNameOption::entry('allow.op'));
        throw $ctx->make_error('point_op_allow', 'Operation "' .
            implode(':', array_filter($ways[0][0], 'is_string')) . '" not allowed by SDK option ' .
            ProjectNameOption::path('allow.op') . ' value: "' . ProjectNameOption::listed($shown) . '"');
    }

    // How the upload session that an entity is ends, by the operation that its API has for it.
    private static function ending(ProjectNameContext $ctx, mixed $token): string
    {
        $entity = is_array($token) ? $token['entity'] ?? null : $token->entity ?? null;
        $session = is_string($entity) ? ProjectNameBinarySessions::entityFact($ctx, $entity)['session'] ?? [] : [];
        $abort = $session['abort'] ?? null;
        if (ProjectNameBinarySessions::PARTS !== ($session['dialect'] ?? null)) {
            return 'call its remove() to end it';
        }
        if (null === $abort) {
            return 'its API has no operation that gives it up';
        }
        $action = isset($abort['action']) ? "['\$action' => '{$abort['action']}']" : '';
        return "call its {$abort['op']}({$action}) to give it up";
    }

    // Ends an upload session at its URL, by a request of no operation.
    public static function abandon(ProjectNameContext $root, mixed $given, ?array $ctrl = null): void
    {
        $feature = $root->client->_binary;
        $transfer = new \ArrayObject(['slot' => '', 'direction' => 'write', 'count' => 0]);
        ProjectNameBinaryLinkRequest::hookless($root, $ctrl, $transfer, function (ProjectNameContext $ctx)
            use ($feature, $given): void {
            if (false === ($feature->options()['write'] ?? null)) {
                throw $feature->denied($ctx, 'write');
            }
            $token = self::slotToken($ctx, $given, self::ending($ctx, $given));
            [$fact, $ctx->point] = self::handedBy($ctx, $token);
            $link = self::tokenLink(['url' => self::tokenUrl($ctx, $token)] + $token, $fact,
                ProjectNameBinaryLinkRequest::baseOf($ctx));
            $dialect = self::sessionDialect($feature, ['ctx' => $ctx], $fact, null);
            $answer = self::request($ctx, $link, ($dialect['abandon'])());
            $status = $ctx->result->status;
            if (!(200 <= $status && $status < 300) && !in_array($status, self::ENDED, true)) {
                throw ProjectNameBinaryLinkRequest::failed($ctx, $answer, 'The upload session could not be ended');
            }
            ProjectNameTransfer::cancelBody($answer);
            $feature->dropSession($link['url']);
        });
    }
}

// A session reached at the URL that an answer hands out. The dialect's plugin
// says what each request is and reads what it is answered.
class ProjectNameBinaryLinkWay extends ProjectNameBinarySessionWay
{
    public string $call = 'put()';
    // The answer by which the upload is complete, and the JSON that it held.
    public ?ProjectNameResponse $last = null;
    public mixed $answer = null;
    private mixed $match;
    // Whether this call opened the session, and has not asked it a thing yet.
    private bool $opened;
    private ?float $ends;
    private bool $registered = false;

    public function __construct(private object $feature, ProjectNameContext $ctx, private array $of,
        private array $link, private array $dialect, private ?int $size, ?array $token = null)
    {
        parent::__construct($ctx);
        $this->signals = $dialect['signals'];
        $this->grain = $dialect['grain'] ?? 1;
        $this->most = $dialect['most'] ?? null;
        $this->empty = $dialect['empty'] ?? true;
        $this->match = null === $token ? $of['entity']->match_get() : $token['match'] ?? null;
        $this->opened = null === $token;
        $end = null === $token ? $link['ends'] : ProjectNameBinaryLinkRequest::endOf($token['expires'] ?? null);
        $this->ends = $end['at'] ?? null;
    }

    public function offset(): array
    {
        [$told, $err] = $this->ask('offset', ($this->dialect['offset'])($this->size));
        if (null !== $err) {
            throw $err;
        }
        $offset = $told['offset'] ?? null;
        $size = $told['size'] ?? null;
        if (in_array($offset, [null, ProjectNameTransfer::UNFIT], true) || ProjectNameTransfer::UNFIT === $size) {
            throw ProjectNameBinarySessions::unfit($this->ctx);
        }
        $complete = $told['complete'] ?? null;
        if ($this->opened && 0 < $offset) {
            $this->begun($offset, $size ?? $this->size, $complete);
        }
        $this->opened = false;
        $this->size ??= $size;
        return ['offset' => $offset, 'size' => $size, 'limit' => $told['limit'] ?? null, 'complete' => $complete];
    }

    // A session that the API hands out with bytes in it. Nothing shows whose they
    // are, so this file follows them only where the caller resumes it.
    private function begun(int $offset, ?int $size, ?bool $complete): void
    {
        if (true === $complete || (null !== $size && $size <= $offset)) {
            throw ProjectNameBinarySessions::conflict($this->ctx, 'held a whole file before this call sent any of ' .
                'its own: ask the API for another session');
        }
        // No token goes without a size, and neither does the upload.
        if (null !== $size) {
            $this->keep(new \ArrayObject(['size' => $size, 'offset' => $offset]), true);
            throw ProjectNameBinarySessions::conflict($this->ctx, "held {$offset} bytes before this call sent any: " .
                'give token() as the resume option to go on from there, or end it with $client->binary()->abort() ' .
                'and ask the API for another');
        }
    }

    public function append(object $cursor, int $offset, int $length, bool $final): array
    {
        [$told, $err, $after] = $this->ask('append', ($this->dialect['append'])($offset, $length, $this->size, $final),
            $cursor->slice($offset, $length));
        // An answer that does not say how far it got is as good as lost.
        if (null === $err && ProjectNameTransfer::UNFIT === ($told['offset'] ?? null)) {
            return ['err' => ProjectNameBinarySessions::unfit($this->ctx)];
        }
        return ['offset' => $told['offset'] ?? null, 'complete' => $told['complete'] ?? null, 'err' => $err,
            'after' => $after];
    }

    // The slot's token from now on. It outlives the call, so its URL is masked
    // for as long as the client lives.
    public function keep(\ArrayObject $state, bool $begun = false): void
    {
        $url = $this->link['url'];
        if (!$this->registered) {
            $this->registered = true;
            foreach (ProjectNameTransfer::capabilityForms($this->ctx, $url) as $form) {
                ($this->ctx->utility->clean_add)($this->ctx, $form);
            }
        }
        ['entity' => $entity, 'slot' => $slot] = $this->of;
        $token = [
            'binary$' => ProjectNameBinarySessions::TOKEN, 'entity' => $entity->get_name(), 'slot' => $slot,
            'dialect' => $this->link['fact']['session'], 'match' => $this->match, 'url' => $url,
            'size' => $state['size'], 'offset' => $state['offset'],
        ];
        if (null !== ($state['sha256'] ?? null)) {
            $token['sha256'] = $state['sha256'];
        }
        if (null !== $this->ends) {
            $token['expires'] = ProjectNameBinaryLinkRequest::isoTime($this->ends);
        }
        if (!empty($this->link['completes'])) {
            $token['completes'] = $this->link['completes'];
        }
        $this->feature->keepSession($entity, $slot, $token, $begun);
    }

    // What an answer says of the session, its refusal as the second, and the time
    // that the refusal asks to wait. A refusal of the SDK's own ends the upload.
    /** @return array{0: array, 1: ?\Exception, 2: ?string} */
    private function ask(string $phase, array $asked, ?ProjectNameBinarySourceBase $source = null): array
    {
        $dialect = $this->dialect;
        try {
            $answer = ProjectNameBinaryLinkSession::request($this->ctx, $this->link, $asked, $source, $this->size);
        } catch (\Exception $err) {
            // An engine \Error is a defect, never a failed request: it is not retried.
            if ($err instanceof ProjectNameError &&
                1 === preg_match(ProjectNameBinarySessions::REFUSAL, $err->sdk_code)) {
                throw $err;
            }
            return [[], $err, null];
        }

        $response = new ProjectNameResponse($answer);
        $status = $response->status;
        $headers = ProjectNameBinarySessions::headerMap($response->headers);
        $taken = (200 <= $status && $status < 300) || in_array($status, $dialect['partial'] ?? [], true);
        $bodied = $dialect['bodied'] ?? false;
        $record = $taken && $bodied ? ProjectNameBinaryLinkSession::jsonOf($answer) : null;
        $told = ($dialect['told'])(['phase' => $phase, 'status' => $status, 'headers' => $headers,
            'record' => $record, 'size' => $this->size]);
        if (!$taken) {
            return [$told, ProjectNameBinaryLinkRequest::failed($this->ctx, $answer,
                'The file could not be written in its upload session'), $headers['retry-after'] ?? null];
        }
        $offset = $told['offset'] ?? null;
        if ($told['complete'] ?? (null !== $offset && $offset === $this->size)) {
            $this->last = $response;
            $this->answer = $bodied ? $record : ProjectNameBinaryLinkSession::jsonOf($answer);
        }
        ProjectNameTransfer::cancelBody($answer);
        $this->ends = ProjectNameBinaryLinkRequest::endOf($told['expires'] ?? null)['at'] ?? $this->ends;
        return [$told, null, null];
    }
}
