const vscode = require("vscode");
const { registerTasks } = require("./tasks");
const { registerTests } = require("./testing");
const { registerDebugger } = require("./debugger");
const { LanguageClient, selector, toRange, documentId } = require("./lsp");

const positionParams = (document, position) => ({
    textDocument: documentId(document),
    position: { line: position.line, character: position.character }
});

let server;

async function activate(context) {
    registerTasks(context);
    registerTests(context);
    registerDebugger(context);
    server = new LanguageClient(context, registerProviders);
    await server.restart();
}

// VS Code caches the outline by document version and provider. Replacing the
// registration invalidates an empty result from a previously stalled server.
function registerProviders(server) {
    return vscode.Disposable.from(
        vscode.languages.registerCompletionItemProvider(selector, {
            async provideCompletionItems(document, position) {
                const result = await server.request("textDocument/completion", positionParams(document, position));
                if (!result) return;
                const items = result.items.map(value => {
                    const item = new vscode.CompletionItem(value.label, value.kind - 1);
                    item.detail = value.detail;
                    item.sortText = value.sortText;
                    item.filterText = value.filterText;
                    if (value.textEdit) {
                        item.range = toRange(value.textEdit.range);
                        item.insertText = value.textEdit.newText;
                    }
                    item.additionalTextEdits = value.additionalTextEdits?.map(edit =>
                        vscode.TextEdit.replace(toRange(edit.range), edit.newText));
                    return item;
                });
                return new vscode.CompletionList(items, result.isIncomplete);
            }
        }, ":"),
        vscode.languages.registerDefinitionProvider(selector, {
            async provideDefinition(document, position) {
                const result = await server.request("textDocument/definition", positionParams(document, position));
                if (!result) return;
                return (Array.isArray(result) ? result : [result]).map(value =>
                    new vscode.Location(vscode.Uri.parse(value.uri), toRange(value.range)));
            }
        }),
        vscode.languages.registerReferenceProvider(selector, {
            async provideReferences(document, position, context) {
                const result = await server.request("textDocument/references", {
                    ...positionParams(document, position), context: { includeDeclaration: context.includeDeclaration }
                });
                return result?.map(value => new vscode.Location(vscode.Uri.parse(value.uri), toRange(value.range)));
            }
        }),
        vscode.languages.registerRenameProvider(selector, {
            async prepareRename(document, position) {
                const range = await server.request("textDocument/prepareRename", positionParams(document, position));
                if (!range) throw new Error("Select a uniquely resolved Euphoria symbol.");
                return toRange(range);
            },
            async provideRenameEdits(document, position, newName, token) {
                const result = await server.request("textDocument/rename", {
                    ...positionParams(document, position), newName
                });
                if (!result || token.isCancellationRequested) return;
                const edit = new vscode.WorkspaceEdit();
                for (const [uri, changes] of Object.entries(result.changes)) {
                    for (const change of changes) {
                        edit.replace(vscode.Uri.parse(uri), toRange(change.range), change.newText);
                    }
                }
                return edit;
            }
        }),
        vscode.languages.registerHoverProvider(selector, {
            async provideHover(document, position) {
                const result = await server.request("textDocument/hover", positionParams(document, position));
                if (!result) return;
                // The LSP sends a single-line signature, then optional plain text.
                const [signature, ...paragraphs] = result.contents.value.split("\n\n");
                const text = new vscode.MarkdownString();
                text.appendCodeblock(signature, "euphoria");
                if (paragraphs.length) {
                    // appendText escapes Markdown but also turns spaces into &nbsp;.
                    // Restore word wrapping for long comments without trusting their markup.
                    const docs = new vscode.MarkdownString().appendText(paragraphs.join("\n\n"));
                    text.appendMarkdown("\n\n---\n\n" + docs.value.replace(/&nbsp;/g, " "));
                }
                return new vscode.Hover(text);
            }
        }),
        vscode.languages.registerDocumentSymbolProvider(selector, {
            async provideDocumentSymbols(document) {
                const result = await server.request("textDocument/documentSymbol", { textDocument: documentId(document) });
                return result?.map(value => new vscode.DocumentSymbol(value.name, value.detail, value.kind - 1,
                    toRange(value.range), toRange(value.selectionRange)));
            }
        }),
        vscode.languages.registerSignatureHelpProvider(selector, {
            async provideSignatureHelp(document, position) {
                const result = await server.request("textDocument/signatureHelp", positionParams(document, position));
                if (!result) return;
                const signatures = result.signatures.map(value => {
                    const signature = new vscode.SignatureInformation(value.label);
                    signature.parameters = value.parameters.map(parameter => new vscode.ParameterInformation(parameter.label));
                    return signature;
                });
                const help = new vscode.SignatureHelp();
                help.signatures = signatures;
                help.activeSignature = result.activeSignature;
                help.activeParameter = result.signatures[result.activeSignature].activeParameter ?? 0;
                return help;
            }
        }, "(", ",")
    );
}

async function deactivate() {
    await server?.stop();
}

module.exports = { activate, deactivate };
