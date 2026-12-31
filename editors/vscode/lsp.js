const vscode = require("vscode");
const { spawn } = require("child_process");
const { existsSync } = require("fs");
const path = require("path");
const { LanguageStatus } = require("./status");

const selector = ["file", "untitled"].map(scheme => ({ scheme, language: "euphoria" }));
const accepts = document => vscode.languages.match(selector, document) > 0;
const toRange = range => new vscode.Range(
    range.start.line, range.start.character, range.end.line, range.end.character
);
const documentId = document => ({ uri: document.uri.toString() });
// The bound server needs about 4 s to load on an idle machine and much more
// while VS Code itself is starting, so 10 s failed intermittently.
const INITIALIZE_TIMEOUT_MS = 30000;

class Server {
    constructor(executable, args, diagnostics, output, onFailure) {
        this.child = spawn(executable, args, { windowsHide: true, cwd: __dirname });
        this.closed = new Promise(resolve => this.child.once("close", resolve));
        this.onFailure = onFailure;
        this.nextId = 0;
        this.pending = new Map();
        this.input = Buffer.alloc(0);
        this.documentVersions = new Map();
        this.diagnostics = diagnostics;
        this.child.stdout.on("data", chunk => this.receive(chunk));
        this.child.stderr.on("data", chunk => output.append(chunk.toString()));
        this.child.on("error", error => this.fail(error));
        this.child.on("exit", code => this.fail(new Error("Euphoria LSP exited (" + code + ")")));
        this.child.stdin.on("error", error => this.fail(error));
    }

    fail(error) {
        if (this.error) return;
        this.error = error;
        for (const pending of this.pending.values()) pending.reject(error);
        this.pending.clear();
        if (!this.stopping) {
            this.kill();
            this.onFailure(error);
        }
    }

    send(message) {
        if (this.error) return;
        const body = Buffer.from(JSON.stringify({ jsonrpc: "2.0", ...message }));
        this.child.stdin.write(Buffer.concat([
            Buffer.from("Content-Length: " + body.length + "\r\n\r\n"), body
        ]));
    }

    request(method, params) {
        if (this.error) return Promise.reject(this.error);
        const id = ++this.nextId;
        return new Promise((resolve, reject) => {
            this.pending.set(id, { resolve, reject });
            this.send({ id, method, params });
        });
    }

    receive(chunk) {
        if (this.error) return;
        this.input = Buffer.concat([this.input, chunk]);
        for (;;) {
            const split = this.input.indexOf("\r\n\r\n");
            if (split < 0) return;
            const match = /^Content-Length: (\d+)$/im.exec(this.input.toString("ascii", 0, split));
            if (!match) {
                this.fail(new Error("Invalid Euphoria LSP message"));
                return;
            }
            const start = split + 4;
            const end = start + Number(match[1]);
            if (end > this.input.length) return;
            try {
                this.dispatch(JSON.parse(this.input.toString("utf8", start, end)));
            } catch (error) {
                this.fail(error);
                return;
            }
            this.input = this.input.subarray(end);
        }
    }

    dispatch(message) {
        if (message.method === "textDocument/publishDiagnostics") {
            if (this.stopping) return;
            const { uri, version, diagnostics } = message.params;
            const current = this.documentVersions.get(uri);
            if (current === undefined || (version !== undefined && version < current)) return;
            this.diagnostics.set(vscode.Uri.parse(uri), diagnostics.map(item => {
                const diagnostic = new vscode.Diagnostic(toRange(item.range), item.message, (item.severity || 1) - 1);
                diagnostic.source = item.source;
                if (item.code !== undefined) diagnostic.code = item.code;
                return diagnostic;
            }));
        } else if (this.pending.has(message.id)) {
            const pending = this.pending.get(message.id);
            this.pending.delete(message.id);
            if (message.error) pending.reject(new Error(message.error.message));
            else pending.resolve(message.result);
        }
    }

    open(document) {
        if (!accepts(document)) return;
        const uri = document.uri.toString();
        this.documentVersions.set(uri, document.version);
        this.send({ method: "textDocument/didOpen", params: {
            textDocument: { uri, languageId: "euphoria", version: document.version, text: document.getText() }
        } });
    }

    change(document) {
        if (!accepts(document)) return;
        const uri = document.uri.toString();
        this.documentVersions.set(uri, document.version);
        this.send({ method: "textDocument/didChange", params: {
            textDocument: { uri, version: document.version },
            contentChanges: [{ text: document.getText() }]
        } });
    }

    close(document) {
        if (!this.documentVersions.delete(document.uri.toString())) return;
        this.diagnostics.delete(document.uri);
        this.send({ method: "textDocument/didClose", params: { textDocument: documentId(document) } });
    }

    kill() {
        if (this.child.pid && this.child.exitCode === null && !this.child.killed) {
            this.child.kill("SIGKILL");
        }
    }

    async stop() {
        this.stopping = true;
        // Bound shutdown even if the old server no longer handles requests.
        const timer = setTimeout(() => this.kill(), 1000);
        try {
            if (!this.error) {
                await this.request("shutdown", null);
                this.send({ method: "exit" });
                this.child.stdin.end();
            }
        } catch {
            this.kill();
        } finally {
            await this.closed;
            clearTimeout(timer);
        }
    }
}

