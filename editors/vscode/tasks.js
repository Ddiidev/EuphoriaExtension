// The host owns editor state and tasks. Euphoria chooses the project entry
// and invokes the selected interpreter, binder or translator.
const vscode = require("vscode");
const path = require("path");
const { existsSync } = require("fs");

const modes = [
    { label: "Bind", description: "eubind", mode: "bind" },
    { label: "GCC", description: "euc -gcc", mode: "gcc" },
    { label: "Watcom", description: "euc -wat", mode: "watcom" },
    { label: "Default translator", description: "euc", mode: "auto" }
];

async function selectFolder() {
    const folders = vscode.workspace.workspaceFolders || [];
    if (!folders.length) throw new Error("Open a project folder first.");
    if (folders.length === 1) return folders[0];
    return vscode.window.showWorkspaceFolderPick({ placeHolder: "Select the Euphoria project" });
}

async function resolveTarget(target, resource = vscode.window.activeTextEditor?.document.uri, defaultFolder) {
    let folder = resource ? vscode.workspace.getWorkspaceFolder(resource) : defaultFolder;
    if (!folder && (target === "project" || (!resource && target === "auto"))) {
        folder = await selectFolder();
        if (!folder) return;
    }
    const config = vscode.workspace.getConfiguration("euphoriaLsp", folder?.uri ?? resource);
    const entry = config.get("entryPoint", "").trim();
    if (target === "auto") {
        const executable = resource && /\.(ex|exw|exu)$/i.test(resource.fsPath);
        target = folder && (entry || !executable) ? "project" : "file";
    }
    const project = target === "project";
    const file = project ? folder.uri : resource;
    if (file?.scheme !== "file" || (!project && !/\.(e|ex|exw|exu|ew|eu)$/i.test(file.fsPath))) {
        throw new Error("Select a saved Euphoria file or open a local project.");
    }
    const cwd = project ? file.fsPath : path.dirname(file.fsPath);
    const source = project && entry ? path.resolve(cwd, entry) : file.fsPath;
    return { config, folder, file, cwd, source };
}

async function saveSources(folder, source, project) {
    for (const doc of vscode.workspace.textDocuments) {
        if (!doc.isDirty || doc.languageId !== "euphoria" || doc.uri.scheme !== "file") continue;
        const inProject = folder && vscode.workspace.getWorkspaceFolder(doc.uri)?.index === folder.index;
        const relative = project && path.relative(project, doc.uri.fsPath);
        const inDirectory = relative && !path.isAbsolute(relative) && relative.split(path.sep)[0] !== "..";
        if (doc.uri.fsPath !== source && !inProject && !inDirectory) continue;
        if (!await doc.save()) throw new Error("Could not save " + doc.fileName);
    }
}

async function execute(context, target, mode, resource) {
    if (!vscode.workspace.isTrusted) throw new Error("Run and build require a trusted workspace.");
    const resolved = await resolveTarget(target, resource);
    if (!resolved) return;
    const { config, folder, file, cwd, source } = resolved;
    if (mode === "pick") {
        const choice = await vscode.window.showQuickPick(modes, { placeHolder: "Build Euphoria with…" });
        if (!choice) return;
        mode = choice.mode;
    }
    if (mode === "configured") mode = config.get("buildMode", "bind");
    if (mode !== "run" && !modes.some(item => item.mode === mode)) throw new Error("Unknown build mode.");

    const root = folder?.uri.fsPath ?? cwd;
    const sdk = ["gcc", "watcom"].includes(mode) && config.get(mode + "EuphoriaDir");
    const eudir = sdk || config.get("euphoriaDir");
    const interpreter = process.platform === "win32" ? "eui.exe" : "eui";
    const command = eudir ? path.join(eudir, "bin", interpreter) : interpreter;
    const bundled = context.asAbsolutePath("src/tools.ex");
    const tools = existsSync(bundled) ? bundled : path.resolve(__dirname, "../../src/tools.ex");
    const args = ["-batch", tools, mode, file.fsPath];
    if (source !== file.fsPath) args.push("--entry", source);
    if (eudir) args.push("--eudir", eudir);
    for (const include of config.get("includePaths", [])) {
        if (include) args.push("--include", path.resolve(root, include));
    }
    if (mode === "run") args.push("--", ...config.get("args", []));
    await saveSources(folder, source);
    const name = mode + " " + path.basename(source);
    // Process tasks need a workspace folder. Use a direct terminal for a loose file.
    if (!folder) {
        const terminal = vscode.window.createTerminal({
            name: "Euphoria: " + name, shellPath: command, shellArgs: args, cwd,
            env: { EUPHORIA_LSP_HOLD: "1" }, isTransient: true
        });
        terminal.show();
        return terminal;
    }
    const execution = new vscode.ProcessExecution(command, args, { cwd });
    const task = new vscode.Task({ type: "euphoria", mode, source },
        folder, name, "Euphoria", execution, []);
    task.presentationOptions = { reveal: vscode.TaskRevealKind.Always, focus: mode === "run",
        panel: vscode.TaskPanelKind.Dedicated, clear: true };
    if (mode !== "run") task.group = vscode.TaskGroup.Build;
    return vscode.tasks.executeTask(task);
}

function registerTasks(context) {
    const commands = {
        run: ["auto", "run"], runFile: ["file", "run"], runProject: ["project", "run"],
        build: ["auto", "configured"], buildFile: ["file", "pick"], buildProject: ["project", "pick"]
    };
    for (const [name, [target, mode]] of Object.entries(commands)) {
        context.subscriptions.push(vscode.commands.registerCommand("euphoriaLsp." + name, async resource => {
            try {
                return await execute(context, target, mode, resource);
            } catch (error) {
                vscode.window.showErrorMessage("Euphoria: " + error.message);
            }
        }));
    }
}
module.exports = { registerTasks, resolveTarget, saveSources };
