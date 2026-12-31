use std::ops::Range;

pub const KEYWORDS: &str = "and as break by case constant continue do else elsedef elsif elsifdef end entry enum exit export fallthru for function global goto if ifdef include label loop namespace not or override procedure public retry return routine switch then to type until while with without xor";
pub const BUILTINS: &str = "abort and_bits append arctan atom c_func c_proc call call_func call_proc clear_screen close command_line compare cos date delete delete_routine equal find floor get_key getc getenv gets hash head include_paths insert integer length log machine_func machine_proc match mem_copy mem_set not_bits object open option_switches or_bits peek peek2s peek2u peek4s peek4u peek_string peeks pixel platform poke poke2 poke4 position power prepend print printf puts rand remainder remove repeat replace routine_id sequence sin splice sprintf sqrt system system_exec tail tan task_clock_start task_clock_stop task_create task_list task_schedule task_self task_status task_suspend task_yield time trace xor_bits";

// The indices in each semantic token refer to this legend's order.
pub const HIGHLIGHT_TYPES: &[&str] = &[
    "comment",
    "string",
    "number",
    "keyword",
    "type",
    "namespace",
    "function",
    "variable",
    "operator",
];

#[repr(u32)]
#[derive(Clone, Copy)]
enum Highlight {
    Comment,
    String,
    Number,
    Keyword,
    Type,
    Namespace,
    Function,
    Variable,
    Operator,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Visibility {
    Private,
    Public,
    Export,
    Global,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Kind {
    Namespace,
    Function,
    Procedure,
    Type,
    Variable,
    Constant,
}

impl Kind {
    pub fn document_kind(self) -> u32 {
        match self {
            Self::Namespace => 3,
            Self::Function | Self::Procedure => 12,
            Self::Type => 5,
            Self::Variable => 13,
            Self::Constant => 14,
        }
    }

    pub fn completion_kind(self) -> u32 {
        match self {
            Self::Namespace => 9,
            Self::Function | Self::Procedure => 3,
            Self::Type => 7,
            Self::Variable => 6,
            Self::Constant => 21,
        }
    }
}

#[derive(Clone, Debug)]
pub struct Symbol {
    pub name: String,
    pub kind: Kind,
    pub visibility: Visibility,
    pub selection: Range<usize>,
    pub span: Range<usize>,
    pub local: Option<Range<usize>>,
    pub signature: String,
    pub parameters: Vec<String>,
}

#[derive(Debug)]
pub struct Include {
    pub name: String,
    pub alias: Option<String>,
    pub public: bool,
    pub span: Range<usize>,
}

#[derive(Clone, Debug)]
pub struct Problem {
    pub span: Range<usize>,
    pub message: String,
}

#[derive(Clone, Debug)]
struct Token {
    span: Range<usize>,
    identifier: bool,
    literal: bool,
}

impl Token {
    fn text<'a>(&self, source: &'a str) -> &'a str {
        &source[self.span.clone()]
    }
}

#[derive(Default)]
pub struct Analysis {
    pub symbols: Vec<Symbol>,
    pub includes: Vec<Include>,
    pub namespace: Option<String>,
    pub no_indirect_after: Vec<(usize, bool)>,
    pub problems: Vec<Problem>,
    tokens: Vec<Token>,
    comments: Vec<Range<usize>>,
}

fn identifier_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || byte == b'_'
}

