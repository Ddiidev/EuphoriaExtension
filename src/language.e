namespace lang

include std/map.e as map
include std/search.e as search
include std/sequence.e as seq
include std/text.e as text
include std/sort.e as sorting
include euphoria/keywords.e as vocabulary
include lexer.e as lexer

public constant legend = {
    "comment", "string", "number", "keyword", "type", "namespace", "function", "variable", "operator"
}

public constant keywords = vocabulary:keywords & {"elsifdef"}, builtins = vocabulary:builtins

-- All parser offsets are 1-based UTF-8 byte positions with exclusive end positions.
-- File-level symbols use zero for both scope positions.
public enum TOKENS, SYMBOLS, INCLUDES, PROBLEMS, NAMESPACE_NAME, INDIRECT_CHANGES
public enum SYMBOL_NAME, SYMBOL_START, SYMBOL_FINISH, SYMBOL_KIND, SYMBOL_VISIBILITY,
    SCOPE_START, SCOPE_FINISH, SYMBOL_DETAIL, SYMBOL_PARAMETERS, SYMBOL_HEADER_TOKEN
public enum INCLUDE_NAME, INCLUDE_START, INCLUDE_FINISH, INCLUDE_ALIAS, INCLUDE_VISIBILITY

constant OPEN = {"(", "[", "{"}, CLOSE = {")", "]", "}"}

function word_at(sequence code, integer index)
    if index <= length(code) then
        return code[index][lexer:TEXT]
    end if
    return ""
end function

function named(sequence code, integer index)
    if index > length(code) or not equal(code[index][lexer:KIND], "identifier") then
        return 0
    end if
    return not find(code[index][lexer:TEXT], keywords)
end function

function begins_line(sequence source, integer start, integer line_start)
    if start >= line_start + 3 and equal(source[line_start..line_start + 2], {239, 187, 191}) then
        line_start += 3
    end if
    for index = line_start to start - 1 do
        if not lexer:whitespace(source[index]) then
            return 0
        end if
    end for
    return 1
end function

-- Keep documentation out of the symbol index. Only a hover needs the text.
function standalone_comment(sequence source, sequence token, integer following)
    if not equal(token[lexer:KIND], "comment") or token[lexer:TEXT][1] = '#' then
        return 0
    end if
    integer first = token[lexer:START], line_start = 1
    if first > 1 then
        line_start = search:rfind('\n', source, first - 1) + 1
    end if
    if not begins_line(source, first, line_start) then return 0 end if

    -- Exactly one line break separates a comment from the next comment or header.
    integer breaks = 0
    for i = token[lexer:FINISH] to following - 1 do
        if source[i] = '\n' then
            breaks += 1
        elsif not lexer:whitespace(source[i]) then
            return 0
        end if
    end for
    return breaks = 1
end function

function comment_text(sequence raw)
    if raw[1] = '-' then
        return text:trim(raw[3..$])
    end if
    sequence lines = seq:split(raw[3..$-2], '\n')
    for i = 1 to length(lines) do
        sequence line = text:trim(lines[i])
        if equal(line, "*") or search:begins("* ", line) then
            line = text:trim_head(line[2..$])
        end if
        lines[i] = line
    end for
    return text:trim(seq:join(lines, '\n'))
end function

public function documentation(sequence source, sequence parsed, sequence sym)
    integer header = sym[SYMBOL_HEADER_TOKEN], first = header
    sequence tokens = parsed[TOKENS]
    while first > 1 and standalone_comment(source, tokens[first-1], tokens[first][lexer:START]) do
        first -= 1
    end while
    sequence lines = {}
    for i = first to header - 1 do
        lines = append(lines, comment_text(tokens[i][lexer:TEXT]))
    end for
    return text:trim(seq:join(lines, '\n'))
end function

function normalized_space(sequence value)
    sequence result = ""
    integer gap = 0
    for index = 1 to length(value) do
        if lexer:whitespace(value[index]) then
            gap = length(result) > 0
        else
            if gap then
                result &= ' '
            end if
            result &= value[index]
            gap = 0
        end if
    end for
    return result
end function

