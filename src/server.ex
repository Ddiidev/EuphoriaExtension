include json.e
include transport.e
include rpc.e
include documents.e
include paths.e
include language.e
include lookup.e
include queries.e
include completion.e
include syntax.e
include testing.e
include debug_channel.e as channel
include std/os.e as os

constant server_version = "0.3.5"
constant capabilities = json:obj({
    "positionEncoding","utf-16",
    "textDocumentSync",json:obj({"openClose",json:TRUE,"change",1,"save",json:TRUE}),
    "completionProvider",json:obj({"triggerCharacters",json:arr({":"})}),
    "definitionProvider",json:TRUE,"hoverProvider",json:TRUE,
    "documentSymbolProvider",json:TRUE,"referencesProvider",json:TRUE,
    "renameProvider",json:obj({"prepareProvider",json:TRUE}),
    "signatureHelpProvider",json:obj({"triggerCharacters",json:arr({"(",","}),"retriggerCharacters",json:arr({","})}),
    "semanticTokensProvider",json:obj({"legend",json:obj({"tokenTypes",json:arr(lang:legend),
        "tokenModifiers",json:arr()}),"full",json:TRUE}),
    "workspace",json:obj({"workspaceFolders",json:obj({"supported",json:TRUE,"changeNotifications",json:TRUE})})
})

procedure publish_all()
    sequence opened = docs:opened()
    for i = 1 to length(opened) do
        syntax:publish(opened[i])
    end for
end procedure

procedure notification(sequence method, object params)
    if equal(method,"workspace/didChangeWorkspaceFolders") then
        object event = json:get(params,"event")
        docs:folders(json:get(event,"removed"),0)
        docs:folders(json:get(event,"added"),1)
        publish_all()
    elsif equal(method,"workspace/didChangeConfiguration") then
        object settings = json:get(params,"settings")
        docs:configure(json:get(settings,"euphoriaLsp",settings))
        completion:invalidate("")
        publish_all()
    else
        object td = json:get(params,"textDocument"), uri = json:get(td,"uri")
        sequence path = docs:document_path(uri)
        if not length(path) then return end if
        completion:invalidate(path)
        if equal(method,"textDocument/didClose") then
            syntax:cancel(uri)
            docs:forget(path)
            rpc:notify("textDocument/publishDiagnostics",json:obj({"uri",uri,"diagnostics",json:arr()}))
        elsif equal(method,"textDocument/didSave") then
            publish_all()
        elsif equal(method,"textDocument/didOpen") or equal(method,"textDocument/didChange") then
            object source = json:get(td,"text"), version = json:get(td,"version",0)
            if equal(method,"textDocument/didChange") then
                sequence edits = json:items(json:get(params,"contentChanges"))
                if not length(edits) then return end if
                source = json:get(edits[$],"text")
            end if
            if not json:is_string(source) or not integer(version) then return end if
            sequence doc = docs:update(path,uri,source,version)
            syntax:publish(doc)
        end if
    end if
end procedure

constant missing = {-1}
integer initialized = 0, stopped = 0
procedure dispatch(object msg)
    object method = json:get(msg,"method"), id = json:get(msg,"id",missing), params = json:get(msg,"params")
    if not json:is_string(method) or not equal(json:get(msg,"jsonrpc"),"2.0") then
        rpc:error(json:NULL,-32600,"Invalid request")
        return
    end if
    lookup:reset()
    if equal(id,missing) then
        if equal(method,"exit") then
            syntax:cancel()
            abort(not stopped)
        end if
        if initialized and not stopped then notification(method,params) end if
    elsif not integer(id) and not json:is_string(id) then
        rpc:error(json:NULL,-32600,"Invalid request id")
    elsif stopped then
        rpc:error(id,-32600,"Server has shut down")
    elsif equal(method,"initialize") and not initialized then
        initialized = 1
        docs:initialize(params)
        rpc:respond(id,json:obj({"serverInfo",json:obj({"name","Euphoria LSP","version",server_version}),
            "capabilities",capabilities}))
    elsif not initialized then
        rpc:error(id,-32002,"Server not initialized")
    elsif equal(method,"shutdown") then
        syntax:cancel()
        stopped = 1
        rpc:respond(id,json:NULL)
    elsif find(method,queries:methods) then
        sequence answer = queries:query(method,params)
        if answer[1] then
            rpc:respond(id,answer[2])
        else
            rpc:error(id,-32602,answer[2])
        end if
    else
        rpc:error(id,-32601,"Method not found")
    end if
end procedure

sequence args = command_line()
if length(args) >= 3 and find(args[3], {"--discover-tests", "--test-results"}) then
    testing:command(args[3])
    abort(0)
end if
if length(args) >= 3 and equal(args[3],"--version") then
    puts(1,"euphoria-lsp " & server_version & "\n")
    abort(0)
end if
while 1 do
    if syntax:busy() and not transport:has_buffered_input() and channel:ready(transport:input_handle()) = 0 then
        os:sleep(0.01)
        continue
    end if
    object packet = transport:receive()
    if atom(packet) then
        syntax:cancel()
        abort(-packet)
    end if
    sequence decoded = json:decode(packet)
    if decoded[1] then
        dispatch(decoded[2])
    else
        rpc:error(json:NULL,-32700,"Parse error")
    end if
end while
