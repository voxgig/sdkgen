<?php
declare(strict_types=1);

// ProjectName SDK utility: plain

require_once __DIR__ . '/struct/Struct.php';
require_once __DIR__ . '/Binary.php';
require_once __DIR__ . '/MakeUrl.php';

// Stands where a value holds itself, so that no later walk runs on and on.
enum ProjectNameLoop: string
{
    case Mark = 'a circular reference';
}

// One reading of a value. The forms hold what it has reached: the mark until a
// form is known, and from then on where that form holds a mark, so what a walk
// gives never outgrows what it was given.
final class ProjectNameWalk
{
    /** @var array<int|string, array{0: object, 1: mixed}> */
    public array $forms = [];
    public int $loops = 0;
    // Whether it met a value JSON has no form for.
    public bool $formless = false;

    // A copy shares nothing with what the program holds. `text` gives what an
    // object with a text of its own becomes, where it is not what it holds, and
    // `root` is read for its names, whatever its text.
    public function __construct(
        public readonly bool $copies = false,
        public readonly ?\Closure $text = null,
        public readonly mixed $root = null
    ) {
    }
}

class ProjectNamePlain
{
    // As deep as json_encode goes. A walk goes twice as deep, so what it cuts off
    // is never sent.
    private const MAXDEPTH = 512;

    // Content for a file slot or a raw body: no part of a record, whatever text
    // or JSON it has.
    private const KEPT = [
        ProjectNameLoop::class, \SplFileInfo::class, ProjectNameBinarySourceBase::class,
        ProjectNameBodyPlan::class, ProjectNameBodyReader::class, ProjectNameResponseStream::class,
    ];

    // What a program passes, as the values JSON has, or the same value where
    // nothing in it changes. One JSON has no form for stays, and so does an object
    // with a text of its own, which a path and a header send. In a body it is what
    // it holds.
    /**
     * @param mixed $val
     * @param mixed $root
     * @return mixed
     */
    public static function plain(mixed $val, mixed $root = null): mixed
    {
        return self::plainIn($val, 0, new ProjectNameWalk(text: static fn (object $own): object => $own, root: $root));
    }

    // A value as the server that gets it in a URL reads it.
    /**
     * @param mixed $val
     * @return mixed
     */
    public static function sentForm(mixed $val): mixed
    {
        return self::plainIn($val, 0, new ProjectNameWalk(text: static fn (object $own): string => (string)$own));
    }

    // A whole query, where such an object is the names or the items it holds, else its text.
    /**
     * @param mixed $val
     * @param mixed $point
     * @return mixed
     */
    public static function queryForm(mixed $val, mixed $point): mixed
    {
        $query = self::plain($val, $val);
        if (!\Voxgig\Struct\Struct::isnode($query)) {
            return $query;
        }
        $out = is_array($query) ? $query : get_object_vars($query);
        foreach ($out as $name => $item) {
            $arg = ProjectNameParam::queryArg($point, (string)$name);
            $out[$name] = self::queryValue($item, 'deepObject' === \Voxgig\Struct\Struct::getprop($arg, 'style'));
        }
        return $out;
    }

    // An item goes out by its own text, and in brackets so does what is deeper.
    private static function queryValue(mixed $val, bool $deep): mixed
    {
        $own = self::hasText($val);
        $held = $own ? self::plain($val, $val) : $val;
        if (is_object($held) && !self::hollow($held)) {
            $held = get_object_vars($held);
        }
        if (!is_array($held)) {
            return $own ? (string)$val : $held;
        }
        return array_map(static fn (mixed $item): mixed => is_object($item) && self::goesAsText($item) ? (string)$item :
            ($deep ? self::sentForm($item) : self::bodyForm($item)), $held);
    }

    // Whether a list holds no list or map, but for objects with a text of their own.
    public static function isFlat(mixed $val): bool
    {
        return is_array($val) && array_is_list($val) && [] === array_filter($val, [self::class, 'isNode']);
    }

    /**
     * @param mixed $val
     * @return mixed
     */
    public static function bodyForm(mixed $val): mixed
    {
        return self::plainIn($val, 0, new ProjectNameWalk());
    }