fn number_end(bytes: &[u8], start: usize) -> usize {
    let (base, prefix) = match bytes.get(start..start + 2) {
        Some([b'#', _]) => (16, 1),
        Some([b'0', b'b' | b'B']) => (2, 2),
        Some([b'0', b't' | b'T']) => (8, 2),
        Some([b'0', b'd' | b'D']) => (10, 2),
        Some([b'0', b'x' | b'X']) => (16, 2),
        _ => (10, 0),
    };
    let mut end = start + prefix;
    while bytes
        .get(end)
        .is_some_and(|&byte| (byte as char).is_digit(base) || byte == b'_')
    {
        end += 1;
    }
    if prefix != 0 {
        return end;
    }
    if bytes.get(end) == Some(&b'.') && bytes.get(end + 1) != Some(&b'.') {
        end += 1;
        while bytes.get(end).is_some_and(u8::is_ascii_digit) {
            end += 1;
        }
    }
    if matches!(bytes.get(end), Some(b'e' | b'E')) {
        let mut exponent = end + 1;
        if matches!(bytes.get(exponent), Some(b'+' | b'-')) {
            exponent += 1;
        }
        if bytes.get(exponent).is_some_and(u8::is_ascii_digit) {
            while bytes.get(exponent).is_some_and(u8::is_ascii_digit) {
                exponent += 1;
            }
            end = exponent;
        }
    }
    end
}

fn lex(source: &str) -> (Vec<Token>, Vec<Problem>, Vec<Range<usize>>) {
    let bytes = source.as_bytes();
    let mut cursor = 0;
    let mut tokens = Vec::new();
    let mut problems = Vec::new();
    let mut comments = Vec::new();
    while cursor < bytes.len() {
        let start = cursor;
        match bytes[cursor] {
            byte if byte.is_ascii_whitespace() => cursor += 1,
            b'-' if bytes.get(cursor + 1) == Some(&b'-') => {
                cursor = line_end(source, cursor);
                comments.push(start..cursor);
            }
            b'/' if bytes.get(cursor + 1) == Some(&b'*') => {
                cursor += 2;
                let mut depth = 1;
                while cursor < bytes.len() && depth > 0 {
                    match bytes.get(cursor..cursor + 2) {
                        Some(b"/*") => {
                            depth += 1;
                            cursor += 2;
                        }
                        Some(b"*/") => {
                            depth -= 1;
                            cursor += 2;
                        }
                        _ => cursor += 1,
                    }
                }
                if depth > 0 {
                    problems.push(problem(start..start + 2, "Unclosed block comment"));
                }
                comments.push(start..cursor);
            }
            b'#' if cursor == 0 && bytes.get(1) == Some(&b'!') => {
                cursor = line_end(source, cursor);
                comments.push(start..cursor);
            }
            b'b' | b'x' if bytes.get(cursor + 1) == Some(&b'"') => {
                cursor += 2;
                if let Some(end) = source[cursor..].find('"') {
                    cursor += end + 1;
                } else {
                    cursor = bytes.len();
                    problems.push(problem(start..start + 2, "Unclosed literal"));
                }
                tokens.push(Token {
                    span: start..cursor,
                    identifier: false,
                    literal: true,
                });
            }
            quote @ (b'"' | b'\'' | b'\x60') => {
                let triple = quote == b'"' && bytes.get(cursor..cursor + 3) == Some(b"\"\"\"");
                let width = if triple { 3 } else { 1 };
                cursor += width;
                let mut closed = false;
                while cursor < bytes.len() {
                    if bytes[cursor] == quote
                        && (!triple || bytes.get(cursor..cursor + 3) == Some(b"\"\"\""))
                    {
                        cursor += width;
                        closed = true;
                        break;
                    }
                    if !triple && quote != b'\x60' && matches!(bytes[cursor], b'\n' | b'\r') {
                        break;
                    }
                    if !triple
                        && quote != b'\x60'
                        && bytes[cursor] == b'\\'
                        && bytes
                            .get(cursor + 1)
                            .is_some_and(|byte| !matches!(byte, b'\n' | b'\r'))
                    {
                        cursor += 1;
                    }
                    cursor += 1;
                }
                if !closed {
                    problems.push(problem(start..start + width, "Unclosed literal"));
                }
                tokens.push(Token {
                    span: start..cursor,
                    identifier: false,
                    literal: true,
                });
            }
            byte if byte.is_ascii_digit()
                || (byte == b'.'
                    && (cursor == 0 || bytes[cursor - 1] != b'.')
                    && bytes.get(cursor + 1).is_some_and(u8::is_ascii_digit))
                || (byte == b'#' && bytes.get(cursor + 1).is_some_and(u8::is_ascii_hexdigit)) =>
            {
                cursor = number_end(bytes, start);
                tokens.push(Token {
                    span: start..cursor,
                    identifier: false,
                    literal: false,
                });
            }
            byte if identifier_byte(byte) => {
                cursor += 1;
                while bytes.get(cursor).is_some_and(|b| identifier_byte(*b)) {
                    cursor += 1;
                }
                tokens.push(Token {
                    span: start..cursor,
                    identifier: true,
                    literal: false,
                });
            }
            byte if byte.is_ascii() => {
                cursor += 1;
                tokens.push(Token {
                    span: start..cursor,
                    identifier: false,
                    literal: false,
                });
            }
            _ => cursor += source[cursor..].chars().next().unwrap().len_utf8(),
        }
    }
    (tokens, problems, comments)
}

