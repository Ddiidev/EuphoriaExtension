// Exercise the adapter and a real debuggee over DAP stdio.
const assert = require("assert").strict;
const { spawn } = require("child_process");
const fs = require("fs");
const os = require("os");
const path = require("path");

const fixture = {
    "main program.ex": [
        'include "number tools.e" as numbers',
        "",
        "procedure run()",
        "    sequence nested = {10, {20, 30}}",
        "    integer local_value = 7",
        "    local_value += 2",
        "    local_value = numbers:increment(local_value)",
        '    printf(1, "DAP_RESULT=%d\\n", local_value)',
        "end procedure",
        "",
        "run()",
        ""
    ].join("\r\n"),
    "number tools.e": [
        "namespace numbers",
        "",
        "public function increment(integer value)",
        "    integer result = value + 1",
        "    return result",
        "end function",
        ""
    ].join("\r\n")
};

class DapClient {
    constructor(cwd) {
        const executable = process.env.EUPHORIA_DAP;
        const adapter = path.resolve(__dirname, "../src/adapter.ex");
        this.child = spawn(executable || process.env.EUI || "eui",
            executable ? [] : ["-batch", adapter], { cwd, windowsHide: true });
        this.seq = 0;
        this.buffer = Buffer.alloc(0);
        this.messages = [];
        this.output = "";
        this.stdout = "";
        this.stderr = "";
        this.errors = "";
        this.child.stderr.on("data", chunk => { this.errors += chunk.toString(); });
        this.child.on("error", error => this.fail(error));
        this.child.stdin.on("error", error => this.fail(error));
        this.child.stdout.on("data", chunk => {
            try {
                this.read(chunk);
                this.deliver();
            } catch (error) {
                this.fail(error);
            }
        });
        this.closed = new Promise(resolve => this.child.once("close", (code, signal) => {
            this.fail(new Error(`Adapter closed (${code ?? signal})`));
            resolve(code);
        }));
    }

    read(chunk) {
        this.buffer = Buffer.concat([this.buffer, chunk]);
        let headerEnd = this.buffer.indexOf("\r\n\r\n");
        while (headerEnd >= 0) {
            const header = this.buffer.toString("ascii", 0, headerEnd);
            const length = /^Content-Length:\s*(\d+)\s*$/im.exec(header);
            assert(length, `Invalid DAP header: ${header}`);
            const start = headerEnd + 4;
            const end = start + Number(length[1]);
            if (this.buffer.length < end) return;
            const message = JSON.parse(this.buffer.toString("utf8", start, end));
            if (process.env.DAP_TRACE) console.error(Date.now(), JSON.stringify(message).slice(0, 1000));
            this.buffer = this.buffer.subarray(end);
            if (message.type === "event" && message.event === "output") {
                this.output += message.body.output;
                if (message.body.category === "stdout") this.stdout += message.body.output;
                if (message.body.category === "stderr") this.stderr += message.body.output;
            } else {
                this.messages.push(message);
            }
            headerEnd = this.buffer.indexOf("\r\n\r\n");
        }
    }

    fail(error) {
        if (!this.error) this.error = error;
        this.deliver();
    }

    deliver() {
        if (!this.waiter) return;
        const { matches, resolve, reject } = this.waiter;
        const index = this.messages.findIndex(matches);
        if (index >= 0) resolve(this.messages.splice(index, 1)[0]);
        else if (this.error) reject(this.error);
    }

    async receive(label, matches) {
        const timeout = setTimeout(() => {
            this.fail(new Error(`Timed out waiting for ${label}`));
        }, 15000);
        try {
            return await new Promise((resolve, reject) => {
                assert(!this.waiter, "Only one DAP receive may be active");
                this.waiter = { matches, resolve, reject };
                this.deliver();
            });
        } finally {
            clearTimeout(timeout);
            this.waiter = null;
        }
    }

