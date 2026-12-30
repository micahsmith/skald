//! Reads the JSON that Claude Code prints.

#[derive(Debug, PartialEq)]
pub enum Json {
    Null,
    Bool(bool),
    Number(f64),
    Text(String),
    List(Vec<Json>),
    Object(Vec<(String, Json)>),
}

impl Json {
    pub fn parse(text: &str) -> Option<Json> {
        let mut parser = Parser {
            text,
            index: 0,
            depth: 0,
        };
        let value = parser.value()?;
        parser.skip_space();
        (parser.index == text.len()).then_some(value)
    }

    /// Returns the value of `key`. The last one wins when the object repeats the key.
    pub fn get(&self, key: &str) -> Option<&Json> {
        match self {
            Json::Object(pairs) => {
                let pair = pairs.iter().rev().find(|(name, _)| name == key);
                pair.map(|(_, value)| value)
            }
            _ => None,
        }
    }

    pub fn text(&self, key: &str) -> Option<&str> {
        match self.get(key) {
            Some(Json::Text(text)) => Some(text),
            _ => None,
        }
    }

    pub fn list(&self, key: &str) -> &[Json] {
        match self.get(key) {
            Some(Json::List(items)) => items,
            _ => &[],
        }
    }
}

/// Deeper input fails to parse, so that it cannot overflow the stack.
const MAX_DEPTH: usize = 200;

struct Parser<'a> {
    text: &'a str,
    index: usize,
    depth: usize,
}

impl Parser<'_> {
    fn rest(&self) -> &str {
        &self.text[self.index..]
    }

    fn skip_space(&mut self) {
        let rest = self.rest();
        let trimmed = rest.trim_start_matches([' ', '\t', '\n', '\r']);
        self.index += rest.len() - trimmed.len();
    }

    /// Skips spaces, and then takes `token` when it comes next.
    fn take(&mut self, token: &str) -> bool {
        self.skip_space();
        let found = self.rest().starts_with(token);
        if found {
            self.index += token.len();
        }
        found
    }

    fn value(&mut self) -> Option<Json> {
        self.skip_space();
        match self.rest().bytes().next()? {
            b'{' => self.nested(Parser::object),
            b'[' => self.nested(Parser::list),
            b'"' => self.string().map(Json::Text),
            b't' => self.take("true").then_some(Json::Bool(true)),
            b'f' => self.take("false").then_some(Json::Bool(false)),
            b'n' => self.take("null").then_some(Json::Null),
            _ => self.number(),
        }
    }

    fn nested(&mut self, read: fn(&mut Self) -> Option<Json>) -> Option<Json> {
        self.depth += 1;
        if self.depth > MAX_DEPTH {
            return None;
        }
        self.index += 1;
        let value = read(self);
        self.depth -= 1;
        value
    }

    fn object(&mut self) -> Option<Json> {
        let mut pairs = Vec::new();
        if self.take("}") {
            return Some(Json::Object(pairs));
        }
        loop {
            self.skip_space();
            let key = self.string()?;
            if !self.take(":") {
                return None;
            }
            pairs.push((key, self.value()?));
            if self.take("}") {
                return Some(Json::Object(pairs));
            }
            if !self.take(",") {
                return None;
            }
        }
    }

    fn list(&mut self) -> Option<Json> {
        let mut items = Vec::new();
        if self.take("]") {
            return Some(Json::List(items));
        }
        loop {
            items.push(self.value()?);
            if self.take("]") {
                return Some(Json::List(items));
            }
            if !self.take(",") {
                return None;
            }
        }
    }

    fn number(&mut self) -> Option<Json> {
        let in_number = |c: char| c.is_ascii_digit() || matches!(c, '-' | '+' | '.' | 'e' | 'E');
        let rest = self.rest();
        let digits = &rest[..rest.find(|c| !in_number(c)).unwrap_or(rest.len())];
        if !digits
            .trim_start_matches('-')
            .starts_with(|c: char| c.is_ascii_digit())
        {
            return None;
        }
        let value = digits.parse().ok()?;
        self.index += digits.len();
        Some(Json::Number(value))
    }

    fn string(&mut self) -> Option<String> {
        if !self.rest().starts_with('"') {
            return None;
        }
        self.index += 1;
        let mut out = String::new();
        loop {
            let c = self.rest().chars().next()?;
            self.index += c.len_utf8();
            match c {
                '"' => return Some(out),
                '\\' => out.push(self.escape()?),
                c if (c as u32) < 0x20 => return None,
                c => out.push(c),
            }
        }
    }

    fn escape(&mut self) -> Option<char> {
        let c = self.rest().chars().next()?;
        self.index += c.len_utf8();
        Some(match c {
            '"' | '\\' | '/' => c,
            'b' => '\u{8}',
            'f' => '\u{c}',
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'u' => {
                let high = self.hex()?;
                let is_pair = (0xD800..0xDC00).contains(&high) && self.rest().starts_with("\\u");
                if !is_pair {
                    return Some(char::from_u32(high).unwrap_or(char::REPLACEMENT_CHARACTER));
                }
                let start = self.index;
                self.index += 2;
                let low = self.hex()?;
                if !(0xDC00..0xE000).contains(&low) {
                    self.index = start;
                    return Some(char::REPLACEMENT_CHARACTER);
                }
                char::from_u32(0x1_0000 + ((high - 0xD800) << 10) + (low - 0xDC00))?
            }
            _ => return None,
        })
    }

    fn hex(&mut self) -> Option<u32> {
        let digits = self.rest().get(..4)?;
        if !digits.bytes().all(|byte| byte.is_ascii_hexdigit()) {
            return None;
        }
        let value = u32::from_str_radix(digits, 16).ok();
        self.index += 4;
        value
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn values_parse() {
        let value =
            Json::parse(r#" {"a": [1, -2.5e1, true, null], "b": "x\n\u00e9\ud83d\ude00"} "#)
                .expect("valid JSON");
        assert_eq!(value.list("a")[1], Json::Number(-25.0));
        assert_eq!(value.text("b"), Some("x\né😀"));
        assert_eq!(value.get("c"), None);
    }

    #[test]
    fn malformed_input_is_refused() {
        let deep = "[".repeat(100_000);
        for text in [
            "",
            "{",
            "{\"a\" 1}",
            "[1,]",
            "1 2",
            "\"\\x\"",
            "\"a",
            "+1",
            "tru",
            &deep,
        ] {
            assert_eq!(Json::parse(text), None, "{}", &text[..text.len().min(20)]);
        }
    }
}