fn problem(span: Range<usize>, message: &str) -> Problem {
    Problem {
        span,
        message: message.into(),
    }
}

fn line_end(source: &str, offset: usize) -> usize {
    source[offset..]
        .find('\n')
        .map_or(source.len(), |end| offset + end)
}

fn starts_line(source: &str, start: usize) -> bool {
    let prefix = &source[..start];
    prefix[prefix.rfind('\n').map_or(0, |line| line + 1)..]
        .trim_matches(|ch: char| ch.is_whitespace() || ch == '\u{feff}')
        .is_empty()
}

fn visibility(text: &str) -> Option<Visibility> {
    match text {
        "public" => Some(Visibility::Public),
        "global" => Some(Visibility::Global),
        "export" => Some(Visibility::Export),
        "override" => Some(Visibility::Private),
        _ => None,
    }
}

fn named(token: &Token, source: &str) -> bool {
    token.identifier
        && !KEYWORDS
            .split_whitespace()
            .any(|word| word == token.text(source))
}

fn declaration(
    source: &str,
    token: &Token,
    kind: Kind,
    visibility: Visibility,
    span: Range<usize>,
    signature: String,
) -> Symbol {
    Symbol {
        name: token.text(source).into(),
        kind,
        visibility,
        selection: token.span.clone(),
        span,
        local: None,
        signature,
        parameters: Vec::new(),
    }
}

fn parse_include(
    source: &str,
    keyword: &Token,
    next: Option<&Token>,
    public: bool,
) -> Option<Include> {
    let first = next?;
    let end = line_end(source, keyword.span.end);
    if first.span.start >= end {
        return None;
    }
    let (name, end_name) = if first.literal && first.text(source).starts_with('"') {
        (
            first.text(source).strip_prefix('"')?.strip_suffix('"')?,
            first.span.end,
        )
    } else {
        let rest = &source[first.span.start..end];
        let length = rest.find(char::is_whitespace).unwrap_or(rest.len());
        (&rest[..length], first.span.start + length)
    };
    let mut words = source[end_name..end].split_whitespace();
    let alias = if words.next() == Some("as") {
        words.next().map(str::to_owned)
    } else {
        None
    };
    Some(Include {
        name: name.into(),
        alias,
        public,
        span: first.span.start..end_name,
    })
}

fn matching_pair(tokens: &[Token], source: &str, start: usize) -> Option<usize> {
    let mut stack = Vec::new();
    for (index, token) in tokens.iter().enumerate().skip(start) {
        match token.text(source) {
            "(" => stack.push(")"),
            "[" => stack.push("]"),
            "{" => stack.push("}"),
            close @ (")" | "]" | "}") if stack.pop() != Some(close) => return None,
            _ => {}
        }
        if stack.is_empty() {
            return Some(index);
        }
    }
    None
}

