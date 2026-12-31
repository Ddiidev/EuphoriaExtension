// The status item outlives each server process, including failed launches.
class LanguageStatus {
    constructor(vscode, context, accepts, client) {
        this.vscode = vscode;
        this.client = client;
        this.pt = /^pt(-|$)/i.test(vscode.env.language);
        const item = vscode.window.createStatusBarItem("euphoriaLsp.status", vscode.StatusBarAlignment.Right, 100);
        this.item = item;
        item.name = "Euphoria LSP";
        item.command = "euphoriaLsp.showStatus";
        const visibility = () => {
            const document = vscode.window.activeTextEditor?.document;
            if (document && accepts(document)) item.show();
            else item.hide();
        };
        context.subscriptions.push(
            item,
            vscode.window.onDidChangeActiveTextEditor(visibility),
            vscode.workspace.onDidOpenTextDocument(visibility),
            vscode.commands.registerCommand(item.command, () => this.menu()),
            vscode.commands.registerCommand("euphoriaLsp.restart", () => client.restart())
        );
        this.update("starting");
        visibility();
    }

    update(state, detail = "") {
        const labels = {
            starting: ["sync~spin", "Iniciando", "Starting"],
            restarting: ["sync~spin", "Reiniciando", "Restarting"],
            running: ["server", "Em execução", "Running"],
            stopped: ["warning", "Servidor parado", "Server stopped"]
        };
        this.state = state;
        const [icon, pt, en] = labels[state];
        this.summary = (this.pt ? pt : en) + (detail ? " · " + detail : "");
        const action = this.pt ? "Clique para reiniciar ou ver a saída." : "Click to restart or view output.";
        this.item.text = "$(" + icon + ") Euphoria LSP";
        this.item.tooltip = "Euphoria LSP — " + this.summary + "\n" + action;
        this.item.accessibilityInformation = { label: "Euphoria LSP, " + this.summary, role: "button" };
    }

    async menu() {
        const client = this.client;
        const actions = [
            { label: this.pt ? "$(debug-restart) Reiniciar LSP" : "$(debug-restart) Restart LSP",
                run: () => client.restart() }
        ];
        if (this.state === "stopped" && client.canUseBundled) {
            actions.push({
                label: this.pt ? "$(package) Usar servidor incluído nesta janela" : "$(package) Use bundled server in this window",
                run: () => client.restart(true)
            });
        }
        actions.push({ label: this.pt ? "$(output) Mostrar saída" : "$(output) Show output",
            run: () => client.output.show(true) });
        if (this.state === "stopped") {
            actions.push({ label: this.pt ? "$(settings-gear) Configurar caminho do servidor" : "$(settings-gear) Configure server path",
                run: () => this.vscode.commands.executeCommand("workbench.action.openSettings", "euphoriaLsp.serverPath") });
        }
        const choice = await this.vscode.window.showQuickPick(actions, {
            title: "Euphoria LSP", placeHolder: this.summary
        });
        return choice?.run();
    }
}

module.exports = { LanguageStatus };
