<?php
declare(strict_types=1);

// ProjectName SDK utility: binary handle

require_once __DIR__ . '/../Media.php';
require_once __DIR__ . '/../Binary.php';
require_once __DIR__ . '/../../core/Error.php';

// An entity's named bytes. Each call is one run of the entity's own
// operation on the slot's point. In core only whole, in-memory bodies move;
// with the binary feature active, every call is the feature's, given
// `['entity', 'slot', 'op', 'select', 'direction', 'filed'?]`: `filed` is set
// where a link moves the bytes, and is the call that would move them directly.
// A slot, as the entity component derived it from the model, is the action
// whose points move its bytes ('' for the entity's own), the operations that
// read and write them, the most bytes that write takes, and, by direction, the
// operation that hands out a link to them: `['action', 'read'?, 'write'?,
// 'max'?, 'link'?]`. `session` in a write's link names the kinds of upload
// session that it can open. The transfer is an object so the operation's raw
// read can hand the bytes back through it.
class ProjectNameBinaryHandle
{
    private mixed $entity;
    private string $slot;
    private ?array $def;

    /**
     * @param mixed $entity
     * @param array<mixed> $slots
     * @param string|null $slot
     */
    public function __construct(mixed $entity, array $slots, ?string $slot = null)
    {
        $this->entity = $entity;
        $this->slot = $slot ?? '';
        $this->def = $slots[$this->slot] ?? null;
    }

    /**
     * @return string
     */
    public function name(): string
    {
        return $this->slot;
    }

    // The whole body, or one range of it, within maxBuffer.
    /**
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return string
     */
    public function bytes(?array $opts = null, ?array $ctrl = null): string
    {
        $call = $this->call('read');
        $feature = $this->feature();
        if (null !== $feature) {
            return $feature->bytes($call, $opts, $ctrl);
        }
        if (null !== ($opts['range'] ?? null)) {
            throw $this->inactive('read a range');
        }
        $transfer = new \ArrayObject(['slot' => $this->slot, 'direction' => 'read']);
        $this->entity->{$call['op']}($call['select'], array_merge($ctrl ?? [], ['transfer' => $transfer]));
        return (string)($transfer['bytes'] ?? '');
    }

    // Sends a source as the slot's body, or the rest of it to the upload session
    // of the token given as `resume`; answers the entity.
    /**
     * @param mixed $source
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function put(mixed $source, ?array $opts = null, ?array $ctrl = null): mixed
    {
        $call = null === ($opts['resume'] ?? null) ? $this->call('write', $source, $opts) : $this->resumed();
        $feature = $this->feature();
        if (null !== $feature) {
            return $feature->put($call, $source, $opts, $ctrl);
        }
        $transfer = new \ArrayObject(['slot' => $this->slot, 'direction' => 'write']);
        $this->entity->{$call['op']}(
            array_merge($call['select'], [ProjectNameMedia::RAW_BODY => $source]),
            array_merge($ctrl ?? [], ['transfer' => $transfer]));
        return $this->entity;
    }

    // Where the slot's bytes move, for a caller that moves them itself: a
    // capability, so a secret. The entity's record is left as it is.
    /**
     * @param string $way
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return array<mixed>|null
     */
    public function link(string $way, ?array $opts = null, ?array $ctrl = null): ?array
    {
        $call = $this->linked($way);
        return $this->feature()->link($call, $opts, $ctrl);
    }

    // The body as it arrives, at constant memory: an iterable of chunks.
    // A body cut short fails once; only save() resumes.
    /**
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function stream(?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->needed('stream')->stream($this->call('read'), $opts, $ctrl);
    }

    /**
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function open(?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->needed('open')->stream($this->call('read'), $opts, $ctrl);
    }

    // The body copied into a stream resource or a callable; answers the entity.
    /**
     * @param mixed $sink
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function pipe(mixed $sink, ?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->needed('pipe')->pipe($this->call('read'), $sink, $opts, $ctrl);
    }

    // The body written to the caller's path; answers the entity.
    /**
     * @param mixed $path
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function save(mixed $path, ?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->needed('save')->save($this->call('read'), $path, $opts, $ctrl);
    }

    // Under the server's name, once made safe; answers the entity.
    /**
     * @param mixed $dir
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function saveInto(mixed $dir, ?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->needed('saveInto')->saveInto($this->call('read'), $dir, $opts, $ctrl);
    }

    // What the server said of the last completed transfer of this slot.
    /**
     * @return array<mixed>|null
     */
    public function info(): ?array
    {
        $this->known();
        return $this->feature()?->info($this->entity, $this->slot);
    }

