namespace project

include std/filesys.e as fs
include std/text.e as text
include toolchain.e as tools

constant extensions = {"ex","exw","exu"}

function choose(sequence files, sequence folder)
    sequence found = {}
    for i = 1 to length(files) do
        if tools:is_file(files[i]) then found = append(found,files[i]) end if
    end for
    if length(found) > 1 then
        sequence reason = "multiple entry files in " & folder & ":\n"
        for i = 1 to length(found) do reason &= "  " & found[i] & '\n' end for
        return {"",reason & "select an entry file explicitly"}
    elsif length(found) then
        return {found[1],""}
    end if
    return {"",""}
end function

-- Shared by run, build and debug. Return {path, error} so a DAP request
-- can report a missing or ambiguous entry without exiting the adapter.
public function resolve(sequence folder)
    sequence name = fs:filename(folder), src = tools:path_join(folder,"src")
    sequence groups = {{folder,"main"},{folder,name},{src,"main"},{src,name}}
    for i = 1 to length(groups) do
        sequence base = tools:path_join(groups[i][1],groups[i][2]), files = {}
        for j = 1 to length(extensions) do files = append(files,base & '.' & extensions[j]) end for
        sequence result = choose(files,folder)
        if length(result[1]) or length(result[2]) then return result end if
    end for
    object entries = dir(tools:path_join(folder,"*"))
    sequence candidates = {}
    if sequence(entries) then
        for i = 1 to length(entries) do
            sequence file = entries[i][fs:D_NAME]
            if find(text:lower(fs:fileext(file)),extensions) then
                candidates = append(candidates,tools:path_join(folder,file))
            end if
        end for
    end if
    sequence result = choose(candidates,folder)
    if not length(result[1]) and not length(result[2]) then
        result[2] = "no entry file found in " & folder & ". Select an .ex, .exw or .exu file explicitly."
    end if
    return result
end function
