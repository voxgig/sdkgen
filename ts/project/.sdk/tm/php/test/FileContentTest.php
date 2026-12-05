<?php
declare(strict_types=1);

// ProjectName SDK test: the file flow content rule

require_once __DIR__ . '/../projectname_sdk.php';
require_once __DIR__ . '/Runner.php';

use PHPUnit\Framework\Attributes\DataProvider;
use PHPUnit\Framework\TestCase;

// The rule a file flow's steps share with apidef, which pins the same rows in
// its own content fixture: bytes as hex, text as a JSON string.
class FileContentTest extends TestCase
{
    public static function rows(): array
    {
        return [
            'bytes 8 0' => ['bytes', 8, 0, '000007070e0e1515'],
            'bytes 6 250' => ['bytes', 6, 250, 'fafa01010808'],
            'bytes 1 9' => ['bytes', 1, 9, '09'],
            'bytes 0 3' => ['bytes', 0, 3, ''],
            'text 6 0' => ['text', 6, 0, '"  \'\'.."'],
            'text 4 94' => ['text', 4, 94, '"~~%%"'],
            'text 3 95' => ['text', 3, 95, '"\n\n&"'],
        ];
    }

    /** @dataProvider rows */
    #[DataProvider('rows')]
    public function test_row(string $content, int $size, int $seed, string $expected): void
    {
        $got = Runner::file_content($content, $size, $seed);
        $this->assertSame($expected, 'bytes' === $content ? bin2hex($got) : json_encode($got));
    }

    public function test_a_full_write_holds_each_pair_the_rule_promises(): void
    {
        $bytes = Runner::file_content('bytes', 512, 1);
        foreach (["\x00\x00", "\xff\xff", "\r\r", "\n\n", '""', '--'] as $pair) {
            $this->assertStringContainsString($pair, $bytes, bin2hex($pair));
        }
        $text = Runner::file_content('text', 192, 1);
        foreach (["\n\n", '""', '--'] as $pair) {
            $this->assertStringContainsString($pair, $text, json_encode($pair));
        }
    }
}
