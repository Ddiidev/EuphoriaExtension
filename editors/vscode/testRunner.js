// Node owns the OS process handles. The bundled Euphoria code discovers
// assertions and reads std/unittest.e's structured report.
const { execFile } = require("child_process");
const { promises: fs, existsSync } = require("fs");
const os = require("os");
const path = require("path");

function invoke(executable, args, cwd, signal, input) {
    return new Promise((resolve, reject) => {
        const child = execFile(executable, args,
            { cwd, windowsHide: true, signal, maxBuffer: 16 * 1024 * 1024 },
            (error, stdout, stderr) => {
                if (error && typeof error.code !== "number") return reject(error);
                resolve({ code: error?.code ?? 0, stdout, stderr });
            });
        // A failed spawn can close the pipe before the request is written.
        child.stdin?.on("error", error => { if (error.code !== "EPIPE") reject(error); });
        child.stdin?.end(input);
    });
}

function createRunner(binary) {
    const bound = binary && existsSync(binary);
    async function analyze(mode, cwd, signal, input) {
        const program = bound ? binary : "eui";
        const args = bound ? [mode] : ["-batch", path.resolve(__dirname, "../../src/server.ex"), mode];
        const {code, stdout, stderr} = await invoke(program, args, cwd, signal, input);
        if (code) throw new Error(stderr.trim() || "Euphoria test helper exited with " + code);
        return JSON.parse(stdout);
    }

    function discover(sources, signal) {
        return analyze("--discover-tests", os.tmpdir(), signal, JSON.stringify(sources) + "\n");
    }

    async function run(file, {root = path.dirname(file), euphoriaDir, includePaths = []} = {}, signal) {
        const interpreter = process.platform === "win32" ? "eui.exe" : "eui";
        const eui = euphoriaDir ? path.join(euphoriaDir, "bin", interpreter) : interpreter;
        const args = ["-batch", "-d", "UNITTEST"];
        if (euphoriaDir) args.push("-eudir", euphoriaDir);
        const directories = new Set([path.dirname(file), root, ...includePaths.map(p => path.resolve(root, p))]);
        for (const dir of directories) args.push("-i", dir);
        args.push(file, "-all", "-log");

        // Both unittest.log and ex.err have fixed names. Each file gets its
        // own working directory, even for concurrent runs of the same suite.
        const cwd = await fs.mkdtemp(path.join(os.tmpdir(), "euphoria-tests-"));
        try {
            const result = await invoke(eui, args, cwd, signal);
            if (result.code) {
                // Some Windows interpreters send syntax errors only to ex.err.
                result.error = await fs.readFile(path.join(cwd, "ex.err"), "utf8")
                    .catch(() => result.stderr || result.stdout);
            }
            const report = await analyze("--test-results", cwd, signal);
            return {...result, ...report};
        } finally {
            await fs.rm(cwd, {recursive:true, force:true, maxRetries:5});
        }
    }
    return {discover, run};
}

module.exports = {createRunner};
