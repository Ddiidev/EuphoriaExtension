namespace launch

include std/filesys.e as fs
include std/io.e as io
include std/search.e as search
include json.e
include paths.e
include project.e
include toolchain.e as tools
include debug_process.e as child

sequence wrapper = "", eui = "", arguments = {}, directory = "", report = ""
object previous_report = -1
sequence program = ""

public procedure cleanup()
    if length(wrapper) then
        fs:delete_file(wrapper)
        wrapper = ""
    end if
end procedure

function safe_path(object value)
    if not json:is_string(value) or not length(value) then return 0 end if
    if not equal(paths:utf8(paths:native(value)),value) then return 0 end if
    for i = 1 to length(value) do
        if value[i] < 32 or value[i] = '"' then return 0 end if
    end for
    return 1
end function

function default_hook()
    sequence args = command_line()
    ifdef EUI then
        return paths:utf8(paths:join(tools:parent_dir(args[2]),"debug_hook.e"))
    elsedef
        return paths:utf8(paths:join(tools:parent_dir(args[1]),"../src/debug_hook.e"))
    end ifdef
end function

-- DAP strings are UTF-8. The interpreter reads its source file names
-- using the Windows code page; never embed unvalidated text in an include.
public function prepare(object config)
    object file = json:get(config,"program"), cwd = json:get(config,"cwd",""),
        sdk = json:get(config,"euphoriaDir",""), hook = json:get(config,"hookPath",default_hook())
    if not safe_path(file) or not safe_path(hook) then
        return "Expected valid local Euphoria source and debug hook paths."
    end if
    if not equal(cwd,"") and not safe_path(cwd) then return "Invalid working directory." end if
    if not equal(sdk,"") and not safe_path(sdk) then return "Invalid euphoriaDir." end if
    sequence base = fs:current_dir()
    if length(cwd) then base = paths:join(base,paths:native(cwd)) end if
    program = paths:join(base,paths:native(file))
    if tools:is_directory(program) then
        if not length(cwd) then base = program end if
        sequence resolved = project:resolve(program)
        if length(resolved[2]) then return paths:utf8(resolved[2]) end if
        program = resolved[1]
    elsif not length(cwd) then
        base = tools:parent_dir(program)
    end if
    if not tools:is_file(program) then return "Program not found: " & file end if
    if not tools:is_directory(base) then return "Working directory not found: " & cwd end if
    directory = paths:utf8(base)
    report = paths:join(base,"ex.err")
    previous_report = fs:dir(report)
    hook = fs:canonical_path(paths:native(hook))
    if not tools:is_file(hook) then return "Euphoria debug hook not found. Reinstall the VSIX." end if

    if length(sdk) then
        eui = paths:join(paths:native(sdk),"bin/" & tools:executable_name("eui"))
    else
        eui = tools:find_program("eui")
    end if
    if not length(eui) or not tools:is_file(eui) then
        return "Set euphoriaLsp.euphoriaDir to an OpenEuphoria 4.1 installation containing bin/" &
            tools:executable_name("eui") & "."
    end if
    -- dirname() drops the drive letter on Windows. Keep the SDK on its own volume.
    sequence root = tools:parent_dir(fs:pathname(eui))
    if not tools:is_file(paths:join(root,"include/euphoria/debug/debug.e")) then
        return "Debugging requires OpenEuphoria 4.1 with include/euphoria/debug/debug.e. Check euphoriaLsp.euphoriaDir."
    end if
    eui = paths:utf8(eui)
    arguments = {"-batch","-eudir",paths:utf8(root)}
    object includes = json:get(config,"includePaths",json:arr()), args = json:get(config,"args",json:arr())
    if not json:is_arr(includes) or not json:is_arr(args) then return "args and includePaths must be arrays." end if
    includes = json:items(includes)
    args = json:items(args)
    for i = 1 to length(includes) do
        if not safe_path(includes[i]) then return "Invalid include directory." end if
        arguments &= {"-i",paths:utf8(paths:join(base,paths:native(includes[i])))}
    end for
    for i = 1 to length(args) do
        if not json:is_string(args[i]) or find(0,args[i]) then return "Invalid program argument." end if
    end for
    wrapper = fs:temp_file("","euphoria-debug-","ex",1)
    -- Preserve the script name used to find resources relative to the
    -- main program. The real interpreter command line names the wrapper.
    sequence body = "without trace\nwith warning save\nwithout warning &= (override)\n" &
        "override function command_line()\n" &
        "    sequence argv = eu:command_line()\n" &
        "    argv[2] = \"" & search:match_replace("\\",program,"\\\\") & "\"\n" &
        "    return argv\nend function\nwith warning restore\n" &
        "include \"" & search:find_replace('\\',hook,'/') & "\"\n" &
        "with trace\ntrace(1)\ninclude \"" & search:find_replace('\\',program,'/') & "\"\n" &
        "trace(0)\n"
    if not length(wrapper) or io:write_file(wrapper,body) != 1 then
        cleanup()
        return "Unable to write the temporary Euphoria debug entry."
    end if
    arguments = append(arguments,paths:utf8(wrapper)) & args
    return ""
end function

-- The Windows interpreter may emit syntax/runtime diagnostics only in
-- ex.err. Never echo a pre-existing report or the variable dump below it.
public function diagnostic()
    if not length(report) or equal(previous_report,fs:dir(report)) then return "" end if
    integer handle = open(report,"rb")
    if handle = -1 then return "" end if
    sequence data = io:get_bytes(handle,2048)
    close(handle)
    integer first = find('\n',data)
    if first then
        integer second = find('\n',data,first+1)
        if second then data = data[1..second-1] end if
    end if
    if not json:valid_utf8(data) then data = paths:utf8(data) end if
    if not json:valid_utf8(data) then return "" end if
    return data
end function

public function start()
    return child:start(eui,arguments,directory)
end function
