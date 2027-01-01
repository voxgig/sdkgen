<?php
declare(strict_types=1);

// ProjectName SDK binary feature: a file that moves by a link

require_once __DIR__ . '/LinkRequest.php';
require_once __DIR__ . '/LinkSession.php';
require_once __DIR__ . '/../../../../utility/PrepareBody.php';

// One call by a link: the operation that hands the link out, and within its run
// the leg, the request at the link's URL, or the requests of the upload session
// that it opens.
class ProjectNameBinaryLinkCall
{
    private const ATTEMPTS = 5;
    // This near its end, in milliseconds, a link that has been used, or that a
    // record held, is asked for again.
    private const MARGIN = 60000;
    // Another link would be answered the same: too large, a wrong range, too often.
    private const STANDING = [413, 416, 429];
    private const GONE = [401, 403, 410];
    // The methods that move a file, by its direction.
    private const METHODS = ['read' => ['GET'], 'write' => ['PUT', 'POST', 'PATCH']];
    private const FORM_FILE = 'file';
    // Begins the path of a part that stands in a header of the answer.
    private const HEADER = 'header:';
    // A URL, or a path from the root of its server: any other text is relative to
    // the path of the answer that it stands in.
    private const ROOTED = '~^\s*(?:[a-z][a-z0-9+.-]*:)?[/\\\\]~i';
    private const OCTET_MEDIA = 'application/octet-stream';
    // A digest's algorithm, by how many characters state it.
    private const HEX = [64 => 'sha-256', 128 => 'sha-512'];
    private const BASE64 = [43 => 'sha-256', 86 => 'sha-512'];

    private ?array $link = null;
    // Whether the link is one the entity's record held before the call.
    private bool $held = false;
    private int $links = 0;
    private int $legs = 0;
    // What a write was given for an upload session: its options, and the token of
    // one that it takes up again.
    private array $opts = [];
    private ?array $token = null;
    // The operation's own context: its control keeps what it failed with.
    private ?ProjectNameContext $ran = null;

    public function __construct(private object $feature, private array $call, private \ArrayObject $transfer,
        private bool $peek = false)
    {
    }

    public function run(?array $opts, ?array $ctrl): void
    {
        $this->call['entity'] instanceof ProjectNameBinaryLink ? $this->alone($ctrl) : $this->operate($opts, $ctrl);
    }

    public function write(mixed $source, ?array $opts, ?array $ctrl): void
    {
        $this->opts = $opts ?? [];
        $held = $this->sourceOf($source, $this->opts['digest'] ?? null, $ctrl['signal'] ?? null);
        $this->transfer['source'] = $held;
        $this->transfer['total'] = $held?->size();
        try {
            $this->sessions();
            $this->run($opts, $ctrl);
        } finally {
            // A stream that no request came to read is let go all the same.
            if (null !== $held && method_exists($held, 'release')) {
                $held->release();
            }
        }
    }

    private function root(): ProjectNameContext
    {
        return $this->feature->root($this->call);
    }

    // What a write was handed, checked before a link to it is asked for. Null where
    // the call is given up on as its stream is read: its run then says so.
    private function sourceOf(mixed $given, mixed $digest, mixed $signal): ?ProjectNameBinarySourceBase
    {
        $ctx = $this->root();
        if (null !== $digest) {
            throw $ctx->make_error('binary_link_refused', 'The digest option sends a header, and a file sent to a ' .
                'link goes with none but those that the link states.');
        }
        if (ProjectNameBinaryUtility::isStream($given) || $given instanceof \Traversable) {
            $given = ProjectNamePrepareBody::streamBytes($ctx, $given, $signal);
            if ($given instanceof ProjectNameError) {
                return 'request_aborted' === $given->sdk_code ? null : throw $given;
            }
        }
        $source = ProjectNameBinaryUtility::asSource($given) ?? throw $ctx->make_error('binary_source_refused',
            'put() takes bytes, as a string, a stream or a source built by $client->binary().');
        if ($source->spent()) {
            throw $ctx->make_error('binary_source_spent', 'A stream source is read once, and this one has been: ' .
                'build a new one to send it again.');
        }
        return $source;
    }

    // What the upload sessions that this call may open ask of it, checked before
    // any request: a file that none of its links takes is refused at once.
    private function sessions(): void
    {
        ['entity' => $entity, 'op' => $op, 'select' => $select] = $this->call;
        $ctx = $this->root();
        $points = $entity instanceof ProjectNameBinaryLink ? [['links' => [$entity->fact('write')]]] :
            array_filter(self::pointsOf($ctx, $entity, $op), fn (array $point): bool =>
                self::actionOf($select) === self::actionOf($point['select'] ?? null));
        $stated = fn (): array => array_merge([], ...array_map($this->facts(...), array_values($points)));

        if (null !== ($this->opts['resume'] ?? null)) {
            $this->token = ProjectNameBinaryLinkSession::resumed($ctx, $this->opts['resume'],
                ['dialects' => array_column($stated(), 'session')] + $this->call);
        }
        $refusal = null;
        foreach ($stated() as $fact) {
            try {
                if (isset($fact['session'])) {
                    $this->dialect($fact);
                }
                return;
            } catch (ProjectNameError $err) {
                $refusal ??= $err;
            }
        }
        if (null !== $refusal) {
            throw $refusal;
        }
    }

