const assert = require("assert").strict;
const vscode = require("vscode");
const path = require("path");
const fs = require("fs");

async function task(command) {
    const completed = new Promise((resolve, reject) => {
        const listener = vscode.tasks.onDidEndTaskProcess(event => {
            if (event.execution.task.definition.type !== "euphoria") return;
            clearTimeout(timeout);
            listener.dispose();
            resolve(event);
        });
        const timeout = setTimeout(() => {
            listener.dispose();
            reject(new Error("Task did not finish: " + command));
        }, 35000);
    });
    await vscode.commands.executeCommand("euphoriaLsp." + command);
    const event = await completed;
    assert.equal(event.exitCode, 0, event.execution.task.name);
    return event.execution.task;
}

async function waitFor(check, label) {
    for (let attempt = 0; attempt < 200; attempt++) {
        const result = check();
        if (result) return result;
        await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw new Error("Timed out waiting for " + label);
}

async function chooseStatus(index) {
    // Use the same Quick Pick that opens when the status item is clicked.
    const pick = vscode.commands.executeCommand("euphoriaLsp.showStatus");
    await new Promise(resolve => setTimeout(resolve, 400));
    for (let i = 0; i < index; i++) {
        await vscode.commands.executeCommand("workbench.action.quickOpenSelectNext");
    }
    await vscode.commands.executeCommand("workbench.action.acceptSelectedQuickOpenItem");
    const timeout = setTimeout(() => vscode.commands.executeCommand("workbench.action.closeQuickOpen"), 5000);
    try { return await pick; } finally { clearTimeout(timeout); }
}

const restart = () => vscode.commands.executeCommand("euphoriaLsp.restart");

async function checkHover(document) {
    const position = document.positionAt(document.getText().indexOf("nums:scaled") + 6);
    const hovers = await vscode.commands.executeCommand("vscode.executeHoverProvider", document.uri, position);
    assert.equal(hovers.length, 1);
    const [text] = hovers[0].contents;
    const signature = text.value.indexOf("function scaled(sequence values, integer factor = 2)");
    assert(signature >= 0);
    const fence = text.value.indexOf("```", signature);
    assert(fence > signature && text.value.indexOf("Multiplica os valores pelo fator") > fence,
        "wrappable plain text below the code block");
    assert(!text.isTrusted && !text.value.includes("[abc](command:example)"), "comments remain plain text");
}

async function checkRestart(document, folder) {
    const include = await vscode.workspace.openTextDocument(path.join(folder, "number tools.e"));
    const drafts = [[document, "draft_main"], [include, "draft_include"]];
    const edit = new vscode.WorkspaceEdit();
    for (const [doc, name] of drafts) {
        edit.insert(doc.uri, new vscode.Position(0, 0), "integer " + name + " = 1\n");
    }
    assert(await vscode.workspace.applyEdit(edit));
    const checkDrafts = async () => {
        for (const [doc, name] of drafts) {
            assert(doc.isDirty);
            assert(!fs.readFileSync(doc.uri.fsPath, "utf8").includes(name));
            const symbols = await vscode.commands.executeCommand("vscode.executeDocumentSymbolProvider", doc.uri);
            assert.equal(symbols.filter(symbol => symbol.name === name).length, 1, name);
        }
        await waitFor(() => vscode.languages.getDiagnostics(document.uri)
            .some(item => item.source === "Euphoria LSP"), "diagnostics after restart");
    };
    assert.deepEqual(await Promise.all([restart(), restart()]), [true, true]);
    await checkDrafts();
    const config = vscode.workspace.getConfiguration("euphoriaLsp");
    const target = vscode.ConfigurationTarget.Global;
    const invalid = path.join(folder, "missing-lsp.exe");
    try {
        await config.update("serverPath", invalid, target);
        assert.equal(await restart(), false);
        await waitFor(() => !vscode.languages.getDiagnostics(document.uri)
            .some(item => item.source === "Euphoria LSP"), "old diagnostics to clear");
        // Exercise the outline while offline. VS Code can otherwise reuse an empty
        // outline until the next edit, even after the server has recovered.
        const offlineEdit = new vscode.WorkspaceEdit();
        offlineEdit.insert(document.uri, new vscode.Position(0, 0), "integer offline_marker = 2\n");
        assert(await vscode.workspace.applyEdit(offlineEdit));
        const outline = () => vscode.commands.executeCommand("vscode.executeDocumentSymbolProvider", document.uri);
        assert(!(await outline())?.length, "no symbols while offline");
        assert.equal(await chooseStatus(1), true, "recover using bundled server");
        assert((await outline())?.some(item => item.name === "offline_marker"), "refresh without editing");
        assert.equal(vscode.workspace.getConfiguration("euphoriaLsp").get("serverPath"), invalid);
        assert.equal(await restart(), true, "keep recovery for this window");
        await checkDrafts();
    } finally {
        await config.update("serverPath", undefined, target);
    }
    assert.equal(await restart(), true);
    await checkDrafts();
    await checkHover(document);
    console.log("Euphoria LSP hover across includes and restart passed");
    console.log("Euphoria LSP restart, two dirty documents, diagnostics and invalid path recovery passed");
}

async function debugFixture(document, editorDocument, program, output) {
    const helper = path.join(path.dirname(document.uri.fsPath), "debug helper.e");
    fs.writeFileSync(helper, [
        "namespace ops",
        "public function add_one(integer value)",
        "    return value + 1",
        "end function"
    ].join("\n"));
    const source = [
        'include "debug helper.e" as ops',
        "procedure write_result()",
        "    integer f",
        "    integer local_value = 7",
        "    local_value += 2",
        "    local_value = ops:add_one(local_value)",
        "    for i = 1 to 2 do",
        '        sequence item = {"Caneta", i}',
        "        local_value = ops:add_one(local_value)",
        "    end for",
        '    f = open("' + output + '", "w")',
        '    printf(f, "%d", local_value)',
        "    close(f)",
        "end procedure",
        "",
        "write_result()",
        ""
    ].join("\n");
    const edit = new vscode.WorkspaceEdit();
    edit.replace(document.uri, new vscode.Range(document.positionAt(0), document.positionAt(document.getText().length)), source);
    assert(await vscode.workspace.applyEdit(edit));
    await vscode.window.showTextDocument(editorDocument);
    const breakpointLine = 5;
    const breakpoint = new vscode.SourceBreakpoint(new vscode.Location(document.uri, new vscode.Position(breakpointLine - 1, 0)));
    const loopBreakpoint = new vscode.SourceBreakpoint(new vscode.Location(document.uri, new vscode.Position(8, 0)));
    const stops = [];
    let session;
    let terminated;
    const listener = vscode.debug.onDidTerminateDebugSession(value => {
        if (session?.id === value.id) terminated = value;
    });
    const tracker = vscode.debug.registerDebugAdapterTrackerFactory("euphoria", {
        createDebugAdapterTracker(value) {
            session = value;
            return {
                onDidSendMessage(message) {
                    if (message.type === "event" && message.event === "stopped") stops.push(message.body);
                }
            };
        }
    });
    async function checkStop(index, reason, line, value, file = document.uri.fsPath, variableName = "local_value") {
        const stopped = await waitFor(() => stops[index], reason + " stop");
        assert.equal(stopped.reason, reason);
        const { stackFrames } = await session.customRequest("stackTrace", { threadId: stopped.threadId });
        const frame = stackFrames[0];
        assert.equal(path.normalize(frame.source.path).toLowerCase(), file.toLowerCase());
        assert.equal(frame.line, line);
        const { scopes } = await session.customRequest("scopes", { frameId: frame.id });
        const locals = scopes.find(scope => scope.presentationHint === "locals" || /^locals?$/i.test(scope.name));
        assert(locals, "Expected locals scope");
        const { variables } = await session.customRequest("variables", { variablesReference: locals.variablesReference });
        assert.equal(variables.find(variable => variable.name === variableName)?.value, value);
        return stopped.threadId;
    }
    vscode.debug.addBreakpoints([breakpoint, loopBreakpoint]);
    try {
        await vscode.commands.executeCommand("workbench.action.debug.start");
        const threadId = await checkStop(0, "breakpoint", breakpointLine, "7");
        assert.equal(path.normalize(session.configuration.program).toLowerCase(), path.normalize(program).toLowerCase());
        assert.equal(document.isDirty, false, "Save the target before starting the adapter");
        await waitFor(() => vscode.debug.activeDebugSession?.id === session.id, "active session");
        const pausedSession = session.id;
        assert.equal(await restart(), true);
        assert.equal(vscode.debug.activeDebugSession?.id, pausedSession);
        assert.equal(await checkStop(0, "breakpoint", breakpointLine, "7"), threadId);
        console.log("Euphoria LSP restart preserved the paused debug session");
        assert.equal(await vscode.commands.executeCommand("euphoriaLsp.debug"), undefined);
        await vscode.commands.executeCommand("workbench.action.debug.stepOver");
        assert.equal(await checkStop(1, "step", breakpointLine + 1, "9"), threadId);
        await vscode.commands.executeCommand("workbench.action.debug.stepInto");
        assert.equal(await checkStop(2, "step", 3, "9", helper, "value"), threadId);
        await vscode.commands.executeCommand("workbench.action.debug.stepOut");
        assert.equal(await checkStop(3, "step", breakpointLine + 2, "10"), threadId);
        await vscode.commands.executeCommand("workbench.action.debug.continue");
        for (let i = 1; i <= 2; i++) {
            const offset = 4 + 4 * (i - 1);
            const item = '{"Caneta", ' + i + '}';
            await checkStop(offset, "breakpoint", 9, item, document.uri.fsPath, "item");
            await vscode.commands.executeCommand("workbench.action.debug.stepInto");
            await checkStop(offset + 1, "step", 3, String(9 + i), helper, "value");
            await vscode.commands.executeCommand("workbench.action.debug.stepOut");
            await checkStop(offset + 2, "step", 9, String(10 + i));
            const active = await session.customRequest("evaluate", { expression: "item", frameId: 1, context: "watch" });
            assert.equal(active.result, item);
            await vscode.commands.executeCommand("workbench.action.debug.stepOver");
            await checkStop(offset + 3, "step", 10, item + " [last value]", document.uri.fsPath, "item");
            await vscode.commands.executeCommand("workbench.action.debug.continue");
        }
        await waitFor(() => terminated, "debug session termination");
        assert.equal(fs.readFileSync(path.join(path.dirname(document.uri.fsPath), output), "utf8"), "12");
        console.log("Euphoria loop return and end for values passed in both iterations");
        console.log("Euphoria F5, breakpoint, F10, F11, Shift+F11, continue and termination passed");
    } finally {
        if (session && !terminated) await vscode.debug.stopDebugging(session);
        vscode.debug.removeBreakpoints([breakpoint, loopBreakpoint]);
        tracker.dispose();
        listener.dispose();
    }
}

async function checkLiveSyntax(document) {
    const original = document.getText();
    const report = path.join(path.dirname(document.uri.fsPath), "ex.err");
    assert(!fs.existsSync(report));
    const problems = doc => vscode.languages.getDiagnostics(doc.uri).filter(d => d.source === "Euphoria LSP");
    async function replace(source) {
        const edit = new vscode.WorkspaceEdit();
        edit.replace(document.uri, new vscode.Range(document.positionAt(0), document.positionAt(document.getText().length)), source);
        assert(await vscode.workspace.applyEdit(edit));
    }
    const prefix = "function subtotal(sequence item)\n    integer valor = item[2] * item[3]\n" +
        "    return valor\nend function\n\n";
    await replace(prefix + '1 + "ola"');
    const issue = await waitFor(() => problems(document).find(d => d.code === "0117"), "live syntax at line 6");
    assert.equal(issue.severity, vscode.DiagnosticSeverity.Error);
    assert.equal(issue.range.start.line, 5);
    assert.equal(document.getText(issue.range), "1");
    assert(document.isDirty);
    await replace(prefix + '? 1 + "ola"');
    await waitFor(() => !problems(document).length, "remove the diagnostic after a valid edit");
    await replace("if 1\n    puts(1, \"hello\")\nend if");
    await waitFor(() => problems(document).some(d => d.code === "0132" && /then/.test(d.message)), "eui syntax check");
    await replace(original);
    await waitFor(() => !problems(document).length, "native diagnostic cleared");
    const untitled = await vscode.workspace.openTextDocument({language:"euphoria", content:'1 + "ola"'});
    await waitFor(() => problems(untitled).some(d => d.code === "0117"), "untitled diagnostics");
    assert.equal(fs.readFileSync(document.uri.fsPath,"utf8"), original);
    assert(!fs.existsSync(report));
    console.log("Euphoria LSP syntax errors before F5, corrected edits and untitled buffers passed");
}

async function checkTestExplorer(folder) {
    const file = path.join(folder, "t_check.e");
    const marker = path.join(folder, "test-runs.txt");
    const quote = file => JSON.stringify(file.replace(/\\/g, "/"));
    const suite = [
        "include std/unittest.e",
        "include std/os.e",
        'integer log_file = open(' + quote(marker) + ', "a")',
        'puts(log_file, "start\\n")',
        "close(log_file)",
        'test_equal("subtotal", 24, 2*12)',
        'test_true("positive", 24 > 0)',
        "test_report()"
    ];
    fs.writeFileSync(file,suite.join("\n"));
    const doc = await vscode.workspace.openTextDocument(file);
    const editor = await vscode.window.showTextDocument(doc);
    const refresh = async () => {
        await new Promise(resolve => setTimeout(resolve,450));
        await vscode.commands.executeCommand("testing.refreshTests");
    };
    await refresh();
    assert(!fs.existsSync(marker),"discovery ran a test");
    editor.selection = new vscode.Selection(5,1,5,1);
    await vscode.commands.executeCommand("testing.runAtCursor");
    await waitFor(()=>fs.existsSync(marker),"test at cursor");
    assert.equal(fs.readFileSync(marker,"utf8").trim(),"start","only one process per suite");

    const slow = [
        "sleep(6)",
        'close(open(' + quote(path.join(folder, "late.txt")) + ', "w"))',
        ""
    ].join("\n");
    assert(await editor.edit(edit => edit.insert(new vscode.Position(5,0), slow)));
    assert(await doc.save());
    await refresh();
    const attempt = vscode.commands.executeCommand("testing.runCurrentFile");
    await waitFor(()=>fs.readFileSync(marker,"utf8").trim().split(/\r?\n/).length === 2, "second run");
    await vscode.commands.executeCommand("testing.cancelRun");
    await attempt;
    await new Promise(resolve=>setTimeout(resolve,6300));
    assert(!fs.existsSync(path.join(folder,"late.txt")), "canceled test kept running");
    console.log("Euphoria Test Explorer discovery, run at cursor, file run and cancellation passed");
}

async function run() {
    const extension = vscode.extensions.getExtension("local-tools.euphoria-lsp");
    assert.ok(extension, "Install the bundled VSIX in the test profile first");
    await extension.activate();
    assert(extension.packageJSON.contributes.commands.some(c => c.command === "euphoriaLsp.restart"));

    if (process.env.EUPHORIA_SINGLE_TEST) {
        assert(!vscode.workspace.workspaceFolders?.length);
        const file = process.env.EUPHORIA_SINGLE_TEST;
        assert.equal(path.basename(path.dirname(file)), "euphoria-smoke-fixture");
        const single = await vscode.workspace.openTextDocument(file);
        await vscode.window.showTextDocument(single);
        await checkLiveSyntax(single);
        const edit = new vscode.WorkspaceEdit();
        edit.insert(single.uri, new vscode.Position(0, 0), 'close(open("single.txt", "w"))\n');
        assert(await vscode.workspace.applyEdit(edit));
        assert.equal(await chooseStatus(0), true, "restart from status menu");
        assert(single.isDirty);
        console.log("Euphoria LSP status menu restart passed");
        for (const [command, output] of [["run", "single.txt"], ["build", "single.exe"]]) {
            const terminal = await vscode.commands.executeCommand("euphoriaLsp." + command);
            assert(terminal, "Standalone terminal " + command);
            const result = path.join(path.dirname(file), output);
            for (let i = 0; i < 300 && !fs.existsSync(result); i++) {
                await new Promise(resolve => setTimeout(resolve, 100));
            }
            assert(fs.existsSync(result), "Missing " + result);
            terminal.sendText("");
        }
        await debugFixture(single, single, file, "debug-single.txt");
        console.log("Euphoria LSP standalone file passed");
        return;
    }
    const folder = vscode.workspace.workspaceFolders[0].uri.fsPath;
    assert.equal(path.basename(folder), "euphoria-smoke-fixture");
    const source = path.join(folder, "vscode.ex");
    fs.writeFileSync(path.join(folder, "number tools.e"), [
        "-- Multiplica os valores pelo fator.",
        "-- [abc](command:example)",
        "public function scaled(sequence values, integer factor = 2)",
        "    return values * factor",
        "end function"
    ].join("\n"));
    fs.writeFileSync(source, [
        'include "number tools.e" as nums',
        "nums:sca",
        "? nums:scaled({1, 2}, 3)",
        "integer broken = {1"
    ].join("\n"));
    const uri = vscode.Uri.file(source);
    let document = await vscode.workspace.openTextDocument(uri);
    if (document.languageId !== "euphoria") {
        document = await vscode.languages.setTextDocumentLanguage(document, "euphoria");
    }
    await vscode.window.showTextDocument(document);
    const completion = await vscode.commands.executeCommand(
        "vscode.executeCompletionItemProvider", uri, new vscode.Position(1, 8)
    );
    assert.ok(completion.items.some(item => item.label === "scaled"), "namespace completion");
    const definitions = await vscode.commands.executeCommand(
        "vscode.executeDefinitionProvider", uri, new vscode.Position(2, 9)
    );
    assert.ok(definitions.some(location => location.uri.fsPath.endsWith("number tools.e")), "include navigation");
    const signature = await vscode.commands.executeCommand(
        "vscode.executeSignatureHelpProvider", uri, new vscode.Position(2, 21)
    );
    assert.equal(signature.activeParameter, 1, "nested argument selection");
    for (let attempt = 0; attempt < 20 && !vscode.languages.getDiagnostics(uri).length; attempt++) {
        await new Promise(resolve => setTimeout(resolve, 25));
    }
    assert.ok(vscode.languages.getDiagnostics(uri).some(item => item.source === "Euphoria LSP"), "diagnostics");
    const refs = await vscode.commands.executeCommand("vscode.executeReferenceProvider", uri, new vscode.Position(2, 9));
    assert.ok(refs.some(loc => loc.uri.fsPath === source && loc.range.start.line === 2));
    const edit = await vscode.commands.executeCommand(
        "vscode.executeDocumentRenameProvider", uri, new vscode.Position(2, 9), "multiply"
    );
    assert.equal(edit.size, 2, "rename across files");
    assert.equal(edit.get(uri)[0].newText, "multiply");
    await checkHover(document);
    await checkRestart(document, folder);
    const manifest = extension.packageJSON.contributes;
    assert(manifest.keybindings.some(k => k.key === "ctrl+f5" && k.command === "euphoriaLsp.run" && k.when.includes("!inDebugMode")));
    assert(!manifest.keybindings.some(k => k.key === "f5"), "Keep the native F5 debug command");
    assert(manifest.keybindings.some(k => k.key === "ctrl+shift+b" && k.command === "euphoriaLsp.build"));

    const program = name => [
        'integer f = open("ran-' + name + '.txt", "w")',
        'puts(f, "' + name + '")', "close(f)", ""
    ].join("\n");
    const main = path.join(folder, "main.ex");
    fs.writeFileSync(main, program("project"));
    const replace = new vscode.WorkspaceEdit();
    replace.replace(uri, new vscode.Range(document.positionAt(0), document.positionAt(document.getText().length)), program("file"));
    assert(await vscode.workspace.applyEdit(replace));
    await task("run");
    assert.equal(fs.readFileSync(path.join(folder, "ran-file.txt"), "utf8"), "file");
    await task("runProject");
    assert.equal(fs.readFileSync(path.join(folder, "ran-project.txt"), "utf8"), "project");
    await task("build");
    assert.ok(fs.statSync(path.join(folder, "vscode.exe")).size > 0);
    const settings = vscode.workspace.getConfiguration("euphoriaLsp", uri);
    fs.mkdirSync(path.join(folder, "src"));
    const custom = path.join(folder, "src", "custom.ex");
    fs.writeFileSync(custom, program("custom"));
    await settings.update("entryPoint", "src/custom.ex", vscode.ConfigurationTarget.Workspace);
    const selected = await task("run");
    assert.equal(selected.definition.source, custom);
    assert.equal(fs.readFileSync(path.join(folder, "ran-custom.txt"), "utf8"), "custom");
    for (const mode of ["gcc", "watcom"]) {
        const sdk = process.env["EUPHORIA_TEST_" + mode.toUpperCase()];
        if (!sdk) continue;
        await settings.update(mode + "EuphoriaDir", sdk, vscode.ConfigurationTarget.Global);
        await settings.update("buildMode", mode, vscode.ConfigurationTarget.Workspace);
        const build = await task("build");
        assert.equal(build.definition.mode, mode);
        const binary = path.join(folder, "custom.exe");
        const result = require("child_process").spawnSync(binary, [], { cwd: folder, timeout: 10000 });
        assert.equal(result.status, 0, mode);
        fs.renameSync(binary, path.join(folder, mode + ".exe"));
        console.log(mode + " task passed");
    }
    await settings.update("entryPoint", "", vscode.ConfigurationTarget.Workspace);
    assert(!fs.existsSync(path.join(folder, ".vscode", "launch.json")));
    const mainDocument = await vscode.workspace.openTextDocument(main);
    const includeDocument = await vscode.workspace.openTextDocument(path.join(folder, "number tools.e"));
    await debugFixture(mainDocument, includeDocument, folder, "debug-project.txt");
    assert(!fs.existsSync(path.join(folder, ".vscode", "launch.json")));
    await checkTestExplorer(folder);
    console.log("Euphoria LSP VS Code smoke test passed");
}

module.exports = { run };
