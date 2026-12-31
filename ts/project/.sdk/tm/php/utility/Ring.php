<?php
declare(strict_types=1);

// ProjectName SDK utility: ring

require_once __DIR__ . '/struct/Struct.php';

// Stands in a form where a value holds itself, so that no later walk runs on
// and on, and knows the form of the value it stands for.
final class ProjectNameLoop
{
    public const TEXT = 'a circular reference';

    private mixed $form = null;

    public function standFor(mixed $form): void
    {
        $this->form = $form;
    }

    public function form(): mixed
    {
        return $this->form;
    }
}

// A value that holds itself: an object, or an array held by reference.
class ProjectNameRing
{
    // The levels a value may have before it is looked at for one that holds itself.
    private const DEPTH = 64;

    // A copy of one's own of a value or its form, as Struct::clone makes it. That
    // has no end for a value that holds itself, whose copy here does so too. An
    // instance of a class is kept as it is, unless `$whole`.
    /**
     * @param mixed $val
     * @param bool $whole
     * @return mixed
     */
    public static function copy(mixed $val, bool $whole = true): mixed
    {
        $made = [];
        return $whole && null === self::at($val) ? \Voxgig\Struct\Struct::clone($val) :
            self::copyIn($val, $whole, $made);
    }

    private static function copyIn(mixed $val, bool $whole, array &$made): mixed
    {
        if (is_array($val)) {
            $out = [];
            self::fill($out, $val, $whole, $made);
            return $out;
        }
        $items = self::items($val, $whole);
        if (null === $items) {
            return $val;
        }
        $id = spl_object_id($val);
        if (!isset($made[$id])) {
            $made[$id] = new \stdClass();
            $copies = [];
            self::fill($copies, $items, $whole, $made);
            foreach ($copies as $key => $item) {
                $made[$id]->$key = $item;
            }
        }
        return $made[$id];
    }

    private static function fill(array &$out, array $items, bool $whole, array &$made): void
    {
        foreach ($items as $key => $item) {
            $form = $item instanceof ProjectNameLoop ? $item->form() ?? $item : $item;
            $ref = is_array($form) && $form !== $item ? spl_object_id($item) : self::refOf($items, $key);
            if (null === $ref) {
                $out[$key] = self::copyIn($form, $whole, $made);
                continue;
            }
            if (!isset($made[$ref])) {
                $made[$ref] = [];
                self::fill($made[$ref], $form, $whole, $made);
            }
            $out[$key] = &$made[$ref];
        }
    }

    // The dotted place where a value first meets one that holds it, or null. An
    // instance of a class is not looked into, unless `$whole`.
    /**
     * @param mixed $val
     * @param bool $whole
     * @return ?string
     */
    public static function at(mixed $val, bool $whole = true): ?string
    {
        $met = [];
        $at = self::deep($val, self::DEPTH, $whole) ? self::find($val, $whole, $met) : null;
        return null === $at ? null : implode('.', $at);
    }

    private static function deep(mixed $val, int $levels, bool $whole): bool
    {
        $items = self::items($val, $whole);
        if (null === $items || 0 === $levels) {
            return null !== $items || $val instanceof ProjectNameLoop;
        }
        foreach ($items as $item) {
            if ((is_array($item) || is_object($item)) && self::deep($item, $levels - 1, $whole)) {
                return true;
            }
        }
        return false;
    }

    // The values a walk has met: true while it is within one, false from then on.
    private static function find(mixed $val, bool $whole, array &$met, ?string $ref = null): ?array
    {
        $id = is_object($val) ? spl_object_id($val) : $ref;
        if ($val instanceof ProjectNameLoop || (null !== $id && true === ($met[$id] ?? null))) {
            return [];
        }
        $items = self::items($val, $whole);
        if (null === $items || (null !== $id && isset($met[$id]))) {
            return null;
        }
        if (null !== $id) {
            $met[$id] = true;
        }
        foreach ($items as $key => $item) {
            $at = self::find($item, $whole, $met, self::refOf($items, $key));
            if (null !== $at) {
                return [(string)$key, ...$at];
            }
        }
        if (null !== $id) {
            $met[$id] = false;
        }
        return null;
    }

    // An array has an identity only where it is held by reference.
    /**
     * @param array<mixed> $items
     * @param int|string $key
     * @return ?string
     */
    public static function refOf(array $items, int|string $key): ?string
    {
        return is_array($items[$key]) ? \ReflectionReference::fromArrayElement($items, $key)?->getId() : null;
    }

    // What a list or a map holds, or null where a value is neither.
    private static function items(mixed $val, bool $whole): ?array
    {
        if (is_array($val) || $val instanceof \stdClass) {
            return is_array($val) ? $val : get_object_vars($val);
        }
        return $whole && is_object($val) && !is_callable($val) && !($val instanceof \UnitEnum) &&
            !($val instanceof ProjectNameLoop) ? get_object_vars($val) : null;
    }
}