    private function dialect(array $fact): array
    {
        return ProjectNameBinaryLinkSession::sessionDialect($this->feature, $this->call, $fact,
            $this->transfer['source'] ?? null, $this->size());
    }

    private function size(): ?int
    {
        foreach ([$this->opts['size'] ?? null, ($this->transfer['source'] ?? null)?->size(),
            $this->token['size'] ?? null] as $size) {
            if (ProjectNameBinarySessions::whole($size)) {
                return $size;
            }
        }
        return null;
    }

    // The run of the link's own operation, which the leg is a part of.
    private function operate(?array $opts, ?array $ctrl): void
    {
        ['entity' => $entity, 'op' => $op, 'select' => $select, 'filed' => $filed] = $this->call;
        $args = $opts['args'] ?? null;
        if (null !== $args && (!is_array($args) || ([] !== $args && array_is_list($args)))) {
            throw $this->root()->make_error('request_args_invalid', 'The args option is an associative array: ' .
                'the fields that the operation which answers the link takes.');
        }
        $transfer = $this->transfer;
        $transfer['via'] = 'link';
        $transfer['filed'] = $filed;
        $transfer['held'] = null !== $this->token || !$this->asks();
        $transfer['linking'] = fn (mixed $point): bool => [] !== $this->facts($point);
        $transfer['before'] = $this->before(...);
        $transfer['answered'] = $this->answered(...);
        $transfer['again'] = $this->again(...);
        $entity->$op(array_replace($args ?? [], $select), ['transfer' => $transfer] + ($ctrl ?? []));
        if ($this->writes() && !$this->peek && null !== $this->ran && null === $this->ran->ctrl->err &&
            $this->complete($ctrl)) {
            $this->ended();
        }
    }

    private function again(ProjectNameContext $ctx, array $headers): ProjectNameResponse
    {
        return new ProjectNameResponse($this->fetch($ctx, $this->asking($headers)));
    }

    // A session that has done all it was opened for leaves no token.
    private function ended(): void
    {
        if (isset($this->link['fact']['session'])) {
            $this->feature->dropSession($this->link['url']);
        }
    }

    // The operation that tells the API its bytes have arrived, as any other call
    // of it: false where that fails without a throw. The entity takes the answer
    // only where that is its own record.
    private function complete(?array $ctrl): bool
    {
        $entity = $this->call['entity'];
        $end = $this->link['fact']['complete'] ?? null;
        if (null === $end) {
            return true;
        }
        $ctx = $this->root();
        $told = $entity->make();
        $told->_take($entity);

        // The control never shows its error to its caller here, so each failure is
        // thrown, and dropped where the caller asked for none.
        $passed = ['throw' => true] + array_diff_key($ctrl ?? [], ['accept' => 1, 'explain' => 1, 'progress' => 1]);
        if (isset($passed['headers'])) {
            $headers = ProjectNamePlain::nameMap($passed['headers']) ?? [];
            ProjectNamePrepareHeaders::dropHeaders($headers,
                [strtolower(ProjectNameBinaryLinkRequest::keyHeader($ctx))]);
            $passed['headers'] = $headers;
        }
        try {
            $told->{$end['op']}(self::endArgs($this->link), $passed);
        } catch (\Exception $err) {
            return false === $this->ran->ctrl->throw_err ? false : throw $err;
        }

        $field = $ctx->config['entity'][$entity->get_name()]['id']['field'] ?? '';
        $own = $entity->_data()[$field] ?? $entity->match_get()[$field] ?? null;
        if (null !== $own &&
            ProjectNamePlain::wireText($own) === ProjectNamePlain::wireText($told->_data()[$field] ?? null)) {
            $entity->_take($told);
        }
        return true;
    }