    // Whether JSON has a value as it is, a few levels of maps and lists included.
    // Most of a body is that, so a walk need not remember one.
    /**
     * @param mixed $val
     * @param int $levels
     * @return bool
     */
    public static function settled(mixed $val, int $levels = 4): bool
    {
        if (!is_array($val) && !($val instanceof \stdClass)) {
            return !is_object($val);
        }
        if (0 === $levels) {
            return false;
        }
        foreach ($val as $item) {
            if ((is_array($item) || is_object($item)) && !self::settled($item, $levels - 1)) {
                return false;
            }
        }
        return true;
    }

    // A copy for the body, its maps arrays. An empty one is an ArrayObject:
    // Struct::transform makes a list of a stdClass, and leaves this and an object
    // JSON has no form for alone.
    /**
     * @param mixed $val
     * @return mixed
     */
    public static function copied(mixed $val): mixed
    {
        return self::plainIn($val, 0, new ProjectNameWalk(true));
    }

    // An array has an identity only where it is held by reference.
    private static function plainIn(
        mixed $val, int $depth, ProjectNameWalk $walk, ?\ReflectionReference $ref = null
    ): mixed {
        if (!is_array($val) && !is_object($val)) {
            return $val;
        }
        $held = $ref ?? $val;
        $id = is_array($held) ? '' : ($ref?->getId() ?? spl_object_id($val));
        $known = $walk->forms[$id][1] ?? null;
        if (2 * self::MAXDEPTH < $depth || ProjectNameLoop::Mark === $val || ProjectNameLoop::Mark === $known) {
            $walk->loops++;
            $walk->formless = true;
            return ProjectNameLoop::Mark;
        }
        if (null !== $known || (!$walk->copies && self::settled($val))) {
            return $known ?? $val;
        }
        if ('' === $id) {
            return self::plainItems($val, $depth, $walk);
        }
        $walk->forms[$id] = [$held, ProjectNameLoop::Mark];
        $before = $walk->loops;
        $form = is_array($val) ? self::plainItems($val, $depth, $walk) : self::plainObject($val, $depth, $walk);
        if ($before === $walk->loops) {
            $walk->forms[$id][1] = $form;
        }
        return $form;
    }

    private static function plainObject(object $val, int $depth, ProjectNameWalk $walk): mixed
    {
        $form = self::form($val);
        if (null !== $walk->text && $val !== $walk->root && self::hasText($val) && (string)$val !== $form) {
            return ($walk->text)($val);
        }
        if ($form !== $val) {
            return self::plainIn($form, $depth + 1, $walk);
        }
        if (self::hollow($val)) {
            $walk->formless = true;
            return $val;
        }
        $items = get_object_vars($val);
        // A typed model holds null for each member the program left unset.
        $given = str_starts_with($val::class, 'ProjectNameSDK\\') ?
            array_filter($items, static fn (mixed $item): bool => null !== $item) : $items;
        $out = self::plainItems($given, $depth, $walk);
        if ($walk->copies) {
            return [] === $out ? new \ArrayObject() : $out;
        }
        return $out === $items ? $val : (object)$out;
    }

    private static function plainItems(array $items, int $depth, ProjectNameWalk $walk): array
    {
        $news = [];
        foreach ($items as $key => $item) {
            if (!is_array($item) && !is_object($item)) {
                continue;
            }
            $ref = is_array($item) ? \ReflectionReference::fromArrayElement($items, $key) : null;
            $form = self::plainIn($item, $depth + 1, $walk, $ref);
            if ($walk->copies || $form !== $item) {
                $news[$key] = $form;
            }
        }
        if ([] === $news && !$walk->copies) {
            return $items;
        }
        // Built anew: to write into a copy would reach a member the caller holds by reference.
        $out = [];
        foreach ($items as $key => $item) {
            $out[$key] = array_key_exists($key, $news) ? $news[$key] : $item;
        }
        return $out;
    }

