-- The OpenEuphoria 4.1 external debugger interface (be_debug.c). Use its
-- live line/symbol tables and trace callbacks. The 4.1 native stack walker
-- can dereference the unused first slot of the main task's expression stack.
namespace vm

without trace
include euphoria/debug/debug.e as dbg
include euphoria/symstruct.e as layout
include std/dll.e as dll
include std/error.e as errors
include std/machine.e as mem

constant word = mem:ADDRESS_LENGTH, buffer = mem:allocate(2*word,1),
    IA_SYMTAB = 1, IA_SLIST = 2, IA_OPS = 3, IA_FILE_NAME = 5, IA_TRACE_OFF = 6, IA_IS_NOVALUE = 12,
    M_NORMAL = 1, M_BLOCK = 4, routines = {27,501,504}, OP_TRACE = 1,
    STARTLINE = 58, DISPLAY_VAR = 87, EXIT_BLOCK = 206, REF_TEMP = 207, NOVALUE_TEMP = 209
atom lines, filenames, symbols, symbols_end
integer novalue, stop_rid, trace_off
public atom top = 0
public integer current = 0
sequence owners = {}, names = repeat(0,256), calls = {}, exits = {}, opcodes = {}

public function file_no(integer gline)
    return peek(lines + layout:SL_SIZE*gline + layout:SL_FILE_NO)
end function

public function line_no(integer gline)
    return peek2u(lines + layout:SL_SIZE*gline + layout:SL_LINE)
end function

public function filename(integer id)
    if atom(names[id+1]) then
        names[id+1] = peek_string(peek_pointer(filenames+id*word))
    end if
    return names[id+1]
end function

public function unassigned(atom slot)
    return c_func(novalue,{slot})
end function

function is_block(atom sym)
    if sym <= symbols or sym > symbols_end or remainder(sym-symbols,layout:ST_ENTRY_SIZE) then return 0 end if
    return peek(sym+layout:ST_MODE) = M_BLOCK
end function

public function visible(atom sym, integer gline)
    if peek(sym+layout:ST_MODE) != M_NORMAL then return 1 end if
    atom scope = peek_pointer(sym+layout:ST_DECLARED_IN)
    if not is_block(scope) then return 1 end if
    integer first = peek4u(scope+layout:ST_FIRST_LINE), last = peek4u(scope+layout:ST_LAST_LINE)
    if not last then return 1 end if
    return first <= gline and gline <= last
end function

-- A block's locals are cleared by EXIT_BLOCK before the trace event
-- for its closing line. Index the last assignment, if present, so that
-- the hook can observe the caller while those locals are still live.
procedure index_exit(atom pc, atom start, integer previous, integer closing)
    if not previous or pc < start+2*word or peek_pointer(pc-2*word) != opcodes[EXIT_BLOCK] then return end if
    atom block = peek_pointer(pc-word)
    if not is_block(block) or peek4u(block+layout:ST_LAST_LINE) != closing then return end if
    atom cursor = pc-2*word, assigned = 0
    -- The compiler may release temporary values after DISPLAY_VAR.
    while cursor >= start+2*word and find(peek_pointer(cursor-2*word),opcodes[REF_TEMP..NOVALUE_TEMP]) do
        cursor -= 2*word
    end while
    if cursor >= start+2*word and peek_pointer(cursor-2*word) = opcodes[DISPLAY_VAR] then
        assigned = peek_pointer(cursor-word)
    end if
    exits[previous] = {closing,block,assigned}
end procedure

-- STARTLINE operands index the global source line table. They distinguish
-- actual VM stops from comments, signatures and untraced declarations.
procedure index_code(atom sym, atom opcode)
    atom code = peek_pointer(sym+layout:ST_CODE)
    if code <= word then return end if
    integer size = peek_pointer(code-word), previous = 0
    atom start = code
    for i = 0 to size-2 do
        if peek_pointer(code+i*word) != opcode then continue end if
        atom gline = peek_pointer(code+(i+1)*word)
        if gline > 0 and gline <= length(owners)
                and and_bits(peek(lines+gline*layout:SL_SIZE+layout:SL_OPTIONS),OP_TRACE) then
            owners[gline] = sym
            index_exit(code+i*word,start,previous,gline)
            previous = gline
            start = code+(i+2)*word
        end if
    end for
end procedure