    // A link the caller gave: no operation, so no hooks, and held by the client's
    // allow options as direct() is.
    private function alone(?array $ctrl): void
    {
        $owner = $this->call['entity'];
        $root = $owner->get_client()->get_root_ctx();
        ProjectNameBinaryLinkRequest::directAllowed($root);
        $this->transfer['owner'] = $owner;
        $this->transfer['again'] = $this->again(...);
        ProjectNameBinaryLinkRequest::hookless($root, $ctrl, $this->transfer, function (ProjectNameContext $ctx): void {
            if (isset($this->transfer['ifMatch']) || isset($this->transfer['ifNoneMatch'])) {
                throw $ctx->make_error('binary_link_refused', 'ifMatch and ifNoneMatch go with the request for a ' .
                    'link, and none is asked for here.');
            }
            $this->take($this->call['entity']->at($ctx, $this->call['direction'], null !== $this->token));
            $this->move($ctx);
            $this->ended();
        });
    }

    private function writes(): bool
    {
        return 'write' === $this->call['direction'];
    }

    private function plain(): bool
    {
        return '' === self::actionOf($this->call['select']);
    }

    // Whether asking again changes nothing at the API: an action hands out links,
    // and a plain load reads.
    private function asks(): bool
    {
        return !$this->plain() || 'load' === $this->call['op'];
    }

    // Another link and its leg stay within the attempts a transfer has.
    private function renewable(): bool
    {
        return $this->asks() && max($this->links, $this->legs) <
            ProjectNameTransfer::numericOption($this->feature->options()['attempts'] ?? null, self::ATTEMPTS, 1);
    }

    // The URL of the operation's own request, which a link in its answer may be
    // relative to.
    private function askedAt(ProjectNameContext $ctx): string
    {
        $result = $ctx->result;
        $ctx->result = new ProjectNameResult([]);
        [$url, $err] = ($ctx->utility->make_url)($ctx);
        $ctx->result = $result;
        if (null !== $err) {
            throw ProjectNameBinaryLinkRequest::refused($ctx, 'it is relative to the URL of an answer, and the ' .
                'entity does not hold what that URL is made of');
        }
        return $url;
    }

    // Before the operation's request: the entity's record may hold the link, and a
    // token does. Then nothing is asked, and the answer the steps after it read is
    // empty.
    private function before(ProjectNameContext $ctx): void
    {
        $this->ran = $ctx;
        $token = $this->token;
        if ((null === $token && !$this->plain()) || isset($ctx->out['request'])) {
            return;
        }
        $asks = null === $token && $this->asks();
        if (isset($this->transfer['ifMatch']) || isset($this->transfer['ifNoneMatch'])) {
            if (!$asks) {
                $ctx->out['request'] = $ctx->make_error('binary_link_refused', 'ifMatch and ifNoneMatch go with the ' .
                    'request for a link, and this link is one the entity holds already.');
            }
            return;
        }
        $base = (string)$ctx->spec->base;
        $record = $ctx->entity->_data();
        $read = fn (string $at): ?array => null === $token ? $this->read($ctx, $record, null, $at) :
            ['used' => false] + ProjectNameBinaryLinkSession::tokenLink($token, $this->facts($ctx->point)[0],
                ProjectNameBinaryLinkRequest::parsed($base));
        try {
            $link = $read($base);
            // Which answer a record came from is not known: a list's has another URL.
            $relative = $link['relative'] ?? false;
            if ($asks && (null === $link || $relative || !self::fresh($link, $record))) {
                return;
            }
            if (null === $link) {
                throw $this->missing($ctx);
            }
            $this->take($relative ? $read($this->askedAt($ctx)) : $link);
            $this->held = true;
            $ctx->result = new ProjectNameResult([]);
            $ctx->response = new ProjectNameResponse(['status' => 200]);
            $ctx->out['request'] = $ctx->response;
        } catch (ProjectNameError $err) {
            $ctx->out['request'] = $err;
        }
    }

    private function answered(ProjectNameContext $ctx): void
    {
        $kept = false;
        try {
            if (!$this->held) {
                $this->take($this->given($ctx));
            }
            if ($this->peek) {
                $this->transfer['stated'] = self::shown($this->link);
            } else {
                $this->move($ctx);
                // The answer to a plain load is the entity's record.
                $kept = !$this->held && $this->plain() && 'load' === $ctx->op->name;
            }
        } finally {
            if (!$kept) {
                $result = $ctx->result;
                $result->body = $result->text = $result->resdata = $result->resmatch = null;
                $ctx->out['result'] = $result;
            }
        }
    }

    private function move(ProjectNameContext $ctx): void
    {
        $transfer = $this->transfer;
        try {
            if (isset($this->link['fact']['session'])) {
                $this->session($ctx);
                return;
            }
            $answer = $this->fetch($ctx, $this->asking());
            if ($this->writes()) {
                ProjectNameTransfer::cancelBody($answer);
                $this->feature->stored($transfer, new ProjectNameResponse($answer));
                return;
            }
            // The reader counts the body it reads as an attempt.
            $transfer['attempt'] = $this->legs - 1;
            ($transfer['receive'])($ctx, new ProjectNameResponse($answer));
        } finally {
            $transfer['leg'] = false;
        }
    }

