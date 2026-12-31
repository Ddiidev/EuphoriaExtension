namespace completion

include std/map.e
include std/search.e
include std/filesys.e
include documents.e
include json.e
include lookup.e
include paths.e
include language.e

constant kinds = {"function","procedure","type","variable","parameter","constant","namespace"}

function item(sequence sym)
    return {"label",sym[NAME],"kind",lookup(sym[KIND],kinds,{3,3,7,6,6,21,9},6),"detail",sym[DETAIL]}
end function

function insertion(sequence doc)
    sequence source = doc[SOURCE], symbols = doc[PARSED][docs:SYMBOLS]
    integer start = 1
    if begins("#!",source) then start = 2 end if
    for i = 1 to length(symbols) do
        if equal(symbols[i][KIND],"namespace") then
            start = symbols[i][AFTER]
            exit
        end if
    end for
    if start = 1 then return start end if
    integer newline = find('\n',source,start)
    if newline then return newline+1 end if
    return length(source)+1
end function

-- Keep only exported declarations in the suggestion index. Definitions
-- still read the current document, including any unsaved editor buffer.
sequence indexed = {}, indexed_dir = ""
public procedure invalidate(sequence path)
    if not length(path) or paths:within(path,indexed_dir) then
        indexed = {}
        indexed_dir = ""
    end if
end procedure

procedure index_library()
    if equal(indexed_dir,library) then return end if
    indexed_dir = library
    indexed = {}
    sequence files = docs:files(library,1)
    for i = 1 to length(files) do
        sequence path = files[i], exported = {}
        object lib = docs:load(path)
        if atom(lib) then continue end if
        sequence symbols = lib[PARSED][docs:SYMBOLS]
        for j = 1 to length(symbols) do
            if not symbols[j][LOCAL_START] and not equal(symbols[j][VISIBILITY],"private") then
                exported = append(exported,symbols[j])
            end if
        end for
        if not length(exported) then continue end if
        sequence relative = find_replace(SLASH,paths:utf8(path[length(library)+2..$]),'/')
        sequence record = {paths:key(path),lib[PARSED][NS],relative,exported}
        -- Prefer std modules over backwards-compatibility shims.
        if begins("std/",relative) then
            indexed = prepend(indexed,record)
        else
            indexed = append(indexed,record)
        end if
    end for
end procedure

function suggestions(sequence doc, sequence word, map:map seen, sequence imported)
    if not length(library) or not length(word[2]) then return {} end if
    sequence prefix = word[2], qualifier = word[1], source = doc[SOURCE]
    integer at = insertion(doc)
    sequence linebreak = "\n", leading = ""
    if match("\r\n",source) then linebreak = "\r\n" end if
    if at > 1 and source[at-1] != '\n' then leading = linebreak end if
    sequence insert_range = docs:span(doc,at,at), word_range = docs:span(doc,word[3],word[4])
    index_library()
    sequence results = {}
    imported = append(imported,paths:key(doc[PATH]))
    for i = 1 to length(indexed) do
        if find(indexed[i][1],imported) then continue end if
        if length(qualifier) and not equal(indexed[i][2],qualifier) then continue end if
        sequence relative = indexed[i][3], symbols = indexed[i][4]
        for j = 1 to length(symbols) do
            sequence sym = symbols[j], name = sym[NAME]
            if not begins(prefix,name) or map:has(seen,name) then continue end if
            map:put(seen,name,1)
            sequence fields = item(sym)
            fields[$] &= " - " & relative
            fields &= {"sortText","~" & name}
            sequence statement = leading & "include " & relative & linebreak
            if at = word[3] then
                fields &= {"filterText",name,"textEdit",json:obj({"range",word_range,"newText",statement & name})}
            else
                fields &= {"additionalTextEdits",json:arr({json:obj({"range",insert_range,"newText",statement})})}
            end if
            results = append(results,json:obj(fields))
        end for
    end for
    return results
end function

public function complete(sequence doc, integer at, sequence word)
    sequence qualifier = word[1], prefix = word[2], list = {}, imported = {}
    sequence options = lookup:candidates(doc,at,qualifier,prefix,1)
    map:map seen = map:new()
    for i = 1 to length(options) do
        sequence sym = options[i][SYMBOL]
        if not map:has(seen,sym[NAME]) then
            list = append(list,json:obj(item(sym)))
            map:put(seen,sym[NAME],1)
        end if
    end for
    if not length(qualifier) then
        sequence groups = {lang:keywords,lang:builtins}, categories = {14,3}
        for group = 1 to 2 do
            for i = 1 to length(groups[group]) do
                sequence name = groups[group][i]
                if begins(prefix,name) and not map:has(seen,name) then
                    list = append(list,json:obj({"label",name,"kind",categories[group]}))
                    map:put(seen,name,1)
                end if
            end for
        end for
    end if
    sequence imports = doc[PARSED][IMPORTS]
    for i = 1 to length(imports) do
        sequence dep = imports[i], path = docs:resolve(doc[PATH],dep[NAME])
        imported = append(imported,paths:key(path))
        if length(qualifier) then continue end if
        sequence name = dep[ALIAS]
        if not length(name) then
            object other = docs:load(path)
            if sequence(other) then name = other[PARSED][NS] end if
        end if
        if length(name) and begins(prefix,name) and not map:has(seen,name & ":") then
            list = append(list,json:obj({"label",name & ":","kind",9,"detail",dep[NAME]}))
            map:put(seen,name & ":",1)
        end if
    end for
    list &= suggestions(doc,word,seen,imported)
    object incomplete = json:FALSE
    if not length(prefix) then incomplete = json:TRUE end if
    return json:obj({"isIncomplete",incomplete,"items",json:arr(list)})
end function
