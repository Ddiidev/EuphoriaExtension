use serde_json::{Value, json};
use std::io::Write;
use std::path::Path;
use std::process::{Command, Stdio};
use url::Url;

fn request(id: u32, method: &str, params: Value) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params})
}

fn notify(method: &str, params: Value) -> Value {
    json!({"jsonrpc": "2.0", "method": method, "params": params})
}

fn url(path: &Path) -> String {
    Url::from_file_path(path).unwrap().into()
}

fn exchange(mut messages: Vec<Value>) -> Vec<Value> {
    messages.push(request(999, "shutdown", Value::Null));
    messages.push(notify("exit", Value::Null));
    let mut child = Command::new(env!("CARGO_BIN_EXE_euphoria-lsp"))
        .arg("--stdio")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut stdin = child.stdin.take().unwrap();
    for message in messages {
        let body = message.to_string();
        write!(stdin, "Content-Length: {}\r\n\r\n{body}", body.len()).unwrap();
    }
    drop(stdin);
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());
    let mut rest = output.stdout.as_slice();
    let mut received = Vec::new();
    while !rest.is_empty() {
        let split = rest
            .windows(4)
            .position(|window| window == b"\r\n\r\n")
            .unwrap();
        let length: usize = std::str::from_utf8(&rest[..split])
            .unwrap()
            .strip_prefix("Content-Length: ")
            .unwrap()
            .parse()
            .unwrap();
        received.push(serde_json::from_slice(&rest[split + 4..split + 4 + length]).unwrap());
        rest = &rest[split + 4 + length..];
    }
    received
}

fn result(messages: &[Value], id: u32) -> &Value {
    &messages.iter().find(|msg| msg["id"] == id).unwrap()["result"]
}

#[test]
fn syntax_highlighting_uses_utf16_and_tracks_open_buffer_changes() {
    let uri = url(&Path::new(env!("CARGO_MANIFEST_DIR")).join("target/highlight.ex"));
    let text = concat!(
        "include std/console.e as con\r\n",
        "/* outer\r\n",
        "   /* nested */ still comment */\r\n",
        "public function sample(integer n)\r\n",
        "    return \"🌊\" & {#FF, 0b11, 0t17, 1.5e-3, .5} -- tail\r\n",
        "end function\r\n",
        "sequence raw = x\"FF\r\n",
        "00\"\r\n"
    );
    let document = json!({"textDocument": {"uri": uri}});
    let messages = exchange(vec![
        request(1, "initialize", json!({})),
        notify(
            "textDocument/didOpen",
            json!({"textDocument": {"uri": uri, "version": 1, "text": text}}),
        ),
        request(2, "textDocument/semanticTokens/full", document.clone()),
        notify(
            "textDocument/didChange",
            json!({
                "textDocument": {"uri": uri, "version": 2}, "contentChanges": [{"text": "-- updated"}]
            }),
        ),
        request(3, "textDocument/semanticTokens/full", document),
    ]);
    let provider = &result(&messages, 1)["capabilities"]["semanticTokensProvider"];
    assert_eq!(provider["full"], true);
    let types = provider["legend"]["tokenTypes"].as_array().unwrap();
    let decoded = |id, source: &str| {
        let data = result(&messages, id)["data"].as_array().unwrap();
        let source_lines: Vec<_> = source
            .lines()
            .map(|line| line.encode_utf16().collect::<Vec<_>>())
            .collect();
        let (mut line, mut column) = (0, 0);
        data.chunks_exact(5)
            .map(|part| {
                let number = |index: usize| part[index].as_u64().unwrap() as usize;
                line += number(0);
                column = if number(0) == 0 {
                    column + number(1)
                } else {
                    number(1)
                };
                (
                    types[number(3)].as_str().unwrap(),
                    String::from_utf16(&source_lines[line][column..column + number(2)]).unwrap(),
                )
            })
            .collect::<Vec<_>>()
    };
    let actual = decoded(2, text);
    for (kind, value) in [
        ("string", "std/console.e"),
        ("namespace", "con"),
        ("comment", "/* outer"),
        ("comment", "   /* nested */ still comment */"),
        ("keyword", "function"),
        ("function", "sample"),
        ("type", "integer"),
        ("string", "\"🌊\""),
        ("number", "#FF"),
        ("number", "0b11"),
        ("number", "0t17"),
        ("number", "1.5e-3"),
        ("number", ".5"),
        ("comment", "-- tail"),
        ("string", "x\"FF"),
        ("string", "00\""),
    ] {
        assert!(
            actual.contains(&(kind, value.into())),
            "Missing {kind} token {value}: {actual:?}"
        );
    }
    assert_eq!(
        decoded(3, "-- updated"),
        vec![("comment", "-- updated".into())]
    );
}

