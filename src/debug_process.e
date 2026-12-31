namespace child

include std/dll.e as dll
include std/machine.e as mem
include std/math.e as math
include std/search.e as search
include std/sort.e as sorting
include std/text.e as text
include debug_channel.e as channel

ifdef WINDOWS then
    constant kernel = dll:open_dll("kernel32.dll"),
        pointer = dll:C_POINTER, dword = dll:C_UINT, bool = dll:C_INT,
        create_pipe = dll:define_c_func(kernel, "CreatePipe", {pointer, pointer, pointer, dword}, bool),
        set_handle_info = dll:define_c_func(kernel, "SetHandleInformation", {pointer, dword, dword}, bool),
        create_file = dll:define_c_func(kernel, "CreateFileW",
            {pointer, dword, dword, pointer, dword, dword, pointer}, pointer),
        create_process = dll:define_c_func(kernel, "CreateProcessW",
            {pointer, pointer, pointer, pointer, bool, dword, pointer, pointer, pointer, pointer}, bool),
        init_attributes = dll:define_c_func(kernel, "InitializeProcThreadAttributeList",
            {pointer, dword, dword, pointer}, bool),
        update_attribute = dll:define_c_func(kernel, "UpdateProcThreadAttribute",
            {pointer, dword, pointer, pointer, pointer, pointer, pointer}, bool),
        delete_attributes = dll:define_c_proc(kernel, "DeleteProcThreadAttributeList", {pointer}),
        create_job = dll:define_c_func(kernel, "CreateJobObjectW", {pointer, pointer}, pointer),
        set_job_info = dll:define_c_func(kernel, "SetInformationJobObject", {pointer, dll:C_INT, pointer, dword}, bool),
        assign_job = dll:define_c_func(kernel, "AssignProcessToJobObject", {pointer, pointer}, bool),
        terminate_job = dll:define_c_func(kernel, "TerminateJobObject", {pointer, dword}, bool),
        resume_thread = dll:define_c_func(kernel, "ResumeThread", {pointer}, dword),
        terminate_process = dll:define_c_func(kernel, "TerminateProcess", {pointer, dword}, bool),
        wait_process = dll:define_c_func(kernel, "WaitForSingleObject", {pointer, dword}, dword),
        get_exit_code = dll:define_c_func(kernel, "GetExitCodeProcess", {pointer, pointer}, bool),
        close_handle = dll:define_c_func(kernel, "CloseHandle", {pointer}, bool),
        last_error = dll:define_c_func(kernel, "GetLastError", {}, dword),
        get_environment = dll:define_c_func(kernel, "GetEnvironmentStringsW", {}, pointer),
        free_environment = dll:define_c_func(kernel, "FreeEnvironmentStringsW", {pointer}, bool),
        utf8_to_wide = dll:define_c_func(kernel, "MultiByteToWideChar",
            {dword, dword, pointer, dll:C_INT, pointer, dll:C_INT}, dll:C_INT),
        word_size = mem:ADDRESS_LENGTH,
        inherit_handle = 1, read_access = #80000000, share_read_write = 3, open_existing = 3,
        use_show_window = #1, use_std_handles = #100, handle_list_attribute = #20002,
        create_suspended = #4, extended_startup_info = #80000,
        unicode_environment = #400, create_no_window = #08000000,
        job_extended_limits = 9, job_kill_on_close = #2000,
        wait_signaled = 0, wait_timeout = 258, failed_dword = #FFFFFFFF

    ifdef BITS64 then
        constant startup_size = 104, flags_offset = 60, handles_offset = 80,
            security_size = 24, inherit_offset = 16, job_info_size = 144
    elsedef
        constant startup_size = 68, flags_offset = 44, handles_offset = 56,
            security_size = 12, inherit_offset = 8, job_info_size = 112
    end ifdef

    enum STDOUT_PIPE, STDERR_PIPE, REPLY_PIPE, REQUEST_PIPE
    sequence pipes = repeat(0, REQUEST_PIPE)
    constant output_kinds = {"stdout", "stderr", "message"}
    integer next_pipe = STDOUT_PIPE
    atom process = 0, job = 0

    procedure put_pointer(atom address, atom value)
        ifdef BITS64 then
            poke8(address, value)
        elsedef
            poke4(address, value)
        end ifdef
    end procedure

    function get_pointer(atom address)
        ifdef BITS64 then
            return peek8u(address)
        elsedef
            return peek4u(address)
        end ifdef
    end function

    function windows_error(sequence action)
        return sprintf("%s (Windows error %d)", {action, c_func(last_error, {})})
    end function

    procedure close_handles(sequence handles)
        for i = 1 to length(handles) do
            if handles[i] then
                c_func(close_handle, {handles[i]})
            end if
        end for
    end procedure

    function wide_string(sequence input)
        atom bytes = mem:allocate_string(input, 1)
        integer units = c_func(utf8_to_wide, {65001, 8, bytes, -1, 0, 0})
        if not units then
            return 0
        end if
        atom result = mem:allocate(2 * units, 1)
        if not c_func(utf8_to_wide, {65001, 8, bytes, -1, result, units}) then
            return 0
        end if
        return result
    end function

    function command_line_for(sequence eui, sequence arguments)
        if not length(eui) or find(0, eui) or find('"', eui) then
            return 0
        end if
        sequence command = '"' & eui & '"'
        for i = 1 to length(arguments) do
            sequence value = arguments[i]
            if find(0, value) then
                return 0
            end if
            -- OpenEuphoria 4.1 uses a leading quote as a delimiter and
            -- interprets escaped quotes differently from the Windows CRT.
            if length(value) and value[1] != '"' and not find(' ', value) and
                    not find('\t', value) and not find('\n', value) then
                command &= ' ' & value
                continue
            end if
            if match("\"\"", value) then
                return 0
            end if
            command &= " \"" & search:match_replace("\"", value, "\\\"")
            if length(value) and find(value[$], "\\\"") then
                if i != length(arguments) then
                    return 0
                end if
            else
                command &= '"'
            end if
        end for
        return command
    end function

    function child_environment(atom request, atom reply)
        atom environment = c_func(get_environment, {})
        if not environment then
            return 0
        end if
        sequence read_name = "EU_DAP_READ=", write_name = "EU_DAP_WRITE=",
            entries = {}
        atom cursor = environment
        while peek2u(cursor) do
            atom start_at = cursor
            while peek2u(cursor) do
                cursor += 2
            end while
            sequence item = peek2u({start_at, (cursor - start_at) / 2}),
                uppercase = text:upper(item)
            if match(read_name, uppercase) != 1 and match(write_name, uppercase) != 1 and
                    match("EUCONS=", uppercase) != 1 then
                entries = append(entries, {uppercase, item})
            end if
            cursor += 2
        end while
        c_func(free_environment, {environment})
        sequence reader = read_name & sprintf("%.0f", request),
            writer = write_name & sprintf("%.0f", reply)
        -- OpenEuphoria 4.1 sends standard error to its console unless EUCONS is set.
        entries = sorting:sort(entries & {{reader, reader}, {writer, writer}, {"EUCONS=1", "EUCONS=1"}})
        sequence block = {}
        for i = 1 to length(entries) do
            block &= entries[i][2] & 0
        end for
        block &= 0
        atom result = mem:allocate(2 * length(block), 1)
        poke2(result, block)
        return result
    end function

    function inherited_pipe(atom security, integer parent_reads)
        atom ends = mem:allocate(2 * word_size, 1)
        if not c_func(create_pipe, {ends, ends + word_size, security, 65536}) then
            return {0, 0, windows_error("Could not create a debuggee pipe")}
        end if
        atom reader = get_pointer(ends), writer = get_pointer(ends + word_size)
        atom parent_end = writer, child_end = reader
        if parent_reads then
            parent_end = reader
            child_end = writer
        end if
        if not c_func(set_handle_info, {parent_end, inherit_handle, 0}) then
            sequence error = windows_error("Could not protect the adapter's pipe handle")
            close_handles({reader, writer})
            return {0, 0, error}
        end if
        return {parent_end, child_end, ""}
    end function

    function new_job()
        atom handle = c_func(create_job, {0, 0})
        if not handle then
            return {0, windows_error("Could not create the debuggee job")}
        end if
        atom limits = mem:allocate(job_info_size, 1)
        mem_set(limits, 0, job_info_size)
        poke4(limits + 16, job_kill_on_close)
        if not c_func(set_job_info, {handle, job_extended_limits, limits, job_info_size}) then
            sequence error = windows_error("Could not set the debuggee job limits")
            close_handles({handle})
            return {0, error}
        end if
        return {handle, ""}
    end function

    function spawn(atom app, atom command, atom cwd, atom environment, sequence handles)
        atom attr_size = mem:allocate(word_size, 1)
        put_pointer(attr_size, 0)
        c_func(init_attributes, {0, 1, 0, attr_size})
        atom size = get_pointer(attr_size)
        if not size then
            return {0, 0, windows_error("Could not size the debuggee handle list")}
        end if
        atom attributes = mem:allocate(size, 1)
        if not c_func(init_attributes, {attributes, 1, 0, attr_size}) then
            return {0, 0, windows_error("Could not initialize the debuggee handle list")}
        end if
        atom handles_bytes = length(handles) * word_size,
            handle_list = mem:allocate(handles_bytes, 1),
            startup = mem:allocate(startup_size + word_size, 1),
            result = mem:allocate(2 * word_size + 8, 1)
        for i = 1 to length(handles) do
            put_pointer(handle_list + (i - 1) * word_size, handles[i])
        end for
        mem_set(startup, 0, startup_size + word_size)
        poke4(startup, startup_size + word_size)
        poke4(startup + flags_offset, use_std_handles + use_show_window)
        put_pointer(startup + handles_offset, handles[1])
        put_pointer(startup + handles_offset + word_size, handles[2])
        put_pointer(startup + handles_offset + 2 * word_size, handles[3])
        put_pointer(startup + startup_size, attributes)

        sequence launched = {0, 0, ""}
        if not c_func(update_attribute, {attributes, 0, handle_list_attribute,
                handle_list, handles_bytes, 0, 0}) then
            launched[3] = windows_error("Could not set the debuggee handle list")
        elsif not c_func(create_process, {app, command, 0, 0, 1,
                create_no_window + create_suspended + extended_startup_info + unicode_environment,
                environment, cwd, startup, result}) then
            launched[3] = windows_error("Could not start OpenEuphoria")
        else
            launched[1] = get_pointer(result)
            launched[2] = get_pointer(result + word_size)
        end if
        c_proc(delete_attributes, {attributes})
        return launched
    end function

    procedure close_session()
        close_handles(pipes & {process, job})
        pipes = repeat(0, REQUEST_PIPE)
        process = 0
        job = 0
    end procedure

    public function start(sequence eui, sequence arguments, sequence cwd)
        if process then
            return "A debuggee is already running"
        end if
        object command = command_line_for(eui, arguments)
        if atom(command) or find(0, cwd) then
            return "OpenEuphoria cannot represent the requested Windows command line"
        end if
        atom app = wide_string(eui), line = wide_string(command), directory = 0
        if length(cwd) then
            directory = wide_string(cwd)
        end if
        if not app or not line or (length(cwd) and not directory) then
            return "Debuggee paths and arguments must be valid UTF-8"
        end if
        atom security = mem:allocate(security_size, 1)
        mem_set(security, 0, security_size)
        poke4(security, security_size)
        poke4(security + inherit_offset, 1)

        sequence inherited = {}
        for i = 1 to REQUEST_PIPE do
            sequence pipe = inherited_pipe(security, i != REQUEST_PIPE)
            if not pipe[1] then
                close_handles(inherited)
                close_session()
                return pipe[3]
            end if
            pipes[i] = pipe[1]
            inherited = append(inherited, pipe[2])
        end for
        atom nul_name = wide_string("NUL"),
            nul_handle = c_func(create_file, {nul_name, read_access, share_read_write,
                security, open_existing, 0, 0})
        if nul_handle = power(256, word_size) - 1 then
            sequence error = windows_error("Could not open NUL for the debuggee")
            close_handles(inherited)
            close_session()
            return error
        end if
        inherited = prepend(inherited, nul_handle)

        atom environment = child_environment(inherited[1 + REQUEST_PIPE], inherited[1 + REPLY_PIPE])
        if not environment then
            sequence error = windows_error("Could not read the debuggee environment")
            close_handles(inherited)
            close_session()
            return error
        end if
        sequence created_job = new_job()
        if not created_job[1] then
            close_handles(inherited)
            close_session()
            return created_job[2]
        end if
        job = created_job[1]
        sequence launched = spawn(app, line, directory, environment, inherited)
        close_handles(inherited)
        if not launched[1] then
            close_session()
            return launched[3]
        end if
        process = launched[1]
        atom thread = launched[2]
        sequence error = ""
        if not c_func(assign_job, {job, process}) then
            error = windows_error("Could not assign OpenEuphoria to the debuggee job")
        elsif c_func(resume_thread, {thread}) = failed_dword then
            error = windows_error("Could not resume OpenEuphoria")
        end if
        close_handles({thread})
        if length(error) then
            c_func(terminate_process, {process, 1})
            c_func(wait_process, {process, 1000})
            close_session()
            return error
        end if
        next_pipe = STDOUT_PIPE
        return ""
    end function

    public function send(sequence message)
        return pipes[REQUEST_PIPE] and channel:send(pipes[REQUEST_PIPE], message)
    end function

    public procedure stop()
        if process then
            c_func(terminate_job, {job, 1})
            c_func(wait_process, {process, 1000})
        end if
        close_session()
    end procedure

    public function poll()
        if not process then
            return {"idle", 0}
        end if
        atom status = c_func(wait_process, {process, 0})
        if status = wait_signaled and job then
            -- Closing the job also ends descendants that inherited any pipe.
            close_handles({job})
            job = 0
        elsif status != wait_signaled and status != wait_timeout then
            sequence error = windows_error("Could not check the debuggee process")
            stop()
            return {"error", error}
        end if

        for i = STDOUT_PIPE to REPLY_PIPE do
            integer stream = next_pipe
            next_pipe = remainder(next_pipe, REPLY_PIPE) + 1
            atom handle = pipes[stream]
            if not handle then
                continue
            end if
            atom available = channel:ready(handle)
            if available > 0 then
                object data
                if stream = REPLY_PIPE then
                    data = channel:receive(handle)
                else
                    data = channel:read(handle, math:min({available, 16384}))
                end if
                if sequence(data) then
                    return {output_kinds[stream], data}
                end if
                available = -1
            end if
            if available < 0 then
                close_handles({handle})
                pipes[stream] = 0
            end if
        end for

        if status = wait_signaled then
            atom code = mem:allocate(4, 1)
            if not c_func(get_exit_code, {process, code}) then
                sequence error = windows_error("Could not read the debuggee exit code")
                close_session()
                return {"error", error}
            end if
            close_session()
            return {"exit", peek4u(code)}
        end if
        return {"idle", 0}
    end function
