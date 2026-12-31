-- Read-only snapshots for OpenEuphoria 4.1 (source/execute.h and object.h).
-- debug:read_object returns a borrowed E_OBJECT. Letting the interpreter
-- release a borrowed sequence after displaying it can change the running
-- program. Copy the bounded value instead, without touching reference counts.
namespace snapshots

without trace
include euphoria/debug/debug.e as dbg
include euphoria/symstruct.e as layout
include std/convert.e as convert
include std/machine.e as mem
include debug_runtime.e as vm

constant word = mem:ADDRESS_LENGTH
ifdef BITS64 then
    constant size_offset = 24
elsedef
    constant size_offset = 4
end ifdef

integer remaining
constant max_items = 256, max_depth = 8, max_values = 8192

function copy_value(atom slot, integer depth)
    remaining -= 1
    -- The top three bits distinguish a sequence (100) from a float (101).
    -- Uninitialized slots are filtered before reading a variable.
    integer tag = floor(peek(slot+word-1)/32)
    if tag != 4 and tag != 5 then
        ifdef BITS64 then
            return peek8s(slot)
        elsedef
            return peek4s(slot)
        end ifdef
    end if
    atom address = and_bits(peek4u(slot),#1FFFFFFF) * 8
    ifdef BITS64 then
        address = (peek4u(slot) + and_bits(peek4u(slot+4),#1FFFFFFF)*#100000000)*8
    end ifdef
    if tag = 5 then
        ifdef BITS64 then
            return convert:float80_to_atom(peek({address,10}))
        elsedef
            return convert:float64_to_atom(peek({address,8}))
        end ifdef
    end if
    atom base = peek_pointer(address)
    integer count = peek_pointer(address+size_offset)
    sequence items = {}
    if depth < max_depth then
        for i = 1 to count do
            if i > max_items or remaining <= 0 then exit end if
            items = append(items,copy_value(base + i*word,depth+1))
        end for
    end if
    return {count,items}
end function

-- Keep a bounded copy, never a pointer to a sequence being released.
-- Keys are symbol identities, not names shared by different scopes.
public function closing_values(atom block)
    remaining = max_values
    sequence values = {}
    atom sym = peek_pointer(block+layout:ST_NEXT_IN_BLOCK)
    while sym and remaining > 0 do
        if dbg:is_variable(sym) and peek_pointer(sym+layout:ST_NAME) and not vm:unassigned(sym) then
            integer before = remaining
            object value = copy_value(sym,0)
            values = append(values,{sym,value,before-remaining})
        end if
        sym = peek_pointer(sym+layout:ST_NEXT_IN_BLOCK)
    end while
    return values
end function

function variable(atom sym, atom slot, sequence history)
    if not slot then slot = sym end if
    sequence name = dbg:get_name(sym)
    if not vm:unassigned(slot) then return {name,1,copy_value(slot,0)} end if
    for i = 1 to length(history) do
        if history[i][1] = sym and history[i][3] <= remaining then
            remaining -= history[i][3]
            return {name,2,history[i][2]}
        end if
    end for
    return {name,0,0}
end function

function local_values(atom routine_sym, integer gline, sequence history, atom block = 0)
    sequence locals = {}
    atom sym = dbg:get_next(routine_sym), slot = 0
    -- A saved private_block starts with task number and next pointer,
    -- followed by one object per private symbol (source/execute.h).
    if block then slot = block + 2*word end if
    while sym and remaining > 0 do
        if not find(peek(sym+layout:ST_SCOPE),{2,3}) then exit end if
        if dbg:is_variable(sym) and peek_pointer(sym+layout:ST_NAME) and vm:visible(sym,gline) then
            locals = append(locals,variable(sym,slot,history))
        end if
        if slot then slot += word end if
        sym = dbg:get_next(sym)
    end while
    return locals
end function

function file_values(atom top, integer file_no, integer gline, sequence history)
    sequence globals = {}
    atom sym = dbg:get_next(top)
    while sym and remaining > 0 do
        if peek(sym+layout:ST_FILE_NO) = file_no
                and find(peek(sym+layout:ST_SCOPE),{4,5,6,11,13})
                and dbg:is_variable(sym) and peek_pointer(sym+layout:ST_NAME) and vm:visible(sym,gline) then
            globals = append(globals,variable(sym,0,history))
        end if
        sym = dbg:get_next(sym)
    end while
    return globals
end function

public function capture(sequence stack)
    sequence frames = {}, routines = {}, saved = {}, files = {}, globals = {}
    remaining = max_values
    for i = 1 to length(stack) do
        sequence f = stack[i], locals = {}
        if i > 128 then exit end if
        atom sym = f[dbg:CS_ROUTINE_SYM]
        integer gline = f[dbg:CS_GLINE]
        sequence history = {}
        if i = 1 then history = vm:last_values() end if
        if sym != vm:top then
            integer index = find(sym,routines)
            if not index then
                locals = local_values(sym,gline,history)
                routines &= sym
                saved &= peek_pointer(sym+layout:ST_SAVED_PRIVATES)
            elsif saved[index] then
                -- Follow only live blocks, starting from the current symbol.
                locals = local_values(sym,gline,history,saved[index])
                saved[index] = peek_pointer(saved[index]+word)
            end if
        end if
        integer file_no = vm:file_no(f[dbg:CS_GLINE])
        -- A top-level loop has file variables private to its block.
        -- Its callee in this same file has a different set of globals.
        sequence scope_key = {file_no,sym = vm:top}
        integer idx = find(scope_key,files)
        if not idx then
            files = append(files,scope_key)
            globals = append(globals,file_values(vm:top,file_no,gline,history))
            idx = length(files)
        end if
        frames = append(frames,{f[1],f[2],f[3],locals,idx})
    end for
    return {frames,globals}
end function
