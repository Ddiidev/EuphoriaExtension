use crate::language::{self, Analysis, BUILTINS, KEYWORDS, Kind, Symbol, Visibility};
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::SystemTime;
use url::Url;

struct Document {
    uri: String,
    text: String,
    analysis: Analysis,
    version: Option<i64>,
}

impl Document {
    fn new(uri: String, text: String, version: Option<i64>) -> Self {
        Self {
            analysis: Analysis::parse(&text),
            uri,
            text,
            version,
        }
    }
}

struct DiskFile {
    stamp: (Option<SystemTime>, u64),
    document: Document,
}

#[derive(Default)]
pub struct Workspace {
    open: HashMap<PathBuf, Document>,
    disk: HashMap<PathBuf, DiskFile>,
    roots: Vec<PathBuf>,
    include_paths: Vec<PathBuf>,
    standard_library: Option<PathBuf>,
}

#[derive(Clone, Copy, Eq, Hash, PartialEq)]
enum Access {
    Direct,
    Reexport,
    GlobalOnly,
}

fn file_path(uri: &str) -> Option<PathBuf> {
    Some(normalize(Url::parse(uri).ok()?.to_file_path().ok()?))
}

fn normalize(path: PathBuf) -> PathBuf {
    fs::canonicalize(&path).unwrap_or(path)
}

fn file_uri(path: &Path) -> Option<String> {
    Some(Url::from_file_path(path).ok()?.into())
}

fn configured_library(options: &Value) -> Option<PathBuf> {
    if let Some(path) = options["euphoriaDir"]
        .as_str()
        .filter(|path| !path.is_empty())
    {
        return Some(PathBuf::from(path).join("include"));
    }
    if let Some(dir) = std::env::var_os("EUDIR") {
        let include = PathBuf::from(dir).join("include");
        if include.is_dir() {
            return Some(include);
        }
    }
    std::env::var_os("PATH").and_then(|paths| {
        std::env::split_paths(&paths).find_map(|bin| {
            let executable = if cfg!(windows) { "eui.exe" } else { "eui" };
            if !bin.join(executable).is_file() {
                return None;
            }
            let include = bin.parent()?.join("include");
            include.is_dir().then_some(include)
        })
    })
}

fn config_paths(config: &Path) -> Vec<PathBuf> {
    let Ok(text) = fs::read_to_string(config) else {
        return Vec::new();
    };
    text.lines()
        .map(str::trim)
        .filter_map(|line| {
            line.strip_prefix("-i")
                .or_else(|| line.strip_prefix("-I"))
                .and_then(|line| {
                    line.starts_with(char::is_whitespace)
                        .then(|| line.trim().trim_matches('"'))
                })
        })
        .filter(|path| !path.is_empty())
        .map(|path| config.parent().unwrap_or(Path::new(".")).join(path))
        .collect()
}

impl Workspace {
    pub fn configure(&mut self, params: &Value) {
        if let Some(folders) = params["workspaceFolders"].as_array() {
            self.roots = folders
                .iter()
                .filter_map(|folder| file_path(folder["uri"].as_str()?))
                .collect();
        }
        if self.roots.is_empty()
            && let Some(root) = params["rootUri"].as_str().and_then(file_path)
        {
            self.roots.push(root);
        }
        let options = &params["initializationOptions"];
        self.configure_paths(options);
    }