    // The file goes to an upload session in appends. All of them are this one
    // transfer, and one that fails for good leaves the slot its token.
    private function session(ProjectNameContext $ctx): void
    {
        $transfer = $this->transfer;
        $token = $this->token;
        $link = $this->link;
        $way = new ProjectNameBinaryLinkWay($this->feature, $ctx, $this->call, $link, $this->dialect($link['fact']),
            $this->size(), $token);
        $state = new \ArrayObject(null === $token ? [] : ['size' => $token['size'], 'offset' => $token['offset'],
            'sha256' => $token['sha256'] ?? null, 'resumed' => true]);
        $transfer['link'] = $link['fact'];
        $transfer['leg'] = true;
        try {
            $this->feature->sessions->drive($way, $state, $transfer['source'], $transfer, $this->opts,
                ['signal' => $ctx->ctrl->signal]);
        } catch (ProjectNameError $err) {
            $ctx->result->status = $err->status;
            if (isset($state['refused']) || 'binary_session_expired' === $err->sdk_code) {
                $this->ended();
            }
            throw $err;
        }
        $this->feature->stored($transfer, $way->last);
        if (null !== $way->answer) {
            $transfer['info'] = $transfer['info'] + ['answer' => $way->answer];
        }
    }

    // What a read's leg asks of the file, a resume's own part and validator over
    // the call's.
    private function asking(array $over = []): array
    {
        return $this->writes() ? [] : array_replace($this->feature->fileHeaders($this->transfer), $over);
    }

    // The link in the answer the operation has just had.
    private function given(ProjectNameContext $ctx): array
    {
        $result = $ctx->result;
        if (300 <= $result->status) {
            throw $ctx->make_error('request_status', "request: {$result->status}: {$result->status_text}");
        }
        $result->ok = true;
        ($ctx->utility->transform_response)($ctx);
        $result->ok = false;
        $record = $result->resdata;
        $record = is_array($record) && array_is_list($record) ? ($record[0] ?? null) : $record;
        return $this->read($ctx, $record, $result->headers, $ctx->out['answerUrl'] ?? $ctx->spec->url) ??
            throw $this->missing($ctx);
    }

    // The links a point states for this slot, in this direction: to the file, then
    // to an upload session that the SDK knows. A token goes by one of its own kind
    // alone.
    private function facts(mixed $point): array
    {
        $plain = [];
        $session = [];
        foreach ($point['links'] ?? [] as $fact) {
            if ($this->call['slot'] !== $fact['slot'] || $this->call['direction'] !== $fact['dir']) {
                continue;
            }
            if (!isset($fact['session'])) {
                $plain[] = $fact;
            } elseif ($this->writes() && null !== ProjectNameBinarySessions::plugin($fact['session']) &&
                ($this->token['dialect'] ?? $fact['session']) === $fact['session']) {
                $session[] = $fact;
            }
        }
        return null === $this->token ? [...$plain, ...$session] : $session;
    }

    // The first of them that the record holds.
    private function read(ProjectNameContext $ctx, mixed $record, ?array $headers, string $at): ?array
    {
        $stated = fn (mixed $path): mixed => self::valueAt($path, $record, $headers);
        $each = fn (?array $paths): array => array_filter(array_map($stated, $paths ?? []), fn ($val) => null !== $val);
        $fact = null;
        foreach ($this->facts($ctx->point) as $one) {
            if (!in_array($stated($one['url']), [null, ''], true)) {
                $fact = $one;
                break;
            }
        }
        if (null === $fact) {
            return null;
        }
        $url = ProjectNamePlain::wireText($stated($fact['url']));
        $base = ProjectNameBinaryLinkRequest::parsed($at);
        $send = $fact['send'] ?? [];
        $named = $fact['headers'] ?? null;
        $form = $this->writes() && !isset($fact['session']) ?
            self::formOf($stated($fact['fields'] ?? null), $send['file'] ?? null) : null;
        $method = $stated($fact['method'] ?? null) ?: ($send['method'] ?? null) ?:
            (!$this->writes() ? 'GET' : (null === $form ? 'PUT' : 'POST'));
        return [
            'url' => ProjectNameBinaryLinkRequest::urlOf($ctx, $url, $base),
            // The request that answered it, where there was one.
            'from' => $base,
            'relative' => 1 !== preg_match(self::ROOTED, $url),
            'fact' => $fact,
            'method' => strtoupper(ProjectNamePlain::wireText($method)),
            'headers' => array_replace(ProjectNameBinaryLinkRequest::headerTexts($send['headers'] ?? null),
                ProjectNameBinaryLinkRequest::headerTexts(is_string($named) ? $stated($named) : $each($named))),
            'form' => $form,
            'completes' => $each($fact['complete']['fields'] ?? null),
            'digest' => self::digestOf($stated($fact['digest'] ?? null)),
            'ends' => ProjectNameBinaryLinkRequest::endOf($stated($fact['expires'] ?? null)),
            'used' => false,
        ];
    }

