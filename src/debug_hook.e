-- Loaded only by the generated entry file, in the interpreter running the
-- user's program. Keep the debugger itself outside the trace.
namespace eu_debug_hook
without trace

include debug_runtime.e as vm
include std/convert.e as convert
include std/text.e as text
include std/io.e as io
include debug_channel.e as channel
include debug_values.e as snapshots

constant input = convert:to_integer(getenv("EU_DAP_READ")),
         output = convert:to_integer(getenv("EU_DAP_WRITE"))

sequence mode = "entry", breakpoints = {}, files = repeat(0,256)
integer origin_depth = 0, tick = 0

procedure send(sequence message)
    if not channel:send(output,message) then abort(1) end if
end procedure

procedure configure(sequence list)
    breakpoints = list
    files = repeat(0,256)
end procedure

-- A resume command also carries the latest complete breakpoint set.
procedure wait_for_resume()
    while 1 do
        object msg = channel:receive(input)
        if atom(msg) then abort(1) end if
        if equal(msg[1],"go") then
            mode = msg[2]
            configure(msg[3])
            return
        end if
    end while
end procedure

procedure poll_commands()
    integer available = channel:ready(input)
    if available < 0 then abort(1) end if
    if available then
        object msg = channel:receive(input)
        if atom(msg) then abort(1) end if
        if equal(msg[1],"pause") then
            mode = "pause"
        elsif equal(msg[1],"set") then
            configure(msg[2])
        end if
    end if
end procedure

function on_breakpoint(integer gline)
    if not length(breakpoints) then return 0 end if
    integer file_no = vm:file_no(gline)
    if atom(files[file_no+1]) then
        sequence path = vm:filename(file_no)
        ifdef WINDOWS then
            path = text:lower(path)
        end ifdef
        files[file_no+1] = {}
        for i = 1 to length(breakpoints) do
            if equal(path,breakpoints[i][1]) then
                files[file_no+1] = breakpoints[i][2]
                exit
            end if
        end for
    end if
    return find(vm:line_no(gline),files[file_no+1])
end function

procedure pause_at(integer depth, sequence reason, sequence description = "")
    origin_depth = depth
    io:flush(1)
    send({"stopped",reason,snapshots:capture(vm:stack()),description})
    wait_for_resume()
end procedure

procedure stopped(integer depth, integer assigned)
    object boundary = vm:block_exit()
    if assigned then
        -- A step leaving the callee can stop on the completed assignment
        -- while the caller's block is live. Never re-fire its breakpoint.
        if depth < origin_depth and find(mode,{"stepIn","next","stepOut"}) then
            pause_at(depth,"step","Returned to caller after assignment")
        end if
    else
        tick = remainder(tick+1,64)
        if not tick then poll_commands() end if
    end if
    if sequence(boundary) and (assigned or not boundary[3]) then
        if not equal(mode,"continue") or on_breakpoint(boundary[1]) or on_breakpoint(vm:current) then
            vm:remember(boundary[1],snapshots:closing_values(boundary[2]))
        end if
    end if
    if assigned then return end if
    integer hit = on_breakpoint(vm:current)
    if not hit and equal(mode,"continue") then return end if

    sequence reason = "step"
    if hit then
        reason = "breakpoint"
    elsif equal(mode,"entry") or equal(mode,"pause") then
        reason = mode
    elsif equal(mode,"next") and depth > origin_depth then
        return
    elsif equal(mode,"stepOut") and depth >= origin_depth then
        return
    end if

    pause_at(depth,reason)
end procedure

send({"ready",vm:initialize(routine_id("stopped"))})
wait_for_resume()