const folders = entries => entries.map(folder => ({ uri: folder.uri.toString(), name: folder.name }));
const settings = () => vscode.workspace.getConfiguration("euphoriaLsp");
const options = () => ({
    euphoriaDir: settings().get("euphoriaDir"),
    includePaths: settings().get("includePaths"),
    nativeSyntaxCheck: settings().get("nativeSyntaxCheck", true)
});

class LanguageClient {
    constructor(context, registerProviders) {
        this.registerProviders = registerProviders;
        const binary = process.platform === "win32" ? "euphoria-lsp.exe" : "euphoria-lsp";
        this.bundled = context.asAbsolutePath("bin/" + binary);
        this.diagnostics = vscode.languages.createDiagnosticCollection("euphoria");
        this.output = vscode.window.createOutputChannel("Euphoria LSP");
        this.status = new LanguageStatus(vscode, context, accepts, this);
        context.subscriptions.push(
            this.diagnostics, this.output,
            vscode.workspace.onDidOpenTextDocument(document => this.active?.open(document)),
            vscode.workspace.onDidChangeTextDocument(event => {
                if (event.contentChanges.length) this.active?.change(event.document);
            }),
            vscode.workspace.onDidCloseTextDocument(document => this.active?.close(document)),
            vscode.workspace.onDidSaveTextDocument(document => {
                if (accepts(document)) this.active?.send({
                    method: "textDocument/didSave", params: { textDocument: documentId(document) }
                });
            }),
            vscode.workspace.onDidChangeWorkspaceFolders(event => this.active?.send({
                method: "workspace/didChangeWorkspaceFolders",
                params: { event: { added: folders(event.added), removed: folders(event.removed) } }
            })),
            vscode.workspace.onDidChangeConfiguration(event => {
                if (event.affectsConfiguration("euphoriaLsp")) this.active?.send({
                    method: "workspace/didChangeConfiguration", params: { settings: { euphoriaLsp: options() } }
                });
            })
        );
    }

    get canUseBundled() {
        return Boolean(settings().get("serverPath")) && existsSync(this.bundled);
    }

    async request(method, params) {
        if (this.transition) await this.transition;
        const server = this.active;
        if (!server) return;
        try {
            const result = await server.request(method, params);
            if (server === this.active) return result;
        } catch (error) {
            if (server === this.active) throw error;
        }
    }

    restart(useBundled = false) {
        if (this.disposed) return Promise.resolve(false);
        // One replacement at a time, even if the command is invoked twice.
        if (!this.transition) {
            this.transition = this.replace(useBundled).finally(() => { this.transition = undefined; });
        }
        return this.transition;
    }

    detach() {
        this.active = undefined;
        this.providers?.dispose();
        this.providers = undefined;
        if (!this.disposed) this.diagnostics.clear();
    }

    failed(error) {
        if (this.disposed) return;
        this.detach();
        this.status.update("stopped");
        this.output.appendLine(error.message);
        const message = this.status.pt
            ? "Euphoria LSP parou. Confira o caminho do servidor ou clique no status para reiniciar."
            : "Euphoria LSP stopped. Check the server path or click its status to restart.";
        const action = this.status.pt ? "Mostrar saída" : "Show output";
        vscode.window.showErrorMessage(message, action).then(choice => {
            if (choice === action && !this.disposed) this.output.show(true);
        });
    }

    async replace(useBundled) {
        if (this.status.state !== "starting") this.status.update("restarting");
        await this.disconnect();
        if (this.disposed) return false;

        const configured = settings().get("serverPath", "");
        if (useBundled) this.bypass = configured;
        if (this.bypass !== configured) this.bypass = undefined;
        const binary = (!this.bypass && configured) || (existsSync(this.bundled) && this.bundled);
        const args = binary ? ["--stdio"] : ["-batch", path.resolve(__dirname, "../../src/server.ex"), "--stdio"];
        let timer;
        try {
            this.output.appendLine("Starting Euphoria LSP: " + (binary || "eui"));
            const server = new Server(binary || "eui", args, this.diagnostics, this.output, error => {
                if (server === this.active) this.failed(error);
            });
            this.session = server;
            const started = Date.now();
            timer = setTimeout(() => server.fail(new Error(
                "Euphoria LSP initialization timed out after " + INITIALIZE_TIMEOUT_MS / 1000 + " s"
            )), INITIALIZE_TIMEOUT_MS);
            const result = await server.request("initialize", {
                processId: process.pid,
                locale: vscode.env.language,
                capabilities: { general: { positionEncodings: ["utf-16"] } },
                workspaceFolders: folders(vscode.workspace.workspaceFolders || []),
                initializationOptions: options()
            });
            if (this.disposed || server !== this.session) return false;
            server.send({ method: "initialized", params: {} });
            // Re-read current edits from the editor, including changes made
            // while the previous process was shutting down.
            vscode.workspace.textDocuments.forEach(document => server.open(document));
            this.active = server;
            this.providers = this.registerProviders(this);
            this.status.update("running", result?.serverInfo?.version);
            this.output.appendLine("Euphoria LSP ready (PID " + server.child.pid + ", " + (Date.now() - started) + " ms)");
            return true;
        } catch (error) {
            this.failed(error);
            await this.disconnect();
            return false;
        } finally {
            clearTimeout(timer);
        }
    }

    async disconnect() {
        const previous = this.session;
        this.session = undefined;
        if (previous) {
            this.detach();
            await previous.stop();
        }
    }

    async stop() {
        this.disposed = true;
        await this.disconnect();
        await this.transition;
    }
}

module.exports = { LanguageClient, selector, toRange, documentId };