fn segments<'a>(tokens: &'a [Token], source: &str) -> Vec<&'a [Token]> {
    let mut result = Vec::new();
    let mut depth: usize = 0;
    let mut start = 0;
    for (index, token) in tokens.iter().enumerate() {
        match token.text(source) {
            "(" | "[" | "{" => depth += 1,
            ")" | "]" | "}" => depth = depth.saturating_sub(1),
            "," if depth == 0 => {
                result.push(&tokens[start..index]);
                start = index + 1;
            }
            _ => {}
        }
    }
    if start < tokens.len() {
        result.push(&tokens[start..]);
    }
    result.retain(|segment| !segment.is_empty());
    result
}

impl Analysis {
    pub fn parse(source: &str) -> Self {
        let (tokens, problems, comments) = lex(source);
        let mut result = Analysis {
            problems,
            comments,
            ..Analysis::default()
        };
        let mut routine: Option<(usize, usize)> = None;
        let mut delimiters = Vec::new();
        let mut index = 0;
        while let Some(first) = tokens.get(index) {
            let mut cursor = index;
            let mut access = Visibility::Private;
            if let Some(modifier) = visibility(first.text(source)) {
                access = modifier;
                cursor += 1;
            }
            let Some(head) = tokens.get(cursor) else {
                break;
            };
            let word = head.text(source);
            let next = tokens.get(cursor + 1);
            let start = first.span.start;
            let line_end = line_end(source, start);
            if word == "end"
                && let (Some(next), Some((symbol, first_local))) = (next, routine)
            {
                let kind = result.symbols[symbol].kind;
                if matches!(
                    (next.text(source), kind),
                    ("function", Kind::Function)
                        | ("procedure", Kind::Procedure)
                        | ("type", Kind::Type)
                ) {
                    let end = next.span.end;
                    let scope = result.symbols[symbol].span.start..end;
                    result.symbols[symbol].span = scope.clone();
                    for local in &mut result.symbols[first_local..] {
                        local.local = Some(scope.clone());
                    }
                    routine = None;
                    index = cursor + 2;
                    continue;
                }
            }
            if word == "include"
                && let Some(include) =
                    parse_include(source, head, next, access == Visibility::Public)
            {
                result.includes.push(include);
                index = tokens.partition_point(|token| token.span.start < line_end);
                continue;
            }
            if matches!(word, "with" | "without")
                && next.is_some_and(|token| token.text(source) == "indirect_includes")
            {
                result.no_indirect_after.push((start, word == "without"));
            }
            if word == "namespace"
                && let Some(name) = next.filter(|name| named(name, source))
            {
                result.namespace = Some(name.text(source).into());
                result.symbols.push(declaration(
                    source,
                    name,
                    Kind::Namespace,
                    access,
                    start..name.span.end,
                    format!("namespace {}", name.text(source)),
                ));
                index = cursor + 2;
                continue;
            }
            let routine_kind = match word {
                "function" => Some(Kind::Function),
                "procedure" => Some(Kind::Procedure),
                "type" => Some(Kind::Type),
                _ => None,
            };
            if let Some(kind) = routine_kind
                && let Some(name) = next.filter(|name| named(name, source))
                && tokens
                    .get(cursor + 2)
                    .is_some_and(|token| token.text(source) == "(")
                && let Some(close) = matching_pair(&tokens, source, cursor + 2)
            {
                if let Some((old, first_local)) = routine {
                    let scope = result.symbols[old].span.start..start;
                    result.symbols[old].span = scope.clone();
                    for local in &mut result.symbols[first_local..] {
                        local.local = Some(scope.clone());
                    }
                }
                let end = tokens[close].span.end;
                let mut symbol = declaration(
                    source,
                    name,
                    kind,
                    access,
                    start..source.len(),
                    source[head.span.start..end]
                        .split_whitespace()
                        .collect::<Vec<_>>()
                        .join(" "),
                );
                let parameters = segments(&tokens[cursor + 3..close], source);
                symbol.parameters = parameters
                    .iter()
                    .map(|parameter| {
                        let first = parameter.first().unwrap();
                        let last = parameter.last().unwrap();
                        source[first.span.start..last.span.end]
                            .split_whitespace()
                            .collect::<Vec<_>>()
                            .join(" ")
                    })
                    .collect();
                let symbol_index = result.symbols.len();
                result.symbols.push(symbol);
                routine = Some((symbol_index, symbol_index + 1));
                for parameter in &parameters {
                    if let [ty, name, ..] = parameter
                        && named(name, source)
                    {
                        result.symbols.push(declaration(
                            source,
                            name,
                            Kind::Variable,
                            Visibility::Private,
                            name.span.clone(),
                            format!("{} {}", ty.text(source), name.text(source)),
                        ));
                    }
                }
                index = close + 1;
                continue;
            }
            if (starts_line(source, start) || cursor > index)
                && delimiters.is_empty()
                && next.is_some_and(|name| {
                    named(name, source)
                        && (name.span.start < line_end || matches!(word, "constant" | "enum"))
                })
            {
                let declaration_kind = match word {
                    "constant" | "enum" => Some(Kind::Constant),
                    "for" if routine.is_some() => Some(Kind::Variable),
                    _ if named(head, source)
                        && tokens.get(cursor + 2).is_none_or(|token| {
                            token.span.start >= line_end || matches!(token.text(source), "=" | ",")
                        }) =>
                    {
                        Some(Kind::Variable)
                    }
                    _ => None,
                };
                if let Some(kind) = declaration_kind {
                    let mut argument = cursor + 1;
                    let mut depth = Vec::new();
                    let mut expects_name = true;
                    while let Some(token) = tokens.get(argument) {
                        if !expects_name
                            && depth.is_empty()
                            && source[tokens[argument - 1].span.end..token.span.start]
                                .contains('\n')
                        {
                            break;
                        }
                        let text = token.text(source);
                        if expects_name {
                            if !named(token, source) {
                                break;
                            }
                            result.symbols.push(declaration(
                                source,
                                token,
                                kind,
                                access,
                                token.span.clone(),
                                format!("{word} {text}"),
                            ));
                            expects_name = false;
                        }
                        if word == "for" {
                            break;
                        }
                        match text {
                            "(" => depth.push(")"),
                            "[" => depth.push("]"),
                            "{" => depth.push("}"),
                            ")" | "]" | "}" if depth.last() == Some(&text) => {
                                depth.pop();
                            }
                            "," if depth.is_empty() => expects_name = true,
                            _ => {}
                        }
                        argument += 1;
                    }
                    // Keep scanning the initializer for bracket diagnostics.
                    index = cursor + 2;
                    continue;
                }
            }
            match word {
                "(" => delimiters.push((")", head.span.clone())),
                "[" => delimiters.push(("]", head.span.clone())),
                "{" => delimiters.push(("}", head.span.clone())),
                ")" | "]" | "}" => {
                    if delimiters
                        .last()
                        .is_some_and(|(expected, _)| *expected == word)
                    {
                        delimiters.pop();
                    } else {
                        result
                            .problems
                            .push(problem(head.span.clone(), "Unexpected closing delimiter"));
                    }
                }
                _ => {}
            }
            index = cursor + 1;
        }
        if let Some((symbol, first_local)) = routine {
            let scope = result.symbols[symbol].span.clone();
            for local in &mut result.symbols[first_local..] {
                local.local = Some(scope.clone());
            }
        }
        for (close, span) in delimiters {
            result
                .problems
                .push(problem(span, &format!("Expected '{close}'")));
        }
        result.tokens = tokens;
        result
    }

