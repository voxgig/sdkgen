// The content rule a file flow's steps share with apidef, which pins the
// same rows in its own content fixture: bytes as hex, text as a JSON string.

mod common;

use common::{file_content_bytes, file_content_text};

fn hex(data: &[u8]) -> String {
    data.iter().map(|b| format!("{:02x}", b)).collect()
}

#[test]
fn file_content_rows() {
    for (size, seed, expected) in [(8, 0, "000007070e0e1515"), (6, 250, "fafa01010808"), (1, 9, "09"), (0, 3, "")] {
        assert_eq!(hex(&file_content_bytes(size, seed)), expected, "bytes {} {}", size, seed);
    }
    for (size, seed, expected) in [(6, 0, "  ''.."), (4, 94, "~~%%"), (3, 95, "\n\n&")] {
        assert_eq!(file_content_text(size, seed), expected, "text {} {}", size, seed);
    }
}

#[test]
fn file_content_holds_each_pair() {
    let bytes = file_content_bytes(512, 1);
    for pair in [[0x00u8, 0x00], [0xff, 0xff], [0x0d, 0x0d], [0x0a, 0x0a], [0x22, 0x22], [0x2d, 0x2d]] {
        assert!(bytes.windows(2).any(|w| w == pair), "{:?}", pair);
    }
    let text = file_content_text(192, 1);
    for pair in ["\n\n", "\"\"", "--"] {
        assert!(text.contains(pair), "{:?}", pair);
    }
}
