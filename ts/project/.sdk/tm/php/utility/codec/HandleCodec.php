<?php
declare(strict_types=1);

// ProjectName SDK utility: binary handle

require_once __DIR__ . '/../Media.php';
require_once __DIR__ . '/../Plain.php';
require_once __DIR__ . '/../../core/Error.php';

// An entity's named bytes. Each call is one run of the entity's own
// operation on the slot's point. In core only whole, in-memory bodies move;
// with the binary feature active, every call is the feature's, given
// `['entity', 'slot', 'op', 'select', 'direction']`. A slot, as the entity
// component derived it from the model, is the action whose points move its
// bytes ('' for the entity's own) and the operations that read and write
// them: `['action', 'read'?, 'write'?, 'omit'?]`. A read that is no load sends
// the entity's match as its data, less the names in `omit`. The transfer is an
// object so the operation's raw read can hand the bytes back through it.
class ProjectNameBinaryHandle
{
    private mixed $entity;
    private string $slot;
    private ?array $def;

    /**
     * @param mixed $entity
     * @param array<mixed> $slots
     * @param string|null $slot
     * @param \Closure|null $held gives the entity's match as it holds it
     */
    public function __construct(mixed $entity, array $slots, ?string $slot = null, private ?\Closure $held = null)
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
        $call = $this->call('read', $opts);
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

    // Sends a source as the slot's body; answers the entity.
    /**
     * @param mixed $source
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function put(mixed $source, ?array $opts = null, ?array $ctrl = null): mixed
    {
        $call = $this->call('write');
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

    // The body as it arrives, at constant memory: an iterable of chunks.
    // A body cut short fails once; only save() resumes.
    /**
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function stream(?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->needed('stream')->stream($this->call('read', $opts), $opts, $ctrl);
    }

    /**
     * @param array<mixed>|null $opts
     * @param array<mixed>|null $ctrl
     * @return mixed
     */
    public function open(?array $opts = null, ?array $ctrl = null): mixed
    {
        return $this->needed('open')->stream($this->call('read', $opts), $opts, $ctrl);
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
        return $this->needed('pipe')->pipe($this->call('read', $opts), $sink, $opts, $ctrl);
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
        return $this->needed('save')->save($this->call('read', $opts), $path, $opts, $ctrl);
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
        return $this->needed('saveInto')->saveInto($this->call('read', $opts), $dir, $opts, $ctrl);
    }

    // What the server said of the last completed transfer of this slot.
    /**
     * @return array<mixed>|null
     */
    public function info(): ?array
    {
        if (null === $this->def) {
            throw new ProjectNameError('binary_slot_unknown',
                "Entity \"{$this->entity->get_name()}\" has no binary slot \"{$this->slot}\".");
        }
        return $this->feature()?->info($this->entity, $this->slot);
    }

    // The resume token of this slot's last download kept partial, if any.
    /**
     * @return array<mixed>|null
     */
    public function token(): ?array
    {
        if (null === $this->def) {
            throw new ProjectNameError('binary_slot_unknown',
                "Entity \"{$this->entity->get_name()}\" has no binary slot \"{$this->slot}\".");
        }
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
            throw $this->inactive($what);
        }
        return $feature;
    }

    private function call(string $way, ?array $opts = null): array
    {
        $def = $this->direction($way);
        $op = $def[$way];
        $select = [];
        if ('read' === $way && 'load' !== $op) {
            $this->whole($op, $opts);
            $select = $this->data($op, $def['omit'] ?? [], $opts['args'] ?? null);
        }
        if ('' !== (string)($def['action'] ?? '')) {
            $select['$action'] = $def['action'];
        }
        return ['entity' => $this->entity, 'slot' => $this->slot, 'op' => $op, 'select' => $select,
            'direction' => $way];
    }

    // The data of a read that sends some: the entity's match as it holds it, its
    // files among them, and over it what this one call adds.
    private function data(string $op, array $omit, mixed $args): array
    {
        $added = null === $args ? [] : ProjectNamePlain::record($args);
        if (null === $added || ([] !== $added && array_is_list($added))) {
            throw new ProjectNameError('request_args_invalid', 'The args option holds names with their values: ' .
                "the fields that the operation \"{$op}\" takes.");
        }
        $held = null === $this->held ? [] : ($this->held)();
        $data = array_replace(array_diff_key($held, array_flip($omit)), $added);
        unset($data['$action']);
        return $data;
    }

    // Only a GET answers part of a file: any other read is asked for all of it.
    private function whole(string $op, ?array $opts): void
    {
        foreach ([['binary_range_invalid', 'range', null !== ($opts['range'] ?? null)],
            ['binary_resume_invalid', 'resume token', null !== ($opts['resume'] ?? null)],
            ['binary_resume_invalid', 'keepPartial', true === ($opts['keepPartial'] ?? null)],
        ] as [$code, $what, $asked]) {
            if ($asked) {
                throw new ProjectNameError($code, "The binary slot \"{$this->slot}\" of entity " .
                    "\"{$this->entity->get_name()}\" takes no {$what}: its operation \"{$op}\" reads the file in " .
                    'one piece.');
            }
        }
    }

    private function direction(string $way): array
    {
        $entity = $this->entity->get_name();
        if (null === $this->def) {
            throw new ProjectNameError('binary_slot_unknown',
                "Entity \"{$entity}\" has no binary slot \"{$this->slot}\".");
        }
        if (null === ($this->def[$way] ?? null)) {
            throw new ProjectNameError('binary_slot_direction', "The binary slot \"{$this->slot}\" of entity " .
                "\"{$entity}\" cannot be " . ('read' === $way ? 'read' : 'written') . '.');
        }
        return $this->def;
    }

    private function inactive(string $what): ProjectNameError
    {
        return new ProjectNameError('binary_feature_inactive', "The binary slot \"{$this->slot}\" of entity " .
            "\"{$this->entity->get_name()}\" cannot {$what} without the binary feature; in core it answers " .
            'bytes() and put().');
    }
}
