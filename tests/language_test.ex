include std/unittest.e
include ../src/language.e as lang

function by_name(sequence symbols, sequence name)
    for index = 1 to length(symbols) do
        if equal(symbols[index][lang:SYMBOL_NAME], name) then
            return symbols[index]
        end if
    end for
    return repeat(0, lang:SYMBOL_HEADER_TOKEN)
end function

constant sample = "#!eui\r\n" &
    "namespace numbers\r\n" &
    "without indirect_includes\r\n" &
    "public include \"number tools.e\" as n\r\n" &
    "include std/console.e as console\r\n" &
    "global constant FIRST = {1, 2},\r\n" &
    "    SECOND = 2\r\n" &
    "type digit(integer value)\r\n    return value >= 0\r\nend type\r\n" &
    "public function scaled(sequence values = {1, 3}, n:digit factor = 2)\r\n" &
    "    n:digit local_var = values[1], other = factor\r\n" &
    "    for count = 1 to 2 do\r\n    end for\r\n" &
    "    return local_var\r\nend function\r\n" &
    "with indirect_includes\r\n" &
    "export integer outside\r\n"

sequence parsed = lang:parse(sample)
sequence symbols = parsed[lang:SYMBOLS], includes = parsed[lang:INCLUDES]
sequence scaled = by_name(symbols, "scaled"), factor = by_name(symbols, "factor")
sequence other = by_name(symbols, "other"), outside = by_name(symbols, "outside")
sequence counter = by_name(symbols, "count"), second = by_name(symbols, "SECOND"), digit_type = by_name(symbols, "digit")

test_equal("namespace", "numbers", parsed[lang:NAMESPACE_NAME])
test_equal("quoted public include and bare private include", {
    {"number tools.e", "n", "public"}, {"std/console.e", "console", "private"}
}, {
    {includes[1][1], includes[1][4], includes[1][5]}, {includes[2][1], includes[2][4], includes[2][5]}
})
test_equal("include byte range", "\"number tools.e\"", sample[includes[1][2]..includes[1][3] - 1])
test_equal("directives change indirect visibility", {
    {match("without indirect_includes", sample), 0}, {match("with indirect_includes", sample), 1}
}, parsed[lang:INDIRECT_CHANGES])
test_equal("nested sequence default stays a single parameter", {"sequence values = {1, 3}", "n:digit factor = 2"},
    scaled[lang:SYMBOL_PARAMETERS])
test_equal("routine display signature", "function scaled(sequence values = {1, 3}, n:digit factor = 2)",
    scaled[lang:SYMBOL_DETAIL])
test_equal("parameter kind and type", {"parameter", "n:digit factor"},
    {factor[lang:SYMBOL_KIND], factor[lang:SYMBOL_DETAIL]})
test_equal("local range includes whole routine", {match("public function scaled", sample),
    match("end function", sample) + length("end function")}, other[lang:SCOPE_START..lang:SCOPE_FINISH])
test_equal("same scope for parameters and variables", factor[lang:SCOPE_START..lang:SCOPE_FINISH],
    other[lang:SCOPE_START..lang:SCOPE_FINISH])
test_equal("loop variable", "for count", counter[lang:SYMBOL_DETAIL])
test_equal("global multiline constant detail", "constant SECOND", second[lang:SYMBOL_DETAIL])
test_equal("type declaration", "type", digit_type[lang:SYMBOL_KIND])
test_equal("export declaration outside routine", {"export", 0, 0}, outside[lang:SYMBOL_VISIBILITY..lang:SCOPE_FINISH])
test_equal("valid fixture has no diagnostics", {}, parsed[lang:PROBLEMS])

sequence incomplete = lang:parse("sequence changed = {1\r\n\"oops\r\n] /* unfinished")
test_equal("lexical and bracket diagnostics", {
    {24, 25, "Unclosed literal"}, {33, 35, "Unclosed block comment"},
    {31, 32, "Unexpected closing delimiter"}, {20, 21, "Expected '}'"}
}, incomplete[lang:PROBLEMS])
test_equal("incomplete initializer retains declaration", "changed", incomplete[lang:SYMBOLS][1][lang:SYMBOL_NAME])

