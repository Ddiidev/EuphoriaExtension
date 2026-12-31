// Exercise the actual byte stream, including fragmented frames and unsaved files.
const assert = require("assert").strict;
const { spawn } = require("child_process");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { pathToFileURL, fileURLToPath } = require("url");

const root = fs.mkdtempSync(path.join(os.tmpdir(), "eu projeto ~ + "));
// Windows short names contain '~'. Node can encode it as %7E while the
// server uses the literal character. Compare file targets, preserving case.
const uri = file => pathToFileURL(path.resolve(root, file)).href.replace(/~/g, "%7E");
const location = value => fileURLToPath(value);
const entry = uri("main.ex"), library = uri("number tools.e");
const td = uri => ({ textDocument: { uri } });
const at = (uri, line, character) => ({ ...td(uri), position: {line, character} });
const staging = path.join(root, "área temporária");
fs.mkdirSync(staging);
// The macOS temporary directory is often a symlink. Exercise this on
// other Unix hosts too, including the distinction between a snapshot
// and an error from a separate included file.
let temp = staging;
if (process.platform !== "win32") {
    temp = path.join(root, "temp-link");
    fs.symlinkSync(staging, temp, "dir");
}
const server = process.env.EUPHORIA_LSP_SERVER;
const child = spawn(server || process.env.EUI || "eui",
    server ? ["--stdio"] : ["-batch", path.resolve(__dirname, "../src/server.ex"), "--stdio"],
    { cwd: root, windowsHide: true, env: {...process.env, TEMP:temp, TMP:temp} });
const pending = new Map(), diagnostics = [];
let buffer = Buffer.alloc(0), next = 0;

function send(message) {
    const data = Buffer.from(typeof message === "string" ? message : JSON.stringify({jsonrpc:"2.0", ...message}));
    child.stdin.write("Content-Type: application/vscode-jsonrpc; charset=utf-8\r\ncontent-length: " + data.length + "\r\n\r\n");
    child.stdin.write(data.subarray(0, 3));
    child.stdin.write(data.subarray(3));
}
function request(method, params, id = ++next) {
    return new Promise((resolve, reject) => {
        pending.set(id, {resolve,reject});
        send({method,params,id});
    });
}
const query = (method, params) => request("textDocument/" + method, params);
const open = (uri,text) => send({method:"textDocument/didOpen", params:{textDocument:{uri,text,version:1}}});
const change = (uri,text,version=2) => send({method:"textDocument/didChange",
    params:{textDocument:{uri,version},contentChanges:[{text}]}});
child.stderr.on("data", b => process.stderr.write(b));
child.stdout.on("data", b => {
    buffer = Buffer.concat([buffer,b]);
    while (buffer.includes("\r\n\r\n")) {
        const start = buffer.indexOf("\r\n\r\n") + 4;
        const length = /^Content-Length: (\d+)\r\n\r\n$/.exec(buffer.toString("ascii",0,start));
        assert(length, "Invalid header " + buffer.toString("utf8",0,start));
        const end = start + Number(length[1]);
        if (buffer.length < end) break;
        const packet = JSON.parse(buffer.toString("utf8",start,end));
        buffer = buffer.subarray(end);
        assert.equal(packet.jsonrpc,"2.0");
        if (packet.method === "textDocument/publishDiagnostics") diagnostics.push(packet.params);
        else {
            const wait = pending.get(packet.id);
            assert(wait, "Unsolicited response " + packet.id);
            pending.delete(packet.id);
            if (packet.error) wait.reject(Object.assign(new Error(packet.error.message),packet.error));
            else wait.resolve(packet.result);
        }
    }
});
const closed = new Promise(resolve => child.on("close", code => {
    for (const wait of pending.values()) wait.reject(new Error("Server exited " + code));
    resolve(code);
}));

