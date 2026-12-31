const vscode = require("vscode");
const { existsSync, statSync } = require("fs");
const path = require("path");
const { resolveTarget, saveSources } = require("./tasks");

const launch = { name: "Debug Euphoria", type: "euphoria", request: "launch" };

function resolveDebugTarget(folder) {
    const document = vscode.window.activeTextEditor?.document;
    const resource = document?.languageId === "euphoria" ? document.uri : null;
    return resolveTarget("auto", resource, folder);
}

function checkWorkspace() {
    if (!vscode.workspace.isTrusted) throw new Error("Debugging requires a trusted workspace.");
}

function registerDebugger(context) {
    const suffix = process.platform === "win32" ? ".exe" : "";
    const bundledAdapter = context.asAbsolutePath("bin/euphoria-dap" + suffix);
    const bundledHook = context.asAbsolutePath("src/debug_hook.e");
    const hookPath = existsSync(bundledHook) ? bundledHook : path.resolve(__dirname, "../../src/debug_hook.e");
    const options = { cwd: context.extensionPath };

    context.subscriptions.push(
        vscode.debug.registerDebugConfigurationProvider("euphoria", {
            resolveDebugConfiguration(folder, config) {
                checkWorkspace();
                return { ...launch, ...config };
            },
            async resolveDebugConfigurationWithSubstitutedVariables(folder, config) {
                checkWorkspace();
                if (config.request !== "launch") throw new Error("Euphoria supports launch requests.");
                let target;
                if (!config.program) {
                    target = await resolveDebugTarget(folder);
                    if (!target) return;
                    folder = target.folder;
                }
                const source = target?.source ?? config.program;
                const base = folder?.uri.fsPath ?? (path.isAbsolute(source) ? path.dirname(source) : config.cwd);
                if (!base || !path.isAbsolute(base)) throw new Error("Set an absolute Euphoria program path.");
                const program = path.resolve(base, source);
                const project = statSync(program, { throwIfNoEntry: false })?.isDirectory();
                const defaultCwd = target?.cwd ?? (project ? program : path.dirname(program));
                const cwd = config.cwd ? path.resolve(base, config.cwd) : defaultCwd;
                const root = folder?.uri.fsPath ?? cwd;
                const settings = target?.config ?? vscode.workspace.getConfiguration("euphoriaLsp", folder?.uri ?? vscode.Uri.file(program));
                const includePaths = config.includePaths ?? settings.get("includePaths", []);
                const euphoriaDir = config.euphoriaDir ?? settings.get("euphoriaDir", "");
                await saveSources(folder, program, project ? program : undefined);
                return {
                    ...config, program, cwd, hookPath,
                    args: config.args ?? settings.get("args", []),
                    includePaths: includePaths.filter(Boolean).map(include => path.resolve(root, include)),
                    euphoriaDir: euphoriaDir ? path.resolve(root, euphoriaDir) : "",
                    stopOnEntry: config.stopOnEntry ?? false
                };
            }
        }),
        vscode.debug.registerDebugAdapterDescriptorFactory("euphoria", {
            createDebugAdapterDescriptor(session) {
                if (existsSync(bundledAdapter)) return new vscode.DebugAdapterExecutable(bundledAdapter, [], options);
                const euphoriaDir = session.configuration.euphoriaDir;
                const interpreter = euphoriaDir ? path.join(euphoriaDir, "bin", "eui" + suffix) : "eui";
                const adapter = path.resolve(__dirname, "../../src/adapter.ex");
                return new vscode.DebugAdapterExecutable(interpreter, ["-batch", adapter], options);
            }
        }),
        vscode.commands.registerCommand("euphoriaLsp.debug", async () => {
            if (vscode.debug.activeDebugSession) return;
            try {
                checkWorkspace();
                const target = await resolveDebugTarget();
                if (target && !vscode.debug.activeDebugSession) {
                    return await vscode.debug.startDebugging(target.folder, { ...launch, program: target.source, cwd: target.cwd });
                }
            } catch (error) {
                vscode.window.showErrorMessage("Euphoria: " + error.message);
            }
        })
    );
}

module.exports = { registerDebugger };