    private function missing(ProjectNameContext $ctx): ProjectNameError
    {
        ['entity' => $entity, 'slot' => $slot, 'op' => $op, 'select' => $select] = $this->call;
        $places = implode(' or ', array_column($this->facts($ctx->point), 'url'));
        return $ctx->make_error('binary_link_missing', "The binary slot \"{$slot}\" of entity " .
            "\"{$entity->get_name()}\" is " . ($this->writes() ? 'written' : 'read') . ' by a link, and ' .
            ($this->asks() ? 'the answer to ' : 'the record that the entity has from ') . $op .
            ($this->plain() ? '' : ' (' . self::actionOf($select) . ')') . ' holds none at ' .
            ('' === $places ? 'the place the model names' : $places) . '.');
    }

    private function take(array $link): void
    {
        $this->links++;
        $this->link = $link;
        $this->transfer['media'] = ($link['fact']['media'] ?? null) ?: '*/*';
        $this->transfer['digest'] = $link['digest'] ?? null;
    }

    // Asks the link's operation again, for a link under a key of its own.
    private function renew(ProjectNameContext $ctx): void
    {
        $utility = $ctx->utility;
        $result = $ctx->result;
        $this->transfer['leg'] = false;
        $this->transfer['link'] = null;
        self::rekey($ctx);
        unset($ctx->out['request']);
        [$ctx->out['request'], $err] = ($utility->make_request)($ctx);
        // The step that waits on this one holds the call's result.
        foreach (get_object_vars($ctx->result) as $name => $value) {
            $result->$name = $value;
        }
        $ctx->result = $result;
        if (null !== $err) {
            throw ProjectNameBinaryLinkRequest::raised($ctx, $err);
        }
        ($utility->result_basic)($ctx);
        ($utility->result_headers)($ctx);
        ($utility->result_body)($ctx);
        ($utility->graphql_errors)($ctx);
        if (null !== $result->err) {
            throw ProjectNameBinaryLinkRequest::raised($ctx, $result->err);
        }
        $this->held = false;
        $this->take($this->given($ctx));
    }

    // The answer that carries the file, or takes it, by a new link where one used
    // before is about to end or the far end refuses the one in hand: once each.
    private function fetch(ProjectNameContext $ctx, array $headers): array
    {
        $writes = $this->writes();
        $renewed = false;
        if ($this->link['used'] && self::due($this->link) && $this->renewable()) {
            $this->renew($ctx);
        }
        for (;;) {
            $answer = $this->leg($ctx, $headers);
            $status = $ctx->result->status;
            if (in_array($status, [200, 206], true) || ($writes && 200 <= $status && $status < 300)) {
                return $answer;
            }
            if (!$renewed && 400 <= $status && $status < 500 && !in_array($status, self::STANDING, true) &&
                $this->renewable() && (!$writes || $this->transfer['source']->replayable())) {
                ProjectNameTransfer::cancelBody($answer);
                $this->renew($ctx);
                $renewed = true;
                continue;
            }
            throw in_array($status, self::GONE, true) ?
                ProjectNameBinaryLinkRequest::failed($ctx, $answer, 'The link to the file is no longer accepted',
                    'binary_link_expired') :
                ProjectNameBinaryLinkRequest::failed($ctx, $answer, 'The file could not be ' .
                    ($writes ? 'written' : 'read') . ' by its link');
        }
    }

    private function leg(ProjectNameContext $ctx, array $headers): array
    {
        $link = $this->link;
        $transfer = $this->transfer;
        $writes = $this->writes();
        $method = $link['method'];
        $moving = self::METHODS[$this->call['direction']];
        ProjectNameBinaryLinkRequest::admit($ctx, $link, $method, in_array($method, $moving, true) ? null :
            "it is for a {$method}, and a file is " . ($writes ? 'written' : 'read') . ' with ' .
            implode(' or ', $moving));

        $this->link['used'] = true;
        $this->legs++;
        $transfer['link'] = $link['fact'];
        $transfer['leg'] = true;
        $ctx->result->status = -1;

        $sent = ['method' => $method, 'signal' => $ctx->ctrl->signal, 'transfer' => $transfer,
            'headers' => array_replace($link['headers'], $headers)];
        $plan = null;
        try {
            if ($writes) {
                $plan = $this->load($ctx, $link, $sent);
            } else {
                $transfer['attempt'] = $this->legs;
            }
            $answer = ProjectNameBinaryLinkRequest::answered($ctx, $this->feature->ready($ctx, $transfer, $method,
                fn (): array => ProjectNameBinaryLinkRequest::ask($ctx, $link, $sent)));
        } catch (\Exception $err) {
            // A source that failed as it was read says why; the transport names itself.
            throw $plan?->failure ?? $err;
        } finally {
            $plan?->release();
        }
        if ($writes && null === $plan) {
            $transfer['count'] = $transfer['total'];
        }
        ProjectNameBinaryLinkRequest::noted($ctx, $link, $answer);
        return $answer;
    }

