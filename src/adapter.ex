-- Debug Adapter Protocol over stdio. The program runs in a separate eui.
include std/os.e as os
include json.e
include paths.e
include transport.e
include debug_launch.e as launch
include debug_process.e as child
include debug_channel.e as channel
include debug_view.e as view
include debug_breakpoints.e as bps

constant version = "0.3.5"
enum WAITING, STARTING, CONFIGURING, RUNNING, STOPPED, ENDED
integer state = WAITING, seq = 0, quit = 0
sequence initial_mode = "continue", pending_launch = {}
constant empty = json:obj()

procedure transmit(sequence packet)
    seq += 1
    transport:send(json:encode(json:set(packet,"seq",seq)))
end procedure

procedure event(sequence name, sequence body = empty)
    transmit(json:obj({"type","event","event",name,"body",body}))
end procedure

-- A response body is a JSON object on success and a message on failure.
procedure reply(sequence request, sequence result = empty)
    sequence packet = json:obj({"type","response","request_seq",json:get(request,"seq"),
        "command",json:get(request,"command")})
    if json:is_obj(result) then
        packet = json:set(packet,"success",json:TRUE)
        packet = json:set(packet,"body",result)
    else
        packet = json:set(packet,"success",json:FALSE)
        packet = json:set(packet,"message",result)
    end if
    transmit(packet)
end procedure

procedure output(sequence category, sequence bytes)
    if not json:valid_utf8(bytes) then bytes = paths:utf8(bytes) end if
    if not json:valid_utf8(bytes) then bytes = "<invalid text encoding>\n" end if
    event("output",json:obj({"category",category,"output",bytes}))
end procedure

-- ReadFile can split a UTF-8 character at any byte. Delay at most three
-- trailing bytes on each pipe before falling back to the Windows code page.
constant streams = {"stdout","stderr"}
sequence tails = {"",""}