    // One step from an object towards JSON's form, or the object itself where it
    // is a map of its public properties, or has no form.
    private static function form(object $val): mixed
    {
        if (self::isMap($val) || self::kept($val)) {
            return $val;
        }
        // An entity of the SDK is its data.
        if (method_exists($val, 'data_get') && method_exists($val, 'match_get')) {
            $data = $val->data_get();
            return [] === $data ? new \stdClass() : $data;
        }
        if ($val instanceof \JsonSerializable) {
            $json = $val->jsonSerialize();
            if ($json !== $val) {
                return $json;
            }
        } elseif ($val instanceof \UnitEnum) {
            return $val instanceof \BackedEnum ? $val->value : $val->name;
        } elseif ($val instanceof \DateTimeInterface) {
            return self::isoText($val);
        } elseif ($val instanceof \DateTimeZone) {
            return $val->getName();
        }
        if (!self::isArray($val) && [] !== get_object_vars($val)) {
            return $val;
        }
        if ($val instanceof \Traversable) {
            return self::itemsOf($val);
        }
        return $val instanceof \Stringable && !($val instanceof \Throwable) ? (string)$val : $val;
    }

    // Whether a path and a header take an object's own text: not an error's, a
    // date's, nor a collection's.
    private static function hasText(mixed $val): bool
    {
        return $val instanceof \Stringable && !($val instanceof \Throwable) && !($val instanceof \DateTimeInterface) &&
            !($val instanceof \Traversable) && !self::kept($val);
    }

    // Whether an object goes out by a text, its own or a file's path.
    private static function goesAsText(object $val): bool
    {
        return self::hasText($val) || $val instanceof \SplFileInfo;
    }

    // Whether a value is a list or a map, and not an object with a text.
    /**
     * @param mixed $val
     * @return bool
     */
    public static function isNode(mixed $val): bool
    {
        return \Voxgig\Struct\Struct::isnode($val) && !(is_object($val) && self::goesAsText($val));
    }

    private static function kept(object $val): bool
    {
        foreach (self::KEPT as $kind) {
            if ($val instanceof $kind) {
                return true;
            }
        }
        return false;
    }

    // Empty or not, a map of its public properties. Empty, JSON's other two are one.
    private static function isMap(object $val): bool
    {
        return $val instanceof \stdClass || $val instanceof \SimpleXMLElement ||
            (self::isArray($val) && 0 === count($val));
    }

    // JSON has what these hold, and not their properties.
    private static function isArray(object $val): bool
    {
        return $val instanceof \ArrayObject || $val instanceof \ArrayIterator;
    }

    // ISO 8601 text, with as many digits of a second as there are, by threes.
    private static function isoText(\DateTimeInterface $val): string
    {
        $part = rtrim($val->format('u'), '0');
        $part = '' === $part ? '' : '.' . str_pad($part, 3 < strlen($part) ? 6 : 3, '0');
        return $val->format('Y-m-d\TH:i:s') . $part . $val->format('P');
    }

    // What a collection or an iterator gives: a list where its keys count up from
    // 0, as they do again for each `yield from`, else a map.
    private static function itemsOf(\Traversable $val): mixed
    {
        // The keys of these can count down, and reading one can empty it.
        if ($val instanceof \SplDoublyLinkedList || $val instanceof \SplHeap ||
            $val instanceof \SplPriorityQueue) {
            return iterator_to_array(clone $val, false);
        }
        $pairs = [];
        $items = [];
        $listed = true;
        $next = 0;
        foreach ($val as $key => $item) {
            $listed = $listed && is_int($key) && 0 <= $key && $key <= $next;
            $next = $listed ? max($next, $key + 1) : 0;
            $pairs[] = [self::keyName($key), $item];
            $items[] = $item;
        }
        if ($listed) {
            return $items;
        }
        return in_array(null, array_column($pairs, 0), true) ? $val : self::pairsMap($pairs);
    }

    // A name as its text, or null for one that has none.
    private static function keyName(mixed $key): ?string
    {
        $key = self::sentForm($key);
        return null === $key || is_scalar($key) ? self::wireText($key) : null;
    }

    // A name given twice holds the list of its values.
    private static function pairsMap(array $pairs): array
    {
        $held = [];
        foreach ($pairs as [$name, $val]) {
            $held[self::keyName($name)][] = $val;
        }
        return array_map(static fn (array $vals): mixed => 1 === count($vals) ? $vals[0] : $vals, $held);
    }

    // A value as its text in a URL, a header or a form, that of a list or a map
    // JSON's. PHP's own text for a boolean is 1 or nothing.
    /**
     * @param mixed $val
     * @return string
     */
    public static function wireText(mixed $val): string
    {
        if (is_bool($val)) {
            return $val ? 'true' : 'false';
        }
        if (is_float($val)) {
            return self::numberText($val);
        }
        if ($val instanceof \SplFileInfo) {
            return $val->getPathname();
        }
        if (self::hasText($val)) {
            return (string)$val;
        }
        $text = null === $val || is_scalar($val) ? (string)$val : self::jsonBody($val);
        return is_string($text) ? $text : '';
    }