    // Puts the file into a write's request, as it is or in the link's form. A source
    // read as it is sent goes by a plan, any other from memory.
    private function load(ProjectNameContext $ctx, array $link, array &$sent): ?ProjectNameBodyPlan
    {
        $transfer = $this->transfer;
        $source = $transfer['source'];
        $form = $link['form'] ?? null;
        $media = $this->media($ctx, $link['fact']);
        if (null === $form) {
            $type = ($sent['headers']['content-type'] ?? '') ?: $source->type ?: $media ?? self::OCTET_MEDIA;
            $body = $source instanceof ProjectNameBinarySource ? $source->data :
                new ProjectNameBodyPlan([$source], $type);
        } else {
            ['type' => $type, 'body' => $body] = self::encodeForm($ctx, $form, $source, $media);
        }
        $sent['headers']['content-type'] = $type;
        unset($sent['headers']['content-length']);
        if ($body instanceof ProjectNameBodyPlan) {
            ProjectNameMakeFetchDef::planBody($ctx, $body, $sent);
            return $body;
        }
        $transfer['attempt'] = $transfer['attempt'] + 1;
        $transfer['count'] = 0;
        $sent['body'] = $body;
        return null;
    }

    // The type the model declares for the slot, where it is one and no pattern:
    // that of the operation that writes it directly, else the link's.
    private function media(ProjectNameContext $ctx, array $fact): ?string
    {
        $direct = null;
        foreach (self::pointsOf($ctx, $this->call['entity'], $this->call['filed']['op'] ?? '') as $point) {
            if ('raw' === ($point['body']['kind'] ?? null) &&
                $this->call['slot'] === self::actionOf($point['select'] ?? null)) {
                $direct ??= $point['body']['media'] ?? null;
            }
        }
        foreach ([$direct, $fact['media'] ?? null] as $media) {
            if (is_string($media) && '' !== $media && !str_contains($media, '*')) {
                return $media;
            }
        }
        return null;
    }

    private static function pointsOf(ProjectNameContext $ctx, object $entity, string $op): array
    {
        return $ctx->config['entity'][$entity->get_name()]['op'][$op]['points'] ?? [];
    }

    private static function actionOf(?array $select): string
    {
        return $select['$action'] ?? '';
    }

    // The value a part's path names, in an answer's record or among its headers.
    private static function valueAt(mixed $path, mixed $record, ?array $headers): mixed
    {
        if (!is_string($path) || '' === $path) {
            return null;
        }
        if (str_starts_with($path, self::HEADER)) {
            $value = ProjectNameMedia::headerValue($headers, strtolower(substr($path, strlen(self::HEADER))));
            return '' === $value ? null : $value;
        }
        foreach (explode('.', $path) as $name) {
            $record = \Voxgig\Struct\Struct::getprop($record, $name);
        }
        return $record;
    }

    // Null where the link states no field, and names none for the file.
    private static function formOf(mixed $stated, ?string $named): ?array
    {
        $file = $named ?: self::FORM_FILE;
        $fields = array_filter(ProjectNamePlain::nameMap($stated) ?? [],
            fn (mixed $value, int|string $name): bool => null !== $value && $file !== (string)$name,
            ARRAY_FILTER_USE_BOTH);
        return null === $named && [] === $fields ? null : ['fields' => $fields, 'file' => $file];
    }

    // A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field. Anything
    // else counts as none.
    public static function digestOf(mixed $stated): ?array
    {
        $text = is_string($stated) ? trim($stated) : '';
        if (isset(self::HEX[strlen($text)]) && ctype_xdigit($text)) {
            return ['algorithm' => self::HEX[strlen($text)], 'value' => base64_encode(hex2bin($text))];
        }
        $field = 1 === preg_match('~^(sha-(?:256|512))=:([a-z0-9+/]+={0,2}):\z~i', $text, $part);
        $bare = rtrim($field ? $part[2] : $text, '=');
        $algorithm = 1 === preg_match('~^[a-z0-9+/]+\z~i', $bare) ? self::BASE64[strlen($bare)] ?? null : null;
        if (null === $algorithm || ($field && strtolower($part[1]) !== $algorithm)) {
            return null;
        }
        return ['algorithm' => $algorithm, 'value' => str_pad($bare, 4 * (int)ceil(strlen($bare) / 4), '=')];
    }