constant wave = {#F0, #9F, #8C, #8A}
sequence highlight_sample = "? \"" & wave & "\" + 0b11\r\n/* outer\r\n /* nested */ end */\r\nx\"FF\r\n00\""
test_equal("semantic token deltas use UTF-16 and exclude CRLF", {
    0, 0, 1, 8, 0,
    0, 2, 4, 1, 0,
    0, 5, 1, 8, 0,
    0, 2, 4, 2, 0,
    1, 0, 8, 0, 0,
    1, 0, 20, 0, 0,
    1, 0, 4, 1, 0,
    1, 0, 3, 1, 0
}, lang:semantic(highlight_sample, lang:parse(highlight_sample)))

sequence include_sample = "include std/console.e as con"
test_equal("include paths highlighted as a single string", {
    0, 0, 7, 3, 0, 0, 8, 13, 1, 0, 0, 14, 2, 3, 0, 0, 3, 3, 5, 0
}, lang:semantic(include_sample, lang:parse(include_sample)))

test_equal("empty source", {{}, {}, {}, {}, "", {}}, lang:parse(""))
function docs_for(sequence source, sequence name = "example")
    sequence result = lang:parse(source)
    return lang:documentation(source, result, by_name(result[lang:SYMBOLS], name))
end function

constant sample_procedure = "procedure example()\nend procedure\n"
test_equal("first declaration without comments", "", docs_for(sample_procedure))
test_equal("single comment above a procedure", "Run once.", docs_for("-- Run once.\n" & sample_procedure))
test_equal("adjacent lines, blank paragraph, CRLF, tabs and BOM", "First\nSecond\n\nLast",
    docs_for({#EF,#BB,#BF} & "  -- First\r\n\t--Second\r\n--\r\n-- Last  \r\n  public " & sample_procedure))
test_equal("multiline signature with visibility", "Scale values.",
    docs_for("-- Scale values.\nglobal function example(\n    integer n)\n    return n * 2\nend function"))
test_equal("block with decorated lines", "First line\nSecond line",
    docs_for("/**\r\n * First line\r\n * Second line\r\n */\r\nexport " & sample_procedure))
test_equal("one-line block", "Run", docs_for("/* Run */\n" & sample_procedure))
test_equal("empty comments", "", docs_for("-- \n/**/\n" & sample_procedure))
test_equal("real blank line stops the group", "Nearest", docs_for("-- Earlier\n  \n-- Nearest\n" & sample_procedure))
test_equal("blank before header", "", docs_for("-- Unrelated\n\t \n" & sample_procedure))
test_equal("trailing comment", "", docs_for("integer x = 1 -- unrelated\n" & sample_procedure))
test_equal("trailing block", "", docs_for("integer x = 1 /* unrelated */\n" & sample_procedure))
test_equal("no shebang documentation", "", docs_for("#!eui\n" & sample_procedure))
test_equal("comment marker inside a string", "", docs_for("sequence s = \"-- unrelated\"\n" & sample_procedure))
test_equal("documentation on second routine only", "Second",
    docs_for("procedure first()\nend procedure -- unrelated\n-- Second\n" & sample_procedure))
test_equal("no documentation on variables", "", docs_for("-- local\ninteger example = 0"))
test_equal("no documentation on parameters", "", docs_for("-- routine\nprocedure test(integer example)\nend procedure"))

function problems_for(sequence source)
    sequence result = lang:parse(source)
    return result[lang:PROBLEMS]
end function

sequence lonely = problems_for("end function\r\n    1 + \"ola\"")
test_equal("bare expression at a statement boundary", {1,19,20,"0117"},
    {length(lonely),lonely[1][1],lonely[1][2],lonely[1][4]})
test_equal("literal at file start", 1, length(problems_for("1 + \"ola\"")))
test_equal("procedure body cannot be a literal", 1,
    length(problems_for("procedure bad()\n    \"text\"\nend procedure")))
test_equal("several independent expressions", 2, length(problems_for("1\n2")))
test_equal("arithmetic with a sequence can be displayed", {}, problems_for("? 1 + \"ola\""))
test_equal("arithmetic with a sequence can be assigned", {}, problems_for("sequence s = 1 + \"ola\""))
test_equal("continued expression after operator or comment", {},
    problems_for("sequence s = -- split\n    1 +\n    \"ola\""))
test_equal("continued expression after return", {},
    problems_for("function test()\n    return\n        1 + \"ola\"\nend function"))
test_equal("multiline arguments, indexes, aggregates and conditions", {},
    problems_for("if\n 1 then\n puts(\n  1,\n  {65,\n   66}\n )\nend if\n? items[\n 2]"))
test_equal("comments and literals do not become statements", {},
    problems_for("-- 1 + \"ola\"\n/*\n 1 + \"ola\"\n*/\nsequence s = " & 96 & "abc\n1 + \"ola\"\n" & 96))
test_equal("inactive branches are left to the interpreter", {},
    problems_for("ifdef NOT_DEFINED then\n1 + \"ola\"\nend ifdef\n? 2"))
test_equal("check resumes after the conditional", 1,
    length(problems_for("ifdef NOT_DEFINED then\n? 1\nend ifdef\n1 + \"ola\"")))
test_report()
