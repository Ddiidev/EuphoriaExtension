namespace lookup

include std/map.e
include std/search.e
include documents.e
include paths.e
include language.e

constant dependencies = map:new()
enum DIRECT, REEXPORTED, GLOBAL_ONLY
public enum DOC, SYMBOL

public procedure reset()
    docs:begin_request()
    map:clear(dependencies)
end procedure

function indirect(sequence doc, integer at)
    sequence changes = doc[PARSED][INDIRECT]
    for i = length(changes) to 1 by -1 do
        if changes[i][1] <= at then return changes[i][2] end if
    end for
    return 1
end function

-- A smaller access number grants more visibility. Revisit a dependency
-- only when a different include chain makes more symbols visible.
function included(sequence doc, sequence qualifier, integer allow_indirect)
    sequence key = {doc[PATH],qualifier,allow_indirect}
    if map:has(dependencies,key) then return map:get(dependencies,key) end if
    map:map seen = map:new()
    sequence queue = {{doc,0}}
    map:put(seen,paths:key(doc[PATH]),0)
    integer cursor = 1
    while cursor <= length(queue) do
        sequence parent = queue[cursor][1], imports = parent[PARSED][IMPORTS]
        integer access = queue[cursor][2]
        for i = 1 to length(imports) do
            sequence item = imports[i]
            integer next = DIRECT
            if access then
                if access != GLOBAL_ONLY and equal(item[ACCESS],"public") then
                    next = REEXPORTED
                elsif allow_indirect and not length(qualifier) then
                    next = GLOBAL_ONLY
                else
                    continue
                end if
            end if
            sequence path = docs:resolve(parent[PATH],item[NAME]), k = paths:key(path)
            if not length(path) or map:get(seen,k,4) <= next then continue end if
            object child = docs:load(path)
            if atom(child) then continue end if
            if not access and length(qualifier) and not equal(qualifier,item[ALIAS])
                    and not equal(qualifier,child[PARSED][NS]) then continue end if
            map:put(seen,k,next)
            queue = append(queue,{child,next})
        end for
        cursor += 1
    end while
    sequence result = {}
    for i = 2 to length(queue) do
        if queue[i][2] = map:get(seen,paths:key(queue[i][1][PATH])) then
            result = append(result,queue[i])
        end if
    end for
    map:put(dependencies,key,result)
    return result
end function

function matches(sequence name, sequence wanted, integer prefix)
    if prefix then return begins(wanted,name) end if
    return equal(name,wanted)
end function

public function candidates(sequence doc, integer at, sequence qualifier, sequence name, integer prefix = 0)
    sequence result = {}, top = {}
    if not length(qualifier) or equal(qualifier,doc[PARSED][NS]) then
        sequence symbols = doc[PARSED][docs:SYMBOLS]
        for i = 1 to length(symbols) do
            sequence sym = symbols[i]
            if not matches(sym[NAME],name,prefix) then continue end if
            if not sym[LOCAL_START] then
                top = append(top,{doc,sym})
            elsif not length(qualifier) and sym[FIRST] <= at and at >= sym[LOCAL_START] and at < sym[LOCAL_END] then
                result = prepend(result,{doc,sym})
            end if
        end for
        if not prefix and length(result) then return {result[1]} end if
        result &= top
        if not prefix and length(result) then return result end if
    end if
    sequence imports = included(doc,qualifier,indirect(doc,at))
    for i = 1 to length(imports) do
        sequence other = imports[i][1], symbols = other[PARSED][docs:SYMBOLS]
        integer access = imports[i][2]
        for j = 1 to length(symbols) do
            sequence sym = symbols[j]
            if sym[LOCAL_START] or not matches(sym[NAME],name,prefix) then continue end if
            if equal(sym[VISIBILITY],"global")
                or (equal(sym[VISIBILITY],"public") and access != GLOBAL_ONLY)
                or (equal(sym[VISIBILITY],"export") and access = DIRECT) then
                result = append(result,{other,sym})
            end if
        end for
    end for
    return result
end function

public function qualifier(sequence tokens, integer idx)
    if idx > 2 and equal(tokens[idx-1][NAME],":") and equal(tokens[idx-2][KIND],"identifier") then
        return tokens[idx-2][NAME]
    end if
    return ""
end function

public function identifier(sequence tokens, integer idx)
    if not equal(tokens[idx][KIND],"identifier") then return 0 end if
    if idx > 1 and equal(tokens[idx-1][NAME],"as") then return 0 end if
    if idx < length(tokens) and equal(tokens[idx+1][NAME],":") then return 0 end if
    return not find(tokens[idx][NAME],lang:keywords)
end function

-- Return qualifier, name, replacement start/end and active parameter.
public function word(sequence doc, integer at, integer completion)
    sequence tokens = doc[PARSED][docs:TOKENS]
    for i = 1 to length(tokens) do
        sequence token = tokens[i]
        if token[FIRST] > at then exit end if
        if token[AFTER] < at then continue end if
        if identifier(tokens,i) then
            sequence name = token[NAME]
            if completion then name = name[1..at-token[FIRST]] end if
            return {qualifier(tokens,i),name,token[FIRST],token[AFTER],0}
        end if
        if token[AFTER] = at and equal(token[NAME],":") and completion then
            return {qualifier(tokens,i+1),"",at,at,0}
        end if
        if token[AFTER] > at and find(token[KIND],{"comment","string","number"}) then return {} end if
    end for
    if completion then return {"","",at,at,0} end if
    return {}
end function

public function call_at(sequence doc, integer at)
    sequence tokens = doc[PARSED][docs:TOKENS]
    integer depth = 0, arg = 0
    for i = length(tokens) to 2 by -1 do
        if tokens[i][FIRST] >= at then continue end if
        sequence op = tokens[i][NAME]
        if find(op,{")","]","}"}) then
            depth += 1
        elsif find(op,{"(","[","{"}) then
            if depth then
                depth -= 1
            elsif equal(op,"(") and identifier(tokens,i-1) then
                return {qualifier(tokens,i-1),tokens[i-1][NAME],tokens[i-1][FIRST],tokens[i-1][AFTER],arg}
            else
                arg = 0
            end if
        elsif not depth and equal(op,",") then
            arg += 1
        end if
    end for
    return {}
end function