    // The form that a link takes its file in, by the encoder that the SDK's own
    // multipart bodies have.
    private static function encodeForm(ProjectNameContext $ctx, array $form, ProjectNameBinarySourceBase $source,
        ?string $media): array
    {
        $encode = $ctx->utility->codec['multipart'] ?? null;
        if (!is_callable($encode)) {
            throw $ctx->make_error('body_codec_missing', 'This SDK was generated without a multipart encoder.');
        }
        $at = clone $ctx;
        $at->point = ['body' => ['kind' => 'multipart', 'fields' => [
            ...array_map(fn (int|string $name): array => ['name' => (string)$name], array_keys($form['fields'])),
            ['name' => $form['file'], 'binary' => true, 'media' => $media],
        ]]];
        $encoded = $encode($at, $form['fields'], [$form['file'] => $source]);
        return $encoded instanceof ProjectNameError ? throw $encoded : $encoded;
    }

    // Whether a link the entity's record held can still be used: it states no end,
    // or a time that is not near. A lifetime counts from an answer long past, and an
    // end in a header went with that answer.
    private static function fresh(array $link, mixed $record): bool
    {
        $expires = $link['fact']['expires'] ?? '';
        if (null !== $link['ends']) {
            return !$link['ends']['lasting'] && !self::due($link);
        }
        return !str_starts_with($expires, self::HEADER) && null === self::valueAt($expires, $record, null);
    }

    private static function due(array $link): bool
    {
        return isset($link['ends']) && $link['ends']['at'] - 1000 * microtime(true) < self::MARGIN;
    }

    private static function shown(array $link): array
    {
        $fact = $link['fact'];
        $out = ['url' => $link['url']] +
            (isset($fact['session']) ? ['session' => $fact['session']] : ['method' => $link['method']]) +
            ['headers' => $link['headers']];
        if (null !== $link['form']) {
            $out += $link['form'];
        }
        if (null !== $link['ends']) {
            $out['expires'] = ProjectNameBinaryLinkRequest::isoTime($link['ends']['at']);
        }
        if ('write' === $fact['dir'] && isset($fact['complete'])) {
            $out['complete'] = self::endArgs($link);
        }
        return $out;
    }

    // What the operation that ends a write takes beside the arguments of the match.
    private static function endArgs(array $link): array
    {
        $action = $link['fact']['complete']['action'] ?? null;
        return array_replace(null === $action ? [] : ['$action' => $action], $link['completes'] ?? []);
    }

    // A server that honours the first request's key would answer it again, with the
    // link that has just been refused.
    private static function rekey(ProjectNameContext $ctx): void
    {
        $name = strtolower(ProjectNameBinaryLinkRequest::keyHeader($ctx));
        $sent = null;
        foreach (array_keys($ctx->spec->headers) as $key) {
            $sent ??= $name === strtolower((string)$key) ? $key : null;
        }
        if (null === $sent) {
            return;
        }
        ProjectNamePrepareHeaders::dropHeaders($ctx->spec->headers, [$name]);
        foreach ($ctx->client->features as $feature) {
            if ('idempotency' === ($feature->name ?? null)) {
                $feature->PreRequest($ctx);
            }
        }
        if ('' === ProjectNameMedia::headerValue($ctx->spec->headers, $name)) {
            $ctx->spec->headers[$sent] = bin2hex(random_bytes(12));
        }
    }
}

// A file at a URL the caller holds, with a slot handle's methods. There is no
// operation to ask for another link, so its first refusal fails.
class ProjectNameBinaryLink implements \JsonSerializable
{
    private ProjectNameContext $ctx;
    private string $url;
    private ?float $ends;

    public function __construct(ProjectNameContext $root, mixed $url, private array $opts = [])
    {
        $this->ctx = ($root->utility->make_context)(['opname' => 'direct'], $root);
        $this->url = ProjectNameBinaryLinkRequest::urlOf($this->ctx, $url,
            ProjectNameBinaryLinkRequest::baseOf($this->ctx));
        if (isset($opts['session']) && null === ProjectNameBinarySessions::plugin($opts['session'])) {
            throw $this->ctx->make_error('binary_link_refused', 'The session option of $client->binary()->link() ' .
                'names no upload session that this SDK knows.');
        }
        // A number of seconds counts from here, not from each call.
        $this->ends = ProjectNameBinaryLinkRequest::endOf($opts['expires'] ?? null)['at'] ?? null;
        ProjectNameTransfer::registerCapability($this->ctx, $this->url);
    }

    /**
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return string
     */
    public function bytes(?array $opts = null, ?array $ctrl = null): string
    {
        return $this->feature()->bytes($this->call('read'), $opts, $ctrl);
    }

