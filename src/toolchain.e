namespace toolchain

include std/dll.e as dll
include std/filesys.e as fs
include std/io.e as io
include std/machine.e as mem
include std/os.e as os
include std/search.e as search
include std/sequence.e as seq
include std/text.e as text

public procedure finish(atom status)
    if equal(getenv("EUPHORIA_LSP_HOLD"), "1") then
        printf(1, "\nExit code %d. Press Enter to close.\n", status)
        io:flush(1)
        gets(0)
    end if
    abort(status)
end procedure

public procedure fail(sequence message)
    error_output("Euphoria: " & message & '\n')
    finish(1)
end procedure

public function path_join(sequence folder, sequence name)
    if length(folder) and folder[$] = fs:SLASH then
        return folder & name
    end if
    return folder & fs:SLASH & name
end function

public function parent_dir(sequence path)
    return fs:canonical_path(fs:pathname(path) & fs:SLASH)
end function

public function executable_name(sequence name)
    ifdef WINDOWS then
        return name & ".exe"
    elsedef
        return name
    end ifdef
end function

public function is_file(sequence path)
    return fs:file_type(path) = fs:FILETYPE_FILE
end function

public function is_directory(sequence path)
    return fs:file_type(path) = fs:FILETYPE_DIRECTORY
end function

sequence search_path = ""
object environment_path = getenv("PATH")
if sequence(environment_path) then
    search_path = environment_path
end if

public function find_program(sequence name, sequence preferred = "")
    sequence folders = seq:split(search_path, fs:PATHSEP)
    if length(preferred) then
        folders = prepend(folders, preferred)
    end if
    for i = 1 to length(folders) do
        sequence folder = text:trim(folders[i], "\" \t")
        if length(folder) then
            sequence candidate = path_join(folder, executable_name(name))
            if is_file(candidate) then
                return fs:canonical_path(candidate)
            end if
        end if
    end for
    return ""
end function

