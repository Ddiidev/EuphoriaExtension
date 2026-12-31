// Use the same runners as the extension, including the actual Euphoria log.
const assert = require("assert").strict;
const fs = require("fs");
const os = require("os");
const path = require("path");
const {createRunner} = require("../editors/vscode/testRunner");
const runner = createRunner(process.env.EUPHORIA_LSP_SERVER);
const sdk = {euphoriaDir:process.env.EUPHORIA_LSP_TEST_DIR};
const sample = path.resolve(__dirname, "../examples/t_subtotal.e");
const source = fs.readFileSync(sample, "utf8");

async function test(dir) {
    const file = path.join(dir, "t_checkout.e");
    const seen = path.join(dir, "side-effect.txt").replace(/\\/g, "/");
    const program = [
        "include std/unittest.e as ut",
        'close(open("' + seen + '", "w"))',
        "-- test_fail(\"comment\")",
        'sequence text = "test_true(\\"not code\\", 0)"',
        '/* test_fail("block") */',
        '/*🌊*/ ut:test_equal("Ação", 24, 24)',
        'ut:test_equal(',
        '    "repeated", {1,2}, {1,3})',
        'ut:test_pass("repeated")',
        'for i = 1 to 2 do',
        '    ut:test_true(sprintf("case %d", i), i > 0)',
        'end for',
        'ut:test_report()'
    ].join("\r\n");
    fs.writeFileSync(file,program);
    const [basic, cases, untouched, dynamic] = await runner.discover([source, program,
        '-- include std/unittest.e\ntest_equal("not a suite", 1, 1)',
        'include std/unittest.e\ntest_pass("prefix" & suffix)\ntest_report()']);
    assert(!fs.existsSync(seen));
    assert.equal(basic.length,3);
    assert.deepEqual(cases.map(item=>item.name),["Ação","repeated","repeated"]);
    assert.deepEqual(cases[0].range.start,{line:5,character:10});
    assert.equal(cases[1].range.end.line,7);
    assert.equal(untouched,null);
    assert.deepEqual(dynamic,[]);
    console.log("Discovery without execution, comments, aliases, UTF-16, multiline and computed names OK");

    const before = path.join(dir,"unittest.log");
    const previous = path.join(dir,"ex.err");
    fs.writeFileSync(before,"previous report");
    fs.writeFileSync(previous,"previous error");
    const result = await runner.run(file,sdk);
    assert(fs.existsSync(seen));
    assert.equal(result.code,1,result.stderr);
    assert(result.complete,JSON.stringify(result));
    assert.deepEqual(result.cases.map(item=>item.name),["Ação","repeated","repeated","case 1","case 2"]);
    assert.deepEqual(result.cases.map(item=>item.status),["passed","failed","passed","passed","passed"]);
    assert.equal(result.cases[1].expected,"{1,2}");
    assert.equal(result.cases[1].actual,"{1,3}");
    assert(result.cases.every(item=>item.duration>=0));

    const success = await runner.run(sample,sdk);
    assert.equal(success.code,0,success.stderr);
    assert(success.complete && success.cases.length===3 && success.cases.every(item=>item.status==="passed"));
    fs.writeFileSync(file,'include std/unittest.e\ninteger invalid =\n');
    const broken = await runner.run(file,sdk);
    assert(broken.code && !broken.complete && broken.error.includes("t_checkout.e"),JSON.stringify(broken));
    fs.writeFileSync(file,'include std/unittest.e\ntest_pass("no report")\n');
    const incomplete = await runner.run(file,sdk);
    assert(!incomplete.complete && incomplete.cases.length===1);
    assert.equal(fs.readFileSync(before,"utf8"),"previous report");
    assert.equal(fs.readFileSync(previous,"utf8"),"previous error");
    console.log("Real eui runs, individual results, expected/actual, syntax error, missing summary and isolation OK");
}
const temp = fs.mkdtempSync(path.join(os.tmpdir(),"eu testes + "));
test(temp).catch(error=>{console.error(error);process.exitCode=1;})
    .finally(()=>fs.rmSync(temp,{recursive:true,force:true,maxRetries:5}));