function complete_bytes(sequence data)
    integer size = length(data), pos = size
    while pos > 0 and size-pos < 3 and data[pos] >= #80 and data[pos] < #C0 do pos -= 1 end while
    if not pos then return size end if
    integer lead = data[pos]
    if lead < #C2 or lead > #F4 then return size end if
    integer width = 2 + (lead >= #E0) + (lead >= #F0)
    if size-pos+1 < width then return pos-1 end if
    return size
end function

procedure stream_output(sequence category, sequence bytes)
    integer index = find(category,streams)
    sequence data = tails[index] & bytes
    integer count = complete_bytes(data)
    tails[index] = data[count+1..$]
    if count then output(category,data[1..count]) end if
end procedure

procedure flush_output()
    for i = 1 to length(tails) do
        if length(tails[i]) then
            output(streams[i],tails[i])
            tails[i] = ""
        end if
    end for
end procedure

procedure cleanup()
    child:stop()
    launch:cleanup()
    view:reset()
end procedure

procedure finish(atom code, sequence error = "")
    if state = ENDED then return end if
    flush_output()
    if code != 0 then
        sequence detail = launch:diagnostic()
        if length(detail) then error &= "\n" & detail end if
    end if
    cleanup()
    state = ENDED
    if length(pending_launch) then
        if not length(error) then error = "Debug session cancelled." end if
        reply(pending_launch,error)
        pending_launch = {}
    end if
    if length(error) then output("stderr",error & "\n") end if
    event("exited",json:obj({"exitCode",code}))
    event("terminated")
end procedure

procedure start()
    state = STARTING
    sequence error = launch:start()
    if length(error) then finish(1,error) end if
end procedure

function resume(sequence mode)
    if not child:send({"go",mode,bps:sources}) then return 0 end if
    state = RUNNING
    view:reset()
    return 1
end function

procedure child_message(sequence msg)
    if equal(msg[1],"ready") and state = STARTING then
        -- The interpreter has already parsed all sources.
        launch:cleanup()
        bps:initialize(msg[2])
        state = CONFIGURING
        reply(pending_launch)
        pending_launch = {}
        event("initialized")
    elsif equal(msg[1],"stopped") and state = RUNNING then
        state = STOPPED
        view:reset(msg[3])
        sequence stop = json:obj({"reason",msg[2],"threadId",1,"allThreadsStopped",json:TRUE})
        if length(msg) >= 4 and length(msg[4]) then stop = json:set(stop,"description",msg[4]) end if
        event("stopped",stop)
    end if
end procedure

function pump()
    sequence item = child:poll()
    switch item[1] do
        case "idle" then return 0
        case "message" then child_message(item[2])
        case "stdout", "stderr" then stream_output(item[1],item[2])
        case "error" then finish(1,item[2])
        case "exit" then
            if state = STARTING then
                finish(item[2],sprintf("eui exited before the debugger was ready (code %d).",item[2]))
            elsif item[2] != 0 then
                finish(item[2],sprintf("eui exited with code %d.",item[2]))
            else
                finish(0)
            end if
    end switch
    return 1
end function

procedure inspect(sequence request, sequence command, sequence args)
    if state != STOPPED then
        reply(request,"The program is not paused.")
        return
    end if
    switch command do
        case "stackTrace" then reply(request,view:stack_trace(args))
        case "scopes" then reply(request,view:scopes(args))
        case "variables" then reply(request,view:variables(args))
        case "evaluate" then reply(request,view:evaluate(args))
    end switch
end procedure

procedure dispatch(sequence request)
    object command = json:get(request,"command"), args = json:get(request,"arguments",empty)
    if not json:is_string(command) or not equal(json:get(request,"type"),"request") then return end if
    if not json:is_obj(args) then args = empty end if
    switch command do
        case "initialize" then
            reply(request,json:obj({"supportsConfigurationDoneRequest",json:TRUE,
                "supportsTerminateRequest",json:TRUE,"supportsEvaluateForHovers",json:TRUE}))
        case "launch" then
            if state != WAITING then
                reply(request,"A debug session has already been launched.")
                return
            end if
            sequence error = launch:prepare(args)
            if length(error) then
                reply(request,error)
                return
            end if
            if equal(json:get(args,"stopOnEntry"),json:TRUE) then initial_mode = "entry" end if
            pending_launch = request
            start()
        case "setBreakpoints" then
            sequence result = bps:replace_source(args)
            if json:is_obj(result) and state = RUNNING and not child:send({"set",bps:sources}) then
                reply(request,"Could not update breakpoints.")
            else
                reply(request,result)
            end if
        case "setExceptionBreakpoints" then reply(request,json:obj({"breakpoints",json:arr()}))
        case "configurationDone" then
            if state != CONFIGURING then
                reply(request,"Launch a program before completing configuration.")
            else
                reply(request)
                if not resume(initial_mode) then finish(1,"Failed to start the Euphoria debug session.") end if
            end if
        case "threads" then
            reply(request,json:obj({"threads",json:arr({json:obj({"id",1,"name","Euphoria"})})}))
        case "stackTrace", "scopes", "variables", "evaluate" then inspect(request,command,args)
        case "continue", "next", "stepIn", "stepOut" then
            if state != STOPPED then
                reply(request,"The program is not paused.")
            elsif not resume(command) then
                reply(request,"Unable to resume the program.")
                finish(1)
            else
                if equal(command,"continue") then
                    reply(request,json:obj({"allThreadsContinued",json:TRUE}))
                else
                    reply(request)
                end if
                event("continued",json:obj({"threadId",1,"allThreadsContinued",json:TRUE}))
            end if
        case "pause" then
            if state = STARTING or state = CONFIGURING then
                initial_mode = "pause"
                reply(request)
            elsif state = RUNNING and child:send({"pause"}) then
                reply(request)
            else
                reply(request,"No running program to pause.")
            end if
        case "terminate", "disconnect" then
            reply(request)
            if state != ENDED and state != WAITING then finish(0) end if
            if equal(command,"disconnect") then quit = 1 end if
        case else
            reply(request,"Unsupported command: " & command)
    end switch
end procedure

sequence cli = command_line()
if length(cli) >= 3 and equal(cli[3],"--version") then
    puts(1,"euphoria-dap " & version & "\n")
    abort(0)
end if
while not quit do
    if state >= STARTING and state <= STOPPED then
        integer busy = pump()
        if not transport:has_buffered_input() and channel:ready(transport:input_handle()) = 0 then
            if not busy then os:sleep(0.005) end if
            continue
        end if
    end if
    object packet = transport:receive()
    if atom(packet) then exit end if
    sequence decoded = json:decode(packet)
    if decoded[1] and json:is_obj(decoded[2]) then dispatch(decoded[2]) end if
end while
cleanup()