ifdef WINDOWS then
    constant kernel32 = dll:open_dll("kernel32.dll"),
        shell32 = dll:open_dll("shell32.dll"),
        pointer = dll:C_POINTER, dword = dll:C_UINT,
        create_process = dll:define_c_func(kernel32, "CreateProcessA",
            {pointer, pointer, pointer, pointer, dll:C_INT, dword,
             pointer, pointer, pointer, pointer}, dll:C_INT),
        get_std_handle = dll:define_c_func(kernel32, "GetStdHandle", {dword}, pointer),
        write_file = dll:define_c_func(kernel32, "WriteFile", {pointer, pointer, dword, pointer, pointer}, dll:C_INT),
        wait_for_child = dll:define_c_func(kernel32, "WaitForSingleObject",
            {pointer, dword}, dword),
        get_exit_code = dll:define_c_func(kernel32, "GetExitCodeProcess",
            {pointer, pointer}, dll:C_INT),
        close_handle = dll:define_c_func(kernel32, "CloseHandle", {pointer}, dll:C_INT),
        get_last_error = dll:define_c_func(kernel32, "GetLastError", {}, dword),
        get_command_line = dll:define_c_func(kernel32, "GetCommandLineW", {}, pointer),
        command_line_to_argv = dll:define_c_func(shell32, "CommandLineToArgvW", {pointer, pointer}, pointer),
        local_free = dll:define_c_func(kernel32, "LocalFree", {pointer}, pointer),
        to_ansi = dll:define_c_func(kernel32, "WideCharToMultiByte",
            {dword, dword, pointer, dll:C_INT, pointer, dll:C_INT, pointer, pointer}, dll:C_INT),
        set_environment = dll:define_c_func(kernel32, "SetEnvironmentVariableA",
            {pointer, pointer}, dll:C_INT),
        startf_use_std_handles = #100,
        infinite = #FFFFFFFF,
        handle_size = mem:ADDRESS_LENGTH

    ifdef BITS64 then
        constant startup_size = 104, flags_offset = 60, handles_offset = 80
    elsedef
        constant startup_size = 68, flags_offset = 44, handles_offset = 56
    end ifdef

    procedure write_handle(atom address, atom handle)
        ifdef BITS64 then
            poke8(address, handle)
        elsedef
            poke4(address, handle)
        end ifdef
    end procedure

    function read_handle(atom address)
        ifdef BITS64 then
            return peek8u(address)
        elsedef
            return peek4u(address)
        end ifdef
    end function

    public procedure error_output(sequence message)
        -- Euphoria can send its stderr to a console even when a caller redirected it.
        atom buffer = mem:allocate_string(message, 1), written = mem:allocate(4, 1)
        atom stderr = c_func(get_std_handle, {#FFFFFFF4})
        if not c_func(write_file, {stderr, buffer, length(message), written, 0}) then
            puts(2, message)
        end if
    end procedure

    function windows_argument(sequence value)
        -- Quote for the Windows C runtime. Backslashes are special only before quotes.
        if length(value) and not find(' ', value) and not find('\t', value) and
            not find('"', value) then
            return value
        end if
        sequence quoted = "\""
        integer slashes = 0
        for i = 1 to length(value) do
            integer byte = value[i]
            if byte = '\\' then
                slashes += 1
            elsif byte = '"' then
                quoted &= repeat('\\', 2 * slashes + 1) & byte
                slashes = 0
            else
                quoted &= repeat('\\', slashes) & byte
                slashes = 0
            end if
        end for
        return quoted & repeat('\\', 2 * slashes) & '"'
    end function

    function euphoria_argument(sequence value, integer last)
        -- The Windows Euphoria runtime only treats a leading quote as a delimiter.
        if length(value) and value[1] != '"' and not match(" ", value) and
            not find('\t', value) and not find('\n', value) then
            return value
        end if
        sequence quoted = '"' & search:match_replace("\"", value, "\\\"")
        if match("\"\"", value) then
            fail("Windows OpenEuphoria cannot pass adjacent quotes in a quoted argument")
        end if
        if length(value) and find(value[$], "\\\"") then
            if not last then
                fail("Windows OpenEuphoria cannot pass a quoted argument ending in a backslash or quote before another argument")
            end if
            return quoted
        end if
        return quoted & '"'
    end function

    public function cli_arguments()
        -- ProcessExecution uses Windows argument quoting. Read those arguments
        -- directly before Euphoria's parser can merge them after an escaped quote.
        sequence interpreted = command_line()
        atom count = mem:allocate(4, 1)
        atom raw = c_func(command_line_to_argv, {c_func(get_command_line, {}), count})
        if not raw then
            return interpreted
        end if
        sequence args = {}
        for i = 0 to peek4u(count) - 1 do
            atom word = read_handle(raw + i * handle_size)
            integer size = c_func(to_ansi, {0, 0, word, -1, 0, 0, 0, 0})
            if size = 0 then
                fail("could not read the Windows command line")
            end if
            atom buffer = mem:allocate(size, 1)
            c_func(to_ansi, {0, 0, word, -1, buffer, size, 0, 0})
            args = append(args, peek({buffer, size - 1}))
        end for
        c_func(local_free, {raw})
        for i = 2 to length(args) do
            if equal(args[i], interpreted[2]) then
                return interpreted[1 .. 2] & args[i + 1 .. $]
            end if
        end for
        return interpreted
    end function

    public function execute(sequence program, sequence arguments, integer euphoria = 0)
        sequence command = windows_argument(program)
        for i = 1 to length(arguments) do
            if euphoria then
                command &= ' ' & euphoria_argument(arguments[i], i = length(arguments))
            else
                command &= ' ' & windows_argument(arguments[i])
            end if
        end for

        atom app = mem:allocate_string(program, 1),
            line = mem:allocate_string(command, 1),
            startup = mem:allocate(startup_size, 1),
            result = mem:allocate(2 * handle_size + 8, 1),
            code = mem:allocate(4, 1)
        mem_set(startup, 0, startup_size)
        poke4(startup, startup_size)
        poke4(startup + flags_offset, startf_use_std_handles)
        for i = 0 to 2 do
            atom handle = c_func(get_std_handle, {#FFFFFFF6 - i})
            write_handle(startup + handles_offset + i * handle_size, handle)
        end for

        io:flush(1)
        if not c_func(create_process, {app, line, 0, 0, 1, 0, 0, 0, startup, result}) then
            error_output(sprintf("Euphoria: could not start %s (Windows error %d).\n",
                {program, c_func(get_last_error, {})}))
            return -1
        end if
        atom process = read_handle(result), thread = read_handle(result + handle_size)
        atom status = -1
        if c_func(wait_for_child, {process, infinite}) = 0 and
            c_func(get_exit_code, {process, code}) then
            status = peek4u(code)
        end if
        c_func(close_handle, {thread})
        c_func(close_handle, {process})
        return status
    end function

    procedure set_child_environment(sequence name, sequence value)
        atom key = mem:allocate_string(name, 1), data = mem:allocate_string(value, 1)
        if not c_func(set_environment, {key, data}) then
            fail("could not set " & name & " for the toolchain")
        end if
    end procedure
elsedef
    public procedure error_output(sequence message)
        puts(2, message)
    end procedure

    function shell_argument(sequence value)
        return '\'' & search:match_replace("'", value, "'\"'\"'") & '\''
    end function

    public function cli_arguments()
        return command_line()
    end function

    public function execute(sequence program, sequence arguments, integer euphoria = 0)
        sequence command = shell_argument(program)
        for i = 1 to length(arguments) do
            command &= ' ' & shell_argument(arguments[i])
        end for
        io:flush(1)
        return system_exec(command, 2)
    end function

    procedure set_child_environment(sequence name, sequence value)
        if not os:setenv(name, value) then
            fail("could not set " & name & " for the toolchain")
        end if
    end procedure
end ifdef

public function prepare_watcom(sequence eudir)
    ifdef WINDOWS then
        object root = getenv("WATCOM")
        if atom(root) or not is_directory(root) then
            root = ""
            if length(eudir) then
                root = path_join(eudir, "WATCOM")
            end if
        end if
        if length(root) and is_directory(root) then
            root = fs:canonical_path(root)
            sequence binnt = path_join(root, "binnt"), binw = path_join(root, "binw")
            search_path = binnt & fs:PATHSEP & binw & fs:PATHSEP & search_path
            set_child_environment("PATH", search_path)
            set_child_environment("WATCOM", root)
            sequence header = path_join(root, "h")
            sequence includes = header & fs:PATHSEP & path_join(header, "nt")
            object previous = getenv("INCLUDE")
            if sequence(previous) then
                includes &= fs:PATHSEP & previous
            end if
            set_child_environment("INCLUDE", includes)
        end if
        return length(find_program("wcc386")) and length(find_program("wlink"))
    elsedef
        return 0
    end ifdef
end function

function make_value(sequence lines, sequence key)
    for i = 1 to length(lines) do
        integer assignment = find('=', lines[i])
        if assignment and equal(text:trim(lines[i][1 .. assignment - 1]), key) then
            return text:trim(lines[i][assignment + 1 .. $])
        end if
    end for
    return ""
end function

function build_flags(sequence raw, sequence eudir, sequence include_option)
    -- euc's Makefile writes the SDK include without quotes on some versions.
    -- Substitute it before separating the flags and restore it as one argument.
    sequence include_marker = "<EUPHORIA_SDK_INCLUDE>"
    if length(eudir) then
        sequence sdk = fs:canonical_path(eudir, 0, fs:TO_SHORT)
        sequence spellings = {sdk, search:match_replace("\\", sdk, "/"), eudir,
            search:match_replace("\\", eudir, "/")}
        for i = 1 to length(spellings) do
            raw = search:match_replace(include_option & spellings[i], raw, include_marker)
        end for
    end if

    sequence parts = {}, part = ""
    integer quote = 0
    for i = 1 to length(raw) do
        integer ch = raw[i]
        if ch = quote then
            quote = 0
        elsif not quote and find(ch, "\"'") then
            quote = ch
        elsif not quote and find(ch, " \t") then
            if length(part) then
                parts = append(parts, part)
                part = ""
            end if
        else
            part &= ch
        end if
    end for
    if length(part) then
        parts = append(parts, part)
    end if
    for i = 1 to length(parts) do
        if equal(parts[i], include_marker) then
            parts[i] = include_option & eudir
        end if
    end for
    return parts
end function

function compiler_path(sequence name)
    if is_file(name) then
        return fs:canonical_path(name)
    end if
    if is_file(executable_name(name)) then
        return fs:canonical_path(executable_name(name))
    end if
    return find_program(name)
end function

public function build_native(sequence eudir, sequence artifact)
    -- Use euc's own compiler and flags. Launch directly because the Makefiles
    -- generated by older versions do not quote source names containing spaces.
    object entries = dir(".")
    if atom(entries) then
        error_output("Euphoria: could not read the translator output directory.\n")
        return 1
    end if
    sequence makefile = "", response = "", sources = {}
    for i = 1 to length(entries) do
        sequence name = entries[i][fs:D_NAME]
        if find('d', entries[i][fs:D_ATTRIBUTES]) then
            continue
        end if
        switch fs:fileext(name) do
            case "mak" then makefile = name
            case "lnk" then response = name
            case "c" then sources = append(sources, name)
        end switch
    end for
    object plan = -1
    if length(makefile) then
        plan = io:read_lines(makefile)
    end if
    if atom(plan) or not length(sources) then
        error_output("Euphoria: euc did not generate a native build plan. Check the translation diagnostics above.\n")
        return 1
    end if

    sequence cc = make_value(plan, "CC"), linker = make_value(plan, "LINKER")
    sequence compiler = compiler_path(cc), link_program = compiler_path(linker)
    if not length(compiler) or not length(link_program) then
        error_output(sprintf("Euphoria: could not find compiler '%s' and linker '%s'. Check PATH and the compiler installation.\n",
            {cc, linker}))
        return 1
    end if
    integer watcom = length(response) != 0
    sequence include_option = "-I"
    if watcom then
        include_option = "/I"
    end if
    sequence flags = build_flags(make_value(plan, "CFLAGS"), eudir, include_option)
    if not watcom then
        -- OpenEuphoria emits old-style C declarations. GCC 15+ defaults to C23.
        flags = prepend(flags, "-std=gnu99")
    end if

    sequence objects = {}
    for i = 1 to length(sources) do
        sequence object_file = sprintf("eu-tool-%d", i), output_flag
        if watcom then
            object_file &= ".obj"
            output_flag = {"/fo=" & object_file}
        else
            object_file &= ".o"
            output_flag = {"-o", object_file}
        end if
        printf(1, "Compiling %s\n", {sources[i]})
        atom status = execute(compiler, flags & output_flag & {"." & fs:SLASH & sources[i]})
        if status != 0 or not is_file(object_file) then
            error_output(sprintf("Euphoria: %s could not compile %s. Check that it supports the target architecture.\n",
                {cc, sources[i]}))
            return 1
        end if
        objects = append(objects, object_file)
    end for

    puts(1, "Linking executable\n")
    if watcom then
        object original = io:read_lines(response)
        if atom(original) then
            return 1
        end if
        sequence link_options = {}
        for i = 1 to length(objects) do
            link_options = append(link_options, "FILE " & objects[i])
        end for
        link_options = append(link_options, "NAME '" & artifact & "'")
        for i = 1 to length(original) do
            sequence line = text:trim(original[i])
            integer old_object = match("FILE ", line) = 1 and match(".obj", text:lower(line))
            if not old_object and match("NAME ", line) != 1 then
                link_options = append(link_options, original[i])
            end if
        end for
        if io:write_lines("eu-tool.lnk", link_options) != 1 then
            return 1
        end if
        return execute(link_program, {"@eu-tool.lnk"})
    end if

    sequence link_flags = build_flags(make_value(plan, "LFLAGS"), eudir, "-I")
    for i = 1 to length(link_flags) do
        if equal(link_flags[i], "$(RUNTIME_LIBRARY)") then
            link_flags[i] = make_value(plan, "RUNTIME_LIBRARY")
        end if
    end for
    return execute(link_program, {"-o", artifact} & objects & link_flags)
end function