function trace_sources(sequence info)
    symbols = info[IA_SYMTAB]
    symbols_end = symbols+peek_pointer(symbols)*layout:ST_ENTRY_SIZE
    if info[IA_OPS] then
        opcodes = peek_pointer({info[IA_OPS],NOVALUE_TEMP})
    else
        for i = 1 to NOVALUE_TEMP do opcodes &= i end for
    end if
    owners = repeat(0,peek_pointer(lines))
    exits = repeat(0,length(owners))
    for i = 1 to peek_pointer(symbols) do
        atom sym = symbols+i*layout:ST_ENTRY_SIZE
        if peek(sym+layout:ST_MODE) != M_NORMAL or not find(peek4s(sym+layout:ST_TOKEN),routines) then continue end if
        if not peek_pointer(sym+layout:ST_NAME) then continue end if
        if not top and equal(dbg:get_name(sym),"<TopLevel>") then top = sym end if
        if top then index_code(sym,opcodes[STARTLINE]) end if
    end for

    sequence stops = repeat({},256), sources = {}
    for gline = 1 to length(owners) do
        if owners[gline] then
            integer file = file_no(gline)
            if file > 1 then stops[file+1] &= line_no(gline) end if
        end if
    end for
    for file = 2 to 255 do
        if length(stops[file+1]) then
            sources = append(sources,{filename(file),stops[file+1]})
        end if
    end for
    return sources
end function

-- An activation is the routine and its current saved-private block.
-- Recursion pushes another block. A return restores the previous one.
-- Only compare saved addresses. The VM owns their lifetime.
function track()
    atom sym = owners[current]
    if not sym then return 0 end if
    atom saved = peek_pointer(sym+layout:ST_SAVED_PRIVATES)
    for i = length(calls) to 1 by -1 do
        if calls[i][1] = sym and calls[i][2] = saved then
            if i < length(calls) then calls = calls[1..i] end if
            if length(calls[i][4]) and calls[i][4][1] != current then calls[i][4] = {} end if
            calls[i][3] = current
            return i
        end if
    end for
    -- The VM can return and immediately dispatch another routine on
    -- the same source line, without a trace event in the caller.
    while length(calls) and peek4s(calls[$][1]+layout:ST_RESIDENT_TASK) = -1 do
        calls = remove(calls,length(calls))
    end while
    calls = append(calls,{sym,saved,current,{}})
    return length(calls)
end function

public function block_exit()
    return exits[calls[$][3]]
end function

public procedure remember(integer closing, sequence values)
    calls[$][4] = {closing,values}
end procedure

public function last_values()
    sequence saved = calls[$][4]
    if length(saved) and saved[1] = calls[$][3] then return saved[2] end if
    return {}
end function

public function stack()
    sequence frames = {}
    for i = length(calls) to 1 by -1 do
        atom sym = calls[i][1]
        integer gline = calls[i][3]
        frames = append(frames,{dbg:get_name(sym),filename(file_no(gline)),line_no(gline),sym,0,gline})
        if length(frames) >= 128 then exit end if
    end for
    return frames
end function

function show_line()
    current = peek_pointer(buffer)
    return 0
end function

function debug_screen()
    -- File 1 is the generated driver, including its final trace(0).
    if current > 0 and current <= length(owners) and file_no(current) != 1 then
        integer depth = track()
        if depth then call_proc(stop_rid,{depth,0}) end if
    end if
    return 0
end function

function display_variable()
    if not length(calls) then return 0 end if
    -- No STARTLINE separates a return from assignment of its result.
    -- Ignore finished invocations, including recursive frames whose
    -- private block was restored by the VM.
    integer depth = length(calls)
    while depth do
        atom sym = calls[depth][1]
        if peek4s(sym+layout:ST_RESIDENT_TASK) != -1 and
                peek_pointer(sym+layout:ST_SAVED_PRIVATES) = calls[depth][2] then exit end if
        depth -= 1
    end while
    if not depth then return 0 end if
    integer line = calls[depth][3]
    object boundary = exits[line]
    if atom(boundary) or boundary[3] != peek_pointer(buffer) then return 0 end if
    if depth < length(calls) then calls = calls[1..depth] end if
    current = line
    call_proc(stop_rid,{depth,1})
    return 0
end function

function ignore()
    return 0
end function

function ignore_symbol(atom sym)
    return 0
end function

-- TraceOn would make the Windows VM wait for a console key even with
-- -batch. Let the application report its own error, then disable tracing.
function on_crash(integer code)
    c_proc(trace_off,{})
    return 0
end function

public function initialize(integer rid)
    stop_rid = rid
    atom init = machine_func(dbg:M_INIT_DEBUGGER,{})
    integer register = dll:define_c_func("",{'+',init},{dll:E_SEQUENCE},dll:E_SEQUENCE)
    atom skip = dll:call_back('+' & routine_id("ignore")),
        erase = dll:call_back('+' & routine_id("ignore_symbol"))
    sequence info = c_func(register,{{buffer,dll:call_back('+' & routine_id("show_line")),
        dll:call_back('+' & routine_id("display_variable")),skip,
        dll:call_back('+' & routine_id("debug_screen")),erase,erase}})
    lines = info[IA_SLIST]
    filenames = info[IA_FILE_NAME]
    novalue = dll:define_c_func("",{'+',info[IA_IS_NOVALUE]},{dll:C_POINTER},dll:C_INT)
    trace_off = dll:define_c_proc("",{'+',info[IA_TRACE_OFF]},{})
    errors:crash_routine(routine_id("on_crash"))
    return trace_sources(info)
end function
