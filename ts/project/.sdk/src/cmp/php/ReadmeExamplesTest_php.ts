
import {
  cmp, File, Content, fact, featureDocs, entitySession, optionPairs, optionPath,
  ownFetchLoad, primaryOpCall, entityName,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { fileSeed } from './fileexample_php'
import { formatPhpArray, phpOptionArray } from './utility_php'

import { LANG, phpEntityAccessor } from './Language_php'


// A PHP single-quoted literal: no interpolation, whatever the name holds.
function phpQuote(text: string): string {
  return "'" + String(text).replace(/[\\']/g, '\\$&') + "'"
}


const ReadmeExamplesTest = cmp(function ReadmeExamplesTest(props: any) {
  const { target } = props
  const { model } = props.ctx$
  // The root README where the run writes one beside this target, and the
  // target's own documents where it writes them.
  const link = fact(target, 'link').readme
  const own = fact(target, 'phase').readme
  if ('' === link && !own) {
    return
  }

  const sdkbase = model.const.Name.toLowerCase() + '_sdk'
  const sdkfile = sdkbase + '.php'

  // Entity accessor ($client->Name()) => fixture storage key (lowercase name),
  // derived from the model so fixtures seed under the key the mock expects.
  const entity = getModelPath(model, `main.${KIT}.entity`) || {}
  const entityLines = Object.values(entity)
    .filter((e: any) => e && e.active !== false)
    .map((e: any) => `        ${JSON.stringify(e.Name)} => ${JSON.stringify(e.name)},`)
    .join('\n')

  // The declared identity field of each entity that names one other than
  // `id`, by fixture key: the mock keys a record by it, so the seed does too.
  const idFieldLines = Object.values(entity)
    .filter((e: any) => e && e.active !== false &&
      'string' === typeof e.id?.field && '' !== e.id.field && 'id' !== e.id.field)
    .map((e: any) => `        ${phpQuote(e.name)} => ${phpQuote(e.id.field)},`)
    .join('\n')

  const files = fileSeed(model, Object.values(entity)
    .filter((e: any) => e && e.active !== false && 'string' === typeof e.name), target)
  const sessions = Object.values(entity)
    .filter((e: any) => e && e.active !== false && null != entitySession(e))
    .map((e: any) => phpEntityAccessor(e.Name)).sort()
  const sessionCall = 0 === sessions.length ? 'null' :
    phpQuote('/\\$client->(?:' + sessions.join('|') + ')\\(\\)[\\s\\S]*->(?:send|resume)\\(/')
  const switched = featureDocs(model, target).some((f: any) => 'binary' === f.name) ?
    optionPairs(model, [['feature.binary.active', 'true']]) : []
  const sdkopts = 0 === switched.length ? 'null' : phpOptionArray(switched)
  const authActive = optionPath(model, 'auth.active')
  const credhint = JSON.stringify(null == authActive ? 'Pass the credential it names.' :
    'Pass the credential it names, or set ' + authActive +
    ' to false for a client that calls only operations needing none.')
  const kit = model.main[KIT]
  const credentials = [...new Set([fact(kit, 'auth'), ...fact(kit, 'schemes')]
    .flatMap((s: any) => s.needs))].sort()
  // The call on a client that a block gives a transport of its own.
  const ownFetch = ownFetchLoad(model)
  const ownLoad = null == ownFetch ? 'null' :
    primaryOpCall(LANG, entityName(ownFetch.ent), '', 'load', ownFetch.idF, ownFetch.ent).expr + '->data_get()'

  File({ name: 'ReadmeExamplesTest.' + target.ext }, () => {
    Content(`<?php
declare(strict_types=1);

// ${model.const.Name} SDK — documentation example COMPLETENESS GATE.
//
// Guarantees every fenced php code example across ALL THREE package docs is
// unit-tested. Reads the root ../../README.md, the PHP ../README.md, and
// ../REFERENCE.md, extracts every fenced php block (tagged by source doc +
// index) and enforces:
//
//   1. SYNTAX — every block the RUN gate does not execute is parsed in this
//      process (a leading <?php is prepended when the snippet omits one).
//      Every documented php example must parse.
//   2. RUN — every RUNNABLE block (one that constructs the SDK, drives
//      \\$client->, or performs an entity op load/list/create/update/patch/remove) is
//      EXECUTED offline in test mode against the real SDK. A mock client the
//      block makes itself, ${model.const.Name}SDK::test(...), runs as printed;
//      any other is seeded. The captured output is scanned for a real
//      PHP-level error (undefined method, wrong-arg-count, TypeError, ...)
//      REGARDLESS of exit code, so a bug a documented try/catch swallows and
//      echoes cannot slip through. Expected not-found domain errors are
//      tolerated, except in a block that makes its own mock client, which must
//      seed what it loads, or in a file example, whose record and content are
//      seeded. Each runs in a directory of its own as the current one, as
//      a file example writes there. A block that drives an entity which is an
//      upload session, other than one in parts, is syntax-checked only: the mock
//      answers no such session.
//      Each new ${model.const.Name}SDK the block runs is also built as written,
//      outside test mode, and a client the SDK refuses with its own error
//      FAILS the block: a reader running it would get that error. An
//      environment variable the block reads, unset here, and a credential
//      option it passes empty, hold a placeholder for that build. A
//      construction whose arguments are all names the block never assigns is a
//      signature, and runs seeded only; one whose arguments cannot be
//      evaluated here, or that fails with any other error, is not judged.
//      Where the options give the client a transport of the block's own, an
//      operation on that client must read the record that direct reads, or the
//      block FAILS.
//   3. COMPLETENESS — every block is partitioned into exactly one of
//      {executed, syntaxchecked-nonrunnable, syntaxchecked-session,
//      illustration}; the counts must sum to the total. A runnable-looking block that was not executed belongs to
//      no bucket and FAILS the gate.
//
// PHP is dynamically typed, so syntax + actually running every example is the
// strongest check available without a live server.

require_once __DIR__ . '/../${sdkfile}';

use PHPUnit\\Framework\\TestCase;

class ReadmeExamplesTest extends TestCase
{
    private const SDK_CLASS = '${model.const.Name}SDK';

    // SDK file basename (no extension) — used to strip the doc's own require of
    // the SDK file from a runnable block (we require it by absolute path).
    private const SDK_BASE = '${sdkbase}';

    // Entity accessor (\\$client->Name()) => fixture storage key (lowercase name).
    private const ENTITIES = [
${entityLines}
    ];

    // Fixture key => the entity's declared identity field, where it is not "id".
    private const ID_FIELDS = [
${idFieldLines}
    ];

    // Fixture key => the records a file example addresses, by id.
    private const FILE_RECORDS = ${formatPhpArray(files.entity, 2)};

    // Fixture key => the slot content those records hold.
    private const FILE_BINARY = ${formatPhpArray(files.binary, 2)};

    // The simulated network the seed adds, where a file example resumes a download.
    private const FILE_NET = ${formatPhpArray(files.net ?? {}, 2)};

    // A block that drives an entity which is an upload session, other than one in parts:
    // the mock does not answer it.
    private const SESSION_CALL = ${sessionCall};

    // The client options every seeded constructor adds.
    private const SDK_OPTS = ${sdkopts};

    // The options a scheme of this SDK authenticates with. A block's own
    // construction is built as written; where it passes one of these empty,
    // or reads an environment variable unset here, that build gets
    // PLACEHOLDER: a reader has the real value.
    private const CREDENTIALS = [${credentials.map((c: string) => "'" + c + "'").join(', ')}];
    private const PLACEHOLDER = 'readme-placeholder';
    private const BUILT = '@@VOXBUILT';
    private const REFUSED = '@@VOXREFUSED ';
    private const UNJUDGED = '@@VOXUNJUDGED';
    private const READ = '@@VOXREAD';
    private const MISREAD = '@@VOXMISREAD ';
    // Where the options hold a transport of the block's own.
    private const FETCH_AT = [${(ownFetch?.at ?? []).map(phpQuote).join(', ')}];
    private const ENV_READ = '/\\b(?:getenv\\s*\\(\\s*|\\$_(?:ENV|SERVER)\\s*\\[\\s*)[\\x22\\x27]([^\\x22\\x27]+)[\\x22\\x27]/';

    // Documented SDK method names — used only to recognise the NARROW
    // signature/method-table "illustration" class.
    private const METHODS = [
        'get_utility', 'prepare', 'direct',
        'data_get', 'data_set', 'match_get', 'match_set', 'make', 'get_name',
    ];

    // PHP-level errors that indicate a real bug in a documented example (as
    // opposed to an expected not-found / domain error, which is tolerated).
    // A whitelist, so an expected domain error ("404: Not found") that an
    // example deliberately catches stays tolerated.
    //
    // ParseError and "Parse error" are in it because runnable blocks are no
    // longer linted: test_php_snippets_have_valid_syntax now skips anything the
    // run pass executes, on the grounds that running a block proves it parses.
    // That only holds if the run pass can SEE a parse failure — and without
    // these two patterns it could not, so a syntax error in a runnable example
    // would have passed both gates.
    private const FATAL = '/(Call to undefined method|Call to undefined function|Call to a member function|ArgumentCountError|Too few arguments|Undefined constant|Uncaught TypeError|ParseError|Parse error|Allowed memory size|Cannot use object of type)/';
    // The one error a snippet may leave uncaught: the not-found a test-mode
    // call gets for a record the mock does not hold.
    private const UNCAUGHT = '/^(?:FATAL: |PHP Fatal error: +Uncaught |Fatal error: +Uncaught )(.*)$/m';
    private const NOT_FOUND = '/\\b404\\b|not found/i';
    // A file's handle, not the client's builder of the same name, or a file sent
    // in parts. A file example's record is seeded, so a not-found there fails, as
    // it does in a block that makes its own mock client.
    private const FILE_HANDLE = '/(?<!\\$client)->binary\\(|->send\\(/';

    // The three documentation sources this gate covers.
    private function docs(): array
    {
        return [
${'' === link ? '' : `            'root README' => __DIR__ . '/../${link}',
`}${own ? `            'php README' => __DIR__ . '/../README.md',
            'php REFERENCE' => __DIR__ . '/../REFERENCE.md',
` : ''}        ];
    }

    /**
     * Extract every fenced php block from all three docs, each tagged with its
     * source doc label and its index within that doc.
     */
    private function phpBlocks(): array
    {
        $fence = str_repeat(chr(96), 3);
        $pattern = '/' . $fence . 'php\\r?\\n(.*?)' . $fence . '/s';
        $blocks = [];
        foreach ($this->docs() as $label => $path) {
            $this->assertFileExists($path, 'missing documentation source: ' . $label);
            preg_match_all($pattern, file_get_contents($path), $m);
            foreach ($m[1] as $i => $b) {
                $blocks[] = ['doc' => $label, 'n' => $i, 'code' => $b];
            }
        }
        return $blocks;
    }

    // --- classification -----------------------------------------------------

    /**
     * A block is RUNNABLE when it constructs the SDK, drives \\$client->, or
     * performs an entity operation. Every runnable block MUST be executed.
     */
    private function isRunnable(string $b): bool
    {
        if ($this->isSession($b)) {
            return false;
        }
        $cls = preg_quote(self::SDK_CLASS, '/');
        return preg_match('/new\\s+' . $cls . '\\b/', $b) === 1
            || preg_match('/' . $cls . '::test\\b/', $b) === 1
            || preg_match('/\\$client\\s*->/', $b) === 1
            || preg_match('/->\\s*(?:load|list|create|update|patch|remove)\\s*\\(/', $b) === 1;
    }

    private function isSession(string $b): bool
    {
        return null !== self::SESSION_CALL && preg_match(self::SESSION_CALL, $b) === 1;
    }

    /**
     * A block "mentions the SDK" when it references the client variable, the SDK
     * class, an entity accessor, or an entity operation. A non-runnable block
     * that mentions the SDK but is not a signature illustration is an uncovered
     * runnable-looking block and must fail the completeness gate.
     */
    private function looksSdk(string $b): bool
    {
        if (preg_match('/\\$client\\b/', $b) === 1) {
            return true;
        }
        if (preg_match('/\\b' . preg_quote(self::SDK_CLASS, '/') . '\\b/', $b) === 1) {
            return true;
        }
        if (preg_match('/->\\s*(?:load|list|create|update|patch|remove)\\b/', $b) === 1) {
            return true;
        }
        foreach (array_keys(self::ENTITIES) as $name) {
            if (preg_match('/->\\s*' . preg_quote($name, '/') . '\\s*\\(/', $b) === 1) {
                return true;
            }
        }
        return false;
    }

    /**
     * NARROW illustration class: a non-runnable block that references the SDK
     * class or a documented method NAME as a signature / method-table, and never
     * uses a live client variable. This is an explicit, restricted class — not a
     * catch-all — so an unexecuted block that uses \\$client cannot hide here.
     */
    private function isIllustration(string $b): bool
    {
        if ($this->isRunnable($b)) {
            return false;
        }
        if (preg_match('/\\$client\\b/', $b) === 1) {
            return false;
        }
        if (preg_match('/\\b' . preg_quote(self::SDK_CLASS, '/') . '\\b/', $b) === 1) {
            return true;
        }
        foreach (self::METHODS as $meth) {
            if (preg_match('/\\b' . preg_quote($meth, '/') . '\\s*\\(/', $b) === 1) {
                return true;
            }
        }
        return false;
    }

    /** Partition label for a block: exactly one of the five. */
    private function classify(string $b): string
    {
        if ($this->isSession($b)) {
            return 'syntaxchecked_session';
        }
        if ($this->isRunnable($b)) {
            return 'executed';
        }
        if ($this->isIllustration($b)) {
            return 'illustration';
        }
        if (!$this->looksSdk($b)) {
            return 'syntaxchecked_nonrunnable';
        }
        return 'unclassified';
    }

    // --- tests --------------------------------------------------------------

    public function test_docs_have_php_examples(): void
    {
        $this->assertNotEmpty($this->phpBlocks(), 'docs should contain php examples');
    }

    /**
     * Every php block that is NOT executed must parse, by PHP's own parser in
     * this process. It parses without compiling, so what only a compile
     * refuses, such as a function declared twice in one block, passes here.
     *
     * Runnable blocks are deliberately excluded: test_php_examples_run_offline
     * executes them, and a syntax error there fails that gate with a better
     * message than a parse alone gives, so parsing them as well would repeat
     * what the run already establishes.
     *
     * The non-runnable blocks — illustrations and signature snippets — are
     * never executed, so this is the ONLY syntax check they get, and dropping
     * it entirely would lose that coverage.
     */
    public function test_php_snippets_have_valid_syntax(): void
    {
        $failures = [];
        foreach ($this->phpBlocks() as $blk) {
            if ($this->isRunnable($blk['code'])) {
                continue;
            }
            $block = $blk['code'];
            $code = preg_match('/^\\s*<\\?php/', $block) ? $block : '<?php ' . $block;
            try {
                token_get_all($code, TOKEN_PARSE);
            } catch (\\ParseError $e) {
                $failures[] = $blk['doc'] . ' #' . $blk['n'] . ":\\nline " . $e->getLine() . ': '
                    . $e->getMessage() . "\\n" . $block;
            }
        }
        $this->assertSame([], $failures, "docs php blocks with syntax errors:\\n" . implode("\\n\\n", $failures));
    }

    /** The one mock record seeded per entity, keyed as the mock keys it. */
    private static function seedRecord(string $storage): array
    {
        $record = ["id" => "test01"];
        if (isset(self::ID_FIELDS[$storage])) {
            $record[self::ID_FIELDS[$storage]] = "test01";
        }
        return $record;
    }

    /**
     * Build the SDK 'entity' fixture option for the entities a block references,
     * falling back to seeding all entities when none are named. What a block sends
     * can also go to the slot of an entity that it does not name.
     */
    private function fixturesFor(string $block): array
    {
        $refs = [];
        foreach (self::ENTITIES as $name => $storage) {
            if (preg_match('/\\$client->' . preg_quote($name, '/') . '\\b/', $block) ||
                (str_contains($block, '->send(') && isset(self::FILE_RECORDS[$storage]))) {
                $refs[$storage] = ["test01" => self::seedRecord($storage)] + (self::FILE_RECORDS[$storage] ?? []);
            }
        }
        if (empty($refs)) {
            foreach (self::ENTITIES as $storage) {
                $refs[$storage] = ["test01" => self::seedRecord($storage)] + (self::FILE_RECORDS[$storage] ?? []);
            }
        }
        $seed = ["entity" => $refs];
        $binary = array_intersect_key(self::FILE_BINARY, $refs);
        if ([] !== $binary) {
            $seed["binary"] = $binary;
            if ([] !== self::FILE_NET) {
                $seed["net"] = self::FILE_NET;
            }
        }
        return $seed;
    }

    /**
     * Rewrite a runnable block into an executable offline test-mode program: the
     * doc's own require of the SDK file is stripped (we require it by absolute
     * path); a mock client the block makes itself, <Sdk>SDK::test, stays as
     * printed; any new <Sdk>SDK or signature, its argument list matched to the
     * parenthesis that balances it, becomes <Sdk>SDK::test(<fixtures>), each
     * new <Sdk>SDK but a signature built as written first; a block that only
     * uses \\$client gets such a constructor prepended. Answers the program,
     * how many signatures it holds, and how many mock clients of its own.
     */
    private function toRunner(string $block, string $sdk): array
    {
        $signatures = 0;
        $mocks = 0;
        $cls = self::SDK_CLASS;
        $fixtures = var_export($this->fixturesFor($block), true) . ', ' . var_export(self::SDK_OPTS, true);
        $seeded = 'fn() => ' . $cls . '::test(' . $fixtures . ')';
        $body = preg_replace('/^\\s*<\\?php\\s*/', '', $block);
        // Drop the doc's own require of the SDK file; we require it by absolute path.
        $body = preg_replace(
            '/^[ \\t]*require(?:_once)?[^\\n]*' . preg_quote(self::SDK_BASE, '/') . '[^\\n]*\\r?\\n?/mi',
            '',
            $body
        );
        $ctorRe = '/(?<how>new\\s+' . preg_quote($cls, '/') . '|' . preg_quote($cls, '/') . '::test)(?<args>\\((?:[^()]++|(?&args))*\\))?/';
        if (preg_match($ctorRe, $body)) {
            $body = preg_replace_callback($ctorRe, function ($m) use ($cls, $fixtures, $seeded, $block, &$signatures, &$mocks) {
                $new = str_starts_with($m['how'], 'new');
                $args = trim(substr($m['args'] ?? '()', 1, -1));
                if ($this->isSignature($args, $block)) {
                    $signatures += $new ? 1 : 0;
                    return $cls . '::test(' . $fixtures . ')';
                }
                if (!$new) {
                    $mocks++;
                    return $m[0];
                }
                return 'readme_as_written(' . $seeded . ', fn() => readme_args(' . $args . '))';
            }, $body);
        } else {
            $body = '$client = ' . $cls . '::test(' . $fixtures . ");\\n" . $body;
        }
        return ["<?php\\nrequire_once " . var_export($sdk, true) . ";\\n" . $this->asWritten($block) . $body,
            $signatures, $mocks];
    }

    /**
     * A construction whose arguments are all names the block never assigns is
     * a signature, the parameters named under its heading.
     */
    private function isSignature(string $args, string $block): bool
    {
        foreach (array_map('trim', explode(',', $args)) as $arg) {
            if (preg_match('/^\\$?[A-Za-z_]\\w*$/', $arg) !== 1 || in_array(strtolower($arg), ['null', 'true', 'false'], true)) {
                return false;
            }
            $name = preg_quote($arg, '/');
            if (preg_match('/' . $name . '\\s*=(?![=>])|\\bas\\s+(?:\\$\\w+\\s*=>\\s*)?' . $name . '\\b|\\b(?:global|static)\\s+[^;]*' .
                $name . '\\b/', $block) === 1) {
                return false;
            }
        }
        return true;
    }

    /**
     * The build as written, and a placeholder for each environment variable
     * the block reads that is unset here; the batch driver puts each back.
     */
    private function asWritten(string $block): string
    {
        $env = '';
        preg_match_all(self::ENV_READ, $block, $read);
        foreach (array_unique($read[1]) as $name) {
            $n = var_export($name, true);
            $env .= 'if ((string) getenv(' . $n . ') === \\'\\') { $GLOBALS[\\'__readme_env\\'][' . $n . '] = getenv(' . $n . '); ' .
                'putenv(' . $n . " . '=' . " . var_export(self::PLACEHOLDER, true) . '); ' .
                '$_ENV[' . $n . '] = $_SERVER[' . $n . '] = ' . var_export(self::PLACEHOLDER, true) . "; }\\n";
        }
        $tpl = <<<'HELPER'
if (!function_exists('readme_as_written')) {
    function readme_args(...$args)
    {
        return $args;
    }

    function readme_as_written(\\Closure $seeded, \\Closure $thunk)
    {
        set_error_handler(function ($no, $str) {
            throw new \\ErrorException($str, 0, $no);
        });
        try {
            $args = $thunk();
        } catch (\\Throwable $e) {
            $args = null;
        } finally {
            restore_error_handler();
        }
        if (null === $args) {
            echo "\\n" . __VOX_UNJUDGED__ . "\\n";
            return $seeded();
        }
        $at = array_key_exists('options', $args) ? 'options' : 0;
        if (is_array($args[$at] ?? null)) {
            foreach (__VOX_CREDENTIALS__ as $name) {
                if (array_key_exists($name, $args[$at]) && in_array($args[$at][$name], [null, '', false], true)) {
                    $args[$at][$name] = __VOX_PLACEHOLDER__;
                }
            }
        }
        $client = null;
        try {
            $client = new __VOX_CLASS__(...$args);
            echo "\\n" . __VOX_BUILT__ . "\\n";
        } catch (\\Throwable $e) {
            if (isset($e->is_sdk_error, $e->sdk_code) && true === $e->is_sdk_error && is_string($e->sdk_code) && '' !== $e->sdk_code) {
                echo "\\n" . __VOX_REFUSED__ . json_encode($e->sdk_code . ': ' . $e->getMessage(), JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE) . "\\n";
            } else {
                echo "\\n" . __VOX_UNJUDGED__ . "\\n";
            }
        }
        if (null !== $client) {
            readme_read($client, $args[$at] ?? null);
        }
        return $seeded();
    }

    // A client on a transport of the block's own reads by an operation the
    // record that direct reads.
    function readme_read(object $client, mixed $options): void
    {
        $fetch = [] === __VOX_FETCH_AT__ ? null : $options;
        foreach (__VOX_FETCH_AT__ as $name) {
            $fetch = is_array($fetch) ? ($fetch[$name] ?? null) : null;
        }
        $said = null === $fetch ? null : ($client->direct(['path' => '/', 'method' => 'GET'])['data'] ?? null);
        if (!is_array($said) || [] === $said) {
            return;
        }
        try {
            $record = ${ownLoad};
        } catch (\\Throwable $e) {
            echo "\\n" . __VOX_UNJUDGED__ . "\\n";
            return;
        }
        $read = is_array($record) ? array_intersect_key($record, $said) : [];
        echo "\\n" . ($said == $read ? __VOX_READ__ :
            __VOX_MISREAD__ . 'answered ' . json_encode($said) . ', read ' . json_encode($read)) . "\\n";
    }
}

HELPER;
        return $env . str_replace(
            ['__VOX_CREDENTIALS__', '__VOX_PLACEHOLDER__', '__VOX_CLASS__', '__VOX_BUILT__', '__VOX_REFUSED__',
                '__VOX_UNJUDGED__', '__VOX_READ__', '__VOX_MISREAD__', '__VOX_FETCH_AT__'],
            [var_export(self::CREDENTIALS, true), var_export(self::PLACEHOLDER, true), self::SDK_CLASS,
                var_export(self::BUILT, true), var_export(self::REFUSED, true), var_export(self::UNJUDGED, true),
                var_export(self::READ, true), var_export(self::MISREAD, true), var_export(self::FETCH_AT, true)],
            $tpl
        );
    }

    /**
     * The builds a block's output reports, counted in the tally, and a failure
     * for each client the SDK refused, or whose operation missed its record.
     */
    private function asWrittenFailures(string $seg, array $blk, array &$tally): array
    {
        $failures = [];
        foreach (explode("\\n", $seg) as $line) {
            $line = trim($line);
            if ($line === self::BUILT) {
                $tally['built']++;
            } elseif ($line === self::UNJUDGED) {
                $tally['unjudged']++;
            } elseif ($line === self::READ) {
                $tally['read']++;
            } elseif (str_starts_with($line, self::MISREAD)) {
                $failures[] = $blk['doc'] . ' #' . $blk['n'] . ' gives its client a transport of its own, and an ' .
                    "operation on that client misses the record:\\n    " . substr($line, strlen(self::MISREAD)) .
                    "\\n\\n" . $blk['code'];
            } elseif (str_starts_with($line, self::REFUSED)) {
                $tally['built']++;
                $said = (string) json_decode(substr($line, strlen(self::REFUSED)));
                $fix = str_starts_with($said, 'auth_required: ')
                    ? ${credhint}
                    : 'Change the options as the error says.';
                $failures[] = $blk['doc'] . ' #' . $blk['n'] . ' builds a client the SDK refuses outside test mode, ' .
                    "as a reader running it would see:\\n    " . $said . "\\n  " . $fix . "\\n\\n" . $blk['code'];
            }
        }
        return $failures;
    }

    /**
     * Every RUNNABLE block is executed offline in test mode and must not raise a
     * real PHP-level error — even one an error-handling example swallows in a
     * catch (Throwable) and echoes via getMessage(): the captured output is
     * scanned for FATAL either way, so a programming error in a documented
     * try/catch cannot slip through. An SDK error the snippet leaves uncaught
     * fails it too, unless it is a not-found outside a file example and a
     * block's own mock client.
     */
    public function test_php_examples_run_offline(): void
    {
        $ran = 0;
        $tally = ['built' => 0, 'signatures' => 0, 'unjudged' => 0, 'read' => 0];
        $failures = [];
        $sdk = __DIR__ . '/../${sdkfile}';

        // BATCHED. One php process for every runnable snippet, not one each.
        // A repo with 277 entities documents hundreds of examples, and a
        // process spawn per snippet dominated the php suite's wall clock.
        //
        // Each snippet is included inside a closure, so it gets its own
        // variable scope, and is bracketed by markers so output is attributed
        // back to the snippet that produced it. The interpreter is SHARED,
        // which is the cost of batching: a snippet that mutates process-wide
        // state (the SDK config singleton) or calls exit() affects what
        // follows it.
        //
        // That is why the batch is not trusted blindly. A snippet whose END
        // marker never arrives — killed by a fatal, or by an exit() that took
        // the rest of the batch with it — is RE-RUN on its own, in a fresh
        // process, and that isolated result is the one that counts. So the
        // fast path is a single spawn, and the moment isolation actually
        // matters the harness falls back to the old one-process-per-snippet
        // behaviour for the affected snippets only.
        $runnable = [];
        foreach ($this->phpBlocks() as $blk) {
            if ($this->isRunnable($blk['code'])) {
                $runnable[] = $blk;
            }
        }
        $ran = count($runnable);

        if ($ran > 0) {
            $dir = sys_get_temp_dir() . '/readme_batch_' . getmypid() . '_' . bin2hex(random_bytes(4));
            @mkdir($dir, 0700, true);
            $paths = [];
            $mocked = [];
            foreach ($runnable as $i => $blk) {
                $f = $dir . '/snip_' . $i . '.php';
                [$program, $signatures, $mocks] = $this->toRunner($blk['code'], $sdk);
                $tally['signatures'] += $signatures;
                file_put_contents($f, $program);
                $paths[$i] = $f;
                $mocked[$i] = $mocks > 0;
            }

            $driver = $dir . '/_driver.php';
            file_put_contents($driver, $this->batchDriver($paths, $dir));
            [$text, $rc] = $this->runOutput('php ' . escapeshellarg($driver), $dir);

            foreach ($runnable as $i => $blk) {
                $seg = $this->batchSegment($text, $i);
                if ($seg === null) {
                    // No END marker: the batch died inside or before this
                    // snippet. Re-run it alone so the verdict is isolated.
                    $alone = $dir . '/alone_' . $i;
                    @mkdir($alone, 0700, true);
                    [$seg, $src] = $this->runOutput('php ' . escapeshellarg($paths[$i]), $alone);
                    $rc = $src;
                }
                $uncaught = preg_match(self::UNCAUGHT, $seg, $raised) === 1 &&
                    (preg_match(self::NOT_FOUND, $raised[1]) !== 1 || $mocked[$i] ||
                        preg_match(self::FILE_HANDLE, $blk['code']) === 1);
                if (preg_match(self::FATAL, $seg) === 1 || $uncaught) {
                    $failures[] = $blk['doc'] . ' #' . $blk['n'] . ' (exit ' . $rc . "):\\n" . $seg . "\\n" . $blk['code'];
                }
                array_push($failures, ...$this->asWrittenFailures($seg, $blk, $tally));
            }

            self::removeTree($dir);
        }
        fwrite(STDERR, "\\nreadme: built " . $tally['built'] . " as written, " . $tally['signatures'] .
            " signatures, " . $tally['unjudged'] . " not evaluable\\n" .
            "readme: read " . $tally['read'] . " records through a transport of a block's own\\n");
        $this->assertGreaterThan(0, $ran, 'expected at least one runnable example to execute');
        $this->assertSame([], $failures, "docs php examples raised a real error when run offline:\\n" . implode("\\n\\n", $failures));
    }

    /**
     * The batch driver: include each snippet in its own closure scope, marked
     * so output can be attributed back. The shutdown handler is what makes a
     * fatal recoverable — it prints the END marker for whichever snippet was
     * in flight, so the harness can tell "this one died" from "the batch
     * stopped before reaching it", and re-run only what it must.
     */
    private function runOutput(string $command, string $cwd): array
    {
        // A printed entity can include the client graph. Scan the stream;
        // retaining all output (and a second joined copy) exhausts PHP's heap.
        $process = proc_open($command, [1 => ['pipe', 'w'], 2 => ['redirect', 1]], $pipes, $cwd);
        if (!is_resource($process)) throw new \RuntimeException('Could not run README example');
        $summary = '';
        $tail = '';
        $reported = false;
        while (($chunk = fgets($pipes[1], 8192)) !== false) {
            if (preg_match('/@@VOX(BEGIN|END) [0-9]+/', $chunk, $marker)) {
                $summary .= "\\n" . $marker[0] . "\\n";
                if ($marker[1] === 'BEGIN') $reported = false;
                $tail = '';
            }
            if (str_starts_with($chunk, self::BUILT) || str_starts_with($chunk, self::REFUSED) ||
                str_starts_with($chunk, self::UNJUDGED) || str_starts_with($chunk, self::READ) ||
                str_starts_with($chunk, self::MISREAD)) {
                $summary .= "\\n" . trim($chunk) . "\\n";
            }
            $window = $tail . $chunk;
            if (preg_match(self::UNCAUGHT, $chunk) === 1) {
                $summary .= "\\n" . substr(trim($chunk), 0, 512) . "\\n";
            }
            if (!$reported && preg_match(self::FATAL, $window, $error, PREG_OFFSET_CAPTURE)) {
                $summary .= "\\n" . substr($window, max(0, $error[0][1] - 100), 512) . "\\n";
                $reported = true;
            }
            // Keep enough overlap to catch an error phrase split by fgets.
            $tail = substr($window, -256);
        }
        fclose($pipes[1]);
        return [$summary, proc_close($process)];
    }

    private static function removeTree(string $path): void
    {
        if (is_dir($path) && !is_link($path)) {
            foreach (scandir($path) ?: [] as $name) {
                if ('.' !== $name && '..' !== $name) {
                    self::removeTree($path . '/' . $name);
                }
            }
            @rmdir($path);
        } else {
            @unlink($path);
        }
    }

    private function batchDriver(array $paths, string $dir): string
    {
        // NOWDOC, not heredoc. The driver is PHP source that must survive
        // being embedded verbatim: a heredoc interpolates it, and $e['message']
        // with a quoted key is a parse error under interpolation. A nowdoc
        // substitutes nothing, so the only thing injected is the file list.
        $tpl = <<<'DRIVER'
<?php
$__files = __VOX_FILES__;
$__current = null;
register_shutdown_function(function () use (&$__current) {
    if ($__current !== null) {
        $e = error_get_last();
        if ($e !== null) {
            echo "\\nFATAL: " . $e['message'] . "\\n";
        }
        echo "\\n@@VOXEND " . $__current . "\\n";
    }
});
foreach ($__files as $__i => $__f) {
    $__current = $__i;
    // A file example writes where it runs: a directory of its own.
    $__run = __VOX_DIR__ . '/run_' . $__i;
    @mkdir($__run, 0700, true);
    chdir($__run);
    echo "\\n@@VOXBEGIN " . $__i . "\\n";
    try {
        (function ($__path) { include $__path; })($__f);
    } catch (\\Throwable $__t) {
        echo "\\nFATAL: " . get_class($__t) . ": " . $__t->getMessage() . "\\n";
    }
    foreach ($GLOBALS['__readme_env'] ?? [] as $__n => $__v) {
        putenv(false === $__v ? $__n : $__n . '=' . $__v);
        unset($_ENV[$__n], $_SERVER[$__n]);
    }
    $GLOBALS['__readme_env'] = [];
    echo "\\n@@VOXEND " . $__i . "\\n";
    $__current = null;
}
DRIVER;
        return str_replace(['__VOX_FILES__', '__VOX_DIR__'], [var_export($paths, true), var_export($dir, true)], $tpl);
    }

    /**
     * The output between this snippet's BEGIN and END markers, or null when the
     * END marker is absent — meaning the batch never got past it, and the
     * caller must re-run it in isolation rather than guess.
     */
    private function batchSegment(string $text, int $i): ?string
    {
        $begin = '@@VOXBEGIN ' . $i;
        $end = '@@VOXEND ' . $i;
        $b = strpos($text, $begin);
        if ($b === false) {
            return null;
        }
        $b += strlen($begin);
        $e = strpos($text, $end, $b);
        if ($e === false) {
            return null;
        }
        return trim(substr($text, $b, $e - $b));
    }

    /**
     * COMPLETENESS GATE: every fenced php block is partitioned into exactly one
     * of {executed, syntaxchecked-nonrunnable, syntaxchecked-session,
     * illustration}. The counts must sum to the total. A block that references the SDK but is neither
     * runnable (so not executed) nor a narrow signature illustration is
     * "unclassified" — a runnable-looking example that would be silently skipped
     * — and fails the gate.
     */
    public function test_php_examples_are_completely_classified(): void
    {
        $blocks = $this->phpBlocks();
        $buckets = [
            'executed' => [],
            'syntaxchecked_nonrunnable' => [],
            'syntaxchecked_session' => [],
            'illustration' => [],
            'unclassified' => [],
        ];
        $perDoc = [];
        foreach ($blocks as $blk) {
            $cls = $this->classify($blk['code']);
            $buckets[$cls][] = $blk;
            $doc = $blk['doc'];
            if (!isset($perDoc[$doc])) {
                $perDoc[$doc] = ['total' => 0, 'executed' => 0, 'syntaxchecked_nonrunnable' => 0,
                    'syntaxchecked_session' => 0, 'illustration' => 0, 'unclassified' => 0,
                    'ran' => [], 'session' => []];
            }
            $perDoc[$doc]['total']++;
            $perDoc[$doc][$cls]++;
            if ('executed' === $cls) {
                $perDoc[$doc]['ran'][] = $blk['n'];
            } elseif ('syntaxchecked_session' === $cls) {
                $perDoc[$doc]['session'][] = $blk['n'];
            }
        }

        $summary = "ReadmeExamplesTest — php example coverage:\\n";
        foreach ($perDoc as $doc => $c) {
            $summary .= sprintf(
                "  %-14s total=%d executed=%d syntaxchecked=%d illustration=%d%s\\n",
                $doc, $c['total'], $c['executed'], $c['syntaxchecked_nonrunnable'] + $c['syntaxchecked_session'],
                $c['illustration'], $c['unclassified'] > 0 ? ' UNCLASSIFIED=' . $c['unclassified'] : ''
            );
            $summary .= sprintf(
                "  %-14s executed blocks %s%s\\n",
                $doc, [] === $c['ran'] ? 'none' : implode(', ', $c['ran']),
                [] === $c['session'] ? '' : '; syntax-checked only, as the mock answers no such upload session: ' .
                    implode(', ', $c['session'])
            );
        }
        fwrite(STDERR, "\\n" . $summary);

        $unclassified = array_map(
            function ($b) { return $b['doc'] . ' #' . $b['n'] . ":\\n" . $b['code']; },
            $buckets['unclassified']
        );
        $this->assertSame([], $unclassified,
            "runnable-looking php blocks that were neither executed nor a signature illustration:\\n"
            . implode("\\n\\n", $unclassified));

        $total = count($blocks);
        $sum = count($buckets['executed'])
            + count($buckets['syntaxchecked_nonrunnable'])
            + count($buckets['syntaxchecked_session'])
            + count($buckets['illustration']);
        $this->assertSame($total, $sum,
            "every php block must be executed, syntaxchecked-nonrunnable, or illustration.\\n" . $summary);

        $this->assertGreaterThan(0, count($buckets['executed']),
            'expected at least one executed php example');
    }
}
`)
  })
})


export {
  ReadmeExamplesTest
}