function symbol(sequence name_token, sequence kind, sequence visibility, sequence detail)
    return {name_token[lexer:TEXT], name_token[lexer:START], name_token[lexer:FINISH],
        kind, visibility, 0, 0, detail, {}, 0}
end function

function include_at(sequence source, sequence code, integer first, integer line_end, sequence visibility)
    if first > length(code) or code[first][lexer:START] >= line_end then
        return {}
    end if
    sequence token = code[first], name, alias = ""
    integer start = token[lexer:START], finish = token[lexer:FINISH]
    if equal(token[lexer:KIND], "string") and source[start] = '"' then
        if finish <= start + 1 or finish > line_end or source[finish - 1] != '"' then
            return {}
        end if
        name = source[start + 1..finish - 2]
    else
        finish = start
        while finish < line_end and not lexer:whitespace(source[finish]) do
            finish += 1
        end while
        name = source[start..finish - 1]
    end if
    while first <= length(code) and code[first][lexer:START] < finish do
        first += 1
    end while
    if equal(word_at(code, first), "as") and named(code, first + 1) and code[first + 1][lexer:START] < line_end then
        alias = code[first + 1][lexer:TEXT]
    end if
    return {name, start, finish, alias, visibility}
end function

function delimiter_pair(sequence code, integer start)
    sequence stack = {}
    for index = start to length(code) do
        sequence word = code[index][lexer:TEXT]
        integer opening = find(word, OPEN), closing = find(word, CLOSE)
        if opening then
            stack &= opening
        elsif closing then
            if not length(stack) or stack[$] != closing then
                return 0
            end if
            stack = stack[1..$ - 1]
            if not length(stack) then
                return index
            end if
        end if
    end for
    return 0
end function

function type_name_end(sequence code, integer first)
    if equal(word_at(code, first + 1), ":") and named(code, first + 2) then
        return first + 2
    end if
    return first
end function

function read_parameters(sequence source, sequence code, integer start, integer finish)
    sequence labels = {}, parameters = {}
    integer first = start, depth = 0
    for index = start to finish do
        sequence word = code[index][lexer:TEXT]
        if index = finish or (depth = 0 and equal(word, ",")) then
            if index > first then
                integer label_start = code[first][lexer:START]
                integer label_finish = code[index - 1][lexer:FINISH]
                labels = append(labels, normalized_space(source[label_start..label_finish - 1]))
                integer type_end = type_name_end(code, first)
                integer name_index = type_end + 1
                if name_index < index and named(code, name_index) then
                    sequence spelling = source[label_start..code[type_end][lexer:FINISH] - 1]
                    sequence name_token = code[name_index]
                    parameters = append(parameters, symbol(name_token, "parameter", "private",
                        normalized_space(spelling) & ' ' & name_token[lexer:TEXT]))
                end if
            end if
            first = index + 1
        elsif find(word, OPEN) then
            depth += 1
        elsif find(word, CLOSE) then
            depth -= 1
        end if
    end for
    return {labels, parameters}
end function

function declarations(sequence source, sequence code, integer first, sequence type_name,
        sequence kind, sequence visibility)
    sequence found = {}, stack = {}
    integer expects_name = 1
    for index = first to length(code) do
        sequence token = code[index], word = token[lexer:TEXT]
        if not expects_name and not length(stack) and
                find('\n', source[code[index - 1][lexer:FINISH]..token[lexer:START] - 1]) then
            exit
        end if
        if expects_name then
            if not named(code, index) then
                exit
            end if
            found = append(found, symbol(token, kind, visibility, type_name & ' ' & word))
            expects_name = 0
        end if
        if equal(type_name, "for") then
            exit
        end if
        integer opening = find(word, OPEN), closing = find(word, CLOSE)
        if opening then
            stack &= opening
        elsif closing and length(stack) and stack[$] = closing then
            stack = stack[1..$ - 1]
        elsif not length(stack) and equal(word, ",") then
            expects_name = 1
        end if
    end for
    return found
end function

function complete_scope(sequence symbols, integer routine_index, integer start, integer finish)
    for index = routine_index + 1 to length(symbols) do
        symbols[index][SCOPE_START] = start
        symbols[index][SCOPE_FINISH] = finish
    end for
    return symbols
end function