    // Where the first value in an argument that has no text is, and what it is:
    // an item goes out by its own, what is deeper as JSON, and in brackets by its
    // own too.
    /**
     * @param mixed $val
     * @param list<int|string> $path
     * @param bool $whole
     * @param bool $deep
     * @return ?array{0: list<int|string>, 1: string}
     */
    public static function textless(mixed $val, array $path, bool $whole = true, bool $deep = false): ?array
    {
        $val = $whole ? self::plain($val) : $val;
        if (is_string($val) || (is_object($val) && self::goesAsText($val))) {
            return null;
        }
        if ($whole && (is_array($val) || (is_object($val) && !self::hollow($val)))) {
            foreach (\Voxgig\Struct\Struct::items($val) as [$name, $item]) {
                $found = self::textless($item, [...$path, $name], $deep, $deep);
                if (null !== $found) {
                    return $found;
                }
            }
            return null;
        }
        $found = self::written($val);
        return is_string($found) ? null : [[...$path, ...$found[0]], $found[1]];
    }

    // A number as JavaScript writes it: an exponent only below 0.000001 and from
    // 1e21 on. PHP's own text has fewer digits than JSON's, and PHP 8.5 warns of a
    // NAN that it turns into text.
    private static function numberText(float $num): string
    {
        if (!is_finite($num)) {
            return is_nan($num) ? 'NAN' : ($num < 0 ? '-INF' : 'INF');
        }
        [$text, $exp] = explode('e', json_encode(abs($num)) . 'e0');
        [$whole, $part] = explode('.', $text . '.');
        $digits = ltrim($whole . $part, '0');
        $point = strlen($digits) - strlen($part) + (int)$exp;
        $digits = rtrim($digits, '0');
        $sign = $num < 0 ? '-' : '';
        if ('' === $digits) {
            return '0';
        }
        if ($point < -5 || 21 < $point) {
            return $sign . rtrim($digits[0] . '.' . substr($digits, 1), '.') . sprintf('e%+d', $point - 1);
        }
        if ($point <= 0) {
            return $sign . '0.' . str_repeat('0', -$point) . $digits;
        }
        $digits = str_pad($digits, $point, '0');
        return $sign . rtrim(substr($digits, 0, $point) . '.' . substr($digits, $point), '.');
    }

    // The simple style of a path or a header: a list's items, or a map's names
    // and values in turn.
    /**
     * @param mixed $val
     * @return list<mixed>
     */
    public static function simpleItems(mixed $val): array
    {
        $val = self::plain($val);
        if (!self::isNode($val)) {
            return null === $val ? [] : [$val];
        }
        $out = [];
        foreach (\Voxgig\Struct\Struct::items($val) as [$name, $item]) {
            if (null !== $item) {
                array_push($out, ...(\Voxgig\Struct\Struct::ismap($val) ? [$name, $item] : [$item]));
            }
        }
        return $out;
    }

    // Names with their values, from any form that holds them: an array, an
    // object, an iterator or a list of pairs. Null for anything else.
    /**
     * @param mixed $val
     * @return ?array<mixed>
     */
    public static function nameMap(mixed $val): ?array
    {
        return self::namesOf(self::plain($val, $val));
    }

    private static function namesOf(mixed $out): ?array
    {
        if (is_object($out) && !self::hollow($out)) {
            return get_object_vars($out);
        }
        if (!is_array($out) || !array_is_list($out)) {
            return is_array($out) ? $out : null;
        }
        foreach ($out as $pair) {
            if (!is_array($pair) || !array_is_list($pair) || 2 !== count($pair) || !is_scalar($pair[0])) {
                return null;
            }
        }
        return self::pairsMap($out);
    }

    // The names and values of a call's own headers, each value as the text that
    // goes out. A null stays, since it drops the client's header of its name, and
    // so does a value with no text, for the call to refuse.
    /**
     * @param mixed $val
     * @return ?array<mixed>
     */
    public static function headerMap(mixed $val): ?array
    {
        $out = [];
        $map = self::nameMap($val);
        foreach ($map ?? [] as $name => $item) {
            $out[$name] = null === $item || null !== self::textless($item, []) ? $item : self::headerText($name, $item);
        }
        return null === $map ? null : $out;
    }

