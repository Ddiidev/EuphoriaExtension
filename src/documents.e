namespace docs

include std/filesys.e
include std/io.e
include std/map.e
include std/search.e
include std/sequence.e
include std/text.e
include paths.e
include coordinates.e
include language.e
include json.e

public enum PATH, URI, SOURCE, VERSION, PARSED, LINES
public enum TOKENS, SYMBOLS, IMPORTS, PROBLEMS, NS, INDIRECT
public enum NAME, FIRST, AFTER, KIND, VISIBILITY, LOCAL_START, LOCAL_END, DETAIL, PARAMS, HEADER_TOKEN
public enum ALIAS = 4, ACCESS
public sequence roots = {}, library = ""
public integer native_syntax = 1
integer portuguese = 0
sequence extra = {}
constant buffers = map:new(), cache = map:new(), checked = map:new(), directories = map:new()
constant max_bytes = 8*1024*1024

public procedure begin_request()
    map:clear(checked)
    map:clear(directories)
end procedure

public function root_for(sequence path)
    sequence best = ""
    for i = 1 to length(roots) do
        if length(roots[i]) > length(best) and paths:within(path,roots[i]) then
            best = roots[i]
        end if
    end for
    return best
end function

function env_paths(sequence name)
    object val = getenv(name)
    if atom(val) then return {} end if
    return stdseq:split(val,PATHSEP,1)
end function

function standard_library(object installation)
    if json:is_string(installation) and length(installation) then
        return paths:join(paths:native(installation),"include")
    end if
    object dir = getenv("EUDIR")
    if sequence(dir) and length(dir) then return paths:join(dir,"include") end if
    sequence bins = env_paths("PATH")
    ifdef WINDOWS then
        sequence binary = "eui.exe"
    elsedef
        sequence binary = "eui"
    end ifdef
    for i = 1 to length(bins) do
        if file_exists(paths:join(bins[i],binary)) then
            return paths:join(bins[i],"../include")
        end if
    end for
    return ""
end function

public procedure configure(object options)
    native_syntax = not equal(json:get(options,"nativeSyntaxCheck"),json:FALSE)
    library = standard_library(json:get(options,"euphoriaDir",""))
    extra = {}
    sequence listed = json:items(json:get(options,"includePaths"))
    for i = 1 to length(listed) do
        if json:is_string(listed[i]) and length(listed[i]) then
            extra = append(extra,paths:native(listed[i]))
        end if
    end for
    map:clear(cache)
end procedure

public procedure folders(object entries, integer adding)
    sequence list = json:items(entries)
    for i = 1 to length(list) do
        sequence folder = paths:from_uri(json:get(list[i],"uri"))
        integer idx = find(folder, roots)
        if adding and not idx and length(folder) then
            roots = append(roots,folder)
        elsif not adding and idx then
            roots = remove(roots,idx)
        end if
    end for
end procedure

public procedure initialize(object params)
    object locale = json:get(params,"locale","")
    if json:is_string(locale) then portuguese = begins("pt",lower(locale)) end if
    folders(json:get(params,"workspaceFolders"),1)
    if not length(roots) then
        sequence root = paths:from_uri(json:get(params,"rootUri"))
        if length(root) then roots = {root} end if
    end if
    configure(json:get(params,"initializationOptions"))
end procedure

function document(sequence path, sequence uri, sequence source, object version)
    return {path,uri,source,version,lang:parse(source),coords:lines(source)}
end function

-- A buffer without a file name must never alias a real file or be read from disk.
public function document_path(object uri)
    if json:is_string(uri) and begins("untitled:",uri) then return '?' & uri end if
    return paths:from_uri(uri)
end function

public function opened()
    return map:values(buffers)
end function

public function update(sequence path, sequence uri, sequence source, integer version)
    sequence doc = document(path,uri,source,version)
    map:put(buffers,paths:key(path),doc)
    return doc
end function

public procedure forget(sequence path)
    map:remove(buffers,paths:key(path))
end procedure