-- Narrow routine scope where a nearer lexical block owns a declaration.
-- Sibling branches may legitimately declare the same name.
function block_scopes(sequence code, sequence symbols, integer eof)
    sequence stack = {}
    integer next_symbol = 1, previous_end = 0
    for i = 1 to length(code) do
        sequence word = code[i][lexer:TEXT]
        integer at = code[i][lexer:START]
        if previous_end then
            previous_end = 0
            continue
        end if
        if equal(word,"end") then
            previous_end = 1
            if not length(stack) or not equal(stack[$][1],word_at(code,i+1)) then continue end if
        elsif find(word,{"if","for","loop","while","switch"}) then
            stack = append(stack,{word,at,next_symbol})
        elsif length(stack) and ((find(word,{"else","elsif"}) and equal(stack[$][1],"if"))
                or (equal(word,"case") and equal(stack[$][1],"switch"))) then
            -- Close the current branch, keeping its enclosing block.
        else
            word = ""
        end if
        if length(stack) and find(word,{"end","else","elsif","case"}) then
            for j = stack[$][3] to next_symbol-1 do
                if symbols[j][SCOPE_START] = stack[$][2] then symbols[j][SCOPE_FINISH] = at end if
            end for
            if equal(word,"end") then
                stack = stack[1..$-1]
            else
                stack[$] = {stack[$][1],at,next_symbol}
            end if
        end if
        while next_symbol <= length(symbols) and symbols[next_symbol][SYMBOL_START] <= at do
            if length(stack) and stack[$][2] >= symbols[next_symbol][SCOPE_START] then
                symbols[next_symbol][SCOPE_START] = stack[$][2]
                if not symbols[next_symbol][SCOPE_FINISH] then symbols[next_symbol][SCOPE_FINISH] = eof end if
            end if
            next_symbol += 1
        end while
    end for
    return symbols
end function

public constant bare_expression = "Expected a statement. Assign the expression or use '?' to display its value."

-- A line break alone does not end an expression in Euphoria. Flag a bare
-- literal only at a clear statement boundary, never after "?", "=", an
-- operator, "return" or within an argument list or sequence.
function bare_literal(sequence code, integer index)
    if index = 1 then return 1 end if
    sequence previous = code[index-1]
    if index > 2 and equal(code[index-2][lexer:TEXT], "end") then return 1 end if
    return find(previous[lexer:TEXT], {")", "]", "}", "then", "do", "else", "entry"})
        or find(previous[lexer:KIND], {"number", "string"})
end function

