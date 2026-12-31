mod language;
#[cfg(windows)]
mod screenshot;
mod workspace;

use serde_json::{Value, json};
use std::io::{self, BufRead, Write};
use workspace::Workspace;

fn read_message(reader: &mut impl BufRead) -> io::Result<Option<Value>> {
    let mut length = None;
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line)? == 0 {
            return Ok(None);
        }
        if line.trim().is_empty() {
            break;
        }
        if let Some((name, value)) = line.split_once(':')
            && name.eq_ignore_ascii_case("Content-Length")
        {
            length = value.trim().parse::<usize>().ok();
        }
    }
    let length = length
        .filter(|length| (1..=32 * 1024 * 1024).contains(length))
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "invalid Content-Length"))?;
    let mut body = vec![0; length];
    reader.read_exact(&mut body)?;
    Ok(Some(serde_json::from_slice(&body)?))
}

fn send(writer: &mut impl Write, message: Value) -> io::Result<()> {
    let body = serde_json::to_vec(&message)?;
    write!(writer, "Content-Length: {}\r\n\r\n", body.len())?;
    writer.write_all(&body)?;
    writer.flush()
}

fn serve(reader: &mut impl BufRead, writer: &mut impl Write) -> io::Result<bool> {
    let mut workspace = Workspace::default();
    let mut initialized = false;
    let mut shutdown = false;
    while let Some(message) = read_message(reader)? {
        let Some(method) = message["method"].as_str() else {
            continue;
        };
        let params = &message["params"];
        if method == "exit" {
            return Ok(shutdown);
        }
        if let Some(id) = message.get("id") {
            let response = match method {
                _ if shutdown => Err((-32600, "Server has shut down")),
                "initialize" if !initialized => {
                    initialized = true;
                    workspace.configure(params);
                    Ok(json!({
                        "serverInfo": {"name": "Euphoria LSP", "version": env!("CARGO_PKG_VERSION")},
                        "capabilities": {
                            "positionEncoding": "utf-16",
                            "textDocumentSync": {"openClose": true, "change": 1, "save": true},
                            "completionProvider": {"triggerCharacters": [":"]},
                            "definitionProvider": true,
                            "hoverProvider": true,
                            "documentSymbolProvider": true,
                            "signatureHelpProvider": {"triggerCharacters": ["(", ","], "retriggerCharacters": [","]},
                            "semanticTokensProvider": {
                                "legend": {"tokenTypes": language::HIGHLIGHT_TYPES, "tokenModifiers": []},
                                "full": true
                            },
                            "workspace": {"workspaceFolders": {"supported": true, "changeNotifications": true}}
                        }
                    }))
                }
                _ if !initialized => Err((-32002, "Server not initialized")),
                "shutdown" => {
                    shutdown = true;
                    Ok(Value::Null)
                }
                "textDocument/completion"
                | "textDocument/definition"
                | "textDocument/hover"
                | "textDocument/documentSymbol"
                | "textDocument/semanticTokens/full"
                | "textDocument/signatureHelp" => Ok(workspace.query(method, params)),
                _ => Err((-32601, "Method not found")),
            };
            let envelope = match response {
                Ok(result) => json!({"jsonrpc": "2.0", "id": id, "result": result}),
                Err((code, message)) => {
                    json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}})
                }
            };
            send(writer, envelope)?;
        } else if initialized && !shutdown {
            for params in workspace.notify(method, params) {
                send(
                    writer,
                    json!({
                        "jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": params
                    }),
                )?;
            }
        }
    }
    Ok(true)
}

fn main() -> std::process::ExitCode {
    let mut args = std::env::args_os().skip(1);
    let option = args.next();
    match option.as_ref().and_then(|arg| arg.to_str()) {
        Some("--version") => {
            println!("euphoria-lsp {}", env!("CARGO_PKG_VERSION"));
            return std::process::ExitCode::SUCCESS;
        }
        Some("--help") => {
            println!(
                "Euphoria LSP\n\nUse euphoria-lsp --stdio to connect an editor.\nUse euphoria-lsp --screenshot <file.png> to capture a preview on Windows."
            );
            return std::process::ExitCode::SUCCESS;
        }
        Some("--screenshot") => {
            let Some(file) = args.next().filter(|_| args.next().is_none()) else {
                eprintln!("Usage: euphoria-lsp --screenshot <file.png>");
                return std::process::ExitCode::FAILURE;
            };
            #[cfg(windows)]
            let result = screenshot::capture(std::path::Path::new(&file));
            #[cfg(not(windows))]
            let result: io::Result<()> = Err(io::Error::new(
                io::ErrorKind::Unsupported,
                "The screenshot preview is available on Windows.",
            ));
            return match result {
                Ok(()) => std::process::ExitCode::SUCCESS,
                Err(error) => {
                    eprintln!("Euphoria LSP: {error}");
                    std::process::ExitCode::FAILURE
                }
            };
        }
        None if option.is_none() => {}
        Some("--stdio") => {}
        Some(flag) => {
            eprintln!("Unsupported option: {flag}");
            return std::process::ExitCode::FAILURE;
        }
        None => {
            eprintln!("Invalid argument");
            return std::process::ExitCode::FAILURE;
        }
    }
    match serve(&mut io::stdin().lock(), &mut io::stdout().lock()) {
        Ok(true) => std::process::ExitCode::SUCCESS,
        Ok(false) => std::process::ExitCode::FAILURE,
        Err(error) => {
            eprintln!("Euphoria LSP: {error}");
            std::process::ExitCode::FAILURE
        }
    }
}