#[test]
fn editor_queries_track_namespaces_scopes_nested_arguments_and_live_changes() {
    let folder = Path::new(env!("CARGO_MANIFEST_DIR")).join("target/protocol-fixtures");
    std::fs::create_dir_all(&folder).unwrap();
    let source = url(&folder.join("main.ex"));
    let library_path = folder.join("number tools.e");
    let library = url(&library_path);
    std::fs::write(
        &library_path,
        concat!(
            "namespace numbers\n",
            "public function scaled(sequence values, integer factor = 2)\n",
            "    return values * factor\n",
            "end function\n",
            "procedure internal()\nend procedure\n"
        ),
    )
    .unwrap();
    let text_document = json!({"uri": source});
    let at = |line: u32, character: u32| json!({"textDocument": text_document, "position": {"line": line, "character": character}});
    let messages = exchange(vec![
        request(1, "initialize", json!({"rootUri": url(&folder)})),
        notify("initialized", json!({})),
        notify(
            "textDocument/didOpen",
            json!({"textDocument": {
                "uri": source, "languageId": "euphoria", "version": 1,
                "text": concat!(
                    "include \"number tools.e\" as n\n",
                    "function demo(integer visible)\n",
                    "    integer local_var = 1\n",
                    "    ? \"🌊\" & n:scaled({1, 2}, visible)\n",
                    "    return local_var\n",
                    "end function\n",
                    "n:\n",
                    "loc\n"
                )
            }}),
        ),
        request(2, "textDocument/definition", at(3, 18)),
        request(3, "textDocument/signatureHelp", at(3, 29)),
        request(4, "textDocument/completion", at(6, 2)),
        request(5, "textDocument/completion", at(7, 3)),
        request(
            6,
            "textDocument/documentSymbol",
            json!({"textDocument": text_document}),
        ),
        request(7, "textDocument/hover", at(4, 15)),
        request(8, "textDocument/definition", at(0, 15)),
        notify(
            "textDocument/didChange",
            json!({
                "textDocument": {"uri": source, "version": 2},
                "contentChanges": [{"text": "sequence changed = {1\n"}]
            }),
        ),
        request(
            9,
            "textDocument/documentSymbol",
            json!({"textDocument": text_document}),
        ),
    ]);
    assert_eq!(
        result(&messages, 1)["capabilities"]["positionEncoding"],
        "utf-16"
    );
    assert_eq!(result(&messages, 2)[0]["uri"], library);
    assert_eq!(result(&messages, 2)[0]["range"]["start"]["line"], 1);
    assert_eq!(result(&messages, 3)["signatures"][0]["activeParameter"], 1);
    assert_eq!(
        result(&messages, 3)["signatures"][0]["parameters"][1]["label"],
        "integer factor = 2"
    );
    let qualified = result(&messages, 4)["items"].as_array().unwrap();
    assert!(qualified.iter().any(|item| item["label"] == "scaled"));
    assert!(!qualified.iter().any(|item| item["label"] == "internal"));
    assert!(result(&messages, 5)["items"].as_array().unwrap().is_empty());
    assert_eq!(result(&messages, 6)[0]["name"], "demo");
    assert_eq!(
        result(&messages, 7)["contents"]["value"],
        "integer local_var"
    );
    assert_eq!(result(&messages, 8)["uri"], library);
    assert_eq!(result(&messages, 9)[0]["name"], "changed");
    assert!(
        messages
            .iter()
            .any(|message| message["params"]["version"] == 2
                && message["params"]["diagnostics"][0]["severity"] == 1)
    );
}

#[test]
fn resolves_symbols_and_suggests_includes_from_an_installed_euphoria() {
    let Some(installation) = std::env::var_os("EUPHORIA_LSP_TEST_DIR") else {
        return;
    };
    let folder = Path::new(&installation);
    let demo = folder.join("demo/ascii.ex");
    let source = url(&demo);
    let sample = std::fs::read_to_string(&demo).unwrap();
    let line = sample
        .lines()
        .position(|line| line.starts_with("text_rows("))
        .unwrap();
    let edit_uri = url(&Path::new(env!("CARGO_MANIFEST_DIR")).join("new.ex"));
    let messages = exchange(vec![
        request(
            1,
            "initialize",
            json!({"initializationOptions": {"euphoriaDir": folder}}),
        ),
        notify(
            "textDocument/didOpen",
            json!({"textDocument": {"uri": source, "version": 1, "text": sample}}),
        ),
        request(
            2,
            "textDocument/definition",
            json!({
                "textDocument": {"uri": source}, "position": {"line": line, "character": 4}
            }),
        ),
        notify(
            "textDocument/didOpen",
            json!({"textDocument": {"uri": edit_uri, "version": 1, "text": "text_ro"}}),
        ),
        request(
            3,
            "textDocument/completion",
            json!({
                "textDocument": {"uri": edit_uri}, "position": {"line": 0, "character": 7}
            }),
        ),
    ]);
    assert!(
        result(&messages, 2)[0]["uri"]
            .as_str()
            .unwrap()
            .ends_with("/console.e")
    );
    let item = result(&messages, 3)["items"]
        .as_array()
        .unwrap()
        .iter()
        .find(|item| item["label"] == "text_rows")
        .unwrap();
    assert_eq!(
        item["textEdit"]["newText"],
        "include std/console.e\ntext_rows"
    );
}
