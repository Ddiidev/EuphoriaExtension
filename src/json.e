namespace json

include std/error.e as error
include std/scinot.e as scinot
include std/types.e as types

-- The tags are outside the byte range, so they cannot collide with strings.
enum OBJECT_TAG = 256, ARRAY_TAG, NULL_TAG, TRUE_TAG, FALSE_TAG
public constant NULL = {NULL_TAG}, TRUE = {TRUE_TAG}, FALSE = {FALSE_TAG}

ifdef BITS64 then
    constant EXACT_INTEGER_DIGITS = 18, MAX_DECIMAL_EXPONENT = 4932, MIN_DECIMAL_EXPONENT = -4951
elsedef
    constant EXACT_INTEGER_DIGITS = 15, MAX_DECIMAL_EXPONENT = 308, MIN_DECIMAL_EXPONENT = -324
end ifdef

public function obj(sequence alternating_keys_values = {})
    return {OBJECT_TAG, alternating_keys_values}
end function

public function arr(sequence items = {})
    return {ARRAY_TAG, items}
end function

public function is_obj(object value)
    if sequence(value) and length(value) = 2 then
        return equal(value[1], OBJECT_TAG) and sequence(value[2])
    end if
    return 0
end function

public function is_arr(object value)
    if sequence(value) and length(value) = 2 then
        return equal(value[1], ARRAY_TAG) and sequence(value[2])
    end if
    return 0
end function

public function is_string(object value)
    return types:string(value)
end function

public function get(object obj, sequence key, object fallback = 0)
    if is_obj(obj) then
        sequence members = obj[2]
        for i = length(members) - 1 to 1 by -2 do
            if equal(members[i], key) then
                return members[i + 1]
            end if
        end for
    end if
    return fallback
end function

-- Return an updated object, matching get()'s last-key-wins behavior.
public function set(sequence obj, sequence key, object value)
    if not is_obj(obj) or not is_string(key) then
        error:crash("Expected a JSON object and a string key")
    end if
    for i = length(obj[2])-1 to 1 by -2 do
        if equal(obj[2][i],key) then
            obj[2][i+1] = value
            return obj
        end if
    end for
    obj[2] &= {key,value}
    return obj
end function

public function items(object arr)
    if is_arr(arr) then
        return arr[2]
    end if
    return {}
end function

function encode_string(sequence value)
    sequence encoded = "\""
    integer start = 1
    integer i = 1
    while i <= length(value) do
        integer ch = value[i]
        if ch < 32 or ch = '"' or ch = '\\' then
            encoded &= value[start..i - 1]
            switch ch do
                case '"', '\\' then encoded &= {'\\', ch}
                case 8 then encoded &= "\\b"
                case '\t' then encoded &= "\\t"
                case '\n' then encoded &= "\\n"
                case '\r' then encoded &= "\\r"
                case 12 then encoded &= "\\f"
                case else encoded &= sprintf("\\u%04x", ch)
            end switch
            start = i + 1
        elsif ch >= #80 then
            integer count = utf8_size(value, i)
            if count = 0 then
                error:crash("Invalid UTF-8 in JSON string")
            end if
            i += count - 1
        end if
        i += 1
    end while
    return encoded & value[start..$] & '"'
end function

function finite_number_text(sequence text)
    for i = 1 to length(text) do
        if not find(text[i], "0123456789.eE+-") then
            return 0
        end if
    end for
    return 1
end function

public function encode(object value)
    if integer(value) then
        return sprintf("%d", value)
    elsif atom(value) then
        sequence number_text = sprintf("%.21g", value)
        if not finite_number_text(number_text) then
            error:crash("JSON numbers must be finite")
        end if
        return number_text
    elsif equal(value, NULL) then
        return "null"
    elsif equal(value, TRUE) then
        return "true"
    elsif equal(value, FALSE) then
        return "false"
    elsif is_arr(value) then
        sequence elements = value[2]
        sequence encoded = "["
        for i = 1 to length(elements) do
            if i > 1 then
                encoded &= ','
            end if
            encoded &= encode(elements[i])
        end for
        return encoded & ']'
    elsif is_obj(value) then
        sequence members = value[2]
        if remainder(length(members), 2) then
            error:crash("JSON object requires alternating keys and values")
        end if
        sequence encoded = "{"
        for i = 1 to length(members) by 2 do
            if not is_string(members[i]) then
                error:crash("JSON object keys must be strings")
            end if
            if i > 1 then
                encoded &= ','
            end if
            encoded &= encode_string(members[i]) & ':' & encode(members[i + 1])
        end for
        return encoded & '}'
    elsif is_string(value) then
        return encode_string(value)
    end if
    error:crash("Invalid JSON value")
    return {}