    /**
     * @param int|string $name
     * @param mixed $val
     * @return string
     */
    public static function headerText(int|string $name, mixed $val): string
    {
        if (is_string($val)) {
            return $val;
        }
        $texts = array_map([self::class, 'wireText'], self::simpleItems($val));
        return implode('cookie' === strtolower((string)$name) ? '; ' : ',', $texts);
    }

    // A call's match or data. A value in pieces stays, which the field it is given
    // for may take as a file.
    /**
     * @param mixed $val
     * @return ?array<mixed>
     */
    public static function record(mixed $val): ?array
    {
        return self::recordIn($val, false);
    }

    // The match of an entity whose handle sends it as a call's data: a copy, each
    // value in it as the operation takes it.
    /**
     * @param mixed $val
     * @return array<mixed>
     */
    public static function keptMatch(mixed $val): array
    {
        return self::recordIn($val, true) ?? [];
    }

    // What a reader gets of that match: what a file or a whole body in it is,
    // never its content.
    /**
     * @param array<mixed> $match
     * @param list<string> $files the names that hold a file
     * @return array<mixed>
     */
    public static function shownMatch(array $match, array $files): array
    {
        $out = [];
        foreach ($match as $name => $val) {
            $out[$name] = self::shown($val, in_array((string)$name, [ProjectNameMedia::RAW_BODY, ...$files], true));
        }
        return self::matchCopy($out);
    }

    private static function shown(mixed $val, bool $file): mixed
    {
        if (is_string($val)) {
            return $file ? ['binary$' => 'bytes', 'size' => strlen($val)] : $val;
        }
        if (ProjectNameBinaryUtility::isSource($val)) {
            return $val->jsonSerialize();
        }
        if (self::readOnce($val)) {
            return ['binary$' => 'stream'];
        }
        return is_array($val) ? array_map(static fn (mixed $item): mixed =>
            self::shown($item, $file && array_is_list($val)), $val) : $val;
    }

    private static function recordIn(mixed $val, bool $copies): ?array
    {
        $walk = new ProjectNameWalk($copies, static fn (object $own): object => $own, $val);
        foreach (self::inPieces($val) as $item) {
            $walk->forms[spl_object_id($item)] = [$item, $item];
        }
        $out = self::plainIn($val, 0, $walk);
        return is_array($val) ? $out : self::namesOf($out);
    }

    // The values in pieces among a call's, and among the items of a list.
    /**
     * @param mixed $data
     * @return list<object>
     */
    public static function inPieces(mixed $data): array
    {
        $found = [];
        foreach (is_object($data) ? get_object_vars($data) : (is_array($data) ? $data : []) as $val) {
            foreach (is_array($val) && array_is_list($val) ? $val : [$val] as $item) {
                if (self::pieces($item)) {
                    $found[] = $item;
                }
            }
        }
        return $found;
    }

    // A copy of an entity's match, each value in it as its text. A match that
    // holds one with no text is kept as given, for the call to refuse.
    /**
     * @param mixed $val
     * @return array<mixed>
     */
    public static function matchCopy(mixed $val): array
    {
        $form = self::sentForm(self::record($val)) ?? [];
        return is_string(self::written($form)) ? \Voxgig\Struct\Struct::clone($form) : $form;
    }

    // An array as the program gave it, and an object that holds names as one.
    /**
     * @param mixed $val
     * @return ?array<mixed>
     */
    public static function heldMap(mixed $val): ?array
    {
        return is_array($val) ? $val : self::nameMap($val);
    }