    pub fn semantic_tokens(&self, source: &str) -> Vec<u32> {
        let declarations: std::collections::HashMap<_, _> = self
            .symbols
            .iter()
            .map(|symbol| (symbol.selection.start, symbol.kind))
            .collect();
        let mut spans: Vec<_> = self
            .comments
            .iter()
            .cloned()
            .map(|span| (span, Highlight::Comment))
            .chain(
                self.includes
                    .iter()
                    .map(|include| (include.span.clone(), Highlight::String)),
            )
            .collect();
        for (index, token) in self.tokens.iter().enumerate() {
            let word = token.text(source);
            let previous = index
                .checked_sub(1)
                .map(|index| self.tokens[index].text(source));
            let next = self.tokens.get(index + 1).map(|next| next.text(source));
            let highlight = if token.literal {
                Highlight::String
            } else if word.as_bytes()[0].is_ascii_digit()
                || (word.len() > 1 && word.starts_with(['.', '#']))
            {
                Highlight::Number
            } else if token.identifier {
                if KEYWORDS.split_whitespace().any(|keyword| keyword == word) {
                    Highlight::Keyword
                } else if matches!(word, "atom" | "integer" | "object" | "sequence") {
                    Highlight::Type
                } else if let Some(kind) = declarations.get(&token.span.start) {
                    match kind {
                        Kind::Namespace => Highlight::Namespace,
                        Kind::Type => Highlight::Type,
                        Kind::Function | Kind::Procedure => Highlight::Function,
                        Kind::Variable | Kind::Constant => Highlight::Variable,
                    }
                } else if next == Some(":") || previous == Some("as") {
                    Highlight::Namespace
                } else if next == Some("(") || BUILTINS.split_whitespace().any(|name| name == word)
                {
                    Highlight::Function
                } else {
                    continue;
                }
            } else if matches!(
                word,
                "=" | "+" | "-" | "*" | "/" | "&" | "<" | ">" | "!" | "?" | "$"
            ) {
                Highlight::Operator
            } else {
                continue;
            };
            spans.push((token.span.clone(), highlight));
        }
        spans.sort_unstable_by_key(|(span, _)| (span.start, std::cmp::Reverse(span.end)));
        encode_highlights(source, spans)
    }

