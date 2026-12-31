namespace lexer

public enum TEXT, START, FINISH, KIND

public function whitespace(integer byte)
    return byte = ' ' or (byte >= 9 and byte <= 13)
end function

function digit(integer byte)
    return byte >= '0' and byte <= '9'
end function

function digit_in_base(integer byte, integer base)
    if digit(byte) then
        return byte - '0' < base
    end if
    return base = 16 and ((byte >= 'a' and byte <= 'f') or (byte >= 'A' and byte <= 'F'))
end function

function identifier_byte(integer byte)
    return digit(byte) or byte = '_' or
        (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z')
end function

public function line_end(sequence source, integer start)
    integer newline = find('\n', source, start)
    if newline then
        return newline
    end if
    return length(source) + 1
end function

function number_end(sequence source, integer start)
    integer base = 10, prefix = 0, finish = start
    if source[start] = '#' then
        base = 16
        prefix = 1
    elsif source[start] = '0' and start < length(source) then
        sequence letters = "bBtTdDxX"
        integer letter = find(source[start + 1], letters)
        if letter then
            sequence bases = {2, 2, 8, 8, 10, 10, 16, 16}
            base = bases[letter]
            prefix = 2
        end if
    end if
    finish += prefix
    while finish <= length(source) do
        if source[finish] != '_' and not digit_in_base(source[finish], base) then
            exit
        end if
        finish += 1
    end while
    if prefix then
        return finish
    end if
    if finish <= length(source) and source[finish] = '.' then
        if finish = length(source) or source[finish + 1] != '.' then
            finish += 1
            while finish <= length(source) and digit(source[finish]) do
                finish += 1
            end while
        end if
    end if
    if finish <= length(source) and find(source[finish], "eE") then
        integer exponent = finish + 1
        if exponent <= length(source) and find(source[exponent], "+-") then
            exponent += 1
        end if
        integer first_digit = exponent
        while exponent <= length(source) and digit(source[exponent]) do
            exponent += 1
        end while
        if exponent > first_digit then
            return exponent
        end if
    end if
    return finish
end function

function block_comment_end(sequence source, integer start)
    integer depth = 1, cursor = start + 2
    while cursor <= length(source) and depth > 0 do
        if cursor < length(source) and equal(source[cursor..cursor + 1], "/*") then
            depth += 1
            cursor += 2
        elsif cursor < length(source) and equal(source[cursor..cursor + 1], "*/") then
            depth -= 1
            cursor += 2
        else
            cursor += 1
        end if
    end while
    return {cursor, depth = 0}
end function

function literal_end(sequence source, integer start, integer width)
    integer quote = source[start], cursor = start + width
    integer single_line = width = 1 and quote != '`'
    while cursor <= length(source) do
        if source[cursor] = quote then
            if width = 1 or (cursor + 2 <= length(source) and equal(source[cursor..cursor + 2], "\"\"\"")) then
                return {cursor + width, 1}
            end if
        end if
        if single_line then
            if find(source[cursor], "\r\n") then
                exit
            end if
            if source[cursor] = '\\' and cursor < length(source) and not find(source[cursor + 1], "\r\n") then
                cursor += 1
            end if
        end if
        cursor += 1
    end while
    return {cursor, 0}
end function

public function scan(sequence source)
    sequence tokens = {}, problems = {}
    integer cursor = 1, limit = length(source)
    while cursor <= limit do
        integer start = cursor, byte = source[cursor], following = -1
        sequence kind = ""
        if cursor < limit then
            following = source[cursor + 1]
        end if
        if whitespace(byte) then
            cursor += 1
        elsif (byte = '-' and following = '-') or (cursor = 1 and byte = '#' and following = '!') then
            kind = "comment"
            cursor = line_end(source, cursor)
        elsif byte = '/' and following = '*' then
            sequence scanned = block_comment_end(source, cursor)
            kind = "comment"
            cursor = scanned[1]
            if not scanned[2] then
                problems = append(problems, {start, start + 2, "Unclosed block comment"})
            end if
        elsif (byte = 'b' or byte = 'x') and following = '"' then
            integer close = find('"', source, cursor + 2)
            kind = "string"
            if close then
                cursor = close + 1
            else
                cursor = limit + 1
                problems = append(problems, {start, start + 2, "Unclosed literal"})
            end if
        elsif byte = '"' or byte = '\'' or byte = '`' then
            integer width = 1
            if byte = '"' and cursor + 2 <= limit and equal(source[cursor..cursor + 2], "\"\"\"") then
                width = 3
            end if
            sequence scanned = literal_end(source, cursor, width)
            kind = "string"
            cursor = scanned[1]
            if not scanned[2] then
                problems = append(problems, {start, start + width, "Unclosed literal"})
            end if
        elsif digit(byte) or (byte = '#' and digit_in_base(following, 16)) or
                (byte = '.' and digit(following) and (cursor = 1 or source[cursor - 1] != '.')) then
            kind = "number"
            cursor = number_end(source, cursor)
        elsif identifier_byte(byte) then
            kind = "identifier"
            cursor += 1
            while cursor <= limit and identifier_byte(source[cursor]) do
                cursor += 1
            end while
        else
            if byte < 128 then
                kind = "operator"
            end if
            cursor += 1
        end if
        if length(kind) then
            tokens = append(tokens, {source[start..cursor - 1], start, cursor, kind})
        end if
    end while
    return {tokens, problems}
end function