    // A raw request's arguments as the pipeline reads them: its headers, query and
    // params as arrays with names, and its method and path as text. A query given
    // as text joins the path. An error names an argument that is none of these. A
    // generator can be read once, so the control's headers are read here as well.
    /**
     * @param array<mixed> $given
     * @return array<mixed>|\InvalidArgumentException
     */
    public static function directArgs(array $given): array|\InvalidArgumentException
    {
        if ([] !== $given && array_is_list($given)) {
            return new \InvalidArgumentException('raw request: takes a map of arguments, got a list');
        }
        // Built anew: to write into a copy would reach a member the caller holds by reference.
        $method = self::wireText(self::plain($given['method'] ?? null));
        $args = [
            'method' => '' === $method ? 'GET' : $method,
            'path' => self::wireText(self::plain($given['path'] ?? null)),
        ];
        foreach (['headers', 'query', 'params'] as $name) {
            $held = self::plain($given[$name] ?? null);
            $args[$name] = self::nameMap($held);
            if (null === $held || null !== $args[$name]) {
                continue;
            }
            if ('query' !== $name || !is_string($held)) {
                return new \InvalidArgumentException("raw request: \"{$name}\" takes names with their values, got " .
                    (is_array($held) ? 'a list' : get_debug_type($given[$name])));
            }
            $args['path'] = self::withQuery($args['path'], preg_replace('/\A[?&]/', '', $held));
        }
        if (is_array($given['ctrl'] ?? null) && isset($given['ctrl']['headers'])) {
            $args['ctrl'] = ['headers' => self::headerMap($given['ctrl']['headers'])] + $given['ctrl'];
        }
        return $args + $given;
    }

    private static function withQuery(string $path, string $text): string
    {
        if ('' === $text) {
            return $path;
        }
        [$route, $query, $fragment] = ProjectNameMakeUrl::partUrl($path);
        $joint = '' === $query ? '?' : (in_array($query[-1], ['?', '&'], true) ? '' : '&');
        return $route . $query . $joint . $text . $fragment;
    }

    // A whole body in pieces, which a supplied transport can send as each comes:
    // an iterator, but no collection, whose first item is a text or that has none.
    /**
     * @param mixed $val
     * @return bool
     */
    public static function pieces(mixed $val): bool
    {
        if (!($val instanceof \Traversable) || $val instanceof \Countable || $val instanceof \ArrayAccess ||
            $val instanceof \JsonSerializable || [] !== get_object_vars($val)) {
            return false;
        }
        $items = self::started($val);
        return !$items->valid() || is_string($items->current());
    }

    // The iterator at its first item. A generator that has given one cannot be
    // rewound, and need not be.
    private static function started(\Traversable $val): \Iterator
    {
        while ($val instanceof \IteratorAggregate) {
            $val = $val->getIterator();
        }
        if (!($val instanceof \Generator)) {
            $val->rewind();
        }
        return $val;
    }

    // Whether JSON has no form for a whole body, whatever it holds: a type of the
    // program's, which its transport may know. No transport knows a file source.
    /**
     * @param mixed $form the body, as plain gives it
     * @return bool
     */
    public static function unknownBody(mixed $form): bool
    {
        return is_object($form) && self::hollow($form) && !ProjectNameBinaryUtility::isSource($form);
    }

    // A body as the SDK's own transport sends it: one in pieces whole, and any
    // other as JSON, or as the error that says what cannot be.
    /**
     * @param mixed $body
     * @return string|\InvalidArgumentException|null
     */
    public static function sentBody(mixed $body): string|\InvalidArgumentException|null
    {
        if (null === $body || is_string($body)) {
            return $body;
        }
        if (!self::pieces($body)) {
            return self::jsonBody($body);
        }
        $items = [];
        for ($at = self::started($body); $at->valid(); $at->next()) {
            $items[] = $at->current();
        }
        return [] === array_filter($items, static fn (mixed $item): bool => !is_string($item))
            ? implode('', $items) : self::jsonBody($items);
    }

    // A body's JSON text. An error names the first value JSON has no form for.
    /**
     * @param mixed $body
     * @return string|\InvalidArgumentException
     */
    public static function jsonBody(mixed $body): string|\InvalidArgumentException
    {
        return self::jsonText($body, []);
    }

    // Whether a value can be read a single time, and so not be a part as it is.
    /**
     * @param mixed $val
     * @return bool
     */
    public static function readOnce(mixed $val): bool
    {
        return is_resource($val) || self::pieces($val);
    }