elsedef
    -- One process group per launch. Keep DAP framing, the hook and the
    -- program's two output streams on different pipes, without a shell.
    constant libc = dll:open_dll({"libc.so.6", "/usr/lib/libSystem.B.dylib", ""}),
        int = dll:C_INT, ptr = dll:C_POINTER,
        c_pipe = dll:define_c_func(libc, "pipe", {ptr}, int),
        c_close = dll:define_c_func(libc, "close", {int}, int),
        c_open = dll:define_c_func(libc, "open", {ptr,int}, int),
        c_dup2 = dll:define_c_func(libc, "dup2", {int,int}, int),
        c_fork = dll:define_c_func(libc, "fork", {}, int),
        c_setpgid = dll:define_c_func(libc, "setpgid", {int,int}, int),
        c_setenv = dll:define_c_func(libc, "setenv", {ptr,ptr,int}, int),
        c_chdir = dll:define_c_func(libc, "chdir", {ptr}, int),
        c_execv = dll:define_c_func(libc, "execv", {ptr,ptr}, int),
        c_exit = dll:define_c_proc(libc, "_exit", {int}),
        c_waitpid = dll:define_c_func(libc, "waitpid", {int,ptr,int}, int),
        c_kill = dll:define_c_func(libc, "kill", {int,int}, int),
        c_signal = dll:define_c_func(libc, "signal", {int,ptr}, ptr),
        streams = {"stdout", "stderr", "message"}

    integer pid = 0, cursor = 1, exit_status = -1
    sequence handles = {}

    procedure close_fds(sequence list)
        for i = 1 to length(list) do
            if list[i] >= 0 then c_func(c_close, {list[i]}) end if
        end for
    end procedure

    function export_fd(sequence key, integer fd)
        atom name = mem:allocate_string(key,1),
             value = mem:allocate_string(sprintf("%d",fd),1)
        return c_func(c_setenv,{name,value,1}) = 0
    end function

    procedure run_child(sequence inherited, atom exe, atom argv, atom directory)
        close_fds(handles)
        atom devnull = mem:allocate_string("/dev/null",1)
        integer input = c_func(c_open, {devnull,0})
        if input < 0 or c_func(c_setpgid, {0,0}) != 0 or
                c_func(c_chdir, {directory}) != 0 or
                c_func(c_dup2, {input,0}) < 0 or
                c_func(c_dup2, {inherited[1],1}) < 0 or
                c_func(c_dup2, {inherited[2],2}) < 0 or
                not export_fd("EU_DAP_READ", inherited[4]) or
                not export_fd("EU_DAP_WRITE", inherited[3]) then
            c_proc(c_exit,{126})
        end if
        close_fds({input,inherited[1],inherited[2]})
        c_func(c_execv, {exe,argv})
        c_proc(c_exit,{127})
    end procedure

    public function start(sequence eui, sequence arguments, sequence cwd)
        if pid then return "An interpreter is already running" end if
        atom pair = mem:allocate(8,1)
        sequence inherited = {}
        handles = {}
        for i = 1 to 4 do
            if c_func(c_pipe, {pair}) != 0 then
                close_fds(handles & inherited)
                handles = {}
                return "Failed to create interpreter pipes"
            end if
            sequence ends = peek4s({pair,2})
            integer parent = 1 + (i = 4)
            handles &= ends[parent]
            inherited &= ends[3-parent]
        end for
        atom exe = mem:allocate_string(eui,1), directory = mem:allocate_string(cwd,1),
            argv = mem:allocate_string_pointer_array(prepend(arguments,eui),1)
        pid = c_func(c_fork,{})
        if pid = 0 then run_child(inherited, exe, argv, directory) end if
        close_fds(inherited)
        if pid < 0 then
            pid = 0
            close_fds(handles)
            handles = {}
            return "Failed to start interpreter"
        end if
        -- The child also sets its group to avoid a race with execv.
        c_func(c_setpgid, {pid,pid})
        c_func(c_signal,{13,1}) -- SIGPIPE: a closed pipe is a failed write
        exit_status = -1
        cursor = 1
        return ""
    end function

    public function send(sequence message)
        if not pid or exit_status >= 0 then return 0 end if
        return channel:send(handles[4],message)
    end function

    public procedure stop()
        if pid and exit_status < 0 then
            if c_func(c_kill, {-pid,9}) != 0 then c_func(c_kill, {pid,9}) end if
            c_func(c_waitpid, {pid,0,0})
        end if
        close_fds(handles)
        handles = {}
        pid = 0
    end procedure

    public function poll()
        if not pid then return {"idle",0} end if
        if exit_status < 0 then
            atom status = mem:allocate(4,1)
            integer ended = c_func(c_waitpid, {pid,status,1}) -- WNOHANG
            if ended = pid then
                integer value = peek4u(status), sig = and_bits(value,127)
                if sig then exit_status = 128 + sig else exit_status = floor(value/256) end if
                c_func(c_kill, {-pid,9})
            elsif ended < 0 then
                exit_status = 1
                stop()
                return {"error","Could not read the interpreter exit status"}
            end if
        end if
        for i = 1 to 3 do
            integer stream = cursor
            cursor = remainder(cursor,3)+1
            integer handle = handles[stream]
            if handle < 0 then continue end if
            integer available = channel:ready(handle)
            if not available then continue end if
            if available > 0 then
                object data
                if stream = 3 then data = channel:receive(handle)
                else data = channel:read(handle,16384) end if
                if sequence(data) then return {streams[stream],data} end if
            end if
            c_func(c_close,{handle})
            handles[stream] = -1
        end for
        if exit_status >= 0 then
            stop()
            return {"exit",exit_status}
        end if
        return {"idle",0}
    end function
end ifdef
