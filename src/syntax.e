-- Check a snapshot with OpenEuphoria's parser without running the program.
namespace syntax

include std/convert.e as convert
include std/filesys.e as fs
include std/io.e as io
include std/search.e as search
include std/sequence.e as seq
include std/text.e as text
include debug_process.e as child
include documents.e as docs
include json.e
include paths.e
include rpc.e

constant pause = 0.35, timeout = 10, snapshot = "buffer.ex"
sequence queue = {}, active = {}, directory = ""
atom deadline = 0

-- The interpreter points at a byte (often the last byte of a token). LSP
-- ranges use UTF-16, so pass complete token offsets to docs:diagnostics.
function error_range(sequence doc, integer row, integer column, integer eof)
    sequence starts = doc[LINES], tokens = doc[PARSED][docs:TOKENS]
    integer at = length(doc[SOURCE])+1
    if not eof and row >= 1 and row <= length(starts) then
        at = starts[row]+column
    end if
    for i = length(tokens) to 1 by -1 do
        sequence t = tokens[i]
        if t[FIRST] <= at and not equal(t[KIND],"comment") then
            return {t[FIRST],t[AFTER]}
        end if
    end for
    return {1,1}
end function

-- Read only our private report. Never attribute errors in a separate
-- included file or a reference-resolution dump to this buffer.
function read_problem(sequence doc)
    integer handle = open(paths:join(directory,"ex.err"),"rb")
    if handle = -1 then return {} end if
    sequence data = io:get_bytes(handle,16384)
    close(handle)
    sequence lines = seq:split(search:match_replace("\r",data,""),'\n')
    if length(lines) < 4 then return {} end if
    integer colon = search:rfind(':',lines[1])
    if not colon then return {} end if
    sequence reported = paths:key(lines[1][1..colon-1])
    if not equal(reported,paths:key(paths:join(directory,snapshot))) and
            not equal(reported,snapshot) then return {} end if
    integer row = convert:to_integer(lines[1][colon+1..$])
    sequence message = lines[2]
    if row < 1 or length(message) < 9 or message[1] != '<' or not equal(message[6..8],">::") then
        return {}
    end if
    sequence code = message[2..5]
    -- Standalone .e files may depend on declarations in the including
    -- program. Missing includes are checked separately against open buffers.
    if find(code,{"0019","0052","0074","0133","0157"}) then return {} end if
    message = text:trim(message[9..$])
    if not json:valid_utf8(message) then message = paths:utf8(message) end if
    if not length(message) or not json:valid_utf8(message) then return {} end if
    integer caret = find('^',lines[4])
    if not caret then return {} end if
    sequence range = error_range(doc,row,caret-1,equal(lines[3],"<end-of-file>"))
    return range & {message,code}
end function

procedure cleanup()
    if length(directory) then
        fs:delete_file(paths:join(directory,snapshot))
        fs:delete_file(paths:join(directory,"ex.err"))
        fs:remove_directory(directory)
        directory = ""
    end if
    active = {}
end procedure

-- One child per server, one queued check per document. A new edit or
-- close invalidates the old result even when a client reuses a version.
public procedure cancel(sequence uri = "")
    for i = length(queue) to 1 by -1 do
        if not length(uri) or equal(queue[i][1][URI],uri) then
            queue = remove(queue,i)
        end if
    end for
    if length(active) and (not length(uri) or equal(active[URI],uri)) then
        child:stop()
        cleanup()
    end if
end procedure

public procedure publish(sequence doc)
    cancel(doc[URI])
    sequence result = docs:diagnostics(doc)
    rpc:notify("textDocument/publishDiagnostics",result)
    if docs:native_syntax and length(docs:library) and length(doc[SOURCE])
            and not length(json:items(json:get(result,"diagnostics"))) then
        queue = append(queue,{doc,time()+pause})
    end if
end procedure

function launch(sequence doc)
    sequence sdk = paths:join(docs:library,"..")
    ifdef WINDOWS then
        sequence exe = paths:join(sdk,"bin/eui.exe")
    elsedef
        sequence exe = paths:join(sdk,"bin/eui")
    end ifdef
    if fs:file_type(exe) != fs:FILETYPE_FILE then return 0 end if
    sequence args = {"-batch","-test","-eudir",paths:utf8(sdk)}
    -- Use the same include directories as the LSP. Don't run the checker in
    -- the workspace or forward arbitrary command-line options from eu.cfg.
    docs:begin_request()
    sequence dirs = docs:search_dirs(doc[PATH])
    for i = 1 to length(dirs) do
        sequence path = paths:utf8(dirs[i])
        if fs:absolute_path(path) and not find('"',path) and not find(0,path) then
            args &= {"-i",path}
        end if
    end for
    -- Keep snapshots out of reference and rename searches even when the
    -- user's TEMP directory is inside the open workspace.
    sequence stage = fs:temp_file("",".euphoria-lsp-check-","")
    if not length(stage) or not fs:create_directory(stage,448,0) then return 0 end if
    directory = stage
    -- Give eui the same absolute name we check in ex.err. Resolving a
    -- relative name after chdir can add /private to /var or /tmp on macOS.
    sequence file = paths:join(directory,snapshot)
    if io:write_file(file,doc[SOURCE]) != 1 then return 0 end if
    sequence error = child:start(paths:utf8(exe),append(args,paths:utf8(file)),paths:utf8(directory))
    if length(error) then return 0 end if
    active = doc
    deadline = time()+timeout
    return 1
end function

-- Called only while there's pending work. Keep servicing LSP requests during
-- the debounce interval and while eui is parsing.
public function busy()
    if length(active) then
        sequence event = child:poll()
        if equal(event[1],"exit") then
            if event[2] then
                sequence problem = read_problem(active)
                if length(problem) then
                    rpc:notify("textDocument/publishDiagnostics",docs:diagnostics(active,{problem}))
                end if
            end if
            cleanup()
        elsif equal(event[1],"error") or time() >= deadline then
            child:stop()
            cleanup()
        end if
    end if
    if not length(active) and length(queue) and time() >= queue[1][2] then
        sequence doc = queue[1][1]
        queue = remove(queue,1)
        if not launch(doc) then cleanup() end if
    end if
    return length(active) or length(queue)
end function