public function parse(sequence source)
    sequence lexed = lexer:scan(source)
    sequence tokens = lexed[1], problems = lexed[2], code = {}
    for index = 1 to length(tokens) do
        if not equal(tokens[index][lexer:KIND], "comment") then
            code = append(code, tokens[index])
        end if
    end for

    sequence symbols = {}, includes = {}, namespace_name = "", indirect_changes = {}, delimiters = {}
    integer index = 1, line_start = 1, line_end = 0, routine_index = 0, routine_start = 0
    integer header_token = 1, conditional = 0
    while index <= length(code) do
        integer cursor = index, start = code[index][lexer:START]
        while start > line_end do
            line_start = line_end + 1
            line_end = lexer:line_end(source, line_start)
        end while
        sequence visibility = "private", word = code[index][lexer:TEXT]
        if find(word, {"public", "global", "export", "override"}) then
            if not equal(word, "override") then
                visibility = word
            end if
            cursor += 1
            word = word_at(code, cursor)
        end if
        if cursor > length(code) then
            exit
        end if
        sequence head = code[cursor], next_word = word_at(code, cursor + 1)

        -- Inactive conditional branches need the interpreter's platform defines.
        if equal(word,"ifdef") then
            if index > 1 and equal(code[index-1][lexer:TEXT],"end") then
                if conditional > 0 then conditional -= 1 end if
            else
                conditional += 1
            end if
        end if
        if not conditional and not length(delimiters) and find(head[lexer:KIND], {"number", "string"})
                and begins_line(source, start, line_start) and bare_literal(code, index) then
            sequence problem = {start, head[lexer:FINISH], bare_expression}
            if not routine_index then problem = append(problem, "0117") end if
            problems = append(problems, problem)
        end if

        if equal(word, "end") and routine_index and equal(next_word, symbols[routine_index][SYMBOL_KIND]) then
            symbols = complete_scope(symbols, routine_index, routine_start, code[cursor + 1][lexer:FINISH])
            routine_index = 0
            index = cursor + 2
            continue
        end if
        if equal(word, "include") then
            sequence dependency = include_at(source, code, cursor + 1, line_end, visibility)
            if length(dependency) then
                includes = append(includes, dependency)
                index = cursor + 1
                while index <= length(code) and code[index][lexer:START] < line_end do
                    index += 1
                end while
                continue
            end if
        end if
        if find(word, {"with", "without"}) and equal(next_word, "indirect_includes") then
            indirect_changes = append(indirect_changes, {start, equal(word, "with")})
        end if
        if equal(word, "namespace") and named(code, cursor + 1) then
            namespace_name = next_word
            symbols = append(symbols, symbol(code[cursor + 1], "namespace", visibility, "namespace " & next_word))
            index = cursor + 2
            continue
        end if
        if find(word, {"function", "procedure", "type"}) and named(code, cursor + 1) and
                equal(word_at(code, cursor + 2), "(") then
            integer close = delimiter_pair(code, cursor + 2)
            if close then
                if routine_index then
                    symbols = complete_scope(symbols, routine_index, routine_start, start)
                end if
                sequence detail = normalized_space(source[head[lexer:START]..code[close][lexer:FINISH] - 1])
                sequence declared = symbol(code[cursor + 1], word, visibility, detail)
                sequence parameters = read_parameters(source, code, cursor + 3, close)
                declared[SYMBOL_PARAMETERS] = parameters[1]
                -- The original token stream includes comments. Start at the visibility
                -- modifier when present, even if the signature spans multiple lines.
                while tokens[header_token][lexer:START] < start do
                    header_token += 1
                end while
                declared[SYMBOL_HEADER_TOKEN] = header_token
                routine_index = length(symbols) + 1
                routine_start = start
                symbols = append(symbols, declared) & parameters[2]
                index = close + 1
                continue
            end if
        end if
        if not length(delimiters) and (cursor > index or begins_line(source, start, line_start)) then
            integer type_end = type_name_end(code, cursor)
            integer first_name = type_end + 1
            sequence kind = "", type_name = word
            if named(code, first_name) then
                if find(word, {"constant", "enum"}) then
                    kind = "constant"
                elsif code[first_name][lexer:START] < line_end then
                    if equal(word, "for") then
                        kind = "variable"
                    elsif named(code, cursor) and (first_name = length(code) or
                            code[first_name + 1][lexer:START] >= line_end or
                            find(word_at(code, first_name + 1), {"=", ","})) then
                        kind = "variable"
                        type_name = normalized_space(source[head[lexer:START]..code[type_end][lexer:FINISH] - 1])
                    end if
                end if
            end if
            if length(kind) then
                symbols &= declarations(source, code, first_name, type_name, kind, visibility)
                -- Visit the initializer as well to check its delimiters.
                index = first_name + 1
                continue
            end if
        end if
        integer opening = find(word, OPEN), closing = find(word, CLOSE)
        if opening then
            delimiters = append(delimiters, {opening, head[lexer:START], head[lexer:FINISH]})
        elsif closing then
            if length(delimiters) and delimiters[$][1] = closing then
                delimiters = delimiters[1..$ - 1]
            else
                problems = append(problems, {head[lexer:START], head[lexer:FINISH], "Unexpected closing delimiter"})
            end if
        end if
        index = cursor + 1
    end while
    if routine_index then
        symbols = complete_scope(symbols, routine_index, routine_start, length(source) + 1)
    end if
    for delimiter_index = 1 to length(delimiters) do
        sequence opening = delimiters[delimiter_index]
        problems = append(problems, {opening[2], opening[3], "Expected '" & CLOSE[opening[1]] & "'"})
    end for
    symbols = block_scopes(code,symbols,length(source)+1)
    return {tokens, symbols, includes, problems, namespace_name, indirect_changes}
end function

enum H_COMMENT = 0, H_STRING, H_NUMBER, H_KEYWORD, H_TYPE, H_NAMESPACE,
    H_FUNCTION, H_VARIABLE, H_OPERATOR