    fn configure_paths(&mut self, options: &Value) {
        self.include_paths = options["includePaths"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .filter(|path| !path.is_empty())
            .map(PathBuf::from)
            .collect();
        self.standard_library = configured_library(options);
    }

    fn load(&mut self, path: &Path) -> Option<&Document> {
        if let Some(document) = self.open.get(path) {
            return Some(document);
        }
        let metadata = fs::metadata(path).ok()?;
        if !metadata.is_file() || metadata.len() > 8 * 1024 * 1024 {
            return None;
        }
        let stamp = (metadata.modified().ok(), metadata.len());
        if self.disk.get(path).is_none_or(|file| file.stamp != stamp) {
            let bytes = fs::read(path).ok()?;
            let text = String::from_utf8_lossy(&bytes).into_owned();
            let document = Document::new(file_uri(path)?, text, None);
            self.disk
                .insert(path.to_path_buf(), DiskFile { stamp, document });
        }
        self.disk.get(path).map(|file| &file.document)
    }

    fn resolve_include(&self, from: &Path, name: &str) -> Option<PathBuf> {
        let name = PathBuf::from(name.replace('\\', "/"));
        let directory = from.parent()?;
        let mut search = vec![directory.to_path_buf()];
        let root = self
            .roots
            .iter()
            .filter(|root| from.starts_with(root))
            .max_by_key(|root| root.components().count());
        if let Some(root) = root {
            search.push(root.clone());
        }
        search.extend(config_paths(&directory.join("eu.cfg")));
        if let Some(root) = root.filter(|root| root.as_path() != directory) {
            search.extend(config_paths(&root.join("eu.cfg")));
        }
        search.extend(
            self.include_paths
                .iter()
                .map(|path| root.map_or(directory, PathBuf::as_path).join(path)),
        );
        if let Some(paths) = std::env::var_os("EUINC") {
            search.extend(std::env::split_paths(&paths));
        }
        if let Some(library) = &self.standard_library {
            search.push(library.clone());
        }
        search.into_iter().find_map(|directory| {
            let candidate = normalize(directory.join(&name));
            (self.open.contains_key(&candidate) || candidate.is_file()).then_some(candidate)
        })
    }

    pub fn notify(&mut self, method: &str, params: &Value) -> Vec<Value> {
        if method == "workspace/didChangeConfiguration" {
            if let Some(options) = params["settings"].get("euphoriaLsp") {
                self.configure_paths(options);
            }
            return Vec::new();
        }
        if method == "workspace/didChangeWorkspaceFolders" {
            if let Some(folders) = params["event"]["removed"].as_array() {
                for folder in folders {
                    if let Some(root) = folder["uri"].as_str().and_then(file_path) {
                        self.roots.retain(|existing| existing != &root);
                    }
                }
            }
            if let Some(folders) = params["event"]["added"].as_array() {
                self.roots.extend(
                    folders
                        .iter()
                        .filter_map(|folder| file_path(folder["uri"].as_str()?)),
                );
            }
            return Vec::new();
        }
        let info = &params["textDocument"];
        let Some(uri) = info["uri"].as_str() else {
            return Vec::new();
        };
        let Some(path) = file_path(uri) else {
            return Vec::new();
        };
        let version = info["version"].as_i64();
        let text = match method {
            "textDocument/didOpen" => info["text"].as_str(),
            "textDocument/didChange" => params["contentChanges"]
                .as_array()
                .and_then(|changes| changes.last())
                .filter(|change| change.get("range").is_none())
                .and_then(|change| change["text"].as_str()),
            "textDocument/didClose" => {
                self.open.remove(&path);
                return vec![json!({"uri": uri, "diagnostics": []})];
            }
            "textDocument/didSave" => return self.diagnostics(&path).into_iter().collect(),
            _ => return Vec::new(),
        };
        let Some(text) = text else { return Vec::new() };
        self.open.insert(
            path.clone(),
            Document::new(uri.into(), text.into(), version),
        );
        self.diagnostics(&path).into_iter().collect()
    }

    fn diagnostics(&self, path: &Path) -> Option<Value> {
        let document = self.open.get(path)?;
        let mut diagnostics: Vec<Value> = document
            .analysis
            .problems
            .iter()
            .map(|problem| {
                json!({
                    "range": language::range(&document.text, problem.span.clone()),
                    "severity": 1, "source": "Euphoria LSP", "message": problem.message
                })
            })
            .collect();
        if self.standard_library.is_some() || !self.include_paths.is_empty() {
            diagnostics.extend(
                document
                    .analysis
                    .includes
                    .iter()
                    .filter(|include| self.resolve_include(path, &include.name).is_none())
                    .map(|include| {
                        json!({
                            "range": language::range(&document.text, include.span.clone()),
                            "severity": 2, "source": "Euphoria LSP",
                            "message": format!("Include not found: {}", include.name)
                        })
                    }),
            );
        }
        let mut result = json!({"uri": document.uri, "diagnostics": diagnostics});
        if let Some(version) = document.version {
            result["version"] = json!(version);
        }
        Some(result)
    }

    fn included_files(
        &mut self,
        source: &Path,
        qualifier: Option<&str>,
        indirect: bool,
    ) -> Vec<(PathBuf, Access)> {
        let Some(document) = self.load(source) else {
            return Vec::new();
        };
        let imports: Vec<_> = document
            .analysis
            .includes
            .iter()
            .map(|include| (include.name.clone(), include.alias.clone()))
            .collect();
        let mut pending = Vec::new();
        for (name, alias) in imports {
            let Some(path) = self.resolve_include(source, &name) else {
                continue;
            };
            if let Some(qualifier) = qualifier {
                let matches_alias = alias.as_deref() == Some(qualifier);
                let matches_namespace = self
                    .load(&path)
                    .and_then(|doc| doc.analysis.namespace.as_deref())
                    == Some(qualifier);
                if !matches_alias && !matches_namespace {
                    continue;
                }
            }
            pending.push((path, Access::Direct));
        }
        let mut visited = HashSet::new();
        let mut found = Vec::new();
        let mut index = 0;
        while let Some((path, access)) = pending.get(index).cloned() {
            index += 1;
            if path == source || !visited.insert((path.clone(), access)) {
                continue;
            }
            if let Some(document) = self.load(&path) {
                let dependencies: Vec<_> = document
                    .analysis
                    .includes
                    .iter()
                    .map(|include| (include.name.clone(), include.public))
                    .collect();
                for (name, public) in dependencies {
                    let next_access = if public && access != Access::GlobalOnly {
                        Access::Reexport
                    } else if indirect && qualifier.is_none() {
                        Access::GlobalOnly
                    } else {
                        continue;
                    };
                    if let Some(include) = self.resolve_include(&path, &name) {
                        pending.push((include, next_access));
                    }
                }
                found.push((path, access));
            }
        }
        found
    }

    fn candidates(
        &mut self,
        source: &Path,
        cursor: usize,
        qualifier: Option<&str>,
    ) -> Vec<(PathBuf, Symbol)> {
        let Some(document) = self.load(source) else {
            return Vec::new();
        };
        let same_file = qualifier.is_none() || document.analysis.namespace.as_deref() == qualifier;
        let indirect = document.analysis.indirect(cursor);
        let mut result = Vec::new();
        if same_file {
            result.extend(
                document
                    .analysis
                    .symbols
                    .iter()
                    .filter(|symbol| {
                        symbol.selection.start <= cursor
                            && symbol
                                .local
                                .as_ref()
                                .is_some_and(|scope| scope.contains(&cursor))
                    })
                    .map(|symbol| (source.to_path_buf(), symbol.clone())),
            );
            result.extend(
                document
                    .analysis
                    .symbols
                    .iter()
                    .filter(|symbol| symbol.local.is_none())
                    .map(|symbol| (source.to_path_buf(), symbol.clone())),
            );
        }
        let mut seen = HashSet::new();
        for (path, access) in self.included_files(source, qualifier, indirect) {
            let Some(document) = self.load(&path) else {
                continue;
            };
            for symbol in &document.analysis.symbols {
                let visible = match symbol.visibility {
                    Visibility::Global => true,
                    Visibility::Public => access != Access::GlobalOnly,
                    Visibility::Export => access == Access::Direct,
                    Visibility::Private => false,
                };
                if visible
                    && symbol.local.is_none()
                    && seen.insert((path.clone(), symbol.selection.start))
                {
                    result.push((path.clone(), symbol.clone()));
                }
            }
        }
        result
    }

    pub fn query(&mut self, method: &str, params: &Value) -> Value {
        let Some(uri) = params["textDocument"]["uri"].as_str() else {
            return Value::Null;
        };
        let Some(path) = file_path(uri) else {
            return Value::Null;
        };
        let Some(document) = self.load(&path) else {
            return Value::Null;
        };
        if method == "textDocument/semanticTokens/full" {
            return json!({"data": document.analysis.semantic_tokens(&document.text)});
        }
        if method == "textDocument/documentSymbol" {
            return json!(document.analysis.symbols.iter().filter(|symbol| symbol.local.is_none()).map(|symbol| {
                json!({
                    "name": symbol.name, "kind": symbol.kind.document_kind(), "detail": symbol.signature,
                    "range": language::range(&document.text, symbol.span.clone()),
                    "selectionRange": language::range(&document.text, symbol.selection.clone())
                })
            }).collect::<Vec<_>>());
        }
        let line = params["position"]["line"].as_u64();
        let character = params["position"]["character"].as_u64();
        let Some(cursor) = line.zip(character).and_then(|(line, character)| {
            language::offset(&document.text, line as usize, character as usize)
        }) else {
            return Value::Null;
        };
        let completion = method == "textDocument/completion";
        let signature = method == "textDocument/signatureHelp";
        if method == "textDocument/definition"
            && let Some(include) = document
                .analysis
                .includes
                .iter()
                .find(|include| include.span.contains(&cursor))
        {
            let name = include.name.clone();
            return self
                .resolve_include(&path, &name)
                .and_then(|target| file_uri(&target))
                .map_or(
                    Value::Null,
                    |target| json!({"uri": target, "range": language::range("", 0..0)}),
                );
        }
        let lookup = if signature {
            document.analysis.call_at(&document.text, cursor)
        } else {
            document
                .analysis
                .name_at(&document.text, cursor, completion)
                .map(|(qualifier, name)| (qualifier, name, 0))
        };
        let Some((qualifier, name, argument)) = lookup else {
            return Value::Null;
        };
        let qualifier = qualifier.map(str::to_owned);
        let name = name.to_owned();
        let word_end = document.analysis.word_end(cursor);
        let imports: Vec<_> = document
            .analysis
            .includes
            .iter()
            .map(|include| (include.name.clone(), include.alias.clone()))
            .collect();
        let candidates = self.candidates(&path, cursor, qualifier.as_deref());
        if completion {
            let mut offered = HashSet::new();
            let mut items: Vec<_> = candidates.iter().filter(|(_, symbol)| {
                symbol.name.starts_with(&name) && offered.insert(symbol.name.clone())
            }).map(|(_, symbol)| json!({
                "label": symbol.name, "kind": symbol.kind.completion_kind(), "detail": symbol.signature
            })).collect();
            if qualifier.is_none() {
                for (words, kind) in [(KEYWORDS, 14), (BUILTINS, 3)] {
                    items.extend(
                        words
                            .split_whitespace()
                            .filter(|word| {
                                word.starts_with(&name) && offered.insert((*word).into())
                            })
                            .map(|word| json!({"label": word, "kind": kind})),
                    );
                }
                for (include, alias) in imports {
                    let namespace = alias.or_else(|| {
                        let target = self.resolve_include(&path, &include)?;
                        self.load(&target)?.analysis.namespace.clone()
                    });
                    if let Some(namespace) = namespace
                        && namespace.starts_with(&name)
                        && offered.insert(format!("{namespace}:"))
                    {
                        items.push(
                            json!({"label": format!("{namespace}:"), "kind": 9, "detail": include}),
                        );
                    }
                }
            }
            if !name.is_empty() {
                items.extend(self.library_suggestions(
                    &path,
                    &name,
                    qualifier.as_deref(),
                    cursor - name.len(),
                    word_end,
                    &mut offered,
                ));
            }
            return json!({"isIncomplete": name.is_empty(), "items": items});
        }
        let matches: Vec<_> = candidates
            .iter()
            .filter(|(_, symbol)| symbol.name == name)
            .collect();
        let matches = preferred(matches, &path);
        match method {
            "textDocument/definition" => {
                let locations = matches.iter().filter_map(|(target, symbol)| {
                    let document = self.load(target)?;
                    Some(json!({"uri": document.uri, "range": language::range(&document.text, symbol.selection.clone())}))
                }).collect::<Vec<_>>();
                json!(locations)
            }
            "textDocument/hover" => matches.first().map_or_else(
                || if qualifier.is_none() && BUILTINS.split_whitespace().any(|word| word == name) {
                    json!({"contents": {"kind": "plaintext", "value": format!("{name} — Euphoria built-in")}})
                } else { Value::Null },
                |(_, symbol)| json!({"contents": {"kind": "plaintext", "value": symbol.signature}}),
            ),
            "textDocument/signatureHelp" => {
                let signatures: Vec<_> = matches.iter().filter(|(_, symbol)| {
                    matches!(symbol.kind, Kind::Function | Kind::Procedure | Kind::Type)
                }).map(|(_, symbol)| json!({
                    "label": symbol.signature,
                    "parameters": symbol.parameters.iter().map(|parameter| json!({"label": parameter})).collect::<Vec<_>>(),
                    "activeParameter": (argument < symbol.parameters.len() as u32).then_some(argument)
                })).collect();
                if signatures.is_empty() { Value::Null }
                else { json!({"signatures": signatures, "activeSignature": 0}) }
            }
            _ => Value::Null,
        }
    }

    fn library_suggestions(
        &mut self,
        from: &Path,
        prefix: &str,
        qualifier: Option<&str>,
        word_start: usize,
        word_end: usize,
        seen: &mut HashSet<String>,
    ) -> Vec<Value> {
        let Some(root) = self.standard_library.clone() else {
            return Vec::new();
        };
        let Some(document) = self.load(from) else {
            return Vec::new();
        };
        let already_included: HashSet<_> = document
            .analysis
            .includes
            .iter()
            .map(|include| include.name.replace('\\', "/"))
            .collect();
        let insertion = document
            .analysis
            .symbols
            .iter()
            .find(|symbol| symbol.kind == Kind::Namespace)
            .map_or(0, |symbol| {
                document.text[symbol.span.end..]
                    .find('\n')
                    .map_or(document.text.len(), |next| symbol.span.end + next + 1)
            });
        let newline = if document.text.contains("\r\n") {
            "\r\n"
        } else {
            "\n"
        };
        let leading_break = insertion != 0 && !document.text[..insertion].ends_with('\n');
        let insert_range = language::range(&document.text, insertion..insertion);
        let word_range = language::range(&document.text, word_start..word_end);
        let mut results = Vec::new();
        let mut directories = vec![root.clone(), root.join("std")];
        while let Some(directory) = directories.pop() {
            let Ok(entries) = fs::read_dir(directory) else {
                continue;
            };
            let mut entries: Vec<_> = entries.flatten().collect();
            entries.sort_by_key(|entry| entry.file_name());
            for entry in entries {
                let Ok(kind) = entry.file_type() else {
                    continue;
                };
                let path = entry.path();
                if kind.is_dir() {
                    if path != root.join("std") {
                        directories.push(path);
                    }
                    continue;
                }
                if !kind.is_file()
                    || path
                        .extension()
                        .is_none_or(|ext| !ext.eq_ignore_ascii_case("e"))
                {
                    continue;
                }
                let Ok(relative) = path.strip_prefix(&root) else {
                    continue;
                };
                let include = relative.to_string_lossy().replace('\\', "/");
                if already_included.contains(&include) {
                    continue;
                }
                let path = normalize(path);
                let Some(library) = self.load(&path) else {
                    continue;
                };
                if qualifier.is_some_and(|name| library.analysis.namespace.as_deref() != Some(name))
                {
                    continue;
                }
                for symbol in &library.analysis.symbols {
                    if symbol.local.is_some()
                        || symbol.visibility == Visibility::Private
                        || !symbol.name.starts_with(prefix)
                        || !seen.insert(symbol.name.clone())
                    {
                        continue;
                    }
                    let leading = if leading_break { newline } else { "" };
                    let import = format!("{leading}include {include}{newline}");
                    let mut item = json!({
                        "label": symbol.name, "kind": symbol.kind.completion_kind(),
                        "detail": format!("{} · {}", symbol.signature, include),
                        "sortText": format!("~{}", symbol.name),
                    });
                    if insertion == word_start {
                        item["filterText"] = json!(symbol.name);
                        item["textEdit"] = json!({"range": word_range, "newText": format!("{import}{}", symbol.name)});
                    } else {
                        item["additionalTextEdits"] =
                            json!([{"range": insert_range, "newText": import}]);
                    }
                    results.push(item);
                }
            }
        }
        results
    }
}

fn preferred<'a>(matches: Vec<&'a (PathBuf, Symbol)>, source: &Path) -> Vec<&'a (PathBuf, Symbol)> {
    if let Some(local) = matches
        .iter()
        .find(|(path, symbol)| path == source && symbol.local.is_some())
    {
        return vec![*local];
    }
    if let Some(current) = matches.iter().find(|(path, _)| path == source) {
        return vec![*current];
    }
    matches
}
