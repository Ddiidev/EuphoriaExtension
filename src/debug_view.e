-- DAP views over a stopped VM. Nothing in this module runs target code.
namespace view

include std/filesys.e as fs
include std/text.e as text
include json.e
include paths.e

sequence frames = {}, globals = {}, handles = {}
integer first_handle = 1

public procedure reset(sequence snapshot = {{},{}})
    frames = snapshot[1]
    globals = snapshot[2]
    first_handle += length(handles)
    handles = {}
end procedure

function handle(sequence entries, integer indexed)
    sequence target = {indexed,entries}
    integer id = find(target,handles)
    if not id then
        handles = append(handles,target)
        id = length(handles)
    end if
    return first_handle + id - 1
end function

function page(sequence args, sequence key)
    object n = json:get(args,key,0)
    if not integer(n) or n < 0 then return 0 end if
    return n
end function

public function stack_trace(sequence args)
    integer start = page(args,"startFrame"), count = page(args,"levels"), last = length(frames)
    if count and start + count < last then last = start + count end if
    sequence result = {}
    for i = start+1 to last do
        sequence f = frames[i], path = paths:utf8(f[2])
        sequence source = json:obj({"name",fs:filename(path),"path",path})
        result = append(result,json:obj({"id",i,"name",paths:utf8(f[1]),"source",source,
            "line",f[3],"column",1}))
    end for
    return json:obj({"stackFrames",json:arr(result),"totalFrames",length(frames)})
end function

function frame_id(sequence args)
    integer id = page(args,"frameId")
    if not id and equal(json:get(args,"frameId",-1),-1) then id = 1 end if
    if id > length(frames) then return 0 end if
    return id
end function

public function scopes(sequence args)
    integer id = frame_id(args)
    if not id then return "Unknown stack frame." end if
    sequence f = frames[id], file_vars = globals[f[5]]
    return json:obj({"scopes",json:arr({
        json:obj({"name","Locals","presentationHint","locals","expensive",json:FALSE,
            "variablesReference",handle(f[4],0),"namedVariables",length(f[4])}),
        json:obj({"name","Globals","expensive",json:FALSE,
            "variablesReference",handle(file_vars,0),"namedVariables",length(file_vars)})})})
end function

function preview(object value, integer depth = 0)
    if integer(value) then return sprintf("%d",value) end if
    if atom(value) then return sprintf("%.15g",value) end if
    integer size = value[1]
    sequence items = value[2]
    if not size then return "{}" end if
    if depth >= 2 then return sprintf("sequence[%d]",size) end if
    -- A string is still a 1-based, expandable Euphoria sequence.
    integer printable = length(items) > 0
    for i = 1 to length(items) do
        if not integer(items[i]) or items[i] < 32 or items[i] = 127 or items[i] > 255 then
            printable = 0
            exit
        end if
    end for
    if printable then
        sequence bytes = items
        if not json:valid_utf8(bytes) then bytes = paths:utf8(bytes) end if
        if json:valid_utf8(bytes) then
            if length(items) < size then bytes &= "..." end if
            return '"' & bytes & '"'
        end if
    end if
    sequence s = "{"
    integer i = 1
    while i <= length(items) and i <= 10 and length(s) < 100 do
        if i > 1 then s &= ", " end if
        s &= preview(items[i],depth+1)
        i += 1
    end while
    if i <= size then s &= "..." end if
    return s & "}"
end function

function describe(sequence item, integer watch = 0)
    sequence key = "value", result = "<unassigned>", kind = "object"
    integer ref = 0
    if watch then key = "result" end if
    object value = item[3]
    if item[2] then
        result = preview(value)
        if sequence(value) then
            kind = sprintf("sequence[%d]",value[1])
            if length(value[2]) then ref = handle(value[2],1) end if
        elsif integer(value) then
            kind = "integer"
        else
            kind = "atom"
        end if
    end if
    if item[2] = 2 then result &= " [last value]" end if
    sequence body = json:obj({key,result,"type",kind,"variablesReference",ref})
    if item[2] = 2 then
        body = json:set(body,"presentationHint",json:obj({"attributes",json:arr({"readOnly"})}))
    end if
    if not watch then body = json:set(body,"name",paths:utf8(item[1])) end if
    if ref then body = json:set(body,"indexedVariables",length(value[2])) end if
    return body
end function

public function variables(sequence args)
    integer ref = page(args,"variablesReference") - first_handle + 1
    if ref < 1 or ref > length(handles) then return "Unknown or expired variable reference." end if
    integer indexed = handles[ref][1]
    sequence entries = handles[ref][2], result = {}
    integer start = page(args,"start"), count = page(args,"count"), last = length(entries)
    if count and start + count < last then last = start + count end if
    if equal(json:get(args,"filter"),"named") and indexed then last = 0 end if
    if equal(json:get(args,"filter"),"indexed") and not indexed then last = 0 end if
    for i = start+1 to last do
        if indexed then
            result = append(result,describe({sprintf("[%d]",i),1,entries[i]}))
        else
            result = append(result,describe(entries[i]))
        end if
    end for
    return json:obj({"variables",json:arr(result)})
end function

-- Only names and positive sequence indices are supported in Watch / Hover.
public function evaluate(sequence args)
    integer id = frame_id(args)
    if not id then return "Unknown stack frame." end if
    object expr = json:get(args,"expression")
    if not json:is_string(expr) then return "Expected a variable name." end if
    expr = text:trim(paths:native(expr))
    integer pos = find('[',expr)
    if not pos then pos = length(expr)+1 end if
    sequence name = text:trim(expr[1..pos-1]), f = frames[id]
    sequence entries = f[4] & globals[f[5]]
    for i = 1 to length(entries) do
        if not equal(entries[i][1],name) then continue end if
        sequence item = entries[i]
        while pos <= length(expr) do
            integer finish = find(']',expr,pos+1), idx = 0
            if expr[pos] != '[' or not finish then return "Expected [index]." end if
            for j = pos+1 to finish-1 do
                if expr[j] < '0' or expr[j] > '9' or idx > 1000000 then return "Expected a positive index." end if
                idx = idx*10 + expr[j]-'0'
            end for
            if not sequence(item[3]) or idx < 1 or idx > length(item[3][2]) then return "Index unavailable." end if
            item = {name,item[2],item[3][2][idx]}
            pos = finish+1
        end while
        return describe(item,1)
    end for
    return "Variable not found. Use a name or a sequence index such as data[1]."
end function
