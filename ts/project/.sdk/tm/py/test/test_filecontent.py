# The content rule a file flow's steps share with apidef, which pins the same
# rows in its own content fixture: bytes as hex, text as a JSON string.

import json

import pytest

from test import runner


ROWS = [
    ("bytes", 8, 0, "000007070e0e1515"),
    ("bytes", 6, 250, "fafa01010808"),
    ("bytes", 1, 9, "09"),
    ("bytes", 0, 3, ""),
    ("text", 6, 0, '"  \'\'.."'),
    ("text", 4, 94, '"~~%%"'),
    ("text", 3, 95, '"\\n\\n&"'),
]


@pytest.mark.parametrize("content,size,seed,expected", ROWS)
def test_file_content(content, size, seed, expected):
    got = runner.file_content(content, size, seed)
    shown = got.hex() if "bytes" == content else json.dumps(got.decode("utf-8"))
    assert expected == shown


def test_a_full_write_holds_each_pair_the_rule_promises():
    spaced = " ".join(runner.file_content("bytes", 512, 1).hex()[i:i + 2] for i in range(0, 1024, 2))
    for pair in ("00 00", "ff ff", "0d 0d", "0a 0a", "22 22", "2d 2d"):
        assert pair in spaced, pair
    text = runner.file_content("text", 192, 1).decode("utf-8")
    for pair in ("\n\n", '""', "--"):
        assert pair in text, repr(pair)