    pub fn name_at<'a>(
        &self,
        source: &'a str,
        cursor: usize,
        complete: bool,
    ) -> Option<(Option<&'a str>, &'a str)> {
        let index = self.tokens.partition_point(|token| token.span.end < cursor);
        let token = self.tokens.get(index);
        let token = token.filter(|token| token.span.start <= cursor);
        if token.is_some_and(|token| token.literal) {
            return None;
        }
        if complete && token.is_none_or(|token| !token.identifier) {
            let left = self
                .tokens
                .partition_point(|token| token.span.end <= cursor);
            let namespace = left
                .checked_sub(1)
                .and_then(|colon| self.namespace_before(source, colon));
            let line = &source[source[..cursor].rfind('\n').map_or(0, |start| start + 1)..cursor];
            if line.contains("--") {
                return None;
            }
            return Some((namespace, ""));
        }
        let token = token.filter(|token| token.identifier)?;
        let end = if complete { cursor } else { token.span.end };
        let namespace = index
            .checked_sub(1)
            .and_then(|left| self.namespace_before(source, left));
        Some((namespace, &source[token.span.start..end]))
    }

    fn namespace_before<'a>(&self, source: &'a str, colon: usize) -> Option<&'a str> {
        let previous = self.tokens.get(colon.checked_sub(1)?)?;
        if self.tokens.get(colon)?.text(source) == ":" && previous.identifier {
            Some(previous.text(source))
        } else {
            None
        }
    }

    pub fn call_at<'a>(
        &self,
        source: &'a str,
        cursor: usize,
    ) -> Option<(Option<&'a str>, &'a str, u32)> {
        let end = self
            .tokens
            .partition_point(|token| token.span.end <= cursor);
        let mut stack: Vec<&str> = Vec::new();
        let mut argument = 0;
        for index in (0..end).rev() {
            match self.tokens[index].text(source) {
                ")" => stack.push("("),
                "]" => stack.push("["),
                "}" => stack.push("{"),
                open @ ("(" | "[" | "{") if !stack.is_empty() => {
                    if stack.pop() != Some(open) {
                        return None;
                    }
                }
                "(" => {
                    if let Some(name) = index
                        .checked_sub(1)
                        .filter(|i| named(&self.tokens[*i], source))
                    {
                        let namespace = name
                            .checked_sub(1)
                            .and_then(|left| self.namespace_before(source, left));
                        return Some((namespace, self.tokens[name].text(source), argument));
                    }
                    argument = 0;
                }
                "[" | "{" => argument = 0,
                "," if stack.is_empty() => argument += 1,
                _ => {}
            }
        }
        None
    }

    pub fn indirect(&self, cursor: usize) -> bool {
        !self
            .no_indirect_after
            .iter()
            .rev()
            .find(|(at, _)| *at <= cursor)
            .is_some_and(|(_, disabled)| *disabled)
    }

    pub fn word_end(&self, cursor: usize) -> usize {
        let index = self.tokens.partition_point(|token| token.span.end < cursor);
        self.tokens
            .get(index)
            .filter(|token| token.identifier && token.span.start <= cursor)
            .map_or(cursor, |token| token.span.end)
    }
}

