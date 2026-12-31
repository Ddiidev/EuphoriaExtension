namespace queries

include std/search.e
include documents.e
include language.e
include paths.e
include coordinates.e
include lookup.e
include completion.e
include references.e
include json.e

public constant methods = {
    "textDocument/documentSymbol", "textDocument/semanticTokens/full",
    "textDocument/definition", "textDocument/hover", "textDocument/completion",
    "textDocument/signatureHelp", "textDocument/references",
    "textDocument/prepareRename", "textDocument/rename"
}

function outline(sequence doc)
    sequence symbols = doc[PARSED][docs:SYMBOLS], results = {}
    for i = 1 to length(symbols) do
        sequence sym = symbols[i]
        if sym[LOCAL_START] then continue end if
        sequence range = docs:span(doc,sym[FIRST],sym[AFTER])
        integer kind = lookup(sym[KIND],{"function","procedure","type","constant","namespace"},{12,12,5,14,3},13)
        results = append(results,json:obj({"name",sym[NAME],"kind",kind,"detail",sym[DETAIL],
            "range",range,"selectionRange",range}))
    end for
    return json:arr(results)
end function

function signature(sequence found, integer arg)
    sequence results = {}
    for i = 1 to length(found) do
        sequence sym = found[i][SYMBOL], parameters = {}
        if not find(sym[KIND],{"function","procedure","type"}) then continue end if
        for j = 1 to length(sym[PARAMS]) do
            parameters = append(parameters,json:obj({"label",sym[PARAMS][j]}))
        end for
        object active = json:NULL
        if arg < length(parameters) then active = arg end if
        results = append(results,json:obj({"label",sym[DETAIL],"parameters",json:arr(parameters),
            "activeParameter",active}))
    end for
    if not length(results) then return json:NULL end if
    return json:obj({"signatures",json:arr(results),"activeSignature",0})
end function

public function query(sequence method, object params)
    sequence path = docs:document_path(json:get(json:get(params,"textDocument"),"uri"))
    object doc = docs:load(path)
    if atom(doc) then return {1,json:NULL} end if
    if equal(method,"textDocument/documentSymbol") then
        return {1,outline(doc)}
    elsif equal(method,"textDocument/semanticTokens/full") then
        return {1,json:obj({"data",json:arr(lang:semantic(doc[SOURCE],doc[PARSED]))})}
    end if
    integer at = coords:offset(doc[SOURCE],doc[LINES],json:get(params,"position"))
    if not at then return {1,json:NULL} end if
    if equal(method,"textDocument/definition") then
        sequence imports = doc[PARSED][IMPORTS]
        for i = 1 to length(imports) do
            sequence dep = imports[i]
            if at >= dep[FIRST] and at < dep[AFTER] then
                object target = docs:load(docs:resolve(path,dep[NAME]))
                if atom(target) then return {1,json:NULL} end if
                return {1,docs:location(target,{"",1,1})}
            end if
        end for
    end if
    integer completing = equal(method,"textDocument/completion")
    sequence word
    if equal(method,"textDocument/signatureHelp") then
        word = lookup:call_at(doc,at)
    else
        word = lookup:word(doc,at,completing)
    end if
    if not length(word) then return {1,json:NULL} end if
    if completing then return {1,completion:complete(doc,at,word)} end if
    sequence found = lookup:candidates(doc,at,word[1],word[2])
    switch method do
        case "textDocument/definition" then
            sequence results = {}
            for i = 1 to length(found) do
                results = append(results,docs:location(found[i][DOC],found[i][SYMBOL]))
            end for
            return {1,json:arr(results)}
        case "textDocument/hover" then
            sequence detail
            if length(found) then
                sequence origin = found[1][DOC], sym = found[1][SYMBOL]
                detail = sym[DETAIL]
                sequence documentation = lang:documentation(origin[SOURCE],origin[PARSED],sym)
                if length(documentation) then detail &= "\n\n" & documentation end if
            elsif not length(word[1]) and find(word[2],lang:builtins) then
                detail = word[2] & " - Euphoria built-in"
            else
                return {1,json:NULL}
            end if
            return {1,json:obj({"contents",json:obj({"kind","plaintext","value",detail})})}
        case "textDocument/signatureHelp" then
            return {1,signature(found,word[5])}
        case else
            return refs:query(method,params,doc,word,found)
    end switch
end function