async function liveDiagnostics(installation) {
    const file = uri("live draft.ex");
    const named = "untitled:Untitled-1";
    const last = (file,version) => diagnostics.filter(p=>p.uri===file && p.version===version).pop();
    async function waitFor(file,version,code) {
        for (let i=0;i<100;i++) {
            const latest = last(file,version);
            if (latest && (!code || latest.diagnostics.some(d=>d.code===code))) return latest.diagnostics;
            await new Promise(resolve=>setTimeout(resolve,50));
        }
        throw new Error("Timed out waiting for " + code + " " + JSON.stringify(last(file,version)));
    }
    const prefix = "function subtotal(sequence item)\r\n    integer valor = item[2] * item[3]\r\n" +
        "    return valor\r\nend function\r\n\r\n";
    const wrong = '1 + "ola"';
    open(file, prefix + wrong);
    const [bad] = await waitFor(file,1,"0117");
    assert.equal(bad.severity,1);
    assert.deepEqual(bad.range,{start:{line:5,character:0},end:{line:5,character:1}});
    assert(bad.message.includes("?"));
    change(file,prefix + "? " + wrong);
    assert.deepEqual(await waitFor(file,2),[]);
    change(file,prefix + "    " + wrong,3);
    assert.equal((await waitFor(file,3,"0117"))[0].range.start.character,4);
    open(named,wrong);
    await waitFor(named,1,"0117");
    change(named,'sequence values =\n    1 + "ola"');
    assert.deepEqual(await waitFor(named,2),[]);
    console.log("LSP live expression diagnostics before save, at file open and in untitled buffers OK");
    if (installation) {
        const report = path.join(root,"ex.err");
        const marker = "A previous report must remain untouched.";
        fs.writeFileSync(report,marker);
        const sideEffect = path.join(root,"never-created.txt");
        const guard = 'close(open("' + sideEffect.replace(/\\/g,"/") + '","w"))\n';
        change(file,guard+"if 1\n    puts(1, \"yes\")\nend if\n",4);
        const [missing] = await waitFor(file,4,"0132");
        assert(missing.message.includes("then"));
        assert.deepEqual(missing.range,{start:{line:2,character:4},end:{line:2,character:8}});
        change(file,guard + 'sequence values = 1 + "ola"\n? values\n',5);
        assert.deepEqual(await waitFor(file,5),[]);
        const invalid = 'puts(1,"🌊") 1 + "ola"';
        change(named, invalid,3);
        const [caret] = await waitFor(named,3,"0117");
        assert.equal(caret.range.start.character,invalid.lastIndexOf("1"));
        assert.deepEqual(last(file,5).diagnostics,[]);
        assert(!fs.existsSync(sideEffect));
        assert(!fs.existsSync(fileURLToPath(file)));
        assert.equal(fs.readFileSync(report,"utf8"),marker);
        fs.unlinkSync(report);
        change(file,"integer broken =\n",6);
        assert((await waitFor(file,6,"0135"))[0].range.start.line===0);
        change(file,"integer broken =\n",7);
        change(file,"integer fixed = 1\n",8);
        change(named,"if 1 then\n? 1\n",4);
        await waitFor(named,4,"0132");
        assert.deepEqual(last(file,8).diagnostics,[]);
        assert(!diagnostics.some(d=>d.uri===file && d.version===7 && d.diagnostics.length));
        console.log("LSP eui -test diagnostics for missing then/end, EOF, UTF-16 and rapid edits OK");

        const configure = nativeSyntaxCheck => send({method:"workspace/didChangeConfiguration",
            params:{settings:{euphoriaLsp:{euphoriaDir:installation,nativeSyntaxCheck}}}});
        configure(false);
        const dependency = path.join(root,"local syntax.e");
        fs.writeFileSync(dependency,"public constant READY = 1\n");
        change(file,'include "local syntax.e"\nif READY\n    puts(1,"ok")\nend if\n',9);
        assert.deepEqual(await waitFor(file,9),[]);
        change(named,wrong,5);
        await waitFor(named,5,"0117");
        await new Promise(resolve=>setTimeout(resolve,1100));
        assert.deepEqual(last(file,9).diagnostics,[]);
        assert.deepEqual(fs.readdirSync(staging),[]);
        configure(true);
        assert.equal((await waitFor(file,9,"0132"))[0].range.start.line,2);

        // Errors belonging to the include must not move to the active file.
        fs.writeFileSync(dependency,"if 1\n    puts(1,\"bad include\")\nend if\n");
        change(file,'include "local syntax.e"\n? 1\n',10);
        const closedFile = uri("closed.ex");
        open(closedFile,"integer broken =\n");
        send({method:"textDocument/didClose",params:td(closedFile)});
        change(named,"integer broken =\n",6);
        await waitFor(named,6,"0135");
        assert.deepEqual(last(file,10).diagnostics,[]);
        assert(!diagnostics.some(d=>d.uri===closedFile && d.diagnostics.length));
        fs.unlinkSync(dependency);
        console.log("LSP live configuration, relative includes, separate reports and document close OK");
    }
    for (const doc of [file,named]) send({method:"textDocument/didClose",params:td(doc)});
}