    send(command, args) {
        const seq = ++this.seq;
        const body = Buffer.from(JSON.stringify({ seq, type: "request", command, arguments: args }));
        this.child.stdin.write(Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`), body]));
        return seq;
    }

    async response(command, seq) {
        const message = await this.receive(command, packet => packet.type === "response" && packet.request_seq === seq);
        assert.equal(message.command, command);
        assert.equal(message.success, true, message.message || JSON.stringify(message));
        return message.body;
    }

    request(command, args = {}) {
        return this.response(command, this.send(command, args));
    }

    async expectError(command, args, pattern) {
        const seq = this.send(command, args);
        const reply = await this.receive(command, packet => packet.type === "response" && packet.request_seq === seq);
        assert.equal(reply.success, false);
        assert.match(reply.message, pattern);
    }

    async event(name) {
        const message = await this.receive(`${name} event`, packet => packet.type === "event" &&
            (packet.event === name || (["initialized", "stopped"].includes(name) && packet.event === "terminated")));
        assert.equal(message.event, name, `Expected ${name}, got ${message.event}. ${this.output}`);
        return message.body;
    }
}

async function initialize(dap) {
    await dap.request("initialize", {
        adapterID: "euphoria",
        pathFormat: "path",
        linesStartAt1: true,
        columnsStartAt1: true
    });
}

function configuration(cwd, program) {
    return {
        program, cwd, euphoriaDir: process.env.EUPHORIA_LSP_TEST_DIR || "C:/Euphoria",
        args: [], includePaths: [], hookPath: process.env.EUPHORIA_DEBUG_HOOK || path.resolve(__dirname, "../src/debug_hook.e")
    };
}

async function launch(dap, cwd, program, breakpointFile, breakpointLine, stopOnEntry, overrides = {}) {
    await initialize(dap);
    await dap.request("launch", { ...configuration(cwd, program), stopOnEntry, ...overrides });
    await dap.event("initialized");
    const { breakpoints } = await dap.request("setBreakpoints", {
        source: { name: path.basename(breakpointFile), path: breakpointFile },
        breakpoints: [{ line: breakpointLine }]
    });
    assert.equal(breakpoints.length, 1);
    assert.equal(breakpoints[0].verified, true, breakpoints[0].message);
    assert.equal(breakpoints[0].line, breakpointLine);
    await dap.request("configurationDone");
}

async function stackAt(dap, threadId, source, line) {
    const { stackFrames } = await dap.request("stackTrace", { threadId });
    assert(stackFrames.length, "Expected a paused stack");
    assert.equal(path.resolve(stackFrames[0].source.path).toLowerCase(), path.resolve(source).toLowerCase());
    assert.equal(stackFrames[0].line, line);
    return stackFrames;
}

async function step(dap, command, threadId) {
    await dap.request(command, { threadId });
    const stopped = await dap.event("stopped");
    assert.equal(stopped.reason, "step");
    assert.equal(stopped.threadId, threadId);
}

async function locals(dap, frameId) {
    const { scopes } = await dap.request("scopes", { frameId });
    const localScope = scopes.find(scope => scope.presentationHint === "locals" || /^locals?$/i.test(scope.name));
    assert(localScope, "Expected a locals scope");
    const { variables } = await dap.request("variables", { variablesReference: localScope.variablesReference });
    return variables;
}

async function completedRun(dap, cwd, program, library) {
    await launch(dap, cwd, program, program, 6, false);
    const { reason, threadId } = await dap.event("stopped");
    assert.equal(reason, "breakpoint");
    const { threads } = await dap.request("threads");
    assert(threads.some(thread => thread.id === threadId));
    let frames = await stackAt(dap, threadId, program, 6);
    const variables = await locals(dap, frames[0].id);
    assert.equal(variables.find(variable => variable.name === "local_value")?.value, "7");

    const nested = variables.find(variable => variable.name === "nested");
    assert(nested?.variablesReference > 0, "Expected an expandable sequence");
    const { variables: children } = await dap.request("variables", { variablesReference: nested.variablesReference });
    assert(children.some(variable => variable.value === "10"));
    const child = children.find(variable => variable.variablesReference > 0);
    assert(child, "Expected an expandable nested sequence");
    const { variables: numbers } = await dap.request("variables", { variablesReference: child.variablesReference });
    assert.deepEqual(numbers.map(variable => variable.value), ["20", "30"]);
    const watch = await dap.request("evaluate", { expression: "nested[2][1]", frameId: frames[0].id });
    assert.equal(watch.result, "20");
    const page = await dap.request("variables", {
        variablesReference: child.variablesReference, filter: "indexed", start: 1, count: 1
    });
    assert.deepEqual(page.variables.map(v => [v.name, v.value]), [["[2]", "30"]]);
    await dap.expectError("evaluate", { expression: "nested[0]" }, /index/i);
    await dap.expectError("evaluate", { expression: "abort(1)" }, /variable/i);

    await step(dap, "next", threadId);
    frames = await stackAt(dap, threadId, program, 7);
    await dap.expectError("variables", { variablesReference: nested.variablesReference }, /expired/i);
    const updated = await locals(dap, frames[0].id);
    assert.equal(updated.find(variable => variable.name === "local_value")?.value, "9");
    const evaluated = await dap.request("evaluate", { expression: "local_value", frameId: frames[0].id, context: "watch" });
    assert.equal(evaluated.result, "9");

    await step(dap, "stepIn", threadId);
    frames = await stackAt(dap, threadId, library, 4);
    assert.equal(frames.length, 3);
    assert.equal(frames[1].line, 7);
    assert.equal(path.resolve(frames[1].source.path).toLowerCase(), program.toLowerCase());
    assert.equal((await dap.request("evaluate", { frameId: frames[1].id, expression: "local_value" })).result, "9");
    assert.equal((await dap.request("evaluate", { frameId: frames[0].id, expression: "value" })).result, "9");
    await step(dap, "stepOut", threadId);
    await stackAt(dap, threadId, program, 8);
    await dap.request("continue", { threadId });
    await dap.event("terminated");
    assert.match(dap.stdout, /DAP_RESULT=10\r?\n/);
}

async function stoppedRun(dap, cwd, program, library) {
    await launch(dap, cwd, program, library, 4, true);
    const entry = await dap.event("stopped");
    assert.equal(entry.reason, "entry");
    await stackAt(dap, entry.threadId, program, 11);
    await dap.request("continue", { threadId: entry.threadId });
    const paused = await dap.event("stopped");
    assert.equal(paused.reason, "breakpoint");
    await stackAt(dap, paused.threadId, library, 4);
    await dap.request("disconnect", { terminateDebuggee: true });
}

async function loopRun(dap, cwd, program) {
    const file = path.join(cwd, "loop.ex");
    fs.writeFileSync(file, [
        "integer counter = 0",
        "while 1 do",
        "    counter += 1",
        "end while"
    ].join("\n"));
    await launch(dap, cwd, file, file, 3, false);
    const { threadId } = await dap.event("stopped");
    const source = { path: file };
    const cleared = await dap.request("setBreakpoints", { source, breakpoints: [] });
    assert.deepEqual(cleared.breakpoints, []);
    await dap.request("continue", { threadId });
    await dap.request("pause", { threadId });
    const paused = await dap.event("stopped");
    assert.equal(paused.reason, "pause");
    const count = await dap.request("evaluate", { expression: "counter" });
    assert(Number(count.result) > 0, count.result);
    await dap.request("continue", { threadId });
    const changed = await dap.request("setBreakpoints", { source, breakpoints: [{ line: 3 }] });
    assert(changed.breakpoints[0].verified);
    assert.equal((await dap.event("stopped")).reason, "breakpoint");
    await stackAt(dap, threadId, file, 3);
    await dap.request("terminate");
    await dap.event("terminated");
}

async function projectRun(dap, cwd) {
    const project = path.join(cwd, "projeto ação");
    const file = path.join(project, "src", "main.ex");
    const library = path.join(project, "extra includes");
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.mkdirSync(library);
    fs.writeFileSync(path.join(library, "params.e"), "public constant INITIAL = 42\n");
    fs.writeFileSync(file, [
        "include params.e",
        "integer counter = INITIAL",
        "atom fraction = -1.75",
        "sequence args = command_line()",
        "-- no trace event at this comment",
        "counter += 1",
        'printf(1, "%d:%s:%s\\n", {counter,args[3],args[4]})',
        'puts(2, "STDERR OK\\n")',
        "include std/io.e as io",
        "include std/os.e as os",
        'puts(1, "A" & {#C3})',
        "io:flush(1)",
        "os:sleep(0.05)",
        "puts(1, {#A7,#C3,#A3,'o',10})",
        "with warning += (not_used)",
        "integer unused_warning_name"
    ].join("\n"));
    await launch(dap, project, project, file, 6, true, {
        args: ["first item", "second"], includePaths: ["extra includes"]
    });
    const { threadId } = await dap.event("stopped");
    const { breakpoints } = await dap.request("setBreakpoints", {
        source: { path: file },
        breakpoints: [{ line: 5 }, { line: 0 }, { line: 900 }, { line: 6, condition: "counter" }]
    });
    assert.deepEqual(breakpoints.map(bp => bp.verified), [true, false, false, false]);
    assert.equal(breakpoints[0].line, 6);
    const frames = await dap.request("stackTrace", { threadId });
    if (frames.stackFrames[0].line !== 6) {
        await dap.request("continue", { threadId });
        assert.equal((await dap.event("stopped")).reason, "breakpoint");
    }
    await stackAt(dap, threadId, file, 6);
    const { scopes } = await dap.request("scopes", { frameId: 1 });
    const globals = scopes.find(scope => scope.name === "Globals");
    const { variables } = await dap.request("variables", { variablesReference: globals.variablesReference });
    assert.equal(variables.find(v => v.name === "counter").value, "42");
    assert.equal(variables.find(v => v.name === "fraction").value, "-1.75");
    const script = await dap.request("evaluate", { expression: "args[2]" });
    assert.equal(script.result.toLowerCase(), ('"' + file + '"').toLowerCase());
    assert.equal((await dap.request("evaluate", { expression: "args[3]" })).result, '"first item"');
    await dap.request("continue", { threadId });
    await dap.event("terminated");
    // Windows may interleave the two pipes between writes of one printf.
    assert.match(dap.stdout, /43:first item:second/);
    assert.match(dap.stdout, /Ação/);
    assert.match(dap.stderr, /STDERR OK/);
    assert.match(dap.stderr, /unused_warning_name/);
    assert.doesNotMatch(dap.output, /Press Enter|command_line\(\) overridden/);
}

async function recursiveRun(dap, cwd) {
    const file = path.join(cwd, "recursive.ex");
    fs.writeFileSync(file, [
        "function sum_down(integer n)",
        "    sequence pair = {n, n+1}",
        "    if n = 0 then",
        "        return 0",
        "    end if",
        "    integer total = sum_down(n-1)",
        "    return total + pair[1]",
        "end function",
        "integer answer",
        "answer = sum_down(3)",
        'printf(1, "SUM=%d\\n", answer)'
    ].join("\n"));
    await launch(dap, cwd, file, file, 4, false);
    const { threadId } = await dap.event("stopped");
    const frames = await stackAt(dap, threadId, file, 4);
    assert.equal(frames.length, 5);
    for (let i = 0; i < 4; i++) {
        assert.equal(frames[i].name, "sum_down");
        const frameId = frames[i].id;
        assert.equal((await dap.request("evaluate", { expression: "n", frameId })).result, String(i));
        assert.equal((await dap.request("evaluate", { expression: "pair[2]", frameId })).result, String(i + 1));
    }
    await step(dap, "stepOut", threadId);
    const caller = await stackAt(dap, threadId, file, 7);
    assert.equal(caller.length, 4);
    assert.equal((await dap.request("evaluate", { expression: "n" })).result, "1");
    await dap.request("continue", { threadId });
    await dap.event("terminated");
    assert.match(dap.stdout, /SUM=6/);
}

async function exampleRun(dap, cwd) {
    const file = path.join(cwd, "depuracao.ex");
    fs.copyFileSync(path.resolve(__dirname, "../examples/depuracao.ex"), file);
    await launch(dap, cwd, file, file, 11, false);
    for (const [index, name, total] of [["1", '"Caderno"', "0"], ["2", '"Caneta"', "24"]]) {
        const { threadId, reason } = await dap.event("stopped");
        assert.equal(reason, "breakpoint");
        await stackAt(dap, threadId, file, 11);
        for (const [expression, expected] of [["i", index], ["item[1]", name], ["total", total]]) {
            assert.equal((await dap.request("evaluate", { expression })).result, expected);
        }
        if (index === "2") {
            await step(dap, "stepIn", threadId);
            await stackAt(dap, threadId, file, 2);
            await step(dap, "stepOut", threadId);
            const returned = await stackAt(dap, threadId, file, 11);
            assert.equal(returned[0].name, "calcular_total");
            assert.equal((await dap.request("evaluate", { expression: "total" })).result, "36");
            assert.equal((await dap.request("evaluate", { expression: "item[1]" })).result, name);
        }
        await step(dap, "next", threadId);
        const frames = await stackAt(dap, threadId, file, 12);
        assert.equal(frames[0].name, "calcular_total");
        const values = await locals(dap, frames[0].id);
        assert.equal(values.find(v => v.name === "total").value, index === "1" ? "24" : "36");
        const item = values.find(v => v.name === "item");
        assert(item.value.includes(name), item.value);
        assert.match(item.value, /last value/);
        assert(item.presentationHint.attributes.includes("readOnly"));
        const contents = await dap.request("variables", { variablesReference: item.variablesReference });
        assert.equal(contents.variables[0].value, name);
        assert.equal((await dap.request("evaluate", { expression: "item[1]" })).result, name + " [last value]");
        await step(dap, "next", threadId);
        const after = await stackAt(dap, threadId, file, index === "1" ? 10 : 13);
        const nextLocals = await locals(dap, after[0].id);
        if (index === "1") {
            assert.equal(nextLocals.find(v => v.name === "item").value, "<unassigned>");
            assert.equal(nextLocals.find(v => v.name === "i").value, "2");
        } else {
            assert(!nextLocals.some(v => v.name === "i" || v.name === "item"));
            await dap.expectError("evaluate", { expression: "item" }, /variable/i);
        }
        await dap.request("continue", { threadId });
    }
    await dap.event("terminated");
    assert.match(dap.stdout, /Total = 36/);
}

async function returnFromBreakpoint(dap, cwd) {
    const file = path.join(cwd, "from-callee.ex");
    fs.copyFileSync(path.resolve(__dirname, "../examples/depuracao.ex"), file);
    await launch(dap, cwd, file, file, 2, false);
    for (const [name, total] of [['"Caderno"', "24"], ['"Caneta"', "36"]]) {
        const { threadId, reason } = await dap.event("stopped");
        assert.equal(reason, "breakpoint");
        const frames = await stackAt(dap, threadId, file, 2);
        assert.equal(frames[1].line, 11);
        assert.equal((await dap.request("evaluate", { frameId: frames[1].id, expression: "item[1]" })).result, name);
        if (total === "24") {
            await step(dap, "next", threadId);
            await stackAt(dap, threadId, file, 3);
            await step(dap, "next", threadId);
        } else {
            await step(dap, "stepOut", threadId);
        }
        const returned = await stackAt(dap, threadId, file, 11);
        assert.equal(returned.length, 2);
        assert.equal((await dap.request("evaluate", { expression: "item[1]" })).result, name);
        assert.equal((await dap.request("evaluate", { expression: "total" })).result, total);
        await dap.request("continue", { threadId });
    }
    await dap.event("terminated");
    assert.match(dap.stdout, /Total = 36/);
}

async function boundaryRun(dap, cwd) {
    const file = path.join(cwd, "block-scope.ex");
    fs.writeFileSync(file, [
        "for i = 1 to 2 do",
        "    sequence item = {i, i * 3}",
        "    item[2] += 1",
        "end for",
        "for j = 4 to 5 do",
        "    sequence item = {j, j * 3}",
        "    ? item",
        "end for",
        'puts(1, "OK\\n")'
    ].join("\n"));
    await launch(dap, cwd, file, file, 4, false);
    for (const [line, index, value] of [[4, 1, 4], [4, 2, 7], [8, 4, 12], [8, 5, 15]]) {
        const { threadId, reason } = await dap.event("stopped");
        assert.equal(reason, "breakpoint");
        await stackAt(dap, threadId, file, line);
        const { scopes } = await dap.request("scopes", { frameId: 1 });
        const globals = scopes.find(scope => scope.name === "Globals");
        const { variables } = await dap.request("variables", { variablesReference: globals.variablesReference });
        const items = variables.filter(v => v.name === "item");
        assert.equal(items.length, 1, JSON.stringify(variables));
        assert.equal(items[0].value, "{" + index + ", " + value + "} [last value]");
        if (index === 2) {
            await dap.request("setBreakpoints", { source: { path: file }, breakpoints: [{ line: 8 }] });
        }
        await dap.request("continue", { threadId });
    }
    await dap.event("terminated");
    assert.match(dap.stdout, /OK/);
}

async function runtimeError(dap, cwd) {
    const file = path.join(cwd, "runtime-error.ex");
    fs.writeFileSync(file, 'integer divisor = 0\n? 1 / divisor\n');
    await launch(dap, cwd, file, file, 2, false);
    const { threadId } = await dap.event("stopped");
    await dap.request("continue", { threadId });
    const result = await dap.event("exited");
    assert.notEqual(result.exitCode, 0);
    await dap.event("terminated");
    assert.match(dap.output, /runtime-error\.ex:2/i);
    assert.doesNotMatch(dap.output, /Press Enter/);
}

async function invalidRun(dap, cwd) {
    await initialize(dap);
    const broken = path.join(cwd, "broken.ex");
    const config = configuration(cwd, broken);
    await dap.expectError("launch", config, /not found/i);
    fs.writeFileSync(broken, "integer missing =\n");
    await dap.expectError("launch", { ...config, args: [3] }, /argument/i);
    await dap.expectError("launch", config, /broken\.ex/i);
    await dap.event("terminated");
}

async function runSession(cwd, check, program, library) {
    const dap = new DapClient(cwd);
    const timeout = setTimeout(() => {
        dap.fail(new Error("DAP session did not exit"));
        dap.child.kill();
    }, 45000);
    try {
        await check(dap, cwd, program, library);
        dap.child.stdin.end();
        assert.equal(await dap.closed, 0);
        assert.equal(dap.buffer.length, 0, "Partial DAP frame at end of stream");
        if (check === stoppedRun) assert(!dap.output.includes("DAP_RESULT="), "Debuggee resumed after disconnect");
    } catch (error) {
        if (dap.errors) console.error(dap.errors.trimEnd());
        if (dap.output) console.error(dap.output.trimEnd());
        const report = path.join(cwd, "ex.err");
        if (fs.existsSync(report)) console.error(fs.readFileSync(report, "utf8").split(/\r?\n/).slice(0, 8).join("\n"));
        throw error;
    } finally {
        clearTimeout(timeout);
        dap.child.kill();
        await dap.closed;
    }
}

async function test() {
    const cwd = fs.mkdtempSync(path.join(os.tmpdir(), "eu dap fixture "));
    try {
        const [program, library] = Object.keys(fixture).map(name => path.join(cwd, name));
        for (const [name, source] of Object.entries(fixture)) fs.writeFileSync(path.join(cwd, name), source);
        for (const check of [exampleRun, returnFromBreakpoint, boundaryRun, completedRun, stoppedRun,
            projectRun, loopRun, recursiveRun, runtimeError, invalidRun]) {
            await runSession(cwd, check, program, library);
            for (const [name, source] of Object.entries(fixture)) {
                assert.equal(fs.readFileSync(path.join(cwd, name), "utf8"), source, `Debugging changed ${name}`);
            }
        }
        console.log("DAP launch, project, breakpoints, stepping, variables, pause, output, errors and disconnect OK");
    } finally {
        fs.rmSync(cwd, { recursive: true, force: true });
    }
}

test().catch(error => {
    console.error(error);
    process.exitCode = 1;
});
