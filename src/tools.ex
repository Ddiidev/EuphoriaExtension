include std/filesys.e as fs
include std/text.e as text
include toolchain.e as tools
include project.e

constant usage = "Usage: eui -batch tools.ex <run|bind|gcc|watcom|auto> <file|project>" &
        " [--entry <file>] [--eudir <folder>] [--include <folder>] [--out <file>] [-- <program arguments>]\n"

sequence argv = tools:cli_arguments()
if length(argv) = 3 and find(argv[3], {"-h", "--help"}) then
    puts(1, usage)
    abort(0)
elsif length(argv) < 4 then
    tools:error_output(usage)
    abort(1)
end if
if not length(argv[4]) then
    tools:fail("expected a file or project path")
end if

sequence mode = argv[3]
if not find(mode, {"run", "bind", "gcc", "watcom", "auto"}) then
    tools:error_output(usage)
    tools:fail("unknown mode: " & mode)
end if

sequence eudir = "", output = "", includes = {}, program_args = {}, entry_file = ""
integer arg = 5
while arg <= length(argv) do
    sequence option = argv[arg]
    if equal(option, "--") then
        program_args = argv[arg + 1 .. $]
        exit
    end if
    if not find(option, {"--eudir", "--include", "--out", "--entry"}) then
        tools:fail("unknown option: " & option)
    end if
    if arg = length(argv) or not length(argv[arg + 1]) or equal(argv[arg + 1], "--") then
        tools:fail("expected a path after " & option)
    end if
    switch option do
        case "--eudir" then eudir = argv[arg + 1]
        case "--include" then includes = append(includes, argv[arg + 1])
        case "--out" then output = argv[arg + 1]
        case "--entry" then entry_file = argv[arg + 1]
    end switch
    arg += 2
end while
if equal(mode, "run") and length(output) then
    tools:fail("--out is available for build modes")
elsif not equal(mode, "run") and length(program_args) then
    tools:fail("program arguments after -- are available in run mode")
end if

sequence launcher = fs:canonical_path(argv[1]),
    launcher_bin = tools:parent_dir(launcher),
    target = fs:canonical_path(argv[4]), source = target, cwd
if tools:is_directory(target) then
    cwd = target
    if length(entry_file) then
        if not fs:absolute_path(entry_file) then
            entry_file = tools:path_join(target, entry_file)
        end if
        source = fs:canonical_path(entry_file)
        if not tools:is_file(source) then
            tools:fail("project entry not found: " & source)
        end if
    else
        sequence resolved = project:resolve(target)
        if length(resolved[2]) then tools:fail(resolved[2]) end if
        source = resolved[1]
    end if
elsif length(entry_file) then
    tools:fail("--entry requires a project directory")
elsif tools:is_file(target) then
    cwd = tools:parent_dir(target)
else
    tools:fail("target does not exist: " & target)
end if

sequence preferred_bin = launcher_bin
if length(eudir) then
    eudir = fs:canonical_path(eudir)
    if not tools:is_directory(tools:path_join(eudir, "include")) then
        tools:fail("--eudir must point to an OpenEuphoria installation with an include folder: " & eudir)
    end if
    preferred_bin = tools:path_join(eudir, "bin")
else
    object environment_eudir = getenv("EUDIR")
    if sequence(environment_eudir) then
        eudir = fs:canonical_path(environment_eudir)
    else
        sequence launcher_root = fs:canonical_path(tools:path_join(launcher_bin, ".."))
        if tools:is_file(tools:path_join(launcher_root, "include/std/filesys.e")) then
            eudir = launcher_root
        end if
    end if
end if

sequence tool = "euc"
switch mode do
    case "run" then tool = "eui"
    case "bind" then tool = "eubind"
end switch
sequence program = tools:path_join(preferred_bin, tools:executable_name(tool))
if not tools:is_file(program) then
    if not equal(preferred_bin, launcher_bin) then
        tools:fail(tool & " is missing from " & preferred_bin & ". Check --eudir.")
    end if
    program = tools:find_program(tool)
    if not length(program) then
        tools:fail(tool & " was not found. Set --eudir or add the OpenEuphoria bin folder to PATH.")
    end if
end if

if not chdir(cwd) then
    tools:fail("could not enter " & cwd)
end if
sequence options = {"-batch"}
if length(eudir) then
    options &= {"-eudir", eudir}
end if
for i = 1 to length(includes) do
    sequence folder = fs:canonical_path(includes[i])
    if not tools:is_directory(folder) then
        tools:fail("include directory does not exist: " & folder)
    end if
    options &= {"-i", folder}
end for

if equal(mode, "run") then
    atom status = tools:execute(program, options & {source} & program_args, 1)
    if status < 0 then
        tools:finish(1)
    end if
    tools:finish(status)
end if

if not length(output) then
    output = tools:executable_name(fs:filebase(source))
end if
output = fs:canonical_path(output)
sequence output_parent = tools:parent_dir(output)
ifdef WINDOWS then
    integer overwrites_source = equal(text:lower(output), text:lower(source))
elsedef
    integer overwrites_source = equal(output, source)
end ifdef
if overwrites_source or tools:is_directory(output) then
    tools:fail("output must be a different file from the input: " & output)
end if
if not tools:is_directory(output_parent) and not fs:create_directory(output_parent) then
    tools:fail("could not create output directory: " & output_parent)
end if

if equal(mode, "gcc") then
    options &= {"-gcc"}
elsif equal(mode, "watcom") or equal(mode, "auto") then
    integer has_watcom = tools:prepare_watcom(eudir)
    if equal(mode, "watcom") then
        if not has_watcom then
            tools:fail("Watcom was not found. Set WATCOM or select an OpenEuphoria installation that includes WATCOM.")
        end if
        if length(eudir) then
            sequence library = tools:path_join(tools:path_join(eudir, "bin"), "eu.lib")
            if not tools:is_file(library) then
                tools:fail("Watcom requires an OpenEuphoria installation with bin/eu.lib. Check --eudir.")
            end if
            options &= {"-lib", library}
        end if
        options &= {"-wat"}
    end if
end if

sequence stage = fs:temp_file(output_parent, "eu-tool-", "")
if not fs:create_directory(stage, 448, 0) then
    tools:fail("could not create a build directory in " & output_parent)
end if
sequence artifact_name = tools:executable_name("program"),
    artifact = tools:path_join(stage, artifact_name)
atom status
options &= {"-con"}
if equal(mode, "bind") then
    sequence backend = tools:path_join(preferred_bin, tools:executable_name("eub"))
    if tools:is_file(backend) then
        options &= {"-eub", backend}
    end if
    status = tools:execute(program, options & {"-out", artifact, source}, 1)
else
    status = tools:execute(program, options & {"-makefile", "-build-dir", stage, "-o", artifact, source}, 1)
    if status = 0 then
        if chdir(stage) then
            status = tools:build_native(eudir, artifact_name)
            status += not chdir(cwd)
        else
            status = 1
        end if
    end if
end if

if status != 0 or not tools:is_file(artifact) then
    if fs:remove_directory(stage, 1) then
        tools:error_output("Euphoria: build did not produce an executable. Check the diagnostics above.\n")
    else
        tools:error_output("Euphoria: build failed. Temporary files remain in " & stage & '\n')
    end if
    tools:finish(1)
end if
integer published = fs:move_file(artifact, output, 1)
if not fs:remove_directory(stage, 1) then
    tools:error_output("Euphoria: could not remove temporary build directory " & stage & '\n')
end if
if not published then
    tools:fail("could not write executable to " & output)
end if
puts(1, "Built " & output & '\n')
tools:finish(0)
