-- The parser indexes UTF-8 bytes from 1. LSP indexes UTF-16 units from 0.
namespace coords

include std/search.e
include json.e

public function lines(sequence source)
    sequence starts = {1}
    integer i = find('\n', source)
    while i do
        starts &= i+1
        i = find('\n', source, i+1)
    end while
    return starts
end function

function units(integer byte)
    if byte < #80 then return 1 end if
    if byte < #C0 then return 0 end if
    return 1 + (byte >= #F0)
end function

public function offset(sequence source, sequence starts, object pos)
    object line = json:get(pos,"line",-1), column = json:get(pos,"character",-1)
    if not integer(line) or not integer(column) then return 0 end if
    if line < 0 or line >= length(starts) or column < 0 then return 0 end if
    integer i = starts[line+1]
    while i <= length(source) do
        if find(source[i],"\r\n") then exit end if
        integer width = units(source[i])
        if width > 0 and column = 0 then exit end if
        column -= width
        if column < 0 then return 0 end if
        i += 1
    end while
    if column then return 0 end if
    return i
end function

function point(sequence source, sequence starts, integer at)
    integer row = binary_search(at, starts)
    if row < 0 then row = -row-1 end if
    integer column = 0
    for i = starts[row] to at-1 do
        column += units(source[i])
    end for
    return json:obj({"line",row-1,"character",column})
end function

public function span(sequence source, sequence starts, integer first, integer after)
    return json:obj({"start",point(source,starts,first),"end",point(source,starts,after)})
end function
