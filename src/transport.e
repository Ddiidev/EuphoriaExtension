-- Binary LSP framing. Windows text streams change CRLF and byte counts.
namespace transport

include std/pipeio.e
include std/dll.e
include std/text.e

ifdef WINDOWS then
    constant get_handle = define_c_func(open_dll("kernel32.dll"), "GetStdHandle", {C_INT}, C_POINTER),
             input = c_func(get_handle, {-10}), output = c_func(get_handle, {-11})
elsedef
    constant input = 0, output = 1
end ifdef

constant separator = "\r\n\r\n", max_header = 8192, max_body = 32*1024*1024
sequence buffer = ""

function content_length(sequence header)
    integer start = 1, size = -1
    while start <= length(header) do
        integer stop = find('\n', header, start)
        if not stop then stop = length(header)+1 end if
        sequence line = header[start..stop-1]
        integer colon = find(':', line)
        if colon and equal(lower(trim(line[1..colon-1])), "content-length") then
            if size != -1 then return -1 end if
            sequence digits = trim(line[colon+1..$])
            size = 0
            for i = 1 to length(digits) do
                if digits[i] < '0' or digits[i] > '9' then return -1 end if
                size = size*10 + digits[i]-'0'
                if size > max_body then return -1 end if
            end for
        end if
        start = stop+1
    end while
    return size
end function

-- A debug adapter must also drain the running program while stdin is idle.
public function has_buffered_input()
    return length(buffer) != 0
end function

public function input_handle()
    return input
end function

public function receive()
    integer boundary = match(separator, buffer)
    while not boundary and length(buffer) <= max_header do
        sequence chunk = pipeio:read(input, 8192)
        if not length(chunk) then return 0 end if
        buffer &= chunk
        boundary = match(separator, buffer)
    end while
    if not boundary or boundary > max_header then return -1 end if
    integer size = content_length(buffer[1..boundary-1])
    if size < 1 then return -1 end if
    integer start = boundary+length(separator), stop = start+size-1
    if stop <= length(buffer) then
        sequence packet = buffer[start..stop]
        buffer = buffer[stop+1..$]
        return packet
    end if
    sequence packet = buffer[start..$]
    buffer = ""
    while length(packet) < size do
        integer remaining = size-length(packet)
        if remaining > 65536 then remaining = 65536 end if
        sequence chunk = pipeio:read(input, remaining)
        if not length(chunk) then return -1 end if
        packet &= chunk
    end while
    return packet
end function

public procedure send(sequence body)
    sequence frame = sprintf("Content-Length: %d\r\n\r\n", length(body)) & body
    while length(frame) do
        integer count = pipeio:write(output, frame)
        if count <= 0 then abort(1) end if
        frame = frame[count+1..$]
    end while
end procedure