function highlight(sequence token, sequence previous, sequence following, map:map declarations)
    sequence word = token[lexer:TEXT], kind = token[lexer:KIND]
    if equal(kind, "comment") then
        return H_COMMENT
    elsif equal(kind, "string") then
        return H_STRING
    elsif equal(kind, "number") then
        return H_NUMBER
    elsif equal(kind, "identifier") then
        if find(word, keywords) then
            return H_KEYWORD
        elsif find(word, {"atom", "integer", "object", "sequence"}) then
            return H_TYPE
        end if
        sequence declaration = map:get(declarations, token[lexer:START], "")
        if equal(declaration, "namespace") then
            return H_NAMESPACE
        elsif equal(declaration, "type") then
            return H_TYPE
        elsif find(declaration, {"function", "procedure"}) then
            return H_FUNCTION
        elsif length(declaration) then
            return H_VARIABLE
        elsif equal(following, ":") or equal(previous, "as") then
            return H_NAMESPACE
        elsif equal(following, "(") or find(word, builtins) then
            return H_FUNCTION
        end if
    elsif find(word, {"=", "+", "-", "*", "/", "&", "<", ">", "!", "?", "$"}) then
        return H_OPERATOR
    end if
    return -1
end function

function utf16_units(integer byte)
    if byte < #80 then
        return 1
    elsif byte < #C0 then
        return 0
    end if
    return 1 + (byte >= #F0)
end function

function encode_highlights(sequence source, sequence spans)
    sequence data = {}
    integer cursor = 1, line = 0, column = 0, previous_line = 0, previous_column = 0
    for index = 1 to length(spans) do
        integer start = spans[index][1], finish = -spans[index][2], category = spans[index][3]
        if start < cursor then
            continue
        end if
        for index_in_gap = cursor to start - 1 do
            integer byte = source[index_in_gap]
            if byte = '\n' then
                line += 1
                column = 0
            else
                column += utf16_units(byte)
            end if
        end for
        cursor = start
        -- Send one semantic token per line so multiline support is optional.
        while cursor < finish do
            integer units = 0, trailing_cr = 0
            while cursor < finish and source[cursor] != '\n' do
                integer byte = source[cursor]
                units += utf16_units(byte)
                if byte = '\r' then
                    trailing_cr += 1
                else
                    trailing_cr = 0
                end if
                cursor += 1
            end while
            if units > trailing_cr then
                integer delta_line = line - previous_line, delta_column = column
                if not delta_line then
                    delta_column -= previous_column
                end if
                data &= {delta_line, delta_column, units - trailing_cr, category, 0}
                previous_line = line
                previous_column = column
            end if
            if cursor < finish then
                cursor += 1
                line += 1
                column = 0
            else
                column += units
            end if
        end while
    end for
    return data
end function

public function semantic(sequence source, sequence parsed)
    sequence tokens = parsed[TOKENS], includes = parsed[INCLUDES], symbols = parsed[SYMBOLS]
    sequence spans = {}, previous = ""
    map:map declarations = map:new()
    for index = 1 to length(symbols) do
        map:put(declarations, symbols[index][SYMBOL_START], symbols[index][SYMBOL_KIND])
    end for
    for index = 1 to length(includes) do
        spans = append(spans, {includes[index][INCLUDE_START], -includes[index][INCLUDE_FINISH], H_STRING})
    end for
    for index = 1 to length(tokens) do
        sequence token = tokens[index], following = ""
        if equal(token[lexer:KIND], "identifier") then
            integer next_index = index + 1
            while next_index <= length(tokens) do
                if not equal(tokens[next_index][lexer:KIND], "comment") then
                    following = tokens[next_index][lexer:TEXT]
                    exit
                end if
                next_index += 1
            end while
        end if
        integer category = highlight(token, previous, following, declarations)
        if category >= 0 then
            spans = append(spans, {token[lexer:START], -token[lexer:FINISH], category})
        end if
        if not equal(token[lexer:KIND], "comment") then
            previous = token[lexer:TEXT]
        end if
    end for
    -- Sorting negative end offsets places a whole include path before its component tokens.
    return encode_highlights(source, sorting:sort(spans))
end function
