-- Bridge between std/unittest.e and editor test controllers. Discovery
-- reads source only. The runner reads structured entries from -log, never
-- the program's stdout, which may contain arbitrary text.
namespace testing

include std/get.e as literal
include std/io.e as io
include std/pretty.e as pretty
include std/search.e as search
include std/sequence.e as seq
include std/text.e as text
include coordinates.e as coords
include json.e
include language.e as lang
include lexer.e
include paths.e

constant assertions = {"test_equal", "test_not_equal", "test_true",
    "test_false", "test_pass", "test_fail"}

function display(sequence bytes)
    if not json:valid_utf8(bytes) then bytes = paths:utf8(bytes) end if
    if not json:valid_utf8(bytes) then return pretty:pretty_sprint(bytes, {0}) end if
    return bytes
end function

function case_label(sequence token)
    if not equal(token[lexer:KIND], "string") then return 0 end if
    sequence value = literal:value(token[lexer:TEXT])
    if value[1] != literal:GET_SUCCESS or not json:is_string(value[2]) then return 0 end if
    return display(value[2])
end function

-- Keep the file even if every label is computed inside a loop. The real
-- labels are supplied by the interpreter after the first run.
public function discover(sequence source)
    sequence parsed = lang:parse(source), includes = parsed[lang:INCLUDES]
    sequence aliases = {}
    for i = 1 to length(includes) do
        sequence name = text:lower(search:find_replace('\\', includes[i][lang:INCLUDE_NAME], '/'))
        if equal(name, "unittest.e") or search:ends("/unittest.e", name) then
            aliases = append(aliases, includes[i][lang:INCLUDE_ALIAS])
        end if
    end for
    if not length(aliases) then return json:NULL end if
    aliases = append(aliases, "unittest")

    sequence tokens = parsed[lang:TOKENS], code = {}, cases = {}, lines = coords:lines(source)
    for i = 1 to length(tokens) do
        if not equal(tokens[i][lexer:KIND], "comment") then code = append(code, tokens[i]) end if
    end for
    for i = 1 to length(code)-3 do
        sequence word = code[i][lexer:TEXT]
        if not find(word, assertions) or not equal(code[i+1][lexer:TEXT], "(") then continue end if
        if i > 1 then
            sequence previous = code[i-1][lexer:TEXT]
            if find(previous, {"procedure", "function", "type"}) and
                    (i = 2 or not equal(code[i-2][lexer:TEXT], "end")) then continue end if
            if equal(previous, ":") and (i < 3 or not find(code[i-2][lexer:TEXT], aliases)) then
                continue
            end if
        end if
        object name = case_label(code[i+2])
        if atom(name) or not find(code[i+3][lexer:TEXT], {",", ")"}) then continue end if
        sequence span = coords:span(source, lines, code[i][lexer:START], code[i+2][lexer:FINISH])
        cases = append(cases, json:obj({"name", name, "range", span}))
    end for
    return json:arr(cases)
end function

function readable(object value)
    return pretty:pretty_sprint(value, {2, 2, 1, 90, "%d", "%.15g"})
end function

public function report(sequence data)
    sequence entries = seq:split('\n' & data, "\nentry = ", 1), cases = {}
    integer failures = 0, complete = 0
    for i = 1 to length(entries) do
        sequence parsed = literal:value(entries[i])
        object record = parsed[2]
        if parsed[1] != literal:GET_SUCCESS or atom(record) or not length(record) then exit end if
        if equal(record[1], "file") then continue end if
        if equal(record[1], "summary") then
            if length(record) != 5 then exit end if
            complete = i = length(entries) and
                equal(record[2], length(cases)) and equal(record[3], failures) and
                equal(record[4], length(cases)-failures)
            exit
        end if
        integer failed = equal(record[1], "failed")
        if not failed and not equal(record[1], "passed") then exit end if
        if length(record) != 3+2*failed or not json:is_string(record[2]) or not atom(record[$]) then
            exit
        end if
        sequence fields = {"name", display(record[2]), "status", record[1],
            "duration", floor(record[$]*1000+0.5)}
        if failed then
            failures += 1
            fields &= {"expected", readable(record[3]), "actual", readable(record[4])}
        end if
        cases = append(cases, json:obj(fields))
    end for
    sequence flag = json:FALSE
    if complete then flag = json:TRUE end if
    return json:obj({"cases", json:arr(cases), "complete", flag})
end function

-- Separate short-lived processes keep discovery independent of an LSP
-- restart or a custom language server chosen by the user.
public procedure command(sequence mode)
    if equal(mode, "--discover-tests") then
        object input = gets(0)
        if atom(input) then abort(2) end if
        sequence decoded = json:decode(input)
        if not decoded[1] or not json:is_arr(decoded[2]) then abort(2) end if
        sequence sources = json:items(decoded[2]), results = {}
        for i = 1 to length(sources) do
            if not json:is_string(sources[i]) then abort(2) end if
            results = append(results, discover(sources[i]))
        end for
        puts(1, json:encode(json:arr(results)) & '\n')
    else
        object log_data = io:read_file("unittest.log")
        if atom(log_data) then log_data = "" end if
        puts(1, json:encode(report(log_data)) & '\n')
    end if
end procedure