fn encode_highlights(source: &str, spans: Vec<(Range<usize>, Highlight)>) -> Vec<u32> {
    let mut data = Vec::new();
    let (mut line, mut character, mut cursor) = (0, 0, 0);
    let (mut previous_line, mut previous_character) = (0, 0);
    for (span, highlight) in spans {
        if span.start < cursor {
            continue;
        }
        let gap = &source[cursor..span.start];
        if let Some((lines, last)) = gap.rsplit_once('\n') {
            line += 1 + lines.bytes().filter(|&byte| byte == b'\n').count() as u32;
            character = last.encode_utf16().count() as u32;
        } else {
            character += gap.encode_utf16().count() as u32;
        }
        // Use one token per line, as editors need not support multiline tokens.
        for piece in source[span.clone()].split_inclusive('\n') {
            let length = piece.trim_end_matches(['\n', '\r']).encode_utf16().count() as u32;
            if length != 0 {
                let delta_line = line - previous_line;
                let delta_character = if delta_line == 0 {
                    character - previous_character
                } else {
                    character
                };
                data.extend([delta_line, delta_character, length, highlight as u32, 0]);
                previous_line = line;
                previous_character = character;
            }
            if piece.ends_with('\n') {
                line += 1;
                character = 0;
            } else {
                character += piece.encode_utf16().count() as u32;
            }
        }
        cursor = span.end;
    }
    data
}

pub fn offset(text: &str, line: usize, character: usize) -> Option<usize> {
    let start = if line == 0 {
        0
    } else {
        text.match_indices('\n').nth(line - 1)?.0 + 1
    };
    let line = text[start..line_end(text, start)].trim_end_matches('\r');
    let mut units = 0;
    for (relative, ch) in line.char_indices() {
        if units == character {
            return Some(start + relative);
        }
        units += ch.len_utf16();
        if units > character {
            return None;
        }
    }
    Some(start + line.len())
}

pub fn position(text: &str, offset: usize) -> serde_json::Value {
    let prefix = &text[..offset];
    let line = prefix.bytes().filter(|byte| *byte == b'\n').count();
    let start = prefix.rfind('\n').map_or(0, |last| last + 1);
    let character = prefix[start..]
        .trim_end_matches('\r')
        .encode_utf16()
        .count();
    serde_json::json!({"line": line, "character": character})
}

pub fn range(text: &str, span: Range<usize>) -> serde_json::Value {
    serde_json::json!({"start": position(text, span.start), "end": position(text, span.end)})
}