    // A form's fields, each item of a list a text, a number, a file or JSON, or
    // what it holds in a field that goes out in brackets. An error names the first
    // value JSON has no form for.
    /**
     * @param mixed $data
     * @param list<string> $deep the names of the fields in brackets
     * @param bool $files whether they stand in place of files
     * @return array<mixed>|\InvalidArgumentException
     */
    public static function formData(mixed $data, array $deep, bool $files = false): array|\InvalidArgumentException
    {
        $out = [];
        foreach (is_array($data) ? $data : [] as $name => $val) {
            $listed = is_array($val) && array_is_list($val);
            $items = [];
            foreach ($listed ? $val : [$val] as $at => $item) {
                $items[] = self::formItem($item, $listed ? [$name, $at] : [$name], $files,
                    in_array((string)$name, $deep, true));
                if (end($items) instanceof \InvalidArgumentException) {
                    return end($items);
                }
            }
            $out[$name] = $listed ? $items : $items[0];
        }
        return $out;
    }

    private static function formItem(mixed $val, array $path, bool $file, bool $deep): mixed
    {
        if (null === $val || (is_scalar($val) && !(is_float($val) && !is_finite($val))) ||
            ProjectNameBinaryUtility::isSource($val) || ($file && self::readOnce($val))) {
            return $val;
        }
        $form = self::bodyForm($val);
        $text = is_string($form) && !($val instanceof \JsonSerializable) ? $form : self::jsonText($form, $path);
        return $deep && is_string($text) && !is_scalar($form) ? self::copied($form) : $text;
    }

    private static function jsonText(mixed $body, array $path): string|\InvalidArgumentException
    {
        $found = self::written($body);
        if (is_string($found)) {
            return $found;
        }
        $place = self::placeText([...$path, ...$found[0]]);
        return new \InvalidArgumentException('request body: the value' .
            ('' === $place ? '' : " of \"{$place}\"") . " has no JSON form ({$found[1]})");
    }

    // A value's JSON text, or the place of the first that JSON has no form for,
    // and what it is.
    /** @return string|array{0: list<int|string>, 1: string} */
    private static function written(mixed $body): string|array
    {
        $walk = new ProjectNameWalk();
        $val = self::plainIn($body, 0, $walk);
        $found = $walk->formless ? self::formless($val, 0) : null;
        if (null !== $found) {
            return $found;
        }
        $text = \Voxgig\Struct\Struct::jsonify($val, ['indent' => 0]);
        if ('__JSONIFY_FAILED__' !== $text) {
            return $text;
        }
        $reason = json_last_error_msg();
        return self::formless($val, 0) ?? [[], $reason];
    }

    /**
     * @param list<int|string> $path
     * @return string
     */
    public static function placeText(array $path): string
    {
        return implode('.', array_map(static fn (int|string $name): string =>
            self::isText((string)$name) ? (string)$name : rawurlencode($name), $path));
    }

    // The place of the first value JSON has no form for, and what it is. None is
    // named deeper than json_encode goes, which says so itself.
    /** @return ?array{0: list<int|string>, 1: string} */
    private static function formless(mixed $val, int $depth): ?array
    {
        if (is_string($val)) {
            return self::isText($val) ? null : [[], 'binary string'];
        }
        if (is_float($val)) {
            return is_finite($val) ? null : [[], 'float ' . self::numberText($val)];
        }
        if (ProjectNameLoop::Mark === $val) {
            return [[], $val->value];
        }
        if (is_object($val) ? self::hollow($val) : str_starts_with(gettype($val), 'resource')) {
            return [[], ProjectNameBinaryUtility::isSource($val) ? 'BinarySource' : get_debug_type($val)];
        }
        if ((!is_array($val) && !is_object($val)) || self::MAXDEPTH <= $depth) {
            return null;
        }
        foreach (is_array($val) ? $val : get_object_vars($val) as $name => $item) {
            $found = is_string($name) && !self::isText($name) ? [[], 'binary string']
                : self::formless($item, $depth + 1);
            if (null !== $found) {
                return [[$name, ...$found[0]], $found[1]];
            }
        }
        return null;
    }

    private static function isText(string $text): bool
    {
        return 1 === preg_match('//u', $text);
    }

    // An object that json_encode writes as {}, though it is not empty: its state
    // is hidden, or it is one of PHP's own.
    private static function hollow(object $val): bool
    {
        if (self::isMap($val) || (!self::kept($val) && [] !== get_object_vars($val))) {
            return false;
        }
        $top = array_values(class_parents($val));
        return self::kept($val) || [] !== (array)$val ||
            (new \ReflectionClass([] === $top ? $val : end($top)))->isInternal();
    }
}
