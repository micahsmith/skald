//! Parses the marker pairs that the build fills with shared blocks:
//!
//! ```text
//! <!-- shared: NAME -->
//! <!-- end shared -->
//! ```

use std::fmt;

#[derive(Debug, Default, PartialEq, Eq)]
pub struct Parsed {
    /// In the order of their opening lines.
    pub pairs: Vec<Pair>,
    /// In line order.
    pub problems: Vec<MarkerError>,
}

#[derive(Debug, PartialEq, Eq)]
pub struct Pair {
    pub name: String,
    /// 1-based.
    pub opening: usize,
    /// `None` when a second opening abandoned the pair, or when the content ended first.
    pub closing: Option<usize>,
    /// True when any line, even a blank one, follows the opening inside the pair.
    pub holds_text: bool,
}

#[derive(Debug, PartialEq, Eq)]
pub enum MarkerError {
    SecondOpening { line: usize, first: usize },
    Unclosed { line: usize, name: String },
    StrayClosing { line: usize },
}

impl MarkerError {
    pub fn line(&self) -> usize {
        match self {
            MarkerError::SecondOpening { line, .. }
            | MarkerError::Unclosed { line, .. }
            | MarkerError::StrayClosing { line } => *line,
        }
    }
}

/// Writes the message without the path and line.
impl fmt::Display for MarkerError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            MarkerError::SecondOpening { first, .. } => write!(
                f,
                "a second opening marker comes before the closing marker of line {first}"
            ),
            MarkerError::Unclosed { name, .. } => {
                write!(f, "the block \"{name}\" has no closing marker")
            }
            MarkerError::StrayClosing { .. } => {
                f.write_str("a closing marker has no opening marker")
            }
        }
    }
}

const OPENING_START: &[u8] = b"<!-- shared: ";
const OPENING_END: &[u8] = b" -->";
const CLOSING: &[u8] = b"<!-- end shared -->";

/// Splits `content` on `\n`. A final `\n` ends the last line rather than starting an empty one.
pub fn lines(content: &[u8]) -> impl Iterator<Item = &[u8]> {
    content
        .split_inclusive(|&byte| byte == b'\n')
        .map(|line| line.strip_suffix(b"\n").unwrap_or(line))
}

impl Parsed {
    /// True when the content has any opening or closing line.
    pub fn has_markers(&self) -> bool {
        !self.pairs.is_empty() || !self.problems.is_empty()
    }

    /// Returns each problem as its line and message.
    pub fn problem_lines(&self) -> Vec<(usize, String)> {
        self.problems
            .iter()
            .map(|problem| (problem.line(), problem.to_string()))
            .collect()
    }
}

/// Parses `content`, which need not be UTF-8.
pub fn parse(content: &[u8]) -> Parsed {
    let mut parsed = Parsed::default();
    let mut open: Option<Pair> = None;
    for (index, line) in lines(content).enumerate() {
        let number = index + 1;
        if let Some(name) = opening_name(line) {
            if let Some(abandoned) = open.take() {
                parsed.problems.push(MarkerError::SecondOpening {
                    line: number,
                    first: abandoned.opening,
                });
                parsed.pairs.push(abandoned);
            }
            open = Some(Pair {
                name,
                opening: number,
                closing: None,
                holds_text: false,
            });
        } else if line == CLOSING {
            match open.take() {
                Some(mut pair) => {
                    pair.closing = Some(number);
                    parsed.pairs.push(pair);
                }
                None => parsed
                    .problems
                    .push(MarkerError::StrayClosing { line: number }),
            }
        } else if let Some(pair) = &mut open {
            pair.holds_text = true;
        }
    }
    if let Some(pair) = open {
        parsed.problems.push(MarkerError::Unclosed {
            line: pair.opening,
            name: pair.name.clone(),
        });
        parsed.pairs.push(pair);
    }
    parsed
}

fn opening_name(line: &[u8]) -> Option<String> {
    let name = line
        .strip_prefix(OPENING_START)?
        .strip_suffix(OPENING_END)?;
    let valid = !name.is_empty()
        && name
            .iter()
            .all(|&byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-');
    valid.then(|| name.iter().map(|&byte| char::from(byte)).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pair(name: &str, opening: usize, closing: Option<usize>, holds_text: bool) -> Pair {
        Pair {
            name: name.to_string(),
            opening,
            closing,
            holds_text,
        }
    }

    #[test]
    fn parses_an_empty_pair() {
        let parsed = parse(b"Intro\n<!-- shared: kb -->\n<!-- end shared -->\nOutro\n");

        assert_eq!(
            parsed,
            Parsed {
                pairs: vec![pair("kb", 2, Some(3), false)],
                problems: vec![],
            }
        );
    }

    #[test]
    fn pair_with_any_line_holds_text() {
        for input in [
            &b"<!-- shared: kb -->\nold\n<!-- end shared -->\n"[..],
            b"<!-- shared: kb -->\n\n<!-- end shared -->\n",
        ] {
            let parsed = parse(input);

            assert_eq!(parsed.pairs, [pair("kb", 1, Some(3), true)]);
            assert_eq!(parsed.problems, []);
        }
    }

    #[test]
    fn lookalike_lines_are_text() {
        let parsed = parse(
            "<!-- shared: café -->\n<!-- shared: Bad_Name -->\n<!-- shared:  -->\n\
             <!-- shared: kb -->\r\n <!-- end shared -->\n"
                .as_bytes(),
        );

        assert_eq!(parsed, Parsed::default());
    }

    #[test]
    fn second_opening_is_a_problem() {
        let parsed =
            parse(b"Intro\n<!-- shared: kb -->\n<!-- shared: kb -->\n<!-- end shared -->\n");

        assert_eq!(
            parsed.problems,
            [MarkerError::SecondOpening { line: 3, first: 2 }]
        );
        assert_eq!(
            parsed.pairs,
            [pair("kb", 2, None, false), pair("kb", 3, Some(4), false)]
        );
    }

    #[test]
    fn unclosed_opening_is_a_problem() {
        let parsed = parse(b"Intro\n<!-- shared: kb -->\nOutro\n");

        assert_eq!(
            parsed.problems,
            [MarkerError::Unclosed {
                line: 2,
                name: "kb".to_string()
            }]
        );
    }

    #[test]
    fn stray_closing_is_a_problem() {
        for (input, line) in [
            (&b"Intro\n<!-- end shared -->\nOutro\n"[..], 2),
            (
                b"<!-- shared: kb -->\n<!-- end shared -->\n<!-- end shared -->\n",
                3,
            ),
        ] {
            let parsed = parse(input);

            assert_eq!(parsed.problems, [MarkerError::StrayClosing { line }]);
        }
    }

    #[test]
    fn last_line_without_newline_closes_a_pair() {
        let parsed = parse(b"<!-- shared: kb -->\n<!-- end shared -->");

        assert_eq!(parsed.pairs, [pair("kb", 1, Some(2), false)]);
        assert_eq!(parsed.problems, []);
    }
}