    /**
     * @param mixed $source
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function put(mixed $source, ?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->feature()->put($this->call('write'), $source, $opts, $ctrl);
    }

    /**
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function stream(?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->feature()->stream($this->call('read'), $opts, $ctrl);
    }

    /**
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function open(?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->stream($opts, $ctrl);
    }

    /**
     * @param mixed $sink
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function pipe(mixed $sink, ?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->feature()->pipe($this->call('read'), $sink, $opts, $ctrl);
    }

    /**
     * @param mixed $path
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function save(mixed $path, ?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->feature()->save($this->call('read'), $path, $opts, $ctrl);
    }

    /**
     * @param mixed $dir
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function saveInto(mixed $dir, ?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->feature()->saveInto($this->call('read'), $dir, $opts, $ctrl);
    }

    /**
     * @return array<mixed>|null
     */
    public function info(): ?array
    {
        return $this->feature()->info($this, '');
    }

    /**
     * @return array<mixed>|null
     */
    public function token(): ?array
    {
        return $this->feature()->token($this, '');
    }

    public function get_name(): string
    {
        return 'link';
    }

    public function get_client(): mixed
    {
        return $this->ctx->client;
    }

    public function match_get(): array
    {
        return [];
    }

    // A secret: nothing that prints the link shows it.
    public function url(): string
    {
        return $this->url;
    }

    public function jsonSerialize(): array
    {
        return ['binary$' => 'link'];
    }

    public function __debugInfo(): array
    {
        return $this->jsonSerialize();
    }

    public function fact(string $dir): array
    {
        return array_filter(['url' => '', 'slot' => '', 'dir' => $dir, 'media' => $this->opts['type'] ?? null,
            'session' => $this->opts['session'] ?? null], fn ($value) => null !== $value);
    }

    // The link as a call uses it, one past the end its caller stated refused: an
    // upload that is taken up again goes by the end in its token. The method given
    // is that of a write.
    public function at(ProjectNameContext $ctx, string $dir, bool $resumes): array
    {
        $opts = $this->opts;
        $session = isset($opts['session']);
        if ($session && 'read' === $dir) {
            throw ProjectNameBinaryLinkRequest::refused($ctx, 'it opens an upload session, which is written and ' .
                'never read');
        }
        if (!$resumes && null !== $this->ends && $this->ends <= 1000 * microtime(true)) {
            throw $ctx->make_error('binary_link_expired', 'The link to the file ended at ' .
                ProjectNameBinaryLinkRequest::isoTime($this->ends) . '.');
        }
        return [
            'url' => $this->url, 'from' => ProjectNameBinaryLinkRequest::baseOf($ctx), 'fact' => $this->fact($dir),
            'method' => 'read' === $dir ? 'GET' : strtoupper((string)(($opts['method'] ?? null) ?: 'PUT')),
            'headers' => ProjectNameBinaryLinkRequest::headerTexts($opts['headers'] ?? null),
            'form' => null, 'digest' => ProjectNameBinaryLinkCall::digestOf($opts['digest'] ?? null),
            'ends' => $session && null !== $this->ends ? ['at' => $this->ends, 'lasting' => false] : null,
            'used' => false,
        ];
    }

    private function feature(): object
    {
        return $this->ctx->client->_binary;
    }

    private function call(string $dir): array
    {
        return ['entity' => $this, 'slot' => '', 'op' => 'direct', 'select' => [], 'direction' => $dir,
            'filed' => [], 'url' => $this->url, 'ctx' => $this->ctx];
    }
}

class ProjectNameBinaryIndirectPlugin
{
    public static function plugin(): array
    {
        return [
            'name' => 'indirect',
            'source' => fn (ProjectNameContext $root, mixed $url, ?array $opts = null): ProjectNameBinaryLink =>
                new ProjectNameBinaryLink($root, $url, $opts ?? []),
            'read' => function (object $feature, array $call, ?array $opts, ?array $ctrl,
                \ArrayObject $transfer): void {
                (new ProjectNameBinaryLinkCall($feature, $call, $transfer))->run($opts, $ctrl);
            },
            'write' => function (object $feature, array $call, mixed $source, ?array $opts, ?array $ctrl,
                \ArrayObject $transfer): void {
                (new ProjectNameBinaryLinkCall($feature, $call, $transfer))->write($source, $opts, $ctrl);
            },
            // The link as data; no byte moves.
            'show' => function (object $feature, array $call, ?array $opts, ?array $ctrl,
                \ArrayObject $transfer): void {
                (new ProjectNameBinaryLinkCall($feature, $call, $transfer, true))->run($opts, $ctrl);
            },
            'abort' => ProjectNameBinaryLinkSession::abandon(...),
        ];
    }
}