    // What resumes this slot's last partial download or session upload: a secret.
    /**
     * @return array<mixed>|null
     */
    public function token(): ?array
    {
        $this->known();
        $feature = $this->feature();
        return null !== $feature && method_exists($feature, 'token') ? $feature->token($this->entity, $this->slot) : null;
    }

    private function feature(): mixed
    {
        return $this->entity->get_client()->_binary;
    }

    private function needed(string $what): mixed
    {
        $feature = $this->feature();
        if (null === $feature) {
            throw null !== $this->def && null === ($this->def['read'] ?? null) && null !== $this->linkOf('read') ?
                $this->unlinked('read') : $this->inactive($what);
        }
        return $feature;
    }

    private function call(string $way, mixed $source = null, ?array $opts = null): array
    {
        $def = $this->known();
        if (null !== $this->linkOf($way) && (null === ($def[$way] ?? null) || $this->over($def, $source, $opts))) {
            return $this->linked($way);
        }
        $def = $this->direction($way);
        return $this->of($way, $def[$way], (string)($def['action'] ?? ''));
    }

    private function resumed(): array
    {
        $def = $this->known();
        $link = $this->linkOf('write');
        if (null === ($link['session'] ?? null) && (null !== ($def['write'] ?? null) || null !== $link)) {
            throw new ProjectNameError('binary_resume_invalid', $this->named() . ' is not written in an upload ' .
                'session, so no token resumes a write of it.');
        }
        return $this->linked('write');
    }

    // More than the direct write takes, which goes by the link where this SDK can.
    private function over(array $def, mixed $source, ?array $opts): bool
    {
        $most = $def['max'] ?? null;
        $size = ProjectNameBinaryUtility::asSource($source)?->size();
        if (null === $size && null !== ($this->linkOf('write')['session'] ?? null)) {
            $size = $opts['size'] ?? null;
        }
        return null !== $most && (is_int($size) || is_float($size)) && $most < $size && $this->links();
    }

    private function links(): bool
    {
        $feature = $this->feature();
        return null !== $feature && method_exists($feature, 'source') && null !== $feature->source('link');
    }

    private function linkOf(string $way): ?array
    {
        $link = $this->def['link'][$way] ?? null;
        return is_array($link) ? $link : null;
    }

    // The call that gets the slot's link, filed as the one it stands for.
    private function linked(string $way): array
    {
        $def = $this->known();
        $link = $this->linkOf($way);
        if (null === $link) {
            throw $this->refused($way, ' by a link.');
        }
        if (!$this->links()) {
            throw $this->unlinked($way);
        }
        $writes = in_array($link['op'], ['create', 'update', 'patch'], true) ? $link['op'] : 'update';
        $filed = ['op' => $def[$way] ?? ('read' === $way ? 'load' : $writes), 'action' => $this->slot];
        return $this->of($way, $link['op'], (string)($link['action'] ?? '')) + ['filed' => $filed];
    }

    private function of(string $way, string $op, string $action): array
    {
        return [
            'entity' => $this->entity,
            'slot' => $this->slot,
            'op' => $op,
            'select' => '' === $action ? [] : ['$action' => $action],
            'direction' => $way,
        ];
    }

    // An unknown slot is refused, never answered empty.
    private function known(): array
    {
        if (null === $this->def) {
            throw new ProjectNameError('binary_slot_unknown',
                "Entity \"{$this->entity->get_name()}\" has no binary slot \"{$this->slot}\".");
        }
        return $this->def;
    }

    private function direction(string $way): array
    {
        $def = $this->known();
        if (null === ($def[$way] ?? null)) {
            throw $this->refused($way, '.');
        }
        return $def;
    }

    private function refused(string $way, string $why): ProjectNameError
    {
        return new ProjectNameError('binary_slot_direction', $this->named() . ' cannot be ' .
            ('read' === $way ? 'read' : 'written') . $why);
    }

    private function unlinked(string $way): ProjectNameError
    {
        return new ProjectNameError('binary_feature_inactive', $this->named() . ' is ' .
            ('read' === $way ? 'read' : 'written') . " by a link: that needs the binary feature's indirect " .
            'plugin, which this SDK does not have active.');
    }

    private function inactive(string $what): ProjectNameError
    {
        return new ProjectNameError('binary_feature_inactive', $this->named() . " cannot {$what} without the " .
            'binary feature; in core it answers bytes() and put().');
    }

    private function named(): string
    {
        return "The binary slot \"{$this->slot}\" of entity \"{$this->entity->get_name()}\"";
    }
}