-- Always prefer the editor buffer. Check disk again on the next request,
-- including same-size replacements inside one timestamp tick.
public function read_source(sequence path)
    sequence k = paths:key(path)
    object doc = map:get(buffers,k)
    if sequence(doc) then return doc[SOURCE] end if
    if find('?',path) or find('*',path) then return 0 end if
    object info = dir(path)
    if atom(info) or not length(info) then return 0 end if
    if info[1][D_SIZE] > max_bytes or find('d',info[1][D_ATTRIBUTES]) then return 0 end if
    object bytes = read_file(path)
    if atom(bytes) then return 0 end if
    if begins({#EF,#BB,#BF},bytes) then bytes = bytes[4..$] end if
    if not json:valid_utf8(bytes) then
        bytes = paths:utf8(bytes)
        if not json:valid_utf8(bytes) then return 0 end if
    end if
    return bytes
end function

public function load(sequence path)
    if not length(path) then return 0 end if
    sequence k = paths:key(path)
    object doc = map:get(buffers,k)
    if sequence(doc) then return doc end if
    doc = map:get(cache,k)
    if sequence(doc) and map:has(checked,k) then return doc end if
    object source = read_source(path)
    if atom(source) then
        map:remove(cache,k)
        return 0
    end if
    if atom(doc) or not equal(source,doc[SOURCE]) then
        doc = document(path,paths:uri(path),source,json:NULL)
        if map:size(cache) >= 256 then map:clear(cache) end if
        map:put(cache,k,doc)
    end if
    map:put(checked,k,1)
    return doc
end function

public function span(sequence doc, integer first, integer after)
    return coords:span(doc[SOURCE],doc[LINES],first,after)
end function

public function location(sequence doc, sequence token)
    return json:obj({"uri",doc[URI],"range",span(doc,token[FIRST],token[AFTER])})
end function

function config(sequence folder)
    object source = read_source(paths:join(folder,"eu.cfg"))
    if atom(source) then return {} end if
    sequence lines = stdseq:split(source,'\n'), dirs = {}
    for i = 1 to length(lines) do
        sequence line = trim(lines[i])
        if length(line) >= 4 and equal(lower(line[1..2]),"-i") and find(line[3]," \t") then
            sequence name = trim(line[4..$]," \t\"")
            if length(name) then dirs = append(dirs,paths:join(folder,paths:native(name))) end if
        end if
    end for
    return dirs
end function

public function search_dirs(sequence path)
    sequence folder
    if begins("?",path) then
        if not length(roots) then
            if length(library) then return {library} end if
            return {}
        end if
        folder = roots[1]
    else
        -- Keep the drive when the document and the server use different volumes.
        folder = pathname(path)
    end if
    if map:has(directories,folder) then return map:get(directories,folder) end if
    sequence root = root_for(path), dirs = {folder}
    if not length(root) then root = folder end if
    if not equal(root,folder) then dirs = append(dirs,root) end if
    dirs &= config(folder)
    if not equal(root,folder) then dirs &= config(root) end if
    for i = 1 to length(extra) do
        dirs = append(dirs,paths:join(root,extra[i]))
    end for
    dirs &= env_paths("EUINC")
    if length(library) then dirs = append(dirs,library) end if
    map:put(directories,folder,dirs)
    return dirs
end function

public function resolve(sequence path, sequence name)
    if not length(name) or find(0,name) then return "" end if
    sequence dirs = search_dirs(path)
    name = paths:native(name)
    for i = 1 to length(dirs) do
        sequence candidate = paths:join(dirs[i],name)
        if map:has(buffers,paths:key(candidate)) or file_type(candidate) = FILETYPE_FILE then
            return candidate
        end if
    end for
    return ""
end function

public function diagnostics(sequence doc, sequence additional = {})
    sequence problems = doc[PARSED][PROBLEMS] & additional, messages = {}
    if length(library) or length(extra) then
        sequence imports = doc[PARSED][IMPORTS]
        for i = 1 to length(imports) do
            sequence item = imports[i]
            if not length(resolve(doc[PATH],item[NAME])) then
                problems = append(problems,{item[FIRST],item[AFTER],"Include not found: " & item[NAME]})
            end if
        end for
    end if
    for i = 1 to length(problems) do
        sequence p = problems[i]
        sequence message = p[3]
        -- The interpreter also uses 0117 for unrelated unexpected tokens.
        if portuguese and equal(message,lang:bare_expression) then
            message = "Expressão solta. Atribua o resultado a uma variável ou use '?' para exibi-lo."
        end if
        sequence fields = {"range",span(doc,p[1],p[2]),"severity",1,"source","Euphoria LSP","message",message}
        if length(p) >= 4 then fields &= {"code",p[4]} end if
        messages = append(messages,json:obj(fields))
    end for
    return json:obj({"uri",doc[URI],"version",doc[VERSION],"diagnostics",json:arr(messages)})
end function

-- Skip reparse points and dependency/output folders when finding consumers.
public function files(sequence folder, integer standard = 0, integer depth = 0)
    if not length(folder) or depth > 48 then return {} end if
    object entries = dir(folder)
    if atom(entries) then return {} end if
    sequence results = {}, children = {}
    for i = 1 to length(entries) do
        sequence item = entries[i], name = item[D_NAME], attr = item[D_ATTRIBUTES]
        if name[1] = '.' or find('R',attr) or find('l',attr) then continue end if
        if find('d',attr) then
            if find(lower(name),{"node_modules","target","dist","build","vendor"}) then continue end if
            children = append(children,paths:join(folder,name))
        elsif item[D_SIZE] <= max_bytes then
            sequence ext = lower(fileext(name))
            if equal(ext,"e") or (not standard and find(ext,{"ex","eu","exu","exw","ew"})) then
                results = append(results,paths:join(folder,name))
            end if
        end if
    end for
    for i = 1 to length(children) do
        results &= files(children[i],standard,depth+1)
    end for
    return results
end function
