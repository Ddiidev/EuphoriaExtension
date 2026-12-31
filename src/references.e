namespace refs

include std/map.e
include std/filesys.e
include std/search.e
include documents.e
include paths.e
include language.e
include lookup.e
include json.e

function valid_name(object name)
    if not json:is_string(name) or not length(name) then return 0 end if
    if find(name,lang:keywords) or find(name,lang:builtins) then return 0 end if
    for i = 1 to length(name) do
        integer c = name[i]
        if (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') then continue end if
        if c = '_' or (i > 1 and c >= '0' and c <= '9') then continue end if
        return 0
    end for
    return 1
end function

function same(sequence a, sequence b)
    return a[SYMBOL][FIRST] = b[SYMBOL][FIRST]
        and equal(paths:key(a[DOC][PATH]),paths:key(b[DOC][PATH]))
end function

function protected_file(sequence doc)
    return paths:within(doc[PATH],library)
end function

function consumers(sequence target, sequence origin)
    sequence paths = {target[DOC][PATH]}, sym = target[SYMBOL]
    if sym[LOCAL_START] or equal(sym[VISIBILITY],"private") then return paths end if
    sequence open_docs = docs:opened()
    for i = 1 to length(open_docs) do
        paths = append(paths,open_docs[i][PATH])
    end for
    paths = append(paths,origin[PATH])
    for i = 1 to length(roots) do
        paths &= docs:files(roots[i])
    end for
    return paths
end function

function inside_import(sequence doc, integer at)
    sequence imports = doc[PARSED][IMPORTS]
    for i = 1 to length(imports) do
        if at >= imports[i][FIRST] and at < imports[i][AFTER] then return 1 end if
    end for
    return 0
end function

function conflict(sequence target, sequence doc, sequence token, sequence qualifier, sequence replacement)
    sequence existing = lookup:candidates(doc,token[FIRST],qualifier,replacement)
    if length(existing) then return 1 end if
    -- A later declaration in the same routine is not yet visible at the cursor.
    if equal(paths:key(target[DOC][PATH]),paths:key(doc[PATH])) then
        sequence symbols = doc[PARSED][docs:SYMBOLS], sym = target[SYMBOL]
        for i = 1 to length(symbols) do
            if symbols[i][LOCAL_START] = sym[LOCAL_START] and equal(symbols[i][NAME],replacement) then
                return 1
            end if
        end for
    end if
    return 0
end function

-- Return a result or a reason to reject the whole edit. Never write files.
public function query(sequence method, object params, sequence origin, sequence word, sequence matches)
    integer rename = equal(method,"textDocument/rename")
    if length(matches) != 1 or equal(matches[1][SYMBOL][KIND],"namespace")
            or inside_import(origin,word[3]) then
        if rename then return {0,"Select a uniquely resolved variable, constant, type or routine."} end if
        return {1,json:NULL}
    end if
    sequence target = matches[1], sym = target[SYMBOL], name = sym[NAME]
    if not equal(method,"textDocument/references") and protected_file(target[DOC]) then
        return {0,"Cannot rename a symbol in the installed Euphoria library."}
    end if
    if equal(method,"textDocument/prepareRename") then
        return {1,docs:span(origin,word[3],word[4])}
    end if
    object replacement = json:get(params,"newName")
    if rename and not valid_name(replacement) then return {0,"Invalid or reserved Euphoria identifier."} end if
    if rename and equal(replacement,name) then return {1,json:obj({"changes",json:obj()})} end if
    integer declaration = rename or equal(json:get(json:get(params,"context"),"includeDeclaration"),json:TRUE)
    sequence paths = consumers(target,origin), results = {}, changes = {}
    map:map seen = map:new()
    for i = 1 to length(paths) do
        sequence key = paths:key(paths[i])
        if map:has(seen,key) then continue end if
        map:put(seen,key,1)
        object source = docs:read_source(paths[i])
        if atom(source) or not match(name,source) then continue end if
        object doc = docs:load(paths[i])
        if atom(doc) then continue end if
        sequence tokens = doc[PARSED][docs:TOKENS], edits = {}
        for j = 1 to length(tokens) do
            sequence token = tokens[j]
            if not equal(token[NAME],name) or not lookup:identifier(tokens,j)
                    or inside_import(doc,token[FIRST]) then continue end if
            sequence qualifier = lookup:qualifier(tokens,j)
            sequence found = lookup:candidates(doc,token[FIRST],qualifier,name)
            if rename and length(found) > 1 then
                for k = 1 to length(found) do
                    if same(found[k],target) then
                        return {0,"Ambiguous reference in " & paths:utf8(filename(doc[PATH])) & ". Qualify it before renaming."}
                    end if
                end for
            end if
            if length(found) != 1 or not same(found[1],target) then continue end if
            if not declaration and token[FIRST] = sym[FIRST] and equal(key,paths:key(target[DOC][PATH])) then
                continue
            end if
            if rename then
                if conflict(target,doc,token,qualifier,replacement) then
                    return {0,"Name already in use: " & replacement & " (" & paths:utf8(filename(doc[PATH])) & ")"}
                end if
                edits = append(edits,json:obj({"range",docs:span(doc,token[FIRST],token[AFTER]),"newText",replacement}))
            else
                results = append(results,docs:location(doc,token))
            end if
        end for
        if length(edits) then changes &= {doc[URI],json:arr(edits)} end if
    end for
    if rename then return {1,json:obj({"changes",json:obj(changes)})} end if
    return {1,json:arr(results)}
end function
