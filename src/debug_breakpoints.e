namespace breakpoints

include std/filesys.e as fs
include std/sort.e as sorting
include json.e
include paths.e
include toolchain.e as tools

public sequence sources = {}
sequence paths_in_vm = {}, executable = {}

public procedure initialize(sequence locations)
    for i = 1 to length(locations) do
        paths_in_vm = append(paths_in_vm,paths:key(fs:canonical_path(locations[i][1])))
        executable = append(executable,sorting:sort(locations[i][2]))
    end for
end procedure

function next_line(integer id, integer line)
    if not id then return 0 end if
    sequence available = executable[id]
    integer low = 1, high = length(available)+1
    while low < high do
        integer mid = floor((low+high)/2)
        if available[mid] < line then low = mid+1 else high = mid end if
    end while
    if low > length(available) then return 0 end if
    return available[low]
end function

public function replace_source(sequence args)
    object file = json:get(json:get(args,"source"),"path")
    if not json:is_string(file) or not length(file) or find(0,file) then
        return "Expected a local source path."
    end if
    sequence path = paths:key(paths:join(fs:current_dir(),paths:native(file)))
    integer exists = tools:is_file(path), id = find(path,paths_in_vm)
    sequence requested = json:items(json:get(args,"breakpoints")), lines = {}, results = {}
    for i = 1 to length(requested) do
        object bp = requested[i], line = json:get(bp,"line")
        sequence reason = ""
        if not exists then
            reason = "Source file not found."
        elsif not integer(line) or line < 1 then
            reason = "Expected a positive line number."
        elsif not equal(json:get(bp,"condition",""),"") or not equal(json:get(bp,"hitCondition",""),"")
                or not equal(json:get(bp,"logMessage",""),"") then
            reason = "Only unconditional breakpoints are supported."
        end if
        integer actual = 0
        if not length(reason) then
            actual = next_line(id,line)
            if not id then
                reason = "This source has no traced statements in the loaded program."
            elsif not actual then
                reason = "No executable Euphoria line at or after this location."
            end if
        end if
        if length(reason) then
            results = append(results,json:obj({"verified",json:FALSE,"message",reason}))
        else
            if not find(actual,lines) then lines &= actual end if
            sequence result = json:obj({"verified",json:TRUE,"line",actual})
            if actual != line then result = json:set(result,"message","Moved to the next executable line.") end if
            results = append(results,result)
        end if
    end for
    -- A setBreakpoints request replaces all previous lines for this file.
    for i = 1 to length(sources) do
        if equal(sources[i][1],path) then
            sources = remove(sources,i)
            exit
        end if
    end for
    if length(lines) then sources = append(sources,{path,lines}) end if
    return json:obj({"breakpoints",json:arr(results)})
end function