end function

-- Parsers return the next byte position with the value, or zero with an error.
function parse_error(integer pos, sequence reason)
    return {0, sprintf("Byte %d: %s", {pos, reason})}
end function

function skip_space(sequence bytes, integer pos)
    while pos <= length(bytes) and find(bytes[pos], " \t\n\r") do
        pos += 1
    end while
    return pos
end function

function utf8_size(sequence bytes, integer pos)
    integer first = bytes[pos]
    integer count
    if first >= #C2 and first <= #DF then
        count = 2
    elsif first >= #E0 and first <= #EF then
        count = 3
    elsif first >= #F0 and first <= #F4 then
        count = 4
    else
        return 0
    end if

    if pos + count - 1 > length(bytes) then
        return 0
    end if
    for i = pos + 1 to pos + count - 1 do
        if bytes[i] < #80 or bytes[i] > #BF then
            return 0
        end if
    end for
    integer second = bytes[pos + 1]
    if (first = #E0 and second < #A0) or (first = #ED and second >= #A0)
       or (first = #F0 and second < #90) or (first = #F4 and second > #8F) then
        return 0
    end if
    return count
end function

public function valid_utf8(sequence bytes)
    integer i = 1
    while i <= length(bytes) do
        if bytes[i] < #80 then
            i += 1
        else
            integer count = utf8_size(bytes,i)
            if not count then return 0 end if
            i += count
        end if
    end while
    return 1
end function

function codepoint_bytes(integer codepoint)
    if codepoint <= #7F then
        return {codepoint}
    elsif codepoint <= #7FF then
        return {#C0 + floor(codepoint / #40), #80 + remainder(codepoint, #40)}
    elsif codepoint <= #FFFF then
        return {#E0 + floor(codepoint / #1000),
                #80 + remainder(floor(codepoint / #40), #40),
                #80 + remainder(codepoint, #40)}
    end if
    return {#F0 + floor(codepoint / #40000),
            #80 + remainder(floor(codepoint / #1000), #40),
            #80 + remainder(floor(codepoint / #40), #40),
            #80 + remainder(codepoint, #40)}
end function

function hex_quad(sequence bytes, integer pos)
    if pos + 3 > length(bytes) then
        return -1
    end if
    integer codepoint = 0
    for i = pos to pos + 3 do
        integer digit = find(bytes[i], "0123456789abcdefABCDEF") - 1
        if digit < 0 then
            return -1
        elsif digit > 15 then
            digit -= 6
        end if
        codepoint = codepoint * 16 + digit
    end for
    return codepoint
end function

function parse_string(sequence bytes, integer pos)
    sequence value = {}
    pos += 1
    integer start = pos
    while pos <= length(bytes) do
        integer ch = bytes[pos]
        if ch = '"' then
            return {pos + 1, value & bytes[start..pos - 1]}
        elsif ch = '\\' then
            value &= bytes[start..pos - 1]
            pos += 1
            if pos > length(bytes) then
                return parse_error(pos, "Incomplete string escape")
            end if
            ch = bytes[pos]
            integer escape = find(ch, "\"\\/btnfr")
            if escape then
                sequence escaped_bytes = {'"', '\\', '/', 8, 9, 10, 12, 13}
                value &= escaped_bytes[escape]
            elsif ch = 'u' then
                integer codepoint = hex_quad(bytes, pos + 1)
                if codepoint < 0 then
                    return parse_error(pos, "Invalid Unicode escape")
                end if
                pos += 4
                if codepoint >= #D800 and codepoint <= #DBFF then
                    if pos + 6 > length(bytes) or not equal(bytes[pos + 1..pos + 2], "\\u") then
                        return parse_error(pos + 1, "Expected a low surrogate")
                    end if
                    integer low = hex_quad(bytes, pos + 3)
                    if low < #DC00 or low > #DFFF then
                        return parse_error(pos + 3, "Invalid low surrogate")
                    end if
                    codepoint = #10000 + (codepoint - #D800) * #400 + low - #DC00
                    pos += 6
                elsif codepoint >= #DC00 and codepoint <= #DFFF then
                    return parse_error(pos - 4, "Unexpected low surrogate")
                end if
                value &= codepoint_bytes(codepoint)
            else
                return parse_error(pos, "Invalid string escape")
            end if
            pos += 1
            start = pos
        elsif ch < 32 then
            return parse_error(pos, "Unescaped control character")
        elsif ch >= #80 then
            integer count = utf8_size(bytes, pos)
            if count = 0 then
                return parse_error(pos, "Invalid UTF-8")
            end if
            pos += count
        else
            pos += 1
        end if
    end while
    return parse_error(pos, "Unterminated string")
end function

function digit_at(sequence bytes, integer pos)
    if pos <= length(bytes) and bytes[pos] >= '0' and bytes[pos] <= '9' then
        return bytes[pos] - '0'
    end if
    return -1
end function

function parse_number(sequence bytes, integer pos)
    integer start = pos
    integer sign = 1
    if bytes[pos] = '-' then
        sign = -1
        pos += 1
    end if

    integer integral_start = pos
    integer digit = digit_at(bytes, pos)
    if digit < 0 then
        return parse_error(pos, "Expected a digit")
    end if
    atom integral = digit
    pos += 1
    if digit != 0 then
        while digit_at(bytes, pos) >= 0 do
            if pos - integral_start < EXACT_INTEGER_DIGITS then
                integral = integral * 10 + bytes[pos] - '0'
            end if
            pos += 1
        end while
    end if
    integer integral_end = pos - 1

    integer fraction_start = pos
    if pos <= length(bytes) and bytes[pos] = '.' then
        pos += 1
        fraction_start = pos
        if digit_at(bytes, pos) < 0 then
            return parse_error(pos, "Expected a digit after the decimal point")
        end if
        while digit_at(bytes, pos) >= 0 do
            pos += 1
        end while
    end if
    integer fraction_end = pos - 1

    integer exponent_start = pos
    atom exponent = 0
    if pos <= length(bytes) and find(bytes[pos], "eE") then
        integer exponent_sign = 1
        pos += 1
        if pos <= length(bytes) and find(bytes[pos], "+-") then
            if bytes[pos] = '-' then
                exponent_sign = -1
            end if
            pos += 1
        end if
        if digit_at(bytes, pos) < 0 then
            return parse_error(pos, "Expected a digit in the exponent")
        end if
        while digit_at(bytes, pos) >= 0 do
            if exponent <= length(bytes) + 5000 then
                exponent = exponent * 10 + bytes[pos] - '0'
            end if
            pos += 1
        end while
        exponent *= exponent_sign
    end if

    if pos = exponent_start and fraction_end = integral_end
       and integral_end - integral_start < EXACT_INTEGER_DIGITS then
        return {pos, sign * integral}
    end if

    -- Normalize first so that the conversion allocates space based on the
    -- number's magnitude, even if the input contains many insignificant digits.
    sequence digits = bytes[integral_start..integral_end] & bytes[fraction_start..fraction_end]
    integer leading = 1
    while leading <= length(digits) and digits[leading] = '0' do
        leading += 1
    end while
    if leading > length(digits) then
        return {pos, 0}
    end if
    exponent += integral_end - integral_start + 1 - leading
    if exponent > MAX_DECIMAL_EXPONENT then
        return parse_error(start, "Number is out of range")
    elsif exponent < MIN_DECIMAL_EXPONENT then
        return {pos, 0}
    end if
    integer last = length(digits)
    if last > leading + 31 then
        last = leading + 31
    end if
    -- Limit the work of the standard conversion near the native float limits.
    integer conversion_exponent = remainder(exponent, 100)
    sequence normalized = digits[leading..leading] & '.' & digits[leading + 1..last] &
                          sprintf("e%d", conversion_exponent)
    atom number_value = scinot:scientific_to_atom(normalized)
    exponent -= conversion_exponent
    while exponent > 0 do
        number_value *= 1e100
        exponent -= 100
    end while
    while exponent < 0 do
        number_value /= 1e100
        exponent += 100
    end while
    if not finite_number_text(sprintf("%.21g", number_value)) then
        return parse_error(start, "Number is out of range")
    end if
    return {pos, sign * number_value}
end function

function parse_array(sequence bytes, integer pos, integer depth)
    sequence values = {}
    pos = skip_space(bytes, pos + 1)
    if pos <= length(bytes) and bytes[pos] = ']' then
        return {pos + 1, arr(values)}
    end if

    while pos <= length(bytes) do
        sequence element = parse_value(bytes, pos, depth + 1)
        if not element[1] then
            return element
        end if
        values = append(values, element[2])
        pos = skip_space(bytes, element[1])
        if pos > length(bytes) then
            exit
        elsif bytes[pos] = ']' then
            return {pos + 1, arr(values)}
        elsif bytes[pos] != ',' then
            return parse_error(pos, "Expected ',' or ']'")
        end if
        pos = skip_space(bytes, pos + 1)
    end while
    return parse_error(pos, "Unterminated array")
end function

function parse_object(sequence bytes, integer pos, integer depth)
    sequence members = {}
    pos = skip_space(bytes, pos + 1)
    if pos <= length(bytes) and bytes[pos] = '}' then
        return {pos + 1, obj(members)}
    end if

    while pos <= length(bytes) do
        if bytes[pos] != '"' then
            return parse_error(pos, "Expected an object key")
        end if
        sequence key = parse_string(bytes, pos)
        if not key[1] then
            return key
        end if
        pos = skip_space(bytes, key[1])
        if pos > length(bytes) or bytes[pos] != ':' then
            return parse_error(pos, "Expected ':' after the object key")
        end if

        sequence member = parse_value(bytes, pos + 1, depth + 1)
        if not member[1] then
            return member
        end if
        members = append(members, key[2])
        members = append(members, member[2])
        pos = skip_space(bytes, member[1])
        if pos > length(bytes) then
            exit
        elsif bytes[pos] = '}' then
            return {pos + 1, obj(members)}
        elsif bytes[pos] != ',' then
            return parse_error(pos, "Expected ',' or '}'")
        end if
        pos = skip_space(bytes, pos + 1)
    end while
    return parse_error(pos, "Unterminated object")
end function

function parse_literal(sequence bytes, integer pos, sequence literal, object value)
    integer next_pos = pos + length(literal)
    if next_pos - 1 <= length(bytes) and equal(bytes[pos..next_pos - 1], literal) then
        return {next_pos, value}
    end if
    return parse_error(pos, "Invalid literal")
end function

function parse_value(sequence bytes, integer pos, integer depth)
    if depth > 512 then
        return parse_error(pos, "JSON nesting limit exceeded")
    end if
    pos = skip_space(bytes, pos)
    if pos > length(bytes) then
        return parse_error(pos, "Expected a value")
    end if
    integer ch = bytes[pos]
    switch ch do
        case '{' then return parse_object(bytes, pos, depth)
        case '[' then return parse_array(bytes, pos, depth)
        case '"' then return parse_string(bytes, pos)
        case 'n' then return parse_literal(bytes, pos, "null", NULL)
        case 't' then return parse_literal(bytes, pos, "true", TRUE)
        case 'f' then return parse_literal(bytes, pos, "false", FALSE)
        case else
            if ch = '-' or (ch >= '0' and ch <= '9') then
                return parse_number(bytes, pos)
            end if
    end switch
    return parse_error(pos, "Expected a value")
end function

public function decode(sequence bytes)
    if not is_string(bytes) then
        return {0, "Expected a sequence of bytes"}
    end if
    sequence result = parse_value(bytes, 1, 0)
    if not result[1] then
        return result
    end if
    integer pos = skip_space(bytes, result[1])
    if pos <= length(bytes) then
        return parse_error(pos, "Unexpected content after the value")
    end if
    return {1, result[2]}
end function
