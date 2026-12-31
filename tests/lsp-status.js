// Exercise status visibility and menu actions without a workbench or a VS Code install.
const assert = require("assert").strict;
const { LanguageStatus } = require("../editors/vscode/status");

async function run(language) {
    const pt = language === "pt-br";
    const commands = new Map();
    const item = {
        show() { this.visible = true; },
        hide() { this.visible = false; }
    };
    let changed, opened, labels, selected;
    const vscode = {
        env: { language },
        StatusBarAlignment: { Right: 2 },
        window: {
            createStatusBarItem(id, alignment) {
                assert.equal(id, "euphoriaLsp.status");
                assert.equal(alignment, 2);
                return item;
            },
            onDidChangeActiveTextEditor(listener) { changed = listener; },
            showQuickPick(items, options) {
                assert.equal(options.title, "Euphoria LSP");
                labels = items.map(entry => entry.label);
                return items[selected];
            }
        },
        workspace: { onDidOpenTextDocument(listener) { opened = listener; } },
        commands: {
            registerCommand(id, action) { assert(!commands.has(id)); commands.set(id, action); },
            executeCommand(id, ...args) { return [id, ...args]; }
        }
    };
    const calls = [];
    const client = {
        restart: (bundled = false) => calls.push(bundled),
        output: { show: preserveFocus => calls.push(["output", preserveFocus]) }
    };
    const status = new LanguageStatus(vscode, { subscriptions: [] }, doc => doc.languageId === "euphoria", client);
    const click = index => { selected = index; return commands.get(item.command)(); };
    assert.equal(item.visible, false);
    vscode.window.activeTextEditor = { document: { languageId: "euphoria" } };
    changed();
    assert.equal(item.visible, true);
    assert.equal(item.name, "Euphoria LSP");
    assert.equal(item.text, "$(sync~spin) Euphoria LSP");
    status.update("running", "1.2.3");
    assert.equal(item.text, "$(server) Euphoria LSP");
    assert(item.tooltip.includes(pt ? "Em execução" : "Running"));
    assert(item.accessibilityInformation.label.includes("1.2.3"));
    await click(undefined);
    assert.equal(calls.length, 0);
    assert.equal(labels.length, 2);
    assert(labels[0].includes(pt ? "Reiniciar LSP" : "Restart LSP"));
    await click(0);
    await click(1);
    commands.get("euphoriaLsp.restart")();
    assert.deepEqual(calls, [false, ["output", true], false]);
    status.update("restarting");
    assert(item.tooltip.includes(pt ? "Reiniciando" : "Restarting"));
    status.update("stopped");
    assert.equal(item.text, "$(warning) Euphoria LSP");
    await click(undefined);
    assert.equal(labels.length, 3);
    client.canUseBundled = true;
    await click(1);
    assert.equal(calls.pop(), true);
    assert.deepEqual(await click(3), ["workbench.action.openSettings", "euphoriaLsp.serverPath"]);
    vscode.window.activeTextEditor.document.languageId = "plaintext";
    opened();
    assert.equal(item.visible, false);
    vscode.window.activeTextEditor = undefined;
    changed();
    assert.equal(item.visible, false);
}

Promise.all([run("pt-br"), run("en")]).then(() => console.log("Euphoria LSP status and menu passed (pt-br, en)"));
