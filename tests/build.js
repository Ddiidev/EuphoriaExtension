const assert = require("assert").strict;
const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawnSync } = require("child_process");

const cli = path.resolve(__dirname, "../src/tools.ex");
const eui = process.env.EUPHORIA_TOOLS_TEST_EUI || "eui";
const eudir = process.env.EUPHORIA_TOOLS_TEST_EUDIR;
const nativeModes = process.argv.slice(2);
for (const mode of nativeModes) {
    assert.ok(["gcc", "watcom", "auto"].includes(mode), `Unknown native test mode ${mode}`);
}

function execute(command, args, cwd) {
    const result = spawnSync(command, args, { cwd, encoding: "utf8", timeout: 30000 });
    assert.ifError(result.error);
    return result;
}

function success(result) {
    assert.equal(result.status, 0, result.stdout + result.stderr);
    return result.stdout.replace(/\r\n/g, "\n");
}

function invoke(mode, target, options, cwd) {
    const installation = eudir ? ["--eudir", eudir] : [];
    return execute(eui, ["-batch", cli, mode, target, ...installation, ...options], cwd);
}

const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "euphoria CLI & test "));
try {
    const project = path.join(temporary, "project with spaces");
    const dependencies = path.join(project, "first includes");
    const extra = path.join(project, "other & includes");
    const payload = path.join(project, "entry & payload.ex");
    const main = path.join(project, "main.ex");
    fs.mkdirSync(dependencies, { recursive: true });
    fs.mkdirSync(extra);
    fs.writeFileSync(path.join(project, "cwd marker.txt"), "project cwd\n");
    fs.writeFileSync(path.join(dependencies, "fixture.e"), "public constant first = 40\n");
    fs.writeFileSync(path.join(extra, "other.e"), "public constant second = 2\n");
    fs.writeFileSync(main, 'include "entry & payload.ex"\n');
    fs.writeFileSync(payload, [
        "include fixture.e",
        "include other.e",
        'integer file = open("cwd marker.txt", "r")',
        'printf(1, "%d ", {first + second})',
        "puts(1, gets(file))",
        "close(file)",
        "sequence args = command_line()",
        "for i = 3 to length(args) do",
        '    printf(1, "%d:%s\\n", {length(args[i]), args[i]})',
        "end for",
        ""
    ].join("\n"));
    const includes = ["--include", "first includes", "--include", extra];
    const args = ["", "two words", 'embedded "quote" value', "trail\\", "$HOME & | < > %PATH% ^ ! ` ;", "--literal"];
    const output = success(invoke("run", project, [...includes, "--", ...args], temporary));
    assert.equal(output, "42 project cwd\n" + args.map(value => `${value.length}:${value}\n`).join(""));
    assert.equal(success(invoke("run", payload, includes, temporary)), "42 project cwd\n");
    fs.mkdirSync(path.join(project, "src"));
    fs.copyFileSync(payload, path.join(project, "src", "custom.ex"));
    const explicit = invoke("run", project, ["--entry", "src/custom.ex", ...includes], temporary);
    assert.equal(success(explicit), "42 project cwd\n");
    assert.notEqual(invoke("run", project, ["--entry", "missing.ex"], temporary).status, 0);

    const extension = process.platform === "win32" ? ".exe" : "";
    for (const mode of ["bind", ...nativeModes]) {
        const binary = path.join(project, "generated & output", `${mode} result${extension}`);
        success(invoke(mode, payload, [...includes, "--out", binary], temporary));
        assert.equal(success(execute(binary, [], project)), "42 project cwd\n");
        assert.deepEqual(fs.readdirSync(path.dirname(binary)).filter(name => name.startsWith("eu-tool-")), []);
    }

    const invalid = path.join(project, "syntax error.ex");
    fs.writeFileSync(invalid, "integer broken =\n");
    const preserved = path.join(project, "preserved" + extension);
    fs.writeFileSync(preserved, "previous output");
    const failed = invoke("bind", invalid, ["--out", preserved], temporary);
    assert.notEqual(failed.status, 0);
    assert.equal(fs.readFileSync(preserved, "utf8"), "previous output");
    assert.notEqual(invoke("run", invalid, [], temporary).status, 0);

    const exitFile = path.join(project, "exit.ex");
    fs.writeFileSync(exitFile, "abort(7)\n");
    assert.equal(invoke("run", exitFile, [], temporary).status, 7);

    const ambiguous = path.join(temporary, "ambiguous");
    fs.mkdirSync(ambiguous);
    fs.writeFileSync(path.join(ambiguous, "one.ex"), "");
    fs.writeFileSync(path.join(ambiguous, "two.ex"), "");
    assert.match(invoke("run", ambiguous, [], temporary).stderr, /multiple entry files/);
    assert.match(invoke("run", main, ["--include"], temporary).stderr, /expected a path/);

    console.log(`OpenEuphoria CLI passed (${["run", "bind", ...nativeModes].join(", ")})`);
} finally {
    fs.rmSync(temporary, { recursive: true, force: true });
}