async function test() {
    const installation = process.env.EUPHORIA_LSP_TEST_DIR;
    await assert.rejects(request("unknown",{}), {code:-32002});
    const malformed = new Promise((resolve,reject) => pending.set(null,{resolve,reject}));
    send("{");
    await assert.rejects(malformed,{code:-32700});
    const init = await request("initialize",{rootUri:uri("."),
        initializationOptions:{euphoriaDir:installation}},"start");
    const caps = init.capabilities;
    assert.equal(caps.positionEncoding,"utf-16");
    assert(caps.renameProvider.prepareProvider && caps.referencesProvider && caps.semanticTokensProvider.full);
    send({method:"initialized",params:{}});
    await assert.rejects(request("unknown",{}), {code:-32601});

    await liveDiagnostics(installation);
    const highlight = [
        "include std/console.e as con", "/* outer", "   /* nested */ still comment */",
        "public function sample(integer n)", '    return "🌊" & {#FF, 0b11, 0t17, 1.5e-3, .5} -- tail',
        "end function", 'sequence raw = x"FF', '00"', ""
    ];
    open(entry,highlight.join("\r\n"));
    const {data} = await query("semanticTokens/full",td(entry));
    const decoded = [];
    let line = 0, column = 0;
    for (let i=0; i<data.length; i+=5) {
        line += data[i];
        column = (data[i] ? 0 : column)+data[i+1];
        const kind = caps.semanticTokensProvider.legend.tokenTypes[data[i+3]];
        decoded.push(kind+" "+highlight[line].slice(column,column+data[i+2]));
    }
    for (const expected of ["string std/console.e","namespace con","comment /* outer",
        "comment    /* nested */ still comment */","keyword function","function sample","type integer",
        'string "🌊"',"number #FF","number 0b11","number 0t17","number 1.5e-3","number .5",
        "comment -- tail",'string x"FF','string 00"']) assert(decoded.includes(expected),expected);
    change(entry,"-- updated");
    assert.deepEqual((await query("semanticTokens/full",td(entry))).data,[0,0,10,0,0]);

    const libText = ["namespace numbers","public function scaled(sequence values, integer factor = 2)",
        "    return values * factor","end function","procedure internal()","end procedure",""].join("\n");
    fs.writeFileSync(fileURLToPath(library),libText);
    const text = ['include "number tools.e" as n',"function demo(integer visible)",
        "    integer local_var = 1",'    ? "🌊" & n:scaled({1, 2}, visible)',"    return local_var",
        "end function","n:","loc",""].join("\n");
    change(entry,text,3);
    const def = await query("definition",at(entry,3,18));
    assert.equal(location(def[0].uri),location(library));
    assert.equal(def[0].range.start.line,1);
    const sig = (await query("signatureHelp",at(entry,3,29))).signatures[0];
    assert.equal(sig.activeParameter,1);
    assert.equal(sig.parameters[1].label,"integer factor = 2");
    const labels = (await query("completion",at(entry,6,2))).items.map(i => i.label);
    assert(labels.includes("scaled") && !labels.includes("internal"));
    assert(!(await query("completion",at(entry,7,3))).items.some(i => i.label==="local_var"));
    assert.equal((await query("documentSymbol",td(entry)))[0].name,"demo");
    assert.equal((await query("hover",at(entry,4,15))).contents.value,"integer local_var");
    assert.equal(location((await query("definition",at(entry,0,15))).uri),location(library));

    const hover = async pos => (await query("hover",pos))?.contents;
    const docsFile = uri("documentação.ex");
    const comment = "calcular_total() será chamado no final do arquivo, mas você pode chamá-lo de qualquer lugar.";
    const routine = "procedure calcular_total()\r\nend procedure\r\n\r\ncalcular_total()";
    open(docsFile,"-- " + comment + "\r\n" + routine);
    const documented = {kind:"plaintext", value:"procedure calcular_total()\n\n" + comment};
    assert.deepEqual(await hover(at(docsFile,1,14)), documented);
    assert.deepEqual(await hover(at(docsFile,4,4)), documented);
    assert.equal(await hover(at(docsFile,0,8)), undefined);
    change(docsFile,"-- descrição 🌊\r\n-- segunda linha\r\n" + routine);
    assert.equal((await hover(at(docsFile,5,1))).value,"procedure calcular_total()\n\ndescrição 🌊\nsegunda linha");
    change(docsFile,"-- detached\n\n" + routine,3);
    assert.equal((await hover(at(docsFile,5,4))).value,"procedure calcular_total()");
    const scaledHeader = "function scaled(sequence values, integer factor = 2)";
    const scaledCall = at(entry,3,18);
    const withComment = s => libText.replace("public function","-- " + s + "\npublic function");
    fs.writeFileSync(fileURLToPath(library),withComment("Dados do disco."));
    assert.equal((await hover(scaledCall)).value,scaledHeader + "\n\nDados do disco.");
    open(library,withComment("Edição sem salvar."));
    assert.equal((await hover(scaledCall)).value,scaledHeader + "\n\nEdição sem salvar.");
    change(library,libText);
    assert.equal((await hover(scaledCall)).value,scaledHeader);
    send({method:"textDocument/didClose",params:td(library)});
    fs.writeFileSync(fileURLToPath(library),libText);
    assert.equal((await hover(scaledCall)).value,scaledHeader);
    const callable = uri("callable.ex");
    open(callable, [
        "-- Requires a positive value.", "public type positive(integer v)", "    return v > 0", "end type",
        "-- Replacement", "override function length(object x)", "    return 0", "end function",
        "? positive(2)", "? length(3)", "procedure use_local(integer positive)", "    ? positive", "end procedure"
    ].join("\n"));
    assert.equal((await hover(at(callable,8,5))).value,"type positive(integer v)\n\nRequires a positive value.");
    assert.equal((await hover(at(callable,9,5))).value,"function length(object x)\n\nReplacement");
    assert.equal((await hover(at(callable,11,8))).value,"integer positive");
    console.log("LSP hover on declarations, calls, includes, live edits and shadowed names OK");

    const second = uri("ação #2.ex");
    fs.writeFileSync(fileURLToPath(second),['include "number tools.e" as other',
        "other:scaled({2},3)",'-- scaled', '? "scaled"',"function f(integer scaled)",
        "    return scaled","end function"].join("\n"));
    const use = at(entry,3,18);
    const refs = await query("references",{...use,context:{includeDeclaration:false}});
    assert.deepEqual(refs.map(r=>location(r.uri)).sort(),[entry,second].map(location).sort());
    assert.equal((await query("prepareRename",use)).start.character,15);
    const {changes} = await query("rename",{...use,newName:"resize"});
    assert.deepEqual(Object.keys(changes).map(location).sort(),[entry,second,library].map(location).sort());
    const edits = new Map(Object.entries(changes).map(([url, list]) => [location(url), list]));
    assert.deepEqual(edits.get(location(second)).map(e=>e.range.start.line),[1]);
    assert.equal(edits.get(location(library))[0].newText,"resize");
    await assert.rejects(query("rename",{...use,newName:"end"}),{code:-32602});
    await assert.rejects(query("rename",{...use,newName:"internal"}),{code:-32602});
    const local = await query("rename",{...at(entry,4,15),newName:"total"});
    assert.deepEqual(local.changes[entry].map(e=>e.range.start.line),[2,4]);
    open(library,"\n"+libText);
    assert.equal((await query("definition",use))[0].range.start.line,2);
    send({method:"textDocument/didClose",params:td(library)});
    assert.equal((await query("definition",use))[0].range.start.line,1);
    const blocks = uri("blocks.ex");
    open(blocks, [
        "procedure check(integer flag)",
        "  if flag then", "    integer value = 1", "    ? value",
        "  else", "    integer value = 2", "    ? value", "  end if",
        "  for x = 1 to 3 do", "    ? x", "  end for", "  ? x", "end procedure"
    ].join("\n"));
    const blockEdit = await query("rename",{...at(blocks,3,7),newName:"_changed"});
    assert.deepEqual(blockEdit.changes[blocks].map(e=>e.range.start.line),[2,3]);
    assert.equal((await query("definition",at(blocks,6,7)))[0].range.start.line,5);
    assert.deepEqual(await query("definition",at(blocks,11,4)),[]);
    assert.equal((await query("definition",at(blocks,9,6)))[0].range.start.line,8);

    const extra = path.join(root,"extra");
    fs.mkdirSync(extra);
    fs.writeFileSync(path.join(root,"eu.cfg"),'-i "extra"\n');
    fs.writeFileSync(path.join(extra,"deep.e"),"public constant DEEP = 2\nglobal integer forwarded = 3\n");
    fs.writeFileSync(path.join(root,"bridge.e"),"public include deep.e\n");
    fs.writeFileSync(path.join(root,"hidden.e"),"include deep.e\n");
    const imports = uri("imports.ex");
    open(imports, "include bridge.e\n? DEEP\n");
    assert.equal(location((await query("definition",at(imports,1,3)))[0].uri),location(uri("extra/deep.e")));
    change(imports, "include hidden.e\n? forwarded\nwithout indirect_includes\n? forwarded\n");
    assert.equal(location((await query("definition",at(imports,1,3)))[0].uri),location(uri("extra/deep.e")));
    assert.deepEqual(await query("definition",at(imports,3,3)),[]);
    change(entry,"sequence changed = {1\n",4);
    assert.equal((await query("documentSymbol",td(entry)))[0].name,"changed");
    assert(diagnostics.some(p=>p.uri===entry && p.version===4 && p.diagnostics[0]?.severity===1));
    console.log("RPC, UTF-16, tokens, includes, scope, signatures, diagnostics, references and rename OK");

    if (installation) {
        const file = path.join(installation,"demo","ascii.ex"), demo = uri(file);
        const ascii = fs.readFileSync(file,"utf8");
        const row = ascii.split(/\r?\n/).findIndex(l=>l.startsWith("text_rows("));
        assert(row>=0);
        open(demo,ascii);
        assert((await query("definition",at(demo,row,4)))[0].uri.endsWith("/console.e"));
        change(entry,"text_ro",5);
        const items = (await query("completion",at(entry,0,7))).items;
        assert.equal(items.find(i=>i.label==="text_rows").textEdit.newText,"include std/console.e\ntext_rows");
        console.log("Installed Euphoria demo and auto-include OK");
    }
    change(entry,"--" + "á".repeat(80000) + "\ninteger last = 1",6);
    assert.equal((await query("documentSymbol",td(entry)))[0].name,"last");
    assert.equal(await request("shutdown",null),null);
    send({method:"exit"});
    child.stdin.end();
    assert.equal(await closed,0);
    assert.equal(buffer.length,0);
    assert.deepEqual(fs.readdirSync(staging),[]);
    fs.rmSync(root,{recursive:true,force:true});
}
const timer = setTimeout(()=>child.kill(),60000);
test().catch(error=>{
    child.kill();
    console.error(error,root);
    const log = path.join(root,"ex.err");
    if (fs.existsSync(log)) console.error(fs.readFileSync(log,"utf8").slice(0,900));
    process.exitCode = 1;
}).finally(()=>clearTimeout(timer));
