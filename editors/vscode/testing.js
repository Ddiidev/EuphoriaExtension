const vscode = require("vscode");
const path = require("path");
const {toRange} = require("./lsp");
const {createRunner} = require("./testRunner");

const pattern = "**/{t_*,test_*,*_test,*_tests}.{e,ex,exw,exu,eu,ew}";
const ignored = "**/{.git,node_modules,vendor,dist,build,target}/**";
const local = uri => uri.scheme === "file" && !/^t_c_/i.test(path.basename(uri.fsPath));
const items = collection => {
    const list = [];
    collection.forEach(item => list.push(item));
    return list;
};
const portuguese = vscode.env.language.toLowerCase().startsWith("pt");
const message = (en, pt) => portuguese ? pt : en;

// Repeated names (including tests inside loops) are separate checks. Keep
// IDs stable across edits and reruns without evaluating label expressions.
function identify(cases) {
    const counts = new Map();
    return cases.map(entry => {
        const n = (counts.get(entry.name) || 0) + 1;
        counts.set(entry.name, n);
        return {...entry, id: JSON.stringify([entry.name, n]), n};
    });
}

function registerTests(context) {
    const binary = process.platform === "win32" ? "euphoria-lsp.exe" : "euphoria-lsp";
    const runner = createRunner(context.asAbsolutePath("bin/" + binary));
    const controller = vscode.tests.createTestController("euphoria.unit", "Euphoria");
    const files = new Map();
    const running = new Set();
    const watcher = vscode.workspace.createFileSystemWatcher(pattern);
    let timer, generation = 0;

    function children(file, cases) {
        const list = cases.map((entry, index) => {
            const child = file.children.get(entry.id) ?? controller.createTestItem(
                entry.id, entry.name || "(unnamed)", file.uri);
            child.sortText = String(index).padStart(8, "0");
            if (entry.range) child.range = toRange(entry.range);
            if (entry.n > 1) child.description = "#" + entry.n;
            return child;
        });
        file.children.replace(list);
        return list;
    }

    function forget(key) {
        files.delete(key);
        controller.items.delete(key);
    }

    async function refresh() {
        const revision = ++generation;
        const candidates = new Map();
        const found = await vscode.workspace.findFiles(pattern, ignored);
        for (const uri of found) {
            if (local(uri)) candidates.set(uri.toString(), {uri});
        }
        // Also support a loose file or a different name when opened.
        for (const document of vscode.workspace.textDocuments) {
            if (document.languageId === "euphoria" && local(document.uri)) {
                candidates.set(document.uri.toString(), {uri:document.uri, text:document.getText()});
            }
        }
        if (revision !== generation) return;
        for (const key of files.keys()) if (!candidates.has(key)) forget(key);
        const pending = [];
        for (const [key, candidate] of candidates) {
            let {uri, text} = candidate;
            if (text === undefined) {
                try { text = Buffer.from(await vscode.workspace.fs.readFile(uri)).toString("utf8"); }
                catch { continue; } // Deleted between the search and the read.
            }
            if (revision !== generation) return;
            if (files.get(key)?.text === text) continue;
            if (!/unittest\.e/i.test(text)) { forget(key); continue; }
            pending.push({uri,key,text});
        }
        for (let offset = 0; offset < pending.length; offset += 32) {
            const batch = pending.slice(offset,offset+32);
            const discovered = await runner.discover(batch.map(c => c.text));
            if (revision !== generation) return;
            batch.forEach(({uri,key,text}, index) => {
                const names = discovered[index];
                if (!names) return forget(key);
                const file = controller.items.get(key) ?? controller.createTestItem(key, path.basename(uri.fsPath), uri);
                const folder = path.dirname(vscode.workspace.asRelativePath(uri));
                file.description = folder === "." ? undefined : folder;
                const known = identify(names);
                if (files.has(key)) controller.invalidateTestResults?.(file);
                files.set(key, {text,known});
                if (!controller.items.get(key)) controller.items.add(file);
                children(file,known);
            });
        }
    }

    function schedule() {
        generation++;
        clearTimeout(timer);
        timer = setTimeout(() => refresh().catch(e => vscode.window.showErrorMessage("Euphoria: " + e.message)), 250);
    }

    async function executeFile(file, run, token, excluded) {
        const doc = vscode.workspace.textDocuments.find(d => d.uri.toString() === file.id);
        const cfg = vscode.workspace.getConfiguration("euphoriaLsp", file.uri);
        const root = vscode.workspace.getWorkspaceFolder(file.uri)?.uri.fsPath;
        if (doc?.isDirty && !await doc.save()) throw new Error(message(
            "Save the test file before running it.", "Salve o arquivo de teste antes de executá-lo."));
        if (token.signal.aborted) return;
        const version = doc?.version;
        const previous = files.get(file.id);
        if (!previous) throw new Error(message("Refresh the test list.", "Atualize a lista de testes."));
        for (const item of items(file.children)) if (!excluded.has(item)) run.started(item);
        const output = text => run.appendOutput(text.replace(/\r?\n/g, "\r\n"), undefined, file);
        output(message("Running the entire file ", "Executando o arquivo completo ") + file.uri.fsPath + "\n");
        const result = await runner.run(file.uri.fsPath, {
            root, euphoriaDir:cfg.get("euphoriaDir"), includePaths:cfg.get("includePaths", [])
        }, token.signal);
        if (token.signal.aborted) return;
        output(result.stdout + result.stderr);
        const state = files.get(file.id);
        if (!state || (doc ? doc.version !== version : previous !== state)) throw new Error(message(
            "File changed during execution. Run again.", "O arquivo mudou durante a execução. Execute novamente."));

        const actual = identify(result.cases);
        const reported = new Set(actual.map(c => c.id));
        const skipped = state.known.filter(c => !reported.has(c.id));
        const checks = children(file, actual.concat(skipped));
        let failed = false;
        checks.forEach((child, index) => {
            if (excluded.has(child)) return;
            const test = actual[index];
            if (!test) { run.skipped(child); return; }
            if (test.status === "passed") { run.passed(child, test.duration); return; }
            failed = true;
            const diff = new vscode.TestMessage(child.label);
            diff.expectedOutput = test.expected;
            diff.actualOutput = test.actual;
            if (child.range) diff.location = new vscode.Location(file.uri, child.range);
            run.failed(child, diff, test.duration);
        });
        if (!result.complete || (result.code && !failed)) {
            const reason = result.error || result.stderr || message(
                "Missing test_report() or incomplete test run.", "Faltou test_report() ou a execução ficou incompleta.");
            throw new Error(reason.trim().slice(0,4096));
        }
        // VS Code aggregates children. Marking a suite passed would count
        // the file as one additional test.
        if (!checks.length) run.skipped(file);
    }

    async function runTests(request, cancellation) {
        const run = controller.createTestRun(request);
        const token = new AbortController();
        const listener = cancellation.onCancellationRequested(() => token.abort());
        const excluded = new Set(request.exclude);
        const selected = new Set((request.include ?? items(controller.items)).map(item => item.parent || item));
        running.add(token);
        try {
            for (const file of selected) {
                if (cancellation.isCancellationRequested || token.signal.aborted) break;
                if (excluded.has(file)) continue;
                try {
                    if (!vscode.workspace.isTrusted) throw new Error("Tests require a trusted workspace.");
                    await executeFile(file, run, token, excluded);
                } catch (error) {
                    if (!token.signal.aborted) {
                        console.error("Euphoria test run:", error);
                        run.errored(file, new vscode.TestMessage(error.message));
                    }
                }
            }
        } finally {
            listener.dispose();
            running.delete(token);
            run.end();
        }
    }

    controller.createRunProfile(message("Run Euphoria test file", "Executar arquivo de testes Euphoria"),
        vscode.TestRunProfileKind.Run, runTests, true);
    controller.resolveHandler = refresh;
    controller.refreshHandler = refresh;
    function onDocument(document) {
        if (document.languageId === "euphoria" && local(document.uri)
            && (files.has(document.uri.toString()) || document.getText().includes("unittest.e"))) schedule();
    }
    context.subscriptions.push(controller, watcher, watcher.onDidCreate(schedule),
        watcher.onDidChange(schedule), watcher.onDidDelete(schedule),
        vscode.workspace.onDidChangeWorkspaceFolders(schedule),
        vscode.workspace.onDidOpenTextDocument(onDocument),
        vscode.workspace.onDidCloseTextDocument(onDocument),
        vscode.workspace.onDidChangeTextDocument(e => { if (e.contentChanges.length) onDocument(e.document); }),
        { dispose() {
            generation++;
            clearTimeout(timer);
            running.forEach(token => token.abort());
        } });
    schedule();
}

module.exports = {registerTests};
