//! Text that keeps bytes that are not UTF-8, and the string operations that the file formats need.

use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::{OsStrExt, OsStringExt};

/// A byte `b` that is not UTF-8 becomes the character `ESCAPE + b`. These characters are private
/// use, and `decode` escapes the bytes of a real one, so `encode` always restores the input.
const ESCAPE: u32 = 0x10_FF00;

fn escaped_byte(c: char) -> Option<u8> {
    let code = c as u32;
    (code >= ESCAPE + 0x80).then(|| (code - ESCAPE) as u8)
}

fn push_byte(out: &mut String, byte: u8) {
    out.push(char::from_u32(ESCAPE + u32::from(byte)).expect("the code is below char::MAX"));
}

pub fn decode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len());
    for chunk in bytes.utf8_chunks() {
        for c in chunk.valid().chars() {
            if escaped_byte(c).is_some() {
                let mut buffer = [0; 4];
                for byte in c.encode_utf8(&mut buffer).bytes() {
                    push_byte(&mut out, byte);
                }
            } else {
                out.push(c);
            }
        }
        for byte in chunk.invalid() {
            push_byte(&mut out, *byte);
        }
    }
    out
}

pub fn encode(text: &str) -> Vec<u8> {
    let mut out = Vec::with_capacity(text.len());
    let mut buffer = [0; 4];
    for c in text.chars() {
        match escaped_byte(c) {
            Some(byte) => out.push(byte),
            None => out.extend_from_slice(c.encode_utf8(&mut buffer).as_bytes()),
        }
    }
    out
}

pub fn to_os(text: &str) -> OsString {
    OsString::from_vec(encode(text))
}

pub fn from_os(text: &OsStr) -> String {
    decode(text.as_bytes())
}

/// Turns `\r\n` and `\r` into `\n`.
pub fn unix_newlines(text: &str) -> String {
    text.replace("\r\n", "\n").replace('\r', "\n")
}

/// Splits at `\n`, without the empty line after a final `\n`.
pub fn split_lines(text: &str) -> Vec<&str> {
    let mut lines: Vec<&str> = text.split('\n').collect();
    if lines.last() == Some(&"") {
        lines.pop();
    }
    lines
}

/// Joins the words of `text` with single spaces.
pub fn squash(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Returns `text` in quotes, with every character outside printable ASCII as an escape.
pub fn ascii(text: &str) -> String {
    let quote = if text.contains('\'') && !text.contains('"') {
        '"'
    } else {
        '\''
    };
    let mut out = String::from(quote);
    for c in text.chars() {
        let code = c as u32;
        match c {
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            _ if c == quote => {
                out.push('\\');
                out.push(c);
            }
            ' '..='~' => out.push(c),
            _ => {
                if let Some(byte) = escaped_byte(c) {
                    out.push_str(&format!("\\udc{byte:02x}"));
                } else if code < 0x100 {
                    out.push_str(&format!("\\x{code:02x}"));
                } else if code < 0x1_0000 {
                    out.push_str(&format!("\\u{code:04x}"));
                } else {
                    out.push_str(&format!("\\U{code:08x}"));
                }
            }
        }
    }
    out.push(quote);
    out
}

/// Reads ASCII digits as a number, and any number that is too large as the maximum.
pub fn number(digits: &str) -> u64 {
    digits.parse().unwrap_or(u64::MAX)
}

/// Compiles a pattern once, and returns it.
macro_rules! re {
    ($pattern:expr) => {{
        static PATTERN: std::sync::LazyLock<regex_lite::Regex> =
            std::sync::LazyLock::new(|| regex_lite::Regex::new($pattern).expect("a valid pattern"));
        &*PATTERN
    }};
}
pub(crate) use re;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_byte_survives_a_round_trip() {
        let mut bytes: Vec<u8> = (0..=255).collect();
        bytes.extend("é — \u{10FF80}\u{10FFFF}".bytes());
        bytes.extend([0xE2, 0x80]);
        assert_eq!(encode(&decode(&bytes)), bytes);
    }

    #[test]
    fn ascii_escapes_and_picks_a_quote() {
        assert_eq!(ascii("a b"), "'a b'");
        assert_eq!(ascii("it's"), "\"it's\"");
        assert_eq!(ascii("é\n—😀"), "'\\xe9\\n\\u2014\\U0001f600'");
        assert_eq!(ascii(&decode(b"\xff")), "'\\udcff'");
    }
}
